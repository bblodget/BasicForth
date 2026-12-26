# More Stack Items in Registers: Kernels

Measured 2026-12-25 on the build after `i` got a scale and an offset
(staging `f3b8f19`), before anything was built.

## What Was Timed

The hot words of four benchmarks, called from C the way their benchmark
calls them: `innerproduct` of `matrix`, `bubble`, `iterations` of
`mandel` with `escaped?` and `step`, and `fib`.

- **v0** is what BasicForth compiles today. `getdis.sh` takes the `dis`
  listing of each word from a build, and `dis2s.py` turns it into
  assembler source at the same address modulo 64.
- **v1** is by hand (`x86/hand.s`, `arm64/hand.s`). Inside a block an
  item is where it was computed, or is read from its cell when it is
  used, and the stack pointer moves once. At every branch, branch
  target, call and return the stack is as it is today: the top in one
  register, the rest in memory, and changed cells written back. `swap`,
  `over`, `dup`, and a `>r` with its `r>` in the same block compile
  nothing.
- **v4** is v1 with the top three items in registers at those places,
  also across a call.

Both keep every probe that today's code has. Neither keeps a value
across a branch target (the second `i 2@` of `bubble` loads again), and
a loop's setup is the instructions it is today.

Every variant gives the same results as v0, and leaves the stack at the
same depth.

## Results

Time for one run of the benchmark's work, the best of 7 rounds on the
laptop and of 5 on the Pi, and the ratio to v0.

| | Laptop v0 | v1 | v4 | Pi 400 v0 | v1 | v4 |
|---|---|---|---|---|---|---|
| matrix | 1.79 ms | 0.63 (0.35) | 0.47 (0.26) | 14.4 ms | 4.9 (0.34) | 2.5 (0.18) |
| bubble | 17.3 | 11.6 (0.67) | | 186 | 104 (0.56) | |
| mandel | 8.23 | 3.54 (0.43) | 3.66 (0.44) | 39.6 | 22.6 (0.57) | 19.4 (0.49) |
| fib | 23.9 | 20.2 (0.85) | 20.6 (0.86) | 103 | 77.4 (0.75) | 77.9 (0.76) |

- **v0 in the harness is what the bench measures** for the whole
  program: 1.8, 17.0, 8.2 and 24.0 ms on the laptop that day, and 14.6,
  187, 40.1 and 102 on the Pi.
- **v1 has most of it.** v4 adds to it only where items live across the
  end of a loop: `matrix` on both machines, and `mandel` on the Pi.
  `bubble`'s inner loop has no stack item in it, so v4 is v1 there.
- **Instructions in a pass of `matrix`'s inner loop on x86-64:** 35
  today, 13 in v1 and 9 in v4. In `bubble`'s, when it does not swap: 11
  and 6.
- **gforth-fast 1.0.2** takes 1.5, 23, 24.2 and 29.4 ms for the four on
  the laptop and 9.2, 188, 94 and 179 on the Pi.

## Doing It Again

    ./getdis.sh <basicforth> <its forth dir> <dir of matrix.fs, bubble.fs, fib.fs> <mandel.fs> x86
    ./convert.sh x86
    ./build.sh x86 && ./k 7

and the same with `arm64`. The `.dis` and `v0_*.s` files here are from
that day's build. `./check.sh x86` converts them again and compares, and
checks that a conversion or a build that fails says so.
