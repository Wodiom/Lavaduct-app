import { Suspense, lazy, useEffect, useState } from "react";
import { isTauri } from "@tauri-apps/api/core";
import { getCurrentWebviewWindow } from "@tauri-apps/api/webviewWindow";
import type { SettingsTab } from "./api";
import Convert from "./screens/Convert";
import Settings from "./screens/Settings";

// The gallery only exists in development builds; production drops the import.
const Gallery = import.meta.env.DEV ? lazy(() => import("./screens/Gallery")) : null;

const settingsTabs: SettingsTab[] = ["general", "license", "extensions"];

function useHash(): string {
  const [hash, setHash] = useState(() => window.location.hash);
  useEffect(() => {
    const onChange = () => setHash(window.location.hash);
    window.addEventListener("hashchange", onChange);
    return () => window.removeEventListener("hashchange", onChange);
  }, []);
  return hash;
}

/**
 * Settings opened again while its window is up names the page to show; the
 * main window sends it as "settings-tab", which lands here as a hash change.
 */
function useSettingsTabRequests() {
  useEffect(() => {
    if (!isTauri()) return;
    const window_ = getCurrentWebviewWindow();
    if (window_.label !== "settings") return;
    let unlisten: (() => void) | undefined;
    void window_
      .listen<SettingsTab>("settings-tab", ({ payload }) => {
        window.location.hash = `#/settings/${payload}`;
      })
      .then((stop) => (unlisten = stop));
    return () => unlisten?.();
  }, []);
}

/** One bundle, two windows: the main window, and Settings at #/settings/<page>. */
export default function App() {
  const hash = useHash();
  useSettingsTabRequests();
  if (Gallery && hash === "#/gallery") {
    return (
      <Suspense fallback={null}>
        <Gallery />
      </Suspense>
    );
  }
  const settings = /^#\/settings(?:\/(\w+))?$/.exec(hash);
  if (settings) {
    const tab = settingsTabs.find((t) => t === settings[1]) ?? "general";
    return <Settings initialTab={tab} />;
  }
  return <Convert />;
}
