use std::{env, path::PathBuf, process::Command};
fn run(command: &mut Command) {
    let status = command.status().expect("could not execute native compiler");
    assert!(
        status.success(),
        "native media compiler/link command failed"
    );
}
fn main() {
    println!("cargo:rerun-if-env-changed=SC_LINUX_MEDIA_ROOT");
    println!("cargo:rerun-if-env-changed=CXX");
    println!("cargo:rerun-if-changed=native");
    if env::var_os("CARGO_FEATURE_NATIVE_MEDIA").is_none() {
        return;
    }
    assert_eq!(
        env::var("CARGO_CFG_TARGET_OS").unwrap(),
        "linux",
        "Linux native effects require Linux"
    );
    assert_eq!(
        env::var("CARGO_CFG_TARGET_ARCH").unwrap(),
        "x86_64",
        "current native dependency recipe is x86_64"
    );
    let root = env::var_os("SC_LINUX_MEDIA_ROOT")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/"));
    let include = root.join("usr/include");
    assert!(
        include.join("X11/Xlib.h").is_file(),
        "set SC_LINUX_MEDIA_ROOT to the verified X11/FFmpeg development root"
    );
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let cxx = env::var("CXX").unwrap_or_else(|_| "c++".to_owned());
    let mut objects = Vec::new();
    for source in [
        "linux_media_common",
        "x11_effects",
        "x11_presentation",
        "h264_effects",
    ] {
        let file = format!("native/{source}.cpp");
        println!("cargo:rerun-if-changed={file}");
        let object = out.join(format!("{source}.o"));
        run(Command::new(&cxx)
            .args([
                "-std=c++17",
                "-O2",
                "-fPIC",
                "-Wall",
                "-Wextra",
                "-Wpedantic",
                "-Werror",
                "-Wno-deprecated-declarations",
                "-Inative",
            ])
            // Treat SDK headers from a separately extracted root like /usr/include.
            // Keep strict diagnostics for our native sources and headers.
            .arg("-isystem")
            .arg(&include)
            .arg("-isystem")
            .arg(include.join("x86_64-linux-gnu"))
            .arg("-c")
            .arg(&file)
            .arg("-o")
            .arg(&object));
        objects.push(object);
    }
    println!("cargo:rerun-if-changed=native/superconnect_linux_media_v1.h");
    println!("cargo:rerun-if-changed=native/linux_media_internal.hpp");
    let archive = out.join("libsuperconnect_linux_media.a");
    run(Command::new("ar").arg("crs").arg(&archive).args(&objects));
    let libraries = root.join("usr/lib/x86_64-linux-gnu");
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-search=native={}", libraries.display());
    println!("cargo:rustc-link-lib=static=superconnect_linux_media");
    for library in [
        "libswscale.so.9",
        "libavcodec.so.62",
        "libavutil.so.60",
        "libX11.so.6",
    ] {
        println!("cargo:rustc-link-lib=dylib:+verbatim={library}");
    }
    for library in ["stdc++", "pthread", "m"] {
        println!("cargo:rustc-link-lib={library}");
    }
    println!("cargo:rustc-link-arg=-Wl,-rpath,{}", libraries.display());
}
