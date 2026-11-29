import { useState, type ReactNode } from "react";
import {
  Badge,
  BoxIcon,
  BrandLockup,
  Button,
  Card,
  DropCard,
  Keycap,
  ProgressBar,
  Row,
  Sheet,
  SheetPanel,
  TextField,
  Toggle,
} from "../components";
import "./Gallery.css";

type Theme = "light" | "dark";

const colorTokens = [
  "primary",
  "primary-pressed",
  "on-primary",
  "accent-teal",
  "canvas",
  "surface",
  "surface-elevated",
  "surface-card",
  "hairline",
  "hairline-soft",
  "hairline-strong",
  "ink",
  "body",
  "mute",
  "ash",
  "stone",
  "accent-green",
  "accent-red",
  "accent-yellow",
  "wash-start",
  "wash-end",
];

const typeScale: Array<[string, string]> = [
  ["display-xl", "Lavaduct"],
  ["display-lg", "Drop an extension"],
  ["heading-xl", "Settings"],
  ["heading-md", "Firefox agent"],
  ["heading-sm", "Drop a Chrome extension"],
  ["body-lg", "Paste a Chrome Web Store link."],
  ["body", "Lavaduct keeps it in Firefox across restarts."],
  ["body-strong", "Firefox"],
  ["caption", "Arrives the next time you open Firefox."],
  ["button", "Convert"],
  ["mono", "2.0.0  ·  ublock@raymondhill.net"],
];

const spaces = ["xxs", "xs", "sm", "md", "lg", "xl", "xxl"];
const spaceSizes: Record<string, number> = { xxs: 2, xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32 };
const radii = ["xs", "sm", "md", "lg", "xl", "full"];

function Section({ label, children }: { label: string; children: ReactNode }) {
  return (
    <section className="gallery__section">
      <h3 className="gallery__label type-caption">{label}</h3>
      {children}
    </section>
  );
}

/** Live progress: steps through phases, then finishes and starts over. */
function ProgressDemo({ cancellable }: { cancellable?: boolean }) {
  const [run, setRun] = useState(0);
  const [fraction, setFraction] = useState(0.35);
  const [finishing, setFinishing] = useState(false);
  return (
    <div className="gallery__stack">
      <ProgressBar
        key={run}
        fraction={fraction}
        finishing={finishing}
        onCancel={cancellable ? () => setFraction(0.35) : undefined}
        onComplete={() => window.setTimeout(() => {
          setFinishing(false);
          setFraction(0.35);
          setRun((n) => n + 1);
        }, 900)}
      />
      <div className="gallery__line">
        <Button variant="ghost" onClick={() => setFraction((f) => Math.min(f + 0.2, 0.9))}>
          Next phase
        </Button>
        <Button variant="ghost" onClick={() => setFinishing(true)}>
          Finish
        </Button>
      </div>
    </div>
  );
}

function Pane({ theme }: { theme: Theme }) {
  const [toggleOn, setToggleOn] = useState(true);
  const [toggleOff, setToggleOff] = useState(false);
  const [sheetOpen, setSheetOpen] = useState(false);
  const [pane, setPane] = useState<HTMLElement | null>(null);

  return (
    <div ref={setPane} className="gallery__pane" data-theme={theme}>
      <h2 className="gallery__pane-title type-heading-xl">{theme === "light" ? "Light" : "Dark"}</h2>

      <Section label="Brand lockup">
        <BrandLockup subtitle="Chrome extensions in Firefox" />
      </Section>

      <Section label="Colors">
        <div className="gallery__swatches">
          {colorTokens.map((name) => (
            <div key={name} className="gallery__swatch">
              <div className="gallery__chip" style={{ background: `var(--color-${name})` }} />
              <span className="type-caption">{name}</span>
            </div>
          ))}
        </div>
      </Section>

      <Section label="Type">
        {typeScale.map(([name, sample]) => (
          <div key={name} className="gallery__type">
            <span className={`type-${name}`}>{sample}</span>
            <span className="type-caption">{name}</span>
          </div>
        ))}
      </Section>

      <Section label="Spacing and radii">
        <div className="gallery__spaces">
          {spaces.map((name) => (
            <div key={name} className="gallery__space">
              <div className="gallery__space-bar" style={{ height: spaceSizes[name] }} />
              <span className="type-caption">{name}</span>
            </div>
          ))}
        </div>
        <div className="gallery__radii">
          {radii.map((name) => (
            <div key={name} className="gallery__radius">
              <div className="gallery__radius-tile" style={{ borderRadius: `var(--radius-${name})` }} />
              <span className="type-caption">{name}</span>
            </div>
          ))}
        </div>
      </Section>

      <Section label="Buttons">
        <div className="gallery__line">
          <Button variant="primary">Convert</Button>
          <Button variant="tertiary">Check for Updates</Button>
          <Button variant="ghost">Not Now</Button>
        </div>
        <div className="gallery__line">
          <Button variant="primary" disabled>
            Convert
          </Button>
          <Button variant="tertiary" disabled>
            Check for Updates
          </Button>
          <Button variant="ghost" disabled>
            Not Now
          </Button>
        </div>
      </Section>

      <Section label="Text fields">
        <div className="gallery__form">
          <label className="type-body" htmlFor={`link-${theme}`}>Link</label>
          <TextField id={`link-${theme}`} placeholder="Chrome Web Store link or ID" />
          <label className="type-body" htmlFor={`key-${theme}`}>License key</label>
          <TextField id={`key-${theme}`} mono defaultValue="LAVADUCT-1A2B-3C4D-5E6F" />
          <label className="type-body" htmlFor={`bad-${theme}`}>Invalid</label>
          <TextField id={`bad-${theme}`} invalid defaultValue="not-a-key" />
        </div>
      </Section>

      <Section label="Badges and keycaps">
        <div className="gallery__line">
          <Badge tone="green" icon>
            Installed in Firefox
          </Badge>
          <Badge tone="red" icon>
            Failed
          </Badge>
          <Badge tone="yellow" icon>
            3 days left
          </Badge>
          <Badge tone="green">ACTIVE</Badge>
          <Badge tone="teal">FIREFOX</Badge>
          <Badge tone="neutral">FREE</Badge>
        </div>
        <div className="gallery__line">
          <Keycap>Ctrl</Keycap>
          <Keycap>K</Keycap>
          <Keycap>Enter</Keycap>
          <Keycap>Esc</Keycap>
        </div>
      </Section>

      <Section label="Toggle">
        <Card>
          <div className="gallery__stack">
            <Toggle checked={toggleOn} onChange={setToggleOn}>
              Update add-ons automatically
            </Toggle>
            <Toggle checked={toggleOff} onChange={setToggleOff}>
              Restart Firefox without asking
            </Toggle>
          </div>
        </Card>
      </Section>

      <Section label="Cards">
        <Card title="Converter" symbol={<BoxIcon />}>
          <Row
            variant="list"
            leading={<BoxIcon style={{ color: "var(--color-primary)", fontSize: 12 }} />}
            title={<span className="type-mono">2.0.0</span>}
            trailing={<Button variant="tertiary">Check for Updates</Button>}
          />
        </Card>
        <Card glass title="Glass card">
          <p className="type-body" style={{ margin: 0 }}>
            Floats on glass instead of the solid surface step.
          </p>
        </Card>
      </Section>

      <Section label="Drop card">
        <DropCard empty title="Drop a Chrome extension" subtitle="A .crx, a .zip or an unpacked folder. Or paste its Chrome Web Store link." />
        <DropCard empty active title="Drop to convert" subtitle="Lavaduct converts it for Firefox." />
        <DropCard title="uBlock Origin" subtitle="Converting for Firefox">
          <div style={{ width: "100%" }}>
            <ProgressBar fraction={0.55} />
          </div>
        </DropCard>
      </Section>

      <Section label="Progress">
        <ProgressDemo />
        <span className="type-caption">Cancellable (hover it)</span>
        <ProgressDemo cancellable />
      </Section>

      <Section label="Rows">
        <div className="gallery__stack">
          <Row
            leading={<span className="gallery__icon-tile">F</span>}
            title="Firefox"
            highlighted
            trailing={
              <>
                <span className="gallery__price type-body">$19</span>
                <Button variant="primary">Buy</Button>
              </>
            }
          />
          <Row
            leading={<span className="gallery__icon-tile">M</span>}
            title="Mixed"
            trailing={
              <>
                <span className="gallery__price type-body">$29</span>
                <Button variant="tertiary">Buy</Button>
              </>
            }
          />
          <Row leading={<span className="gallery__icon-tile">F</span>} title="Firefox" trailing={<Badge>ACTIVE</Badge>} />
        </div>
        <div>
          <Row
            variant="list"
            leading={<span className="gallery__icon-tile">u</span>}
            title="uBlock Origin"
            subtitle="Nov 11, 2026 at 9:41 PM"
            onClick={() => setSheetOpen(true)}
          />
          <Row
            variant="list"
            leading={<span className="gallery__icon-tile">D</span>}
            title="Dark Reader"
            subtitle="Nov 10, 2026 at 6:02 PM"
            onClick={() => setSheetOpen(true)}
          />
        </div>
      </Section>

      <Section label="Sheet">
        <SheetPanel title="Choose a license" width={420}>
          <div className="gallery__sheet-body">
            <p className="type-body">A license keeps every add-on you convert, for good.</p>
            <TextField mono placeholder="License key" />
            <div className="gallery__sheet-actions">
              <Button variant="primary">Activate</Button>
              <Button variant="ghost">Not Now</Button>
            </div>
          </div>
        </SheetPanel>
        <div className="gallery__line">
          <Button variant="tertiary" onClick={() => setSheetOpen(true)}>
            Open as a sheet
          </Button>
        </div>
      </Section>

      <Sheet open={sheetOpen} onClose={() => setSheetOpen(false)} title="uBlock Origin" container={pane}>
        <div className="gallery__sheet-body">
          <p className="type-caption">Converted Nov 11, 2026 at 9:41 PM</p>
          <div className="gallery__sheet-actions">
            <Button variant="primary" onClick={() => setSheetOpen(false)}>
              Done
            </Button>
          </div>
        </div>
      </Sheet>
    </div>
  );
}

/** Dev-only: every shared component in both appearances, for visual checks. */
export default function Gallery() {
  return (
    <div className="gallery">
      <div className="gallery__panes">
        <Pane theme="light" />
        <Pane theme="dark" />
      </div>
    </div>
  );
}
