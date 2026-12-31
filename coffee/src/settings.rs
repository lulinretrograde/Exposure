//! Settings. The values live in UserDefaults on the Swift side; `State` is a copy, read again after each change.

use crate::engine::{self, Json};
use crate::style::style;
use coffee::json::Value;
use coffee::*;
use coffee_settings::{Page, Row, Section, Settings, tint};

pub struct State {
    v: Value,
    secret: Option<String>,
}

type Rows = Vec<Section<State>>;

impl State {
    pub fn new() -> State {
        State { v: engine::read("settings", ""), secret: None }
    }

    pub fn reload(&mut self) {
        self.v = engine::read("settings", "");
    }

    fn set(&mut self, key: &str, value: Value) {
        let change = Value::Object(vec![("key".into(), Value::String(key.into())), ("value".into(), value)]);
        engine::call("set", &change.to_string());
        self.reload();
    }
}

fn toggle(s: &State, title: &str, key: &'static str) -> Row<State> {
    Row::toggle(title, s.v.on(key), move |s: &mut State, on, _| s.set(key, Value::Bool(on)))
}

/// A pop-up over the `[value, title]` pairs in `options`.
fn choice(s: &State, title: &str, key: &'static str) -> Row<State> {
    let options = s.v.get("options").map_or(&[][..], |o| o.items(key));
    let titles: Vec<&str> = options.iter().map(|o| o.at(1)).collect();
    let values: Vec<String> = options.iter().map(|o| o.at(0).to_string()).collect();
    let selected = values.iter().position(|x| x == s.v.str(key)).unwrap_or(0);
    Row::popup(title, &titles, selected, move |s: &mut State, i, _| s.set(key, Value::String(values[i].clone())))
}

fn call(call: &'static str, arg: &str) -> impl Fn(&mut State, &mut Cx) + 'static {
    let arg = arg.to_string();
    move |_, _| engine::later(call, arg.clone())
}

pub fn settings(state: &Entity<State>) -> Settings {
    Settings::new("Settings")
        .page(Page::new("general", "General", "gearshape.fill", tint::GRAY, state, general))
        .page(Page::new("shortcuts", "Shortcuts", "command", tint::GRAY, state, shortcuts))
        .page(Page::new("saving", "Saving", "folder.fill", tint::BLUE, state, saving))
        .page(Page::new("destinations", "Destinations", "icloud.and.arrow.up.fill", tint::BLUE, state, destinations))
        .page(Page::new("scrolling", "Scrolling", "arrow.up.and.down.text.horizontal", tint::GRAY, state, scrolling))
        .page(Page::new("advanced", "Advanced", "slider.horizontal.3", tint::GRAY, state, advanced))
        .gap()
        .page(Page::new("about", "About", "info.circle.fill", tint::GRAY, state, about))
}

fn general(state: &Entity<State>, cx: &mut Cx) -> Rows {
    let s = state.read(cx);
    let mut capture = Section::new()
        .title("Capture")
        .row(choice(s, "Thumbnail closes on", "thumbnail.close"))
        .row(choice(s, "Window background", "window.background"));
    if s.v.str("window.background") == "solid" {
        let state = *state;
        let well = native::color_well(Color::parse_hex(s.v.str("window.solidColor")).unwrap_or(Color::BLACK)).key("solid").w(44).h(22).on_change(
            move |_: &mut AnyView, e, cx| {
                let hex = e.text.get(..7).unwrap_or(e.text).to_uppercase();
                state.update(cx, |s, _| s.set("window.solidColor", Value::String(hex)));
            },
        );
        capture = capture.row(Row::custom("Background colour", well));
    }
    vec![
        Section::new()
            .title("After capture")
            .footer("Tasks run in this order. With nothing selected, the editor opens.")
            .row(toggle(s, "Open in editor", "after.editor"))
            .row(toggle(s, "Show floating thumbnail", "after.thumbnail"))
            .row(toggle(s, "Copy to clipboard", "after.copy"))
            .row(toggle(s, "Save to folder", "after.save"))
            .row(toggle(s, "Upload to destination", "after.upload")),
        capture
            .row(toggle(s, "Select areas on the live screen instead of freezing it", "area.legacy"))
            .row(toggle(s, "Adjust the selection before capturing", "area.adjust"))
            .row(choice(s, "Editor opens at", "editor.defaultZoom")),
        Section::new()
            .title("App")
            .footer("With the icon hidden, open Exposure again from Finder or Spotlight to get back to Settings.")
            .row(toggle(s, "Open at login", "login"))
            .row(toggle(s, "Hide menu bar icon", "advanced.hideMenuIcon")),
    ]
}

fn shortcuts(state: &Entity<State>, cx: &mut Cx) -> Rows {
    let mut keys = Section::new().footer("Click a shortcut, then type the new one. Delete clears it, Escape cancels.");
    for h in state.read(cx).v.items("hotkeys") {
        let name = format!("shortcut:{}", h.at(0));
        let recorder = native::keyed(&name, || engine::view(&name));
        keys = keys.row(Row::custom(h.at(1), unsafe { native::view(recorder) }.w(130).h(24)));
    }
    vec![
        keys,
        Section::new()
            .footer("Turn off the matching macOS shortcuts under Keyboard Shortcuts, Screenshots first.")
            .row(Row::button("Using ⇧⌘3, 4 or 5?", "Open Keyboard Settings", call("keyboard-settings", ""))),
    ]
}

fn saving(state: &Entity<State>, cx: &mut Cx) -> Rows {
    let s = state.read(cx);
    let tokens = s.v.items("tokens").iter().filter_map(Value::as_str).collect::<Vec<_>>().join("  ");
    vec![
        Section::new()
            .row(Row::button("Folder", "Choose…", call("choose-folder", "")).subtitle(s.v.str("folder")))
            .row(choice(s, "Format", "save.format"))
            .row(toggle(s, "Save Retina captures at 1x", "save.downscaleRetina")),
        Section::new()
            .title("File name")
            .footer(&format!("Tokens: {tokens}. {{timecode}} is three letters for the time of day, so files sort correctly by name."))
            .row(Row::field("Template", s.v.str("save.template"), |s: &mut State, t, _| s.set("save.template", Value::String(t.into()))))
            .row(Row::value("Example", s.v.str("example"))),
    ]
}

fn destinations(state: &Entity<State>, cx: &mut Cx) -> Rows {
    // Read only when the page is shown: it comes from the keychain, which may ask the user first.
    if state.read(cx).secret.is_none() {
        let secret = engine::call("secret", "").unwrap_or_default();
        state.update(cx, |s, _| s.secret = Some(secret));
    }
    let owner = *state;
    let s = state.read(cx);
    let places = s.v.items("destinations");
    let ids: Vec<String> = places.iter().map(|d| d.str("id").to_string()).collect();
    let titles: Vec<&str> = places.iter().map(|d| d.str("title")).collect();
    let chosen = places.iter().position(|d| d.on("on")).unwrap_or(0);

    let mut custom = Section::new().title("Custom uploaders").footer("Compatible with ShareX custom uploader files.");
    for u in s.v.items("uploaders") {
        let id = u.str("id");
        let press = |title: &str, name: &'static str| {
            let arg = id.to_string();
            native::button(title).key(format!("{name}-{id}")).on_change(move |_: &mut AnyView, _, _| engine::later(name, arg.clone()))
        };
        let buttons = row().gap(6).child(press("Edit", "uploader-edit")).child(press("Export…", "uploader-export")).child(press("Remove", "uploader-remove"));
        custom = custom.row(Row::custom(u.str("title"), buttons).subtitle(u.str("url")));
    }
    let presets: Vec<String> = s.v.items("presets").iter().filter_map(Value::as_str).map(String::from).collect();
    let add: Vec<&str> = ["Choose…", "Empty Uploader"].into_iter().chain(presets.iter().map(String::as_str)).collect();
    let names = presets.clone();
    custom = custom
        .row(Row::popup("Add", &add, 0, move |_: &mut State, i, _| match i {
            0 => {}
            1 => engine::later("uploader-add", ""),
            i => engine::later("uploader-add", names[i - 2].clone()),
        }))
        .row(Row::button("Import a .sxcu file", "Import…", call("uploader-import", "")));

    let s3 = s.v.get("s3").cloned().unwrap_or(Value::Null);
    let field = |title: &str, name: &str| {
        let key = format!("s3.{name}");
        Row::field(title, s3.str(name), move |s: &mut State, t, _| s.set(&key, Value::String(t.into())))
    };
    let secret = native::secure_field(s.secret.as_deref().unwrap_or("")).key("secret").w(220).h(22).on_change(move |_: &mut AnyView, e, cx| {
        let text = e.text.to_string();
        owner.update(cx, |s, _| {
            if s.secret.as_ref() != Some(&text) {
                s.set("secret", Value::String(text.clone()));
                s.secret = Some(text);
            }
        });
    });
    vec![
        Section::new()
            .footer("Uploads only happen when you press Upload, or when \"Upload to destination\" is on under General.")
            .row(Row::popup("Upload to", &titles, chosen, move |s: &mut State, i, _| s.set("destination", Value::String(ids[i].clone())))),
        custom,
        Section::new()
            .title("Amazon S3 or compatible")
            .footer("Works with Cloudflare R2, Backblaze B2, MinIO and others. The secret key is stored in the keychain.")
            .row(field("Endpoint", "endpoint"))
            .row(field("Region", "region"))
            .row(field("Bucket", "bucket"))
            .row(field("Access key", "accessKey"))
            .row(Row::custom("Secret key", secret))
            .row(field("Path prefix", "pathPrefix").subtitle("Optional"))
            .row(field("Public URL", "publicBaseURL").subtitle("Optional, for example a CDN"))
            .row(Row::toggle("Path-style URLs", s3.on("pathStyle"), |s: &mut State, on, _| s.set("s3.pathStyle", Value::Bool(on)))),
        Section::new()
            .title("After upload")
            .row(toggle(s, "Copy link", "afterUpload.copyURL"))
            .row(toggle(s, "Open link in browser", "afterUpload.openURL"))
            .row(toggle(s, "Show notification", "afterUpload.notify")),
    ]
}

fn scrolling(state: &Entity<State>, cx: &mut Cx) -> Rows {
    const HEIGHTS: [f64; 7] = [10_000.0, 20_000.0, 30_000.0, 50_000.0, 100_000.0, 200_000.0, 400_000.0];
    let s = state.read(cx);
    let height = s.v.num("scroll.maxHeight");
    let nearest = (0..HEIGHTS.len()).min_by(|&a, &b| (HEIGHTS[a] - height).abs().total_cmp(&(HEIGHTS[b] - height).abs())).unwrap_or(2);
    vec![
        Section::new()
            .footer(
                "Turn on Reverse only if you use a tool that inverts the mouse wheel, such as Mos or Scroll Reverser. \
                 Automatic mode needs the Accessibility permission. Any key or mouse movement stops it.",
            )
            .row(choice(s, "Mode", "scroll.mode"))
            .row(Row::slider("Speed", s.v.num("scroll.speed") as f32, 0.25..=2.0, |s: &mut State, v, _| {
                s.set("scroll.speed", Value::Number(v as f64));
            }))
            .row(Row::popup(
                "Maximum height",
                &["10,000 px", "20,000 px", "30,000 px", "50,000 px", "100,000 px", "200,000 px", "400,000 px"],
                nearest,
                |s: &mut State, i, _| s.set("scroll.maxHeight", Value::Number(HEIGHTS[i])),
            ))
            .row(toggle(s, "Reverse scroll direction", "scroll.reverse")),
    ]
}

fn advanced(state: &Entity<State>, cx: &mut Cx) -> Rows {
    const LIMITS: [f64; 5] = [50.0, 100.0, 250.0, 500.0, 1000.0];
    let s = state.read(cx);
    let limit = LIMITS.iter().position(|l| *l == s.v.num("history.limit")).unwrap_or(1);
    vec![
        Section::new()
            .row(choice(s, "Escape in the editor", "advanced.escAction"))
            .row(toggle(s, "Remove line breaks from recognised text", "advanced.ocrRemoveBreaks")),
        Section::new()
            .footer(
                "Lets Shortcuts, Raycast, Alfred and scripts trigger captures, for example exposure://grab/area?then=copy,upload. \
                 Any app or web page could use it, so leave it off unless you need it.",
            )
            .row(toggle(s, "Allow exposure:// commands", "advanced.urlAPI")),
        Section::new()
            .title("History")
            .footer("Text is recognised on this Mac while you are not using it. Lowering the limit removes the oldest captures.")
            .row(Row::popup("Keep", &["50 captures", "100 captures", "250 captures", "500 captures", "1000 captures"], limit, |s: &mut State, i, _| {
                s.set("history.limit", Value::Number(LIMITS[i]));
            }))
            .row(toggle(s, "Search text in captures", "history.text"))
            .row(Row::value("Stored", s.v.str("stored")))
            .row(Row::button("Clear history", "Clear…", |_: &mut State, cx| {
                let ask = Alert::new("Clear capture history?").message("Saved files and uploads are not affected.").button("Clear").button("Cancel");
                cx.alert(ask, &cx.entity(), |_: &mut AnyView, e, _| {
                    if e.button == 0 {
                        engine::later("history-clear", "");
                    }
                });
            })),
    ]
}

fn about(_: &Entity<State>, cx: &mut Cx) -> Rows {
    let st = style(cx);
    let link = text("Coffee").size(13).color(st.accent).cursor(Cursor::Pointer).on_click(|_: &mut AnyView, _, cx| cx.open_url("https://instant.coffee"));
    vec![Section::new().row(Row::value("Exposure", env!("CARGO_PKG_VERSION"))).row(Row::custom("Made with", link).subtitle("https://instant.coffee"))]
}
