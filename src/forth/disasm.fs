\ BasicForth disasm.fs -- dis: disassemble a word via objdump
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ `dis <name>` shows the machine code behind a word, using the system
\ objdump (binutils) to do the decoding -- so the same module works on
\ x86-64 and ARM64, and on any future arch objdump knows.
\
\   require disasm.fs
\   dis dup        \ a primitive: code lives in the binary's .text
\   dis half       \ a colon word: code lives in the code region
\
\ Two paths, because BasicForth code lives in two places:
\  - dictionary words (header CodeLen != 0): the word is scanned for the
\    compiler's inline-data idiom (call lit + value:8), then decoded as
\    alternating code spans (objdump -D -b binary over a temp file) and
\    data spans printed as what they are (\ literal: 5, \ xt: dup). An
\    address that belongs to a dictionary word -- its code, a variable's
\    body, the cell of a value or a deferred word -- is annotated with the
\    word's name, one further into a body with how far, and the address of
\    a string's text with the text (\ s" hi"):
\    the readable half no external tool can do alone. A constant, a variable
\    and their kin all have the same few instructions, so what tells them
\    apart, the two cells of data they work on, is printed below. The idiom's
\    address is self-calibrated from a :noname probe at load time. A
\    primitive copied in place has its name on the first line of the copy.
\  - primitives (CodeLen == 0): the code sits in the (unstripped,
\    no-pie) binary itself; `objdump -d --start-address` finds it and
\    the symbol table both bounds it and labels its call targets.
\
\ A Linux dev tool: it shells out (via shellutil.fs -- safe quoting,
\ capture, temp files), so it needs /bin/sh and objdump on PATH, and
\ reports gracefully when either is missing. Known limit: :noname xts
\ have no header, so there is nothing to look up.
\ See docs/Disassembler.md.

\ --- dep block: what this file needs before any of it exists ---
\ WANTS, not NEEDS: (d-probe) below re-checks for objdump on every `dis`, so
\ installing binutils mid-session works without reloading this file. Aborting
\ the load here would take that away. The two do different jobs -- the probe
\ makes `dis` recover, this line makes `deps disasm` truthful.
require shellutil.fs
wants-cmd objdump         install binutils

\ --- dictionary header navigation ---
\ Entry layout (docs/Defining_Words.md):
\ [Link:8][Flags+Len:1][Flags2:1][Name:N][align8][CodePtr:8][CodeLen:4][SrcMeta:8]
: (nt>flags) ( nt -- flags ) 8 + c@ ;
: (nt>name)  ( nt -- c-addr u ) dup 10 +  swap (nt>flags) 31 and ;
: (nt>xtf)   ( nt -- a-addr )   \ address of the CodePtr field
    dup (nt>flags) 31 and  10 + 7 + -8 and  + ;
: (nt>xt)    ( nt -- xt ) (nt>xtf) @ ;
: (nt>clen)  ( nt -- u )  (nt>xtf) 8 + l@ ;   \ 0 for assembly primitives
: (dis-xt>nt)    ( xt -- nt | 0 )   \ reverse lookup: whose code starts here?
    (latest@)
    begin dup while
        2dup (nt>xt) = if nip exit then
        @
    repeat nip ;

\ --- small string helpers ---
: (hex-digit?) ( ch -- f )
    dup  [char] 0 [char] 9 1+ within
    over [char] a [char] f 1+ within or
    swap [char] A [char] F 1+ within or ;
: (d-lead-bl) ( a u -- a' u' )              \ drop leading blanks
    begin  dup 0> if over c@ bl = else false then  while
        1 /string
    repeat ;

\ Find the tail after the LAST "0x" in the line (objdump prints branch
\ targets last, but immediates like $0x8 appear earlier -- those parse
\ to small numbers no dictionary entry matches, so they annotate nothing).
variable (d0x-a)  variable (d0x-u)
: (d-last-0x) ( a u -- a' u' true | false )
    0 (d0x-a) !
    begin dup 1 > while
        over c@ [char] 0 = if
            over 1+ c@ [char] x = if
                over 2 + (d0x-a) !  dup 2 - (d0x-u) !
            then
        then
        1 /string
    repeat 2drop
    (d0x-a) @ ?dup if (d0x-u) @ true else false then ;
: (d-hexnum) ( a u -- n true | false )      \ leading hex digits -> n
    dup 0= if 2drop false exit then
    over c@ (hex-digit?) 0= if 2drop false exit then
    base @ >r hex  0 0 2swap >number  r> base !
    2drop drop true ;
: (d-hexdig) ( u -- ch ) dup 10 < if [char] 0 + else 10 - [char] a + then ;
: (d-h.)  ( u -- )                          \ lowercase hex, objdump-style
    dup 4 rshift ?dup if recurse then  15 and (d-hexdig) emit ;
: (d-h2.) ( b -- ) dup 4 rshift (d-hexdig) emit  15 and (d-hexdig) emit ;

\ --- the compiler's inline-data idiom ---
\ Compiled code embeds data in the instruction stream in exactly one
\ shape: CALL lit + value:8. A linear disassembler decodes that data as
\ garbage, so the dict path splits the word into code spans (objdump)
\ and data spans (printed as what they are). The address of LIT is
\ SELF-CALIBRATED at load time: we compile a :noname probe and read the
\ call target back out of our own bytes — no reliance on internal
\ names, and automatic recalibration if the core ever moves it.
0 value (d-x86?)    0 value (d-lit)
: (sext32) ( u -- n ) dup $80000000 and if $100000000 - then ;
: (sext26) ( u -- n ) dup $2000000 and if $4000000 - then ;
: (d-rel@) ( addr x86-op arm-op -- target true | false )
    (d-x86?) if
        drop  over c@ <> if drop false exit then
        dup 1+ l@ (sext32)  swap 5 + +  true
    else
        nip  over l@ tuck $FC000000 and <> if 2drop false exit then
        $3FFFFFF and (sext26) 4 *  +  true
    then ;
: (d-call@) ( addr -- target true | false ) $E8 $94000000 (d-rel@) ;  \ CALL/BL
: (d-jump@) ( addr -- target true | false ) $E9 $14000000 (d-rel@) ;  \ JMP/B
: (d-step) ( -- u ) (d-x86?) if 1 else 4 then ;  \ to the next place to look
: (d-cs) ( -- u ) (d-x86?) if 5 else 4 then ;   \ CALL/BL size
: (d-lit?) ( p -- f )       \ (calibration failure -> 0 -> never matches)
    (d-lit) 0= if drop false exit then
    (d-call@) if (d-lit) = else false then ;
: (d-target1) ( xt -- addr | 0 )    \ first CALL/BL target in a probe word
    (d-x86?) 0= if 4 + then         \ ARM64 colon words open with STP
    (d-call@) 0= if 0 then ;

\ --- one-time probes (re-run until they succeed, so installing objdump
\ --- mid-session just works) ---
create (d-bin) 256 allot   variable (d-bin#)    \ path of the running binary
create (d-arch) 64 allot   variable (d-arch#)   \ objdump -m name for -b binary
create (d-tmp) 256 allot   variable (d-tmp#)    \ mktemp'd dump-file path
create (d-od) 64 allot     variable (d-od#)     \ which objdump to run
0 value (d-ready)

: (d-keep) ( a u buf len-var -- )           \ copy a string into buf, note len
    >r  over r> !  swap move ;
: (d-elf-arch) ( -- f )     \ read (d-bin)'s ELF header, set (d-arch)
    (d-bin) (d-bin#) @ r/o open-file  if drop false exit then
    >r  (cmd-ln) 20 r@ read-file  r> close-file drop   ( u ior )
    if drop false exit then  20 < if false exit then
    (cmd-ln) l@ $464C457F <> if false exit then      \ "\x7fELF"
    (cmd-ln) 18 + w@                                 \ e_machine
    dup $3E = if drop s" i386:x86-64" (d-arch) (d-arch#) (d-keep) true exit then
    dup $B7 = if drop s" aarch64"     (d-arch) (d-arch#) (d-keep) true exit then
    drop false ;
: (d-try-bin) ( a u -- f )      \ adopt this path if it's an ELF we understand
    dup 255 > if 2drop false exit then
    (d-bin) (d-bin#) (d-keep)  (d-elf-arch) ;
: (d-find-bin) ( -- f )         \ locate the running binary, learn its arch
    \ argv[0] first: it names the right file even under qemu user-mode
    \ emulation, where /proc/$PPID/exe seen from a (native) child shell
    \ is qemu itself, not this Forth
    0 arg dup 0<> if
        over c@ [char] / = if
            (d-try-bin) if true exit then
        else                            \ relative: resolve from the launch dir
            (cmd0) (startup-dir) (cmd+) s" /" (cmd+) (cmd+)
            (cmd$) (d-try-bin) if true exit then
        then
    else 2drop then
    (cmd0) s" readlink /proc/$PPID/exe" (cmd+)
    (cmd-line1) 0= if false exit then
    (cmd-ln) swap (d-try-bin) ;
: (d-probe) ( -- f )                        \ true when dis is usable
    (d-ready) if true exit then
    (cmd0) s" command -v objdump" (cmd+)
    \ Same wording as needs-cmd, deliberately -- but NOT needs-cmd itself:
    \ that aborts the load, and this probe is re-run on every dis, so
    \ installing objdump mid-session works without reloading the file.
    (cmd-line1) 0= if
        ." dis: needs the command objdump -- install binutils" cr false exit then
    drop
    (d-find-bin) 0= if
        ." dis: cannot identify the running binary" cr false exit then
    \ decoding aarch64 may need the cross objdump (a plain host objdump
    \ under qemu user-mode emulation often has no aarch64 support)
    s" objdump" (d-od) (d-od#) (d-keep)
    (d-arch) (d-arch#) @ s" aarch64" compare 0= if
        (cmd0) s" command -v aarch64-linux-gnu-objdump" (cmd+)
        (cmd-line1) if drop
            s" aarch64-linux-gnu-objdump" (d-od) (d-od#) (d-keep) then
    then
    1 to (d-ready)  true ;

\ --- naming an address compiled in place ---
\ A compiled reference to a variable, a value or a deferred word holds an
\ address and not a call to the word (docs/Compiler.md). Nothing records which
\ word it was, so the dictionary is searched for the one that owns the address.
\ A constant leaves only its number, which is shown as that.
variable (d-xt)                             \ the listed word's code start
\ A data word (docs/Defining_Words.md) has its record's address in the cell in
\ front of its code. The record is two cells: what the word pushes, and the code
\ it goes on to.
: (nt>cell) ( nt -- a-addr )  (nt>xt) 8 - @ ;
: (d-owns?) ( addr nt -- f )                \ its body, or a cell to/is write?
    dup (nt-type) case
        1 of (nt>cell) = endof              \ deferred word
        2 of (nt>cell) = endof              \ value
        5 of (nt>cell) @ = endof            \ create, variable: body address
        6 of (nt>cell) @ = endof            \ a does> word: the same
        >r 2drop false r>
    endcase ;
: (d-addr>nt) ( addr -- nt | 0 )
    (latest@)
    begin dup while  2dup (d-owns?) if nip exit then  @  repeat nip ;
\ The compiler works out `buf 16 +`, so what is compiled can be an address past
\ the start of a body. A body ends where the record of the next data word starts,
\ or at HERE. The words in between that are not data words have nothing there.
variable (d-newer)
: (d-data-word?) ( nt -- f )
    (nt-type)  dup 0<>  swap 3 <>  and ;    \ all types but plain and :noname
: (d-near>nt) ( addr -- n nt | 0 )          \ whose body it is in, and how far
    here (d-newer) !  (latest@)
    begin dup while
        dup (nt-type) 5 7 within if
            2dup (nt>cell) @ (d-newer) @ within if
                swap over (nt>cell) @ - swap exit then
        then
        dup (d-data-word?) if dup (nt>cell) (d-newer) ! then  @
    repeat nip ;
\ Only where the line holds data and not a place to go: objdump writes `$0x` or
\ `# 0x` on x86-64, and a second operand, `, 0x`, on ARM64.
: (d-data?) ( -- f )
    (d0x-a) @ 3 - c@ [char] $ =
    (d0x-a) @ 4 - c@ dup [char] # = swap [char] , = or  or ;
\ The code after does> has no header of its own: it is inside the defining
\ word. The word being listed is left out, since what points into that is its
\ own branches.
: (d-inside?) ( addr nt -- f )
    dup (nt>xt) (d-xt) @ =  over (nt>clen) 0= or if 2drop false exit then
    dup (nt>xt) 1+  swap dup (nt>xt) swap (nt>clen) +  within ;
: (d-code>nt) ( addr -- nt | 0 )
    (latest@)
    begin dup while  2dup (d-inside?) if nip exit then  @  repeat nip ;

: (d-n.) ( u -- )  base @ >r decimal  0 <# #s #> type  r> base ! ;

\ --- output: filter to code lines, annotate call targets ---
: (d-code-line?) ( a u -- f )               \ instruction/symbol lines start
    (d-lead-bl) dup 0= if 2drop false exit then   \ with a hex address
    drop c@ (hex-digit?) ;

\ --- showing the text a string's address stands for ---
\ The text of a string in a definition is in the string space, with a zero byte
\ after it, and the code holds its address (docs/String_Words.md). C" compiles the
\ address of the count, so a first byte that is just the length of what follows is
\ taken for one.
: (d-text?) ( addr -- f )  (strings) over + within ;
: (d-zlen)  ( addr -- u )  dup begin dup c@ while 1+ repeat swap - ;
: (d-counted?) ( addr -- f )  dup c@ dup 0<> rot 1+ (d-zlen) rot = and ;
: (d-text.) ( a u -- )      \ string body, unprintables as dots, capped
    dup 40 min 0 ?do
        over i + c@ dup 32 < over 126 > or if drop [char] . then emit
    loop
    40 > if ." ..." then  drop ;
: (d-string.) ( addr -- )
    ."   \ " dup (d-counted?) if 1+ [char] c else [char] s then emit
    [char] " emit space  dup (d-zlen) (d-text.)  [char] " emit ;
\ On ARM64 the address of a string is a number, built by two instructions, 16 bits
\ each, and it is known at the second. One is enough if the low half is 0.
: (d-imm16) ( addr -- u )  l@ 5 rshift $FFFF and ;
: (d-built) ( addr -- n | 0 )               \ what is complete in this line
    (d-x86?) if drop 0 exit then
    dup l@ $FFE00000 and case
        $D2A00000 of (d-imm16) 16 lshift endof                       \ movz
        $F2A00000 of dup (d-imm16) 16 lshift swap 4 - (d-imm16) or endof \ movk
        >r drop 0 r>
    endcase ;

\ The address of a data word's cell or body is an ADRP, which gives the address of
\ its page, and then the low 12 bits: in an ADD, or in the load or the store that
\ goes there, counted in what that moves. The first line of the two has an address
\ in it too, but of the page, and that belongs to nothing in particular.
: (d-adrp?) ( addr -- f )
    (d-x86?) if drop false else l@ $9F000000 and $90000000 = then ;
: (d-page) ( addr -- a )                    \ what the ADRP there gives
    dup l@ dup 29 rshift 3 and  swap 5 rshift $7FFFF and 2 lshift or    ( addr n )
    dup $100000 and if $200000 - then  12 lshift  swap -4096 and + ;
: (d-low) ( addr -- u true | false )        \ the low bits its instruction adds
    l@ dup 10 rshift $FFF and swap                                      ( n w )
    dup $FFC00000 and $91000000 = if drop true exit then                \ add
    dup $3F000000 and $39000000 = if 30 rshift lshift true exit then    \ load, store
    2drop false ;
: (d-paged) ( addr -- a | 0 )               \ the address complete in this line
    dup (d-xt) @ = if drop 0 exit then
    dup 4 - (d-adrp?) 0= if drop 0 exit then
    dup l@ 5 rshift  over 4 - l@  xor 31 and if drop 0 exit then \ another register
    dup (d-low) if swap 4 - (d-page) + else drop 0 then ;

: (d-owner.) ( addr -- addr f )     \ "  \ name" for an address a word owns
    dup (dis-xt>nt) ?dup if  ."   \ " (nt>name) type true exit then
    dup (d-addr>nt) ?dup if  ."   \ " (nt>name) type true exit then
    dup (d-code>nt) ?dup if  ."   \ does> of " (nt>name) type true exit then
    false ;
: (d-place.) ( addr -- )            \ the same for one that is data
    dup (d-text?) if (d-string.) exit then
    (d-near>nt) ?dup if  ."   \ " (nt>name) type ."  + " (d-n.) then ;
: (d-name.) ( addr -- )
    (d-owner.) if drop exit then
    (d-data?) if (d-place.) else drop then ;
: (d-annotate) ( a u -- )   \ print the line; name the address it holds
    2dup type
    (d-last-0x) if (d-hexnum) if (d-name.) then then cr ;

\ --- naming a primitive copied in place ---
\ A reference to a short primitive is a copy of its instructions (docs/Compiler.md)
\ and there is no call to name. Nothing records it, but the bytes are the
\ primitive's own: where an instruction starts, look for the longest one that is
\ laid down there. Its header says how long it is.
variable (d-lim)                            \ the listed word's end
variable (d-past)                           \ lines before this are named already
variable (d-best)
: (nt>copy) ( nt -- u )                     \ bytes a reference copies, or 0
    (nt>xtf) dup 12 + w@ $FFFF = if 18 + c@ else drop 0 then ;
: (nt>form) ( nt -- addr )                  \ where the bytes to copy start
    dup (nt>xt) swap (nt>xtf) 19 + c@ + ;
\ What takes a flag or an operand off the stack does it with the instructions of
\ `drop`. The one before them has used the top item, or moved it to another register,
\ and on ARM64 the one after may be a conditional branch. On x86-64 the start of
\ DO is `2drop` in the same way, and `if` is no `drop`: it has an LEA.
: (d-pops?) ( addr -- f )
    (d-x86?) if
        dup l@ $FFFFFF and  dup $378B4D =  swap $778B4D =  or       \ mov ..(%r15),%r14
        0= if drop false exit then
        3 - l@ $FFFFFF and  dup $F1894C =  over $F2894C = or    \ mov %r14,%rcx or %rdx
        swap $178B49 = or exit then                             \ DO
    dup l@ $F8408674 <> if drop false exit then                 \ ldr x20, [x19], #8
    dup 4 - l@ $FFFFFFE0 and $AA1403E0 =                        \ mov xN, x20
    swap 4 + l@ $FF000010 and $54000000 = or ;                  \ b.cond
\ The copy has no probe where the compiler knew that the items were there. The header
\ has how many bytes of one there are at the start, and at the end.
: (nt>probe) ( nt -- u1 u2 )
    (nt>xtf) 14 + w@  dup 8 rshift 15 and  swap 12 rshift ;
\ Without its probe `dup` is what every push starts with, and on x86-64 `nip` is what
\ every pop ends with. They are named if the next instruction does not write the top
\ item, and if the one before does not load it. The address that it is loaded from, or
\ the sum that it will be, may be made in x10 and x11 first, or in rax or rcx.
: (d-x10?) ( w -- f )                       \ does it only make a number in one?
    dup $1E and 10 <> if drop false exit then
    dup $9F000000 and $90000000 =                               \ adrp
    over $1F800000 and $12800000 = or                           \ movz, movn, movk
    over $FFFFFFE0 and $8B1C0360 = or                           \ add xN, x27, x28
    over dup 5 rshift xor $1F and if nip exit then              \ from itself:
    over $BF000000 and $91000000 = or                           \ add, sub #n
    over $FFC00000 and $D3400000 = or                           \ lsl
    swap $FFFF0000 and dup $8B1B0000 = swap $8B1C0000 = or or ; \ add x27 or x28, lsl #n
: (d-pushes64?) ( addr -- f )               \ the same as (d-pushes?), on ARM64
    begin dup l@ (d-x10?) while 4 + repeat  l@
    dup $A9402554 = if drop true exit then                      \ ldp x20, x9, [x10]
    dup $1F and 20 <> if drop false exit then
    dup $9F000000 and $90000000 =                               \ adrp
    over $1F800000 and $12800000 = or                           \ movz, movn
    over $3FFFFFE0 and $387C6B60 = or                           \ a load, [x27, x28]
    over $3FFFEFE0 and $386B6940 = or                           \ [x10, x11]
    over $3FE00FE0 and $38400140 = or                           \ [x10, #n], any n
    over $3FC00000 and $39400000 =                              \ a load, but `@` is
    rot $3E0 and $280 <> and or ;                               \   one from [x20]
: (d-prep) ( addr -- u )                    \ bytes that make a number in rax or rcx
    dup w@ $FEFF and $B848 = if drop 10 exit then               \ mov $n,%rax
    l@ dup $FFFF and $8D48 =                                    \ lea (..),%rax
    over $C00000 and 0= and  swap $7000000 and $5000000 <> and 4 and ;
: (d-pushes?) ( addr -- f )                 \ is what follows a push the rest of it?
    begin dup (d-prep) ?dup while + repeat  l@
    dup $FFFF and  dup $BE41 =  swap $BE49 =  or                \ mov $n,%r14
    over $FFFFFF and  dup $C6C749 =  over $358B4C = or          \ ..., cell(%rip)
        over $B08B4C = or  over $308B4C = or                    \ local(%rax), (%rax)
        over $778B4D = or  over $B78B4D = or                    \ n(%r15)
        over $358B44 = or  swap $308B44 = or  or                \ l@
    over $3FFFFF and  dup $348B4C =  over $348D4C = or          \ n(..,..)
        swap $348B44 = or  or
    over $35B60F44 = or  over $30B60F44 = or                    \ c@
    over $35B70F44 = or  over $30B70F44 = or                    \ w@
    swap $3FFFFFFF and  dup $34B60F44 = swap $34B70F44 = or or ;
: (d-part?) ( addr u -- f )
    (d-x86?) 0= if                                              \ str x20, [x19, #-8]!
        4 = if dup l@ $F81F8E74 = if 4 + (d-pushes64?) exit then then
        drop false exit then
    over l@  over 4 = and $08C78349 = if
        drop 3 - l@ $FFFFFF and $378B4D = exit then
    dup 7 = if
        over l@ $08EF8349 = if + (d-pushes?) exit then then
    2drop false ;
: (d-same?) ( addr form u -- f )            \ are these bytes laid down here?
    >r over r@ + (d-lim) @ > if 2drop r> drop false exit then
    r@ swap r> compare 0= ;
: (d-copy#) ( addr nt -- u )                \ bytes of this primitive laid down here
    over (d-pops?) if 2drop 0 exit then
    dup (nt>copy) 0= if 2drop 0 exit then
    2dup dup (nt>form) swap (nt>copy) (d-same?) if nip (nt>copy) exit then
    dup (nt>probe) 2dup or 0= if 2drop 2drop 0 exit then        ( addr nt u1 u2 )
    2 pick (nt>copy) over - 2 pick -  nip                       ( addr nt u1 u )
    >r swap (nt>form) + r>                                      ( addr form u )
    2 pick over (d-part?) if 2drop drop 0 exit then
    dup >r (d-same?) r> and ;
variable (d-best#)
: (d-copy>nt) ( addr -- nt | 0 )            \ its length is left in (d-best#)
    0 (d-best) !  0 (d-best#) !  (latest@)
    begin dup while
        2dup (d-copy#) dup (d-best#) @ > if
            (d-best#) !  dup (d-best) ! else drop then @
    repeat 2drop (d-best) @ ;
\ `i` and `j` are no primitives that are copied, but what they compile is always the
\ same: a push, and the sum of the two numbers of a loop, which are in registers for
\ `i` and on the return stack for `j`.
: (d-index?) ( addr -- c | 0 )              \ the letter
    (d-x86?) if
        dup l@ $08EF8349 <> if drop 0 exit then                 \ sub $8,%r15
        7 + dup l@ $2B348D4C = if drop [char] i exit then       \ lea (%rbx,%rbp),%r14
        dup l@ $24348B4C =                                      \ mov (%rsp),%r14
        swap 4 + l@ $2474034C = and                             \ add 8(%rsp),%r14
        if [char] j else 0 then exit then
    dup l@ $F81F8E74 <> if drop 0 exit then                     \ str x20, [x19, #-8]!
    4 + dup l@ $8B1C0374 = if drop [char] i exit then           \ add x20, x27, x28
    l@ $A9402BE9 = if [char] j else 0 then ;                    \ ldp x9, x10, [sp]
\ A word that takes `i` from those two registers itself has them in the address of its
\ load or store, or adds them up in a register other than the top item's. The item may
\ have a scale and an offset as well (docs/Compiler.md). What it comes to is shown the way
\ it could be typed, the offset last: `i cells arr + @`. (d-look) finds that for a line,
\ and leaves these.
variable (d-scale)                          \ a power of 2, or -1: no index here
variable (d-off)                            \ the offset
2variable (d-does)                          \ the word that is given it, or no text
variable (d-next)                           \ where what is named here ends
: (d-does!) ( c-addr u -- )  (d-does) 2! ;
: (d-sum.) ( -- )                           \ the index, and what is done to it
    [char] i emit
    (d-scale) @ 3 = if ."  cells" else (d-scale) @ 0 ?do ."  2*" loop then
    (d-off) @ dup 0= if drop exit then
    dup (d-addr>nt) ?dup if nip space (nt>name) type ."  +" exit then
    dup (d-near>nt) ?dup if
        rot drop space (nt>name) type ."  + " (d-n.) ."  +" exit then
    space dup abs (d-n.)  0< if ."  -" else ."  +" then ;

\ ARM64 takes a few instructions to make an address, so what each register holds is
\ followed from line to line. (d-kind) of it is 0 for nothing that is known, 1 for a
\ number, and for the index 2, or more by the scale. With only x27 in it so far that is 8,
\ or more. (d-num) is the number, or the offset.
create (d-kinds) 32 cells allot   : (d-kind) ( reg -- a-addr )  cells (d-kinds) + ;
create (d-nums) 32 cells allot    : (d-num) ( reg -- a-addr )  cells (d-nums) + ;
: (d-forget) ( -- )  (d-kinds) 32 cells 0 fill ;
variable (d-w)                              \ the instruction
: (d-is) ( mask bits -- f )  swap (d-w) @ and = ;
: (d-f) ( shift mask -- u )  (d-w) @ rot rshift and ;           \ a field of it
: (d-rd) ( -- reg )  0 31 (d-f) ;   : (d-rn) ( -- reg )  5 31 (d-f) ;
: (d-rn@) ( -- n kind )  (d-rn) dup (d-num) @ swap (d-kind) @ ;
: (d-set) ( n kind -- )  (d-rd) (d-kind) !  (d-rd) (d-num) ! ;
: (d-reach) ( n kind c-addr u -- )          \ this line has that to do with the index
    (d-does!)  dup 2 6 within if 2 - (d-scale) ! (d-off) ! else 2drop then ;
\ In x20 it is the item that a push of `i` left there, and what works on that is named by
\ itself, `cells`.
: (d-sum) ( n kind -- )  2dup (d-set)  (d-rd) 20 = if 2drop else s" " (d-reach) then ;
: (d-size) ( -- u )  30 3 (d-f) ;           \ of what is moved, a power of 2
: (d-moves) ( -- c-addr u )
    22 1 (d-f) if (d-size) case
        0 of s" c@" endof 1 of s" w@" endof 2 of s" l@" endof >r s" @" r> endcase exit then
    (d-size) case
        0 of s" c!" endof 1 of s" w!" endof 2 of s" l!" endof >r s" !" r> endcase ;
: (d-mem?) ( -- f )                         \ a load or a store?
    $3FBFFFE0 $383C6B60 (d-is) if  0 2 (d-moves) (d-reach) true exit  then \ [x27, x28]
    $3FBFEFE0 $382B6940 (d-is) if                               \ [x10, x11], or with lsl
        11 (d-kind) @ 2 = if
            (d-rn@) drop  12 1 (d-f) if (d-size) else 0 then 2 +  (d-moves) (d-reach) then
        true exit then
    $FFFFFFFF $A9402554 (d-is) if (d-rn@) s" 2@" (d-reach) true exit then \ ldp x20, x9, [x10]
    $FFFFFFFF $A9002D49 (d-is) if (d-rn@) s" 2!" (d-reach) true exit then \ stp x9, x11, [x10]
    (d-rn) 20 = if false exit then
    $3FA00C00 $38000000 (d-is) if                               \ [xN, #n], n in bytes
        (d-rn@) swap  12 $1FF (d-f) dup $100 and if $200 - then +  swap
        (d-moves) (d-reach) true exit then
    $3F800000 $39000000 (d-is) if                               \ [xN, #n]
        (d-rn) 11 = if                                          \ only `+!` has it there
            22 1 (d-f) if (d-rn@) s" +!" (d-reach) then  true exit then
        (d-rn@) swap  10 $FFF (d-f) (d-size) lshift +  swap  (d-moves) (d-reach) true exit then
    false ;
: (d-imm16s) ( -- n )  5 $FFFF (d-f)  21 3 (d-f) 4 lshift  lshift ;
: (d-look64) ( addr -- )
    -1 (d-scale) !  dup l@ (d-w) !  dup 4 + (d-next) !
    (d-adrp?) if (d-next) @ 4 - (d-page) 1 (d-set) exit then
    $7C000000 $14000000 (d-is)  $7E000000 $34000000 (d-is) or   \ b, bl; cbz, cbnz
    $FF000000 $54000000 (d-is) or  $FE000000 $D6000000 (d-is) or if (d-forget) exit then
    (d-mem?) if 22 1 (d-f) if 0 0 (d-set) 0 9 (d-kind) ! then exit then
    $FF800000 $D2800000 (d-is) if (d-imm16s) 1 (d-set) exit then            \ movz
    $FF800000 $92800000 (d-is) if (d-imm16s) invert 1 (d-set) exit then     \ movn
    $FF800000 $F2800000 (d-is) if (d-imm16s) (d-rd) (d-num) +! exit then    \ movk
    $BF000000 $91000000 (d-is) if                               \ add, sub #n
        (d-rn@) swap  10 $FFF (d-f) 22 1 (d-f) if 12 lshift then
        30 1 (d-f) if negate then +  swap (d-sum) exit then
    $FFFFFFE0 $8B1C0360 (d-is) if 0 2 (d-sum) exit then         \ add xN, x27, x28
    $FFFF0000 $8B1B0000 (d-is) if                               \ add xN, xN, x27, lsl #n
        (d-rn@) 1 = if 10 63 (d-f) 8 + else drop 0 0 then (d-set) exit then
    $FFFF0000 $8B1C0000 (d-is) if                               \ and then x28
        (d-rn@) 10 63 (d-f) 8 + = if
            10 63 (d-f) 2 +  2dup (d-set)  s" " (d-reach) else drop 0 0 (d-set) then exit then
    $FFC0FC00 $D340F800 (d-is) if 1 else                        \ lsl #1, #2, #3
    $FFC0FC00 $D340F400 (d-is) if 2 else
    $FFC0FC00 $D340F000 (d-is) if 3 else 0 then then then
    ?dup if (d-rn@) 2 = if drop 0 swap 2 + (d-sum) else 2drop 0 0 (d-set) then exit then
    0 0 (d-set) ;

\ On x86-64 it is all in the operand of one instruction, but for an offset too wide for
\ that, which is loaded into rax or rcx two instructions before.
variable (d-16)   variable (d-rex)   variable (d-op)   variable (d-rm)
: (d-disp) ( a u -- a' n )                  \ a displacement of u bytes
    case 0 of 0 endof
        1 of dup 1+ swap c@ dup $80 and if $100 - then endof
        >r dup 4 + swap l@ (sext32) r>
    endcase ;
: (d-operand) ( addr -- f )                 \ is the index in its operand?
    dup >r  dup c@ $66 = dup (d-16) ! -
    dup c@ $F0 and $40 = if dup c@ (d-rex) ! 1+ else 0 (d-rex) ! then
    dup c@ $0F = if 1+ dup c@ $0F00 + else dup c@ then (d-op) !  1+
    dup c@ (d-rm) !  1+
    (d-rm) @ 7 and 4 <>  (d-rm) @ $BF > or if r> 2drop false exit then
    dup c@ swap 1+ swap  dup 6 rshift (d-scale) !                       ( a sib )
    dup $3E and $28 = r@ 14 - w@ $FEFF and $B848 = and if               \ (%rax,%rbp,8)
        drop r@ 12 - @ (d-off) !  (d-rm) @ 6 rshift
    else 0 (d-off) !
        dup $2B = if drop (d-rm) @ 6 rshift                             \ (%rbx,%rbp)
        else $37 and 5 = (d-rm) @ $40 < and if 2                        \ (,%rax,8)
        else r> 2drop false exit then then
    then
    (d-disp) (d-off) +!
    (d-op) @ case $C6 of 1+ endof $83 of 1+ endof $81 of 4 + endof
        $C7 of (d-16) @ if 2 else 4 then + endof endcase
    (d-next) !  r> drop true ;
: (d-word86) ( -- c-addr u true | false )
    (d-op) @ case
        $8D of  s" "  (d-rex) @ $4C <>  (d-scale) @ (d-off) @ or 0<> or     \ not a push of `i`
            dup 0= if nip nip then endof
        $8B of (d-rex) @ case 0 of s" l@" endof $44 of s" l@" endof
            $48 of s" 2@" endof >r s" @" r> endcase true endof          \ into rax
        $0FB6 of s" c@" true endof  $0FB7 of s" w@" true endof
        $88 of s" c!" true endof    $C6 of s" c!" true endof
        $01 of s" +!" true endof  $83 of s" +!" true endof  $81 of s" +!" true endof
        dup $89 = over $C7 = or if drop
            (d-16) @ if s" w!" else (d-rex) @ if s" !" else s" l!" then then true exit then
        >r false r>
    endcase ;
: (d-doubled) ( addr -- u )                 \ shifts what the line before made in rax or rcx
    dup 4 - l@ $FFF7FFFF and $2B048D48 <> if drop 0 exit then
    dup 2 - c@ 3 rshift 1 and >r
    dup l@ $FFFFFF and $C00148 r@ if $C90148 nip then = if r> 2drop 1 exit then
    dup l@ $FFFFFF and $E0C148 r> if $10000 + then = if 3 + c@ else drop 0 then ;
: (d-second) ( n -- )                       \ the other half of `2@` or `2!` ends it
    (d-next) @ +  (d-scale) @ >r (d-off) @ >r  (d-operand) drop  r> (d-off) ! r> (d-scale) ! ;
: (d-look86) ( addr -- )
    dup (d-doubled) ?dup if
        dup (d-scale) !  1 = if 3 else 4 then + (d-next) !  0 (d-off) !  s" " (d-does!) exit then
    dup (d-operand) if (d-word86) else false then 0= if drop -1 (d-scale) ! exit then
    (d-does!) drop
    (d-op) @ $8B = (d-rex) @ $48 = and if  -8 (d-off) +!  3 (d-second) exit  then
    (d-op) @ $89 = (d-rex) @ $48 = and if                       \ mov %rcx, and mov %rdx,
        (d-next) @ l@ $38FFFF and $108948 = if  s" 2!" (d-does!)  0 (d-second)  then then ;
: (d-look) ( addr -- )  (d-x86?) if (d-look86) else (d-look64) then ;
: (d-line) ( a u -- )       \ one line of a dictionary word
    2dup (d-lead-bl) (d-hexnum) 0= if (d-annotate) exit then    ( a u addr )
    dup (d-look)
    dup (d-past) @ <  over (d-adrp?) or if drop type cr exit then
    dup (d-paged) ?dup if
        nip -rot type  (d-owner.) if drop else (d-place.) then cr exit then
    dup (d-index?) ?dup if
        swap (d-step) + (d-past) !  -rot type ."   \ " emit cr exit then
    (d-scale) @ 0< 0= if  drop  (d-next) @ (d-past) !
        type ."   \ " (d-sum.)  (d-does) 2@ ?dup if space type else drop then cr exit then
    dup (d-copy>nt) ?dup 0= if
        (d-built) dup (d-text?) if -rot type (d-string.) cr exit then
        drop (d-annotate) exit then
    swap (d-best#) @ + (d-past) !                                 ( a u nt )
    -rot type ."   \ " (nt>name) type cr ;

\ --- dictionary words: split into code spans (objdump) + data spans ---
: (d-rm-tmp) ( -- ) (d-tmp) (d-tmp#) @ (sh-rm) ;
: (d-objdump) ( start end -- )              \ decode one code span
    (cmd0) (d-od) (d-od#) @ (cmd+)
    s"  -D -b binary -m " (cmd+)  (d-arch) (d-arch#) @ (cmd+)
    s"  --adjust-vma=" (cmd+)  (d-xt) @ (cmd+x)
    s"  --stop-address=" (cmd+)  (cmd+x)
    s"  --start-address=" (cmd+)  (cmd+x)
    s"  " (cmd+)  (d-tmp) (d-tmp#) @ (cmd+q)
    (cmd-open) 0= if ." dis: objdump failed to start" cr exit then
    begin (cmd-read) while
        \ instruction lines are indented; col-0 lines ("Disassembly of
        \ section", the synthetic <.data> label) are objdump boilerplate
        (cmd-ln) swap
        2dup (d-code-line?) if
            over c@ bl = if (d-line) else 2drop then
        else 2drop then
    repeat (cmd-close) ;
: (d-data.) ( a u -- )      \ synthetic-line prefix: addr + capped hex column
    2 spaces  over (d-h.) ." :" 9 emit
    dup 16 min 0 do  over i + c@ (d-h2.) space  loop
    dup 16 > if ." .. " then  2drop  9 emit ;
\ Postpone lays down a header, then a call to compile it. As the last thing in a
\ definition that call is a jump, with the code that releases the locals before
\ it, and on ARM64 the LDP: no more than 32 bytes, and no other literal.
: (d-nt-lit?) ( a -- f )
    8 +  dup (d-call@) if nip ['] (compile-name) = exit then
    dup 32 + swap do
        i (d-lit?) if unloop false exit then
        i (d-jump@) if ['] (compile-name) = if unloop true exit then then
    (d-step) +loop false ;
: (d-lit-line) ( a -- )     \ a = the 8 inline bytes of a literal
    dup 8 (d-data.)
    dup (d-nt-lit?) if @ ." \ nt: " (nt>name) type cr exit then
    @ dup (dis-xt>nt) ?dup if nip ." \ xt: " (nt>name) type cr exit then
    ." \ literal: "
    dup -65536 65536 within if . else ." 0x" (d-h.) then cr ;
variable (d-p)  variable (d-span)  variable (d-end)
: (d-flush) ( end -- )      \ objdump the pending code span up to end
    (d-span) @ over 2dup < if (d-objdump) else 2drop then drop ;
: (d-scan) ( xt len -- )    \ alternate code spans and data spans
    over + (d-end) !  dup (d-span) !  (d-p) !
    begin (d-p) @ (d-end) @ < while
        (d-p) @ (d-lit?) if
            (d-p) @ (d-cs) +  dup (d-flush)         \ span includes the call
            dup (d-lit-line)
            8 +  dup (d-span) !  (d-p) !
        else
            (d-step) (d-p) +!
        then
    repeat
    (d-end) @ (d-flush) ;
\ The cells a data word works on. The first is what it pushes: a number, or the
\ address of a body, or an xt. After it, where the word goes next.
: (d-pushes.) ( record nt -- )
    over @ rot 16 + over = if  2drop ." \ pushes: its body" exit  then     ( nt x )
    swap (nt-type) 1 = if
        ." \ action: " (dis-xt>nt) ?dup if (nt>name) type else ." no named word" then
        exit then
    ." \ pushes: " dup -65536 65536 within if . else ." 0x" (d-h.) then ;
: (d-then.) ( addr nt -- )
    over (dis-xt>nt) ?dup if  nip nip ." \ then: " (nt>name) type exit  then
    over (d-code>nt) ?dup if  nip nip ." \ then: does> of " (nt>name) type exit  then
    (nt-type) 6 = if ." \ then: 0x" (d-h.) else drop ." \ then: return" then ;
: (d-record) ( nt -- )
    dup (nt>cell)                                           ( nt record )
    dup 8 (d-data.)  2dup swap (d-pushes.) cr
    8 +  dup 8 (d-data.)  @ swap (d-then.) cr ;
: (d-dict) ( xt len -- )
    over (d-xt) !  2dup + (d-lim) !  0 (d-past) !  (d-forget)
    s" basicforth-dis" (sh-mktemp) 0= if
        2drop ." dis: cannot create a temp file (TMPDIR too long?)" cr exit then
    (cmd-ln) swap (d-tmp) (d-tmp#) (d-keep)
    (d-tmp) (d-tmp#) @ w/o open-file        ( xt len fileid ior )
    if drop 2drop ." dis: cannot open the temp file" cr (d-rm-tmp) exit then
    >r  2dup r@ write-file  r> close-file drop   ( xt len ior )
    if 2drop ." dis: temp file write failed" cr (d-rm-tmp) exit then
    (d-scan)
    (d-rm-tmp) ;

\ --- primitives: let objdump bound the code by symbol ---
variable (d-in)                             \ inside our symbol's block?
: (d-prim) ( xt -- )
    (cmd0) (d-od) (d-od#) @ (cmd+)
    s"  -d --start-address=" (cmd+)  (cmd+x)
    s"  " (cmd+)  (d-bin) (d-bin#) @ (cmd+q)
    (cmd-open) 0= if ." dis: objdump failed to start" cr exit then
    0 (d-in) !
    begin (cmd-read) while
        (cmd-ln) swap
        2dup (d-code-line?) 0= if 2drop else
            over c@ bl <> if                \ column-0 address: a symbol header
                \ ... unless it's "Disassembly of section .text:", whose 'D'
                \ passes the hex test — real headers have 16 hex digits
                over 1+ c@ (hex-digit?) 0= if 2drop else
                (d-in) @ if 2drop (cmd-close) exit then   \ next symbol: done
                1 (d-in) !  type cr  then
            else
                (d-in) @ if (d-annotate) else 2drop then
            then
        then
    repeat (cmd-close)
    (d-in) @ 0= if ." dis: no code at that address (stripped binary?)" cr then ;

\ --- dis <name> ---
: (d-banner) ( xt nt -- xt nt )
    dup (nt>name) type ." : "
    dup (nt>clen) ?dup if
        u. ." bytes at " over h.addr ."  (dictionary)" cr
    else
        ." primitive at " over h.addr ."  (in the binary)" cr
    then ;
: dis ( "name" -- )                         \ disassemble a word's machine code
    parse-name dup 0= if 2drop ." usage: dis <word>" cr exit then
    find ?dup 0= if ." ? " type cr exit then drop   ( xt )
    (d-probe) 0= if drop exit then
    dup (dis-xt>nt) dup 0= if 2drop ." dis: word has no dictionary entry" cr exit then
    (d-banner)
    dup (nt>clen) ?dup 0= if drop (d-prim) exit then    ( xt nt len )
    swap >r (d-dict)  r> dup (d-data-word?) if (d-record) else drop then ;

\ --- self-calibration (runs now, at load) ---
\ Compile a probe and read the address of LIT out of its first call. If the
\ read fails, the address stays 0 and the scanner simply never splits
\ (stage-1 whole-range listings).
\
\ The probe is `[']`: a number compiles as an immediate, with no call and no
\ inline data, and the call idiom is left only where `dis` reads the cell back,
\ to name the word whose xt or header it is. Probing the wrong shape leaves
\ (d-lit) at 0 and prints those eight bytes as bogus instructions.
\
\ It goes through (d-target1), which steps over ARM64's STP. The arch comes
\ from the probe's first byte: a call, on x86-64.
: (d-calibrate) ( probe-xt -- )
    dup c@ $E8 = to (d-x86?)
    (d-target1) to (d-lit) ;
:noname ['] dup drop ;  (d-calibrate)
