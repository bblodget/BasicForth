# Locals — Design Note

`{: a b c :}` names the top items of the stack for the rest of a definition. How a program uses
it is in [Language-Reference/Locals.md](Language-Reference/Locals.md). This note says how it is
built and why it is built that way. The code that comes out, routine by routine, is in
[Compiler.md](Compiler.md#locals).

## Why Locals

Three or more arguments is where stack notation stops being easy to read, and code for games and
graphics is full of `x y w h color`. Without names such a word carries a stack comment on nearly
every line, and a mistake in the comment costs as much time as one in the code.

It serves the aim of the project directly: boot up and start coding. Juggling the stack is
the first wall for someone who comes from BASIC or C.

## The Syntax

It is that of Forth 2012, section 13, all of it:

    {: <arg>… [| <val>…] [-- <comment>…] :}

It leaves `{` free for something else. `to` writes a local. A name behind the `|` takes nothing from
the stack. The standard leaves its first value open, and here it is 0.

## The Frame Is on the Return Stack

A definition with locals moves the stack pointer down by a cell for each of them at `{:`, stores the
arguments there, and moves it back at `;` and `exit`. Local `n` is the cell at `8*n` from the stack
pointer, so a reference is one load and `to` is one store. ARM64 wants the stack pointer to be a
multiple of 16, so a frame of an odd number of locals has a cell to spare.

What follows from the place:

- **Nothing has to be done to give frames up.** A `throw`, `abort`, `quit`, a fault and Ctrl-C put the
  return stack back as a whole, and the frames on it go too. `catch` keeps nothing for locals.
- **Each thread has its own,** as it has a return stack of its own. A recursion with
  locals ends in `return stack overflow` when that is full. A worker's is `THREAD_RSTACK_SIZE` bytes
  (`src/config.inc`), and the main thread's is the stack of the process.
- **A word shares the place with `>r` and `do`.** What they push is on top of the frame, so the
  distance to a local changes while the word runs.

So **the compiler counts** what the definition has pushed on top of its frame, and adds that to the
offset of each load and store. The count has to be the same on every way to a place, and at `{:`
and at the end it has to be 0. A definition with locals in which that is not so
is refused with a message, and one without locals is never refused for it.
[Compiler.md](Compiler.md#what-is-on-the-return-stack) has the count, the messages, and what it does not
see.

## A Reference Is Open-Coded

The compiler puts the load itself in the definition, and calls nothing. This decides whether locals
are worth having: they take the place of a few stack words, and a reference by way of
a `create`/`does>` word, as a `variable` is one, would cost more than those. No test of
results would notice. `tests/bench-locals.fs` measures it: a local beside `dup`, `over`, a number and
`variable @`, and a word with locals beside the same one written with stack words.

The frame is open-coded as well (`(lframe,)`), since the number of locals is known while `{:` runs.

## Where Locals Are Not in Memory

With optimizations on, a local is an item of the block model, as a number or a result is.

- **A definition that is one block from `{:` to `;`** (no call, no branch, no loop) **has no frame.** An
  argument stays in the register or the cell it came in, a reference is a copy of the item, and `to` puts
  another in its place. [Compiler.md](Compiler.md#locals-without-a-frame) says which definitions
  keep their frame.
- **A `do` loop whose body is one block has its locals in registers all the way round.** They are
  loaded in front of it, and those that `to` changes are stored behind it. If there are more than there is
  room for, those that are used least stay in the frame.
  [Compiler.md](Compiler.md#locals-carried-round-a-loop) has the rules.

Everywhere else the frame is up to date at every call, branch and fault. In such a loop it is not, and
nothing can tell: a fault or a Ctrl-C there gives up the frame.

## Where `{:` May Appear

The frame is made where `{:` stands and released once, when the definition returns. That is only right
if it is made on every way through the word, and once. So `{:` is refused

- **where the compile-time stack is not empty:** inside an `if`, `begin`, `do` or `case` that is still
  open, and behind a `[ … ]` that left a value, which looks the same. A structure that is closed does no
  harm;
- **a second time** in one definition.

A check while the program runs would cost every call something. `tests/test_integration.sh` has both sides
of the rule, what is refused and what is allowed.

## `does>` Is Refused

The code behind `does>` runs when the word that was *created* runs. By then the defining word has returned,
and its frame is gone:

    : mk {: v :}  create v ,  does> @ v + ;

The name `v` is in sight there, but its cell is not a local any more. It would not crash: it would
read whatever is there now, and give a wrong number. So `does>` in a definition with locals is a compile
error.

`:noname` takes locals like any other definition.

## Shadowing

A local wins over anything of the same name in the dictionary, up to the `;`. The standard requires that,
and other languages do it. In Forth it goes further, since a name can be a verb:

    : sum {: i :}  10 0 do i + loop ;   \ `i` is the local, NOT the loop index

`i` is about the most natural name a local can have, and `{: dup :}` would be worse. So the compiler says
so when a local's name is a word already. It is a note and not an error, and it comes only for what
is typed: a library that has a local `i` does not repeat it on every load. `(loading?)` tells the two
apart, as it does for the `redefined` warning. SOURCE-ID would not do, since it is -1 for a string that a file
evaluates.

`to` finds names in the same order: the local if there is one, else the `value`. `is` on a local is an
error, since a local is not a deferred word.

## The Names Are State of the Compiler

While a definition is open the names of its locals are in a table (`locals_names`, `locals_count`), with room
for 16 of up to 31 characters. Every way of giving up a definition has to empty it: an error in the line
(`.Lil_err_abort`, `.Lcf_abort`), an uncaught `throw`, `quit`, a fault, and a region that is full. Else the
next definition would find names that are not its own. It would compile, and be wrong.
[Abort_Routes.md](Abort_Routes.md) lists those ways.

## Why in Core

It cannot be a file for `require`. The interpreter has to look for a local *before* it looks in the
dictionary, and that is the outer interpreter in `core.s`. The offsets of the references need the count of
the return stack, which the words of `core.s` that compile `>r`, `do` and the branches keep.

The parsing word `{:` is in `core.fs`. What it calls is in `core.s`: `(loc-add)`, `(loc-count)`,
`(loc-clear)`, `(loc-max)` and `(cf-open?)` for the table, and `(lframe,)` for the frame.

A definition without locals has no code for any of it. While one is compiled, a name
costs one comparison more, with an empty table.
