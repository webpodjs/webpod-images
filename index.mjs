#!/usr/bin/env node
// Writes <assets>/images.json, the release's index, and checks it is consistent: every image's boot snapshot must be
// bound to the engine of webpod's release of the same version (webpod's docs/design/snapshot.md §2), or a first boot
// would fall back to a cold one. Usage: index.mjs <assets dir> <version> <engine-manifest.json>
import { execFileSync } from "node:child_process";
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [dir, version, manifestFile] = process.argv.slice(2);
if (!dir || !version || !manifestFile) {
  console.error("usage: index.mjs <assets dir> <version> <engine-manifest.json>");
  process.exit(2);
}
// One file out of a .tar.zst asset.
const member = (asset, file) => execFileSync("sh", ["-c", 'zstd -q -dc "$0" | tar -xO "$1"', join(dir, asset), file], { maxBuffer: 1 << 26 }).toString();
const manifest = JSON.parse(readFileSync(manifestFile, "utf8"));
const build = typeof manifest.build === "string" ? manifest.build : `${manifest.build.commit}+${manifest.build.wasm}`;
const engineId = `${manifest.engine ?? "qemu-wasm"}@${build}`;
// Only this version's files: an OUT directory reused for another version keeps its old assets.
const assets = readdirSync(dir).filter((a) => a.endsWith(`-${version}.tar.zst`) || a.endsWith(`-${version}.bin`));
const images = {};
const problems = [];
for (const a of assets.filter((a) => a.startsWith("webpod-image-"))) {
  const name = a.slice("webpod-image-".length, -`-${version}.tar.zst`.length);
  const image = JSON.parse(member(a, "./build.json"));
  let boot = null;
  try {
    boot = JSON.parse(member(a, "./boot/boot.json"));
  } catch {
    // no boot snapshot
  }
  images[name] = { asset: a, source: image.source, rootSize: image.rootSize, bootSnapshot: boot ? { memory: boot.boot.memory, engine: boot.binding.engine, image: boot.binding.image } : null };
  if (boot && boot.binding.engine !== engineId) problems.push(`${name}: boot snapshot bound to ${boot.binding.engine}, engine is ${engineId}`);
}
// npm's tree for host processes (host-exec's test/npm-tree.mjs format): its npm version.
const treeAsset = assets.find((a) => a === `webpod-npm-tree-${version}.bin`);
let npmTree = null;
if (treeAsset) {
  const b = readFileSync(join(dir, treeAsset));
  for (let o = 0; o < b.length; ) {
    const pl = b.readUInt32LE(o), path = b.toString("utf8", o + 4, o + 4 + pl), dl = b.readUInt32LE(o + 8 + pl), at = o + 12 + pl;
    if (path === "/usr/local/lib/node_modules/npm/package.json") npmTree = { asset: treeAsset, npm: JSON.parse(b.toString("utf8", at, at + dl)).version };
    o = at + dl;
  }
  if (!npmTree) problems.push(`${treeAsset}: no /usr/local/lib/node_modules/npm/package.json`);
}
const index = { version, engine: { asset: `webpod-engine-qemu-wasm-${version}.tar.zst`, release: `https://github.com/webpodjs/webpod/releases/tag/v${version}`, id: engineId }, images, npmTree };
writeFileSync(join(dir, "images.json"), JSON.stringify(index, null, 2) + "\n");
console.log(JSON.stringify(index, null, 2));
if (problems.length) {
  console.error(problems.join("\n"));
  process.exit(1);
}
