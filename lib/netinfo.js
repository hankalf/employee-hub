"use strict";

const os = require("os");

// Network interfaces that never lead to other devices on the building's network.
const VIRTUAL_IF = /^(lo|docker|br-|veth|virbr|vmnet|vboxnet|zt|tun|tap|wg|podman|cni|flannel|kube|lxc|lxd)/i;

function isPrivate(ip) {
  return /^10\./.test(ip) || /^192\.168\./.test(ip) || /^172\.(1[6-9]|2\d|3[01])\./.test(ip);
}

/**
 * This computer's addresses on the local network, best guess first: wired before Wi-Fi,
 * private ranges (192.168.x, 10.x, 172.16–31.x) before anything else.
 */
function lanAddresses(interfaces = os.networkInterfaces()) {
  const found = [];
  for (const [name, addrs] of Object.entries(interfaces || {})) {
    if (VIRTUAL_IF.test(name)) continue;
    for (const a of addrs || []) {
      const v4 = a.family === "IPv4" || a.family === 4;
      if (!v4 || a.internal || /^169\.254\./.test(a.address)) continue;
      found.push({ name, address: a.address, wired: /^(en|eth)/i.test(name), private: isPrivate(a.address) });
    }
  }
  found.sort((a, b) => Number(b.private) - Number(a.private) || Number(b.wired) - Number(a.wired));
  return found.map((f) => f.address);
}

/** Is this the name a browser on the same machine uses (localhost, 127.x, ::1)? */
function isLoopbackHost(hostname) {
  const h = String(hostname || "").toLowerCase().replace(/^\[|\]$/g, "");
  return h === "localhost" || h.endsWith(".localhost") || /^127\./.test(h) || h === "::1";
}

/** "http://192.168.1.50:3000" (the port is left off when it is 80). */
function lanUrl(port, interfaces) {
  const ip = lanAddresses(interfaces)[0];
  if (!ip) return "";
  return `http://${ip}${Number(port) === 80 || !port ? "" : ":" + port}`;
}

module.exports = { lanAddresses, lanUrl, isLoopbackHost, isPrivate };
