#!/usr/bin/env python3
# BasicForth — self-test of the benchmark script
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Check run.py against stand-in Forths: small shell scripts that print every
expected answer and the finish mark, and end with a chosen exit status.

  python3 tests/bench/test_run.py
"""
import json, os, stat, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
RUN = os.path.join(HERE, "run.py")
ANSWERS = ("10946 1899 691200 473366 1169342 987654321 "
           "22136 4660 4131 0 786 3072 129396 59 249 0 203691 g2xd5")

def stand_in(folder, name, status):
    path = os.path.join(folder, name)
    with open(path, "w") as f:
        f.write(f"#!/bin/sh\ncat >/dev/null\necho '{ANSWERS}'\nexit {status}\n")
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
    return path

def strict(folder, name):
    """A stand-in that answers only if every file it is told to include exists,
    reading each name as Forth does: up to the first space."""
    path = os.path.join(folder, name)
    with open(path, "w") as f:
        f.write("#!/bin/sh\nok=1\nwhile read -r word file rest; do\n"
                '  if [ "$word" = include ] && [ ! -f "$file" ]; then ok=0; fi\n'
                f"done\n[ $ok = 1 ] && echo '{ANSWERS}'\nexit 0\n")
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
    return path

def bench(forth, *more, env=None):
    p = subprocess.run([sys.executable, RUN, "--forth", forth, "--runs", "1",
                        "--loops", "1", *more], capture_output=True, text=True,
                       env=dict(os.environ, **(env or {})))
    return p.returncode, p.stdout + p.stderr

failures = []
def check(what, ok, detail=""):
    print(("PASS  " if ok else "FAIL  ") + what)
    if not ok:
        failures.append(what)
        print(detail)

with tempfile.TemporaryDirectory() as tmp:
    good, bad = stand_in(tmp, "good", 0), stand_in(tmp, "bad", 1)

    saved = os.path.join(tmp, "good.json")
    rc, out = bench(good, "--save", saved)
    check("a Forth that exits 0 is timed", rc == 0 and "FAILED" not in out, out)
    check("the program kept beside the script is timed",
          "mandel  " in out and "empty loop" in out, out)
    check("its results are saved", os.path.isfile(saved) and "nop" in json.load(open(saved)), out)

    saved = os.path.join(tmp, "bad.json")
    rc, out = bench(bad, "--save", saved)
    check("a Forth that prints the mark and exits 1 fails the run", rc != 0, out)
    check("it is reported as failed, with its status",
          "FAILED" in out and "exit status 1" in out, out)
    check("no timing is reported for it", " ns  spread" not in out and " ms  spread" not in out, out)
    check("no baseline is saved from it", not os.path.exists(saved), out)

    more = os.path.join(tmp, "more")
    os.mkdir(more)
    for name in ("cd16sim", "fcp"):
        open(os.path.join(more, name + ".fs"), "w").close()
    rc, out = bench(good, "--more", more)
    check("--more times the two larger programs",
          rc == 0 and "cd16sim" in out and "fcp " in out and "FAILED" not in out, out)
    rc, out = bench(good)
    check("without --more they are not run", rc == 0 and "cd16sim" not in out, out)
    os.remove(os.path.join(more, "fcp.fs"))
    rc, out = bench(good, "--more", more)
    check("a program missing from --more fails the run",
          rc != 0 and "fcp" in out and "MISSING" in out, out)
    rc, out = bench(bad, "--more", more)
    check("a larger program that exits 1 is not timed",
          rc != 0 and "cd16sim               FAILED" in out, out)

    picky = strict(tmp, "picky")
    spaced = os.path.join(tmp, "more programs")
    os.mkdir(spaced)
    for name in ("cd16sim", "fcp"):
        open(os.path.join(spaced, name + ".fs"), "w").close()
    rc, out = bench(picky, "--more", spaced)
    check("--more works from a directory with a space in its name",
          rc == 0 and "cd16sim" in out and "WRONG" not in out and "FAILED" not in out, out)
    scratch = os.path.join(tmp, "scratch files")
    os.mkdir(scratch)
    rc, out = bench(picky, env={"TMPDIR": scratch})
    check("the suite works with a space in the temporary directory",
          rc == 0 and "WRONG" not in out and "FAILED" not in out, out)

    # Gforth's sieve keeps the end of its table in a variable (0.7.3) or in a
    # constant (1.0). Only the variable may be stored to.
    sys.path.insert(0, HERE)
    import run
    for kind, line, stored in (("variable", "Variable eflag", True),
                               ("constant", "FLAGS 8190 + CONSTANT EFLAG", False)):
        with open(os.path.join(tmp, "siev.fs"), "w") as f:
            f.write(f"create flags 8190 allot\n{line}\n")
        text = run.program(tmp, "siev")
        check(f"a sieve whose end is a {kind} is {'set' if stored else 'not stored to'}",
              ("eflag !" in text) == stored and ": check " in text, text)

print(f"{15 - len(failures)} passed, {len(failures)} failed")
sys.exit(bool(failures))
