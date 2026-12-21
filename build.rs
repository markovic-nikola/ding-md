//! Exposes `[package.metadata.rune.bundle]` `name` and `id` from Cargo.toml to the app as
//! `DING_APP_NAME` and `DING_APP_ID`, so the window's app ID always matches the installed
//! desktop entry, and the MIME types of its `file_types` as `DING_MIME_TYPES` (`;` between),
//! the ones Ding offers to open by default.

fn main() {
    println!("cargo:rerun-if-changed=Cargo.toml");
    let manifest = std::fs::read_to_string("Cargo.toml").expect("read Cargo.toml");
    let mut in_bundle = false;
    for line in manifest.lines().map(str::trim) {
        if line.starts_with('[') {
            in_bundle = line == "[package.metadata.rune.bundle]";
            continue;
        }
        if !in_bundle {
            continue;
        }
        let value = |key: &str| line.strip_prefix(key).map(str::trim_start).and_then(|r| r.strip_prefix('=')).map(str::trim);
        for (key, var) in [("name", "DING_APP_NAME"), ("id", "DING_APP_ID")] {
            if let Some(value) = value(key) {
                println!("cargo:rustc-env={var}={}", value.trim_matches('"'));
            }
        }
        // file_types = ["md:text/markdown::Editor", …]: the second field of each is a MIME type.
        if let Some(list) = value("file_types") {
            let mut mimes: Vec<&str> = list.split('"').skip(1).step_by(2).filter_map(|spec| spec.split(':').nth(1)).collect();
            mimes.dedup();
            println!("cargo:rustc-env=DING_MIME_TYPES={}", mimes.join(";"));
        }
    }
}
