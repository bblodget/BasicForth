# Compiling Forth for Performance

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
measured.

Paper: Thomas Almy, "Compiling Forth for Performance", Journal of Forth
Application and Research 4(3), 1986, ten pages on CFORTH, a compiler for
the Z-80 and 8086 that turns a whole Forth program into a small executable.
It is not interactive. The PDF and the fuller reading notes are kept with
the other papers, outside this repository.

## What the Paper Says

- **Words are handled by class:** colon and code words, data, literals,
  arrays and tables, built-in words, and `does>` words.
- **Constants and variables are literals.** They take no code in the
  program. The price: a constant cannot be ticked and a variable cannot be
  `execute`d.
- **A literal stack.** Literals wait at compile time. That allows folding,
  cheaper instructions (`1 +` as an increment, powers of two as shifts),
  and immediate operands or direct addresses.
- **Up to two stack items in registers,** tracked by the compiler, so with
  both in use `swap` emits no code.
- **Looking ahead.** The next word is checked before code is generated. A
  fetch merges with the arithmetic after it (`I +` is one add). A
  comparison merges with the branch after it: `0< IF` is two instructions
  where it was six, and `0=` before `IF` only flips the condition. An
  array access merges with the fetch or store after it.
- **Processor state.** The compiler knows when the CPU flags already
  describe the top of the stack, and skips the test.
- **Tail calls.** `: 2*. 2* . ;` ends in a jump.
- **`H:`** defines a word that runs in the compiler and is not in the
  program.
- **Libraries are source.** Only the words needed get compiled.

Its sieve, ten iterations on a 6 MHz IBM PC AT: 3.6 s and 458 bytes,
against 5.3 to 6.5 s for the C and Pascal compilers tested and 18.9 to
25.6 s for two other Forths. One small benchmark, against the compilers of
1986.

## What It Offers BasicForth

### Support for what is already recorded

- **Constants and `create`d words as literals** (`docs/TODO.md`, the inline
  constants item). An interactive system keeps the real word, to be ticked
  and executed; only a compiled reference becomes a literal. Not for a
  `value` or a deferred word, which change later, and with care for a word
  that `does>` changes.
- **Waiting constants** and **tail calls,** both in `docs/TODO.md`.
- **More stack items in registers,** only after inlining
  ([Stack Caching in Forth](Stack-Caching-in-Forth.md)).

### New: merge a comparison with its branch

Read against the source on 2026-12-21. `=` leaves a true or false value in
memory, and the code `if` compiles then loads it, pops it and tests it. On
x86-64, `=` and `<` each contain a conditional jump of their own, so
`= if` runs two where one would do.

Looking ahead is awkward in Forth, since the next word may be immediate or
may parse. Looking back gives the same result: the comparison compiles
nothing and is recorded as waiting.

- `if`, `while` and `until` take a waiting comparison and compile a compare
  and a conditional jump.
- `0=` flips a waiting comparison.
- Anything else first compiles the usual call to the comparison word.

To watch:

- **It is an exception to the rule for waiting constants.** That rule
  writes out whatever is waiting before every immediate word, and `if`,
  `while` and `until` are immediate. These three have to see a waiting
  comparison first. Worth allowing for when the waiting entries are
  designed, even if this is built later.
- **A constant may be waiting under the comparison.** `5 < if` can then
  compare with an immediate operand.
- **Flags on x86-64.** An `add` to the data stack pointer overwrites them.
  Pop before comparing, or move the pointer with `lea`.
- **ARM64 gains less.** Its comparisons use `csetm` and have no jump; the
  call and the memory accesses still go. `cbz` and `tbnz` can do `0= if`
  and `0< if` with no compare.
- **`dis`** would show a compare and a jump where the source names a word.

A smaller step that needs none of this: the x86-64 comparisons could make
their flag with no jump, as the ARM64 ones do.

### Later

- **Flag tracking.** `+ dup 0< if` could skip the test. The record has to
  be dropped at `then`, `begin` and wherever else two paths meet. The gain
  is one cheap instruction on x86-64 and little on ARM64.

### The compact ELF

- CFORTH shows that building from source works (`docs/WildIdeas.md`): no
  headers, only the library words needed, and compile-time code run on the
  host.
- `H:` is an explicit form of the flag for words that need the compiler.
- It leaves `'`, `FIND`, `COMPILE`, `LITERAL`, `[` and `]` out of the
  program; `'` and `FIND` still work while compiling.

## Related

- [Inside the MPE VFX Code Generator](Inside-the-MPE-VFX-Code-Generator.md):
  the same pairs, such as `> if`, as special cases.
- [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md):
  tail calls.
