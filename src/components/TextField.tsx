import type { ComponentProps } from "react";
import { cx } from "./cx";
import "./TextField.css";

export interface TextFieldProps extends ComponentProps<"input"> {
  /** Set the value in the mono face, for keys and identifiers. */
  mono?: boolean;
  /** Red edge; also sets aria-invalid. */
  invalid?: boolean;
}

/** A glass field: ink text on clear glass with a hairline edge, 32px tall. */
export function TextField({ mono = false, invalid = false, className, type = "text", ...rest }: TextFieldProps) {
  return (
    <input
      type={type}
      spellCheck={false}
      aria-invalid={invalid || undefined}
      className={cx("vd-field", mono && "vd-field--mono", className)}
      {...rest}
    />
  );
}
