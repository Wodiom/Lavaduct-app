import type { ReactNode } from "react";
import "./Keycap.css";

/** A small glass key glyph for shortcut hints (Ctrl K, Enter). */
export function Keycap({ children }: { children: ReactNode }) {
  return <kbd className="vd-keycap">{children}</kbd>;
}
