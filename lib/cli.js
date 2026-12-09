#!/usr/bin/env node
"use strict";

/**
 * Maintenance commands for a hub installed on your own computer. The `employee-hub` command wraps these.
 *
 *   node lib/cli.js backup <file.zip | ->      write a backup zip (the same kind the admin page makes)
 *   node lib/cli.js restore <file.zip | ->     replace everything with a backup zip (stop the hub first)
 *   node lib/cli.js set-env <file> <KEY>       set one setting; the value is read from standard input
 *   node lib/cli.js get-env <file> <KEY>       print one setting
 *   node lib/cli.js addresses [port]           this computer's addresses on the network
 *   node lib/cli.js version
 */

const fs = require("fs");
const path = require("path");
const { loadEnvFile, readEnvValue, writeEnvValue } = require("./envfile");
const { lanAddresses } = require("./netinfo");

const ROOT = path.join(__dirname, "..");

function dataDir() {
  loadEnvFile(process.env.HUB_ENV_FILE || path.join(ROOT, ".env"));
  return path.resolve(process.env.DATA_DIR || process.env.RAILWAY_VOLUME_MOUNT_PATH || path.join(ROOT, "storage"));
}

function openData() {
  const { Store } = require("./store");
  const { Stats, Devices } = require("./stats");
  const { Admins } = require("./admins");
  const dir = dataDir();
  fs.mkdirSync(dir, { recursive: true });
  const origLog = console.log;
  console.log = (...a) => console.error(...a); // keep standard output clean for `backup -`
  const store = new Store(dir); store.init();
  const stats = new Stats(dir); stats.load();
  const devices = new Devices(dir); devices.load();
  const admins = new Admins(dir); admins.load();
  console.log = origLog;
  return { dir, ctx: { store, stats, devices, admins } };
}

function readStdin() {
  return new Promise((resolve, reject) => {
    const chunks = [];
    process.stdin.on("data", (c) => chunks.push(c));
    process.stdin.on("end", () => resolve(Buffer.concat(chunks)));
    process.stdin.on("error", reject);
  });
}

async function main(argv) {
  const [cmd, a, b] = argv;
  switch (cmd) {
    case "backup": {
      if (!a) throw new Error("Where should the backup go? Give a file name ending in .zip");
      const { createBackup } = require("./backup");
      const { ctx } = openData();
      const zip = await createBackup(ctx);
      if (a === "-") process.stdout.write(zip);
      else { fs.writeFileSync(a, zip, { mode: 0o600 }); console.error(`Backup written to ${a} (${Math.max(1, Math.round(zip.length / 1024))} KB)`); }
      return;
    }
    case "restore": {
      if (!a) throw new Error("Which backup? Give the .zip file.");
      const { restoreBackup } = require("./backup");
      const buffer = a === "-" ? await readStdin() : fs.readFileSync(a);
      const { dir, ctx } = openData();
      await restoreBackup(buffer, ctx);
      console.error(`Backup restored into ${dir}: ${ctx.store.get().tiles.length} tiles, ${ctx.store.get().notes.length} notes, ${ctx.admins.all().length} admin logins.`);
      return;
    }
    case "set-env": {
      if (!a || !b) throw new Error("Usage: set-env <file> <KEY>   (the value is read from standard input)");
      const value = (await readStdin()).toString("utf8").replace(/\r?\n$/, "");
      writeEnvValue(a, b, value);
      return;
    }
    case "get-env": {
      if (!a || !b) throw new Error("Usage: get-env <file> <KEY>");
      const v = readEnvValue(a, b);
      if (v !== undefined) process.stdout.write(v + "\n");
      return;
    }
    case "addresses": {
      const port = Number(a) || 0;
      for (const ip of lanAddresses()) process.stdout.write(`http://${ip}${port && port !== 80 ? ":" + port : ""}\n`);
      return;
    }
    case "version":
      process.stdout.write(require(path.join(ROOT, "package.json")).version + "\n");
      return;
    default:
      throw new Error("Commands: backup <file.zip>, restore <file.zip>, set-env <file> <KEY>, get-env <file> <KEY>, addresses [port], version");
  }
}

if (require.main === module) {
  main(process.argv.slice(2)).then(() => {
    // Lazy writers use unref'd timers; make sure nothing is left unwritten before leaving.
    setImmediate(() => process.exit(0));
  }).catch((e) => { console.error(e.message); process.exit(1); });
}

module.exports = { main };
