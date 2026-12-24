#!/usr/bin/env python3
# BasicForth — which primitives have to be called?
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Check the F2_CALLED flags in core.s against the code they describe.

Usage: check_called_primitives.py <path-to-core.s>

A definition that ends in a call to a primitive ends in a jump to it
(docs/Compiler.md), unless the primitive carries F2_CALLED: it depends on having
been called, because it reads or moves what is on the return stack below its own
frame, or its return address, or runs an xt of the program's with nothing of its
own under it. Forgetting the flag on one makes programs go wrong in ways no
other test need notice.

So this reads the source. It follows every path through every primitive in the
dictionary and tracks how much the code has pushed: a pop, a read or a return
that goes past that is the thing the flag is for. So is a jump to an address in a
register. Prints one line per disagreement, and exits 1 if there are any.
"""
import os
import re
import sys


def expr(text, equ):
    """An assembler constant: digits, + - *, parentheses and .equ names."""
    text = re.sub(r"[A-Za-z_]\w*", lambda m: str(equ[m.group(0)]),
                  re.sub(r"0x[0-9a-fA-F]+", lambda m: str(int(m.group(0), 16)), text))
    if not re.fullmatch(r"[\d+\-*/() ]+", text):
        raise ValueError(text)
    return int(eval(text, {"__builtins__": {}}))


def stack_macros(path, comment):
    """name -> (parameters, lines) for the macros in the stack.inc beside PATH.
    A parameter is its name and what it is when left out."""
    found, now = {}, None
    path = os.path.join(os.path.dirname(path), "stack.inc")
    for line in open(path) if os.path.exists(path) else ():
        line = line.split(comment)[0].strip()
        if line.startswith(".macro"):
            _, name, *params = line.replace(",", " ").split()
            now = found[name] = ([p.partition("=")[::2] for p in params], [])
        elif line.startswith(".endm"):
            now = None
        elif line and now:
            now[1].append(line)
    return found


def expand(line, macros, equ):
    """What LINE assembles to: the lines of the macro it names, or itself."""
    name, _, args = line.partition(" ")
    if name not in macros:
        return [line]
    params, body = macros[name]
    args = [arg.strip() for arg in args.split(",") if arg.strip()]
    for i, (param, default) in enumerate(params):
        arg = args[i] if i < len(args) else default
        body = [b.replace("\\" + param, arg) for b in body]
    out, taken = [], []                 # taken: for each .if, has a part been used?
    for b in body:
        m = re.match(r"\.(if|elseif|else|endif)\b(.*)", b)
        if not m:
            if all(use for use, _ in taken):
                out += expand(b, macros, equ)
            continue
        if m.group(1) != "if":
            _, had = taken.pop()
        if m.group(1) == "endif":
            continue
        use = True
        if m.group(1) != "else":
            a, b = m.group(2).split("==")
            use = expr(a, equ) == expr(b, equ)
        if m.group(1) == "if":
            had = False
        taken.append((use and not had, use or had))
    return out


class Source:
    def __init__(self, path):
        self.arm = "/arm64/" in path or "ADRP" in open(path).read()
        self.code, self.labels, self.words, self.equ = [], {}, [], {}
        comment = "//" if self.arm else "#"
        macro, macros = False, stack_macros(path, comment)
        config = os.path.join(os.path.dirname(path), "../../config.inc")
        for line in open(config):
            m = re.match(r"\s*\.equ\s+(\w+)\s*,\s*(\d+)\b", line)
            if m:
                self.equ[m.group(1)] = int(m.group(2))
        for raw in open(path):
            line = raw.split(comment + " ")[0].strip() if not raw.lstrip().startswith(comment) else ""
            if line.startswith(".macro"):
                macro = True
            if line.startswith(".endm"):
                macro = False
                continue
            if macro or not line:
                continue
            m = re.match(r"\.equ\s+(\w+)\s*,\s*(.+)", line)
            if m:
                try:
                    self.equ[m.group(1)] = expr(m.group(2), self.equ)
                except (KeyError, ValueError):  # not a size: ". - table"
                    pass
                continue
            if line.startswith("DEFWORD "):
                f = re.findall(r'"(?:\\.|[^"])*"|[^,\s]+', line[8:])
                self.words.append((f[1].strip('"').replace('\\"', '"').replace("\\\\", "\\"),
                                   f[2], "F2_CALLED" in line))
                continue
            while True:
                m = re.match(r"([.\w$]+):\s*(.*)", line)
                if not m:
                    break
                self.labels.setdefault(m.group(1), []).append(len(self.code))
                line = m.group(2)
            if line and not line.startswith("."):
                self.code += expand(line, macros, self.equ)

    def find(self, name, at):
        """The index a label stands for, or None if it is in another file."""
        m = re.fullmatch(r"(\d+)([fb])", name)
        if m:
            spots = self.labels.get(m.group(1), [])
            spots = [s for s in spots if s > at] if m.group(2) == "f" else \
                    [s for s in reversed(spots) if s <= at]
            return spots[0] if spots else None
        return self.labels[name][0] if name in self.labels else None


def step_x86(src, line, depth, frame):
    """What one instruction does: (complaint, new depth, new frame, where to)."""
    op, _, args = line.partition(" ")
    args = args.strip()
    if re.match(r"push", op):
        return None, depth + 8, frame, "next"
    if re.match(r"pop[lq]?$", op):
        return ("pops past its own frame" if depth <= 0 else None), depth - 8, frame, "next"
    if op.startswith("ret"):
        return ("returns with its frame unbalanced" if depth else None), depth, frame, "end"
    m = re.search(r"([\w+\-*() ]*)\(%rsp[,)]", args)
    if m and op != "lea" and expr(m.group(1).strip() or "0", src.equ) >= depth:
        return "reads past its own frame", depth, frame, "next"
    if args.endswith(", %rsp"):
        value = args[:-len(", %rsp")].strip()
        if op in ("add", "sub") and value.startswith("$"):
            n = expr(value[1:], src.equ)
            depth += n if op == "sub" else -n
            return ("drops past its own frame" if depth < 0 else None), depth, frame, "next"
        if op == "and":
            return None, depth, frame, "next"
        m = re.fullmatch(r"(-?\d*)\(%rbp\)", value)
        if op == "lea" and m and frame is not None:
            return None, frame - int(m.group(1) or 0), frame, "next"
        return None, depth, frame, "end"        # unwinds to somewhere it saved
    if op == "mov" and args == "%rsp, %rbp":
        return None, depth, depth, "next"
    if op == "jmp":
        if args.startswith("*%"):
            return "jumps to an address in a register", depth, frame, "end"
        if args.startswith("*"):                # through a table of its own
            return None, depth, frame, "end"
        return None, depth, frame, "jump " + args
    if re.fullmatch(r"j[a-z]+", op):
        return None, depth, frame, "branch " + args
    return None, depth, frame, "next"


def step_arm(src, line, depth, frame):
    op, _, args = line.partition(" ")
    op, args = op.upper(), args.strip()
    m = re.search(r"\[SP(?:, #([^\]]+))?\](!|, #(.+))?$", args)
    if m:
        first, bang, post = m.group(1), m.group(2), m.group(3)
        if bang == "!":
            depth -= expr(first, src.equ)
            return ("moves past its own frame" if depth < 0 else None), depth, frame, "next"
        if expr(first or "0", src.equ) >= depth:
            return "reads past its own frame", depth, frame, "next"
        if post:
            depth -= expr(post, src.equ)
        return None, depth, frame, "next"
    m = re.fullmatch(r"SP, SP, #(.+)", args)
    if m and op in ("ADD", "SUB"):
        n = expr(m.group(1), src.equ)
        depth += n if op == "SUB" else -n
        return ("drops past its own frame" if depth < 0 else None), depth, frame, "next"
    if op == "MOV" and args.startswith("SP,"):
        if args == "SP, X29" and frame is not None:
            return None, frame, frame, "next"
        return None, depth, frame, "end"
    if op == "MOV" and args == "X29, SP":
        return None, depth, depth, "next"
    if re.search(r"\bX30\b", args):             # saving it went by above
        return "uses its return address", depth, frame, "next"
    if op == "RET":
        return ("returns with its frame unbalanced" if depth else None), depth, frame, "end"
    if op == "BR":
        return "jumps to an address in a register", depth, frame, "end"
    if op == "B":
        return None, depth, frame, "jump " + args
    if op.startswith("B.") or op in ("CBZ", "CBNZ", "TBZ", "TBNZ"):
        return None, depth, frame, "branch " + args.split(",")[-1].strip()
    return None, depth, frame, "next"


# Jumps through a register that are not to a word of the program's. compile_word
# goes through its table, and the C call paths return through X15.
OWN_JUMPS = {"BR X10", "BR X15"}


def complaint(src, label):
    """The first way this routine depends on having been called, or None."""
    step = step_arm if src.arm else step_x86
    start = src.find(label, 0)
    if start is None:
        return None
    todo, seen = [(start, 0, None)], set()
    while todo:
        at, depth, frame = todo.pop()
        while at < len(src.code) and (at, depth, frame) not in seen:
            seen.add((at, depth, frame))
            line = src.code[at]
            if line in OWN_JUMPS:
                break
            bad, depth, frame, to = step(src, line, depth, frame)
            if bad:
                return "%s (%s)" % (bad, line)
            if to == "end":
                break
            if to != "next":
                kind, name = to.split(" ", 1)
                there = src.find(name, at)
                if kind == "jump":
                    if there is None:           # platform_linux.s or main.s
                        break
                    at = there
                    continue
                if there is not None:
                    todo.append((there, depth, frame))
            at += 1
    return None


def main():
    src = Source(sys.argv[1])
    wrong = 0
    marked = []
    for name, label, flag in src.words:
        why = complaint(src, label)
        if flag:
            marked.append(name)
        if bool(why) != flag:
            wrong += 1
            print("%s %s: %s" % (name, label, why + ", and has no F2_CALLED" if why
                                 else "has F2_CALLED, and does not need it"))
    print("%d primitives, %d have to be called: %s"
          % (len(src.words), len(marked), " ".join(sorted(marked))))
    return 1 if wrong or len(src.words) < 200 else 0


if __name__ == "__main__":
    sys.exit(main())
