import { useEffect, useState, type ComponentType, type SVGProps } from "react";
import {
  APP_UP_TO_DATE,
  FIREFOX_RESTART,
  useApi,
  type AgentStatus,
  type AppUpdate,
  type AppUpdateProgress,
  type EngineStatus,
  type FirefoxSetup,
  type InstalledAddon,
  type SettingsTab,
  type StoreButtonStatus,
} from "../api";
import {
  Badge,
  BoxIcon,
  Button,
  Card,
  ChevronLeftIcon,
  ChevronRightIcon,
  ClockArrowIcon,
  CompassIcon,
  DownloadAppIcon,
  FlameIcon,
  GearIcon,
  LadybugIcon,
  PersonCircleIcon,
  PuzzleOutlineIcon,
  SealCheckIcon,
  Sheet,
  TerminalIcon,
  Toggle,
} from "../components";
import { cx } from "../components/cx";
import { bugReport, firefoxDownloadUrl, firefoxName, osName, profileLabel } from "../copy";
import { useEvent, useInstalled, useLicense, useLoaded } from "../hooks";
import { LicensePage } from "./License";
import { Divider, PopupRow, StateDot, ValueRow } from "./parts";
import { InstalledList, profileName } from "./RecentConversions";
import "./Settings.css";

const tabs: Array<{ id: SettingsTab; title: string; Icon: ComponentType<SVGProps<SVGSVGElement>> }> = [
  { id: "general", title: "General", Icon: GearIcon },
  { id: "license", title: "License", Icon: SealCheckIcon },
  { id: "extensions", title: "Extensions", Icon: PuzzleOutlineIcon },
];

/** Back and forward through the pages visited, like System Settings. */
function usePageHistory(initial: SettingsTab) {
  const [visited, setVisited] = useState<SettingsTab[]>([initial]);
  const [index, setIndex] = useState(0);
  const current = visited[index];
  return {
    current,
    canBack: index > 0,
    canForward: index < visited.length - 1,
    go(tab: SettingsTab) {
      if (tab === current) return;
      setVisited([...visited.slice(0, index + 1), tab]);
      setIndex(index + 1);
    },
    step(delta: number) {
      const target = index + delta;
      if (target >= 0 && target < visited.length) setIndex(target);
    },
  };
}

/** The Settings window (SettingsView): a sidebar of pages and one readable column. */
export default function Settings({ initialTab = "general" }: { initialTab?: SettingsTab }) {
  const api = useApi();
  const nav = usePageHistory(initialTab);
  const installed = useInstalled();
  const license = useLicense();
  const setup = useLoaded<FirefoxSetup>(() => api.firefoxSetup());

  // Settings opened again on a page while this window is up.
  useEffect(() => {
    nav.go(initialTab);
    // Only a new request moves the page; the user's own clicks stay.
  }, [initialTab]);

  const title = tabs.find((t) => t.id === nav.current)?.title ?? "";

  return (
    <div className="settings">
      <nav className="settings__sidebar" aria-label="Settings pages">
        {tabs.map(({ id, title: label, Icon }) => (
          <button
            key={id}
            type="button"
            className={cx("settings__tab", nav.current === id && "settings__tab--selected")}
            aria-current={nav.current === id ? "page" : undefined}
            onClick={() => nav.go(id)}
          >
            <Icon className="settings__tab-icon" />
            {label}
          </button>
        ))}
      </nav>
      <div className="settings__detail">
        <header className="settings__toolbar">
          <div className="settings__history">
            <button type="button" aria-label="Back" disabled={!nav.canBack} onClick={() => nav.step(-1)}>
              <ChevronLeftIcon />
            </button>
            <button type="button" aria-label="Forward" disabled={!nav.canForward} onClick={() => nav.step(1)}>
              <ChevronRightIcon />
            </button>
          </div>
          <h1 className="settings__title">{title}</h1>
        </header>
        <div className="settings__scroll" key={nav.current}>
          <div className="settings__page">
            {nav.current === "general" && <GeneralPage installed={installed.data ?? []} setup={setup.data} />}
            {nav.current === "license" && (
              <LicensePage
                license={license.data}
                installed={installed.data?.length ?? 0}
                onLicense={(status) => {
                  license.set(status);
                  void installed.reload();
                }}
              />
            )}
            {nav.current === "extensions" && (
              <ExtensionsPage
                installed={installed.data ?? []}
                setup={setup.data}
                licensed={license.data?.tier != null}
                onSetup={(next) => setup.set(next)}
                onUnlock={() => nav.go("license")}
              />
            )}
          </div>
        </div>
      </div>
    </div>
  );
}

// MARK: General

function GeneralPage({ installed, setup }: { installed: InstalledAddon[]; setup: FirefoxSetup | null }) {
  const api = useApi();
  const engine = useLoaded<EngineStatus>(() => api.engineStatus());
  const agent = useLoaded<AgentStatus>(() => api.agentStatus());

  async function reportBug() {
    const firefox = setup?.installs.find((i) => i.binary === setup.selected) ?? setup?.installs[0];
    const appVersion = await api.appVersion();
    await api.openUrl(
      bugReport(
        {
          appVersion,
          engineVersion: engine.data?.installed ?? null,
          firefoxVersion: firefox?.version ?? null,
          os: osName(),
        },
        agent.data?.lastError ?? null,
      ),
    );
  }

  return (
    <>
      <AppUpdateCard />
      <EngineCard engine={engine.data} onChanged={() => void engine.reload()} />
      {(installed.length > 0 || agent.data?.installed) && (
        <AgentCard agent={agent.data} installed={installed} setup={setup} onChanged={() => void agent.reload()} />
      )}
      <Card glass title="Support" symbol={<LadybugIcon />}>
        <Button variant="tertiary" onClick={() => void reportBug()}>
          Report a Bug
        </Button>
      </Card>
    </>
  );
}

/** "Downloading… 40%", or without a size, how much so far. */
export function downloadStatus(progress: AppUpdateProgress): string {
  if (progress.total && progress.total > 0) {
    return `Downloading… ${Math.min(100, Math.floor((progress.downloaded / progress.total) * 100))}%`;
  }
  return `Downloading… ${(progress.downloaded / 1_000_000).toFixed(1)} MB`;
}

/**
 * Settings → General → App updates: this version with Check for Updates, or
 * Update Now once a newer one is known (from a check here or the shell's own
 * launch check). Where Sparkle shows its windows on macOS, the row says it.
 */
function AppUpdateCard() {
  const api = useApi();
  const current = useLoaded(() => api.appVersion());
  const [update, setUpdate] = useState<AppUpdate | null>(null);
  const [status, setStatus] = useState<string | null>(null);
  const [working, setWorking] = useState(false);

  useEvent(() => api.onAppUpdateAvailable(setUpdate), [api]);
  useEvent(() => api.onAppUpdateProgress((p) => setStatus(downloadStatus(p))), [api]);

  function upToDate() {
    setUpdate(null);
    setStatus("Up to date");
    // A confirmation, not permanent chrome.
    window.setTimeout(() => setStatus((s) => (s === "Up to date" ? null : s)), 3000);
  }

  async function check() {
    setWorking(true);
    setStatus("Checking…");
    try {
      const found = await api.appUpdateCheck();
      if (found) {
        setUpdate(found);
        setStatus(null);
      } else upToDate();
    } catch (e) {
      setStatus((e as Error).message);
    } finally {
      setWorking(false);
    }
  }

  async function install() {
    setWorking(true);
    setStatus("Downloading…");
    try {
      // Lavaduct relaunches into the new version once this is done.
      await api.appUpdateInstall();
      setStatus("Installing…");
    } catch (e) {
      const message = (e as Error).message;
      if (message === APP_UP_TO_DATE) upToDate();
      else setStatus(message);
      setWorking(false);
    }
  }

  const shown = status ?? (update ? "Update available" : null);
  return (
    <Card glass title="App updates" symbol={<DownloadAppIcon />}>
      <ValueRow
        lead={<BoxIcon />}
        trailing={
          <>
            {shown && <span className="settings__status type-caption">{shown}</span>}
            {update ? (
              <Button variant="primary" disabled={working} onClick={() => void install()}>
                Update Now
              </Button>
            ) : (
              <Button variant="tertiary" disabled={working} onClick={() => void check()}>
                Check for Updates
              </Button>
            )}
          </>
        }
      >
        <span className="type-mono settings__mono">{update?.currentVersion ?? current.data ?? ""}</span>
      </ValueRow>
      {update && (
        <p className="settings__notes type-caption">
          Lavaduct {update.version} is available.{update.notes ? ` ${update.notes}` : ""}
        </p>
      )}
    </Card>
  );
}

/** Settings → General → Command-line tool: the converter's version and its update. */
function EngineCard({ engine, onChanged }: { engine: EngineStatus | null; onChanged: () => void }) {
  const api = useApi();
  const [status, setStatus] = useState<string | null>(null);
  const [working, setWorking] = useState(false);
  const available = engine?.installed != null && engine.latest != null && engine.latest !== engine.installed;

  async function check() {
    setWorking(true);
    setStatus("Checking…");
    try {
      const fresh = await api.engineStatus();
      if (fresh.installed == null || (fresh.latest != null && fresh.latest !== fresh.installed)) {
        setStatus("Installing…");
        await api.engineUpdate();
      }
      onChanged();
      setStatus("Up to date");
      // A confirmation, not permanent chrome.
      window.setTimeout(() => setStatus(null), 3000);
    } catch (e) {
      setStatus((e as Error).message);
    } finally {
      setWorking(false);
    }
  }

  async function update() {
    setWorking(true);
    setStatus("Installing…");
    try {
      await api.engineUpdate();
      onChanged();
      setStatus(null);
    } catch (e) {
      setStatus((e as Error).message);
    } finally {
      setWorking(false);
    }
  }

  return (
    <Card glass title="Command-line tool" symbol={<TerminalIcon />}>
      <ValueRow
        lead={<BoxIcon />}
        trailing={
          <>
            {(status ?? (available ? "Update available" : null)) && (
              <span className="settings__status type-caption">{status ?? "Update available"}</span>
            )}
            {available ? (
              <Button variant="primary" disabled={working} onClick={() => void update()}>
                Update Now
              </Button>
            ) : (
              <Button variant="tertiary" disabled={working} onClick={() => void check()}>
                Check for Updates
              </Button>
            )}
          </>
        }
      >
        <span className="type-mono settings__mono">{engine?.installed ?? "Not installed"}</span>
      </ValueRow>
    </Card>
  );
}

/** "Loaded 4 hours ago", as RelativeDateTimeFormatter puts it. */
export function loadedAgo(lastLoad: string | null, now: number = Date.now()): string {
  if (!lastLoad) return "Not loaded yet";
  const seconds = Math.round((Math.min(Date.parse(lastLoad), now) - now) / 1000);
  const units: Array<[Intl.RelativeTimeFormatUnit, number]> = [
    ["day", 86400],
    ["hour", 3600],
    ["minute", 60],
  ];
  const format = new Intl.RelativeTimeFormat("en", { numeric: "always" });
  for (const [unit, size] of units) {
    if (Math.abs(seconds) >= size) return `Loaded ${format.format(Math.round(seconds / size), unit)}`;
  }
  return `Loaded ${format.format(seconds, "second")}`;
}

/** Settings → General → Firefox agent: whether it runs, and when each profile last loaded. */
function AgentCard({
  agent,
  installed,
  setup,
  onChanged,
}: {
  agent: AgentStatus | null;
  installed: InstalledAddon[];
  setup: FirefoxSetup | null;
  onChanged: () => void;
}) {
  const api = useApi();
  const [restartError, setRestartError] = useState<string | null>(null);
  const [restarting, setRestarting] = useState(false);

  // The latest load per profile the add-ons live in.
  const profiles = new Map<string, string | null>();
  for (const addon of installed) {
    const seen = profiles.get(addon.profilePath);
    if (seen === undefined || (addon.lastLoad && (!seen || addon.lastLoad > seen))) {
      profiles.set(addon.profilePath, addon.lastLoad);
    }
  }

  async function restart() {
    setRestarting(true);
    try {
      await api.agentRestart();
    } catch (e) {
      setRestartError((e as Error).message);
    }
    // The agent takes a moment to come back.
    window.setTimeout(() => {
      setRestarting(false);
      onChanged();
    }, 1000);
  }

  const running = agent?.running === true;
  const stateText = agent == null ? "\u00a0" : !agent.installed ? "Not installed" : running ? "Running" : "Not running";
  const dot = agent == null ? "ash" : !agent.installed ? "red" : running ? "green" : "ash";

  return (
    <Card glass title="Firefox agent" symbol={<FlameIcon />} className="settings__card">
      <ValueRow
        lead={<StateDot tone={dot} />}
        trailing={
          <Button variant="tertiary" disabled={restarting} onClick={() => void restart()}>
            Restart Agent
          </Button>
        }
      >
        {stateText}
      </ValueRow>
      {agent?.lastError && <p className="settings__error type-caption">{agent.lastError}</p>}
      {[...profiles].map(([path, lastLoad]) => (
        <div key={path} className="settings__group">
          <Divider />
          <ValueRow
            lead={<PersonCircleIcon />}
            trailing={<span className="settings__status type-caption">{loadedAgo(lastLoad)}</span>}
          >
            {profileName(path, setup)}
          </ValueRow>
        </div>
      ))}
      <Sheet
        open={restartError != null}
        onClose={() => setRestartError(null)}
        width={300}
        title="Couldn't restart the Firefox agent"
      >
        <p className="vd-alert__message type-caption">{restartError}</p>
        <Button variant="primary" className="vd-alert__ok" onClick={() => setRestartError(null)}>
          OK
        </Button>
      </Sheet>
    </Card>
  );
}

// MARK: Extensions

function ExtensionsPage({
  installed,
  setup,
  licensed,
  onSetup,
  onUnlock,
}: {
  installed: InstalledAddon[];
  setup: FirefoxSetup | null;
  licensed: boolean;
  onSetup: (setup: FirefoxSetup) => void;
  onUnlock: () => void;
}) {
  const api = useApi();

  async function change(patch: { firefox?: string; profile?: string; autoUpdate?: boolean }) {
    if (!setup) return;
    await api.settingsSet(patch);
    // A different Firefox has different profiles, so that one asks again.
    if (patch.firefox) {
      onSetup(await api.firefoxSetup());
      return;
    }
    onSetup({
      ...setup,
      selectedProfile: patch.profile ?? setup.selectedProfile,
      autoUpdate: patch.autoUpdate ?? setup.autoUpdate,
    });
  }

  const autoUpdate = licensed && (setup?.autoUpdate ?? false);

  return (
    <>
      <Card glass title="Chrome Web Store" symbol={<CompassIcon />} className="settings__card">
        <StoreButtonRow />
        <Divider />
        {/* Without a license the switch reads, and stays, off. */}
        <Toggle checked={autoUpdate} disabled={!licensed || !setup} onChange={(on) => void change({ autoUpdate: on })}>
          Update Chrome Web Store extensions weekly
        </Toggle>
        {!licensed && (
          <div className="settings__unlock">
            <Badge tone="lava">FIREFOX</Badge>
            <button type="button" className="settings__link type-caption" onClick={onUnlock}>
              Unlock with a license
            </button>
          </div>
        )}
      </Card>

      <FirefoxCard setup={setup} onChange={(patch) => void change(patch)} />

      <Card glass title="Converted extensions" symbol={<ClockArrowIcon />}>
        {installed.length > 0 && <InstalledList installed={installed} setup={setup} />}
      </Card>
    </>
  );
}

/**
 * Settings → Extensions → Chrome Web Store: the Add to Firefox button on store
 * pages in Firefox, with its install and removal. Free, like converting itself.
 */
function StoreButtonRow() {
  const api = useApi();
  const status = useLoaded<StoreButtonStatus>(() => api.storeButtonStatus());
  const [working, setWorking] = useState<"installing" | "removing" | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [confirmRestart, setConfirmRestart] = useState(false);

  async function perform(action: "installing" | "removing", request: () => Promise<StoreButtonStatus>) {
    setWorking(action);
    setError(null);
    try {
      status.set(await request());
    } catch (e) {
      const message = (e as Error).message;
      // Firefox only lets go of it by restarting, which needs a yes first.
      if (action === "removing" && message === FIREFOX_RESTART) setConfirmRestart(true);
      else setError(message);
    } finally {
      setWorking(null);
    }
  }

  async function openStore() {
    setError(null);
    try {
      await api.storeOpen();
    } catch (e) {
      setError((e as Error).message);
    }
  }

  const state = status.data?.state ?? null;
  let actions = null;
  if (working) {
    actions = (
      <Button variant="tertiary" disabled>
        {working === "installing" ? "Installing…" : "Removing…"}
      </Button>
    );
  } else if (state === "on") {
    actions = (
      <>
        <Button variant="tertiary" onClick={() => void openStore()}>
          Open Store
        </Button>
        <Button variant="tertiary" onClick={() => void perform("removing", () => api.storeButtonRemove())}>
          Remove
        </Button>
      </>
    );
  } else if (state != null) {
    actions = (
      <Button
        variant="tertiary"
        disabled={state === "noFirefox"}
        onClick={() => void perform("installing", () => api.storeButtonInstall())}
      >
        Install
      </Button>
    );
  }

  let caption: string | null = null;
  if (state === "off") caption = "Adds an Add to Firefox button to Chrome Web Store pages in Firefox.";
  else if (state === "noFirefox") caption = "Install Firefox first.";
  else if (state === "on") caption = status.data?.arrivalNote ?? null;

  return (
    <div className="settings__group settings__group--tight">
      <div className="settings__row">
        <span className="settings__row-label">
          Add to Firefox button
          {state === "on" && <Badge tone="green">ON</Badge>}
        </span>
        {actions && <span className="settings__row-actions">{actions}</span>}
      </div>
      {caption && <p className="settings__notes type-caption">{caption}</p>}
      {error && <p className="settings__error type-caption">{error}</p>}
      <Sheet
        open={confirmRestart}
        onClose={() => setConfirmRestart(false)}
        width={300}
        title="Remove the Add to Firefox button?"
      >
        <p className="vd-alert__message type-caption">{FIREFOX_RESTART}</p>
        <div className="vd-alert__actions">
          <Button variant="tertiary" onClick={() => setConfirmRestart(false)}>
            Cancel
          </Button>
          <Button
            variant="primary"
            onClick={() => {
              setConfirmRestart(false);
              void perform("removing", () => api.storeButtonRemove(true));
            }}
          >
            Restart Firefox
          </Button>
        </div>
      </Sheet>
    </div>
  );
}

/** Settings → Extensions → Firefox: which install conversions go into, and the profile. */
function FirefoxCard({
  setup,
  onChange,
}: {
  setup: FirefoxSetup | null;
  onChange: (patch: { firefox?: string; profile?: string }) => void;
}) {
  const api = useApi();
  if (!setup) {
    return <Card glass title="Firefox" symbol={<FlameIcon />} className="settings__card" />;
  }
  const selected = setup.installs.find((i) => i.binary === setup.selected) ?? setup.installs[0];
  // The profile the next install goes into, so a deleted one reads as the default.
  const profile =
    setup.profiles.find((p) => p.path === setup.selectedProfile) ?? setup.profiles.find((p) => p.isDefault) ?? setup.profiles[0];

  return (
    <Card glass title="Firefox" symbol={<FlameIcon />} className="settings__card">
      {selected ? (
        <>
          <ValueRow lead={<StateDot tone="green" />}>
            {firefoxName(selected.channel)} <span className="type-mono settings__mono">{selected.version}</span>
          </ValueRow>
          {setup.installs.length > 1 && (
            <>
              <Divider />
              <PopupRow label="Install" value={selected.binary} onChange={(e) => onChange({ firefox: e.target.value })}>
                {setup.installs.map((install) => (
                  <option key={install.binary} value={install.binary}>
                    {firefoxName(install.channel)} {install.version}
                  </option>
                ))}
              </PopupRow>
            </>
          )}
          {setup.profiles.length > 1 && (
            <>
              <Divider />
              <PopupRow label="Profile" value={profile?.path ?? ""} onChange={(e) => onChange({ profile: e.target.value })}>
                {setup.profiles.map((p) => (
                  <option key={p.path} value={p.path}>
                    {profileLabel(p)}
                  </option>
                ))}
              </PopupRow>
            </>
          )}
        </>
      ) : (
        <ValueRow
          lead={<StateDot tone="ash" />}
          trailing={
            <Button variant="tertiary" onClick={() => void api.openUrl(firefoxDownloadUrl)}>
              Get Firefox
            </Button>
          }
        >
          <span className="settings__muted">Not installed</span>
        </ValueRow>
      )}
    </Card>
  );
}
