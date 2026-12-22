\ BasicForth waiting.fs -- does an operand known at compile time change a result?
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Loaded by tests/test_integration.sh ("Waiting Constants: Results").
\
\ With the optimizations on, a number or an address waits to be compiled, so that
\ the next word can use it (docs/Compiler.md, "Waiting Items"). Every word that
\ does is compiled here three ways, over values from the ends of every range:
\
\   op        the word alone: both operands come from the stack
\   b op      one operand is known: the word becomes instructions that hold it
\   a b op    both are known: a pure word is worked out while compiling
\
\ and all three have to leave the same stack, or the same bytes in memory. The
\ first is the plain call to the primitive, which is the word's meaning. Nothing
\ here says which was compiled, so it prints the same with the switch off.

\ --- the definitions being compared, built as text ---
create txt 256 allot   variable txt#
: t0  ( -- )  0 txt# ! ;
: t+  ( c-addr u -- )  txt txt# @ + swap  dup txt# +!  cmove ;
: hex$ ( u -- c-addr u )  base @ >r hex  0 <# #s #>  r> base ! ;
: n+  ( n -- )  s"  $" t+  hex$ t+  s"  " t+ ;
create mark-1 2 cells allot   create mark-2 2 cells allot
: mark ( a -- )  here over !  (latest@) swap cell+ ! ;
: rewind ( a -- )  dup @ swap cell+ @ (restore-dict) ;
: xt  ( -- xt )  txt txt# @ evaluate ;
create op$ 32 allot   variable op#
: op!  ( c-addr u -- )  dup op# !  op$ swap cmove ;
: op+  op$ op# @ t+ ;

\ --- running one, and keeping the stack it leaves ---
variable base-depth   variable into
: grab ( ... a -- )        \ a: the count, then the items, top first
    into !  depth base-depth @ -  dup into @ !
    begin dup 0 > while  swap  into @ cell+ into !  into @ !  1- repeat drop ;
create want 16 cells allot   create got 16 cells allot
: same? ( -- f )  want @ got @ = 0= if false exit then
    true want @ 1+ 0 ?do  i cells want + @  i cells got + @ = and  loop ;
variable wrong   variable tried   variable a   variable b
: ok? ( -- )
    1 tried +!  same? if exit then
    1 wrong +!  wrong @ 4 < if
        ."  [" op$ op# @ type ."  a=" a @ . ." b=" b @ . ." want " want cell+ @ .
        ." got " got cell+ @ . ." ]" then ;

create vals
0 , 1 , -1 , 2 , 3 , 7 , -8 , 31 , 32 , 63 , 64 , 65 , 127 , 128 , -128 , -129 , 255 ,
4095 , 4096 , -4095 , -4096 , 4097 , $FFF000 , $1000000 , $FFFF , $10000 , $7FFFFFFF ,
$80000000 , -$80000000 , -$80000001 , $FFFFFFFF , $0FF0 , $5555555555555555 ,
$7FFFFFFFFFFFFFFF , $8000000000000000 , $8000000000000001 , $FFFFFFFF00000000 ,
here vals - 8 / constant #vals
: val ( i -- n ) cells vals + @ ;
: report ( -- ) op$ op# @ type ." : " wrong @ . ." wrong of " tried @ . cr ;
: begin-op ( c-addr u -- ) op!  0 wrong !  0 tried ! ;

variable plain   variable known
: word{ ( -- )  t0 s" :noname " t+ ;
: }word ( -- xt )  op+ s"  ;" t+ xt ;
: ab ( -- a b )  a @ b @ ;
: two ( c-addr u -- )      \ a word that takes two operands
    begin-op  mark-1 mark  word{ }word plain !   depth base-depth !
    #vals 0 do  i val b !
        mark-2 mark  word{ b @ n+ }word known !
        #vals 0 do  i val a !
            ab plain @ execute want grab
            a @ known @ execute got grab  ok?
            word{ a @ n+ b @ n+ }word execute got grab  ok?
        loop  mark-2 rewind
    loop  mark-1 rewind  report ;
: one ( c-addr u -- )      \ a word that takes one
    begin-op  mark-1 mark  word{ }word plain !   depth base-depth !
    #vals 0 do  i val a !
        a @ plain @ execute want grab
        word{ a @ n+ }word execute got grab  ok?
    loop  mark-1 rewind  report ;

\ --- memory: the bytes around the address have to come out the same ---
\ Every offset in a cell, so that most of the addresses are not aligned. The
\ address is a number here.
create mem 32 allot   create mem-want 32 allot
: fresh ( -- )  32 0 do  i 37 * 129 + mem i + c!  loop ;
: mem>want ( -- )  mem mem-want 32 cmove ;
: mem-ok? ( -- )
    1 tried +!  true 32 0 do  mem i + c@ mem-want i + c@ = and  loop
    if exit then  1 wrong +!  wrong @ 4 < if ."  [a=" a @ . ." b=" b @ . ." ]" then ;
: fetches ( c-addr u -- )
    begin-op  mark-1 mark  word{ }word plain !   depth base-depth !  fresh
    24 0 do  mem i + a !
        a @ plain @ execute want grab
        word{ a @ n+ }word execute got grab  ok?
    loop  mark-1 rewind  report ;
: stores ( c-addr u -- )
    begin-op  mark-1 mark  word{ }word plain !   depth base-depth !
    9 0 do  mem 8 + i + b !
        mark-2 mark  word{ b @ n+ }word known !
        #vals 0 do  i val a !
            fresh ab plain @ execute mem>want
            fresh a @ known @ execute mem-ok?
            fresh word{ a @ n+ b @ n+ }word execute mem-ok?
        loop  mark-2 rewind
    loop  mark-1 rewind
    depth base-depth @ <> if ." stack moved " then  report ;

\ --- a name in place of the number ---
variable v   0 value u   variable w
: body{ ( -- )  t0 s" :noname " t+ ;
: }body ( c-addr u -- )  t+ s"  ;" t+ xt known ! ;
: names ( -- )
    s" named" begin-op  mark-1 mark  depth base-depth !
    #vals 0 do  i val a !
        a @ a @ want grab
        body{ a @ n+ s" v ! v @ to u u w ! 1 w +! w @ 1- v @ u over <> if drop 0 then" }body
        known @ execute got grab  ok?
        a @ want grab
        body{ s" v ! 3 v +! v @ to u u 3 -" }body  a @ known @ execute got grab  ok?
        body{ a @ n+ s" to u u" }body  known @ execute got grab  ok?
        body{ a @ n+ s" v ! v @" }body  known @ execute got grab  ok?
        a @ 17 + want grab
        body{ a @ n+ s" v +! v @" }body  17 v !  known @ execute got grab  ok?
    loop  mark-1 rewind  report ;

\ --- pick, at every depth it can reach here ---
: picks ( -- )
    s" pick" begin-op  mark-1 mark  word{ }word plain !
    100 101 102 103 104 105 106 107 108 109 110 111 112 113 114 115 116 117 118
    depth base-depth !
    19 0 do  i a !
        a @ plain @ execute want grab
        word{ a @ n+ }word execute got grab  ok?
    loop  19 0 do drop loop  mark-1 rewind  report ;
