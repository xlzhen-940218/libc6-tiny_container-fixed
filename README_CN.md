# libc6-uname-fix for Tiny Container (小小容器)

[English](README.md) | [简体中文](README_CN.md)

修复 **小小容器 / Tiny Container** 在 proot 容器里执行 `apt upgrade` 时 **libc6 无法升级**、进而导致 `libc6-dev` 依赖报错、整个仓库更新失败的问题。

> 适用环境：Debian 13 (trixie) arm64 容器
> 已构建版本：`2.41-12+deb13u6`（当前）、`2.41-12+deb13u5`（上一版）
> 参考 issue：[Cateners/tiny_container#616](https://github.com/Cateners/tiny_container/issues/616)

---

## 快速修复

把和仓库版本对应的包装进容器——通常就是当前最新的
`libc6_2.41-12+deb13u6_arm64-unamefix.deb`——然后：

```sh
cd ~
sudo -E env DEBIAN_FRONTEND=noninteractive dpkg -i libc6_2.41-12+deb13u6_arm64-unamefix.deb
sudo apt update
sudo -E env DEBIAN_FRONTEND=noninteractive apt -f install -y
sudo -E env DEBIAN_FRONTEND=noninteractive apt full-upgrade -y
sudo apt autoremove -y
```

先确认你的容器需要哪个版本：

```sh
apt-cache policy libc6 libc6-dev
```

| 仓库提供 | 使用 |
| --- | --- |
| `2.41-12+deb13u6` | `libc6_2.41-12+deb13u6_arm64-unamefix.deb` |
| `2.41-12+deb13u5` | `libc6_2.41-12+deb13u5_arm64-unamefix.deb` |

验证：

```sh
dpkg -l libc6 libc6-dev | tail -3     # 两个包版本应一致
apt list --upgradable                 # 应为空
```

> **最新版本永远以 `libc6.deb` 的名字发布在本仓库的
> [Releases](https://github.com/Cateners/tiny_container/releases) 页面**
> （fork 的话就是你 fork 的 Releases），见下面的[自动化](#五自动化)一节。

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

而 Debian 13 的 libc6（`2.41-12+deb13u5` 及更新的 `deb13u6`）在 `preinst` 里有一段内核版本检查（原文件第 7–12 行）：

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

基于 **Debian 官方的 trixie libc6 arm64**（`2.41-12+deb13u6`，另附上一版 `deb13u5`）重新打包，
**只修改 `preinst` 里的 `kernel_compare_versions` 一个函数**：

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

要点：

* **内核版本检查本身保留**。真的遇到 < 3.2 的老内核，行为和官方一致，照样会被拦下；
  只是不再被 proot 的怪字符串炸掉。
* **官方版本号不变**，所以仓库里配套的 `libc6-dev` 依赖能正常对上。
* **`data.tar.xz` 与官方包逐字节相同**（SHA256 一致），解包后 299 个文件完全一致，
  包内 `md5sums` 自洽校验通过 —— 也就是说这个包除了那一个 shell 函数，和官方包没有区别。

### 与 issue 里已有补丁版的区别

[#616](https://github.com/Cateners/tiny_container/issues/616) 里 NanFa-coder 提供的补丁版做法是**直接删掉整个 `preinst`**，
并且它基于旧的 `2.41-12+deb13u4`。所以会出现评论里说的现象：

> After I did the "sudo apt update && sudo apt upgrade" it seems the libc6-dev needs the newer version than the one that you patched.

—— 补丁包装的是旧版本，`apt upgrade` 之后 `libc6-dev` 又要求更高的 libc6，于是再次卡住。

本仓库的做法不同：保留官方版本 + 只修那一个解析函数，所以装完这一版，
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

## 五、自动化

**上游发新的 libc6，不需要任何人工介入。** 以下全部自动完成：

### 5.1 一条命令重新构建

`tools/build_deb.sh` 是自包含的——不需要手工准备文件，也没有写死的下载目录：

```sh
bash tools/build_deb.sh                      # 自动探测最新的 trixie libc6 arm64 并构建
bash tools/build_deb.sh 2.41-12+deb13u5      # 构建指定版本
bash tools/build_deb.sh --check              # 只检查有没有更新
```

它会：

1. 同时扫描 Debian **main pool** 和 **debian-security pool**
   （像 `deb13u6` 这种 point release 是走 security 归档发布的，不在 main pool 里），
   找到最新的 `libc6_2.41-12+deb13u*_arm64.deb`；
2. 没有缓存就下载到 `build/`；
3. 解包，用 `tools/patch_preinst.py` 给 `preinst` 打补丁，**只重打 `control.tar.xz`**；
4. 用官方原始的 `data.tar.xz` 重新组装成 `.deb`；
5. 全量校验。

### 5.2 上游改了 preinst 也不会失效

`tools/patch_preinst.py` 是分层的：

| 层 | 行为 |
| --- | --- |
| A | 按函数名匹配，替换整个 `kernel_compare_versions` 函数块 |
| B | 兜底：直接改写 `verA=` / `verB=` 那两行算术展开 |
| C | 文件已经打过补丁 → 什么都不做（构建幂等） |
| D | 都匹配不上 → 明确报错并留下 dump，**绝不发布一个悄悄坏掉的包** |

### 5.3 每个包发布前都要过一遍实测

构建的最后一步是实跑：把官方和修补后的两个 `preinst` 都放到假的 proot `uname -r` 下执行，
**官方版必须失败**（那就是 bug），**修补版必须通过**（那就是修复）。除此之外还会校验：

* `data.tar.xz` 的 SHA256 必须与官方一致；
* 文件清单和完全解包后的内容必须一致；
* 包内 `md5sums` 必须自洽；
* 连续两次构建必须得到相同的 SHA256（可复现构建）。

### 5.4 定时 CI 保持 Releases 最新

`.github/workflows/build-libc6.yml` 每天跑一次（也可以手动触发）。它会重新构建最新上游版本、
校验、发布一个名为 `v<版本>` 的 GitHub Release（资产名固定为 **`libc6.deb`**），
并把刷新后的产物提交回仓库（含 `LATEST.md` 和 `SHA256SUMS`）。

流程里还会跑一遍 `tools/selftest_patch.sh`，每次都重新验证补丁的各层逻辑。

> GitHub runner 是**非 root** 用户，所以构建脚本里不使用 `chown`——归档里的属主由
> `tar --owner=0 --group=0` 决定，不需要任何特权。整条流程已在本地用普通用户（uid=1001）
> 完整复现过，产出的包与本仓库已提交的包 SHA256 完全一致。

所以不管 Debian 上周发了什么版本，用户的使用步骤永远是同一条：

```sh
sudo -E env DEBIAN_FRONTEND=noninteractive dpkg -i ./libc6.deb
```

## 六、验证记录

| 检查项 | 结果 |
| --- | --- |
| 官方 `preinst` + 假 proot `uname -r` | 复现原报错 `expecting EOF: "Linux localhost 6 * 100 + 17"`，exit=2（升级被中止） |
| 补丁版 `preinst` + 同样假 `uname -r` | exit=0，正常放行 |
| 补丁版对 `4.14.190` / `2.6.32` / `3.2` 的比较 | 与官方一致（< 3.2 的老内核仍会被正确拦下） |
| 补丁版对完全没有版本号的字符串 | 视为 0.0，会被拦（保守行为） |
| `data.tar.xz` vs 官方 | SHA256 完全相同 |
| `dpkg-deb -x` 解包内容对比 | 299 个文件全部一致 |
| 包内 `md5sums` 自洽校验 | 全部通过 |
| `dpkg -I` / `dpkg -c`（dpkg 自身解析） | 正常，新格式 2.0 / arm64 |
| 连续两次构建 | SHA256 完全相同（可复现构建） |
| 补丁脚本自测（`tools/selftest_patch.sh`） | A/B/C/D 四层行为符合预期 |
| 以**普通用户**（与 CI runner 同环境）完整构建 | 通过，产物 SHA256 与仓库已提交的包一致 |

补丁包 SHA256（也见 [SHA256SUMS](SHA256SUMS)）：

```
3d8cafcc793fa2096911c724524842700a99a17327b591f95364793ed0a23395  libc6_2.41-12+deb13u6_arm64-unamefix.deb
f06417246da1ab7db37322a7d213e138982ec2be56b4028273551b0cd5a29eff  libc6_2.41-12+deb13u5_arm64-unamefix.deb
```

官方包（对照）：

```
ebcfd639bfc151e63d4826ea573aebc2a1cda2e0558b544fe712ea0fbd58ac30  libc6_2.41-12+deb13u6_arm64.deb
0966fc3da1a26cc57647c68b5736f791b6e7eb498173a7993f63b6c89b4ed4f5  libc6_2.41-12+deb13u5_arm64.deb
```

官方 `deb13u6` 包的 `data.tar.xz`（补丁包中未改动）：

```
72f11dad24991da6ab542c8148bd11b006a9c2a620915a1a9147711c0d56820e
```

## 七、仓库文件

```
README.md                                     英文文档（本仓库默认文档）
README_CN.md                                  本文件（简体中文）
LATEST.md                                     当前最新构建产物（由 CI 自动更新）
SHA256SUMS                                    所有补丁包的校验和
.github/workflows/build-libc6.yml             定时 CI：探测 -> 构建 -> 校验 -> 发 Release
libc6_2.41-12+deb13u6_arm64-unamefix.deb      修复后的安装包，当前 point release（deb13u6）
libc6_2.41-12+deb13u5_arm64-unamefix.deb      修复后的安装包，上一版 point release（deb13u5）
libc6_2.41-12+deb13u4-nanfa-nopreinst.deb     NanFa-coder 的旧补丁版（2.41-12+deb13u4，删 preinst），仅作对照
tools/build_deb.sh                            自包含的构建 + 校验脚本
tools/patch_preinst.py                        分层版 preinst 补丁
tools/selftest_patch.sh                       补丁各层的自测脚本
```

## 八、参考

* Issue：[Cateners/tiny_container#616 — libc6 cannot be upgraded](https://github.com/Cateners/tiny_container/issues/616)
* 关联 issue：[#615 — uname 字符串导致程序异常](https://github.com/Cateners/tiny_container/issues/615)
* 源码仓库：[Cateners/tiny_container](https://github.com/Cateners/tiny_container)
* 官方包：
  * `https://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_arm64.deb`
  * `https://deb.debian.org/debian-security/pool/updates/main/g/glibc/libc6_2.41-12+deb13u6_arm64.deb`
* 原始补丁思路来自 [#616 中 NanFa-coder 的回复](https://github.com/Cateners/tiny_container/issues/616#issuecomment-5763379019)

## 九、许可与说明

* `tools/` 下的脚本以 MIT 许可释出。
* 仓库内的 `.deb` 是 **上游 Debian glibc 包的重新打包**，遵循上游 glibc 的 LGPL-2.1+ 及 Debian 打包版权声明；
  本仓库**未修改任何二进制文件**（`data.tar.xz` 与官方包逐字节一致），只修改了打包控制里的一个 shell 维护脚本。
* 使用前请自行确认符合你所在地区的分发要求。
