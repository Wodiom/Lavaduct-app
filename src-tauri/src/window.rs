//! Main window chrome: Mica on Windows 11, a solid surface everywhere else.

use serde::Serialize;
use tauri::{Manager, Runtime, WebviewWindow};

/// What the window draws behind the web content. The UI reads it to decide
/// whether its canvas is transparent (letting Mica through) or solid.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Material {
    #[cfg_attr(not(windows), allow(dead_code))]
    Mica,
    Solid,
}

/// Applies the platform backdrop to `window` and returns the one that took.
/// Mica needs Windows 11; on Windows 10 `apply_mica` fails and the window
/// falls back to the solid surface tokens like Linux and macOS.
pub fn apply_material<R: Runtime>(window: &WebviewWindow<R>) -> Material {
    #[cfg(windows)]
    {
        if window_vibrancy::apply_mica(window, None).is_ok() {
            return Material::Mica;
        }
    }
    #[cfg(not(windows))]
    let _ = window;
    Material::Solid
}

/// The backdrop chosen at startup, kept in app state for `window_material`.
pub struct WindowMaterial(pub Material);

#[tauri::command]
pub fn window_material<R: Runtime>(app: tauri::AppHandle<R>) -> Material {
    app.try_state::<WindowMaterial>()
        .map(|state| state.0)
        .unwrap_or(Material::Solid)
}

#[cfg(test)]
mod tests {
    use super::Material;

    #[test]
    fn material_serializes_lowercase() {
        assert_eq!(serde_json::to_string(&Material::Mica).unwrap(), "\"mica\"");
        assert_eq!(serde_json::to_string(&Material::Solid).unwrap(), "\"solid\"");
    }
}
