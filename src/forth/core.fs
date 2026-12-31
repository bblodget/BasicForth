\ BasicForth core.fs -- Forth-defined words
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Loaded automatically at startup. These words build on the
\ ASM primitives in core.s.

\ Output helpers
: CR    10 emit ;
: SPACE 32 emit ;
32 constant BL

\ Boolean constants
-1 constant TRUE
0 constant FALSE

\ The size of a cell in bytes. Not in the standard; Gforth has it.
8 constant CELL

\ Arithmetic helpers
: MOD   /mod drop ;
: /     /mod nip ;

\ Derived stack words
: 2OVER   3 pick 3 pick ;
: 2SWAP   rot >r rot r> ;
: CLEARSTACK ( ... -- ) begin depth while drop repeat ;

\ Derived arithmetic
: */      >r * r> / ;

\ Output helpers
: SPACES  dup 0 > if 0 do space loop else drop then ;

\ String helpers
: COUNT   dup 1+ swap c@ ;

\ Number base ("bin" is taken — the file-access modifier — hence BINARY)
: DECIMAL   #10 base ! ;
: HEX       $10 base ! ;
: BINARY    #2 base ! ;

\ Pictured numeric output
\ Builds strings right-to-left in PAD buffer.
: <#        pad 136 + hld ! ;
: HOLD      hld @ 1- dup hld ! c! ;
: SIGN      0< if 45 hold then ;
: >DIGIT    ( n -- char ) dup 10 < if 48 + else 10 - 65 + then ;
\ `#` and `#S` are primitives (core.s): one digit is some 35 word calls here.
: #>        2drop hld @ pad 136 + over - ;

\ Double-cell helpers
: DNEGATE   ( d-lo d-hi -- d-lo' d-hi' )
            invert swap invert 1+ swap over 0= if 1+ then ;
: DABS      ( d-lo d-hi -- d-lo d-hi )
            dup 0< if dnegate then ;

\ Formatted output
: U.        0 <# #S #> type space ;
: .         dup >r s>d dabs <# #S r> sign #> type space ;
: .R        >r dup >r s>d dabs <# #S r> sign #> r> over - spaces type ;

\ Redefine */ using double-width intermediate
\ SM/REM rounds toward zero, as / and /MOD do.
: */MOD     >r m* r> sm/rem ;
: */        */mod nip ;

\ Memory operations
: CHAR+     1+ ;
: CHARS     ;
: ALIGN     here 7 + -8 and here - allot ;
: ALIGNED   7 + -8 and ;

\ Character helpers
\ CHAR ( "name" -- c )  first character of the next word; 0 if there is no next
\ word (so `char` with nothing after it does not fetch a stray address). Note:
\ CHAR parses at run time — inside a definition use [CHAR] to bake in a literal.
: CHAR      parse-word if c@ else drop 0 then ;

\ +TO ( n "name" -- ) — add to a VALUE or a local: `1 +to Count` is
\ `Count 1 + to Count`. Not in Forth 2012; an extension, spelled as gforth
\ spells it.
\
\ TO already knows how to resolve the name, store into a VALUE or a local,
\ compile the store when compiling, and report a name it cannot find — so +TO
\ does none of that itself. It parses the name only to FETCH the current
\ contents, rewinds >IN to where the name began, and hands the store to TO
\ untouched. Two things fall out of that: the unknown-name case needs no
\ message of its own (the fetch aborts with `? name`, exactly as a bare TO
\ would), and a VARIABLE is refused rather than quietly corrupted, because TO
\ refuses it.
\
\ The fetch goes through EVALUATE, not FIND, because a local is NOT in the
\ dictionary: the interpreter resolves it before it ever consults FIND, and
\ shadows a VALUE of the same name. FIND sees neither: a FIND-based fetch
\ compiles nothing for a local, and TO then stores the bare increment — wrong
\ numbers in silence.
\
\ IMMEDIATE because it parses: it has to run while the enclosing definition is
\ being compiled, not when that definition later runs. STATE then decides
\ whether the fetch and the + are performed now or compiled — which is why the
\ same word serves at the prompt and inside a colon definition.
: +to ( n "name" -- )
    >in @ >r
    parse-word dup if                            \ fetch now, or compile the fetch
        evaluate  state @ if  postpone +  else  +  then
    else  2drop  then                            \ no name: TO reports it
    r> >in !                                     \ rewind — TO re-parses the name
    postpone to ; immediate

\ System words
: ENVIRONMENT?  ( c-addr u -- false ) 2drop false ;

\ Helper: convert char to digit value, or -1 if invalid
: >DIGIT?   ( char -- n true | false )
            dup 48 < if drop false exit then
            dup 58 < if 48 - dup base @ < if true else drop false then exit then
            dup 65 < if drop false exit then
            dup 91 < if 55 - dup base @ < if true else drop false then exit then
            dup 97 < if drop false exit then
            dup 123 < if 87 - dup base @ < if true else drop false then exit then
            drop false ;

\ >NUMBER ( ud1 c-addr1 u1 -- ud2 c-addr2 u2 )
\ Convert string to number, accumulating into double ud.
\ Stack order: ( ud-lo ud-hi c-addr u ) with u on top.
\ Stops at first non-digit character.
: >NUMBER  ( ud-lo ud-hi c-addr u -- ud-lo' ud-hi' c-addr' u' )
    begin dup 0 > while
        over c@ >digit?
        0= if exit then             ( ud-lo ud-hi c-addr u digit )
        \ Stash c-addr and u on return stack, keep digit on data stack
        swap >r swap >r             ( ud-lo ud-hi digit  R: u c-addr )
        rot rot                     ( digit ud-lo ud-hi )
        swap >r                     ( digit ud-hi  R: u c-addr ud-lo )
        base @ *                    ( digit ud-hi*base )
        r> base @ um*               ( digit ud-hi*base prod-lo prod-hi )
        rot +                       ( digit prod-lo new-ud-hi )
        -rot +                      ( new-ud-hi new-ud-lo )
        swap                        ( new-ud-lo new-ud-hi )
        r> 1+ r> 1-                 ( new-ud-lo new-ud-hi c-addr+1 u-1 )
    repeat ;

\ ABORT" is defined further down, with S" and ." — its interpreting half needs
\ the same parser they do, and it cannot be used above that point.

\ (next-ch) ( -- char )  the next character of the input, or 256 at its end
: (next-ch)  >in @ source rot tuck > if  + c@  else  2drop 256  then ;

\ WORD ( char "<chars>ccc<char>" -- c-addr )
\ Skip leading delimiters, parse up to the next one, return a counted string
\ at HERE. A space stands for any white space, as it does for PARSE-WORD.
\ With another delimiter, the one space or tab that ends a name just read is
\ still in front of the text, and is dropped. Anywhere else, as when one word
\ runs WORD twice, a space in front is text.
: WORD
    dup 32 = if  drop parse-word  else
        (name-end?)  (next-ch) 33 <  and if  1 >in +!  then
        begin  dup (next-ch) =  while  1 >in +!  repeat
        parse
    then                            ( c-addr u )
    dup here c!                     \ store count at HERE
    here 1+ swap                    ( c-addr here+1 u )
    dup >r                          ( c-addr here+1 u  R: u )
    move                            \ copy string to HERE+1
    r> here 1+ + 0 swap c!         \ null-terminate (optional)
    here ;                          \ return counted string address

\ Core extension words
: WITHIN    over - >r - r> u< ;
: ERASE     0 fill ;
: U.R       >r 0 <# #S #> r> over - spaces type ;
\ Like U.R but padded with ZEROS, so fixed-width fields line up digit for
\ digit: colors as $RRGGBB, bitmap rows as 8 bits. Follows BASE (as #S does)
\ and leaves it alone; a number wider than the field prints in full.
: U.0R      >r 0 <# #S #> r> over -
            begin dup 0 > while [char] 0 emit 1- repeat drop  type ;
: HOLDS     begin dup 0 > while 1- 2dup + c@ hold repeat 2drop ;
\ The space that ends the name .( is dropped, as WORD drops it. Any other is text.
: .(        \ parse and print text up to the closing paren
            (name-end?)  (next-ch) 32 =  and if  1 >in +!  then
            [char] ) parse type ; immediate
\ S, appends the BYTES of a string at HERE — the third of `,` (a cell) and
\ `c,` (a byte). No count is stored and nothing is aligned: it lays text down
\ the way `c,` lays bytes, so a page of prose is one blob and `text` draws it
\ in one call (it honors an embedded 10). NL, is that newline. Take HERE
\ before and after if the length is wanted; ALIGN before any cell that follows.
: S,        ( c-addr u -- )  here over allot swap move ;
: NL,       ( -- )  10 c, ;

\ Defining words
\ The cell is COMMA'd, not ALLOTed, so a new variable reads 0. `allot` hands
\ back whatever the dictionary last held there — zeros in a fresh session, but
\ stale bytes after any rollback-and-replay (`reload`, `:e`, `delete`, a
\ marker), which is most of the module workflow. The standard leaves the
\ initial value undefined, so zero is a free promise to keep, and the one a
\ reader coming from BASIC expects.
: VARIABLE  create 0 , ;

\ Forth 2012 Double-Number pair. 2CONSTANT is the shape MARKER uses further
\ down -- body is [x1][x2], read back in that order. Both zero-init like
\ VARIABLE does, so a 2VARIABLE that is read before it is written answers 0 0
\ rather than whatever the dictionary last held.
\ 2CONSTANT is what lets a package capture where it lives, which it has to do
\ at LOAD time: (cur-src) is 0 once the file has finished loading, so `my-dir`
\ answers nothing at run time. A package that opens its own files later --
\ artwork, sounds -- writes `my-dir 2constant my-home` while it loads, and
\ joins onto that afterwards.
: 2CONSTANT ( x1 x2 "name" -- )
    create swap , ,
  does> ( body -- x1 x2 )  dup @ swap cell+ @ ;
: 2VARIABLE ( "name" -- )  create 0 , 0 , ;

\ BUFFER: names U bytes of dictionary space, cell-aligned as CREATE leaves them.
\ They are not cleared: a buffer can be large, and ERASE is there for one that
\ has to start out as zeros.
: BUFFER:   ( u "name" -- )  create allot ;

\ Standard alias for PARSE-WORD
: PARSE-NAME  parse-word ;

\ String words (17)
: /STRING   ( c-addr u n -- c-addr+n u-n ) rot over + -rot - ;
\ BOUNDS turns a string (or any address and size) into DO's limit and start,
\ so the loop's index is each address in turn. Not in the standard, but in
\ common use under this name with this meaning.
: BOUNDS    ( addr u -- addr+u addr ) over + swap ;
: -TRAILING ( c-addr u1 -- c-addr u2 )
            begin dup 0> while
                2dup + 1- c@ 32 <> if exit then
                1-
            repeat ;
: BLANK     ( c-addr u -- ) 32 fill ;
\ COMPARE: use variables to avoid deep stack juggling
variable (cmp-a1)  variable (cmp-u1)
variable (cmp-a2)  variable (cmp-u2)
: COMPARE   ( c-addr1 u1 c-addr2 u2 -- n )
    (cmp-u2) ! (cmp-a2) ! (cmp-u1) ! (cmp-a1) !
    (cmp-u1) @ (cmp-u2) @ min   ( min-len )
    0 ?do
        (cmp-a1) @ i + c@
        (cmp-a2) @ i + c@
        2dup <> if
            < if -1 else 1 then
            unloop exit
        then 2drop
    loop
    (cmp-u1) @ (cmp-u2) @
    2dup = if 2drop 0
    else < if -1 else 1 then then ;

\ Is a definition still being compiled? F_HIDDEN ($40) at nt+8, set by `:` and
\ cleared by `;`. Not STATE: `[` interprets inside an open definition, which is
\ exactly how an include gets attempted mid-definition in the first place.
: (def-open?) ( -- flag )  (latest@) 8 + c@ 64 and 0<> ;
\ Refuse to compile with nothing to compile into, as `]` does: it reports "no
\ definition is open" and drops the line.
: (need-def)  ( -- )  state @ (def-open?) or 0= if  ]  then ;

\ Interpreted S" and ." — STATE-smart redefinitions of the ASM primitives.
\ The ASM versions (xts captured below) are compile-only: they parse the
\ string, copy it to the string space, and compile its address and length.
\ These wrappers delegate to them when compiling and
\ add interpretation semantics: S" returns the string in one of two
\ alternating transient buffers (ANS 2012 — the string stays valid until
\ the second-next interpreted S"), ." types it immediately.
' s" constant (s"prim)
' ." constant (."prim)
256 constant (s"max)
create (s"bufs) (s"max) 2* allot
variable (s"flip)
: (s"buf)   ( -- a )  \ alternate halves of (s"bufs) on each use
    (s"flip) @ dup 0= (s"flip) !
    if (s"bufs) (s"max) + else (s"bufs) then ;
\ This is written longhand because ABORT" is not defined yet: it is
\ defined below these words, since its interpreting half needs (s"parse).
: (s"long)  ( -- )  ." interpreted string too long" cr -2 throw ;
: (s"copy)  ( c-addr u -- buf u )  \ copy string into a transient buffer
    dup (s"max) > if (s"long) then
    (s"buf) swap                ( c-addr buf u )
    dup >r over >r cmove r> r> ;
\ The space that ends the S" token itself is still in front of the text: skip
\ it before PARSE, as WORD does, and as the ASM versions do. Anywhere else, as
\ when one word runs S" twice, a space in front is text.
: (s"parse) ( "ccc<quote>" -- c-addr u )
    (name-end?)  (next-ch) 32 =  and if  1 >in +!  then
    [char] " parse ;
\ (waits) marks the newest word as one that sees to the compiler's waiting items
\ itself (F2_WAITS in core.s): what it compiles is numbers, and they may wait.
: (waits)  ( -- )  (latest@) 9 + dup c@ 128 or swap c! ;
: s"    ( Compiling: the string's address and length. Interpreting: -- c-addr u )
    state @ if (s"prim) execute else (s"parse) (s"copy) then ; immediate (waits)
: ."    ( Compiling: the same, and TYPE. Interpreting: type now )
    state @ if (."prim) execute else (s"parse) type then ; immediate

\ S\" is S" with escapes. The text is translated as it is parsed, since a \" in
\ it does not end it, into a buffer of (esc-max) bytes at (esc-a). Interpreting,
\ that is one of the two S" uses. Compiling, it is the free part of the string
\ space, and (string,) takes the text from there.
\ An unknown escape is an error, so a slip like \d is not taken for text.
variable (esc-a)  variable (esc-u)  variable (esc-max)
: (esc,)    ( char -- )  \ append a character to the translated text
    (esc-u) @ (esc-max) @ < 0= if (s"long) then
    (esc-a) @ (esc-u) @ + c!  1 (esc-u) +! ;
: (take-ch) ( -- char )  \ parse one character, or 256 at the end of the input
    (next-ch)  dup 256 < if  1 >in +!  then ;
: (bad-esc) ( char -- )  ." bad escape: \" emit cr -2 throw ;
: (hex-ch)  ( -- n )  \ parse one hex digit
    base @ >r hex  (take-ch) >digit?  r> base !
    0= if  [char] x (bad-esc)  then ;
: (esc)     ( -- )  \ translate what follows a backslash
    (take-ch) case
        [char] a of   7 (esc,)  endof       [char] b of   8 (esc,)  endof
        [char] e of  27 (esc,)  endof       [char] f of  12 (esc,)  endof
        [char] l of  10 (esc,)  endof       [char] n of  10 (esc,)  endof
        [char] m of  13 (esc,)  10 (esc,)  endof
        [char] q of  34 (esc,)  endof       [char] r of  13 (esc,)  endof
        [char] t of   9 (esc,)  endof       [char] v of  11 (esc,)  endof
        [char] z of   0 (esc,)  endof       [char] " of  34 (esc,)  endof
        [char] \ of  92 (esc,)  endof
        [char] x of  (hex-ch) 16 *  (hex-ch) +  (esc,)  endof
        256 of  endof                       \ (s\"parse) sees the end too
        dup (bad-esc)
    endcase ;
: (s\"parse) ( c-addr max "ccc<quote>" -- c-addr u closed? )
    (esc-max) !  (esc-a) !  0 (esc-u) !
    (next-ch) 32 = if  1 >in +!  then
    begin  (take-ch)  dup 256 <> over 34 <> and  while
        dup 92 = if  drop (esc)  else  (esc,)  then
    repeat  34 =
    (esc-a) @ (esc-u) @  rot ;
\ (line-room) is where the text of a compiled string is put together, and how
\ much fits: as much as the line it comes from, since no text is longer than that.
: (line-room) ( -- c-addr u )  source nip dup (str-room) swap ;
\ (closed) hands a string with no closing quote to the primitive, which finds
\ itself at the end of the input and reports it.
: (closed)  ( closed? -- )  0= if  (s"prim) execute  then ;
: (s\",)    ( "ccc<quote>" -- )  (need-def)
    (line-room) (s\"parse) (closed) (string,) ;
: s\"       ( Compiling: its address and length. Interpreting: -- c-addr u )
    state @ if  (s\",)  else  (s"buf) (s"max) (s\"parse) drop  then ; immediate (waits)

\ C" ( "ccc<quote>" -- )  Run time: ( -- c-addr )  A counted string: the count
\ and the text go to the string space as one text, and its address is compiled.
\ Nothing here depends on STATE, so a postponed one compiles too.
: c"        ( Compiling: "ccc<quote>" -- )  (need-def)
    (s"parse)                               ( c-addr u )
    2dup + source + <> (closed)             \ it stopped at a quote, not the end
    dup 255 > if  ." counted string too long" cr -2 throw  then
    (line-room) drop >r
    dup r@ c!  tuck r@ 1+ swap move         ( u )
    r> swap 1+ (str,)  postpone literal ; immediate (waits)
(latest@) 8 +  dup c@ 32 or  swap c!        \ compile-only

\ ABORT" ( flag "ccc" -- )  IMMEDIATE
\ If flag is true, print the message and -2 THROW (the standard ABORT" code,
\ distinguishable from plain abort's -1 in a catch handler).
\ Deviation: the message prints at throw time, not via the handler.
\
\ STATE-smart for the same reason S" and ." are, and defined here rather than
\ with the other core words because the interpreting branch needs (s"parse).
\ Being merely IMMEDIATE with no interpreting branch, it used to be a silent
\ no-op outside a definition: it ran, POSTPONEd its code into the dictionary
\ where nothing would ever call it, and returned without even consuming its
\ flag. `addr ior` from ALLOCATE then reached the next word intact, so the
\ everyday `allocate abort" out of memory" value buf` at the top of a file
\ bound the IOR and orphaned the address.
\
\ Both branches parse the string, so the rest of the line is consumed whether
\ the flag was true or not.
: (abort",) ( Compiling: "ccc" -- )
    (need-def)  postpone if  (s"prim) execute  postpone type  postpone cr
    -2 postpone literal  postpone throw  postpone then ;
: ABORT"  state @ if  (abort",)
    else
        (s"parse) rot if type cr -2 throw else 2drop then
    then ; immediate

\ POSTPONE of S" S\" ." and ABORT". They choose by STATE when they run, but a
\ postponed one has to compile whatever STATE is then: between [ and ] it is 0
\ with a definition open. So POSTPONE lays down a call to the compiling half
\ alone. The table pairs each word with that half, and a 0 ends it.
\ Every other word is left to the primitive, and so is a name that is not
\ found, which it reports.
: (s",)  ( "ccc<quote>" -- )  (need-def) (s"prim) execute ;
: (.",)  ( "ccc<quote>" -- )  (need-def) (."prim) execute ;
create (comp-halves)  ' s" , ' (s",) ,  ' ." , ' (.",) ,
    ' s\" , ' (s\",) ,  ' abort" , ' (abort",) ,  0 ,
: (comp-half)  ( xt -- xt' | 0 )
    (comp-halves) begin  dup @  while
        2dup @ = if  nip cell+ @ exit  then
        2 cells +
    repeat  2drop 0 ;
' postpone constant (postpone-prim)
: postpone  ( "name" -- )
    >in @  parse-word find if           ( in xt )
        (comp-half) ?dup if  nip compile, exit  then
    else  2drop  then                   ( in )
    >in !  (postpone-prim) execute ; immediate
(latest@) 8 +  dup c@ 32 or  swap c!    \ compile-only, like the primitive

\ [COMPILE] of an ordinary word compiles it, and of any other is POSTPONE.
\ POSTPONE reports a name that is not found.
: [compile]  ( "name" -- )
    >in @  parse-word find              ( in xt n | in c-addr u 0 )
    dup 0< if  drop nip compile, exit  then
    if  drop  else  2drop  then
    >in !  ['] postpone execute ; immediate
(latest@) 8 +  dup c@ 32 or  swap c!    \ compile-only, like POSTPONE

\ Programming-Tools words (15)
: ?     ( a-addr -- ) @ . ;

\ Base-aware .S: the asm primitive's printer hard-codes decimal; this one
\ follows BASE like the redefined `.` (so `binary 110 .s` shows 110 — the
\ <depth> tag follows BASE too). Same format as the primitive: <depth>,
\ then the stack bottom to top.
: .S    [char] < emit depth 0 u.r [char] > emit space
        depth 0> if depth 0 do  depth i - 1- pick .  loop then ;

\ Hex output helpers for DUMP
: H.2   ( u -- ) base @ >r hex
        0 <# # # #> type
        r> base ! ;

: H.ADDR ( u -- ) base @ >r hex
        0 <# # # # # # # # # #> type
        r> base ! ;

\ DUMP uses variables to keep the logic simple
variable (dump-addr)  variable (dump-len)
: DUMP  ( addr u -- )
        (dump-len) ! (dump-addr) !
        begin (dump-len) @ 0 > while
            (dump-addr) @ h.addr ." : "
            (dump-len) @ 16 min   ( n -- bytes this row )
            dup 0 do (dump-addr) @ i + c@ h.2 space loop
            dup 16 < if 16 over - 0 do ."    " loop then
            ."  |"
            dup 0 do
                (dump-addr) @ i + c@ dup 32 < over 126 > or
                if drop 46 then emit
            loop
            ." |" cr
            dup (dump-addr) @ + (dump-addr) !
            negate (dump-len) @ + (dump-len) !
        repeat ;

\ Key constants (abstract codes matching platform_key escape parsing)
27  constant KEY_ESCAPE
129 constant KEY_UP
130 constant KEY_DOWN
131 constant KEY_RIGHT
132 constant KEY_LEFT

\ Random number generator: splitmix64 (Steele/Lea/Flood). The state is a plain
\ counter advanced by a fixed odd constant, and the OUTPUT is that counter run
\ through two multiply-xorshift mixing rounds. Two properties earn it its place
\ over the xorshift64 that came before:
\
\   * Every seed works, 0 included. xorshift64 has a fixed point at 0 — the
\     state stays there and every draw is 0 forever — so `0 seed !`, the
\     obvious thing to type after reading "store a known value to make runs
\     repeatable", killed the generator. That needed a special case here and a
\     paragraph of explanation in `help random`. splitmix64 has no bad state,
\     so both are gone.
\   * The bits of one output are independent of each other. xorshift64 is
\     F2-linear: its 64 output bits are linear combinations, which is
\     invisible while you take a couple of bits per draw and fatal the moment
\     you slice one draw into several numbers. examples/dice.fs packs 32
\     two-bit rolls into one value and got a tail ~50% too heavy that way,
\     while matching bit-for-bit on the mean and the standard deviation.
\
\ The previous generator before that was an LCG, which returned its raw state:
\ the LOW bits have tiny periods (bit 0 simply alternates) and rnd's mod reads
\ exactly those, so `2 rnd` flip-flopped.
\
\ Seeded from the kernel, not the clock. ms@ alone gave two processes started
\ in the same millisecond the SAME stream — 200 parallel launches produced 87
\ distinct first values. entropy fails closed (early boot, or a kernel without
\ getrandom), so the clock remains the fallback rather than the plan.
\
\ `seed` is NOT a variable here: it is a per-thread cell in TLS, pushed by an
\ ASM word (see `seed` in core.s). One shared cell was both wrong and slow --
\ two threads read-modify-write it, so they draw from a single interleaved
\ stream and lose updates, and the contended cache line ran 4 threads 4x slower
\ than 1. Workers are seeded by the thread trampoline; this seeds the REPL's own
\ copy, whose .tdata image is 0 -- which splitmix64 is perfectly happy with.
\ In a definition because `if` is compile-only: this line runs as core.fs loads.
: (reseed) ( -- )  entropy if drop ms@ then  seed ! ;
(reseed)
: random ( -- n )
    seed @ $9E3779B97F4A7C15 +  dup seed !
    dup 30 rshift xor  $BF58476D1CE4E5B9 *
    dup 27 rshift xor  $94D049BB133111EB *
    dup 31 rshift xor ;
: rnd    ( n -- 0..n-1 ) random swap mod abs ;

\ Double-Number words (8)
: D+    ( d1-lo d1-hi d2-lo d2-hi -- d3-lo d3-hi )
        rot + >r              ( d1-lo d2-lo  R: hi-sum )
        over + dup rot u< if r> 1+ else r> then ;
: D-    ( d1 d2 -- d3 ) dnegate d+ ;
: D0=   ( d -- flag ) or 0= ;
: D0<   ( d -- flag ) nip 0< ;
: D=    ( d1 d2 -- flag ) d- d0= ;
: D<    ( d1 d2 -- flag ) d- d0< ;
: D.    ( d -- ) dup >r dabs <# #s r> sign #> type space ;

\ File-output words. A fileid is an abstract handle whose values the
\ platform layer defines and consumes (identity with the OS fd on POSIX
\ backends); these three are the standard streams every backend provides.
0 constant stdin
1 constant stdout
2 constant stderr

\ WRITE-FILE ( c-addr u fileid -- ior ) is an ASM primitive in core.s.
\ WRITE-LINE writes the string then a single newline to the same fileid,
\ returning the ior of the first write that fails (0 if both succeed).
create (write-nl) 10 c,
: write-line ( c-addr u fileid -- ior )
        dup >r write-file ?dup if r> drop exit then
        (write-nl) 1 r> write-file ;

\ READ-LINE ( c-addr u1 fileid -- u2 flag ior )
\ Reads one line from fileid into c-addr, one byte at a time via READ-FILE,
\ always reading through the line terminator so every call returns exactly one
\ line. At most u1 characters are stored (u2 <= u1); the terminator (LF, with a
\ CR immediately before it removed so CRLF text reads cleanly) is consumed but
\ not stored. flag is false only at end of file with nothing read, true
\ otherwise; ior = 0 (incl. normal EOF) or a positive errno.
\
\ A line longer than u1 fills the buffer, then the remaining characters of that
\ line are read and discarded, so the next call starts at the following line.
\ (One read-line = one line; an over-long line is truncated, not continued — a
\ deliberate choice over the ANS "return the rest next call" behavior.) No state
\ is kept between calls, so reading several files or reused fds is always safe.
\ One read() syscall per byte — the price of statelessness, and why the docs
\ browser (which scans the whole corpus per lookup) reads through its own
\ buffered (bl-line) instead. Fine for everything else that reads a line or
\ two; a caller that must stay stateless (pipes, interleaved fds) stays here.
variable (rl-fid)                       \ open file id
variable (rl-buf)                       \ buffer base address
variable (rl-max)                       \ buffer size (u1)
create   (rl-ch) 1 allot                \ 1-byte scratch for each read
: read-line ( c-addr u1 fileid -- u2 flag ior )
        (rl-fid) ! (rl-max) ! (rl-buf) !
        0                               ( count )
        begin
            (rl-ch) 1 (rl-fid) @ read-file   ( count u2 ior )
            ?dup if                     \ I/O error
                >r drop                 ( count ; ior on R )
                dup 0> r> exit          ( count flag ior )
            then
            0= if                       \ u2 = 0 → end of file
                dup 0> 0 exit           ( count flag ior )
            then
            (rl-ch) c@                  ( count ch )
            dup 10 = if                 \ LF → end of line
                drop                    ( count )
                dup 0> if               \ strip a trailing CR if present
                    dup 1- (rl-buf) @ + c@ 13 = if 1- then
                then
                true 0 exit             ( count flag ior )
            then
            over (rl-max) @ < if        \ room left? store it; else discard
                over (rl-buf) @ + c!  1+    ( count+1 )
            else
                drop                    ( count )  \ buffer full: drop the char
            then
        again ;

\ File-access methods (fam): backend-neutral access codes passed to
\ OPEN-FILE / CREATE-FILE — 0=read 1=write 2=read/write. The platform layer
\ translates them to native open() flags (see Platform_Layer.md); BIN is a
\ no-op (no text/binary distinction on Linux).
0 constant r/o
1 constant w/o
2 constant r/w
: bin ( fam1 -- fam2 ) ;

\ ===== Dynamic memory: ANS MEMORY wordset =====
\ A heap separate from the dictionary, one mmap per allocation. Each block has
\ a one-cell header at its mmap base recording the mapped length (so FREE /
\ RESIZE know how much to unmap); the address handed to the caller is
\ base + 1 cell, still cell-aligned. The heap is data-only (no execute).
\ Allocations are page-granular, so this suits a few large buffers rather than
\ many tiny ones; the interface can be re-backed by a finer allocator later.

\ The "invalid argument" ior these words synthesize for rejects. The value
\ matches the backend's errno (Linux EINVAL) because real platform failures
\ surface their errno as the ior — see Platform_Layer.md "Return-value
\ contract". Callers must treat ior magnitudes as opaque (test zero/non-zero).
22 constant EINVAL

\ ALLOCATE ( u -- a-addr ior )  reserve u bytes; ior 0 on success. A zero-size
\ request is rejected with a non-zero ior (no allocation), matching gforth. So
\ is one within a cell of 2^64: with the header it would come round to a few
\ bytes, which the system would grant. Its ior is 12, ENOMEM, which is what
\ the system says of any other size it cannot give.
: allocate ( u -- a-addr ior )
    dup 0= if  drop 0 EINVAL exit  then   \ reject 0 bytes; nothing mapped
    cell+ dup cell u< if  drop 0 12 exit  then        \ u + header wrapped
    dup (mmap-anon)                   ( total addr )  \ map header + payload
    dup 0< if  nip negate 0 swap exit  then           ( 0 errno )  \ mmap failed
    tuck !                            ( base )  \ stash total length in header
    cell+ 0 ;                         ( a-addr 0 )

\ FREE ( a-addr -- ior )  return a block from ALLOCATE/RESIZE to the system.
\ Freeing a null a-addr SUCCEEDS and does nothing -- matching C's free(NULL)
\ and gforth. It is never a dereference: the header at a-addr - cell is only
\ read once the address is known non-null.
\ Why success rather than an error: a second FREE of a live block is fatal
\ (munmap unmaps a region something else may now own), and the idiom that
\ prevents it is "free, then zero the variable". Erroring on null would make
\ that idiom fail the moment cleanup runs twice -- a module stopped twice, a
\ teardown after a failed startup -- so the error would punish the one habit
\ that avoids the fatal bug. RESIZE keeps its null rejection: there is no
\ equivalent idiom asking for it, and a null that quietly becomes a fresh
\ block hides a real mistake.
: free ( a-addr -- ior )
    dup 0= if  drop 0 exit  then      \ free(NULL) succeeds; never deref
    1 cells -                         ( base )  \ step back to the header
    dup @ (munmap)                    ( n )    \ unmap base for its stored length
    negate ;                          \ 0 stays 0; -errno → positive ior

\ RESIZE ( a-addr1 u -- a-addr2 ior )  change a block's size, preserving its
\ contents up to the smaller of old/new. May move the block. On failure the
\ original block is unchanged and a-addr2 = a-addr1. A null a-addr1 is rejected
\ with a non-zero ior (it would otherwise deref a wild header).
: resize ( a-addr1 u -- a-addr2 ior )
    over 0= if  drop EINVAL exit  then  ( 0 ior )  \ reject null a-addr1
    over 1 cells - @ 1 cells -        ( a1 u olduser )  \ old payload byte count
    over min >r                       ( a1 u )  \ R: bytes to copy = min(u,old)
    dup allocate                      ( a1 u a2 ior )
    ?dup if                           \ allocate failed → keep original
        >r 2drop r> r> drop exit      ( a1 ior )
    then
    nip 2dup r> move                  ( a1 a2 )  \ copy payload into new block
    swap free ;                       ( a2 ior )  \ release old; ior from FREE

\ ===== Dictionary restore points: MARKER =====
\ MARKER <name> defines <name> as a word that, when executed, puts the dictionary
\ back to where it was just before the marker — forgetting <name> and every
\ definition made after it, and reclaiming the space they and their strings took.
\ The modern replacement for FORGET; handy for an edit/compile/run loop.
\
\ Its body is a dictionary record (core.s), taken *before* CREATE builds the
\ marker's own header. Executing the marker hands that to (dict-restore); its own
\ header, record and code are then above the pointers, and the next word overwrites
\ them.
create (mark-rec)  (dict-record) allot
: marker ( "name" -- )
    (mark-rec) (dict-save)
    create  (mark-rec) here  (dict-record) dup allot  move
  does> ( body -- )  (dict-restore) ;

\ ===== Session persistence (SAVE) =====
\ Capture the source text of interactive definitions into a heap-backed log,
\ which SAVE writes to session.fs. At startup an interactive session seeds the
\ log from an existing session.fs and re-INCLUDEs it. The asm REPL drives this
\ through hook words registered with (hook!) (0=boot 1=line 2=reset, and
\ 5=refill for a line that REFILL is about to replace).
\
\ A buffer is a 3-cell struct: [ addr  len  cap ]. addr is a heap block (0 until
\ first use), len the bytes in use, cap the bytes allocated. It doubles on grow.

64 constant (buf-min)
variable (ap-len)                       \ scratch: byte count for (buf-append)

: (buf-ensure) ( n buf -- )             \ ensure room for n more bytes
    >r                                  ( n )                  \ R: buf
    r@ cell+ @ +                        ( need = len + n )
    r@ 2 cells + @                      ( need cap )
    2dup u> 0= if  2drop r> drop exit  then    \ cap >= need → already room
    drop                                ( need )
    r@ 2 cells + @ 2* max               ( newcap )  \ = max of need and 2*cap
    (buf-min) max                       ( newcap )
    r@ @ 0= if                          \ no block yet → allocate
        dup allocate  abort" SAVE: out of memory"   ( newcap a )
        r@ !
    else                                \ grow existing block
        r@ @ over resize  abort" SAVE: out of memory"  ( newcap a2 )
        r@ !
    then
    r@ 2 cells + !                      \ buf.cap = newcap
    r> drop ;

: (buf-append) ( c-addr u buf -- )      \ append u bytes to the buffer
    >r                                  ( c-addr u )           \ R: buf
    dup (ap-len) !                      \ remember u (move consumes it)
    r@ (buf-ensure)                     ( c-addr )
    r@ @ r@ cell+ @ +                   ( c-addr dest = addr+len )
    (ap-len) @ move                     ( )
    (ap-len) @ r@ cell+ +!             \ buf.len += u
    r> drop ;

: (buf-append-buf) ( src dst -- )       \ append all of src's bytes to dst
    >r  dup @ swap cell+ @  r> (buf-append) ;

: (buf-reset) ( buf -- )  0 swap cell+ ! ;   \ keep the allocation, length := 0

\ The two live buffers and the capture bookkeeping.
create (log)  3 cells allot             \ accumulated definitions (seed + session)
create (pend) 3 cells allot             \ lines of the definition being entered
variable (cap-latest)                   \ LATEST at the start of the pending group
variable (cap-used)                     \ (dict-used) likewise: a line that made it
                                        \ grow changed the dictionary, so it is
                                        \ module state even if it defined no word
\ A number that goes up by every byte laid down, whichever region it goes to. Only
\ the difference between two of them means anything.
: (dict-used) ( -- n )  here (code-here) + (header-here) + ;
variable (skip-capture)                 \ one-shot: skip logging the next line (RELOAD)
variable (ce-armed)  0 (ce-armed) !     \ a :e group is being typed: on completion,
variable (ce-hook)   0 (ce-hook) !      \ run (ce-hook) — splice + reload (set near EOF)
variable (dirty)                        \ true = the log holds changes SAVE hasn't written
variable (cap-assign)                   \ this line ran a direct TO/IS (read from (assign?))
variable (cap-keep)                     \ this line ran KEEP (set by `keep`, below);
                                        \ folded into (cap-assign) by (capture-line),
                                        \ since both mean "log it anyway"
variable (session-on)                   \ true only after (session-init) ran — i.e.
                                        \ an interactive session (scopes SAVE/RELOAD)
variable (hook-busy)                    \ an ON-START/ON-STOP hook is running; declared
                                        \ here because (capture-reset) clears it (see
                                        \ (mod-hook), below, for what it guards)
variable (dp-mode)                      \ nonzero: dep words report, do not act
variable (boot?)                        \ this load STARTS the program (boot or LOAD)
                                        \ rather than re-running it; read by BOOTING?
                                        \ and cleared once ON-START has had it —
                                        \ (capture-reset) clears a stuck one too
create (nl) 10 c,                       \ a single newline byte

\ SEE directory: an index over (log) so SEE can show a word's source. Each
\ captured group adds one fixed 3-cell record — [log-off, log-len, xt] — to
\ (dir), where xt is the execution token FIND returns for the just-defined word.
\ SEE keys off the live word's xt (not its name), so it always shows the source
\ of the definition that is actually in force: a redefinition shadows the older
\ source, and a definition forgotten by -session or a marker — which restores an
\ older same-named word — never matches, so no stale source is shown. (dir)
\ tracks (log)'s lifecycle (reset together in (seed-log)), so SEE covers words
\ defined interactively this session (seeded/reloaded definitions live in
\ session.fs, editable on disk).
create (dir)     3 cells allot          \ cell buffer: 3-cell records (see above)
create (dir-rec) 3 cells allot          \ scratch: one record being built

\ entry → the execution token FIND returns: load the CodePtr at the aligned
\ offset align8(10 + name-len) past the entry. Mirrors FIND's xt calculation.
: (xt-of) ( entry -- xt )
    dup 8 + c@ 31 and  10 +  7 + -8 and  +  @ ;

\ (dir-add): record one captured group. entry = a header just linked.
: (dir-add) ( log-off log-len entry -- )
    (xt-of)                             ( log-off log-len xt )
    (dir-rec) 2 cells + !               \ rec[2] = xt
    (dir-rec) cell+ !                   \ rec[1] = log-len
    (dir-rec) !                         \ rec[0] = log-off
    (dir-rec) 3 cells (dir) (buf-append) ;  \ append the 24-byte record

\ (dir-add-group): index EVERY word newly defined in this group, not just the
\ last. Walk the list of the dictionary (link is the first cell of each header)
\ from the new LATEST back to the group's baseline, adding a SEE record — sharing
\ this group's log span — for each new header. Without this, a line that defines
\ several words (": a ;  : b ;") would index only the final one, so SEE would
\ miss the earlier, valid definitions.
variable (dg-off)  variable (dg-len)  variable (dg-stop)
: (dir-add-group) ( log-off log-len old-latest new-latest -- )
    >r  (dg-stop) !  (dg-len) !  (dg-off) !   ( )   \ R: new-latest = walk cursor
    r>
    begin  dup (dg-stop) @ u>  while          ( entry )   \ newer than the baseline
        (dg-off) @ (dg-len) @  2 pick (dir-add)
        @                                      \ follow link to the previous header
    repeat  drop ;

\ (cap-dirty): the group just logged is work SAVE has not written -- with one
\ exception. In a scratch session (no current file) a line that is nothing but
\ `require <file>` is logged, so a later `save <name>` still writes it, but it
\ is not counted as unsaved work: loading a library to use it once should not
\ end the session on "unsaved changes -- save first?", a question with no file
\ to save into. With a current file the line counts like any other: there it
\ is a change to the module, and `:e` must save it before it reloads.
variable (cur-file-len)                 \ length of (cur-file), below; 0 = no file
: (skip-ws)  ( c-addr u -- c-addr' u' )
    begin  dup if  over c@ bl 1+ <  else  false  then  while  1 /string  repeat ;
: (skip-tok) ( c-addr u -- c-addr' u' )
    begin  dup if  over c@ bl >  else  false  then  while  1 /string  repeat ;
: (bare-require?) ( c-addr u -- f )     \ exactly two tokens, the first REQUIRE
    (skip-ws)  2dup (skip-tok)          ( a u a' u' )
    2swap 2 pick - 7 <> if  drop 2drop false exit  then     ( a' u' a )
    s" require"  0 do                   ( a' u' a ra )
        over i + c@ 32 or  over i + c@ <> if  2drop 2drop false unloop exit  then
    loop  2drop
    (skip-ws)  dup 0= if  2drop false exit  then            \ no file named
    (skip-tok) (skip-ws)  nip 0= ;                          \ and nothing after it
: (cap-dirty) ( -- )
    (cur-file-len) @ 0= if
        (pend) @ (pend) cell+ @ (bare-require?) if  exit  then
    then
    true (dirty) ! ;

\ (capture-refill): add a line, and its newline, to the group being entered.
\ The asm REFILL calls this with the line it is about to replace, so the group
\ keeps every line in the order it was typed; (capture-line) adds the last.
: (capture-refill) ( c-addr u -- )
    (pend) (buf-append)  (nl) 1 (pend) (buf-append) ;

\ (capture-line): the asm REPL calls this after each successfully interpreted
\ line, passing the current LATEST. Accumulate the line in (pend); when STATE
\ returns to interpret, decide whether the group defined a word — flush it to the
\ log — or not — discard it.
\
\ Two things make a line worth keeping. LATEST moving *forward* means a word was
\ defined, and that group is logged with SEE records. (dict-used) growing means
\ the line changed the dictionary without naming anything — rows of `,`/`c,`/`l,`
\ filling a CREATE'd table, an ALLOT, an ALIGN, the rest of a definition that an
\ earlier line left inside `[` — which is still module state a faithful replay
\ needs, so it is logged too (no SEE record: it defines nothing).
\ Before that second test existed, `create tbl` logged and the rows that filled
\ it did not, so SAVE wrote a bare CREATE and the data was silently gone.
\
\ Both tests are `u>`, so anything moving the pointers *backward* — a marker run,
\ -session — is still not captured. Lines that move nothing (transient actions:
\ printing, `sh`, `help`, the module verbs themselves) are still discarded, which
\ is what keeps a saved file clean; KEEP is the deliberate override for those.
\ RELOAD sets (skip-capture) so its own line is never logged either.
: (capture-line) ( c-addr u latest -- )
    (assign?)  (cap-keep) @ or  (cap-assign) !   \ read+clear the two "log it
    false (cap-keep) !                           \ anyway" flags: a direct TO/IS
                                                 \ ran this line, or KEEP did
    >r                                  ( c-addr u )   \ R: latest
    (capture-refill)                    \ append the raw line plus a newline
    state @ if  r> drop exit  then      \ still compiling → wait for more lines
    (skip-capture) @ if                 \ RELOAD etc.: discard, don't log
        false (skip-capture) !
        (dict-used) (cap-used) !
        (pend) (buf-reset)  r> (cap-latest) !  exit
    then
    r@ (cap-latest) @ u> if             \ LATEST moved forward → a word was defined
        (ce-armed) @ if                  \ the group is a :e mutation: splice + reload
            false (ce-armed) !           \ (the hook logs a fallback itself on failure)
            (ce-hook) @ ?dup if
                execute
                false (skip-capture) !   \ the hook's reload armed it for OUR line
                (pend) (buf-reset)  r> drop
                (dict-used) (cap-used) !
                (latest@) (cap-latest) !  exit
            then
        then
        (log) cell+ @  (pend) cell+ @    \ log-off (pre-flush) and group length
        (pend) (log) (buf-append-buf)    \ flush the group into the log FIRST, so an OOM
        (cap-latest) @  r@  (dir-add-group)  \ here aborts before any SEE record is
        (cap-dirty)
    else
        (cap-assign) @                  \ a direct TO/IS, or KEEP, ran; or...
        (dict-used) (cap-used) @ u> or  \ ...the line laid something down
    if                                  \ (a CREATE'd table's data rows)
        (pend) (log) (buf-append-buf)    \ persist the line (no SEE record)
        (cap-dirty)
    then then                           \ otherwise discard (transient line)
    (pend) (buf-reset)                  \ clear pending
    r> drop                             \ done with the latest param
    (dict-used) (cap-used) !            \ baselines = what is used now...
    (latest@) (cap-latest) ! ;          \ ...and LATEST

\ (capture-reset): called at the top of the REPL loop with the current LATEST.
\ Drops a pending partial definition left behind by a line error or fault (only
\ when not compiling), and resyncs the LATEST baseline. Also clears a stuck
\ (skip-capture): RELOAD sets that one-shot flag and expects the next
\ (capture-line) to consume it, but if RELOAD aborts/faults first (e.g. an
\ out-of-memory in seed-log) that never happens — so clear it here, else the
\ next real definition would be silently not captured.
: (capture-reset) ( latest -- )
    false (skip-capture) !
    (assign?) drop                      \ clear a stale assign flag from an errored line
    false (cap-keep) !                  \ ...and a KEEP that never reached (capture-line)
    false (hook-busy) !                 \ ...and a hook that faulted past its CATCH
    false (boot?) !                     \ ...and a boot flag a faulted load never retired
    false (dp-mode) !                   \ ...and a dep scan that never finished
    state @ if  drop exit  then         \ mid-definition: keep pending AND a :e arm
    false (ce-armed) !                  \ a :e whose definition errored is disarmed
    (pend) cell+ @ if  (pend) (buf-reset)  then
    (dict-used) (cap-used) !            \ resync both baselines (an errored line
    (cap-latest) ! ;                    \ may have laid something down first)

: (slurp-into-log) ( fileid -- )        \ append a whole file to the log
    >r
    begin
        4096 (log) (buf-ensure)
        (log) @ (log) cell+ @ +         ( dest = addr+len )
        4096 r@ read-file               ( u2 ior )
        abort" SAVE: read error"        ( u2 )
        dup 0= if  drop r> drop exit  then    \ end of file
        (log) cell+ +!                  \ log.len += u2
    again ;

\ Named-file persistence (replaces the old fixed session.fs). Your interactive
\ definitions accumulate in the capture log; SAVE <name> writes that log to
\ <name> in the current directory, and `basicforth <name>` loads <name> and
\ seeds the log from it so you can keep editing and SAVE it back. Files are
\ explicit and cwd-relative — there is no magic session.fs.
1024 constant (cf-max)
create (cur-file) (cf-max) allot         \ ABSOLUTE path of the current file (0 len = none)
                                         \ (its length, (cur-file-len), is declared
                                         \ with the capture bookkeeping above)
: (cur-file@) ( -- c-addr u )  (cur-file) (cur-file-len) @ ;

\ Generic "append at a write pointer" buffer builder (also used by the ~ expansion
\ in the shell words below).
variable (sp-end)                        \ write pointer while building a buffer
: (sp-add) ( c-addr u -- )               \ append u bytes at (sp-end)
    dup >r  (sp-end) @  swap  cmove       \ cmove( src dest u )
    r> (sp-end) +! ;

\ ===== User package directories =====
\ ~/.basicforth/lib joins the file search path, and two docs directories join
\ the help path, so a package installed there is REQUIRE-able and answers `help`
\ from any directory. The root is $BASICFORTH_PACKAGES, else $HOME/.basicforth; with
\ neither set the mechanism sits out entirely, which is what leaves a run under
\ `env -i` -- and every test suite -- unaffected.
\
\ APPENDED, never prepended. A bundled library, help topic or lesson is found
\ first, so an installed package cannot shadow one; CWD is still searched ahead
\ of both, so a deliberate local override still works. One rule for code and
\ docs alike.
\
\ TWO docs directories, because the help system reads a directory's ROLE from
\ its basename: a dir named Tutorials holds lessons and is skipped by help's
\ topic listing, anything else is a reference section shown under that name.
\ A single flat docs/ would have appeared in `help` as a section called "docs"
\ and could never have carried a lesson at all.
\
\ The reference dir is "Packages" rather than a mirror of our own three section
\ names. Mirroring was tried and the output settled it: bare `help` iterates
\ DIRECTORIES, so a second dir named Language-Reference printed that heading a
\ second time and read as a bug. A section of its own also attributes what it
\ lists, which matters because a topic collision APPENDS rather than shadows --
\ `help sound` can print a bundled page and an installed one, and you want to
\ see which is which. Package pages therefore take the Language-Reference
\ shape, `## word ( stack )`, not the single-word Guides shape.
\
\ ----- why this is HERE, and shaped like this -----
\ `include core.fs` re-runs this entire file into the same dictionary, so
\ anything permanent here is paid for TWICE. The regions have room for that many
\ times over (src/config.inc). When code and data shared 256 KB it left about
\ 3200 bytes, and what is here still has the shape that asked for:
\
\   * The buffers are ALLOCATEd, not ALLOTted. 2816 bytes of ALLOT broke it
\     outright. They must outlive this file anyway, since (forth-path!) and
\     (docs-path!) are handed them UNCOPIED -- PAD would not do.
\   * The ~14 words below are startup machinery with no runtime role, so they
\     live inside a MARKER and are forgotten once they have run. That leaves
\     HERE where it was but NOT the bytes above it, so the reclaimed span is
\     erased too: a fresh session had always found that space clean, and the
\     suite asserts it (`here 16 dump`).
\   * They are defined HERE, mid-file, rather than at the end where they belong
\     topically. The marker fixes the FINAL cost but not the PEAK, and at the
\     end of a second load the peak was 3374 bytes against 3270 available. Here
\     a second load has barely started and there is over 100 KB spare. The only
\     non-primitive this needs is (sp-add), defined just above.
\ The lessons directory, named ONCE. Its basename is behavior rather than
\ decoration -- the help system reads a docs directory's ROLE from it (see
\ above). So the name is both a path appended to BASICFORTH_DOCS below and the
\ test (lessons?) makes four times further down; deriving the second from the
\ first is what stops the two drifting apart.
\ OUTSIDE the marker deliberately: everything below is startup machinery that
\ is forgotten once it has run, and (lessons?) needs this at runtime.
: (lessons-sub) ( -- c-addr u )  s" docs/Tutorials" ;

marker (-ud-)
1024 constant (ud-max)
160  constant (ud-rootmax)      \ a longer root is REFUSED, not truncated: the
                                \ include search silently SKIPS a segment whose
                                \ "<seg>/<name>" exceeds 511 bytes, so an
                                \ over-long root would fail later with nothing
                                \ left to explain it
\ Four buffers carved from one heap block (see above). A session with no package
\ root never allocates it at all.
variable (ud-path)  variable (ud-docs)  \ the rebuilt BASICFORTH_PATH / _DOCS
variable (ud-try)                       \ scratch: one candidate directory
variable (ud-rbuf)                      \ a derived $HOME/.basicforth
variable (ud-ra)  variable (ud-ru)      \ the root
variable (ud-dst) variable (ud-n)       \ buffer being built, and bytes used
variable (ud-fit)                       \ false once something did not fit
variable (ud-any)                       \ did we actually append anything?
variable (ud-took)                      \ did either setter take our block?

: (ud-dir?) ( c-addr u -- flag )        \ does this directory open?
    r/o open-file if  drop false  else  close-file drop true  then ;
: (ud-cat) ( c-addr u -- )              \ append to the buffer being built
    (ud-n) @ over + (ud-max) > if  2drop  false (ud-fit) !  exit  then
    dup >r  (ud-dst) @ (ud-n) @ +  swap cmove  r> (ud-n) +! ;
\ One heap block, carved into the four buffers.
: (ud-alloc) ( -- flag )
    (ud-max) 2* 512 + 256 + allocate if  drop false exit  then   ( a )
    dup                     (ud-path) !
    dup (ud-max) +          (ud-docs) !
    dup (ud-max) 2* +       (ud-try)  !
        (ud-max) 2* 512 + + (ud-rbuf) !
    true ;
\ Is there any root to go looking for? Asked before allocating, so a session
\ with neither variable set never touches the heap.
: (ud-wanted?) ( -- flag )
    s" BASICFORTH_PACKAGES" getenv nip if  true exit  then
    (home-dir) nip 0<> ;
: (ud-begin) ( buf old-a old-u -- )     \ start from the current value
    rot (ud-dst) !  0 (ud-n) !  true (ud-fit) !  (ud-cat) ;
: (ud-try$) ( -- c-addr u )  (ud-try) @ (sp-end) @ over - ;
\ Is this directory already in the value being built? `include core.fs` runs
\ (user-dirs) a SECOND time, and without this it appends the same directories
\ again and orphans the heap block the old value pointed into. A plain scan:
\ the candidate is an absolute path carrying the root, so a coincidental match
\ is not a thing that happens.
: (ud-has?) ( c-addr u -- flag )
    dup (ud-n) @ > if  2drop  false exit  then
    (ud-n) @ over - 1+                  ( c-addr u limit )
    0 ?do
        2dup (ud-dst) @ i + over compare 0= if
            2drop true unloop exit  then
    loop
    2drop false ;
: (ud-append) ( sub-a sub-u -- )        \ add "<root>/<sub>" if it is really there
    \ (sp-add) does not bound-check, so (ud-try)'s 512 bytes are guaranteed by
    \ (ud-rootmax) instead: (user-dirs) refuses a root over 160 BEFORE calling
    \ this, and the longest sub below is 22. Move that check and this overflows.
    (ud-try) @ (sp-end) !
    (ud-ra) @ (ud-ru) @ (sp-add)  s" /" (sp-add)  (sp-add)
    (ud-try$) (ud-dir?) 0= if  exit  then
    (ud-try$) (ud-has?) if  exit  then
    (ud-n) @ if  s" :" (ud-cat)  then
    (ud-try$) (ud-cat)  true (ud-any) ! ;

\ $BASICFORTH_PACKAGES wins; otherwise $HOME/.basicforth, built into our own buffer
\ because (home-dir) points into the environment and the tail is ours.
: (ud-root?) ( -- flag )
    s" BASICFORTH_PACKAGES" getenv  dup if  (ud-ru) !  (ud-ra) !  true exit  then
    2drop
    (home-dir) dup 0= if  2drop false exit  then        ( h-a h-u )
    dup 12 + 256 > if  2drop false exit  then           \ + "/.basicforth"
    (ud-rbuf) @ (sp-end) !
    (sp-add)  s" /.basicforth" (sp-add)
    (ud-rbuf) @ (ud-ra) !  (sp-end) @ (ud-rbuf) @ - (ud-ru) !  true ;

: (user-dirs) ( -- )
    (ud-wanted?) 0= if  exit  then
    (ud-alloc) 0= if  exit  then
    (ud-root?) 0= if  (ud-path) @ free drop  exit  then
    (ud-ru) @ (ud-rootmax) > if
        ." basicforth: package directory path too long - skipping "
        (ud-ra) @ (ud-ru) @ type cr  (ud-path) @ free drop  exit  then
    \ Only hand a buffer over if something actually went into it. Otherwise the
    \ new block would replace a perfectly good value -- and orphan the block that
    \ value points into, which is what a second core.fs load used to do.
    false (ud-took) !
    false (ud-any) !
    (ud-path) @ (forth-path) (ud-begin)
    s" lib" (ud-append)
    (ud-any) @ (ud-fit) @ and if
        (ud-path) @ (ud-n) @ (forth-path!)  true (ud-took) !  then
    false (ud-any) !
    (ud-docs) @ (docs-path) (ud-begin)
    s" docs/Packages" (ud-append)
    (lessons-sub) (ud-append)
    (ud-fit) @ 0= if
        ." basicforth: docs search path too long - user pages not added" cr  then
    (ud-any) @ (ud-fit) @ and if
        (ud-docs) @ (ud-n) @ (docs-path!)  true (ud-took) !  then
    (ud-took) @ 0= if  (ud-path) @ free drop  then ;      \ nobody took it
\ Reclaim the machinery -- and ZERO what it leaves behind. A rollback only moves
\ HERE; the bytes above it keep whatever the forgotten definitions wrote, and a
\ fresh session had always found that space clean (`here 16 dump` in the suite
\ asserts exactly that). Restoring the invariant costs one line and is cheaper
\ than auditing everything that ALLOTs without initializing.
(user-dirs)
here (-ud-)  here tuck -  erase         \ ( H1 ) ... ( H0 H1-H0 ) -- the heap stays
\ Not idempotent: `include core.fs` in a running session runs the above a second
\ time and appends the same directories again. Left alone deliberately -- the
\ duplicate segment is only searched twice, nothing else loads core.fs (main.s
\ does it once; reload replays the MODULE file, not this one), and the guard
\ would need a substring scan written out longhand, since there is no SEARCH.


: (store-name) ( c-addr u -- )           \ copy <name> verbatim into (cur-file)
    (cf-max) min  dup (cur-file-len) !  (cur-file) swap cmove ;
\ Remember <name> as the current file, resolved to an ABSOLUTE path so a later
\ bare SAVE always rewrites the same file regardless of any `cd`. A relative name
\ is anchored to the current directory at the moment it is set (startup load or
\ SAVE <name>); an absolute name is kept as-is. Falls back to the bare name if
\ <cwd>/<name> would not fit.
: (set-cur-file) ( c-addr u -- )
    over c@ [char] / = if  (store-name) exit  then        \ already absolute
    dup (cwd) nip + 1+ (cf-max) > if  (store-name) exit  then   \ would overflow → bare name
    (cur-file) (sp-end) !
    (cwd) (sp-add)  s" /" (sp-add)  (sp-add)              \ <cwd>/<name>
    (sp-end) @ (cur-file) - (cur-file-len) ! ;

create (path-a) (cf-max) allot           \ scratch: target path "<name>"
create (path-b) (cf-max) allot           \ scratch: temp path  "<name>.new"
variable (path-a-len)  variable (path-b-len)
: (name>paths) ( c-addr u -- )           \ split <name> into (path-a) and (path-b)="<name>.new"
    (cf-max) 4 - min  >r                  ( c-addr )   \ R: u (room left for ".new")
    r@ (path-a-len) !
    dup (path-a) r@ cmove                 \ path-a = name
    (path-b) r@ cmove                     \ path-b = name
    s" .new" (path-b) r@ + swap cmove     \ path-b += ".new"
    r> 4 + (path-b-len) ! ;

\ The file the module's words were loaded from, for .MODULE. Not (cur-file):
\ SAVE <name> changes that one, and the words already loaded keep the old file.
create (mod-path) (cf-max) allot
variable (mod-path-len)                  \ 0 = the module was not loaded from a file
variable (mod-src1)                      \ the startup file's source id; 0 = none named
: (mod-path!) ( c-addr u -- )
    (cf-max) min  dup (mod-path-len) !  (mod-path) swap cmove ;
\ The startup file is loaded before (session-init) runs, and is the first file
\ loaded after core.fs. Its recorded path is the one to trust: it may have been
\ found on BASICFORTH_PATH, where (cur-file) supposes the current directory. A
\ startup file that does not exist yet recorded nothing, which leaves 0.
: (mod-startup!) ( -- )  (mod-src1) @ (source-path) (mod-path!) ;
\ INCLUDED asks this before each load. If the startup file has no path by then,
\ it was not there to load, and its id would go to the file about to be loaded.
: (mod-src1?) ( -- )  (mod-src1) @ (source-path) nip 0= if  0 (mod-src1) !  then ;

\ (seed-log): reset the log + SEE index, then load the current file's bytes into
\ the log so SAVE rewrites it cumulatively. Empty when there is no current file
\ (a fresh session) or the file does not exist yet (a new file).
: (seed-log) ( -- )
    (log) (buf-reset)
    (dir) (buf-reset)                   \ SEE index tracks the log's lifecycle
    false (dirty) !                     \ log now mirrors the file (or is empty)
    (cur-file-len) @ 0= if  exit  then  \ no current file → log stays empty
    (cur-file@) r/o open-file           ( fileid ior )
    if drop exit then                   \ file does not exist yet → log stays empty
    dup (slurp-into-log)                \ copy its text into the log
    close-file drop
    \ A file whose last line has no newline would otherwise be run together with
    \ the first line captured this session — visible in LIST, and written that
    \ way by SAVE (`: tail 2 ;: extra 5 ;`). The log is line-structured: keep it so.
    (log) cell+ @ ?dup 0= if  exit  then            ( len )
    (log) @ + 1- c@ 10 = if  exit  then
    (nl) 1 (log) (buf-append) ;

\ ===== Module lifecycle hooks: ON-STOP / ON-START =====
\ A module can define either name to react to being torn down and (re)built:
\
\     : on-stop   sdl-close ;             \ before the dictionary is rolled back
\     : on-start  320 180 sdl-open ;      \ after the file has been re-read
\
\ ON-STOP is the half KEEP cannot cover. A reload rolls the dictionary back and
\ replays the file, so anything the file rebuilds comes back — but a resource the
\ old module was HOLDING (an SDL window, an audio stream, a fileid) is stranded:
\ its handle lives in a `value` that the rollback zeroes, while the resource
\ itself survives with nothing left to reach or release it. Putting the cleanup
\ at the top of the file cannot fix that; the file runs AFTER the rollback, when
\ the handles are already gone. ON-STOP runs BEFORE it, while they are still
\ valid, so no orphan is created in the first place.
\
\ Neither name is defined here: (mod-hook) looks the word up and does nothing
\ when the module has not defined it.
variable (mh-a)  variable (mh-u)        \ the hook name, kept for the error report

\ (mod-hook): run the module's <name> word, if it has one.
\ Errors are CAUGHT, not propagated: a broken hook must not abort the reload that
\ is trying to rebuild the module — that would leave you with neither the old
\ module nor the new one. It reports and carries on. Ctrl-C in a hook ends the
\ hook the same way.
\ (hook-busy) holds for the whole dynamic extent of the hook body, so a hook that
\ itself reloads (an ON-START calling RELOAD, say) finds the inner hooks
\ suppressed instead of recursing forever. A hook that faults past the CATCH — a
\ guard-page fault longjmps, it is not a THROW — would leave the flag stuck, so
\ (capture-reset) clears it at the top of every REPL line, the same safety net
\ (skip-capture) already has.
: (mod-hook) ( c-addr u -- )
    (hook-busy) @ if  2drop exit  then
    2dup (mh-u) !  (mh-a) !
    \ NB: FIND leaves ( c-addr u 0 ) on failure — the name, untouched — and
    \ ( xt n ) on success, so the miss path drops TWO cells, not one.
    find 0= if  2drop exit  then        ( xt )   \ not defined → nothing to do
    true (hook-busy) !
    catch                               ( 0 | n )
    false (hook-busy) !
    dup -28 = if  drop  (interrupted)  exit  then   \ Ctrl-C, not an error
    ?dup if
        ." error in " (mh-a) @ (mh-u) @ type ."  hook: " . cr
    then ;

\ BOOTING? ( -- flag ): inside ON-START, is this load STARTING the program, or
\ starting it OVER? True for `basicforth game.fs` and for LOAD — both take you
\ from not running the program to running it. False for RELOAD, EDIT, :e and
\ DELETE, which rebuild a module you already had. So a module can start itself
\ on a real start without restarting on every edit:
\
\     : on-start  booting? if  play  then  320 180 sdl-open ;
\
\ PLAY runs until its exit key returns you to the prompt; editing from there
\ rebuilds the module without dropping you into a fresh game.
\ Without it that line re-ran the game on every edit — twice, in fact, since a
\ :e on an unsaved module reloads once to save and once to splice. Asking,
\ rather than being handed an argument, keeps ON-START ( -- ): a module that
\ ignores the question is unaffected, and nothing is left on the stack for it
\ to trip over. Meaningful only during the hook; false everywhere else.
: booting? ( -- flag )  (boot?) @ ;

\ (start-hook): run ON-START and retire the boot flag, so BOOTING? answers only
\ for the hook it was set for — a later RELOAD must never inherit it.
: (start-hook) ( -- )
    s" on-start" (mod-hook)  false (boot?) ! ;

\ (session-init): boot hook, run once when entering the interactive REPL, with
\ the startup file path ( c-addr u ) or ( 0 0 ) if none. Records the -session
\ restore point, marks the session active, sets the current file, seeds the log.
: (session-init) ( c-addr u -- )
    true (session-on) !                 \ mark this run as an interactive session
    0 (mod-path-len) !
    dup if  (set-cur-file) (mod-startup!)  else  2drop  0 (cur-file-len) !  then
    (seed-log)
    true (boot?) !                      \ the session starts here: BOOTING? is true
    (start-hook) ;                      \ the startup file has already loaded (see
                                        \ the NOTE below), so a fresh
                                        \ `basicforth mymodule.fs` starts the
                                        \ module exactly the way a RELOAD does
\ NOTE: the -session restore mark is captured at the END of core.fs (below), not
\ here — so -session/new/load forget the WHOLE module (the loaded file's words
\ plus interactive ones), since the startup file loads after core.fs but before
\ this hook runs.

\ SAVE <name> (bare SAVE → the current file): write the module to <name> in
\ the cwd, via "<name>.new" + atomic rename, so a write failure never destroys an
\ existing file. SAVE <name> also makes <name> the current file (save-as). A
\ no-op when nothing has been captured, so it never litters an empty file.
\ The log IS the file image: the seeded file text plus every captured group,
\ verbatim, in order — Forth is hyper-static, so the sequence of bindings is
\ the module's state and SAVE must be replay-faithful (see
\ docs/Module_Architecture.md). Mutations (edit/:e) never reach this path:
\ they splice the file directly and reload, which re-seeds the log.
: (write-module) ( c-addr u -- )        \ atomic write to the current file
    (cur-file@) (name>paths)
    (path-b) (path-b-len) @ w/o create-file   ( c-addr u fileid ior )
    abort" save: cannot create temp file"     ( c-addr u fileid )
    >r
    r@ write-file                       ( ior )
    abort" save: write error"
    r> close-file                       \ deferred write errors can surface here
    abort" save: close error"           \ (e.g. ENOSPC on NFS) — don't publish
    (path-b) (path-b-len) @  (path-a) (path-a-len) @  rename-file
    abort" save: rename error"
    false (dirty) !
    ." saved to " (cur-file@) type cr ;
: (save) ( -- )
    (log) cell+ @ 0= if  ." nothing to save" cr  exit  then
    (log) @ (log) cell+ @ (write-module) ;

: save ( "name" -- )
    parse-word dup if  (set-cur-file)
    else
        2drop (cur-file-len) @ 0= if
            ." save: no current file (use: save <name>)" cr exit
        then
    then
    (save) ;

\ KEEP: put THIS line into the module even though it defined nothing. Capture is
\ forward-only — a line is logged when LATEST moves forward — so a module's setup
\ lines are invisible to SAVE: `320 180 sdl-open` never reaches the file, and
\ neither do rows of `,`/`c,`/`l,` typed after a CREATE. KEEP sets the same
\ "log it anyway" flag a direct TO/IS sets, so the line is written verbatim, in
\ the order it was typed:
\
\     320 180 sdl-open  keep
\
\ It may appear anywhere on the line, not just last — the flag is read after the
\ whole line has run. On a line that also defines a word it changes nothing (that
\ line was already being logged).
\
\ Terminal-only, and that is what makes the saved line safe to replay: reloaded
\ from the module file SOURCE-ID is the fileid, not 0, so KEEP does nothing and
\ the surviving token is simply a no-op. Nothing has to strip it back out.
: keep ( -- )  source-id 0= if  true (cap-keep) !  then ;

\ ===== Dirty-guard: don't silently discard unsaved work =====
\ (dirty) is set when the capture log gains something SAVE hasn't written (a
\ definition, a direct to/is, an edit) and cleared by SAVE and (seed-log). When
\ the module is dirty, NEW / LOAD / BYE / BYE-CODE ask before discarding:
\ y = save first (needs a current file), n = discard, any other key = cancel.
\ Only a real terminal prompts — pipes and scripts proceed silently, so
\ automation never blocks. RELOAD stays unguarded on purpose: it is the
\ pull-from-disk verb, and a save-first there would overwrite the very file
\ edits being pulled in.
: (dirty-guard) ( -- proceed? )
    (dirty) @ 0= if  true exit  then
    (tty?) 0= if  true exit  then       \ non-interactive: never prompt
    ." unsaved changes — save first? (y/n) "
    key
    dup 32 127 within if  dup emit  then  cr    \ raw mode: echo the answer
    dup [char] y =  over [char] Y =  or if  drop
        (cur-file-len) @ 0= if
            ." save: no current file (use: save <name>)" cr  false exit
        then
        (save)  true exit
    then
    dup [char] n =  swap [char] N =  or if  true exit  then
    ." (canceled)" cr  false ;

\ BYE / BYE-CODE, guarded. The inner call is the assembly primitive — a new
\ definition stays hidden until its `;`, so the name still finds the old one
\ here. A canceled exit just returns to the REPL.
: bye ( -- )  (dirty-guard) if  bye  then ;
: bye-code ( n -- )  (dirty-guard) if  bye-code  then  drop ;

\ -session: low-level forget — restore HERE/LATEST to the startup mark, dropping
\ every definition made since (the module's words). A no-op outside an interactive
\ session. Used by NEW / LOAD / RELOAD; leaves the log and current file alone.
\ Runs ON-STOP first: this is the one place every rollback path goes through, so
\ hooking it here covers RELOAD, LOAD, NEW, :e, EDIT and a bare -session at once.
: -session ( -- )  s" on-stop" (mod-hook)  (session-restore) ;

\ (open-module): forget the old module, (re)load the current file, reseed the log
\ so SAVE rewrites it. (skip-capture) keeps this line out of the log.
: (open-module) ( -- )
    true (skip-capture) !
    -session
    (seed-log)                          \ reseed BEFORE evaluating: if the load
                                        \ faults partway (guard-page recovery
                                        \ abandons the rest of this word), the
                                        \ log already mirrors the file — a later
                                        \ SAVE rewrites the file it read, never
                                        \ a stale image of the previous module
    (cur-file@) (mod-path!)             \ before the load: it may not come back
    0 (mod-src1) !                      \ the startup file is no longer the module
    (cur-file@) (included?)             ( ior )
    if  ." load error in " (cur-file@) type ."  — module may be incomplete" cr
        false (boot?) !  exit  then     \ no ON-START runs, so retire it here
    (start-hook) ;                      \ the file has defined it by now, if at all

\ LOAD <file>: open <file> as the current module — a clean swap, like
\ `basicforth <file>` mid-session. Verified readable BEFORE anything is forgotten,
\ so a typo can't wipe your work. Discards unsaved changes — SAVE first to keep.
: load ( "name" -- )
    parse-word dup 0= if  2drop ." usage: load <file>" cr exit  then
    2dup r/o open-file if  drop ." load: cannot read " type cr exit  then
    close-file drop                     ( c-addr u )
    (dirty-guard) 0= if  2drop exit  then    \ unsaved work: ask before discarding
    (set-cur-file)                       \ absolutize + adopt as the current file
    true (boot?) !                       \ LOAD starts a program you weren't running,
    (open-module) ;                      \ so it boots it — same as `basicforth <file>`

\ NEW: clear the module — forget every definition, empty the log, drop the current
\ file. A clean slate (core vocabulary only). Discards unsaved changes.
: new ( -- )
    (dirty-guard) 0= if  exit  then     \ unsaved work: ask before discarding
    -session
    0 (cur-file-len) !  0 (mod-path-len) !  0 (mod-src1) !
    (seed-log) ;                        \ no current file → empties the log + SEE index

\ RELOAD: refresh the current module from disk (edit-on-disk loop) — forget the
\ session and re-read the current file. Verified readable before forgetting, so a
\ missing/unreadable file never wipes your work.
: reload ( -- )
    (session-on) @ 0= if  ." reload: no active session" cr  exit  then
    (cur-file-len) @ 0= if
        ." reload: no current file — save <name> to start one, or load <name>" cr  exit  then
    (cur-file@) r/o open-file           ( fileid ior )
    if  drop ." reload: cannot read " (cur-file@) type cr  exit  then
    close-file drop
    (open-module) ;

\ SEE: print the source of the definition currently in force. A source lister,
\ not a decompiler. File-loaded words are read from their source file via the
\ per-word metadata; REPL-typed words from the capture log; primitives are
\ labeled. (See the dispatch in `see` below, and docs/See_Metadata.md.)
variable (see-a)  variable (see-u)      \ the name SEE is searching for (for messages)
variable (see-xt)                       \ the live word's xt (for the REPL session-log path)

\ Message prefix ("see" / "edit") so the shared source helpers report under the
\ command the user actually typed.
variable (msg-a)  variable (msg-u)

\ (see-post): hook run after SEE prints a word's source. The real body — the
\ deferred-word binding report — is installed near EOF once its helpers exist.
defer (see-post)  :noname ; is (see-post)
: (msg:) ( -- )  (msg-a) @ (msg-u) @ type ." : " ;

\ Source sink: SEE types a word's source straight out; EDIT redirects it into the
\ preload buffer instead. Both go through (see-emit) ( c-addr u -- ).
variable (see-emit-xt)
: (see-emit) ( c-addr u -- )  (see-emit-xt) @ execute ;
' type (see-emit-xt) !

\ --- file-source reader: print [off, off+len) of a source file by source-id ---
variable (sf-fid)  variable (sf-buf)
variable (sf-off)  variable (sf-len)  variable (sf-need)  variable (sf-got)

\ Read (sf-need) bytes from the start of (sf-fid) into (sf-buf); set (sf-got).
\ Loops over short reads; stops early at EOF or a read error.
: (sf-read) ( -- )
    0 (sf-got) !
    begin  (sf-got) @ (sf-need) @ <  while
        (sf-buf) @ (sf-got) @ +              ( dest )
        (sf-need) @ (sf-got) @ -             ( dest remaining )
        (sf-fid) @ read-file                 ( u2 ior )
        if  drop exit  then                  \ read error → stop with what we have
        dup 0= if  drop exit  then           \ EOF (0 bytes) → stop
        (sf-got) +!
    repeat ;

\ Open the source file for `srcid` and TYPE its [off, off+len) byte span.
: (see-file) ( off len srcid -- )
    (source-path)                            ( off len c-addr u )
    r/o open-file if                         ( off len fileid )
        drop 2drop (msg:) ." cannot open source file" cr exit
    then  (sf-fid) !                         ( off len )
    (sf-len) !  (sf-off) !
    (sf-off) @ (sf-len) @ +  (sf-need) !
    (sf-need) @ allocate if                  ( a-addr )   \ ior nonzero → failure
        drop  (sf-fid) @ close-file drop
        (msg:) ." out of memory" cr exit
    then  (sf-buf) !
    (sf-read)
    (sf-got) @ (sf-off) @ > if               \ emit [off, min(off+len, got))
        (sf-buf) @ (sf-off) @ +
        (sf-got) @ (sf-off) @ -  (sf-len) @ min
        (see-emit)
    then
    (sf-buf) @ free drop
    (sf-fid) @ close-file drop ;

\ Print a REPL-typed word's source from the session capture log (matched by xt).
: (see-from-log) ( -- )
    (dir) cell+ @  3 cells /                 ( count )   \ records, newest = highest index
    begin  dup 0>  while
        1-                                   ( i )
        dup 3 cells *  (dir) @ +             ( i rec )
        dup 2 cells + @  (see-xt) @ = if      ( i rec )   \ this record's word
            dup @  (log) @ +  swap cell+ @  (see-emit) ( i )  \ source ends in a newline
            drop exit
        then
        drop                                 ( i )
    repeat
    drop
    (msg:) (see-a) @ (see-u) @ type ."  defined, but no source captured" cr ;

\ SEE shows the source of the definition currently in force. It reads the
\ per-word source metadata (find-meta): a file-loaded word (core.fs, session.fs,
\ or any included file) is shown straight from its source file; a word typed at
\ the REPL this session comes from the capture log; an assembly primitive is
\ labeled as such. The live xt is matched, so a redefined or forgotten word
\ shows what is actually in force (or reports "not found").
: see ( "name" -- )
    s" see" (msg-u) ! (msg-a) !  ' type (see-emit-xt) !   \ report as `see`, type source
    parse-word dup 0= if  2drop (msg:) ." needs a word name" cr exit  then
    (see-u) !  (see-a) !
    (see-a) @ (see-u) @ (find-meta)          ( xt off len srcid flag )
    0= if  2drop 2drop                       \ not currently defined
        (msg:) (see-a) @ (see-u) @ type ."  not found" cr exit
    then
    dup 65535 = if                           ( xt off len srcid )   \ PRIM sentinel
        2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  is a primitive (assembly) — try: help "
        (see-a) @ (see-u) @ type ."   or: dis " (see-a) @ (see-u) @ type
        ."   (require disasm.fs)" cr exit
    then
    dup 0= if                                \ srcid 0 → REPL word: use the capture log
        drop  2drop  (see-xt) !
        (see-from-log)  (see-post) exit
    then
    >r  rot drop  r>                         ( off len srcid )   \ srcid ≥ 1 → from file
    (see-file)  (see-post) ;

\ WHERE — which file did this word come from?  Same question `see` answers on
\ the way to printing source, asked on its own: `see` shows you the text, WHERE
\ the file and line it sits on, to open in `more` or an editor.
\ The four cases are `see`'s four, and the answer is the FULL path: since
\ `make install` a checkout and an installed tree both hold a `disasm.fs`, so
\ a bare name cannot say which one is in force.
\
\ srcid 0 is the subtle case. It normally means "typed at the REPL", but
\ src_register answers 0 once its 64-entry table is full, so a word from the
\ 65th file is stamped 0 too and the two are indistinguishable. (source-path)
\ reports nothing above the table's count, which makes `64 (source-path)` a
\ full-table probe: if it names a file, the table is full and a 0 is a
\ question, not an answer. Saying so beats naming the wrong origin.
: (src-full?) ( -- flag )  64 (source-path) nip 0<> ;

\ (where-src) is WHERE-PATH's lookup: a name to the srcid it came from.
: (where-src) ( c-addr u -- srcid true | false )
    (find-meta)                              ( xt off len srcid flag )
    0= if  2drop 2drop  false exit  then     ( xt off len srcid )
    >r 2drop drop r>  true ;

\ WHERE-PATH ( c-addr u -- path-addr path-u true | false )
\ The filename, or nothing. Only a file-loaded word has one: a primitive, a word
\ typed this session, an undefined name and a word past the 64-file table all
\ answer false, because none of them names a file you could open. A caller that
\ needs to tell those apart asks (find-meta) directly, the way WHERE does.
\ The string points into the source table, so it stays valid for the run and
\ must not be freed.
: where-path ( c-addr u -- path-addr path-u true | false )
    (where-src) 0= if  false exit  then      ( srcid )
    dup 65535 = if  drop false exit  then    \ primitive
    dup 0=       if  drop false exit  then   \ REPL word, or table full
    (source-path) dup 0= if  2drop false exit  then
    true ;

\ (src-line): the 1-based line that byte `off` of a source file sits on. A
\ word's recorded offset is the start of its definition's first line, so this is
\ where the definition begins. The file is read now, as SEE reads it, so after
\ an edit on disk the answer is stale until a reload. False when the file cannot
\ be read or no longer reaches that far; WHERE then prints the path alone.
: (src-line) ( off srcid -- line true | false )
    (source-path) r/o open-file if  2drop false exit  then
    (sf-fid) !  dup (sf-off) !  1+ (sf-need) !
    (sf-need) @ allocate if
        drop  (sf-fid) @ close-file drop  false exit  then
    (sf-buf) !  (sf-read)  (sf-fid) @ close-file drop
    (sf-got) @ (sf-need) @ < if  (sf-buf) @ free drop  false exit  then
    1  (sf-off) @ 0 ?do  (sf-buf) @ i + c@ 10 = if  1+  then  loop
    (sf-buf) @ free drop  true ;

\ Prints path:line, the form load errors and the `redefined` note use.
: where ( "name" -- )
    s" where" (msg-u) ! (msg-a) !
    parse-word dup 0= if  2drop (msg:) ." needs a word name" cr exit  then
    (see-u) !  (see-a) !
    (see-a) @ (see-u) @ (find-meta) 0= if    ( xt off len srcid )
        2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  not found" cr exit  then
    nip rot drop                             ( off srcid )
    dup 65535 = if  2drop
        (msg:) (see-a) @ (see-u) @ type ."  is a primitive (assembly)" cr exit  then
    dup 0= if  2drop
        (msg:) (see-a) @ (see-u) @ type
        (src-full?) if
            ."  came from a file this run cannot name"
            cr (msg:) ." the source table is full (64 files)" cr exit  then
        ."  was typed at the REPL this session" cr exit  then
    dup (source-path) type
    (src-line) if                            ( line )   \ decimal whatever BASE is
        ." :"  base @ >r  decimal 0 .r  r> base !  then  cr ;

\ (el-pre)/(el-pre-len): a one-line preload the interactive line editor can drop
\ onto the next prompt. EDIT no longer uses it (it opens an external editor now,
\ defined near EOF), but it stays as line-editor infrastructure — (edit-line)
\ honors (el-pre-len) for any future inline-recall feature.
create (el-pre)  256 allot               \ preload text for the next (edit-line)
variable (el-pre-len)  0 (el-pre-len) !  \ pending preload length; 0 = none

\ ===== REDO: recompile a REPL-defined word from its captured source =====
\ redo <name> re-evaluates a word's saved source, so callers that were compiled
\ against an earlier version of a *leaf* it uses pick up the change (BasicForth is
\ subroutine-threaded: redefining a word does not update already-compiled
\ callers; recompiling them does). It is the REPL companion to editing a file and
\ RELOAD-ing it, and to DEFER/IS (which avoids recompilation entirely at the
\ seams you choose). v1 handles words defined at the REPL this session (source in
\ the capture log); file-loaded words say to edit-and-reload, primitives decline.

variable (rd-a)  variable (rd-u)        \ a span of captured source being walked

\ Index of the first byte == c in (rd-a)[0..(rd-u)), or (rd-u) if absent.
: (rd-chpos) ( c -- n )
    (rd-u) @ 0 ?do
        dup (rd-a) @ i + c@ = if  drop i unloop exit  then
    loop drop (rd-u) @ ;

\ The source is replayed with (evaluate-lines), the loop INCLUDED loads a file
\ with — NOT as a single EVALUATE, because a `\` comment would otherwise swallow
\ the rest of the whole buffer (EVALUATE has no line boundaries), and REFILL
\ would find no next line. STATE persists across the lines, so a colon
\ definition may span several. The replayed text may leave items on the data
\ stack between lines (a `:noname ... ; is x` group parks its xt there until
\ the closing line's `is` pops it): the loop keeps nothing of its own there.

\ Find the newest capture-log directory record for (see-xt). ( -- rec true | false )
: (rd-dir-find) ( -- rec true | false )
    (dir) cell+ @  3 cells /            ( count )
    begin dup 0> while
        1-                              ( i )
        dup 3 cells *  (dir) @ +        ( i rec )
        dup 2 cells + @  (see-xt) @ = if  nip true exit  then
        drop                            ( i )
    repeat
    drop false ;

\ Recompile the REPL word whose old xt is in (see-xt), then repoint its log
\ record at the new definition so SEE keeps working after the redefinition.
: (redo-from-log) ( -- )
    (rd-dir-find) 0= if
        ." redo: " (see-a) @ (see-u) @ type ."  has no captured source" cr exit
    then                                ( rec )
    \ The recompile moves LATEST, so the REPL would otherwise log the `redo`
    \ command line itself as the word's new source. Suppress that one capture
    \ (same one-shot flag RELOAD uses); we repoint the existing record below.
    true (skip-capture) !
    dup @  (log) @ +                    ( rec src-addr )
    over cell+ @                        ( rec src-addr src-len )
    (evaluate-lines)                    ( rec )
    (see-a) @ (see-u) @ find            ( rec xt -1 | rec c-addr u 0 )
    if  swap 2 cells + !  else  2drop drop  then ;

: redo ( "name" -- )
    parse-word dup 0= if  2drop ." redo: needs a word name" cr exit  then
    (see-u) !  (see-a) !
    (see-a) @ (see-u) @ (find-meta)     ( xt off len srcid flag )
    0= if  2drop 2drop
        ." redo: " (see-a) @ (see-u) @ type ."  not found" cr exit  then
    dup 65535 = if  2drop 2drop
        ." redo: " (see-a) @ (see-u) @ type ."  is a primitive (cannot redo)" cr exit  then
    dup 0<> if  2drop 2drop             \ srcid >= 1 → loaded from a file
        ." redo: " (see-a) @ (see-u) @ type ."  was loaded from a file; edit it and reload" cr exit  then
    drop  2drop  (see-xt) !             \ srcid 0 → REPL word: old xt for the log lookup
    (redo-from-log) ;

\ Initialize the buffers and register the hooks with the asm REPL.
(log)  3 cells erase
(pend) 3 cells erase
(dir)   3 cells erase
0 (cap-latest) !  0 (skip-capture) !  0 (session-on) !  0 (dirty) !
' (session-init)  0 (hook!)
' (capture-line)  1 (hook!)
' (capture-reset) 2 (hook!)
' (capture-refill) 5 (hook!)

\ ===== Interactive line editor (REPL input hook, slot 3) =====
\ Engaged only when stdin is an interactive terminal (main.s gates on isatty);
\ piped/redirected input falls back to the asm forth_accept. Provides in-line
\ editing: type anywhere, move with the left/right arrows (Ctrl-A/Ctrl-E jump to
\ start/end), and insert/delete mid-line. Echo is manual (raw mode clears ECHO).
\ Each edit just mutates the buffer and calls (el-redraw), which paints a
\ horizontally-scrolled one-row window onto the buffer (so a line wider than the
\ terminal scrolls sideways instead of wrapping). KEY already decodes arrows to
\ 131 (right) / 132 (left); 129/130 (up/down) drive history recall.
variable (el-buf)   \ buffer base address
variable (el-max)   \ capacity in chars
variable (el-len)   \ current line length
variable (el-pos)   \ cursor index, 0..len

\ Horizontal-scroll state: the editable area shows a window buf[vstart..) that
\ fits one terminal row. (el-scol) is the terminal cursor's column offset from
\ the prompt margin; (el-vshown) the number of chars currently drawn there.
variable (el-cont)                 \ true: the line is one REFILL asked for
: (el-margin) ( -- n )  \ columns the REPL prompt occupies: "... " while a
    state @ (el-cont) @ or          \ definition is open or REFILL is reading
    if  4  else  2  then ;          \ (main.s prints it), else "> "
variable (el-vstart)               \ leftmost visible buffer index (scroll offset)
variable (el-scol)                 \ cursor column, as an offset from the margin
variable (el-vshown)               \ chars currently drawn in the editable area
variable (el-w)                    \ scratch: usable width during a redraw

: (el-bsp)    ( n -- ) begin dup 0> while  8 emit  1- repeat  drop ;
: (el-spaces) ( n -- ) begin dup 0> while 32 emit  1- repeat  drop ;
: (el-width)  ( -- w ) \ usable editable columns (leave the last column free)
    screen-width (el-margin) - 1 -  1 max ;

\ Redraw the editable area as a horizontally-scrolled window onto the buffer,
\ keeping the cursor visible, then leave the terminal cursor at the cursor
\ column. Uses only backspace/space/printables (no escape sequences), so every
\ edit op is just "mutate the buffer, then (el-redraw)".
: (el-redraw) ( -- )
    (el-width) (el-w) !
    (el-pos) @ (el-vstart) @ < if  (el-pos) @ (el-vstart) !  then     \ scroll left
    (el-pos) @ (el-vstart) @ -  (el-w) @ 1- > if                      \ scroll right
        (el-pos) @ (el-w) @ 1- -  (el-vstart) !
    then
    \ never leave the window past the end of the line, or a recalled/shrunk
    \ shorter line would render blank (vstart stale-high from a longer line)
    (el-vstart) @  (el-len) @ (el-w) @ - 1+  0 max  min  (el-vstart) !
    (el-scol) @ (el-bsp)                                 \ cursor back to the margin
    (el-len) @ (el-vstart) @ -  (el-w) @ min             ( vlen )
    (el-buf) @ (el-vstart) @ +  over  type               ( vlen )    \ draw the window
    (el-vshown) @ over -  dup 0> if  dup (el-spaces) (el-bsp)  else drop then  ( vlen )
    dup  (el-pos) @ (el-vstart) @ -  -  (el-bsp)          ( vlen )    \ back to cursor col
    (el-vshown) !
    (el-pos) @ (el-vstart) @ -  (el-scol) ! ;

\ Self-contained byte shifts, kept independent of MOVE/CMOVE (simple and tested;
\ they also predate the MOVE/CMOVE> overlap fix).
: (el-open) ( -- )   \ open a 1-char gap at pos: copy buf[pos..len) up by 1, high→low
    (el-len) @                                            \ i, from len down to pos+1
    begin dup (el-pos) @ > while
        1-  (el-buf) @ over +  dup c@ swap 1+ c!          \ buf[i+1] = buf[i]
    repeat drop ;
: (el-close) ( -- )  \ delete buf[pos-1]: copy buf[pos..len) down by 1, low→high
    (el-pos) @                                            \ i, from pos up to len-1
    begin dup (el-len) @ < while
        (el-buf) @ over +  dup c@ swap 1- c!  1+          \ buf[i-1] = buf[i]
    repeat drop ;

: (el-insert) ( c -- )   \ insert char at the cursor, shifting the tail right
    (el-len) @ (el-max) @ < 0= if  drop exit  then        \ buffer full: ignore
    (el-open)  (el-buf) @ (el-pos) @ + c!
    1 (el-len) +!  1 (el-pos) +!  (el-redraw) ;

: (el-back) ( -- )   \ delete the char before the cursor, shifting the tail left
    (el-pos) @ 0= if  exit  then
    (el-close)  -1 (el-len) +!  -1 (el-pos) +!  (el-redraw) ;

: (el-left)  ( -- )  (el-pos) @ 0= if  exit  then  -1 (el-pos) +!  (el-redraw) ;
: (el-right) ( -- )  (el-pos) @ (el-len) @ < 0= if  exit  then  1 (el-pos) +!  (el-redraw) ;
: (el-home)  ( -- )  0 (el-pos) !  (el-redraw) ;
: (el-end)   ( -- )  (el-len) @ (el-pos) !  (el-redraw) ;

\ ----- Command history (up/down recall) -----
\ A circular ring of recent submitted lines on the heap; each slot is a length
\ cell followed by the line bytes. Within one edit, (el-hpos) browses 0..count:
\ count = the (stashed) in-progress line, count-1 = newest entry, 0 = oldest.
\ Up walks toward older, down toward newer/in-progress. If allocation fails,
\ (hist-buf) stays 0 and history is silently disabled (editing still works).
64  constant (hist-cap)               \ number of remembered lines
256 constant (hist-wid)               \ line bytes per slot (= INPUT_BUF_SIZE)
variable (hist-buf)                   \ heap base (0 until allocated)
variable (hist-stash)                 \ in-progress line saved while browsing
variable (hist-slen)                  \ stashed line length
variable (hist-head)                  \ next slot to write (0..cap-1)
variable (hist-count)                 \ live entries (0..cap)
variable (el-hpos)                    \ browse cursor within one edit

: (hist-stride) ( -- n )  (hist-wid) cell+ ;          \ bytes per slot
: (hist-slot) ( i -- addr )  (hist-stride) *  (hist-buf) @ + ;
: (hist-entry) ( hpos -- src u )      \ map a browse position to ( bytes len )
    (hist-head) @ (hist-count) @ -  +  (hist-cap) +  (hist-cap) mod
    (hist-slot)  dup cell+ swap @ ;
: (hist-put) ( src u i -- )           \ store a line into slot i
    (hist-slot) >r  dup r@ !  r> cell+ swap  cmove ;   \ len cell, then bytes

: (el-stash-save) ( -- )              \ remember the in-progress line before browsing
    (el-buf) @ (hist-stash) @ (el-len) @ cmove  (el-len) @ (hist-slen) ! ;
: (el-show) ( src u -- )              \ load src/u into the buffer, cursor at end, redraw
    (el-max) @ min  dup (el-len) !  (el-buf) @ swap cmove
    (el-len) @ (el-pos) !  (el-redraw) ;
: (el-recall) ( src u -- )  (el-show) ;   \ (el-redraw) erases any longer prior line

: (el-up) ( -- )                      \ recall an older line
    (hist-count) @ 0= if  exit  then
    (el-hpos) @ 0= if  exit  then                      \ already at the oldest
    (el-hpos) @ (hist-count) @ = if  (el-stash-save)  then
    -1 (el-hpos) +!
    (el-hpos) @ (hist-entry) (el-recall) ;
: (el-down) ( -- )                    \ move toward newer / the in-progress line
    (hist-count) @ 0= if  exit  then
    (el-hpos) @ (hist-count) @ = if  exit  then        \ already in-progress
    1 (el-hpos) +!
    (el-hpos) @ (hist-count) @ = if
        (hist-stash) @ (hist-slen) @ (el-recall)       \ restore the typed line
    else
        (el-hpos) @ (hist-entry) (el-recall)
    then ;

: (hist-add) ( -- )                   \ append the just-submitted line as newest
    (hist-buf) @ 0= if  exit  then     \ history disabled
    (el-len) @ 0= if  exit  then       \ skip empty lines
    (hist-count) @ 0> if               \ skip if identical to the newest entry
        (hist-count) @ 1- (hist-entry)  (el-buf) @ (el-len) @  compare 0= if  exit  then
    then
    (el-buf) @ (el-len) @ (hist-head) @ (hist-put)
    (hist-head) @ 1+ (hist-cap) mod (hist-head) !
    (hist-count) @ (hist-cap) < if  1 (hist-count) +!  then ;

: (el-read) ( c-addr max -- count | -1 )
    (el-max) !  (el-buf) !  0 (el-len) !  0 (el-pos) !
    0 (el-vstart) !  0 (el-scol) !  0 (el-vshown) !   \ fresh prompt: cursor at margin
    (hist-count) @ (el-hpos) !
    (el-pre-len) @ if                                \ `edit` left text to pre-fill
        (el-pre) (el-pre-len) @ (el-show)  0 (el-pre-len) !
    then
    begin
        key
        \ No newline on Enter: the REPL records that one is OWED and the next
        \ thing written pays it, so a line that prints nothing keeps its ` ok`
        \ on the command line (docs/Outer_Interpreter.md).
        dup 10 = if  drop  (el-end)  (hist-add) (el-len) @ exit  then
        \ Ctrl-C (platform_key reports it as 3): give up the line. The REPL
        \ prints the ^C and drops a definition that was still open.
        dup 3 = if  drop  (el-end)  0 exit  then
        \ Ctrl-D on an empty line REFILL asked for: there is no more input.
        dup 4 =  (el-len) @ 0= and  (el-cont) @ and if  drop  -1 exit  then
        \ Ctrl-D on an empty line (no definition open) submits "bye", so the
        \ exit everyone's fingers expect goes through the dirty guard exactly
        \ like a typed bye — y saves, n discards, anything else cancels back
        \ to a fresh prompt. Mid-line it is ignored, and while a definition
        \ is open too: continuation text COMPILES, so a stuffed bye would
        \ not run. STATE alone can't tell (`[` interprets inside an open
        \ definition), so also require LATEST not hidden — `:`/`:noname`
        \ set F_HIDDEN ($40 at nt+8) and `;` clears it.
        dup 4 =  (el-len) @ 0= and  state @ 0= and
        (latest@) 8 + c@ 64 and 0= and if
            drop  s" bye" (el-buf) @ swap move  ." bye"  3 exit  then
        dup 8 = over 127 = or if  drop (el-back)  else
        dup 131 =             if  drop (el-right) else
        dup 132 =             if  drop (el-left)  else
        dup 1 =               if  drop (el-home)  else
        dup 5 =               if  drop (el-end)   else
        dup 129 =             if  drop (el-up)    else
        dup 130 =             if  drop (el-down)  else
        dup 32 <              if  drop            else   \ ignore other controls
        dup 126 >             if  drop            else   \ ignore >126 (other escapes)
        (el-insert)
        then then then then then then then then then
    again ;

: (edit-line)   ( c-addr max -- count )       false (el-cont) !  (el-read) ;
: (refill-line) ( c-addr max -- count | -1 )  true (el-cont) !  (el-read) ;

\ Allocate the history ring + stash buffer (best-effort; failure disables
\ history). Both-or-nothing: (hist-buf) is the sentinel the rest of the code
\ tests, so if the stash allocation fails we free the ring and leave (hist-buf)
\ null — otherwise a partial success would let (el-stash-save) cmove into a null
\ stash. Wrapped in a word because IF/THEN are compile-only (no top-level use).
: (hist-init) ( -- )
    0 (hist-buf) !  0 (hist-stash) !  0 (hist-head) !  0 (hist-count) !
    (hist-cap) (hist-stride) *  allocate if  drop exit  then  (hist-buf) !
    (hist-wid) allocate if                          \ stash failed:
        drop  (hist-buf) @ free drop  0 (hist-buf) ! \ free ring, disable history
    else  (hist-stash) !  then ;
(hist-init)
' (edit-line)  3 (hook!)
' (refill-line) 4 (hook!)

\ ===== Help system: docs browser (help / tutorials / apropos) =====
\ Reads the docs/*.md files in the colon-separated directories named by
\ BASICFORTH_DOCS. Directory listing uses (getdents); files are read on demand.
\ The reference pages follow a convention the browser relies on: each page
\ opens with a preamble (title, short intro, "At a glance" table) that runs
\ to the first "## " heading, and each "## " heading names the word(s) its
\ entry documents. So `help <topic>` prints a file's preamble, and
\ `help <word>` prints every heading-to-heading entry block that names the
\ word (a word like `begin` heads several).

variable (gd)                            \ getdents record buffer (heap, lazy)
4096 constant (gd-size)
: (gd@) ( -- a )                         \ allocate the buffer once, return it
    (gd) @ ?dup if exit then
    (gd-size) allocate abort" help: out of memory" dup (gd) ! ;

\ linux_dirent64 record: d_reclen at +16 (16-bit LE), d_name at +19 (asciiz).
: (de-reclen) ( ptr -- u )  dup 16 + c@ swap 17 + c@ 8 lshift or ;
: (de-name)   ( ptr -- c-addr )  19 + ;
: (cstr-len)  ( c-addr -- u )  0 begin 2dup + c@ while 1+ repeat nip ;
: (ends-md?)  ( c-addr u -- f )          \ does the name end in ".md"?
    dup 3 < if 2drop false exit then
    + 3 -                                ( p )   \ start of the last 3 chars
    dup    c@ [char] . =
    over 1+ c@ [char] m = and
    swap 2 + c@ [char] d = and ;

\ Iterate the BASICFORTH_DOCS dirs, calling an xt with ( dir-addr dir-u ).
variable (dd-xt)  variable (dd-cur)  variable (dd-rem)
: (index-of) ( c-addr u ch -- n )        \ first index of ch in the string, else u
    >r over + over                       ( c-addr end cur )   \ R: ch
    begin 2dup u> while
        dup c@ r@ = if  nip swap -  r> drop exit  then
        1+
    repeat  drop swap -  r> drop ;
: (each-dir) ( xt -- )
    (dd-xt) !
    (docs-path) (dd-rem) ! (dd-cur) !
    begin (dd-rem) @ while
        (dd-cur) @ (dd-rem) @ [char] : (index-of)   ( seglen )
        dup if  (dd-cur) @ over (dd-xt) @ execute  then
        dup (dd-rem) @ < if 1+ then                 ( advance )
        dup (dd-cur) +!  (dd-rem) @ swap - (dd-rem) !
    repeat ;

\ Last path component of a directory (the "section" name shown by help).
variable (bn-a)  variable (bn-u)
: (basename) ( c-addr u -- ba bu )
    dup 0= if exit then
    2dup + 1- c@ [char] / = if 1- then        \ ignore one trailing '/'
    (bn-u) ! (bn-a) !
    0                                          ( start = index after last '/' )
    (bn-u) @ 0 ?do
        (bn-a) @ i + c@ [char] / = if drop i 1+ then
    loop
    (bn-a) @ over +  swap  (bn-u) @ swap - ;   ( ba bu )

\ Topic collector: gather one docs dir's .md names (sorted) for the listers.
\ Names are copied into a heap buffer first — the getdents buffer is reused
\ across reads, so a name pointer into it is not stable — then sorted and printed.
variable (sec-a)  variable (sec-u)         \ current section name (a basename)
variable (tn-buf)                          \ heap: names, each a counted string
variable (tn-ptr)                          \ heap: array of pointers into (tn-buf)
variable (tn-w)  variable (tn-n)  variable (tn-d)
4096 constant (tn-bufsz)
256  constant (tn-max)
: (tn-buf@) ( -- a )
    (tn-buf) @ ?dup if exit then
    (tn-bufsz) allocate abort" topics: out of memory" dup (tn-buf) ! ;
: (tn-ptr@) ( -- a )
    (tn-ptr) @ ?dup if exit then
    (tn-max) cells allocate abort" topics: out of memory" dup (tn-ptr) ! ;
: (tn-ptr-at) ( i -- a-addr )  cells (tn-ptr@) + ;
: (tn-collect) ( name u -- )               \ copy a display name into the buffer
    (tn-n) @ (tn-max) < 0= if 2drop exit then
    dup 255 > if 2drop exit then
    dup (tn-w) @ + 1+ (tn-bufsz) > if 2drop exit then
    (tn-buf@) (tn-w) @ + (tn-d) !          ( name u )   \ dest = buf + w
    dup (tn-d) @ c!                        \ dest[0] = length
    dup >r                                 ( name u )   \ R: u
    (tn-d) @ 1+ swap cmove                 \ copy name bytes to dest+1
    (tn-d) @ (tn-n) @ (tn-ptr-at) !        \ ptr[n] = dest
    1 (tn-n) +!
    r> 1+ (tn-w) +! ;                      \ advance write by 1 + u
: (tn-cmp) ( cp1 cp2 -- n )                \ compare two counted strings
    >r count r> count compare ;
: (tn-sort) ( -- )                          \ insertion sort ptr[0..n) by name
    (tn-n) @ 2 < if exit then
    (tn-n) @ 1 ?do
        i (tn-ptr-at) @  i 1-              ( key j )
        begin
            dup 0< if 0 else
                dup (tn-ptr-at) @ 2 pick (tn-cmp) 0>
            then
        while                              ( key j )
            dup (tn-ptr-at) @  over 1+ (tn-ptr-at) !   \ ptr[j+1] = ptr[j]
            1-
        repeat
        1+ (tn-ptr-at) !                   \ ptr[j+1] = key
    loop ;
: (collect-in) ( dir-addr dir-u -- )       \ fill (tn-*) with one dir's .md names
    0 (tn-n) !  0 (tn-w) !                       \ reset BEFORE the open can fail:
    2dup (basename) (sec-u) ! (sec-a) !          \ a dir that will not open must not
    2dup r/o open-file if drop 2drop exit then   \ leave the PREVIOUS dir collected,
    >r  2drop                                    \ or help reprints that whole section
                                                 \   R: fileid
    begin
        r@ (gd@) (gd-size) (getdents)     ( n )
        dup 0> while                       ( n )
        (gd@) +  (gd@)                     ( end ptr )
        begin 2dup u> while                ( end ptr )
            dup (de-name) dup (cstr-len)   ( end ptr name namelen )
            2dup (ends-md?) if  3 - (tn-collect)  else  2drop  then
            dup (de-reclen) +              ( end nextptr )
        repeat 2drop
    repeat drop
    r> close-file drop ;
variable (tn-fw)                           \ field width for the column layout
: (3col) ( -- )                            \ print the collected names, 3 aligned columns
    0 (tn-n) @ 0 ?do  i (tn-ptr-at) @ c@ max  loop  2 + (tn-fw) !
    (tn-n) @ 0 ?do
        i 3 mod 0= if  space space  then
        i (tn-ptr-at) @ count               ( c-addr u )
        2dup type
        i 3 mod 2 <  i (tn-n) @ 1- <  and if
            nip (tn-fw) @ swap - spaces     \ mid-row: pad to the field width
        else  2drop cr  then                \ row end (or last name)
    loop ;

\ --- case-insensitive helpers ---
: (lc) ( ch -- ch )  dup [char] A [char] Z 1+ within if 32 + then ;
: (ci=) ( a1 u1 a2 u2 -- f )             \ case-insensitive string equal
    rot 2dup = 0= if 2drop 2drop false exit then   ( a1 a2 u2 u1 )
    drop >r 0                                        ( a1 a2 i )   \ R: len
    begin dup r@ < while
        2 pick over + c@ (lc)
        2 pick 2 pick + c@ (lc)
        <> if r> drop drop drop drop false exit then
        1+
    repeat r> drop drop drop drop true ;
\ Topic-name fold: case-insensitive AND '_' = '-', so `help help-system`
\ finds Help_System.md however the file spells it.
: (fdc) ( ch -- ch )  (lc) dup [char] _ = if drop [char] - then ;
: (fd=) ( a1 u1 a2 u2 -- f )             \ folded string equal (case, - vs _)
    rot 2dup = 0= if 2drop 2drop false exit then   ( a1 a2 u2 u1 )
    drop >r 0                                        ( a1 a2 i )   \ R: len
    begin dup r@ < while
        2 pick over + c@ (fdc)
        2 pick 2 pick + c@ (fdc)
        <> if r> drop drop drop drop false exit then
        1+
    repeat r> drop drop drop drop true ;

\ --- conditional compilation: [if] [else] [then] [defined] [undefined] ---
\ As the standard's reference implementation has them. [ELSE] does all the
\ skipping: it reads words, line after line, until the matching [THEN], or an
\ [ELSE] at the same level. `level` counts the [IF]s still open. The three words
\ count wherever they appear, in what would be a comment or a string too. With
\ no next line the skip ends quietly, so one inside an evaluated string ends
\ with the string.
: [else]    ( -- )
    1 begin                                       ( level )
        begin parse-word dup while                ( level c-addr u )
            2dup s" [if]" (ci=) if  2drop 1+
            else 2dup s" [else]" (ci=) if  2drop  dup 1 = if  1-  then
            else s" [then]" (ci=) if  1-  then
            then then
            dup 0= if  drop exit  then
        repeat 2drop
    refill 0= until drop ; immediate
: [if]      ( flag -- )  0= if  postpone [else]  then ; immediate
: [then]    ( -- ) ; immediate
: [defined] ( "name" -- flag )
    parse-word find if  drop true  else  2drop false  then ; immediate
: [undefined] ( "name" -- flag )  postpone [defined] 0= ; immediate

\ --- text attributes ---
\ COLOR sets the foreground from the 16-color QBasic/VGA palette (0 black,
\ 1 blue, 2 green, 3 cyan, 4 red, 5 magenta, 6 brown, 7 white; 8-15 the
\ bright variants) and BACKGROUND sets what is behind the text from the same
\ palette; BOLD and REVERSE turn one attribute on; NORMAL resets
\ everything. The (attr!) primitive emits nothing when stdout is not a
\ terminal, so these words are safe anywhere — piped output never contains
\ escape bytes.
: color ( n -- ) 0 max 15 min (attr!) ;
: background ( n -- ) 0 max 15 min 20 + (attr!) ;
: bold ( -- ) 16 (attr!) ;
: reverse ( -- ) 17 (attr!) ;
: normal ( -- ) 18 (attr!) ;
: italic ( -- ) 19 (attr!) ;

\ --- markdown rendering ---
\ Help pages and tutorials are Markdown; on a terminal the pager renders the
\ common constructs — "## " headings bold with the hashes stripped, indented
\ code/table blocks cyan, `code` spans cyan and **bold** spans bold with the
\ markers stripped. Markdown pages opt in via (mk?) (more/list page Forth
\ source and stay plain), and the pass only runs on a terminal, so piped
\ output stays byte-identical to the file — tests and scripts depend on it.
variable (mk?)                           \ render the current page as markdown?
3 constant (mk-code)                     \ cyan: `code` spans + indented blocks
variable (mk-b)                          \ **bold** span open?
variable (mk-i)                          \ *italic* span open?
variable (mk-c)                          \ `code` span open?
variable (mk-x)                          \ any attribute emitted on this line?
: (attr+) ( n -- )  (attr!) true (mk-x) ! ;
: (mk-flush) ( -- )                      \ end of line: reset attrs, spans stay open
    (mk-x) @ if 18 (attr!) then  false (mk-x) ! ;
: (mk-close) ( -- )                      \ end of paragraph: no span goes on past it
    false (mk-b) !  false (mk-i) !  false (mk-c) ! ;
: (mk-start) ( -- )  true (mk?) !  false (mk-x) !  (mk-close) ;   \ a new page
: (mk-live) ( -- )                       \ the attributes of the spans still open
    (mk-b) @ if 16 (attr+) then
    (mk-i) @ if 19 (attr+) then
    (mk-c) @ if (mk-code) (attr+) then ;
: (mk-hashes) ( c-addr u -- n )          \ length of the leading '#' run
    0 swap 0 ?do over i + c@ [char] # <> if leave then 1+ loop nip ;
: (mk-spaces) ( c-addr u -- n )          \ length of the leading blank run
    0 swap 0 ?do over i + c@ bl <> if leave then 1+ loop nip ;
: (mk-head?) ( c-addr u -- strip )       \ heading: hashes + a space; 0 = not one
    2dup (mk-hashes)                     ( a u n )
    dup 0= if nip nip exit then
    2dup > 0= if 2drop drop 0 exit then  \ nothing after the hashes
    rot over + c@ bl <> if 2drop 0 exit then
    nip 1+ ;
\ Toggle a span attribute. Closing resets, then re-opens whichever spans are
\ still live, so `code` inside **bold …** comes back bold when it closes.
: (mk-tog) ( var on-code -- )
    over @ if
        drop  false swap !  18 (attr+)  (mk-live)
    else
        swap true swap !  (attr+)
    then ;
: (mk-next) ( c-addr u -- ch )           \ char after the current one; -1 if none
    2 u< if drop -1 exit then  1+ c@ ;
\ At a '*' outside a code span: "**" toggles bold; a single '*' toggles
\ italic — but only opens when a printable character follows (so a lone
\ star in prose, like "5 * 3", stays literal).
: (mk-star) ( c-addr u -- c-addr' u' )
    2dup (mk-next) [char] * = if
        (mk-b) 16 (mk-tog)  2 /string exit then
    (mk-i) @ if
        (mk-i) 19 (mk-tog)  1 /string exit then
    2dup (mk-next) dup bl <> swap 0> and if
        (mk-i) 19 (mk-tog)  1 /string exit then
    [char] * emit  1 /string ;
: (mk-span) ( c-addr u -- )              \ `code` / **bold** / *italic* spans
    begin dup 0> while
        over c@ [char] ` = if
            (mk-c) (mk-code) (mk-tog)  1 /string
        else over c@ [char] * =  (mk-c) @ 0= and if
            (mk-star)
        else
            over c@ emit  1 /string
        then then
    repeat 2drop ;
: (mk-new?) ( c-addr u -- f )             \ blank, a list item or a table row?
    dup 0= if  2drop true exit  then     \ (its leading blanks are off)
    over c@ [char] | = if  2drop true exit  then
    2dup (mk-next) bl = if  drop c@ dup [char] - = swap [char] * = or exit  then
    2drop false ;
\ A span may go on from one line to the next, up to the end of its paragraph.
\ The attributes do not: they are reset at the end of each line and set again
\ behind the next one's indentation, so a pause or a quit finds none left on.
: (mk-line) ( c-addr u -- )              \ render one markdown line
    2dup (mk-head?) ?dup if
        (mk-close)  16 (attr+)  /string type  (mk-flush) exit then
    2dup (mk-spaces) dup 4 u< 0= if
        drop  (mk-close)  (mk-code) (attr+)  type  (mk-flush) exit then
    >r  over r@ type  r> /string
    2dup (mk-new?) if (mk-close) then
    (mk-live)  (mk-span) (mk-flush) ;

\ --- pager: print a file fd, pausing each screenful ---
256 constant (pg-bufsz)
variable (pg-buf)                        \ line buffer (heap, lazy)
variable (pg-row)                        \ lines shown since last pause
variable (pg-quit)                       \ true once the user pressed q
: (pg-buf@) ( -- a )
    (pg-buf) @ ?dup if exit then
    (pg-bufsz) allocate abort" help: out of memory" dup (pg-buf) ! ;
: (pg-prompt) ( -- )
    reverse ." -- more (space=page, q=quit) --" normal key cr
    dup [char] q = swap [char] Q = or if  true (pg-quit) !  then
    0 (pg-row) ! ;
: (pg-count) ( -- )                      \ account one printed line, maybe pause
    1 (pg-row) +!
    (tty?) 0= if exit then                 \ piped: no --more-- pause, ever
    (pg-row) @ screen-height 1 - < 0= if (pg-prompt) then ;
: (pg-line) ( c-addr u -- )
    (mk?) @ (otty?) and if (mk-line) else type then
    cr  (pg-count) ;
\ --- buffered line reader for the docs browser ---
\ read-line issues one read() syscall per byte (see its comment), which is fine
\ for occasional lines but not for help/apropos scanning the whole docs corpus
\ — one `help <word>` cost ~546k read() calls. This reader refills a 4 KB chunk
\ via READ-FILE and hands out lines from it: same results as read-line into
\ (pg-buf) (truncation, CRLF strip, EOF flag), ~4000x fewer syscalls.
\ One shared chunk, so it serves ONE fd at a time: every user below reads its
\ file start-to-close with no other (bl-line) consumer in between, and resets
\ with (bl0) on entry (fd numbers are reused after close, so staleness cannot
\ be detected — it must be declared). Not a general read-line replacement:
\ read-line's statelessness stays the contract everywhere else (pipes, user fds).
\
\ A lookup reads every page, a quarter of a million bytes, so the work done for
\ each byte is kept to a scan and a copy, and no variable is stored to for one.
\ A variable is in the dictionary, next to compiled code. Storing there can be
\ slow on x86-64, and costs some 20 microseconds under qemu, which drops what it
\ had translated of the page.
4096 constant (bl-bufsz)
variable (bl-buf)                        \ chunk buffer (heap, lazy)
variable (bl-pos)  variable (bl-len)     \ consumed / valid bytes in the chunk
: (bl-buf@) ( -- a )
    (bl-buf) @ ?dup if exit then
    (bl-bufsz) allocate abort" help: out of memory" dup (bl-buf) ! ;
: (bl0) ( -- )  0 (bl-pos) !  0 (bl-len) ! ;
: (bl-more) ( fileid -- more? ior )      \ is there a byte to take? refills
    (bl-pos) @ (bl-len) @ < if  drop true 0 exit  then
    >r (bl-buf@) (bl-bufsz) r> read-file ( u ior )
    ?dup if  nip false swap exit  then
    dup (bl-len) !  0 (bl-pos) !  0<> 0 ;
: (bl-keep) ( count c-addr u -- count' ) \ add to the line what there is room for
    >r over (pg-bufsz) swap -  r> min >r ( count c-addr )   \ R: length
    over (pg-buf@) + r@ cmove  r> + ;
: (bl-line) ( fileid -- u2 flag ior )    \ read-line semantics, into (pg-buf)
    >r 0                                 ( count )          \ R: fileid
    begin
        r@ (bl-more) ?dup if             ( count false ior )
            nip r> drop  over 0> swap exit  then
        0= if  r> drop  dup 0> 0 exit  then                 \ EOF
        (bl-buf@) (bl-pos) @ +  (bl-len) @ (bl-pos) @ -     ( count a n )
        2dup 10 (index-of)  tuck > >r    ( count a k )      \ R: fileid LF?
        dup r@ if 1+ then (bl-pos) +!
        (bl-keep)  r> if                 \ LF: the line is whole
            dup 0> if                    \ strip a trailing CR if present
                dup 1- (pg-buf@) + c@ 13 = if 1- then
            then
            r> drop  true 0 exit
        then
    again ;

\ page-file: page a file fd a screenful at a time. Always closes the fd. Returns
\ a read-error flag (true if read-line failed) rather than aborting — it is a
\ shared helper called from contexts that hold their own resources (e.g. (man-in)
\ keeps a directory fd open), so a non-local abort here would skip their cleanup.
\ Each caller decides whether to abort.
: page-file ( fileid -- read-error? )
    0 (pg-row) ! false (pg-quit) !  false (mk?) !   \ arbitrary files: plain
    (bl0) >r
    begin
        r@ (bl-line)                        ( u flag ior )
        if  2drop  ." (read error)" cr  r> close-file drop  true exit  then  \ I/O error
        if  (pg-buf@) swap (pg-line)
        else  drop  r> close-file drop  false exit  then   \ EOF: done, no error
        (pg-quit) @ if  r> close-file drop  false exit  then  \ user quit: not an error
    again ;

\ page-mem: the same pager over a block of text already in memory (the capture
\ log — see LIST). No fd, no read errors, and no line-length cap: (pg-line)
\ types a slice of the block in place, where the file path copies through the
\ 256-byte (pg-buf). Bookkeeping lives in variables, off the data stack.
variable (pm-a)  variable (pm-u)          \ the block being paged: addr, bytes left
: (pm-nl) ( -- n )                        \ bytes before the next LF, or all of them
    (pm-u) @ 0 ?do
        (pm-a) @ i + c@ 10 = if  i unloop exit  then
    loop  (pm-u) @ ;
: (page-mem) ( c-addr u -- )
    0 (pg-row) ! false (pg-quit) !  false (mk?) !   \ Forth source: plain
    (pm-u) !  (pm-a) !
    begin (pm-u) @ 0> while
        (pm-nl)                           ( linelen )
        (pm-a) @ over (pg-line)           ( linelen )
        (pg-quit) @ if  drop exit  then
        dup (pm-u) @ < if 1+ then         ( consumed, +1 for the newline )
        dup (pm-a) +!  (pm-u) @ swap - (pm-u) !
    repeat ;

\ Does the line begin with "## " (an entry heading / tutorial step boundary)?
: (head?) ( c-addr u -- f )
    3 u< if drop false exit then
    dup c@ [char] # =
    over 1+ c@ [char] # = and
    swap 2 + c@ bl = and ;

\ Page a file's preamble: top of file to the first "## " heading. Closes the fd.
: (page-preamble) ( fileid -- read-error? )
    0 (pg-row) ! false (pg-quit) !  (mk-start)      \ help pages are markdown
    (bl0) >r
    begin
        r@ (bl-line)                        ( u flag ior )
        if  2drop  ." (read error)" cr  r> close-file drop  true exit  then
        0= if  drop  r> close-file drop  false exit  then     \ EOF
        (pg-buf@) over (head?) if  drop  r> close-file drop  false exit  then
        (pg-buf@) swap (pg-line)
        (pg-quit) @ if  r> close-file drop  false exit  then
    again ;

\ --- HELP: topic summaries and per-word entries from the docs dirs ---
512 constant (mpath-sz)
create (mpath) (mpath-sz) allot          \ "<dir>/<name>" scratch path
variable (md-dir)  variable (md-dirn)    \ current dir for (build-path)
variable (mn-t)    variable (mn-tn)      \ requested topic
variable (mn-found)
: (build-path) ( name namelen -- c-addr u )   \ "<dir>/<name>" in (mpath); u=0 if too long
    \ Bail out (empty, unopenable path) rather than overrun (mpath) when the
    \ docs dir + filename won't fit — guards against long BASICFORTH_DOCS values.
    dup (md-dirn) @ + 1+  (mpath-sz) > if  2drop (mpath) 0 exit  then
    >r                                          ( name )   \ R: namelen
    (md-dir) @ (mpath) (md-dirn) @ cmove
    [char] / (mpath) (md-dirn) @ + c!
    (mpath) (md-dirn) @ + 1+  r@  cmove
    (mpath)  (md-dirn) @ 1+ r> + ;
\ Topic pass: find <topic>.md (folded match) and print its preamble.
: (ht-in) ( dir-addr dir-u -- )
    (mn-found) @ if 2drop exit then
    (md-dirn) ! (md-dir) !
    (md-dir) @ (md-dirn) @ r/o open-file if drop exit then   ( fileid )
    >r
    begin
        r@ (gd@) (gd-size) (getdents)            ( n )
        dup 0> while
        (gd@) + (gd@)                            ( end ptr )
        begin 2dup u> while                      ( end ptr )
            dup (de-name) dup (cstr-len)         ( end ptr name namelen )
            2dup (ends-md?) if
                2dup 3 - (mn-t) @ (mn-tn) @ (fd=) if
                    (build-path) r/o open-file
                    if drop else (page-preamble) drop true (mn-found) ! then
                    2drop r> close-file drop exit
                then
            then
            2drop  dup (de-reclen) +
        repeat 2drop
    repeat drop
    r> close-file drop ;

\ Word pass: does a "## " heading line name the target word? Headings list the
\ word(s) an entry documents, then the stack effect — so the token scan stops
\ at "(". Matching is case-insensitive only (words may legitimately contain
\ '-' or '_', so no fold here).
variable (hh-a)  variable (hh-u)           \ heading text after "## "
variable (hh-1st)                          \ scanning the first token?

\ A word entry states a STACK EFFECT; a prose section heading does not. Without
\ that test every word of a prose heading registers as an entry, and since a
\ collision APPENDS rather than shadows, `## See Also` in 29 reference pages made
\ `help see` print its real entry followed by 28 unrelated cross-reference
\ blocks. `## Double and mixed precision` did the same to `help and`.
\
\ The effect is what the caller must supply and is left with, so it is also the
\ right thing to key on: a heading without one is not describing a word. Note a
\ locals declaration does NOT count and must not — `{: a b | c :}` leaves `c`
\ off the stack entirely, and everything after `--` inside it is free-form text
\ the compiler ignores, so it cannot be trusted the way a stack comment can.
\ Locals are how a word is built, not what it takes (docs/Help_System.md).
variable (hh-eff)                          \ must a heading here carry one?

\ A stack effect is "( ... )" -- an OPENING token that is exactly "(", and not
\ the heading's first token (there the "(" is the word `(` itself), CLOSED by a
\ ")" somewhere after it. Blank-delimited, so the opener is a "(" preceded by a
\ blank and followed by a blank.
\
\ The closing half is not pedantry: without it `## foo (` and `## foo ( x` both
\ counted as entries, which is a predicate that tests for a parenthesis rather
\ than for an effect. A heading that opens an effect and never closes it is
\ malformed, and the suite says so by name rather than quietly indexing it.
: (head-eff?) ( -- f )
    (hh-u) @ 2 < if  false exit  then       \ a computed limit needs the guard
    (hh-u) @ 1 ?do
        i (hh-a) @ + c@ [char] ( =
        i 1- (hh-a) @ + c@ bl = and if
            i 1+ (hh-u) @ = if  false unloop exit  then   \ nothing left to close it
            i 1+ (hh-a) @ + c@ bl = if
                (hh-u) @ i 1+ ?do
                    i (hh-a) @ + c@ [char] ) = if  true unloop unloop exit  then
                loop
                false unloop exit
            then
        then
    loop  false ;

: (head-word?) ( c-addr u -- f )
    dup 3 < if 2drop false exit then
    3 - (hh-u) !  3 + (hh-a) !  true (hh-1st) !
    (hh-eff) @ if  (head-eff?) 0= if  false exit  then  then
    0                                       ( i )
    begin dup (hh-u) @ < while
        dup (hh-a) @ + c@ bl = if 1+ else
            dup                             ( i j )   \ scan to the token's end
            begin dup (hh-u) @ < if dup (hh-a) @ + c@ bl <> else false then
            while 1+ repeat
            tuck swap -                     ( j tok-u )
            2dup - (hh-a) @ +  swap         ( j tok-a tok-u )
            over c@ [char] ( =  over 1 = and if
                \ a bare "(" is the stack effect — except as the heading's
                \ FIRST token, where it is the word "(" itself
                (hh-1st) @ if
                    2dup (mn-t) @ (mn-tn) @ (ci=) if 2drop drop true exit then
                then
                2drop drop false exit
            then
            2dup (mn-t) @ (mn-tn) @ (ci=) if  2drop drop true exit  then
            2drop  false (hh-1st) !
        then
    repeat drop false ;
variable (hw-hit)                          \ inside a matched entry?
variable (hw-any)                          \ printed any entry from this file?
variable (hw-t)  variable (hw-tn)          \ this file's topic name, sans .md
\ Topic header before a file's FIRST matched entry — "Memory:" — so each
\ group of entries names the page it came from (and what to `help` for the
\ related words). Printed lazily, because (page-entry) streams: a hit is
\ only known once the scan is already inside the file.
: (hw-head) ( -- )
    (hw-any) @ if exit then
    bold (hw-t) @ (hw-tn) @ type [char] : emit normal
    cr (pg-count)  cr (pg-count) ;
\ Print EVERY entry whose "## " heading names the target word — a word like
\ `begin` heads several entries (begin…until, begin…again, begin…while…repeat).
\ Each heading re-decides whether the lines after it print. Closes the fd.
: (page-entry) ( fileid -- found? )
    0 (pg-row) ! false (pg-quit) !  (mk-start)      \ help pages are markdown
    false (hw-hit) !  false (hw-any) !
    (bl0) >r
    begin
        r@ (bl-line)                        ( u flag ior )
        if  2drop  r> close-file drop  (hw-any) @ exit  then   \ I/O error
        0= if  drop  r> close-file drop  (hw-any) @ exit  then \ EOF
        ( u )
        (pg-buf@) over (head?) if
            (pg-buf@) over (head-word?) dup (hw-hit) !
            if  (hw-head) true (hw-any) !  then
        then
        (hw-hit) @ if  (pg-buf@) swap (pg-line)  else  drop  then
        (pg-quit) @ if  r> close-file drop  (hw-any) @ exit  then
    again ;
\ A docs directory's ROLE comes from its basename, and these are the only two
\ that carry one -- everything else is an ordinary reference section.
: (lessons?) ( dir-a dir-u -- flag )    \ does this dir hold lessons?
    (basename) (lessons-sub) (basename) (ci=) ;
: (guides?) ( dir-a dir-u -- flag )     \ ...or single-word Guide headings?
    (basename) s" Guides" (ci=) ;
\ Scan every reference page in a dir for the word's entries — all pages are
\ visited even after a hit, so a word documented in several places shows every
\ entry. Tutorials dirs are skipped — their "## " headings are lesson steps,
\ not word entries.
: (hw-in) ( dir-addr dir-u -- )
    2dup (lessons?) if 2drop exit then
    \ Guides is the deliberate exception: its headings are single tokens with no
    \ stack effect, and every one of them IS a topic -- that is the convention
    \ the suite enforces for that section. Everywhere else a heading must state
    \ an effect to count as a word entry.
    2dup (guides?) 0= (hh-eff) !
    (md-dirn) ! (md-dir) !
    (md-dir) @ (md-dirn) @ r/o open-file if drop exit then   ( fileid )
    >r
    begin
        r@ (gd@) (gd-size) (getdents)            ( n )
        dup 0> while
        (gd@) + (gd@)                            ( end ptr )
        begin 2dup u> while                      ( end ptr )
            dup (de-name) dup (cstr-len)         ( end ptr name namelen )
            2dup (ends-md?) if
                2dup 3 - (hw-tn) ! (hw-t) !      \ topic name for (hw-head)
                2dup (build-path) r/o open-file
                if drop else
                    (page-entry) if  true (mn-found) !  then
                then
            then
            2drop  dup (de-reclen) +
        repeat 2drop
    repeat drop
    r> close-file drop ;

\ Bare help: list each section's topics in three columns; the Tutorials
\ section is left to `tutorials`.
: (help-in) ( dir-addr dir-u -- )
    2dup (lessons?) if 2drop exit then
    (collect-in)
    (tn-n) @ 0= if exit then               \ no topics here → no header
    (tn-sort)
    (sec-a) @ (sec-u) @ type cr
    (3col) ;
\ The tutorials listing shows each file's title line — our convention is
\ "# <Name> — <what you'll learn>", so the title doubles as the description.
: (tut-path) ( name u -- c-addr u )        \ "<dir>/<name>.md"; u=0 if too long
    (build-path) dup 0= if exit then
    dup 3 + (mpath-sz) > if 2drop (mpath) 0 exit then
    2dup +  s" .md" drop  swap 3 cmove
    3 + ;
: (title?) ( fileid -- c-addr u true | false )   \ first line, sans "# "; closes fd
    (bl0) >r r@ (bl-line)                  ( u flag ior )
    r> close-file drop
    if 2drop false exit then               \ read error: no title
    0= if drop false exit then             \ empty file
    dup 3 < if drop false exit then
    (pg-buf@) c@     [char] # <> if drop false exit then
    (pg-buf@) 1+ c@  bl        <> if drop false exit then
    (pg-buf@) 2 + swap 2 -  true ;
\ A row is "<name>  <description>", and the NAME is the one you type -- the
\ filename, sans .md. It used to be the title's first word, which is the same
\ thing only by luck: a package lesson is <pkg>::<page>.md while its title
\ reads "# Greeting -- ...", so the listing advertised a name `tutorial`
\ refused. The description is what the title says after its em dash.
20 constant (tut-fw)                       \ the name column. A longer name pushes
                                           \ its description right; truncating the
                                           \ one thing you must type would be worse
: (emdash?) ( c-addr -- flag )             \ does U+2014 start here? (E2 80 94)
    dup c@ 226 <> if drop false exit then
    dup 1+ c@ 128 <> if drop false exit then
    2 + c@ 148 = ;
variable (td-at)                           \ offset of the first em dash, or -1
: (td-find) ( c-addr u -- )
    -1 (td-at) !
    dup 3 < if 2drop exit then
    2 - 0 ?do
        dup i + (emdash?) if  i (td-at) !  leave  then
    loop  drop ;
: (td-blanks) ( a u -- a' u' )             \ drop leading blanks
    begin dup 0> while
        over c@ bl > if exit then
        1 /string
    repeat ;
: (td-trim) ( a u -- a' u' )               \ ...and one separator, if it is next
    (td-blanks)
    dup 0= if exit then
    over c@ dup [char] - = swap [char] : = or if  1 /string (td-blanks)  then ;
variable (td-na)  variable (td-nu)         \ the row's name, for the prefix test
: (td-sep?) ( ch -- flag )                 \ what may follow the name
    dup bl <= swap dup [char] - = swap [char] : = or or ;
\ Only a WHOLE leading word counts. Matching bytes alone truncated mid-word --
\ `A.md` titled "# Amazing Things" listed as "mazing Things", and `Sound.md`
\ titled "# Soundtracks ..." as "tracks ...". The name has to be followed by
\ the end of the title or a separator before any of it is dropped.
: (td-unname) ( ta tu -- da du )           \ drop a leading copy of the name
    dup (td-nu) @ < if exit then
    over (td-nu) @  (td-na) @ (td-nu) @  (ci=) 0= if exit then
    dup (td-nu) @ = if  (td-nu) @ /string exit  then     \ the title IS the name
    2dup drop (td-nu) @ + c@ (td-sep?) 0= if exit then   \ mid-word: leave it be
    (td-nu) @ /string (td-trim) ;
\ Without the em dash the title is not in our convention, so fall back to the
\ whole of it -- minus a leading copy of the name, which would otherwise print
\ twice: "NoDash   NoDash a title with no em dash". A plain "-" or ":" where
\ the em dash should be is the near miss worth absorbing too.
: (tut-desc) ( ta tu -- da du )            \ the title past its dash, else all of it
    2dup (td-find)
    (td-at) @ 0< if  (td-unname) exit  then
    (td-at) @ 3 + /string (td-trim) ;
: (tut-pad) ( u -- )                       \ close the name column
    (tut-fw) swap - dup 0> if spaces else drop space then ;
: (tut-line) ( i -- )                      \ one row: the name you type, then why
    space space
    (tn-ptr-at) @ count                    ( name u )
    2dup (td-nu) ! (td-na) !               \ (tut-desc) needs it, to not repeat it
    2dup (tut-path) dup 0= if 2drop type cr exit then   ( name u pa pu )
    r/o open-file if drop type cr exit then             ( name u fileid )
    (title?) 0= if type cr exit then                    ( name u ta tu )
    (tut-desc) dup 0= if 2drop type cr exit then        ( name u da du )
    2swap 2dup type nip (tut-pad)                       ( da du )
    type cr ;
: (tuts-in) ( dir-addr dir-u -- )          \ tutorials: only the Tutorials sections
    2dup (lessons?) 0= if 2drop exit then
    2dup (md-dirn) ! (md-dir) !            \ (tut-path) builds against this dir
    (collect-in)
    (tn-n) @ 0= if exit then
    (tn-sort)
    (tn-n) @ 0 ?do  i (tut-line)  loop ;

: tutorials ( -- )
    (docs-path) nip 0= if  ." (BASICFORTH_DOCS not set)" cr exit  then
    ." Tutorials (start one with:  tutorial <name>):" cr
    ['] (tuts-in) (each-dir) ;

: help ( ["name"] -- )
    parse-word                              ( c-addr u )
    (docs-path) nip 0= if  2drop ." (BASICFORTH_DOCS not set)" cr exit  then
    \ A page sets its own bold and colors and ends each styled line with a
    \ reset, so start from one: a color left on would only reach line one.
    normal
    dup 0= if                               \ bare help: the topic listing
        2drop
        ['] (help-in) (each-dir)
        ." Tutorials:  type  tutorials  to list the interactive tutorials." cr cr
        ." help <topic>  - that topic's summary       (help stack)" cr
        ." help <word>   - one word's entry           (help allot)" cr
        exit
    then
    (mn-tn) ! (mn-t) !  false (mn-found) !
    ['] (ht-in) (each-dir)                  \ topic first: the page preamble
    (mn-found) @ if exit then
    ['] (hw-in) (each-dir)                  \ then a word: its entry block
    (mn-found) @ 0= if
        ." no help for " (mn-t) @ (mn-tn) @ type
        ."   (try:  help  or  apropos <keyword>)" cr
    then ;

\ --- APROPOS: list topics whose file contains <keyword> (case-insensitive) ---
variable (akw)  variable (akn)           \ requested keyword
variable (ap-l)  variable (ap-ln)  variable (ap-k)  variable (ap-kn)   \ scratch
: (ci-at?) ( pos -- f )                  \ keyword matches line at byte offset pos?
    0
    begin dup (ap-kn) @ < while
        2dup + (ap-l) @ + c@ (lc)
        over (ap-k) @ + c@ (lc)
        <> if 2drop false exit then
        1+
    repeat 2drop true ;
: (ci-has?) ( line u kw ku -- f )        \ does line contain kw (case-insensitive)?
    (ap-kn) ! (ap-k) ! (ap-ln) ! (ap-l) !
    (ap-kn) @ 0= if true exit then
    (ap-ln) @ (ap-kn) @ < if false exit then
    (ap-ln) @ (ap-kn) @ -                ( lastpos )
    0 begin 2dup < 0= while              ( last i )
        dup (ci-at?) if 2drop true exit then
        1+
    repeat 2drop false ;
: (file-has-kw?) ( name namelen -- f )   \ open <dir>/<name>, true if any line has kw
    (build-path) r/o open-file if drop false exit then   ( fileid )
    (bl0) >r
    begin
        r@ (bl-line)                        ( u flag ior )
        if  2drop r> close-file drop false exit  then
        if  (pg-buf@) swap (akw) @ (akn) @ (ci-has?)
            if  r> close-file drop true exit  then
        else  drop r> close-file drop false exit  then
    again ;
: (apropos-in) ( dir-addr dir-u -- )
    (md-dirn) ! (md-dir) !
    (md-dir) @ (md-dirn) @ r/o open-file if drop exit then   ( fileid )
    >r
    begin
        r@ (gd@) (gd-size) (getdents)            ( n )
        dup 0> while
        (gd@) + (gd@)                            ( end ptr )
        begin 2dup u> while                      ( end ptr )
            dup (de-name) dup (cstr-len)         ( end ptr name namelen )
            2dup (ends-md?) if
                2dup (file-has-kw?) if      \ print "topic (section)"
                    2dup 3 - type
                    space [char] ( emit
                    (md-dir) @ (md-dirn) @ (basename) type
                    [char] ) emit cr
                then
            then
            2drop  dup (de-reclen) +
        repeat 2drop
    repeat drop
    r> close-file drop ;
: apropos ( "keyword" -- )
    parse-word                              ( c-addr u )
    dup 0= if 2drop ." usage: apropos <keyword>" cr exit then
    (akn) ! (akw) !
    (docs-path) nip 0= if  ." (BASICFORTH_DOCS not set)" cr exit  then
    ['] (apropos-in) (each-dir) ;

\ Print the version string — line 1 of the startup banner, and what `-v`
\ prints. Supplied by the (version-str) primitive so it always matches the
\ build.
: version ( -- )  (version-str) type ;

\ The notice line 2 of the startup banner points at. Printed inline rather
\ than paged out of the LICENSE file: an installed binary cannot reliably
\ find that file, and a promise made in the banner must not be able to fail.
: license ( -- )
    cr
    ." BasicForth - a Forth environment for ARM64 and x86-64 Linux" cr
    ." Copyright (C) 2026 Brandon Blodget" cr cr
    ." This program is free software; you can redistribute it and/or modify" cr
    ." it under the terms of the GNU General Public License version 2 as" cr
    ." published by the Free Software Foundation." cr cr
    ." As a special exception, programs written in BasicForth may be" cr
    ." distributed with it under any license. See LICENSE-EXCEPTION." cr cr
    ." This program is distributed in the hope that it will be useful, but" cr
    ." WITHOUT ANY WARRANTY; without even the implied warranty of" cr
    ." MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU" cr
    ." General Public License for more details." cr cr
    ." The full text is in the LICENSE file of the source distribution, or" cr
    ." at https://www.gnu.org/licenses/old-licenses/gpl-2.0.html" cr ;

\ --- SHELL-LIKE WORDS: navigate and inspect the filesystem from the REPL.
\ `cd` changes the real process directory (so relative include/open agree with
\ it); session.fs stays pinned to the startup directory. Path tokens come from
\ parse-word, so they can't contain spaces yet.
: pwd ( -- )  (cwd) type cr ;
\ Expand a leading ~ to $HOME: only "~" or "~/sub" expand ("~" -> HOME,
\ "~/sub" -> HOME + "/sub"). "~user" is a different, unsupported form and is left
\ unchanged, as is a token without a leading ~ or one where HOME is unset. The
\ result is bounded by (tilde-sz): an over-long HOME+tail is left unexpanded
\ rather than overrunning the buffer. Reuses (sp-add) from the session builder.
1024 constant (tilde-sz)
create (tilde-buf) (tilde-sz) allot
: (tilde-expand) ( c-addr u -- c-addr2 u2 )
    dup 0= if exit then                        \ empty -> unchanged
    over c@ [char] ~ = 0= if exit then         \ no leading ~ -> unchanged
    dup 1 > if                                 \ "~x...": only "~/..." expands
        over 1+ c@ [char] / = 0= if exit then  \   "~user" is unsupported -> unchanged
    then
    (home-dir) nip 0= if exit then             \ HOME unset -> leave ~ (chdir errors)
    (home-dir) nip  over 1- +                  ( c-addr u need )  \ HOME + (token past ~)
    (tilde-sz) 1- > if exit then               \ need >= buffer/chdir limit -> leave ~
    (tilde-buf) (sp-end) !
    (home-dir) (sp-add)                        \ HOME
    1 /string (sp-add)                         \ the rest of the token after the ~
    (tilde-buf) (sp-end) @ over - ;            \ ( c-addr2 u2 )
\ Parse the next token as a path, expanding a leading ~ to $HOME. Used by every
\ path-taking shell word so ~ works uniformly (cd / pushd / ls / cat / more).
: (parse-path) ( -- c-addr u )  parse-word (tilde-expand) ;
: cd ( "path" -- )
    (parse-path)                            ( c-addr u )   \ ~ already expanded
    dup 0= if  2drop  (startup-dir)  then   \ bare cd -> startup (home) directory
    2dup chdir                              ( c-addr u ior )
    if  ." cd: cannot access " type cr  abort  else  2drop  then ;

\ ls: list a directory (the current one by default), one entry per line, using
\ the same getdents machinery as the help browser. "." and ".." are skipped.
: (dotdir?) ( c-addr u -- f )            \ is the name "." or ".."?
    dup 1 = if  drop c@ [char] . =  exit  then
    dup 2 = if  drop dup c@ [char] . = swap 1+ c@ [char] . = and  exit  then
    2drop false ;
: ls ( "[dir]" -- )
    (parse-path)                            ( c-addr u )
    dup 0= if  2drop s" ."  then            \ no argument -> current directory
    r/o open-file if  drop ." ls: cannot open directory" cr abort  then  ( fileid )
    >r
    begin
        r@ (gd@) (gd-size) (getdents)        ( n )
        dup 0< if  ." ls: read error" cr  r> close-file drop abort  then  \ negative errno
        dup 0> while                          ( n )
        (gd@) +  (gd@)                         ( end ptr )
        begin 2dup u> while                    ( end ptr )
            dup (de-name) dup (cstr-len)       ( end ptr name namelen )
            2dup (dotdir?) 0= if  type cr  else  2drop  then   ( end ptr )
            dup (de-reclen) +                  ( end nextptr )
        repeat 2drop
    repeat drop
    r> close-file drop ;

\ cat: dump a file to stdout (no paging). Reuses the pager's line buffer for
\ chunked reads. more: page a file a screenful at a time (built on page-file).
\ (`page` already means clear-screen, so the paged viewer is `more`.)
\ Error paths ABORT after reporting (closing any open file first), so the REPL
\ shows the message and no " ok" — a failed command must not look like success.
: cat ( "file" -- )
    (parse-path)                            ( c-addr u )
    dup 0= if  2drop ." usage: cat <file>" cr abort  then
    r/o open-file if  drop ." cat: cannot open file" cr abort  then  ( fileid )
    >r
    begin
        (pg-buf@) (pg-bufsz) r@ read-file   ( u2 ior )
        if  ." cat: read error" cr  drop  r> close-file drop abort  then   ( u2 )
        dup 0>                               ( u2 f )   \ 0 bytes (no error) = EOF
    while                                    ( u2 )
        \ Write to stdout via write-file (fd 1) rather than TYPE, so a write
        \ failure (broken pipe, ENOSPC) is surfaced instead of silently ignored.
        (pg-buf@) swap 1 write-file          ( ior )
        if  ." cat: write error" cr  r> close-file drop abort  then
    repeat  drop
    r> close-file drop ;
: more ( "file" -- )
    (parse-path)                            ( c-addr u )
    dup 0= if  2drop ." usage: more <file>" cr abort  then
    r/o open-file if  drop ." more: cannot open file" cr abort  then  ( fileid )
    \ page-file closed the fd and reported any read error; abort so a failed
    \ `more` doesn't return " ok". Safe here: top-level word, no fd held.
    page-file if  abort  then ;

\ list: page the capture log — BASIC's LIST, your whole program at once. The log
\ IS the file image (the seeded file text plus every line captured since), so
\ this shows a word defined seconds ago exactly like one loaded from disk — no
\ "unsaved changes" caveat to print, and no current file required: a scratch
\ session lists what you have typed, the way BASIC lists before you SAVE.
: list ( -- )
    (log) cell+ @ 0= if
        ." nothing to list — define a word, or load <name>" cr  exit  then
    (log) @ (log) cell+ @ (page-mem) ;

\ Directory stack: pushd saves the current dir (absolute) and cd's to a new one;
\ popd returns to the most recently saved dir; dirs lists current + saved (top
\ first). Saved paths are absolute, so popd is correct across intervening cds.
16   constant (ds-max)                     \ max directory-stack depth
1024 constant (ds-slot)                    \ max bytes per saved path
variable (ds-buf)                          \ heap: (ds-max)*(ds-slot) path bytes (lazy)
create  (ds-len) (ds-max) cells allot      \ length of each saved path
variable (ds-n)                            \ number of saved entries
: (ds-buf@) ( -- a )
    (ds-buf) @ ?dup if exit then
    (ds-max) (ds-slot) * allocate abort" pushd: out of memory" dup (ds-buf) ! ;
: (ds-slot-at) ( i -- a )  (ds-slot) * (ds-buf@) + ;
: (ds-len-at)  ( i -- a )  cells (ds-len) + ;
: (ds-store) ( c-addr u i -- )             \ save path (c-addr u) into slot i
    >r
    dup r@ (ds-len-at) !                    \ (ds-len)[i] := u
    r> (ds-slot-at)  swap cmove ;           \ copy the bytes into slot i
: (ds-fetch) ( i -- c-addr u )  dup (ds-slot-at) swap (ds-len-at) @ ;
: pushd ( "dir" -- )
    (parse-path)                            ( c-addr u )
    dup 0= if  2drop ." usage: pushd <dir>" cr abort  then
    (ds-n) @ (ds-max) < 0= if  2drop ." pushd: stack full" cr abort  then
    \ save the current dir BEFORE cd (into slot n; commit n only if cd succeeds)
    (cwd) dup (ds-slot) < 0= if             ( c-addr u cwd-a cwd-u )
        2drop 2drop ." pushd: path too long" cr abort  then
    (ds-n) @ (ds-store)                     ( c-addr u )
    2dup chdir if  ." pushd: cannot access " type cr abort  then  ( c-addr u )
    2drop  1 (ds-n) +! ;
: popd ( -- )
    (ds-n) @ 0= if  ." popd: directory stack empty" cr abort  then
    \ Try the restore BEFORE popping, so a failed chdir (the saved dir vanished)
    \ keeps the entry on the stack instead of silently losing it.
    (ds-n) @ 1- (ds-fetch)                   ( c-addr u )   \ top entry; not popped yet
    chdir if  ." popd: cannot restore directory" cr abort  then
    -1 (ds-n) +! ;                           \ restored OK -> now pop the entry
: dirs ( -- )                              \ current dir, then saved dirs top-first
    (cwd) type
    (ds-n) @ 0 ?do
        space  (ds-n) @ 1- i - (ds-fetch) type
    loop  cr ;

\ --- TUTORIAL: walk a docs file one "## " step at a time, returning to the
\ REPL after each step so you can type the examples, then  next / back  to move.
\ A tutorial is just a <name>.md file in the docs dirs (resolved like MAN); each
\ level-2 heading "## ..." starts a new step, and the title + intro before the
\ first heading is step 1.
80 constant (tut-max)
create (tut-name) (tut-max) allot         \ stable copy of the current tutorial name
variable (tut-nlen)                        \ its length (0 = no tutorial started)
variable (tut-step)                        \ current step (1-based)
variable (tut-total)                       \ last step number in the file (0 = not
                                           \ yet known — set when a scan reaches EOF)
variable (tut-found)                       \ matching file located this pass?
variable (tut-existed)                     \ requested step existed in the file?
variable (ts-want)                         \ step (print-step) should print
variable (ts-cur)                          \ step counter while scanning
variable (ts-any)                          \ printed any line of the wanted step?
: (print-step) ( fileid -- existed? )      \ print step (ts-want); paged; close file
    \ The scan continues past the wanted step to the END of the file, counting
    \ the "## " headings, so the footer can show "step 7/24". The total is
    \ recorded only when EOF is reached (an I/O error or a pager quit that
    \ never gets there leaves the previous value).
    \ NORMAL first: a color or background the reader left on would otherwise
    \ be what PAGE clears to, and would last until the first styled line.
    normal  (tty?) if page then
    0 (pg-row) ! false (pg-quit) !  (mk-start)      \ tutorials are markdown
    1 (ts-cur) !  false (ts-any) !
    (bl0) >r
    begin
        r@ (bl-line)                       ( u flag ior )
        if  2drop  r> close-file drop (ts-any) @ exit  then     \ I/O error
        0= if  drop  r> close-file drop                         \ EOF
            (ts-cur) @ (tut-total) !
            (ts-any) @ exit  then
        ( u )                                                   \ got a line
        (pg-buf@) over (head?) if  1 (ts-cur) +!  then          \ step boundary
        (ts-cur) @ (ts-want) @ =  (pg-quit) @ 0=  and if
            (pg-buf@) swap (pg-line) true (ts-any) !
        else  drop  then
    again ;
variable (tut-strict)                      \ true: this pass looks in Tutorials dirs only
: (tut-in) ( dir-addr dir-u -- )           \ scan one docs dir for <name>.md
    (tut-found) @ if 2drop exit then
    (tut-strict) @ if
        2dup (lessons?) 0= if 2drop exit then
    then
    (md-dirn) ! (md-dir) !
    (md-dir) @ (md-dirn) @ r/o open-file if drop exit then   ( fileid )
    >r
    begin
        r@ (gd@) (gd-size) (getdents)           ( n )
        dup 0> while
        (gd@) + (gd@)                           ( end ptr )
        begin 2dup u> while                     ( end ptr )
            dup (de-name) dup (cstr-len)        ( end ptr name namelen )
            2dup (ends-md?) if
                2dup 3 - (tut-name) (tut-nlen) @ (ci=) if
                    true (tut-found) !
                    (build-path) r/o open-file  ( end ptr fileid ior )
                    if drop else (print-step) (tut-existed) ! then
                    2drop r> close-file drop exit
                then
            then
            2drop  dup (de-reclen) +
        repeat 2drop
    repeat drop
    r> close-file drop ;
: (tut-go) ( -- )                          \ show (tut-step) of the current tutorial
    false (tut-found) !  false (tut-existed) !
    (tut-step) @ (ts-want) !
    (docs-path) nip 0= if  ." (BASICFORTH_DOCS not set)" cr exit  then
    true (tut-strict) !  ['] (tut-in) (each-dir)   \ Tutorials dirs win a name clash
    (tut-found) @ 0= if                            \ (Strings is a lesson AND a help
        false (tut-strict) !  ['] (tut-in) (each-dir)   \ topic) — then any docs page
    then
    (tut-found) @ 0= if
        ." no tutorial named " (tut-name) (tut-nlen) @ type ."  (try TUTORIALS)" cr
        0 (tut-nlen) ! exit
    then
    (tut-existed) @ 0= if
        ." -- end of '" (tut-name) (tut-nlen) @ type ." ' --" cr
        ." Type  back  to review,  end-tutorial  to leave, or  tutorial <name>  to start another." cr
        (tut-step) @ 1 > if -1 (tut-step) +! then         \ clamp so back works
        exit
    then
    cr ." [ step " (tut-step) @ 0 u.r
    (tut-total) @ ?dup if  ." /" 0 u.r  then
    ." :  next   back   step [n] = replay/jump   end-tutorial ]" cr ;
defer (step-val?)                          \ ( a u -- n true | false ) value-name
:noname 2drop false ; is (step-val?)       \ lookup; real body after (nt-by-name)
: (step#?) ( -- n true | false )           \ parse optional step: number or value
    >in @ >r  parse-word                    ( a u )
    dup 0= if 2drop r> drop false exit then
    2dup 0 0 2swap >number nip              ( a u ud u2 )
    0= if  drop nip nip  r> drop  true exit  then   \ fully numeric: ( n true )
    2drop                                   ( a u )
    (step-val?) if  r> drop  true exit  then        \ a value's contents
    r> >in !  false ;                       \ neither: un-parse it
: tutorial ( "name" ["step"] -- )
    parse-word (tut-max) min                ( c-addr u )
    dup 0= if 2drop
        ." usage: tutorial <name> [step]   then  next / back / step  to move" cr
        tutorials exit
    then
    dup (tut-nlen) !                        ( c-addr u )
    >r (tut-name) r> cmove
    1 (tut-step) !  0 (tut-total) !         \ total re-learned from the new file
    (step#?) if 1 max (tut-step) ! then     \ tutorial chase 10 = resume there
    (tut-go) ;
: next ( -- )
    (tut-nlen) @ 0= if ." (start a tutorial first: tutorial <name>)" cr exit then
    1 (tut-step) +! (tut-go) ;
: back ( -- )
    (tut-nlen) @ 0= if ." (start a tutorial first: tutorial <name>)" cr exit then
    (tut-step) @ 1 > if -1 (tut-step) +! then (tut-go) ;
: step ( ["step"] -- )                     \ replay current step; step 10 = jump
    (step#?)                                ( n true | false )
    (tut-nlen) @ 0= if
        if drop then
        ." (start a tutorial first: tutorial <name>)" cr exit
    then
    if 1 max (tut-step) ! then
    (tut-go) ;
: end-tutorial ( -- )                      \ drop the bookmark; definitions remain
    (tut-nlen) @ 0= if ." (no tutorial in progress)" cr exit then
    0 (tut-nlen) !
    ." (tutorial ended -- your definitions remain)" cr ;

\ ===== .MODULE : the words in your module =====
\ WORDS dumps the whole dictionary (~330 built-ins); .MODULE shows just what YOU
\ added on top of core.fs — your module — the BASIC "LIST": "what have I built?".
\ It walks the dictionary list (newest-first: link at offset 0, flags+len at
\ offset 8 with the length in the low 5 bits, name at offset 10) from LATEST back
\ to (sw-mark) — the dictionary head captured when core.fs finished loading.
\
\ A word past that mark is yours if you typed it or if it is in the module's own
\ file. The rest came from files that file (or you) loaded; one REQUIRE can bring
\ in hundreds, so those are counted on a last line and not listed. The load-once
\ sentinels, (inc:<file>), are nobody's words and are not counted at all.
variable (sw-mark)                          \ LATEST at end of core.fs (module start)

: (sw-name) ( nt -- c-addr u )              \ name slice of a dictionary entry
    dup 10 +  swap 8 + c@ 31 and ;
: (s=) ( a1 u1 a2 u2 -- f )                 \ exact string equality
    rot 2dup <> if  2drop 2drop  false exit  then
    drop                                     ( a1 a2 u )
    0 ?do  over i + c@  over i + c@  <> if  2drop  false unloop exit  then  loop
    2drop true ;
: (nt-meta) ( nt -- off len srcid )          \ source-metadata fields of a header
    dup 8 + c@ 31 and 10 + 7 + -8 and +      ( cp-addr )
    dup 16 + l@  over 14 + w@  rot 12 + w@ ;
: (sw-anon?) ( nt -- f )                    \ :noname entry (empty name)?
    8 + c@ 31 and 0= ;
: (sw-end?) ( nt -- nt f )                  \ true when nt is the boundary or chain end
    dup (sw-mark) @ =  over 0= or ;
variable (sw-own)                           \ source id of the module's own file, or 0
: (sw-own!) ( -- )
    0 (sw-own) !  1
    begin  dup (source-path) dup while       ( id c-addr u )
        (mod-path) (mod-path-len) @ (s=) if  (sw-own) !  exit  then
        1+
    repeat  2drop drop ;
\ Where a module word came from: 0 = yours, else the id of the file that brought
\ it, or -1 for an entry .MODULE leaves out (a :noname, a load-once sentinel).
: (sw-src) ( nt -- srcid | 0 | -1 )
    dup (sw-anon?) if  drop -1 exit  then
    dup (sw-name) 5 min s" (inc:" (s=) if  drop -1 exit  then
    (nt-meta) nip nip                        ( srcid )
    dup (sw-own) @ = if  drop 0  then ;
: (sw-count) ( srcid -- n )
    >r  0 (latest@)
    begin (sw-end?) 0= while
        dup (sw-src) r@ = if  swap 1+ swap  then  @  repeat  drop  r> drop ;
: (sw-list) ( -- )                           \ your words, by name
    (latest@)
    begin (sw-end?) 0= while
        dup (sw-src) 0= if  dup (sw-name) type space  then  @  repeat  drop  cr ;
: (sw-others) ( -- n )                       \ words that other files brought in
    0 (latest@)
    begin (sw-end?) 0= while
        dup (sw-src) 0> if  swap 1+ swap  then  @  repeat  drop ;
: (sw-files) ( -- )                          \ the files they came from, in load order
    false 1                                  ( any? id )
    begin  dup (source-path) dup while       ( any? id c-addr u )
        2 pick (sw-count) if
            3 pick if  ." , "  then  (basename) type  nip true swap
        else  2drop  then
        1+
    repeat  2drop 2drop ;

: .module ( -- )
    \ with piped input (session-init) never ran to record the startup file
    (session-on) @ 0=  (mod-path-len) @ 0=  and if  (mod-startup!)  then
    (sw-own!)
    0 (sw-count) ?dup if
        dup .  1 = if ." word" else ." words" then
        ."  in this module (newest first):" cr
        (sw-list)
    else
        ." (empty module — no words defined yet)" cr
    then
    (sw-others) ?dup if  ." and " .  ." from " (sw-files) cr  then ;

\ ===== USES : which module words reference a given word =====
\ `uses <word>` lists the module words whose source mentions <word> as a whole
\ token (case-insensitive) — a grep over your own definitions, handy before
\ renaming something. It resolves each word's source the way SEE does — from the
\ capture log for words typed at the REPL, or from the file for words LOADed /
\ INCLUDEd — so it covers everything .MODULE lists, skipping only <word>'s own
\ defining line. A :noname group that is the current action of a deferred word
\ is covered too, reported as (:noname is <name>); superseded groups are not.
variable (uses-xt)
: (src-of) ( xt -- c-addr u true | false )  \ captured source span of xt, if any
    (uses-xt) !
    (dir) cell+ @ 3 cells /                 ( count )
    begin dup 0> while
        1-  dup 3 cells * (dir) @ +         ( i rec )       \ newest record first
        dup 2 cells + @ (uses-xt) @ = if    ( i rec )       \ rec's xt == target?
            dup @ (log) @ +  swap cell+ @   ( i c-addr u )
            rot drop  true exit
        then
        drop                                ( i )
    repeat
    drop  false ;

variable (u-src)   variable (u-srclen)
variable (u-tgt)   variable (u-tgtlen)   variable (u-pos)
: (u-ws?) ( i -- f )  (u-src) @ + c@ 33 < ;     \ char at offset i is a delimiter?
: (word-in?) ( src u t tu -- f )            \ does src contain t as a whole token (ci)?
    (u-tgtlen) !  (u-tgt) !  (u-srclen) !  (u-src) !
    0 (u-pos) !
    begin (u-pos) @ (u-srclen) @ < while
        (u-pos) @ (u-ws?) if  1 (u-pos) +!
        else
            (u-pos) @                       ( tok-start )
            begin (u-pos) @ (u-srclen) @ <  (u-pos) @ (u-ws?) 0=  and
            while  1 (u-pos) +!  repeat
            (u-src) @ over +  (u-pos) @ rot -   ( tok-addr tok-len )
            (u-tgt) @ (u-tgtlen) @ (ci=) if  true exit  then
        then
    repeat
    false ;

\ Source of a FILE-loaded word (srcid >= 1): read its file once and index into
\ it. (uf-buf) caches the most recently read file's whole contents, so a run of
\ words from the same file — the common case — costs a single read. Reuses SEE's
\ span reader ((sf-*)).
variable (uf-srcid)  variable (uf-buf)  variable (uf-len)
: (uf-free) ( -- )  (uf-buf) @ if  (uf-buf) @ free drop  0 (uf-buf) !  then  0 (uf-srcid) ! ;
: (uf-want) ( srcid -- ok? )                \ ensure (uf-buf) holds this srcid's file
    dup (uf-srcid) @ = if  drop  (uf-buf) @ 0<>  exit  then   \ already cached
    (uf-free)
    dup (source-path) dup 0= if  2drop drop  false exit  then  ( srcid c-addr u )
    r/o open-file if  drop  false exit  then  ( srcid fileid )
    (sf-fid) !                                ( srcid )
    (sf-fid) @ file-size if                   ( srcid lo hi )
        2drop  (sf-fid) @ close-file drop  drop  false exit  then
    drop  dup (sf-need) !                     ( srcid size )
    allocate if                               ( srcid a )
        drop  (sf-fid) @ close-file drop  drop  false exit  then
    dup (sf-buf) !  (uf-buf) !                ( srcid )
    (sf-read)
    (sf-got) @ (uf-len) !
    (uf-srcid) !
    (sf-fid) @ close-file drop
    true ;
: (file-span) ( off len srcid -- c-addr u true | false )
    (uf-want) 0= if  2drop  false exit  then  ( off len )
    over (uf-len) @ <  0= if  2drop false exit  then       \ off past EOF
    over (uf-len) @ swap -  min               ( off u )    \ u = min(len, uf-len-off)
    swap (uf-buf) @ +  swap  true ;

\ --- header introspection: word type, code span, recorded source ---
\ Every header (named or :noname) records its Flags2 type, code span, and source
\ metadata; these read them back. (nt-src) resolves the recorded source from the
\ capture log (srcid 0) or the source file. (anon-owner) answers "which deferred
\ word currently runs this :noname?" — the identity USES reports a live
\ anonymous definition by, as (:noname is <name>).
: (nt-type) ( nt -- type )  9 + c@ 15 and ;  \ Flags2 word-type code
: (nt>code) ( nt -- xt len )                 \ a word's code span, from its header
    dup 8 + c@ 31 and 10 + 7 + -8 and +      ( cp-addr )
    dup @  swap 8 + l@ ;
: (xt>nt) ( xt -- nt true | false )          \ header owning this xt (incl. :noname)
    (latest@)
    begin dup while                          ( xt nt )
        dup 8 + c@ 64 and 0= if
            2dup (xt-of) = if  nip true exit  then
        then
        @
    repeat
    2drop  false ;
: (nt-src) ( nt -- c-addr u true | false )   \ a header's recorded source (log/file)
    dup (nt-meta)                            ( nt off len srcid )
    dup 0= if                                \ REPL word: source from the capture log
        drop 2drop  (nt>code) drop  (src-of)  exit  then
    >r >r >r drop r> r> r>  (file-span) ;    \ file word: (off len srcid)
: (anon-owner) ( xt -- nt true | false )     \ deferred word whose CURRENT action is xt
    (latest@)
    begin dup while                          ( xt nt )
        dup 8 + c@ 64 and 0= if
            dup (nt-type) 1 = if
                2dup (xt-of) defer@ = if  nip true exit  then
            then
        then
        @
    repeat
    2drop  false ;

variable (uses-t)  variable (uses-tu)  variable (uses-n)
variable (uh-xt)  variable (uh-off)  variable (uh-len)  variable (uh-srcid)
: (word-src) ( nt -- c-addr u true | false )  \ source of the in-force def named by nt
    dup (sw-anon?) if  drop  false exit  then  \ :noname: no name to look up — an empty
                                               \ name would MATCH the newest anon; use
                                               \ (nt-src) for a specific anon's source
    dup (sw-name) (find-meta)                 ( nt xt off len srcid flag )
    0= if  2drop 2drop drop  false exit  then  \ name not currently defined
    (uh-srcid) !  (uh-len) !  (uh-off) !  (uh-xt) !   ( nt )
    (xt-of) (uh-xt) @ <> if  false exit  then  \ a shadowed (not in-force) entry → skip
    (uh-srcid) @ 65535 = if  false exit  then  \ primitive: no source
    (uh-srcid) @ 0= if
        (uh-xt) @ (src-of)                     \ REPL word: from the capture log
    else
        (uh-off) @ (uh-len) @ (uh-srcid) @ (file-span)   \ file word: from its source file
    then ;
: (uses-hit?) ( nt -- f )                   \ does this word reference the target?
    dup (sw-name) (uses-t) @ (uses-tu) @ (ci=) if  drop false exit  then  \ skip its own def
    (word-src) if  (uses-t) @ (uses-tu) @ (word-in?)  else  false  then ;
: (uses-anon?) ( nt -- f )                  \ live :noname group referencing the target?
    dup (nt>code) drop (anon-owner) 0= if  drop  false exit  then  ( nt owner )
    (sw-name) (uses-t) @ (uses-tu) @ (ci=) if  drop false exit  then  \ skip its own `is` line
    (nt-src) if  (uses-t) @ (uses-tu) @ (word-in?)  else  false  then ;
: (.anon) ( nt -- )                         \ label a LIVE anon by its deferred word
    ." (:noname is "  (nt>code) drop (anon-owner) drop (sw-name) type  ." )" ;
: uses ( "name" -- )
    parse-word  dup 0= if  2drop  ." usage: uses <word>" cr  exit  then
    (uses-tu) !  (uses-t) !
    0 (uses-n) !
    (uses-t) @ (uses-tu) @ type ."  is used by:"
    (latest@)
    begin  dup (sw-mark) @ <>  over 0<>  and  while   ( nt )
        dup (sw-anon?) if                    \ a :noname group: report it if it is the
            dup (uses-anon?) if              \ CURRENT action of some deferred word
                space  dup (.anon)  1 (uses-n) +!  then
        else
            dup (uses-hit?) if  space  dup (sw-name) type  1 (uses-n) +!  then
        then
        @
    repeat  drop
    (uf-free)                                  \ release the cached source file
    (uses-n) @ 0= if  ."  (none)"  then  cr ;

\ ===== Deferred-word introspection: ACTION-OF + SEE's binding report =====
\ `defer@` (asm) reads a deferred word's action cell. ACTION-OF is the checked,
\ named form. SEE uses them to append what a deferred word currently does:
\ uninitialized / bound to a named word / set by a logged assignment line.

: (nt-by-name) ( c-addr u -- nt true | false )   \ in-force header for a name
    (find-nt)  dup if  true  then ;

\ (step-val?) real body: fetch a VALUE's contents by name, for the optional
\ step argument of tutorial/step. Only type-2 (value) words execute — a value
\ just pushes its cell, so this is side-effect free; anything else is refused
\ and the caller un-parses the token.
:noname ( c-addr u -- n true | false )
    (nt-by-name) 0= if false exit then       ( nt )
    dup (nt-type) 2 <> if drop false exit then
    (nt>code) drop execute  true ;  is (step-val?)

: action-of ( "name" -- xt )                 \ a deferred word's current action
    parse-word 2dup (nt-by-name) 0= if
        type ." : not found" cr abort  then  ( c-addr u nt )
    dup (nt-type) 1 <> if
        drop type ." : not a deferred word" cr abort  then
    nip nip  (xt-of) defer@ ;

: (xt>name) ( xt -- c-addr u true | false )  \ NAME owning this xt (:noname skipped)
    (xt>nt) 0= if  false exit  then          ( nt )
    dup (sw-anon?) if  drop false exit  then
    (sw-name) true ;

\ --- last direct-assignment line in the log targeting a given name ---
variable (t2-fa) variable (t2-fu)            \ a line's first token
variable (t2-pa) variable (t2-pu)            \ ...second-to-last token
variable (t2-la) variable (t2-lu)            \ ...last token
variable (l2-src) variable (l2-len) variable (l2-pos)
: (l2-ws?) ( i -- f )  (l2-src) @ + c@ 33 < ;
: (last2!) ( a u -- )                        \ record first + last two tokens
    (l2-len) !  (l2-src) !  0 (l2-pos) !
    0 (t2-fu) !  0 (t2-pu) !  0 (t2-lu) !
    begin (l2-pos) @ (l2-len) @ < while
        (l2-pos) @ (l2-ws?) if  1 (l2-pos) +!
        else
            (l2-pos) @                       ( tok-start )
            begin (l2-pos) @ (l2-len) @ <  (l2-pos) @ (l2-ws?) 0=  and
            while  1 (l2-pos) +!  repeat
            (t2-la) @ (t2-pa) !  (t2-lu) @ (t2-pu) !
            (l2-src) @ over +  (t2-la) !  (l2-pos) @ swap - (t2-lu) !
            (t2-fu) @ 0= if  (t2-la) @ (t2-fa) !  (t2-lu) @ (t2-fu) !  then
        then
    repeat ;
variable (sb-t)  variable (sb-tu)            \ the binding target being searched
: (assign-line?) ( a u -- f )                \ "... is <target>" / "... to <target>"?
    (last2!)
    (t2-fa) @ (t2-fu) @ s" \" (ci=) if  false exit  then   \ not a comment line
    (t2-la) @ (t2-lu) @ (sb-t) @ (sb-tu) @ (ci=) 0= if  false exit  then
    (t2-pa) @ (t2-pu) @ s" is" (ci=)
    (t2-pa) @ (t2-pu) @ s" to" (ci=)  or ;
variable (sb-a)  variable (sb-u)             \ best (= last) matching line
: (last-assign?) ( -- f )                    \ leaves the line in (sb-a)/(sb-u)
    0 (sb-a) !
    (log) @ (rd-a) !  (log) cell+ @ (rd-u) !
    begin (rd-u) @ 0> while
        10 (rd-chpos)                        ( linelen )
        (rd-a) @ over (assign-line?) if
            (rd-a) @ (sb-a) !  dup (sb-u) !
        then
        dup (rd-u) @ < if 1+ then
        dup (rd-a) +!  (rd-u) @ swap - (rd-u) !
    repeat
    (sb-a) @ 0<> ;

variable (sb-xt)  variable (sb-len)  variable (sb-act)
: (see-binding) ( -- )                       \ SEE's report for a deferred word
    (see-a) @ (see-u) @ (nt-by-name) 0= if  exit  then   ( nt )
    dup (nt-type) 1 <> if  drop exit  then   \ only deferred words
    (nt>code)  (sb-len) !  dup (sb-xt) !  defer@ (sb-act) !
    (sb-act) @  (sb-xt) @  (sb-xt) @ (sb-len) @ +  within if
        ." \ currently: uninitialized" cr  exit  then   \ still the uninit stub
    (sb-act) @ (xt>name) if                  ( c-addr u )
        ." \ currently: ' " type ."  is " (see-a) @ (see-u) @ type cr  exit  then
    (sb-act) @ (xt>nt) if                    ( nt )    \ a :noname — its own header
        dup (sw-anon?) if                    \ carries the recorded source
            (nt-src) if
                ." \ currently: " cr  type  (uf-free)  exit  then
            (uf-free)
        else drop then
    then
    ." \ currently: an unnamed word (no recorded source)" cr ;
' (see-binding) is (see-post)

\ ===== (eval+log): compile source text as a new binding + log it =====
\ DEFINE's back end: evaluate text as if typed at the prompt, append it to the
\ capture log, and index it for SEE. The result is a plain session binding
\ (srcid 0) — SAVE appends it like anything typed interactively.
8192 constant (el-max)                      \ max source bytes of one definition handled
create (el-src) (el-max) allot              \ scratch copy (survives a log realloc)
variable (ev-d0)                            \ stack depth before the re-evaluation
: (eval+log) ( c-addr u -- )                \ evaluate source as a new def + log it (srcid 0)
    dup (el-max) > if  2drop exit  then      ( c-addr u )
    >r  (el-src) r@ cmove  r>               ( u )       \ copy out (survive log realloc)
    (log) cell+ @  >r                       ( u )       \ R: log-off
    (el-src) over (log) (buf-append)        ( u )       \ append source to the log
    (nl) 1 (log) (buf-append)               ( u )       \ + a newline separator
    depth (ev-d0) !
    (log) @ r@ +  over  (evaluate-lines)    ( u )       \ compile from the log copy
    begin depth (ev-d0) @ > while  drop  repeat        \ a definition group must
                                            \ leave nothing: drop its leftovers
                                            \ (they sit above our u) so the
                                            \ caller's stack frame cannot shift
    r>  over  (latest@) (dir-add)           ( u )       \ index the new word's source
    drop  true (dirty) ! ;

\ ===== sh : run a Linux command (the rest of the line) via the shell =====
\ `sh <command...>` runs the rest of the input line as a shell command, the way
\ you'd type it at a terminal — `sh ls -la`, `sh git status`. It is a thin word
\ over the (system) primitive (/bin/sh -c). Output goes straight to the terminal;
\ the exit status is discarded (call (system) yourself if you want it). `sh` runs
\ a transient command, so nothing is captured to the module. See
\ docs/Shelling_Out.md.
\
\ Bare `sh` opens an interactive shell instead: the user's $SHELL, or /bin/sh.
\ The message names the program actually started, so the two fallbacks (here and
\ in the command string) must agree; both treat an empty $SHELL as unset.
\ Only at a terminal: with piped input the shell would swallow the lines meant
\ for us, so there it prints the usage line.
: (shell-name) ( -- c-addr u )
    s" SHELL" getenv  dup 0= if  2drop  s" /bin/sh"  then  (basename) ;
: (sub-shell) ( -- )
    ." Starting a " (shell-name) type
    ."  sub-shell; type exit to return to BasicForth." cr
    \ An empty IFS stands in for quotes, which s" cannot hold: it keeps a
    \ path with a space in one piece.
    s" IFS=; exec ${SHELL:-/bin/sh}" (system) drop ;
: sh ( "[command]<eol>" -- )
    10 parse                                 ( c-addr u )   \ the rest of the input line
    begin  dup 0> if  over c@ bl =  else  false  then  while
        1 /string                            \ trim leading spaces left after "sh"
    repeat
    dup 0= if
        2drop  (tty?) if  (sub-shell)  else  ." usage: sh <command>" cr  then  exit
    then
    (system) drop ;

\ ===== Pipes: run a command and capture its output (or feed its input) =====
\ open-pipe spawns `/bin/sh -c <cmd>` with one end of a pipe replacing the
\ child's stdout (r/o: read what it prints) or stdin (w/o: write what it
\ reads). The fileid it returns is ordinary — read-file, read-line, write-file
\ and write-line all work on it unchanged. Finish with close-pipe, NOT
\ close-file: close-pipe also reaps the child and returns its exit status
\ (close-file would leak a zombie process). r/w is refused (EINVAL ior): one
\ process blocking on both directions of a pipe is a deadlock trap. A child
\ that prints more than the kernel's pipe buffer (~64 KB) blocks until we
\ read, so drain the pipe before close-pipe. Signatures follow gforth.
: open-pipe  ( c-addr u fam -- fileid ior )
    (popen)  dup 0< if  negate 0 swap  else  0  then ;
: close-pipe ( fileid -- wretval wior )   \ wretval = child's exit status
    (pclose) dup 0< if  negate 0 swap  else  0  then ;

\ ===== EDIT: open a word's source in an external editor, then splice+reload =====
\ `edit <name>` writes the word's current source to a temp file, opens it in your
\ editor ($VISUAL, else $EDITOR, else vi), and on a clean exit SPLICES the new
\ text into the module file over the binding it edited, then RELOADS the module
\ — an edit is a MUTATION ("that text was wrong"), and reload rebuilds every
\ caller by construction (words are defined before use in a file), so no
\ propagation pass is needed and the file never accumulates edit history. The
\ binding must live in the module file: if it was typed this session (or the
\ file layout is newer than the header metadata), edit first CONVERGES —
\ unsaved work is auto-saved (a mutation implies the file is current), a
\ reload re-stamps everything — and retries. The temp file sits next to the
\ module ("<module>.edit.fs", removed afterwards — the .fs suffix so editors
\ filetype-detect Forth), so parallel sessions collide only when editing the
\ SAME module — which is already a conflict. Bare `edit` (no name) opens the
\ CURRENT MODULE FILE itself and reloads it on a change.
create (et-path) (cf-max) 16 + allot         \ "<module>.edit.fs"
: (edit-tmp) ( -- c-addr u )                \ module-adjacent temp path
    (cur-file-len) @ 0= if  s" /tmp/basicforth-edit.fs" exit  then   \ scratch (define)
    (et-path) (sp-end) !
    (cur-file@) (sp-add)  s" .edit.fs" (sp-add)
    (et-path)  (sp-end) @ over - ;
variable (er-fid)  variable (er-buf)  variable (er-len)
: (edit-write) ( src-addr src-u -- ok? )    \ write the source span to the temp file
    (edit-tmp) w/o create-file if  drop 2drop  false exit  then  ( src-addr src-u fid )
    dup >r  write-file  r> close-file drop  0= ;             \ ok? = (write ior = 0)
: (read-all) ( c-addr u -- a u2 true | false )  \ slurp a file into a fresh allocation
    r/o open-file if  drop  false exit  then      ( fid )
    (er-fid) !
    (er-fid) @ file-size if  2drop  (er-fid) @ close-file drop  false exit  then  ( lo hi )
    drop  dup (er-len) !                     ( size )        \ assume < 4 GB
    allocate if  drop  (er-fid) @ close-file drop  false exit  then   ( a )
    dup (er-buf) !
    (er-len) @  (er-fid) @  read-file        ( u2 ior )
    (er-fid) @ close-file drop
    if  drop  (er-buf) @ free drop  false exit  then         ( u2 )
    (er-buf) @ swap true ;                   ( c-addr u2 true )
: (edit-read) ( -- c-addr u true | false )  (edit-tmp) (read-all) ;
create (em-cmd) (cf-max) 64 + allot          \ "editor '<path>'" command line
: (run-editor) ( path-a path-u -- status )  \ open <path> in $VISUAL/$EDITOR/vi
    (em-cmd) (sp-end) !
    s" ${VISUAL:-${EDITOR:-vi}} '" (sp-add)
    (sp-add)                                 \ the path (single-quoted)
    s" '" (sp-add)
    (em-cmd)  (sp-end) @ over -  (system) ;
: (edit-run) ( -- status )  (edit-tmp) (run-editor) ;
: (em-run)   ( -- status )  (cur-file@) (run-editor) ;
: (edit-rm) ( -- )                          \ remove the temp file (best effort)
    (edit-tmp)                               ( path-a path-u )  \ materialize BEFORE
    (em-cmd) (sp-end) !                      \ moving (sp-end) — (edit-tmp) uses it too
    s" rm -f '" (sp-add)
    (sp-add)                                 \ the path
    s" '" (sp-add)
    (em-cmd)  (sp-end) @ over -  (system) drop ;
variable (ed-pre)  variable (ed-pu)          \ temp-file image before the editor ran
: (edit-cycle) ( src-a src-u -- new-a new-u true | false )   \ the temp-file round trip
    \ Shared by `edit` and `define`; messages report via the (msg:) prefix.
    (edit-write) 0= if  (msg:) ." cannot write temp file" cr  false exit  then
    (edit-read) 0= if  (msg:) ." cannot read temp file" cr  false exit  then  ( pre-a pre-u )
    (ed-pu) !  (ed-pre) !                     \ pre-image: what the editor was given
    (edit-run) ?dup if                        ( status )
        (ed-pre) @ free drop  (edit-rm)
        (msg:) ." editor exited with status " . cr  false exit  then
    (edit-read) 0= if
        (ed-pre) @ free drop  (edit-rm)
        (msg:) ." cannot read temp file" cr  false exit  then  ( c-addr u )
    (edit-rm)
    2dup (ed-pre) @ (ed-pu) @ (s=) if         \ file untouched (e.g. vi :q! exits 0)
        drop free drop  (ed-pre) @ free drop
        (msg:) ." unchanged" cr  false exit  then
    (ed-pre) @ free drop
    true ;
: (edit-src) ( src-addr src-u -- new? )     \ DEFINE's cycle: evaluate + log the result
    (edit-cycle) 0= if  false exit  then      ( new-a new-u )
    true (skip-capture) !                     \ keep THIS command line out of the log
    (latest@) >r                              \ R: LATEST before compiling
    2dup (eval+log)  drop free drop           \ compile + log; release the slurp
    (latest@) r> = if
        (msg:) ." no change" cr  false exit  then   \ the source defined nothing new
    true ;
: (edit-module) ( -- )                      \ bare `edit`: open the module FILE, then reload
    \ Edits the file in place on disk (no temp copy). Unsaved work is
    \ auto-saved BEFORE the editor opens, so it sees the session's state.
    \ Unchanged file → no reload.
    (session-on) @ 0= if  (msg:) ." no active session" cr  exit  then
    (cur-file-len) @ 0= if
        (msg:) ." no current file — save <name> to start one, or load <name>" cr  exit  then
    (dirty) @ if  (save)  then               \ the editor must see the session's state
    (cur-file@) (read-all) 0= if
        (msg:) ." cannot read " (cur-file@) type cr  exit  then   ( pre-a pre-u )
    (ed-pu) !  (ed-pre) !
    (em-run) ?dup if                         ( status )
        (ed-pre) @ free drop
        (msg:) ." editor exited with status " . cr  exit  then
    (cur-file@) (read-all) 0= if
        (ed-pre) @ free drop
        (msg:) ." cannot read " (cur-file@) type cr  exit  then   ( a u )
    2dup (ed-pre) @ (ed-pu) @ (s=) if        \ file untouched → keep the session as-is
        drop free drop  (ed-pre) @ free drop
        (msg:) ." unchanged" cr  exit  then
    drop free drop  (ed-pre) @ free drop
    reload ;

\ --- the splice: file[off, off+len) ← the editor's text, atomically, verified ---
: (edit-span?) ( nt -- off len true | false )   \ nt's span, in the CURRENT module file
    (nt-meta)                                ( off len srcid )
    dup 0=  over 65535 =  or if  drop 2drop  false exit  then
    (source-path)  (cur-file@) (s=) 0= if  2drop  false exit  then
    true ;
variable (es-off)  variable (es-len)         \ the target span in the file
variable (es-src)  variable (es-su)          \ the text the span must still hold
variable (es-na)   variable (es-nu)          \ the replacement (editor) text
variable (es-fa)   variable (es-fu)          \ the module file image
variable (es-fid)
: (es-put) ( c-addr u -- ok? )  (es-fid) @ write-file 0= ;
: (es-put-new) ( ok -- ok )                  \ the new text, newline-terminated
    (es-na) @  (es-nu) @  (es-put)  and
    (es-nu) @ 0<>  over and
    if  (es-na) @ (es-nu) @ + 1- c@ 10 <> if
        (nl) 1 (es-put) drop  then  then ;
: (es-write) ( -- ok? )                      \ [0,off) + new (+ nl) + [off+len,end) → .new+rename
    (cur-file@) (name>paths)
    (path-b) (path-b-len) @ w/o create-file if  drop  false exit  then
    (es-fid) !
    (es-fa) @  (es-off) @  (es-put)          \ [0, off)
    (es-put-new)                             \ the new text, in place
    (es-fa) @ (es-off) @ + (es-len) @ +      ( ok? post-a )
    (es-fu) @  (es-off) @ (es-len) @ +  -    ( ok? post-a post-u )
    (es-put)  and                            \ [off+len, end)
    (es-fid) @ close-file 0=  and            ( ok? )
    dup 0= if  exit  then
    (path-b) (path-b-len) @  (path-a) (path-a-len) @  rename-file 0= and ;
: (es-warn) ( -- )                           \ warn: new text calls later-defined words
    \ The splice stays in place — if the new text really calls a word defined
    \ AFTER it (a helper the auto-save just appended, say), the reload below
    \ will fail with a clear line error; this warning names the culprits so
    \ the fix is obvious: bare `edit` and move them above. Token scan, so a
    \ mention inside a comment can false-positive (warning only, harmless).
    \ (A designed auto-fix — move the dependencies up — is recorded in
    \ Module_Architecture.md, to be built if this warning proves a pain.)
    (latest@)
    begin  dup (sw-mark) @ <>  over 0<>  and  while   ( nt )
        dup (sw-anon?) 0= if
            dup (edit-span?) if              ( nt off2 len2 )
                drop
                (es-off) @ (es-len) @ +  swap u>  0= if   \ off2 >= span end
                    dup (sw-name)            ( nt name nu )
                    2dup (es-na) @ (es-nu) @ 2swap (word-in?) if
                        (msg:) ." warning: " (see-a) @ (see-u) @ type
                        ."  uses " type ." , defined later in the file" cr
                    else  2drop  then
                then
            then
        then
        @
    repeat
    drop ;
: (edit-splice) ( -- ok? )                   \ verify the span, then rewrite the file
    (cur-file@) (read-all) 0= if
        (msg:) ." cannot read " (cur-file@) type cr  false exit  then
    (es-fu) !  (es-fa) !
    (es-off) @ (es-len) @ +  (es-fu) @  u>
    if  true  else
        (es-fa) @ (es-off) @ +  (es-len) @  (es-src) @ (es-su) @  (s=) 0=
    then
    if  (es-fa) @ free drop
        (msg:) ." file changed on disk — nothing spliced (reload and retry)" cr
        false exit  then
    (es-warn)
    (es-write)                               ( ok? )
    (es-fa) @ free drop
    dup 0= if  (msg:) ." cannot write " (cur-file@) type cr  then ;
: (edit-sync) ( -- )                        \ a mutation targets the FILE, so bring it
    \ up to date first: unsaved work is auto-saved and the module reloaded (no
    \ prompt — an edit implies the file is current, and the reload re-stamps
    \ the source metadata so spans and the forward-reference check are exact).
    \ The discard verbs (new/load/bye) keep the save-first prompt; snapshots
    \ are git's job (sh git commit).
    (dirty) @ if  (save)  reload  then ;
: (edit-target) ( nt -- )                   \ temp-edit nt's source, splice the file, reload
    dup (edit-span?) 0= if  drop  exit  then  ( nt off len )
    (es-len) !  (es-off) !                   ( nt )
    (nt-src) 0= if  (msg:) ." cannot read source" cr  exit  then   ( src-a src-u )
    2dup (es-su) !  (es-src) !                \ points into the source-file cache:
    (edit-cycle) 0= if  (uf-free)  exit  then \ keep (uf-buf) alive through the splice
    2dup (es-nu) !  (es-na) !                 ( new-a new-u )
    (edit-splice)                             ( new-a new-u ok? )
    -rot drop free drop                       \ release the editor text
    (uf-free)
    if  reload  then ;
: (edit-defer) ( nt -- handled? )            \ edit what a deferred word RUNS
    (nt>code) (sb-len) !  dup (sb-xt) !  defer@ (sb-act) !
    (sb-act) @  (sb-xt) @  (sb-xt) @ (sb-len) @ +  within if
        ." edit: " (see-a) @ (see-u) @ type ."  is uninitialized — set it first:  ' <word> is "
        (see-a) @ (see-u) @ type cr  true exit  then
    (sb-act) @ (xt>name) if                  ( c-addr u )   \ bound to a named word
        ." edit: " (see-a) @ (see-u) @ type ."  is deferred — its action is "
        2dup type ." ; edit " type ."  instead" cr  true exit  then
    (sb-act) @ (xt>nt) if                    ( nt' )   \ bound to a :noname — edit
        dup (sw-anon?) if                    \ ITS group; the reload re-binds
            dup (edit-span?) if  2drop  (edit-target)  true exit  then
            drop  false exit                  \ group not in the file yet → converge
        then  drop
    then
    ." edit: " (see-a) @ (see-u) @ type ."  is deferred; its action has no editable source" cr
    true ;
: (edit-try) ( -- handled? )                 \ dispatch when the binding is reachable
    (see-a) @ (see-u) @ (nt-by-name) 0= if  false exit  then   ( nt )
    dup (nt-type) 1 = if  (edit-defer)  exit  then   \ deferred: follow the binding
    dup (edit-span?) if  2drop  (edit-target)  true exit  then
    drop  false ;
: edit ( "name" | -- )
    s" edit" (msg-u) ! (msg-a) !
    parse-word dup 0= if  2drop  (edit-module) exit  then    \ bare: edit the module file
    (see-u) !  (see-a) !
    (see-a) @ (see-u) @ (find-meta)          ( xt off len srcid flag )
    0= if  2drop 2drop
        ." edit: " (see-a) @ (see-u) @ type ."  not found" cr exit  then
    dup 65535 = if  2drop 2drop
        ." edit: " (see-a) @ (see-u) @ type ."  is a primitive (assembly); cannot edit — try: help "
        (see-a) @ (see-u) @ type cr exit  then
    2drop 2drop                              \ done with the meta cells
    (cur-file-len) @ 0= if
        ." edit: no current file — save <name> first, then edit" cr exit  then
    (edit-sync)                              \ unsaved work → auto-save + reload
    (edit-try) if  exit  then
    \ the binding isn't in the module file (saved earlier, metadata stale)
    \ → reload to converge, and retry
    reload
    (edit-try) if  exit  then
    ." edit: " (see-a) @ (see-u) @ type ."  has no editable source in " (cur-file@) type cr ;

\ ===== DEFINE: open the editor on a fresh template to create a new word =====
\ `define <name>` is `edit` for a word that doesn't exist yet: it opens your
\ editor on the template ": name" / "    ;", and on save evaluates + logs
\ whatever you wrote (multi-line formatting and comments survive — the same
\ modal cycle as `edit`). An existing word is refused ("use edit"), keeping
\ the pair symmetric: define creates, edit revises. No propagation pass — a
\ brand-new word has no callers.
create (def-buf) 64 allot                    \ template scratch (name is <= 31 chars)
variable (def-n)
: (def-c,) ( c -- )   (def-buf) (def-n) @ + c!  1 (def-n) +! ;
: (def-s,) ( c-addr u -- )  0 ?do  dup i + c@ (def-c,)  loop  drop ;
: (def-template) ( -- c-addr u )            \ ": name\n    ;\n" for the editor
    0 (def-n) !
    s" : " (def-s,)  (see-a) @ (see-u) @ (def-s,)  10 (def-c,)
    s"     ;" (def-s,)  10 (def-c,)
    (def-buf) (def-n) @ ;
: define ( "name" -- )
    s" define" (msg-u) ! (msg-a) !
    parse-word dup 0= if  2drop  (msg:) ." needs a word name" cr  exit  then
    dup 31 > if  2drop  (msg:) ." name too long (31 chars max)" cr  exit  then
    (see-u) !  (see-a) !
    (see-a) @ (see-u) @ (find-meta)          ( xt off len srcid flag )
    if  2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  is already defined — use edit" cr  exit  then
    2drop 2drop
    (def-template) (edit-src) drop ;

\ ===== DELETE: remove a definition from the module file and reload =====
\ `delete <name>` is `edit <name>` with nothing as the replacement: the word's
\ newest group is spliced OUT of the module file and the module reloads. A
\ recorded span includes its trailing newline, so no blank line is left
\ behind. Deleting the newest group of a redefined name RESURRECTS the prior
\ definition — the "undo my redefinition" the `redefined` warning invites. A
\ word that depended on the deleted one fails its replay line with an honest
\ `? name` — dependency surfacing, not dangling pointers (surgical dictionary
\ removal is unsafe under STC: callers hold compiled call addresses).
: (delete-target) ( nt -- handled? )        \ splice EMPTY text over nt's span
    dup (edit-span?) 0= if  drop  false exit  then  ( nt off len )
    (es-len) !  (es-off) !                   ( nt )
    (nt-src) 0= if  (msg:) ." cannot read source" cr  true exit  then  ( src-a src-u )
    (es-su) !  (es-src) !                    \ points into the source-file cache:
    0 (es-nu) !  0 (es-na) !                 \ keep (uf-buf) alive through the splice
    (edit-splice)                            ( ok? )
    (uf-free)
    if  reload
        ." deleted " (see-a) @ (see-u) @ type cr  then
    true ;
: (delete-try) ( -- handled? )
    (see-a) @ (see-u) @ (nt-by-name) 0= if  false exit  then   ( nt )
    (delete-target) ;
: delete ( "name" -- )
    s" delete" (msg-u) ! (msg-a) !
    parse-word dup 0= if  2drop  (msg:) ." needs a word name" cr  exit  then
    (see-u) !  (see-a) !
    (see-a) @ (see-u) @ (find-meta)          ( xt off len srcid flag )
    0= if  2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  not found" cr exit  then
    dup 65535 = if  2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  is a primitive (assembly); cannot delete" cr exit  then
    2drop 2drop
    (cur-file-len) @ 0= if
        (msg:) ." no current file — only saved words can be deleted" cr exit  then
    (edit-sync)                              \ unsaved work → auto-save + reload
    (delete-try) if  exit  then
    \ the binding isn't in the module file (saved earlier, metadata stale)
    \ → reload to converge, and retry
    reload
    (delete-try) if  exit  then
    (msg:) (see-a) @ (see-u) @ type ."  is not in " (cur-file@) type cr ;


\ ===== :e — inline mutation: retype a definition, splice the file, reload =====
\ `:e <name>` is `edit <name>` with the prompt as the editor: type the new
\ definition inline (multi-line works — the continuation prompt appears just
\ as with `:`), and when `;` closes it, the text is spliced into the module
\ file over the word's newest definition there and the module reloads — the
\ same mutation semantics and guards as `edit`. Mechanism: :e validates the
\ target, arms a one-shot completion hook, and EVALUATEs ": <name>" so the
\ rest of the input compiles as a normal definition; (capture-line) fires
\ the hook when the group completes, and the group text (with the leading
\ ":e" token rewritten to ":") replaces the target span. If the splice fails
\ (the file changed externally mid-definition), the group is logged instead,
\ so the new definition lives on as a plain unsaved binding. On any refusal
\ the rest of the input line is flushed — it was the definition body.
: (ce-flush) ( -- )  source nip >in ! ;     \ discard the rest of the input line
: (log-group) ( c-addr u -- )               \ log a group verbatim (a plain binding)
    (log) cell+ @ >r                        ( a u ) ( R: log-off )
    2dup (log) (buf-append)
    (nl) 1 (log) (buf-append)
    nip  r> swap                            ( log-off u )
    (latest@) (dir-add)
    true (dirty) ! ;
variable (ct-a)  variable (ct-u)  variable (ct-p)
create (ce-out) 3 cells allot  (ce-out) 3 cells erase   \ the rewritten group text
: (ce-text) ( -- a u )                      \ ":" ++ the group text after the ":e" token
    (pend) @ (ct-a) !  (pend) cell+ @ (ct-u) !
    0 (ct-p) !
    begin
        (ct-p) @ (ct-u) @ u<
        dup if  drop  (ct-a) @ (ct-p) @ + c@ 33 <  then
    while  1 (ct-p) +!  repeat              \ skip leading whitespace
    2 (ct-p) +!                             \ skip the ":e" token itself
    (ct-p) @ (ct-u) @ min (ct-p) !
    (ce-out) (buf-reset)
    s" :" (ce-out) (buf-append)
    (ct-a) @ (ct-p) @ +  (ct-u) @ (ct-p) @ -  (ce-out) (buf-append)
    (ce-out) @  (ce-out) cell+ @ ;
variable (ce-exp)  variable (ce-eu)         \ copy of the target span's expected text

\ A `:e` body must not open a definition of its own. `:e` already supplies
\ the `: <name>`, so a body typed as `: name ... ;` — the muscle memory for
\ defining a word, and the first thing most hands reach for — produces file
\ text like ": val" followed by ": val 42 ;". That compiles at the prompt,
\ where the OLD val is still findable, but it cannot be replayed from a clean
\ file: there the name is hidden inside its own unfinished definition, so the
\ reload fails with `? val`, the word is gone, and neither `:e` nor `delete`
\ can reach it any more — the only way out is to leave the session and edit
\ the file by hand. Catching it before the splice keeps the file untouched.
\ Only the FIRST token of the body is checked. That is where the mistake
\ lands — `: name ... ;` is typed as one unit — and it is the single position
\ where a `:` can never be legitimate. Looking deeper would reject real work:
\ a bare `:` token appears inside ordinary bodies all the time, in comments
\ (`\ ratio here : two`) and in strings (`s" : " type`), and telling those
\ apart needs a full comment/string lexer. A guard that blocks a valid edit
\ is worse than the corruption it prevents, so it stays where it is certain.
variable (cb-a)  variable (cb-u)  variable (cb-p)
: (cb-tok) ( -- a u )                       \ next blank-delimited token (u=0 at end)
    begin  (cb-p) @ (cb-u) @ <
           dup if  drop  (cb-a) @ (cb-p) @ + c@ 33 <  then
    while  1 (cb-p) +!  repeat              \ skip blanks
    (cb-a) @ (cb-p) @ +  (cb-p) @           ( a start )
    begin  (cb-p) @ (cb-u) @ <
           dup if  drop  (cb-a) @ (cb-p) @ + c@ 32 >  then
    while  1 (cb-p) +!  repeat
    (cb-p) @ swap - ;                       ( a u )
: (ce-body-opens?) ( a u -- f )             \ does the body START with an opener?
    (cb-u) !  (cb-a) !  0 (cb-p) !
    (cb-tok) 2drop                          \ the ":" (ce-text) prepended
    (cb-tok) 2drop                          \ the target's name
    (cb-tok) dup 0= if  2drop  false exit  then      ( a u )   \ empty body
    2dup s" :" (ci=) if  2drop  true exit  then
    s" :noname" (ci=) ;

: (ce-run) ( -- )                           \ the completion hook: splice + reload
    (ce-text)                                ( a u )
    2dup (ce-body-opens?) if                 \ would splice unreplayable text
        2drop  (ce-exp) @ free drop
        (msg:) ." the body cannot open a definition — :e supplies the `:`" cr
        (msg:) ." type only the body:  :e <name> <body> ;" cr
        reload  exit  then                   \ file untouched; put the session back
    2dup (log-group)                         \ fallback first: if the splice fails, the
    (es-nu) !  (es-na) !                     \ definition lives on as an unsaved binding
    (ce-exp) @ (es-src) !  (ce-eu) @ (es-su) !
    (edit-splice) if
        (ce-exp) @ free drop
        reload  exit  then
    (ce-exp) @ free drop
    (msg:) ." the definition is live but unsaved" cr ;
: (ce-arm!) ( nt off len -- ok? )           \ record the target; copy its expected text
    (es-len) !  (es-off) !                  ( nt )
    (nt-src) 0= if  (msg:) ." cannot read source" cr  false exit  then  ( a u )
    dup allocate if  drop 2drop  (uf-free)  (msg:) ." out of memory" cr  false exit  then
    dup (ce-exp) !  over (ce-eu) !          ( a u buf )
    swap cmove                               \ survives (uf-buf) reuse until completion
    (uf-free)
    true ;
: (ce-go) ( nt -- )                         \ arm the hook and open the definition
    dup (edit-span?) 0= if  drop  (ce-flush)  exit  then   ( nt off len )
    (ce-arm!) 0= if  (ce-flush)  exit  then
    0 (def-n) !  s" : " (def-s,)  (see-a) @ (see-u) @ (def-s,)
    true (ce-armed) !
    false (skip-capture) !                   \ (edit-sync)'s reload armed the skip for
                                             \ THIS line — but the :e group must reach
                                             \ the completion hook, not be discarded
    1 (redef-quiet) !                        \ :e's whole job is redefinition — no
                                             \ "redefined" note (one-shot, consumed
                                             \ by the : this evaluate opens)
    (def-buf) (def-n) @ evaluate ;           \ opens ": <name>"; the line continues in it
: (ce-try) ( -- handled? )
    (see-a) @ (see-u) @ (nt-by-name) 0= if  false exit  then   ( nt )
    dup (nt-type) 1 = if  drop
        (msg:) (see-a) @ (see-u) @ type ."  is deferred — edit its action, or rebind with is" cr
        (ce-flush)  true exit  then
    dup (edit-span?) if  2drop  (ce-go)  true exit  then
    drop  false ;
: :e ( "name body... ;" -- )
    s" :e" (msg-u) ! (msg-a) !
    parse-word dup 0= if  2drop  (msg:) ." needs a word name" cr  (ce-flush) exit  then
    (see-u) !  (see-a) !
    (session-on) @ 0= if  (msg:) ." no active session" cr  (ce-flush) exit  then
    (see-a) @ (see-u) @ (find-meta)          ( xt off len srcid flag )
    0= if  2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  not defined — use : (or define) for a new word" cr
        (ce-flush) exit  then
    dup 65535 = if  2drop 2drop
        (msg:) (see-a) @ (see-u) @ type ."  is a primitive (assembly)" cr  (ce-flush) exit  then
    2drop 2drop
    (cur-file-len) @ 0= if
        (msg:) ." no current file — save <name> first, then :e" cr  (ce-flush) exit  then
    (edit-sync)                              \ unsaved work → auto-save + reload
    (ce-try) if  exit  then
    \ the binding isn't in the module file (saved earlier, metadata stale)
    \ → reload to converge, and retry
    reload
    (ce-try) if  exit  then
    (msg:) (see-a) @ (see-u) @ type ."  has no editable source in " (cur-file@) type cr
    (ce-flush) ;
' (ce-run) (ce-hook) !

\ cancel; — abandon the definition being typed: nothing is defined, the rest
\ of the line is discarded, and a pending :e is disarmed (nothing spliced).
\ Immediate, so it runs mid-compilation; the abort takes the same recovery
\ path as a line error, which (capture-reset) already handles.
: cancel; ( -- )
    state @ 0= if  ." cancel;: nothing to cancel" cr  exit  then
    ." canceled" cr  abort ; immediate

\ ===== TIME <word> — run a word and report the wall clock it took =====
\ The front door for benchmarking at the prompt: `time <name>` runs the word
\ and prints the elapsed time. Two deliberate properties: the data stack is
\ untouched going in, so a word that takes arguments still works
\ (`1000000 time spin`), and anything the word leaves is still there
\ afterwards — `time` is a transparent wrapper, not a sink. The start
\ timestamp rides on the return stack for exactly that reason; keeping it on
\ the data stack would put it underneath the word's own results.
\
\ Resolution is ms@'s millisecond tick, so a word that finishes in under a
\ millisecond reads 0.000 s. That is not worth fixing: to learn what one
\ operation costs you must run it a few million times anyway, and then the
\ tick is far below the noise. For timing inside a definition, use ms@
\ directly (`ms@ ... ms@ swap -`).

\ A duration is always read in decimal, so print it that way whatever BASE
\ the session is in — `.r` and `u.0r` both follow BASE, and 250 ms coming
\ out as `0.0FA s` is a misreading waiting to happen. BASE is saved and
\ restored around the printing only, so a word that deliberately changes it
\ (`time hex-setup`) still leaves it changed.
: (.secs) ( ms -- )                         \ print milliseconds as S.mmm s
    base @ >r  decimal
    1000 /mod                               ( ms-part s-part )
    0 .r  [char] . emit  3 u.0r  ."  s" cr
    r> base ! ;

: time ( "name" -- )
    s" time" (msg-u) ! (msg-a) !
    parse-word dup 0= if
        2drop (msg:) ." needs a word name" cr exit  then
    2dup find if                            ( c-addr u xt )
        >r 2drop                            \ name consumed; xt on the return stack
        ms@ r>                              ( t0 xt )
        swap >r                             ( xt   R: t0 )
        execute                             ( ...  R: t0 )
        ms@ r> -  (.secs)                   ( ... )
    else                                    ( c-addr u c-addr u )  \ FIND kept the name
        2drop  (msg:) type ."  not found" cr
    then ;

\ ===== OPTIMIZE: choose how the definitions that follow are compiled =====
\ Only what is compiled from here on. BASICFORTH_OPTIMIZE=0 is for the whole
\ system: main.s reads it before this file loads.
: optimize ( flag -- )  0<> (optimize) ! ;

\ ===================== require — load a file only once =====================
\ A successful include/included/require records a no-op sentinel word
\ (inc:<basename>) in the dictionary; REQUIRE skips a file whose sentinel is
\ findable. The sentinel is defined AFTER the file's words, so a MARKER (or
\ new/load) that forgets the library forgets the sentinel with it — the
\ ledger can never disagree with the dictionary, and a forgotten library is
\ simply require-able again. INCLUDE always loads (the edit-and-reload
\ workflow); REQUIRE is for dependencies — each library requires what it
\ needs, repeated requires are no-ops. Both report a missing file as an
\ error; the deliberate silent-skip survives only for the startup loads
\ (core.fs, session file), which call the assembly entry directly (main.s).

create (inc-buf) 144 allot                  \ ": (inc:" + basename + ") ;"
variable (inc-n)
: (inc+) ( c-addr u -- )                    \ append to (inc-buf)
    dup >r  (inc-buf) (inc-n) @ +  swap cmove  r> (inc-n) +! ;

variable (bn-cut)
: (inc-basename) ( c-addr u -- c-addr' u' ) \ strip any directory prefix
    0 (bn-cut) !
    dup 0 ?do
        over i + c@ [char] / = if  i 1+ (bn-cut) !  then
    loop
    swap (bn-cut) @ +  swap (bn-cut) @ - ;

: (inc-sentinel+) ( c-addr u -- )           \ append "(inc:<basename>)"
    (inc-basename)
    dup 128 > abort" require: filename too long"
    s" (inc:" (inc+)  (inc+)  s" )" (inc+) ;

\ ===== "beside the file doing the requiring" =====
\ A file being loaded already knows where it is: (cur-src) is its source id and
\ (source-path) hands back the absolutized path INCLUDED resolved it to. So a
\ package can find its own parts with no engine support at all.
\
\ (here-path) is tried FIRST, ahead of the current directory. That order is not
\ a preference: core.fs records a user module named font.fs in the launch
\ directory shadowing the library of the same name and requiring itself, until
\ the data stack hit its guard page. With this first, nothing you happen to be
\ standing next to can hijack a library's own internals.
\
\ Resolution changes where the file is FOUND, not what is recorded. The name as
\ typed still keys the cycle guard, the loading stack and the load-once
\ sentinel, so `deps` -- which asks (inc-recorded?) about the bare name in a
\ dep block -- keeps working.

: my-dir ( -- c-addr u )                    \ directory of the file being loaded
    (cur-src) dup 0= if  drop 0 0 exit  then    \ typed at the prompt: none
    (source-path) dup 0= if  exit  then
    begin  dup  while
        2dup 1- + c@ [char] / = if  1- exit  then
        1-
    repeat ;

\ PATH-JOIN is the public half of all this. A package knows where it lives --
\ `my-dir 2constant my-home` while it loads -- and then has to build a path for
\ every asset it opens. Every package writing that join for itself means every
\ package writing the length check for itself, which is one line and is the one
\ everybody forgets: (sp-add) does not bounds-check, and a home directory is
\ however long the machine it was installed on happens to make it. Done once
\ here, it is done once.
4096 constant (pj-max)                      \ heap, so generous costs nothing
variable (pj-scratch)
: (pj-buf) ( -- a | 0 )
    (pj-scratch) @ ?dup if  exit  then
    (pj-max) allocate if  drop 0 exit  then  dup (pj-scratch) ! ;

\ Its own buffer, not the one (here-path) probes with: a file can call this
\ while it loads and then `require` something, and a shared buffer would have
\ the require quietly overwrite the path it just built.
: path-join ( dir-a dir-u name-a name-u -- path-a path-u )
    2over nip 0= if  2swap 2drop exit  then     \ no directory: the name is the path
    2over nip 1+ over + (pj-max) >
    abort" path-join: joined path too long"
    (pj-buf) dup 0= abort" path-join: cannot allocate a path buffer"
    (sp-end) !
    2swap (sp-add)  s" /" (sp-add)  (sp-add)
    (pj-scratch) @ dup (sp-end) @ swap - ;

\ Refusing is the only safe answer when we cannot look. The fallback is the
\ CURRENT DIRECTORY, so falling through would let a package load a stranger's
\ file of the same name in place of its own -- silently, and only on the machine
\ where the path happened to be long or memory happened to be short. A MISS is
\ different and falls through normally: requiring a bundled library from inside
\ a package is a miss, and is the common case.
: (hd-refuse) ( c-addr u -- )               \ never returns
    ." require: cannot look beside the current file for " type cr
    true abort" refusing to search elsewhere for a file that may be beside us" ;

4096 constant (hp-size)                     \ heap, so generous costs nothing
variable (hp-scratch)
: (hp-buf) ( -- a | 0 )
    (hp-scratch) @ ?dup if  exit  then
    (hp-size) allocate if  drop 0 exit  then  dup (hp-scratch) ! ;

: (here-join) ( c-addr u -- c-addr' u' | 0 0 )  \ candidate, in heap scratch
    \ Heap, not the dictionary: the probe misses far more often than it hits,
    \ and a miss must cost nothing. Safe to reuse, unlike the copy INCLUDED
    \ keeps, because open-file consumes it immediately and nothing nests between.
    my-dir nip 0= if  2drop 0 0 exit  then      \ not loading a file: normal
    my-dir nip 1+ over + (hp-size) > if  (hd-refuse)  then
    (hp-buf) dup 0= if  drop (hd-refuse)  then  ( c-addr u buf )
    >r  r@ (sp-end) !
    my-dir (sp-add)  s" /" (sp-add)  (sp-add)
    r> (sp-end) @ over - ;

: (hd-open?) ( c-addr u -- flag )
    r/o open-file if  drop false  else  close-file drop true  then ;

: (here-keep) ( c-addr u -- a u )           \ stable copy: INCLUDED holds it all load
    dup 64 + unused > if  (hd-refuse)  then
    here >r  dup allot
    2dup r@ swap cmove
    nip r> swap ;

: (here-path) ( c-addr u -- c-addr' u' )    \ beside us, if that is a real file
    \ A MISS falls through to the ordinary search -- requiring a bundled library
    \ from inside a package is a miss, and the common case. NOT being able to
    \ look is different, and must not fall through: the fallback is the current
    \ directory, so a package would load a stranger's file of the same name
    \ instead of its own. (here-keep) aborts rather than let that happen.
    2dup (here-join) dup 0= if  2drop exit  then       ( c u p-c p-u )
    2dup (hd-open?) if  (here-keep) 2swap 2drop exit  then
    2drop ;

: (inc-recorded?) ( c-addr u -- flag )      \ was this file loaded already?
    0 (inc-n) !  (inc-sentinel+)
    (inc-buf) (inc-n) @ find
    if drop true else 2drop false then ;

: (inc-mark) ( c-addr u -- )                \ record a load: define the sentinel
    2dup (inc-recorded?) if 2drop exit then
    0 (inc-n) !  s" : " (inc+)  (inc-sentinel+)  s"  ;" (inc+)
    (inc-buf) (inc-n) @ evaluate ;

\ Cycle guard. The sentinel above marks a file loaded only AFTER it finishes —
\ deliberately, so a load that fails stays retryable — which leaves a file that
\ loads itself, directly or through a ring of libraries, matching nothing on the
\ way back in: it recurses until the data stack hits its guard page. (This is
\ not hypothetical; a user module named font.fs in the launch directory shadowed
\ the library of the same name and required itself.) So keep a second, separate
\ record: the files currently BEING loaded. A load already in progress is
\ skipped — which is also what a circular dependency wants — and only becomes
\ "loaded" on completion, so the retry-after-failure behavior is untouched.
\ The skip says so, because it is not a no-op from where you are standing: the
\ words that file would have defined are missing, and without the line you meet
\ that as an unexplained `? name` somewhere further down.
\
\ Basenames are packed into one buffer as counted strings. INCLUDED saves the
\ buffer length on the return stack and restores it on the way out, so the pop
\ costs nothing and nesting takes care of itself. An error *inside* the file
\ does not skip that restore: the assembly INCLUDED recovers from a line error
\ (or an ABORT) at its own recovery point and returns normally to us, so the
\ only path out that misses the pop is our own cannot-open ABORT below, which
\ pops first.
\
\ One load never comes through here: the startup file (and core.fs) is loaded by
\ main.s calling the assembly INCLUDED directly, because those loads want the
\ silent skip when the file is absent. Nothing would then be on the list when
\ that file's first line runs, so `basicforth game.fs` where game.fs requires
\ game.fs loaded the whole file a second time — the recursion stopped one level
\ down, but every definition and every error in it happened twice. (ldg-seed)
\ closes that: when a load starts with the list empty and the interpreter is
\ already reading a file, that file is on the stack above us, so record it
\ first. (CUR-SRC) is the source-id INCLUDED saves and restores around each
\ nested load, so it names exactly that file.

1024 constant (ldg-max)
create (ldg-buf) (ldg-max) allot            \ counted basenames, one per active load
variable (ldg-n)                            \ bytes used
variable (ldg-p)  variable (ldg-len)        \ scan cursor / current entry length
variable (ldg-a)  variable (ldg-u)          \ the name being looked for

: (ldg-push) ( c-addr u -- )                \ note "this file is loading"
    (inc-basename)
    dup 1+ (ldg-n) @ +  (ldg-max) > if
        0 (ldg-n) !                         \ the whole chain is about to unwind
        true abort" require: loads nested too deep"
    then
    dup (ldg-buf) (ldg-n) @ + c!            \ count byte
    1 (ldg-n) +!
    dup >r
    (ldg-buf) (ldg-n) @ +  swap cmove       \ then the name itself
    r> (ldg-n) +! ;

: (ldg-loading?) ( c-addr u -- flag )       \ is this file already being loaded?
    (inc-basename)  (ldg-u) !  (ldg-a) !
    (ldg-buf) (ldg-p) !
    begin  (ldg-p) @  (ldg-buf) (ldg-n) @ +  u<  while
        (ldg-p) @ c@ (ldg-len) !
        (ldg-a) @ (ldg-u) @                 ( name )
        (ldg-p) @ 1+ (ldg-len) @            ( name entry )
        compare 0= if  true exit  then
        (ldg-p) @ 1+ (ldg-len) @ + (ldg-p) !
    repeat
    false ;

: (ldg-seed) ( -- )                         \ record an already-running outer load
    (cur-src) dup 0= if  drop exit  then    \ the REPL: nothing above us
    (source-path) dup if  (ldg-push)  else  2drop  then ;

\ An interpreter error that the word raising it has ALREADY reported. Matches
\ THROW_INTERP in core.s, where THROW's silent set is defined -- a catcher sees
\ this rather than a bare -1, so it can tell a user's ABORT from text that would
\ not compile.
-260 constant (throw-interp)

: included ( c-addr u -- )                  \ load + record; error if missing
    \ A definition's code compiles straight into the dictionary at HERE, so a
    \ file loaded now would interleave its headers with that code. Refuse the
    \ whole load once, here, rather than let build_header reject each `:` in
    \ the file one at a time and bury the cause in a cascade. Returning (not
    \ aborting) leaves the open definition intact, so `]` and `;` still finish it.
    (def-open?) if
        ." include: a definition is still open — load it before, or after, "
        ." the definition" cr  2drop exit  then
    (mod-src1?)
    \ Nothing is loading, yet names are still on the list: a load ended by a
    \ stack fault, or by Ctrl-C twice, which no CATCH sees. Start clean.
    (loading?) 0= if  0 (ldg-n) !  then
    (ldg-n) @ >r                            \ mark, to pop this file off below
    (ldg-n) @ 0= if  (ldg-seed)  then       \ started by main.s, not by us
    2dup (ldg-loading?) if                  \ a cycle: this file is mid-load
        ." require: " type ."  is already loading — skipped" cr
        r> (ldg-n) !  exit  then
    2dup (ldg-push)
    \ Keep the path on the RETURN stack across the load. A loaded file may
    \ legitimately leave items on the data stack, and they land on top of
    \ ( c-addr u ) -- after which (inc-mark) below takes the file's values as
    \ an address and a length. `1 2 3` in a file was enough to segfault the
    \ session. The return stack nests, so a file that includes another file
    \ is safe; two variables would not be.
    2dup >r >r
    (here-path)                              \ beside the requiring file first
    \ The assembly INCLUDED does the work. CATCH, because the file can end in a
    \ throw of its own -- ABORT", Ctrl-C -- and it must come off the loading
    \ stack then too. Re-raise the code as it came.
    ['] (included?) catch ?dup if           ( i*x n )
        r> r> 2drop  r> (ldg-n) !  throw  then
    r> r>                                   \ ( ior c-addr u )
    (inc-opened?) 0= if
        r> (ldg-n) !                        \ pop before leaving through the ABORT,
        ." cannot open " type cr drop abort \ else a missing file stays "loading"
    then
    rot                                     ( c-addr u ior )
    \ Pop the loading stack FIRST, before anything below can leave through a
    \ throw -- (inc-mark) evaluates a sentinel definition, so it can. A file
    \ left on that stack answers "is already loading — skipped" to every later
    \ attempt, for the rest of the session, so a typo cannot be fixed and
    \ reloaded. The ABORT arm above already carried this exact warning.
    r> (ldg-n) !
    \ Record the load ONLY if it was clean. Marking a file that failed halfway
    \ makes `require` skip it forever after, and the dependent code then
    \ compiles against words the file never reached the point of defining --
    \ one reported error becoming a cascade of unreported ones.
    dup 0= if  drop (inc-mark) 0  else  >r 2drop r>  then
    \ Propagate, last of all: the assembly used to throw this itself, which
    \ skipped every line above.
    if  (throw-interp) throw  then ;

\ --- Local variables: {: a b c :} ------------------------------------------
\ Forth 2012 section 13. Names the top n stack items, innermost first, for the
\ rest of the definition:
\
\     : blit ( src x y w h -- )  {: s x y w h :}  ... s x y w h by name ...
\
\ The names this parses are NOT compiled as calls. The outer interpreter
\ resolves a local before it consults the dictionary, and open-codes the read
\ (compile_local_fetch in core.s), so a reference costs a load rather than a
\ call. That is the whole reason locals are worth having -- see docs/Locals.md.
\
\ {: is one of the (waits) words: what waits in front of it is what (lframe,)
\ takes its arguments from.

\ Is this name already a word? `find` is asymmetric -- a hit REPLACES the name
\ with ( xt flag ), a miss KEEPS it -- so the two arms clean up differently.
: (loc-shadow?) ( c-addr u -- c-addr u flag )
    2dup find if  drop true  else  2drop false  then ;

\ Say so when a local hides a word. Not an error: shadowing is what locals are
\ FOR, and the standard requires it. But Forth lets you shadow verbs, not just
\ data, so `{: i :}` quietly costs you the DO index for the rest of the
\ definition -- and that reads as a bug in your loop, not a consequence of your
\ name. Prompt only, matching the `redefined` warning: a library that declares
\ a local named `i` should not nag on every load.
\
\ The gate is `(loading?)`, which reads the same cur_source_id the `redefined`
\ warning uses. Two plausible alternatives are both wrong: SOURCE-ID is -1 for
\ a string a file EVALUATEs, though a file is loading, and (ldg-n)
\ is pushed by the Forth `included` wrapper only -- so a script named on the
\ command line bypasses it and looks exactly like someone typing.
: (loc-warn) ( c-addr u -- c-addr u )
    (loading?) 0= if
        (loc-shadow?) if
            ." note: local " 2dup type ."  shadows an existing word" cr
        then
    then ;

\ How many names came before `|`; -1 until one is seen. Everything after it is
\ an UNINITIALIZED local -- a name that takes nothing from the stack. Recording
\ the split as a count means the difference gives the number of them, with no
\ second flag to keep in step.
variable (loc-args)

\ Emit the frame build, open-coded by (lframe,) -- which needs only the two
\ counts, because both are known now, while {: is running and the user's
\ definition is being compiled.
\
\ (lframe,) writes a zero into the place of each local behind the `|`. The
\ standard says such locals are merely uninitialized; zeroing them turns
\ "whatever was there" into something you can rely on, at a store each.
: (loc-frame!) ( -- )
    (loc-args) @ dup 0< if  drop (loc-count)  then   ( nargs )
    (loc-count) (lframe,) ;

\ `--` starts a stack comment inside the declaration: ignore everything up to
\ `:}` (Forth 2012 -- "this eases documentation by allowing a complete stack
\ comment").
: (loc-skip) ( -- )
    begin
        parse-word dup 0= if
            ." {: has no closing :}" cr abort  then
        2dup s" :}" compare 0= if  2drop exit  then
        2drop
    again ;

\ `:}` closes the list; anything else is a name. A missing `:}` would eat the
\ rest of the definition, so it is caught by the table filling up.
: {: ( "name ... :}" -- )
    state @ 0= if
        ." {: only inside a definition" cr abort  then
    \ The compile-time stack must be EMPTY. The frame is built where {: appears
    \ but released once at `;`, so a {: inside a branch releases a frame that an
    \ untaken call never built, and the return address is then not where `;`
    \ looks for it. Inside a loop it is the reverse: a frame per iteration,
    \ released once. A CLOSED structure before it is fine: the build is still
    \ unconditional and still happens once.
    \
    \ "Empty" is deliberately blunter than "no control structure is open". The
    \ compile-time stack is just cells -- a marker left by `if` and a value left
    \ by `[ 5 ]` are indistinguishable -- so this refuses both, and `case`/`of`
    \ as well. Say so in the message: naming only if/begin/do described a guard
    \ narrower than the one that is actually here, twice.
    (cf-open?) if
        ." {: needs an empty compile-time stack: close any if/begin/do/case"
        ."  first, and leave nothing behind in [ ]" cr abort  then
    \ ...and only once. A second {: builds a second frame while `;` still
    \ releases one, so the word would not return to its caller.
    (loc-count) if
        ." {: already declared in this definition" cr abort  then
    -1 (loc-args) !                             \ no `|` seen yet
    begin
        parse-word dup 0= if                        ( c-addr u )
            ." {: has no closing :}" cr abort  then
        2dup s" :}" compare 0= if
            2drop (loc-frame!) exit  then
        2dup s" --" compare 0= if                   \ the rest is a comment
            2drop (loc-skip) (loc-frame!) exit  then
        2dup s" |" compare 0= if                    \ uninitialized from here
            2drop
            (loc-args) @ 0< 0= if
                ." {: only one | in a declaration" cr abort  then
            (loc-count) (loc-args) !
        else
            (loc-warn)
            (loc-add) 0= if
                ." {: needs a name of 31 characters or fewer, and at most "
                (loc-max) . ." locals" cr abort  then
        then
    again ; immediate (waits)

: include ( "name" -- )
    parse-word dup 0= if  2drop ." usage: include <file>" cr exit  then
    included ;

\ A library writes its numbers in decimal, so that is what BASE is while one
\ loads. The caller's BASE comes back even if the load fails. `include` leaves
\ BASE alone: a file loaded that way may be there to set it.
: required ( c-addr u -- )                  \ include only if not yet loaded
    2dup (inc-recorded?) if  2drop exit  then
    base @ >r  decimal  ['] included catch  r> base !  throw ;

: require ( "name" -- )
    parse-word dup 0= if  2drop ." usage: require <file>" cr exit  then
    required ;

\ ------------------------------------------------------ system requirements
\ A library states what it needs from the machine at the top of its file, the
\ same way it states `require ffi.fs`:
\
\     needs-cmd objdump         install binutils
\     needs-lib libSDL3.so.0    see help install
\
\ The name is one word; the rest of the line is a hint for whoever has to fix
\ it -- the part the name cannot tell them. "objdump" does not say "binutils",
\ and "libSDL3.so.0" does not say "on Debian you build it from source". The
\ hint is optional and stops at a `\` so an ordinary comment still works.
\
\ A missing requirement stops the load THERE, before any of the file's
\ definitions exist, so a package never half-loads: you either have the word
\ or you have the reason you do not.

\ --- the hint: everything after the name, minus a trailing comment ---
variable (nh-a)  variable (nh-u)            \ where the last hint was, and how long
variable (nh-end)

: (nh-cut) ( c-addr u -- c-addr u' )        \ stop at a backslash comment
    dup (nh-end) !
    dup 0 ?do
        over i + c@ [char] \ = if  i (nh-end) !  leave  then
    loop
    drop (nh-end) @ ;

: (nh-triml) ( c-addr u -- c-addr u )
    begin  dup  while  over c@ bl > if  exit  then  1 /string  repeat ;
: (nh-trimr) ( c-addr u -- c-addr u )
    begin  dup  while  2dup + 1- c@ bl > if  exit  then  1-  repeat ;

: (nh-rest) ( -- )                          \ take the rest of the line as a hint
    source >in @ /string                    ( a u )
    source nip >in !                        \ and consume it, comment included
    (nh-cut) (nh-triml) (nh-trimr)
    (nh-u) !  (nh-a) ! ;

: (nh.) ( -- )                              \ print the hint, if there was one
    (nh-u) @ if  ."  -- " (nh-a) @ (nh-u) @ type  then ;

\ --- is the command on PATH? ---
1024 constant (nb-max)
create (nb) (nb-max) allot                  \ one candidate: dir + "/" + command
variable (nb-p)                             \ append cursor into (nb)
variable (nb-cmd-a)  variable (nb-cmd-u)    \ the command being looked for
variable (nb-path-a) variable (nb-path-u)   \ what is left of PATH to search

: (nb0)  ( -- )  (nb) (nb-p) ! ;
: (nb+)  ( c-addr u -- )                    \ append, or drop it if it will not fit
    (nb-p) @ (nb) - over + (nb-max) < if
        (nb-p) @ swap dup >r cmove  r> (nb-p) +!
    else  2drop  then ;
: (nb+c) ( ch -- )  (nb-p) @ c!  1 (nb-p) +! ;
: (nb$)  ( -- c-addr u )  (nb) (nb-p) @ over - ;

: (nb-dir?) ( dir du -- flag )              \ is the command runnable in this dir?
    (nb0) (nb+)  [char] / (nb+c)
    (nb-cmd-a) @ (nb-cmd-u) @ (nb+)
    (nb$) (exec?) ;

: (nb-seg) ( c-addr u -- n )                \ characters before the first ':'
    dup 0 ?do  over i + c@ [char] : = if  2drop i unloop exit  then  loop  nip ;

\ PATH holds one more element than it has colons, and the extra ones can be
\ EMPTY -- ":a", "a:", "a::b" and "" all contain an empty element, and to a
\ shell every one of them means the current directory (measured against
\ /bin/sh, all five forms). So "no characters left" is not the same question
\ as "no elements left": a trailing colon still owes us one final, empty
\ element. (nb-more) carries that distinction, which a length alone cannot.
variable (nb-more)                          \ is another element still owed?

: (nb-next) ( -- c-addr u flag )            \ next PATH element; false when done
    (nb-more) @ 0= if  0 0 false exit  then
    (nb-path-a) @ (nb-path-u) @             ( a u )
    over >r                                 ( a u  R: a )
    2dup (nb-seg) dup >r                    ( a u n  R: a n )
    over r@ = if  false (nb-more) !  then   \ no ':' left: this is the last one
    /string                                 ( rest  R: a n )
    dup if  1 /string  then                 \ step over the ':'
    (nb-path-u) !  (nb-path-a) !
    r> r> swap  true ;                      ( a n true )

: (nb-slash?) ( c-addr u -- flag )          \ a path rather than a bare name?
    0 ?do  dup i + c@ [char] / = if  drop true unloop exit  then  loop
    drop false ;

\ An empty element means the current directory, so the bare name is the whole
\ path to probe -- (exec?) resolves a relative name against the CWD, which is
\ what the shell would do with it.
: (nb-cwd?) ( -- flag )
    (nb0) (nb-cmd-a) @ (nb-cmd-u) @ (nb+)  (nb$) (exec?) ;

\ Every branch leaves what it resolved to in (nb), so a caller that wants to
\ SHOW the answer can. Which objdump you get is the interesting half of "is
\ objdump installed" -- disasm.fs picks a cross one when decoding aarch64.
: (on-path?) ( c-addr u -- flag )           \ can we run this command?
    2dup (nb-slash?) if                     \ already a path: no search to do
        (nb0) 2dup (nb+) (exec?) exit  then
    (nb-cmd-u) !  (nb-cmd-a) !
    s" PATH" getenv                         ( a u )
    over 0= if                              \ UNSET, not empty: the shell falls
        2drop  s" /bin:/usr/bin"            \ back to the confstr default, and
    then                                    \ notably does NOT search the CWD
    (nb-path-u) !  (nb-path-a) !
    true (nb-more) !
    begin (nb-next) while                   ( seg-a seg-u )
        dup if  (nb-dir?)  else  2drop (nb-cwd?)  then
        if  true exit  then
    repeat  2drop  false ;

\ --- will the library load? ---
\ The probe keeps its handle, and FFI's DLOPEN asks for it, so a library that
\ declares itself is opened once rather than twice. Only the most recent probe
\ is remembered: a dep block's NEEDS-LIB is a line or two above the DLOPEN it
\ is vouching for, and a stale hit would be worse than no cache at all.
create (nl-buf) 256 allot                   \ NUL-terminated name for (dlopen)
variable (nl-a)  variable (nl-u)  variable (nl-h)

: (nl-z) ( c-addr u -- z-addr )             \ copy and NUL-terminate
    dup 255 > if  2drop  (nl-buf) 0 over c!  0 (nl-u) !  exit  then
    dup >r  (nl-buf) swap cmove  0 (nl-buf) r> + c!  (nl-buf) ;

\ Remember OUR copy of the name, never the caller's address. The name a dep
\ block passes points into the source file's mapping, and INCLUDED unmaps that
\ when the load ends -- so a cache holding it would hand a later DLOPEN a
\ pointer into freed memory to compare against.
: (lib-there?) ( c-addr u -- handle )       \ 0 if the library will not load
    dup (nl-u) !                            \ length first: (nl-z) consumes it
    (nl-z) dup (nl-a) !
    (dlopen) dup (nl-h) ! ;

: (lib-probed) ( c-addr u -- handle )       \ what NEEDS-LIB opened, or 0
    (nl-h) @ 0= if  2drop 0 exit  then
    (nl-a) @ (nl-u) @ compare 0= if  (nl-h) @  else  0  then ;

\ --- saying what is missing ---
: (nh-where) ( -- )                         \ name the file, if one is loading
    (cur-src) dup 0= if  drop exit  then
    (source-path) dup 0= if  2drop exit  then
    (inc-basename) type ." : " ;

: (needs-say) ( name-a name-u kind-a kind-u -- )
    (nh-where)  ." needs the " type  space type  (nh.)  cr  -2 throw ;

\ --- reporting instead of acting ---
\ DEPS below re-runs a dep block with (dp-mode) set, and every word in it takes
\ the reporting branch: same parse, same probe, a printed line instead of a
\ throw. One piece of code answers both "can this file load" and "why not",
\ which is the whole reason DEPS reads the block rather than a summary of it.
variable (dp-hard)                          \ is the requirement being reported a hard one?
variable (dp-quiet)                         \ counting pass: probe, print nothing
variable (dp-top)                           \ scanning the file the user named?
variable (dp-ind)                           \ indent for this file's lines
variable (dp-misses)  variable (dp-soft)    \ requirements missing, this run
variable (dp-total)                         \ requirements the named file declares
variable (dp-word-a) variable (dp-word-u)   \ the word that declared it
variable (dp-okw-a)  variable (dp-okw-u)    \ what "met" is called for this kind
variable (dp-note-a) variable (dp-note-u)   \ detail to show when it IS met

: (dp-word!) ( c-addr u -- )  (dp-word-u) !  (dp-word-a) ! ;
: (dp-okw!)  ( c-addr u -- )  (dp-okw-u) !  (dp-okw-a) ! ;
: (dp-note!) ( c-addr u -- )  (dp-note-u) !  (dp-note-a) ! ;
: (nh!)      ( c-addr u -- )  (nh-u) !  (nh-a) ! ;

: (dp-pad) ( printed -- )                   \ out to the status column
    26 swap -  dup 1 < if  drop 1  then  spaces ;

: (dp-note.) ( -- )
    (dp-note-u) @ if  ."  -- " (dp-note-a) @ (dp-note-u) @ type  then ;

\ A long name pushes its own status right rather than being truncated: the
\ column is there to be read down, not to cut anything off.
: (dp-line) ( name-a name-u met? -- )
    (dp-quiet) @ if
        0= if
            (dp-hard) @ if  1 (dp-misses) +!  else  1 (dp-soft) +!  then
        then
        2drop  (dp-top) @ if  1 (dp-total) +!  then  exit
    then
    >r  (dp-ind) @ 2 + spaces
    (dp-word-a) @ (dp-word-u) @ type  space
    2dup type  nip (dp-word-u) @ + 1+  (dp-pad)
    r> if  (dp-okw-a) @ (dp-okw-u) @ type  (dp-note.)
    else
        (dp-hard) @ if  ." MISSING"  else  ." missing (optional)"  then
        (nh.)
    then  cr ;

: (dp-cmd-line) ( c-addr u -- )
    s" ok" (dp-okw!)
    2dup (on-path?)  dup if  (nb$) (dp-note!)  else  0 (dp-note-u) !  then
    (dp-line) ;

: (dp-lib-line) ( c-addr u -- )
    s" ok" (dp-okw!)  0 (dp-note-u) !
    2dup (lib-there?) 0<>  (dp-line) ;

: needs-cmd ( "name" ccc -- )
    parse-word dup 0= if
        2drop (nh-rest) ." usage: needs-cmd <command> [hint]" cr exit  then
    (nh-rest)                               \ consume the hint whether or not we fail
    (dp-mode) @ if
        s" needs-cmd" (dp-word!)  true (dp-hard) !  (dp-cmd-line) exit  then
    2dup (on-path?) if  2drop exit  then
    s" command" (needs-say) ;

: needs-lib ( "soname" ccc -- )
    parse-word dup 0= if
        2drop (nh-rest) ." usage: needs-lib <soname> [hint]" cr exit  then
    (nh-rest)
    (dp-mode) @ if
        s" needs-lib" (dp-word!)  true (dp-hard) !  (dp-lib-line) exit  then
    2dup (lib-there?) if  2drop exit  then
    s" library" (needs-say) ;

\ ---------------------------------------------------------- soft requirements
\ The hard forms stop the load, which is right for a file that cannot work
\ without the thing -- sdl3.fs and sound.fs were already failing there, just
\ less kindly. It is wrong for a file that deliberately keeps working: speech.fs
\ answers `speech-open ( -- ior )` with no flite installed, voice.fs takes any
\ engine you name, and disasm.fs re-probes for objdump on every `dis` so that
\ installing it mid-session works without a reload. Declaring those with
\ NEEDS-LIB would break contracts they publish on purpose.
\
\     wants-cmd piper           the default engine; voice-cmd! picks another
\     wants-lib libflite.so.1   install flite
\
\ So a soft requirement is a DECLARATION, not a check: at load time it parses
\ its line and does nothing else -- no probe, no message, no cost. It exists to
\ be read by DEPS. Saying anything here would print on every load, in every
\ environment that is running perfectly well without it.
: wants-cmd ( "name" ccc -- )
    parse-word dup 0= if
        2drop (nh-rest) ." usage: wants-cmd <command> [hint]" cr exit  then
    (nh-rest)
    (dp-mode) @ 0= if  2drop exit  then
    s" wants-cmd" (dp-word!)  false (dp-hard) !  (dp-cmd-line) ;

: wants-lib ( "soname" ccc -- )
    parse-word dup 0= if
        2drop (nh-rest) ." usage: wants-lib <soname> [hint]" cr exit  then
    (nh-rest)
    (dp-mode) @ 0= if  2drop exit  then
    s" wants-lib" (dp-word!)  false (dp-hard) !  (dp-lib-line) ;

\ ------------------------------------------------- deps: checking without loading
\ `deps <file>` answers "will this load here, and if not, what am I missing"
\ without running a line of it. It reads the file's LEADING dep block -- blank
\ lines and whole-line comments, then requirements, stopping at the first line
\ that is neither -- and re-runs each requirement in reporting mode.
\
\ It follows REQUIRE into the files named there, because the flat answer can
\ lie: `require sound.fs  found` is no comfort on a machine where sound.fs
\ itself cannot load for want of SDL3. A file already loaded is not followed --
\ it is in memory, so its own requirements were met when it got there. Those
\ nested files are scanned twice, once counting and once printing, and only the
\ ones with something missing print at all: quiet when it is fine, verbose
\ exactly where the problem is.

256 constant (dp-nmax)                      \ longest file name we will queue
64 constant (dp-qmax)                       \ files considered in one run
create (dp-q) (dp-qmax) (dp-nmax) * allot   \ the queue: counted strings
variable (dp-qn)
\ Beside each queued name, WHICH queued file asked for it (-1: the one the user
\ named). A name alone cannot be found again: REQUIRE looks beside the file
\ doing the requiring first, so `art.fs` means the art.fs next to whoever
\ wrote that line, and that is only knowable by walking back to them.
create (dp-qp) (dp-qmax) cells allot        \ the queue: who required each
variable (dp-par)                           \ the file being scanned, as a queue index
\ A bound that truncates in silence turns this word into the thing it exists to
\ prevent: a report that says everything is fine because it stopped looking.
\ a real game already follows 11 files, so the bound is reachable, not
\ theoretical. Anything the queue cannot hold sets this, and the verdict
\ refuses to promise what it did not read.
variable (dp-cut)                           \ was any file left unfollowed?
variable (dp-i)
create (dp-buf)  512 allot                  \ one source line
create (dp-path) 512 allot                  \ candidate path being tried
variable (dp-pu)
create (dp-nbuf) (dp-nmax) allot            \ the name as typed, plus ".fs"
variable (dp-nu)
variable (dp-la) variable (dp-lu)           \ the line being handled
variable (dp-ta) variable (dp-tu)           \ its first token

: (dp-q-at) ( i -- a )  (dp-nmax) *  (dp-q) + ;
: (dp-q@)   ( i -- c-addr u )  (dp-q-at) count ;
: (dp-q?)   ( c-addr u -- flag )            \ already queued?
    (dp-qn) @ 0 ?do
        2dup i (dp-q@) compare 0= if  2drop true unloop exit  then
    loop  2drop false ;
: (dp-q+)   ( c-addr u -- )                 \ queue a file, once
    2dup (dp-q?) if  2drop exit  then
    dup (dp-nmax) 1- >                      \ too long to hold...
    (dp-qn) @ (dp-qmax) < 0= or if          \ ...or no room left
        true (dp-cut) !  2drop exit  then
    (dp-par) @  (dp-qn) @ cells (dp-qp) +  !
    (dp-qn) @ (dp-q-at) >r
    dup r@ c!  r> 1+ swap cmove  1 (dp-qn) +! ;

\ --- resolving a name to a file, the way INCLUDE does it ---
\ Current directory first, then each non-empty BASICFORTH_PATH element. That
\ ordering is not a detail: a game file sits beside its own art.fs, and `deps`
\ has to answer for the same file the game would load. It reads (forth-path),
\ NOT getenv of that name: an installed binary derives its path, so the
\ environment is empty while the path is set, and asking the environment made
\ `deps sound.fs` answer "cannot find" for a file `require sound.fs` loads.
: (dp-path$) ( -- c-addr u )  (dp-path) (dp-pu) @ ;
: (dp-p0)    ( -- )  0 (dp-pu) ! ;
: (dp-p+)    ( c-addr u -- )
    (dp-pu) @ over + 511 > if  2drop exit  then
    dup >r  (dp-path) (dp-pu) @ +  swap cmove  r> (dp-pu) +! ;
: (dp-join)  ( seg-a seg-u name-a name-u -- )   \ "<seg>/<name>" into (dp-path)
    2swap (dp-p0) (dp-p+)  s" /" (dp-p+)  (dp-p+) ;
: (dp-try)   ( c-addr u -- flag )           \ can this path be opened?
    r/o open-file if  drop false  else  close-file drop true  then ;

: (dp-search) ( c-addr u -- flag )          \ resolve into (dp-path)
    2dup (dp-p0) (dp-p+)  (dp-path$) (dp-try) if  2drop true exit  then
    (forth-path)                            ( n-a n-u p-a p-u )
    dup 0= if  2drop 2drop false exit  then
    (nb-path-u) !  (nb-path-a) !  true (nb-more) !
    begin (nb-next) while                   ( n-a n-u seg-a seg-u )
        dup if
            2over (dp-join)  (dp-path$) (dp-try) if  2drop true exit  then
        else  2drop  then
    repeat                                  \ the exhausted (nb-next) pushed 0 0
    2drop 2drop false ;

\ ...and BESIDE THE REQUIRING FILE before either, which is where REQUIRE
\ itself looks first (see (here-path)). Without it `deps` called a package's
\ own sibling MISSING, from any directory but the package's, and promised that
\ a file would not load which then loaded.
\ (dp-dir) is the directory of the file whose dep block is being read, with
\ its trailing slash; empty when that file was reached by a bare name, since
\ beside it is then the current directory and (dp-search) starts there anyway.
create (dp-dir) 512 allot
variable (dp-du)
: (dp-dir!) ( -- )                          \ from the path just resolved
    (dp-pu) @
    begin  dup  while
        dup 1- (dp-path) + c@ [char] / = if
            dup (dp-du) !  (dp-path) (dp-dir) rot cmove  exit  then
        1-
    repeat  (dp-du) ! ;
: (dp-beside) ( c-addr u -- flag )          \ a real file beside the one being read?
    (dp-du) @ 0= if  2drop false exit  then
    \ Too long to build is a miss, not a try: (dp-p+) drops what does not fit,
    \ and what was left would be the directory -- which opens.
    (dp-du) @ over + 511 > if  2drop false exit  then
    (dp-p0)  (dp-dir) (dp-du) @ (dp-p+)  (dp-p+)
    (dp-path$) (dp-try) ;
: (dp-find) ( c-addr u -- flag )            \ resolve as REQUIRE would, from that file
    2dup (dp-beside) if  2drop true exit  then
    (dp-search) ;
\ A queued file is found by finding its requirer first, all the way back to
\ the named file. Parents sit earlier in the queue than their children, so
\ this ends; it is redone per file rather than remembered because 64 resolved
\ paths would cost 32 KB to save a handful of open() calls.
: (dp-resolve) ( i -- flag )                \ queue entry i into (dp-path)
    dup cells (dp-qp) + @                   ( i parent )
    dup 0< if  drop  0 (dp-du) !
    else  recurse 0= if  drop false exit  then  (dp-dir!)  then
    (dp-q@) (dp-find) ;

\ --- the block itself ---
: (dp-skipb)  ( c-addr u -- c-addr u )      \ past any leading blanks
    begin  dup  while  over c@ bl > if  exit  then  1 /string  repeat ;
: (dp-token)  ( c-addr u -- tok-a tok-u )   \ first blank-delimited token
    (dp-skipb)  dup (dp-tu) !               \ default: all that is left
    dup 0 ?do
        over i + c@ bl <= if  i (dp-tu) !  leave  then
    loop
    drop (dp-tu) @ ;
: (dp-rest)   ( -- c-addr u )               \ the line after its first token
    (dp-la) @ (dp-lu) @ (dp-skipb)  (dp-tu) @ /string ;
: (dp-tok=)   ( c-addr u -- flag )
    (dp-ta) @ (dp-tu) @ compare 0= ;

: (dp-require) ( c-addr u -- )              \ report one required file, and queue it
    s" require" (dp-word!)  true (dp-hard) !
    0 (nh-u) !  0 (dp-note-u) !
    2dup (inc-recorded?) if                 \ in memory: its own deps were met
        s" loaded" (dp-okw!)  true (dp-line)  exit  then
    2dup (dp-find) if
        s" found" (dp-okw!)  2dup (dp-q+)  true (dp-line)  exit  then
    s" not beside it, in . or on BASICFORTH_PATH" (nh!)
    false (dp-line) ;

: (dp-req-line) ( -- )                      \ "require <file>" -- take the file
    (dp-rest) (dp-token)
    dup 0= if  2drop exit  then
    (dp-require) ;

\ A dep word gets its whole line handed to EVALUATE, so the hint is parsed by
\ the same (nh-rest) that parses it at load time. Nothing else on the line can
\ run: the dep word consumes the rest of it either way.
\ CATCH, not a bare evaluate: since an error inside EVALUATE propagates, a bad
\ dep line would otherwise leave (dp-mode) set for the rest of the session and
\ every later dep word would read as a scan rather than running. Clear the mode,
\ then re-raise -- `0 throw` is a no-op, so the clean path is unchanged.
: (dp-dep-line) ( -- )
    1 (dp-mode) !
    (dp-la) @ (dp-lu) @ ['] evaluate catch
    0 (dp-mode) !
    throw ;

: (dp-do-line) ( -- more? )                 \ false ends the dep block
    (dp-tu) @ 0= if  true exit  then                    \ blank
    s" \" (dp-tok=) if  true exit  then                 \ comment
    s" (" (dp-tok=) if  true exit  then                 \ ( comment ) on its own line
    s" require" (dp-tok=) if  (dp-req-line) true exit  then
    s" needs-cmd" (dp-tok=)  s" needs-lib" (dp-tok=) or
    s" wants-cmd" (dp-tok=) or  s" wants-lib" (dp-tok=) or
    if  (dp-dep-line) true exit  then
    false ;

: (dp-scan) ( i -- )                        \ read one queued file's dep block
    dup (dp-par) !                          \ whatever it requires, it required
    (dp-resolve) 0= if  exit  then
    (dp-dir!)                               \ its own lines resolve from here
    (dp-path$) r/o open-file if  drop exit  then   ( fid )
    >r
    begin
        (dp-buf) 511 r@ read-line           ( u2 flag ior )
        if  2drop false  else
            if  (dp-lu) !  (dp-buf) (dp-la) !  true
            else  drop false  then
        then
    while
        (dp-la) @ (dp-lu) @ (dp-token) (dp-tu) ! (dp-ta) !
        (dp-do-line) 0= if  r> close-file drop exit  then
    repeat
    r> close-file drop ;

\ --- the run ---
: (dp-ends-fs?) ( c-addr u -- flag )
    dup 3 < if  2drop false exit  then
    +  3 -  3  s" .fs" compare 0= ;

\ Always take our own copy: the name comes from the input source, and EVALUATE
\ runs over the block below before the verdict prints it back.
: (dp-name!) ( c-addr u -- c-addr' u' )     \ ".fs" appended if it is not there
    2dup (dp-ends-fs?) if  dup  else  dup 3 +  then    \ its length, finished
    (dp-nmax) 1- > if  2drop (dp-nbuf) 0 exit  then     \ a count byte holds 255
    dup >r  (dp-nbuf) swap cmove  r> (dp-nu) !
    (dp-nbuf) (dp-nu) @ (dp-ends-fs?) 0= if
        s" .fs" dup >r  (dp-nbuf) (dp-nu) @ +  swap cmove  r> (dp-nu) +!
    then
    (dp-nbuf) (dp-nu) @ ;

: (dp-s) ( n -- )  1 > if  ." s"  then ;

: (dp-verdict) ( c-addr u -- )
    (dp-misses) @ ?dup if                   \ true however much was left unread
        >r type ."  will not load: " r@ . ." requirement" r> (dp-s)
        ."  missing." cr exit  then
    \ Everything below this line is a PROMISE about what will happen, and we
    \ can only make one about the files we actually read.
    (dp-cut) @ if
        type ." : nothing missing in the first " (dp-qmax) . ." files, but"
        ."  there are more -- the check did not finish." cr exit  then
    (dp-soft) @ ?dup if
        >r type ."  will load; " r@ . ." optional requirement" r> (dp-s)
        ."  missing." cr exit  then
    (dp-total) @ 0= if  type ." : no requirements declared." cr exit  then
    type ." : all " (dp-total) @ dup . ." requirement" (dp-s) ."  met." cr ;

: (dp-run) ( c-addr u -- )
    0 (dp-qn) !  0 (dp-misses) !  0 (dp-soft) !  0 (dp-total) !  0 (dp-cut) !
    -1 (dp-par) !  (dp-q+)  0 (dp-i) !
    begin  (dp-i) @ (dp-qn) @ <  while
        (dp-i) @ 0= dup (dp-top) !          ( top? )
        0= 2 and (dp-ind) !                 \ nested sections sit one step in
        (dp-misses) @ (dp-soft) @ + >r      \ what was missing before this file
        true (dp-quiet) !  (dp-i) @ (dp-scan)  false (dp-quiet) !
        (dp-misses) @ (dp-soft) @ + r> <>   ( found something? )
        (dp-top) @ or if                    \ the named file always prints
            (dp-ind) @ spaces  (dp-i) @ (dp-q@) type cr  (dp-i) @ (dp-scan)
        then
        1 (dp-i) +!
    repeat ;

\ DEPS-PATH is DEPS once the filename is settled: the report and its verdict,
\ over a path you already hold. DEPS parses a name and searches for it, then
\ ends here. Public because composing with it should not mean reaching for
\ internals -- `help (dp-run)` answers nothing, so an example built on
\ (dp-run)/(dp-verdict) sends a reader somewhere the help system denies exists.
: deps-path ( c-addr u -- )  2dup (dp-run) (dp-verdict) ;

: deps ( "name" -- )
    parse-word dup 0= if
        2drop ." usage: deps <file>" cr exit  then
    (dp-name!) dup 0= if
        2drop ." deps: name too long" cr exit  then
    2dup (dp-search) 0= if
        ." deps: cannot find " type ."  (not in . or on BASICFORTH_PATH)" cr
        exit  then
    deps-path ;

\ WORD-DEPS is the other question people actually ask: not "what does this file
\ need" but "I am using this word -- what does the file it came from need?"
\ It is DEPS reached through the dictionary instead of through a filename, and
\ it is deliberately a third word rather than a smarter DEPS: name resolution
\ does not belong in the layer that handles files. `see word-deps` shows the
\ whole of it, which is the point -- the pieces compose, and this is the proof.
: word-deps ( "name" -- )
    parse-word dup 0= if
        2drop ." usage: word-deps <word>" cr exit  then
    2dup where-path if
        2swap 2drop  deps-path  exit  then
    ." word-deps: " type ."  came from no file you can inspect" cr
    ." (a primitive, typed this session, or undefined -- try `where`)" cr ;

\ .MODULE: a file named on the command line loads next, so it gets the next free
\ source id. ARGC is read here because NEXT-ARG can count it down later.
: (mod-src1!) ( -- )
    argc @ 2 < if  0 (mod-src1) !  exit  then
    1 begin  dup (source-path) nip while  1+  repeat  (mod-src1) ! ;
(mod-src1!)
(latest@) (sw-mark) !                       \ .MODULE boundary: LATEST at end of core.fs
(session-mark!)                             \ -session/new/load restore point: HERE+LATEST
                                            \ here, so they forget the whole module (keep last!)
