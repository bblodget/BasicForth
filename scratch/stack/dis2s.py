#!/usr/bin/env python3
"""dis2s.py <arch> <prefix> <file.dis>  -- BasicForth `dis` output as assembler source.

Each word becomes the global <prefix>_<name>, at the same address modulo 64 as in
the system it came from, with the same gaps between words. Branches and calls go to
labels. The address of bubble.fs's `list` becomes the C array list_data."""
import re, sys
arch, prefix, path = sys.argv[1:4]
words, lines, sizes = [], [], {}          # (addr, name), (addr, text)
for raw in open(path, errors="replace"):
    m = re.match(r"^(\S+): (\d+) bytes at ([0-9A-Fa-f]+) ", raw)
    if m:
        words.append((int(m.group(3), 16), m.group(1))); sizes[int(m.group(3), 16)] = int(m.group(2)); continue
    f = raw.rstrip("\n").split("\t")
    if len(f) < 3 or not re.match(r"^\s*[0-9a-f]+:$", f[0]): continue
    text = "\t".join(f[2:])
    text = re.sub(r"\s+\\ .*$", "", text)           # the word's name
    text = re.sub(r"\s*//.*$", "", text).strip()
    lines.append((int(f[0].strip()[:-1], 16), text))
names = {a: re.sub(r"\W", "_", n) for a, n in words}
targets, out = set(), []
BR = r"^(j\w+|call|b|bl|b\.\w+|cbz|cbnz|tbz|tbnz)\b"
for i, (a, t) in enumerate(lines):
    if re.match(BR, t):
        m = re.search(r"0x([0-9a-f]+)$", t)
        if m:
            d = int(m.group(1), 16); targets.add(d)
            t = t[:m.start()] + (f"{prefix}_{names[d]}" if d in names else f".L{prefix}_{d:x}")
    if arch == "x86":
        t = re.sub(r"\$0x58[0-9a-f]{5}\b", "$list_data", t)
    else:
        m = re.match(r"adrp\s+(x\d+), 0x", t)
        if m:
            t = f"adrp {m.group(1)}, list_data"
            a2, t2 = lines[i + 1]
            assert re.match(rf"add\s+{m.group(1)}, {m.group(1)}, #0x", t2), t2
            lines[i + 1] = (a2, f"add {m.group(1)}, {m.group(1)}, :lo12:list_data")
    out.append((a, t))
out.sort()
print("\t.text\n\t.balign 64")
first = out[0][0]
print(f"\t.skip {first % 64}")
order = sorted(names)
for a, t in out:
    if a in names:
        k = order.index(a)
        if k:                           # the gap the system left after the word before
            p = order[k - 1]
            print(f"\t.skip {a - p - sizes[p]}")
        print(f"\t.globl {prefix}_{names[a]}\n{prefix}_{names[a]}:")
    elif a in targets:
        print(f".L{prefix}_{a:x}:")
    print(f"\t{t}")
assert all(d in names or any(a == d for a, _ in out) for d in targets)
if arch == "x86":
    print('\t.section .note.GNU-stack,"",@progbits')
else:
    print('\t.section .note.GNU-stack,"",%progbits')
