#!/bin/sh
a=$1; case $a in x86) f=-no-pie;; *) f=;; esac
gcc -O1 $f -o k main.c $a/enter.s $a/fill.s $a/v0_siev.s $a/v2a_siev.s $a/v2b_siev.s $a/v0_matrix.s $a/v2_matrix.s
