# webpod-images

The built-in images of [webpod](https://github.com/webpodjs/webpod): their definitions, their build, and their
releases. Paths in this document that are not in this repository (`docs/`, `packages/`, `crates/`, `scripts/`)
are webpod's.

| Name | Source | Contents |
|---|---|---|
| `base` | `alpine:3.24` | busybox, apk, musl (the Alpine of `node` and `python`) |
| `node` | `node:24-alpine3.24` | Node.js 24 LTS, npm, npx, yarn 1, `pnpm`/`pnpx` via corepack (downloaded on first use); bash, git, ripgrep |
| `node-fast` | `node:24-alpine3.24` | `node` with host mode (experimental): node runs in the page when the pod has `hostExec` |
| `python` | `python:3.12-alpine` | Python 3.12, pip, venv |

Each `<name>/source` pins an OCI image by digest; an optional `<name>/add/` tree is layered on
top (root-owned), e.g. the `pnpm`/`pnpx` corepack shims in `node` and `node-fast`, and their `yarn` and
`yarnpkg`: links to yarn 1's `bin/yarn.js` (`/opt/yarn-v1.22.22`), as npm and corepack link a package manager's
bin, where the node image links `yarn` to yarn's sh launcher, five forks in the guest before its node starts (the link names the image's `YARN_VERSION`: a new digest may need another, and `release.sh`
fails when it leads nowhere), and `/usr/local/etc/yarnrc`: yarn 1's own settings, no check of its latest version
on a terminal (it threw, yarnpkg.com sending no CORS headers; not `YARN_DISABLE_SELF_UPDATE_CHECK` in `env`,
which yarn 2 and later, a project's `yarnPath`, fail on). Optional files
beside it: `<name>/env` (`KEY=VALUE` lines over the image's environment, `webpod-build build --env`:
`node` and `node-fast` put wpm's `/root/.webpod/bin` and `bin-low` in `PATH`, and their
`add/etc/profile.d/webpod.sh` in a login shell's, which `/etc/profile` sets anew), `<name>/wpm`
(the image carries wpm at `/usr/local/lib/node_modules/@webpodjs/wpm`: `WPM`, by default webpod's
`packages/host-exec/dist/wpm`, built first with `npm run build -w @webpodjs/host-exec`; a release takes its host-exec
package's)
, `<name>/tools` (tool packages its pods get launchers for, build.json `tools`; `docs/host-exec.md`,
"Tools (wpm)") and `<name>/apk` (Alpine packages added to the image, below). Build with:

```sh
sh build.sh # all, into dist/images/<name>/
sh build.sh base # one
ENGINE=/path/to/engine-dist sh build.sh # with boot snapshots (<name>/boot/)
```

webpod-build (`crates/webpod-build`) is built from a webpodjs/webpod checkout, `WEBPOD` (default `../webpod`), or
`WEBPOD_BUILD` names a binary. Needs Rust, `mkfs.erofs` (erofs-utils >= 1.7) and network access to Docker Hub.

`<name>/apk` names Alpine packages, one per line, that build.sh adds as the image's own apk would (its `/sbin/apk`,
run on the build host through the image's musl, on the image's package database and repositories, without scripts:
bash's `add-shell` is done by build.sh, a package with other scripts fails the build): their files, `/lib/apk/db` and
`/etc/apk/world` are a layer under `<name>/add/`, so that `apk` in the guest knows them (`apk del`, `apk upgrade`).
`node` and `node-fast` have bash, git and ripgrep (about 18 MiB of root disk, 8.4 MB more `.wpz`; their boot snapshots
do not change: nothing reads them before the snapshot): the guest's `/bin/sh` stays busybox ash. What they add,
dependencies too, is `<name>/apk.lock` (`name=version` lines): a build that resolves anything else fails, as Alpine's
repositories keep only the latest version of a package. Bump deliberately: `APK_LOCK=update sh build.sh <name>`
rewrites it. It needs Alpine's mirror and an x86_64 Linux build host. A wpm tool package of the same command (`wpm
install git`) comes first on `PATH` (`/root/.webpod/bin`), as before; without one, `git` and `rg` are the guest's
programs now (with `hostExec`, a host process's `git` child runs in the guest, and before the guest is up it waits for
it: build.json `guestPath` lists them).

With `ENGINE`, each image also gets a boot snapshot for that engine build (`webpod-build snapshot`,
`docs/design/snapshot.md` section 4; needs `qemu-system-x86_64` 8.2 and node): a pod of the image
resumes it instead of booting Linux (`@webpodjs/vite-plugin` serves it with the image). From 0.5 it
is taken while the engine's initramfs holds, before the pod's data disk: a pod's first boot takes
the snapshot's data disk, its later ones keep their own, which must have the snapshot's size
(bootPod's 2 GiB, `webpod-build snapshot`'s `--data`), once the snapshot is in the pod's storage.
It matches only that engine build and bootPod's default machine: make it again with each engine.
`<name>/warmup` (node: `node -e 0`) is run in the image before the snapshot (by the initramfs, in a
throwaway overlay of its root disk: no network, no `/workspace`), and the page cache it fills is
kept: node's first start after a resume then takes 6 s instead of 11 (Chromium, it reads about
50 MB through the root disk otherwise), for 17 MB more snapshot RAM to download (26 MB packed
instead of 9) and about 2.5 s more until the pod is ready.

`<name>/boot-variants` lists guest RAMs (MiB, one per line) of more boot snapshots of the image, each in
`<name>/boot-<ram>m/` and otherwise made as `boot/` (the same data disk, devices, warmup): `node` and `node-fast`
have `384`, for phones and tablets, where the guest's 1 GiB is most of what a page may use; the SDK takes the
least one there when the app passes them all (`bootSnapshot: [".../boot/", ".../boot-384m/"]`; the Vite plugin's
`bootPod` does). Each is a snapshot of its own, bound like `boot/`, about 25–30 MB more per image.

In `node`, `node` is a wrapper (`add/usr/local/sbin/node`, first in the image's `PATH`) that starts
`/usr/local/bin/node` with V8's tiers set for an emulated CPU: `--no-maglev --no-sparkplug
--invocation-count-for-turbofan=30000 --invocation-count-for-osr=8000`, so that the guest's JIT
translates far less code (`npm install` about 0.8x, vite HMR
6.8 → 1.6 s, CPU-bound code unchanged). npm, npx and scripts reach it through `PATH`. The flags
are on node's command line, and a preload (`add/usr/libexec/webpod/node-flags.cjs`) takes them out of
`process.execArgv`: tools pass execArgv on in their children's `NODE_OPTIONS` (`next build`'s workers,
`next dev`'s server), where node refuses V8 flags (exit 9). `process.execArgv` keeps the preload, and
a child of `process.execPath` that preloads it (`fork()` passes execArgv on, or such a `NODE_OPTIONS`)
gets the flags from it (`v8.setFlagsFromString`, once node has started). `WEBPOD_NODE_FLAGS` replaces
the flags, set and empty it turns them off (`pod.spawn("node", args, { env: { WEBPOD_NODE_FLAGS: "" } })`).

`node-fast` is `node` (the same digest) with host mode (
§1.1, §2.6): `node` started anywhere in the guest (a terminal, an npm script, a `#!/usr/bin/env node`
bin) runs in the page as a host node process when the pod has `hostExec: { node: true }`, and in
the guest otherwise. With a default pod it behaves as `node`.

| Path | What |
|---|---|
| `/usr/local/sbin/node` | the node shim: a symlink to the agent (`/.webpod/bin/webpod-agent`, its `node` entry, docs/agent-protocol.md "Host mode"), first in `PATH` where `node` has wrapper |
| `/usr/libexec/webpod/node` | the guest's node, which the shim runs for what stays in the guest (`WEBPOD_NODE=guest`, fallbacks, no host): wrapper, with the same flags, preload and `WEBPOD_NODE_FLAGS` |
| `/usr/local/bin/node` | the binary, where it is in `node`: `process.execPath` of the guest's node, so its `fork()` stays there |
| `/usr/local/bin/yarn`, `yarnpkg` | yarn 1's `bin/yarn.js`, as in `node`: the guest's `yarn` is a node script the shim hands to the host, which runs it from the read-only tree |
| `/etc/webpod/host-exec.json` | the image's fallback table (`{ "guest": [pattern] }`, also for the node children of host processes, `npx vitest`, `npm test`): `**/.next/build/chunks/**` and `**/.next/dev/build/chunks/**` (the node workers a guest next's turbopack starts from `PATH` for its loaders, `pool_entry-*.js` there for `next build` and `next dev`: with `WEBPOD_NODE=guest` they stay in the guest by it, but not when a table sent next there, the project's or the one learned after a fallback; the rest of `.next`, a standalone build's `server.js` too, runs on the host) and `**/node-gyp/**` (native builds). next (with `--webpack` and SWC's wasm build: `docs/host-exec.md`, "Package adjustments"), vitest (both pools: `fork()`'s IPC, and `worker_threads`), jest (its test files in `vm` contexts), nx (the wasm32-wasi build in its own package, with two fixes: `docs/host-exec.md`, "Native addons"), gatsby (lmdb and sharp 0.32 on bindings of host mode's: `docs/host-exec.md`, "Native addons"), pnpm and yarn (a writable `$HOME` and `/tmp`; pnpm's worker pool), oxlint and oxfmt (our wasm32-wasi builds of their bindings, webpod-tools' `scripts/oxc-wasip1`) run on the host |

`node-fast/shares` declares the host shares `webpod-home` and `webpod-tmp` (`webpod-build build --share`,
build.json `shares`): host processes' `$HOME` and `/tmp`, 9P shares of the FS Worker that the SDK mounts at `/root`
and `/tmp` in the guest and in host processes when the pod has `hostExec` (packages/fs-worker/README.md "Host
shares"). Their devices are attached either way, so the boot snapshot (made with them in its device table) resumes
with `hostExec` on and off; without `hostExec` the guest's `/root` (data disk) and `/tmp` (tmpfs) are as in `node`.
With it, `/root` is the share: the image's own `/root` is empty in `node:24-alpine3.24`, and what a pod wrote to its
`/root` without `hostExec` stays on its data disk, hidden while the share is mounted. The guest's `/tmp` is then
the share too (in memory, 512 MiB at most), slower than tmpfs for programs that make many temporary files.

It declares `webpod-trees` too (webpod 0.5 on; webpod's docs/design/agent-protocol.md "Read-only trees in the guest"):
the read-only trees host processes see at `/` (`hostExec.tree` but npm's, `pod.hostExec.addTree`'s: an IDE's server
package), which the FS Worker serves to the guest and the SDK binds at their roots once it has a tree there, so that a
process that falls back to the guest finds the same files. Its device is attached whatever the pod does, as the host
shares', and nothing mounts it until a tree comes. An SDK before 0.5 does not know the share: its FS Worker refuses
the image's `init` ("unknown share").

And `webpod-tools` (webpod 0.6 on; webpod's docs/design/tool-store.md): the origin's store of wpm's tool packages,
which the FS Worker keeps once for every pod (OPFS `webpod-tools/`) and the SDK mounts at `/run/webpod/tools` in the
guest and in host processes with `hostExec`; wpm links a pod's `$HOME/.webpod/pkgs/<name>@<version>` there. Its
device is attached either way, as the host shares'. An SDK before 0.6 does not know the share: its FS Worker refuses
the image's `init` ("unknown share").

The binary stays at `/usr/local/bin/node` rather than moving to `/usr/libexec/webpod/node` because an
`add/` tree can only add paths, and in `node` too it is `PATH`'s second `node` behind the wrapper: a
script that names `/usr/local/bin/node` itself runs the guest's node in both images.

`webpod-build build` (`crates/webpod-build`) pulls the image, merges its layers (whiteouts,
opaque directories, hard links), adds the webpod conventions and makes the EROFS root disk:

| Path in the image | Purpose |
|---|---|
| `/.webpod/` (empty) | mount point for the initramfs' tmpfs with `webpod-agent` and busybox |
| `/etc/webpod/image.json` | OCI config for the agent: `{ env, workingDir, user, entrypoint, cmd }` |
| `/usr/local/share/ca-certificates/` | anchor directory for the pod CA (agent) |

Output per image: `root.erofs` (whole 4 KiB blocks), `root.erofs.wpim` (chunk manifest for lazy
loading, see `docs/storage.md`), `root.erofs.wpz` (the same chunks deflate-compressed for
transport, about a third of the size), `image.json`, `build.json` (digest, sizes, tool versions; with webpod-build
0.4.2 on, `guestPath`: each directory of the image's `PATH` and the names in it, about 3 KB for node, which the SDK
routes a tool's command with before the guest is up: webpod's docs/host-exec.md, "Before the guest is up").
Builds are reproducible: `SOURCE_DATE_EPOCH` defaults to the image's `created` time and the
filesystem UUID derives from the config digest. Host `root.erofs`, `root.erofs.wpim` and
`root.erofs.wpz` together on any static server with Range support and CORS (the FS Worker reads
the `.wpz` when it is there).

## Branches

They follow webpod's lines (webpod's `docs/contributing/release.md`, "Branches"):

| Branch | Images of | CI builds with webpod's | Tags |
|---|---|---|---|
| `main` | webpod's next minor release (0.5 now) | `develop` | `vX.Y.Z` of that line, from `main` |
| `release/X.Y` | an older line, once `main` has moved on (`release/0.4`, cut at `v0.4.4`) | `release/X.Y` | the line's patch releases, `vX.Y.Z` from `release/X.Y` |

CI's `workflow_dispatch` takes another webpod ref (`webpod`), and with `snapshots` (or on a pull request labeled
`snapshots`) builds every image's boot snapshots too, for the engine of webpod's last successful Engine run on that branch (its `webpod-engine-qemu-wasm`
artifact; the `boot.json`s are this run's artifact `boot-json`): a check of a webpod change before its release. A
change for both lines goes into `main` first and is cherry-picked onto `release/X.Y`. A tag's `release.yml` checks out webpod's tag of the same version.

## Releases

The images of webpod `vX.Y.Z` are this repository's release `vX.Y.Z`, built for webpodjs/webpod's release
`vX.Y.Z`: their boot snapshots are bound to its engine (`docs/design/snapshot.md` §2), so webpod's release comes
first. `release.sh <version> [OUT]` builds the assets:

| Asset | What |
|---|---|
| `webpod-image-<name>-<version>.tar.zst` | the image with its boot snapshot (`boot/`, and its variants `boot-<ram>m/`; the raw RAM and data images left out, pods read their `.wpz`) |
| `webpod-image-<name>-<version>--<path>` | each file of the image as an asset of its own, its path's slashes as `--` (`lib.sh`): webpodexec.top serves the versions it keeps out of R2 from them (webpodjs/webpod-exec's README, "Images in R2") |
| `webpod-npm-tree-<version>.bin` | npm's read-only tree for host processes (`hostExec.tree`): the node image's npm, corepack, wpm and yarn 1 |
| `images.json` | the index: the engine build, each image's source, size and boot snapshot binding, its variants' (`bootVariants`) too (fails if one is bound to another engine, or a variant to another image), and its `guestPath` (build.json's: `hostExec.guestPath` for an app that boots it without the Vite plugin; a release built with webpod-build before 0.4.2 has none, and says so) |
| `SHA256SUMS` | |

`.github/workflows/release.yml` runs on the tag `vX.Y.Z` (pushed after webpod's release `vX.Y.Z` is out): it checks
out webpod's tag (webpod-build, host-exec's `test/npm-tree.mjs` and `scripts/npm-patches.mjs`), downloads webpod's
release (the engine; wpm and `node-version.json` from `webpodjs-host-exec-<version>.tgz`), runs `release.sh`, then
webpod's `scripts/release/smoke.sh` against the two releases (the quick start: a Vite + React app boots the node pod
from its boot snapshot in headless Chromium), and makes the release. `workflow_dispatch` builds and tests the same
without a release. Locally:

```sh
gh release download v0.4.0 --repo webpodjs/webpod -D /tmp/webpod-0.4.0
mkdir -p /tmp/engine /tmp/host-exec
zstd -dc /tmp/webpod-0.4.0/webpod-engine-qemu-wasm-0.4.0.tar.zst | tar -x -C /tmp/engine
tar -xzf /tmp/webpod-0.4.0/webpodjs-host-exec-0.4.0.tgz -C /tmp/host-exec
ENGINE_DIST=/tmp/engine WEBPOD=../webpod WPM=/tmp/host-exec/package/dist/wpm sh release.sh 0.4.0 /tmp/images-0.4.0
```

(`WEBPOD` checked out at `v0.4.0`; needs Rust, node 22, erofs-utils >= 1.7, qemu-system-x86_64 8.2, zstd.)

A release made before the file assets (up to 0.3.4; up to 0.3.2 webpodjs/webpod's) gets them with `files.sh <version> [--upload]`: it downloads the release's `SHA256SUMS` and image packages, checks them, writes the files into `dist/files/<version>` with a `SHA256SUMS` that keeps the release's lines as they are and adds the new assets' after them, and uploads both with `gh release upload` (`--upload`, with a token that can write the release; else it prints the commands). `--repo` names another release's repository, `--only <name>` some of the images.

`node/source` and `node-fast/source` name the node of `@webpodjs/host-exec`'s Node lib: `check-sources.mjs` fails
when they are not the image its `node-version.json` pins. Bump them together, with webpod's
`packages/host-exec/node-version.json` (`packages/host-exec/README.md`).

Consumers: webpodjs/webpod-exec (webpodexec.top: every image of a version, and npm's tree), webpodjs/webpod-examples
(the examples' `npm run fetch`, webpod.top: `node` and `node-fast`), webpod's `docs/quickstart.md`. Up to 0.3.2 the
images were assets of webpodjs/webpod's releases.

## License

The definitions and scripts are Apache-2.0 (LICENSE). Each image's software is under its own licenses (Alpine, Node.js,
Python and their packages).
