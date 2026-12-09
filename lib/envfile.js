"use strict";

const fs = require("fs");

/**
 * A plain settings file for running outside a hosting platform (e.g. /etc/employee-hub/hub.env):
 *
 *   # comment
 *   ADMIN_PASSWORD="anything at all, including # $ ' and spaces"
 *   PORT=3000
 *
 * One KEY=value per line. The value is taken literally to the end of the line: no escapes, no
 * $variables, no trailing comments. One pair of surrounding quotes is removed, so any single-line
 * value survives a write/read round trip when it is written with formatEnvLine().
 */
function parseEnv(text) {
  const out = {};
  for (const raw of String(text).split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith("#")) continue;
    const m = /^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/.exec(line);
    if (!m) continue;
    let value = m[2].trim();
    if (value.length >= 2 && (value[0] === '"' || value[0] === "'") && value[value.length - 1] === value[0]) value = value.slice(1, -1);
    out[m[1]] = value;
  }
  return out;
}

function formatEnvLine(key, value) {
  const v = String(value == null ? "" : value);
  if (/[\r\n]/.test(v)) throw new Error("Values can't contain line breaks.");
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key)) throw new Error(`"${key}" is not a valid setting name.`);
  return `${key}="${v}"`;
}

/** Load a settings file into `env` without overriding anything already set there. Returns the keys it set. */
function loadEnvFile(file, env = process.env) {
  if (!file || !fs.existsSync(file)) return [];
  const values = parseEnv(fs.readFileSync(file, "utf8"));
  const set = [];
  for (const [k, v] of Object.entries(values)) {
    if (env[k] === undefined) { env[k] = v; set.push(k); }
  }
  return set;
}

function readEnvValue(file, key) {
  if (!fs.existsSync(file)) return undefined;
  return parseEnv(fs.readFileSync(file, "utf8"))[key];
}

/** Set (or with value === null, remove) one setting in the file, keeping every other line as it was. */
function writeEnvValue(file, key, value) {
  const line = value === null ? null : formatEnvLine(key, value);
  const lines = fs.existsSync(file) ? fs.readFileSync(file, "utf8").split(/\r?\n/) : [];
  if (lines.length && lines[lines.length - 1] === "") lines.pop();
  const re = new RegExp(`^\\s*(?:export\\s+)?${key}\\s*=`);
  let done = false;
  const next = [];
  for (const l of lines) {
    if (re.test(l)) {
      if (!done && line !== null) next.push(line);
      done = true;
    } else next.push(l);
  }
  if (!done && line !== null) next.push(line);
  const st = fs.existsSync(file) ? fs.statSync(file) : null;
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, next.join("\n") + "\n", { mode: st ? st.mode & 0o777 : 0o640 });
  // Keep the owner and group, so the service account can still read the file after root edits it.
  if (st) { try { fs.chownSync(tmp, st.uid, st.gid); } catch (e) { /* not root: the file stays ours */ } }
  fs.renameSync(tmp, file);
}

module.exports = { parseEnv, formatEnvLine, loadEnvFile, readEnvValue, writeEnvValue };
