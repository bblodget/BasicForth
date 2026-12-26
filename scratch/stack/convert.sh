#!/bin/sh
# convert.sh <dir> [x86|arm64] -- <dir>/<program>.dis to <dir>/v0_<program>.s for the
# four programs. The architecture is the directory's name unless given. A file is
# replaced only when its conversion worked, and it is an error if it then is not the
# conversion.
d=$1; a=${2:-$(basename "$d")}; here=$(dirname "$0"); bad=0
t=$(mktemp -d) || exit 2; trap 'rm -rf "$t"' EXIT
for p in matrix bubble mandel fib; do
    if ! python3 "$here/dis2s.py" "$a" v0 "$d/$p.dis" > "$t/$p.s"; then
        echo "convert.sh: $d/$p.dis did not convert" >&2; bad=1
    elif ! cp "$t/$p.s" "$d/v0_$p.s.new" || ! mv -T "$d/v0_$p.s.new" "$d/v0_$p.s" 2>/dev/null \
            || ! cmp -s "$t/$p.s" "$d/v0_$p.s"; then
        rm -f "$d/v0_$p.s.new"; echo "convert.sh: $d/v0_$p.s was not replaced" >&2; bad=1
    fi
done
exit $bad
