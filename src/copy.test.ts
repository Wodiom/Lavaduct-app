import failureForm from "../.github/ISSUE_TEMPLATE/conversion-failure.yml?raw";
import brokenForm from "../.github/ISSUE_TEMPLATE/converted-but-broken.yml?raw";
import { describe, expect, it } from "vitest";
import {
  conversionFailureReport,
  convertedButBrokenReport,
  daysLeft,
  failedHeadline,
  firefoxName,
  parseStoreLink,
  profileLabel,
  removalLine,
  removalWarning,
  sourceName,
} from "./copy";

const ctx = { appVersion: "0.1.0", engineVersion: "0.1.6", firefoxVersion: "146.0", os: "Linux" };
const id = "eimadpbcbfnmbkopoojfekhnkhdbieeh";
const day = 24 * 3600 * 1000;

describe("parseStoreLink", () => {
  it("reads both store hosts and a bare id", () => {
    expect(parseStoreLink(`https://chromewebstore.google.com/detail/dark-reader/${id}`)).toEqual({
      source: `https://chromewebstore.google.com/detail/dark-reader/${id}`,
      id,
      name: "Dark Reader",
    });
    expect(parseStoreLink(`https://chrome.google.com/webstore/detail/dark-reader/${id}?hl=en`)?.id).toBe(id);
    expect(parseStoreLink(`https://chromewebstore.google.com/detail/${id}`)?.name).toBe(id);
    expect(parseStoreLink(`  ${id}  `)?.source).toBe(id);
  });

  it("refuses anything else", () => {
    expect(parseStoreLink("https://example.com/detail/x/" + id)).toBeNull();
    expect(parseStoreLink("https://chromewebstore.google.com/detail/x/abc")).toBeNull();
    expect(parseStoreLink("not a link")).toBeNull();
  });
});

describe("Mac copy", () => {
  it("names the step a run failed in", () => {
    expect(failedHeadline(null)).toBe("Conversion failed");
    expect(failedHeadline("converting")).toBe("Failed while converting for Firefox");
    expect(failedHeadline("installing")).toBe("Failed while adding to Firefox");
  });

  it("labels profiles as the Mac picker does", () => {
    expect(profileLabel({ name: "work", path: "/p", isDefault: false, open: false })).toBe("work");
    expect(profileLabel({ name: "default", path: "/p", isDefault: true, open: true })).toBe(
      "default — Firefox's default, open now",
    );
  });

  it("names a Firefox by its channel", () => {
    expect(firefoxName("release")).toBe("Firefox");
    expect(firefoxName("nightly")).toBe("Firefox Nightly");
  });

  it("counts free-plan days the way the warnings do", () => {
    const now = Date.parse("2026-11-11T12:00:00Z");
    expect(daysLeft(new Date(now + 2.2 * day).toISOString(), now)).toBe(3);
    expect(removalLine(new Date(now + 0.5 * day).toISOString(), now)).toBe("Removed tomorrow");
    expect(removalLine(new Date(now + 6.5 * day).toISOString(), now)).toBe("Removed in 7 days");
    expect(removalLine(new Date(now - day).toISOString(), now)).toBe("Removal pending");
    expect(removalWarning("Dark Reader", 1)).toBe("Dark Reader will be removed tomorrow");
    expect(removalWarning("Dark Reader", 3)).toBe("Dark Reader will be removed in 3 days");
  });

  it("names a source by its file", () => {
    expect(sourceName("C:\\Users\\sam\\Downloads\\Dark Reader.crx")).toBe("Dark Reader");
    expect(sourceName("/home/sam/ext/unpacked/")).toBe("unpacked");
  });

  it("fills the failure form", () => {
    const url = new URL(conversionFailureReport("C++ Helper", "Boom", ctx));
    expect(url.origin + url.pathname).toBe("https://github.com/Wodiom/Lavaduct-app/issues/new");
    expect(url.searchParams.get("title")).toBe("Conversion failed: C++ Helper");
    expect(url.searchParams.get("error")).toBe("Lavaduct said: Boom\nLavaduct app 0.1.0 · lavaduct 0.1.6 · Firefox");
    expect(url.searchParams.get("os")).toBe("Linux, Firefox 146.0");
  });
});

describe("issue forms", () => {
  // GitHub silently drops a query field that matches no id in the form.
  it.each([
    ["conversion-failure.yml", failureForm, conversionFailureReport("Dark Reader", "Boom", ctx), ["error", "extension", "os"]],
    [
      "converted-but-broken.yml",
      brokenForm,
      convertedButBrokenReport("Dark Reader", "4.9.99", ctx),
      ["extension", "firefox-version", "steps"],
    ],
  ])("%s has every field the report fills", (template, form, link, fields) => {
    const url = new URL(link);
    expect(url.searchParams.get("template")).toBe(template);
    const filled = [...url.searchParams.keys()].filter((k) => k !== "template" && k !== "title");
    expect(filled).toEqual(fields);
    const ids = [...form.matchAll(/^\s+id:\s*(\S+)\s*$/gm)].map((m) => m[1]);
    expect(ids).toEqual(expect.arrayContaining(fields));
  });
});
