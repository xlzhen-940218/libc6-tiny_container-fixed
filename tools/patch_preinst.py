import sys

path = sys.argv[1]
s = open(path, encoding='utf-8').read()

old = """kernel_compare_versions () {
    verA=$(($(echo "$1" | sed 's/\\([0-9]*\\)\\.\\([0-9]*\\).*/\\1 \\* 100 + \\2/')))
    verB=$(($(echo "$3" | sed 's/\\([0-9]*\\)\\.\\([0-9]*\\).*/\\1 \\* 100 + \\2/')))

    test $verA -$2 $verB
}"""

new = """kernel_compare_versions () {
    # Proot / PRoot-Distro containers report a non-numeric "uname -r" string
    # (e.g. "Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC ...").
    # The original implementation piped that string straight into a shell
    # arithmetic expansion, so the whole libc6 upgrade aborted with
    #   arithmetic expression: expecting EOF: "Linux localhost 6 * 100 + 17"
    # Extract the first numeric major.minor pair instead, and fall back to
    # 0.0 when the string does not contain a version at all.
    verA=$(echo "$1" | grep -oE '[0-9]+\\.[0-9]+' | head -n 1)
    verB=$(echo "$3" | grep -oE '[0-9]+\\.[0-9]+' | head -n 1)
    [ -n "$verA" ] || verA=0.0
    [ -n "$verB" ] || verB=0.0
    verA=$((${verA%%.*} * 100 + ${verA#*.}))
    verB=$((${verB%%.*} * 100 + ${verB#*.}))

    test $verA -$2 $verB
}"""

if old not in s:
    raise SystemExit("ERROR: original kernel_compare_versions block not found")

s = s.replace(old, new, 1)
open(path, 'w', encoding='utf-8', newline='\n').write(s)
print("preinst patched OK")
