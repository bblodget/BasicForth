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
\ It prints numbers of bytes, for each region all that is in use there. The
\ headers (link, flags, name, code pointer, code length, source, and behind that of a
\ short word what it is made of). The data
\ (records, bodies, buffers, anything allotted). In the code region: the code
\ (each word's code length), what is between (the cell in front of the code of
\ a constant, a variable and their kin, and what brings the next word to a
\ multiple of 16) and their total. The last number is the text of the strings
\ compiled into definitions.
\
\ The code is added up over a walk of the headers, from the newest word down to
\ the first one that is not a primitive. The headers are added up on the way,
\ and have to come to what their region has in use.
\ docs/Dictionary.md has the layout this reads; docs/Engine_Plan.md, under
\ the split track, has what it measured.

\ What is in use, before anything of this file
(strings) nip  (code-here) (regions) @ -  here (regions) 4 cells + @ -
(header-here) (regions) 6 cells + @ -  (latest@)
variable (dsz-hdr)  variable (dsz-code)  variable (dsz-n)
: (dsz-cp) ( nt -- a )  dup 8 + c@ 31 and 10 + 7 + -8 and + ;   \ its code pointer
\ What a short word is made of is behind its header, a cell for each item.
: (dsz-body) ( nt -- u )
    dup 9 + c@ 15 and if drop 0 exit then           \ only a colon word has any
    (dsz-cp) 20 + l@  dup 256 and if 255 and cells else drop 0 then ;
\ The primitives, which end the chain, have a code length of 0.
: (dsz-walk) ( nt -- )
    begin  dup (dsz-cp) 8 + l@ dup  while   ( nt len )
        (dsz-code) +!  1 (dsz-n) +!
        dup (dsz-cp) 24 + over - (dsz-hdr) +!   \ the header ends 24 past there
        dup (dsz-body) (dsz-hdr) +!
        @
    repeat 2drop ;
(dsz-walk)
: (dsz-check) ( u -- u )
    dup (dsz-hdr) @ <> abort" the headers do not come to what is in use" ;
(dsz-check)
(dsz-n) @ . ." words  "  . ." headers  "  . ." data  code: "
(dsz-code) @ . ." code  "  dup (dsz-code) @ - . ." between  "  . ." total  "
. ." strings" cr
