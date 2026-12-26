#!/bin/sh
# getdis.sh <basicforth> <forth dir> <bench dir> <mandel.fs> <out dir>
# The words of four benchmarks, as this build compiles them.
bf=$1; lib=$2; b=$3; mandel=$4; out=$5
d() { # <file> <name> <words...>
    f=$1; n=$2; shift 2; src="require disasm.fs
include $f"
    for w in "$@"; do src="$src
dis $w"; done
    printf '%s\nbye\n' "$src" | BASICFORTH_PATH=$lib $bf 2>&1 > $out/$n.dis
}
d $b/matrix.fs matrix innerproduct
d $b/bubble.fs bubble bubble
d $mandel mandel iterations step escaped?
d $b/fib.fs fib fib
