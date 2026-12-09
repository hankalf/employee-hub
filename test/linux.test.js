"use strict";

// Running on your own Linux computer: the settings file, network addresses, the maintenance commands,
// automatic sign-in set-up and the kiosk launcher. The shell parts only run on Linux.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawn, spawnSync } = require("child_process");
const { parseEnv, formatEnvLine, loadEnvFile, readEnvValue, writeEnvValue } = require("../lib/envfile");
const { lanAddresses, lanUrl, isLoopbackHost } = require("../lib/netinfo");
const { createApp } = require("../lib/app");
const { removeDir } = require("./tidy");

const ROOT = path.join(__dirname, "..");
const LINUX = process.platform === "linux";
const tmp = (name) => fs.mkdtempSync(path.join(os.tmpdir(), `hub-${name}-`));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

test("the settings file: any single-line value survives being written and read back", () => {
  const dir = tmp("env");
  const file = path.join(dir, "hub.env");
  const tricky = ['plain', 'with spaces  ', '  leading', 'quote " inside', "it's", '"already quoted"', "hash # and $dollar `tick` \\ backslash", "a=b=c", ""];
  for (const v of tricky) {
    writeEnvValue(file, "ADMIN_PASSWORD", v);
    assert.equal(readEnvValue(file, "ADMIN_PASSWORD"), v, JSON.stringify(v));
  }
  assert.throws(() => formatEnvLine("X", "two\nlines"), /line breaks/);
  assert.throws(() => formatEnvLine("bad name", "x"), /not a valid/);

  // comments and other settings are kept; a setting is replaced in place, not duplicated
  fs.writeFileSync(file, "# top comment\nADMIN_PASSWORD=\"old\"\n# about the port\nPORT=\"3000\"\nexport EXTRA = yes\n", { mode: 0o640 });
  writeEnvValue(file, "PORT", "80");
  writeEnvValue(file, "ADMIN_PASSWORD", "new pass");
  writeEnvValue(file, "PUBLIC_URL", "http://192.168.1.50");
  const text = fs.readFileSync(file, "utf8");
  assert.equal(text, '# top comment\nADMIN_PASSWORD="new pass"\n# about the port\nPORT="80"\nexport EXTRA = yes\nPUBLIC_URL="http://192.168.1.50"\n');
  assert.equal(fs.statSync(file).mode & 0o777, 0o640, "permissions are kept");
  writeEnvValue(file, "PUBLIC_URL", null);
  assert.equal(readEnvValue(file, "PUBLIC_URL"), undefined);
  assert.deepEqual(parseEnv("A=1\n\n# c\nnot a setting\nB='two words'\r\n"), { A: "1", B: "two words" });

  // real environment variables win over the file
  const env = { PORT: "9999" };
  assert.deepEqual(loadEnvFile(file, env).sort(), ["ADMIN_PASSWORD", "EXTRA"]);
  assert.equal(env.PORT, "9999");
  assert.equal(env.ADMIN_PASSWORD, "new pass");
  assert.deepEqual(loadEnvFile(path.join(dir, "missing.env"), {}), []);
  fs.rmSync(dir, { recursive: true, force: true });
});

test("network addresses: real network cards first, virtual ones ignored", () => {
  const nics = {
    lo: [{ family: "IPv4", address: "127.0.0.1", internal: true }],
    docker0: [{ family: "IPv4", address: "172.17.0.1", internal: false }],
    "br-1a2b": [{ family: "IPv4", address: "172.18.0.1", internal: false }],
    wlp2s0: [{ family: "IPv4", address: "192.168.1.77", internal: false }],
    enp3s0: [{ family: "IPv6", address: "fe80::1", internal: false }, { family: "IPv4", address: "192.168.1.50", internal: false }],
    eth9: [{ family: "IPv4", address: "169.254.3.4", internal: false }],
  };
  assert.deepEqual(lanAddresses(nics), ["192.168.1.50", "192.168.1.77"]);
  assert.equal(lanUrl(3000, nics), "http://192.168.1.50:3000");
  assert.equal(lanUrl(80, nics), "http://192.168.1.50");
  assert.equal(lanUrl(3000, { lo: nics.lo }), "");
  for (const h of ["localhost", "LocalHost", "127.0.0.1", "127.1.2.3", "[::1]", "::1"]) assert.equal(isLoopbackHost(h), true, h);
  for (const h of ["192.168.1.50", "hub.local", "example.com", ""]) assert.equal(isLoopbackHost(h), false, h);
});

test("on its own computer the QR code uses the network address, and forged proxy headers are ignored", async () => {
  const dir = tmp("lan");
  const origLog = console.log; console.log = () => {};
  const { app } = await createApp({ dataDir: dir, adminPassword: "pw-for-lan-test", sessionSecret: "", publicUrl: "", trustProxy: false, lanUrl: (port) => `http://192.168.1.50:${port}`, backgroundJobs: false });
  console.log = origLog;
  const srv = await new Promise((resolve) => { const s = app.listen(0, "127.0.0.1", () => resolve(s)); });
  const port = srv.address().port;
  const base = `http://127.0.0.1:${port}`;
  try {
    // opened as localhost / 127.0.0.1 (the kiosk browser on the same computer)
    assert.equal((await (await fetch(base + "/api/hub")).json()).publicUrl, `http://192.168.1.50:${port}`);
    assert.match(await (await fetch(base + "/qr.svg")).text(), new RegExp(`QR code linking to http://192\\.168\\.1\\.50:${port}"`));
    // opened by its network name from another device: left alone (fetch can't set Host, so use http directly)
    const other = await new Promise((resolve, reject) => {
      require("http").get({ host: "127.0.0.1", port, path: "/api/hub", headers: { Host: "hub.local:3000" } }, (res) => {
        let body = ""; res.on("data", (c) => { body += c; }); res.on("end", () => resolve(JSON.parse(body)));
      }).on("error", reject);
    });
    assert.equal(other.publicUrl, "http://hub.local:3000");
    // a saved address always wins
    const login = await fetch(base + "/admin/login", { method: "POST", redirect: "manual", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: "username=admin&password=pw-for-lan-test" });
    const cookie = login.headers.getSetCookie().map((c) => c.split(";")[0]).find((c) => /^hub_admin=.+/.test(c));
    assert.doesNotMatch(login.headers.getSetCookie().join(";"), /Secure/, "plain http on a local network: the cookie must not be Secure");
    const content = await (await fetch(base + "/api/admin/content", { headers: { Cookie: cookie } })).json();
    assert.equal(content.publicUrlSource, "network");
    await fetch(base + "/api/admin/settings", { method: "PUT", headers: { Cookie: cookie, "X-Requested-With": "hub", "Content-Type": "application/json" }, body: JSON.stringify({ publicUrl: "http://hub.example.lan" }) });
    assert.equal((await (await fetch(base + "/api/hub")).json()).publicUrl, "http://hub.example.lan/");

    // With no proxy in front, X-Forwarded-* is not believed: it can't dodge the sign-in limit or fake https.
    const bad = (i) => fetch(base + "/admin/login", { method: "POST", redirect: "manual", headers: { "Content-Type": "application/x-www-form-urlencoded", "X-Forwarded-For": `10.1.1.${i}`, "X-Forwarded-Proto": "https" }, body: `username=u${i}&password=wrong` });
    for (let i = 0; i < 10; i++) assert.match((await bad(i)).headers.get("location"), /error=wrong/);
    const eleventh = await bad(99);
    assert.match(eleventh.headers.get("location"), /error=locked/);
  } finally {
    srv.close();
    await removeDir(dir);
  }
});

test("maintenance commands: backup, restore, settings, addresses", () => {
  const dir = tmp("cli");
  const cli = (args, opts = {}) => execFileSync(process.execPath, [path.join(ROOT, "lib/cli.js"), ...args], { encoding: opts.encoding === null ? null : "utf8", input: opts.input, env: { ...process.env, DATA_DIR: opts.data || path.join(dir, "a"), HUB_ENV_FILE: path.join(dir, "none.env") }, stdio: ["pipe", "pipe", "pipe"] });
  // make something worth backing up
  fs.mkdirSync(path.join(dir, "a"), { recursive: true });
  const seed = JSON.parse(fs.readFileSync(path.join(ROOT, "seed/content.json"), "utf8"));
  seed.tiles[0].title.en = "Changed before the backup";
  fs.writeFileSync(path.join(dir, "a", "content.json"), JSON.stringify(seed));
  const zip = path.join(dir, "backup.zip");
  cli(["backup", zip]);
  assert.ok(fs.statSync(zip).size > 500);
  assert.equal(fs.statSync(zip).mode & 0o077, 0, "the backup holds login details, so only its owner may read it");
  const piped = cli(["backup", "-"], { encoding: null });
  assert.equal(piped.subarray(0, 2).toString(), "PK", "backup - writes the zip itself, and nothing else, to standard output");
  // restore into an empty folder, from a file and from standard input
  cli(["restore", zip], { data: path.join(dir, "b") });
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, "b", "content.json"), "utf8")).tiles[0].title.en, "Changed before the backup");
  cli(["restore", "-"], { data: path.join(dir, "c"), input: piped, encoding: null });
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, "c", "content.json"), "utf8")).tiles[0].title.en, "Changed before the backup");
  assert.throws(() => cli(["restore", path.join(dir, "missing.zip")]), /ENOENT|no such file/i);
  // settings
  const envFile = path.join(dir, "hub.env");
  cli(["set-env", envFile, "ADMIN_PASSWORD"], { input: 'pa "ss" $word #1\n' });
  assert.equal(cli(["get-env", envFile, "ADMIN_PASSWORD"]), 'pa "ss" $word #1\n');
  assert.equal(cli(["get-env", envFile, "MISSING"]), "");
  assert.match(cli(["version"]), /^\d+\.\d+\.\d+\n$/);
  for (const line of cli(["addresses", "3000"]).split("\n").filter(Boolean)) assert.match(line, /^http:\/\/\d+\.\d+\.\d+\.\d+:3000$/);
  assert.throws(() => cli(["nonsense"]), /Commands:/);
  fs.rmSync(dir, { recursive: true, force: true });
});

// --- shell scripts -------------------------------------------------------------------------------------

/** Run a snippet with linux/lib.sh loaded and its display-manager files pointed at a scratch folder. */
function lib(root, script) {
  return execFileSync("bash", ["-c", `set -eu; . "${path.join(ROOT, "linux/lib.sh")}"; ${script}`], { encoding: "utf8", env: { ...process.env, HUB_TEST_ROOT: root } });
}

test("the shell scripts are valid", { skip: !LINUX }, () => {
  for (const f of ["install.sh", "linux/install.sh", "linux/lib.sh", "linux/employee-hub", "linux/employee-hub-kiosk", "linux/build-usb.sh"]) {
    const r = spawnSync("bash", ["-n", path.join(ROOT, f)], { encoding: "utf8" });
    assert.equal(r.status, 0, `${f}: ${r.stderr}`);
  }
  for (const f of ["install.sh", "linux/install.sh", "linux/employee-hub", "linux/employee-hub-kiosk", "linux/build-usb.sh"]) {
    assert.ok(fs.statSync(path.join(ROOT, f)).mode & 0o100, `${f} should be executable`);
  }
  assert.match(execFileSync("bash", [path.join(ROOT, "install.sh"), "--help"], { encoding: "utf8" }), /--mode full/);
  const notRoot = spawnSync("bash", [path.join(ROOT, "install.sh"), "--bogus"], { encoding: "utf8" });
  assert.notEqual(notRoot.status, 0);
  assert.match(notRoot.stderr, /Unknown option: --bogus/);
});

test("automatic sign-in: GNOME's login screen (GDM)", { skip: !LINUX }, () => {
  const root = tmp("gdm");
  fs.mkdirSync(path.join(root, "etc/gdm3"), { recursive: true });
  fs.mkdirSync(path.join(root, "etc/X11"), { recursive: true });
  fs.writeFileSync(path.join(root, "etc/X11/default-display-manager"), "/usr/sbin/gdm3\n");
  // Ubuntu's stock file: the settings exist but are commented out
  const stock = "# GDM configuration storage\n[daemon]\n# Uncomment the line below to force the login screen to use Xorg\n#WaylandEnable=false\n\n# Enabling automatic login\n#  AutomaticLoginEnable = true\n#  AutomaticLogin = user1\n\n# Enabling timed login\n#  TimedLoginEnable = true\n\n[security]\n\n[xdmcp]\n";
  const conf = path.join(root, "etc/gdm3/custom.conf");
  fs.writeFileSync(conf, stock);
  assert.equal(lib(root, "detect_display_manager").trim(), "gdm");
  lib(root, "enable_autologin pat");
  let text = fs.readFileSync(conf, "utf8");
  assert.match(text, /\[daemon\][\s\S]*\nAutomaticLoginEnable=true\nAutomaticLogin=pat\n[\s\S]*\[security\]/, "set inside [daemon], before the next section");
  assert.doesNotMatch(text, /user1/);
  assert.match(text, /#WaylandEnable=false/, "other lines are untouched");
  assert.match(text, /#  TimedLoginEnable = true/);
  assert.equal(fs.readFileSync(conf + ".before-employee-hub", "utf8"), stock, "the original is kept");
  lib(root, "enable_autologin pat"); // twice: no duplicates
  text = fs.readFileSync(conf, "utf8");
  assert.equal(text.match(/^AutomaticLogin=/gm).length, 1);
  assert.equal(text.match(/^AutomaticLoginEnable=/gm).length, 1);
  assert.equal(lib(root, `ini_get "${conf}" daemon AutomaticLogin`).trim(), "pat");
  // turning it off only undoes what was set for that user
  lib(root, "disable_autologin someone-else");
  assert.match(fs.readFileSync(conf, "utf8"), /^AutomaticLoginEnable=true$/m);
  lib(root, "disable_autologin pat");
  assert.match(fs.readFileSync(conf, "utf8"), /^AutomaticLoginEnable=false$/m);

  // a file with no [daemon] section, and a missing file on Fedora's path
  fs.writeFileSync(conf, "[security]\nDisallowTCP=true\n");
  lib(root, "enable_autologin pat");
  assert.match(fs.readFileSync(conf, "utf8"), /\[security\]\nDisallowTCP=true\n\n\[daemon\]\nAutomaticLoginEnable=true\nAutomaticLogin=pat\n/);
  const fedora = tmp("gdm-fedora");
  fs.mkdirSync(path.join(fedora, "etc/gdm"), { recursive: true });
  fs.mkdirSync(path.join(fedora, "etc/systemd/system"), { recursive: true });
  fs.symlinkSync("/usr/lib/systemd/system/gdm.service", path.join(fedora, "etc/systemd/system/display-manager.service"));
  assert.equal(lib(fedora, "detect_display_manager").trim(), "gdm");
  lib(fedora, "enable_autologin pat");
  assert.match(fs.readFileSync(path.join(fedora, "etc/gdm/custom.conf"), "utf8"), /\[daemon\]\nAutomaticLoginEnable=true\nAutomaticLogin=pat\n/);
  fs.rmSync(root, { recursive: true, force: true });
  fs.rmSync(fedora, { recursive: true, force: true });
});

test("automatic sign-in: LightDM (Linux Mint, Xfce), SDDM (KDE), and unknown login screens", { skip: !LINUX }, () => {
  const mint = tmp("lightdm");
  fs.mkdirSync(path.join(mint, "etc/X11"), { recursive: true });
  fs.writeFileSync(path.join(mint, "etc/X11/default-display-manager"), "/usr/sbin/lightdm\n");
  assert.equal(lib(mint, "detect_display_manager").trim(), "lightdm");
  lib(mint, "enable_autologin pat");
  const dropin = path.join(mint, "etc/lightdm/lightdm.conf.d/50-employee-hub-autologin.conf");
  assert.match(fs.readFileSync(dropin, "utf8"), /\[Seat:\*\]\nautologin-user=pat\nautologin-user-timeout=0\n/);
  lib(mint, "disable_autologin pat");
  assert.ok(!fs.existsSync(dropin));

  const kde = tmp("sddm");
  fs.mkdirSync(path.join(kde, "etc/systemd/system"), { recursive: true });
  fs.symlinkSync("/usr/lib/systemd/system/sddm.service", path.join(kde, "etc/systemd/system/display-manager.service"));
  fs.mkdirSync(path.join(kde, "usr/share/xsessions"), { recursive: true });
  fs.mkdirSync(path.join(kde, "usr/share/wayland-sessions"), { recursive: true });
  fs.writeFileSync(path.join(kde, "usr/share/xsessions/openbox.desktop"), "");
  fs.writeFileSync(path.join(kde, "usr/share/wayland-sessions/plasma.desktop"), "");
  assert.equal(lib(kde, "detect_display_manager").trim(), "sddm");
  lib(kde, "enable_autologin pat");
  const sddm = path.join(kde, "etc/sddm.conf.d/50-employee-hub-autologin.conf");
  assert.match(fs.readFileSync(sddm, "utf8"), /\[Autologin\]\nUser=pat\nSession=plasma\nRelogin=false\n/);
  lib(kde, "disable_autologin pat");
  assert.ok(!fs.existsSync(sddm));

  const unknown = tmp("nodm");
  assert.equal(lib(unknown, "detect_display_manager").trim(), "");
  assert.equal(lib(unknown, "if enable_autologin pat; then echo set; else echo manual; fi").trim(), "manual", "nothing is guessed on an unknown login screen");
  assert.match(lib(unknown, "autologin_manual_help pat"), /Automatic Login/);
  for (const d of [mint, kde, unknown]) fs.rmSync(d, { recursive: true, force: true });
});

test("the kiosk launcher: opens the browser full screen, restarts it, stops on request", { skip: !LINUX }, async () => {
  const dir = tmp("kiosk");
  const home = path.join(dir, "home"), run = path.join(dir, "run");
  fs.mkdirSync(home); fs.mkdirSync(run);
  const calls = path.join(dir, "calls.log");
  // a stand-in browser: records how it was started, then stays open until told to close
  const browser = path.join(dir, "chromium");
  fs.writeFileSync(browser, `#!/bin/sh\necho "$*" >> "${calls}"\nwhile :; do sleep 1; done\n`, { mode: 0o755 });
  const conf = path.join(dir, "kiosk.conf");
  fs.writeFileSync(conf, `KIOSK_URL="http://127.0.0.1:9/kiosk?kiosk=1"\nKIOSK_BROWSER="${browser}"\nKIOSK_WAIT_SECONDS=1\nKIOSK_KEEP_AWAKE=0\nKIOSK_EXTRA_FLAGS="--extra-flag"\n`);
  const env = { PATH: process.env.PATH, HOME: home, XDG_RUNTIME_DIR: run, EMPLOYEE_HUB_KIOSK_CONF: conf };
  const launcher = path.join(ROOT, "linux/employee-hub-kiosk");
  const sh = (args) => spawnSync("bash", [launcher, ...args], { encoding: "utf8", env });

  assert.match(sh(["--status"]).stdout, /isn't running/);
  const child = spawn("bash", [launcher], { env, stdio: "ignore", detached: true });
  const exited = new Promise((resolve) => child.on("exit", resolve));
  try {
    for (let i = 0; i < 50 && !fs.existsSync(calls); i++) await sleep(100);
    const first = fs.readFileSync(calls, "utf8").trim();
    assert.match(first, /^--kiosk --user-data-dir=.*\/kiosk-profile-chromium /);
    for (const flag of ["--no-first-run", "--password-store=basic", "--disable-session-crashed-bubble", "--hide-crash-restore-bubble", "--disable-pinch", "--extra-flag"]) assert.ok(first.includes(flag), flag);
    assert.ok(first.endsWith(" http://127.0.0.1:9/kiosk?kiosk=1"), "the hub address comes last");
    assert.ok(fs.existsSync(path.join(home, ".local/share/employee-hub/kiosk-profile-chromium")), "the kiosk has its own browser profile");
    assert.match(sh(["--status"]).stdout, /is running .*showing http:\/\/127\.0\.0\.1:9\/kiosk\?kiosk=1/);
    assert.match(sh([]).stdout, /already running/, "a second copy does nothing");

    // the browser closes (crash, Alt+F4): it is opened again
    const pid = Number(fs.readFileSync(path.join(run, "employee-hub-kiosk.pid"), "utf8"));
    const kids = execFileSync("pgrep", ["-f", `${browser} --kiosk`], { encoding: "utf8" }).trim().split("\n").filter(Boolean);
    assert.ok(kids.length >= 1);
    for (const k of kids) { try { process.kill(Number(k), "SIGKILL"); } catch (e) { /* gone */ } }
    for (let i = 0; i < 80 && fs.readFileSync(calls, "utf8").trim().split("\n").length < 2; i++) await sleep(100);
    assert.equal(fs.readFileSync(calls, "utf8").trim().split("\n").length, 2, "reopened after it closed");
    assert.match(fs.readFileSync(path.join(home, ".local/state/employee-hub/kiosk.log"), "utf8"), /The browser closed after \d+s .* opening it again/);

    // stop: the launcher and the browser both go away, and nothing restarts
    assert.match(sh(["--stop"]).stdout, /Kiosk stopped/);
    await Promise.race([exited, sleep(8000)]);
    assert.throws(() => process.kill(pid, 0), "the launcher has exited");
    await sleep(300);
    assert.equal(spawnSync("pgrep", ["-f", `${browser} --kiosk`], { encoding: "utf8" }).stdout.trim(), "", "the browser was closed too");
    assert.ok(!fs.existsSync(path.join(run, "employee-hub-kiosk.pid")));
    assert.match(sh(["--stop"]).stdout, /isn't running/);
  } finally {
    try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* already gone */ }
    spawnSync("pkill", ["-f", `${browser} --kiosk`]);
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("the kiosk launcher gives up when the browser keeps dying", { skip: !LINUX }, () => {
  const dir = tmp("kiosk-dead");
  const home = path.join(dir, "home"), run = path.join(dir, "run");
  fs.mkdirSync(home); fs.mkdirSync(run);
  const calls = path.join(dir, "calls.log");
  const browser = path.join(dir, "firefox");
  fs.writeFileSync(browser, `#!/bin/sh\necho "$*" >> "${calls}"\nexit 3\n`, { mode: 0o755 });
  const conf = path.join(dir, "kiosk.conf");
  fs.writeFileSync(conf, `KIOSK_URL="http://127.0.0.1:9/kiosk?kiosk=1"\nKIOSK_BROWSER="${browser}"\nKIOSK_WAIT_SECONDS=1\nKIOSK_KEEP_AWAKE=0\n`);
  const r = spawnSync("bash", [path.join(ROOT, "linux/employee-hub-kiosk")], { encoding: "utf8", timeout: 60000, env: { PATH: process.env.PATH, HOME: home, XDG_RUNTIME_DIR: run, EMPLOYEE_HUB_KIOSK_CONF: conf } });
  assert.equal(r.status, 1);
  const lines = fs.readFileSync(calls, "utf8").trim().split("\n");
  assert.equal(lines.length, 5, "five tries, then it stops");
  assert.match(lines[0], /^--kiosk --no-remote --profile .*\/kiosk-profile-firefox http:\/\/127\.0\.0\.1:9\/kiosk\?kiosk=1$/, "Firefox gets Firefox's options");
  assert.match(fs.readFileSync(path.join(home, ".local/share/employee-hub/kiosk-profile-firefox/user.js"), "utf8"), /resume_from_crash", false/);
  assert.match(fs.readFileSync(path.join(home, ".local/state/employee-hub/kiosk.log"), "utf8"), /keeps closing straight away/);
  assert.ok(!fs.existsSync(path.join(run, "employee-hub-kiosk.pid")));
  fs.rmSync(dir, { recursive: true, force: true });
});

test("the kiosk launcher: closing the kiosk twice in a row leaves it", { skip: !LINUX }, () => {
  const dir = tmp("kiosk-leave");
  const home = path.join(dir, "home"), run = path.join(dir, "run");
  fs.mkdirSync(home); fs.mkdirSync(run);
  const calls = path.join(dir, "calls.log");
  // a stand-in browser that is closed normally (Alt+F4) a moment after it opens
  const browser = path.join(dir, "chromium");
  fs.writeFileSync(browser, `#!/bin/sh\necho "$*" >> "${calls}"\nsleep 0.2\nexit 0\n`, { mode: 0o755 });
  const conf = path.join(dir, "kiosk.conf");
  fs.writeFileSync(conf, `KIOSK_URL="http://127.0.0.1:9/kiosk?kiosk=1"\nKIOSK_BROWSER="${browser}"\nKIOSK_WAIT_SECONDS=1\nKIOSK_KEEP_AWAKE=0\n`);
  const r = spawnSync("bash", [path.join(ROOT, "linux/employee-hub-kiosk")], { encoding: "utf8", timeout: 60000, env: { PATH: process.env.PATH, HOME: home, XDG_RUNTIME_DIR: run, EMPLOYEE_HUB_KIOSK_CONF: conf } });
  assert.equal(r.status, 0);
  assert.equal(fs.readFileSync(calls, "utf8").trim().split("\n").length, 2, "closed once: it came back; closed again: it stayed closed");
  const log = fs.readFileSync(path.join(home, ".local/state/employee-hub/kiosk.log"), "utf8");
  assert.match(log, /opening it again/);
  assert.match(log, /closed twice in a row; leaving the kiosk/);
  assert.ok(!fs.existsSync(path.join(run, "employee-hub-kiosk.pid")));
  fs.rmSync(dir, { recursive: true, force: true });
});

test("server.js believes the proxy's headers on Railway, and nobody's on a desktop", async () => {
  const net = require("net");
  const http = require("http");
  const freePort = () => new Promise((resolve) => { const s = net.createServer().listen(0, "127.0.0.1", () => { const p = s.address().port; s.close(() => resolve(p)); }); });
  // what the hub thinks its own address is, when a request claims to have come in over https
  const seenAs = async (extraEnv) => {
    const dir = tmp("proxy");
    const port = await freePort();
    const env = { PATH: process.env.PATH, HOME: dir, PORT: String(port), HOST: "127.0.0.1", DATA_DIR: dir, ADMIN_PASSWORD: "pw-for-proxy-test", HUB_ENV_FILE: path.join(dir, "none.env"), ...extraEnv };
    const child = spawn(process.execPath, [path.join(ROOT, "server.js")], { env, stdio: "ignore" });
    try {
      const ask = () => new Promise((resolve, reject) => {
        http.get({ host: "127.0.0.1", port, path: "/api/hub", headers: { Host: "hub.example.com", "X-Forwarded-Proto": "https", "X-Forwarded-For": "203.0.113.9" } }, (res) => {
          let body = ""; res.on("data", (c) => { body += c; }); res.on("end", () => { try { resolve(JSON.parse(body).publicUrl); } catch (e) { reject(e); } });
        }).on("error", reject);
      });
      for (let i = 0; ; i++) {
        try { return await ask(); } catch (e) { if (i > 100) throw e; await sleep(100); }
      }
    } finally {
      child.kill();
      await new Promise((resolve) => child.on("exit", resolve));
      await removeDir(dir);
    }
  };
  assert.equal(await seenAs({}), "http://hub.example.com", "a desktop has no proxy in front: the header is ignored");
  assert.equal(await seenAs({ RAILWAY_SERVICE_ID: "abc" }), "https://hub.example.com", "Railway's proxy is believed");
  assert.equal(await seenAs({ RAILWAY_ENVIRONMENT: "production" }), "https://hub.example.com");
  assert.equal(await seenAs({ TRUST_PROXY: "1" }), "https://hub.example.com", "a desktop with Caddy or nginx in front can say so");
  assert.equal(await seenAs({ RAILWAY_SERVICE_ID: "abc", TRUST_PROXY: "0" }), "http://hub.example.com");
});
