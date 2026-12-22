use super::*;
use gpu::GpuTexture;
use std::hash::{BuildHasherDefault, Hasher};

/// A multiply-rotate hash over 8-byte words. Keys are display list bytes the
/// app produced, so collision attacks do not apply, and SipHash dominated
/// frames whose keys span whole subtrees.
#[derive(Default)]
pub(in crate::v2) struct Fast(u64);

impl Hasher for Fast {
    fn write(&mut self, bytes: &[u8]) {
        const K: u64 = 0x517c_c1b7_2722_0a95;
        let mut h = self.0;
        let (words, tail) = bytes.as_chunks::<8>();
        for word in words {
            h = (h.rotate_left(5) ^ u64::from_le_bytes(*word)).wrapping_mul(K);
        }
        let mut last = [0; 8];
        last[..tail.len()].copy_from_slice(tail);
        h = (h.rotate_left(5) ^ u64::from_le_bytes(last) ^ (bytes.len() as u64) << 56).wrapping_mul(K);
        self.0 = h;
    }

    fn write_u64(&mut self, n: u64) {
        self.0 = (self.0.rotate_left(5) ^ n).wrapping_mul(0x517c_c1b7_2722_0a95);
    }

    fn finish(&self) -> u64 {
        self.0 ^ (self.0 >> 32)
    }
}

pub(in crate::v2) type Map<K, V> = HashMap<K, V, BuildHasherDefault<Fast>>;

struct FrameUse {
    used: bool,
    has_gradient: bool,
    created: bool,
}

impl FrameUse {
    fn new(has_gradient: bool) -> Self {
        Self {
            used: true,
            has_gradient,
            created: true,
        }
    }

    fn begin(&mut self) {
        self.used = false;
        self.created = false;
    }

    fn draw(&mut self, bounds: [f32; 4], isolated: bool, damage: &mut Vec<[f32; 4]>) {
        self.used = true;
        if self.has_gradient && (self.created || isolated) {
            damage.push(bounds);
        }
    }
}

// Offscreen layers are kept while they are drawn every frame, and evicted
// targets are recycled by size so steady animation allocates no textures.
pub(super) struct Layer {
    pub content: GpuTexture,
    pub mask: Option<GpuTexture>,
    size: (u32, u32),
    usage: FrameUse,
}

pub(super) const PAGE: u32 = crate::budget::PAGE;
const SHORT_PAGE_HEIGHT: u32 = crate::budget::SHORT_PAGE_HEIGHT;
const MEDIUM_PAGE_HEIGHT: u32 = crate::budget::MEDIUM_PAGE_HEIGHT;
pub(super) const GUTTER: u32 = crate::budget::GUTTER;

pub(super) struct Page {
    pub level: u32,
    pub height: u32,
    needed: u32,
    owner: Option<usize>,
    pub texture: GpuTexture,
    owns_texture: bool,
    pub scene: Scene,
    x: u32,
    y: u32,
    shelf: u32,
}

impl Page {
    fn alloc(&mut self, w: u32, h: u32) -> Option<(u32, u32)> {
        let (w, h) = (w + 2 * GUTTER, h + 2 * GUTTER);
        if self.x + w > PAGE {
            self.y += self.shelf;
            self.x = 0;
            self.shelf = 0;
        }
        if self.x + w > PAGE || self.y + h > self.height {
            return None;
        }
        let at = (self.x + GUTTER, self.y + GUTTER);
        self.x += w;
        self.shelf = self.shelf.max(h);
        self.needed = self.needed.max(self.y + self.shelf);
        Some(at)
    }
}

#[derive(Default)]
pub(in crate::v2) struct Cache {
    pub(super) pages: Vec<Page>,
    spare_scenes: Vec<Scene>,
    // Uncached layers by the frame they first appeared in and their last.
    layer_seen: Map<Vec<u8>, (u64, u64)>,
    layers: Map<Vec<u8>, Layer>,
    layer_bytes: usize,
    pool: Map<(u32, u32), Vec<(GpuTexture, u64)>>,
    large_sizes: Map<(u32, u32), (u64, u64)>,
    pool_bytes: usize,
    scratch_needed: u32,
    // Uncached targets drawn this frame return to the pool when it ends.
    transient: Vec<Layer>,
    #[cfg(has_effects)]
    gradient_key: Vec<u8>,
    pub(super) uniforms: Vec<f32>,
    // Uncached gradients by the frame they first appeared in and their last.
    fresh: Map<Vec<u8>, (u64, u64)>,
    gradient_damage: Vec<[f32; 4]>,
    frame: u64,
    raster_budget: usize,
    /// Offscreen renders since creation, for tests.
    pub(in crate::v2) rasters: usize,
    pub(in crate::v2) blurs: usize,
    tiles: Map<Vec<u8>, (Rc<Texture>, FrameUse)>,
    // Built paths by their commands, style, transform and clip. Entries own
    // their commands, so the address in a key cannot be reused while cached.
    #[cfg(has_paths)]
    paths: Map<Vec<u8>, (Rc<[u8]>, Option<gpui::PaintedPath>, bool)>,
    #[cfg(has_paths)]
    path_key: Vec<u8>,
    pub(super) retained: Vec<Rc<Texture>>,
    pub(super) retained_texts: Vec<Rc<[Glyph]>>,
}

// Pixels of new gradient bitmaps per frame, and the largest one cached.
const RASTER_BUDGET: usize = 256 * 1024;
const MAX_GRADIENT_PIXELS: usize = 256 * 256;
const LAYER_BUDGET: usize = 256 * 1024 * 1024;
const POOL_BUDGET: usize = 128 * 1024 * 1024;
const POOL_IDLE_FRAMES: u64 = 2;
const SPARE_SCENE_LIMIT: usize = 8;

fn texture_bytes((w, h): (u32, u32)) -> usize {
    w as usize * h as usize * 4
}

impl Cache {
    #[cfg(test)]
    pub(in crate::v2) fn tile_count(&self) -> usize {
        self.tiles.len()
    }

    #[cfg(test)]
    pub(in crate::v2) fn layer_count(&self) -> usize {
        self.layers.len()
    }

    #[cfg(test)]
    pub(in crate::v2) fn pooled_pages(&self, height: u32) -> usize {
        self.pool.get(&(PAGE, height)).map_or(0, Vec::len)
    }

    pub(in crate::v2) fn target_bytes(&self) -> (usize, usize) {
        (self.layer_bytes, self.pool_bytes)
    }

    pub(in crate::v2) fn begin(&mut self, reset: bool) {
        self.retained.clear();
        self.retained_texts.clear();
        if reset {
            self.tiles.clear();
            self.fresh.clear();
            for (_, layer) in std::mem::take(&mut self.layers) {
                self.recycle(layer);
            }
            self.layer_bytes = 0;
            self.layer_seen.clear();
        }
        for layer in self.layers.values_mut() {
            layer.usage.begin();
        }
        for (_, usage) in self.tiles.values_mut() {
            usage.begin();
        }
        self.frame += 1;
        self.raster_budget = RASTER_BUDGET;
        self.gradient_damage.clear();
        self.drop_unused_scratch_pages();
    }

    fn drop_unused_scratch_pages(&mut self) {
        let keep = self.scratch_needed;
        if keep == 0 {
            return;
        }
        let mut freed = 0usize;
        self.pool.retain(|size, textures| {
            if size.0 == PAGE
                && size.1 > keep
                && matches!(size.1, SHORT_PAGE_HEIGHT | MEDIUM_PAGE_HEIGHT | PAGE)
            {
                freed += textures.len() * texture_bytes(*size);
                false
            } else {
                true
            }
        });
        self.pool_bytes = self.pool_bytes.saturating_sub(freed);
    }

    pub(super) fn project_gradient_damage(&mut self, start: usize, bounds: [f32; 4]) {
        if self.gradient_damage.len() > start {
            self.gradient_damage.truncate(start);
            self.gradient_damage.push(bounds);
        }
    }

    pub(in crate::v2) fn gradient_damage(&self) -> &[[f32; 4]] {
        &self.gradient_damage
    }

    #[cfg(has_effects)]
    pub(in crate::v2) fn clear_gradient_damage(&mut self) {
        self.gradient_damage.clear();
    }

    pub(super) fn finish(&mut self) {
        let unused: Vec<_> = self
            .layers
            .iter()
            .filter(|(_, layer)| !layer.usage.used)
            .map(|(key, _)| key.clone())
            .collect();
        for key in unused {
            let layer = self.layers.remove(&key).unwrap();
            self.recycle(layer);
        }
        for layer in std::mem::take(&mut self.transient) {
            for texture in [Some(layer.content), layer.mask].into_iter().flatten() {
                self.give(layer.size, texture);
            }
        }
        self.tiles.retain(|_, (_, usage)| usage.used);
        #[cfg(has_paths)]
        self.paths.retain(|_, (_, _, used)| std::mem::take(used));
        let frame = self.frame;
        self.fresh.retain(|_, (_, last)| *last == frame);
        self.layer_seen.retain(|_, (_, last)| *last == frame);
        self.large_sizes
            .retain(|_, (_, last)| frame.saturating_sub(*last) <= POOL_IDLE_FRAMES + 1);
        let mut scratch_needed = 0u32;
        for mut page in std::mem::take(&mut self.pages) {
            page.scene.clear();
            self.spare_scenes.push(page.scene);
            if page.owns_texture {
                let fit = crate::budget::scratch_page_height(page.needed);
                scratch_needed = scratch_needed.max(fit);
                if page.height > fit {
                    continue;
                }
                self.give((PAGE, page.height), page.texture);
            } else {
                scratch_needed = scratch_needed.max(crate::budget::scratch_page_height(page.needed));
            }
        }
        self.scratch_needed = scratch_needed;
        if self.spare_scenes.len() > SPARE_SCENE_LIMIT {
            self.spare_scenes.truncate(SPARE_SCENE_LIMIT);
        }
        let mut freed = 0usize;
        self.pool.retain(|size, textures| {
            let bytes = texture_bytes(*size);
            let before = textures.len();
            let once = self.large_sizes.get(size).is_some_and(|(first, last)| first == last);
            let idle = if once { 0 } else { POOL_IDLE_FRAMES };
            textures.retain(|(_, returned)| frame.saturating_sub(*returned) <= idle);
            freed += (before - textures.len()) * bytes;
            !textures.is_empty()
        });
        self.pool_bytes = self.pool_bytes.saturating_sub(freed);
    }

    fn layer_size(layer: &Layer) -> usize {
        texture_bytes(layer.size) * (1 + layer.mask.is_some() as usize)
    }

    fn recycle(&mut self, layer: Layer) {
        self.layer_bytes -= Self::layer_size(&layer);
        for texture in [Some(layer.content), layer.mask].into_iter().flatten() {
            self.give(layer.size, texture);
        }
    }

    /// Returns a render target to the pool once nothing draws it any more.
    pub(super) fn give(&mut self, size: (u32, u32), texture: GpuTexture) {
        let bytes = texture_bytes(size);
        if self.pool_bytes + bytes <= POOL_BUDGET {
            self.pool_bytes += bytes;
            self.pool
                .entry(size)
                .or_default()
                .push((texture, self.frame));
        }
    }

    pub(super) fn take(&mut self, size: (u32, u32)) -> Option<GpuTexture> {
        if size.0.max(size.1) > PAGE {
            self.large_sizes.entry(size).or_insert((self.frame, self.frame)).1 = self.frame;
        }
        let (texture, _) = self.pool.get_mut(&size)?.pop()?;
        self.pool_bytes -= texture_bytes(size);
        Some(texture)
    }

    /// Whether an uncached layer was also drawn in the previous frame, in
    /// which case it is worth a texture of its own.
    pub(super) fn layer_stable(&mut self, key: &[u8]) -> bool {
        let frame = self.frame;
        match self.layer_seen.get_mut(key) {
            Some((first, last)) => {
                *last = frame;
                *first < frame
            }
            None => {
                self.layer_seen.insert(key.to_vec(), (frame, frame));
                false
            }
        }
    }

    /// Reserves a rectangle in this frame's scratch pages, or None if it is
    /// larger than a page.
    pub(super) fn slot(
        &mut self,
        renderer: &mut MetalRenderer,
        level: u32,
        w: u32,
        h: u32,
    ) -> Result<Option<(usize, u32, u32)>> {
        let padded_height = h + 2 * GUTTER;
        if w + 2 * GUTTER > PAGE || padded_height > PAGE {
            return Ok(None);
        }
        let last = self.pages.iter().rposition(|page| page.level == level);
        if let Some(index) = last
            && let Some((x, y)) = self.pages[index].alloc(w, h)
        {
            if let Some(owner) = self.pages[index].owner {
                let needed = self.pages[index].needed;
                self.pages[owner].needed = self.pages[owner].needed.max(needed);
            }
            return Ok(Some((index, x, y)));
        }
        let shared = if last.is_none() && level >= 2 {
            self.pages
                .iter()
                .position(|page| page.level == level - 2 && page.height >= padded_height)
        } else {
            None
        };
        let owns_texture = shared.is_none();
        let needed = crate::budget::scratch_page_height(padded_height);
        let (height, texture) = if let Some(index) = shared {
            let page = &self.pages[index];
            (page.height, Some(page.texture.clone()))
        } else {
            let mut reused = None;
            for height in crate::budget::scratch_reuse_heights(needed) {
                if height == 0 {
                    continue;
                }
                if let Some(texture) = self.take((PAGE, height)) {
                    reused = Some((height, Some(texture)));
                    break;
                }
            }
            reused.unwrap_or((needed, None))
        };
        let texture = match texture {
            Some(texture) => texture,
            None => {
                // Rendering an empty scene allocates a private render target.
                let previous = renderer.take_scene_texture();
                renderer.set_scene_texture(None);
                let result = renderer.render_scene(&Scene::default(), dimensions(PAGE, height)?);
                let texture = renderer.take_scene_texture();
                renderer.set_scene_texture(previous);
                result?;
                texture.context("missing scratch page")?
            }
        };
        let mut page = Page {
            level,
            height,
            needed: 0,
            owner: shared,
            texture,
            owns_texture,
            scene: self.spare_scenes.pop().unwrap_or_default(),
            x: 0,
            y: 0,
            shelf: 0,
        };
        let (x, y) = page.alloc(w, h).context("scratch page overflow")?;
        if let Some(owner) = page.owner {
            self.pages[owner].needed = self.pages[owner].needed.max(page.needed);
        }
        self.pages.push(page);
        Ok(Some((self.pages.len() - 1, x, y)))
    }

    pub(super) fn layer(&mut self, key: &[u8], bounds: [f32; 4], isolated: bool) -> Option<&Layer> {
        let layer = self.layers.get_mut(key)?;
        layer
            .usage
            .draw(bounds, isolated, &mut self.gradient_damage);
        Some(layer)
    }

    pub(super) fn store_transient_layer(
        &mut self,
        size: (u32, u32),
        content: GpuTexture,
        mask: Option<GpuTexture>,
    ) {
        self.transient.push(Layer {
            content,
            mask,
            size,
            usage: FrameUse::new(false),
        });
    }

    /// Keeps a layer for later frames if it fits the budget, and otherwise
    /// until the end of this frame.
    pub(super) fn store_layer(
        &mut self,
        key: Vec<u8>,
        size: (u32, u32),
        content: GpuTexture,
        mask: Option<GpuTexture>,
        has_gradient: bool,
    ) {
        let layer = Layer {
            content,
            mask,
            size,
            usage: FrameUse::new(has_gradient),
        };
        let bytes = Self::layer_size(&layer);
        if self.layer_bytes + bytes > LAYER_BUDGET {
            self.transient.push(layer);
            return;
        }
        self.layer_bytes += bytes;
        if let Some(old) = self.layers.insert(key, layer) {
            self.transient.push(old);
            self.layer_bytes -= Self::layer_size(self.transient.last().unwrap());
        }
    }

    /// Returns the tiles of a path, built again only when its commands,
    /// style, transform or clip change.
    #[cfg(has_paths)]
    pub(super) fn path(&mut self, item: &Record, state: State) -> Result<Option<gpui::PaintedPath>> {
        let commands = item.path.unwrap();
        let m = state.matrix;
        let affine = [m.sx, m.ky, m.kx, m.sy, m.tx, m.ty];
        let mask = state.mask();
        let key = &mut self.path_key;
        key.clear();
        key.extend((Rc::as_ptr(commands) as *const u8 as usize).to_le_bytes());
        key.extend((commands.len() as u64).to_le_bytes());
        let clip = mask.bounds;
        for v in affine.into_iter().chain([
            clip.origin.x.0,
            clip.origin.y.0,
            clip.size.width.0,
            clip.size.height.0,
        ]) {
            key.extend(v.to_le_bytes());
        }
        key.extend_from_slice(&item.p[16..]);
        if let Some((_, path, used)) = self.paths.get_mut(key.as_slice()) {
            *used = true;
            return Ok(path.clone());
        }
        let path = crate::paths::build(commands, &item.p[16..], affine, mask)
            .context("path paint failed")?;
        self.paths
            .insert(key.clone(), (commands.clone(), path.clone(), true));
        Ok(path)
    }

    /// Returns a cached bitmap for a gradient that has kept its parameters
    /// since the previous frame, rasterizing it within this frame's budget.
    /// Changing gradients return None and are drawn by a shader instead.
    #[cfg(has_effects)]
    pub(super) fn gradient(
        &mut self,
        renderer: &MetalRenderer,
        item: &Record,
        (w, h): (u32, u32),
        force: bool,
        isolated: bool,
        bounds: [f32; 4],
    ) -> Result<Option<AtlasTile>> {
        // Only the output resolution and normalized gradient affect the bitmap.
        // Bounds and corner radii are applied by the sprite shader.
        let key = &mut self.gradient_key;
        key.clear();
        for value in [item.op, w, h] {
            key.extend(value.to_le_bytes());
        }
        key.extend_from_slice(&item.p[32..]);
        let pixels = w as usize * h as usize;
        if let Some((tex, usage)) = self.tiles.get_mut(key.as_slice()) {
            usage.draw(bounds, isolated, &mut self.gradient_damage);
            return Ok(Some(tex.tile));
        }
        let frame = self.frame;
        let stable = self
            .fresh
            .get(key.as_slice())
            .is_some_and(|(first, _)| *first < frame);
        if !force && !(stable && pixels <= MAX_GRADIENT_PIXELS && pixels <= self.raster_budget) {
            if isolated && pixels <= MAX_GRADIENT_PIXELS {
                self.gradient_damage.push(bounds);
            }
            match self.fresh.get_mut(key.as_slice()) {
                Some((_, last)) => *last = frame,
                None => {
                    self.fresh.insert(key.clone(), (frame, frame));
                }
            }
            return Ok(None);
        }
        self.raster_budget = self.raster_budget.saturating_sub(pixels);
        self.fresh.remove(key.as_slice());
        if stable {
            self.gradient_damage.push(bounds);
        }
        let data = crate::effects::gradient(item.op, item.p, w, h).context("gradient failed")?;
        let tex = Texture::bgra(renderer, w, h, w as usize * 4, &data)?;
        let tile = tex.tile;
        self.tiles.insert(key.clone(), (tex, FrameUse::new(stable)));
        Ok(Some(tile))
    }
}

pub(super) fn key(items: &[Record], parameters: &[f32]) -> Vec<u8> {
    records_key(items, parameters, true)
}

pub(super) fn source_key(items: &[Record], scale: f32, source: Rect) -> Vec<u8> {
    records_key(
        items,
        &[
            scale,
            source.left().0,
            source.top().0,
            source.size.width.0,
            source.size.height.0,
        ],
        false,
    )
}

pub(super) fn shadow_key(items: &[Record], scale: f32, sigma: f32, source: Rect) -> Vec<u8> {
    let mut key = source_key(items, scale, source);
    key[0] = 1;
    key.extend(sigma.to_le_bytes());
    key
}

fn records_key(items: &[Record], parameters: &[f32], skip_outer_alpha: bool) -> Vec<u8> {
    // Group keys share the atlas map with opcodes 64 and 65.
    let mut out = vec![0];
    for v in parameters {
        out.extend(v.to_le_bytes())
    }
    for (i, item) in items.iter().enumerate() {
        out.extend(item.op.to_le_bytes());
        if skip_outer_alpha && i == 0 && matches!(item.op, 9 | 72) {
            continue;
        }
        out.extend((item.p.len() as u32).to_le_bytes());
        out.extend(item.p);
    }
    out
}

