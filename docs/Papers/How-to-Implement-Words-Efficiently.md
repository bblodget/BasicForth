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
an empty word (`: n0 ;`) and `q` is a cell right after its code. `v` and
`v2` are variables, `n` a value that starts at 0, `z` a value holding 0 and
`s` a value holding 7, `w` a 300,000-byte buffer made with `create`, `hp` a
variable and `hv` a value that both hold the address of a heap cell, and `d`
a deferred word set to an empty word.

| Loop body | Cycles | Branch misses | L1I misses |
|---|---|---|---|
| `i drop` | 6.5 | 0 | 0 |
| `n0 i drop` | 10.5 | 0 | 0 |
| `n0 i [ q ] literal !` | 135.5 | 0 | 1.0 |
| `n0 i [ q 64 + ] literal !` | 10.5 | 0 | 0 |
| `n0 i [ q 1024 + ] literal !` | 10.5 | 0 | 0 |
| `v drop` | 30 to 31.5 | 1.0 | 0 |
| `v2 drop` | 50 | 1.0 | 0 |
| `hp drop` | 62 | 1.0 | 0 |
| `s drop` | 31.5 | 1.0 | 0 |
| `z drop` | 64 | 1.0 | 0 |
| `hv drop` | 30 | 1.0 | 0 |
| `i [ v ] literal !` | 7.5 | 0 | 0 |
| `i v !` | 159 | 1.0 | 1.0 |
| `i to n` | 7.5 | 0 | 0 |
| `n 1+ to n` | 148 | 1.0 | 5.0 |
| `v @ 1+ v !` | 198 | 2.0 | 1.1 |
| `i w 0 + !` | 141 | 1.0 | 0 |
| `i w 1024 + !` | 65 | 1.0 | 0 |
| `i w 65536 + !` | 67 | 1.0 | 0 |
| `i v drop [ q 2048 + ] literal !` | 33.6 | 1.0 | 0 |
| `i hp @ !` | 60 | 1.0 | 0.3 |
| `i hv !` | 45 to 47 | 1.0 | 0 |
| an empty word | 6.5 | 0 | 0 |
| `d` | 28.7 | 1.0 | 0 |

What the rows show:

- **False sharing costs about 125 cycles**, and is gone one cache line away:
  the `q` rows differ only in where the store lands.
- **A stub call mispredicts its return every time, and costs 20 to 55
  cycles more than an ordinary call.** How much depends on the bytes in the
  stub's cell. A value holding 7 costs 31.5 cycles and one holding 0 costs
  64; a variable costs 30 to 62 depending on its own address, which is what
  its cell holds. The dear cases also show more L1 data-cache misses, 0.67
  an iteration against 0.17.
- **Together the two account for `i v !`.** With the variable's address as a
  literal the same store costs 7.5 cycles.
- **A store after a stub call adds nothing of its own**, as long as it lands
  away from code: `i v drop [ q 2048 + ] literal !` costs 33.6. The 65
  cycles of `i w 1024 + !` are `w`'s stub call, not the store.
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

## Prototype Stubs

A proposal, with nothing agreed. The stubs below were hand-assembled with
`c,` in a scratch file on x86-64 and timed the same way, 2026-12-20. The
prototype's cells sat far from its code. Cycles per iteration:

| Word | Today | Prototype stub |
|---|---|---|
| a variable's address | 53 | 10.5 |
| a store through a variable | 143 | 10.5 |
| a constant 0 | 52 | 10.5 |
| a `does>` word, empty body | 33.5 | 10.5 |
| a deferred word | 36.5 | 7.5 |
| `s" abc"` | 28.5 | not tried |
| an empty colon word | 6.5 | |

No prototype stub mispredicts. For comparison, a plain `0` compiled inline
costs 6.5, and a store through a variable's address compiled inline 7.5.

The three changes, in the order proposed:

1. **Take `call forth_lit` out of the stubs.** A variable, a constant or a
   `create`d word becomes the inline literal and `ret`. A `does>` word
   becomes the inline literal and a `jmp` to the shared code. A deferred
   word becomes one `jmp` through its cell. A value must not use an inline
   literal, since `to` would then patch an instruction; it would load from a
   cell. The value form was not prototyped.
2. **Make `compile,` choose by word type.** A constant or a variable
   compiles as a literal, a `does>` word as a literal plus a call to the
   shared code. `compile,` only emits a call today. Flags2 already tags
   values and deferred words; constants and variables would need tags.
3. **Split code from data.** The only change that removes false sharing
   for every store, and the largest of the three.

What stands in the way of the first:

- The comment above `compile_literal_imm` in `core.s` lists who uses the
  stub's cell as storage at a known offset: `>body` reads it at offset 5,
  `to` writes it, `is` and `defer` keep the xt there, and `does>` patches
  at offset 13. `create` records the stub's length from the same layout.
- The inline literal has two lengths, 11 bytes for a value that fits 32
  signed bits and 17 otherwise, so a fixed offset no longer finds the cell.
- A deferred word's `jmp` through a cell needs the cell at an address the
  instruction can name, and away from code if it is not to bring false
  sharing back. That leans on the split.
- The prototype is x86-64 only. Nothing was tried on ARM64.

And of the second: `see` and the dependency scans find a word's users by
the calls to it, and an inlined constant or variable leaves no call.

`s"` has the same fault: its runtime pops its return address, moves it past
the string and returns, mispredicting once per string. Compiling the
address and length as literals should remove that. Not tried.

These are tight-loop numbers. A real program gains less.

## Not Settled

- Why the bytes in the stub's cell change the cost of the misprediction. A
  guess, not tested: the mispredicted `ret` sends the CPU to the address
  after `call forth_lit`, where it briefly runs the cell as code. Zero bytes
  decode as `add %al,(%rax)` with `rax` still pointing into the stub, which
  could pull a line of code into the data cache.
- `i hv !` costs 45 to 47 cycles where `hv drop` costs 30, so that store to
  a heap cell adds about 15, unlike the store in
  `i v drop [ q 2048 + ] literal !`. Not explained.
- Whether a stub built from the inline literal loses this cost along with
  the misprediction. It should, and has not been tried.
- On the Pi 400, the 12 ns that `i v !` costs over a literal address has not
  been taken apart with counters. The ARM64 `forth_lit` changes its return
  address before returning, so a return misprediction is a likely part of
  it.
