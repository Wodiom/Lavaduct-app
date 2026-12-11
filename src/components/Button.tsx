import type { ButtonHTMLAttributes } from "react";
import { cx } from "./cx";
import "./Button.css";

/**
 * The three Mac button styles. `primary` is the accent pill (one per screen),
 * `tertiary` the mid-emphasis glass button with a hairline edge, `ghost` a
 * text-only button.
 */
export type ButtonVariant = "primary" | "tertiary" | "ghost";

export interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ButtonVariant;
}

export function Button({ variant = "tertiary", className, type = "button", ...rest }: ButtonProps) {
  return <button type={type} className={cx("vd-button", `vd-button--${variant}`, className)} {...rest} />;
}
