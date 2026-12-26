// The window. What it does is in azu's shell crate (lib/azu/native/shell); the app itself is the Crystal server.
fn main() {
    azu_shell::run(tauri::generate_context!())
}
