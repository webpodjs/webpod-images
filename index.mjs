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
  // Its variants of other guest RAMs (boot-<ram>m/): the same image and engine, another memory.
  const variants = execFileSync("sh", ["-c", 'zstd -q -dc "$0" | tar -t', join(dir, a)], { maxBuffer: 1 << 26 })
    .toString()
    .split("\n")
    .map((f) => /^\.\/(boot-[^/]+)\/boot\.json$/.exec(f)?.[1])
    .filter(Boolean)
    .sort()
    .map((path) => ({ path: `${path}/`, boot: JSON.parse(member(a, `./${path}/boot.json`)) }));
  const entry = (b) => ({ memory: b.boot.memory, engine: b.binding.engine, image: b.binding.image });
  images[name] = {
    asset: a,
    source: image.source,
    rootSize: image.rootSize,
    bootSnapshot: boot ? entry(boot) : null,
    ...(variants.length ? { bootVariants: variants.map((v) => ({ path: v.path, ...entry(v.boot) })) } : {}),
    // What its PATH directories hold (webpod-build 0.4.2 on): hostExec.guestPath, a tool's route before the guest is up.
    ...(image.guestPath ? { guestPath: image.guestPath } : {}),
  };
  if (!image.guestPath) console.error(`${name}: no guestPath in its build.json (webpod-build before 0.4.2): a pod routes a tool's command spawned before the guest is up to the guest`);
  for (const [what, b] of [["boot snapshot", boot], ...variants.map((v) => [`boot snapshot ${v.path}`, v.boot])]) {
    if (b && b.binding.engine !== engineId) problems.push(`${name}: ${what} bound to ${b.binding.engine}, engine is ${engineId}`);
    if (b && boot && b !== boot && b.binding.image !== boot.binding.image) problems.push(`${name}: ${what} of another image than boot/'s`);
  }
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
