import { render } from "@testing-library/react";
import type { ReactElement } from "react";
import { vi } from "vitest";
import {
  ApiContext,
  type Api,
  type AppUpdate,
  type AppUpdateProgress,
  type ConvertProgress,
  type InstalledAddon,
  type LicenseStatus,
} from "../api";

export const licensed: LicenseStatus = {
  tier: "firefox",
  keyHint: "651751",
  firefoxUnlimited: true,
  problem: null,
  portalUrl: "https://polar.sh/portal",
  freeLeft: 2,
  freeQuota: 2,
  freeBadge: null,
  paywallTitle: "Choose a license",
  summary: "Firefox is unlimited on this computer.",
};

export const freePlan: LicenseStatus = {
  tier: null,
  keyHint: null,
  firefoxUnlimited: false,
  problem: null,
  portalUrl: "https://polar.sh/portal",
  freeLeft: 1,
  freeQuota: 2,
  freeBadge: "1 free conversion left",
  paywallTitle: "Choose a license",
  summary: "1 of 2 free conversions left. On the free plan, Lavaduct removes what you convert after 7 days.",
};

export const profilePath = "/home/sam/.mozilla/firefox/k2v9q1xa.default-release";

export function addon(overrides: Partial<InstalledAddon> = {}): InstalledAddon {
  return {
    id: "addon@darkreader.org",
    name: "Dark Reader",
    version: "4.9.96",
    profilePath,
    lastLoad: null,
    removesAt: null,
    ...overrides,
  };
}

/** An Api whose every call is a spy with a quiet default, and whose events tests can fire. */
export function fakeApi(overrides: Partial<Api> = {}) {
  const progress = new Set<(p: ConvertProgress) => void>();
  const changed = new Set<() => void>();
  const updates = new Set<(u: AppUpdate) => void>();
  const updateProgress = new Set<(p: AppUpdateProgress) => void>();
  const storeRequests = new Set<() => void>();
  const listen = <T,>(set: Set<T>) => (handler: T) => {
    set.add(handler);
    return Promise.resolve(() => void set.delete(handler));
  };
  const api: Api = {
    convert: vi.fn(() => new Promise<never>(() => {})),
    convertCancel: vi.fn(async () => {}),
    convertLog: vi.fn(async () => [] as string[]),
    sourceIcon: vi.fn(async () => null),
    installedList: vi.fn(async () => [] as InstalledAddon[]),
    addonRemove: vi.fn(async () => {}),
    addonUpdate: vi.fn(async (id: string) => addon({ id })),
    firefoxSetup: vi.fn(async () => ({
      installs: [{ binary: "/usr/lib/firefox/firefox", channel: "release", version: "146.0" }],
      selected: "/usr/lib/firefox/firefox",
      profiles: [
        { name: "default-release", path: profilePath, isDefault: true, open: true },
        { name: "work", path: "/home/sam/.mozilla/firefox/p8c2m4ze.work", isDefault: false, open: false },
      ],
      selectedProfile: profilePath,
      autoUpdate: false,
    })),
    settingsSet: vi.fn(async () => {}),
    agentStatus: vi.fn(async () => ({ installed: true, running: true, lastError: null })),
    agentRestart: vi.fn(async () => {}),
    engineStatus: vi.fn(async () => ({ installed: "2.0.0", latest: "2.0.0", usable: true })),
    engineUpdate: vi.fn(async () => {}),
    licenseStatus: vi.fn(async () => licensed),
    licenseActivate: vi.fn(async () => licensed),
    licenseDeactivate: vi.fn(async () => {}),
    checkoutUrl: vi.fn(async (tier: string) => `https://buy.polar.sh/${tier}`),
    onConvertProgress: vi.fn(listen(progress)),
    onInstalledChanged: vi.fn(listen(changed)),
    onFreePlanWarning: vi.fn(async () => () => {}),
    appUpdateCheck: vi.fn(async () => null),
    appUpdateInstall: vi.fn(async () => {}),
    onAppUpdateAvailable: vi.fn(listen(updates)),
    onAppUpdateProgress: vi.fn(listen(updateProgress)),
    onFileDrop: vi.fn(async () => () => {}),
    storeButtonStatus: vi.fn(async () => ({ state: "off" as const, arrivalNote: null })),
    storeButtonInstall: vi.fn(async () => ({ state: "on" as const, arrivalNote: null })),
    storeButtonRemove: vi.fn(async () => ({ state: "off" as const, arrivalNote: null })),
    storeOpen: vi.fn(async () => {}),
    storeRequestTake: vi.fn(async () => null),
    onStoreRequest: vi.fn(listen(storeRequests)),
    openUrl: vi.fn(async () => {}),
    openPath: vi.fn(async () => {}),
    pickSource: vi.fn(async () => "/home/sam/Downloads/Dark Reader.crx"),
    openSettings: vi.fn(async () => {}),
    focusWindow: vi.fn(async () => {}),
    appVersion: vi.fn(async () => "0.1.0"),
    ...overrides,
  };
  return {
    api,
    emitProgress: (p: ConvertProgress) => progress.forEach((h) => h(p)),
    emitInstalledChanged: () => changed.forEach((h) => h()),
    emitAppUpdate: (u: AppUpdate) => updates.forEach((h) => h(u)),
    emitAppUpdateProgress: (p: AppUpdateProgress) => updateProgress.forEach((h) => h(p)),
    emitStoreRequest: () => storeRequests.forEach((h) => h()),
  };
}

export function renderWith(api: Api, ui: ReactElement) {
  return render(<ApiContext.Provider value={api}>{ui}</ApiContext.Provider>);
}
