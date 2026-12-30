//! The Swift engine (Sources/ExposureKit/CInterface.swift). Main thread only.

use coffee::json::Value;
use std::ffi::{CStr, CString, c_char, c_void};

unsafe extern "C" {
    fn exposure_start(event: extern "C" fn(*const c_char, *const c_char));
    fn exposure_view(name: *const c_char) -> *mut c_void;
    fn exposure_adopt_editor(window: *mut c_void);
    fn exposure_float(window: *mut c_void);
    fn exposure_call(name: *const c_char, argument: *const c_char) -> *mut c_char;
    fn exposure_free(s: *mut c_char);
}

fn c(s: &str) -> CString {
    CString::new(s.replace('\0', "")).unwrap()
}

/// Starts the engine. It sends events from the main thread, at times while a handler of ours is running,
/// so they are queued with `coffee::on_main` and never run inside one.
pub fn start() {
    extern "C" fn event(name: *const c_char, payload: *const c_char) {
        let (name, payload) = unsafe { (CStr::from_ptr(name), CStr::from_ptr(payload)) };
        let (name, payload) = (name.to_string_lossy().into_owned(), payload.to_string_lossy().into_owned());
        coffee::on_main(move |cx| crate::on_event(&name, &payload, cx));
    }
    unsafe { exposure_start(event) }
}

pub fn call(name: &str, argument: &str) -> Option<String> {
    unsafe {
        let p = exposure_call(c(name).as_ptr(), c(argument).as_ptr());
        if p.is_null() {
            return None;
        }
        let s = CStr::from_ptr(p).to_string_lossy().into_owned();
        exposure_free(p);
        Some(s)
    }
}

/// The same, later: for calls that may show a panel or an alert. Those run a loop of their own, and started
/// from a handler they would freeze every Coffee window until they end.
pub fn later(name: &'static str, argument: impl Into<String>) {
    let argument = argument.into();
    coffee::run_loop_soon(move || {
        call(name, &argument);
    });
}

pub fn read(name: &str, argument: &str) -> Value {
    parse(&call(name, argument).unwrap_or_default())
}

pub fn parse(json: &str) -> Value {
    Value::parse(json).unwrap_or(Value::Null)
}

/// Lookups that fall back to empty, as every answer comes from our own Swift code.
pub trait Json {
    fn str(&self, key: &str) -> &str;
    fn on(&self, key: &str) -> bool;
    fn num(&self, key: &str) -> f64;
    fn items(&self, key: &str) -> &[Value];
    /// Element `i` of an array, as text.
    fn at(&self, i: usize) -> &str;
}

impl Json for Value {
    fn str(&self, key: &str) -> &str {
        self.get(key).and_then(Value::as_str).unwrap_or("")
    }
    fn on(&self, key: &str) -> bool {
        // NSNumber turns some booleans into 0 and 1.
        self.get(key).is_some_and(|v| v.as_bool().unwrap_or_else(|| v.as_f64().unwrap_or(0.0) != 0.0))
    }
    fn num(&self, key: &str) -> f64 {
        self.get(key).and_then(Value::as_f64).unwrap_or(0.0)
    }
    fn items(&self, key: &str) -> &[Value] {
        self.get(key).and_then(Value::as_array).unwrap_or(&[])
    }
    fn at(&self, i: usize) -> &str {
        self.as_array().and_then(|a| a.get(i)).and_then(Value::as_str).unwrap_or("")
    }
}

/// A view we own (+1), as `native::keyed` wants it.
pub fn view(name: &str) -> *mut c_void {
    let v = unsafe { exposure_view(c(name).as_ptr()) };
    assert!(!v.is_null(), "the engine has no view named {name}");
    v
}

pub fn adopt_editor(window: *mut c_void) {
    unsafe { exposure_adopt_editor(window) }
}

pub fn float(window: *mut c_void) {
    unsafe { exposure_float(window) }
}
