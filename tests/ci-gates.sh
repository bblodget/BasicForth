#!/usr/bin/env bash
# `make gates` for CI, with one addition: a test that SKIPS has to be on the
# list in tests/ci-skips.txt, and every line on that list has to have skipped.
#
# The suites skip what a machine cannot run -- no libSDL3, no bwrap -- and say
# so on a SKIP line, and a run that skipped a whole section still ends
# "0 failed". At a desk someone reads those lines. Here nobody does, so a
# missing package would turn a section off and the run would stay green for
# weeks. The list is what makes a green run mean the tests ran.
#
# Both directions fail. A skip that is not listed is a section that went
# quiet; a listed skip that did not happen is a line to take off the list.
#
# The list describes a runner. A desk with more installed than one, a speech
# engine say, skips less and so fails the second count: there, `make gates`.

set -u
here="$(cd "$(dirname "$0")" && pwd)"
want="$here/ci-skips.txt"
log="$(mktemp)"
seen="$(mktemp)"
listed="$(mktemp)"
trap 'rm -f "$log" "$seen" "$listed"' EXIT

make -C "$here/.." gates 2>&1 | tee "$log"
rc=${PIPESTATUS[0]}

sed 's/\x1b\[[0-9;]*m//g' "$log" \
    | sed -n 's/^ *SKIP  *//p' | LC_ALL=C sort -u > "$seen"
grep -v -e '^#' -e '^[[:space:]]*$' "$want" | LC_ALL=C sort -u > "$listed"

extra="$(LC_ALL=C comm -23 "$seen" "$listed")"
gone="$(LC_ALL=C comm -13 "$seen" "$listed")"

echo ""
echo "Skips: $(wc -l < "$seen") seen, $(wc -l < "$listed") listed in tests/ci-skips.txt"
if [ -n "$extra" ]; then
    echo "Skipped, and not on the list:"
    printf '%s\n' "$extra" | sed 's/^/  /'
    rc=1
fi
# A suite that failed stops the ones after it, so their skips never print.
if [ -n "$gone" ] && [ "$rc" -eq 0 ]; then
    echo "On the list, and did not skip:"
    printf '%s\n' "$gone" | sed 's/^/  /'
    rc=1
fi
exit "$rc"
