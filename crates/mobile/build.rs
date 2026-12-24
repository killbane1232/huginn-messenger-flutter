fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        println!("cargo:rerun-if-changed=src/macos.m");
        cc::Build::new()
            .file("src/macos.m")
            .flag("-fobjc-arc")
            .flag("-fblocks")
            .compile("huginn_macos");
        println!("cargo:rustc-link-lib=framework=AppKit");
        println!("cargo:rustc-link-lib=framework=Foundation");
        return;
    }
    println!("cargo:rerun-if-changed=src/ios.m");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("ios") {
        return;
    }
    cc::Build::new()
        .file("src/ios.m")
        .flag("-fobjc-arc")
        .flag("-fblocks")
        .compile("huginn_ios");
    for framework in [
        "Foundation",
        "UIKit",
        "UniformTypeIdentifiers",
        "UserNotifications",
        "AVFoundation",
        "QuartzCore",
    ] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}
