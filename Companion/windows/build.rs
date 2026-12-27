fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    let set = |key: &str| std::env::var(key).unwrap_or_default();
    // No console window behind the companion. main.rs is also include!d by mobile.rs,
    // so the usual crate attribute is not allowed there.
    if std::env::var_os("CARGO_FEATURE_GUI").is_some() && set("CARGO_CFG_TARGET_ENV") == "msvc" {
        println!("cargo:rustc-link-arg-bins=/SUBSYSTEM:WINDOWS");
        println!("cargo:rustc-link-arg-bins=/ENTRY:mainCRTStartup");
    }
}
