# libc6-uname-fix for Tiny Container (小小容器)

修复 **小小容器 / Tiny Container** 在 proot 容器里执行 `apt upgrade` 时 **libc6 无法升级**、进而导致 `libc6-dev` 依赖报错、整个仓库更新失败的问题。

> 适用环境：Debian 13 (trixie) arm64 容器，仓库版本 `2.41-12+deb13u5`
> 参考 issue：[Cateners/tiny_container#616](https://github.com/Cateners/tiny_container/issues/616)

---

## 快速修复

把 `libc6_2.41-12+deb13u5_arm64-unamefix.deb` 传进容器，然后：

```sh
cd ~
sudo -E env DEBIAN_FRONTEND=noninteractive dpkg -i libc6_2.41-12+deb13u5_arm64-unamefix.deb
sudo apt update
sudo -E env DEBIAN_FRONTEND=noninteractive apt -f install -y
sudo -E env DEBIAN_FRONTEND=noninteractive apt full-upgrade -y
sudo apt autoremove -y
```

验证：

```sh
dpkg -l libc6 libc6-dev | tail -3     # 应为 2.41-12+deb13u5
apt list --upgradable                 # 应为空
```

---

## 一、现象

容器内执行 `sudo apt update && sudo apt full-upgrade` 后：

```
dpkg: 依赖关系问题使得 libc6-dev:arm64 的配置工作不能继续:
 libc6-dev:arm64 依赖于 libc6 (= 2.41-12+deb13u5); 然而:
 系统中 libc6:arm64 的版本为 2.41-12+deb13u4。
```

更早的一次升级尝试里，真正的错误来自 libc6 自己的 `preinst`：

```
/var/lib/dpkg/tmp.ci/preinst: 8: arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
```

于是 libc6 停在 `deb13u4`，`libc6-dev` 因为 `libc6 (= 2.41-12+deb13u5)` 依赖对不上而一直处于「已解包未配置」状态，
后续任何 `apt` 操作都会报同一个错，看起来像「更新仓库失败」。

## 二、根因

**跟 Debian 仓库、跟 13.7 兼容性都没关系，是 proot 容器的 `uname -r` 输出不合法。**

小小容器用 proot 启动，容器内的 `uname -r` 返回的是一整串：

```
Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC Fri, 10 Oct 2025 00:00:00 +0000 aarch64 localdomain -1
```

正常内核这里只应是 `6.17.0-PRoot-Distro` 这种纯版本号。

而 Debian 13 的 libc6 `2.41-12+deb13u5` 在 `preinst` 里有一段内核版本检查（原文件第 7–12 行）：

```sh
kernel_compare_versions () {
    verA=$(($(echo "$1" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
    verB=$(($(echo "$3" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
    test $verA -$2 $verB
}
```

`sed` 会把上面那串里的 `6.17` 替换成 `6 * 100 + 17`，但前面的 `Linux localhost ` 留在原地，
整串被送进 `$(())` 做算术展开 → shell 报 `arithmetic expression: expecting EOF` → `set -e` 让 `preinst` 以非 0 退出 → **libc6 升级被中止**。

## 三、本仓库做了什么

基于 **Debian 官方最新的 trixie libc6 `2.41-12+deb13u5` arm64** 重新打包，
**只修改 `preinst` 里的 `kernel_compare_versions` 一个函数**：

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

要点：

* **内核版本检查本身保留**。真的遇到 < 3.2 的老内核，行为和官方一致，照样会被拦下；
  只是不再被 proot 的怪字符串炸掉。
* **版本号不变**（`2.41-12+deb13u5`），所以仓库里的 `libc6-dev:arm64 2.41-12+deb13u5` 依赖能正常对上。
* **`data.tar.xz` 与官方包逐字节相同**（SHA256 一致），解包后 299 个文件完全一致，
  包内 `md5sums` 自洽校验通过 —— 也就是说这个包除了那一个 shell 函数，和官方包没有区别。

### 与 issue 里已有补丁版的区别

[#616](https://github.com/Cateners/tiny_container/issues/616) 里 NanFa-coder 提供的补丁版做法是**直接删掉整个 `preinst`**，
并且它基于旧的 `2.41-12+deb13u4`。所以会出现评论里说的现象：

> After I did the "sudo apt update && sudo apt upgrade" it seems the libc6-dev needs the newer version than the one that you patched.

—— 补丁包装的是旧版本，`apt upgrade` 之后 `libc6-dev` 又要求更高的 libc6，于是再次卡住。

本仓库的做法不同：保留官方最新版 + 只修那一个解析函数，所以装完这一版，
后续 `apt upgrade` 能把 `libc6-dev` 等一起带上去。

## 四、治本方案（推荐同时做）

改容器内 `/.tiny.yaml` 里传给 proot 的 `--kernel-release`，让 `uname -r` 输出干净。

该文件在容器根目录下，`boot_command` 和 `export_command` 两处都有这一段：

```
--kernel-release="Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC Fri, 10 Oct 2025 00:00:00 +0000 aarch64 localdomain -1"
```

改成：

```
--kernel-release="6.17.0-PRoot-Distro"
```

容器内一条命令搞定（先备份）：

```sh
sudo cp /.tiny.yaml /.tiny.yaml.bak
sudo sed -i 's/--kernel-release="[^"]*"/--kernel-release="6.17.0-PRoot-Distro"/g' /.tiny.yaml
grep -n 'kernel-release' /.tiny.yaml
```

**改完必须重启容器**才生效。重启后：

```sh
uname -r        # 应只输出 6.17.0-PRoot-Distro
```

这样以后官方 libc6 包直接就能装，不用再套补丁；顺带也能解决 [#615](https://github.com/Cateners/tiny_container/issues/615)
里 Chrome 等程序因为 `uname` 字符串异常而失败的问题。

> 注：`/.tiny.yaml` 属于容器 rootfs，重新安装/升级 bootstrap 时可能被覆盖，需要重新改；
> 本仓库的 deb 补丁则不受影响。

## 五、验证记录

| 检查项 | 结果 |
| --- | --- |
| 官方 u5 `preinst` + 假 proot `uname -r` | 复现原报错 `expecting EOF: "Linux localhost 6 * 100 + 17"`，exit=2（升级被中止） |
| 补丁版 `preinst` + 同样假 `uname -r` | exit=0，正常放行 |
| 补丁版对 `4.14.190` / `2.6.32` / `3.2` 的比较 | 与官方一致（< 3.2 的老内核仍会被正确拦下） |
| 补丁版对完全没有版本号的字符串 | 视为 0.0，会被拦（保守行为） |
| `data.tar.xz` vs 官方 | SHA256 完全相同 |
| `dpkg-deb -x` 解包内容对比 | 299 个文件全部一致 |
| 包内 `md5sums` 自洽校验 | 全部通过 |
| `dpkg -I` / `dpkg -c`（dpkg 自身解析） | 正常，`2.41-12+deb13u5` / arm64 / 新格式 2.0 |

补丁包 SHA256：

```
a67f611e21e5d5982100b5f2754d875addd4df70d046ef4498694db9ea441101  libc6_2.41-12+deb13u5_arm64-unamefix.deb
```

官方原包 SHA256（`https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_arm64.deb`）：

```
326858bc66231d8b6804ace7cb6f203857898b0366a1c1b892dfb6616a18c47c  (data.tar.xz)
```

## 六、从零重建

`tools/` 下是本次使用的全部脚本，在 WSL / 任意 Linux 环境（需要 `dpkg-deb`、`ar`、`tar`、`xz`、`python3`）执行：

```sh
bash tools/build_deb.sh
```

* `tools/patch_preinst.py` —— 补丁本体：替换 `preinst` 中的 `kernel_compare_versions`。
* `tools/build_deb.sh` —— 解包官方 deb → 打补丁 → 只重打 `control.tar.xz` → 与官方 `data.tar.xz` 重新组装 → 校验。

脚本不改动 `data.tar.xz` 的任何字节，所以产物与官方包的唯一差异就是那一个 shell 函数。

## 七、仓库文件

```
libc6_2.41-12+deb13u5_arm64-unamefix.deb   修复后的安装包（主交付物）
libc6_2.41-12+deb13u4-nanfa-nopreinst.deb  NanFa-coder 的旧补丁版（2.41-12+deb13u4，删 preinst），仅作对照
tools/patch_preinst.py                     preinst 补丁脚本
tools/build_deb.sh                         重打包脚本
```

> 发布到 GitHub Releases 时，建议把 `libc6_2.41-12+deb13u5_arm64-unamefix.deb` 重命名为 `libc6.deb`，
> 这样用户 `sudo apt install ./libc6.deb` 就行。

## 八、参考

* Issue：[Cateners/tiny_container#616 — libc6 cannot be upgraded](https://github.com/Cateners/tiny_container/issues/616)
* 关联 issue：[#615 — uname 字符串导致程序异常](https://github.com/Cateners/tiny_container/issues/615)
* 源码仓库：[Cateners/tiny_container](https://github.com/Cateners/tiny_container)
* 官方包：`https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_arm64.deb`
* 原始补丁思路来自 [#616 中 NanFa-coder 的回复](https://github.com/Cateners/tiny_container/issues/616#issuecomment-5763379018)

## 九、许可与说明

* `tools/` 下的脚本以 MIT 许可释出。
* 仓库内的 `.deb` 是 **上游 Debian glibc 包的重新打包**，遵循上游 glibc 的 LGPL-2.1+ 及 Debian 打包版权声明；
  本仓库**未修改任何二进制文件**（`data.tar.xz` 与官方包逐字节一致），只修改了打包控制里的一个 shell 维护脚本。
* 使用前请自行确认符合你所在地区的分发要求。

---

## English summary

`apt upgrade` inside a [Tiny Container](https://github.com/Cateners/tiny_container) proot container fails because
proot reports a non-numeric `uname -r` (`"Linux localhost 6.17.0-PRoot-Distro #1 SMP ..."`),
and the `preinst` of Debian 13's libc6 `2.41-12+deb13u5` pipes that string straight into a shell arithmetic
expansion:

```
/var/lib/dpkg/tmp.ci/preinst: 8: arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
```

The libc6 upgrade aborts, libc6 stays at `2.41-12+deb13u4`, and `libc6-dev` (which requires
`libc6 (= 2.41-12+deb13u5)`) can never be configured — so the whole update chain fails.

This repository ships a repackaged **official Debian libc6 `2.41-12+deb13u5` arm64** where only
`kernel_compare_versions()` in `preinst` is fixed: it now extracts the first numeric `major.minor`
pair instead of feeding the raw string into `$(())`. The kernel-version check itself is preserved,
`data.tar.xz` is byte-identical to the official package, and all md5sums still match.

Permanent fix: edit `/.tiny.yaml` inside the container and replace
`--kernel-release="Linux localhost 6.17.0-PRoot-Distro #1 SMP ..."` with
`--kernel-release="6.17.0-PRoot-Distro"`, then restart the container.

