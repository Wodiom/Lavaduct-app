import { beforeEach, describe, expect, it, vi } from "vitest";

const invoke = vi.fn();
const listen = vi.fn();
vi.mock("@tauri-apps/api/core", () => ({ invoke, isTauri: () => false }));
vi.mock("@tauri-apps/api/event", () => ({ listen }));

const { createTauriApi } = await import("./api");

beforeEach(() => {
  invoke.mockReset();
  listen.mockReset();
});

describe("createTauriApi", () => {
  it("calls each command by its Rust name with camelCase arguments", async () => {
    const api = createTauriApi();
    invoke.mockResolvedValue(undefined);
    await api.convert("/tmp/x.crx");
    await api.addonRemove("a@b", true);
    await api.addonUpdate("a@b");
    await api.checkoutUrl("mixed", "paywall", 3);
    await api.licenseActivate("KEY");
    await api.settingsSet({ profile: "/p" });
    await api.appUpdateCheck();
    await api.appUpdateInstall();
    expect(invoke.mock.calls).toEqual([
      ["convert", { source: "/tmp/x.crx" }],
      ["addon_remove", { id: "a@b", restartFirefox: true }],
      ["addon_update", { id: "a@b" }],
      ["checkout_url", { tier: "mixed", source: "paywall", installed: 3 }],
      ["license_activate", { key: "KEY" }],
      // Every setting is an Option on the Rust side; unset ones go as null.
      ["settings_set", { firefox: null, profile: "/p", autoUpdate: null }],
      ["app_update_check", undefined],
      ["app_update_install", undefined],
    ]);
  });

  it("turns Rust's Err(String) into an Error with the same words", async () => {
    invoke.mockRejectedValue("Firefox needs a newer converter than Lavaduct can get right now. Try again later.");
    await expect(createTauriApi().convert("x")).rejects.toThrow(
      new Error("Firefox needs a newer converter than Lavaduct can get right now. Try again later."),
    );
  });

  it("hands event payloads to the handler", async () => {
    let deliver: (event: { payload: unknown }) => void = () => {};
    listen.mockImplementation(async (_name: string, handler: typeof deliver) => {
      deliver = handler;
      return () => {};
    });
    const seen: unknown[] = [];
    await createTauriApi().onConvertProgress((p) => seen.push(p));
    expect(listen).toHaveBeenCalledWith("convert-progress", expect.any(Function));
    deliver({ payload: { stage: "converting", fraction: 0.4, message: "" } });
    expect(seen).toEqual([{ stage: "converting", fraction: 0.4, message: "" }]);
  });
});
