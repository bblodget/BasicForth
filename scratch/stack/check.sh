#!/bin/sh
# check.sh x86|arm64 -- the steps RESULTS.md gives do what it says. Everything is done
# in a copy; no file here is written.
#   convert.sh makes the v0_*.s files again, byte for byte
#   a conversion that fails says so and leaves the file that was there
#   so does one whose result cannot be put in place
#   build.sh says so when the compiler does
a=${1:-x86}; cd "$(dirname "$0")" || exit 2; bad=0
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fresh() { rm -rf "$t/$1"; mkdir "$t/$1" && cp $a/*.dis $a/*.s "$t/$1/"; }

fresh again
./convert.sh "$t/again" $a || { echo "FAIL: convert.sh"; bad=1; }
for p in matrix bubble mandel fib; do
    cmp -s "$t/again/v0_$p.s" $a/v0_$p.s || { echo "FAIL: v0_$p.s is not what its listing converts to"; bad=1; }
done

fresh nolisting; echo "not a listing" > "$t/nolisting/fib.dis"
if ./convert.sh "$t/nolisting" $a 2>/dev/null; then echo "FAIL: a listing with no word in it converted"; bad=1; fi
cmp -s "$t/nolisting/v0_fib.s" $a/v0_fib.s || { echo "FAIL: a failed conversion changed v0_fib.s"; bad=1; }

fresh noplace; rm "$t/noplace/v0_fib.s" && mkdir "$t/noplace/v0_fib.s"
if ./convert.sh "$t/noplace" $a 2>/dev/null; then echo "FAIL: convert.sh passed with v0_fib.s not replaced"; bad=1; fi

mkdir "$t/b" && cp -r main.c build.sh $a "$t/b/" && echo "this is not assembler" >> "$t/b/$a/hand.s"
if (cd "$t/b" && ./build.sh $a >/dev/null 2>&1); then echo "FAIL: build.sh passed with a source that does not assemble"; bad=1; fi
[ $bad = 0 ] && echo "ok"; exit $bad
