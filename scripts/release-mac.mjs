// Build, sign, notarize and publish Lavaduct for macOS on this Mac, where the
// Developer ID certificate and the notary profile live. Windows and Linux
// build in .github/workflows/release.yml; this adds the Mac to the same draft
// release and its latest.json, then publishes the release.
//
// Usage:
//   node scripts/release-mac.mjs build [--no-notarize]
//       Universal (Apple Silicon + Intel) build for macOS 13 or later: the
//       bundled Node signed with the hardened runtime and node.entitlements,
//       the app signed with Developer ID, a DMG, both notarized and stapled,
//       and the updater archive signed with the Tauri updater key. Output
//       goes to src-tauri/target/mac-release.
//   node scripts/release-mac.mjs publish v<version>
//       Once the Release workflow has built Windows and Linux into the draft
//       release for the tag: uploads the DMG and updater archive, merges
//       darwin-aarch64 and darwin-x86_64 into the draft's latest.json, and
//       publishes the release.
//
// Environment:
//   TAURI_SIGNING_PRIVATE_KEY, TAURI_SIGNING_PRIVATE_KEY_PASSWORD
//       The updater key, the same one the Release workflow's secrets hold.
//   NOTARY_PROFILE      notarytool keychain profile (default viaduct-notary)
//   SIGN_ID             signing identity (default: the first Developer ID Application)
//   LAVADUCT_PERSIST_MJS  a persist.mjs built already; otherwise
//                       scripts/bundle-persist.mjs builds one from
//                       $PERSIST_REPO or ../c2f-persist
import { execFileSync } from "node:child_process";
import { copyFileSync, existsSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));
const tauri = join(root, "src-tauri");
const version = JSON.parse(readFileSync(join(tauri, "tauri.conf.json"), "utf-8")).version;
const repo = "Wodiom/Lavaduct-app";
const out = join(tauri, "target", "mac-release");
// Signing inside iCloud's ~/Desktop fails on the Finder info it adds, so the
// app is signed in a folder of its own.
const work = "/private/tmp/lavaduct-mac-release";
const app = join(work, "Lavaduct.app");
const dmg = join(out, `Lavaduct_${version}_universal.dmg`);
const archive = join(out, `Lavaduct_${version}_universal.app.tar.gz`);
const fragment = join(out, "latest-darwin.json");

function run(cmd, args, options = {}) {
  console.log(`$ ${[cmd, ...args].join(" ")}`);
  return execFileSync(cmd, args, { cwd: root, stdio: "inherit", ...options });
}

function capture(cmd, args, options = {}) {
  return execFileSync(cmd, args, { cwd: root, encoding: "utf-8", ...options });
}

function fail(message) {
  console.error(`release-mac: ${message}`);
  process.exit(1);
}

function signingIdentity() {
  if (process.env.SIGN_ID) return process.env.SIGN_ID;
  const ids = capture("security", ["find-identity", "-v", "-p", "codesigning"]);
  const line = ids.split("\n").find((l) => l.includes("Developer ID Application"));
  const hash = line?.match(/[0-9A-F]{40}/)?.[0];
  if (!hash) fail("no Developer ID Application identity in the keychain.");
  console.log(`release-mac: signing as ${line.trim()}`);
  return hash;
}

/** Every Mach-O file under `dir`. */
function machOFiles(dir) {
  const files = capture("find", [dir, "-type", "f"]).split("\n").filter(Boolean);
  return files.filter((file) => capture("file", ["-b", file]).startsWith("Mach-O"));
}

function build({ notarize }) {
  if (notarize && !process.env.TAURI_SIGNING_PRIVATE_KEY) {
    fail("set TAURI_SIGNING_PRIVATE_KEY (and TAURI_SIGNING_PRIVATE_KEY_PASSWORD) to the updater key first.");
  }
  const signId = signingIdentity();
  const profile = process.env.NOTARY_PROFILE ?? "viaduct-notary";

  run("node", ["scripts/fetch-node.mjs", "darwin-universal"]);
  const persist = join(tauri, "resources", "firefox", "persist.mjs");
  if (process.env.LAVADUCT_PERSIST_MJS) {
    mkdirSync(join(persist, ".."), { recursive: true });
    copyFileSync(process.env.LAVADUCT_PERSIST_MJS, persist);
  } else {
    run("node", ["scripts/bundle-persist.mjs"]);
  }
  const node = join(tauri, "resources", "node", "node");
  console.log(`release-mac: persist ${capture(node, [persist, "--version"]).trim()}`);

  // Unsigned here: the signing below covers the bundled Node, which Tauri
  // leaves alone, and the updater archive has to hold the stapled app.
  run("npx", [
    "tauri",
    "build",
    "--target",
    "universal-apple-darwin",
    "--bundles",
    "app",
    "--config",
    JSON.stringify({ bundle: { createUpdaterArtifacts: false } }),
  ]);
  const built = join(tauri, "target", "universal-apple-darwin", "release", "bundle", "macos", "Lavaduct.app");

  rmSync(work, { recursive: true, force: true });
  rmSync(out, { recursive: true, force: true });
  mkdirSync(work, { recursive: true });
  mkdirSync(out, { recursive: true });
  run("ditto", [built, app]);
  run("xattr", ["-cr", app]);

  // Inside out: the Mach-O files in Resources (the bundled Node, with the
  // entitlements V8 needs), then the app. --timestamp and --options runtime
  // are what notarization requires.
  const sign = (path, ...extra) => run("codesign", ["--force", "--sign", signId, "--timestamp", "--options", "runtime", ...extra, path]);
  for (const file of machOFiles(join(app, "Contents", "Resources"))) {
    sign(file, ...(file.endsWith("/node/node") ? ["--entitlements", join(tauri, "node.entitlements")] : []));
  }
  sign(app);
  run("codesign", ["--verify", "--deep", "--strict", "--verbose=2", app]);
  const executable = capture("plutil", ["-extract", "CFBundleExecutable", "raw", join(app, "Contents", "Info.plist")]).trim();
  const archs = capture("lipo", ["-archs", join(app, "Contents", "MacOS", executable)]).trim();
  const nodeArchs = capture("lipo", ["-archs", join(app, "Contents", "Resources", "node", "node")]).trim();
  if (archs !== "x86_64 arm64" || nodeArchs !== "x86_64 arm64") fail(`not universal: app ${archs}, node ${nodeArchs}`);
  // The signed Node still runs JavaScript under the hardened runtime.
  const signedNode = join(app, "Contents", "Resources", "node", "node");
  console.log(`release-mac: signed node runs persist ${capture(signedNode, [join(app, "Contents", "Resources", "firefox", "persist.mjs"), "--version"]).trim()}`);

  // A plain DMG: the app and a link to Applications. hdiutil needs no
  // Finder, so nothing opens on screen.
  const stage = join(work, "dmg");
  mkdirSync(stage);
  run("ditto", [app, join(stage, "Lavaduct.app")]);
  symlinkSync("/Applications", join(stage, "Applications"));
  run("hdiutil", ["create", "-volname", "Lavaduct", "-srcfolder", stage, "-fs", "HFS+", "-format", "UDZO", "-ov", dmg]);
  run("codesign", ["--force", "--sign", signId, "--timestamp", dmg]);

  if (!notarize) {
    console.log(`release-mac: signed, not notarized (--no-notarize): ${dmg}. Don't publish this build.`);
    return;
  }
  // One submission covers the DMG and the app inside it; both get stapled,
  // since the updater installs the app with no DMG involved.
  const result = capture("xcrun", ["notarytool", "submit", dmg, "--keychain-profile", profile, "--wait"]);
  console.log(result);
  if (!/status: Accepted/.test(result)) {
    const id = result.match(/id: ([0-9a-f-]{36})/)?.[1];
    fail(`notarization failed. See: xcrun notarytool log ${id ?? "<submission id>"} --keychain-profile ${profile}`);
  }
  run("xcrun", ["stapler", "staple", dmg]);
  run("xcrun", ["stapler", "staple", app]);
  run("xcrun", ["stapler", "validate", dmg]);
  run("spctl", ["-a", "-vv", app]);
  run("spctl", ["-a", "-t", "open", "--context", "context:primary-signature", "-vv", dmg]);

  // The updater downloads this, unpacks Lavaduct.app and checks the
  // signature against the public key in tauri.conf.json.
  run("tar", ["-czf", archive, "-C", work, "Lavaduct.app"], { env: { ...process.env, COPYFILE_DISABLE: "1" } });
  run("npx", ["tauri", "signer", "sign", archive]);
  const signature = readFileSync(`${archive}.sig`, "utf-8").trim();
  const url = `https://github.com/${repo}/releases/download/v${version}/${archive.split("/").pop()}`;
  const platform = { signature, url };
  writeFileSync(fragment, `${JSON.stringify({ version, platforms: { "darwin-aarch64": platform, "darwin-x86_64": platform } }, null, 2)}\n`);
  rmSync(work, { recursive: true, force: true });
  console.log(`release-mac: done.\n  ${dmg}\n  ${archive}\n  ${fragment}`);
}

function publish(tag) {
  if (tag !== `v${version}`) fail(`${tag} doesn't match tauri.conf.json version ${version}.`);
  for (const file of [dmg, archive, `${archive}.sig`, fragment]) {
    if (!existsSync(file)) fail(`${file} is missing. Run: node scripts/release-mac.mjs build`);
  }
  const mac = JSON.parse(readFileSync(fragment, "utf-8"));
  if (mac.version !== version) fail(`the Mac build is ${mac.version}, not ${version}. Build again.`);

  const release = JSON.parse(capture("gh", ["release", "view", tag, "--repo", repo, "--json", "isDraft,assets"]));
  if (!release.isDraft) fail(`${tag} is already published.`);
  if (!release.assets.some((a) => a.name === "latest.json")) {
    fail(`the draft for ${tag} has no latest.json yet. Wait for the Release workflow: gh run watch --repo ${repo}`);
  }
  const dir = join(out, "draft");
  rmSync(dir, { recursive: true, force: true });
  run("gh", ["release", "download", tag, "--repo", repo, "--pattern", "latest.json", "--dir", dir]);
  const latest = JSON.parse(readFileSync(join(dir, "latest.json"), "utf-8"));
  for (const platform of ["windows-x86_64", "linux-x86_64"]) {
    if (!latest.platforms?.[platform]) fail(`latest.json has no ${platform} yet. Wait for the Release workflow.`);
  }
  latest.platforms = { ...latest.platforms, ...mac.platforms };
  writeFileSync(join(dir, "latest.json"), `${JSON.stringify(latest, null, 2)}\n`);

  run("gh", ["release", "upload", tag, "--repo", repo, "--clobber", dmg, archive, `${archive}.sig`, join(dir, "latest.json")]);
  run("gh", ["release", "edit", tag, "--repo", repo, "--draft=false", "--latest"]);
  console.log(`release-mac: published ${tag} with macOS.`);
}

const [command, arg] = process.argv.slice(2);
if (process.platform !== "darwin") fail("run this on a Mac.");
if (command === "build") build({ notarize: arg !== "--no-notarize" });
else if (command === "publish" && arg) publish(arg);
else {
  console.error("usage: node scripts/release-mac.mjs build [--no-notarize] | publish v<version>");
  process.exit(2);
}
