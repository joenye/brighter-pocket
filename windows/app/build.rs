//! The Pocket app is part of the program (src/main.rs): built first, on a Mac or in CI.
fn main() {
    println!("cargo:rerun-if-changed=Pocket.ipa");
    if !std::path::Path::new("Pocket.ipa").exists() {
        println!(
            "cargo:warning=no windows/app/Pocket.ipa: build it on a Mac with tools/build_ios.py --companion windows --out windows/app/Pocket.ipa"
        );
        std::process::exit(1);
    }
    // Written by tools/windows_licenses.py for an installer; a build to try needs none.
    let licenses = std::path::Path::new("licenses.txt");
    if !licenses.exists() {
        std::fs::write(licenses, "Made without tools/windows_licenses.py\n").expect("licenses.txt");
    }
    tauri_build::build();
}
