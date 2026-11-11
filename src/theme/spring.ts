/**
 * SwiftUI's `.spring(response:dampingFraction:)` as CSS easing.
 *
 * A SwiftUI spring has unit mass, stiffness (2π / response)² and the given
 * damping fraction. CSS can't run a spring, so tokens.css carries `linear()`
 * curves sampled from the same equation, with durations long enough for the
 * spring to settle. `springs.test.ts` checks the CSS against this file.
 */

export interface Spring {
  /** Seconds for one undamped oscillation, as in SwiftUI. */
  response: number;
  /** 0 bounces forever, 1 is critically damped. */
  damping: number;
}

/** The springs DESIGN.md names. */
export const springs = {
  /** Button press, hover scale. */
  snappy: { response: 0.22, damping: 0.75 },
  /** Card morphs, selection, phase change. */
  settle: { response: 0.3, damping: 0.8 },
  /** The switch knob. */
  toggle: { response: 0.25, damping: 0.75 },
} as const satisfies Record<string, Spring>;

export type SpringName = keyof typeof springs;

/** Position at `t` seconds of a spring released from 0 toward 1. */
export function springValue({ response, damping }: Spring, t: number): number {
  const omega = (2 * Math.PI) / response;
  if (damping >= 1) {
    return 1 - Math.exp(-omega * t) * (1 + omega * t);
  }
  const decay = damping * omega;
  const omegaD = omega * Math.sqrt(1 - damping * damping);
  return 1 - Math.exp(-decay * t) * (Math.cos(omegaD * t) + (decay / omegaD) * Math.sin(omegaD * t));
}

/** Seconds until the spring stays within `tolerance` of 1. */
export function springDuration({ response, damping }: Spring, tolerance = 0.001): number {
  const omega = (2 * Math.PI) / response;
  if (damping >= 1) {
    // (1 + ωt)e^{-ωt} has no closed-form inverse; step until it's small enough.
    let t = 0;
    while (Math.exp(-omega * t) * (1 + omega * t) > tolerance) t += 0.001;
    return t;
  }
  const decay = damping * omega;
  const omegaD = omega * Math.sqrt(1 - damping * damping);
  const amplitude = Math.sqrt(1 + (decay / omegaD) ** 2);
  return Math.log(amplitude / tolerance) / decay;
}

/** Settling time rounded up to 10 ms, as written in tokens.css. */
export function springDurationMs(spring: Spring): number {
  return Math.ceil((springDuration(spring) * 1000) / 10) * 10;
}

/** A CSS `linear()` easing sampled evenly over the spring's duration. */
export function springLinear(spring: Spring, samples = 24): string {
  const duration = springDurationMs(spring) / 1000;
  const points: string[] = [];
  for (let i = 0; i <= samples; i++) {
    const value = i === samples ? 1 : springValue(spring, (duration * i) / samples);
    points.push(String(Math.round(value * 1000) / 1000));
  }
  return `linear(${points.join(", ")})`;
}
