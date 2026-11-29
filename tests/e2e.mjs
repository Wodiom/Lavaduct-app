// End-to-end check of a built Lavaduct: converts the fixture extension with the
// app's headless entry into a throwaway Firefox profile, checks persist keeps
// it, quits and reopens that Firefox and checks the agent loads it again,
// then removes it. On macOS it first keeps a stand-in for Viaduct 1.5's Add to
// Firefox button, which the app has to drop before its install.
//
// Usage: node tests/e2e.mjs --app <lavaduct-app binary> --resources <app resource dir> [--firefox <binary>]
// On macOS the binary is Lavaduct.app/Contents/MacOS/lavaduct-app and the
// resources Lavaduct.app/Contents/Resources.
//
// Persist's state goes to a temporary folder through LAVADUCT_STATE_DIR, so its
// agent gets a name of its own and a Lavaduct already on the machine is left
// alone. On Linux, Firefox and the agent need a display: run under xvfb-run
// with `systemctl --user import-environment DISPLAY XAUTHORITY` first. Set
// MOZ_HEADLESS=1 to keep every Firefox it starts off the screen.
import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs } from "node:util";

const { values } = parseArgs({
  options: { app: { type: "string" }, resources: { type: "string" }, firefox: { type: "string" } },
});
if (!values.app || !values.resources) {
  console.error("usage: node tests/e2e.mjs --app <lavaduct-app binary> --resources <app resource dir> [--firefox <binary>]");
  process.exit(2);
}

const windows = process.platform === "win32";
const fixture = resolve(import.meta.dirname, "fixtures", "hello-lavaduct");
const node = join(values.resources, "node", windows ? "node.exe" : "node");
const persistScript = join(values.resources, "firefox", "persist.mjs");
for (const file of [values.app, node, persistScript]) {
  if (!existsSync(file)) throw new Error(`e2e: ${file} is missing`);
}

const work = mkdtempSync(join(tmpdir(), "lavaduct-app-e2e-"));
const profile = join(work, "profile");
const state = join(work, "lavaduct");
mkdirSync(profile, { recursive: true });
writeFileSync(join(profile, "user.js"), 'user_pref("browser.shell.checkDefaultBrowser", false);\n');
const env = { ...process.env, LAVADUCT_STATE_DIR: state };
const agentLog = join(state, "agent.log");

function persist(...args) {
  const run = spawnSync(node, [persistScript, ...args, "--json"], { env, encoding: "utf-8" });
  if (run.status !== 0) throw new Error(`persist ${args.join(" ")} exited ${run.status}:\n${run.stderr}\n${run.stdout}`);
  return JSON.parse(run.stdout.trim().split("\n").at(-1));
}

function loads() {
  return existsSync(agentLog) ? readFileSync(agentLog, "utf-8").split("\n").filter((l) => l.includes("Loaded ")).length : 0;
}

function showAgentLog() {
  return existsSync(agentLog) ? `\nagent.log:\n${readFileSync(agentLog, "utf-8")}` : "\n(no agent.log)";
}

/** PIDs of the Firefox processes running the throwaway profile. */
function firefoxPids() {
  const marker = basename(work);
  if (windows) {
    const script = `Get-CimInstance Win32_Process -Filter "Name='firefox.exe'" | Where-Object { $_.CommandLine -like '*${marker}*' } | ForEach-Object { $_.ProcessId }`;
    const out = spawnSync("powershell", ["-NoProfile", "-Command", script], { encoding: "utf-8" }).stdout ?? "";
    return out.split(/\s+/).filter(Boolean).map(Number);
  }
  const out = spawnSync("pgrep", ["-f", marker], { encoding: "utf-8" }).stdout ?? "";
  return out.split(/\s+/).filter(Boolean).map(Number).filter((pid) => pid !== process.pid);
}

async function until(what, check, seconds) {
  for (let i = 0; i < seconds * 2; i++) {
    if (check()) return;
    await sleep(500);
  }
  throw new Error(`e2e: timed out waiting for ${what}${showAgentLog()}`);
}

async function quitFirefox() {
  for (const pid of firefoxPids()) {
    if (windows) spawnSync("taskkill", ["/PID", String(pid)]);
    else {
      try {
        process.kill(pid, "SIGTERM");
      } catch {}
    }
  }
  try {
    await until("Firefox to quit", () => firefoxPids().length === 0, 30);
  } catch {
    for (const pid of firefoxPids()) {
      if (windows) spawnSync("taskkill", ["/F", "/T", "/PID", String(pid)]);
      else {
        try {
          process.kill(pid, "SIGKILL");
        } catch {}
      }
    }
    await until("Firefox to stop", () => firefoxPids().length === 0, 15);
  }
}

function openFirefox(binary) {
  spawn(binary, ["--profile", profile, "--new-instance"], { env, detached: true, stdio: "ignore" }).unref();
}

const viaductButton = "store-button@viaduct.magicelklabs.com";
let id;
let failed = false;
try {
  if (values.firefox) {
    const real = (p) => {
      try {
        return realpathSync(p);
      } catch {
        return p;
      }
    };
    const found = persist("profiles").firefoxes.map((f) => real(f.path));
    if (!found.includes(real(values.firefox))) {
      throw new Error(`e2e: persist doesn't find ${values.firefox}, so the app would pick another Firefox. It finds: ${found.join(", ")}`);
    }
  }
  if (process.platform === "darwin") {
    const button = join(work, "store-button");
    mkdirSync(button);
    const manifest = { manifest_version: 2, name: "Viaduct", version: "1.0.0", browser_specific_settings: { gecko: { id: viaductButton } } };
    writeFileSync(join(button, "manifest.json"), JSON.stringify(manifest));
    persist("install", button, "--profile", profile, "--no-launch");
    console.log(`persist keeps a stand-in for Viaduct's button, ${viaductButton}`);
  }
  const args = ["--convert", fixture, "--profile", profile];
  if (values.firefox) args.push("--firefox", values.firefox);
  console.log(`$ ${values.app} ${args.join(" ")}`);
  // The app binary is a GUI program on Windows; a pipe still gets its output.
  const converted = spawnSync(values.app, args, { env, encoding: "utf-8", timeout: 20 * 60 * 1000 });
  process.stderr.write(converted.stderr ?? "");
  console.log(converted.stdout);
  const result = JSON.parse((converted.stdout ?? "").trim().split("\n").at(-1) || "{}");
  if (converted.status !== 0 || !result.ok) throw new Error(`e2e: the conversion failed (exit ${converted.status}): ${result.error ?? converted.error}`);
  id = result.id;

  const listed = persist("list");
  if (!listed.addons.some((a) => a.id === id)) throw new Error(`e2e: persist list doesn't have ${id}: ${JSON.stringify(listed)}`);
  console.log(`persist keeps ${id}`);
  if (listed.addons.some((a) => a.id === viaductButton)) throw new Error(`e2e: the app left Viaduct's button kept: ${JSON.stringify(listed)}`);
  if (process.platform === "darwin") console.log("the app dropped Viaduct's button");

  const firefox = values.firefox ?? persist("profiles").firefoxes.find((f) => f.channel === "release")?.path;
  if (!firefox) throw new Error("e2e: no Firefox to reopen");
  // A Firefox the user already had open makes persist wait instead of launching one.
  if (firefoxPids().length === 0) openFirefox(firefox);
  // The install loads it into the Firefox it launched; the agent notes each load.
  const profileReal = realpathSync(profile);
  const loaded = () =>
    persist("status").profiles.some((p) => (p.profilePath === profile || p.profilePath === profileReal) && p.lastLoad);
  await until("the first load", loaded, 180);
  console.log("Firefox has it");

  const before = loads();
  await quitFirefox();
  openFirefox(firefox);
  await until("the load after a restart", () => loads() > before, 180);
  console.log("the agent loaded it again after Firefox restarted");
} catch (err) {
  failed = true;
  console.error(err.message ?? err);
} finally {
  await quitFirefox().catch(() => {});
  if (id) {
    try {
      persist("uninstall", id, "--profile", profile);
      if (persist("list").addons.some((a) => a.id === id)) throw new Error(`e2e: ${id} is still kept after uninstall`);
      console.log(`removed ${id}`);
    } catch (err) {
      failed = true;
      console.error(err.message ?? err);
    }
  }
  try {
    if (persist("list").addons.some((a) => a.id === viaductButton)) persist("uninstall", viaductButton, "--profile", profile);
  } catch (err) {
    console.error(err.message ?? err);
  }
  if (failed) console.error(showAgentLog());
  rmSync(work, { recursive: true, force: true, maxRetries: 5 });
}
process.exit(failed ? 1 : 0);
