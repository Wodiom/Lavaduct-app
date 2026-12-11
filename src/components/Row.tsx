import type { ReactNode } from "react";
import { cx } from "./cx";
import { ChevronRightIcon } from "./icons";
import "./Row.css";

/** An entry in a list (Recently converted): clear until hovered. */
export interface RowProps {
  leading?: ReactNode;
  title: ReactNode;
  subtitle?: ReactNode;
  trailing?: ReactNode;
  /** Makes the whole row a button with a chevron. */
  onClick?: () => void;
  className?: string;
}

export function Row({ leading, title, subtitle, trailing, onClick, className }: RowProps) {
  const classes = cx("vd-row", className);
  const content = (
    <>
      {leading != null && <span className="vd-row__leading">{leading}</span>}
      <span className="vd-row__text">
        <span className="vd-row__title type-body">{title}</span>
        {subtitle != null && <span className="vd-row__subtitle type-caption">{subtitle}</span>}
      </span>
      {trailing != null && <span className="vd-row__trailing">{trailing}</span>}
      {onClick && <ChevronRightIcon className="vd-row__chevron" />}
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
