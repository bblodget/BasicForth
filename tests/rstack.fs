\ rstack.fs -- where the return stack is, for the tests (include tests/rstack.fs)
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ rs-mark ( -- )       note where the return stack is, and
\ rs-back? ( -- f )    is it there again?
\
\ Both typed at the prompt, where nothing of a program's is on it. A way out of a word that
\ left a frame of locals behind, or anything else, or took too much off, is a false here.
\ Only an instruction can tell, so (rs@) is laid down by hand: a number is pushed, and the
\ stack pointer goes in the place of it. A definition ends in the RET of the one or the other.
: (rs-ret) ;  (code-here) 4 - l@ $D65F03C0 = constant (rs-arm?)
: (rs@) ( -- a )  0 [ (rs-arm?) [if] $910003F4 4 [else] $E68949 3 [then] (code,) ] ;
variable (rs0)
: rs-mark ( -- )  (rs@) (rs0) ! ;
: rs-back? ( -- f )  (rs@) (rs0) @ = ;
