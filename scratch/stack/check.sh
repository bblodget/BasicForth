#!/bin/sh
# check.sh x86|arm64 -- the steps RESULTS.md gives do what it says. Everything is done
# in a copy; no file here is written.
#   convert.sh makes the v0_*.s files again, byte for byte
#   a conversion that fails says so and leaves the file that was there
#   so does one whose result cannot be put in place
#   build.sh says so when the compiler does
a=${1:-x86}; cd "$(dirname "$0")" || exit 2; bad=0
t=$(mktemp -d) || exit 2; trap 'rm -rf "$t"' EXIT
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
# with no temporary directory to be had, each stops before it does anything
mkdir "$t/shim" && printf '#!/bin/sh\nexit 1\n' > "$t/shim/mktemp" && chmod +x "$t/shim/mktemp"
fresh notemp
(PATH="$t/shim:$PATH" ./convert.sh "$t/notemp" $a >/dev/null 2>&1)
[ $? = 2 ] || { echo "FAIL: convert.sh went on without a temporary file"; bad=1; }
mkdir "$t/b2" && cp -r main.c build.sh $a "$t/b2/"
(cd "$t/b2" && PATH="$t/shim:$PATH" ./build.sh $a >/dev/null 2>&1)
[ $? = 2 ] || { echo "FAIL: build.sh went on without a temporary file"; bad=1; }
[ $bad = 0 ] && echo "ok"; exit $bad
