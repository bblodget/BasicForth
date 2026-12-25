# Performance — what BasicForth costs, and why

BasicForth compiles to native code, so "how fast is it" has an answer you
can measure at the prompt and then *read*: `time` gives you the number,
`dis` gives you the machine code behind it. This page does both for one
benchmark — counting to a billion — and draws out the two lessons hiding
in the numbers.

Everything here is a measurement, not an aspiration. Where we lose, it
says so.

## The measurements

Laptop: AMD Ryzen 9 8945HS, Linux, 2026-07-24. Every row runs the same
work — a loop of 10^9 iterations — timed as wall clock including process
startup (BasicForth's startup is below `time(1)`'s resolution, so wall
clock is loop time), best of five runs. Compared against g++ 11.4 at
`-O0`, gforth 0.7.3, and CPython 3.10.

The BasicForth rows were measured on 2026-12-25, same machine, best of three with
`time`.

    C++ -O0, counter only                       0.36 s
    BasicForth   do loop (empty)                0.20 s
    BasicForth   do 1+ loop                     0.20 s
    BasicForth   begin 1+ dup <n> = until       0.41 s
    C++ -O0, accumulator (two increments)       0.47 s
    gforth-fast  do loop                        0.99 s
    gforth       do loop                        1.24 s
    gforth-fast  do 1+ loop                     1.28 s
    gforth       do 1+ loop                     1.58 s
    Python       while n += 1                  45.3  s

Two honesty notes on the C++ rows. First, they are `-O0` on purpose: at
`-O2` the optimizer proves the loop's result and deletes it, and the
benchmark reports `0.00 s`. Unoptimized C is the fair reference because it
compiles the loop you actually wrote, which is what BasicForth does too.
Second, the two C++ rows exist because the loops differ in real work: our
empty `do loop` increments one counter, so it belongs next to C's
counter-only loop; `do 1+ loop` increments two, so it belongs next to C's
accumulator version.

Read that way: **a counted loop takes about half the time of unoptimized C**, empty
(0.20 vs 0.36 s) and with a short word in its body (0.20 vs 0.47 s). Unoptimized C
keeps its counter in memory. Both facts come straight out of the compiled code.

## Why counted loops are fast

`do`/`loop` compiles fully inline — no calls at all:

    require disasm.fs
    : b1 1000000000 0 do loop ;
    dis b1

    b1: 78 bytes at 00460570 (dictionary)
      460570:  49 83 ef 08           sub    $0x8,%r15        \ push the limit
      460574:  4d 89 37              mov    %r14,(%r15)
      460577:  41 be 00 ca 9a 3b     mov    $0x3b9aca00,%r14d
      46057d:  49 83 ef 08           sub    $0x8,%r15        \ push the start
      460581:  4d 89 37              mov    %r14,(%r15)
      460584:  41 be 00 00 00 00     mov    $0x0,%r14d
      46058a:  4c 89 f0              mov    %r14,%rax        \ DO: pop index
      46058d:  49 8b 17              mov    (%r15),%rdx      \     and limit
      460590:  4d 8b 77 08           mov    0x8(%r15),%r14
      460594:  49 83 c7 10           add    $0x10,%r15
      460598:  48 39 c2              cmp    %rax,%rdx        \ zero-trip check
      46059b:  0f 84 1c 00 00 00     je     0x4605bd
      4605a1:  55                    push   %rbp             \ save the registers
      4605a2:  53                    push   %rbx             \  of a loop around it
      4605a3:  48 89 d5              mov    %rdx,%rbp        \ and load them
      4605a6:  48 0f ba fd 3f        btc    $0x3f,%rbp
      4605ab:  48 89 c3              mov    %rax,%rbx
      4605ae:  48 29 eb              sub    %rbp,%rbx
      4605b1:  48 83 c3 01           add    $0x1,%rbx        \ LOOP: index+1
      4605b5:  0f 81 f6 ff ff ff     jno    0x4605b1         \  round again
      4605bb:  5b                    pop    %rbx             \ put them back
      4605bc:  5d                    pop    %rbp
      4605bd:  c3                    ret

The two bounds are built straight into instructions and run once, at entry.
The loop itself is the two instructions at `4605b1` and `4605b5`. The index is
in two registers, as a sum, chosen so that adding 1 overflows just when the limit
is reached (docs/Conditionals.md, "Counted Loops"). So there is no compare, the
loop touches no memory, and **nothing in it is a subroutine call**. That is the whole
explanation for 0.20 s: one pass a clock cycle.

It is also why we beat gforth here by 5×: a threaded-code system pays an
indirect dispatch per loop iteration, and we pay none.

## What a body word costs

Now put one word in the body:

    : b2 0 1000000000 0 do 1+ loop . ;
    dis b2

      ...
      46060b:  48 29 eb              sub    %rbp,%rbx
      46060e:  49 8b 07              mov    (%r15),%rax  \ 1+     <-- new
      460611:  49 83 c6 01           add    $0x1,%r14    \        <-- new
      460615:  48 83 c3 01           add    $0x1,%rbx
      460619:  0f 81 ef ff ff ff     jno    0x46060e
      ...

Two instructions were added: the whole of `1+`. A short primitive is not called. Its
own instructions are copied into the definition (docs/Compiler.md, "Primitives
Copied in Place"), so what a word costs in a loop is the work it does.

How much is that? Grow the body with `1+ 1-` pairs and measure the slope. The
gforth-fast column is from 2026-07-24:

    body words     BasicForth    gforth-fast
        0            0.20 s        1.03 s
        1            0.20 s        1.32 s
        2            0.40 s        1.57 s
        4            0.80 s        2.85 s
        8            1.60 s        4.49 s

Per added word: **0.2 ns for us, 0.45 ns for gforth-fast.** The first one is free: the
processor does its addition in the same cycle as the one of the loop. Each later one
has to wait for the result of the one before it. Both keep the
top of the stack in a register, so `1+` is a register increment. gforth-fast pays a
dispatch for each word. We pay none. The first word in the body has one load, which sees that there is an item,
and the others have none (docs/Compiler.md, "Probes Left Out").

**A word that is called costs more.** The primitives that are too long to copy are
called, and so are your own words, but for the short ones: a word made of up to eight others,
with no `if` or loop in it, is compiled in place of the call (docs/Compiler.md, "Short Words
Compiled in Place"), and so is short code after a `does>`. With `BASICFORTH_OPTIMIZE=0` every word is called.
The same loop with one `1+` takes 1.03 s then, so the call and its return add about
0.8 ns to it. That is little for a word that does some work, and several times what
the `1+` itself costs.

## `begin`/`until` costs a little more

Same count, different loop structure:

    : b3 0 begin 1+ dup 1000000000 = until . ;
    dis b3

      45d3dd:  49 8b 07              mov    (%r15),%rax     \ 1+
      45d3e0:  49 83 c6 01           add    $0x1,%r14
      45d3e4:  49 83 ef 08           sub    $0x8,%r15       \ dup
      45d3e8:  4d 89 37              mov    %r14,(%r15)
      45d3eb:  49 81 fe 00 ca 9a 3b  cmp    $0x3b9aca00,%r14
      45d3f2:  4d 8b 37              mov    (%r15),%r14
      45d3f5:  4d 8d 7f 08           lea    0x8(%r15),%r15
      45d3f9:  0f 85 de ff ff ff     jne    0x45d3dd

No calls here either. The limit is inside the compare, and the `=` and the `until`
are one compare and one jump. The `dup` has no load of its own: the one in `1+` has seen
to it that there is an item. But the `dup` stores the counter in memory and the `until` loads
it back, and that takes 0.41 s, a fifth of a nanosecond a pass more than `do`/`loop`, which keeps
its counter off the data stack. Choose the loop that says what you mean.

## Constants, variables and values cost a push

A definition that names a constant, a variable, a `value` or a deferred word
does not call it. The number or the address is built into the instructions, a
value is one load, and a deferred word is a call through its cell
(docs/Compiler.md, "Words Compiled in Place").

Measured 2026-12-25, same laptop, 200×10^6 iterations, best of three. `base` is
the same loop with `i drop` as its body:

    base              ( : emp  0 do i drop loop ; )       0.08 s   0.4 ns
    read a value      ( : rval 0 do n drop loop ; )       0.08 s   0.4 ns
    read a variable   ( : rvar 0 do v @ drop loop ; )     0.08 s   0.4 ns
    write a value     ( : wval 0 do i to n loop ; )       0.04 s   0.2 ns
    write a variable  ( : wvar 0 do i v ! loop ; )        0.04 s   0.2 ns

The two reads compile to the same instructions with a different address in them, and so
do the two writes. A write takes `i` from the registers it is in, with no push, so it costs
less than the `i drop` (docs/Compiler.md, "The Index of a Loop"). With the number known as well a write is one instruction:

    : wval  7 to n ;      movq $7, <addr>
    : wvar  7 v ! ;       movq $7, <addr>

So choose between them by meaning and not by speed (`help defining-words`).

**Reached by its stub, a data word costs a little more than a call.** That is what
`execute` does, and a deferred word with a data word for its action. Measured
2026-12-23, same laptop, less the empty loop, where `nop` is an empty definition
and `x` holds the xt:

    nop, by execute          ( x @ execute )              1.3 ns
    a constant, variable, value or does> child
                             ( x @ execute drop )         1.5 ns
    a deferred word          ( x @ execute )              1.8 ns

**A store to a variable just after its stub has run can cost far more.** With
`BASICFORTH_OPTIMIZE=0` every reference runs the stub. The `i v !` loop then takes
2 ns a pass or 28, depending on where the variable lies: its body is behind its
stub, and when the two share a 64-byte cache line, the store lands next to code
that is about to run again. An x86-64 processor takes that for code changing itself
and empties its pipeline. A stub that does not run is not in the way.

## `<=` as a primitive, versus spelling it `> 0=`

The standard comparison set stops at `<` and `>`, so a Forth without `<=`
makes you write `> 0=`. That is correct, and it is also two words where the
processor already had the answer: the compare sets the flags, and `> 0=`
throws away the one it wanted, materializes a flag in memory, then loads it
back to invert it.

Measured 2026-12-25, same laptop, 200×10^6 iterations, best of four. Each body is
`five six <op> drop`, where `five` and `six` are values, so that the compiler
cannot work the answer out by itself. `base` is the same loop with `2drop` in
place of the comparison, so the last column is the comparison alone:

    base    ( five six 2drop )              0.123 s      --
    <=      ( five six <= drop )            0.205 s    0.4 ns
    > 0=    ( five six > 0= drop )          0.212 s    0.4 ns
    : le3 > 0= ;                            0.213 s    0.4 ns

**The primitive saves instructions and, on this processor, next to no time.** All of them
are copied in place, `le3` as well, which is a short word.

The primitive itself is free to provide. `forth_le` is `forth_less` with
one condition code changed — `setle` for `setl` on x86, `CSETM LE` for `LT` on
ARM64 — so `<=` costs exactly what `<` costs. Same for `>=`, `u<=`, `u>=`.

The tempting shortcut is worth naming so nobody re-derives it: `: <= 1+ < ;`
is **wrong**, because `1+` wraps when `n2` is the largest cell value. If you
are on a Forth without these words, `> 0=` is the correct slow spelling.

So write `<=` because it says what you mean. It is not a reason to rewrite
working code.

## Printing a number

Measured 2026-12-17. The loop prints 3,000,000 lines of text and a number,
with `buffered` on and the output sent to `/dev/null`, so the terminal is not
in the figure. Best of three, timed inside the session with `ms@`:

    : hi ." Hello World" ;
    : t  buffered 0 begin  hi space dup . cr  1+ dup 3000000 = until drop ;

                          whole line     of which `<# #s #>`
    laptop (Ryzen 9)         61 ns             28 ns
    Raspberry Pi 400        298 ns             93 ns

Turning the number into digits is still the largest single part, and it is
the reason `#` and `#S` are assembly primitives. Defined in Forth, one digit
was some 35 word calls, and the same line took 231 ns on the laptop and
826 ns on the Pi.

The whole run on the laptop, process start to exit, next to the same loop in
other languages with the same 8 KB of buffering:

    C, printf, 8 KB buffer             0.09 s
    BasicForth, buffered               0.21 s
    Python 3.10, 8 KB buffer           0.30 s

On a real terminal the three are much closer: the terminal takes most of
the time.

## Practical guidance

- **Use `do`/`loop` for counted loops.** It compiles with no calls and keeps the
  counter off the data stack.
- **In a hot body, a call is what costs.** Short primitives, constants, variables
  and values are compiled in place, and so is a word of your own made of up to eight of
  them. A longer one, or one with an `if` in it, that a hot loop runs
  10^9 times is a call and a return each time.
- **Measure before you tune.** `time` is built in:

        : bench 1000000000 0 do loop ;
        time bench           \ 0.203 s

  It leaves the stack as it found it, so a word that takes arguments works
  (`50000000 time spin`) and results still come back. Resolution is one
  millisecond, so run fast things in a loop.
- **Then read the code.** `require disasm.fs` and `dis <name>` shows what
  the compiler actually emitted, with every call and every copied primitive
  annotated by name. Timing tells you *that* something is slow; `dis` tells you *why*, and it is the
  same two-step you just watched on this page.

## Known limits, and what is planned

- **Nothing is removed between two copied primitives.** A push right after
  `drop` stores what the `drop` has just loaded.
- **A branch and a call make the compiler forget what is on the stack.** After either, the
  next word that works on the top item looks again whether it is there.
- **A colon word with control flow, a local or a string in it is always called,** however
  short it is.
- **`i` is pushed on the data stack like any other item** in front of a word that does not take it
  from its registers, such as `drop`, also when that word takes it right off again.

These are open items in docs/TODO.md ("Performance / Optimizer"), and
docs/Engine_Plan.md gives their order.

## Reproducing this

The benchmark is five lines. With the binary built:

    \ bench.fs
    : b1 1000000000 0 do loop ;                    \ empty counted loop
    : b2 0 1000000000 0 do 1+ loop drop ;          \ one body word
    : b3 0 begin 1+ dup 1000000000 = until drop ;  \ the other loop shape
    time b1  time b2  time b3
    bye

For the body-word scaling table, add `1+ 1-` pairs to `b2`'s body. For the
disassembly, `require disasm.fs` first, then `dis b1` and friends.

Numbers are **x86-64 only**. ARM64 figures wait on real hardware: the
cross-build runs under qemu user-mode emulation on this laptop, which
measures qemu's translation cost, not the board's.

## See Also

- docs/Disassembler.md — how `dis` decodes and annotates machine code.
- docs/Core_Primitives.md — the data stack these costs come from.
- docs/Conditionals.md — how `do`/`loop` and `begin`/`until` are compiled.
- `help tools` — the reference entries for `time`, `dis`, and `see`.
- docs/TODO.md, "Performance / Optimizer" — the open optimizer work.
- `help defining-words` — `value` vs `variable` semantics, and when only a
  variable will do (anything that needs an address).
