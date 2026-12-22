\ BasicForth — Mandelbrot benchmark
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Mandelbrot set in scaled integers (14 fraction bits). Needs 64-bit cells.
\ Written for this suite; the idea of including one came from a benchmark table
\ in a talk on an x86 Linux Forth.
\ The answer is the total number of iterations over the grid.

240 constant width
160 constant height
100 constant max-iter
65536 constant limit                    \ 4.0

\ Shift right, rounding down. The bias keeps the number positive for rshift, so
\ the result does not depend on how a system divides negative numbers.
: descale ( n -- n' )  1125899906842624 + 14 rshift 68719476736 - ;
: fx* ( a b -- a*b )  * descale ;
: square ( a -- a*a )  dup fx* ;

: escaped? ( zr zi -- flag )  square swap square + limit > ;
: step ( cr ci zr zi -- cr ci zr' zi' )
  2dup fx* 2* 3 pick + >r
  square swap square swap - 2 pick + r> ;
: iterations ( cr ci -- n )
  0 0 max-iter 0 do
    2dup escaped? if 2drop 2drop i unloop exit then
    step
  loop
  2drop 2drop max-iter ;

: >cr ( x -- cr )  49152 * width / 32768 - ;      \ -2.0 to 1.0
: >ci ( y -- ci )  32768 * height / 16384 - ;     \ -1.0 to 1.0
: total ( -- n )
  0 height 0 do
    width 0 do  i >cr j >ci iterations +  loop
  loop ;

: main ( -- )  total drop ;
: check ( -- )  total . ;
