# Worker report: fix/worker-findings

Six items, one commit each, and a seventh asked for afterwards (`.(`). All are
done. Two neighboring behaviors that would need a decision are listed under
"For the lead to decide".

## What changed

1. **x86-64 division** (`src/arch/x86/core.s`: `forth_um_divmod`, `forth_sm_rem`,
   `forth_fm_mod`; new internal `signed_divide` and `divide_by_zero`).
   When the high cell is not below the divisor, the high cell is divided first,
   so `div` can never fault. The signed words divide magnitudes and put the signs
   back, as ARM64 does. `/` `mod` `/mod` were already safe and are untouched;
   `*/` and `*/mod` go through `sm/rem`. There is no `m*/`. The other `div`s in
   the x86 sources (`#`, number printing, `ms`, colors, cursor moves) divide a
   zeroed or reduced high cell by a constant or by BASE of 2 or more, so they
   cannot fault. ARM64 code is unchanged.
2. **`s"` `."` `abort"`** (`compile_s_quote` in both `core.s`; `(s"parse)` in
   `core.fs`): the space in front is dropped only where a name was just read
   (`name_end`, the test behind `(name-end?)`).
   Checked for the same fault: `(` (skips to `)`, no text to lose), `char`,
   `[char]`, `parse-name` (they skip white space by design): none has it. There
   is no `c"`. `.(` had the opposite fault: item 7.
3. **ARM64 `forth_quit`**: `DROP_PARTIAL_HEADER`, in the same place as x86-64.
4. **`find`** (`forth_find`, both): an empty name goes straight to "not found".
   `[defined]` in `core.fs` loses the test that worked around it. `to`, `is` and
   `+to` with no name keep the message they had (`forth_to`, both): an existing
   test pins it.
5. **Flaky tests.**
   - `help [if]`: a real slowness, now fixed; the 20 second limit stays. `help
     <word>` read the reference pages through a word that stored to a variable
     for every byte. A variable is in the dictionary, on the same page as
     compiled code, and qemu throws away what it translated from a page on each
     store to it. Measured: 20000 `+!` took 372 ms on a variable and 1 ms on
     allocated memory. `(bl-line)` in `core.fs` now scans a chunk and stores once
     a line. `help [if]` under qemu here: 35 s before, 2.5 s after (native: 33 ms
     before). This also speeds `apropos` and the topic pages. The output of 538
     `help`/`apropos` commands, over all pages and four awkward made-up ones, is
     byte for byte the same.
   - The Ctrl-C tests (`tests/test_line_editor_pty.py`), both named "two quick
     ctrl-c's". One waited for `> `, which the echo of its own line contains, so
     it typed on before the second press had landed, and that press took the
     first letter (`? nclude`). It now types a line that can lose its first key
     and waits for its answer. The programs being stopped now print when they
     are running, in place of a fixed sleep.
6. **Running as root** (`tests/test_integration.sh`):
   - `undeletable stale output` uses `/proc/version` as root, which nobody can
     delete.
   - The other three failed because of the test before them, which as root
     printed a PASS saying "skipped" and left the package in another state. It
     now prints a SKIP with the reason and leaves the right state.
   - An ordinary user skips exactly what it did, so `ci-skips.txt` is unchanged.
7. **`.(`** (`core.fs`): it drops the one space that ends its own name, by the
   same `(name-end?)` test. A second space is text. `examples/hello.fs` prints its
   lines without the leading space. Five integration tests had that space in
   their expected output (`bad=0  of=18` and the like) and were corrected.

Docs: `Strings.md` says where the text of `.(` starts; `Arithmetic.md` says what division by zero and an oversized quotient give;
`Interpreter.md` says an empty name is never found. I swept Language-Reference
and Tutorials for examples whose output changes: none.

## `make gates-all`

Final, one run on commit 679b563 with nothing else running, as an ordinary user:

```
182 passed, 0 failed, 182 total
1828 passed, 0 failed, 1828 total (optimizations on)
138 passed, 0 failed, 138 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
1827 passed, 0 failed, 1827 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
182 passed, 0 failed, 182 total
1817 passed, 0 failed, 1817 total (optimizations on)
138 passed, 0 failed, 138 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
1816 passed, 0 failed, 1816 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
exit 0
```

Baseline, on the untouched branch (39a515c). `make gates-all` stops at the first
suite that fails, and it stopped at `help [if]`, item 5 itself:

```
176 passed, 0 failed, 176 total
1814 passed, 0 failed, 1814 total (optimizations on)
137 passed, 0 failed, 137 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
1813 passed, 0 failed, 1813 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
176 passed, 0 failed, 176 total
  FAIL  help [if] prints its entry
1802 passed, 1 failed, 1803 total (optimizations on)
exit 2
```

So I ran the suites after it one by one through their own `make` targets, some at
the same time: ARM64 `run-pty`, `run-lessons`, `run-standard`, then `run-integration`,
`run-lessons`, `run-standard` with optimizations off:

```
137 passed, 0 failed, 137 total
exit 0 run-pty-arm64
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
exit 0 run-lessons-arm64
822 passed, 0 failed, 2 expected failures, 824 total
exit 0 run-standard-arm64
  FAIL  startup still reads BASICFORTH_DOCS itself
  FAIL  help [if] prints its entry
1800 passed, 2 failed, 1802 total (optimizations off)
exit 2
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
exit 0
822 passed, 0 failed, 2 expected failures, 824 total
exit 0
```

The machine was busy during the baseline runs. Both baseline failures are `help`
running out of its time limit (`startup still reads BASICFORTH_DOCS itself` runs
`help getenv`).

## Division: before and after

Printed as remainder then quotient (quotient alone for `/`, `*/`; remainder alone
for `mod`). "killed" is a floating point exception. After the change x86-64 gives
the ARM64 column on every line; ARM64 is the same before and after.

**No case that did not crash gave different answers on the two architectures.**

| input | x86-64 before | ARM64 | x86-64 after |
|---|---|---|---|
| `7 0 /` | 0 | 0 | 0 |
| `-9223372036854775808 -1 /` | -9223372036854775808 | -9223372036854775808 | -9223372036854775808 |
| `7 0 mod` | 0 | 0 | 0 |
| `-9223372036854775808 -1 mod` | 0 | 0 | 0 |
| `7 0 /mod` | 0 0 | 0 0 | 0 0 |
| `-9223372036854775808 -1 /mod` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-9223372036854775808 0 /mod` | 0 0 | 0 0 | 0 0 |
| `7 3 0 */` | 0 | 0 | 0 |
| `-9223372036854775808 1 -1 */` | **killed** | -9223372036854775808 | -9223372036854775808 |
| `-9223372036854775808 -1 1 */` | **killed** | -9223372036854775808 | -9223372036854775808 |
| `9223372036854775807 2 1 */` | **killed** | -2 | -2 |
| `7 3 0 */mod` | 0 0 | 0 0 | 0 0 |
| `-9223372036854775808 1 -1 */mod` | **killed** | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-9223372036854775808 -1 1 */mod` | **killed** | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `9223372036854775807 2 1 */mod` | **killed** | 0 -2 | 0 -2 |
| `-9223372036854775808 2 1 */mod` | **killed** | 0 0 | 0 0 |
| `-9223372036854775808 -9223372036854775808 1 */mod` | **killed** | 0 0 | 0 0 |
| `-9223372036854775808 -9223372036854775808 -9223372036854775808 */mod` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-9223372036854775808 -9223372036854775808 -1 */mod` | **killed** | 0 0 | 0 0 |
| `9223372036854775807 9223372036854775807 3 */mod` | **killed** | 1 0 | 1 0 |
| `9223372036854775807 9223372036854775807 -3 */mod` | **killed** | 1 0 | 1 0 |
| `9223372036854775807 -7 3 */mod` | **killed** | -1 -3074457345618258600 | -1 -3074457345618258600 |
| `7 0 0 sm/rem` | 0 0 | 0 0 | 0 0 |
| `-9223372036854775808 0 -1 sm/rem` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-9223372036854775808 -1 -1 sm/rem` | **killed** | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-9223372036854775808 -1 1 sm/rem` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `0 -1 1 sm/rem` | **killed** | 0 0 | 0 0 |
| `0 -1 -1 sm/rem` | **killed** | 0 0 | 0 0 |
| `0 -9223372036854775808 1 sm/rem` | **killed** | 0 0 | 0 0 |
| `0 -9223372036854775808 -1 sm/rem` | **killed** | 0 0 | 0 0 |
| `5 -9223372036854775808 3 sm/rem` | **killed** | 0 6148914691236517207 | 0 6148914691236517207 |
| `5 9223372036854775807 3 sm/rem` | **killed** | 0 6148914691236517207 | 0 6148914691236517207 |
| `5 9223372036854775807 -9223372036854775808 sm/rem` | **killed** | 5 2 | 5 2 |
| `0 1 -2 sm/rem` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `5 -9223372036854775808 -9223372036854775808 sm/rem` | **killed** | -9223372036854775803 -1 | -9223372036854775803 -1 |
| `0 1 2 sm/rem` | **killed** | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-1 1 2 sm/rem` | **killed** | 1 -1 | 1 -1 |
| `7 0 0 fm/mod` | 0 0 | 0 0 | 0 0 |
| `-9223372036854775808 0 -1 fm/mod` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `-9223372036854775808 -1 -1 fm/mod` | **killed** | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `0 -1 1 fm/mod` | **killed** | 0 0 | 0 0 |
| `-9223372036854775808 -1 1 fm/mod` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `0 -1 -1 fm/mod` | **killed** | 0 0 | 0 0 |
| `0 -9223372036854775808 1 fm/mod` | **killed** | 0 0 | 0 0 |
| `0 -9223372036854775808 -1 fm/mod` | **killed** | 0 0 | 0 0 |
| `5 9223372036854775807 3 fm/mod` | **killed** | 0 6148914691236517207 | 0 6148914691236517207 |
| `5 -9223372036854775808 3 fm/mod` | **killed** | 0 6148914691236517207 | 0 6148914691236517207 |
| `5 9223372036854775807 -3 fm/mod` | **killed** | 0 -6148914691236517207 | 0 -6148914691236517207 |
| `5 9223372036854775807 -9223372036854775808 fm/mod` | **killed** | -9223372036854775803 1 | -9223372036854775803 1 |
| `0 1 -2 fm/mod` | 0 -9223372036854775808 | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `0 1 2 fm/mod` | **killed** | 0 -9223372036854775808 | 0 -9223372036854775808 |
| `5 -9223372036854775808 -9223372036854775808 fm/mod` | **killed** | -9223372036854775803 -1 | -9223372036854775803 -1 |
| `1 1 -2 fm/mod` | -1 9223372036854775807 | -1 9223372036854775807 | -1 9223372036854775807 |
| `-1 1 2 fm/mod` | **killed** | 1 -1 | 1 -1 |
| `7 0 0 um/mod` | 0 0 | 0 0 | 0 0 |
| `0 1 1 um/mod` | **killed** | 0 0 | 0 0 |
| `5 3 3 um/mod` | **killed** | 2 1 | 2 1 |
| `5 7 3 um/mod` | **killed** | 0 6148914691236517207 | 0 6148914691236517207 |
| `-1 -1 1 um/mod` | **killed** | 0 -1 | 0 -1 |
| `-1 -1 -1 um/mod` | **killed** | 0 1 | 0 1 |
| `-1 -2 -1 um/mod` | -2 -1 | -2 -1 | -2 -1 |
| `5 -1 -9223372036854775808 um/mod` | **killed** | 5 -2 | 5 -2 |
| `5 -1 9223372036854775807 um/mod` | **killed** | 7 2 | 7 2 |

## User-visible changes, for the changelog

| what | before | after |
|---|---|---|
| `-9223372036854775808 1 -1 */ .` (x86-64) | the process dies | `-9223372036854775808` |
| `5 7 3 um/mod . .` (x86-64; also `sm/rem` `fm/mod` `*/mod`) | the process dies | `6148914691236517207 0` |
| `: two postpone s" postpone s" ; immediate`<br>`: g two a" b" ." [" type ." ]" 2drop ; g` | `[b]` | `[ b]` |
| the same with `."` or `abort"` run twice by one word | `ab`, `b` | `a b`, ` b` |
| `: x [ quit` then `: y 5 ;` (ARM64) | `definition still open: y`, and Ctrl-D does nothing | `y` is defined, Ctrl-D leaves |
| `7 . .( hello)` | `7  hello` | `7 hello` |
| `s" " find . . .` | a true flag and some `:noname` word's xt | `0`, `0` and the address |
| `'` with no name after it | leaves some `:noname` word's xt, says `ok` | `? ` and the line stops |
| `: x postpone` with no name after it | compiles that word, goes on | `? ` and the definition is dropped |
| `help <word>` and `apropos` | | faster: ten runs of `help [if]`, start-up included, 0.50 s to 0.31 s native (1.44 s to 0.52 s unoptimized) |

## Tests added, and what they did on the old code

| test | on the old code |
|---|---|
| unit: `/MOD: every pair of boundary values`, `UM/MOD:`, `SM/REM:`, `FM/MOD: every triple of boundary values` (18 values each, against C's 128-bit arithmetic) | x86-64: the test program dies, "Floating point exception". ARM64: they pass, as they should. The `/MOD` one guards code that was right |
| `a quotient that does not fit a cell: */ and */mod`, `...: um/mod sm/rem fm/mod` | fail on x86-64 |
| `a zero divisor gives zeros` | passes: a guard |
| `s" twice in one word...`, `." twice...`, `abort" twice...`, `interpreted s" ." and abort" twice...` | all four fail on both |
| `s" after a word that read a name, and after an evaluate` | passes: a guard against dropping too little |
| `quit inside [ ] abandons the definition too`, `...and so does one that an immediate word runs, lines later` | both fail on ARM64. On x86-64 the second passes, and the first failed only over a fault in my first version of the test (HERE was not aligned), since fixed |
| PTY: `ctrl-d works after quit in a definition` | on the old ARM64 binary Ctrl-D does nothing. I checked that with a small script of the same keys, not with the suite |
| unit: `FIND: empty, past a :noname header` | fails on both: "flag=-1 depth=2" |
| `find: an empty name is not found...`, `a word that wants a name, at the end of the line...` | fail on both |
| `.(: one space ends the name, a second is text` | fails: every text has one space more (its lines run by hand on an old x86-64 binary) |
| `help: lines across a chunk, over-long, CR LF, empty, and unended` | passes: a guard for the rewritten reader |
| `help [if] prints its entry` (was there) | fails under qemu on the old code, in every ARM64 run here |

Under load (3 busy loops, several copies at once on 4 CPUs), run by a small
script that repeats just the tests in question:

- `help [if]` under qemu: 30 of 30 inside its 20 second limit, slowest 3.8 s.
- "a file stopped by two quick ctrl-c's" with its two neighbors: 320 rounds
  native and 98 under qemu, no failure. The old test failed 2 times in 25.
- "two quick ctrl-c's beat a program that catches everything": 110 rounds
  in three streams (two native, one qemu; at least 32 each), no failure. The old one did not fail in 46 rounds either; I changed it because it
  relied on fixed sleeps in the same way.

As root, before item 7, on x86-64 with optimizations on: "1825 passed, 0 failed" with the one
extra SKIP; before, 4 failed. ARM64 as root was not run.

## For the lead to decide (nothing changed)

- **`word` drops a space or a tab** after a name; `s"` `."` `abort"` drop only a
  space, as before. I kept that.
- **`(nt-by-name)` still answers true for an empty name** (internal; its callers
  that take a name from the user mostly check first, `action-of` does not).

Also seen, not touched: a Ctrl-C that lands when the prompt is up but not yet
reading takes the next key typed with it. That is what broke the PTY test.
Three `help` tests are skipped under qemu as too slow (3 to 21 s); they may be
affordable now.

## Not run here, and unsure of

- No Raspberry Pi, no benchmarks. `*/`, `sm/rem` and `fm/mod` on x86-64 use `div`
  with a few more instructions, in place of `idiv`. I did not time them.
- libSDL3 is not in this Ubuntu's archive, so the SDL, gamepad, audio, speech and
  library-audit sections skipped, before and after. No speech engine either.
- `tests/ci-gates.sh` was not run: this machine skips more than a CI runner.
- Rarely, the kernel throws away output written just after a Ctrl-C (it signals
  the program, then flushes the terminal). One round in about 1270 of an
  intermediate version of the PTY test hung on a prompt lost that way, as far as
  I can tell. The two tests above no longer depend on such output, except the
  last press of the second one; the other Ctrl-C tests still do.
- I could not say why the two "quick" presses failed 1 in 8 for you; here it was
  2 in 25, always as `? nclude`.
