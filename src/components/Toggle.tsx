import type { ReactNode } from "react";
import "./Toggle.css";

export interface ToggleProps {
  checked: boolean;
  onChange: (checked: boolean) => void;
  children?: ReactNode;
  disabled?: boolean;
}

/** A switch with an accent-green on-track and a white knob (GlassToggleStyle). */
export function Toggle({ checked, onChange, children, disabled = false }: ToggleProps) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      disabled={disabled}
      className="vd-toggle"
      onClick={() => onChange(!checked)}
    >
      {children != null && <span className="vd-toggle__label">{children}</span>}
      <span className="vd-toggle__track" aria-hidden="true">
        <span className="vd-toggle__knob" />
      </span>
    </button>
  );
}
