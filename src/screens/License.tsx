import { useState, type FormEvent } from "react";
import { useApi, type CheckoutSource, type LicenseStatus } from "../api";
import { Badge, Button, Card, KeyIcon, Sheet, TextField } from "../components";
import { keyPlaceholder, tierName } from "../copy";
import { Divider } from "./parts";
import "./License.css";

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

/** Opens the Firefox license's checkout. */
function useBuy(source: CheckoutSource, installed: number) {
  const api = useApi();
  return async () => {
    await api.openUrl(await api.checkoutUrl("firefox", source, installed));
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

/** The paywall (ActivationView): a field for a key bought already, and a way to buy one. */
export function ActivationSheet({
  open,
  license,
  installed,
  onLicense,
  onClose,
}: {
  open: boolean;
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

  return (
    <Sheet open={open} onClose={onClose} width={460} className="vd-activation">
      <form className="vd-activation__body" onSubmit={entry.submit}>
        <KeyIcon className="vd-activation__key" />
        <h2 className="vd-activation__title type-heading-md">{license?.paywallTitle ?? "Get a license"}</h2>
        <TextField
          aria-label="License key"
          placeholder={keyPlaceholder}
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
          <Button variant="tertiary" onClick={() => void buy()}>
            Buy a License
          </Button>
          <Button variant="tertiary" onClick={onClose}>
            Not Now
          </Button>
        </div>
      </form>
    </Sheet>
  );
}

/** Settings → License: what's unlocked, the key on this computer, and a field and Buy a License until Firefox is unlimited. */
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
        </>
      )}
      {/* Unlimited leaves nothing to activate or buy. Key entry lives here too,
          so someone who already bought can activate without waiting for the paywall. */}
      {!license.firefoxUnlimited && (
        <>
          {tier && <Divider />}
          <form className="vd-license__form" onSubmit={entry.submit}>
            <TextField
              aria-label="License key"
              placeholder={keyPlaceholder}
              value={entry.text}
              disabled={entry.adding}
              invalid={entry.error != null}
              onChange={(e) => entry.setText(e.target.value)}
            />
            <KeyError error={entry.error} portalUrl={license.portalUrl} />
            <div className="vd-license__actions">
              <Button variant="primary" type="submit" disabled={!entry.hasText || entry.adding}>
                {entry.adding ? "Activating…" : "Activate"}
              </Button>
              <Button variant="tertiary" onClick={() => void buy()}>
                Buy a License
              </Button>
            </div>
          </form>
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
