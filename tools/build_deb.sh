#!/bin/bash
#
# 构建「修补过 proot uname 解析」的 Debian libc6 (trixie / arm64) 安装包。
#
# 用法:
#   bash tools/build_deb.sh                    # 自动探测 Debian 仓库中最新的 trixie libc6 arm64
#   bash tools/build_deb.sh 2.41-12+deb13u6    # 指定版本
#
# 需要: bash, ar, tar, xz, dpkg-deb, python3
# 产物: <repo>/libc6_<version>_arm64-unamefix.deb
#
# 做法: 解包官方 deb -> 只修改 preinst 里的 kernel_compare_versions ->
#       只重打 control.tar.xz -> 与官方原始 data.tar.xz 重新组装。
#       data.tar.xz 的字节完全不动，因此产物与官方包只差那一个 shell 函数。
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DL_DIR="$REPO_ROOT/build"
ARCH="${ARCH:-arm64}"
SERIES="libc6_2.41-12+deb13u"          # Debian 13 (trixie) 的 libc6 系列
SERIES_RE='libc6_2\.41-12\+deb13u'     # 同一前缀，用作 grep -E 的正则（+ 需转义）

POOLS=(
  "https://deb.debian.org/debian/pool/main/g/glibc/"
  "https://deb.debian.org/debian-security/pool/updates/main/g/glibc/"
)

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

for t in ar tar xz dpkg-deb python3; do
  command -v "$t" >/dev/null 2>&1 || die "缺少工具: $t"
done

# ---------- HTTP 辅助 ----------
fetch() {  # fetch <url> -> stdout
  local url="$1"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --max-time 60 "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- --timeout=60 "$url"
  else
    python3 - "$url" <<'PY'
import sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=60) as r:
    sys.stdout.write(r.read().decode('utf-8', 'replace'))
PY
  fi
}

download() {  # download <url> <out>
  local url="$1" out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --max-time 300 "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --timeout=300 "$url" -O "$out"
  else
    python3 - "$url" "$out" <<'PY'
import sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=300) as r, open(sys.argv[2], 'wb') as f:
    f.write(r.read())
PY
  fi
}

# ---------- 1. 定位版本 ----------
detect_latest() {
  local url html
  for url in "${POOLS[@]}"; do
    html="$(fetch "$url" 2>/dev/null || true)"
    [ -n "$html" ] || continue
    printf '%s\n' "$html" | grep -oE "${SERIES_RE}[0-9]+_${ARCH}\.deb" || true
  done | sort -Vu | tail -n1
}

if [ "${1:-}" = "--check" ]; then
  log "探测 Debian 仓库中最新的 ${SERIES}*_${ARCH}.deb ..."
  CHECK_NAME="$(detect_latest)"
  [ -n "$CHECK_NAME" ] || die "未能自动探测版本"
  CHECK_VER="${CHECK_NAME#libc6_}"; CHECK_VER="${CHECK_VER%_${ARCH}.deb}"
  CHECK_PKG="$REPO_ROOT/libc6_${CHECK_VER}_${ARCH}-unamefix.deb"
  echo "upstream_latest=$CHECK_VER"
  echo "package=$CHECK_PKG"
  if [ -s "$CHECK_PKG" ]; then
    echo "status=up-to-date"
    exit 0
  fi
  echo "status=outdated"
  echo "提示: bash tools/build_deb.sh   # 自动生成 $CHECK_PKG"
  exit 1
fi

if [ $# -ge 1 ]; then
  # 接受 2.41-12+deb13u6 / deb13u6 / libc6_2.41-12+deb13u6_arm64.deb 等写法
  SUFFIX="$(printf '%s' "$1" | grep -oE 'deb13u[0-9]+' | head -n1 | sed 's/^deb13u//' || true)"
  [ -n "$SUFFIX" ] || die "版本参数无法识别: $1（示例: bash tools/build_deb.sh 2.41-12+deb13u6）"
  FILE_NAME="${SERIES}${SUFFIX}_${ARCH}.deb"
else
  log "探测 Debian 仓库中最新的 ${SERIES}*_${ARCH}.deb ..."
  FILE_NAME="$(detect_latest)"
  [ -n "$FILE_NAME" ] || die "未能自动探测版本，请显式指定: bash tools/build_deb.sh 2.41-12+deb13u6"
fi

VERSION="${FILE_NAME#libc6_}"
VERSION="${VERSION%_${ARCH}.deb}"

# ---------- 2. 下载官方包 ----------
mkdir -p "$DL_DIR"
SRC="$DL_DIR/$FILE_NAME"
if [ ! -s "$SRC" ]; then
  log "下载官方包 ..."
  got=""
  for url in "${POOLS[@]}"; do
    cand="$url$FILE_NAME"
    if download "$cand" "$SRC.tmp" 2>/dev/null; then
      got="$cand"
      mv -f "$SRC.tmp" "$SRC"
      break
    fi
    rm -f "$SRC.tmp"
  done
  [ -n "$got" ] || die "下载失败: $FILE_NAME（main pool 和 security pool 都没有）"
  log "已下载: $got"
else
  log "复用已下载的官方包: $SRC"
fi

log "目标版本: $VERSION"

# ---------- 3. 打补丁并重打包 ----------
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

cd "$BUILD"
ar x "$SRC" debian-binary control.tar.xz data.tar.xz
mkdir -p ctrl
tar -xf control.tar.xz -C ctrl

python3 "$REPO_ROOT/tools/patch_preinst.py" "$BUILD/ctrl/preinst" \
  || die "补丁失败：上游 preinst 结构可能已变，见 $BUILD/ctrl/preinst-UNPATCHED.txt"

# 权限设置：归档里的属主由下面的 tar --owner=0 --group=0 决定，
# 不需要（也不能在非 root 环境里）chown —— GitHub Actions runner 就是非 root。
chmod 0755 ctrl/preinst ctrl/postinst ctrl/postrm
chmod 0644 ctrl/conffiles ctrl/control ctrl/md5sums ctrl/shlibs ctrl/symbols ctrl/templates ctrl/triggers

tar --owner=0 --group=0 --numeric-owner --format=gnu --sort=name --mtime='@0' -cf control.tar -C ctrl .
xz -9 -c control.tar > control.tar.xz

OUT="$REPO_ROOT/libc6_${VERSION}_${ARCH}-unamefix.deb"
rm -f "$OUT"
# D = deterministic：时间戳/uid/gid 归零，保证同样的输入产出同样的 SHA256
ar rcD "$OUT" debian-binary control.tar.xz data.tar.xz

# ---------- 4. 校验 ----------
log "校验中 ..."
fail=0

a="$(ar p "$OUT" data.tar.xz | sha256sum | cut -d' ' -f1)"
b="$(ar p "$SRC" data.tar.xz | sha256sum | cut -d' ' -f1)"
if [ "$a" = "$b" ]; then log "OK  data.tar.xz 与官方包逐字节一致"; else warn "!! data.tar.xz 不一致"; fail=1; fi

if diff <(dpkg-deb -c "$SRC") <(dpkg-deb -c "$OUT") >/dev/null 2>&1; then
  log "OK  解包文件清单一致"
else
  warn "!! 解包文件清单有差异"; fail=1
fi

rm -rf "$BUILD/x1" "$BUILD/x2"
dpkg-deb -x "$SRC" "$BUILD/x1"; dpkg-deb -x "$OUT" "$BUILD/x2"
if diff -r "$BUILD/x1" "$BUILD/x2" >/dev/null 2>&1; then
  log "OK  解包内容一致"
else
  warn "!! 解包内容有差异"; fail=1
fi

if ( cd "$BUILD/x2"
     fail_md5=0
     while read -r h p; do
       [ -f "$p" ] || continue
       real="$(md5sum "$p" | cut -d' ' -f1)"
       [ "$real" = "$h" ] || { echo "   md5 mismatch: $p"; fail_md5=1; }
     done < <(ar p "$OUT" control.tar.xz | xz -dc | tar -xO ./md5sums)
     exit $fail_md5 ); then
  log "OK  包内 md5sums 自洽"
else
  warn "!! md5sums 校验失败"; fail=1
fi

# 用假 proot uname 实跑 preinst：官方版应失败，修补版应通过
FAKE="$BUILD/fakebin"; mkdir -p "$FAKE"
cat > "$FAKE/uname" <<'EOF'
#!/bin/sh
case "$1" in
  -s) echo Linux ;;
  -r) echo "Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC Fri, 10 Oct 2025 00:00:00 +0000 aarch64 localdomain -1" ;;
  *) echo "Linux localhost 6.17.0-PRoot-Distro" ;;
esac
EOF
cat > "$FAKE/dpkg-divert" <<'EOF'
#!/bin/sh
echo "[stub dpkg-divert] $*"
EOF
chmod +x "$FAKE/uname" "$FAKE/dpkg-divert"

ar p "$OUT" control.tar.xz | xz -dc | tar -xO ./preinst > "$BUILD/preinst.fixed"
ar p "$SRC" control.tar.xz | xz -dc | tar -xO ./preinst > "$BUILD/preinst.orig"
chmod +x "$BUILD/preinst.fixed" "$BUILD/preinst.orig"

set +e
PATH="$FAKE:$PATH" DPKG_MAINTSCRIPT_ARCH="$ARCH" DEBIAN_FRONTEND=noninteractive "$BUILD/preinst.orig" install >/dev/null 2>&1
rc_orig=$?
PATH="$FAKE:$PATH" DPKG_MAINTSCRIPT_ARCH="$ARCH" DEBIAN_FRONTEND=noninteractive "$BUILD/preinst.fixed" install >/dev/null 2>&1
rc_fixed=$?
set -e

if [ "$rc_orig" -ne 0 ] && [ "$rc_fixed" -eq 0 ]; then
  log "OK  假 proot uname: 官方版 exit=$rc_orig (失败), 修补版 exit=$rc_fixed (通过)"
else
  warn "!! preinst 实跑结果异常: 官方版 exit=$rc_orig, 修补版 exit=$rc_fixed"; fail=1
fi

echo
log "产物: $OUT"
ls -l "$OUT"
sha256sum "$OUT"
echo

if [ "$fail" -eq 0 ]; then
  log "全部校验通过 ✅"
else
  die "存在校验失败项 ❌"
fi
