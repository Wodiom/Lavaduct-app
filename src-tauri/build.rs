fn main() {
    // scripts/fetch-node.mjs and scripts/bundle-persist.mjs fill these, and
    // tauri.conf.json bundles them. A checkout that hasn't run the scripts
    // still builds: the app then runs a Node on PATH and reports Firefox
    // support as missing.
    for dir in ["resources/node", "resources/firefox"] {
        std::fs::create_dir_all(dir).expect("create the bundled resource folders");
    }
    tauri_build::build()
}
