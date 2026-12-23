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
\ It walks the headers from the newest word down to the first one in the
\ dictionary space and prints numbers of bytes: the headers (link, flags,
\ name, code pointer, code length, source, and in front of the code of a
\ constant, a variable and their kin 12 bytes for the address of their
\ data), the code (each word's code length), the rest (bodies, buffers,
\ cells, anything allotted) and their total, which is all that is in use
\ there. The last number is the text of the strings compiled into
\ definitions. That is in a space of its own and not in the total.
\ docs/Dictionary.md has the layout this reads; docs/Engine_Plan.md, under
\ the split track, has what it measured.

(strings) nip  here (latest@)        \ before anything here is defined
variable (dsz-hdr)  variable (dsz-code)  variable (dsz-rest)  variable (dsz-n)
: (dsz-cp) ( nt -- a )  dup 8 + c@ 31 and 10 + 7 + -8 and + ;   \ its code pointer
: (dsz-one) {: upper nt | cs len :}
    nt (dsz-cp) @ to cs
    nt (dsz-cp) 8 + l@ to len
    cs nt - (dsz-hdr) +!   len (dsz-code) +!   upper cs len + - (dsz-rest) +!
    1 (dsz-n) +! ;
\ The primitives, which end the chain, have a code length of 0.
: (dsz-walk) ( upper nt -- )
    begin  dup (dsz-cp) 8 + l@  while
        2dup (dsz-one)  nip dup @
    repeat 2drop ;
(dsz-walk)
(dsz-n) @ . ." words  "  (dsz-hdr) @ . ." headers  "  (dsz-code) @ . ." code  "
(dsz-rest) @ . ." rest  "  (dsz-hdr) @ (dsz-code) @ + (dsz-rest) @ + . ." total  "
. ." strings" cr
