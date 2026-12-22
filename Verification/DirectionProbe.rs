    fn direction_probe(system: &Rc<WindowTextSystem>, text: &str) -> Line {
        let style = style(400., 0.);
        let run = TextRun {
            len: text.len(),
            font: style.font.clone(),
            color: style.color,
            background_color: None,
            underline: None,
            strikethrough: None,
        };
        let layout = system.layout_line(SharedString::from(text.to_owned()), px(style.size), &[run], None);
        let width = f32::from(layout.width);
        let segment = Segment { x: 0., width, start: 0, len: text.len(), layout: Some(layout), styles: vec![(text.len(), style)] };
        Line { range: 0..text.len(), width, segments: vec![segment] }
    }

    fn direction_extent(system: &Rc<WindowTextSystem>, text: &str) -> f32 {
        if text.is_empty() { 0. } else { direction_probe(system, text).width }
    }

    fn direction_order(line: &Line) -> Vec<usize> {
        let mut glyphs: Vec<_> = line
            .segments
            .iter()
            .filter_map(|s| s.layout.as_ref())
            .flat_map(|l| l.runs.iter())
            .flat_map(|r| r.glyphs.iter())
            .map(|g| (f32::from(g.position.x), g.index))
            .collect();
        glyphs.sort_by(|a, b| a.0.total_cmp(&b.0));
        glyphs.into_iter().map(|(_, index)| index).collect()
    }

    fn direction_report(name: &str, text: &str, line: &Line) {
        println!("{name}: width {} order {:?}", line.width, direction_order(line));
        for index in text.char_indices().map(|(i, _)| i).chain([text.len()]) {
            let caret = line.segments[0].layout.as_ref().and_then(|l| l.caret_bounds_for_index(index, px(20.)));
            println!("{name} byte {index}: x {} gpui {:?}", line.x(index), caret.map(|b| f32::from(b.origin.x)));
        }
        for step in -1..=9 {
            let x = line.width * step as f32 / 8.;
            println!("{name} click {x}: byte {}", line.index(x));
        }
    }

    fn assert_near(actual: f32, expected: f32, what: &str) {
        assert!((actual - expected).abs() <= 1., "{what}: {actual} vs {expected}");
    }

    #[test]
    fn shaping_controls_keep_latin_order_and_reverse_hebrew() {
        let system = system();
        let latin = direction_probe(&system, "abc");
        direction_report("latin", "abc", &latin);
        assert_eq!(direction_order(&latin), [0, 1, 2]);
        for index in 0..=3 {
            assert_near(latin.x(index), direction_extent(&system, &"abc"[..index]), "latin caret");
            assert_eq!(latin.index(latin.x(index)), index);
        }
        let text = "שלום";
        let hebrew = direction_probe(&system, text);
        direction_report("hebrew control", text, &hebrew);
        assert!(hebrew.width > 4.);
        assert_eq!(direction_order(&hebrew), [6, 4, 2, 0]);
    }

    #[test]
    fn hebrew_hit_uses_caret_edges() {
        let system = system();
        let text = "שלום";
        let hebrew = direction_probe(&system, text);
        assert_eq!(hebrew.index(0.1), text.len());
        assert_eq!(hebrew.index(hebrew.width - 0.1), 0);
    }

    #[test]
    fn hebrew_caret_moves_left_as_the_offset_grows() {
        let system = system();
        let text = "שלום";
        let line = direction_probe(&system, text);
        direction_report("hebrew", text, &line);
        for index in [0, 2, 4, 6, 8] {
            let expected = line.width - direction_extent(&system, &text[..index]);
            assert_near(line.x(index), expected, &format!("hebrew byte {index}"));
        }
        assert_near(line.x(line.index(0.1)), 0., "caret after a click at the left edge");
        assert_eq!(line.index(-10.), text.len());
        assert_eq!(line.index(line.width + 10.), 0);
    }

    #[test]
    fn mixed_line_caret_follows_each_direction() {
        let system = system();
        let hebrew = "שלום";
        let text = format!("abc{hebrew}def");
        let line = direction_probe(&system, &text);
        direction_report("mixed", &text, &line);
        assert_eq!(direction_order(&line), [0, 1, 2, 9, 7, 5, 3, 11, 12, 13]);
        let left = direction_extent(&system, "abc");
        let right = left + direction_extent(&system, hebrew);
        assert_near(line.x(1), direction_extent(&system, "a"), "mixed byte 1");
        assert_near(line.x(12), right + direction_extent(&system, "d"), "mixed byte 12");
        for index in [5, 7, 9] {
            let expected = right - direction_extent(&system, &hebrew[..index - 3]);
            assert_eq!(line.index(expected), index);
            assert_near(line.x(index), expected, &format!("mixed byte {index}"));
        }
        for index in [3, 11] {
            let x = line.x(index);
            assert!((x - left).abs() <= 1. || (x - right).abs() <= 1., "mixed byte {index}: {x} not at {left} or {right}");
        }
    }
