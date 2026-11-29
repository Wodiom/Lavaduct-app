import type { ReactNode } from "react";
import { cx } from "./cx";
import { ChevronRightIcon } from "./icons";
import "./Row.css";

export interface RowProps {
  /** `card`: its own elevated tile, 52px tall (TierRow). `list`: clear until hovered (Recently converted). */
  variant?: "card" | "list";
  leading?: ReactNode;
  title: ReactNode;
  subtitle?: ReactNode;
  trailing?: ReactNode;
  /** A card row that matters most here trades its hairline for an accent edge. */
  highlighted?: boolean;
  /** Makes the whole row a button; list rows show a chevron. */
  onClick?: () => void;
  className?: string;
}

export function Row({ variant = "card", leading, title, subtitle, trailing, highlighted = false, onClick, className }: RowProps) {
  const classes = cx("vd-row", `vd-row--${variant}`, highlighted && "vd-row--highlighted", className);
  const content = (
    <>
      {leading != null && <span className="vd-row__leading">{leading}</span>}
      <span className="vd-row__text">
        <span className="vd-row__title type-body">{title}</span>
        {subtitle != null && <span className="vd-row__subtitle type-caption">{subtitle}</span>}
      </span>
      {trailing != null && <span className="vd-row__trailing">{trailing}</span>}
      {onClick && variant === "list" && <ChevronRightIcon className="vd-row__chevron" />}
    </>
  );
  if (onClick) {
    return (
      <button type="button" className={classes} onClick={onClick}>
        {content}
      </button>
    );
  }
  return <div className={classes}>{content}</div>;
}
