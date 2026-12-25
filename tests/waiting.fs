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
\             (and again where the compiler knows that the other is there)
\   a b op    both are known: a pure word is worked out while compiling
\
\ and all three have to leave the same stack, or the same bytes in memory. The
\ first is a call to the primitive or a copy of it, and the last part of the file
\ compares that with the primitive itself. Nothing before COPIED? says which was
\ compiled, so it prints the same with the switch off.

\ --- the definitions being compared, built as text ---
create txt 256 allot   variable txt#
: t0  ( -- )  0 txt# ! ;
: t+  ( c-addr u -- )  txt txt# @ + swap  dup txt# +!  cmove ;
: hex$ ( u -- c-addr u )  base @ >r hex  0 <# #s #>  r> base ! ;
: n+  ( n -- )  s"  $" t+  hex$ t+  s"  " t+ ;
create mark-1 (dict-record) allot   create mark-2 (dict-record) allot
: mark ( a -- )  (dict-save) ;
: rewind ( a -- )  (dict-restore) ;
: xt  ( -- xt )  txt txt# @ evaluate ;
create op$ 128 allot   variable op#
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

variable plain   variable known   variable unprobed
: word{ ( -- )  t0 s" :noname " t+ ;
: }word ( -- xt )  op+ s"  ;" t+ xt ;
: ab ( -- a b )  a @ b @ ;
: two ( c-addr u -- )      \ a word that takes two operands
    begin-op  mark-1 mark  word{ }word plain !   depth base-depth !
    #vals 0 do  i val b !
        mark-2 mark  word{ b @ n+ }word known !
        word{ s" dup drop " t+ b @ n+ }word unprobed !
        #vals 0 do  i val a !
            ab plain @ execute want grab
            a @ known @ execute got grab  ok?
            a @ unprobed @ execute got grab  ok?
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

\ --- a comparison in front of a branch ---
\ With IF, WHILE or UNTIL right behind it a comparison leaves no flag: the two
\ become one compare and jump. Each word below asks the same question in one of
\ the three ways, with both operands on the stack, one known, and both known.
\ What it has to answer is the flag that the word alone leaves. (An UNTIL whose
\ comparison is false goes round once more, and finds MISSED set.)
variable missed   3 cells constant /ways   create ways /ways allot
: }if    ( -- xt )  op+ s"  if true else false then ;" t+ xt ;
: until{ ( -- )  t0 s" :noname 0 missed ! begin missed @ if false exit then 1 missed ! " t+ ;
: }until ( -- xt )  op+ s"  until true ;" t+ xt ;
: while{ ( -- )  t0 s" :noname begin " t+ ;
: }while ( -- xt )  op+ s"  while true exit repeat false ;" t+ xt ;
defer operands
: 3ways  ( a -- )          \ compile the three words, and keep their xts at a
    >r  word{ operands }if r@ !  while{ operands }while r@ cell+ !
    until{ operands }until r> 2 cells + ! ;
create on-stack /ways allot   create one-known /ways allot   create all-known /ways allot
: none ;   : b-known b @ n+ ;   : ab-known a @ n+ b @ n+ ;   : a-known a @ n+ ;
variable putter
: ask ( xt a -- )          \ xt puts the operands on the stack for each of them
    swap putter !  /ways over + swap do
        putter @ execute i @ execute got grab ok?  8 +loop ;
: a-only a @ ;
: branches ( c-addr u -- ) \ a comparison of two operands
    begin-op  mark-1 mark  word{ }word plain !  ['] none is operands on-stack 3ways
    depth base-depth !
    #vals 0 do  i val b !
        mark-2 mark  ['] b-known is operands one-known 3ways
        #vals 0 do  i val a !
            ab plain @ execute want grab
            ['] ab on-stack ask  ['] a-only one-known ask
        loop
        \ both known: enough to do for a few, since the flag is worked out first
        b @ 4 + a !  ['] ab-known is operands all-known 3ways
        ab plain @ execute want grab  ['] none all-known ask
        mark-2 rewind
    loop  mark-1 rewind  report ;
: zero-branches ( c-addr u -- )   \ one of the zero tests
    begin-op  mark-1 mark  word{ }word plain !  ['] none is operands on-stack 3ways
    depth base-depth !
    #vals 0 do  i val a !
        a @ plain @ execute want grab  ['] a-only on-stack ask
        mark-2 mark  ['] a-known is operands all-known 3ways
        ['] none all-known ask  mark-2 rewind
    loop  mark-1 rewind  report ;

\ --- a primitive copied in place ---
\ A reference to a short primitive compiles as the primitive's own instructions
\ (docs/Compiler.md, "Primitives Copied in Place"). Each is compiled here alone, first, last
\ and between two calls, and every one has to leave what the primitive itself
\ leaves when it is reached by its xt. So does one behind words that show the compiler
\ that the items are there, where the copy has no probe ("Probes Left Out"). That goes for the items further down too:
\ there are always four, so ROT and 2! have enough.
5 cells constant /spots   create spots /spots allot   : call-me ;
: spot  ( i -- )  >r xt r> cells spots + ! ;
: 5spots ( -- )
    word{ }word spots !
    word{ s" call-me " t+ op+ s"  ; " t+ 1 spot
    word{ op+ s"  call-me ; " t+ 2 spot
    word{ s" call-me " t+ op+ s"  call-me ; " t+ 3 spot
    word{ s" rot rot rot " t+ op+ s"  ; " t+ 4 spot ;
: prim! ( -- )  op$ op# @ find drop plain ! ;
: begin-copies ( c-addr u -- )
    begin-op  prim!  mark-1 mark  5spots  depth base-depth ! ;
: copies ( c-addr u -- )   \ a word that only works on the stack
    begin-copies
    #vals 0 do  i val b !  #vals 0 do  i val a !
        11 22 ab plain @ execute want grab
        /spots 0 do  11 22 ab spots i + @ execute got grab ok?  8 +loop
    loop loop  mark-1 rewind  report ;
: fetch-copies ( c-addr u -- )
    begin-copies  fresh
    17 0 do  mem i + a !
        11 22 a @ plain @ execute want grab
        /spots 0 do  11 22 a @ spots i + @ execute got grab ok?  8 +loop
    loop  mark-1 rewind  report ;
: store-copies ( c-addr u -- )
    begin-copies
    9 0 do  mem 8 + i + b !  #vals 0 do  i val a !
        fresh 11 22 ab plain @ execute want grab mem>want
        /spots 0 do
            fresh 11 22 ab spots i + @ execute got grab  ok?  mem-ok?
        8 +loop
    loop loop  mark-1 rewind  report ;
: pick-copies ( -- )
    s" pick" begin-copies
    8 0 do  i a !
        11 22 33 44 55 66 77 88 a @ plain @ execute want grab
        /spots 0 do  11 22 33 44 55 66 77 88 a @ spots i + @ execute got grab ok?  8 +loop
    loop  mark-1 rewind  report ;

\ --- primitives that are short in Forth ---
\ Each has to do what its Forth definition does: reached by its xt, copied, with its
\ operands known, and U> in front of a branch as well.
: ref-cells 8 * ;   : ref-cell+ 8 + ;   : ref-2* 1 lshift ;   : ref-u> swap u< ;
variable ref
: begin-like ( c-addr u xt -- )
    ref !  begin-op  prim!  mark-1 mark  word{ }word known !  depth base-depth ! ;
: like-one ( c-addr u xt -- )
    begin-like  #vals 0 do  i val a !
        11 a @ ref @ execute want grab
        11 a @ plain @ execute got grab ok?
        11 a @ known @ execute got grab ok?
        mark-2 mark  word{ a @ n+ }word  11 swap execute got grab ok?  mark-2 rewind
    loop  mark-1 rewind  report ;
: like-two ( c-addr u xt -- )
    begin-like  ['] none is operands on-stack 3ways
    #vals 0 do  i val b !
        mark-2 mark  word{ b @ n+ }word unprobed !
        ['] b-known is operands one-known 3ways
        #vals 0 do  i val a !
            11 ab ref @ execute want grab
            11 ab plain @ execute got grab ok?
            11 ab known @ execute got grab ok?
            11 a @ unprobed @ execute got grab ok?
            word{ a @ n+ b @ n+ }word  11 swap execute got grab ok?
            ab ref @ execute want grab
            ['] ab on-stack ask  ['] a-only one-known ask
            ['] ab-known is operands all-known 3ways  ['] none all-known ask
        loop  mark-2 rewind
    loop  mark-1 rewind  report ;

\ --- and what was compiled ---
\ Is the code of `: t dup ;` the primitive's own? HEAD is the size of what comes
\ before it, the prolog on ARM64, and TAIL of what comes after, the return.
: t-empty ;
(code-here) ' t-empty - constant empty#   empty# 1 <> 4 and constant head
: copied? ( c-addr u -- )  \ prints the word, and how many bytes were copied
    begin-op  prim!  mark-1 mark  word{ }word  (code-here) over - empty# -   ( xt u )
    op$ op# @ type ." :" dup .
    >r head +  r@ plain @ r>  compare 0= if ." same" else ." DIFFERS" then cr
    mark-1 rewind ;
