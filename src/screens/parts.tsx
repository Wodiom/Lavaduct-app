import type { ReactNode, SelectHTMLAttributes } from "react";
import { ChevronUpDownIcon, PuzzleIcon } from "../components";
import { cx } from "../components/cx";
import "./parts.css";

/** ExtensionIcon: the 60px glass tile with the extension puzzle piece, optionally glowing. */
export function ExtensionTile({ glow = false }: { glow?: boolean }) {
  return (
    <span className={cx("vd-ext-tile", glow && "vd-ext-tile--glow")} aria-hidden="true">
      <PuzzleIcon />
    </span>
  );
}

/** HistoryIcon: a small glass tile with the name's first letter. */
export function MonogramTile({ name, size = 26 }: { name: string; size?: number }) {
  return (
    <span className="vd-monogram type-caption" style={{ width: size, height: size }} aria-hidden="true">
      {name.trim().charAt(0).toUpperCase() || "?"}
    </span>
  );
}

/** The small state light on a value row. */
export function StateDot({ tone }: { tone: "green" | "red" | "ash" }) {
  return <span className={`vd-dot vd-dot--${tone}`} aria-hidden="true" />;
}

/** FirefoxValueRow: an 18px leading mark, the value, and an optional trailing control. */
export function ValueRow({ lead, children, trailing }: { lead?: ReactNode; children: ReactNode; trailing?: ReactNode }) {
  return (
    <div className="vd-value-row">
      <span className="vd-value-row__lead">{lead}</span>
      <span className="vd-value-row__value type-body">{children}</span>
      {trailing}
    </div>
  );
}

export function Divider() {
  return <hr className="vd-divider" />;
}

/** A labelled row with a menu-style popup on the right, like the Profile picker. */
export function PopupRow({
  label,
  children,
  ...rest
}: { label: string; children: ReactNode } & SelectHTMLAttributes<HTMLSelectElement>) {
  return (
    <label className="vd-popup-row">
      <span className="type-body">{label}</span>
      <span className="vd-popup">
        <select aria-label={label} {...rest}>
          {children}
        </select>
        <ChevronUpDownIcon className="vd-popup__chevrons" />
      </span>
    </label>
  );
}
