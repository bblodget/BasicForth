# How to Implement Words (Efficiently)

Notes on a paper, kept for the day the engine work starts again: what it
says, where BasicForth stands against it, and what was measured.

Paper: M. Anton Ertl, "How to Implement Words (Efficiently)", EuroForth
2024. The sections cited below are 2.1, 2.2 and 5.3 to 5.8. The PDF and the
fuller reading notes are kept with the other papers, outside this
repository.

## What the Paper Says

A word is one cell, its xt, yet a variable or a `does>` word needs both code
and data. The classic answer puts a `call` just before the data, and the
called code pulls the return address to find the data. The paper calls this
call-pull. On a modern CPU it is slow in two separate ways:

- **False sharing (2.1).** Code that runs and data that is written share a
  64-byte cache line, so the line moves back and forth between the
  instruction cache and the data cache. The paper lists IA-32, AMD64 and
  s390x as affected, because those keep the instruction cache coherent with
  stores.
- **Return misprediction (2.2).** A `call` whose return address is pulled or
  changed leaves the CPU's return predictor out of step, and the next
  `ret` mispredicts.

What it recommends:

- **Trampolines (5.5).** A few instructions per word that push the body
  address as a literal and jump to the shared code. They can live away from
  the data, which avoids both slowdowns.
- **A code field (5.8).** The alternative: one data cell per word that holds
  a code address, even in a native-code system.
- **An intelligent `compile,` (5.6).** With either one, compile a variable as
  a literal, and a `does>` word as a literal plus a call to the shared code.
- **Deferred words (5.7).** Jump indirectly through a cell. Do not have `is`
  patch a jump instruction.

## Where BasicForth Stands

Read from `src/arch/*/core.s` at v0.24.0:

- `create` compiles `call forth_lit`, the 8-byte body address, `ret` and
  four NOPs, then aligns. The body follows, usually in the same cache line.
  `constant` and `value` use the same stub, with the value in place of the
  address. A `value`'s cell is therefore inside its own stub.
- On x86-64, `forth_lit` pops its return address, reads the cell there and
  jumps past it. That is call-pull. On ARM64 it reads through `X30`, adds 8
  to it and returns.
- A reference to a constant, a variable or a value in a definition compiles
  as a call to that stub. A plain number compiles as an immediate, with no
  call.
- `does>` turns the stub's `ret` and NOPs into a `jmp` to the shared code,
  at a fixed offset of 13 bytes from the stub's start. `create` records the
  stub's length on the same assumption.
- A deferred word is `call forth_lit`, a cell that holds the action's xt,
  `call execute` and `ret`. `is` stores into the cell, so no instruction is
  patched, as the paper recommends. The cell is read by call-pull, though,
  not by an indirect jump through it.

## Measurements

2026-12-20, v0.24.0, AMD Ryzen 9 8945HS. Each loop ran 50 million times
under user-space hardware counters; the figures are per iteration. `n0` is
an empty word (`: n0 ;`) and `q` is a cell right after its code. `v` is a
variable, `n` a value, `w` a 300,000-byte buffer made with `create`, `hp` a
variable and `hv` a value that both hold the address of a heap cell, and `d`
a deferred word set to an empty word.

| Loop body | Cycles | Branch misses | L1I misses |
|---|---|---|---|
| `i drop` | 6.5 | 0 | 0 |
| `n0 i drop` | 10.5 | 0 | 0 |
| `n0 i [ q ] literal !` | 135.5 | 0 | 1.0 |
| `n0 i [ q 64 + ] literal !` | 10.5 | 0 | 0 |
| `n0 i [ q 1024 + ] literal !` | 10.5 | 0 | 0 |
| `v drop` | 31.5 | 1.0 | 0 |
| `i [ v ] literal !` | 7.5 | 0 | 0 |
| `i v !` | 159 | 1.0 | 1.0 |
| `i to n` | 7.5 | 0 | 0 |
| `n drop` | 61 | 1.0 | 0.2 |
| `n 1+ to n` | 148 | 1.0 | 5.0 |
| `v @ 1+ v !` | 198 | 2.0 | 1.1 |
| `i w 0 + !` | 141 | 1.0 | 0 |
| `i w 1024 + !` | 65 | 1.0 | 0 |
| `i w 65536 + !` | 67 | 1.0 | 0 |
| `i hp @ !` | 60 | 1.0 | 0.3 |
| `i hv !` | 45 | 1.0 | 0 |
| an empty word | 6.5 | 0 | 0 |
| `d` | 28.7 | 1.0 | 0 |

What the rows show:

- **False sharing costs about 125 cycles**, and is gone one cache line away:
  the `q` rows differ only in where the store lands.
- **Return misprediction costs about 20 cycles** more than an ordinary call:
  `v drop` against `n0 i drop`, with exactly one branch miss per iteration.
- **Together they account for `i v !`.** With the variable's address as a
  literal the same store costs 7.5 cycles.
- **A value read and written in one loop pays for false sharing too**
  (`n 1+ to n`), because its cell is inside the stub that the read runs.
  Written alone (`i to n`) it does not, since the stub never runs.
- **Every stub call mispredicts once**, whatever it is for: a variable, a
  value, a `create`d buffer, or a deferred word, which reads its action
  through `forth_lit` as well.

On the Pi 400 (Cortex-A72), measured 2026-12-19 by wall clock, a store next
to code costs the same as one 128 bytes away, so there is no false sharing
to remove there. `i v !` costs 12 ns more than the same store with a literal
address.

To run the loops again: the counters are read by a small C program that
opens cycles, branch misses and L1 cache misses with `perf_event_open`
(user space only, inherited by the child), runs `basicforth t.fs` and prints
the totals. It and its script are kept with the reading notes.

## What Follows for BasicForth

- **Splitting code from data** (the item under "Windows and macOS" in
  `docs/TODO.md`) removes the false sharing and not the misprediction.
- **Compiling constants, variables and values inline** (the item under
  "Performance / Optimizer" in `docs/TODO.md`) removes both from compiled
  code that names the word. A variable's cell can still share a line with a
  neighboring word's code, so the split still has something to remove.
- **`execute` and `'` still reach the stub, and a deferred word is one.**
  Building these from the inline literal, which plain numbers already use,
  would remove the misprediction there as well. `does>` and `create`'s
  recorded length both assume today's 13-byte layout and would change with
  it. This has not been tried.
- **A value's cell would have to leave its stub** for a read-and-write loop
  to be free of false sharing. The code and data split does that.

## Not Settled

- `i w 1024 + !` costs 65 cycles, and `i hp @ !` and `i hv !` cost 45 to 60,
  where one stub call (31.5) plus a store would be about 33. The extra 15 to
  30 cycles appear whenever a stub call is followed by a store, even to a
  heap cell or a cell 64 KB away, and are not explained by the two causes
  above. `docs/Performance.md` ("Storing into a `value` vs a `variable`")
  leaves the same gap open for its heap test.
- `n drop` costs 61 cycles against 31.5 for `v drop`, though both are one
  stub call.
- On the Pi 400, the 12 ns that `i v !` costs over a literal address has not
  been taken apart with counters. The ARM64 `forth_lit` changes its return
  address before returning, so a return misprediction is a likely part of
  it.
