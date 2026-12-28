use coffee::*;

mod engine;

struct Editor;

impl View for Editor {
    fn render(&mut self, _cx: &mut Cx) -> Node {
        let canvas = native::keyed("canvas", || engine::view("canvas"));
        col().size_full().child(unsafe { native::view(canvas) }.grow().w_full())
    }
}

thread_local!(static EDITOR: std::cell::Cell<Option<WindowId>> = const { std::cell::Cell::new(None) });

fn on_event(name: &str, _payload: &str, cx: &mut Cx) {
    if name == "editor" && let Some(id) = EDITOR.get() {
        cx.activate_window(id);
        engine::call("editor-shown", "");
    }
}

coffee::app!(before: || coffee::accessory(), |cx| {
    cx.stay_open_without_windows();
    engine::start();
    let editor = cx.new(Editor);
    let id = cx.window(Window::new("Exposure").size(1100, 760).hidden(), editor);
    engine::adopt_editor(cx.ns_window(id));
    let menu = Menu::new("")
        .item("Capture Area", "", &editor, |_: &mut Editor, _, _| { engine::call("perform", "area"); })
        .separator()
        .item("Quit Exposure", "cmd-q", &editor, |_: &mut Editor, _, cx| cx.quit());
    cx.status_menu(StatusItem::new().square().symbol("camera.viewfinder", "Exposure"), menu);
    EDITOR.set(Some(id));
    if let Some(path) = std::env::args().nth(1) {
        engine::call("open-file", &path);
    }
});
