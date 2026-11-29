import { describe, expect, it } from "vitest";
import { springDurationMs, springLinear, springs } from "./spring";
import raw from "./tokens.css?raw";

// A Windows checkout has CRLF line endings.
const css = raw.replace(/\r\n/g, "\n");

/** The body of the first `{…}` block after `marker`. */
function block(marker: string, from = 0): string {
  const at = css.indexOf(marker, from);
  if (at < 0) throw new Error(`missing ${marker}`);
  const open = css.indexOf("{", at + marker.length - 1);
  let depth = 0;
  for (let i = open; i < css.length; i++) {
    if (css[i] === "{") depth++;
    if (css[i] === "}" && --depth === 0) return css.slice(open + 1, i);
  }
  throw new Error(`unclosed ${marker}`);
}

function declarations(body: string): Map<string, string> {
  const map = new Map<string, string>();
  for (const match of body.matchAll(/(--[\w-]+)\s*:\s*([^;]+);/g)) {
    map.set(match[1], match[2].trim());
  }
  return map;
}

const light = declarations(block(':root,\n[data-theme="light"] {'));
const mediaDark = declarations(block(":root {", css.indexOf("@media (prefers-color-scheme: dark)")));
const pinnedDark = declarations(block('[data-theme="dark"] {'));
const shared = declarations(block(":root {", css.lastIndexOf(":root {", css.indexOf("--font-sans:"))));
const linear = declarations(block(":root {", css.indexOf("@supports (transition-timing-function: linear(0, 1))")));

// The colors the app ships, light | dark: the brand accent and wash from Lavaduct's
// arch icon, everything else as Theme.swift ships it.
const designColors: Record<string, [string, string]> = {
  primary: ["#c73c1a", "#ef7a3b"],
  "primary-pressed": ["#942a10", "#cd6731"],
  "on-primary": ["#ffffff", "#1f0a05"],
  "accent-lava": ["#c73c1a", "#ef7a3b"],
  canvas: ["#f5f5f7", "#1a1a1c"],
  surface: ["#ffffff", "#222225"],
  "surface-elevated": ["#f0f0f2", "#2a2a2e"],
  "surface-card": ["#eaeaec", "#323237"],
  hairline: ["rgb(0 0 0 / 0.1)", "rgb(255 255 255 / 0.1)"],
  "hairline-soft": ["rgb(0 0 0 / 0.05)", "rgb(255 255 255 / 0.05)"],
  "hairline-strong": ["rgb(0 0 0 / 0.18)", "rgb(255 255 255 / 0.18)"],
  ink: ["#1d1d1f", "#f5f5f7"],
  body: ["#3a3a3c", "#d4d4d8"],
  mute: ["#6e6e73", "#98989f"],
  ash: ["#9a9aa0", "#68686e"],
  stone: ["#bfbfc4", "#49494e"],
  "accent-green": ["#1a9d5a", "#30d158"],
  "accent-red": ["#e5484d", "#ff6369"],
  "accent-yellow": ["#d4a017", "#ffc53d"],
  "wash-start": ["#f17b3c", "#f17b3c"],
  "wash-end": ["#c73c1a", "#ba3718"],
};

describe("tokens.css", () => {
  it("has every shipping color as a light and dark pair", () => {
    for (const [name, [lightValue, darkValue]] of Object.entries(designColors)) {
      expect(light.get(`--color-${name}`), `light ${name}`).toBe(lightValue);
      expect(mediaDark.get(`--color-${name}`), `dark ${name}`).toBe(darkValue);
    }
  });

  it("defines every light token in dark as well", () => {
    expect([...mediaDark.keys()].sort()).toEqual([...light.keys()].sort());
  });

  it("keeps the pinned dark theme identical to the system dark theme", () => {
    expect(pinnedDark).toEqual(mediaDark);
  });

  it("carries the type scale", () => {
    expect(shared.get("--type-display-xl")).toBe("700 40px / 1.15 var(--font-sans)");
    expect(shared.get("--type-heading-sm")).toBe("500 16px / 1.35 var(--font-sans)");
    expect(shared.get("--type-body")).toBe("400 14px / 1.45 var(--font-sans)");
    expect(shared.get("--type-caption-tracking")).toBe("0.3px");
    expect(shared.get("--type-button")).toBe("500 13px / 1 var(--font-sans)");
    expect(shared.get("--font-sans")?.startsWith('"Inter"')).toBe(true);
  });

  it("carries spacing and radii", () => {
    const space = { xxs: 2, xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32, section: 96 };
    for (const [name, px] of Object.entries(space)) expect(shared.get(`--space-${name}`)).toBe(`${px}px`);
    const radius = { xs: 4, sm: 6, md: 8, lg: 10, xl: 16, full: 9999 };
    for (const [name, px] of Object.entries(radius)) expect(shared.get(`--radius-${name}`)).toBe(`${px}px`);
  });

  it("matches the spring curves and durations to spring.ts", () => {
    for (const [name, spring] of Object.entries(springs)) {
      expect(linear.get(`--ease-${name}`), name).toBe(springLinear(spring));
      expect(shared.get(`--duration-${name}`), name).toBe(`${springDurationMs(spring)}ms`);
    }
  });
});
