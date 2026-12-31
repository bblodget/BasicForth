# Optimizing — How the Compiler Thinks

`tutorial Machine-Code` shows what your words compile to. This lesson is about
*why* it comes out that way: what the compiler does between the word you type
and the instruction it writes, and what that means for the way you write Forth.

You need no assembly to follow along. Mostly you will look at how *long* a
listing is, and what is not in it. The listings differ between x86-64 and ARM64,
and your addresses and times will be your own. The ideas are the same.

This is a *lesson*: short steps, one idea each. Type `next` to continue,
`back` to re-read, and `end-tutorial` to stop (your definitions stay).

Type `next` to begin.

## Load the tool

`dis` shows the machine code of a word. It is in a library:

    require disasm.fs

It needs the system's `objdump`, and says so if that is missing. `next`.

## The compiler waits

    : seven  3 4 + ;
    dis seven

There is normally no 3, no 4 and no addition: only a 7. When the compiler read
the `3` it wrote nothing down. It made a note, *there is a 3 on the stack*, and
waited. The same for the `4`. Then came `+`, with both numbers known, so it did
the sum itself.

Now give it only one number:

    : plus7  3 4 + + ;
    dis plus7

The other number comes from whoever calls `plus7`, so there has to be an
addition. The 7 is inside that instruction. This waiting is
behind nearly everything in this lesson. `next`.

## Stack words cost nothing

If the compiler only keeps notes about the stack, what is a `swap`?

    : nothing  swap swap ;
    dis nothing

It is a change to the notes. Two swaps put them back as they were, so no number
moves. Besides the return, one instruction is normally left that does something: it
reads the second item and throws it away. That is the check that two items are there, and
it is why `nothing` on an empty stack still says `stack underflow`.
(The `nop`s on ARM64 are room for a return address that this word has no
need to save.) `next`.

## Follow the notes

    : puzzle ( a b -- n )  over + swap - ;
    10 3 puzzle .
    dis puzzle

`3`. Here is what the compiler has in its notes after each word:

    \ start    a   b
    \ over     a   b   a        nothing written
    \ +        a   b+a          an addition
    \ swap     b+a   a          nothing written
    \ -        b+a-a            a subtraction

Four words, and two of them do arithmetic: look for an `add` and a `sub`. What
else is there checks the stack and drops an item at the end. The compiler does
no algebra, so it does not see that the answer is always `b`. `next`.

## When the waiting ends

    : twice-dot  dup . . ;
    dis twice-dot

The `.` is a call to a word that is somewhere else. That word expects its
number in the proper place on the stack, and knows nothing about notes. So before a
call the compiler has to write everything out: here the `dup` becomes a real
copy in memory.

The same goes for an `if` and the start of a loop. Code can arrive there by more than
one road, and the stack has to look the same from each. The stretch between
two such places is called a **block**, and in a block the compiler can wait.
`next`.

## A test and its if

    : small? ( n -- )  10 < if ." small" else ." big" then cr ;
    5 small?
    50 small?
    dis small?

On its own `<` leaves a flag, true or false, and `if` takes it off again.
Here nobody else sees the flag, so it is never made. The compiler holds the
comparison back like any other note, and when `if` comes it writes one
compare and one jump. The 10 is inside the compare. `next`.

## Time a loop

Enough reading. Measure something:

    : timed ( xt -- )  ms@ >r  execute  ms@ r> -  . ." ms" cr ;
    : spin ( n -- sum )  0 swap 0 do  i +  loop ;
    : run1  100000000 spin drop ;
    ' run1 timed

That is a hundred million additions. Divide it out: 100 ms would be one
nanosecond for each time round.

    dis spin

Look for the jump that goes *back* to an earlier address. From there to
where it lands is the loop: about four instructions. The sum stays in a register
all the way round, and so does what `i` is made from. Normally the loop never
touches memory. `next`.

## Put a call in it

    : careful ( n -- n )  dup 0< if drop 0 then ;
    : spin2 ( n -- sum )  0 swap 0 do  i + careful  loop ;
    : run2  100000000 spin2 drop ;
    ' run1 timed
    ' run2 timed

The answer is the same, since the sum is never below zero. The time is normally
a few times as long. `careful` has an `if`, so it is a real call: every time
round there is a trip there and back, and a test.

It is also the end of a block, every time round. With more on the stack
than this loop has, all of it would be written to memory before each call.
A hundred million of anything adds up. In a loop that runs a hundred times
you would never notice. `next`.

## Put a short word in it

So should you avoid words of your own in a loop? No:

    : add-in ( sum n -- sum )  + ;
    : spin3 ( n -- sum )  0 swap 0 do  i add-in  loop ;
    : run3  100000000 spin3 drop ;
    ' run1 timed
    ' run3 timed

Normally those are about the same. `add-in` is short and has no `if` or loop, so the
compiler does not call it. It keeps a list of what such a word is made of, and goes
through that list as if you had typed it there. `dis spin3` has no
`add-in` in it.

Give small pieces good names. It costs nothing when they run. `next`.

## Names are free

Here is one sum written twice: the area of a picture with a border around it.

    : framed1 ( w h b -- n )  dup >r 2 * + swap r> 2 * + * ;
    : framed2 ( w h b -- n )  {: w h b :}  w b 2 * +  h b 2 * +  * ;
    10 20 1 framed1 .
    10 20 1 framed2 .

`264` both times. Now compare the sizes in the first line of each:

    dis framed1
    dis framed2

The one with names is normally no longer than the other. A local is one more
note about where a value is, so in a word that is a single block it needs no
place in memory. In a word with calls the locals do live in memory, on the return stack, and
reading one is a single load. Write whichever is easier to read. `next`.

## Data words of your own

    : array ( n -- )  create cells allot  does> swap cells + ;
    10 array scores
    : third ( -- n )  3 scores @ ;
    42 3 scores !
    third .
    dis third

`42`. When `third` runs there is a multiplication by the size of a cell to do, and an
addition, and a load. Only the load is normally left. The compiler knew the 3,
it knew where `scores` keeps its data, and the code after `does>` is a short
word like `add-in`. So it worked out the address, and `dis` writes it beside the
load: `scores + 24`.

A defining word can make your program nicer to read, and cost nothing. `next`.

## Switch it off

All of this can be turned off. In another terminal, start BasicForth like
this and type in `seven` and `spin` again:

    \ BASICFORTH_OPTIMIZE=0 basicforth

Now `seven` has the 3, the 4 and a call to `+`, and `spin` takes several times
as long. The answers are the same, and they have to be: BasicForth's own tests
compile thousands of random definitions both ways and compare what they do.

If a program of yours ever gives a different answer with the switch off, first look for
one that depends on how deep the return stack is. If it is not that, you have
found a bug in BasicForth, and we would like to hear of it. `next`.

## What to take away

- **Write it the clear way first.** Sums of numbers, stack words, small
  words and names are free or nearly so.
- **Look at the inner loop,** and only there. It is where the time goes.
- **In a hot loop, a call is what costs.** A short word without an `if` is not
  a call.
- **A few locals in a hot loop stay in registers.** With more than about four,
  some may be read from memory each time round.
- **Measure.** `timed` takes any word: `' myword timed`. Run it a few times,
  since the first number is not always the best one.

`next`.

## Where to go next

- `tutorial Machine-Code` reads the listings line by line.
- `tutorial Locals` is about writing with names.
- `help optimize` describes the switch.
- docs/Compiler.md is the whole story, for those who want to see how it is
  done. The notes in this lesson are its "waiting items".
- docs/Optimizing_BasicForth.md tells how it was built, step by step, with what
  each step gained and what did not work.

Type `end-tutorial` to leave. `timed` and everything else you defined is still here.
