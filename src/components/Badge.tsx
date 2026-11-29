import type { ReactNode } from "react";
import { cx } from "./cx";
import { CheckCircleIcon, OctagonXIcon, WarningIcon } from "./icons";
import "./Badge.css";

export type BadgeTone = "green" | "red" | "yellow" | "lava" | "neutral";

const toneIcons = {
  green: CheckCircleIcon,
  red: OctagonXIcon,
  yellow: WarningIcon,
} as const;

export interface BadgeProps {
  tone?: BadgeTone;
  /** Lead with the tone's status glyph (check, octagon, warning), as DoneBadge does. */
  icon?: boolean;
  children: ReactNode;
  className?: string;
}

/**
 * A small capsule tag: white text on a solid status fill (StatusBadge). Green
 * for success only, red for failure, yellow for warnings.
 */
export function Badge({ tone = "green", icon = false, children, className }: BadgeProps) {
  const Icon = icon && tone in toneIcons ? toneIcons[tone as keyof typeof toneIcons] : null;
  return (
    <span className={cx("vd-badge", `vd-badge--${tone}`, Icon && "vd-badge--icon", className)}>
      {Icon && <Icon cutout="var(--badge-fill)" />}
      {children}
    </span>
  );
}
