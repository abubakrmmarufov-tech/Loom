use super::*;
use list::{List, Run};
use gpui::{
    AtlasKey, AtlasTile, FontId, GlyphId, Hsla, ImageFrame, Pixels, PlatformAtlas, RenderGlyphParams,
    RenderImage, RenderImageParams, rgba,
};
use std::{borrow::Cow, rc::Rc};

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

pub(super) struct Texture {
    atlas: Rc<dyn PlatformAtlas>,
    key: AtlasKey,
    pub tile: AtlasTile,
}

impl Drop for Texture {
    fn drop(&mut self) {
        self.atlas.remove(&self.key);
    }
}

impl Texture {
    pub fn upload(renderer: &MetalRenderer, w: u32, h: u32, bgra: Vec<u8>) -> Result<Rc<Self>> {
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
        Ok(Rc::new(Self { atlas, key, tile }))
    }

    pub fn bgra(
        renderer: &MetalRenderer,
        w: u32,
        h: u32,
        stride: usize,
        bgra: &[u8],
    ) -> Result<Rc<Self>> {
        dimensions(w, h)?;
        let row = w as usize * 4;
        ensure!(
            stride >= row && stride * h as usize == bgra.len(),
            "invalid image stride"
        );
        let mut data = Vec::with_capacity(reusable_capacity(row * h as usize));
        for bytes in bgra.chunks_exact(stride) {
            data.extend_from_slice(&bytes[..row]);
        }
        unpremultiply(&mut data);
        Self::upload(renderer, w, h, data)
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
        let tile = atlas
            .get_or_insert_with(key.clone(), &mut || {
                Ok(Some((size, Cow::Borrowed(&mask[..len]))))
            })?
            .context("no atlas tile")?;
        Ok(Rc::new(Self { atlas, key, tile }))
    }
}

pub(super) struct Glyph {
    pub mask: Rc<Texture>,
    pub x: f32,
    pub y: f32,
    pub color: Hsla,
}

#[derive(Clone, Default)]
pub(super) struct Resources {
    pub images: HashMap<u64, (u64, Rc<Texture>)>,
    paths: HashMap<u64, (u64, Rc<[u8]>)>,
    glyphs: HashMap<u64, (u64, Rc<Texture>)>,
    texts: HashMap<u64, (u64, Rc<[Glyph]>)>,
    uploads: usize,
    uploaded_bytes: usize,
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

fn lookup<T: ?Sized>(map: &HashMap<u64, (u64, Rc<T>)>, p: &[u8]) -> Result<Rc<T>> {
    let (generation, value) = map.get(&wide(p, 0)).context("missing resource")?;
    ensure!(*generation == wide(p, 8), "stale generation");
    Ok(value.clone())
}

fn replace<T: ?Sized>(
    map: &mut HashMap<u64, (u64, Rc<T>)>,
    p: &[u8],
    create: impl FnOnce() -> Result<Rc<T>>,
) -> Result<()> {
    let (id, generation) = (wide(p, 0), wide(p, 8));
    ensure!(id != 0, "zero handle");
    if let Some((old, _)) = map.get(&id) {
        ensure!(generation >= *old, "old registration");
        if generation == *old {
            return Ok(());
        }
    }
    map.insert(id, (generation, create()?));
    Ok(())
}

fn release<T: ?Sized>(map: &mut HashMap<u64, (u64, Rc<T>)>, p: &[u8]) {
    let id = wide(p, 0);
    if map.get(&id).is_some_and(|(g, _)| *g == wide(p, 8)) {
        map.remove(&id);
    }
}

pub(super) fn read(
    frame: &[u8],
    list: &List,
    next: &mut List,
    renderer: &MetalRenderer,
    resources: &Resources,
    pending: &mut Option<Resources>,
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
                image = Some(lookup(&pending.as_ref().unwrap_or(resources).images, p)?);
            }
            (6, len) if len >= 60 && len == 60 + 4 * word(p, 56) as usize => {
                path = Some(lookup(&pending.as_ref().unwrap_or(resources).paths, p)?);
            }
            (21, 44) => {
                check_floats(&p[16..])?;
                text = Some(lookup(&pending.as_ref().unwrap_or(resources).texts, p)?);
            }
            (7, 32) | (9, 4) | (11, 24) => check_floats(p)?,
            (8 | 10 | 12 | 66..=68, 0) => {}
            (13, 28..) => {
                let resources = pending.get_or_insert_with(|| resources.clone());
                resources.uploads += 1;
                resources.uploaded_bytes += p.len() - 28;
                replace(&mut resources.images, p, || {
                    Texture::bgra(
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
                let map = &mut pending.get_or_insert_with(|| resources.clone()).paths;
                replace(map, p, || Ok(Rc::from(&p[20..])))?;
                continue;
            }
            (14 | 16, 16) => {
                let res = pending.get_or_insert_with(|| resources.clone());
                if op == 14 {
                    release(&mut res.images, p)
                } else {
                    release(&mut res.paths, p)
                }
                continue;
            }
            (17 | 22, 24..) => {
                let resources = pending.get_or_insert_with(|| resources.clone());
                resources.uploads += 1;
                resources.uploaded_bytes += p.len() - 24;
                replace(&mut resources.glyphs, p, || {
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
                let Resources { glyphs, texts, .. } =
                    pending.get_or_insert_with(|| resources.clone());
                replace(texts, p, || {
                    p[20..]
                        .as_chunks::<20>()
                        .0
                        .iter()
                        .map(|spot| {
                            check_floats(&spot[8..16])?;
                            let (_, mask) = glyphs.get(&wide(spot, 0)).context("missing glyph")?;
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
            (18 | 20, 16) => {
                let res = pending.get_or_insert_with(|| resources.clone());
                if op == 18 {
                    release(&mut res.glyphs, p)
                } else {
                    release(&mut res.texts, p)
                }
                continue;
            }
            _ => bail!("invalid opcode {op} or record size {len}"),
        }
        next.push(op, raw, image, path, text)?;
    }
    Ok(runs)
}
