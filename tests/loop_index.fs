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
\
\ The item that waits has a scale and an offset too, so a phrase goes on behind the ~ with
\ words that change those, `~ cells arr +`, and in the other word they work on the stack.

defer d                     \ for a phrase to set
variable plainly   variable off
: i+ ( -- )  s" i " t+  plainly @ if s" [ ] " t+ then ;
: spell ( c-addr u -- )     \ the phrase, with `i` for every ~, and OFF for every %
    over + swap ?do  i c@ case
        [char] ~ of i+ endof  [char] % of off @ n+ endof  i 1 t+
    endcase loop ;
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

\ The index counts cells, or 2 or 4 bytes, or bytes, from the middle of MEM. BUF is the same
\ out of reach of the code, and MIDDLE a number.
100 allocate drop constant buf   mem 16 + constant middle   variable in-buf
: >buf ( -- )  in-buf @ if mem buf 32 cmove then ;
: buf> ( -- )  in-buf @ if buf mem 32 cmove then ;
: run-at ( a -- )  >r  fresh >buf  11 22 ab r> @ execute  buf> ;
: slots ( c-addr u -- )
    both
    3 0 do  i 2 - b !  #vals 0 do  i val a !
        plain run-at want grab mem>want  known run-at got grab  ok?  mem-ok?
    loop loop  mark-1 rewind  report ;
: at-slot ( c-addr u -- )  0 in-buf !  slots ;
: at-buf  ( c-addr u -- )  1 in-buf !  slots ;

\ Each index with the offset that takes it, times the scale, to an address in MEM. So the
\ offsets go from a few bytes, of either sign, to the whole width of a cell.
create far-off  0 , 1 , -1 , 1000 , -4096 , $10000000 , -$10000000 , 5000000000 , -5000000000 ,
$1000000000000000 , $7FFFFFFFFFFFFFFF ,
here far-off - 8 / constant #far-off
create nearby  0 , 1 , 3 , -3 , 15 , 16 , 17 , 32 , -31 , -32 , -33 , 127 , 128 , -128 , -129 , 255 , 256 , 257 , -255 ,
-256 , -257 , 511 , 512 , 4094 , 4095 , 4096 , 4097 , -4095 , -4096 , 8190 , 16380 , 32760 , 32768 , -5000 , 70000 , 16777216 ,
$7FFFFFF6 , $7FFFFFFF , -$7FFFFFFF , -$80000001 ,
here nearby - 8 / constant #nearby
variable by
: aim ( index -- )          \ at each of a few addresses with it
    b !  9 0 do
        mark-2 mark  mem 8 + i +  b @ by @ * -  off !
        op$ op# @ true phrase plain !  op$ op# @ false phrase known !
        3 0 do  i 7 * val a !
            fresh 11 22 ab plain @ execute want grab mem>want
            fresh 11 22 ab known @ execute got grab  ok?  mem-ok?
        loop  mark-2 rewind
    i if 7 else 1 then +loop ;
: at-offset ( c-addr u scale -- )
    by !  begin-op  mark-1 mark  depth base-depth !
    #far-off 0 do  i cells far-off + @ aim  loop
    #nearby 0 do  mem 8 + by @ /  i cells nearby + @ -  aim  loop
    mark-1 rewind  report ;
: at-offset1 1 at-offset ;   : at-offset2 2 at-offset ;
: at-offset4 4 at-offset ;   : at-offset8 8 at-offset ;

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
