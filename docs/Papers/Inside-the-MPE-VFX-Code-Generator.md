# Inside the MPE VFX Code Generator

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed or built.

Paper: Stephen Pelc, "Inside the MPE VFX Code Generator", 2000, seven
pages. VFX is a commercial product, so the paper says little about how its
algorithms work. The PDF and the fuller reading notes are kept with the
other papers, outside this repository.

## What the Paper Says

VFX compiles Forth to native code close to a C compiler's in quality while
staying interactive and quick to compile. It does so by putting off code
generation as long as it can.

- **A stack model.** The compiler tracks what is on the data stack. `swap`
  and `dup` change the model and generate no code. Going back to replace
  code already generated is a special case, needed about ten times for a
  typical CPU.
- **The stack shuffle.** On entry to a word, on exit, and at every other
  basic block boundary the stack must be in a standard layout: usually the
  top item in a register and the rest in memory. The routine that restores
  that layout took several months to develop.
- **Class generators.** Similar operations share one generator, such as one
  routine for every operation where `a op b` equals `b op a`.
- **Special cases.** Literal folding, and pairs such as `> if`, where
  making a flag only to test it is wasted work.
- **A pointer per word.** Each header points to the word's code generator
  and records whether the word can be inlined.

**Two kinds of inlining.** Binary inlining copies a word's finished code:
the call and return go, but each copy still starts and ends with the stack
in the standard layout. Source inlining compiles the word's source again in
place, so the optimizer works across the boundary. In the paper's example a
word that uses two small words is 40 bytes with binary inlining and 14 with
source inlining. Pelc reports that source inlining has not been found to
grow code, since many small words only add an offset or the like.

**Results.** On the vendor's own benchmarks, from 2000, VFX is much faster
than three other Forth compilers on the larger programs and close to them
on simple operations.

## What It Offers BasicForth

1. **Waiting constants are a small stack model.** Mecrisp delays constants
   (`docs/TODO.md`, the item on reading other Forths' optimizers); VFX
   delays everything on the stack. One can grow toward the other:
   constants first, then known addresses for `var @` and `9 to b`, then
   registers. If a waiting item is stored as an entry with a type, not as
   a plain number on the data stack as in Mecrisp, the later steps extend
   the first.
2. **Registers are a separate and much later project.** They need the
   stack shuffle, which was the hard part. Constants and addresses need one
   rule: write out everything waiting before any call or branch target.
3. **Source inlining comes after an optimizer.** The whole stack is in
   memory, so with no stack model, compiling a small word again in place
   saves little more than the call. With folding, constants could fold
   into the inlined word.
4. **Inline from recorded words, not from text.** If a name has been
   redefined since, compiling the text again picks up the wrong word. A
   record of the words each definition resolved to avoids that, and the
   compact ELF (`docs/WildIdeas.md`) needs the same record.
5. **Keep it interactive.** Compiling stays quick, and `see` and `dis`
   stay useful.

## Related

- [The New Gforth Header](The-New-Gforth-Header.md): each word's own
  `compile,`, close to VFX's code generator pointer.
- [How to Implement Words (Efficiently)](How-to-Implement-Words-Efficiently.md)
- [Sections](Sections.md)
