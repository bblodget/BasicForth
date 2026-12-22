# Worker report: the missing CORE EXT words

Branch `feature/core-ext`, from `staging` at 39a515c. All eleven words are in,
on x86-64 and ARM64: `2>r` `2r>` `2r@` `buffer:` `c"` `defer!` `roll` `s\"`
`[compile]` `save-input` `restore-input`. `make coverage` says
`CORE EXT        49/49` (38/49 before). No existing word had to change its
behavior, so no word was stopped on.

`make gates-all` passes on this branch, exit status 0. On the untouched branch it
stops at one ARM64 test, `help [if] prints its entry`, the one known to run into
its time limit under qemu. Nothing that passed on the baseline is missing or
failing here.

One change goes beyond the eleven words, in a commit of its own ("Keep the docs
reader's position out of the dictionary"). It is explained under "A change to
existing code".

## What changed

**Engine** (`src/arch/x86/core.s`, `src/arch/arm64/core.s`)

- New primitives `forth_two_to_r`, `forth_two_r_from`, `forth_two_r_fetch`
  (compile-only, `F2_CALLED`), `forth_roll`, `forth_defer_store`,
  `forth_save_input`, `forth_restore_input`.
- One internal primitive, `(string,)` (`forth_string_comma`): compile a string
  that is already in memory. It is the second half of the old
  `compile_s_quote`, split off as `compile_string` and shared by both. It is a
  parenthesized helper for `core.fs`, not a word for users.
- New variable `input_lines`, the number of lines the prompt or a pipe has
  handed out. `src/arch/*/main.s` counts them where the prompt takes a line and
  where `refill` does.
- `tests/check_called_primitives.py` passes on both files: 248 primitives, 8
  that have to be called.

**`src/forth/core.fs`**: `buffer:`, `s\"` and its helpers, `c"`, `[compile]`, and
a row for `s\"` in `(comp-halves)`, the table `postpone` uses. The "interpreted
string too long" error of `s"` is now a word of its own, shared with `s\"`.

**Docs**: an entry for each word in `docs/Language-Reference/` (Return-Stack,
Stack, Strings, Defining-Words, Compiler, Interpreter), rows in
`docs/Forth_Core_Words.md`, and short notes in `Compiler.md`,
`Deferred_Words.md`, `Defining_Words.md`, `String_Words.md`,
`Outer_Interpreter.md` and `README.md`. The example in `Defining_Words.md` that
defined its own `buffer:` now calls it `bytes:`.

**`examples/dice.fs`**: its word `roll` is now `d4`. Loading the file would
otherwise replace the new standard word and print a "redefined roll" note.
It is an example, not a lesson.

`tests/standard-words.txt` and the lessons are unchanged.

## Decisions, where the standard leaves a choice

- **`s\"`, unknown escape** (`\d`): an error, `bad escape: \d`, thrown as -2 like
  the other string errors. In a file it shows no file and line, the same as
  `abort"`. The escape letters are lower case only.
- **`s\"`, `\n`** is one line feed (10), the same as `\l`. `\m` is 13 10.
- **`s\"`, interpreting**, uses the same two buffers as `s"`, with the same limit
  of 256 characters, counted after translation. With no closing quote it takes
  the rest of the line. Compiling, that is the error
  `? unterminated string`. Both are what `s"` does.
- **`c"`** refuses more than 255 characters: `counted string too long`.
- **`buffer:`** does not clear its bytes, like `create ... allot`.
- **`defer!`** refuses an xt that is not a deferred word, like `is`:
  `defer!: not a deferred word`. (`defer@` checks nothing, as before.) An xt has
  no way back to its header, so the check looks at the code of the word.
  `save` does not record what `defer!` did. It records a direct `is`.
- **`[compile]`** of an ordinary word is `compile,`, so a constant is compiled as
  a call and not in place.
- **`roll`** with too few items, or a negative count, gives `stack underflow`.
- **`save-input`** leaves 11 cells and the count.
- **`restore-input`** goes back
  - in a file, or in captured source being replayed: to any line of it, before
    or after the current one;
  - at the prompt, in a pipe, or in `evaluate`: within the same line only. Once
    another line has been read the answer is true, since the old one is gone;
  - from another source, or in a worker thread: not at all, answer true.

  When the answer is true nothing has changed. A count other than 11 drops that
  many cells and answers true.

## A change to existing code

My first full run on this branch failed under ARM64 qemu with optimizations off:
`startup still reads BASICFORTH_DOCS itself` and `help [if] prints its entry` ran
into their time limits, and so did the `Bitmaps` lesson. The first and the last
pass on the untouched branch, so they were mine to fix.

The cause is older than this branch. `help` counts every byte it reads in the
variable `(bl-pos)`, which sat in the dictionary next to the code using it. qemu
translates a page's code again after a write to that page, about 100,000 times
for one `help`. How slow that is depends on where `core.fs` happens to put the
variable, and the new words moved it by 2640 bytes.

`(bl-pos)` is now a cell at the end of the heap buffer the same reader already
allocates. Nothing else about the reader changes. Under qemu here,
`help [if]` took 34 to 42 seconds on the untouched branch, and on this one 7
seconds with optimizations on and 51 to 53 with them off. With the change it takes
1.1 seconds on and 2.4 off. On x86-64 I saw no difference
in a few runs (33 to 51 ms before and after). The known flaky test should stop
being flaky, too. Leaving this commit out brings the time-outs back.

## Tests

`tests/test_basicforth.c` (with helpers in `tests/test_helper_*.s`) has 23 new
unit tests: the pair words against the slots of `>r` and `r>`; `roll` of 0 to 40
on 42 items, and of the bottom item; 14 cases of `save-input` and
`restore-input` and a wrong count; `defer!` with four values and a refusal.
`tests/test_integration.sh` has a new section, "CORE EXT: ...", of 106 tests.
Both suites run it on both architectures with optimizations on and off. The
existing test that lists the primitives that have to be called now expects 8.

### Broken on purpose

Each break was made in a copy of the tree, on both architectures where the
code is per-architecture, rebuilt, and run against the unit tests and the new
section only. x86-64 and ARM64 failed the same number of tests in every case.
"Unit" and "section" count failing tests, with optimizations on. A dash means the break was in
`core.fs`, which the unit tests do not load.

| Break | Unit | Section | A test that failed |
|---|---|---|---|
| `2>r` pushes the pair the wrong way round | 1 | 11 | 2>r puts x2 on top: r> brings it back first |
| ARM64: all three pack the pair in one 16-byte slot | 1 | 2 | 2>r is swap >r >r, 2r> is r> r> swap |
| `2r>` gives the pair the wrong way round | 1 | 9 | two pairs nest |
| `2r@` reads x2 twice | 1 | 5 | 2r@ copies the pair and leaves it |
| No `F2_CALLED` on the pair words | 0 | 5 (0 with optimizations off, as it should be) | a pair as the last thing before ; in a word that is called last. The checker also fails and names all three |
| `roll` stops one item early | 2 | 4 | 1 roll is swap |
| `defer!` takes its arguments the other way round | x86-64 crashes, ARM64 hangs | 4 | defer@ gives back what defer! put there |
| `defer!` checks nothing | 1 | 6 | defer! refuses what is not a deferred word |
| `(string,)` stores a length one too large | crashes | 32 | s\": every escape, compiled |
| `s\"`: `\m` gives 13 alone | - | 4 | s\": every escape, interpreting |
| `s\"`: an unknown escape is taken as text | - | 4 | s\": an unknown escape is refused |
| `s\"`: `\x` reads its digits in BASE | - | 5 | s\": \x is hex in any base, and leaves it alone |
| `s\"` missing from the table `postpone` uses | - | 3 | s\": postponed, between [ and ] |
| `s\"`: no limit when interpreting | - | 1 | s\": and 257 do not |
| `s\"`: interpreting builds its text above HERE | - | 2 | s\": it does not write over what WORD returned |
| `s\"`: compiling does not ask for the closing quote | - | 3 | s\": a compiled one has to end |
| `s\"`, `c"`: no check for room in the dictionary | - | 2 | ...and nothing is written past the end |
| `c"` leaves the length as well | - | 7 | c": a counted string |
| `c"` does not check for 255 | - | 1 | c": and 256 are refused |
| `buffer:` reserves a byte too few | - | 2 | buffer: reserves its bytes and no more |
| `[compile]` always postpones | - | 2 | [compile] of an ordinary word is that word |
| `[compile]` misses compile-only words | - | 1 | [compile] of a return stack word |
| `restore-input` leaves the next line to read | 2 | 5 | a file: back over several lines, more than once |
| ... leaves the line number | 2 | 1 | a file: errors after it name the right line |
| ... leaves the line's place in the file | 0 | 1 | a file: SEE of a definition on the line that was gone back to |
| ... leaves the end of the last name | 0 | 1 | a typed line: the place is as it was after a name, for WORD |
| ... does not close the source of definitions on the lines it leaves | 0 | 1 | a file: ...and when that is several lines further on |
| ... works in a worker thread | 1 | 1 | a worker thread: true, and the file being loaded keeps its place |
| ... ignores which source it is in | 3 | 1 | a file: a nested one goes back in itself, and not from inside another source |
| ... ignores where the line is | 2 | 1 | a string: back in the same one, and not in another or after it |
| The prompt does not count its lines | 0 | 1 | the prompt: another line, even one as long, cannot be gone back from |
| `refill` does not count its lines, and the place is ignored too | 2 | 2 | a pipe: a refilled line cannot either, and stays as it is |

Four of these breaks got past the first version of the tests: the room in the
dictionary, the line's place in the file, the end of the last name, and the
source of the definitions on the lines left behind. I added or tightened a test
for each, and the table shows the result after that. The code was right in all
four cases and did not change. The breaks marked with 0 unit failures are caught
by the section alone.

## Gates

Run as an ordinary user, on clean clones.

**Final**, `make gates-all`, nothing else running, at the commit before this
report:

```
199 passed, 0 failed, 199 total
1920 passed, 0 failed, 1920 total (optimizations on)
137 passed, 0 failed, 137 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
1919 passed, 0 failed, 1919 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
199 passed, 0 failed, 199 total
1909 passed, 0 failed, 1909 total (optimizations on)
137 passed, 0 failed, 137 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
1908 passed, 0 failed, 1908 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
exit status 0
```

**Baseline**, `make gates-all` on 39a515c:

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
1802 passed, 1 failed, 1803 total (optimizations on)
exit status 2
```

The one failure is `help [if] prints its entry`, and `make` stops there. An
earlier baseline run stopped at the same place. I ran the suites it did not reach
one at a time through `make`. "off" is with `BASICFORTH_OPTIMIZE=0`:

```
== off run-integration-arm64
1801 passed, 1 failed, 1802 total (optimizations off)
exit status 2
== on run-pty-arm64
137 passed, 0 failed, 137 total
exit status 0
== on run-lessons-arm64
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
exit status 0
== on run-standard-arm64
822 passed, 0 failed, 2 expected failures, 824 total
exit status 0
== off run-lessons-arm64
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
exit status 0
== off run-standard-arm64
822 passed, 0 failed, 2 expected failures, 824 total
exit status 0
```

The failure there is `help [if]` again. My own development runs shared the machine
with the baseline runs, which can slow a test down. The final run had it to
itself.

An earlier `make gates-all` of this branch, before the change to `(bl-pos)`,
ended with exit status 2 at the last ARM64 integration run: `1906 passed, 2
failed, 1908 total (optimizations off)`.

## Could not be run here

- **SDL3**: the package is not in this machine's Ubuntu archive, so the tests
  that need it skip, on the baseline too.
- **A real ARM64 machine**: ARM64 ran only under qemu. The run on the Pi that
  CLAUDE.md asks for when a `.s` file or `core.fs` changes is still to do.
- **Benchmarks**: not run, as asked.

## Left undone

Nothing in the brief. One thing I saw and left: `help find` does not mention
that `find` answers -2 for a compile-only word that is not immediate.

## Unsure of

- An unknown escape in `s\"` as an error, and not as the character itself, is a
  choice someone may want the other way. It is one line in `(esc)`.
- `save` not recording a `defer!` could surprise someone who uses it at the
  prompt in place of `is`. `help defer!` says so.
- The check in `defer!` depends on the code `defer` lays down. If that layout
  changes, `defer!` has to follow. A test fails if it does not.
