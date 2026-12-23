\ BasicForth — What the standard core tests need before they load
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ Loaded by tests/test_standard.py, which reads the @@ lines printed here.
\ The test files beside this one are copies and are not edited, so whatever
\ they need from us goes here.

\ --- names ttester.fs compiles whether or not there is floating point ---
\ Its FTESTER checks a floating-point result. Without a separate
\ floating-point stack it is compiled for floats kept on the data stack. No
\ test calls it, so these only have to be there, one cell each.
: 0e     ( -- x )  0 ;
: fdrop  ( x -- )  drop ;
: f@     ( a-addr -- x )  @ ;
: fconf= ( x1 x2 -- flag )  = ;

include tester.fs

\ --- counting ---
\ `}` ends every test. This one also numbers it, from 1 in each file, and says
\ so when it is done; that is how the runner knows which line a failure is on
\ and that no test was passed over. It replaces the tester's on purpose.
variable tests-run
: mark  ( c-addr u -- )             \ start a report line:  @@NAME <number>
    cr ." @@" type space  base @ >r decimal  tests-run @ .  r> base ! ;
: }  ( ... -- )  1 tests-run +!  }  s" RAN" mark cr ;
: report-failure  ( c-addr u -- )  s" FAIL" mark error1 ;
' report-failure error-xt !
: end-of-tests  ( -- )  s" END" mark cr  0 tests-run ! ;
