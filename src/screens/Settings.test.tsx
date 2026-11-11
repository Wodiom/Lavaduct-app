import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { FIREFOX_RESTART } from "../api";
import { addon, fakeApi, freePlan, licensed, profilePath, renderWith } from "../test/fakeApi";
import Settings, { loadedAgo } from "./Settings";

const hour = 3600 * 1000;

describe("Settings", () => {
  it("opens on General: the converter, the Firefox agent with each profile, support", async () => {
    const { api } = fakeApi({
      installedList: vi.fn(async () => [addon({ lastLoad: new Date(Date.now() - 4 * hour).toISOString() })]),
    });
    renderWith(api, <Settings />);
    expect(screen.getByRole("heading", { level: 1, name: "General" })).toBeInTheDocument();
    expect(await screen.findByText("2.0.0")).toBeInTheDocument();
    expect(await screen.findByText("Running")).toBeInTheDocument();
    expect(await screen.findByText("default-release")).toBeInTheDocument();
    expect(screen.getByText("Loaded 4 hours ago")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Restart Agent" }));
    expect(api.agentRestart).toHaveBeenCalledOnce();
  });

  it("offers the converter update when a newer one is out", async () => {
    const { api } = fakeApi({ engineStatus: vi.fn(async () => ({ installed: "2.0.0", latest: "2.1.0", usable: true })) });
    renderWith(api, <Settings />);
    fireEvent.click(await screen.findByRole("button", { name: "Update Now" }));
    expect(api.engineUpdate).toHaveBeenCalledOnce();
  });

  it("moves between pages and back, like System Settings", async () => {
    const { api } = fakeApi();
    renderWith(api, <Settings />);
    expect(screen.getByRole("button", { name: "Back" })).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "License" }));
    expect(screen.getByRole("heading", { level: 1, name: "License" })).toBeInTheDocument();
    expect(await screen.findByText("Firefox is unlimited on this computer.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Back" }));
    expect(screen.getByRole("heading", { level: 1, name: "General" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Forward" }));
    expect(screen.getByRole("heading", { level: 1, name: "License" })).toBeInTheDocument();
  });

  it("picks the Firefox install and profile on Extensions", async () => {
    const setup = {
      installs: [
        { binary: "/usr/lib/firefox/firefox", channel: "release", version: "146.0" },
        { binary: "/opt/nightly/firefox", channel: "nightly", version: "148.0a1" },
      ],
      selected: "/usr/lib/firefox/firefox",
      profiles: [
        { name: "default-release", path: profilePath, isDefault: true, open: true },
        { name: "work", path: "/home/sam/.mozilla/firefox/work", isDefault: false, open: false },
      ],
      selectedProfile: profilePath,
      autoUpdate: true,
    };
    const { api } = fakeApi({ firefoxSetup: vi.fn(async () => setup) });
    renderWith(api, <Settings initialTab="extensions" />);
    const profile = await screen.findByRole("combobox", { name: "Profile" });
    expect(within(profile).getByRole("option", { name: "default-release — Firefox's default, open now" })).toBeInTheDocument();
    fireEvent.change(profile, { target: { value: "/home/sam/.mozilla/firefox/work" } });
    await waitFor(() => expect(api.settingsSet).toHaveBeenCalledWith({ profile: "/home/sam/.mozilla/firefox/work" }));

    fireEvent.change(screen.getByRole("combobox", { name: "Install" }), { target: { value: "/opt/nightly/firefox" } });
    await waitFor(() => expect(api.settingsSet).toHaveBeenCalledWith({ firefox: "/opt/nightly/firefox" }));
    expect(screen.getByRole("option", { name: "Firefox Nightly 148.0a1" })).toBeInTheDocument();

    const toggle = screen.getByRole("switch", { name: "Update Chrome Web Store extensions weekly" });
    expect(toggle).toHaveAttribute("aria-checked", "true");
    fireEvent.click(toggle);
    await waitFor(() => expect(api.settingsSet).toHaveBeenCalledWith({ autoUpdate: false }));
  });

  it("keeps weekly updates off without a license and points at the License page", async () => {
    const { api } = fakeApi({ licenseStatus: vi.fn(async () => freePlan) });
    renderWith(api, <Settings initialTab="extensions" />);
    fireEvent.click(await screen.findByRole("button", { name: "Unlock with a license" }));
    expect(screen.getByRole("heading", { level: 1, name: "License" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Back" }));
    expect(screen.getByRole("switch", { name: "Update Chrome Web Store extensions weekly" })).toBeDisabled();
  });

  it("says when Firefox isn't installed", async () => {
    const { api } = fakeApi({
      firefoxSetup: vi.fn(async () => ({ installs: [], selected: null, profiles: [], selectedProfile: null })),
    });
    renderWith(api, <Settings initialTab="extensions" />);
    expect(await screen.findByText("Not installed")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Get Firefox" }));
    expect(api.openUrl).toHaveBeenCalledWith("https://www.mozilla.org/firefox/new/");
  });

  it("lists converted add-ons with free-plan days left, update and remove", async () => {
    const removesAt = new Date(Date.now() + 2.5 * 24 * hour).toISOString();
    const { api } = fakeApi({
      licenseStatus: vi.fn(async () => licensed),
      installedList: vi.fn(async () => [addon({ removesAt }), addon({ id: "u", name: "uBlock Origin Lite" })]),
    });
    renderWith(api, <Settings initialTab="extensions" />);
    expect(await screen.findByText("Removed in 3 days on the free plan")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Update uBlock Origin Lite" }));
    await waitFor(() => expect(api.addonUpdate).toHaveBeenCalledWith("u"));
    fireEvent.click(screen.getByRole("button", { name: "Remove Dark Reader" }));
    await waitFor(() => expect(api.addonRemove).toHaveBeenCalledWith("addon@darkreader.org", false));
  });

  it("asks before restarting Firefox to remove an add-on it holds", async () => {
    const remove = vi.fn().mockRejectedValueOnce(new Error(FIREFOX_RESTART)).mockResolvedValueOnce(undefined);
    const { api } = fakeApi({ addonRemove: remove, installedList: vi.fn(async () => [addon()]) });
    renderWith(api, <Settings initialTab="extensions" />);
    fireEvent.click(await screen.findByRole("button", { name: "Remove Dark Reader" }));
    const alert = await screen.findByRole("dialog", { name: "Couldn't remove Dark Reader" });
    expect(within(alert).getByText(FIREFOX_RESTART)).toBeInTheDocument();
    fireEvent.click(within(alert).getByRole("button", { name: "Restart Firefox" }));
    await waitFor(() => expect(remove).toHaveBeenLastCalledWith("addon@darkreader.org", true));
  });
});

describe("loadedAgo", () => {
  it("reads like RelativeDateTimeFormatter", () => {
    const now = Date.parse("2026-11-11T12:00:00Z");
    expect(loadedAgo(null, now)).toBe("Not loaded yet");
    expect(loadedAgo("2026-11-11T08:00:00Z", now)).toBe("Loaded 4 hours ago");
    expect(loadedAgo("2026-11-09T12:00:00Z", now)).toBe("Loaded 2 days ago");
    expect(loadedAgo("2026-11-11T11:59:30Z", now)).toBe("Loaded 30 seconds ago");
  });
});
