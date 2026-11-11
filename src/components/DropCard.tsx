import type { HTMLAttributes, ReactNode } from "react";
import { cx } from "./cx";
import { PuzzleIcon } from "./icons";
import "./DropCard.css";

/** The empty drop card's focal point: a glass tile holding the extension puzzle piece. */
export function DropGlyph({ active = false }: { active?: boolean }) {
  return (
    <span className={cx("vd-drop-glyph", active && "vd-drop-glyph--active")} aria-hidden="true">
      <PuzzleIcon />
    </span>
  );
}

export interface DropCardProps extends Omit<HTMLAttributes<HTMLDivElement>, "title"> {
  /** Nothing chosen yet: dashed edge, the glyph and the prompt. */
  empty?: boolean;
  /** Something is being dragged over the card. */
  active?: boolean;
  title?: ReactNode;
  subtitle?: ReactNode;
}

/**
 * User mode's hero: one large glass card that morphs between empty, ready,
 * converting and done. With `empty` it shows the drop glyph and the title and
 * subtitle; otherwise it holds whatever the current phase renders.
 */
export function DropCard({ empty = false, active = false, title, subtitle, className, children, ...rest }: DropCardProps) {
  return (
    <div
      className={cx("vd-drop-card", empty && "vd-drop-card--empty", active && "vd-drop-card--active", className)}
      {...rest}
    >
      {empty && <DropGlyph active={active} />}
      {title != null && <h2 className="vd-drop-card__title type-heading-sm">{title}</h2>}
      {subtitle != null && <p className="vd-drop-card__subtitle type-caption">{subtitle}</p>}
      {children}
    </div>
  );
}
