use gpui::LineLayout;
use icu_segmenter::GraphemeClusterSegmenter;
use std::ops::Range;

const TOUCHING: f32 = 0.01;

#[derive(Clone, Debug, PartialEq)]
pub struct Stretch {
    pub range: Range<usize>,
    pub left: f32,
    pub right: f32,
    pub rtl: bool,
}

struct Cluster {
    grapheme: usize,
    rank: usize,
    left: f32,
    right: f32,
    strong: Option<bool>,
}

impl Stretch {
    pub fn edge(&self, after: bool) -> f32 {
        if after == self.rtl { self.left } else { self.right }
    }

    pub fn shifted(self, start: usize, x: f32) -> Self {
        let range = self.range.start + start..self.range.end + start;
        Self { range, left: self.left + x, right: self.right + x, rtl: self.rtl }
    }
}

impl Cluster {
    fn neighbours<'a>(clusters: &'a [Self], at: usize) -> impl Iterator<Item = &'a Self> {
        [at.checked_sub(1), at.checked_add(1)].into_iter().flatten().filter_map(move |i| clusters.get(i))
    }

    fn rises_to(&self, other: &Self) -> bool {
        (other.rank > self.rank) == (other.grapheme > self.grapheme)
    }

    fn joins(&self, other: &Self) -> bool {
        other.rank.abs_diff(self.rank) == 1 && (self.strong.is_none() || other.strong == self.strong)
    }

    fn rtl(clusters: &[Self], at: usize) -> bool {
        let cluster = &clusters[at];
        match Self::neighbours(clusters, at).find(|other| cluster.joins(other)) {
            Some(other) => !cluster.rises_to(other),
            None => cluster.strong.unwrap_or_else(|| !Self::neighbours(clusters, at).all(|other| cluster.rises_to(other))),
        }
    }
}

fn is_right_to_left(c: char) -> bool {
    matches!(
        c as u32,
        0x590..=0x8ff
            | 0x200f
            | 0x202b
            | 0x202e
            | 0x2067
            | 0xfb1d..=0xfdff
            | 0xfe70..=0xfefc
            | 0x10800..=0x10fff
            | 0x1e800..=0x1efff
    )
}

pub fn right_to_left(text: &str) -> bool {
    text.chars().any(is_right_to_left)
}

fn strong(grapheme: &str) -> Option<bool> {
    let c = grapheme.chars().next().filter(|c| c.is_alphanumeric())?;
    Some(c.is_alphabetic() && is_right_to_left(c))
}

fn clusters(text: &str, bounds: &[usize], layout: &LineLayout, kern: f32, width: f32) -> Vec<Cluster> {
    let glyphs: Vec<(usize, usize, f32)> = layout
        .runs
        .iter()
        .flat_map(|r| r.glyphs.iter())
        .enumerate()
        .map(|(i, glyph)| {
            let grapheme = bounds[1..bounds.len() - 1].partition_point(|&end| end <= glyph.index);
            (grapheme, glyph.index, f32::from(glyph.position.x) + kern * i as f32)
        })
        .collect();
    let mut clusters: Vec<Cluster> = glyphs
        .chunk_by(|a, b| a.0 == b.0)
        .map(|glyphs| {
            let grapheme = glyphs[0].0;
            let strong = strong(&text[bounds[grapheme]..]);
            let mut bases = glyphs.iter().filter(|(_, index, _)| *index == bounds[grapheme]);
            let base = if strong == Some(true) { bases.next_back() } else { bases.next() };
            let left = base.unwrap_or(&glyphs[0]).2;
            Cluster { grapheme, rank: 0, left, right: left, strong }
        })
        .collect();
    clusters.sort_by(|a, b| a.left.total_cmp(&b.left));
    for i in 0..clusters.len() {
        clusters[i].rank = i;
        clusters[i].right = clusters.get(i + 1).map_or(width.max(clusters[i].left), |next| next.left);
    }
    clusters.sort_by_key(|c| c.grapheme);
    clusters.dedup_by_key(|c| c.grapheme);
    clusters
}

pub fn cells(text: &str, layout: &LineLayout, kern: f32, width: f32) -> Vec<Stretch> {
    let bounds: Vec<usize> = GraphemeClusterSegmenter::new().segment_str(text).collect();
    let whole = Stretch { range: 0..text.len(), left: 0., right: width, rtl: false };
    if bounds.len() < 2 {
        return vec![whole];
    }
    let clusters = clusters(text, &bounds, layout, kern, width);
    let mut cells = Vec::with_capacity(bounds.len());
    for (i, cluster) in clusters.iter().enumerate() {
        let first = if i == 0 { 0 } else { cluster.grapheme };
        let end = clusters.get(i + 1).map_or(bounds.len() - 1, |next| next.grapheme);
        let wide = |g: usize| g == cluster.grapheme || strong(&text[bounds[g]..]).is_some();
        let parts = (first..end).filter(|&g| wide(g)).count();
        let rtl = Cluster::rtl(&clusters, i);
        let edge = |part: usize| {
            let along = (cluster.right - cluster.left) * part as f32 / parts as f32;
            if rtl { cluster.right - along } else { cluster.left + along }
        };
        let mut part = 0;
        for g in first..end {
            let near = edge(part);
            part += usize::from(wide(g));
            let far = edge(part);
            cells.push(Stretch { range: bounds[g]..bounds[g + 1], left: near.min(far), right: near.max(far), rtl });
        }
    }
    if cells.is_empty() { vec![whole] } else { cells }
}

pub fn joined(stretches: &[Stretch]) -> impl Iterator<Item = Stretch> {
    let follows = |a: &Stretch, b: &Stretch| a.rtl == b.rtl && (a.edge(true) - b.edge(false)).abs() < TOUCHING;
    stretches.chunk_by(follows).map(|part| {
        let (first, last) = (&part[0], &part[part.len() - 1]);
        Stretch {
            range: first.range.start..last.range.end,
            left: first.left.min(last.left),
            right: first.right.max(last.right),
            rtl: first.rtl,
        }
    })
}

pub fn offset(cells: &[Stretch], index: usize) -> f32 {
    let at = cells.partition_point(|c| c.range.start <= index).saturating_sub(1);
    cells.get(at).map_or(0., |c| c.edge(index > c.range.start))
}

pub fn nearest(cells: &[Stretch], x: f32) -> usize {
    let order = |a: &&Stretch, b: &&Stretch| a.right.total_cmp(&b.right).then(a.left.total_cmp(&b.left));
    let under = cells.iter().filter(|c| x < c.right).min_by(order);
    under.or_else(|| cells.iter().max_by(order)).map_or(0, |cell| {
        let after = x - cell.left > cell.right - x;
        if after == cell.rtl { cell.range.start } else { cell.range.end }
    })
}

pub fn spans(cells: &[Stretch], range: Range<usize>) -> Vec<(f32, f32)> {
    let at = |index: usize| cells.partition_point(|c| c.range.start < index);
    let (from, to) = (at(range.start), at(range.end));
    let mut spans: Vec<(f32, f32)> = joined(&cells[from..to.max(from)]).map(|s| (s.left, s.right)).collect();
    spans.sort_by(|a, b| a.0.total_cmp(&b.0));
    spans.dedup_by(|next, last| {
        let touches = next.0 - last.1 < TOUCHING;
        if touches {
            last.1 = last.1.max(next.1);
        }
        touches
    });
    spans
}

#[cfg(test)]
mod tests {
    use super::*;
    use gpui::{FontId, GlyphId, ShapedGlyph, ShapedRun, point, px};

    const STEP: f32 = 10.;

    fn placed(glyphs: &[(usize, f32)], width: f32) -> LineLayout {
        let glyph = |&(index, x): &(usize, f32)| ShapedGlyph { id: GlyphId(0), position: point(px(x), px(0.)), index, is_emoji: false };
        let run = ShapedRun { font_id: FontId(0), glyphs: glyphs.iter().map(glyph).collect() };
        LineLayout { width: px(width), runs: vec![run], ..Default::default() }
    }

    fn even(text: &str, order: &[usize]) -> Vec<Stretch> {
        let glyphs: Vec<_> = order.iter().enumerate().map(|(i, &index)| (index, i as f32 * STEP)).collect();
        let width = order.len() as f32 * STEP;
        cells(text, &placed(&glyphs, width), 0., width)
    }

    fn runs(cells: &[Stretch]) -> Vec<(Range<usize>, f32, f32, bool)> {
        joined(cells).map(|run| (run.range, run.left, run.right, run.rtl)).collect()
    }

    fn offsets(cells: &[Stretch], indexes: &[usize]) -> Vec<f32> {
        indexes.iter().map(|&index| offset(cells, index)).collect()
    }

    fn hits(cells: &[Stretch], places: &[f32]) -> Vec<usize> {
        places.iter().map(|&x| nearest(cells, x)).collect()
    }

    #[test]
    fn right_to_left_text_starts_at_its_right_edge() {
        let cells = even("שלום", &[6, 4, 2, 0]);
        assert_eq!(runs(&cells), [(0..8, 0., 40., true)]);
        assert_eq!(offsets(&cells, &[0, 2, 4, 6, 8]), [40., 30., 20., 10., 0.]);
        assert_eq!(hits(&cells, &[-50., 0., 4., 6., 14., 34., 36., 40., 90.]), [8, 8, 8, 6, 6, 2, 0, 0, 0]);
    }

    #[test]
    fn a_seam_belongs_to_the_letter_under_the_pointer() {
        let cells = even("abcשלוםdef", &[0, 1, 2, 9, 7, 5, 3, 11, 12, 13]);
        assert_eq!(runs(&cells), [(0..3, 0., 30., false), (3..11, 30., 70., true), (11..14, 70., 100., false)]);
        assert_eq!(offsets(&cells, &[0, 1, 2, 3, 5, 7, 9, 11, 12, 13, 14]), [0., 10., 20., 70., 60., 50., 40., 70., 80., 90., 100.]);
        assert_eq!(hits(&cells, &[-9., 29., 31., 39., 61., 69., 71., 109.]), [0, 3, 11, 9, 5, 3, 11, 14]);
    }

    #[test]
    fn the_painted_order_decides_the_direction_of_spaces_and_signs() {
        let trailing = "שלום abc";
        assert_eq!(runs(&even(trailing, &[6, 4, 2, 0, 8, 9, 10, 11])), [(0..8, 0., 40., true), (8..12, 40., 80., false)]);
        assert_eq!(runs(&even(trailing, &[9, 10, 11, 8, 6, 4, 2, 0])), [(0..9, 30., 80., true), (9..12, 0., 30., false)]);
        let brackets = "אב (12) ג";
        let expected = [(0..6, 50., 90., true), (6..8, 30., 50., false), (8..12, 0., 30., true)];
        assert_eq!(runs(&even(brackets, &[10, 9, 8, 6, 7, 5, 4, 2, 0])), expected);
        assert_eq!(runs(&even("אב ", &[2, 0, 4])), [(0..4, 0., 20., true), (4..5, 20., 30., false)]);
        assert_eq!(runs(&even("אב ", &[4, 2, 0])), [(0..5, 0., 30., true)]);
    }

    #[test]
    fn a_single_letter_or_digit_keeps_its_own_direction() {
        assert_eq!(runs(&even("א", &[0])), [(0..2, 0., 10., true)]);
        assert_eq!(runs(&even("a א", &[0, 1, 2])), [(0..2, 0., 20., false), (2..4, 20., 30., true)]);
        assert_eq!(runs(&even("א1ב", &[3, 2, 0])), [(0..2, 20., 30., true), (2..3, 10., 20., false), (3..5, 0., 10., true)]);
        assert_eq!(runs(&even("א٣٤", &[2, 4, 0])), [(0..2, 20., 30., true), (2..6, 0., 20., false)]);
    }

    #[test]
    fn an_override_reverses_latin_letters() {
        let cells = even("\u{202e}abc", &[5, 4, 3]);
        assert_eq!(runs(&cells), [(0..6, 0., 30., true)]);
        assert_eq!(offsets(&cells, &[0, 3, 4, 5, 6]), [30., 30., 20., 10., 0.]);
    }

    #[test]
    fn a_ligature_is_shared_by_its_letters() {
        let arabic = cells("لا", &placed(&[(0, 0.)], 12.), 0., 12.);
        assert_eq!(offsets(&arabic, &[0, 2, 4]), [12., 6., 0.]);
        assert_eq!(hits(&arabic, &[1., 5., 7., 11.]), [4, 2, 2, 0]);
        let vowelled = cells("لَا", &placed(&[(0, 0.), (0, 4.)], 12.), 0., 12.);
        assert_eq!(runs(&vowelled), [(0..6, 4., 12., true)]);
        let latin = cells("fiא", &placed(&[(0, 0.), (2, 10.)], 20.), 0., 20.);
        assert_eq!(offsets(&latin, &[0, 1, 2, 4]), [0., 5., 20., 10.]);
    }

    #[test]
    fn marks_do_not_move_or_split_their_letter() {
        let text = "שָל";
        for glyphs in [[(4, 0.), (0, 14.), (0, 10.)], [(4, 0.), (2, 8.), (0, 10.)], [(4, 0.), (0, 10.), (2, 13.)]] {
            let cells = cells(text, &placed(&glyphs, 20.), 0., 20.);
            assert_eq!(runs(&cells), [(0..6, 0., 20., true)], "{glyphs:?}");
            assert_eq!(offsets(&cells, &[0, 2, 4, 6]), [20., 10., 10., 0.], "{glyphs:?}");
            assert_eq!(hits(&cells, &[1., 9., 11., 19.]), [6, 4, 4, 0], "{glyphs:?}");
        }
    }

    #[test]
    fn letter_spacing_follows_the_painted_glyphs() {
        let cells = cells("אב", &placed(&[(2, 0.), (0, 10.)], 20.), 2., 24.);
        assert_eq!(offsets(&cells, &[0, 2, 4]), [24., 12., 0.]);
    }

    #[test]
    fn characters_without_glyphs_take_no_room() {
        let cells = even("abc\u{200f}", &[0, 1, 2]);
        assert_eq!(runs(&cells), [(0..6, 0., 30., false)]);
        assert_eq!(offsets(&cells, &[2, 3, 6]), [20., 30., 30.]);
        assert_eq!(hits(&cells, &[24., 40.]), [2, 6]);
        let empty = super::cells("שלום", &LineLayout::default(), 0., 0.);
        assert_eq!(runs(&empty), [(0..8, 0., 0., false)]);
        assert_eq!(offsets(&empty, &[0, 4, 8]), [0., 0., 0.]);
    }

    #[test]
    fn a_range_across_a_seam_covers_each_painted_part() {
        let cells = even("abcשלוםdef", &[0, 1, 2, 9, 7, 5, 3, 11, 12, 13]);
        assert_eq!(spans(&cells, 1..7), [(10., 30.), (50., 70.)]);
        assert_eq!(spans(&cells, 5..12), [(30., 60.), (70., 80.)]);
        assert_eq!(spans(&cells, 0..11), [(0., 70.)]);
        assert_eq!(spans(&cells, 0..14), [(0., 100.)]);
        assert!(spans(&cells, 5..5).is_empty());
    }

    #[test]
    fn only_text_with_right_to_left_characters_needs_direction() {
        for text in ["", "Résumé 👋 日本 жук", "12:45 – “ok”", "नमस्ते"] {
            assert!(!right_to_left(text), "{text}");
        }
        for text in ["abc ש", "مرحبا", "\u{200f}", "\u{202e}abc", "𞤀", "\u{fb1d}"] {
            assert!(right_to_left(text), "{text}");
        }
    }
}
