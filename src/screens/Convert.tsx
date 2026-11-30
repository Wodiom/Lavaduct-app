import { useCallback, useEffect, useRef, useState, type KeyboardEvent } from "react";
import { useApi, type FirefoxSetup, type InstalledAddon, type LicenseStatus, type StoreRequest } from "../api";
import {
  Badge,
  BrandLockup,
  Button,
  CheckIcon,
  CopyIcon,
  DropGlyph,
  GearIcon,
  ProgressBar,
  WarningIcon,
} from "../components";
import { cx } from "../components/cx";
import {
  conversionFailureReport,
  daysLeft,
  failedHeadline,
  diskAccessNote,
  firefoxDownloadUrl,
  fullDiskAccessUrl,
  osName,
  parseStoreLink,
  removalWarning,
  sourceName,
  stageCopy,
} from "../copy";
import { useEvent, useInstalled, useLicense, useLoaded } from "../hooks";
import { ConversionOrbit } from "./ConversionOrbit";
import { ActivationSheet } from "./License";
import { ExtensionTile } from "./parts";
import { RecentConversions } from "./RecentConversions";
import { useConversion, type ConversionState, type Source } from "./useConversion";
import "./Convert.css";

/** How many orbiting parts each stage has absorbed (ConvertPhase.track index). */
function absorbedFor(state: ConversionState): number {
  switch (state.stage) {
    case "converting":
      return 2;
    case "installing":
    case "done":
      return 5;
    default:
      return 0;
  }
}

/** What the card calls a store request: the page's name, else the link's. */
function storeSource(request: StoreRequest): Source {
  const name = request.name ?? parseStoreLink(request.source)?.name ?? request.id;
  return { value: request.source, name, fromStore: true };
}

/** Before Rust's first report a run is unpacking, or downloading a store link. */
function runningCopy(state: ConversionState) {
  if (state.phase === "finishing") return stageCopy.finishing;
  if (state.stage) return stageCopy[state.stage];
  return state.source?.fromStore ? stageCopy.downloading : { title: "Unpacking extension", subtitle: "Opening the package" };
}

/**
 * The main window (UserModeView): one card that holds the whole flow, a
 * single button below it that changes with the phase, then what's installed.
 */
export default function Convert() {
  const api = useApi();
  const installed = useInstalled();
  const license = useLicense();
  const [paywall, setPaywall] = useState(false);
  // The source the last store request started, so its free-limit paywall can come to the front.
  const storeRun = useRef<Source | null>(null);
  const { state, choose, reset, start, run, cancel, complete } = useConversion((source) => {
    void license.reload();
    setPaywall(true);
    // The click came from Firefox, so Lavaduct is likely behind it.
    if (source === storeRun.current) void api.focusWindow();
  });
  const sourceIcon = useSourceIcon(state.source);
  const setup = useLoaded<FirefoxSetup>(() => api.firefoxSetup());
  const [dragging, setDragging] = useState(false);
  const [warning, setWarning] = useState<{ name: string; daysLeft: number } | null>(null);

  const phase = state.phase;
  const calm = phase === "idle" || phase === "done" || phase === "failed";
  const canDrop = calm && !state.preparing;
  // Drops arrive on a listener set up once; it reads the phase through this.
  const canDropRef = useRef(canDrop);
  canDropRef.current = canDrop;
  // Store requests wait for a calm window. One behind the paywall still runs,
  // so its store page hears about the free limit instead of waiting.
  const canTake = canDrop;
  const canTakeRef = useRef(canTake);
  canTakeRef.current = canTake;

  // Add to Firefox clicks on store pages queue up in Rust. Each one converts
  // right away when the window is free, or once the run in progress ends.
  const taking = useRef(false);
  const askAgain = useRef(false);
  const held = useRef<Source | null>(null);
  const takeRequest = useCallback(async () => {
    if (taking.current) {
      // One that arrived mid-ask could otherwise sit in the queue until the next run ends.
      askAgain.current = true;
      return;
    }
    if (!canTakeRef.current) return;
    taking.current = true;
    askAgain.current = false;
    try {
      if (!held.current) {
        const request = await api.storeRequestTake();
        if (request) held.current = storeSource(request);
      }
      // Something else may have started while asking; then it waits for the next calm moment.
      const source = held.current;
      if (source && canTakeRef.current) {
        held.current = null;
        storeRun.current = source;
        // Busy from here on, even before the next render says so.
        canTakeRef.current = false;
        void run(source);
      }
    } catch {
      // Nothing to show; the next request or calm moment asks again.
    } finally {
      taking.current = false;
    }
    if (askAgain.current) void takeRequest();
  }, [api, run]);

  useEvent(() => api.onStoreRequest(() => void takeRequest()), [api, takeRequest]);

  // On launch, and whenever the window settles after a run.
  useEffect(() => {
    if (canTake) void takeRequest();
  }, [canTake, takeRequest]);

  useEvent(
    () =>
      api.onFileDrop((event) => {
        if (event.type === "enter") setDragging(true);
        else if (event.type === "leave") setDragging(false);
        else {
          setDragging(false);
          const path = event.paths[0];
          if (path && canDropRef.current) choose({ value: path, name: sourceName(path), fromStore: false });
        }
      }),
    [api, choose],
  );

  useEvent(() => api.onFreePlanWarning((w) => setWarning({ name: w.name, daysLeft: w.daysLeft })), [api]);

  async function pick() {
    const path = await api.pickSource();
    if (path) choose({ value: path, name: sourceName(path), fromStore: false });
  }

  // A Chrome Web Store link pasted anywhere in the window converts it, as a
  // drop does. Text fields keep their own paste.
  useEffect(() => {
    function onPaste(event: ClipboardEvent) {
      if (!canDropRef.current) return;
      const target = event.target as HTMLElement | null;
      if (target?.closest("input, textarea, [contenteditable]")) return;
      const parsed = parseStoreLink(event.clipboardData?.getData("text") ?? "");
      if (!parsed) return;
      event.preventDefault();
      choose({ value: parsed.source, name: parsed.name, fromStore: true });
    }
    document.addEventListener("paste", onPaste);
    return () => document.removeEventListener("paste", onPaste);
  }, [choose]);

  /** Clicking the card (re)opens the picker whenever nothing is running. */
  function reselect() {
    if (!canDrop) return;
    reset();
    void pick();
  }

  async function report() {
    const [appVersion, engine] = await Promise.all([api.appVersion(), api.engineStatus().catch(() => null)]);
    const firefox = setup.data?.installs.find((i) => i.binary === setup.data?.selected);
    await api.openUrl(
      conversionFailureReport(state.source?.name ?? "Extension", state.error, {
        appVersion,
        engineVersion: engine?.installed ?? null,
        firefoxVersion: firefox?.version ?? null,
        os: osName(),
      }),
    );
  }

  const firefoxBinary = setup.data?.selected ?? setup.data?.installs[0]?.binary ?? null;
  const noFirefox = setup.data != null && setup.data.installs.length === 0;
  const needsDiskAccess = setup.data?.needsDiskAccess === true;

  return (
    <main className="convert">
      <button
        type="button"
        className="convert__settings"
        aria-label="Settings"
        title="Settings"
        onClick={() => void api.openSettings()}
      >
        <GearIcon />
      </button>
      <div className="convert__column">
        <BrandLockup subtitle="Run Chrome extensions in Firefox." />
        <div
          className={cx(
            "convert__card",
            phase === "converting" || phase === "finishing" ? "convert__card--tall" : null,
            state.source == null && phase === "idle" && !state.preparing && "convert__card--empty",
            dragging && canDrop && "convert__card--active",
            canDrop && "convert__card--clickable",
          )}
          onClick={reselect}
          role={canDrop ? "button" : undefined}
          tabIndex={canDrop ? 0 : undefined}
          aria-label={canDrop ? "Choose extension" : undefined}
          onKeyDown={(e: KeyboardEvent) => {
            if (canDrop && (e.key === "Enter" || e.key === " ")) {
              e.preventDefault();
              reselect();
            }
          }}
        >
          <CardContent
            state={state}
            sourceIcon={sourceIcon}
            dragging={dragging && canDrop}
            onCancel={() => void cancel()}
            onComplete={complete}
          />
        </div>

        <div className="convert__cta">
          <Cta
            state={state}
            noFirefox={noFirefox}
            needsDiskAccess={needsDiskAccess}
            onOpenDiskAccess={() => void api.openUrl(fullDiskAccessUrl)}
            onChoose={() => void pick()}
            onConvert={() => void start()}
            onGetFirefox={() => void api.openUrl(firefoxDownloadUrl)}
            onOpenFirefox={firefoxBinary ? () => void api.openPath(firefoxBinary) : null}
            onReset={reset}
            onReport={() => void report()}
          />
        </div>

        {phase === "idle" && needsDiskAccess && <p className="convert__free type-caption">{diskAccessNote}</p>}

        {calm && !needsDiskAccess && license.data?.freeBadge && (
          <p
            className={cx(
              "convert__free type-caption",
              license.data.freeLeft === 0 && "convert__free--spent",
            )}
          >
            {license.data.freeBadge}
          </p>
        )}

        {calm && license.data && !license.data.firefoxUnlimited && (
          <RemovalNotice
            installed={installed.data ?? []}
            warning={warning}
            onUpgrade={() => {
              setWarning(null);
              setPaywall(true);
            }}
          />
        )}

        {calm && <RecentConversions installed={installed.data ?? []} setup={setup.data} />}
      </div>

      <ActivationSheet
        open={paywall}
        highlightFirefox
        license={license.data}
        installed={installed.data?.length ?? 0}
        onLicense={(status: LicenseStatus) => {
          license.set(status);
          void installed.reload();
        }}
        onClose={() => setPaywall(false)}
      />
    </main>
  );
}

/** A picked file or folder's icon, read once per source. Store links have none until they're downloaded. */
function useSourceIcon(source: Source | null): string | null {
  const api = useApi();
  const [icon, setIcon] = useState<{ path: string; url: string | null } | null>(null);
  const path = source && !source.fromStore ? source.value : null;
  useEffect(() => {
    if (!path) return;
    let live = true;
    api.sourceIcon(path).then(
      (url) => live && setIcon({ path, url }),
      () => {},
    );
    return () => {
      live = false;
    };
  }, [api, path]);
  return path && icon?.path === path ? icon.url : null;
}

function CardContent({
  state,
  sourceIcon,
  dragging,
  onCancel,
  onComplete,
}: {
  state: ConversionState;
  sourceIcon: string | null;
  dragging: boolean;
  onCancel: () => void;
  onComplete: () => void;
}) {
  if (state.preparing) {
    return (
      <div className="convert__stack">
        <span className="convert__spinner" role="progressbar" aria-label="Getting Lavaduct ready" />
        <div className="convert__lines">
          <h2 className="type-heading-sm">Getting Lavaduct ready</h2>
          <p className="type-caption">Downloading the converter engine. This happens once.</p>
        </div>
      </div>
    );
  }

  switch (state.phase) {
    case "idle":
      if (!state.source) {
        return (
          <div className="convert__stack">
            <DropGlyph active={dragging} />
            <h2 className="type-heading-sm">{dragging ? "Release to add" : "Drop extension here"}</h2>
          </div>
        );
      }
      return (
        <div className="convert__stack convert__stack--pop">
          <ExtensionTile icon={sourceIcon} />
          <h2 className="convert__name type-heading-md">{state.source.name}</h2>
          {state.source.fromStore && <p className="type-caption">Chrome Web Store</p>}
        </div>
      );

    case "converting":
    case "finishing": {
      const copy = runningCopy(state);
      // The run can't be stopped once it's handing the add-on to Firefox.
      const cancelDisabled = state.phase === "finishing" || state.stage === "installing" || state.stage === "done";
      return (
        <div className="convert__stack convert__stack--tight" onClick={(e) => e.stopPropagation()}>
          <ConversionOrbit
            absorbed={absorbedFor(state)}
            finishing={state.phase === "finishing"}
            onComplete={onComplete}
          />
          <div className="convert__lines convert__lines--running" aria-live="polite">
            <h2 key={copy.title} className="convert__running-title type-heading-sm">
              {copy.title}
            </h2>
            <p className="type-caption">{copy.subtitle}</p>
          </div>
          <div className="convert__progress">
            <ProgressBar fraction={state.fraction} finishing={state.phase === "finishing"} aria-label="Conversion progress" />
          </div>
          <Button variant="ghost" disabled={cancelDisabled} onClick={onCancel}>
            Cancel
          </Button>
        </div>
      );
    }

    case "done":
      return (
        <div className="convert__stack convert__stack--pop">
          <ExtensionTile icon={state.result?.icon ?? sourceIcon} />
          <h2 className="convert__name type-heading-md">{state.result?.name ?? state.source?.name}</h2>
          <Badge tone="green" icon>
            Installed in Firefox
          </Badge>
          {state.result?.pending && state.result.arrivalNote && (
            <p className="convert__note type-caption">{state.result.arrivalNote}</p>
          )}
        </div>
      );

    case "failed":
      return (
        <div className="convert__stack convert__stack--tight">
          <WarningIcon className="convert__failed-mark" cutout="var(--color-canvas)" />
          <h2 className="convert__failed-title type-heading-sm">{failedHeadline(state.stage)}</h2>
          <p className="convert__failed-summary type-caption">{state.error ?? "Copy the log to see what went wrong"}</p>
          <CopyLog />
        </div>
      );
  }
}

/** Copy log: the run's output for a report, under the failure. Hidden when there's none. */
function CopyLog() {
  const api = useApi();
  const [lines, setLines] = useState<string[]>([]);
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    let alive = true;
    api
      .convertLog()
      .then((log) => alive && setLines(log))
      .catch(() => undefined);
    return () => {
      alive = false;
    };
  }, [api]);
  if (lines.length === 0) return null;
  return (
    <Button
      variant="ghost"
      className="convert__copy type-caption"
      onClick={(e) => {
        e.stopPropagation();
        void navigator.clipboard.writeText(lines.join("\n")).then(() => setCopied(true));
      }}
    >
      {copied ? <CheckIcon /> : <CopyIcon />}
      {copied ? "Copied" : "Copy log"}
    </Button>
  );
}

function Cta({
  state,
  noFirefox,
  needsDiskAccess,
  onOpenDiskAccess,
  onChoose,
  onConvert,
  onGetFirefox,
  onOpenFirefox,
  onReset,
  onReport,
}: {
  state: ConversionState;
  noFirefox: boolean;
  needsDiskAccess: boolean;
  onOpenDiskAccess: () => void;
  onChoose: () => void;
  onConvert: () => void;
  onGetFirefox: () => void;
  onOpenFirefox: (() => void) | null;
  onReset: () => void;
  onReport: () => void;
}) {
  switch (state.phase) {
    case "idle":
      // Without it neither a new conversion nor the add-ons already kept reach Firefox.
      if (needsDiskAccess) {
        return (
          <Button variant="primary" className="convert__wide" onClick={onOpenDiskAccess}>
            Open Full Disk Access
          </Button>
        );
      }
      if (!state.source) {
        return (
          <Button variant="primary" disabled={state.preparing} onClick={onChoose}>
            Choose extension
          </Button>
        );
      }
      // Converting for Firefox needs Firefox on this computer first.
      if (noFirefox) {
        return (
          <Button variant="primary" className="convert__wide" onClick={onGetFirefox}>
            Get Firefox
          </Button>
        );
      }
      return (
        <Button variant="primary" className="convert__wide" disabled={state.preparing} onClick={onConvert}>
          {state.preparing ? "Getting ready…" : "Convert & Install"}
        </Button>
      );
    case "done":
      return (
        <>
          {onOpenFirefox && (
            <Button variant="primary" className="convert__wide" onClick={onOpenFirefox}>
              Open Firefox
            </Button>
          )}
          <Button variant="ghost" onClick={onReset}>
            Convert another
          </Button>
        </>
      );
    case "failed":
      return (
        <>
          <Button variant="primary" className="convert__wide" onClick={onReset}>
            Try again
          </Button>
          <Button variant="tertiary" className="convert__wide" onClick={onReport}>
            Report this issue
          </Button>
        </>
      );
    default:
      // While converting, Cancel lives inside the card.
      return null;
  }
}

/**
 * The free plan's next removal once it's three days out (the first warning,
 * or one the shell just sent), with the way to keep it.
 */
function RemovalNotice({
  installed,
  warning,
  onUpgrade,
}: {
  installed: InstalledAddon[];
  warning: { name: string; daysLeft: number } | null;
  onUpgrade: () => void;
}) {
  const soonest = installed
    .filter((a) => a.removesAt != null)
    .map((a) => ({ name: a.name, daysLeft: daysLeft(a.removesAt as string) }))
    .sort((a, b) => a.daysLeft - b.daysLeft)[0];
  const due = warning ?? (soonest && soonest.daysLeft <= 3 ? soonest : null);
  if (!due) return null;
  return (
    <button type="button" className="convert__removal type-caption" onClick={onUpgrade}>
      {removalWarning(due.name, due.daysLeft)}. Upgrade to keep it.
    </button>
  );
}
