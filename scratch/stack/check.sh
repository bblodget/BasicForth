#!/bin/sh
# check.sh x86|arm64 -- the steps RESULTS.md gives do what it says:
#   convert.sh makes the v0_*.s files here again, byte for byte
#   a conversion that fails leaves the file that was there
#   build.sh says so when the compiler does
a=${1:-x86}; cd "$(dirname "$0")" || exit 2; bad=0
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cp -r $a "$t/before"
./convert.sh $a || { echo "FAIL: convert.sh $a"; bad=1; }
for p in matrix bubble mandel fib; do
    cmp -s $a/v0_$p.s "$t/before/v0_$p.s" || { echo "FAIL: v0_$p.s is not what was there"; bad=1; }
done
mkdir "$t/x" && cp $a/*.s "$t/x/" && echo "not a listing" > "$t/x/fib.dis"
for p in matrix bubble mandel; do cp $a/$p.dis "$t/x/"; done
if ./convert.sh "$t/x" $a 2>/dev/null; then echo "FAIL: a listing with no word in it converted"; bad=1; fi
cmp -s "$t/x/v0_fib.s" $a/v0_fib.s || { echo "FAIL: a failed conversion changed v0_fib.s"; bad=1; }
mkdir "$t/b" && cp -r main.c build.sh $a "$t/b/" && echo "this is not assembler" >> "$t/b/$a/hand.s"
if (cd "$t/b" && ./build.sh $a >/dev/null 2>&1); then echo "FAIL: build.sh passed with a source that does not assemble"; bad=1; fi
[ $bad = 0 ] && echo "ok"; exit $bad
