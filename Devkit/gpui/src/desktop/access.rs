use super::window::settle;
use gpui::{
    A11ySubtreeBuilder, AccessibleAction, App, Bounds, Div, Element, ElementId, GlobalElementId, InspectorElementId, LayoutId, Pixels, Role, Stateful, Toggled, Window,
    accesskit::{ActionData, CustomAction, Node, NodeId, Rect},
};
use safer_ffi::prelude::*;
use std::cell::{Cell, RefCell};

const DISABLED: u32 = 1;
const CHECKABLE: u32 = 1 << 1;
const CHECKED: u32 = 1 << 2;
const SELECTABLE: u32 = 1 << 3;
const SELECTED: u32 = 1 << 4;
const PRESS: u32 = 1 << 5;
const MENU: u32 = 1 << 6;
const ADJUST: u32 = 1 << 7;
const RANGE: u32 = 1 << 8;
const FOCUS: u32 = 1 << 9;
const FOCUSED: u32 = 1 << 10;
const EDIT: u32 = 1 << 11;
const REVEAL: u32 = 1 << 12;

const ACTIONS: [(u32, AccessibleAction); 8] = [
    (PRESS, AccessibleAction::Click),
    (MENU, AccessibleAction::ShowContextMenu),
    (ADJUST, AccessibleAction::Increment),
    (ADJUST, AccessibleAction::Decrement),
    (FOCUS, AccessibleAction::Focus),
    (EDIT, AccessibleAction::SetValue),
    (REVEAL, AccessibleAction::ScrollIntoView),
    (0, AccessibleAction::CustomAction),
];

const ROLES: [Role; 20] = [
    Role::Group,
    Role::Button,
    Role::CheckBox,
    Role::RadioButton,
    Role::Label,
    Role::Link,
    Role::Image,
    Role::Slider,
    Role::ProgressIndicator,
    Role::Meter,
    Role::TextInput,
    Role::MultilineTextInput,
    Role::SearchInput,
    Role::PasswordInput,
    Role::RadioGroup,
    Role::Row,
    Role::MenuItem,
    Role::TabList,
    Role::Tab,
    Role::Switch,
];

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, PartialEq)]
pub struct LoomAccessNode {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    role: u32,
    flags: u32,
    value: f64,
    low: f64,
    high: f64,
}

#[derive(Clone, PartialEq)]
struct Item {
    key: (u64, u32),
    info: LoomAccessNode,
    label: String,
    value: String,
    help: String,
    actions: Vec<String>,
}

type Perform = extern "C" fn(u64, u32, u32, f64, char_p::Raw);

#[derive(Default)]
struct Tree {
    active: bool,
    scale: f64,
    items: Vec<Item>,
    ids: Vec<NodeId>,
    shown: Vec<Item>,
}

thread_local! {
    static PERFORM: Cell<Option<Perform>> = const { Cell::new(None) };
    static TREE: RefCell<Tree> = RefCell::default();
}

pub fn begin(window: &Window) {
    TREE.with_borrow_mut(|tree| {
        tree.active = window.is_a11y_active();
        tree.scale = f64::from(window.scale_factor());
        tree.items.clear();
    });
}

pub fn reset() {
    TREE.with_borrow_mut(|tree| *tree = Tree::default());
}

pub fn changed() -> bool {
    TREE.with_borrow(|tree| tree.active && tree.items != tree.shown)
}

fn node(item: &Item, scale: f64) -> Node {
    let info = item.info;
    let has = |flag: u32| info.flags & flag != 0;
    let mut node = Node::new(ROLES.get(info.role as usize).copied().unwrap_or(Role::Group));
    let (x, y) = (f64::from(info.x), f64::from(info.y));
    node.set_bounds(Rect::new(x * scale, y * scale, (x + f64::from(info.w)) * scale, (y + f64::from(info.h)) * scale));
    if info.role == 4 {
        node.set_value(item.label.as_str());
    } else {
        if !item.label.is_empty() {
            node.set_label(item.label.as_str());
        }
        if !item.value.is_empty() {
            node.set_value(item.value.as_str());
        }
    }
    if !item.help.is_empty() {
        node.set_description(item.help.as_str());
    }
    if has(DISABLED) {
        node.set_disabled();
    }
    if has(CHECKABLE) {
        node.set_toggled(if has(CHECKED) { Toggled::True } else { Toggled::False });
    }
    if has(SELECTABLE) {
        node.set_selected(has(SELECTED));
    }
    if has(RANGE) {
        node.set_numeric_value(info.value);
        node.set_min_numeric_value(info.low);
        node.set_max_numeric_value(info.high);
    }
    for (flag, action) in ACTIONS {
        if has(flag) {
            node.add_action(action);
        }
    }
    if !item.actions.is_empty() {
        node.add_action(AccessibleAction::CustomAction);
        node.set_custom_actions(
            item.actions.iter().enumerate().map(|(id, name)| CustomAction { id: id as i32, description: name.clone() }).collect::<Vec<_>>(),
        );
    }
    node
}

fn describe(builder: &mut A11ySubtreeBuilder) {
    TREE.with_borrow_mut(|tree| {
        tree.ids.clear();
        for item in &tree.items {
            let id = builder.synthetic_node_id(item.key);
            builder.push_child(id, node(item, tree.scale));
            if item.info.flags & FOCUSED != 0 {
                builder.parent_node().set_active_descendant(id);
            }
            tree.ids.push(id);
        }
        tree.shown.clone_from(&tree.items);
    });
}

fn perform((id, part): (u64, u32), code: u32, value: f64, text: &str) {
    let Some(perform) = PERFORM.get() else { return };
    let Ok(text) = char_p::Box::try_from(text.replace('\0', "")) else { return };
    perform(id, part, code, value, text.as_ref().into());
}

fn listen(window: &mut Window) {
    let targets: Vec<_> = TREE.with_borrow(|tree| {
        tree.ids.iter().zip(&tree.items).map(|(id, item)| (*id, item.key, item.info.flags, !item.actions.is_empty())).collect()
    });
    for (id, key, flags, named) in targets {
        for (code, (flag, action)) in ACTIONS.into_iter().enumerate() {
            if flags & flag == 0 && !(named && action == AccessibleAction::CustomAction) {
                continue;
            }
            window.on_a11y_action(id, action, move |data, window, cx| {
                let (value, text) = match data {
                    Some(ActionData::NumericValue(value)) => (*value, ""),
                    Some(ActionData::CustomAction(index)) => (f64::from(*index), ""),
                    Some(ActionData::Value(text)) => (f64::NAN, &**text),
                    _ => (f64::NAN, ""),
                };
                perform(key, code as u32, value, text);
                settle(window, cx);
            });
        }
    }
}

pub struct Described(pub Stateful<Div>);

impl Element for Described {
    type RequestLayoutState = <Stateful<Div> as Element>::RequestLayoutState;
    type PrepaintState = <Stateful<Div> as Element>::PrepaintState;

    fn id(&self) -> Option<ElementId> {
        self.0.id()
    }

    fn source_location(&self) -> Option<&'static std::panic::Location<'static>> {
        self.0.source_location()
    }

    fn a11y_role(&self) -> Option<Role> {
        Some(Role::Group)
    }

    fn a11y_synthetic_children(&mut self, _: &mut Self::PrepaintState, builder: &mut A11ySubtreeBuilder) {
        describe(builder);
    }

    fn request_layout(
        &mut self,
        id: Option<&GlobalElementId>,
        inspector: Option<&InspectorElementId>,
        window: &mut Window,
        cx: &mut App,
    ) -> (LayoutId, Self::RequestLayoutState) {
        self.0.request_layout(id, inspector, window, cx)
    }

    fn prepaint(
        &mut self,
        id: Option<&GlobalElementId>,
        inspector: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        layout: &mut Self::RequestLayoutState,
        window: &mut Window,
        cx: &mut App,
    ) -> Self::PrepaintState {
        self.0.prepaint(id, inspector, bounds, layout, window, cx)
    }

    fn paint(
        &mut self,
        id: Option<&GlobalElementId>,
        inspector: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        layout: &mut Self::RequestLayoutState,
        prepaint: &mut Self::PrepaintState,
        window: &mut Window,
        cx: &mut App,
    ) {
        listen(window);
        self.0.paint(id, inspector, bounds, layout, prepaint, window, cx);
    }
}

#[ffi_export]
pub fn loom_host_access(perform: Perform) {
    PERFORM.set(Some(perform));
}

#[ffi_export]
pub fn loom_access_active() -> bool {
    TREE.with_borrow(|tree| tree.active)
}

#[ffi_export]
pub fn loom_access_node(id: u64, part: u32, info: LoomAccessNode, label: char_p::Ref<'_>, value: char_p::Ref<'_>, help: char_p::Ref<'_>) {
    let own = |text: char_p::Ref<'_>| text.to_str().to_owned();
    let item = Item { key: (id, part), info, label: own(label), value: own(value), help: own(help), actions: Vec::new() };
    TREE.with_borrow_mut(|tree| tree.items.push(item));
}

#[ffi_export]
pub fn loom_access_action(name: char_p::Ref<'_>) {
    TREE.with_borrow_mut(|tree| {
        if let Some(item) = tree.items.last_mut() {
            item.actions.push(name.to_str().to_owned());
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::desktop::surface;

    fn sample_item() -> Item {
        Item {
            key: (7, 0),
            info: LoomAccessNode { x: 0., y: 0., w: 40., h: 20., role: 1, flags: PRESS, value: 0., low: 0., high: 0. },
            label: "Send".into(),
            value: String::new(),
            help: String::new(),
            actions: Vec::new(),
        }
    }

    #[test]
    fn surface_recycle_clears_accessibility_tree() {
        let item = sample_item();
        TREE.with_borrow_mut(|tree| {
            tree.active = true;
            tree.scale = 2.0;
            tree.items = vec![item.clone()];
            tree.shown = vec![item.clone()];
        });
        assert!(!changed());
        surface::recycle();
        assert!(!loom_access_active());
        TREE.with_borrow_mut(|tree| {
            assert!(tree.items.is_empty());
            assert!(tree.shown.is_empty());
            assert!(tree.ids.is_empty());
            tree.active = true;
            tree.items = vec![item];
        });
        assert!(changed());
        surface::recycle();
    }
}
