import { render } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import Gallery from "./Gallery";

describe("Gallery", () => {
  it("renders every shared component in a light and a dark pane", () => {
    const { container } = render(<Gallery />);
    const panes = container.querySelectorAll<HTMLElement>(".gallery__pane");
    expect([...panes].map((pane) => pane.dataset.theme)).toEqual(["light", "dark"]);
    for (const pane of panes) {
      for (const selector of [
        ".vd-brand",
        ".vd-button--primary",
        ".vd-button--tertiary",
        ".vd-button--ghost",
        ".vd-card",
        ".vd-card--glass",
        ".vd-drop-card--empty",
        ".vd-drop-card--active",
        ".vd-row--card",
        ".vd-row--list",
        ".vd-progress",
        ".vd-sheet",
        ".vd-field",
        ".vd-badge",
        ".vd-toggle",
        ".vd-keycap",
      ]) {
        expect(pane.querySelector(selector), `${pane.dataset.theme} ${selector}`).not.toBeNull();
      }
    }
  });
});
