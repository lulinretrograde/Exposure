//! Builds the Swift engine as a static library and links it.

use std::path::{Path, PathBuf};
use std::process::Command;

fn output(cmd: &mut Command) -> String {
    let out = cmd.output().unwrap_or_else(|e| panic!("could not run {cmd:?}: {e}"));
    assert!(out.status.success(), "{cmd:?} failed:\n{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

fn main() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap().to_path_buf();
    println!("cargo:rerun-if-changed={}", root.join("Sources").display());
    println!("cargo:rerun-if-changed={}", root.join("Package.swift").display());

    // Always the release engine: the pixel code is unusably slow in debug builds.
    // A build folder of its own keeps it from waiting for a `swift build` in the main one.
    let scratch = PathBuf::from(std::env::var("OUT_DIR").unwrap()).join("swift");
    let swift = || {
        let mut c = Command::new("swift");
        c.args(["build", "-c", "release", "--product", "ExposureKitStatic", "--scratch-path"]).arg(&scratch).current_dir(&root);
        c
    };
    output(&mut swift());
    let bin = output(swift().arg("--show-bin-path"));
    println!("cargo:rustc-link-search=native={bin}");
    println!("cargo:rustc-link-lib=static=ExposureKitStatic");

    // The Swift runtime is part of macOS; the toolchain has the stubs and the static compatibility libraries.
    let info = output(Command::new("swift").arg("-print-target-info"));
    for line in info.lines().filter(|l| l.contains("lib/swift")) {
        if let Some(path) = line.split('"').rfind(|s| s.starts_with('/')) {
            for p in [path.to_string(), format!("{path}/macosx")] {
                if Path::new(&p).is_dir() {
                    println!("cargo:rustc-link-search=native={p}");
                }
            }
        }
    }
    let sdk = output(Command::new("xcrun").args(["--show-sdk-path"]));
    println!("cargo:rustc-link-search=native={sdk}/usr/lib/swift");
    println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    // `if #available` checks compile to a call into clang's runtime, which Rust does not link by itself.
    let clang = output(Command::new("xcrun").args(["clang", "--print-resource-dir"]));
    println!("cargo:rustc-link-arg={clang}/lib/darwin/libclang_rt.osx.a");
}
