"use strict";

// Removes a test's data folder. The hub finishes some writes just after it answers (the activity
// log, for one), so a file can appear while the folder is being removed; try again until it is gone.
const fs = require("fs");

async function removeDir(dir) {
  for (let attempt = 0; ; attempt++) {
    try {
      fs.rmSync(dir, { recursive: true, force: true });
      return;
    } catch (e) {
      if (attempt >= 40 || !["ENOTEMPTY", "EBUSY", "EPERM"].includes(e.code)) throw e;
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
  }
}

module.exports = { removeDir };
