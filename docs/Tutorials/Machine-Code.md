# Machine-Code — What Your Words Compile To

You've been told BasicForth compiles your definitions to real machine code —
no interpreter in the middle. In this lesson you stop taking that on faith:
you'll disassemble your own words and read the instructions the compiler
laid down, find the data a constant and a variable keep beside their code, and
peek at the assembly behind the built-ins.

The listings below appear on an x86-64 machine; on ARM64 the instructions
differ but every idea is the same — that's the point of using the system
disassembler. Addresses in *your* session will differ from any shown here;
that's normal, they depend on what you've defined.

This is a *lesson*: short steps, one idea each. Type `next` to continue,
`back` for the step before, `step` to see this one again, and `end-tutorial`
to stop.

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
listing, one machine instruction to a line. It is a short one.

On x86-64 it is normally two instructions that do the work and a `ret`. The first only sees
that there is a number on the stack. The second is `imul %r14,%r14`: the top number, times
itself. On ARM64 it is the same two, and the second is `mul x20, x20, x20`. There is a `nop`
before and after them: in a longer word an `stp` and an `ldp` there save the return address
and restore it.

That's the whole word. `next`.

## Nothing is called

Look at what the compiler did with `: sq dup * ;`. Both words are so short that
going to them and coming back would cost more than the work they do, so it
put the instructions that do their work into `sq`. Your definition *is* a
machine-code subroutine, run by the CPU directly.

The compiler goes a step further. It knows that a `dup` only says *the same number once more*, so it lays down
nothing for it, and lets the multiply use that number twice.

Try one with a built-in word whose instructions are a plain copy. `m*` multiplies two
numbers into an answer two cells wide:

    : wide-sq  dup m* ;
    dis wide-sq

The name in the margin is `dis` helping you: a raw listing only shows
instructions, so `dis` recognizes the ones that came from a built-in word and
writes the word's name beside the first. (Started with `BASICFORTH_OPTIMIZE=0`,
BasicForth copies nothing: `sq` is then a `call` to `dup`, a `call` to `*` and a
`ret`.) `next`.

## Inside a building block

What does a built-in word look like? Look inside `dup`:

    dis dup

This time the banner says *primitive*: `dup` isn't compiled Forth, it's
hand-written assembly living in the BasicForth binary itself, under the
symbol `forth_dup`. Three instructions on x86-64: see that there is something to copy,
grow the stack, store it. Two on ARM64, which grows the stack and stores in one. Then a `ret`.
The register there (`%r15` on x86-64,
`x19` on ARM64) is the **data stack pointer** — the stack your numbers
live on is just memory it points at. All but the top one: that number has a register of
its own, `%r14` or `x20`, and the work gets done there. The memory starts with the number
under it. `next`.

## A short word of your own

What about a word of your own?

    : cube  dup sq * ;
    dis cube

There is normally no `sq` in the listing. A word made of only a few others is not worth
going to either, so the compiler put what `sq` is made of in its place: the two multiplies
you see are what `dup dup * *` would give. Small words with good names cost
nothing. (With `BASICFORTH_OPTIMIZE=0` there is a call to `sq`.) `next`.

## Subroutine Threaded Code

A longer word, or one with an `if` in it, stays where it is:

    : clip  dup 100 > if drop 100 then ;
    : grow  1+ clip 2 * ;
    dis grow

Between the `1+` and the `2 *` there is one instruction for `clip`: a `call` (on
ARM64 a `bl`), with the name of the word it goes to. The CPU runs `clip` and comes
back for the rest. Calling one word after another is called **Subroutine
Threaded Code**, and it's the heart of BasicForth. The built-in words that are too
long to copy are called like this too. `next`.

## The last call is a jump

    : grow2  grow grow ;
    dis grow2

`grow` is short, so what it is made of is here twice, and `clip` comes up two times. Both
are a `call`, because there is still a `2 *` to do after each. Now put it last:

    : up2  1+ clip 1+ clip ;
    dis up2

Normally there is one `call`, and then a `jmp` (on
ARM64 a `b`). A `call` comes back, and after the second `clip` there is nothing left
for `up2` to do but return. So it jumps, and `clip` returns straight to whoever
called `up2`. When the last thing is not a call, as in `grow`, the definition
ends in a `ret` of its own. (With `BASICFORTH_OPTIMIZE=0` every definition does.)
`next`.

## A number becomes an instruction

Numbers need different treatment — there's no `call 5`. Look:

    : five  5 ;
    dis five

No call at all. The compiler builds the 5 *into* an instruction that
puts it straight on the stack, so the number is right there in the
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

## Data apart from the code

Some words have data of their own as well as code. A constant is one:

    42 constant answer
    dis answer

The instructions make room, fetch something from memory, and jump. After them
come two lines that are not instructions: 8 bytes of data each. The first is the
number itself, `\ pushes: 42`. The second is the address of the code to go on to,
and for a constant there is nothing more to do: `\ then: return`.

Look at the addresses of those two lines: they are far from the ones above. Code and
data are kept in separate places, and only the place for code can be run. `dis`
knows where a word's data is and prints it as what it is. `next`.

## Text becomes two numbers

A string of letters does not fit in an instruction. So where does it go?

    : hi  ." hello" ;
    dis hi

Not into the code. The letters are kept somewhere else, and what `hi` pushes is two
numbers: the *address* of the text and its length, 5. `dis` follows the address
and shows what it finds there, `\ s" hello"`. (ARM64 needs two instructions to
build an address, and the text is beside the second.) Then comes `type`,
normally by a jump: it is the last thing `hi` does, so it can return for `hi` as well.

So `."` is `s"` and `type`, and a string costs what two numbers cost. `next`.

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

Even a variable has code, and look closely: apart from the addresses, the
instructions are the ones `answer` has. Only the data differs. What `hits` pushes is
the *address* of the place where its number is kept, its body: `\ pushes: its body`.
A `value` has the same code again, and `to` writes its first cell.

The second cell is where `does>` (see `help defining-words`) puts new behavior:

    : doubled  create ,  does> @ 2 * ;
    21 doubled twice-21
    dis twice-21
    twice-21 .

Same instructions, but the last line now says `\ then: does> of doubled`. `next`.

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
labels the globals by name — `<source_addr>`, `<to_in>`), the indirect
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

- `tutorial Optimizing` is the next lesson: why the code comes out as it does,
  and what makes a loop fast.
- `see sq` shows the *source* of a word; `dis sq` shows the *code*. Two
  sides of the same coin — `help tools` lists both.
- docs/Disassembler.md explains how `dis` works — including how it finds
  the running binary and why the same lesson works on ARM64.
- The instruction cheat-sheets: docs/x86_Quick_Reference.md and
  docs/ARM64_Quick_Reference.md.
- Try `dis` on anything you define from here on. When a definition
  surprises you, the machine code never lies.

Type `end-tutorial` to leave — everything you defined is still here.
