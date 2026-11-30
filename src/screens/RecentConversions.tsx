import { useState } from "react";
import { FIREFOX_RESTART, useApi, type FirefoxSetup, type InstalledAddon } from "../api";
import {
  ArrowClockwiseIcon,
  Button,
  FirefoxGlyph,
  FolderIcon,
  OpenAppIcon,
  Row,
  Sheet,
  TrashIcon,
  WarningIcon,
} from "../components";
import { convertedButBrokenReport, osName, removalLine } from "../copy";
import { MonogramTile, ExtensionTile } from "./parts";
import "./RecentConversions.css";

/** What a row says under the name: the version, or when the free plan removes it. */
export function addonStatus(addon: InstalledAddon, now: number = Date.now()): string {
  return addon.removesAt ? removalLine(addon.removesAt, now) : `Version ${addon.version}`;
}

/** The profile's name in Firefox, else its folder name. */
export function profileName(path: string, setup: FirefoxSetup | null | undefined): string {
  return setup?.profiles.find((p) => p.path === path)?.name ?? path.split(/[\\/]/).filter(Boolean).pop() ?? path;
}

/**
 * Removing and updating one add-on, with the outcome kept for the alert. A
 * removal Firefox refuses keeps its row and says why.
 */
export interface ActionFailure {
  addon: InstalledAddon;
  title: string;
  message: string;
  /** Firefox only lets go of it by restarting, which waits for a yes. */
  needsRestart: boolean;
}

export function useAddonActions() {
  const api = useApi();
  const [busy, setBusy] = useState<Record<string, "removing" | "updating">>({});
  const [failure, setFailure] = useState<ActionFailure | null>(null);

  async function run(addon: InstalledAddon, kind: "removing" | "updating", restartFirefox = false): Promise<boolean> {
    setBusy((b) => ({ ...b, [addon.id]: kind }));
    try {
      if (kind === "removing") await api.addonRemove(addon.id, restartFirefox);
      else await api.addonUpdate(addon.id);
      return true;
    } catch (e) {
      const message = (e as Error).message;
      setFailure({
        addon,
        title: kind === "removing" ? `Couldn't remove ${addon.name}` : `Couldn't update ${addon.name}`,
        message,
        needsRestart: kind === "removing" && message === FIREFOX_RESTART,
      });
      return false;
    } finally {
      setBusy(({ [addon.id]: _, ...rest }) => rest);
    }
  }

  return {
    busy,
    failure,
    dismissFailure: () => setFailure(null),
    remove: (addon: InstalledAddon, restartFirefox = false) => run(addon, "removing", restartFirefox),
    update: (addon: InstalledAddon) => run(addon, "updating"),
  };
}

/**
 * The alert for a remove or update that didn't go through. When Firefox has
 * to restart to let the add-on go, it offers Restart Firefox, and `onRestart`
 * tries again with the restart allowed.
 */
export function FailureAlert({
  failure,
  onClose,
  onRestart,
}: {
  failure: ActionFailure | null;
  onClose: () => void;
  onRestart: (addon: InstalledAddon) => void;
}) {
  return (
    <Sheet open={failure != null} onClose={onClose} width={300} title={failure?.title}>
      <p className="vd-alert__message type-caption">{failure?.message}</p>
      {failure?.needsRestart ? (
        <div className="vd-alert__actions">
          <Button variant="tertiary" onClick={onClose}>
            Not Now
          </Button>
          <Button
            variant="primary"
            onClick={() => {
              onClose();
              onRestart(failure.addon);
            }}
          >
            Restart Firefox
          </Button>
        </div>
      ) : (
        <Button variant="primary" className="vd-alert__ok" onClick={onClose}>
          OK
        </Button>
      )}
    </Sheet>
  );
}

/**
 * The main window's quiet list under the button: add-ons persist keeps,
 * soonest free-plan removal first, as rows that open their detail sheet.
 */
export function RecentConversions({ installed, setup }: { installed: InstalledAddon[]; setup: FirefoxSetup | null }) {
  const [selected, setSelected] = useState<string | null>(null);
  if (installed.length === 0) return null;
  const sorted = [...installed].sort(
    (a, b) => (a.removesAt ? Date.parse(a.removesAt) : Infinity) - (b.removesAt ? Date.parse(b.removesAt) : Infinity),
  );
  const record = installed.find((a) => a.id === selected) ?? null;

  return (
    <section className="vd-recent">
      <h2 className="vd-recent__heading type-caption">Recently converted</h2>
      <div className="vd-recent__list">
        {sorted.slice(0, 5).map((addon) => (
          <Row
            key={addon.id}
            variant="list"
            leading={<MonogramTile name={addon.name} icon={addon.icon} />}
            title={addon.name}
            subtitle={
              <>
                <FirefoxGlyph className="vd-recent__glyph" />
                <span className={addon.removesAt ? "vd-recent__removal" : undefined}>{addonStatus(addon)}</span>
              </>
            }
            onClick={() => setSelected(addon.id)}
          />
        ))}
      </div>
      <AddonSheet addon={record} setup={setup} onClose={() => setSelected(null)} />
    </section>
  );
}

/** HistoryDetailSheet for an add-on in Firefox. */
function AddonSheet({
  addon,
  setup,
  onClose,
}: {
  addon: InstalledAddon | null;
  setup: FirefoxSetup | null;
  onClose: () => void;
}) {
  const api = useApi();
  const actions = useAddonActions();
  const busy = addon ? actions.busy[addon.id] : undefined;
  const firefox = setup?.installs.find((i) => i.binary === setup.selected) ?? setup?.installs[0];

  // The sheet stays up until the removal's outcome is known: the failure, or
  // the Restart Firefox offer, shows over it.
  async function remove(target: InstalledAddon, restartFirefox = false) {
    if (await actions.remove(target, restartFirefox)) onClose();
  }

  async function report() {
    if (!addon) return;
    const [appVersion, engine] = await Promise.all([api.appVersion(), api.engineStatus().catch(() => null)]);
    await api.openUrl(
      convertedButBrokenReport(addon.name, addon.version, {
        appVersion,
        engineVersion: engine?.installed ?? null,
        firefoxVersion: firefox?.version ?? null,
        os: osName(),
      }),
    );
  }

  return (
    <>
      <Sheet open={addon != null} onClose={() => !busy && onClose()} width={340} className="vd-addon">
        {addon && (
          <div className="vd-addon__body">
            <div className="vd-addon__head">
              <ExtensionTile glow icon={addon.icon} />
              <h2 className="vd-addon__name type-heading-md">{addon.name}</h2>
              <p className="vd-addon__when type-caption">
                <FirefoxGlyph />
                {addon.removesAt ? `${addonStatus(addon)} from Firefox` : `Version ${addon.version} in Firefox`}
              </p>
            </div>
            <div className="vd-addon__path">
              <FolderIcon />
              <span className="type-caption" title={addon.profilePath}>
                {profileName(addon.profilePath, setup)}
              </span>
            </div>
            <div className="vd-addon__actions">
              {firefox && (
                <Button
                  variant="primary"
                  onClick={() => {
                    void api.openPath(firefox.binary);
                    onClose();
                  }}
                >
                  <OpenAppIcon />
                  Open Firefox
                </Button>
              )}
              <Button variant="tertiary" disabled={busy != null} onClick={() => void actions.update(addon)}>
                <ArrowClockwiseIcon />
                {busy === "updating" ? "Updating…" : "Update"}
              </Button>
              <div className="vd-addon__footer">
                <Button variant="ghost" disabled={busy != null} onClick={() => void remove(addon)}>
                  {busy === "removing" ? "Removing…" : "Remove"}
                </Button>
                <Button variant="ghost" title="It installed but doesn't work right in Firefox" onClick={() => void report()}>
                  Report a Problem
                </Button>
                <span className="vd-addon__spacer" />
                <Button variant="ghost" disabled={busy != null} onClick={onClose}>
                  Close
                </Button>
              </div>
            </div>
          </div>
        )}
      </Sheet>
      <FailureAlert
        failure={actions.failure}
        onClose={actions.dismissFailure}
        onRestart={(a) => void remove(a, true)}
      />
    </>
  );
}

/** Settings → Extensions → Converted extensions: every add-on with update and remove. */
export function InstalledList({ installed, setup }: { installed: InstalledAddon[]; setup: FirefoxSetup | null }) {
  const actions = useAddonActions();
  return (
    <div className="vd-installed">
      {installed.map((addon) => {
        const busy = actions.busy[addon.id];
        return (
          <div key={addon.id} className="vd-installed__row">
            <MonogramTile name={addon.name} size={28} icon={addon.icon} />
            <div className="vd-installed__text">
              <span className="vd-installed__name type-body-strong">{addon.name}</span>
              <span className="vd-installed__meta type-caption">
                <FirefoxGlyph />
                {profileName(addon.profilePath, setup)} · {addon.version}
              </span>
              {addon.removesAt && (
                <span className="vd-installed__removal type-caption">
                  <WarningIcon cutout="var(--color-surface-elevated)" />
                  {removalLine(addon.removesAt)} on the free plan
                </span>
              )}
            </div>
            <Button
              variant="ghost"
              className="vd-installed__icon"
              aria-label={`Update ${addon.name}`}
              title="Update to the store's latest version"
              disabled={busy != null}
              onClick={() => void actions.update(addon)}
            >
              {busy === "updating" ? <span className="vd-installed__spin" /> : <ArrowClockwiseIcon />}
            </Button>
            <Button
              variant="ghost"
              className="vd-installed__icon vd-installed__trash"
              aria-label={`Remove ${addon.name}`}
              title="Remove this extension"
              disabled={busy != null}
              onClick={() => void actions.remove(addon)}
            >
              {busy === "removing" ? <span className="vd-installed__spin" /> : <TrashIcon />}
            </Button>
          </div>
        );
      })}
      <FailureAlert
        failure={actions.failure}
        onClose={actions.dismissFailure}
        onRestart={(a) => void actions.remove(a, true)}
      />
    </div>
  );
}
