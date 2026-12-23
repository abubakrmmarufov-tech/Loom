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

fn takes_no_room(c: char) -> bool {
    matches!(c as u32, 0x61c | 0x200b..=0x200f | 0x202a..=0x202e | 0x2060..=0x206f | 0xfeff)
}

fn strong(grapheme: &str) -> Option<bool> {
    let c = grapheme.chars().next().filter(|c| c.is_alphanumeric())?;
    Some(c.is_alphabetic() && is_right_to_left(c))
}

fn clusters(text: &str, bounds: &[usize], layout: &LineLayout, kern: f32, width: f32) -> Vec<Cluster> {
    let starts = &bounds[..bounds.len() - 1];
    let mut bases: Vec<(usize, bool, f32, f32)> = layout
        .runs
        .iter()
        .flat_map(|r| r.glyphs.iter())
        .enumerate()
        .filter_map(|(i, glyph)| {
            let grapheme = starts.binary_search(&glyph.index).ok().filter(|&g| !text[starts[g]..].starts_with(takes_no_room))?;
            let (x, y) = (f32::from(glyph.position.x), f32::from(glyph.position.y));
            Some((grapheme, y.abs() > TOUCHING, x, x + kern * i as f32))
        })
        .collect();
    bases.sort_by(|a, b| (a.0, a.1).cmp(&(b.0, b.1)).then(a.2.total_cmp(&b.2)));
    bases.dedup_by_key(|base| base.0);
    let mut clusters: Vec<Cluster> = bases
        .into_iter()
        .map(|(grapheme, _, _, left)| Cluster { grapheme, rank: 0, left, right: left, strong: strong(&text[starts[grapheme]..]) })
        .collect();
    clusters.sort_by(|a, b| a.left.total_cmp(&b.left));
    let hanging = clusters.first().filter(|c| text[starts[c.grapheme]..].starts_with(char::is_whitespace));
    let end = width + hanging.map_or(0., |c| c.left.min(0.));
    for i in 0..clusters.len() {
        clusters[i].rank = i;
        clusters[i].right = clusters.get(i + 1).map_or(end.max(clusters[i].left), |next| next.left);
    }
    clusters.sort_by_key(|c| c.grapheme);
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

fn starts_right_to_left(text: &str) -> bool {
    text.chars().find(|&c| c.is_alphabetic() || matches!(c as u32, 0x61c | 0x200e | 0x200f)).is_some_and(is_right_to_left)
}

pub fn hung(cells: Vec<Stretch>, text: &str) -> Vec<Stretch> {
    let ink = text.trim_end().len();
    let (words, spaces) = cells.split_at(cells.partition_point(|c| c.range.start < ink));
    let opening = words.first().filter(|c| c.rtl && starts_right_to_left(text)).map(|c| c.right);
    let Some(start) = opening else { return cells };
    if words.iter().any(|c| c.right > start) || spaces.iter().any(|c| c.rtl || c.left < start) {
        return cells;
    }
    let end = words.iter().fold(start, |end, c| end.min(c.left));
    let past = |c: &Stretch| Stretch { range: c.range.clone(), left: end - (c.right - start), right: end - (c.left - start), rtl: true };
    words.iter().cloned().chain(spaces.iter().map(past)).collect()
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

    type Placed = (usize, f32, f32);

    fn painted(runs: &[&[Placed]], width: f32) -> LineLayout {
        let glyph = |&(index, x, y): &Placed| ShapedGlyph { id: GlyphId(0), position: point(px(x), px(y)), index, is_emoji: false };
        let mut shaped = vec![];
        for (font, glyphs) in runs.iter().enumerate() {
            shaped.push(ShapedRun { font_id: FontId(font), glyphs: glyphs.iter().map(glyph).collect() });
        }
        LineLayout { width: px(width), runs: shaped, ..Default::default() }
    }

    fn placed(glyphs: &[(usize, f32)], width: f32) -> LineLayout {
        let glyphs: Vec<Placed> = glyphs.iter().map(|&(index, x)| (index, x, 0.)).collect();
        painted(&[&glyphs[..]], width)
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
    fn a_space_painted_before_the_start_of_the_line_adds_no_room_at_its_end() {
        let hanging = cells("אב ", &placed(&[(4, -10.), (2, 0.), (0, 10.)], 30.), 0., 30.);
        assert_eq!(runs(&hanging), [(0..5, -10., 20., true)]);
        assert_eq!(offsets(&hanging, &[0, 2, 4, 5]), [20., 10., 0., -10.]);
        assert_eq!(hits(&hanging, &[-9., 1., 9., 11., 19., 25.]), [5, 4, 2, 2, 0, 0]);
        let spaced = cells("אב ", &placed(&[(4, -10.), (2, 0.), (0, 10.)], 30.), 2., 36.);
        assert_eq!(offsets(&spaced, &[0, 2, 4, 5]), [26., 14., 2., -10.]);
        let letter = cells("אב", &placed(&[(2, -1.), (0, 10.)], 20.), 0., 20.);
        assert_eq!(offsets(&letter, &[0, 2, 4]), [20., 10., -1.]);
    }

    #[test]
    fn spaces_painted_past_the_start_of_a_right_to_left_line_hang_at_its_end() {
        let hang = |text: &str, order: &[usize]| hung(even(text, order), text);
        let one = hang("אב ", &[2, 0, 4]);
        assert_eq!(runs(&one), [(0..5, -10., 20., true)]);
        assert_eq!(offsets(&one, &[0, 2, 4, 5]), [20., 10., 0., -10.]);
        assert_eq!(hits(&one, &[-9., 1., 9., 11., 19., 25.]), [5, 4, 2, 2, 0, 0]);
        let several = hang("אב  ", &[2, 0, 4, 5]);
        assert_eq!(runs(&several), [(0..6, -20., 20., true)]);
        assert_eq!(offsets(&several, &[0, 2, 4, 5, 6]), [20., 10., 0., -10., -20.]);
        let numbered = hang("אב 12 ", &[5, 6, 4, 2, 0, 7]);
        assert_eq!(runs(&numbered), [(0..5, 20., 50., true), (5..7, 0., 20., false), (7..8, -10., 0., true)]);
        let signed = hang("\u{200f}אב ", &[5, 3, 7]);
        assert_eq!(runs(&signed), [(0..8, -10., 20., true)]);
    }

    #[test]
    fn spaces_keep_their_painted_place_when_the_line_does_not_read_from_the_right() {
        let cases: [(&str, &[usize]); 11] = [
            ("אב ", &[4, 2, 0]),
            ("אב", &[2, 0]),
            ("אב  גד", &[8, 6, 5, 4, 2, 0]),
            ("ab ", &[0, 1, 2]),
            ("a אב ", &[0, 1, 4, 2, 6]),
            ("  אב ", &[0, 1, 4, 2, 6]),
            ("אב! ", &[2, 0, 4, 5]),
            ("(אב) ", &[0, 3, 1, 5, 6]),
            ("אב a ", &[2, 0, 4, 5, 6]),
            ("אב a גד ", &[2, 0, 4, 5, 6, 9, 7, 11]),
            ("\u{200e}אב ", &[5, 3, 7]),
        ];
        for (text, order) in cases {
            let cells = even(text, order);
            assert_eq!(hung(cells.clone(), text), cells, "{text:?}");
        }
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
        assert_eq!(runs(&vowelled), [(0..6, 0., 12., true)]);
        assert_eq!(offsets(&vowelled, &[0, 4, 6]), [12., 6., 0.]);
        let ending = cells("لاً", &placed(&[(0, 0.), (4, 3.)], 12.), 0., 12.);
        assert_eq!(runs(&ending), [(0..6, 0., 12., true)]);
        assert_eq!(offsets(&ending, &[0, 2, 6]), [12., 6., 0.]);
        let latin = cells("fiא", &placed(&[(0, 0.), (2, 10.)], 20.), 0., 20.);
        assert_eq!(offsets(&latin, &[0, 1, 2, 4]), [0., 5., 20., 10.]);
    }

    #[test]
    fn marks_do_not_move_or_split_their_letter_in_any_order() {
        let text = "שָל";
        let orders: [&[&[Placed]]; 7] = [
            &[&[(4, 0., 0.), (0, 10., 0.), (0, 14., 0.)]],
            &[&[(4, 0., 0.), (0, 14., 0.), (0, 10., 0.)]],
            &[&[(4, 0., 0.), (2, 8., 0.), (0, 10., 0.)]],
            &[&[(4, 0., 0.), (0, 10., 0.), (2, 13., 0.)]],
            &[&[(4, 0., 0.), (0, 8., 5.), (0, 10., 0.)]],
            &[&[(0, 14., 0.)], &[(4, 0., 0.), (0, 10., 0.)]],
            &[&[(4, 0., 3.), (0, 10., 6.), (0, 12., 9.)]],
        ];
        for order in orders {
            let cells = cells(text, &painted(order, 20.), 0., 20.);
            assert_eq!(runs(&cells), [(0..6, 0., 20., true)], "{order:?}");
            assert_eq!(offsets(&cells, &[0, 2, 4, 6]), [20., 10., 10., 0.], "{order:?}");
            assert_eq!(hits(&cells, &[1., 9., 11., 19.]), [6, 4, 4, 0], "{order:?}");
        }
    }

    #[test]
    fn glyphs_measured_on_linux_and_windows_keep_carets_at_their_letters() {
        let measured: [(&str, f32, &[Placed], &[(usize, f32)]); 8] = [
            (
                "שָׁלוֹם",
                28.951002,
                &[(12, 0., 0.), (8, 8.762002, 0.), (8, 9.958002, 0.), (6, 12.675002, 0.), (0, 19.461002, 0.), (0, 26.468002, 0.), (0, 22.412003, 0.)],
                &[(0, 28.951002), (6, 19.461002), (8, 12.675002), (12, 8.762002), (14, 0.)],
            ),
            (
                "שָׁלוֹם",
                29.865723,
                &[(12, 0., 0.), (8, 9.02002, 0.), (6, 12.504883, 0.), (0, 19.66504, 0.), (0, 23.041992, 0.)],
                &[(0, 29.865723), (6, 19.66504), (8, 12.504883), (12, 9.02002), (14, 0.)],
            ),
            (
                "مَرْحَبًا",
                37.91059,
                &[
                    (16, 0., 0.), (12, 3.0940027, 0.), (12, 7.566003, 0.897), (8, 16.003002, 0.), (8, 18.174002, 0.806),
                    (4, 24.310001, 0.), (4, 25.155, 1.417), (0, 29.081001, 0.), (0, 29.081001, 0.),
                ],
                &[(0, 37.91059), (4, 29.081001), (8, 24.310001), (12, 16.003002), (16, 3.0940027), (18, 0.)],
            ),
            (
                "مَرْحَبًا",
                29.389648,
                &[
                    (16, 0., 0.), (12, 3.2563477, 0.), (12, 3.1992188, 3.9799805), (8, 7.5981445, 0.), (8, 9.12793, 3.7895508),
                    (4, 15.196289, 0.), (4, 16.091309, 5.3828125), (2, 20.623535, 0.), (0, 20.623535, 0.),
                ],
                &[(0, 29.389648), (4, 20.623535), (8, 15.196289), (12, 7.5981445), (16, 3.2563477), (18, 0.)],
            ),
            ("لَا", 7.566, &[(0, 0., 0.), (0, 3.237, -3.328)], &[(0, 7.566), (4, 3.783), (6, 0.)]),
            ("لَا", 7.5981445, &[(4, 0., 0.), (0, 4.341797, 0.), (0, 4.2719727, 0.40625)], &[(0, 7.5981445), (4, 4.341797), (6, 0.)]),
            ("لا", 7.566, &[(0, 0., 0.)], &[(0, 7.566), (2, 3.783), (4, 0.)]),
            ("لا", 7.5981445, &[(2, 0., 0.), (0, 4.341797, 0.)], &[(0, 7.5981445), (2, 4.341797), (4, 0.)]),
        ];
        for (text, width, glyphs, carets) in measured {
            let cells = cells(text, &painted(&[glyphs], width), 0., width);
            let directions: Vec<_> = joined(&cells).map(|run| (run.range, run.rtl)).collect();
            assert_eq!(directions, [(0..text.len(), true)], "{text}");
            for &(index, x) in carets {
                let found = offset(&cells, index);
                assert!((found - x).abs() < 0.001, "{text} byte {index}: {found} is not {x}");
                assert_eq!(nearest(&cells, x), index, "{text} at {x}");
            }
        }
    }

    #[test]
    fn letter_spacing_follows_the_painted_glyphs() {
        let plain = cells("אב", &placed(&[(2, 0.), (0, 10.)], 20.), 2., 24.);
        assert_eq!(offsets(&plain, &[0, 2, 4]), [24., 12., 0.]);
        let marked = cells("שָל", &placed(&[(4, 0.), (0, 10.), (0, 13.)], 20.), 2., 26.);
        assert_eq!(offsets(&marked, &[0, 4, 6]), [26., 12., 0.]);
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
    fn direction_signs_leave_the_room_to_the_letter_painted_at_their_place() {
        let letters: [(usize, f32); 3] = [(4, 10.), (2, 20.), (0, 30.)];
        for tied in [[(8, 0.), (6, 0.)], [(6, 0.), (8, 0.)]] {
            let glyphs: Vec<_> = tied.into_iter().chain(letters).collect();
            let cells = cells("שלום\u{200f}", &placed(&glyphs, 40.), 0., 40.);
            assert_eq!(runs(&cells), [(0..11, 0., 40., true)], "{tied:?}");
            assert_eq!(offsets(&cells, &[0, 2, 4, 6, 8, 11]), [40., 30., 20., 10., 0., 0.], "{tied:?}");
            assert_eq!(hits(&cells, &[-5., 1., 9.]), [11, 8, 6], "{tied:?}");
        }
        let inner = cells("אב\u{200f}!", &placed(&[(7, 0.), (4, 5.), (2, 5.), (0, 15.)], 25.), 0., 25.);
        assert_eq!(runs(&inner), [(0..8, 0., 25., true)]);
        assert_eq!(offsets(&inner, &[0, 2, 4, 7, 8]), [25., 15., 5., 5., 0.]);
        let alone = cells("\u{200f}", &placed(&[(0, 0.)], 0.), 0., 0.);
        assert_eq!(runs(&alone), [(0..3, 0., 0., false)]);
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
