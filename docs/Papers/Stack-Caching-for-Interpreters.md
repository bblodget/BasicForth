# Stack Caching for Interpreters

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
measured.

Paper: M. Anton Ertl, "Stack Caching for Interpreters", PLDI 1995, 13
pages. The sections cited below are 2.3 and 3 to 6. The PDF and the fuller
reading notes are kept with the other papers, outside this repository.

## What the Paper Says

A stack machine spends much of its time moving items between memory and
registers. The paper asks how much is saved by keeping the top items in
registers.

**A fixed number of items (2.3, 6).** For four real Forth programs, with
values read off the paper's graphs:

| Items in registers | Loads and stores per instruction | Overhead, cycles |
|---|---|---|
| 0 | 1.5 | 2.0 |
| 1 | 0.7 | 1.2 |
| 2 | 0.55 | 1.3 |

The cycles come from a simple model: one for each load, store, move and
stack pointer update. One item is best for Forth; with more, each push and
pop moves values between registers, which costs more than it saves. One
item is never a loss if a register is free. It made two programs 7% and
11% faster on a DECstation (R3000).

**A varying number (3 to 5).** With a fixed number, a word that pops loads
a new top and the next word may push it straight back. Letting the number
vary, and tracking it, avoids that.

- *Dynamic:* the interpreter tracks it, with a copy of itself for each
  state. Choosing the next word gets slower, which can cancel the gain.
- *Static:* the compiler tracks it. `swap`, `dup` and other stack words can
  disappear. At calls, returns and branches the stack goes back to a
  standard layout.

With static caching, more than five registers hardly help, because the
layout is reset so often: every third or fourth instruction was a call or
a return. The paper concludes that inlining is the best way to improve it.

## What It Offers BasicForth

1. **If the top goes back into a register, keep exactly one item there.**
   The gain may be modest today, as in the paper, since each word is still
   a call. Processors have changed a great deal since the R3000, so
   measure.
2. **Skip dynamic caching.** Compiled code calls fixed addresses; dynamic
   caching would make each an indirect call through a table.
3. **Static caching could follow inlining.** "Top item in a register"
   would then be the standard layout at calls and branches, the same idea
   as the stack model in
   [Inside the MPE VFX Code Generator](Inside-the-MPE-VFX-Code-Generator.md).

## The Empty Stack

The earlier top-of-stack register was dropped over what the register meant
with the stack empty ([Forth for ARM 64 CPUs](Forth-for-ARM-64-CPUs.md)).
A layout that may avoid it, reasoned out against the source on 2026-12-21
and not tried:

- **The first push saves the meaningless register value to memory,** as
  any other push saves the old top. The depth is then still the base minus
  the pointer, so `.s` and `depth` stay right.
- **`drop` on an empty stack still hits the guard page,** because it loads
  a new top from memory past the base.
- **Two checks are lost.** `1+` on an empty stack touches no memory and
  would work on the stale value. `+` with one item would load the saved
  junk as its second operand.
- **A touch brings them back.** A word that needs n items loads from the
  slot of the deepest: `[DSP]` for `1+`, `[DSP + CELL]` for `+`. That slot
  is in the guard page exactly when the stack is too short. `drop` and
  `2drop` already touch memory this way today. It costs a load, but
  nothing waits on the result, so the top itself stays in the register.
- **Still to answer:** `execute`, `catch`, error recovery and calls to C.

A test before deciding: convert `1+`, `+`, `dup`, `drop` and `@` in a
scratch copy, with the touches and without, and time them on both
machines.

## Related

- [Forth for ARM 64 CPUs](Forth-for-ARM-64-CPUs.md): memory accesses per
  word, and the history of the earlier register.
- [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md)
