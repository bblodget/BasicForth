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

One jump is allowed: a conditional one to that return, which in a copy goes to the first
instruction behind it. There the compiler counts on the fewer items of the two ways (`?dup`).

The words that work on the return stack, marked F2_CALLED, are the exception to
the last of these. What is copied may use it, but may not look for a return
address. On x86-64 that is other code than the routine's, COPY_FORM, laid down
after it. On ARM64 the routine leaves X30 alone and is copied as it is.

A copy may not change the registers that items are kept in either, so that the compiler
can leave something in one of them across it.

So this assembles each core.s and disassembles what comes out: the same code that
is linked into the binary, with a relocation left in it wherever an instruction
holds an address. It checks each marked primitive, that the number of bytes
in its header is the number in front of its return, that it is within COPY_MAX,
and that both architectures mark the same ones. A primitive that would qualify on
both, and is not marked, has to be in LEFT_OUT below with the reason. Prints one
line per disagreement, and exits 1 if there are any.

The header also says how many items the primitive needs, how many more it
leaves, and where its probe is: the load whose result nothing uses, there to fault
if there are too few. The compiler leaves a probe out where it knows that the items
are there (docs/Compiler.md, "Probes Left Out"), and it believes the header. So all
three are worked out here from the instructions as well.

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
    "(latest@)": "for tools, where speed does not matter",
    "(acq@)": "for threads.fs, where a call is not what it costs",
    "(code-here)": "for tools and tests, where speed does not matter",
    "(dict-record)": "a number, asked for once",
    "(loc-max)": "a number, asked for once",
    "(dstack-size)": "a number, asked for once",
    "(thread-rsize)": "a number, asked for once",
    "(guard-size)": "a number, asked for once",
}

# Any instruction not on its architecture's list is not safe to copy, so a new one
# has to be looked at before it passes.
SAFE_X86 = re.compile(
    r"(xchg|mov(z[bwl]+|s[bwl]+|abs|[bwlq])?|lea|add|sub|and|or|xor|not|neg|imul|mul|"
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
    """name -> (entry, label, mark or "", F2_CALLED?, the rest), in the source's order."""
    found = {}
    for line in open(path):
        if line.startswith("DEFWORD "):
            f = re.findall(r'"(?:\\.|[^"])*"|[^,\s]+', line[8:])
            found[f[1].strip('"').replace("\\\\", "\\").replace('\\"', '"')] = \
                (f[0], f[2], f[8] if len(f) > 8 else "", "F2_CALLED" in f, f[9:])
    return found


def limit(path):
    return int(re.search(r"^\.equ COPY_MAX, (\d+)", open(path).read(), re.M).group(1))


def routines(path, prefix, arm):
    """(label -> [(bytes, instruction, relocated?, address)], entry -> (bytes to copy, from),
    entry -> what its header says of the stack)."""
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
            at = int(line.split(":")[0], 16) if m else 0
            if m and now is not None:
                size = len(m.group(1).replace(" ", "")) // 2
                if m.group(2) is None:              # the rest of a long instruction
                    now[-1] = (now[-1][0] + size,) + now[-1][1:]
                else:
                    text = m.group(2).split(" // " if arm else "#")[0]
                    now.append((size, " ".join(text.split()), False, at))
            elif now and re.match(r"\s+[0-9a-f]+: R_", line):
                now[-1] = now[-1][:2] + (True,) + now[-1][3:]
        blob, sizes, stacks = open(data, "rb").read(), {}, {}
        for line in run("nm", obj).splitlines():
            m = re.match(r"([0-9a-f]+) d (dict_\w+)_off$", line)
            if m:
                at = int(m.group(1), 16)
                sizes[m.group(2)] = blob[at + 2], blob[at + 3]
                stacks[m.group(2)] = blob[at - 2] | blob[at - 1] << 8
    return code, sizes, stacks


def uses(text, reg):
    """Does this instruction read "ax" or "cx" first, or write it? Or None."""
    op, _, args = text.partition(" ")
    name = re.compile(r"%%(r%s|e%s|%s|%sl|%sh)\b" % (reg, reg, reg, reg[0], reg[0]))
    parts = re.split(r",(?![^(]*\))", args)
    if reg == "ax" and (op == "cqto" or re.match(r"i?mul", op) and len(parts) == 1):
        return "read"
    if not name.search(args):
        return None
    if op.startswith("xor") and parts[0] == parts[-1]:
        return "write"
    if op.startswith(("mov", "lea", "pop")) and re.fullmatch(r"%%[re]%s" % reg, parts[-1]) \
            and not any(name.search(p) for p in parts[:-1]):
        return "write"
    return "read"


def skips(code, arm):
    """Where the conditional jumps to the return are in CODE."""
    end = next((i for i, c in enumerate(code) if c[1].startswith("ret")), len(code))
    found = []
    for i, (_, text, *_) in enumerate(code[:end]):
        m = re.match(r"cbn?z [xw]\d+, ([0-9a-f]+)" if arm else r"(?!jmp)j[a-z]+ ([0-9a-f]+)", text)
        if m and end < len(code) and code[end][3] == int(m.group(1), 16):
            found.append(i)
    return found


def on_stack_arm(code):
    """on_stack for ARM64. A probe is a load into xzr that leaves x19 where it is."""
    moved = need = 0
    probes = []
    for i, (size, text, *_) in enumerate(code):
        op, _, args = text.partition(" ")
        if "x19" not in args or re.search(r"\[x19, x\d+, lsl #3\]$", args):
            continue                                        # not one with an index
        m = re.fullmatch(r"(\w+(?:, \w+)?), \[x19(?:, #(-?\d+))?\](!)?(?:, #(-?\d+))?", args)
        if not m or op not in ("ldr", "ldp", "str", "stp") or "x19" in m.group(1):
            raise ValueError("uses x19 in `%s`" % text)
        at = moved + int(m.group(2) or 0)
        if m.group(3):
            moved = at
        moved += int(m.group(4) or 0)
        if op.startswith("st"):
            continue                                        # a store is no proof
        need = max(need, (at + (8 if op == "ldp" else 0)) // 8 + 1)
        if op == "ldr" and m.group(1) == "xzr" and not m.group(3) and not m.group(4):
            probes.append((i, size))
    return need, -moved // 8, probes


def on_stack(code, arm):
    """(items needed, net, where the probe is, its bytes), from the instructions."""
    jumps = skips(code, arm)
    code = code[:next(i for i, c in enumerate(code) if c[1].startswith("ret"))]
    count = on_stack_arm if arm else on_stack_x86
    need, net, probes = count(code)
    net = min([net] + [count(code[:i])[1] for i in jumps])
    if not probes:
        return need, net, "0", 0
    if len(probes) > 1:
        raise ValueError("has %d probes" % len(probes))
    i, size = probes[0]
    where = "P_FIRST" if i == 0 else "P_LAST" if i == len(code) - 1 else "P_KEPT"
    return need, net, where, size


def on_stack_x86(code):
    """(items needed, net, [(index of a probe, its bytes)])."""
    moved = need = 0
    probes = []
    for i, (size, text, *_) in enumerate(code):
        op, _, args = text.partition(" ")
        m = re.fullmatch(r"\$0x([0-9a-f]+),%r15", args)
        if m:
            moved += int(m.group(1), 16) * {"add": 1, "sub": -1}[op]
            continue
        if re.search(r"(^|,)%r15$", args):
            raise ValueError("moves %%r15 with `%s`" % text)
        m = re.search(r"(0x[0-9a-f]+)?\(%r15\)", args)     # not one with an index
        if not m or args.endswith(")") and op.startswith("mov"):
            continue                                        # a store is no proof
        need = max(need, (moved + int(m.group(1) or "0", 16)) // 8 + 1)
        m = re.fullmatch(r"(?:0x[0-9a-f]+)?\(%r15\),%r([ac]x)", args)
        if op == "mov" and m:
            then = [u for u in (uses(t, m.group(1)) for _, t, *_ in code[i + 1:]) if u]
            if not then or then[0] == "write":
                probes.append((i, size))
    return need, -moved // 8, probes


def stack_wrong(code, fields, held, arm):
    """What is wrong with NEED, NET and PROBE of a DEFWORD and the header, or None."""
    try:
        need, net, where, size = on_stack(code, arm)
    except ValueError as e:
        return str(e)
    fields = list(fields) + ["0"] * (3 - len(fields))
    if fields != [str(need), str(net), where]:
        return "needs %d, nets %d and has its probe at %s, and its line says %s" \
            % (need, net, where, " ".join(fields))
    want = need | (net + 8) << 4 | (size << 8 if where == "P_FIRST" else
                                    size << 12 if where == "P_LAST" else 0)
    if held != want:
        return "has 0x%04x in its header for the stack, and not 0x%04x" % (held, want)
    return None


def body(code, arm, rstack):
    """(why it may not be copied, or None; the bytes in front of its return)."""
    length = 0
    jumps = skips(code, arm)
    for i, (size, text, moved, _) in enumerate(code):
        op, _, args = text.partition(" ")
        args = args.strip()
        if op in ("ret", "retq"):
            return None, length
        length += size
        if i in jumps:
            continue
        if not (SAFE_ARM if arm else SAFE_X86).match(op) \
                and not (rstack and re.match(r"(push|pop)q?$", op)):
            return "has `%s`" % text, length
        if moved or "(%rip)" in args:
            return "holds an address: `%s`" % text, length
        if arm and re.search(r"\b[xw]30\b|\bx29\b", args):
            return "uses the return address: `%s`" % text, length
        if not rstack and re.search(r"\bsp\b" if arm else r"%[er]?[sb]pl?\b", args):
            return "uses the return stack: `%s`" % text, length
        if re.search(r"\b[xw][1-8]\b" if arm else r"%(r8|r9|r1[01]|[re]?[sd]i)[bwdl]?\b", args):
            return "uses a register for items: `%s`" % text, length
        if arm and op == "ldr" and "[" not in args:
            return "holds an address: `%s`" % text, length
    return "has no return", length


def skip(code, start):
    """The instructions from START bytes in, or none if one does not start there."""
    at = 0
    for i, (size, *_) in enumerate(code):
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
        code, sizes, stacks = routines(os.path.abspath(path), prefix, arm)
        most, good = limit(path), set()
        for name, (entry, label, marked, called, rest) in what.items():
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
            elif marked:
                say = stack_wrong(skip(code[label], start), rest, stacks[entry], arm)
            elif stacks[entry] or rest:
                say = "says what it does to the stack, and is not marked"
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
