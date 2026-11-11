import { describe, expect, it } from "vitest";
import { springDuration, springLinear, springValue, springs } from "./spring";

describe("spring", () => {
  it("starts at 0 and settles at 1", () => {
    for (const spring of Object.values(springs)) {
      expect(springValue(spring, 0)).toBeCloseTo(0, 6);
      expect(springValue(spring, springDuration(spring))).toBeCloseTo(1, 2);
    }
  });

  it("overshoots a little when underdamped, like SwiftUI", () => {
    const peak = Math.max(...Array.from({ length: 200 }, (_, i) => springValue(springs.snappy, i / 400)));
    expect(peak).toBeGreaterThan(1.01);
    expect(peak).toBeLessThan(1.05);
  });

  it("never overshoots when critically damped", () => {
    const critical = { response: 0.3, damping: 1 };
    for (let t = 0; t < 1; t += 0.01) expect(springValue(critical, t)).toBeLessThanOrEqual(1);
  });

  it("settles faster with a shorter response", () => {
    expect(springDuration({ response: 0.2, damping: 0.8 })).toBeLessThan(springDuration({ response: 0.4, damping: 0.8 }));
  });

  it("emits a linear() curve from 0 to 1", () => {
    const curve = springLinear(springs.settle, 10);
    expect(curve.startsWith("linear(0, ")).toBe(true);
    expect(curve.endsWith(", 1)")).toBe(true);
    expect(curve.split(",")).toHaveLength(11);
  });
});
