import { useEffect, useId, useRef, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { cx } from "./cx";
import "./Sheet.css";

export interface SheetPanelProps {
  title?: ReactNode;
  /** The Mac sheets are fixed-width: 460 for activation, 520 for import. */
  width?: number;
  className?: string;
  children?: ReactNode;
}

/** The sheet's panel on its own, for embedding (the gallery shows it inline). */
export function SheetPanel({ title, width = 460, className, children }: SheetPanelProps) {
  return (
    <div className={cx("vd-sheet", className)} style={{ width }}>
      {title != null && <h2 className="vd-sheet__title type-heading-md">{title}</h2>}
      {children}
    </div>
  );
}

export interface SheetProps extends SheetPanelProps {
  open: boolean;
  /** Escape calls this. Sheets are modal, so clicking outside does nothing. */
  onClose: () => void;
  /** Where to mount; defaults to document.body. */
  container?: Element | null;
}

/** A modal sheet over the window, like the Mac app's `.sheet`. */
export function Sheet({ open, onClose, title, width = 460, className, container, children }: SheetProps) {
  const panel = useRef<HTMLDivElement>(null);
  const titleId = useId();
  const close = useRef(onClose);
  close.current = onClose;

  useEffect(() => {
    if (!open) return;
    const previous = document.activeElement as HTMLElement | null;
    panel.current?.focus();
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.stopPropagation();
        close.current();
      }
    };
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("keydown", onKey);
      previous?.focus?.();
    };
  }, [open]);

  if (!open) return null;

  return createPortal(
    <div className="vd-sheet-backdrop">
      <div
        ref={panel}
        role="dialog"
        aria-modal="true"
        aria-labelledby={title != null ? titleId : undefined}
        tabIndex={-1}
        className={cx("vd-sheet", className)}
        style={{ width }}
      >
        {title != null && (
          <h2 id={titleId} className="vd-sheet__title type-heading-md">
            {title}
          </h2>
        )}
        {children}
      </div>
    </div>,
    container ?? document.body,
  );
}
