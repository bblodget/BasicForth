#!/usr/bin/env python3
"""conv.py <arch> <prefix> <file.dis>: a `dis` listing as assembler source, at the same
address modulo 64. flags -> flags_data, eflag -> eflag_var, fill -> k_fill."""
import re, sys
arch, prefix, path = sys.argv[1:4]
lines = []; name = None; start = None
for raw in open(path, errors="replace"):
    m = re.match(r"^(\S+): (\d+) bytes at ([0-9A-Fa-f]+) ", raw)
    if m: name = re.sub(r"\W", "_", m.group(1)); start = int(m.group(3), 16); continue
    f = raw.rstrip("\n").split("\t")
    if len(f) < 3 or not re.match(r"^\s*[0-9a-f]+:$", f[0]): continue
    text = "\t".join(f[2:])
    note = (re.search(r"\\ (.*)$", text) or [None, ""])[1]
    text = re.sub(r"\s+\\ .*$", "", text); text = re.sub(r"\s*//.*$", "", text); text = re.sub(r"\s*# 0x.*$", "", text).strip()
    if text: lines.append([int(f[0].strip()[:-1], 16), text, note])
targets = set()
for i, (a, t, note) in enumerate(lines):
    if note == "fill": lines[i][1] = ("call" if arch == "x86" else "bl") + " k_fill"; continue
    m = re.match(r"^(j\w+|b|b\.\w+|cbz|cbnz)\b.*0x([0-9a-f]+)$", t)
    if m:
        d = int(m.group(2), 16); targets.add(d); lines[i][1] = t[:t.rindex("0x")] + f".L{prefix}_{d:x}"; continue
    if arch == "x86":
        if note == "eflag": lines[i][1] = re.sub(r"0x[0-9a-f]+\(%rip\)", "eflag_var(%rip)", t)
        else: lines[i][1] = re.sub(r"\$0x58[0-9a-f]{5}\b", "$flags_data", t)
    else:
        m = re.match(r"adrp\s+(x\d+), 0x", t)
        if m:
            r = m.group(1); a2, t2, n2 = lines[i + 1]
            sym = {"flags": "flags_data", "eflag": "eflag_var"}[n2]
            lines[i][1] = f"adrp {r}, {sym}"
            if t2.startswith("add"): lines[i + 1][1] = f"add {r}, {r}, :lo12:{sym}"
            else: lines[i + 1][1] = re.sub(r"\[(x\d+), #\d+\]", rf"[\1, :lo12:{sym}]", t2)
print(f"\t.text\n\t.balign 64\n\t.skip {start % 64}\n\t.globl {prefix}_{name}\n{prefix}_{name}:")
for a, t, note in lines:
    if a in targets: print(f".L{prefix}_{a:x}:")
    print(f"\t{t}")
print('\t.section .note.GNU-stack,"",' + ("@progbits" if arch == "x86" else "%progbits"))
