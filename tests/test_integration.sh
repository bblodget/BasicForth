#!/bin/bash
# BasicForth — Integration Tests
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Usage: ./test_integration.sh [--section PATTERN | --list] <path-to-basicforth>

SECTION_FILTER=""
LIST_SECTIONS=""
while [ $# -gt 0 ]; do
    case "$1" in
        --section|-s)  SECTION_FILTER="$2"; shift 2 ;;
        --section=*)   SECTION_FILTER="${1#*=}"; shift ;;
        --list|-l)     LIST_SECTIONS=1; shift ;;
        --)            shift; break ;;
        *)             break ;;
    esac
done

if [ -n "$LIST_SECTIONS" ]; then
    sed -n 's/^section "\(.*\)"$/\1/p' "${BASH_SOURCE[0]}"
    exit 0
fi

if [ $# -eq 0 ]; then
    echo "Usage: $0 [--section PATTERN | --list] <path-to-basicforth> [args...]"
    exit 1
fi
# Everything left is the command that runs BasicForth -- one word natively, or
# several under emulation ("qemu-aarch64 -L /usr/aarch64-linux-gnu ./bin").
FORTH="$*"

# Resolve the repo root from this script's own location (it lives in tests/),
# so file-path tests work no matter what the caller's working directory is —
# i.e. the documented "./test_integration.sh <path-to-basicforth>" invocation
# from any directory, not only from the build dir the Makefile cd's into.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# A --section run re-execs a trimmed copy of this file out of a temp directory,
# where deriving the root from BASH_SOURCE would land in /tmp. The parent hands
# its answer down instead; nothing else sets this.
REPO_ROOT="${BF_TEST_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FORTH_LIB="$REPO_ROOT/src/forth"   # holds core.fs, found via BASICFORTH_PATH

# Startup appends $BASICFORTH_PACKAGES/lib (default ~/.basicforth/lib) to the search
# path, so without this a developer's own installed packages would join every
# test run and the suite would pass or fail by what happens to be installed.
# Pointing at a path that does not exist is deliberate: the root is "set", so
# the HOME default never applies, and every probe below it simply finds nothing.
# The section that tests the feature sets its own root over the top of this.
export BASICFORTH_PACKAGES="$REPO_ROOT/tests/.no-user-packages"

# --- section filter -------------------------------------------------------
# Gating the assert helpers is not enough: most assertions here are inline
# printf/((passed++)) blocks that never call one, so a helper-level filter
# still runs them -- measured at 488 assertions and 32s of a 46s run, four of
# them failing on setup their own section never did. So build a real subset
# instead: this file's header, the matching sections, and its summary footer,
# then re-exec that. Inline blocks and per-section setup come along, because
# they are simply the lines in between.
#
# A section that leans on state an earlier one built will fail here and pass in
# a full run. That makes this a development aid -- release verification runs
# the whole file, which is what the Makefile targets do.
if [ -n "$SECTION_FILTER" ]; then
    _bf_sub="$(mktemp -t bf-section-XXXXXX)" || exit 1
    trap 'rm -f "$_bf_sub"' EXIT
    awk -v pat="$(printf '%s' "$SECTION_FILTER" | tr '[:upper:]' '[:lower:]')" '
        /^total=\$\(\(passed \+ failed\)\)$/ { mode = "footer" }
        /^section "/ {
            name = $0
            sub(/^section "/, "", name); sub(/"$/, "", name)
            if (index(tolower(name), pat) > 0) { mode = "keep"; kept++ }
            else                                 mode = "drop"
        }
        mode != "drop" { print }
        END { if (kept == 0) exit 3 }
    ' "${BASH_SOURCE[0]}" > "$_bf_sub"
    if [ $? -eq 3 ]; then
        echo "No section matches '$SECTION_FILTER'. Available:" >&2
        sed -n 's/^section "\(.*\)"$/  \1/p' "${BASH_SOURCE[0]}" >&2
        exit 1
    fi
    # Not exec: that would replace this shell and lose the cleanup trap.
    BF_TEST_ROOT="$REPO_ROOT" bash "$_bf_sub" "$@"
    exit $?
fi

# core.fs runs the editor as ${VISUAL:-${EDITOR:-vi}}, so VISUAL OUTRANKS the
# EDITOR each edit/define test sets for itself. Inherited from the developer's
# environment it wins every time, the real editor opens, waits for a human, and
# 18 tests fail with output no one would connect to their shell profile.
# Clearing it is enough: ${VISUAL:-...} treats empty as unset.
unset VISUAL

# Every "is this library installed" gate below asks ldconfig, which lives in
# /sbin -- on root's PATH, but not on every developer's. That failure is
# SILENT and reads as good news: `! ldconfig -p | grep -q libSDL3` is TRUE when
# the command is missing, so the SDL, sound and speech sections all SKIP and
# the run still ends "0 failed". Resolve it once, by absolute path when the
# bare name is not found, so a green run means the tests actually ran.
LDCONFIG="$(command -v ldconfig || echo /sbin/ldconfig)"

# Colors
GREEN="\033[32m"
RED="\033[31m"
YELLOW="\033[33m"
NC="\033[0m"

# Counters
passed=0
failed=0
slowest_name=""
slowest_ms=0

# Threshold in ms — tests slower than this show timing inline
SLOW_THRESHOLD_MS=100

# Every test runs with BASICFORTH_PATH pointing at this checkout's library, so
# a `require` inside a test resolves from the tree under test and never from
# the caller's environment. Without it the suite silently borrowed whatever a
# sourced setup.sh had exported — green here, ten font failures in a
# bare shell or on a CI runner. Tests that need a different path (or none)
# still set their own on the command line, which wins over this default.
run_forth() {
    printf '%s\n' "$1" | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1
}

# Smoke check: does the binary run at all?
#
# Every assertion below compares captured output against an expectation, so a
# binary that dies on startup produces ~1000 failures that all read
# "Expected: 7  ok / Got:" and never say why. That is a genuinely bad first
# experience -- it looks exactly like core.fs not being found, which sends you
# off to check BASICFORTH_PATH and setup.sh. It cost real time when the ARM64
# I-cache bug made basicforth die with SIGILL before printing a byte.
#
# One trivial run first, and a specific message for each way it can fail.
smoke_out=$(printf 'bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
smoke_status=$?
if [ $smoke_status -ne 0 ] || [ -z "$smoke_out" ]; then
    printf "${RED}FATAL${NC}  %s does not run; the suite would report every test as a\n" "$FORTH"
    printf "       failure without saying why, so it is not being run.\n\n"
    if [ $smoke_status -gt 128 ]; then
        sig=$((smoke_status - 128))
        printf "       Killed by signal %d (%s).\n" "$sig" "$(kill -l $sig 2>/dev/null || echo unknown)"
        printf "       A binary that dies before printing anything is usually built\n"
        printf "       for another architecture, or hitting an instruction this CPU\n"
        printf "       does not implement.\n"
    elif [ $smoke_status -eq 124 ]; then
        printf "       Timed out after 10s without exiting on 'bye'.\n"
    elif [ -z "$smoke_out" ]; then
        printf "       Exited %d and printed nothing.\n" "$smoke_status"
    else
        printf "       Exited %d. Output was:\n" "$smoke_status"
        printf '%s\n' "$smoke_out" | sed 's/^/         /'
    fi
    exit 1
fi

# The binary starts, but without core.fs only the built-in primitives exist, so
# most assertions will fail. That is a library-path problem, not a broken
# binary -- and the two look identical once you are staring at a wall of
# failures. Say which one it is up front. Not fatal: `3 4 + .` genuinely works
# in this state, so the run is still informative.
case "$smoke_out" in
    *"core.fs not found"*)
        printf "${YELLOW}WARNING${NC}  the binary reports \"core.fs not found\", so only built-in\n"
        printf "         primitives are available and most tests below will fail.\n"
        printf "         This is a library path problem, not a broken binary.\n"
        printf "         BASICFORTH_PATH is set to %s\n\n" "$FORTH_LIB" ;;
esac

# The gates run this suite with the compiler's optimizations on and again with
# them off (BASICFORTH_OPTIMIZE=0). Ask the binary which this is.
case "$(printf '(optimize) @ 7 + . bye\n' | timeout 10 $FORTH 2>/dev/null | sed '/^> /d')" in
    *6*) OPT_MODE="on" ;;
    *7*) OPT_MODE="off" ;;
    *)   OPT_MODE="unknown" ;;
esac
echo "Compiler optimizations: $OPT_MODE"

# elapsed_ms: compute milliseconds between two %s.%N timestamps
elapsed_ms() {
    local start="$1" end="$2"
    awk "BEGIN { printf \"%d\", ($end - $start) * 1000 }"
}

# update_slowest: track the slowest test (call directly, not in subshell)
update_slowest() {
    local ms="$1" name="$2"
    if [ "$ms" -gt "$slowest_ms" ]; then
        slowest_ms="$ms"
        slowest_name="$name"
    fi
}

# assert_contains: check that output contains a fixed substring
# Matches a substring of the RAW capture -- which includes the echoed input,
# because run_forth pipes into a REPL that echoes what it reads. So an expected
# string that also appears in the input passes no matter what the code did:
#
#     assert_contains "x" '-1 1 <= .' "-1"    # green against a broken <=
#
# Prefer assert_result, which strips the echo first. This one is for the cases
# that genuinely want a fragment of the whole transcript. 112 of these currently
# have their expected text inside their own input -- see docs/TODO.md.
assert_contains() {
    local name="$1"
    local input="$2"
    local expected="$3"

    local t0 t1 ms
    t0=$(date +%s.%N)
    local output
    output=$(run_forth "$input")
    t1=$(date +%s.%N)
    ms=$(elapsed_ms "$t0" "$t1")
    update_slowest "$ms" "$name"

    if [[ "$output" == *"$expected"* ]]; then
        if [ "$ms" -ge "$SLOW_THRESHOLD_MS" ]; then
            printf "  ${GREEN}PASS${NC}  %s ${YELLOW}(%d ms)${NC}\n" "$name" "$ms"
        else
            printf "  ${GREEN}PASS${NC}  %s\n" "$name"
        fi
        ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Input:    %s\n" "$input"
        printf "    Expected: %s\n" "$expected"
        printf "    Got:      %s\n" "$(echo "$output" | head -5)"
        ((failed++))
    fi
}

# assert_result: like assert_contains, but matches only what the interpreter
# PRINTED.  run_forth captures the echoed input too ("> 5 5 <= ."), and
# assert_contains matches by substring, so an expectation that also occurs in the
# input passes no matter what the word does -- '-1 1 <= .' expecting "-1" is
# green even for a completely broken <=.  Dropping the echo first closes that
# hole.  Both forms of echo have to go: the "> " line and the "... " lines a
# multi-line input produces -- missing the latter is how the differential test
# below first passed against a deliberately broken <= (its echo contains "0=",
# which matched an expected "0").  Use this whenever the expected text could
# appear in the input.
# The default. Strips the prompt and continuation echoes, then matches the
# remaining output -- so a test cannot pass on the strength of its own input.
assert_result() {
    local name="$1"
    local input="$2"
    local expected="$3"

    local t0 t1 ms
    t0=$(date +%s.%N)
    local output
    output=$(run_forth "$input" | sed '/^> /d; /^>$/d; /^\.\.\. /d')
    t1=$(date +%s.%N)
    ms=$(elapsed_ms "$t0" "$t1")
    update_slowest "$ms" "$name"

    if [[ "$output" == *"$expected"* ]]; then
        if [ "$ms" -ge "$SLOW_THRESHOLD_MS" ]; then
            printf "  ${GREEN}PASS${NC}  %s ${YELLOW}(%d ms)${NC}\n" "$name" "$ms"
        else
            printf "  ${GREEN}PASS${NC}  %s\n" "$name"
        fi
        ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Input:    %s\n" "$input"
        printf "    Expected: %s\n" "$expected"
        printf "    Got:      %s\n" "$(echo "$output" | head -5)"
        ((failed++))
    fi
}

# hw_check NAME OUTPUT EXPECTED -- assert against output already captured, for
# cases that must run with an explicit environment rather than run_forth's.
hw_check() {
    if [[ "$2" == *"$3"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$1"
        printf "    Expected: %s\n" "$3"
        printf "    Got:      %s\n" "$(echo "$2" | head -5)"; ((failed++))
    fi
}

# assert_absent: the output must NOT contain the substring. Same echo-stripping
# as assert_result, which is the point of having it: run_forth captures the
# ECHOED INPUT too, so a hand-rolled `[[ "$out" != *x* ]]` can be defeated by
# the very text it is checking for appearing in the command that produced it.
assert_absent() {
    local name="$1"
    local input="$2"
    local unwanted="$3"

    local output
    output=$(run_forth "$input" | sed '/^> /d; /^>$/d; /^\.\.\. /d')

    if [[ "$output" != *"$unwanted"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"
        ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Input:      %s\n" "$input"
        printf "    Unexpected: %s\n" "$unwanted"
        printf "    Got:        %s\n" "$(echo "$output" | head -5)"
        ((failed++))
    fi
}

# assert_error: check that output contains a fixed substring (case-insensitive)
assert_error() {
    local name="$1"
    local input="$2"
    local expected="$3"

    local t0 t1 ms
    t0=$(date +%s.%N)
    local output
    output=$(run_forth "$input")
    t1=$(date +%s.%N)
    ms=$(elapsed_ms "$t0" "$t1")
    update_slowest "$ms" "$name"

    local lower_output lower_expected
    lower_output=$(echo "$output" | tr '[:upper:]' '[:lower:]')
    lower_expected=$(echo "$expected" | tr '[:upper:]' '[:lower:]')

    if [[ "$lower_output" == *"$lower_expected"* ]]; then
        if [ "$ms" -ge "$SLOW_THRESHOLD_MS" ]; then
            printf "  ${GREEN}PASS${NC}  %s ${YELLOW}(%d ms)${NC}\n" "$name" "$ms"
        else
            printf "  ${GREEN}PASS${NC}  %s\n" "$name"
        fi
        ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Input:    %s\n" "$input"
        printf "    Expected: %s\n" "$expected"
        printf "    Got:      %s\n" "$(echo "$output" | head -5)"
        ((failed++))
    fi
}

section() {
    printf "\n${YELLOW}--- %s ---${NC}\n" "$1"
}

echo "BasicForth Integration Tests"
echo "============================="
echo "Binary: $FORTH"
if [ -n "$BF_TEST_ROOT" ]; then
    # Only a --section child sets this. Say so loudly at both ends of the run:
    # a filtered green is not a green suite, and 11 of the 70 sections lean on
    # state an earlier section builds, so a failure here can be an artifact of
    # running alone rather than a real one.
    printf "${YELLOW}FILTERED RUN${NC} — a subset, for development. "
    printf "Confirm with a full run before believing either result.\n"
fi

# =========================================================================
section "Basic Arithmetic"
# =========================================================================

# Output format: "N  ok" where N is the printed number
assert_contains "addition"           "3 4 + ."             "7  ok"
assert_contains "subtraction"        "10 3 - ."            "7  ok"
assert_contains "multiplication"     "6 7 * ."             "42  ok"
assert_contains "compound expr"      "2 3 + 4 * ."         "20  ok"
assert_contains "multiple ops"       "1 2 3 4 + + + ."     "10  ok"
assert_contains "/mod quotient"      "17 5 /mod . ."       "3 2  ok"
assert_contains "/mod exact"         "20 4 /mod . ."       "5 0  ok"
assert_contains "negate positive"    "42 negate ."         "-42  ok"
assert_contains "negate negative"    "-7 negate ."         "7  ok"
assert_contains "abs positive"       "42 abs ."            "42  ok"
assert_contains "abs negative"       "-42 abs ."           "42  ok"
assert_contains "min"                "3 7 min ."           "3  ok"
assert_contains "max"                "3 7 max ."           "7  ok"
assert_result "min negative"        "-3 -7 min ."         "-7  ok"
assert_result "max negative"        "-3 -7 max ."         "-3  ok"
assert_result "min mixed signs"     "-1 1 min ."          "-1  ok"
assert_result "max mixed signs"     "2 . -1 1 max ."      "2 1  ok"
assert_result "min equal"           "9 -4 -4 min . ."     "-4 9  ok"
assert_result "max equal"           "9 -4 -4 max . ."     "-4 9  ok"
# The ends of the range: their difference overflows a signed cell.
assert_result "min range ends"      "-1 1 rshift 1 63 lshift 2dup min -rot swap min = . -1 1 rshift 1 63 lshift min ." "-1 -9223372036854775808  ok"
assert_result "max range ends"      "1 63 lshift -1 1 rshift 2dup max -rot swap max = . 1 63 lshift -1 1 rshift max ." "-1 9223372036854775807  ok"
assert_contains "1+"                 "41 1+ ."             "42  ok"
assert_contains "1-"                 "43 1- ."             "42  ok"

# =========================================================================
section "Stack Operations"
# =========================================================================

assert_contains "dup"                "5 dup + ."           "10  ok"
assert_contains "drop"               "1 2 3 drop . ."      "2 1  ok"
assert_contains "swap"               "1 2 swap . ."        "1 2  ok"
assert_contains "over"               "1 2 over . . ."      "1 2 1  ok"
assert_contains "rot"                "1 2 3 rot . . ."     "1 3 2  ok"
assert_contains "-rot"               "1 2 3 -rot . . ."    "2 1 3  ok"
assert_contains "nip"                "1 2 3 nip . ."       "3 1  ok"
assert_contains "tuck"               "1 2 tuck . . ."      "2 1 2  ok"
assert_contains "2dup"               "1 2 2dup . . . ."    "2 1 2 1  ok"
assert_contains "2drop"              "1 2 3 4 2drop . ."   "2 1  ok"
assert_contains "depth empty"        "depth ."             "0  ok"
assert_contains "depth with items"   "1 2 3 depth ."       "3  ok"
assert_contains "?dup non-zero"      "5 ?dup . ."          "5 5  ok"
assert_contains "?dup zero"          "0 ?dup ."            "0  ok"
assert_contains "clearstack"         "1 2 3 clearstack depth ."  "0  ok"
assert_contains "clearstack empty"   "clearstack depth ."  "0  ok"

# =========================================================================
section "Stack Display"
# =========================================================================

assert_contains ".s empty"           ".s"                  "<0>"
assert_result ".s with items"      "1 2 3 .s"            "1 2 3"

# =========================================================================
section "Comparison Words"
# =========================================================================

assert_contains "= equal"            "42 42 = ."           "-1  ok"
assert_contains "= unequal"          "42 7 = ."            "0  ok"
assert_contains "< true"             "3 10 < ."            "-1  ok"
assert_contains "< false"            "10 3 < ."            "0  ok"
assert_contains "< equal"            "5 5 < ."             "0  ok"
assert_contains "> true"             "10 3 > ."            "-1  ok"
assert_contains "> false"            "3 10 > ."            "0  ok"
assert_contains "0= zero"            "0 0= ."              "-1  ok"
assert_contains "0= non-zero"        "42 0= ."             "0  ok"
assert_contains "0< negative"        "-7 0< ."             "-1  ok"
assert_contains "0< positive"        "7 0< ."              "0  ok"
assert_contains "0< zero"            "0 0< ."              "0  ok"
# Negative operands and the ends of the signed range: MIN = 1 63 lshift,
# MAX = -1 1 rshift. MIN - MAX overflows a cell, so a comparison that
# subtracts and tests the sign fails here.
assert_result "= less, negative"       '-5 -4 = .'                            "0  ok"
assert_result "= equal, negative"      '-5 -5 = .'                            "-1  ok"
assert_result "= greater, negative"    '-4 -5 = .'                            "0  ok"
assert_result "= zero cross"           '-1 0 = .'                             "0  ok"
assert_result "= min/max"              '1 63 lshift -1 1 rshift = .'          "0  ok"
assert_result "= max/min"              '-1 1 rshift 1 63 lshift = .'          "0  ok"
assert_result "= min/min"              '1 63 lshift dup = .'                  "-1  ok"
assert_result "= max/max"              '-1 1 rshift dup = .'                  "-1  ok"
assert_result "< less, negative"       '-5 -4 < .'                            "-1  ok"
assert_result "< equal, negative"      '-5 -5 < .'                            "0  ok"
assert_result "< greater, negative"    '-4 -5 < .'                            "0  ok"
assert_result "< zero cross"           '-1 0 < .'                             "-1  ok"
assert_result "< min/max"              '1 63 lshift -1 1 rshift < .'          "-1  ok"
assert_result "< max/min"              '-1 1 rshift 1 63 lshift < .'          "0  ok"
assert_result "< min/min"              '1 63 lshift dup < .'                  "0  ok"
assert_result "< max/max"              '-1 1 rshift dup < .'                  "0  ok"
assert_result "> less, negative"       '-5 -4 > .'                            "0  ok"
assert_result "> equal, negative"      '-5 -5 > .'                            "0  ok"
assert_result "> greater, negative"    '-4 -5 > .'                            "-1  ok"
assert_result "> zero cross"           '-1 0 > .'                             "0  ok"
assert_result "> min/max"              '1 63 lshift -1 1 rshift > .'          "0  ok"
assert_result "> max/min"              '-1 1 rshift 1 63 lshift > .'          "-1  ok"
assert_result "> min/min"              '1 63 lshift dup > .'                  "0  ok"
assert_result "> max/max"              '-1 1 rshift dup > .'                  "0  ok"
assert_result "0= negative"            '-1 0= .'                              "0  ok"
assert_result "0= min"                 '1 63 lshift 0= .'                     "0  ok"
assert_result "0= max"                 '-1 1 rshift 0= .'                     "0  ok"
assert_result "0= high half only"      '1 32 lshift 0= .'                     "0  ok"
assert_result "0< min"                 '1 63 lshift 0< .'                     "-1  ok"
assert_result "0< max"                 '-1 1 rshift 0< .'                     "0  ok"

# =========================================================================
section "Boolean Logic"
# =========================================================================

assert_contains "and"         ': test $FF00 $0FF0 and . ; test'   "3840  ok"
assert_contains "or"          ': test $FF00 $0FF0 or . ; test'    "65520  ok"
assert_contains "xor"         ': test $FF00 $0FF0 xor . ; test'   "61680  ok"
assert_contains "invert 0"           "0 invert ."          "-1  ok"
assert_contains "invert -1"          "-1 invert ."         "0  ok"

assert_contains "popcount 0"         "0 popcount ."        "0  ok"
assert_contains "popcount 7"         "7 popcount ."        "3  ok"
assert_contains "popcount 255"       "255 popcount ."      "8  ok"
assert_contains "popcount -1"        "-1 popcount ."       "64  ok"
assert_contains "popcount top bit"   "1 63 lshift popcount ."   "1  ok"
assert_contains "popcount alternating" ': test $5555555555555555 popcount . ; test' "32  ok"
# the mask idiom documented on this word must not disturb the caller's BASE:
# `[ hex ] .. [ decimal ]` would leave BASE decimal for whoever loaded it
assert_contains "\$-prefix literal leaves BASE alone" \
    'hex : m $5555555555555555 ; base @ decimal .'  "16  ok"

# ...and run the `zero-fields` definition EXACTLY as the reference page writes
# it, so the page is what is under test rather than a copy of it that can
# drift. A bracket-form mask computes the same answer and still fails here.
doc_zf=$(sed -n '/^## popcount/,/^## There is no/p' \
             "$REPO_ROOT/docs/Language-Reference/Comparison.md" \
         | sed -n '/: zero-fields/,/;$/p' | sed 's/^    //' | tr '\n' ' ')
if [[ -z "$doc_zf" ]]; then
    printf "  ${RED}FAIL${NC}  documented zero-fields: snippet not found in Comparison.md\n"; ((failed++))
else
    assert_contains "documented zero-fields works and leaves BASE alone" \
        "hex $doc_zf base @ decimal . -1 zero-fields . 0 zero-fields ." "16 0 32  ok"
fi
# every bit position, checked against a counting loop — catches a shift or
# mask that is right for small values and wrong at the top of the cell
assert_contains "popcount vs loop, all 64 bit positions" \
    ': ref ( x -- n ) 0 swap 64 0 do dup 1 and rot + swap 1 rshift loop drop ;
     : chk 0 64 0 do 1 i lshift dup popcount swap ref <> if 1+ then loop . ;
     chk' "0  ok"

# =========================================================================
section "Memory Access"
# =========================================================================

# Note: HERE is not yet exposed as a Forth word

# 16/32-bit memory access (w@/w! l@/l!) — used by graphics pixels and C structs
assert_contains "l! / l@"            'pad $11223344 over l! l@ .'         "287454020"
assert_contains "w! / w@"            'pad $ABCD over w! w@ .'             "43981"
assert_contains "l! writes 4 bytes"  'pad -1 over ! 0 over l! @ u.'      "18446744069414584320"
assert_contains "w! writes 2 bytes"  'pad -1 over ! 0 over w! @ u.'      "18446744073709486080"

# =========================================================================
section "User-defined Words"
# =========================================================================

assert_contains "define and use"     ": double dup + ; 5 double ."       "10  ok"
assert_contains "word calling word"  ": double dup + ; : quad double double ; 3 quad ." "12  ok"
assert_contains "empty definition"   ": noop ; 1 noop ."                 "1  ok"
assert_contains "redefine word"      ": foo 1 ; : foo 2 ; foo ."        "2  ok"
assert_contains "square"             ": square dup * ; 7 square ."       "49  ok"
assert_contains "cube"               ": cube dup dup * * ; 3 cube ."    "27  ok"
assert_contains "multi-line def" "$(printf ': double dup + ;\n5 double .')" "10  ok"

# =========================================================================
section "Redefinition warning"
# =========================================================================
# Interactive redefinitions print gforth's "redefined foo" (build_header
# checks find before building, gated on cur_source_id == 0 so file loads —
# startup core.fs, include/require, module reloads — stay silent and free).

assert_contains "colon redefine warns"    ": rw1 1 ; : rw1 2 ;"          "redefined rw1"
assert_contains "variable redefine warns" "variable rw2 variable rw2"    "redefined rw2"
assert_contains "create redefine warns"   "create rw3 create rw3"        "redefined rw3"
assert_contains "constant redefine warns" "1 constant rw4 2 constant rw4" "redefined rw4"
assert_contains "defer redefine warns"    "defer rw5 defer rw5"          "redefined rw5"
assert_contains "cross-definer warns"     "variable rw6 : rw6 1 ;"       "redefined rw6"
assert_contains "warns with name as typed" ": rw7 1 ; : RW7 2 ;"         "redefined RW7"
assert_contains "evaluate redefine warns" $': rw8 1 ;\ns" : rw8 2 ;" evaluate' "redefined rw8"

# First definitions must stay silent (and so must startup: any "redefined"
# during core.fs would show up in every test above this line)
fresh_out=$(run_forth ": rw9 1 ; variable rw10 rw9 .")
if [[ "$fresh_out" == *"1  ok"* && "$fresh_out" != *"redefined"* ]]; then
    printf "  ${GREEN}PASS${NC}  first definitions are silent\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  first definitions are silent\n"
    printf "    Got:      %s\n" "$(echo "$fresh_out" | head -4)"; ((failed++))
fi

# :e never warns — it REQUIRES the word to exist, so "redefined" is its
# whole job description ((ce-go) arms the one-shot (redef-quiet) skip).
# The next plain redefinition must still warn (the skip is consumed).
rde_dir="$(mktemp -d)"
rde_forth="${FORTH/.\//$PWD/}"   # absolutize ./basicforth in place — $FORTH may be
                                 # a multi-word qemu command, and the test cds away
rde_out=$( cd "$rde_dir" && printf 'save t\n: f 1 ;\n:e f 2 ;\nf .\n: f 3 ;\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $rde_forth 2>&1 )
if [[ $(echo "$rde_out" | grep -c "redefined f") -eq 1 && "$rde_out" == *"2  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  :e redefines silently; next plain redefine still warns\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  :e redefines silently; next plain redefine still warns\n"
    printf "    Got:      %s\n" "$(echo "$rde_out" | head -8)"; ((failed++))
fi
rm -rf "$rde_dir"

# Redefinitions INSIDE an included file are silent — libraries and module
# reloads redefine on purpose
rdw_dir="$(mktemp -d)"
printf ': rwf 1 ;\n: rwf 2 ;\nvariable rwf\n' > "$rdw_dir/redefs.fs"
rdw_out=$(run_forth "include $rdw_dir/redefs.fs  : rwf 9 ;")
# exactly ONE warning: the interactive : rwf 9 ; — none from inside the file
if [[ $(echo "$rdw_out" | grep -o "redefined rwf" | wc -l) -eq 1 ]]; then
    printf "  ${GREEN}PASS${NC}  include: file redefinitions silent, next interactive warns\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  include: file redefinitions silent, next interactive warns\n"
    printf "    Got:      %s\n" "$(echo "$rdw_out" | head -4)"; ((failed++))
fi
rm -rf "$rdw_dir"

# =========================================================================
section "Return Stack"
# =========================================================================

assert_contains ">r r> round-trip"   ": test 5 >r r> ; test ."          "5  ok"
assert_contains "r@ copies"          ": test 7 >r r@ r> + ; test ."     "14  ok"
assert_contains "nested calls" "$(printf ': my-inc 1+ ;\n: stash >r my-inc r> ;\n10 20 stash . .')" "20 11  ok"

# =========================================================================
section "Case Insensitivity"
# =========================================================================

assert_contains "uppercase DUP"      "5 DUP + ."           "10  ok"
assert_contains "mixed case Dup"     "5 Dup + ."           "10  ok"
assert_contains "define upper use lower" ": DOUBLE dup + ; 5 double ." "10  ok"

# =========================================================================
section "Number Parsing"
# =========================================================================

assert_result   "decimal"            "42 ."                "42  ok"
assert_contains "negative"           "-7 ."                "-7  ok"
assert_contains "hex"                ': test $FF . ; test' "255  ok"
assert_contains "hex lowercase"      ': test $ff . ; test' "255  ok"
assert_contains "binary"             "%1010 ."             "10  ok"
assert_contains "forced decimal"     "#99 ."               "99  ok"
assert_contains "negative hex"       ': test -$10 . ; test'  "-16  ok"
assert_contains "negative binary"    "-%1010 ."            "-10  ok"
assert_contains "zero"               "0 ."                 "0  ok"

# =========================================================================
section "Compile Mode Error Recovery"
# =========================================================================

assert_error  "unknown in def"     ": test badword ;"    "? badword"
assert_contains "recover after error" "$(printf ': test badword ;\n1 2 + .')" "3  ok"
assert_result "redefine after fail" "$(printf ': foo badword ;\n: foo 42 . ;\nfoo')" "42"

# =========================================================================
section "Error Handling"
# =========================================================================

assert_error  "unknown word"       "foobar"              "? foobar"
assert_error  "compile-only >r"    ">r"                  "compile only"

# tick of an undefined word errors instead of silently pushing 0 (which
# EXECUTE/CATCH would then jump through: segfault, found 2026-07-21 in the
# Exceptions lesson). Interpret mode keeps the stack; compile mode abandons
# the definition cleanly (no bogus "unresolved control flow" at ;).
assert_error  "tick of undefined word"  "' nosuchword execute"  "? nosuchword"
assert_contains "tick error keeps the stack" \
    "$(printf "1 2 3 ' nosuchword catch\ndepth . . . .")"  "3 3 2 1"
assert_result "tick error aborts definition cleanly" \
    "$(printf ": t ' missingword ;\n: t2 42 . ;\nt2")"  "42"

# =========================================================================
section "CATCH / THROW"
# =========================================================================

assert_contains "catch clean xt returns 0"  ": good 1 2 + ; ' good catch . ."  "0 3"
assert_contains "catch returns thrown code" \
    ": boom 111 222 5 throw 333 ; ' boom catch . depth ."  "5 0"
assert_contains "0 throw is a no-op"        "1 2 0 throw + ."  "3"
assert_error  "uncaught throw reports"    "77 throw"  "uncaught exception: 77"
assert_contains "session survives uncaught throw" \
    "$(printf '77 throw\n1 2 + .')"  "3  ok"
assert_contains "uncaught abort stays silent" \
    "$(printf '1 2 3 abort\n5 5 + . depth .')"  "10 0"
# The message ends its own line, so the throw code lands on the next one.
assert_result "catch intercepts abort\" as -2" \
    ": risky true abort\" boom\" ; ' risky catch ."  "$(printf 'boom\n-2')"
assert_contains "nested catch rethrows outward" \
    ": inner 7 throw ; : outer ['] inner catch 100 + throw ; ' outer catch ."  "107"
assert_contains "throw across evaluate restores source" \
    ": t s\" 5 throw\" evaluate 999 ; ' t catch . 123 ."  "5 123"
assert_result "outer catch survives error inside evaluate" \
    ": bad s\" nosuchword\" evaluate ; : run ['] bad catch drop 42 throw ; ' run catch ."  "42"

# throw out of an INCLUDED file: the load stops, the code reaches the catch,
# and the interpreter's file context is restored (the rest of the line runs).
# Depth ends at 2: the c-addr u the xt consumed are unspecified cells but
# still counted — CATCH restores the stack POINTER, not the contents.
ct_dir="$(mktemp -d)"
printf '111 9 throw 222\n' > "$ct_dir/thrower.fs"
assert_contains "throw across included restores context" \
    "s\" $ct_dir/thrower.fs\" ' included catch . 5 . depth ."  "9 5 2"
rm -rf "$ct_dir"

# =========================================================================
section "Comments"
# =========================================================================

assert_contains "paren comment"        "1 ( this is a comment ) 2 + ."  "3"
assert_contains "paren in definition"  ': double ( n -- n*2 ) dup + ; 5 double .'  "10"
assert_contains "paren no close"       "1 2 + ( no closing paren"       "ok"
assert_contains "backslash comment"    '1 2 + . \ this is ignored'      "3"
assert_contains "backslash in def"     ': inc 1+ ; \ simple increment
5 inc .'                                                               "6"

# =========================================================================
section "IF / ELSE / THEN"
# =========================================================================

assert_result "if true exec"       ": test 1 if 42 . then ; test"             "42"
assert_contains "if false skip"      ": test 0 if 42 . then ; test"             "ok"
assert_result "if else true"       ": test 1 if 42 else 99 then ; test ."     "42"
assert_result "if else false"      ": test 0 if 42 else 99 then ; test ."     "99"
assert_result "nested if"          ": test 1 if 1 if 42 . then then ; test"   "42"
assert_result "if with compare"    ": test 5 3 > if 42 else 0 then ; test ."  "42"
assert_result "if 0= true"        ": test 0 0= if 42 then ; test ."          "42"
assert_error  "if without then"  ": test if ;"                               "unresolved control flow: test"
assert_error  "begin without until" ": test begin ;"                         "unresolved control flow: test"
# :NONAME builds a hidden header with an EMPTY name, so there is nothing to
# name and the report falls back to the token the interpreter parsed.
assert_error  "noname without then" ":noname 1 if ;"                         "unresolved control flow: ;"
assert_error  "begin then mismatch" ": test begin then ;"                   "mismatched control flow: then"
assert_error  "if until mismatch"  ": test if until ;"                      "mismatched control flow: until"
# CASE arm bookkeeping. Before 2026-07-29 the CASE family pushed UNTAGGED
# values, so ENDOF could not tell its own pending OF-branch from a previous
# arm's exit branch: an extra ENDOF silently emitted WRONG CODE (arms ran each
# other's bodies), and closing a non-CASE construct with a CASE word handed
# patch_forward a tag value as an address and SEGFAULTED the process — fatal
# during a file load. Found in a large program under development.
assert_error  "extra endof"      ": bad case 0 of 11 endof 1 of 22 endof endof endcase ;" "mismatched control flow: endof"
assert_error  "of without endof" ": bad case 0 of 11 endof of endcase ;"    "mismatched control flow: endcase"
assert_error  "case missing endof" ": bad case 0 of 11 endcase ;"          "mismatched control flow: endcase"
assert_error  "if closed by endcase" ": bad if 1 endcase ;"                "mismatched control flow: endcase"
assert_error  "if closed by endof"   ": bad if 1 endof ;"                  "mismatched control flow: endof"
assert_error  "do closed by endcase" ": bad do 1 endcase ;"                "mismatched control flow: endcase"
assert_error  "begin closed by endcase" ": bad begin 1 endcase ;"          "mismatched control flow: endcase"
# an IF opened inside an arm and closed out of order — the likeliest typo
assert_error  "endof over an open if" ": bad case 1 of if 2 endof then endcase ;" "mismatched control flow: endof"
assert_error  "endcase without case"  ": bad endcase ;"                    "mismatched control flow: endcase"
assert_error  "extra endcase"    ": bad case 0 of 11 endof endcase endcase ;" "mismatched control flow: endcase"
# A closer with NOTHING open. Until 2026-08-11 these read the compile-time
# stack before checking it, so they walked off the top, hit the guard page, and
# the fault handler reported "stack underflow" -- naming the DATA stack for what
# is a compile error, and telling a beginner who typed `then` with no `if` to go
# look at their stack. Each closer is its own call site, so each is asserted;
# `while` in particular inlined the tag compare and had to be fixed separately.
assert_error  "then with nothing open"   ": q then ;"        "mismatched control flow: then"
assert_error  "else with nothing open"   ": q else ;"        "mismatched control flow: else"
assert_error  "until with nothing open"  ": q until ;"       "mismatched control flow: until"
assert_error  "repeat with nothing open" ": q repeat ;"      "mismatched control flow: repeat"
assert_error  "while with nothing open"  ": q while ;"       "mismatched control flow: while"
assert_error  "again with nothing open"  ": q again ;"       "mismatched control flow: again"
assert_error  "loop with nothing open"   ": q loop ;"        "mismatched control flow: loop"
assert_error  "+loop with nothing open"  ": q +loop ;"       "mismatched control flow: +loop"
assert_error  "endof with nothing open"  ": q endof ;"       "mismatched control flow: endof"
assert_error  "endcase with nothing open" ": q endcase ;"    "mismatched control flow: endcase"
# and none of them leaves the session wedged. Not implied by the message above:
# the definition-open guard printed correctly while stranding the half-built
# header as LATEST, which then refused every later definition.
# On its OWN line: a stray closer aborts the rest of the line it appears on,
# so a same-line definition never runs. This asks the question the name asks --
# is the SESSION still usable afterwards -- rather than whether one line is.
assert_result "define after a stray then" ": q then ;
: ok2 42 . ; ok2"                                            "42"
assert_result "define after a stray loop" ": q loop ;
: ok3 43 . ; ok3"                                            "43"
# Mid-FILE is where a wrong diagnosis costs the most, and it is a different
# report path: the loader prefixes file:line. Assert the LINE too -- the error
# is on line 2, and a report that always said line 1 would still contain the
# message. The file must also not take the session down with it.
# An UNBALANCED definition in a file: `: Say ... if ... ;` with the THEN left
# off. Until 2026-08-11 `;` printed "unresolved control flow" bare -- no file,
# no line, no name -- and then RETURNED, so the file kept loading against a word
# that never got defined. The only line number you got was from the first CALL
# to the missing word, 46 lines further on in the real case (typo on
# 167, reported at 213). Assert all three things that were wrong: the location,
# the name, and that the load stopped before the later definition.
cfu_dir="$(mktemp -d)"
printf ': fine 1 ;\n: say 1 if 2 ;\n: later 7 ;\n99 say\n' > "$cfu_dir/unbal.fs"
cfu_out=$(printf 's" %s/unbal.fs" included\nlater\n: after 45 . ;\nafter\nbye\n' "$cfu_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
rm -rf "$cfu_dir"
if [[ "$cfu_out" == *"unbal.fs:2: unresolved control flow: say"* \
      && "$cfu_out" == *"? later"* && "$cfu_out" == *"45"* \
      && "$cfu_out" != *"? say"* ]]; then
    printf "  ${GREEN}PASS${NC}  unbalanced definition in a file → file:line:name, load stops\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unbalanced definition in a file → file:line:name, load stops\n"
    printf "    Expected: 'unbal.fs:2: unresolved control flow: say', '? later', '45', no '? say'\n    Got: %q\n" "$cfu_out"; ((failed++))
fi

cfl_dir="$(mktemp -d)"
printf ': fine 1 ;\n: q then ;\n: later 7 ;\n' > "$cfl_dir/stray.fs"
cfl_out=$(printf 's" %s/stray.fs" included\n: after 44 . ;\nafter\nbye\n' "$cfl_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
rm -rf "$cfl_dir"
if [[ "$cfl_out" == *"stray.fs:2: mismatched control flow: then"* && "$cfl_out" == *"44"* ]]; then
    printf "  ${GREEN}PASS${NC}  stray closer in a file → file:line, session lives\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  stray closer in a file → file:line, session lives\n"
    printf "    Expected: 'stray.fs:2: mismatched control flow: then' and '44'\n    Got: %q\n" "$cfl_out"; ((failed++))
fi
# and the well-formed cases still compile and run, including nested both ways
assert_result "case nested in if" ": t if case 1 of 11 endof 99 endcase else 0 then ; 1 1 t ." "11"
assert_result "if nested in arm"  ": t case 1 of 5 3 > if 42 else 0 then endof 99 endcase ; 1 t ." "42"
assert_contains "while loop still runs" ": t begin dup while 1- repeat ; 3 t ." "0"
assert_contains "leave still runs"      ": t 10 0 do i . i 3 = if leave then loop ; t" "0 1 2 3"

assert_error  "if outside def"   "if"                                       "compile only"
assert_error  "then outside def" "then"                                     "compile only"
assert_error  "begin outside def" "begin"                                   "compile only"
# `;` is compile-only like its siblings above -- a stray one used to be
# accepted in silence, which swallowed a typo at the end of a REPL line.
assert_error  "semicolon outside def" ";"                                   "compile only"
# it names the offending word and ABORTS the line, like every other error.
# It used to report and keep parsing, so the rest of the line ran anyway --
# `['] dup 999 .` then executed `dup` on an empty stack and the underflow, not
# the real mistake, was what you saw. The stack is left as it was.
assert_contains "stray ; names the word"       "1 2 ; + ."         "compile only: ;"
assert_contains "stray ; aborts the line, stack untouched" "1 2 ; + .
.s"                                                         "<2> 1 2"
# and it is still perfectly good at the end of a definition
assert_contains "; still ends a definition"    ": sq dup * ; 5 sq ."          "25"
assert_result "; still ends a :noname"       ":noname 9 ; execute ."        "9"
# A word that postpones `;` ends the definition from between [ and ] too, where
# STATE is 0. With nothing open it still does nothing.
assert_result "a postponed ; ends a definition between [ and ]" \
': p; postpone ; ;
: a 42 [ p;
a . ." st=" state @ . : b 7 ; a b + .'                      "42 st=0 49"
assert_result "...a :noname, and one with locals and a loop" \
': p; postpone ; ;
:noname 9 [ p; execute .
: s {: n | t :} n 0 ?do i t + to t loop t [ p;
5 s . depth .'                                              "10 0"
assert_error "...but not with control flow still open" \
': p; postpone ; ;
: a if [ p;'                                                "unresolved control flow: a"
assert_result "...and with nothing open does nothing" \
': p; postpone ; ;
: a 1 ;  here p; here = . a .'                              "-1 1"
# The same rejection inside EVALUATE, which runs the same outer interpreter.
# UPDATED 2026-08-17 with the propagation fix: EVALUATE no longer swallows the
# report, so the error prints AND stops the caller. This assertion used to
# expect "42" -- the rest of the word running on -- which was true before the
# fix and false after it. It never noticed the change, because "42" is in its
# own input and the old substring match was satisfied by the echo alone. It is
# the reason the sweep that found it exists.
assert_result "a stray ; inside evaluate reports" \
              ": t s\" ; 999 .\" evaluate 42 . ; t"          "compile only: ;"
assert_absent "...and stops the word that asked" \
              ": t s\" ; 999 .\" evaluate 42 . ; t"                        "42"
# The wording is per-token state, and a nested EVALUATE runs a whole interpret
# loop inside ONE outer token -- so EVALUATE brackets it, like the source
# context. Without that, an error raised later in the SAME outer token inherits
# the inner string's wording. Reaching a wording-less error site at run time
# takes `execute` on a compile-only word, which skips the compile-only check and
# lands in cf_check_tag with a bogus tag.
#
# NOTE (2026-08-11): cf_check_tag now sets its OWN wording, so it is no longer
# wording-less and these two can no longer demonstrate the leak -- they assert
# the wording is right, not that bracketing works. A probe that still bites
# needs a site that inherits (`.Lsq_no_close` is one); see docs/TODO.md.
#
# NOTE (2026-08-16): the old probe here ran a second, wording-less error AFTER a
# failed nested evaluate in the same word. Propagation removed its premise --
# the failed evaluate now throws, so the word never reaches the second error.
# Replaced by the check below, which bites for a different reason: EVALUATE now
# REPORTS the inner error itself, so the wording it prints is directly
# observable. Printing after restoring the outer wording said "? if"; the
# correct answer is the one the top level gives for the identical mistake.
assert_contains "an error inside evaluate reports with its OWN wording" \
              "s\" 999 if\" evaluate"                       "compile only: if"
assert_contains "...the same wording the top level gives" \
              "999 if"                                      "compile only: if"

# --- EVALUATE propagates (2026-08-16) -----------------------------------
# An error inside EVALUATE used to be swallowed whole: no message, and the line
# carried on as though it had succeeded. The status was computed correctly all
# along -- it was dropped at .Lil_found_execute, the one site that could have
# read it -- so the fix is a THROW rather than a better return value.
# Each of these is a form the old bug took; the compiled one is the reason a
# status register could not have been the channel.
assert_contains "an error inside evaluate is reported at all" \
              's" nosuchword" evaluate'                     "? nosuchword"
assert_absent "...and the rest of the line does not run" \
              's" nosuchword" evaluate 7 .'                 "7"
assert_absent "...nor the rest of a COMPILED word's body" \
              ': q s" nosuchword" evaluate 42 . ;
q'                                                          "42"
assert_result "...and CATCH sees it, rather than being told all is well" \
              ': bad s" nosuchword" evaluate ;
'"'"' bad catch .'                                          "-260"
assert_result "a successful evaluate is untouched" \
              's" 2 3 +" evaluate .'                        "5"

# --- a failed load must stay RETRYABLE ------------------------------------
# Propagation's first version threw from the assembly, which skipped the Forth
# wrapper's bookkeeping: the file stayed on the loading stack, and every later
# attempt answered "is already loading — skipped". A typo could not be fixed
# and reloaded for the rest of the session — the edit-fix-reload cycle, broken
# silently. The wrapper now pops that stack, declines to record a failed load,
# and throws last of all.
# Counted, not substring-matched: the wrong behavior reports the error ONCE
# and then goes quiet, which a "does the message appear" test cannot see.
rtr_dir="$(mktemp -d)"
printf 'nosuchword\n'  > "$rtr_dir/broken.fs"
printf ': rtrok 1 ;\n'  > "$rtr_dir/clean.fs"
rtr_n=$(printf 'include %s/broken.fs\ninclude %s/broken.fs\ninclude %s/broken.fs\n' \
        "$rtr_dir" "$rtr_dir" "$rtr_dir" \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | grep -c "? nosuchword")
if [ "$rtr_n" = "3" ]; then
    printf "  ${GREEN}PASS${NC}  a failed include can be retried (3 attempts, 3 reports)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  failed include is not retryable\n    Expected 3 reports, got %s\n" "$rtr_n"; ((failed++))
fi
rtr_req=$(printf 'include %s/broken.fs\nrequire %s/broken.fs\n' "$rtr_dir" "$rtr_dir" \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | grep -c "? nosuchword")
if [ "$rtr_req" = "2" ]; then
    printf "  ${GREEN}PASS${NC}  require retries a file whose load failed\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  require skipped a file that never loaded\n    Expected 2 reports, got %s\n" "$rtr_req"; ((failed++))
fi
# A file can also end in a throw of its own, or in a stack fault that no CATCH
# sees. Each prints a running count, so an attempt that is skipped shows.
for rtr_end in 'true abort" boom"' '7 throw' 'drop drop drop'; do
    printf '1 rtr# +! ." try" rtr# @ .\n%s\n' "$rtr_end" > "$rtr_dir/ends.fs"
    rtr_out=$(printf 'variable rtr#  0 rtr# !\ninclude %s/ends.fs\ninclude %s/ends.fs\nrequire %s/ends.fs\n' \
            "$rtr_dir" "$rtr_dir" "$rtr_dir" \
            | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
    if [[ "$rtr_out" == *"try3"* ]]; then
        printf "  ${GREEN}PASS${NC}  a file that ends in '%s' can be retried\n" "$rtr_end"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  a file that ends in '%s' is not retryable\n    got %s\n" "$rtr_end" "$rtr_out"; ((failed++))
    fi
done
# Caught half way through another load: the outer file is still loading, and
# the inner one no longer is.
printf '7 throw\n' > "$rtr_dir/inner.fs"
cat > "$rtr_dir/outer.fs" <<EOF
: rtr-in  s" $rtr_dir/inner.fs" included ;
' rtr-in catch .  ' rtr-in catch .  (loading?) .
EOF
assert_result "a load caught inside another load can be retried there" \
              "include $rtr_dir/outer.fs"                   "7 7 -1"
assert_result "...and a caught load is over when nothing else is loading" \
              ": rtr-in s\" $rtr_dir/inner.fs\" included ;
' rtr-in catch .  (loading?) ."                             "7 0"
# ...but a CLEAN require is still load-once, which is the whole point of it.
assert_result "a clean require is still load-once" \
              "require $rtr_dir/clean.fs
require $rtr_dir/clean.fs
rtrok ."                                                    "1"
# The throw code -260 is written in THREE places: THROW_INTERP in each core.s,
# and (throw-interp) in core.fs. A failed EVALUATE raises the assembly one and a
# failed load raises the Forth one, so asserting both is what would catch the
# two drifting apart -- nothing else compares them.
assert_result "a failed load raises the same code a failed evaluate does" \
              ": bi s\" $rtr_dir/broken.fs\" included ;
' bi catch ."                                               "-260"
rm -rf "$rtr_dir"
# the same error with no evaluate in front, as the control
assert_contains "control-flow mismatch reports plainly" \
              ": plain 0 99 ' then execute ;
plain"                                                      "mismatched control flow: plain"
# and nesting still returns values correctly through two levels
assert_contains "evaluate nests two deep" \
              ": inner s\" 2 3 +\" evaluate ;
: outer s\" inner\" evaluate ;
outer ."                                                    "5"


# =========================================================================
section "BEGIN / UNTIL / AGAIN / WHILE / REPEAT"
# =========================================================================

assert_result "begin until"   ": test 5 begin 1- dup 0= until ; test ."      "0"
assert_contains "begin while repeat" \
    ": test 3 begin dup while 1- repeat ; test ."                             "0"
assert_contains "countdown" \
    ': countdown 3 begin dup 0 > while dup . 1- repeat drop ; countdown'      "3 2 1"
assert_contains "begin again (via while)" \
    ": test 5 begin dup while dup . 1- repeat drop ; test"                    "5 4 3 2 1"
# More than one `while` in a loop. `repeat` resolves the last; each one before it
# needs a `then`, or an `else ... then`, after the loop. The numbers printed
# say which way the loop was left.
assert_result "two whiles, else: both ways out" \
    ": t begin dup 2 > while dup 5 < while 1+ repeat 123 else 345 then . . ;
1 t 3 t 7 t"                                                    "345 1 123 5 123 7"
assert_result "two whiles, then: both ways out" \
    ": t 0 swap begin dup while dup 5 <> while 1- swap 1+ swap repeat 100 + then . . ;
3 t 8 t"                                                        "0 3 105 3"
assert_result "three whiles in one loop" \
    ": t begin 1+ dup 10 < while dup 7 <> while dup 4 <> while repeat 1 else 2 then else 3 then . . ;
0 t 4 t 7 t"                                                    "1 4 2 7 3 10"
assert_result "while closed by until: both ways out" \
    ": t begin dup while 1- dup 5 = until 1 else 2 then . . ;
9 t 3 t"                                                        "1 5 2 0"
assert_result "while closed by again" \
    ": t begin dup while dup . 1- again then . ; 3 t"           "3 2 1 0"
assert_result "two whiles inside if and else" \
    ": t if begin dup while dup 3 <> while 1- repeat 1 else 2 then else 9 then . . ;
5 1 t 2 1 t 6 0 t"                                              "1 3 2 0 9 6"
assert_result "two whiles inside a do loop" \
    ": t 4 0 do i begin dup while dup 2 <> while 1- repeat 7 else 8 then . . loop ; t" \
    "8 0 8 0 7 2 7 2"
assert_result "do loop, if and a one-while loop between two whiles" \
    ": t begin dup while 2 0 do i . loop dup 3 = if 33 . then dup 2 <> while
dup begin dup while 1- repeat drop 1- repeat 7 else 8 then . . ; 3 t"  "0 1 33 0 1 7 2"
assert_result "leave from a two-while loop in a do loop" \
    ": t 5 0 do i begin dup while dup 3 = if leave then dup 2 <> while 1- repeat then . loop 99 . ;
t ."                                                            "0 0 2 99 3"
assert_result "exit from a two-while loop" \
    ": t begin dup while dup 3 = if exit then dup 6 <> while 1- repeat 100 + then ;
5 t . 2 t . 8 t ."                                              "3 0 106"
# What must still be refused: every `while` resolved once, by a closer of its own.
assert_error  "two whiles, no then"      ": q begin 1 while 1 while repeat ;"  "unresolved control flow: q"
assert_error  "while until, no then"     ": q begin 1 while 1 until ;"         "unresolved control flow: q"
assert_error  "while, loop not closed"   ": q begin 1 while ;"                 "unresolved control flow: q"
assert_error  "one while, a then too many" ": q begin 1 while repeat then ;"   "mismatched control flow: then"
assert_error  "then before the loop is closed" ": q begin 1 while then ;"      "mismatched control flow: then"
assert_error  "else before the loop is closed" ": q begin 1 while else repeat ;" "mismatched control flow: else"
assert_error  "repeat with no while"     ": q begin repeat ;"                  "mismatched control flow: repeat"
assert_error  "if closed by repeat"      ": q if repeat ;"                     "mismatched control flow: repeat"
assert_error  "repeat does not take an if from outside" \
    ": q if begin repeat ;"                                    "mismatched control flow: repeat"
assert_error  "repeat does not take an earlier loop's while" \
    ": q begin 1 while 1 until begin repeat ;"                 "mismatched control flow: repeat"
assert_error  "while under an open if"   ": q begin if while ;"                "mismatched control flow: while"
assert_error  "until over an open if"    ": q begin 1 while if until ;"        "mismatched control flow: until"
assert_error  "do loop with a while"     ": q do 1 while loop ;"               "mismatched control flow: loop"
assert_error  "while closed by endcase"  ": q begin 1 while 1 until endcase ;" "mismatched control flow: endcase"
assert_result "define after a mismatched while" ": q begin 1 while then ;
: ok4 44 . ; ok4"                                              "44"

# =========================================================================
section "RECURSE"
# =========================================================================

assert_contains "factorial"    ": fact dup 1 > if dup 1- recurse * then ; 5 fact ."  "120"
assert_contains "factorial 6"  ": fact dup 1 > if dup 1- recurse * then ; 6 fact ."  "720"

# =========================================================================
section "DO / LOOP"
# =========================================================================

assert_contains "do loop i"         ": test 5 0 do i . loop ; test"                "0 1 2 3 4"
assert_contains "+loop"             ": test 10 0 do i . 2 +loop ; test"            "0 2 4 6 8"
assert_contains "+loop non-exact"  ": test 10 0 do i . 3 +loop ; test"            "0 3 6 9"
assert_contains "do skip equal"     ": test 0 0 do 42 . loop ; test"               "ok"
assert_contains "nested do j"       ": test 2 0 do 2 0 do j . i . 32 emit loop loop ; test"  "0 0"
assert_contains "do loop sum"       ": sum 0 5 0 do i + loop ; sum ."              "10"

# =========================================================================
section "LEAVE"
# =========================================================================

assert_contains "leave basic"        ": test 10 0 do i 5 = if leave then i . loop ; test"   "0 1 2 3 4"
assert_result "leave first iter"   ": test 10 0 do leave loop 99 . ; test"                "99"
assert_contains "leave nested inner" \
    ": test 3 0 do 5 0 do i 2 = if leave then i . loop 32 emit loop ; test"  "0 1  0 1  0 1"
assert_contains "leave nested outer" \
    ": test 3 0 do i 1 = if leave then 3 0 do i . loop 32 emit loop ; test"  "0 1 2"
assert_contains "leave +loop"        ": test 20 0 do i 10 > if leave then i . 3 +loop ; test"  "0 3 6 9"
assert_error  "leave outside do"  ": test leave ;"                                         "mismatched control flow: leave"
# A `leave` is pending until its loop ends, and 32 can be. `leaves 0 31` is the
# source for 32 of them, where the one numbered n is taken when both the loop
# index and `k` are n. The words add 1 for each pass, so what they answer says
# which pass each `leave` ended and that it went to the end of its own loop:
# with `k` running from 0 to 39 over 40 passes, 1 + 2 + ... + 32 and 8 * 40.
leaves() {  # leaves FIRST LAST, four to a line
    local i
    for ((i = $1; i <= $2; i++)); do
        printf 'i %d = k @ %d = and if leave then ' "$i" "$i"
        (( i % 4 == 3 )) && printf '\n'
    done
}
lv_run=': all  0  40 0 do  i k !  t +  loop . ; all'
assert_result "32 leaves in one loop, each taken" "variable k
: t 0 40 0 do 1+
$(leaves 0 31)loop ;
$lv_run"                                                        "848"
assert_error  "33 leaves in one loop" "variable k
: t 0 40 0 do 1+
$(leaves 0 32)loop ;"                                           "too many pending (limit 32): leave"
# LATEST is what it was before the refused one, and the next one compiles.
assert_result "define after a leave too many" "variable k  (latest@)
: t 0 40 0 do 1+
$(leaves 0 32)
(latest@) = .
: ok5 45 . ; ok5"                                               "-1  ok
45"
# The limit is on what is pending, so loops one after another do not add up...
assert_result "32 leaves in each of two loops" "variable k
: t 0 40 0 do 1+
$(leaves 0 31)loop 40 0 do 1+
$(leaves 0 31)loop ;
$lv_run"                                                        "1696"
# ...and loops inside one another do, until the inner one ends.
assert_result "nested loops, 16 and 16 and 16 leaves" "variable k
: t 0 40 0 do 1+
$(leaves 0 15)40 0 do 1+
$(leaves 16 31)loop
$(leaves 32 39)
$(leaves 0 7)loop ;
9 k ! t . 20 k ! t . 35 k ! t ."                                "370 880 1476"
assert_error  "nested loops, 20 and 13 leaves" "variable k
: t 0 40 0 do 1+
$(leaves 0 19)40 0 do 1+
$(leaves 0 12)loop loop ;"                                      "too many pending (limit 32): leave"

# =========================================================================
section "Loops: The Index In Registers"
# =========================================================================
# The index of the innermost loop that runs is in two registers, and `do` saves
# those of the loop around it (docs/Conditionals.md). So every way out of a loop
# has to put them back, in whichever word the loop around it is. Everything here
# prints between brackets, with a mark where a loop ended.
lp() { assert_result "$1" "$2"  "$3"; }
lp_p=': [[ ." [" ; : ]] ." ]" ; : | ." | " ;'

# --- i and j ---
lp "three loops deep, i and j in each" "$lp_p
: t 2 0 do 12 10 do i . j . 22 20 do i . j . loop i . j . loop i . loop ; [[ t ]]" \
    "[10 0 20 10 21 10 10 0 11 0 20 11 21 11 11 0 0 10 1 20 10 21 10 10 1 11 1 20 11 21 11 11 1 1 ]"
lp "j in a +loop, of a +loop" "$lp_p
: t 30 10 do 5 -5 do i j + . 5 +loop 10 +loop ; [[ t ]]"  "[5 10 15 20 ]"
lp "two loops one after the other in a loop" "$lp_p
: t 2 0 do 2 0 do i . j . loop | 2 0 ?do i . j . loop | i . loop ; [[ t ]]" \
    "[0 0 1 0 | 0 0 1 0 | 0 0 1 1 1 | 0 1 1 1 | 1 ]"
lp "an inner loop that is skipped" "$lp_p
: t 3 0 do i 0 ?do i . j . loop | i . 5 5 do 99 . loop loop ; [[ t ]]"  "[| 0 0 1 | 1 0 2 1 2 | 2 ]"
lp "a loop in a word that is called from a loop" "$lp_p
: in 2 0 do i . loop ; : mid 7 5 do in i . loop ; : t 3 1 do mid i . loop ; [[ t ]]" \
    "[0 1 5 0 1 6 1 0 1 5 0 1 6 2 ]"
lp "a word that is called as the last thing in a loop's word" "$lp_p
: in 2 0 do i . loop ; : mid 7 6 do i . loop in ; : t 3 1 do mid i . loop ; [[ t ]]"  "[6 0 1 1 6 0 1 2 ]"
lp "recursion, a loop at every level" "$lp_p
: t dup 0= if drop exit then 2 0 do i . dup 1- recurse i . loop drop ; [[ 2 t ]]" \
    "[0 0 0 1 1 0 1 0 0 1 1 1 ]"
lp "locals and loops" "$lp_p
: in {: a :} 2 0 do a i + . loop ; : t {: n | s :} n 0 do i n * in s i + to s 2 0 do s j + i + . loop loop s . ; [[ 3 t ]]" \
    "[0 1 0 1 3 4 2 3 6 7 5 6 3 ]"

# --- the ways out ---
lp "leave from an inner loop" "$lp_p
: t 3 0 do 9 0 do i 2 = if leave then i . j . loop | i . loop ; [[ t ]]" \
    "[0 0 1 0 | 0 0 1 1 1 | 1 0 2 1 2 | 2 ]"
lp "leave from each of two loops" "$lp_p
: t 9 0 do 9 0 do i 1 = if leave then i . loop i 1 = if leave then i . loop ; : u 4 3 do t i . loop ; [[ u ]]"  "[0 0 0 3 ]"
lp "leave from a +loop" "$lp_p
: t 2 0 do 90 0 do i 20 = if leave then i . 10 +loop i . loop ; [[ t ]]"  "[0 10 0 0 10 1 ]"
lp "unloop exit" "$lp_p
: in 9 0 do i 3 = if unloop exit then loop ; : t 3 0 do in i . loop ; [[ t ]]"  "[0 1 2 ]"
lp "unloop unloop exit" "$lp_p
: in 9 0 do 9 0 do i j + 3 = if i . unloop i . unloop i . exit then loop loop ; : t 7 5 do in loop ; [[ t ]]" \
    "[3 0 5 3 0 6 ]"

# --- where a loop ends ---
lp "+loop: up, onto the limit and past it" "$lp_p
: t do i . dup +loop drop ; [[ 5 20 0 t | 5 18 0 t | 7 1 0 t ]]"  "[0 5 10 15 | 0 5 10 15 | 0 ]"
# Going down, the limit itself is a pass, and the end is between it and the one below.
lp "+loop: down, onto the limit and past it" "$lp_p
: t do i . dup +loop drop ; [[ -5 0 20 t | -5 2 20 t | -1 0 2 t | -7 0 1 t ]]" \
    "[20 15 10 5 0 | 20 15 10 5 | 2 1 0 | 1 ]"
lp "+loop: a step that changes sign on the way" "$lp_p
: t 6 0 do i . i 3 = if 100 . -2 else i 1 = if 2 else 1 then then dup 0< if drop 9 then +loop ; [[ t ]]"  "[0 1 3 100 ]"
lp "+loop: a step of zero goes round again" "$lp_p
variable n : t 0 n ! 3 0 do i . n @ 2 = if 3 else 1 n +! 0 then +loop ; [[ t ]]"  "[0 0 0 ]"
lp "+loop: down from under the limit" "$lp_p
variable n : t 0 n ! do 1 n +! i . n @ 4 = if leave then -1 +loop ; [[ 5 2 t ]]"  "[2 1 0 -1 ]"
lp_m='$7fffffffffffffff constant hi  $8000000000000000 constant lo'
lp "loops at the ends of the numbers" "$lp_p $lp_m
: t do i . loop ; [[ hi hi 2 - t | lo 2 + lo t | lo hi 1- t ]]" \
    "[9223372036854775805 9223372036854775806 | -9223372036854775808 -9223372036854775807 | 9223372036854775806 9223372036854775807 ]"
lp "+loop at the ends of the numbers" "$lp_p $lp_m
: t do i . dup +loop drop ; [[ 4 hi hi 6 - t | -4 lo lo 6 + t | 4 lo hi 6 - t | hi hi 0 t | lo 0 0 1- t ]]" \
    "[9223372036854775801 9223372036854775805 | -9223372036854775802 -9223372036854775806 | 9223372036854775801 9223372036854775805 | 0 | -1 9223372036854775807 ]"
lp "from the smallest number to the largest, in four steps" "$lp_p $lp_m
: t hi lo do i . \$4000000000000000 +loop ; [[ t ]]" \
    "[-9223372036854775808 -4611686018427387904 0 4611686018427387904 ]"
# With the index above the limit `loop` goes up all the way round, so leave it.
lp "an index above the limit" "$lp_p
: t 0 5 do i . i 7 = if leave then loop ; [[ t ]]"  "[5 6 7 ]"
lp "a skipped loop takes both numbers" "$lp_p
: t 7 5 5 do 1 loop 6 6 ?do 1 loop 4 4 do 1 1 +loop ; [[ t . depth . ]]"  "[7 0 ]"

# --- catch and throw ---
# What a throw leaves behind did not put the registers back: catch does.
lp "a throw out of a loop, caught in a loop" "$lp_p
: in 50 40 do i 43 = if 7 throw then loop ; : t 3 0 do 12 10 do ['] in catch . i . j . loop loop ; [[ t ]]" \
    "[7 10 0 7 11 0 7 10 1 7 11 1 7 10 2 7 11 2 ]"
lp "a throw out of two loops and two words" "$lp_p
: in 50 40 do 9 3 do i j + 45 = if 8 throw then loop loop ; : mid 60 50 do in loop ;
: t 2 0 do ['] mid catch . i . loop ; [[ t ]]"  "[8 0 8 1 ]"
lp "a catch in a loop in a catch in a loop" "$lp_p
: a 9 8 do 5 throw loop ; : b 4 2 do ['] a catch . i . i 3 = if 6 throw then loop ; : t 2 0 do ['] b catch . i . loop ; [[ t ]]" \
    "[5 2 5 3 6 0 5 2 5 3 6 1 ]"
lp "nothing thrown, in a loop" "$lp_p
: in 5 0 do loop ; : t 2 0 do ['] in catch . i . loop ; [[ t ]]"  "[0 0 0 1 ]"
lp "abort and abort\" in a loop, caught in one" "$lp_p
: a 5 0 do i 2 = if abort then loop ; : b 5 0 do i 2 = abort\" \" loop ;
: t 2 0 do ['] a catch . ['] b catch . i . loop ; [[ t ]]"  "-2 1 ]"
lp "an error in evaluate in a loop, caught in one" "$lp_p
: in 9 5 do s\" nosuchword\" evaluate loop ; : t 2 0 do 4 3 do ['] in catch . i . j . loop loop ; [[ t ]]"  "-260 3 1 ]"
lp "a throw through evaluate, out of a loop" "$lp_p
: x 5 0 do 9 throw loop ; : in 9 5 do s\" x\" evaluate loop ; : t 2 0 do ['] in catch . i . loop ; [[ t ]]"  "[9 0 9 1 ]"
lp_dir="$(mktemp -d)"
printf ': lpx 5 0 do 9 throw loop ;\nlpx\n' > "$lp_dir/throws.fs"
printf 'nosuchword\n' > "$lp_dir/bad.fs"
lp "a throw through included, out of a loop" "$lp_p
: in 9 5 do s\" $lp_dir/throws.fs\" included loop ; : t 2 0 do ['] in catch . i . loop ; t ]]"  "9 1 ]"
lp "an error in a file that is included in a loop" "$lp_p
: in 9 5 do s\" $lp_dir/bad.fs\" included loop ; : t 2 0 do ['] in catch . i . loop ; t ]]"  "-260 1 ]"
rm -rf "$lp_dir"
lp "a loop after an error that went to the prompt" "$lp_p
: in 9 5 do 1 throw loop ; : t 3 0 do i . loop ; in
[[ t ]]"  "[0 1 2 ]"
lp "a loop after a stack underflow in a loop" "$lp_p
: in 9 5 do drop loop ; : t 3 0 do i . loop ; in
[[ t ]]"  "[0 1 2 ]"

# --- what the return stack holds ---
lp "i after >r in a loop is the index" "$lp_p
: t 3 0 do 77 >r i . r> drop loop ; [[ t ]]"  "[0 1 2 ]"
lp "r@ after >r in a loop is what >r put there" "$lp_p
: t 3 0 do i 70 + >r r@ . i . r> drop loop ; [[ t ]]"  "[70 0 71 1 72 2 ]"
# In the loop on its own r@ gives a number that `do` saved. It is the outer loop's,
# and not the index: in ten passes it is the same.
lp "r@ in a loop is not the index" "$lp_p
: t 0 r@ drop 10 0 do r@ i = if 1+ then loop 2 < ; [[ t . ]]"  "[-1 ]"

# --- a loop of its own in each thread ---
# The worker counts its own loops while this thread counts its own. Both start before
# either ends, and a register of one that got into the other would be a wrong sum.
lp_thr=$(printf '%s\n' 'require threads.fs
variable go1  variable wsum  variable msum
: sums ( addr -- )  1000 0 do 40 0 do i j + over +! loop loop drop ;
: work  1 go1 !  300 0 do wsum sums loop ;
: main  begin go1 @ until  300 0 do msum sums loop ;
: t  2 0 do 0 go1 ! 0 wsum ! 0 msum ! ['\''] work thread drop main join 2drop
     wsum @ . msum @ . i . loop ;
t' | BASICFORTH_PATH="$FORTH_LIB" timeout 60 $FORTH 2>&1 | sed '/^> /d')
hw_check "a loop in a worker while this thread loops"  "$lp_thr"  "6228000000 6228000000 0 6228000000 6228000000 1"

# --- what every word has to keep ---
# Each word on the list runs in the inner of two loops, and `i` and `j` have to be the
# same after it.
lp_dir="$(mktemp -d)"
lp_forth="${FORTH/.\//$PWD/}"          # absolutize: it runs in $lp_dir
lp_out=$(cd "$lp_dir" && BASICFORTH_PATH="$FORTH_LIB" timeout 60 $lp_forth \
    < "$REPO_ROOT/tests/loop_words.fs" 2>&1 | grep -aE '^LOST|^[0-9]+ phrases' | tail -n 5)
rm -rf "$lp_dir"
hw_check "the words that are called in a loop leave its index alone"  "$lp_out"  "99 phrases, 0 lost"
# The same asked of the machine code of every routine, on every way out of it.
lp_out=$(python3 "$REPO_ROOT/tests/check_kept_registers.py" "${FORTH##* }" 2>&1); lp_status=$?
if [ $lp_status = 3 ]; then
    printf "  ${YELLOW}SKIP${NC}  the registers that every routine keeps (no objdump for it)\n"
else
    hw_check "every routine leaves the registers of a loop as they were"  "$lp_status $lp_out"  ", 0 lose one"
fi

# =========================================================================
section "Defining Words"
# =========================================================================

assert_result "constant"           "42 constant answer answer ."              "42"
assert_contains "constant arith"     "42 constant x x x + ."                   "84"
assert_result "create allot"       "create buf 100 allot 42 buf ! buf @ ."   "42"
assert_contains "here"               "here 0 <> ."                             "-1"
assert_contains "comma"              "here 42 , here swap - ."                 "8"
# S, lays down bytes only: no count, no align. Length = here after - here before.
# Built inside a definition because s" is compile-only here.
assert_result "s, round-trips through type" ': mk here s" abc" s, nl, s" de" s, here over - ; mk type'  "abc
de"
assert_result "s, length"          ': mk here s" abc" s, nl, s" de" s, here swap - ; mk .'   "6"
assert_result "nl, is a 10"        ': mk here s" abc" s, nl, ; mk 3 + c@ .'                  "10"
assert_result "variable"           "variable x 99 x ! x @ ."                "99"
assert_contains "two variables"      "variable a variable b 10 a ! 20 b ! a @ b @ + ."  "30"
assert_result "variable starts 0"  "variable z0 z0 @ ."                      "0"
# A fresh dictionary is zeros anyway, so the case that bites is a rollback:
# marker/reload replay the definition over space something else has since
# used. `create 1 cells allot` handed back those stale bytes.
assert_contains "variable 0 after rollback" \
    "marker -m variable zr 7 zr ! : pad7 here 64 allot 64 7 fill ; pad7 -m variable zr zr @ ." "0"

# =========================================================================
section "DOES>"
# =========================================================================

assert_result "does> constant"    ": myconst create , does> @ ; 42 myconst answer answer ."  "42"
assert_contains "does> two uses"    ": myconst create , does> @ ; 10 myconst x 20 myconst y x y + ."  "30"
assert_result "does> array"       ": arr create cells allot does> swap cells + ; 3 arr a 99 0 a ! 0 a @ ."  "99"

# =========================================================================
section "MARKER"
# =========================================================================
# Define a marker, define words after it, use them, then run the marker.
assert_contains "MARKER define+use+forget" \
    "marker -w  : mfoo 111 ;  : mbar 222 ;  mfoo . mbar .  -w"  "111 222"
# Running the marker rewinds HERE to exactly its pre-marker value (space reclaimed).
assert_contains "MARKER reclaims HERE" \
    "here marker -w  : mfoo 1 ;  : mbar 2 ;  -w  here = ."  "-1"
# After the marker runs, the words it covered are gone (referencing one errors).
assert_error "MARKER forgets its words" \
    "marker -w  : mzap 7 ;  -w  mzap"  "mzap"
# The reclaimed space is reusable: a fresh definition after the marker works.
assert_result "MARKER space is reusable" \
    "marker -w  : mfoo 1 ;  -w  : mfoo 999 ;  mfoo ."  "999"
# Nested markers: the outer marker forgets the inner one too.
assert_error "MARKER nested (outer forgets inner)" \
    "marker -a  : x1 1 ;  marker -b  : x2 2 ;  -a  -b"  "-b"

# =========================================================================
section ".module (list your module's words)"
# =========================================================================
# A fresh module has defined nothing on top of core.fs.
assert_contains ".module reports an empty module" \
    ".module"  "empty module"
# Defining one word: the count is 1 (proves the ~330 core words are excluded —
# if they leaked in the count would be hundreds), and the name is listed.
assert_contains ".module counts only your words" \
    ": zonk ;  .module"  "1 word in this module"
assert_result ".module lists your word's name" \
    ": zonk ;  .module"  "zonk"
# Words of every kind count, newest-first (matching WORDS' chain order).
assert_contains ".module lists newest-first" \
    ": a1 ;  : b2 ;  : c3 ;  .module"  "c3 b2 a1"
assert_contains ".module counts a mix of word kinds" \
    "7 constant k  variable v  defer d  : w ;  .module"  "4 words in this module"
# NEW clears the module back to a clean slate.
assert_contains "new clears the module" \
    ": gone 1 ;  new  .module"  "empty module"
# Yours are the words you typed and the module's own file; a library's are
# counted by file. The sentinel require leaves, (inc:...), is in neither number.
mw_dir=$(mktemp -d); mkdir "$mw_dir/sub" "$mw_dir/lib"
printf ': mw-b1 ; : mw-b2 ;\n'                  > "$mw_dir/lib/mwlow.fs"
printf 'require mwlow.fs\n: mw-a1 ;\n'          > "$mw_dir/lib/mwlib.fs"
printf 'require lib/mwlib.fs\n: mw-own ;\n'     > "$mw_dir/mw.fs"
mw_run() {  # <session 0|1> <dir> <input> [file]: everything but the echoed lines
    local sess=$1 dir=$2 input=$3 here=$PWD; shift 3
    ( cd "$dir"; [ "$sess" = 1 ] && export BASICFORTH_SESSION=1
      printf "$input" | BASICFORTH_PATH="$FORTH_LIB:$mw_dir" timeout 10 ${FORTH/.\//$here/} "$@" 2>&1 ) \
        | grep -v '^>' | sed 's/ *$//' | grep -v '^ ok$\|^$\|^Goodbye'
}
mw_check() {  # <name> <expected> <got>
    if [ "$3" = "$2" ]; then printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else printf "  ${RED}FAIL${NC}  %s\n    Expected: %s\n    Got:      %s\n" "$1" "$2" "$3"; ((failed++)); fi
}
mw_own=$'2 words in this module (newest first):\nmw-new mw-own\nand 3 from mwlib.fs, mwlow.fs'
for s in 0 1; do
    mw_check ".module lists yours, counts the libraries' (session $s)" "$mw_own" \
        "$(mw_run $s "$mw_dir" ': mw-new ;\n.module\nbye\n' mw.fs)"
done
mw_check ".module knows a startup file found on BASICFORTH_PATH" "$mw_own" \
    "$(mw_run 1 "$mw_dir/sub" ': mw-new ;\n.module\nbye\n' mw.fs)"
mw_check ".module knows the file LOAD opened" "$mw_own" \
    "$(mw_run 1 "$mw_dir" 'load mw.fs\n: mw-new ;\n.module\nbye\n')"
mw_check ".module after a save under another name, then a reload" \
    "saved to $(cd "$mw_dir" && pwd -P)/mw2.fs"$'\n'"$mw_own"$'\n'"$mw_own" \
    "$(mw_run 1 "$mw_dir" ': mw-new ;\nsave mw2.fs\n.module\nreload\n.module\nbye\n' mw.fs)"
mw_check ".module with a library and nothing of your own" \
    $'(empty module — no words defined yet)\nand 3 from mwlib.fs, mwlow.fs' \
    "$(mw_run 1 "$mw_dir" 'require lib/mwlib.fs\n.module\nbye\n')"
for s in 0 1; do
    mw_check ".module does not take a library for a missing startup file (session $s)" \
        $'(empty module — no words defined yet)\nand 2 from mwlow.fs' \
        "$(mw_run $s "$mw_dir" 'require lib/mwlow.fs\n.module\nbye\n' mw-none.fs)"
    mw_check ".module after NEW: the startup file, required, is a library (session $s)" \
        $'(empty module — no words defined yet)\nand 4 from mw.fs, mwlib.fs, mwlow.fs' \
        "$(mw_run $s "$mw_dir" 'new\nrequire mw.fs\n.module\nbye\n' mw.fs)"
done
rm -rf "$mw_dir"

# =========================================================================
section "CHAR robustness"
# =========================================================================
# char is a parse-time word; misusing it inside a definition (should be [char])
# left it parsing nothing at run time and dereferencing parse-word's NULL c-addr
# → segfault. It must no longer crash; the REPL must survive the next line.
char_safe=$(printf ': star char * emit ;\nstar\n4242 . bye\n' | timeout 5 $FORTH 2>&1)
if [[ "$char_safe" == *"4242"* ]]; then
    printf "  ${GREEN}PASS${NC}  char with no word does not segfault (REPL survives)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  char with no word crashed the REPL\n    Expected 4242\n    Got: %q\n" "$char_safe"; ((failed++))
fi
assert_result "[char] still compiles a char literal" ': star [char] * emit ; star'  "*"
assert_contains "char still works at interpret level"  'char * .'                      "42"
# [char] with no word at the very end of a page-sized included file: the byte
# after the mmap is an unmapped page, so dereferencing parse-word's (now NULL)
# c-addr would fault. [char] must check the length and not dereference.
pb_dir="$(mktemp -d)"
{ printf ': foo '; printf '%4084s' ''; printf '[char]'; } > "$pb_dir/page.fs"  # exactly 4096 bytes
pb_forth="${FORTH/.\//$PWD/}"
pb_out=$( cd "$pb_dir" && printf 'include page.fs\n4242 . bye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $pb_forth 2>&1 )
rm -rf "$pb_dir"
if [[ "$pb_out" == *"4242"* ]]; then
    printf "  ${GREEN}PASS${NC}  [char] at end of a page-sized file does not fault\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  [char] at a page boundary faulted\n    Expected 4242\n    Got: %q\n" "$pb_out"; ((failed++))
fi

# =========================================================================
section "String Words"
# =========================================================================

assert_result "type"              ': test s" Hello" type ; test'                "Hello"
assert_contains "s-quote"           ': test s" AB" s" CD" type type ; test'       "CDAB"
assert_result "dot-quote"         ': test ." Hello World!" ; test'              "Hello World!"
assert_contains "dot-quote multi"   ': test ." A" ." B" ; test'                   "AB"
assert_result   "dot-paren"         '.( Hello World!)'                           "Hello World!"
# .( must not leak the parsed text onto the stack (regression: it used to push
# one cell per character). depth 0 = . prints -1 only when the stack is clean.
assert_contains "dot-paren clean stack" '.( hi) depth 0 = .'                     "-1"
assert_error  "s-quote no close" ': test s" no closing quote ;'                "unterminated string"
assert_error  "dot-quote no close" ': test ." no closing quote ;'              "unterminated string"

# Interpreted (STATE-smart) S" and ." — outside a definition S" returns the
# string in one of two alternating transient buffers; ." types immediately.
# Expected strings are chosen so they can't match the echoed input line.
assert_contains "s-quote interpreted"     's" hel" s" lo" type type'              "lohel"
assert_contains "s-quote buffer cycle"    's" one" s" two" s" three" type type'   "threetwo"
assert_contains "dot-quote interpreted"   '." AB" ." CD"'                         "ABCD"
assert_contains "s-quote interp leading space" 's"  pad" type ." |"'              " pad|"
assert_contains "s-quote empty interp"    's" " swap drop . ." <>"'               "0 <>"
assert_error  "s-quote interp too long" 'create ebuf 320 allot ebuf 320 char x fill char s ebuf c! char " ebuf 1+ c! 32 ebuf 2 + c! char " ebuf 310 + c! ebuf 311 evaluate' "interpreted string too long"

# =========================================================================
section "PICK"
# =========================================================================

assert_result "0 pick"            "1 2 3 0 pick ."                              "3"
assert_result "2 pick"            "1 2 3 2 pick ."                              "1"

# =========================================================================
section "core.fs Words"
# =========================================================================

assert_contains "CR defined"           "1 2 + ."                        "3"
assert_result "SPACE defined"        ": test space 42 . ; test"       "42"
assert_contains "BL defined"           "bl ."                           "32"
assert_contains "TRUE"                 "true ."                         "-1"
assert_contains "FALSE"                "false ."                        "0"
assert_contains "MOD"                  "17 5 mod ."                     "2"
assert_contains "/"                    "20 4 / ."                       "5"
assert_contains "CELL+"               "0 cell+ ."                      "8"
assert_contains "CELLS"               "3 cells ."                      "24"
assert_result "cell is the size of a cell"      'cell . cell 1 cells = . ." end"'   "8 -1 end"
assert_result "cell as the step of +loop"       'create a3 11 , 22 , 33 ,
: t 0 a3 3 cells bounds do i @ + cell +loop ; t . ." end"'                    "66 end"
assert_result "see cell shows a constant"       'see cell'                      "8 constant CELL"
assert_contains "<>"                   "3 4 <> ."                       "-1"
assert_contains "<> false"             "5 5 <> ."                       "0"
assert_contains "0<>"                  "42 0<> ."                       "-1"
assert_result "0<> false"            "0 0<> ."                        "0"
assert_contains "2OVER"                "1 2 3 4 2over . . . . . ."     "2 1 4 3 2 1"
assert_contains "2SWAP"                "1 2 3 4 2swap . . . ."         "2 1 4 3"
assert_contains "*/"                   "3 7 2 */ ."                     "10"
assert_contains "SPACES"               ": test 3 spaces 42 . ; test"   "   42"
assert_contains "COUNT"                "create s 5 c, 72 c, 101 c, 108 c, 108 c, 111 c, s count type"  "Hello"

# =========================================================================
section "Graphics (software 2D surface)"
# =========================================================================
# graphics.fs is loaded on demand (not auto-loaded), so include it by absolute
# path. Drawing is verified by reading the pixel buffer back — no display needed.
# A 4x3 surface, stride 16 bytes; pixel (1,2) is at offset 2*16+1*4 = 36.
GR="$FORTH_LIB/graphics.fs"
assert_contains "gr pixel plots 32bpp"  "include $GR  48 allocate drop value gb  : g gb 4 3 16 set-surface 0 clear red 1 2 pixel gb 36 + l@ . ; g"  "16711680"
assert_contains "gr fill-rect"          "include $GR  48 allocate drop value gb  : g gb 4 3 16 set-surface 0 clear green 0 0 2 1 fill-rect gb 4 + l@ . ; g"  "65280"
assert_contains "gr clear fills"        "include $GR  48 allocate drop value gb  : g gb 4 3 16 set-surface blue clear gb 20 + l@ . ; g"  "255"
assert_contains "gr out-of-bounds noop" "include $GR  48 allocate drop value gb  : g gb 4 3 16 set-surface white 99 99 pixel depth . ; g"  "0"

# Shapes and sprites on an 8x6 surface (stride 32). Helper p prints the pixel
# at (x,y). Sprite sp is a 2x2 packed 32bpp block holding 1 2 / 3 4. The setup
# is multi-line: the input line buffer is 256 bytes and $GR is a long path.
GRP="include $GR
192 allocate drop value gb
: p 32 * swap 4 * + gb + l@ . ;
: s gb 8 6 32 set-surface 0 clear ;"
SPR="16 allocate drop value sp  1 sp l!  2 sp 4 + l!  3 sp 8 + l!  4 sp 12 + l!"
GRP="$GRP
$SPR"
assert_contains "gr line horizontal"     "$GRP
: g s red 1 1 5 1 line 3 1 p 6 1 p ; g"            "16711680 0"
assert_contains "gr line vertical"       "$GRP
: g s red 2 0 2 4 line 2 3 p 2 5 p ; g"            "16711680 0"
assert_contains "gr line diagonal"       "$GRP
: g s red 0 0 5 5 line 3 3 p 3 2 p ; g"            "16711680 0"
assert_contains "gr line clips quietly"  "$GRP
: g s red -5 -5 20 20 line 2 2 p depth . ; g"      "16711680 0"
assert_contains "gr rect outline hollow" "$GRP
: g s green 1 1 4 3 rect 1 1 p 4 3 p 2 2 p ; g"    "65280 65280 0"
assert_contains "gr circle rim, hollow"  "$GRP
: g s blue 4 3 2 circle 6 3 p 4 1 p 4 3 p ; g"     "255 255 0"
assert_contains "gr fill-circle"         "$GRP
: g s blue 4 3 2 fill-circle 4 3 p 0 0 p ; g"      "255 0"
assert_contains "gr blit"                "$GRP
: g s sp 1 1 2 2 blit 1 1 p 2 2 p 0 0 p ; g"       "1 4 0"
assert_contains "gr blit clip: src shifts" "$GRP
: g s sp -1 0 2 2 blit 0 0 p 0 1 p 1 0 p ; g"      "2 4 0"
assert_contains "gr blit-key transparent" "$GRP
: g 7 sp l! 9 sp 4 + l! gb 8 6 32 set-surface 5 clear 7 sp 0 0 2 2 blit-key 0 0 p 1 0 p ; g" "5 9"
assert_contains "gr grab/blit round-trip" "$GRP
: g s red 2 2 pixel sp 2 2 2 2 grab 0 clear sp 2 2 2 2 blit 2 2 p 3 3 p depth . ; g" "16711680 0 0"

# l, — packs 32-bit pixels, unlike , which would leave a 4-byte gap between
# them. A create-table built with l, must blit as a sprite (the Sprites
# lesson types art in this way), and the dictionary must survive being left
# 4-byte rather than cell aligned: the colon definition after it has to run.
assert_contains "gr l, packs 32-bit pixels" "$GRP
create art 11 l, 22 l, 33 l, 44 l,
: g art l@ . art 4 + l@ . art 12 + l@ . ; g"        "11 22 44"
assert_contains "gr l, table blits as a sprite" "$GRP
create art2 11 l, 22 l, 33 l, 44 l,
: g s art2 1 1 2 2 blit 1 1 p 2 1 p 2 2 p ; g"      "11 22 44"
assert_contains "gr l, blit-key on a typed table" "$GRP
create art3 11 l, 22 l, 33 l, 44 l,
: g s 22 art3 0 0 2 2 blit-key 0 0 p 1 0 p 1 1 p ; g"  "11 0 44"
# stamp — 1-bit sprites drawn in a color supplied at draw time. The bit
# order is the thing most likely to be wrong, so the asymmetric pattern
# %10000000 pins that column 0 is the HIGH bit (a mirrored implementation
# would light column 7 instead). 0-bits must leave the background alone.
assert_contains "gr stamp bit order is MSB-first" "$GRP
create bs %10000000 c, %00000001 c,
: g s red bs 0 0 8 2 stamp  0 0 p 7 0 p 7 1 p 0 1 p ; g"   "16711680 0 16711680 0"
assert_contains "gr stamp 0-bits are transparent" "$GRP
create bs2 %10100000 c,
: g s blue 0 0 8 1 fill-rect  red bs2 0 0 8 1 stamp
  0 0 p 1 0 p 2 0 p ; g"                                   "16711680 255 16711680"
assert_contains "gr stamp color is per-call" "$GRP
create bs3 %11000000 c,
: g s red bs3 0 0 2 1 stamp  green bs3 0 1 2 1 stamp  0 0 p 0 1 p ; g" \
    "16711680 65280"
# Width not a multiple of 8: stride is ceil(w/8), and the spare bits in the
# last byte (columns 12..15 here) must NOT be drawn. The surface is only 8
# wide, so shift the sprite left by 8 to bring its SECOND byte on-screen:
# sprite columns 8..11 land at x=0..3, and if the loop overran w they would
# also paint x=4..7.
assert_contains "gr stamp stride ceil(w/8), spare bits ignored" "$GRP
create bs4 %00000000 c, %11111111 c,
: g s red bs4 -8 0 12 1 stamp  0 0 p 3 0 p 4 0 p ; g"      "16711680 16711680 0"
assert_contains "gr stamp clips off every edge" "$GRP
create bs5 %11111111 c,
: g s red bs5 -4 0 8 1 stamp  0 0 p
  red bs5 99 99 8 1 stamp  red bs5 0 0 0 1 stamp  depth . ; g"  "16711680 0"
# row, — bitmap art from strings. The point is that it is not a second
# format: it must compile byte-for-byte what the % binary rows would.
assert_contains "gr row, matches the binary form byte for byte" "$GRP
: b-art %00111100 c, %01111110 c, ;
create bart b-art
: s-art s\" ..####..\" row,  s\" .######.\" row, ;
create sart s-art
: g bart c@ sart c@ =  bart 1+ c@ sart 1+ c@ =  and . ; g"      "-1"
# '.', space and '0' are clear; '#', '*', '1', 'X' all draw.
assert_contains "gr row, off chars are . space 0" "$GRP
: m-art s\" .#  0*1X\" row, ;
create mart m-art
: g mart c@ . ; g"                                              "71"
# A row of u chars compiles ceil(u/8) bytes, partial byte left-aligned.
assert_contains "gr row, pads a partial byte left" "$GRP
: p-art s\" ###\" row, ;
create part p-art
: g part c@ . ; g"                                              "224"
assert_contains "gr row, 12 wide is two bytes" "$GRP
: t-art s\" ############\" row, ;
create tart t-art
: g tart c@ . tart 1+ c@ . ; g"                                 "255 240"
# row,-built art must stamp identically to the same art in binary.
assert_contains "gr row, art stamps correctly" "$GRP
: a-art s\" #.#\" row, ;
create aart a-art
: g s red aart 0 0 3 1 stamp  0 0 p 1 0 p 2 0 p ; g"   "16711680 0 16711680"
assert_contains "gr odd l, count leaves dict usable" "$GRP
create odd 1 l, 2 l, 3 l,
: after 4242 ;
: g odd 8 + l@ . after . ; g"                       "3 4242"
# stamp-scale — each set bit becomes a scale x scale block. The diagonal
# sprite (col0,row0 and col1,row1 set) at 2x lights the two 2x2 blocks on the
# main diagonal (0,0)/(3,3) and leaves the off-diagonal cells transparent.
assert_contains "gr stamp-scale magnifies each set bit" "$GRP
create ds %10000000 c, %01000000 c,
: g s red ds 0 0 2 2 2 stamp-scale
  0 0 p 1 1 p 2 2 p 3 3 p  2 0 p 0 2 p ; g" \
    "16711680 16711680 16711680 16711680 0 0"
# scale 1 is exactly stamp (the fast pixel path): a 1-wide sprite lights only
# column 0, never a magnified column 1.
assert_contains "gr stamp-scale at 1x does not magnify" "$GRP
create d1 %10000000 c,
: g s red d1 0 0 1 1 1 stamp-scale  0 0 p 1 0 p ; g"   "16711680 0"
# a big magnification hanging off any edge clips like stamp -- no crash, clean
assert_result "gr stamp-scale clips off-screen" "$GRP
create d2 %10000000 c,
: g s red d2 99 99 1 1 3 stamp-scale
  red d2 -2 -2 1 1 3 stamp-scale  depth . ; g"         "0"

# =========================================================================
section "Fonts (text on a surface)"
# =========================================================================
# font-terminus-8x16.fs is loaded on demand; it `require`s fontcore.fs (the
# engine), which `require`s graphics.fs, all resolved through BASICFORTH_PATH,
# and the data file selects itself. Rendering is verified by reading pixels
# back -- no display.
# Probe glyph is $DB (full block, all 128 bits set), so it fills its whole 8x16
# cell in the draw color -- lets us assert exact pixels without depending on
# any letter's shape. Space (32) is all-zero, so it draws nothing.
# Surface: 32x32, stride 128; helper p prints the pixel at (x,y).
FNT="include $FORTH_LIB/font-terminus-8x16.fs
32 32 * 4 * allocate drop value fb
: p pixel-addr l@ . ;
: s fb 32 32  32 4 *  set-surface  0 clear ;"

# geometry constants
assert_contains "font cell is 8x16"     "$FNT
: g font-w . font-h . ; g"                             "8 16"
# glyph draws in the given color: the full block fills its cell top-left..bottom-right
assert_contains "font glyph fills cell in color" "$FNT
: g s red \$DB 0 0 glyph  0 0 p  7 15 p ; g"           "16711680 16711680"
# 0-bits are transparent: a space leaves the background untouched
assert_contains "font space is transparent" "$FNT
: g s blue clear  red 32 0 0 glyph  0 0 p ; g"         "255"
# text advances font-w per glyph: a two-block string lights x=0 and x=8, not x=16
assert_contains "font text advances font-w" "$FNT
create two \$DB c, \$DB c,
: g s red two 2 0 0 text  0 0 p  8 0 p  16 0 p ; g"    "16711680 16711680 0"
# newline (10) returns to the start column and drops font-h
assert_contains "font text newline wraps down" "$FNT
create nl \$DB c, 10 c, \$DB c,
: g s red nl 3 0 0 text  0 0 p  0 16 p  8 0 p ; g"     "16711680 16711680 0"
# carriage return (13) is ignored -- second block still lands at x=8
assert_contains "font text ignores CR" "$FNT
create cr1 \$DB c, 13 c, \$DB c,
: g s red cr1 3 0 0 text  8 0 p ; g"                   "16711680"
# glyphs clip off every edge, like stamp -- no crash, stack clean
assert_contains "font glyph clips off-screen" "$FNT
: g s red \$DB -4 0 glyph  red \$DB 99 99 glyph  0 0 p depth . ; g"  "16711680 0"
# >glyph: consecutive characters are font-h bytes apart in the table
assert_result "font >glyph stride is font-h" "$FNT
: g [char] B >glyph  [char] A >glyph  - . ; g"         "16"
# text with color chosen per call: same bytes, two colors
assert_contains "font color is per call" "$FNT
create one \$DB c,
: g s red one 1 0 0 text  green one 1 0 16 text  0 0 p  0 16 p ; g"  "16711680 65280"
# font-scale (sticky, default 1): at 2x a full-block glyph fills a 16x32 cell,
# so (8,0) -- background at 1x -- is now lit, and (16,0) past the cell is not.
assert_contains "font-scale magnifies a glyph" "$FNT
: g s 2 to font-scale  red \$DB 0 0 glyph
  0 0 p  15 31 p  8 0 p  16 0 p ; g"                   "16711680 16711680 16711680 0"
# the pen advance scales too: two 2x blocks span x=0..31, so the second glyph's
# far edge (31,0) is lit only if text advanced by font-w*2, not font-w.
assert_contains "font-scale scales the pen advance" "$FNT
create two2 \$DB c, \$DB c,
: g s 2 to font-scale  red two2 2 0 0 text
  0 0 p  16 0 p  31 0 p ; g"                           "16711680 16711680 16711680"
# sticky but resettable: back to 1 and the glyph is native 8x16 again
assert_contains "font-scale resets to native" "$FNT
: g s 2 to font-scale  1 to font-scale  red \$DB 0 0 glyph
  7 0 p  8 0 p ; g"                                    "16711680 0"
# The engine (fontcore.fs) loads on its own -- text/glyph/font-scale live there,
# not in the font data file. With no font selected yet, the metrics are 0 and
# font-scale defaults to 1.
assert_contains "fontcore loads standalone" "include $FORTH_LIB/fontcore.fs
: g font-w . font-h . font-scale . ; g"                "0 0 1"
# font! registers a font's table + cell size and derives the row stride
# (ceil(w/8)); a data file's selector word calls it. A 12-wide font strides 2
# bytes/row; re-calling terminus-8x16 switches the current font back to 8x16.
assert_contains "font! sets metrics, selector switches" "$FNT
create wide 64 allot
: g wide 12 16 font!  font-w . font-h . font-stride .
  terminus-8x16  font-w . font-h . font-stride . ; g"  "12 16 2 8 16 1"

# >xy converts a character cell to its pixel corner, using the same advance
# `text` does -- so it tracks font-scale, not just the cell size.
assert_contains "font >xy is col*font-w, row*font-h" "$FNT
: g 3 2 >xy . . ; g"                                   "32 24"
assert_contains "font >xy follows font-scale" "$FNT
: g 2 to font-scale  3 2 >xy . . ; g"                  "64 48"
# and it agrees with where text actually lands: a block at row 1 column 1 is
# lit at its own corner and dark one pixel above-left of it
assert_contains "font >xy matches where text draws" "$FNT
create one1 \$DB c,
: g s red one1 1  1 1 >xy  text  1 1 >xy p  8 15 p ; g"  "16711680 0"

# A second data file, font-vga-8x8.fs (the IBM 8x8 VGA face), on the same
# engine: every word below is the one used above, only the cell is 8 tall.
VGA="include $FORTH_LIB/font-vga-8x8.fs
32 32 * 4 * allocate drop value fb
: p pixel-addr l@ . ;
: s fb 32 32  32 4 *  set-surface  0 clear ;"

assert_contains "vga font cell is 8x8"  "$VGA
: g font-w . font-h . font-stride . ; g"               "8 8 1"
# the full block fills all 8 rows and stops -- row 8 belongs to the next line
assert_contains "vga glyph fills an 8x8 cell" "$VGA
: g s red \$DB 0 0 glyph  0 0 p  7 7 p  0 8 p ; g"     "16711680 16711680 0"
# glyphs are font-h bytes apart, so 8 here where terminus is 16
assert_result "vga >glyph stride is 8" "$VGA
: g [char] B >glyph  [char] A >glyph  - . ; g"         "8"
# newline drops font-h, which is now 8
assert_contains "vga text newline drops 8" "$VGA
create nl8 \$DB c, 10 c, \$DB c,
: g s red nl8 3 0 0 text  0 8 p  0 16 p ; g"           "16711680 0"
# Both fonts loaded at once: a selector switches the metrics AND the glyph
# data. The probe is row 8 of a full block -- inside terminus's 16-row cell,
# past the end of vga's 8-row one. The file selects itself, so vga is current
# straight after the include.
assert_contains "two fonts coexist, selectors switch" "$FNT
include $FORTH_LIB/font-vga-8x8.fs
: g s font-h .  terminus-8x16 font-h .
  red \$DB 0 0 glyph  0 8 p
  vga-8x8 font-h .  s red \$DB 0 0 glyph  0 8 p ; g"   "8 16 16711680 8 0"

# =========================================================================
section "FFI (dlopen / dlsym / ccall)"
# =========================================================================
# Calls into libc through the same path SDL bindings use. Works under QEMU
# too (the emulated ld.so resolves libc.so.6 inside the -L sysroot).
FFI="$FORTH_LIB/ffi.fs"
assert_contains "ccall 0 args (getpid>0)"  "include $FFI  : t s\" libc.so.6\" dlopen s\" getpid\" dlsym >r 0 r> (ccall) 0> . ; t"  "-1"
assert_result "ccall 1 arg (labs -42)"   "include $FFI  : t s\" libc.so.6\" dlopen s\" labs\" dlsym >r -42 1 r> (ccall) . ; t"  "42"
assert_contains "ccall 4 args (snprintf)"  "include $FFI  create fmt 37 c, 108 c, 100 c, 0 c,  : t s\" libc.so.6\" dlopen s\" snprintf\" dlsym >r pad 68 fmt 9876 4 r> (ccall) . pad 4 type ; t"  "4 9876"
assert_contains "(dlopen) bad lib -> 0"    "include $FFI  : t s\" libnosuch.so.99\" >z (dlopen) 0= . ; t"  "-1"
assert_contains "dlopen bad lib aborts"    "include $FFI  : t s\" libnosuch.so.99\" dlopen ; t"  "cannot load libnosuch.so.99"

# --- float arguments ---
# libm is the oracle: exact, well-defined functions, so a wrong register or a
# wrong ORDER gives a wrong number rather than a crash.
# >f32 first -- the bit patterns are checkable by hand:
#   0.5 = 0x3F000000 = 1056964608     1.0  = 0x3F800000 = 1065353216
#   0.25 = 0x3E800000 = 1048576000   -0.5  = 0xBF000000 = 3204448256
assert_result ">f32 bit patterns" \
    "include $FFI  1 2 >f32 . 1 1 >f32 . 1 4 >f32 . -1 2 >f32 . 0 1 >f32 ." \
    "1056964608 1065353216 1048576000 3204448256 0"
# A zero denominator gives 0, not an infinity: a bad ratio should be silence
# rather than a value that poisons whatever consumes it.
assert_result ">f32 divide by zero -> 0" "include $FFI  1 0 >f32 . 0 0 >f32 ." "0 0"

# The float-call tests need several lines: one REPL line has a length limit,
# and these bind three symbols before calling. `f>i` rounds an f32 bit pattern
# back to an integer so the result is printable (not `rnd`, which core.fs
# already uses for random numbers).
fpre="include $FFI
s\" libm.so.6\" dlopen value LM
LM s\" lroundf\" dlsym value LR
: f>i ( fbits -- n ) 0 1 LR (ccallf) ;"

# One float in, integer out: the value reaches the float register at all.
# lroundf rounds half AWAY from zero, so 2.5 -> 3 and -3.5 -> -4.
assert_result "ccallf 1 float arg (lroundf)" \
    "$fpre
: t 7 2 >f32 f>i . 5 2 >f32 f>i . -7 2 >f32 f>i . ;
t" \
    "4 3 -4"
# Two floats with a float result. fdimf(a,b) = max(a-b,0) is ASYMMETRIC, so
# swapping the float registers changes the answer -- this checks their ORDER,
# not merely that both arrived.
assert_result "ccallf 2 float args, order (fdimf)" \
    "$fpre
LM s\" fdimf\" dlsym value FD
: t 9 1 >f32 3 1 >f32 0 2 FD (ccallf>f) f>i .  3 1 >f32 9 1 >f32 0 2 FD (ccallf>f) f>i . ;
t" \
    "6 0"
# Three floats: fmaf(a,b,c) = a*b+c, a different answer if any pair swapped.
assert_result "ccallf 3 float args (fmaf)" \
    "$fpre
LM s\" fmaf\" dlsym value FM
: t 3 1 >f32 4 1 >f32 5 1 >f32 0 3 FM (ccallf>f) f>i .  10 1 >f32 10 1 >f32 1 1 >f32 0 3 FM (ccallf>f) f>i . ;
t" \
    "17 101"
# Mixed: ldexpf(float x, int exp) = x * 2^exp. C interleaves them; we group
# integers first and floats second, and the ABI still lines up because each
# register file is assigned independently of the other.
assert_result "ccallf mixed int and float (ldexpf)" \
    "$fpre
LM s\" ldexpf\" dlsym value LX
: t 2 3 1 >f32 1 1 LX (ccallf>f) f>i .  10 1 1 >f32 1 1 LX (ccallf>f) f>i .  -1 7 1 >f32 1 1 LX (ccallf>f) f>i . ;
t" \
    "12 1024 4"
# With no float args at all, (ccallf) must behave exactly like (ccall).
assert_result "ccallf with no floats == ccall" \
    "include $FFI  : t s\" libc.so.6\" dlopen s\" labs\" dlsym >r -42 1 0 r> (ccallf) . ; t" \
    "42"

# SDL3 backend — needs libSDL3 on the host. Uses SDL's dummy video driver so
# no display is required: open window + renderer + streaming texture, lock,
# draw through the graphics.fs surface, read the pixel back, close. Skipped
# under QEMU (no aarch64 libSDL3 in the -L sysroot).
if [[ "$FORTH" == *qemu* ]]; then
    printf "  ${YELLOW}SKIP${NC}  SDL3 open+draw+readback (no libSDL3 in the qemu sysroot)\n"
elif ! "$LDCONFIG" -p 2>/dev/null | grep -q libSDL3; then
    printf "  ${YELLOW}SKIP${NC}  SDL3 open+draw+readback (libSDL3 not installed)\n"
else
    sdl_px=$(printf 'include %s/graphics.fs\ninclude %s/ffi.fs\ninclude %s/sdl3.fs\n: t 64 32 sdl-open sdl-frame red clear gr-base @ l@ u. sdl-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$sdl_px" | grep -q '16711680'; then
        printf "  ${GREEN}PASS${NC}  SDL3 open+draw+readback (red pixel via dummy video driver)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  SDL3 open+draw+readback\n    Got: %q\n" "$sdl_px"; ((failed++))
    fi

    # The DEGRADED path, on a machine that HAS SDL3: hide the library with
    # bwrap and check the dep block does its job. This is the run a new user
    # gets, and it is the one no suite could see before — the qemu sysroot has
    # no libSDL3 either, but there the SDL tests are skipped wholesale, so
    # "missing library" was never actually asserted anywhere.
    # Mask the library FILES, never their directory. A from-source SDL3 lands
    # in /usr/local/lib here, but a packaged one lives in /usr/lib/<triplet>
    # beside libc and ld.so — a --tmpfs over that directory stops the binary
    # from exec'ing at all, which tests nothing and reads like a real failure.
    # Paths come from ldconfig, never assumed; every libSDL3 entry is covered
    # because dlopen resolves the soname through that same cache.
    sdl_libs=()
    while read -r p; do sdl_libs+=(--ro-bind /dev/null "$p"); done < <(
        "$LDCONFIG" -p 2>/dev/null | awk '/libSDL3\.so/ {print $NF}' | sort -u)
    if ! command -v bwrap >/dev/null 2>&1; then
        printf "  ${YELLOW}SKIP${NC}  missing-libSDL3 message (no bwrap to hide it with)\n"
    elif [ ${#sdl_libs[@]} -eq 0 ]; then
        printf "  ${YELLOW}SKIP${NC}  missing-libSDL3 message (cannot locate libSDL3 to hide)\n"
    else
        sdl_miss=$(printf 'require sdl3.fs\n2 3 + . cr\nparse-name sdl-open find if drop ." STILL-DEFINED" else 2drop then\nbye\n' \
            | timeout 10 bwrap --dev-bind / / "${sdl_libs[@]}" \
                --setenv BASICFORTH_PATH "$FORTH_LIB" $FORTH 2>&1 | sed '/^> /d; /^>$/d')
        if [[ "$sdl_miss" == *"sdl3.fs: needs the library libSDL3.so.0 -- see help install"* \
           && "$sdl_miss" == *"5"* && "$sdl_miss" != *STILL-DEFINED* ]]; then
            printf "  ${GREEN}PASS${NC}  a missing libSDL3 names the file and the fix, and the session survives\n"; ((passed++))
        else
            printf "  ${RED}FAIL${NC}  missing-libSDL3 dep block\n    Got: %q\n" "$sdl_miss"; ((failed++))
        fi
    fi

    # sdl-scale: the window is scaled but the drawing surface stays logical
    sdl_sc=$(printf 'include %s/graphics.fs\ninclude %s/ffi.fs\ninclude %s/sdl3.fs\n: t 4 to sdl-scale 48 20 sdl-open sdl-frame gr-width @ u. gr-height @ u. sdl-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$sdl_sc" | grep -q '48 20'; then
        printf "  ${GREEN}PASS${NC}  sdl-scale keeps the surface logical (48x20 at scale 4)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  sdl-scale keeps the surface logical\n    Got: %q\n" "$sdl_sc"; ((failed++))
    fi

    # require sdl3.fs pulls its own deps (ffi, graphics), and a second require
    # under a live window is a no-op: (sdl-win) must be preserved, not zeroed.
    sdl_rq=$(printf 'require sdl3.fs\n32 16 sdl-open\n(sdl-win)\nrequire sdl3.fs\n(sdl-win) swap over = . 0= 0= .\nsdl-close\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$sdl_rq" | grep -q -- '-1 -1'; then
        printf "  ${GREEN}PASS${NC}  require sdl3.fs: deps auto-load; re-require keeps a live window\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  require sdl3.fs deps/idempotence\n    Got: %q\n" "$sdl_rq"; ((failed++))
    fi

    # sdl-title: settable before AND after sdl-open (SDL_SetWindowTitle works on
    # a live window), sticky across sdl-close, over-long names truncated to fit
    # the 128-byte buffer, and every path leaves the stack balanced. The title
    # buffer is checked directly — the dummy driver has no title bar to read.
    sdl_ti=$(printf ': zlen ( a -- n ) dup begin dup c@ while 1+ repeat swap - ;\nrequire sdl3.fs\n(z-title) ztype cr\ns" Invaders" sdl-title\n32 16 sdl-open\n(z-title) ztype cr\ns" Live" sdl-title\n(z-title) ztype cr\nsdl-close\n(z-title) ztype cr\n: mk here 300 0 do [char] X c, loop 300 ;\nmk sdl-title\n.( LEN=) (z-title) zlen . .( D=) depth . cr\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$sdl_ti" | grep -q 'BasicForth' \
       && printf '%s' "$sdl_ti" | grep -q 'Invaders' \
       && printf '%s' "$sdl_ti" | grep -q 'Live' \
       && printf '%s' "$sdl_ti" | grep -qE 'LEN=127 +D=0'; then
        printf "  ${GREEN}PASS${NC}  sdl-title: default, pre/post-open, sticky, truncated at 127\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  sdl-title\n    Got: %q\n" "$sdl_ti"; ((failed++))
    fi

    # Keycode constants must equal the SDLK_* values in SDL_keycode.h -- a
    # wrong one fails silently at run time (a key that simply never matches).
    # The named ones are the keys with no character; a printable key is its
    # own ASCII code, which is what the [char] w comparison checks.
    sdl_kc=$(printf 'include sdl3.fs\nkey-backspace . key-tab . key-enter . key-esc . key-space .\nkey-left . key-right . key-up . key-down .\nkey-q char q = .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$sdl_kc" | grep -q '8 9 13 27 32' \
       && printf '%s' "$sdl_kc" | grep -q '1073741904 1073741903 1073741906 1073741905' \
       && printf '%s' "$sdl_kc" | grep -q '^\-1  ok'; then
        printf "  ${GREEN}PASS${NC}  SDL keycode constants match SDLK_* (and ASCII for printables)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  SDL keycode constants\n    Got: %q\n" "$sdl_kc"; ((failed++))
    fi

    # Cold start: one include of bounce.fs loads the whole stack via require.
    sdl_cb=$(printf 'include bounce.fs\n3 bounce-frames depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB:$REPO_ROOT/examples" timeout 10 $FORTH 2>&1)
    if printf '%s' "$sdl_cb" | grep -q '0  ok'; then
        printf "  ${GREEN}PASS${NC}  cold-start: include bounce.fs pulls sdl3+sound via require\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  cold-start bounce via require\n    Got: %q\n" "$sdl_cb"; ((failed++))
    fi
fi

# Gamepads (pad.fs) — same skip rules; pad.fs dlopens libSDL3 at include time.
#
# These are NOT controller tests: no controller is assumed, and they pass
# identically whether or not one is plugged in. Two things are under test.
#
# First, the direction logic — the dead zone and the d-pad-wins merge — which
# lives in (dz) and (merge) precisely so it can be fed exact numbers. A real
# stick tests this WORSE than a test does: you cannot hold one at exactly
# pad-dead and check both sides of the threshold.
#
# Second, the no-pad-open guards. Those matter because the absent controller
# is real: someone loads pad.fs with nothing attached and calls pad-dx, and it
# must answer 0 rather than dereference a null handle. Every guard below is
# deterministic with hardware present, because no pad is ever opened.
#
# What these CANNOT check is whether pad-south is really the bottom button or
# whether the event offsets are right. Only a physical controller shows that
# (examples/gamepad.fs is the readout for it).
if [[ "$FORTH" == *qemu* ]]; then
    printf "  ${YELLOW}SKIP${NC}  gamepad pad.fs (no libSDL3 in the qemu sysroot)\n"
elif ! "$LDCONFIG" -p 2>/dev/null | grep -q libSDL3; then
    printf "  ${YELLOW}SKIP${NC}  gamepad pad.fs (libSDL3 not installed)\n"
else
    # Dead zone: |n| < pad-dead is center, |n| >= pad-dead is a direction. The
    # boundary pair 7999/8000 is the whole point — an off-by-one here makes a
    # pad feel subtly dead or subtly twitchy and no other test would notice.
    pad_dz=$(printf 'require pad.fs\n-32768 (dz) . -8001 (dz) . -8000 (dz) . -7999 (dz) . 0 (dz) . 7999 (dz) . 8000 (dz) . 32767 (dz) .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_dz" | grep -q -- '-1 -1 -1 0 0 0 1 1'; then
        printf "  ${GREEN}PASS${NC}  (dz) dead zone, both sides of the 7999/8000 boundary\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  (dz) dead zone\n    Got: %q\n" "$pad_dz"; ((failed++))
    fi

    # The d-pad wins over a contradicting stick. Order: dpad-left + stick hard
    # right must be -1, NOT 0 and NOT +1 — a worn stick resting off center must
    # never cancel a deliberate d-pad press. Both d-pad buttons down is 0.
    pad_mg=$(printf 'require pad.fs\n-1 0 30000 (merge) . 0 -1 -30000 (merge) . -1 -1 0 (merge) . 0 0 -30000 (merge) . 0 0 30000 (merge) . 0 0 100 (merge) .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_mg" | grep -q -- '-1 1 0 -1 1 0'; then
        printf "  ${GREEN}PASS${NC}  (merge) d-pad beats a contradicting stick; both d-pad = 0\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  (merge) d-pad/stick merge\n    Got: %q\n" "$pad_mg"; ((failed++))
    fi

    # Every query with no pad open answers 0/false and leaves the stack clean.
    # pad-name returns a zero-length string rather than a null pointer, so a
    # caller can `type` it without checking.
    pad_gd=$(printf 'require pad.fs\npad? . pad-dx . pad-dy . pad-leftx pad-axis . pad-leftx pad-dir . pad-south pad-held? . pad-south pad-has? . pad-name nip . pad-update pad-close depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_gd" | grep -q '0 0 0 0 0 0 0 0 0'; then
        printf "  ${GREEN}PASS${NC}  no pad open: every query answers 0, stack stays clean\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  no-pad-open guards\n    Got: %q\n" "$pad_gd"; ((failed++))
    fi

    # A bad slot and a missing controller are different errors, and neither may
    # crash: the interpreter has to come back and keep working afterwards.
    pad_er=$(printf 'require pad.fs\n9 pad-open\n99 pad-use\n1000 pad-open\n." alive" depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_er" | grep -q 'pad-open: slot out of range' \
       && printf '%s' "$pad_er" | grep -q 'pad-use: slot out of range' \
       && printf '%s' "$pad_er" | grep -q 'alive0'; then
        printf "  ${GREEN}PASS${NC}  pad-open/pad-use reject bad slots and the session survives\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  pad slot error handling\n    Got: %q\n" "$pad_er"; ((failed++))
    fi

    # pad-open answers an IOR so a game can degrade to the keyboard, so the one
    # thing it must never do is abort when nothing is plugged in. Both lines
    # hold with or without hardware: the first says a reason is recorded
    # exactly when the ior is non-zero, the second says an attached pad really
    # does open (and is vacuously true on a machine with none).
    pad_of=$(printf 'require pad.fs\n: (t-ok) pads 0> if 0 pad-open 0= else true then ;\n3 pad-open 0<> pad-why nip 0<> = .  (t-ok) .\n." alive" depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_of" | grep -q -- '-1 -1' \
       && printf '%s' "$pad_of" | grep -q 'alive0' \
       && ! printf '%s' "$pad_of" | grep -q 'pad-open:'; then
        printf "  ${GREEN}PASS${NC}  pad-open answers an ior and sets pad-why only on failure\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  pad-open ior contract\n    Got: %q\n" "$pad_of"; ((failed++))
    fi

    # pad-why must never hand back an unrelated SDL error. SDL_GetError is NOT
    # cleared by success -- its own header warns against reading it to decide
    # whether anything failed -- so a failure the program already handled sits
    # there until something clears it. Plant one, then fail an open: the reason
    # must be about the controller, not the planted text.
    pad_st=$(printf 'require pad.fs\npads drop\n: plant 0 99 2 (SDL_GamepadHasButton) (ccall) drop ;\n: (t-why) pads #pads < if pads pad-open drop pad-why type else .\" SKIP4\" then ;\nplant (t-why)\n." alive" depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if { printf '%s' "$pad_st" | grep -q 'no controller at that index' \
         || printf '%s' "$pad_st" | grep -q '^SKIP4'; } \
       && ! printf '%s' "$pad_st" | grep -q "Parameter 'gamepad'" \
       && printf '%s' "$pad_st" | grep -q 'alive0'; then
        printf "  ${GREEN}PASS${NC}  pad-why never reports an unrelated stale SDL error\n"; ((passed++))
        printf '%s' "$pad_st" | grep -q '^SKIP4' && printf "        skipped: the empty-slot half — every slot has a controller\n"
    else
        printf "  ${RED}FAIL${NC}  pad-why stale SDL error\n    Got: %q\n" "$pad_st"; ((failed++))
    fi

    # A stale reason is the failure mode a recorded string invites: pad-why
    # must be emptied by a successful open, not left saying why the LAST one
    # failed. Order matters — the failing open has to run first or the clear
    # is never exercised. The success half needs a controller attached; with
    # none, the second number is 0 by construction and only the first is real.
    pad_ws=$(printf 'require pad.fs\n: (t-clr) pads 0> if 0 pad-open drop pad-why nip else 0 then ;\n: (t-fail) pads #pads < if pads pad-open drop pad-why nip 0> else .\" SKIP4 \" true then ;\n(t-fail) .  (t-clr) .\n." alive" depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_ws" | grep -q -- '-1 0' \
       && printf '%s' "$pad_ws" | grep -q 'alive0'; then
        printf "  ${GREEN}PASS${NC}  pad-why records a failure and a later success clears it\n"; ((passed++))
        printf '%s' "$pad_ws" | grep -q '^SKIP4' && printf "        skipped: the failure half — every slot has a controller\n"
    else
        printf "  ${RED}FAIL${NC}  pad-why lifecycle\n    Got: %q\n" "$pad_ws"; ((failed++))
    fi

    # Button and axis constants must equal the SDL_GAMEPAD_* enum values in
    # SDL_gamepad.h. A wrong one fails silently at run time — a button that is
    # simply never pressed — which is exactly the bug nobody finds.
    pad_ct=$(printf 'require pad.fs\npad-south . pad-east . pad-west . pad-north . pad-back . pad-guide . pad-start .\npad-lstick . pad-rstick . pad-lshoulder . pad-rshoulder .\npad-up . pad-down . pad-left . pad-right .\npad-leftx . pad-lefty . pad-rightx . pad-righty . pad-ltrigger . pad-rtrigger .\nev-pad-axis . ev-pad-down . ev-pad-up . ev-pad-added . ev-pad-removed .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_ct" | grep -q '0 1 2 3 4 5 6' \
       && printf '%s' "$pad_ct" | grep -q '7 8 9 10' \
       && printf '%s' "$pad_ct" | grep -q '11 12 13 14' \
       && printf '%s' "$pad_ct" | grep -q '0 1 2 3 4 5' \
       && printf '%s' "$pad_ct" | grep -q '1616 1617 1618 1619 1620'; then
        printf "  ${GREEN}PASS${NC}  gamepad button/axis/event constants match SDL_gamepad.h\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  gamepad constants\n    Got: %q\n" "$pad_ct"; ((failed++))
    fi

    # C returns narrower than a cell arrive with the high bits undefined, so
    # pad-axis sign-extends by hand. Getting this wrong turns a stick pushed
    # left (-32768) into +65535 -- full deflection the WRONG WAY.
    pad_sx=$(printf 'require pad.fs\n$FFFF (s16) . $8000 (s16) . $7FFF (s16) . 0 (s16) . $FFFFFFFF (s32) . $80000000 (s32) . 1 (s32) .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_sx" | grep -q -- '-1 -32768 32767 0 -1 -2147483648 1'; then
        printf "  ${GREEN}PASS${NC}  (s16)/(s32) sign-extend narrow C returns\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  narrow C return sign extension\n    Got: %q\n" "$pad_sx"; ((failed++))
    fi

    # pads must answer a non-negative count without a window, and without
    # leaving SDL's malloc'd id array behind. Value depends on what is plugged
    # in, so assert the contract, not the number.
    pad_ps=$(printf 'require pad.fs\npads 0< 0= . depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_ps" | grep -q -- '-1 0'; then
        printf "  ${GREEN}PASS${NC}  pads counts controllers with no window open\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  pads with no window\n    Got: %q\n" "$pad_ps"; ((failed++))
    fi

    # (pad-id) bounds-checks the index against the SAME SDL_GetGamepads call it
    # then indexes, and answers 0 rather than reading off the end of the array.
    # An earlier version took the count from `pads` and indexed a SECOND call's
    # array -- unplug a controller in between and the index runs past it. This
    # passes with or without hardware: an index of 999 is out of range either
    # way, and 0 is not a valid SDL instance id.
    pad_id=$(printf 'require pad.fs\npads drop\n999 (pad-id) . 5000 (pad-id) . depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_id" | grep -q '0 0 0'; then
        printf "  ${GREEN}PASS${NC}  (pad-id) refuses an out-of-range index (no read past the list)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  (pad-id) bounds check\n    Got: %q\n" "$pad_id"; ((failed++))
    fi

    # Subsystem teardown must not be contagious. SDL_Quit() ends EVERY
    # subsystem, so pad-closeall calls SDL_QuitSubSystem(GAMEPAD) instead --
    # the same care sdl-close already takes, and for the same reason: closing
    # one thing here used to leave sound.fs's streams pointing at freed memory.
    # Closing the pad must leave the window drawable and the audio playable.
    # `pads drop` is what STARTS the gamepad subsystem -- without it
    # pad-closeall's quit branch never runs and this test proves nothing.
    # snd-open is spelled with abort", not drop: it used to abort by itself and
    # the test leaned on that, so a bare `drop` here would let a FAILED open
    # through and still report success with tone silently a no-op.
    pad_td=$(printf 'require pad.fs\nrequire sound.fs\n64 32 sdl-open snd-open abort\" teardown: no audio device\"\npads drop\npad-closeall\nsdl-frame red clear gr-base @ l@ u. sdl-show\n440 20 tone\n." survived" sdl-close snd-close depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 15 $FORTH 2>&1)
    if printf '%s' "$pad_td" | grep -q '16711680' \
       && printf '%s' "$pad_td" | grep -q 'survived0'; then
        printf "  ${GREEN}PASS${NC}  pad-closeall leaves the window and audio alive\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  pad-closeall subsystem teardown\n    Got: %q\n" "$pad_td"; ((failed++))
    fi

    # ...and the other way round: closing the window must not kill the gamepad
    # subsystem either.
    # Asks SDL whether the subsystem is up, via SDL_WasInit. An earlier version
    # asserted `pads 0< 0=`, which is ALSO true when the subsystem is dead and
    # pads answers 0 -- it passed against a deliberately broken sdl-close.
    pad_tw=$(printf 'require pad.fs\n64 32 sdl-open\npads drop (pad-up?) sdl-close (pad-up?) . .\n." survived" pad-closeall depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 15 $FORTH 2>&1)
    if printf '%s' "$pad_tw" | grep -q -- '-1 -1' && printf '%s' "$pad_tw" | grep -q 'survived0'; then
        printf "  ${GREEN}PASS${NC}  sdl-close leaves the gamepad subsystem alive\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  sdl-close vs gamepad subsystem\n    Got: %q\n" "$pad_tw"; ((failed++))
    fi

    # require pad.fs pulls sdl3.fs (and through it ffi/graphics) on its own.
    pad_rq=$(printf 'require pad.fs\n32 16 sdl-open (sdl-win) 0<> . sdl-close pad-closeall depth .\nbye\n' \
        | SDL_VIDEODRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$pad_rq" | grep -q -- '-1 0'; then
        printf "  ${GREEN}PASS${NC}  require pad.fs pulls sdl3 deps; pad-closeall keeps SDL usable\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  require pad.fs deps\n    Got: %q\n" "$pad_rq"; ((failed++))
    fi
fi

# SDL3 audio — same skip rules, dummy audio driver so no sound hardware is
# required. tone before snd-open must be a silent no-op (depth unchanged);
# after snd-open the stream is live and tone queues PCM (tone aborts via
# snd-error if SDL_PutAudioStreamData fails).
if [[ "$FORTH" == *qemu* ]]; then
    printf "  ${YELLOW}SKIP${NC}  SDL3 audio open+tone (no libSDL3 in the qemu sysroot)\n"
elif ! "$LDCONFIG" -p 2>/dev/null | grep -q libSDL3; then
    printf "  ${YELLOW}SKIP${NC}  SDL3 audio open+tone (libSDL3 not installed)\n"
else
    snd_out=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t 123 45 tone depth . snd-open . 440 100 tone 440 0 tone 440 -9 tone depth . .\" put-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$snd_out" | grep -q '0 0 0 put-ok'; then
        printf "  ${GREEN}PASS${NC}  SDL3 audio open+tone (queued PCM via dummy audio driver)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  SDL3 audio open+tone\n    Got: %q\n" "$snd_out"; ((failed++))
    fi
    # No working audio (bogus driver): snd-open must report a non-zero ior
    # without aborting, snd-why must say why, and tone must stay a no-op — a
    # game degrades to soundless. The ior is 1 here; only zero/non-zero is
    # contractual, so the assertion also accepts the message being present.
    snd_na=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t snd-open 0<> . snd-ready? . 300 50 tone depth . snd-why type .\" na-ok\" ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=nosuchdriver BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$snd_na" | grep -q -- '-1 0 0 .*not available.*na-ok'; then
        printf "  ${GREEN}PASS${NC}  SDL3 audio unavailable -> soundless no-op\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  SDL3 audio unavailable -> soundless no-op\n    Got: %q\n" "$snd_na"; ((failed++))
    fi
    # bye with the audio device still open must end the whole process. SDL
    # spawns threads, so a plain SYS_exit (only the calling thread) leaves a
    # zombie main thread + live SDL threads and the parent waits forever;
    # platform_exit uses SYS_exit_group. timeout kills a hang -> status 124.
    printf 'include %s/ffi.fs\ninclude %s/sound.fs\nsnd-open drop beep\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH >/dev/null 2>&1
    if [[ $? -eq 0 ]]; then
        printf "  ${GREEN}PASS${NC}  bye exits with audio open (exit_group ends SDL threads)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  bye exits with audio open (process lingered or errored)\n"; ((failed++))
    fi
    # Closing the window must not silence the game. sdl-close used to call
    # SDL_Quit(), which ends EVERY subsystem, so tearing down the window also
    # freed the audio device sound.fs was holding. snd-stream stayed non-zero,
    # so tone's own `snd-stream 0=` guard could not see it, and the next note
    # wrote into freed memory — a core dump inside SDL's audio thread, well
    # away from anything Forth could report.
    mix_a=$(printf 'require sound.fs\nrequire sdl3.fs\nsnd-open drop\n32 16 sdl-open\nsdl-close\n440 40 tone\ndepth . .\" audio-ok\"\nsnd-close\nbye\n' \
        | SDL_VIDEODRIVER=dummy SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$mix_a" | grep -q '0 audio-ok'; then
        printf "  ${GREEN}PASS${NC}  sdl-close leaves audio alive (quits only SDL_INIT_VIDEO)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  sdl-close leaves audio alive\n    Got: %q\n" "$mix_a"; ((failed++))
    fi
    # The mirror, which already held: snd-close quits only SDL_INIT_AUDIO, so
    # the window keeps drawing. Reads the pixel back to prove the surface is
    # still live rather than merely that nothing crashed.
    mix_b=$(printf 'require sound.fs\nrequire sdl3.fs\nsnd-open drop\n32 16 sdl-open\nsnd-close\nsdl-frame red clear gr-base @ l@ u.\nsdl-close\ndepth . .\" video-ok\"\nbye\n' \
        | SDL_VIDEODRIVER=dummy SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$mix_b" | grep -q '16711680' && printf '%s' "$mix_b" | grep -q '0 video-ok'; then
        printf "  ${GREEN}PASS${NC}  snd-close leaves the window drawable (quits only SDL_INIT_AUDIO)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  snd-close leaves the window drawable\n    Got: %q\n" "$mix_b"; ((failed++))
    fi

    # --- mixing channels ---
    # The point of channels: sounds on DIFFERENT channels play together.
    # tone-on puts two tones on channels 1 and 2, and both must report queued
    # audio at once, with the tone channel untouched.
    ch_mix=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t snd-open drop 440 300 1 tone-on 660 300 2 tone-on 1 ch-playing? . 2 ch-playing? . tone-ch ch-playing? . 1 ch-stop 1 ch-playing? . 2 ch-playing? . snd-stop 2 ch-playing? . .\" mix-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_mix" | grep -q -- '-1 -1 0 0 -1 0 mix-ok'; then
        printf "  ${GREEN}PASS${NC}  channels mix; ch-stop stops only its own channel\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  channels mix / ch-stop scope\n    Got: %q\n" "$ch_mix"; ((failed++))
    fi

    # REGRESSION GUARD for the channel rewrite: bare `tone` must still queue on
    # the dedicated tone channel, so a run of tones plays in SEQUENCE exactly
    # as it did before channels existed: the second must ADD to the first
    # rather than land on some other channel. A game's siren sweep depends on
    # this.
    # The audio thread is draining the channel the whole time, a buffer every
    # few tens of ms, so the growth is NOT exactly one tone: this once asked
    # for 8820 bytes after two 100 ms tones and read 6772 on a slower machine,
    # one 2048-byte buffer having gone while the second tone was generated.
    # What holds however the thread is scheduled: the queue GREW, and by no
    # more than one tone (500 ms at 44100 Hz mono 16-bit = 44100 bytes). On
    # any other channel it could only have shrunk. Half-second tones, so it
    # would take a half-second stall between two words to drain the growth.
    ch_seq=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t snd-open drop 440 500 tone tone-ch ch-queued 440 500 tone tone-ch ch-queued swap - dup 0> swap 44100 <= and . .\" seq-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_seq" | grep -q '^-1 seq-ok'; then
        printf "  ${GREEN}PASS${NC}  bare tone still sequences on the tone channel\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  tone sequencing on tone-ch\n    Got: %q\n" "$ch_seq"; ((failed++))
    fi

    # next-ch is round-robin, never hands back tone-ch, and steals the OLDEST
    # channel once they are all busy. Filling every channel with a long tone
    # and allocating twice must give 1 then 2 -- the two least recently used.
    ch_alloc=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: fill snd-channels 1 ?do 220 2000 i tone-on loop ;\n: t snd-open drop next-ch . next-ch . next-ch . fill next-ch . next-ch . .\" alloc-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_alloc" | grep -q '1 2 3 1 2 alloc-ok'; then
        printf "  ${GREEN}PASS${NC}  next-ch round-robins, then steals the oldest\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  next-ch round-robin / stealing\n    Got: %q\n" "$ch_alloc"; ((failed++))
    fi

    # A claimed channel is never handed out. next-ch skips a channel only while
    # audio is QUEUED on it, so before ch-claim a channel held for later came
    # back into rotation the moment it fell silent -- measured at 3 reissues in
    # 200 calls, which is how speech ended up sharing a queue with sound
    # effects. 500 calls over 64 channels is ~8 laps, so a channel that is not
    # respected will certainly come up.
    # The release half matters as much: without it the claim could be doing
    # nothing and this would still pass. And a second claim of the same channel
    # must FAIL -- that is the only check ch-claim makes.
    ch_claim=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n0 value MINE\n: probe 0 500 0 do next-ch MINE = if 1+ then loop ;\n: t snd-open drop next-ch to MINE MINE ch-claim . drop probe . MINE ch-claim . drop MINE ch-release probe 0> . .\" claim-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_claim" | grep -q -- '-1 0 0 -1 claim-ok'; then
        printf "  ${GREEN}PASS${NC}  a claimed channel is never handed out, until released\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ch-claim / ch-release\n    Got: %q\n" "$ch_claim"; ((failed++))
    fi


    # A claim outlives a device cycle, so claims taken while the device is shut
    # can leave snd-open with no channel for tone. That is not an SDL failure,
    # so it must not report SDL's last error -- which would be stale or empty
    # and blame the wrong thing. Its own ior and its own reason, and freeing a
    # single channel lets the next open succeed.
    # (snd-close frees tone's own claim, which is why this needs the claims to
    # be taken while closed rather than before the close.)
    snd_noch=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: claim-all snd-channels 0 ?do i ch-claim 2drop loop ;\n: t snd-open drop snd-close claim-all snd-open . snd-why type .\" |\" 0 ch-release snd-open . tone-ch . .\" noch-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$snd_noch" | grep -q 'every channel is claimed; none free for tone|0 0 noch-ok'; then
        printf "  ${GREEN}PASS${NC}  snd-open explains having no channel for tone\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  snd-open with every channel claimed\n    Got: %q\n" "$snd_noch"; ((failed++))
    fi

    # Claiming everything leaves next-ch nothing to give, and it must NOT fall
    # back to tone-ch: channel 0 is reserved so effects cannot cut a game's
    # tones short, and handing it out here would do exactly that on the one
    # path where the caller cannot tell anything is wrong. -1 is not a channel,
    # so every channel word ignores it and the sound is dropped instead.
    # Asserted together with tone still owning channel 0 afterwards.
    ch_allclaim=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: claim-all snd-channels 0 ?do i ch-claim 2drop loop ;\n: t snd-open drop claim-all next-ch . 440 200 tone tone-ch ch-queued 0> . 5 ch-release next-ch . .\" allclaim-ok\" snd-wait snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_allclaim" | grep -q -- '-1 -1 5 allclaim-ok'; then
        printf "  ${GREEN}PASS${NC}  every channel claimed yields no channel, and tone keeps its own\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  next-ch with every channel claimed\n    Got: %q\n" "$ch_allclaim"; ((failed++))
    fi



    # Opening an already-open device SUCCEEDS and changes nothing. The device
    # handle is the observable that actually moves: before the guard, three
    # opens gave three devices (21, 25, 29) and snd-close reclaimed only the
    # last, leaking two devices and their streams. Asserting on the ior alone
    # would pass against the leaking version, since that returned success too.
    snd_idem=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n0 value D1\n: t snd-open . (snd-dev) to D1 snd-open . (snd-dev) D1 = . snd-open . (snd-dev) D1 = . snd-ready? . snd-close snd-ready? . .\" idem-ok\" ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$snd_idem" | grep -q -- '0 0 -1 0 -1 -1 0 idem-ok'; then
        printf "  ${GREEN}PASS${NC}  snd-open is idempotent (no second device)\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  snd-open idempotence\n    Got: %q\n" "$snd_idem"; ((failed++))
    fi

    # A redundant open must not disturb what is already playing. This is the
    # reason the guard exists rather than a close-then-open: an on-start hook
    # runs twice after a dirty :e, and re-opening would silence the game.
    snd_keep=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t snd-open drop 100 3 ch-vol! 440 3000 3 tone-on 3 ch-playing? . 3 ch-vol@ . snd-open drop 3 ch-playing? . 3 ch-vol@ . .\" keep-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$snd_keep" | grep -q -- '-1 100 -1 100 keep-ok'; then
        printf "  ${GREEN}PASS${NC}  a redundant snd-open keeps audio and volume\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  redundant snd-open disturbs playback\n    Got: %q\n" "$snd_keep"; ((failed++))
    fi

    # Both idioms the ior exists for. `drop` runs on regardless; `abort"`
    # stops only on failure — and on a working device must NOT fire, which is
    # the half the old true-means-success flag got backwards.
    snd_idiom=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t snd-open abort\" no audio device\" .\" survived-abort-idiom \" snd-open drop depth . snd-close .\" idiom-ok\" ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$snd_idiom" | grep -q 'survived-abort-idiom 0 idiom-ok'; then
        printf "  ${GREEN}PASS${NC}  snd-open abort\" does not fire on success\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  snd-open abort\" idiom\n    Got: %q\n" "$snd_idiom"; ((failed++))
    fi

    # Volume clamps to 0..snd-unity, and an out-of-range channel is inert
    # rather than a wild dictionary write.
    ch_vol=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t snd-open drop 3 ch-vol@ . 9999 3 ch-vol! 3 ch-vol@ . -5 3 ch-vol! 3 ch-vol@ . 99 ch-vol@ . 7 99 ch-vol! 99 ch-queued . pad 4 99 ch-put 99 ch-stop .\" vol-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_vol" | grep -q '256 256 0 256 0 vol-ok'; then
        printf "  ${GREEN}PASS${NC}  ch-vol clamps; out-of-range channels are inert\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ch-vol clamping / channel bounds\n    Got: %q\n" "$ch_vol"; ((failed++))
    fi

    # Volume is SDL's per-stream gain now, applied as it PULLS the audio, so
    # ch-put must hand the bytes over untouched: the same loaded sound can be
    # playing on several channels, and the queued byte count must not depend on
    # the volume either. 1000 and -1000 (65536-1000 = 64536 through w@).
    ch_scale=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\ncreate SB 8 allot\n: t snd-open drop 1000 SB w! -1000 SB 2 + w! 1000 SB 4 + w! -1000 SB 6 + w! 64 4 ch-vol! SB 8 4 ch-put SB w@ . SB 2 + w@ . 4 ch-queued 8 = . 4 ch-vol@ . .\" scale-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_scale" | grep -q '1000 64536 -1 64 scale-ok'; then
        printf "  ${GREEN}PASS${NC}  ch-put passes samples through; volume is SDL gain\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ch-put pass-through\n    Got: %q\n" "$ch_scale"; ((failed++))
    fi

    # ch-fade lowers the GAIN over time and stops the channel, leaving the
    # recorded volume alone so it can be restored -- and a hard stop mid-fade
    # must restore it too, or the next sound on that channel plays faint for
    # no visible reason.
    ch_fade=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: a snd-open drop 200 1 ch-vol! 440 3000 1 tone-on ;\n: b 60 1 ch-fade 1 ch-vol@ . 20 ms snd-pump 1 ch-playing? . ;\n: c 200 ms snd-pump 1 ch-playing? . 1 ch-vol@ . ;\n: d 200 2 ch-vol! 440 3000 2 tone-on 60 2 ch-fade ;\n: e 20 ms snd-pump 2 ch-stop 2 ch-vol@ . .\" fade-ok\" snd-close ;\na b c d e\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_fade" | grep -q -- '200 -1 0 200 200 fade-ok'; then
        printf "  ${GREEN}PASS${NC}  ch-fade stops the channel and restores the volume\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ch-fade lifecycle\n    Got: %q\n" "$ch_fade"; ((failed++))
    fi

    # A fade must not outlive the sound it was fading. There are three ways it
    # can end early, and each one leaves a deadline that would stop a LATER,
    # unrelated sound on the same channel:
    #   1. ch-stop cancels it explicitly
    #   2. the faded sound simply finishes before the fade does
    #   3. next-ch hands the channel out again once it fell silent
    # The observable in every case is whether a NEW sound survives being pumped
    # past the old deadline -- ch-vol@ cannot see any of it, because a fade
    # moves the GAIN and never the recorded volume.
    ch_early=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n0 value AC\n: a snd-open drop 440 50 1 tone-on 200 1 ch-fade ;\n: b 120 ms snd-pump 1 ch-playing? 0= . ;\n: c 440 3000 1 tone-on ;\n: d 200 ms snd-pump 1 ch-playing? . 1 ch-vol@ . ;\n: e 440 50 2 tone-on 200 2 ch-fade 120 ms snd-pump ;\n: f next-ch to AC  440 3000 AC tone-on  200 ms snd-pump ;\n: g AC ch-playing? . AC ch-vol@ . .\" early-ok\" snd-close ;\na b c d e f g\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_early" | grep -q -- '-1 -1 256 -1 256 early-ok'; then
        printf "  ${GREEN}PASS${NC}  a fade dies with its sound, not with its deadline\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  fade outliving its sound\n    Got: %q\n" "$ch_early"; ((failed++))
    fi

    # A fade moves the GAIN and never the recorded volume, so a ch-vol! made
    # while fading must survive the fade ending. (Snapshotting the volume at
    # ch-fade time and writing it back on cancel silently undoes the change --
    # the setting reverts to whatever it was when the fade started.)
    ch_volfade=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: a snd-open drop 200 1 ch-vol! 440 3000 1 tone-on 400 1 ch-fade ;\n: b 50 ms snd-pump 100 1 ch-vol! 1 ch-vol@ . ;\n: c 440 3000 1 tone-on 1 ch-vol@ . ;\n: d 180 2 ch-vol! 440 3000 2 tone-on 100 2 ch-fade 20 ms snd-pump 90 2 ch-vol! 200 ms snd-pump 2 ch-vol@ . .\" volfade-ok\" snd-close ;\na b c d\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_volfade" | grep -q '100 100 90 volfade-ok'; then
        printf "  ${GREEN}PASS${NC}  a volume set during a fade survives the fade ending\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  volume changed during a fade\n    Got: %q\n" "$ch_volfade"; ((failed++))
    fi

    # While a fade is running the gain belongs to the fade. ch-vol! must record
    # the new volume but NOT apply it directly: doing both jumps the gain to
    # full volume for one frame and then snaps it back at the next pump, which
    # is an audible blip in the middle of a fade. Setting the SAME volume
    # half-way through a fade must leave the gain exactly where it was.
    # (0.5 = 1056964608, 1.0 = 1065353216.)
    ch_jump=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n0 value G\n: a snd-open drop 256 1 ch-vol! 440 9000 1 tone-on 1000 1 ch-fade ;\n: b 500 ms snd-pump 1 (ch-gain@) to G G 1065353216 < . ;\n: c 256 1 ch-vol! 1 (ch-gain@) G = . 1 ch-vol@ . ;\n: d 120 1 ch-vol! 1 (ch-gain@) G = . 1 ch-vol@ . .\" jump-ok\" snd-close ;\na b c d\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_jump" | grep -q -- '-1 -1 256 -1 120 jump-ok'; then
        printf "  ${GREEN}PASS${NC}  ch-vol! during a fade records without jumping the gain\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ch-vol! gain jump during a fade\n    Got: %q\n" "$ch_jump"; ((failed++))
    fi

    # The ramp must read the volume EACH pump, not once at ch-fade time: lower
    # the volume mid-fade and the fade continues from the lower level instead
    # of jumping back up. ch-vol@ cannot see this -- it reports the setting,
    # which is correct either way -- so the observable is the gain SDL is
    # actually applying, compared as f32 bit patterns (which for positive
    # values order exactly as the values do).
    # A 10-second fade decays only ~0.2% over the 20 ms here, so a gain that
    # has fallen below 0.5 can only have come from the volume change.
    ch_ramp=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: a snd-open drop 256 1 ch-vol! 440 9000 1 tone-on 10000 1 ch-fade ;\n: b 20 ms snd-pump 1 (ch-gain@) 1063675494 > . ;\n: c 38 1 ch-vol! 20 ms snd-pump 1 (ch-gain@) 1056964608 < . .\" ramp-ok\" snd-close ;\na b c\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_ramp" | grep -q -- '-1 -1 ramp-ok'; then
        printf "  ${GREEN}PASS${NC}  a fade ramps from the live volume, not a stale one\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  fade ramp reads the volume each pump\n    Got: %q\n" "$ch_ramp"; ((failed++))
    fi

    # Isolating the rule that does the work: queueing on a channel whose fade is
    # STILL RUNNING (its sound has not ended, so snd-pump has no reason to
    # notice) must cancel that fade, or the deadline arrives and takes both
    # sounds with it -- and the gain must go back to full (1.0 = 1065353216),
    # or the surviving sound plays at whatever level the fade had reached.
    ch_overlap=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: a snd-open drop 440 3000 1 tone-on 200 1 ch-fade ;\n: b 20 ms snd-pump 1 ch-playing? . ;\n: c 660 3000 1 tone-on ;\n: d 300 ms snd-pump 1 ch-playing? . 1 ch-vol@ . 1 (ch-gain@) 1065353216 = . .\" over-ok\" snd-close ;\na b c d\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_overlap" | grep -q -- '-1 -1 256 -1 over-ok'; then
        printf "  ${GREEN}PASS${NC}  queueing during a fade cancels it, keeping both sounds\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  queueing during a running fade\n    Got: %q\n" "$ch_overlap"; ((failed++))
    fi

    # A fade canceled by ch-stop must not still be pending: if it is, the next
    # sound played on that channel gets stopped by the stale deadline. ch-vol@
    # cannot see this -- a fade moves the GAIN, never the recorded volume -- so
    # the observable is whether a NEW sound survives being pumped past the old
    # fade's deadline.
    ch_stale=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: a snd-open drop 440 3000 1 tone-on 40 1 ch-fade ;\n: b 10 ms snd-pump 1 ch-stop ;\n: c 440 3000 1 tone-on ;\n: d 100 ms snd-pump 1 ch-playing? . .\" stale-ok\" snd-close ;\na b c d\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_stale" | grep -q -- '-1 stale-ok'; then
        printf "  ${GREEN}PASS${NC}  a stopped fade does not stop the next sound too\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  stale fade after ch-stop\n    Got: %q\n" "$ch_stale"; ((failed++))
    fi

    # A stream that is RESAMPLING (any sample whose rate is not the device's)
    # holds a few input bytes back waiting for more input that never arrives,
    # so ch-queued sits at a small non-zero number forever. ch-playing? asks
    # the OUTPUT side instead, which does reach zero -- otherwise snd-wait
    # spins on that channel and next-ch never sees it free again.
    # Flushing the stream would also release those bytes, but it means
    # declaring end-of-input after every sound, and SDL warns of a gap at the
    # join -- which would gap consecutive tones, the sequencing tone has
    # always had. 200 samples at 16 kHz is 12.5 ms, so 300 ms is ample.
    # Both directions, with wide margins so neither depends on when SDL's audio
    # thread happens to run: 8000 bytes at 16 kHz is 250 ms of audio, so it is
    # unambiguously PLAYING 30 ms in and unambiguously finished 600 ms later.
    # The second half is the one that matters -- a resampling stream holds a
    # little input back, so a channel measured by ch-queued would never report
    # empty, snd-wait would spin on it and next-ch would never see it free.
    ch_flush=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n0 value BUF\n: a snd-open drop 8000 allocate drop to BUF AUDIO_S16LE 1 16000 5 ch-format! ;\n: b BUF 8000 5 ch-put 30 ms 5 ch-playing? . ;\n: c 600 ms 5 ch-playing? . next-ch 0 > . 5 ch-wait BUF free drop .\" flush-ok\" snd-close ;\na b c\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_flush" | grep -q -- '-1 0 -1 flush-ok'; then
        printf "  ${GREEN}PASS${NC}  a resampled channel finishes instead of hanging forever\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  resampled channel never finishes\n    Got: %q\n" "$ch_flush"; ((failed++))
    fi

    # ch-put must NOT declare end-of-input, or consecutive sounds on a channel
    # are separated by a gap -- which would break the seamless run of tones
    # that channel 0 exists to preserve. There is no direct way to observe a
    # gap from here, so this pins the side effect instead: flushing releases
    # the bytes a resampling stream holds back, driving the residue to 0.
    # Measured both ways -- 14 bytes without a flush, 0 with one -- so a
    # non-zero residue after playout is the tripwire. Note the obvious test
    # (comparing ch-queued after two tones) detects nothing: it reads 17640
    # either way, because flushing converts data without unqueueing it.
    ch_noflush=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: a snd-open drop AUDIO_S16LE 1 16000 4 ch-format! pad 400 4 ch-put ;\n: b 300 ms 4 ch-queued 0 > . 4 ch-playing? . .\" noflush-ok\" snd-close ;\na b\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_noflush" | grep -q -- '-1 0 noflush-ok'; then
        printf "  ${GREEN}PASS${NC}  ch-put leaves the stream open, so sounds join seamlessly\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ch-put declared end-of-input\n    Got: %q\n" "$ch_noflush"; ((failed++))
    fi

    # --- playing loaded samples (wav.fs) ---
    # The sample is checked in beside this script. Both tests used to load
    # /usr/share/sounds/sound-icons/pipe.wav -- a file from Debian's
    # `sound-icons` package, which the suite never installs and Raspberry Pi OS
    # does not ship. On a machine without it wav-load failed, both wav-play
    # calls returned the same inert channel, and two tests blamed a perfectly
    # good SDL3 for a missing fixture. Nothing here may depend on a file the
    # repo does not carry.
    #
    # sample-16k-mono.wav is 12288 frames of 16-bit mono PCM at 16 kHz --
    # exactly 768 ms, which is the 768 the first test reads back. The rate is
    # deliberately NOT the device's 44100: the format test below can only see
    # wav-play set the channel rate if the sample disagrees with the device.
    play_wav="$REPO_ROOT/tests/sample-16k-mono.wav"

    # A wav plays on a channel; two plays land on different channels and both
    # sound at once; the queued byte count is the sample's own size, which is
    # what proves nothing was converted or copied on the way in.
    wav_play=$(printf 'include %s/wav.fs\ns" %s" wav-load value S\n0 value C1  0 value C2\n: a snd-open drop S wav-play to C1  S wav-play to C2 ;\n: b C1 C2 <> . C1 ch-playing? . C2 ch-playing? . ;\n: c C1 ch-queued S wav-bytes = . S wav-ms . .\" play-ok\" snd-close ;\na b c\nbye\n' "$FORTH_LIB" "$play_wav" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$wav_play" | grep -q -- '-1 -1 -1 -1 768 play-ok'; then
        printf "  ${GREEN}PASS${NC}  wav-play mixes two sounds, queueing the sample untouched\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  wav-play\n    Got: %q\n" "$wav_play"; ((failed++))
    fi
    # wav-play must tell the channel what is coming: the sample is 16 kHz mono
    # 16-bit (format 32784 = 0x8010), against a device side of 44100. Reading
    # the format back is the direct check -- the queued byte count is identical
    # whether or not the format was set, so it cannot catch this.
    wav_fmt=$(printf 'include %s/wav.fs\ns" %s" wav-load value S\n: a snd-open drop tone-ch ch-format@ . . . ;\n: b S 5 wav-play-on 5 ch-format@ . . . ;\n: c 440 50 5 tone-on 5 ch-format@ . . . .\" fmt-ok\" snd-close ;\na b c\nbye\n' "$FORTH_LIB" "$play_wav" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$wav_fmt" | grep -q '44100 1 32784 16000 1 32784 44100 1 32784 fmt-ok'; then
        printf "  ${GREEN}PASS${NC}  wav-play sets the channel format; tone-on sets it back\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  wav-play channel format\n    Got: %q\n" "$wav_fmt"; ((failed++))
    fi

    # A sample that failed to load must not be playable, and must not be
    # mistaken for channel 0.
    wav_null=$(printf 'include %s/wav.fs\n: t snd-open drop 0 wav-play . 0 5 wav-play-on 5 ch-queued . .\" null-ok\" snd-close ; t\nbye\n' "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$wav_null" | grep -q -- '-1 0 null-ok'; then
        printf "  ${GREEN}PASS${NC}  playing a failed load is inert, and is not channel 0\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  wav-play on a null sample\n    Got: %q\n" "$wav_null"; ((failed++))
    fi

    # Every channel word must be a silent no-op with no device open, the same
    # contract tone already had, so a soundless system never aborts.
    ch_closed=$(printf 'include %s/ffi.fs\ninclude %s/sound.fs\n: t 440 100 3 tone-on pad 4 3 ch-put 3 ch-stop snd-stop snd-wait 3 ch-queued . next-ch . depth . .\" closed-ok\" ; t\nbye\n' "$FORTH_LIB" "$FORTH_LIB" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
    if printf '%s' "$ch_closed" | grep -q -- '0 -1 0 closed-ok'; then
        printf "  ${GREEN}PASS${NC}  channel words are no-ops with no device open\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  channel words with no device\n    Got: %q\n" "$ch_closed"; ((failed++))
    fi
fi

# =========================================================================
section "Speech (speech.fs)"
# =========================================================================
# speech.fs synthesizes through flite into memory and queues the samples on a
# channel, so it needs libSDL3 (via sound.fs) AND libflite. Same skip rules as
# the SDL sections; under qemu neither library is in the sysroot.
sp_run() {   # sp_run <forth lines> -> output
    printf 'include %s/ffi.fs\ninclude %s/sound.fs\ninclude %s/speech.fs\n%s\nbye\n' \
        "$FORTH_LIB" "$FORTH_LIB" "$FORTH_LIB" "$1" \
        | SDL_AUDIO_DRIVER=dummy BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1
}
sp_check() { # sp_check <name> <output> <grep pattern>
    if printf '%s' "$2" | grep -q -- "$3"; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Got: %q\n" "$1" "$2"; ((failed++))
    fi
}

if [[ "$FORTH" == *qemu* ]]; then
    printf "  ${YELLOW}SKIP${NC}  speech.fs (no aarch64 libSDL3/libflite in the qemu sysroot)\n"
elif ! "$LDCONFIG" -p 2>/dev/null | grep -q libSDL3; then
    printf "  ${YELLOW}SKIP${NC}  speech.fs (libSDL3 not installed)\n"
elif ! "$LDCONFIG" -p 2>/dev/null | grep -q 'libflite\.so\.1'; then
    printf "  ${YELLOW}SKIP${NC}  speech.fs (libflite not installed)\n"
else
    sp_check "speech-open succeeds, and is idempotent" \
        "$(sp_run ': t snd-open drop speech-open . speech-open . ." sp-ok" ; t')" '0 0 sp-ok'

    # say must actually produce audio, not merely return. The observable is
    # bytes queued on speech's own channel -- and that the channel is NOT
    # channel 0, which belongs to tone.
    sp_check "say queues audio on its own channel" \
        "$(sp_run ': t snd-open drop speech-open drop s" ready player one" say speech-ch ch-queued 0> . speech-ch 0> . talking? . ." said" speech-ch ch-wait ; t')" \
        '-1 -1 -1 said'

    # The bug this caught during development: `dup >r` left the cst_wave on the
    # data stack as well as the return stack, so every say leaked a cell.
    # Junk underneath, so a consumed-too-much defect shows up as well.
    sp_check "say leaves the stack exactly as it found it" \
        "$(sp_run ': t snd-open drop speech-open drop 99 88 77 s" hello" say depth . . . . ." depth-ok" speech-ch ch-wait ; t')" \
        '3 77 88 99 depth-ok'

    # >z copies into one shared 256-byte buffer and aborts past it. say checks
    # first, so an over-long phrase reports about the phrase and consumes its
    # arguments. Built in a buffer because the REPL's input line cannot carry
    # a 250-character literal -- it truncates somewhere past 200.
    sp_check "an over-long phrase is refused, not aborted" \
        "$(sp_run 'create sbuf 300 allot : fill-n 0 do 65 sbuf i + c! loop ; 300 fill-n
: t snd-open drop speech-open drop 99 sbuf 250 say speech-why type ." |" depth . . ." long-ok" ; t')" \
        'phrase too long to say|1 99 long-ok'

    sp_check "a phrase just inside the limit still speaks" \
        "$(sp_run 'create sbuf 300 allot : fill-n 0 do 65 sbuf i + c! loop ; 300 fill-n
: t snd-open drop speech-open drop sbuf 200 say speech-ch ch-queued 0> . ." fit-ok" speech-ch ch-wait ; t')" \
        '-1 fit-ok'

    # Speaking with nothing open is a silent no-op, the contract tone already
    # has, so a machine without speech runs rather than aborting.
    sp_check "say with no speech open is a silent no-op" \
        "$(sp_run ': t 99 s" hello" say depth . . ." closed-ok" ; t')" '1 99 closed-ok'

    # snd-close destroys every stream, and a later snd-open builds new ones and
    # starts handing the same channel NUMBERS out again. Holding speech-ch
    # across that reported success with no device, and left speech sharing a
    # channel with whatever next-ch gave the next caller -- destroying the one
    # property speech-ch exists for. Whole cycle in one test: ready? goes
    # false, open reports the missing device, say stays a silent no-op, and
    # after reopening speech takes a channel that next-ch then does NOT reissue.
    sp_check "speech survives snd-close and a reopen without going stale" \
        "$(sp_run ': t snd-open drop speech-open drop snd-close
speech-ready? . speech-open . 99 s" x" say depth . .
snd-open drop speech-open . next-ch speech-ch = .
s" two" say speech-ch ch-queued 0> . ." cycle-ok" speech-ch ch-wait ; t')" \
        '0 6 1 99 0 0 -1 cycle-ok'

    # Speech's whole reason for holding a channel is that a phrase must never
    # queue behind a sound effect. That only holds if next-ch stops handing the
    # channel out -- it was reissued 3 times in 200 calls before ch-claim.
    sp_check "speech's channel is not reissued to anyone else" \
        "$(sp_run ': probe 0 500 0 do next-ch speech-ch = if 1+ then loop ;
: t snd-open drop speech-open drop probe . ." claim-ok" ; t')" \
        '0 claim-ok'

    # When every channel is busy, next-ch hands back the least recently used
    # one WITHOUT clearing it -- tone-on only queues. So speech could be handed
    # a channel with an effect still on it, and the first phrase would play
    # behind that effect: exactly the thing speech-ch exists to prevent, broken
    # at the moment speech opens. Measured before the fix: 237976 bytes
    # inherited. speech-open now stops the channel it takes over.
    sp_check "speech takes over its channel rather than inheriting a queue" \
        "$(sp_run ': fill snd-channels 1 ?do 220 3000 i tone-on loop ;
: t snd-open drop fill speech-open . speech-ch ch-queued . ." busy-ok" snd-stop ; t')" \
        '0 0 busy-ok'

    # speech-close gives the channel back, and it is the only thing that can:
    # ch-release needs the claim token, which lives inside speech.fs. Both
    # halves are asserted, because either alone could pass while the other was
    # broken -- the channel really returns to rotation (0 hand-outs while open,
    # some after), AND speech goes quiet rather than carrying on with a channel
    # other callers are now being given.
    sp_check "speech-close returns the channel and silences say" \
        "$(sp_run '0 value OLD
: probe 0 300 0 do next-ch OLD = if 1+ then loop ;
: t snd-open drop speech-open drop speech-ch to OLD
probe . speech-close speech-ch . speech-ready? . probe 0> .
99 s" x" say depth . . ." close-ok" ; t')" \
        '0 -1 0 -1 1 99 close-ok'

    # A claim belongs to whoever took it, not to the device, so it OUTLIVES a
    # snd-close/snd-open cycle -- speech keeps the same channel, stays ready,
    # and next-ch still skips it. That is what makes the channel number alone
    # sufficient: nothing invalidates it behind speech's back, so there is
    # nothing to detect. 20 cycles, then speak on the same channel.
    sp_check "a claim outlives repeated device cycles" \
        "$(sp_run '0 value OLD
: cycles 20 0 do snd-close snd-open drop loop ;
: t snd-open drop speech-open drop speech-ch to OLD speech-ready? .
cycles speech-ready? . speech-ch OLD = . next-ch OLD = .
s" ok" say speech-ch ch-queued 0> . ." cycle-ok" speech-ch ch-wait ; t')" \
        '-1 -1 -1 0 -1 cycle-ok'

    # A snd-close/snd-open cycle destroys every stream, clears every claim, and
    # starts reissuing the same channel NUMBERS. A speech-ch kept across that
    # names a channel someone else may now own -- and speech-close would stop
    # audio it never queued and release a claim that is not its. It must only
    # touch the channel while speech-ready? says it is still ours.
    # Asserted from the OTHER caller's side: their sound must survive, and
    # speech must then take a different channel rather than stomping on theirs.
    sp_check "speech-close leaves another caller's channel alone after a reopen" \
        "$(sp_run '0 value THEIRS
: t snd-open drop speech-open drop snd-close snd-open drop
next-ch to THEIRS 220 3000 THEIRS tone-on THEIRS ch-queued 0> .
speech-close THEIRS ch-queued 0> . speech-ch .
speech-open . speech-ch THEIRS = . ." nostomp-ok" snd-stop ; t')" \
        '-1 -1 -1 0 0 nostomp-ok'

    # Closing twice, and opening again afterwards, must both be ordinary.
    sp_check "speech-close is idempotent and reopening works" \
        "$(sp_run ': t snd-open drop speech-open drop speech-close speech-close
speech-open . speech-ch 0> . s" hi" say speech-ch ch-queued 0> . ." recycle-ok" speech-ch ch-wait ; t')" \
        '0 -1 -1 recycle-ok'

    # next-ch answers -1 when every channel is claimed. Claiming that would
    # report success while speech had nowhere to play.
    sp_check "speech reports having no channel rather than taking -1" \
        "$(sp_run ': claim-all snd-channels 0 ?do i ch-claim 2drop loop ;
: t snd-open drop claim-all speech-open . speech-why type ." |" 99 s" x" say depth . . ." exh-ok" ; t')" \
        'no free channel to speak on|1 99 exh-ok'

    sp_check "speech-open without an audio device reports it" \
        "$(sp_run ': t speech-open . speech-why type ." |" ." nodev-ok" ; t')" \
        'no audio device (snd-open first)|nodev-ok'

    sp_check "an unknown voice library is reported, not fatal" \
        "$(sp_run ': t snd-open drop s" libflite_nope.so.1" s" register_nope" speech-voice! speech-open . speech-why type ." |" ." voice-ok" ; t')" \
        'no such voice library|voice-ok'

    # The missing-libflite path cannot be reached natively on a machine that
    # has libflite, so mask the library. Without this the ior-1 branch and the
    # promise that `require speech.fs` never aborts are both untested.
    #
    # Ask ldconfig where the library actually is rather than naming a path.
    # This used to hard-code /lib/x86_64-linux-gnu/libflite.so.1, which does
    # not exist on any other architecture: on ARM64 bwrap failed to bind over
    # a missing file and the test reported that failure as the speech output,
    # so the case went untested on precisely the machines it was not written
    # on. ldconfig is also the RIGHT source, not merely a portable one --
    # speech.fs dlopens the bare SONAME, so the file ldconfig names is by
    # construction the one the loader would have opened.
    flite_so=$("$LDCONFIG" -p 2>/dev/null | awk '/libflite\.so\.1 /{print $NF; exit}')
    if command -v bwrap >/dev/null 2>&1 && [ -n "$flite_so" ]; then
        sp_noflite=$(bwrap --dev-bind / / --bind /dev/null "$flite_so" \
            sh -c "$(declare -f sp_run); FORTH_LIB='$FORTH_LIB'; FORTH='$FORTH'; sp_run ': t snd-open drop speech-open . speech-why type .\" |\" 99 s\" hi\" say depth . . .\" noflite-ok\" ; t'" 2>&1)
        sp_check "no libflite: an ior and a reason, and say stays a no-op" \
            "$sp_noflite" 'no libflite.so.1 on this machine|1 99 noflite-ok'
    elif [ -z "$flite_so" ]; then
        printf "  ${YELLOW}SKIP${NC}  no-libflite path (ldconfig does not name libflite.so.1)\n"
    else
        printf "  ${YELLOW}SKIP${NC}  no-libflite path (needs bwrap to mask the library)\n"
    fi
fi

# =========================================================================
section "WAV decoding (wavcore.fs)"
# =========================================================================
# wavcore.fs is deliberately FFI-free -- no SDL, no audio device -- so these
# run on every architecture, including under qemu where `require sound.fs`
# aborts on dlopen. The fixtures are built in Forth rather than committed as
# binaries, so the bytes under test are visible in this file.
wav_dir="$(mktemp -d)"
wav_forth="${FORTH/.\//$PWD/}"   # absolutize: the test cds into $wav_dir
cat > "$wav_dir/mk.fs" <<'WAVEOF'
require wavcore.fs
create WB 2048 allot   variable WP   variable WN
: b, ( c -- )        WB WP @ + c!  1 WP +! ;
: w, ( x -- )        WB WP @ + w!  2 WP +! ;
: l, ( x -- )        WB WP @ + l!  4 WP +! ;
: tag, ( c-addr u -- ) 0 ?do dup i + c@ b, loop drop ;
: fmt, ( chans bits -- )   \ a fmt chunk for `chans` channels at `bits` bits
    s" fmt " tag,  16 l,
    1 w,                          ( chans bits )
    over w,  44100 l,  88200 l,  2 w,  w,  drop ;
: ffmt, ( chans bits -- )  \ same, but format code 3 (IEEE float)
    s" fmt " tag,  16 l,
    3 w,  over w,  44100 l,  88200 l,  2 w,  w,  drop ;
: pcm24, ( frames chans -- )   \ 3 bytes per sample, little-endian
    * 0 ?do  0 b,  i b,  i b,  loop ;
: data24, ( frames chans -- )  2dup * 3 *  s" data" tag, l,  pcm24, ;
: pcm, ( frames chans -- )  * 0 ?do  i 100 * 1000 -  w,  loop ;
: save-as ( c-addr u -- )  w/o bin create-file drop >r
    WB WP @ r@ write-file drop  r> close-file drop ;
\ a well-formed 16-bit mono file, optionally with junk before fmt and a loop
: start, ( -- )  0 WP !  s" RIFF" tag,  0 l,  s" WAVE" tag, ;
: finish, ( -- ) WP @ 8 -  WB 4 + l! ;      \ patch the RIFF size field
: data, ( frames chans -- )  2dup * 2*  s" data" tag, l,  pcm, ;
: smpl, ( start end -- )
    s" smpl" tag,  60 l,
    0 l, 0 l, 0 l, 60 l, 0 l, 0 l, 0 l,  1 l,  0 l,     \ 36-byte header
    0 l, 0 l,                                    \ cuePointId, loop type
    swap l, l,                                   \ start, end
    0 l, 0 l, ;
: junk, ( -- )  s" LIST" tag,  8 l,  s" INFO" tag,  s" hey" tag, 0 b, ;
: mk-ok      start, 1 16 fmt,  8 1 data, finish,  s" ok.wav" save-as ;
: mk-stereo  start, 2 16 fmt,  8 2 data, finish,  s" st.wav" save-as ;
: mk-junk    start, junk, 1 16 fmt, 8 1 data, finish, s" junk.wav" save-as ;
: mk-loop    start, 1 16 fmt, 2 6 smpl, 8 1 data, finish, s" loop.wav" save-as ;
: mk-badloop start, 1 16 fmt, 6 2 smpl, 8 1 data, finish, s" bad.wav" save-as ;
\ The smpl end point is INCLUSIVE, so on 8 frames the largest legal end is 7;
\ end=8 is already one frame past the audio and must be refused.
: mk-edge    start, 1 16 fmt, 2 7 smpl, 8 1 data, finish, s" edge.wav" save-as ;
: mk-past    start, 1 16 fmt, 2 8 smpl, 8 1 data, finish, s" past.wav" save-as ;
: mk-8bit    start, 1 8 fmt,  8 1 data, finish,  s" b8.wav" save-as ;
: mk-24      start, 1 24 fmt, 8 1 data24, finish, s" b24.wav" save-as ;
: mk-f32     start, 1 32 ffmt, 8 1 data, finish,  s" f32.wav" save-as ;
: mk-f16     start, 1 16 ffmt, 8 1 data, finish,  s" f16.wav" save-as ;
: mk-b12     start, 1 12 fmt,  8 1 data, finish,  s" b12.wav" save-as ;
: mk-nofmt   start, 8 1 data, finish,            s" nofmt.wav" save-as ;
: mk-nodata  start, 1 16 fmt, finish,            s" nodat.wav" save-as ;
: mk-short   0 WP ! s" RIFF" tag, 0 l, finish,   s" tiny.wav" save-as ;
: mk-notriff 0 WP ! s" JUNK" tag, 0 l, s" WAVE" tag, finish, s" nr.wav" save-as ;
: mk-runover start, 1 16 fmt,  s" data" tag, 9999 l,  8 1 pcm, finish,
             s" over.wav" save-as ;
: build  mk-ok mk-stereo mk-junk mk-loop mk-badloop mk-edge mk-past mk-8bit
         mk-24 mk-f32 mk-f16 mk-b12
         mk-nofmt mk-nodata mk-short mk-notriff mk-runover ;
: ? ( c-addr u -- ) wav-load dup 0= if drop wav-why type ."  | " exit then
    dup wav-frames . dup wav-rate . dup wav-chans . dup wav-bits .
    dup wav-float? if ." F " else ." I " then
    dup wav-loop? if dup wav-loop-start . dup wav-loop-end . else ." - " then
    ." | " wav-free ;
: run  build
    s" ok.wav" ?  s" st.wav" ?  s" junk.wav" ?  s" loop.wav" ?  s" bad.wav" ?
    s" edge.wav" ?  s" past.wav" ?
    s" b24.wav" ?  s" f32.wav" ?
    s" b8.wav" ?  s" f16.wav" ?  s" b12.wav" ?  s" nofmt.wav" ?  s" nodat.wav" ?  s" tiny.wav" ?
    s" nr.wav" ?  s" over.wav" ?  s" gone.wav" ?
    ." depth=" depth . ;
run
bye
WAVEOF
wav_out=$( cd "$wav_dir" && BASICFORTH_PATH="$FORTH_LIB" timeout 20 $wav_forth mk.fs 2>&1 )
# Expected, in order: mono 8 frames; stereo 8 frames; junk chunk skipped;
# loop kept; reversed loop dropped; then each refusal by name.
# 24-bit arrives as 32-bit (widened, frame count preserved); float reports F.
wav_want='8 44100 1 16 I - | 8 44100 2 16 I - | 8 44100 1 16 I - | 8 44100 1 16 I 2 6 | 8 44100 1 16 I - | 8 44100 1 16 I 2 7 | 8 44100 1 16 I - | 8 44100 1 32 I - | 4 44100 1 32 F - | 16 44100 1 8 I - |'
wav_want2='wav: need 8, 16, 24 or 32-bit samples'
wav_want3='wav: no fmt chunk'
wav_want4='wav: no data chunk'
wav_want5='wav: too short to be a RIFF file'
wav_want6='wav: not a RIFF file'
wav_want7='wav: a chunk runs past the end of the file'
wav_want8='wav: cannot read the file'
wav_want9='wav: float samples must be 32-bit'
if printf '%s' "$wav_out" | grep -qF "$wav_want" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want2" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want3" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want4" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want5" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want6" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want7" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want8" \
   && printf '%s' "$wav_out" | grep -qF "$wav_want9" \
   && printf '%s' "$wav_out" | grep -qF 'depth=0'; then
    printf "  ${GREEN}PASS${NC}  wav-load decodes, skips unknown chunks, refuses the rest by name\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  wav-load decoding\n    Got: %s\n" "$(echo "$wav_out" | tail -3)"; ((failed++))
fi

# 24-bit is the one depth SDL cannot take, so wavcore widens it to 32-bit --
# LOSSLESSLY, by shifting up 8, which also puts the sign bit where a 32-bit
# sample wants it. The fixture writes bytes (0, i, i) per sample, so sample i
# must come back as (i<<24)|(i<<16): 0, 16842752, 33685504, 50528256.
# Checking the frame count alone would not notice a wrong shift.
wav_widen=$( cd "$wav_dir" && printf 'require wavcore.fs\ns\" b24.wav\" wav-load value S\n: w S wav-data swap 4 * + l@ . ;\nS wav-bits . S wav-frames . 0 w 1 w 2 w 3 w S wav-free depth .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 20 $wav_forth 2>&1 )
if printf '%s' "$wav_widen" | grep -q '32 8 0 16842752 33685504 50528256 0'; then
    printf "  ${GREEN}PASS${NC}  24-bit widens to 32-bit losslessly, sign and all\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  24-bit widening values\n    Got: %s\n" "$(echo "$wav_widen" | tail -2)"; ((failed++))
fi

# wav-from decodes an image already in memory -- the same bytes a file holds.
# It must agree with wav-load exactly, including through the 24-bit widening
# path, which swaps the image for a converted block mid-decode. And it must
# COPY: the sample points into its own block and wav-free releases it, so
# adopting the caller's bytes would free memory the caller still owns. The last
# check reads the source buffer's RIFF tag back after the sample is freed
# (1179011410 = "RIFF" as a little-endian cell). A zero-length image is named
# as such: without that guard it still fails, but through the allocate path,
# reporting "out of memory" for a problem that has nothing to do with memory.
wav_from=$( cd "$wav_dir" && printf 'require wavcore.fs\n0 value RAW  0 value LEN\n: slurp r/o bin open-file drop >r r@ file-size drop drop to LEN LEN allocate drop to RAW RAW LEN r@ read-file drop drop r> close-file drop ;\n: d dup 0= if drop ." X" exit then dup wav-frames . dup wav-bits . dup wav-loop? if dup wav-loop-start . then wav-free ;\ns" b24.wav" slurp\ns" b24.wav" wav-load d  RAW LEN wav-from d\nRAW l@ 1179011410 = . RAW free drop\ns" loop.wav" slurp RAW LEN wav-from d\nRAW 0 wav-from drop wav-why type\nRAW free drop depth .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 20 $wav_forth 2>&1 )
# Each Forth line prints its own output line, so match them separately.
if printf '%s' "$wav_from" | grep -q '8 32 8 32' \
   && printf '%s' "$wav_from" | grep -q -- '-1' \
   && printf '%s' "$wav_from" | grep -q '8 16 2' \
   && printf '%s' "$wav_from" | grep -q 'wav: empty image'; then
    printf "  ${GREEN}PASS${NC}  wav-from decodes an in-memory image, copying it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  wav-from\n    Got: %s\n" "$(echo "$wav_from" | tail -3)"; ((failed++))
fi

# Many load/free cycles must stay correct: the file image is a SECOND heap
# block, so wav-free has two things to release and a mistake there shows up as
# a double-free or a corrupted later load. NOTE this does not detect a plain
# leak -- there is no heap-usage introspection to assert against, and 500
# copies of a 60-byte fixture would not exhaust anything. It is a stability
# check, not a memory-accounting one.
wav_leak=$( cd "$wav_dir" && printf 'require wavcore.fs\n: cyc s" ok.wav" wav-load dup 0= if drop false exit then dup wav-frames 8 <> if wav-free false exit then wav-free true ;\n: many true 500 0 ?do cyc 0= if drop false leave then loop ;\nmany . depth .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 20 $wav_forth 2>&1 )
if printf '%s' "$wav_leak" | grep -q -- '-1 0'; then
    printf "  ${GREEN}PASS${NC}  500 wav load/free cycles stay correct\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  wav load/free cycles\n    Got: %s\n" "$(echo "$wav_leak" | tail -2)"; ((failed++))
fi

# A refused loop must report -1 -1, not the numbers it just refused. Reporting
# the rejected end back would hand a caller the very value that indexes past
# the audio, and "no loop" would answer differently depending on HOW the file
# was wrong (no smpl chunk, reversed range, or out of range).
wav_noloop=$( cd "$wav_dir" && \
    printf 'require wavcore.fs\n: e ( c-addr u -- ) wav-load dup wav-loop-start . dup wav-loop-end . wav-free ;\ns\" ok.wav\" e s\" bad.wav\" e s\" past.wav\" e s\" loop.wav\" e depth .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 20 $wav_forth 2>&1 )
if printf '%s' "$wav_noloop" | grep -q -- '-1 -1 -1 -1 -1 -1 2 6 0'; then
    printf "  ${GREEN}PASS${NC}  a refused loop reports -1 -1, not the value it refused\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  refused loop endpoints\n    Got: %s\n" "$(echo "$wav_noloop" | tail -2)"; ((failed++))
fi

# Accessors on a failed load (0) must be inert rather than dereference null.
wav_null=$(printf 'require wavcore.fs\n0 wav-frames . 0 wav-rate . 0 wav-chans . 0 wav-bytes . 0 wav-data . 0 wav-loop? . 0 wav-free .\" null-ok\" depth .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if printf '%s' "$wav_null" | grep -q '0 0 0 0 0 0 null-ok0'; then
    printf "  ${GREEN}PASS${NC}  wav accessors are inert on a failed load\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  wav accessors on null\n    Got: %s\n" "$(echo "$wav_null" | tail -2)"; ((failed++))
fi

rm -rf "$wav_dir"

# =========================================================================
section "Dynamic Memory (heap)"
# =========================================================================
# ALLOCATE/FREE round-trip: store and read a cell, ior 0 throughout.
assert_contains "ALLOCATE/FREE round-trip" \
    ": t 64 allocate .\" ior=\" . dup 4242 swap ! dup @ .\" val=\" . free .\" f=\" . ; t" \
    "ior=0 val=4242 f=0"
# Zero-size request is rejected with a non-zero ior (no allocation).
assert_contains "ALLOCATE 0 → non-zero ior" \
    ": t 0 allocate .\" z=\" . drop ; t" \
    "z=22"
# RESIZE grows the block and preserves existing contents.
assert_contains "RESIZE preserves contents" \
    ": t 16 allocate drop dup 7 swap ! 256 resize .\" r=\" . dup @ .\" p=\" . free drop ; t" \
    "r=0 p=7"
# An impossibly large request fails cleanly: a-addr 0 and a non-zero ior.
assert_contains "ALLOCATE failure → a-addr 0" \
    ": t 1000000000000000 allocate swap .\" a=\" . 0<> .\" bad=\" . ; t" \
    "a=0 bad=-1"
# FREE / RESIZE of a null pointer (e.g. a failed ALLOCATE's result) must not
# dereference it. FREE reports success (C's free(NULL); lets "free then zero"
# run twice); RESIZE still reports a non-zero ior.
assert_contains "FREE null → success, no fault" \
    ": t 0 free .\" fz=\" . ; t" \
    "fz=0"
# The idiom the above exists for: a cleanup path that runs twice must not fault
# or report an error the second time round.
assert_contains "FREE twice with zeroing → both succeed" \
    "variable p 64 allocate drop p ! : t p @ free .\" a=\" . 0 p ! p @ free .\" b=\" . ; t" \
    "a=0 b=0"
assert_contains "RESIZE null → a-addr 0, non-zero ior" \
    ": t 0 64 resize .\" rz=\" . .\" ra=\" . ; t" \
    "rz=22 ra=0"

# =========================================================================
section "Double-Cell Arithmetic"
# =========================================================================

assert_contains "s>d positive"       "10 s>d . ."                       "0 10"
assert_contains "s>d negative"       ": test -1 s>d . . ; test"         "-1 -1"
assert_contains "um*"                "3 4 um* . ."                      "0 12"
assert_contains "m*"                 ": test -3 4 m* . . ; test"        "-1 -12"
assert_contains "um/mod"             "42 0 10 um/mod . ."               "4 2"
assert_contains "fm/mod positive"    "7 s>d 2 fm/mod . ."               "3 1"
assert_contains "fm/mod negative"    ": test 7 s>d -2 fm/mod . . ; test"  "-4 -1"
assert_contains "sm/rem"             ": test 7 s>d -2 sm/rem . . ; test"  "-3 1"
# */ and */mod round toward zero, as / and /mod do. Each line is the three
# operands, the quotient and the remainder, the ends of the range among them.
smd_cases='variable smd-bad  variable smd-n
: smd ( n1 n2 n3 quot rem -- )  {: a b c q r :}
    1 smd-n +!
    a b c */ q <>  a b c */mod q <> swap r <> or  or
    if 1 smd-bad +! smd-n @ . then ;
7 2 -3 -4 2 smd
-7 2 3 -4 -2 smd
-7 -2 3 4 2 smd
-7 2 -3 4 -2 smd
0 -5 3 0 0 smd
5 0 -3 0 0 smd
-1 1 2 0 -1 smd
1 1 -2 0 1 smd
9223372036854775807 9223372036854775807 9223372036854775807 9223372036854775807 0 smd
-9223372036854775808 -9223372036854775808 -9223372036854775808 -9223372036854775808 0 smd
9223372036854775807 2 -3 -6148914691236517204 2 smd
-9223372036854775808 2 3 -6148914691236517205 -1 smd
-9223372036854775808 9223372036854775807 -9223372036854775808 9223372036854775807 0 smd
9223372036854775807 -9223372036854775808 9223372036854775807 -9223372036854775808 0 smd
9223372036854775807 -1 1 -9223372036854775807 0 smd
-9223372036854775808 1 1 -9223372036854775808 0 smd
-9223372036854775808 -1 3 3074457345618258602 2 smd
9223372036854775807 9223372036854775807 -9223372036854775808 -9223372036854775806 1 smd
.( bad=) smd-bad @ . .( of=) smd-n @ .'
assert_result "*/ and */mod: round toward zero" "$smd_cases" "bad=0 of=18"
assert_result "*/ and */mod: with a factor of 1 they are / and /mod" \
"variable bad
: same ( n d -- )  {: n d :}  n 1 d */ n d / <>  if 1 bad +! then
    n 1 d */mod  n d /mod  rot <> -rot <> or  if 1 bad +! then ;
: all  21 -20 do  8 -7 do  i if j i same then  loop loop ;
all .( bad=) bad @ ."                                           "bad=0"
# A divisor above 2^63 lets the partial remainder reach 65 bits. ARM64 divides
# in a loop and has to keep the 65th; x86-64 has an instruction. Each line is a
# dividend (low cell, high cell), a divisor, and the quotient and remainder.
umd_cases='variable umd-bad  variable umd-n
: umd ( lo hi u quot rem -- )
    >r >r um/mod r> = swap r> = and
    1 umd-n +!  0= if 1 umd-bad +! umd-n @ . then ;
1 18446744073709551614 18446744073709551615 18446744073709551615 0 umd
18446744073709551615 18446744073709551614 18446744073709551615 18446744073709551615 18446744073709551614 umd
0 18446744073709551614 18446744073709551615 18446744073709551614 18446744073709551614 umd
18446744073709551615 9223372036854775807 9223372036854775808 18446744073709551615 9223372036854775807 umd
9223372036854775807 4611686018427387904 9223372036854775808 9223372036854775808 9223372036854775807 umd
18446744073709551615 9223372036854775808 9223372036854775809 18446744073709551615 9223372036854775808 umd
9223372036854775809 4611686018427387905 9223372036854775809 9223372036854775809 9223372036854775808 umd
3122306864379792077 6172839450617283946 9223372036854775809 12345678901234567890 9223372036854775803 umd
18446744073709551607 3 18446744073709551614 3 18446744073709551613 umd
9223372036854775808 13835058055282163711 13835058055282163712 18446744073709551615 4611686018427387904 umd
.( bad=) umd-bad @ . .( of=) umd-n @ .'
assert_result "um/mod: divisors of 2^63 and up" "$umd_cases" "bad=0 of=10"
# The same by multiplying back: a quotient, divisor and remainder make the
# dividend, over 1000 divisors above 2^63 and 1000 of every size.
umd_back='variable sd 1 sd !  variable bad
: rn ( -- u )  sd @ 6364136223846793005 * 1442695040888963407 + dup sd ! ;
: rt ( quot u -- )  {: q d | r :}  rn 0 d um/mod drop to r
    q d um* r 0 d+ d um/mod  q = swap r = and 0= if 1 bad +! then ;
: big   1000 0 do  rn rn 1 63 lshift or rt  loop ;
: any   1000 0 do  rn rn i 63 and rshift 1 or rt  loop ;
big .( big=) bad @ .  0 bad !  any .( any=) bad @ .'
assert_result "um/mod: multiplying back gives the dividend" "$umd_back" "big=0 any=0"

# A quotient that does not fit a cell comes out as its low 64 bits, with the
# true remainder, and a zero divisor gives 0 0. Neither ends the process.
assert_result "a quotient that does not fit a cell: */ and */mod" \
"-9223372036854775808 1 -1 */ .
9223372036854775807 2 1 */mod . .
9223372036854775807 9223372036854775807 -3 */mod . .
-9223372036854775808 -9223372036854775808 -1 */ ."              "-9223372036854775808  ok
-2 0  ok
0 1  ok
0  ok"
assert_result "a quotient that does not fit a cell: um/mod sm/rem fm/mod" \
"5 7 3 um/mod . .
-1 -1 -1 um/mod . .
-1 1 2 sm/rem . .
0 -9223372036854775808 -1 sm/rem . .
5 9223372036854775807 -3 fm/mod . .
5 9223372036854775807 -9223372036854775808 fm/mod . ."          "6148914691236517207 0  ok
1 0  ok
-1 1  ok
0 0  ok
-6148914691236517207 0  ok
1 -9223372036854775803  ok"
assert_result "a zero divisor gives zeros" \
"7 0 / . 7 0 mod . 7 0 /mod . . 7 3 0 */ . 7 3 0 */mod . .
7 0 0 um/mod . . 7 0 0 sm/rem . . -7 -1 0 fm/mod . ."            "0 0 0 0 0 0 0  ok
0 0 0 0 0 0  ok"

# =========================================================================
section "Pictured Numeric Output"
# =========================================================================

assert_result "u. zero"            "0 u."                             "0"
assert_result "u. simple"          "42 u."                            "42"
assert_result "u. large"           "999999 u."                        "999999"
assert_contains ".r right-just"      "42 5 .r"                          "   42"
assert_result ".r narrow"          "100 2 .r"                         "100"
assert_contains ".r negative"       ': test -42 6 .r ; test'           "   -42"
assert_contains ". INT64_MIN"       ': test -9223372036854775808 . ; test'  "-9223372036854775808  ok"
assert_contains "*/mod"              "3 7 2 */mod . ."                  "10 1"
assert_result   "decimal"            ": test decimal 42 . ; test"       "42"

# `#` and `#S` are assembly. The reference below is the Forth definition they
# replaced, so the two are compared digit for digit: every base from 2 to 36,
# over doubles that take each path (zero, one cell, a high cell, the largest
# double, and the edges of a digit). It prints the number of mismatches.
num_ref=': r# swap >r 0 base @ um/mod r> swap >r swap base @ um/mod swap >digit hold r> ;
: r#s begin r# 2dup or 0= until ;
create nb 140 allot  variable nl  variable bad  variable qh  variable ql  variable ch
: miss 1 bad +! ;
: nchk ( lo hi -- ) 2dup <# #s #> dup nl ! nb swap move  <# r#s #> nb nl @ (s=) 0= if miss then ;
: nstep ( lo hi -- ) 2dup <# # qh ! ql ! hld @ c@ ch !  <# r# hld @ c@ ch @ <> if miss then  qh @ <> if miss then  ql @ <> if miss then ;
: nboth ( lo hi -- ) 2dup nchk nstep ;
: .bad decimal bad @ . ." mismatches" ;'
assert_result "#s matches the Forth definition, bases 2-36" "$num_ref
: all 37 2 do i base ! 0 0 nboth 1 0 nboth -1 0 nboth 0 1 nboth -1 -1 nboth 12345 678 nboth i 1- 0 nboth i 0 nboth i dup nboth -1 i 1- nboth loop .bad ; all" "0 mismatches"
# The comparison can fail: a reference whose last digit is always 1 is caught
# for 20, once by the whole number and once by the single step, and not for
# 11, where it happens to be right.
assert_result "#s comparison notices a wrong digit" "$num_ref
: r# r# 49 hld @ c! ; : r#s begin r# 2dup or 0= until ;
: nchk 2dup <# #s #> dup nl ! nb swap move  <# r#s #> nb nl @ (s=) 0= if miss then ;
: nstep 2dup <# # qh ! ql ! hld @ c@ ch !  <# r# hld @ c@ ch @ <> if miss then  qh @ <> if miss then  ql @ <> if miss then ;
: all 20 0 nchk 20 0 nstep 11 0 nchk 11 0 nstep .bad ; all" "2 mismatches"
assert_result "#s zero is one digit"       '0 0 <# #s #> type'                 "0"
assert_result "#s largest double"          '-1 -1 <# #s #> type'               "340282366920938463463374607431768211455"
assert_result "#s largest double, base 36" ': t 36 base ! -1 -1 <# #s #> decimal type ; t'  "F5LXX1ZZ5PNORYNQGLHZMSP33"
assert_result "#s high cell only"          '0 1 <# #s #> type'                 "18446744073709551616"
assert_result "# takes one digit"          ': t 5 1 <# # >r >r 0 0 #> type space r> r> swap u. u. ; t'  "1 1844674407370955162 0"
assert_result "# twice"                    '1 1 <# # # #> type'                "17"
# 128 binary digits fit the buffer, and nothing next to it is damaged.
assert_result "#s largest double, binary"  ': t 2 base ! -1 -1 <# #s #> decimal nip . ; t  42 . hex FF . decimal'  "128 42 FF"
assert_result "#s with hold and sign"      ': t -1234 dup abs 0 <# # # 46 hold #s rot sign #> type ; t'  "-12.34"
# A base that cannot divide still ends: one 0.
assert_result "#s in base 0 and base 1"    ': t 5 0 base ! dup . 1 base ! . decimal 7 . ; t'  "0 0 7"
# A base of 2^64-1: the remainder outgrows a cell part-way (ARM64 long division).
assert_result "# with a huge base"         ': t -1 base ! 0 1 <# # decimal >r >r 0 0 #> type space r> r> swap u. u. ; t'  "1 1 0"

# =========================================================================
section "BASE and Number Formatting"
# =========================================================================

assert_contains "hex output"         'hex #255 . decimal'       "FF"
assert_contains "hex u. output"      'hex #255 u. decimal'      "FF"
assert_result "hex input"          'hex FF . decimal'                            "FF"
# $ parses as hex with the base left DECIMAL, so the answer differs from the
# input text -- the prefix cannot be confused with the base here.
assert_result "hex $ prefix"       '$FF .'                                       "255"
assert_contains "dec # in hex"       'hex #100 . decimal'                         "64"
assert_contains "bin output"         ': bin 2 base ! ; bin #10 . decimal'           "1010"
assert_result "bin % prefix"       '%1010 .'                                      "10"
assert_contains "binary output"      'binary #10 . decimal'                         "1010"
assert_result "binary input"       'binary 1011 decimal .'                        "11"
assert_contains ".s follows BASE"    'binary 110 .s decimal'                        "<1> 110"
assert_contains ".s hex"             '30 hex .s decimal'                            "<1> 1E"
assert_contains ".s decimal format"  '1 2 3 .s'                                     "<3> 1 2 3"
assert_contains ".s empty stack"     '.s'                                           "<0>"
assert_contains "oct output"         ': oct 8 base ! ; oct #255 . decimal'          "377"
assert_contains "$ prefix decimal"   '$FF .'                                        "255"
assert_contains "# prefix hex"       'hex #255 . decimal'         "FF"
assert_contains "base restore"       'hex #42 . decimal 42 .'    "2A 42"

# =========================================================================
section "Batch 1: Simple Core Words"
# =========================================================================

# LSHIFT / RSHIFT
assert_contains "lshift"            '1 4 lshift .'                        "16"
assert_result "lshift zero"       '42 0 lshift .'                       "42"
assert_contains "rshift"            '256 4 rshift .'                      "16"
assert_result "rshift zero"       '42 0 rshift .'                       "42"

# 2* / 2/
assert_contains "2*"                '21 2* .'                             "42"
assert_contains "2/ positive"       '42 2/ .'                             "21"
assert_contains "2/ negative"       '-7 2/ .'                             "-4"
assert_result "2/ -1"             '-1 2/ .'                             "-1"

# U<
assert_contains "u< true"           '3 10 u< .'                          "-1"
assert_result "u< false"          '10 3 u< .'                          "0"
assert_result "u< equal"          '5 5 u< .'                           "0  ok"
assert_result "u< unsigned"       '-1 1 u< .'                          "0  ok"
assert_result "u< wrap other"     '1 -1 u< .'                          "-1  ok"
assert_result "u>= less"          '4 5 u>= .'                          "0  ok"

# <= / >= / U<= / U>=  (extensions, not Forth 2012 CORE)
# The interesting cases are the ones a naive `a b - 0<` would get wrong:
# equal operands, and the signed pair that overflows on subtraction.
assert_result "<= less"           '4 5 <= .'                           "-1"
assert_result "<= equal"          '5 5 <= .'                           "-1"
assert_result "<= greater"        '5 4 <= .'                           "0"
assert_result ">= less"           '4 5 >= .'                           "0"
assert_result ">= equal"          '5 5 >= .'                           "-1"
assert_result ">= greater"        '5 4 >= .'                           "-1"
assert_result "<= negative"       '-5 -4 <= .'                         "-1"
assert_result ">= negative"       '-4 -5 >= .'                         "-1"
assert_result "<= zero cross"     '-1 0 <= .'                          "-1"
assert_result ">= zero cross"     '0 -1 >= .'                          "-1"
# MAX = -1 1 rshift, MIN = 1 63 lshift.  MAX-MIN overflows a signed cell,
# so these fail for any implementation that subtracts and tests the sign.
assert_result "<= max/min"        '-1 1 rshift 1 63 lshift <= .'       "0"
assert_result "<= min/max"        '1 63 lshift -1 1 rshift <= .'       "-1"
assert_result ">= max/min"        '-1 1 rshift 1 63 lshift >= .'       "-1"
assert_result ">= min/max"        '1 63 lshift -1 1 rshift >= .'       "0"
assert_result "<= min/min"        '1 63 lshift dup <= .'               "-1"
assert_result ">= max/max"        '-1 1 rshift dup >= .'               "-1"
assert_result "u<= less"          '4 5 u<= .'                          "-1"
assert_result "u<= equal"         '5 5 u<= .'                          "-1"
assert_result "u<= greater"       '5 4 u<= .'                          "0"
assert_result "u>= equal"         '5 5 u>= .'                          "-1"
assert_result "u>= greater"       '5 4 u>= .'                          "-1"
assert_result "<> negative"       '-4 -5 <> .'                         "-1  ok"
assert_result "<> negative equal" '9 -5 -5 <> . .'                     "0 9  ok"
assert_result "<> max/min"        '-1 1 rshift 1 63 lshift <> .'       "-1  ok"
assert_result "<> min/min"        '1 63 lshift dup <> .'               "0  ok"
assert_result "<> underflow"      '5 <>'                               "underflow"
assert_result "0<> negative"      '-42 0<> .'                          "-1  ok"
assert_result "0<> min"           '1 63 lshift 0<> .'                  "-1  ok"
assert_result "0<> max"           '-1 1 rshift 0<> .'                  "-1  ok"
assert_result "0<> underflow"     '0<>'                                "underflow"
assert_result "0> min"            '1 63 lshift 0> .'                   "0  ok"
assert_result "0> max"            '-1 1 rshift 0> .'                   "-1  ok"
assert_result "0> leaves the rest" '9 7 0> . .'                        "-1 9  ok"
assert_result "0> underflow"      '0>'                                 "underflow"
# Compiled into a definition, where core.fs and user code meet them.
assert_result "<> 0<> 0> compiled" \
    ': t 2dup <> . drop dup 0<> . 0> . ;  -3 4 t 0 0 t 6 6 t'          "-1 -1 0 0 0 0 0 -1 -1  ok"
# -1 is the largest unsigned value, so u<= and <= must disagree here.
assert_result "<= vs u<= signed"  '-1 1 <= .'                          "-1"
assert_result "u<= unsigned"      '-1 1 u<= .'                         "0"
assert_result "u<= wrap other"    '1 -1 u<= .'                         "-1"
assert_result "u>= unsigned"      '-1 1 u>= .'                         "-1"
assert_result "u<= zero"          '0 -1 u<= .'                         "-1"
assert_result "u>= zero"          '0 0 u>= .'                          "-1"
# Each new primitive must agree with the slow form it replaces, over a value
# set that spans both signed and unsigned boundaries.  0 mismatches expected.
assert_result "cmp differential" \
    'create CV 1 63 lshift , -2 , -1 , 0 , 1 , 2 , -1 1 rshift ,
     variable CBAD  : cv cells CV + @ ;  : ck = 0= if 1 CBAD +! then ;
     : sweep 7 0 do 7 0 do
         j cv i cv <=  j cv i cv > 0=          ck
         j cv i cv >=  j cv i cv < 0=          ck
         j cv i cv u<= j cv i cv swap u< 0=    ck
         j cv i cv u>= j cv i cv u< 0=         ck
       loop loop ;  sweep CBAD @ . ." mismatched"'          "0 mismatched"

# +!
assert_contains "+!"                'variable x 10 x ! 5 x +! x @ .'    "15"
assert_result "+! negative"       'variable x 10 x ! -15 x +! x @ .'   "-5  ok"
assert_result "+! leaves the rest" '7 variable x 10 x ! 5 x +! .s'     "<1> 7"
assert_result "+! underflow"      'variable x x +!'                    "underflow"

# 2! / 2@
assert_contains "2! 2@"             'variable p 8 allot 10 20 p 2! p 2@ . .' "20 10"
# Each half against plain @ and !, so an order wrong in both cannot cancel out.
assert_result "2! cell order"     'create p 2 cells allot 10 20 p 2! p @ . p cell+ @ .' "20 10"
assert_result "2@ cell order"     'create p 10 , 20 , p 2@ .s'         "<2> 20 10"
assert_result "2! leaves the rest" 'create p 2 cells allot 7 10 20 p 2! .s' "<1> 7"
assert_result "2! underflow"      'create p 2 cells allot 1 p 2!'      "underflow"
assert_result "2@ underflow"      '2@'                                 "underflow"

# CHAR+ / CHARS
assert_contains "char+"             '100 char+ .'                         "101"
assert_result "chars"             '10 chars .'                          "10"

# FILL
assert_contains "fill"              'create buf 5 allot buf 5 65 fill buf 5 type' "AAAAA"
assert_result "fill zero len"     'create b2 3 allot b2 0 65 fill 42 .'  "42"

# MOVE
assert_contains "move non-overlap"  'create s 3 allot create d 3 allot s 3 65 fill s d 3 move d 3 type' "AAA"
assert_result "move zero len"     '1 2 0 move 42 .' "42"
# Overlapping MOVE must be memmove-safe (regression: the overlap copy direction
# was inverted, smearing bytes — see TODO Known Bugs). Buffer holds "ABCDE".
assert_contains "move overlap right" 'create mr 6 allot 65 mr c! 66 mr 1+ c! 67 mr 2 + c! 68 mr 3 + c! 69 mr 4 + c! mr mr 1+ 4 move mr 5 type' "AABCD"
assert_contains "move overlap left"  'create ml 6 allot 65 ml c! 66 ml 1+ c! 67 ml 2 + c! 68 ml 3 + c! 69 ml 4 + c! ml 1+ ml 4 move ml 5 type' "BCDEE"
assert_contains "move zero balance"  'create mz 2 allot mz mz 1+ 0 move depth 0 = .' "-1"

# ALIGN / ALIGNED
assert_contains "aligned"           '1 aligned .'                        "8"
assert_result "aligned 8"         '8 aligned .'                        "8"
assert_contains "aligned 9"         '9 aligned .'                        "16"

# CHAR
assert_contains "char"              'char A .'                           "65"
assert_contains "char space"        'char X .'                           "88"

# =========================================================================
section "Compiler Words"
# =========================================================================

# STATE
assert_contains "state interpret"   'state @ .'                          "0"
assert_contains "state addr"        ': test state @ ; test .'            "0"

# [ and ]
assert_result "[ ] inline"        ': test [ 42 ] literal ; test .'    "42"

# LITERAL
assert_result "literal"           ': five [ 5 ] literal ; five .'     "5"

# [']
assert_contains "['] execute"       ": test ['] dup execute ; 7 test . ." "7 7"

# [CHAR]
assert_contains "[char]"            ': test [char] A ; test .'          "65"

# EXIT
assert_result "exit early"        ': test 1 . exit 2 . ; test'        "1"

# POSTPONE immediate word
assert_result "postpone if"       ': my-if postpone if ; immediate : test 1 my-if 42 . then ; test' "42"

# POSTPONE non-immediate word
assert_contains "postpone dup"      ': my-dup postpone dup ; immediate : test my-dup ; 7 test . .' "7 7"

# =========================================================================
section "GETENV (process environment)"
# =========================================================================
# getenv borrows a pointer INTO the environment rather than copying, so these
# also check it hands back the right LENGTH — a strlen that ran off the end
# would still print the value and then some.
ge_run() {   # <forth> -> output, with a controlled environment
    printf '%s\n' "$1" | env FOO=bar EMPTY= PATHOLOGICAL=1 \
        BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1
}
ge_check() {
    if printf '%s' "$2" | grep -q -- "$3"; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Got: %q\n" "$1" "$2"; ((failed++))
    fi
}
ge_check "getenv reads a set variable"      "$(ge_run 's" FOO" getenv type')" "^bar ok"
ge_check "getenv gives the exact length"    "$(ge_run 's" FOO" getenv nip .')" "^3  ok"
ge_check "getenv on an unset name gives 0"  "$(ge_run 's" NOSUCHVAR" getenv nip .')" "^0  ok"
ge_check "getenv on an empty value gives 0" "$(ge_run 's" EMPTY" getenv nip .')" "^0  ok"
# Both are length 0, and the ADDRESS is what separates them: 0 for unset, a
# real pointer for a variable set to the empty string. Pinned because it is
# the whole reason this word needs no flag — and because documenting the
# opposite is exactly the mistake that got caught here.
ge_check "getenv: unset gives a NULL address" \
    "$(ge_run 's" NOSUCHVAR" getenv drop 0<> .')" "^0  ok"
ge_check "getenv: empty-but-set gives a real address" \
    "$(ge_run 's" EMPTY" getenv drop 0<> .')" "^-1  ok"
ge_check "getenv takes an empty name as unset" "$(ge_run 's" " getenv nip .')" "^0  ok"
# The '=' check is the whole difference between a lookup and a prefix match:
# without it "PAT" would answer with PATHOLOGICAL's value, and "PATH" would
# shadow it too. Both directions are tested because only one of them is
# obvious from reading the code.
ge_check "getenv does not match a name PREFIX" "$(ge_run 's" PAT" getenv nip .')" "^0  ok"
ge_check "getenv matches the whole name exactly" \
    "$(ge_run 's" PATHOLOGICAL" getenv type')" "^1 ok"
ge_check "getenv leaves the stack balanced" \
    "$(ge_run 's" FOO" getenv 2drop s" NOPE" getenv 2drop depth .')" "^0  ok"

# STARTUP reads its own five variables through the same platform_getenv, so
# the exact-name rule has to hold there too — not just for the Forth word.
# BASICFORTH_DOCSX starts with BASICFORTH_DOCS and must be ignored; a prefix
# match would silently accept it and point the help system somewhere else.
# timeout 30: `help` scans the docs directory and reads a page, which takes
# ~9 s under the qemu aarch64 run where a plain startup takes well under 1.
ge_docs=$(printf 'help getenv\nbye\n' \
    | env -u BASICFORTH_DOCS BASICFORTH_DOCSX="$REPO_ROOT/docs/Language-Reference" \
          BASICFORTH_PATH="$FORTH_LIB" timeout 30 $FORTH 2>&1)
ge_check "startup does not mistake BASICFORTH_DOCSX for BASICFORTH_DOCS" \
    "$ge_docs" "BASICFORTH_DOCS not set"
ge_docs2=$(printf 'help getenv\nbye\n' \
    | env BASICFORTH_DOCS="$REPO_ROOT/docs/Language-Reference" BASICFORTH_PATH="$FORTH_LIB" \
          timeout 30 $FORTH 2>&1)
ge_check "startup still reads BASICFORTH_DOCS itself" "$ge_docs2" "^Scripting:"

# =========================================================================
section "System Words"
# =========================================================================

# >BODY — meaningful for CREATEd words only.  A created word stores a POINTER
# to its data field and >body follows it; a value or a constant keeps its number
# in that cell and a colon word has none, so >body hands back a plausible NUMBER
# that is not an address (@ on it faults).  The standard leaves those cases undefined
# and gforth answers differently — it returns a real address for every word,
# which it can because its bodies sit at a fixed offset from the xt and ours
# do not.  Pinned here so the divergence is a decision, not a surprise.
assert_contains ">body"              "create myvar 8 allot ' myvar >body myvar = ." "-1"
assert_result ">body: create follows the pointer" \
    "create cx 5 , ' cx >body @ ."                       "5"
assert_result ">body: variable is its own data field" \
    "variable vv ' vv >body vv = ."                      "-1"
assert_result ">body: a value yields its CONTENTS, not an address" \
    "99 value val ' val >body ."                         "99"
assert_result ">body: a constant likewise" \
    "42 constant kk ' kk >body ."                        "42"

# >IN — reflects the parse offset into the current line. For the fixed input
# ">in @ .", >in has advanced past ">in @" (to column 5) when @ runs.
assert_contains ">in"                '>in @ .'                          "5"

# SOURCE
assert_result "source"             ': test source nip ; test .'      ""

# ABORT
assert_contains "abort recovers"     '1 2 abort 3 .'                   "> "

# ABORT"
assert_result   'abort" true'        ': test true abort" oops" ; test' "oops"
assert_result   'abort" false'       ': test false abort" oops" 42 ; test .' "42"

# ABORT" OUTSIDE a definition.  It is IMMEDIATE, so with no interpreting
# branch it used to RUN at the prompt: POSTPONE its code into the dictionary
# where nothing would call it, and return -- no message, no abort, and the
# flag left on the stack.  That last part is what made it dangerous rather
# than merely useless: `allocate abort" ..." value buf` bound the IOR and
# orphaned the address, so the next store went to whatever 0 points at.
# assert_result throughout: every expectation here also appears in the input.
assert_result 'abort" interpreting, true flag, prints'  \
    '-1 abort" interp-boom"'                            "interp-boom"
assert_result 'abort" interpreting, true flag, aborts the line'  \
    "$(printf '1 2 -1 abort" x" 3 4\ndepth .')"         "0"
assert_result 'abort" interpreting, false flag, eats the flag'  \
    '0 abort" nope" depth .'                            "0"
assert_result 'abort" interpreting, false flag, emits no code'  \
    'here 0 abort" nope" here = .'                      "-1"
# The whole reason this matters: the everyday allocate idiom at a file's top
# level.  Broken, this bound 0 and left the address behind (0 1).
assert_result 'abort" interpreting binds allocate address, not ior'  \
    '64 allocate abort" oom" value b1  b1 0<> . depth .'  "-1 0"
# The message has to pay the owed newline like every other error; without the
# cr it ran straight into the next prompt ("oops> ").  The following line's
# output can only start a line of its own if the newline was paid.
assert_result 'abort" message ends the line'  \
    "$(printf ': t -1 abort" oops" ;\nt\n." tail" cr')"  "$(printf 'oops\ntail')"

# >NUMBER
assert_contains ">number simple"     ': test 0 0 s" 123" >number 2drop . . ; test'  "0 123"
assert_contains ">number hex"        ': test hex 0 0 s" FF" >number 2drop . . decimal ; test' "0 FF"
assert_result ">number partial"    ': test 0 0 s" 12xy" >number nip . 2drop ; test'   "2"

# ENVIRONMENT?
assert_contains "environment?"       ': et s" test" environment? . ; et'  "0"

# =========================================================================
section "Core Extension Words"
# =========================================================================

# 0>
assert_contains "0> positive"       '5 0> .'                            "-1"
assert_result "0> zero"           '0 0> .'                            "0"
assert_result "0> negative"       '-3 0> .'                           "0"

# U>
assert_contains "u> true"           '10 3 u> .'                         "-1"
assert_result "u> false"          '3 10 u> .'                         "0"

# WITHIN
assert_contains "within true"       '5 3 10 within .'                   "-1"
assert_result "within false"      '2 3 10 within .'                   "0"
assert_contains "within edge lo"    '3 3 10 within .'                   "-1"
assert_result "within edge hi"    '10 3 10 within .'                  "0"

# ERASE
assert_contains "erase"             'create buf 3 allot buf 3 65 fill buf 2 erase buf c@ .' "0"

# U.R
assert_contains "u.r"               '42 5 u.r'                          "   42"

# U.0R — same field, zeros for padding
assert_contains "u.0r pads"         '42 6 u.0r'                         "000042"
assert_contains "u.0r zero"         '0 4 u.0r'                          "0000"
assert_result "u.0r exact fit"    '4242 4 u.0r'                       "4242"
assert_result "u.0r overflows"    '255 2 u.0r'                        "255"
assert_result "u.0r width 0"      '7 0 u.0r'                          "7"
assert_contains "u.0r unsigned"     '-1 4 u.0r'         "18446744073709551615"
# follows BASE, and leaves it alone (the classic bug in this family)
assert_contains "u.0r hex color"    'hex FF00 6 u.0r decimal'           "00FF00"
assert_contains "u.0r binary row"   'binary #60 #8 u.0r decimal'        "00111100"
assert_contains "u.0r keeps base"   'hex FF 4 u.0r decimal space base @ .' "00FF 10"
assert_contains "u.0r stack clean"  '42 6 u.0r space depth .'           "000042 0"

# UNUSED
assert_contains "unused"            'unused 0 > .'                      "-1"

# CASE/OF/ENDOF/ENDCASE
assert_result "case 1"            ': test case 1 of 10 endof 2 of 20 endof 0 swap endcase ; 1 test .' "10"
assert_result "case 2"            ': test case 1 of 10 endof 2 of 20 endof 0 swap endcase ; 2 test .' "20"
assert_result "case default"      ': test case 1 of 10 endof 2 of 20 endof 0 swap endcase ; 3 test .' "0"

# .(
assert_result   "dot-paren"         '.( hello)'                         "hello"
assert_result ".(: one space ends the name, a second is text" \
"7 . .( hello)
7 . .(  hello)
: t 1 .( now) drop ; .( )
: two ['] .( execute ['] .( execute ; two a) b)"                "7 hello ok
7  hello ok
now ok
a b ok"

# =========================================================================
section "Batch 1: Core Extension Words"
# =========================================================================

# PARSE-NAME
assert_result "parse-name"           'parse-name hello type'              "hello"

# PARSE
assert_result "parse delim"          '41 parse hello) type'               "hello"
# WORD takes its delimiter: it skips the ones in front, stops at the next one,
# and leaves >IN past it. `[...]` shows where the counted string ends.
wd=': [w] ( c-addr -- )  [char] [ emit count type [char] ] emit ;'
assert_result "word: a quote, with spaces inside" "$wd
char \" word GS3 GOODBYE\" [w]"                                "[GS3 GOODBYE]"
assert_result "word: one space ends the name, a second is text" "$wd
char \" word  two\" [w]"                                        "[ two]"
assert_result "word: in a word whose name ends in the delimiter" "$wd
: z\" [char] \" word [w] ;
z\" one two\" 6 ."                                               "[one two]6"
assert_result "word: skips leading delimiters, then the next word" "$wd
: w2 [char] , word [w] ;
w2 ,,,a b, w2 d,w2 ,,e"                                         "[a b][d][e]"
assert_result "word: called twice by one word" "$wd
: w3 2 0 do [char] , word [w] loop ; w3 a b,,c d,5 ."           "[a b][c d]5"
assert_result "word: the rest of the line goes on" "$wd
char , word a,5 . [w]"                                          "5 [a]"
assert_result "word: no closing delimiter" "$wd
: w2 [char] , word [w] ; w2 a b c"                              "[a b c]"
assert_result "word: nothing left on the line" "$wd
: w2 [char] , word [w] ; w2"                                    "[]"
assert_result "word: only delimiters left" "$wd
: w2 [char] , word [w] ; w2 ,,,"                                "[]"
assert_result "word: a space after the first delimiter is text" "$wd
: w3 2 0 do [char] , word [w] loop ; w3 a b, c d,5 ."          "[a b][ c d]5"
assert_result "word: so is one that >IN was moved to" "$wd
: w4 3 >in +! [char] , word [w] ; w4 ab cd,"                    "[ cd]"
assert_result "word: the space that ends a name parse-word read is not" "$wd
: w5 parse-word type [char] , word [w] ; w5 ab  cd,"            "ab[ cd]"
assert_result "word: nor the one after its own name, after an evaluate" "$wd
: w6 s\" 1 drop\" evaluate [char] , word [w] ; w6  ab,"         "[ ab]"
assert_result "word: ...or a throw out of one" "$wd
: x9 9 throw ;  : ev s\" x9\" evaluate ;
: w7 ['] ev catch . [char] , word [w] ; w7  ab,"                "9 [ ab]"
wd_inc="$(mktemp)"
printf '1 drop\n\n2 drop\n' > "$wd_inc"
assert_result "word: ...or a file it loads" "$wd
: w8 s\" $wd_inc\" included [char] , word [w] ; w8  ab,"        "[ ab]"
rm -f "$wd_inc"
assert_result "word: ...or a buffer of lines it runs" "$wd
: w9 s\" 1 drop\" (evaluate-lines) [char] , word [w] ; w9  ab,"  "[ ab]"
# From a file, because a tab typed at the prompt asks for completion.
wd_file="$(mktemp)"
printf '%s\nbl word\t \tfoo\t7 . [w]\n: w2 [char] , word [w] ;\nw2\ta b, w2\n8 .\n' "$wd" > "$wd_file"
assert_result "word: tabs, and the end of a line, in a file" \
    "s\" $wd_file\" included"                                    "7 [foo][a b][]8"
rm -f "$wd_file"
# The contrast with parse-name directly above: parse-name SKIPS leading spaces,
# PARSE does not. So a space-delimited PARSE stops on the space that separates
# the calling word from what follows, and takes nothing -- the `42` here is text
# that IS available and still is not parsed, which is what rules out "length 0
# because the line had ended". It then executes normally, so the line stays
# clean and the 0 is the only thing under test.
#
# This asserted "hello" until 2026-08-18 and was matching the `? hello` error
# that proves the opposite -- the leftover word being undefined. It had never
# tested anything. Found by flagging matches that occur ONLY inside an error
# line, which is the same trap the `hex input` test fell into.
assert_result "parse space takes nothing (PARSE keeps leading delimiters)" \
                                     ': t 32 parse nip . ; t 42 drop'    "0  ok"
assert_result "parse no delim"       '41 parse hello
type'                 "hello"

# SOURCE-ID: 0 at the prompt, -1 inside EVALUATE, and a file id -- neither of
# those -- inside a file. It answered 0 inside a file until 2026-12-14, so it
# could not tell a load from typing, which is most of what the word is for.
# assert_result throughout: each expected text is something only the
# interpreter prints, never part of the echoed input.
assert_result "source-id is 0 at the prompt" \
    'source-id . ." sid-prompt"'                           "0 sid-prompt"
assert_result "source-id is -1 inside evaluate" \
    ': t s" source-id ." evaluate ." sid-eval" ; t'        "-1 sid-eval"

sid_dir="$(mktemp -d)"
# "a file id": not 0 and not -1. The flag is what is printed, so the test does
# not depend on what the id happens to be.
printf 'source-id dup 0<> swap -1 <> and . ." in-file" cr\n' > "$sid_dir/one.fs"
printf 'source-id outer <> . ." differs-from-parent" cr\n'   > "$sid_dir/child.fs"
# Every way the answer changes inside one file, and comes back: a nested file,
# then an evaluate, each followed by "am I this file again?".
printf '%s\n' \
    'source-id value outer' \
    "include $sid_dir/child.fs" \
    'source-id outer = . ." back-after-include" cr' \
    's" source-id ." evaluate ." in-eval" cr' \
    'source-id outer = . ." back-after-eval" cr' > "$sid_dir/two.fs"
printf 'source-id drop\nnosuchword\n'  > "$sid_dir/bad.fs"
printf 'source-id drop\n-1 throw\n'    > "$sid_dir/throws.fs"

assert_result "source-id is a file id inside an included file" \
    "include $sid_dir/one.fs"                              "-1 in-file"
assert_result "source-id is 0 again after the file" \
    "include $sid_dir/one.fs
source-id . .\" sid-after\""                               "0 sid-after"
sid_two=$(run_forth "include $sid_dir/two.fs" | sed '/^> /d')
if printf '%s' "$sid_two" | grep -q -- '^-1 differs-from-parent' \
   && printf '%s' "$sid_two" | grep -q -- '^-1 back-after-include' \
   && printf '%s' "$sid_two" | grep -q -- '^-1 in-eval' \
   && printf '%s' "$sid_two" | grep -q -- '^-1 back-after-eval'; then
    printf "  ${GREEN}PASS${NC}  source-id nests: a file in a file, an evaluate in a file, and back each time\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  source-id nesting\n    Got: %q\n" "$sid_two"; ((failed++))
fi
assert_result "source-id is a file id in a file included from evaluate" \
    ": t s\" include $sid_dir/one.fs\" evaluate ; t"       "-1 in-file"
# A file named on the command line never passes through the Forth `included`
# wrapper: the path that fooled two earlier "am I loading?" gates.
sid_cli=$(BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$sid_dir/one.fs" </dev/null 2>&1)
if printf '%s' "$sid_cli" | grep -q -- '^-1 in-file'; then
    printf "  ${GREEN}PASS${NC}  source-id is a file id in a file named on the command line\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  source-id in a command-line file\n    Got: %q\n" "$sid_cli"; ((failed++))
fi

# Back at the prompt it is 0 however the evaluate or the load ended. Each of
# these left it wrong: an uncaught throw inside evaluate left -1 for the rest
# of the session, and on x86 a failed evaluate left whatever the last call put
# in a scratch register (it read 10). `keep` tests source-id for 0, so either
# one silently switched `keep` off until the session ended.
assert_result "source-id is 0 after a throw inside evaluate" \
    ': t s" -1 throw" evaluate ; t
source-id . ." sid-thrown"'                                "0 sid-thrown"
# The trailing `bye` is load-bearing in the next one: what the register held
# was left over from reading input, and it read 0, hiding the bug, when the
# source-id line was the last thing on stdin.
assert_result "source-id is 0 after an evaluate that failed" \
    ': t s" nosuchword" evaluate ; t
source-id . ." sid-failed"
bye'                                                       "0 sid-failed"
assert_result "source-id is 0 after a caught evaluate" \
    ': t s" nosuchword" evaluate ; '"'"' t catch drop
source-id . ." sid-caught"
bye'                                                       "0 sid-caught"
assert_result "source-id is 0 after a file that failed" \
    "include $sid_dir/bad.fs
source-id . .\" sid-badfile\""                             "0 sid-badfile"
assert_result "source-id is 0 after a file that threw" \
    "include $sid_dir/throws.fs
source-id . .\" sid-threwfile\""                           "0 sid-threwfile"
rm -rf "$sid_dir"

# A file that redefines a word from somewhere else says so, on stderr:
#     dice.fs:3: redefined seed (was built in)
#     other.fs:1: redefined helper (was in dice.fs)
# Until 2026-12-14 the `redefined` note was prompt-only, so a library could
# shadow a core word in silence: `: seed` in a dice library replaced the
# built-in for everything loaded after it.
# Each run keeps stdout and stderr apart. The expected stderr is compared
# WHOLE, so a second, unwanted line fails as surely as a missing one; and each
# "stays silent" case also checks stdout for something only a completed load
# prints, because a load that never happened is silent too.
rd_dir="$(mktemp -d)"
rd_forth="${FORTH/.\//$PWD/}"
rd_run() {   # rd_run <input> [args...]  ->  rd_out, rd_err
    rd_out=$( cd "$rd_dir" && printf '%s\n' "$1" \
        | BASICFORTH_SESSION="${rd_session:-0}" BASICFORTH_PATH="$FORTH_LIB" \
          timeout 10 $rd_forth "${@:2}" 2>"$rd_dir/err" )
    rd_err=$(cat "$rd_dir/err")
}
rd_expect() {   # rd_expect <name> <expected stderr> [<text stdout must hold>]
    if [ "$rd_err" = "$2" ] && { [ -z "${3:-}" ] || printf '%s' "$rd_out" | grep -qF -- "$3"; }; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    stderr: %q\n    stdout: %q\n" "$1" "$rd_err" "$rd_out"; ((failed++))
    fi
}
printf '%s\n' '\ a library' ': helper 1 ;' ': seed 7 ;' ': helper 2 ;'  > "$rd_dir/dice.fs"
printf '%s\n' ': helper 3 ;'                                          > "$rd_dir/other.fs"
printf '%s\n' ': q1 1 ;' ': q1 2 ;' 'q1 . .( quiet-loaded) cr'        > "$rd_dir/quiet.fs"
printf '%s\n' '' '' ': pad 1 ;'                                       > "$rd_dir/inner.fs"
printf '%s\n' 'include inner.fs' ': seed 1 ;'                         > "$rd_dir/outer.fs"
printf '%s\n' '1 (redef-quiet) !' ': seed 1 ;' '.( meant-loaded) cr'  > "$rd_dir/meant.fs"

rd_run 'include dice.fs
seed . ." rd-after"'
rd_expect "a file redefining a built-in word says so, with its line" \
    'dice.fs:3: redefined seed (was built in)'                 '7 rd-after'
if printf '%s' "$rd_out" | grep -q 'redefined'; then
    printf "  ${RED}FAIL${NC}  the load-time note stays off stdout\n    Got: %q\n" "$rd_out"; ((failed++))
else
    printf "  ${GREEN}PASS${NC}  the load-time note stays off stdout\n"; ((passed++))
fi
rd_run 'include dice.fs
include other.fs
helper . ." rd-after"'
rd_expect "a file redefining another file's word names that file" \
    'dice.fs:3: redefined seed (was built in)
other.fs:1: redefined helper (was in dice.fs)'                 '3 rd-after'
rd_run 'include outer.fs
.( rd-nested)'
# The inner file's name comes out as a full path, as it does in a load error:
# an `include` inside a file is resolved beside that file before it is opened.
rd_expect "nested loads: each note names its own file and line" \
    "$rd_dir/inner.fs:3: redefined pad (was built in)
outer.fs:2: redefined seed (was built in)"                     'rd-nested'
rd_run '' dice.fs
rd_expect "a file named on the command line is checked too" \
    'dice.fs:3: redefined seed (was built in)'

# What stays silent.
rd_run '.( rd-booted)'
rd_expect "core.fs at boot redefines built-in words without a note" ''  'rd-booted'
rd_run 'include quiet.fs
include quiet.fs'
rd_expect "a file's own words, and a reload of it, stay silent"     ''  '2 quiet-loaded'
rd_run ': q1 9 ;
include quiet.fs'
rd_expect "a file redefining a word typed at the prompt stays silent" '' '2 quiet-loaded'
rd_run 'include meant.fs'
rd_expect "(redef-quiet) is honored inside a file"                 ''  'meant-loaded'
# Saving typed work to a module and loading it back: every word in the file
# already exists, and none of it is news.
rd_session=1
rd_run ': dbl dup + ;
: tri dup dup * * ;
save mod.fs
include mod.fs
3 dbl . ." rd-module"'
rd_expect "a module saved from typed words loads back silently"     ''  '6 rd-module'
unset rd_session

# Each distinct note is printed once per session. A module reload forgets the
# session and replays its file, and `edit` reloads twice, so without this a
# module that includes a library repeated every note on every edit (found in
# use testing the day the note shipped). Six reloads below; three notes, each
# once. The third is a collision added to the file on disk between reloads,
# which is news and must still be reported.
rd_session=1
rd_run 'include dice.fs
save once.fs
reload
reload
: seed 8 ;
save
reload
reload
sh echo ": pad 1 ;" >> once.fs
reload
reload
seed . pad . ." rd-once"'
rd_expect "a module reload does not repeat a note, and a new collision still gets one" \
    "dice.fs:3: redefined seed (was built in)
$rd_dir/once.fs:2: redefined seed (was in dice.fs)
$rd_dir/once.fs:3: redefined pad (was built in)"               '8 1 rd-once'
unset rd_session

# Stock code loads without a note, in either order: a library that shadows a
# core word, or two that share a private helper name, fails here. (Found on
# the day the note was added: pad.fs's `pad`, disasm.fs's `(xt>nt)`, and four
# SDL bindings sound.fs and sdl3.fs both declared.)
rd_libs=$(cd "$FORTH_LIB" && ls *.fs | grep -v '^core\.fs$')
for rd_order in forward reverse; do
    [ "$rd_order" = reverse ] && rd_libs=$(printf '%s\n' $rd_libs | tac)
    rd_in=$(printf 'require %s\n' $rd_libs; printf '.( rd-libs-done)\n')
    SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy rd_run "$rd_in"
    rd_err=$(printf '%s\n' "$rd_err" | grep 'redefined')
    rd_expect "the stock libraries redefine nothing of each other's ($rd_order)" '' 'rd-libs-done'
done
# The examples too. cat.fs is the one that used to: its entry word was named
# `cat`, which BasicForth already has. It is `main` now, and the last case
# checks the script's stderr is empty when it runs for real.
rd_ex=""
for rd_f in "$REPO_ROOT"/examples/*.fs; do
    rd_ex+=$( cd "$REPO_ROOT/examples" && printf 'include %s\nbye\n' "$(basename "$rd_f")" \
        | SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" \
          timeout 10 $rd_forth 2>&1 >/dev/null | grep -a 'redefined' )
done
if [ -z "$rd_ex" ]; then
    printf "  ${GREEN}PASS${NC}  the examples redefine no stock word\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  the examples redefine no stock word\n    Got: %q\n" "$rd_ex"; ((failed++))
fi
rd_cat=$( BASICFORTH_PATH="$FORTH_LIB" timeout 5 $rd_forth "$REPO_ROOT/examples/cat.fs" "$rd_dir/other.fs" 2>&1 >/dev/null </dev/null )
rd_cat_out=$( BASICFORTH_PATH="$FORTH_LIB" timeout 5 $rd_forth "$REPO_ROOT/examples/cat.fs" "$rd_dir/other.fs" 2>/dev/null </dev/null )
if [ -z "$rd_cat" ] && [ "$rd_cat_out" = ': helper 3 ;' ]; then
    printf "  ${GREEN}PASS${NC}  examples/cat.fs copies a file and writes nothing to stderr\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat.fs and its stderr\n    stderr: %q\n    stdout: %q\n" "$rd_cat" "$rd_cat_out"; ((failed++))
fi
rm -rf "$rd_dir"

# `]` with no definition open is refused. It used to set STATE to compile with
# nothing to compile INTO: what followed went into dictionary space no word
# would ever reach, and the session sat at the `...` prompt with no hint that
# `[` was the way out. Each case below reads differently on the old engine:
# it compiled the rest of the line (so HERE moved and nothing printed), where
# the new one reports and stays interpreting.
assert_error  "] with no definition open is refused" \
    ']'                                                    "no definition is open: ]"
assert_result "a refused ] compiles nothing" \
    'here
] 1 2 + drop [
here = . ." rb-same"'                                      "-1 rb-same"
assert_result "a refused ] leaves the session interpreting" \
    ']
1 2 + . ." rb-interp"'                                     "3 rb-interp"
assert_result "a refused ] leaves the data stack alone" \
    '7 8 ]
. . ." rb-stack"'                                          "8 7 rb-stack"
assert_error  "a word that runs ] with nothing open is refused too" \
    ': go ] ; go'                                          "no definition is open: go"
assert_result "[ ... ] inside a colon definition still works" \
    ': t [ 6 7 * ] literal ; t . ." rb-colon"'             "42 rb-colon"
assert_result "[ ... ] inside :noname still works" \
    ':noname [ 6 7 * ] literal ; execute . ." rb-noname"'  "42 rb-noname"
assert_result "[ ... ] across lines still works" \
    ': t [
6 7 *
] literal ; t . ." rb-lines"'                              "42 rb-lines"
rb_dir="$(mktemp -d)"
printf '%s\n' ': ok1 1 ;' '] ok1 [' ': ok2 2 ;' > "$rb_dir/stray.fs"
rb_out=$(run_forth "include $rb_dir/stray.fs
ok1 . .\" rb-after\"")
if printf '%s' "$rb_out" | grep -q "stray.fs:2: no definition is open: ]" \
   && printf '%s' "$rb_out" | grep -q '^1 rb-after'; then
    printf "  ${GREEN}PASS${NC}  a stray ] in a file is a load error naming the line\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a stray ] in a file\n    Got: %q\n" "$rb_out"; ((failed++))
fi
rm -rf "$rb_dir"

# VALUE / TO
assert_result "value"                '10 value x x .'                     "10"
assert_result "to interpret"         '10 value x 20 to x x .'            "20"
assert_result "to compile"           '10 value x : t 20 to x ; t x .'   "20"
assert_contains "value unchanged"      '10 value x x . x .'                "10 10"

# +TO: add to a value. It parses the name only to fetch the current contents,
# rewinds >IN, and lets TO do the store — so it has to work in both states, and
# every failure has to come out of TO looking exactly like a bare TO's.
assert_contains "+to interpret"        '10 value x 5 +to x x .'                       "15"
assert_contains "+to compile"          '10 value x : t 5 +to x ; t t x .'             "20"
assert_contains "+to in a do loop"     '0 value x : t 4 0 do 10 +to x loop ; t x .'   "40"
assert_contains "+to twice in one def" '0 value x 0 value y : t 1 +to x 2 +to y ; t x . y .'  "1 2"
assert_contains "+to twice on a line"  '0 value x 1 +to x 2 +to x x .'                "3"
assert_contains "+to negative"         '10 value x -4 +to x x .'                      "6"
assert_result "+to leaves no cells"  '0 value x 1 +to x depth .'                    "0"
# A local is not in the dictionary, so the fetch must go through the interpreter
# (EVALUATE), which resolves locals before FIND. A FIND-based fetch compiled
# nothing for a local and TO stored the bare increment: 1 1 1 1 1, silently.
assert_result "+to on a local"             ': t {: | n :} 5 0 do 1 +to n n . loop ; t'         "1 2 3 4 5"
assert_result "+to on a named local"       ': t {: a | b :} a to b 3 +to b b ; 4 t .'          "7"
assert_result "+to local shadows a value"  '0 value n : t {: | n :} 3 0 do 2 +to n loop n . ; t n .'  "6 0"
# The error paths are TO's, verbatim — nothing is caught and re-reported here.
assert_error  "+to refuses a variable"     'variable v 1 +to v'   "v: not a value or deferred word"
assert_error  "+to on an unknown name"     '1 +to no-such-value'  "? no-such-value"
assert_error  "+to with no name at all"    '0 value x 1 +to'      "not a value or deferred word"
# The value goes on its own line: a line error rolls the dictionary back to
# where that LINE started, so a same-line `value x` would be forgotten too.
assert_contains "session survives a bad +to" '0 value x
1 +to zz
5 +to x x . depth .'  "5 0"

# :NONAME
assert_contains "noname"               ':noname dup * ; 7 swap execute .'   "49"
assert_contains "noname in var"        'variable sq :noname dup * ; sq ! 6 sq @ execute .' "36"

# DEFER / IS (vectored execution / late binding). Note: ' and ['] contain an
# apostrophe, escaped as '\'' to survive the single-quoted shell argument.
assert_result "defer/is interpret"   'defer p : c p ; :noname 42 ; is p c .'                 "42"
assert_result "is by tick"           'defer p : one 1 ; '\'' one is p p .'                   "1"
assert_contains "is re-vector"         'defer p : c p . ; :noname 1 ; is p c :noname 2 ; is p c'  "1 2"
assert_result "is compile-mode"      'defer p : c p . ; : two 2 ; : sw '\'' two is p ; sw c'  "2"
assert_error  "defer uninitialized names the word"       'defer p p'          "p: uninitialized deferred word"
assert_error  "defer uninitialized names the right word" 'defer p defer q q'  "q: uninitialized deferred word"
# A deferred word runs its action in its own place: the action finds the
# caller's return address on top, however the deferred word was reached. So an
# action that drops it leaves the CALLER, and the three ways of reaching it
# agree -- compiled, EXECUTEd, and with the optimizations off (this suite runs
# both ways). `Z` after the action would mean the stub was a frame of its own.
assert_result "a deferred action runs in the deferred word's place" \
    'defer dq : act 81 emit r> drop ; '"'"' act is dq : t1 dq 90 emit ; : t2 ['"'"'] dq execute 90 emit ; t1 t2 88 emit' \
    "QQX ok"
# Flags2 (header offset 9) carries a word-type code: 0 = ordinary, 1 = defer,
# 2 = value. "The Compile Path" has the rest.
assert_contains "Flags2 tags a defer as type 1"     'defer p (latest@) 9 + c@ .'  "1"
assert_result "Flags2 leaves a colon word type 0" ': c 1 ; (latest@) 9 + c@ 15 and 100 + .'  "100"
assert_contains "Flags2 tags a value as type 2"     '5 value v (latest@) 9 + c@ .'  "2"
# to/is are type-checked against Flags2: is wants a defer; to takes a value or
# a defer; anything else is refused (the store used to corrupt compiled code).
assert_error  "to refuses an ordinary word"   ': w 7 ; 5 to w'      "w: not a value or deferred word"
assert_error  "to refuses a constant"         '42 constant k 9 to k'  "k: not a value or deferred word"
assert_error  "is refuses an ordinary word"   ': w 7 ; '\'' w is w'  "w: not a deferred word"
assert_error  "is refuses a value"            '5 value v 6 is v'     "v: not a deferred word"
assert_result "to on a defer still allowed"   'defer p : one 1 ; '\'' one to p p .'  "1"
# A refused store must leave the target intact (it used to be corrupted).
ti_out=$(printf ': w 7 ;\n5 to w\nw .\nbye\n' | timeout 10 $FORTH 2>&1)
if [[ "$ti_out" == *"w: not a value or deferred word"* && "$ti_out" == *"7  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  refused to leaves the word intact\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  refused to leaves the word intact\n    Got: %s\n" "$(echo "$ti_out"|head -4)"; ((failed++))
fi
# defer@ / action-of (Forth 2012) and SEE's binding report.
assert_result "defer@ reads the action"      'defer p : one 1 ; '\'' one is p '\'' p defer@ execute .'  "1"
assert_result "action-of reads the action"   'defer p : one 1 ; '\'' one is p action-of p execute .'    "1"
assert_error  "action-of refuses a non-defer" ': w 7 ; action-of w'  "w: not a deferred word"
sb_out=$(printf 'defer d\nsee d\n: one 1 ;\n'\''  one is d\nsee d\n:noname 42 . ; is d\nsee d\nbye\nn\n' \
    | BASICFORTH_SESSION=1 timeout 10 $FORTH 2>&1)
if [[ "$sb_out" == *"currently: uninitialized"* && "$sb_out" == *"currently: ' one is d"* \
      && "$sb_out" == *":noname 42 . ; is d"* ]]; then
    printf "  ${GREEN}PASS${NC}  see reports a defer's binding (uninit/named/:noname)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  see defer-binding report\n    Got: %q\n" "$sb_out"; ((failed++))
fi

# ...and a MULTI-LINE :noname binding: see prints the whole recorded group
# (the old log-line heuristic showed only the final line), via the anonymous
# header's own source metadata.
sbm_out=$(printf 'defer d\n:noname 40\n  2 + . ; is d\nsee d\nbye\nn\n' \
    | BASICFORTH_SESSION=1 timeout 10 $FORTH 2>&1)
if [[ "$sbm_out" == *":noname 40"* && "$sbm_out" == *"2 + . ; is d"* ]]; then
    printf "  ${GREEN}PASS${NC}  see shows a multi-line :noname binding in full\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  see multi-line :noname binding\n    Got: %q\n" "$sbm_out"; ((failed++))
fi

# ?DO
assert_contains "?do normal"           ': t 5 0 ?do i . loop ; t'          "0 1 2 3 4"
assert_result "?do skip"             ': t 5 5 ?do i . loop 99 . ; t'     "99"
assert_contains "?do skip empty"       ': t 0 0 ?do i . loop ; t'          " ok"

# WORDS
assert_result "words"                'words'                              "words"

# =========================================================================
section "Batch 2: Programming-Tools + String Words"
# =========================================================================

# ?
assert_result "question fetch"       'variable v 42 v ! v ?'              "42"

# DUMP
assert_contains "dump"                 'here 16 dump'                       "|................|"

# /STRING
assert_result "/string"              ': t s" hello world" 6 /string type ; t'  "world"
assert_result "/string zero"         ': t s" hello" 0 /string type ; t'        "hello"

# BOUNDS
assert_result "bounds walks a string"  ': t s" abc" bounds ?do i c@ 1+ emit loop ; t'  "bcd"
assert_result "bounds: end, then start" '1000 24 bounds . .'                        "1000 1024"
# The Strings lesson's own word, on a string and on none: the empty one must
# print nothing at all, not whatever lies past it. The lesson says plain DO,
# which here skips an empty range just as ?DO does (`help ?do`).
assert_result "lesson's shout"        $': shout ( c-addr u -- )  bounds do  i c@ 32 - emit  loop ;\ns" hello" shout'  "HELLO"
assert_result "lesson's shout, empty string" $': shout ( c-addr u -- )  bounds do  i c@ 32 - emit  loop ;\n: t [char] < emit s" " shout [char] > emit ; t'  "<>"
assert_result "bounds of nothing loops zero times" ': t s" " bounds ?do [char] x emit loop ." none" ; t' "none"

# COMPARE
assert_contains "compare equal"        ': t s" hello" s" hello" compare . ; t'   "0"
assert_contains "compare less"         ': t s" abc" s" abd" compare . ; t'       "-1"
assert_contains "compare greater"      ': t s" abd" s" abc" compare . ; t'       "1"
assert_contains "compare shorter"      ': t s" abc" s" abcd" compare . ; t'      "-1"
assert_contains "compare longer"       ': t s" abcd" s" abc" compare . ; t'      "1"

# CMOVE / CMOVE>
assert_contains "cmove"                'create s 65 c, 66 c, 67 c, create d 3 allot s d 3 cmove d c@ . d 1+ c@ . d 2 + c@ .'  "65 66 67"
assert_contains "cmove>"               'create cs 65 c, 66 c, 67 c, create cd 3 allot cs cd 3 cmove> cd c@ . cd 1+ c@ . cd 2 + c@ .'  "65 66 67"
# Zero-count copies must leave a clean stack (regression: CMOVE> dropped only 2
# of its 3 cells when u=0 — see TODO Known Bugs). depth 0 = . prints -1 only if
# the stack is empty afterwards.
assert_contains "cmove> zero balance"  'create cz 2 allot cz cz 1+ 0 cmove> depth 0 = .' "-1"
assert_contains "cmove zero balance"   'create kz 2 allot kz kz 1+ 0 cmove depth 0 = .' "-1"

# -TRAILING
assert_result "-trailing"            ': t s" hello   " -trailing type ; t'     "hello"
assert_result "-trailing none"       ': t s" hello" -trailing type ; t'        "hello"

# BLANK
assert_contains "blank"                'create b 5 allot b 5 blank b c@ . b 4 + c@ .'  "32 32"

# =========================================================================
section "Copying Bytes"
# =========================================================================
# With the regions close together, CMOVE and CMOVE> repeat what lies between them.
assert_result "cmove to one byte above repeats the byte" \
    ': t s" abcdefghijklmnopqrst" pad swap move  pad pad 1+ 19 cmove  pad 20 type ; t'  "aaaaaaaaaaaaaaaaaaaa"
assert_result "cmove to three bytes above repeats the three" \
    ': t s" abcdefghijklmnopqrst" pad swap move  pad pad 3 + 17 cmove  pad 20 type ; t'  "abcabcabcabcabcabcab"
assert_result "cmove> to one byte below repeats the byte" \
    ': t s" abcdefghijklmnopqrst" pad swap move  pad 1+ pad 19 cmove>  pad 20 type ; t'  "tttttttttttttttttttt"
# tests/copies.fs holds the four against their meaning written in Forth, a byte to a
# pass: lengths around the multiples of 8 and up to 300, negative ones, and the destination up
# to 120 bytes to either side of the source.
cb_out=$(run_forth "include $REPO_ROOT/tests/copies.fs" | sed '/^> /d')
for cb_case in "move: 0 wrong of 1369" "cmove: 0 wrong of 1369" "cmove>: 0 wrong of 1369" "fill: 0 wrong of 1998"; do
    hw_check "${cb_case%%:*}: the same as a byte at a time (${cb_case##* } cases)" \
        "$(awk -v w="${cb_case%%:*}: " 'index($0, w) == 1' <<< "$cb_out")"  "$cb_case"
done

# =========================================================================
section "Batch 3: Facility + Double-Number Words"
# =========================================================================

# KEY?
assert_contains "key? no input"        'key? .'                              "0"

# MS (just check it doesn't crash — timing is non-deterministic)
assert_result "ms"                   '1 ms 42 .'                           "42"

# SCREEN-WIDTH / SCREEN-HEIGHT (values depend on terminal)
assert_contains "screen-width"         'screen-width 0 > .'                  "-1"
assert_contains "screen-height"        'screen-height 0 > .'                 "-1"

# D+
assert_contains "d+ simple"           ': t 1 0 3 0 d+ . . ; t'              "0 4"
assert_result "d+ carry"            ': t -1 0 1 0 d+ . . ; t'             "1 0"

# D-
assert_contains "d- simple"           ': t 5 0 3 0 d- . . ; t'              "0 2"

# D0=
assert_contains "d0= true"            ': t 0 0 d0= . ; t'                   "-1"
assert_result "d0= false"           ': t 1 0 d0= . ; t'                   "0"

# D0<
assert_result "d0< true"            ': t 0 -1 d0< . ; t'                  "-1"
assert_result "d0< false"           ': t 0 1 d0< . ; t'                   "0"

# D=
assert_contains "d= true"             ': t 5 0 5 0 d= . ; t'               "-1"
assert_result "d= false"            ': t 5 0 6 0 d= . ; t'               "0"

# D.
assert_result "d. positive"         ': t 42 0 d. ; t'                     "42"
assert_result "d. negative"         ': t -42 -1 d. ; t'                   "-42"

# =========================================================================
section "Snake Game Prerequisites"
# =========================================================================

# MS@ (millisecond timestamp)
assert_contains "ms@ nonzero"          'ms@ 0 > .'                          "-1"
assert_contains "ms@ increases"        'ms@ 1 ms ms@ swap - 0 > .'         "-1"

# CURSOR-OFF / CURSOR-ON (just check they don't crash)
assert_result "cursor-off"           'cursor-off 42 .'                    "42"
assert_result "cursor-on"            'cursor-on 42 .'                     "42"

# Key constants
assert_contains "key_up"               'key_up .'                           "129"
assert_contains "key_down"             'key_down .'                         "130"
assert_contains "key_right"            'key_right .'                        "131"
assert_contains "key_left"             'key_left .'                         "132"
assert_contains "key_escape"           'key_escape .'                       "27"

# Random number generator
assert_contains "rnd range"            '100 rnd dup 0 < invert swap 100 < and .'  "-1"
assert_contains "rnd zero base"       '1 rnd .'                             "0"

# entropy ( -- x ior ): a value straight from the kernel, not the PRNG.
assert_result "entropy succeeds"     'entropy nip .'                       "0"
assert_result "entropy twice differs" 'entropy drop entropy drop = .'      "0"

# `0 seed !` is the obvious thing to type after reading that a known seed makes
# runs repeatable, and it must behave like any other seed: nonzero output, same
# stream both times. splitmix64 gives that for free -- it has no bad state --
# where its predecessor xorshift64 had a fixed point at 0 and needed a special
# case in `random` to avoid dying there. Kept as a guard on the property, not
# on the mechanism, so it outlives the next change of generator too.
assert_result "zero seed still runs" '0 seed ! random 0= .'                "0"
assert_result "zero seed repeats"    '0 seed ! random 0 seed ! random = .' "-1"
assert_result "known seed repeats"   '42 seed ! random 42 seed ! random = .' "-1"
assert_result "known seeds differ"   '42 seed ! random 43 seed ! random = .' "0"

# splitmix64 against the published reference vectors: seeded 0, the first two
# outputs are 0xE220A8397B1DCDAF and 0x6E789E6AA1B965F4. A generator that is
# merely self-consistent passes every test above -- these pin it to the actual
# algorithm, so a mistyped constant or a wrong shift cannot slip through.
assert_result "splitmix64 matches the reference" \
    '0 seed ! random $E220A8397B1DCDAF = . random $6E789E6AA1B965F4 = .' "-1 -1"

# The property that motivated moving off xorshift64: the generator must not be
# F2-LINEAR, or the bits within one output are linear combinations of each
# other and slicing one draw into several numbers goes wrong. examples/dice.fs
# packs 32 two-bit fields into one draw and saw a tail ~50% too heavy that way,
# while matching on mean, standard deviation and a bit-exact naive counter.
#
# Testing it via marginal uniformity does NOT work -- xorshift64's fields are
# individually uniform, and a count-the-values test passes on both generators
# (tried; it was vacuous). What F2-linearity actually implies is that the
# generator is ADDITIVE OVER XOR: f(a) xor f(b) = f(a xor b), exactly. That is
# instant to check and false for any generator with a nonlinear mixing step.
# 0x1111 xor 0x2222 = 0x3333. On xorshift64 this printed -1.
assert_result "random is not F2-linear (xor-additive)" \
    '$1111 seed ! random  $2222 seed ! random  xor  $3333 seed ! random  = .' "0"

# The regression that started this: seeding from ms@ gave every process started
# in the SAME MILLISECOND an identical stream -- 200 parallel launches produced
# 87 distinct first values. Launch a batch at once and require all of them to
# differ. Under the old seeding this failed outright; with kernel entropy a
# collision among 16 draws from 2^64 will not happen.
ent_n=16
ent_distinct=$(seq 1 $ent_n | xargs -P $ent_n -I{} sh -c \
    "printf '.\" R=\" random . cr\nbye\n' | BASICFORTH_PATH='$FORTH_LIB' timeout 20 $FORTH 2>/dev/null \
     | sed -n 's/.*R=\(-\?[0-9]\+\).*/\1/p' | head -1" | sort -u | wc -l)
if [ "$ent_distinct" -eq "$ent_n" ]; then
    printf "  ${GREEN}PASS${NC}  parallel launches get independent streams\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  parallel launches get independent streams\n"
    printf "    %d of %d launches produced a distinct first value\n" "$ent_distinct" "$ent_n"; ((failed++))
fi

# `seed` is PER-THREAD (TLS), so two workers draw independent streams. It used
# to be one shared cell that both read-modify-wrote without atomicity, which
# was wrong twice over: the two threads walked ONE interleaved sequence, and
# updates were lost outright. Measured before the fix, 1707 of 2000 values
# drawn by the second worker also appeared in the first; after, 0.
#
# The overlap count is the assertion because it fails for BOTH defects. Two
# threads sharing a cell overlap heavily; two threads seeded from a constant
# .tdata image would overlap COMPLETELY -- and that second one is the trap,
# since per-thread-but-identical streams look correct from inside one thread.
# A tolerance of 0 is safe: independent xorshift64 streams colliding at all in
# 2x2000 draws from 2^64 is a once-in-the-heat-death event.
thr_rng=$(printf 'require threads.fs
400 constant #n
create bufa #n cells allot
create bufb #n cells allot
: filla  #n 0 ?do random bufa i cells + ! loop ;
: fillb  #n 0 ?do random bufb i cells + ! loop ;
: run2   [char] a drop
         \x27 filla thread throw  \x27 fillb thread throw
         join drop throw  join drop throw ;
: overlap 0 #n 0 ?do bufb i cells + @
         #n 0 ?do dup bufa i cells + @ = if swap 1+ swap leave then loop
         drop loop ;
run2 ." OVERLAP=" overlap . cr
bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 120 $FORTH 2>&1)
if printf '%s' "$thr_rng" | grep -q 'OVERLAP=0 '; then
    printf "  ${GREEN}PASS${NC}  two threads draw independent random streams\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  two threads draw independent random streams\n"
    printf "    Got: %s\n" "$(printf '%s' "$thr_rng" | grep -o 'OVERLAP=[0-9-]*' || printf '%s' "$thr_rng" | tail -2)"
    ((failed++))
fi

# ...and the worker's seed must come from the KERNEL, not from the .tdata
# image. That image is a constant, so a trampoline that failed to seed would
# start every worker in every process from the same number -- caught here by
# running the same program twice and requiring the worker's first draw to
# differ between runs.
#
# This has to be cross-PROCESS. The obvious in-process check, "the worker's
# value differs from the REPL's", passes whether or not the fix is present: a
# single shared seed also hands the worker a different (merely *next*) value.
# It was written that way first and proved nothing.
thr_ent_a=$(printf 'require threads.fs
variable w
: worker  random w ! ;
\x27 worker thread throw join drop throw  ." W=" w @ . cr
bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 60 $FORTH 2>&1 | sed -n 's/.*W=\(-\?[0-9]\+\).*/\1/p' | head -1)
thr_ent_b=$(printf 'require threads.fs
variable w
: worker  random w ! ;
\x27 worker thread throw join drop throw  ." W=" w @ . cr
bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 60 $FORTH 2>&1 | sed -n 's/.*W=\(-\?[0-9]\+\).*/\1/p' | head -1)
if [ -n "$thr_ent_a" ] && [ "$thr_ent_a" != "$thr_ent_b" ]; then
    printf "  ${GREEN}PASS${NC}  a worker is seeded from the kernel, not the .tdata image\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a worker is seeded from the kernel, not the .tdata image\n"
    printf "    Two runs gave the worker the same first value: %q / %q\n" "$thr_ent_a" "$thr_ent_b"; ((failed++))
fi

# INCLUDE (parse-word + included)
assert_result "include word"         'include core.fs 42 .'                      "42"

# INCLUDE of a directory must error, not segfault (open succeeds on a
# directory; the raw mmap then fails with -ENODEV, which the old check —
# exactly -1 — missed, so -19 was used as the file base address).
assert_error  "include directory errors"    'include /tmp'                       "cannot open /tmp"
assert_contains "include directory recovers"  $'include /tmp\n." A." ." B." cr'    "A.B."

# Tabs are whitespace: a source file indented with real tabs (or with tabs
# between tokens) must tokenize — parse-word treats every char <= 0x20 as a
# delimiter, not just space.
tab_file="$(mktemp)"
printf ': tabbed\n\t7 8 + . ;\ntabbed\n: tab2 5\t6 + . ;\ntab2\nbye\n' > "$tab_file"
tab_out=$(BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH "$tab_file" 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
rm -f "$tab_file"
if [[ "$tab_out" == *"15"* && "$tab_out" == *"11"* && "$tab_out" != *"?"* ]]; then
    printf "  ${GREEN}PASS${NC}  tab-indented source file loads\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tab-indented source file loads\n"
    printf "    Expected: 15 and 11, no errors\n    Got:      %s\n" "$(echo "$tab_out" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# Command-line file argument (argv[1])
# Load core.fs via argv[1] (it's idempotent — reloading defines the same words)
t0=$(date +%s.%N)
argv_output=$(printf 'true .\n' | timeout 10 $FORTH core.fs 2>&1)
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "argv file load"
if [[ "$argv_output" == *"-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  argv file load\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  argv file load\n"
    printf "    Expected: -1\n"
    printf "    Got:      %s\n" "$(echo "$argv_output" | head -5)"
    ((failed++))
fi

# BASICFORTH_PATH fallback (load core.fs from a non-CWD path)
# Temporarily rename core.fs so CWD lookup fails, then use env var
t0=$(date +%s.%N)
mv core.fs core.fs.bak 2>/dev/null
bp_output=$(printf 'true .\n' | BASICFORTH_PATH=../../../src/forth timeout 10 $FORTH 2>&1)
mv core.fs.bak core.fs 2>/dev/null
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "BASICFORTH_PATH"
if [[ "$bp_output" == *"-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  BASICFORTH_PATH\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  BASICFORTH_PATH\n"
    printf "    Expected: -1\n"
    printf "    Got:      %s\n" "$(echo "$bp_output" | head -5)"
    ((failed++))
fi

# BASICFORTH_PATH multi-directory: two files resolved from two segments in one
# run. core.fs lives in src/forth, snake.fs in examples; with core.fs moved out
# of CWD, both are found via the colon-separated path (snake.fs in the 1st
# segment, core.fs in the 2nd). MAX_LEN (100) is a snake.fs constant.
t0=$(date +%s.%N)
mv core.fs core.fs.bak 2>/dev/null
bp_output=$(printf 'MAX_LEN .\n' | BASICFORTH_PATH=../../../examples:../../../src/forth timeout 10 $FORTH snake.fs 2>&1)
mv core.fs.bak core.fs 2>/dev/null
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "BASICFORTH_PATH multidir"
if [[ "$bp_output" == *"100"* ]]; then
    printf "  ${GREEN}PASS${NC}  BASICFORTH_PATH multidir\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  BASICFORTH_PATH multidir\n"
    printf "    Expected: 100\n"
    printf "    Got:      %s\n" "$(echo "$bp_output" | head -5)"
    ((failed++))
fi

# examples/snake-mini.fs (the Snake tutorial's finished program) must load and
# its logic must work headlessly: start the snake, drop food one cell ahead of
# the head, advance one frame, and confirm the snake ate and grew (len 3 -> 4).
t0=$(date +%s.%N)
sm_out=$(printf 'include %s/examples/snake-mini.fs\ninit-snake\n12 fx ! 8 fy !\ntick\n.( SNAKELEN=) len @ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0')
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "examples/snake-mini.fs"
if [[ "$sm_out" == *"SNAKELEN=4"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/snake-mini.fs loads and grows on food\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/snake-mini.fs loads and grows on food\n"
    printf "    Expected: SNAKELEN=4\n"
    printf "    Got:      %s\n" "$(echo "$sm_out" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# Snake collision rules (regression guard). Build a length-4 snake coiled in a
# 2x2 block: tail at (5,5), head at (5,6) pointing up toward the tail.
#  - moving up onto the vacating tail cell is LEGAL (no game over)
#  - but EATING onto that tail cell (food there) is a real overlap -> game over
#  - running into a non-tail body segment is game over
sm_setup="include $REPO_ROOT/examples/snake-mini.fs\ninit-snake\n4 len ! 3 hd !\n5 0 bx! 5 0 by!\n6 1 bx! 5 1 by!\n6 2 bx! 6 2 by!\n5 3 bx! 6 3 by!\n5 hx ! 6 hy !\n"
sm_collide() {  # desc  extra-input  expected-OVER
    local out
    out=$(printf "${sm_setup}$2.( OVER=) gameover @ . cr\nbye\n" \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
    if [[ "$out" == *"OVER=$3"* ]]; then
        printf "  ${GREEN}PASS${NC}  snake collision: %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  snake collision: %s\n" "$1"
        printf "    Expected: OVER=%s\n    Got:      %s\n" "$3" "$(echo "$out" | tr -dc '[:print:]' | tail -c 50)"
        ((failed++))
    fi
}
sm_collide "follow the vacating tail is legal"  '0 dx ! -1 dy !\n1 fx ! 1 fy !\ntick\n'  "0"
sm_collide "eating onto the tail ends the game" '0 dx ! -1 dy !\n5 fx ! 5 fy !\ntick\n'  "-1"
sm_collide "running into the body ends the game" '1 dx ! 0 dy !\n1 fx ! 1 fy !\ntick\n' "-1"

# examples/chase.fs (the Chase tutorial's finished program) must load and its
# top-down design must work headlessly. step-toward (the smart step every
# brain shares) closes the LONGER axis only — never both (a diagonal pursuer
# would outrun the player) — and x moves in 2-column strides (terminal cells
# are ~2x tall as wide): monster (5,5), aim (10,8) -> (7,5).
t0=$(date +%s.%N)
ch_hunt=$(printf 'include %s/examples/chase.fs\ninit-game\n5 0 mx! 5 0 my!\n10 8 aim!\n0 step-toward\n.( CHX=) 0 mx@ . .( CHY=) 0 my@ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/chase.fs"
if [[ "$ch_hunt" == *"CHX=7"* && "$ch_hunt" == *"CHY=5"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/chase.fs step-toward strides x, one axis per frame\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/chase.fs step-toward strides x, one axis per frame\n"
    printf "    Expected: CHX=7 CHY=5\n    Got:      %s\n" "$(echo "$ch_hunt" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# ...and once x is level with the aim, it switches to the y axis:
# monster (10,5), aim (10,8) -> (10,6).
ch_axis=$(printf 'include %s/examples/chase.fs\ninit-game\n10 0 mx! 5 0 my!\n10 8 aim!\n0 step-toward\n.( AXX=) 0 mx@ . .( AXY=) 0 my@ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
if [[ "$ch_axis" == *"AXX=10"* && "$ch_axis" == *"AXY=6"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/chase.fs step-toward switches to the shorter axis\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/chase.fs step-toward switches to the shorter axis\n"
    printf "    Expected: AXX=10 AXY=6\n    Got:      %s\n" "$(echo "$ch_axis" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# Brains are dice + aim: hunt takes the smart step 50% of frames, drift 15%.
# 200 one-step trials from (5,5) chasing a player at (10,8): the smart step is
# x -> 7, a 2-column stride (p=.5+.5/6~.58 for hunt -> mean 117; p~.29 for drift ->
# mean 58, wobble included). Bounds sit ~4.5 sigma out: stable, not flaky.
ch_dice=$(printf 'include %s/examples/chase.fs\ninit-game\n10 px ! 8 py !\nvariable hh  variable dh\n: htrial 5 0 mx! 5 0 my! 0 hunt  0 mx@ 7 = if 1 hh +! then ;\n: dtrial 5 0 mx! 5 0 my! 0 drift 0 mx@ 7 = if 1 dh +! then ;\n: tally 200 0 do htrial dtrial loop ;\ntally\n.( HUNTOK=) hh @ 85 > . .( DRIFTOK=) dh @ 90 < . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
if [[ "$ch_dice" == *"HUNTOK=-1"* && "$ch_dice" == *"DRIFTOK=-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/chase.fs hunt is sharp, drift is dim (dice)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/chase.fs hunt is sharp, drift is dim (dice)\n"
    printf "    Expected: HUNTOK=-1 DRIFTOK=-1\n    Got:      %s\n" "$(echo "$ch_dice" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# Per-monster brains (the Pac-Man trick): step-monsters runs DIFFERENT minds
# per monster — each slot's token, with that monster's index as argument.
# Install two deterministic test brains (the live ones roll dice) and check
# each slot ran its own.
ch_brains=$(printf 'include %s/examples/chase.fs\ninit-game\n: b0 ( i -- ) drop 100 0 mx! ;\n: b1 ( i -- ) drop 200 1 mx! ;\n%s b0 0 brain!  %s b1 1 brain!\n2 mcount !\nstep-monsters\n.( H0X=) 0 mx@ . .( A1X=) 1 mx@ . cr\nbye\n' "$REPO_ROOT" "'" "'" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
if [[ "$ch_brains" == *"H0X=100"* && "$ch_brains" == *"A1X=200"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/chase.fs runs a different brain per monster\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/chase.fs runs a different brain per monster\n"
    printf "    Expected: H0X=100 A1X=200\n    Got:      %s\n" "$(echo "$ch_brains" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# A monster reaching the player ends the game (collide? sets caught).
ch_caught=$(printf 'include %s/examples/chase.fs\ninit-game\npx @ 0 mx! py @ 0 my!\nfalse caught !\ncollide?\n.( CAUGHT=) caught @ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
if [[ "$ch_caught" == *"CAUGHT=-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/chase.fs ends the game when a monster catches you\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/chase.fs ends the game when a monster catches you\n"
    printf "    Expected: CAUGHT=-1\n    Got:      %s\n" "$(echo "$ch_caught" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# input drains the whole key queue each frame, last key wins: three queued
# DOWN arrows then a LEFT, one input call — the heading must be LEFT, not the
# first stale DOWN. (The sleep lets the drain loop see an empty pipe and stop.)
ch_drain=$({ printf 'include %s/examples/chase.fs\ninit-game\n: t input ." PDX=" pdx @ . ." PDY=" pdy @ . cr ;\n' "$REPO_ROOT"; \
    printf 't\n\033[B\033[B\033[B\033[D'; sleep 1; printf 'bye\n'; } \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
if [[ "$ch_drain" == *"PDX=-1"* && "$ch_drain" == *"PDY=0"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/chase.fs input drains the queue; last key wins\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/chase.fs input drains the queue; last key wins\n"
    printf "    Expected: PDX=-1 PDY=0\n    Got:      %s\n" "$(echo "$ch_drain" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# examples/game-template.fs must load and run out of the box: the stubs make
# `game` a working (blank) frame loop. Make done? end after one frame and
# FRAME instant, then run the whole engine headlessly — finish's stub prints
# "done." and control returns to the interpreter.
t0=$(date +%s.%N)
gt_run=$(printf 'include %s/examples/game-template.fs\n0 to FRAME\n:noname true ; is done?\ngame\n.( TPLOK=1) cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/game-template.fs"
if [[ "$gt_run" == *"done."* && "$gt_run" == *"TPLOK=1"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/game-template.fs runs a full frame out of the box\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/game-template.fs runs a full frame out of the box\n"
    printf "    Expected: done. + TPLOK=1\n    Got:      %s\n" "$(echo "$gt_run" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# The template's seams accept the intended workflow: FRAME is a value (to
# tunes it) and each seam is a deferred word an is can retarget.
gt_seam=$(printf 'include %s/examples/game-template.fs\n90 to FRAME\n.( FR=) FRAME . cr\n:noname 7 ;\nis update\nupdate\n.( UPD=) . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
if [[ "$gt_seam" == *"FR=90"* && "$gt_seam" == *"UPD=7"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/game-template.fs seams retarget with to/is\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/game-template.fs seams retarget with to/is\n"
    printf "    Expected: FR=90 UPD=7\n    Got:      %s\n" "$(echo "$gt_seam" | tr -dc '[:print:]' | tail -c 80)"
    ((failed++))
fi

# examples/snake.fs (the fuller version) must never spawn food on the snake or
# border: its collision is screen-based, so food on the just-vacated tail could
# be eaten without being noticed. Occupy the top half, place food 300 times, and
# confirm every placement lands on an empty cell.
t0=$(date +%s.%N)
sf_food=$(printf 'include %s/examples/snake.fs\nreset-screen draw-border\nvariable bad 0 bad !\n: occupy HEIGHT 2 / 1 do WIDTH 2 - 2 do [char] o i j screen! 2 +loop loop ;\noccupy\n: chk 300 0 do update-food fx @ fy @ screen@ bl <> if 1 bad +! then fx @ 2 mod if 1 bad +! then loop ;\nchk\n.( FOODBAD=) bad @ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/snake.fs food placement"
if [[ "$sf_food" == *"FOODBAD=0"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/snake.fs food spawns only on empty, even (reachable) cells\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/snake.fs food spawns only on empty, even (reachable) cells\n"
    printf "    Expected: FOODBAD=0\n    Got:      %s\n" "$(echo "$sf_food" | tr -dc '[:print:]' | tail -c 50)"; ((failed++))
fi

# ...and the fallback scan must not drop food on an unreachable (odd) column:
# the snake only ever lands on even columns. Occupy every reachable even cell so
# only odd columns remain free; update-food must end the game (no reachable cell)
# rather than place food where the snake can never go.
t0=$(date +%s.%N)
sf_odd=$(printf 'include %s/examples/snake.fs\nreset-screen draw-border\n: occE HEIGHT 1- 1 do WIDTH 1- 2 do [char] o i j screen! 2 +loop loop ;\noccE\nfalse done !\nupdate-food\n.( ODDDONE=) done @ . .( FXPAR=) fx @ 2 mod . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/snake.fs unreachable food"
if [[ "$sf_odd" == *"ODDDONE=-1"* ]] && [[ "$sf_odd" == *"FXPAR=0"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/snake.fs never places food on unreachable columns\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/snake.fs never places food on unreachable columns\n"
    printf "    Expected: ODDDONE=-1 and FXPAR=0\n    Got:      %s\n" "$(echo "$sf_odd" | tr -dc '[:print:]' | tail -c 60)"; ((failed++))
fi

# ...and conversely the last reachable column (even WIDTH-2, just inside the
# right border) must still receive food. Occupy every reachable even column
# except WIDTH-2; food must land there rather than the game giving up.
t0=$(date +%s.%N)
sf_edge=$(printf 'include %s/examples/snake.fs\nreset-screen draw-border\n: occ HEIGHT 1- 1 do WIDTH 2 - 2 do [char] o i j screen! 2 +loop loop ;\nocc\nfalse done ! update-food\n.( EDGEOK=) fx @ WIDTH 2 - = . .( EDGEDONE=) done @ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/snake.fs edge column"
if [[ "$sf_edge" == *"EDGEOK=-1"* ]] && [[ "$sf_edge" == *"EDGEDONE=0"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/snake.fs uses the last reachable column (WIDTH-2)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/snake.fs uses the last reachable column (WIDTH-2)\n"
    printf "    Expected: EDGEOK=-1 and EDGEDONE=0\n    Got:      %s\n" "$(echo "$sf_edge" | tr -dc '[:print:]' | tail -c 60)"; ((failed++))
fi

# ...and a completely full board must not hang update-food: it gives up the
# random search, scans, finds nothing, and ends the game (you filled the board).
# If it looped forever the timeout would kill it and FULLDONE would be missing.
t0=$(date +%s.%N)
sf_full=$(printf 'include %s/examples/snake.fs\nreset-screen\n: fill HEIGHT 0 do WIDTH 0 do [char] o i j screen! loop loop ;\nfill\nfalse done !\nupdate-food\n.( FULLDONE=) done @ . cr\nbye\n' "$REPO_ROOT" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | tr -d '\0' | tr -dc '[:print:]\n')
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/snake.fs full board"
if [[ "$sf_full" == *"FULLDONE=-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/snake.fs full board ends instead of hanging\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/snake.fs full board ends instead of hanging\n"
    printf "    Expected: FULLDONE=-1\n    Got:      %s\n" "$(echo "$sf_full" | tr -dc '[:print:]' | tail -c 50)"; ((failed++))
fi

# BASICFORTH_PATH multi-directory: match in a later segment (first miss skipped)
t0=$(date +%s.%N)
mv core.fs core.fs.bak 2>/dev/null
bp_output=$(printf 'true .\n' | BASICFORTH_PATH=/nonexistent-bf:../../../src/forth timeout 10 $FORTH 2>&1)
mv core.fs.bak core.fs 2>/dev/null
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "BASICFORTH_PATH later-segment"
if [[ "$bp_output" == *"-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  BASICFORTH_PATH later-segment\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  BASICFORTH_PATH later-segment\n"
    printf "    Expected: -1\n"
    printf "    Got:      %s\n" "$(echo "$bp_output" | head -5)"
    ((failed++))
fi

# BASICFORTH_PATH multi-directory: empty segments are tolerated and skipped
t0=$(date +%s.%N)
mv core.fs core.fs.bak 2>/dev/null
bp_output=$(printf 'true .\n' | BASICFORTH_PATH=:::../../../src/forth timeout 10 $FORTH 2>&1)
mv core.fs.bak core.fs 2>/dev/null
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "BASICFORTH_PATH empty-segments"
if [[ "$bp_output" == *"-1"* ]]; then
    printf "  ${GREEN}PASS${NC}  BASICFORTH_PATH empty-segments\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  BASICFORTH_PATH empty-segments\n"
    printf "    Expected: -1\n"
    printf "    Got:      %s\n" "$(echo "$bp_output" | head -5)"
    ((failed++))
fi

# Nested INCLUDED error context: a path-resolved file that includes another
# path-resolved file must still report ITS OWN name and line for a later error.
# The nested call must not clobber file_name/line globals or the path scratch.
nested_dir="bf_nested_test"
rm -rf "$nested_dir"; mkdir -p "$nested_dir"
printf ': p1 ;\ninclude nchild.fs\nnopetok\n' > "$nested_dir/nparent.fs"
printf ': c1 ;\n: c2 ;\n: c3 ;\n' > "$nested_dir/nchild.fs"
t0=$(date +%s.%N)
bp_output=$(printf 'include nparent.fs\n' | BASICFORTH_PATH="$nested_dir" timeout 10 $FORTH 2>&1)
rm -rf "$nested_dir"
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "nested INCLUDED error context"
if [[ "$bp_output" == *"nparent.fs:3: ? nopetok"* ]]; then
    printf "  ${GREEN}PASS${NC}  nested INCLUDED error context\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  nested INCLUDED error context\n"
    printf "    Expected: nparent.fs:3: ? nopetok\n"
    printf "    Got:      %s\n" "$(echo "$bp_output" | head -5)"
    ((failed++))
fi

# Shebang (#!) script support: a leading "#!" line is skipped so a Forth file
# can be a Unix executable script. core.fs loads from CWD as usual.
sb_dir="bf_shebang_test"
rm -rf "$sb_dir"; mkdir -p "$sb_dir"
# 1) shebang line skipped, rest of the script runs
printf '#!/usr/bin/env basicforth\n7 6 * .\nbye\n' > "$sb_dir/run.fs"
# 2) line numbers stay accurate: error sits on physical line 3
printf '#!/usr/bin/env basicforth\n: good ;\nshebangbad\nbye\n' > "$sb_dir/lines.fs"
# 3) a leading single '#' (decimal literal) must NOT be treated as a shebang
printf '#10 .\nbye\n' > "$sb_dir/hashlit.fs"

t0=$(date +%s.%N)
sb_run=$(printf '' | timeout 10 $FORTH "$sb_dir/run.fs" 2>&1)
sb_lines=$(printf '' | timeout 10 $FORTH "$sb_dir/lines.fs" 2>&1)
sb_hash=$(printf '' | timeout 10 $FORTH "$sb_dir/hashlit.fs" 2>&1)
rm -rf "$sb_dir"
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "shebang scripts"
if [[ "$sb_run" == *"42"* ]]; then
    printf "  ${GREEN}PASS${NC}  shebang skip + run\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  shebang skip + run\n"
    printf "    Expected: 42\n    Got:      %s\n" "$(echo "$sb_run" | head -5)"; ((failed++))
fi
if [[ "$sb_lines" == *"lines.fs:3: ? shebangbad"* ]]; then
    printf "  ${GREEN}PASS${NC}  shebang line numbers\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  shebang line numbers\n"
    printf "    Expected: lines.fs:3: ? shebangbad\n    Got:      %s\n" "$(echo "$sb_lines" | head -5)"; ((failed++))
fi
if [[ "$sb_hash" == *"10"* ]]; then
    printf "  ${GREEN}PASS${NC}  leading # literal not a shebang\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  leading # literal not a shebang\n"
    printf "    Expected: 10\n    Got:      %s\n" "$(echo "$sb_hash" | head -5)"; ((failed++))
fi

# The bundled hello.fs shebang example must keep working (loads cleanly, runs).
t0=$(date +%s.%N)
hello_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/hello.fs" 2>&1)
t1=$(date +%s.%N)
ms=$(elapsed_ms "$t0" "$t1")
update_slowest "$ms" "examples/hello.fs"
if [[ "$hello_out" == *"*****"* && "$hello_out" == *"42"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/hello.fs\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/hello.fs\n"
    printf "    Expected: ***** and 42\n    Got:      %s\n" "$(echo "$hello_out" | head -8)"; ((failed++))
fi

# Tier 3: command-line arguments (argc/argv/arg/next-arg) and exit status.
# Under a script, argv[1] (the script) is shifted out, so the user's args are
# arg[1..] and argc counts the interpreter + remaining user args.
args_dir="$(mktemp -d)"
# walk all args with next-arg, and report argc
printf 'argc @ . cr\n: w begin next-arg dup while type space repeat 2drop ; w cr\nbye\n' > "$args_dir/walk.fs"
# index a specific arg and an out-of-range one
printf '1 arg type cr\n5 arg . . cr\nbye\n' > "$args_dir/idx.fs"
# exit status
printf '7 bye-code\n' > "$args_dir/code.fs"

t0=$(date +%s.%N)
walk_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$args_dir/walk.fs" alpha beta gamma 2>&1)
idx_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$args_dir/idx.fs" alpha beta 2>&1)
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$args_dir/code.fs" >/dev/null 2>&1; code_status=$?
echo_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/echo.fs" one two three 2>/dev/null)
rm -rf "$args_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "script args"

# argc = interpreter + 3 user args = 4, and next-arg yields all three
if [[ "$walk_out" == *"4"* && "$walk_out" == *"alpha beta gamma"* ]]; then
    printf "  ${GREEN}PASS${NC}  script args (argc + next-arg)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  script args (argc + next-arg)\n"
    printf "    Expected: 4 and 'alpha beta gamma'\n    Got:      %s\n" "$(echo "$walk_out" | head -5)"; ((failed++))
fi
# 1 arg -> first user arg; 5 arg -> out of range (0 0)
if [[ "$idx_out" == *"alpha"* && "$idx_out" == *"0 0"* ]]; then
    printf "  ${GREEN}PASS${NC}  arg indexing + out-of-range\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  arg indexing + out-of-range\n"
    printf "    Expected: alpha and '0 0'\n    Got:      %s\n" "$(echo "$idx_out" | head -5)"; ((failed++))
fi
# bye-code sets the process exit status
if [[ "$code_status" == "7" ]]; then
    printf "  ${GREEN}PASS${NC}  bye-code exit status\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  bye-code exit status\n"
    printf "    Expected: 7\n    Got:      %s\n" "$code_status"; ((failed++))
fi
# the bundled echo.fs utility prints its args, with clean (banner-free) stdout
if [[ "$echo_out" == "one two three" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/echo.fs\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/echo.fs\n"
    printf "    Expected: 'one two three' (exact)\n    Got:      %s\n" "$(echo "$echo_out" | head -5)"; ((failed++))
fi

# Exit-on-error: a startup script that errors must exit non-zero instead of
# dropping into the REPL, so a Forth utility fails like a Unix program.
err_dir="$(mktemp -d)"
printf '.( start) cr nosuchword 42 .\n'  > "$err_dir/bad.fs"     # undefined word
printf 'drop\n'                          > "$err_dir/under.fs"   # stack underflow
printf '.( done) cr bye\n'               > "$err_dir/ok.fs"      # clean + bye
printf ': greet .( loaded) cr ;\n'       > "$err_dir/nobye.fs"   # clean, no bye

t0=$(date +%s.%N)
bad_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$err_dir/bad.fs" 2>&1); bad_status=$?
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$err_dir/under.fs" >/dev/null 2>&1; under_status=$?
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$err_dir/ok.fs" >/dev/null 2>&1; ok_status=$?
# A clean script with no bye still falls into the REPL: the piped line runs.
nobye_out=$(printf '999 . bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$err_dir/nobye.fs" 2>&1); nobye_status=$?
rm -rf "$err_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "script exit status"

# bad: reports the offending token, exits 1, and never reached the REPL prompt
if [[ "$bad_status" == "1" && "$bad_out" == *"nosuchword"* && "$bad_out" != *"> "* ]]; then
    printf "  ${GREEN}PASS${NC}  script error → exit 1, no REPL\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  script error → exit 1, no REPL\n"
    printf "    Expected: status 1, 'nosuchword', no prompt\n    Got:      status %s / %s\n" "$bad_status" "$(echo "$bad_out" | head -3)"; ((failed++))
fi
# stack underflow (guard-page fault) during a script also exits non-zero
if [[ "$under_status" != "0" ]]; then
    printf "  ${GREEN}PASS${NC}  script fault → non-zero exit\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  script fault → non-zero exit\n"
    printf "    Expected: non-zero\n    Got:      %s\n" "$under_status"; ((failed++))
fi
# regression: a clean script ending in bye exits 0
if [[ "$ok_status" == "0" ]]; then
    printf "  ${GREEN}PASS${NC}  clean script + bye → exit 0\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  clean script + bye → exit 0\n"
    printf "    Expected: 0\n    Got:      %s\n" "$ok_status"; ((failed++))
fi
# regression: a clean script WITHOUT bye still drops into the REPL (runs 999 .)
if [[ "$nobye_status" == "0" && "$nobye_out" == *"loaded"* && "$nobye_out" == *"999"* ]]; then
    printf "  ${GREEN}PASS${NC}  clean no-bye script → REPL still runs\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  clean no-bye script → REPL still runs\n"
    printf "    Expected: status 0, 'loaded' and '999'\n    Got:      status %s / %s\n" "$nobye_status" "$(echo "$nobye_out" | head -3)"; ((failed++))
fi

# File-output words: stdin/stdout/stderr handles + WRITE-FILE / WRITE-LINE.
# Run from script files (not piped REPL input), so the source is not echoed to
# stdout — essential for the stderr-separation check below.
out_dir="$(mktemp -d)"
printf 'stdin . stdout . stderr . cr bye\n'                 > "$out_dir/fds.fs"
printf ': t s" abc" stdout write-file . ; t cr bye\n'       > "$out_dir/wf.fs"
printf ': t s" L1" stdout write-line . ; t cr bye\n'        > "$out_dir/wl.fs"
printf ': t s" XYZZY" 99 write-file . ; t cr bye\n'         > "$out_dir/badfd.fs"
printf ': t s" STDERRMARK" stderr write-line drop ; t bye\n' > "$out_dir/err.fs"

t0=$(date +%s.%N)
fds_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$out_dir/fds.fs" 2>/dev/null)
wf_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$out_dir/wf.fs" 2>/dev/null)
wl_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$out_dir/wl.fs" 2>/dev/null)
badfd_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$out_dir/badfd.fs" 2>/dev/null)
err_drop=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$out_dir/err.fs" 2>/dev/null)
err_both=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$out_dir/err.fs" 2>&1)
rm -rf "$out_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "file-output words"

# stdin/stdout/stderr push 0/1/2
if [[ "$fds_out" == *"0 1 2"* ]]; then
    printf "  ${GREEN}PASS${NC}  stdin/stdout/stderr constants\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  stdin/stdout/stderr constants\n"
    printf "    Expected: 0 1 2\n    Got:      %s\n" "$(echo "$fds_out" | head -3)"; ((failed++))
fi
# WRITE-FILE writes the bytes to stdout and returns ior 0
if [[ "$wf_out" == *"abc0"* ]]; then
    printf "  ${GREEN}PASS${NC}  write-file → stdout, ior 0\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  write-file → stdout, ior 0\n"
    printf "    Expected: abc0\n    Got:      %s\n" "$(echo "$wf_out" | head -3)"; ((failed++))
fi
# WRITE-LINE appends a newline; the line and the ior end up on separate lines
if [[ "$wl_out" == *"L1"* && "$(printf '%s' "$wl_out" | sed -n '2p')" == "0 " ]]; then
    printf "  ${GREEN}PASS${NC}  write-line → stdout + newline\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  write-line → stdout + newline\n"
    printf "    Expected: 'L1' then '0 ' on next line\n    Got:      %s\n" "$(echo "$wl_out" | head -3)"; ((failed++))
fi
# Bad fd: nothing written, ior is EBADF (9), not 0
if [[ "$badfd_out" == *"9"* && "$badfd_out" != *"XYZZY"* ]]; then
    printf "  ${GREEN}PASS${NC}  write-file bad fd → ior 9, no output\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  write-file bad fd → ior 9, no output\n"
    printf "    Expected: '9', no 'XYZZY'\n    Got:      %s\n" "$(echo "$badfd_out" | head -3)"; ((failed++))
fi
# stderr is a distinct stream: dropped by 2>/dev/null, present under 2>&1
if [[ "$err_drop" != *"STDERRMARK"* && "$err_both" == *"STDERRMARK"* ]]; then
    printf "  ${GREEN}PASS${NC}  write-line → stderr (separate from stdout)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  write-line → stderr (separate from stdout)\n"
    printf "    Expected: absent under 2>/dev/null, present under 2>&1\n    Got:      drop=%s both=%s\n" "$err_drop" "$err_both"; ((failed++))
fi

# The bundled lines.fs utility: data lines → stdout, count → stderr (a clean
# split), and a usage error + non-zero exit when no arguments are given.
t0=$(date +%s.%N)
lines_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/lines.fs" alpha beta 2>/dev/null)
lines_both=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/lines.fs" alpha beta 2>&1)
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/lines.fs" >/dev/null 2>&1; lines_noarg=$?
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/lines.fs"

# stdout carries only the data lines; the count goes to stderr
if [[ "$lines_out" == $'alpha\nbeta' && "$lines_both" == *"lines: 2"* ]]; then
    printf "  ${GREEN}PASS${NC}  examples/lines.fs (stdout/stderr split)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/lines.fs (stdout/stderr split)\n"
    printf "    Expected: stdout 'alpha<nl>beta', stderr 'lines: 2'\n    Got:      out=%s both=%s\n" "$lines_out" "$lines_both"; ((failed++))
fi
# no arguments → usage message + exit code 2
if [[ "$lines_noarg" == "2" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/lines.fs no-args → exit 2\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/lines.fs no-args → exit 2\n"
    printf "    Expected: 2\n    Got:      %s\n" "$lines_noarg"; ((failed++))
fi

# File-access words: open-file / read-file / close-file, file-size, and a
# create-file + write-file + reopen roundtrip. Run from a script (s" is
# compile-only) reading a fixture file. ." prints at runtime (unlike .().
fa_dir="$(mktemp -d)"
printf 'hello' > "$fa_dir/data.txt"        # 5 bytes, no trailing newline
cat > "$fa_dir/fa.fs" <<FAEOF
create fabuf 128 allot
: t
   s" $fa_dir/data.txt" r/o open-file drop          ( fileid )
   dup file-size drop drop ." SZ=" . cr             ( fileid )
   >r fabuf 128 r@ read-file drop ." RD=" fabuf swap type cr
   r> close-file drop
   s" $fa_dir/out.txt" w/o create-file drop >r
   s" WROTE" r@ write-file drop r> close-file drop
   s" $fa_dir/missing" r/o open-file ." MISS=" . drop cr ;
t bye
FAEOF
t0=$(date +%s.%N)
fa_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$fa_dir/fa.fs" 2>/dev/null)
fa_disk=$(cat "$fa_dir/out.txt" 2>/dev/null)
rm -rf "$fa_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "file-access words"

if [[ "$fa_out" == *"SZ=5"* ]]; then
    printf "  ${GREEN}PASS${NC}  file-size\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  file-size\n    Expected: SZ=5\n    Got:      %s\n" "$fa_out"; ((failed++))
fi
if [[ "$fa_out" == *"RD=hello"* ]]; then
    printf "  ${GREEN}PASS${NC}  open-file + read-file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  open-file + read-file\n    Expected: RD=hello\n    Got:      %s\n" "$fa_out"; ((failed++))
fi
if [[ "$fa_out" == *"MISS=2"* ]]; then
    printf "  ${GREEN}PASS${NC}  open-file missing → ior 2\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  open-file missing → ior 2\n    Expected: MISS=2\n    Got:      %s\n" "$fa_out"; ((failed++))
fi

# fam is an abstract enum translated by the platform layer; an out-of-range
# fam must fail like a failed open with ior EINVAL, not reach the OS as
# arbitrary flag bits.
assert_contains "open-file bad fam -> EINVAL"  's" nofile.xyz" 7 open-file swap drop einval = .'  "-1"
if [[ "$fa_disk" == "WROTE" ]]; then
    printf "  ${GREEN}PASS${NC}  create-file + write-file roundtrip\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  create-file + write-file roundtrip\n    Expected: WROTE\n    Got:      %s\n" "$fa_disk"; ((failed++))
fi

# delete-file and reposition-file. Each answer is an ior on a line of its own,
# compared as a whole, and the directory afterwards says what was really done.
df_dir="$(mktemp -d)"
df_a=$(printf 'a%.0s' $(seq 1 255))
mkdir "$df_dir/sub"; printf 'x' > "$df_dir/gone.txt"; printf 'keep' > "$df_dir/target"
ln -s target "$df_dir/link"; printf 'x' > "$df_dir/$df_a"; printf '0123456789' > "$df_dir/pos.txt"
cat > "$df_dir/df.fs" <<'DFEOF'
create dfbuf 300 allot   dfbuf 300 char a fill
: ior ( n -- ) . cr ;
s" gone.txt" delete-file ior            \ there: 0
s" gone.txt" delete-file ior            \ not there any more: ENOENT
s" sub" delete-file ior                 \ a directory: EISDIR
s" link" delete-file ior                \ the link goes, its target stays
dfbuf 256 delete-file ior               \ too long: refused, never shortened
0 value fid
s" pos.txt" r/w open-file ior to fid
4 0 fid reposition-file ior
dfbuf 3 fid read-file ior drop  dfbuf 3 type cr
0 0 fid reposition-file ior
dfbuf 80 fid read-line ior drop drop  dfbuf 4 type cr
1 0 fid reposition-file ior
s" XY" fid write-file ior
fid file-size ior fid reposition-file ior
s" end" fid write-file ior
0 1 fid reposition-file ior             \ past any 64-bit offset: EINVAL
-1 0 fid reposition-file ior            \ negative to the platform: EINVAL
fid close-file ior
0 0 fid reposition-file ior             \ closed: EBADF
s" true" r/o open-pipe ior to fid        \ prints nothing: we close it unread
0 0 fid reposition-file ior             \ a pipe has no position: ESPIPE
fid close-pipe ior drop
depth ior
0 bye-code
DFEOF
df_forth="${FORTH/.\//$PWD/}"
df_got=$(cd "$df_dir" && printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $df_forth df.fs 2>&1 | sed 's/ *$//' | tr '\n' ' ')
df_want="0 2 21 0 36 0 0 0 456 0 0 0123 0 0 0 0 0 22 22 0 9 0 29 0 0 "
df_ls=$(ls "$df_dir" | tr '\n' ' ')
if [ "$df_got" = "$df_want" ] && [ "$df_ls" = "$df_a df.fs pos.txt sub target " ]; then
    printf "  ${GREEN}PASS${NC}  delete-file and reposition-file answer the right ior\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  delete-file/reposition-file\n    Got: %q\n    ls:  %q\n" "$df_got" "$df_ls"; ((failed++))
fi
df_pos=$(cat "$df_dir/pos.txt")
if [ "$df_pos" = "0XY3456789end" ]; then
    printf "  ${GREEN}PASS${NC}  reposition-file: writes land where it points, and at the end\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  reposition-file write position\n    Got: %q\n" "$df_pos"; ((failed++))
fi
rm -rf "$df_dir"

# INCLUDE error recovery: a compile-time error in an included file (an undefined
# word inside a :) must recover cleanly — the REPL keeps going (regression: it
# left source_addr pointing at the freed mmap → wedge/segfault). Also, tokens
# after `include <file>` on the same line must run (source pointers restored).
inc_dir="$(mktemp -d)"
inc_forth="${FORTH/.\//$PWD/}"          # absolute path (these subshells cd away)
printf ': c1 nosuchword ;\n' > "$inc_dir/bad.fs"
printf ': g1 7 ;\n' > "$inc_dir/good.fs"
inc_recover=$( cd "$inc_dir" && printf 'include bad.fs\n5 6 + . bye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $inc_forth 2>&1 )
inc_rest=$( cd "$inc_dir" && printf 'include good.fs g1 . bye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $inc_forth 2>&1 )
# A refused defining word must CONSUME its name. Left in the input stream, the
# interpreter reads it as the next word to run — so refusing `: canary 99 ;`
# and then EXECUTING an already-defined `canary` was possible. Harmless canary,
# asserted by its absence.
printf ': canary ." CANARY-RAN" ;\n' > "$inc_dir/canary.fs"
cn_out=$(printf 'include %s/canary.fs\n: outerw [ : canary 99 ; ] 1 ;\nbye\n' "$inc_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
# ...and the BODY must not run either: refusing has to abort the line, or the
# interpreter walks on through `canary ;` one token at a time.
cb_out=$(printf 'include %s/canary.fs\n: outerw [ : x canary ; ] 1 ;\ndepth .\nstate @ .\nbye\n' "$inc_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
# ...and the session must SURVIVE it. The refusal happens with a definition
# open, so the abort has to abandon that definition: leave its header as LATEST
# and still HIDDEN and this very guard refuses every later definition — the
# session could then never define another word.
sv2_out=$(printf ': outerw [ : x 1 ; ] 1 ;\n: fresh 7 ;\nfresh .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
if printf '%s' "$sv2_out" | grep -q '7  ok' \
   && ! printf '%s' "$sv2_out" | grep -q 'definition still open: fresh'; then
    printf "  ${GREEN}PASS${NC}  after a refusal the session can still define words\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  refusal wedged later definitions\n    Got: %q\n" "$sv2_out"; ((failed++))
fi
if printf '%s' "$cb_out" | grep -q 'definition still open: x' \
   && ! printf '%s' "$cb_out" | grep -q 'CANARY-RAN' \
   && printf '%s' "$cb_out" | grep -q '^0 ' ; then
    printf "  ${GREEN}PASS${NC}  a refused definition's body is not executed; the line aborts\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  refused body leaked into the interpreter\n    Got: %q\n" "$cb_out"; ((failed++))
fi
if printf '%s' "$cn_out" | grep -q 'definition still open: canary' \
   && ! printf '%s' "$cn_out" | grep -q 'CANARY-RAN'; then
    printf "  ${GREEN}PASS${NC}  a refused definition name is consumed, not executed\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  refused name leaked into the interpreter\n    Got: %q\n" "$cn_out"; ((failed++))
fi
rm -rf "$inc_dir"
if [[ "$inc_recover" == *"11"* ]]; then
    printf "  ${GREEN}PASS${NC}  INCLUDE recovers from a compile error (REPL keeps going)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  INCLUDE compile-error recovery\n    Expected 11\n    Got: %q\n" "$inc_recover"; ((failed++))
fi
if [[ "$inc_rest" == *"7"* ]]; then
    printf "  ${GREEN}PASS${NC}  tokens after 'include <file>' on the same line run\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tokens after include\n    Expected 7\n    Got: %q\n" "$inc_rest"; ((failed++))
fi

# =========================================================================
# NEEDS-CMD / NEEDS-LIB — what a file needs from the machine
# =========================================================================
# The PATH walk is exercised against a directory we build, not against
# whatever this machine happens to have installed: an executable, a file with
# the same name but no execute bit, and a DIRECTORY with the same name. The
# last two are the interesting ones — each is found by exactly one half of
# (exec?), so dropping either the faccessat or the newfstatat turns one of
# these tests red.
nd_dir="$(mktemp -d)"
nd_forth="${FORTH/.\//$PWD/}"           # absolute: these subshells set PATH
mkdir -p "$nd_dir/bin" "$nd_dir/plain" "$nd_dir/asdir"
printf '#!/bin/sh\necho hi\n' > "$nd_dir/bin/nd-tool"      ; chmod 755 "$nd_dir/bin/nd-tool"
printf 'not executable\n'     > "$nd_dir/plain/nd-tool"    ; chmod 644 "$nd_dir/plain/nd-tool"
mkdir -p "$nd_dir/asdir/nd-tool"                           # a directory, X_OK passes
# Resolve the runner to an absolute path BEFORE anyone touches PATH. On ARM64
# $FORTH is "qemu-aarch64-static -L <sysroot> <binary>", and a test PATH that
# does not contain qemu makes `env` fail to find it — which looks exactly like
# a BasicForth answer of "not found" to every negative test here.
read -r -a nd_cmd <<< "$nd_forth"
nd_cmd[0]="$(command -v "${nd_cmd[0]}" 2>/dev/null || printf '%s' "${nd_cmd[0]}")"

nd_run() {                              # nd_run <PATH value|UNSET> <forth input>
    # PATH goes to the forth process only, via env: setting it for the whole
    # command would hide `timeout` itself, and every test would "pass" on a
    # shell error instead of on BasicForth's answer.
    # Drop the prompt echoes, as assert_result does: the REPL echoes each input
    # line, so a marker word written in the INPUT would otherwise satisfy a test
    # looking for it in the OUTPUT.
    local envset=(env PATH="$1")
    [ "$1" = UNSET ] && envset=(env -u PATH)
    printf '%s\n' "$2" | timeout 5 "${envset[@]}" BASICFORTH_PATH="$FORTH_LIB" "${nd_cmd[@]}" 2>&1 \
        | sed '/^> /d; /^>$/d'
}
# Every case goes through a FILE, because that is where a dep block lives and
# because only a file shows the whole effect: at the prompt a failure abandons
# one line, but in a file it must stop the load with the definitions below it
# never reached. FOUND is printed by the line after the requirement.
cat > "$nd_dir/probe.fs" <<'NDEOF'
needs-cmd nd-tool     chmod it   \ this comment must not reach the message
." FOUND" cr
: nd-word  ." NDWORD" cr ;
NDEOF
printf 'needs-cmd %s/bin/nd-tool\n." FOUND" cr\n' "$nd_dir" > "$nd_dir/abs.fs"
printf 'needs-cmd %s/bin/nope\n." FOUND" cr\n'    "$nd_dir" > "$nd_dir/absmiss.fs"
nd_load() {                             # nd_load <PATH value> <file>
    # FIND, not the word's own output: `: nd-word ." NDWORD" ;` would not print
    # anything at load time even if it HAD been compiled, so only asking the
    # dictionary shows whether the load got that far. Printing a word ("DEFINED")
    # rather than the raw flag — an xt that happens to end in 0 would match a
    # substring test for "0".
    # `if` is compile-only, so the lookup lives in a definition; it parses the
    # name at RUN time, which is why the name follows the call.
    nd_run "$1" "require $nd_dir/$2
: nd? parse-name find if drop .\" DEFINED\" cr else 2drop then ;
nd? nd-word
bye"
}
nd_found=$(nd_load  "$nd_dir/bin"    probe.fs)
nd_noexec=$(nd_load "$nd_dir/plain"  probe.fs)
nd_isdir=$(nd_load  "$nd_dir/asdir"  probe.fs)
nd_later=$(nd_load  "$nd_dir/plain:$nd_dir/asdir:$nd_dir/bin" probe.fs)
# A name with a / is used as-is: no search, so an empty PATH cannot hide it,
# and a PATH holding a same-named executable cannot supply a missing one.
nd_abs=$(nd_load     "/nowhere"    abs.fs)
nd_absmiss=$(nd_load "$nd_dir/bin" absmiss.fs)

# An EMPTY PATH element means the current directory, in every position — this
# is measured behavior of /bin/sh, not a reading of the spec, and it matters
# because the shell is what will actually run the command. PATH holds one more
# element than it has colons, so "a:" and ":" and "" all end in an empty one
# and a walk that stops when the characters run out never sees it.
nd_cd_load() {                          # nd_cd_load <PATH value> <file>
    ( cd "$nd_dir/bin" && nd_load "$1" "$2" )
}
nd_empty_only=$(nd_cd_load  ""                    probe.fs)   # "" is one empty element
nd_empty_lead=$(nd_cd_load  ":/nowhere"           probe.fs)
nd_empty_mid=$(nd_cd_load   "/nowhere::/nowhere2" probe.fs)
nd_empty_tail=$(nd_cd_load  "/nowhere:"           probe.fs)
# UNSET is not the same as empty: the shell falls back to a built-in default
# and does NOT search the current directory. A tool sitting right there must
# NOT be found, while a system command still is.
nd_unset_cwd=$(nd_cd_load  UNSET probe.fs)
printf 'needs-cmd sh\n." FOUND" cr\n' > "$nd_dir/shprobe.fs"
nd_unset_sys=$(nd_cd_load  UNSET shprobe.fs)
rm -rf "$nd_dir"

if [[ "$nd_found" == *FOUND* ]]; then
    printf "  ${GREEN}PASS${NC}  needs-cmd finds an executable on PATH\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  needs-cmd missed an executable on PATH\n    Got: %q\n" "$nd_found"; ((failed++))
fi
if [[ "$nd_noexec" != *FOUND* && "$nd_noexec" == *"needs the command nd-tool -- chmod it"* ]]; then
    printf "  ${GREEN}PASS${NC}  a file on PATH without the execute bit is not a command\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  non-executable accepted (or hint lost)\n    Got: %q\n" "$nd_noexec"; ((failed++))
fi
# Every negative test demands the MESSAGE, not just the absence of FOUND: a
# harness slip that stops forth from running at all produces neither.
if [[ "$nd_isdir" != *FOUND* && "$nd_isdir" == *"needs the command nd-tool"* ]]; then
    printf "  ${GREEN}PASS${NC}  a DIRECTORY on PATH is not a command (X_OK alone says yes)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a directory was accepted as a command\n    Got: %q\n" "$nd_isdir"; ((failed++))
fi
if [[ "$nd_later" == *FOUND* ]]; then
    printf "  ${GREEN}PASS${NC}  the search continues past unusable matches to a later PATH element\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  search stopped at the first same-named entry\n    Got: %q\n" "$nd_later"; ((failed++))
fi
nd_empty_bad=""                         # collect EVERY failing position, not the last
for nd_case in "only:$nd_empty_only" "lead:$nd_empty_lead" "mid:$nd_empty_mid" "tail:$nd_empty_tail"; do
    [[ "${nd_case#*:}" == *FOUND* ]] || nd_empty_bad+=" ${nd_case%%:*}"
done
if [ -z "$nd_empty_bad" ]; then
    printf "  ${GREEN}PASS${NC}  an empty PATH element means the current directory (all four positions)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  empty PATH element ignored at:%s\n    Got: %q\n" \
        "$nd_empty_bad" "$nd_empty_only$nd_empty_lead$nd_empty_mid$nd_empty_tail"; ((failed++))
fi
if [[ "$nd_unset_cwd" != *FOUND* && "$nd_unset_cwd" == *"needs the command nd-tool"* \
   && "$nd_unset_sys" == *FOUND* ]]; then
    printf "  ${GREEN}PASS${NC}  an UNSET PATH uses the default, and does not search the CWD\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unset-PATH fallback\n    Got: %q / %q\n" "$nd_unset_cwd" "$nd_unset_sys"; ((failed++))
fi
if [[ "$nd_abs" == *FOUND* \
   && "$nd_absmiss" != *FOUND* && "$nd_absmiss" == *"needs the command "*"/nope"* ]]; then
    printf "  ${GREEN}PASS${NC}  a name with a / is used as-is, with no PATH search\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  path-name handling\n    Got: %q / %q\n" "$nd_abs" "$nd_absmiss"; ((failed++))
fi
# The failing load names the file it came from, keeps the author's hint, drops
# the trailing comment, and never reaches the definition below it — `find`
# printing 0 is that definition's absence.
if [[ "$nd_noexec" == *"probe.fs: needs the command nd-tool -- chmod it"* \
   && "$nd_noexec" != *"must not reach"* && "$nd_noexec" != *DEFINED* ]]; then
    printf "  ${GREEN}PASS${NC}  a failed requirement names the file, cuts the comment, and stops the load\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  dep-block failure in a file\n    Got: %q\n" "$nd_noexec"; ((failed++))
fi

assert_result "needs-lib finds a library that loads"  "needs-lib libc.so.6  should be everywhere
.\" NLOK\" cr"  "NLOK"
assert_result "needs-lib reports one that does not"   "needs-lib libnosuch.so.99  no such thing"  \
    "needs the library libnosuch.so.99 -- no such thing"
# The probe keeps its handle for the DLOPEN that follows, and only for the
# name it actually probed — a cache that answered for any name would hand a
# library the handle of a different one.
assert_result "needs-lib hands its handle to dlopen"  \
    "needs-lib libc.so.6
include $FFI
s\" libc.so.6\" dlopen  s\" libc.so.6\" (lib-probed) =  . cr"  "-1"
# 0=, not the raw value: a cache that wrongly answered would print a handle
# address, and a substring test for "0" matches most addresses.
assert_result "the probe cache answers only for its own name"  \
    "needs-lib libc.so.6
s\" libm.so.6\" (lib-probed) 0= . cr"  "-1"

# ---------------------------------------------------------------------------
# DEPS reads a dep block WITHOUT loading the file, and the soft forms exist to
# be read by it. Fixtures rather than the shipped libraries: the interesting
# answers are the missing ones, and a machine that has everything installed
# would never produce them.
dp_dir="$(mktemp -d)"
read -r -a dp_cmd <<< "${FORTH/.\//$PWD/}"      # absolute: the runs below cd

# Each fixture ends in a print and a definition, so "did deps LOAD it" is
# answerable: the report must appear with no trace of either.
cat > "$dp_dir/dpmet.fs" <<'DPEOF'
\ a comment header: skipped, not the end of the block

require shellutil.fs
needs-lib libc.so.6        should be everywhere
." DPLOADED" cr
: dp-met-word ;
DPEOF
cat > "$dp_dir/dphard.fs" <<'DPEOF'
needs-lib libnosuch.so.99  install nosuch
." DPLOADED" cr
DPEOF
cat > "$dp_dir/dpsoft.fs" <<'DPEOF'
wants-lib libnosuch.so.99  install nosuch
." DPLOADED" cr
: dp-soft-word ;
DPEOF
cat > "$dp_dir/dpnone.fs" <<'DPEOF'
\ nothing declared here
: dp-none ;
DPEOF
# A requirement AFTER a non-dep line is not in the block: the scan stops at the
# first line that is neither blank, a comment, nor a requirement.
cat > "$dp_dir/dplate.fs" <<'DPEOF'
require shellutil.fs

: dp-late ;
needs-lib libnosuch.so.99  never reached
DPEOF
# The parent's own requirements are all met; the child's are not. The verdict
# has to carry that, and only the child's section may print.
printf 'require dpchild.fs\n'                        > "$dp_dir/dpparent.fs"
printf 'needs-lib libnosuch.so.99  install nosuch\n' > "$dp_dir/dpchild.fs"
printf 'require shellutil.fs\n'                      > "$dp_dir/dpok.fs"
# A require naming a file that is not there. This is the one path that walks
# BASICFORTH_PATH to the end without a hit, and a stack slip there is invisible
# in the line itself -- it shows up in the VERDICT, printed afterwards.
printf 'require dpnosuch.fs\n'                       > "$dp_dir/dpgonereq.fs"
# A chain longer than the queue. Following require is bounded, and a bound that
# truncates in SILENCE turns deps into the thing it exists to prevent: a report
# that says everything is fine because it stopped looking. A real game already
# follows 11 files, so this bound is reachable rather than theoretical.
for dp_i in $(seq 1 80); do
    printf 'require dpc%d.fs\n' $((dp_i + 1)) > "$dp_dir/dpc$dp_i.fs"
done
printf '\\ the end of the chain\n' > "$dp_dir/dpc81.fs"
# The same chain, with something genuinely missing in the part that IS read: a
# definite "will not load" outranks "I did not finish", because it stays true
# however much was left unread.
printf 'needs-lib libnosuch.so.99  install nosuch\nrequire dpc2.fs\n' > "$dp_dir/dpcut-miss.fs"

dp_run() {                              # dp_run <forth input>, from the fixture dir
    printf '%s\nbye\n' "$1" \
      | ( cd "$dp_dir" && timeout 10 env BASICFORTH_PATH="$FORTH_LIB" "${dp_cmd[@]}" 2>&1 ) \
      | sed '/^> /d; /^>$/d'
}
dp_met=$(dp_run    "deps dpmet")
dp_hard=$(dp_run   "deps dphard")
dp_soft=$(dp_run   "deps dpsoft")
dp_none=$(dp_run   "deps dpnone")
dp_late=$(dp_run   "deps dplate")
dp_nest=$(dp_run   "deps dpparent")
dp_quiet=$(dp_run  "deps dpok")
dp_ext=$(dp_run    "deps dpmet.fs")
dp_gone=$(dp_run   "deps dpnosuchfile")
dp_usage=$(dp_run  "deps")
dp_reqgone=$(dp_run "deps dpgonereq")
dp_cut=$(dp_run    "deps dpc1")
dp_cutmiss=$(dp_run "deps dpcut-miss")
dp_depth=$(dp_run "deps dpgonereq
depth . .\" |DEPTH\"")
dp_loaded=$(dp_run "require shellutil.fs
deps dpok")
# The soft forms must be SILENT at load time and must not stop the load. That
# silence is the whole contract speech.fs/voice.fs/disasm.fs rely on, and it is
# invisible in a passing report — only a real load shows it.
dp_load=$(dp_run "require dpsoft.fs
: dp? parse-name find if drop .\" DEFINED\" cr else 2drop then ;
dp? dp-soft-word")
rm -rf "$dp_dir"

if [[ "$dp_met" == *"require shellutil.fs"*"found"* \
   && "$dp_met" == *"needs-lib libc.so.6"*"ok"* \
   && "$dp_met" == *"dpmet.fs: all 2 requirements met"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps reports a satisfied dep block\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps on a satisfied dep block\n    Got: %q\n" "$dp_met"; ((failed++))
fi
# Loading is the thing deps must NOT do: neither the file's output nor its
# definitions may appear. Without this a scan that quietly INCLUDEd the file
# would pass every other test here.
if [[ "$dp_met" != *DPLOADED* && "$dp_met" != *DEFINED* ]]; then
    printf "  ${GREEN}PASS${NC}  deps does not load the file it reports on\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps loaded the file\n    Got: %q\n" "$dp_met"; ((failed++))
fi
# MISSING in capitals, and a verdict that says the load would fail — the hint
# has to survive too, since it is the only thing that says what to do.
if [[ "$dp_hard" == *"needs-lib libnosuch.so.99"*"MISSING -- install nosuch"* \
   && "$dp_hard" == *"dphard.fs will not load: 1 requirement missing"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps reports a missing hard requirement, with its hint\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps on a missing hard requirement\n    Got: %q\n" "$dp_hard"; ((failed++))
fi
# The same miss, declared softly, must reach the opposite verdict. Testing both
# against one fixture pair is the point: the difference is the wants-/needs-
# prefix and nothing else.
if [[ "$dp_soft" == *"wants-lib libnosuch.so.99"*"missing (optional) -- install nosuch"* \
   && "$dp_soft" == *"dpsoft.fs will load; 1 optional requirement missing"* \
   && "$dp_soft" != *"will not load"* ]]; then
    printf "  ${GREEN}PASS${NC}  a soft requirement is reported as optional, and still loads\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps on a missing soft requirement\n    Got: %q\n" "$dp_soft"; ((failed++))
fi
if [[ "$dp_load" == *DEFINED* && "$dp_load" != *"missing"* && "$dp_load" != *"MISSING"* \
   && "$dp_load" != *"wants-lib"* ]]; then
    printf "  ${GREEN}PASS${NC}  wants-lib is silent at load time and does not stop the load\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a soft requirement was not silent at load time\n    Got: %q\n" "$dp_load"; ((failed++))
fi
if [[ "$dp_none" == *"dpnone.fs: no requirements declared"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps says so when a file declares nothing\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps on a file with no dep block\n    Got: %q\n" "$dp_none"; ((failed++))
fi
if [[ "$dp_late" == *"dplate.fs: all 1 requirement met"* && "$dp_late" != *"libnosuch"* ]]; then
    printf "  ${GREEN}PASS${NC}  the dep block ends at the first line that is not one\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps read past the end of the dep block\n    Got: %q\n" "$dp_late"; ((failed++))
fi
# Following require is what makes the verdict honest: dpparent's own single
# requirement IS met, and it still cannot load.
if [[ "$dp_nest" == *"require dpchild.fs"*"found"* \
   && "$dp_nest" == *"dpchild.fs"* && "$dp_nest" == *"needs-lib libnosuch.so.99"*MISSING* \
   && "$dp_nest" == *"dpparent.fs will not load: 1 requirement missing"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps follows require, and a nested miss reaches the verdict\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps did not follow require\n    Got: %q\n" "$dp_nest"; ((failed++))
fi
# ...and stays quiet when it finds nothing there: shellutil.fs is scanned, and
# must not print a section of its own.
# Counted, not pattern-matched: a stray section header is a bare "shellutil.fs"
# line, which every substring test for the require line above it also matches.
dp_quiet_n=$(printf '%s\n' "$dp_quiet" | grep -c 'shellutil\.fs')
if [[ "$dp_quiet" == *"require shellutil.fs"*"found"* && "$dp_quiet_n" -eq 1 \
   && "$dp_quiet" == *"dpok.fs: all 1 requirement met"* ]]; then
    printf "  ${GREEN}PASS${NC}  a nested file with nothing missing prints no section\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a healthy nested file printed anyway (%s lines name it)\n    Got: %q\n" "$dp_quiet_n" "$dp_quiet"; ((failed++))
fi
# loaded vs found: the same require, before and after the file is in memory.
if [[ "$dp_quiet" == *"require shellutil.fs"*"found"* \
   && "$dp_loaded" == *"require shellutil.fs"*"loaded"* ]]; then
    printf "  ${GREEN}PASS${NC}  a require reads 'found' on disk and 'loaded' in memory\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  loaded/found not distinguished\n    Got: %q / %q\n" "$dp_quiet" "$dp_loaded"; ((failed++))
fi
if [[ "$dp_cut" == *"the check did not finish"* \
   && "$dp_cut" != *"all "*"requirements met"* && "$dp_cut" != *"will load"* ]]; then
    printf "  ${GREEN}PASS${NC}  a traversal that outruns the queue says so instead of claiming success\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  the file queue truncated silently\n    Got: %q\n" "$dp_cut"; ((failed++))
fi
if [[ "$dp_cutmiss" == *"will not load: 1 requirement missing"* \
   && "$dp_cutmiss" != *"did not finish"* ]]; then
    printf "  ${GREEN}PASS${NC}  a definite miss outranks an unfinished traversal\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  truncation hid a real miss\n    Got: %q\n" "$dp_cutmiss"; ((failed++))
fi
# The verdict is checked WITH its file name: a leak under the name prints some
# other part of the stack there while every line above stays perfectly correct.
if [[ "$dp_reqgone" == *"require dpnosuch.fs"*"MISSING -- not beside it, in . or on BASICFORTH_PATH"* \
   && "$dp_reqgone" == *"dpgonereq.fs will not load: 1 requirement missing"* \
   && "$dp_depth" == *"0 |DEPTH"* ]]; then
    printf "  ${GREEN}PASS${NC}  a require naming a file that is not there, and deps leaves the stack clean\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  missing-require handling\n    Got: %q / %q\n" "$dp_reqgone" "$dp_depth"; ((failed++))
fi
if [[ "$dp_ext" == *"dpmet.fs: all 2 requirements met"* \
   && "$dp_gone" == *"cannot find dpnosuchfile.fs"* \
   && "$dp_usage" == *"usage: deps <file>"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps takes the name with or without .fs, and says when it cannot find it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps name handling\n    Got: %q / %q / %q\n" "$dp_ext" "$dp_gone" "$dp_usage"; ((failed++))
fi

# DEPS resolves a requirement the way REQUIRE would FROM THAT FILE: beside the
# requiring file first. Every fixture above runs from the directory holding it,
# where "beside it" and "the current directory" are the same place, so none of
# them could tell. These run from somewhere else, with the package reached the
# way pkg-install leaves it -- lib/<name> linked to the package's src/ -- and
# before the fix `deps` called the package's own sibling MISSING and promised
# that a file would not load which then loaded.
dpb_root="$(mktemp -d)"; dpb_cwd="$(mktemp -d)"; dpb_decoy="$(mktemp -d)"
mkdir -p "$dpb_root/co/src" "$dpb_root/lib"
ln -s "$dpb_root/co/src" "$dpb_root/lib/dpbpk"
printf 'require dpbart.fs\n: dpb-main  dpb-art ;\n'                    > "$dpb_root/co/src/main.fs"
printf 'require dpbtiles.fs\n: dpb-art  ." the real sibling" cr ;\n'    > "$dpb_root/co/src/dpbart.fs"
printf '\\ a leaf\n'              > "$dpb_root/co/src/dpbtiles.fs"
# three deep, with the miss at the bottom: reading it at all means the leaf
# was found through its requirer's requirer
printf 'require dpbmid.fs\n'      > "$dpb_root/co/src/chain.fs"
printf 'require dpbleaf.fs\n'     > "$dpb_root/co/src/dpbmid.fs"
printf 'require dpbabsent.fs\n'   > "$dpb_root/co/src/dpbleaf.fs"
# a file of the sibling's name where the user happens to be standing, whose
# own requirement cannot be met: reading IT would report a miss
printf 'require dpbstranger.fs\n' > "$dpb_decoy/dpbart.fs"
dpb_run() {                             # dpb_run <cwd> <forth input>
    printf '%s\nbye\n' "$2" \
      | ( cd "$1" && timeout 10 env BASICFORTH_PATH="$FORTH_LIB:$dpb_root/lib" "${dp_cmd[@]}" 2>&1 ) \
      | sed '/^> /d; /^>$/d'
}
dpb_sib=$(dpb_run   "$dpb_cwd"   "deps dpbpk/main")
dpb_chain=$(dpb_run "$dpb_cwd"   "deps dpbpk/chain")
dpb_dec=$(dpb_run   "$dpb_decoy" "deps dpbpk/main")
dpb_load=$(dpb_run  "$dpb_decoy" "require dpbpk/main.fs
dpb-main")
rm -rf "$dpb_root" "$dpb_cwd" "$dpb_decoy"
if [[ "$dpb_sib" == *"require dpbart.fs"*"found"* \
   && "$dpb_sib" == *"dpbpk/main.fs: all 1 requirement met"* \
   && "$dpb_sib" != *"MISSING"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps finds a file beside the one requiring it, from another directory\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps and a sibling file\n    Got: %q\n" "$dpb_sib"; ((failed++))
fi
if [[ "$dpb_chain" == *"require dpbmid.fs"*"found"* \
   && "$dpb_chain" == *"dpbleaf.fs"*"require dpbabsent.fs"*"MISSING -- not beside it, in . or on BASICFORTH_PATH"* \
   && "$dpb_chain" == *"dpbpk/chain.fs will not load: 1 requirement missing"* ]]; then
    printf "  ${GREEN}PASS${NC}  deps follows siblings three deep, and still reports the one that is absent\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps and a chain of sibling files\n    Got: %q\n" "$dpb_chain"; ((failed++))
fi
# deps and require must agree, so the same decoy is put to both: require loads
# the package's own sibling (a word only that file defines then runs), and
# deps says it will.
if [[ "$dpb_dec" == *"dpbpk/main.fs: all 1 requirement met"* \
   && "$dpb_dec" != *"dpbstranger"* \
   && "$dpb_load" == *"the real sibling"* && "$dpb_load" != *"dpbstranger"* ]]; then
    printf "  ${GREEN}PASS${NC}  a same-named file in the working directory is not the one deps reads\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps read a decoy from the working directory\n    Got: %q / %q\n" "$dpb_dec" "$dpb_load"; ((failed++))
fi

# READ-LINE: one line at a time, terminator (and a CR before it) stripped, a
# blank line returns u2=0/flag=true, the last line without a trailing newline
# is still read, then EOF returns flag=false. Each line is bracketed [..] so
# empty lines and trailing whitespace are visible.
rl_dir="$(mktemp -d)"
printf 'alpha\nbeta\r\ngamma\n\ndelta' > "$rl_dir/in.txt"   # CRLF line 2, blank line 4, no final NL
cat > "$rl_dir/rl.fs" <<RLEOF
create lbuf 64 allot
: t
   s" $rl_dir/in.txt" r/o open-file drop >r
   begin lbuf 64 r@ read-line drop while
      ." [" lbuf swap stdout write-file drop ." ]" cr
   repeat drop
   r> close-file drop ." DONE" cr ;
t 0 bye-code
RLEOF
# One line per call with an undersized (4-char) buffer: a line that exactly
# fills the buffer ("abcd") consumes its terminator (NO phantom empty line), and
# a line longer than the buffer ("abcdefghij") fills the buffer and the rest is
# discarded so the next call starts at the following line. Expected:
#   abcd | 12 | abcd (efghij dropped) | Z
printf 'abcd\n12\nabcdefghij\nZ\n' > "$rl_dir/edge.txt"
cat > "$rl_dir/rledge.fs" <<RLEOF
create lbuf 4 allot
: t
   s" $rl_dir/edge.txt" r/o open-file drop >r
   begin lbuf 4 r@ read-line drop while
      ." [" lbuf swap stdout write-file drop ." ]" cr
   repeat drop
   r> close-file drop ." DONE" cr ;
t 0 bye-code
RLEOF
t0=$(date +%s.%N)
rl_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$rl_dir/rl.fs" 2>/dev/null)
rledge_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$rl_dir/rledge.fs" 2>/dev/null)
rm -rf "$rl_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "read-line"

rl_want=$'[alpha]\n[beta]\n[gamma]\n[]\n[delta]\nDONE'
if [[ "$rl_out" == "$rl_want" ]]; then
    printf "  ${GREEN}PASS${NC}  read-line (CRLF strip, blank line, no final newline, EOF)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  read-line (CRLF strip, blank line, no final newline, EOF)\n    Expected: %q\n    Got:      %q\n" "$rl_want" "$rl_out"; ((failed++))
fi
# exact-fill consumes terminator (no phantom blank); over-long truncates to u1
rledge_want=$'[abcd]\n[12]\n[abcd]\n[Z]\nDONE'
if [[ "$rledge_out" == "$rledge_want" ]]; then
    printf "  ${GREEN}PASS${NC}  read-line exact-fill terminator + over-long truncation\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  read-line exact-fill terminator + over-long truncation\n    Expected: %q\n    Got:      %q\n" "$rledge_want" "$rledge_out"; ((failed++))
fi

# The bundled cat.fs utility: concatenate files to stdout; missing file →
# stderr + exit 1; no args → usage + exit 2.
ca_dir="$(mktemp -d)"
printf 'AAA\n' > "$ca_dir/x"; printf 'BBB\n' > "$ca_dir/y"
t0=$(date +%s.%N)
cat_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat.fs" "$ca_dir/x" "$ca_dir/y" 2>/dev/null)
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat.fs" "$ca_dir/nope" >/dev/null 2>&1; cat_miss=$?
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat.fs" >/dev/null 2>&1; cat_noarg=$?
rm -rf "$ca_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/cat.fs"

if [[ "$cat_out" == $'AAA\nBBB' ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat.fs concatenates files\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat.fs concatenates files\n    Expected: AAA<nl>BBB\n    Got:      %s\n" "$cat_out"; ((failed++))
fi
if [[ "$cat_miss" == "1" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat.fs missing file → exit 1\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat.fs missing file → exit 1\n    Expected: 1\n    Got:      %s\n" "$cat_miss"; ((failed++))
fi
if [[ "$cat_noarg" == "2" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat.fs no-args → exit 2\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat.fs no-args → exit 2\n    Expected: 2\n    Got:      %s\n" "$cat_noarg"; ((failed++))
fi
# A read error must not be silently swallowed: a directory opens but read-file
# returns EISDIR, so cat must exit non-zero.
cd_dir="$(mktemp -d)"; mkdir -p "$cd_dir/sub"
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat.fs" "$cd_dir/sub" >/dev/null 2>&1; cat_rderr=$?
rm -rf "$cd_dir"
if [[ "$cat_rderr" != "0" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat.fs read error → non-zero\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat.fs read error → non-zero\n    Expected: non-zero\n    Got:      %s\n" "$cat_rderr"; ((failed++))
fi

# The companion cat-lines.fs reads with READ-LINE instead of READ-FILE. It
# concatenates the same way, but being line-oriented it normalizes CRLF to LF.
cl_dir="$(mktemp -d)"
printf 'AAA\nBBB\n' > "$cl_dir/x"; printf 'one\r\ntwo\r\n' > "$cl_dir/crlf"
t0=$(date +%s.%N)
cl_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat-lines.fs" "$cl_dir/x" "$cl_dir/x" 2>/dev/null)
cl_crlf=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat-lines.fs" "$cl_dir/crlf" 2>/dev/null)
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat-lines.fs" "$cl_dir/nope" >/dev/null 2>&1; cl_miss=$?
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/cat-lines.fs" >/dev/null 2>&1; cl_noarg=$?
rm -rf "$cl_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/cat-lines.fs"

if [[ "$cl_out" == $'AAA\nBBB\nAAA\nBBB' ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat-lines.fs concatenates files\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat-lines.fs concatenates files\n    Expected: AAA<nl>BBB<nl>AAA<nl>BBB\n    Got:      %q\n" "$cl_out"; ((failed++))
fi
if [[ "$cl_crlf" == $'one\ntwo' ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat-lines.fs normalizes CRLF to LF\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat-lines.fs normalizes CRLF to LF\n    Expected: one<nl>two (no CR)\n    Got:      %q\n" "$cl_crlf"; ((failed++))
fi
if [[ "$cl_miss" == "1" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat-lines.fs missing file → exit 1\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat-lines.fs missing file → exit 1\n    Expected: 1\n    Got:      %s\n" "$cl_miss"; ((failed++))
fi
if [[ "$cl_noarg" == "2" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/cat-lines.fs no-args → exit 2\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/cat-lines.fs no-args → exit 2\n    Expected: 2\n    Got:      %s\n" "$cl_noarg"; ((failed++))
fi

# The bundled sort.fs utility: sort a file's lines into <name>_sorted.<ext>.
so_dir="$(mktemp -d)"
printf 'cherry\napple\nbanana\napple\n' > "$so_dir/u.txt"
t0=$(date +%s.%N)
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/sort.fs" "$so_dir/u.txt" >/dev/null 2>&1; sort_exit=$?
sort_out=$(cat "$so_dir/u_sorted.txt" 2>/dev/null)
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/sort.fs" >/dev/null 2>&1; sort_noarg=$?
rm -rf "$so_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/sort.fs"

# byte-order ascending, output written to the _sorted file, exit 0
if [[ "$sort_out" == $'apple\napple\nbanana\ncherry' && "$sort_exit" == "0" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/sort.fs sorts lines\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/sort.fs sorts lines\n    Expected: apple/apple/banana/cherry, exit 0\n    Got:      exit %s / %s\n" "$sort_exit" "$sort_out"; ((failed++))
fi
if [[ "$sort_noarg" == "2" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/sort.fs no-args → exit 2\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/sort.fs no-args → exit 2\n    Expected: 2\n    Got:      %s\n" "$sort_noarg"; ((failed++))
fi

# Read error must fail loudly, not produce empty output with exit 0: a directory
# opens fine but read-file returns EISDIR.
re_dir="$(mktemp -d)"; mkdir -p "$re_dir/sub.txt"
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/sort.fs" "$re_dir/sub.txt" >/dev/null 2>&1; sort_rderr=$?
[ -e "$re_dir/sub_sorted.txt" ] && re_made=yes || re_made=no
rm -rf "$re_dir"
if [[ "$sort_rderr" != "0" && "$re_made" == "no" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/sort.fs read error → non-zero, no output\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/sort.fs read error → non-zero, no output\n    Got:      exit %s, output-made=%s\n" "$sort_rderr" "$re_made"; ((failed++))
fi

# examples/tac.fs — the heap showcase. Reverses stdin's lines into a buffer
# that grows via RESIZE (a pipe's size is unknown). Large input forces several
# doublings from the 256-byte start, exercising ALLOCATE / RESIZE / FREE.
tac_small=$(printf 'one\ntwo\nthree\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH "$REPO_ROOT/examples/tac.fs" 2>/dev/null)
tac_nonl=$(printf 'a\nb\nc' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH "$REPO_ROOT/examples/tac.fs" 2>/dev/null)
tac_dir="$(mktemp -d)"
seq 1 2000 > "$tac_dir/big.txt"
awk '{ a[NR]=$0 } END { for (i=NR; i>=1; i--) print a[i] }' "$tac_dir/big.txt" > "$tac_dir/ref.txt"
t0=$(date +%s.%N)
BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$REPO_ROOT/examples/tac.fs" < "$tac_dir/big.txt" > "$tac_dir/got.txt" 2>/dev/null
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "examples/tac.fs"
diff -q "$tac_dir/got.txt" "$tac_dir/ref.txt" >/dev/null && tac_big=ok || tac_big=bad
tac_empty=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH "$REPO_ROOT/examples/tac.fs" 2>/dev/null; printf 'X%s' "$?")
rm -rf "$tac_dir"

if [[ "$tac_small" == $'three\ntwo\none' ]]; then
    printf "  ${GREEN}PASS${NC}  examples/tac.fs reverses lines\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/tac.fs reverses lines\n    Expected: three/two/one\n    Got:      %q\n" "$tac_small"; ((failed++))
fi
if [[ "$tac_nonl" == $'cb\na' ]]; then
    printf "  ${GREEN}PASS${NC}  examples/tac.fs no final newline (GNU semantics)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/tac.fs no final newline\n    Expected: cb<nl>a\n    Got:      %q\n" "$tac_nonl"; ((failed++))
fi
if [[ "$tac_big" == "ok" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/tac.fs large input (RESIZE growth)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/tac.fs large input (RESIZE growth)\n"; ((failed++))
fi
if [[ "$tac_empty" == "X0" ]]; then
    printf "  ${GREEN}PASS${NC}  examples/tac.fs empty input → empty, exit 0\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  examples/tac.fs empty input → empty, exit 0\n    Got:      %q\n" "$tac_empty"; ((failed++))
fi
# A stdout write failure must fail loudly, not exit 0 with truncated output.
# /dev/full always returns ENOSPC on write (Linux); skip where it is absent.
if [ -w /dev/full ]; then
    printf 'a\nb\nc\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH "$REPO_ROOT/examples/tac.fs" >/dev/full 2>/dev/null; tac_werr=$?
    if [[ "$tac_werr" != "0" ]]; then
        printf "  ${GREEN}PASS${NC}  examples/tac.fs write error → non-zero exit\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  examples/tac.fs write error → non-zero exit\n    Expected: non-zero\n    Got:      %s\n" "$tac_werr"; ((failed++))
    fi
fi

# Module persistence: SAVE <name> / LOAD / RELOAD / NEW over named, cwd-relative
# files (no more magic session.fs). Capture only runs in an interactive session,
# so the tests force it on with BASICFORTH_SESSION=1; subshells cd to a tmpdir.
sv_dir="$(mktemp -d)"
# Harness uses a relative binary path (./basicforth); resolve it to absolute since
# these subshells cd elsewhere.
sv_forth="${FORTH/.\//$PWD/}"
t0=$(date +%s.%N)
# Session 1: a multi-line def, a one-liner, a transient action, and a bare ALLOT
# (moves HERE but defines no word — must NOT be captured); save to mod.fs.
( cd "$sv_dir" && printf ': dbl dup + ;\n: tri\n  dup dup * *\n;\n42 .\n100 allot\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
sv_file=$(cat "$sv_dir/mod.fs" 2>/dev/null)
# `basicforth mod.fs` loads the module: its words are defined, capture is on.
sv_reload=$( cd "$sv_dir" && printf '7 dbl . 3 tri . bye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null )
# Idempotent: load, define nothing, bare save (→ current file) → file unchanged.
cp "$sv_dir/mod.fs" "$sv_dir/before"
( cd "$sv_dir" && printf 'save\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1 )
diff -q "$sv_dir/before" "$sv_dir/mod.fs" >/dev/null && sv_idem=ok || sv_idem=bad
# Cumulative: load, add a word, save → the file keeps the old ones too.
( cd "$sv_dir" && printf ': sq dup * ;\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1 )
sv_cumul=$(cat "$sv_dir/mod.fs")
rm -rf "$sv_dir"
# Session OFF (no env, piped stdin not a tty): no capture; SAVE <name> writes
# nothing (the log is empty), so no file is made.
off_dir="$(mktemp -d)"
( cd "$off_dir" && printf ': zzz 9 ;\nsave mod.fs\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
[ -e "$off_dir/mod.fs" ] && sv_off=made || sv_off=none
rm -rf "$off_dir"
# A failed save never destroys an existing file (atomic .new + rename): block the
# temp by pre-creating mod.fs.new as a directory, so create-file on it fails.
fail_dir="$(mktemp -d)"
printf 'PRECIOUS\n' > "$fail_dir/mod.fs"
mkdir "$fail_dir/mod.fs.new"
( cd "$fail_dir" && printf ': c 3 ;\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
sv_safe=$(cat "$fail_dir/mod.fs" 2>/dev/null)
rm -rf "$fail_dir"
# An empty (0-byte) module file loads cleanly, not wedging the REPL.
empty_dir="$(mktemp -d)"
: > "$empty_dir/mod.fs"
sv_empty=$( cd "$empty_dir" && printf '3 4 + . bye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null )
rm -rf "$empty_dir"
# -session / reload loop: in one run a word works, -session forgets it, reload
# brings it back from the file.
rl_dir="$(mktemp -d)"
printf ': widget 100 ;\n' > "$rl_dir/mod.fs"
rl_loop=$( cd "$rl_dir" && printf 'widget .\n-session\nwidget\nreload\nwidget .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null )
# The saved file stays PURE definitions (-session / reload / save are never captured).
( cd "$rl_dir" && printf -- '-session\nreload\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1 )
rl_pure=$(cat "$rl_dir/mod.fs" 2>/dev/null)
# reload picks up an external edit to the module file.
printf ': widget 999 ;\n' > "$rl_dir/mod.fs"
rl_edit=$( cd "$rl_dir" && printf 'reload\nwidget . bye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null )
rm -rf "$rl_dir"
# A broken module: interactive `basicforth bad.fs` reports the error and DROPS TO
# THE REPL (so you can fix it), the REPL keeps working...
bad_dir="$(mktemp -d)"
printf ': good 1 ;\n: bad nosuchword ;\n' > "$bad_dir/mod.fs"
rl_bad=$( cd "$bad_dir" && printf '5 6 + . bye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
# ...but non-interactively the same broken module exits non-zero (Unix utility).
( cd "$bad_dir" && printf '5 6 + . bye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1 )
rl_bad_code=$?
rm -rf "$bad_dir"
# LOAD <file> swaps the module mid-session; NEW clears it to a clean slate.
sw_dir="$(mktemp -d)"
printf ': alpha 1 ;\n' > "$sw_dir/a.fs"
printf ': beta 2 ;\n' > "$sw_dir/b.fs"
rl_swap=$( cd "$sw_dir" && printf 'alpha .\nload b.fs\nbeta .\nalpha\nnew\nbeta\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth a.fs 2>&1 )
rm -rf "$sw_dir"
# reload outside an interactive session is a no-op (no active session).
scope_dir="$(mktemp -d)"
printf ': secret 123 ;\n' > "$scope_dir/mod.fs"
rl_scope=$( cd "$scope_dir" && printf 'reload\nsecret . bye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
rm -rf "$scope_dir"
# Graceful degradation when boot-time getcwd fails (startup dir removed out from
# under the process): the REPL must keep working — confirm it still evaluates.
gone_dir="$(mktemp -d)"
gone_out=$( cd "$gone_dir" && rmdir "$gone_dir" && printf '3 4 + .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "module persistence"

# `100 allot` IS captured: it moved HERE, so it is dictionary state a replay
# needs (the same rule that keeps a CREATE'd table's data rows). `42 .` moved
# neither pointer, so it stays out.
if [[ "$sv_file" == *": dbl dup + ;"* && "$sv_file" == *"dup dup * *"* \
      && "$sv_file" != *"42 ."* && "$sv_file" == *"100 allot"* ]]; then
    printf "  ${GREEN}PASS${NC}  SAVE <name> captures definitions (multi-line) + dictionary-moving lines, not transient actions\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SAVE captures definitions + dict-moving lines, not transient actions\n    Got: %q\n" "$sv_file"; ((failed++))
fi
if [[ "$sv_reload" == *"14"* && "$sv_reload" == *"27"* ]]; then
    printf "  ${GREEN}PASS${NC}  basicforth <module> loads the saved definitions\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  loading a module\n    Expected 14 and 27\n    Got: %q\n" "$sv_reload"; ((failed++))
fi
if [[ "$sv_idem" == "ok" ]]; then
    printf "  ${GREEN}PASS${NC}  bare SAVE is idempotent (re-save unchanged)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SAVE is idempotent\n"; ((failed++))
fi
if [[ "$sv_cumul" == *": dbl dup + ;"* && "$sv_cumul" == *": sq dup * ;"* ]]; then
    printf "  ${GREEN}PASS${NC}  SAVE is cumulative (adds new defs, keeps old)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SAVE is cumulative\n    Got: %q\n" "$sv_cumul"; ((failed++))
fi
if [[ "$sv_off" == "none" ]]; then
    printf "  ${GREEN}PASS${NC}  no capture / no file written when not interactive\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unexpected file created when session inactive\n"; ((failed++))
fi
if [[ "$sv_safe" == "PRECIOUS" ]]; then
    printf "  ${GREEN}PASS${NC}  a failed save preserves the existing file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a failed save destroyed the file\n    Got: %q\n" "$sv_safe"; ((failed++))
fi
if [[ "$sv_empty" == *"7"* ]]; then
    printf "  ${GREEN}PASS${NC}  an empty module file loads without wedging the REPL\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  empty module file wedged the REPL\n    Expected 7\n    Got: %q\n" "$sv_empty"; ((failed++))
fi
if [[ "$rl_loop" == *"100"*"100"* && "$rl_loop" == *"? widget"* ]]; then
    printf "  ${GREEN}PASS${NC}  -session forgets, reload restores (edit/compile/run loop)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  -session/reload loop\n    Expected 100 ... ? widget ... 100\n    Got: %q\n" "$rl_loop"; ((failed++))
fi
if [[ "$rl_pure" == *": widget 100 ;"* && "$rl_pure" != *"-session"* && "$rl_pure" != *"reload"* ]]; then
    printf "  ${GREEN}PASS${NC}  the module file stays pure definitions (no -session/reload lines)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  module file polluted with -session/reload\n    Got: %q\n" "$rl_pure"; ((failed++))
fi
if [[ "$rl_edit" == *"999"* ]]; then
    printf "  ${GREEN}PASS${NC}  reload picks up an external edit to the module file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  reload did not pick up the edit\n    Expected 999\n    Got: %q\n" "$rl_edit"; ((failed++))
fi
if [[ "$rl_bad" == *"nosuchword"* && "$rl_bad" == *"11"* ]]; then
    printf "  ${GREEN}PASS${NC}  a broken module drops to the REPL (interactive), which keeps going\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  broken module did not drop to the REPL\n    Expected 'nosuchword' and 11\n    Got: %q\n" "$rl_bad"; ((failed++))
fi
if [[ "$rl_bad_code" != "0" ]]; then
    printf "  ${GREEN}PASS${NC}  a broken module exits non-zero when NOT interactive (utility)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  broken module exited 0 non-interactively\n"; ((failed++))
fi
if [[ "$rl_swap" == *"1"* && "$rl_swap" == *"2"* && "$rl_swap" == *"? alpha"* && "$rl_swap" == *"? beta"* ]]; then
    printf "  ${GREEN}PASS${NC}  LOAD swaps the module, NEW clears it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  LOAD/NEW\n    Expected 1, 2, '? alpha', '? beta'\n    Got: %q\n" "$rl_swap"; ((failed++))
fi
if [[ "$rl_scope" == *"no active session"* && "$rl_scope" == *"? secret"* ]]; then
    printf "  ${GREEN}PASS${NC}  reload is a no-op outside an interactive session (scope)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  reload acted outside an interactive session\n    Got: %q\n" "$rl_scope"; ((failed++))
fi
if [[ "$gone_out" == *"7"* ]]; then
    printf "  ${GREEN}PASS${NC}  REPL survives a failed boot-time getcwd\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  REPL broke when boot-time getcwd failed\n    Got: %q\n" "$gone_out"; ((failed++))
fi
# EDIT is splice + reload: the edited word's new text replaces its definition
# in the module file and the reload rebuilds every caller by construction —
# leaf=1 → mid=leaf*10 → top prints mid; after editing leaf to 2, `top` must
# print 20 and the FILE must hold the new text with no history and no temp
# droppings. `edit` spawns $EDITOR on "<module>.edit.fs" (the .fs suffix so
# editors filetype-detect Forth) — here a sed.
ep_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: mid leaf 10 * ;\n: top mid . ;\n' > "$ep_dir/mod.fs"
ep_out=$( cd "$ep_dir" && printf 'top\nedit leaf\ntop\nbye\n' \
    | EDITOR='sed -i s/1/2/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 ;
    echo "FILE:"; cat mod.fs; ls mod.fs.edit.fs 2>/dev/null && echo "TEMP-LEFT" )
ep_n=$(grep -c ': leaf' <<<"$ep_out")
rm -rf "$ep_dir"
if [[ "$ep_out" == *"20"* && "$ep_out" == *"FILE:"*": leaf 2 ;"* && "$ep_n" == "1" \
      && "$ep_out" != *"TEMP-LEFT"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit splices the file and reloads — callers live, no droppings\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit splice+reload\n    Expected 20, leaf 2 spliced once, no temp file\n    Got: %q\n" "$ep_out"; ((failed++))
fi
# An untouched temp file is a no-op: vi's :q! exits 0 (only :cq reports
# failure), so edit compares the file image before/after the editor instead
# of trusting the exit status. Nothing is spliced or reloaded.
eu_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: mid leaf 10 * ;\n' > "$eu_dir/mod.fs"
eu_out=$( cd "$eu_dir" && printf 'edit leaf\nmid .\nbye\n' \
    | EDITOR=true BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$eu_dir"
if [[ "$eu_out" == *"edit: unchanged"* && "$eu_out" == *"10"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit with an untouched file is a no-op\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit with an untouched file is a no-op\n    Got: %q\n" "$eu_out"; ((failed++))
fi
# ...which protects deferred words: edit <defer> + quit-without-saving used to
# resubmit the defer line, redefining the defer as fresh (uninitialized) and
# losing its binding. The binding must survive an aborted edit.
ed_dir="$(mktemp -d)"
printf 'defer render\n' > "$ed_dir/mod.fs"
ed_out=$( cd "$ed_dir" && printf ':noname 42 . ; is render\nsave\nedit render\nrender\nbye\n' \
    | EDITOR=true BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$ed_dir"
if [[ "$ed_out" == *"edit: unchanged"* && "$ed_out" == *"42"* && "$ed_out" != *"uninitialized"* ]]; then
    printf "  ${GREEN}PASS${NC}  aborted edit of a defer keeps its binding\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  aborted edit of a defer keeps its binding\n    Got: %q\n" "$ed_out"; ((failed++))
fi
# edit on a DEFERRED word follows the binding. Three flows: an uninitialized
# defer explains itself; a named action redirects to that word; a :noname
# action opens ITS source — saving re-binds the defer live (no propagation:
# callers go through the defer).
ef_dir="$(mktemp -d)"
printf 'defer d\n' > "$ef_dir/mod.fs"
ef_out=$( cd "$ef_dir" && printf 'edit d\n: w1 7 . ;\n'\'' w1 is d\nedit d\n:noname 42 . ; is d\nsave\nedit d\nd\nbye\nn\n' \
    | EDITOR='sed -i s/42/43/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$ef_dir"
if [[ "$ef_out" == *"is uninitialized"* && "$ef_out" == *"edit w1 instead"* && "$ef_out" == *"43"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit on a defer follows the binding (uninit/named/:noname)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit on a defer follows the binding\n    Got: %q\n" "$ef_out"; ((failed++))
fi

# ...and editing a MULTI-LINE :noname binding: the group's xt sits on the data
# stack BETWEEN the replayed lines, so (rd-eval-lines) must keep its loop
# bookkeeping in variables — the xt used to shadow it, corrupt the walk, and
# leak a cell that eventually fed a length to free (segfault). The edited
# group must re-bind, and the stack must come back clean.
em_dir="$(mktemp -d)"
printf 'defer d\n: go2 . . ;\n' > "$em_dir/mod.fs"
printf '#!/bin/sh\nsed -i "s/111/222/" "$1"\n' > "$em_dir/ed.sh" && chmod +x "$em_dir/ed.sh"
em_out=$( cd "$em_dir" && printf ':noname 111\n7 go2 ; is d\nsave\nedit d\nd\n.( DEPTH=) depth . cr\nbye\nn\n' \
    | EDITOR="$em_dir/ed.sh" BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$em_dir"
if [[ "$em_out" == *"7 222"* && "$em_out" == *"DEPTH=0"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit of a multi-line :noname binding re-binds, stack clean\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit of a multi-line :noname binding\n    Expected: 7 222 and DEPTH=0\n    Got: %q\n" "$em_out"; ((failed++))
fi

# DEFINE: `edit` for a word that doesn't exist yet — opens $EDITOR on a
# ": name / ;" template, evaluates + logs the result (multi-line formatting
# survives, `see` shows it, `save` persists it). The scripted editor writes a
# two-line body over the template.
df_dir="$(mktemp -d)"
printf '#!/bin/sh\nprintf ": p100\\n    100 + ;\\n" > "$1"\n' > "$df_dir/ed.sh" && chmod +x "$df_dir/ed.sh"
df_out=$( cd "$df_dir" && printf 'define p100\n5 p100 .\nsee p100\nsave m.fs\nbye\n' \
    | EDITOR="$df_dir/ed.sh" BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 ;
    echo "SAVED:" ; cat m.fs 2>/dev/null )
rm -rf "$df_dir"
if [[ "$df_out" == *"105"* && "$df_out" == *"SAVED:"*": p100"* ]]; then
    printf "  ${GREEN}PASS${NC}  define creates a new word in the editor; see/save cover it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  define creates a new word in the editor\n    Expected 105 and p100 in the save file\n    Got: %q\n" "$df_out"; ((failed++))
fi
# define refuses an existing word (use edit) — the editor must NOT be spawned
# (EDITOR=false would exit 1 and report "editor exited with status").
dx_out=$( printf ': leaf 1 ;\ndefine leaf\nleaf .\nbye\n' \
    | EDITOR=false BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
if [[ "$dx_out" == *"define: leaf is already defined"* && "$dx_out" == *"use edit"* \
      && "$dx_out" != *"exited with status"* && "$dx_out" == *"1"* ]]; then
    printf "  ${GREEN}PASS${NC}  define refuses an existing word without spawning the editor\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  define refuses an existing word\n    Got: %q\n" "$dx_out"; ((failed++))
fi
# An untouched template is a no-op: nothing is defined, nothing is logged.
du_out=$( printf 'define nope\nnope\nbye\n' \
    | EDITOR=true BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
if [[ "$du_out" == *"define: unchanged"* && "$du_out" == *"? nope"* ]]; then
    printf "  ${GREEN}PASS${NC}  define with an untouched template defines nothing\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  define with an untouched template\n    Got: %q\n" "$du_out"; ((failed++))
fi

# BARE EDIT: `edit` with no name opens the CURRENT MODULE FILE itself and
# reloads on change — the edit-on-disk loop (edit + reload) in one word.
# Unsaved work is AUTO-SAVED first (an edit implies the file is current), so
# the editor sees it and the reload replays it.
be_dir="$(mktemp -d)"
printf ': leaf 41 ;\n' > "$be_dir/mod.fs"
be_out=$( cd "$be_dir" && printf 'leaf .\n: extra 7 ;\nedit\nleaf .\nextra .\nbye\n' \
    | EDITOR='sed -i s/41/52/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$be_dir"
if [[ "$be_out" == *"41"* && "$be_out" == *"52"* && "$be_out" == *"7"* && "$be_out" == *"saved to"* ]]; then
    printf "  ${GREEN}PASS${NC}  bare edit auto-saves, opens the module file, reloads\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  bare edit auto-save + reload\n    Expected 41, 52, extra=7 kept\n    Got: %q\n" "$be_out"; ((failed++))
fi
# An untouched module file skips the reload, so the session (including
# unsaved interactive definitions) is kept as-is.
bu_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$bu_dir/mod.fs"
bu_out=$( cd "$bu_dir" && printf ': extra 7 ;\nedit\nextra .\nbye\n' \
    | EDITOR=true BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$bu_dir"
if [[ "$bu_out" == *"edit: unchanged"* && "$bu_out" == *"7"* ]]; then
    printf "  ${GREEN}PASS${NC}  bare edit with an untouched file keeps the session\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  bare edit with an untouched file\n    Got: %q\n" "$bu_out"; ((failed++))
fi
# Without a current module file there is nothing to open.
bn_out=$( printf 'edit\nbye\n' \
    | EDITOR=true BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
if [[ "$bn_out" == *"edit: no current file"* \
   && "$bn_out" == *"save <name> to start one, or load <name>"* ]]; then
    printf "  ${GREEN}PASS${NC}  bare edit without a module suggests save and load\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  bare edit without a module\n    Got: %q\n" "$bn_out"; ((failed++))
fi

# :e — inline mutation: retype a definition at the prompt; on ; it splices
# the module file over the word's newest definition and reloads. Callers are
# rebuilt by the reload and the session ends clean.
ce_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: mid leaf 10 * ;\n' > "$ce_dir/mod.fs"
ce_out=$( cd "$ce_dir" && printf 'mid .\n:e leaf 3 ;\nmid .\n(dirty) @ .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$ce_dir"
if [[ "$ce_out" == *"30"* && "$ce_out" == *"0  ok"* && "$ce_out" == *"FILE:"*": leaf 3 ;"*": mid leaf 10 * ;"* \
      && "$ce_out" != *": leaf 1"* ]]; then
    printf "  ${GREEN}PASS${NC}  :e splices the file and reloads — callers live, clean\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  :e basic splice\n    Got: %q\n" "$ce_out"; ((failed++))
fi
# Multi-line :e: the whole formatted group (comments, indentation) lands in
# the file, exactly as typed.
cm2_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$cm2_dir/mod.fs"
cm2_out=$( cd "$cm2_dir" && printf ':e leaf\n  \\ doubled now\n  2 * ;\n5 leaf .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$cm2_dir"
if [[ "$cm2_out" == *"10"* && "$cm2_out" == *"FILE:"*"doubled now"*"2 * ;"* ]]; then
    printf "  ${GREEN}PASS${NC}  multi-line :e keeps formatting in the file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  multi-line :e\n    Got: %q\n" "$cm2_out"; ((failed++))
fi
# Refusals flush the rest of the input line (it was the definition body), so
# nothing lands on the stack: unknown word, deferred word. An unsaved session
# is no refusal at all — the mutation auto-saves and proceeds.
cf_dir="$(mktemp -d)"
printf ': leaf 1 ;\ndefer d\n' > "$cf_dir/mod.fs"
cf_out=$( cd "$cf_dir" && printf ':e nosuch 1 ;\ndepth .\n:e d 1 ;\ndepth .\n: w 6 ;\n:e leaf 9 ;\ndepth .\nleaf .\nw .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$cf_dir"
if [[ "$cf_out" == *"not defined"* && "$cf_out" == *"is deferred"* \
      && "$cf_out" == *"saved to"* && "$cf_out" == *"9"* && "$cf_out" == *"6"* \
      && "$cf_out" != *"stack underflow"* ]]; then
    printf "  ${GREEN}PASS${NC}  :e refusals flush; dirty session auto-saves and proceeds\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  :e refusal/auto-save\n    Got: %q\n" "$cf_out"; ((failed++))
fi
# A body that opens its OWN definition is refused before the splice. `: leaf
# 2 ;` is the muscle memory for defining a word, so it is what hands reach
# for after `:e leaf` — but :e already supplied the `:`, and the resulting
# file (": leaf" then ": leaf 2 ;") compiles at the prompt (the old leaf is
# still findable) yet cannot be replayed from a clean file, where the name is
# hidden inside its own unfinished definition. That used to write the broken
# file, lose the word, and leave neither :e nor delete able to reach it.
co_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$co_dir/mod.fs"
co_out=$( cd "$co_dir" && printf ':e leaf\n: leaf 2 ;\nleaf .\n:e leaf 3 ;\nleaf .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$co_dir"
if [[ "$co_out" == *"cannot open a definition"* && "$co_out" == *"1  ok"* \
      && "$co_out" == *"3  ok"* && "$co_out" == *"FILE:"*": leaf 3 ;"* \
      && "$co_out" != *"module may be incomplete"* ]]; then
    printf "  ${GREEN}PASS${NC}  :e body opening a definition is refused, file intact\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  :e body-opens-definition guard\n    Got: %q\n" "$co_out"; ((failed++))
fi
# ...and only the FIRST body token is judged, because a bare ":" token turns
# up inside perfectly ordinary bodies — quoted ([char] :), inside a string
# (s" : "), or in a comment (\ a : b). Scanning the whole body rejected all
# three; a guard that blocks a valid edit is worse than the corruption it
# prevents, so each of these must pass.
cq_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: p 2 ;\n: q 3 ;\n' > "$cq_dir/mod.fs"
cq_out=$( cd "$cq_dir" && printf ':e leaf [char] : emit 7 ;\nleaf .\n:e p s" : " type 9 ;\np .\n:e q\n \\ ratio here : two\n 4 ;\nq .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$cq_dir"
if [[ "$cq_out" == *":7"* && "$cq_out" == *": 9"* && "$cq_out" == *"4  ok"* \
      && "$cq_out" != *"cannot open a definition"* ]]; then
    printf "  ${GREEN}PASS${NC}  :e allows a colon quoted, in a string, or in a comment\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  :e colon false positive\n    Got: %q\n" "$cq_out"; ((failed++))
fi

# Forward-reference warning: a mutation whose new text calls a word defined
# LATER in the file (here: helper, auto-saved to the end moments before) is
# spliced in place anyway, with a warning naming the culprit — the reload's
# line error then points at the fix (bare edit, move helper up).
fw_dir="$(mktemp -d)"
printf ': hunt 1 ;\n: chase hunt 2 * ;\n' > "$fw_dir/mod.fs"
fw_out=$( cd "$fw_dir" && printf ': helper 5 ;\n:e hunt helper 1+ ;\nbye\nn\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$fw_dir"
fw_file="${fw_out#*FILE:}"
if [[ "$fw_out" == *"warning: hunt uses helper, defined later"* \
      && "$fw_file" == *": hunt helper 1+ ;"*": chase hunt 2 * ;"*": helper 5 ;"* ]]; then
    printf "  ${GREEN}PASS${NC}  mutation with a later dependency warns, splices in place\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  forward-reference warning\n    Got: %q\n" "$fw_out"; ((failed++))
fi
# An errored :e definition disarms: the next definition is a plain binding,
# not a splice — leaf and the file stay untouched.
cx_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$cx_dir/mod.fs"
cx_out=$( cd "$cx_dir" && printf ':e leaf\n  nosuchword ;\n: other 42 ;\nother .\nleaf .\nbye\nn\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$cx_dir"
if [[ "$cx_out" == *"? nosuchword"* && "$cx_out" == *"42"* && "$cx_out" == *"1  ok"* \
      && "$cx_out" == *"FILE:"*": leaf 1 ;"* && "$cx_out" != *"other"*"FILE"*"other"* ]]; then
    printf "  ${GREEN}PASS${NC}  an errored :e disarms — next definition binds normally\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  errored :e disarm\n    Got: %q\n" "$cx_out"; ((failed++))
fi

# ` ok` is suppressed while a definition is open: the "... " continuation
# prompt already says "still compiling", so one ok per line doubled the height
# of every multi-line definition. Exactly one ok for the whole definition.
qo_out=$(printf ': my-count\n5 0 do\ni .\nloop ;\nmy-count\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
# exactly one ok for the definition, on its CLOSING line (a silent line keeps
# its ok on the command line — see the owed-newline rule in platform_linux.s),
# and none on the continuation lines.
qo_oks=$(grep -c ' ok' <<< "$qo_out")
if [[ "$qo_out" == *"loop ; ok"* && "$qo_out" != *"5 0 do ok"* \
      && "$qo_out" != *"i . ok"* && "$qo_oks" == 2 \
      && "$qo_out" == *"0 1 2 3 4  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  no ok per line while a definition is open\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  ok while compiling (ok lines=%s)\n    Got: %q\n" "$qo_oks" "$qo_out"; ((failed++))
fi

# An aborted definition must not leave its half-built header as LATEST. The
# per-line recovery snapshot points AT that header for a definition spanning
# lines, so restoring it left F_HIDDEN set forever — and everything that asks
# "is a definition open?" (the ok suppression above, the Ctrl-D guard) then
# answered yes for the rest of the session. Both abort routes: a failed word
# and cancel;.
ap_out=$(printf ': bad\nnosuchword\n1 2 + .\n: foo\ncancel;\n3 4 + .\n(latest@) 8 + c@ 64 and .\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
if [[ "$ap_out" == *"3  ok"* && "$ap_out" == *"7  ok"* && "$ap_out" == *"0  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  an aborted definition leaves no hidden LATEST\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  aborted definition leaves hidden LATEST\n    Got: %q\n" "$ap_out"; ((failed++))
fi

# ...and the same must hold when the error happens inside `[ ... ]`, which is
# where STATE stops being the answer: `[` interprets INSIDE an open definition,
# so an abort gated on STATE alone left the header live. `: foo [ nosuchword`
# then refused every later `:` -- naming the wrong word, since the guard reports
# the name being defined ("definition still open: bar") and not the one actually
# open -- and only `] ;` could recover, while the identical typo one word to the
# left abandoned the definition cleanly. Two error routes reach this: an unknown
# word, and a compile-only word, which skipped the abort decision altogether.
assert_result "an error inside [ ] abandons the definition too" \
    ": foo [ nosuchword
: bar 1 ;
bar ."                                                                    "1"
assert_result "a compile-only word inside [ ] abandons it as well" \
    ": foo [ if
: bar 1 ;
bar ."                                                                    "1"
# QUIT leaves by the same door: the definition it was typed in is gone, with its
# space, and the next one compiles.
assert_result "quit inside [ ] abandons the definition too" \
    "align here
: foo [ quit
here = . (latest@) 8 + c@ 64 and .
: bar 1 ;
bar . state @ ."                                                          "-1 0  ok
1 0  ok"
assert_result "...and so does one that an immediate word runs, lines later" \
    ": out quit ; immediate
: foo 1
  2 out
: bar 3 ;
bar . depth . foo"                                                        "3 0 ? foo"
# The other direction: with NO definition open, an error must leave the
# dictionary and the stack alone. Aborting here would be the opposite bug.
assert_result "a prompt-level error keeps the stack" '1 2 3 nosuchword
.s'                                                                       "<3> 1 2 3"
assert_result "a prompt-level compile-only error keeps the stack" '1 2 if
.s'                                                                       "<2> 1 2"
assert_result "[ ] at compile time still works" ": c9 [ 6 7 * ] literal ; c9 ."  "42"
# These four pinned the pre-propagation behavior: an error inside a nested
# EVALUATE was swallowed, the outer line carried on, and `foo` got defined from
# whatever survived. EVALUATE now throws, so the outer line aborts and `foo`
# does not exist -- three of them flip from EXISTS to MISSING.
#
# The FIRST one does not flip, and that is the trap worth keeping in view: it
# expected MISSING before the fix (the compiling arm rolled back to the global
# anchor and took foo with it) and expects MISSING after (the line aborts). Same
# observation, opposite mechanism. On its own it would have read as confirmation
# while proving nothing, so it now asserts the REPORT as well -- silence was
# always the real symptom, and the dictionary probe alone cannot see it.
# NOTE: the anchor behavior it used to pin is NOT fixed, only made
# unobservable. Do not read this passing as evidence that it changed.
# The reported error is the definition-open guard, not the undefined word: with
# `foo` open, the evaluated `: inner` cannot build a header and is refused
# first, so `nosuchword` is never reached. What matters is that SOMETHING is
# reported where the old behavior printed ` ok` and moved on.
assert_result "a nested error while compiling aborts the line (and is reported)" \
    ': probe parse-name find if drop ." EXISTS" else 2drop ." MISSING" then cr ;
: foo 1 [ s" : inner nosuchword" evaluate ] 2 + . ;
probe foo'                                                       "definition still open: inner"
assert_result "...and the outer definition is gone either way" \
    ': probe parse-name find if drop ." EXISTS" else 2drop ." MISSING" then cr ;
: foo 1 [ s" : inner nosuchword" evaluate ] 2 + . ;
probe foo'                                                                "MISSING"
# The OTHER abort route: `'` failing to find a name reaches .Lcf_abort rather
# than the shared error exit, and needed the nesting gate separately. It was
# missed the first time precisely because a comment there asserted the site
# "cannot be inside brackets" -- it can.
assert_result "a failed tick inside a nested EVALUATE now abandons the outer definition" \
    ': probe parse-name find if drop ." EXISTS" else 2drop ." MISSING" then cr ;
: foo 1 [ s" '"'"' nosuchword" evaluate ] 2 + . ;
probe foo'                                                                "MISSING"
assert_result "a failed tick inside [ ] DOES abandon at the top level" \
    ": g1 [ ' nosuchword
: g2 3 ;
g2 ."                                                                     "3"
assert_result "an error inside a nested EVALUATE abandons the outer definition" \
    ': probe parse-name find if drop ." EXISTS" else 2drop ." MISSING" then cr ;
: foo 1 [ s" nosuchword" evaluate ] 2 + . ;
probe foo'                                                                "MISSING"

# cancel; abandons the definition being typed — nothing defined, the rest of
# the line discarded, a pending :e disarmed (nothing spliced, file untouched);
# a later :e still works, and at the prompt cancel; is a friendly no-op.
cq_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$cq_dir/mod.fs"
cq_out=$( cd "$cq_dir" && printf ': foo 1 2 cancel; 3 ;\nfoo\n:e leaf 999 cancel;\nleaf .\ncancel;\n:e leaf 2 ;\nleaf .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$cq_dir"
if [[ "$cq_out" == *"canceled"* && "$cq_out" == *"? foo"* && "$cq_out" == *"1  ok"* \
      && "$cq_out" == *"nothing to cancel"* && "$cq_out" == *"2  ok"* \
      && "$cq_out" == *"FILE:"*": leaf 2 ;"* && "$cq_out" != *"FILE:"*"999"* ]]; then
    printf "  ${GREEN}PASS${NC}  cancel; abandons : and :e definitions cleanly\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cancel;\n    Got: %q\n" "$cq_out"; ((failed++))
fi

# cancel; mid-MULTI-LINE :e: the continuation lines compile as usual until
# cancel; unwinds them — the armed splice never fires.
cq2_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$cq2_dir/mod.fs"
cq2_out=$( cd "$cq2_dir" && printf ':e leaf\n  42\ncancel;\nleaf .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$cq2_dir"
if [[ "$cq2_out" == *"canceled"* && "$cq2_out" == *"1  ok"* \
      && "$cq2_out" == *"FILE:"*": leaf 1 ;"* ]]; then
    printf "  ${GREEN}PASS${NC}  cancel; mid-multi-line :e — nothing spliced\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cancel; multi-line :e\n    Got: %q\n" "$cq2_out"; ((failed++))
fi

# DELETE <name> — :e with nothing as the replacement: the word's newest group
# is spliced OUT of the module file and the module reloads. Survivors replay
# fine; the deleted word is gone from file and dictionary both.
dl_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: mid 2 ;\n' > "$dl_dir/mod.fs"
dl_out=$( cd "$dl_dir" && printf 'delete leaf\nmid .\nleaf\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$dl_dir"
if [[ "$dl_out" == *"deleted leaf"* && "$dl_out" == *"2  ok"* && "$dl_out" == *"? leaf"* \
      && "$dl_out" == *"FILE:"*": mid 2 ;"* && "$dl_out" != *"FILE:"*"leaf"* ]]; then
    printf "  ${GREEN}PASS${NC}  delete splices the group out of the file and reloads\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  delete basic\n    Got: %q\n" "$dl_out"; ((failed++))
fi
# Deleting a redefinition resurrects the prior definition — the "undo my
# redefinition" the warning invites. The dirty session auto-saves first
# (appending the new group), then the newest group is removed.
dr_dir="$(mktemp -d)"
printf ': greet 111 . ;\n' > "$dr_dir/mod.fs"
dr_out=$( cd "$dr_dir" && printf ': greet 222 . ;\ndelete greet\ngreet\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$dr_dir"
if [[ "$dr_out" == *"redefined greet"* && "$dr_out" == *"deleted greet"* \
      && "$dr_out" == *"111"* && "$dr_out" == *"FILE:"*": greet 111 . ;"* \
      && "$dr_out" != *"FILE:"*"222"* ]]; then
    printf "  ${GREEN}PASS${NC}  deleting a redefinition resurrects the prior definition\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  delete resurrection\n    Got: %q\n" "$dr_out"; ((failed++))
fi
# Deleting a depended-on word: the dependent fails its replay line with an
# honest `? name` (dependency surfacing, not dangling pointers) — and the
# delete still lands.
dd_dir="$(mktemp -d)"
printf ': basew 42 . ;\n: caller basew ;\n' > "$dd_dir/mod.fs"
dd_out=$( cd "$dd_dir" && printf 'delete basew\ncaller\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1;
    echo "FILE:"; cat mod.fs )
rm -rf "$dd_dir"
if [[ "$dd_out" == *"? basew"* && "$dd_out" == *"module may be incomplete"* \
      && "$dd_out" == *"deleted basew"* && "$dd_out" == *"? caller"* \
      && "$dd_out" == *"FILE:"*": caller basew ;"* ]]; then
    printf "  ${GREEN}PASS${NC}  deleting a depended-on word surfaces the dependent via replay\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  delete dependent\n    Got: %q\n" "$dd_out"; ((failed++))
fi
# Refusals: unknown word, primitive, a word not in the module file (core.fs
# words), a missing name, and no current file at all.
dg_dir="$(mktemp -d)"
printf ': leaf 1 ;\n' > "$dg_dir/mod.fs"
dg_out=$( cd "$dg_dir" && printf 'delete nosuch\ndelete dup\ndelete erase\ndelete\nleaf .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$dg_dir"
dg_nf=$( printf ': w 1 ;\ndelete w\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
if [[ "$dg_out" == *"delete: nosuch not found"* \
      && "$dg_out" == *"delete: dup is a primitive (assembly); cannot delete"* \
      && "$dg_out" == *"delete: erase is not in"* \
      && "$dg_out" == *"delete: needs a word name"* && "$dg_out" == *"1  ok"* \
      && "$dg_nf" == *"delete: no current file — only saved words can be deleted"* ]]; then
    printf "  ${GREEN}PASS${NC}  delete refusals: unknown, primitive, not-in-module, no name, no file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  delete refusals\n    Got: %q\n    NoFile: %q\n" "$dg_out" "$dg_nf"; ((failed++))
fi

# LIST pages the CAPTURE LOG (BASIC's LIST). The log is the file image — the
# loaded text plus every line captured since — so a word defined seconds ago
# lists like one read from disk, and there is no "unsaved changes" caveat left
# to print. With no file at all a scratch session still lists what you typed
# (BASIC lists before you SAVE); only an empty log has nothing to show.
ls_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: mid leaf 10 * ;\n' > "$ls_dir/mod.fs"
ls_out=$( cd "$ls_dir" && printf 'list\n: extra 5 ;\nlist\nbye\nn\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$ls_dir"
# once as the echoed input line, once in the second listing
ls_extra=$(grep -c ': extra 5 ;' <<< "$ls_out")
ls_nf=$( printf 'list\n: solo 7 ;\nlist\nreload\nbye\nn\n' \
    | BASICFORTH_SESSION=1 timeout 5 $FORTH 2>&1 )
ls_solo=$(grep -c ': solo 7 ;' <<< "$ls_nf")
if [[ "$ls_out" == *": mid leaf 10 * ;"* && "$ls_extra" == 2 \
      && "$ls_out" != *"unsaved changes"* \
      && "$ls_nf" == *"nothing to list — define a word, or load <name>"* \
      && "$ls_solo" == 2 \
      && "$ls_nf" == *"reload: no current file — save <name> to start one, or load <name>"* ]]; then
    printf "  ${GREEN}PASS${NC}  list pages the log (unsaved word included, no caveat; scratch session; empty)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  list\n    Got: %q (extra=%s)\n    No-file: %q (solo=%s)\n" \
        "$ls_out" "$ls_extra" "$ls_nf" "$ls_solo"; ((failed++))
fi

# A module file whose last line has no trailing newline must not be run
# together with the first line captured this session: the log is line-
# structured, so seeding tops it up with the missing newline. Before the fix
# SAVE wrote `: tail 2 ;: extra 5 ;` — one unparseable line, real data loss.
nl_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: tail 2 ;' > "$nl_dir/nonl.fs"        # NO trailing newline
nl_out=$( cd "$nl_dir" && printf ': extra 5 ;\nlist\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth nonl.fs 2>&1 )
nl_file=$(cat "$nl_dir/nonl.fs")
rm -rf "$nl_dir"
if [[ "$nl_out" != *": tail 2 ;: extra"* && "$nl_file" != *": tail 2 ;: extra"* \
      && "$nl_file" == *": tail 2 ;"* && "$nl_file" == *": extra 5 ;"* ]]; then
    printf "  ${GREEN}PASS${NC}  a file with no trailing newline stays line-structured (list + save)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  no-trailing-newline seeding\n    Got: %q\n    File: %q\n" "$nl_out" "$nl_file"; ((failed++))
fi

# FAULT RECOVERY vs the module: a reload that hits a guard fault (here a
# top-level + underflows) must (a) keep every definition COMPLETED before the
# bad line — ; re-anchors the recovery snapshot — and (b) leave the log
# seeded from the file it read, so a later SAVE writes that file back
# byte-identically instead of a stale image of the previous module (this was
# real data loss: save used to silently revert on-disk edits).
fr_dir="$(mktemp -d)"
printf ': a 1 ;\n: b a 10 * ;\n' > "$fr_dir/mod.fs"
printf ': a 1 ;\n: NEW-WORK 42 ;\n+\n: b a 10 * ;\n' > "$fr_dir/bad.fs"
fr_out=$( cd "$fr_dir" && printf 'sh cp bad.fs mod.fs\nreload\na .\nNEW-WORK .\nb .\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
fr_same=$(cmp -s "$fr_dir/mod.fs" "$fr_dir/bad.fs" && echo SAME)
rm -rf "$fr_dir"
if [[ "$fr_out" == *"stack underflow"* && "$fr_out" == *"1  ok"* && "$fr_out" == *"42  ok"* \
      && "$fr_out" == *"? b"* && "$fr_same" == "SAME" ]]; then
    printf "  ${GREEN}PASS${NC}  faulted reload: words before the fault survive, save is file-faithful\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  faulted reload recovery\n    Got: %q  file-same: %q\n" "$fr_out" "$fr_same"; ((failed++))
fi

# The guard-fault messages write with a RAW syscall from the signal handler,
# not through platform_write, so they must pay the owed newline themselves —
# otherwise they land on the command line (`> dropstack underflow`). Reported
# from a live session 2026-07-29, the day after the owed newline shipped: the
# two flush points cover every ordinary write, and these two are the exception.
gm_out=$(printf 'drop\n1 2 + .\nbye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
if [[ "$gm_out" == *$'> drop\nstack underflow'* && "$gm_out" != *"dropstack"* ]]; then
    printf "  ${GREEN}PASS${NC}  guard message starts on its own line (pays the owed newline)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  guard message appended to the command line\n    Got: %q\n" "$gm_out"; ((failed++))
fi

# A guard fault on the SAME LINE as a forget must not resurrect the forgotten
# words: (dict-restore) re-anchors the recovery snapshot.
fm_out=$( printf 'marker m\n: x 1 ;\nm +\nx .\n: y 2 ;\ny .\nbye\n' \
    | BASICFORTH_SESSION=1 timeout 5 $FORTH 2>&1 )
if [[ "$fm_out" == *"stack underflow"* && "$fm_out" == *"? x"* && "$fm_out" == *"2  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  fault after a forget does not resurrect forgotten words\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  fault-after-forget re-anchor\n    Got: %q\n" "$fm_out"; ((failed++))
fi

# SPLICE-SAVE (Module_Architecture stage 1, hyper-static): a plain `:`
# redefinition is a NEW BINDING — earlier words keep the old one — so SAVE
# appends it verbatim (replay-faithful) and keeps the file text untouched
# (comments, layout, every binding in order). A second save is byte-identical.
sp_dir="$(mktemp -d)"
printf '\\ header comment\n: leaf 1 ;\n\n\\ mid doc\n: mid leaf 10 * ;\n' > "$sp_dir/mod.fs"
sp_out=$( cd "$sp_dir" && printf ': leaf 2 ;\n: extra leaf 42 + ;\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1;
    cat mod.fs; cp mod.fs s1
    printf 'save\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1
    cmp -s mod.fs s1 && echo "SAME"; echo "REPLAY:"
    printf 'mid . extra .\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 | sed -n 2p )
sp_n=$(grep -c ': leaf' <<<"$sp_out")
if [[ "$sp_out" == *": leaf 1 ;"* && "$sp_out" == *"header comment"* && "$sp_out" == *"mid doc"* \
      && "$sp_out" == *"SAME"* && "$sp_n" == "2" && "$sp_out" == *"REPLAY:"*"10 44"* ]]; then
    printf "  ${GREEN}PASS${NC}  save appends a : rebinding (hyper-static), file text untouched\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  hyper-static append save\n    Got: %q (leaf defs: %s)\n" "$sp_out" "$sp_n"; ((failed++))
fi
rm -rf "$sp_dir"
# Intermediate bindings are load-bearing: in `: a 1 ; : b a ; : a 2 ;` the
# word b captured the FIRST a — the saved file must keep all three in order
# (a last-wins dedup would write a file that doesn't even load).
hs_dir="$(mktemp -d)"
hs_out=$( cd "$hs_dir" && printf ': a 1 ;\n: b a ;\n: a 2 ;\nsave m.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1;
    cat m.fs; echo "REPLAY:"
    printf 'b . a .\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth m.fs 2>&1 | sed -n 2p )
if [[ "$hs_out" == *": a 1 ;"*": b a ;"*": a 2 ;"* && "$hs_out" == *"REPLAY:"*"1 2"* ]]; then
    printf "  ${GREEN}PASS${NC}  save keeps every binding in order (a/b/a replays 1 2)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  hyper-static binding order\n    Got: %q\n" "$hs_out"; ((failed++))
fi
rm -rf "$hs_dir"
# EDIT is a MUTATION: the edited word's definition is replaced where it
# stands, mutation history never accumulates, and the save is idempotent.
se_dir="$(mktemp -d)"
printf ': leaf 1 ;\n: mid leaf 10 * ;\n' > "$se_dir/mod.fs"
se_out=$( cd "$se_dir" && printf 'edit leaf\nsave\nbye\n' \
    | EDITOR='sed -i s/1/2/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1;
    cat mod.fs; cp mod.fs s1
    printf 'save\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1
    cmp -s mod.fs s1 && echo "SAME" )
se_want=$(printf ': leaf 2 ;\n: mid leaf 10 * ;\nSAME')
if [[ "$se_out" == "$se_want" ]]; then
    printf "  ${GREEN}PASS${NC}  edit mutates in place: zero accumulation, idempotent\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit splice\n    Got: %q\n    Want: %q\n" "$se_out" "$se_want"; ((failed++))
fi
rm -rf "$se_dir"
# A mutation targets the binding it actually edited: after `: thrust 25 ;`
# (a new binding in the tail), `edit thrust` must rewrite THAT binding, not
# the file's original — climb keeps capturing the old thrust on replay.
bm_dir="$(mktemp -d)"
printf ': thrust 10 ;\n: climb thrust 2 * ;\n' > "$bm_dir/mod.fs"
bm_out=$( cd "$bm_dir" && printf ': thrust 25 ;\nsave\nedit thrust\nbye\n' \
    | EDITOR='sed -i s/25/30/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1;
    cat mod.fs; echo "REPLAY:"
    printf ': probe thrust . ; climb . probe\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 | sed -n 2p )
if [[ "$bm_out" == *": thrust 10 ;"*": climb thrust 2 * ;"*": thrust 30 ;"* \
      && "$bm_out" != *"25"* && "$bm_out" == *"REPLAY:"*"20 30"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit after a rebinding mutates the tail binding, not the seed\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit targets the edited binding\n    Got: %q\n" "$bm_out"; ((failed++))
fi
rm -rf "$bm_dir"
# Assignments and :noname groups are order-dependent effects: SAVE keeps the
# file's lines verbatim and appends the session's in the order they happened
# (both groups; the later `is` wins on replay).
sa_dir="$(mktemp -d)"
printf 'defer brain\n10 value speed\n: hunt 1 ;\n' > "$sa_dir/mod.fs"
printf "' hunt is brain\n" >> "$sa_dir/mod.fs"
sa_out=$( cd "$sa_dir" && printf ':noname 2 ; is brain\n:noname 3 ; is brain\n25 to speed\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1;
    cat mod.fs; echo "REPLAY:"
    printf 'brain . speed .\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 | sed -n 2p )
sa_hunt=$(grep -c "' hunt is brain" <<<"$sa_out")
sa_anon=$(grep -c ':noname' <<<"$sa_out")
sa_speed=$(grep -c '25 to speed' <<<"$sa_out")
if [[ "$sa_hunt" == "1" && "$sa_anon" == "2" && "$sa_speed" == "1" \
      && "$sa_out" == *"REPLAY:"*"3 25"* ]]; then
    printf "  ${GREEN}PASS${NC}  save keeps assignments and :noname groups in typed order\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  assignment/anon order\n    Got: %q\n" "$sa_out"; ((failed++))
fi
rm -rf "$sa_dir"

# USES treats :noname actions first-class, and an edit reaches every
# :noname-bound defer through the reload: both groups (saved into the file)
# replay against the edited helper, so BOTH bindings pick up the new code.
ap_dir="$(mktemp -d)"
printf 'defer d1\ndefer d2\n: helper 100 + ;\n' > "$ap_dir/mod.fs"
ap_out=$( cd "$ap_dir" && printf ':noname 5 helper . ; is d1\n:noname 7 helper . ; is d2\nuses helper\nuses d1\nsave\nedit helper\nd1\nd2\nbye\nn\n' \
    | EDITOR='sed -i s/100/200/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$ap_dir"
if [[ "$ap_out" == *"helper is used by: (:noname is d2) (:noname is d1)"* \
      && "$ap_out" == *"d1 is used by: (none)"* ]]; then
    printf "  ${GREEN}PASS${NC}  uses reports live :noname actions (own binding skipped)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  uses on :noname actions\n    Got: %q\n" "$ap_out"; ((failed++))
fi
if [[ "$ap_out" == *"205"* && "$ap_out" == *"207"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit reaches every :noname-bound defer via the reload\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit into :noname actions\n    Expected: 205 and 207\n    Got: %q\n" "$ap_out"; ((failed++))
fi
# Superseded :noname groups stay harmless under reload semantics: both saved
# groups replay in order, the LAST `is` wins, and the transitive chain
# (helper2 calls the edited helper) is rebuilt by construction (7+201 = 208).
ag_dir="$(mktemp -d)"
printf 'defer d\n: helper 100 + ;\n: helper2 helper 1+ ;\n' > "$ag_dir/mod.fs"
ag_out=$( cd "$ag_dir" && printf ':noname 5 helper . ; is d\n:noname 7 helper2 . ; is d\nsave\nedit helper\nd\nbye\nn\n' \
    | EDITOR='sed -i s/100/200/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1 )
rm -rf "$ag_dir"
if [[ "$ag_out" == *"208"* && "$ag_out" != *"205"* ]]; then
    printf "  ${GREEN}PASS${NC}  reload keeps the last :noname binding (transitive ok)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  superseded :noname group under reload\n    Expected 208 (last binding wins)\n    Got: %q\n" "$ag_out"; ((failed++))
fi

# SEE — a source lister over the session capture log (interactive scope). The
# REPL echoes input as '> ...', so the SEE-printed source is isolated with
# grep '^...': echoed lines carry the '> ' prefix, SEE's output does not.
see_dir="$(mktemp -d)"
t0=$(date +%s.%N)
# Basic: SEE prints a word's source.
see_basic=$( cd "$see_dir" && printf ': dbl dup + ;\nsee dbl\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^: dbl' )
# Redefinition: SEE shows the MOST RECENT definition.
see_redef=$( cd "$see_dir" && printf ': w 1 ;\n: w 2 ;\nsee w\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^: w ' )
# Non-colon defining word: the name comes from the header, so the whole line shows.
see_const=$( cd "$see_dir" && printf '42 constant answer\nsee answer\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^42 constant' )
# Unknown word and missing argument are reported, not crashed.
see_unknown=$( cd "$see_dir" && printf 'see nope\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
see_noarg=$( cd "$see_dir" && printf 'see\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
# A word forgotten by -session must NOT show stale source (SEE matches the live
# xt via FIND, so a rewound word is gone). grep '^: gone' isolates any printed
# source; it must be empty, and the message must say not found.
see_forgot=$( cd "$see_dir" && printf ': gone 7 ;\n-session\nsee gone\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
see_forgot_src=$(printf '%s\n' "$see_forgot" | grep '^: gone' || true)
# Redefine inside a marker scope, then forget the latest: SEE must show the LIVE
# (older, still-defined) version, not the forgotten redefinition.
see_live=$( cd "$see_dir" && printf ': v 1 ;\nmarker -m\n: v 2 ;\n-m\nsee v\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^: v ' )
# Multiple definitions on one input line: SEE must find EACH word, not only the
# last (regression — the capture index used to record only the final LATEST, so
# SEE of the earlier word reported "not found"). m1 is the non-last definition.
see_multi=$( cd "$see_dir" && printf ': m1 1 ;  : m2 2 ;\nsee m1\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^: m1' )
# An assembly primitive (no source span in its metadata) is labeled as such,
# distinct from "not found".
see_prim=$( cd "$see_dir" && printf 'see dup\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
# A core.fs word is now shown straight from its source file (source metadata).
see_core=$( cd "$see_dir" && printf 'see spaces\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^: SPACES' )
# Using SEE must not capture itself into the saved file.
( cd "$see_dir" && printf ': keep 5 ;\nsee keep\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
see_pure=$(cat "$see_dir/mod.fs" 2>/dev/null)
# SEE must also cover the words of a LOADed module (read from the file via source
# metadata, not interactive capture). Separate dir with a module file we load.
seed_dir="$(mktemp -d)"
printf ': sgreet ." hi" cr ;\nvariable sv\n7 constant sc\n' > "$seed_dir/mod.fs"
see_sc=$( cd "$seed_dir" && printf 'see sgreet\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^: sgreet' )
see_sv=$( cd "$seed_dir" && printf 'see sv\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^variable sv' )
see_sk=$( cd "$seed_dir" && printf 'see sc\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^7 constant sc' )
# ';' inside a string must not truncate the loaded definition's span.
printf ': sstr ." a; b" cr ;\n' > "$seed_dir/mod.fs"
see_sstr=$( cd "$seed_dir" && printf 'see sstr\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^: sstr' )
# reload re-indexes: loaded words stay see-able after a reload.
printf ': sre 1 ;\n' > "$seed_dir/mod.fs"
see_sre=$( cd "$seed_dir" && printf 'reload\nsee sre\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^: sre' )
# Case-insensitive defining words: an uppercase VARIABLE (valid Forth) must index.
printf 'VARIABLE su\n' > "$seed_dir/mod.fs"
see_su=$( cd "$seed_dir" && printf 'see su\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^VARIABLE su' )
# Custom defining words: a word made by a *user-defined* defining word, loaded
# from a module file, is see-able via source metadata — the case the text-parse
# seeded-SEE MVP could not handle.
printf ': mk create , does> @ ;\n5 mk five\n' > "$seed_dir/mod.fs"
see_cdw=$( cd "$seed_dir" && printf 'see five\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^5 mk five' )
rm -rf "$seed_dir"
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "SEE"
rm -rf "$see_dir"

if [[ "$see_basic" == ": dbl dup + ;" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE prints a word's source\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE prints a word's source\n    Expected ': dbl dup + ;'\n    Got: %q\n" "$see_basic"; ((failed++))
fi
if [[ "$see_redef" == ": w 2 ;" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows the most recent definition\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE shows the most recent definition\n    Expected ': w 2 ;'\n    Got: %q\n" "$see_redef"; ((failed++))
fi
if [[ "$see_multi" == ": m1 1 ;  : m2 2 ;" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE finds a non-last definition on a shared line\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE finds a non-last definition on a shared line\n    Expected ': m1 1 ;  : m2 2 ;'\n    Got: %q\n" "$see_multi"; ((failed++))
fi
if [[ "$see_prim" == *"is a primitive (assembly)"* && "$see_prim" == *"try: help dup"* \
      && "$see_prim" == *"dis dup"* ]]; then
    printf "  ${GREEN}PASS${NC}  SEE labels an assembly primitive, points at help and dis\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE primitive label\n    Expected 'is a primitive (assembly)' + 'try: help dup' + 'dis dup'\n    Got: %q\n" "$see_prim"; ((failed++))
fi
if [[ "$see_core" == ": SPACES"* ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows a core.fs word from its source file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE core.fs word\n    Expected a line starting ': SPACES'\n    Got: %q\n" "$see_core"; ((failed++))
fi
if [[ "$see_const" == "42 constant answer" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE handles a non-colon defining word\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE handles a non-colon defining word\n    Expected '42 constant answer'\n    Got: %q\n" "$see_const"; ((failed++))
fi
if [[ "$see_unknown" == *"not found"* ]]; then
    printf "  ${GREEN}PASS${NC}  SEE of an unknown word reports not found\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE of an unknown word\n    Expected 'not found'\n    Got: %q\n" "$see_unknown"; ((failed++))
fi
if [[ "$see_noarg" == *"needs a word name"* ]]; then
    printf "  ${GREEN}PASS${NC}  SEE with no argument reports it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE with no argument\n    Expected 'needs a word name'\n    Got: %q\n" "$see_noarg"; ((failed++))
fi
if [[ "$see_pure" == *": keep 5 ;"* && "$see_pure" != *"see"* ]]; then
    printf "  ${GREEN}PASS${NC}  SEE does not capture itself into session.fs\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE leaked into session.fs\n    Got: %q\n" "$see_pure"; ((failed++))
fi
if [[ -z "$see_forgot_src" && "$see_forgot" == *"not found"* ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows no stale source for a forgotten word\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE showed stale source after the word was forgotten\n    Got: %q\n" "$see_forgot"; ((failed++))
fi
if [[ "$see_live" == ": v 1 ;" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows the live definition, not a forgotten redefinition\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE showed a forgotten redefinition instead of the live word\n    Expected ': v 1 ;'\n    Got: %q\n" "$see_live"; ((failed++))
fi
if [[ "$see_sc" == ': sgreet ." hi" cr ;' ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows a seeded colon definition (loaded from session.fs)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE of a seeded colon definition\n    Got: %q\n" "$see_sc"; ((failed++))
fi
if [[ "$see_sv" == "variable sv" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows a seeded variable\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE of a seeded variable\n    Expected 'variable sv'\n    Got: %q\n" "$see_sv"; ((failed++))
fi
if [[ "$see_sk" == "7 constant sc" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows a seeded constant (with its value)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE of a seeded constant\n    Expected '7 constant sc'\n    Got: %q\n" "$see_sk"; ((failed++))
fi
if [[ "$see_sstr" == ': sstr ." a; b" cr ;' ]]; then
    printf "  ${GREEN}PASS${NC}  SEE seeded span is not truncated by a ';' inside a string\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE seeded span truncated at a ';' inside a string\n    Got: %q\n" "$see_sstr"; ((failed++))
fi
if [[ "$see_sre" == ": sre 1 ;" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE re-indexes seeded definitions after reload\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE lost seeded definitions after reload\n    Expected ': sre 1 ;'\n    Got: %q\n" "$see_sre"; ((failed++))
fi
if [[ "$see_su" == "VARIABLE su" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE indexes an uppercase defining word (case-insensitive)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE missed an uppercase defining word\n    Expected 'VARIABLE su'\n    Got: %q\n" "$see_su"; ((failed++))
fi
if [[ "$see_cdw" == "5 mk five" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows a custom-defining-word word from session.fs\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE custom-defining-word word\n    Expected '5 mk five'\n    Got: %q\n" "$see_cdw"; ((failed++))
fi

# uses — list the session words that reference a given word (whole-word,
# case-insensitive, over the interactive capture log like SEE). Forced on
# through a pipe with BASICFORTH_SESSION=1.
uses_dir="$(mktemp -d)"
# Lists referencing words newest-first; excludes the target's own def and
# words that don't reference it (c uses nothing).
uses_basic=$( cd "$uses_dir" && printf 'variable mc\n: a mc @ . ;\n: b mc @ 1+ . ;\n: c 1 . ;\nuses mc\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep 'used by' )
# Whole-word + case-insensitive: MC matches mc, but mcx (used by 'nope') does not.
uses_word=$( cd "$uses_dir" && printf 'variable mc\nvariable mcx\n: nope mcx @ . ;\n: v mc @ . ;\nuses MC\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep 'used by' )
# Nothing references it.
uses_none=$( cd "$uses_dir" && printf ': a 1 . ;\nuses zzz\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep 'used by' )
# Missing argument is reported, not crashed.
uses_noarg=$( cd "$uses_dir" && printf 'uses\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )

if [[ "$uses_basic" == *"mc is used by: b a"* ]]; then
    printf "  ${GREEN}PASS${NC}  uses lists referencing words newest-first, excluding the target\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  uses basic\n    Expected 'mc is used by: b a'\n    Got: %q\n" "$uses_basic"; ((failed++))
fi
if [[ "$uses_word" == *"used by: v"* && "$uses_word" != *nope* ]]; then
    printf "  ${GREEN}PASS${NC}  uses matches whole words case-insensitively (mc, not mcx)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  uses whole-word/case\n    Expected 'used by: v' and no 'nope'\n    Got: %q\n" "$uses_word"; ((failed++))
fi
if [[ "$uses_none" == *"(none)"* ]]; then
    printf "  ${GREEN}PASS${NC}  uses reports when nothing references the word\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  uses none\n    Expected '(none)'\n    Got: %q\n" "$uses_none"; ((failed++))
fi
if [[ "$uses_noarg" == *"usage: uses"* ]]; then
    printf "  ${GREEN}PASS${NC}  uses with no argument prints usage\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  uses no-arg\n    Expected 'usage: uses'\n    Got: %q\n" "$uses_noarg"; ((failed++))
fi
# FILE-loaded words: uses reads a word's source from its file (like SEE), so it
# works on a program loaded as a startup argument — no capture/session needed.
uses_file=$( printf 'uses mcount\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$REPO_ROOT/examples/chase.fs" 2>/dev/null | grep 'used by' )
if [[ "$uses_file" == *step-monsters* && "$uses_file" == *draw-monsters* && "$uses_file" != *"(none)"* ]]; then
    printf "  ${GREEN}PASS${NC}  uses searches file-loaded words (examples/chase.fs, no session)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  uses on a file-loaded program\n    Expected step-monsters + draw-monsters\n    Got: %q\n" "$uses_file"; ((failed++))
fi

# =========================================================================
section "WHERE (which file a word came from)"

assert_result "where names the file a word came from" \
              'where see'                                  "/core.fs"
# An ABSOLUTE path on a line of its own -- not "src/forth/core.fs", which is
# only where core.fs lives in a checkout: `make run-integration` runs from
# src/arch/x86 against the build-dir copy, and an installed tree is somewhere
# else again. Assert the shape, never the location.
wh_abs=$(printf 'where see\nbye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 \
    | grep -cE '^/.*core\.fs:[0-9]+$')
if [ "$wh_abs" -ge 1 ]; then
    printf "  ${GREEN}PASS${NC}  where answers an absolute path, not a bare name\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  where did not answer an absolute path\n"; ((failed++))
fi
# The line is the definition's FIRST line, checked against the file itself, in
# a nested load, and printed in decimal whatever BASE is. Whole-output compare.
wh_ldir="$(mktemp -d)"
{ for wh_i in $(seq 1 9); do echo "\\ filler $wh_i"; done
  printf ': wl-two ( n -- n2 )\n    dup\n    * ;\n5 constant wl-five\ninclude %s/in.fs\n: wl-last 1 ;' "$wh_ldir"; } > "$wh_ldir/out.fs"
printf ': wl-first 1 ;\n' > "$wh_ldir/in.fs"
wh_got=$(printf 'include %s/out.fs\nwhere wl-two\nwhere wl-five\nwhere wl-first\nwhere wl-last\nhex\nwhere wl-two\nbase @ decimal .\nsh : > %s/in.fs\nwhere wl-first\nsh rm %s/out.fs\nwhere wl-two\n.s\nbye\n' \
    "$wh_ldir" "$wh_ldir" "$wh_ldir" | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 \
    | grep -E '^(/|16 |<)' | sed "s|^$wh_ldir/||; s| *ok$||")
wh_want='out.fs:10
out.fs:13
in.fs:1
out.fs:15
out.fs:10
16
in.fs
out.fs
<0>'
rm -rf "$wh_ldir"
if [ "$wh_got" = "$wh_want" ]; then
    printf "  ${GREEN}PASS${NC}  where gives the line; a file cut short or gone gives the path alone\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  where's line number\n    Got: %q\n" "$wh_got"; ((failed++))
fi
assert_result "where on a word typed this session" \
              ': mine 42 ;
where mine'                                                "was typed at the REPL this session"
assert_result "where on an assembly primitive" \
              'where dup'                                  "is a primitive (assembly)"
assert_result "where on an undefined name" \
              'where no-such-word-here'                    "not found"
assert_result "where with no name given" \
              'where'                                      "needs a word name"

# The source-id table holds 64 files; src_register answers 0 once it is full,
# which is the SAME id a word typed at the REPL carries. So a word from the
# 65th file is not merely unnamed -- it is indistinguishable from a REPL word,
# and the honest answer is "cannot name it", not a confident wrong one.
# Both halves are asserted: a word from an EARLY file must still resolve after
# the table fills, or a guard that simply gave up would pass the first check.
wh_dir="$(mktemp -d)"
for wh_i in $(seq 1 70); do printf ': wf%d %d ;\n' "$wh_i" "$wh_i" > "$wh_dir/wf$wh_i.fs"; done
wh_in=""
for wh_i in $(seq 1 70); do wh_in="${wh_in}require $wh_dir/wf$wh_i.fs
"; done
wh_out=$(printf '%swhere wf1\nwhere wf70\nbye\n' "$wh_in" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 30 $FORTH 2>&1)
rm -rf "$wh_dir"
if printf '%s' "$wh_out" | grep -q "came from a file this run cannot name"; then
    printf "  ${GREEN}PASS${NC}  past 64 files, where says it cannot name the origin\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  past 64 files, where should refuse to guess\n    Got: %q\n" \
        "$(printf '%s' "$wh_out" | tail -3)"; ((failed++))
fi
# Anchored: the input echo carries `> require <dir>/wf1.fs`, so a bare
# "/wf1.fs" needle is satisfied by this test's OWN input and passes with
# `where` removed entirely. `where` prints the path on a line of its own.
if printf '%s' "$wh_out" | grep -q '^/.*wf1\.fs:1$'; then
    printf "  ${GREEN}PASS${NC}  ...but a word from an early file still names it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a word within the first 64 files lost its origin\n    Got: %q\n" \
        "$(printf '%s' "$wh_out" | tail -3)"; ((failed++))
fi
# `where` answers for the definition IN FORCE, not for wherever a copy of the
# text sits. `save` writes a file without loading it, so it must NOT change the
# answer; `reload` re-reads that file, so it must. Both halves asserted -- a
# `where` that simply never noticed `save` would pass the first alone.
wh_sdir="$(mktemp -d)"
wh_save=$(printf ': wsaved 42 . ;\nsave %s/wk.fs\nwhere wsaved\nreload\nwhere wsaved\nbye\n' "$wh_sdir" \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
wh_still=$(printf '%s' "$wh_save" | grep -c "was typed at the REPL this session")
wh_now=$(printf '%s' "$wh_save" | grep -c "^${wh_sdir}/wk\.fs:1$")
rm -rf "$wh_sdir"
if [ "$wh_still" -ge 1 ] && [ "$wh_now" -ge 1 ]; then
    printf "  ${GREEN}PASS${NC}  save does not change where; reload does\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  where/save/reload: repl=%s file=%s\n" "$wh_still" "$wh_now"; ((failed++))
fi

# where-path RETURNS the path instead of printing it. Only a file-loaded word
# has one; the other three cases answer false, which is what makes it safe to
# hand straight to a word that opens files.
assert_result "where-path returns the path and true" \
              'require disasm.fs
s" dis" where-path . type'                                 "-1 /"
assert_result "where-path answers false for a primitive" \
              's" dup" where-path .'                       "0"
assert_result "where-path answers false for an undefined name" \
              's" no-such-word-here" where-path .'         "0"
assert_result "where-path answers false for a REPL word" \
              ': wp1 1 ;
s" wp1" where-path .'                                      "0"
# The point of returning it: where-path and deps compose, because deps factors
# into (dp-run), which takes a string. This is the documented `wdeps`.
# deps-path is deps over a path you already hold -- and deps itself now ends
# there, so this also guards the rewiring.
assert_result "deps-path reports over a path given as a string" \
              's" disasm.fs" deps-path'                    "requirement"
assert_result "deps still works through deps-path" \
              'deps disasm.fs'                             "requirement"
# word-deps is the join: where-path -> deps-path. Both public, so the example
# in the docs does not send a reader to a word `help` denies exists.
assert_result "word-deps reports for the file a word came from" \
              'require disasm.fs
word-deps dis'                                             "requirement"
assert_result "word-deps on a word with no file says so" \
              'word-deps dup'                              "came from no file you can inspect"
assert_result "word-deps with no name given" \
              'word-deps'                                  "usage: word-deps"
# The composition is only honest if every word it names is documented; the
# reference audit exempts (paren) names, so it cannot see this for us.
# A documented example is a promise its parts can be looked up -- the first
# draft of word-deps was built on (dp-run)/(dp-verdict), whose every step
# answered `no help for`. The reference audit cannot catch that: it exempts
# parenthesized names by convention. So assert the lookups directly.
#
# NOT under emulation. `help <word>` scans every "## " heading in every doc
# file: 0.08 s native, 3.0 s under qemu against run_forth's 2 s timeout. The
# property is a fact about the DOCUMENTATION and identical on both
# architectures, so native coverage is the whole of it -- and an ARM64 board is
# native, so this still runs there. Raising the timeout would only make the
# next doc page push it over again.
if [[ "$FORTH" != *qemu* ]]; then
    # These name their OWN docs path. assert_result goes through run_forth,
    # which sets BASICFORTH_PATH and nothing else, so as written they inherited
    # BASICFORTH_DOCS from whatever shell ran the suite -- passing after
    # `. ./setup.sh` and failing in a clean environment, which is the
    # env-independence the suite is supposed to have. Found on the Pi 400,
    # where no ~/.basicforth exists to supply a docs path by accident; it
    # failed identically on x86 once the inheritance was removed.
    hw_docs="$REPO_ROOT/docs/Language-Reference"
    hw_out=$(printf 'help where-path\nhelp deps-path\nbye\n' \
        | BASICFORTH_PATH="$FORTH_LIB" BASICFORTH_DOCS="$hw_docs" timeout 10 $FORTH 2>&1)
    # Assert what only the real entry carries: "no help for where-path" also
    # contains "where-path", so the obvious needle passes when help is broken.
    hw_check "help answers for where-path with its entry" \
             "$hw_out" "( c-addr u -- c-addr u true | false )"
    hw_check "help answers for deps-path with its entry" \
             "$hw_out" "( c-addr u -- )"
    # A miss must be absent for the RIGHT reason. This passed vacuously before:
    # the output was "(BASICFORTH_DOCS not set)", which contains no "no help
    # for" either -- so it passed hardest when help was most broken. Requiring
    # the docs path to have been read is what makes the absence mean something.
    if [[ "$hw_out" != *"no help for"* && "$hw_out" != *"BASICFORTH_DOCS not set"* ]]; then
        printf "  ${GREEN}PASS${NC}  ...and neither is a help miss\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  ...and neither is a help miss\n"
        printf "    Got:      %s\n" "$(echo "$hw_out" | head -3)"; ((failed++))
    fi
else
    printf "  ${YELLOW}SKIP${NC}  help lookups for where-path/deps-path (help word-scan is ~3 s under qemu; runs natively)\n"
fi

# The path in where's answer, without the line, is a filename deps takes.
wh_path=$(printf 'require disasm.fs\nwhere dis\nbye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 \
    | sed -nE 's|^(/.*disasm\.fs):[0-9]+$|\1|p' | head -1)
wh_deps=$(printf 'deps %s\nbye\n' "$wh_path" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [ -n "$wh_path" ] && printf '%s' "$wh_deps" | grep -q "requirement"; then
    printf "  ${GREEN}PASS${NC}  the path where prints is accepted by deps\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps did not accept the path where printed\n    path: %q\n" "$wh_path"; ((failed++))
fi

# A long path, as an install under a deep prefix or a checkout in a worktree
# has. The directory name alone is 200 characters, so the file's path is past
# any 64-byte slot. Two files, so that both the name typed and a name queued
# from a REQUIRE line have to fit.
dl_dir="$(mktemp -d)"
dl_long="$dl_dir/$(printf 'd%.0s' $(seq 200))"
mkdir "$dl_long"
printf 'require dl-b.fs\n: dl-a ;\n' > "$dl_long/dl-a.fs"
printf ': dl-b ;\n' > "$dl_long/dl-b.fs"
dl_out=$(printf 'deps %s\nbye\n' "$dl_long/dl-a.fs" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [ "${#dl_long}" -ge 200 ] && [[ "$dl_long" != *[[:space:]]* ]] \
   && printf '%s' "$dl_out" | grep -q "dl-a.fs: all 1 requirement met"; then
    printf "  ${GREEN}PASS${NC}  deps takes a path of 200 characters and more\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  deps did not take a long path\n    Got:      %s\n" \
        "$(printf '%s' "$dl_out" | head -3)"; ((failed++))
fi
dl_out=$(printf 'require %s\nword-deps dl-a\nbye\n' "$dl_long/dl-a.fs" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if printf '%s' "$dl_out" | grep -q "dl-a.fs: all 1 requirement met"; then
    printf "  ${GREEN}PASS${NC}  word-deps answers for a word from a long path\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  word-deps did not answer for a long path\n    Got:      %s\n" \
        "$(printf '%s' "$dl_out" | head -3)"; ((failed++))
fi
# The limit itself: a finished name of 255 characters is taken and one of 256
# is refused, whether the ".fs" was typed or had to be added. A typed line
# stops at 256 bytes, so each command is a line of a loaded file.
dl_try() {  # $1 = length of the finished path, $2 = "bare" to leave off ".fs"
    local pad=$(( $1 - ${#dl_dir} - 9 )) d typed
    d="$dl_dir/$(printf 'e%.0s' $(seq "$pad"))"
    mkdir -p "$d"
    printf 'require dl-b.fs\n: dl-a ;\n' > "$d/dl-a.fs"
    printf ': dl-b ;\n' > "$d/dl-b.fs"
    typed="$d/dl-a.fs"; [ "$2" = bare ] && typed="$d/dl-a"
    printf 'deps %s\n' "$typed" > "$dl_dir/go.fs"
    printf 'include %s\nbye\n' "$dl_dir/go.fs" \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1
    rm -rf "$d"
}
dl_check() {  # $1 = label, $2 = output, $3 = text it must contain
    if printf '%s' "$2" | grep -q -- "$3"; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Got:      %s\n" "$1" \
            "$(printf '%s' "$2" | tail -3 | cut -c1-60)"; ((failed++))
    fi
}
dl_check "deps takes a path of 253 characters" "$(dl_try 253)"      "all 1 requirement met"
dl_check "deps takes a path of 255 characters" "$(dl_try 255)"      "all 1 requirement met"
dl_check "deps takes 252 characters and adds .fs" "$(dl_try 255 bare)" "all 1 requirement met"
dl_check "deps refuses a path of 256 characters" "$(dl_try 256)"    "deps: name too long"
dl_check "deps refuses 253 characters needing .fs" "$(dl_try 256 bare)" "deps: name too long"
rm -rf "$dl_dir"

section "REDO (recompile a captured word from its source)"
# =========================================================================
# Capture is interactive-only, so force it on via BASICFORTH_SESSION=1 (as the
# SEE/SAVE tests do). REDO re-evaluates a word's saved source so a caller picks
# up a redefined leaf — subroutine threading bakes call targets, so the caller
# would otherwise keep calling the old leaf.
redo_dir="$(mktemp -d)"
# A caller recompiled by REDO calls the NEW leaf (prints 9). Result lines have no
# '> ' echo prefix, so '^9' isolates the printed value.
redo_recompile=$( cd "$redo_dir" && printf ': lf 1 ;\n: cl lf ;\n: lf 9 ;\nredo cl\ncl .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^9' )
# Baseline: without REDO the caller still calls the old leaf (prints 1).
redo_stale=$( cd "$redo_dir" && printf ': lf 1 ;\n: cl lf ;\n: lf 9 ;\ncl .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^1' )
# SEE still shows the source after REDO (log record repointed; the 'redo' line
# itself is not captured as the new source).
redo_see=$( cd "$redo_dir" && printf ': lf 1 ;\n: cl lf ;\nredo cl\nsee cl\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null | grep '^: cl' )
# Decline paths: primitive, file-loaded word, unknown word.
redo_prim=$( cd "$redo_dir" && printf 'redo dup\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
redo_file=$( cd "$redo_dir" && printf 'redo cr\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
redo_unknown=$( cd "$redo_dir" && printf 'redo nope\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null )
rm -rf "$redo_dir"

if [[ "$redo_recompile" == 9* ]]; then
    printf "  ${GREEN}PASS${NC}  REDO recompiles a caller against a redefined leaf\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  REDO did not recompile the caller\n    Expected '9...'\n    Got: %q\n" "$redo_recompile"; ((failed++))
fi
if [[ "$redo_stale" == 1* ]]; then
    printf "  ${GREEN}PASS${NC}  baseline: without REDO the caller keeps the old leaf\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  stale-caller baseline\n    Got: %q\n" "$redo_stale"; ((failed++))
fi
if [[ "$redo_see" == ": cl lf ;" ]]; then
    printf "  ${GREEN}PASS${NC}  SEE shows the source after REDO\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  SEE source lost/corrupted after REDO\n    Expected ': cl lf ;'\n    Got: %q\n" "$redo_see"; ((failed++))
fi
if [[ "$redo_prim" == *"is a primitive"* ]]; then
    printf "  ${GREEN}PASS${NC}  REDO declines a primitive\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  REDO primitive decline\n    Got: %q\n" "$redo_prim"; ((failed++))
fi
if [[ "$redo_file" == *"loaded from a file"* ]]; then
    printf "  ${GREEN}PASS${NC}  REDO declines a file-loaded word\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  REDO file-word decline\n    Got: %q\n" "$redo_file"; ((failed++))
fi
if [[ "$redo_unknown" == *"not found"* ]]; then
    printf "  ${GREEN}PASS${NC}  REDO of an unknown word reports not found\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  REDO unknown word\n    Got: %q\n" "$redo_unknown"; ((failed++))
fi

# =========================================================================
section "Persistence of state-setting words (to / is)"
# =========================================================================
# save records direct TO/IS assignments (not just definitions), so a value's
# contents and a deferred word's action survive save + reload. Forced on with
# BASICFORTH_SESSION=1; each runs a session that saves a module, then a fresh
# session that loads it back.
ps_dir="$(mktemp -d)"
( cd "$ps_dir" && printf '0 value pv\n7 to pv\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
ps_to=$( cd "$ps_dir" && printf 'pv .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^7' )
rm -rf "$ps_dir"
ps_dir="$(mktemp -d)"
( cd "$ps_dir" && printf 'defer pg\n: ph pg ;\n:noname 42 ; is pg\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
ps_is=$( cd "$ps_dir" && printf 'ph .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^42' )
rm -rf "$ps_dir"
# Over-capture guard: a TO *inside* a called word compiles a store (not forth_to),
# so calling it neither logs a 'setpc' command line nor persists the runtime value.
ps_dir="$(mktemp -d)"
( cd "$ps_dir" && printf '0 value pc\n: setpc 9 to pc ;\nsetpc\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
ps_call_line=$(grep -c '^setpc$' "$ps_dir/mod.fs")
ps_reload=$( cd "$ps_dir" && printf 'pc .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^0' )
rm -rf "$ps_dir"
# Errored assignment must not leak: the following transient line is not captured.
ps_dir="$(mktemp -d)"
( cd "$ps_dir" && printf '0 value pe\n5 to pe zzz\n1 2 + .\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
ps_leak=$(grep -cE '1 2 \+|5 to pe' "$ps_dir/mod.fs")
rm -rf "$ps_dir"

if [[ "$ps_to" == 7* ]]; then
    printf "  ${GREEN}PASS${NC}  TO assignment persists across save/reload\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  TO did not persist\n    Expected '7...'\n    Got: %q\n" "$ps_to"; ((failed++))
fi
if [[ "$ps_is" == 42* ]]; then
    printf "  ${GREEN}PASS${NC}  IS assignment (defer action) persists across save/reload\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  IS did not persist\n    Expected '42...'\n    Got: %q\n" "$ps_is"; ((failed++))
fi
if [[ "$ps_call_line" == "0" && "$ps_reload" == 0* ]]; then
    printf "  ${GREEN}PASS${NC}  a TO inside a called word is not over-captured\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  over-capture guard\n    call-line count: %q  reload: %q\n" "$ps_call_line" "$ps_reload"; ((failed++))
fi
if [[ "$ps_leak" == "0" ]]; then
    printf "  ${GREEN}PASS${NC}  an errored assignment line does not leak into capture\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  errored-assignment leak\n    matched lines: %q\n" "$ps_leak"; ((failed++))
fi

# =========================================================================
section "Module lifecycle (keep / on-start / on-stop)"
# =========================================================================
# `keep` marks a line that defined nothing to be logged anyway; on-start /
# on-stop are optional words a module defines to (re)acquire and release the
# resources a reload would otherwise strand. Same harness as the to/is section:
# BASICFORTH_SESSION=1 forces capture on for piped input.

# --- keep: a non-defining line reaches the file, and replays ---
mk_dir="$(mktemp -d)"
( cd "$mk_dir" && printf 'variable v\n7 v !\n42 v !  keep\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
mk_kept=$(grep -c '^42 v !  keep$' "$mk_dir/mod.fs")     # the kept line is written verbatim
mk_dropped=$(grep -c '^7 v !$' "$mk_dir/mod.fs")         # the unkept one still is not
mk_replay=$( cd "$mk_dir" && printf 'v @ .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^42' )
# Re-saving the reloaded module must be byte-identical: the `keep` token replayed
# from the file is inert (source-id is the fileid, not 0), so it must not re-log.
cp "$mk_dir/mod.fs" "$mk_dir/before.fs"
( cd "$mk_dir" && printf 'save\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1 )
if cmp -s "$mk_dir/before.fs" "$mk_dir/mod.fs"; then mk_idem=SAME; else mk_idem=DIFF; fi
rm -rf "$mk_dir"

# --- keep: data rows after a CREATE survive (the documented capture gap) ---
mk_dir="$(mktemp -d)"
( cd "$mk_dir" && printf 'create tbl\n1 , 2 , 3 ,  keep\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
mk_tbl=$( cd "$mk_dir" && printf 'tbl @ . tbl cell+ @ . tbl 2 cells + @ .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^1 2 3')
rm -rf "$mk_dir"

# --- data laid down after a CREATE survives save (HERE moved, LATEST did not) ---
mk_dir="$(mktemp -d)"
( cd "$mk_dir" && printf 'create tbl\n1 , 2 , 3 ,\ncreate art\n%%00111100 c,\n%%11111111 c,\n5 5 + .\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
mk_rows=$( cd "$mk_dir" && printf 'tbl @ . tbl cell+ @ . tbl 2 cells + @ . art c@ . art 1+ c@ .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep '^1 2 3 60 255')
mk_transient=$(grep -c '^5 5 + \.$' "$mk_dir/mod.fs")     # still dropped: moved neither
# re-saving the reloaded module must stay byte-identical
cp "$mk_dir/mod.fs" "$mk_dir/before.fs"
( cd "$mk_dir" && printf 'save\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs >/dev/null 2>&1 )
if cmp -s "$mk_dir/before.fs" "$mk_dir/mod.fs"; then mk_rows_idem=SAME; else mk_rows_idem=DIFF; fi
rm -rf "$mk_dir"

# --- a marker rollback moves the pointers BACKWARD: still not captured ---
mk_dir="$(mktemp -d)"
( cd "$mk_dir" && printf 'marker -try\n: doomed 1 ;\n-try\n: keeper 2 ;\nsave mod.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
mk_marker=$(grep -cE '^-try$' "$mk_dir/mod.fs")
mk_keeper=$(grep -c '^: keeper 2 ;$' "$mk_dir/mod.fs")
rm -rf "$mk_dir"

# --- the module verbs must not capture themselves (they move neither pointer) ---
mk_dir="$(mktemp -d)"
( cd "$mk_dir" && printf ': w1 1 ;\nsave mod.fs\n.module\nlist\n-session\nsave\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1 )
mk_verbs=$(grep -cE '^(save|list|\.module|-session|reload)' "$mk_dir/mod.fs")
rm -rf "$mk_dir"

# --- on-start / on-stop fire, in the right order, around each verb ---
mk_dir="$(mktemp -d)"
cat > "$mk_dir/mod.fs" <<'MKEOF'
: on-start  ." [start]" cr ;
: on-stop   ." [stop]" cr ;
: mk-hi  ." hi" cr ;
MKEOF
# startup with a module file runs on-start (parity with reload)
mk_boot=$( cd "$mk_dir" && printf 'bye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep -c '\[start\]')
# load: start only (nothing was open yet); reload: stop then start; new: stop only
mk_seq=$( cd "$mk_dir" && printf 'load mod.fs\nreload\nnew\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>/dev/null \
    | grep -oE '\[(start|stop)\]' | tr '\n' ' ')
# a reload must not leak cells (FIND leaves the name behind when a hook is absent)
mk_depth=$( cd "$mk_dir" && printf 'reload\n.( D=) depth . cr\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>/dev/null | grep -oE 'D=[0-9]+')
rm -rf "$mk_dir"

# --- a module with no hooks is unaffected, and a throwing hook is non-fatal ---
mk_dir="$(mktemp -d)"
cat > "$mk_dir/plain.fs" <<'MKEOF'
: mk-plain  99 ;
MKEOF
mk_plain=$( cd "$mk_dir" && printf 'reload\nmk-plain .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth plain.fs 2>/dev/null | grep '^99')
cat > "$mk_dir/bad.fs" <<'MKEOF'
: on-start  -9 throw ;
: mk-alive  77 ;
MKEOF
mk_bad=$( cd "$mk_dir" && printf 'mk-alive .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth bad.fs 2>/dev/null)
# a hook that reloads must not recurse forever (the timeout is the real assertion)
cat > "$mk_dir/loop.fs" <<'MKEOF'
: on-start  reload ;
: mk-loop  55 ;
MKEOF
mk_loop=$( cd "$mk_dir" && printf 'mk-loop .\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth loop.fs 2>/dev/null | grep '^55')
rm -rf "$mk_dir"

# --- booting?: is this load STARTING the program, or starting it OVER? ---
# So a module can launch itself on a real start without relaunching on edits.
mk_dir="$(mktemp -d)"
cat > "$mk_dir/boot.fs" <<'MKEOF'
: on-start  ." [b" booting? if ." 1" else ." 0" then ." ]" cr ;
: mk-b  1 ;
MKEOF
# boot / reload / load — start, start-over, start
mk_bootq=$( cd "$mk_dir" && printf 'reload\nload boot.fs\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth boot.fs 2>/dev/null \
    | grep -oE '\[b[01]\]' | tr '\n' ' ')
# meaningful only during the hook; false at the prompt
mk_bootout=$( cd "$mk_dir" && printf '.( O=) booting? . cr\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth boot.fs 2>/dev/null \
    | grep -oE 'O=-?[0-9]+')
# a dirty :e reloads TWICE (auto-save, then splice) — both are restarts, so a
# self-launching module must not run itself twice per edit
mk_bootedit=$( cd "$mk_dir" && printf ': mk-extra 9 ;\nedit mk-b\nbye\n' \
    | EDITOR='sed -i s/1/2/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth boot.fs 2>/dev/null \
    | grep -oE '\[b[01]\]' | tr '\n' ' ')
rm -rf "$mk_dir"

if [[ "$mk_kept" == "1" && "$mk_dropped" == "0" && "$mk_replay" == 42* ]]; then
    printf "  ${GREEN}PASS${NC}  keep logs a non-defining line; an unkept one is still dropped\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  keep capture\n    kept: %q  dropped: %q  replay: %q\n" \
        "$mk_kept" "$mk_dropped" "$mk_replay"; ((failed++))
fi
if [[ "$mk_idem" == "SAME" ]]; then
    printf "  ${GREEN}PASS${NC}  a kept line replayed from the file is inert (re-save identical)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  keep re-save not idempotent\n    %q\n" "$mk_idem"; ((failed++))
fi
if [[ -n "$mk_rows" && "$mk_transient" == "0" && "$mk_rows_idem" == "SAME" ]]; then
    printf "  ${GREEN}PASS${NC}  data rows after a create survive save (HERE moved); transient line still dropped\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  create-data capture\n    rows: %q  transient-lines: %q  re-save: %q\n" \
        "$mk_rows" "$mk_transient" "$mk_rows_idem"; ((failed++))
fi
if [[ "$mk_marker" == "0" && "$mk_keeper" == "1" ]]; then
    printf "  ${GREEN}PASS${NC}  a marker rollback (pointers move backward) is still not captured\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  marker rollback captured\n    marker-lines: %q  keeper: %q\n" "$mk_marker" "$mk_keeper"; ((failed++))
fi
# What a line lays down counts whichever region it goes to. A line that ends inside
# `[` leaves the definition open with STATE 0, so each line of it is judged alone,
# and the later ones have no word to show: only code.
mk_saved() {  # <lines typed> -> the file that SAVE writes, its lines joined by |
    local d; d="$(mktemp -d)"
    ( cd "$d" && printf '%s\nsave mod.fs\nbye\n' "$1" \
        | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth >/dev/null 2>&1
      tr '\n' '|' < mod.fs )
    rm -rf "$d"
}
hw_check "a definition that a line leaves inside [ is saved whole" \
    "($(mk_saved ': foo [ 1
2 + ] literal
5 + ;
foo .'))"  "(: foo [ 1|2 + ] literal|5 + ;|)"
hw_check "a line that runs a marker and lays down less than that gave back is not saved" \
    "($(mk_saved 'marker -m
: a 1 ;
-m 150 allot'))"  "(marker -m|: a 1 ;|)"
if [[ "$mk_verbs" == "0" ]]; then
    printf "  ${GREEN}PASS${NC}  the module verbs do not capture themselves\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a module verb leaked into the file\n    matched lines: %q\n" "$mk_verbs"; ((failed++))
fi
if [[ -n "$mk_tbl" ]]; then
    printf "  ${GREEN}PASS${NC}  keep preserves data rows laid down after a create\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  keep after create\n    Expected '1 2 3'\n    Got: %q\n" "$mk_tbl"; ((failed++))
fi
if [[ "$mk_boot" == "1" ]]; then
    printf "  ${GREEN}PASS${NC}  on-start runs for a module given on the command line\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  on-start at startup\n    [start] count: %q\n" "$mk_boot"; ((failed++))
fi
if [[ "$mk_seq" == "[start] [stop] [start] [stop] " ]]; then
    printf "  ${GREEN}PASS${NC}  load/reload/new fire the hooks in order (stop before start)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  hook order\n    Expected '[start] [stop] [start] [stop] '\n    Got: %q\n" "$mk_seq"; ((failed++))
fi
if [[ "$mk_depth" == "D=0" ]]; then
    printf "  ${GREEN}PASS${NC}  a reload leaves the stack balanced\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  reload leaked stack cells\n    Expected 'D=0'\n    Got: %q\n" "$mk_depth"; ((failed++))
fi
if [[ "$mk_plain" == 99* ]]; then
    printf "  ${GREEN}PASS${NC}  a module defining no hooks reloads unchanged\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  hookless module\n    Expected '99'\n    Got: %q\n" "$mk_plain"; ((failed++))
fi
if [[ "$mk_bad" == *"error in on-start hook: -9"* && "$mk_bad" == *77* ]]; then
    printf "  ${GREEN}PASS${NC}  a throwing hook reports and leaves the module usable\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  throwing hook\n    Got: %q\n" "$mk_bad"; ((failed++))
fi
if [[ "$mk_loop" == 55* ]]; then
    printf "  ${GREEN}PASS${NC}  a hook that reloads does not recurse\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  hook re-entrancy\n    Expected '55'\n    Got: %q\n" "$mk_loop"; ((failed++))
fi
if [[ "$mk_bootq" == "[b1] [b0] [b1] " ]]; then
    printf "  ${GREEN}PASS${NC}  booting? true at startup and for load, false for reload\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  booting?\n    Expected '[b1] [b0] [b1] '\n    Got: %q\n" "$mk_bootq"; ((failed++))
fi
if [[ "$mk_bootout" == "O=0" ]]; then
    printf "  ${GREEN}PASS${NC}  booting? is false outside the hook\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  booting? outside the hook\n    Expected 'O=0'\n    Got: %q\n" "$mk_bootout"; ((failed++))
fi
if [[ "$mk_bootedit" == "[b1] [b0] [b0] " ]]; then
    printf "  ${GREEN}PASS${NC}  both reloads of a dirty :e are restarts, not boots\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  booting? across a dirty :e\n    Expected '[b1] [b0] [b0] '\n    Got: %q\n" "$mk_bootedit"; ((failed++))
fi

# =========================================================================
section "Snake Game Prerequisites (cont.)"
# =========================================================================
# Snake game words (test game helpers without loading the full file)
assert_contains "snake screen-pos"     ': screen-pos 80 * + ; 5 3 screen-pos .'   "245"


# =========================================================================
section "Startup: core.fs-not-found warning"
# =========================================================================
# The binary holds only the asm primitives; everything else is in core.fs, found
# via CWD then BASICFORTH_PATH. If it's reachable nowhere, the load is silently
# skipped — so warn on stderr instead of leaving a mysteriously crippled REPL.
# Resolve the binary to an absolute command (FORTH is "./basicforth" or
# "qemu-... ./basicforth"); these subshells cd into a tmpdir with no core.fs.
warn_forth="${FORTH/.\//$PWD/}"
warn_dir="$(mktemp -d)"
# No core.fs reachable (empty CWD, BASICFORTH_PATH unset) → warning on stderr.
# `2>&1 1>/dev/null` keeps stderr only, so the banner/ok (stdout) can't match.
warn_missing=$( cd "$warn_dir" && printf 'bye\n' \
    | env -u BASICFORTH_PATH timeout 5 $warn_forth 2>&1 1>/dev/null )
# core.fs found via BASICFORTH_PATH → no warning on stderr.
warn_found=$( cd "$warn_dir" && printf 'bye\n' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $warn_forth 2>&1 1>/dev/null )
# An empty core.fs in CWD opens but defines nothing — it was FOUND, so no warning
# (detection keys off the file being opened, not off any word being defined).
warn_empty_dir="$(mktemp -d)"
: > "$warn_empty_dir/core.fs"
warn_empty=$( cd "$warn_empty_dir" && printf 'bye\n' \
    | env -u BASICFORTH_PATH timeout 5 $warn_forth 2>&1 1>/dev/null )
rm -rf "$warn_dir" "$warn_empty_dir"

if [[ "$warn_missing" == *"core.fs not found"* && "$warn_missing" == *"BASICFORTH_PATH"* ]]; then
    printf "  ${GREEN}PASS${NC}  warns on stderr when core.fs is not found\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  expected a core.fs-not-found warning on stderr\n    Got: %q\n" "$warn_missing"; ((failed++))
fi
if [[ -z "$warn_found" ]]; then
    printf "  ${GREEN}PASS${NC}  no warning when core.fs is found\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  spurious stderr when core.fs present\n    Got: %q\n" "$warn_found"; ((failed++))
fi
if [[ -z "$warn_empty" ]]; then
    printf "  ${GREEN}PASS${NC}  no warning when core.fs is empty (found, defines nothing)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  spurious warning for an empty but present core.fs\n    Got: %q\n" "$warn_empty"; ((failed++))
fi


# =========================================================================
section "Help system (help / tutorials / apropos)"
# =========================================================================

# Build a throwaway docs directory with two .md topics plus a non-.md file
# that must be ignored. Widgets.md follows the reference-page convention:
# a preamble (title + intro, what `help widgets` prints) up to the first
# "## " heading, then one "## <word> ( effect )" entry block per word.
docs_dir="$(mktemp -d)"
cat > "$docs_dir/Widgets.md" <<'EOF'
# Widgets
The widget subsystem and its gears.

## spin ( n -- )
Spin the widget n times, greased by gears.

    3 spin

## grease oil ( -- )
Lubricate the widget works.

## spin faster ( -- )
Spin at full speed.
EOF
printf '# Sound\nNothing relevant in this one.\n\n## oil ( -- )\nOil the speaker bearings.\n' > "$docs_dir/Sound.md"
printf 'ignore me\n'                              > "$docs_dir/notes.txt"
printf '# Big Topic\nfolded topic body here.\n'   > "$docs_dir/Big_Topic.md"

# docs_check NAME INPUT EXPECTED — run with BASICFORTH_DOCS pointed at docs_dir
docs_check() {
    local name="$1" input="$2" expected="$3"
    local t0 t1 ms output
    t0=$(date +%s.%N)
    output=$(printf '%s\n' "$input" | BASICFORTH_PATH="$FORTH_LIB" \
        BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
    t1=$(date +%s.%N)
    ms=$(elapsed_ms "$t0" "$t1")
    update_slowest "$ms" "$name"
    if [[ "$output" == *"$expected"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Input:    %s\n" "$input"
        printf "    Expected: %s\n" "$expected"
        printf "    Got:      %s\n" "$(echo "$output" | head -5)"
        ((failed++))
    fi
}

docs_check "help lists .md topics"         "help" "Widgets"
docs_check "help lists every topic"        "help" "Sound"
docs_check "help footer names both forms"  "help" "help <word>"
docs_check "help points at tutorials"      "help" "tutorials"
docs_check "help <topic> prints preamble"  "help Widgets" "widget subsystem and its gears"
docs_check "help topic is case-insensitive" "help widgets" "widget subsystem and its gears"
docs_check "help topic folds - and _"      "help big-topic" "folded topic body here"
docs_check "help <word> prints its entry"  "help spin" "Spin the widget n times"
docs_check "help word is case-insensitive" "help SPIN" "Spin the widget n times"
docs_check "help word entry shows heading" "help spin" "## spin ( n -- )"
docs_check "help shared heading, 1st word" "help grease" "Lubricate the widget works"
docs_check "help shared heading, 2nd word" "help oil" "Lubricate the widget works"
docs_check "help on missing name"          "help nope" "no help for nope"
docs_check "stack-effect tokens are not words" "help n" "no help for n"
docs_check "man is retired"                "man Widgets" "? man"
docs_check "topics is retired"             "topics" "? topics"
docs_check "apropos finds a match"         "apropos gears" "Widgets"
docs_check "apropos is case-insensitive"   "apropos GEARS" "Widgets"

# help <topic> stops at the first "## " heading (preamble only, no entries)
pre_out=$(printf 'help Widgets\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$pre_out" == *"widget subsystem"* && "$pre_out" != *"Spin the widget"* ]]; then
    printf "  ${GREEN}PASS${NC}  help <topic> stops at the first entry\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help <topic> stops at the first entry\n"
    printf "    Got:      %s\n" "$(echo "$pre_out" | head -6)"; ((failed++))
fi

# help <word> prints only matching entry blocks (heading to next "## "),
# but ALL of them — `spin` heads two entries, like `begin` in the real docs
ent_out=$(printf 'help spin\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$ent_out" == *"3 spin"* && "$ent_out" == *"Spin at full speed"* \
   && "$ent_out" != *"Lubricate"* && "$ent_out" != *"widget subsystem"* ]]; then
    printf "  ${GREEN}PASS${NC}  help <word> prints every matching entry, only those\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help <word> prints every matching entry, only those\n"
    printf "    Got:      %s\n" "$(echo "$ent_out" | head -10)"; ((failed++))
fi

# ...including entries on different pages: oil is in Widgets.md AND Sound.md
oil_out=$(printf 'help oil\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$oil_out" == *"Lubricate"* && "$oil_out" == *"speaker bearings"* ]]; then
    printf "  ${GREEN}PASS${NC}  help <word> gathers entries across pages\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help <word> gathers entries across pages\n"
    printf "    Got:      %s\n" "$(echo "$oil_out" | head -8)"; ((failed++))
fi

# Each file's group of entries is labeled with the topic page it came from:
# a "<Topic>:" header before the FIRST matched entry — once per file, even
# when the file contributes several entries (spin heads two in Widgets.md)
if [[ $(echo "$ent_out" | grep -c "^Widgets:$") -eq 1 ]]; then
    printf "  ${GREEN}PASS${NC}  help <word> names the topic page, once per file\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help <word> names the topic page, once per file\n"
    printf "    Got:      %s\n" "$(echo "$ent_out" | head -8)"; ((failed++))
fi

# ...and a word documented on two pages gets both headers, each ahead of
# its own group (Widgets: before Lubricate, Sound: before speaker bearings)
w_at=$(echo "$oil_out" | grep -n "^Widgets:$" | head -1 | cut -d: -f1)
s_at=$(echo "$oil_out" | grep -n "^Sound:$"   | head -1 | cut -d: -f1)
lub_at=$(echo "$oil_out" | grep -n "Lubricate"        | head -1 | cut -d: -f1)
spk_at=$(echo "$oil_out" | grep -n "speaker bearings" | head -1 | cut -d: -f1)
if [[ -n "$w_at" && -n "$s_at" && -n "$lub_at" && -n "$spk_at" \
   && "$w_at" -lt "$lub_at" && "$s_at" -lt "$spk_at" ]]; then
    printf "  ${GREEN}PASS${NC}  cross-page entries: each group led by its own topic header\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cross-page entries: each group led by its own topic header\n"
    printf "    Got:      %s\n" "$(echo "$oil_out" | head -10)"; ((failed++))
fi

# The real-docs case that motivated multi-entry help: `help begin` must show
# all three indefinite-loop entries from Language-Reference/Loops.md
# timeout 30 (was 5, was 2): help begin scans the whole Language-Reference
# corpus, and that corpus keeps growing -- the help-coverage sweep of 2026-08-11
# alone took the scan to ~9.6 s under qemu, so 5 s started timing out and the
# test reported "0 '## begin' headings", which reads like a help bug rather than
# a clock. It is emulation cost, not a real one: the same scan is well under a
# second natively. 30 s matches the other corpus-scanning tests above; if this
# ever fires again, measure before believing the docs broke.
begin_out=$(printf 'help begin\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$REPO_ROOT/docs/Language-Reference" timeout 30 $FORTH 2>&1)
if [[ $(echo "$begin_out" | grep -c "^## begin") -eq 3 ]]; then
    printf "  ${GREEN}PASS${NC}  help begin shows all three begin entries\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help begin shows all three begin entries\n"
    printf "    Got %s '## begin' headings\n" "$(echo "$begin_out" | grep -c '^## begin')"; ((failed++))
fi
if [[ $(echo "$begin_out" | grep -c "^Loops:$") -eq 1 ]]; then
    printf "  ${GREEN}PASS${NC}  help begin: one Loops: header for the whole group\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help begin: one Loops: header for the whole group\n"
    printf "    Got %s 'Loops:' headers\n" "$(echo "$begin_out" | grep -c '^Loops:$')"; ((failed++))
fi

# Markdown rendering is tty-only: piped help output must stay byte-identical
# to the file — no escape bytes, and the ## / `` / ** markers intact. (The
# rendered path is exercised by the PTY suite on a real terminal.)
esc_out=$(printf 'help spin\nhelp Widgets\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$esc_out" != *$'\x1b'* && "$esc_out" == *'## spin ( n -- )'* ]]; then
    printf "  ${GREEN}PASS${NC}  piped help: no escape bytes, markdown intact\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  piped help: no escape bytes, markdown intact\n"; ((failed++))
fi

# The attribute words themselves are silent on a piped stdout (the primitive
# checks isatty), so they are safe in scripts and filters.
attr_out=$(printf '10 color 1 background bold reverse italic ." visible" normal cr bye\n' | \
    BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [[ "$attr_out" != *$'\x1b'* && "$attr_out" == *"visible"* ]]; then
    printf "  ${GREEN}PASS${NC}  color/background/bold/reverse/italic/normal: silent when piped\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  color/background/bold/reverse/italic/normal: silent when piped\n"; ((failed++))
fi

# notes.txt is not a topic
notes_out=$(printf 'help\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$notes_out" != *"notes"* ]]; then
    printf "  ${GREEN}PASS${NC}  help excludes notes.txt\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help excludes notes.txt\n"; ((failed++))
fi

# apropos must not list a file that lacks the keyword
ap_out=$(printf 'apropos gears\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$ap_out" != *"Sound"* ]]; then
    printf "  ${GREEN}PASS${NC}  apropos omits non-matching topic\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  apropos omits non-matching topic\n"; ((failed++))
fi

# Unset BASICFORTH_DOCS — every command reports it gracefully
unset_out=$(printf 'help\nhelp stack\ntutorials\n' | BASICFORTH_PATH="$FORTH_LIB" \
    env -u BASICFORTH_DOCS timeout 10 $FORTH 2>&1)
if [[ $(echo "$unset_out" | grep -c "BASICFORTH_DOCS not set") -eq 3 ]]; then
    printf "  ${GREEN}PASS${NC}  help/tutorials with no BASICFORTH_DOCS\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help/tutorials with no BASICFORTH_DOCS\n"
    printf "    Got:      %s\n" "$(echo "$unset_out" | head -4)"; ((failed++))
fi

# Long docs path must not overflow the internal path buffer. Pad the directory
# with resolvable "/." segments so the directory still opens (the kernel/open
# clamp keeps it valid) while the segment length exceeds the path-build buffer.
# Before the bounds check this corrupted the dictionary; now help/apropos just
# find nothing and the REPL stays alive.
long_docs="$docs_dir"
while [ "${#long_docs}" -lt 600 ]; do long_docs="$long_docs/."; done
long_out=$(printf 'help Widgets\nhelp spin\napropos gears\n42 .\nbye\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$long_docs" timeout 10 $FORTH 2>&1)
long_status=$?
if [ "$long_status" -eq 0 ] && [[ "$long_out" == *"42"* ]] && [[ "$long_out" == *"Goodbye!"* ]]; then
    printf "  ${GREEN}PASS${NC}  long docs path does not corrupt memory\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  long docs path does not corrupt memory\n"
    printf "    exit %s, output: %s\n" "$long_status" "$(echo "$long_out" | head -3)"; ((failed++))
fi

# Section grouping: help groups topics under their directory (section) name,
# and apropos labels each hit with its section. A directory named "Tutorials"
# is excluded from bare help (it belongs to `tutorials`); an empty section
# (no .md) prints no header.
sec_base="$(mktemp -d)"
mkdir -p "$sec_base/RefSec" "$sec_base/Tutorials" "$sec_base/EmptySec"
printf '# Alpha\nwidget gear\n' > "$sec_base/RefSec/Alpha.md"
printf '# Beta\nmore widget\n'  > "$sec_base/RefSec/Beta.md"
printf '# Lesson\nnothing\n'    > "$sec_base/Tutorials/Lesson.md"
printf '# Grok — Learn widgets fast\nintro\n' > "$sec_base/Tutorials/Grok.md"
printf 'no title here\n'        > "$sec_base/Tutorials/Plain.md"
# A file whose NAME and TITLE differ -- the shape every installed package has,
# since its lesson is <pkg>::<page>.md while the title reads "# Greeting -- ...".
printf '# Widgetry — Scoped by its package\nbodyword\n' \
    > "$sec_base/Tutorials/pkg::widget.md"
# A title NOT in the "# Name — description" convention: the description falls
# back to the whole title, minus a leading copy of the name, which would
# otherwise print the name twice on the row.
printf '# Nodash a plain title\nintro\n' > "$sec_base/Tutorials/Nodash.md"
printf '# Hyph - written with an ascii hyphen\nintro\n' > "$sec_base/Tutorials/Hyph.md"
# The name is only dropped when it is a WHOLE leading word. Matching bytes
# alone truncated mid-word: "Snug.md" titled "# Snuggle ..." lost its first
# four characters.
printf '# Snuggle Up With Widgets\nintro\n' > "$sec_base/Tutorials/Snug.md"
printf 'not a topic\n'          > "$sec_base/EmptySec/readme.txt"
sec_docs="$sec_base/RefSec:$sec_base/Tutorials:$sec_base/EmptySec"

sec_out=$(printf 'help\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$sec_docs" timeout 10 $FORTH 2>&1)
if [[ "$sec_out" == *"RefSec"* ]] && [[ "$sec_out" == *"Alpha"* ]] \
   && [[ "$sec_out" == *"Beta"* ]]; then
    printf "  ${GREEN}PASS${NC}  help groups under section headers\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help groups under section headers\n"
    printf "    Got:      %s\n" "$(echo "$sec_out" | head -6)"; ((failed++))
fi

# The Tutorials section is bare help's one exclusion — `tutorials` lists it
if [[ "$sec_out" != *"Lesson"* ]]; then
    printf "  ${GREEN}PASS${NC}  help excludes the Tutorials section\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help excludes the Tutorials section\n"; ((failed++))
fi
tuts_out=$(printf 'tutorials\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$sec_docs" timeout 10 $FORTH 2>&1)
if [[ "$tuts_out" == *"Lesson"* ]] && [[ "$tuts_out" == *"tutorial <name>"* ]] \
   && [[ "$tuts_out" != *"Alpha"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials lists only the Tutorials section\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials lists only the Tutorials section\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -4)"; ((failed++))
fi

# The listing shows each tutorial's title line ("# Name — description"
# convention, hashes stripped); a file with no title falls back to its name.
if [[ "$tuts_out" == *"Grok                Learn widgets fast"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials shows the title-line description\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials shows the title-line description\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -5)"; ((failed++))
fi
if [[ "$tuts_out" == *"Plain"* && "$tuts_out" != *"no title here"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials falls back to the file name\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials falls back to the file name\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -5)"; ((failed++))
fi

# The listing must print the name you TYPE, not the title's first word. These
# two differ only for a file like pkg::widget.md, which is exactly the shape an
# installed package has -- when the listing showed the title, `tutorials`
# advertised "Widgetry" and `tutorial Widgetry` answered "no tutorial named".
if [[ "$tuts_out" == *"pkg::widget"* && "$tuts_out" != *"Widgetry"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials lists the name, not the title's first word\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials lists the name, not the title's first word\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -8)"; ((failed++))
fi
# A title with no em dash must not repeat the name into its own description.
if [[ "$tuts_out" == *"Nodash              a plain title"* \
   && "$tuts_out" != *"Nodash              Nodash"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials does not repeat the name as its description\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials does not repeat the name as its description\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -8)"; ((failed++))
fi
# A title that merely STARTS with the name must survive intact.
if [[ "$tuts_out" == *"Snug                Snuggle Up With Widgets"* \
   && "$tuts_out" != *"Snug                gle Up With Widgets"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials strips the name only at a word boundary\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials strips the name only at a word boundary\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -9)"; ((failed++))
fi
# A plain "-" where the em dash should be is the near miss worth absorbing.
if [[ "$tuts_out" == *"Hyph                written with an ascii hyphen"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials absorbs an ascii-hyphen title separator\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials absorbs an ascii-hyphen title separator\n"
    printf "    Got:      %s\n" "$(echo "$tuts_out" | head -8)"; ((failed++))
fi
# ...and that name is one `tutorial` accepts. Asserted on the lesson BODY, not
# on the name: the name appears in the input we just echoed, so matching it
# would pass whether or not the lesson was ever found.
tut_named=$(printf 'tutorial pkg::widget\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$sec_docs" timeout 10 $FORTH 2>&1)
if [[ "$tut_named" == *"bodyword"* && "$tut_named" != *"no tutorial named"* ]]; then
    printf "  ${GREEN}PASS${NC}  a listed package name starts its tutorial\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a listed package name starts its tutorial\n"
    printf "    Got:      %s\n" "$(echo "$tut_named" | head -5)"; ((failed++))
fi

# An empty section (no .md) must not print a header
if [[ "$sec_out" != *"EmptySec"* ]]; then
    printf "  ${GREEN}PASS${NC}  help omits empty section header\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help omits empty section header\n"; ((failed++))
fi

# apropos labels each hit with its section
aps_out=$(printf 'apropos widget\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$sec_docs" timeout 10 $FORTH 2>&1)
if [[ "$aps_out" == *"Alpha (RefSec)"* ]] && [[ "$aps_out" == *"Beta (RefSec)"* ]]; then
    printf "  ${GREEN}PASS${NC}  apropos labels hits with section\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  apropos labels hits with section\n"
    printf "    Got:      %s\n" "$(echo "$aps_out" | head -4)"; ((failed++))
fi

# help sorts names alphabetically within a section (regardless of filesystem
# order) and lays them out three to a row, aligned on a fixed field width.
sort_base="$(mktemp -d)"
for n in Zebra Apple Mango Kiwi; do printf '# %s\n' "$n" > "$sort_base/$n.md"; done
sort_out=$(printf 'help\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$sort_base" timeout 10 $FORTH 2>&1)
if echo "$sort_out" | grep -Eq '^  Apple +Kiwi +Mango$' \
   && echo "$sort_out" | grep -Eq '^  Zebra$'; then
    printf "  ${GREEN}PASS${NC}  help sorts names into three columns\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help sorts names into three columns\n"
    printf "    Got:      %s\n" "$(echo "$sort_out" | head -4)"; ((failed++))
fi
rm -rf "$sort_base"

# `tutorial <name>` resolves only in Tutorials sections — a reference page with
# the same name (e.g. Strings.md in both Language-Reference and Tutorials) must
# not shadow the lesson, even when its directory comes first in the path.
printf '# Grok reference page\nREFBODY\n' > "$sec_base/RefSec/Grok.md"
tut_shadow=$(printf 'tutorial Grok\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$sec_docs" timeout 10 $FORTH 2>&1)
if [[ "$tut_shadow" == *"Learn widgets fast"* && "$tut_shadow" != *"REFBODY"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorial ignores same-named reference pages\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorial ignores same-named reference pages\n"
    printf "    Got:      %s\n" "$(echo "$tut_shadow" | head -4)"; ((failed++))
fi

rm -rf "$sec_base"

# A "topic" that is actually a directory: open() succeeds but read() returns
# EISDIR. help must report it via "(read error)" and the REPL must keep
# running afterward — a regression guard for the preamble pager not aborting
# through (ht-in) (which would skip its directory-fd cleanup and leak it).
mkdir "$docs_dir/Brokendir.md"
brk_out=$(printf 'help Brokendir\n9 9 + .\nbye\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$docs_dir" timeout 10 $FORTH 2>&1)
if [[ "$brk_out" == *"(read error)"* && "$brk_out" == *"18"* ]]; then
    printf "  ${GREEN}PASS${NC}  help on a directory-topic reports read error, REPL survives\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help on a directory-topic (pager cleanup)\n    Got: %s\n" "$(echo "$brk_out" | head -5)"; ((failed++))
fi

rm -rf "$docs_dir"

# ONE definition of "does this heading state a closed stack effect", shared by
# every check that needs it. Two copies is how this drifted twice: first the
# audit did not require an effect at all, then it required an opening paren
# while (head-eff?) had moved on to requiring a closed one. It must stay in
# step with (head-eff?) in core.fs, and the fixture check below is what proves
# it does.
head_eff_awk='
function head_eff(   i, j) {
    for (i = 3; i <= NF; i++) if ($i == "(") {
        for (j = i + 1; j <= NF; j++) if ($j ~ /\)/) return 1
        return 0
    }
    return 0
}'
# A word entry must state a STACK EFFECT; a heading without one is prose and
# contributes no names. Asked of the BINARY, not of a second model of the rule
# -- the audit below re-implements it in awk, and the two drifting apart is
# exactly how `## dup {: x :}` once read as documenting `dup`.
he_dir="$(mktemp -d)"
mkdir -p "$he_dir/Language-Reference" "$he_dir/Guides"
cat > "$he_dir/Language-Reference/Fixture.md" <<'HEEOF'
# Fixture

Preamble.

## hefix-word ( x -- y )
A real entry.

## hefix-locals {: x :}
A locals declaration is NOT a stack effect.

## hefix-open (
An opening paren with nothing to close it is not an effect.

## hefix-unclosed ( x
Neither is an effect that is never closed.

## hefix-empty ( )
An empty effect is still an effect.

## See Also

- hefix-prose is only a word of a prose heading.
HEEOF
# Guides is the deliberate exception: single-token headings, no effect, and
# every one is a topic. The same run must show the rule did not reach it.
printf '# G

Preamble.

## hefixguide
Text.
' > "$he_dir/Guides/G.md"
he_out=$(printf 'help hefix-word
help hefix-locals
help hefix-prose
help also
help hefixguide
help hefix-open
help hefix-unclosed
help hefix-empty
bye
' \
    | BASICFORTH_PATH="$FORTH_LIB" BASICFORTH_DOCS="$he_dir/Language-Reference:$he_dir/Guides" \
      timeout 10 $FORTH 2>&1)
# The awk above re-implements (head-eff?), and a re-implementation that is
# never compared with the thing it models is how this drifted twice. Run it
# over the same fixture and require the SAME verdict the binary just gave.
he_awk=$(awk "$head_eff_awk"'
    /^## / { if (!head_eff()) next
        for(i=2;i<=NF;i++){ if($i=="("){ if(i==2) print "("; else break } else print tolower($i) } }
    ' "$he_dir/Language-Reference/Fixture.md" | sort -u | tr '\n' ' ')
rm -rf "$he_dir"
he_bad=""
# grep -c, not a substring test: "no help for X" and a real entry both mention X.
[ "$(printf '%s' "$he_out" | grep -c 'A real entry')"  = 1 ] || he_bad="$he_bad entry-missing"
[ "$(printf '%s' "$he_out" | grep -c 'no help for hefix-locals')" = 1 ] || he_bad="$he_bad locals-indexed"
[ "$(printf '%s' "$he_out" | grep -c 'no help for hefix-prose')"  = 1 ] || he_bad="$he_bad prose-indexed"
[ "$(printf '%s' "$he_out" | grep -c 'no help for also')"         = 1 ] || he_bad="$he_bad seealso-indexed"
[ "$(printf '%s' "$he_out" | grep -c 'no help for hefixguide')"   = 0 ] || he_bad="$he_bad guides-broken"
# An effect must be CLOSED: a bare "(" is a parenthesis, not a stack effect.
# Without these three the predicate indexed `## foo (` and `## foo ( x`.
[ "$(printf '%s' "$he_out" | grep -c 'no help for hefix-open')"     = 1 ] || he_bad="$he_bad open-paren-indexed"
[ "$(printf '%s' "$he_out" | grep -c 'no help for hefix-unclosed')" = 1 ] || he_bad="$he_bad unclosed-indexed"
[ "$(printf '%s' "$he_out" | grep -c 'no help for hefix-empty')"    = 0 ] || he_bad="$he_bad empty-effect-rejected"
# hefix-word and hefix-empty are exactly the two the binary indexed above.
[ "$he_awk" = "hefix-empty hefix-word " ] || he_bad="$he_bad awk-model-disagrees[$he_awk]"
if [ -z "$he_bad" ]; then
    printf "  ${GREEN}PASS${NC}  a word entry needs a stack effect; prose and locals headings index nothing\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  heading-effect rule:%s\n    Got: %s\n" "$he_bad" "$(echo "$he_out" | head -12)"; ((failed++))
fi

# ...and a heading that MEANT to state an effect but misspelt it must fail
# loudly rather than silently becoming prose. `## foo (x -- y)` reads as an
# entry to a human, has no bare "(" token, and would just lose `help foo`.
# The discriminator is `--`: a stack effect has one, and the only prose heading
# in the tree that carries parentheses (`## Number prefixes ($ hex, ...)`)
# does not -- so this flags the misspelling without flagging ordinary prose.
he_mal=$(awk "$head_eff_awk"'
    /^## / && /--/ { if (!head_eff()) printf "      %s: %s\n", FILENAME, $0 }
    ' "$REPO_ROOT"/docs/Language-Reference/*.md "$REPO_ROOT"/docs/Guides/*.md)
if [ -z "$he_mal" ]; then
    printf "  ${GREEN}PASS${NC}  every heading that states an effect spells it as a closed ( ... )\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a heading states an effect the index cannot read\n%s\n" "$he_mal"; ((failed++))
fi

# Reference coverage audit: every user-facing word in the live dictionary
# must have a "## " heading entry in some docs/Language-Reference page —
# the `help <word>` contract. Parenthesized names are internal by
# convention; the exclusion list is the eight deliberate internals.
# (set -f: the dictionary contains `*` and `*/`, which must not glob.)
audit_words=$(printf 'words\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 \
    | sed -n '2p' | sed 's/ ok *$//')
# A word entry states a stack effect; a prose heading does not, and since
# 2026-08-16 the index requires one here (Guides is the exception). This awk
# MUST track (head-word?) in core.fs -- when it did not, `## dup {: x :}` still
# read as documenting `dup` while `help dup` answered nothing.
audit_heads=$(awk "$head_eff_awk"'
    /^## / {
        if (!head_eff()) next
        for(i=2;i<=NF;i++){ if($i=="("){ if(i==2) print "("; else break } else print tolower($i) } }' \
    "$REPO_ROOT"/docs/Language-Reference/*.md | sort -u)
audit_missing=""
set -f
for w in $audit_words; do
    case "$w" in \(*) continue;; esac
    lw=$(printf '%s' "$w" | tr 'A-Z' 'a-z')
    case " hld lit >digit >digit? fill32 einval page-file chdir " in
        *" $lw "*) continue;;
    esac
    printf '%s\n' "$audit_heads" | grep -qxF -e "$lw" || audit_missing="$audit_missing $w"
done
set +f
if [ -n "$audit_words" ] && [ -z "$audit_missing" ]; then
    printf "  ${GREEN}PASS${NC}  every word has a Language-Reference entry\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  every word has a Language-Reference entry\n"
    printf "    Undocumented:%s\n" "${audit_missing:- (no words output)}"; ((failed++))
fi

# A needs-cmd/needs-lib hint that says "see help <x>" is a promise the help
# system has to keep. `help install` was such a promise and did NOT resolve:
# Install.md lived in docs/, which is design documentation and deliberately
# not on BASICFORTH_DOCS. Nothing caught it, because prose asserting a
# capability is not checked by anything -- so check it here. Every `help <x>`
# named by a dep block in src/forth must answer.
hint_bad=""
hint_seen=""
# DERIVED from setup.sh, never restated here. Checking against a wider path
# would pass on pages the user cannot reach; checking against a copy of the
# path would keep passing after setup.sh changed, which is the same bug one
# level up. Sourced in a subshell so its exports do not leak into the suite,
# which stays environment-independent.
hint_docs=$(cd "$REPO_ROOT" && . ./setup.sh >/dev/null 2>&1 && printf '%s' "$BASICFORTH_DOCS")
while read -r topic; do
    hint_seen="$hint_seen $topic"
    hint_out=$(printf 'help %s\nbye\n' "$topic" \
        | BASICFORTH_PATH="$FORTH_LIB" BASICFORTH_DOCS="$hint_docs" timeout 5 $FORTH 2>&1)
    printf '%s' "$hint_out" | grep -q "no help for" && hint_bad="$hint_bad $topic"
done < <(grep -hoE '^(needs-cmd|needs-lib)[^\\]*help [a-zA-Z0-9_-]+' "$FORTH_LIB"/*.fs \
         | grep -oE 'help [a-zA-Z0-9_-]+$' | awk '{print $2}' | sort -u)
# A Guides page is narrative, so its "## " headings ARE its help sub-topics --
# and the indexer takes EVERY word of a heading as a topic name. "## Get the
# source" therefore published `help Get` and `help source`, the second of which
# collides with a real word. So a Guides heading must be a single token, and it
# must answer with its own page rather than something that shadows it.
# (Language-Reference is exempt: there a heading legitimately names several
# words before its stack effect.)
guide_bad=""
guide_n=0
# What the other sections already answer. Checked against the FILES, not by
# asking help: on a collision help does not lose, it APPENDS -- `help allot`
# would print Memory's real entry AND a slab of the install guide, so a test
# that only asked "did my page come back" sees nothing wrong.
#
# The two lookups fold differently, and the gate has to match each or it
# rejects headings that are actually fine. Measured against the binary:
#   page name   `-` and `_` are equivalent   defining_words -> Defining-Words.md
#   word entry  they are NOT                 next_ch -> no help, only next-ch
#   neither     separators are never dropped definingwords -> no help
guide_page_fold() { printf '%s' "$1" | tr 'A-Z' 'a-z' | tr '_' '-'; }
guide_word_fold() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
ref_pages=$(ls "$REPO_ROOT"/docs/Language-Reference/*.md "$REPO_ROOT"/docs/Tutorials/*.md \
               "$REPO_ROOT"/docs/Guides/*.md 2>/dev/null \
            | xargs -n1 basename | sed 's/\.md$//' | tr 'A-Z' 'a-z' | tr '_' '-' | sort -u)
# Tutorials "## " headings are lesson steps, not word entries, and the indexer
# skips them -- so they are not names anything answers.
# This mirrors (head-word?) in core.fs, token for token, because every
# approximation of it has been wrong in a different way:
#   - cutting at the first "(" loses PARENTHESIZED words -- "## (dlopen) ( ... )"
#     yields nothing, though `help (dlopen)` answers FFI:
#   - cutting at the first " (" is still wrong where the effect does not open
#     with a bare paren: "## Number prefixes ($ hex, % binary, # decimal)"
#     really does publish `%`, `hex,` and `decimal)` as topics
# The rule: split on whitespace and stop at a token that is EXACTLY "(" --
# except as the first token, where "(" is the word itself.
ref_words=$(grep -h "^## " "$REPO_ROOT"/docs/Language-Reference/*.md | sed 's/^## //' \
            | awk '{ for (i = 1; i <= NF; i++) {
                         if ($i == "(") { if (i == 1) print $i; break }
                         print $i } }' \
            | tr 'A-Z' 'a-z' | grep -v '^$' | sort -u)
while read -r file; do
    page=$(basename "$file" .md)
    while read -r head; do
        guide_n=$((guide_n + 1))
        if [ "$(printf '%s' "$head" | wc -w)" -ne 1 ]; then
            guide_bad="$guide_bad ${page}:'${head}'(multi-word)"
            continue
        fi
        # Ask the binary whether the heading is really reachable -- but NOT
        # under emulation. `help <word>` scans every "## " heading in every
        # doc file, which costs 10s per call under qemu against 0.08s for the
        # file-name lookup above; ten headings would add ~100s to the ARM64
        # run to re-check a property of the DOCUMENTATION, identical on both
        # architectures. It still runs natively, including on an ARM64 board.
        if [[ "$FORTH" != *qemu* ]]; then
            got=$(printf 'help %s\nbye\n' "$head" \
                | BASICFORTH_PATH="$FORTH_LIB" BASICFORTH_DOCS="$hint_docs" timeout 20 $FORTH 2>&1)
            printf '%s' "$got" | grep -q "^${page}:" || guide_bad="$guide_bad ${page}:${head}(unreachable)"
        fi
        printf '%s\n' "$ref_pages" | grep -qxF "$(guide_page_fold "$head")" \
            && guide_bad="$guide_bad ${page}:${head}(already a page name)"
        printf '%s\n' "$ref_words" | grep -qxF "$(guide_word_fold "$head")" \
            && guide_bad="$guide_bad ${page}:${head}(already a reference word entry)"
    done < <(grep -h "^## " "$file" | sed 's/^## //')
done < <(ls "$REPO_ROOT"/docs/Guides/*.md 2>/dev/null)
if [ "$guide_n" -gt 0 ] && [ -z "$guide_bad" ]; then
    if [[ "$FORTH" == *qemu* ]]; then
        printf "  ${GREEN}PASS${NC}  every Guides heading is a one-word topic no reference page answers (%d; reachability checked natively)\n" "$guide_n"; ((passed++))
    else
        printf "  ${GREEN}PASS${NC}  every Guides heading is a reachable one-word help topic (%d)\n" "$guide_n"; ((passed++))
    fi
elif [ "$guide_n" -eq 0 ]; then
    printf "  ${YELLOW}SKIP${NC}  Guides headings (no pages found)\n"
else
    printf "  ${RED}FAIL${NC}  a Guides heading is not a usable help topic\n"
    printf "    Bad:%s\n" "$guide_bad"; ((failed++))
fi

# A Guides page's PREAMBLE is the whole of what `help <page>` prints, so it is
# the only place a reader learns the sub-topics exist -- `help x86` has to say
# that `help x86-regs` is a thing, or nothing does. That list is hand-written
# and drifts silently: Install.md gained `## packages` and `## next-steps`
# without either reaching its own index, so both were reachable only by
# guessing the name. Nothing about a missing entry is visible from the page.
guide_idx_bad=""
guide_idx_n=0
while read -r file; do
    page=$(basename "$file" .md)
    preamble=$(awk '/^## /{exit} {print}' "$file")
    while read -r head; do
        guide_idx_n=$((guide_idx_n + 1))
        # Must be an INDEX LINE -- indented, heading first -- not merely the
        # word occurring somewhere in the prose. A plain word match passed
        # `setup` and `session` on Environment.md, whose preamble names
        # neither section but does say "setup.sh" and "interactive session":
        # the two headings the page documents worst were the two the loose
        # check called fine.
        printf '%s' "$preamble" | grep -qE "^ +${head}( |\$)" \
            || guide_idx_bad="$guide_idx_bad ${page}:${head}"
    done < <(grep -h "^## " "$file" | sed 's/^## //')
done < <(ls "$REPO_ROOT"/docs/Guides/*.md 2>/dev/null)
if [ "$guide_idx_n" -gt 0 ] && [ -z "$guide_idx_bad" ]; then
    printf "  ${GREEN}PASS${NC}  every Guides section is listed in its own preamble (%d)\n" "$guide_idx_n"; ((passed++))
elif [ "$guide_idx_n" -eq 0 ]; then
    printf "  ${YELLOW}SKIP${NC}  Guides preamble index (no pages found)\n"
else
    printf "  ${RED}FAIL${NC}  a Guides section is missing from its page's preamble\n"
    printf "    Bad:%s\n" "$guide_idx_bad"; ((failed++))
fi

# `help` prints raw Markdown -- no renderer -- so a table is only as readable as
# its source. A ragged one is genuinely hard to follow in a terminal, which is
# why the reference pages historically used indented blocks instead and carried
# almost no tables at all. Aligned, a table is a good compact form; past a
# certain width it stops being one and the content wants prose.
#
# Character counts, NOT bytes. These tables are full of en/em dashes, ellipses
# and arrows, and awk's length() is bytes under LC_ALL=C -- so a byte-wise
# check calls a correctly aligned table ragged, and a byte-wise *aligner*
# produces one that looks right in the source and renders crooked. Counting
# UTF-8 continuation bytes (0x80-0xBF) and subtracting is locale-independent.
#
# TABLE_MAX_COLS is 80 because that is the terminal a reader actually has, and
# a table that wraps is worse than the ragged one it replaced. The widest today
# renders at 79. A table that cannot make the budget without mangling its cells
# wants to be paragraphs instead -- that is the signal, not a reason to raise
# the number.
TABLE_MAX_COLS=80
# The file list is built and CHECKED before the scan. A glob that stops
# matching -- a section renamed, a directory moved -- would otherwise expand to
# nothing, `2>/dev/null` would eat the error, and the check would keep passing
# over less than it claims to cover. Coverage that disappears quietly is the
# same failure shape as a skip sentinel that stops firing.
tbl_files=()
for tbl_dir in Language-Reference Guides Tutorials; do
    tbl_n=$(ls "$REPO_ROOT/docs/$tbl_dir"/*.md 2>/dev/null | wc -l)
    if [ "$tbl_n" -eq 0 ]; then
        printf "  ${RED}FAIL${NC}  table check found no pages in docs/%s (renamed? moved?)\n" "$tbl_dir"
        ((failed++))
    else
        while IFS= read -r tbl_f; do tbl_files+=("$tbl_f"); done \
            < <(ls "$REPO_ROOT/docs/$tbl_dir"/*.md)
    fi
done
tbl_out=$(LC_ALL=C awk -v max="$TABLE_MAX_COLS" '
    # RENDERED width, which is the only one that matters: `help` strips inline
    # markup on a terminal (and emits ANSI for bold), so a table padded to line
    # up in the SOURCE comes out ragged on screen -- each backtick pair costs 2
    # columns and each ** costs 4, and the loss differs cell by cell. Verified
    # under a PTY: an 85-column header over rows of 73-81. Markdown viewers
    # reflow tables regardless of source padding, so aligning the rendered text
    # is free.
    function clen(s,   t) {
        t = s; gsub(/`/, "", t); gsub(/\*\*/, "", t)
        gsub(/[\200-\277]/, "", t)   # drop UTF-8 continuation bytes...
        return length(t)              # ...so what is left IS the char count
    }
    function flush(   i, j, nf, sig, first, bad) {
        if (nrow < 2) { nrow = 0; return }
        bad = ""
        for (i = 1; i <= nrow; i++) {
            nf = split(row[i], f, "|")
            sig = ""
            for (j = 1; j <= nf; j++) sig = sig clen(f[j]) ","
            if (i == 1) first = sig
            else if (sig != first) bad = "ragged"
            if (clen(row[i]) > max) bad = (bad == "" ? "wide" : bad "+wide")
        }
        if (bad != "") printf "%s:%d(%s) ", short, start, bad
        nrow = 0
    }
    FNR == 1 { flush(); short = FILENAME; sub(/^.*\//, "", short) }
    /^[ \t]*\|/ { if (nrow == 0) start = FNR; row[++nrow] = $0; next }
    { flush() }
    END { flush() }
' "${tbl_files[@]}")
if [ -z "$tbl_out" ]; then
    printf "  ${GREEN}PASS${NC}  every help-path table is column-aligned and under %s columns\n" "$TABLE_MAX_COLS"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a help-path table is ragged or too wide for a terminal\n"
    printf "    Bad: %s\n" "$tbl_out"; ((failed++))
fi

if [ -z "$hint_docs" ]; then
    printf "  ${RED}FAIL${NC}  dep-block help hints: could not read BASICFORTH_DOCS from setup.sh\n"; ((failed++))
elif [ -n "$hint_seen" ] && [ -z "$hint_bad" ]; then
    printf "  ${GREEN}PASS${NC}  every 'see help <x>' in a dep block resolves (%s)\n" "${hint_seen# }"; ((passed++))
elif [ -z "$hint_seen" ]; then
    printf "  ${YELLOW}SKIP${NC}  dep-block help hints (no dep block names one)\n"
else
    printf "  ${RED}FAIL${NC}  a dep block promises help that does not resolve\n"
    printf "    Unresolved:%s\n" "$hint_bad"; ((failed++))
fi

# The same audit for the LIBRARY words, which the core sweep above cannot see:
# they exist only after a `require`, so any library could add a public name
# with no help entry and nothing would notice. Found that way -- snd-dev and
# snd-stream were public-looking names for raw SDL handles. Parenthesized names
# are internal by convention and skipped, as above.
#
# Both checks need libSDL3, since most of the libraries will not load without
# it -- so under qemu, or on a machine with no SDL3, this is the one part of
# the help contract that goes unverified. Both skips are printed rather than
# quietly dropped.
if [[ "$FORTH" == *qemu* ]] || ! "$LDCONFIG" -p 2>/dev/null | grep -q libSDL3; then
    printf "  ${YELLOW}SKIP${NC}  every library word has a reference entry (needs libSDL3)\n"
    printf "  ${YELLOW}SKIP${NC}  the library audit loads every src/forth/*.fs (needs libSDL3)\n"
else
    # EVERY library in src/forth, for the reason the wav tree was added: a
    # library this audit does not `require` is invisible to it, so its public
    # names could ship undocumented. speech.fs loads without libflite (the
    # binding is lazy), so only libSDL3 gates this.
    #
    # The list below is deliberately explicit rather than "these pull in the
    # rest". Some do -- pad.fs brings sdl3.fs, which brings ffi.fs and
    # graphics.fs; disasm.fs brings shellutil.fs -- but reasoning that way is
    # how voice.fs and disasm.fs got left out of the first version of this
    # sweep while a comment claimed they were covered. Both fonts are listed
    # because each defines its own selector word.
    #
    # If a new .fs lands in src/forth, add it here. That is the whole contract:
    # ls src/forth/*.fs should have nothing this loop cannot reach.
    lib_words=$(printf 'require wav.fs\nrequire speech.fs\nrequire pad.fs\nrequire font-terminus-8x16.fs\nrequire font-vga-8x8.fs\nrequire threads.fs\nrequire voice.fs\nrequire disasm.fs\nrequire pkg.fs\nwords\n' \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 25 $FORTH 2>&1 \
        | sed -n '11p' | sed 's/ ok *$//')     # line after the nine requires
    lib_core=$(printf 'words\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1 \
        | sed -n '2p' | sed 's/ ok *$//')
    lib_missing=""
    set -f
    for w in $lib_words; do
        case "$w" in \(*) continue;; esac
        case " $lib_core " in *" $w "*) continue;; esac
        lw=$(printf '%s' "$w" | tr 'A-Z' 'a-z')
        printf '%s\n' "$audit_heads" | grep -qxF -e "$lw" || lib_missing="$lib_missing $w"
    done
    set +f
    if [ -n "$lib_words" ] && [ -z "$lib_missing" ]; then
        printf "  ${GREEN}PASS${NC}  every library word has a reference entry\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  every library word has a reference entry\n"
        printf "    Undocumented:%s\n" "${lib_missing:- (no words output)}"; ((failed++))
    fi

    # ...and that the sweep above really did load every library, rather than a
    # comment claiming it did. `require` leaves an (inc:<file>) guard word per
    # file, so the dictionary itself says what was loaded. A new src/forth/*.fs
    # that nobody added to the list fails HERE, naming the file -- which is the
    # only way the audit above can be trusted to have swept anything.
    # core.fs is excluded: it loads at startup, before any require.
    swept_missing=""
    for f in "$REPO_ROOT"/src/forth/*.fs; do
        b=$(basename "$f")
        [ "$b" = "core.fs" ] && continue
        case " $lib_words " in *" (inc:$b) "*) ;; *) swept_missing="$swept_missing $b";; esac
    done
    if [ -z "$swept_missing" ]; then
        printf "  ${GREEN}PASS${NC}  the library audit loads every src/forth/*.fs\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  the library audit loads every src/forth/*.fs\n"
        printf "    Never loaded, so never audited:%s\n" "$swept_missing"; ((failed++))
    fi
fi

# Reference lint: an entry with NO TEXT under it is blank at the prompt, since
# help shows one heading and the body beneath it. Stacking two headings does
# that, and so does a heading followed only by a blank line -- both read fine
# in the file and are broken where it counts. Six entries shipped that way.
# Only WORD entries are checked: a heading carrying a stack effect "( ... )".
# Headings without one are section titles ("## Constants") that legitimately
# have nothing but more headings under them.
stack_bad=$(awk '
    function flush() { if (pend != "" && !content) print pfile":"pline"  "pend }
    FNR==1 { flush(); pend=""; content=0 }
    /^## / { flush(); content=0; pend=""
             if ($0 ~ /\(/) { pend=$0; pfile=FILENAME; pline=FNR }
             next }
           { if ($0 ~ /[^ \t]/) content=1 }
    END    { flush() }' "$REPO_ROOT"/docs/Language-Reference/*.md)
if [ -z "$stack_bad" ]; then
    printf "  ${GREEN}PASS${NC}  no reference entry is left empty\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  reference entries with no text under them\n"
    printf "    %s\n" "$stack_bad"; ((failed++))
fi

# Markdown lint: a bare intraword asterisk in help prose is emphasis, not
# multiplication — CommonMark (and our pager) turn "w*h*4" into "w<i>h</i>4",
# eating the asterisks, and a lone "w*4" italicizes the rest of the line.
# `help grab` shipped reading "(wh4 bytes)" until 2026-07-20. Wrap such text
# in backticks. Skipped: indented lines (code blocks) and "#" headings, both
# of which the renderer passes through verbatim; `...` spans are stripped
# first because their contents are already safe.
md_star=$(for f in "$REPO_ROOT"/docs/Language-Reference/*.md "$REPO_ROOT"/docs/Tutorials/*.md; do
    sed -e 's/`[^`]*`//g' "$f" | grep -nE '^[^ #].*[A-Za-z0-9]\*[A-Za-z0-9]' \
        | sed "s|^|$(basename "$f"):|"
done)
if [ -z "$md_star" ]; then
    printf "  ${GREEN}PASS${NC}  help prose has no unbackticked intraword '*'\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help prose has no unbackticked intraword '*'\n"
    printf "    Would render as italics:\n%s\n" "$md_star"; ((failed++))
fi

# Markdown lint: an inline `code span` must open and close on ONE line. The
# renderer clears its span state at every newline ((mk-flush) in core.fs), so
# a span that wraps leaves the NEXT line's backtick parity inverted -- the
# closing backtick opens a span instead, and code and prose swap colors for
# the rest of that line. CommonMark allows the wrap; our renderer does not.
# Nine shipped that way: four reference entries (`help fonts`, `help font!`,
# `help thread`, `help defer`) and five tutorial steps across four lessons.
# An odd backtick count on a line is the tell.
# Skipped: indented lines (verbatim code blocks) and fenced blocks, whose ```
# would itself count three -- there are no fences in these dirs today, but a
# future one must not be reported as a wrapped span.
md_span=$(for f in "$REPO_ROOT"/docs/Language-Reference/*.md "$REPO_ROOT"/docs/Tutorials/*.md; do
    awk '/^ {4}|^\t/            { next }
         /^[ \t]*```/           { fence = !fence; next }
         fence                  { next }
         gsub(/`/, "`") % 2     { printf "%d: %s\n", FNR, substr($0, 1, 58) }' "$f" \
        | sed "s|^|$(basename "$f"):|"
done)
if [ -z "$md_span" ]; then
    printf "  ${GREEN}PASS${NC}  help prose has no wrapped code span\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  help prose has no wrapped code span\n"
    printf "    Inverts code and prose on the next line:\n%s\n" "$md_span"; ((failed++))
fi

# =========================================================================
section "Interactive tutorial (tutorial / next / back)"
# =========================================================================

# A tutorial file is just a docs .md walked one "## " step at a time. Step 1 is
# the title + intro before the first heading; each "## " starts a new step.
tut_dir="$(mktemp -d)"
printf '# Lesson One\nintro line about FOO\n## Step Two\ncontent TWO here\n## Step Three\ncontent THREE here\n' \
    > "$tut_dir/Lesson.md"

# tut_check NAME INPUT EXPECTED — run with BASICFORTH_DOCS pointed at tut_dir
tut_check() {
    local name="$1" input="$2" expected="$3"
    local output
    output=$(printf '%s\n' "$input" | BASICFORTH_PATH="$FORTH_LIB" \
        BASICFORTH_DOCS="$tut_dir" timeout 10 $FORTH 2>&1)
    if [[ "$output" == *"$expected"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Input:    %s\n" "$input"
        printf "    Expected: %s\n" "$expected"
        printf "    Got:      %s\n" "$(echo "$output" | head -6)"; ((failed++))
    fi
}

tut_check "tutorial shows step 1"          "tutorial Lesson"                 "intro line about FOO"
tut_check "tutorial step 1 footer"         "tutorial Lesson"                 "step 1"
# The footer shows progress: the scan counts the file's headings to EOF.
tut_check "footer shows the step total"    "tutorial Lesson"                 "step 1/3"
tut_check "footer total on a jump"         $'tutorial Lesson\nstep 3'        "step 3/3"
tut_check "tutorial name is case-insens."  "tutorial lesson"                 "intro line about FOO"
tut_check "next advances to step 2"        $'tutorial Lesson\nnext'          "content TWO here"
tut_check "next twice reaches step 3"      $'tutorial Lesson\nnext\nnext'    "content THREE here"
tut_check "next past end reports end"      $'tutorial Lesson\nnext\nnext\nnext' "end of 'Lesson'"
tut_check "back returns to previous step"  $'tutorial Lesson\nnext\nback'    "intro line about FOO"
# A heading line marks a boundary but is itself shown as that step's title
tut_check "step heading is shown"          $'tutorial Lesson\nnext'          "## Step Two"
# After a step the REPL is live again — a following command runs normally
tut_check "REPL live between steps"        $'tutorial Lesson\n7 8 + .'       "15"
tut_check "next before start hints"        "next"                            "start a tutorial first"
tut_check "back before start hints"        "back"                            "start a tutorial first"
tut_check "step before start hints"        "step"                            "start a tutorial first"
tut_check "unknown tutorial name"          "tutorial nope"                   "no tutorial named nope"
tut_check "tutorial name+step starts there" "tutorial Lesson 2"              "content TWO here"
tut_check "tutorial step arg in footer"    "tutorial Lesson 3"               "step 3"
tut_check "step N jumps"                   $'tutorial Lesson\nstep 3'        "content THREE here"
tut_check "step past end reports end"      $'tutorial Lesson\nstep 9'        "end of 'Lesson'"
tut_check "step non-number is un-parsed"   $'tutorial Lesson\nstep cr 7 8 + .'  "15"
tut_check "tutorial takes a value bookmark" $'3 value spot\ntutorial Lesson spot' "content THREE here"
tut_check "step takes a value name"        $'tutorial Lesson\n2 value spot\nstep spot' "content TWO here"
tut_check "step refuses a variable"        $'tutorial Lesson\nvariable vv 2 vv !\nstep vv drop .( VOK=1)' "VOK=1"
tut_check "end-tutorial confirms"          $'tutorial Lesson\nend-tutorial'  "tutorial ended"
tut_check "end-tutorial then next hints"   $'tutorial Lesson\nend-tutorial\nnext' "start a tutorial first"
tut_check "end-tutorial with none started" "end-tutorial"                    "no tutorial in progress"

# step replays the current step: after next + step, step 2's content printed twice
tut_replay=$(printf 'tutorial Lesson\nnext\nstep\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$tut_dir" timeout 10 $FORTH 2>&1)
if [[ $(echo "$tut_replay" | grep -c "content TWO here") -eq 2 ]]; then
    printf "  ${GREEN}PASS${NC}  step replays the current step\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  step replays the current step\n"
    printf "    Expected 'content TWO here' twice, got: %s\n" "$(echo "$tut_replay" | grep -c 'content TWO here')"; ((failed++))
fi

# back at step 1 stays at step 1 (does not underflow)
tut_b1=$(printf 'tutorial Lesson\nback\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$tut_dir" timeout 10 $FORTH 2>&1)
if [[ "$tut_b1" == *"step 1"* ]] && [[ "$tut_b1" != *"step 0"* ]]; then
    printf "  ${GREEN}PASS${NC}  back at step 1 stays at step 1\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  back at step 1 stays at step 1\n"
    printf "    Got:      %s\n" "$(echo "$tut_b1" | head -4)"; ((failed++))
fi

# Interactive sessions clear the screen per step, but piped input must stay
# plain text: no escape bytes from the (tty?)-guarded page in (print-step).
tut_esc=$(printf 'tutorial Lesson\nnext\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$tut_dir" timeout 10 $FORTH 2>&1)
if [[ "$tut_esc" != *$'\x1b'* ]]; then
    printf "  ${GREEN}PASS${NC}  piped tutorial output has no escape codes\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  piped tutorial output has no escape codes\n"
    printf "    Got escape bytes in: %s\n" "$(echo "$tut_esc" | cat -v | head -3)"; ((failed++))
fi

# The --more-- pager pause is interactive-only: a piped help of a file longer
# than the screen (all preamble — no "## " heading) must print every line
# straight through, with no pause swallowing input and no "-- more" prompt.
for i in $(seq 1 40); do echo "filler line $i"; done > "$tut_dir/Longpage.md"
tut_pager=$(printf 'help Longpage\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$tut_dir" timeout 10 $FORTH 2>&1)
if [[ "$tut_pager" == *"filler line 40"* && "$tut_pager" != *"-- more"* ]]; then
    printf "  ${GREEN}PASS${NC}  piped help never pauses at --more--\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  piped help never pauses at --more--\n"
    printf "    Got:      %s\n" "$(echo "$tut_pager" | tail -3)"; ((failed++))
fi

# The shipped Arrays lesson: starts, has its 14 steps, and its examples run.
arrays_out=$(printf 'tutorial Arrays\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$REPO_ROOT/docs/Tutorials" timeout 10 $FORTH 2>&1)
if [[ "$arrays_out" == *"no built-in array type"* && "$arrays_out" == *"step 1/14"* ]]; then
    printf "  ${GREEN}PASS${NC}  Arrays lesson opens with 14 steps\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  Arrays lesson opens with 14 steps\n"
    printf "    Got:      %s\n" "$(echo "$arrays_out" | head -4)"; ((failed++))
fi
assert_contains "Arrays lesson examples work" \
    $'create nums 5 cells allot\n: nth ( i -- addr ) cells nums + ;\n: init 5 0 do i i * i nth ! loop ;\ninit\n: show 5 0 do i nth @ . loop cr ;\nshow' \
    "0 1 4 9 16"
assert_result "Arrays lesson table example"  \
    $'create days 31 , 28 , 31 , 30 , 31 , 30 , 31 , 31 , 30 , 31 , 30 , 31 ,\n: days-in ( month -- n ) 1- cells days + @ ;\n2 days-in .' \
    "28"

# The shipped Strings lesson: opens with 12 steps, and its examples run.
strings_out=$(printf 'tutorial Strings\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$REPO_ROOT/docs/Tutorials" timeout 10 $FORTH 2>&1)
if [[ "$strings_out" == *"Text on the Stack"* && "$strings_out" == *"step 1/12"* ]]; then
    printf "  ${GREEN}PASS${NC}  Strings lesson opens with 12 steps\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  Strings lesson opens with 12 steps\n"
    printf "    Got:      %s\n" "$(echo "$strings_out" | head -4)"; ((failed++))
fi
assert_contains "Strings lesson compare example" \
    $': yes? ( c-addr u -- flag ) s" yes" compare 0= ;\ns" yes" yes? . s" nope" yes? .' \
    "-1 0"
# The transient-buffer round-robin the lesson teaches: two live at once, the
# third s" reuses the oldest slot.
assert_contains "Strings lesson transient-buffer example" \
    $'s" AAAA" s" BBBB" s" CCCC"\ntype space type space type' \
    "CCCC BBBB CCCC"
assert_contains "Strings lesson keep-a-string example" \
    $'create name 16 allot variable name-len\n: name! ( c-addr u -- ) dup name-len ! name swap cmove ;\n: name@ ( -- c-addr u ) name name-len @ ;\ns" Ada" name!\ns" x" s" y" s" z" 2drop 2drop 2drop\n: greet ." Hello, " name@ type ." !" cr ;\ngreet' \
    "Hello, Ada!"

# The shipped Sprites lesson: opens with 14 steps, and its examples run. The
# drawing examples need SDL, but the art table and the frame-picking idiom are
# pure Forth over an off-screen surface, so they run everywhere (incl. QEMU).
sprites_out=$(printf 'tutorial Sprites\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$REPO_ROOT/docs/Tutorials" timeout 10 $FORTH 2>&1)
if [[ "$sprites_out" == *"Pixel Art That Moves"* && "$sprites_out" == *"step 1/14"* ]]; then
    printf "  ${GREEN}PASS${NC}  Sprites lesson opens with 14 steps\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  Sprites lesson opens with 14 steps\n"
    printf "    Got:      %s\n" "$(echo "$sprites_out" | head -4)"; ((failed++))
fi
# The lesson's two-character color names typed as an art table, keyed blit:
# the __ pixel leaves the red background, the GG pixel paints green.
assert_contains "Sprites lesson art table + transparency" "$GRP
magenta constant __
green   constant GG
: inv-art __ l, GG l, ;
create inv inv-art
: g s red 0 0 8 6 fill-rect  magenta inv 0 0 2 1 blit-key  0 0 p 1 0 p ; g" \
    "16711680 65280"
# The animation idiom: frame counter divided down, then alternating.
assert_contains "Sprites lesson frame-picking idiom" \
    $': pick 16 0 do i 8 / 2 mod if 1 else 0 then . loop ;\npick' \
    "0 0 0 0 0 0 0 0 1 1 1 1 1 1 1 1"

# The shipped Bitmaps lesson: opens with 19 steps, and its examples run. The
# art and the color-per-call payoff are pure Forth over an off-screen
# surface, so they run everywhere (incl. QEMU) without SDL.
bitmaps_out=$(printf 'tutorial Bitmaps\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$REPO_ROOT/docs/Tutorials" timeout 10 $FORTH 2>&1)
if [[ "$bitmaps_out" == *"Sprites You Type in Binary"* && "$bitmaps_out" == *"step 1/19"* ]]; then
    printf "  ${GREEN}PASS${NC}  Bitmaps lesson opens with 19 steps\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  Bitmaps lesson opens with 19 steps\n"
    printf "    Got:      %s\n" "$(echo "$bitmaps_out" | head -4)"; ((failed++))
fi
# The lesson's alien, stamped in two colors from one piece of art.
assert_contains "Bitmaps lesson one shape two colors" "$GRP
: a-art %11000000 c, %01100000 c, ;
create a a-art
: g s red a 0 0 2 2 stamp  green a 0 3 2 2 stamp
  0 0 p 1 1 p 0 3 p 1 4 p ; g"   "16711680 16711680 65280 65280"
# The palette table the lesson indexes with cells (one line, so save keeps it).
assert_contains "Bitmaps lesson palette table" "include $GR
create palette  red , green , blue , yellow , cyan , magenta ,
: pick ( i -- ) cells palette + @ . ;
0 pick 3 pick 5 pick"   "16711680 16776960 16711935"

# The real-docs listing shows each tutorial's "# Name — description" title
real_tuts=$(printf 'tutorials\n' | BASICFORTH_PATH="$FORTH_LIB" \
    BASICFORTH_DOCS="$REPO_ROOT/docs/Tutorials" timeout 10 $FORTH 2>&1)
if [[ "$real_tuts" == *"Arrays              Your First Data Structure"* \
   && "$real_tuts" == *"Strings             Text on the Stack"* \
   && "$real_tuts" == *"Sprites             Pixel Art That Moves"* \
   && "$real_tuts" == *"Machine-Code        What Your Words Compile To"* \
   && "$real_tuts" == *"Snake               Build Your First Game"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials lists real names with descriptions\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials lists real names with descriptions\n"
    printf "    Got:      %s\n" "$(echo "$real_tuts" | head -5)"; ((failed++))
fi
# The em dash belongs to the title, not to the row: it separates the name from
# the description in the FILE and must not reach the listing.
if [[ "$real_tuts" != *"—"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorials strips the title's em dash\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorials strips the title's em dash\n"
    printf "    Got:      %s\n" "$(echo "$real_tuts" | head -5)"; ((failed++))
fi

# Unset BASICFORTH_DOCS — tutorial reports it gracefully
tut_unset=$(printf 'tutorial Lesson\n' | BASICFORTH_PATH="$FORTH_LIB" \
    env -u BASICFORTH_DOCS timeout 10 $FORTH 2>&1)
if [[ "$tut_unset" == *"BASICFORTH_DOCS not set"* ]]; then
    printf "  ${GREEN}PASS${NC}  tutorial with no BASICFORTH_DOCS\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  tutorial with no BASICFORTH_DOCS\n"
    printf "    Got:      %s\n" "$(echo "$tut_unset" | head -3)"; ((failed++))
fi

rm -rf "$tut_dir"

# =========================================================================
section "Shell Words"
# =========================================================================
# pwd / cd navigate the real process directory. `cd` with no argument returns to
# the startup directory (where BasicForth was launched), not $HOME. The startup
# dir here is the directory the test runs in (its physical, symlink-resolved
# path, to match what getcwd reports).
shell_start=$(pwd -P)

# pwd prints the current (startup) directory
assert_contains "pwd shows cwd"          "pwd"                              "$shell_start"
# cd changes directory; pwd reflects it
assert_result "cd changes dir"         $'cd /tmp\npwd'                    "/tmp"
# a failed cd reports the offending path
assert_contains "cd bad path errors"     "cd /no/such/dir"                 "cd: cannot access /no/such/dir"
# bare cd returns to the startup directory (proves cd state really changes:
# shell_start is not present in the input, so this can't pass on echo alone)
assert_contains "bare cd goes home"      $'cd /tmp\ncd\npwd'               "$shell_start"

# cd ~ expands to $HOME. Match $HOME + newline so it isn't satisfied by
# shell_start (which lives *under* $HOME, i.e. contains it as a prefix). Use the
# physical path to match what getcwd reports even if $HOME is a symlink.
th_home=$(cd "$HOME" 2>/dev/null && pwd -P)
th_tilde=$(run_forth $'cd ~\npwd')
if [[ -n "$th_home" && "$th_tilde" == *"$th_home"$'\n'* ]]; then
    printf "  ${GREEN}PASS${NC}  cd ~ expands to \$HOME\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cd ~ did not go to \$HOME (%s)\n    Got: %q\n" "$th_home" "$th_tilde"; ((failed++))
fi
# cd ~ with HOME unset: ~ is left as-is, chdir fails, and it aborts (no " ok").
th_unset=$(printf 'cd ~\n' | env -u HOME BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [[ "$th_unset" == *"cd: cannot access ~"* && "$th_unset" != *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  cd ~ with HOME unset errors gracefully\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cd ~ with HOME unset\n    Got: %q\n" "$th_unset"; ((failed++))
fi
# Only "~" / "~/..." expand. "~user" is a different, unsupported form: it must be
# left UNCHANGED (not concatenated onto $HOME), so cd errors on the literal token.
th_user=$(printf 'cd ~nobody\n' | HOME=/home/x BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [[ "$th_user" == *"cd: cannot access ~nobody"* ]]; then
    printf "  ${GREEN}PASS${NC}  cd ~user is left unchanged (no \$HOME concatenation)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cd ~user mis-expanded\n    Got: %q\n" "$th_user"; ((failed++))
fi
# A pathologically long $HOME must not overflow the expansion buffer: the
# expansion is skipped and cd errors, and the REPL stays alive (prints 4 after).
th_big_home=$(printf '/%.0s' {1..1500})
th_big=$(printf 'cd ~\n2 2 + .\n' | HOME="$th_big_home" BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [[ "$th_big" == *"cannot access"* && "$th_big" == *"4"* ]]; then
    printf "  ${GREEN}PASS${NC}  long \$HOME does not overflow ~ expansion\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  long \$HOME overflowed or crashed\n    Got: %q\n" "$th_big"; ((failed++))
fi
# Off-by-one boundary: the expanded path must fit chdir's buffer *with its NUL*,
# so the usable max is one less than the buffer (1024). A $HOME of exactly 1024
# must be rejected (~ left as-is -> "cannot access ~"), not expanded to a
# 1024-char path. (1023 would expand; this guards the >= vs > boundary.)
th_bound_home=$(printf 'Z%.0s' $(seq 1 1024))
th_bound=$(printf 'cd ~\n' | HOME="$th_bound_home" BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
if [[ "$th_bound" == *"cannot access ~"* && "$th_bound" != *"ZZZ"* ]]; then
    printf "  ${GREEN}PASS${NC}  cd ~ rejects \$HOME at the length boundary (no off-by-one)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cd ~ boundary off-by-one\n    Got: %q\n" "$th_bound"; ((failed++))
fi
# ~ expansion is uniform across the path-taking words, not just cd (regression:
# only cd expanded ~, so `pushd ~`/`ls ~`/`cat ~` failed). pushd ~ -> $HOME; and
# cat ~ expands to $HOME (a directory) so it reaches the read-error path -- an
# UNexpanded "~" would instead be "cannot open file", so this proves expansion.
ps_tilde=$(run_forth $'pushd ~\npwd')
if [[ -n "$th_home" && "$ps_tilde" == *"$th_home"$'\n'* ]]; then
    printf "  ${GREEN}PASS${NC}  pushd ~ expands to \$HOME\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  pushd ~ did not expand\n    Got: %q\n" "$ps_tilde"; ((failed++))
fi
cat_tilde=$(run_forth "cat ~")
if [[ "$cat_tilde" == *"cat: read error"* ]]; then
    printf "  ${GREEN}PASS${NC}  cat ~ expands (~ -> \$HOME dir, hits read error)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cat ~ did not expand\n    Got: %q\n" "$cat_tilde"; ((failed++))
fi

# ls / cat / more over a temp dir with known contents (absolute paths, so the
# binary's own CWD doesn't matter). The expected strings are file *contents* or
# entry names, none of which appear in the echoed input line.
fw_dir="$(mktemp -d)"
printf 'hello\nworld\n' > "$fw_dir/greet.txt"
mkdir "$fw_dir/sub"
assert_contains "ls lists a directory"     "ls $fw_dir"               "greet.txt"
assert_contains "ls shows subdirectories"  "ls $fw_dir"               "sub"
assert_contains "cat dumps a file"         "cat $fw_dir/greet.txt"    "world"
assert_contains "more pages a file"        "more $fw_dir/greet.txt"   "hello"
assert_contains "cat missing file errors"  "cat $fw_dir/nope.txt"     "cat: cannot open file"
assert_contains "ls missing dir errors"    "ls $fw_dir/nope"          "ls: cannot open directory"
# cat on a directory: open() succeeds but read() fails (EISDIR). Must surface the
# error, not silently stop and report success (a read error swallowed by the loop).
assert_contains "cat surfaces read error"  "cat $fw_dir/sub"          "cat: read error"

# Error paths must ABORT (signal failure to the REPL), not print " ok" as if the
# command succeeded. Check the message IS shown and " ok" is NOT, while a
# successful command still prints " ok" (control).
ab_cat=$(run_forth "cat $fw_dir/sub")        # cat a directory -> read error + abort
ab_cd=$(run_forth "cd /no/such/dir")         # cd failure -> abort
ab_more=$(run_forth "more $fw_dir/sub")      # more a directory -> page-file read error + abort
ab_ok=$(run_forth "ls $fw_dir")              # success still prints " ok"
rm -rf "$fw_dir"
if [[ "$ab_cat" == *"cat: read error"* && "$ab_cat" != *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  cat error aborts (no \" ok\")\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cat error returned success to the REPL\n    Got: %q\n" "$ab_cat"; ((failed++))
fi
if [[ "$ab_more" == *"(read error)"* && "$ab_more" != *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  more error aborts (no \" ok\")\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  more error returned success to the REPL\n    Got: %q\n" "$ab_more"; ((failed++))
fi
if [[ "$ab_cd" == *"cd: cannot access"* && "$ab_cd" != *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  cd error aborts (no \" ok\")\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  cd error returned success to the REPL\n    Got: %q\n" "$ab_cd"; ((failed++))
fi
if [[ "$ab_ok" == *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  successful shell word still prints \" ok\"\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  success path lost its \" ok\"\n    Got: %q\n" "$ab_ok"; ((failed++))
fi

# Directory stack: pushd <dir> records the current dir (absolute) and cd's there;
# popd returns to it; dirs lists current + saved. shell_start is the startup dir
# and never appears in the echoed input, so checking it proves the stack really
# recorded/restored the old dir (not an echo artifact).
ps_dir="$(mktemp -d)"
ps_dirs=$(run_forth $'pushd '"$ps_dir"$'\ndirs')        # dirs must list the saved startup dir
ps_pop=$(run_forth $'pushd '"$ps_dir"$'\npopd\npwd')    # popd returns to the startup dir
ps_empty=$(run_forth "popd")                            # popd on empty stack -> abort
ps_bad=$(run_forth "pushd /no/such/dir")                # pushd missing dir -> abort
rm -rf "$ps_dir"
if [[ "$ps_dirs" == *"$shell_start"* ]]; then
    printf "  ${GREEN}PASS${NC}  pushd records dir, dirs lists it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  dirs did not list the pushed dir\n    Got: %q\n" "$ps_dirs"; ((failed++))
fi
if [[ "$ps_pop" == *"$shell_start"* ]]; then
    printf "  ${GREEN}PASS${NC}  popd returns to the pushed-from dir\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  popd did not return home\n    Got: %q\n" "$ps_pop"; ((failed++))
fi
if [[ "$ps_empty" == *"directory stack empty"* && "$ps_empty" != *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  popd on empty stack aborts (no \" ok\")\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  popd on empty stack\n    Got: %q\n" "$ps_empty"; ((failed++))
fi
if [[ "$ps_bad" == *"pushd: cannot access"* && "$ps_bad" != *" ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  pushd to a missing dir aborts (no \" ok\")\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  pushd to a missing dir\n    Got: %q\n" "$ps_bad"; ((failed++))
fi

# popd must NOT lose the saved dir if the restore chdir fails. Deterministic via
# a coproc: pushd, wait for its " ok", remove the saved dir, then popd — the
# entry must survive (still listed by dirs after the failed restore). timeout
# guards against a hang if " ok" never arrives.
pp_from="$(mktemp -d)"; pp_to="$(mktemp -d)"
# $sv_forth is the absolute binary command (the coproc cd's away, so ./basicforth
# would not resolve); set earlier in the session-persistence section.
coproc PP { cd "$pp_from" && BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1; }
printf 'pushd %s\n' "$pp_to" >&"${PP[1]}"
while IFS= read -r -u "${PP[0]}" pp_ln; do [[ "$pp_ln" == *" ok"* ]] && break; done
rmdir "$pp_from"                                   # saved dir vanishes before popd
printf 'dirs\npopd\ndirs\nbye\n' >&"${PP[1]}"
pp_out=""; while IFS= read -r -u "${PP[0]}" pp_ln; do pp_out+="$pp_ln"$'\n'; done
wait "$PP_PID" 2>/dev/null
rm -rf "$pp_to"
pp_after=${pp_out#*cannot restore directory}       # text printed after the failed popd
if [[ "$pp_out" == *"cannot restore directory"* && "$pp_after" == *"$pp_from"* ]]; then
    printf "  ${GREEN}PASS${NC}  popd keeps the saved dir when restore fails\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  popd lost the saved dir on restore failure\n    Got: %q\n" "$pp_out"; ((failed++))
fi

# =========================================================================
section "Version"
# =========================================================================
# -v / --version print the VERSION LINE to stdout and exit 0, before any
# startup work — and unlike the interactive banner, they are NOT gated on a tty
# (so the output is captured here through a pipe). The `version` word prints the
# same line at the REPL. The interactive banner adds a copyright/warranty line
# and a what-to-type-next line, but those live in main.s rather than the
# generated version.inc precisely so that -v stays one line for scripts.

t0=$(date +%s.%N)
v_out=$(printf '' | timeout 10 $FORTH -v 2>&1);        v_status=$?
ver_out=$(printf '' | timeout 10 $FORTH --version 2>&1); ver_status=$?
t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "version flags"

# -v: prints the banner, exits 0, never shows a REPL prompt
if [[ "$v_status" == "0" && "$v_out" == *"*** BasicForth"* && "$v_out" == *"***"* && "$v_out" != *"> "* ]]; then
    printf "  ${GREEN}PASS${NC}  -v prints version, exit 0\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  -v prints version, exit 0\n"
    printf "    Expected: '*** BasicForth ... ***', status 0, no prompt\n    Got:      status %s / %s\n" "$v_status" "$(echo "$v_out" | head -3)"; ((failed++))
fi
# --version: same behavior as -v
if [[ "$ver_status" == "0" && "$ver_out" == *"*** BasicForth"* && "$ver_out" != *"> "* ]]; then
    printf "  ${GREEN}PASS${NC}  --version prints version, exit 0\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  --version prints version, exit 0\n"
    printf "    Expected: '*** BasicForth ...', status 0, no prompt\n    Got:      status %s / %s\n" "$ver_status" "$(echo "$ver_out" | head -3)"; ((failed++))
fi

# the `version` word prints the version line at the REPL
assert_contains "version word"       "version"             "*** BasicForth"

# -v must stay exactly ONE line: scripts parse it, and the interactive banner's
# extra two lines must not leak into it.
if [[ "$(printf '' | timeout 10 $FORTH -v 2>&1 | wc -l)" == "1" ]]; then
    printf "  ${GREEN}PASS${NC}  -v is exactly one line\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  -v is exactly one line\n"
    printf "    Got:      %s lines\n" "$(printf '' | timeout 10 $FORTH -v 2>&1 | wc -l)"; ((failed++))
fi

# `license` — the word the startup banner tells you to type. It must exist (a
# banner promising a word that errors is worse than no banner) and must carry
# both halves of the GPL notice.
assert_contains "license names the GPL" "license"  "GNU General Public License"
assert_contains "license disclaims"     "license"  "WITHOUT ANY WARRANTY"
assert_contains "license is copyright"  "license"  "Copyright (C) 2026 Brandon Blodget"
assert_contains "license stack clean"   "license depth ."  "0"

# =========================================================================
section "Line Editor (BASICFORTH_EDITOR)"
# =========================================================================
# The interactive line editor only engages when stdin is a tty, so force it on
# with BASICFORTH_EDITOR=1 and feed raw key bytes via printf escapes:
#   \033[A up   \033[B down   \033[C right   \033[D left   \001 Ctrl-A (home)
#   \005 Ctrl-E (end)   \177 backspace (DEL).

# assert_editor: editor forced on; output must contain a fixed substring.
assert_editor() {
    local name="$1" input_fmt="$2" expected="$3"
    local t0 t1 ms output
    t0=$(date +%s.%N)
    output=$(printf "$input_fmt" | BASICFORTH_EDITOR=1 timeout 10 $FORTH 2>&1)
    t1=$(date +%s.%N); ms=$(elapsed_ms "$t0" "$t1"); update_slowest "$ms" "$name"
    if [[ "$output" == *"$expected"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n" "$name"
        printf "    Expected: %s\n" "$expected"
        printf "    Got:      %s\n" "$(echo "$output" | head -5)"
        ((failed++))
    fi
}

# assert_editor_count: editor forced on; require exactly N occurrences of a
# needle. Used for history recall, where re-executing the recalled line emits
# its marker an extra time (the echoed command text never contains the marker).
assert_editor_count() {
    local name="$1" input_fmt="$2" needle="$3" want="$4"
    local output n
    output=$(printf "$input_fmt" | BASICFORTH_EDITOR=1 timeout 10 $FORTH 2>&1)
    n=$(printf '%s' "$output" | grep -o -- "$needle" | wc -l | tr -d ' ')
    if [ "$n" = "$want" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s (got %s, want %s)\n" "$name" "$n" "$want"
        ((failed++))
    fi
}

# assert_editor_absent: editor forced on; the output must NOT contain a needle.
assert_editor_absent() {
    local name="$1" input_fmt="$2" needle="$3"
    local output
    output=$(printf "$input_fmt" | BASICFORTH_EDITOR=1 timeout 10 $FORTH 2>&1)
    if [[ "$output" != *"$needle"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s (unexpected '%s')\n" "$name" "$needle"; ((failed++))
    fi
}

# Cursor editing: each line below must still parse to "1 2 + ." → 3.
assert_editor "left-arrow + mid-line insert" '1 2 .\033[D+ \nbye\n'           "3  ok"
assert_editor "backspace deletes at cursor"  '999\177\177\1771 2 + .\nbye\n'   "3  ok"
assert_editor "Ctrl-A home then insert"      '2 + .\0011 \nbye\n'              "3  ok"
assert_editor "Ctrl-E end after Ctrl-A"      '1 2 +\001\005 .\nbye\n'          "3  ok"
# History: 88 emit prints 'X', 89 emit prints 'Y'; recall re-emits the marker.
assert_editor_count "history up recalls prev"      '88 emit\n\033[A\nbye\n'                      'X' 2
assert_editor_count "history up/up/down -> 89"     '88 emit\n89 emit\n\033[A\033[A\033[B\nbye\n' 'Y' 2

# =========================================================================
section "EDIT (external editor)"
# =========================================================================
# `edit <word>` writes the word's source to a temp file, opens it in $EDITOR, and
# on a clean exit splices the new text into the module file and reloads. We drive
# it non-interactively by pointing $EDITOR at a `sed` (or `true`/`false`) instead
# of a real editor. The bad-name paths fail before any editor is spawned.

# Errors before spawning: not-found and primitive (no $EDITOR needed).
ed_pn=$(printf 'edit dup\nbye\n'       | BASICFORTH_SESSION=1 timeout 10 $FORTH 2>&1)
[[ "$ed_pn" == *"edit: dup is a primitive"* && "$ed_pn" == *"try: help dup"* ]] \
    && { printf "  ${GREEN}PASS${NC}  edit reports a primitive and points at help\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  edit reports a primitive\n    Got: %s\n" "$(echo "$ed_pn"|head -3)"; ((failed++)); }
ed_nf=$(printf 'edit nosuchxyz\nbye\n' | BASICFORTH_SESSION=1 timeout 10 $FORTH 2>&1)
[[ "$ed_nf" == *"edit: nosuchxyz not found"* ]] \
    && { printf "  ${GREEN}PASS${NC}  edit reports not found\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  edit reports not found\n    Got: %s\n" "$(echo "$ed_nf"|head -3)"; ((failed++)); }

# An external edit takes effect: sed rewrites ee's body from 1 to 7 in the
# module file, and the reload makes it live. (edit needs a module file: a
# scratch-session word is refused with "save <name> first".)
ed_dir=$(mktemp -d)
printf ': ee 1 ;\n' > "$ed_dir/mod.fs"
ed_ch=$( cd "$ed_dir" && printf 'edit ee\nee .\nbye\n' \
    | EDITOR='sed -i s/1/7/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1)
rm -rf "$ed_dir"
[[ "$ed_ch" == *"7  ok"* ]] \
    && { printf "  ${GREEN}PASS${NC}  edit applies an external editor's changes\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  edit applies an external edit\n    Got: %s\n" "$(echo "$ed_ch"|head -5)"; ((failed++)); }

# An aborting editor (non-zero exit) leaves the word (and file) unchanged.
ed_dir=$(mktemp -d)
printf ': eb 1 ;\n' > "$ed_dir/mod.fs"
ed_ab=$( cd "$ed_dir" && printf 'edit eb\neb .\nbye\n' \
    | EDITOR=false BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth mod.fs 2>&1)
rm -rf "$ed_dir"
[[ "$ed_ab" == *"edit: editor exited with status 1"* && "$ed_ab" == *"1  ok"* ]] \
    && { printf "  ${GREEN}PASS${NC}  edit reports an aborted editor, word unchanged\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  edit aborted-editor handling\n    Got: %s\n" "$(echo "$ed_ab"|head -5)"; ((failed++)); }

# Multi-line formatting survives the round-trip: load a multi-line, commented word
# from a file, edit it with a no-op editor (true), and confirm SEE still shows it
# across lines with the `\` comment intact (the old inline edit flattened it).
cc_dir=$(mktemp -d)
cat > "$cc_dir/cc.fs" <<'FS'
: dbl ( n -- n+n )
  \ doubles the input
  dup + ;
FS
cc_out=$(printf 'edit dbl\nsee dbl\n5 dbl .\nbye\n' \
    | EDITOR=true BASICFORTH_SESSION=1 timeout 10 $FORTH "$cc_dir/cc.fs" 2>&1)
rm -rf "$cc_dir"
if [[ "$cc_out" == *"\ doubles the input"* && "$cc_out" == *"10  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  edit preserves multi-line formatting\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  edit preserves multi-line formatting\n"
    printf "    Got: %s\n" "$(echo "$cc_out" | head -6)"; ((failed++))
fi

# =========================================================================
section "Shelling out (sh / (system))"
# =========================================================================
# `sh <line>` runs the rest of the line via /bin/sh; the interpreter resumes
# after it (so a following Forth token still runs).
sh_out=$(printf 'sh echo hi-from-sh\n42 .\nbye\n' | timeout 10 $FORTH 2>&1)
[[ "$sh_out" == *"hi-from-sh"* && "$sh_out" == *"42  ok"* ]] \
    && { printf "  ${GREEN}PASS${NC}  sh runs a command, interpreter resumes after it\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  sh basic\n    Got: %s\n" "$(echo "$sh_out"|head -4)"; ((failed++)); }
# The child writes to fd 1 ITSELF, so none of our write paths run -- the owed
# newline has to be settled before the fork or the child's first line lands on
# the echoed command line ("sh echo hellohello"). Same for open-pipe with w/o,
# whose child keeps the terminal for stdout. The echo line must therefore end
# right after the command, with the output on the line below.
sh_nl=$(printf 'sh echo hi-from-sh\nbye\n' | timeout 10 $FORTH 2>&1)
if printf '%s' "$sh_nl" | grep -qx '> sh echo hi-from-sh' \
   && printf '%s' "$sh_nl" | grep -qx 'hi-from-sh'; then
    printf "  ${GREEN}PASS${NC}  sh output starts on its own line, not the command's\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  sh output ran onto the command line\n    Got: %s\n" "$(echo "$sh_nl"|head -3)"; ((failed++))
fi
# An R/O pipe pays too. Its child's stdout is the pipe, but it still inherits
# STDERR -- so it can dirty the terminal line, and without paying, the error
# lands on the command line ("> tls: cannot access ..."). The cost is one line
# break on a line that captures silently, which is what any line producing
# output pays; mashed-up error text is worse. The question is never "does this
# fork" but "can anything reach the TERMINAL that we will not write ourselves".
po_nl=$(printf ': t s" ls /definitely-no-such-path" r/o open-pipe drop close-pipe 2drop ;\nt\nbye\n' \
    | timeout 5 $FORTH 2>&1)
if printf '%s' "$po_nl" | grep -qx '> t' \
   && printf '%s' "$po_nl" | grep -q '^ls: cannot access'; then
    printf "  ${GREEN}PASS${NC}  an r/o child's stderr starts on its own line\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  r/o child stderr ran onto the command line\n    Got: %s\n" "$(echo "$po_nl"|head -4)"; ((failed++))
fi
# Bare `sh` opens a shell only at a terminal (the pty suite covers that). On a
# pipe a shell would eat the lines meant for us, so it prints usage and the next
# line still runs.
sh_use=$(printf 'sh\n6 7 * .\nbye\n' | timeout 10 $FORTH 2>&1)
[[ "$sh_use" == *"usage: sh <command>"* && "$sh_use" == *"42  ok"* ]] \
    && { printf "  ${GREEN}PASS${NC}  bare sh on a pipe prints usage, input goes on\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  sh usage\n    Got: %s\n" "$(echo "$sh_use"|head -3)"; ((failed++)); }
# (system) returns the child's exit status: /bin/true -> 0, /bin/false -> 1.
sy_out=$(printf ': st0 s" true"  (system) . ;\n: st1 s" false" (system) . ;\nst0 st1\nbye\n' \
    | timeout 10 $FORTH 2>&1)
[[ "$sy_out" == *"0 1"* || ( "$sy_out" == *"0 "* && "$sy_out" == *"1 "* ) ]] \
    && { printf "  ${GREEN}PASS${NC}  (system) returns the child exit status\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  (system) status\n    Got: %s\n" "$(echo "$sy_out"|head -4)"; ((failed++)); }

# =========================================================================
section "Pipes (open-pipe / close-pipe)"
# =========================================================================
# r/o pipe: read a command's stdout with the ordinary read-line, EOF is a
# clean 0/false/0, and close-pipe reaps the child (wretval wior = 0 0).
pp_out=$(printf 'variable pf\ns" printf %s" r/o open-pipe . pf !\npad 80 pf @ read-line drop drop pad swap type cr\npad 80 pf @ read-line drop drop pad swap type cr\npad 80 pf @ read-line . . . cr\npf @ close-pipe . .\nbye\n' \
    "'aa\\nbb\\n'" | timeout 5 $FORTH 2>&1)
[[ "$pp_out" == *"aa"* && "$pp_out" == *"bb"* && "$pp_out" == *"0 0 0 "* && "$pp_out" == *"0 0  ok"* ]] \
    && { printf "  ${GREEN}PASS${NC}  r/o pipe: read-line captures output, clean EOF, clean close\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  r/o pipe capture\n    Got: %s\n" "$(echo "$pp_out"|head -8)"; ((failed++)); }
# close-pipe returns the child's exit status as wretval ( -- wretval wior ).
assert_contains "close-pipe returns the child exit status" \
    's" exit 3" r/o open-pipe drop close-pipe . .' "0 3"
# w/o pipe: what we write-line becomes the child's stdin.
pw_dir="$(mktemp -d)"
pw_out=$(printf 's" cat > %s/pipe.txt" w/o open-pipe . variable pw pw !\ns" fed through a pipe" pw @ write-line .\npw @ close-pipe . .\nbye\n' \
    "$pw_dir" | timeout 5 $FORTH 2>&1)
pw_file="$(cat "$pw_dir/pipe.txt" 2>/dev/null)"
rm -rf "$pw_dir"
[[ "$pw_out" == *"0 0  ok"* && "$pw_file" == "fed through a pipe" ]] \
    && { printf "  ${GREEN}PASS${NC}  w/o pipe: write-line feeds the child's stdin\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  w/o pipe\n    File: %q\n    Got: %s\n" "$pw_file" "$(echo "$pw_out"|head -5)"; ((failed++)); }
# Two pipes can be open at once; each close reaps its own child.
p2_out=$(printf 'variable p1 variable p2\ns" echo one" r/o open-pipe drop p1 !\ns" echo two" r/o open-pipe drop p2 !\npad 80 p1 @ read-line drop drop pad swap type cr\npad 80 p2 @ read-line drop drop pad swap type cr\np1 @ close-pipe + . p2 @ close-pipe + .\nbye\n' \
    | timeout 5 $FORTH 2>&1)
[[ "$p2_out" == *"one"* && "$p2_out" == *"two"* ]] \
    && { printf "  ${GREEN}PASS${NC}  two pipes open at once, each reads its own child\n"; ((passed++)); } \
    || { printf "  ${RED}FAIL${NC}  two pipes\n    Got: %s\n" "$(echo "$p2_out"|head -6)"; ((failed++)); }
# r/w is refused with EINVAL (deadlock trap), and an fd that never came from
# open-pipe gets EBADF from close-pipe (close-file would leak a zombie).
assert_contains "open-pipe r/w -> EINVAL" 's" true" r/w open-pipe swap drop einval = .' "-1"
assert_contains "close-pipe on a non-pipe fd -> EBADF" '99 close-pipe . .' "9 0"

# =========================================================================
section "REQUIRE (load a file only once)"
# =========================================================================
# A load records a sentinel word (inc:<basename>); require skips a file whose
# sentinel is findable. rlib.fs bumps a REPL-defined counter so the number of
# actual loads is observable.
req_dir="$(mktemp -d)"
echo '1 cnt +!' > "$req_dir/rlib.fs"
printf 'require %s/rlib.fs\n' "$req_dir" > "$req_dir/rtop.fs"

assert_contains "require loads once"          "variable cnt 0 cnt !
require $req_dir/rlib.fs
require $req_dir/rlib.fs
cnt @ ."  "1"
assert_contains "required (string form) skips" "variable cnt 0 cnt !
require $req_dir/rlib.fs
s\" $req_dir/rlib.fs\" required
cnt @ ."  "1"
assert_contains "include still force-reloads"  "variable cnt 0 cnt !
require $req_dir/rlib.fs
include $req_dir/rlib.fs
cnt @ ."  "2"
assert_contains "require by bare name skips a path-loaded file" "variable cnt 0 cnt !
include $req_dir/rlib.fs
require rlib.fs
cnt @ ."  "1"
assert_contains "nested require dedups"        "variable cnt 0 cnt !
require $req_dir/rtop.fs
require $req_dir/rlib.fs
cnt @ ."  "1"
assert_contains "marker rollback -> require reloads" "variable cnt 0 cnt !
marker mm
require $req_dir/rlib.fs
mm
require $req_dir/rlib.fs
cnt @ ."  "2"
assert_error  "require of a missing file errors"  "require zz-no-such-file.fs"  "cannot open"
assert_error  "include of a missing file errors"  "include zz-no-such-file.fs"  "cannot open"
assert_contains "require alone shows usage"    "require"  "usage: require <file>"

# Cycle guard: the sentinel marks a file loaded only after it finishes, so a
# file that loads itself (directly, or around a ring) used to recurse until the
# data stack hit its guard page. A load already in progress is skipped, so the
# body still runs exactly once and the session survives.
printf 'require %s/rself.fs\n1 cnt +!\n'  "$req_dir" > "$req_dir/rself.fs"
printf 'require %s/rb.fs\n1 acnt +!\n'    "$req_dir" > "$req_dir/ra.fs"
printf 'require %s/ra.fs\n1 bcnt +!\n'    "$req_dir" > "$req_dir/rb.fs"

assert_contains "self-require is a no-op, body loads once" "variable cnt 0 cnt !
require $req_dir/rself.fs
.( n=) cnt @ ."  "n=1"
assert_contains "self-include cannot recurse either" "variable cnt 0 cnt !
include $req_dir/rself.fs
.( n=) cnt @ ."  "n=1"
# The skip says so: silence would surface only as an unexplained `? name`
# wherever the missing library word is first used.
assert_contains "a skipped cycle is reported" "variable cnt 0 cnt !
require $req_dir/rself.fs"  "is already loading — skipped"
assert_contains "a require ring loads each file once" "variable acnt 0 acnt !
variable bcnt 0 bcnt !
require $req_dir/ra.fs
.( ring=) acnt @ 10 * bcnt @ + ."  "ring=11"
# The guard is scoped to the load: once it finishes, the file is an ordinary
# candidate again (include still force-reloads it).
assert_contains "the loading mark does not outlive the load" "variable cnt 0 cnt !
require $req_dir/rself.fs
include $req_dir/rself.fs
.( n=) cnt @ ."  "n=2"
# ...including when the load ends in the cannot-open ABORT, which leaves
# through a different exit than the normal one.
assert_error  "a missing file stays reportable"  "require zz-no-such-file.fs
require zz-no-such-file.fs"  "cannot open"
# A startup file is loaded by main.s calling the assembly INCLUDED directly,
# so nothing is on the loading list when its first line runs. (ldg-seed) puts
# it there from (cur-src); without that, `basicforth m.fs` where m.fs requires
# m.fs ran the whole body twice (every definition, and every error, doubled).
printf 'require %s/rboot.fs\n.( BODY) cr\n' "$req_dir" > "$req_dir/rboot.fs"
rboot_out=$(printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH "$req_dir/rboot.fs" 2>&1)
if [[ "$(grep -c BODY <<< "$rboot_out")" == "1" ]]; then
    printf "  ${GREEN}PASS${NC}  a startup file that requires itself runs once\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  startup self-require\n    Got: %q\n" "$rboot_out"; ((failed++))
fi

# Deeper than the loading list can hold: a clear message beats a stack
# overflow. Long basenames fill the 1024-byte list in 9 files, so 12 links
# reach the limit before the ring closes.
deep_pfx=$(printf 'd%.0s' $(seq 110))
for i in 0 1 2 3 4 5 6 7 8 9 10 11; do
    printf 'require %s/%s%d.fs\n' "$req_dir" "$deep_pfx" "$(( (i+1) % 12 ))" \
        > "$req_dir/$deep_pfx$i.fs"
done
assert_error  "a load chain too deep to track aborts cleanly" \
              "require $req_dir/${deep_pfx}0.fs"  "nested too deep"
rm -rf "$req_dir"

# =========================================================================
section "Dirty guard"
# =========================================================================
# (dirty) tracks unsaved log changes: clean at start, set by a definition,
# cleared by save — and an edit ends CLEAN too (it writes the file and
# reloads, which reseeds the log). The save-first prompt itself only
# engages at a real terminal (PTY suite); here we verify the bookkeeping.
dg_dir="$(mktemp -d)"
dg_out=$( cd "$dg_dir" && printf '(dirty) @ .\n: dgw 1 ;\n(dirty) @ .\nsave m.fs\n(dirty) @ .\nedit dgw\n(dirty) @ .\ndgw .\nbye\n' \
    | EDITOR='sed -i s/1/2/' BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
rm -rf "$dg_dir"
if [[ "$dg_out" == *"0  ok"*"-1  ok"*"saved to"*"0  ok"*"0  ok"*"2  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  (dirty) tracks define / save; edit ends clean (reloaded)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  (dirty) bookkeeping\n    Expected 0, -1, saved, 0, 0, 2\n    Got: %q\n" "$dg_out"; ((failed++))
fi
# A typed `require` on a line of its own, in a session with no current file,
# is logged but is not unsaved work: a library loaded to be used once should
# not end the session on a question. Anything else on the line, or a current
# file, and it counts as before.
dgr_dir="$(mktemp -d)"
dgr() { ( cd "$dgr_dir" && printf '%s\n' "$1" \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 10 $sv_forth $2 2>&1 | tr '\n' ' ' ); }
dgr_out=$(dgr 'require shellutil.fs
(dirty) @ .
  REQUIRE   shellutil.fs
(dirty) @ .
save dgr.fs
bye')
if [[ "$dgr_out" == *"0  ok"*"0  ok"*"saved to"* ]] && [ "$(head -1 "$dgr_dir/dgr.fs")" = "require shellutil.fs" ]; then
    printf "  ${GREEN}PASS${NC}  a bare require in a scratch session is logged but not dirty\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  bare require bookkeeping\n    Got: %q\n" "$dgr_out"; ((failed++))
fi
dgr_ok=1
for dgr_line in 'require shellutil.fs \ a note' 'require shellutil.fs : dgq ;' 'create dgt 5 ,'; do
    [[ "$(dgr "$dgr_line
(dirty) @ .
bye")" == *"-1  ok"* ]] || { dgr_ok=0; dgr_bad="$dgr_line"; }
done
[[ "$(dgr 'require shellutil.fs
: dgq ;
(dirty) @ .
bye')" == *"-1  ok"* ]] || { dgr_ok=0; dgr_bad="require then a definition"; }
if [ "$dgr_ok" = 1 ]; then
    printf "  ${GREEN}PASS${NC}  a require with anything beside or after it is still unsaved work\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  require plus more should be dirty\n    Line: %q\n" "$dgr_bad"; ((failed++))
fi
printf ': dgm 1 ;\n' > "$dgr_dir/mod.fs"
dgr_out=$(dgr '(dirty) @ .
require shellutil.fs
(dirty) @ .
bye' mod.fs)
if [[ "$dgr_out" == *"0  ok"*"-1  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  with a current file a typed require is a change to the module\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  require in a module session\n    Got: %q\n" "$dgr_out"; ((failed++))
fi
rm -rf "$dgr_dir"
# In a pipe the guard never prompts: a dirty new/bye proceeds silently (no
# prompt text, no byte of input consumed as an answer).
dg2_out=$( printf ': dgx 1 ;\nnew\n.module\nbye\n' \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1 )
if [[ "$dg2_out" == *"(empty module"* && "$dg2_out" != *"save first"* ]]; then
    printf "  ${GREEN}PASS${NC}  piped input never prompts (new/bye proceed silently)\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  pipe silence\n    Got: %q\n" "$dg2_out"; ((failed++))
fi

# =========================================================================
section "SHELLUTIL (shell-command plumbing)"
# =========================================================================
# the composition layer other libraries require before shelling out
shu_pre="include $FORTH_LIB/shellutil.fs"
assert_contains "shellutil quotes embedded quotes" \
    "$(printf "%s\n(cmd0) s\" a b'c\" (cmd+q) (cmd\$) type" "$shu_pre")" \
    "'a b'\\''c'"
assert_contains "shellutil hex append" \
    "$(printf '%s\n(cmd0) 255 (cmd+x) (cmd$) type' "$shu_pre")"  "0xFF"
assert_result "shellutil line capture" \
    "$(printf '%s\n: t (cmd0) s" echo hello" (cmd+) (cmd-line1) if (cmd-ln) swap type then ; t' "$shu_pre")" \
    "hello"
shu_forth="${FORTH/.\//$PWD/}"        # absolute, so it survives a cd
# a shell-syntax stem must be refused outright. The payload is a harmless
# canary: if the guard ever regresses, the evidence is a file appearing in
# a private directory — never a destructive command.
shu_inj="$(mktemp -d)"
shu_io=$( cd "$shu_inj" && printf '%s\n: t s" x$(touch pwn)x" (sh-mktemp) . ; t\n' "$shu_pre" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $shu_forth 2>&1 )
if printf '%s' "$shu_io" | grep -q "0  ok" && [ ! -e "$shu_inj/pwn" ]; then
    printf "  ${GREEN}PASS${NC}  shellutil rejects a shell-syntax mktemp stem\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  shellutil stem rejection\n    Got: %q\n" "$shu_io"; ((failed++))
fi
rm -rf "$shu_inj"
# an overflowed command must refuse to run, not execute truncated
shu_ovf="$(mktemp -d)"
shu_oo=$( cd "$shu_ovf" && printf '%s\n: t (cmd0) 300 0 do s" 0123456789abcdef" (cmd+) loop s" touch pwn" (cmd+) (cmd-run) . ; t\n' "$shu_pre" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $shu_forth 2>&1 )
if printf '%s' "$shu_oo" | grep -q -- "-1" && [ ! -e "$shu_ovf/pwn" ]; then
    printf "  ${GREEN}PASS${NC}  shellutil refuses to run an overflowed command\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  shellutil overflow refusal\n    Got: %q\n" "$shu_oo"; ((failed++))
fi
rm -rf "$shu_ovf"
# mktemp round-trip: file exists after (sh-mktemp), gone after (sh-rm)
shu_tmp="$(mktemp -d)"
shu_out=$(printf '%s\n: t s" shtest" (sh-mktemp) if (cmd-ln) swap 2dup type cr (sh-rm) then ; t\n' "$shu_pre" \
    | TMPDIR="$shu_tmp" BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
if printf '%s' "$shu_out" | grep -q "shtest-" \
   && [ -z "$(ls -A "$shu_tmp" 2>/dev/null)" ]; then
    printf "  ${GREEN}PASS${NC}  shellutil mktemp + rm round-trip\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  shellutil mktemp + rm round-trip\n    Got: %q\n" "$shu_out"; ((failed++))
fi
rm -rf "$shu_tmp"

# =========================================================================
section "VOICE (rendering speech to WAV)"
# =========================================================================
# voice.fs drives an external text-to-speech engine, and the engine is a
# settable command template — which is exactly what lets these tests run
# everywhere. Three-line shell scripts stand in for the engine, so the
# plumbing (substitution, quoting, every failure ior) is covered on a machine
# with no TTS installed at all, on both architectures. What a stand-in cannot
# tell us is whether a REAL engine's WAV loads; that check needs a real
# engine present and is not faked here.
vc_pre="include $FORTH_LIB/voice.fs"
vc_forth="${FORTH/.\//$PWD/}"        # absolute, so it survives a cd
vc_dir="$(mktemp -d)"
cat > "$vc_dir/engine" <<'SH'
#!/bin/sh
printf '%s' "$1" > "$2"              # $1 = the text, $2 = the output path
SH
cat > "$vc_dir/fails" <<'SH'
#!/bin/sh
exit 7
SH
cat > "$vc_dir/silent" <<'SH'
#!/bin/sh
exit 0                               # exits clean, writes nothing
SH
chmod +x "$vc_dir/engine" "$vc_dir/fails" "$vc_dir/silent"

vc_run() {                           # run Forth lines inside the fixture dir
    # VOICE_ENGINE_CMD is cleared so these are about the stand-in engine and
    # nothing else — voice.fs now reads that variable at load, so an ambient
    # one would make the suite's answers depend on whose shell it ran in.
    ( cd "$vc_dir" && printf '%s\n%s\n' "$vc_pre" "$1" \
        | env -u VOICE_ENGINE_CMD BASICFORTH_PATH="$FORTH_LIB" \
              timeout 10 $vc_forth 2>&1 )
}
vc_run_env() {                       # same, with VOICE_ENGINE_CMD = $1
    ( cd "$vc_dir" && printf '%s\n%s\n' "$vc_pre" "$2" \
        | env VOICE_ENGINE_CMD="$1" BASICFORTH_PATH="$FORTH_LIB" \
              timeout 10 $vc_forth 2>&1 )
}

vc_check() {                         # name, output, pattern
    if printf '%s' "$2" | grep -q -- "$3"; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Got: %q\n" "$1" "$2"; ((failed++))
    fi
}

# $VOICE_ENGINE_CMD is picked up at LOAD time, so `require voice.fs` is enough
# and no one has to paste a template. The built-in default names piper with no
# --data-dir, so it only finds a voice where piper happens to look; leaving the
# environment unread meant watching a render fail with the engine's own "unable
# to find voice", which says nothing about which template produced it.
vc_check "voice.fs takes its template from the environment" \
    "$(vc_run_env './engine %t %o' 's" hi" s" env.txt" voice-render .')" "^0  ok"
# Unset and set-but-EMPTY must both leave the default alone: voice-cmd! with a
# zero length stores an empty template, which would wipe the default rather
# than decline to replace it.
vc_check "an unset variable leaves the built-in default" \
    "$(vc_run 'voice-cmd type')" "^piper -m en_US-libritts-high"
vc_check "an empty variable leaves the built-in default" \
    "$(vc_run_env '' 'voice-cmd type')" "^piper -m en_US-libritts-high"
# ...and so does one too LONG to hold. voice-cmd! refuses by storing nothing,
# which is right for an explicit call but would leave a bare `require voice.fs`
# with "no engine command set" — a working default destroyed by a variable that
# was only ever meant to improve on it.
vc_big="./engine %t %o$(printf '#%.0s' $(seq 1 520))"       # 534 — just past 512
vc_check "an oversized variable leaves the built-in default" \
    "$(vc_run_env "$vc_big" 'voice-cmd type')" "^piper -m en_US-libritts-high"
# ...and an explicit voice-cmd! still beats the environment.
vc_check "voice-cmd! overrides the environment" \
    "$(vc_run_env './engine %t %o' 's" ./fails %t %o" voice-cmd! s" hi" s" o.txt" voice-render .')" \
    "^3 "

# Both placeholders expand, and the text reaches the engine VERBATIM however
# much shell syntax it contains. The payload is a harmless canary: if the
# quoting ever regresses the evidence is a file appearing in a temp
# directory, never a destructive command.
vc_o=$(vc_run 's" ./engine %t %o" voice-cmd!
s" it'"'"'s $(touch pwn) and `touch pwn2`" s" out.txt" voice-render .
." [" voice-why type ." ]"')
if printf '%s' "$vc_o" | grep -q "^0  ok" \
   && [ "$(cat "$vc_dir/out.txt" 2>/dev/null)" = 'it'"'"'s $(touch pwn) and `touch pwn2`' ] \
   && [ ! -e "$vc_dir/pwn" ] && [ ! -e "$vc_dir/pwn2" ] \
   && printf '%s' "$vc_o" | grep -q '\[\]'; then
    printf "  ${GREEN}PASS${NC}  voice-render substitutes %%t/%%o and quotes shell syntax\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  voice-render substitution/quoting\n    Got: %q\n" "$vc_o"; ((failed++))
fi

# A literal printf %s must survive: only %o and %t expand.
vc_o=$(vc_run 's" ./engine %t %o" voice-cmd!
s" 100%s sure" s" pct.txt" voice-render .')
if printf '%s' "$vc_o" | grep -q "^0  ok" \
   && [ "$(cat "$vc_dir/pct.txt" 2>/dev/null)" = "100%s sure" ]; then
    printf "  ${GREEN}PASS${NC}  voice-render leaves a literal %%s alone\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  literal %%s\n    Got: %q\n" "$vc_o"; ((failed++))
fi

# The four failure iors, each with the reason voice-why gives for it.
vc_check "voice-render: no engine command set (ior 1)" \
    "$(vc_run 's" " voice-cmd! s" hi" s" a.wav" voice-render . voice-why type')" \
    "^1 no engine command set"
vc_check "voice-render: engine exits non-zero (ior 3)" \
    "$(vc_run 's" ./fails %t %o" voice-cmd! s" hi" s" b.wav" voice-render . voice-why type')" \
    "^3 engine exited with an error"
vc_check "voice-render: engine writes nothing (ior 4)" \
    "$(vc_run 's" ./silent %t %o" voice-cmd! s" hi" s" c.wav" voice-render . voice-why type')" \
    "^4 engine wrote no audio"

# A STALE output file must not be mistaken for this render's work. Render
# once for real, then point a silent engine at the same path: the answer must
# be "wrote no audio", not the previous take reported as success. Re-rendering
# a vocabulary after a voice model goes missing is exactly this case, and it
# is the worst kind of failure — nothing looks wrong until you listen.
vc_o=$(vc_run 's" ./engine %t %o" voice-cmd!
s" first take" s" stale.txt" voice-render .
s" ./silent %t %o" voice-cmd!
s" second take" s" stale.txt" voice-render . voice-why type')
if printf '%s' "$vc_o" | grep -q "^0  ok" \
   && printf '%s' "$vc_o" | grep -q "^4 engine wrote no audio" \
   && [ ! -e "$vc_dir/stale.txt" ]; then
    printf "  ${GREEN}PASS${NC}  voice-render will not pass off a stale file as success\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  stale output detection\n    Got: %q\n" "$vc_o"; ((failed++))
fi

# Clearing the old output can itself FAIL — a read-only directory, or a path
# that is a directory — and (sh-rm) drops the shell's status, so nothing says
# so. A surviving stale file must not then be counted as this render's work.
# Root may delete from a read-only directory, but nobody may from /proc.
mkdir -p "$vc_dir/ro" && printf 'previous take' > "$vc_dir/ro/old.txt"
chmod 555 "$vc_dir/ro"
vc_old="ro/old.txt"
if [ "$(id -u)" = 0 ]; then vc_old="/proc/version"; fi
vc_was=$(cd "$vc_dir" && cat "$vc_old")
vc_o=$(vc_run 's" ./silent %t %o" voice-cmd!
s" new phrase" s" '"$vc_old"'" voice-render . voice-why type')
if printf '%s' "$vc_o" | grep -q "^5 could not clear the previous output" \
   && [ -n "$vc_was" ] && [ "$(cd "$vc_dir" && cat "$vc_old" 2>/dev/null)" = "$vc_was" ]; then
    printf "  ${GREEN}PASS${NC}  voice-render reports a clearance it could not make\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  undeletable stale output\n    Got: %q\n" "$vc_o"; ((failed++))
fi
# A directory at the output path is the same hazard by another route:
# open-file SUCCEEDS on a directory here, so a size check would call it 4096
# bytes of existing audio. Both checks catch it; the existence one names the
# right culprit instead of blaming the engine.
vc_o=$(vc_run 's" ./engine %t %o" voice-cmd!
s" hello" s" ro" voice-render . voice-why type')
vc_check "voice-render refuses a directory as the output path" \
    "$vc_o" "^5 could not clear the previous output"
chmod 755 "$vc_dir/ro"

# ...but a render that CANNOT run must not destroy the previous take either:
# the removal happens only once the command is known to fit.
vc_o=$(vc_run 's" ./engine %t %o" voice-cmd!
s" keep me" s" keep.txt" voice-render .
here 4200 char a fill
here 4200 s" keep.txt" voice-render .')
if printf '%s' "$vc_o" | grep -q "^0  ok" \
   && printf '%s' "$vc_o" | grep -q "^2  ok" \
   && [ "$(cat "$vc_dir/keep.txt" 2>/dev/null)" = "keep me" ]; then
    printf "  ${GREEN}PASS${NC}  a refused render leaves the previous file intact\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  refused render kept the old file\n    Got: %q\n" "$vc_o"; ((failed++))
fi

# An overlong command must be REFUSED, not run truncated — a truncated
# command could have lost the flag naming its output file. Same canary rule.
vc_o=$(vc_run 's" ./engine %t %o" voice-cmd!
here 4200 char a fill
here 4200 s" $(touch pwn3)" voice-render . voice-why type')
if printf '%s' "$vc_o" | grep -q "^2 engine command too long" \
   && [ ! -e "$vc_dir/pwn3" ]; then
    printf "  ${GREEN}PASS${NC}  voice-render refuses an overlong command\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  overlong command refusal\n    Got: %q\n" "$vc_o"; ((failed++))
fi

# A template too long to hold is stored as NOTHING, not truncated: the
# render that follows must report "no engine command set", never run a
# half-command that lost its output flag.
vc_check "voice-cmd! stores nothing rather than truncating" \
    "$(vc_run 'here 600 char x fill  here 600 voice-cmd!
voice-cmd nip .  s" hi" s" d.wav" voice-render .')" \
    "^0 1  ok"

# The one question a stand-in engine cannot answer: does a REAL engine's WAV
# survive wav-load? Export VOICE_ENGINE_CMD with a template (setup.sh has one)
# and this runs; leave it unset and it skips, saying so. wavcore.fs rather
# than wav.fs on purpose — decoding needs no SDL, so this works on a machine
# with no audio device, and under qemu if an engine is installed there.
# This suite never sources setup.sh — it is deliberately environment-
# independent — so an unset VOICE_ENGINE_CMD used to be reported as "not set",
# which reads as a fact about the machine. It is not: it is a fact about the
# caller's shell. On a Pi with piper installed and working, this printed
# `(VOICE_ENGINE_CMD not set)` and was reported during the v0.16.0 verification
# as "piper is not on the Pi". Derive the engine the way setup.sh does instead,
# so the capability decides. Not a copy of setup.sh's value — an independent
# derivation from the same source (PATH), which is why the two cannot drift
# into pointing at different installs.
vc_voices="${PIPER_VOICES:-$HOME/.local/share/piper-voices}"
vc_engine="$VOICE_ENGINE_CMD"
vc_why="VOICE_ENGINE_CMD not set and no engine found"
if [ -z "$vc_engine" ]; then
    vc_piper="$(command -v piper 2>/dev/null)"
    if [ -z "$vc_piper" ]; then
        vc_why="no engine: install piper, or export VOICE_ENGINE_CMD -- see help engines"
    elif [ ! -d "$vc_voices" ]; then
        # piper without voices is a half-finished install, not a code fault, so
        # say which half is missing rather than failing the render.
        vc_why="piper found but no voices in $vc_voices -- see help engines"
    else
        vc_engine="$vc_piper --data-dir $vc_voices -m ${PIPER_VOICE:-en_US-libritts-high} -f %o -- %t"
    fi
fi

if [ -n "$vc_engine" ] && [ "${vc_engine//\"/}" != "$vc_engine" ]; then
    # A template is handed to voice-cmd! through s", which ends at the first
    # double quote — so one here would silently leave the DEFAULT template in
    # force and fail this test for a reason that looks nothing like the cause.
    printf "  ${YELLOW}SKIP${NC}  real engine render+decode (VOICE_ENGINE_CMD contains a \" — use single quotes)\n"
elif [ -n "$vc_engine" ]; then
    vc_real=$(printf 's" %s" voice-cmd!\ninclude %s/wavcore.fs\ns" you win" s" real.wav" voice-render .\n: t s" real.wav" wav-load dup 0= if drop ." LOADFAIL " wav-why type exit then\n  dup wav-frames 0> . dup wav-chans 0> . dup wav-rate . wav-free ;\nt\n' \
        "$vc_engine" "$FORTH_LIB")
    # a neural engine loads its model before it says anything: seconds, not ms
    vc_o=$( cd "$vc_dir" && printf '%s\n' "$vc_pre" "$vc_real" \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 120 $vc_forth 2>&1 )
    if printf '%s' "$vc_o" | grep -q "^0  ok" \
       && printf '%s' "$vc_o" | grep -q "^-1 -1 "; then
        printf "  ${GREEN}PASS${NC}  a real engine's WAV renders and decodes (%s)\n" \
            "$(printf '%s' "$vc_o" | sed -n 's/^-1 -1 \([0-9]*\).*/\1 Hz/p' | head -1)"
        ((passed++))
    else
        printf "  ${RED}FAIL${NC}  real engine render+decode\n    Got: %q\n" "$vc_o"; ((failed++))
    fi
else
    printf "  ${YELLOW}SKIP${NC}  real engine render+decode (%s)\n" "$vc_why"
fi

chmod -R u+w "$vc_dir" 2>/dev/null
rm -rf "$vc_dir"

# =========================================================================
section "DIS (disassembler)"
# =========================================================================
# dis shells out to objdump, so it needs binutils; under qemu the child
# processes run natively, so decoding the aarch64 guest needs the cross
# objdump (same package as the cross assembler this build already used).
if ! command -v objdump >/dev/null 2>&1; then
    printf "  ${YELLOW}SKIP${NC}  dis tests (objdump not installed)\n"
elif [[ "$FORTH" == *qemu* ]] && ! command -v aarch64-linux-gnu-objdump >/dev/null 2>&1; then
    printf "  ${YELLOW}SKIP${NC}  dis tests (no aarch64-capable objdump on the host)\n"
else
    dis_pre="include $FORTH_LIB/disasm.fs"
    assert_contains "dis colon word: banner" \
        "$(printf '%s\n: sq dup * ;\ndis sq' "$dis_pre")"  "bytes at"
    assert_contains "dis colon word: call targets annotated" \
        "$(printf '%s\n: sq depth * ;\ndis sq' "$dis_pre")"  '\ depth'
    assert_contains "dis colon word: ends at ret" \
        "$(printf '%s\n: sq dup 5 ;\ndis sq' "$dis_pre")"  "ret"
    # `two` ends in a jump to `depth`, or in a call to it and a return.
    dis_two=$(run_forth "$dis_pre
: two dup depth ;
dis two" | grep -F '\ ')
    if [ "$OPT_MODE" = "off" ]; then dis_exp='call|bl'; else dis_exp='jmp|b'; fi
    hw_check "dis colon word: a last call is a jump, and named" \
        "$(echo "$dis_two" | tail -1 | grep -cE "[[:space:]]($dis_exp)[[:space:]].*[\] depth$")"  "1"
    # A primitive copied in place is no call: its first instruction has its name,
    # once, and the others have none. With the switch off they are calls, and named.
    dis_names() { run_forth "$dis_pre
create v 16 allot : q [ ] ; : t $1 ;
dis t" | sed '/^> /d' | grep -o '[\] .*' | tr '\n' ' '; }
    # The words that work on items in registers are not, and have no name.
    dis_arm=0; run_forth "$dis_pre
dis dup" | grep -q 'x20' && dis_arm=1
    dis_a() { if [ "$dis_arm" = 1 ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
    dis_o() { if [ "$OPT_MODE" = "off" ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }
    hw_check "dis names each primitive that was copied" \
        "$(dis_names "negate invert q abs s>d >r [ ] r> 2/ v")"  \
        "$(dis_o '\ q \ s>d \ r> \ v ' \
            '\ negate \ invert \ q \ abs \ s>d \ >r \ r> \ 2/ \ v ')"
    hw_check "dis names the stack words where they are called" \
        "$(dis_names "dup swap over nip q rot 2drop @ * + 1+ = drop v")"  \
        "$(dis_o '\ q \ v ' '\ dup \ swap \ over \ nip \ q \ rot \ 2drop \ @ \ * \ + \ 1+ \ = \ drop \ v ')"
    # What waits is written out with stores, and none of those is a `dup`.
    if [ "$OPT_MODE" != "off" ]; then hw_check "dis takes no push for a dup" \
        "$(dis_names "1+ dup 10 and dup v + dup v ! dup 5 v ! v @ 20 v 3 + @ 5000000000")"  \
        "$(dis_a '\ v \ v \ v \ v \ v \ v \ v ' '\ v \ v \ v \ v \ v ')"; fi
    # The index of a loop is in registers, and j and r@ read the return stack.
    hw_check "dis tells i, j and r@ apart" \
        "$(dis_names "3 0 do 4 0 do i j r@ + + drop i dup +loop loop")"  \
        "$(dis_o "$(dis_a '\ i \ j \ r@ \ i \ i ' '\ i \ j \ r@ \ i ')" '\ i \ j \ r@ \ + \ + \ drop \ i \ dup ')"
    # A word that takes i from its registers itself is on the line that has them. What
    # follows a push there is no `dup`.
    if [ "$OPT_MODE" != "off" ]; then
        # ARM64 may add the index up in a line of its own first, and that is named too.
        hw_check "dis names what a load or a store through i is" \
            "$(dis_names "do i @ i c@ i w@ i l@ 2drop 2drop i 2@ i ! i c! i w! i l! i 2! i +! 5 i ! 0 i c! 5 i w! 5 i l! 5 i +! 500 i +! loop")"  \
            "$(dis_a '\ i @ \ i c@ \ i w@ \ i l@ \ i 8 + @ \ i @ \ i ! \ i c! \ i w! \ i l! \ i ! \ i 8 + ! \ i +! \ i ! \ i c! \ i w! \ i l! \ i +! \ i +! ' \
                '\ i @ \ i c@ \ i w@ \ i l@ \ i \ i 2@ \ i ! \ i c! \ i w! \ i l! \ i \ i 2! \ i \ i +! \ i ! \ i c! \ i w! \ i l! \ i \ i +! \ i \ i +! ')"
        hw_check "dis names i where another instruction works with it" \
            "$(dis_names "do i + i i ! i < if dup i xor then dup i 2@ dup i @ v i + 1 +loop")"  \
            "$(dis_a '\ i \ i \ i ! \ i \ i \ i 8 + @ \ i @ \ i @ \ v \ i ' \
                '\ i \ i \ i ! \ i \ i \ i \ i 2@ \ i @ \ v \ i ')"
        # With a scale and an offset the line shows the whole of it.
        hw_check "dis names what a load or a store through i cells arr + is" \
            "$(dis_names "do i cells v + @ i cells v + ! 5 v i cells + ! i 2* v + w@ i 4 + @ i 4 - c! dup i 3 + c@ loop")"  \
            "$(dis_a '\ i \ i cells v + @ \ i \ i cells v + ! \ i \ i cells v + ! \ i \ i 2* v + w@ \ i 4 + @ \ i 4 - c! \ i 3 + c@ ' \
                '\ i \ v \ i cells v + @ \ i \ v \ i cells v + ! \ i \ v \ i cells v + ! \ i \ v \ i 2* v + w@ \ i \ i 4 + @ \ i \ i 4 - c! \ i \ i 3 + c@ ')"
        hw_check "dis names what a two-cell word or a sum with i is" \
            "$(dis_names "do i 8 + 2@ v 3 + i cells + 2! i 2* 2* 8 + + i cells i cells ! i v + 5000000000 v i + ! i cells 5000000000 + c@ 5 i 8 + +! i 2* 2* + loop")"  \
            "$(dis_a '\ i 16 + @ \ i 8 + @ \ i \ i cells v + 3 + ! \ i cells v + 11 + ! \ i \ i 2* 2* 8 + \ i \ i cells \ i \ i cells ! \ i v + ! \ i cells 5000000000 + c@ \ i 8 + +! \ i \ i 2* 2* \ i v + ' \
                '\ i \ i 8 + 2@ \ v + 3 \ i cells v + 3 + \ i cells v + 3 + 2! \ i \ i 2* 2* \ i 2* 2* 8 + \ i \ i cells \ i cells ! \ v \ i v + \ i v + ! \ i cells 5000000000 + \ i cells 5000000000 + c@ \ i \ i 8 + +! \ i \ i 2* 2* ')"
        hw_check "dis: a push of i, and what works on that" \
            "$(dis_names "do i cells dup i + drop i begin 1+ dup until i 8 + q i cells cells loop")"  \
            "$(dis_a '\ i \ i \ i cells \ i \ i cells \ i \ i 8 + \ q \ i \ i cells ' \
                '\ i \ i \ i cells \ i \ i \ i 8 + \ q \ i \ i cells ')"
        # What ARM64's registers hold is followed from line to line, up to a branch. The second
        # word has no branch, so the store there is named.
        [ "$dis_arm" = 1 ] && hw_check "dis forgets at a branch what the registers held" \
            "$(dis_names 'do i 4 + @ [ $14000001 4 (code,) $F9000149 4 (code,) ] loop')$(dis_names 'do i 4 + @ [ $F9000149 4 (code,) ] loop')"  \
            '\ i \ i 4 + @ \ i \ i 4 + @ \ i ! '
        hw_check "dis names -rot" "$(dis_names "-rot 1 2 rot")"  ""
    fi
    # The end of a loop: one add, and a branch back to it if that is all there is.
    hw_check "dis shows the two instructions that a loop goes round" \
        "$(run_forth "$dis_pre
: e 1000 0 do loop ;
dis e" | awk '/add +\$0x1,%rbx|adds\tx27, x27, #0x1/ { sub(":", "", $1); at = $1; next }
              at { print ($NF == "0x" at && /jno|b\.vc/) ? "round" : $0; exit }')"  "round"
    hw_check "dis does not take an if for a drop" \
        "$(dis_names "if s>d then v")"  '\ s>d \ v '
    assert_contains "dis primitive: bounded by symbol" \
        "$(printf '%s\ndis dup' "$dis_pre")"  "<forth_dup>:"
    assert_contains "dis primitive: banner" \
        "$(printf '%s\ndis dup' "$dis_pre")"  "(in the binary)"
    # stage 2: inline data is split out of the stream, not decoded as code.
    # A constant, a variable and their kin have the same code. What tells them apart
    # is two cells of data behind it, which are printed as what they are.
    dis_data="$dis_pre
42 constant kk variable vv 5 value uu defer dd defer de ' dup is de
: mk create , does> @ ; 6 mk ww : dk constant does> 1+ ; 7 dk wk"
    for dis_w in 'kk|pushes: 42|then: return' 'vv|pushes: its body|then: return' 'uu|pushes: 5|then: return' \
                 'dd|action: no named word|then: execute' 'de|action: dup|then: execute' \
                 'ww|pushes: its body|then: does> of mk' 'wk|pushes: 7|then: does> of dk'; do
        IFS='|' read -r dis_w dis_a dis_b <<< "$dis_w"
        dis_out=$(run_forth "$dis_data
dis $dis_w" | sed '/^> /d')
        hw_check "dis shows the data of $dis_w: $dis_a, $dis_b" \
            "$(grep -cF "\\ $dis_a" <<< "$dis_out") $(grep -cF "\\ $dis_b" <<< "$dis_out") $(grep -c '[\] lit$' <<< "$dis_out")"  "1 1 0"
    done
    assert_absent "dis shows no such cells for a colon word" \
        "$(printf '%s\n: w 5 ;\ndis w' "$dis_pre")"  "then: "
    # ...and a plain number is now an immediate: no call, and no cell to split.
    # Asserted as an ABSENCE because the instruction that replaced it differs
    # per architecture (movq $0x5 against movz #5), and this suite runs on both.
    assert_absent "dis: a number compiles no call to lit" \
        "$(printf '%s\n: five 5 ;\ndis five' "$dis_pre")"  "literal: 5"
    # The text of a string is found by the address the code holds.
    for dis_w in 's"|hi there"|s" hi there"' '."|hi there"|s" hi there"' 'abort"|hi there"|s" hi there"' \
                 'c"|hi there"|c" hi there"' 's\"|hi\tth\"re"|s" hi.th"re"' 's"|"|s" "' \
                 's"|0123456789012345678901234567890123456789abc"|s" 0123456789012345678901234567890123456789..."'; do
        IFS='|' read -r dis_w dis_a dis_b <<< "$dis_w"
        dis_out=$(run_forth "$dis_pre
: greet $dis_w $dis_a ;
dis greet" | sed '/^> /d')
        hw_check "dis shows the text of a string: $dis_w $dis_a"  "$dis_out"  "\\ $dis_b"
    done
    assert_contains "dis names an xt literal" \
        "$(printf "%s\n: runner ['] dup execute ;\ndis runner" "$dis_pre")"  "xt: dup"
    # An address compiled in place has the word's name looked up for it. The
    # calls these replace were named too, so this holds in both modes.
    dis_kinds="$dis_pre
42 constant kk variable vv 5 value uu defer dd : mk create , does> [ ] @ ; 6 mk ww
: mki create , does> @ ; 6 mki wi : arr create cells allot does> swap cells + ; 3 arr wj"
    dis_in() { run_forth "$dis_kinds
: t $1 ;
dis t" | sed '/^> /d'; }
    for dis_w in vv uu dd ww; do
        hw_check "dis names $dis_w where it is compiled"  "$(dis_in $dis_w)"  "\\ $dis_w"
    done
    # With the switch off, ARM64 builds the cell `to` writes in two instructions, and
    # that has no name (docs/Disassembler.md), so those two turn it on.
    dis_on='[ true (optimize) ! ]'
    for dis_w in 'vv @' '5 vv !' 'vv +!' 'vv c@' '1 vv c!' 'vv +' \
                 "$dis_on 3 to uu" "$dis_on to uu" 'uu 1+'; do
        dis_n=vv; [[ $dis_w == *uu* ]] && dis_n=uu
        hw_check "dis names what an instruction works on: ${dis_w#"$dis_on "}"  "$(dis_in "$dis_w")"  "\\ $dis_n"
    done
    # Each once. On ARM64 the address of a cell is in two instructions, and the first
    # holds only that of its page, which can lie in the body of some other word.
    if [ "$OPT_MODE" = "off" ]; then dis_exp='\ vv \ @ \ uu \ dd \ ww \ big'
    else dis_exp='\ vv \ uu \ dd \ ww \ does> of mk \ big + 4096'; fi
    hw_check "dis names an address once, and not its page" \
        "$(run_forth "$dis_pre
create big 9000 allot  variable vv 5 value uu defer dd : mk create , does> [ ] @ ; 6 mk ww
: t vv @ uu dd ww big $([ "$OPT_MODE" = "off" ] || echo '4096 + ') ;
dis t" | sed '/^> /d' | grep -o '[\] .*' | tr '\n' ' ')"  "$dis_exp "
    dis_buf="create buf 40 allot create nx 1 , : t"
    if [ "$OPT_MODE" = "off" ]; then dis_exp='\ buf'; else dis_exp='\ buf + 16'; fi
    hw_check "dis names a place inside a buffer" \
        "$(run_forth "$dis_pre
$dis_buf buf 16 + c@ ;
dis t" | sed '/^> /d')"  "$dis_exp"
    hw_check "dis: past the end of a buffer is not in it" \
        "$(run_forth "$dis_pre
$dis_buf buf 40 + ;
dis t" | sed '/^> /d' | grep -c 'buf + ')"  "0"
    # A header is not where a body ends: the words in between have no data.
    if [ "$OPT_MODE" = "off" ]; then dis_exp='\ buf'; else dis_exp='\ buf + 39'; fi
    for dis_w in 'variable' '5 constant' '5 value' 'defer' 'create'; do
        dis_buf2="create buf 40 allot : sq dup * ; $dis_w nx :noname 5 ; drop : t"
        hw_check "dis: the last byte of a buffer, a colon word, and then: $dis_w" \
            "$(run_forth "$dis_pre
$dis_buf2 buf 39 + c@ ;
dis t" | sed '/^> /d')"  "$dis_exp"
        hw_check "dis: ...and the next one is not in the buffer" \
            "$(run_forth "$dis_pre
$dis_buf2 buf 40 + ;
dis t" | sed '/^> /d' | grep -c 'buf + ')"  "0"
    done
    dis_calls=$(dis_in "kk vv uu ww" | grep -cE "(call|bl)[[:space:]].*[\\] (kk|vv|uu|ww)")
    dis_num=$(dis_in kk | grep -c "0x2a")
    if [ "$OPT_MODE" = "off" ]; then dis_exp="4 0"; else dis_exp="0 1"; fi
    hw_check "dis: calls to a data word's stub, and a constant's number"  "$dis_calls $dis_num"  "$dis_exp"
    [ "$OPT_MODE" = "off" ] || hw_check "dis names the code after does>"  "$(dis_in ww)"  '\ does> of mk'
    [ "$OPT_MODE" = "off" ] || hw_check "dis names a does> child that is compiled in place, and not what it is of" \
        "$(dis_in "wi 1 wj @" | grep -o '[\] .*' | tr '\n' ' ')"  '\ wi \ wj + 8 '
    hw_check "dis leaves small numbers and branches unnamed" \
        "$(dis_in "if 5 else 8 then" | grep -c '[\] ')"  "0"
    hw_check "dis names what postpone holds" \
        "$(dis_in "postpone vv 5 drop")"  '\ nt: vv'
    hw_check "dis names what a last postpone holds" \
        "$(dis_in "postpone vv 5 0= drop" | grep -c '[\] nt: vv') $(dis_in "postpone vv" | grep -c '[\] nt: vv') $(dis_in "{: a b :} postpone vv" | grep -c '[\] nt: vv')"  "1 1 1"
    hw_check "dis reads a word of every kind to its end" \
        "$(run_forth "$dis_kinds
: t kk vv uu dd ww s\" xyz\" type 5 ;
dis t" | sed '/^> /d' | grep -E 'bytes at|s" xyz|ret' | wc -l)"  "3"
    assert_error  "dis unknown word" \
        "$(printf '%s\ndis nosuchword' "$dis_pre")"  "? nosuchword"
    assert_contains "dis without a name" \
        "$(printf '%s\ndis' "$dis_pre")"  "usage: dis <word>"
    # the temp file (dictionary path) must not survive the command; a private
    # TMPDIR keeps this assertion blind to other sessions' files in /tmp
    dis_tmp="$(mktemp -d)"
    printf '%s\n: sq dup * ;\ndis sq\n' "$dis_pre" \
        | TMPDIR="$dis_tmp" BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH >/dev/null 2>&1
    if [ -n "$(ls -A "$dis_tmp" 2>/dev/null)" ]; then
        printf "  ${RED}FAIL${NC}  dis cleans up its temp file\n    Left: %s\n" \
            "$(ls "$dis_tmp")"; ((failed++))
    else
        printf "  ${GREEN}PASS${NC}  dis cleans up its temp file\n"; ((passed++))
    fi
    rm -rf "$dis_tmp"
    # an overlong TMPDIR (path won't fit dis's buffers) must fail with a
    # message and leave no file behind — the child shell removes its own
    # mktemp file, so no leak even though Forth never saw the full path
    dis_deep="$(mktemp -d)"; dis_c="$(printf 'x%.0s' {1..150})"
    mkdir -p "$dis_deep/$dis_c/$dis_c"
    dis_lo=$(printf '%s\n: sq dup * ;\ndis sq\n' "$dis_pre" \
        | TMPDIR="$dis_deep/$dis_c/$dis_c" BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
    if printf '%s' "$dis_lo" | grep -q "cannot create a temp file" \
       && [ -z "$(find "$dis_deep" -type f 2>/dev/null)" ]; then
        printf "  ${GREEN}PASS${NC}  dis overlong TMPDIR: clean failure, no leak\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  dis overlong TMPDIR\n    Got: %q\n" "$dis_lo"; ((failed++))
    fi
    rm -rf "$dis_deep"
fi

# =========================================================================
section "TIME (benchmarking at the prompt)"
# =========================================================================
# Elapsed time is not reproducible, so the assertions pin the format and the
# stack contract, never an exact duration: "0.00" matches 0.000-0.009 s, so a
# few ms of scheduler jitter can't make the fast case flaky, and the 100 ms
# sleep would need a 100 ms overshoot to stop reading as "0.1".

assert_contains "time prints S.mmm s" \
    ": q ;
time q"                                                  "0.00"
assert_contains "time reports a real duration" \
    ": nap 100 ms ;
time nap"                                                "0.1"
assert_result "time leaves the word's results on the stack" \
    ": q 42 ;
time q ."                                                "42"
assert_result "time passes arguments through" \
    ": sink drop 7 ;
5 time sink ."                                           "7"
assert_contains "time works on a primitive" "1 time 1+ ."   "2"
# a duration is always decimal: .r and u.0r follow BASE, so in hex the 100 ms
# sleep would misprint as 0.064 s. BASE itself must survive unchanged.
assert_contains "time prints decimal whatever BASE is" \
    ": nap 100 ms ;
hex
time nap"                                                "0.1"
assert_contains "time leaves BASE alone" \
    ": q ;
hex
time q
ff ."                                                    "FF"
assert_error  "time unknown word" "time nosuchword"       "time: nosuchword not found"
assert_contains "time without a name" "time"                "time: needs a word name"

# =========================================================================
section "UNCLOSED DEFINITION AT END OF FILE"
# =========================================================================
# A loaded file may legitimately leave items on the data stack. `included`
# used to hold ( c-addr u ) there ACROSS the load, so the file's values landed
# on top of the path and (inc-mark) then read the file's numbers as an address
# and a length. `1 2 3` in a file was enough to SEGFAULT the session. Assert on
# exit status, not output: the failure was a crash, and the REPL echoes input.
inc_dir="$(mktemp -d)"
printf '1 2 3\n'                      > "$inc_dir/leaves.fs"
printf '7 8\n'                        > "$inc_dir/inner.fs"
printf 'include %s/inner.fs\n9\n' "$inc_dir" > "$inc_dir/outer.fs"

printf 'include %s/leaves.fs\ndepth .\nbye\n' "$inc_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH >/dev/null 2>&1
if [ $? -eq 0 ]; then
    printf "  ${GREEN}PASS${NC}  include of a file that leaves stack items does not crash\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  include leaving stack items crashed (exit $?)\n"; ((failed++))
fi
# ...and the file's values survive, in order, which is what the standard wants.
inc_out=$(printf 'include %s/outer.fs\n.s\nbye\n' "$inc_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
if printf '%s' "$inc_out" | grep -q '<3> 7 8 9'; then
    printf "  ${GREEN}PASS${NC}  a nested include keeps every file's stack items in order\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  nested include stack items\n    Got: %q\n" "$inc_out"; ((failed++))
fi

# An include mid-definition is refused ONCE, cleanly: a definition's code is
# compiled straight into the dictionary at HERE, so a loaded file would
# interleave its headers with that code. The open definition survives, so `]`
# and `;` still finish it. build_header keeps its own guard as the backstop.
printf ': keeper 7 ;\n' > "$inc_dir/lib1.fs"
hdr_out=$(printf ': foo [ include %s/lib1.fs ] 42 ;\nfoo .\ndepth .\nbye\n' "$inc_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $FORTH 2>&1)
if printf '%s' "$hdr_out" | grep -q 'a definition is still open' \
   && printf '%s' "$hdr_out" | grep -q '42' \
   && ! printf '%s' "$hdr_out" | grep -q '? foo'; then
    printf "  ${GREEN}PASS${NC}  include mid-definition is refused once; the definition survives\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  definition-open guard\n    Got: %q\n" "$hdr_out"; ((failed++))
fi
rm -rf "$inc_dir"

# A file that stops mid-definition — a missing ';', nearly always — used to
# load "successfully" and leave the caller compiling: every line typed after
# it was swallowed into the unterminated word, `bye` included, so the session
# could only be escaped with Ctrl-D. It is now a load error, recovered exactly
# the way a line error inside a definition already was.
unc_dir="$(mktemp -d)"
printf ': good 1 ;\n: bad 2 3 +\n' > "$unc_dir/unc.fs"
printf ': ok1 1 ;\n]\n'            > "$unc_dir/brk.fs"
printf ': ok1 1 ;\n-1 state !\n'   > "$unc_dir/st.fs"
printf ': fine 4 ;\n'              > "$unc_dir/fine.fs"
printf '\\ defines nothing\n1 drop\n' > "$unc_dir/nodef.fs"
printf ': good 1 ;\n: bad\n  2 3 +\n'  > "$unc_dir/multi.fs"
printf 'include %s/unc.fs\n: outer 5 ;\n' "$unc_dir" > "$unc_dir/nest.fs"

# The report names the unfinished word — in a long file that is the question
# you actually have. (A line number would point one line past the end.)
unc_out=$(printf 'bye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" \
    timeout 5 $sv_forth "$unc_dir/unc.fs" 2>&1)
if [[ "$unc_out" == *"definition not closed: bad (missing ;)"* ]]; then
    printf "  ${GREEN}PASS${NC}  unclosed definition is reported, and names the word\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unclosed definition report\n    Got: %q\n" "$unc_out"; ((failed++))
fi
# Interactive: the session is usable — STATE back to interpret, definitions
# completed before the bad one intact, the partial one discarded.
unr_out=$(printf 'state @ .\ngood .\nbad .\nbye\n' | BASICFORTH_SESSION=1 \
    BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$unc_dir/unc.fs" 2>&1)
if [[ "$unr_out" == *"0  ok"* && "$unr_out" == *"1  ok"* && "$unr_out" == *"? bad"* \
      && "$unr_out" == *"Goodbye"* ]]; then
    printf "  ${GREEN}PASS${NC}  unclosed definition recovers: interpret mode, partial word gone\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unclosed definition recovery\n    Got: %q\n" "$unr_out"; ((failed++))
fi
# A script (not a terminal, session off) exits non-zero, like any load error.
printf '' | BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$unc_dir/unc.fs" >/dev/null 2>&1
if [ $? -ne 0 ]; then
    printf "  ${GREEN}PASS${NC}  unclosed definition exits non-zero as a script\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unclosed definition should exit non-zero\n"; ((failed++))
fi
# Same from an interactive include, and the session stays usable afterwards.
uni_out=$(printf 'include %s/unc.fs\nstate @ .\ngood .\nbye\n' "$unc_dir" \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1)
if [[ "$uni_out" == *"definition not closed"* && "$uni_out" == *"0  ok"* \
      && "$uni_out" == *"1  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  include of an unclosed file reports and stays usable\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  include of an unclosed file\n    Got: %q\n" "$uni_out"; ((failed++))
fi
# A file that merely leaves STATE set has no definition to name and nothing to
# roll back — it must still report, and must not restore the dictionary from a
# stale colon_dsp/dict_anchor. A stray `]` was the usual way to get there until
# `]` began refusing with no definition open (2026-12-14); storing to STATE is
# what is left, and the stray `]` is now reported on its own line instead.
unb_out=$(printf 'state @ .\nok1 .\nbye\n' | BASICFORTH_SESSION=1 \
    BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$unc_dir/st.fs" 2>&1)
if [[ "$unb_out" == *"definition not closed (missing ;)"* && "$unb_out" == *"0  ok"* \
      && "$unb_out" == *"1  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  a file that leaves STATE set reports, with no name and no rollback\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a file that leaves STATE set\n    Got: %q\n" "$unb_out"; ((failed++))
fi
unb_out=$(printf 'state @ .\nok1 .\nbye\n' | BASICFORTH_SESSION=1 \
    BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$unc_dir/brk.fs" 2>&1)
if [[ "$unb_out" == *"brk.fs:2: no definition is open: ]"* && "$unb_out" != *"definition not closed"* \
      && "$unb_out" == *"0  ok"* && "$unb_out" == *"1  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  a stray ] in a script is reported on its line, and what came before it stays\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  stray ] in a script\n    Got: %q\n" "$unb_out"; ((failed++))
fi
# Nested: the inner file reports, and the outer load STOPS — since 2026-08-16,
# when INCLUDED began propagating. It used to carry on, which meant a file whose
# dependency failed to load kept compiling against words that were never
# defined, turning one reported error into a cascade of unreported ones.
# `outer` is defined AFTER the failing include and must therefore be missing;
# `good` was defined by the inner file BEFORE its error and must survive, which
# is what distinguishes "the load stopped" from "the load was rolled back".
unn_out=$(printf 'outer .\ngood .\nbye\n' | BASICFORTH_SESSION=1 \
    BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$unc_dir/nest.fs" 2>&1)
if [[ "$unn_out" == *"definition not closed"* && "$unn_out" == *"? outer"* \
      && "$unn_out" == *"1  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  unclosed nested include reports; the outer load stops\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  unclosed nested include\n    Got: %q\n" "$unn_out"; ((failed++))
fi
# A load can BEGIN inside an open definition (`: foo [ include lib.fs ] ;`).
# That definition belongs to the caller, not to the file, so the file must not
# be blamed for it — and must certainly not roll it back, which would destroy
# work in progress. Checked with a file that defines nothing, so the only
# thing open at its EOF is the caller's.
unp_out=$(printf ': pfoo [ include %s/nodef.fs ] 42 ;\nbye\n' "$unc_dir" \
    | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth 2>&1)
if [[ "$unp_out" != *"not closed"* && "$unp_out" != *"underflow"* ]]; then
    printf "  ${GREEN}PASS${NC}  a load inside an open definition is not blamed for it\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  inherited-definition false positive\n    Got: %q\n" "$unp_out"; ((failed++))
fi
# A definition spanning LINES leaves a half-built header that the recovery
# snapshot points AT rather than before, so the rollback alone preserves its
# HIDDEN bit — and every "is a definition open?" test then answers yes for the
# rest of the session (ok suppression stuck, Ctrl-D silently dead). The `ok`
# after recovery is the observable proof the header was dropped.
unm_out=$(printf 'state @ .\ngood .\nbye\n' | BASICFORTH_SESSION=1 \
    BASICFORTH_PATH="$FORTH_LIB" timeout 5 $sv_forth "$unc_dir/multi.fs" 2>&1)
if [[ "$unm_out" == *"definition not closed: bad"* && "$unm_out" == *"0  ok"* \
      && "$unm_out" == *"1  ok"* ]]; then
    printf "  ${GREEN}PASS${NC}  a multi-line unclosed definition drops its partial header\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  multi-line unclosed partial header\n    Got: %q\n" "$unm_out"; ((failed++))
fi
# ...and dropping that header must not reach an INHERITED one. dict_anchor
# can BE the caller's still-open definition, since the included file's own `:`
# is what recorded it — unlinking that deletes work in progress and leaves `;`
# with a broken chain (it segfaulted). The file is included twice on purpose:
# the second load adds no require sentinel, so LATEST is not shifted and
# dict_anchor lands squarely on the caller's open definition.
# REWRITTEN 2026-08-16, and honestly labeled: the version before this one used
# `include` for both loads, and `include` is the FORTH wrapper, which refuses
# outright when a definition is open ("load it before, or after, the
# definition"). The asm forth_included was therefore never reached from inside
# `[ ]`, and this assertion had been passing without exercising its subject
# since that guard landed. Propagation made it fail, which is the only reason
# anyone looked.
# (included?) goes straight to the asm entry with no such guard, so the load
# does now happen with the caller's definition open, and the inherited-header
# comparison is on the live path.
# STILL NOT FULLY NON-VACUOUS, measured: deleting the incl_entry_latest guard
# before drop_partial_header changes nothing here, because the equality check at
# the top of .Lincl_err_tail short-circuits first -- and it always can, since
# build_header refuses the inner file's own `:` while a definition is open, so
# LATEST cannot diverge by that route. Whether that inner guard is now dead code
# is filed in TODO.md; what this test does cover is that a load inside an open
# definition neither crashes nor eats the caller's work.
unh_dir="$(mktemp -d)"
printf ': cbad 1\n' > "$unh_dir/inner.fs"
printf 's" %s/inner.fs" (included?) drop\n: keeper 7 ;\n: foo [ s" %s/inner.fs" (included?) drop ] 42 ;\n' \
    "$unh_dir" "$unh_dir" > "$unh_dir/outer.fs"
unh_out=$(printf 'keeper .\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" \
    timeout 5 $sv_forth "$unh_dir/outer.fs" 2>&1)
rm -rf "$unh_dir"
if [[ "$unh_out" == *"7"* && "$unh_out" == *"Goodbye"* && "$unh_out" != *"dumped core"* ]]; then
    printf "  ${GREEN}PASS${NC}  dropping a partial header never unlinks an inherited one\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  inherited header unlinked\n    Got: %q\n" "$unh_out"; ((failed++))
fi
# False-positive guard: a well-formed file says nothing and returns success.
unf_out=$(printf 'fine .\nbye\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" \
    timeout 5 $sv_forth "$unc_dir/fine.fs" 2>&1)
if [[ "$unf_out" == *"4  ok"* && "$unf_out" != *"not closed"* ]]; then
    printf "  ${GREEN}PASS${NC}  a well-formed file loads silently\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  well-formed file false positive\n    Got: %q\n" "$unf_out"; ((failed++))
fi
rm -rf "$unc_dir"

# =========================================================================
section "THREADS (OS threads via pthreads)"
# =========================================================================
# require threads.fs is opt-in, so none of this runs at startup. A worker gets
# its own data and return stacks from the trampoline; BASE, depth and the CATCH
# chain are per-thread (TLS). See docs/Threading.md.
thr_run() {
    printf '%s\n' "$1" | BASICFORTH_PATH="$FORTH_LIB" timeout 30 $FORTH 2>&1
}
thr_check() {
    local name="$1" input="$2" expected="$3" out
    out=$(thr_run "$input")
    if [[ "$out" == *"$expected"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Want: %q\n    Got:  %q\n" "$name" "$expected" "$out"; ((failed++))
    fi
}

thr_check "a worker runs a Forth word to completion" \
'require threads.fs
variable c
: work  1000 0 do 1 c +! loop ;
: go    ['"'"'] work thread drop join 2drop  c @ . ;
go' \
"1000"

# The anti-regression for the bug that motivated the trampoline: handing an xt
# straight to pthread_create leaves DSP holding glibc startup garbage, and the
# worker silently writes Forth cells to random memory. depth reported
# -17590946912746. A correct trampoline gives the worker its own stack, so an
# empty worker stack reads exactly 0.
thr_check "a worker's data stack is its own (depth reads 0, not garbage)" \
'require threads.fs
variable d
: probe  depth d ! ;
: go     ['"'"'] probe thread drop join 2drop  d @ . ;
go' \
"0"

thr_check "code compiled before sees a value a worker sets, and the reverse" \
'require threads.fs
5 value u  variable got
: shown  u 100 + . ;
: work   u got !  7 to u ;
: go     6 to u  ['"'"'] work thread drop join 2drop  got @ 100 + . shown ;
go' \
"106 107"

thr_check "BASE is per-thread: a worker going hex leaves the REPL decimal" \
'require threads.fs
: w   hex ;
: go  ['"'"'] w thread drop join 2drop  base @ . ;
go' \
"10"

thr_check "an uncaught THROW in a worker surfaces as the join result" \
'require threads.fs
: boom  42 throw ;
: go    ['"'"'] boom thread drop join drop . ;
go' \
"42"

thr_check "CATCH works inside a worker" \
'require threads.fs
variable got
: boom     42 throw ;
: catcher  ['"'"'] boom catch got ! ;
: go       ['"'"'] catcher thread drop join drop .  got @ . ;
go' \
"0 42"

# The one Codex caught: per-thread `handler` is necessary but not sufficient.
# A CATCH frame also snapshots ten shared globals (input source + file-error
# context) that THROW writes back. Without the is_repl gate, a worker throwing
# while the REPL parses restores its stale snapshot over the REPL's input
# source and the REPL re-parses fragments of its own line -- verified by
# disabling the gate, which turns the line below into garbage.
thr_check "a worker throwing cannot corrupt the REPL's input source" \
'require threads.fs
variable t
: boom    42 throw ;
: hammer  20000 0 do ['"'"'] boom catch drop loop ;
: churn   0 400 0 do s" 1 2 + " evaluate + loop ;
: go      ['"'"'] hammer thread drop t !  churn .  t @ join drop . ;
go' \
"1200 0"

# The trampoline is a C function to glibc's start_thread, so it owes the ABI
# every callee-saved register (RBX/RBP/R12-R15; X19-X28 on ARM64) -- it clobbers
# DSP, HERE and LATEST itself, and glibc's thread teardown runs after it
# returns. Many create/join cycles exercise that teardown path repeatedly.
thr_check "many create/join cycles leave the engine intact" \
'require threads.fs
variable c
: work   100 0 do 1 c +! loop ;
: churn  100 0 do ['"'"'] work thread drop join 2drop loop ;
: go     churn  c @ .  6 7 * .  depth . ;
go' \
"10000 42 0"

# A failed pthread_join must NOT free the block: the worker may still be running
# and its stacks live inside it, so freeing there unmaps memory a live thread is
# executing on. Forced deterministically -- a worker joining ITSELF gets EDEADLK
# (35), which lands in the STATUS half of join's result. With the old
# free-on-failure path this segfaults with a core dump. The rightful owner
# must still be able to join afterwards, so the handle stays registered.
thr_check "a failed join does not free a live worker's stacks" \
'require threads.fs
variable h  variable r
: self-join  begin h @ until  h @ join r ! drop ;
: go   ['"'"'] self-join thread drop h !
       h @ join drop .  r @ .  6 7 * . ;
go' \
"0 35 42"

# The registry turns a second join from a use-after-free into an honest error.
thr_check "joining a spent handle reports instead of crashing" \
'require threads.fs
variable t
: work  1 drop ;
: go    ['"'"'] work thread drop t !
        t @ join 2drop
        t @ join swap drop . ;   \ status of the second join
go' \
"-60"

# The reason join returns two values. A worker throwing 35 and a join failing
# with EDEADLK 35 are different events; one ior could not tell them apart.
thr_check "a worker throwing 35 is distinguishable from EDEADLK 35" \
'require threads.fs
: t35   35 throw ;
: go    ['"'"'] t35 thread drop join . . ;   \ result then status
go' \
"0 35"

# threads lists live handles and drops them as they are joined.
thr_check "threads lists a live worker and forgets it once joined" \
'require threads.fs
variable t
: work  1 drop ;
: go    threads
        ['"'"'] work thread drop t !
        t @ join 2drop  threads ;
go' \
"(no threads)"

# The trampoline publishes ctx.state with store-RELEASE and threads reads it
# with (acq@) -- an acquire load. Both halves are needed: with plain loads on
# the reader, ARM64 may hoist the result load above the state load and report
# the initial 0 for a worker that actually threw. This polls state then reads
# result, which is precisely that pattern.
thr_check "a finished worker lists its real result, not a stale one" \
'require threads.fs
variable t
: t42   42 throw ;
: wait  begin t @ (t>ctx) (t-state) (acq@) (finished) = until ;
: go    ['"'"'] t42 thread drop t !  wait  threads  t @ join . . ;
go' \
"finished  42"

# A worker's stacks are fenced with PROT_NONE pages below the data stack,
# between the two stacks, and above the return stack. Without them the two
# stacks are neighbors: a return stack that overflows walks into the data
# stack, and a data stack popped past empty reads the return stack -- wrong
# answers with no crash. Popping an empty stack and touching it ends the thread.
# Unfenced, the line below prints 0 0.
thr_check "a worker stack overrun faults instead of corrupting its neighbor" \
'require threads.fs
: under  drop dup ;
: go     ['"'"'] under thread drop join . . ;
go' \
"stack underflow
0 -4"

thr_check "two workers run concurrently and both complete" \
'require threads.fs
variable a  variable b  variable t1  variable t2
: w1  5000 0 do 1 a +! loop ;
: w2  5000 0 do 1 b +! loop ;
: go  ['"'"'] w1 thread drop t1 !  ['"'"'] w2 thread drop t2 !
      t1 @ join 2drop  t2 @ join 2drop  a @ .  b @ . ;
go' \
"5000 5000"

# =========================================================================
section "LOCALS (stage 1: the runtime frame and its unwind contract)"
# =========================================================================
# No syntax yet -- `{: ... :}` is stage 2. These drive the frame primitives
# directly, which is the only way to test the part that actually goes wrong.
#
# A separate locals stack is NOT unwound by anything that unwinds the return
# stack, so every reset path has to release it by hand, and a missed one leaks
# silently: nothing fails until the locals stack overflows, much later, in
# unrelated code. So the assertion throughout is not "does it work" but "did
# LP go back", which is a different question and the only one that fails when
# a path is missed.

# assert_result, not assert_contains, wherever the expected text also occurs in
# the input: run_forth captures the ECHOED line too, so `assert_contains` would
# match the input and pass against a completely broken engine. That is not
# hypothetical here -- the first draft of the assignability test below stored
# with NO frame open, faulted into the guard page, and passed anyway on the
# echoed "9".
assert_result "frame: first declared is local 0" \
              "3 4 5 3 (lframe) 0 (local@) . 1 (local@) . 2 (local@) ."   "3 4 5"
assert_contains "frame: consumes its arguments"    "1 2 3 3 (lframe) depth ."       "0"
assert_contains "frame: costs exactly n cells"     "1 2 3 3 (lframe) (lp0@) (lp@) - ." "24"
assert_contains "frame: teardown restores LP"      "1 2 3 3 (lframe) 3 (lunframe) (lp@) (lp0@) = ." "-1"
assert_contains "frame: a zero-cell frame is a no-op, not a fault" \
              "0 (lframe) (lp@) (lp0@) = ."                              "-1"
assert_result "frame: locals are assignable"     "1 1 (lframe) 42 0 (local!) 0 (local@) . 1 (lunframe)" "42"
assert_contains "locals stack is untouched at rest" "(lp@) (lp0@) = ."      "-1"
# Writing outside the frame hits the guard page rather than scribbling on the
# caller's locals -- the fence is what makes a stage-2 off-by-one findable.
assert_contains "a store past the frame hits the guard page" \
              "1 1 (lframe) 42 4 (local!)"                               "locals stack underflow"

# --- the eight reset paths, one assertion each ---------------------------
# Each opens a frame and leaves it open, then takes the path. The frame is
# opened and abandoned within ONE line, because LP is restored to the line's
# ENTRY value -- at the outermost level that is lp0, but saying "one line"
# keeps the test honest about which invariant it is checking.
assert_contains "unwind: caught throw"   ": t 1 1 (lframe) 99 throw ;
' t catch . (lp@) (lp0@) = ."                                            "99 -1"
assert_contains "unwind: uncaught throw" ": t 1 1 (lframe) 99 throw ;
t
(lp@) (lp0@) = ."                                                        "-1"
assert_contains "unwind: QUIT"           ": t 1 1 (lframe) quit ;
t
(lp@) (lp0@) = ."                                                        "-1"
assert_contains "unwind: aborted definition" ': bad [ 1 1 (lframe) ] nosuchword ;
(lp@) (lp0@) = .'                                                        "-1"
assert_contains "unwind: data-stack underflow (guard page)" "1 1 (lframe) drop
(lp@) (lp0@) = ."                                                        "-1"
assert_contains "unwind: data-stack overflow (guard page)" ": t 1 1 (lframe) begin 1 again ;
t
(lp@) (lp0@) = ."                                                        "-1"
assert_contains "unwind: data space full" ": t 1 1 (lframe) begin 1 , again ;
here 10000 + (regions) 40 + !
t
(lp@) (lp0@) = ."                                                        "-1"

# --- nesting: the case a blanket "reset to lp0" gets WRONG ----------------
# interpret_line nests. A word holding a frame can trigger a nested one, and an
# error inside it unwinds only the INNER level -- the caller is still running
# and its frame is still live. Resetting to lp0 there would hand the caller
# freed slots. Both error exits are covered because they are separate code
# paths reached by different errors: an undefined word takes .Lil_err_return, a
# control-flow abort takes .Lcf_longjmp.
#
# These used to drive the nested level with EVALUATE. They cannot any more:
# EVALUATE now THROWS on error, so the caller does not survive to be asked, and
# the abort is the whole point of that change. The natural-looking repair --
# wrapping the EVALUATE in CATCH so the caller continues -- was MEASURED
# VACUOUS: THROW restores LP from CATCH's own frame, so the probe reads 4242
# even with the interpret_line epilogue deliberately broken. It tests THROW,
# not the epilogue it is named for.
#
# (included?) is the remaining caller that takes an error status as a VALUE and
# carries on -- deliberately, since main.s and Forth code both need it that way
# -- so it still reaches the epilogue with a live caller frame behind it.
# Verified non-vacuous the hard way, against a build with each exit patched to
# reset lp0: both then report "locals stack underflow", local 0 having landed
# in the guard page.
# A distinctive value, and assert_result so the echo cannot supply it: the
# local must read back as 4242, not merely as "something". Expecting "1" here
# would have matched the "-1" from the LP check on the next line.
lpn_dir="$(mktemp -d)"
printf 'nosuchword\n'  > "$lpn_dir/badline.fs"
printf ': q then ;\n'  > "$lpn_dir/badcf.fs"
assert_result "nesting: a line error inside a load keeps the caller's frame" \
              ": o 4242 1 (lframe) s\" $lpn_dir/badline.fs\" (included?) drop 0 (local@) . 1 (lunframe) ;
o
(lp@) (lp0@) = ."                                                        "4242"
assert_result "nesting: control-flow abort inside a load keeps it too" \
              ": o 4242 1 (lframe) s\" $lpn_dir/badcf.fs\" (included?) drop 0 (local@) . 1 (lunframe) ;
o
(lp@) (lp0@) = ."                                                        "4242"
rm -rf "$lpn_dir"
# The CATCH path is worth its own check even though it cannot cover the
# epilogue: THROW must restore LP to the frame CATCH recorded, or a caught
# EVALUATE error leaves the catching word running on a frame that moved.
assert_result "a caught evaluate error leaves the catching word's frame intact" \
              ": inner s\" nosuchword\" evaluate ;
: o 4242 1 (lframe) ' inner catch drop 0 (local@) . 1 (lunframe) ;
o
(lp@) (lp0@) = ."                                                        "4242"

# --- per-thread ----------------------------------------------------------
# A worker gets its own locals stack from its own allocation, so LP is per
# thread like BASE and the CATCH chain. Neither a worker that uses locals
# normally nor one that throws mid-frame may disturb the REPL's LP.
thr_check "a worker's locals stack is its own" \
'require threads.fs
: w  7 1 (lframe) 0 (local@) drop 1 (lunframe) ;
: go ['"'"'] w thread drop join 2drop  (lp@) (lp0@) = . ;
go' \
"-1"
thr_check "a worker throwing mid-frame leaves the REPL's LP alone" \
'require threads.fs
: wt 1 1 (lframe) 77 throw ;
: go ['"'"'] wt thread drop join drop .  (lp@) (lp0@) = . ;
go' \
"77 -1"

# =========================================================================
section "LOCALS (stage 2: {: ... :} and open-coded references)"
# =========================================================================

assert_result "locals: named in stack order"  ": t {: a b :} a . b . ; 1 2 t"   "1 2"
assert_result "locals: read more than once"   ": u {: x :} x x + ; 21 u ."      "42"
assert_result "locals: three arguments"       ": c {: n lo hi :} n lo < if lo exit then n hi > if hi exit then n ;
5 0 10 c . 99 0 10 c . -3 0 10 c ."                                            "5 10 0"
assert_result "locals: nested calls each get their own frame" \
              ": n1 {: a :} a 2 * ;
: n2 {: b :} b n1 b + ;
10 n2 ."                                                                       "30"
# Shadowing is the point, and it reaches VERBS: `i` is the natural name for a
# counter AND the loop index. Not a bug -- but the reason a warning is next.
assert_result "locals: a local shadows the DO index" ": sh {: i :} 3 0 do i . loop ; 7 sh"  "7 7 7"

# --- the frame must balance, whichever way the word is left ---------------
assert_contains "locals: LP balances after a normal return" ": u {: x :} x ; 1 u drop (lp@) (lp0@) = ."  "-1"
assert_contains "locals: LP balances after an early exit" \
              ": e {: a :} a 5 > if a exit then 0 ; 9 e drop 1 e drop (lp@) (lp0@) = ."  "-1"
assert_contains "locals: LP balances after exit from a DO loop" \
              ": d {: n :} 10 0 do i n = if unloop n exit then loop 0 ;
3 d drop 50 d drop 3 d drop (lp@) (lp0@) = ."                                  "-1"

# --- three ways a frame could be built without being released ------------
# All found after stage 2 first "worked": each leaked exactly 8 bytes of LP per
# call, silently, until the locals stack walked into its guard page. The frame
# is built where `{:` appears but released ONCE at `;`, so anything that makes
# the build conditional -- or repeats it -- unbalances the pair. Refusing at
# compile time is the fix; a runtime check would cost every call.
assert_error "locals: refused inside IF"    ": t 0 if {: a :} then ;"     "needs an empty compile-time stack"
assert_error "locals: refused inside BEGIN" ": v begin {: a :} again ;"   "needs an empty compile-time stack"
assert_error "locals: refused inside DO"    ": w 3 0 do {: a :} loop ;"   "needs an empty compile-time stack"
assert_error "locals: refused inside CASE"   ": u case 1 of {: a :} endof endcase ;" "needs an empty compile-time stack"
# No control structure at all -- the guard tests the compile-time STACK, and a
# value left by [ ] is indistinguishable from a control-flow marker. Asserted
# so the message can never again describe a narrower guard than the real one.
assert_error "locals: refused after [ ] leaves a value" ": v [ 5 ] {: a :} ;"  "leave nothing behind"
assert_error "locals: refused twice over"   ": two {: a :} {: b :} ;"     "already declared"
# The PERMITTED side of the same boundary, which had no test until the rule in
# the docs was found to be stricter than the rule in the code. A closed
# structure before `{:` is fine -- the build is still unconditional and still
# happens once -- and only a test on this side stops the wording drifting again.
assert_result "locals: allowed after a CLOSED if" \
              ": t 1 if 2 . then {: a :} a . ; 7 t"                            "2 7"
assert_result "locals: allowed after a CLOSED do loop" \
              ": u 3 0 do i . loop {: a :} a . ; 9 u"                          "0 1 2 9"
assert_contains "locals: LP balances after a closed structure" \
              ": t 1 if 2 . then {: a :} a . ; 7 t 7 t (lp@) (lp0@) = ."       "-1"
# ...and the session still compiles afterwards, which is not implied by the
# message: the definition-open guard printed correctly while wedging LATEST.
assert_result "locals: a refusal leaves the session usable" \
              ": t 0 if {: a :} then ;
: fine {: z :} z 3 * ;
4 fine ."                                                                      "12"
assert_contains "locals: a refusal leaves LP where it found it" \
              ": t 0 if {: a :} then ;
(lp@) (lp0@) = ."                                                              "-1"

# --- does> cannot see them -----------------------------------------------
# The created word runs long after the defining word returned and its frame was
# popped. This did not crash -- it returned a WRONG NUMBER from a dead slot,
# which is why it is refused rather than documented.
assert_error "locals: does> refuses them" ": mk {: v :} create v , does> @ v + ;"  "does> cannot see"
assert_result "locals: does> still works without them" \
              ": mk create , does> @ 2 * ;
5 mk ten
ten ."                                                                         "10"

# --- and a definition WITHOUT locals is untouched -------------------------
# "Pay only if you use it" is the design claim; this is the cheapest check of
# it that does not depend on a disassembler being installed.
assert_result "locals: an ordinary definition is unaffected" ": sq dup * ; 7 sq ."  "49"

# --- stage 3: assignment ---------------------------------------------------
assert_result "locals: to writes a local"      ": t {: a :} 5 to a a . ; 9 t"   "5"
assert_result "locals: to accumulates in a loop" \
              ": s2 {: n acc :} n 0 do acc i + to acc loop acc ;
5 0 s2 . 10 0 s2 ."                                                            "10 45"
# The case that decides whether `to` follows the same resolution order as a
# read: writing through a shadow to the GLOBAL would be silent and wrong.
assert_result "locals: to writes the local, not the value it shadows" \
              "0 value v
7 to v
: shadow {: v :} 99 to v v . ;
1 shadow v ."                                                                  "99 7"
assert_result "locals: to still writes an ordinary value" "0 value q  8 to q  q ."  "8"
# `is` targets deferred words; a local is not one. Falling through would have
# found the SHADOWED global and written that instead -- silently, which is the
# shape of the does> bug.
assert_error "locals: is refuses a local" "defer d
: t {: d :} 5 is d ;"                                                          "is: that name is a local"
assert_result "locals: is still works on a real defer" \
              "defer d
: impl 42 . ;
' impl is d
d"                                                                             "42"

# --- stage 3: | and -- , the rest of the Forth 2012 declaration ------------
# `|` separates names taken from the stack from UNINITIALIZED locals; `--`
# starts a stack comment ignored to `:}`. Without `|` an accumulator had to be
# faked by pushing a 0 before `{:`, which reads like idiom but is really a
# workaround -- and made the documented stack comment wrong, since the word
# then took an argument it did not want.
assert_result "locals: | gives an uninitialized local" \
              ": running ( n -- sum )  {: n | acc :}
    n 0 do  acc i +  to acc  loop  acc ;
5 running . 10 running ."                                                      "10 45"
assert_result "locals: an uninitialized local starts at zero" ": z {: | q :} q . ; z"  "0"
assert_result "locals: -- is a comment inside the declaration" ": c {: a b -- sum :} a b + . ; 3 4 c"  "7"
assert_result "locals: | and -- together"  ": d {: n | acc -- sum :} n acc + . ; 6 d"  "6"
# The names after `--` are documentation, NOT locals: referring to one must
# fall through to the dictionary and miss.
assert_error  "locals: -- names are not locals" ": e {: a -- sum :} sum ;"     "? sum"
assert_result "locals: | with no names after it is allowed" ": f {: a | :} a . ; 9 f"  "9"
assert_error  "locals: only one | per declaration" ": g {: a | b | c :} ;"     "only one |"

# --- the frame is OPEN-CODED (2026-08-15): the shapes its emitter branches on.
# It writes each slot with a computed offset instead of calling a copy loop, so
# what needs proving is that every slot still gets the RIGHT value: the mapping
# from stack depth to slot index is now arithmetic in the emitter rather than a
# loop counter at run time, and an off-by-one there would be invisible in the
# 1-and-3-local cases the tests above already cover.
assert_result "locals: a full frame of LOCALS_MAX keeps every slot distinct" \
              ": full {: a b c d e f g h i j k l m n o p :}
    a . b . c . d . e . f . g . h . i . j . k . l . m . n . o . p . ;
1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 full" \
              "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16"
# The highest slots are the ones a wrong offset scale reaches first.
assert_result "locals: the deepest argument lands in slot 0" \
              ": ends {: a b c d e f g h :} a . h . ; 11 22 33 44 55 66 77 88 ends" "11 88"
# Arguments and vals in one frame: the args are copied, the vals zeroed, and
# the boundary between the two loops is where an off-by-one would show.
assert_result "locals: args and vals in one frame" \
              ": mix {: a b c | x y :} a . b . c . x . y . ; 7 8 9 mix"          "7 8 9 0 0"
assert_result "locals: a val is writable after being zeroed" \
              ": wv {: a | t :} a to t  t t * . ; 6 wv"                          "36"

# --- stage 3: the shadow warning -------------------------------------------
# Shadowing is what locals are FOR, so this is a note, not an error -- but
# Forth lets you shadow verbs, and `{: i :}` silently costs you the DO index.
assert_contains "locals: a shadowing name is called out" ": oops {: i :} 3 0 do i . loop ;"  "note: local i shadows an existing word"
assert_result "locals: ...and the definition still works" ": oops {: i :} 3 0 do i . loop ; 7 oops"  "7 7 7"
assert_result "locals: an ordinary name draws no note" ": fine {: n lo hi :} n . ; 1 2 3 fine"  "1"
# Prompt only, like `redefined`: a library declaring a local named `i` must not
# nag on every load.
lw_dir="$(mktemp -d)"
printf ': loaded {: i :} i ;\n' > "$lw_dir/w.fs"
lw_out=$(printf 's" %s/w.fs" included\n3 loaded .\nbye\n' "$lw_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | sed '/^> /d; /^\.\.\. /d')
rm -rf "$lw_dir"
if [[ "$lw_out" == *"3"* && "$lw_out" != *"note: local"* ]]; then
    printf "  ${GREEN}PASS${NC}  locals: the shadow note stays quiet during a file load\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  locals: the shadow note stays quiet during a file load\n    Got: %q\n" "$lw_out"; ((failed++))
fi
# ...and during a script named on the COMMAND LINE, which is a different path:
# it goes straight to the loader, bypassing the Forth `included` wrapper. Two
# plausible gates (source-id, and the wrapper's own counter) both let the note
# through here while looking correct for `included`. Assert the path, not the
# mechanism.
ls_dir="$(mktemp -d)"
printf ': t {: i :} i ;\n3 t .\n' > "$ls_dir/s.fs"
ls_out=$(printf 'bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$ls_dir/s.fs" 2>&1)
rm -rf "$ls_dir"
if [[ "$ls_out" == *"3"* && "$ls_out" != *"note: local"* ]]; then
    printf "  ${GREEN}PASS${NC}  locals: ...and during a command-line script\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  locals: ...and during a command-line script\n    Got: %q\n" "$ls_out"; ((failed++))
fi
# ...and still after the 64-entry SOURCE TABLE is full. That table is SEE
# metadata: src_register answers 0 once it overflows, so a gate reading
# cur_source_id goes quiet-side-up and the 65th file loads as if typed. The
# same trap applied to the `redefined` warning, which had gated on it for
# months. Both now read a flag the loader sets, which cannot run out.
lf_dir="$(mktemp -d)"
for lf_i in $(seq 1 70); do printf ': lfw%d %d ;\n' "$lf_i" "$lf_i" > "$lf_dir/f$lf_i.fs"; done
printf ': lft {: i :} i ;\n3 lft .\n' > "$lf_dir/last.fs"
lf_in=""
for lf_i in $(seq 1 70); do lf_in+="s\" $lf_dir/f$lf_i.fs\" included"$'\n'; done
lf_in+="s\" $lf_dir/last.fs\" included"$'\n'"bye"$'\n'
lf_out=$(printf '%s' "$lf_in" | BASICFORTH_PATH="$FORTH_LIB" timeout 30 $FORTH 2>&1 \
    | sed '/^> /d; /^\.\.\. /d')
rm -rf "$lf_dir"
if [[ "$lf_out" == *"3"* && "$lf_out" != *"note: local"* ]]; then
    printf "  ${GREEN}PASS${NC}  locals: ...and after the source table is full\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  locals: ...and after the source table is full\n    Got: %q\n" "$(echo "$lf_out" | tail -3)"; ((failed++))
fi
# The flag is saved on the loader's frame, and an uncaught THROW abandons that
# frame without restoring it -- so an aborted load left "a file is loading" set
# for the rest of the session, silencing the note (and `redefined`) at the
# prompt. Same shape as a leaked locals frame: an abort path that skips the
# restore. Cleared on the paths that reset to the REPL.
lb_dir="$(mktemp -d)"
printf ': lbboom 99 throw ;\nlbboom\n' > "$lb_dir/b.fs"
lb_out=$(printf 's" %s/b.fs" included\n: lbafter {: i :} i ;\nbye\n' "$lb_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
rm -rf "$lb_dir"
if [[ "$lb_out" == *"note: local i"* ]]; then
    printf "  ${GREEN}PASS${NC}  locals: an aborted load does not wedge the loading flag\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  locals: an aborted load does not wedge the loading flag\n    Got: %q\n" "$lb_out"; ((failed++))
fi
# ...nor does data space exhausted MID-LOAD while interpreting. data_full
# returns to the REPL by two routes, and the "were we compiling?" test guards
# only one of them -- so clearing the flag under that test skipped exactly the
# interpreting case. `[` also makes STATE 0 inside an open definition, so the
# same test is the wrong home for the locals list too. Both clears are now
# unconditional, above it.
ld_dir="$(mktemp -d)"
# DERIVE the overflow rather than hardcoding a size: `300000` was chosen to
# exceed a 256 KB dictionary and silently stopped overflowing when it grew.
printf 'create ldblob unused 1000 + allot\n' > "$ld_dir/full.fs"
ld_out=$(printf 's" %s/full.fs" included\n: ldafter {: i :} i ;\nbye\n' "$ld_dir" \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1)
rm -rf "$ld_dir"
if [[ "$ld_out" == *"data space full"* && "$ld_out" == *"note: local i"* ]]; then
    printf "  ${GREEN}PASS${NC}  locals: ...nor data space exhausted mid-load\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  locals: ...nor data space exhausted mid-load\n    Got: %q\n" "$ld_out"; ((failed++))
fi
# data_full rolls back the OPEN DEFINITION too, not just the compile state.
# `[` interprets inside an open definition, so data space exhausted there
# left the partial header alive: the definition-open guard then refused every
# later definition and the session was wedged, with nothing on screen saying
# why. STATE alone cannot answer "is a definition open" -- LATEST's hidden bit
# has to be checked with it, as the ` ok` suppression already does.
dw_out=$(printf ': dwfill 1000 0 do 1 , loop ;  here 4000 + (regions) 40 + !
: dwt {: a :} [ dwfill ] a ;
: dwnext 5 . ;
dwnext
bye\n' | BASICFORTH_PATH="$FORTH_LIB" timeout 30 $FORTH 2>&1 | sed '/^> /d; /^\.\.\. /d')
# Echo stripped above: run_forth captures the ECHOED input too, and
# `: dwnext 5 . ;` contains a "5" -- so this passed without dwnext ever running.
if [[ "$dw_out" == *"data space full"* && "$dw_out" == *"5"* \
      && "$dw_out" != *"definition still open"* ]]; then
    printf "  ${GREEN}PASS${NC}  locals: data space full inside [ ] does not wedge the session\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  locals: data space full inside [ ] does not wedge the session\n    Got: %q\n" "$(echo "$dw_out" | tail -4)"; ((failed++))
fi

# =========================================================================
section "INSTALL (make install, and what the binary derives from its own path)"
# =========================================================================
# An installed binary has no setup.sh behind it: BASICFORTH_PATH and
# BASICFORTH_DOCS are unset, and it must find core.fs and the docs anyway, by
# deriving <prefix>/share/basicforth/... from /proc/self/exe. That coupling is
# the thing worth testing — the Makefile's layout and main.s's templates have
# to agree, and nothing else compares them. A drift shows up here rather than
# as a mystery "(BASICFORTH_DOCS not set)" on someone's fresh install.
#
# Run under `env -i`: not merely unset-what-we-set, but nothing inherited at
# all, which is the only way to be sure the derivation is doing the work and
# not the developer's own environment.
#
# The arch under test, not the host's: a cross-compiled ARM64 run must install
# and exercise the ARM64 binary, or it verifies the x86 build twice and the
# ARM64 derivation never.
case "$FORTH" in
    *qemu*) inst_arch=arm64 ;;
    *)      [ "$(uname -m)" = "aarch64" ] && inst_arch=arm64 || inst_arch=x86 ;;
esac
inst_pfx="$(mktemp -d)"
# Replace the last word of $FORTH (the binary) with the installed one, keeping
# any qemu prefix in front of it.
inst_run="$(printf '%s' "$FORTH" | sed "s|[^ ]*\$|$inst_pfx/bin/basicforth|")"

if make -C "$REPO_ROOT" install PREFIX="$inst_pfx" ARCH="$inst_arch" >/dev/null 2>&1; then
    printf "  ${GREEN}PASS${NC}  make install completes\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  make install completes\n"; ((failed++))
fi
# core.fs found. The probe must use a word core.fs DEFINES, not one the
# assembly already provides: the first version of this test compiled
# `: isq dup * ;` and asserted 49, which passes with core.fs missing entirely
# because `:`, `dup`, `*` and `.` are all built-ins. It was measured passing
# against a deliberately broken library path before anyone noticed.
# `2over` exists only in core.fs, and 12 appears nowhere else in the output.
ins_core=$(printf '7 5 100 200 2over + . bye\n' | (cd / && env -i $inst_run) 2>&1)
if [[ "$ins_core" == *"12"* && "$ins_core" != *"core.fs not found"* ]]; then
    printf "  ${GREEN}PASS${NC}  installed: core.fs loads with no environment at all\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  installed: core.fs not found\n    Got: %q\n" "$ins_core"; ((failed++))
fi
# Docs found: help resolves a word's page.
ins_help=$(printf 'help dup\nbye\n' | (cd / && env -i $inst_run) 2>&1)
if [[ "$ins_help" == *"( x -- x x )"* ]]; then
    printf "  ${GREEN}PASS${NC}  installed: help finds the docs tree\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  installed: help found no docs\n    Got: %q\n" "$(echo "$ins_help" | head -3)"; ((failed++))
fi
# Libraries found: require resolves against the installed forth directory.
# ONE line, deliberately: with the require on its own line, a failure printed an
# error and the NEXT line still announced success — the marker said nothing
# about the require at all. Same line means a failed require aborts before
# reaching it, which is only true because errors now propagate out of INCLUDED.
# The prompt lines are stripped before matching, exactly as assert_result does.
# Without that the marker matches the ECHOED INPUT and the assertion cannot
# fail — measured: it passed against a build whose library path was broken and
# whose `require` therefore did not exist.
ins_req=$(printf 'require shellutil.fs ." OK-REQ" cr bye\n' | (cd / && env -i $inst_run) 2>&1 | sed '/^> /d')
if [[ "$ins_req" == *"OK-REQ"* ]]; then
    printf "  ${GREEN}PASS${NC}  installed: require finds the library tree\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  installed: require failed\n    Got: %q\n" "$(echo "$ins_req" | head -3)"; ((failed++))
fi
# RELOCATABLE — the property that chose derivation over a compiled-in prefix.
# Move the whole tree and it must still work, with no rebuild.
inst_moved="${inst_pfx}-moved"
mv "$inst_pfx" "$inst_moved"
ins_mv_run="$(printf '%s' "$FORTH" | sed "s|[^ ]*\$|$inst_moved/bin/basicforth|")"
ins_mv=$(printf 'help dup\nbye\n' | (cd / && env -i $ins_mv_run) 2>&1)
if [[ "$ins_mv" == *"( x -- x x )"* ]]; then
    printf "  ${GREEN}PASS${NC}  installed: the tree can be moved without rebuilding\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  installed: moving the tree broke it\n    Got: %q\n" "$(echo "$ins_mv" | head -3)"; ((failed++))
fi
mv "$inst_moved" "$inst_pfx"
# The environment still outranks the derived default, or setup.sh and every
# suite here would be quietly overridden by an installation.
ins_env=$(printf 'help dup\nbye\n' | (cd / && env -i BASICFORTH_DOCS=/nonexistent $inst_run) 2>&1)
if [[ "$ins_env" == *"no help for dup"* ]]; then
    printf "  ${GREEN}PASS${NC}  installed: BASICFORTH_DOCS still overrides the derived path\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  installed: the environment did not win\n    Got: %q\n" "$(echo "$ins_env" | head -3)"; ((failed++))
fi
# chip is installed beside the binary, and finds pkg.fs the same way.
ins_chip=$( (cd / && env -i $inst_run "$inst_pfx/bin/chip" help) 2>&1)
if [ -x "$inst_pfx/bin/chip" ] && [[ "$ins_chip" == *"usage: chip <command>"*"add-source <name> <address>"* ]]; then
    printf "  ${GREEN}PASS${NC}  installed: chip is beside the binary and loads pkg.fs with no environment\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  installed: chip\n    Got: %q\n" "$(echo "$ins_chip" | head -3)"; ((failed++))
fi
if make -C "$REPO_ROOT" uninstall PREFIX="$inst_pfx" >/dev/null 2>&1 \
   && [ ! -e "$inst_pfx/bin/basicforth" ] && [ ! -e "$inst_pfx/bin/chip" ] && [ ! -e "$inst_pfx/share/basicforth" ]; then
    printf "  ${GREEN}PASS${NC}  make uninstall removes what it installed\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  make uninstall left something behind\n"; ((failed++))
fi
rm -rf "$inst_pfx" "$inst_moved"

# =========================================================================
section "PACKAGES (user package directories under ~/.basicforth)"
# =========================================================================
# Startup appends $BASICFORTH_PACKAGES/lib to the file search path and
# .../docs/{Packages,Tutorials} to the help path, so a package installed there is
# REQUIRE-able and answers `help` from any directory. What makes this worth
# testing is the "from any directory" half: the failure it guards against is a
# package that works only from the directory you installed it in.
#
# Every check runs from an unrelated working directory for that reason, and the
# fixture root is handed in explicitly rather than inherited -- the suite's own
# BASICFORTH_PACKAGES (set at the top of this file) points at nothing, so a
# developer's real ~/.basicforth cannot reach these results.
# These checks cd elsewhere, so the binary needs an absolute path -- $FORTH is
# relative in a normal run, and carries a qemu prefix in a cross one.
pkg_bin="${FORTH##* }"                        # last word is the binary
pkg_pre="${FORTH% *}"                         # anything before it (qemu -L ...)
[ "$pkg_pre" = "$FORTH" ] && pkg_pre=""       # single word: no prefix
pkg_bin="$(cd "$(dirname "$pkg_bin")" && pwd)/$(basename "$pkg_bin")"
pkg_forth="$pkg_pre $pkg_bin"

pkg_home="$(mktemp -d)"
pkg_cwd="$(mktemp -d)"
mkdir -p "$pkg_home/lib" "$pkg_home/docs/Packages" "$pkg_home/docs/Tutorials"
cat > "$pkg_home/lib/pkgfix.fs" <<'PKGEOF'
\ pkgfix -- integration fixture
: pkg-hello ." installed package speaking" cr ;
PKGEOF
cat > "$pkg_home/docs/Packages/Pkgfix.md" <<'PKGEOF'
# Pkgfix

## pkg-hello ( -- )
Fixture page shipped beside an installed package.
PKGEOF
cat > "$pkg_home/docs/Tutorials/Pkglesson.md" <<'PKGEOF'
# Pkglesson — a fixture lesson

## Step 1
Type `pkg-hello`.
PKGEOF
# Deliberately collides with a bundled lesson, to pin which one wins.
cat > "$pkg_home/docs/Tutorials/Arrays.md" <<'PKGEOF'
# Arrays — an installed lesson that collides with the bundled one

## Step 1
If you are reading this, an installed lesson displaced a bundled one.
PKGEOF

# assert_result cannot take a different HOME or a different working directory,
# and hand-rolling the comparison per assertion is exactly how the ECHOED INPUT
# gets matched instead of the output. So: one helper, stripping the prompt lines
# the same way assert_result does.
pkg_assert() {                      # name  cwd  input  expected
    local name="$1" cwd="$2" input="$3" expected="$4"
    local out
    out=$( cd "$cwd" && printf '%s\n' "$input" \
           | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
             BASICFORTH_DOCS="$REPO_ROOT/docs/Language-Reference:$REPO_ROOT/docs/Tutorials:$REPO_ROOT/docs/Guides" \
             timeout 10 $pkg_forth 2>&1 | sed '/^> /d; /^>$/d' )
    if [[ "$out" == *"$expected"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$name"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Want: %q\n    Got: %q\n" \
               "$name" "$expected" "$out"; ((failed++))
    fi
}

pkg_assert "a package in lib/ is require-able from anywhere" "$pkg_cwd" \
    'require pkgfix.fs
pkg-hello' "installed package speaking"

# `help <word>` is the expensive lookup -- it reads INSIDE every page in every
# docs directory, where the listing below only reads their names. Measured at
# 21s under qemu against 0.2s native, so it is skipped when emulated rather than
# given a timeout long enough to hide a real hang. The Pi run covers it on real
# ARM64, which is where ARM64 coverage was ever going to come from.
case "$FORTH" in
    *qemu*)
        printf "  ${YELLOW}SKIP${NC}  a package's help page answers help <word> (21s emulated; run on real ARM64: ssh pi400, make run-integration)\n"
        ;;
    *)
        pkg_assert "its help page answers help <word>" "$pkg_cwd" \
            'help pkg-hello' "Fixture page shipped beside an installed package."
        ;;
esac

pkg_assert "its page is attributed to the Packages section" "$pkg_cwd" \
    'help' "Packages"

pkg_assert "its lesson joins the tutorials listing" "$pkg_cwd" \
    'tutorials' "Pkglesson"

pkg_assert "its lesson replays" "$pkg_cwd" \
    'tutorial Pkglesson
next' "Type \`pkg-hello\`"

# The append rule covers docs as well as code: an installed lesson must not
# displace a bundled one of the same name. (It is still LISTED by `tutorials`,
# which is why a package's lesson should be named after the package -- see
# Package_Registry.md. What must never happen is the installed one opening.)
pkg_assert "an installed lesson does not displace a bundled one" "$pkg_cwd" \
    'tutorial Arrays' "Your First Data Structure"

# deps must read the interpreter's search path, not getenv BASICFORTH_PATH.
# pkgfix.fs is reachable ONLY through the appended lib dir -- the environment
# variable names $FORTH_LIB and nothing else -- so this fails if deps goes back
# to asking the environment. That was a real regression: on an installed binary,
# where the path is derived rather than set, `deps sound.fs` answered "cannot
# find" for a file `require sound.fs` loads.
pkg_assert "deps resolves against the real search path, not the environment" \
    "$pkg_cwd" 'deps pkgfix.fs' "pkgfix.fs: no requirements declared."

# A docs directory that does not exist must not make help reprint the PREVIOUS
# section. (collect-in) used to return before resetting its collection, so the
# previous directory's topics and heading were printed a second time. Count the
# headings rather than matching one: the wrong output CONTAINS the right one.
pkg_dup=$( cd "$pkg_cwd" && printf 'help\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      BASICFORTH_DOCS="$REPO_ROOT/docs/Language-Reference:/nonexistent/zz:$REPO_ROOT/docs/Guides" \
      timeout 10 $pkg_forth 2>&1 | grep -c '^Language-Reference$' )
if [ "$pkg_dup" = "1" ]; then
    printf "  ${GREEN}PASS${NC}  a missing docs dir does not duplicate a section\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  missing docs dir duplicated a section (%s headings)\n" "$pkg_dup"; ((failed++))
fi

# A package is installed as lib/<package> -> its own source directory, and it
# finds its siblings through that link. Linking the FILES instead does not
# work: beside-first resolution uses the path the file was reached BY, not the
# symlink's target, so the sibling is looked for in lib/<package>/ where it is
# not. Both forms are asserted, because a one-file package survives the wrong
# one and that is what makes the mistake shippable.
pkg_src="$(mktemp -d)"
printf ': pkg-sibling ." sibling here" cr ;\n' > "$pkg_src/pkghelp.fs"
printf 'require pkghelp.fs\n: pkg-entry ." entry here" cr ;\n' > "$pkg_src/pkgmain.fs"
ln -s "$pkg_src" "$pkg_home/lib/pkgdir"
mkdir -p "$pkg_home/lib/pkgfile"
ln -s "$pkg_src/pkgmain.fs" "$pkg_home/lib/pkgfile/pkgmain.fs"

pkg_dir_out=$( cd "$pkg_cwd" && printf 'require pkgdir/pkgmain.fs\npkg-sibling\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 )
if [[ "$pkg_dir_out" == *"sibling here"* && "$pkg_dir_out" != *"cannot open"* ]]; then
    printf "  ${GREEN}PASS${NC}  a directory-linked package finds its siblings\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a directory-linked package finds its siblings\n"
    printf "    Got:      %s\n" "$(echo "$pkg_dir_out" | head -4)"; ((failed++))
fi
# "cannot open pkghelp.fs" alone would NOT show that symlinks are the reason --
# a plain copy of the entry file, with the sibling left behind, fails exactly
# the same way. The two explanations have to predict different output, so put a
# DECOY sibling next to the link: if resolution read through to $pkg_src the
# real one would load, and if it uses the path the file was reached BY the
# decoy does. Which one answers is the whole finding.
printf ': pkg-sibling ." decoy here" cr ;\n' > "$pkg_home/lib/pkgfile/pkghelp.fs"
pkg_file_out=$( cd "$pkg_cwd" && printf 'require pkgfile/pkgmain.fs\npkg-sibling\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 )
if [[ "$pkg_file_out" == *"decoy here"* && "$pkg_file_out" != *"sibling here"* ]]; then
    printf "  ${GREEN}PASS${NC}  beside-first uses the link path, not its target\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  beside-first uses the link path, not its target\n"
    printf "    Got:      %s\n" "$(echo "$pkg_file_out" | head -4)"; ((failed++))
fi
# ...and the practical consequence: with no decoy there is nothing to find, so a
# file-linked multi-file package fails outright. This one is the SYMPTOM; the
# assertion above is what identifies the cause.
rm -f "$pkg_home/lib/pkgfile/pkghelp.fs"
pkg_bare_out=$( cd "$pkg_cwd" && printf 'require pkgfile/pkgmain.fs\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 )
if [[ "$pkg_bare_out" == *"cannot open pkghelp.fs"* ]]; then
    printf "  ${GREEN}PASS${NC}  a file-linked package does not reach its siblings\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  a file-linked package does not reach its siblings\n"
    printf "    Got:      %s\n" "$(echo "$pkg_bare_out" | head -4)"; ((failed++))
fi
rm -rf "$pkg_src"

# The CWD attempt is the FIRST thing tried, and its failure must not end the
# search. It used to: only "not found" fell through to BASICFORTH_PATH, so a
# plain FILE named like the first path component (open -> ENOTDIR) or an
# unreadable directory (EACCES) hid every copy behind it. Flat requires made
# that near-impossible to hit; `require <pkg>/<file>.fs` made the first
# component a DIRECTORY name, and a bin/<pkg> launcher script beside a <pkg>
# package is exactly that collision.
pkg_block="$(mktemp -d)"
pkg_bsrc="$(mktemp -d)"                            # a package of our own to find
printf ': blk-sibling ." blocked sibling here" cr ;\n' > "$pkg_bsrc/blkhelp.fs"
printf 'require blkhelp.fs\n' > "$pkg_bsrc/blkmain.fs"
ln -s "$pkg_bsrc" "$pkg_home/lib/pkgblk"
( cd "$pkg_block" && : > pkgblk )                 # a FILE where a dir would be
pkg_notdir=$( cd "$pkg_block" && printf 'require pkgblk/blkmain.fs\nblk-sibling\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 )
if [[ "$pkg_notdir" == *"blocked sibling here"* ]]; then
    printf "  ${GREEN}PASS${NC}  a file in the way does not end the include search\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  a file in the way does not end the include search\n"
    printf "    Got:      %s\n" "$(echo "$pkg_notdir" | head -3)"; ((failed++))
fi
rm -f "$pkg_block/pkgblk"
mkdir -p "$pkg_block/pkgblk" && chmod 000 "$pkg_block/pkgblk"
pkg_eacces=$( cd "$pkg_block" && printf 'require pkgblk/blkmain.fs\nblk-sibling\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 )
chmod 755 "$pkg_block/pkgblk"
if [[ "$pkg_eacces" == *"blocked sibling here"* ]]; then
    printf "  ${GREEN}PASS${NC}  an unreadable dir does not end the include search\n"
    ((passed++))
else
    printf "  ${RED}FAIL${NC}  an unreadable dir does not end the include search\n"
    printf "    Got:      %s\n" "$(echo "$pkg_eacces" | head -3)"; ((failed++))
fi
# A genuine miss reports ONCE. The old non-not-found path printed its own
# "Error: cannot open X" and then the Forth wrapper printed "cannot open X"
# too -- count the lines rather than matching one, since the doubled output
# CONTAINS the right one.
pkg_once=$( cd "$pkg_block" && : > blocker && printf 'require blocker/nope.fs\n' \
    | BASICFORTH_PACKAGES="$pkg_home" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 | grep -c 'cannot open blocker/nope.fs' )
if [ "$pkg_once" = "1" ]; then
    printf "  ${GREEN}PASS${NC}  a blocked miss is reported once, not twice\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a blocked miss reported %s times\n" "$pkg_once"; ((failed++))
fi
rm -rf "$pkg_block" "$pkg_bsrc"

# An over-long root is refused rather than truncated: the include search SKIPS a
# segment whose "<seg>/<name>" exceeds 511 bytes, so a truncated path would fail
# later with nothing left to explain it.
pkg_long="$pkg_home/$(printf 'd%.0s' $(seq 1 60))/$(printf 'e%.0s' $(seq 1 60))/$(printf 'f%.0s' $(seq 1 60))"
mkdir -p "$pkg_long/lib"
cp "$pkg_home/lib/pkgfix.fs" "$pkg_long/lib/"
pkg_long_out=$( cd "$pkg_cwd" && printf 'bye\n' \
    | BASICFORTH_PACKAGES="$pkg_long" BASICFORTH_PATH="$FORTH_LIB" \
      timeout 10 $pkg_forth 2>&1 )
if [[ "$pkg_long_out" == *"package directory path too long"* ]]; then
    printf "  ${GREEN}PASS${NC}  an over-long package root is refused, and says so\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  over-long package root was not refused\n    Got: %q\n" \
           "$pkg_long_out"; ((failed++))
fi

# With no root at all the mechanism sits out entirely -- which is what keeps
# `env -i`, and every suite above, unaffected by it.
pkg_bare=$( cd "$pkg_cwd" && printf '(forth-path) type cr\nbye\n' \
    | env -i BASICFORTH_PATH="$FORTH_LIB" timeout 10 $pkg_forth 2>&1 \
    | sed '/^> /d; /^>$/d' | sed -n 1p )
if [[ "$pkg_bare" == "$FORTH_LIB" ]]; then
    printf "  ${GREEN}PASS${NC}  with neither HOME nor BASICFORTH_PACKAGES, nothing is appended\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  the search path changed with no package root set\n    Want: %q\n    Got: %q\n" \
           "$FORTH_LIB" "$pkg_bare"; ((failed++))
fi

rm -rf "$pkg_home" "$pkg_cwd"

# =========================================================================
section "PKG (pkg-install / pkg-remove)"
# =========================================================================
# pkg.fs links a package checkout into the package root and records every
# link it made, with its target, in <root>/installed. pkg-remove deletes only
# what that record authorizes AND what still looks like it -- a symlink, in
# the directory install uses, pointing where the record says. Each of those
# three conditions is broken deliberately below, because the manifest is a
# plain text file and the shape rule alone would claim links made by hand.
#
# Everything runs against throwaway roots (BASICFORTH_PACKAGES for the
# package root, BASICFORTH_BIN for the command directory), so a developer's
# real ~/.basicforth and ~/.local/bin are never touched. The binary needs an
# absolute path because these checks cd elsewhere.
pkgi_bin_="${FORTH##* }"
pkgi_pre="${FORTH% *}"; [ "$pkgi_pre" = "$FORTH" ] && pkgi_pre=""
pkgi_bin_="$(cd "$(dirname "$pkgi_bin_")" && pwd)/$(basename "$pkgi_bin_")"
pkgi_forth="$pkgi_pre $pkgi_bin_"
pkgi_root="$(mktemp -d)"; pkgi_bin="$(mktemp -d)"
pkgi_src="$(mktemp -d)";  pkgi_cwd="$(mktemp -d)"
pkgi_pkg="$pkgi_src/fixpkg"
mkdir -p "$pkgi_pkg/src" "$pkgi_pkg/docs/Packages" "$pkgi_pkg/docs/Tutorials" "$pkgi_pkg/bin"
cat > "$pkgi_pkg/package.info" <<'PKGEOF'
# fixture
Package:     fixpkg
Version:     0.3
Entry:       src/fixpkg.fs
PKGEOF
printf 'require shellutil.fs\n: fix-hello ." fixture speaking" cr ;\n' > "$pkgi_pkg/src/fixpkg.fs"
printf '# Fixpkg words\n\n## fix-hello ( -- )\nSays hello from the fixture.\n' > "$pkgi_pkg/docs/Packages/words.md"
printf '# Fixlesson\n\n## Step 1\nType fix-hello.\n' > "$pkgi_pkg/docs/Tutorials/lesson.md"
printf '#!/usr/bin/env basicforth\nrequire fixpkg/fixpkg.fs\nfix-hello\nbye\n' > "$pkgi_pkg/bin/fixpkg"
chmod +x "$pkgi_pkg/bin/fixpkg"
pkgi_run() {                        # cwd  input  -> output with prompts stripped
    ( cd "$1" && printf '%s\n' "$2" \
      | BASICFORTH_PACKAGES="$pkgi_root" BASICFORTH_BIN="$pkgi_bin" \
        BASICFORTH_PATH="$FORTH_LIB" \
        BASICFORTH_DOCS="$REPO_ROOT/docs/Language-Reference:$REPO_ROOT/docs/Tutorials:$REPO_ROOT/docs/Guides" \
        timeout 30 $pkgi_forth 2>&1 | sed '/^> /d; /^>$/d' )
}
pkgi_pass() { printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++)); }
pkgi_fail() { printf "  ${RED}FAIL${NC}  %s\n    Got: %q\n" "$1" "$2"; ((failed++)); }
pkgi_yes='require pkg.fs
true to pkg-yes'

# --- install ---------------------------------------------------------------
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"lib     -> $pkgi_root/lib/fixpkg"* \
   && "$pkgi_out" == *"page    -> help fixpkg::words"* \
   && "$pkgi_out" == *"lesson  -> tutorial fixpkg::lesson"* \
   && "$pkgi_out" == *"command -> $pkgi_bin/fixpkg"* \
   && "$pkgi_out" == *"fixpkg installed."* ]]; then
    pkgi_pass "pkg-install shows its plan: lib, page, lesson, command"
else pkgi_fail "pkg-install plan" "$pkgi_out"; fi
if [ "$(readlink "$pkgi_root/lib/fixpkg")" = "$pkgi_pkg/src" ] \
   && [ "$(readlink "$pkgi_root/docs/Packages/fixpkg::words.md")" = "$pkgi_pkg/docs/Packages/words.md" ] \
   && [ "$(readlink "$pkgi_root/docs/Tutorials/fixpkg::lesson.md")" = "$pkgi_pkg/docs/Tutorials/lesson.md" ] \
   && [ "$(readlink "$pkgi_bin/fixpkg")" = "$pkgi_pkg/bin/fixpkg" ]; then
    pkgi_pass "the four links exist and point into the checkout"
else pkgi_fail "links after install" "$(find "$pkgi_root" "$pkgi_bin" -type l -printf '%p -> %l\n')"; fi
# the manifest: one package line and one line per link, tab-separated, targets recorded
pkgi_man=$(cat "$pkgi_root/installed")
if [ "$(printf '%s\n' "$pkgi_man" | grep -c '^fixpkg	')" = "5" ] \
   && [[ "$pkgi_man" == *"fixpkg	package	$pkgi_pkg	local	0.3"* ]] \
   && [[ "$pkgi_man" == *"fixpkg	command	$pkgi_bin/fixpkg	$pkgi_pkg/bin/fixpkg"* ]]; then
    pkgi_pass "the manifest records each link with its target"
else pkgi_fail "manifest contents" "$pkgi_man"; fi
# This root did not exist before the install, so lib/ was not on the search
# path when this session started: the deps report would answer "cannot find",
# and `require fixpkg/...` would fail in THIS session. Install says so instead.
if [[ "$pkgi_out" == *"the package root was just created"* ]]; then
    pkgi_pass "an install that created the root says a restart is needed first"
else pkgi_fail "fresh-root note" "$pkgi_out"; fi
# ...and the package is usable from an unrelated directory, in a fresh session
pkgi_use=$(pkgi_run "$pkgi_cwd" 'require fixpkg/fixpkg.fs
fix-hello
tutorial fixpkg::lesson
next')
if [[ "$pkgi_use" == *"fixture speaking"* && "$pkgi_use" == *"Type fix-hello."* ]]; then
    pkgi_pass "the installed package loads and its lesson replays, from elsewhere"
else pkgi_fail "using the installed package" "$pkgi_use"; fi
case "$FORTH" in
    *qemu*) printf "  ${YELLOW}SKIP${NC}  its page answers help <word> (slow emulated; covered on the Pi)\n" ;;
    *)  pkgi_help=$(pkgi_run "$pkgi_cwd" 'help fix-hello')
        if [[ "$pkgi_help" == *"Says hello from the fixture."* ]]; then
            pkgi_pass "its page answers help <word>"
        else pkgi_fail "help for an installed word" "$pkgi_help"; fi ;;
esac
# --- refresh ---------------------------------------------------------------
# pkg-install on an installed package, from the same checkout, brings the
# links up to date. src/ is one link, so only pages, lessons and the command
# can fall behind a checkout that gained or lost a file.
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"fixpkg is already installed; nothing to change."* \
   && "$pkgi_out" != *"(y/n)"* && "$pkgi_out" != *"Refreshing"* ]]; then
    pkgi_pass "installing an installed, unchanged package says so and asks nothing"
else pkgi_fail "refresh with nothing to do" "$pkgi_out"; fi
# the checkout gains a page, loses its lesson, and moves its version
printf '# Extra\n\n## fix-extra ( -- )\nAdded later.\n' > "$pkgi_pkg/docs/Packages/extra.md"
mv "$pkgi_pkg/docs/Tutorials/lesson.md" "$pkgi_src/lesson.kept"
sed -i 's/0\.3/0.4/' "$pkgi_pkg/package.info"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"Refreshing fixpkg from $pkgi_pkg:"* \
   && "$pkgi_out" == *"page    -> help fixpkg::extra"* \
   && "$pkgi_out" == *"version  0.3 -> 0.4"* \
   && "$pkgi_out" == *"unlink   $pkgi_root/docs/Tutorials/fixpkg::lesson.md"* \
   && "$pkgi_out" != *"fixpkg::words"* && "$pkgi_out" != *"lib "* \
   && "$pkgi_out" == *"fixpkg refreshed."* ]]; then
    pkgi_pass "a refresh plans only the difference: one page in, one lesson out, the version"
else pkgi_fail "refresh plan" "$pkgi_out"; fi
pkgi_man=$(cat "$pkgi_root/installed")
if [ "$(readlink "$pkgi_root/docs/Packages/fixpkg::extra.md")" = "$pkgi_pkg/docs/Packages/extra.md" ] \
   && [ ! -L "$pkgi_root/docs/Tutorials/fixpkg::lesson.md" ] \
   && [ -L "$pkgi_root/lib/fixpkg" ] && [ -L "$pkgi_bin/fixpkg" ] \
   && [ "$(printf '%s\n' "$pkgi_man" | grep -c '^fixpkg	')" = "5" ] \
   && [[ "$pkgi_man" == *"fixpkg	package	$pkgi_pkg	local	0.4"* ]] \
   && [[ "$pkgi_man" == *"fixpkg	page	$pkgi_root/docs/Packages/fixpkg::extra.md	$pkgi_pkg/docs/Packages/extra.md"* ]] \
   && [[ "$pkgi_man" != *"lesson"* ]]; then
    pkgi_pass "after a refresh the links and the manifest match the checkout"
else pkgi_fail "state after refresh" "$pkgi_man $(find "$pkgi_root" "$pkgi_bin" -type l -printf '%p -> %l\n')"; fi
# A recorded link the checkout no longer backs is only unlinked if it still
# looks like ours. Drop the new page, and point its link somewhere else first.
pkgi_decoy="$(mktemp)"
rm "$pkgi_pkg/docs/Packages/extra.md"
ln -sfn "$pkgi_decoy" "$pkgi_root/docs/Packages/fixpkg::extra.md"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"pkg-install: $pkgi_root/docs/Packages/fixpkg::extra.md no longer points where it did"* ]] \
   && [ "$(readlink "$pkgi_root/docs/Packages/fixpkg::extra.md")" = "$pkgi_decoy" ] \
   && grep -q 'fixpkg::extra' "$pkgi_root/installed"; then
    pkgi_pass "a refresh refuses to unlink a recorded link that was repointed"
else pkgi_fail "refresh over a repointed link" "$pkgi_out"; fi
ln -sfn "$pkgi_pkg/docs/Packages/extra.md" "$pkgi_root/docs/Packages/fixpkg::extra.md"
rm -f "$pkgi_decoy"
# back to the checkout as first installed; a link deleted by hand comes back too
mv "$pkgi_src/lesson.kept" "$pkgi_pkg/docs/Tutorials/lesson.md"
sed -i 's/0\.4/0.3/' "$pkgi_pkg/package.info"
rm "$pkgi_bin/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
pkgi_man=$(cat "$pkgi_root/installed")
if [[ "$pkgi_out" == *"lesson  -> tutorial fixpkg::lesson"* \
   && "$pkgi_out" == *"command -> $pkgi_bin/fixpkg"* \
   && "$pkgi_out" == *"unlink   $pkgi_root/docs/Packages/fixpkg::extra.md"* ]] \
   && [ "$(readlink "$pkgi_bin/fixpkg")" = "$pkgi_pkg/bin/fixpkg" ] \
   && [ "$(readlink "$pkgi_root/docs/Tutorials/fixpkg::lesson.md")" = "$pkgi_pkg/docs/Tutorials/lesson.md" ] \
   && [ ! -e "$pkgi_root/docs/Packages/fixpkg::extra.md" ] && [ ! -L "$pkgi_root/docs/Packages/fixpkg::extra.md" ] \
   && [ "$(printf '%s\n' "$pkgi_man" | grep -c '^fixpkg	')" = "5" ] \
   && [[ "$pkgi_man" == *"fixpkg	package	$pkgi_pkg	local	0.3"* ]]; then
    pkgi_pass "a refresh restores a recorded link deleted by hand, and undoes the rest"
else pkgi_fail "refresh back" "$pkgi_out $pkgi_man"; fi
# answering n changes nothing
rm "$pkgi_bin/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_src" "require pkg.fs
pkg-install fixpkg
n")
if [[ "$pkgi_out" == *"Refresh? (y/n)"* && "$pkgi_out" == *"Nothing done."* ]] && [ ! -L "$pkgi_bin/fixpkg" ]; then
    pkgi_pass "a refresh declined changes nothing"
else pkgi_fail "refresh declined" "$pkgi_out"; fi
pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg" >/dev/null
# the same name from a DIFFERENT checkout is not a refresh
cp -r "$pkgi_pkg" "$pkgi_src/fixcopy"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixcopy")
if [[ "$pkgi_out" == *"fixpkg is already installed, from $pkgi_pkg"* && "$pkgi_out" == *"pkg-remove it first"* ]] \
   && [ "$(readlink "$pkgi_root/lib/fixpkg")" = "$pkgi_pkg/src" ]; then
    pkgi_pass "the same name from another checkout is refused, not refreshed"
else pkgi_fail "install over another checkout's package" "$pkgi_out"; fi
rm -rf "$pkgi_src/fixcopy"

# --- remove ----------------------------------------------------------------
# A manifest line moved outside the package root: the SHAPE check. The link it
# now names is a real link to the real target, so only the location says no.
pkgi_victim="$(mktemp -d)"; ln -s "$pkgi_pkg/src" "$pkgi_victim/fixpkg"
sed -i "s|	$pkgi_root/lib/fixpkg	|	$pkgi_victim/fixpkg	|" "$pkgi_root/installed"
pkgi_out=$(pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg")
if [[ "$pkgi_out" == *"is not in the directory install uses"* ]] && [ -L "$pkgi_victim/fixpkg" ] \
   && [ -L "$pkgi_root/docs/Packages/fixpkg::words.md" ]; then
    pkgi_pass "remove refuses a recorded path outside the install directories, deleting nothing"
else pkgi_fail "manifest pointing outside the root" "$pkgi_out"; fi
sed -i "s|	$pkgi_victim/fixpkg	|	$pkgi_root/lib/fixpkg	|" "$pkgi_root/installed"
rm -rf "$pkgi_victim"
# The link retargeted since install: the IDENTITY check.
ln -sfn /etc "$pkgi_root/lib/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg")
if [[ "$pkgi_out" == *"no longer points where it did"* ]] && [ -L "$pkgi_root/lib/fixpkg" ]; then
    pkgi_pass "remove refuses a link that no longer points where it was recorded"
else pkgi_fail "retargeted link" "$pkgi_out"; fi
# A real directory standing where the link was: never followed, never deleted.
rm "$pkgi_root/lib/fixpkg"; mkdir "$pkgi_root/lib/fixpkg"; : > "$pkgi_root/lib/fixpkg/keep"
pkgi_out=$(pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg")
if [[ "$pkgi_out" == *"is not a symlink"* ]] && [ -f "$pkgi_root/lib/fixpkg/keep" ]; then
    pkgi_pass "remove refuses a real directory where a link was recorded"
else pkgi_fail "directory in place of a link" "$pkgi_out"; fi
# A recorded link that is simply gone is not a mismatch -- an interrupted
# install leaves exactly this, and remove is how it is undone.
rm -rf "$pkgi_root/lib/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg")
if [[ "$pkgi_out" == *"(already gone)"* && "$pkgi_out" == *"fixpkg removed."* ]] \
   && [ ! -e "$pkgi_bin/fixpkg" ] && [ ! -L "$pkgi_root/docs/Packages/fixpkg::words.md" ] \
   && [ ! -s "$pkgi_root/installed" ] \
   && [ -f "$pkgi_pkg/bin/fixpkg" ] && [ -f "$pkgi_pkg/docs/Packages/words.md" ]; then
    pkgi_pass "remove unlinks the rest, empties the manifest, and the checkout is untouched"
else pkgi_fail "remove" "$pkgi_out $(find "$pkgi_root" "$pkgi_bin")"; fi
pkgi_out=$(pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg")
if [[ "$pkgi_out" == *"fixpkg is not installed"* ]]; then
    pkgi_pass "removing what the manifest does not know is refused"
else pkgi_fail "remove unknown" "$pkgi_out"; fi

# --- what install will not do ----------------------------------------------
# A hand-made link to the SAME place is adopted (that is how a layout that
# predates pkg.fs becomes a recorded one); one to a DIFFERENT place is not.
ln -s "$pkgi_pkg/src" "$pkgi_root/lib/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"(already there, adopting it)"* && "$pkgi_out" == *"fixpkg installed."* ]] \
   && grep -q "^fixpkg	lib	" "$pkgi_root/installed"; then
    pkgi_pass "a hand-made link to the same target is adopted and recorded"
else pkgi_fail "adopt" "$pkgi_out"; fi
pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg" >/dev/null
ln -s /etc "$pkgi_root/lib/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"already exists and points elsewhere"* ]] \
   && [ "$(readlink "$pkgi_root/lib/fixpkg")" = "/etc" ] && [ ! -s "$pkgi_root/installed" ]; then
    pkgi_pass "a link to somewhere else is refused and left alone"
else pkgi_fail "foreign link" "$pkgi_out"; fi
rm "$pkgi_root/lib/fixpkg"
# The command directory is the one place install writes outside its root, and
# a name there can belong to anything.
printf 'not ours\n' > "$pkgi_bin/fixpkg"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install fixpkg")
if [[ "$pkgi_out" == *"already exists and is not a link"* ]] \
   && [ "$(cat "$pkgi_bin/fixpkg")" = "not ours" ] && [ ! -s "$pkgi_root/installed" ]; then
    pkgi_pass "a taken command name is refused, and nothing was recorded"
else pkgi_fail "taken command" "$pkgi_out"; fi
rm "$pkgi_bin/fixpkg"
# A name is validated on READ: it is spliced into <root>/lib/<name>, so a name
# shaped like a path would land outside the root.
mkdir -p "$pkgi_src/evil/src"; : > "$pkgi_src/evil/src/e.fs"
printf 'Package: ../../escape\nEntry: src/e.fs\n' > "$pkgi_src/evil/package.info"
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
pkg-install evil")
if [[ "$pkgi_out" == *"needs a Package: name of lowercase letters, digits and dashes"* ]] \
   && [ ! -e "$pkgi_src/escape" ] && [ ! -e "$pkgi_root/escape" ]; then
    pkgi_pass "a path-shaped package name is refused"
else pkgi_fail "bad name" "$pkgi_out"; fi
# A docs directory with more names than the listing buffer holds is refused --
# and refused AFTER the pipe that listed it is closed. The descriptor count of
# the BasicForth process is taken before and after, in one session: an abort
# from inside the read loop leaves the pipe's read end open, and the second
# count comes back one higher.
mkdir -p "$pkgi_src/manypg/src" "$pkgi_src/manypg/docs/Packages"; : > "$pkgi_src/manypg/src/m.fs"
printf 'Package: manypg\nEntry: src/m.fs\n' > "$pkgi_src/manypg/package.info"
pkgi_long=$(printf 'a%.0s' $(seq 1 210))
for pkgi_i in $(seq 10 29); do : > "$pkgi_src/manypg/docs/Packages/$pkgi_long-$pkgi_i.md"; done
pkgi_out=$(pkgi_run "$pkgi_src" "$pkgi_yes
sh ls /proc/\$PPID/fd | wc -l
pkg-install manypg
sh ls /proc/\$PPID/fd | wc -l")
pkgi_fds=$(printf '%s\n' "$pkgi_out" | grep -E '^[0-9]+$' | tr '\n' ' ')
read -r pkgi_fd1 pkgi_fd2 pkgi_fd3 <<< "$pkgi_fds"
if [[ "$pkgi_out" == *"too many files in one docs directory"* ]] \
   && [ -n "$pkgi_fd2" ] && [ -z "$pkgi_fd3" ] && [ "$pkgi_fd1" = "$pkgi_fd2" ] \
   && [ ! -e "$pkgi_root/lib/manypg" ]; then
    pkgi_pass "a docs directory too big to list is refused, with the listing pipe closed"
else pkgi_fail "too many pages (descriptors before/after: $pkgi_fds)" "$pkgi_out"; fi
# The prompt is real: n does nothing, y proceeds, and pkg-yes is not needed.
pkgi_out=$(pkgi_run "$pkgi_src" 'require pkg.fs
pkg-install fixpkg
n')
if [[ "$pkgi_out" == *"Install? (y/n) n"* && "$pkgi_out" == *"Nothing done."* ]] \
   && [ ! -e "$pkgi_root/lib/fixpkg" ] && [ ! -s "$pkgi_root/installed" ]; then
    pkgi_pass "answering n installs nothing"
else pkgi_fail "answer n" "$pkgi_out"; fi
pkgi_out=$(pkgi_run "$pkgi_src" 'require pkg.fs
pkg-install fixpkg
y')
if [[ "$pkgi_out" == *"fixpkg installed."* ]] && [ -L "$pkgi_root/lib/fixpkg" ]; then
    pkgi_pass "answering y installs"
else pkgi_fail "answer y" "$pkgi_out"; fi
# ...and with lib/ already on the search path, install ends by running deps
# on the entry file, by the name you would type
if [[ "$pkgi_out" == *"fixpkg/fixpkg.fs: all 1 requirement met."* ]]; then
    pkgi_pass "install ends with the entry file's deps verdict"
else pkgi_fail "deps verdict after install" "$pkgi_out"; fi
# ~ is expanded by pkg-install itself, since every path is quoted past the shell
pkgi_run "$pkgi_cwd" "$pkgi_yes
pkg-remove fixpkg" >/dev/null
pkgi_out=$( cd "$pkgi_cwd" && printf '%s\npkg-install ~/fixpkg\n' "$pkgi_yes" \
      | HOME="$pkgi_src" BASICFORTH_PACKAGES="$pkgi_root" BASICFORTH_BIN="$pkgi_bin" \
        BASICFORTH_PATH="$FORTH_LIB" timeout 30 $pkgi_forth 2>&1 )
if [[ "$pkgi_out" == *"fixpkg installed."* ]] && [ -L "$pkgi_root/lib/fixpkg" ]; then
    pkgi_pass "a ~/ path is expanded"
else pkgi_fail "tilde" "$pkgi_out"; fi

# --- packages --------------------------------------------------------------
# The listing takes WHAT is installed from the manifest and what each package
# says about itself from its own package.info, read at the moment of asking.
# Its own roots, so the order and the column width below do not depend on
# what the checks above left installed.
pkgl_root="$(mktemp -d)"; pkgl_bin="$(mktemp -d)"; pkgl_src="$(mktemp -d)"
pkgl_mk() {                         # name  description (a printf format)
    mkdir -p "$pkgl_src/$1/src"
    { printf 'Package: %s\nVersion: 1.4\nEntry: src/%s.fs\n' "$1" "$1"
      printf 'Homepage: https://example.invalid/%s\nDescription: ' "$1"
      printf "$2"; printf '\n'; } > "$pkgl_src/$1/package.info"
    printf ': %s-word ;\n' "$1" > "$pkgl_src/$1/src/$1.fs"
}
pkgl_run() {
    ( cd "$pkgl_src" && printf '%s\n' "$1" \
      | BASICFORTH_PACKAGES="$pkgl_root" BASICFORTH_BIN="$pkgl_bin" \
        BASICFORTH_PATH="$FORTH_LIB" \
        timeout 30 $pkgi_forth 2>&1 | sed '/^> /d; /^>$/d' )
}
pkgl_out=$(pkgl_run 'require pkg.fs
packages')
if [[ "$pkgl_out" == *"No packages installed."* ]]; then
    pkgi_pass "packages on an empty root says nothing is installed"
else pkgi_fail "packages, nothing installed" "$pkgl_out"; fi
# Two packages. The first carries a page, a lesson and a command; the second
# has a longer name, which sets the column, and a description holding a
# terminal escape sequence.
pkgl_mk ab 'first: the short one'
mkdir -p "$pkgl_src/ab/docs/Packages" "$pkgl_src/ab/docs/Tutorials" "$pkgl_src/ab/bin"
printf '# Ab\n\n## ab-word ( -- )\nNothing.\n' > "$pkgl_src/ab/docs/Packages/words.md"
printf '# Ablesson\n\n## Step 1\nType ab-word.\n' > "$pkgl_src/ab/docs/Tutorials/lesson.md"
printf '#!/usr/bin/env basicforth\nbye\n' > "$pkgl_src/ab/bin/ab"; chmod +x "$pkgl_src/ab/bin/ab"
pkgl_mk longer-name 'red \033[31malert'
pkgl_run "$pkgi_yes
pkg-install ab
pkg-install longer-name" > /dev/null
pkgl_out=$(pkgl_run 'require pkg.fs
packages')
if [[ "$pkgl_out" == *"local:"$'\n'"  ab           installed  first: the short one"$'\n'"  longer-name  installed  red ?[31malert"* ]] \
   && [ "$(printf '%s\n' "$pkgl_out" | grep -c '^local:$')" = "1" ]; then
    pkgi_pass "packages lists each one under its source, names in one column"
else pkgi_fail "packages listing" "$pkgl_out"; fi
# A description is someone else's text. It does not get to drive the terminal.
if [[ "$pkgl_out" != *$'\033'* ]]; then
    pkgi_pass "an escape sequence in a description is not sent to the terminal"
else pkgi_fail "escape sequence reached the output" "$pkgl_out"; fi
pkgl_out=$(pkgl_run 'require pkg.fs
packages ab')
if [[ "$pkgl_out" == *"ab                  local"$'\n'"  first: the short one"$'\n'"  version  1.4"$'\n'"  home     https://example.invalid/ab"$'\n'"  from     $pkgl_src/ab"$'\n'"  use      require ab/ab.fs"* \
   && "$pkgl_out" == *"  page     help ab::words"* \
   && "$pkgl_out" == *"  lesson   tutorial ab::lesson"* \
   && "$pkgl_out" == *"  run      ab"$'\n'* \
   && "$pkgl_out" == *"  installed"* ]]; then
    pkgi_pass "packages <name> shows one package, its links as what you would type"
else pkgi_fail "packages detail" "$pkgl_out"; fi
pkgl_out=$(pkgl_run 'require pkg.fs
packages nosuch
packages ../x')
if [[ "$pkgl_out" == *"packages: nosuch is not installed"* \
   && "$pkgl_out" == *"packages: not a package name: ../x"* ]]; then
    pkgi_pass "packages <name> says so for an unknown name and for a malformed one"
else pkgi_fail "packages, unknown and malformed names" "$pkgl_out"; fi
# A checkout edited since it was installed. pkg-install would refuse this
# package.info (a version too long to store); the listing must not stop on
# it, must go on to the package after it, and must keep the name the manifest
# has -- that is the name pkg-remove will take.
printf 'Package: zzz\nVersion: %s\nEntry: src/ab.fs\nDescription: edited since\n' \
    "$(printf 'v%.0s' $(seq 1 100))" > "$pkgl_src/ab/package.info"
pkgl_out=$(pkgl_run 'require pkg.fs
packages')
if [[ "$pkgl_out" == *"  ab           installed  edited since"$'\n'"  longer-name  installed  "* \
   && "$pkgl_out" != *"zzz"* && "$pkgl_out" != *"too long"* ]]; then
    pkgi_pass "a package.info install would refuse does not stop the listing"
else pkgi_fail "packages over an edited package.info" "$pkgl_out"; fi
# The checkout's package.info gone altogether: said, not fatal.
rm "$pkgl_src/ab/package.info"
pkgl_out=$(pkgl_run 'require pkg.fs
packages
packages ab')
if [[ "$pkgl_out" == *"  ab           installed  (no package.info in $pkgl_src/ab)"$'\n'"  longer-name  installed  "* \
   && "$pkgl_out" == *"ab                  local"$'\n'"  (no package.info in $pkgl_src/ab)"$'\n'"  from     $pkgl_src/ab"$'\n'"  page     help ab::words"* ]]; then
    pkgi_pass "a missing package.info is reported in place, in both views"
else pkgi_fail "packages with package.info gone" "$pkgl_out"; fi
rm -rf "$pkgl_root" "$pkgl_bin" "$pkgl_src"

# --- sources: add-source, sources, install by name ------------------------
# A source is a git repository holding a file called packages, and each entry names a
# package's own repository and a full commit id. Everything here is a
# throwaway repository on disk, so nothing touches the network. What a source
# says is remote data: a bad name, address or commit id must not be offered,
# and an address in git's command-running form must never reach git.
if ! command -v git >/dev/null 2>&1; then
    printf "  ${YELLOW}SKIP${NC}  sources (git is not installed)\n"
else
pks_root="$(mktemp -d)"; pks_bin="$(mktemp -d)"; pks_w="$(mktemp -d)"; pks_cwd="$(mktemp -d)"
pks_git() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
pks_run() {
    ( cd "${2:-$pks_cwd}" && printf '%s\n' "$1" \
      | BASICFORTH_PACKAGES="$pks_root" BASICFORTH_BIN="$pks_bin" BASICFORTH_PATH="$FORTH_LIB" \
        timeout 60 $pkgi_forth 2>&1 | sed '/^> /d; /^>$/d' )
}
# the package's own repository: two commits, so the pin can be told from the tip
mkdir -p "$pks_w/gx/src" "$pks_w/gx/docs/Packages" "$pks_w/gx/bin"
( cd "$pks_w/gx" && pks_git init -q \
  && printf 'Package: gx\nVersion: 1.0\nDescription: from package.info\nEntry: src/gx.fs\n' > package.info \
  && printf ': gx-hi ." gx one" cr ;\n' > src/gx.fs \
  && printf '# Gx\n\n## gx-hi ( -- )\nHi.\n' > docs/Packages/words.md \
  && printf '#!/bin/sh\n' > bin/gx && chmod +x bin/gx \
  && pks_git add -A && pks_git commit -qm one \
  && printf ': gx-hi ." gx two" cr ;\n' > src/gx.fs && pks_git commit -qam two )
pks_sha1=$(git -C "$pks_w/gx" rev-parse HEAD~1); pks_sha2=$(git -C "$pks_w/gx" rev-parse HEAD)
pks_manifest() {                    # the commit gx is pinned at
    cat > "$pks_w/src/packages" <<PKSEOF
# a source
Package:     gx
Description: A test package, as the source describes it
Version:     1.0
Repo:        $pks_w/gx
Commit:      $1

Package:     shortsha
Repo:        $pks_w/gx
Commit:      abc123

Package:     evil
Repo:        ext::sh -c touch%20$pks_w/PWNED
Commit:      $pks_sha1

Package:     misnamed
Description: Its repository calls itself gx
Repo:        $pks_w/gx
Commit:      $pks_sha2
PKSEOF
    ( cd "$pks_w/src" && pks_git add -A && pks_git commit -qm "pin $1" )
}
mkdir -p "$pks_w/src" && ( cd "$pks_w/src" && pks_git init -q ) && pks_manifest "$pks_sha1"

pks_out=$(pks_run "require pkg.fs
sources
add-source test $pks_w/src
n
sources")
if [[ "$pks_out" == *"No sources."*"decision to trust it"*"Add test? (y/n) n"*"Nothing done."*"No sources."* ]] \
   && [ ! -e "$pks_root/sources" ] && [ ! -e "$pks_root/index/test" ]; then
    pkgi_pass "add-source says what trusting a source means, and n adds nothing"
else pkgi_fail "add-source declined" "$pks_out"; fi
pks_out=$(pks_run "$pkgi_yes
add-source test $pks_w/src
sources
.s")
if [[ "$pks_out" == *"test: 2 packages."*"2 more passed over"*"  test  $pks_w/src"*"<0>"* ]] \
   && [ "$(cat "$pks_root/sources")" = "test	$pks_w/src" ] && [ ! -e "$pks_w/PWNED" ]; then
    pkgi_pass "add-source fetches the manifest, counts what it accepts, and records the source"
else pkgi_fail "add-source" "$pks_out"; fi
pks_out=$(pks_run "require pkg.fs
packages
packages gx
packages evil")
if [[ "$pks_out" == *"test:"$'\n'"  gx                   A test package, as the source describes it"$'\n'"  misnamed             Its repository"* \
   && "$pks_out" != *"shortsha"* && "$pks_out" != *"  evil"* \
   && "$pks_out" == *"gx                  test"$'\n'"  A test package, as the source describes it"$'\n'"  version  1.0"$'\n'"  repo     $pks_w/gx"$'\n'"  commit   $pks_sha1"$'\n'"  not installed"* \
   && "$pks_out" == *"packages: evil is not installed, and no source offers it"* ]]; then
    pkgi_pass "packages lists what a source offers, and never an entry that failed its checks"
else pkgi_fail "packages with a source" "$pks_out"; fi

# install by name: the clone is AT the pinned commit, not the tip
pks_clone="$pks_root/packages/gx/$pks_sha1"
pks_out=$(pks_run "require pkg.fs
pkg-install gx
n")
if [[ "$pks_out" == *"From test, pinned at ${pks_sha1:0:8}."*"clone   -> $pks_clone"*"Install? (y/n) n"*"Nothing done."* ]] \
   && [ ! -e "$pks_root/packages/gx" ] && [ ! -s "$pks_root/installed" ] && [ ! -e "$pks_root/lib/gx" ]; then
    pkgi_pass "install by name fetches, shows the plan, and n leaves no clone behind"
else pkgi_fail "install by name declined" "$pks_out $(ls -R "$pks_root/packages" 2>&1)"; fi
pks_out=$(pks_run "$pkgi_yes
pkg-install gx
.s")
pks_man=$(cat "$pks_root/installed" 2>/dev/null)
if [[ "$pks_out" == *"clone   -> $pks_clone"*"lib     -> $pks_root/lib/gx"*"page    -> help gx::words"*"command -> $pks_bin/gx"*"gx installed."*"<0>"* ]] \
   && [ "$(git -C "$pks_clone" rev-parse HEAD)" = "$pks_sha1" ] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_clone/src" ] \
   && [ "$(readlink "$pks_bin/gx")" = "$pks_clone/bin/gx" ] \
   && [[ "$pks_man" == *"gx	package	$pks_clone	test	1.0"* ]] \
   && [[ "$pks_man" == *"gx	clone	$pks_clone	$pks_w/gx"* ]]; then
    pkgi_pass "pkg-install <name> clones at the pinned commit, links it, and records both"
else pkgi_fail "install by name" "$pks_out $pks_man"; fi
pks_out=$(pks_run "require gx/gx.fs
gx-hi
require pkg.fs
packages
packages gx")
if [[ "$pks_out" == *"gx one"* && "$pks_out" != *"gx two"* \
   && "$pks_out" == *"  gx        installed  A test package"* \
   && "$pks_out" == *"gx                  test"$'\n'"  from package.info"*"  repo     $pks_w/gx"$'\n'"  commit   $pks_sha1"*"  run      gx"$'\n'"  installed"* ]]; then
    pkgi_pass "the installed package is the pinned tree, and packages shows where it came from"
else pkgi_fail "using a package installed by name" "$pks_out"; fi
# installed from a source: neither the name nor the clone's own path reinstalls it
pks_out=$(pks_run "$pkgi_yes
pkg-install gx
pkg-install $pks_clone")
if [[ "$pks_out" == *"gx is already installed, from source test"*"upgrade moves it to a newer commit"*"gx is already installed, from source test"*"pkg-remove it first"* ]] \
   && [ "$(grep -c '^gx	' "$pks_root/installed")" = "5" ]; then
    pkgi_pass "a package installed from a source is not reinstalled or refreshed in place"
else pkgi_fail "reinstall from a source" "$pks_out"; fi
# the source moves its pin: add-source again refetches, and the listing says outdated
pks_manifest "$pks_sha2"
pks_out=$(pks_run "$pkgi_yes
add-source test $pks_w/src
packages")
if [[ "$pks_out" == *"Refetching test..."*"test: 2 packages."* && "$pks_out" != *"decision to trust"* \
   && "$pks_out" == *"  gx        outdated   A test package"* ]] \
   && [ "$(wc -l < "$pks_root/sources")" = "1" ]; then
    pkgi_pass "add-source on a known source refetches without asking, and a moved pin shows as outdated"
else pkgi_fail "refetch" "$pks_out"; fi
pks_out=$(pks_run "$pkgi_yes
add-source test $pks_w/elsewhere
add-source bad ext::sh
add-source Bad/Name $pks_w/src
add-source local $pks_w/src
add-source nosrc $pks_w/gx
sources")
if [[ "$pks_out" == *"test is already a source, at another address"* \
   && "$pks_out" == *"not an address this accepts: ext::sh"* \
   && "$pks_out" == *"not a source name: Bad/Name"* \
   && "$pks_out" == *"already means this machine"* \
   && "$pks_out" == *"has no \`packages\` file"* ]] \
   && [ "$(cat "$pks_root/sources")" = "test	$pks_w/src" ] && [ "$(ls "$pks_root/index")" = "test" ]; then
    pkgi_pass "add-source refuses a changed address, a command-shaped one, bad names, and a non-source"
else pkgi_fail "add-source refusals" "$pks_out $(ls "$pks_root/index")"; fi

# remove: the clone is the one recursive delete, so it must be where install
# puts one. Swap packages/ for a link to a directory holding the same shape.
pks_victim="$(mktemp -d)"; mkdir -p "$pks_victim/gx/$pks_sha1"; : > "$pks_victim/gx/$pks_sha1/keep"
mv "$pks_root/packages" "$pks_root/packages.real"; ln -s "$pks_victim" "$pks_root/packages"
pks_out=$(pks_run "$pkgi_yes
pkg-remove gx")
if [[ "$pks_out" == *"pkg-remove: $pks_clone is not a clone install would have made"* ]] \
   && [ -e "$pks_victim/gx/$pks_sha1/keep" ] && [ -L "$pks_root/lib/gx" ] \
   && [ "$(grep -c '^gx	' "$pks_root/installed")" = "5" ]; then
    pkgi_pass "remove refuses to delete a clone reached through a link, deleting nothing"
else pkgi_fail "remove through a linked packages/" "$pks_out"; fi
rm "$pks_root/packages"; mv "$pks_root/packages.real" "$pks_root/packages"; rm -rf "$pks_victim"
pks_out=$(pks_run "$pkgi_yes
pkg-remove gx
packages")
if [[ "$pks_out" == *"delete   $pks_clone"*"unlink   $pks_root/lib/gx"*"gx removed."* \
   && "$pks_out" == *"  gx                   A test package"* ]] \
   && [ ! -e "$pks_root/packages/gx" ] && [ ! -L "$pks_root/lib/gx" ] && [ ! -L "$pks_bin/gx" ] \
   && [ ! -L "$pks_root/docs/Packages/gx::words.md" ] && [ ! -s "$pks_root/installed" ]; then
    pkgi_pass "pkg-remove unlinks a package installed by name and deletes its clone"
else pkgi_fail "remove a package installed by name" "$pks_out"; fi
# the repository at the pinned commit must be the package the source named
pks_out=$(pks_run "$pkgi_yes
pkg-install misnamed
pkg-install nosuch")
if [[ "$pks_out" == *"the repository calls itself gx, not misnamed"*"the source and the package disagree"* \
   && "$pks_out" == *"there is no directory nosuch here, and no source offers a package by that name"* ]] \
   && [ ! -e "$pks_root/packages/misnamed" ] && [ ! -s "$pks_root/installed" ]; then
    pkgi_pass "a package that is not what the source called it is refused, and its clone removed"
else pkgi_fail "misnamed package" "$pks_out $(ls "$pks_root/packages" 2>&1)"; fi
# a bare name that is ALSO a package directory right here means the directory
mkdir -p "$pks_cwd/near" && cp -r "$pks_w/gx" "$pks_cwd/near/gx" && rm -rf "$pks_cwd/near/gx/.git"
pks_out=$(pks_run "$pkgi_yes
pkg-install gx" "$pks_cwd/near")
if [[ "$pks_out" == *"Installing gx from $pks_cwd/near/gx:"$'\n'"  (the local directory here, not the gx that source test offers)"* \
   && "$pks_out" != *"clone "* && "$pks_out" == *"gx installed."* ]] \
   && grep -q "^gx	package	$pks_cwd/near/gx	local	" "$pks_root/installed" \
   && [ ! -e "$pks_root/packages/gx" ]; then
    pkgi_pass "a package directory of that name here wins, and the plan says which source it hides"
else pkgi_fail "local directory against a source" "$pks_out"; fi
pks_out=$(pks_run "$pkgi_yes
pkg-install gx
packages
pkg-remove gx")
if [[ "$pks_out" == *"gx is already installed, from $pks_cwd/near/gx"*"pkg-install that directory to refresh it"* \
   && "$pks_out" == *"local:"$'\n'"  gx        installed  from package.info"$'\n'"test:"$'\n'"  gx                   A test package"* ]]; then
    pkgi_pass "a name installed from a directory is not fetched over, and both listings stay distinct"
else pkgi_fail "name install over a local one" "$pks_out"; fi
# two sources offering one name: refused, both named
mkdir -p "$pks_w/src2" && ( cd "$pks_w/src2" && pks_git init -q \
  && printf 'Package: gx\nDescription: The other gx\nRepo: %s\nCommit: %s\n' "$pks_w/gx" "$pks_sha1" > packages \
  && pks_git add -A && pks_git commit -qm two )
pks_out=$(pks_run "$pkgi_yes
add-source second $pks_w/src2
pkg-install gx
packages gx")
if [[ "$pks_out" == *"second: 1 package."* \
   && "$pks_out" == *"gx is offered by more than one source: test second"*"not built yet"* \
   && "$pks_out" == *"gx                  test"*"gx                  second"$'\n'"  The other gx"* ]] \
   && [ ! -e "$pks_root/packages/gx" ]; then
    pkgi_pass "a name two sources offer is refused with both named, and packages shows each"
else pkgi_fail "one name, two sources" "$pks_out"; fi
# installed from a source that then drops it: still listed
sed -i '/^second	/d' "$pks_root/sources"; rm -rf "$pks_root/index/second"
pks_run "$pkgi_yes
pkg-install gx" >/dev/null
printf 'Package: unrelated\nRepo: %s\nCommit: %s\n' "$pks_w/gx" "$pks_sha1" > "$pks_w/src/packages"
( cd "$pks_w/src" && pks_git commit -qam "drop gx" )
pks_out=$(pks_run "$pkgi_yes
add-source test $pks_w/src
packages
pkg-remove gx")
if [[ "$pks_out" == *"test:"$'\n'"  unrelated  "*"no longer offered by a source:"$'\n'"  gx         installed  from package.info"*"gx removed."* ]] \
   && [ ! -e "$pks_root/packages/gx" ]; then
    pkgi_pass "a package its source has dropped stays in the listing, and can still be removed"
else pkgi_fail "installed but no longer offered" "$pks_out"; fi
# refresh, upgrade, rollback. A third commit drops one page, adds another and
# changes the version, so a move between commits has links to make and unmake.
( cd "$pks_w/gx" && printf 'Package: gx\nVersion: 3.0\nDescription: from package.info\nEntry: src/gx.fs\n' > package.info \
  && printf ': gx-hi ." gx three" cr ;\n' > src/gx.fs \
  && printf '# More\n\n## gx-more ( -- )\nMore.\n' > docs/Packages/more.md \
  && git rm -q docs/Packages/words.md && pks_git add -A && pks_git commit -qm three )
pks_sha3=$(git -C "$pks_w/gx" rev-parse HEAD)
pks_c1="$pks_root/packages/gx/$pks_sha1"; pks_c2="$pks_root/packages/gx/$pks_sha2"; pks_c3="$pks_root/packages/gx/$pks_sha3"
pks_manifest "$pks_sha1"
pks_run "$pkgi_yes
add-source test $pks_w/src
pkg-install gx" >/dev/null
pks_out=$(pks_run "$pkgi_yes
upgrade
upgrade gx
rollback gx
upgrade nosuch
upgrade Bad/Name")
if [[ "$pks_out" == *"Nothing to upgrade.  (refresh fetches the latest lists.)"*"gx is up to date, at ${pks_sha1:0:8}."*"gx has no earlier version kept"*"upgrade: nosuch is not installed"*"not a package name: Bad/Name"* ]] \
   && [ "$(ls "$pks_root/packages/gx")" = "$pks_sha1" ]; then
    pkgi_pass "upgrade and rollback with nothing to do say so, and change nothing"
else pkgi_fail "upgrade with nothing to do" "$pks_out"; fi
# the source moves its pin. upgrade reads the list on THIS machine, so until
# refresh has run there is still nothing to upgrade.
pks_manifest "$pks_sha3"
pks_out=$(pks_run "$pkgi_yes
upgrade
refresh
packages")
if [[ "$pks_out" == *"Nothing to upgrade."*"Refetching test..."*"test: 2 packages."*"  gx        outdated   A test package"* \
   && "$pks_out" != *"decision to trust"* && "$pks_out" != *"Upgrading"* ]] \
   && [ ! -e "$pks_c3" ] && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c1/src" ]; then
    pkgi_pass "upgrade does not fetch the lists; refresh does, and touches nothing installed"
else pkgi_fail "refresh" "$pks_out"; fi
pks_out=$(pks_run "require pkg.fs
upgrade gx
n")
if [[ "$pks_out" == *"Fetching $pks_w/gx ..."$'\n'"Upgrading gx:"$'\n'"  commit   ${pks_sha1:0:8} -> ${pks_sha3:0:8}"$'\n'"  version  1.0 -> 3.0"$'\n'"  clone   -> $pks_c3"$'\n'"  page    -> help gx::more"$'\n'"  unlink   $pks_root/docs/Packages/gx::words.md"$'\n'"  kept     $pks_c1"$'\n'"Upgrade? (y/n) n"*"Nothing done."* ]] \
   && [ ! -e "$pks_c3" ] && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c1/src" ] \
   && [ "$(grep -c '^gx	' "$pks_root/installed")" = "5" ]; then
    pkgi_pass "upgrade shows only what moves, and answering n removes the fetched clone"
else pkgi_fail "upgrade declined" "$pks_out"; fi
# the record is checked against the disk before anything is fetched or moved
ln -sfn "$pks_w" "$pks_root/lib/gx"
pks_out=$(pks_run "$pkgi_yes
upgrade gx")
pks_ok=1
[[ "$pks_out" == *"upgrade: $pks_root/lib/gx no longer points where it did"* && "$pks_out" != *"Fetching"* ]] || pks_ok=0
ln -sfn "$pks_c1/src" "$pks_root/lib/gx"
pks_victim="$(mktemp -d)"; mkdir -p "$pks_victim/gx/$pks_sha1"; : > "$pks_victim/gx/$pks_sha1/keep"
mv "$pks_root/packages" "$pks_root/packages.real"; ln -s "$pks_victim" "$pks_root/packages"
pks_out2=$(pks_run "$pkgi_yes
upgrade gx")
[[ "$pks_out2" == *"upgrade: $pks_c1 is not a clone install would have made"* && "$pks_out2" != *"Fetching"* ]] || pks_ok=0
[ "$(ls "$pks_victim/gx")" = "$pks_sha1" ] && [ -e "$pks_victim/gx/$pks_sha1/keep" ] || pks_ok=0
rm "$pks_root/packages"; mv "$pks_root/packages.real" "$pks_root/packages"; rm -rf "$pks_victim"
if [ "$pks_ok" = 1 ] && [ "$(grep -c '^gx	' "$pks_root/installed")" = "5" ]; then
    pkgi_pass "upgrade refuses a repointed link and a linked packages/, before fetching anything"
else pkgi_fail "upgrade against a record that does not match the disk" "$pks_out $pks_out2"; fi
pks_out=$(pks_run "$pkgi_yes
upgrade
packages
packages gx")
pks_man=$(cat "$pks_root/installed")
if [[ "$pks_out" == *"1 package to upgrade: gx"*"Upgrading gx:"*"gx upgraded."$'\n'"  rollback gx"*"to go back to ${pks_sha1:0:8}"* \
   && "$pks_out" == *"  gx        installed  A test package"* \
   && "$pks_out" == *"  commit   $pks_sha3"*"  page     help gx::more"*"  kept     $pks_sha1  (rollback returns to it)"* ]] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c3/src" ] && [ "$(readlink "$pks_bin/gx")" = "$pks_c3/bin/gx" ] \
   && [ -L "$pks_root/docs/Packages/gx::more.md" ] && [ ! -L "$pks_root/docs/Packages/gx::words.md" ] \
   && [[ "$pks_man" == *"gx	package	$pks_c3	test	3.0"*"gx	clone	$pks_c3	$pks_w/gx"*"gx	kept	$pks_c1	$pks_w/gx"* ]] \
   && [ -d "$pks_c1" ] && [ "$(git -C "$pks_c3" rev-parse HEAD)" = "$pks_sha3" ] \
   && [[ "$(pks_run "require gx/gx.fs
gx-hi")" == *"gx three"* ]]; then
    pkgi_pass "upgrade moves every link to the new commit, records it, and keeps the old clone"
else pkgi_fail "upgrade" "$pks_out $pks_man"; fi
# an upgrade interrupted after the record was replaced leaves a link still
# leading into the kept clone: that is cleared up, not refused
ln -sfn "$pks_c1/src" "$pks_root/lib/gx"
pks_out=$(pks_run "$pkgi_yes
rollback gx
upgrade gx")
if [[ "$pks_out" == *"gx rolled back to ${pks_sha1:0:8}."*"gx upgraded."* && "$pks_out" != *"no longer points"* ]] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c3/src" ] \
   && [[ "$(cat "$pks_root/installed")" == *"gx	package	$pks_c3	test	3.0"*"gx	kept	$pks_c1	$pks_w/gx"* ]]; then
    pkgi_pass "a link left pointing into the kept clone is accepted, and a rollback and upgrade put it right"
else pkgi_fail "links left by an interrupted upgrade" "$pks_out"; fi
# rollback is the kept clone, checked to be at the commit it is named for
git -C "$pks_c1" -c advice.detachedHead=false checkout -q --detach "$pks_sha2"
pks_out=$(pks_run "$pkgi_yes
rollback gx")
pks_ok=1
[[ "$pks_out" == *"rollback: the clone is not at the commit it is named for"* ]] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c3/src" ] || pks_ok=0
git -C "$pks_c1" -c advice.detachedHead=false checkout -q --detach "$pks_sha1"
pks_out2=$(pks_run "$pkgi_yes
rollback gx
packages")
pks_man=$(cat "$pks_root/installed")
if [ "$pks_ok" = 1 ] \
   && [[ "$pks_out2" == *"Rolling back gx:"$'\n'"  commit   ${pks_sha3:0:8} -> ${pks_sha1:0:8}"$'\n'"  version  3.0 -> 1.0"$'\n'"  page    -> help gx::words"$'\n'"  unlink   $pks_root/docs/Packages/gx::more.md"$'\n'"  kept     $pks_c3"$'\n'"Roll back? (y/n) y"$'\n'"gx rolled back to ${pks_sha1:0:8}."* \
   && "$pks_out2" == *"to return to ${pks_sha3:0:8}"*"  gx        outdated   A test package"* && "$pks_out2" != *"Fetching"* ]] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c1/src" ] \
   && [ -L "$pks_root/docs/Packages/gx::words.md" ] && [ ! -L "$pks_root/docs/Packages/gx::more.md" ] \
   && [[ "$pks_man" == *"gx	package	$pks_c1	test	1.0"*"gx	kept	$pks_c3	$pks_w/gx"* ]] \
   && [[ "$(pks_run "require gx/gx.fs
gx-hi")" == *"gx one"* ]]; then
    pkgi_pass "rollback returns to the kept clone without fetching, and refuses one at the wrong commit"
else pkgi_fail "rollback" "$pks_out $pks_out2 $pks_man"; fi
# forward again is the kept clone too; then a third commit drops the oldest
pks_out=$(pks_run "$pkgi_yes
upgrade gx")
pks_manifest "$pks_sha2"
pks_out2=$(pks_run "$pkgi_yes
refresh
upgrade gx")
pks_man=$(cat "$pks_root/installed")
if [[ "$pks_out" == *"gx upgraded."* && "$pks_out" != *"Fetching"* && "$pks_out" != *"clone   ->"* \
   && "$pks_out2" == *"  commit   ${pks_sha3:0:8} -> ${pks_sha2:0:8}"*"  kept     $pks_c3"$'\n'"  delete   $pks_c1"$'\n'"Upgrade? (y/n) y"*"gx upgraded."* ]] \
   && [ ! -e "$pks_c1" ] && [ -d "$pks_c3" ] && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c2/src" ] \
   && [[ "$pks_man" == *"gx	package	$pks_c2	test	1.0"*"gx	kept	$pks_c3	$pks_w/gx"* ]] \
   && [ "$(grep -c '	kept	' "$pks_root/installed")" = "1" ]; then
    pkgi_pass "upgrade back onto the kept clone fetches nothing, and an upgrade past it deletes the older one"
else pkgi_fail "upgrade twice" "$pks_out $pks_out2 $pks_man"; fi
# a move that starts from links an interrupted one left on the kept clone,
# and then fails itself partway: the links must still be ones the record
# accepts, or nothing could clear it up. Here the live clone is c2, c3 is
# kept, and the command still leads into c3; the upgrade to c1 deletes c3.
if [ "$(id -u)" != 0 ]; then
ln -sfn "$pks_c3/bin/gx" "$pks_bin/gx"
pks_manifest "$pks_sha1"
chmod a-w "$pks_root/docs/Packages"
pks_out=$(pks_run "$pkgi_yes
refresh
upgrade gx")
chmod u+w "$pks_root/docs/Packages"
pks_out2=$(pks_run "$pkgi_yes
rollback gx")
pks_man=$(cat "$pks_root/installed")
if [[ "$pks_out" == *"upgrade: could not link"* && "$pks_out2" == *"gx rolled back to ${pks_sha2:0:8}."* ]] \
   && [ ! -e "$pks_c3" ] && [ "$(readlink "$pks_bin/gx")" = "$pks_c2/bin/gx" ] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c2/src" ] \
   && [ "$(readlink "$pks_root/docs/Packages/gx::words.md")" = "$pks_c2/docs/Packages/words.md" ] \
   && [[ "$pks_man" == *"gx	package	$pks_c2	test	1.0"*"gx	kept	$pks_c1	$pks_w/gx"* ]]; then
    pkgi_pass "an upgrade that fails partway, begun from stale links, still leaves a package rollback can put right"
else pkgi_fail "upgrade failing partway from stale links" "$pks_out $pks_out2 $pks_man"; fi
else
# Root writes to any directory, so nothing makes the upgrade fail. Do it whole:
# after the rollback, what the tests below start from is the same.
pks_manifest "$pks_sha1"
pks_run "$pkgi_yes
refresh
upgrade gx
rollback gx" >/dev/null
printf "  ${YELLOW}SKIP${NC}  an upgrade that fails partway (needs a directory this user cannot write to, and root can write to any)\n"
fi
rm -rf "$pks_c1"
pks_out=$(pks_run "$pkgi_yes
rollback gx
rollback gx")
if [[ "$pks_out" == *"the earlier version is no longer on disk: $pks_c1"*"the record of it is dropped"*"gx has no earlier version kept"* ]] \
   && ! grep -q '	kept	' "$pks_root/installed" && [ "$(readlink "$pks_root/lib/gx")" = "$pks_c2/src" ] \
   && [ "$(grep -c '^gx	' "$pks_root/installed")" = "5" ]; then
    pkgi_pass "rollback with the kept clone gone says so, and drops only that record"
else pkgi_fail "rollback with nothing kept on disk" "$pks_out"; fi
# refresh: one source that cannot be fetched does not stop the others
printf 'gone\t%s\n' "$pks_w/nowhere" >> "$pks_root/sources"
pks_manifest "$pks_sha3"
pks_out=$(pks_run "$pkgi_yes
refresh
packages" 2>&1)
sed -i '/^gone	/d' "$pks_root/sources"
if [[ "$pks_out" == *"Refetching test..."*"test: 2 packages."*"Refetching gone..."*"refresh: could not fetch $pks_w/nowhere"*"refresh: 1 not refetched"* \
   && "$pks_out" == *"  gx        outdated   A test package"* ]] && [ ! -e "$pks_root/index/gone" ]; then
    pkgi_pass "refresh carries on past a source it cannot fetch, and says how many it missed"
else pkgi_fail "refresh with a source that fails" "$pks_out"; fi
# pkg-remove takes the kept clone too; and a directory install has no pin to move
pks_out=$(pks_run "$pkgi_yes
upgrade gx
pkg-remove gx")
pks_out2=$(pks_run "$pkgi_yes
pkg-install gx
upgrade gx
upgrade
rollback gx
pkg-remove gx" "$pks_cwd/near")
if [[ "$pks_out" == *"gx upgraded."*"  delete   $pks_c3"*"  delete   $pks_c2"*"gx removed."* \
   && "$pks_out2" == *"upgrade: gx is installed from a directory, $pks_cwd/near/gx"*"a git pull there is the upgrade"*"Nothing to upgrade."*"gx has no earlier version kept"*"gx removed."* ]] \
   && [ ! -e "$pks_root/packages/gx" ] && [ ! -s "$pks_root/installed" ]; then
    pkgi_pass "pkg-remove deletes the kept clone with the live one, and upgrade explains a directory install"
else pkgi_fail "remove after an upgrade" "$pks_out $pks_out2"; fi
# remove-source: the list loses the line and the fetched manifest goes; a
# package installed from it stays, and is named before the question.
pks_manifest "$pks_sha1"
pks_run "$pkgi_yes
add-source test $pks_w/src
pkg-install gx" >/dev/null
pks_out=$(pks_run "require pkg.fs
remove-source nosuch
remove-source Bad/Name
remove-source test
n")
if [[ "$pks_out" == *"nosuch is not a source"*"not a source name: Bad/Name"* \
   && "$pks_out" == *"Removing source test:"$'\n'"  address  $pks_w/src"$'\n'"  delete   $pks_root/index/test"$'\n'"  installed from it, and staying installed:"$'\n'"    gx"$'\n'"Remove? (y/n) n"*"Nothing done."* ]] \
   && [ "$(cat "$pks_root/sources")" = "test	$pks_w/src" ] && [ -e "$pks_root/index/test/packages" ]; then
    pkgi_pass "remove-source shows its plan, names what stays installed, and n changes nothing"
else pkgi_fail "remove-source declined" "$pks_out"; fi
# the fetched manifest is deleted recursively, so index/ must really be ours
pks_victim="$(mktemp -d)"; mkdir -p "$pks_victim/test"; : > "$pks_victim/test/keep"
mv "$pks_root/index" "$pks_root/index.real"; ln -s "$pks_victim" "$pks_root/index"
pks_out=$(pks_run "$pkgi_yes
remove-source test")
if [[ "$pks_out" == *"remove-source: $pks_root/index/test is not inside the package root where it should be"* ]] \
   && [ -e "$pks_victim/test/keep" ] && [ "$(cat "$pks_root/sources")" = "test	$pks_w/src" ]; then
    pkgi_pass "remove-source refuses to delete through a linked index/, and keeps the source listed"
else pkgi_fail "remove-source through a linked index/" "$pks_out"; fi
rm "$pks_root/index"; mv "$pks_root/index.real" "$pks_root/index"; rm -rf "$pks_victim"
printf 'handmade line\n' >> "$pks_root/sources"
pks_out=$(pks_run "$pkgi_yes
remove-source test
sources
packages
pkg-remove gx
packages")
if [[ "$pks_out" == *"test is no longer a source."*"No sources."* \
   && "$pks_out" == *"no longer offered by a source:"$'\n'"  gx  installed  from package.info"*"gx removed."*"No packages installed."* ]] \
   && [ "$(cat "$pks_root/sources")" = "handmade line" ] && [ ! -e "$pks_root/index/test" ] \
   && [ ! -e "$pks_root/packages/gx" ]; then
    pkgi_pass "remove-source drops only its own line; what was installed from it stays, and can be removed"
else pkgi_fail "remove-source" "$pks_out $(cat "$pks_root/sources")"; fi
# chip: the same words from a shell. No terminal here, so a question goes
# unanswered unless --yes is given; and the exit status says what happened.
pks_chip() {
    ( cd "$pks_cwd" && BASICFORTH_PACKAGES="$pks_root" BASICFORTH_BIN="$pks_bin" BASICFORTH_PATH="$FORTH_LIB" \
        timeout 60 $pkgi_forth "$REPO_ROOT/bin/chip" "$@" </dev/null 2>&1; echo "[rc=$?]" )
}
pks_out="$(pks_chip)|$(pks_chip help)|$(pks_chip nosuch)|$(pks_chip install)|$(pks_chip --bogus)|$(pks_chip sources extra)"
if [[ "$pks_out" == *"usage: chip <command>"*"[rc=0]|usage: chip"*"[rc=0]|chip: no such command: nosuch"*"[rc=2]|chip install: wrong number of arguments"*"[rc=2]|chip: no such option: --bogus"*"[rc=2]|chip sources: wrong number of arguments"*"[rc=2]" ]]; then
    pkgi_pass "chip prints its commands, and a command line that makes no sense exits 2"
else pkgi_fail "chip usage" "$pks_out"; fi
pks_out="$(pks_chip add-source test "$pks_w/src")"
pks_src_before="$(cat "$pks_root/sources")"
pks_out2="$(pks_chip add-source test "$pks_w/src" --yes)|$(pks_chip install gx)"
if [[ "$pks_out" == *"Add test? (y/n) "*"chip: input is not a terminal, so that went unanswered; --yes answers yes"*"Nothing done."*"[rc=1]" \
   && "$pks_out2" == *"Add test? (y/n) y"*"test: 2 packages."*"[rc=0]|"*"Install? (y/n) "*"went unanswered"*"Nothing done."*"[rc=1]" ]] \
   && [ "$pks_src_before" = "handmade line" ] && grep -q "^test	$pks_w/src\$" "$pks_root/sources" \
   && [ ! -e "$pks_root/packages/gx" ] && [ ! -s "$pks_root/installed" ]; then
    pkgi_pass "chip with no terminal leaves a question unanswered and exits 1; --yes answers it"
else pkgi_fail "chip without a terminal" "$pks_out $pks_out2"; fi
pks_out="$(pks_chip install gx --yes)|$(pks_chip -y install gx)|$(pks_chip remove nosuch)|$(pks_chip rollback gx)|$(pks_chip upgrade)|$(pks_chip packages gx)"
if [[ "$pks_out" == *"gx installed."*"to use it in basicforth"*"[rc=0]|chip install: gx is already installed, from source test"*"chip upgrade moves it to a newer commit; chip remove takes it out"*"[rc=1]|chip remove: nosuch is not installed"*"[rc=1]|chip rollback: gx has no earlier version kept"*"[rc=1]|Nothing to upgrade.  (chip refresh fetches the latest lists.)"*"[rc=0]|gx                  test"*"  installed"*"[rc=0]" ]] \
   && [ "$(readlink "$pks_root/lib/gx")" = "$pks_root/packages/gx/$pks_sha1/src" ]; then
    pkgi_pass "chip install and its neighbors: messages name chip commands, and a refusal exits 1"
else pkgi_fail "chip install" "$pks_out"; fi
# an argument is data: it reaches the word as a string and is never run
pks_out="$(pks_chip packages 'gx 6 7 * .')|$(pks_chip install 'gx 6 7 * .' --yes)"
if [[ "$pks_out" == *"chip packages: not a package name: gx 6 7 * ."*"[rc=1]|"*"[rc=1]" && "$pks_out" != *"42"* ]]; then
    pkgi_pass "chip passes an argument as data, never as Forth to run"
else pkgi_fail "chip argument as data" "$pks_out"; fi
pks_manifest "$pks_sha2"
pks_out="$(pks_chip refresh)|$(pks_chip upgrade --yes)|$(pks_chip rollback gx -y)|$(pks_chip remove gx --yes)|$(pks_chip remove-source test --yes)|$(pks_chip sources)|$(pks_chip packages)"
if [[ "$pks_out" == *"Refetching test..."*"[rc=0]|1 package to upgrade: gx"*"gx upgraded."$'\n'"  chip rollback gx"*"to go back to ${pks_sha1:0:8}"*"[rc=0]|"*"gx rolled back to ${pks_sha1:0:8}."*"[rc=0]|"*"gx removed."*"[rc=0]|"*"test is no longer a source."*"[rc=0]|No sources.  chip add-source <name> <address> adds one."*"[rc=0]|No packages installed.  chip install <path> adds one."*"[rc=0]" ]] \
   && [ ! -e "$pks_root/packages/gx" ] && [ ! -s "$pks_root/installed" ]; then
    pkgi_pass "chip refresh, upgrade, rollback, remove and remove-source work end to end with --yes"
else pkgi_fail "chip end to end" "$pks_out"; fi
rm -rf "$pks_root" "$pks_bin" "$pks_w" "$pks_cwd"
fi

rm -rf "$pkgi_root" "$pkgi_bin" "$pkgi_src" "$pkgi_cwd"

# =========================================================================
section "BESIDE (a package finds its own files)"
# =========================================================================
# require/include look beside the file doing the requiring, BEFORE the current
# directory. The order is the point: a package must get its own art.fs even
# when you are standing next to a different one, which is the `font.fs in the
# launch directory' incident core.fs records.
# These checks cd elsewhere, so the binary needs an absolute path -- $FORTH is
# relative in a normal run and carries a qemu prefix in a cross one.
bes_bin="${FORTH##* }"; bes_pre="${FORTH% *}"
[ "$bes_pre" = "$FORTH" ] && bes_pre=""
bes_bin="$(cd "$(dirname "$bes_bin")" && pwd)/$(basename "$bes_bin")"
bes_forth="$bes_pre $bes_bin"

bes_pkg="$(mktemp -d)"; bes_cwd="$(mktemp -d)"
mkdir -p "$bes_pkg/pkg/data"
echo ': bes-sib ." the package own" cr ;'      > "$bes_pkg/pkg/art.fs"
echo 'payload'                                  > "$bes_pkg/pkg/data/thing.txt"
cat > "$bes_pkg/pkg/main.fs" <<'BESEOF'
require art.fs
my-dir 2constant bes-home
: bes-file ( c-addr u -- c-addr' u' )  bes-home 2swap path-join ;
: bes-open ( -- )
    s" data/thing.txt" bes-file r/o open-file
    if  drop ." asset FAILED" cr  else  close-file drop ." asset ok" cr  then ;
BESEOF
echo ': bes-sib ." the DECOY" cr ;'             > "$bes_cwd/art.fs"

bes_run() {                       # cwd  input  -> stdout, prompts stripped
    ( cd "$1" && printf '%s\n' "$2" | BASICFORTH_PACKAGES="$REPO_ROOT/tests/.no-user-packages" \
        BASICFORTH_PATH="$FORTH_LIB:$bes_pkg" timeout 20 $bes_forth 2>&1 | sed '/^> /d; /^>$/d' )
}
bes_assert() {                    # name  cwd  input  expected
    local out; out=$(bes_run "$2" "$3")
    if [[ "$out" == *"$4"* ]]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Want: %q\n    Got: %q\n" "$1" "$4" "$out"; ((failed++))
    fi
}

bes_assert "a package finds its own sibling from anywhere" "$bes_cwd" \
    'require pkg/main.fs
bes-sib' "the package own"

# The ordering assertion, and the only one that can tell the two rules apart:
# with CWD first this reports the decoy.
bes_assert "a file of the same name in the working directory does not win" "$bes_cwd" \
    'require pkg/main.fs
bes-sib' "the package own"

# A MISS must still fall through: requiring a library from inside a package is a
# miss, and is the common case. bes-far.fs sits one directory ABOVE the package,
# on BASICFORTH_PATH and NOT beside the file requiring it -- so the probe misses
# and the ordinary search has to find it.
#
# The needle is what the far file DEFINES, not anything in the input. An earlier
# version of this check ran `." fell through ok"` at the prompt and matched that
# text in the echoed input, so it passed with the require failing -- and at the
# prompt my-dir is empty, so it never exercised the fallback at all.
echo ': bes-far-word ." reached the far one" cr ;' > "$bes_pkg/bes-far.fs"
echo 'require bes-far.fs'                          > "$bes_pkg/pkg/usesfar.fs"
bes_assert "a name that is not beside us still searches BASICFORTH_PATH" "$bes_cwd" \
    'require pkg/usesfar.fs
bes-far-word' "reached the far one"

bes_assert "my-dir is empty at the prompt" "$bes_cwd" \
    'my-dir nip .' "0"

bes_assert "a captured my-dir still answers after the load" "$bes_cwd" \
    'require pkg/main.fs
bes-home type' "$bes_pkg/pkg"

bes_assert "an asset opens through a captured my-dir" "$bes_cwd" \
    'require pkg/main.fs
bes-open' "asset ok"

# The buffer-corruption regression: a file erroring AFTER a nested require was
# reported against the nested file, at the outer file's length.
mkdir -p "$bes_pkg/nest"
echo 'require nleaf.fs
nbadword'                                       > "$bes_pkg/nest/nmid.fs"
echo ': nleaf-word ;'                           > "$bes_pkg/nest/nleaf.fs"
bes_assert "a nested load reports the file that actually failed" "$bes_cwd" \
    'require nest/nmid.fs' "nmid.fs:2: ? nbadword"

bes_assert "path-join joins" "$bes_cwd" \
    's" /a/b" s" c/d.wav" path-join type' "/a/b/c/d.wav"

bes_assert "path-join with no directory returns the name" "$bes_cwd" \
    's" " s" bare.fs" path-join type' "bare.fs"

bes_assert "2constant returns both cells in order" "$bes_cwd" \
    '11 22 2constant bes-pair  bes-pair . .' "22 11"

bes_assert "2variable zero-inits, and round-trips" "$bes_cwd" \
    '2variable bes-v  bes-v 2@ . .  33 44 bes-v 2!  bes-v 2@ . .' "0 0 44 33"

rm -rf "$bes_pkg" "$bes_cwd"

# =========================================================================
section "REFILL (the next line of the input source)"
# =========================================================================

# skip-to-end is the shape every line-spanning word has: read words, and call
# refill each time a line runs out.
rf_dir=$(mktemp -d)
cat > "$rf_dir/skip.fs" <<'RF'
: skip-to-end ( "... end-skip" -- )
    begin
        parse-word dup 0= if
            2drop refill 0= if  ." [unended]" cr exit  then
        else
            s" end-skip" compare 0= if  exit  then
        then
    again ; immediate
: next-line ( -- )
    refill if  ." [" source type ." ]" source nip dup . >in !  else  ." [none]"  then ;
RF
# rf_file NAME: write stdin to a file that starts by loading the words above.
# Their include is line 1, so the text begins on line 2.
rf_file() { { printf 'include %s/skip.fs\n' "$rf_dir"; cat; } > "$rf_dir/$1"; }
# rf_load NAME [LINES]: load it, then type LINES at the prompt. Only what was
# printed comes back, on one line, with the prompts' echoes dropped.
rf_load() {
    printf '%s\n' "${2:-bye}" |
        BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH "$rf_dir/$1" 2>&1 |
        sed '/^> /d; /^>$/d; /^\.\.\. /d' | tr '\n' '~'
}

rf_file lines.fs <<'RF'
next-line
nosuchword one
." after " next-line

." after " next-line
last nosuchword
." end " next-line
RF
hw_check "a file: refill takes the next line, an empty one too, and none at the end" \
    "$(rf_load lines.fs)" \
    '[nosuchword one]14 after []0 after [last nosuchword]15 end [none]'
printf 'include %s/skip.fs\nnext-line\nnosuchword' "$rf_dir" > "$rf_dir/nonl.fs"
hw_check "a file: refill takes a last line that has no newline" \
    "$(rf_load nonl.fs)" '[nosuchword]10 '
rf_file keeps.fs <<'RF'
: t  source refill 0= >r source d= if ." same " then r> . >in @ . ;   t
RF
hw_check "a file: a refill that fails leaves the source alone" \
    "$(rf_load keeps.fs)" 'same -1 71 '

rf_file span.fs <<'RF'
: before 1 ;
: spans ( -- n )  40 skip-to-end
    nosuchword here
    or here end-skip 2 +
    ;
: closes ( -- n )  70 skip-to-end
    nosuchword end-skip 7 + ;
: after 3 ;
." sum " before spans + closes + after + . cr
RF
rf_out=$(rf_load span.fs "see closes
where closes
see after
where after
bye")
hw_check "a file: a definition may cross lines a word skips" "$rf_out" 'sum 123 '
hw_check "a file: SEE shows all of a definition that closes on a refilled line" "$rf_out" \
    ': closes ( -- n )  70 skip-to-end~    nosuchword end-skip 7 + ;~'
hw_check "a file: WHERE is right for it" "$rf_out" 'span.fs:7'
hw_check "a file: SEE shows the next definition alone" "$rf_out" '~: after 3 ;~'
hw_check "a file: and WHERE is right for that" "$rf_out" 'span.fs:9'

rf_file err.fs <<'RF'
skip-to-end
two
three end-skip rf-bad-word
RF
hw_check "a file: an error on a refilled line names that line" \
    "$(rf_load err.fs)" 'err.fs:4: ? rf-bad-word'
rf_file err2.fs <<'RF'
skip-to-end
two
three end-skip

rf-bad-word
RF
hw_check "a file: and one after it names its own" \
    "$(rf_load err2.fs)" 'err2.fs:6: ? rf-bad-word'

printf 'skip-to-end\nx x\nx end-skip ." child " next-line\nchild text\n." child-end "\n' > "$rf_dir/child.fs"
printf 'skip-to-end\nx\nx end-skip rf-bad-child\n' > "$rf_dir/badchild.fs"
rf_file parent.fs <<RF
skip-to-end
x end-skip include $rf_dir/child.fs next-line
parent text
." parent " skip-to-end
x end-skip ." done " rf-bad-word
RF
hw_check "a file: a nested include refills from its own text, and the parent goes on from its place" \
    "$(rf_load parent.fs)" \
    "child [child text]10 child-end [parent text]11 parent done $rf_dir/parent.fs:6: ? rf-bad-word"
rf_file parent2.fs <<RF
skip-to-end
x end-skip : try s" $rf_dir/badchild.fs" included ;
' try catch . next-line
parent text
rf-bad-word
RF
hw_check "a file: an error in the nested file, caught, leaves the parent's place" \
    "$(rf_load parent2.fs)" \
    "badchild.fs:3: ? rf-bad-child~-260 [parent text]11 $rf_dir/parent2.fs:6: ? rf-bad-word"

# The input source is part of what THROW restores, so loading goes on after
# the line CATCH was on, and the lines refill took are read again.
rf_file catch.fs <<'RF'
: t  refill drop refill drop 77 throw ;
' t catch . ." rest "
." two "
." three "
rf-bad-word
RF
hw_check "a file: a throw after refill puts the source back to where catch was" \
    "$(rf_load catch.fs)" "77 rest two three $rf_dir/catch.fs:6: ? rf-bad-word"
rf_file catch2.fs <<'RF'
: t  refill drop ;
' t catch . ." skipped "
." two " .
rf-bad-word
RF
hw_check "a file: a refill inside a catch that does not throw stands" \
    "$(rf_load catch2.fs)" "two 0 $rf_dir/catch2.fs:5: ? rf-bad-word"

# An evaluated string has no next line, whether or not a file is loading, and
# whether or not its text lies in that file.
rf_file eval.fs <<'RF'
: compiled  s" refill . source type" evaluate ;
compiled ." / "
s" refill . source type" evaluate ." / " next-line
the next line
RF
hw_check "evaluate: refill is false and changes nothing, in a file too" \
    "$(rf_load eval.fs)" \
    '0 refill . source type/ 0 refill . source type/ [the next line]13 '
assert_result "evaluate: refill is false at the prompt" \
    's" refill ." evaluate ." eval-done"' '0 eval-done'
rf_file evalinc.fs <<RF
: t  s" include $rf_dir/child.fs refill ." evaluate ;
t next-line
parent text
RF
hw_check "evaluate: a file included from a string refills, the string still does not" \
    "$(rf_load evalinc.fs)" 'child [child text]10 child-end 0 [parent text]11 '

# --- a pipe -------------------------------------------------------------
# What a pipe is fed is echoed, so expect text the input cannot contain: a
# count beside it, or a sum. rf_pipe strips the prompts' echoes like rf_load.
rf_pipe() {
    printf "$1" | env $2 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1
    printf 'status %s' "$?"
}
rf_strip() { sed '/^> /d; /^>$/d; /^\.\.\. /d' | tr '\n' '~'; }
rf_words=$(cat "$rf_dir/skip.fs")
hw_check "a pipe: refill takes the next line, an empty one too, and does not interpret it" \
    "$(rf_pipe "$rf_words"'\nnext-line 40 2 + .\nnosuchword\nnext-line\n\n." alive" 1 2 + .\n' | rf_strip)" \
    '[nosuchword]10  ok~[]0  ok~alive3  ok~'
hw_check "a pipe: a skipped group, and the rest of its last line runs" \
    "$(rf_pipe "$rf_words"'\nskip-to-end one\nnosuchword two\nx end-skip 40 2 + .\n' | rf_strip)" '42  ok~'
rf_out=$(rf_pipe "$rf_words"'\nnext-line 40 2 + .' )
hw_check "a pipe: input that ends without a newline still ends the process as before" "$rf_out" 'status 0'
rf_out=$(rf_pipe "$rf_words"'\nnext-line 40 2 + .\n')
hw_check "a pipe: refill is false at the end of the input, and the line goes on" "$(rf_strip <<< "$rf_out")" '[none]42  ok~'
hw_check "a pipe: and then the process ends with status 0" "$rf_out" 'status 0'
hw_check "a pipe: refill takes a last line that has no newline" \
    "$(rf_pipe "$rf_words"'\nnext-line\nlast one' | rf_strip)" '[last one]8  ok~'

# THROW goes back to the line CATCH was on: the typed one is always intact.
hw_check "a pipe: a throw after refills returns to the typed line" \
    "$(rf_pipe ': t refill drop refill drop refill drop 77 throw ;\n'"' t catch . 40 2 + .\na\nb\nc\n50 3 + .\n" | rf_strip)" \
    '77 42  ok~53  ok~'
# A refilled line is intact after one more refill; after two its buffer has
# been used again, and the rest of it is skipped rather than misread.
hw_check "a pipe: and to a refilled line, one refill on" \
    "$(rf_pipe ': n refill drop ;\n: t n 77 throw ;\nn\n'"' t catch . 40 2 + .\nnosuchword nosuchword nosuchword\n50 3 + .\n" | rf_strip)" \
    '77 42  ok~53  ok~'
hw_check "a pipe: but skips what is left of it when it has been read over" \
    "<$(rf_pipe ': n refill drop ;\n: t n n 77 throw ;\nn\n'"' t catch . 40 2 + .\na\nnosuchword nosuchword nosuchword\n.\" n=\" . 50 3 + .\n" | rf_strip)" \
    '<n=77 53  ok~'

# --- the capture log -----------------------------------------------------
# Forced on over a pipe, with the plain reader and with the line editor. The
# group holds every line, SEE shows it, and SAVE writes a file that loads to
# the same word.
{ cat "$rf_dir/skip.fs"
  printf '%s\n' ': spans ( -- n )  40 skip-to-end' '    nosuchword here' '    or here end-skip 2 +' '    ;' \
      ': one 1 ; skip-to-end' 'x' '' 'end-skip : two 2 ;' ; } > "$rf_dir/want.fs"
for rf_ed in 0 1; do
    rm -f "$rf_dir/saved.fs"
    rf_out=$( { cat "$rf_dir/want.fs"
                printf 'next-line 7 .\nnosuchword transient\n'
                printf 'skip-to-end\nx end-skip rf-bad-word\n'
                printf ': three 3 ;\nsee spans\nsee two\nsave %s/saved.fs\n' "$rf_dir"; printf 'bye\n'; } |
        BASICFORTH_SESSION=1 BASICFORTH_EDITOR=$rf_ed BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 |
        sed 's/\r//g' | tr '\n' '~' )
    hw_check "capture (editor=$rf_ed): SEE shows every line of a typed group" "$rf_out" \
        'see spans~: spans ( -- n )  40 skip-to-end~    nosuchword here~    or here end-skip 2 +~    ;~'
    hw_check "capture (editor=$rf_ed): and of one that defines two words" "$rf_out" \
        'see two~: one 1 ; skip-to-end~x~~end-skip : two 2 ;~'
    if diff <(cat "$rf_dir/want.fs"; echo ': three 3 ;') "$rf_dir/saved.fs" > "$rf_dir/diff" 2>&1; then
        printf "  ${GREEN}PASS${NC}  capture (editor=$rf_ed): SAVE writes the lines in order, without a transient or a failed group\n"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  capture (editor=$rf_ed): the saved file\n%s\n" "$(head -20 "$rf_dir/diff")"; ((failed++))
    fi
    hw_check "capture (editor=$rf_ed): the saved file loads to the same words" \
        "$(rf_load saved.fs 'spans one + two + three + .')" '48  ok'
done
# Ctrl-D on an empty line is the end of the input for the line editor.
hw_check "the line editor: Ctrl-D ends refill, not the session" \
    "$(rf_pipe "$rf_words"'\nnext-line 40 2 + .\n\004next-line\n50 3 + .\n1 2 + .\nbye\n' BASICFORTH_EDITOR=1 | sed 's/\r//g' | rf_strip)" \
    '[none]42  ok~[50 3 + .]8  ok~3  ok~'

# --- replay --------------------------------------------------------------
# REDO and DEFINE run captured source through the loop a file is loaded with,
# so refill hands out the group's own next line.
rf_out=$( { cat "$rf_dir/skip.fs"
            printf '%s\n' ': leaf 1 ;' ': caller ( -- n )  40 skip-to-end   \ comment' '    nosuchword here' \
                'end-skip leaf +   \ and another' '    ;' ': leaf 5 ;' 'redo caller' 'caller .' 'see caller' 'where caller' \
                's" caller" (find-meta) . . . . drop' \
                'variable more  0 more !' ': maybe  more @ if next-line then ;' ': last 6 ; maybe' \
                '1 more !' 'redo last' 'last 60 + .' bye; } |
    BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 | tr '\n' '~' )
hw_check "redo: a group with refilled lines is compiled again from all of them" "$rf_out" '> caller .~45  ok~'
hw_check "redo: SEE still shows the whole group" "$rf_out" \
    'see caller~: caller ( -- n )  40 skip-to-end   \ comment~    nosuchword here~end-skip leaf +   \ and another~    ;~'
hw_check "redo: WHERE still says it was typed" "$rf_out" "$(
    printf ': caller 1 ;\nwhere caller\n' | BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 |
    sed -n '/^> where/{n;p;}')"
hw_check "redo: and the word has no file metadata" "$rf_out" 'drop~-1 0 0 0  ok~'
hw_check "redo: refill is false past the end of the group, and takes nothing from the prompt" \
    "$rf_out" 'redefined last [none] ok~> last 60 + .~66  ok~'
printf ': dfn 40 skip-to-end\nnosuchword \\ x\nend-skip 3 + ;\n' > "$rf_dir/def.fs"
rf_out=$( { cat "$rf_dir/skip.fs"; printf 'define dfn\ndfn .\nsee dfn\nbye\n'; } |
    EDITOR="cp $rf_dir/def.fs" BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 | tr '\n' '~' )
hw_check "define: text with refilled lines compiles" "$rf_out" '> dfn .~43  ok~'
hw_check "define: and SEE shows it" "$rf_out" 'see dfn~: dfn 40 skip-to-end~nosuchword \ x~end-skip 3 + ;~'
# An error in replayed text is reported once and thrown, as EVALUATE does, and
# leaves nothing being walked.
rf_out=$( { cat "$rf_dir/skip.fs"
            printf '%s\n' 'create rf-t 10 allot  10 constant nl' ': t,  over + swap ?do i c@ c, loop ;' \
                'create rf-s  s" 40 2 + . " t, nl c, s" skip-to-end" t, nl c, s" x end-skip rf-bad" t, nl c, s" 1 . " t,' \
                'here rf-s - constant rf-n' ': go rf-s rf-n (evaluate-lines) ;' "' go catch . source-id ." 'next-line' 'typed text' bye; } |
    BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 | rf_strip )
hw_check "replay: an error on a refilled line is reported and thrown" "$rf_out" \
    '42 ? rf-bad~-260 0  ok~[typed text]10  ok~'

# After a load that ended in a throw or a fault, nothing is being walked.
printf ': t refill drop 5 throw ;\nt\nx\nx\n' > "$rf_dir/throws.fs"
printf ': t refill drop drop drop drop ;\nt\nx\nx\n' > "$rf_dir/faults.fs"
for rf_how in throws faults; do
    assert_absent "a load that $rf_how leaves no lines for a later refill" \
        "include $rf_dir/$rf_how.fs
: t2 refill if .\" got[\" source type .\" ]\" then ;  t2
\\ the next line" 'got[x]'
done

# A worker has no input source of its own, and must not take the loader's.
rf_file thread.fs <<'RF'
require threads.fs
variable rf-w  7 rf-w !
: rf-work  refill rf-w ! ;
: go  ['] rf-work thread drop join 2drop ;
go rf-w @ . next-line
the line after
RF
hw_check "a worker thread: refill is false, and the file being loaded keeps its place" \
    "$(rf_load thread.fs)" '0 [the line after]14 '
rm -rf "$rf_dir"

# =========================================================================
section "CORE EXT: the return stack pair, roll, strings with escapes, save-input and the rest"
# =========================================================================

# --- 2>r 2r> 2r@ ---------------------------------------------------------
assert_result "2>r puts x2 on top: r> brings it back first" \
    ': t 1 2 2>r r> r> ; t . . depth . ." end"'                "1 2 0 end"
assert_result "2>r is swap >r >r, 2r> is r> r> swap" \
    ': a 1 2 2>r r> r> swap ; : b 1 2 swap >r >r 2r> ; a . . b . . ." end"'  "2 1 2 1 end"
assert_result "2r@ copies the pair and leaves it" \
    ': t 1 2 2>r 2r@ 2r> depth . ; t . . . . depth . ." end"'  "4 2 1 2 1 0 end"
assert_result "r@ after 2>r is x2" \
    ': t 1 2 2>r r@ 2r> 2drop ; t . ." end"'                   "2 end"
assert_result "a pair and a single item nest either way" \
    ': t 7 >r 1 2 2>r 8 >r r> 2r> r> ; t . . . . depth . ." end"'  "7 2 1 8 0 end"
assert_result "two pairs nest" \
    ': t 1 2 3 4 2>r 2>r 2r@ 2r> 2r> ; t . . . . . . ." end"'  "4 3 2 1 2 1 end"
assert_result "a pair across a do loop, and one inside each pass" \
    ': t 5 6 2>r 3 0 do i dup 10 * 2>r 2r@ + . 2r> 2drop loop 2r> . . ; t ." end"' \
    "0 11 22 6 5 end"
assert_result "a pair across nested loops with i, j and leave" \
    ': t 5 6 2>r 2 0 do 9 0 do i 2 = if leave then i j 2>r 2r> . . loop loop 2r> . . ; t ." end"' \
    "0 0 0 1 1 0 1 1 6 5 end"
assert_result "a pair beside locals, and an exit with them" \
    ': t {: a b | c :} a b 2>r 5 to c b a c 2r@ 2r> a 1 = if exit then 99 ; 1 2 t . . . . . . . ." end"' \
    "2 1 2 1 5 1 2 end"
assert_result "a pair across calls, a catch and a throw" \
    ": x 3 4 2>r 9 throw ; : w 10 20 2>r 2r> + ; : t 1 2 2>r w ['] x catch 2r> ; t . . . . depth . .\" end\"" \
    "2 1 9 30 0 end"
assert_result "a pair as the last thing before ; in a word that is called last" \
    ': p 2>r 2r@ 2r> ; : q p ; : r q ; 3 4 r . . . . depth . ." end"'  "4 3 4 3 0 end"
# Return addresses, taken two at a time: the same as r> r> 2drop, and the same
# whether or not calls at the end of a word become jumps.
assert_result "2r> 2drop returns past two callers, as r> r> 2drop does" \
    ': a 2r> 2drop ; : b a 66 emit ; : c b 67 emit ; : d c 68 emit ;
: e r> r> 2drop ; : f e 70 emit ; : g f 71 emit ; : h g 72 emit ; d h'     "DH"
assert_result "...and when each call is the last in its word" \
    ': a 2r> 2drop ; : b a ; : c b ; : d c 68 emit ; : e d 69 emit ; e'      "DE"
for cext_w in '2>r' '2r>' '2r@'; do
    assert_error "$cext_w is compile-only" "1 2 $cext_w"           "compile only: $cext_w"
done

# --- roll ----------------------------------------------------------------
assert_result "0 roll does nothing"     '5 6 0 roll . . depth . ." end"'                "6 5 0 end"
assert_result "1 roll is swap"          '5 6 7 1 roll . . . depth . ." end"'            "6 7 5 0 end"
assert_result "2 roll is rot"           '4 5 6 7 2 roll . . . . depth . ." end"'        "5 7 6 4 0 end"
assert_result "3 roll, compiled"        ': t 3 roll ; 4 5 6 7 8 t . . . . . ." end"'    "5 8 7 6 4 end"
assert_result "roll of the bottom item" '9 0 roll . 8 9 1 roll . . depth . ." end"'     "9 8 9 0 end"
assert_error  "roll with nothing to roll is an underflow"   '0 roll'                    "stack underflow"
assert_error  "roll from under the stack is an underflow"   '1 2 5 roll'                "stack underflow"
assert_error  "...from far under it, too"                   '1 2 600 roll'              "stack underflow"
assert_error  "...and by a negative count"                  '1 2 -1 roll'               "stack underflow"

# --- s\" -----------------------------------------------------------------
cext_bytes=': .bytes ( c-addr u -- ) base @ >r decimal dup . ." : " bounds ?do i c@ . loop ." end" r> base ! ;'
cext_all='\a\b\e\f\l\m\n\q\r\t\v\z\"\x4a\xfF\\ok'
cext_want='19 : 7 8 27 12 10 13 10 10 34 13 9 11 0 34 74 255 92 111 107 end'
assert_result 's\": every escape, interpreting'  "$cext_bytes"$'\n'"s\\\" $cext_all\" .bytes"             "$cext_want"
assert_result 's\": every escape, compiled'      "$cext_bytes"$'\n'": t s\\\" $cext_all\" .bytes ; t"     "$cext_want"
assert_result 's\": every escape, postponed' "$cext_bytes
: ps postpone s\\\" ; immediate
: t ps $cext_all\" .bytes ; t"                                                                         "$cext_want"
assert_result 's\": postponed, between [ and ]' "$cext_bytes
: ps postpone s\\\" ;
: t [ ps $cext_all\" ] .bytes ; t"                                                                     "$cext_want"
assert_error  's\": postponed, with no definition open' ': ps postpone s\" ;
ps x"'                                                         "no definition is open: ps"
assert_result 's\": the text after an escaped quote is text, after the last one is not' \
    's\" a\"b" type 5 . ." end"'                               'a"b5 end'
assert_result 's\": the space after it is not text, a second one is' \
    "$cext_bytes"$'\n''s\"  \x20" .bytes : t s\"  x" .bytes ; t' "2 : 32 32 end2 : 32 120 end"
assert_result 's\": an empty string, both ways' ': t s\" " nip ; s\" " nip . t . ." end"'  "0 0 end"
assert_result 's\": text with no escape is what s" gives' \
    ': t s\" plain" s" plain" compare ; t . s\" plain" s" plain" compare . ." end"'  "0 0 end"
assert_result 's\": \x is hex in any base, and leaves it alone' "$cext_bytes
binary s\\\" \\x7e\" .bytes base @ decimal . hex : t s\\\" \\x10\" ; decimal t .bytes .\" stop\""    "1 : 126 end2 1 : 16 endstop"
assert_error  's\": an unknown escape is refused'              's\" ab\d"'            'bad escape: \d'
assert_error  's\": ...in a definition too'                    ': t s\" ab\d" ;'      'bad escape: \d'
assert_result 's\": ...which is given up'                      ': t 1 ;
: t 2 s\" ab\d" ;
t . depth . ." end"'                                           "1 0 end"
assert_result 's\": the letters are lower case'                's\" \N"'              'bad escape: \N'
assert_result 's\": \x takes two digits, and BASE survives without them' 's\" \x4"
10 . ." a "
s\" \x4g"
10 . ." b"'                                                    'bad escape: \x
10 a  ok
bad escape: \x
10 b'
assert_error  's\": a compiled one has to end'                 ': t s\" abc'          "? unterminated string"
assert_error  's\": ...and a quote after a backslash is no end' ': t s\" abc\"'       "? unterminated string"
assert_error  's\": ...nor is a backslash at the end of a line' ': t s\" abc\'        "? unterminated string"
assert_result 's\": an interpreted one takes the rest of the line, like s"' 's\" a\tb
type s" cd
type'                                                          $'a\tb ok\ncd'
assert_result 's\": it and s" take turns with two buffers'     's" one" s\" t\x77o" type type'  "twoone"
assert_result 's\" and c": compiling leaves those buffers alone' \
    's" one" s\" two" : t s\" x\n" c" y" ; : u s\" x\n" c" y" ; type type'            "twoone"
assert_result 's\": it does not write over what WORD returned' \
    'bl word abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz s\" 012345678901234567890" 2drop count type ." |"' \
    "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz|"
# ...the end of the string space is under "Strings Outside The Code".

# --- c" ------------------------------------------------------------------
assert_result 'c": a counted string'                           ': t c" abc" ; t c@ . t count type ." |" depth .'  "3 abc|0"
assert_result 'c": an empty one'                               ': t c" " ; t c@ . ." end"'       "0 end"
assert_result 'c": the space after it is not text, a second one is' ': t c"  x" ; t count type ." |"'  " x|"
assert_result 'c": in the middle of a definition with locals'  ': t {: a :} a c" pq" count a + ; 5 t . drop . ." end"'  "7 5 end"
assert_result 'c": a backslash is text'                        ': t c" a\n" ; t count type ." |"'   'a\n|'
assert_error  'c" is compile-only'                             'c" abc"'                            'compile only: c"'
assert_error  'c": it has to end'                              ': t c" abc'                         "? unterminated string"
assert_result 'c": postponed, between [ and ] and in a word a definition runs' ': pc postpone c" ;
: t [ pc xy" ] count type ;
: qc postpone c" ; immediate : u qc zw" count type ; t u'      "xyzw"
assert_error  'c": postponed, with no definition open'         ': pc postpone c" ;
pc x"'                                                         "no definition is open: pc"

# --- buffer: -------------------------------------------------------------
assert_result "buffer: reserves its bytes and no more"         '100 buffer: b here b - . depth . ." end"'  "100 0 end"
assert_result "buffer: gives an aligned address"               '3 allot 5 buffer: b 1 buffer: c b 7 and c 7 and + . ." end"'  "0 end"
assert_result "buffer: holds what is stored, beside another"   '16 buffer: b 8 buffer: c 1 b ! 2 b cell+ ! 3 c !
: t b @ . b cell+ @ . c @ . ; t ." end"'                       "1 2 3 end"
assert_result "buffer: of nothing is a name"                   '0 buffer: b b here = . ." end"'      "-1 end"

# --- defer! --------------------------------------------------------------
assert_result "defer! installs an action, for callers compiled before too" \
    ": h 72 emit ; : g 71 emit ; defer d : u d ; ' h ' d defer! u d ' g ' d defer! u d depth ."      "HHGG0"
assert_result "defer@ gives back what defer! put there"        "defer d ' dup ' d defer! ' d defer@ ' dup = . .\" end\""  "-1 end"
assert_result "defer! in a definition, with xts from the stack" \
    ": set ( xt xt -- ) defer! ; defer d ' 1+ ' d set 5 d . .\" end\""                                "6 end"
cext_i=0
for cext_def in ': d 42 ;' '42 value d' '42 constant d' 'variable d 42 d !' "' dup value d"; do
    cext_i=$((cext_i + 1))
    assert_error "defer! refuses what is not a deferred word ($cext_i)" "$cext_def"$'\n'"' dup ' d defer!"  "defer!: not a deferred word"
done
assert_result "...and leaves it as it was"                     ": d 42 ; ' dup ' d ' defer! catch drop
' dup ' drop defer!
d . 1 2 drop . .\" end\""                                      "42 1 end"

# --- [compile] -----------------------------------------------------------
assert_result "[compile] of an immediate word compiles it" \
    ': endif [compile] then ; immediate : t if 1 . endif 2 . ; 0 t -1 t ." end"'                      "2 1 2 end"
assert_result "[compile] of an ordinary word is that word" \
    '5 constant k 6 value v variable w 7 w ! defer d : e 8 ; '"' e ' d defer!"'
: t [compile] k [compile] v [compile] w [compile] @ [compile] d [compile] e ; t . . . . . depth . ." end"'  "8 8 7 6 5 0 end"
assert_result "[compile] of a return stack word"               ': t 1 2 [compile] >r 3 [compile] r> ; t . . . ." end"'   "2 3 1 end"
assert_result '[compile] of s" and s\" compiles a string, between [ and ] too' \
    ': cs [compile] s" ; : ce [compile] s\" ; : t [ cs ab" ce c\x64" ] type type ; t'                "cdab"
assert_error  "[compile] is compile-only"                      '[compile] dup'          "compile only: [compile]"
assert_error  "[compile] names a word it cannot find"          ': t [compile] nosuchword ;'  "? nosuchword"

# --- save-input and restore-input ----------------------------------------
# rs-save and rs-back keep the cells in memory, so one place can be gone back to
# more than once and nothing is on the stack in between.
cext_dir=$(mktemp -d)
cat > "$cext_dir/place.fs" <<'CE'
create rs-cells 40 cells allot
: rs-save ( -- )  save-input  dup 1+ 0 do  rs-cells i cells + !  loop ;
: rs-back ( -- flag )  0 rs-cells @ do  rs-cells i cells + @  -1 +loop  restore-input ;
variable rs-n
: rs-again ( u -- flag )  1 rs-n +!  rs-n @ > ;
CE
# cext_load NAME [LINES]: load a file whose first line loads the words above, then
# type LINES. Only what was printed comes back, on one line, with runs of spaces as one.
cext_file() { { printf 'include %s/place.fs\n' "$cext_dir"; cat; } > "$cext_dir/$1"; }
cext_load() {
    printf '%s\n' "${2:-bye}" |
        BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH "$cext_dir/$1" 2>&1 |
        sed '/^> /d; /^>$/d; /^\.\.\. /d' | tr '\n' '~' | tr -s ' '
}
cext_words=$(cat "$cext_dir/place.fs")

assert_result "save-input leaves a count and that many cells"  'depth save-input depth over - 2 - . n'      "0 "
assert_result "restore-input takes them and answers false"     ': t 7 save-input restore-input ; t . . depth . ." end"'  "0 7 0 end"
assert_result "a typed line: back on the same line" "$cext_words
rs-save .\" a\" 3 rs-again [if] rs-back [then] .\" b\" depth ."                                      "aaab2"
assert_result "a typed line: with the flag, false each time" "$cext_words
rs-save rs-n @ 0= [if] 1 rs-n ! rs-back [then] . .\" end\""                                          "0 end"
assert_result "a typed line: the place is as it was after a name, for WORD" "$cext_words
: t rs-save parse-word 2drop 2 rs-again if rs-back drop then [char] ) word .\" |\" count type .\" |\" ;
t   x y)"                                                      "|  x y|"
assert_result "the prompt: another line, even one as long, cannot be gone back from" "$cext_words
rs-save      99 . .\" one\"
rs-back    . 98 . .\" two\""                                   "99 one ok
-1 98 two"
hw_check "a pipe: a refilled line cannot either, and stays as it is" \
    "$(run_forth "$cext_words
: t rs-save refill drop rs-back . ;
t 1 .
.\" \" 40 2 + ." | sed '/^> /d; /^\.\.\. /d' | tr '\n' '~')"   "-1 42  ok~"
hw_check "a pipe: a refill that finds nothing leaves the way back open" \
    "$(printf '%s\n: t rs-save refill . 2 rs-again if rs-back . then ;\nt 40 2 + .\n' "$cext_words" |
       BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | sed '/^> /d' | tr '\n' '~')"  "0 0 42  ok"

cext_file lines.fs <<'CE'
rs-save .( one )
: ce-a 1 ; .( two )

: ce-b
  2 ; .( three )
3 rs-again [if] rs-back .( not this) [then] .( four )
rs-bad-word
CE
cext_out=$(cext_load lines.fs 'see ce-a
see ce-b
where ce-b
ce-a ce-b + .
bye')
hw_check "a file: back over several lines, more than once"     "$cext_out" 'one two three one two three one two three four '
hw_check "a file: errors after it name the right line"         "$cext_out" "lines.fs:8: ? rs-bad-word"
sed -i '$d' "$cext_dir/lines.fs"
cext_out=$(cext_load lines.fs 'see ce-a
see ce-b
where ce-b
ce-a ce-b + .
bye')
hw_check "a file: SEE shows a definition that was read again"  "$cext_out" '~: ce-a 1 ; .( two )~'
hw_check "a file: ...on two lines, too"                        "$cext_out" '~: ce-b~ 2 ; .( three )~'
hw_check "a file: WHERE is right for it"                       "$cext_out" 'lines.fs:5'
hw_check "a file: and it runs"                                 "$cext_out" '~3 ok~'
# The line restore-input leaves holds a definition of its own.
cext_file ends.fs <<'CE'
rs-save
: ce-c 1 ; : ce-d 2 ; 2 rs-again [if] : ce-e 5 ; rs-back [then]
CE
hw_check "a file: SEE of a definition on the line that was left" \
    "$(cext_load ends.fs 'see ce-e')"                            ': ce-c 1 ; : ce-d 2 ; 2 rs-again [if] : ce-e 5 ; rs-back [then]~'
cext_file early.fs <<'CE'
rs-save

: ce-c 1 ; : ce-d 2 ; 2 rs-again [if] : ce-e 5 ; rs-back [then]
.( end )
CE
hw_check "a file: ...and when that is several lines further on" \
    "$(cext_load early.fs 'see ce-e')"                           ': ce-c 1 ; : ce-d 2 ; 2 rs-again [if] : ce-e 5 ; rs-back [then]~ ok'
cext_file again.fs <<'CE'
rs-save : ce-f 1 ;
2 rs-again [if] rs-back [then]
CE
hw_check "a file: SEE of a definition on the line that was gone back to" \
    "$(cext_load again.fs 'see ce-f')"                           'rs-save : ce-f 1 ;~'
cext_file fwd.fs <<'CE'
rs-save .( a )
: ce-next refill drop refill drop ;
2 rs-again 0= [if] .( b ) [else] ce-next
nosuchword nosuchword
.( c ) rs-back [then]
.( d )
CE
hw_check "a file: back from a line that refill took"           "$(cext_load fwd.fs)" 'a c a b d '
printf 'rs-save .( in )\n2 rs-again [if] rs-back [then]\n' > "$cext_dir/child.fs"
printf 'rs-back . .( child )\n' > "$cext_dir/other.fs"
cext_file nest.fs <<CE
include $cext_dir/child.fs .( out )
0 rs-n ! rs-save .( x )
include $cext_dir/other.fs
s" rs-back . .( string )" evaluate
s" 1 drop" evaluate 2 rs-again [if] rs-back . [then] .( y )
CE
hw_check "a file: a nested one goes back in itself, and not from inside another source" \
    "$(cext_load nest.fs)"                                       'in in out x -1 child -1 string x -1 child -1 string y '
cext_file eval.fs <<'CE'
s" rs-save .( a ) 3 rs-again [if] rs-back [then] .( b )" evaluate .( c )
rs-back .
: ce-s s" .( d ) rs-back ." ; ce-s evaluate
: ce-t 0 rs-n ! s" rs-save .( e ) 2 rs-again [if] rs-back [then] .( f )" evaluate .( g ) ; ce-t
CE
hw_check "a string: back in the same one, and not in another or after it" \
    "$(cext_load eval.fs)"                                       'a a a b c -1 d -1 g e e f '
# Captured source is replayed through the line walk with SOURCE-ID -1.
hw_check "a replayed group: back over its lines" \
    "$( { cat "$cext_dir/place.fs"
          printf '%s\n' ': t, over + swap ?do i c@ c, loop ; create rs-t' \
            's" rs-save 1 . " t, 10 c, s" 2 . " t, 10 c, s" 2 rs-again [if] rs-back [then] 3 . " t, here rs-t -' \
            ': go rs-t swap (evaluate-lines) ;' 'go .( end)' bye; } |
        BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 | sed '/^> /d' | tr '\n' '~')"  '1 2 1 2 3 end'
cext_file thread.fs <<'CE'
require threads.fs
: ce-work  save-input restore-input rs-n ! ;
: go  ['] ce-work thread drop join 2drop ;
7 rs-n ! go rs-n @ . .( and on )
CE
hw_check "a worker thread: true, and the file being loaded keeps its place" \
    "$(cext_load thread.fs)"                                     '-1 and on '

# --- how long a string can be --------------------------------------------
# From a file, since a typed line is shorter than these.
cext_250=$(printf '%0250d' 0); cext_n=$(printf '\\n%.0s' $(seq 200))
cext_long() { printf '%s\n' "$1" > "$cext_dir/long.fs"; cext_load long.fs; }
hw_check 's\": 256 characters fit an interpreted one'      "$(cext_long "s\\\" ${cext_250}12345\\n\" . 255 + c@ .")"   "256 10 "
hw_check 's\": and 257 do not'                             "$(cext_long "s\\\" ${cext_250}123456\\n\" . drop")"        "interpreted string too long"
hw_check 's\": what counts is the text, not how it is written'  "$(cext_long "s\\\" $cext_n\" . drop")"                "200 "
hw_check 's\": a compiled one can be longer'               "$(cext_long ": t s\\\" ${cext_250}${cext_250}\\n\" ; t . drop t + 1- c@ .")"  "501 10 "
hw_check 'c": 255 characters'                              "$(cext_long ": t c\" ${cext_250}12345\" ; t c@ . t count + 1- c@ .")"       "255 53 "
hw_check 'c": and 256 are refused'                         "$(cext_long ": t c\" ${cext_250}123456\" ;")"              "counted string too long"
rm -rf "$cext_dir"

# =========================================================================
section "[IF] [ELSE] [THEN] [DEFINED] [UNDEFINED]"
# =========================================================================

# A file's text is not echoed, so what comes back is only what it printed. The
# skipped parts hold words that do not exist: reading one stops the load.
bi_dir=$(mktemp -d)
# bi_load: load standard input as a file with nothing typed after it, and give
# its output on one line, then the exit status, 1 when the load hit an error.
bi_load() {
    cat > "$bi_dir/t.fs"
    BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH "$bi_dir/t.fs" 2>&1 < /dev/null | tr '\n' '~'
    printf 'status %s' "${PIPESTATUS[0]}"
}
hw_check "[if]: true reads the first branch, false the second" "<$(bi_load <<'BI'
-1 [if] 1 . [else] nosuchword [then] 2 .
0 [if] nosuchword [else] 3 . [then] 4 .
5 [if] 5 . [then] 0 [if] nosuchword [then] 6 . depth . bye
BI
)" '<1 2 3 4 5 6 0 status 0'
hw_check "[if]: skips across lines, empty ones too" "<$(bi_load <<'BI'
0 [if] nosuchword

  nosuchword " ( \
[else] 1 .

2 . [then] 3 .
1 [if]
  4 .
[else]
  nosuchword

[then] 5 . bye
BI
)" '<1 2 3 4 5 '
hw_check "[if]: nested two deep, a skipped [else] belongs to its own [if]" "<$(bi_load <<'BI'
0 [if]
  x [if] x [if] x [else] x [then] x [else] x [then] nosuchword
  x [if] x [then] nosuchword
[else] 1 . [then]
1 [if] 0 [if] x [if] x [else] x [then] x [else] 2 . 1 [if] 3 . [else] x [if] x [then] x [then] 4 . [then] 5 .
[else] x [if] x [else] x [then] nosuchword [then] 6 . bye
BI
)" '<1 2 3 4 5 6 '
hw_check "[if]: the words match in any case" "<$(bi_load <<'BI'
0 [IF] x [If] x [ELSE] x [Then] nosuchword [Else] 1 . [THEN] 2 . bye
BI
)" '<1 2 '
hw_check "[if]: they count in a skipped comment and a skipped string, as whole words" "<$(bi_load <<'BI'
0 [if] nosuchword \ [then] 1 .
0 [if] s" [else] 2 . [then] 3 .
0 [if] x[then] [then]x ( [then] 4 . bye
BI
)" '<1 2 3 4 '
hw_check "[if]: inside a definition, picks what is compiled" "<$(bi_load <<'BI'
: a  10 [ 0 ] [if] nosuchword [else] 1 + [then] ;
: b  20 [ 1 ] [if] 2 + [else]
     nosuchword
     [then] 3 + ;
: c  [ 0 ] [if] nosuchword
     nosuchword [then] 7 ;
a . b . c . bye
BI
)" '<11 25 7 '
hw_check "[defined] and [undefined]: a present name and an absent one" "<$(bi_load <<'BI'
[defined] DUP . [defined] nosuchword . [undefined] dup . [undefined] nosuchword . ." | "
[defined] bi-later . : bi-later ; [defined] bi-later . ." | "
: t [defined] dup [if] 1 [else] nosuchword [then] [undefined] dup [if] nosuchword [else] 2 [then] ; t . .
." | " depth . bye
BI
)" '<-1 0 0 -1 | 0 -1 | 2 1 | 0 '
assert_result "find: an empty name is not found, with a :noname about or not" \
's" " find . . drop depth .
:noname 77 ; s" " find . . drop execute . depth .'              "0 0 0  ok
0 0 77 0  ok"
assert_result "a word that wants a name, at the end of the line, says there is none" \
": before 1 ;
:noname 77 ; drop
'
.s before ."                                                    "? 
<0> 1  ok"
hw_check "[defined]: with no name on the line it is false" "<$(bi_load <<'BI'
[defined]
. [undefined]
. depth . bye
BI
)" '<0 -1 0 '
printf '." before "\n0 [if] nosuchword\nx [if] x [then] nosuchword\n' > "$bi_dir/open.fs"
hw_check "[if]: a skip that runs off the end of a file ends there, without an error" \
    "$(printf 'include %s/open.fs 40 2 + .\n[then] 50 3 + .\n' "$bi_dir" |
       BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 | sed '/^> /d' | tr '\n' '~')" \
    'before 42  ok~53  ok~'
hw_check "[if]: and the process ends as after any load" \
    "$(bi_load < "$bi_dir/open.fs" | tr -d '>~ ')" 'beforestatus0'
hw_check "[if]: an evaluated string ends a skip" "<$(bi_load <<'BI'
s" 1 . 0 [if] nosuchword" evaluate 2 .
: t s" 0 [if] nosuchword [else] 3 ." evaluate ; t 4 . bye
BI
)" '<1 2 3 4 '

# On a pipe the skipped lines are echoed, so look only at what is printed.
bi_pipe='0 [if] nosuchword
nosuchword [else] 40 2 + .
[then] 50 3 + .
0 [if] nosuchword
nosuchword
[then] 7 6 + .'
assert_result "[if]: on a pipe, skips lines and runs the rest of the last" "$bi_pipe" '42  ok
53  ok
13  ok'
assert_absent "[if]: and interprets none of what it skips" "$bi_pipe" '?'
hw_check "[if]: a pipe that ends inside a skip ends the process with status 0" \
    "<$(printf '0 [if]\nnosuchword\n' | BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 |
       sed '/^> /d; /^\.\.\. /d' | tr '\n' '~'; printf 'status %s' "${PIPESTATUS[1]}")" '<status 0'

# A typed group with a skip in it is kept whole, and compiled again from all
# of its lines.
bi_out=$(printf '%s\n' ': leaf 1 ;' ': pick-one 40 [ 0 ] [if]' 'nosuchword' '[else] leaf + [then] ;' ': leaf 5 ;' \
             'redo pick-one' 'pick-one .' bye |
    BASICFORTH_SESSION=1 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 | tr '\n' '~')
hw_check "[if]: a typed definition with a skip in it can be redone" "$bi_out" '> pick-one .~45  ok~'

# HELP reads a page 4096 bytes at a time, and shows up to 256 of a line. Lines
# across a chunk's end, lines of 256 and more, CR LF, empty lines, and a last
# line with no newline all have to come out as they are in the file.
hr_dir="$(mktemp -d)"
hr_x() { printf "%$1s" "" | tr ' ' "$2"; }
{ hr_x 4094 p; printf '\n## hrw ( -- )\nacross a chunk\r\n\n%s\n%s\r\n%s\n' "$(hr_x 256 a)" "$(hr_x 255 b)" "$(hr_x 5000 c)"
  printf 'the last line'; } > "$hr_dir/Page.md"
hr_want=$(printf '## hrw ( -- )\nacross a chunk\n\n%s\n%s\n%s\nthe last line\n' "$(hr_x 256 a)" "$(hr_x 255 b)" "$(hr_x 256 c)")
hw_check "help: lines across a chunk, over-long, CR LF, empty, and unended" \
    "$(printf 'help hrw\n' | BASICFORTH_DOCS="$hr_dir" BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1)" \
    "$hr_want"
rm -rf "$hr_dir"

hw_check "help [if] prints its entry" \
    "$(printf 'help [if]\n' | BASICFORTH_DOCS="$REPO_ROOT/docs/Language-Reference" BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1)" \
    '## [if] ( flag -- )'
rm -rf "$bi_dir"

# =========================================================================
section "BYE"
# =========================================================================

assert_contains "bye prints goodbye" "bye"                 "Goodbye!"

# "Goodbye!" is for a person. A command-line script whose output goes to a file
# or a pipe leaves quietly, so the word is not the last line of the data. (A
# script on a terminal still says it: test_line_editor_pty.py.)
bye_dir="$(mktemp -d)"
bye_case() {
    local out
    out=$(BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$bye_dir/$2" </dev/null 2>&1 | tr '\n' '|')
    if [ "$out" = "$3" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Expected: %s\n    Got:      %s\n" "$1" "$3" "${out:0:300}"; ((failed++))
    fi
}
printf '." rows" cr\nbye\n' > "$bye_dir/top.fs"
printf '." inner" cr\nbye\n' > "$bye_dir/inner.fs"
printf '." outer" cr\ns" %s/inner.fs" included\n." not reached" cr\n' "$bye_dir" > "$bye_dir/outer.fs"
bye_case "bye in a script says nothing into a pipe"      top.fs   'rows|'
bye_case "nor in a file the script includes"             outer.fs 'outer|inner|'
bye_out=$(BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH "$bye_dir/top.fs" </dev/null 2>/dev/null >"$bye_dir/out.txt"; echo "$?")
if [ "$bye_out" = "0" ] && [ "$(cat "$bye_dir/out.txt")" = "rows" ]; then
    printf "  ${GREEN}PASS${NC}  nor into a file, and the exit status is still 0\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  bye in a script writing to a file\n    Got: status %s, %q\n" "$bye_out" "$(cat "$bye_dir/out.txt")"; ((failed++))
fi
rm -rf "$bye_dir"

# =========================================================================
# BUFFERED: saved output keeps its place among output that goes another way,
# and none of it is lost however the program ends. When it arrives is tested on
# a terminal (test_line_editor_pty.py).
# =========================================================================
printf "\n${YELLOW}--- BUFFERED output ---${NC}\n"
buf_dir="$(mktemp -d)"
# buf_case NAME SOURCE EXPECTED: run a file, both streams into one pipe, and
# compare everything it prints. Newlines show as `|`.
buf_case() {
    printf '%s\n' "$2" > "$buf_dir/t.fs"
    local out
    out=$(BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH "$buf_dir/t.fs" </dev/null 2>&1 | tr '\n' '|')
    if [ "$out" = "$3" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Expected: %s\n    Got:      %s\n" "$1" "$3" "${out:0:300}"; ((failed++))
    fi
}
buf_case "a program that ends sends what is saved" \
    ': t buffered ." one" cr ." two" cr ; t 0 bye-code'          'one|two|'
buf_case "an abort sends it first" \
    ': t buffered ." one " true abort" two" ; t'                 'one two|'
buf_case "a command's output comes after it" \
    ': t buffered ." one " s" echo two" (system) drop ." three" cr ; t 0 bye-code' 'one two|three|'
buf_case "so does a pipe's, and what a pipe prints as it closes" \
    ': t buffered ." one " s" cat" w/o open-pipe drop >r s" two " r@ write-file drop ." three " r> close-pipe 2drop ." four" cr ; t 0 bye-code' \
    'one three two four|'
buf_case "stderr keeps its place" \
    ': t buffered ." one " s" two " stderr write-file drop ." three" cr ; t 0 bye-code' 'one two three|'
buf_case "write-file to stdout is saved with the rest" \
    ': t buffered ." one " s" two " stdout write-file . ." three" cr ; t 0 bye-code' 'one two 0 three|'
buf_case "a stack fault reports after it" \
    ': t buffered ." one " drop drop drop ; t'                   'one stack underflow|'
# stdout can be closed, and the next file opened is then given its number.
# buf_file NAME SOURCE EXPECTED-STDOUT EXPECTED-FILE, where the program calls
# the file `f`.
buf_file() {
    rm -f "$buf_dir/out"
    printf ': f s" %s/out" w/o create-file drop ;\n: put write-file drop ;\n%s\n' "$buf_dir" "$2" > "$buf_dir/t.fs"
    local out got
    out=$(BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH "$buf_dir/t.fs" </dev/null 2>/dev/null)
    got=$(cat "$buf_dir/out" 2>/dev/null)
    if [ "$out" = "$3" ] && [ "$got" = "$4" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Expected: %s / %s\n    Got:      %s / %s\n" "$1" "$3" "$4" "${out:0:200}" "${got:0:200}"; ((failed++))
    fi
}
buf_file "closing stdout sends what is saved there, not to the next file" \
    ': t buffered ." one" stdout close-file drop f >r s" two" r@ put r> close-file drop ; t 0 bye-code' 'one' 'two'
buf_file "what is printed while stdout is closed stays out of the next file" \
    ': t buffered stdout close-file drop ." lost" f >r s" two" r@ put r> close-file drop ; t 0 bye-code' '' 'two'
# The same with the file opened by a worker, which cannot touch the buffer. The
# worker holds the file open while the main thread flushes into whatever
# descriptor 1 is by then.
buf_w='require threads.fs
: in-worker thread drop join 2drop ;
variable step
: await ( n -- ) begin dup step @ = until drop ;
: w 1 await f >r s" two" r@ put 2 step ! 3 await r> close-file drop ;
: lost ." lost" 1 step ! 2 await flush 3 step ! join 2drop ;
'
buf_file "...nor out of one a thread opens" \
    "$buf_w"': t buffered ." one" ['"'"'] w thread drop stdout close-file drop lost ; t 0 bye-code' 'one' 'two'
buf_file "buffered saves nothing while stdout is closed" \
    "$buf_w"': t stdout close-file drop ['"'"'] w thread drop buffered lost ; t 0 bye-code' '' 'two'
buf_file "closing a pipe that was given stdout's number ends buffered too" \
    "$buf_w"': t stdout close-file drop s" true" r/o open-pipe drop >r buffered ." a" ['"'"'] w thread drop r> close-pipe 2drop lost ; t 0 bye-code' '' 'two'
buf_file "a thread cannot close stdout while output is being saved" \
    "$buf_w"'variable r  : c stdout close-file r ! ;
: t buffered ." one " ['"'"'] c in-worker r @ . ; t 0 bye-code'    'one 16 ' ''
buf_file "it can when none is" \
    "$buf_w"'variable r  : c stdout close-file r ! ;
: t ." one " ['"'"'] c in-worker r @ . ; t 0 bye-code'             'one ' ''
buf_file "output saved after C code closed stdout stays out of the next file" \
    'require ffi.fs
s" libc.so.6" dlopen s" close" dlsym value c-close
: t buffered ." one" 1 1 c-close (ccall) drop ." lost" f >r s" two" r@ put r> close-file drop ; t 0 bye-code' 'one' 'two'
# stdout as a file: its size and position count what has been printed.
printf ': t buffered ." abcdef" stdout file-size 2drop 2 0 stdout reposition-file drop [char] 0 + emit ." X" ; t 0 bye-code\n' > "$buf_dir/t.fs"
BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH "$buf_dir/t.fs" </dev/null > "$buf_dir/out" 2>/dev/null
hw_check "file-size and reposition-file on stdout count what is saved" "[$(cat "$buf_dir/out")]" "[ab6Xef]"
# Stopped from outside: what was saved is sent first, and the program still
# dies of the signal it was sent. Each script makes a file when it is up, so
# the signal is not sent into a program still loading (slow under qemu), then
# prints, then spins without ever reaching a place that would send.
#
# The program is started with the three signals at their default, whatever
# this shell was given: a shell starts background jobs with SIGINT ignored, and
# an ignored signal is meant to stay ignored (tested last). `timeout` cannot do
# that job: some versions put the signal back to its default and some do not.
# Nothing here can wait for ever: sig_guard ends a program that outlives it.
sig_start() {   # <forth file>: runs it in the background, stdout as redirected by the caller
    BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" exec python3 -c '
import os, signal, sys
for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(s, signal.SIG_DFL)
os.execvp(sys.argv[1], sys.argv[1:])' $FORTH "$1"
}
sig_guard() {   # <pid> <seconds>: kill -9 it if it is still there by then
    ( sleep "$2"; kill -9 "$1" ) > /dev/null 2>&1 &
    sig_gp=$!
}
sig_unguard() { # the program has ended: the guard must not outlive it
    kill "$sig_gp" 2>/dev/null; wait "$sig_gp" 2>/dev/null
}
sig_ready() {   # wait, up to 30 s, for the script to say it is up
    local n=0
    until [ -e "$buf_dir/ready" ] || [ $n -ge 300 ]; do sleep 0.1; n=$((n+1)); done
}
sig_run() {   # <signal> <forth source>: sets sig_status, output in $buf_dir/out
    rm -f "$buf_dir/ready" "$buf_dir/out"
    printf ': up s" %s/ready" w/o create-file drop close-file drop ;\n%s\n' "$buf_dir" "$2" > "$buf_dir/t.fs"
    ( sig_start "$buf_dir/t.fs" > "$buf_dir/out" 2>/dev/null </dev/null ) &
    local cp=$!
    sig_guard "$cp" 45
    sig_ready
    sleep 0.5
    kill -"$1" "$cp" 2>/dev/null
    wait "$cp" 2>/dev/null; sig_status=$?
    sig_unguard
}
sig_case() {  # <name> <signal> <status> <lines> <last line> <source>
    sig_run "$2" "$6"
    local lines last dup
    lines=$(wc -l < "$buf_dir/out"); last=$(tail -1 "$buf_dir/out"); dup=$(sort "$buf_dir/out" | uniq -d | wc -l)
    if [ "$sig_status" = "$3" ] && [ "$lines" = "$4" ] && [ "$last" = "$5" ] && [ "$dup" = 0 ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Expected: status %s, %s lines ending '%s', none twice\n    Got:      status %s, %s lines ending '%s', %s twice\n" \
            "$1" "$3" "$4" "$5" "$sig_status" "$lines" "$last" "$dup"; ((failed++))
    fi
}
sig_spin=': t up buffered 100 0 do i . cr loop begin again ; t'
sig_case "saved output survives SIGTERM"        TERM 143 100 "99 "   "$sig_spin"
sig_case "saved output survives SIGHUP"         HUP  129 100 "99 "   "$sig_spin"
sig_case "saved output survives SIGINT with nothing to catch it" INT 130 100 "99 " "$sig_spin"
# More than the buffer holds: part went out on its own, the rest in the handler.
sig_case "saved output survives, larger than the buffer" TERM 143 3000 "2999 " \
    ': t up buffered 3000 0 do i . cr loop begin again ; t'
# With threads running the signal can land on any of them. The lines come
# after the threads start: starting one is a C call, which sends what is saved.
sig_case "saved output survives with worker threads running" TERM 143 100 "99 " \
    'require threads.fs
: spin begin again ;
: t up buffered  ['"'"'] spin thread 2drop ['"'"'] spin thread 2drop  100 0 do i . cr loop  spin ; t'
# Without BUFFERED nothing is caught, and the program dies as it always did.
sig_case "an unbuffered program dies of SIGTERM as before" TERM 143 100 "99 " \
    ': t up 100 0 do i . cr loop buffered unbuffered begin again ; t'
# A reader that is not reading must not make the program unkillable: it waits
# a second for room, then goes. The pipe is full, so the output cannot be
# complete; what matters is that it ends, and of SIGTERM.
rm -f "$buf_dir/ready" "$buf_dir/st"
printf ': up s" %s/ready" w/o create-file drop close-file drop ;\n: t up buffered begin 1000 0 do i . cr loop again ; t\n' "$buf_dir" > "$buf_dir/t.fs"
( ( sig_start "$buf_dir/t.fs" 2>/dev/null </dev/null ) &
  cp=$!; sig_guard "$cp" 45; sig_ready
  sleep 1; t0=$(date +%s); kill -TERM "$cp" 2>/dev/null; wait "$cp" 2>/dev/null
  echo "$? $(( $(date +%s) - t0 ))" > "$buf_dir/st"; sig_unguard ) | ( sleep 8; cat > /dev/null )
read -r sig_st sig_secs < "$buf_dir/st"
if [ "$sig_st" = 143 ] && [ "${sig_secs:-99}" -le 4 ]; then
    printf "  ${GREEN}PASS${NC}  a stalled reader does not stop SIGTERM\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  a stalled reader does not stop SIGTERM\n    Expected: status 143 within 4 s\n    Got:      status %s after %s s\n" "$sig_st" "$sig_secs"; ((failed++))
fi
# A signal that came to us ignored stays ignored (nohup).
rm -f "$buf_dir/ready" "$buf_dir/out"
printf ': up s" %s/ready" w/o create-file drop close-file drop ;\n: t buffered ." start" cr up 1500 ms ." survived" cr ; t bye\n' "$buf_dir" > "$buf_dir/t.fs"
( trap '' TERM HUP
  BASICFORTH_SESSION=0 BASICFORTH_PATH="$FORTH_LIB" $FORTH "$buf_dir/t.fs" > "$buf_dir/out" 2>/dev/null </dev/null &
  tp=$!; sig_guard "$tp" 45; sig_ready
  sleep 0.2; kill -TERM $tp; kill -HUP $tp; wait $tp; sig_unguard )
hw_check "an ignored signal stays ignored while buffered" "$(tr '\n' '|' < "$buf_dir/out")" "start|survived|"

rm -rf "$buf_dir"
# Pieces of every size, around and past the size of the buffer, arrive whole
# and in order.
buf_src='create b 20000 allot  : fill-b 20000 0 do i 26 mod [char] a + b i + c! loop ; fill-b
: sizes 200 0 do b i type loop  b 8191 type b 1 type b 8192 type b 8193 type b 0 type b 20000 type b 7 type ;'
buf_a=$(run_forth "$buf_src
: t buffered sizes cr ; t" | grep -a '^[a-z]\{9999\}' | cksum)
buf_b=$(run_forth "$buf_src
: t sizes cr ; t" | grep -a '^[a-z]\{9999\}' | cksum)
if [ "$buf_a" = "$buf_b" ] && [ "${buf_a##* }" -gt 60000 ]; then
    printf "  ${GREEN}PASS${NC}  pieces of every size arrive whole and in order\n"; ((passed++))
else
    printf "  ${RED}FAIL${NC}  buffered output differs\n    %s\n    %s\n" "$buf_a" "$buf_b"; ((failed++))
fi

# =========================================================================
section "The Compile Path"
# =========================================================================
# Every reference to a word compiles through compile_word, which picks a routine
# by the type code in the word's header (Flags2, offset 9). 100 is added so that
# no answer can be found in the input.

# The bits above it are other flags.
nt='(latest@) 9 + c@ 15 and 100 + .'
assert_result "type code: a colon word is 0"      ": w 1 ; $nt"               "100"
assert_result "type code: a deferred word is 1"   "defer w $nt"               "101"
assert_result "type code: a value is 2"           "5 value w $nt"             "102"
assert_result "type code: a :noname is 3"         ":noname 1 ; $nt"           "103"
assert_result "type code: a constant is 4"        "5 constant w $nt"          "104"
assert_result "type code: a created word is 5"    "create w $nt"              "105"
assert_result "type code: a variable is 5"        "variable w $nt"            "105"
assert_result "type code: does> makes it 6"       ": mk create , does> @ ; 5 mk w $nt"  "106"
assert_result "type code: a 2constant is 6"       "1 2 2constant w $nt"       "106"
assert_result "type code: does> on a constant"    ": d does> 1+ ; 5 constant w d $nt"   "106"
# does> on a colon definition is refused, and the word is left as it was.
assert_result "type code: does> leaves a colon word 0" \
    ": d does> 1+ ; : w 1 2 3 4 5 ; d
$nt"  "does>: the newest word is a colon definition
100"
# A marker run between create and does> leaves LATEST at an older word, which is
# not the word being patched and must keep its own code.
assert_result "type code: does> spares an unrelated word" \
    "5 constant k marker gone : mk create gone does> ; mk w $nt"  "104"
# Nothing that reads the code may take a new one for a value or a deferred word.
assert_error  "to refuses a variable"       'variable w 5 to w'     "w: not a value or deferred word"
assert_error  "to refuses a does> word"     ': mk create , does> @ ; 5 mk w 6 to w'  "w: not a value or deferred word"
assert_error  "is refuses a created word"   'create w '\'' + is w'  "w: not a deferred word"
assert_error  "action-of refuses a constant" '5 constant w action-of w'  "w: not a deferred word"

assert_result "a word of each kind, compiled" \
'5 constant k variable v 7 value u defer d : one 1 ; '\'' one is d
: mk create , does> @ ; 9 mk w create c 11 ,
: t k v ! v @ u d w c @ + + + + ; t . 30 to u t .'  "33 56"

# The table has an entry for every code the four bits can hold. The ones that
# belong to a data word read its record, so a colon word can only try the others.
assert_result "every other type code compiles a reference that runs" \
': w 3 ; (latest@) 9 + constant f2
variable sum 0 sum !
: try ( hi lo -- ) do i f2 c! s" : x w ; x sum +!" evaluate loop ;
1 0 try 4 3 try 16 7 try 0 f2 c! sum @ .'  "33"

# --- compiled in place ---
# How many bytes a definition holding one reference takes, plus 100: the only
# sign, without a disassembler, that the reference is not a call to the word.
cp_kinds=': patch does> [ ] ; 5 constant k  create c 3 ,  6 value u  defer d  create w 4 , patch
: sz (code-here) swap - 100 + . ;'
cp_sizes=': t1 k ; '\'' t1 sz  : t2 c ; '\'' t2 sz  : t3 u ; '\'' t3 sz  : t4 d ; '\'' t4 sz  : t5 w ; '\'' t5 sz'
case "$OPT_MODE $(run_forth ': b ; (code-here) '\'' b - 100 + .' | sed '/^> /d')" in
    "on 101"*)   cp_want="114 114 115 107 118" cp_onoff="106 114 106" ;;
    "on 112"*)   cp_want="120 124 124 124 124" cp_onoff="116 120 116" ;;
    "off 101"*)  cp_want="106 106 106 106 106" cp_onoff="106 114 106" ;;
    "off 112"*)  cp_want="116 116 116 116 116" cp_onoff="116 120 116" ;;
    *)           cp_want="unknown"             cp_onoff="unknown" ;;
esac
assert_result "in place: constant, create, value, defer, does>" \
    "$cp_kinds
$cp_sizes"  "$cp_want"
assert_result "in place: the same through postpone" \
    "$cp_kinds
: pk postpone k ; immediate : pc postpone c ; immediate : pu postpone u ; immediate
: pd postpone d ; immediate : pw postpone w ; immediate
$(echo "$cp_sizes" | sed 's/: \(t.\) \(.\) ;/: \1 p\2 ;/g')"  "$cp_want"
assert_result "postpone asks for the kind when it runs, not before" \
    ": patch does> @ 100 + ; create w 5 , : pw postpone w ; immediate
$cp_kinds
: t pw ; t @ ."  "5"
assert_result "(optimize) off makes the next reference a call, and only that" \
    "$cp_kinds
0 (optimize) ! : t1 k ; ' t1 sz  true (optimize) ! : t2 k ; ' t2 sz  0 (optimize) ! : t3 k ; ' t3 sz"  "$cp_onoff"

# ARM64 puts the low 12 bits of an address in the load or store that goes there, if
# they are a multiple of its size: the first and the last cell of a page, and the
# places inside a body that are no multiple of anything. `at` puts the cell of the
# next value there; the body of a created word is two cells further on.
cp_at='align here 5 value z1 '\'' z1 8 - @ swap - constant dist
: at ( u -- ) align dist - here - 4095 and allot ;  : lo ( xt -- ) 8 - @ @ 4095 and . ;'
assert_result "in place: at the first and the last cell of a page" "$cp_at
0 at 5 value v0  4088 at 6 value v8  0 at defer d0  4088 at defer d8  ' 1+ dup is d0 is d8
4080 at create c0 70 ,  4072 at create c8 80 ,  : mk create , does> @ ;  4080 at 90 mk w0  4072 at 100 mk w8
: t v0 d0 . v8 d8 . c0 @ . c8 @ . w0 . w8 .  9 to v0 3 +to v8 v0 . v8 .  1 c0 +! 2 c8 ! c0 @ . c8 c@ . ;
' v0 8 - @ 4095 and .  ' v8 8 - @ 4095 and .  ' c0 lo ' c8 lo ' w0 lo ' w8 lo  t" \
"0 4088 0 4088 0 4088 6 7 70 80 90 100 9 9 71 2"
assert_result "in place: at places that are no multiple of the size" \
'create b $1122334455667788 , $99AABBCCDDEEFF00 ,
: t b @ . b 1+ @ . b 3 + l@ . b 5 + w@ . b 7 + c@ . 0 b 1+ w! b @ . 0 b 9 + l! b 8 + @ . -1 b 5 + ! b @ . b 8 + @ . 1 b 3 + +! b @ . ;
hex t'  "1122334455667788 11223344556677 22334455 2233 11 1122334455000088 -6655450000000000 -BBAAFFFF78 -6655440000000001 -BBA9FFFF78"

# A number too wide for one short immediate, on both sides of zero.
assert_result "in place: constants of every width" \
'5000000000 constant a -5000000000 constant b -7 constant c 2147483648 constant d -2147483648 constant e
-1 1 rshift constant f f negate 1- constant g 0 constant z 65536 constant h
: t a . b . c . d . e . f . g . z . h . ; t' \
"5000000000 -5000000000 -7 2147483648 -2147483648 9223372036854775807 -9223372036854775808 0 65536"

# does> changes the kind of the word it patches, and only LATEST can be patched.
# Inside a definition LATEST is that definition. `-1 state !` is the one way to
# compile a reference to LATEST itself, and that has to be a call, or the does>
# that follows would leave it stale. The size of a bare compile, says which.
assert_result "a reference to LATEST is a call" \
'create w 5 , (code-here) -1 state ! w [ (code-here) swap - (code-here) '\'' w compile, (code-here) swap - = 100 + .'  "99"
assert_result "a reference compiled after does> runs the does> code" \
': patch does> @ 1+ ; create w 41 , patch : t w ; t .'  "42"
assert_result "does> after a later definition leaves a compiled reference alone" \
': patch does> 1+ ; create w 41 , : t w @ ; create x patch t . : t2 w @ 1+ ; t2 . x x - .'  "41 42 0"
assert_error  "create is refused while a definition is open" \
    ': t [ create w ] w ;'  "still open"
assert_result "in place through evaluate, and [ ... ]" \
': w@, s" w @ k +" evaluate ; immediate 40 constant k create w 2 , : t w@, ; t . : t2 [ k 1+ ] literal k + ; t2 .'  "42 81"
assert_result "in place inside :noname" \
'40 constant k variable v 2 v ! :noname k v @ + ; execute .'  "42"

# A value and a deferred word are read when the code runs.
assert_result "a compiled value sees a later to" \
'5 value u : t u 100 + . ; : s to u ; t 6 to u t 7 s t'  "105 106 107"
assert_result "a value on both sides of its own to" \
'5 value u : t u 1+ to u u 100 + . ; t t'  "106 107"
assert_result "a compiled deferred word sees a later is" \
'defer d : a 101 . ; : b 102 . ; : t d ; : s is d ; '\'' a is d t '\'' b is d t '\'' a s t'  "101 102 101"
assert_result "a deferred word takes and leaves its arguments" \
'defer d : t 40 2 d 100 + ; '\'' + is d t . '\'' - is d t .'  "142 138"
assert_result "a deferred word that calls itself" \
'defer d : f dup if 1- d 1+ then ; '\'' f is d : t 50 d 100 + ; t . depth 100 + .'  "150 100"
assert_result "an uninitialized deferred word names itself" \
'defer dd : t 1 dd 2 ; t
depth 100 + .'  "dd: uninitialized deferred word"
assert_result "...with the word it was given before is" \
'defer dd : t dd ; '\'' dd defer@ : one 101 . ; '\'' one is dd t is dd t'  "101 dd: uninitialized deferred word"

# does> children: the body address, then the shared code.
assert_result "a does> child, one cell" \
': konst create , does> @ ; 42 konst a : t a a + ; t .'  "84"
assert_result "a does> child that takes an index" \
': arr create cells allot does> swap cells + ; 5 arr a : put 5 0 do i 10 * i a ! loop ; : t 5 0 do i a @ . loop ; put t'  "0 10 20 30 40"
assert_result "a does> child and its >body agree" \
': mk create , does> ; 7 mk a : t a ; t '\'' a >body - 100 + . '\'' a execute t - 100 + . t @ 100 + .'  "100 100 107"
assert_result "does> code that calls another child" \
': konst create , does> @ ; 40 konst a : add create , does> @ a + ; 2 add b : t b ; t . b .'  "42 42"
assert_result "a 2constant and a 2variable" \
'40 2 2constant tw 2variable tv : t tw + . tw tv 2! tv 2@ - . ; t'  "42 38"

# A compiled reference keeps the word it was compiled against.
assert_result "a redefinition leaves compiled references alone" \
'1 constant k variable v 2 v ! 3 value u : f 4 ; defer d '\'' f is d
: t k . v @ . u . d . ; 11 constant k variable v 12 v ! 13 value u defer d t 103 to u t'  "1 2 3 4 1 2 3 4"
assert_result "marker leaves older references alone" \
'41 constant k variable v 1 v ! 5 value u : t k v @ + . u . ; marker m 9 constant k create v 9 , 9 value u : t k ; m
6 to u t : t2 k u + . ; t2'  "42 6 47"
assert_result "...and what replaces the forgotten words is right" \
'marker m 9 constant k : t k ; m marker m 8 constant k 7 value u : t k . u . ; t 6 to u t'  "8 7 8 6"

# What does not go through the table.
assert_result "in place next to locals, recurse, control flow and strings" \
'3 constant k variable v 2 value u
: a {: x :} x k + u * ; : f dup k > if k - recurse then ; : g k 0 do i v +! loop v @ ;
: h k case 2 of ." two" endof 3 of ." three" endof endcase ; : s s" abc" nip k + ; : e u if k exit then 9 ;
0 v ! 4 a . 11 f . g . h s . e .'  "14 2 3 three6 3"
assert_result "in place inside begin while repeat and ?do" \
'5 constant k variable v 0 value u : t 0 v ! begin v @ k < while 1 v +! u 2 + to u repeat u . v @ . k k ?do 9 . loop ; t'  "10 5"

# Every routine stops at the end of the code region, and the line is rolled back.
# The region is made to end where the test wants it to.
for cp_w in k c u d w; do
    assert_result "code space full in a run of: $cp_w" \
        "$cp_kinds
: many 300 0 do s\" $cp_w\" evaluate loop ; immediate  (regions) 8 + constant lim
(code-here) 900 + lim !
: t many ;
lim @ (code-here) - 100 + .
: t2 k 100 + . ; t2"  "code space full
1000  ok
105"
done

assert_result "compile, compiles a call"    ': c+ ['\''] + compile, ; immediate : t 2 40 c+ ; t .'  "42"
assert_result "compile, takes any kind"     '42 constant k : ck ['\''] k compile, ; immediate : t ck ; t .'  "42"
assert_result "(compile-name) compiles from a header" \
    '42 constant k (latest@) : t [ dup (compile-name) ] ; t . drop'  "42"
assert_result "postpone in a defining word" ': plus: ( n -- ) >r : r> postpone literal postpone + postpone ; ;
40 plus: more 2 more .'  "42"
assert_result "postpone of a constant and a variable" \
'6 constant k variable v 7 v ! : body postpone k postpone v postpone @ postpone * ; immediate
: t body ; t .'  "42"
assert_result "postpone of an immediate constant" '42 constant k immediate : t postpone k ; t .'  "42"
# s" ." and abort" choose by STATE when they are typed. A postponed one compiles
# whatever STATE is, so it works from between [ and ] too.
# One space ends the name that is read, and is not text. When a word runs one of
# them again, no name was read, so a space in front of that text is text.
assert_result 's" twice in one word: the second text keeps its space' \
': two postpone s" postpone s" ; immediate
: g two a" b" ." [" type ." ][" type ." ]" ; g
: g2 two  a"  b" ." [" type ." ][" type ." ]" ; g2'            "[ b][a] ok
[  b][ a] ok"
assert_result '." twice in one word: the same' \
': two postpone ." postpone ." ; immediate
: g two a" b" ; g
: g2 two  a"  b" ; g2'                                          "a b ok
 a  b ok"
assert_result 'abort" twice in one word: the same' \
': two postpone abort" postpone abort" ; immediate
: g two a" b" ; 0 1 g
1 0 g'                                                         "a
 b"
assert_result 'interpreted s" ." and abort" twice in one word: the same' \
': s2 ['\''] s" execute ['\''] s" execute ;  s2 a" b" ." [" type ." ][" type ." ]"
: p2 ['\''] ." execute ['\''] ." execute ;  p2 a" b"
: a2 0 ['\''] abort" execute 1 ['\''] abort" execute ;
a2 a" b"'                                                      "[ b][a] ok
a b ok
 b"
assert_result 's" after a word that read a name, and after an evaluate' \
': n" parse-word type postpone s" ; immediate  : e" s" 1 drop" evaluate postpone s" ; immediate
: g n" ab  cd" ." [" type ." ]" ;  : g2 e"  cd" ." [" type ." ]" ; g g2'  "[ cd][ cd]"
assert_result 'a postponed s" compiles between [ and ]' \
': ps postpone s" ;
: t [ ps two words" ] type ; ." <" t ." >" depth .'            "<two words>0"
assert_result 'a postponed ." compiles between [ and ]' \
': pd postpone ." ;
: t 1 . [ pd later" ] 2 . ; ." <" t ." >"'                    "<1 later2 >"
assert_result 'a postponed abort" compiles between [ and ]' \
": pa postpone abort\" ;
: t [ pa boom\" ] 7 . ;
0 t  1 ' t catch . depth ."                                    "7 boom
-2 1"
assert_result "...and all three as a word a definition runs" \
': ps postpone s" postpone type ; immediate
: pd postpone ." ; immediate
: pa postpone abort" ; immediate
: t ps a" pd b" 0 pa c" ; t'                                   "ab ok"
assert_result "...in a definition that is all on the way out of [" \
': p; postpone ; ;  : ps postpone s" ;
: t [ ps xy" p; t type state @ .'                              "xy0"
assert_error 'a postponed s" with no definition open is refused' \
': ps postpone s" ;
ps x"'                                                         "no definition is open: ps"
assert_result "...and compiles nothing, abort\" included" \
': pa postpone abort" ; : pd postpone ." ;
here 5
pa x"
pd x"
. here = .'                                                    "5 -1"
assert_result "typed ones still interpret" \
's" one" type ." two" 0 abort" three" : t s" 1" type ." 2" 0 abort" 3" ; t' "onetwo12"
assert_result "...between [ and ] too" \
': t [ ." now " s" xy" type ] 5 ; t .'                         "now xy5"
assert_error "postpone is compile-only" 'postpone dup'          "compile only: postpone"
assert_error "postpone names a word it cannot find" \
    ': t postpone nosuchword ;'                                "? nosuchword"

# The off switch. Set here, whichever way the suite itself is being run.
opt_run() { printf '%s\n' "$1" | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>&1 | sed '/^> /d'; }
opt_src='(optimize) @ 100 + . : t 6 7 * ; t . bye'
hw_check "BASICFORTH_OPTIMIZE unset: on"  "$(unset BASICFORTH_OPTIMIZE; opt_run "$opt_src")"       "99 42"
hw_check "BASICFORTH_OPTIMIZE=0: off"     "$(export BASICFORTH_OPTIMIZE=0; opt_run "$opt_src")"    "100 42"
hw_check "BASICFORTH_OPTIMIZE=1: on"      "$(export BASICFORTH_OPTIMIZE=1; opt_run "$opt_src")"    "99 42"
assert_result "(optimize) can be changed while running" \
'42 constant k 0 (optimize) ! : a k ; true (optimize) ! : b k ; a b + .'  "84"

# =========================================================================
section "Data Words: Code and Cells"
# =========================================================================
# A constant, a variable, a created word, a value, a deferred word and a does>
# child have the same few instructions and snap what they work on in two cells of
# data (docs/Defining_Words.md). Everything here runs with the optimizations on
# and again with them off, whichever way the suite was started.
#
# code gives a word's instructions and their length, from its header. snap notes
# the bytes of them, and kept? says if they are the same as before. lits counts
# the calls to forth_lit in them; where that is comes from a definition that
# holds a tick.
dw_pre=': code ( xt -- a u )  (xt>nt) 0= if 0 0 else (nt>code) then ;
create kept 200 allot
: snap ( xt -- )  code kept swap cmove ;
: kept? ( xt -- )  code dup 0> -rot kept over compare 0= and if ." same " else ." CHANGED " then ;
:noname ['\''] dup drop ; constant probe
probe c@ $E8 = constant x86?
: sx ( u bit -- n )  2dup and if 2* - else drop then ;
: calls ( a -- a2 )
    x86? if  dup c@ $E8 <> if drop 0 exit then  dup 1+ l@ $80000000 sx + 5 + exit  then
    dup l@ $FC000000 and $94000000 <> if drop 0 exit then
    dup l@ $3FFFFFF and $2000000 sx 4 * + ;
probe x86? 0= 4 and + calls constant lit
: lits ( xt -- )  0 swap code over + swap ?do  i calls lit = if 1+ then  x86? if 1 else 4 then +loop  . ;
: ones 1111 ; : twos 2222 ;
5 constant k   variable v  50 v !   create c 60 ,   7 value u   defer d  '\'' ones is d
: mk create , does> @ 1+ ;   80 mk w
: p1 does> @ 100 + ;  : p2 does> @ 200 + ;       \ for a created word
: q1 does> 1000 + ;  : q2 does> 2000 + ;         \ for one that pushes a number
: x1 does> execute 1+ ;  : x2 does> execute 2 + ;'
dw() {
    local out="" m
    for m in true false; do
        out+="$(run_forth "$dw_pre
$m (optimize) !
$2" | sed '/^> /d; /^\.\.\. /d; s/ *ok$//; s/redefined [^ ]* *//g' | tr -s '\n ' ' ')|"
    done
    hw_check "data words: $1"  "[$out]"  "[$3 |$3 |]"
}

# The check itself: a definition with one literal cell in it has one such call.
dw "lits finds a call to forth_lit"         ': t ['\''] dup drop ; '\'' t lits  : t2 5 ; '\'' t2 lits'  "1 0"
dw "no code of theirs calls forth_lit"      "defer e ' k lits ' v lits ' c lits ' u lits ' d lits ' e lits ' w lits"  "0 0 0 0 0 0 0"
dw "to, typed and compiled, writes no code of the value" \
    "' u snap 8 to u ' u kept? : t to u ; 9 t ' u kept? u ."  "same same 9"
dw "is, typed and compiled, writes no code of the deferred word" \
    "' d snap ' twos is d ' d kept? : t is d ; ' ones t ' d kept? d ."  "same same 1111"
dw "defer! writes no code of the deferred word" \
    "' d snap ' twos ' d defer! ' d kept? d ."  "same 2222"
dw "does> writes no code of a created word, once or twice" \
    "create x 5 , ' x snap p1 ' x kept? x . p2 ' x kept? x ."  "same 105 same 205"
dw "...nor of a constant, a value or a deferred word" \
    "5 constant x ' x snap q1 ' x kept? x . 6 value y ' y snap q1 ' y kept? y .
defer z ' ones is z ' z snap x1 ' z kept? z ."  "same 1005 same 1006 same 1112"

# Each kind, reached by its xt: typed, compiled, and as the action of another word.
dw "execute, typed"                         "' k execute . ' v execute @ . ' c execute @ . ' u execute . ' d execute . ' w execute ."  "5 50 60 7 1111 81"
dw "execute of a tick in a definition"      ": t ['] k execute . ['] v execute @ . ['] c execute @ . ['] u execute . ['] d execute . ['] w execute . ; t"  "5 50 60 7 1111 81"
dw "as the action of a deferred word"       "defer e ' k is e e . ' v is e e @ . ' c is e e @ . ' u is e e . ' d is e e . ' w is e : t e . ; t"  "5 50 60 7 1111 81"
dw "through compile,"                       ": x, compile, ; immediate : t [ ' k ] x, [ ' u ] x, [ ' d ] x, [ ' w ] x, . . . . ; t"  "81 1111 7 5"
dw "they leave the stack as they should"    ": t 9 k drop v drop c drop u drop d drop w drop . depth . ; t 9 ' k execute drop ' u execute drop ' d execute drop ' w execute drop . depth ."  "9 0 9 0"
dw "a constant of every width, by its xt"   "-1 constant a 5000000000 constant b -1 1 rshift negate constant e 0 constant f ' a execute . ' b execute . ' e execute . ' f execute ."  "-1 5000000000 -9223372036854775807 0"
dw "with the stack full they overflow"      ": t begin ['] k execute again ; t
depth . : t2 begin ['] u execute again ; t2
depth ."  "stack overflow 0 stack overflow 0"

# >body and the words that go by an xt.
dw ">body of each created kind"             "' v >body v = . ' c >body c = . ' c >body @ . ' w >body @ . : t ['] v >body ['] c >body ['] w >body ; t @ . @ . @ ."  "-1 -1 60 80 80 60 50"
dw ">body is where the word began, and on a cell" "create x here x = . ' x >body here = . here 7 and ."  "-1 -1 0"
dw ">body before and after does>"           "create x 5 , ' x >body p1 ' x >body = . ' x >body @ ."  "-1 5"
dw ">body of a value and a constant"        "' u >body . 8 to u ' u >body . ' k >body ."  "7 8 5"
dw ">body of other words comes back"        "' dup >body drop ' ones >body drop depth ."  "0"

# to, is, defer!, defer@ and action-of.
dw "to, typed: every way to read the value" ": t u ; 8 to u u . t . ' u execute ."  "8 8 8"
dw "to, compiled: every way to read it"     ": t u ; : s to u ; : s8 8 to u ; 9 s u . t . ' u execute . s8 u . t . ' u execute ."  "9 9 9 8 8 8"
dw "is, typed: every way to run it"         ": t d ; ' twos is d d . t . ' d execute ."  "2222 2222 2222"
dw "is, compiled: every way to run it"      ": t d ; : s is d ; : s2 ['] twos is d ; s2 d . t . ' d execute . ' ones s d . t . ' d execute ."  "2222 2222 2222 1111 1111 1111"
dw "defer!, typed and compiled"             ": t d ; : s ['] d defer! ; ' twos ' d defer! t . ' ones s t ."  "2222 1111"
dw "defer@ and action-of, typed and compiled" "' d defer@ ' ones = . action-of d ' ones = . ' twos is d : t ['] d defer@ ; t ' twos = . action-of d ' twos = ."  "-1 -1 -1 -1"
dw "to on a deferred word sets its action"  "' twos to d d . : t to d ; ' ones t d ."  "2222 1111"
dw "each value and deferred word has its own" "1 value a 2 value b defer e defer f 3 to a 4 to b ' ones is e ' twos is f a . b . e . f . u . d ."  "3 4 1111 2222 7 1111"
dw "an uninitialized one still says so"     "defer e ' e execute
: t e ; t
' ones is e t ."  "e: uninitialized deferred word e: uninitialized deferred word 1111"
dw "see reports what a deferred word runs"  "defer e see e ' ones is e see e"  "see: e defined, but no source captured \\ currently: uninitialized see: e defined, but no source captured \\ currently: ' ones is e"
for dw_x in 'k' 'v' 'u' 'w' 'ones' 'dup'; do
    dw "defer! refuses what is no deferred word: $dw_x" "' dup ' $dw_x defer!
u . ' ones ' d defer! d ."  "defer!: not a deferred word 7 1111"
done
dw "defer! refuses one that does> has changed" "defer e x1 ' dup ' e defer!"  "defer!: not a deferred word"
for dw_x in 'k' 'v' 'c' 'u' 'w' 'ones' 'dup'; do
    dw "defer@ refuses what is no deferred word: $dw_x" "' $dw_x defer@
depth . ' d defer@ ' ones = ."  "defer@: not a deferred word 0 -1"
done
dw "defer@ refuses it when compiled, and can be caught" ": t defer@ ; ' k ' t catch . drop ' d t ' ones = ."  "defer@: not a deferred word -1 -1"
dw "defer@ refuses one that does> has changed" "defer e ' ones is e x1 ' e defer@"  "defer@: not a deferred word"

# does> on a colon definition or a :noname has nothing to change: an error, and
# the word still runs as it was written.
dw "does> refuses a colon definition, which stays as it was" ": x 1 2 3 4 5 6 7 8 + + + + + + + ; q1
x . q2
x . : y x ; y ."  "does>: the newest word is a colon definition 36 does>: the newest word is a colon definition 36 36"
dw "does> refuses an empty colon definition" ": x ; q1
5 x . depth ."  "does>: the newest word is a colon definition 5 0"
dw "does> refuses a :noname, which stays as it was" "variable h :noname 1 2 3 4 5 6 7 8 + + + + + + + ; h ! q1
h @ execute . depth ."  "does>: the newest word is a colon definition 36 0"
dw "does> refuses the defining word itself" ": x does> 1+ ; x
5 constant j x j ."  "does>: the newest word is a colon definition 6"
dw "does> on a colon definition can be caught" ": x 5 ; ' q1 catch . x ."  "does>: the newest word is a colon definition -1 5"

# does>. A reference to a word while it is LATEST, which only `-1 state !` can
# compile, has to be a call, since does> can still change what the word does.
dw "a reference to LATEST calls the word, which a later does> changes" \
    "create x 5 , (code-here) -1 state ! x [ calls ' x = . ' x p1 execute ."  "-1 105"
dw "references compiled after it run the new code, older words keep theirs" \
    ": o c @ ; create x 5 , p1 : t x ; t . o . create y 6 , p2 : t2 x y ; t2 . . t ."  "105 60 206 105 105"
dw "a tick taken before does> follows it"   "create x 5 , ' x p1 execute ."  "105"
dw "does> twice: the last one holds"        "create x 5 , ' x p1 x . dup execute . p2 x . execute . : t x ; t ."  "105 105 205 205 205"
dw "does> on a constant, twice"             "5 constant x ' x q1 x . dup execute . q2 1 , x . execute . : t x ; t ."  "1005 1005 2005 2005 2005"
dw "does> on a value, twice"                "5 value x ' x q1 x . dup execute . q2 1 , x . execute . : t x ; t ."  "1005 1005 2005 2005 2005"
dw "does> on a deferred word, twice"        "defer x ' ones is x ' x x1 x . dup execute . x2 1 , x . execute . : t x ; t ."  "1112 1112 1113 1113 1113"
dw "each child keeps its own"               ": arr create cells allot does> swap cells + ; 3 arr a 3 arr b 7 1 a ! 8 1 b ! 1 a @ . 1 b @ . 1 ' a execute @ . 1 ' b execute @ ."  "7 8 7 8"

# marker
dw "marker forgets words of every kind"     "marker m 1 constant k variable v 2 v ! create c 3 , 4 value u defer d ' twos is d 5 mk w m k . v @ . c @ . u . d . w ."  "5 50 60 7 1111 81"
dw "...leaves the older ones their cells, and gives the room back" \
    "unused marker m 1 constant kk 2 value uu defer dd create cc 5 mk ww 8 to u ' twos is d m unused = . u . d . 3 value uu uu . : t uu ; 4 to uu t ."  "-1 8 2222 3 4"

# The end of the data region, at each place in each kind: some do not fit, some do,
# none runs past the end, and what was there before is as it was.
for dw_x in "5 constant" "5 value" "variable" "create" "defer" "5 mk"; do
    dw_src="$dw_pre
variable past  : fill unused swap - allot ;"
    for i in {0..64..2}; do dw_src+="
marker gone $i fill $dw_x a unused 0< past +!
gone u . d . 100000 unused < ."; done
    dw_src+="
past @ 100 + ."
    dw_out=$(run_forth "$dw_src" | sed '/^> /d')
    dw_no=$(grep -c '^data space full' <<< "$dw_out")
    hw_check "data words: the data space full in the middle of: $dw_x" \
        "$(grep -c '7 1111 -1' <<< "$dw_out") $((dw_no > 5 && dw_no < 33)) $(tail -1 <<< "$dw_out")"  "33 1 100 "
done
# The same for the end of the code region, where the stub goes.
for dw_x in "5 constant" "5 value" "variable" "create" "defer" "5 mk"; do
    dw_src="$dw_pre
variable past  (regions) 8 + constant lim  lim @ constant end"
    for i in {0..96..3}; do dw_src+="
marker gone (code-here) $i + lim ! $dw_x a (code-here) lim @ > past +!
end lim ! gone u . d . (code-here) 100000 + end < ."; done
    dw_src+="
past @ 100 + ."
    dw_out=$(run_forth "$dw_src" | sed '/^> /d')
    dw_no=$(grep -c '^code space full' <<< "$dw_out")
    hw_check "data words: the code space full in the middle of: $dw_x" \
        "$(grep -c '7 1111 -1' <<< "$dw_out") $((dw_no > 5 && dw_no < 33)) $(tail -1 <<< "$dw_out")"  "33 1 100 "
done

# A worker may run to and is, and a definition of the REPL's that names the words
# may be compiled at the same time. The two meet: the worker goes on until it is
# told to stop, and the counts say that both did some work.
dw_thr=$(printf '%s\n' "$dw_pre" 'require threads.fs
variable stop  variable turns  variable bad
: work  begin  turns @ dup to u  1 and if ['\''] ones else ['\''] twos then is d
        u turns @ <> if 1 bad +! then  1 turns +!  stop @ until ;
: define  s" : t u drop d dup 1111 = swap 2222 = or 0= if 1 bad +! then k v @ + ;" evaluate ;
: check  s" t" evaluate 55 <> if 1 bad +! then ;
'\'' u snap  : u-ok '\'' u kept? ;
: go  ['\''] work thread drop  begin turns @ until
      400 0 do s" marker gone" evaluate define check s" gone" evaluate loop
      turns @ >r  begin turns @ r@ 1000 + > until  r> drop
      1 stop !  join . . ;
go bad @ . turns @ 1000 > .  u turns @ 1- = .  d 2222 turns @ 1- 1 and 1111 * - = .
u-ok 5 to u : after u k + ; after .' \
    | BASICFORTH_PATH="$FORTH_LIB" timeout 60 $FORTH 2>&1 | sed '/^> /d; /^\.\.\. /d; s/ *ok$//; s/redefined [^ ]* *//g' | tr -s '\n ' ' ')
hw_check "data words: a worker runs to and is while the REPL compiles"  "[$dw_thr]"  "[ 0 0 0 -1 -1 -1 same 10 ]"

# =========================================================================
section "Tail Calls: What a Program Can See"
# =========================================================================
# With the optimizations on, a definition that ends in a call ends in a jump, and
# the word it jumps to finds its caller's return address gone. Everything here
# has to print the same with them off, so none of it says which was compiled.
# Each word named p and a letter prints that letter: a letter missing is a word
# that was returned past.
tc_p=': pa 65 emit ; : pb 66 emit ; : pc 67 emit ; : pd 68 emit ; : pe 69 emit ; : pf 70 emit ; : [[ 91 emit ; : ]] 93 emit cr ;'
# A word this short is compiled in place, and then there is nothing to jump to. One
# with `[ ]` in it is always called, so each case is run as it is and again with that
# at the end of every definition.
tc() { assert_result "$1" "$tc_p
$2"  "$3"
    assert_result "$1 (every word called)" "$(sed 's/ ;/ [ ] ;/g' <<< "$tc_p
$2")"  "$3"; }
# The size of an empty definition says which architecture this is.
case "$(run_forth ': b ; (code-here) '\'' b - 100 + .' | sed '/^> /d')" in
    101*) tc_arch=x86 ;;
    112*) tc_arch=arm64 ;;
    *)    tc_arch=unknown ;;
esac

# --- words that drop return addresses ---
# The first two are what a rule must get right that looks at the callee alone, or
# only at the callee's own body: each of those printed one letter less.
tc "a callee that returns past its caller" \
    ': a1 65 emit r> drop ; : a2 a1 ; : a3 a2 66 emit ; : a4 a3 67 emit ; [[ a4 ]]'  "[ABC]"
tc "a callee that returns past two callers" \
    ': b1 r> r> 2drop ; : b2 b1 68 emit ; : b3 b2 ; : b4 b3 69 emit ; : b5 b4 70 emit ; [[ b5 ]]'  "[EF]"
tc_t=': t1 pa c ; : t2 t1 ; : t3 t2 ;'
tc "r> drop one tail call down" \
    ": c r> drop ; : t1 c ; : u t1 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[BCD]"
tc "r> drop, reached through two tail calls" \
    ": c r> drop ; $tc_t : u t2 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[ABCD]"
tc "r> drop, reached through three tail calls" \
    ": c r> drop ; $tc_t : u t3 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[ABCD]"
tc "two dropped, one tail call down" \
    ": c r> r> 2drop ; : t1 pa c ; : u t1 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[ACD]"
tc "two dropped, reached through two tail calls" \
    ": c r> r> 2drop ; $tc_t : u t2 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[ABCD]"
tc "two dropped, reached through three tail calls" \
    ": c r> r> 2drop ; $tc_t : u t3 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[ABCD]"
tc "three dropped, reached through three tail calls" \
    ": c r> r> r> 2drop drop ; $tc_t : u t3 pb ; : v u pc ; : w v pd ; [[ w ]]"  "[ABCD]"
tc "a tail call at exit to a word that returns past it" \
    ": c r> drop ; : t1 pa if c exit then pe ; : u t1 pb ; : v u pc ; [[ 1 v 0 v ]]"  "[ABCAEBC]"
tc "r> drop under a word that calls it in the middle" \
    ": c r> drop ; : t1 c pe ; : t2 t1 ; : u t2 pb ; : v u pc ; [[ v ]]"  "[BC]"
tc "a word that keeps its caller's address and puts it back" \
    ": c r> pa >r ; : t1 c ; : t2 t1 ; : u t2 pb ; [[ u ]]"  "$([ $tc_arch = x86 ] && echo '[AB]' || echo '[A')"
tc "a balanced >r r> is not in the way" \
    ": c >r pa r> ; : t1 c ; : t2 t1 1+ ; : u 5 t2 r@ drop 100 + ; [[ u . ]]"  "[A106 ]"
# >r puts back one cell and an ARM64 frame is two, so the usual rdrop is a word
# only x86-64 can have.
if [ $tc_arch = x86 ]; then
    tc "a word of the program's own that drops for its caller" \
        ': rdrop r> r> drop >r ; : t1 pa rdrop ; : t2 t1 ; : u t2 pb ; : v u pc ; [[ v ]]'  "[ABC]"
    tc "...and one more caller up" \
        ': rdrop r> r> drop >r ; : r2 rdrop ; : t1 5 >r pa rdrop pb ; : t2 t1 ; : v t2 pc ; [[ v ]]'  "[ABC]"
    tc "a word that pushes for its caller" \
        ': to-r r> swap >r >r ; : from-r r> r> swap >r ; : t1 7 to-r pa from-r ; : t2 t1 100 + ; [[ t2 . ]]'  "[A107 ]"
fi

# --- a word reached by its xt ---
tc_d=': act pd r> drop ; : act2 pd r> r> 2drop ;'
tc "a deferred action that ends in r> drop" \
    "$tc_d defer d ' act is d : w pa d ; : v w pb ; : u v pc ; [[ u ]]"  "[ADBC]"
tc "a deferred action that drops two" \
    "$tc_d defer d ' act2 is d : w pa d ; : v w ; : u v pb ; : t u pc ; [[ t ]]"  "[ADBC]"
tc "a deferred action, in the middle of a word" \
    "$tc_d defer d ' act2 is d : w pa d pe ; : v w ; : u v pb ; : t u pc ; [[ t ]]"  "[ADBC]"
tc "an executed word that ends in r> drop" \
    "$tc_d : w pa ['] act execute ; : v w pb ; : u v pc ; [[ u ]]"  "[ADBC]"
tc "an executed word that drops two" \
    "$tc_d : w pa ['] act2 execute ; : v w ; : u v pb ; : t u pc ; [[ t ]]"  "[ADBC]"
tc "the same through compile," \
    "$tc_d : w pa [ ' act2 compile, ] ; : v w ; : u v pb ; : t u pc ; [[ t ]]"  "[ADBC]"
tc "the same through postpone" \
    "$tc_d : pact postpone act2 ; immediate : w pa pact ; : v w ; : u v pb ; : t u pc ; [[ t ]]"  "[ADBC]"
tc "a deferred word that takes on a new action" \
    "$tc_d defer d : w pa d ; : v w pb ; : u v pc ; ' pe is d [[ u ' act is d u ' pf is d u ]]"  "[AEBCADBCAFBC]"

# --- loops ---
# What is past the open loop on the return stack is the way back, and how much
# of it a pair of cells covers depends on the machine.
tc "unloop exit, with a call before it" \
    ': t 5 0 do i 2 = if unloop pa exit then pb loop pc ; [[ t pd ]]'  "[BBAD]"
tc "unloop unloop exit out of two loops" \
    ': t 2 0 do 2 0 do i j + 2 = if unloop unloop pa exit then pb loop loop pc ; : u t pd ; [[ u ]]'  "[BBBAD]"
tc "unloop in each arm" \
    ': t 3 0 do i 1 = if unloop pa exit else i 2 = if unloop pb exit then then pc loop pd ; : u t pe ; [[ u ]]'  "[CAE]"
tc "leave, and a tail call after the loop" \
    ': t 5 0 do i 2 = if leave then pb loop pa ; : u t pc ; [[ u ]]'  "[BBAC]"
tc_u=': u1 q ; : u2 u1 pb ; : u3 u2 pc ; : u4 u3 pd ; : u5 u4 pe ; : u6 u5 pf ; [[ u6 ]]'
if [ $tc_arch = x86 ]; then tc_w="CDEF" tc_w3="EF"; else tc_w="BCDEF" tc_w3="CDEF"; fi
tc "unloop unloop exit out of one loop" \
    ": q 1 0 do pa unloop unloop exit loop ; $tc_u"  "[A$tc_w]"
tc "three unloops out of one loop" \
    ": q 1 0 do pa unloop unloop unloop exit loop ; $tc_u"  "[A$tc_w3]"
tc "one unloop too many, past an exit that was not taken" \
    ": q 1 0 do pa unloop 0 if exit then unloop exit loop ; $tc_u"  "[A$tc_w]"
tc "one unloop too many, on one path of two" \
    ": q 1 0 do pa 1 if unloop then unloop exit loop ; $tc_u"  "[A$tc_w]"
tc "unloop with no loop open" \
    ": q pa unloop ; $tc_u"  "[A$tc_w]"
tc "unloop after its loop has ended" \
    ": q 1 0 do pa loop unloop ; $tc_u"  "[A$tc_w]"
# x86-64 has the return address itself on the return stack.
if [ $tc_arch = x86 ]; then
    tc_in=": in-k1 ['] k1 dup 8 + within if pa else pb then ;"
    tc "r@ reads a return address" \
        ": q r@ ; : k1 q ; : k2 k1 ; $tc_in [[ k2 in-k1 ]]"  "[A]"
fi

# --- machine code by hand ---
# One instruction that drops a return address: pop %rax, and ldp x29, x30.
if [ $tc_arch = x86 ]; then tc_pop='$58 1 (code,)'; else tc_pop='$a8c17bfd 4 (code,)'; fi
if [ $tc_arch = x86 ]; then tc_nop='$90 1 (code,)'; else tc_nop='$d503201f 4 (code,)'; fi
tc "a return address dropped by hand-laid code" \
    ": h pa [ $tc_pop ] ; : h1 h ; : h2 h1 pb ; : h3 h2 pc ; [[ h3 ]]"  "[ABC]"
tc "...laid down by a word" \
    ": pop, $tc_pop ; : h pa [ pop, ] ; : h1 h ; : h2 h1 pb ; : h3 h2 pc ; [[ h3 ]]"  "[ABC]"
tc "...by an immediate word" \
    ": pop, $tc_pop ; immediate : h pa pop, ; : h1 h ; : h2 h1 pb ; : h3 h2 pc ; [[ h3 ]]"  "[ABC]"
tc "...eight bytes of it at once" \
    ": h pa [ $([ $tc_arch = x86 ] && echo '$9090909090909058' || echo '$d503201fa8c17bfd') 8 (code,) ] ; : h1 h ; : h2 h1 pb ; : h3 h2 pc ; [[ h3 ]]"  "[ABC]"
tc "hand-laid code around calls" \
    ": h [ $tc_nop ] pa [ $tc_nop ] pb ; : h1 h ; : h2 h1 pc ; [[ h2 ]]"  "[ABC]"
tc "hand-laid code between a call and the end" \
    ": h pa [ $tc_nop ] ; : h1 h pb ; [[ h1 ]]"  "[AB]"
tc "data laid down inside a definition, and jumped over" \
    ": h 0 if [ 1234 8 (code,) 5678 8 (code,) ] then pa ; : h1 h ; : h2 h1 pb ; [[ h2 ]]"  "[AB]"

# --- does> ---
tc "a does> child in tail position" \
    ': mk create , does> @ ; 5 mk five : t five ; : t2 t ; : u t2 100 + ; [[ u . ]]'  "[105 ]"
tc "a does> child that returns past its caller" \
    ': mk create does> drop pa r> drop ; mk ch : c1 ch ; : c2 c1 pb ; : c3 c2 pc ; [[ c3 ]]'  "[ABC]"
tc "a does> child that calls such a word" \
    ': c pa r> r> 2drop ; : mk create does> drop c ; mk ch : c1 ch ; : c2 c1 pb ; : c3 c2 pc ; [[ c3 ]]'  "[ABC]"
tc "a does> body that ends in a tail call" \
    ': mk create , does> @ 100 + . ; 5 mk ch : c1 ch ; : c2 c1 pb ; [[ c2 ]]'  "[105 B]"
tc "a defining word in tail position" \
    ': mk create , does> @ ; : mk5 5 mk ; : mk5b mk5 ; mk5 v1 mk5b v2 : t v1 v2 + 100 + . ; [[ t ]]'  "[110 ]"
tc "create and constant in tail position" \
    ': con constant ; : arr create cells allot ; : var 7 create , ; 5 con c5 3 arr a3 var v7 [[ c5 v7 @ 100 + + . ]]'  "[112 ]"
tc "a word that uses does> through postpone" \
    ': mk create , postpone does> ; immediate : dd create , does> @ pa ; 9 dd x : t x ; : u t 100 + . ; [[ u ]]'  "[A109 ]"
tc "does> with nothing after it" \
    ': mk create , does> ; 6 mk x : t x ; [[ t @ 100 + . ]]'  "[106 ]"

# --- locals ---
tc "a word with locals ends in a call" \
    ': t {: a b :} b a - 100 + . ; : u t pb ; [[ 3 9 u (lp@) (lp0@) = . ]]'  "[106 B-1 ]"
tc "locals released before each way out" \
    ': t {: a :} a 0= if pa exit then a 1 = if pb exit then a 100 + . ; [[ 0 t 1 t 7 t (lp@) (lp0@) = . ]]'  "[AB107 -1 ]"
tc "a word with locals calls another in tail position" \
    ': s {: x y :} x y * 100 + . ; : t {: a b c :} a b + c s ; : u {: q :} q q q t ; [[ 3 u (lp@) (lp0@) = . ]]'  "[118 -1 ]"
tc "a word with locals calls itself at exit" \
    ': t {: n acc :} n if n 1- acc n + recurse exit then acc 100 + . ; [[ 10 0 t (lp@) (lp0@) = . ]]'  "[155 -1 ]"
tc "a word with locals calls itself at the end" \
    ': t {: n acc :} n 0= if acc 100 + . exit then n 1- acc n + recurse ; [[ 10 0 t (lp@) (lp0@) = . ]]'  "[155 -1 ]"
tc "locals and a word that returns past its caller" \
    ': c pa r> drop ; : t {: x :} x . c ; : u 7 t pb ; : v u pc ; [[ v ]]'  "[7 ABC]"

# --- catch and throw ---
tc "throw through tail calls" \
    ": t 105 throw ; : t1 t ; : t2 pa t1 ; [[ ' t2 catch . depth . ]]"  "[A105 0 ]"
tc "throw itself in tail position" \
    ": t throw ; : t1 pa t ; : c ['] t1 catch ; : c1 105 c ; [[ c1 . drop ]]"  "[A105 ]"
tc "catch in tail position" \
    ": t pa 105 throw ; : c ['] t catch ; : c1 c ; : c2 c1 . pb ; [[ c2 ]]"  "[A105 B]"
tc "catch in tail position, and nothing thrown" \
    ": c ['] pa catch ; : c1 c ; : c2 c1 . pb ; [[ c2 ]]"  "[A0 B]"
tc "throw out of tail calls that hold locals" \
    ": t {: a :} a throw ; : t1 {: b c :} b t ; : t2 {: d :} d 9 t1 ; [[ 105 ' t2 catch . drop (lp@) (lp0@) = . ]]"  "[105 -1 ]"
tc "catch inside a tail-called word, twice over" \
    ": t 105 throw ; : c ['] t catch 100 + throw ; : d c ; [[ ' d catch . ]]"  "[205 ]"
tc "abort in tail position goes to the prompt" \
    ': t pa abort ; : u t pb ;
u
[[ pc ]]'  "[C]"

# --- exit ---
tc "a tail call at exit in an if" \
    ': t if pa exit then pb ; : u t pc ; [[ 1 u 0 u ]]'  "[ACBC]"
tc "a tail call at exit in an else" \
    ': t if pa else pb exit then pc ; : u t pd ; [[ 1 u 0 u ]]'  "[ACDBD]"
tc "a tail call in both arms, and one return" \
    ': t if pa else pb then ; : u t pd ; [[ 1 u 0 u ]]'  "[ADBD]"
tc "a tail call before then" \
    ': t if pa then ; : u t pd ; [[ 1 u 0 u ]]'  "[ADD]"
tc "a tail call at exit in begin again" \
    ': t begin 1- dup 0= if drop pa exit then pb again ; : u t pc ; [[ 3 u ]]'  "[BBAC]"
tc "a tail call at exit in begin while repeat" \
    ': t begin dup while 1- dup 1 = if drop pa exit then pb repeat drop pc ; : u t pd ; [[ 3 u 0 u ]]'  "[BADCD]"
tc "a tail call after begin until" \
    ': t begin pb 1- dup 0= until pa drop ; : u t pd ; [[ 2 u ]]'  "[BBAD]"
tc "a call, then begin: the loop comes back to the exit" \
    ': t pa begin exit again ; : u t pb ; [[ u ]]'  "[AB]"
tc "a tail call at exit in do" \
    ': t 3 0 do i 1 = if unloop pa exit then pb loop pc ; : u t pd ; [[ u ]]'  "[BAD]"
tc "a tail call at exit in case" \
    ': t case 1 of pa exit endof 2 of pb endof 3 of pc exit endof pd endcase ; : u t pe ; [[ 1 u 2 u 3 u 4 u ]]'  "[AEBECEDE]"
tc "exit and then the end" \
    ': t pa exit ; : u t pb ; [[ u ]]'  "[AB]"
tc "two exits in a row" \
    ': t pa exit exit ; : u t pb ; [[ u ]]'  "[AB]"
tc "a :noname that ends in a call" \
    ':noname pa pb ; constant x : t x execute pc ; [[ t x execute ]]'  "[ABCAB]"

# --- what the compiler lays down itself ---
tc "strings, to and postpone at the end of a definition" \
    ': s ." xy" ; : s1 s ; 5 value v : sv to v ; : sv1 sv ; : dup, postpone dup ; immediate : t 4 dup, + ;
[[ s1 107 sv1 v . t 100 + . ]]'  "[xy107 108 ]"
tc 's" at the end of a definition' \
    ': s s" xyz" ; : s1 s ; : s2 s1 type ; [[ s2 ]]'  "[xyz]"
tc "a constant, a variable and a value at the end" \
    '105 constant k variable v 106 value u : c1 k ; : c2 v ; : c3 u ; 107 v ! [[ c1 . c2 @ . c3 . ]]'  "[105 107 106 ]"
tc "a word redefined over itself" \
    ': pa pa pb ; : pa pa pc ; [[ pa ]]'  "[ABC]"

# --- recursion ---
tc "recurse at the end" \
    ': t dup 0= if drop pb exit then pa 1- recurse ; : u t pc ; [[ 3 u ]]'  "[AAABC]"
tc "recurse at exit" \
    ': t dup if pa 1- recurse exit then drop pb ; : u t pc ; [[ 3 u ]]'  "[AAABC]"
tc "recurse before then" \
    ': t dup if pa 1- recurse then ; : u t drop pc ; [[ 3 u ]]'  "[AAAC]"
tc "recurse that is not last" \
    ': t dup if 1- recurse pa then ; : u t drop pc ; [[ 3 u ]]'  "[AAAC]"
tc "recurse at more exits than are noted" \
    "$(printf ': t dup 40 > if drop pb exit then '; for tc_i in $(seq 0 40); do printf 'dup %d = if 1+ recurse exit then\n' $tc_i; done; echo 'pc ; : u t pd ; [[ 0 u 7 u 39 u ]]')"  "[BDBDBD]"
# In a definition that touches return addresses the depth it is at is something
# it can see, whichever side of the recurse the r> is on.
tc "recurse at the end of a word that returns past its caller" \
    ': t dup 0= if drop pb r> drop exit then pa 1- recurse ; : u t pc ; : v u pd ; [[ 0 v 2 v ]]'  "[BDAABCD]"
tc "recurse at exit in a word that returns past its caller" \
    ': t dup if pa 1- recurse exit then drop pb r> drop ; : u t pc ; : v u pd ; [[ 0 v 2 v ]]'  "[BDAABCD]"
tc "recurse at exit, with hand-laid code after it" \
    ": t dup if pa 1- recurse exit then drop pb [ $tc_pop ] ; : u t pc ; : v u pd ; [[ 0 v 2 v ]]"  "[BDAABCD]"
tc "recurse in a does> body calls the defining word" \
    ': mk dup 0= if drop pb exit then create , does> pa @ recurse ; 0 mk 5 mk x : t 0 [ '\'' x drop ] mk ; [[ t ]]'  "[B]"

# --- a colon word that does> is run on ---
# It is refused, so the word stays clean and a call that ends a definition is
# still a jump to it.
tc "a colon word that does> was run on is as it was" \
    ': pt does> drop r> drop ; : w pa ; pt
: t w ; : u t pb ; : v u pc ; [[ v ]]'  "does>: the newest word is a colon definition
[ABC]"

# --- the switch, moved while running ---
tc "a word compiled with the switch off keeps its rules" \
    '0 (optimize) ! : a1 pa r> drop ; true (optimize) ! : a2 a1 ; : a3 a2 pb ; : a4 a3 pc ; [[ a4 ]]'  "[ABC]"
tc "...through one that was compiled with it on" \
    ': a1 pa r> r> 2drop ; 0 (optimize) ! : a2 a1 pd ; true (optimize) ! : a3 a2 ; : a4 a3 pb ; : a5 a4 pc ; [[ a5 ]]'  "[ABC]"
tc "the switch turned inside a definition" \
    ': t [ 0 (optimize) ! ] dup if 1- recurse exit then [ true (optimize) ! ] drop pa ; : u t pb ; [[ 3 u ]]'  "[AB]"

# --- a definition given up ---
tc "an abandoned definition leaves nothing for the next" \
    ': bad r> [ 1 1 (code,) ] 2 0 do unloop unloop nosuchword
: t pa ; : u t pb ; [[ u ]]'  "[AB]"
tc "a word that returns past its caller, after an abandoned one" \
    ': bad pa pb nosuchword
: a1 65 emit r> drop ; : a2 a1 ; : a3 a2 66 emit ; : a4 a3 67 emit ; [[ a4 ]]'  "[ABC]"
tc "a loop left open by abort is not open in the next definition" \
    ": bad 2 0 do [ abort
: q pa unloop ; $tc_u"  "[A$tc_w]"

# =========================================================================
section "Tail Calls: What Gets Compiled"
# =========================================================================
# Each body is compiled twice, with the switch off and then on, and the answer is
# how many of its ways out became jumps: every one saves the return after the
# call, 1 byte on x86-64 and 4 on ARM64. The definitions set the switch
# themselves, so these hold in both modes, and the answers are the same on both
# architectures. The words p and r are clean and not clean. (A comparison in front
# of an if would change the size as well, and so would a primitive that is copied
# in place, so there are none here: iv, du, mi and dr are words that call them. The
# `[ ]` in each keeps it from being compiled in place itself. Two numbers in a row are
# pushed in 5 bytes less than one by one on x86-64, and on ARM64 in one instruction less,
# which is allowed for: tj_push2. In front of `do` they are not pushed at all: tj_do.)
case "$(run_forth ': b ; (code-here) '\'' b - 100 + .' | sed '/^> /d')" in
    112*) wk_arch=arm64 ;;
    *)    wk_arch=x86 ;;
esac
tj_do=30; [ $wk_arch = arm64 ] && tj_do=5
tj_push2=5; [ $wk_arch = arm64 ] && tj_push2=1
tj_pre=': p [ ] 1 drop ; : r r> drop ; : q r ; defer d '\'' p is d
: iv [ ] invert ; : du [ ] dup ; : mi [ ] 1- ; : dr [ ] drop ;
: mk create , does> @ drop ; 1 mk w  : mkr create does> r> 2drop ; mkr wr
: u1 ; (code-here) '\'' u1 - 1 = [if] 1 [else] 4 [then] constant unit'
tj() {  # <name> <body> <ways out that are jumps> [<lines to run first>]
    assert_result "$1" "$tj_pre
$4
0 (optimize) ! : t1 $2 ; (code-here) ' t1 -
true (optimize) ! : t2 $2 ; (code-here) ' t2 - - unit / 100 + ."  "$((100 + $3))"
}
tj "a colon word"                          'p'                 1
tj "a primitive"                           'depth'             1
tj "a word that is not clean"              'r'                 0
tj "a word that calls one that is not"     'q'                 0
tj "execute"                               "['] p execute"     0
tj "a primitive that has to be called"     "1 [ ' >r compile, ' r> compile, ]"  0
tj "a word compiled by its xt"             "[ ' p compile, ]"  0
tj "nothing, after a call"                 'p 5'               0
tj "an empty definition"                   ''                  0
tj "a string after its call"               's" abc"'           $((0 + tj_push2))
tj "type, after a string"                  '." abc"'           $((1 + tj_push2))
tj "exit in an if, and the end"            'iv if p exit then p'  2
tj "exit twice"                            'du if p exit then du if p exit then p'  3
tj "a return that then lands on"           'iv if p then'      0
tj "a return that else and then land on"   'iv if p else p then'  0
tj "a call after then"                     'iv if du dr then p'  1
tj "exit in a begin"                       'begin du if p exit then mi again'  1
tj "after until"                           'begin du until p'  1
tj "a return that until falls to"          'begin p du until'  0
tj "after a loop"                          '5 0 do p loop p'   $((1 + tj_do))
tj "a return that leave lands on"          '5 0 do p leave loop'  $((0 + tj_do))
tj "exit in a loop, unlooped"              '5 0 do unloop p exit loop'  $((1 + tj_do))
tj "exit in a loop, not unlooped"          '5 0 do p exit loop'  $((1 + tj_do))
tj "one word with locals"                  '{: a :} a p'       1
tj "exit and end with locals"              '{: a :} a if p exit then p'  2
tj "recurse at the end"                    'du if mi recurse then p'  1
tj "recurse, in the word's last place"     'mi recurse'        1
tj "recurse in a word that is not clean"   'r recurse'   0
tj "code laid by hand"                     'p [ 0 0 (code,) ] p'  0
tj "data laid down in between"             'p [ 5 , 6 c, 7 allot ] p'  1
tj "...once the definition is closed"      'p'                 1  ': x p ; 5 1 (code,)'
tj "a does> child is no word to jump to by its xt" "[ ' w compile, ]"  0
# (does>) is followed by a return that does> compiles, and children enter behind
# it: the call must stay a call. What follows does> is a way out like another.
tj "a defining word"                       'create , does> p'  1
tj "a defining word called last"           '5 mk'              1

# `of` and `endcase` compile other code with the switch on, so there it is turned at
# the end only.
assert_result "after endcase" "$tj_pre
true (optimize) ! : t1 case 1 of p endof endcase p [ 0 (optimize) ! ] ; (code-here) ' t1 -
true (optimize) ! : t2 case 1 of p endof endcase p [ ] ; (code-here) ' t2 - - unit / 100 + ."  "101"

# A reference to a deferred word is not a call to it, so its size is asked another
# way: the second of two takes as much room as the first.
tj_two() {  # <name> <word> <0: the last is a call too, 1: a jump> [<lines to run first>]
    assert_result "$1" "$tj_pre
$4
true (optimize) ! : t0 ; (code-here) ' t0 -  : t1 $2 ; (code-here) ' t1 -  : t2 $2 $2 ; (code-here) ' t2 -
swap 2* - + unit / 100 + ."  "$((100 + $3))"
}
tj_two "a deferred word last"              'd'                 0
tj_two "a colon word last"                 'p'                 1
# The code a does> child goes on to is the defining word's, and it is that word
# which is clean or not, whatever else was defined in between.
tj_dm=': u2 r ; : mk2 create does> drop p ; : u3 r ; : mk3 create does> r> 2drop ; : u4 p ;'
tj_two "a does> child last"                'x1'                1  "$tj_dm mk2 x1"
tj_two "...of a word that is not clean"    'x1'                0  "$tj_dm mk3 x1"
tj_two "...with words defined after it"    'x1'                1  "$tj_dm mk2 x1 mk3 x2 : u5 r ; : mk4 create does> r> 2drop ;"
tj_two "...a child that is called"         'x1'                1  "$tj_dm : mk5 create does> [ ] drop p ; mk5 x1"
tj_two "...the same, with words defined after it"  'x1'        1  "$tj_dm : mk5 create does> [ ] drop p ; : u6 r ; mk5 x1 mk3 x2 : u5 r ;"
tj_two "...and the same, not clean"        'x2'                0  "$tj_dm mk2 x1 mk3 x2 : u5 p ; : mk4 create does> drop p ;"

# The newest word may still be patched by does>, which can only be reached with no
# definition open: the first of these calls it, the second calls it once it is
# not the newest any more. The marker makes it the newest again after another.
assert_result "no jump to a word that does> may still patch" "$tj_pre
true (optimize) ! : t0 [ ] 1 drop ;  marker gone : t1 ; gone
(code-here) -1 state ! t0 exit [ (code-here) swap - : t1 ;
(code-here) -1 state ! t0 exit [ (code-here) swap - - unit / 100 + ."  "101"

# A definition given up leaves nothing for the next one to inherit.
tj "after an abandoned definition with hand-laid code"  'p'  1  ': bad [ 1 1 (code,) ] nosuchword'
tj "after an abandoned definition that was not clean"   'p'  1  ': bad r> nosuchword'
tj "after an abandoned definition with loops open"      'p'  1  ': bad 2 0 do unloop unloop nosuchword'
tj "after a definition left by abort"                   'p'  1  ': bad r> [ 1 1 (code,) abort'

# The same question asked of the header: is this word clean? The bit is kept with
# the switch on and off, since the switch may be turned for the next definition.
tb() {  # <name> <definition> <y|n>
    assert_result "clean bit: $1" \
        ": p 1 drop ; : r r> drop ; : pb postpone p ; defer d
: ?clean (latest@) 9 + c@ 16 and if .\" y\" else .\" n\" then ;
$2 58 emit ?clean"  ":$3"
}
tb "a colon word"                      ': t 1 p ;'                          y
tb "a :noname"                         ':noname 1 p ;'                      y
tb "r>"                                ': t r> drop ;'                      n
tb ">r r> in balance"                  ': t 1 >r 2 r> 2drop ;'              n
tb "r@"                                ': t 1 r@ drop ;'                    n
tb "a call to a word that is not"      ': t p r p ;'                        n
tb "a deferred word"                   ': t d ;'                            n
tb "a does> child"                     ': mk create does> drop p ; : u r ; mk x : u2 r ; : t x ;'  y
tb "a does> child that is called"      ': mk create does> [ ] drop p ; : u r ; mk x : u2 r ; : t x ;'  y
tb "a does> child whose code is clean, behind something that is not"  ': mk >r r> create does> drop p ; 5 mk x drop : t x ;'  y
tb "...and that is called"             ': mk >r r> create does> [ ] drop p ; 5 mk x drop : t x ;'  n
tb "a word that is not clean in front of its does>"  ': t >r r> create does> drop p ;'  n
tb "...and one that is not behind it"  ': t create does> r> drop ;'  n
tb "a does> child of a word that is not" ': mk create does> r> 2drop ; : u p ; mk x : u2 p ; : t x ;'  n
tb "execute"                           ": t ['] p execute ;"                n
tb "compile,"                          ": t [ ' p compile, ] ;"             n
tb "a loop"                            ': t 3 0 do i drop loop ;'           y
tb "loops, i and j"                    ': t 3 0 do 3 0 do i j 2drop loop loop ;'  y
tb "unloop exit"                       ': t 3 0 do unloop exit loop ;'      y
tb "unloop unloop exit from two"       ': t 3 0 do 3 0 do unloop unloop exit loop loop ;'  y
tb "unloop exit in an if"              ': t 3 0 do i if unloop exit then loop ;'  y
tb "an unloop too many"                ': t 3 0 do unloop unloop exit loop ;'  n
tb "unloop with no loop"               ': t unloop ;'                       n
tb "exit with a loop still open"       ': t 3 0 do exit loop ;'             n
tb "unloop, and on round the loop"     ': t 3 0 do unloop loop ;'           n
tb "i with no loop"                    ': t i drop ;'                       y
tb "j in one loop"                     ': t 3 0 do j drop loop ;'           y
tb "i after unloop"                    ': t 3 0 do unloop i drop exit loop ;'  y
tb "j with no loop"                    ': t j drop ;'                       n
tb "j after unloop"                    ': t 3 0 do unloop j drop exit loop ;'  n
# , c, and allot are for data, which is nowhere near the code.
tb "code laid by hand"                 ': t [ 0 1 (code,) ] ;'              n
tb "...and none of it"                 ': t [ 0 0 (code,) ] ;'              n
tb "bytes laid down with c,"           ': t [ 0 c, ] ;'                     y
tb "a cell laid down with ,"           ': t [ 0 , ] ;'                      y
tb "room made by allot"                ': t [ 8 allot ] ;'                  y
tb "bytes laid down after it"          ': t p ; 5 c, 5 , 5 1 (code,)'       y
tb "recurse"                           ': t 1- recurse ;'                   y
tb "locals"                            ': t {: a b :} a b 2drop ;'          y
tb "a word does> was refused on"       ': pt does> drop ; : t 1 2 3 4 2drop 2drop ; pt
'  y
tb "a word after an abandoned one"     ': bad r> [ 1 1 (code,) ] nosuchword
: t p ;'                               y

# --- constant return stack ---
# Ten million deep: a frame each would take a hundred times the stack there is.
assert_result "recurse at the end, ten million deep" \
    'true (optimize) ! : t dup if 1- recurse else drop 65 emit then ; : u ;
: t dup 0= if drop 65 emit exit then 1- recurse ; 10000000 t'  "A"
assert_result "recurse exit, ten million deep" \
    'true (optimize) ! : t begin dup if 1- recurse exit then drop 65 emit exit again ; 10000000 t'  "A"
assert_result "recurse with locals, a million deep" \
    'true (optimize) ! : t {: a :} a 0= if 65 emit exit then a 1- recurse ; 1000000 t : v {: a b :} a b - . ; 9 2 v'  "A7"
assert_result "two words that call each other last, by way of a loop" \
    'true (optimize) ! : s1 1- ; : s2 s1 ; : s3 s2 ; : t 0 1000000 0 do s3 loop ; t .'  "-1000000"

# --- which primitives have to be called ---
# F2_CALLED in a primitive's header says it depends on having been called. This
# reads core.s, both of them, and finds the ones that do from what they do to the
# return stack: one left unmarked fails here and may fail nowhere else.
for ck_arch in x86 arm64; do
    ck_out=$(python3 "$REPO_ROOT/tests/check_called_primitives.py" \
        "$REPO_ROOT/src/arch/$ck_arch/core.s" 2>&1); ck_status=$?
    hw_check "$ck_arch: the primitives that have to be called are marked, and no others" \
        "$ck_status $ck_out"  "0 267 primitives, 8 have to be called: 2>r 2r> 2r@ >r execute lit r> r@"
done

# =========================================================================
section "Waiting Constants: Results"
# =========================================================================
# With the optimizations on, a number or an address waits to be compiled so that
# the next word can use it (docs/Compiler.md, "Waiting Items"). tests/waiting.fs
# compiles each word that does with its operands on the stack, with one known,
# and with both known, over the ends of every range, and counts the times the
# three disagree. Nothing in this section or the next two says what was compiled,
# so all of it has to print the same with the switch off.
# Everything printed, on one line, has to be what is expected and nothing more: a
# number that landed in the wrong place can easily leave the right one inside a
# wrong line.
wx() {
    local out; out=$(run_forth "$2" | sed '/^> /d; /^>$/d; /^\.\.\. /d; s/^> //; s/ *ok$//;
        s/redefined [^ ]* //g' | tr -s ' \n' ' ' | sed 's/^ //; s/ $//')
    if [ "$out" = "$3" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Input:    %s\n    Expected: %s\n    Got:      %s\n" \
            "$1" "$2" "$3" "$out"; ((failed++))
    fi
}
wk_pre="include $REPO_ROOT/tests/waiting.fs"
wk() {  # <runner> <how many cases each> <words...>
    local runner="$1" cases="$2" w src="$wk_pre" out; shift 2
    for w in "$@"; do src="$src
s\" $w\" $runner"; done
    out=$(run_forth "$src" | sed '/^> /d')
    for w in "$@"; do
        hw_check "$w: the same ${wk_when:-with its operands known} ($cases cases)" \
            "$(awk -v w="$w: " 'index($0, w) == 1' <<< "$out")"  "$w: 0 wrong of $cases"
    done
}
wk two 4107      + - '*'
wk two 4107      and or xor
wk two 4107      lshift rshift =
wk two 4107      '<>' '<' '>'
wk two 4107      '<=' '>=' 'u<'
wk two 4107      'u<=' 'u>=' 'u>' min
wk two 4107      max 'um*' 'm*'
wk two 4107      swap over nip
wk two 4107      tuck 2dup 2drop
wk one 37        negate 1+ 1- abs 0= '0<>' '0<' '0>' invert popcount 2/ '2*' cells cell+ 's>d' dup '?dup' drop
wk fetches 24    @ c@ w@ l@
wk stores 666    ! c! w! l! +!
wx "the same through a variable and a value"  "$wk_pre
names"  "named: 0 wrong of 185"
wx "pick with a known index, at every depth"  "$wk_pre
picks"  "pick: 0 wrong of 19"

wx "a chain of operations on known numbers" \
': t 1 2 3 4 5 6 7 8 9 10 11 12 + + + + + + + + + + + ; t . : u 1 2 3 4 5 6 7 8 9 10 11 12 13 ; u depth . clearstack : w 1 2dup 2dup 2dup 2dup 2dup 2dup 2dup ; 0 w depth . '  "78 13 16"
wx "known numbers from every kind of name" \
'6 constant six 7 constant seven create c 5 , 40 c 8 + ! 3 allot variable v 9 v !
: t six seven * . c @ six + . c 8 + @ 2 + . c 8 + c - . v @ seven - . six v +! v @ . ; t'  "42 11 42 8 2 15"
wx "an address far away, and one computed from another" \
'create far 300000 allot far 299992 + constant end : t 77 end ! end @ . 78 far 299992 + ! end @ . far 299992 + @ . far end - . ; t'  \
"77 78 78 -299992"
# Memory from the system is beyond the reach of an address relative to the code.
wx "an address out of reach of the code, in every word that takes one" \
'100 allocate drop constant m : t 5 m ! 1 m +! m @ . 7 m +! m @ . 5000000000 m ! m l@ . m w@ . 300 m c! m c@ .
70000 m w! m w@ . -1 m l! m @ . 9 m ! m +! m @ . m ! m @ . m c! m c@ . m w! m w@ . m l! m l@ . ; 14 13 12 11 10 t'  \
"6 13 705032704 61952 44 4464 8589934591 19 11 12 13 14"
# The same wrong address in all of them would agree with itself, so the plain call
# writes what a known address reads, and reads what it writes.
wx "...and it is that address"  '100 allocate drop constant m : x! ! ; : x@ @ ;
: t 5 m x! m @ . m c@ . m w@ . m l@ . 6 m ! m x@ . 1 m +! m x@ . 8 m c! m x@ . 9 m w! m x@ . 10 m l! m x@ . m ! m x@ . m +! m x@ . ; 3 11 t'  \
"5 5 5 5 6 7 8 9 10 11 14"
wx "division is not worked out while compiling, by zero or not" \
': t 7 0 / . 7 0 /mod . . -9 4 mod . 1 63 lshift -1 / . 0 1 0 um/mod . . ; t'  "0 0 0 -1 -9223372036854775808 0 0"

# --- a stack underflow has to stay one ---
# Each line runs a definition with one item too few under it. A word compiled in
# place has to touch the item it misses, as the primitive does.
wu_words=('4 +' '0 +' '0 -' '1 *' '0 *' '0 or' '0 xor' '0 and' '4000000 +' '5000000000 +' '4 -' '5000000000 -' '3 *' '1000 *' '5000000000 *' '7 and'
    '10 and' '5000000000 and' '-1 and' '1 or' '10 or' '1 xor' '10 xor' '0 lshift' '3 lshift' '0 rshift' '3 rshift'
    '4 =' '4 <>' '4 <' '4 >' '4 <=' '4 >=' '4 u<' '4 u<=' '4 u>=' '4 u>' '-4 =' '5000000000 =' '4 min' '4 max'
    '0 pick' '9 pick' 'v !' 'v c!' 'v w!' 'v l!' 'v +!' '$10 !' 'to u' 'v +' 'k +' 'k or')
wu_src='variable v 5 value u 12345 constant k'
for w in "${wu_words[@]}"; do wu_src="$wu_src
: t $w ; t 1 .\" not caught: $w \"
depth ."; done
wu_out=$(run_forth "$wu_src" | sed '/^> /d')
hw_check "one item too few underflows, in ${#wu_words[@]} forms" \
    "$(grep -c 'stack underflow' <<< "$wu_out") $(grep -c '^0 ' <<< "$wu_out") $(grep 'not caught' <<< "$wu_out")" \
    "${#wu_words[@]} ${#wu_words[@]} "
for w in '4 +' 'v !' '3 lshift' '4 =' 'v +!' 'to u' '2 pick'; do
    wx "...and in the middle of a definition: $w" \
        "variable v 5 value u : p ; : t 65 emit p $w 66 emit ; t
7 ."  "Astack underflow 7"
done

# =========================================================================
section "Waiting Constants: Written Out in Time"
# =========================================================================
# What waits has to be compiled before anything that calls, branches, is branched
# to, or looks at the end of the code. Each of these goes wrong if it is not: the
# number lands after the thing it was for, or on one side only of a branch.
ww() { wx "written out before $1" ": sq dup * ; : p. 100 + . ; variable v 3 value u defer d ' sq is d
: mk create , does> @ + ; 40 mk ch 9 constant k
$2"  "$3"; }
ww "a call to a colon word"      ': t 5 sq 6 + . ; t'                              "31"
ww "a call to a primitive"       ': t 17 5 / . 17 5 /mod . . ; t'                  "3 3 2"
ww "a deferred word"             ': t 5 d . ; t'                                   "25"
ww "a value"                     ': t 10 u - . 10 u . . ; t'                       "7 3 10"
ww "a does> child"               ': t 2 ch . ; t'                                  "42"
ww "a word compiled by its xt"   ": t 5 [ ' sq compile, ] . ; t"                   "25"
ww "the newest word, which does> may still change" \
   ': q p. ; (code-here) -1 state ! 7 q [ c@ (code-here) -1 state ! 7 [ c@ = .'                  "-1"
ww "the last word, as a jump"    ': t 5 sq ; t .'                                  "25"
ww "a local"                     ': t {: a :} 10 a - . 10 a . . ; 4 t'             "6 4 10"
ww "to a local"                  ': t {: a :} 1 9 to a a . . ; 4 t'                "9 1"
ww "the locals themselves"       ': t 3 4 {: a b :} a . b . ; t'                   "3 4"
ww "i and j"                     ': t 2 0 do 2 0 do 10 i - . 20 j - . loop loop ; t'  "10 20 9 20 10 19 9 19"
ww "if"                          ': t 0 if 1 . else 2 . then 5 if 3 . then ; t'    "2 3"
ww "else and then"               ': t if 5 else 6 then . ; 1 t 0 t'                "5 6"
ww "then, with a number before the if" ': t 7 swap if 1 + then . ; 1 t 0 t'        "8 7"
ww "if, with a number for each side" ': t 10 over if 1 + else 2 + then . drop ; 1 t 0 t'  "11 12"
ww "begin"                       ': t 0 begin 1 + dup 3 = until . ; t'             "3"
ww "while and repeat"            ': t 3 begin dup while dup . 1 - repeat drop 9 . ; t'  "3 2 1 9"
ww "until"                       ': t begin 65 emit 1 until 66 emit ; t'           "AB"
ww "again"                       ': t begin + dup 5 > if . exit then 1 again ; 0 1 t'  "6"
ww "do"                          ': t 3 0 do i . loop ; t'                         "0 1 2"
ww "?do"                         ': t 0 0 ?do i . loop 2 0 ?do i . loop 8 . ; t'   "0 1 8"
ww "loop"                        ': t 3 0 do i 5 loop . . . . . . ; t'             "5 2 5 1 5 0"
ww "+loop"                       ': t 6 0 do i . 2 +loop ; t'                      "0 2 4"
ww "leave"                       ': t 5 0 do i 2 = if 77 leave then loop . ; t'    "77"
ww "unloop and exit"             ': t 5 0 do i 2 = if 77 unloop exit then loop 1 ; t .'  "77"
ww "exit"                        ': t if 5 exit then 6 ; 1 t . 0 t .'              "5 6"
ww "the end"                     ': t 5 ; : t2 6 ; t . t2 .'                       "5 6"
ww "[, for (code-here)"          ': t 5 [ (code-here) ] 6 + . [ (code-here) < p. ] ; t'          "99 11"
ww "[, and literal after it"     ': t 5 [ 2 3 + ] literal - . ; t'                 "0"
ww "[ ... ] with code in it"     ': t 5 [ 6 ] literal [ 7 ] literal . . . ; t'     "7 6 5"
ww "literal in a word that compiles"  ': l+ postpone literal postpone + ; immediate : t 5 [ 6 ] l+ . ; t'  "11"
ww "' and [']"                   ": t 5 ['] sq execute . 6 ' sq execute . ; t"     "25 36"
ww "a string"                    ': t 5 s" ab" type . 6 ." cd" . ; t'              "ab5 cd6"
ww 'abort"'                      ': t 5 0 abort" no" . 1 abort" yes" ; t'          "5 yes"
ww "case, of, endof and endcase" ': t case 1 of 10 endof 2 of 20 endof 30 swap endcase . ; 1 t 2 t 3 t'  "10 20 30"
ww "recurse"                     ': t dup if . 0 recurse 5 . else 9 . drop then ; 1 t'  "1 9 5"
ww "postpone"                    ': c 5 postpone sq . ; immediate : t 3 c . ; t'   "5 9"
ww "postpone of an immediate word" ': i5 5 . ; immediate : c 3 postpone i5 . ; c'  "5 3"
ww "does>"                       ': mk2 create 5 , 6 does> @ 1 + . ; mk2 x . x'    "6 6"
ww "a macro that reads (code-here)"  ': m (code-here) ; immediate : t 5 m [ (code-here) = p. ] . ; t'  "99 5"
ww "code that runs after literal"  ': m 5 postpone literal (code-here) ; immediate : t m [ (code-here) = p. ] . ; t'  "99 5"
ww "code that runs after postpone" ': m postpone k (code-here) ; immediate : t m [ (code-here) = p. ] . ; t'  "99 9"
ww "code that runs after compile,"  ": m [ ' k ] literal compile, (code-here) ; immediate : t m [ (code-here) = p. ] . ; t"  "99 9"
ww "code that runs after a caught to" \
   ": ev s\" to v\" evaluate ; : m ['] ev catch drop 5 postpone literal (code-here) ; immediate : t m [ (code-here) = p. ] . ; t"  \
   "v: not a value or deferred word 99 5"
ww "a macro that lays down code" \
   ": m $tc_nop ; immediate : t 5 m 6 m + . ; t"                                    "11"
ww "a word that evaluates"       ': m s" 5 +" evaluate ; immediate : t 4 m 3 m . . ; t'  "8 9"
ww "...and stops with a number"  ': m s" 5" evaluate ; immediate : t m 4 m + . . ; t'  "9 5"
ww "...in front of code"         ': m s" 5" evaluate (code-here) ; immediate : t m [ (code-here) = p. ] . ; t'  "99 5"
ww "the end of a line" ': t 5
6 +
[ (code-here) ] 7
[ (code-here) < p. ] . . ; t'  "99 7 11"
ww "a file's line"               ': t 5 \ five
6 ( six ) + ( eleven )
. ; t'  "11"
ww "is"                          ": t 5 ['] negate is d d . ; t"                   "-5"
ww "to, with more than it needs" ': t 5 6 to u u . . ; t'                          "6 5"
ww "+to"                         ': t 5 4 +to u u . . ; t'                         "7 5"
ww "!, with more than it needs"  ': t 5 6 7 v ! v @ . . . ; t'                     "7 6 5"
ww "@, with more than it needs"  '8 v ! : t 5 6 v @ . . . ; t'                     "8 6 5"
ww "throw and catch"             ": t 5 ['] sq catch . . 7 throw ; ' t catch ."    "0 25 7"
ww "[char] and the word after"   ': t [char] A [char] B emit emit [char] C 1 + emit ; t'  "BAD"

# --- one definition's items never reach the next ---
wf() {
    local out; out=$(run_forth ": boom -9 throw ; immediate : ab abort ; immediate variable v
$2
here clearstack : t 3 . ; t depth . (code-here) -1 state ! [ (code-here) = 100 + .
: t2 2 + ; 40 t2 . depth ." | sed '/^> /d; /^>$/d; /^\.\.\. /d')
    hw_check "nothing left waiting by $1" "$(tail -3 <<< "$out" | tr '\n' '|')"  "3 0 99  ok|42 0  ok|"
}
wf "an unknown word"             ': bad 5 6 nosuchword'
wf "abort"                       ': bad 5 6 ab'
wf "a throw"                     ': bad 5 6 boom'
wf "a stack underflow"           ': bad 5 6 [ drop drop drop ] ;'
wf "literal with nothing to take" ': bad 5 6 literal ;'
wf "to with no such name"        ': bad 5 6 to nosuchword'
wf "to a word that is no value"  ': bad 5 6 to v'
wf "an unfinished if"            ': bad 5 if 6 ;'
wf "a definition inside another" ': bad 5 : bad2 6 ;'
wf "a caught error"              ': ev s" : bad 5 6 to v" evaluate ; '\'' ev catch drop [ ;'
# A definition that survives a caught error keeps what it had, as it does when
# nothing waits.
wx "an error caught in the middle keeps the numbers before it" \
"variable v : ev s\" 5 to v\" evaluate ; : m ['] ev catch drop ; immediate
: t 4 m . . ; t"  "v: not a value or deferred word 5 4"

# --- and what waits is not the last call ---
wt() { wx "$1" ': pa 65 emit ; : pb 66 emit ; : [[ 91 emit ; : ]] 93 emit cr ;'"
$2"  "$3"; }
wt "a number after a call: the call is not a jump" ': t pa 7 ; [[ t ]] .'  "[A] 7"
wt "a number used up after a call"        ': a1 pa r> drop ; : t a1 7 drop ; : u t pb ; [[ u ]]'  "[AB]"
wt "a sum after a call"                   ': g 40 ; : t pa g 2 + ; [[ t ]] .'  "[A] 42"
wt "a sum before a call"                  ': t 60 5 + emit ; : u t pb ; [[ u ]]'  "[AB]"
wt "a store after a call"                 'variable v : t pa 5 v ! ; [[ t ]] v @ .'  "[A] 5"
wt "a number after exit"                  ': t if pa 1 exit then pb 2 ; [[ 1 t 0 t ]] . .'  "[AB] 2 1"
wt "a number that a then follows"         ': t if pa 5 else 6 then pb ; [[ 1 t 0 t ]] . .'  "[ABB] 6 5"
wt "a sum with locals"                    ': t {: a :} a 2 + 3 * pa ; [[ 5 t ]] .'  "[A] 21"

# =========================================================================
section "Waiting Constants: What Gets Compiled"
# =========================================================================
# The switch is set by the definitions themselves, so these hold in both modes.
# A size says which instructions were chosen: the same body with the switch off
# holds a push and a call, and no other shape has these sizes.
wz_pre=': sz ( xt -- n ) (code-here) swap - ; true (optimize) ! : t0 ; (code-here) '\'' t0 - constant empty
variable v 5 value u 7 constant k'
# Folded: the code is the code for the answer alone.
wfold() { wx "worked out while compiling: $1" "$wz_pre
: t1 $1 ; (code-here) ' t1 - : t2 $2 ; (code-here) ' t2 - - 100 + . t1 t2 - ."  "100 0"; }
for w in '1024 4 *:4096' '3 4 +:7' '3 4 -:-1' '12 10 and:8' '12 3 or:15' '12 10 xor:6' '1 4 lshift:16' '256 4 rshift:16' \
         '3 3 =:-1' '3 3 <>:0' '3 4 <:-1' '3 4 >:0' '3 4 <=:-1' '3 4 >=:0' '3 -4 u<:-1' '3 4 u<=:-1' '3 4 u>=:0' \
         '3 4 min:3' '3 4 max:4' '5 negate:-5' '5 1+:6' '5 1-:4' '-5 abs:5' '5 0=:0' '5 0<>:-1' '5 0<:0' '5 0>:-1' \
         '5 invert:-6' '255 popcount:8' '-9 2/:-5' '-9 2*:-18' '8 cells:64' '-3 cells:-24' '3 cell+:11' '-1 4 u>:-1' '4 4 u>:0' '9 4 nip:4' '0 ?dup:0' '1 2 3 * +:7' 'k 6 *:42' \
         '[char] A 1+:66' '[ 6 ] literal k *:42' '6 ( six ) 7 *:42' '4 5 drop:4' '1 2 2drop 3:3' '10 3 swap -:-7'; do
    wfold "${w%:*}" "${w##*:}"
done
wx "not worked out while compiling: division" "$wz_pre
: t1 12 4 / ; (code-here) ' t1 - : t2 3 ; (code-here) ' t2 - - 0 > 100 + . t1 t2 - ."  "99 0"
wx "not worked out while compiling: /mod and um/mod" "$wk_pre
: t1 17 5 /mod u ; (code-here) ' t1 - : t2 2 3 u ; (code-here) ' t2 - - 0 > 100 + .
: t3 17 0 5 um/mod u ; (code-here) ' t3 - : t4 2 3 u ; (code-here) ' t4 - - 0 > 100 + . t1 drop t2 drop d= t3 drop t4 drop d= and ."  "99 99 -1"
wx "a number that is dropped leaves no code"  "$wz_pre
: t 5 drop 6 7 2drop ; (code-here) ' t - empty - 100 + ."  "100"
# One operand known. The first size is x86-64's, the second ARM64's.
wsz() {
    local want="$2"; [ $wk_arch = arm64 ] && want="$3"
    wx "one operand known: $1" "$wz_pre
: t $1 ; (code-here) ' t - empty - 100 + ."  "$((100 + want))"
}
wsz '4 +'               7 8
wsz '-4 +'              7 8
wsz '127 +'             7 8
wsz '128 +'            10 8
wsz '-128 +'            7 8
wsz '4095 +'           10 8
wsz '4096 +'           10 8
wsz '4097 +'           10 12
wsz '$FFF000 +'        10 8
wsz '$1000000 +'       10 12
wsz '5000000000 +'     16 20
wsz '4 -'               7 8
wsz '4096 -'           10 8
wsz 'v +'              10 16
wsz '3 *'               7 12
wsz '1000 *'           10 12
wsz '5000000000 *'     17 20
wsz '7 and'             7 8
wsz '-8 and'            7 8
wsz '$FF0 and'         10 8
wsz '10 and'            7 12
wsz '1 or'              7 8
wsz '$F0 xor'          10 8
wsz '3 lshift'          7 8
wsz '3 rshift'          7 8
for w in = '<>' '<' '>' '<=' '>=' 'u<=' 'u>'; do wsz "4 $w" 18 12; done
wsz '4 u<'             10 12
wsz '4 u>='            13 12
wsz '-4 ='             18 12
wsz '1000 ='           21 12
wsz '5000 ='           21 16
wsz 'v @'              14 12
wsz 'v c@'             15 12
wsz 'v w@'             15 12
wsz 'v l@'             14 12
wsz 'v !'              17 16
wsz 'v c!'             17 16
wsz 'v w!'             18 16
wsz 'v l!'             17 16
wsz '5 v !'            11 12
wsz '5 v c!'            7 12
wsz '5 v w!'            9 12
wsz '5 v l!'           10 12
wsz '5000000000 v !'   17 20
wsz 'v v !'            11 16
wsz '2 pick'           15 12
wsz '300 pick'         21 12
wx "one operand known: to is a store"  "$wz_pre
: t1 9 to u ; (code-here) ' t1 - : t2 9 v ! ; (code-here) ' t2 - - 100 + . : t3 to u ; (code-here) ' t3 - : t4 v ! ; (code-here) ' t4 - - 100 + ."  "100 100"
wx "one operand known: k is as good as 7"  "$wz_pre
: t1 k + k v ! ; (code-here) ' t1 - : t2 7 + 7 v ! ; (code-here) ' t2 - - 100 + ."  "100"
# With the switch off nothing waits: a push and a call each.
wx "with the switch off, nothing waits" "$wz_pre
0 (optimize) ! : e ; (code-here) ' e - constant e#
: t1 5 ; (code-here) ' t1 - e# - constant lit#
: t2 dup ; (code-here) ' t2 - e# - constant call#
: t3 3 5 + ; (code-here) ' t3 - e# - lit# 2* call# + - 100 + . : t4 5 + ; (code-here) ' t4 - e# - lit# call# + - 100 + ."  "100 100"
wx "the switch, turned while something waits" "$wz_pre
: t 5 [ 0 (optimize) ! ] 6 + [ true (optimize) ! ] 7 + ; t ."  "18"

# --- the flags ---
# Which primitives may be worked out while compiling, from what their code does,
# and whether both architectures say the same of each.
ck_out=$(python3 "$REPO_ROOT/tests/check_known_primitives.py" \
    "$REPO_ROOT/src/arch/x86/core.s" "$REPO_ROOT/src/arch/arm64/core.s" 2>&1); ck_status=$?
hw_check "the primitives that can be worked out are marked, the same on both architectures" \
    "$ck_status $ck_out"  "0 48 are pure, 58 have a short form, 16 see to what waits"

# =========================================================================
section "Waiting Index: The Index Of A Loop"
# =========================================================================
# `i` is not compiled when it is met. It waits, and the next word takes it from the
# registers if it can (docs/Compiler.md, "The Index of a Loop"). tests/loop_index.fs
# compiles each phrase below with `i` where it says ~ and again with `i [ ]`, which has it
# written out, and counts the times the two disagree.
li_pre="$wk_pre
include $REPO_ROOT/tests/loop_index.fs"
li() {  # <runner> <how many cases each> <phrases...>
    local runner="$1" cases="$2" w src="$li_pre" out; shift 2
    for w in "$@"; do src="$src
s\" $w\" $runner"; done
    out=$(run_forth "$src" | sed '/^> /d')
    for w in "$@"; do
        hw_check "$w: the same with i waiting ($cases cases)" \
            "$(awk -v w="$w: " 'index($0, w) == 1' <<< "$out")"  "$w: 0 wrong of $cases"
    done
}
li at-index 1369    '~ +' '~ -' '~ *' '~ and' '~ or' '~ xor' '~ lshift' '~ rshift'
li at-index 1369    '~ =' '~ <>' '~ <' '~ >' '~ <=' '~ >=' '~ u<' '~ u<=' '~ u>=' '~ u>'
li at-index 1369    '~ = if 1 else 2 then' '~ <> if 1 else 2 then' '~ < if 1 else 2 then' '~ > if 1 else 2 then' \
                    '~ u< if 1 else 2 then' '~ u>= if 1 else 2 then' 'begin ~ < while 5 leave repeat' '0 w ! begin 1 w +! w @ 2 > if leave then ~ u> until'
li at-index 1369    '~ min' '~ max' '~ um*' '~ m*' '~ swap' '~ over' '~ nip' '~ tuck' '~ 2dup' '~ 2drop' '~ rot'
li at-index 1369    '~' '~ negate' '~ abs' '~ 1+' '~ 1-' '~ cells' '~ cell+' '~ 2*' '~ 2/' '~ invert' '~ popcount' \
                    '~ 0=' '~ 0<' '~ s>d' '~ dup' '~ ?dup' '~ drop'
li at-index 1369    '~ ~' '~ ~ +' '~ ~ -' '~ ~ =' '~ ~ *' '~ 4 +' '~ 4 -' '~ 4 swap -' '~ 5 = if 1 then' '4 ~ +' '4 ~ -' '4 ~ <' \
                    '~ 4 ~ + *' '4 5 ~ + +' '~ + ~ +' '~ if 1 then' '~ 0= if 1 then' '~ 0< if 1 then' '~ >r ~ r> +'
li at-index 1369    '3 0 do ~ + loop ~ +' '3 0 do ~ loop ~' '~ 3 0 do ~ + j + loop ~' '5 ~ [ 6 ] literal ~' '~ case 7 of 1 endof ~ swap endcase' \
                    '1 2 3 4 5 6 7 ~ 8 9 ~ 10 + + + + + + + + + + +'
li at-address 666   '~ @' '~ c@' '~ w@' '~ l@' '~ 2@' '~ !' '~ c!' '~ w!' '~ l!' '~ 2!' '~ +!'
li at-address 666   '5 ~ !' '5 ~ c!' '5 ~ w!' '5 ~ l!' '0 ~ !' '0 ~ c!' '0 ~ w!' '0 ~ l!' '-1 ~ w!' '5000000000 ~ !' '5000000000 ~ l!' \
                    '3 4 ~ 2!' '5 ~ +!' '500 ~ +!' '5000000000 ~ +!' '0 ~ +!'
li at-address 666   '~ ~ !' '~ ~ c!' '~ ~ +!' '~ ~ 2!' '~ mem 8 + !' '~ mem 9 + c!' '~ mem 8 + +!' '~ to u' '~ to u u' '~ is d' \
                    '~ 2@ swap ~ 2!' '~ @ ~ 1+ c!' 'dup ~ c!' '~ @ ~ !' '~ c@ ~ c@ +' '5 ~ @' '5 6 ~ c@' '~ 8 + @' 'mem ~ @ - ~ !'
# The index with a scale and an offset. What changes only those compiles nothing, and the word
# behind them gets all of it. In the other word they work on the pushed index, one by one.
li at-index 1369    '~ cells +' '~ 2* -' '~ 1+ *' '~ 1- and' '~ cell+ or' '~ char+ xor' '~ 4 + =' '~ 4 - <' '~ mem + u<' '~ cells mem + >=' \
                    'mem ~ cells + u>' 'mem ~ + <>' '4 ~ + <=' '~ 1+ cells +' '~ cells 1+ -' '~ cells cells +' '~ 2* 2* 2* 2* +' '~ cells mem + cell+ >'
li at-index 1369    '~ 2*' '~ char+' '~ 4 +' '~ 4 -' '~ cells mem +' 'mem ~ cells +' 'mem ~ +' '~ mem +' '4 ~ +' '~ 1+ cells' \
                    '~ cells 1+' '~ cells cells' '~ 2* 2*' '~ 2* 2* 2*' '~ 2* 2* 2* 2*' '~ 2* cells' '~ cells 2*' '~ cells mem + cell+' '~ mem + cells'
li at-index 1369    'mem ~ -' '~ mem -' 'mem ~ cells -' '~ mem + mem +' '~ ~ cells +' '~ cells ~ cells +' '~ cells ~ -' '4 ~ 4 + -' '~ mem + 4 -' 'mem ~ 5 - cells + 3 +'
li at-index 1369    '~ 5000000000 +' '~ cells 5000000000 - xor' '~ 5000000000 + cells =' '~ $7FFFFFFFFFFFFFFF + 1+' '~ $4000000000000000 + 2* 2* +' \
                    '~ -1 +' '~ 1- cells +' '~ 4095 +' '~ 4096 + +' '~ 4097 + -' '~ -4096 + =' '~ -4097 + and' '~ 16777216 + +' '~ 2147483647 + +' '~ -2147483648 + +' '~ 2147483640 + *'
li at-index 1369    '~ cells + if 1 else 2 then' '~ 4 + = if 1 else 2 then' '~ 2* mem + u< if 1 else 2 then' 'begin ~ cells 8 + < while 5 leave repeat' \
                    '~ cells min' '~ 4 + swap' '~ cells negate' '~ 4 + 0<' '~ 4 + 0= if 1 then' '~ cells dup' '~ 4 + 3 lshift' '3 ~ 1+ lshift' '~ 4 + ?dup' '~ cells -rot'
li at-index 1369    '1 2 3 4 5 6 7 ~ cells + + + + + + +' '1 2 3 4 5 6 7 8 ~ 1+ + + + + + + + +' '1 2 3 4 5 6 7 ~ 1+ 8 + cells + + + + + + +' '1 2 3 4 5 6 mem ~ cells + 9 - + + + + + +'
li at-index 1369    '~ 4 + to u u' '~ cells mem + w ! w @' '0 w ! ~ cells w +! w @' '3 0 do ~ cells mem + loop' '~ 4 + 3 0 do ~ 1+ + loop' '~ 1+ 2 0 do j 1+ + loop'
# Each word that takes it, at each kind of address: a scale and what is known of the
# base, and any value. The index is -2 to 0, and all 16 bytes of a `2!` are inside MEM.
li_words=('@' 'c@' 'w@' 'l@' '2@' '!' 'c!' 'w!' 'l!' '2!' '+!')
li_all=()
for li_at in 'mem 16 + ~ cells +' '~ cells middle +' '~ 2* mem 16 + +' '~ 2* 2* middle 1- +' '~ mem + 15 +' 'middle ~ +' \
             '~ 1- cells mem + 24 +' '~ 2* mem + 15 +'; do
    for w in "${li_words[@]}"; do li_all+=("$li_at $w"); done
    li_all+=("5 $li_at !" "0 $li_at !" "0 $li_at l!" "5000000000 $li_at !" "5 $li_at c!" "-1 $li_at w!" "~ $li_at !" "~ 1- cells $li_at !"
             "~ 5000000000 + $li_at !" "~ $li_at c!" "5 $li_at +!" "5000 $li_at +!" "5000000000 $li_at +!" "~ 2* $li_at +!" "3 $li_at 2!" "$li_at @ ~ $li_at !" "~ $li_at c@ +")
done
li at-slot 222 "${li_all[@]}"
li_all=()
for li_at in 'buf 16 + ~ cells +' '~ 2* buf + 16 +' '~ buf + 15 +' '~ 2* 2* buf 16 + +'; do
    for w in "${li_words[@]}"; do li_all+=("$li_at $w"); done
    li_all+=("5 $li_at !" "5000000000 $li_at !" "~ $li_at !" "~ 5000000000 + $li_at !" "~ 5000000000 + $li_at c!" "5 $li_at +!" "~ 5000000000 + $li_at +!" "3 $li_at 2!")
done
li at-buf 222 "${li_all[@]}"
# And at each offset there is a form for: from a byte to all 64 bits, of both signs.
li_all=(); for w in "${li_words[@]}"; do li_all+=("~ % + $w"); done
li at-offset1 918 "${li_all[@]}" '% ~ + @' '7 ~ % + !' '0 ~ % + w!' '~ ~ % + !' '~ 1+ % 1- + l@' '~ % + 1- char+ c@'
li_all=(); for w in "${li_words[@]}"; do li_all+=("~ 2* % + $w"); done
li at-offset2 918 "${li_all[@]}" '% ~ 2* + w@' '7 ~ 2* % + w!' '~ ~ 2* % + w!'
li_all=(); for w in "${li_words[@]}"; do li_all+=("~ 2* 2* % + $w"); done
li at-offset4 918 "${li_all[@]}" '% ~ 2* 2* + l@' '7 ~ 2* 2* % + l!' '~ ~ 2* 2* % + l!'
li_all=(); for w in "${li_words[@]}"; do li_all+=("~ cells % + $w"); done
li at-offset8 918 "${li_all[@]}" '% ~ cells + @' '7 ~ cells % + !' '5000000000 ~ cells % + !' '~ ~ cells % + !' '~ 1+ cells % + cell+ 16 - @' '~ 2* 2* 2* % + 2@'
wx "+loop by a known step goes where it goes with one from the stack"  "$li_pre
steps"  "steps: 0 wrong of 5328"
wx "2@ and 2! with a known address"  'create pr 5 , 6 , 100 allocate drop constant m
: t pr 2@ . . 7 8 pr 2! pr 2@ . . pr @ . 9 pr 2! pr @ . pr cell+ @ . ; 4 t
: u 7 8 m 2! m 2@ . . m @ . 9 m 2! m cell+ @ . ; 4 u depth .'  "5 6 8 7 8 9 4 8 7 8 4 0"

# --- what comes after it ---
# What waits has to be compiled before anything that changes the registers, or can tell.
wi() { wx "i, and then $1" ": p. 100 + . ; variable v 3 value u 5 constant k
$2"  "$3"; }
wi "a table"                     'create arr 8 cells allot : t 8 0 do i i * arr i cells + ! loop 0 8 0 do arr i cells + @ + loop ; t . arr 5 cells + @ .'  "140 25"
wi "a table, from the end"      'create arr 64 allot : t 64 0 do i arr + i swap c! loop 0 63 do i arr + c@ . -21 +loop ; t'  "63 42 21 0"
wi "a table in a loop in a loop" 'create m 12 cells allot : t 3 0 do i 4 * 4 0 do dup i + m i cells + j 2* 2* cells + ! loop drop loop ; t : s 0 12 0 do m i cells + @ i * + loop ; s . : r 3 0 do i cells m + @ . i 1+ cells m + @ . loop ; r'  "506 0 1 1 2 2 3"
wi "an item waiting at do"       ': t 2 0 do 5 i 1+ 0 do i . loop i cells 9 7 do i . loop . . loop ; t'  "0 7 8 0 5 0 1 7 8 8 5"
wi "an item as the bounds"       ': t 3 1 do i 2* i 1- do i . loop loop ; t'          "0 1 1 2 3"
wi "an item waiting at ?do"      ': t 2 0 do i 1+ i cells ?do i . leave loop i . loop ; t'  "0 0 8 1"
wi "an item waiting at loop"     ': t 3 0 do i cells loop . . . ; t'                  "16 8 0"
wi "an item waiting at loop, of two"  ': t 2 0 do 7 5 do i 1+ loop i cells loop . . . . . . ; t'  "8 7 6 0 7 6"
wi "an item waiting at +loop"    ': t 9 1 do i . i 1+ +loop ; t'                      "1 3 7"
wi "an item waiting at a known step"  ': t 4 0 do i cells 2 +loop . . ; t'            "16 0"
wi "an item waiting at leave"    ': t 5 0 do 9 7 do i 1+ leave loop i 2* leave loop . . ; t'  "0 8"
wi "an item waiting at unloop"   ': t 5 3 do 9 7 do i 1+ unloop i cells unloop exit loop loop ; t . .'  "24 8"
wi "an item waiting at if"       ': t 3 0 do i 1- if 1 . else 2 . then loop ; t'      "1 2 1"
wi "an item waiting at then"     ': t 2 0 do 1 if i 4 + else i 5 - then . loop ; t'   "4 5"
wi "an item waiting at begin"    ': t 3 1 do i 2* begin dup while dup . 1- repeat drop loop ; t'  "2 1 4 3 2 1"
wi "an item waiting at a call"   ': t 2 0 do i 1+ p. i i cells p. . loop ; t'         "101 100 0 102 108 1"
wi "an item waiting at a call to a primitive"  ': t 9 7 do i 1+ 4 / . 63 i 2 - / . loop ; t'  "2 12 2 10"
wi "an item waiting at >r"       ': t 2 0 do i cells >r i 1+ . r@ i + . r> . loop ; t'  "1 0 0 2 9 8"
wi "an item waiting at exit"     ': f i cells exit ; : g i 4 + ; : t 2 0 do f . g . loop ; t'  "0 4 8 5"
wi "an item waiting at a value, a local and j"  ': t {: a :} 2 0 do i 1+ u + . i cells a + . 7 6 do i 1+ j + . loop loop ; 9 t'  "4 9 7 5 17 8"
wi "an item waiting at [ ]"      ': t 2 0 do i cells [ (code-here) ] 6 + . [ (code-here) < p. ] loop ; t'  "99 6 14"
wi "an item waiting at the end of a line"  ': t 2 0 do i 1+
cells
i cells
4 + . . loop ; t'                "4 8 12 16"
wi "an item waiting at a comment"  ': t 2 0 do i ( n ) cells ( n ) 6 ( n ) + . loop ; t'  "6 14"
wi "an item waiting at case"     ': t 3 0 do i 1+ case 1 of 10 . endof i 1+ of 20 . endof endcase loop ; t'  "10 20 20"
wi "an item from short words"    ': 4+ 4 + ; : at cells + ; create arr 4 cells allot : t 4 0 do i 4+ arr i at ! loop 4 0 do arr i at @ . i 4+ 2* . loop ; t'  "4 8 5 10 6 12 7 14"
wi "an item and a does> word"    ': array create cells allot does> swap cells + ; 4 array x : t 4 0 do i 1+ i x ! loop 4 0 do i x @ . loop ; t'  "1 2 3 4"
wi "an item by postpone"         ': m postpone i postpone cells 5 postpone literal postpone + ; immediate : t 2 0 do m . loop ; t'  "5 13"
wi "code that runs after postpone cells"  ': m (code-here) postpone cells (code-here) < ; immediate : t 2 0 do i m [ p. ] . loop ; t'  "99 0 8"
wi "an item, with the switch off"  '0 (optimize) ! : t 2 0 do 10 i cells + . i 5 - . loop ; t'  "10 -5 18 -4"
wi "an item, and an error"       ': bad 3 0 do 5 i cells nosuchword
: t 3 ; t . depth .'             "? nosuchword 3 0"
wi "a loop inside, and i again"  ': t 2 0 do i 12 10 do i . loop i . . loop ; t'      "10 11 0 0 10 11 1 1"
wi "a loop with its bounds from it" ': t 4 1 do i 0 do i . loop i . loop ; t'         "0 1 0 1 2 0 1 2 3"
wi "?do"                         ': t 3 0 do 7 i ?do i . leave loop i . loop ; t'     "0 0 1 1 2 2"
wi "loop"                        ': t 3 0 do i loop . . . ; t'                        "2 1 0"
wi "loop, of two"                ': t 2 0 do 7 5 do i loop i loop . . . . . . ; t'    "1 6 5 0 6 5"
wi "+loop"                       ': t 9 1 do i . i +loop ; t'                         "1 2 4 8"
wi "leave"                       ': t 5 0 do 9 7 do i leave loop i leave loop . . ; t'  "0 7"
wi "unloop"                      ': t 5 3 do 9 7 do i unloop i unloop exit loop loop ; t . .'  "3 7"
wi "unloop, and it is used"      ': t 5 3 do 9 7 do i i unloop + . i . unloop exit loop loop ; t'  "14 3"
wi "exit"                        ': f i exit ; : t 2 0 do f . loop ; t'               "0 1"
wi "the end"                     ': f i ; : t 2 0 do f . loop ; t'                    "0 1"
wi "if"                          ': t 3 0 do i if 1 . else 2 . then loop ; t'         "2 1 1"
wi "a number and if"             ': t 2 0 do 5 i if . else p. then loop ; t'          "105 5"
wi "else and then"               ': t 2 0 do i 0= if i else i i + then . loop ; t'    "0 2"
wi "begin"                       ': t 3 0 do i begin dup while dup . 1- repeat drop loop ; t'  "1 2 1"
wi "until and again"             ': t 2 0 do begin i . 1 until begin i . i leave again loop . ; t'  "0 0 0"
wi "a call"                      ': t 2 0 do i p. i i p. . loop ; t'                  "100 100 0 101 101 1"
wi "a call to a primitive"       ': t 9 7 do i 4 / . 63 i / . loop ; t'               "1 9 2 7"
wi "a value, and a local"        ': t {: a :} 2 0 do i u - . i a + . i to a a . loop ; 9 t'  "-3 9 0 -2 1 1"
wi "j"                           ': t 2 0 do 7 6 do i j . . i j + . loop loop ; t'    "0 6 6 1 6 7"
wi "r@ and >r"                   ': t 2 0 do i >r i . i r@ + . r> . loop ; t'         "0 0 0 1 2 1"
wi "a string"                    ': t 2 0 do i ." a" . i s" bc" type . loop ; t'      "a0 bc0 a1 bc1"
wi "[ ]"                         ': t 2 0 do i [ (code-here) ] 6 + . [ (code-here) < p. ] loop ; t'  "99 6 7"
wi "a comment"                   ': t 2 0 do i ( six ) 6 + . loop ; t'                "6 7"
wi "the end of a line"           ': t 2 0 do i
6 + i
. . loop ; t'                    "0 6 1 7"
wi "a short word"                ': sq dup * ; : +k k + ; : at @ ; : t 4 2 do i sq . i +k . loop v 1+ v do 7 i ! i at . loop ; t'  "4 7 9 8 7"
wi "pick"                        ': t 2 0 do 40 50 i pick . 2drop loop ; t'         "50 40"
wi "a comparison, and then i"    ': t 4 2 do i 3 = i . . loop ; t'                    "2 0 3 -1"
wi "case and of"                 ': t 4 0 do i case 1 of 10 . endof i of 20 . endof endcase loop ; t'  "20 10 20 20"
wi "a word that is run while compiling"  ': m s" 5 +" evaluate ; immediate : t 2 0 do i m . loop ; t'  "5 6"
wi "postpone of it"              ': m postpone i 5 postpone literal postpone + ; immediate : t 2 0 do m . loop ; t'  "5 6"
wi "code that runs after postpone of it"  ': m (code-here) postpone i (code-here) < ; immediate : t 2 0 do m [ p. ] . loop ; t'  "99 0 1"
wi "postpone of +loop"           ': m 2 postpone literal postpone +loop ; immediate : t 5 0 do i . m ; t'  "0 2 4"
wi "a word, with the switch off"  '0 (optimize) ! : t 2 0 do 10 i + . i 5 + . loop ; t'  "10 5 11 6"
wi "an error, and it is forgotten"  ': bad 3 0 do 5 i nosuchword
: t 3 ; t . depth .'             "? nosuchword 3 0"
wi "a local with its name"       ': t {: i :} 2 0 do i 4 + . loop ; 9 t'              "note: local i shadows an existing word 13 13"

# --- +loop by a known step ---
wx "a known step, up onto the limit and past it"     ': t do i . 5 +loop ; 20 0 t 18 0 t 1 0 t'      "0 5 10 15 0 5 10 15 0"
wx "a known step, down onto the limit and past it"   ': t do i . -5 +loop ; 0 20 t 2 20 t 0 1 t'     "20 15 10 5 0 20 15 10 5 1"
wx "a known step of zero goes round again"           'variable n : t 0 n ! 3 0 do i . 1 n +! n @ 4 = if leave then 0 +loop ; t'  "0 0 0 0"
wx "a known step too wide for an immediate"          ': t do i . 5000000000 +loop ; 15000000000 0 t 10000000001 0 t'  "0 5000000000 10000000000 0 5000000000 10000000000"
wx "a known step of the smallest number"             ': t do i . $8000000000000000 +loop ; 0 1 t $8000000000000000 0 t'  "1 0 -9223372036854775808"
wx "a known step that is a constant, and one worked out"  '8 constant c : t 24 0 do i . c +loop 24 0 do i . 1 cells +loop 9 0 do i . 1 2 + +loop ; t'  "0 8 16 0 8 16 0 3 6"
wx "a known step with a number in front of it"       ': t 4 0 do 7 2 +loop . . ; t depth .'              "7 7 0"
wx "a known step with i in front of it"              ': t 4 0 do i 2 +loop . . ; t depth .'              "2 0 0"
wx "a known step with a comparison in front of it"   ': t 4 0 do i 2 = 2 +loop . . ; t depth .'          "-1 0 0"
wx "a known step in a loop in a loop"                ': t 6 0 do 20 0 do i j + . 10 +loop i . 3 +loop ; t'  "0 10 0 3 13 3"
wx "a step that a then follows is on the stack"      ': t 9 0 do i . i if 4 else 2 then +loop ; t'       "0 2 6"

# --- a stack underflow has to stay one, and nothing is stored ---
li_n=0; li_src='variable v 8 allot variable w'
for w in 'i !' 'i c!' 'i w!' 'i l!' 'i +!' 'i 2!' '5 i 2!' 'i +' 'i -' 'i *' 'i and' 'i =' 'i u<' 'i < if then' 'i = if then' \
         'i lshift' '+loop 9 0 do' 'dup i c!' 'dup 5 i 2!' \
         'i 1+ !' 'i cells ! ' 'i 0 + c!' 'i 1+ 1- !' 'i cells i 7 * - !' '0 i + w!' 'i v + v - l!' 'i 4 + 4 - +!' 'i 1+ 1- 2!' '5 i 1+ 1- 2!' \
         'i cells +' 'i 1+ -' 'v i cells + =' 'i 4 + < if then' 'i 4 + *' 'dup i 1+ 1- c!'; do
    li_src="$li_src
77 v ! 78 v cell+ ! : t v 1+ v do $w loop ; t .\" not caught: $w \"
v @ . v cell+ @ . .\" kept\""; ((li_n++))
done
li_src="$li_src
77 v ! 78 v cell+ ! : t v 1+ v do i 2! loop ; 5 t .\" not caught: 2! \"
v @ . v cell+ @ . .\" kept\""; ((li_n++))
li_out=$(run_forth "$li_src" | sed '/^> /d')
hw_check "one item too few underflows with i waiting, and stores nothing, in $li_n forms" \
    "$(grep -c 'stack underflow' <<< "$li_out") $(grep -c '^77 78 kept' <<< "$li_out") $(grep 'not caught' <<< "$li_out")"  "$li_n $li_n "

# --- what gets compiled ---
# In bytes, more than an empty loop. The first is x86-64's, the second ARM64's.
lsz() {
    local want="$2"; [ $wk_arch = arm64 ] && want="$3"
    wx "in a loop: $1" "$wz_pre
: e do loop ; (code-here) ' e - constant e#
: t do $1 loop ; (code-here) ' t - e# - 100 + ."  "$((100 + want))"
}
lsz 'i'             11  8
lsz 'i @'           11  8
lsz 'i c@'          12  8
lsz 'i w@'          12  8
lsz 'i l@'          11  8
lsz 'i 2@'          20 16
lsz 'i !'           14 12
lsz 'i c!'          14 12
lsz 'i w!'          15 12
lsz 'i l!'          14 12
lsz 'i 2!'          24 20
lsz 'i +!'          14 24
lsz '0 i !'          8  4
lsz '0 i c!'         4  4
lsz '0 i w!'         6  4
lsz '0 i l!'         7  4
lsz '5 i c!'         4  8
lsz '5 i +!'         5 16
# With a scale and an offset. V is at an address that x86-64 needs 32 bits for.
lsz 'i cells'       15 12
lsz 'i 2*'          14 12
lsz 'i 2* 2*'       15 12
lsz 'i 1+'          12 12
lsz 'i 1-'          12 12
lsz 'i cell+'       12 12
lsz 'i 4 +'         12 12
lsz '4 i +'         12 12
lsz 'i 1000 +'      15 12
lsz 'i 5000 +'      15 16
lsz 'i 5000000000 +'  25 24
lsz 'i 1+ cells'    19 16
lsz 'i cells 1+'    19 16
lsz 'i cells cells' 22 16
lsz 'i 2* 2* 2* 2*' 21 16
lsz 'i v +'         15 20
lsz 'v i +'         15 20
lsz 'i cells v +'   19 20
lsz 'v i cells +'   19 20
lsz 'i cells v + cell+'  19 20
lsz 'v i -'         22 20
lsz 'i v -'         21 20
lsz 'i v + cells'   22 24
lsz 'i v + 2*'      21 24
lsz 'i cells @'     19 16
lsz 'i 4 + @'       12 12
lsz 'i 5000 + @'    15 12
lsz 'i 5004 + @'    15 16
lsz 'i 5001 + @'    15 16
lsz 'i v + @'       15 20
lsz 'v i cells + @' 19 20
lsz 'v i cells + c@'  20 24
lsz 'i 2* v + w@'   20 20
lsz 'i cells 5000000000 + @'  25 24
lsz 'v i cells + 2@'  31 28
lsz 'v i cells + !' 22 24
lsz '7 v i cells + !'  16 20
lsz '0 v i cells + !'  16 16
lsz '7 v i + c!'     8 20
lsz 'i v i cells + !'  16 20
lsz 'i 1+ v i cells + !'  17 24
lsz '7 v i cells + +!'  13 28
lsz 'v i cells + 2!'  35 32
lsz 'i cells +'     14 16
lsz 'i 1+ ='        22 20
lsz 'i i !'          8  8
lsz 'i v !'         11 12
lsz 'i to u'        11 12
lsz 'i +'           10 12
lsz 'i -'           10 12
lsz 'i and'         10 12
lsz 'i *'           11 12
lsz 'i ='           21 16
lsz 'i i +'         17 12
lsz 'i dup'         19 12
lsz 'i negate'      17 12
wx "a known step: what +loop adds"  "$wz_pre
: e do loop ; (code-here) ' e - constant e#
: a do 8 +loop ; (code-here) ' a - e# - 100 + . : b do 1000 +loop ; (code-here) ' b - e# - 100 + .
: c do -8 +loop ; (code-here) ' c - e# - 100 + . : d do 5000000000 +loop ; (code-here) ' d - e# - 100 + ." \
    "$([ $wk_arch = arm64 ] && echo '100 100 100 112' || echo '100 103 100 109')"
wx "2@ and 2! with a known address: what is compiled"  "$wz_pre
: a v 2@ ; (code-here) ' a - empty - 100 + . : b v 2! ; (code-here) ' b - empty - 100 + ." \
    "$([ $wk_arch = arm64 ] && echo '120 124' || echo '125 129')"
wx "with the switch off i does not wait"  "$wz_pre
0 (optimize) ! : e do loop ; (code-here) ' e - constant e#
: a do i loop ; (code-here) ' a - e# - : b do dup loop ; (code-here) ' b - e# - : c do i @ loop ; (code-here) ' c - e# -
rot - swap - 100 + . : f do +loop ; (code-here) ' f - : g do 5 +loop ; (code-here) ' g - : h 5 ; (code-here) ' h - : h0 ; (code-here) ' h0 - -
- swap - 100 + ."  "100 100"

# =========================================================================
section "Compare And Branch: Results"
# =========================================================================
# With the optimizations on, a comparison right in front of if, while or until
# leaves no flag: the two become one compare and jump (docs/Compiler.md, "A
# Comparison and Its Branch"). tests/waiting.fs asks each comparison in front of
# each of the three words, with its operands on the stack, one known and both
# known, and compares the answer with the flag the word leaves by itself. As
# above, all of it prints the same with the switch off.
wk branches 8325       '=' '<>' '<' '>'
wk branches 8325       '<=' '>=' 'u<' 'u>'
wk branches 8325       'u<=' 'u>='
wk zero-branches 222   0= '0<>' '0<' '0>'

# Four that take a few words to say in Forth, against that: by their xt, copied, with
# known operands, and `u>` in front of if, while and until.
wx "2*, cells, cell+ and u>: the same as their definitions in Forth"  "$wk_pre
s\" 2*\" ' ref-2* like-one s\" cells\" ' ref-cells like-one s\" cell+\" ' ref-cell+ like-one
s\" u>\" ' ref-u> like-two" \
    "2*: 0 wrong of 111 cells: 0 wrong of 111 cell+: 0 wrong of 111 u>: 0 wrong of 17797"
wx "...and at the prompt" \
    '0 cells . -3 cells . 0 cell+ . -8 cell+ . -5 2* . 1 63 lshift dup 2* . dup cells . dup 1- 2* . dup 1- 1 u> . 1 over 1- u> . -1 over u> . -1 u> . 5 5 u> . 0 0 u> .' \
    "0 -24 8 0 -10 0 0 -2 -1 0 -1 0 0 0"

# In each of these y or n is printed for one question after another.
wb() { wx "a comparison and a branch: $1" ": y 121 emit ; : n 110 emit ; : yn if y else n then ; variable v
create buf 64 allot  buf 32 + constant mid  12 value u  defer d ' 0= is d
$2"  "$3"; }
wb "an address known"            ': t dup v = if y else n then v u< if y else n then ; v t v 1- t v 1+ t'  "ynnynn"
wb "an address computed"         ': t dup buf 32 + = if y else n then mid u>= if y else n then ; mid t mid 1- t'  "yynn"
wb "two addresses on the stack"  ': t < if y else n then ; buf mid t mid buf t v v t'  "ynn"
wb "an address compared with 0"  ': t v 0= if y else n then v 0<> if y else n then v if y else n then ; t'  "nyy"
wb "a constant and a value"      ': t mid = if y else n then u < if y else n then u 12 = if y else n then ; 11 mid t 12 mid t'  "yyyyny"
wb "an address out of reach"     '100 allocate drop constant m : t m = if y else n then ; m t m 1+ t'  "yn"
wb "what is under the operands stays" ': t < if 1 else 2 then ; 7 8 3 4 t . . . : t2 4 < if 1 else 2 then ; 7 8 3 t2 . . . : t3 0= if 1 else 2 then ; 7 8 3 t3 . . .'  \
   "1 8 7 1 8 7 2 8 7"
wb "one inside another"          ': t {: a b e f :} a b < if e f = if 1 else 2 then else e f <> if 3 else 4 then then . ; 1 2 3 3 t 1 2 3 4 t 2 1 3 4 t 2 1 3 3 t'  "1 2 3 4"
wb "nested, operands on the stack" ': t < if = if 1 else 2 then else = if 3 else 4 then then . ; 5 5 1 2 t 5 6 1 2 t 5 5 2 1 t 5 6 2 1 t'  "1 2 3 4"
wb "one after another"           ': t dup 0< if drop -1 else dup 0= if else 0> if 1 else 99 then then then . ; -7 t 0 t 7 t'  "-1 0 1"
wb "else if, down a list"        ': t dup 10 < if drop 1 else dup 100 < if drop 2 else 1000 < if 3 else 4 then then then . ; 9 t 10 t 99 t 100 t 999 t 1000 t'  "1 2 2 3 3 4"
wb "a flag tested twice"         ': t < dup if y else n then if y else n then ; 1 2 t 2 1 t'  "yynn"
wb "a loop with while"           ': t begin dup 0> while dup . 1- repeat . ; 3 t 0 t'  "3 2 1 0 0"
wb "a loop with until"           ': t begin dup . 1+ dup 4 >= until . ; 1 t 9 t'  "1 2 3 4 9 10"
wb "a loop with both, and two whiles" \
   ': t begin dup 20 < while 3 + dup 11 <> while dup 17 = until 100 + then 1000 + then . ; 0 t 2 t 14 t 25 t'  "21 1011 1117 25"
wb "a loop in a loop"            ': t 0 begin dup 3 < while 0 begin dup 2 <> while 2dup + . 1+ repeat drop 1+ repeat drop ; t'  "0 1 1 2 2 3"
wb "until, operands on the stack" ': t begin 1+ 2dup = until . . ; 5 0 t'          "5 5"
wb "the flag kept"               ': t 5 < ; 4 t . 5 t . : t2 < ; 4 5 t2 . 5 4 t2 . : t3 0= ; 0 t3 . 1 t3 .'  "-1 0 -1 0 -1 0"
wb "the flag used by other words" ': t 5 < 1+ . ; 4 t 5 t : t2 2dup < -rot = or . ; 1 2 t2 2 2 t2 3 2 t2 : t3 0= negate . ; 0 t3 1 t3'  "0 1 -1 -1 0 1 0"
wb "the flag stored"             ': t 5 < v ! v @ . ; 4 t 5 t : t2 < to u u . ; 4 5 t2 5 4 t2'  "-1 0 -1 0"
wb "a number after it"           ': t 5 < 3 swap if . else drop then ; 4 t 6 t : t2 < 3 if y then . ; 1 2 t2'  "3 y-1"
wb "a sum after it"              ': t 5 < 3 4 + + . ; 4 t 5 t'                     "6 7"
wb "a comparison of a flag"      ': t 5 < 0= if y else n then ; 4 t 5 t : t2 < 0= 0= if y else n then ; 1 2 t2 2 1 t2 : t3 0= 0< if y else n then ; 0 t3 1 t3'  "nyynyn"
wb "a comparison with a flag"    ': t 5 < = if y else n then ; -1 4 t 0 4 t 0 5 t' "yny"
wb "drop after it"               ': t 5 < drop y ; 4 t : t2 5 = if then n ; 5 t2 6 t2'  "ynn"
wb "a call after it"             ': t 5 < yn ; 4 t 5 t : t2 < d yn ; 1 2 t2 2 1 t2'  "ynny"
wb "a call before it"            ': three 3 ; : t three 3 = if y then three < if n then ; 1 t 4 t'  "yny"
wb "exit after it"               ': t dup 5 < exit y ; 4 t . . 5 t . .'            "-1 4 0 5"
wb "exit in it"                  ': t 5 < if y exit then n ; 4 t 5 t : t2 = if exit then n ; 1 1 t2 1 2 t2'  "ynn"
wb "recurse in it"               ': t dup 0> if dup . 1- recurse else 0= if y else n then then ; 3 t'  "3 2 1 y"
wb "recurse after it"            ': t dup 1 > if 1- recurse else . then ; 9 t : t2 dup -1 = if drop y exit then 0< recurse ; -5 t2'  "1 y"
wb "in a do loop"                ': t 6 0 do i 2 = if y else i 4 > if n else i . then then loop ; t'  "0 1 y3 4 n"
wb "in a do loop, with leave"    ': t 9 0 do i 3 = if leave then i . loop ; t'     "0 1 2"
wb "in a do loop, with unloop"   ': t 9 0 do i 3 = if unloop y exit then i . loop n ; t'  "0 1 2 y"
wb "in front of ?do and +loop"   ': t 5 0= 3 swap ?do i . loop 6 0 do i 2 = if y then 2 +loop ; t'  "0 1 2 y"
wb "in front of of"              ': t case 5 0= of 1 endof 5 0<> of 2 endof 3 swap endcase . ; 0 t -1 t 7 t : t2 case 3 < of y endof n endcase ; 7 2 t2'  "1 2 3 n"
wb "with locals"                 ': t {: a b :} a b < if a . then a 3 = if b . then b 0= if y then ; 1 2 t 3 0 t'  "1 0 y"
wb "with locals, and to"         ': t {: a :} begin a 3 < while a 1+ to a repeat a . ; 0 t 9 t'  "3 9"
wb "locals under one operand"    ': t {: a :} 5 a < if y else n then ; 4 t 6 t'    "ny"
wb "a comment between"           ': t 5 < ( is it ) if y else n then ; 4 t 5 t'    "yn"
wb "the end of a line between"   ': t 5 <
if y else < \ here
if y else n then then ; 4 t 1 2 5 t 2 1 5 t'  "yyn"
wb "[ ] between"                 ': t 5 < [ ] if y else n then ; 4 t 5 t : t2 5 [ ] < if y else n then ; 4 t2 5 t2 : t3 < [ here drop ] if y else n then ; 1 2 t3 2 1 t3'  "ynynyn"
wb "a comparison written out for (code-here)"  ': m (code-here) ; immediate : t < m [ (code-here) = . ] if y else n then ; 1 2 t 2 1 t'  "-1 yn"
wb "literal between"             ': t 5 < [ 7 ] literal swap if . else drop n then ; 4 t 5 t : t2 [ 5 ] literal < if y else n then ; 4 t2 5 t2'  "7 nyn"
wb "[char] and to between"       ': t 5 < [char] A swap if emit else drop then ; 4 t 5 t : t2 5 < 9 to u if u . then ; 4 t2'  "A9"
wb "postpone of the comparison"  ': m postpone < ; immediate : t m if y else n then ; 1 2 t 2 1 t : m5 5 postpone literal postpone < ; immediate : t2 m5 if y else n then ; 4 t2 5 t2'  "ynyn"
wb "postpone of the branch"      ': m postpone if ; immediate : t 5 < m y else n then ; 4 t 5 t : w postpone while ; immediate : r postpone until ; immediate
: t2 begin dup 3 < w dup . 1+ repeat drop begin 1- dup 0= r . ; 3 1 t2'  "yn 1 2 0"
wb "postpone of both"            ': m postpone 0= postpone if ; immediate : t m y else n then ; 0 t 1 t : m2 7 postpone literal postpone = postpone if ; immediate : t2 m2 y else n then ; 7 t2 1 t2'  "ynyn"
wb "evaluated"                   ': m s" 5 < if" evaluate ; immediate : t m y else n then ; 4 t 5 t : c s" 5 <" evaluate ; immediate : t2 c if y else n then ; 4 t2 5 t2'  "ynyn"
wb "a macro that reads (code-here)" ': m (code-here) ; immediate : t 5 < m [ (code-here) = . ] if y else n then ; 4 t 5 t'  "-1 yn"
wb "a string, and abort\""       ': t 5 < s" ab" type if y then ; 4 t : t2 5 < abort" low" y ; 5 t2 4 t2'  "abyylow"
wb "the switch turned in between" ': t 5 < [ 0 (optimize) ! ] if y else n then < [ -1 (optimize) ! ] if y else n then ; 1 2 4 t 2 1 5 t'  "yynn"
wb "nine numbers in front"       ': t 1 2 3 4 5 6 7 8 0= if y else n then + + + + + + . ; t : t2 1 2 3 4 5 6 7 8 < if y else n then + + + + + . ; t2 : t3 1 2 3 4 5 6 7 8 9 > if y else n then + + + + + + . ; t3'  "n28 y21 n28"
wb "if after nothing but if"     ': t if y else n then ; 1 t 0 t 1 2 < t'          "yny"
wb "a branch over a lot of code" ": t 5 < if
$(for i in {1..400}; do echo 'v @ drop v @ drop v @ drop v @ drop v @ drop'; done)
y else n then ; 4 t 5 t
: t2 begin dup 5 < while 1+
$(for i in {1..400}; do echo 'v @ drop v @ drop v @ drop v @ drop v @ drop'; done)
dup 3 = until y then . ; 1 t2 9 t2"  "yn y3 9"

# --- case ---
wb "case with no of"             ': t case endcase ; 7 8 t . depth . : t2 case drop y 9 endcase ; 8 t2 depth .'  "7 0 y0"
wb "case with one of"            ': t case 5 of y endof endcase ; 5 t 6 t depth . : t2 case 5 of y endof n endcase ; 5 t2 6 t2 depth .'  "y0 yn0"
wb "case with several"           ': t case 1 of 10 endof -1 of 20 endof 5000000000 of 30 endof 0 of 40 endof dup 1+ swap endcase . ; 1 t -1 t 5000000000 t 0 t 7 t depth .'  "10 20 30 40 8 0"
wb "case with no default, and none that matches" ': t case 1 of 10 endof 2 of 20 endof endcase ; 99 3 t . depth .'  "99 0"
wb "the first of two that match" ': t case 1 of y endof 1 of n endof endcase ; 1 t depth .'  "y0"
wb "case in case, in an arm"     ': t case 1 of case 1 of 11 endof 2 of 12 endof 10 swap endcase endof 2 of case 1 of 21 endof 20 swap endcase endof nip 0 swap endcase . ; 1 1 t 2 1 t 3 1 t 1 2 t 5 2 t 1 5 t depth .'  "11 12 10 21 20 0 0"
wb "case in case, in the default" ': t case 1 of y endof dup case 2 of n endof 3 of 33 . endof endcase endcase ; 1 t 2 t 3 t 4 t depth .'  "yn33 0"
wb "what is under the selector stays" ': t case 1 of 10 endof 2 of 20 endof 30 swap endcase ; 7 8 1 t . . . 7 8 2 t . . . 7 8 3 t . . .'  "10 8 7 20 8 7 30 8 7"
wb "a selector and a choice made of others" ': t dup 1+ case dup 1- 5 + of y endof over 1+ of n endof endcase drop ; 3 t : t2 case u of y endof mid of n endof v @ of 3 . endof endcase ; 7 v ! 12 t2 mid t2 7 t2 1 t2 depth .'  "nyn3 0"
wb "both known"                  ': t case 5 5 of y . endof n endcase ; 8 t : t2 case 5 6 of n endof y . endcase ; 8 9 t2 depth .'  "y8 y5 1"
wb "a comparison for a choice, and for a selector" ': t case 5 < true of y endof n endcase ; 4 t 6 t : t2 < case true of y endof n endcase ; 1 2 t2 2 1 t2 depth .'  "ynyn0"
wb "exit in an arm, and in a loop" ': t case 1 of y exit endof 2 of n endof endcase 9 . ; 1 t 2 t 3 t depth . : t2 5 0 do i case 1 of y endof 3 of n unloop exit endof endcase loop 9 . ; t2 depth .'  "yn9 9 0 yn0"
wb "leave in an arm"             ': t 9 0 do i case 0 of y endof 2 of n leave endof i . endcase loop 7 . ; t depth .'  "y1 n7 0"
wb "case in begin loops"         ': t begin dup case 3 of y endof 0 of n drop exit endof . 0 endcase 1- again ; 3 t depth . : t2 begin 1- dup case 1 of true endof false swap endcase until ; 5 t2 . depth .'  "y2 1 n0 1 0"
wb "case with locals"            ': t {: a b :} a case b of y endof 5 of b . endof a . endcase ; 3 3 t 5 2 t 7 2 t depth .'  "y2 7 0"
wb "case with the choice on the next line" ': t case 1
of 10
endof 2
of 20 endof
endcase . ; 1 t 2 t depth .'  "10 20 0"
wb "case by postpone"            ': o postpone of ; immediate : e postpone endcase ; immediate : t case 1 o y endof 2 o n endof 9 . e ; 1 t 2 t 3 t depth .'  "yn9 0"
wb "of in a word that compiles"  ': o: postpone literal postpone of ; immediate : t case [ 2 3 + ] o: y endof 1 of n endof endcase ; 5 t 1 t 2 t depth .'  "yn0"
wb "case evaluated"              ': m s" case 5 of" evaluate ; immediate : t m y endof n endcase ; 5 t 6 t depth .'  "yn0"
wb "case, the switch turned in it" ': t case 1 of y endof [ 0 (optimize) ! ] 2 of n endof [ -1 (optimize) ! ] 3 of y endof 9 . endcase ; 1 t 2 t 3 t 4 t depth .'  "yny9 0"

# One item too few underflows here too, and leaves an empty stack.
wbu_words=('0= if then' '0< if then' '0> if then' '0<> if then' '4 < if then' '0 = if then' '5000000000 = if then' 'v = if then'
    '< if then' '7 swap < if then' 'begin 0= until' 'begin 4 < until' 'begin < until' 'begin 0= while repeat' 'begin 4 = while repeat' 'begin = while repeat'
    'u> if then' '4 u> if then' 'begin u> until' 'case endcase' 'case 1 of 10 endof endcase' 'case 1 of 10 endof 2 of 20 endof endcase' 'case of endof endcase')
wbu_src='variable v'
for w in "${wbu_words[@]}"; do wbu_src="$wbu_src
: t $w ; t 1 .\" not caught: $w \"
depth ."; done
wbu_out=$(run_forth "$wbu_src" | sed '/^> /d')
hw_check "an empty stack underflows, in ${#wbu_words[@]} forms" \
    "$(grep -c 'stack underflow' <<< "$wbu_out") $(grep -c '^0 ' <<< "$wbu_out") $(grep 'not caught' <<< "$wbu_out")" \
    "${#wbu_words[@]} ${#wbu_words[@]} "
for w in '< if then' 'u< if then' 'u> if then' 'begin u> until' 'begin = until' 'begin > while repeat'; do
    wx "one item where two are compared underflows: $w"  ": t 65 emit $w 66 emit ; 3 t
7 ."  "Astack underflow 7"
done

# --- a comparison that waits does not reach the next definition ---
wf "a comparison, then an unknown word"    ': bad < nosuchword'
wf "a comparison, then a throw"            ': bad 5 < boom'
wf "a comparison, then a definition"       ': bad 5 < : bad2 if ;'
wf "a comparison and while, with no begin" ': bad 5 < while'
wf "a comparison and until, with no begin" ': bad < until'
wf "a comparison and until, closing an if" ': bad if 0= until'
wf "a comparison before an unfinished if"  ': bad 5 < if ;'
wf "a comparison, then a wrong to"         ': bad 5 < to nosuchword'
wx "an error caught after a comparison keeps it" \
"variable v : ev s\" 5 < to v\" evaluate ; : m ['] ev catch drop ; immediate
: t m if 1 else 2 then . ; 4 t 5 t"  "v: not a value or deferred word 1 2"

# --- and it is not the last call, nor hides where a branch lands ---
wt "a comparison after a call"            ': a1 pa r> drop ; : t 1 2 a1 < if then ; : u t pb ; [[ u ]] 2drop'  "[AB]"
wt "a call in an if, and the end"         ': t < if pa then ; : u t pb ; [[ 1 2 u 2 1 u ]]'  "[ABB]"
wt "a call in both arms"                  ': t 5 < if pa else pb then ; : u t pb ; [[ 4 u 5 u ]]'  "[ABBB]"
wt "a call and an exit in an if"          ': t 0= if pa exit then pb ; : u t pb ; [[ 0 u 1 u ]]'  "[ABBB]"
wt "a call that until falls to"           ': t begin 1- pa dup 0= until pb ; : u t pb ; [[ 2 u ]] drop'  "[AABB]"
tb "a comparison and until, between unloop and exit"  ': t 3 0 do begin unloop 1 < until exit loop ;'  n

# =========================================================================
section "Compare And Branch: What Gets Compiled"
# =========================================================================
# The bytes, in hexadecimal, since a compare and branch on two stack items takes
# as much room on ARM64 as the call and branch it replaces. The branch in `if
# then` goes to the next instruction, so its distance is 0 on x86-64 and one
# instruction on ARM64. ARM64's prolog and the return are left out.
wc_pre="$wz_pre
: h. ( u -- ) base @ >r hex 0 <# # # #> type r> base ! ;
' t0 c@ \$C3 = constant x86?
: code ( xt -- ) (code-here) x86? if 1- swap do i c@ h. loop else
    8 - swap 4 + do i 3 + c@ h. i 2 + c@ h. i 1+ c@ h. i c@ h. 4 +loop then ;"
wcode() {  # <definition> <x86-64 bytes> <ARM64 instructions>, both in hexadecimal
    local want="$2"; [ $wk_arch = arm64 ] && want="$3"
    wx "compiled as one: $1"  "$wc_pre
: t $1 ; ' t code"  "$(tr -d ' \n' <<< "$want" | tr a-f A-F)"
}
# Each comparison: the word, x86-64's jump and ARM64's condition, both of them
# for the opposite of what the word asks.
for w in '= 85 1' '<> 84 0' '< 8d a' '> 8e d' '<= 8f c' '>= 8c b' 'u< 83 2' 'u<= 87 8' 'u>= 82 3' 'u> 86 9'; do
    set -- $w
    wcode "$1 if then"        "4d3937 4d8b7708 4d8d7f10 0f${2}00000000"   "f9400261 eb14003f a8c1527f 5400002$3"
    wcode "5 $1 if then"      "4983fe05 4d8b37 4d8d7f08 0f${2}00000000"          "f100169f f8408674 5400002$3"
done
wcode '0= if then'            "4d85f6 4d8b37 4d8d7f08 0f8500000000"            "f100029f f8408674 54000021"
wcode '0<> if then'           "4d85f6 4d8b37 4d8d7f08 0f8400000000"            "f100029f f8408674 54000020"
wcode '0< if then'            "4d85f6 4d8b37 4d8d7f08 0f8d00000000"            "f100029f f8408674 5400002a"
wcode '0> if then'            "4d85f6 4d8b37 4d8d7f08 0f8e00000000"            "f100029f f8408674 5400002d"
wcode '0 = if then'           "4d85f6 4d8b37 4d8d7f08 0f8500000000"            "f100029f f8408674 54000021"
wcode '0 <> if then'          "4d85f6 4d8b37 4d8d7f08 0f8400000000"            "f100029f f8408674 54000020"
wcode '0 u< if then'          "4d85f6 4d8b37 4d8d7f08 0f8300000000"            "f100029f f8408674 54000022"
wcode '-5 < if then'          "4983fefb 4d8b37 4d8d7f08 0f8d00000000"            "b100169f f8408674 5400002a"
wcode '1000 < if then'        "4981fee8030000 4d8b37 4d8d7f08 0f8d00000000"      "f10fa29f f8408674 5400002a"
wcode '5000 < if then'        "4981fe88130000 4d8b37 4d8d7f08 0f8d00000000"      "d282710a eb0a029f f8408674 5400002a"
wcode '$123456789 < if then'  "48b98967452301000000 4c3bf1 4d8b37 4d8d7f08 0f8d00000000"  "d28cf12a f2a468aa f2c0002a eb0a029f f8408674 5400002a"
wcode 'begin < while repeat'  "4d3937 4d8b7708 4d8d7f10 0f8d05000000 e9eaffffff"   "f9400261 eb14003f a8c1527f 5400004a 17fffffc"
wcode 'begin 5 < while repeat' "4983fe05 4d8b37 4d8d7f08 0f8d05000000 e9eaffffff"         "f100169f f8408674 5400004a 17fffffd"
wcode 'begin 0= while repeat' "4d85f6 4d8b37 4d8d7f08 0f8505000000 e9ebffffff"          "f100029f f8408674 54000041 17fffffd"
wcode 'begin < until'         "4d3937 4d8b7708 4d8d7f10 0f8defffffff"     "f9400261 eb14003f a8c1527f 54ffffaa"
wcode 'begin 5 < until'       "4983fe05 4d8b37 4d8d7f08 0f8defffffff"            "f100169f f8408674 54ffffca"
wcode 'begin 0= until'        "4d85f6 4d8b37 4d8d7f08 0f85f0ffffff"            "f100029f f8408674 54ffffc1"
wcode '5 < ( so ) if then'    "4983fe05 4d8b37 4d8d7f08 0f8d00000000"            "f100169f f8408674 5400002a"
# A plain flag, and a comparison with something in between, are what they were.
wcode 'if then'               "4d85f6 4d8b37 4d8d7f08 0f8400000000"       "f100029f f8408674 54000020"
wcode '5 < [ ] if then'       "498b07 4983fe05 410f9cc6 450fb6f6 49f7de 4d85f6 4d8b37 4d8d7f08 0f8400000000" \
                              "f940027f f100169f da9fa3f4 f100029f f8408674 54000020"
# `of` is `over = if drop`, with a drop and a compare and branch laid down in place.
wcode 'case of endof endcase' \
    "498b4708 4d3b37 4d8b37 4d8d7f08 0f850c000000 4d8b37 4983c708 e907000000 4d8b37 4983c708" \
    "f940067f f8408661 eb01029f aa0103f4 54000061 f8408674 14000002 f8408674"
wsame() { wx "the same code: $1"  "$wc_pre
: t1 $1 ; (code-here) ' t1 - constant #1 : t2 $2 ; (code-here) ' t2 - constant #2 ' t1 #1 ' t2 #2 compare . #1 0<> ."  "0 -1"; }
wsame 'case 1 of 10 endof endcase'       '1 over = if drop 10 else drop then'
wsame 'case 1 of 10 endof 2 of 20 endof negate endcase' \
      '1 over = if drop 10 else 2 over = if drop 20 else negate drop then then'
# What waits is written out in front of endcase, as it is at a `[`.
wsame 'dup case 1 of 1+ endof 1+ endcase'  'dup 1 over = if drop 1+ else 1+ [ ] drop then'
wsame '1+ 5 case of negate endof endcase' '1+ 5 over = if drop negate else drop then'
wsame '5 case 5 of 1 endof 2 swap endcase' '5 5 over = if drop 1 else 2 swap [ ] drop then'
# A program that runs `of` may have a branch land in front of it, so there it goes by
# nothing that is known. A word of a program's that ends in front of it does the same.
wx "the same code: of, run by a program"  "$wc_pre
: m1 5 postpone literal 6 postpone literal postpone of ; immediate
: m2 5 postpone literal 6 postpone literal ; immediate
: t1 case m1 endof endcase ; (code-here) ' t1 - constant #1 : t2 case m2 of endof endcase ; (code-here) ' t2 - constant #2 ' t1 #1 ' t2 #2 compare . #1 0<> ."  "0 -1"
# The sizes x86-64 and ARM64 come to, less those of an empty definition.
wsz 'case 5 of endof endcase'   32 24
wsz '5 < depth'                 22 12
# A call that a branch lands behind stays a call, and one that exit or the end
# follows directly is a jump.
wsz '0= if depth then'          21 16
wsz '0= if depth exit then depth'  25 20
wsz '5 < if depth else depth then'  32 24

# =========================================================================
section "Copied Primitives: Results"
# =========================================================================
# With the optimizations on, a reference to a short primitive compiles as the
# primitive's own instructions, with no call (docs/Compiler.md, "Primitives
# Copied in Place"). tests/waiting.fs compiles each one alone, first, last and
# between two calls, and compares what those leave with what the primitive leaves
# when it is reached by its xt, over the ends of every range. As above, nothing
# here says what was compiled, so all of it prints the same with the switch off.
wk_when="copied and called"
wk copies 6845   dup drop swap
wk copies 6845   over + -
wk copies 6845   '*' negate 1+
wk copies 6845   1- abs min
wk copies 6845   max and or
wk copies 6845   xor invert rot
wk copies 6845   nip tuck 2dup
wk copies 6845   2drop = '<>'
wk copies 6845   '<' '>' '<='
wk copies 6845   '>=' 'u<' 'u<='
wk copies 6845   'u>=' 0= '0<>'
wk copies 6845   '0<' '0>' 's>d'
wk copies 6845   'um*' 'm*' lshift
wk copies 6845   rshift 2/ '2*'
wk copies 6845   cells cell+ 'u>'
wk copies 6845   -rot
wk fetch-copies 85     @ c@ w@ l@ 2@
wk store-copies 3330   ! c! w!
wk store-copies 3330   l! +! 2!
wk_when=
wx "pick, copied and called"  "$wk_pre
pick-copies"  "pick: 0 wrong of 40"
wx "here, >body and defer@, compiled and called" \
    "create cr 5 , defer d ' cr is d : t1 here ; : t2 >body ; : t3 defer@ ; t1 here = . ' cr t2 cr = . ' d t3 ' cr = . ' cr >body @ ."  "-1 -1 -1 5"

wq() { wx "copied primitives: $1" ": y 121 emit ; : n 110 emit ; : sq dup * ; variable v 7 constant k 3 value u
$2"  "$3"; }
wq "one after another"           ': t dup * swap dup * + 1+ negate ; 3 4 t .'       "-26"
wq "alone, first and last"       ': d1 dup ; : s1 swap sq ; : s2 sq swap ; 5 d1 . . 2 3 s1 . . 2 3 s2 . .'  "5 5 4 3 2 9"
wq "in both arms of an if"       ': t if dup else over then . . ; 1 2 -1 t . 1 2 0 t .'  "2 2 1 1 2 1"
wq "where branches land"         ': t dup if 1+ then dup 5 > if 1- else 1+ then 2dup ; 1 0 t . . . . 1 9 t . . . .'  "1 1 1 1 9 1 9 1"
wq "right after then, at the end" ': t if swap then - ; 9 2 0 t . 9 2 -1 t .'       "7 -7"
wq "in a do loop"                ': t 0 swap 0 do i + loop ; 10 t . : t2 5 0 do i dup * i swap - . loop ; t2'  "45 0 0 -2 -6 -12"
wq "in nested do loops"          ': t 0 3 0 do 3 0 do i j * + dup drop loop loop ; t .'  "9"
wq "with leave and unloop"       ': t 9 0 do dup i = if drop i leave then loop ; 4 t . : t2 9 0 do dup i = if drop i 1+ unloop exit then loop nip ; 6 t2 .'  "4 7"
wq "in a +loop and a ?do"        ': t 0 swap 0 ?do i + 2 +loop ; 9 t . 0 t .'       "20 0"
wq "in begin loops"              ': t begin dup while dup . 1- repeat drop ; 3 t : t2 begin 1+ dup 7 and 0= until ; 9 t2 . : t3 begin 2dup > while 1+ repeat nip ; 5 1 t3 .'  "3 2 1 16 5"
wq "with locals"                 ': t {: a b :} a b over swap - * b a rot + + ; 5 3 t .'  "18"
wq "last, with locals"           ': t {: a b :} a b swap ; 5 3 t . . (lp@) (lp0@) = .'  "5 3 -1"
wq "with locals and exit"        ': t {: a :} a dup 0< if negate exit then 1+ ; -5 t . 5 t . (lp@) (lp0@) = .'  "5 6 -1"
wq "with recurse"                ': t dup 1 > if dup 1- recurse * then ; 10 t . : f dup 2 < if drop 1 else dup 1- recurse swap 2 - recurse + then ; 15 f .'  "3628800 987"
wq "before exit"                 ': t dup if dup exit then 1- ; 3 t . . 0 t . : t2 swap exit ; 1 2 t2 . .'  "3 3 -1 1 2"
wq "after a known operand"       ': t 4 + dup 3 * swap v ! v @ + ; 1 t .'           "20"
wq "before a known operand"      ': t dup 4 + swap 1 lshift + k + ; 5 t .'          "26"
wq "between a number and its use" ': t 5 swap - 7 over + ; 2 t . .'                 "10 3"
wq "before a comparison and a branch" ': t dup 5 < if y else n then over < if y else n then ; 9 4 t 1 6 t'  "yynn"
wq "after a comparison"          ': t 5 < negate swap 0= + . ; 0 4 t 1 9 t : t2 < 1+ ; 1 2 t2 . 2 1 t2 .'  "0 0 0 1"
wq "a comparison, its flag kept" ': t < dup and ; 1 2 t . 2 1 t . : t2 0= ; 0 t2 . 5 t2 . : t3 0> swap u< ; 1 0 5 t3 . 1 -1 -1 t3 .'  "-1 0 -1 0 0 -1"
wq "with a value and a deferred word" "defer d ' sq is d : t u dup d + d dup u - ; t . ."  "141 144"
wq "of a variable's address"     ': t v dup @ 1+ over ! @ ; 6 v ! t .'              "7"
wq "with case"                   ': t case 1 1+ of 10 1+ endof 3 of 20 1- endof 1+ dup endcase ; 2 t . 3 t . 7 t .'  "11 19 8"
wq "postponed"                   ': m postpone dup postpone * ; immediate : t 1+ m 1+ ; 4 t . : m2 postpone swap ; : t2 [ m2 ] ; immediate'  "26"
wq "by compile,"                 ": t [ ' dup compile, ' * compile, ] 1+ ; 5 t ."  "26"
wq "by execute, ' and [']"       ": t ['] dup execute ['] + execute ; 4 t . 4 ' dup execute * . : x execute ; 9 ' 1+ x ."  "8 16 10"
wq "as a deferred word's action" "defer d ' dup is d : t d * ; 6 t . ' negate is d : t2 d ; 6 t2 . action-of d ' negate = ."  "36 -6 -1"
wq "with [ ] between"            ': t dup [ ] * [ 1 2 + drop ] 1+ ; 4 t .'          "17"
wq "at the end of a line"        ': t dup
* swap
[ here drop ] dup
* + ; 3 4 t .'  "25"
wq "a macro that reads (code-here)" ': m (code-here) ; immediate : t dup m [ (code-here) = 100 + . ] * ; 4 t .'  "99 16"
wq "evaluated"                   ': m s" dup *" evaluate ; immediate : t m 1+ m ; 2 t .'  "25"
wq "under a word of the same name" ': t dup ; : dup 5 ; : t2 dup ; 1 t . . t2 .'    "1 1 5"
wq "the switch turned in between" ': t dup [ 0 (optimize) ! ] dup * [ true (optimize) ! ] + dup ; 4 t . .'  "20 20"
wq "in a :noname and after does>" ':noname dup * ; constant x 5 x execute . : mk create , does> @ swap - ; 3 mk ch 10 ch .'  "25 -7"
wq "a lot of them"               ": t 0
$(for i in {1..300}; do echo '1+ dup 1+ swap drop 1-'; done) ; t .
: t2 5 0 do i 3 = if leave then
$(for i in {1..300}; do echo 'dup drop swap swap'; done) loop ; 1 2 t2 . ."  "300 2 1"

# A copy at the end of a definition is not the last call. A call before it is not
# one either, and its return may not be taken for a jump.
wt "a copy after a call"                  ': t pa dup ; : u t pb ; [[ 7 u ]] . .'  "[AB] 7 7"
wt "a copy after a word that returns past its caller"  ': a1 pa r> drop ; : t a1 dup ; : u t pb ; [[ u ]] depth .'  "[AB] 0"
wt "a copy, then a call"                  ': t dup pa ; : u t pb ; [[ 7 u ]] . .'  "[AB] 7 7"
wt "a copy between a call and an exit"    ': t if pa dup exit then pb over ; : u t pb ; [[ 1 2 -1 u ]] . . . [[ 1 2 0 u ]] . . .'  "[AB] 2 2 1 [BB] 1 2 1"
wt "a copy, where an if and a call meet"  ': t if pa then drop ; : u t pb ; [[ 5 1 u 5 0 u ]] depth .'  "[ABB] 0"

# --- the return stack ---
# These six find their caller's return address on the return stack when they are
# called, and none when they are copied. Each line runs both kinds on the same
# numbers: a word compiled as usual, and one that calls them by their xts.
wcr() { wx "return stack words: $1"  ": cc parse-word find drop compile, ; immediate
: a $2 ; : b $3 ;
11 22 33 44 a . . . . . depth 100 + . 11 22 33 44 b . . . . . depth 100 + ."  "$4 100 $4 100"; }
wcr ">r and r>"        '>r >r 1 r> r>'                'cc >r cc >r 1 cc r> cc r>'               "44 33 1 22 11"
wcr "r@"               '>r r@ r> 1+'                  'cc >r cc r@ cc r> 1+'                    "45 44 33 22 11"
wcr "2>r and 2r>"      '2>r 1 2r>'                    'cc 2>r 1 cc 2r>'                         "44 33 1 22 11"
wcr "2r@"              '2>r 2r@ 2r> 2drop 1'          'cc 2>r cc 2r@ cc 2r> 2drop 1'            "1 44 33 22 11"
wcr "a pair, one by one"  '2>r r@ r> r> + + 1 2 rot'  'cc 2>r cc r@ cc r> cc r> + + 1 2 rot'    "121 2 1 22 11"
wcr "one by one, a pair"  '>r >r 2r> 1'               'cc >r cc >r cc 2r> 1'                    "1 33 44 22 11"
wcr "one kind, then the other"  '>r 2>r cc 2r> cc r> 1' 'cc >r cc 2>r 2r> r> 1'                 "1 44 33 22 11"
wq "r> drop, past its caller"    ': r1 65 emit r> drop ; : t r1 66 emit ; : u t 67 emit ; u : t2 r1 ; : u2 t2 68 emit ; u2'  "ACAD"
wq "exit between them"           ': t >r r@ 5 > if r> 1+ exit then r> 1- ; 9 t . 3 t .'  "10 2"
wq "exit in a loop, past them"   ': t >r 9 0 do i 4 = if i unloop r> + exit then loop r> ; 100 t .'  "104"
wq "around a loop, and in one"   ': t >r 0 3 0 do i >r 10 0 do 1+ loop r> + loop r> + ; 100 t .'  "133"
wq "with i in a loop"            ': t 3 0 do i dup >r 1+ r> * . i . loop ; t'  "0 0 2 1 6 2"
wq "with locals"                 ': t {: a b :} a >r b >r a b + r> r> - * ; 7 3 t . (lp@) (lp0@) = .'  "-40 -1"
wq "with locals, and exit"       ': t {: a :} a >r a 5 > if r> exit then r> negate ; 7 t . 3 t . (lp@) (lp0@) = .'  "7 -3 -1"
wq "with recurse"                ': t dup if dup >r 1- recurse r> + then ; 100 t .'  "5050"
wq "of a known number"           ': t 5 >r v >r 7 r> ! r> v @ + ; t .'  "12"
wq "across a branch"             ': t swap >r if r> 1+ else r> 1- then ; 5 0 t . 5 1 t .'  "4 6"
wq "around a call"               ': t >r 2 sq r> sq ; 5 t . .'  "25 4"
wq "postponed"                   ': m postpone >r ; immediate : m2 postpone r> ; immediate : t m 1 m2 ; 8 t . .'  "8 1"
wq "around catch"                ': t >r '"['] sq catch r> ; 4 9 t . . . : t2 >r ['] abort catch r> ; 9 t2 . ."  "9 0 16 9 -1"
wq "not to be jumped to"         ': r1 r> drop ; : t 1 >r r> drop r1 ; : u t 5 . ; u 6 .'  "5 6"

# --- faults ---
# Each word with one item too few. The fault is inside the definition and not in
# the primitive, and has to be the same stack underflow.
wcu_words=("dup" "drop" "1 swap" "1 over" "1 +" "1 -" "negate" "1 *" "1+" "1-" "abs" "1 min" "1 max" "1 =" "1 <>" "1 <" "1 >" "1 <=" "1 >="
    "0=" "0<>" "0<" "0>" "1 and" "1 or" "1 xor" "invert" "1 2 rot" "1 2 -rot" "1 nip" "1 tuck" "1 2dup" "1 2drop" "1 lshift" "1 rshift" "2/" "2*" "cells" "cell+"
    "1 u<" "1 u<=" "1 u>=" "1 u>" "s>d" "1 um*" "1 m*" "@" "c@" "w@" "l@" "2@" "v !" "v c!" "v w!" "v l!" "v +!" "1 v 2!" "pick" ">body" "defer@" ">r" "1 2>r")
wcu_src='variable v 8 allot'
for w in "${wcu_words[@]}"; do
    # the operands go in by another word, so that nothing is known and it is a copy
    if [ "${w% *}" = "$w" ]; then wcu_w="$w"; wcu_in=""; else wcu_w="${w##* }"; wcu_in="${w% *}"; fi
    wcu_src="$wcu_src
: in $wcu_in ; : t in $wcu_w ; t 1 .\" not caught: $w \"
depth ."; done
wcu_out=$(run_forth "$wcu_src" | sed '/^> /d')
hw_check "one item too few underflows, in ${#wcu_words[@]} copied primitives" \
    "$(grep -c 'stack underflow' <<< "$wcu_out") $(grep -c '^0 ' <<< "$wcu_out") $(grep 'not caught' <<< "$wcu_out")" \
    "${#wcu_words[@]} ${#wcu_words[@]} "
for w in drop + 2drop '!' = rot; do
    wx "...and in the middle of a definition, and in a loop: $w" \
        ": p ; : t 65 emit p $w 66 emit ; t
7 . : t2 3 0 do $w loop ; t2
8 ."  "Astack underflow 7 stack underflow 8"
done
wx "...with locals, which are given back" ": t {: a :} drop drop ; 5 t
(lp@) (lp0@) = . depth ."  "stack underflow -1 0"
wx "...and caught it is a throw as before"  ": t drop ; : c ['] t catch . ; c
: t2 ['] drop catch . ; t2"  "$(run_forth ": t2 ['] drop catch . ; t2" | sed '/^> /d; s/ *ok$//') $(run_forth ": t2 ['] drop catch . ; t2" | sed '/^> /d; s/ *ok$//')"
wx "a full stack overflows in a copied dup"  ': t begin dup again ; 1 t
depth .'  "stack overflow 0"

# --- giving up a definition, and running out of room ---
wf "a copied word, then an unknown word"   ': bad dup swap nosuchword'
wf "a copied word, then a throw"           ': bad dup boom'
wf "numbers and copied words"              ': bad 5 dup swap 6 over nosuchword'
# Every number of bytes left, so the end falls at each place in a copy. The line
# stops there: P3 would say that the copies went on past the end.
wcf_src='(regions) 8 + constant lim  lim @ constant end  : fill (code-here) + lim ! ;'
for i in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32; do
    wcf_src="$wcf_src
marker gone 130 $i + fill : t $(printf 'rot %.0s' {1..45}) [ 80 emit 1 2 + . ] ;
end lim ! gone : t2 dup * ; 3 t2 100 + . lim @ (code-here) - 100000 > ."
done
wcf_out=$(run_forth "$wcf_src" | sed '/^> /d')
hw_check "the code space is full in the middle of a copy, at 33 places" \
    "$(grep -c '^code space full' <<< "$wcf_out") $(grep -c '109 -1' <<< "$wcf_out") $(grep -c 'P3' <<< "$wcf_out")"  "33 33 0"

# =========================================================================
section "Copied Primitives: What Gets Compiled"
# =========================================================================
# The code of a definition that holds one of them is the primitive's, byte for
# byte, and this long: x86-64 first, then ARM64. Some are not: most of the words that
# take their operands from registers (docs/Compiler.md), which have a shape of their own, and
# on x86-64 the return stack words, whose first instructions differ for want of a return
# address.
wcp=('dup 10 8' 'drop 7 4' 'swap 13 16' 'over 15 12' '+ 11 12' '- 14 12' 'negate 6 8' '@ 6 8' '! 18 16' '+! 18 24'
     '2! 26 20' '2@ 17 12' 'c@ 7 8' 'c! 18 16' '* 12 12' '1+ 7 8' '1- 7 8' 'abs 13 12' 'min 15 16' 'max 15 16'
     '= 22 16' '<> 22 16' '< 22 16' '> 22 16' '<= 22 16' '>= 22 16' '0= 10 12' '0<> 13 12' '0< 7 8' '0> 17 12'
     'and 11 12' 'or 11 12' 'xor 11 12' 'invert 6 8' 'rot 21 16' '-rot 21 16' 'nip 8 4' 'tuck 19 12' '2dup 19 12' '2drop 8 4'
     'pick 12 16' 's>d 14 12' 'um* 16 20' 'm* 16 20' 'lshift 17 12' 'rshift 17 12' '2/ 6 8' '2* 6 8' 'cells 7 8' 'cell+ 7 8'
     'u< 14 16' 'u<= 22 16' 'u>= 17 16' 'u> 22 16' 'w@ 7 8' 'w! 19 16' 'l@ 6 8' 'l! 18 16'
     '>r 9 8' 'r> 9 8' 'r@ 11 8' '2>r 13 16' '2r> 14 16' '2r@ 20 16')
wcp_own=' + - ! +! 2! c! * = <> < > <= >= 0= 0<> 0> and or xor rot -rot tuck 2dup u< u<= u>= u> w! l! swap 2@ abs min max lshift rshift '
[ $wk_arch = arm64 ] && wcp_own=' + - ! +! 2! c! * = <> < > <= >= and or xor rot -rot tuck u< u<= u>= u> w! l! swap 2@ min max lshift rshift '
wcp_src="$wk_pre
true (optimize) !"
for w in "${wcp[@]}"; do wcp_src="$wcp_src
s\" ${w%% *}\" copied?"; done
wcp_out=$(run_forth "$wcp_src" | sed '/^> /d')
for w in "${wcp[@]}"; do
    read -r w wcp_n wcp_arm <<< "$w"
    wcp_as=same; [[ $wcp_own = *" $w "* || ( $wk_arch = x86 && $w =~ ^2?(\>r|r[\>@])$ ) ]] && wcp_as=DIFFERS
    [ $wk_arch = arm64 ] && wcp_n=$wcp_arm
    hw_check "copied, not called: $w"  "$(awk -v w="$w:" 'index($0, w) == 1' <<< "$wcp_out")"  "$w:$wcp_n $wcp_as"
done
# Beside other things: the sizes add up, less those of an empty definition.
wsz 'dup *'                     7 8
wsz 'dup * dup'                 14 12
wsz '5 swap'                    14 12
wsz '4 + dup'                   14 12
wsz 'dup 4 +'                   14 12
wsz 'dup v !'                   10 12
wsz '= drop'                    26 20
wsz '= 0= drop'                 33 28
wsz 'dup if drop then'          19 12
wsz 'dup exit dup'              21 24
wsz 'recurse dup'               15 12
wsz '[ '\'' dup compile, ] dup' 15 12
# A call in front of a copy stays a call, and the copy is no call to turn into a
# jump: `depth` is called, `dup` is not.
wsz 'depth dup'                 15 12
wsz 'dup depth'                 14 8
wsz 'depth dup exit'            16 20
wx "postpone copies as well"  "$wz_pre
: m postpone dup ; immediate : t1 m m ; (code-here) ' t1 - : t2 dup [ ] dup ; (code-here) ' t2 - - 100 + ."  "100"
wx "with the switch off, a call each"  "$wz_pre
0 (optimize) ! : e ; (code-here) ' e - constant e#
: t1 dup ; (code-here) ' t1 - e# - constant call#  : t2 dup rot + here ; (code-here) ' t2 - e# - call# 4 * - 100 + . call# 100 + ."  \
    "100 $([ $wk_arch = arm64 ] && echo 104 || echo 105)"
wx "the newest word is called, whatever it is"  "$wz_pre
: newest dup ; (code-here) -1 state ! newest [ (code-here) swap - 100 + ."  "$([ $wk_arch = arm64 ] && echo 104 || echo 105)"

# --- the marks ---
# Which primitives may be copied, from their machine code, and whether both
# architectures say the same. Also what each needs on the stack, what it
# leaves, and where its probe is. It needs both assemblers: with one it checks what it
# can, and says so.
ck_out=$(python3 "$REPO_ROOT/tests/check_copied_primitives.py" \
    "$REPO_ROOT/src/arch/x86/core.s" "$REPO_ROOT/src/arch/arm64/core.s" 2>&1); ck_status=$?
if [ $ck_status = 3 ]; then
    printf "  ${YELLOW}SKIP${NC}  the copied primitives of the other architecture (no binutils for it)\n"
    ck_status=0; ck_out=$(sed '/^not disassembled/d' <<< "$ck_out")
fi
hw_check "the primitives that can be copied are marked, the same on both architectures" \
    "$ck_status ${ck_out%%:*}"  "0 64 may be copied"

# =========================================================================
section "Probes: Results"
# =========================================================================
# A copy or a short form has no probe for an item that is known to be on the stack
# (docs/Compiler.md, "Probes Left Out"). tests/probe_cases.py runs every
# copied primitive and every emitter that keeps the count with each number of items
# that is too few, and with just enough, some of them from the caller and the others
# from the definition. All of it goes the same with the switch off.
for w in $(python3 "$REPO_ROOT/tests/probe_cases.py" groups); do
    wpr_src=$(python3 "$REPO_ROOT/tests/probe_cases.py" source "$w")
    wpr_out=$(printf '%s\n' "$wpr_src" | BASICFORTH_PATH="$FORTH_LIB" timeout 60 $FORTH 2>&1 |
        python3 "$REPO_ROOT/tests/probe_cases.py" check "$w"); wpr_status=$?
    hw_check "one item is missed, and none that is there: $w (${wpr_out##*$'\n'})" \
        "exit $wpr_status: $wpr_out"  "exit 0: "
done
# What is known on one way to a place is not known on another. In each line the
# definition has items for the last word on the way that is not taken, or did the
# first time round, and none on the way that is.
wun() { wx "not known to be there: $1" "$2
depth 100 + ."  "stack underflow 100"; }
wun "after then"                 ': t if 5 then 1+ ; 0 t'
wun "after then, with an else"   ': t if 5 5 else then 1+ ; 0 t'
wun "after else"                 ': t if 5 5 else 1+ then ; 0 t'
wun "after a then that ends an else" ': t if else 5 then 1+ ; 1 t'
wun "after a then, operands of a comparison" ': t = if 5 5 then + ; 1 2 t'
wun "after begin, the second time"   ': t 5 begin 1+ drop 0 until ; t'
wun "after begin, with again"        ': t 5 begin negate drop again ; t'
wun "after repeat"               ': t begin while 5 repeat 1+ ; 0 t'
wun "in a do loop, the second time"  ': t 5 2 0 do 1+ drop loop ; t'
wun "in a ?do loop, the second time" ': t 5 2 0 ?do 1+ drop loop ; t'
wun "after a loop that does not run" ': t 0 0 ?do 5 loop 1+ ; t'
wun "after a loop"               ': t 5 1 0 do drop loop 1+ ; t'
wun "after a +loop"              ': t 5 1 0 do drop 1 +loop 1+ ; t'
wun "after leave"                ': t 9 0 do leave 5 loop 1+ ; t'
wun "after endcase"              ': t case 1 of 5 5 5 endof endcase 1+ ; 2 t'
wun "after of, which drops"      ': t case dup of 1+ endof endcase ; 1 t'
wun "after of, by a program"     ': o postpone of ; immediate : t case 1 o endof endcase ; t'
wun "after of that does not match" ': t case 1 of 5 5 5 endof 1+ drop 1+ endcase ; 2 t'
wun "of after an arm"            ': t case 1 of 5 5 5 endof of endof endcase ; 2 t'
wun "after endof"                ': t case 1 of 5 5 5 endof 1+ + endcase ; 2 t'
wun "after a call"               ': dr [ ] drop ; : t 5 dr 1+ ; t'
wun "after a call of a deferred word" "defer d ' drop is d : t 5 d 1+ ; t"
wun "after a does> word"         ': mk create 5 , does> 2drop ; mk x : t 5 x 1+ ; t'
wun "after a does> word that is called"  ': mk create 5 , does> [ ] 2drop ; mk x : t 5 x 1+ ; t'
wun "after recurse"              ': t 5 swap if drop 0 recurse 1+ then drop ; 1 t'
wun "after exit"                 ': t if 5 exit then 1+ ; 0 t'
wun "in the next definition"     ': t 5 5 ; : t2 1+ ; t2'
wun "in a :noname"               ': t 5 5 ; :noname 1+ ; execute'
wun "after does>"                ': mk create 5 5 2drop does> drop 1+ ; mk x x'
wun "after five drops"           ': t 5 6 7 8 9 drop drop drop drop drop 1+ ; t'
wun "after a sum"                'variable v : t v @ v @ + + ; t'
wx "not known to be there: after a word given up"  ': bad 5 5 nosuchword
: t 1+ ; t
depth 100 + .'  "? nosuchword stack underflow 100"
# A program may take the code pointer for a place to branch to, so where a word of
# its own has run nothing is known. The sizes say so: 7 bytes for 1+ on x86-64 and 8 on
# ARM64, or 4 on both. The first size is x86-64's, the second ARM64's.
wkn() { local want="$3"; [ $wk_arch = arm64 ] && want="$4"
    wx "is dup known to 1+: $1"  "$wz_pre
: m (code-here) drop ; immediate : e s\" 1+\" evaluate ; immediate
: p postpone dup postpone 1+ ; immediate : q postpone 1+ ; immediate : l 5 postpone literal ; immediate
: t $2 ; (code-here) ' t - empty - 100 + ."  "$((100 + want))"; }
wkn "side by side"                    'dup 1+'                      14 12
wkn "a comment between"               'dup ( so ) 1+'               14 12
wkn "a word of the program's"         'dup m 1+'                    17 16
wkn "[ and ]"                         'dup [ ] 1+'                  17 16
wkn "evaluated"                       'dup e'                       17 16
wkn "postponed"                       'dup q'                       17 16
wkn "both postponed"                  'p'                           17 16
wkn "a number compiled by a program"  'l 1+'                        20 16
wkn "no code by hand"                 'dup [ 0 0 (code,) ] 1+'      17 16
wkn "the end of a typed line"         'dup
1+'                                                                     17 16
wkn "after if"                        'dup if 1+ then'              16 12
wkn "after if, and then"              'dup if 1+ then 1+'           23 20
wkn "after a comparison and if"       '2dup < if + then'            20 24
wkn "after while"                     'begin dup while 1- repeat'   21 16
wkn "after until"                     'begin dup until 1-'          16 12
wkn "in a loop, with i"               '0 do i 1+ drop loop'         52 40
wkn "in a loop, with i written out"   '0 do i [ ] 1+ drop loop'     73 56
wkn_dir="$(mktemp -d)"
printf ': t dup\n( here )\n\n1+ ; (code-here) '"\\'"' t - empty - 100 + .\n' > "$wkn_dir/lines.fs"
wx "is dup known to 1+: the end of a line of a file"  "$wz_pre
include $wkn_dir/lines.fs"  "$([ $wk_arch = arm64 ] && echo 112 || echo 114)"
rm -rf "$wkn_dir"

# =========================================================================
section "Stack Items In Registers"
# =========================================================================
# The compiler knows where the items on top of the stack are, and has them in
# registers between two boundaries (docs/Compiler.md, "Items In Registers"). What a program
# sees of that is nothing, and the switch turned off changes nothing.

# --- random phrases, with optimizations and without ---
# tests/block_cases.py says what is in them. The seeds are fixed.
for w in 'results 1500' 'deep 300' 'moves 700' 'faults 800' 'loops 1000' 'loopfaults 1000'; do
    # shellcheck disable=SC2086
    st_src=$(python3 "$REPO_ROOT/tests/block_cases.py" source $w)
    # shellcheck disable=SC2086
    st_out=$(printf '%s\n' "$st_src" | BASICFORTH_PATH="$FORTH_LIB" timeout 120 $FORTH 2>&1 |
        python3 "$REPO_ROOT/tests/block_cases.py" check $w); st_status=$?
    hw_check "a block does what its words do: $w (${st_out##*$'\n'})"  "exit $st_status: $st_out"  "exit 0: "
done

# --- every item in another's place at the end ---
# The deepest first: n numbers, the chain, and what it leaves.
st_items='1 2 3 4 5 6 7 8'
stm() { wx "items change places: $1"  "variable w 9 w !
: t $1 ; $st_items t .s clearstack : u [ ] $1 [ ] ; $st_items u .s"  "<$2> $3 <$2> $3"; }
stm 'swap'                      8 '1 2 3 4 5 6 8 7'
stm 'rot'                       8 '1 2 3 4 5 7 8 6'
stm '-rot'                      8 '1 2 3 4 5 8 6 7'
stm 'rot rot rot'               8 '1 2 3 4 5 6 7 8'
stm 'tuck'                      9 '1 2 3 4 5 6 8 7 8'
stm 'tuck -rot'                 9 '1 2 3 4 5 6 8 8 7'
stm '2swap'                     8 '1 2 3 4 7 8 5 6'
stm '2swap swap 2swap swap'     8 '1 2 3 4 6 5 8 7'
stm '>r rot rot r> swap'        8 '1 2 3 4 7 5 8 6'
stm 'swap rot -rot 2swap tuck'  9 '1 2 3 4 8 7 6 5 6'
stm 'swap over 2swap'           9 '1 2 3 4 5 7 8 6 8'
stm 'nip nip swap'              6 '1 2 3 4 8 5'
stm '+ swap'                    7 '1 2 3 4 5 15 6'
stm '1+ swap 1- rot'            8 '1 2 3 4 5 9 6 6'
stm 'over + swap 2over'         10 '1 2 3 4 5 6 15 7 5 6'
stm '2dup 2dup 2dup 2dup 2swap rot'  16 '1 2 3 4 5 6 7 8 7 8 7 8 7 7 8 8'
stm 'w @ rot w @ -rot w @'      11 '1 2 3 4 5 6 8 9 9 7 9'

# --- in the middle of a block ---
stx() { wx "in the middle of a block: $1" "variable v 40 v !
$2"  "$3"; }
stx "a result that is tested, and stays"  ': t 2dup - dup if 1+ else 1- then ; 4 4 t . . . 5 4 t . . .'  "-1 4 4 2 4 5"
stx "a result that is tested, and wanted with something added, twice" \
    ': t 2dup + dup 1+ dup rot if 5 else 6 then ; 3 -3 t . . . . .'  "6 1 1 -3 3"
stx "answers of two items, with the queue full" \
    ': t 1 2 3 4 5 6 7 8 s>d s>d s>d s>d s>d s>d s>d s>d ; t . . . . . . . . . . . depth .'  "0 0 0 0 0 0 0 0 8 7 6 5"
# So many are off the stack that no pair of cells can be reached, and then no cell at all.
stx "80 drops"                ': many 0 do i loop ; : d8 2drop 2drop 2drop 2drop 2drop 2drop 2drop 2drop ;
: t d8 d8 d8 d8 d8 - ; 100 many t . . depth .'  "-1 17 17"
stx "80 drops, and rot"       ': many 0 do i loop ; : d8 2drop 2drop 2drop 2drop 2drop 2drop 2drop 2drop ;
: t d8 d8 d8 d8 d8 rot ; 100 many t . . . . depth .'  "17 19 18 16 16"
stx "640 drops"               ': many 0 do i loop ; : d8 2drop 2drop 2drop 2drop 2drop 2drop 2drop 2drop ;
: t d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 d8 - ;
700 many t . . depth .'  "-1 57 57"
stx "drops behind the last load, all known to be there" \
    ': many 0 do i loop ; : d8 2drop 2drop 2drop 2drop 2drop 2drop 2drop 2drop ;
: t 40 pick + v ! d8 d8 2drop 5 ; 50 many t . . . v @ . depth .'  "5 14 13 58 13"
stx "drops behind a branch on a copy, all known to be there" \
    ': t over 5 < if drop drop 7 then ; 1 2 3 t . . depth . 1 9 3 t . . . depth .'  "7 1 0 3 9 1 0"
stx "a comparison with what is under it from the stack"  ': t dup * = if 5 then ; 1 7 9 3 t . . 7 8 3 t . depth .'  "5 7 7 1"
stx "depth"                   ': t 5 v @ swap depth . . . ; t'  "2 5 40"
stx ".s"                      ': t 5 v @ over + swap .s 2drop ; t'  "<2> 45 5"
stx "a fault, with a store in front of it and one behind" \
    ': t 1 2 swap v @ 1+ v ! 0 @ v ! 9 v ! ; t
depth . v @ .'  "invalid memory address 0 41"
stx "a load that is dropped is still made"  ': t 1 0 @ drop ; t
depth .'  "invalid memory address 0"
stx "a load is made in front of the store behind it"  ': t v @ 5 v ! v @ ; t . .'  "5 40"
stx "a load that waits, from a register that others are in" \
    'variable a 8 allot 5 a ! 7 a cell+ ! : t dup cell+ dup rot @ ; a t . a - . a - .'  "5 8 8"
stx "throw and catch"         ': b 1 2 over 5 throw ; : t 7 v @ swap ['\''] b catch . . . depth . ; t'  "5 7 40 0"
stx "an underflow in a word with items waiting, and a store in front of it" \
    ': t 3 v ! swap - ; 1 t
depth . v @ .'  "stack underflow 0 3"
stx "a line with an error in it leaves nothing for the next"  ': bad 1 v @ swap nosuchword
: t 6 v @ ; t . . depth .'  "? nosuchword 40 6 0"
stx "exit"                    ': t v @ swap if 5 swap exit then 1+ ; 1 t . . 0 t .'  "40 5 41"
stx "leave"                   ': t 9 0 do i v @ i 3 = if leave then 2drop loop ; t . . depth .'  "40 3 0"
stx "recurse"                 ': t dup 2 < if drop 1 else dup 1- recurse swap 2 - recurse + then ; 20 t .'  "10946"
stx "locals"                  ': t {: a b :} a b over - swap b * ; 3 10 t . .'  "30 7"
stx "a child of does>"        ': mk create , does> @ swap - ; 5 mk x : t v @ swap x * ; 2 t .'  "120"

# --- with items on the return stack ---
# What >R takes stays where it is until R> puts it back. At a boundary it is pushed.
stx "r@ twice, and r>"        ': t >r r@ 1+ r@ 2* r> - ; 7 t . .'  "7 8"
stx "one that comes back when what was under it has changed"  ': t swap >r 5 swap [ ] r> ; 1 2 t . . . depth .'  "1 2 5 0"
stx "in one block, and back in another"  ': t >r 1+ dup 5 > if r> else r@ - r> swap then ; 5 9 t . . 1 9 t . . depth .'  "9 6 -7 9 0"
stx "an if between, and r@ in both arms"  ': t >r 0= if r@ 1+ else r@ 1- then r> + ; 0 5 t . 1 5 t .'  "11 9"
stx "a loop between, with i in it"  ': t >r 0 3 0 do i + loop r> - ; 10 t .'  "-7"
stx "a call between"          ': c [ ] 2* ; : t 3 >r v @ >r 4 c r> r> ; t . . .'  "3 40 8"
stx "in a loop, with i while it is held"  ': t 4 0 do i 10 * >r i 1+ r@ + i r> - . . loop ; t depth .'  "0 1 -9 12 -18 23 -27 34 0"
stx "an index with a scale and an offset"  ': t 3 0 do i cells 5 + >r i 1+ >r 1000 r> r> + + . i 3 + >r [ ] r> . loop ; t'  "1006 3 1015 4 1024 5"
stx "more than can be held"   ': t >r >r >r >r >r >r 9 r> r> r> r> r> r> ; 1 2 3 4 5 6 t .s'  "<7> 9 1 2 3 4 5 6"
# These need every register there is.
stx "four of them, and four on the stack"  'create tb 1 , 2 , 3 , 4 , 5 , 6 , 7 , 8 ,
: t tb @ >r tb 8 + @ >r tb 16 + @ >r tb 24 + @ >r tb 32 + @ tb 40 + @ tb 48 + @ tb 56 + @ r> r> r> r> ; t . . . . . . . . depth .'  "1 2 3 4 8 7 6 5 0"
stx "four of them, four on the stack, and two more"  'create tb 1 , 2 , 3 , 4 , 5 , 6 , 7 , 8 , 9 , 10 ,
: t tb @ >r tb 8 + @ >r tb 16 + @ >r tb 24 + @ >r tb 32 + @ tb 40 + @ tb 48 + @ tb 56 + @ tb 64 + 2@ r> r> r> r> ;
t . . . . . . . . . . depth .'  "1 2 3 4 9 10 8 7 6 5 0"
stx "four of them, and a 2@ from an address that is there twice"  'create tb 1 , 2 , 3 , 4 , 5 , 6 , 7 , 8 ,
: t over tb @ >r tb 8 + @ >r tb 16 + @ >r tb 24 + @ >r 2@ r> r> r> r> ; tb 48 + 100 t . . . . . . . tb - . depth .'  "1 2 3 4 7 8 100 48 0"
stx "a number of each width, and an address"  ': t 5000000000 >r -5 >r 3000000000 >r v >r [ ] r> @ . r> . r> . r> . ; t'  "40 3000000000 -5 5000000000"
# J adds up the two cells on top of the return stack, whatever they are. On ARM64 one that
# >R pushes takes two, and nothing is written to the second: there what J reads for two items
# is compared.
[ $wk_arch = x86 ] && stx "what j reads is as before"  ': a 7 >r [ ] 9 >r j r> drop r> drop ; : b 7 >r 9 >r j r> drop r> drop ;
: c 3 1 do 2 0 do i 100 + >r j r> drop 9223372036854775807 + . loop loop ; a . b . c'  "16 16 97 98 98 99"
[ $wk_arch = arm64 ] && stx "what j reads is what >r took last"  ': t 0 2 0 do i 5 + >r i 100 * >r j r> r> 2drop swap - loop ; t .'  "100"
stx "the pair of a loop is above it"  ': t 7 >r 3 0 do i 1 = if unloop r> exit then loop 9 ; t . depth .'  "7 0"
stx "leave past it"           ': t >r 9 0 do i 3 = if leave then loop r@ r> + ; 4 t .'  "8"
# A return to what is on the return stack: the xt that the caller gave. On ARM64 a definition
# takes two cells off for its return, the second the address, and >R writes only the first. So
# this is for x86-64.
if [ $wk_arch = x86 ]; then
stx "exit behind >r"          ': x1 65 emit ; : t >r exit ; : u t 66 emit ; '\'' x1 u'  "AB"
stx "the end behind >r"       ': x1 65 emit ; : t 5 swap >r ; : u t . ; '\'' x1 u'  "A5"
stx "exit behind >r of a number"  ': x1 65 emit ; : t [ '\'' x1 ] literal >r 1 if exit then ; : u t 66 emit ; u'  "AB"
fi
stx "r> of what the caller has put there"  ': t 3 >r r> drop r> drop ; : u t 66 emit ; : w u 67 emit ; w'  "C"
stx "throw and catch"         ': b 1 2 >r >r 5 throw r> r> ; : t 7 >r 8 ['\''] b catch . . r> . ; t depth .'  "5 8 7 0"
stx "catch in between, twice" ': b >r r@ 3 > if r> throw then r> ; : t 3 >r r@ ['\''] b catch . . 4 ['\''] b catch . drop r> . ; t depth .'  "0 3 4 3 0"
stx "a fault"                 ': t 1 2 >r >r 0 @ r> r> ; t
depth . : u 9 >r r> ; u . : w 3 >r u r> ; w . .'  "invalid memory address 0 9 3 9"
stx "a store in front of a fault"  ': t v >r 5 r@ ! 0 @ r> ! ; t
v @ .'  "invalid memory address 5"
stx "a stack underflow"       ': t >r >r 6 v ! + r> r> ; 1 2 3 t
depth . v @ . : u 9 >r r> ; u .'  "stack underflow 0 6 9"
stx "too few for >r itself"   ': t 6 v ! drop >r 7 v ! r> ; 1 t
depth . v @ .'  "stack underflow 0 6"
stx "a drop behind >r is of the next one"  ': t >r drop r@ xor r> ; 12 99 5 t . .'  "5 9"
stx "a line with an error in it leaves nothing for the next"  ': bad 1 >r 2 >r nosuchword
: t 6 ; t . depth .'  "? nosuchword 6 0"
stx "a word given up behind >r, and r> in the next"  ': bad 1 >r nosuchword
: t 5 >r r> [ ] ; t . : r r> ; : u r drop 66 emit ; : w u 67 emit ; w'  "? nosuchword 5 C"
stx "a program that looks at the code pointer"  ': t >r [ (code-here) ] [ (code-here) = 100 + . ] r> ; 5 t .'  "99 5"
stx "with the switch turned in between"  ': t >r [ 0 (optimize) ! ] r@ r> [ true (optimize) ! ] + ; 4 t .'  "8"
stx "locals"                  ': t {: a :} a >r a 1+ r> * ; 6 t .'  "42"

# --- pick, and the bounds of a loop ---
stx "pick of each depth, behind words that move them"  ': t swap 0 pick 2 pick 4 pick + + ; 1 2 3 4 t . . . . . depth .'  "9 3 4 2 1 0"
stx "pick past what is there" ': t 3 v ! 5 2 pick 4 v ! ; 1 t
depth . v @ .'  "stack underflow 0 3"
# As deep as an instruction can say, with more than that above it when it is written out. It is
# past the end of the stack, where what is there is the same for both.
stx "pick of the deepest"     ': many 0 do i loop ; : sum + + + + + + + ;
(optimize) @ 0 (optimize) ! : a 4095 pick 5 6 7 8 9 10 11 sum ; : b drop drop 3900 pick 5 6 7 8 9 10 11 sum ;
(optimize) ! : c 4095 pick 5 6 7 8 9 10 11 sum ; : d drop drop 3900 pick 5 6 7 8 9 10 11 sum ;
variable s 900 many a s ! c s @ = . b s ! 5 5 d s @ = . depth .'  "-1 -1 898"
stx "...with two items taken off in front of it"  ': many 0 do i loop ;
(optimize) @ 0 (optimize) ! : a drop drop 4095 pick ; (optimize) ! : b drop drop 4095 pick ;
variable s 900 many a s ! 5 5 b s @ = . depth .'  "-1 898"
stx "a flag that is on the stack as well"  ': t over rot if . . else 10 + . . then ; 0 5 t 3 1 t depth .'  "10 5 3 1 0"
stx "pick behind a load, and both of them bad"  ': t 0 @ 3 pick ; 1 t'  "invalid memory address"
stx "pick of an item that is worked out"  ': t + dup 1+ 1 pick over 2 pick * ; 3 4 t . . . . depth .'  "64 7 8 7 0"
stx "a loop from numbers, items and cells"  ': a 3 0 do i . loop ; : b 0 do i . loop ; : c do i . loop ; : d swap do i . loop ;
: e v @ dup 2 + swap do i . loop ; : f 1+ swap 1- do i . loop ; a 2 b 5 3 c 3 5 d e 7 8 f depth .'  "0 1 2 0 1 3 4 3 4 40 41 6 7 8 0"
stx "...that leave others under them"  ': a 9 -rot do i loop ; : b over + swap ?do i . loop ; : c 6 swap 0 do i + loop ; 2 0 a . . . 5 3 b 4 c . depth .'  "1 0 9 5 6 7 12 0"
stx "a loop that does not run"  ': a dup do 1 . loop ; : b 5 5 do 1 . loop ; : c 2dup do 1 . loop - ; 3 a b 4 4 c . depth .'  "0 0"
stx "a loop from an index"    ': t 3 0 do 3 i do i . loop i 1+ i do 9 . loop loop ; t'  "0 1 2 9 1 2 9 2 9"
stx "a loop with items on the return stack"  ': t >r 3 0 do r> drop 65 emit unloop exit loop ; : u 7 >r 3 0 do i . loop r> . ; u'  "0 1 2 7"
stx "a comparison for a bound"  ': t 5 < do i . loop ; 1 7 t 1 3 t depth .'  "0 -1 0 0"
wun "in front of do"             ': t do loop ; 1 t'
wun "in front of do, one of them a number"  ': t 0 do loop ; t'
wun "in front of do, with others in between"  ': t swap 5 -rot do loop ; 1 t'
stx "a shift by what is on the stack"  ': a lshift ; : b swap rshift ; : c 1 swap lshift ; : d 64 swap rshift 65 lshift ; 3 2 a . 1 6 b . 5 c . 1 d . 1 66 a . -1 63 swap b .'  "12 3 32 64 4 1"

# --- the end of a line of a file ---
# It ends nothing: what waits is still there for the next line. At the prompt it does.
st_dir="$(mktemp -d)"
cat > "$st_dir/lines.fs" <<'EOT'
variable v
: t ( n -- ) >r 5
  dup 1+    \ a comment

  r@ <
  if r> else
     r> negate then
  + ; 9 t . 2 t . ." -"
: u >r
    [ here drop ]
    r> 1+ ; 4 u . v
: w 1
   v ! 0 @ 2 v ! ;
EOT
printf ': open 5 >r 6\n  dup +\n' > "$st_dir/open.fs"
printf ': bad 5 >r\n  6 dup nosuchword\n ;\n' > "$st_dir/bad.fs"
printf ': t over\n( here )\n\n+ ; (code-here) '"\\'"' t - : u over + ; (code-here) '"\\'"' u - = .\n' > "$st_dir/same.fs"
stx "what waits at the end of a line of a file"  "include $st_dir/lines.fs
drop w
v @ ."  "14 3 -5 invalid memory address 1"
wx "...is compiled as if it were one line"  "true (optimize) !
include $st_dir/same.fs"  "-1"
wx "...and is written out behind the last line of a text"  "variable a
: m s\" dup 1+\" (evaluate-lines) (code-here) a ! ; immediate
: t m [ (code-here) a @ = . ] + ; 5 t ."  "-1 11"
wx "...and is gone when the file ends in a definition, or in an error"  "include $st_dir/bad.fs
: t 8 ; t . depth .
include $st_dir/open.fs
: t2 7 ; t2 . depth ."  "$st_dir/bad.fs:2: ? nosuchword 8 0 $st_dir/open.fs: definition not closed: open (missing ;) 7 0"
rm -rf "$st_dir"

# A worker and this thread in the same code at once: what waits is in registers of their own.
st_thr=$(printf '%s\n' 'require threads.fs
variable go1  variable v  variable a  variable b
: step ( n -- n )  dup 3 and over swap - swap >r 1+ r@ xor dup 7 and >r [ ] 1 pick drop r> r> + - 1+ ;
: runs ( addr -- )  0 100000 0 do i + step dup v @ + drop loop swap ! ;
: work  1 go1 ! a runs ;
: t  ['\''] work thread drop begin go1 @ until b runs join 2drop  a @ b @ = . a @ 0<> . ;
t' | BASICFORTH_PATH="$FORTH_LIB" timeout 60 $FORTH 2>&1 | sed '/^> /d')
hw_check "a worker and this thread run the same block"  "$st_thr"  "-1 -1"

# --- what gets compiled ---
# `over +` is a probe and an ADD with a cell, and so on. ARM64 loads the cell first.
wcode 'over +'                    "498b4708 4d0337"  "f940067f f9400261 8b010294"
wcode 'swap -'                    "498b4708 4d2b37 4983c708"  "f940067f f8408661 cb010294"
wcode 'dup *'                     "498b07 4d0faff6"  "f940027f 9b147e94"
wcode 'over over < if swap then'  "498b4708 4d3937 0f8d09000000 498b17 4d8937 4c8bf2" \
    "f940067f f9400261 eb14003f 5400008a f940026c f9000274 aa0c03f4"
# X19 goes along with the last instruction that has to do with a cell, if that can be.
wcode 'swap drop'                 "498b4708 4983c708"  "f8408e7f"
wcode 'dup drop'                  "498b07"  "f940027f"
wcode 'drop 1'                    "4d8b37 41be01000000"  "f9400274 d2800034"
wcode 'drop drop'                 "4d8b37 4d8b7708 4983c710"  "f9400274 a8c1527f"
wcode 'drop drop drop'            "4d8b37 4d8b7708 4d8b7710 4983c718"  "f9400274 f9400674 f9400a74 91006273"
wcode 'rot + swap'                "498b4710 4d037708 4d897708 4d8b37 4983c708" \
    "f9400a7f f9400661 8b010294 f9000674 f8408674"
# ADD and MOV: a sum that two items share is worked out once.
wcode '1+ dup'                    "498b07 4983ef08 4983c601 4d8937"  "f940027f 91000694 f81f8e74"
# Each a compare with the operand where it is: a cell with a register, and a number.
wcode '1 = if then'               "4983fe01 4d8b37 4d8d7f08 0f8500000000"  "f100069f f8408674 54000021"
wcode 'swap 5 < if then'          "498b4708 49833f05 4d8d7f08 0f8d00000000"  "f940067f f8408661 f100143f 5400002a"
# On ARM64 a branch tests a register itself, if that is not written over in front of it.
wcode 'dup 0= if 1+ then'         "498b07 4d85f6 0f8504000000 4983c601"  "f940027f b5000054 91000694"
wcode '2dup - if drop then'       "498b4708 498b37 492bf6 4885f6 0f8407000000 4d8b37 4983c708" \
    "f940067f f9400261 cb140022 b4000042 f8408674"
wcode '2dup * dup if 1+ then'     "498b4708 498b37 490faff6 4885f6 4d8d7ff8 4d8937 4c8bf6 0f8404000000 4983c601" \
    "f940067f f9400261 9b147c22 f81f8e74 aa0203f4 b4000042 91000694"
# There are too few registers free for the last one. Everything is written out in front of it.
wcode 'tuck * 2dup + 2dup + 2dup + 2dup + 2dup + over @ 1+' \
    "498b4708 498b37 490faff6 498bfe 4803fe 4c8bc6 4c03c7 4c8bcf 4d03c8 4d8bd0 4d03d1 4983ef20 4d897720 49897718
     49897f10 4d894708 4d890f 4d8bf2 498b37 4903f6 498b3e 4983ef10 4d897708 498937 4c8d7701" \
    "f940067f f9400261 9b147c21 8b010282 8b020023 8b030044 8b040065 a9bd1664 a9010e64 a9020662 f9001a74 aa0503f4
     f9400261 8b140034 f9400661 f9400022 f9000274 91000454"
# Two cells beside each other are loaded or stored by one instruction there.
wcode '2dup'                      "498b4708 4983ef10 4d897708 498b4710 498907"  "f940067f f9400269 a9bf5269"
wcode '2dup 5'                    "498b4708 4983ef18 4d897710 498b4718 49894708 4d8937 41be05000000" \
    "f940067f f81e8e74 f9400e69 a900d269 d28000b4"
# Nothing is pushed in front of a compare that only looks, and the two ways out of FIB are
# one MOV and one SUB.
wcode 'dup 2 < if drop 1 else dup 1- recurse swap 2 - recurse + then' \
    "498b07 4983fe02 0f8d0b000000 41be01000000 e931000000
     498b07 4983ef08 4d8937 4983ee01 e8d5ffffff
     498b4708 498b37 4d8937 4c8d76fe e8c2ffffff 498b4708 4d0337 4983c708" \
    "f940027f f1000a9f 5400006a d2800034 1400000d
     f940027f f81f8e74 d1000694 97fffff7
     f940067f f9400261 f9000274 d1000834 97fffff2 f940067f f8408661 8b140034"
# The return stack: nothing is pushed if the item comes back in the same block. The first is
# the inner loop of a matrix multiplication without its loop, and has 11 instructions.
wcode '>r over @ over @ * r> + >r swap cell+ swap 800 + r>' \
    "498b37 498b4710 498b7f08 4c8b07 4c8b0e 4d0fafc1 4d03f0 488d4708 49894708 488d8620030000 498907" \
    "f9400261 f9400a7f f9400662 f9400043 f9400024 9b047c63 8b140074 910c8029 f9000269 91002049 f9000669"
wcode '>r' \
    "4156 4d8b37 4983c708" \
    "f81f0ff4 f8408674"
wcode '>r exit' \
    "4156 4d8b37 4983c708 c3" \
    "f81f0ff4 f8408674 a8c17bfd d65f03c0"
wcode 'swap >r + r@ [ ] r>' \
    "498b4708 498b4710 4d037708 41ff37 4d897708 4d8b37 4983c708 4983ef08 4d8937 415e" \
    "f940067f f9400a7f f9400661 8b140034 f9400269 f81f0fe9 f9000674 f8408674 f81f8e74 f84107f4"
# PICK takes the item from where it is, and a shift or a MIN has it for an operand.
wcode '3 pick +' \
    "498b4718 4d037710" \
    "f9400e7f f9400a61 8b010294"
wcode 'over pick' \
    "498b4708 4983ef08 4d8937 4d8b7708 4b8b44f708 4f8b34f7" \
    "f940067f f81f8e74 f9400674 91000689 f8697a7f f8747a74"
wcode 'swap negate' \
    "498b4708 498b37 48f7de 4d8937 4c8bf6" \
    "f940067f f9400261 f9000274 cb0103f4"
wcode 'abs' \
    "498b07 498bc6 48f7d8 4c0f49f0" \
    "f940027f f100029f da94a694"
wcode '2dup min max' \
    "498b4708 498b37 493bf6 490f4ff6 4c3bf6 4c0f4cf6" \
    "f940067f f9400261 eb14003f 9a94d022 eb02029f 9a82a294"
wcode 'lshift' \
    "498b4708 498bce 4d8b37 49d3e6 4983c708" \
    "f940067f f8408661 9ad42034"
# The two bounds of a loop: a register that is only theirs, or a number that is never pushed.
wcode '0 do loop' \
    "498bf6 4d8b37 4983c708 b800000000 483bf0 0f841c000000 55 53 488bee 480fbafd3f 488bd8 4829eb 4883c301
     0f81f6ffffff 5b 5d" \
    "aa1403e1 f8408674 eb0103ff 540000e0 a9bf73fb d241003c cb1c03fb b100077b 54ffffe7 a8c173fb"
wcode '2dup do loop' \
    "498b4708 498b37 498bfe 483bf7 0f841c000000 55 53 488bee 480fbafd3f 488bdf 4829eb 4883c301 0f81f6ffffff 5b 5d" \
    "f940067f f9400261 aa1403e2 eb01005f 540000e0 a9bf73fb d241003c cb1c005b b100077b 54ffffe7 a8c173fb"
# In the loop the registers of the two are free again.
wcode '2dup do over + swap 1+ swap loop' \
    "498b4708 498b37 498bfe 483bf7 0f8429000000 55 53 488bee 480fbafd3f 488bdf 4829eb
     498b37 4c03f6 4883c601 4883c301 0f81efffffff 498937 5b 5d" \
    "f940067f f9400261 aa1403e2 eb01005f 54000160 a9bf73fb d241003c cb1c005b
     f9400261 8b010294 91000421 b100077b 54ffffa7 f9000261 a8c173fb"
# The inner loop of a bubble sort: six instructions round it, and ten if it swaps. ARM64
# adds the index up for each pair, and that makes six and ten too.
wcode 'do i 2@ > if i 2@ swap i 2! then 8 +loop' \
    "4c89f0 498b17 4d8b7708 4983c710 4839c2 0f8440000000 55 53 4889d5 480fbafd3f 4889c3 4829eb
     488b742b08 488b3c2b 483bf7 0f8e12000000
     488b742b08 488b3c2b 4889342b 48897c2b08
     4883c308 0f81d2ffffff 5b 5d" \
    "aa1403e9 a8c1526a eb0a013f 540001e0 a9bf73fb d241015c cb1c013b
     8b1c036b a9400961 eb01005f 540000ad
     8b1c036b a9400961 8b1c036b a9000562
     b100237b 54fffee7 a8c173fb"
# Two squares that are added and compared: the first is worked out in the top's register.
wcode '$4000000000000 + 14 rshift $1000000000 - swap dup * + 65536 >' \
    "498b07 48b80000000000000400 4c03f0 49c1ee0e 48b80000000010000000 4c2bf0
     498b4708 498b37 480faff6 4c03f6 4981fe00000100 410f9fc6 450fb6f6 49f7de 4983c708" \
    "f940027f d2e0008a 8b0a0294 d34efe94 d2c0020a cb0a0294
     f940067f f8408661 9b017c21 8b010294 f140429f da9fd3f4"
# =========================================================================
section "Items Carried Round a Loop"
# =========================================================================
# A counted loop whose body is one block has its items in registers from one round to the
# next (docs/Compiler.md, "Items Carried Round a Loop"). What a program gives is the same.
wca() { wx "carried: $1" "variable v variable w 9 w ! 5 value u : called 1 drop ; : m ; immediate
create a 11 , 22 , 33 , 44 , 55 ,
$2"  "$3"; }
wca "one below the top"              ': t 5 0 do swap 1+ swap loop ; 10 20 t . .'                "20 15"
wca "two that change places"         ': t 5 0 do swap loop ; : u 4 0 do swap loop ; 1 2 t . . 1 2 u . .'  "1 2 2 1"
wca "three in a circle"              ': t 0 do rot loop ; 1 2 3 1 t . . . 1 2 3 2 t . . . 1 2 3 3 t . . .'  "1 3 2 2 1 3 3 2 1"
wca "two circles, and one that stays" ': t 3 0 do 2swap swap 2swap swap loop ; 9 1 2 3 4 t .s'  "<5> 9 2 1 4 3"
wca "four, two and two"              ': t 3 0 do 2swap swap 2swap swap loop ; 1 2 3 4 t .s'      "<4> 2 1 4 3"
wca "four, by twos"                  ': t 3 0 do 2swap loop ; 1 2 3 4 t .s'                       "<4> 3 4 1 2"
wca "a circle with a sum on the way" ': t 3 0 do 1+ rot 10 + loop ; 100 200 300 t .s'             "<3> 111 211 311"
wca "one item in two places"         ': t 3 0 do nip dup 1+ loop ; 1 2 t . .'                    "5 4"
wca "fibonacci"                      ': t 0 1 rot 0 do over + swap loop drop ; 10 t . 50 t .'     "55 12586269025"
wca "the index in a cell"            ': t 5 0 do nip i swap loop ; 7 8 t . .'                     "8 4"
wca "the index on top"               ': t 5 0 do drop i cells 3 + loop ; 7 8 t . .'               "35 7"
wca "an index too wide for an offset" ': t 3 0 do 2drop i 5000000000 + i 7000000000 + loop ; 7 8 t . .'  "7000000002 5000000002"
wca "numbers in both"                ': t 3 0 do 2drop 5000000000 -7 loop ; 7 8 t . .'            "-7 5000000000"
wca "an address in a cell"           ': t 3 0 do nip a cell+ swap loop ; 7 8 t . @ .'             "8 22"
wca "a flag in a cell"               ': t 3 0 do nip i 2 = swap loop ; 7 8 t . . : u 2 0 do 1+ dup 9 = loop ; 7 u . . .'  "8 -1 0 1 8"
wca "a comparison left at the end"   ': t 2 0 do drop i 1 < loop ; 7 t . : u 2 0 do drop i 1 = loop ; 7 u .'  "0 -1"
wca "a load left at the end"         ': t 5 0 do drop a i cells + @ loop ; 7 t . : u 5 0 do nip a i cells + @ swap loop ; 7 8 u . .'  "55 8 55"
wca "addresses that go up"           ': t 0 5 0 do >r over @ over @ * r> + >r swap cell+ swap cell+ r> loop nip nip ; a a t .'  "6655"
wca "a list that is followed"        'create c 3 , create b c , create d b , : t 3 0 do @ loop ; d t . : u 2 0 do swap @ swap loop ; d 1 u . @ .'  "3 1 3"
wca "deep, by pick"                  ': t 3 0 do 4 pick + loop ; 1 2 3 4 5 t .s'                  "<5> 1 2 3 4 8"
wca "a deep one read and changed"    ': t 3 0 do 3 pick + 2swap 1+ 2swap loop ; 1 2 3 4 t .s'     "<4> 1 5 3 7"
wca "more than there are registers"  ': t 2 0 do 1+ 2swap 1+ 2swap 5 pick + 6 pick + swap 7 pick + swap loop ; 1 2 3 4 5 6 7 8 t .s'  "<8> 1 2 3 4 5 8 9 20"
wca "a register too few the second time"  ': t 5 0 do 2drop >r 1+ 2drop r> 1+ w @ dup 1+ dup 1+ 5 loop ; 11 12 13 14 15 16 17 18 t .s'  "<8> 11 12 13 11 9 10 11 5"
wca "a pair on the return stack"     ': t 3 0 do >r 1+ r@ + r> 1+ loop ; 1 2 t . .'               "5 13"
wca "to a value, and from it"        ': t 3 0 do u + to u 1 loop drop ; 1 2 3 t . u .'            "2 10"
wca "short words in the body"        ': sq dup * ; : add + ; : t 0 4 0 do i sq add loop ; t .'    "14"
wca "over lines"                     ': t 0 4 0 do
i +
loop ; t .'                                                                                        "6"
wca "in a loop with a branch"        ': t 0 3 0 do 0 4 0 do i + loop i 1 = if drop 100 then + loop ; t .'  "112"
wca "a loop in a loop"               ': t 0 0 3 0 do 4 0 do swap 1+ swap i + loop loop ; t . .'   "18 12"
wca "last before ;"                  ': t 3 0 do swap 1+ swap loop ; : u t t ; 1 2 u . .'         "2 7"
wca "with locals"                    ': t {: x y :} x y 3 0 do swap 1+ swap loop x + 2 0 do y + loop ; 1 2 t . .'  "7 4"
wca "with recurse"                   ': t dup if 1- 3 0 do swap 1+ swap loop recurse then ; 0 4 t . .'  "0 12"
wca "with recurse in the body"       ': t dup if 2 0 do 1- swap 1+ swap dup 0> if recurse then loop then ; 0 3 t . .'  "-3 6"
wca "with leave"                     ': t 9 0 do swap 1+ swap i 3 = if leave then loop ; 1 2 t . .'  "2 5"
wca "with unloop and exit"           ': t 9 0 do swap 1+ swap i 3 = if unloop exit then loop ; 1 2 t . .'  "2 5"
wca "with j"                         ': t 0 3 0 do 2 0 do j + loop loop ; t .'                    "6"
wca "a deeper stack each round"      ': t 3 0 do dup 1+ loop ; 1 t .s'                            "<4> 1 2 3 4"
wca "fewer items each round"         ': t 3 0 do + loop ; 1 2 3 4 t .s'                           "<1> 10"
wca "after a does>"                  ': mk create , does> @ 3 0 do swap 1+ swap loop ; 7 mk x 1 x . .'  "7 4"
wca "written by a macro"             ': rounds postpone do postpone 1+ postpone loop ; immediate : t 3 0 rounds ; 1 t .'  "4"
wca "a loop that a macro ends"       ': over-again postpone loop ; immediate : t 3 0 do swap 1+ swap over-again ; 1 2 t . .'  "2 4"

# --- what else can come first in the body ---
wca "a call first"                   ': c v @ 1+ v ! [ ] ; : t 3 0 do c swap 1+ swap loop ; 1 2 t . . v @ .'  "2 4 3"
wca "a branch first"                 ': t 3 0 do dup 3 > if 1- then swap 1+ swap loop ; 1 5 t . .'  "3 4"
wca "a begin first"                  ': t 3 0 do begin 1+ dup 3 and 0= until swap 1+ swap loop ; 1 5 t . .'  "16 4"
wca "a loop first"                   ': t 3 0 do 2 0 do 1+ loop swap 1+ swap loop ; 1 5 t . .'    "11 4"
wca "j first"                        ': t 0 0 3 0 do 2 0 do j + swap 1+ swap loop loop ; t . .'   "6 6"
wca "a local first"                  ': t {: x :} 0 0 3 0 do x + swap 1+ swap loop ; 5 t . .'     "15 3"
wca "a copied primitive that adds items first"  ': t 3 0 do 2r@ i 1+ +loop ; t depth .'  "4"
wca "a copied primitive first"       ': t 3 0 do 2>r 2r> swap 1+ swap loop ; 1 5 t . .'           "5 4"

# --- the step ---
# `note` keeps the index, with no call in the body.
wcs() { wx "carried: $1" "create log 512 allot variable p log p ! : .log p @ log ?do i @ . cell +loop log p ! ; : note p @ ! cell p +! ;
create a 11 , 22 , variable w 9 w !
$2"  "$3"; }
wcs "the step is the top"            ': t 2 9 0 do i note dup +loop . ; t .log'                   "2 0 2 4 6 8"
wcs "the step is under the top"      ': t 3 7 9 0 do i note over +loop . . ; t .log'              "7 3 0 3 6"
wcs "the step is deep"               ': t 4 1 2 3 9 0 do i note 3 pick +loop . . . . ; t .log'    "3 2 1 4 0 4 8"
wcs "a step that changes"            ': t 1 100 0 do i note dup 2* swap +loop . ; t .log'         "128 0 1 3 7 15 31 63"
wcs "a step that changes, below the top" ': t 1 7 100 0 do i note over 2* rot +loop . . ; t .log' "112 16 0 1 8 10 24 28 56 64"
wcs "a step that changes its sign"   ': t 5 5 8 do i note 2 - dup +loop . ; t .log'               "-5 8 11 12 11 8"
wcs "a step that changes places"     ': t 1 3 9 0 do i note swap over +loop . . ; t .log'         "1 3 0 3 4 7 8"
wcs "a step that is what was the top" ': t 1 2 20 0 do i note dup 1+ swap +loop . . ; t .log'     "7 1 0 2 5 9 14"
wcs "a step down"                    ': t -3 0 9 do i note dup +loop . ; t .log'                  "-3 9 6 3 0"
wcs "a step worked out"              ': t 9 0 do i note i 1+ +loop 20 0 do i note i 2* 3 + +loop ; t .log'  "0 1 3 7 0 3 12"
wcs "a step from memory"             ': t 1 5 20 0 do i note swap 1+ swap w @ +loop . . ; t .log' "5 4 0 9 18"
wcs "a step with something added"    ': t 1 9 0 do i note dup 2 + +loop . ; t .log'               "1 0 3 6"
wcs "a step that is an address"      ': t 1 a a do 1+ a +loop ; : u 1 a cell+ a do 1+ a +loop ; t . u .'  "1 2"
wcs "a flag for a step"              ': t -5 0 do i note i 9 < +loop ; t .log'                    "0 -1 -2 -3 -4 -5"
wcs "a step that comes off"          ': t 4 7 2 3 9 0 do i note +loop . ; t .log'                 "4 0 3 5"
wcs "a known step, down"             ': t 1 2 0 9 do i note swap 1+ swap -3 +loop . . ; t .log'   "2 5 9 6 3 0"
wcs "a wide step"                    ': t 1 2 15000000000 0 do swap 1+ swap 5000000000 +loop . . ; t'  "2 4"
wcs "the ends of the numbers"        ': t do swap 1+ swap dup +loop ; 0 4 $7FFFFFFFFFFFFFFF dup 6 - t . . 0 -4 $8000000000000000 dup 6 + t . .'  "4 2 -4 2"
wcs "?do with equal bounds"          ': t ?do swap 1+ swap dup +loop ; 1 2 5 5 t . . : u do swap 1+ swap loop ; 1 2 5 5 u . .'  "2 1 2 1"

# --- what is missing or bad is found where it was, behind the same stores ---
# A load is in front of the loop only if the items are known to be there, or are found missing
# before the body does anything else that shows.
wcf() { wx "carried, a fault: $1" "variable v variable w create a 64 allot : show depth . v @ . w @ . a c@ . ;
$2
show"  "$3"; }
wcf "the store comes first"          ': t a 3 + a do 7 i c! dup +loop ; t'                        "stack underflow 0 0 0 7"
wcf "the store comes first, one below the top"  ': t 3 0 do 7 v ! swap 1+ swap loop ; 1 t'        "stack underflow 0 7 0 0"
wcf "the store comes first, and there is nothing"  ': t 3 0 do 7 v ! swap 1+ swap loop ; t'     "stack underflow 0 7 0 0"
wcf "the store comes last"           ': t 3 0 do swap 1+ swap 7 v ! loop ; 1 t'                   "stack underflow 0 0 0 0"
wcf "one probe before the store and one after"  ': t 3 0 do swap 1+ swap 7 v ! rot 1+ -rot loop ; 1 2 t'  "stack underflow 0 7 0 0"
wcf "pick, behind a store"           ': t 3 0 do 7 v ! 2 pick + loop ; 1 2 t'                     "stack underflow 0 7 0 0"
wcf "drop, behind a store"           ': t 3 0 do 7 v ! drop 5 loop ; t'                           "stack underflow 0 7 0 0"
wcf "2drop, behind a store"          ': t 3 0 do 7 v ! 2drop 5 6 loop ; 1 t'                      "stack underflow 0 7 0 0"
wcf ">r, behind a store"             ': t 3 0 do 7 v ! >r 1+ r> loop ; 1 t'                       "stack underflow 0 7 0 0"
wcf "a bad address comes first"      ': t 3 0 do 0 @ drop swap 1+ swap loop ; 1 t'                "invalid memory address 0 0 0 0"
wcf "a bad address comes last"       ': t 3 0 do swap 1+ swap 0 @ drop loop ; 1 t'                "stack underflow 0 0 0 0"
wcf "a load of a variable comes first" ': t 3 0 do v @ drop swap 1+ swap loop ; 1 t'              "stack underflow 0 0 0 0"
wcf "a bad store in a later round"   ': t 3 0 do swap 1+ swap 1 v +! i 2 = 0= a and c@ drop loop ; 5 6 t'  "invalid memory address 0 3 0 0"
wcf "no round at all"                ': t 3 3 do swap 1+ swap dup +loop ; t : u ?do rot 1+ -rot loop ; 4 4 u'  "0 0 0 0"
wcf "just enough"                    ': t 3 0 do 7 v ! swap 1+ swap loop ; 1 2 t . w !'           "2 0 7 4 0"
wcf "in a comparison"                ': t 3 0 do 7 v ! < 1 swap loop ; 1 t'                       "stack underflow 0 7 0 0"

# --- how long a round is ---
# In bytes on x86-64, without the jno. In instructions on ARM64, with the b.vc.
wcr_round=': round (code-here) 6 - swap ?do i w@ $810F = if i 2 + l@ $FFFFFFFF xor 1+ 6 - . then loop ;'
[ $wk_arch = arm64 ] && wcr_round=': round (code-here) swap ?do i l@ dup $FF00001F and $54000007 =
if 5 rshift $7FFFF and $80000 swap - 1+ . else drop then 4 +loop ;'
wcr() {  # <body> <x86-64 bytes> <ARM64 instructions>
    local want="$2"; [ $wk_arch = arm64 ] && want="$3"
    wx "carried, a round of: $1" "true (optimize) ! variable v variable w 5 value u : foo [ ] ; : m ; immediate : md postpone do ; immediate
$wcr_round
: t $1 ; ' t round"  "$want"; }
# The inner loop of the sieve, with the probe and without, and the one of a matrix product.
wcode '0 do 0 i c! dup +loop' \
    "498bf6 4d8b37 4983c708 b800000000 483bf0 0f8422000000 55 53 488bee 480fbafd3f 488bd8 4829eb
     c6042b00 498b07 4903de 0f81f0ffffff 5b 5d" \
    "aa1403e1 f8408674 eb0103ff 54000120 a9bf73fb d241003c cb1c03fb
     383c6b7f f940027f ab14037b 54ffffa7 a8c173fb"
wcode '2dup do 0 i c! dup +loop' \
    "498b4708 498b37 498bfe 483bf7 0f841f000000 55 53 488bee 480fbafd3f 488bdf 4829eb
     c6042b00 4903de 0f81f3ffffff 5b 5d" \
    "f940067f f9400261 aa1403e2 eb01005f 54000100 a9bf73fb d241003c cb1c005b
     383c6b7f ab14037b 54ffffc7 a8c173fb"
wcode '3 0 do >r over @ over @ * r> + >r swap cell+ swap 800 + r> loop' \
    "ba03000000 b800000000 483bd0 0f8446000000 55 53 488bea 480fbafd3f 488bd8 4829eb
     498b4710 498b7708 498b3f
     4c8b06 4c8b0f 4d0fafc1 4d03f0 4883c608 4881c720030000 4883c301 0f81deffffff
     49897708 49893f 5b 5d" \
    "d280006b eb0b03ff 54000200 a9bf73fb d241017c cb1c03fb f9400a7f a9400662
     f9400023 f9400044 9b047c63 8b140074 91002021 910c8042 b100077b 54ffff27
     a9000662 a8c173fb"
# A circle, by way of RDX or X12.
wcode '2dup do swap loop' \
    "498b4708 498b37 498bfe 483bf7 0f842b000000 55 53 488bee 480fbafd3f 488bdf 4829eb
     498b37 488bd6 498bf6 4c8bf2 4883c301 0f81edffffff 498937 5b 5d" \
    "f940067f f9400261 aa1403e2 eb01005f 54000180 a9bf73fb d241003c cb1c005b
     f9400261 aa0103ec aa1403e1 aa0c03f4 b100077b 54ffff87 f9000261 a8c173fb"
wcr '0 do + loop'                                       15      5      # not as many at the end
wcr '0 do i + loop'                                     11      4
wcr '0 do swap 1+ swap loop'                            8       3
wcr '0 do nip i swap loop'                              8       3
wcr '0 do swap 1+ swap >r r@ r> drop loop'              8       3
wcr '0 do 4 pick + 5 pick xor swap 1+ swap loop'        14      5
# The items that drop and >r may find missing are in the queue from the start.
wcr '0 do swap 1+ swap 7 v ! 2drop drop 1 2 3 loop'     35      9
wcr '0 do swap 1+ swap 7 v ! 2drop >r r> 1 2 loop'      30      8
wcr '0 do i 1+ +loop'                                   8       4
wcr '0 do dup 2* swap +loop'                            15      5
wcr '0 do w @ +loop'                                    10      4
wcr '0 do v @ + swap 1+ swap loop'                      18      6      # that cannot fault
wcr '0 do swap 1+ swap u + to u 1 loop'                 31      9
wcr '2over 2over 0 do 7 v ! swap 1+ swap loop'          19      6      # known in front of the loop
# These are as they were.
wcr '0 do 7 v ! swap 1+ swap loop'                      29      9
wcr '0 do 0 @ + swap 1+ swap loop'                      31      10
wcr '0 do dup if 1+ then loop'                          20      5
wcr '0 do swap 1+ swap foo loop'                        23      7
wcr '0 do swap 1+ swap um* loop'                        30      10
wcr '0 do swap 1+ swap depth drop loop'                 30      8
wcr '0 do swap 1+ swap j drop loop'                     41      10
wcr '0 do swap 1+ swap i 3 = if leave then loop'        39      11
wcr '0 do swap 1+ swap r@ drop loop'                    36      9
wcr '0 do swap 1+ swap [ ] loop'                        18      6
wcr '0 do swap 1+ swap m loop'                          18      6
wcr '0 do [ ] swap 1+ swap loop'                        18      6
wcr '0 do m swap 1+ swap loop'                          18      6
wcr '0 md swap 1+ swap loop'                            18      6
wcr '0 do foo swap 1+ swap loop'                        23      7
wcr '0 do 2r@ i 1+ +loop'                               42      10
wcr '0 do 2>r 2r> swap 1+ swap loop'                    41      13
wcr '0 do swap 1+ dup >r swap loop'                     23      8
wcr '0 do 7 v ! drop 5 loop'                            24      7
wcr '0 do swap 1+ swap 1 loop'                          32      8
wcr '0 do swap 1+ swap drop loop'                       19      5
wcr '0 do
swap 1+ swap loop'                                      18      6      # a typed line ends
wcr '0 do 5 pick 5 pick + 5 pick + 5 pick + 5 pick + + loop'  31      12      # too few registers
wcr '0 do 1+ swap 1+ rot 1+ 2swap rot loop'             67      17
wcr "0 do $(printf '1+ %.0s' $(seq 65)) swap 1+ swap loop"  25      8       # more words than are noted

# =========================================================================
section "Short Words: Results"
# =========================================================================
# A colon word made of at most INLINE_MAX numbers and words is compiled in place of a
# call (docs/Compiler.md, "Short Words Compiled in Place"). All of this has to come out
# the same with the optimizations off.
wx "short: a word, by itself and in others" \
    ': sq dup * ; : t 3 sq ; : t2 sq 1+ ; : t3 dup sq swap sq + ; 5 sq . t . 6 t2 . 7 t3 .'  "25 9 37 98"
wx "short: made of short words" \
    ': descale 12 rshift ; : fx* * descale ; : t fx* 1+ ; : t2 8192 fx* fx* ; 4096 8192 t . 4096 12288 t2 .'  "8193 24576"
wx "short: of each kind of word" \
    '7 constant k variable v 9 v ! 5 value u : mk create , does> @ ; 11 mk w create c 13 ,
: a k v @ + ; : b u w + ; : d c @ v ; : t a . b . d @ . . ; t 6 to u 10 v ! t'  "16 16 9 13 17 17 10 13"
wx "short: used in an if" \
    ': small? 5 < ; : sq dup * ; : t dup small? if sq else sq sq then ; 3 t . 5 t .'  "9 625"
wx "short: used as the test of while and until" \
    ': more? dup 0> ; : end? dup 5 = ; : t begin more? while 1- repeat ; : t2 begin 1+ end? until ; 9 t . 1 t2 .'  "0 5"
wx "short: used in loops" \
    ': sq dup * ; : +sq sq + ; : t 0 10 0 do i +sq loop ; : t2 0 4 0 ?do 3 0 do i j * sq + loop loop ; t . t2 .'  "285 70"
wx "short: used with locals" \
    ': sq dup * ; : t {: a b :} a sq b sq + to a a 1+ ; 3 4 t . : t2 {: a :} a 0= if 7 exit then a sq ; 0 t2 . 5 t2 .'  "26 7 25"
wx "short: a local with its name comes first" \
    ': sq dup * ; : t {: sq :} sq sq + ; 5 t .'  "note: local sq shadows an existing word 10"
wx "short: used in front of exit, and last" \
    ': sq dup * ; : nop ; : t dup if sq exit then drop 9 nop ; 4 t . 0 t . : t2 if nop then nop ; 1 t2 depth 100 + .'  "16 9 100"
wx "short: with a call in it, in the middle and last" \
    ': big [ ] 100 + ; : s 1+ big ; : t s 1 + ; : t2 s ; : t3 if s exit then s s ; 5 t . 5 t2 . 5 1 t3 . 5 0 t3 .'  "107 106 106 207"
wx "short: on several lines, with comments" \
    ': sq ( n -- n )  \ squared
  dup   ( n n )
  * ;
: t 9 sq ; t .'  "81"
wx "short: in a :noname, a does> body and a macro" \
    ': sq dup * ; :noname sq 1+ ; 4 swap execute . : mk create , does> @ sq ; 5 mk w w . : m postpone sq ; immediate : t m ; 6 t .
: mm m m ; 3 mm .'  "17 25 36 81"
wx "short: with a number of every width" \
    ': a 5000000000 ; : b -7 a ; : c $8000000000000000 b ; : t c . . . ; t'  "5000000000 -7 -9223372036854775808"
wx "short: through a pile of them" \
    ': a 1+ ; : b a a ; : c b b ; : d c c ; : e d d ; : f e e ; 0 f . : t f f ; 0 t .'  "32 64"

# What the list holds is the words that were found when it was made.
wx "short: a word redefined later changes nothing that is compiled" \
    ': a 1 + ; : b a 10 * ; : t b ; : a 2 + ; : t2 b ; : b 5 ; 3 t . 3 t2 . : t3 b a ; t3 .'  "40 40 7"
wx "short: and so does a constant or a variable redefined" \
    '4 constant k : a k * ; 5 constant k : t a ; 3 t .  variable v 7 v ! : b v @ ; variable v 8 v ! : t2 b ; t2 .'  "12 7"
wx "short: a value and a variable in it are read when the code runs" \
    '1 value u variable v : a u v @ + ; : t a ; 2 v ! t . 10 to u t . 20 v ! t .'  "3 12 30"
wx "short: the word itself is as it was" \
    ": sq dup * ; : t sq ; 5 ' sq execute . : r ['] sq execute ; 6 r . : c ['] sq catch ; 7 c . . : e [ ' sq compile, ] ; 8 e . s\" sq\" evaluate"  "25 36 0 49 64 stack underflow"
wx "short: >body refuses it and is as before" ': sq dup * ;
'\'' sq >body drop 100 .
defer d '\'' sq is d 9 d .
to sq'  "$(run_forth ': sq [ ] dup * ;
'\'' sq >body drop 100 .
defer d '\'' sq is d 9 d .
to sq' | sed '/^> /d; s/^> //; s/ *ok$//' | tr -s ' \n' ' ' | sed 's/^ //; s/ $//')"
BASICFORTH_SESSION=1 wx "short: see shows its text" \
    ': sq dup * ; : t sq ;
see sq'  ": sq dup * ; : t sq ;"
wx "short: made immediate, it runs while compiling" \
    ': five 5 100 + . ; immediate : t five 7 ; t .  : six 6 ; immediate : t2 [ six ] literal ; t2 .
: p postpone six ; p .'  "105 7 6 6"
wx "short: compile-only, it is refused at the prompt and compiles" \
    ': sq dup * ; (latest@) 8 + dup c@ 32 or swap c!  : t sq ; 5 t .
5 sq'  "25 compile only: sq"
wx "short: after a marker the lists are gone, and the next ones are right" \
    ': a 1 ; (header-here) marker m : a 2 ; : b a 3 ; : t b + ; t . m (header-here) = . : b a 4 ; : t b + ; t .
m : c a 9 ; : t c ; t . .'  "5 -1 5 ? m"
wx "short: the same through -session" \
    ': a 1 2 + ; : t a ; t . -session
: a 3 4 + ; : t a ; t .'  "3 7"
wx "short: a header region with no room for the list" \
    ': note (header-here) 80 + (regions) 56 + ! ; (regions) 56 + @ note : a23456789b23456789c23456789d234 1 2 + 3 + ;
(regions) 56 + @ (header-here) - . (regions) 56 + !
: t a23456789b23456789c23456789d234 4 + ; t .'  "0 10"
wsm_dir="$(mktemp -d)"
BASICFORTH_SESSION=1 wx "short: saved and loaded" ": sq dup * ; : fx sq 1+ ; : t fx ;
save $wsm_dir/m.fs
new
load $wsm_dir/m.fs
5 t . 6 fx ."  "$(BASICFORTH_SESSION=1 run_forth ": sq [ ] dup * ; : fx [ ] sq 1+ ; : t fx ;
save $wsm_dir/m2.fs
new
load $wsm_dir/m2.fs
5 t . 6 fx ." | sed '/^> /d; s/^> //; s/ *ok$//' | sed 's/m2\.fs/m.fs/g' | tr -s ' \n' ' ' | sed 's/^ //; s/ $//')"
hw_check "short: the saved text says it as it was typed" \
    "$(grep -c '^: sq dup \* ; : fx sq 1+ ; : t fx ;$' "$wsm_dir/m.fs" 2>/dev/null)"  "1"
rm -rf "$wsm_dir"

# A word that leaves its caller has to find the caller there: no word that is compiled
# in place may stand between them, and none that calls such a word is.
wx "short: a word that returns past its caller" \
    ': c r> drop ; : a 65 emit c ; : b a 66 emit ; : t b 67 emit ; : u t 68 emit ; u'  "ABCD"
wx "short: a deferred word, and execute, that return past the caller" \
    ": c r> drop ; defer d ' c is d : a 65 emit d ; : b a 66 emit ; b : a2 65 emit execute ; : b2 ['] c a2 66 emit ; b2 10 emit"  "ABAB"
# With too few items it is the same error, and before anything is changed.
wun "a short word, with no items"          ': sq dup * ; : t sq ; t'
wun "...with one of two"                   ': add2 + 2 + ; : t add2 ; 5 t'
wun "...of short words"                    ': a 1+ ; : b a a ; : t b ; t'
wun "...behind a short word that takes one"  ': one drop ; : t one 1+ ; 5 t'
wun "...behind a short word that leaves one" ': one 5 ; : t one drop 1+ ; t'
wx "short: a stack underflow before memory is changed" \
    'variable v 7 v ! : put v ! ; : t put ; t
: inc 1 v +! + ; : t2 5 inc ; v @ . : store2 v 2! ; : t3 store2 ; 9 t3
v @ .'  "stack underflow 7 stack underflow 7"
wx "short: an error inside one, caught"  \
    ': th 105 throw ; : t 1 th 2 ; '\'' t catch .'  "105"
wx "short: a Forth word with an old name in a list is safe from a new definition of it" \
    ': a dup ; : t a + ; : dup drop 9 ; : u a + ; 4 t . 4 u .'  "8 8"

# =========================================================================
section "Short Words: What Gets Compiled"
# =========================================================================
# With the switch on, whatever mode this runs in. `the same code` compares a definition
# that uses the word with one in which what it is made of was typed, byte for byte.
# The others count the calls of s, and jumps to it, in the code of t.
if [ $wk_arch = arm64 ]; then   # BL and B, and the 26 bits of either
    wsh_tgt='dup l@ dup $7C000000 and $14000000 <> if 2drop 0 exit then
    $3FFFFFF and dup $2000000 and if $4000000 - then 4 * +'; wsh_step=4
else                            # CALL and JMP, and 32 bits from the end of either
    wsh_tgt='dup c@ dup $E8 <> swap $E9 <> and if drop 0 exit then
    5 + dup 4 - l@ dup $80000000 and if $100000000 - then +'; wsh_step=1
fi
wsh_pre=": tgt ( a -- target | 0 )  $wsh_tgt ;
"'variable xt  variable len
: len! ( xt -- )  dup xt ! (code-here) swap - len ! ;
: calls ( xt -- n )  0 len @ 0 ?do over xt @ i + tgt = if 1+ then '$wsh_step' +loop nip ;
variable v  5 value u  defer d  7 constant k  : big [ ] 1 drop ;  true (optimize) !'
wsh_calls() {  # <name> <how many calls> <definition of s> <definition of t>
    wx "$1" "$wsh_pre
$3
$4 ' t len! ' s calls 100 + ."  "$((100 + $2))"
}
wsh_in() { wsh_calls "in place: $1" 0 "$2" "${3:-: t s ;}"; }
wsh_no() { wsh_calls "called: $1"   1 "$2" "${3:-: t s ;}"; }
wsh_same() {  # <name> <definition of s> <body with s> <the same, typed out>
    wx "the same code as typed out: $1" "$wsh_pre
$2
: t1 $3 ; ' t1 (code-here) over - : t2 $4 ; ' t2 (code-here) over - compare 100 + ."  "100"
}
wsh_same "dup *"                ': s dup * ;'          's s'            'dup * dup *'
wsh_same "a number before it"   ': s dup * ;'          '3 s'            '9'
wsh_same "an operand before it" ': s + ;'              '4 s'            '4 +'
wsh_same "a comparison last"    ': s 5 < ;'            's if 1 else 2 then'  '5 < if 1 else 2 then'
wsh_same "a number last"        ': s 5 ;'              's +'            '5 +'
wsh_same "in a loop"            ': s dup * + ;'        '9 0 do i s loop' '9 0 do i dup * + loop'
wsh_same "with locals"          ': s dup * ;'          '{: a :} a s'    '{: a :} a dup *'
wsh_same "nested"               ': r 12 rshift ; : s * r ;'  's 1+'     '* 12 rshift 1+'
wsh_same "nested twice"         ': q 1+ ; : r q q ; : s r r ;'  's'     '1+ 1+ 1+ 1+'
wsh_same "an empty word"        ': s ;'                'dup s *'        'dup *'

wsh_in "one word"               ': s dup ;'
wsh_in "a word that calls"      ': s big big ;'
wsh_in "a constant, a variable, a value"  ': s k v @ u + + ;'
wsh_in "a does> child in it"    ': mk create , does> @ ; 5 mk w : s w ;'
wsh_in "comments in it"         ': s ( a ) dup ( b ) * ;'
wsh_in "defined on several lines"  ': s dup
* \ so
;'
wsh_in "last, in front of exit, in an if"  ': s dup * ;'  ': t if s exit then s ;'
wsh_in "by postpone"            ': s dup * ;'  ': m postpone s ; immediate : t m m ;'
wsh_in "defined with the switch off"  '0 (optimize) ! : s dup * ; true (optimize) !'
wsh_in "defined by a word of the program's"  ': def : ; def s dup * ;'
wsh_no "with the switch off"    ': s dup * ; 0 (optimize) !'
# The limit is INLINE_MAX in src/config.inc.
wsh_in "8 items"                ': s 1 + 2 + 3 + 4 + ;'
wsh_no "9 items"                ': s 1 + 2 + 3 + 4 + dup ;'
wsh_in "8 numbers"              ': s 1 2 3 4 5 6 7 8 ;'
wsh_no "9 numbers"              ': s 1 2 3 4 5 6 7 8 9 ;'
wsh_in "8 items, two of them from a short word"  ': r 1 + ; : s r r r r ;'
wsh_no "9 items, two at a time from a short word"  ': r 1 + ; : s dup r r r r ;'
wsh_no "10, five at a time"     ': r 1 + 2 + dup ; : s r r ;'
wsh_in "a longer word counts as one"  ': r 1 + 2 + 3 + 4 + dup ; : s r r r r r r r r ;'
wsh_no "...and nine of it are too many"  ': r 1 + 2 + 3 + 4 + dup ; : s r r r r r r r r r ;'

# Each thing that rules a word out.
wsh_no "if"                     ': s if then ;'
wsh_no "begin and until"        ': s begin until ;'
wsh_no "do and loop"            ': s 1 0 do loop ;'
wsh_no "case"                   ': s case endcase ;'
wsh_no "exit"                   ': s dup exit ;'
wsh_no "recurse"                ': s 1- recurse ;'
wsh_no ">r and r>"              ': s >r 1+ r> ;'
wsh_no "r@"                     ': s r@ drop ;'
wsh_no "2>r and 2r>"            ': s 2>r 2r> ;'
wsh_no "i"                      ': s i drop ;'
wsh_no "unloop"                 ': s unloop ;'
wsh_no "a local"                ': s {: a :} a ;'
wsh_no "a local that is not used"  ': s {: a :} 5 ;'
wsh_no 's"'                     ': s s" ab" ;'
wsh_no '."'                     ': s ." ab" ;'
wsh_no 'abort"'                 ': s abort" ab" ;'
wsh_no "[char]"                 ': s [char] A ;'
wsh_no "[']"                    ": s ['] dup ;"
wsh_no "to"                     ': s to u ;'
wsh_no "is"                     ': s is d ;'
wsh_no "postpone"               ': s postpone dup ;'
wsh_no "[ and ]"                ': s dup [ ] * ;'
wsh_no "literal"                ': s [ 5 ] literal ;'
wsh_no "does>"                  ': s create does> ;'
wsh_no "code laid by hand"      ': s [ 0 0 (code,) ] dup ;'
wsh_no "compile,"               ": s [ ' dup compile, ] ;"
wsh_no "an immediate word of the program's"  ': m ; immediate : s dup m ;'
wsh_no "execute"                ': s execute ;'
wsh_no "a deferred word in it"  ': s d ;'
wsh_no "a word that is not clean in it"  ': r r> drop ; : s r ;'
wsh_no "a word that calls such a word"   ': r r> drop ; : q r ; : s q ;'
wsh_no "code from a word that defines it" ': def : postpone dup ; def s * ;'
wsh_no "all of it from such a word"  ': def : postpone dup postpone ; ; def s'
wsh_no "a number from such a word"   ': def : 5 postpone literal ; def s 1+ ;'
wsh_no "made immediate later, and postponed" ': s dup * ; immediate'  ': t postpone s ;'
wsh_no "by compile,"            ': s dup * ;'  ": t [ ' s compile, ] ;"
wsh_no "the newest word"        ': s dup * ;'  "(code-here) -1 state ! s [ xt ! (code-here) xt @ - len !  : ends ;  : t ; : len! drop ;"
wx "called: a deferred word, whatever its action" "$wsh_pre
: s dup * ; defer e ' s is e : t e ; ' t len! ' s calls 100 + . 5 t . ' 1+ is e 5 t ."  "100 25 6"
wx "called: a :noname, by its xt" "$wsh_pre
:noname dup * ; constant x : t [ x compile, ] ; ' t len! x calls 100 + ."  "101"
wx "called: a word whose header is where that of a short word was" "$wsh_pre
marker m : s 1 2 3 ; m marker m : s [ ] 5 ; : t s ; ' t len! ' s calls 100 + . t ."  "101 5"
wx "called: after a definition was given up" "$wsh_pre
: bad dup nosuchword
: s dup * ; : t s ; ' t len! ' s calls 100 + . : s if then ; : t s ; ' t len! ' s calls 100 + ."  "? nosuchword 100 101"

# =========================================================================
section "The Code After does>: Results"
# =========================================================================
# What a defining word has after its does> is compiled in place of a call in a reference
# to a child, if it is as short as a short word (docs/Compiler.md, "The Code After
# does>"). All of this has to come out the same with the optimizations off.
wda_mk=': mask ( n <name> -- )  create ,  does> @ and ;  : w: create -1 , does> ;
: arr create cells allot does> swap cells + ;  $FF mask &lo  w: w1  10 arr a
'
wda() { wx "does>: $1" "$wda_mk$2" "$3"; }
wda "a child, by itself and in definitions" \
    ': t &lo ; : t2 $1234 &lo 1+ ; : t3 dup &lo swap 1+ &lo + ; $1FF &lo . $1234 t . t2 . $1FF t3 .'  "255 52 53 255"
wda "a child that is its address"  ': t w1 @ ; : t2 5 w1 ! w1 @ ; t . t2 . : t3 w1 ; t3 w1 - .'  "-1 5 0"
wda "a child with an index, known and not" \
    ': fill! 10 0 do i dup * i a ! loop ; fill! : t 3 a @ ; : t2 a @ ; : t3 0 10 0 do i a @ + loop ; t . 4 t2 . t3 .'  "9 16 285"
wda "used in an if, a while and an until" \
    ': t &lo if 1 else 2 then ; $100 t . $101 t . : t2 begin dup &lo while 1- repeat ; $105 t2 .
: t3 begin 1+ dup &lo 0= until ; $105 t3 .'  "2 1 256 512"
wda "used in loops"  ': t 0 1000 0 do i &lo + 250 +loop ; : t2 0 2 0 do 300 298 do i &lo j + + loop loop ; t . t2 .'  "732 172"
wda "last, in front of exit, and recursed around" \
    ': t dup if &lo exit then 1- &lo ; $301 t . 0 t . : t2 dup 0= if exit then 1- recurse 1+ &lo ; 300 t2 .'  "1 255 44"
wda "used with locals"  ': t {: x y :} x &lo y &lo + to x x &lo ; $1F0 $120 t .'  "16"
wda "used in a short word, and that in another"  ': s &lo 1+ ; : s2 s s ; : t s2 1+ ; $1FF t . $1FF s2 .'  "2 1"
wda "in a :noname, a macro, and evaluate" \
    ':noname &lo ; $1FE swap execute . : m postpone &lo ; immediate : t m ; $1FD t . $1FC s" &lo" evaluate .' \
    "254 253 252"
wda "in the code after another does>" \
    ': low create , does> @ &lo ; $1234 low x : t x ; x . t .'  "52 52"
wda "a child of a :noname"  '5 :noname create , does> @ + ; execute x : t x ; 1 x . 2 t .'  "6 7"
wda "a child of a constant, small and large" \
    ': up does> 1+ ; 5 constant k up : t k ; k . t . $123456789ABCDEF constant k2 up : t2 k2 k2 + ; t2 . : t3 k 6 = if 1 else 2 then ; t3 .
: neg does> negate ; 0 constant z neg : t4 z if 1 else 2 then ; t4 . : t5 7 k * ; t5 .'  "6 6 163971058432973792 1 2 42"
wda "a child of a value, and of a deferred word" \
    ": up does> 1+ ; 5 value u 9 to u up : t u ; u . t . : run does> execute ; defer d ' 1+ is d run : t2 d ; 5 t2 ."  "10 10 6"
wda "2constant and marker"  '3 4 2constant p : t p p * - ; t . . marker m : t2 1 m 2 ; t2 . . : t2 5 ; t2 .
m'  "-8 3 2 1 5 ? m"
wx "does>: the second of two changes the newest word" \
    ': both create , does> @ . does> @ 200 + ; 5 both x x x . : t x ; t .'  "5 205 205"
wx "does>: a child changed later has its new code from then on" \
    ': p1 does> @ 1+ ; : p2 does> @ 2 + ; : p3 does> [ ] @ 3 + ; create x 5 , p1 x . p2 x . p3 x . p1 : t x ; t . '"' x execute ."  "6 7 8 6 6"
wx "does>: what is compiled keeps the code the child had" \
    ': p1 does> @ 1+ ; : p2 does> @ 2 + ; create x 5 , p1 : t x ; create y 5 , p1 p2 : u x y ; t . u . .'  "6 7 6"
wx "does>: a redefined word changes nothing in a list" \
    ': a 1+ ; : mk create , does> @ a ; : a 10 + ; 5 mk x : t x ; t . : mk create , does> @ 100 + ; 5 mk y : t2 x y ; t2 . .'  "6 105 6"
wx "does>: the body is read when the code runs" \
    ": mk create , does> @ ; 5 mk x : t x ; t . 6 ' x >body ! t . x ."  "5 6 6"
wda "the child itself is as it was" \
    "' &lo execute 1+ . : t ['] &lo execute ; \$1FF t . ' &lo >body @ . : c ['] &lo catch ; \$1FE c . . : e [ ' &lo compile, ] ; \$1FD e ."  "stack underflow"
wda "...by its xt" \
    "\$1FF ' &lo execute . : t ['] &lo execute ; \$1FF t . ' &lo >body @ . : c ['] &lo catch ; \$1FE c . . : e [ ' &lo compile, ] ; \$1FD e ."  "255 255 255 0 254 253"
wx "does>: to and is refuse one" "$wda_mk"'5 to &lo
: t 5 to &lo ;
'"' dup is &lo"  "&lo: not a value or deferred word &lo: not a value or deferred word &lo: not a deferred word"
wda "made immediate, it runs while compiling" \
    ': sev create , does> @ ; 7 sev x immediate : t [ x ] literal ; t . : p postpone x ; p .'  "7 7"
wda "compile-only, it is refused at the prompt and compiles" \
    '(latest@) drop 7 mask c (latest@) 8 + dup c@ 32 or swap c!  : t c ; 15 t .
15 c'  "7 compile only: c"
wda "after a marker, an error and -session the lists are right" \
    'marker m : mk create does> 1 ; mk x m : mk create does> drop 2 ; mk x : t x ; t . : mk create does> drop 3 nosuchword
: mk create does> drop 4 ; mk x : t x ; t . -session
: mk create does> drop 6 ; mk x : t x ; t .'  "2 ? nosuchword 4 6"
wx "does>: a definition given up behind its does> leaves nothing for the next" \
    ': mk create does> >r nosuchword
: s 5 ; : t s ; t . : mk create , does> @ ; 6 mk x : t x ; t .'  "? nosuchword 5 6"
wx "does>: a header region with no room for the list" \
    ': note (header-here) 80 + (regions) 56 + ! ; (regions) 56 + @ note : a23456789b23456789c23456789d234 create , does> @ 1+ ;
(regions) 56 + @ (header-here) - . (regions) 56 + !
5 a23456789b23456789c23456789d234 x : t x ; t .'  "0 6"
wda_dir="$(mktemp -d)"
BASICFORTH_SESSION=1 wx "does>: saved and loaded" ": mk create , does> @ + ; 5 mk x : s x 1+ ; : t s ;
see x
save $wda_dir/m.fs
new
load $wda_dir/m.fs
5 t . 6 x ."  "$(BASICFORTH_SESSION=1 run_forth ": mk create , does> [ ] @ + ; 5 mk x : s x 1+ ; : t s ;
see x
save $wda_dir/m2.fs
new
load $wda_dir/m2.fs
5 t . 6 x ." | sed '/^> /d; s/^> //; s/ *ok$//; s/m2\.fs/m.fs/g; s/\[ \] //' | tr -s ' \n' ' ' | sed 's/^ //; s/ $//')"
rm -rf "$wda_dir"
wda "a thread that runs one"  "require threads.fs
variable r : w \$1FF &lo r ! ; ' w thread drop join 2drop r @ ."  "255"

# A child that leaves its caller has to find the caller there.
wx "does>: code that returns past its caller" \
    ': mk create does> drop r> drop ; mk c : a 65 emit c ; : b a 66 emit ; : t b 67 emit ; t
: q r> drop ; : mk create does> drop q 68 emit ; mk c : a 65 emit c 69 emit ; : t a 67 emit ; t'  "ABC AEC"
wx "does>: code that calls a deferred word that does" \
    ": q r> drop ; defer d ' q is d : mk create does> drop d 68 emit ; mk c : a 65 emit c 69 emit ; : t a 67 emit ; t"  "AEC"

# With too few items it is the same error, and before anything is changed.
wda_un() { wun "$1" "$wda_mk$2"; }
wda_un "a does> child, with no items"         ': t &lo ; t'
wda_un "...with an index that is missing"     ': t a ; t'
wda_un "...behind a word that takes one"      ': t drop &lo ; 5 t'
wda_un "...behind a child that leaves one"    ': t w1 drop &lo ; t'
wda_un "...in a short word"                   ': s &lo ; : t s ; t'
wx "does>: a stack underflow before memory is changed" \
    ': mk create , does> ! ; 7 mk x : t x ; t
'"' x >body @ . : mk2 create , does> 5 over +! +! ; 7 mk2 y : t2 y ; ' y >body @ .
: mk3 create , 1 , does> 2! ; 7 mk3 z : t3 z ; 9 t3
' z >body 2@ . ."  "stack underflow 7 7 stack underflow 7 1"

# =========================================================================
section "The Code After does>: What Gets Compiled"
# =========================================================================
# As for short words. x is the child, and what is counted in the code of t are the calls
# of the code after its does>, jumps to it, and calls of x itself.
wdc_pre="$wsh_pre
"': kids ( xt -- n )  dup calls  swap 8 - @ 8 + @ calls + ;'
wdc() {  # <name> <how many calls> <definition of x> <definition of t>
    wx "$1" "$wdc_pre
$3
$4 ' t len! ' x kids 100 + ."  "$((100 + $2))"
}
wdc_in() { wdc "in place: a child, $1" 0 "$2" "${3:-: t x ;}"; }
wdc_no() { wdc "called: a child, $1"   1 "$2" "${3:-: t x ;}"; }
# The same code as typed out: x is made a created word for a moment, and the second
# definition goes where the first one was, since the address of x is as far away then.
wdc_same() {  # <name> <definition of x> <body with x> <the same, typed out>
    wx "the same code as typed out: a child, $1" "$wdc_pre
create was (dict-record) allot  create code 512 allot  variable clen  variable nx
$2
(latest@) nx !  : kind nx @ 9 + c! ;  was (dict-save)
: t $3 ; ' t (code-here) over - dup clen ! code swap move  was (dict-restore)
5 kind : t $4 ; 6 kind ' t (code-here) over - code clen @ compare 100 + ."  "100"
}
wdc_m='$FF mask x'; wdc_ma=": mask create , does> @ and ; $wdc_m"
wdc_ar=': arr create cells allot does> swap cells + ; 9 arr x'
wdc_same "@ and"                "$wdc_ma"  'x'             'x @ and'
wdc_same "and a number"         "$wdc_ma"  '$1234 x'       '$1234 x @ and'
wdc_same "twice"                "$wdc_ma"  'x x'           'x @ and x @ and'
wdc_same "in an if"             "$wdc_ma"  'x if 1 else 2 then'  'x @ and if 1 else 2 then'
wdc_same "in a loop"            "$wdc_ma"  '9 0 do i x drop loop'  '9 0 do i x @ and drop loop'
wdc_same "with locals"          "$wdc_ma"  '{: b :} b x'   '{: b :} b x @ and'
wdc_same "with a known index"   "$wdc_ar"  '3 x @'         '3 x swap cells + @'
wdc_same "with an index"        "$wdc_ar"  'x !'           'x swap cells + !'
wdc_same "with nothing to it"   ': w: create , does> ; 5 w: x'  'x @'  'x @'
wdc_same "that compares"        ': is? create , does> @ = ; 5 is? x'  'x if 1 then'  'x @ = if 1 then'
wdc_same "of short words"       ': sq dup * ; : mk create , does> @ sq + ; 5 mk x'  'x'  'x @ dup * +'
wdc_same "in the code of another"  "$wdc_ma"  '[ ] x x'    '[ ] x @ and x @ and'
wdc_same "2constant"            '3 4 2constant x'          'x'  'x dup @ swap cell+ @'

wdc_in "@ and"                  "$wdc_ma"
wdc_in "nothing"                ': w: create , does> ; 5 w: x'
wdc_in "that calls"             ': mk create does> drop big ; mk x'
wdc_in "with comments"          ': mk create does> ( a ) drop \ gone
; mk x'
wdc_in "last, in front of exit, in an if"  "$wdc_ma"  ': t if x exit then x ;'
wdc_in "by postpone"            "$wdc_ma"  ': m postpone x ; immediate : t m m ;'
wdc_in "all of it defined with the switch off"  "0 (optimize) ! $wdc_ma true (optimize) !"
wdc_in "of a :noname"           '5 :noname create , does> @ + ; execute x'
wdc_in "of a does> laid down by a word of the program's"  ': d2 postpone does> ; immediate : mk create d2 drop ; mk x'
wdc_in "where what is not clean is before the does>"  ': mk >r r> create execute does> drop ; 0 '"' ,"' mk x'
wdc_in "where control flow is before the does>"  ': mk create 5 0 do i , loop s" a" 2drop does> @ ; mk x'
wdc_in "of a constant"          ': up does> 1+ ; 5 constant x up'
wdc_in "changed from long to short"  ': p1 does> [ ] @ ; : p2 does> @ ; create x 5 , p1 p2'
wdc_no "with the switch off"    "$wdc_ma 0 (optimize) !"
# The limit is INLINE_MAX, for the items without the address.
wdc_in "8 items"                ': mk create 1 , does> @ 1+ 2 + 3 + 4 + ; mk x'
wdc_no "9 items"                ': mk create 1 , does> @ 1+ 2 + 3 + 4 + dup ; mk x'
wdc_in "8 items, some from a short word"  ': r 1+ 1+ ; : mk create 1 , does> @ r r r dup ; mk x'
wdc_no "9 items, some from a short word"  ': r 1+ 1+ ; : mk create 1 , does> @ r r r r ; mk x'
wdc_in "many items before the does>"  ': mk create 1 , 2 , 3 , 4 , 5 , 6 , does> @ ; mk x'

# Each thing that rules the code out.
wdc_no "if"                     ': mk create does> if then ; mk x'
wdc_no "a loop"                 ': mk create does> begin until ; mk x'
wdc_no "exit"                   ': mk create does> exit ; mk x'
wdc_no "recurse"                ': mk create does> recurse ; mk x'
wdc_no ">r and r>"              ': mk create does> >r r> ; mk x'
wdc_no "r@"                     ': mk create does> r@ ; mk x'
wdc_no "unloop"                 ': mk create does> unloop ; mk x'
wdc_no "a string"               ': mk create does> s" ab" ; mk x'
wdc_no "[']"                    ": mk create does> ['] dup ; mk x"
wdc_no "to"                     ': mk create does> to u ; mk x'
wdc_no "postpone"               ': mk create does> postpone dup ; mk x'
wdc_no "[ and ]"                ': mk create does> [ ] @ ; mk x'
wdc_no "literal"                ': mk create does> [ 5 ] literal ; mk x'
wdc_no "code laid by hand"      ': mk create does> [ 0 0 (code,) ] @ ; mk x'
wdc_no "an immediate word of the program's"  ': m ; immediate : mk create does> @ m ; mk x'
wdc_no "execute"                ': mk create does> execute ; mk x'
wdc_no "a deferred word"        ': mk create does> d ; mk x'
wdc_no "a word that is not clean"  ': r r> drop ; : mk create does> r ; mk x'
wdc_no "code from a word that lays down the does>"  ': d2 postpone does> postpone dup ; immediate : mk create d2 @ ; mk x'
wdc_no "the first of two does>"  ': mk create does> @ does> @ ; mk x'
wdc_no "the second of two does>"  ': mk create does> drop does> @ ; mk x x'
wdc_no "changed from short to long"  ': p1 does> [ ] @ ; : p2 does> @ ; create x 5 , p2 p1'
wdc_no "made immediate, and postponed"  "$wdc_ma immediate"  ': t postpone x ;'
wdc_no "by compile,"            "$wdc_ma"  ": t [ ' x compile, ] ;"
wdc_no "the newest word"        "$wdc_ma"  "(code-here) -1 state ! x [ xt ! (code-here) xt @ - len !  : ends ;  : t ; : len! drop ;"
wx "called: the defining word, however short the code after its does>" "$wdc_pre
: mk create , does> @ ; : t mk ; ' t len! ' mk calls 100 + ."  "101"

# What a short word gets of a child: its address and what its does> is made of, each an
# item. A child that is called is one item.
wds() {  # <name> <calls of s> <calls of x> <definitions of x and s>
    wx "a child in a short word: $1" "$wdc_pre
$4 : t s ; ' t len! ' s calls 100 + . ' x kids 100 + ."  "$((100 + $2)) $((100 + $3))"
}
wds "its items join the list"              0 0  "$wdc_ma : s x 1+ ;"
wds "8 items, four at a time"              0 0  ': mk create , does> @ + 1+ ; 5 mk x : s x x ;'
wds "9 items"                              1 0  ': mk create , does> @ + 1+ ; 5 mk x : s x x 1+ ;'
wds "9 items, the last of them an address"  1 0  ': w: create does> ; w: x : s 1 2 3 4 5 6 7 8 x ;'
wds "8 addresses"                          0 0  ': w: create does> ; w: x : s x x x x x x x x ;'
wds "one that is called is one item"       0 8  ': mk create , does> [ ] @ ; 5 mk x : s x x x x x x x x ;'
wds "...and nine of it are too many"       1 0  ': mk create , does> [ ] @ ; 5 mk x : s x x x x x x x x x ;'
wds "through two short words"              0 0  "$wdc_ma : s1 x ; : s s1 1+ ;"
wx "a child in a short word: numbers in both stay in their places" \
    ': mk create , does> @ 3 + * 4 + ; 5 mk x : s 7 x 9 + ; : t s ; : t2 1 s 2 ; s . t . t2 . . .'  "69 69 2 69 1"
wx "a child in the code after another does>" "$wdc_pre
$wdc_ma : mk create , does> @ x 1+ ; \$1234 mk y : t y ; ' t len! ' x kids 100 + . ' y kids 100 + . t ."  "100 100 53"

# =========================================================================
section "ARM64: No Saved Return Address Without A Call"
# =========================================================================
# On ARM64 a definition opens by saving X29 and X30 and loads them again at
# each way out. One that is clean and has no call left in it does neither: the
# STP and each LDP are NOPs (tail_no_frame). `fr` says which a definition got,
# and how many LDP X29, X30 are still in it. The definitions set the switch
# themselves, so these hold in both modes. x86-64 has no such pair.
nf_pre=': p [ ] 1 drop ; hex
: fr ( xt end -- )  over l@ dup A9BF7BFD = if drop ." frame " else
    D503201F = if ." none " else ." other " then then
    0 -rot swap do i l@ A8C17BFD = if 1+ then 4 +loop . ; decimal'
nf() {  # <name> <definition of t> <frame|none> <LDPs left> [<then run>] [<its output>]
    assert_result "no frame: $1" "$nf_pre
true (optimize) ! $2 ' t (code-here) fr $5"  "$3 $4 $6"
}
case "$(run_forth ': b ; (code-here) '\'' b - 100 + .' | sed '/^> /d')" in
    112*) nf_arch=arm64 ;;
    *)    nf_arch=x86 ;;
esac
if [ $nf_arch = arm64 ]; then
nf "only copied primitives"          ': t dup * ;'                 none 0  '7 t .'  '49'
nf "an empty definition"             ': t ;'                       none 0
nf "a number and a variable"         'variable v : t 5 v ! v @ ;'  none 0  't .'  '5'
nf "only a jump to another word"     ': t p ;'                     none 0  't depth .'  '0'
nf "a call and then a jump"          ': t p p ;'                   frame 1
nf "a call that is not last"         ': t p 5 ;'                   frame 1
nf "two ways out"                    ': t dup if drop 1 exit then drop 2 ;'  none 0  '0 t . 5 t .'  '2 1'
nf "a do loop"                       ': t 0 swap 0 do i + loop ;'  none 0  '10 t .'  '45'
nf "a loop left early"               ': t 0 10 0 do i 5 = if leave then 1+ loop ;'  none 0  't .'  '5'
nf "unloop and exit"                 ': t 10 0 do i 5 = if i unloop exit then loop 99 ;'  none 0  't .'  '5'
nf "begin and until"                 ': t begin 1- dup 0= until ;' none 0  '9 t .'  '0'
nf "locals"                          ': t {: a b :} a b + ;'       none 0  '3 4 t .'  '7'
nf "the return stack keeps it"       ': t >r 1+ r> ;'              frame 1
nf "a word that drops a return"      ': t r> drop ;'               frame 1
nf "execute keeps it"                ': t execute ;'               frame 1
nf "a string is only numbers"        ': t s" abc" ;'               none 0  't type'  'abc'
nf "a string that is printed"        ': t ." abc" 1 ;'             frame 1
nf "recurse that is a call"          ': t dup 0> if 1- recurse then ;'  frame 1
nf "recurse that became a jump"      ': t dup 0> if 1- recurse exit then ;'  none 0  '1000000 t .'  '0'
nf "does> keeps both"                ': t create , does> @ ;'      frame 2
nf "a word that is not clean, called" ': r r> drop ; : t r ;'      frame 1
assert_result "no frame: none with the switch off" "$nf_pre
0 (optimize) ! : t dup * ; ' t (code-here) fr"  "frame 1"
assert_result "no frame: called from a word with a frame, in a loop" "$nf_pre
true (optimize) ! : sq [ ] dup * ; : t 0 100 0 do i sq + loop ; t ."  "328350"
assert_result "no frame: a throw through one" "$nf_pre
true (optimize) ! : th [ ] 1 throw ; : t [ ] dup 0= if drop th then ;
: u ['] t catch ; 0 u . 5 u . ."  "1 0 5"
else
    # Not a skip: there is nothing on x86-64 to test, on any machine.
    printf "  (x86-64 has no such pair: nothing to test)\n"
fi

# =========================================================================
section "Strings Outside The Code"
# =========================================================================
# The text of a string in a definition goes to a space of its own, and the code
# holds its address and length as numbers (docs/String_Words.md).

# at: where the text is in a piece of memory. Its own text is in the string space
# too, so that is searched from where it ended before the definition.
str_pre=': code ( xt -- a u )  (xt>nt) drop (nt>code) ;
: in? ( addr a u -- f )  over + within ;
: at ( a u -- a2 | 0 )  over + swap ?do  i 5 s" zebra" compare 0= if  i unloop exit  then loop 0 ;'
# st NAME SOURCE EXPECTED -- with the switch on, and with it off
st() {
    local m out=""
    for m in true false; do
        out+="$(run_forth "$str_pre
$m (optimize) !
$2" | sed '/^> /d; /^\.\.\. /d; s/ *ok$//' | tr -s '\n ' ' ')|"
    done
    hw_check "strings: $1"  "[$out]"  "[$3 |$3 |]"
}

# Every word that puts text into a definition: how it is written | how it is run.
# Is the text in the code? In the string space, is it what the word uses? The last
# is asked by changing the text there and running the word. A fourth field is the xt
# whose code holds the string, where that is not t's.
while IFS='|' read -r str_n str_d str_r str_x; do
    st "$str_n leaves no text in the code"  "$str_d
${str_x:-"' t"} code at 0= ."  "-1"
    st "$str_n puts it in the string space, and uses it there"  "(strings) + $str_d
char Z over 100 at c! drop
$str_r"  "Zebra"
done <<'END'
s"|: t s" zebra" ;|t type
s\"|: t s\" z\x65bra" ;|t type
."|: t ." zebra" ;|t
c"|: t c" zebra" ;|t count type
abort"|: t abort" zebra" ;|1 ' t catch drop drop
s", postponed|: p postpone s" ; immediate : t p zebra" ;|t type
s\", postponed|: p postpone s\" ; immediate : t p zebra" ;|t type
.", postponed|: p postpone ." ; immediate : t p zebra" ;|t
c", postponed|: p postpone c" ; immediate : t p zebra" ;|t count type
abort", postponed|: p postpone abort" ; immediate : t p zebra" ;|1 ' t catch drop drop
s" in a :noname|:noname s" zebra" ; constant x : t x execute ;|t type|x
s" behind does>|: mk create does> drop s" zebra" ; mk t|t type|' mk
END
for str_w in 's" zebra" drop' 's\" zebra" drop' 'c" zebra"'; do
    st "the address is in the string space and not in the code: $str_w" \
        ": t $str_w ; t (strings) in? . t ' t code in? ."  "-1 0"
done

# What is compiled is two numbers.
st "the length is a number the next word can use"  ': t s" abc" nip ; t . : u 5 s" ab" rot + . drop ; u'  "3 7"
st "a comparison in front of one"           ': t < s" ab" type if ." y" else ." n" then ; 1 2 t 2 1 t'  "abyabn"
st "more waiting than there is room for"    ': t 1 2 3 4 5 6 7 s" abc" 8 9 ; t . . type . . . . . . .'  "9 8 abc7 6 5 4 3 2 1"
st "in a loop, with locals and an exit"     ': t {: n :} n 0 do s" ab" type i 1 = if s" c" type unloop exit then loop ; 5 t'  "ababc"
st "in the middle of case and begin"        ': t 2 begin dup while dup case 1 of s" one" endof 2 of s" two" endof >r s" " r> endcase type 1- repeat drop ; t'  "twoone"
st "typed at the prompt, one is not in the string space"  "(strings) nip s\" quagga\" 2drop .\" yes \" (strings) nip = ."  "yes -1"
if [ "$OPT_MODE" = "on" ]; then
    assert_result "strings: what waits in front of one goes on waiting" \
        ': e 8 ; : t 5 s" abc" nip + ; '"' t (xt>nt) drop (nt>code) nip ' e (xt>nt) drop (nt>code) nip = . t ."  "-1 8"
    assert_result "strings: one that is dropped compiles nothing" \
        ': e ; : t s" abc" 2drop ; '"' t (xt>nt) drop (nt>code) nip ' e (xt>nt) drop (nt>code) nip = ."  "-1"
fi

# The text comes through whole.
st "an empty one, of every kind" \
    ': a s" " ; : b s\" " ; : c c" " ; : d ." " ; a nip . b nip . c c@ . d a drop c@ . ." end"'  "0 0 0 0 end"
st "two definitions, and two in one, do not overlap" \
    ': a s" first" ; : b s" second" s" third" ; : c c" fourth" ; a type b type type c count type a + b drop 2drop u< space .'  "firstthirdsecondfourth -1"
str_dir="$(mktemp -d)"
str_255=$(printf 'abcde%.0s' {1..51})
printf ': a c" %s" ;\n: b s" next" ;\n' "$str_255" > "$str_dir/255.fs"
st "a counted one of 255 characters" \
    "s\" $str_dir/255.fs\" included : sum 0 -rot bounds ?do i c@ + loop ; a c@ . a count sum . b type"  "255 25245 next"
{ printf ': long s" '; head -c 5000 /dev/zero | tr '\0' 'x'; printf 'y" ;\n: after s" after" ;\n'; } > "$str_dir/long.fs"
st "one of 5001 characters, from a file" \
    "s\" $str_dir/long.fs\" included : sum 0 -rot bounds ?do i c@ + loop ; long nip . long sum . after type"  "5001 600121 after"

# --- rolling back --------------------------------------------------------
# A definition that is given up gives its strings back, by whatever way it goes.
# After it LATEST and the pointers of all four regions are where they were, a new
# string is whole, and so is one from before. The bad lines may say anything, but the last line is checked whole.
printf ': f1 1 ;\n: f2 s" lost lost lost"\n  s" more" ;\n: f3 s" lost" nosuchword ;\n' > "$str_dir/err.fs"
printf ': f2 s" lost lost lost"\n  s" more"\n' > "$str_dir/open.fs"
sr() {
    local m out=""
    for m in true false; do
        out+="$(run_forth "$m (optimize) !
: old s\" older\" ;  variable n  : sp (strings) nip ;  : used sp n @ - . ;
variable nc  variable nd  variable nh  variable nl
: back (code-here) nc @ =  here nd @ =  and  (header-here) nh @ =  and  (latest@) nl @ =  and . ;
(regions) 8 + constant lim  lim @ constant end  : room end lim ! ;
(regions) 56 + constant hlim  hlim @ constant hend  : hroom hend hlim ! ;
(code-here) nc !  here nd !  (header-here) nh !  (latest@) nl !  sp n !
$2
.\" !\" used back : fresh s\" newer\" ; fresh type old type space used .\" !\"" \
            | sed '/^> /d; /^\.\.\. /d; s/ *ok$//' | tr -s '\n ' ' ' | sed 's/^[^!]*!/!/')|"
    done
    hw_check "strings, code, data and headers rolled back: $1"  "[$out]"  "[!0 -1 newerolder 6 ! |!0 -1 newerolder 6 ! |]"
}
str_l=': t s" lost lost lost" 2drop'
sr "a word that is not found"             "$str_l nosuchword ;"
sr "...on a later line"                   "$str_l
s\" more\" type
s\" and more\" nosuchword"
sr "control flow that does not match"     "$str_l then ;"
sr "...on a later line"                   "$str_l
c\" more\" then"
sr "control flow that is not closed"      "$str_l if ;"
sr "a string that is not closed"          "$str_l s\" more"
sr "an escape that there is not"          "$str_l
s\\\" more\\d\" ;"
sr "a tick between brackets"              "$str_l
[ ' nosuchword ] ;"
sr "a definition begun inside it"         "$str_l
: u ;"
sr "a throw"                              "$str_l [ 5 throw ] ;"
sr "...on a later line"                   "$str_l
s\" more\" type [ 5 throw ] ;"
sr "abort"                                "$str_l
[ abort ]"
sr "quit"                                 "$str_l
[ quit ]"
sr "a fault"                              "$str_l [ drop drop ] ;"
sr "...on a later line"                   "$str_l
s\" more\" type [ drop drop ] ;"
sr "the code space full"                  "$str_l [ (code-here) 8 + lim ! ] s\" more\" type ;
room"
sr "...on a later line"                   "$str_l
[ (code-here) 8 + lim ! ] s\" more\" type ;
room"
sr "the data space full"                  "$str_l [ unused 1+ allot ] ;"
sr "...on a later line"                   "$str_l
[ unused 1+ allot ] ;"
sr "the header space full"                "(header-here) 79 + hlim !
$str_l ;
hroom"
sr "...for a :noname"                     "(header-here) 79 + hlim !
:noname s\" lost\" ;
hroom"
sr "the string space full"                "$str_l [ 5000000 (str-room) ] ;"
sr "...on a later line"                   "$str_l
[ here 5000000 (str,) ] ;"
sr "a :noname"                            ":noname s\" lost\" type
s\" more\" nosuchword"
sr "a marker"                             "marker m $str_l ; : u .\" lost\" c\" x\" ; m"
sr "...run by a definition"               "marker m $str_l ; : u .\" lost\" m ; u"
sr "...one inside another"                "marker m $str_l ; marker m2 : u .\" lost\" ; m2 : u c\" x\" ; m"
sr "a file that does not close one"       "s\" $str_dir/open.fs\" included"
sr "the session mark"                     "(session-mark!) $str_l ; : u .\" lost\" ; (session-restore)"
# What was finished before the error stays, with its strings.
sr "a file with an error in it, and a marker" "marker m
s\" $str_dir/err.fs\" included
f2 type f2 2drop type
m"
rm -rf "$str_dir"
st "what an error leaves is whole" \
    ': a s" one" ; : b s" two" ; : c s" lost" nosuch
: d s" four" ; a type b type d type'  "? nosuch onetwofour"
st "a marker leaves older strings and those that follow whole" \
    ': a s" one" ; marker m : b s" two" ; m : c s" three" ; a type c type'  "onethree"

# --- the string space full -----------------------------------------------
# The space is made to end after 128 KB. (left) is how much is free, and `only`
# leaves so much.
str_fill='(regions) 24 + constant lim  (strings) drop 131072 + lim !
: (left) lim @ (strings) + - ;
: only ( u -- )  (left) swap - 1- here swap (str,) drop ;
: past ( -- u )  0 lim @ 32 bounds do i c@ + loop ;  variable was'
str_full() {
    st "$1"  "$str_fill
$2"  "$3"
}
for str_w in 's"' '."' 'abort"'; do
    str_full "full: $str_w with a byte too few, and with just enough" "past was ! 5 only
: t $str_w zebra\" ;
(left) . : t $str_w zebr\" ;
(left) . past was @ = ."  "string space full 5 0 -1"
done
# These two put the text together at the free end first. The text is long, and the
# look is further on.
str_dir="$(mktemp -d)"
for str_w in 's\"' 'c"'; do
    { printf ': t %s ' "$str_w"; printf 'zebra%.0s' {1..50}; printf '" ;%2000s\n' ' '; } > "$str_dir/far.fs"
    str_full "full: $str_w writes nothing past the end" ": far ( -- u )  0 lim @ 60 + 100 bounds do i c@ + loop ;
far was ! 20 only
s\" $str_dir/far.fs\" included
(left) . far was @ = ."  "string space full 20 -1"
done
rm -rf "$str_dir"
str_full "full: with nothing left at all" '0 only
: t s" " ;
(left) . : t 5 ; t . 4 5 + .'  "string space full 0 5 9"
str_full "full: a typed string needs none" '0 only s" zebra" type'  "zebra"
# Filled by definitions, as a program would, and then used.
str_dir="$(mktemp -d)"
for ((i = 0; i < 800; i++)); do
    printf ': w%d s" %0200d" ;\n' "$i" "$i"
done > "$str_dir/fill.fs"
str_full "full: by a file of definitions" "marker m
s\" $str_dir/fill.fs\" included
(left) 201 u< . w600 + 3 - 3 type
: t s\" x\" ; t type m (left) 100000 u> . : t s\" y\" ; t type"  "string space full -1 600 x-1 y"
rm -rf "$str_dir"

# =========================================================================
section "Regions"
# =========================================================================
# Machine code, the text of strings, headers and data are in a region each
# (docs/Dictionary.md). (regions) is a table of where each starts and ends: code,
# strings, data, headers.
rg_pre=': rg ( n -- a )  cells (regions) + ;  0 rg constant code<  1 rg constant code>  4 rg constant data<  5 rg constant data>
6 rg constant head<  7 rg constant head>
: in-head? ( a -- f )  head< @ head> @ within ;
: in-code? ( a -- f )  code< @ code> @ within ;  : in-data? ( a -- f )  data< @ data> @ within ;'
rg() { assert_result "regions: $1" "$rg_pre
$2"  "$3"; }

# A return is 1 byte on x86-64 and 4 on ARM64.
case "$(run_forth ': b ; (code-here) '\'' b - 100 + .' | sed '/^> /d')" in
    101*) rg_arch=x86 ;;
    *)    rg_arch=arm64 ;;
esac

rg "they are apart, in the order code, strings, headers, data" \
    '0 rg @ 1 rg @ < . 1 rg @ 2 rg @ > . 2 rg @ 3 rg @ < . 3 rg @ head< @ > . head< @ head> @ < . head> @ 4 rg @ > . 4 rg @ 5 rg @ < . (strings) + 3 rg @ < .'  "-1 0 -1 0 -1 0 -1 -1"
rg "16 MB for headers"  'head> @ head< @ - .'  "16777216"
rg "here is in data, (header-here) in headers and (code-here) in code" \
    ': where dup in-data? . dup in-head? . in-code? . ; here where (header-here) where (code-here) where'  "-1 0 0 0 -1 0 0 0 -1"
rg ", c, and allot move here and not (code-here)" \
    '(code-here) here 1 , 2 c, 8 allot here swap - . (code-here) = .'  "17 -1"
rg "the same inside a definition, which is none the longer" \
    ': e 7 ; : t [ (code-here) here 1 , 2 c, 8 allot here swap - . (code-here) = . ] 7 ;
: len ( xt -- u ) (xt>nt) drop (nt>code) nip ; '\'' e len '\'' t len = . t .'  "17 -1  ok
-1 7"
# A header is its name, padded, and 32 bytes more: 48 with a name of up to 6
# characters, or with none.
rg "a definition moves (header-here) and not here, on a cell boundary or off it" \
    'align here (header-here) : ab 1 2 3 + + . ; (header-here) swap - . here = .
1 c, here (header-here) :noname 5 ; drop (header-here) swap - . here = .'  "48 -1  ok
48 -1"
# From a cell boundary, and with a byte in front, which takes 7 more to come to one.
rg_moves() {  # <word>  -> how far it moves here, and then (header-here)
    printf '%s' "align here (header-here) $1 w1 (header-here) swap - swap here swap - . .
align here 1 c, (header-here) $1 w2 (header-here) swap - swap here swap - . ."
}
for rg_w in "5 constant:16" "5 value:16" "defer:16" "create:16" "variable:24" "5 mk:24" "marker:56"; do
    rg_n=${rg_w##*:}; rg_w=${rg_w%:*}
    rg "$rg_w moves here by its record and its body, $rg_n bytes" \
        ": mk create , does> @ ;
$(rg_moves "$rg_w")"  "$rg_n 48  ok
$((rg_n + 8)) 48"
done
rg "a header with a name of 31 characters, and with one of more" \
    '(header-here) : a23456789b23456789c23456789d234 ; (header-here) swap - .
(header-here) : a23456789b23456789c23456789d234xyz ; (header-here) swap - .'  "80  ok
80"
rg "(code,) lays the low bytes of a number, the lowest first" \
    '(code-here) $1122334455667788 5 (code,) dup (code-here) swap - . hex dup l@ . 4 + c@ .'  "5 55667788 44"

# Where each kind of word has its code, its record and its body.
rg "the code and the data of a word of each kind" \
    ': where ( xt -- )  dup in-code? . 8 - @ dup in-data? . @ dup in-data? 100 + . drop ;
: mk create , does> @ ;  5 constant k 6 value u defer d variable v create c 9 mk w
'\'' k where '\'' u where '\'' d where '\'' v where '\'' c where '\'' w where : t ; '\'' t in-code? . :noname ; in-code? .'  \
    "-1 -1 100 -1 -1 100 -1 -1 100 -1 -1 99 -1 -1 99 -1 -1 99 -1 -1"

# Every word there is, from the newest down: its header is in the header region, its
# record and body in the data region and its code in the code region. Each header
# starts, with its chain link, where the one before it ends, so the region holds nothing but headers, and
# behind that of a short word what the word is made of, or the code after its does>. The
# code region holds nothing but code.
# What is between two words is what brings the second to a multiple of 16, and a
# data word has the cell with its record's address in front of its code.
rg_walk='variable bad  variable upper  variable hupper
\ A short word has what it is made of behind the header (docs/Dictionary.md).
: hbody ( nt -- u )
    dup 8 + c@ 31 and 10 + 7 + -8 and + 20 + l@  dup 768 and if 255 and 8 * else drop 0 then ;
: hsize ( nt -- u )  dup hbody swap  8 + c@ 31 and 10 + 7 + -8 and 24 + + ;
: no ( f nt -- )  swap if drop else 1 bad +! ." bad: " dup 10 + swap 8 + c@ 31 and type space then ;
: one ( nt -- )
    dup in-head? over no  dup dup hsize + hupper @ = over no  dup 8 - hupper !
    dup (xt-of) in-code? over no
    dup (nt>code) over + upper @ swap - 0 16 within 2 pick no                ( nt xt )
    over (nt-type) dup 0<> swap 3 <> and if
        8 -  dup @ in-data? 2 pick no
        over (nt-type) 5 7 within if dup @ @ in-data? 2 pick no then
    then
    dup 15 and 0= 2 pick no  upper ! drop ;
: prim ( nt -- )  dup in-head? 0= over no  dup (xt-of) in-code? 0= swap no ;
: walk ( -- )  (code-here) upper !  (header-here) hupper !  (latest@)
    begin dup (nt>code) nip while dup one @ repeat
    upper @ code< @ = .  hupper @ head< @ = .  begin dup while dup prim @ repeat drop  bad @ . ;'
rg "every word of core.fs is in its place, and no byte of code or headers is unaccounted for"  "$rg_walk
walk"  "-1 -1 0"
rg "...and those of the libraries" "$(printf 'require %s.fs\n' disasm ffi fontcore font-vga-8x8 pkg shellutil threads voice)
$rg_walk
walk"  "-1 -1 0"

# The tool that says how much of each region is in use adds the headers up too, and
# stops if they do not come to what their region has.
hw_check "regions: dictsize.fs measures them" \
    "($(printf 'marker -m\n: x ;\n5 constant five\ninclude %s\n' "$REPO_ROOT/tests/bench/dictsize.fs" \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 20 $FORTH 2>&1 \
        | sed -n 's/^[0-9]* words  [0-9]* headers  [0-9]* data  code: [0-9]* code  [0-9]* between  [0-9]* total  [0-9]* strings$/measured/p'))"  "(measured)"

rg "a thread has the same HERE as the REPL" \
    'require threads.fs
variable th  : w here th ! ; '\'' w thread drop join 2drop th @ here = . 1 , '\'' w thread drop join 2drop th @ here = .'  "-1 -1"

rg "a marker puts HERE, the header and the code pointer back" \
    '(code-here) (header-here) here marker m : aa s" x" type ; variable vv 5 , m here = . (header-here) = . (code-here) = .'  "-1 -1 -1"
rg "...and so does the end of a session" \
    '(code-here) (header-here) here : aa s" x" type ; variable vv 5 , -session here - 0<> . (header-here) - 0<> . (code-here) - 0<> .
: gg (regions) @ (code-here) < ; variable gv (code-here) (header-here) here -session : gg (regions) @ (code-here) < ; variable gv here = . (header-here) = . (code-here) = . gg .'  "-1 -1 -1  ok
-1 -1 -1 -1"

# --- a region full -------------------------------------------------------
# Each kind of thing that is laid down, at 33 places in front of the end of the
# region. The limit is moved to where the end should be, and the bytes behind it
# are marked: none of them may change. Then the pointers have to be where they
# were, and the next definition has to work.
rf_pre="$rg_pre
"'variable v1  variable end  code> @ end !  variable dend  data> @ dend !  variable hend  head> @ hend !
variable ch  variable dh  variable hh  variable lt
: note ( -- )  (code-here) ch !  here dh !  (header-here) hh !  (latest@) lt ! ;
: far> ( a -- )  64 $5A fill ;  : far? ( a -- f )  true swap 64 bounds do i c@ $5A = and loop ;
: cset ( n -- )  note  (code-here) + dup code> ! far> ;
: dset ( n -- )  note  here + dup data> ! far> ;
: hset ( n -- )  note  (header-here) + dup head> ! far> ;
: low ( -- a )  code> @ end @ <> if code> @ exit then  data> @ dend @ <> if data> @ exit then  head> @ ;
: ok? ( -- )  low far? 0= 100 +
    (code-here) ch @ = here dh @ = and (header-here) hh @ = and (latest@) lt @ = and +
    end @ code> ! dend @ data> ! hend @ head> ! . ;
: mk create , ;
: foo [ ] 1 drop ;  : short rot v1 @ foo + ;  variable v  5 value u  defer d'
rf() {  # <name> <start of a definition> <what is repeated> <how the limit is set> <message> <first place> [<places>]
    local src="$rf_pre
: many 60 0 do s\" $3\" evaluate loop ; immediate" i out
    for ((i = 0; i < ${7:-33}; i++)); do src+="
$(( $6 + i )) $4 $2 many ;
ok? : t2 dup * ; 3 t2 200 + ."; done
    out=$(run_forth "$src" | sed '/^> /d; s/redefined [^ ]* //g')
    hw_check "regions: $5 in the middle of $1" \
        "$(grep -c "^$5" <<< "$out") $(grep -c '^99 209 ' <<< "$out")"  "${7:-33} ${7:-33}"
}
rf "copies"             ': t'         'rot'                     cset  "code space full"  130
rf "numbers"            ': t'         '$123456789ABCD emit'     cset  "code space full"  130
rf "calls"              ': t'         'foo'                     cset  "code space full"  130
rf "a short word"       ': t'         'short'                   cset  "code space full"  130
rf "variables"          ': t'         'v @ emit 1 v +!'         cset  "code space full"  130
rf "values"             ': t'         'u to u d'                cset  "code space full"  130
rf "branches"           ': t'         'if else then'            cset  "code space full"  130
rf "comparisons"        ': t'         '5 < if then'             cset  "code space full"  130
rf "loops"              ': t'         'do loop'                 cset  "code space full"  130
rf "locals"             ': t {: a :}' 'a to a'                  cset  "code space full"  130
rf "ways out"           ': t'         'exit exit exit'          cset  "code space full"  130
rf "code laid by hand"  ': t ['       '$90 1 (code,)'           cset  "code space full"  10
rf "cells"              ': t ['       '1 ,'                     dset  "data space full"  190
rf "bytes"              ': t ['       '1 c, 2 c, 3 c, 4 c,'                    dset  "data space full"  130
rf "room"               ': t ['       '7 allot'                 dset  "data space full"  190
# A word that makes a header, and one that needs data, from no room at all up to a
# byte too little. A header is refused if it might not fit: room for the longest is
# 80 bytes. A record is refused if 24 bytes are not there.
for rf_w in ':' ':noname' 'marker' '5 constant' '5 value' 'variable' 'create' 'defer' '5 mk'; do
    rf_n=a23456789b23456789c23456789d234; [ "$rf_w" = ':noname' ] && rf_n=''
    rf "the header of: $rf_w"  "$rf_w $rf_n"  'dup'  hset  "dictionary full"  0  80
done
for rf_w in 'marker' '5 constant' '5 value' 'variable' 'create' 'defer' '5 mk'; do
    rf "the record of: $rf_w"  "$rf_w a"  'dup'  dset  "data space full"  0  24
done
rg "the longest header fits in 80 bytes, exactly" \
    '(header-here) 80 + dup head> ! 64 $5A fill
: a23456789b23456789c23456789d234 5 . ; head> @ (header-here) - . a23456789b23456789c23456789d234 head> @ c@ .
: b ;'  "0 5 90  ok
dictionary full"
rg "what just fits does fit" \
    'here 9 + data> ! 1 , 2 c, unused . 3 c,
here 1- c@ . unused . (code-here) 8 + code> ! 1 8 (code,) code> @ (code-here) - . 1 1 (code,)'  "0 data space full
2 0 0 code space full"

# --- what may be run -----------------------------------------------------
# Only the code region holds code, and only it can be executed. A jump into data is
# reported like any other bad address: r holds a return instruction, for
# the architecture it is on, and running it must not come back. The other half of
# the test puts the same instruction in the code region, where it does.
#
# An emulator may let data be run, and qemu-user 6.2 does. Its /proc/self/maps does
# not tell the regions apart either. Both checks want the machine itself.
rx_run() {  # <where r is>  -> the output and the exit status
    { printf '%s\n' "$rg_pre" "$1" 'r execute .( came back)' 'bye' \
        | BASICFORTH_PATH="$FORTH_LIB" timeout 10 $FORTH 2>/dev/null | sed '/^> /d' | tr -d '\n'
      echo " ${PIPESTATUS[1]}"; } 2>/dev/null
}
rx_ret='$c3'; [ "$rg_arch" = x86 ] || rx_ret='$d65f03c0'
rx_code=$(rx_run "(code-here)  $rx_ret 4 (code,)  constant r")
rx_data=$(rx_run "create r $rx_ret ,")
rx_head=$(rx_run "$rx_ret (header-here) 1024 + tuck !  constant r")
hw_check "regions: a return laid by hand in the code region runs"  "$rx_code"  "came back okGoodbye! 0"
if [[ "$FORTH" == *qemu* && "$rx_data" == *"came back"* ]]; then
    printf "  ${YELLOW}SKIP${NC}  regions: data cannot be run (this qemu runs it; natively it is checked)\n"
    printf "  ${YELLOW}SKIP${NC}  regions: headers cannot be run (the same)\n"
else
    hw_check "regions: the same one in data cannot be run"  "$rx_data"  "invalid memory addressGoodbye! 0"
    hw_check "regions: ...nor among the headers"  "$rx_head"  "invalid memory addressGoodbye! 0"
fi
rx_maps='create mb 300 allot  variable lo  variable hi
: num ( c-addr u -- c-addr u n )  0 0 2swap >number 2swap drop ;
: over? ( a -- f )  lo @ hi @ within ;
: line ( c-addr u -- )  num lo !  1 /string  num hi !  1 /string
    code< @ over? if 2dup drop 3 type space then  code> @ 1- over? if 2dup drop 3 type space then
    2 rg @ over? if 2dup drop 3 type space then
    head< @ over? if 2dup drop 3 type space then  head> @ 1- over? if 2dup drop 3 type space then  data< @ over? if 2dup drop 3 type space then
    data> @ 1- over? if 2dup drop 3 type space then  2dup dup 7 - 0 max /string s" [stack]" compare 0= if drop 3 type space else 2drop then ;
: maps s" /proc/self/maps" r/o open-file throw >r
    begin mb 300 r@ read-line throw while mb swap line repeat drop r> close-file drop ; hex'
if [[ "$FORTH" == *qemu* ]]; then
    printf "  ${YELLOW}SKIP${NC}  regions: the kernel's map (this qemu does not tell the regions apart)\n"
else
    rg "the kernel's map: code can be run; strings, headers, data and the stack cannot" \
        "$rx_maps
maps"  "rwx rwx rw- rw- rw- rw- rw- rw-"
fi

# --- reach ---------------------------------------------------------------
# From the last page of the code region: a call and a jump to a primitive and to
# the first word there is, and data of each kind.
rg "a definition at the far end of the code region reaches everything" \
    ': sq dup * ;  variable v 7 v ! 5 value u defer d '\'' sq is d : mk create , does> @ ; 9 mk w
create r (dict-record) allot  create back (dict-record) allot  back (dict-save)
r (dict-save)  code> @ 4096 - r 24 + !  r (dict-restore)
: a depth ; : b sq ; : t 3 b . a . v @ . u . 2 d . w . 6 to u u . 1 v +! v @ . s" abc" type (code-here) code> @ 4096 - > . ;
t (code-here) code> @ 4096 - > .'  "9 0 7 5 4 9 6 8 abc-1 -1"
rg "...and going back leaves it all as it was" \
    'create r (dict-record) allot  create back (dict-record) allot  back (dict-save)
r (dict-save)  code> @ 4096 - r 24 + !  r (dict-restore)
: t 1 ; back (dict-restore) (code-here) code> @ 4096 - < . : t 2 ; t .'  "-1 2"

# ARM64 branches 1 MB at most when there is a condition, so a definition may have
# that much code, on both architectures. e# is how long an empty one is.
rg_long="$rg_pre
: nop8 $([ "$rg_arch" = x86 ] && echo '$9090909090909090' || echo '$d503201fd503201f') ;
"': lay ( n -- )  dup 8 / 0 ?do nop8 8 (code,) loop  7 and nop8 swap (code,) ;
: len ( xt -- u ) (xt>nt) drop (nt>code) nip ;  : e [ 0 lay ] ;  '\'' e len constant e#'
rg_mb=$((1024 * 1024))
assert_result "regions: branches across a definition of nearly 1 MB" "$rg_long
: t if [ $((rg_mb - 200)) lay ] 1 . else 2 . then ; 1 t 0 t
: u begin [ $((rg_mb - 200)) lay ] 1- dup 0= until . ; 3 u"  "1 2  ok
0"
assert_result "regions: a definition of exactly 1 MB" "$rg_long
: t [ $rg_mb e# - lay ] ; t ' t len ."  "$rg_mb"
rg_out=$(run_forth "$rg_long
: old 5 . ;  (code-here) here
: t [ $rg_mb e# - 4 + lay ] ;
here = . (code-here) = . old : t 6 ; t .
:noname [ $rg_mb lay ] ;
: tt 7 ; tt ." | sed '/^> /d')
hw_check "regions: one of more is refused, and leaves nothing behind"  "$rg_out"  "definition too long: t
-1 -1 5 6  ok
definition too long: ;
7  ok"

# =========================================================================
section "Finding A Word"
# =========================================================================
# FIND walks one of 256 chains of headers, which one by a hash of the name, and WORDS
# and the rest walk the list from LATEST. Both have to hold the same headers, whatever
# has been defined, given up or forgotten (docs/Dictionary.md). The ninth cell of the
# region table points to where the chains start.
#
# `same?` counts the headers of the chains that are in the list too, each older than
# the one before it, and says whether that is all of the list and nothing more.
# `chain` is the number of the chain that a word is in. dog and moon are in one, and
# so are cow, blue and pear: the tests that need that check it.
fd_pre=': starts ( -- a )  (regions) 64 + @ ;
: in-list? ( nt -- f )  (latest@) begin dup while 2dup = if 2drop true exit then @ repeat nip ;
: listed ( -- n )  0 (latest@) begin dup while swap 1+ swap @ repeat drop ;
: older ( nt -- nt2 | 0 )  dup 8 - @ tuck u> 0= if drop 0 then ;
: chained ( -- n )  0 256 0 do starts i cells + @
    begin dup while dup in-list? if 1 else 100000 then rot + swap older repeat drop loop ;
: same? ( -- )  chained listed = . ;
: holds? ( nt i -- f )  cells starts + @ begin dup while 2dup = if 2drop true exit then older repeat nip ;
: chain ( "name" -- i )  parse-word (find-nt) 256 0 do dup i holds? if drop i unloop exit then loop drop -1 ;
create nb 64 allot  \ the text of c-addr u, a w and the number: for 5, w5
: named ( n c-addr u -- c-addr2 u2 )  dup >r nb swap move  s>d <# #s [char] w hold #>  nb r@ + swap dup r> + >r move  nb r> ;'
fd() {  # <name> <input> <what it prints, without ok, `redefined x` and the echo>
    hw_check "find: $1"  "[$(run_forth "$fd_pre
$2" | sed '/^> /d; /^\.\.\. /d; s/redefined [^ ]* //g; /^\.\.\. /d; s/ *ok$//' | tr -s '\n ' ' ' | sed 's/^ //; s/ $//')]"  "[$3]"
}
fd "the chains hold what the list holds"  'same?'  "-1"
fd "...with the libraries loaded"  "$(printf 'require %s.fs\n' disasm ffi fontcore font-vga-8x8 pkg shellutil threads voice)
same?"  "-1"
fd "...after words of every kind"  ': a ; :noname 5 ; drop :noname ; drop 5 constant b 6 value c variable d create e defer f
: mk create , does> @ ; 7 mk g marker m
same?'  "-1"
fd "of words with one name the newest is found, with others of the chain between"  'chain dog drop
: dog 1 ; : moon 2 ; chain dog chain moon = . : dog 3 ; : moon 4 ; : dog 5 ; dog . moon . same?'  "-1 5 4 -1"
fd "...and with other chains between"  ': dog 1 ; : cat 2 ; : dog 3 ; : cow 4 ; : cat 5 ; chain dog chain cat = . dog . cat . cow .'  "0 3 5 4"
fd "after a marker the older ones are found again"  ': dog 1 ; : moon 2 ; marker m
: dog 3 ; : moon 4 ; : dog 5 ; dog . moon . m dog . moon . same?'  "5 4 1 2 -1"
fd "...and a name from after it is not"  'marker m : dog 1 ; : moon 2 ; m : moon 3 ; moon . same?
dog'  "3 -1 ? dog"
fd "a word built where a forgotten one was"  'marker m : dog 1 ; m marker m : dog 2 ; dog . m
: dog 3 ; dog . same?
moon'  "2 3 -1 ? moon"
fd "a marker inside another"  ': dog 0 ; marker m1 : dog 1 ; : moon 11 ; marker m2 : dog 2 ; : moon 12 ;
dog . moon . m2 dog . moon . same? m1 dog . same?
moon'  "2 12 1 11 -1 0 -1 ? moon"
fd "600 words, in most of the chains, and a marker"  ': w7 -1 ; : w300 -2 ;  marker m0
: defs ( -- )  600 0 do i s" : " named evaluate i postpone literal postpone ; loop ;
: sum ( -- n )  0 600 0 do i s" " named evaluate + loop ;
marker m defs same? sum . m same? w7 . w300 . defs sum . same? m0 same? w7 .
w8'  "-1 179700 -1 -1 -2 179700 -1 -1 -1 ? w8"
fd "...and the end of a session"  ': dog 1 ; : moon 2 ; -session (regions) 64 + @ 0<> .
dog
moon
: dog 3 ; dog .'  "-1 ? dog ? moon 3"
fd "...which leaves the chains whole"  '(session-mark!) : dog 1 ; : moon 2 ; : a ; : b ; : c ; (session-restore) same? : dog 3 ; same? dog .
moon'  "-1 -1 3 ? moon"
# A fault goes back to the last prompt, and there these words were still defined.
fd "a fault right after the end of a session brings its words back"  '(session-mark!)
: dog 1 ; : moon 2 ; : dog 3 ;
(session-restore) same? 0 @
dog . moon . same?'  "-1 invalid memory address 3 2 -1"
fd "a definition that is given up"  ': dog 1 ;
: dog 2 nosuch ;
dog . same?
: moon nosuch ;
moon
same?'  "? nosuch 1 -1 ? nosuch ? moon -1"
fd "...on a later line"  ': dog 1 ;
: dog 2
nosuch ;
dog . same? : moon 5 ; moon .'  "? nosuch 1 -1 5"
fd "...by a throw, by a fault and by an if with no then"  ': dog 1 ;
: dog [ 5 throw ] ;
dog .
: dog [ 0 @ ] ;
dog .
: dog if ;
dog . same?'  "uncaught exception: 5 1 invalid memory address 1 unresolved control flow: dog 1 -1"
fd "a word that is being defined finds the older one"  ': dog 1 ; : dog dog 10 + ; : dog dog 100 + ; dog .'  "111"
fd "...and not itself"  ': dog dog ;
dog'  "? dog ? dog"
fd "...while it is in its chain already"  ': dog 1 ; : dog [ same? s" dog" find drop execute . ] 2 ; dog .'  "-1 1 2"
fd "the case of a letter does not matter"  ': DoG 1 ; : mOOn 2 ; dog . DOG . Moon . MOON . 5 DUP + . 5 dUp + . chain DOG chain moon = .'  "1 1 2 2 10 10 -1"
fd "only that of A to Z: the hash takes [ and { for one, and FIND does not"  ': a[ 1 ; : a{ 2 ; a[ . A{ . chain a[ chain a{ = . : b[ 3 ;
b{'  "1 2 -1 ? b{"
fd "a name in a chain with others, and it is not there"  ': cow 1 ; : blue 2 ; chain cow chain blue = .
pear
cow . blue .'  "-1 ? pear 1 2"
fd "2000 names that are no words"  ': t 0 2000 0 do i s" ~" named find 0= if 2drop 1+ else drop then loop . ; t'  "2000"
fd "a name of 31 characters, and a longer one, which is kept as 31"  ': a23456789b23456789c23456789d234xyz 5 ; a23456789b23456789c23456789d234 .
a23456789b23456789c23456789d234xyz'  "5 ? a23456789b23456789c23456789d234xyz"
fd "no name is longer than that, so FIND does not look at one"  '0 5000 find . . . 0 -1 find . . .'  "0 5000 0 0 -1 0"
fd "an empty name is no word, though a :noname has one"  ':noname 5 ; drop s" " find . 2drop s" " (find-meta) . 2drop 2drop s" " (find-nt) (latest@) = .'  "0 -1 -1"
fd "what takes a name goes by the same word, before a marker and after it"  '5 value v defer d : one 1 ; marker m
: one 2 ; 6 value v defer d
: all  s" one" find drop execute . s" '"'"' one execute ." evaluate s" : t ['"'"'] one execute . ; t : p postpone one ; immediate : t p . ; t" evaluate
    s" '"'"' one is d action-of d execute . 7 to v v ." evaluate ; all
m
v . '"'"' one execute . : t ['"'"'] one execute . ; t : p postpone one ; immediate : t p . ; t
'"'"' one is d d . 8 to v v . s" one" find . execute .'  "2 2 2 2 2 7 5 1 1 1 1 8 -1 1"
# A worker thread has no LATEST of its own, and the chains are not reached through one.
fd "a worker thread finds a word, and does not find a name that is none"  'require threads.fs
variable r1 variable r2
: w s" dup" find r1 ! drop s" nosuchword" find r2 ! 2drop ;
: go s" w" find drop thread throw join throw throw r1 @ . r2 @ . ;
go'  "-1 0"
fd_words=$(run_forth ': zz1 ; : zz2 ; : zz1 ; :noname ; drop : ZZ3 ;
words' | sed -n '/^zz3/s/ *ok$//p')
hw_check "find: words lists the newest first, the shadowed ones too"  "[${fd_words:0:29}]"  "[zz3 zz1 zz2 zz1 (mod-src1!) w]"
fd_names=$(run_forth ': zz1 ; : zz2 ; : zz1 ; :noname ; drop : ZZ3 ; marker m
: names ( nt -- )  begin dup while dup 8 + c@ 31 and ?dup if over 10 + swap type space then @ repeat drop ;
(latest@) @ @ names' | sed -n '/^zz3/s/ *ok$//p')
hw_check "find: ...and that is what the list from LATEST holds, all of it" \
    "$([ "$fd_words" = "$fd_names" ] && echo same) $([ "$(wc -w <<< "$fd_words")" -gt 1000 ] && echo long)"  "same long"

# =========================================================================
section "Data Stack: Too Few Items"
# =========================================================================
# Every primitive that takes items, with every number of them short of what it
# needs, typed and from a definition. Each has to report a stack underflow, and
# memory has to be as it was: what a word stores comes after it has all its items.
# The operands are such that the word would do no harm if it did run.
# Written as: word|operands, the last on top. ' x is one operand.
us_words=("dup|1" "drop|1" "swap|1 2" "over|1 2" "rot|1 2 3" "-rot|1 2 3" "nip|1 2" "tuck|1 2" "2dup|1 2" "2drop|1 2" "?dup|1"
    "+|1 2" "-|1 2" "*|1 2" "/mod|7 2" "/mod|7 0" "negate|1" "1+|1" "1-|1" "abs|1" "min|1 2" "max|1 2" "invert|1" "2/|1"
    "and|1 2" "or|1 2" "xor|1 2" "lshift|1 2" "rshift|1 2" "popcount|1" "s>d|1" "um*|1 2" "m*|1 2" "um/mod|1 0 2" "um/mod|1 1 2"
    "um/mod|1 1 0" "sm/rem|1 0 2" "sm/rem|1 0 0" "fm/mod|1 0 2" "fm/mod|1 0 0" "=|1 2" "<>|1 2" "<|1 2" ">|1 2" "<=|1 2" ">=|1 2"
    "u<|1 2" "u<=|1 2" "u>=|1 2" "0=|1" "0<>|1" "0<|1" "0>|1" "@|b" "c@|b" "w@|b" "l@|b" "2@|b" "(acq@)|b"
    "!|5 b" "c!|5 b" "w!|5 b" "l!|5 b" "+!|5 b" "2!|5 6 b" "fill32|5 b 2" "fill|b 9 65" "move|b b 9" "cmove|b b 9" "cmove>|b b 9" ",|5" "c,|5" "allot|8" "(str,)|b 1" "(str-room)|1"
    "pick|7 8 1" "pick|7 0" "roll|7 8 9 2" "roll|7 0" "emit|65" ".|1" "type|b 1" "at-xy|0 0" "ms|0" "(attr!)|0" "#|5 0" "#s|5 0"
    ">f32|1 2" "number|b 1" "find|b 1" "(find-meta)|b 1" "parse|32" "accept|b 5" "execute|' np" "catch|' np" "throw|3" "evaluate|b 0"
    "(evaluate-lines)|b 0" "included|b 1" "compile,|' np" ">body|' b" "defer@|' d" "defer!|' np ' d" "arg|0" "bye-code|9"
    "write-file|b 1 99" "open-file|b 1 0" "create-file|b 1 0" "close-file|99" "read-file|b 1 99" "(getdents)|99 b 1" "file-size|99"
    "rename-file|b 1 b 1" "delete-file|b 1" "reposition-file|0 0 99" "getenv|b 1" "chdir|b 1" "(exec?)|b 1" "(source-path)|0"
    "(mmap-anon)|4096" "(munmap)|0 0" "(prot-none)|0 0" "(ioctl)|99 0 0" "(mmap-dev)|99 0 0" "(system)|b 0" "(popen)|b 0 0"
    "(pclose)|99" "(dict-save)|b" "(hook!)|0 9" "(dlopen)|b" "(dlsym)|0 b" "(ccall)|1 2 2 0" "(ccall)|0 0" "(ccallf)|1 2 1 1 0"
    "(ccallf)|0 0 0" "(ccallf>f)|1 2 0 2 0" "(lframe)|1 2 2" "(local@)|0" "(local!)|5 0" "(loc-add)|b 1" "(compile-name)|0"
    "(code,)|5 1" "(lframe,)|0 0" "restore-input|0 0 0 0 0 0 0 0 0 0 0 11" "restore-input|0 0 2")
us_cases=0
us_src="variable h  create b 32 allot  b 32 170 fill  defer d  : np ;  ' np is d
: same ( -- )  depth 4 0 do b i cells + @ -6148914691236517206 xor or loop here h @ xor or if .\" CHANGED \" then ;"
us_try() {  # <operands and word>
    us_src="$us_src
here h !
$1 .\" not caught: $1 \"
same"
    us_cases=$((us_cases + 1))
}
for us_w in "${us_words[@]}"; do
    us_name="${us_w%%|*}"; us_ops=(); us_tick=
    for us_op in ${us_w#*|}; do
        if [ "$us_op" = "'" ]; then us_tick="' "; else us_ops+=("$us_tick$us_op"); us_tick=; fi
    done
    us_src="$us_src
: t $us_name ;"
    for ((us_n = 0; us_n < ${#us_ops[@]}; us_n++)); do
        # the ones on top are what is there: they lead the word furthest
        us_in="${us_ops[*]:${#us_ops[@]}-us_n}"
        us_try "$us_in $us_name"
        us_try "$us_in t"
    done
done
# These six only in a definition. What they take and what `to` and `is` take.
us_src="$us_src
0 value u
: t1 >r r> drop ;  : t2 2>r 2r> 2drop ;  : t3 to u ;  : t4 is d ;  : t5 if then ;  : t6 0= if then ;  : t7 5 < if then ;
: t8 < if then ;  : t9 do loop ;  : t10 ?do loop ;  : t11 9 0 do +loop ;  : t12 {: x :} ;  : t13 {: x y | z :} ;  : t14 0 {: x :} to x ;
: t15 begin until ;  : t16 case 1 of endof endcase ;  : t17 4 + ;  : t18 3 * ;  : t19 6 and ;  : t20 2 lshift ;  : t21 5 = ;
: t22 b ! ;  : t23 b +! ;  : t24 b c! ;  : t25 2 pick ;  : t26 0 pick ;  : t27 b 2! ;  : t28 4 - ;"
for us_w in t1 t2 "1 t2" t3 t4 t5 t6 t7 t8 "1 t8" t9 "1 t9" t10 "1 t10" t11 t12 t13 "1 t13" t14 t15 t16 t17 t18 t19 t20 t21 \
        t22 t23 t24 t25 "1 t25" "1 2 t25" t26 t27 "1 t27" t28 "to u" "is d" "constant k" "value k"; do
    us_try "$us_w"
done
us_out=$(run_forth "$us_src
u . action-of d ' np = ." | sed '/^> /d; /^\.\.\. /d')
hw_check "too few items is a stack underflow, and changes no memory: $us_cases cases" \
    "$(grep -c '^stack underflow$' <<< "$us_out") of $us_cases, $(grep -o 'not caught: .*\|CHANGED.*\|^?.*' <<< "$us_out" | sort | uniq -c | tr -s '\n ' ' ')$(tail -n 1 <<< "$us_out")" \
    "$us_cases of $us_cases, 0 -1  ok"

# =========================================================================
section "Data Stack: Its Ends"
# =========================================================================
# The top of the stack and the rest of it need not be kept in the same place, and
# nothing, one item and two are where that shows. Each word that gives back a stack
# of some depth is tried there.
ds() {
    local out; out=$(run_forth "$2" | sed '/^> /d; /^>$/d; /^\.\.\. /d; s/ *ok$//' | tr -s ' \n' ' ' | sed 's/^ //; s/ $//')
    if [ "$out" = "$3" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Input:    %s\n    Expected: %s\n    Got:      %s\n" \
            "$1" "$2" "$3" "$out"; ((failed++))
    fi
}
ds "data stack: depth and .s of nothing, one, two and five" \
    'depth . .s 7 depth . .s 8 depth . .s 1 2 3 .s depth .' \
    '0 <0> 1 <1> 7 2 <2> 7 8 <5> 7 8 1 2 3 5'
ds "data stack: ...and from a definition" \
    ': s depth . .s ; : t s 7 s 8 s ; t s drop s drop s' \
    '0 <0> 1 <1> 7 2 <2> 7 8 2 <2> 7 8 1 <1> 7 0 <0>'
ds "data stack: .s changes nothing" \
    '7 .s .s drop .s 1 2 .s + .s' \
    '<1> 7 <1> 7 <0> <2> 1 2 <1> 3'
ds "data stack: pick at every depth of one, two and four items" \
    '7 0 pick .s 2drop 7 8 0 pick . 1 pick . .s 2drop 1 2 3 4 0 pick . 1 pick . 2 pick . 3 pick . .s' \
    '<2> 7 7 8 7 <2> 7 8 4 3 2 1 <4> 1 2 3 4'
ds "data stack: roll at every depth of one, two and four items" \
    '7 0 roll .s 8 0 roll .s 1 roll .s 2drop 1 2 3 4 0 roll .s 1 roll .s 2 roll .s 3 roll .s' \
    '<1> 7 <2> 7 8 <2> 8 7 <4> 1 2 3 4 <4> 1 2 4 3 <4> 1 4 3 2 <4> 4 3 2 1'
ds "data stack: a pick or a roll one too deep" \
    '7 8 2 pick
.s 7 8 2 roll
.s' \
    'stack underflow <0> stack underflow <0>'
# There is room for 1024 items. 1023 and one more are all right, and 1024 and one
# more are not.
ds "data stack: one more than there is room for: 5" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full 5 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: 300000" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full 300000 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: dup" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full dup 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: over" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full over 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: depth" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full depth 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: (cur-src)" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full (cur-src) 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: b @" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full b @ 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: b" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full b 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: val" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full val 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: cre" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full cre 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: 2 pick" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full 2 pick 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: 0 pick" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full 0 pick 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: f" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full f 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: r@" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full >r r@ r@ [ ] r> drop 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    'stack overflow 0'
ds "data stack: one more than there is room for: i" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full 1 0 [ ] do i loop 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    'stack overflow 0'
ds "data stack: one more than there is room for: x" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full {: x :} x x 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: one more than there is room for: tuck" \
    '5 value val variable b create cre 5 , : f 5 ; : full 0 do i loop ; : t full tuck 2drop 2drop ; 1023 t depth . 0 1020 0 ?do + loop drop 1024 t
depth .' \
    '1020 stack overflow 0'
ds "data stack: two more than there is room for: 2dup" \
    ': full 0 do i loop ; : t full 2dup 2drop 2drop 2drop ; 1022 t depth . 1023 t
depth .' \
    '1018 stack overflow 0'

# CATCH gives back the depth, and what the word it ran did not touch.
ds "data stack: catch with nothing, one item and two under it" \
    ': f 5 throw ; '\'' f catch .s drop 7 '\'' f catch .s 2drop 7 8 '\'' f catch .s' \
    '<1> 5 <2> 7 5 <3> 7 8 5'
ds "data stack: ...when the word leaves items behind" \
    ': f 1 2 3 5 throw ; '\'' f catch .s drop 7 '\'' f catch .s 2drop 7 8 '\'' f catch .s' \
    '<1> 5 <2> 7 5 <3> 7 8 5'
ds "data stack: ...from deep inside, and in a definition" \
    ': f 1 2 5 throw ; : g 3 4 f ; : h 7 8 ['\''] g catch ; h .s : k ['\''] g catch ; 2drop k .s' \
    '<3> 7 8 5 <2> 7 5'
ds "data stack: ...when the word returns" \
    ': f 1 2 ; : g ; 7 8 '\'' f catch .s 2drop 2drop 7 8 '\'' g catch .s' \
    '<5> 7 8 1 2 0 <4> 7 7 8 0'
ds "data stack: ...when the word took items: the depth comes back" \
    ': f 2drop 5 throw ; 6 7 8 '\'' f catch . depth . 2drop .' \
    '5 3 6'
ds "data stack: ...when the word is throw itself, and nothing is put on the stack first" \
    ': f ['\''] throw catch ; 8 f .s 2drop 7 8 f .s 2drop drop 7 8 '\'' throw catch .s' \
    '<2> 8 8 <3> 7 8 8 <3> 7 8 8'
ds "data stack: ...one catch in another" \
    ': f 9 5 throw ; : g ['\''] f catch 1 6 throw ; 7 8 '\'' g catch .s' \
    '<3> 7 8 6'
ds "data stack: ...an abort, and a throw of 0" \
    ': f 1 abort ; : g 0 throw 3 ; 7 8 '\'' f catch .s drop '\'' g catch .s' \
    '<3> 7 8 -1 <4> 7 8 3 0'
ds "data stack: ...an error in evaluated text" \
    ': f s" 1 2 nosuchword" evaluate ; 7 8 '\'' f catch .s' \
    '? nosuchword <3> 7 8 -260'
ds "data stack: ...with locals" \
    ': f {: a b :} a b 5 throw ; : g {: a b :} a b 9 ['\''] f catch . . . . a b ; 7 8 g .s' \
    '5 9 8 7 <2> 7 8'
ds "data stack: a throw that nothing catches leaves nothing" \
    '7 8 9 5 throw
.s 7 .s' \
    'uncaught exception: 5 <0> <1> 7'

# A definition that is given up leaves the stack as `:` found it.
ds "data stack: a definition given up, with nothing, one item and two: nosuchword" \
    ': t nosuchword
.s 7 : t nosuchword
.s 8 : t nosuchword
.s' \
    '? nosuchword <0> ? nosuchword <1> 7 ? nosuchword <2> 7 8'
ds "data stack: a definition given up, with nothing, one item and two: if nosuchword" \
    ': t if nosuchword
.s 7 : t if nosuchword
.s 8 : t if nosuchword
.s' \
    '? nosuchword <0> ? nosuchword <1> 7 ? nosuchword <2> 7 8'
ds "data stack: a definition given up, with nothing, one item and two: then" \
    ': t then
.s 7 : t then
.s 8 : t then
.s' \
    'mismatched control flow: then <0> mismatched control flow: then <1> 7 mismatched control flow: then <2> 7 8'
ds "data stack: a definition given up, with nothing, one item and two: 5 6 [ 1 2 ] nosuchword" \
    ': t 5 6 [ 1 2 ] nosuchword
.s 7 : t 5 6 [ 1 2 ] nosuchword
.s 8 : t 5 6 [ 1 2 ] nosuchword
.s' \
    '? nosuchword <0> ? nosuchword <1> 7 ? nosuchword <2> 7 8'
ds "data stack: a definition given up, with nothing, one item and two: begin if 1 do nosuchword" \
    ': t begin if 1 do nosuchword
.s 7 : t begin if 1 do nosuchword
.s 8 : t begin if 1 do nosuchword
.s' \
    '? nosuchword <0> ? nosuchword <1> 7 ? nosuchword <2> 7 8'
ds "data stack: a definition given up, with nothing, one item and two: if ;" \
    ': t if ;
.s 7 : t if ;
.s 8 : t if ;
.s' \
    'unresolved control flow: t <0> unresolved control flow: t <1> 7 unresolved control flow: t <2> 7 8'
ds "data stack: ...a :noname, whose xt is left" \
    '7 8 :noname nosuchword
depth . drop . .' \
    '? nosuchword 3 8 7'
ds "data stack: ...in evaluated text" \
    '7 8 : f s" : t if nosuchword" evaluate ; '\'' f catch .s' \
    '? nosuchword <3> 7 8 -260'
ds "data stack: a stack fault in a definition, and in what it calls" \
    ': f drop drop drop ; : g 1 2 f 3 ; 9 g .s drop g
.s 7 .s' \
    '<1> 3 stack underflow <0> <1> 7'
ds "data stack: ...and in a definition that is open" \
    '7 : k [ drop drop ]
.s 7 .s' \
    'stack underflow <0> <1> 7'
ds "data stack: ...one that took what was there: the depth comes back" \
    '7 8 : t literal literal nosuchword
depth . 2drop 7 : t literal nosuchword
depth .' \
    '? nosuchword 2 ? nosuchword 1'

# Words that move many items at once.
ds "data stack: save-input leaves 12 cells on what was there" \
    '7 8 save-input depth . . 2drop 2drop 2drop 2drop 2drop drop .s' \
    '14 11 <2> 7 8'
ds "data stack: restore-input goes back, with items under it" \
    'variable n 7 8 save-input 1 n +! n @ 3 < [if] restore-input [else] 2drop 2drop 2drop 2drop 2drop 2drop [then] .s' \
    '<3> 7 8 -1'
ds "data stack: restore-input from another source takes them all" \
    ': other save-input ; 7 8 s" other" evaluate restore-input . .s' \
    '-1 <2> 7 8'
ds "data stack: locals: none, one, two, and items under them" \
    ': a {: | z :} z ; : b {: x :} x ; : c {: x y :} y x ; : e {: x y | z :} x y + to z z ; 9 a .s 2drop 9 7 b .s 2drop 9 7 8 c .s 2drop drop 9 7 8 e .s' \
    '<2> 9 0 <2> 9 7 <3> 9 8 7 <2> 9 15'
ds "data stack: (lframe) and (lunframe)" \
    '9 7 8 2 (lframe) .s 0 (local@) 1 (local@) .s 5 0 (local!) 0 (local@) . 2 (lunframe) .s (lp@) (lp0@) = .' \
    '<1> 9 <3> 9 7 8 5 <3> 9 7 8 -1'
ds "data stack: loops take their two, and +loop its one" \
    ': a do i . loop ; : b ?do i . loop ; : c 0 do i . 2 +loop ; 9 3 0 a .s 0 0 b .s 3 1 b .s 5 c .s drop 1 0 a .s 1 1 a .s' \
    '0 1 2 <1> 9 <1> 9 1 2 <1> 9 0 2 4 <1> 9 0 <0> <0>'
ds "data stack: a flag comes off, and what is under it stays" \
    ': a if 1 else 2 then ; : b 0= if 1 else 2 then ; : c 5 < if 1 else 2 then ; : e < if 1 else 2 then ; 9 0 a .s 2drop 9 0 b .s 2drop 9 4 c .s 2drop 9 1 2 e .s 2drop 1 a .s' \
    '<2> 9 2 <2> 9 1 <2> 9 1 <2> 9 1 <1> 1'
ds "data stack: data words, with items under them" \
    '9 7 constant k 8 value u .s create cr1 5 , .s 6 to u k u + . .s :noname 3 ; execute .s' \
    '<1> 9 <1> 9 13 <1> 9 <2> 9 3'
ds "data stack: does> with items under it" \
    ': mk create , does> @ + ; 9 5 mk five .s 1 five .s : t five five ; t .s' \
    '<1> 9 <2> 9 6 <2> 9 16'
ds "data stack: a deferred word, with none, one and two items" \
    'defer d : t d ; '\'' depth is d d t .s drop '\'' dup is d t .s '\'' + is d d .s' \
    '<2> 0 1 <2> 0 0 <1> 0'
ds "data stack: a word worked out while compiling keeps what is there" \
    '7 8 : t 1 2 swap 3 rot 2dup 2drop drop ; .s t .s' \
    '<2> 7 8 <4> 7 8 1 3'
ds "data stack: ...with one item, and with none" \
    '7 : t 1 2 + dup drop ; .s drop : u 5 drop 6 7 nip ; .s t u .s' \
    '<1> 7 <0> <2> 3 7'
ds "data stack: roll, over and tuck, with nothing under theirs" \
    '1 2 tuck .s 2drop drop 1 2 over .s 2drop drop 1 2 3 rot .s 2 roll .s' \
    '<3> 2 1 2 <3> 1 2 1 <3> 2 3 1 <3> 3 1 2'
ds "data stack: -rot, typed, from a definition, and worked out while compiling" \
    '1 2 3 -rot .s 2drop drop : t -rot ; 9 4 5 6 t .s 2drop 2drop : u 7 8 9 -rot ; u .s 2drop drop : v 8 9 -rot ; 7 v .s' \
    '<3> 3 1 2 <4> 9 6 4 5 <3> 9 7 8 <3> 9 7 8'
ds "data stack: the return stack and back, with nothing left between" \
    ': a >r depth r> ; : b 2>r depth 2r> ; : c 2>r 2r@ 2r> ; 7 a .s 2drop 7 8 b .s 2drop drop 7 8 c .s' \
    '<2> 0 7 <3> 0 7 8 <4> 7 8 7 8'

# A call into C takes its numbers from the stack and leaves one.
ds "data stack: a call into C with no argument, with nothing, one item and two under it" \
    'require ffi.fs
: fn ( addr u -- f )  s" libc.so.6" dlopen -rot dlsym ;  : pid s" getppid" fn 0 swap (ccall) 0> ; pid .s 7 pid .s 7 8 pid .s' \
    '<1> -1 <3> -1 7 -1 <6> -1 7 -1 7 8 -1'
ds "data stack: ...with one argument, and with two" \
    'require ffi.fs
: fn ( addr u -- f )  s" libc.so.6" dlopen -rot dlsym ;  : a -42 1 s" labs" fn (ccall) ; : b 7 8 -9 1 s" labs" fn (ccall) ; a .s drop 7 a .s 2drop b .s : e s" 77z" drop 0 2 s" atol" fn (ccall) ; e .s' \
    '<1> 42 <2> 7 42 <3> 7 8 9 <4> 7 8 9 77'
ds "data stack: ...with three, and with six" \
    'require ffi.fs
: fn ( addr u -- f )  s" libc.so.6" dlopen -rot dlsym ;  create m 6 cells allot
: a 7 m 65 3 3 s" memset" fn (ccall) drop ; a .s m c@ m 2 + c@ m 3 + c@ .s 2drop 2drop
create f1 37 c, 108 c, 100 c, 37 c, 108 c, 100 c, 37 c, 108 c, 100 c, 0 c,
: g 9 pad 40 f1 11 22 33 6 s" snprintf" fn (ccall) ; g .s pad 6 type' \
    '<1> 7 <4> 7 65 65 0 <2> 9 6 112233'
ds "data stack: ...with too few: nothing is called" \
    'require ffi.fs
: fn ( addr u -- f )  s" libc.so.6" dlopen -rot dlsym ;  create m 6 cells allot m 48 7 fill : a 65 3 3 s" memset" fn (ccall) ; a
.s m c@ . 1 s" labs" fn (ccall)
.s' \
    'stack underflow <0> 7 stack underflow <0>'

# A worker has a stack of its own, which starts empty.
ds "data stack: a worker with nothing, one item and two" \
    'require threads.fs
variable r1 variable r2 variable r3 : w depth r1 ! 7 depth r2 ! dup 8 depth r3 ! 10 * + + r1 +! ; 5 6 '\'' w thread drop join .s 2drop r1 @ . r2 @ . r3 @ .' \
    '<4> 5 6 0 0 94 1 3'
ds "data stack: ...catch and throw with nothing under them, and two" \
    'require threads.fs
variable r1 variable r2 variable r3 : f 1 2 3 5 throw ; : w ['\''] f catch r1 ! depth r2 ! 7 8 ['\''] f catch 100 * swap 10 * + + r3 ! ; 5 6 '\'' w thread drop join .s 2drop r1 @ . r2 @ . r3 @ .' \
    '<4> 5 6 0 0 5 0 587'
ds "data stack: ...pick, roll and locals" \
    'require threads.fs
variable r1 variable r2 variable r3 : k {: a b :} b a ; : w 1 2 3 2 pick 100 * r1 ! 2 roll 10 * + + r2 ! 7 8 k 10 * + r3 ! ; 5 6 '\'' w thread drop join .s 2drop r1 @ . r2 @ . r3 @ .' \
    '<4> 5 6 0 0 100 15 78'

# A fault in a worker ends the worker, at the instruction that ran short of items.
ds "data stack: a worker with too few items, and two under main's" \
    'require threads.fs
: w 7 drop ." before " drop ." after " ; 5 6 '\'' w thread drop join .s' \
    'before stack underflow <4> 5 6 -4 0'

# =========================================================================
section "Memory Faults"
# =========================================================================
# A bad address and a full return stack are reported, and end where a stack
# underflow ends. mf runs lines and joins the answers with |, without the lines
# typed and without " ok", and ends with the exit status.
mf_run() {  # <lines> [args for BasicForth]
    local in="$1"; shift
    { printf '%s\n' "$in" | (ulimit -c 0; BASICFORTH_PATH="$FORTH_LIB" timeout 30 $FORTH "$@" 2>/dev/null)
      printf '\nexit %s\n' "$?"; } 2>/dev/null \
        | sed '/^> /d; /^>$/d; /^\.\.\. /d; s/ *ok$//; /^$/d' | paste -sd '|'
}
mf() {
    local out; out=$(mf_run "$2")
    if [ "$out" = "$3" ]; then
        printf "  ${GREEN}PASS${NC}  %s\n" "$1"; ((passed++))
    else
        printf "  ${RED}FAIL${NC}  %s\n    Input:    %s\n    Expected: %s\n    Got:      %s\n" \
            "$1" "$2" "$3" "$out"; ((failed++))
    fi
}
mf_bad="invalid memory address"
mf_rs="return stack overflow"
# Each twice, then something that works, an underflow, and something that works.
mf_twice() {  # <name> <definitions> <line> <message>
    mf "fault: $1, twice, and the session goes on" ": kept 77 ;
$2
$3
$3
1 2 + . kept .
drop
depth . kept ." "$4|$4|3 77|stack underflow|0 77|exit 0"
}
while IFS=';' read -r mf_line; do
    mf_twice "$mf_line" "" "$mf_line" "$mf_bad"
done <<'EOF'
0 @
0 c@
1 0 !
1 0 c!
0 2@
-1 @
1 62 lshift @
0 execute
4 execute
1 40 lshift execute
0 10 evaluate
0 here 8 move
EOF
mf_twice "a fetch in a definition"        ': t 0 @ ;'                  't'  "$mf_bad"
mf_twice "a store in a definition"        ': t 5 0 ! ;'                't'  "$mf_bad"
mf_twice "a return to a number"           ': t 5 >r ;'                 't'  "$mf_bad"
mf_twice "...with another under it"       ': t 5 >r 6 >r ;'            't'  "$mf_bad"
mf_twice "...or zeros"                    ': t 0 >r 0 >r ;'            't'  "$mf_bad"
mf_twice "exit out of a loop"             ': t 10 0 do i 5 = if exit then loop ;'  't'  "$mf_bad"
mf_twice "a return stack popped too far"  ': t begin r> drop again ;'  't'  "$mf_bad"
mf_twice "a full return stack"            ': t 1 2 begin dup >r again ;'  't'  "$mf_rs"
mf_twice "recursion with no end"          ': t recurse 1+ ;'           't'  "$mf_rs"
mf_twice "...by way of evaluate"          'create s 116 c, 32 c, : t s 1 evaluate ;'  't'  "$mf_rs"
mf_twice "a page that may not be read"    'require threads.fs create b 12288 allot : p b 4095 + -4096 and ; p 4096 (prot-none) drop'  'p @'  "$mf_bad"
mf_twice "...nor run"                     'require threads.fs create b 12288 allot : p b 4095 + -4096 and ; p 4096 (prot-none) drop'  'p execute'  "$mf_bad"
mf_twice "a C function at 0"              'require ffi.fs'             '0 0 (ccall)'  "$mf_bad"
# The end of the stack is where the process has it, not where it was here.
mf_small=$(ulimit -s 512; mf_run ': t 1 2 begin dup >r again ; t
1 2 + .')
hw_check "fault: a return stack of another size"  "$mf_small"  "$mf_rs|3|exit 0"

# The same thing with an underflow and with each new fault, everywhere a word can
# run. What comes out has to be the same but for the message.
mf_dir="$(mktemp -d)"
mf_same() {  # <name> <lines, where f faults> [script]
    local want="" got line ok=1 lines="${2//l.fs/$mf_dir/l.fs}"
    for line in 'begin drop again|stack underflow' "0 @|$mf_bad" "0 execute|$mf_bad" \
                "1 2 begin dup >r again|$mf_rs" "recurse 1+|$mf_rs"; do
        printf ': f %s ;\n%s\n' "${line%%|*}" "${3:-}" > "$mf_dir/s.fs"
        printf ': g 3 ;\n5 .\nf\n6 .\n' > "$mf_dir/l.fs"
        if [ -n "${3:-}" ]; then got=$(mf_run "$lines" "$mf_dir/s.fs")
        else got=$(mf_run ": f ${line%%|*} ;
$lines"); fi
        case "$got" in *"${line##*|}"*) ;; *) ok="" ;; esac
        got="${got//${line##*|}/MSG}"
        [ -z "$want" ] && want="$got"
        [ "$got" = "$want" ] || ok=""
        [ -n "$ok" ] || { printf "  ${RED}FAIL${NC}  fault: as an underflow does: %s\n    With:         %s\n    Expected:     %s\n    Got:          %s\n" \
                              "$1" "$line" "$want" "$got"; ((failed++)); return; }
    done
    printf "  ${GREEN}PASS${NC}  fault: as an underflow does: %s\n" "$1"; ((passed++))
}
mf_same "at the prompt, with a line to finish"  '1 2 f 7 .
.s depth .'
mf_same "after output on the line"         ': t ." some" f ." more" ; t
9 .'
mf_same "with output saved up"             ': t buffered ." some" f ." more" ; t
9 .'
mf_same "inside a definition left open"    ': kept 4 ; : broken 5 [ f ] ;
broken
kept . : after 6 ; after .'
mf_same "...begun on an earlier line"      ': broken 5
[ f
broken
: after 6 ; after .'
mf_same "inside catch"                     "' f catch 8 .
9 . : t ['] f catch . 7 . ; t
9 . : u 5 throw ; ' u catch ."
mf_same "inside evaluate"                  's" f 8 ." evaluate 9 .
9 . source-id .'
mf_same "inside a word with locals"        ': t {: a b :} f a b + ; 1 2 t
: k {: a :} a ; 4 k . (lp@) (lp0@) = .'
mf_same "in a file being loaded, and loaded again"  'include l.fs
8 . g . source-id .
include l.fs
8 . 1 2 + .'
mf_same "in a script"                      '8 .'  '5 .
f
6 .'
mf_same "...from a definition, inside catch"  '8 .'  ": t ['] f catch 6 . ; t"
export BASICFORTH_SESSION=1
mf_same "...with a session to go on to"    '8 .'  '5 .
f
6 .'
unset BASICFORTH_SESSION
rm -rf "$mf_dir"

# What is not Forth is not recovered: a C function given a bad pointer, and one
# that calls a bad address itself.
mf "fault: in a C function it ends the process" 'require ffi.fs
: fn ( addr u -- f )  s" libc.so.6" dlopen -rot dlsym ;
create m 65 c, 66 c, 0 c, m 1 s" strlen" fn (ccall) .
0 1 s" strlen" fn (ccall) .
1 2 + .'  "2|exit 139"
mf "fault: ...and when C jumps to 0" 'require ffi.fs
: fn ( addr u -- f )  s" libc.so.6" dlopen -rot dlsym ;
create m 32 allot  m 4 8 0 4 s" qsort" fn (ccall) .
1 2 + .'  "exit 139"

# The prompt runs a hook before it reads a line. If that faults, going back to the
# prompt would go on for ever.
export BASICFORTH_SESSION=1
mf "fault: a prompt that cannot run ends the process" ": bad 0 @ ; ' bad 2 (hook!)
1 2 + ."  "$mf_bad|exit 139"
unset BASICFORTH_SESSION

# A worker has stacks of its own. What it faults on ends it, and JOIN gives the
# code: -9, -5, -4 and -3.
mf_w() {  # <name> <definition of w> <message> <code>
    mf "fault: in a worker, $1" "require threads.fs
$2
: go ['] w thread throw join . . ;
5 6 go
go .s
0 @
1 2 + ." "$3|0 $4|$3|0 $4 <2> 5 6|$mf_bad|3|exit 0"
}
mf_w "a bad address"           ': w 0 @ ;'                       "$mf_bad"           -9
mf_w "a bad jump"              ': w 0 execute ;'                 "$mf_bad"           -9
mf_w "a return to a number"    ': w 5 >r ;'                      "$mf_bad"           -9
mf_w "a return stack popped too far" ': w begin r> drop again ;' "$mf_bad"           -9
mf_w "a full return stack"     ': w 1 begin dup >r again ;'      "$mf_rs"            -5
mf_w "recursion with no end"   ': w recurse 1+ ;'                "$mf_rs"            -5
mf_w "inside catch"            ": x 0 @ ; : w ['] x catch drop ;"  "$mf_bad"         -9
mf_w "an underflow"            ': w drop ;'                      "stack underflow"   -4
mf_w "an overflow"             ': w begin 1 again ;'             "stack overflow"    -3
mf_w "a locals overflow"       ': x {: a :} a 1+ recurse a + ; : w 0 x ;'  "locals stack overflow" -3
mf "fault: in a worker, C that faults ends the process" 'require threads.fs
: w 0 1 (libc) s" strlen" dlsym (ccall) ; '"' w thread drop join . ."  "exit 139"

# =========================================================================
# Summary
# =========================================================================

total=$((passed + failed))
echo ""
echo "======================="
printf "%d passed, %d failed, %d total (optimizations %s)\n" \
    "$passed" "$failed" "$total" "$OPT_MODE"
if [ -n "$BF_TEST_ROOT" ]; then
    printf "${YELLOW}(filtered run — not the whole suite)${NC}\n"
fi
if [ -n "$slowest_name" ]; then
    printf "Slowest: %s (%d ms)\n" "$slowest_name" "$slowest_ms"
fi

if [ "$failed" -gt 0 ]; then
    exit 1
fi
