import { useEffect, useRef, useState } from "react";
import { cx } from "./cx";
import { StopIcon } from "./icons";
import { PROGRESS_TICK_MS, nextProgress } from "./progress";
import "./ProgressBar.css";

export interface ProgressBarProps {
  /** Where the real work is, 0…1. The bar eases toward it on its own. */
  fraction: number;
  /** The CLI has finished: race to 100%, then call `onComplete` once. */
  finishing?: boolean;
  onComplete?: () => void;
  /** Makes the bar cancellable: hovering shows a red Cancel, clicking calls this. */
  onCancel?: () => void;
  "aria-label"?: string;
}

/** Slim glass track with a green fill that models real work (GlassProgressBar). */
export function ProgressBar({ fraction, finishing = false, onComplete, onCancel, "aria-label": label = "Progress" }: ProgressBarProps) {
  const [displayed, setDisplayed] = useState(fraction);
  const [hovering, setHovering] = useState(false);
  const completed = useRef(false);
  const latest = useRef({ fraction, finishing, onComplete });
  latest.current = { fraction, finishing, onComplete };

  useEffect(() => {
    const id = window.setInterval(() => {
      setDisplayed((current) => nextProgress(current, latest.current.fraction, latest.current.finishing));
    }, PROGRESS_TICK_MS);
    return () => window.clearInterval(id);
  }, []);

  useEffect(() => {
    if (finishing && !completed.current && displayed >= 0.999) {
      completed.current = true;
      latest.current.onComplete?.();
    }
  }, [displayed, finishing]);

  const cancellable = onCancel != null && !finishing;
  const showCancel = cancellable && hovering;

  return (
    <div
      className={cx("vd-progress", cancellable && "vd-progress--cancellable", showCancel && "vd-progress--hover")}
      role="progressbar"
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={100}
      aria-valuenow={Math.round(displayed * 100)}
      title={cancellable ? "Cancel conversion" : undefined}
      onPointerEnter={() => setHovering(true)}
      onPointerLeave={() => setHovering(false)}
      onClick={cancellable ? onCancel : undefined}
    >
      <div className="vd-progress__track">
        <div className="vd-progress__fill" style={{ width: `${displayed * 100}%` }}>
          <span className="vd-progress__shine" />
        </div>
      </div>
      {showCancel && (
        <span className="vd-progress__cancel">
          <StopIcon />
          Cancel
        </span>
      )}
    </div>
  );
}
