#!/bin/sh
# convert.sh <dir> [x86|arm64] -- <dir>/<program>.dis to <dir>/v0_<program>.s for the
# four programs. The architecture is the directory's name unless given. A file is
# replaced only when its conversion worked.
d=$1; a=${2:-$(basename "$d")}; here=$(dirname "$0"); bad=0
for p in matrix bubble mandel fib; do
    if python3 "$here/dis2s.py" "$a" v0 "$d/$p.dis" > "$d/v0_$p.s.new"; then
        mv "$d/v0_$p.s.new" "$d/v0_$p.s"
    else
        rm -f "$d/v0_$p.s.new"; echo "convert.sh: $d/$p.dis did not convert" >&2; bad=1
    fi
done
exit $bad
