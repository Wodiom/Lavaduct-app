import { useEffect, useRef, useState, type FormEvent, type KeyboardEvent } from "react";
import { useApi, type FirefoxSetup, type InstalledAddon, type LicenseStatus } from "../api";
import {
  Badge,
  BrandLockup,
  Button,
  CheckIcon,
  CopyIcon,
  DropGlyph,
  GearIcon,
  ProgressBar,
  TextField,
  WarningIcon,
} from "../components";
import { cx } from "../components/cx";
import {
  conversionFailureReport,
  daysLeft,
  failedHeadline,
  firefoxDownloadUrl,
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
import { useConversion, type ConversionState } from "./useConversion";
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
  const { state, choose, reset, start, cancel, complete } = useConversion(() => {
    void license.reload();
    setPaywall(true);
  });
  const setup = useLoaded<FirefoxSetup>(() => api.firefoxSetup());
  const [dragging, setDragging] = useState(false);
  const [link, setLink] = useState("");
  const [linkError, setLinkError] = useState<string | null>(null);
  const [warning, setWarning] = useState<{ name: string; daysLeft: number } | null>(null);

  const phase = state.phase;
  const calm = phase === "idle" || phase === "done" || phase === "failed";
  const canDrop = calm && !state.preparing;
  // Drops arrive on a listener set up once; it reads the phase through this.
  const canDropRef = useRef(canDrop);
  canDropRef.current = canDrop;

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

  function submitLink(event?: FormEvent) {
    event?.preventDefault();
    if (!link.trim()) return;
    const parsed = parseStoreLink(link);
    if (!parsed) {
      setLinkError("That isn't a Chrome Web Store link or extension ID.");
      return;
    }
    setLinkError(null);
    setLink("");
    choose({ value: parsed.source, name: parsed.name, fromStore: true });
  }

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
          <CardContent state={state} dragging={dragging && canDrop} onCancel={() => void cancel()} onComplete={complete} />
        </div>

        {phase === "idle" && !state.preparing && (
          <form className="convert__link" onSubmit={submitLink}>
            <TextField
              aria-label="Chrome Web Store link"
              placeholder="Or paste a Chrome Web Store link"
              value={link}
              invalid={linkError != null}
              onChange={(e) => {
                setLink(e.target.value);
                setLinkError(null);
              }}
              onPaste={(e) => {
                const pasted = e.clipboardData.getData("text");
                const parsed = parseStoreLink(pasted);
                if (parsed) {
                  e.preventDefault();
                  setLink("");
                  setLinkError(null);
                  choose({ value: parsed.source, name: parsed.name, fromStore: true });
                }
              }}
            />
            {linkError && <p className="convert__link-error type-caption">{linkError}</p>}
          </form>
        )}

        <div className="convert__cta">
          <Cta
            state={state}
            noFirefox={noFirefox}
            onChoose={() => void pick()}
            onConvert={() => void start()}
            onGetFirefox={() => void api.openUrl(firefoxDownloadUrl)}
            onOpenFirefox={firefoxBinary ? () => void api.openPath(firefoxBinary) : null}
            onReset={reset}
            onReport={() => void report()}
          />
        </div>

        {calm && license.data?.freeBadge && (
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

function CardContent({
  state,
  dragging,
  onCancel,
  onComplete,
}: {
  state: ConversionState;
  dragging: boolean;
  onCancel: () => void;
  onComplete: () => void;
}) {
  if (state.preparing) {
    return (
      <div className="convert__stack">
        <span className="convert__spinner" role="progressbar" aria-label="Getting Viaduct ready" />
        <div className="convert__lines">
          <h2 className="type-heading-sm">Getting Viaduct ready</h2>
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
          <ExtensionTile />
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
          <ExtensionTile />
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
  onChoose,
  onConvert,
  onGetFirefox,
  onOpenFirefox,
  onReset,
  onReport,
}: {
  state: ConversionState;
  noFirefox: boolean;
  onChoose: () => void;
  onConvert: () => void;
  onGetFirefox: () => void;
  onOpenFirefox: (() => void) | null;
  onReset: () => void;
  onReport: () => void;
}) {
  switch (state.phase) {
    case "idle":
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
