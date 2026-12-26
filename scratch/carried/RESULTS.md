# Stack Items in Registers Across a Loop's Branch Back: Kernels

Measured 2026-12-26 on the build after `cell` was added (staging
`8ef0f6f`, the code of v0.31.0), before anything was built.

## What Was Timed

The hot words of two benchmarks, called from C the way their benchmark
calls them: `primes` of the sieve and `innerproduct` of `matrix`.

- **v0** is what BasicForth compiles today. The `.dis` files are `dis`
  listings from that build, and `conv.py` turns one into assembler
  source at the same address modulo 64.
- **v2** is v0 with one loop changed by hand. The stack is as it is
  today at the word's entry and exit and at every call. In a loop whose
  body has no branch and no call in it, an item that the body reads from
  the stack is loaded before the loop, stays in its register across the
  branch back, and is written to its cell once, after the loop.
  - `innerproduct`: the two addresses. A pass is 8 instructions where it
    was 13.
  - `primes`: the inner loop `do 0 i c! dup +loop`. The step is the top
    of the stack, which is in a register already, so `dup +loop` adds
    that register to the index. A pass is 4 instructions with the probe
    of `dup` (v2a) and 3 with the probe before the loop (v2b), where it
    was 7 on x86-64 and 6 on ARM64.

Every variant gives the same results as v0 and leaves the stack at the
same depth.

## Results

Time for one run of the benchmark's work, the best of 7 rounds on the
laptop and of 5 on the Pi, and the ratio to v0.

| | Laptop v0 | v2a | v2b | Pi 400 v0 | v2a | v2b |
|---|---|---|---|---|---|---|
| siev | 10.48 ms | 7.92 (0.76) | 7.86 (0.75) | 103.0 ms | 80.1 (0.78) | 80.1 (0.78) |

| | Laptop v0 | v2 | Pi 400 v0 | v2 |
|---|---|---|---|---|
| matrix | 0.581 ms | 0.472 (0.81) | 4.17 ms | 2.23 (0.53) |

- **The probe in the pass costs nothing here:** v2a and v2b are the
  same on both machines.
- **The outer loop of the sieve was left as it is.** Its body has an
  `if` in it.

## Doing It Again

    ./build.sh x86 && ./k 7

and the same with `arm64` on the Pi. To take new listings, `dis primes`
after `siev.fs` and `dis innerproduct` after `matrix.fs`, then
`python3 conv.py x86 v0 x86/siev.dis > x86/v0_siev.s`; the v2 files are
v0 with the loop edited.
