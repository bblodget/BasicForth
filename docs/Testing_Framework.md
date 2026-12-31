# BasicForth — Testing Framework

## Overview

BasicForth uses a layered testing strategy that mirrors the three-layer
architecture. Each layer gets the testing approach that fits it best.

## Test Layers

### 1. Unit Tests — Core Primitives (C Harness)

**What:** Test individual assembly primitives in isolation — stack operations,
arithmetic, number parsing, etc.

**How:** A C program links directly against the assembled `core.o` and calls
primitives as functions. A small helper file for each architecture
(`test_helper_x86.s`, `test_helper_arm64.s`) provides bridge functions that set up
the engine registers (DSP, the top item, the code pointer, `LATEST`) for a call
from C.

**Why C:**
- No external dependencies (no Python, no scripting runtime)
- Same toolchain we already use (gcc + as + ld)
- Cross-compiles for ARM64 just like the main binary
- Direct access to the data stack for precise verification

**Structure:**
```
tests/
  test_basicforth.c       Shared C test harness (both architectures)
  test_helper_x86.s       get/set DSP (R15) for x86-64, and the top item (R14)
  test_helper_arm64.s     get/set DSP (X19) for ARM64, and the top item (X20)
```

**Build:** Each architecture's Makefile provides a `make test` target that
builds and runs the test binary.

**Linking:** `gcc -nostartfiles` or standard `gcc` with `main()`. The test
binary links `core.o` + `test_helper.o` + `test_basicforth.c`. Platform
functions (`platform_emit`, `platform_key`) are stubbed or linked as needed.

**Example test flow:**
1. Initialize DSP to `data_stack_top`
2. Push values onto the stack via DSP manipulation
3. Call a primitive (e.g., `forth_add`)
4. Read DSP and stack contents to verify the result
5. Report pass/fail

### 2. Integration Tests — Full Binary

**What:** Launch the full BasicForth binary, send input via stdin, verify
output. Tests the complete stack: platform layer + core primitives +
interactive behavior.

**How:** `tests/test_integration.sh` pipes Forth commands to the binary
with a 10-second timeout for most checks, and checks output via substring
matching.

**Tests things like:**
- Arithmetic, stack operations, comparisons, logic
- Colon definitions and redefinition
- Control flow (IF/ELSE/THEN, BEGIN/UNTIL, BEGIN/WHILE/REPEAT, RECURSE)
- core.fs words (CR, SPACE, MOD, /, TRUE, FALSE, etc.)
- Number parsing (decimal, hex, binary, negative)
- Error handling (unknown words, compile-only, unresolved/mismatched control flow)
- Return stack operations, case insensitivity
- BYE exit behavior

### 3. Forth Tests

**What:** Test Forth words with programs written in Forth.

**How:** The standard's own core tests in `tests/standard/`, and files such as
`tests/loop_words.fs`, `tests/copies.fs` and `tests/rstack.fs`, which the
integration suite runs.

## Writing an integration assertion

Two helpers match output, and the difference matters more than the names
suggest:

- **`assert_result`** — the default. Strips the prompt and continuation echoes
  before matching, so a test cannot pass on the strength of its own input.
- **`assert_contains`** — matches the raw capture, echo included. For the cases
  that genuinely want a fragment of the whole transcript.

`run_forth` pipes into a REPL, and a REPL echoes what it reads. So with
`assert_contains`, an expected string that also appears in the input passes
whatever the code does — `assert_contains "x" '-1 1 <= .' "-1"` stays green
against a completely broken `<=`. Reach for `assert_result` unless you have a
reason not to.

## Running one section

A full run is ~47 s natively and around two minutes on a Pi, which is a poor
edit-and-check loop:

    ./tests/test_integration.sh --list
    ./tests/test_integration.sh --section VOICE ./src/arch/x86/basicforth

The filter builds a subset — this file's header, the matching sections, and its
summary footer — and runs that, so per-section setup and inline assertions come
along. Most sections take well under a second.

**A filtered run is a development aid, not proof.** Some sections lean
on state an earlier section builds and will fail when run alone; the run labels
itself `FILTERED RUN` at both ends for that reason. Release verification runs
the whole file, which is what the `make` targets do.

## The standard core tests

`make run-standard` runs the core tests that John Hayes wrote for ANS Forth,
and Anton Ertl's tests of `postpone`, which follow them. They are part of
`make gates`. The files are in `tests/standard/`, copied unchanged; its
`README.md` says where each is from.

A test is `{ 1 2 + -> 3 }`: what is left by the words before the arrow has to
equal what is left by the words after it. The tester prints `INCORRECT RESULT:`
or `WRONG NUMBER OF RESULTS:` and the line when it does not, and goes on.

`tests/standard/prelude.fs` is loaded first. It defines the floating-point names
that the tester compiles in any case, loads the tester, and numbers the tests
as they run. `tests/test_standard.py` compares those numbers with the files, so
it can name the line of a failure, and a test that was passed over fails the
run. So does anything but a load to the end with status 0.

**Expected failures** are in `tests/standard/expected-failures.txt`, two lines
each:

    coretest.fs:638 stops  { GT1STRING FIND -> ' GT1 -1 }
        deliberate: `find` takes an address and a length

- `fails` is a test with a wrong answer.
- `stops` is a line that ends the load, with an error or a stack underflow. It
  is left blank in the main run, so that the rest can load. Then it gets a run
  of its own, which has to stop there.
- `fails on ARM64` or `stops on x86-64` applies on that architecture only.
- The reason starts with `deliberate:` for a difference that is meant, `bug:`
  for one that is not, or `missing:` for something that is not there yet.

The run passes when the failures are exactly the ones listed. A failure that is
not listed fails it. A listed one that passes fails it too: when a change makes
one pass, take its two lines out.

The environment is handed on to the Forth as it is, except for the search paths
and session capture, which the runner sets.

`python3 tests/test_standard_selftest.py` checks the runner itself, against a
stand-in Forth that fails, stops, crashes and hangs. `make run-selftest` runs
it and the benchmark script's own check, `tests/bench/test_run.py`; neither
needs a build, and both are part of `make gates`.

## With the optimizations on and off

`make gates` runs the integration, lessons and standard suites twice, the second time
with `BASICFORTH_OPTIMIZE=0`, which compiles every word as a plain call. The
results have to match. Each suite asks the binary which way it is compiling and
prints the answer at the start and beside its counts. To run one suite that
way by hand:

    BASICFORTH_OPTIMIZE=0 make run-integration

## Which primitives have to be called

`tests/check_called_primitives.py` reads a `core.s` and follows every path
through every primitive, to find the ones that work on the return stack below
their own frame. Those need `F2_CALLED` in their header (see "Tail Calls" in
[Compiler.md](Compiler.md)). The integration suite runs it on both files:

    python3 tests/check_called_primitives.py src/arch/x86/core.s

It needs no build, and says which primitive is wrong and which instruction shows
it. A new primitive is checked without being added to any list.

## Which primitives the compiler may work out

`tests/check_known_primitives.py` reads both `core.s` files and follows every path
through every primitive, to find the ones that do nothing but work on the data
stack and registers. Those carry `F2_PURE` in their header, with the number of
items they take (see "Waiting Items" in [Compiler.md](Compiler.md)). It also
checks that the two architectures agree on every flag and code. The integration
suite runs it:

    python3 tests/check_known_primitives.py src/arch/x86/core.s src/arch/arm64/core.s

`tests/waiting.fs` checks the results. It compiles each of those words with its
operands on the stack, with one known and with both known, over values from the
ends of every range, and counts how often the three disagree.

`tests/loop_index.fs` does the same for `i`, which waits too. It compiles a phrase with `i`
and again with `i [ ]`, which has the index pushed, and runs both at the same index.

## Which primitives may be copied

`tests/check_copied_primitives.py` assembles both `core.s` files and reads the
machine code of every primitive, to find the ones whose instructions work
anywhere: no jump, no call, no address, no return stack, one return at the end.
The words that work on the return stack may use it, and may not look for a return
address there.
Those may carry `COPY` in their header (see "Primitives Copied in Place" in
[Compiler.md](Compiler.md)). The integration suite runs it:

    python3 tests/check_copied_primitives.py src/arch/x86/core.s src/arch/arm64/core.s

A primitive that could have the mark and does not is an error, unless `LEFT_OUT`
in the script gives a reason. The script needs the binutils of both architectures.
With one of the two it checks what it can and exits with status 3, and the suite
prints a SKIP line. A CI runner has one, so that line is in `tests/ci-skips.txt`.

The header also says how many items a primitive needs, how many more it
leaves, and where the load is that only looks whether they are there. The script works
all three out from the instructions and compares them.

## Which registers every routine has to keep

The index of a running loop is in RBX and RBP on x86-64, and in X27 and X28 on ARM64
([Conditionals.md](Conditionals.md), "Counted Loops"). A routine that returns with one
of them changed breaks the loop it is called in, however far up that is, so there are
two tests.

`tests/check_kept_registers.py` disassembles a built `basicforth`, follows every path
through every routine to its return, and says which register was not put back:

    python3 tests/check_kept_registers.py src/arch/x86/basicforth

With `--list` it names each routine that uses one. It needs an `objdump` for the architecture and
exits with status 3 without it, which the suite shows as a SKIP. A new routine is checked without
being added to any list. The one list there is, `INNER`, has the routines of the x86-64 compiler
that pass operands to each other in RBX and RBP. A call to one of those counts as a change of
both, so whoever calls it from outside has to put them back.

`tests/loop_words.fs` runs the words. Each line of it is a phrase that runs in the inner of
two loops, with `i`, `j`, the depth and the number of passes compared after it. The phrase is run
straight from compiled code: `evaluate` and the interpreter save the registers themselves, and
would hide a word that does not.

`tests/waiting.fs` compares each copied primitive with the primitive itself, called
by its xt, over the same values as above. `2*`, `cells`, `cell+` and `u>` are also
compared with what they mean, written in Forth.

## Is a missing stack item noticed?

`tests/probe_cases.py` writes definitions that run short of stack items, and checks what
they print. Each holds a copied primitive, or something else the compiler lays down in
place, behind some pushes of its own. For every number of items that is too few, and
every way of having some from the caller and the others from the definition, the answer
has to be `stack underflow`. With just enough there may be none, and a word after it that
needs one more item has to underflow again. The last finds a compiler that thinks there
are more items than there are ("Probes Left Out" in [Compiler.md](Compiler.md)). The
integration suite runs all of its groups. To run one by hand:

    tests/probe_cases.py groups
    tests/probe_cases.py source emitters | basicforth | tests/probe_cases.py check emitters

## Do the words of a block add up?

The compiler keeps the top of the stack in registers between two calls or branches
("Items in Registers" in [Compiler.md](Compiler.md)). `tests/block_cases.py` writes random
phrases of the words that take part, and has each compiled with optimizations and without. Both
are run on the same stack and the same memory, and what they leave has to be the same. It makes
ten kinds:

| Kind | What it is |
|---|---|
| `results` | any of the words, with numbers, addresses, `i`, `if`, loops and calls between them |
| `deep` | many items at once, so that the queue and the registers run out |
| `moves` | nothing but stack words in front of a call, so that all the items change places |
| `faults` | too few items, or an address that cannot be read: the same message, the same stores in front of it, and an empty stack after it |
| `loops` | counted loops whose body is one block, with any step, whose items can stay in registers |
| `loopfaults` | the same with too few items, or an address that cannot be read |
| `locals` | words with `{: :}`, up to 16 names, read and written among the other words |
| `localfaults` | the same with too few items, or an address that cannot be read |
| `localloops` | counted loops with locals in the body |
| `localloopfaults` | the same with too few items, or an address that cannot be read |

The integration suite runs some of each. A longer run by hand takes a count and a seed:

    python3 tests/block_cases.py source results 40000 7 | BASICFORTH_PATH=src/forth \
        src/arch/x86/basicforth 2>&1 | python3 tests/block_cases.py check results 40000 7

It names the shortest phrases that go wrong, with their numbers, and
`tests/block_cases.py show results 12 40000 7` prints number 12 with the stack it needs.

## Standard word coverage

`make coverage` asks the native build which words of the Forth 2012 standard it
defines. For each word set it prints how many are defined out of how many the
standard lists, then the names that are missing, and last a total that counts
each name once.

It is a report and not a gate: missing words do not make it fail, and it is not
part of `make gates`. It fails only when the Forth cannot be run or the run does
not complete. It looks names up without executing them, so a word counted here
is defined, which says nothing about whether it behaves as the standard says.

The names are in `tests/standard-words.txt`. The script behind the target takes
any Forth:

    tests/standard_coverage.py --forth gforth

## Summary

| Layer              | Approach           | Status                          |
|--------------------|--------------------|---------------------------------|
| `core.s`           | C harness (unit)   | 170 tests, both arches          |
| Full binary        | Shell integration  | 1837 x86 / 1757 ARM64           |
| Terminal behavior | PTY harness        | 137 tests, both arches          |
| Lessons + examples | Replay harness     | 34 tests, both arches           |
| Standard core tests | Hayes tester      | 824 tests, both arches          |

The integration counts differ by architecture on purpose. A handful of checks
that verify a property of the *documentation* — identical on both — cost about
10 s each under qemu against 0.08 s natively, so they run only on a native
binary. That includes an ARM64 board, which is native; it is emulation the
skip is avoiding, not the architecture.
