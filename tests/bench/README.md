# Benchmarks

Small programs for comparing BasicForth before and after a change to the
engine. Not part of the gates: timings are for reading, not for passing.

    tests/bench/run.py --save before.json       # before the change
    tests/bench/run.py --compare before.json    # after it: a ratio below 1 is faster
    tests/bench/run.py --forth gforth-fast      # any other Forth

With no `--forth`, it times the `basicforth` on the PATH. To time a build in
this tree:

    BASICFORTH_PATH=$PWD/src/forth tests/bench/run.py --forth src/arch/x86/basicforth

It needs Python 3 and takes about 15 seconds on the laptop. Every answer is
checked before timing. A wrong answer, or a run that ends with a nonzero
exit status, is reported as failed: it gets no timing, the script exits
nonzero, and `--save` writes nothing. `python3 tests/bench/test_run.py`
checks the script itself against stand-in Forths, and `make gates` runs it. Times are
user CPU time, the median of five runs, with startup and loading
subtracted. Look at the spread before trusting a small difference. On a
slow machine give the one-line loops more passes, not fewer: on the Pi 400,
2 million passes left a spread as large as the numbers, and
`--loops 20000000` brought it under 1 ns for most rows.

## The Programs

| Program | Mostly tests |
|---|---|
| `fib` | calls and returns |
| `siev` | loops and byte access |
| `matrix` | loops, multiplication, stack words |
| `bubble` | memory access, comparisons, `2@` and `2!` |
| `mandel` | multiplication, shifts, stack words, short words |

`mandel` is `mandel.fs` beside the script: a Mandelbrot set in scaled
integers, written for this suite.

The first four are Gforth's benchmark files, the ones used in the paper noted in
`docs/Papers/Stack-Caching-in-Forth.md`. They are not kept in this
repository. The script reads them from an installed Gforth, under
`/usr/share/gforth/` or `/usr/local/share/gforth/`, or from the directory
given with `--programs`. To each it adds a `check` word that prints an
answer, and it runs `matrix` at 100x100, not 200x200, to fit the
dictionary. Without the files it says so and times only the loops below.

Every saved result here is from the files of Gforth 0.7.3. The sieve that comes
with 1.0 is written a little differently, so its loop lies elsewhere, which on
the laptop changes its time ("Where Code Sits" in `docs/Optimizing_BasicForth.md`).
Compare only results made with the same files.

## Two Larger Programs

    tests/bench/run.py --more DIR

adds `cd16sim`, a CPU simulator (many tiny words, `defer`, constants,
`does>`), and `fcp`, a chess search (values, tables, recursion). Both are
other people's programs from a published collection of Forth application
benchmarks, changed to run here, and they carry no license statement, so
they are not kept in this repository. `DIR` holds `cd16sim.fs`,
`cd16sim.hex` and `fcp.fs`; each `.fs` defines `main`, which is timed, and
`check`, which prints the answer. The programs run with `DIR` as the
current directory. With them the suite takes about 35 seconds.

## The Loops

The rows after the programs time one short loop body each, in ns per pass:
constants, variables, values, `does>` words, deferred words, short words made of short words,
literals and strings. They show which change had an effect; the programs
show whether it matters. The `empty loop` row is the loop alone; every
other row has it taken off. The rows with `execute`, and `dcon` to `ddfr`,
time the code of a constant, a variable, a value, a `does>` word and a deferred
word itself, reached by its xt and as the action of a deferred word. A
definition that names the word does not run that code. `xnop @ execute` and
`dfr` are the ways there alone. `tests/bench-locals.fs` covers locals.

The last two rows, `arr i cells + @ drop` and `7 arr i cells + !`, are loops over a table
of 1000 cells. A pass is one cell. There are ten times as many of them as of the
others, since they are so short, and the empty loop they have taken off is one of their
own, with the same two loops around it.

## Baselines

`v0.24.0-laptop.json` and `gforth-fast-laptop.json` (Gforth 0.7.3) were
saved on 2026-12-21 on a Ryzen 9 8945HS, with `--more`.
`v0.24.0-pi400.json` was saved the same day on the Pi 400 (Cortex-A72),
with `--more` and `--loops 20000000`; the Pi has no Gforth, so the four
programs were given with `--programs`. `docs/Engine_Plan.md` has the
figures side by side.

`step3-`, `step5-`, `step6-` and `step7-laptop.json` and `-pi400.json` were saved on
2026-12-22 on the same two machines, each at the commit where that step of
`docs/Engine_Plan.md` merged. A step compares against the one before it to
see its own gain, and against the v0.24.0 files to see the whole of it.
`noframe-pi400.json` is the Pi after the ARM64 change that followed step 7
(a word with no call saves no return address); x86-64 has no such change.

`step1-`, `step2-`, `step4-` and `step5-unaligned-laptop.json` were saved on
2026-12-23 by building those commits again (`68d4cfb`, `533765f`, `b0bb5b3`
and `b78ac84`, the last being step 5 before the x86-64 primitives were
aligned), so that each step has a result of its own.
`split1-laptop.json` and `split1-pi400.json` are the build after the first
two steps of the split track, the same day, and the first with the
`execute` rows. `split3-laptop.json` and `split3-pi400.json` are the build after the
third, with the text of strings outside the code: there `s" abc" 2drop` compiles nothing, so that row measures an
empty loop. `split4-laptop.json` and `split4-pi400.json` are the build after the fourth, with compiled code in a region
of its own. `split5-laptop.json` and `split5-pi400.json` are the build after the fifth, with headers in one too.
`tos-pi400.json` is the Pi after step 8 of the engine plan on ARM64, with the top of the stack in a register; x86-64 had
no change then. `tos-laptop.json` is the laptop after the same step on x86-64, saved the same day.
`probes-laptop.json` is the laptop after step 9 on x86-64, which leaves out stack probes, saved on 2026-12-24.
`copy-laptop.json` is the laptop with `move`, `cmove`, `cmove>` and `fill` as primitives, saved the same day.
`copy-pi400.json` is the Pi with those four as primitives, and `probes-pi400.json` the Pi after step 9 on ARM64 on top
of them, both saved that day.
`short-pi400.json` and `short-laptop.json` are the Pi and the laptop with `cells`, `cell+`, `2*` and `u>` as primitives and with `of` compiled in place,
saved the same day.
`inline-laptop.json` and `inline-pi400.json` are the laptop and the Pi with short colon words compiled in place of a call, saved the same day. There `nop`
and `tail3` compile nothing, so those two rows measure an empty loop.
`does-laptop.json` and `does-pi400.json` are the laptop and the Pi with the code after a short `does>` compiled in place too, saved that night. There
`cr8 drop` is a load and a `drop`, with no call.
`loopreg-laptop.json` and `loopreg-pi400.json` are the laptop and the Pi with the index of a loop in two registers, saved on 2026-12-25. An empty loop is two instructions there, so
the `empty loop` that every other row has taken off is smaller.
`loopidx-laptop.json` and `loopidx-pi400.json` are the laptop and the Pi with `i` taken from those registers by the word behind it, and `+loop` by a known step, saved the same day. There
`i var !` and `i to val` are two instructions, with no push, and `pair 2@ 2drop` takes its address from the instruction.
`idxexpr-laptop.json` and `idxexpr-pi400.json` are the laptop and the Pi with a scale and an offset on an `i` that waits, and with `-rot` as a primitive, saved the same day. They are
the first with the two rows for a table.
`stackmodel-laptop.json` and `stackmodel-pi400.json` are the laptop and the Pi with the top of the stack in registers between two calls or branches, saved that night and the next. There `i dup drop drop` compiles
nothing, and `i 1+ 1+ 1+ 1+ drop` and `i 4 + drop` compile nothing either.
`stackmodel2-laptop.json` and `stackmodel2-pi400.json` are the laptop and the Pi with `>r`, `r>`, `r@`, `pick`, `negate`
and its kin, and the bounds of a loop in those registers too, saved on 2026-12-26, each the last of three runs. The inner
loop of `matrix` is 13 instructions on both.
`gforth-fast-1.0.2-laptop.json` and `-pi400.json` are Gforth
1.0.2, built from source under a home directory, on the same day. `docs/Optimizing_BasicForth.md` has all of
them side by side.

`carried-laptop.json` and `carried-pi400.json` are the laptop and the Pi with a counted loop's stack items in registers
from round to round, saved on 2026-12-26, each the first of three runs.

`hashed-laptop.json` and `hashed-pi400.json` are the laptop and the Pi with names looked up in 256 hashed chains,
saved on 2026-12-26, each the first of three runs. The programs compile to the same instructions as in the pair
before; the start-up row is what changed.

`locals-laptop.json` and `locals-pi400.json` are the laptop and the Pi with a local kept in a register inside a
block, saved on 2026-12-26, each from one run. No program or loop of the suite has a local in it.

`locals-loop-laptop.json` and `locals-loop-pi400.json` are the laptop and the Pi with the locals of a counted loop
kept in registers, saved on 2026-12-26 and 2026-12-27, each from one run.

`locals-noframe-laptop.json` and `locals-noframe-pi400.json` are the laptop and the Pi with no frame for the
locals of a definition that is one block, saved on 2026-12-27, each from one run. The start-up row of the Pi is
6.5 ms there and in a run of the build before on the same day; the 3.2 ms in `locals-loop-pi400.json` was not
seen again.

`locals-rstack-laptop.json` and `locals-rstack-pi400.json` are the laptop and the Pi with the frame of locals
on the return stack, saved on 2026-12-27, each from one run. Runs of the build before on that day differ by less
than their spread in every row: no program of the suite has locals.
`locals-stack-gone-laptop.json` and `locals-stack-gone-pi400.json` are the two machines the same day with the
locals stack removed from the engine, which changed no compiled code.

`small-batch-laptop.json` and `small-batch-pi400.json` are the laptop and the Pi with `?dup` as part of a
test, loops with two known bounds, and on ARM64 the addresses of a loop made in front of it, saved on
2026-12-28, each from one run.

`v0.32.0-laptop.json` and `v0.32.0-pi400.json` are the same engine as in the pair before, and
`gforth-fast-1.0.2-dec28-laptop.json` and `-pi400.json` are Gforth 1.0.2, saved the same day with the two
systems timed in turn, each the first of three runs.

The gforth-fast runs varied a lot, so treat its numbers as approximate. A
baseline from one machine says nothing about another: save a new one on the
machine being measured.

`dictsize.fs` is not a timing. Included after a program, it prints how many
bytes are in use in each region: the headers, the data, the code and what lies
between words in the code region, and the text of the strings.
