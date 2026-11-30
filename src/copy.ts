import type { ConvertStage, FirefoxProfile, LicenseTier } from "./api";

/*
 * The Mac app's words, ported. Where macOS says "this Mac", these say "this
 * computer"; everything else reads the same so both apps sound like one.
 */

/** ConvertPhase.title/subtitle for Firefox, keyed by the stage Rust reports. */
export const stageCopy: Record<ConvertStage | "finishing", { title: string; subtitle: string }> = {
  downloading: { title: "Downloading from Chrome Web Store", subtitle: "This usually takes a few seconds" },
  converting: { title: "Converting for Firefox", subtitle: "Patching Chrome APIs for Firefox" },
  installing: { title: "Adding to Firefox", subtitle: "Firefox keeps it from now on" },
  finishing: { title: "Finishing up", subtitle: "Almost there" },
  done: { title: "Installed", subtitle: "It's on in Firefox" },
};

/** UserModeView.failedHeadline: name the step that broke. */
export function failedHeadline(lastStage: ConvertStage | null): string {
  if (!lastStage || lastStage === "done") return "Conversion failed";
  const title = stageCopy[lastStage].title;
  // Lower only the first letter, so "Firefox" keeps its capital.
  return "Failed while " + title.charAt(0).toLowerCase() + title.slice(1);
}

export const firefoxDownloadUrl = "https://www.mozilla.org/firefox/new/";

export const fullDiskAccessUrl = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles";

export const diskAccessNote =
  "Lavaduct needs Full Disk Access to add extensions to Firefox. In Privacy & Security › Full Disk Access, add Lavaduct and turn it on, then come back.";

/** FirefoxSection.label: the profile's name, then the marks that set it apart. */
export function profileLabel(profile: FirefoxProfile): string {
  const marks = [profile.isDefault ? "Firefox's default" : null, profile.open ? "open now" : null].filter(Boolean);
  return marks.length === 0 ? profile.name : `${profile.name} — ${marks.join(", ")}`;
}

/** The Firefox install's display name: its channel, unless it's the release one. */
export function firefoxName(channel: string): string {
  if (!channel || channel === "release") return "Firefox";
  return `Firefox ${channel.charAt(0).toUpperCase()}${channel.slice(1)}`;
}

const DAY = 24 * 3600 * 1000;

/** Whole days until `removesAt`, rounded up, as the warnings count them. */
export function daysLeft(removesAt: string, now: number = Date.now()): number {
  return Math.ceil((Date.parse(removesAt) - now) / DAY);
}

/** StatusMenu.removalLine, for a free-plan add-on's row. */
export function removalLine(removesAt: string, now: number = Date.now()): string {
  const days = daysLeft(removesAt, now);
  if (days <= 0) return "Removal pending";
  if (days === 1) return "Removed tomorrow";
  return `Removed in ${days} days`;
}

/** FreePlan's warning title, which the window shows as a banner. */
export function removalWarning(name: string, days: number): string {
  return days <= 1 ? `${name} will be removed tomorrow` : `${name} will be removed in ${days} days`;
}

export interface TierInfo {
  tier: LicenseTier;
  name: string;
  price: string;
}

/** The licenses that unlock Firefox. Safari's alone means nothing off macOS. */
export const firefoxTiers: TierInfo[] = [
  { tier: "firefox", name: "Firefox", price: "$19" },
  { tier: "mixed", name: "Mixed", price: "$29" },
];

export function tierName(tier: LicenseTier): string {
  return { firefox: "Firefox", safari: "Safari", mixed: "Mixed" }[tier];
}

/** ActivationView's lines. */
export const activationCopy = {
  message: "A license makes its browser unlimited and keeps what you convert there. You pay once, with no subscription.",
  haveKey: "Bought one already? Paste the key from your purchase email.",
  placeholder: "XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX",
};

/** A Chrome Web Store id: 32 letters a–p (ExtensionIdentity.isChromeId). */
export function isChromeId(value: string): boolean {
  return /^[a-p]{32}$/.test(value);
}

/**
 * A pasted Chrome Web Store link or bare id, as the source `convert` takes,
 * with a readable name for the card. Null when it's neither.
 */
export function parseStoreLink(input: string): { source: string; id: string; name: string } | null {
  const text = input.trim();
  if (isChromeId(text)) return { source: text, id: text, name: text };
  let url: URL;
  try {
    url = new URL(text);
  } catch {
    return null;
  }
  const storeHosts = ["chromewebstore.google.com", "chrome.google.com"];
  if (!storeHosts.includes(url.hostname)) return null;
  const parts = url.pathname.split("/").filter(Boolean);
  const id = parts.find(isChromeId);
  if (!id) return null;
  const before = parts[parts.indexOf(id) - 1];
  const slug = before && before !== "detail" ? before : null;
  const name = slug
    ? decodeURIComponent(slug)
        .split("-")
        .filter(Boolean)
        .map((w) => w.charAt(0).toUpperCase() + w.slice(1))
        .join(" ")
    : id;
  const path = slug ? `${slug}/${id}` : id;
  return { source: `https://chromewebstore.google.com/detail/${path}`, id, name };
}

/** The file or folder name a path ends in, without .crx/.zip. */
export function sourceName(path: string): string {
  const last = path.split(/[\\/]/).filter(Boolean).pop() ?? path;
  return last.replace(/\.(crx|zip)$/i, "");
}

const issueRepo = "https://github.com/Wodiom/Lavaduct-app/issues/new";

function issueUrl(template: string, title: string, fields: Record<string, string>): string {
  const query = new URLSearchParams({ template, title });
  for (const key of Object.keys(fields).sort()) query.set(key, fields[key]);
  // URLSearchParams writes spaces as "+", which GitHub reads back as spaces;
  // a literal "+" is already %2B.
  return `${issueRepo}?${query.toString()}`;
}

export interface ReportContext {
  appVersion: string;
  engineVersion: string | null;
  firefoxVersion: string | null;
  os: string;
}

/** IssueReport.conversionFailure, with the desktop's versions. */
export function conversionFailureReport(name: string, summary: string | null, ctx: ReportContext): string {
  const header = [
    summary ? `Lavaduct said: ${summary}` : null,
    `Lavaduct app ${ctx.appVersion} · lavaduct ${ctx.engineVersion ?? "?"} · Firefox`,
  ]
    .filter(Boolean)
    .join("\n");
  return issueUrl("conversion-failure.yml", `Conversion failed: ${name}`, {
    error: header,
    extension: name,
    os: `${ctx.os}, Firefox ${ctx.firefoxVersion ?? "?"}`,
  });
}

/** IssueReport.convertedButBroken. */
export function convertedButBrokenReport(name: string, version: string | null, ctx: ReportContext): string {
  return issueUrl("converted-but-broken.yml", `${name} doesn't work in Firefox`, {
    extension: version ? `${name} ${version}` : name,
    "firefox-version": `Firefox ${ctx.firefoxVersion ?? "?"}, ${ctx.os}`,
    steps: `1. Converted it with the Lavaduct app ${ctx.appVersion} (lavaduct ${ctx.engineVersion ?? "?"})\n2. Opened it in Firefox\n3. `,
  });
}

/** SettingsView.bugReportURL. */
export function bugReport(ctx: ReportContext, lastError: string | null): string {
  let body = `**What happened:**\n\n**What I expected:**\n\n---\nLavaduct app ${ctx.appVersion} · lavaduct ${ctx.engineVersion ?? "?"}\n${ctx.os}`;
  if (lastError) body += `\n**Last error:** ${lastError}`;
  const query = new URLSearchParams({ title: "Bug: ", body });
  return `https://github.com/Wodiom/Lavaduct-app/issues/new?${query.toString()}`;
}

/** The OS line for reports, from what the webview says about itself. */
export function osName(userAgent: string = navigator.userAgent): string {
  if (/Windows NT 10/.test(userAgent)) return "Windows 10/11";
  if (/Windows/.test(userAgent)) return "Windows";
  if (/Linux/.test(userAgent)) return "Linux";
  if (/Mac OS X/.test(userAgent)) return "macOS";
  return "Unknown OS";
}
