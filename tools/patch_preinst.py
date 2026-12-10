#!/usr/bin/env python3
r"""
Patch Debian's libc6 `preinst` so that the kernel version check survives proot's
non-numeric `uname -r` output.

Usage:  patch_preinst.py <path-to-preinst>

Why:
    libc6 2.41 (Debian 13) does a kernel version check in `preinst`:

        kernel_compare_versions () {
            verA=$(($(echo "$1" | sed 's/\([0-9]*\)\.\([0-9]*\).*/\1 \* 100 + \2/')))
            ...
        }

    proot containers report `uname -r` as
        "Linux localhost 6.17.0-PRoot-Distro #1 SMP PREEMPT_DYNAMIC ..."
    so sed rewrites it into "Linux localhost 6 * 100 + 17" and the shell aborts with
        arithmetic expression: expecting EOF
    which kills the whole libc6 upgrade.

Strategy (layered, so an upstream rewrite of `preinst` does not break the build):
    A. replace the whole `kernel_compare_versions` function block (matched by name)
    B. fallback: rewrite the `verA=` / `verB=` arithmetic lines in place
    C. if the file is already patched, do nothing
    D. otherwise fail loudly and dump a copy for inspection
"""

import os
import re
import sys

MARKER = "patched by libc6-uname-fix"

ROBUST_FUNC = """kernel_compare_versions () {
    # patched by libc6-uname-fix: proot / PRoot-Distro containers report a
    # non-numeric "uname -r" string (e.g. "Linux localhost 6.17.0-PRoot-Distro
    # #1 SMP PREEMPT_DYNAMIC ..."), which used to abort the whole libc6 upgrade
    # with "arithmetic expression: expecting EOF". Extract the first numeric
    # major.minor pair instead, and fall back to 0.0 when the string contains
    # no version at all. The kernel version check itself is preserved.
    verA=$(echo "$1" | grep -oE '[0-9]+\\.[0-9]+' | head -n 1)
    verB=$(echo "$3" | grep -oE '[0-9]+\\.[0-9]+' | head -n 1)
    [ -n "$verA" ] || verA=0.0
    [ -n "$verB" ] || verB=0.0
    verA=$((${verA%%.*} * 100 + ${verA#*.}))
    verB=$((${verB%%.*} * 100 + ${verB#*.}))

    test $verA -$2 $verB
}"""


def patch_block(text):
    """A) replace the whole function block matched by name."""
    pat = re.compile(r"(?ms)^kernel_compare_versions\s*\(\)\s*\{.*?^\}")
    if not pat.search(text):
        return None
    return pat.sub(lambda _m: ROBUST_FUNC, text, count=1)


def patch_lines(text):
    """B) rewrite the verA/verB arithmetic lines in place."""
    pat = re.compile(
        r"(?m)^(?P<ind>[ \t]*)ver(?P<name>[AB])=\$\(\(\$\(echo[ \t]*\"\$(?P<arg>[0-9])\"[^\n]*\n"
    )
    hits = list(pat.finditer(text))
    if len(hits) < 2:
        return None

    args = {}
    for h in hits:
        args.setdefault(h.group("name"), h.group("arg"))
    if "A" not in args or "B" not in args:
        return None

    ind = hits[0].group("ind")
    block = (
        f'{ind}verA=$(echo "${args["A"]}" | grep -oE \'[0-9]+\\.[0-9]+\' | head -n 1)\n'
        f'{ind}verB=$(echo "${args["B"]}" | grep -oE \'[0-9]+\\.[0-9]+\' | head -n 1)\n'
        f'{ind}[ -n "$verA" ] || verA=0.0\n'
        f'{ind}[ -n "$verB" ] || verB=0.0\n'
        f'{ind}verA=$((${{verA%%.*}} * 100 + ${{verA#*.}}))\n'
        f'{ind}verB=$((${{verB%%.*}} * 100 + ${{verB#*.}}))\n'
        f"# {MARKER}\n"
    )

    start, end = hits[0].start(), hits[-1].end()
    return text[:start] + block + text[end:]


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_preinst.py <path-to-preinst>")

    path = sys.argv[1]
    if not os.path.isfile(path):
        raise SystemExit(f"ERROR: no such file: {path}")

    text = open(path, encoding="utf-8").read()

    # C) already patched -> nothing to do
    if MARKER in text:
        print("preinst already patched, nothing to do")
        return 0

    out = patch_block(text)
    if out is None:
        out = patch_lines(text)
    if out is None:
        # D) give the operator something to work with
        dump = os.path.join(os.path.dirname(path) or ".", "preinst-UNPATCHED.txt")
        try:
            with open(dump, "w", encoding="utf-8") as f:
                f.write(text)
        except OSError:
            dump = "(could not write dump)"
        sys.stderr.write(
            "ERROR: could not locate the kernel version check in preinst.\n"
            f"       dump written to: {dump}\n"
            "       grep the dump for 'uname -r' / 'kernel_compare_versions' and adapt\n"
            "       tools/patch_preinst.py accordingly.\n"
        )
        return 1

    if out == text:
        sys.stderr.write("ERROR: patch produced no change\n")
        return 1

    open(path, "w", encoding="utf-8", newline="\n").write(out)
    print("preinst patched OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
