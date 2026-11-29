import type { HTMLAttributes, ReactNode } from "react";
import { cx } from "./cx";
import "./Card.css";

export interface CardProps extends Omit<HTMLAttributes<HTMLDivElement>, "title"> {
  /** Float the card on glass instead of the solid surface step. */
  glass?: boolean;
  /** Section title in heading-sm; a page's only card goes without one. */
  title?: ReactNode;
  /** Glyph before the title, in the brand accent. */
  symbol?: ReactNode;
  /** Trailing control in the header row. */
  accessory?: ReactNode;
}

/** The default container: a hairline-bordered card on the surface ladder (RaycastCard). */
export function Card({ glass = false, title, symbol, accessory, className, children, ...rest }: CardProps) {
  return (
    <div className={cx("vd-card", glass && "vd-card--glass", className)} {...rest}>
      {title != null && (
        <div className="vd-card__header">
          {symbol != null && <span className="vd-card__symbol">{symbol}</span>}
          <h3 className="vd-card__title type-heading-sm">{title}</h3>
          {accessory}
        </div>
      )}
      {children}
    </div>
  );
}
