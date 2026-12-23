#!/usr/bin/env python3
"""Time the kernels with the top of the stack in memory (A) and in a register (B).

  scratch/tos/run.py                  check, then time, on this machine
  scratch/tos/run.py --check          only check that the variants agree
  scratch/tos/run.py --cross          cross-build ARM64 and check it under qemu
  scratch/tos/run.py --engine PATH    also time kernels.fs in a real basicforth

P is B with a load that keeps underflow exact, see REPORT.md. Needs `as`, `ld` and
Python 3. Everything is built in a temporary directory.

Each variant is built at four code alignments, 16 bytes apart. A row is the median
over all alignments and runs, with the smallest and largest in parentheses.
The variants take turns, so that a change of clock speed meets all of them.
"""
import argparse, os, platform, re, resource, statistics, struct, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
# name, what one unit is, units per count, fixed count or None, result on the stack
# (as a function of the count) or None
KERNELS = [
    ("empty",  "pass",             1, None, None),
    ("inc",    "pass",             1, None, None),
    ("incsum", "pass",             1, None, lambda n: n * (n - 1) // 2 + 4 * n),
    ("dup",    "pass",             1, None, None),
    ("fib",    "call of fib",  21891, None, lambda n: 10946),
    ("bubble", "pair compared", 1023, 1023, None),
    ("siev",   "flag",          8190, None, lambda n: 1899),
    ("juggle", "pass",             1, None, lambda n: 8 * (n * (n - 1) // 2 + 3 * n)),
    ("mix",    "pass",             1, None, lambda n: n * (n - 1) // 2 + 13 * n),
]
VARIANTS = {"A": (0, 0), "B": (1, 0), "P": (1, 1)}
PADS = (4, 20, 36, 52)          # a word's code starts 4 bytes past a multiple of 8
M64 = (1 << 64) - 1

def build(arch, prefix, tmp, variant, pad):
    tos, probe = VARIANTS[variant]
    base = f"{tmp}/{arch}-{variant}-{pad}"
    subprocess.run([prefix + "as", "-I", HERE, "--defsym", f"TOS={tos}", "--defsym", f"PROBE={probe}",
                    "--defsym", f"PAD={pad}", "-o", base + ".o", f"{HERE}/driver_{arch}.s"], check=True)
    subprocess.run([prefix + "ld", "-o", base, base + ".o"], check=True)
    return base

def run(cmd, kernel, n, reps):
    """(ns, everything else the program reported)"""
    p = subprocess.run(cmd + [str(kernel), str(n), str(reps)], capture_output=True, check=True)
    ns, *rest = struct.unpack("<8Q", p.stdout)
    return ns, tuple(rest)

def check(exe, wrap):
    for k, (name, _, _, _, want) in enumerate(KERNELS):
        for n, reps in ((0, 1), (1, 1), (7, 1), (1023, 2)):
            got = {v: run(wrap + [exe[v, pad]], k, n, reps)[1] for v, pad in exe}
            if len(set(got.values())) != 1:
                sys.exit(f"{name} {n}: the variants DISAGREE: {got}")
            depth, *top = got["A"][:5]
            expect = [111, 222] if want is None else [want(n) & M64 if n else 0, 111, 222]
            if depth != len(expect) or top[:depth] != expect:
                sys.exit(f"{name} {n}: WRONG RESULT: depth {depth}, top {top}, expected {expect}")
    print(f"check: {len(KERNELS)} kernels, A, B and P agree, and the known answers are right")

def engine(path, counts, runs):
    """ns per unit for each kernel in a real basicforth, startup subtracted."""
    with open(f"{HERE}/kernels.fs") as f:
        src = f.read().replace("require disasm.fs", "")
    src += """
variable seed
: fresh  74755 seed !  1024 0 do seed @ 1309 * 13849 + 65535 and dup seed ! cells-buf i 8 * + ! loop ;
"""
    env = {**os.environ, "BASICFORTH_PATH": os.path.join(HERE, "../../src/forth")}
    def user(name, n, reps):
        text = src + f": go {reps} 0 do fresh {n} k-{name} loop 987654320 1+ . ;\ngo\nbye\n"
        before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime
        p = subprocess.run([path], input=text, text=True, capture_output=True, env=env)
        t = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime - before
        if p.returncode or "987654321" not in p.stdout:
            sys.exit(f"{path} did not finish {name}: {(p.stdout + p.stderr)[-300:]}")
        return t * 1e9
    out = {}
    for name, _, units, _, _ in KERNELS:
        n, reps = counts[name]
        t = [user(name, n, reps) - user(name, 0, reps) for _ in range(runs)]
        out[name] = statistics.median(t) / (n * reps * units)
    return out

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--cross", action="store_true")
    ap.add_argument("--engine", metavar="PATH")
    ap.add_argument("--runs", type=int, default=7, help="runs of each alignment (default 7)")
    ap.add_argument("--ms", type=float, default=50, help="length of a run of A (default 50)")
    a = ap.parse_args()
    arch = {"x86_64": "x86", "aarch64": "arm64"}[platform.machine()]
    prefix, wrap = "", []
    if a.cross and arch != "arm64":
        arch, prefix, wrap = "arm64", "aarch64-linux-gnu-", ["qemu-aarch64-static"]
    with tempfile.TemporaryDirectory() as tmp:
        exe = {(v, pad): build(arch, prefix, tmp, v, pad) for pad in PADS for v in VARIANTS}
        check(exe, wrap)
        if a.check or a.cross:
            return
        size = {}
        for v in VARIANTS:
            for line in subprocess.run(["nm", "-S", exe[v, PADS[0]]], text=True, capture_output=True,
                                       check=True).stdout.splitlines():
                m = re.match(r"\w+ (\w+) \w (w_\w+)$", line)
                if m:
                    size[v] = size.get(v, 0) + int(m[1], 16)
        load = os.getloadavg()[0]
        print(f"code size of all words, bytes: " + ", ".join(f"{v} {s}" for v, s in size.items()))
        print(f"load average at the start: {load:.2f}")
        counts, med = {}, {}
        print(f"ns per unit    {'A (memory)':>22} {'B (register)':>22} {'P (B + probe)':>22}   B/A   P/A  unit")
        for k, (name, unit, units, fixed, _) in enumerate(KERNELS):
            n, reps, target = fixed or 64, 1, a.ms * 1e6
            while True:             # find a count that takes A about --ms
                ns, _ = run([exe["A", PADS[0]]], k, n, reps)
                if ns > target / 2:
                    break
                grow = max(2, min(100, int(target / max(ns, 1)) + 1))
                n, reps = (n, reps * grow) if fixed else (n * grow, reps)
            counts[name] = n, reps
            t = {v: [] for v in VARIANTS}
            for _ in range(a.runs):
                results = set()
                for pad in PADS:
                    for v in VARIANTS:
                        ns, rest = run([exe[v, pad]], k, n, reps)
                        t[v].append(ns / (n * reps * units))
                        results.add(rest)
                if len(results) != 1:
                    sys.exit(f"{name}: the variants DISAGREE at {n}")
            med[name] = {v: statistics.median(x) for v, x in t.items()}
            cells = " ".join(f"{med[name][v]:7.3f} ({min(x):.3f}-{max(x):.3f})".rjust(22) for v, x in t.items())
            m = med[name]
            print(f"{name:14} {cells}  {m['B'] / m['A']:4.2f}  {m['P'] / m['A']:4.2f}  {unit}", flush=True)
        print(f"load average at the end: {os.getloadavg()[0]:.2f}")
        if a.engine:
            print("\nthe same source in the engine, ns per unit:")
            for name, ns in engine(os.path.abspath(a.engine), counts, 5).items():
                print(f"{name:14} {ns:7.3f}   A here {med[name]['A']:7.3f}")

if __name__ == "__main__":
    main()
