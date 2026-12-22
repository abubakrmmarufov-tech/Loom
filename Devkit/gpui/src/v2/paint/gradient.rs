use super::*;

impl State {
    pub(super) fn gradient(self, scene: &mut Scene, p: &[u8]) -> Result<()> {
        let (bounds, corner_radii) = self.shape(p);
        let visible = bounds.intersect(&self.clip);
        if visible.is_empty() {
            return Ok(());
        }
        let (w, h) = (bounds.size.width.0, bounds.size.height.0);
        let [x, y, x2, y2] = floats(p, 32);
        let (u, v) = (x2 - x, y2 - y);
        let (nx, ny) = (u / w, v / h);
        let norm = nx * nx + ny * ny;
        if norm == 0. {
            return Ok(());
        }
        let factor = (u * u + v * v) / norm;
        let (dx, dy) = (nx * factor, ny * factor);
        let len = dx.hypot(dy);
        if len == 0. {
            return Ok(());
        }
        let angle = dy.atan2(dx).to_degrees() + 90.;
        let extent = (dx.abs() * w + dy.abs() * h) / len;
        let start = ((x - 0.5) * w * dx + (y - 0.5) * h * dy) / len;
        let pos = |t: f32| 0.5 + (start + t * len) / extent;
        let stops = &p[52..];
        let count = stops.len() / 8;
        let paint = |scene: &mut Scene, clip: Rect, background| {
            let content_mask = self.with_content_mask(clip).mask();
            if !content_mask.bounds.is_empty() {
                scene.insert_primitive(Quad {
                    order: 0,
                    corner_curve: Default::default(),
                    bounds,
                    corner_radii,
                    content_mask,
                    background,
                    border_style: Default::default(),
                    border_color: Default::default(),
                    border_widths: Default::default(),
                });
            }
        };
        let (ox, oy) = (bounds.origin.x.0 + x * w, bounds.origin.y.0 + y * h);
        let min_y = visible.origin.y.0.floor() as i32;
        let max_y = visible.bottom().0.ceil() as i32;
        let horizontal = dy == 0.;
        let vertical = dx == 0.;
        if count > 2 && !horizontal && !vertical {
            ensure!(
                (max_y - min_y) as usize * count <= 500_000,
                "too many gradient segments"
            );
        }
        for i in 0..count - 1 {
            let pair = &stops[i * 8..];
            let (a, b) = (scalar(pair, 0), scalar(pair, 8));
            let gradient = linear_gradient(
                angle,
                linear_color_stop(rgba(word(pair, 4)).opacity(self.alpha), pos(a)),
                linear_color_stop(rgba(word(pair, 12)).opacity(self.alpha), pos(b)),
            );
            if count == 2 {
                paint(scene, visible, gradient);
                continue;
            }
            let span = |origin: f32, delta: f32, limit: f32| {
                let left = if i == 0 {
                    if delta > 0. { 0. } else { limit }
                } else {
                    (origin + a * delta).round()
                };
                let right = if i + 2 == count {
                    if delta > 0. { limit } else { 0. }
                } else {
                    (origin + b * delta).round()
                };
                let left = left.clamp(0., limit);
                let right = right.clamp(0., limit);
                (left.min(right), (right - left).abs())
            };
            if vertical {
                let (y, height) = span(oy, dy, self.clip.bottom().0);
                paint(
                    scene,
                    rect(visible.origin.x.0, y, visible.size.width.0, height),
                    gradient,
                );
            } else if horizontal {
                let (x, width) = span(ox, dx, self.clip.right().0);
                paint(
                    scene,
                    rect(x, visible.origin.y.0, width, visible.size.height.0),
                    gradient,
                );
            } else {
                for row in min_y..max_y {
                    let origin = ox - (row as f32 + 0.5 - oy) * dy / dx;
                    let (x, width) = span(origin, len * len / dx, self.clip.right().0);
                    if width > 0. {
                        paint(scene, rect(x, row as f32, width, 1.), gradient)
                    }
                }
            }
        }
        Ok(())
    }
}
