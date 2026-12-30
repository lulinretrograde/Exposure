//! The toast and the thumbnail: small panels that never take the keyboard from the app in front.

use crate::engine::{self, Json};
use crate::style::style;
use coffee::json::Value;
use coffee::*;

pub struct Toast {
    pub title: String,
    pub detail: String,
    pub action: String,
}

impl View for Toast {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let st = style(cx);
        row()
            .size_full()
            .px(14)
            .gap(12)
            .items_center()
            .bg(st.window)
            .rounded(10)
            .border(1.0, st.line)
            .child(
                col()
                    .grow()
                    .gap(2)
                    .child(text(&self.title).size(13).weight(600).color(st.text))
                    .child((!self.detail.is_empty()).then(|| text(&self.detail).size(12).color(st.secondary).lines(3))),
            )
            .child((!self.action.is_empty()).then(|| {
                native::button(&self.action).key("action").on_change(|_: &mut Toast, _, _| engine::later("toast-action", ""))
            }))
    }
}

pub fn toast(v: &Value, cx: &mut Cx) -> (WindowId, Entity<Toast>) {
    let toast = Toast { title: v.str("title").into(), detail: v.str("detail").into(), action: v.str("action").into() };
    // Two points of slack: a line laid out at exactly its own width may still wrap.
    let detail = if toast.detail.is_empty() { size(0.0, 0.0) } else { text_size(&toast.detail, 12.0, 320.0, Font::SYSTEM) };
    let mut inner = (text_width(&toast.title, 13.0, 600, Font::SYSTEM) + 2.0).max(detail.w + 2.0);
    if v.on("sticky") {
        // Progress text changes while the toast is up.
        inner = inner.max(240.0);
    }
    let line = text_size("X", 12.0, 320.0, Font::SYSTEM).h;
    let button = if toast.action.is_empty() { 0.0 } else { 12.0 + text_width(&toast.action, 13.0, 400, Font::SYSTEM) + 30.0 };
    let (w, h) = ((inner + 30.0 + button).ceil(), (38.0 + detail.h.min(line * 3.0) + if detail.h > 0.0 { 2.0 } else { 0.0 }).ceil());
    let s = engine::read("screen", "");
    let x = s.num("x") as f32 + (s.num("w") as f32 - w) / 2.0;
    let view = cx.new(toast);
    (panel(x, s.num("y") as f32 + 12.0, w, h, view, cx), view)
}

pub struct Thumbnail {
    path: String,
    from: Point,
    dragged: bool,
}

const BAR: f32 = 34.0;

pub fn thumbnail(v: &Value, cx: &mut Cx) -> WindowId {
    let (w, h) = ((v.num("w") as f32).max(210.0), v.num("h") as f32 + BAR);
    let s = engine::read("screen", "");
    let (x, y) = (s.num("x") + s.num("w"), s.num("y") + s.num("h"));
    let view = cx.new(Thumbnail { path: v.str("path").into(), from: pt(0.0, 0.0), dragged: false });
    panel(x as f32 - w - 20.0, y as f32 - h - 20.0, w, h, view, cx)
}

fn panel<V: View>(x: f32, y: f32, w: f32, h: f32, view: Entity<V>, cx: &mut Cx) -> WindowId {
    let id = cx.window(Window::new("Exposure").borderless().size(w, h).position(x, y).activate(false), view);
    engine::float(cx.ns_window(id));
    id
}

impl View for Thumbnail {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let st = style(cx);
        let buttons = [
            ("copy", "doc.on.doc", "Copy"),
            ("save", "square.and.arrow.down", "Save"),
            ("ocr", "text.viewfinder", "Copy text"),
            ("pin", "pin", "Pin"),
            ("upload", "icloud.and.arrow.up", "Upload"),
            ("edit", "pencil", "Edit"),
            ("close", "xmark", "Close"),
        ];
        col()
            .size_full()
            .bg(st.window)
            .rounded(10)
            .border(1.0, st.line)
            .clip()
            .child(
                image(self.path.as_str())
                    .key("image")
                    .contain()
                    .w_full()
                    .grow()
                    .label("Capture")
                    .tooltip("Drag to another app, or click to edit")
                    .on_drag(|this: &mut Thumbnail, e, cx| match e.phase {
                        Phase::Began => (this.from, this.dragged) = (e.pos, false),
                        Phase::Changed if !this.dragged && (e.pos.x - this.from.x).hypot(e.pos.y - this.from.y) > 4.0 => {
                            this.dragged = true;
                            engine::call("thumbnail-drag", "");
                            cx.cancel_drag();
                        }
                        _ => {}
                    })
                    .on_click(|_: &mut Thumbnail, _, _| engine::later("thumbnail", "edit")),
            )
            .child(row().w_full().h(BAR).shrink(0.0).children(buttons.map(|(id, icon, label)| {
                button(symbol(icon).size(13).color(st.secondary))
                    .key(id)
                    .grow()
                    .h_full()
                    .items_center()
                    .justify_center()
                    .label(label)
                    .tooltip(label)
                    .on_click(move |_: &mut Thumbnail, _, _| engine::later("thumbnail", id))
            })))
    }
}
