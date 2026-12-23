#!/usr/bin/env python3
"""Make variant A: turn what `dis` prints for kernels.fs into assembly.

  capture.py x86    writes a_x86.s     (needs `make`)
  capture.py arm64  writes a_arm64.s   (needs `make arm64` and qemu-aarch64-static)
  capture.py ARCH --check   compare a built variant A with the engine

Only branch targets, calls and data addresses are rewritten, as labels. --check
builds variant A, disassembles it and compares it with a fresh `dis`, byte for byte, except in
the instructions that hold a call or a data address: there only the length and
the mnemonic can be compared.
"""
import os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
WORDS = ["-rot", "fill", "k-empty", "k-inc", "k-incsum", "k-dup", "fib", "k-fib",
         "k-bubble", "primes", "k-siev", "f-juggle", "k-juggle", "f-mix", "k-mix"]
DATA = {"cells-buf": "cells_buf", "flags": "flags", "eflag": "eflag"}
QEMU = ["qemu-aarch64-static", "-L", "/usr/aarch64-linux-gnu"]

def sym(word):
    return "w_" + word.replace("-", "_")

def dis(arch):
    """[(word, [(addr, hex bytes, text, note)])] from the engine in this tree."""
    exe = [f"{ROOT}/src/arch/{arch}/basicforth"]
    if arch == "arm64" and os.uname().machine != "aarch64":
        exe = QEMU + exe
    src = open(f"{HERE}/kernels.fs").read() + "".join(f"dis {w}\n" for w in WORDS) + "bye\n"
    out = subprocess.run(exe, input=src, text=True, capture_output=True, check=True,
                         env={**os.environ, "BASICFORTH_PATH": f"{ROOT}/src/forth"}).stdout
    got, cur = [], None
    for line in out.splitlines():
        m = re.match(r"(\S+): \d+ bytes at [0-9A-F]+ \(dictionary\)", line)
        if m:
            cur = []
            got.append((m[1], cur))
            continue
        m = re.match(r"\s+([0-9a-f]+):\t([0-9a-f ]+?)\s*\t(.*)$", line)
        if m and cur is not None:
            text, _, note = m[3].partition("  \\ ")
            text = re.split(r"\s+(?:#|//) ", text)[0].strip()
            cur.append((int(m[1], 16), m[2].replace(" ", ""), text, note.strip()))
        elif cur and not m and re.match(r"\s+[0-9a-f]+:\t[0-9a-f ]+$", line):
            sys.exit(f"continued line not handled: {line!r}")
    if [w for w, _ in got] != WORDS:
        sys.exit(f"dis gave {[w for w, _ in got]}\n{out[-500:]}")
    return got

def data_ref(note):
    m = re.fullmatch(r"(\S+)(?: \+ (\d+))?", note)
    if m and m[1] in DATA:
        return DATA[m[1]] + (f"+{m[2]}" if m[2] else "")

def convert(arch, word, code):
    """[(label or None, instruction, note, symbolic)]"""
    lo, hi = code[0][0], code[-1][0]
    targets, rows = set(), []
    for addr, raw, text, note in code:
        symbolic = False
        op = text.split()[0]
        m = re.search(r"0x([0-9a-f]+)$", text)
        ref = data_ref(note)
        if ref and arch == "x86":
            new = re.sub(r"\$0x[0-9a-f]+", "$" + ref, text)
            if new == text:
                new = re.sub(r"-?0x[0-9a-f]+\(%rip\)", ref + "(%rip)", text)
            if new == text:
                sys.exit(f"{word}: no address in {text} ({note})")
            text, symbolic = new, True
        elif ref:
            text, symbolic = text[:m.start()] + ref, True
        elif m and (op[0] == "j" or op in ("call", "b", "bl", "cbz", "cbnz", "tbnz", "tbz")
                    or op.startswith("b.")):
            to = int(m[1], 16)
            if lo <= to <= hi and op not in ("call", "bl"):
                targets.add(to)
                dest = f".L{sym(word)}_{to - lo}"
            else:
                if note not in WORDS:
                    sys.exit(f"{word}: {text} goes to {note!r}, not a captured word")
                dest, symbolic = sym(note), True
            text = text[:m.start()] + dest
            if arch == "x86" and op[0] == "j" and len(raw) >= 10:
                text = "{disp32} " + text
        rows.append((addr, text, note, symbolic))
    return [(f".L{sym(word)}_{a - lo}" if a in targets else None, t, n, s)
            for a, t, n, s in rows]

def write(arch):
    c = "#" if arch == "x86" else "//"
    out = [f"{c} Variant A: what BasicForth compiles today. Made by capture.py from `dis`; do not edit.", ""]
    for word, code in dis(arch):
        s = sym(word)
        out += [f"    .balign 64", f"    PADDING", f"    .type {s}, %function", f"{s}:"]
        for label, text, note, _ in convert(arch, word, code):
            if label:
                out.append(label + ":")
            out.append(f"    {text:44}{c + ' ' + note if note else ''}".rstrip())
        out += [f"    .size {s}, . - {s}", ""]
    with open(f"{HERE}/a_{arch}.s", "w") as f:
        f.write("\n".join(out))
    print(f"wrote a_{arch}.s")

def check(arch):
    from run import build, PADS
    prefix = "" if arch == "x86" or os.uname().machine == "aarch64" else "aarch64-linux-gnu-"
    with tempfile.TemporaryDirectory() as tmp:
        text = subprocess.run([prefix + "objdump", "-d", "-w", build(arch, prefix, tmp, "A", PADS[0])],
                              text=True, capture_output=True, check=True).stdout
    built, cur = {}, []
    for line in text.splitlines():
        m = re.match(r"[0-9a-f]+ <([^>]+)>:", line)
        if m:
            cur = built.setdefault(m[1], [])
            continue
        m = re.match(r"\s+[0-9a-f]+:\t([0-9a-f ]+?)\s*\t(.*)$", line)
        if m:
            cur.append((m[1].replace(" ", ""), m[2].split()[0]))
    same = held = 0
    for word, code in dis(arch):
        mine = built[sym(word)][:len(code)]
        if len(mine) != len(code):
            sys.exit(f"{word}: {len(mine)} instructions, the engine has {len(code)}")
        for (addr, raw, text, note), (_, _, _, symbolic), (b, op) in zip(code, convert(arch, word, code), mine):
            if raw == b:
                same += 1
            elif symbolic and len(raw) == len(b) and op == text.split()[0]:
                held += 1
            else:
                sys.exit(f"{word} at {addr:x}: engine {raw} {text}, harness {b} {op}")
    print(f"{arch}: variant A matches the engine: {same} instructions byte for byte,"
          f" {held} that hold an address by length and mnemonic")

if __name__ == "__main__":
    a = sys.argv
    if len(a) == 2 and a[1] in ("x86", "arm64"):
        write(a[1])
    elif len(a) == 3 and a[1] in ("x86", "arm64") and a[2] == "--check":
        check(a[1])
    else:
        sys.exit(__doc__)
