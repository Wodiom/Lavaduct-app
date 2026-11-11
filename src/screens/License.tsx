import { useState, type FormEvent } from "react";
import { useApi, type CheckoutSource, type LicenseStatus, type LicenseTier } from "../api";
import { Badge, Button, Card, FirefoxGlyph, KeyIcon, Row, SafariGlyph, Sheet, TextField } from "../components";
import { activationCopy, firefoxTiers, tierName, type TierInfo } from "../copy";
import { Divider } from "./parts";
import "./License.css";

/** TierIcon: the browsers a tier unlocks, Mixed with Firefox over Safari's corner. */
function TierIcon({ tier }: { tier: LicenseTier }) {
  if (tier === "mixed") {
    return (
      <span className="vd-tier-icon vd-tier-icon--pair" aria-hidden="true">
        <SafariGlyph className="vd-tier-icon__first" />
        <FirefoxGlyph className="vd-tier-icon__second" />
      </span>
    );
  }
  const Glyph = tier === "firefox" ? FirefoxGlyph : SafariGlyph;
  return (
    <span className="vd-tier-icon" aria-hidden="true">
      <Glyph />
    </span>
  );
}

/** TierRow: one license, its price and Buy, or ACTIVE when a key here covers it. */
export function TierRow({
  info,
  highlighted,
  owned,
  onBuy,
}: {
  info: TierInfo;
  highlighted: boolean;
  owned: boolean;
  onBuy: () => void;
}) {
  return (
    <Row
      className="vd-tier-row"
      leading={<TierIcon tier={info.tier} />}
      title={info.name}
      highlighted={highlighted}
      trailing={
        owned ? (
          <Badge className="vd-tier-row__active">ACTIVE</Badge>
        ) : (
          <>
            <span className="vd-tier-row__price type-body">{info.price}</span>
            <Button
              variant={highlighted ? "primary" : "tertiary"}
              className="vd-tier-row__buy"
              aria-label={`Buy ${info.name}`}
              onClick={onBuy}
            >
              Buy
            </Button>
          </>
        )
      }
    />
  );
}

/** What's typed into a key field and why the last try failed (KeyEntry). */
function useKeyEntry(onActivated: (status: LicenseStatus) => void) {
  const api = useApi();
  const [text, setText] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const hasText = text.trim().length > 0;

  // Success empties the field; a failure leaves the key in it to be fixed.
  async function submit(event?: FormEvent) {
    event?.preventDefault();
    if (!hasText || adding) return;
    setError(null);
    setAdding(true);
    try {
      const status = await api.licenseActivate(text.trim());
      setText("");
      onActivated(status);
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setAdding(false);
    }
  }
  return { text, setText, error, adding, hasText, submit };
}

function useBuy(source: CheckoutSource, installed: number) {
  const api = useApi();
  return async (tier: LicenseTier) => {
    await api.openUrl(await api.checkoutUrl(tier, source, installed));
  };
}

/** KeyErrorText: the last key's error in red, with Polar's portal when there's one to go to. */
function KeyError({ error, portalUrl }: { error: string | null; portalUrl: string | null | undefined }) {
  const api = useApi();
  if (!error) return null;
  return (
    <>
      <p className="vd-key-error type-caption">{error}</p>
      {portalUrl && (
        <Button variant="tertiary" onClick={() => void api.openUrl(portalUrl)}>
          Manage Activations
        </Button>
      )}
    </>
  );
}

/**
 * The paywall (ActivationView): the licenses, with Firefox's highlighted when
 * the free plan sent them here, and a field for a key bought already.
 */
export function ActivationSheet({
  open,
  highlightFirefox,
  license,
  installed,
  onLicense,
  onClose,
}: {
  open: boolean;
  highlightFirefox: boolean;
  license: LicenseStatus | null;
  /** How many add-ons are converted, reported with a purchase. */
  installed: number;
  onLicense: (status: LicenseStatus) => void;
  onClose: () => void;
}) {
  const buy = useBuy("paywall", installed);
  const entry = useKeyEntry((status) => {
    onLicense(status);
    if (status.firefoxUnlimited) onClose();
  });
  const owned = (tier: LicenseTier) => license?.tier === tier || (tier === "firefox" && license?.tier === "mixed");

  return (
    <Sheet open={open} onClose={onClose} width={460} className="vd-activation">
      <form className="vd-activation__body" onSubmit={entry.submit}>
        <KeyIcon className="vd-activation__key" />
        <h2 className="vd-activation__title type-heading-md">{license?.paywallTitle ?? "Choose a license"}</h2>
        <p className="vd-activation__message type-caption">{activationCopy.message}</p>
        <div className="vd-activation__tiers">
          {firefoxTiers.map((info) => (
            <TierRow
              key={info.tier}
              info={info}
              highlighted={highlightFirefox && !license?.firefoxUnlimited}
              owned={owned(info.tier)}
              onBuy={() => void buy(info.tier)}
            />
          ))}
        </div>
        <p className="vd-activation__message type-caption">{activationCopy.haveKey}</p>
        <TextField
          aria-label="License key"
          placeholder={activationCopy.placeholder}
          value={entry.text}
          disabled={entry.adding}
          invalid={entry.error != null}
          onChange={(e) => entry.setText(e.target.value)}
        />
        <KeyError error={entry.error} portalUrl={license?.portalUrl} />
        <div className="vd-activation__actions">
          <Button variant="primary" type="submit" disabled={!entry.hasText || entry.adding}>
            {entry.adding ? "Activating…" : "Activate"}
          </Button>
          <Button variant="tertiary" onClick={onClose}>
            Not Now
          </Button>
        </div>
      </form>
    </Sheet>
  );
}

/** Settings → License: what's unlocked, the key on this computer, a field, and upgrades. */
export function LicensePage({
  license,
  installed,
  onLicense,
}: {
  license: LicenseStatus | null;
  installed: number;
  onLicense: (status: LicenseStatus) => void;
}) {
  const api = useApi();
  const buy = useBuy("settings", installed);
  const entry = useKeyEntry(onLicense);
  const [confirming, setConfirming] = useState(false);
  const [removing, setRemoving] = useState(false);
  const [removeError, setRemoveError] = useState<string | null>(null);

  if (!license) return <Card glass className="vd-license" />;
  const tier = license.tier;
  const upgrades = license.firefoxUnlimited ? [] : firefoxTiers;

  async function remove() {
    setConfirming(false);
    setRemoving(true);
    setRemoveError(null);
    try {
      await api.licenseDeactivate();
      onLicense(await api.licenseStatus());
    } catch (e) {
      setRemoveError((e as Error).message);
    } finally {
      setRemoving(false);
    }
  }

  return (
    <Card glass className="vd-license">
      <p className="vd-license__summary type-body">{license.summary}</p>
      <KeyError error={license.problem ?? null} portalUrl={license.portalUrl} />
      {removeError && <p className="vd-key-error type-caption">{removeError}</p>}
      {tier && (
        <>
          <div className="vd-license__key">
            <Badge>{tierName(tier).toUpperCase()}</Badge>
            <span className="type-mono vd-license__hint" aria-label={`Key ending in ${license.keyHint ?? ""}`}>
              ••••{license.keyHint}
            </span>
            <Button
              variant="tertiary"
              disabled={removing}
              aria-label={`Remove the ${tierName(tier)} license`}
              onClick={() => setConfirming(true)}
            >
              Remove
            </Button>
          </div>
          <Divider />
        </>
      )}
      {/* Key entry lives here too, so someone who already bought can activate
          without waiting for the paywall. */}
      <form className="vd-license__form" onSubmit={entry.submit}>
        <TextField
          aria-label="License key"
          placeholder={activationCopy.placeholder}
          value={entry.text}
          disabled={entry.adding}
          invalid={entry.error != null}
          onChange={(e) => entry.setText(e.target.value)}
        />
        <KeyError error={entry.error} portalUrl={license.portalUrl} />
        <Button variant="primary" type="submit" disabled={!entry.hasText || entry.adding}>
          {entry.adding ? "Activating…" : "Activate"}
        </Button>
      </form>
      {upgrades.length > 0 && (
        <>
          <Divider />
          <div className="vd-license__tiers">
            {upgrades.map((info) => (
              <TierRow key={info.tier} info={info} highlighted={false} owned={false} onBuy={() => void buy(info.tier)} />
            ))}
          </div>
        </>
      )}
      <Sheet
        open={confirming}
        onClose={() => setConfirming(false)}
        width={300}
        title={tier ? `Remove the ${tierName(tier)} license from this computer?` : undefined}
      >
        <p className="vd-confirm__message type-caption">
          This frees it for another computer. You'll need the key to add it again.
        </p>
        <div className="vd-confirm__actions">
          <Button variant="tertiary" onClick={() => setConfirming(false)}>
            Cancel
          </Button>
          <Button variant="primary" className="vd-button--destructive" onClick={() => void remove()}>
            Remove
          </Button>
        </div>
      </Sheet>
    </Card>
  );
}
