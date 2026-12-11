// Set the app version everywhere it's written, commit and tag it. Pushing the
// tag runs .github/workflows/release.yml, which builds and signs Windows and
// Linux into a draft release; macos/release.sh adds the Mac app and publishes it.
//
// Usage: node scripts/release.mjs <version>    e.g. 0.2.0
// Nothing is pushed: check the commit, then `git push origin main v<version>`.
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const version = process.argv[2]?.replace(/^v/, "");
if (!version || !/^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(version)) {
  console.error("usage: node scripts/release.mjs <version>   (semver, e.g. 0.2.0)");
  process.exit(2);
}

const root = fileURLToPath(new URL("..", import.meta.url));
const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf-8" }).trim();

if (git("status", "--porcelain", "--untracked-files=no")) {
  console.error("release: commit or stash your changes first.");
  process.exit(1);
}
if (git("tag", "--list", `v${version}`)) {
  console.error(`release: v${version} is already tagged.`);
  process.exit(1);
}

function edit(rel, change) {
  const file = join(root, rel);
  const before = readFileSync(file, "utf-8");
  const after = change(before);
  if (after === before) throw new Error(`release: no version found to set in ${rel}`);
  writeFileSync(file, after);
}

const jsonVersion = (text) => text.replace(/("version":\s*)"[^"]*"/, `$1"${version}"`);
edit("package.json", jsonVersion);
edit("src-tauri/tauri.conf.json", jsonVersion);
edit("src-tauri/Cargo.toml", (text) => text.replace(/^version = "[^"]*"/m, `version = "${version}"`));
edit("macos/project.yml", (text) => text.replace(/^(\s*MARKETING_VERSION:\s*)"[^"]*"/m, `$1"${version}"`));
// Keeps package-lock.json and Cargo.lock in step without touching dependencies.
execFileSync(process.platform === "win32" ? "npm.cmd" : "npm", ["install", "--package-lock-only", "--ignore-scripts"], {
  cwd: root,
  stdio: "inherit",
  shell: process.platform === "win32",
});
execFileSync("cargo", ["update", "--workspace", "--offline"], { cwd: join(root, "src-tauri"), stdio: "inherit" });

git("add", "package.json", "package-lock.json", "src-tauri/tauri.conf.json", "src-tauri/Cargo.toml", "src-tauri/Cargo.lock", "macos/project.yml");
git("commit", "-m", `Lavaduct ${version}`);
git("tag", "-a", `v${version}`, "-m", `Lavaduct ${version}`);
console.log(`release: tagged v${version}. Push with: git push origin main v${version}`);
