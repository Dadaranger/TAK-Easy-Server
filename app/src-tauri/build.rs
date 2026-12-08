fn main() {
    // The app installs WSL, opens firewall ports and manages a system
    // service, so on Windows it always runs with administrator rights.
    let windows = tauri_build::WindowsAttributes::new().app_manifest(include_str!("app.manifest"));
    tauri_build::try_build(tauri_build::Attributes::new().windows_attributes(windows))
        .expect("failed to run tauri-build");
}
