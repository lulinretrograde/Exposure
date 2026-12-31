//! The Coffee edition of Exposure: Coffee draws the windows, the Swift engine does everything else.

use coffee::json::Value;
use coffee::*;
use editor::{Editor, Status};
use engine::Json;
use history::History;
use std::cell::RefCell;

mod editor;
mod engine;
mod floating;
mod history;
mod settings;
mod style;

/// Owns what is on screen, and hears the engine's events.
struct App {
    editor: Entity<Editor>,
    status: Entity<Status>,
    window: WindowId,
    icon: Option<StatusItemId>,
    history: Option<(WindowId, Entity<History>)>,
    settings: Option<(WindowId, Entity<settings::State>)>,
    toast: Option<(WindowId, Entity<floating::Toast>)>,
    thumbnail: Option<WindowId>,
}

thread_local!(static APP: RefCell<Option<Entity<App>>> = const { RefCell::new(None) });

fn on_event(name: &str, payload: &str, cx: &mut Cx) {
    // The engine may already report changes while it starts, before there is anything to show them.
    let Some(app) = APP.with_borrow(|a| *a) else { return };
    app.update(cx, |app, cx| app.event(name, payload, cx));
}

impl App {
    fn event(&mut self, name: &str, payload: &str, cx: &mut Cx) {
        match name {
            "tools" => self.editor.update(cx, |e, _| e.tools = engine::parse(payload)),
            "status" => self.status.update(cx, |s, _| s.0 = engine::parse(payload)),
            "editor" => {
                cx.activate_window(self.window);
                engine::later("editor-shown", "");
            }
            "history" => self.show_history(payload == "uploads", cx),
            "settings" => self.show_settings(payload, cx),
            "changed" => {
                if let Some((_, h)) = self.history {
                    h.update(cx, |h, _| h.reload());
                }
                if let Some((_, s)) = self.settings {
                    s.update(cx, |s, _| s.reload());
                }
                self.update_icon(cx);
            }
            "menu" => self.update_icon(cx),
            "toast" => {
                self.hide_toast(cx);
                self.toast = Some(floating::toast(&engine::parse(payload), cx));
            }
            "toast-detail" => {
                if let Some((_, t)) = self.toast {
                    t.update(cx, |t, _| t.detail = payload.to_string());
                }
            }
            "toast-hide" => self.hide_toast(cx),
            "thumbnail" => self.thumbnail = Some(floating::thumbnail(&engine::parse(payload), cx)),
            "thumbnail-hide" => {
                if let Some(id) = self.thumbnail.take() {
                    cx.close_window(id);
                }
            }
            "quit-ready" => cx.reply_to_quit(true),
            _ => eprintln!("unknown event {name}"),
        }
    }

    fn hide_toast(&mut self, cx: &mut Cx) {
        if let Some((id, _)) = self.toast.take() {
            cx.close_window(id);
        }
    }

    fn show_history(&mut self, uploads: bool, cx: &mut Cx) {
        engine::call("window-opened", "");
        if let Some((id, h)) = self.history {
            h.update(cx, |h, _| h.show(uploads));
            cx.activate_window(id);
            return;
        }
        let h = cx.new(History::new(uploads));
        let id = cx.window(Window::new("History").size(800, 540).min_size(560, 320).activate(true), h);
        cx.toolbar(id, history::toolbar(&h));
        cx.on_window_closed(id, &cx.entity(), |this: &mut App, _| {
            this.history = None;
            engine::later("window-closed", "");
        });
        self.history = Some((id, h));
    }

    fn show_settings(&mut self, page: &str, cx: &mut Cx) {
        engine::call("window-opened", "");
        engine::call("measure", "");
        let open = self.settings.is_some();
        let state = self.settings.map_or_else(|| cx.new(settings::State::new()), |(_, s)| s);
        let window = settings::settings(&state);
        let id = if page.is_empty() { window.show(cx) } else { window.show_page(page, cx) };
        if !open {
            cx.on_window_closed(id, &cx.entity(), |this: &mut App, cx| {
                if let Some((_, state)) = this.settings.take() {
                    cx.release(state);
                }
                engine::later("window-closed", "");
            });
        }
        self.settings = Some((id, state));
    }

    fn update_icon(&mut self, cx: &mut Cx) {
        let menu = engine::read("menu", "");
        if menu.on("hidden") {
            if let Some(id) = self.icon.take() {
                cx.remove_status_item(id);
            }
            return;
        }
        let rows = status_menu(&menu, &cx.entity());
        match self.icon {
            Some(id) => cx.set_status_item_menu(id, rows),
            None => self.icon = Some(cx.status_menu(StatusItem::new().square().symbol("camera.viewfinder", "Exposure"), rows)),
        }
    }
}

fn status_menu(v: &Value, app: &Entity<App>) -> Menu {
    let mut m = Menu::new("");
    for r in v.items("rows") {
        let id = r.str("id").to_string();
        if id.is_empty() {
            m = m.separator();
            continue;
        }
        m = m.item(r.str("title"), r.str("chord"), app, move |_: &mut App, _, cx| {
            // Let the menu close before the screen is frozen.
            let id = id.clone();
            cx.after(std::time::Duration::from_millis(150), &cx.entity(), move |_: &mut App, _| engine::later("perform", id.clone())).detach();
        });
    }
    let mut places = Menu::new("Upload Destination");
    for d in v.items("destinations") {
        let (id, on) = (d.str("id").to_string(), d.on("on"));
        places = places
            .item(d.str("title"), "", app, move |_: &mut App, _, _| engine::later("choose-destination", id.clone()))
            .checked(app, move |_: &App| on);
    }
    m.item("Reopen Last Capture", "", app, |_: &mut App, _, _| engine::later("reopen", ""))
        .separator()
        .item("History…", "", app, |app: &mut App, _, cx| app.show_history(false, cx))
        .submenu(places)
        .separator()
        .item("Settings…", "cmd-,", app, |app: &mut App, _, cx| app.show_settings("", cx))
        .standard("Quit Exposure", "cmd-q", "terminate:")
}

/// Rows with a selector go to whatever has the keyboard. In the editor window that ends at the Swift
/// controller, which also says which rows are available.
fn main_menu(app: &Entity<App>) -> Vec<Menu> {
    vec![
        Menu::new("Exposure")
            .item("About Exposure", "", app, |_: &mut App, _, _| engine::later("about", ""))
            .separator()
            .item("Settings…", "cmd-,", app, |app: &mut App, _, cx| app.show_settings("", cx))
            .separator()
            .standard("Hide Exposure", "cmd-h", "hide:")
            .standard("Quit Exposure", "cmd-q", "terminate:"),
        Menu::new("File")
            .item("Open…", "shift-cmd-o", app, |_: &mut App, _, _| engine::later("perform", "loadFile"))
            .item("Open from Clipboard", "shift-cmd-v", app, |_: &mut App, _, _| engine::later("perform", "loadClipboard"))
            .separator()
            .standard("Save", "cmd-s", "save:")
            .standard("Save As…", "shift-cmd-s", "saveAs:")
            .standard("Copy and Close", "shift-cmd-c", "copyImage:")
            .standard("Upload", "cmd-e", "upload:")
            .standard("Export Before and After GIF…", "", "beforeAfterGIF:")
            .standard("Open With…", "", "openWith:")
            .separator()
            .standard("Print…", "cmd-p", "printImage:")
            .separator()
            .standard("Close", "cmd-w", "performClose:"),
        Menu::new("Edit")
            .standard("Undo", "cmd-z", "undo:")
            .standard("Redo", "shift-cmd-z", "redo:")
            .separator()
            .standard("Cut", "cmd-x", "cut:")
            .standard("Copy", "cmd-c", "copy:")
            .standard("Paste", "cmd-v", "paste:")
            .standard("Duplicate", "cmd-d", "duplicate:")
            .standard("Select All", "cmd-a", "selectAll:")
            .separator()
            .standard("Copy Text in Image", "cmd-o", "ocr:"),
        Menu::new("Image")
            .standard("Rotate Left", "alt-cmd-l", "rotateLeft:")
            .standard("Rotate Right", "alt-cmd-r", "rotateRight:")
            .standard("Resize…", "", "resizeImage:")
            .standard("Background…", "alt-cmd-b", "showBackdrop:")
            .separator()
            .standard("Merge Layers", "shift-cmd-r", "rasterize:")
            .standard("Pin", "alt-cmd-p", "pin:"),
        Menu::new("Draw")
            .standard("Hand-Drawn Style", "", "toggleHandDrawn:")
            .standard("New Hand-Drawn Variation", "cmd-r", "rerollHandDrawn:")
            .standard("Snap to Angles and Centre", "", "toggleSnapping:")
            .separator()
            .standard("Show Sizes in Points", "", "togglePoints:"),
        Menu::new("View")
            .standard("Zoom In", "cmd-+", "zoomIn:")
            .standard("Zoom Out", "cmd--", "zoomOut:")
            .standard("Actual Size", "cmd-0", "zoomActual:")
            .standard("Zoom to Fit", "cmd-1", "zoomFit:")
            .standard("Zoom to Selection", "cmd-2", "zoomSelection:")
            .separator()
            .standard("Previous Capture", "cmd-[", "previousShot:")
            .standard("Next Capture", "cmd-]", "nextShot:"),
        Menu::new("Window")
            .standard("Minimize", "cmd-m", "performMiniaturize:")
            .separator()
            .item("History", "shift-cmd-y", app, |app: &mut App, _, cx| app.show_history(false, cx))
            .item("Uploads", "", app, |app: &mut App, _, cx| app.show_history(true, cx))
            .windows_list(),
        Menu::new("Help").standard("Keyboard Shortcuts", "cmd-/", "showHelp:"),
    ]
}

coffee::app!(before: || coffee::accessory(), |cx| {
    cx.stay_open_without_windows();
    engine::start();

    let status = cx.new(Status(Value::Null));
    let palette = engine::read("palette", "").as_array().unwrap_or(&[]).iter().filter_map(Value::as_str).map(String::from).collect();
    let editor = cx.new(Editor { tools: Value::Null, palette, status });
    // Made once and hidden, so a capture only has to bring it to the front.
    let window = cx.window(Window::new("Exposure").size(1100, 760).min_size(900, 400).hidden(), editor);
    cx.toolbar(window, editor::toolbar(&editor));
    engine::adopt_editor(cx.ns_window(window));

    let app = cx.new(App { editor, status, window, icon: None, history: None, settings: None, toast: None, thumbnail: None });
    APP.set(Some(app));
    app.update(cx, |app, cx| app.update_icon(cx));
    cx.menus(main_menu(&app));

    cx.on_should_close(window, &app, |_: &mut App, _| {
        engine::later("editor-hide", "");
        false
    });
    cx.on_open_urls(&app, |_: &mut App, urls, _| urls.iter().for_each(|u| engine::later("open-url", u.as_str())));
    cx.on_reopen(&app, |app: &mut App, cx| app.show_settings("", cx));
    cx.on_should_quit(&app, |_: &mut App, _| {
        engine::later("quit", "");
        Quit::Later
    });
    engine::later("started", "");
});
