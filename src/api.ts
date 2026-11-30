import { createContext, useContext } from "react";
import { getVersion } from "@tauri-apps/api/app";
import { invoke, isTauri } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { WebviewWindow } from "@tauri-apps/api/webviewWindow";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { open as openDialog } from "@tauri-apps/plugin-dialog";
import { openPath, openUrl } from "@tauri-apps/plugin-opener";
import { createMockApi } from "./api.mock";

/*
 * The Tauri command surface the screens call, typed. Inside the app every
 * call goes to Rust; in a plain browser (vite dev, parity screenshots) a mock
 * with the same shapes stands in, so every screen renders without the shell.
 * Rust reports failures as a user-facing string; the wrappers reject with an
 * Error carrying it.
 */

export type ConvertStage = "downloading" | "converting" | "installing" | "done";

export interface ConvertProgress {
  stage: ConvertStage;
  /** 0…1 */
  fraction: number;
  message: string;
}

export interface ConvertResult {
  id: string;
  name: string;
  version: string;
  /** Firefox only gets it the next time it opens. */
  pending?: boolean;
  /** The line the done card shows when it's pending. */
  arrivalNote?: string | null;
  /** The extension's icon as a data: URL. */
  icon?: string | null;
}

export interface InstalledAddon {
  id: string;
  name: string;
  version: string;
  profilePath: string;
  /** RFC 3339; when the agent last loaded it into Firefox. */
  lastLoad: string | null;
  /** RFC 3339; set on the free plan, when Lavaduct removes it. */
  removesAt: string | null;
  /** The extension's icon as a data: URL; none for add-ons converted before icons were kept. */
  icon?: string | null;
}

export interface FirefoxInstall {
  binary: string;
  channel: string;
  version: string;
}

export interface FirefoxProfile {
  name: string;
  path: string;
  isDefault: boolean;
  /** Firefox has it open right now. */
  open: boolean;
}

export interface FirefoxSetup {
  installs: FirefoxInstall[];
  /** The binary conversions go into. */
  selected: string | null;
  profiles: FirefoxProfile[];
  selectedProfile: string | null;
  /** The weekly store-update switch, when the shell reports it. */
  autoUpdate?: boolean;
  /** macOS: Lavaduct can't read Firefox's profiles until it has Full Disk Access. */
  needsDiskAccess?: boolean;
}

export interface SettingsPatch {
  firefox?: string | null;
  profile?: string | null;
  autoUpdate?: boolean | null;
}

export interface AgentStatus {
  installed: boolean;
  running: boolean;
  lastError: string | null;
}

export interface EngineStatus {
  installed: string | null;
  latest: string | null;
  usable: boolean;
}

export type LicenseTier = "firefox" | "safari" | "mixed";

export interface LicenseStatus {
  tier: LicenseTier | null;
  keyHint: string | null;
  firefoxUnlimited: boolean;
  /** What the launch check found wrong with the key, for the License page. */
  problem?: string | null;
  /** Polar's customer portal, where an old computer's activation can go. */
  portalUrl?: string | null;
  freeLeft: number;
  freeQuota: number;
  /** "2 free conversions left" under the drop card; null when unlimited. */
  freeBadge: string | null;
  /** The paywall's heading, which only mentions the quota once it's spent. */
  paywallTitle: string;
  /** The License page's first line. */
  summary: string;
}

/** What `convert` rejects with when the free conversions are spent. */
export const FREE_LIMIT = "free-limit";
/** What `convert` rejects with after `convert_cancel`. */
export const CANCELLED = "Conversion cancelled.";
/**
 * What `addon_remove` rejects with when Firefox has the add-on's profile open
 * and only lets go by restarting (FirefoxRestartPrompt's title and message).
 */
export const FIREFOX_RESTART = "Firefox will restart once. Your tabs come back.";

/** Where a Buy was clicked, reported with the checkout. */
export type CheckoutSource = "paywall" | "settings";

/** A newer Lavaduct on GitHub Releases. */
export interface AppUpdate {
  version: string;
  currentVersion: string;
  notes: string | null;
  /** RFC 3339 */
  date: string | null;
}

export interface AppUpdateProgress {
  /** Bytes so far. */
  downloaded: number;
  total: number | null;
}

/** What `app_update_install` rejects with when there's nothing to install. */
export const APP_UP_TO_DATE = "Lavaduct is up to date.";

export interface FreePlanWarning {
  id: string;
  name: string;
  daysLeft: number;
}

/** Settings → Extensions → the Add to Firefox button on Chrome Web Store pages. */
export interface StoreButtonStatus {
  state: "on" | "off" | "noFirefox";
  /** Set right after an install that only arrives the next time Firefox opens. */
  arrivalNote: string | null;
}

/** An Add to Firefox click on a store page, waiting for the main window to convert it. */
export interface StoreRequest {
  /** Chrome Web Store id. */
  id: string;
  /** What `convert` takes: https://chromewebstore.google.com/detail/<id> */
  source: string;
  /** The name the store page showed; null when it sent none. */
  name: string | null;
}

export type Unlisten = () => void;

/** A drag over the window: where it is, and the paths once dropped. */
export type FileDropEvent =
  | { type: "enter" }
  | { type: "leave" }
  | { type: "drop"; paths: string[] };

export type SettingsTab = "general" | "license" | "extensions";

export interface Api {
  convert(source: string): Promise<ConvertResult>;
  convertCancel(): Promise<void>;
  /** The last run's log lines, for Copy log. */
  convertLog(): Promise<string[]>;
  /** A picked file or folder's icon as a data: URL; null when it has none. */
  sourceIcon(path: string): Promise<string | null>;
  installedList(): Promise<InstalledAddon[]>;
  /** `restartFirefox`: the user agreed to the restart removal needs. */
  addonRemove(id: string, restartFirefox?: boolean): Promise<void>;
  addonUpdate(id: string): Promise<InstalledAddon>;
  firefoxSetup(): Promise<FirefoxSetup>;
  settingsSet(patch: SettingsPatch): Promise<void>;
  agentStatus(): Promise<AgentStatus>;
  agentRestart(): Promise<void>;
  engineStatus(): Promise<EngineStatus>;
  engineUpdate(): Promise<void>;
  licenseStatus(): Promise<LicenseStatus>;
  licenseActivate(key: string): Promise<LicenseStatus>;
  licenseDeactivate(): Promise<void>;
  /** `installed`: how many add-ons are converted, reported with the purchase. */
  checkoutUrl(tier: LicenseTier, source: CheckoutSource, installed: number): Promise<string>;
  /** Null when this is the newest Lavaduct. */
  appUpdateCheck(): Promise<AppUpdate | null>;
  /** Downloads and installs the update, then relaunches. */
  appUpdateInstall(): Promise<void>;
  storeButtonStatus(): Promise<StoreButtonStatus>;
  storeButtonInstall(): Promise<StoreButtonStatus>;
  /** Rejects with FIREFOX_RESTART until `restartFirefox` allows the restart. */
  storeButtonRemove(restartFirefox?: boolean): Promise<StoreButtonStatus>;
  /** The Chrome Web Store in the Firefox the button lives in. */
  storeOpen(): Promise<void>;
  /** The oldest store install waiting, taken off the queue; null when none is. */
  storeRequestTake(): Promise<StoreRequest | null>;

  onConvertProgress(handler: (progress: ConvertProgress) => void): Promise<Unlisten>;
  onInstalledChanged(handler: () => void): Promise<Unlisten>;
  onFreePlanWarning(handler: (warning: FreePlanWarning) => void): Promise<Unlisten>;
  onAppUpdateAvailable(handler: (update: AppUpdate) => void): Promise<Unlisten>;
  onAppUpdateProgress(handler: (progress: AppUpdateProgress) => void): Promise<Unlisten>;
  onFileDrop(handler: (event: FileDropEvent) => void): Promise<Unlisten>;
  /** A store install is waiting; take it with `storeRequestTake`. */
  onStoreRequest(handler: () => void): Promise<Unlisten>;

  /** A web page in the default browser. */
  openUrl(url: string): Promise<void>;
  /** A program or file with the system (Open Firefox). */
  openPath(path: string): Promise<void>;
  /**
   * The system file picker. It takes a .crx or .zip, or an unpacked folder by
   * its manifest.json (the pickers on Windows and Linux can't offer files and
   * folders at once), which gives the folder. Null when cancelled.
   */
  pickSource(): Promise<string | null>;
  /** Settings is its own window, as on macOS. */
  openSettings(tab?: SettingsTab): Promise<void>;
  /** Brings the main window to the front. */
  focusWindow(): Promise<void>;
  appVersion(): Promise<string>;
}

/** Rust's Err(String) arrives as a bare string; the UI gets an Error. */
async function call<T>(command: string, args?: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(command, args);
  } catch (error) {
    throw error instanceof Error ? error : new Error(String(error));
  }
}

async function subscribe<T>(event: string, handler: (payload: T) => void): Promise<Unlisten> {
  return listen<T>(event, (e) => handler(e.payload));
}

export function createTauriApi(): Api {
  return {
    convert: (source) => call("convert", { source }),
    convertCancel: () => call("convert_cancel"),
    convertLog: () => call("convert_log"),
    sourceIcon: (path) => call("source_icon", { path }),
    installedList: () => call("installed_list"),
    addonRemove: (id, restartFirefox = false) => call("addon_remove", { id, restartFirefox }),
    addonUpdate: (id) => call("addon_update", { id }),
    firefoxSetup: () => call("firefox_setup"),
    settingsSet: ({ firefox = null, profile = null, autoUpdate = null }) =>
      call("settings_set", { firefox, profile, autoUpdate }),
    agentStatus: () => call("agent_status"),
    agentRestart: () => call("agent_restart"),
    engineStatus: () => call("engine_status"),
    engineUpdate: () => call("engine_update"),
    licenseStatus: () => call("license_status"),
    licenseActivate: (key) => call("license_activate", { key }),
    licenseDeactivate: () => call("license_deactivate"),
    checkoutUrl: (tier, source, installed) => call("checkout_url", { tier, source, installed }),
    appUpdateCheck: () => call("app_update_check"),
    appUpdateInstall: () => call("app_update_install"),
    storeButtonStatus: () => call("store_button_status"),
    storeButtonInstall: () => call("store_button_install"),
    storeButtonRemove: (restartFirefox = false) => call("store_button_remove", { restartFirefox }),
    storeOpen: () => call("store_open"),
    storeRequestTake: () => call("store_request_take"),

    onConvertProgress: (handler) => subscribe("convert-progress", handler),
    onInstalledChanged: (handler) => subscribe<null>("installed-changed", () => handler()),
    onFreePlanWarning: (handler) => subscribe("free-plan-warning", handler),
    onAppUpdateAvailable: (handler) => subscribe("app-update-available", handler),
    onAppUpdateProgress: (handler) => subscribe("app-update-progress", handler),
    onStoreRequest: (handler) => subscribe<null>("store-request", () => handler()),
    onFileDrop(handler) {
      return getCurrentWebview().onDragDropEvent(({ payload }) => {
        if (payload.type === "enter") handler({ type: "enter" });
        else if (payload.type === "leave") handler({ type: "leave" });
        else if (payload.type === "drop") handler({ type: "drop", paths: payload.paths });
      });
    },

    openUrl: (url) => openUrl(url),
    openPath: (path) => openPath(path),
    async pickSource() {
      const picked = await openDialog({
        title: "Choose extension",
        filters: [{ name: "Chrome extension (.crx, .zip, or a folder's manifest.json)", extensions: ["crx", "zip", "json"] }],
      });
      if (typeof picked !== "string") return null;
      return /[\\/]manifest\.json$/i.test(picked) ? picked.replace(/[\\/]manifest\.json$/i, "") : picked;
    },
    async openSettings(tab = "general") {
      const url = `index.html#/settings/${tab}`;
      const existing = await WebviewWindow.getByLabel("settings");
      if (existing) {
        await existing.emit("settings-tab", tab);
        await existing.setFocus();
        return;
      }
      new WebviewWindow("settings", {
        url,
        title: "Settings",
        width: 720,
        height: 580,
        minWidth: 680,
        minHeight: 520,
        center: true,
      });
    },
    focusWindow: () => getCurrentWindow().setFocus(),
    appVersion: getVersion,
  };
}

export const api: Api = isTauri() ? createTauriApi() : createMockApi();

export const ApiContext = createContext<Api>(api);

export function useApi(): Api {
  return useContext(ApiContext);
}
