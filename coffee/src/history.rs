//! Captures and uploads.

use crate::engine::{self, Json};
use crate::style::{Style, style};
use coffee::json::Value;
use coffee::*;
use std::collections::BTreeSet;

pub struct History {
    uploads: bool,
    search: String,
    app: String,
    mode: String,
    data: Value,
    rows: Value,
    picked: BTreeSet<String>,
    /// Where a Shift-click range starts.
    anchor: Option<usize>,
    from: Point,
    dragged: bool,
    style: Option<Style>,
}

impl History {
    pub fn new(uploads: bool) -> History {
        let mut h = History {
            uploads,
            search: String::new(),
            app: String::new(),
            mode: String::new(),
            data: Value::Null,
            rows: Value::Null,
            picked: BTreeSet::new(),
            anchor: None,
            from: pt(0.0, 0.0),
            dragged: false,
            style: None,
        };
        h.reload();
        h
    }

    pub fn show(&mut self, uploads: bool) {
        if self.uploads != uploads {
            self.uploads = uploads;
            self.picked.clear();
            self.anchor = None;
        }
        self.reload();
    }

    pub fn reload(&mut self) {
        if self.uploads {
            self.rows = engine::read("uploads", &self.search);
        } else {
            let text = |s: &str| Value::String(s.into());
            let query = Value::Object(vec![
                ("search".into(), text(&self.search)),
                ("app".into(), text(&self.app)),
                ("mode".into(), text(&self.mode)),
            ]);
            self.data = engine::read("history", &query.to_string());
        }
        let alive: BTreeSet<String> = self.shown().iter().map(|r| r.str("id").to_string()).collect();
        self.picked.retain(|id| alive.contains(id));
    }

    fn shown(&self) -> &[Value] {
        if self.uploads { self.rows.as_array().unwrap_or(&[]) } else { self.data.items("entries") }
    }

    fn id(&self, i: usize) -> String {
        self.shown().get(i).map(|r| r.str("id").to_string()).unwrap_or_default()
    }

    fn click(&mut self, i: usize, mods: Mods) {
        let id = self.id(i);
        if let (true, Some(a)) = (mods.shift, self.anchor) {
            self.picked = (a.min(i)..=a.max(i)).map(|k| self.id(k)).collect();
            return;
        }
        if !mods.cmd {
            self.picked = [id].into();
        } else if !self.picked.remove(&id) {
            self.picked.insert(id);
        }
        self.anchor = Some(i);
    }

    /// The whole selection when row `i` is part of it, otherwise only that row.
    fn target(&self, i: usize) -> String {
        let id = self.id(i);
        if self.picked.contains(&id) { self.selection() } else { id }
    }

    fn selection(&self) -> String {
        self.picked.iter().cloned().collect::<Vec<_>>().join(",")
    }

    fn remove(&mut self, ids: String, cx: &mut Cx) {
        let n = ids.split(',').filter(|s| !s.is_empty()).count();
        if n == 0 {
            return;
        }
        let call = if self.uploads { "uploads-forget" } else { "history-remove" };
        if n == 1 || self.uploads {
            engine::later(call, ids);
            return;
        }
        let ask = Alert::new(&format!("Remove {n} captures from history?"))
            .message("Saved files and uploads are not affected.")
            .button("Remove")
            .button("Cancel");
        cx.alert(ask, &cx.entity(), move |_: &mut History, e, _| {
            if e.button == 0 {
                engine::later(call, ids.clone());
            }
        });
    }

    fn capture_menu(&mut self, i: usize, cx: &mut Cx) {
        let ids = self.target(i);
        let n = ids.split(',').count();
        let act = |call: &'static str, arg: &str| {
            let arg = arg.to_string();
            move |_: &mut History, _: &Event, _: &mut Cx| engine::later(call, arg.clone())
        };
        let gone = ids.clone();
        let menu = if n > 1 {
            Menu::new("")
                .action(&format!("Pin {n} Captures"), act("history-pin", &ids))
                .action(&format!("Upload {n} Captures"), act("history-upload", &ids))
                .separator()
                .action(&format!("Remove {n} from History…"), move |this: &mut History, _, cx| this.remove(gone.clone(), cx))
        } else {
            let Some(e) = self.shown().get(i) else { return };
            let (link, saved) = (e.str("link"), e.str("saved"));
            let mut m = Menu::new("").action("Open in Editor", act("history-open", &ids)).action("Copy Image", act("history-copy", &ids));
            if e.on("hasText") {
                m = m.action("Copy Text", act("history-copy-text", &ids));
            }
            m = if link.is_empty() {
                m.action("Upload", act("history-upload", &ids))
            } else {
                let url = link.to_string();
                m.action("Copy Link", act("copy-link", link)).action("Open Link", move |_: &mut History, _, cx| cx.open_url(&url))
            };
            if !saved.is_empty() {
                m = m.action("Show in Finder", act("reveal", saved));
            }
            m.action("Pin", act("history-pin", &ids))
                .separator()
                .action("Remove from History", move |this: &mut History, _, cx| this.remove(gone.clone(), cx))
        };
        cx.context_menu(menu);
    }

    fn upload_menu(&mut self, i: usize, cx: &mut Cx) {
        let ids = self.target(i);
        let act = |call: &'static str| {
            let ids = ids.clone();
            move |_: &mut History, _: &Event, _: &mut Cx| engine::later(call, ids.clone())
        };
        let mut m = Menu::new("").action("Copy Link", act("uploads-copy")).action("Open Link", act("uploads-open")).separator();
        if self.shown().iter().filter(|r| ids.contains(r.str("id"))).all(|r| r.on("deletable")) {
            m = m.action("Delete from Server", act("uploads-delete"));
        }
        cx.context_menu(m.action("Remove from List", act("uploads-forget")));
    }

    fn cell(&self, i: usize, st: Style) -> Node {
        let Some(e) = self.shown().get(i) else { return col() };
        let id = e.str("id");
        let picked = self.picked.contains(id);
        col()
            .key(id)
            .size_full()
            .p(7)
            .gap(6)
            .ax(Role::Button)
            .label(format!("{}, {}", e.str("title"), e.str("detail")))
            .child(
                row()
                    .w_full()
                    .h(120)
                    .rounded(6)
                    .clip()
                    .bg(st.well)
                    .border(if picked { 3.0 } else { 1.0 }, if picked { st.accent } else { st.line })
                    .child(image(e.str("thumb")).contain().size_full()),
            )
            .child(
                col()
                    .gap(2)
                    .child(
                        row()
                            .gap(4)
                            .items_center()
                            .child(text(e.str("title")).size(12).color(st.text).truncate())
                            .child((!e.str("link").is_empty()).then(|| symbol("link").size(11).color(st.secondary))),
                    )
                    .child(text(e.str("detail")).size(10).color(st.secondary).truncate()),
            )
            .on_drag(move |this: &mut History, e, cx| match e.phase {
                Phase::Began => (this.from, this.dragged) = (e.pos, false),
                Phase::Changed if !this.dragged && (e.pos.x - this.from.x).hypot(e.pos.y - this.from.y) > 4.0 => {
                    this.dragged = true;
                    engine::call("history-drag", &this.target(i));
                    cx.cancel_drag();
                }
                _ => {}
            })
            .on_click(move |this: &mut History, e, _| {
                if e.clicks == 2 { engine::later("history-open", this.id(i)) } else { this.click(i, e.mods) }
            })
            .on_right_click(move |this: &mut History, _, cx| this.capture_menu(i, cx))
    }

    fn upload_row(&self, i: usize, st: Style) -> Node {
        let Some(r) = self.shown().get(i) else { return row() };
        let picked = self.picked.contains(r.str("id"));
        let (ink, dim) = if picked { (Color::WHITE, Color::WHITE.alpha(0.8)) } else { (st.text, st.secondary) };
        row()
            .key(r.str("id"))
            .size_full()
            .px(16)
            .gap(12)
            .items_center()
            .bg(if picked { st.accent } else if i % 2 == 1 { st.well } else { Color::TRANSPARENT })
            .child(text(r.str("name")).size(12).color(ink).w_frac(0.28).truncate())
            .child(text(r.str("url")).size(12).color(dim).grow().truncate())
            .child(text(r.str("destination")).size(12).color(dim).w(120).truncate())
            .child(text(r.str("date")).size(12).color(dim).w(140).truncate())
            .on_click(move |this: &mut History, e, _| {
                if e.clicks == 2 { engine::later("uploads-open", this.id(i)) } else { this.click(i, e.mods) }
            })
            .on_right_click(move |this: &mut History, _, cx| this.upload_menu(i, cx))
    }

    fn filters(&self, st: Style) -> Node {
        let count = self.shown().len();
        let label = if self.picked.len() > 1 { format!("{} selected", self.picked.len()) } else if self.uploads { format!("{count} uploads") } else { format!("{count} captures") };
        let mut bar = row().w_full().h(36).shrink(0.0).px(16).gap(12).items_center().border_b(1.0, st.line);
        if !self.uploads {
            let apps: Vec<&str> = ["All Apps"].into_iter().chain(self.data.items("apps").iter().filter_map(Value::as_str)).collect();
            let modes: Vec<&str> = ["All Types"].into_iter().chain(self.data.items("modes").iter().map(|m| m.at(1))).collect();
            let app = apps.iter().skip(1).position(|a| *a == self.app).map_or(0, |i| i + 1);
            let mode = self.data.items("modes").iter().position(|m| m.at(0) == self.mode).map_or(0, |i| i + 1);
            bar = bar
                .child(native::popup(&apps, app).key("app").w(150).label("App").on_change(|this: &mut History, e, _| {
                    this.app = (e.value as usize).checked_sub(1).and_then(|i| this.data.items("apps").get(i)).and_then(Value::as_str).unwrap_or("").into();
                    this.reload();
                }))
                .child(native::popup(&modes, mode).key("mode").w(130).label("Type").on_change(|this: &mut History, e, _| {
                    this.mode = (e.value as usize).checked_sub(1).and_then(|i| this.data.items("modes").get(i)).map(|m| m.at(0)).unwrap_or("").into();
                    this.reload();
                }));
        }
        bar.child(spacer()).child(text(label).size(11).color(st.secondary))
    }
}

fn empty(icon: &str, title: &str, detail: &str, st: Style) -> Node {
    col()
        .grow()
        .w_full()
        .gap(6)
        .items_center()
        .justify_center()
        .child(symbol(icon).size(36).color(st.secondary))
        .child(text(title).size(17).weight(600).color(st.text))
        .child(text(detail).size(12).color(st.secondary))
}

pub fn toolbar(h: &Entity<History>) -> Toolbar {
    Toolbar::new()
        .segmented("kind", "Show", &["Captures", "Uploads"], h, |h: &History| h.uploads as usize, |h: &mut History, e, _| h.show(e.value == 1.0))
        .flexible_space()
        .search("find", "Search", 220.0, h, |h: &mut History, e, _| {
            h.search = e.text.to_string();
            h.reload();
        })
}

impl View for History {
    fn render(&mut self, cx: &mut Cx) -> Node {
        let st = style(cx);
        self.style = Some(st);
        let n = self.shown().len();
        let filtered = !(self.search.is_empty() && self.app.is_empty() && self.mode.is_empty());
        let body = if n == 0 {
            if filtered {
                empty("magnifyingglass", "No Matches", "Try fewer words or another filter.", st)
            } else if self.uploads {
                empty("icloud.and.arrow.up", "No Uploads", "Links to uploaded images appear here.", st)
            } else {
                empty("photo.on.rectangle", "No Captures", "Screenshots you take appear here.", st)
            }
        } else if self.uploads {
            list(n).key("uploads").grow().w_full().item_height(28).indicators().item(move |h: &History, i| h.upload_row(i, st))
        } else {
            masonry(n).key("captures").grow().w_full().px(9).py(9).column_width(190).item_height(172).indicators().item(move |h: &History, i| h.cell(i, st))
        };
        col()
            .size_full()
            .bg(st.window)
            .child(self.filters(st))
            .child(body)
            .on_key("cmd-a", |h: &mut History, _, _| h.picked = (0..h.shown().len()).map(|i| h.id(i)).collect())
            .on_key("backspace", |h: &mut History, _, cx| {
                let ids = h.selection();
                h.remove(ids, cx);
            })
            .on_key("enter", |h: &mut History, _, _| {
                if h.picked.len() == 1 {
                    engine::later(if h.uploads { "uploads-open" } else { "history-open" }, h.selection());
                }
            })
    }
}
