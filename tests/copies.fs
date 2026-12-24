\ BasicForth copies.fs -- do MOVE, CMOVE, CMOVE> and FILL do what a byte loop does?
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Loaded by tests/test_integration.sh ("Copying Bytes").
\
\ The four are primitives, and may handle many bytes at a time. Here each is held
\ against its meaning spelled out in Forth, one byte to a pass. The two get buffers
\ with the same bytes in them, and the whole of both has to be the same afterwards,
\ so a byte changed outside the region counts too.

\ --- what they mean ---
: ref-cmove  ( a1 a2 u -- )
    dup 0 > if 0 do over i + c@ over i + c! loop 2drop else drop 2drop then ;
: ref-cmove> ( a1 a2 u -- )
    begin dup 0 > while 1- >r over r@ + c@ over r@ + c! r> repeat drop 2drop ;
\ by way of a buffer of its own, so that no overlap can matter
create scratch 400 allot
: ref-move   ( a1 a2 u -- )
    >r swap scratch r@ ref-cmove  scratch swap r> ref-cmove ;
: ref-fill   ( a u char -- )
    -rot begin dup 0 > while >r 2dup c! 1+ r> 1- repeat drop 2drop ;

\ --- the two buffers ---
600 constant size
create got size allot   create want size allot
variable state#
: noise ( -- c )  state# @ 1103515245 * 12345 + $7FFFFFFF and dup state# !  16 rshift 255 and ;
: fresh ( -- )  size 0 do  noise dup got i + c!  want i + c!  loop ;
: same? ( -- f )  true  size 0 do  got i + c@ want i + c@ = and  loop ;

\ --- what is tried ---
create lengths  $8000000000000000 , -4096 , -8 , -1 ,
0 , 1 , 2 , 3 , 4 , 5 , 6 , 7 , 8 , 9 , 10 , 11 , 12 , 13 , 14 , 15 , 16 , 17 , 18 ,
23 , 24 , 25 , 31 , 32 , 33 , 63 , 64 , 65 , 100 , 255 , 256 , 257 , 300 ,
here lengths - 8 / constant #lengths
create offsets  \ of the destination from the source
0 , 1 , 2 , 3 , 4 , 5 , 6 , 7 , 8 , 9 , 10 , 15 , 16 , 17 , 31 , 32 , 99 , 100 , 120 ,
-1 , -2 , -3 , -4 , -5 , -6 , -7 , -8 , -9 , -10 , -15 , -16 , -17 , -31 , -32 , -99 , -100 , -120 ,
here offsets - 8 / constant #offsets
create values  0 , 65 , 255 , $1FF , -1 , $1234567800 ,
here values - 8 / constant #values

variable wrong   variable tried   variable u   variable off   variable from
variable prim   variable ref
\ Something under the operands has to be there afterwards, and nothing on it.
: run ( xt -- )  >r 77 r> execute  depth 1 = swap 77 = and 0= if 1 wrong +! then ;
: judge ( -- )
    1 tried +!  same? if exit then
    1 wrong +!  wrong @ 4 < if
        ."  [u=" u @ . ." offset=" off @ . ." from=" from @ . ." ]" then ;
: operands ( buf -- a1 a2 u )  from @ + dup off @ + u @ ;
: try-prim ( -- )  got operands prim @ execute ;
: try-ref ( -- )  want operands ref @ execute ;
: copies ( c-addr u prim ref -- )       \ a word that copies, over every length and offset
    ref ! prim !  2>r  0 wrong !  0 tried !
    #lengths 0 do  i cells lengths + @ u !
        #offsets 0 do  i cells offsets + @ off !
            j i + 7 and 130 + from !
            fresh  ['] try-prim run  ['] try-ref run  judge
        loop
    loop  2r> type ." : " wrong @ . ." wrong of " tried @ . cr ;
: fill-prim ( -- )  got from @ + u @ off @ prim @ execute ;
: fill-ref ( -- )  want from @ + u @ off @ ref @ execute ;
: fills ( c-addr u prim ref -- )        \ here OFF is the character
    ref ! prim !  2>r  0 wrong !  0 tried !
    #lengths 0 do  i cells lengths + @ u !
        #values 0 do  i cells values + @ off !
            9 0 do  130 i + from !
                fresh  ['] fill-prim run  ['] fill-ref run  judge
            loop
        loop
    loop  2r> type ." : " wrong @ . ." wrong of " tried @ . cr ;

s" move"   ' move   ' ref-move   copies
s" cmove"  ' cmove  ' ref-cmove  copies
s" cmove>" ' cmove> ' ref-cmove> copies
s" fill"   ' fill   ' ref-fill   fills
