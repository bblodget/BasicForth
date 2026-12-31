# Engine Plan

The order of work on the compiler and the engine: what each step is, what
it needs, how to tell it worked, and what was measured to justify it. The
optimizer path was reopened on 2026-12-21. Steps 1 to 7 are built; step 8 is
decided and comes after the split track.

`docs/Optimizing_BasicForth.md` tells what each built step gained on the
two machines, in order. The reading behind the plan is in `docs/Papers/`. The items themselves, with
their detail, are in `docs/TODO.md` under "Performance / Optimizer"; this
page gives their order and the reasons for it.

## Rules for Every Step

- Each step is an `[ENGINE]` item: one at a time, on a branch named
  `engine/<item>`, both architectures, `make gates-all` and a run on the
  Pi 400 before it merges.
- From step 2 on there is an off switch, and the suites run with the
  optimizations on and with them off. The results have to match.
- `tests/bench/run.py --compare` on the laptop and on the Pi, against the
  baselines below. The numbers go in the item when it closes.
- A step that changes what `dis` shows sweeps `docs/Disassembler.md`,
  `docs/Defining_Words.md` and the Machine-Code lesson in the same branch.
- Each step ships alone. A step that does not show in the benchmarks it
  names is stopped and looked at before the next one starts.

## Baselines

v0.24.0, 2026-12-21, `tests/bench/run.py --more`. Laptop: Ryzen 9 8945HS.
Pi 400: Cortex-A72, with `--loops 20000000`. Programs in ms, loops in ns
per pass. gforth-fast 0.7.3 on the laptop, for scale; its runs were noisy.

| Row | Laptop | Pi 400 | gforth-fast, laptop |
|---|---|---|---|
| `fib` | 104 | 294 | 92 |
| `siev` | 158 | 585 | 76 |
| `matrix` | 28 | 51 | 15 |
| `bubble` | 531 | 1030 | 109 |
| `mandel` | 82 | 178 | 104 |
| `cd16sim` | 618 | 1299 | 301 |
| `fcp` | 1767 | 3824 | 1213 |
| `con drop` (a constant) | 5.5 | 12.7 | |
| `var @ drop` | 8.6 | 14.9 | |
| `i var !` | 31.1 | 13.4 | |
| `1 var +!` | 34.5 | 26.6 | |
| `dfr` (a deferred word) | 12.4 | 16.0 | |
| `pair 2@ 2drop` | 11.5 | 27.8 | |
| `i 1+ 1+ 1+ 1+ drop` | 4.1 | 13.3 | |
| `i 4 + drop` | 1.6 | 1.6 | |

The saved files are `tests/bench/v0.24.0-laptop.json`,
`v0.24.0-pi400.json` and `gforth-fast-laptop.json`.

## What Was Measured First

**Compiling a constant or a variable in place is the largest single
gain.** By hand, with `[ k ] literal` where the source names a variable or
a constant, x86-64, 2026-12-21:

- A sieve written with variables: 15,147 million cycles as written, 2,810
  with its variables and constants as literals. 5.4 times.
- The inner loop of `bubble`: 148 cycles a pass as written, 74 with its one
  constant as a literal, 26 with `2@` and `2!` in machine code as well.

**It also removes most of the false sharing, with no change of layout.** A
store next to running code costs about 125 cycles on x86-64. The code it
sits next to is its own word's stub, and a stub that compiled code no
longer calls never runs.

**Padding was tried and is not in the plan.** A `create`d body on its own
64-byte line, with every header starting a line too, took `i v !` from 160
cycles to 65, a sort of 1000 lines from 682 million cycles to 543, and the
sieve from 15,147 to 12,415. It cost 26 KB of the 382 KB free and 5% at
startup, made the stub call itself dearer (`v drop` from 30 cycles to 51,
since a 64-aligned address puts costly bytes in the stub's cell), did
nothing for a value, and added nothing at all once the sieve's variables
were literals. The gates passed on that build, so no test depends on where
a body or a header lands.

**Where the time goes.** A profile of three programs on x86-64, from the
reading session and not repeated here: about 60% of the cycles are in
primitives, mostly tiny ones (`+`, `@`, `!`, `dup`, `and`, `swap`), 26 to
30% in colon words, and 8 to 11% in `forth_lit`. These programs only
compute. A game that waits for its next frame gains less.

**The Pi differs.** It has no store penalty next to code, so the split
buys it no speed. A constant costs it 12.7 ns and each `1+` in a chain
about 3.3 ns, against 1 ns on the laptop: the stub and the trip through
memory for every stack item are what cost there.

## The Steps

### 1. Small wins that depend on nothing

- `2@`, `2!` and `+!` as primitives, on both architectures. Expect little
  from `+!` alone: `1 var +!` takes 34.5 ns on the laptop and `i var !`
  alone takes 31, so most of it is the variable, which step 3 removes.
- x86-64 comparisons that make their flag with no jump, as the ARM64 ones
  do. Six primitives.
- **Shows in:** `bubble`, `pair 2@ 2drop`.

**Built 2026-12-21.** Nine x86-64 comparisons were converted, not six:
`u<`, `u<=` and `u>=` had the same jump. Against the v0.24.0 baselines:

| Row | Laptop | Pi 400 |
|---|---|---|
| `bubble` | 316 ms, 0.59x | 570 ms, 0.55x |
| `pair 2@ 2drop` | 6.2 ns, 0.53x | 15.7 ns, 0.57x |
| `1 var +!` | 25.8 ns, 0.75x | 13.8 ns, 0.52x |
| `siev` | 132 ms, 0.84x | 585 ms, 1.00x |
| `fib` | 95 ms, 0.91x | 299 ms, 1.02x |
| `cd16sim` | 553 ms, 0.89x | 1304 ms, 1.00x |

- The laptop's smaller gains on `siev`, `fib` and `cd16sim` are the
  comparisons. The Pi's comparisons did not change, and those rows did
  not move there.
- On x86-64 `+!` is a load, an add and a store. A single add to memory
  was slower than the old Forth word wherever the variable sat beside its
  own stub, by about 70 cycles a call.
- **Where a variable lands still decides its cost on x86-64.** The same
  `var @ drop` loop takes 6 to 12 ns as the variable moves through eight
  positions, in v0.24.0 and after this step alike. Removing three
  definitions from `core.fs` moved every later address, so a row for one
  variable can rise or fall by that much with no change to the code it
  runs: `var @ drop` read 1.40x in this step's laptop run for that
  reason. Step 3 ends it for compiled references.

### Before step 2: the standard test suite

The core tests most Forth systems run, in the gates on both
architectures, with a list of expected failures (`docs/TODO.md`, under
Queued). From step 2 on they run with the optimizations on and off like
the other suites, and they exercise the standard's corners where the
suites here follow what BasicForth happens to do. Not an `[ENGINE]` item
unless a fix it turns up is one, so it can run beside step 1.

### 2. Groundwork in the compiler

No speed gain. Every later step stands on it.

- **One place that decides how a word compiles.** One site on each
  architecture compiles an ordinary word reference today, and `compile,`
  is a second way in. Both go through the new place.
- **The kind of word, from the header.** The type code in Flags2 knows
  `defer`, `value` and `:noname`; it gains a constant, a variable or other
  `create`d word, and a `does>` word. A table of compile routines indexed
  by type, with no new header field.
- **The header in hand at that place.** `find` gives the compiler an xt
  and a flag, and `compile,` gets only an xt; the type is in the header,
  and the way back today is a walk of the whole dictionary. The compile
  path keeps the header it just found. `compile,` on a bare xt falls back
  to a call, which is always correct. So does a word deferred with
  `postpone`: the code it compiles today holds the xt, and holding the
  header there would change compiled code, so that is left to step 3.
- **An off switch** that every later step respects: the plain mode a
  debugger's single-stepping needs, and half of every test run.
- **No record of what was compiled in place.** Step 3 first tries to have
  `dis` name an address by looking it up in the dictionary, and adds a
  record only if that falls short.
- **Compiler state that can be saved and restored,** so a definition can
  later be compiled inside another (quotations).
- **Done when:** with the switch on and nothing yet using it, compiled code
  is byte for byte what it is today.

**Built 2026-12-21.** `compile_word` on each architecture takes the xt and
the header and jumps through `compile_table`, 16 entries indexed by the
type code, every one a plain call. Type codes 4 (constant), 5 (`create`)
and 6 (`does>`) join 1 to 3. The switch is the flag at `(optimize)`,
cleared at startup by `BASICFORTH_OPTIMIZE=0`; the public word is `optimize`.
`make gates` runs the integration, lessons and standard suites both ways.

- **Byte for byte:** the dictionary after `core.fs`, and after four more
  files, differs from the build before it only in the 301 and 406 type
  codes, on both architectures, and not at all between switch on and off.
- **Compiler state** is one block with a save and a restore routine that
  nothing calls yet. Outside it, and so a quotation's to handle: LATEST
  and HERE, control-flow items on the data stack, the recovery anchor's
  meaning, source spans, the locals frame, and the capture log's own
  state in `core.fs`. `docs/Compiler.md` has the list.
- **Where the x86-64 primitives sit decides their speed too.** 38 bytes
  added ahead of them in `main.s` slowed `fib` 5% and `mandel` 8% with
  compiled code unchanged. They now start on a 64-byte line, so code
  added before them does not move them. The Pi showed no such effect and
  has no alignment.
- **Benchmarks:** no row moved beyond its spread on the laptop or the Pi.

### 3. Constants, variables and their kin compiled in place

A compiled reference stops calling the word's stub.

- A constant compiles its number as an immediate.
- A variable or other `create`d word compiles its body address: an immediate on
  x86-64, one `ADR` on ARM64, which is shorter than building the number.
- A value compiles a load from its cell. Not its number, which `to` can
  change.
- A `does>` word compiles its body address and a call to the shared code.
- A deferred word compiles a call through its cell.
- `postpone` keeps the header, so what it compiles later goes by type too.
- A reference to LATEST stays a call, since `does>` can still change that word.
- The word itself stays as it is, for `'`, `execute`, `>body`, `to` and
  `is`. Nothing moves, so no layout changes in this step.
- **Needs:** 2. Care with a word `does>` changes after it is `create`d,
  and with `dis`, whose literal calibration reads a constant's stub.
- **Shows in:** `bubble`, `siev`, `cd16sim`, `fcp`, and the `con`, `var`,
  `val`, `cr8` and `dfr` rows on both machines.

**Built 2026-12-22.** Against the v0.24.0 baselines, programs in ms and
loops in ns; gforth-fast 0.7.3 on the laptop for scale:

| Row | Laptop | Pi 400 | gforth-fast, laptop |
|---|---|---|---|
| `fib` | 97, 0.92x | 291, 0.99x | 92 |
| `siev` | 119, 0.75x | 530, 0.91x | 76 |
| `matrix` | 13.0, 0.47x | 36, 0.72x | 15 |
| `bubble` | 66, 0.12x | 496, 0.48x | 109 |
| `mandel` | 56, 0.68x | 169, 0.95x | 104 |
| `cd16sim` | 218, 0.35x | 727, 0.56x | 301 |
| `fcp` | 545, 0.31x | 2203, 0.58x | 1213 |
| `con drop` | 0.5, 0.09x | at the floor | |
| `var @ drop` | 1.3, 0.15x | 1.5, 0.10x | |
| `i var !` | 0.8, 0.03x | 1.1, 0.08x | |
| `1 var +!` | 0.9, 0.03x | 1.2, 0.04x | |
| `dfr` | 0.5, 0.04x | 0.6, 0.04x | |
| `cr8 drop` (a `does>` child) | 2.0, 0.27x | 3.9, 0.24x | |
| `pair 2@ 2drop` | 1.5, 0.13x | 1.6, 0.06x | |

- **What a reference costs in the dictionary:** a call is 5 bytes on
  x86-64 and 4 on ARM64. In place, a constant or body address is 11
  bytes (17 for a wide number) and 8; a value 14 and 8; a deferred word
  6 and 8; a `does>` child 16 and 12. `core.fs` grew 8.3 KB on x86-64
  and 5.7 KB on ARM64, leaving 360 KB and 370 KB free.
- **The store penalty is gone with the stub call,** as the hand
  measurement said: `i var !` fell from 30 ns to under 1 on the laptop
  with nothing moved.
- **The laptop gains more than the Pi** on the programs. What is left on
  the Pi is the call to each primitive and the trip through memory for
  each stack item: `i 1+ 1+ 1+ 1+ drop` is 13.3 ns there, unchanged.
- **With the switch off** the dictionary is what it was before this
  step, apart from 13 bytes (14 on ARM64) in the two words of `core.fs`
  that `postpone` a non-immediate word.
- **A deferred word now jumps to its action** in its stub as well, so the
  action finds the caller's return address on top however the word was
  reached. Before this step the stub was a frame of its own, and a
  reference compiled in place would have differed from one run with
  `execute` or with the switch off.
- **`dis` names what it can find:** an address compiled in place is
  looked up in the dictionary when `dis` runs, and nothing is recorded
  at compile time. Two limits: on ARM64 the cell address inside a
  compiled `to` or `is` is built by two instructions and is not named;
  and a plain number that happens to equal such an address is named as
  if it were one.
- **ARM64 reaches a body or cell with `ADR` or a literal `LDR`,** which
  span 1 MB. The dictionary is 512 KB and the build stops if it grows
  past that reach. The split track has to answer this when code and
  data part.
- **Seen and not chased:** on the Pi `i 7 / drop` and `i 7 mod drop`
  have read about 1 ns higher (8.4 against 7.3) since step 2, with no
  change to those primitives. Step 2 found that where the x86-64
  primitives sit decides their speed; the ARM64 ones were not aligned.

### 4. Tail calls

A definition that ends in a call ends in a jump. On ARM64 the return
address is restored first.

- **Needs:** 2. The compiler tracks that the last thing compiled was a
  call. Plain mode turns it off, since it hides a caller from a backtrace.
- **Shows in:** `tail3`, `fib`, `mandel`, `cd16sim`, `fcp`.

**Studied 2026-12-22, not built.** An x86-64 prototype is on the branch
`scratch/tail-calls-prototype`; nothing was built for ARM64.

*How many qualify.* Counted from compiled code. `core.fs` has 469 colon
definitions and 887 returns; 675 of the returns (76%) can become jumps,
and 402 definitions change. `cd16sim` 117 of 138 definitions, `fcp` 220
of 273. The dictionary shrinks by 570 bytes.

*What it is worth,* laptop, against the build after step 3: `mandel` 56
to 43 ms, `fcp` 543 to 490, `cd16sim` 216 to 196, `fib` 96 to 87,
`tail3` 3.0 to 0.7 ns. `siev` and `bubble` do not gain and read 1 to 5%
slower. Most of the gain is in jumps to primitives: with colon words
only, `cd16sim`, `fcp` and `fib` do not move.

*The risk is real.* The callee finds its caller's frame gone. Only the
callee matters: the caller's own return-stack use comes out the same.
Two looser rules were built and each changed a program's output, and the
integration suite passed them exactly as it passed the sound one, so the
suites do not guard this change as they stand.

- "Any callee but `>r` `r>` `r@`": `: a1 65 emit r> drop ; : a2 a1 ;
  : a3 a2 66 emit ; : a4 a3 67 emit ;` prints `AC` where it printed
  `ABC`.
- "The callee's own body has no return-stack word": `: b1 r> r> 2drop ;
  : b2 b1 68 emit ; : b3 b2 ; : b4 b3 69 emit ; : b5 b4 70 emit ;`
  prints `F` where it printed `EF`.

*The rule that held: a clean bit that carries through calls.* A
definition is clean when it has no `>r`, `r>`, `r@`, `execute`, deferred
word or bare `compile,`, no `i`, `j` or `unloop` outside a loop, and
calls only clean words. The last call may become a jump when the callee
is a clean colon word, a primitive other than the few that depend on
being called (`>r` `r>` `r@`, `forth_lit`, the `s"` runtime, `(does>)`),
a `does>` child of a clean defining word, or `recurse` in a clean word.
One bit in Flags2 and six cells of compiler state. In `core.fs` 249
words are clean, 81 use a return-stack word themselves, 5 use `execute`
or a deferred word, and 134 are unclean only through a callee.

*What a program can still notice with that rule:*

- Tail recursion stops using return stack. `: d dup if 1- recurse then
  ;` with ten million finishes where it overflowed, and `: d recurse ;`
  loops until Ctrl-C where it crashed. So a program can work with the
  switch on and overflow with it off.
- Two holes, both measured: `unloop unloop exit` inside one loop, and
  machine code laid down by hand inside a definition (`[ $58 c, ]`).
- `dis` shows a final `jmp` and often no `ret`. Nine tests pin the shape
  of compiled code or read the flags byte unmasked, and the Machine-Code
  lesson, `docs/Compiler.md` and `docs/Disassembler.md` say a definition
  ends in `ret`.
- Nothing in BasicForth walks return addresses today, so error reports,
  `catch`, Ctrl-C and fault recovery are unchanged. A debugger's
  backtrace loses the caller.

*ARM64, from reading the code:* `BL foo; LDP; RET` becomes `LDP; B foo`,
8 bytes for 12, which is what a deferred word's stub does now. A return
that a branch also lands on cannot be converted there, since the `LDP`
has to come first: that gives up 52 of the returns in `core.fs` and
about half of `fib`'s gain.

*Decided 2026-12-22:*

1. A deferred word or `execute` as the last call stays a call, so an
   action ending in `r> drop` keeps leaving the deferred word's caller.
2. Primitives may be jumped to, all but the few that depend on being
   called. Each of those carries a flag in its header, so a test can
   check the list.
3. A return that a branch also lands on is left alone on both
   architectures, so they compile the same shape. It can be added for
   x86-64 later.
4. Both holes are closed in the compiler: `unloop` is counted against
   loop depth, and a definition that lays down bytes by hand with `c,`
   or `,` is not eligible.
5. Tail recursion is a feature. A tail-recursive word runs in constant
   return stack with the optimizations on and may overflow with them
   off, and the docs say so.

The step starts with tests for the return-stack cases above, since the
suites passed both unsound rules.

**Built 2026-12-22,** on both architectures and as decided.
[Compiler.md](Compiler.md) has the rules under "Tail Calls". Against the
baselines saved after step 3 (`tests/bench/step3-*.json`):

| Row | Laptop | Pi 400 |
|---|---|---|
| `fib` | 95 ms, 0.98x | 295 ms, 1.01x |
| `siev` | 120 ms, 1.00x | 515 ms, 0.96x |
| `matrix` | 12.5 ms, 0.96x | 35.6 ms, 0.97x |
| `bubble` | 65 ms, 1.01x | 490 ms, 0.98x |
| `mandel` | 42 ms, 0.75x | 167 ms, 1.01x |
| `cd16sim` | 197 ms, 0.91x | 699 ms, 0.96x |
| `fcp` | 487 ms, 0.89x | 2056 ms, 0.93x |
| `tail3` | 1.0 ns, 0.31x | 9.8 ns, 1.44x |

- **On the Pi a wrapper got slower.** `tail3` is three words that each
  only call the next. Each now saves its return address and loads it
  back in the next instruction, then jumps, and the Cortex-A72 pays for
  a load that follows its own store that closely. A word that makes no
  call of its own needs no saved return address at all, and since
  2026-12-23 has none ([Compiler.md](Compiler.md), "ARM64: No Saved Return
  Address Without a Call"): `tail3` is 3.0 ns.

| `core.fs`, optimizations on | x86-64 | ARM64 |
|---|---|---|
| colon definitions | 466 | 466 |
| ways out of them | 886 | 886 |
| ways out that are jumps | 620 | 620 |
| definitions with a jump | 365 | 365 |
| clean definitions | 246 | 246 |
| dictionary, bytes | 162,941, was 163,511 | 151,968, was 154,424 |

- **The two architectures convert the same returns,** compared word by word
  over `core.fs` and seven libraries: 1110 jumps in 883 definitions on each.
- **Fewer than the 675 counted in the study,** mostly for decision 3: the
  prototype converted returns that a branch also lands on.
- **With the switch off** the code is byte for byte what it was. Only the
  flags byte of the headers differs.
- **Five primitives carry the flag:** `>r` `r>` `r@` `lit` and `execute`. A
  script reads both `core.s` files and checks the list against the code.
- **`recurse exit` is rewritten at `;`,** since only then is it known whether
  the definition is clean.
- **More makes a word unclean than the study listed:** a branch between an
  `unloop` and its `exit`, `exit` with a loop open, and `i` after an `unloop`.
- **Hand-laid code after an early `exit`** does not undo a jump that `exit`
  has already compiled. It does not need to: that jump depends on its callee
  only.

### 5. Waiting constants, then folding

A literal waits in place of being compiled at once.

1. Fold `1024 4 *` into one number.
2. Use one known input: `4 +` as a single add, `v @` as a single load,
   `9 to b` as a single store. Probably the larger gain.

- **Needs:** 2 and 3. Each waiting item is an entry with a type (constant,
  address, later a comparison), not a plain number.
- **The rule:** everything waiting is written out before any call, branch
  target or immediate word. `if`, `while` and `until` are the exception,
  for step 6.
- **Shows in:** `matrix`, `mandel`, `cd16sim`, `i 4 + drop`.

**Built 2026-12-22,** on both architectures. [Compiler.md](Compiler.md) has the
rules and the shapes under "Waiting Items". Against the baselines saved
after step 3, so steps 4 and 5 together; the last two columns are the
whole plan so far against v0.24.0:

| Row | Laptop | Pi 400 | Laptop, of v0.24.0 | Pi, of v0.24.0 |
|---|---|---|---|---|
| `fib` | 77 ms, 0.80x | 262 ms, 0.90x | 0.74x | 0.89x |
| `siev` | 107 ms, 0.89x | 508 ms, 0.95x | 0.68x | 0.87x |
| `matrix` | 11.5 ms, 0.88x | 32.3 ms, 0.88x | 0.41x | 0.64x |
| `bubble` | 66 ms, 1.03x | 500 ms, 1.00x | 0.13x | 0.49x |
| `mandel` | 28 ms, 0.50x | 168 ms, 1.02x | 0.34x | 0.94x |
| `cd16sim` | 176 ms, 0.81x | 665 ms, 0.92x | 0.28x | 0.51x |
| `fcp` | 373 ms, 0.68x | 1917 ms, 0.87x | 0.21x | 0.50x |
| `i 4 + drop` | 0.65 ns, 0.46x | 1.35 ns, 0.84x | | |
| `var @ drop` | 0.55 ns, 0.36x | at the floor | | |
| `1 var +!` | 0.77 ns, 0.76x | 0.57 ns, 0.49x | | |

- **Against gforth-fast 0.7.3 on the laptop** BasicForth is now ahead on
  six of the seven programs (`fcp` 373 ms against 1216, `mandel` 28
  against 104); `siev` is behind, 107 ms against 78.
- **`mandel` does not move on the Pi.** Its loop is stack shuffling and
  multiplies through called primitives, which this step does not touch
  and step 7 does.
- **Start-up grew** from 14.7 ms to about 18 on the laptop and from 77
  to 83 on the Pi since step 3: `postpone` is a Forth word now, and
  `core.fs` has the CORE EXT words. Not from this step, whose own build
  starts no slower.
- **x86-64 primitives are aligned now.** Merged alone, this step ran as
  fast as before; merged with two unrelated branches that added
  primitives, `bubble` ran 11% slower, because `2@` had moved across a
  cache line. Every x86-64 primitive now starts on a 16-byte boundary
  (`docs/Core_Primitives.md`), which brought `bubble` back and took
  `fcp` from 0.75x to 0.68x and `cd16sim` from 0.88x to 0.81x.

| `core.fs`, optimizations on | x86-64 | ARM64 |
|---|---|---|
| folds | 8 | 8 |
| primitives compiled with an operand built in | 1529 | 1529 |
| ... `@` | 758 | 758 |
| ... `!` | 441 | 441 |
| ... `=` `<>` `<` `>` and `u<` | 160 | 160 |
| ... `+` and `-` | 77 | 77 |
| ... `+!` | 48 | 48 |
| ... everything else | 45 | 45 |
| dictionary, bytes | 158,404, was 163,773 | 150,108, was 152,792 |

- **`core.fs` folds little.** Its sums on two numbers are nearly all `cells`,
  and that is a colon word, as `cell+` is. In 47 places a known operand meets one
  of the two, and both are still called. So are `mod` (5 places) and `2*` (3).
  Making `cells` and `cell+` primitives, or inlining short colon words, is what
  would change it.
- **Left as calls with a known operand:** `min` and `max`, in 14 places, since
  each needs a compare and a move as well as the constant. `2@` and `2!` never
  meet a known address in `core.fs`. `of` is an immediate word, so the number in
  front of it is written out first.
- **A value is not an operand yet.** `b +` still pushes `b` and calls `+`. The
  queue holds numbers and addresses, and a value would be a third type: the
  contents of a cell, to be loaded.
- **`+!` compiled in place is a single add to memory on x86-64.** The primitive
  stays a load, an add and a store, for the reason given under step 2: the single
  add was slow where a variable sat beside its own running stub. A compiled
  reference no longer runs the stub.

### 6. Compare and branch as one

`5 < if` becomes a compare and a conditional jump.

- **Needs:** 5.
- **Shows in:** `fcp`, `bubble`, `fib`. Less on ARM64.

**Built 2026-12-22,** on both architectures. [Compiler.md](Compiler.md) has the
rules and the shapes under "A Comparison and Its Branch". On the laptop, two runs
against the baselines saved after step 5 (`tests/bench/step5-laptop.json`):

| Row | Laptop | Of step 5 |
|---|---|---|
| `fib` | 69.0, 69.2 ms | 0.94x, 0.94x |
| `siev` | 99.8, 102.0 ms | 0.99x, 1.01x |
| `matrix` | 10.9, 10.7 ms | 0.99x, 0.97x |
| `bubble` | 47.7, 48.6 ms | 0.70x, 0.71x |
| `mandel` | 27.5, 28.5 ms | 0.98x, 1.02x |
| `cd16sim` | 175.9, 177.4 ms | 1.00x, 1.01x |
| `fcp` | 363.5, 366.7 ms | 0.98x, 0.99x |

- **`fcp` moves little.** Most of the tests in its source are not comparisons but
  `and if`, or a flag from a colon word such as `edge?`.
- **On the Pi 400,** against `tests/bench/step5-pi400.json`: `bubble` 405 ms,
  0.82x; `fib` 227 ms, 0.87x; `fcp` 1850 ms, 0.96x; the other four between
  0.99x and 1.00x.

| `core.fs`, optimizations on | x86-64 | ARM64 |
|---|---|---|
| branches of `if`, `while` and `until` (and `of`) | 813 | 813 |
| ... taken together with a comparison | 451 | 451 |
| ... ... a comparison with 0 | 279 | 279 |
| ... ... with another known operand | 100 | 100 |
| ... ... of two stack items | 72 | 72 |
| ... on a plain flag | 362 | 362 |
| dictionary, bytes | 157,299, was 161,420 | 150,432, was 152,716 |

- **With the switch off** the dictionary is byte for byte what it was, apart from
  the addresses of primitives that moved in the binary.
- **`u>` is still called,** and with it the 9 places in `core.fs` where `u>` stands
  in front of one of the three. It is a colon word, `swap u<`. Making it a
  primitive with a `K_` code would take it in, but it would also change the
  dictionary with the switch off.
- **`and if` is the next largest group** that could be one test and jump, 18 places
  in `core.fs`. A comparison in front of `0= if`, 18 more, still makes a flag that
  the `0=` tests.
- **`of` and `?do` are as they were.**

### 7. Short primitives copied in place

Copied from the real primitive, with a mark set by hand that says it may
be copied, a padding test that catches a wrong mark, and a size limit.

- **Needs:** 2, and an audit of the ARM64 primitives.
- **Watch:** code size. `cd16sim` already uses about 300 KB of the
  dictionary. The limit, and whether the dictionary grows, are settled by
  measuring.
- **Shows in:** `cd16sim`, `mandel`, `i 1+ 1+ 1+ 1+ drop`.

**Built 2026-12-22,** on both architectures. [Compiler.md](Compiler.md) has the
rules and the list of words under "Primitives Copied in Place". Sixty-two
primitives carry the mark. The six return stack words among them are a change of
their own, since x86-64 needs a second form of each. On the laptop, two runs of
each build:

| Row | Step 6 | Copied, without the return stack words | With them | Of step 6 |
|---|---|---|---|---|
| `fib` | 69.5, 69.7 ms | 21.0, 22.0 ms | 22.7, 22.9 ms | 0.33x |
| `siev` | 102.2, 102.8 ms | 46.8, 46.1 ms | 41.6, 41.5 ms | 0.41x |
| `matrix` | 10.9, 10.9 ms | 5.0, 4.9 ms | 3.1, 3.2 ms | 0.29x |
| `bubble` | 50.9, 47.8 ms | 35.8, 36.7 ms | 35.8, 38.7 ms | 0.76x |
| `mandel` | 27.7, 27.7 ms | 14.4, 14.0 ms | 10.7, 11.0 ms | 0.39x |
| `cd16sim` | 180.3, 178.2 ms | 83.4, 82.6 ms | 84.6, 84.7 ms | 0.47x |
| `fcp` | 372.2, 368.5 ms | 198.2, 199.2 ms | 194.5, 195.0 ms | 0.53x |
| `i 1+ 1+ 1+ 1+ drop` | 3.8, 3.7 ns | 0.7, 0.6 ns | 0.8, 0.7 ns | 0.20x |

- **The size limit is 24 bytes, 6 instructions on ARM64.** Three were measured,
  without the return stack words. Times are the first of two runs:

| Limit, bytes and instructions | None copied | 12 and 3 | 16 and 4 | 24 and 6 |
|---|---|---|---|---|
| `fib` | 70.1 ms | 23.9 ms | 21.9 ms | 21.1 ms |
| `siev` | 100.9 ms | 62.8 ms | 53.1 ms | 46.0 ms |
| `matrix` | 10.9 ms | 6.8 ms | 4.9 ms | 5.0 ms |
| `bubble` | 50.0 ms | 54.5 ms | 44.8 ms | 35.5 ms |
| `mandel` | 27.5 ms | 19.7 ms | 13.8 ms | 14.3 ms |
| `cd16sim` | 176.6 ms | 96.5 ms | 82.1 ms | 83.8 ms |
| `fcp` | 365.5 ms | 218.7 ms | 203.1 ms | 197.8 ms |
| `core.fs`, x86-64 | 157,299 | 164,856 | 166,968 | 170,024 |
| `core.fs`, ARM64 | 150,432 | 159,880 | 165,400 | 169,016 |

  From 16 to 24 bytes `core.fs` grows by 3 KB, `bubble` gains 21% and `siev` 13%.
  It is also the smallest of the three at which every marked word fits on both
  architectures, so that both copy the same ones.

- **Dictionary used, in bytes.** The 512 KB are enough: `cd16sim` leaves 43 KB.

| After loading | x86-64 | ARM64 |
|---|---|---|
| `core.fs` | 171,128, was 157,299 | 170,232, was 150,432 |
| `cd16sim` | 480,645, was 463,365 | 478,208, was 453,816 |
| `fcp` | 292,237, was 271,973 | 295,512, was 266,408 |

| `core.fs`, optimizations on | x86-64 | ARM64 |
|---|---|---|
| references copied | 2609 | 2609 |
| ... `dup` | 433 | 433 |
| ... `drop` | 350 | 350 |
| ... `2drop` | 266 | 266 |
| ... `+` | 175 | 175 |
| ... `r>` `>r` `r@` | 303 | 303 |
| ... `2dup` | 120 | 120 |
| ... `over` | 116 | 116 |
| ... `swap` | 112 | 112 |
| ... `c@` | 105 | 105 |
| ... `@` | 99 | 99 |
| ... `1+` | 69 | 69 |
| ... `-` | 59 | 59 |
| ... `nip` | 57 | 57 |
| ... `1-` | 44 | 44 |
| ... the other 32 that occur | 301 | 301 |
| primitives still called | 649 | 649 |

- **The padding test became a check of the machine code.**
  `tests/check_copied_primitives.py` disassembles every primitive in both
  `core.s` files. It catches an address or a jump in a marked one, and also a
  primitive that could be marked and is not.
- **Left as calls, and why.** `type` (134 places) and the file and parsing words
  do real work, so the call is not what they cost. `?dup` (26) has a branch in it
  (it is laid down in place since 2026-12-28).
  `base` (18), `>in` (18) and `state` (12) hold the address of a variable:
  compiling them as an address, as a variable is, is what would help them.
  `depth`, `/`, `mod` and `popcount` are too long, or trap, or use an address.
- **`cells`, `cell+` and `u>` are still called,** being colon words, though
  `cell+` is one add and a return.
- **The primitives that `of` and `endcase` lay down are still calls.** They are
  compiled by the assembly itself and not as references.
- **ARM64 definitions that no longer call anything** do not save and restore
  the return address (built 2026-12-23, after this step; the step 7 columns
  here are from before it). On the Pi 400 against step 7, three runs: `tail3`
  0.31x to 0.35x, `matrix` and `mandel` 0.92x to 0.93x, `fcp` 0.97x, `cd16sim`
  0.94x, 0.94x and 1.00x, the rest within spread.
- **With the switch off** the dictionary is byte for byte what it was, apart from
  the addresses of primitives that moved in the binary.
- **On the Pi 400 it moved two programs and left the rest.** Three runs,
  against step 6:

| Row | Step 6 | Step 7 | Of step 6 |
|---|---|---|---|
| `fib` | 228 ms | 180 to 181 ms | 0.79x |
| `siev` | 508 ms | 450 ms | 0.89x |
| `matrix` | 32.5 ms | 32.0 to 32.4 ms | 0.99x to 1.00x |
| `bubble` | 408 ms | 395 to 409 ms | 0.97x to 1.00x |
| `mandel` | 168 ms | 163 ms | 0.97x |
| `cd16sim` | 652 ms | 673 to 675 ms | 1.03x |
| `fcp` | 1845 ms | 1800 to 1807 ms | 0.98x |
| `i dup drop drop` | 4.0 ns | 1.1 ns | 0.27x |
| `i 1+ 1+ 1+ 1+ drop` | 13.5 ns | 13.4 ns | 0.99x |

  The return stack words change none of these rows there, and neither does
  the limit: 12, 16 and 24 bytes gave the same times within 2%. Four `1+`
  take 13.4 ns with the calls and without them. Each one loads the top of
  the stack from memory, adds, and stores it back, and the next has to wait
  for that store; on the Cortex-A72 the time is in that chain and the calls
  ran beside it. That is the reading, not a measurement, and it is the case
  for the top of the stack in a register (step 8).
- **`cd16sim` is 3% slower on the Pi 400,** in every run, with either limit
  and with or without the return stack words. Not tracked down.
- **Against gforth-fast on the laptop** (the baseline table above): every
  program row is now the faster one, `fcp` 193 ms against 1213.

### 8. Measure again, then decide

- **Top of stack in a register: to be built, after the split track.**
  *Decided 2026-12-23,* on both architectures, with stack underflow kept
  exact. Measured first on nine kernels built by hand both ways (branch
  `scratch/tos-experiment`, `scratch/tos/REPORT.md`). With the register
  and the probe below, on the Pi 400: 0.56x to 0.65x on `fib`, `bubble`,
  the sieve, `juggle` and `mix`, and 0.26x on `i 1+ 1+ 1+ 1+ drop`.
  Without the probe on the laptop: about 0.9x on `fib`, `bubble` and the
  sieve, and two kernels slower (1.08x and 1.19x).

  It changes nearly every primitive, and `catch`, `throw`, `.s`, `pick`,
  `execute`, the call into C and the thread trampoline. R14 and X20, which
  the experiment used for the top, are scratch registers today.

  **Underflow.** Today a word touches the slot of the deepest item it
  needs, and the guard page past the base of the stack faults when the
  item is not there. With the top in a register a word that leaves a
  result does not touch that slot, and misses being one item short: `dup`
  and `1+` on an empty stack, `+` and `over` with one item. Each such
  word gets one load of that slot, its value unused (the probe), as
  `drop` has today. The fault handler does not change.
  Both have it: [ARM64](#step-8-on-arm64-built) and
  [x86-64](#step-8-on-x86-64-built).
- **Inlining colon words.** Needs nested locals.
- **The registerized `loop`** that was once to come first: an empty loop
  from 0.41 s to 0.36 s by estimate, so it waits for this measurement.

#### Step 8 on ARM64, Built

*2026-12-23.* The top item of the data stack is in X20 on ARM64, and X19 points
to the second one. [Core_Primitives.md](Core_Primitives.md#the-top-item-is-in-a-register)
has the layout and the rules. In short:

- **The depth is counted as before,** `(sp0 - X19) / 8`. The first push onto an
  empty stack stores whatever X20 holds in the cell right under `sp0`, which
  nothing uses.
- **Underflow is exact.** A word that takes N items reads the cell that is there
  only with N items, before it stores anything. Words that have no such read of
  their own have a probe. The guard pages and the fault handler are the same.
- **`stack.inc` has the macros** for a push, a pop, a drop and the probe.
- **The top goes along with X19** in `catch`, `throw`, an aborted definition, the
  call into C and the thread trampoline.
- **What changed size.** In the compiled code of `core.fs`, 91,004 bytes became
  87,032. A push is still two instructions, and a pop is two where it was one, so a
  plain `if` grew from 8 bytes to 12, and `v !` from 12 to 16. `+` went from 16 to
  12, `4 +` from 12 to 8, `drop` from 8 to 4, and an `i` stayed at 8.

On the Pi 400 (`tests/bench/tos-pi400.json`, against
`split5-pi400.json`), in ms:

| | Before | After | |
|---|---|---|---|
| fib | 180.4 | 111.4 | 0.62x |
| siev | 460.8 | 307.5 | 0.67x |
| matrix | 29.9 | 18.1 | 0.60x |
| bubble | 411.5 | 248.7 | 0.60x |
| mandel | 150.9 | 59.3 | 0.39x |
| cd16sim | 636.5 | 410.6 | 0.65x |
| fcp | 1734 | 756 | 0.44x |

`i 1+ 1+ 1+ 1+ drop` takes 0.5 ns over the empty loop where it took 13.4,
and `i 4 + drop`, `i dup drop drop` and `pair 2@ 2drop` measure as the
empty loop. The rows that call a data word through its stub (`dcon drop`,
`dval drop`) take 0.4 ns more than before, and `ddfr` 1 ns more. Start-up
is 45.9 ms, from 48.0. The kernels written by hand before the build had
given 0.53x to 0.61x on `fib`, `bubble` and the sieve.

**One load pair for the probe and the pop was tried and not built.**
`LDP X9, XZR, [X19], #8` does both for a word that takes two items, so `+`
is two instructions where it has three. On the Pi the programs came within
4% either way, and `cd16sim` took 520 ms where it takes 411.

Two things are left out, and this is where they would pay:

- **A push right after a drop.** `drop 5` loads the new top and stores it again.
  The same pair is behind every `if` whose branch starts with a push, and at the
  top of a loop body that starts with `i`.
- **Repeated probes.** `1+ 1+ 1+` reads the same cell three times, and so does any
  run of words that each need no more items than the first one had shown to be
  there: `dup *` needs one of its two. Step 9 leaves them out, on
  [x86-64](#step-9-on-x86-64-built) and on [ARM64](#step-9-on-arm64-built).

#### Step 8 on x86-64, Built

*2026-12-23.* The top item of the data stack is in R14 on x86-64, and R15 points to
the second one. The layout, the rules and the two things left out are those of ARM64.
What is different:

- **The probe is a load into RAX,** or into another register that is free. x86-64 has
  no register that throws a value away.
- **An operand can come from memory,** so `+` is an `add` from `(%r15)`, the `add` that
  moves R15, and the probe after it: 10 bytes, as before. `-`, `min` and `max` need the
  item in a register and have five instructions or more.
- **A pop changes the flags,** since it ends in an `add`. The branch after a comparison
  has a `lea` there.
- **The macros are `DPUSH` and `DPOP`.** The assembler takes a macro named `PUSH` for the
  instruction as well.
- **What changed size.** In the compiled code of `core.fs`, 91,985 bytes became 96,876,
  5% more. A push of a number went from 11 bytes to 13, `4 +` from 4 to 7, `v !` from
  14 to 17 and `5 < if` from 14 to 17. `*` went from 13 to 11, and `drop`, `+`, `i` and
  a plain `if` stayed at 7, 10, 11 and 16.

On the laptop (`tests/bench/tos-laptop.json`, against `split5-laptop.json`), in ms:

| | Before | After | |
|---|---|---|---|
| fib | 20.6 | 21.0 | 1.02x |
| siev | 39.6 | 37.3 | 0.94x |
| matrix | 3.19 | 2.66 | 0.83x |
| bubble | 35.1 | 32.1 | 0.91x |
| mandel | 11.4 | 11.6 | 1.02x |
| cd16sim | 78.1 | 79.5 | 1.02x |
| fcp | 191.8 | 157.5 | 0.82x |

Start-up is 10.9 ms, from 9.5. That row moves with the evening: with the two builds run
in turn, eight times each, the medians are 10.5 and 11.2 ms, `mandel` is 1.04x, `cd16sim`
1.02x and `fib` 1.01x. What those four are, from the cycle counters:

- **`mandel` and `cd16sim` are slower by the probes.** They take 6% and 1.3% more cycles
  wherever their code lies, for 10% and 8% more instructions. The same build without the
  probes takes 2% more cycles than before on `mandel` and 5% fewer on `cd16sim`.
- **`fib` is the place of its code.** Moved by steps of 16 bytes it takes 8% fewer cycles
  to 1% more than before.
- **Start-up runs the same number of instructions,** to 0.1%, and mispredicts more
  branches. With the primitives moved by steps of 16 bytes the old build takes 46 to 54
  million cycles and the new one 47 to 51.

The rows for one short loop are the same within their spread, but for `pair 2@ 2drop`,
0.45 ns from 0.62, and `tail3`, which runs the same instructions as before and goes from 0.9 to
1.2 ns or back with the place of its code, in both builds. `i 1+ 1+ 1+ 1+ drop` is not
faster. In a longer run of them `1+` took one cycle in memory and takes one in the
register: the processor (a Ryzen 9 8945HS) hands a value just stored to the next load of
it without a wait, so there was little to gain where the Pi gained most.

#### Step 9 on x86-64, Built

*2026-12-24.* The compiler leaves out a probe for an item it knows is there. It keeps a
count as the code is laid down, `known = max(known, need) + net`, and the probe goes when
the count covers it. A definition starts at zero, and so does what follows a call or a
place where a branch lands. `docs/Compiler.md`, "Probes Left Out", has the rules.
Underflow is as exact as before, and `BASICFORTH_OPTIMIZE=0` lays down what it did.

- **The count is tied to the code pointer.** It holds only at the place it was made
  for, so a part of the compiler that knows nothing of it ends it by laying down code.
- **`need`, `net` and the place of the probe are in the header** of each of the 59 copied
  primitives, in the two bytes that hold the length of the source of a loaded word.
  `tests/check_copied_primitives.py` works them out from the instructions and compares.
- **Three things came up on the way.** The count goes on from one line of a file to the
  next, but not from one typed line to the next, or a definition would be a
  different size for its line breaks. `i` and `j` are immediate words and keep the
  count, which the interpreter ends after any other immediate word that is not
  marked `F2_WAITS`. And `dis` had to learn the shorter copies, to name them.
- **`-`, `min`, `max`, `lshift` and `rshift` keep their probe,** which is among their other
  instructions. With a number in front they are short forms, whose probe comes first and
  can go.

| In the compiled code of `core.fs` | Before | After |
|---|---|---|
| Probes | 1,718 | 925 |
| Bytes of code | 96,876 | 94,471 |

Of the 925, 57 look at what is known, all of them in a `-`, `min` or `max`. Another 51
would go if the count were kept where both ways to a `then` have the item. In the
programs' own code: `matrix` has 7 of 25 left, `bubble` 7 of 25, `siev` 4 of 12,
`mandel` 17 of 22, `cd16sim` 270 of 377 and `fcp` 787 of 1,327. `fcp` has 218 that
look at what is known: its short words like `file` and `rank` are immediate and call
`evaluate`, and the count starts again around each.

On the laptop, the two builds run in turn, eight times each, medians in ms:

| | Before | After | |
|---|---|---|---|
| fib | 20.3 | 18.5 | 0.91x |
| siev | 36.7 | 35.3 | 0.96x |
| matrix | 2.76 | 2.21 | 0.80x |
| bubble | 29.9 | 29.8 | 1.00x |
| mandel | 11.4 | 11.0 | 0.97x |
| cd16sim | 77.8 | 73.1 | 0.94x |
| fcp | 154.4 | 150.4 | 0.97x |

Start-up is 10.8 and 11.2 ms there, within its spread; it runs 0.2% more instructions
and takes the same number of cycles, to 0.6%. The rows for one short loop are the same
within their spread, but for `i 1+ 1+ 1+ 1+ drop`, 0.14 ns from 0.49, and `tail3`, 0.9 from
1.1, which moves with the place of its code. The saved baseline is
`tests/bench/probes-laptop.json`.

#### Step 9 on ARM64, Built

*2026-12-24.* The rules are those of x86-64, and so are the parts of the compiler that keep
the count: `docs/Compiler.md`, "Probes Left Out". `BASICFORTH_OPTIMIZE=0` lays down what it
did. What is different:

- **Every probe of a copied primitive can go.** It is the first instruction in all 44 that
  have one, `-`, `min`, `max`, `lshift` and `rshift` included, and it is always 4 bytes. So
  `P_FIRST` is the only place there is, and the bytes of a probe at the end, in the header,
  are always 0.
- **`nip` has no probe to leave out.** Its one instruction reads the second item and moves
  X19. x86-64 has two instructions there.
- **`tests/check_copied_primitives.py` reads ARM64 as well.** A probe there is a load into
  XZR that leaves X19 where it is.
- **`dis` has one short copy to look at twice.** `dup` without its probe is the one store
  that every push starts with. It is named if what follows does not load X20, and the
  instructions that make an address in X10 for such a load are passed over.

| In the compiled code of `core.fs` | Before | After |
|---|---|---|
| Probes | 1,693 | 875 |
| Bytes of code | 87,032 | 83,760 |

The 3,272 bytes are the 818 probes. `dup *` is four instructions, from five, and
`1+ 1+ 1+` is four, from six.

**It merged after `move`, `cmove`, `cmove>` and `fill` became primitives.** Before that it
made `cd16sim` 8% slower on the Pi, through three probes in the byte loop of `move`, then a
colon word. On top of the primitives, the two builds in turn, three times each:

| Pi 400, in ms | Before | After | |
|---|---|---|---|
| fib | 111.4 | 103.6 | 0.93 |
| siev | 227.9 | 221.3 | 0.97 |
| matrix | 18.4 | 15.9 | 0.86 |
| bubble | 251.7 | 236.6 | 0.94 |
| mandel | 59.0 | 58.1 | 0.99 |
| cd16sim | 203.6 | 200.4 | 0.98 |
| fcp | 759.4 | 746.1 | 0.98 |

`docs/Optimizing_BasicForth.md`, steps 14 and 15, has how the three probes were found.

## The Split Track

Splitting code from data, and the stub change with it. One track, because
both move the cell that today sits inside a word's stub, and designing
that twice would be designing it wrong once.

After step 3 its reasons are structural and not speed: a system that
forbids writable and executable memory (macOS on ARM64), code that is
read-only outside of compiling, a standalone ELF with an ordinary code
segment, a module as a unit in memory, and somewhere for a quotation's
code to go. What speed is left in it is `execute`, ticked words and
deferred words reached through a stub.

1. **The cell's new home,** designed once for both: where a value's and a
   deferred word's cell live, how `>body`, `to`, `is` and `does>` find it.
   *Built 2026-12-23, below.*
2. **Stubs that do not use `forth_lit`.** *Built 2026-12-23, with step 1.*
3. **`s"` text out of line,** compiled as two literals. Strings are never
   written, so a string area is the smallest first region.
   *Built 2026-12-23, below.*
4. **The split, with data staying put.** Code moves to its own region
   inside the binary's image; `here`, `,`, `allot` and `create` keep their
   meaning; only the compiler uses the second pointer. Every rollback
   saves and restores one record with room for three pointers.
   *Built 2026-12-23, below.*
5. **Headers to a region of their own.** The third pointer in that
   record comes into use; no rollback site changes again.
   *Built 2026-12-23, below.*
6. **Code read-only outside of compiling.** A merge of its own, so that a
   writer of finished code that was missed shows as a fault there.
   *Deferred 2026-12-23 until a macOS port is planned, below.*

**Its slot is after step 7** (*decided 2026-12-22*). Steps 6 and 7 add
emitters, and the split changes the pointer every emitter writes through;
converting them is mechanical.

### Steps 1 and 2, Built

*2026-12-23, both architectures.* `docs/Defining_Words.md`, "Data Words", has
the layout. In short:

- **One stub for every kind.** A constant, a variable, a value, a deferred word
  and a `does>` child have the same code: push the first cell of a two-cell
  record and jump through the second. The second is a bare return, `execute`,
  or the code after a `does>`. 20 bytes on x86-64, 16 on ARM64.
- **The address of the record is at xt-8,** written once, when the word is
  made. `>body`, `to`, `is`, `defer!`, `defer@`, `does>`, `dis` and the compiler
  all find the record there, and none of them knows where records are.
- **`data_stub_close` is the one place that decides where a record goes.** It is
  HERE now, and step 4 changes that line. The stubs keep their shape: ARM64's
  loads the full address from beside its code, and x86-64's reaches 2 GB.
- **`to`, `is`, `defer!` and `does>` write data.** A cell is aligned, so a worker
  thread sees the old value or the new.

**Nothing in the engine writes into finished code.** The last place was
`(does>)` when the newest word is a colon definition or a `:noname`, which
put a jump in the middle of that word. Decided 2026-12-23: that is an error,
`does>: the newest word is a colon definition`. `defer@` likewise refuses a
word that is not deferred, as `defer!` does.

Two things matter to steps 4 and 6 all the same. `;` changes code
already compiled in the word it is finishing (the frame that goes, a `recurse` that
becomes a jump), as do `then` and its kin while a definition is open. And a program
can write anywhere it has the address of, with `!` or `c!`.

**Speed,** x86-64 laptop, ns less the empty loop, median of 3 runs before and after,
with spreads of 0.1 to 0.7 inside a run and up to 1.5 in the old ones:

| | before | after |
|---|---|---|
| an empty word, by `execute` | 1.6 | 1.3 |
| a constant, by `execute` | 5.5 | 1.5 |
| a variable | 5.5 | 1.5 |
| a value | 5.4 | 1.5 |
| a `does>` child | 5.9 | 1.5 |
| a deferred word | 6.1 | 1.8 |
| a constant, as the action of a deferred word | 5.1 | 0.6 |
| a variable | 5.1 | 0.6 |
| a value | 5.1 | 0.8 |
| a `does>` child | 5.4 | 0.9 |
| a deferred word | 6.1 | 0.9 |

Compiled references do not run the stub, so the programs did not move by more than
their spread. `mandel` measured 11.1 ms before and 12.2 after, but both builds
go from 11.1 to 12.6 when the dictionary is shifted by 8 bytes at a time, so that is
where its loop lies. **Startup is about 1 ms slower,** 16.8 to 17.9: the same number
of instructions, 4.5% more cycles and 4% more cache misses, in `forth_find`, which
walks headers that are further apart. Step 5 packs them together.

**On the Pi 400,** ns less the empty loop, one run before and one after:

| | before | after |
|---|---|---|
| a constant, by `execute` | 14.2 | 4.6 |
| a variable | 14.3 | 4.5 |
| a value | 14.3 | 4.4 |
| a `does>` child | 15.9 | 5.1 |
| a deferred word | 34.9 | 7.3 |
| a constant, as the action of a deferred word | 11.0 | 0.9 |
| a `does>` child | 13.0 | 3.1 |
| a deferred word | 15.3 | 4.0 |

The programs there are within 3% of the build before
(`tests/bench/split1-pi400.json` against `noframe-pi400.json`), and start-up
is 88 ms where it was 83.

**Size,** measured as in the table further down: `core.fs` 180,904 bytes
where it was 171,128, with the nine libraries 352,669, with `fcp` 306,717, and with
`cd16sim` 495,069 of the 524,288 there are. A data word takes about 32 bytes more on
x86-64. ARM64 has `core.fs` at 175,096 where it was 170,232.

### Step 3, Built

*2026-12-23, both architectures.* `docs/String_Words.md`, "The String Space",
and `docs/Compiler.md`, "Dictionary Records", have the details. In short:

- **The text of every compiled string is in a region of its own,** 128 KB of `.bss`
  that is not executable. `s"`, `s\"`, `."` and `c"` compile numbers, by
  the same path as a number that was typed. `abort"` is built on `s"`. There is no
  runtime helper.
- **They wait as operands.** `s" abc" nip` is the number 3, and `s" abc" 2drop`
  is nothing.
- **A text is its bytes and a zero byte.** The length is in the code. `dis` stops at
  the zero.
- **One routine says where the region is,** `strings_init`, at startup. It sets
  `string_base`, `string_limit` and `string_here`, and nothing else has the
  region's label.
- **Every rollback goes through one record,** by `dict_save` and `dict_restore`: the
  recovery anchor, the start of the open definition, the session mark and every
  `marker`. It holds LATEST, HERE and the string pointer, and has two cells to
  spare.
- **A full region is an error,** `string space full`, handled as a full dictionary is.
- **A fault in a definition of several lines drops all of it.** The fault
  handler went back only to the start of the line and left the header hidden, so the next `:`
  was refused once.

**What steps 4 to 6 still have to change:**

- *Step 4.* A code pointer goes in the record's fourth cell, and `dict_save` and
  `dict_restore` are where it is saved and put back. `dict_open`'s HERE also says where the
  code of the open definition starts, for ARM64's instruction cache, and `tail_reset`
  and the waiting items compare addresses with HERE: those want the new pointer.
- *Step 5.* The fifth cell, for headers, in the same two routines. A record is taken
  by `build_header` before the header is laid down, which is what it needs.
- *Step 6.* The string region can be read-only outside of compiling by the
  same gate. `string_lay` is the one writer for `s"`, `."` and `c"`. `s\"` and
  `c"` also build a text in the free part, at `(str-room)`, before it is laid.

**Speed,** x86-64 laptop, `tests/bench/split3-laptop.json` against
`split1-laptop.json`. No program moved by more than its spread, and start-up is
18.0 ms in both. The row `s" abc" 2drop` went from 4.5 ns to nothing, since it
compiles nothing now. A string that is used, `s" abc"` and a call to a word that
drops the two, went from 5.2 ns to 0.6 less the empty loop, which is what two
numbers cost, and with the optimizations off from 6.1 to 1.2.

On the Pi 400 (`split3-pi400.json` against `split1-pi400.json`) every program is
within 1% and start-up is 85 ms where it was 88. `s" abc" 2drop` went from 12.4 ns
to nothing.

**Size,** x86-64, in bytes. The strings are outside the total:

| Loaded | Words | Headers | Code | The rest | Total | Strings |
|---|---|---|---|---|---|---|
| `core.fs` | 795 | 37,208 | 91,978 | 48,158 | 177,344 | 6,913 |
| and nine libraries | 1,715 | 82,688 | 191,883 | 70,026 | 344,597 | 17,496 |
| and `fcp` | 1,217 | 56,504 | 129,969 | 115,708 | 302,181 | 8,611 |
| and `cd16sim` | 1,085 | 49,748 | 123,320 | 318,625 | 491,693 | 7,414 |

`core.fs` was 180,904 bytes, so the dictionary has 3,560 more to spare. ARM64
has `core.fs` at 170,608 where it was 175,096. The most measured is 13% of the 128 KB.

### Step 4, Built

*2026-12-23, both architectures.* `docs/Dictionary.md`, "The Regions", and
`docs/Compiler.md`, "Where Code Goes", have the details. In short:

- **Three regions side by side in `.bss`:** code 64 MB, strings 4 MB, data 64 MB, in that
  order. The sizes are in `src/config.inc`, one `.equ` each for both architectures.
  Headers are in the data region.
- **R13 and X21 are the code pointer,** as every emitter had them. HERE is a cell,
  `data_here`. `here` `,` `c,` `allot` and `create` work on data, inside a
  definition too, so none of them stops a copy or a tail call. Code by hand is
  `(code,)`, and `(code-here)` is the pointer.
- **One table says where the regions are,** six cells that `regions_init`
  (`src/arch/*/regions.s`, linked last) fills in at startup. No other file names a
  region's label. `(regions)` gives the table to a test, which lowers a limit
  instead of filling a region.
- **`CHECK_CODE` and `CHECK_DATA`** ask for room before anything is written.
  `code space full` is new, and `dictionary full` is for data.
- **Only the code region is executable,** beside the program's own text. The object
  files say that they need no executable stack, so the stack is not either.
- **Nothing finds code by what is next to it.** `;`, the frame removal on ARM64 and
  the judgment of a `does>` child read CodePtr.
- **ARM64 reaches data with `ADRP`** and the offset of the load or store that follows,
  or an `ADD`. A variable or a value is one instruction more than it was.
  `dis` names the address at the second one.
- **A definition over 1 MB is refused** by `;`, `definition too long`.
- **Code starts on a multiple of 16.** In `core.fs` that takes 4.5 KB.
- **Both Ctrl-C handlers ask the table** whether an address is in the code region, and
  then whether it is in the program's own text.

**What steps 5 and 6 still have to change:**

- *Step 5.* `build_header` writes a header through HERE, in one stretch, and
  `CHECK_DATA 128` is in front of it. That stretch wants a pointer of its own, the
  record's fifth cell in `dict_save` and `dict_restore`, two more cells in the table,
  and a size in `src/config.inc`. The region goes behind the strings or the data and
  not in front of the code, for ARM64's `BL`. `dis` takes the end of the last body of a
  `create`d word to be the next header, which stops being true.
- *Step 6.* `code_base` to `code_limit` is what to protect, and `platform_init_guard_pages`
  has the call. Writers into the region: the emitters, `copy_word`, the patches of forward branches,
  `;` with its rewrites, `data_stub_open` and `data_stub_close` (the address in
  front of the stub), and `(code,)`. A `marker` moves the pointer back and writes nothing.

**Speed,** x86-64 laptop, two runs before and two after
(`tests/bench/split4-laptop.json` is the first of those after):

- **Start-up takes 11.4 ms where it took 17.8.** It runs the same number of
  instructions, with 41% fewer cycles and 60% fewer misses in the first data cache
  (10.3 million before, 4.1 after). Looking up a word walks the headers, and
  they no longer have code between them.
- **No program moved for a reason of its own.** `fib` measured 21.0 ms where it was 19.5,
  and that is where its code lies: moved by 8 bytes at a time it takes 19.8 to 24.3
  in the build before, and by 16 at a time 21.0 to 24.7 in this one. `siev`, `matrix`,
  `bubble`, `mandel`, `cd16sim` and `fcp` are within their spread or a little under.
- The rows of single words are within theirs. `here` is a call now and no row uses it.

**On the Pi 400** (`tests/bench/split4-pi400.json`, against
`split3-pi400.json`): start-up takes 56 ms where it took 85, and the seven
programs are within 2%. A variable or a value takes one more instruction there:
`var @ drop` reads 0.53 ns where it read 0.42 and `i var !` 1.22 where it read
1.01, both inside their spread. The suites pass there with the switch on and off,
with the two tests that qemu skips: data cannot be run, and the kernel's map shows
the code region alone as executable.

**Size,** x86-64, in bytes:

| Loaded | Words | Headers | The rest | Data in all | Code | Between | Code in all | Strings |
|---|---|---|---|---|---|---|---|---|
| `core.fs` | 795 | 33,524 | 48,320 | 81,844 | 91,949 | 7,015 | 98,964 | 6,913 |
| and nine libraries | 1,721 | 74,516 | 70,360 | 144,876 | 192,740 | 15,501 | 208,241 | 17,496 |
| and `fcp` | 1,217 | 51,044 | 116,032 | 167,076 | 129,938 | 10,831 | 140,769 | 8,611 |
| and `cd16sim` | 1,085 | 44,252 | 318,864 | 363,116 | 123,291 | 9,894 | 133,185 | 7,414 |

"Between" is the cell in front of a data word's stub and what brings the next word to
a multiple of 16. ARM64 has `core.fs` at the same 81,844 bytes of data and
98,892 of code. Resident memory after startup is what it was, 1.3 MB: 132 MB of
address space cost nothing until they are touched.

### Step 5, Built

*2026-12-23, both architectures.* `docs/Dictionary.md`, "The Regions", has the
details. In short:

- **Headers have a region of their own,** 16 MB, `HEADER_SPACE_SIZE` in `src/config.inc`,
  between the strings and the data. It can be read and written and not run.
- **`header_here` is where the next one goes,** a cell in memory, and
  `(header-here)` in Forth. It is the fifth cell of the dictionary record, so no
  rollback site changed. The region table has two more cells, `header_base` and
  `header_limit`, behind the other six.
- **A header is a whole number of cells and the next follows at once,**
  `align8(10 + N) + 24` bytes for a name of N characters. The region holds nothing else, which
  a test checks by walking all of them.
- **HERE moves only for data.** `:` and `:noname` leave it alone, and do not align it
  either. A constant moves it by 16 bytes, a variable by 24.
- **`CHECK_HEADER` asks for the longest a header can be,** 72 bytes, before anything
  is written. `dictionary full` is a full header region now, and a full data region
  says `data space full`.
- **The capture of a typed line counts every pointer.** Whether a line laid something
  down is asked of the sum of HERE, the code pointer and the header pointer. With HERE alone, a
  line that went on with a definition after `[` was left out of what `save` writes.
- **`dis` takes a body to end at the next data word's record,** or at HERE.

**What step 6 still has to change:**

- What is written in step 4's note about the code region stands. Headers do not add to it.
- *Headers stay writable.* After `build_header`, a header is written by `;` (the code length
  and `F2_CLEAN`), `data_stub_close` and `(does>)` (the type code), `immediate` and its
  kin, and `src_finalize` at the end of the line (the length of the source).

**Speed,** x86-64 laptop, two runs before and two after
(`tests/bench/split5-laptop.json` is the first of those after):

- **Start-up takes 9.4 ms where it took 10.6.** It runs 0.3% more instructions in 7% fewer
  cycles, with 42% fewer misses in the first data cache (4.1 million before, 2.4
  after). Looking up a word walks the headers, and they no longer have data between them.
- **No program moved for a reason of its own.** `fib`, `siev`, `matrix`, `bubble`, `cd16sim`
  and `fcp` are within their spread. `mandel` measured 11.4 and 11.7 ms where it was 10.7
  and 11.1; run 40 times over in one go it takes the same in both builds, 11.1 to 11.4 a
  time, wherever its code is laid.
- The rows of single words are within theirs.

On the Pi 400 (`tests/bench/split5-pi400.json`) start-up takes 48.0 ms where it took
56.3, and the seven programs are within 2% of step 4.

**Size,** x86-64, in bytes, each region by itself:

| Loaded | Words | Headers | Data | Code | Between | Code in all | Strings |
|---|---|---|---|---|---|---|---|
| `core.fs` | 796 | 36,752 | 45,144 | 91,985 | 7,027 | 99,012 | 6,913 |
| and nine libraries | 1,722 | 81,448 | 63,488 | 192,812 | 15,525 | 208,337 | 17,496 |
| and `fcp` | 1,218 | 55,960 | 111,168 | 129,974 | 10,843 | 140,817 | 8,611 |
| and `cd16sim` | 1,086 | 48,640 | 314,524 | 123,327 | 9,906 | 133,233 | 7,414 |

A header averages 46 bytes. Headers and data together are what they were, within 60
bytes: the 4 bytes that a header is rounded up by are the ones that used to bring the
next header or the record to a cell boundary. ARM64 has `core.fs` at the same bytes of headers and
data, and 98,956 of code. Resident memory after startup is what it was, 1.3 MB, with
16 MB more of address space.

### Step 6, Deferred

*Decided 2026-12-23.* Code stays readable, writable and executable on Linux
until a macOS port is planned. What was found while planning it:

- **Linux does not need it.** It allows memory that is writable and executable.
  Read-only code there buys one thing: a store into code by a program faults
  where today it changes the code. Since steps 4 and 5 an overrun in data runs
  toward the end of the data region and away from the code.
- **What the gate costs on Linux.** One open and close of the region with
  `mprotect`, measured in a C program on a 64 MB region with 200 KB touched:
  about 5 µs on the laptop and 8 µs on the Pi 400 for the two pages being
  written, 8 µs and 14 µs for the whole region. Loading `core.fs` would make
  about 1300 of them, 6 to 10 ms on the laptop where start-up takes 10, and 10
  to 18 ms on the Pi where it takes 48. So the load of `core.fs` would keep the
  region open, and a program's own file would pay per definition.
- **A Mac needs the switch at another grain.** There a thread has the code
  region either writable or executable, never both, and the switch is for the
  one thread. BasicForth runs compiled words while a definition is open (the
  control-flow words of `core.fs`, whatever is between `[` and `]`), so a gate
  that stays open for a whole definition would fault. The switch has to go
  around each write the compiler makes. It is reported to be cheap there, with
  no `mprotect`; no figure from Apple was found.
- **So a Linux gate built per definition would not prove the port,** and a
  gate that misses an open ends the compiler with a fault.
- **When it is taken up:** the writers into code are listed under "Step 4,
  Built"; execute permission is never removed on Linux, since a worker thread
  may be running in the region; a test mode on Linux that makes the region
  writable or executable and never both would check the Mac's rule without a
  Mac. Apple's manual page now recommends a call that takes a callback in
  place of the plain switch; read it again then.

### What the code assumes today

From a survey of both architectures, 2026-12-21, less what steps 1 to 5 changed.

**Already in the split's favor:**

- Every header holds a code pointer, and `find`, `'`, `(xt-of)`,
  `(nt>code)` and `(xt>nt)` all go through it. The built-in words already
  have headers in `.data` and code in `.text`.
- `>body` reads the body's address from the word's record. No word computes
  a body from an xt and a constant.
- `see`, `save` and `uses` read source text. `dis` is the only reader of
  compiled code.

**What has to change:**

- The code region has to stay close to `.text`: ARM64's `BL` reaches 128 MB.
- The code region is readable, writable and executable all the time, and the
  fault handler knows only the stack guard pages.
- A worker thread has no HERE of its own and may not compile. It does
  write variables, and may run `to` and `is`, which write data.
- `core.fs` assumes new headers sit at higher addresses than old ones
  (the directory grouping, the capture of a typed line). They do, inside
  their region.
- The unit tests hand-assemble a `forth_lit` call into the code region.

**Questions the design has to answer:**

- **Headers: a region of their own.** *Decided 2026-12-22.* Three
  regions is the design, for the standalone ELF, built in two merges:
  code moves first, headers after.
- **Code is read-only in a later merge,** not from the first.
  *Decided 2026-12-22.* A Mac port needs it; the split lands with the
  code region still writable.
- **The compiler keeps the register, and HERE becomes a global.**
  *Decided 2026-12-23,* in place of a global code pointer decided the
  same day. On x86-64 about 330 lines write code through the register
  and far fewer touch data, so this is the smaller edit. Only the REPL
  thread compiles (`docs/Threading.md`), so the register is unused in a
  worker, and a worker that reads `here` gets the true value where it
  had a stale copy. The fault, dictionary-full and break paths restore
  both. If workers ever compile, the pointers move into thread-local
  storage, as `base` did.
- **For step 4,** *decided 2026-12-23:*
  - `c,` and `,` write data, inside a definition too. Code laid by hand
    (`[ $C3 c, ]`) gets an internal word of its own, which `help` does
    not list.
  - The data region is not executable from this step on, so that code
    laid in data by mistake faults at once.
  - A full code region is an error like a full dictionary: `code space
    full`. `unused` reports data space.
  - The regions lie side by side in one block and one start-up routine
    says where each is. The Ctrl-C test asks the regions if that is a
    small change. The gate for writes into code waits for step 6.
  - Strings keep a region of their own.
  - A full data region keeps the message `dictionary full` until the
    headers move in step 5.
  - A program that jumps into data ends as any wild jump does, with the
    process killed.
  - A single definition of more than 1 MB of code is refused,
    `definition too long`, on both architectures. ARM64 needs it, since
    a conditional branch there reaches 1 MB; x86-64 does it so that a
    program behaves the same on both.
- **The sizes: code 64 MB, data 64 MB, strings 4 MB, and headers 16 MB
  when they move.** *Decided 2026-12-23,* in place of 512 KB, 1 MB, 128 KB
  and 256 KB. The regions are zero-filled memory that takes real pages
  only where it is touched, so the size costs nothing until it is used.
  What bounds it: an ARM64 `BL` from compiled code to a primitive reaches
  128 MB, so the code region is at most about 64 MB and lies next to
  `.text`; and the primitives reach their variables with a 1 MB
  instruction, so the regions come after those variables. A test that
  wants a full region lowers its limit and does not fill it.
- **Threads and the split.** A worker may run `to` or `is`; since step 1
  they write only data. Making
  code read-only (step 6) may add and remove write permission but never
  execute, since a worker can be running in the region while the REPL
  compiles.
- How is the dictionary divided? A region cannot borrow from another,
  so the 512 KB total grows if a region would be tight; it was never more
  than a round number. *Decided 2026-12-22.* Measured 2026-12-23, before steps
  1 and 2, with `tests/bench/dictsize.fs`, x86-64, in bytes (ARM64 is within 4% on
  every figure):

| Loaded | Words | Headers | Code | The rest | Total |
|---|---|---|---|---|---|
| `core.fs` | 793 | 33,436 | 94,973 | 42,719 | 171,128 |
| and nine libraries | 1,708 | 73,936 | 197,015 | 58,062 | 329,013 |
| and `fcp` | 1,215 | 50,956 | 133,154 | 108,127 | 292,237 |
| and `cd16sim` | 1,083 | 44,164 | 125,757 | 310,724 | 480,645 |

  The nine libraries are `disasm` `threads` `shellutil` `pkg` `graphics`
  `sound` `pad` `speech` `voice`. The rest is what `create`, `variable`
  and `allot` take: in `core.fs` 37 KB of it is 17 buffers of 500 bytes
  or more (one of 16 KB, one of 8 KB), and in `cd16sim` 262 KB is two
  arrays of 128 KB. A header averages 42 bytes. The code figure includes
  the text of the strings compiled into it: 6,913 bytes in 328 strings
  in `core.fs`.

  So of the three, data is the one a program can fill by itself, and code
  has stayed under 200 KB with everything loaded.
- **The sizes: code 512 KB, headers 256 KB, data 1 MB.** *Decided
  2026-12-23.* Each is more than twice the most measured above, and the
  data region holds `cd16sim` three times over.
- **ARM64 reaches data from code with `ADR` or a literal `LDR`, which
  span 1 MB** (step 3). With those sizes code and data together are
  larger than that, so each such place takes `ADRP` and a second
  instruction. *Decided 2026-12-23,* for the room to grow.

### Relocation and macOS

*Not decided. Noted 2026-12-23* so that the split does not make either
harder. Nothing here is built, and no macOS build is planned by it. The
points on macOS are from memory and are to be checked against Apple's
documentation before anything relies on them.

**What is fixed today:**

- Both Makefiles link with `-no-pie`, so every address is the same on
  every run. macOS on ARM64 takes only position-independent programs.
- A word compiled from source may hold absolute addresses, which are
  right for that run. A saved image or a standalone executable is where
  that stops being true.
- The regions are in the image's `.bss`. On macOS, memory for compiled code comes from `mmap` with
  a flag for it, so the code region probably cannot be in the image, and
  its distance to the primitives in `.text` would differ each run.

**What the split can do now, at little cost:**

- **Ask one place where a region is.** Its start and end come from one
  routine or one pair of cells set at start-up, and not from a label used
  throughout. The region table does this for each region.
- **Keep the regions at fixed distances from each other,** in one block,
  so that code reaches data the same way wherever the block is.
- **Compile calls to primitives through one emitter,** so that it can
  use another form if a `BL` cannot reach them.
- **Write into code through one gate** (step 6): allow writing, write,
  forbid writing, flush the instruction cache. The emitters and the
  patchers (`;`, forward branches) go through it. On macOS the switch is
  per thread; `mprotect` on Linux is for the whole process, so execute
  permission is never removed there.
- **The Ctrl-C test asks the regions,** not the image. It does since step 4.
- **C functions are looked up again at every start,** which a standalone
  executable needs too.

**A fallback,** from SwiftForth (`docs/TODO.md`, the talk's item): keep
the whole dictionary in a read/write block and copy each newly compiled
word into a read/execute block beside it. One dictionary pointer, but
code is stored twice and every code address has two forms.

## After These

- **A debugger.** Trace points and `stop` can be built at any time.
  Single-stepping needs the off switch from step 2.
- **Quotations, then closures.** They need the saved and restored compiler
  state from step 2, and are easier with the split.
- **A standalone ELF, then a compact one.** A follow-on project
  (`docs/WildIdeas.md`). Its per-word lists need a record of what was
  compiled in place, which step 2 does not make.

## Decided

2026-12-21:

- The optimizer path is open. The benchmarks in `tests/bench/` stand in
  for the profile of a real program that the old re-entry rule asked for.
- Compiling in place (step 3) comes before any change to the stubs, and
  the stub change is built with the split.
- Padding is not built.
