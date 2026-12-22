# Step 5: waiting constants, then folding

Branch `engine/waiting-constants`, from `origin/staging` at 39a515c. Both parts
work on x86-64 and ARM64. The lead still has to run the Pi and the benchmarks.

## What changed

- **`src/arch/x86/core.s`, `src/arch/arm64/core.s`.** A number, a constant or a
  `create`d address joins a queue of up to eight typed items. The next word folds
  with it, compiles as one short form that holds it, or writes the queue out.
  - `compile_word` is now `compile_ref` followed by `wait_flush`. The outer
    interpreter calls `compile_ref`, and everything else still calls
    `compile_word`, which leaves nothing waiting.
  - New routines: `compile_number`, `wait_push`, `wait_settle`, `wait_flush`,
    `known_word`, `known_fold`, and `known_table` with its `known_` routines.
  - `DEFWORD` takes two more arguments, a `K_` code and the number of inputs.
    They are kept in the source offset, which a primitive does not use.
  - New header flags: `F2_PURE` (Flags2 bit 6) and `F2_WAITS` (bit 7).
  - New state in `compiler_state`: `wait_count`, `wait_direct`, `wait_items`.
    `tail_reset` clears the first two.
- **Both `platform_linux.s`.** Fault recovery forgets what waits.
- **`src/forth/disasm.fs`.** A place inside a buffer shows as `\ buf + 16`.
- **Docs.** Compiler, Core_Primitives, Dictionary, Disassembler, Defining_Words,
  Testing_Framework, the Machine-Code lesson, and a "Built" note in Engine_Plan.

## What `core.fs` gets, the same on both architectures

8 folds and 1529 primitives with an operand built in: `@` 758, `!` 441, `=` 76,
`+` 59, `+!` 48, `>` 39, `<` 32, `-` 18, `and` 17, `pick` 15, `<>` 10, `*` 5,
`u<` 3, `rshift` 3, `lshift` 2, and `or` `c@` `c!` once each.

| Dictionary after `core.fs`, bytes | Before | After |
|---|---|---|
| x86-64 | 163,773 | 158,404 |
| ARM64 | 152,792 | 150,108 |

**Covered** from the benchmark rows: `+` `-` `*` `rshift` `>` `pick` `@` `!` and
the like. **Left as calls:** `cell+` (27 places in `core.fs`) and `cells` (20),
which are colon words; `min` and `max` with one known operand (14); `mod` (5) and
`2*` (3), also colon words; `/`; `2@` and `2!`; and the `=` inside `of`. A `value`
is not an operand yet: `b +` still pushes `b`.

## Decisions

- **`>f32` is not marked pure:** its answer depends on the rounding mode.
- **`literal` `[char]` `to` `is` `(` `\` do not write the queue out** when the
  interpreter runs them, so `5 ( five ) +` is one add. When a program runs one,
  it writes its item out before returning, as the program's code may read HERE.
- **A caught THROW writes the queue out,** since the definition may go on. An
  abort, a fault or Ctrl-C forgets it.
- **`0 +` and `0 lshift` compile their instruction,** so a short stack still
  faults.
- **`+!` in place is one add to memory on x86-64.** The plan found a single add
  slow when a variable sat beside its running stub. That stub no longer runs, but
  please check this one in the benchmarks.
- **One existing test changed:** in "a call after then", `5 drop` became
  `dup drop`, because `5 drop` now compiles to nothing.
- Step 6 needs a new item type, a case in `wait_flush`, and `F2_WAITS` on `if`,
  `while` and `until`. Compiler.md says so under "Adding a Type".

## Tests

- **"Waiting Constants: Results".** `tests/waiting.fs` compiles each word with its
  operands passed on the stack, one known and both known, and compares the three
  over boundary values: 2738 cases for each two-input word.
- **"Waiting Constants: Written Out in Time".** Every boundary in the rule, tail
  calls, locals, `does>`, `postpone`, `[ ]`, what an error leaves behind, and
  stack underflow in 52 forms.
- **"Waiting Constants: What Gets Compiled".** The shapes. These turn the switch
  on themselves.
- **DIS section.** What `dis` names in the new shapes.
- **`tests/check_known_primitives.py`** follows every primitive's code and checks
  the flag, the inputs and that both architectures agree. It runs in the suite.
- **Unit tests:** the exact instructions of the main shapes, nothing left waiting
  after an unfinished line, and more items than the queue holds.

On the untouched compiler the first two sections pass, and 85 tests of the shape
section fail on x86-64 and 78 on ARM64. So results did not change and shapes did.

### Broken on purpose

Each row is one deliberate break, rebuilt and run against the "Waiting Constants"
sections and the unit tests. Numbers are failing integration tests / failing unit
tests. A dash means that break was not run on that architecture.

| What was broken | x86-64 | ARM64 | Caught by, for example |
|---|---|---|---|
| fold: the answer is one too big | 84 / 1 | 84 / 1 | +: the same with its operands known (2738 cases) |
| fold: /mod is marked pure | 2 / 0 | 2 / 0 | not worked out while compiling: /mod and um/mod |
| fold: no check for room | 0 / 1 | 0 / 1 | waiting: more than there is room for |
| fold: - says it has one input | 229 / 0 | - | +: the same with its operands known (2738 cases) |
| no write-out before a call | 238 / 1 | 243 / 1 | +: the same with its operands known (2738 cases) |
| no write-out before LATEST or a bare xt | 1 / 0 | 1 / 0 | written out before the newest word, which does> may still change |
| no write-out before a value | 1 / 0 | 2 / 0 | written out before a value |
| no write-out before a deferred word | 1 / 0 | 1 / 0 | written out before a deferred word |
| no write-out before a does> child | 1 / 0 | 1 / 0 | written out before a does> child |
| no write-out before an immediate word | 229 / 1 | 234 / 2 | +: the same with its operands known (2738 cases) |
| no write-out before a local | 1 / 0 | 1 / 0 | written out before a local |
| no write-out before a store to a local | 1 / 0 | 1 / 0 | written out before to a local |
| no write-out at the end of a line | 1 / 1 | 1 / 1 | written out before ...in front of code |
| a program's LITERAL leaves it waiting | 2 / 0 | 2 / 0 | written out before code that runs after literal |
| compile, and postpone leave it waiting | 1 / 0 | 1 / 0 | written out before code that runs after postpone |
| a caught THROW forgets | 1 / 0 | 1 / 0 | an error caught in the middle keeps the numbers before it |
| a caught THROW leaves wait_direct | 1 / 0 | 1 / 0 | written out before code that runs after a caught to |
| an abort does not forget | 3 / 0 | 3 / 0 | nothing left waiting by an unknown word |
| a fault does not forget | 4 / 0 | 4 / 0 | nothing left waiting by an unknown word |
| write out only the first item | 72 / 1 | - | +: the same with its operands known (2738 cases) |
| 0 + and the like compile nothing (no touch) | 2 / 0 | 1 / 0 | and: the same with its operands known (2738 cases) |
| a shift by 0 compiles nothing (no touch) | 1 / 0 | 1 / 0 | one item too few underflows, in 52 forms |
| a store takes its value from the wrong place | hangs / 1 | - | waiting: v ! is one store |
| the short immediate takes 128 | 191 / 1 | - | +: the same with its operands known (2738 cases) |
| the 32-bit immediate takes 2^31 | 14 / 0 | - | +: the same with its operands known (2738 cases) |
| a wide value stored as 32 bits | 4 / 0 | - | !: the same with its operands known (666 cases) |
| < compares unsigned | 1 / 1 | 1 / 1 | <: the same with its operands known (2738 cases) |
| w@ fetches a byte | 2 / 0 | 2 / 0 | w@: the same with its operands known (24 cases) |
| any address is taken to be in reach | 1 / 0 | - | an address out of reach of the code, in every word that takes one |
| the immediate after an address is not counted | 243 / 0 | - | +: the same with its operands known (2738 cases) |
| pick is one off | 1 / 1 | 1 / 1 | pick with a known index, at every depth |
| the switch does not stop a number waiting | 1 / 0 | 1 / 0 | the switch, turned while something waits |
| dup has no F2_PURE | 1 / 0 | - | the primitives that can be worked out are marked, the same on both architectures |
| the add immediate takes 13 bits | - | 16 / 2 | +: the same with its operands known (2738 cases) |
| the shifted immediate drops its low bits | - | 15 / 1 | +: the same with its operands known (2738 cases) |
| the shifted immediate takes 13 bits | - | 14 / 0 | +: the same with its operands known (2738 cases) |
| a negative immediate adds | - | 13 / 1 | +: the same with its operands known (2738 cases) |
| two runs of ones pass for one | - | 4 / 1 | and: the same with its operands known (2738 cases) |
| a run is rotated the wrong way | - | 3 / 1 | and: the same with its operands known (2738 cases) |
| -1 is taken for a run | - | 3 / 0 | and: the same with its operands known (2738 cases) |
| LDR literal from an unaligned address | - | 2 / 0 | @: the same with its operands known (24 cases) |
| LDR literal out of reach | - | 1 / 0 | an address out of reach of the code, in every word that takes one |
| ADR out of reach | - | 1 / 0 | ...and it is that address |
| ADR loses the two low bits | - | 9 / 0 | @: the same with its operands known (24 cases) |
| `+!` uses the wrong register | - | hangs / 0 | the suite hanging |
| `and` has no short form on ARM64 alone | - | 5 / 1 | one operand known: 7 and |
| moves use the wrong register | - | hangs / 0 | the suite hanging |
| an inlined word after a call passes for the last call | hangs / 0 | 235 / 0 | most of the results section |
| a number after a call leaves the call last | hangs / 0 | 184 / 0 | the same through a variable and a value |

- "Hangs" means the suite did not finish, so no single test can be named.
- **Five breaks went unnoticed at first and got new tests:** the missing room
  check, a program's `literal`/`compile,`/`postpone` leaving items waiting
  (two breaks), a caught THROW leaving `wait_direct` set, and an `ADR` past its reach. The tests
  "waiting: more than there is room for", "code that runs after ..." (four) and
  "...and it is that address" now catch them.
- The ARM64 tail-call breaks damage most definitions, so their high counts say
  "noticed" and do not point at the tail-call tests.

## Same set on both architectures

Three checks. `check_known_primitives.py` compares every flag and code. A counting
build of each compiler, loading `core.fs`, six libraries and the harness, made
6872 folds and 3202 short forms on both, in the same order by hash. `core.fs`
alone also gave equal counts and hashes.

## Switch off equals staging

I compared the dictionary bytes staging's binary and this one produce with
`BASICFORTH_OPTIMIZE=0`, for `core.fs`, six libraries and a file that uses every
construct, with the dictionary at the same address: 256,589 bytes on x86-64 and
246,320 on ARM64. They differ only where a primitive sits at a new address in the
binary (2071 calls and 7 pointers on each). No byte is unexplained.

## Gates

Run as an ordinary user, `FAIL` lines included. The machine was busy with other
work during the baseline runs, and idle for the final one.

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
  FAIL  help [if] prints its entry
1802 passed, 1 failed, 1803 total (optimizations on)
EXIT=2
```

The one failure is the known flaky `help [if]`, and `make` stopped there. It passed
when I reran its section on an idle machine. The other ARM64 suites, run on their
own with `help [if]` failing again on the busy machine:

```
  FAIL  help [if] prints its entry
1802 passed, 1 failed, 1803 total (optimizations on)
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
  FAIL  help [if] prints its entry
1801 passed, 1 failed, 1802 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
```

and `make run-pty-arm64`: `137 passed, 0 failed, 137 total`.

**Final**, `make gates-all` on c2f1535, in a fresh clone with nothing else running:

```
198 passed, 0 failed, 198 total
2070 passed, 0 failed, 2070 total (optimizations on)
137 passed, 0 failed, 137 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
2069 passed, 0 failed, 2069 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
199 passed, 0 failed, 199 total
2059 passed, 0 failed, 2059 total (optimizations on)
137 passed, 0 failed, 137 total
26 passed, 0 failed, 8 skipped, 34 total (optimizations on)
822 passed, 0 failed, 2 expected failures, 824 total
2058 passed, 0 failed, 2058 total (optimizations off)
26 passed, 0 failed, 8 skipped, 34 total (optimizations off)
822 passed, 0 failed, 2 expected failures, 824 total
EXIT=0
```

Only this report was committed after that run. An earlier final run ended in
`EXIT=2`: on ARM64 with the switch off, two of my new `dis` tests expected a name
that `dis` does not give in that mode. The tests were wrong and c2f1535 fixes them.
`help [if]` failed in that run too, while I had other work going.

## Not run here, or uncertain

- **No Pi.** qemu does not show a missing I-cache flush, so the flush in `;` over
  rewritten code is checked by reading only.
- **No benchmarks,** as asked. Sizes above are bytes, not speed.
- **8 lessons are skipped here, before and after,** and SDL was not available, so
  nothing that needs it ran.
- Ctrl-C with items waiting is covered by reading and by the general PTY suite. No
  test times one to land there.
- `dis` may name an address just past a buffer's last byte for that buffer when
  nothing has been defined since. Disassembler.md says so.
