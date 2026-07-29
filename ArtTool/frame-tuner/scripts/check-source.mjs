import {spawnSync} from "node:child_process";
import {existsSync, readdirSync} from "node:fs";
import path from "node:path";

function filesUnder(root) {
  return readdirSync(root, {withFileTypes: true}).flatMap((entry) => {
    const target = path.join(root, entry.name);
    return entry.isDirectory() ? filesUnder(target) : [target];
  });
}

const roots = ["src", "tests", "scripts"].filter(existsSync);
const files = roots.flatMap(filesUnder).filter((file) => /\.(?:js|mjs)$/.test(file));
for (const file of files) {
  const result = spawnSync(process.execPath, ["--check", file], {stdio: "inherit"});
  if (result.status !== 0) process.exit(result.status || 1);
}
