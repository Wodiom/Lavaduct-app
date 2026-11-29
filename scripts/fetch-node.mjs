// Download the official Node.js runtime the app bundles, with its npm, into
// src-tauri/resources/node, checked against the release's SHASUMS256.txt.
// The app runs the lavaduct engine and persist on this Node and installs the
// engine with this npm, so users need nothing installed.
//
// Usage: node scripts/fetch-node.mjs [win-x64 | win-arm64 | linux-x64 | linux-arm64 | darwin-arm64 | darwin-x64 | darwin-universal]
// The default is the machine running the script. darwin-universal joins the
// arm64 and x64 builds into one binary with lipo, for the universal Mac app.
// Idempotent: a matching download already in place is kept.
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

// Persist and lavaduct need >=22.13. Same pin as the Mac app's fetch-node.sh.
const VERSION = process.env.LAVADUCT_APP_NODE_VERSION ?? "v22.23.4";

const ARCHIVES = {
  "win-x64": { file: "win-x64.zip", windows: true },
  "win-arm64": { file: "win-arm64.zip", windows: true },
  "linux-x64": { file: "linux-x64.tar.xz", windows: false },
  "linux-arm64": { file: "linux-arm64.tar.xz", windows: false },
  "darwin-arm64": { file: "darwin-arm64.tar.gz", windows: false },
  "darwin-x64": { file: "darwin-x64.tar.gz", windows: false },
  "darwin-universal": { parts: ["darwin-arm64", "darwin-x64"], windows: false },
};

function hostTarget() {
  const os = { win32: "win", linux: "linux", darwin: "darwin" }[process.platform];
  return `${os}-${process.arch}`;
}

const target = process.argv[2] ?? hostTarget();
const archive = ARCHIVES[target];
if (!archive) {
  console.error(`fetch-node: no Node build for ${target}. Pick one of: ${Object.keys(ARCHIVES).join(", ")}`);
  process.exit(2);
}

const root = fileURLToPath(new URL("..", import.meta.url));
const dest = join(root, "src-tauri", "resources", "node");
const marker = join(dest, "TARGET");
const wanted = `${VERSION} ${target}`;

if (existsSync(marker) && readFileSync(marker, "utf-8").trim() === wanted) {
  console.log(`fetch-node: ${wanted} already present, skipping.`);
  process.exit(0);
}

// nodejs.org sits behind a CDN that drops a connection now and then, so each
// download gets a few tries before the script gives up.
async function download(url, tries = 4) {
  for (let attempt = 1; ; attempt++) {
    try {
      const res = await fetch(url, { signal: AbortSignal.timeout(10 * 60 * 1000) });
      if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
      return Buffer.from(await res.arrayBuffer());
    } catch (err) {
      if (attempt >= tries) throw err;
      console.warn(`fetch-node: ${url} failed (${err.cause?.code ?? err.message}), trying again`);
      await new Promise((resolve) => setTimeout(resolve, 2000 * attempt));
    }
  }
}

const base = `https://nodejs.org/dist/${VERSION}`;
const parts = (archive.parts ?? [target]).map((part) => `node-${VERSION}-${ARCHIVES[part].file}`);
for (const name of parts) console.log(`fetch-node: downloading ${base}/${name}`);
const [sums, ...archives] = await Promise.all([download(`${base}/SHASUMS256.txt`), ...parts.map((name) => download(`${base}/${name}`))]);

const listed = sums
  .toString("utf-8")
  .split("\n")
  .map((line) => line.trim().split(/\s+/));
parts.forEach((name, i) => {
  const expected = listed.find(([, file]) => file === name)?.[0];
  if (!expected) throw new Error(`fetch-node: ${name} isn't listed in SHASUMS256.txt`);
  const actual = createHash("sha256").update(archives[i]).digest("hex");
  if (actual !== expected) {
    throw new Error(`fetch-node: ${name} has SHA-256 ${actual}, but SHASUMS256.txt says ${expected}. Refusing to use it.`);
  }
});

const work = mkdtempSync(join(tmpdir(), "lavaduct-app-node-"));
try {
  const unpacked = parts.map((name, i) => {
    const file = join(work, name);
    writeFileSync(file, archives[i]);
    // bsdtar (macOS, Windows 10+) reads zip too; GNU tar on Linux doesn't.
    if (name.endsWith(".zip") && process.platform === "linux") {
      execFileSync("unzip", ["-q", file, "-d", work], { stdio: "inherit" });
    } else {
      execFileSync("tar", ["-xf", file, "-C", work], { stdio: "inherit" });
    }
    return join(work, name.replace(/\.(zip|tar\.xz|tar\.gz)$/, ""));
  });
  const [first] = unpacked;

  rmSync(dest, { recursive: true, force: true });
  mkdirSync(dest, { recursive: true });
  // One layout for every target: node[.exe] and the npm package beside it.
  if (archive.windows) {
    cpSync(join(first, "node.exe"), join(dest, "node.exe"));
    cpSync(join(first, "node_modules", "npm"), join(dest, "npm"), { recursive: true });
  } else {
    if (unpacked.length > 1) {
      execFileSync("lipo", ["-create", ...unpacked.map((dir) => join(dir, "bin", "node")), "-output", join(dest, "node")], {
        stdio: "inherit",
      });
    } else {
      cpSync(join(first, "bin", "node"), join(dest, "node"));
    }
    cpSync(join(first, "lib", "node_modules", "npm"), join(dest, "npm"), { recursive: true });
  }
  cpSync(join(first, "LICENSE"), join(dest, "LICENSE"));
  writeFileSync(marker, `${wanted}\n`);
  console.log(`fetch-node: ${wanted} → ${dest}`);
} finally {
  rmSync(work, { recursive: true, force: true });
}
