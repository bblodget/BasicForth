# Debugging Optimized Code with Dynamic Deoptimization

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
tried.

Paper: Urs Hölzle, Craig Chambers and David Ungar, "Debugging Optimized
Code with Dynamic Deoptimization", 1992, twelve pages on debugging in
Self, an object-oriented language that depends on heavy inlining. The PDF
and the fuller reading notes are kept with the other papers, outside this
repository.

## What the Paper Says

- **Don't debug the optimized code.** Turn the part being debugged back
  into plain code, and leave everything else running at full speed.
- **Notes from the compiler** say what was inlined where, and where each
  variable lives, or its value if it was folded away.
- **Interrupt points.** Optimized code can stop only at calls and at the
  ends of loops. The compiler is free to rearrange code between them.
- **Lazy conversion.** A stack frame is converted only when control
  returns to it.
- **Changing a word.** The system records which code holds an inlined copy
  of it, and replaces that code.
- **No tail calls:** the erased stack frames cannot be rebuilt.
- **Cost.** The debugging information took 1.2 to 2.3 times the space of
  the machine code. Checking for interrupts slowed typical programs by
  about 4%.

## What It Offers BasicForth

### A plain compile mode in place of deoptimization

BasicForth keeps the source, and Forth words are small and easy to run
again. So a word can be compiled again with the optimizations off, and the
hard part of the paper, converting a word while it runs, is not needed.

- Plain mode turns off inlining, folding, compare-and-branch and tail
  calls.
- `redo` covers a word typed at the prompt. For words from a file, plain
  mode and `reload`.
- Callers keep using the old version until they are compiled again too, as
  with `redo` today. An inlined copy behaves the same way, so Self's
  tracking is not needed.
- It is a test tool as well: the suites should give the same results both
  ways. A difference points at the optimizer, or at code that relies on
  something it should not.

### A debugger, easiest first

1. **Trace points,** like Gforth's `~~`: print the source location and the
   stack, then carry on.
2. **`stop`,** a prompt inside a running word, already proposed in
   `docs/TODO.md`.
3. **A backtrace after a crash:** turn the addresses on the return stack
   into word names. It takes some guessing, since `>r` values and loop
   counters are on that stack too.
4. **Single-stepping.** In plain mode, compile a call to a step word
   before each word. It shows the next word and the stack and waits for a
   key. Words compiled this way can be stepped into; others run as one
   step. This is the compile mode the `stop` item already names as the
   larger job.

The first two do not depend on the engine work and would help while doing
it. Stepping needs plain mode. Tail calls and inlining hide some callers
from a backtrace; turning them off in plain mode should be enough.

### What the engine work should allow for

- **An off switch that every optimization respects,** from the first one.
- **One place where every word is compiled,** where the step call can go.
  Literals, folding and inlining need the same place
  ([The New Gforth Header](The-New-Gforth-Header.md)).
- **A way from any code address to its word.** Backtraces need it.
  `(nt>code)` gives a word's start and length, so this is a range check
  over the headers. Primitives have a length of 0 and need another rule.
- **A record of what was inlined,** such as "these bytes came from `1+`",
  so that `dis` stays readable.

## Related

- [Code-Copying Compilation in Production](Code-Copying-Compilation-in-Production.md):
  the same off switch, in Gforth.
- [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md)
