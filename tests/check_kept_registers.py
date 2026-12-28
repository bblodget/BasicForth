#!/usr/bin/env python3
# BasicForth — does every routine keep the registers of a loop?
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Check in a built binary that no routine loses the pair of the loop that runs.

Usage: check_kept_registers.py <path-to-basicforth>

A counted loop has its index in two registers, RBX and RBP on x86-64 and X27 and
X28 on ARM64 (docs/Conditionals.md), and whatever is called in the loop has to
leave them as they were. A primitive may use one if it saves it first and puts it
back. Forgetting that on one way out makes a loop go wrong, and only in a program
that calls that primitive in a loop and takes that way.

So this disassembles the binary. It follows every path through each routine and
keeps account of where the two registers are saved: at a return, and at a jump to
an address in a register, both have to hold what they held at the start. A call
is taken to keep them, since what is called is a routine as well. A routine that
loads the stack pointer unwinds to somewhere else, which restores the pair itself
or never goes back to a loop; those are listed.

A few routines of the x86-64 compiler hand each other the operands of a word in the
pair (INNER). They are no words. A call to one, or through known_table, is taken to
lose both, so whoever makes it has to have saved them.

Prints one line per routine that loses one, then the count, and exits 1 if there
are any. Exits 3 if there is no objdump for the binary's architecture.
"""
import bisect
import re
import shutil
import struct
import subprocess
import sys

# The prompt, where nothing depends on the pair. A path that gets there is done.
ENDS = ("repl_loop",)
# Not routines, like the instructions at a label that ends in _tmpl, which the
# compiler copies: the start of the program, and where a thread that faulted goes on
# in the middle of the trampoline.
INSIDE = ("_start", "forth_thread_done")
INNER = ("operands", "wait_write", "lay_flag", "lay_question", "add_known", "alu_items", "known_drop",
         "known_step", "known_add", "known_sub", "known_mul", "known_alu", "known_compare",
         "known_two_fetch", "known_plus_store", "known_two_store", "known_swap", "known_rot",
         "known_minus_rot", "known_nip", "known_scale", "known_shift", "known_fetch",
         "known_store", "known_tuck", "known_to_r", "known_unary", "known_two_div", "known_abs",
         "carry_back", "local_keep")


def disassemble(path):
    """(is it ARM64, [(address, instruction)], {address: symbol})"""
    with open(path, "rb") as f:
        machine = struct.unpack("<H", f.read(20)[18:20])[0]
    arm = machine == 183
    tool = arm and shutil.which("aarch64-linux-gnu-objdump") or shutil.which("objdump")
    if not tool:
        sys.exit(3)
    text = subprocess.run([tool, "-d", "--no-show-raw-insn", "-j", ".text", path],
                          capture_output=True, text=True).stdout
    code, names = [], {}
    for line in text.splitlines():
        m = re.match(r"([0-9a-f]+) <(.+)>:$", line)
        if m:
            names[int(m.group(1), 16)] = m.group(2)
        m = re.match(r"\s+([0-9a-f]+):\s+(\S.*)", line)
        if m:
            line = re.sub(r"\s+(//|#) .*", "", m.group(2))
            code.append((int(m.group(1), 16), re.sub(r"\s+", " ", line).strip()))
    if not code:                                # it cannot read this architecture
        sys.exit(3)
    return arm, code, names


# The state of a path: what the two registers hold, how much has been pushed, what is
# saved where, and how much had been pushed when the frame pointer was set. A
# register holds 0 or 1, which of the two values it had at the start, or None.
# `saved` is a set of (depth, value): the cell that is `depth` bytes below where
# the stack pointer was at the start.

def number(text):
    return int(text, 0)


def put(saved, depth, value):
    saved = frozenset(s for s in saved if s[0] != depth)
    return saved | {(depth, value)} if value is not None else saved


def get(saved, depth):
    return next((v for d, v in saved if d == depth), None)


X86 = {"rbx": 0, "ebx": 0, "bx": 0, "bl": 0, "bh": 0,
       "rbp": 1, "ebp": 1, "bp": 1, "bpl": 1}
READS_ONLY = re.compile(r"(cmp|test|push|bt|call|jmp|nop|ucomi|comi)[bwlq]?$")


def step_x86(line, state):
    """What one instruction does: (new state, where to)."""
    regs, depth, saved, frame = state
    op, _, args = line.partition(" ")
    if op in ("cs", "rep", "repz", "repnz", "lock", "bnd", "data16", "notrack"):
        op, _, args = args.partition(" ")
    if op == "ret":
        return state, "return"
    if op == "jmp":
        return state, "through" if args.startswith("*") else "jump"
    if op.startswith("j"):
        return state, "branch"
    if op in ("hlt", "ud2"):
        return state, "end"
    if op == "push" or op == "pushq":
        depth += 8
        value = regs[X86[args[1:]]] if args[1:] in ("rbx", "rbp") else None
        return (regs, depth, put(saved, depth, value), frame), "next"
    if op == "pop" or op == "popq":
        if args[1:] in ("rbx", "rbp"):
            regs = list(regs)
            regs[X86[args[1:]]] = get(saved, depth)
            regs = tuple(regs)
            if args == "%rbp":
                frame = None
        return (regs, depth - 8, put(saved, depth, None), frame), "next"
    m = re.fullmatch(r"\$(-?0x[0-9a-f]+),%rsp", args)
    if m and op in ("add", "sub"):
        n = number(m.group(1))
        return (regs, depth + (n if op == "sub" else -n), saved, frame), "next"
    if args.endswith(",%rsp") and not READS_ONLY.match(op):
        if op == "and":
            return state, "next"
        m = re.fullmatch(r"(-?0x[0-9a-f]+)?\(%rbp\),%rsp", args)
        if frame is not None and op == "lea" and m:
            return (regs, frame - number(m.group(1) or "0"), saved, frame), "next"
        if frame is not None and op == "mov" and args == "%rbp,%rsp":
            return (regs, frame, saved, frame), "next"
        return state, "unwind"
    if op == "mov" and args == "%rsp,%rbp":
        return ((regs[0], None), depth, saved, depth), "next"
    m = re.search(r"(?:^|,)(-?0x[0-9a-f]+)?\(%rsp\)$", args)
    if m and not READS_ONLY.match(op):          # it writes to the stack
        at = depth - number(m.group(1) or "0")
        source = re.match(r"%(\w+),", args)
        value = regs[X86[source.group(1)]] if op == "mov" and source and \
            source.group(1) in ("rbx", "rbp") else None
        return (regs, depth, put(saved, at, value), frame), "next"
    if READS_ONLY.match(op):
        return state, "next"
    changed = re.findall(r"(?:^|,)%(\w+)$", args)
    if op.startswith("xchg") or op.startswith("cmpxchg") or op.startswith("xadd"):
        changed = re.findall(r"%(\w+)", re.sub(r"\([^)]*\)", "", args))
    for name in changed:
        if name in X86:
            m = re.fullmatch(r"(-?0x[0-9a-f]+)?\(%rsp\),%\w+", args)
            value = get(saved, depth - number(m.group(1) or "0")) if op == "mov" and m else None
            regs = list(regs)
            regs[X86[name]] = value
            regs = tuple(regs)
            if X86[name] == 1:
                frame = None
    return (regs, depth, saved, frame), "next"


ARM = {"x27": 0, "w27": 0, "x28": 1, "w28": 1}
STORES = re.compile(r"(st|cmp|cmn|tst|ccmp|ccmn|msr|dmb|dsb|isb|dc|ic|nop|svc|prfm)")


def step_arm(line, state):
    regs, depth, saved, frame = state
    op, _, args = line.partition(" ")
    if op == "ret":
        return state, "return"
    if op == "br":
        return state, "through"
    if op == "b":
        return state, "jump"
    if op.startswith("b.") or op in ("cbz", "cbnz", "tbz", "tbnz"):
        return state, "branch"
    if op in ("bl", "blr"):
        return state, "next"
    if op in ("udf", "brk") or op.startswith("."):
        return state, "end"
    m = re.fullmatch(r"sp, sp, #(0x[0-9a-f]+)(, lsl #12)?", args)
    if m and op in ("add", "sub"):
        n = number(m.group(1)) << (12 if m.group(2) else 0)
        return (regs, depth + (n if op == "sub" else -n), saved, frame), "next"
    if args.startswith("sp, "):
        if op == "mov" and args == "sp, x29" and frame is not None:
            return (regs, frame, saved, frame), "next"
        if op in ("add", "sub", "mov", "and"):
            return state, "unwind"
    if op == "mov" and args == "x29, sp":
        return (regs, depth, saved, depth), "next"
    m = re.fullmatch(r"(\w+)(?:, (\w+))?, \[sp(?:, #(-?\d+))?\](!|, #(-?\d+))?", args)
    if m and op in ("str", "stp", "ldr", "ldp"):
        named = [r for r in m.group(1, 2) if r]
        at = depth - int(m.group(3) or 0)
        regs = list(regs)
        for i, name in enumerate(named):
            if op.startswith("st"):
                saved = put(saved, at - 8 * i, regs[ARM[name]] if name in ARM else None)
            elif name in ARM:
                regs[ARM[name]] = get(saved, at - 8 * i)
            elif name == "x29":
                frame = None
        if m.group(4) == "!":
            depth = at
        elif m.group(4):
            depth -= int(m.group(5))
        saved = frozenset(s for s in saved if s[0] <= depth)
        return (tuple(regs), depth, saved, frame), "next"
    if STORES.match(op):
        return state, "next"
    names = args.split(", ")
    changed = names[:2] if op.startswith("ldp") or op.startswith("ldxp") else names[:1]
    if any(name in ARM for name in changed):
        regs = tuple(None if any(ARM.get(name) == i for name in changed) else v
                     for i, v in enumerate(regs))
    if "x29" in changed:
        frame = None
    return (regs, depth, saved, frame), "next"


def main():
    path = sys.argv[1]
    arm, code, names = disassemble(path)
    index = {at: i for i, (at, _) in enumerate(code)}
    step, pair = (step_arm, ("X27", "X28")) if arm else (step_x86, ("RBX", "RBP"))
    starts = sorted(names)

    def name(at):
        i = bisect.bisect(starts, at) - 1
        base = starts[i]
        return names[base] + ("+0x%x" % (at - base) if at != base else "")

    def target(line):
        m = re.search(r"\b(?:0x)?([0-9a-f]+) <", line)
        return int(m.group(1), 16) if m else None

    # exit or exit_group, whose number was loaded just before.
    number_of = r"mov x8, #0x5[de]\b" if arm else r"mov \$0x(3c|e7),%[er]ax"

    def exits(i):
        return code[i][1].startswith(("syscall", "svc")) and \
            any(re.match(number_of, line) for _, line in code[max(0, i - 4):i])

    # Every routine that has a name or is called.
    routines = {at for at, n in names.items() if at in index
                and n not in INSIDE and not n.endswith("_tmpl")}
    for _, line in code:
        if re.match(r"(call|bl) ", line) and target(line) in index:
            routines.add(target(line))
    ends = {at for at, n in names.items() if n in ENDS}
    inner = {at for at, n in names.items() if n in INNER and not arm}
    routines -= ends

    lost, borrow, unwind = {}, set(), set()
    for start in sorted(routines):
        todo, seen = [(start, ((0, 1), 0, frozenset(), None))], set()
        while todo:
            at, state = todo.pop()
            # How much has been pushed is not in the key: a loop that pushes digits
            # is gone through once.
            while at in index and at not in ends and (at, state[0], state[2]) not in seen:
                seen.add((at, state[0], state[2]))
                line = code[index[at]][1]
                state, to = step(line, state)
                if not arm and line.startswith("call ") and \
                        (target(line) in inner or re.match(r"call \*\(%rax,%rdi", line)):
                    state = ((None, None),) + state[1:]
                if state[0] != (0, 1):
                    borrow.add(start)
                if to in ("return", "through") and start not in inner:
                    for i in 0, 1:
                        if state[0][i] != i:
                            lost.setdefault(start, "loses %s at %s (%s)" %
                                            (pair[i], name(at), line))
                    break
                if to in ("return", "through"):
                    break
                if to == "unwind":
                    unwind.add(start)
                    break
                if to == "end" or exits(index[at]):
                    break
                if to == "jump":
                    at = target(line)
                    if at in routines - inner and state[0] == (0, 1) and not state[2]:
                        break               # it is checked by itself
                    continue
                if to == "branch":
                    todo.append((target(line), state))
                i = index[at] + 1
                at = code[i][0] if i < len(code) else None
    for start, why in lost.items():
        print("%s %s" % (name(start), why))
    if "--list" in sys.argv:
        for what, group in ("borrows", borrow), ("unwinds", unwind):
            for start in sorted(group):
                print("%s %s" % (what, name(start)))
    print("%d routines, %d use %s or %s, %d lose one"
          % (len(routines), len(borrow), *pair, len(lost)))
    return 1 if lost or not borrow else 0


if __name__ == "__main__":
    sys.exit(main())
