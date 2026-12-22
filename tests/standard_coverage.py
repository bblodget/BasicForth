#!/usr/bin/env python3
# BasicForth — Standard word coverage
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Asks a Forth which of the Forth 2012 standard's words it defines, and prints
# the answer per word set. A report, not a gate: missing words are not a
# failure. It only looks names up, so it says nothing about how they behave.
#
# Usage: standard_coverage.py [--forth CMD]
#   e.g. standard_coverage.py
#        standard_coverage.py --forth gforth
#        BASICFORTH_PATH=$PWD/src/forth tests/standard_coverage.py \
#            --forth src/arch/x86/basicforth

import argparse, os, re, shlex, subprocess, sys, textwrap

WORDS = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                     "standard-words.txt")
TIMEOUT = 120       # seconds; generous for an emulated Forth
WIDTH = 88

# Two ways to look a name up without running it. Each line prints a marker
# built by EMIT, so that a Forth which echoes its input cannot print it by
# accident. "@@<index> <flag>" is what a line leaves behind.
#
# FIND is the standard's own, and never fails. Where FIND takes something else
# (BasicForth's is not the counted-string one), tick is used: an unknown name
# abandons the line, so the marker never appears. Tick is not the first choice
# because some Forths refuse to tick a compile-only word.
FIND = "bl word {name} find nip 64 emit 64 emit {i} . . cr"
TICK = "' {name} drop 64 emit 64 emit {i} . 1 . cr"

PRESENT = ["dup", ":", ";", '."', "(", "\\", "if"]
ABSENT = ["no-such-word-qzx", "dup-qzx"]


class RunError(Exception):
    pass


def load_words():
    groups = []
    with open(WORDS, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("\\ ") or line == "\\" and not groups:
                continue
            if line.startswith("# "):
                groups.append((line[2:], []))
            else:
                groups[-1][1].append(line)
    return groups


def run(cmd, template, names):
    """Feed one lookup line per name; return {index: found} for those seen."""
    lines = [template.format(name=n, i=i) for i, n in enumerate(names, 1)]
    lines += ["64 emit 64 emit 0 . 1 . cr", "bye"]
    env = dict(os.environ, BASICFORTH_SESSION="0", BASICFORTH_EDITOR="0")
    try:
        p = subprocess.run(cmd, input=("\n".join(lines) + "\n").encode(),
                           capture_output=True, env=env, timeout=TIMEOUT)
    except OSError as e:
        raise RunError("cannot run %s: %s" % (cmd[0], e.strerror))
    except subprocess.TimeoutExpired:
        raise RunError("no answer within %d s" % TIMEOUT)
    out = p.stdout.decode(errors="replace")
    err = p.stderr.decode(errors="replace")
    if p.returncode != 0:
        raise RunError("the Forth exited with status %d\n%s"
                       % (p.returncode, (out + err)[-2000:]))
    if "core.fs not found" in err:
        raise RunError(err.strip())
    seen = {int(i): flag != "0"
            for i, flag in re.findall(r"@@(\d+) (-?\d+)", out)}
    if 0 not in seen:
        raise RunError("the run did not complete\n%s" % (out + err)[-2000:])
    del seen[0]
    return seen


def lookup(cmd, names):
    """Return the set of names the Forth defines."""
    controls = PRESENT + ABSENT
    for template in (FIND, TICK):
        seen = run(cmd, template, controls)
        found = [n for i, n in enumerate(controls, 1) if seen.get(i)]
        # FIND must answer for every name; tick is silent about unknown ones.
        if found == PRESENT and (template == TICK or len(seen) == len(controls)):
            break
    else:
        raise RunError("cannot look words up in this Forth: of the control "
                       "words it reported %s" % (" ".join(found) or "none"))
    seen = run(cmd, template, names)
    if template == FIND and len(seen) != len(names):
        raise RunError("only %d of %d lookups answered"
                       % (len(seen), len(names)))
    return {n for i, n in enumerate(names, 1) if seen.get(i)}


def report(groups, found):
    for title, words in groups:
        have = sum(w in found for w in words)
        head = "%-14s%4d/%-4d" % (title, have, len(words))
        missing = " ".join(w for w in words if w not in found)
        if not missing:
            print(head.rstrip())
            continue
        print(textwrap.fill(missing, WIDTH,
                            initial_indent=head + " missing: ",
                            subsequent_indent=" " * (len(head) + 10),
                            break_long_words=False, break_on_hyphens=False))


def main():
    ap = argparse.ArgumentParser(
        description="Report which Forth 2012 words a Forth defines.")
    ap.add_argument("--forth", default="basicforth", metavar="CMD",
                    help="command that starts the Forth (default: %(default)s)")
    args = ap.parse_args()

    groups = load_words()
    names = list(dict.fromkeys(w for _, words in groups for w in words))
    try:
        cmd = shlex.split(args.forth)
        if not cmd:
            raise RunError("--forth is empty")
        found = lookup(cmd, names)
    except RunError as e:
        print("standard_coverage: %s" % e, file=sys.stderr)
        return 1

    report(groups, found)
    print("%-14s%4d/%-4d distinct names (a name in two word sets counts once)"
          % ("TOTAL", len(found), len(names)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
