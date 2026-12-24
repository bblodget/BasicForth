#!/usr/bin/env python3
# BasicForth — which primitives may the compiler work out itself?
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Check the F2_PURE and F2_WAITS flags and the K_ codes in both core.s files.

Usage: check_known_primitives.py <x86 core.s> <arm64 core.s>

With all its operands known, a primitive with F2_PURE is run while compiling
(docs/Compiler.md, "Waiting Items"). That is right only if its results depend on
nothing but its inputs and it cannot trap: a flag on the wrong one would freeze a
value, or fault in the compiler. The header also says how many inputs it has, and
the compiler believes that.

So this reads the source. It follows every path through every primitive in the
dictionary. A pure one touches the data stack and registers and nothing else: no
other memory, no call, no system call, no division. The deepest item it reads
or writes over is its number of inputs. A primitive that passes all that and has no flag is
reported too, and so is any flag, input count or K_ code that the two
architectures do not agree on. Prints one line per disagreement, and exits 1 if
there are any.
"""
import re
import sys

from check_called_primitives import Source, expr, step_arm, step_x86

# Passes the walk on ARM64 and is left out: a conversion to floating point also
# depends on the rounding mode, and x86-64 reaches its scale in memory.
LEFT_OUT = {">f32"}


def fields(path):
    """name -> (Flags2, known code, inputs), as written."""
    found = {}
    for line in open(path):
        if line.startswith("DEFWORD "):
            f = re.findall(r'"(?:\\.|[^"])*"|[^,\s]+', line[8:])
            f += ["0"] * (8 - len(f))
            found[f[1].strip('"')] = (f[2], f[5], f[6], f[7])
    return found


def touch_x86(line, equ):
    """(why it is not pure, bytes the stack moves, offsets touched)."""
    op, _, args = line.partition(" ")
    args = args.strip()
    if re.match(r"i?div", op):
        return "divides", 0, []
    if op in ("call", "syscall") or args.startswith("*"):
        return "calls", 0, []
    if op.startswith("rep"):
        return "uses memory off the stack", 0, []
    m = re.fullmatch(r"\$(.+), %r15", args)
    if m and op in ("add", "sub"):
        n = expr(m.group(1), equ)
        return None, n if op == "add" else -n, []
    m = re.fullmatch(r"([^()]*)\(%r15\), %r15", args)
    if m and op == "lea":
        return None, expr(m.group(1) or "0", equ), []
    if args.endswith(", %r15") or re.search(r"%r1[23]", args):
        return "moves a register of the engine's", 0, []
    seen = []
    for off, base in re.findall(r"([\w+\-*() ]*)\((%[^)]*)\)", args):
        if op == "lea":
            continue
        if base != "%r15":
            return "uses memory off the stack", 0, []
        seen.append(expr(off.strip() or "0", equ))
    if ":" in args:
        return "uses memory off the stack", 0, []
    return None, 0, seen


def touch_arm(line, equ):
    op, _, args = line.partition(" ")
    op, args = op.upper(), args.strip()
    if op in ("SDIV", "UDIV"):
        return "divides", 0, []
    if op in ("BL", "BLR", "BR", "SVC"):
        return "calls", 0, []
    if op in ("ADR", "ADRP", "MRS", "TLS_ADDR"):
        return "uses memory off the stack", 0, []
    m = re.fullmatch(r"X19, X19, #(.+)", args)
    if m and op in ("ADD", "SUB"):
        n = expr(m.group(1), equ)
        return None, n if op == "ADD" else -n, []
    if re.match(r"X(19|21|22)\b", args) and not op.startswith("ST"):
        return "moves a register of the engine's", 0, []
    m = re.search(r"\[([^\],]+)(?:, #([^\]]+))?\](!?)(?:, #(.+))?$", args)
    if not m:
        return ("uses memory off the stack" if "[" in args else None), 0, []
    if m.group(1) != "X19":
        return "uses memory off the stack", 0, []
    first, move = expr(m.group(2) or "0", equ), 0
    if m.group(3):
        first, move = 0, first
    if m.group(4):
        move = expr(m.group(4), equ)
    at = move + first if m.group(3) else first
    return None, move, [at, at + 8] if op in ("LDP", "STP") else [at]


def walk(src, label):
    """(why this routine is not pure, or None; how many items it takes)."""
    step, touch = (step_arm, touch_arm) if src.arm else (step_x86, touch_x86)
    start = src.find(label, 0)
    if start is None:
        return "is elsewhere", 0
    todo, seen, deepest = [(start, 0)], set(), 0
    while todo:
        at, moved = todo.pop()
        while (at, moved) not in seen:
            seen.add((at, moved))
            line = src.code[at]
            why, by, spots = touch(line, src.equ)
            if why:
                return why, 0
            for r in spots:
                deepest = max(deepest, moved + r + 8)
            moved += by
            bad, _, _, to = step(src, line, 0, None)
            if bad or line.upper().startswith("PUSH"):
                return "uses the return stack", 0
            if to == "end":
                break
            if to != "next":
                kind, name = to.split(" ", 1)
                there = src.find(name, at)
                if there is None:
                    return "leaves the file", 0
                if kind == "jump":
                    at = there
                    continue
                todo.append((there, moved))
            at += 1
    return None, deepest // 8


def main():
    wrong = 0
    words = []
    for path in sys.argv[1:3]:
        src, what = Source(path), fields(path)
        words.append(what)
        for name, (label, flags2, known, inputs) in what.items():
            flag = "F2_PURE" in flags2
            why, items = walk(src, label)
            say = None
            if flag and why:
                say = "has F2_PURE, and " + why
            elif flag and items != int(inputs):
                say = "takes %d inputs, and its header says %s" % (items, inputs)
            elif not flag and not why and items and name not in LEFT_OUT:
                say = "is pure, and has no F2_PURE"
            if say:
                wrong += 1
                print("%s: %s %s" % (path.split("/")[-2], name, say))
    x86, arm = words
    for name in sorted(set(x86) | set(arm)):
        a, b = x86.get(name, ("",) * 4)[1:], arm.get(name, ("",) * 4)[1:]
        if a != b:
            wrong += 1
            print("%s: x86 has %s and arm64 %s" % (name, a, b))
    codes = [re.findall(r"\.equ (K_\w+), +(\d+)", open(p).read()) for p in sys.argv[1:3]]
    if codes[0] != codes[1] or not codes[0]:
        wrong += 1
        print("the K_ codes differ")
    print("%d are pure, %d have a short form, %d see to what waits"
          % (sum("F2_PURE" in w[1] for w in x86.values()),
             sum(w[2] != "0" for w in x86.values()),
             sum("F2_WAITS" in w[1] for w in x86.values())))
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
