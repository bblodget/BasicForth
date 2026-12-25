\ BasicForth — which words change the index of the loop they are called in?
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ The index of a counted loop is in two registers (docs/Conditionals.md), and every
\ word has to leave them as they were. Each line here is run in the inner one of two
\ loops, and after it `i`, `j` and the depth have to be what they were before. So has
\ the number of passes. tests/test_integration.sh pipes this in, in a directory that
\ it may write to; the last line of the output has the count.
\
\ `T: phrase | rest`   runs the phrase, with the rest of the line as the input it
\                      parses. It leaves the stack as it was.
\ `C: phrase | rest`   the same while a definition is open, for the words that compile.
\
\ The text is compiled by EVALUATE, but it is run from here: EVALUATE and the
\ interpreter save the registers themselves, and would hide a word that does not.

require ffi.fs
: noop ;
variable vi  variable vj  variable vd  variable ran  variable lost  variable total
create src 1000 allot  variable src#
create phr 300 allot   variable phr#
: +src ( c-addr u -- )  src src# @ + swap  dup src# +!  move ;
: ?lost ( flag -- )  if  1 lost +!  cr ." LOST: " phr phr# @ type cr  then ;
: before ( i j -- )  vj !  vi !  depth vd !  1 ran +! ;
: changed? ( i j -- flag )  vj @ <>  swap vi @ <> or  depth 1- vd @ <> or ;
: looped ( "phrase|" -- xt )
    [char] | parse  dup phr# !  phr swap move
    0 src# !
    s" :noname 902 900 do 75 72 do i j before " +src
    phr phr# @ +src
    s"  i j changed? if true ?lost leave then loop loop ;" +src
    src src# @ evaluate ;
: go ( xt -- )
    1 total +!  0 ran !  catch ?dup if ." threw " . true ?lost else ran @ 6 <> ?lost then ;
: T:  looped go  0 parse 2drop ;
0 value body
: C:  looped to body  0 src# !
    s" : host 0 if [ body go " +src  0 parse +src  s"  ] then ;" +src
    src src# @ evaluate ;

create buf 300 allot
variable v  5 value val  defer act  ' noop is act
: short 1+ 2* ;
: libc ( c-addr u -- fnptr )  s" libc.so.6" dlopen -rot dlsym ;
: nolib s" libnothere.so" dlopen ;
: boom 7 throw ;
: boom-in-loops 3 0 do 3 0 do i j + 2 = if 7 throw then loop loop ;
: leaver 50 40 do i 45 = if leave then loop ;
: exiter 50 40 do 9 0 do i 5 = if unloop unloop exit then loop loop ;
: deep dup 0> if 1- 3 0 do i drop loop recurse else drop then ;
: loc {: a b | c :} 4 0 do a b + i + to c loop c ;
: w1 s" out.fs" w/o create-file drop >r s" : zz 1 ;" r@ write-line drop
    s" : zz 2 ;" r@ write-line drop r> close-file drop ;
w1

\ --- numbers and output ---
T: -12345 . 77 u. 255 hex . decimal |
T: 1 2 3 .s 2drop drop |
T: -5 0 <# # #s #> type |
T: 65 emit cr space 3 spaces s" abc" type |
T: s" 123" number 2drop |
T: s" $7f" number 2drop |
T: s" zork" number 2drop drop |
T: 0 0 s" 987x" >number 2drop 2drop |
T: buf 40 dump |
T: 3 4 at-xy page |
T: screen-width screen-height 2drop |
T: cursor-off cursor-on |
T: buffered 65 emit flush unbuffered |
T: words |
\ --- arithmetic with branches of its own ---
T: 100 7 /mod 2drop 100 0 /mod 2drop |
T: 100 0 7 um/mod 2drop 5 9 7 um/mod 2drop |
T: -100 -1 7 sm/rem 2drop -100 -1 7 fm/mod 2drop |
T: 7 3 5 */ drop 7 3 m* 2drop |
T: 1 2 3 4 5 3 roll 2drop 2drop drop |
\ --- memory ---
T: phr buf 300 cmove phr buf 7 cmove phr buf 1+ 300 cmove> phr buf 300 move |
T: buf 300 65 fill $1234 buf 9 fill32 buf 300 erase |
T: 100 allocate drop 200 resize drop free drop |
T: here 8 allot 5 , 6 c, align drop |
T: s" abc" s" abd" compare drop |
\ --- parsing ---
T: parse-word 2drop | a b c d e f
T: parse-name find 2drop | dup drop val + act if
T: s" zork" find 2drop drop |
T: s" DUP" find 2drop |
T: [char] ) parse 2drop | aa) b) ) dd) e) f)
T: bl word drop | a b c d e f
T: char drop | a b c d e f
T: ['] ' execute drop | dup drop val v act +
T: source 2drop save-input restore-input drop |
\ --- calling ---
T: 4 ['] short execute drop |
T: 4 short drop |
T: act val drop v @ drop |
T: ['] boom catch drop |
T: ['] boom-in-loops catch drop |
T: 0 throw |
T: s" 1 2 + drop" evaluate |
T: s" zork" ['] evaluate catch drop 2drop |
T: s" 3 0 do loop" ['] evaluate catch drop 2drop |
T: s" out.fs" included |
T: s" nofile.fs" ['] included catch drop 2drop |
T: s" out.fs" required |
T: leaver exiter 3 deep 1 2 loc drop |
T: 9 to val ['] noop is act |
T: action-of drop | act act act act act act
\ --- words that define ---
T: create 5 , | c1 c2 c3 c4 c5 c6
T: variable | v1 v2 v3 v4 v5 v6
T: 5 constant | k1 k2 k3 k4 k5 k6
T: 5 value | u1 u2 u3 u4 u5 u6
T: defer | d1 d2 d3 d4 d5 d6
T: 6 ['] to execute | val val val val val val
T: ['] noop ['] is execute | act act act act act act
T: marker | m1 m2 m3 m4 m5 m6
T: : postpone exit postpone ; | f1 f2 f3 f4 f5 f6
T: :noname postpone ; drop |
\ --- the system ---
T: ms@ drop 1 ms key? drop |
T: s" HOME" getenv 2drop |
T: entropy 2drop |
T: s" true" (system) drop |
T: s" echo hi" r/o open-pipe drop dup buf 20 rot read-file 2drop close-pipe 2drop |
T: s" a.txt" w/o create-file drop dup s" hello" rot write-file drop close-file drop |
T: s" a.txt" r/o open-file drop dup file-size 2drop drop dup buf 9 rot read-line 2drop drop close-file drop |
T: s" a.txt" r/w open-file drop dup 1 0 rot reposition-file drop close-file drop |
T: s" a.txt" s" b.txt" rename-file drop s" b.txt" delete-file drop |
T: s" nofile" r/o open-file 2drop |
T: ['] nolib catch drop |
T: 0 s" getpid" libc (ccall) drop |
T: -42 1 s" labs" libc (ccall) drop |
T: 1 2 3 4 5 6 6 s" getpid" libc (ccall) drop |
T: 0 0 s" getpid" libc (ccallf) drop |
T: 0 0 s" getpid" libc (ccallf>f) drop |
T: 3 2 >f32 drop |
T: 100 (mmap-anon) 100 (munmap) drop |
\ --- the lines that follow are what these read ---
T: buf 20 accept drop |
one
two
three
four
five
six
T: refill drop |
\ 1
\ 2
\ 3
\ 4
\ 5
\ 6
\ --- compiling ---
C: postpone if postpone then |
C: postpone if postpone else postpone then |
C: postpone begin postpone until postpone begin postpone again |
C: postpone begin postpone while postpone repeat |
C: postpone do postpone loop postpone ?do postpone +loop |
C: postpone do postpone i postpone leave postpone leave postpone loop |
C: postpone do postpone leave postpone unloop postpone j postpone +loop |
C: postpone case postpone of postpone endof postpone of postpone endof postpone endcase |
C: postpone dup postpone short postpone 1+ postpone act postpone val |
C: 5 postpone literal postpone recurse postpone exit |
C: ['] short compile, |
C: postpone = postpone if postpone then 5 postpone literal postpone + |
C: postpone ." |  a" b" c" d" e" f"
C: postpone s" |  a" b" c" d" e" f"
C: postpone c" |  a" b" c" d" e" f"
C: postpone abort" |  a" b" c" d" e" f"
C: postpone ['] | dup drop short val act v
C: postpone [char] | a b c d e f
C: postpone postpone | dup if short val act v
C: -1 state ! postpone to 0 state ! | val val val val val val
C: -1 state ! postpone is 0 state ! | act act act act act act
cr total @ . .( phrases, ) lost @ . .( lost) cr
bye
