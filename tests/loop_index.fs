\ BasicForth loop_index.fs -- does the next word change what `i` is?
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Loaded by tests/test_integration.sh ("Waiting Index"), after waiting.fs,
\ which has the words that build definitions as text and compare what they leave.
\
\ With the optimizations on, `i` waits to be compiled, so that the next word can take
\ it from the registers it is in (docs/Compiler.md, "The Index of a Loop"). `[ ]` has
\ everything that waits written out. So each phrase is compiled twice, with `i` and with
\ `i [ ]` where it says ~, and run at the same index with the same items on the stack.
\ Both have to leave the same stack, and the same bytes in memory. It prints the same
\ with the switch off.

defer d                     \ for a phrase to set
variable plainly
: i+ ( -- )  s" i " t+  plainly @ if s" [ ] " t+ then ;
: spell ( c-addr u -- )     \ the phrase, with `i` in place of every ~
    over + swap ?do  i c@ [char] ~ = if i+ else i 1 t+ then  loop ;
: phrase ( c-addr u f -- xt )   \ ( ... index -- ... ) one pass of a loop
    plainly !  t0 s" :noname dup 1+ swap do " t+  spell  s"  loop ;" t+  xt ;
: both ( c-addr u -- )      \ xts in KNOWN and PLAIN
    begin-op  mark-1 mark
    op$ op# @ true phrase plain !  op$ op# @ false phrase known !  depth base-depth ! ;

\ Every index and every item under it.
: at-index ( c-addr u -- )
    both
    #vals 0 do  i val b !  #vals 0 do  i val a !
        11 ab plain @ execute want grab
        11 ab known @ execute got grab  ok?
    loop loop  mark-1 rewind  report ;

\ The index is an address, of every offset in a cell.
: at-address ( c-addr u -- )
    both
    9 0 do  mem 8 + i + b !  #vals 0 do  i val a !
        fresh 11 22 ab plain @ execute want grab mem>want
        fresh 11 22 ab known @ execute got grab  ok?  mem-ok?
    loop loop  mark-1 rewind  report ;

\ --- +LOOP by a known step ---
\ The indexes of the first passes, against those of the same loop with its step on the
\ stack.
variable seen#   create seen 12 cells allot   variable sum
: look ( n -- f )  sum @ 31 * + sum !  1 seen# +!  seen# @ 12 = ;
: stepper ( f -- xt )       \ ( limit start -- ) A is the step
    plainly !  t0 s" :noname do i look if leave then " t+  a @ n+
    plainly @ if s" [ ] " t+ then  s"  +loop ;" t+  xt ;
create ends  0 , 1 , -1 , 7 , 8 , 100 , -100 , 4096 ,
$7FFFFFFFFFFFFFFF , $7FFFFFFFFFFFFFF8 , $8000000000000000 , $8000000000000008 ,
here ends - 8 / constant #ends
: end@ ( i -- n )  cells ends + @ ;
: walk ( limit start xt -- n )  0 seen# !  0 sum !  execute  sum @ seen# @ + ;
: steps ( -- )
    s" steps" begin-op  depth base-depth !
    #vals 0 do  i val a !
        mark-1 mark  true stepper plain !  false stepper known !
        #ends 0 do  i end@ b !  #ends 0 do
            b @ i end@ plain @ walk want grab
            b @ i end@ known @ walk got grab  ok?
        loop loop  mark-1 rewind
    loop  report ;
