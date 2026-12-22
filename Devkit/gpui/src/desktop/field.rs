use super::window::settle;
use gpui::{
    App, Bounds, Div, FocusHandle, InputHandler, InteractiveElement, Pixels, Point, Stateful, UTF16Selection, Window, bounds,
    point, px, size,
};
use safer_ffi::prelude::*;
use std::{
    cell::{Cell, RefCell},
    ops::Range,
};

const NONE: u32 = u32::MAX;

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy)]
pub struct LoomHostRect {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    found: bool,
}

#[derive(Clone, Copy)]
struct Hooks {
    edit: extern "C" fn(u32, u32, u32, u32, char_p::Raw, u32, u32),
    rect: extern "C" fn(u32, u32, u32) -> LoomHostRect,
    index: extern "C" fn(u32, f32, f32) -> u32,
}

#[derive(Clone, Default, PartialEq)]
struct Field {
    session: u32,
    text: String,
    secure: bool,
    anchor: usize,
    caret: usize,
    marked: Option<Range<usize>>,
    rect: Bounds<Pixels>,
}

#[derive(Default)]
struct Native {
    root: Option<FocusHandle>,
    focus: Option<FocusHandle>,
    seen: Field,
    placed: Bounds<Pixels>,
}

thread_local! {
    static HOOKS: Cell<Option<Hooks>> = const { Cell::new(None) };
    static FIELD: RefCell<Field> = RefCell::default();
    static NATIVE: RefCell<Native> = RefCell::default();
}

pub fn range(start: u32, end: u32) -> Option<Range<usize>> {
    (start != NONE && start <= end).then_some(start as usize..end as usize)
}

fn ends(range: Option<Range<usize>>) -> (u32, u32) {
    let unit = |v: usize| u32::try_from(v).unwrap_or(NONE - 1).min(NONE - 1);
    range.map_or((NONE, NONE), |r| (unit(r.start), unit(r.end)))
}

fn edit(kind: u32, session: u32, range: Option<Range<usize>>, text: &str, selected: Option<Range<usize>>) {
    let Some(hooks) = HOOKS.get().filter(|_| session != 0) else { return };
    let Ok(text) = char_p::Box::try_from(text.replace('\0', "")) else { return };
    let ((start, end), (from, to)) = (ends(range), ends(selected));
    (hooks.edit)(kind, session, start, end, text.as_ref().into(), from, to);
}

pub fn slice(text: &str, range: Range<usize>) -> (Range<usize>, String) {
    if range.start >= range.end {
        let mut at = 0;
        for c in text.chars() {
            let next = at + c.len_utf16();
            if range.start < next {
                return (at..at, String::new());
            }
            at = next;
        }
        return (at..at, String::new());
    }
    let (mut at, mut from, mut to) = (0, None, 0);
    let mut out = String::new();
    for c in text.chars() {
        let next = at + c.len_utf16();
        if next > range.start && at < range.end {
            from.get_or_insert(at);
            to = next;
            out.push(c);
        }
        at = next;
    }
    let from = from.unwrap_or(range.start.min(at));
    (from..to.max(from), out)
}

pub fn start(root: &FocusHandle) {
    NATIVE.with_borrow_mut(|n| *n = Native { root: Some(root.clone()), ..Default::default() });
}

pub fn reset() {
    FIELD.with_borrow_mut(|f| *f = Field::default());
    NATIVE.with_borrow_mut(|n| *n = Native::default());
}

pub fn track(div: Div) -> Stateful<Div> {
    let div = div.id("field");
    match NATIVE.with_borrow(|n| n.focus.clone()) {
        Some(focus) => div.track_focus(&focus),
        None => div,
    }
}

pub fn paste(text: &str) {
    edit(4, FIELD.with_borrow(|f| f.session), None, text, None);
}

pub fn attend(window: &mut Window, cx: &mut App) {
    let now = FIELD.with_borrow(Field::clone);
    let (seen, focus, root) = NATIVE.with_borrow_mut(|n| (std::mem::replace(&mut n.seen, now.clone()), n.focus.clone(), n.root.clone()));
    if seen.session != now.session {
        let focus = (now.session != 0).then(|| cx.focus_handle());
        NATIVE.with_borrow_mut(|n| n.focus = focus.clone());
        if let Some(target) = focus.or(root) {
            window.focus(&target, cx);
        }
        window.refresh();
    } else if let Some(focus) = focus {
        if seen.text != now.text {
            window.notify_text_input_changed(&focus);
        } else if (seen.anchor, seen.caret, &seen.marked) != (now.anchor, now.caret, &now.marked) {
            window.notify_text_selection_changed(&focus);
        }
    }
}

pub fn active() -> bool {
    FIELD.with_borrow(|f| f.session != 0)
}

pub fn moved() -> bool {
    FIELD.with_borrow(|f| NATIVE.with_borrow(|n| f.session != n.seen.session || f.session != 0 && f.rect != n.placed))
}

pub fn install(window: &mut Window, cx: &mut App) {
    let (session, rect) = FIELD.with_borrow(|f| (f.session, f.rect));
    let Some(focus) = NATIVE.with_borrow(|n| n.focus.clone().filter(|_| session != 0 && n.seen.session == session)) else { return };
    window.handle_input(&focus, Session(session), cx);
    if NATIVE.with_borrow_mut(|n| std::mem::replace(&mut n.placed, rect)) != rect {
        window.invalidate_character_coordinates();
    }
}

#[cfg(feature = "capture")]
pub fn replay(kind: u32, text: &str, selected: Option<Range<usize>>, window: &mut Window, cx: &mut App) {
    let mut session = Session(FIELD.with_borrow(|f| f.session));
    match kind {
        0 => session.replace_text_in_range(None, text, window, cx),
        1 => session.replace_and_mark_text_in_range(None, text, selected, window, cx),
        _ => session.unmark_text(window, cx),
    }
}

struct Session(u32);

impl Session {
    fn read<T>(&self, f: impl FnOnce(&Field) -> T) -> Option<T> {
        FIELD.with_borrow(|field| (field.session == self.0).then(|| f(field)))
    }

    fn apply(&self, kind: u32, range: Option<Range<usize>>, text: &str, selected: Option<Range<usize>>, window: &mut Window, cx: &mut App) {
        if self.read(|_| ()).is_none() {
            return;
        }
        edit(kind, self.0, range, text, selected);
        if let Some(now) = self.read(Field::clone) {
            NATIVE.with_borrow_mut(|n| {
                if n.seen.session == self.0 {
                    n.seen = now;
                }
            });
        }
        settle(window, cx);
    }
}

impl InputHandler for Session {
    fn selected_text_range(&mut self, _: bool, _: &mut Window, _: &mut App) -> Option<UTF16Selection> {
        self.read(|f| UTF16Selection { range: f.anchor.min(f.caret)..f.anchor.max(f.caret), reversed: f.caret < f.anchor })
    }

    fn marked_text_range(&mut self, _: &mut Window, _: &mut App) -> Option<Range<usize>> {
        self.read(|f| f.marked.clone()).flatten()
    }

    fn text_for_range(&mut self, range: Range<usize>, adjusted: &mut Option<Range<usize>>, _: &mut Window, _: &mut App) -> Option<String> {
        let (found, text) = self.read(|f| (!f.secure).then(|| slice(&f.text, range))).flatten()?;
        *adjusted = Some(found);
        Some(text)
    }

    fn replace_text_in_range(&mut self, range: Option<Range<usize>>, text: &str, window: &mut Window, cx: &mut App) {
        self.apply(0, range, text, None, window, cx);
    }

    fn replace_and_mark_text_in_range(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        selected: Option<Range<usize>>,
        window: &mut Window,
        cx: &mut App,
    ) {
        self.apply(1, range, text, selected, window, cx);
    }

    fn unmark_text(&mut self, window: &mut Window, cx: &mut App) {
        self.apply(2, None, "", None, window, cx);
    }

    fn bounds_for_range(&mut self, range: Range<usize>, _: &mut Window, _: &mut App) -> Option<Bounds<Pixels>> {
        let hooks = HOOKS.get()?;
        let (start, end) = ends(Some(range));
        let rect = (hooks.rect)(self.0, start, end);
        rect.found.then(|| bounds(point(px(rect.x), px(rect.y)), size(px(rect.w), px(rect.h))))
    }

    fn character_index_for_point(&mut self, at: Point<Pixels>, _: &mut Window, _: &mut App) -> Option<usize> {
        let index = (HOOKS.get()?.index)(self.0, at.x.into(), at.y.into());
        (index != NONE).then_some(index as usize)
    }

    fn set_selected_text_range(&mut self, range: Range<usize>, window: &mut Window, cx: &mut App) {
        self.apply(3, Some(range), "", None, window, cx);
    }

    fn text_length_utf16(&mut self, _: &mut Window, _: &mut App) -> Option<usize> {
        self.read(|f| (!f.secure).then(|| f.text.encode_utf16().count())).flatten()
    }

    fn accepts_text_input(&mut self, _: &mut Window, _: &mut App) -> bool {
        self.read(|f| !f.secure).unwrap_or(false)
    }

    fn prefers_ime_for_printable_keys(&mut self, window: &mut Window, cx: &mut App) -> bool {
        self.accepts_text_input(window, cx)
    }
}

#[ffi_export]
pub fn loom_host_text_input(
    edit: extern "C" fn(u32, u32, u32, u32, char_p::Raw, u32, u32),
    rect: extern "C" fn(u32, u32, u32) -> LoomHostRect,
    index: extern "C" fn(u32, f32, f32) -> u32,
) {
    HOOKS.set(Some(Hooks { edit, rect, index }));
}

#[ffi_export]
pub fn loom_host_field(
    session: u32,
    text: char_p::Ref<'_>,
    secure: bool,
    anchor: u32,
    caret: u32,
    marked_start: u32,
    marked_end: u32,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
) {
    let rect = bounds(point(px(x), px(y)), size(px(w), px(h)));
    let marked = range(marked_start, marked_end);
    let text = text.to_str().to_owned();
    FIELD.set(Field { session, text, secure, anchor: anchor as usize, caret: caret as usize, marked, rect });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(feature = "capture")]
    #[test]
    fn paste_without_text_does_not_send_a_composition_cancel() {
        use gpui::{ClipboardItem, Image, TestAppContext, TestDispatcher};

        thread_local! {
            static EDITS: Cell<u32> = const { Cell::new(0) };
            static KIND: Cell<Option<u32>> = const { Cell::new(None) };
        }
        extern "C" fn edited(kind: u32, _: u32, _: u32, _: u32, _: char_p::Raw, _: u32, _: u32) {
            KIND.set(Some(kind));
            EDITS.set(EDITS.get() + 1);
        }
        extern "C" fn rect(_: u32, _: u32, _: u32) -> LoomHostRect {
            LoomHostRect { x: 0., y: 0., w: 1., h: 16., found: true }
        }
        extern "C" fn index(_: u32, _: f32, _: f32) -> u32 { NONE }

        let mut cx = TestAppContext::build_with_text_system(TestDispatcher::new(0), None, gpui_platform::current_text_system());
        loom_host_text_input(edited, rect, index);
        loom_host_field(1, c"aにほんb".into(), false, 2, 2, 1, 4, 0., 0., 1., 16.);
        let window = cx.open_window(size(px(420.), px(560.)), super::super::window::screen_view);
        cx.run_until_parked();
        let paste = if cfg!(target_os = "macos") { "cmd-v" } else { "ctrl-v" };
        cx.simulate_keystrokes(window.into(), paste);
        cx.write_to_clipboard(ClipboardItem::new_image(&Image::empty()));
        cx.simulate_keystrokes(window.into(), paste);
        assert_eq!(EDITS.get(), 0);
        cx.write_to_clipboard(ClipboardItem::new_string("日本".into()));
        cx.simulate_keystrokes(window.into(), paste);
        assert_eq!(EDITS.get(), 1);
        assert_eq!(KIND.get(), Some(4));
    }

    #[test]
    fn slices_by_utf16_units_without_splitting_characters() {
        let text = "a😀e\u{301}日";
        assert_eq!(slice(text, 0..1), (0..1, "a".into()));
        assert_eq!(slice(text, 2..3), (1..3, "😀".into()));
        assert_eq!(slice(text, 1..4), (1..4, "😀e".into()));
        assert_eq!(slice(text, 5..99), (5..6, "日".into()));
        assert_eq!(slice(text, 99..100), (6..6, String::new()));
    }

    #[test]
    fn empty_ranges_stay_empty_and_align_to_character_boundaries() {
        let text = "a😀e\u{301}日";
        assert_eq!(slice(text, 0..0), (0..0, String::new()));
        assert_eq!(slice(text, 1..1), (1..1, String::new()));
        assert_eq!(slice(text, 2..2), (1..1, String::new()));
        assert_eq!(slice(text, 3..3), (3..3, String::new()));
        assert_eq!(slice(text, 2..1), (1..1, String::new()));
        assert_eq!(slice(text, 6..6), (6..6, String::new()));
        assert_eq!(slice(text, 99..99), (6..6, String::new()));
    }

    #[test]
    fn ranges_round_trip_through_the_c_interface() {
        assert_eq!(ends(None), (NONE, NONE));
        assert_eq!(range(NONE, NONE), None);
        assert_eq!(range(3, 2), None);
        assert_eq!(range(2, 5), Some(2..5));
        assert_eq!(ends(Some(2..5)), (2, 5));
        assert_eq!(ends(Some(0..usize::MAX)), (0, NONE - 1));
    }
}
