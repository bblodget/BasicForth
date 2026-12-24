# Forth for ARM 64 CPUs

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed or built, and
nothing was measured for these notes; the timings are from the source and
`docs/Performance.md`.

Paper: Stephen Pelc, "Forth for ARM 64 CPUs", September 2025, five pages of
notes from porting VFX Forth to ARM64. The PDF and the fuller reading notes
are kept with the other papers, outside this repository.

## What the Paper Says

- ARM64 is a new design with little in common with 32-bit ARM. Pelc finds
  PowerPC experience more useful, and code density better than expected.
- Immediate values come in many encodings, each with its own limits.
- Calls reach ±128 MB and most conditional branches ±1 MB.
- Conditional instructions such as `csinv` make a Forth flag with no
  branch.
- Caches are the hard part. Newly written code must be flushed before it
  runs, and the port is described as not finished with this.
- A disassembler is essential for debugging native code.
- A port has five parts: assembler, disassembler, code generator, a few
  words in assembly, and the operating system interface.

## Where BasicForth Already Stands

Read against the source on 2026-12-21.

- `platform_flush_icache` cleans the data cache (`dc cvau`) before it
  invalidates the instruction cache (`ic ivau`), and reads both line sizes
  from the CPU. The paper's example has no `dc cvau`.
- Comparisons use `csetm`, with no branch.
- `execute` is a direct jump.

## What It Offers BasicForth

Likely best first.

1. **Smaller stubs for constants and `create`d words.** A constant today
   saves its return address, calls `forth_lit`, holds 8 bytes of data,
   restores and returns. It could be

       movz x9, #42
       str  x9, [x19, #-8]!
       ret

   with no call and so nothing to save; a large value takes up to four
   move instructions. A comment in the ARM64 source puts a `forth_lit`
   literal at 10.6 ns on the Pi 400 against 1.94 ns for a plain call. This
   is the ARM64 side of the stub change in
   [How to Implement Words (Efficiently)](How-to-Implement-Words-Efficiently.md),
   and whatever reads or patches the stub's cell needs a new home for it.
2. **The immediate form for `[']` and `postpone`.** Both use
   `compile_literal` on purpose, so that `dis` can name the xt. If `dis`
   learned the immediate form they could use `compile_literal_imm`. The
   same holds on x86-64.
3. **Tail calls restore the return address first:** `bl foo; ldp; ret`
   becomes `ldp; b foo`. See
   [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md)
   for when not to.
4. **No save and restore in a word that makes no calls.** Of little use
   until short primitives are inlined.
5. **`2dup` as one `ldp` and one `stp`.** Small.

## Top of Stack in a Register

VFX keeps the top item in a register. A push then saves the old top to
memory and a pop loads the next item, so pushing and popping alone gain
nothing. The gain is in words that use the top and leave a new one. Memory
accesses per word on ARM64, counted from the source:

| Word | All in memory | Top in a register |
|---|---|---|
| `1+` | 2 | 0 |
| `@` | 3 | 1 |
| `+` | 3 | 1 |
| `swap` | 4 | 2 |
| `dup` | 2 | 1 |
| a literal | 1 | 1 |
| `drop` | 1 | 1 |
| `!` | 3 | 3 |

`drop` counts one because it reads the item, which is what trips the
guard page on an empty stack.

BasicForth keeps the top in X20 on ARM64 (see
[Core_Primitives.md](../Core_Primitives.md)). Words that need an item and would not
read its cell read it all the same, for an exact underflow, so `1+` and `dup`
have one more access than the table says.

What BasicForth's own records said before that:

- `docs/Performance.md`: each added word costs 0.84 ns against 0.45 for
  gforth-fast, and gives the memory stack as the reason.
- `docs/TODO.md`, the `to <local>` entry: a store read straight back costs
  about six cycles on the Pi 400, and a top-of-stack register is one of the
  two fixes it names.
- The engine had this once. The top was in R14 on x86-64 and X20 on ARM64
  until 2026-04-06, when the stack became pure memory to remove what was
  called the phantom item: with the stack empty the register still held a
  stale value. `+` on an empty stack silently added that value, `.s`
  reported the wrong depth, and underflow was caught in some words and not
  others. The same week `execute` on an empty stack jumped to address 0.
  Since then the depth is the base minus the pointer, and an empty stack
  holds nothing.

What there was to settle:

- what the register means when the stack is empty;
- how the guard-page check for an empty stack works when a word such as
  `1+` no longer touches memory;
- `.s`, `depth`, `catch`, error recovery and calls to C;
- nearly every primitive changes, on both architectures.

It pays more once short words are inlined, since each word is a call and a
return today. A suggested order: stubs, folding, inlining, then measure
again.

## Related

- [Inside the MPE VFX Code Generator](Inside-the-MPE-VFX-Code-Generator.md)
- [The New Gforth Header](The-New-Gforth-Header.md)
