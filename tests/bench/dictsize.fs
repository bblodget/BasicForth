\ BasicForth — how the dictionary in use divides
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Load whatever is to be measured, then this file, at the prompt or piped in:
\
\     include my-program.fs
\     include tests/bench/dictsize.fs
\
\ Alone, `basicforth tests/bench/dictsize.fs` measures core.fs.
\
\ It walks the headers from the newest word down to the first one that is not
\ a primitive, and prints numbers of bytes. In the data region: the headers
\ (link, flags, name, code pointer, code length, source), the rest (records,
\ bodies, buffers, anything allotted) and their total, which is all that is
\ in use there. In the code region: the code (each word's code length), what
\ is between (the cell in front of the code of a constant, a variable and
\ their kin, and what brings the next word to a multiple of 16) and their
\ total, again all that is in use. The last number is the text of the strings
\ compiled into definitions, in the string region.
\ docs/Dictionary.md has the layout this reads; docs/Engine_Plan.md, under
\ the split track, has what it measured.

(strings) nip  (code-here) (regions) @ -  here (latest@)  \ before anything here
variable (dsz-hdr)  variable (dsz-code)  variable (dsz-rest)  variable (dsz-n)
: (dsz-cp) ( nt -- a )  dup 8 + c@ 31 and 10 + 7 + -8 and + ;   \ its code pointer
: (dsz-one) ( upper nt -- )
    1 (dsz-n) +!
    dup (dsz-cp) 8 + l@ (dsz-code) +!
    dup (dsz-cp) 20 +                    ( upper nt end )    \ of its header
    dup rot - (dsz-hdr) +!   - (dsz-rest) +! ;
\ The primitives, which end the chain, have a code length of 0.
: (dsz-walk) ( upper nt -- )
    begin  dup (dsz-cp) 8 + l@  while
        2dup (dsz-one)  nip dup @
    repeat 2drop ;
(dsz-walk)
(dsz-n) @ . ." words  data: "  (dsz-hdr) @ . ." headers  "
(dsz-rest) @ . ." rest  "  (dsz-hdr) @ (dsz-rest) @ + . ." total  code: "
(dsz-code) @ . ." code  "  dup (dsz-code) @ - . ." between  "  . ." total  "
. ." strings" cr
