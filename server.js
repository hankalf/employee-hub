"use strict";

const path = require("path");
const { loadEnvFile } = require("./lib/envfile");
const { lanAddresses } = require("./lib/netinfo");

// On your own computer, settings come from a file: HUB_ENV_FILE (the Linux installer uses
// /etc/employee-hub/hub.env), or a .env file next to this one. Real environment variables win.
loadEnvFile(process.env.HUB_ENV_FILE || path.join(__dirname, ".env"));

const { createApp } = require("./lib/app");

// Railway sets a family of RAILWAY_* variables on every service; any of them means we are hosted there.
const ON_RAILWAY = Object.keys(process.env).some((k) => k.startsWith("RAILWAY_"));

function trustProxy() {
  const v = String(process.env.TRUST_PROXY || "").trim().toLowerCase();
  if (v === "") return ON_RAILWAY ? 1 : false; // Railway puts a proxy in front; a desktop has none
  if (v === "true") return 1;
  if (v === "false" || v === "0") return false;
  return /^\d+$/.test(v) ? Number(v) : v;
}

// Config (Railway: service variables. Linux desktop: the settings file. See README)
const config = {
  port: Number(process.env.PORT) || 3000,
  host: process.env.HOST || "",
  trustProxy: trustProxy(),
  dataDir: path.resolve(process.env.DATA_DIR || process.env.RAILWAY_VOLUME_MOUNT_PATH || path.join(__dirname, "storage")),
  adminPassword: process.env.ADMIN_PASSWORD || "",
  sessionSecret: process.env.SESSION_SECRET || "",
  publicUrl: process.env.PUBLIC_URL || "",
  frameAncestors: process.env.FRAME_ANCESTORS || "",
  mondayToken: process.env.MONDAY_API_TOKEN || "",
};

if (ON_RAILWAY && !process.env.RAILWAY_VOLUME_MOUNT_PATH && !process.env.DATA_DIR) {
  console.warn("⚠️  No Railway Volume attached — tiles, settings and the logo will be LOST on every redeploy. " +
    "Add a Volume to this service (mount path /data).");
}
if (!config.adminPassword) console.warn("⚠️  ADMIN_PASSWORD is not set — the admin area is disabled until it is.");

createApp(config).then(({ app, ctx }) => {
  const onListening = () => {
    console.log(`Employee Hub running on http://localhost:${config.port}`);
    const local = config.host === "127.0.0.1" || config.host === "localhost" || config.host === "::1";
    if (!ON_RAILWAY && !local) {
      for (const ip of lanAddresses()) console.log(`On this network: http://${ip}${config.port === 80 ? "" : ":" + config.port}/kiosk`);
    }
    console.log(`Data folder: ${config.dataDir}`);
  };
  const server = config.host ? app.listen(config.port, config.host, onListening) : app.listen(config.port, onListening);
  server.on("error", (err) => {
    if (err.code === "EADDRINUSE") console.error(`Port ${config.port} is already in use by another program. Set a different PORT.`);
    else if (err.code === "EACCES") console.error(`Not allowed to use port ${config.port}. Ports below 1024 need extra permission.`);
    else console.error("Failed to start:", err);
    process.exit(1);
  });
  const shutdown = () => {
    Promise.all([ctx.stats.flush(), ctx.devices.flush()]).catch(() => {}).finally(() => server.close(() => process.exit(0)));
    setTimeout(() => process.exit(0), 5000).unref();
  };
  process.on("SIGTERM", shutdown);
  process.on("SIGINT", shutdown);
}).catch((err) => {
  console.error("Failed to start:", err);
  process.exit(1);
});
