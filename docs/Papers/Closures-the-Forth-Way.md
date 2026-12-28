# Closures — the Forth Way

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
tried.

Paper: M. Anton Ertl and Bernd Paysan, "Closures — the Forth Way", 2018,
fourteen pages on nameless words that carry their own copy of some values.
The PDF and the fuller reading notes are kept with the other papers,
outside this repository.

## What the Paper Says

- **The problem.** A quotation, `[: ... ;]`, cannot use the outer word's
  locals: they may be gone when it runs.
- **The answer.** `: adder ( n -- xt ) [{: n :}d n + ;] ;`. The values are
  taken from the stack when the closure is made, and are ordinary locals
  when it runs.
- **The programmer picks the memory:** `:}d` the dictionary, `:}h` the
  heap (freed with `>addr free throw`), `:}l` the locals stack, and `:}*`
  and `:}xt` for any allocator.
- **Values that change** are shared by address. The value has one home in
  memory, and closures hold its address and use `@` and `!`.
- **How it is built.** A closure is like a nameless `create ... does>`
  word: the code is shared, the values are the data, and running it first
  copies them to the locals stack. It took 109 lines on top of Gforth's
  locals and quotations.
- **Cost in Gforth, in cycles.** Making one takes 21 on the locals stack,
  63 in the dictionary, 114 on the heap with its `free`. Making a
  `:noname` in its place takes about 5100. Running one with one cell takes
  about 7.
- **Defining words.** Values passed this way have names and cannot be
  changed later through the word's body, so a compiler could treat them as
  constants.

Where they help: giving a general word such as `map!` an extra value;
callbacks that must remember something (buttons, menus, timers, game
events); defining words with several values, in place of `,` and fetching
by offset. Often something simpler will do: leave the value on the stack
under the called word's arguments, or use `create ... does>`.

## What It Offers BasicForth

Read against the source on 2026-12-21.

- **Quotations come first** (`docs/TODO.md`). They are useful alone, and
  closures build on them.
- **The frame of locals fits.** A closure copies its values into one, on the
  return stack. `does>`
  after locals is refused today because its body outlives the frame
  (`docs/Locals.md`); a closure copies the values, so it does not have
  that problem.

### The main question: what is a closure's xt?

`execute` jumps straight to the xt, so an xt is the address of machine
code. Each closure needs its own, yet all closures made at one place share
their code.

1. **A small code stub per closure,** which loads its data address and
   jumps to the shared code. Simple, and close to a `create ... does>`
   word today. But it writes machine code while the program runs: a cache
   flush on ARM64, and memory that is writable and executable, which the
   code and data split is meant to end.
2. **A marked xt that `execute` recognizes.** No code is written, but
   every `execute` and every deferred word pays for the check.
3. **A pool of stubs made ahead of time.** Each is the same code and loads
   its data from its own slot in a data area. Making a closure takes a
   free stub and fills its slot, so only data is written. The pool has a
   size, or grows in blocks, and stubs have to be given back.

The third fits the split best. The first is enough for closures made while
a program loads, such as those in defining words.

### A suggested order

Quotations; then dictionary closures (`:}d`); then heap closures (`:}h`)
if games or callbacks need them. `:}l` last: its closure has to disappear
when the word returns or a `throw` passes through, and with a pool its
stub has to be given back then too.

### To allow for in the engine work

- **A definition inside a definition.** The compiler's state for the
  current word (its locals, control flow, waiting constants and code
  start) has to be saved and restored around the inner one.
- **An xt with no name, or with no code of its own.** `:noname` already
  gives the first. `see`, `dis` and the compact ELF would meet both.

## Related

- [Sections](Sections.md): where a quotation's code goes.
- [Automatic Scoping of Local Variables](Automatic-Scoping-of-Local-Variables.md)
