//! macOS: builds the Swift package in ../host (the Mac host and viewer) as a static library and
//! links it, plus the Swift runtime. Windows: only the main thread's stack size.

use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if os == "windows" {
        // 16 MiB, whichever linker: MSVC's default is 1 MiB, and the builds tested so far (linked by
        // zig) had 16 MiB.
        if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
            println!("cargo:rustc-link-arg-bins=/STACK:16777216");
        } else {
            println!("cargo:rustc-link-arg-bins=-Wl,--stack,16777216");
        }
        return;
    }
    if os != "macos" {
        return;
    }
    let pkg = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("../host");
    println!("cargo:rerun-if-changed={}", pkg.join("Package.swift").display());
    println!("cargo:rerun-if-changed={}", pkg.join("Sources").display());

    // 按 Rust 目标架构决定 Swift 构建架构，支持在 Intel Mac 上直接交叉编译 arm64 版本
    let target_arch = std::env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_default();
    let (swift_arch, swift_triple_dir) = match target_arch.as_str() {
        "aarch64" => ("arm64", "arm64-apple-macosx"),
        _ => ("x86_64", "x86_64-apple-macosx"),
    };

    // Always an optimized Swift build: the host's packetizer / pacing run in it.
    let status = Command::new("swift")
        .args(["build", "-c", "release", "--arch", swift_arch, "--product", "UulanMac", "--package-path"])
        .arg(&pkg)
        // cargo's own variables confuse swift's clang invocations.
        .env_remove("CC")
        .env_remove("CFLAGS")
        .env_remove("SDKROOT")
        .status()
        .expect("running `swift build` (Xcode or the Command Line Tools must be installed)");
    assert!(status.success(), "swift build failed");
    println!(
        "cargo:rustc-link-search=native={}",
        pkg.join(".build").join(swift_triple_dir).join("release").display()
    );
    println!("cargo:rustc-link-lib=static=UulanMac");

    // The Swift runtime: system copies in /usr/lib/swift, toolchain back-deploy libs next to them.
    let swift_target = format!("{swift_arch}-apple-macosx14.0");
    let info = Command::new("swift")
        .args(["-target", &swift_target, "-print-target-info"])
        .output()
        .expect("swift -print-target-info");
    let info: serde_json::Value = serde_json::from_slice(&info.stdout).expect("target info JSON");
    if let Some(paths) = info["paths"]["runtimeLibraryPaths"].as_array() {
        for p in paths.iter().filter_map(|p| p.as_str()) {
            println!("cargo:rustc-link-search=native={p}");
        }
    }
    println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    for f in [
        "AppKit",
        "AVFoundation",
        "CoreMedia",
        "CoreVideo",
        "IOKit",
        "ScreenCaptureKit",
        "SystemConfiguration",
        "VideoToolbox",
    ] {
        println!("cargo:rustc-link-lib=framework={f}");
    }
}
