# libc6-uname-fix for Tiny Container

[English](README.md) | [简体中文](README_CN.md)

Fixes **`apt upgrade` failing inside a [Tiny Container](https://github.com/Cateners/tiny_container) proot container**,
where libc6 cannot be upgraded, `libc6-dev` ends up with an unmet dependency, and the whole update chain fails.

> Tested on: Debian 13 (trixie) arm64 containers
> Packages built here: `2.41-12+deb13u6` (current) and `2.41-12+deb13u5` (previous point release)
> Related issue: [Cateners/tiny_container#616](https://github.com/Cateners/tiny_container/issues/616)

---

## Quick fix

Copy the package that matches your repository version into the container — normally the current one,
`libc6_2.41-12+deb13u6_arm64-unamefix.deb` — then:

```sh
cd ~
sudo -E env DEBIAN_FRONTEND=noninteractive dpkg -i libc6_2.41-12+deb13u6_arm64-unamefix.deb
sudo apt update
sudo -E env DEBIAN_FRONTEND=noninteractive apt -f install -y
sudo -E env DEBIAN_FRONTEND=noninteractive apt full-upgrade -y
sudo apt autoremove -y
```

Check which version your container wants first:

```sh
apt-cache policy libc6 libc6-dev
```

| Repository offers | Use |
| --- | --- |
| `2.41-12+deb13u6` | `libc6_2.41-12+deb13u6_arm64-unamefix.deb` |
| `2.41-12+deb13u5` | `libc6_2.41-12+deb13u5_arm64-unamefix.deb` |

Verify:

```sh
dpkg -l libc6 libc6-dev | tail -3     # should show the same version for both
apt list --upgradable                 # should be empty
```

> **The newest package is always available as `libc6.deb` in the
> [Releases](https://github.com/Cateners/tiny_container/releases) of this repository
> (or in the Releases tab of your fork)** — see [Automation](#automation) below.

---

## 1. Symptom

After running `sudo apt update && sudo apt full-upgrade` inside the container:

```
dpkg: dependency problems prevent configuration of libc6-dev:arm64:
 libc6-dev:arm64 depends on libc6 (= 2.41-12+deb13u5); however:
  installed version of libc6:arm64 is 2.41-12+deb13u4.
```

In an earlier upgrade attempt the real error came from libc6's own `preinst`:

```
/var/lib/dpkg/tmp.ci/preinst: 8: arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
```

So libc6 stays at `deb13u4`, while `libc6-dev` requires `libc6 (= 2.41-12+deb13u5)`. Because of that,
`libc6-dev` remains unpacked-but-unconfigured and every subsequent `apt` command fails with the same
dependency error — which looks like "the repository update is broken".

## 2. Root cause

**This has nothing to do with the Debian repository or with Debian 13.7 compatibility.
The container's `uname -r` output is not a valid kernel release string.**

Tiny Container runs the container through proot, and inside the container `uname -r` returns a whole
string instead of just a version:

```
Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC Fri, 10 Oct 2025 00:00:00 +0000 aarch64 localdomain -1
```

A real kernel release here should be just `6.17.0-PRoot-Distro`.

Debian 13's libc6 (`2.41-12+deb13u5` and newer, including `deb13u6`) performs a kernel version check
in its `preinst` (lines 7–12 of the original file):

```sh
kernel_compare_versions () {
    verA=$(($(echo "$1" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
    verB=$(($(echo "$3" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
    test $verA -$2 $verB
}
```

`sed` rewrites the `6.17` inside that string into `6 * 100 + 17`, but the leading `Linux localhost `
stays in place. The whole thing is then evaluated by `$(())`, so the shell reports
`arithmetic expression: expecting EOF`, `set -e` makes `preinst` exit non-zero, and **the libc6
upgrade is aborted**.

## 3. What this repository does

It repackages the **official Debian trixie libc6 arm64** (`2.41-12+deb13u6`, plus `deb13u5` for
containers still on the previous point release), changing **only the `kernel_compare_versions`
function inside `preinst`**:

```sh
kernel_compare_versions () {
    # patched by libc6-uname-fix: proot / PRoot-Distro containers report a
    # non-numeric "uname -r" string (e.g. "Linux localhost 6.17.0-PRoot-Distro
    # #1 SMP PREEMPT_DYNAMIC ..."), which used to abort the whole libc6 upgrade
    # with "arithmetic expression: expecting EOF". Extract the first numeric
    # major.minor pair instead, and fall back to 0.0 when the string contains
    # no version at all. The kernel version check itself is preserved.
    verA=$(echo "$1" | grep -oE '[0-9]+\.[0-9]+' | head -n 1)
    verB=$(echo "$3" | grep -oE '[0-9]+\.[0-9]+' | head -n 1)
    [ -n "$verA" ] || verA=0.0
    [ -n "$verB" ] || verB=0.0
    verA=$((${verA%%.*} * 100 + ${verA#*.}))
    verB=$((${verB%%.*} * 100 + ${verB#*.}))

    test $verA -$2 $verB
}
```

Key points:

* **The kernel version check itself is preserved.** A genuinely ancient kernel (< 3.2) is still
  rejected, exactly like upstream does — it just no longer explodes on proot's odd string.
* **The upstream version number is unchanged**, so the repository's matching `libc6-dev` dependency
  resolves normally.
* **`data.tar.xz` is byte-for-byte identical to the official package** (same SHA256). The extracted
  tree has 299 identical files and the in-package `md5sums` still verifies — in other words, this
  package differs from the official one by exactly that one shell function.

### Difference from the existing patch in the issue

The patched package posted by NanFa-coder in
[#616](https://github.com/Cateners/tiny_container/issues/616) **deletes the whole `preinst`**,
and it is based on the older `2.41-12+deb13u4`. That is why the issue reports:

> After I did the "sudo apt update && sudo apt upgrade" it seems the libc6-dev needs the newer version than the one that you patched.

— the patched package carries the old version, so after `apt upgrade` `libc6-dev` demands an even
newer libc6 and gets stuck again.

This repository does it differently: keep the official version and fix only that one
parsing function, so a single install lets `apt upgrade` pull `libc6-dev` and the rest along.

## 4. Permanent fix (recommended in addition)

Edit the `--kernel-release` passed to proot in the container's `/.tiny.yaml` so that `uname -r`
returns a clean value.

The file lives at the container root, and the same fragment appears in both `boot_command`
and `export_command`:

```
--kernel-release="Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC Fri, 10 Oct 2025 00:00:00 +0000 aarch64 localdomain -1"
```

Change it to:

```
--kernel-release="6.17.0-PRoot-Distro"
```

One-liner inside the container (backup first):

```sh
sudo cp /.tiny.yaml /.tiny.yaml.bak
sudo sed -i 's/--kernel-release="[^"]*"/--kernel-release="6.17.0-PRoot-Distro"/g' /.tiny.yaml
grep -n 'kernel-release' /.tiny.yaml
```

**You must restart the container afterwards** for this to take effect. After the restart:

```sh
uname -r        # should print only 6.17.0-PRoot-Distro
```

From then on official libc6 packages install without any patch, and this also fixes
[#615](https://github.com/Cateners/tiny_container/issues/615), where programs such as Chrome
fail because of the malformed `uname` string.

> Note: `/.tiny.yaml` belongs to the container rootfs and may be overwritten when the bootstrap
> is reinstalled or upgraded, so it has to be re-applied in that case. The patched `.deb` in this
> repository is unaffected by that.

## 5. Automation

**A new libc6 upstream does not require any manual work.** Everything below is automatic:

### 5.1 One command to rebuild

`tools/build_deb.sh` is self-contained — no manually prepared files, no hardcoded download folder:

```sh
bash tools/build_deb.sh                      # auto-detect the newest trixie libc6 arm64 and build it
bash tools/build_deb.sh 2.41-12+deb13u5      # build a specific version
bash tools/build_deb.sh --check              # is a newer upstream version available?
```

It will:

1. scan the Debian main pool **and** the `debian-security` pool (point releases such as `deb13u6`
   are published through the security archive, not the main one) for the newest
   `libc6_2.41-12+deb13u*_arm64.deb`;
2. download it into `build/` if it is not cached yet;
3. unpack it, apply `tools/patch_preinst.py` to `preinst`, and repack **only** `control.tar.xz`;
4. re-assemble the `.deb` with the untouched upstream `data.tar.xz`;
5. verify the result.

### 5.2 The patch survives upstream changes

`tools/patch_preinst.py` is layered, so a rewritten upstream `preinst` does not break the build:

| Layer | What it does |
| --- | --- |
| A | replaces the whole `kernel_compare_versions` function block, matched by name |
| B | fallback: rewrites the `verA=` / `verB=` arithmetic lines in place |
| C | if the file is already patched, does nothing (the build is idempotent) |
| D | otherwise it fails loudly and dumps the file for inspection — it never ships a silently broken package |

### 5.3 Every build is verified before it is published

The build ends with a live test: both the official and the patched `preinst` are executed against a
fake proot `uname -r`. The official one **must fail** (that is the bug) and the patched one **must
pass** (that is the fix). On top of that:

* `data.tar.xz` SHA256 must be identical to upstream;
* the file list and the fully extracted tree must be identical;
* the in-package `md5sums` must verify;
* two consecutive builds must produce the same SHA256 (reproducible build).

### 5.4 Scheduled CI keeps the Releases up to date

`.github/workflows/build-libc6.yml` runs every day (and on manual dispatch). It rebuilds the newest
upstream package, verifies it, publishes a GitHub Release named `v<version>` whose asset is always
named **`libc6.deb`**, and commits the refreshed artifacts back to the repository (including
`LATEST.md` and `SHA256SUMS`).

The workflow also runs `tools/selftest_patch.sh`, so the patch layers are re-validated on every run.

> The GitHub runner is a **non-root** user, so the build script never calls `chown` — the archive
> ownership is set by `tar --owner=0 --group=0`, which needs no privileges. The whole workflow has
> been reproduced locally as an unprivileged user (`uid=1001`), producing exactly the same
> package SHA256 as the one committed in this repository.

So the flow for a user is always the same, whatever version Debian shipped last week:

```sh
sudo -E env DEBIAN_FRONTEND=noninteractive dpkg -i ./libc6.deb
```

## 6. Verification log

| Check | Result |
| --- | --- |
| Official `preinst` + fake proot `uname -r` | Reproduces `expecting EOF: "Linux localhost 6 * 100 + 17"`, exit=2 (upgrade aborted) |
| Patched `preinst` + same fake `uname -r` | exit=0, upgrade proceeds |
| Patched comparison against `4.14.190` / `2.6.32` / `3.2` | Same behaviour as upstream (kernels < 3.2 are still rejected) |
| Patched comparison against a string with no version at all | Treated as 0.0 and rejected (conservative) |
| `data.tar.xz` vs upstream | SHA256 identical |
| `dpkg-deb -x` tree comparison | All 299 files identical |
| In-package `md5sums` self-check | All pass |
| `dpkg -I` / `dpkg -c` (dpkg's own parser) | OK — new format 2.0, arm64 |
| Two consecutive builds | Identical SHA256 (reproducible build) |
| Patch script self-test (`tools/selftest_patch.sh`) | Layers A/B/C/D behave as documented |
| Full build as an **unprivileged** user (same as the CI runner) | Passes, produces the same SHA256 as the committed package |

SHA256 of the patched packages (also in [SHA256SUMS](SHA256SUMS)):

```
3d8cafcc793fa2096911c724524842700a99a17327b591f95364793ed0a23395  libc6_2.41-12+deb13u6_arm64-unamefix.deb
f06417246da1ab7db37322a7d213e138982ec2be56b4028273551b0cd5a29eff  libc6_2.41-12+deb13u5_arm64-unamefix.deb
```

Upstream packages (for comparison):

```
ebcfd639bfc151e63d4826ea573aebc2a1cda2e0558b544fe712ea0fbd58ac30  libc6_2.41-12+deb13u6_arm64.deb
0966fc3da1a26cc57647c68b5736f791b6e7eb498173a7993f63b6c89b4ed4f5  libc6_2.41-12+deb13u5_arm64.deb
```

`data.tar.xz` of the upstream `deb13u6` package (unchanged in the patched build):

```
72f11dad24991da6ab542c8148bd11b006a9c2a620915a1a9147711c0d56820e
```

## 7. Repository contents

```
README.md                                     this file (English)
README_CN.md                                  简体中文版本 / Chinese version
LATEST.md                                     当前最新构建产物（由 CI 自动更新）
SHA256SUMS                                    所有补丁包的校验和
.github/workflows/build-libc6.yml             定时 CI：探测 -> 构建 -> 校验 -> 发 Release
libc6_2.41-12+deb13u6_arm64-unamefix.deb      patched package, current point release (deb13u6)
libc6_2.41-12+deb13u5_arm64-unamefix.deb      patched package, previous point release (deb13u5)
libc6_2.41-12+deb13u4-nanfa-nopreinst.deb     NanFa-coder's older patch (2.41-12+deb13u4, preinst
                                              removed), kept for reference only
tools/build_deb.sh                            self-contained build + verification script
tools/patch_preinst.py                        the layered preinst patch
tools/selftest_patch.sh                       self-test for the patch layers
```

## 8. References

* Issue: [Cateners/tiny_container#616 — libc6 cannot be upgraded](https://github.com/Cateners/tiny_container/issues/616)
* Related issue: [#615 — programs broken by the uname string](https://github.com/Cateners/tiny_container/issues/615)
* Source repository: [Cateners/tiny_container](https://github.com/Cateners/tiny_container)
* Official packages:
  * `https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_arm64.deb`
  * `https://deb.debian.org/debian-security/pool/updates/main/g/glibc/libc6_2.41-12+deb13u6_arm64.deb`
* The original idea comes from [NanFa-coder's reply in #616](https://github.com/Cateners/tiny_container/issues/616#issuecomment-5763379019)

## 9. License and disclaimer

* The scripts under `tools/` are released under the MIT license.
* The `.deb` files in this repository are **repackaged upstream Debian glibc packages** and remain
  subject to upstream glibc's LGPL-2.1+ and the Debian packaging copyright notices.
  **No binary file has been modified** — `data.tar.xz` is byte-for-byte identical to the official
  package; only one shell maintainer script inside the packaging metadata was changed.
* Check that redistribution complies with the rules applicable in your region before using it.

---

## 中文说明

`apt upgrade` 在 [Tiny Container](https://github.com/Cateners/tiny_container) 的 proot 容器里失败，
是因为 proot 返回的 `uname -r` 是一串非数字字符串
（`"Linux localhost 6.17.0-PRoot-Distro #1 SMP ..."`），
而 Debian 13 的 libc6（`deb13u5` 及更新的 `deb13u6`）在 `preinst` 里会把它直接送进 shell 算术表达式：

```
/var/lib/dpkg/tmp.ci/preinst: 8: arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
```

libc6 升级因此被中止，libc6 停在旧版本，
而 `libc6-dev` 要求 `libc6 (= 同版本)`，于是永远配不上，整条升级链路卡死。

本仓库提供的是 **Debian 官方 libc6 arm64 的重新打包**（当前 `deb13u6`，另有上一版 `deb13u5`），
只修了 `preinst` 里的 `kernel_compare_versions`：改为先提取第一个数字 `major.minor` 再比较，
不再把原始字符串丢进 `$(())`。内核版本检查本身保留，`data.tar.xz` 与官方包逐字节一致，
所有 md5sums 全部自洽。

**上游发新版本不需要人工介入**：`tools/build_deb.sh` 会自己扫描 main pool 与 debian-security pool
找到最新的 libc6、下载、打补丁、校验；仓库里的定时 CI 会每天跑一遍并把新包发布成 Release
（资产名固定为 `libc6.deb`）。

治本方案：改容器内 `/.tiny.yaml`，把
`--kernel-release="Linux localhost 6.17.0-PRoot-Distro #1 SMP ..."` 换成
`--kernel-release="6.17.0-PRoot-Distro"`，然后重启容器。

完整中文文档见 [README_CN.md](README_CN.md)。
