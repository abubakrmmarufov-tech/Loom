use super::*;
use list::{List, Run};
use gpui::{
    AtlasKey, AtlasTile, FontId, GlyphId, Hsla, ImageFrame, Pixels, PlatformAtlas, RenderGlyphParams,
    RenderImage, RenderImageParams, rgba,
};
use std::{borrow::Cow, ops::Range, rc::Rc};

pub(super) const KEEP: u32 = 32;

pub(super) fn word(bytes: &[u8], i: usize) -> u32 {
    u32::from_le_bytes(bytes[i..i + 4].try_into().unwrap())
}

fn wide(bytes: &[u8], i: usize) -> u64 {
    u64::from_le_bytes(bytes[i..i + 8].try_into().unwrap())
}

pub(super) fn scalar(bytes: &[u8], i: usize) -> f32 {
    f32::from_bits(word(bytes, i))
}

pub(super) fn floats<const N: usize>(bytes: &[u8], i: usize) -> [f32; N] {
    std::array::from_fn(|j| scalar(bytes, i + 4 * j))
}

fn check_floats(bytes: &[u8]) -> Result<()> {
    ensure!(
        bytes
            .as_chunks::<4>()
            .0
            .iter()
            .all(|f| scalar(f, 0).abs() <= 1e9),
        "invalid geometry"
    );
    Ok(())
}

fn unpremultiply_pixel(pixel: &mut [u8; 4]) {
    let [color @ .., alpha] = pixel;
    if (1..255).contains(alpha) {
        let alpha = *alpha as f32 / 255.;
        for channel in color {
            *channel = (*channel as f32 / alpha) as u8;
        }
    }
}

pub(super) fn unpremultiply(bgra: &mut [u8]) {
    let (blocks, rest) = bgra.as_chunks_mut::<16>();
    for block in blocks {
        let pixels = block.as_chunks_mut::<4>().0;
        let translucent = pixels
            .iter()
            .fold(0, |bits, pixel| bits | pixel[3].wrapping_add(1) & !1);
        if translucent != 0 {
            pixels.iter_mut().for_each(unpremultiply_pixel);
        }
    }
    rest.as_chunks_mut::<4>()
        .0
        .iter_mut()
        .for_each(unpremultiply_pixel);
}

/// Rounds large buffers up, so that an image that grows a little every frame
/// reuses freed blocks instead of leaving one of every size in the allocator.
pub(super) fn reusable_capacity(len: usize) -> usize {
    if len <= 1 << 17 {
        return len;
    }
    len.next_multiple_of(1 << (len.ilog2() - 1))
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Kept {
    pub full: [usize; 2],
    pub x: Range<usize>,
    pub y: Range<usize>,
}

fn filled(part: &[[u8; 4]]) -> bool {
    part.iter().fold(0, |bits, p| bits | u32::from_ne_bytes(*p)) != 0
}

fn first_filled(row: &[[u8; 4]]) -> Option<usize> {
    let start = row.chunks(16).position(filled)? * 16;
    Some(start + row[start..].iter().position(|pixel| *pixel != [0; 4])?)
}

fn last_filled(row: &[[u8; 4]]) -> Option<usize> {
    let end = row.len() - row.rchunks(16).position(filled)? * 16;
    row[..end].iter().rposition(|pixel| *pixel != [0; 4])
}

impl Kept {
    fn of(w: usize, h: usize, stride: usize, bgra: &[u8]) -> Option<Self> {
        let rows = || bgra.chunks_exact(stride).map(|bytes| bytes[..w * 4].as_chunks::<4>().0);
        let top = rows().position(|row| first_filled(row).is_some())?;
        let bottom = h - rows().rev().position(|row| first_filled(row).is_some())?;
        let (mut left, mut right) = (w, 0);
        for row in rows().take(bottom).skip(top) {
            left = first_filled(&row[..left]).unwrap_or(left);
            right += last_filled(&row[right..]).map_or(0, |last| last + 1);
        }
        let kept = Self {
            full: [w, h],
            x: left.saturating_sub(1)..(right + 1).min(w),
            y: top.saturating_sub(1)..(bottom + 1).min(h),
        };
        (kept.x.len() * kept.y.len() * 8 <= w * h * 7).then_some(kept)
    }
}

pub(super) struct Texture {
    atlas: Rc<dyn PlatformAtlas>,
    key: AtlasKey,
    pub tile: AtlasTile,
    pub kept: Option<Kept>,
}

impl Drop for Texture {
    fn drop(&mut self) {
        self.atlas.remove(&self.key);
    }
}

impl Texture {
    fn upload(
        renderer: &MetalRenderer,
        w: u32,
        h: u32,
        bgra: Vec<u8>,
        kept: Option<Kept>,
    ) -> Result<Rc<Self>> {
        let image =
            RenderImage::from_frames([ImageFrame::from_bgra(w, h, bgra, Default::default())?]);
        let key = AtlasKey::Image(RenderImageParams {
            image_id: image.id,
            frame_index: 0,
        });
        let atlas = renderer.sprite_atlas().clone();
        let tile = atlas
            .get_or_insert_with(key.clone(), &mut || {
                Ok(Some((
                    image.size(0),
                    Cow::Borrowed(image.as_bytes(0).unwrap()),
                )))
            })?
            .context("no atlas tile")?;
        Ok(Rc::new(Self {
            atlas,
            key,
            tile,
            kept,
        }))
    }

    pub fn bgra(
        renderer: &MetalRenderer,
        w: u32,
        h: u32,
        stride: usize,
        bgra: &[u8],
    ) -> Result<Rc<Self>> {
        Self::part(renderer, w, h, stride, bgra, |_| None)
    }

    pub fn trimmed(
        renderer: &MetalRenderer,
        w: u32,
        h: u32,
        stride: usize,
        bgra: &[u8],
    ) -> Result<Rc<Self>> {
        Self::part(renderer, w, h, stride, bgra, |bgra| {
            Kept::of(w as usize, h as usize, stride, bgra)
        })
    }

    fn part(
        renderer: &MetalRenderer,
        w: u32,
        h: u32,
        stride: usize,
        bgra: &[u8],
        keep: impl FnOnce(&[u8]) -> Option<Kept>,
    ) -> Result<Rc<Self>> {
        dimensions(w, h)?;
        let row = w as usize * 4;
        ensure!(
            stride >= row && stride * h as usize == bgra.len(),
            "invalid image stride"
        );
        let kept = keep(bgra);
        let (x, y) = match &kept {
            Some(kept) => (kept.x.clone(), kept.y.clone()),
            None => (0..w as usize, 0..h as usize),
        };
        let mut data = Vec::with_capacity(reusable_capacity(x.len() * y.len() * 4));
        for bytes in bgra.chunks_exact(stride).take(y.end).skip(y.start) {
            data.extend_from_slice(&bytes[x.start * 4..x.end * 4]);
        }
        unpremultiply(&mut data);
        Self::upload(renderer, x.len() as u32, y.len() as u32, data, kept)
    }

    fn coverage(renderer: &MetalRenderer, id: u64, w: u32, h: u32, mask: &[u8]) -> Result<Rc<Self>> {
        let size = dimensions(w, h)?;
        let len = w as usize * h as usize;
        ensure!(mask.len() == len.next_multiple_of(4), "invalid glyph size");
        let key = AtlasKey::Glyph(RenderGlyphParams {
            font_id: FontId((id >> 32) as usize),
            glyph_id: GlyphId(id as u32),
            font_size: Pixels::ZERO,
            subpixel_variant: Default::default(),
            scale_factor: 1.,
            is_emoji: false,
            subpixel_rendering: false,
            dilation: 0,
        });
        let atlas = renderer.sprite_atlas().clone();
        let kept = None;
        let tile = atlas
            .get_or_insert_with(key.clone(), &mut || {
                Ok(Some((size, Cow::Borrowed(&mask[..len]))))
            })?
            .context("no atlas tile")?;
        Ok(Rc::new(Self {
            atlas,
            key,
            tile,
            kept,
        }))
    }
}

pub(super) struct Glyph {
    pub mask: Rc<Texture>,
    pub x: f32,
    pub y: f32,
    pub color: Hsla,
}

type Table<T> = paint::Map<u64, (u64, Rc<T>)>;

#[derive(Default)]
pub(super) struct Resources {
    pub images: Table<Texture>,
    paths: Table<[u8]>,
    glyphs: Table<Texture>,
    texts: Table<[Glyph]>,
    uploads: usize,
    uploaded_bytes: usize,
}

struct Edits<T: ?Sized>(paint::Map<u64, Option<(u64, Rc<T>)>>);

impl<T: ?Sized> Default for Edits<T> {
    fn default() -> Self {
        Self(Default::default())
    }
}

impl<T: ?Sized> Edits<T> {
    fn get<'a>(&'a self, base: &'a Table<T>, id: u64) -> Option<&'a (u64, Rc<T>)> {
        match self.0.get(&id) {
            Some(edit) => edit.as_ref(),
            None => base.get(&id),
        }
    }

    fn lookup(&self, base: &Table<T>, p: &[u8]) -> Result<Rc<T>> {
        let (generation, value) = self.get(base, wide(p, 0)).context("missing resource")?;
        ensure!(*generation == wide(p, 8), "stale generation");
        Ok(value.clone())
    }

    fn replace(
        &mut self,
        base: &Table<T>,
        p: &[u8],
        create: impl FnOnce() -> Result<Rc<T>>,
    ) -> Result<()> {
        let (id, generation) = (wide(p, 0), wide(p, 8));
        ensure!(id != 0, "zero handle");
        if let Some((old, _)) = self.get(base, id) {
            ensure!(generation >= *old, "old registration");
            if generation == *old {
                return Ok(());
            }
        }
        self.0.insert(id, Some((generation, create()?)));
        Ok(())
    }

    fn release(&mut self, base: &Table<T>, p: &[u8]) {
        let id = wide(p, 0);
        if self.get(base, id).is_some_and(|(g, _)| *g == wide(p, 8)) {
            self.0.insert(id, None);
        }
    }

    fn apply(self, base: &mut Table<T>) {
        for (id, edit) in self.0 {
            match edit {
                Some(value) => base.insert(id, value),
                None => base.remove(&id),
            };
        }
    }
}

#[derive(Default)]
pub(super) struct Changes {
    images: Edits<Texture>,
    paths: Edits<[u8]>,
    glyphs: Edits<Texture>,
    texts: Edits<[Glyph]>,
    uploads: usize,
    uploaded_bytes: usize,
}

impl Changes {
    pub fn apply(self, resources: &mut Resources) {
        self.texts.apply(&mut resources.texts);
        self.images.apply(&mut resources.images);
        self.paths.apply(&mut resources.paths);
        self.glyphs.apply(&mut resources.glyphs);
        resources.uploads += self.uploads;
        resources.uploaded_bytes += self.uploaded_bytes;
    }
}

impl Resources {
    pub fn uploaded(&self) -> (usize, usize) {
        (self.uploads, self.uploaded_bytes)
    }

    pub fn atlas_bytes(&self, renderer: &MetalRenderer) -> usize {
        let textures: std::collections::HashSet<_> = self
            .images
            .values()
            .chain(self.glyphs.values())
            .map(|(_, image)| image.tile.texture_id)
            .collect();
        let atlas = renderer.sprite_atlas();
        textures.into_iter().map(|id| atlas.texture_bytes(id)).sum()
    }
}

pub(super) struct Record<'a> {
    pub op: u32,
    pub p: &'a [u8],
    pub end: usize,
    pub split: usize,
    pub image: Option<&'a Rc<Texture>>,
    pub path: Option<&'a Rc<[u8]>>,
    pub text: Option<&'a Rc<[Glyph]>>,
}

impl<'a> Record<'a> {
    pub fn leaf(op: u32, p: &'a [u8]) -> Self {
        Self {
            op,
            p,
            end: 0,
            split: 0,
            image: None,
            path: None,
            text: None,
        }
    }
}

pub(super) fn body(frame: &[u8]) -> Result<&[u8]> {
    ensure!(
        (40..=268435456).contains(&frame.len()) && word(frame, 0) == 1 && word(frame, 4) == 32,
        "missing begin"
    );
    ensure!(
        word(frame, 8) == 2 && word(frame, 12) == 1,
        "unsupported version"
    );
    ensure!(f64::from_bits(wide(frame, 24)).is_finite(), "invalid time");
    let end = frame.len() - 8;
    ensure!(
        word(frame, end) == 2 && word(frame, end + 4) == 8,
        "missing end"
    );
    Ok(&frame[32..end])
}

pub(super) fn read(
    frame: &[u8],
    list: &List,
    next: &mut List,
    renderer: &MetalRenderer,
    resources: &Resources,
    changes: &mut Changes,
) -> Result<Vec<Run>> {
    let mut bytes = body(frame)?;
    let mut runs = Vec::new();
    next.clear();
    next.sequence = wide(frame, 16);
    while !bytes.is_empty() {
        ensure!(bytes.len() >= 8, "invalid record header");
        let (op, len) = (word(bytes, 0), word(bytes, 4) as usize);
        let raw = bytes.get(..len).context("truncated record")?;
        let p = raw.get(8..).context("truncated record")?;
        bytes = &bytes[len..];
        let (mut image, mut path, mut text) = (None, None, None);
        match (op, p.len()) {
            (KEEP, 16) => {
                ensure!(list.sequence == wide(p, 0), "kept records of another frame");
                runs.push(next.keep(list, word(p, 8) as usize, word(p, 12) as usize)?);
                continue;
            }
            (3, 64) => {
                check_floats(&p[..32])?;
                check_floats(&p[36..40])?;
                check_floats(&p[44..60])?;
            }
            (4 | 64 | 65, len)
                if (68..=52 + 4096 * 8).contains(&len) && len == 52 + 8 * word(p, 48) as usize =>
            {
                check_floats(&p[..48])?;
                let mut last = f32::NEG_INFINITY;
                for stop in p[52..].as_chunks::<8>().0 {
                    let t = scalar(stop, 0);
                    ensure!(t.is_finite() && t >= last, "invalid stop");
                    last = t;
                }
            }
            (5, 68) => {
                check_floats(&p[16..])?;
                image = Some(changes.images.lookup(&resources.images, p)?);
            }
            (6, len) if len >= 60 && len == 60 + 4 * word(p, 56) as usize => {
                path = Some(changes.paths.lookup(&resources.paths, p)?);
            }
            (21, 44) => {
                check_floats(&p[16..])?;
                text = Some(changes.texts.lookup(&resources.texts, p)?);
            }
            (69, 68) => {
                check_floats(&p[..52])?;
                check_floats(&p[64..])?;
            }
            (70, 20) => {
                check_floats(&p[..12])?;
                ensure!((0. ..=512.).contains(&scalar(p, 8)), "invalid shadow");
            }
            (72, 8) => {
                ensure!(word(p, 0) <= 1, "invalid blend mode");
                check_floats(&p[4..])?;
            }
            (7, 32) | (9, 4) | (11, 24) => check_floats(p)?,
            (8 | 10 | 12 | 66..=68 | 71 | 73..=75, 0) => {}
            (13, 28..) => {
                changes.uploads += 1;
                changes.uploaded_bytes += p.len() - 28;
                changes.images.replace(&resources.images, p, || {
                    Texture::trimmed(
                        renderer,
                        word(p, 16),
                        word(p, 20),
                        word(p, 24) as usize,
                        &p[28..],
                    )
                })?;
                continue;
            }
            (15, len)
                if (20..=20 + 28 * 100_000).contains(&len)
                    && len == 20 + 28 * word(p, 16) as usize =>
            {
                changes
                    .paths
                    .replace(&resources.paths, p, || Ok(Rc::from(&p[20..])))?;
                continue;
            }
            (17 | 22, 24..) => {
                changes.uploads += 1;
                changes.uploaded_bytes += p.len() - 24;
                changes.glyphs.replace(&resources.glyphs, p, || {
                    let (w, h) = (word(p, 16), word(p, 20));
                    if op == 22 {
                        Texture::bgra(renderer, w, h, w as usize * 4, &p[24..])
                    } else {
                        Texture::coverage(renderer, wide(p, 0), w, h, &p[24..])
                    }
                })?;
                continue;
            }
            (19, len)
                if (20..=20 + 20 * 100_000).contains(&len)
                    && len == 20 + 20 * word(p, 16) as usize =>
            {
                let Changes { glyphs, texts, .. } = changes;
                texts.replace(&resources.texts, p, || {
                    p[20..]
                        .as_chunks::<20>()
                        .0
                        .iter()
                        .map(|spot| {
                            check_floats(&spot[8..16])?;
                            let (_, mask) = glyphs
                                .get(&resources.glyphs, wide(spot, 0))
                                .context("missing glyph")?;
                            Ok(Glyph {
                                mask: mask.clone(),
                                x: scalar(spot, 8),
                                y: scalar(spot, 12),
                                color: rgba(word(spot, 16)).into(),
                            })
                        })
                        .collect()
                })?;
                continue;
            }
            (14 | 16 | 18 | 20, 16) => {
                match op {
                    14 => changes.images.release(&resources.images, p),
                    16 => changes.paths.release(&resources.paths, p),
                    18 => changes.glyphs.release(&resources.glyphs, p),
                    _ => changes.texts.release(&resources.texts, p),
                }
                continue;
            }
            _ => bail!("invalid opcode {op} or record size {len}"),
        }
        next.push(op, raw, image, path, text)?;
    }
    Ok(runs)
}
