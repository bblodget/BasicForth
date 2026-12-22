# The Structure of a Forth Native Code Compiler

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
measured.

Paper: M. Anton Ertl and Christian Pirker, "The Structure of a Forth Native
Code Compiler", EuroForth 1997, ten pages on the inside of RAFTS, a
prototype native-code compiler for MIPS that runs on top of Gforth. The
sections cited below are 2 to 5. The PDF and the fuller reading notes are
kept with the other papers, outside this repository.

## What the Paper Says

- **Each word carries its own compile action (2).** A field in the word
  holds the xt of the word that compiles it, and `compile,` runs it. For
  `+` that is `compile-+`. The alternative considered was a table lookup
  in `compile,`.
- **Definitions are kept as a list (3.1):** close to the source, with names
  already looked up, stored as threaded code. Executing the list generates
  the code. Executing it while compiling a caller inlines the word.
- **Code is generated when a word is first executed (3.2),** along with
  code for every word it calls that has none yet. By then the compiler
  knows more about the word's callers.
- **Optimizing across words (3.3)** was the reason for the delay and was
  not finished. The paper does not show that the delay pays off.
- **Basic blocks (4):** instruction selection by tree parsing, scheduling
  from the last instruction to the first, and register allocation, merged
  into a few passes.
- **Compile time (5.1):** RAFTS compiling itself took 2.95 times as long as
  Gforth's threaded-code compiler.
- **Code quality (5.2),** on four small benchmarks: from faster than Forth
  translated to C and compiled with `gcc -O2`, to 1.75 times slower.
- **Stack items in registers:** the number made little difference on most
  of the benchmarks.

## What It Offers BasicForth

### One place that decides how a word compiles

The same design as in [The New Gforth Header](The-New-Gforth-Header.md).
Literals, folding, inlining, and compare-and-branch would all plug in
there. The type code in Flags2 can pick the compile routine with no new
header field. It cannot tell `+` from `dup`, so primitives that need
special code would also need a lookup from xt to code generator: the table
the authors decided against, though here it would hold a few dozen
entries.

### No delayed code generation in the interactive system

It adds complexity, and a new word run between `create` and `,` would put
code in the middle of the data unless code and data are already split.

### Lists for the compact ELF

The compact ELF (`docs/WildIdeas.md`) knows the whole program before it
generates any code, so nothing has to wait for a first run.

1. **Load the program as usual** and save a list for each colon word:
   calls, literals and branches, with names already looked up.
2. **Start from the main word** and follow the lists to everything it
   needs, counting the uses of each word.
3. **Generate code.** Execute a word's list in place if the word is used
   once or is very short; otherwise compile a call.

The lists are both the record of dependencies and the thing that gets
inlined.

To watch:

- **Ticked words.** A word whose xt is taken with `'` or `[']`, or stored
  in a table or a deferred word, needs its own copy even if it is called
  once. An xt stored in data has to be found too, or the word is left out
  of the ELF.
- **The return stack.** A word that reaches its caller, as with `r> drop`,
  cannot be inlined. `exit` in an inlined word becomes a jump to its end.
- **Locals.** An inlined word's locals would have to merge into the
  caller's. At first, leave such words as calls.
- **Immediate words have already run** when the list is saved. The list
  has to hold what they compiled, such as the branches from `if`, not the
  words themselves. This is the main design work: everything that compiles
  has to add to the list as well as emit code, including user words that
  use `postpone` or `compile,`.

On that last point, from the source on 2026-12-21: compiled code is laid
down by a short list of emitters in `core.s` (the call, the two literals,
the branches, the loop words, the locals and the string runtime), and
`compile,` and `postpone` go through them. Recording there would catch
what immediate and user-defined compiling words produce. Machine code laid
down by hand with `c,` is the case it would miss.

### Not for now

Instruction selection, scheduling and register allocation (4). Scheduling
matters most on simple processors such as the MIPS R3000 the paper used;
the laptop's and the Pi 400's processors reorder instructions themselves.
The simpler steps in
[Compiling Forth for Performance](Compiling-Forth-for-Performance.md) come
first.

## Related

- [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md):
  replaying a record of compile actions.
- [Inside the MPE VFX Code Generator](Inside-the-MPE-VFX-Code-Generator.md)
