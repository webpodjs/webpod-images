#!/usr/bin/env node
// check-sources.mjs <node-version.json>: node's and node-fast's source must be the image @webpodjs/host-exec's
// node-version.json pins (host-exec's Node lib, node-ref/bindings.json and its guest-abi.js and guest-files.js are of
// that node). Bump them together: node/source, node-fast/source, and webpod's packages/host-exec/node-version.json.
import { readFileSync } from "node:fs";

const [file] = process.argv.slice(2);
if (!file) {
  console.error("usage: check-sources.mjs <node-version.json>");
  process.exit(2);
}
const pin = JSON.parse(readFileSync(file, "utf8"));
const problems = [];
for (const name of ["node", "node-fast"]) {
  const image = readFileSync(new URL(`./${name}/source`, import.meta.url), "utf8").split("\n").map((l) => l.trim()).find((l) => l && !l.startsWith("#"));
  if (image !== pin.image) problems.push(`${name}/source is ${image}, ${file} pins ${pin.image} (node v${pin.version}): bump them together`);
}
if (problems.length) {
  console.error(problems.join("\n"));
  process.exit(1);
}
