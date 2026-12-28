//! The Swift engine (Sources/ExposureKit/CInterface.swift). Main thread only.

use std::ffi::{CStr, CString, c_char, c_void};

unsafe extern "C" {
    fn exposure_start(event: extern "C" fn(*const c_char, *const c_char));
    fn exposure_view(name: *const c_char) -> *mut c_void;
    fn exposure_adopt_editor(window: *mut c_void);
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

/// A view we own (+1), as `native::keyed` wants it.
pub fn view(name: &str) -> *mut c_void {
    let v = unsafe { exposure_view(c(name).as_ptr()) };
    assert!(!v.is_null(), "the engine has no view named {name}");
    v
}

pub fn adopt_editor(window: *mut c_void) {
    unsafe { exposure_adopt_editor(window) }
}
