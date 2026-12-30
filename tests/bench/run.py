#!/usr/bin/env python3
# BasicForth — benchmarks for comparing the engine before and after a change
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
"""Time small Forth benchmarks, for comparing a system before and after a change.

  tests/bench/run.py                          run on the basicforth on the PATH
  tests/bench/run.py --forth gforth-fast      run on another Forth
  tests/bench/run.py --save before.json       save the results
  tests/bench/run.py --compare before.json    show the ratio to saved results

To time a build in this tree, not the installed one:

  BASICFORTH_PATH=$PWD/src/forth tests/bench/run.py --forth src/arch/x86/basicforth

Each program's answer is checked before it is timed. Times are user CPU time,
the median of --runs runs, with startup and loading subtracted. Runs are one at
a time on purpose: running them together would disturb the timings.

mandel.fs is kept beside this script. The four programs before it are Gforth's
own benchmark files. They are read from a Gforth
installation when the suite runs and are not kept in this repository; without
one, only the one-line loops are timed.

--more DIR adds two larger programs, cd16sim and fcp, read from DIR. They are
other people's work and are not kept in this repository either; see README.md.
"""
import argparse, glob, json, os, re, resource, shlex, statistics, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

# name: (repetitions, expected answer, text to put first, replacements, check word)
PROGRAMS = {
    "fib": (2, 10946, "", [],
            ": check  20 fib . ;"),
    "siev": (2, 1899, "", [],
             ": check  primes . ;"),
    # 100x100, not 200x200, to fit a 512 KB dictionary.
    "matrix": (8, 691200, "1 cells constant cell\n",
               [("200 constant row-size", "100 constant row-size")],
               ": check  main 0 imr mat-byte-size + imr do"
               " 31 * i @ + 1048575 and cell +loop . ;"),
    "bubble": (1, 473366, "", [],
               ": check  main 0 list elements cells + list do"
               " 31 * i @ + 1048575 and cell +loop . ;"),
}

# Programs kept beside this script. name: (repetitions, expected answer)
OWN = {
    "mandel": (4, 1169342),
}

# Larger programs, run only with --more DIR, which holds NAME.fs for each. Each
# file defines `main` (the work that is timed) and `check` (prints the answer).
# name: (repetitions, expected answer)
MORE = {
    "cd16sim": (2, "22136 4660 4131 0 786 3072 129396 59 249 0"),
    "fcp": (1, "203691 g2xd5"),
}

# Loop bodies, reported in ns per pass with the empty loop subtracted.
MICRO = ["nop", "tail3", "5 drop", "con drop", "var drop", "val drop", "cr8 drop",
         "dfr", "i dup drop drop", "i 1+ 1+ 1+ 1+ drop", "i 4 + drop",
         "var @ drop", "i var !", "i to val", "1 var +!", "i 7 / drop", "i 7 mod drop",
         "pair 2@ 2drop", 's" abc" 2drop',
         # The code of a word itself, which a definition that names the word does
         # not run: reached by `execute`, and as the action of a deferred word.
         # xnop and dfr are the ways there alone.
         "xnop @ execute", "xcon @ execute drop", "xvar @ execute drop",
         "xval @ execute drop", "xcr8 @ execute drop", "xdfr @ execute",
         "dcon drop", "dvar drop", "dval drop", "dcr8 drop", "ddfr"]
# The same for loops over a table: a pass is one of the CELLS cells of `arr`, and there
# are ten times as many, since some take a fraction of a nanosecond.
TABLE = ["arr i cells + @ drop", "7 arr i cells + !"]
CELLS = 1000
MICRO_SETUP = f"""
create arr {CELLS} cells allot
: nop ;
: tail1 nop ; : tail2 tail1 ; : tail3 tail2 ;
7 constant con
variable var  7 var !
7 value val
create pair 1 , 2 ,
: mk create , does> @ ;
7 mk cr8
defer dfr  ' nop is dfr
create xnop ' nop ,   create xcon ' con ,   create xvar ' var ,
create xval ' val ,   create xcr8 ' cr8 ,   create xdfr ' dfr ,
defer dcon  ' con is dcon   defer dvar  ' var is dvar
defer dval  ' val is dval   defer dcr8  ' cr8 is dcr8   defer ddfr  ' dfr is ddfr
"""
MARK = "987654321"
# Prints MARK without containing it, so a Forth that echoes its input cannot
# show the mark unless `go` really ran to its end.
FINISH = f"{int(MARK) - 1} 1+ ."

def gforth_dir():
    """The directory of an installed Gforth that holds its benchmark files."""
    for pattern in ("/usr/share/gforth/*", "/usr/local/share/gforth/*"):
        for d in sorted(glob.glob(pattern)):
            if all(os.path.isfile(os.path.join(d, n + ".fs")) for n in PROGRAMS):
                return d
    return None

def program(directory, name):
    """Gforth's benchmark file with what this suite adds; None if it is missing."""
    _, _, first, swaps, check = PROGRAMS[name]
    try:
        with open(os.path.join(directory, name + ".fs")) as f:
            text = f.read()
    except OSError:
        return None
    for old, new in swaps:
        if old not in text:
            return None
        text = text.replace(old, new)
    # The end of the table is a variable in Gforth 0.7.3, set only in `main`. It is
    # a constant in 1.0, and a store to it would write past the table.
    if "variable eflag" in text.lower():
        check = "flags 8190 + eflag !\n" + check
    return first + text + "\n" + check + "\n"

def run(forth, text, cwd=None):
    """Run Forth source, in directory `cwd` if given; return (user CPU seconds, output).

    Forth's `include` takes a name that ends at the first space, so a file is
    always named bare and found through `cwd`, never by a full path.

    A run that ends with a nonzero status is an error, whatever it printed: its
    time must not reach a result or a saved baseline."""
    before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime
    p = subprocess.run(forth, input=text, text=True, capture_output=True, timeout=120,
                       cwd=cwd)
    used = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime - before
    out = p.stdout + p.stderr
    if p.returncode != 0:
        raise RuntimeError(f"exit status {p.returncode}: " + out.strip()[-200:])
    return used, out

def timed(forth, setup, n, runs, cwd):
    """Median and spread of seconds for `setup` then `n go`, checking that it finished."""
    out = []
    for _ in range(runs):
        t, text = run(forth, f"{setup}\n{n} go\nbye\n", cwd)
        if MARK not in text:
            raise RuntimeError("did not finish: " + text.strip()[-200:])
        out.append(t)
    return statistics.median(out), max(out) - min(out)

def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--forth", default="basicforth")
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--loops", type=int, default=10_000_000, help="passes per small test")
    ap.add_argument("--programs", metavar="DIR",
                    help="directory holding Gforth's fib.fs, siev.fs, matrix.fs and bubble.fs")
    ap.add_argument("--more", metavar="DIR",
                    help="also time cd16sim and fcp, from cd16sim.fs and fcp.fs in DIR")
    ap.add_argument("--save")
    ap.add_argument("--compare")
    a = ap.parse_args()
    forth = shlex.split(a.forth)
    if os.sep in forth[0]:      # --more runs in another directory
        forth[0] = os.path.abspath(forth[0])
    old = json.load(open(a.compare)) if a.compare else {}
    results, failed = {}, False

    def report(name, value, spread, unit):
        results[name] = value
        ratio = f"  {value / old[name]:5.2f}x" if old.get(name, 0) > 0 else ""
        print(f"{name:22}{value:9.2f} {unit}  spread {spread:6.2f}{ratio}", flush=True)

    with tempfile.TemporaryDirectory() as tmp:
        def source(name, body):
            with open(os.path.join(tmp, name), "w") as f:
                f.write(body)

        def whole(name, reps, want, cwd):
            """Check the answer of NAME.fs in `cwd`, then time its `main`; False if it failed."""
            try:
                _, text = run(forth, f"include {name}.fs\ncheck\nbye\n", cwd)
                if not re.search(rf"\b{re.escape(str(want))}\b", text):
                    print(f"{name:22}WRONG ANSWER (wanted {want})")
                    return False
                setup = f"include {name}.fs\n: go 0 ?do main loop {FINISH} ;"
                base, _ = timed(forth, setup, 0, a.runs, cwd)
                t, spread = timed(forth, setup, reps, a.runs, cwd)
                report(name, (t - base) / reps * 1e3, spread / reps * 1e3, "ms")
                return True
            except (RuntimeError, subprocess.TimeoutExpired) as e:
                print(f"{name:22}FAILED: {e}")
                return False

        try:
            t = [run(forth, "bye\n")[0] for _ in range(a.runs)]
            report("startup", statistics.median(t) * 1e3, (max(t) - min(t)) * 1e3, "ms")
        except (RuntimeError, subprocess.TimeoutExpired) as e:
            print(f"{'startup':22}FAILED: {e}")
            failed = True

        directory = a.programs or gforth_dir()
        if not directory:
            print("programs               SKIPPED: Gforth's benchmark files were"
                  " not found (give --programs DIR)")
            failed = bool(a.programs)
        for name, (reps, want, *_) in PROGRAMS.items() if directory else ():
            text = program(directory, name)
            if text is None:
                print(f"{name:22}MISSING or not as expected in {directory}")
                failed = True
                continue
            source(name + ".fs", text)
            failed |= not whole(name, reps, want, tmp)

        for name, (reps, want) in OWN.items():
            with open(os.path.join(HERE, name + ".fs")) as f:
                source(name + ".fs", f.read())      # run from tmp, by bare name
            failed |= not whole(name, reps, want, tmp)

        folder = os.path.abspath(a.more) if a.more else None
        for name, (reps, want) in MORE.items() if folder else ():
            if not os.path.isfile(os.path.join(folder, name + ".fs")):
                print(f"{name:22}MISSING in {folder}")
                failed = True
                continue
            failed |= not whole(name, reps, want, folder)

        def micro(body, cells=1):
            if cells > 1:
                body = f"{cells} 0 do {body} loop"
            source("m.fs", MICRO_SETUP + f": go 0 ?do {body} loop {FINISH} ;\n")
            rounds = a.loops if cells == 1 else max(1, a.loops * 10 // cells)
            t, spread = timed(forth, "include m.fs", rounds, a.runs, tmp)
            return t / (rounds * cells) * 1e9, spread / (rounds * cells) * 1e9

        try:
            # `empty` still holds startup and loading: taking it from a row
            # removes both. Its own row has them taken off.
            empty, spread = micro("")
            base, _ = timed(forth, "include m.fs", 0, a.runs, tmp)
            report("empty loop", empty - base / a.loops * 1e9, spread, "ns")
        except (RuntimeError, subprocess.TimeoutExpired) as e:
            print(f"{'empty loop':22}FAILED: {e}")
            failed, empty = True, None
        for body in MICRO + TABLE if empty is not None else ():
            try:
                if body == TABLE[0]:
                    empty, _ = micro("", CELLS)
                t, spread = micro(body, CELLS if body in TABLE else 1)
                report(body, t - empty, spread, "ns")
            except (RuntimeError, subprocess.TimeoutExpired) as e:
                print(f"{body:22}FAILED: {e}")
                failed = True
    if a.save and failed:
        print(f"not saved: {a.save} (a run failed)")
    elif a.save:
        with open(a.save, "w") as f:
            json.dump(results, f, indent=1)
    sys.exit(failed)

if __name__ == "__main__":
    main()
