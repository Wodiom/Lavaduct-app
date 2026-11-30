import {
  APP_UP_TO_DATE,
  CANCELLED,
  FIREFOX_RESTART,
  FREE_LIMIT,
  type AgentStatus,
  type Api,
  type AppUpdate,
  type AppUpdateProgress,
  type ConvertProgress,
  type ConvertResult,
  type EngineStatus,
  type FileDropEvent,
  type FirefoxSetup,
  type FreePlanWarning,
  type InstalledAddon,
  type LicenseStatus,
  type SettingsTab,
  type StoreButtonStatus,
} from "./api";

/*
 * Stands in for the Rust side when the UI runs in a plain browser, so every
 * screen can be opened and screenshotted without the shell. `?mock=` picks a
 * starting state:
 *
 *   licensed   a Firefox license, two add-ons kept for good (the default)
 *   free       no license, two add-ons on the free plan's clock
 *   spent      as free, with both free conversions used
 *   empty      nothing converted yet, no license
 *   nofirefox  as free, with no Firefox found
 *   noengine   the converter engine still has to download
 *   nodiskaccess  as free, before macOS grants Full Disk Access
 *
 * `&update` makes a newer Lavaduct available to the App updates row.
 *
 * A source containing "fail" fails the way an outdated engine does, and one
 * containing "hold" stops partway so the converting card stays up.
 */

type Scenario = "licensed" | "free" | "spent" | "empty" | "nofirefox" | "noengine" | "nodiskaccess";

const DAY = 24 * 3600 * 1000;

function scenarioFromUrl(): Scenario {
  const value = new URLSearchParams(window.location.search).get("mock");
  const known: Scenario[] = ["licensed", "free", "spent", "empty", "nofirefox", "noengine", "nodiskaccess"];
  return known.find((s) => s === value) ?? "licensed";
}

function addons(scenario: Scenario, now: number): InstalledAddon[] {
  if (scenario === "empty" || scenario === "noengine") return [];
  const free = scenario !== "licensed";
  const profilePath = "/home/sam/.mozilla/firefox/k2v9q1xa.default-release";
  return [
    {
      id: "addon@darkreader.org",
      name: "Dark Reader",
      version: "4.9.96",
      profilePath,
      lastLoad: new Date(now - 4 * 3600 * 1000).toISOString(),
      removesAt: free ? new Date(now + 2.5 * DAY).toISOString() : null,
    },
    {
      id: "uBlock0@raymondhill.net",
      name: "uBlock Origin Lite",
      version: "2025.1106.1525",
      profilePath,
      lastLoad: new Date(now - 4 * 3600 * 1000).toISOString(),
      removesAt: free ? new Date(now + 6.5 * DAY).toISOString() : null,
    },
  ];
}

export function createMockApi(scenario: Scenario = scenarioFromUrl()): Api {
  const now = Date.now();
  const portal = "https://polar.sh/magicelk235/portal";
  let installed = addons(scenario, now);
  const quota = 2;
  // LicenseManager's lines for a status, so the mock reads like the real thing.
  const licensed = (keyHint: string): LicenseStatus => ({
    tier: "firefox",
    keyHint,
    firefoxUnlimited: true,
    problem: null,
    portalUrl: portal,
    freeLeft: quota,
    freeQuota: quota,
    freeBadge: null,
    paywallTitle: "Choose a license",
    summary: "Firefox is unlimited on this computer.",
  });
  const free = (left: number): LicenseStatus => ({
    tier: null,
    keyHint: null,
    firefoxUnlimited: false,
    problem: null,
    portalUrl: portal,
    freeLeft: left,
    freeQuota: quota,
    freeBadge:
      left > 0
        ? `${left} free conversion${left === 1 ? "" : "s"} left`
        : "No free conversions left. Activate a license to keep going.",
    paywallTitle: left > 0 ? "Choose a license" : `You've used your ${quota} free conversions`,
    summary: `${left} of ${quota} free conversions left. On the free plan, Lavaduct removes what you convert after 7 days.`,
  });
  let license: LicenseStatus = scenario === "licensed" ? licensed("651751") : free(scenario === "spent" ? 0 : quota);
  const setup: FirefoxSetup =
    scenario === "nofirefox"
      ? { installs: [], selected: null, profiles: [], selectedProfile: null, autoUpdate: false }
      : {
          installs: [
            { binary: "/usr/lib/firefox/firefox", channel: "release", version: "146.0" },
            { binary: "/opt/firefox-nightly/firefox", channel: "nightly", version: "148.0a1" },
          ],
          selected: "/usr/lib/firefox/firefox",
          profiles: [
            { name: "default-release", path: "/home/sam/.mozilla/firefox/k2v9q1xa.default-release", isDefault: true, open: true },
            { name: "work", path: "/home/sam/.mozilla/firefox/p8c2m4ze.work", isDefault: false, open: false },
          ],
          selectedProfile: "/home/sam/.mozilla/firefox/k2v9q1xa.default-release",
          autoUpdate: scenario === "licensed",
          needsDiskAccess: scenario === "nodiskaccess",
        };
  let engine: EngineStatus =
    scenario === "noengine"
      ? { installed: null, latest: "2.0.0", usable: false }
      : { installed: "2.0.0", latest: "2.0.0", usable: true };
  const agent: AgentStatus = { installed: true, running: true, lastError: null };
  let storeButton: StoreButtonStatus = { state: scenario === "nofirefox" ? "noFirefox" : "off", arrivalNote: null };

  const progressHandlers = new Set<(p: ConvertProgress) => void>();
  const changedHandlers = new Set<() => void>();
  const warningHandlers = new Set<(w: FreePlanWarning) => void>();
  const updateHandlers = new Set<(u: AppUpdate) => void>();
  const updateProgressHandlers = new Set<(p: AppUpdateProgress) => void>();
  let appUpdate: AppUpdate | null = new URLSearchParams(window.location.search).has("update")
    ? { version: "0.2.0", currentVersion: "0.1.0", notes: "Faster conversions.", date: "2026-11-10T09:00:00Z" }
    : null;
  let cancelRun: (() => void) | null = null;
  let log: string[] = [];

  const emitProgress = (p: ConvertProgress) => progressHandlers.forEach((h) => h(p));
  const changed = () => changedHandlers.forEach((h) => h());
  const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));
  const add = <T>(set: Set<T>, handler: T) => {
    set.add(handler);
    return Promise.resolve(() => void set.delete(handler));
  };

  async function convert(source: string): Promise<ConvertResult> {
    if (!license.firefoxUnlimited && license.freeLeft === 0) throw new Error(FREE_LIMIT);
    let cancelled = false;
    const cancelledError = new Error(CANCELLED);
    log = [`lavaduct ${source}`];
    cancelRun = () => {
      cancelled = true;
    };
    const steps: ConvertProgress[] = [
      ...(source.startsWith("http") || /^[a-p]{32}$/.test(source)
        ? [{ stage: "downloading" as const, fraction: 0.06, message: "Downloading from Chrome Web Store" }]
        : []),
      { stage: "converting", fraction: 0.2, message: "Unpacking extension" },
      { stage: "converting", fraction: 0.45, message: "Converting for Firefox" },
      { stage: "installing", fraction: 0.8, message: "Adding to Firefox" },
    ];
    for (const step of steps) {
      if (cancelled) throw cancelledError;
      emitProgress(step);
      log.push(step.message);
      await wait(700);
      if (source.includes("fail") && step.fraction >= 0.45) {
        cancelRun = null;
        log.push("error: manifest_version 3 background.service_worker needs engine >= 2.1.0");
        throw new Error("Firefox needs a newer converter than Lavaduct can get right now. Try again later.");
      }
      if (source.includes("hold") && step.fraction >= 0.45) {
        while (!cancelled) await wait(200);
      }
    }
    if (cancelled) throw cancelledError;
    cancelRun = null;
    emitProgress({ stage: "done", fraction: 1, message: "" });
    const name = source.split(/[\\/]/).pop()?.replace(/\.(crx|zip)$/i, "") || "Extension";
    const addon: InstalledAddon = {
      id: `${name.toLowerCase().replace(/\W+/g, "-")}@lavaduct`,
      name,
      version: "1.0.0",
      profilePath: setup.selectedProfile ?? "",
      lastLoad: null,
      removesAt: license.firefoxUnlimited ? null : new Date(Date.now() + 7 * DAY).toISOString(),
    };
    installed = [addon, ...installed.filter((a) => a.id !== addon.id)];
    if (!license.firefoxUnlimited) license = free(license.freeLeft - 1);
    changed();
    // With Firefox closed, the agent loads it the next time Firefox opens.
    const pending = !setup.profiles.some((p) => p.path === setup.selectedProfile && p.open);
    return {
      id: addon.id,
      name: addon.name,
      version: addon.version,
      pending,
      arrivalNote: pending ? "Arrives the next time you open Firefox." : null,
    };
  }

  return {
    convert,
    async convertCancel() {
      cancelRun?.();
    },
    convertLog: async () => [...log],
    // Without the shell there's no file to read; the card shows the puzzle piece.
    sourceIcon: async () => null,
    installedList: async () => installed.map((a) => ({ ...a })),
    async addonRemove(id, restartFirefox = false) {
      await wait(400);
      // An add-on in the profile Firefox has open needs the restart.
      const addon = installed.find((a) => a.id === id);
      const open = setup.profiles.some((p) => p.path === addon?.profilePath && p.open);
      if (open && !restartFirefox) throw new Error(FIREFOX_RESTART);
      installed = installed.filter((a) => a.id !== id);
      changed();
    },
    async addonUpdate(id) {
      await wait(600);
      const addon = installed.find((a) => a.id === id);
      if (!addon) throw new Error("That add-on isn't installed anymore.");
      changed();
      return { ...addon };
    },
    firefoxSetup: async () => structuredClone(setup),
    async settingsSet(patch) {
      if (patch.firefox != null) setup.selected = patch.firefox;
      if (patch.profile != null) setup.selectedProfile = patch.profile;
      if (patch.autoUpdate != null) setup.autoUpdate = patch.autoUpdate;
    },
    agentStatus: async () => ({ ...agent }),
    async agentRestart() {
      await wait(300);
      agent.running = true;
    },
    engineStatus: async () => ({ ...engine }),
    async engineUpdate() {
      await wait(1500);
      engine = { installed: engine.latest, latest: engine.latest, usable: true };
    },
    licenseStatus: async () => ({ ...license }),
    async licenseActivate(key) {
      await wait(500);
      if (!/^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/i.test(key.trim())) {
        throw new Error("That key wasn't found. Copy it again from your purchase email.");
      }
      license = licensed(key.trim().slice(-6));
      installed = installed.map((a) => ({ ...a, removesAt: null }));
      changed();
      return { ...license };
    },
    async licenseDeactivate() {
      await wait(300);
      license = free(0);
    },
    appUpdateCheck: async () => {
      await wait(600);
      if (appUpdate) updateHandlers.forEach((h) => h({ ...appUpdate! }));
      return appUpdate ? { ...appUpdate } : null;
    },
    async appUpdateInstall() {
      if (!appUpdate) throw new Error(APP_UP_TO_DATE);
      const total = 18_000_000;
      for (let downloaded = 0; downloaded <= total; downloaded += 3_000_000) {
        updateProgressHandlers.forEach((h) => h({ downloaded, total }));
        await wait(250);
      }
      // The real app relaunches here; the mock just stops having an update.
      appUpdate = null;
    },
    storeButtonStatus: async () => ({ ...storeButton }),
    async storeButtonInstall() {
      await wait(800);
      if (storeButton.state === "noFirefox") throw new Error("Install Firefox first.");
      storeButton = { state: "on", arrivalNote: null };
      return { ...storeButton };
    },
    async storeButtonRemove() {
      await wait(500);
      if (storeButton.state !== "noFirefox") storeButton = { state: "off", arrivalNote: null };
      return { ...storeButton };
    },
    async storeOpen() {
      window.open("https://chromewebstore.google.com/", "_blank", "noopener");
    },
    storeRequestTake: async () => null,
    checkoutUrl: async (tier, source, count) => `https://buy.polar.sh/viaduct-${tier}?source=${source}&installed=${count}`,

    onConvertProgress: (handler) => add(progressHandlers, handler),
    onInstalledChanged: (handler) => add(changedHandlers, handler),
    onFreePlanWarning: (handler) => add(warningHandlers, handler),
    onAppUpdateAvailable: (handler) => add(updateHandlers, handler),
    onAppUpdateProgress: (handler) => add(updateProgressHandlers, handler),
    // Store clicks come from Firefox, which a plain browser doesn't have.
    onStoreRequest: async () => () => {},
    onFileDrop(handler: (event: FileDropEvent) => void) {
      // A browser hands over file names, not paths; the name is enough here.
      let depth = 0;
      const enter = (e: DragEvent) => {
        e.preventDefault();
        if (depth++ === 0) handler({ type: "enter" });
      };
      const over = (e: DragEvent) => e.preventDefault();
      const leave = () => {
        if (--depth === 0) handler({ type: "leave" });
      };
      const drop = (e: DragEvent) => {
        e.preventDefault();
        depth = 0;
        const names = Array.from(e.dataTransfer?.files ?? []).map((f) => f.name);
        handler(names.length ? { type: "drop", paths: names } : { type: "leave" });
      };
      window.addEventListener("dragenter", enter);
      window.addEventListener("dragover", over);
      window.addEventListener("dragleave", leave);
      window.addEventListener("drop", drop);
      return Promise.resolve(() => {
        window.removeEventListener("dragenter", enter);
        window.removeEventListener("dragover", over);
        window.removeEventListener("dragleave", leave);
        window.removeEventListener("drop", drop);
      });
    },

    async openUrl(url) {
      window.open(url, "_blank", "noopener");
    },
    async openPath() {},
    pickSource: async () => "/home/sam/Downloads/Return YouTube Dislike.crx",
    async openSettings(tab: SettingsTab = "general") {
      window.location.hash = `#/settings/${tab}`;
    },
    async focusWindow() {
      window.focus();
    },
    appVersion: async () => "0.1.0",
  };
}
