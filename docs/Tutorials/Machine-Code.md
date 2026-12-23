# Machine-Code — What Your Words Compile To

You've been told BasicForth compiles your definitions to real machine code —
no interpreter in the middle. In this lesson you stop taking that on faith:
you'll disassemble your own words and read the instructions the compiler
laid down, watch a constant hide its bytes in the code stream, and peek at
the assembly behind the built-ins.

The listings below appear on an x86-64 machine; on ARM64 the instructions
differ but every idea is the same — that's the point of using the system
disassembler. Addresses in *your* session will differ from any shown here;
that's normal, they depend on what you've defined.

This is a *lesson*: short steps, one idea each. Type `next` to continue,
`back` to re-read, and `end-tutorial` to stop.

Type `next` to begin.

## Load the tool

The disassembler is a library, loaded on demand:

    require disasm.fs

It drives the system's `objdump` (from binutils — the same tool that built
BasicForth), so it needs that on PATH; if it's missing, `dis` says so
politely instead of guessing. Type the line, then `next`.

## Your first disassembly

Define a word, then ask to see its machine code:

    : sq  dup * ;
    dis sq

The banner tells you where the code lives (an address in the
*dictionary*) and how big it is — a few dozen bytes at most. Then the
listing, one machine instruction to a line. Normally it is seven instructions
that do the work and a `ret` (on ARM64 there is also an `stp`/`ldp` pair, which
saves the return address and restores it). `\ dup` stands beside the first
instruction of the `dup`, and `\ *` beside the first of the `*`. That's the whole
word. `next`.

## Copied, not called

Look at what the compiler did with `: sq dup * ;`. Both words are so short that
going to them and coming back would cost more than the work they do, so it
copied their instructions into `sq`, one after the other. Your definition *is* a
machine-code subroutine, run by the CPU directly.

The names in the margin are `dis` helping you: a raw listing only shows
instructions, so `dis` recognizes the ones that came from a built-in word and
writes the word's name beside them. (Started with `BASICFORTH_OPTIMIZE=0`,
BasicForth copies nothing: `sq` is then a `call` to `dup`, a `call` to `*` and a
`ret`.) `next`.

## Inside a building block

Where did those instructions come from? Look inside `dup`:

    dis dup

This time the banner says *primitive*: `dup` isn't compiled Forth, it's
hand-written assembly living in the BasicForth binary itself, under the
symbol `forth_dup`. Three instructions on x86-64: fetch the top of stack,
grow the stack, store the copy. They are the ones you saw in `sq`, with a `ret`
after them. The register there (`%r15` on x86-64,
`x19` on ARM64) is the **data stack pointer** — the stack your numbers
live on is just memory it points at. `next`.

## Subroutine Threaded Code

What about a word of your own?

    : cube  dup sq * ;
    dis cube

Between the `dup` and the `*` there is one instruction for `sq`: a `call` (on
ARM64 a `bl`), with the name of the word it goes to. The CPU runs `sq` and comes
back for the rest. Calling one word after another is called **Subroutine
Threaded Code**, and it's the heart of BasicForth. All of your own words are
called like this, and so are the built-in ones that are too long to copy. `next`.

## The last call is a jump

    : fourth  sq sq ;
    dis fourth

`fourth` calls `sq` twice, but normally there is one `call`, and then a `jmp` (on
ARM64 a `b`). A `call` comes back, and after the second `sq` there is nothing left
for `fourth` to do but return. So it jumps, and `sq` returns straight to whoever
called `fourth`. When the last thing is not a call, as in `cube`, the definition
ends in a `ret` of its own. (With `BASICFORTH_OPTIMIZE=0` every definition does.)
`next`.

## A number becomes an instruction

Numbers need different treatment — there's no `call 5`. Look:

    : five  5 ;
    dis five

No call at all. The compiler builds the 5 *into* an instruction that
writes it straight to the stack, so the number is right there in the
disassembly where you can read it. That is the cheapest thing it could
possibly do: nothing is fetched, nothing is called. `next`.

## A sum becomes a number

What if the numbers are only there to be worked out?

    : four-k  1024 4 * ;
    dis four-k

Normally there is no `*` in the listing, and no 1024 either. The compiler holds
a number back until it sees what comes next. Here that was a word it can work
out by itself, so it did, and compiled the answer: 4096, which objdump writes as
`0x1000`. Write a sum the way you think of it; it costs nothing when the word
runs. (With `BASICFORTH_OPTIMIZE=0` both numbers and the `*` are there.)
`next`.

## Data hiding in the instruction stream

Some words really do carry data among their instructions. A constant is
one:

    42 constant answer
    dis answer

Here you *do* see a call to `lit`, and the next 8 bytes *are the number
42* — data sitting in the middle of the code. Words built this way keep
their data where the system can find it: that cell is what `>body` points
at for a `create`d word, and what `to` writes into for a `value`. A plain disassembler would chew those bytes
into garbage instructions (on x86-64 it even loses step and swallows the
following `ret`), but `dis` knows the compiler's idiom and prints the
span as what it is: `\ literal: 42`, hex intact, `ret` still honest.
Strings work the same way: try `: hi ." hello" ;` then `dis hi` and read
your text back out of the code. `next`.

## Control flow becomes jumps

`if` doesn't call anything — it compiles a test and a conditional jump:

    : odd?  1 and if 1 else 0 then ;
    dis odd?

First comes `1 and`. There is normally no `call` for it: the compiler held the
1 back, saw `and`, and compiled an instruction that does the whole job with the
1 inside. Then comes a short test-and-branch sequence, and the
jump's target is an address *inside this same listing* — skip ahead and
you'll find the instruction it lands on. `if`/`else`/`then` vanish at
compile time; only jumps remain. A comparison goes with them: in `5 < if` there
is normally no `<` to call, only a compare and a jump. (The three numbers are built into
instructions, as you now expect.) `next`.

## A variable is code too

    variable hits
    dis hits

Even a variable compiles code: a call to `lit` with the *address* of its
cell inline — shown as a `\ literal:` whose hex value is exactly where
your data lives — then `ret`. That's how `hits` pushes its address when
you type it. The stub also leaves `does>` (see `help defining-words`) room
to graft new behavior onto a created word later: on x86-64 that's the
trailing `nop`s you see after the `ret`; on ARM64 `does>` instead
overwrites the `ret` itself with a branch. `next`.

## Using a variable

What happens when another word uses it?

    : bump  1 hits +! ;
    dis bump

`hits` appears in the margin, and normally beside an address instead of a
`call`. The compiler knows where the cell is and that it will never move, so
it builds the address in, just as it built in the 5. Running `hits` itself is
for when you type its name. A constant's number and a `value`'s contents are
reached the same way, with no call.

There is normally no call to `+!` either. The 1 and the address were both held
back when `+!` came along, so on x86-64 the whole of `bump` is one `addq` and a
`ret`. ARM64 cannot add to memory directly: it loads the cell, adds 1 and
stores it back. `next`.

## Reading a big one

Now you can read real machinery. If you did the Exceptions lesson:

    dis catch

There's the whole exception frame from that lesson, laid out in
instructions: a run of pushes saving the interpreter's state (objdump
labels the globals by name — `<handler>`, `<source_addr>`), the indirect
`call` that runs your word, and the success path that pushes 0. Machine
code with the lights on. `next`.

## When dis can't help

`dis` needs a word it can find and locate:

    dis nosuchword          \ ? nosuchword

A typo gets the usual complaint. Words with no dictionary entry
(`:noname` definitions) and hidden internals can't be looked up by name —
though `dis` still *annotates* hidden ones like `lit` when they show up as
call targets in other listings. `next`.

## Where to go next

- `see sq` shows the *source* of a word; `dis sq` shows the *code*. Two
  sides of the same coin — `help tools` lists both.
- docs/Disassembler.md explains how `dis` works — including how it finds
  the running binary and why the same lesson works on ARM64.
- The instruction cheat-sheets: docs/x86_Quick_Reference.md and
  docs/ARM64_Quick_Reference.md.
- Try `dis` on anything you define from here on. When a definition
  surprises you, the machine code never lies.

Type `end-tutorial` to leave — everything you defined is still here.
