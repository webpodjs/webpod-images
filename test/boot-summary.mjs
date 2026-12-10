// The boot snapshots under dist/images, one Markdown table row each (CI's summary of a build with snapshots).
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

const root = process.argv[2] ?? "dist/images";
const rows = [];
for (const image of readdirSync(root).sort()) {
  if (!existsSync(join(root, image, "build.json"))) continue;
  for (const dir of readdirSync(join(root, image)).filter((d) => d.startsWith("boot")).sort()) {
    const file = join(root, image, dir, "boot.json");
    if (!existsSync(file)) continue;
    const b = JSON.parse(readFileSync(file, "utf8"));
    const hot = b.ram.hot ?? {};
    const mb = (n) => `${((n ?? 0) / 1e6).toFixed(1)} MB`;
    const s = (ms) => (ms === undefined ? "" : `${(ms / 1000).toFixed(1)} s`);
    rows.push(`| ${image}/${dir}/ | ${b.point ?? "agent up"} | ${b.boot.memory} | ${mb(b.ram.packedBytes)} | ${hot.chunks ?? 0} (${mb(hot.packedBytes)}) | ${b.data.size / 2 ** 20} MiB | ${s(b.timing.holdMs ?? b.timing.agentReadyMs)} | ${s(b.timing.nativeResumeCheckMs)} |`);
  }
}
const engine = rows.length ? JSON.parse(readFileSync(join(root, readdirSync(root).find((i) => existsSync(join(root, i, "boot/boot.json"))), "boot/boot.json"), "utf8")).binding.engine : "none";
console.log([`Boot snapshots for \`${engine}\`:`, "", "| snapshot | point | RAM | RAM pack | first touched | data disk | held | check |", "|---|---|---|---|---|---|---|---|", ...rows].join("\n"));
