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
