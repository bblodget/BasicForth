#!/usr/bin/env python3
# BasicForth — self-test of the standard test runner
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Check test_standard.py against a stand-in Forth: a script that reads a small
test file and answers for each line by the word in it.

  python3 tests/test_standard_selftest.py
"""
import os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
RUN = os.path.join(HERE, "test_standard.py")

# right, wrong: a test and its result. dies, crashes, hangs, ends: what happens
# to the run there. lost: a test that is passed over without a word.
STAND_IN = r'''#!%s
import os, signal, sys, time
folder = os.path.dirname(sys.argv[1])
def load(name):
    n = 0
    for line in open(os.path.join(folder, name)):
        if line.startswith("include "):
            if line.split()[1] != "prelude.fs": load(line.split()[1])
        elif "version" in line: print("*** Stand-in (Linux/x86-64) ***")
        elif "end-of-tests" in line: print("@@END", load.n, flush=True)
        elif "dies" in line: sys.exit(1)
        elif "crashes" in line: os.kill(os.getpid(), signal.SIGSEGV)
        elif "hangs" in line: time.sleep(60)
        elif "ends" in line: sys.exit(0)
        elif "}" in line and "lost" not in line:
            n += 1
            if "wrong" in line or ("switch" in line and "SWITCH" in os.environ):
                print("@@FAIL", n, "INCORRECT RESULT: " + line, end="")
            print("@@RAN", n)
    load.n = n
load(sys.argv[1])
sys.exit(int(os.environ.get("STATUS", 0)))
''' % sys.executable

failures = checks = 0


def check(what, tests, listed, want_rc, *want, env=None):
    """Run the runner on these test lines and this list, and compare."""
    global failures, checks
    checks += 1
    with tempfile.TemporaryDirectory() as tmp:
        forth = os.path.join(tmp, "stand-in")
        with open(forth, "w") as f:
            f.write(STAND_IN)
        os.chmod(forth, 0o755)
        for name, text in (("prelude.fs", ""), ("tester.fs", ""), ("ttester.fs", ""),
                           ("coretest.fs", tests), ("postpone.fs", "{ right }\n"),
                           ("expected-failures.txt", listed)):
            with open(os.path.join(tmp, name), "w") as f:
                f.write(text)
        p = subprocess.run([sys.executable, RUN, "--dir", tmp, forth],
                           capture_output=True, text=True,
                           env=dict(os.environ, STANDARD_TIMEOUT="3", **(env or {})))
    out = p.stdout + p.stderr
    ok = p.returncode == want_rc and all(w in out for w in want)
    print(("PASS  " if ok else "FAIL  ") + what)
    if not ok:
        failures += 1
        print("status %d, wanted %d and %s\n%s" % (p.returncode, want_rc, want, out))


WRONG = "coretest.fs:2 fails { wrong }\n    bug: a reason\n"
DIES = "coretest.fs:2 stops { dies }\n    missing: a reason\n"
THREE = "{ right }\n{ wrong }\n{ right }\n"

check("no failures and an empty list pass", "{ right }\n", "", 0,
      "2 passed, 0 failed, 0 expected failures, 2 total")
check("a listed failure passes", THREE, WRONG, 0,
      "3 passed, 0 failed, 1 expected failures, 4 total")
check("an unlisted failure fails, and is named", THREE, "", 1,
      "not listed: coretest.fs:2", "3 passed, 1 failed, 0 expected failures, 4 total")
check("a listed failure that passes fails", "{ right }\n{ right }\n",
      WRONG.replace("wrong", "right"), 1, "listed, and it passes: coretest.fs:2",
      "2 passed, 1 failed, 0 expected failures, 3 total")
check("a listed line that stops the load passes", "{ right }\n{ dies }\n{ right }\n",
      DIES, 0, "3 passed, 0 failed, 1 expected failures, 4 total")
check("one that no longer stops it fails", "{ right }\n{ right }\n{ right }\n",
      DIES.replace("dies", "right"), 1, "listed as stopping the load, and it loads",
      "3 passed, 1 failed")
check("one that hangs instead fails", "{ right }\n{ hangs }\n",
      DIES.replace("dies", "hangs"), 1, "but no end within 3 s")
check("an unlisted line that stops the load fails", "{ right }\n{ dies }\n{ right }\n",
      "", 1, "exit status 1", "after coretest.fs:1", "1 passed, 3 failed")
check("a nonzero exit after the last test fails", "{ right }\n", "", 1,
      "exit status 1", env={"STATUS": "1"})
check("a load that ends early with status 0 fails", "{ right }\n{ ends }\n", "", 1,
      "did not reach the end", "after coretest.fs:1")
check("a crash fails", "{ right }\n{ crashes }\n", "", 1, "died on signal 11")
check("a hang fails", "{ right }\n{ hangs }\n", "", 1, "no end within 3 s")
check("a test that is passed over fails", "{ right }\n{ lost }\n", "", 1,
      "coretest.fs has 2 tests and 1 ran")
check("an entry for another architecture is left out", "{ right }\n{ right }\n",
      "coretest.fs:2 fails on ARM64 { right }\n    bug: a reason\n", 0, "0 expected failures")
check("and one for this architecture counts", THREE,
      WRONG.replace("fails", "fails on x86-64"), 0, "1 expected failures")
check("an entry whose text is not that line's fails", THREE,
      WRONG.replace("wrong", "other"), 1, "does not match a line")
check("an entry without a reason fails", THREE, WRONG.split("\n")[0] + "\n", 1,
      "coretest.fs:2 has no reason")
check("a reason of no known kind fails", THREE, WRONG.replace("bug", "hmm"), 1,
      "a reason starts with one of")
check("the environment reaches the Forth", "{ switch }\n", "", 1,
      "not listed: coretest.fs:1", env={"SWITCH": "1"})

print(f"{checks - failures} passed, {failures} failed")
sys.exit(bool(failures))
