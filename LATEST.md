# 最新构建产物

| 项目 | 值 |
| --- | --- |
| 版本 | `2.41-12+deb13u6` |
| 文件 | `libc6_2.41-12+deb13u6_arm64-unamefix.deb` |
| SHA256 | `3d8cafcc793fa2096911c724524842700a99a17327b591f95364793ed0a23395` |
| 构建时间 | 2026-12-10 UTC |

本文件由 `.github/workflows/build-libc6.yml` 自动更新：CI 每天自动探测 Debian 仓库中
最新的 trixie libc6 arm64（同时扫描 main pool 与 debian-security pool），重新打补丁、
校验并发布 GitHub Release。**上游发新版本时不需要人工介入。**

想自己重新生成：

```sh
bash tools/build_deb.sh            # 自动探测最新版本并构建
bash tools/build_deb.sh --check    # 只检查是否有更新（up-to-date / outdated）
bash tools/build_deb.sh 2.41-12+deb13u5   # 构建指定版本
```

校验和见 [SHA256SUMS](SHA256SUMS)。
