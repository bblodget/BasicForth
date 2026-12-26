#!/bin/sh
# build.sh x86|arm64  -- makes ./k from today's code (v0_*.s) and hand.s
a=$1
case $a in x86) f=-no-pie;; *) f=;; esac
gcc -O1 $f -o k main.c $a/enter.s $a/hand.s $a/v0_matrix.s $a/v0_bubble.s $a/v0_mandel.s $a/v0_fib.s \
    -Wl,--defsym=v0_escaped=v0_escaped_ 2>&1 | grep -v "repeat count is zero\|Assembler messages"
exit 0
