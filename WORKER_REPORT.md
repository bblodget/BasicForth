# Tail calls (step 4 of the engine plan): worker report

Branch `engine/tail-calls`, from staging at 4787faf.

A definition whose last compiled thing is a call now ends in a jump to the
callee, at `;` and at `exit`, on x86-64 and ARM64, by the five decisions in the
plan. Both architectures convert the same returns, and with the switch off the
compiled code is what staging compiles.

## Done when

1. **Tests that fail on unsound rules.** 176 more integration tests on x86-64 and
   170 on ARM64, 8 more unit tests, 2 more PTY tests. The two rules from the plan
   and 23 other broken versions were built. Every one is caught except one, which
   turned out to be harmless (below).
2. **Suites against the baseline.** Every line of `make gates-all` was run. The only
   failures are the four that untouched staging has here.
3. **Same returns on both architectures.** Compared word by word, from a dump of
   the dictionary on each: `core.fs` has 466 colon definitions, 886 ways out, 620
   of them jumps, in 365 definitions, with 246 clean, on both, and no word
   differs. With seven libraries loaded too: 883, 1593, 1110, 663, 435, no word
   differs.
4. **Switch off equals staging.** The dictionary of a staging build and of this
   branch, both with `BASICFORTH_OPTIMIZE=0`, with `core.fs` and the seven
   libraries loaded, were compared byte by byte. x86-64: 268,125 bytes in both.
   ARM64: 257,056 in both. The only differences are 435 header flag bytes and
   addresses that moved because the binary changed (2165 and 9845). Each of those
   was resolved to the same word on both sides. Unexplained: 0 and 0.
5. **Pushed**, with this report as the last commit.

`core.fs` with the switch on: 163,511 to 162,941 bytes on x86-64, 154,424 to
151,968 on ARM64.

## What changed

- `src/arch/x86/core.s`, `src/arch/arm64/core.s`
  - New: `compile_return` (every way out), `tail_judge` (may this callee be
    jumped to, and does it leave the caller clean), `compile_call_tail`,
    `compile_plain_ref`, `tail_self_exits`, `tail_reset`, and the macros
    `TAIL_FLOW` and `TAIL_BY_HAND`.
  - New cells in `compiler_state`, so save and restore cover them.
  - Header flags in Flags2: `F2_CLEAN` ($10) and `F2_CALLED` ($20). `F2_CALLED` is
    on `>r` `r>` `r@` `lit` and `execute`.
  - Hooks in the branch helpers, `begin`, `:`, `:noname`, `;`, `exit`, `recurse`,
    `of`, `endcase`, `to`, `postpone`, `."`, `allot`, `,`, `c,`, `(does>)`, `i`,
    `j`, `unloop` and the abort paths.
- `src/arch/arm64/main.s`: the two recovery paths call `tail_reset`.
- `src/forth/disasm.fs`: `dis` recognizes what `postpone` leaves when the call to
  `(compile-name)` has become a jump, also with locals released in between.
- `core.fs`: no change.
- Tests: `test_integration.sh`, `test_basicforth.c`, `test_line_editor_pty.py`,
  and the new `check_called_primitives.py`.
- Docs: Compiler, Disassembler, Defining_Words, Dictionary, Core_Primitives,
  Locals, Testing_Framework, the manual, the x86 and ARM64 guides, Return-Stack,
  Loops, Tools, the Machine-Code lesson, and a "Built" note in Engine_Plan.
  Deferred_Words needed nothing: what it says is still true.

## Decisions made along the way

- **The flag means "has to be called", not "is safe".** A header with neither flag
  keeps its calls, except a primitive's. The script checks the primitives.
- **`execute` carries `F2_CALLED`** like the return-stack words, which gives
  decision 1 without a special case.
- **More makes a word unclean than the plan listed,** since each can reach a
  return address: a branch between an `unloop` and its `exit` (the count then
  depends on the path), `exit` with a loop open, `i` after an `unloop`, `j` in one
  loop, and `does>` run on a finished colon word.
- **`recurse exit` is laid down as a call and rewritten at `;`,** because only then
  is it known whether the word is clean. At most 16 in a definition; any more
  stay calls. One unreachable return stays behind each.
- **`allot` counts as laying bytes by hand,** with `,` and `c,`. Everything else
  that lays bytes goes through these three.
- **Hand-laid bytes after an `exit` that is already a jump leave it a jump.** That
  jump depends only on its callee.
- **The clean bit is kept with the switch off too,** so a word compiled then can
  be called safely by one compiled after the switch is turned on.
- **The compiler's own last calls** (`type` after `."`, `!` after `to`, and so on)
  may also become jumps.
- **DO nesting is now reset on every abort path.** `unloop` is counted against it,
  and on staging some paths left it stale.

## Tests, and what broke them

"Behavior" tests print the same with the switch on and off, and passed on staging
before the compiler changed. "Shape" tests look at what was compiled, or at the
clean bit. Counts are failures in the two "Tail Calls" sections, x86-64, switch on
/ off, of 173 or 174 (one was added between runs).

| What was broken | on / off | Caught by |
|---|---|---|
| **Plan rule 1:** any callee but `>r` `r>` `r@` | 42 / 6 | both counterexamples; `r> drop` through one, two and three tail calls; deferred, executed and `compile,`d words; all the `unloop`, `i`, `j`, hand-laid and `does>` cases |
| **Plan rule 2:** callee's own body has no return-stack word | 10 / 3 | the second counterexample; two and three dropped through two and three tail calls; the program's own `rdrop`; a `does>` child that calls such a word |
| a deferred word leaves its caller clean | 3 / 1 | a deferred action that drops two, last and in the middle |
| `execute` unmarked | 5 / 3 | executed word tests, primitive check |
| `>r` unmarked | 2 / 1 | a word that pushes for its caller, primitive check |
| `r>` unmarked | 27 / 9 | most of the behavior tests, primitive check |
| `r@` unmarked | 3 / 2 | `r@` reads a return address, primitive check |
| `compile,` not counted | 2 / 1 | the same through `compile,` |
| `unloop`s not counted | 4 / 1 | `unloop` with no loop, after its loop, after an abort |
| a branch forgets the `unloop`s | 2 / 1 | one `unloop` too many, past an exit not taken |
| `i` not checked | 4 / 2 | `i` with no loop, `i` after `unloop` |
| `j` not checked | 2 / 1 | `j` in one loop |
| `exit` in an open loop not checked | 1 / 1 | clean bit only: such a word crashes when it is run |
| hand-laid code not noticed | 9 / 4 | the four hand-laid tests, `recurse` with hand-laid code |
| hand-laid code noticed, word still clean | 8 / 3 | the same |
| joined returns converted | no start / 2 | `core.fs` does not load with the switch on; two shape tests with it off |
| `recurse` jumps in an unclean word | 2 / 1 | `recurse` at the end of a word that returns past its caller |
| `recurse exit` always jumps | 2 / 0 | the same at `exit`, and with hand-laid code after it |
| `does>` children not checked | 2 / 0 | the two `does>` child tests |
| `(does>)` leaves the clean bit | 1 / 1 | clean bit; on ARM64 there is a behavior test as well |
| abort does not reset the state | 2 / 1 | a loop left open by `abort`, clean bit after an abandoned word |
| locals not released before the jump | 4 / 3 | locals tests, `recurse` with locals a million deep |
| the off switch ignored | 2 / 2 | shape tests, which set the switch themselves |
| `LATEST` not checked in `tail_judge` | 0 / 0 | nothing: `compile_word` already compiles a plain call to `LATEST` |
| `LATEST` checked in neither place | 1 / 1 | no jump to a word that `does>` may still patch |

On ARM64, of 168: rule 1, 36 / 6; rule 2, 9 / 3; `unloop`s not counted, 4 / 1;
hand-laid code not noticed, 9 / 4; joined returns converted, 98 / 2.

- **Primitive check.** It reads both `core.s` files and follows every path through
  all 239 primitives. With the flag taken off each of the five in turn, and with
  one put on `dup`, it failed every time, on both files.
- **Tail recursion** is tested ten million deep, both at `;` and at `exit`, and a
  million deep with locals. Those definitions turn the switch on themselves, so
  the tests hold in both modes.
- **PTY:** Ctrl-C stops an endless `recurse`, with and without a local.
- **Unit tests:** eight compiled shapes, and the new cells are inside the
  `compiler_state` block.
- **Existing tests changed:** type codes are read through a mask, `dis` of a word
  that ends in a call expects the jump, and one compiled size (a `does>`
  reference) is a return shorter. No behavior test was changed.

## Suites

Each line of `make gates-all` was run through `make`, in four copies of the tree
side by side, and not as one `make gates-all`: here that stops at the first
failing suite, and four tests fail on untouched staging.

| Target | Baseline (4787faf) | Final | Exit status, before / after |
|---|---|---|---|
| run-test | 162 passed, 0 failed, 162 total | 170 passed, 0 failed, 170 total | 0 / 0 |
| run-test-arm64 | 162 passed, 0 failed, 162 total | 170 passed, 0 failed, 170 total | 0 / 0 |
| run-integration | 1610 passed, 4 failed, 1614 total (optimizations on) | 1786 passed, 4 failed, 1790 total (optimizations on) | 2 / 2 |
| run-integration, off | 1609 passed, 4 failed, 1613 total (optimizations off) | 1785 passed, 4 failed, 1789 total (optimizations off) | 2 / 2 |
| run-integration-arm64 | 1605 passed, 4 failed, 1609 total (optimizations on) | 1775 passed, 4 failed, 1779 total (optimizations on) | 2 / 2 |
| run-integration-arm64, off | 1603 passed, 5 failed, 1608 total (optimizations off) | 1774 passed, 4 failed, 1778 total (optimizations off) | 2 / 2 |
| run-lessons | 26 passed, 0 failed, 8 skipped, 34 total (optimizations on) | 26 passed, 0 failed, 8 skipped, 34 total (optimizations on) | 0 / 0 |
| run-lessons, off | 26 passed, 0 failed, 8 skipped, 34 total (optimizations off) | 26 passed, 0 failed, 8 skipped, 34 total (optimizations off) | 0 / 0 |
| run-lessons-arm64 | 26 passed, 0 failed, 8 skipped, 34 total (optimizations on) | 26 passed, 0 failed, 8 skipped, 34 total (optimizations on) | 0 / 0 |
| run-lessons-arm64, off | 26 passed, 0 failed, 8 skipped, 34 total (optimizations off) | 26 passed, 0 failed, 8 skipped, 34 total (optimizations off) | 0 / 0 |
| run-standard | 812 passed, 0 failed, 12 expected failures, 824 total | 812 passed, 0 failed, 12 expected failures, 824 total | 0 / 0 |
| run-standard, off | 812 passed, 0 failed, 12 expected failures, 824 total | 812 passed, 0 failed, 12 expected failures, 824 total | 0 / 0 |
| run-standard-arm64 | 812 passed, 0 failed, 12 expected failures, 824 total | 812 passed, 0 failed, 12 expected failures, 824 total | 0 / 0 |
| run-standard-arm64, off | 812 passed, 0 failed, 12 expected failures, 824 total | 812 passed, 0 failed, 12 expected failures, 824 total | 0 / 0 |
| run-pty | no summary line; 135 PASS, 0 FAIL | no summary line; 137 PASS, 0 FAIL | 0 / 0 |
| run-pty-arm64 | no summary line; 135 PASS, 0 FAIL | no summary line; 137 PASS, 0 FAIL | 0 / 0 |

- The four that fail in every integration run, before and after: `undeletable
  stale output`, `rollback with nothing kept on disk`, `refresh with a source that
  fails`, `remove after an upgrade`. They depend on this container (it runs as
  root, and on its git).
- The fifth failure in the baseline's ARM64 run with the switch off was `help [if]
  prints its entry`. It passed in the final run. Probably a timeout under load.
- After the final run only `docs/Compiler.md`, which no suite reads, and this
  report changed.

## Not run here

- **The Raspberry Pi.** ARM64 ran under qemu only, which does not show a missing
  I-cache flush. The `recurse exit` rewrite happens before the flush in `;`, which
  covers the whole definition, but only a real board can confirm it.
- **SDL3 and what needs it** (8 lessons and examples skipped, before and after).
- **Timings.** None were taken.

## Unsure, or worth knowing

- **`rdrop` on ARM64.** `: rdrop r> r> drop >r ;` crashes there on staging too,
  because `>r` writes one cell of a two-cell slot. Three tests that use such words
  are x86-64 only. I left it alone.
- **`does>` on a finished colon word** overwrites the middle of an instruction on
  x86-64, so such a word usually cannot run there. That is also so on staging.
- **The PTY test "two quick ctrl-c's"** has a race: the second Ctrl-C can arrive
  after the next line has begun. Under load that scenario failed 15 of 120 times
  on staging and 14 of 120 here.
- **ARM64 `forth_quit`** does not drop an open partial header as x86-64 does. Seen
  in passing and not changed.
