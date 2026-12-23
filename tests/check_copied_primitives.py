#!/usr/bin/env python3
# BasicForth — which primitives may be copied in place of a call?
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Check the COPY marks in both core.s files against the code they describe.

Usage: check_copied_primitives.py <x86 core.s> <arm64 core.s>

A reference to a primitive marked COPY compiles as the primitive's own
instructions, moved to where the reference is (docs/Compiler.md, "Primitives
Copied in Place"). That is right only for straight-line code that means the same
wherever it sits and does not look at how it was reached: no call, no jump, no
operand that is relative to the instruction, nothing done to the return stack or
the return address, and one return, at the end.

The words that work on the return stack, marked F2_CALLED, are the exception to
the last of these. What is copied may use it, but may not look for a return
address. On x86-64 that is other code than the routine's, COPY_FORM, laid down
after it. On ARM64 the routine leaves X30 alone and is copied as it is.

So this assembles each core.s and disassembles what comes out: the same code that
is linked into the binary, with a relocation left in it wherever an instruction
holds an address. It checks each marked primitive, that the number of bytes
in its header is the number in front of its return, that it is within COPY_MAX,
and that both architectures mark the same ones. A primitive that would qualify on
both, and is not marked, has to be in LEFT_OUT below with the reason. Prints one
line per disagreement, and exits 1 if there are any.

An architecture whose assembler is not installed has only its marks read. Then
the last line but one says so, and the exit status is 3 if all else is well.
"""
import os
import platform
import re
import subprocess
import sys
import tempfile

# Straight-line and short, and still called: why.
LEFT_OUT = {
    "immediate": "run while compiling, not from compiled code",
    "case": "an immediate word",
    "(latest@)": "for tools, where speed does not matter",
    "(acq@)": "for threads.fs, where a call is not what it costs",
    "(code-here)": "for tools and tests, where speed does not matter",
    "(lstack-size)": "a number, asked for once",
    "(dict-record)": "a number, asked for once",
    "(loc-max)": "a number, asked for once",
    "(dstack-size)": "a number, asked for once",
    "(thread-rsize)": "a number, asked for once",
}

# Any instruction not on its architecture's list is not safe to copy, so a new one
# has to be looked at before it passes.
SAFE_X86 = re.compile(
    r"(mov(z[bwl]+|s[bwl]+|abs|[bwlq])?|lea|add|sub|and|or|xor|not|neg|imul|mul|"
    r"shl|shr|sar|cmp|test|set[a-z]+|cmov[a-z]+|cqto)[bwlq]?$")
SAFE_ARM = re.compile(
    r"(ldr[bh]?|ldp|str[bh]?|stp|ldar|mov[znk]?|mvn|add|sub|and|orr|eor|neg|mul|"
    r"[us]mulh|lsl|lsr|asr|cmp|cmn|tst|csetm?|csel|csneg|cneg|sbfx|ubfx|fmov|cnt|"
    r"addv|uaddlv|mrs)$")


def tools(arm):
    """The prefix of this architecture's binutils, or None."""
    native = platform.machine() in ("aarch64", "arm64")
    prefix = "" if native == arm else ("aarch64" if arm else "x86_64") + "-linux-gnu-"
    try:
        for tool in ("as", "objdump", "nm", "objcopy"):
            subprocess.run([prefix + tool, "--version"], capture_output=True, check=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    return prefix


def marks(path):
    """name -> (entry, label, mark or "", F2_CALLED?), in the order of the source."""
    found = {}
    for line in open(path):
        if line.startswith("DEFWORD "):
            f = re.findall(r'"(?:\\.|[^"])*"|[^,\s]+', line[8:])
            found[f[1].strip('"').replace("\\\\", "\\").replace('\\"', '"')] = \
                (f[0], f[2], f[8] if len(f) > 8 else "", "F2_CALLED" in f)
    return found


def limit(path):
    return int(re.search(r"^\.equ COPY_MAX, (\d+)", open(path).read(), re.M).group(1))


def routines(path, prefix, arm):
    """(label -> [(bytes, instruction, relocated?)], entry -> (bytes to copy, from))."""
    def run(tool, *args):
        return subprocess.run([prefix + tool, *args], check=True, text=True,
                              capture_output=True, cwd=os.path.dirname(path)).stdout
    with tempfile.TemporaryDirectory() as tmp:
        obj, data = os.path.join(tmp, "core.o"), os.path.join(tmp, "data")
        run("as", "-o", obj, os.path.basename(path))
        run("objcopy", "-O", "binary", "--only-section=.data", obj, data)
        code, now = {}, None
        for line in run("objdump", "-dr", obj).splitlines():
            m = re.match(r"[0-9a-f]+ <(\S+)>:", line)
            if m:
                now = code.setdefault(m.group(1), [])
                continue
            m = re.match(r"\s+[0-9a-f]+:\t([0-9a-f ]+?)\s*(?:\t(.*))?$", line)
            if m and now is not None:
                size = len(m.group(1).replace(" ", "")) // 2
                if m.group(2) is None:              # the rest of a long instruction
                    now[-1] = (now[-1][0] + size,) + now[-1][1:]
                else:
                    text = m.group(2).split(" // " if arm else "#")[0]
                    now.append((size, " ".join(text.split()), False))
            elif now and re.match(r"\s+[0-9a-f]+: R_", line):
                now[-1] = now[-1][:2] + (True,)
        blob, sizes = open(data, "rb").read(), {}
        for line in run("nm", obj).splitlines():
            m = re.match(r"([0-9a-f]+) d (dict_\w+)_off$", line)
            if m:
                at = int(m.group(1), 16)
                sizes[m.group(2)] = blob[at + 2], blob[at + 3]
    return code, sizes


def body(code, arm, rstack):
    """(why it may not be copied, or None; the bytes in front of its return)."""
    length = 0
    for size, text, moved in code:
        op, _, args = text.partition(" ")
        args = args.strip()
        if op in ("ret", "retq"):
            return None, length
        length += size
        if not (SAFE_ARM if arm else SAFE_X86).match(op) \
                and not (rstack and re.match(r"(push|pop)q?$", op)):
            return "has `%s`" % text, length
        if moved or "(%rip)" in args:
            return "holds an address: `%s`" % text, length
        if arm and re.search(r"\b[xw]30\b|\bx29\b", args):
            return "uses the return address: `%s`" % text, length
        if not rstack and re.search(r"\bsp\b" if arm else r"%[er]?[sb]pl?\b", args):
            return "uses the return stack: `%s`" % text, length
        if arm and op == "ldr" and "[" not in args:
            return "holds an address: `%s`" % text, length
    return "has no return", length


def skip(code, start):
    """The instructions from START bytes in, or none if one does not start there."""
    at = 0
    for i, (size, _, _) in enumerate(code):
        if at >= start:
            return code[i:] if at == start else []
        at += size
    return []


def main():
    paths = sys.argv[1:3]
    wrong, missing = [], []
    words = [marks(p) for p in paths]
    fits = []                                       # what could be marked, on each
    for path, what in zip(paths, words):
        arch, arm = path.split("/")[-2], "/arm64/" in path
        prefix = tools(arm)
        if prefix is None:
            missing.append(arch)
            continue
        code, sizes = routines(os.path.abspath(path), prefix, arm)
        most, good = limit(path), set()
        for name, (entry, label, marked, called) in what.items():
            length, start = sizes[entry]
            form = marked == "COPY_FORM"
            held = length
            why, length = body(skip(code.get(label, []), start), arm,
                               called and (arm or form))
            if not why and length <= most:
                good.add(name)
            say = None
            if marked and why:
                say = "is marked COPY, and " + why
            elif marked and length > most:
                say = "is marked COPY, and is %d bytes long: the limit is %d" % (length, most)
            elif held != (length if marked else 0):
                say = "is %d bytes long, and its header says %d" % (length, held)
            elif bool(start) != form:
                say = "starts %d bytes in, and is marked %s" % (start, marked or "nothing")
            if say:
                wrong.append("%s: %s %s" % (arch, name, say))
        fits.append(good)
    for name in sorted(set(words[0]) | set(words[1])):
        have = [bool(w.get(name, (0, 0, ""))[2]) for w in words]
        if have[0] != have[1]:
            wrong.append("%s is marked COPY on one architecture only" % name)
        elif not have[0] and fits and all(name in f for f in fits) \
                and name not in LEFT_OUT and not missing:
            wrong.append("%s could be marked COPY: mark it, or add it to LEFT_OUT" % name)
        if name in LEFT_OUT and not missing and (have[0] or not all(name in f for f in fits)):
            wrong.append("%s is in LEFT_OUT, and is marked COPY or could not be" % name)
    for line in wrong:
        print(line)
    if missing:
        print("not disassembled, for want of its binutils: " + " ".join(missing))
    print("%d may be copied: %s" % (sum(bool(w[2]) for w in words[0].values()),
                                    " ".join(n for n, w in words[0].items() if w[2])))
    return 1 if wrong else 3 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
