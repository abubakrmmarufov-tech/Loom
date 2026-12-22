use super::*;
use cache::{GUTTER, PAGE};
use gpu::GpuTexture;
use objc2_metal::MTLTexture;

fn transform(p: &[u8]) -> Transform {
    let [a, b, c, d, x, y] = floats(p, 0);
    Transform::from_row(a, b, c, d, x, y)
}

fn map(bounds: Rect, m: Transform) -> Rect {
    tiny_skia::Rect::from_xywh(
        bounds.left().0,
        bounds.top().0,
        bounds.size.width.0,
        bounds.size.height.0,
    )
    .and_then(|r| r.transform(m))
    .map(|r| rect(r.left(), r.top(), r.width(), r.height()))
    .unwrap_or_default()
}

fn cover(bounds: Rect) -> Rect {
    if bounds.is_empty() {
        return Rect::default();
    }
    let x = bounds.left().0.floor();
    let y = bounds.top().0.floor();
    rect(
        x,
        y,
        bounds.right().0.ceil() - x,
        bounds.bottom().0.ceil() - y,
    )
}

fn extent(area: Rect) -> (u32, u32) {
    (area.size.width.0 as u32, area.size.height.0 as u32)
}

fn path_bounds(item: &Record) -> Rect {
    let p = item.p;
    let margin = if word(p, 16) == 1 {
        scalar(p, 24).abs() * scalar(p, 40).max(1.)
    } else {
        0.
    };
    let mut bounds = Rect::default();
    for cmd in item.path.unwrap().as_chunks::<28>().0 {
        let n = match word(cmd, 0) {
            0 | 1 => 1,
            2 => 2,
            3 => 3,
            _ => 0,
        };
        for j in 0..n {
            let [x, y] = floats(cmd, 4 + 8 * j);
            bounds = bounds.join(&rect(x - 1., y - 1., 2., 2.));
        }
    }
    bounds.dilate(Px(margin))
}

fn measure(items: &[Record], range: Range<usize>, m: Transform) -> Rect {
    let mut total = Rect::default();
    let mut i = range.start;
    while i < range.end {
        let item = &items[i];
        let p = item.p;
        let children = i + 1..item.end;
        let area = match item.op {
            6 => map(path_bounds(item), m),
            9 | 72 | 74 => measure(items, children, m),
            70 => {
                let [dx, dy, blur] = floats(p, 0);
                let content = measure(items, children, m);
                let offset = point(Px(dx * m.sx), Px(dy * m.sy));
                let shadow = (content + offset).dilate(Px(3. * blur * m.sx.max(m.sy)));
                content.join(&shadow)
            }
            11 => measure(items, children, m.pre_concat(transform(p))),
            66 => measure(items, i + 1..item.split, m).intersect(&measure(
                items,
                item.split + 1..item.end,
                m,
            )),
            _ => {
                let [x, y, w, h] = floats(p, if matches!(item.op, 5 | 21) { 16 } else { 0 });
                let mut r = rect(x, y, w, h);
                if item.op == 3 && word(p, 60) & 255 != 0 {
                    let [dx, dy, blur, spread] = floats(p, 44);
                    r = r.join(&(r + point(Px(dx), Px(dy))).dilate(Px(spread + 3. * blur.max(0.))));
                }
                map(r, m)
            }
        };
        total = total.join(&area);
        i = item.end + 1;
    }
    total
}

fn apply(m: Transform, x: f32, y: f32) -> [f32; 2] {
    [m.sx * x + m.kx * y + m.tx, m.ky * x + m.sy * y + m.ty]
}

const MAX_SHADOW_PIXELS: f32 = 8_388_608.;
const MAX_SHADOW_SIDE: f32 = 8192.;

pub(in crate::v2) fn shadow_sigma(radius: f32) -> f32 {
    if radius > 3. { radius - 0.4 } else { radius }
}

fn outline<'a>(item: &Record<'a>) -> Option<&'a [u8]> {
    match item.op {
        3 if word(item.p, 60) & 255 == 0 => Some(&item.p[..32]),
        4 | 7 | 64 | 65 | 69 => Some(&item.p[..32]),
        5 => Some(&item.p[16..48]),
        _ => None,
    }
}

fn panel(items: &[Record], range: Range<usize>) -> Option<Vec<u8>> {
    let first = &items[range.start];
    let shape = outline(first)?;
    let base = if first.op == 7 {
        items[..first.end].get(range.start + 1)?
    } else {
        first
    };
    let covers = |inner: &[u8]| {
        let [x, y, w, h] = floats(shape, 0);
        let [bx, by, bw, bh] = floats(inner, 0);
        let square = floats::<4>(inner, 16) == [0.; 4];
        (inner == shape || square) && bx <= x && by <= y && bx + bw >= x + w && by + bh >= y + h
    };
    if base.op != 3 || word(base.p, 32) & 255 != 255 || !covers(outline(base)?) {
        return None;
    }
    let mut i = range.start;
    while i < range.end {
        if outline(&items[i])? != shape {
            return None;
        }
        i = items[i].end + 1;
    }
    let mut quad = vec![0; 64];
    quad[..32].copy_from_slice(shape);
    quad[32..36].fill(255);
    Some(quad)
}

impl Painter<'_, '_> {
    /// Renders children into a private texture on the GPU. The command buffer
    /// is committed to the queue that later draws the frame, so the frame sees
    /// the finished texture without the CPU waiting for it.
    /// The children are clipped to the area inset by the gutter.
    fn raster(&mut self, range: Range<usize>, area: Rect, m: Transform) -> Result<GpuTexture> {
        let (w, h) = extent(area);
        let size = dimensions(w, h)?;
        let g = GUTTER as f32;
        let state = State {
            matrix: m.post_translate(-area.left().0, -area.top().0),
            clip: rect(g, g, w as f32 - 2. * g, h as f32 - 2. * g),
            alpha: 1.,
            rounded: None,
        };
        let mut scene = Scene::default();
        self.immediate += 1;
        let drawn = self.draw(&mut scene, state, range);
        self.immediate -= 1;
        drawn?;
        scene.finish();
        self.cache.rasters += 1;
        let previous = self.renderer.take_scene_texture();
        self.renderer.set_scene_texture(self.cache.take((w, h)));
        let result = self.renderer.render_scene(&scene, size);
        let texture = self.renderer.take_scene_texture();
        self.renderer.set_scene_texture(previous);
        result?;
        texture.context("missing offscreen target")
    }

    fn isolate(&mut self, scene: &mut Scene, state: State, i: usize) -> Result<()> {
        let item = &self.items[i];
        let mut children = i + 1..item.end;
        let mut m = state.matrix;
        let mut projection = Transform::identity();
        if item.op == 11 {
            let scale = m.sx.hypot(m.ky).max(m.sy.hypot(m.kx));
            projection = m.pre_scale(1. / scale, 1. / scale);
            m = Transform::from_scale(scale, scale);
        }
        let Some(inverse) = projection.invert() else {
            return Ok(());
        };
        let mut bounds = measure(
            self.items,
            i + 1..if item.op == 66 { item.split } else { item.end },
            m,
        );
        if item.op == 66 {
            children.start = item.split + 1;
            bounds = bounds.intersect(&measure(self.items, children.clone(), m));
        }
        let source = cover(bounds.intersect(&map(state.clip, inverse)));
        let dest = cover(map(source, projection).intersect(&state.clip));
        if source.is_empty() || dest.is_empty() {
            return Ok(());
        }
        let size = extent(source);
        // The texture depends on the children, scale, subpixel offset and
        // source rectangle. Projection, opacity and clip corners are applied
        // when compositing, so rotating or fading a group reuses its texture.
        let key = if item.op == 11 {
            cache::source_key(&self.items[children.clone()], m.sx, source)
        } else {
            cache::key(
                &self.items[i..=item.end],
                &[
                    m.sx,
                    m.sy,
                    m.tx - source.left().0,
                    m.ty - source.top().0,
                    source.size.width.0,
                    source.size.height.0,
                ],
            )
        };
        let (sw, sh) = size;
        // Own textures carry a transparent border like scratch slots, so the
        // filtered edges of a rotated group match whichever one it uses.
        let padded = (sw + 2 * GUTTER, sh + 2 * GUTTER);
        let g = GUTTER as f32;
        let own_uv = [
            g / padded.0 as f32,
            g / padded.1 as f32,
            (g + sw as f32) / padded.0 as f32,
            (g + sh as f32) / padded.1 as f32,
        ];
        let mut uv = own_uv;
        let mut mask_offset = [0., 0.];
        let placement = [
            dest.origin.x.0,
            dest.origin.y.0,
            dest.size.width.0,
            dest.size.height.0,
        ];
        let cached = self
            .cache
            .layer(&key, placement, self.level != 0 || self.immediate != 0)
            .map(|layer| (layer.content.clone(), layer.mask.clone()));
        let masked = item.op == 66;
        let wide = if masked { 2 * sw + 2 * GUTTER } else { sw };
        let slot = match cached {
            Some(_) => None,
            None if self.immediate > 0 || self.cache.layer_stable(&key) => None,
            // Children that change every frame share a scratch page.
            None => self.cache.slot(self.renderer, self.level, wide, sh)?,
        };
        let damage_start = self.cache.gradient_damage().len();
        let (content, mask) = if let Some(layer) = cached {
            layer
        } else if let Some((page, x, y)) = slot {
                self.cache.rasters += 1;
                let mut target = std::mem::take(&mut self.cache.pages[page].scene);
                let at = |x: u32| State {
                    matrix: m.post_translate(x as f32 - source.left().0, y as f32 - source.top().0),
                    clip: rect(x as f32, y as f32, sw as f32, sh as f32),
                    alpha: 1.,
                    rounded: None,
                };
                self.level += 1;
                let mut drawn = self.draw(&mut target, at(x), children);
                if masked && drawn.is_ok() {
                    drawn = self.draw(&mut target, at(x + sw + 2 * GUTTER), i + 1..item.split);
                }
                self.level -= 1;
                self.cache.pages[page].scene = target;
                drawn?;
                let width = PAGE as f32;
                let height = self.cache.pages[page].height as f32;
                uv = [
                    x as f32 / width,
                    y as f32 / height,
                    (x + sw) as f32 / width,
                    (y + sh) as f32 / height,
                ];
                if masked {
                    mask_offset = [(sw + 2 * GUTTER) as f32 / width, 0.];
                }
                let texture = self.cache.pages[page].texture.clone();
                (texture.clone(), masked.then_some(texture))
        } else {
            let area = source.dilate(Px(g));
            let content = self.raster(children, area, m)?;
            let mask = if masked {
                Some(self.raster(i + 1..item.split, area, m)?)
            } else {
                None
            };
            if self.immediate > 0 {
                self.cache
                    .store_transient_layer(padded, content.clone(), mask.clone());
            } else {
                self.cache.store_layer(
                    key,
                    padded,
                    content.clone(),
                    mask.clone(),
                    self.cache.gradient_damage().len() > damage_start,
                );
            }
            (content, mask)
        };
        self.cache.project_gradient_damage(damage_start, placement);
        self.composite(scene, state, i, source, dest, projection, content, mask, uv, mask_offset)
    }

    #[allow(clippy::too_many_arguments)]
    fn composite(
        &mut self,
        scene: &mut Scene,
        state: State,
        i: usize,
        source: Rect,
        dest: Rect,
        projection: Transform,
        content: GpuTexture,
        mask: Option<GpuTexture>,
        uv: [f32; 4],
        mask_offset: [f32; 2],
    ) -> Result<()> {
        let item = &self.items[i];
        let (l, t, r, b) = (
            source.left().0,
            source.top().0,
            source.right().0,
            source.bottom().0,
        );
        gpu::layer(
            self.renderer,
            scene,
            state,
            gpu::Layer {
                content: &content,
                mask: mask.as_ref(),
                corners: [
                    apply(projection, l, t),
                    apply(projection, r, t),
                    apply(projection, r, b),
                    apply(projection, l, b),
                ],
                bounds: dest,
                uv,
                mask_offset,
                opacity: state.alpha,
                rounded: (item.op == 7).then(|| state.shape(item.p)),
                style: if item.op == 72 {
                    gpu::Style::Blend(word(item.p, 0))
                } else {
                    gpu::Style::Normal
                },
            },
        )
    }

    fn shadow(&mut self, scene: &mut Scene, state: State, i: usize) -> Result<()> {
        let item = &self.items[i];
        let [dx, dy, blur] = floats(item.p, 0);
        let color = word(item.p, 12);
        let m = state.matrix;
        let scale = m.sx;
        if color & 255 == 0 || scale <= 0. {
            return Ok(());
        }
        let sigma = shadow_sigma(blur * scale);
        let reach = (3. * sigma).ceil() + GUTTER as f32;
        let local = Transform::from_scale(scale, scale);
        let bounds = measure(self.items, i + 1..item.end, local);
        let offset = point(Px(m.tx + dx * scale), Px(m.ty + dy * scale));
        let visible = state.clip - offset;
        let mut source = cover(bounds);
        if source.size.width.0 * source.size.height.0 > MAX_SHADOW_PIXELS
            || source.size.width.0.max(source.size.height.0) > MAX_SHADOW_SIDE
        {
            source = cover(source.intersect(&visible.dilate(Px(reach))));
        }
        let shape = source.dilate(Px(reach));
        if source.is_empty() || !shape.intersects(&visible) {
            return Ok(());
        }
        let panel = panel(self.items, i + 1..item.end);
        let panel = panel.as_deref().map(|quad| [Record::leaf(3, quad)]);
        let (items, range) = match &panel {
            Some(quad) => (&quad[..], 0..1),
            None => (self.items, i + 1..item.end),
        };
        let key = cache::shadow_key(&items[range.clone()], scale, sigma, source);
        let dest = shape + offset;
        let (l, t, r, b) = (dest.left().0, dest.top().0, dest.right().0, dest.bottom().0);
        let placement = [l, t, r - l, b - t];
        let damage_start = self.cache.gradient_damage().len();
        let texture = match self.cache.layer(&key, placement, self.level != 0 || self.immediate != 0) {
            Some(layer) => layer.content.clone(),
            None => {
                let sharp = Painter {
                    renderer: &mut *self.renderer,
                    cache: &mut *self.cache,
                    items,
                    immediate: self.immediate,
                    level: self.level,
                }
                .raster(range, shape, local)?;
                let texture = self.renderer.blur(&sharp, sigma)?;
                self.cache.blurs += 1;
                self.cache.give(extent(shape), sharp);
                let size = (texture.width() as u32, texture.height() as u32);
                let has_gradient = self.cache.gradient_damage().len() > damage_start;
                self.cache.store_layer(key, size, texture.clone(), None, has_gradient);
                texture
            }
        };
        self.cache.project_gradient_damage(damage_start, placement);
        gpu::layer(
            self.renderer,
            scene,
            state,
            gpu::Layer {
                content: &texture,
                mask: None,
                corners: [[l, t], [r, t], [r, b], [l, b]],
                bounds: dest,
                uv: [0., 0., 1., 1.],
                mask_offset: [0., 0.],
                opacity: state.alpha,
                rounded: None,
                style: gpu::Style::Shadow(color),
            },
        )
    }

    /// Renders this frame's scratch pages, one pass each, before the frame
    /// that samples them.
    pub(super) fn flush(&mut self) -> Result<()> {
        self.cache.pages.sort_by_key(|page| std::cmp::Reverse(page.level));
        for page in &mut self.cache.pages {
            let size = dimensions(PAGE, page.height)?;
            page.scene.finish();
            let previous = self.renderer.take_scene_texture();
            self.renderer.set_scene_texture(Some(page.texture.clone()));
            let result = self.renderer.render_scene(&page.scene, size);
            self.renderer.take_scene_texture();
            self.renderer.set_scene_texture(previous);
            result?;
        }
        Ok(())
    }

    pub(super) fn group(&mut self, scene: &mut Scene, mut state: State, i: usize) -> Result<()> {
        let item = &self.items[i];
        let children = i + 1..item.end;
        if children.is_empty() {
            return Ok(());
        }
        let single = &self.items[i + 1];
        let simple = children.len() == 1
            && match single.op {
                3 => word(single.p, 60) & 255 == 0,
                4 | 5 | 64 | 65 | 69 => true,
                _ => false,
            };
        match item.op {
            7 => {
                let (bounds, radii) = state.shape(item.p);
                state = state.with_content_mask(bounds);
                if radii != Radii::default() {
                    if simple
                        && state
                            .shape(&single.p[if single.op == 5 { 16 } else { 0 }..])
                            .0
                            == bounds
                    {
                        state.rounded = Some((bounds, radii));
                    } else {
                        return self.isolate(scene, state, i);
                    }
                }
            }
            9 => {
                let opacity = scalar(item.p, 0).clamp(0., 1.);
                state.alpha *= opacity;
                if opacity > 0. && opacity < 1. && !simple {
                    return self.isolate(scene, state, i);
                }
            }
            11 => {
                let m = state.matrix.pre_concat(transform(item.p));
                ensure!(m.is_finite(), "invalid matrix");
                if m.invert().is_none() {
                    return Ok(());
                }
                state.matrix = m;
                let nonuniform = (m.sx - m.sy).abs() > 1e-5 * m.sx.abs().max(m.sy.abs());
                if (m.kx != 0. || m.ky != 0. || m.sx <= 0. || m.sy <= 0. || nonuniform)
                    && !(children.len() == 1 && single.op == 6)
                {
                    return self.isolate(scene, state, i);
                }
            }
            66 | 74 => return self.isolate(scene, state, i),
            70 => {
                self.shadow(scene, state, i)?;
                if word(item.p, 16) != 0 {
                    return Ok(());
                }
            }
            72 => {
                state.alpha *= scalar(item.p, 4).clamp(0., 1.);
                if state.alpha > 0. {
                    return self.isolate(scene, state, i);
                }
            }
            _ => bail!("unexpected group"),
        }
        self.draw(scene, state, children)
    }
}
