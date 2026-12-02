# libc6-uname-fix for Tiny Container

[English](README.md) | [简体中文](README_CN.md)

Fixes **`apt upgrade` failing inside a [Tiny Container](https://github.com/Cateners/tiny_container) proot container**,
where libc6 cannot be upgraded, `libc6-dev` ends up with an unmet dependency, and the whole update chain fails.

> Tested on: Debian 13 (trixie) arm64 container, repository version `2.41-12+deb13u5`
> Related issue: [Cateners/tiny_container#616](https://github.com/Cateners/tiny_container/issues/616)

---

## Quick fix

Copy `libc6_2.41-12+deb13u5_arm64-unamefix.deb` into the container, then:

```sh
cd ~
sudo -E env DEBIAN_FRONTEND=noninteractive dpkg -i libc6_2.41-12+deb13u5_arm64-unamefix.deb
sudo apt update
sudo -E env DEBIAN_FRONTEND=noninteractive apt -f install -y
sudo -E env DEBIAN_FRONTEND=noninteractive apt full-upgrade -y
sudo apt autoremove -y
```

Verify:

```sh
dpkg -l libc6 libc6-dev | tail -3     # should show 2.41-12+deb13u5
apt list --upgradable                 # should be empty
```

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

Debian 13's libc6 `2.41-12+deb13u5` performs a kernel version check in its `preinst`
(lines 7–12 of the original file):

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

It repackages the **official latest Debian trixie libc6 `2.41-12+deb13u5` arm64**, changing
**only the `kernel_compare_versions` function inside `preinst`**:

```sh
kernel_compare_versions () {
    # Proot / PRoot-Distro containers report a non-numeric "uname -r" string
    # (e.g. "Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC ...").
    # The original implementation piped that string straight into a shell
    # arithmetic expansion, so the whole libc6 upgrade aborted with
    #   arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
    # Extract the first numeric major.minor pair instead, and fall back to
    # 0.0 when the string does not contain a version at all.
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
* **The version number is unchanged** (`2.41-12+deb13u5`), so the repository's
  `libc6-dev:arm64 2.41-12+deb13u5` dependency resolves normally.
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

This repository does it differently: keep the official latest version and fix only that one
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

## 5. Verification log

| Check | Result |
| --- | --- |
| Official u5 `preinst` + fake proot `uname -r` | Reproduces `expecting EOF: "Linux localhost 6 * 100 + 17"`, exit=2 (upgrade aborted) |
| Patched `preinst` + same fake `uname -r` | exit=0, upgrade proceeds |
| Patched comparison against `4.14.190` / `2.6.32` / `3.2` | Same behaviour as upstream (kernels < 3.2 are still rejected) |
| Patched comparison against a string with no version at all | Treated as 0.0 and rejected (conservative) |
| `data.tar.xz` vs upstream | SHA256 identical |
| `dpkg-deb -x` tree comparison | All 299 files identical |
| In-package `md5sums` self-check | All pass |
| `dpkg -I` / `dpkg -c` (dpkg's own parser) | OK — `2.41-12+deb13u5`, arm64, format 2.0 |

SHA256 of the patched package:

```
a67f611e21e5d5982100b5f2754d875addd4df70d046ef4498694db9ea441101  libc6_2.41-12+deb13u5_arm64-unamefix.deb
```

SHA256 of the upstream `data.tar.xz`
(`https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_arm64.deb`):

```
326858bc66231d8b6804ace7cb6f203857898b0366a1c1b892dfb6616a18c47c
```

## 6. Rebuilding from scratch

Everything used to produce the package lives in `tools/`. Run it under WSL or any Linux
environment with `dpkg-deb`, `ar`, `tar`, `xz` and `python3`:

```sh
bash tools/build_deb.sh
```

* `tools/patch_preinst.py` — the patch itself: replaces `kernel_compare_versions` in `preinst`.
* `tools/build_deb.sh` — unpacks the official deb, applies the patch, repacks only
  `control.tar.xz`, re-assembles it with the untouched upstream `data.tar.xz`, then verifies.

The script never modifies a single byte of `data.tar.xz`, so the produced package differs from
the official one only by that single shell function.

## 7. Repository contents

```
README.md                                     this file (English)
README_CN.md                                  简体中文版本 / Chinese version
libc6_2.41-12+deb13u5_arm64-unamefix.deb      the fixed package (main deliverable)
libc6_2.41-12+deb13u4-nanfa-nopreinst.deb     NanFa-coder's older patch (2.41-12+deb13u4, preinst
                                              removed), kept for reference only
tools/patch_preinst.py                        the preinst patch script
tools/build_deb.sh                            the repacking script
```

> When publishing to GitHub Releases, consider renaming
> `libc6_2.41-12+deb13u5_arm64-unamefix.deb` to `libc6.deb`, so users can simply run
> `sudo apt install ./libc6.deb`.

## 8. References

* Issue: [Cateners/tiny_container#616 — libc6 cannot be upgraded](https://github.com/Cateners/tiny_container/issues/616)
* Related issue: [#615 — programs broken by the uname string](https://github.com/Cateners/tiny_container/issues/615)
* Source repository: [Cateners/tiny_container](https://github.com/Cateners/tiny_container)
* Official package: `https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_arm64.deb`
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
而 Debian 13 的 libc6 `2.41-12+deb13u5` 在 `preinst` 里会把它直接送进 shell 算术表达式：

```
/var/lib/dpkg/tmp.ci/preinst: 8: arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
```

libc6 升级因此被中止，libc6 停在 `2.41-12+deb13u4`，
而 `libc6-dev` 要求 `libc6 (= 2.41-12+deb13u5)`，于是永远配不上，整条升级链路卡死。

本仓库提供的是 **Debian 官方最新版 libc6 `2.41-12+deb13u5` arm64 的重新打包**，
只修了 `preinst` 里的 `kernel_compare_versions`：改为先提取第一个数字 `major.minor` 再比较，
不再把原始字符串丢进 `$(())`。内核版本检查本身保留，`data.tar.xz` 与官方包逐字节一致，
所有 md5sums 全部自洽。

治本方案：改容器内 `/.tiny.yaml`，把
`--kernel-release="Linux localhost 6.17.0-PRoot-Distro #1 SMP ..."` 换成
`--kernel-release="6.17.0-PRoot-Distro"`，然后重启容器。

完整中文文档见 [README_CN.md](README_CN.md)。
