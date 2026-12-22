use super::*;
use frame::*;
use gpui::{
    AtlasTextureKind, AtlasTile, Background, Bounds, ContentMask, Corners, Edges, MonochromeSprite, PolychromeSprite, Quad,
    ScaledPixels as Px, Shadow, SpriteAnimationId, linear_color_stop, linear_gradient, point, rgba,
};
use std::ops::Range;
use tiny_skia::Transform;

mod cache;
pub(super) use cache::{Cache, Map};
mod gpu;
mod gradient;
mod groups;
#[cfg(test)]
pub(super) use groups::shadow_sigma;

type Rect = Bounds<Px>;
type Radii = Corners<Px>;

fn rect(x: f32, y: f32, w: f32, h: f32) -> Rect {
    Bounds::new(point(Px(x), Px(y)), size(Px(w), Px(h)))
}

#[derive(Clone, Copy)]
struct State {
    matrix: Transform,
    clip: Rect,
    alpha: f32,
    rounded: Option<(Rect, Radii)>,
}

impl State {
    fn mask(self) -> ContentMask<Px> {
        ContentMask { bounds: self.clip }
    }

    fn with_content_mask(self, bounds: Rect) -> Self {
        Self {
            clip: self.clip.intersect(&bounds),
            ..self
        }
    }

    fn shape(self, p: &[u8]) -> (Rect, Radii) {
        let m = self.matrix;
        let [x, y, w, h] = floats(p, 0);
        let bounds = rect(m.sx * x + m.tx, m.sy * y + m.ty, m.sx * w, m.sy * h);
        let [tl, tr, br, bl] = floats(p, 16);
        let scale = m.sx.min(m.sy);
        let inherited = self
            .rounded
            .filter(|(b, _)| *b == bounds)
            .map(|(_, r)| r)
            .unwrap_or_default();
        let radius = |v: f32, other: Px| Px((v * scale).max(other.0));
        let corners = Radii {
            top_left: radius(tl, inherited.top_left),
            top_right: radius(tr, inherited.top_right),
            bottom_right: radius(br, inherited.bottom_right),
            bottom_left: radius(bl, inherited.bottom_left),
        }
        .clamp_radii_for_quad_size(bounds.size);
        (bounds, corners)
    }

    fn sprite(
        self,
        scene: &mut Scene,
        tile: AtlasTile,
        bounds: Rect,
        corner_radii: Radii,
        opacity: f32,
    ) {
        let sprite = PolychromeSprite {
            order: 0,
            pad: 0,
            corner_curve: Default::default(),
            tile,
            grayscale: false.into(),
            opacity: opacity * self.alpha,
            bounds,
            content_mask: self.mask(),
            corner_radii,
        };
        scene.insert_primitive(sprite.with_premultiplied_alpha());
    }

    fn image(self, scene: &mut Scene, item: &Record, retained: &mut Vec<Rc<Texture>>) {
        let p = item.p;
        let (bounds, radii) = self.shape(&p[16..]);
        let [x, y, w, h] = floats(p, 48);
        let opacity = scalar(p, 64).clamp(0., 1.);
        if bounds.is_empty() || w <= 0. || h <= 0. || opacity <= 0. {
            return;
        }
        let image = item.image.unwrap();
        let mut tile = image.tile;
        let crop = |a: f32, len: f32, n: i32| {
            let start = (a * n as f32).round().clamp(0., n as f32) as i32;
            let end = ((a + len) * n as f32).round().clamp(0., n as f32) as i32;
            (start, end - start)
        };
        let full = image.kept.as_ref().map_or(
            [tile.bounds.size.width.0, tile.bounds.size.height.0],
            |kept| kept.full.map(|side| side as i32),
        );
        let (left, width) = crop(x, w, full[0]);
        let (top, height) = crop(y, h, full[1]);
        if width <= 0 || height <= 0 {
            return;
        }
        let mut state = self;
        if let Some(kept) = &image.kept {
            tile.bounds.origin.x.0 -= kept.x.start as i32;
            tile.bounds.origin.y.0 -= kept.y.start as i32;
            let edges = |part: &Range<usize>, full: i32, start: i32, len: i32, at: Px, side: Px| {
                let place = |v: f32| at.0 + (v - start as f32) / len as f32 * side.0;
                let from = part.start as f32 + if part.start > 0 { 0.5 } else { 0. };
                let to = part.end as f32 - if part.end < full as usize { 0.5 } else { 0. };
                (place(from), place(to))
            };
            let (x0, x1) = edges(&kept.x, full[0], left, width, bounds.left(), bounds.size.width);
            let (y0, y1) = edges(&kept.y, full[1], top, height, bounds.top(), bounds.size.height);
            state = self.with_content_mask(rect(x0, y0, x1 - x0, y1 - y0));
            if state.clip.is_empty() {
                return;
            }
        }
        tile.bounds.origin.x.0 += left;
        tile.bounds.origin.y.0 += top;
        tile.bounds.size = size(DevicePixels(width), DevicePixels(height));
        state.sprite(scene, tile, bounds, radii, opacity);
        retained.push(image.clone());
    }

    fn text(self, scene: &mut Scene, item: &Record, retained: &mut Vec<Rc<[Glyph]>>) {
        let p = item.p;
        let m = self.matrix;
        let [x, y, w, h, wide, tall, opacity] = floats(p, 16);
        let alpha = opacity.clamp(0., 1.) * self.alpha;
        if w <= 0. || h <= 0. || wide <= 0. || tall <= 0. || alpha <= 0. {
            return;
        }
        let (left, top) = (m.sx * x + m.tx, m.sy * y + m.ty);
        let (sx, sy) = (m.sx * w / wide, m.sy * h / tall);
        let content_mask = self.mask();
        let glyphs = item.text.unwrap();
        scene.push_layer();
        for glyph in glyphs.iter() {
            let tile = glyph.mask.tile;
            let bounds = rect(
                left + glyph.x * sx,
                top + glyph.y * sy,
                tile.bounds.size.width.0 as f32 * sx,
                tile.bounds.size.height.0 as f32 * sy,
            );
            if !bounds.intersects(&self.clip) {
                continue;
            }
            if tile.texture_id.kind == AtlasTextureKind::Polychrome {
                self.sprite(scene, tile, bounds, Default::default(), glyph.color.a * opacity);
            } else {
                scene.insert_primitive(MonochromeSprite {
                    order: 0,
                    animation: SpriteAnimationId::NONE,
                    tile,
                    bounds,
                    content_mask,
                    color: glyph.color.opacity(alpha),
                    transformation: Default::default(),
                });
            }
        }
        scene.pop_layer();
        retained.push(glyphs.clone());
    }

    fn paint_drop_shadows(self, scene: &mut Scene, bounds: Rect, radii: Radii, p: &[u8]) {
        let color = word(p, 60);
        if color & 255 == 0 {
            return;
        }
        let [dx, dy, blur, spread] = floats(p, 44);
        let m = self.matrix;
        let scale = m.sx.min(m.sy);
        let shape_bounds =
            (bounds + point(Px(dx * m.sx), Px(dy * m.sy))).dilate(Px(spread * scale));
        if shape_bounds.is_empty() {
            return;
        }
        let blur_radius = Px(groups::shadow_sigma(blur.max(0.) * scale));
        let color = rgba(color).opacity(self.alpha).into();
        if blur_radius.0 == 0. {
            scene.insert_primitive(Quad {
                order: 0,
                corner_curve: Default::default(),
                bounds: shape_bounds,
                corner_radii: radii,
                content_mask: self.mask(),
                background: Background::from(color),
                border_style: Default::default(),
                border_widths: Default::default(),
                border_color: Default::default(),
            });
        } else {
            scene.insert_primitive(Shadow {
                order: 0,
                corner_curve: Default::default(),
                blur_radius,
                bounds: shape_bounds.dilate(blur_radius * 3.),
                corner_radii: Default::default(),
                content_mask: self.mask(),
                color,
                shape_bounds,
                shape_corner_radii: radii,
                inset: false.into(),
                pad: 0,
            });
        }
    }

    fn paint_quad(self, scene: &mut Scene, p: &[u8]) {
        let (bounds, corner_radii) = self.shape(p);
        if bounds.is_empty() {
            return;
        }
        self.paint_drop_shadows(scene, bounds, corner_radii, p);
        let (fill, border) = (word(p, 32), word(p, 40));
        let width = scalar(p, 36).max(0.) * self.matrix.sx.min(self.matrix.sy);
        if fill & 255 == 0 && (width == 0. || border & 255 == 0) {
            return;
        }
        scene.insert_primitive(Quad {
            order: 0,
            corner_curve: Default::default(),
            bounds,
            corner_radii,
            content_mask: self.mask(),
            background: rgba(fill).opacity(self.alpha).into(),
            border_style: Default::default(),
            border_widths: Edges::all(Px(width)),
            border_color: rgba(border).opacity(self.alpha).into(),
        });
    }
}

struct Painter<'a, 'b> {
    renderer: &'a mut MetalRenderer,
    cache: &'a mut Cache,
    items: &'a [Record<'b>],
    // Above zero while drawing into a target that renders immediately, whose
    // nested groups must not use scratch pages that render after it.
    immediate: u32,
    // Nesting depth of scratch pages. Pages render deepest first, so a page
    // only samples pages that are already rendered.
    level: u32,
}

impl Painter<'_, '_> {
    fn draw(&mut self, scene: &mut Scene, state: State, range: Range<usize>) -> Result<()> {
        if state.clip.is_empty() || state.alpha <= 0. {
            return Ok(());
        }
        let mut i = range.start;
        while i < range.end {
            let item = &self.items[i];
            match item.op {
                3 => state.paint_quad(scene, item.p),
                4 => {
                    // Diagonal multi-stop gradients would otherwise need one
                    // quad per pixel row and stop.
                    let [x, y, x2, y2] = floats(item.p, 32);
                    if word(item.p, 48) <= 2 || x == x2 || y == y2 {
                        state.gradient(scene, item.p)?
                    } else {
                        self.gradient(scene, state, item)?
                    }
                }
                5 => state.image(scene, item, &mut self.cache.retained),
                6 => {
                    #[cfg(has_paths)]
                    if let Some(path) = self.cache.path(item, state)? {
                        scene.insert_primitive(path);
                    }
                }
                21 => state.text(scene, item, &mut self.cache.retained_texts),
                64 | 65 => self.gradient(scene, state, item)?,
                69 => gpu::backdrop(self.renderer, scene, state, item.p)?,
                _ => self.group(scene, state, i)?,
            }
            i = item.end + 1;
        }
        Ok(())
    }
}

impl Painter<'_, '_> {
    fn gradient(&mut self, scene: &mut Scene, state: State, item: &Record) -> Result<()> {
        let (bounds, radii) = state.shape(item.p);
        if bounds.is_empty() || !bounds.intersects(&state.clip) || state.alpha <= 0. {
            return Ok(());
        }
        let (w, h) = (
            bounds.size.width.0.ceil() as u32,
            bounds.size.height.0.ceil() as u32,
        );
        dimensions(w, h)?;
        let force = word(item.p, 48) as usize > gpu::MAX_GPU_STOPS;
        let (raster_w, raster_h) = if item.op == 65 {
            (w.saturating_mul(5).min(256), h.saturating_mul(5).min(256))
        } else {
            (w, h)
        };
        dimensions(raster_w, raster_h)?;
        #[cfg(has_effects)]
        if let Some(tile) = self.cache.gradient(
            self.renderer,
            item,
            (raster_w, raster_h),
            force,
            self.level != 0 || self.immediate != 0,
            [
                bounds.origin.x.0,
                bounds.origin.y.0,
                bounds.size.width.0,
                bounds.size.height.0,
            ],
        )? {
            state.sprite(scene, tile, bounds, radii, 1.);
            return Ok(());
        }
        if !gpu::gradient(
            self.renderer,
            scene,
            state,
            item.op,
            item.p,
            &mut self.cache.uniforms,
        )? && item.op == 4
        {
            state.gradient(scene, item.p)?;
        }
        Ok(())
    }
}

pub(super) fn paint(
    renderer: &mut MetalRenderer,
    scene: &mut Scene,
    cache: &mut Cache,
    viewport: Size<DevicePixels>,
    scale: f32,
    items: &[Record],
) -> Result<()> {
    let state = State {
        matrix: Transform::from_scale(scale, scale),
        clip: rect(0., 0., viewport.width.0 as f32, viewport.height.0 as f32),
        alpha: 1.,
        rounded: None,
    };
    let mut painter = Painter {
        renderer,
        cache,
        items,
        immediate: 0,
        level: 0,
    };
    painter.draw(scene, state, 0..items.len())?;
    painter.flush()?;
    cache.finish();
    Ok(())
}
