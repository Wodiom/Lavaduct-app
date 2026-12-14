// Build persist.mjs from a lavaduct-persist checkout into src-tauri/resources/firefox,
// the file the app runs on its bundled Node for every Firefox install. This is
// the checkout's `npm run bundle`, run with node directly so the output path
// needs no shell quoting on Windows.
//
// Usage: node scripts/bundle-persist.mjs [path/to/lavaduct-persist]
// The checkout defaults to $PERSIST_REPO, then ../lavaduct-persist next to this repo.
// Its dependencies are installed first when they're missing.
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));
const repo = resolve(process.argv[2] ?? process.env.PERSIST_REPO ?? join(root, "..", "lavaduct-persist"));
if (!existsSync(join(repo, "scripts", "bundle.mjs"))) {
  console.error(`bundle-persist: ${repo} isn't a lavaduct-persist checkout. Pass its path or set PERSIST_REPO.`);
  process.exit(2);
}

const out = join(root, "src-tauri", "resources", "firefox", "persist.mjs");
mkdirSync(join(out, ".."), { recursive: true });

if (!existsSync(join(repo, "node_modules", "esbuild"))) {
  execFileSync(process.platform === "win32" ? "npm.cmd" : "npm", ["ci"], {
    cwd: repo,
    stdio: "inherit",
    shell: process.platform === "win32",
  });
}
execFileSync(process.execPath, [join(repo, "scripts", "bundle.mjs"), out], { cwd: repo, stdio: "inherit" });
console.log(`bundle-persist: ${out}`);
