# Loops

Repetition comes in two flavors: **indefinite** loops (`begin …`) that run until
a condition says stop, and **counted** loops (`do …`) that run over a range. All
of these are **compile-only** structure words — use them inside a `:` definition.
Examples wrap each in a short word you then run.

At a glance:

    begin ... until          ( flag at until )   repeat until true
    begin ... again          ( -- )              loop forever (exit leaves)
    begin ... while ... repeat                   test in the middle
    do ... loop              ( limit start -- )  count start..limit-1
    ?do ... loop             ( limit start -- )  same, zero-trip when equal
    do ... n +loop           ( n -- at +loop )   step by n (can be negative)
    i                        ( -- n )            innermost loop index
    j                        ( -- n )            next outer loop index
    leave                    ( -- )              exit the innermost counted loop
    unloop                   ( -- )              before exit, counted loops only
    recurse                  ( -- )              call the current word itself

## begin … until ( -- ) ( flag consumed at until )
Run the body, then test: repeat while the flag at `until` is false, stop when it
is true. The body always runs at least once.

    : countdown  5 begin dup . 1- dup 0= until drop ;
    countdown         \ 5 4 3 2 1

## begin … again ( -- )
An unconditional (infinite) loop. Leave it with `exit` (or `leave` if it is also
inside a `do … loop`).

    : countup  0 begin 1+ dup . dup 3 > if exit then again ;
    countup           \ 1 2 3 4

**Ctrl-C** stops a loop that has no way out, and any other program, and brings
back the prompt with your definitions intact. See `help catch` for a program
that wants to notice it.

## begin … while … repeat ( -- ) ( flag consumed at while )
Test in the *middle*: `while` checks a flag and, if false, jumps past `repeat`.
The body between `while` and `repeat` may run zero times.

    : whilecd  5 begin dup 0> while dup . 1- repeat drop ;
    whilecd           \ 5 4 3 2 1

A loop can have more than one `while`. `repeat` is where the last of them jumps
to. Each one before it needs a `then` of its own after the loop, or an
`else … then` to tell the ways out apart:

    : seek  begin dup 9 < while dup 5 <> while 1+ repeat
            ." found " else ." passed " then . ;
    2 seek            \ found 5
    7 seek            \ passed 9

`until` or `again` can close such a loop too. Then every `while` needs a `then`:

    : halve  begin dup 1 and 0= while 2/ dup 4 = until drop ." four" else . then ;
    40 halve          \ 5
    32 halve          \ four

## do … loop ( limit start -- )
Counted loop from `start` up to but not including `limit`, stepping by one. The
current index is `i`.

    : five  5 0 do i . loop ;
    five              \ 0 1 2 3 4

## ?do … loop ( limit start -- )
Runs the body zero times when `start` equals `limit`.

    : maybe  0 0 ?do i . loop ;
    maybe             \ (nothing)

In BasicForth `do` compiles the same entry check, so the two behave
identically here — but that is an implementation detail. In standard Forth a
plain `do` with equal bounds wraps around and runs billions of times, so use
`?do` whenever the count can be zero (`n 0 ?do`): it documents the intent and
keeps the code portable. Neither word protects a limit *below* the start
(`0 3 ?do` still wraps) — `?do` checks equality only.

## +loop ( n -- )
End a counted loop adding `n` to the index each pass (instead of 1). Use it to
step by more than one, or downward with a negative `n`.

    : evens  10 0 do i . 2 +loop ;
    evens             \ 0 2 4 6 8

## i ( -- n )
The index of the innermost counted loop. It is not on the return stack, so `i` works between a
`>r` and its `r>` too.

    : five  5 0 do i . loop ;   five    \ 0 1 2 3 4

## j ( -- n )
The index of the *next outer* counted loop, when loops are nested. That one is on
the return stack, so do not use `j` between a `>r` and its `r>`.

    : grid  2 0 do  2 0 do  j i + .  loop loop ;
    grid              \ 0 1 1 2

## leave ( -- )
Exit the innermost enclosing *counted* loop immediately and carry on after it.
`leave` cleans up after itself, as `loop` does — never write `unloop` before it.

    : upto3  10 0 do i . i 3 = if leave then loop ;
    upto3             \ 0 1 2 3

It is counted-loop-only: inside a plain `begin` loop it is a compile error
(`mismatched control flow: leave`). Inside a `begin` loop that sits within a `do`
loop it compiles and ends the **`do`** loop, abandoning the rest of the
`begin` body — to leave just the inner loop, use its own exit test.

A loop can have up to 32, counting those in the loops around it. One more is a
compile error: `too many pending (limit 32): leave`.

## unloop ( -- )
Counted loops only, and only before `exit`. `do`/`?do` save the index of the loop
around them on the return stack. `loop` and `leave` put it back themselves, but
`exit` returns from the whole word and bypasses them — so it has to be put back
first, with one `unloop` per enclosing counted loop.

    : find3  10 0 do i 3 = if unloop exit then i . loop ;
    find3             \ 0 1 2

So `leave` never takes an `unloop`, and neither does an `exit` from a `begin`
loop — those keep nothing on the return stack. What counts is the *enclosing*
counted loops, not the loop you stand in: an `exit` from a `begin` loop nested
inside a `do` loop still needs one.

A missing `unloop` — or one that is not needed — corrupts the return stack.
The word then returns to the wrong place, usually an `invalid memory address`.
Nothing else does what `unloop` does. Taking the saved index off with `r>` loses it
for the loop around, and how many `r>` that would take is not the same on every
machine.

## recurse ( -- )
Call the current definition from within itself — the iterative alternative for
problems that divide naturally.

    : fact  dup 1 > if dup 1- recurse * then ;
    5 fact .          \ 120

A `recurse` that is the last thing the word does uses no return stack (see
`help return-stack`).

## See Also

- `help conditionals` — `if`/`else`/`then` and `case`, often used inside loops.
- `help return-stack` — `>r`/`r>` inside loops, and what a loop keeps there.
