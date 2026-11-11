import { describe, expect, it } from "vitest";
import { nextProgress } from "./progress";

function run(from: number, fraction: number, finishing: boolean, ticks: number): number {
  let value = from;
  for (let i = 0; i < ticks; i++) value = nextProgress(value, fraction, finishing);
  return value;
}

describe("nextProgress", () => {
  it("catches up quickly when the real phase is ahead", () => {
    // 20 ticks is one second.
    expect(run(0, 0.5, false, 20)).toBeGreaterThan(0.49);
  });

  it("creeps past a slow phase but stops at a soft ceiling", () => {
    const after = run(0.5, 0.5, false, 2000);
    expect(after).toBeGreaterThan(0.5);
    expect(after).toBeCloseTo(0.56, 5);
  });

  it("creeps more slowly the higher it is", () => {
    const low = nextProgress(0.2, 0.2, false) - 0.2;
    const high = nextProgress(0.8, 0.8, false) - 0.8;
    expect(high).toBeLessThan(low);
  });

  it("never passes 98.5% while waiting", () => {
    expect(run(0.96, 0.96, false, 5000)).toBeCloseTo(0.985, 6);
  });

  it("never passes 99.5% while catching up", () => {
    expect(run(0, 1, false, 5000)).toBeLessThanOrEqual(0.995);
  });

  it("races to exactly 100% once finishing", () => {
    expect(run(0.3, 0.3, true, 40)).toBe(1);
  });
});
