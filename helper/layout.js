"use strict";

const path = require("node:path");

function layout(codeHome, snapHome) {
  if (snapHome !== undefined && (!snapHome || !path.isAbsolute(snapHome))) {
    throw new Error("SNAP_HOME must be an absolute directory path.");
  }
  const home = snapHome === undefined ? codeHome : path.normalize(snapHome);
  return { home, data: path.join(home, "data"), managed: snapHome !== undefined };
}

module.exports = { layout };
