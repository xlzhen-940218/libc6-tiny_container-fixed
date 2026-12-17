#!/bin/bash
# 补丁脚本的分层容错自测
set -uo pipefail
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# 自动取 build/ 下最新的官方包（排除我们自己产出的 unamefix 包）
OFFICIAL="$(ls -1 "$W/build"/libc6_*_arm64.deb 2>/dev/null | grep -v 'unamefix' | sort -V | tail -n1 || true)"
if [ -z "$OFFICIAL" ]; then
  echo "build/ 下没有官方包，先运行 tools/build_deb.sh 再跑本自测。"
  exit 0
fi
echo "使用官方包: $OFFICIAL"
echo

echo "=== A) 上游原版（函数名 kernel_compare_versions）==="
ar p "$OFFICIAL" control.tar.xz | xz -dc | tar -xO ./preinst > "$T/a"
python3 "$W/tools/patch_preinst.py" "$T/a" && echo "  -> A 层命中"

echo
echo "=== C) 幂等：对已打补丁的文件再跑一次 ==="
python3 "$W/tools/patch_preinst.py" "$T/a"

echo
echo "=== B) 模拟上游改了函数名/写法（只剩 verA/verB 算术行）==="
cat > "$T/b" <<'EOF'
#!/bin/sh
set -e
compare_ver () {
    verA=$(($(echo "$1" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
    verB=$(($(echo "$3" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
    test $verA -$2 $verB
}
EOF
python3 "$W/tools/patch_preinst.py" "$T/b" && echo "  -> B 层命中" && sed -n '1,20p' "$T/b"

echo
echo "=== B) 补丁后的 B 版在假 proot uname 下能正常比较 ==="
cat > "$T/uname" <<'EOF'
#!/bin/sh
case "$1" in
  -r) echo "Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC Fri, 10 Oct 2025 00:00:00 +0000 aarch64 localdomain -1" ;;
  *) echo Linux ;;
esac
EOF
chmod +x "$T/uname"
( . "$T/b"; compare_ver "$(PATH=$T:$PATH uname -r)" lt 3.2 ) \
  && echo "  !! 异常：应判定为 >= 3.2" \
  || echo "  OK  6.17 >= 3.2 放行"

echo
echo "=== D) 完全没有版本检查的 preinst -> 应明确报错并留下 dump ==="
echo '#!/bin/sh
echo hello' > "$T/d"
if python3 "$W/tools/patch_preinst.py" "$T/d"; then
  echo "  !! 异常：本应失败"
else
  echo "  OK  已按预期失败（退出码非 0）"
  ls -l "$T/d-UNPATCHED.txt" 2>/dev/null || ls -l "$T/preinst-UNPATCHED.txt" 2>/dev/null
fi
