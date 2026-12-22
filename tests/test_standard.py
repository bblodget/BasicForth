#!/usr/bin/env python3
# BasicForth — The standard core tests
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Loads John Hayes' tester and the core tests in tests/standard/ into a Forth,
# and compares the tests that fail with tests/standard/expected-failures.txt.
# The run passes when the two are the same: a failure that is not listed fails
# it, and so does a listed one that now passes. See docs/Testing_Framework.md.
#
# The test files are copies and are not edited. A line that ends the load (an
# error, not a wrong answer) is listed as "stops". It is left blank in the main
# run, so that the rest can load, and then tried in a run of its own that must
# still stop there.
#
# The environment is passed on to the Forth, so a switch that it reads from
# there can be set for a whole run.
#
# A run that takes longer than STANDARD_TIMEOUT seconds fails.
#
# Usage: test_standard.py [--dir DIR] <forth-command...>
#   e.g. ./test_standard.py ./src/arch/x86/basicforth
#        ./test_standard.py qemu-aarch64-static -L /usr/aarch64-linux-gnu \
#                           ./src/arch/arm64/basicforth
#   --dir takes the test files and the list from another directory, for the
#   self-test in test_standard_selftest.py.

import os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
SUPPORT = ["prelude.fs", "tester.fs", "ttester.fs"]
TESTS = ["coretest.fs", "postpone.fs"]          # in this order, in one session
LIST = "expected-failures.txt"
REASONS = ("deliberate: ", "bug: ", "missing: ")

args = sys.argv[1:]
DIR = os.path.join(HERE, "standard")
if args[:1] == ["--dir"] and len(args) > 1:
    DIR, args = os.path.abspath(args[1]), args[2:]
if not args:
    print("usage: test_standard.py [--dir DIR] <forth-command...>")
    sys.exit(2)
# Runs happen in a scratch directory, so a relative path has to be made
# absolute. Anything that is not a path (qemu's name, its flags) stays.
CMD = [os.path.abspath(a) if a.startswith("./") or os.path.exists(a) else a
       for a in args]
TIMEOUT = 60 if len(CMD) == 1 else 300          # seconds; emulation is slow
TIMEOUT = float(os.environ.get("STANDARD_TIMEOUT", TIMEOUT))


def squeeze(text):
    return " ".join(text.split())


def tests_on(line):
    """How many tests end on this line: each `}` outside a \\ comment."""
    n = 0
    for word in line.split():
        if word == "\\":
            break
        n += word == "}"
    return n


def load_list(texts, arch):
    """Read the expected failures: {(file, line): (kind, reason)}.

    An entry "on" another architecture is checked like the rest and left out."""
    entries, problems, last, elsewhere = {}, [], None, set()
    with open(os.path.join(DIR, LIST), encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip()
            if not line or line.startswith("#"):
                continue
            if line[0].isspace():
                if last is None or entries[last][1]:
                    problems.append("%s:%d: a reason without an entry" % (LIST, n))
                elif not line.strip().startswith(REASONS):
                    problems.append("%s:%d: a reason starts with one of: %s"
                                    % (LIST, n, "".join(REASONS).strip()))
                else:
                    entries[last] = (entries[last][0], line.strip())
                continue
            m = re.match(r"(\S+):(\d+) (fails|stops)(?: on (ARM64|x86-64))? +(.*)$",
                         line)
            last = (m[1], int(m[2])) if m else None
            if (not m or m[1] not in texts or not 1 <= last[1] <= len(texts[m[1]])
                    or squeeze(texts[m[1]][last[1] - 1]) != squeeze(m[5])):
                problems.append("%s:%d: does not match a line of a test file: %s"
                                % (LIST, n, line))
                last = None
            elif last in entries:
                problems.append("%s:%d: listed twice" % (LIST, n))
                last = None
            else:
                entries[last] = (m[3], "")
                if m[4] and m[4] != arch:
                    elsewhere.add(last)
    problems += ["%s: %s:%d has no reason" % ((LIST,) + k)
                 for k, (_, why) in sorted(entries.items()) if not why]
    return {k: e for k, e in entries.items() if k not in elsewhere}, problems


def architecture():
    """Ask the Forth what it was built for: (name or None, problem)."""
    stopped, out = run([("arch.fs", ["version"])], prelude=False)
    m = re.search(r"\(Linux/(\S+)\)", out)
    return m and m[1], stopped and "%s\n%s" % (stopped, out[-500:])


def run(texts, prelude=True):
    """Load these files; return (what stopped the run or None, its output)."""
    tmp = tempfile.mkdtemp(prefix="standard-")
    try:
        for name in SUPPORT:
            shutil.copy(os.path.join(DIR, name), tmp)
        with open(os.path.join(tmp, "all.fs"), "w") as f:
            if prelude:
                f.write("include prelude.fs\n")
            for name, lines in texts:
                with open(os.path.join(tmp, name), "w") as t:
                    t.write("\n".join(lines) + "\n")
                f.write("include %s\n" % name)
                if prelude:
                    f.write("end-of-tests\n")
        env = dict(os.environ, BASICFORTH_SESSION="0",
                   BASICFORTH_PATH=os.path.join(REPO, "src/forth"),
                   BASICFORTH_PACKAGES=os.path.join(tmp, "none"))
        p = subprocess.run(CMD + [os.path.join(tmp, "all.fs")], env=env, cwd=tmp,
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=TIMEOUT)
        out = p.stdout.decode(errors="replace").replace(tmp + "/", "")
        if p.returncode < 0:
            return "died on signal %d" % -p.returncode, out
        if p.returncode:
            return "exit status %d" % p.returncode, out
        if prelude and len(re.findall(r"^@@END \d+", out, re.M)) != len(texts):
            return "the load did not reach the end", out
        return None, out
    except subprocess.TimeoutExpired as e:
        return "no end within %g s" % TIMEOUT, (e.stdout or b"").decode(errors="replace")
    except OSError as e:
        return "cannot run %s: %s" % (CMD[0], e.strerror), ""
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def results(out, where):
    """Read the @@ lines: ({key: message} of failures, keys run, problem)."""
    failures, ran, order = {}, [], iter(where)
    name, keys = next(order, (None, []))
    done = 0
    for kind, n, rest in re.findall(r"^@@(FAIL|RAN|END) (\d+) ?(.*)$", out, re.M):
        n = int(n)
        if kind == "END":
            if done != n or n != len(keys):
                return failures, ran, "%s has %d tests and %d ran" % (name, len(keys), n)
            name, keys = next(order, (None, []))
            done = 0
        elif n != done + 1 or n > len(keys):
            return failures, ran, "%s: test %d reported after test %d" % (name, n, done)
        elif kind == "FAIL":
            failures.setdefault(keys[n - 1], rest)
        else:
            ran.append(keys[n - 1])
            done = n
    return failures, ran, None


def main():
    texts = {}
    for name in TESTS:
        with open(os.path.join(DIR, name), encoding="utf-8") as f:
            texts[name] = f.read().split("\n")
    arch, problem = architecture()
    if problem:
        print("the Forth does not load a one-line file: %s" % problem)
        return 1
    entries, problems = load_list(texts, arch)
    if problems:
        print("\n".join(problems))
        return 1
    total = sum(tests_on(l) for lines in texts.values() for l in lines)
    stops = [k for k, (kind, _) in sorted(entries.items()) if kind == "stops"]

    def text(name, keep=()):
        return ["" if (name, i) in stops and (name, i) not in keep else line
                for i, line in enumerate(texts[name], 1)]

    main_texts = [(name, text(name)) for name in TESTS]
    where = [(name, [(name, i) for i, line in enumerate(lines, 1)
                     for _ in range(tests_on(line))])
             for name, lines in main_texts]
    stopped, out = run(main_texts)
    failures, ran, mismatch = results(out, where)

    bad = []                                    # (key or None, what to print)
    def at(key):
        return "%s:%d  %s" % (key + (squeeze(texts[key[0]][key[1] - 1]),))
    if stopped or mismatch:
        tail = [l for l in out.split("\n") if l.strip() and not l.startswith("@@RAN")]
        bad.append((None, "the run is not complete: %s\n    after %s\n%s" % (
            stopped or mismatch, at(ran[-1]) if ran else "no test",
            "\n".join("      | " + l for l in tail[-8:]))))
    for key, message in sorted(failures.items()):
        if key not in entries:
            bad.append((key, "not listed: %s\n    %s" % (at(key), message)))
    good_tests = [k for k in ran if k not in failures]
    for key in sorted(entries):
        if key in stops:
            continue
        if key in good_tests:
            bad.append((key, "listed, and it passes: %s" % at(key)))
        elif not tests_on(texts[key[0]][key[1] - 1]):
            bad.append((key, "listed, and not the end of a test: %s" % at(key)))
    # Each line that stops the load, with the others left blank: load as far as
    # that line and expect not to get past it. One that turns out to load stays
    # in for the lines after it, which may use what it defines.
    loads = []
    for key in stops if not stopped else []:
        upto = []
        for name in TESTS:
            lines = text(name, keep=loads + [key])
            if name == key[0]:
                upto.append((name, lines[:key[1]]))
                break
            upto.append((name, lines))
        how = run(upto)[0]
        if how is None:
            loads.append(key)
            bad.append((key, "listed as stopping the load, and it loads: %s" % at(key)))
        elif not how.startswith(("exit status", "the load")):
            bad.append((key, "listed as stopping the load, but %s: %s" % (how, at(key))))

    for key, (kind, why) in sorted(entries.items()):
        print("  expected  %s\n            %s" % (at(key), why))
    for _, what in bad:
        print("  FAIL  " + what)

    wrong = {k for k, _ in bad}
    expected = sum(tests_on(texts[k[0]][k[1] - 1]) for k in entries
                   if k not in wrong and (k in stops or k in failures))
    passed = sum(k not in wrong for k in good_tests)
    failed = total - passed - expected
    print("\n%d passed, %d failed, %d expected failures, %d total"
          % (passed, failed, expected, total))
    return 1 if bad or failed else 0


if __name__ == "__main__":
    sys.exit(main())
