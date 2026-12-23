\ The kernels, as BasicForth source. capture.py feeds this to a build and turns
\ what `dis` prints into variant A. Each k- word takes a repeat count n.
require disasm.fs

create cells-buf 1024 8 * allot
create flags 8190 allot
variable eflag   flags 8190 + eflag !

: k-empty  ( n -- )      0 ?do loop ;
: k-inc    ( n -- )      0 ?do i 1+ 1+ 1+ 1+ drop loop ;
: k-incsum ( n -- sum )  0 swap 0 ?do i 1+ 1+ 1+ 1+ + loop ;
: k-dup    ( n -- )      0 ?do i dup drop drop loop ;

: fib ( n1 -- n2 )
    dup 2 < if drop 1 else dup 1- recurse swap 2 - recurse + then ;
: k-fib    ( n -- f )    0 swap 0 ?do drop 20 fib loop ;

\ One pass of the bubble sort per count: 1023 neighbors, swapped if out of order.
: k-bubble ( n -- )
    0 ?do
      cells-buf 1023 8 * over + swap do
        i 2@ > if i 2@ swap i 2! then
      8 +loop
    loop ;

\ Gforth's siev.fs
: primes  ( -- n )  flags 8190 1 fill  0 3  eflag @ flags
  do   i c@
       if  dup i + dup eflag @ <
           if    eflag @ swap
                 do  0 i c! dup  +loop
           else  drop  then  swap 1+ swap
           then  2 +
       loop  drop ;
: k-siev   ( n -- p )    0 swap 0 ?do drop primes loop ;

: f-juggle ( a b c -- n )  over + >r + r> * ;
: k-juggle ( n -- sum )  0 swap 0 ?do i 3 5 f-juggle + loop ;

: f-mix    ( a b c -- n )  rot over + >r swap r> + + ;
: k-mix    ( n -- sum )  0 swap 0 ?do i 3 5 f-mix + loop ;
