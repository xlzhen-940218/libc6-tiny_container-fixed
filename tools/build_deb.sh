#!/bin/bash
set -euo pipefail
W=/mnt/c/Users/xiong/Documents/GitHub/libc6
SRC="$W/_dl/libc6_2.41-12+deb13u5_arm64.deb"
OUT="$W/libc6_2.41-12+deb13u5_arm64-unamefix.deb"

# 在原生 ext4 上重建，保证权限正确
B=/tmp/debbuild
rm -rf "$B"; mkdir -p "$B/ctrl"
cd "$B"
ar x "$SRC" debian-binary control.tar.xz data.tar.xz
tar -xf control.tar.xz -C ctrl

python3 "$W/_work/patch_preinst.py" "$B/ctrl/preinst" >/dev/null

chmod 0755 ctrl/preinst ctrl/postinst ctrl/postrm
chmod 0644 ctrl/conffiles ctrl/control ctrl/md5sums ctrl/shlibs ctrl/symbols ctrl/templates ctrl/triggers
chown -R 0:0 ctrl

tar --owner=0 --group=0 --numeric-owner --format=gnu -cf control.tar -C ctrl .
xz -9 -c control.tar > control.tar.xz

rm -f libc6.deb
ar rcU libc6.deb debian-binary control.tar.xz data.tar.xz
cp libc6.deb "$OUT"

echo "=== control.tar 权限 ==="
rm -rf /tmp/ctrlchk && mkdir -p /tmp/ctrlchk
ar p "$OUT" control.tar.xz | xz -dc | tar -tv -C /tmp/ctrlchk

echo
echo "=== data.tar.xz 与官方一致 ==="
a=$(ar p "$OUT" data.tar.xz | sha256sum | cut -d' ' -f1)
b=$(ar p "$SRC" data.tar.xz | sha256sum | cut -d' ' -f1)
[ "$a" = "$b" ] && echo "OK identical: $a" || echo "MISMATCH!"

echo
echo "=== 解包后文件逐字节比对（官方 vs 补丁）==="
rm -rf /tmp/x1 /tmp/x2
dpkg-deb -x "$SRC" /tmp/x1
dpkg-deb -x "$OUT" /tmp/x2
if diff -r /tmp/x1 /tmp/x2 > /tmp/xdiff 2>&1; then echo "OK: 解包内容完全一致"; else cat /tmp/xdiff | head -20; fi

echo
echo "=== 补丁后的 preinst 关键片段 ==="
ar p "$OUT" control.tar.xz | xz -dc | tar -xO ./preinst | sed -n '1,30p'

echo
echo "=== 最终文件 ==="
ls -l "$OUT"
sha256sum "$OUT"
