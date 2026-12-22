# Code-Copying Compilation in Production

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed or built, and no
inlining has been tried.

Paper: M. Anton Ertl and Bernd Paysan, "Code-Copying Compilation in
Production: An Experience Report", 2025. Gforth has built native code since
2003 by copying the machine code of its primitives, as compiled by GCC, one
after another. The sections cited below are 2 and 4 to 7. The PDF and the
fuller reading notes are kept with the other papers, outside this
repository.

## What the Paper Says

- **Performance (2).** With all its optimizations Gforth is about as fast
  as SwiftForth, which has a conventional compiler, and typically half as
  fast as VFX. The authors credit VFX's lead to register allocation and
  aggressive inlining.
- **An empty word can be expensive.** In the `cd16sim` benchmark one call
  to an empty definition takes two thirds of Gforth's run time. VFX
  inlines it away.
- **Effort.** Basic copying took about 500 lines, and the four
  optimizations together about 5000. Each AMD64 or IA-32 SwiftForth target
  has about 7000.
- **Small steps (2.3).** Each optimization can be added and turned off
  separately, with threaded code to fall back on.
- **Relocatability (4.5).** A snippet can be copied only if it behaves the
  same at another address. A relative call to something outside it breaks.
- **The test for that.** Assemble everything twice, the second time with
  16 bytes of padding around each snippet, and compare the bytes. Equal
  bytes mean the snippet can be moved.
- **GCC caused most of the trouble (5):** it reordered, merged and
  duplicated code.
- **Copy-and-patch (7.3)** also fills in constants and branch targets.
  SwiftForth does this with hand-written snippets.
- **Systems that forbid writable and executable memory (6).** macOS on
  Apple silicon has its own interface for it. Mapping the same memory
  twice is suggested and untried.

## What It Offers BasicForth

The primitives here are hand-written assembly, so the trouble with GCC and
Gforth's virtual machine pointer do not apply. SwiftForth is the closer
model. All of this bears on the peephole inliner item in `docs/TODO.md`.

### The copy test answers that item's three risks

| Risk in the TODO item | Answer |
|---|---|
| A table of bytes goes out of date | Copy from the real primitive, so there is no table |
| A body cannot be moved | The padding test finds it at build or test time |
| `0xC3` can sit inside an x86 instruction | A label before the final `ret` marks the end |

### The test is not enough alone

It finds code that refers to something outside itself. It cannot find code
whose meaning depends on being called. A script over the disassembly of
the installed x86-64 binary, 2026-12-21, sorted the primitives that are not
immediate. It is a rough check and not a proof, and ARM64 was not looked
at:

- **63 look safe to copy,** at 24 bytes or less without the final `ret`:
  the stack words, arithmetic, comparisons, `@`, `!`, `c@`, `c!` and
  others.
- **5 have a `ret` in the middle:** `/mod`, `um/mod`, `sm/rem`, `fm/mod`
  and `>f32`. Copied, that `ret` would return from the caller.
- **`>r`, `r>` and `r@` step around their own return address.** They need
  a separate inline form, which is shorter: `>r` becomes a pop from the
  data stack and a push.
- **115 use something outside themselves,** and 6 are longer than 24
  bytes.

So a primitive needs both: a mark set by hand that says it may be copied,
and the padding test to catch a wrong mark.

### Size

A call is 5 bytes. Only `negate`, `1+`, `1-`, `invert` and `2/` are
shorter; most of the rest are 9 to 20 bytes. Copying them all would grow
compiled code, in a 512 KB dictionary. A limit on the size to copy is
worth measuring.

### Order

- Copying removes the call and the return, but every word still goes
  through the stack in memory. Literals, folding, compare-and-branch and a
  top-of-stack register remove that part.
- Keep a switch that turns copying off, as Gforth has. `dis` stays
  readable for teaching, and it shows whether a bug comes from the
  optimizer.
- `cd16sim` is one of the two larger programs `tests/bench/run.py --more`
  times, so it is a ready before-and-after test for inlining.

## Related

- [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md)
- [Compiling Forth for Performance](Compiling-Forth-for-Performance.md)
- [Stack Caching in Forth](Stack-Caching-in-Forth.md): the benchmark suite.
