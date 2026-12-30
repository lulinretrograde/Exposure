//! The editor window: Coffee draws the toolbar, the options row and the status bar around the Swift canvas.

use crate::engine::{self, Json};
use crate::style::style;
use coffee::json::Value;
use coffee::*;

const TOOLS: [(&str, &str, &str); 11] = [
    ("select", "crop", "Select (V)"),
    ("arrow", "arrow.up.right", "Arrow (X)"),
    ("line", "line.diagonal", "Line (N)"),
    ("rect", "rectangle", "Rectangle (R)"),
    ("oval", "circle", "Oval (O)"),
    ("text", "text.bubble", "Text (T)"),
    ("freehand", "scribble", "Freehand (F)"),
    ("highlighter", "highlighter", "Highlighter (H)"),
    ("spotlight", "light.max", "Spotlight (S)"),
    ("counter", "1.circle", "Counter (C)"),
    ("magnifier", "plus.magnifyingglass", "Magnifier (M)"),
];

const ACTIONS: [(&str, &str, &str); 7] = [
    ("ocr", "text.viewfinder", "Copy Text"),
    ("background", "rectangle.inset.filled", "Background"),
    ("pin", "pin", "Pin"),
    ("upload", "icloud.and.arrow.up", "Upload"),
    ("share", "square.and.arrow.up", "Share"),
    ("copy", "doc.on.doc", "Copy"),
    ("save", "square.and.arrow.down", "Save"),
];

const COLORS: [&str; 8] = ["Red", "Orange", "Yellow", "Green", "Blue", "Grey", "Black", "White"];
const WIDTHS: [(&str, f64); 4] = [("Thin", 2.0), ("Regular", 4.0), ("Bold", 6.0), ("Heavy", 9.0)];
const FILLS: [(&str, &str); 3] = [("Outline", "outline"), ("Filled", "filled"), ("Translucent", "translucent")];

pub struct Editor {
    pub tools: Value,
    pub palette: Vec<String>,
    pub status: Entity<Status>,
}

/// A view of its own: it changes with every mouse move, the rest of the window does not.
pub struct Status(pub Value);

pub fn toolbar(e: &Entity<Editor>) -> Toolbar {
    let mut bar = Toolbar::new();
    for (id, symbol, label) in TOOLS {
        bar = bar
            .item(id, symbol, label, e, move |_: &mut Editor, _, _| engine::later("tool", id))
            .selected(e, move |e: &Editor| e.tools.str("tool") == id);
    }
    bar = bar.flexible_space();
    for (id, symbol, label) in ACTIONS {
        bar = bar.item(id, symbol, label, e, move |_: &mut Editor, _, _| engine::later("command", id));
    }
    bar
}

impl View for Editor {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let st = style(cx);
        let color = self.tools.str("color").to_string();
        let width = self.tools.num("width");
        let nearest = (0..WIDTHS.len()).min_by(|&a, &b| (WIDTHS[a].1 - width).abs().total_cmp(&(WIDTHS[b].1 - width).abs())).unwrap_or(1);
        let fill = FILLS.iter().position(|f| f.1 == self.tools.str("fill")).unwrap_or(0);
        let object = self.tools.on("object");

        let swatches = self.palette.iter().enumerate().map(|(i, hex)| {
            let chosen = *hex == color;
            let pick = hex.clone();
            row()
                .key(format!("color-{i}"))
                .p(2)
                .rounded_full()
                .border(2.0, if chosen { st.accent } else { Color::TRANSPARENT })
                .label(COLORS.get(i).copied().unwrap_or("Colour"))
                .tooltip(COLORS.get(i).copied().unwrap_or("Colour"))
                .child(row().w(14).h(14).rounded_full().bg(Color::parse_hex(hex).unwrap_or(Color::BLACK)).border(1.0, st.line))
                .on_click(move |_: &mut Editor, _, _| engine::later("color", pick.clone()))
        });

        let options = row()
            .w_full()
            .h(36)
            .shrink(0.0)
            .px(12)
            .gap(14)
            .items_center()
            .bg(st.window)
            .border_b(1.0, st.line)
            .child(row().gap(2).items_center().children(swatches))
            .child(
                native::color_well(Color::parse_hex(&color).unwrap_or(Color::BLACK))
                    .key("well")
                    .w(38)
                    .h(22)
                    .label("Other colour")
                    .on_change(|_: &mut Editor, e, _| engine::later("color", e.text.get(..7).unwrap_or(e.text))),
            )
            .child(native::segmented(&WIDTHS.map(|w| w.0), nearest).key("width").label("Weight").on_change(|_: &mut Editor, e, _| {
                engine::later("width", WIDTHS[e.value as usize].1.to_string());
            }))
            .child(native::popup(&FILLS.map(|f| f.0), fill).key("fill").w(116).label("Fill").enabled(object).on_change(|_: &mut Editor, e, _| {
                engine::later("fill", FILLS[e.value as usize].1);
            }))
            .child(
                native::checkbox("Dashed", self.tools.on("dashed"))
                    .key("dashed")
                    .enabled(object)
                    .on_change(|_: &mut Editor, _, _| engine::later("dashed", "")),
            )
            .child(
                native::checkbox("Hand-drawn", self.tools.on("hand"))
                    .key("hand")
                    .on_change(|_: &mut Editor, _, _| engine::later("hand", "")),
            );

        let canvas = native::keyed("canvas", || engine::view("canvas"));
        col()
            .size_full()
            .child(options)
            .child(unsafe { native::view(canvas) }.grow().w_full())
            .child(view(&self.status))
    }
}

impl View for Status {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let st = style(cx);
        let small = move |s: &str| text(s).size(11).font(Font::TABULAR).color(st.secondary);
        let contrast = self.0.str("contrast");
        row()
            .w_full()
            .h(26)
            .shrink(0.0)
            .px(12)
            .gap(14)
            .items_center()
            .bg(st.window)
            .border_t(1.0, st.line)
            .child(small(self.0.str("left")).grow().truncate())
            .child((!contrast.is_empty()).then(|| {
                small(contrast)
                    .tooltip("Contrast of the selection. Click to switch between WCAG 2.0 and APCA.")
                    .on_click(|_: &mut Status, _, _| engine::later("command", "contrast"))
            }))
            .child(
                small(self.0.str("size"))
                    .tooltip("Image size. Click to resize.")
                    .on_click(|_: &mut Status, _, _| engine::later("command", "resize")),
            )
    }
}
