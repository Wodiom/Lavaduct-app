import { invoke, isTauri } from "@tauri-apps/api/core";

export type Material = "mica" | "solid";

/**
 * Asks the shell which backdrop the window got and tags <html> with it, so
 * the canvas turns transparent over Mica. Outside Tauri (a plain browser
 * during development) the window is always solid.
 */
export async function applyWindowMaterial(root: HTMLElement = document.documentElement): Promise<Material> {
  const material: Material = isTauri() ? await invoke<Material>("window_material") : "solid";
  root.dataset.material = material;
  return material;
}
