# Top of the stack in a register: a measurement

An experiment for step 8 of `docs/Engine_Plan.md`. Nothing here is meant to be
merged. Engine compared: `81acc36` (step 7 in). Lines marked **Reading:** are
interpretation; the rest was measured or read from the code.

## Result on the laptop

Ryzen 9 8945HS. B / A is time with the top in a register over time today; below 1
is faster.

| Kernel | B / A, run 1 | run 2 | P / A, run 1 | run 2 |
|---|---|---|---|---|
| `inc` | 0.55 | 0.55 | 0.77 | 0.76 |
| `incsum` | **1.19** | **1.18** | **1.22** | **1.22** |
| `dup` | 1.00 | 1.00 | 1.02 | 1.00 |
| `fib` | 0.92 | 0.90 | 0.95 | 0.93 |
| `bubble` | 0.86 | 0.86 | 0.87 | 0.86 |
| `siev` | 0.89 | 0.90 | 0.93 | 0.94 |
| `juggle` | **1.08** | **1.07** | 0.99 | 0.98 |
| `mix` | 0.90 | 0.91 | 0.87 | 0.88 |

P is B with an extra load in some words that keeps underflow exact (see "The empty
stack"). It was not asked for; it is one assembler flag, and it puts a number on
that option.

The Pi 400 has not been measured. No ARM64 time in this directory exists yet.

## Running it on the Pi

    git fetch origin && git checkout scratch/tos-experiment
    scratch/tos/run.py

It needs `as`, `ld`, `nm` and Python 3, and nothing built. It checks the results
first, then times for about a minute on the laptop. Run it twice. To time the same source in the
engine as well, which shows whether A stands for the real thing on that machine:

    make && scratch/tos/run.py --engine src/arch/arm64/basicforth

`run.py --check` only compares results; `run.py --cross` does that for ARM64 on the
laptop, under qemu.

## Result on the Pi 400

Run twice on 2026-12-23 (Cortex-A72, load average 0.2 to 0.8), ns per unit, median.
The two runs agree to the second digit of each ratio.

| Kernel | A (memory) | B (register) | P (B + probe) | B/A | P/A |
|---|---|---|---|---|---|
| empty loop | 3.97 | 3.97 | 3.98 | 1.00 | 1.00 |
| `i 1+ 1+ 1+ 1+ drop` | 17.36 | 4.71 | 4.46 | 0.27 | 0.26 |
| same, summed with `+` (incsum) | 17.53 | 5.02 | 6.41 | 0.29 | 0.37 |
| `i dup drop drop` | 5.01 | 4.02 | 3.92 | 0.80 | 0.78 |
| fib (per call) | 9.79 | 5.21 | 5.97 | 0.53 | 0.61 |
| bubble (per pair) | 16.67 | 8.92 | 9.41 | 0.54 | 0.56 |
| siev (per flag) | 56.86 | 34.50 | 35.57 | 0.61 | 0.63 |
| `f-juggle` | 17.58 | 9.46 | 11.06 | 0.54 | 0.63 |
| mix with `rot` | 23.37 | 12.89 | 15.24 | 0.55 | 0.65 |

No kernel is slower with the register there. The probe that keeps underflow exact
costs 2 to 10 points on the program-like kernels.

## The files

| File | What it is |
|---|---|
| `kernels.fs` | the Forth source of every kernel |
| `a_x86.s`, `a_arm64.s` | variant A, made from `dis` by `capture.py` |
| `b_kernels.s` | variant B, one macro per Forth word, for both architectures |
| `tos_x86.inc`, `tos_arm64.inc` | the macros: each primitive's TOS form |
| `driver_x86.s`, `driver_arm64.s` | sets up the stack, times a kernel, reports |
| `run.py` | builds, checks, times |
| `capture.py` | makes A, and checks a build of it against the engine |
| `underflow.py` | runs each TOS form on a stack that is too short |

**A is the engine's own code.** `capture.py ARCH --check` compares the assembled
result with a fresh `dis`. x86-64: 542 instructions equal byte for byte, and 13 that
hold a call or a data address equal in length and mnemonic. ARM64: 523 and 12.

**What the check covers.** Every kernel leaves the same depth, the same cells on the
stack and the same memory in A, B and P, for counts 0, 1, 7 and 1023 and for the
count that is timed, and the known answers are right (`fib` 10946, `siev` 1899, the
sums by formula). It passes natively on x86-64 and under qemu for ARM64. `inc`,
`dup` and `empty` leave nothing, so for them it only shows that the stack is
balanced; `incsum` has the same words as `inc` and does leave an answer.

## The kernels

    : k-empty  ( n -- )      0 ?do loop ;
    : k-inc    ( n -- )      0 ?do i 1+ 1+ 1+ 1+ drop loop ;
    : k-incsum ( n -- sum )  0 swap 0 ?do i 1+ 1+ 1+ 1+ + loop ;
    : k-dup    ( n -- )      0 ?do i dup drop drop loop ;

    : fib ( n1 -- n2 )
        dup 2 < if drop 1 else dup 1- recurse swap 2 - recurse + then ;
    : k-fib    ( n -- f )    0 swap 0 ?do drop 20 fib loop ;

    : k-bubble ( n -- )
        0 ?do
          cells-buf 1023 8 * over + swap do
            i 2@ > if i 2@ swap i 2! then
          8 +loop
        loop ;

    : primes  ( -- n )  flags 8190 1 fill  0 3  eflag @ flags
      do   i c@
           if  dup i + dup eflag @ <
               if    eflag @ swap
                     do  0 i c! dup  +loop
               else  drop  then  swap 1+ swap
               then  2 +
           loop  drop ;
    : k-siev   ( n -- p )    0 swap 0 ?do drop primes loop ;

    : f-juggle ( a b c -- n )  over + >r + r> * ;
    : k-juggle ( n -- sum )  0 swap 0 ?do i 3 5 f-juggle + loop ;

    : f-mix    ( a b c -- n )  rot over + >r swap r> + + ;
    : k-mix    ( n -- sum )  0 swap 0 ?do i 3 5 f-mix + loop ;

- `bubble` sorts 1024 cells from the generator in Gforth's `bubble.fs`, a fresh
  array for each sort. Filling the array is not timed.
- `siev` is Gforth's `siev.fs`. It calls `fill`, which is a colon word in `core.fs`
  that calls `-rot`; both are converted too.
- In `siev` the `<` and its `if` are on different lines, so today's compiler does
  not fuse them. B does not either.

## Laptop timings

ns per unit: the median of 28 runs, 7 at each of four code alignments, with smallest
and largest. Neither run includes a subtraction for the empty loop. The clock is the
process's CPU time. Governor `powersave`.

Run 1, load average 0.41 at the start and 0.80 at the end, on 16 threads:

    code size of all words, bytes: A 1885, B 1893, P 2081
    ns per unit                A (memory)           B (register)          P (B + probe)   B/A   P/A  unit
    empty             0.394 (0.392-0.406)    0.395 (0.392-0.398)    0.394 (0.392-0.410)  1.00  1.00  pass
    inc               1.103 (1.090-1.159)    0.609 (0.603-0.644)    0.847 (0.839-0.893)  0.55  0.77  pass
    incsum            1.218 (1.202-1.277)    1.454 (1.417-1.500)    1.492 (1.477-1.540)  1.19  1.22  pass
    dup               0.812 (0.800-0.859)    0.814 (0.800-0.841)    0.825 (0.799-0.928)  1.00  1.02  pass
    fib               1.174 (1.084-1.376)    1.079 (0.971-1.338)    1.116 (1.033-1.362)  0.92  0.95  call of fib
    bubble            1.666 (1.643-1.734)    1.427 (1.415-1.538)    1.457 (1.426-1.536)  0.86  0.87  pair compared
    siev              4.915 (4.809-5.266)    4.397 (4.334-4.630)    4.593 (4.552-5.011)  0.89  0.93  flag
    juggle            2.310 (2.294-2.427)    2.495 (2.423-2.580)    2.281 (2.252-2.422)  1.08  0.99  pass
    mix               2.895 (2.838-3.092)    2.616 (2.582-2.719)    2.527 (2.483-2.661)  0.90  0.87  pass

Run 2, two minutes later, load average 1.24 and 1.26: something else was using about
one of the 16 threads for part of the time.

    empty             0.425 (0.399-0.446)    0.410 (0.403-0.466)    0.414 (0.396-0.450)  0.97  0.98  pass
    inc               1.126 (1.104-1.178)    0.614 (0.607-0.679)    0.859 (0.847-0.930)  0.55  0.76  pass
    incsum            1.230 (1.217-1.289)    1.447 (1.402-1.629)    1.503 (1.489-1.613)  1.18  1.22  pass
    dup               0.820 (0.805-0.865)    0.818 (0.811-0.852)    0.817 (0.812-0.869)  1.00  1.00  pass
    fib               1.208 (1.090-1.349)    1.083 (0.977-1.340)    1.119 (1.038-1.381)  0.90  0.93  call of fib
    bubble            1.702 (1.666-1.789)    1.464 (1.421-1.572)    1.471 (1.446-1.551)  0.86  0.86  pair compared
    siev              4.947 (4.909-5.247)    4.440 (4.407-4.876)    4.654 (4.630-4.870)  0.90  0.94  flag
    juggle            2.330 (2.317-2.386)    2.501 (2.485-2.601)    2.286 (2.275-2.372)  1.07  0.98  pass
    mix               2.853 (2.844-3.002)    2.587 (2.549-2.676)    2.505 (2.480-2.623)  0.91  0.88  pass

The same source in the engine itself (`--engine`, after run 1), to see whether the
standalone A stands for it:

| | empty | inc | incsum | dup | fib | bubble | siev | juggle | mix |
|---|---|---|---|---|---|---|---|---|---|
| engine | 0.412 | 1.116 | 1.251 | 0.775 | 1.199 | 1.670 | 4.914 | 2.293 | 2.882 |
| A here | 0.394 | 1.103 | 1.218 | 0.812 | 1.174 | 1.666 | 4.915 | 2.310 | 2.895 |

**Code size** of all fifteen words together, padding left out:

| | A | B | P |
|---|---|---|---|
| x86-64 | 1885 | 1893 | 2081 |
| ARM64 | 2140 | 1876 | 2088 |

## The TOS form of each primitive

`t` is R14 or X20, the top item. `[0]` is the cell at R15 or X19, the second item;
`[8]` is the third. The exact instructions are in the two `.inc` files. Every push
starts with the same two steps, "save": move the pointer down a cell and store `t`
there.

| Word | x86-64 | ARM64 |
|---|---|---|
| save | `sub $8,%r15; mov %r14,(%r15)` | `str x20,[x19,#-8]!` |
| number, address | save; `movq $n,%r14` | save; `mov x20,#n` or `adr` |
| `variable @` | save; `mov v(%rip),%r14` | save; `ldr x20,v` |
| `i` | save; `mov (%rsp),%r14` | save; `ldr x20,[sp]` |
| `dup` | save | save |
| `drop` | `mov (%r15),%r14; add $8,%r15` | `ldr x20,[x19],#8` |
| `swap` | rax=[0]; [0]=t; t=rax | x9=[0]; [0]=t; t=x9 |
| `over` | save; `mov 8(%r15),%r14` | save; `ldr x20,[x19,#8]` |
| `rot` | rax=[0]; rcx=[8]; [8]=rax; [0]=t; t=rcx | the same with x9, x10 |
| `2dup` | rax=[0]; down 16; [8]=t; [0]=rax | the same with x9 |
| `2drop` | t=[8]; up 16 | the same |
| `+` | `add (%r15),%r14; add $8,%r15` | `ldr x9,[x19],#8; add x20,x9,x20` |
| `*` | `imul (%r15),%r14; add $8,%r15` | `ldr x9,[x19],#8; mul x20,x9,x20` |
| `1+` `1-` `n +` `n -` | one `add` or `sub` on R14 | one `add` or `sub` on X20 |
| `<` | `xor ecx,ecx; cmp %r14,(%r15); setl; neg; mov %rcx,%r14; add $8,%r15` | `ldr x9,[x19],#8; cmp x9,x20; csetm x20,lt` |
| `c@` | `movzbl (%r14),%r14d` | `ldrb w20,[x20]` |
| `c!` | rcx=[0]; rdx=[8]; store cl; t=rdx; up 16 | two `ldr`, `strb`, `mov` |
| `2@` | rcx, rdx = the two cells; down 8; [0]=rdx; t=rcx | `ldp x10,x11,[x20]; str x11,[x19,#-8]!; mov x20,x10` |
| `2!` | rcx=[0]; rdx=[8]; rax=[16]; two stores; t=rax; up 24 | `ldp`, `ldr`, `stp`, `mov`, `add` |
| `>r` | `push %r14`; then as `drop` | `str x20,[sp,#-16]!`; then as `drop` |
| `r>` | save; `pop %r14` | save; `ldr x20,[sp],#16` |
| `if` on a flag | `test %r14,%r14`; t=[0]; `lea 8(%r15),%r15`; `je` | `mov x9,x20; ldr x20,[x19],#8; cbz x9` |
| `n < if` | `cmp $n,%r14`; t=[0]; `lea`; `jge` | `cmp x20,#n; ldr x20,[x19],#8; b.ge` |
| `> if` | `cmp %r14,(%r15)`; t=[8]; `lea 16(%r15),%r15`; `jle` | `mov x10,x20; ldp x9,x20,[x19],#16; cmp x9,x10; b.le` |
| `?do` `do` | rax=t; rdx=[0]; t=[8]; up 16; then as today | the same with x9, x10 |
| `loop` | as today | as today |
| `+loop` | rcx=t; t=[0]; up 8; the rest as today | the same with x11 |

Choices that a reader may want to weigh:

- **Fair to today:** a constant is folded, and a comparison fused with its branch,
  only where A has it. Nothing is removed between two primitives: `8 +loop` still
  saves `t`, loads 8 into it and reloads it. `drop` followed by a push reloads and
  saves again.
- **`*` on x86-64** is the two-operand `imul`. Today's is the one-operand form, which
  also writes RDX. This favors B a little, in `juggle` only.
- **Loads before stores.** `c!` and `2!` load the new top before they write, so that
  too few items still fault before memory is changed. It costs one register move.
- **`2!` is 25 bytes on x86-64,** one over the limit of 24 for a primitive to be
  copied. B copies it all the same. Loading the new top last makes it 22 and gives
  up the point above.

## The empty stack

### Today

The handler (`sigsegv_handler` in `platform_linux.s`) compares the faulting address
with the 4096-byte guard page that starts at `sp0`. Inside it, it prints `stack
underflow`, empties both stacks and resumes at `repl_loop`. It knows nothing about
the word that ran. So detection is exact when every word touches the slot of the
deepest item it needs. The primitives used here all do; `drop` has a load for this alone. A
worker thread has a guard page too, but the handler does not recover from it: the
process ends.

### With the register

Say a word needs `k` items and there are `d`. With the top in a register and the
pointer at the second item, the first push onto an empty stack saves whatever the
register held. That cell holds nothing useful, but `depth` is still
`(sp0 - DSP) / 8`, and it is the "spare readable cell": `drop` with one item reads
it and does not fault, and `drop` with none reads `sp0` and does. Placing the spare
cell just past the base instead, with the base moved up by one, is the same layout
under another name.

- **Words that leave nothing** reload the top from the cell under the last item they
  need, so they are exact with no extra work: `drop` `2drop` `!` `c!` `2!` `>r` `if`
  `until` `while` `do` `?do` `+loop`.
- **Words that need items and leave a result** never touch that cell, so they miss
  one case, being exactly one item short:

| Word | Not caught with |
|---|---|
| `dup` `1+` `1-` `negate` `0=` `@` `c@` `2@`, `n +` | an empty stack |
| `swap` `over` `2dup` `nip` `tuck` `+` `-` `*` `and` `<` `=` | one item |
| `rot` | two items |

`underflow.py` runs the forms used here at every depth, on both architectures (ARM64
under qemu), and gives this result for each of them. `negate` `0=` `@` `!` `2!` `nip`
`tuck` `-` `and` `=` `until` and `while` that are not among the kernels' forms are by
the same rule and were not run.

**What a miss looks like.** `+` with one item leaves depth 0 and a wrong sum in the
register that `depth` does not count. The next word that takes an item faults, and
the report names the right problem one word late. `1+` on an empty stack leaves
depth 0: if nothing takes the result, nothing is reported. `dup` on an empty stack
and `over` with one item are worse: they add an item that looks real, and a program
may go on with it.

### The options

| | Per word that leaves a result | Exact? |
|---|---|---|
| 1. Accept the misses | nothing | no: the table above |
| 2. A probe: load the cell under the deepest item needed | one load: 3 or 4 bytes on x86-64, 4 on ARM64 | yes |
| 3. Compare the pointer with the base | about 13 bytes on x86-64, 8 on ARM64, and a branch | yes |
| 4. Probe in the called routine, not in the copies | nothing in compiled code | at the prompt only |

1. **Accept.** This is what ended the earlier register in April 2026 (`8b616d6`),
   together with a `depth` that was wrong. The layout above keeps `depth` right.
2. **Probe.** This is what `drop` does today. It is variant P. Nothing waits for the
   loaded value. `underflow.py` finds no miss in P. On the laptop it takes back about
   half of what `inc` gains, 0 to 4 points in `fib`, `bubble` and `siev`, and
   `juggle` and `mix` are faster with it than without. In these words it adds 10% to
   the size of B on x86-64 and 11% on ARM64. The handler does not change. **Reading:** on the
   Cortex-A72, which has one load unit, it may cost more than here; P on the Pi will
   show it.
3. **Compare.** The base differs in each thread, so it cannot be a constant in the
   code: it needs another register, or a load from thread storage each time. With a
   register, ARM64 is `cmp` and a branch. Not measured. **Reading:** no advantage
   over 2, which has no branch and needs no register.
4. **Probe only when called.** A copied primitive can already start partway into its
   routine, as the return stack words do on x86-64. With the probe in front of that
   point, a word typed at the prompt is exact and a compiled one follows option 1.
   My idea; not tried.

Folding is not affected: the compiler calls the primitive with its operands on the
stack.

What also has to change in any of them, from reading and not tried: error recovery,
`catch` and `throw`, `.s`, `pick`, `execute`, calls to C, the thread trampoline and
every primitive in `core.s` that reads `[DSP]`, on both architectures. R14 and X20
are in scratch use today (`docs/Locals.md`).

## What surprised me

- **B is slower in two kernels.** `incsum` differs from `inc` only in `+` for `drop`,
  and goes from 0.55 of A to 1.19. **Reading:** in `incsum` each pass needs the sum from the
  pass before. In B the sum is in the register, `i` pushes it to memory and `+` loads
  it back, so the chain from pass to pass still goes through a store and a load, and
  this CPU seems to handle A's form of that chain better. I did not test this.
- **P beats B in `juggle` and `mix`,** though it does strictly more work, by 9% and 3%
  in both runs. I have no explanation, and it is a warning about reading differences
  under about 10% on this CPU.
- **Alignment moves `fib` more than the register does.** Over all alignments and runs A
  spans 1.08 to 1.38 ns and B 0.97 to 1.34.
- **`dup` gains nothing:** its row is `i dup drop drop`, which in
  A is 2 stores and 4 loads, counting the load of the index, and in B 2 and 3.
- **B is no smaller on x86-64,** where a push takes two instructions either way. On
  ARM64 it is 12% smaller.
- **A push after a `drop`, and `8 +loop`,** save and reload the register for nothing.
  **Reading:** a compiler that saw such pairs would gain in `bubble`, `siev` and `fib`
  beyond what B shows. B leaves them in on purpose.

## Left undone

- The Pi 400 timings.
- Variant C, two items in registers. The laptop gave no reason to go on to it.
