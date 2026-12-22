# Stack Caching in Forth

Notes on a paper, kept for the day the engine work starts again: what it
says, what it offers BasicForth, and what a benchmark suite built from its
programs has already shown. Nothing here is agreed or built.

Paper: M. Anton Ertl and David Gregg, "Stack Caching in Forth", 2005, ten
pages. It tests the ideas of
[Stack Caching for Interpreters](Stack-Caching-for-Interpreters.md) on real
machines. The PDF and the fuller reading notes are kept with the other
papers, outside this repository. The benchmark suite is in `tests/bench/`.

## What the Paper Says

Twelve programs on three PowerPC processors, against keeping the whole
stack in memory:

- **One item in a register** is usually the best simple choice. Speedups,
  read off the graphs: about 1.1 to 1.5 on two processors, and 1.3 to 2.8
  on the PowerPC 970. The authors call the case for it "pretty clear".
- **Static caching**, where the compiler tracks how many items are in
  registers, adds up to 1.53 times more. Three registers are enough, and
  one item in a register is usually the best standard layout at calls and
  branches.
- The authors find that further gain a little disappointing.
  Straight-line stretches in Forth are short: in one chess program 45% were
  a single primitive. They suggest inlining.
- Code got a little smaller, 0.94 times with one register.
- Forth code must not read stack items through memory (`sp@`). Gforth had
  one such word, `roll`.

## What It Offers BasicForth

- **The same design as the earlier papers point to:** one item in a
  register, then inlining, then perhaps static caching with up to three
  registers.
- **Expect less at first.** Gforth had already removed most jumps between
  primitives; here each word is still a call and a return.
- **There is no `sp@`,** so Forth code cannot reach the stack through
  memory. The assembly words that read it through its pointer need care:
  `depth`, `pick`, `.s` and `?dup`.

## A Benchmark Suite

`tests/bench/run.py`: four of the paper's programs, read from an installed
Gforth (0.7.3 for the figures below), and 16 one-line
loops (constants, variables, values, `does>` words, deferred words, tail
calls, literals, strings), with a script that checks each answer before
timing it, saves a baseline and compares against one. About 15 seconds on
the laptop. Not yet run on the Pi.

Laptop baseline, 2026-12-21, Ryzen 9 8945HS, v0.24.0, in ms, with
gforth-fast beside it (its runs were noisy):

| Program | Mostly tests | BasicForth | gforth-fast |
|---|---|---|---|
| `fib` | calls and returns | 107 | 92 |
| `siev` | loops and byte access | 160 | 76 |
| `matrix`, 100x100 | loops, multiplication, stack words | 28 | 15 |
| `bubble` | memory access, comparisons, `2@` and `2!` | 507 | 109 |

A second run of the suite the same day came within 6% of that baseline on
all four.

**Why `bubble` is slow.** Cycles per pass of its inner loop, from hardware
counters, median of three runs:

| Version | Cycles | Branch misses |
|---|---|---|
| as written | 148 | 1.0 |
| its constant `cell` compiled as a literal | 74 | 0.0 |
| `2@` and `2!` in machine code | 94 | 1.0 |
| both | 26 | 0.0 |

- The inner loop ends with `cell +loop`, and `cell` is a constant the
  program defines. Its `forth_lit` stub mispredicts a return on every
  pass, which is half the time.
- In v0.24.0 `2@` and `2!` are Forth words in `core.fs` that make five
  calls each.
- Padding the data away from the code made no difference to this program,
  so this is the misprediction alone and not false sharing.

With the sieve in [The New Gforth Header](The-New-Gforth-Header.md), that
is two programs where compiling a constant or a variable as a literal is
worth more than any change of layout.

## Related

- [How to Implement Words (Efficiently)](How-to-Implement-Words-Efficiently.md):
  the stub's misprediction, measured.
- [Forth for ARM 64 CPUs](Forth-for-ARM-64-CPUs.md): the history of the
  earlier top-of-stack register.
