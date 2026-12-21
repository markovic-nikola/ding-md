//! Exposes `[package.metadata.rune.bundle]` `name` and `id` from Cargo.toml to the app as
//! `DING_APP_NAME` and `DING_APP_ID`, so the window's app ID always matches the installed
//! desktop entry.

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
        for (key, var) in [("name", "DING_APP_NAME"), ("id", "DING_APP_ID")] {
            if let Some(value) = line.strip_prefix(key).map(str::trim_start).and_then(|r| r.strip_prefix('=')) {
                println!("cargo:rustc-env={var}={}", value.trim().trim_matches('"'));
            }
        }
    }
}
