# Optimizing BasicForth

A record of the work that made compiled BasicForth code faster, one
technique at a time: what each one does, what it did to the code, and
what it gained on two machines that turned out to disagree.

Unlike the other pages in `docs/`, this one is a chronicle. It keeps what
was tried and what was measured at the time, and it is added to as the
work goes on. `docs/Engine_Plan.md` is the plan this work follows, and
`docs/Compiler.md` says how the compiler works now.

## The Two Machines

- **Laptop:** AMD Ryzen 9 8945HS (Zen 4), x86-64.
- **Pi 400:** Broadcom BCM2711, four Cortex-A72 cores, ARM64.

Both run the same Forth source through the same compiler design, written
twice in assembly. Every technique here is built on both.

## The Starting Point

v0.24.0, 2026-12-18. BasicForth is subroutine threaded: a definition is a
run of `call` instructions, one for each word, and the data stack is in
memory. A number was already compiled as an instruction and not as a call.

One word is followed through this page:

    variable total
    : add-small ( n -- )  dup 10 < if total +! else drop then ;

In v0.24.0 on x86-64 it compiled to 58 bytes and six calls:

    call   dup
    sub    $0x8,%r15
    movq   $0xa,(%r15)
    call   <
    mov    (%r15),%rax
    add    $0x8,%r15
    test   %rax,%rax
    je     else
    call   total
    call   +!
    jmp    then
    call   drop
    ret

`+!` was itself a Forth word that made five more calls.

## How It Was Measured

`tests/bench/run.py` (`tests/bench/README.md`). Seven programs, timed
whole, and a set of one-line loops with the empty loop's time taken off.

- `fib`, `siev`, `matrix` and `bubble` are Gforth's benchmark files.
- `mandel` is a fixed-point Mandelbrot set.
- `cd16sim` is a simulator of a 16-bit processor and `fcp` is a chess
  program, both written by other people for other Forths.

The Pi runs the loops with `--loops 20000000`. A saved result from one
machine says nothing about the other, and a run on another day can differ
by a few percent, so each step was compared with the step before it on
the same machine. Every step also passed the whole test suite with the
optimizations on and with them off (`BASICFORTH_OPTIMIZE=0`), on x86-64,
on ARM64 under qemu, and on the Pi.

## The Scoreboard

Laptop, in ms. The rows marked * were measured on 2026-12-23 by building
that commit again; the others were saved when the step merged.

| After | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| v0.24.0 | 104 | 158 | 27.7 | 531 | 82 | 618 | 1767 |
| 1. Small wins * | 100 | 134 | 26.8 | 316 | 79 | 582 | 1783 |
| 2. Groundwork * | 97 | 155 | 27.3 | 342 | 76 | 581 | 1583 |
| 3. Compiled in place | 97 | 120 | 13.1 | 64 | 56 | 216 | 544 |
| 4. Tail calls * | 95 | 120 | 12.4 | 65 | 42 | 197 | 484 |
| 5. Waiting operands * | 73 | 103 | 11.7 | 72 | 29 | 181 | 388 |
| ... primitives aligned | 73 | 101 | 11.0 | 68 | 28 | 176 | 370 |
| 6. Compare and branch | 69 | 101 | 10.7 | 50 | 28 | 176 | 367 |
| 7. Primitives copied | 21.6 | 40 | 3.3 | 37 | 11.4 | 84 | 193 |
| 13. Top of stack in a register | 21.0 | 37 | 2.7 | 32 | 11.6 | 80 | 157 |
| 14. Probes left out | 18.6 | 36 | 2.3 | 29 | 10.8 | 72 | 150 |
| 15. Copying words as primitives | 18.7 | 27 | 2.1 | 30 | 10.7 | 45 | 154 |
| 16. Short words in place | 17.8 | 25 | 2.1 | 29 | 10.6 | 38 | 124 |
| 18. Short colon words in place | 20.4 | 26 | 2.0 | 30 | 8.8 | 29 | 123 |
| 19. A short `does>` in place | 20.8 | 25 | 2.1 | 31 | 8.5 | 14.6 | 121 |
| 20. The loop index in registers | 20.8 | 23 | 1.9 | 27 | 8.7 | 15.2 | 121 |
| 21. `i` used where it is | 24.1 | 12.4 | 1.7 | 18 | 8.6 | 15.2 | 115 |
| 22. `i` with a scale and an offset | 24.0 | 12.6 | 1.8 | 17 | 8.2 | 15.4 | 118 |
| 23. Items in registers in a block | 20.8 | 10.7 | 1.3 | 11.5 | 5.8 | 12.6 | 92 |
| 24. `>r`, `pick` and loop bounds in a block | 17.0 | 10.0 | 0.66 | 9.8 | 3.7 | 12.0 | 87 |
| 25. Items carried round a loop | 19.7 | 8.3 | 0.49 | 10.5 | 3.6 | 11.4 | 89 |
| 31. The last step, measured 2026-12-28 | 16.8 | 8.0 | 0.51 | 13.4 | 3.8 | 12.4 | 85 |
| Of v0.24.0 | 0.16 | 0.05 | 0.02 | 0.03 | 0.05 | 0.02 | 0.05 |

Pi 400, in ms. Steps 1 and 4 are from the tables made when they merged;
step 1 was not timed there on three of the programs. Step 15 went in
before step 14 there, so its row is first.

| After | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| v0.24.0 | 294 | 585 | 50.7 | 1030 | 178 | 1299 | 3824 |
| 1. Small wins | 299 | 585 | | 570 | | 1304 | |
| 3. Compiled in place | 291 | 534 | 36.7 | 498 | 165 | 727 | 2202 |
| 4. Tail calls | 295 | 515 | 35.6 | 490 | 167 | 699 | 2056 |
| 5. Waiting operands, aligned | 260 | 509 | 31.9 | 495 | 168 | 663 | 1921 |
| 6. Compare and branch | 228 | 508 | 32.5 | 408 | 168 | 652 | 1845 |
| 7. Primitives copied | 181 | 450 | 32.4 | 395 | 163 | 675 | 1800 |
| 8. No saved return address | 180 | 451 | 30.1 | 403 | 150 | 654 | 1762 |
| 13. Top of stack in a register | 111 | 308 | 18.1 | 249 | 59 | 411 | 756 |
| 15. Copying words as primitives | 111 | 228 | 18.4 | 252 | 59 | 204 | 759 |
| 14. Probes left out | 104 | 221 | 15.9 | 237 | 58 | 200 | 746 |
| 16. Short words in place | 103 | 222 | 14.8 | 238 | 55 | 167 | 648 |
| 18. Short colon words in place | 106 | 222 | 15.2 | 232 | 42 | 134 | 644 |
| 19. A short `does>` in place | 102 | 220 | 15.5 | 235 | 42 | 84 | 639 |
| 20. The loop index in registers | 102 | 192 | 14.7 | 230 | 40 | 82 | 624 |
| 21. `i` used where it is | 104 | 113 | 14.5 | 185 | 40 | 86 | 594 |
| 22. `i` with a scale and an offset | 102 | 114 | 14.6 | 187 | 40 | 84 | 599 |
| 23. Items in registers in a block | 78 | 107 | 10.6 | 97 | 28 | 64 | 449 |
| 24. `>r`, `pick` and loop bounds in a block | 80 | 96 | 4.1 | 102 | 22 | 64 | 405 |
| 25. Items carried round a loop | 78 | 71 | 2.1 | 100 | 23 | 62 | 411 |
| 31. The last step, measured 2026-12-28 | 77 | 71 | 2.3 | 101 | 22 | 62 | 396 |
| Of v0.24.0 | 0.26 | 0.12 | 0.05 | 0.10 | 0.13 | 0.05 | 0.10 |

The laptop ended at 0.02 to 0.16 of its starting times and the Pi at
0.05 to 0.26. Steps 26 to 31 have no rows of their own but the last:
they are about looking names up, locals and short tests, and these
programs have no locals. `bubble` on the laptop did not get slower after
step 24: its rows from there on differ by where its code lies ("Where
Code Sits"). `fib` on the laptop has had the same instructions since
step 24; it measured 20 ms on the day of step 25, before and after it,
with the code at another address. Step 7 did most of it on the laptop
and step 13 on the Pi. On the laptop step 13 made four programs faster
and one slower, and step 14 took that one back to where it was. Step 15
is the two programs that copy and fill, on both machines, and step 16
the two real programs. Step 18 is `mandel` and `cd16sim`; `fib` on the
laptop is 2 ms slower after it with the same instructions at another
address. Step 19 is `cd16sim` alone, and steps 20 and 21 the sieve and
`bubble`.

## The Techniques

Each gain below is against the step before it.

### 1. Small Wins

`2@`, `2!` and `+!` became machine code; they were Forth words that made
five or six calls each. On x86-64 nine comparisons (`=` `<` `>` and the
rest) stopped using a conditional jump to make their flag.

| | Laptop | Pi 400 |
|---|---|---|
| `bubble` | 0.59 | 0.55 |
| a loop that reads a pair with `2@` | 0.53 | 0.57 |
| `siev` | 0.85 | 1.00 |

- `bubble` gained on both because its inner loop is `2@` and `2!`.
- The sieve gained only on the laptop: the comparisons changed only
  there, and ARM64's never had the jump.
- A second batch after step 3 did the same for `min` and `max` and made
  `<>`, `0<>` and `0>` machine code. No program row moved beyond its
  spread.

### 2. Groundwork

No gain was expected and none was found. One place in the compiler now
decides how a word reference compiles, each header says what kind of word
it is, and one switch turns every later optimization off. Compiled code
was byte for byte what it had been.

What it turned up is under "Where Code Sits" below: with the code
unchanged, `siev` read 134 ms before this step and 155 after it, and
`fcp` 1783 and 1583.

### 3. Constants and Variables Compiled in Place

A reference to a constant, a variable, a value or a deferred word stopped
calling that word. The number or the address is compiled into the
definition. In `add-small`, `call total` became

    sub    $0x8,%r15
    movq   $0x45ae80,(%r15)     \ total

| | Laptop | Pi 400 |
|---|---|---|
| `bubble` | 0.19 | 0.87 |
| `fcp` | 0.34 | |
| `cd16sim` | 0.37 | 0.56 |
| `matrix` | 0.48 | |
| a store to a variable in a loop | 31 ns to 0.7 | 13.4 ns to 1.1 |

(The Pi figures for `bubble` and `cd16sim` are against step 1. For `fcp`
and `matrix` only steps 1 to 3 together were timed there: 0.58 and 0.72.)

- **This is the largest single step on the laptop before step 7,** and a
  hand measurement had said so before anything was built: a sieve with
  its variables written as literals ran 5.4 times as fast.
- **Most of the laptop's gain was not the call.** A variable's cell sat
  inside the code that pushed its address. On x86-64 a store next to code
  that is running costs about 125 cycles. Once compiled code stopped
  running that stub, the store cost nothing extra, with nothing moved.
- **The Pi has no such penalty,** so it gained only the call.

### 4. Tail Calls

A definition that ends by calling a word jumps to it:

    : a2 a1 ;        call a1 ; ret     became     jmp a1

A word that calls itself last, with `recurse`, became a loop and uses no
return stack.

| | Laptop | Pi 400 |
|---|---|---|
| `mandel` | 0.75 | 1.01 |
| `fcp` | 0.89 | 0.93 |
| `cd16sim` | 0.91 | 0.96 |
| three words that each only call the next | 0.31 | 1.44 |

- **Most of the gain is in jumps to primitives,** not to colon words.
- **The Pi got slower on a chain of wrappers.** On ARM64 a word saves its
  return address when it starts and loads it back before the jump, and
  the Cortex-A72 pays for a load that follows its own store that closely.
  Step 8 answers it.
- **It is the step that could have broken programs.** A word that reaches
  for its caller's return address (`r> drop`) must still be called. Two
  looser rules were built first, each changed what a program printed, and
  the test suite passed both. The rule that held is a "clean" bit that
  carries through calls; the tests for it were written before the step.

### 5. Waiting Operands and Folding

A number, a constant or a variable's address is not compiled when the
compiler meets it. It waits for the next word, which may use it directly:
`1024 4 *` is one number, `4 +` is one add, `total @` is one load. In
`add-small` the push of `total` and the call to `+!` became

    mov    (%r15),%rcx
    add    %rcx,total(%rip)
    add    $0x8,%r15

| | Laptop | Pi 400 |
|---|---|---|
| `mandel` | 0.68 | 1.00 |
| `fib` | 0.77 | 0.88 |
| `fcp` | 0.80 | 0.93 |
| `siev` | 0.86 | 0.99 |
| `bubble` | 1.11 | 1.01 |

- **Using one known operand is worth more than folding two.** `core.fs`
  has 8 folds and 1,529 primitives compiled with an operand built in,
  half of them `@`.
- **`bubble` got slower on the laptop, and not from this step's code.**
  See "Where Code Sits": with the primitives aligned it read 1.06, and
  `fcp` went from 0.80 to 0.76.

### 6. A Comparison and Its Branch as One

A comparison directly in front of `if`, `while` or `until` makes no flag.
In `add-small`, the call to `<`, the pop and the test became

    cmpq   $0xa,(%r15)
    lea    0x8(%r15),%r15
    jge    else

| | Laptop | Pi 400 |
|---|---|---|
| `bubble` | 0.71 | 0.82 |
| `fib` | 0.94 | 0.87 |
| `fcp` | 0.98 | 0.96 |

- In `core.fs`, 451 of 813 such branches are taken together with a
  comparison.
- `fcp` moved little: most of its tests are `and if`, or a flag that a
  colon word returns.

### 7. Short Primitives Copied in Place

`dup`, `drop`, `swap`, `+`, `@`, `!`, `>r`, `r>` and 54 more short
primitives are not called. Their own instructions, up to 24 bytes or six
ARM64 instructions, are copied to where they are used. `add-small` now
makes no call at all:

    mov    (%r15),%rax          \ dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    cmpq   $0xa,(%r15)
    lea    0x8(%r15),%r15
    jge    else
    mov    (%r15),%rcx
    add    %rcx,total(%rip)
    add    $0x8,%r15
    jmp    then
    mov    (%r15),%rax          \ drop
    add    $0x8,%r15
    ret

| | Laptop | Pi 400 |
|---|---|---|
| `matrix` | 0.31 | 1.00 |
| `fib` | 0.32 | 0.79 |
| `siev` | 0.40 | 0.89 |
| `mandel` | 0.41 | 0.97 |
| `cd16sim` | 0.48 | 1.03 |
| `fcp` | 0.53 | 0.98 |
| `bubble` | 0.74 | 0.97 |

- **The laptop gained two to three times. The Pi gained on two programs
  and lost 3% on one.** This is the step where the machines part.
- **On the Pi, four `1+` in a row take 13.4 ns with the calls and 13.4
  without them.** Each `1+` loads the top of the stack from memory, adds,
  and stores it back, and the next one waits for that store. The reading:
  on the Cortex-A72 the time is in that chain, and the calls ran beside
  it. The copy limit made no difference there at 12, 16 or 24 bytes.
- **The dictionary grew.** `core.fs` takes 171 KB, was 157.

### 8. ARM64: No Saved Return Address Without a Call

An ARM64 definition opened by saving its return address and loaded it
back at each way out. After steps 4 and 7 many definitions contain no
call. At `;` the compiler checks, and replaces the save and each load
with `nop`. x86-64 has no such pair: its `call` and `ret` do that work.

| | Pi 400 |
|---|---|
| three words that each only call the next | 9.7 ns to 3.1 |
| `matrix` | 0.93 |
| `mandel` | 0.92 |
| `fcp` | 0.98 |

### 9. One Stub, and Its Data Beside It

The first part of separating code from data. A constant, a variable, a
value, a deferred word and a `does>` child now share one short stub: it
pushes the first cell of a two-cell record and jumps through the second.
`to`, `is` and `does>` write the record and no longer write into code.
Before this a stub called a routine that read the number out of the code
behind the call, and returned past it.

Step 3 had already taken these stubs out of compiled code, so no program
was expected to move, and none did beyond its spread. What gained is a
word reached by `execute`, by a tick, or as a deferred word's action, in
ns:

| | Laptop | Pi 400 |
|---|---|---|
| a constant, by `execute` | 5.5 to 1.5 | 14.2 to 4.6 |
| a `does>` child, by `execute` | 5.9 to 1.5 | 15.9 to 5.1 |
| a deferred word, by `execute` | 6.1 to 1.8 | 34.9 to 7.3 |
| a constant, as a deferred word's action | 5.1 to 0.6 | 11.0 to 0.9 |

- **It cost space and start-up time.** About 32 bytes more for each such
  word: `core.fs` takes 181 KB, was 171. Start-up is 1 ms slower on the
  laptop and 5 ms on the Pi: the same instructions, more cache misses in
  the dictionary search, whose headers now lie further apart.
- **It found a bug:** on x86-64 a second `does>` on a constant wrote past
  the end of the old stub.

### 10. Strings Out of the Code

The second region. The text of `s"`, `."`, `c"` and `abort"` was laid down
in the middle of the code, behind a call to a routine that read its own
return address, pushed the text's address and length, and returned past
the text. Now the text goes to a string space of its own and the code
holds two numbers. For `: t s" abc" type ;` on x86-64:

    call   (s")
    03 00 00 00 00 00 00 00 61 62 63      \ s" abc"
    jmp    type

became

    sub    $0x8,%r15
    movq   $0x4b0ee5,(%r15)     \ s" abc"
    sub    $0x8,%r15
    movq   $0x3,(%r15)
    jmp    type

The numbers go through the same path as a typed number, so they wait for
the next word: `s" abc" nip` compiles the number 3.

| | Laptop | Pi 400 |
|---|---|---|
| a string handed to a word, in ns | 5.2 to 0.6 | |
| `s" abc" 2drop`, in ns | 4.5 to 0 | 12.4 to 0 |
| the programs | within spread | within 1% |

- **No program moved** by more than its spread. The gain is for a
  program that handles strings in a loop.
- **The dictionary got room back:** `core.fs` takes 177 KB, was 181.
- **Every rollback now goes through one record,** which the code and
  header regions will use in their turn.
- **It found a bug:** a stack fault on a later line of a definition left
  the next `:` refused once.

### 11. Code in a Region of Its Own

The third region, and the one the others were for. A word's machine code
now goes to a code region of 64 MB, and its header and data to a data
region of 64 MB, with the 4 MB of string text between them. The compiler
kept its register as the code pointer, so no emitter changed, and HERE
became a cell in memory. Only the code region can be run.

Nothing a program runs got shorter. On x86-64 the instructions are the
same, at another address. On ARM64 data is now too far for one
instruction to reach, so a variable, a value or a deferred word takes
two: `ADRP` for the page, and the load or store with the rest of the
address in it.

| | Laptop | Pi 400 |
|---|---|---|
| start-up, in ms | 17.8 to 11 | 85 to 56 |
| the programs | within spread, but `fib` | within 2% |
| `var @ drop` on ARM64, in ns | | 0.42 to 0.53 |

- **Start-up is the gain,** and it was not the aim. It runs the same
  number of instructions in 41% fewer cycles on the laptop, with 4.1
  million misses in the first data cache where there were 10.3. Looking
  up a word walks the headers, and they no longer have code between
  them. Steps 7 and 9 had made start-up
  slower; it is now below where it was in v0.24.0.
- **`fib` on the laptop reads 20.6 ms, was 19.5.** It is where its code
  lies: see "Where Code Sits". Every definition now starts on a multiple
  of 16.
- **The extra ARM64 instruction** is inside the spread of every row
  that uses a variable.
- **A definition is limited to 1 MB of code,** which is as far as an
  ARM64 conditional branch reaches. With a region of 512 KB nothing had
  to check.
- **It found a bug:** on ARM64, code laid by hand outside a definition
  was never flushed from the instruction cache. qemu does not show it.

### 12. Headers in a Region of Their Own

The fourth region. A header (the name, the flags, where the code is) now
goes to a region of 16 MB that holds nothing else, each one a whole
number of cells and the next one right behind it. The data region is left
with what `here` and `,` lay down, so defining a colon word does not move
HERE at all.

No compiled instruction changed. Like step 11, this one moved what a
lookup has to walk past.

| | Laptop | Pi 400 |
|---|---|---|
| start-up, in ms | 10.6 to about 10 | 56 to 48 |
| the programs | within spread | within 2% |

- **Start-up again.** On the laptop it runs 0.3% more instructions in
  7% fewer cycles, with 2.4 million misses in the first data cache where
  there were 4.1. A lookup walks the headers, and they no longer have
  data between them. The laptop's start-up measured between 9.4 and
  10.3 ms over several runs; the fastest of 300 starts went from 10.5 ms
  to 9.8.
- **Over sections 11 and 12 start-up went from 17.8 ms to about 10 on
  the laptop and from 85 to 48 on the Pi,** with no change to how a word
  is looked up. The dictionary is still one linked list.
- **Headers and data together take what they took,** within 60 bytes:
  `core.fs` has 36,752 bytes of headers and 45,144 of data.
- **It found a bug from step 11.** Whether a typed line is worth saving
  was asked of HERE alone, and code no longer moves HERE: after `: foo [`
  the lines that finished the definition were left out of what `save`
  writes. The test now adds up every pointer.

### 13. The Top of the Stack in a Register

Step 8 of the engine plan. On ARM64 the top item of the data stack is in
the register X20, and X19 points to the second item. `1+` was a load, an
add and a store; now it is an add, behind one load that checks an item is
there. On x86-64 the register is R14, and R15 points to the second item.

| Pi 400, in ms | Before | After | |
|---|---|---|---|
| fib | 180 | 111 | 0.62 |
| siev | 461 | 308 | 0.67 |
| matrix | 29.9 | 18.1 | 0.60 |
| bubble | 412 | 249 | 0.60 |
| mandel | 151 | 59 | 0.39 |
| cd16sim | 636 | 411 | 0.65 |
| fcp | 1734 | 756 | 0.44 |

- **This is what step 7 did not give the Pi.** `i 1+ 1+ 1+ 1+ drop` took
  13.4 ns over the empty loop with the primitives called and with them
  copied. It takes 0.5 ns now. A store to the top of the stack followed
  by a load of it cost the Pi about 3 ns each time, and the laptop
  nearly nothing.
- **Stack underflow is still exact.** The depth is `(sp0 - X19) / 8` as
  before, and the first push onto an empty stack stores whatever X20
  holds in a spare cell. A word that takes N items reads the cell that
  can be read only if there are N, before it stores anything; a word
  with no such read of its own has a load into the zero register, the
  probe. 596 tests ask for an underflow, typed and compiled, and check
  that memory is unchanged.
- **The probe is cheap on the Pi.** The kernels written by hand had put
  it at 2 to 10 points. `fib`, `bubble` and the sieve came out at 0.60 to
  0.67 with it; the kernels had said 0.53 to 0.61.
- **A pop got longer and most other things shorter.** `if` is three
  instructions where it was two, and `v !` four where it was three. `+`
  is three where it was four, `4 +` two where it was three, and `drop`
  one. The compiled code of `core.fs` went from 91,004 bytes to 87,032.
- **Where the stack is handed on, X20 goes with X19:** `catch` and
  `throw`, an abandoned definition, a call into C, a worker's start.
  `catch` needs no store of its own: popping the xt leaves the item
  under it in the cell where `throw` looks for it.
- **Not done:** a push right after a `drop` stores what the `drop` just
  loaded, and `1+ 1+ 1+` probes three times.
- **Tried and not built:** one load pair for the probe and the pop of a
  two-item word. The programs came within 4% either way, except
  `cd16sim`, 27% slower.

x86-64 followed, built the same way. The two builds were run in turn,
three times each; these are the medians. The scoreboard row is the saved
baseline, `tests/bench/tos-laptop.json`.

| Laptop, in ms | Before | After | |
|---|---|---|---|
| fib | 20.5 | 20.9 | 1.02 |
| siev | 40.2 | 37.7 | 0.94 |
| matrix | 3.26 | 2.74 | 0.84 |
| bubble | 36.3 | 30.9 | 0.85 |
| mandel | 11.1 | 11.8 | 1.06 |
| cd16sim | 78.9 | 79.0 | 1.00 |
| fcp | 194.6 | 159.3 | 0.82 |

- **The laptop had little to gain where the Pi gained most.**
  `i 1+ 1+ 1+ 1+ drop` is not faster there. Its processor hands a value
  just stored to the next load of it without a wait, so `1+` took one
  cycle in memory and takes one in the register.
- **The probe is not cheap on the laptop.** `mandel` runs 10% more
  instructions and takes 6% more cycles, wherever its code sits. A build
  with no probes took 2% more cycles than the memory stack on `mandel`
  and 5% fewer on `cd16sim`.
- **The code grew by 5%,** from 91,985 bytes to 96,876 for `core.fs`.
  `4 +` is 7 bytes where it was 4, and three of the 7 are the probe. x86-64
  could add to the top item in memory in one instruction; ARM64 could
  not.
- **`mandel` was slower in every round, by 3 to 6%,** and the step was
  merged with that known. `fib` and start-up moved by 1 to 3% with where
  their code sits.

## Where Code Sits

Several results on the laptop turned on where code or data landed in
memory, with the instructions unchanged.

- **A variable's position.** The same `var @ drop` loop took 6 to 12 ns
  as the variable moved through eight positions. Step 3 ended it for
  compiled references.
- **The primitives' position.** In step 2, 38 bytes added ahead of the
  primitives slowed `fib` 5% and `mandel` 8%. In step 5, two unrelated
  branches added primitives and `bubble` ran 11% slower, because `2@` had
  moved across a cache line. Every x86-64 primitive now starts on a
  16-byte boundary.
- **A loop's position.** After step 7, `mandel` reads between 11.1 and
  12.6 ms as the dictionary is shifted 8 bytes at a time.
- **One instruction that was slower than three.** `+!` as a single add to
  memory was slower than the old Forth word, by about 70 cycles a call,
  wherever the variable sat beside its own stub. The primitive stays a
  load, an add and a store.

- **A definition's start.** After the split, `fib` takes 21.0 to 24.7 ms
  as its code is shifted 16 bytes at a time, and in the build before it
  took 19.8 to 24.3 shifted 8 bytes at a time.
  - After step 18 all seven programs were run with everything after
    `core.fs` shifted by 0, 16, 32 and 48 bytes. `fib` took 21.8, 19.8,
    19.7 and 25.2 ms. The other six stayed within 4% to 9%, about what
    their runs spread by, and no shift was best for all.
  - At every shift `fib` ran the same number of instructions and
    branches and missed the same number of branches (0.35%); only the
    cycles differed, 17% more at 48 than at 32.
  - On the Pi the same four shifts gave `fib` 101.8 to 103.1 ms, and
    every program within 4%.
  - So a definition is not started on a 64-byte boundary: one word of
    one benchmark would gain, at about 24 bytes a word. A change of the
    laptop's `fib` row from one step to the next of up to a quarter can
    be this alone.
- **`bubble`, from 9.8 ms after step 24 to 13.4 after step 31.** The
  builds of steps 24, 25 and 31 were run again on 2026-12-28 with the
  program shifted 16 bytes at a time, 16 shifts, 20 sorts in a run:

  | ms a sort | Least | Middle | Most |
  |---|---|---|---|
  | Step 24 | 11.0 | 12.1 | 13.9 |
  | Step 25 | 11.2 | 12.4 | 13.8 |
  | Step 31 | 11.5 | 12.4 | 13.9 |

  - The times repeat every 64 bytes. A sort is 143.7 million
    instructions in all three builds, and 54 to 66 million cycles by the
    shift. The inner loop is the same instructions.
  - No shift of any build came to 10 ms as a median that day.
  - **What counts is where the inner loop starts in its 64-byte line.**
    The loop is 46 bytes, so it lies in one line or across two. Counted
    with `perf` on the three builds at four shifts each, in millions a
    sort, 18 million rounds:

    | Loop starts at byte | Builds | Cycles | Slots with no instruction to fill them |
    |---|---|---|---|
    | 5 and 8 | 24, 25, 31 | 56 | 144 to 148 |
    | 21 and 24 | 24, 25, 31 | 59 to 60 | 192 to 198 |
    | 37 and 40 | 24, 25, 31 | 53 to 54 | 154 to 183 |
    | 53 and 56 | 24, 25, 31 | 65 to 66 | 232 to 236 |

  - Two builds with the loop at the same byte take the same cycles,
    within 2%. Instructions and taken branches are the same in every row,
    and about 0.1 million branches are missed in each.
  - The time goes in the delivery of instructions. From byte 37 to 53
    there are 80 million more empty slots; at six slots a cycle that is
    13 million cycles, which is the difference. Nearly all instructions
    came from the cache of decoded ones, so it is not the decoding. It is
    not known whether the branch predictor or that cache loses the time.
  - At byte 53 only two whole instructions of the loop come before the
    end of the line. A start at the beginning of a line is not the best
    one here: bytes 37 and 40 are.
- **The sieve, by which Gforth its source is from.** Gforth 1.0 has the
  end of the table in a constant where 0.7.3 has it in a variable. With
  v0.32.0, 20,000 sieves on the laptop at eight shifts of 16 bytes took
  164 to 186 ms from the 0.7.3 file and 146 to 232 ms from the 1.0 one,
  repeating every 64 bytes. The saved baselines use the 0.7.3 file.
- **A short start-up may cost a short program some speed.** The suite
  times one sort in a process, right after start-up, which was 11 ms of
  work until step 26 and is about 1 ms since. With a loop in front to
  warm the processor, `bubble` after step 31 took 0.8 to 1.6 ms less at
  each of four shifts; steps 24 and 25 did not change in one direction.
  Single runs vary by several ms, so this is likely and not certain.

The Pi showed none of these.

## Tried and Not Built

- **Padding.** Putting each variable's body on its own 64-byte line took
  a store to a variable from 160 cycles to 65. It cost 26 KB and 5% at
  start-up, made the variable's own stub slower, and added nothing once
  step 3 was in.
- **Two simpler rules for tail calls:** any callee but `>r`, `r>` and
  `r@`, and any callee whose own body has no return-stack word. Each
  changed what a program printed (step 4).
- **An earlier top-of-stack register,** removed in April 2026. It missed
  some stack underflows, and its `depth` was wrong. Step 13 keeps both
  right.

### 14. Probes Left Out

Step 9 of the engine plan, on x86-64 first. Step 13 gave every word that
touches no memory a probe, a load that faults if its items are not
there, and `1+ 1+ 1+` had three of them where only the first can fault.
The compiler now keeps a count of the items that the code laid down so
far has shown to be on the stack, and leaves out a probe that the count
covers. The count starts at zero in each definition, after a call and
wherever a branch lands.

It was counted and timed before it was built. A script walked the
compiled code as such a compiler would and found 855 of the 1,718 probes
in `core.fs` checking what was already known. Then those probes were
overwritten with `nop` in a running system, which moves no code, and the
programs were timed, at four placements 16 bytes apart. The last column
is what that gave. The two builds were run in turn, three times each;
these are the medians, and the scoreboard row is the saved baseline,
`tests/bench/probes-laptop.json`.

| Laptop, in ms | Before | After | | With `nop` |
|---|---|---|---|---|
| fib | 20.1 | 18.6 | 0.93 | 1.00 |
| siev | 37.2 | 36.8 | 0.99 | 0.97 |
| matrix | 2.76 | 2.31 | 0.84 | 0.82 |
| bubble | 30.3 | 29.9 | 0.99 | 0.98 |
| mandel | 11.8 | 11.2 | 0.95 | 0.93 |
| cd16sim | 79.4 | 74.8 | 0.94 | 0.94 |
| fcp | 157.3 | 152.2 | 0.97 | 0.96 |

- **The `nop` told the truth on the laptop,** within 0.02 on six of the
  seven. `fib` gained 7% that it had not shown; `fib` moves with where
  its code sits, and the build moved it.
- **793 probes went.** `core.fs` has 925 left, and 94,471 bytes of code
  where it had 96,876. With every probe turned into `nop` the programs
  had been within 0.015 of the figures above, so the ones that stay
  cost little.
- **`mandel` is back where it was before step 13,** which had made it 6%
  slower.
- **The count cannot be left standing by mistake.** It is kept with the
  value of the code pointer it holds at. A part of the compiler that
  knows nothing of it lays down code, the code pointer moves, and the
  count is void. A wrong count could only take out a probe, so the worst
  a mistake could do is miss an underflow; no program that has its items
  can compute anything else.
- **Underflow is still exact.** 2,516 generated definitions run every
  copied primitive, and everything else the compiler lays down in place,
  with each number of items that is too few, some from the caller and
  the others from the definition. What each primitive needs and leaves
  is in its header, and a script works the same numbers out from its
  instructions. A wrong number put in on purpose failed both.
- **The same timing did not work on the Pi.** ARM64 has as many probes
  to leave out, 805 of 1,693. But on the Cortex-A72 an instruction in a
  probe's place costs as much as the probe: with `nop` there `cd16sim`
  and `mandel` were 9% and 12% slower, and with a load from another
  address they were level. So ARM64 was built to find out.
- **Left:** 57 probes inside `-`, `min` and `max`, where the probe sits
  among the other instructions; 51 that would go if the count were kept
  where both ways to a `then` have the item; and in `fcp` 218 around
  immediate words that call `evaluate`.

**On ARM64 it was built the same day, and held.** Every probe of a
copied primitive is its first instruction there, so all of them can go,
those of `-`, `min` and `max` too: 818 of the 1,693 in `core.fs`. Six
programs were 1% to 15% faster on the Pi and `cd16sim` was 8% slower,
412.6 ms to 445.0, in every round.

- **Three probes did it.** The `nop` tool could turn off any chosen
  probes of the old build, so the 913 that the compiler would leave out
  were halved until the slowdown stayed with one half. All of it was in
  `core.fs` and none in the program's own code; then in 100 probes, in
  12, and in 4 that sit in one loop.
- **The loop is the one in `move`,** a colon word then:
  `over i + c@ over i + c!`, a byte to a pass. A profile had 37% of the
  time of `cd16sim` in it. Without three of its probes the program was
  8% slower, and without any two of them it was not.
- **Why is not known.** Alone, `move` was 3% slower without them, where
  a loop that adds bytes up was 16% faster.
- **The loop was replaced, not the rule.** Step 15 made `move` a
  primitive, and step 14 on top of it has no program slower:

| Pi 400, in ms | Before step 15 | Step 15 | Step 14 on top | |
|---|---|---|---|---|
| fib | 109.3 | 111.4 | 103.6 | 0.93 |
| siev | 309.6 | 227.9 | 221.3 | 0.97 |
| matrix | 18.5 | 18.4 | 15.9 | 0.86 |
| bubble | 248.6 | 251.7 | 236.6 | 0.94 |
| mandel | 60.0 | 59.0 | 58.1 | 0.99 |
| cd16sim | 409.9 | 203.6 | 200.4 | 0.98 |
| fcp | 756.6 | 759.4 | 746.1 | 0.98 |

The three builds were run in turn, three times each; these are the
medians, and the last column is step 14 against step 15. The baselines
are `tests/bench/copy-pi400.json` and `probes-pi400.json`.

### 15. Copying Words as Primitives

`move`, `cmove`, `cmove>` and `fill` were colon words in `core.fs` that
handled a byte in each pass of a loop. They are assembly now, on both
architectures, 8 bytes at a time and then the 0 to 7 left over. It was
not in the plan: step 14 on the Pi found it.

| ns a byte | Laptop, before | After | Pi 400, before | After |
|---|---|---|---|---|
| `move`, 4,096 bytes | 2.3 | 0.02 | 13.4 | 0.15 |
| `cmove`, 4,096 bytes | 1.8 | 0.02 | 10.7 | 0.14 |
| `fill`, 4,096 bytes | 1.1 | 0.008 | 10.1 | 0.15 |
| `move`, 16 bytes | 2.6 | 0.10 | 14.7 | 0.73 |
| `fill`, 16 bytes | 1.6 | 0.16 | 10.0 | 1.28 |

| Laptop, in ms | Before | After | |
|---|---|---|---|
| fib | 18.7 | 18.5 | 0.99 |
| siev | 36.5 | 26.5 | 0.73 |
| matrix | 2.38 | 2.17 | 0.91 |
| bubble | 29.7 | 29.5 | 0.99 |
| mandel | 11.3 | 11.1 | 0.98 |
| cd16sim | 74.1 | 44.8 | 0.60 |
| fcp | 153.1 | 153.3 | 1.00 |

The Pi is in the table above: `cd16sim` at 0.50 and the sieve at 0.74.

- **Two of the seven programs copy or fill.** `cd16sim` copies its
  registers with `move` at every clock, and the sieve sets its 8,190
  flags with `fill`. `matrix` is 9% faster on the laptop and level on
  the Pi; the other four did not change beyond their spread.
- **`cmove` and `cmove>` still mean one byte at a time.** `cmove` to one
  byte above repeats the first byte through the region, and programs
  use that. Eight bytes at a time give the same result unless the
  destination is 1 to 7 bytes away on the side where the copy repeats,
  and only then does the loop go byte by byte.
- **x86-64 has `rep movsb` from 256 bytes on, and for `fill`
  `rep stosb`.** `rep movsb` takes 3 to 16 ns to start, in which the
  loop copies a short string several times over.
- **No `std` on x86-64.** Ctrl-C can end a primitive at any instruction
  and what runs next expects the direction flag clear, so copying
  downward is a loop.
- **Checked against the old words.** `tests/copies.fs` runs each of the
  four against a byte loop in Forth: 1,369 pairs of length and distance
  for each that copies and 1,998 cases for `fill`, the whole buffer
  compared each time. A primitive broken on purpose, six ways, failed.

### 16. Short Words in Place

After step 15 the seven programs were profiled on the laptop, with
`perf`, each sample given to a word by the dictionary's headers.

| Program | Where the time is |
|---|---|
| fib, bubble, siev, matrix | 93% to 99% in one loop of their own |
| mandel | 76% in four words of 34 bytes or less, three its own and `2*` |
| cd16sim | 13% in `=` and `over` as called primitives; 26% in words of 48 bytes or less |
| fcp | 5.0% in `cells`, 1.5% in `u>`, 1.2% in `cell+` |

- **`cells`, `cell+`, `2*` and `u>` were colon words,** each one or two
  instructions behind a call. They are primitives now, laid down in
  place: `cells` is a shift by 3, and `u>` in front of `if`, `while` or
  `until` is a compare and a jump.
- **`=` and `over` were `of`.** `cd16sim` has 91 of them, and the
  assembly that compiles `of` laid down calls to `over`, `=` and `drop`
  by hand, past the optimizer. It now hands the three to the compiler
  as if they had been typed, so the comparison and its branch are one.
  The bytes are those of `over = if drop`, and a test compares them.
- **Each was timed first with a stand-in in the source,** an immediate
  word that evaluates its text. `cells` and `cell+` gave `fcp` 0.90 on
  the laptop and 0.99 on the Pi; `of` gave `cd16sim` 0.88 and 0.89.

| In ms | Laptop, before | After | | Pi 400, before | After | |
|---|---|---|---|---|---|---|
| fib | 18.8 | 19.5 | 1.04 | 103.4 | 102.5 | 0.99 |
| siev | 26.9 | 27.6 | 1.02 | 222.5 | 222.3 | 1.00 |
| matrix | 2.25 | 2.13 | 0.95 | 15.7 | 14.8 | 0.94 |
| bubble | 32.4 | 33.1 | 1.02 | 236.9 | 238.3 | 1.01 |
| mandel | 11.7 | 11.2 | 0.96 | 58.0 | 54.6 | 0.94 |
| cd16sim | 47.2 | 40.3 | 0.85 | 199.7 | 166.8 | 0.84 |
| fcp | 155.7 | 130.1 | 0.84 | 744.8 | 648.4 | 0.87 |

The two builds were run in turn, three times each. On the laptop the
runs of `fib`, the sieve and `bubble` overlap, and the machine was
busier than when the baseline in the scoreboard was saved.

- **`fcp` gained more on the Pi than its stand-in said,** 0.87 against
  0.99. The stand-in had only `cells` and `cell+`; `u>` and `of` are
  the rest.
- **`mandel` gained from `2*` alone.** Its own three short words are
  still called.

### 17. Three Constants

Counting the references in the compiled code of `core.fs` showed `true`
as its most called word: 126 calls to `: true -1 ;`, and 25 to `bl`.
`true`, `false` and `bl` became constants, which compile to a number in
place.

| | startup | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|---|
| Laptop, before | 11.8 | 18.6 | 26.1 | 2.11 | 30.4 | 10.6 | 38.0 | 126.6 |
| Laptop, after | 11.7 | 18.7 | 26.8 | 1.97 | 30.2 | 10.9 | 38.5 | 125.2 |
| Pi, before | 48.0 | 103.5 | 221.9 | 15.4 | 237.0 | 54.8 | 167.8 | 647.5 |
| Pi, after | 48.6 | 102.0 | 222.2 | 15.0 | 239.7 | 53.9 | 167.3 | 646.4 |

Medians in ms: the programs from three runs of each build in turn,
start-up from 150 starts of each in turn (300 on the laptop). The
laptop's "after" build also has the fault handler of the same day.

- **Nothing moved.** Every difference is inside the spread of the runs.
  None of the seven programs calls `true` or `bl` in its inner loop, and
  start-up does not either.
- **The code of `core.fs` is 1,152 bytes longer** (100,042 to 101,194 on
  x86-64): a number in place is longer than a call.
- **Why it was kept:** a number in place can be folded into the word
  after it, and a call cannot.
- **A count of calls in the code is not a count of calls made.** The
  profile of step 16 found what was worth doing; this count did not.

### 18. Short Colon Words in Place of a Call

The profile of step 16 put 76% of `mandel` in four words of 34 bytes or
less and 26% of `cd16sim` in words of 48 bytes or less. Each was reached
by a call and left by a return.

A copy of the word's bytes would not do: compiled code holds addresses
relative to where it is. So the compiler keeps, for a short word, the
list of what it was made of, each number and each word, and a reference
to the word compiles the list again where the call would have been.

- **The optimizer works across it,** since the items go through the same
  path as typed words. `: sq dup * ;  : t 3 sq ;` compiles `t` to a 9.
- **A short word in a short word** gives its own items to the list, so a
  list never leads to another and the limit counts what is laid down.
  `: fx* * descale ;` comes out whole.
- **Nothing says what does not qualify.** The list is dropped when an
  immediate word runs, other than a comment, and when the code pointer
  is not where the last item left it. `;` keeps it only for a word that
  touches no return address, the rule tail calls had already.
- **The limit is 8 items.** With 4, `mandel` took 9.5 ms on the laptop
  where 8 took 8.4; 16 made `core.fs` longer and nothing faster.

| | startup | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|---|
| Laptop, before | 11.7 | 18.4 | 26.8 | 2.07 | 29.1 | 10.4 | 38.6 | 126.3 |
| Laptop, after | 11.9 | 20.4 | 26.3 | 2.01 | 30.2 | 8.8 | 28.8 | 122.5 |
| | | 1.11 | 0.98 | 0.97 | 1.04 | 0.85 | 0.75 | 0.97 |
| Pi, before | 48.3 | 105.1 | 222.1 | 15.4 | 238.7 | 55.2 | 167.8 | 653.6 |
| Pi, after | 50.2 | 105.7 | 222.2 | 15.2 | 232.5 | 42.0 | 134.1 | 643.5 |
| | | 1.01 | 1.00 | 0.99 | 0.97 | 0.76 | 0.80 | 0.98 |

Medians in ms: the programs from three runs of each build in turn,
start-up from 200 starts of each in turn on the Pi and 500 on the
laptop.

- **`fib` is slower on the laptop and has not changed.** Its 104 bytes
  are the same instructions in both builds, at an address ending in 50
  before and in 40 after. Put at the same offset the two builds take the
  same time. It is the effect of "Where Code Sits", and the Pi does not
  show it.
- **Start-up pays for it.** `core.fs` has short words of its own, and
  compiling a body again costs more than compiling a call: 9.7 KB more
  code on x86-64 and 7.3 KB on ARM64, 2 ms on the Pi and about 0.15 ms on
  the laptop.
- **`cd16sim` gained more than its share in short words suggested** on
  the laptop, 0.75 where 26% of its time was in them: what was a call, a
  body and a return is often one or two instructions once the optimizer
  sees both sides.
- **`dis` cannot say which word a body came from.** Nothing in the code
  marks it.

### 19. A Short does> in Place of a Call

`cd16sim` makes its wires and masks with two defining words,
`: w: create -1 , does> ;` and `: mask create , does> @ and ;`, and uses
their children all through its inner words. Each use pushed the child's
address and called the code after the `does>`. The profile put 9% of the
program in that code.

The list of step 18 is kept for the code after a `does>` as well, behind
the header of the defining word. A reference to a child leaves the
child's address waiting, as a `create`d word's does, and compiles the
list after it.

- **A child finds the list by its record,** which holds the address of
  the code after the `does>`. The newest older word whose code starts at
  or below that address is the defining word.
- **Only what is after the `does>` has to qualify.** `>r` or `execute` in
  front of it does not matter: that part runs when the child is made.
- **The address folds.** A child of `w:` is its address and no more, so
  `a @` is one load. A child of `mask` is a load and an `and`.
- **A child in a short word** gives the list its address and the items
  after its `does>`, so a short word built on children is laid down
  whole where it is used.
- **More than one `does>` in a defining word** and its children are
  called, as before.

| | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Laptop, before | 20.0 | 26.1 | 2.08 | 29.8 | 8.4 | 28.6 | 121.6 |
| Laptop, after | 20.8 | 25.2 | 2.05 | 30.6 | 8.5 | 14.6 | 121.5 |
| | 1.04 | 0.96 | 0.99 | 1.03 | 1.01 | 0.51 | 1.00 |
| Pi, before | 102.4 | 222.4 | 15.4 | 235.8 | 42.8 | 131.8 | 640.2 |
| Pi, after | 101.9 | 220.4 | 15.5 | 235.0 | 41.9 | 84.2 | 638.6 |
| | 1.00 | 0.99 | 1.01 | 1.00 | 0.98 | 0.64 | 1.00 |

Medians in ms, from three runs of each build in turn.
Start-up did not move: 50.2 and 50.1 ms on the Pi from 200 starts of
each in turn, 11.85 and 11.81 on the laptop from 400.

- **The gain is several times the 9%.** The profile counted the time in
  the code after the `does>`. The call and the return went too, the
  address became part of the load, and the optimizer sees through a
  short word to the children in it. `cd16sim` compiles to 29.4 KB of
  code where it was 38.4.
- **`core.fs` compiles to the same code.** Its headers are 48 bytes
  longer.

### 20. The Loop Index in Registers

`do` put the index and the limit on the return stack, and `loop` took
both off, added one, compared, and put both back: on every pass, so that
`i` could read the index there. The sieve, `bubble` and `matrix` are
loops and little else.

Before it was built the inner loops of the sieve and of `bubble` were
written by hand both ways (the branch `scratch/loop-kernels`). In ns a
pass:

| | Laptop sieve | Laptop bubble | Pi sieve | Pi bubble |
|---|---|---|---|---|
| as compiled | 1.26 | 1.12 | 8.9 | 6.8 |
| the pair in registers | 1.04 | 1.07 | 8.3 | 7.8 |
| and `i` used in place, the step known | 0.42 | 0.73 | 3.6 | 3.3 |

So the registers alone were worth little, and most of a pass is `i`
going onto the data stack and off again. The plan became two parts, and
this step is the first: it puts the pair where the second can use it.

- **Two registers, as a sum.** One holds `limit - 2^63` and the other
  `index - limit + 2^63`; `i` is the two added. The second overflows
  just where the index reaches the limit, from either side, so `loop`
  is an add of 1 and a branch on no overflow, and `+loop` an add of the
  step, the pop of the step and the same branch. `+loop` was fourteen
  instructions on x86-64 and ten on ARM64.
- **`do` saves the pair of the loop around it** on the return stack and
  every way out puts it back, so to a definition the two registers are
  callee-saved. That is two cells, as before, and what counts
  return-stack cells did not change. `j` adds the two saved cells.
- **`catch` saves the pair too,** since a `throw` passes the ends of the
  loops it leaves.
- **Every routine has to keep the two registers.** The assembly's rule
  was already to save a callee-saved register before borrowing it, and
  nothing had relied on it. `tests/check_kept_registers.py` reads the
  built program and follows every path through each routine. On x86-64
  55 of 472 routines use RBX or RBP and six lost one: the compilers of
  `loop`, `+loop`, `else` and `repeat`, and the two that build a
  header. On ARM64 three of 512 use X27 or X28 and all three put it
  back.

| | startup | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|---|
| Laptop, before | 10.7 | 20.7 | 26.8 | 2.01 | 29.9 | 8.7 | 15.0 | 122.3 |
| Laptop, after | 10.8 | 20.8 | 22.8 | 1.87 | 26.8 | 8.7 | 15.2 | 120.9 |
| | | 1.01 | 0.85 | 0.93 | 0.90 | 1.00 | 1.01 | 0.99 |
| Pi, before | 47.4 | 101.5 | 221.8 | 15.3 | 236.2 | 42.0 | 83.0 | 640.8 |
| Pi, after | 47.1 | 101.6 | 191.5 | 14.7 | 229.9 | 39.9 | 81.9 | 623.8 |
| | | 1.00 | 0.86 | 0.96 | 0.97 | 0.95 | 0.99 | 0.97 |

Medians in ms, from three runs of each build in turn.

- **The empty loop** went from 0.41 ns a pass to 0.20 on the laptop and
  from 3.97 to 1.12 on the Pi, as the kernels had it.
- **The sieve came to 0.85 and 0.86,** where the kernel of its inner
  loop gave 0.83 and 0.94.
- **The loop rows of the bench went up,** by as much as 3 ns on the Pi.
  Each has the time of the empty loop taken off, and that is now 2.85 ns
  less.
- **A `+loop` also ended at the point 2^63 away from the limit** in the
  old test for crossing. It ends only at the limit now.

### 21. The Index Used Where It Is

`i @` pushed the index and then loaded through what it had pushed. The
compiler already lets a number or a variable's address wait for the next
word, so that `v @` is one load. The index of the loop became a third
kind of waiting item: not known when compiling, but known to be in two
registers.

- **A word with a short form takes it from there.** `i @` is a push of
  the old top and `mov (%rbx,%rbp),%r14`, or `ldr x20, [x27, x28]`.
  `0 i c!` is one store. `i +` adds the sum of the two to the top. The
  loads and stores, `+ - * and or xor`, and the comparisons have it.
- **Nothing is folded with it,** since it is no number: `i 4 +` is a
  push and one add.
- **It is written out, as the push it was, before anything that could
  tell:** a call, a branch, `do`, `loop`, `leave`, the end of a line.
- **`+loop` takes a number that waits** as its step. `1 cells +loop` is an
  add of 8 to one register and the branch.
- **`2@` and `2!` got a short form** for a known address, for `i 2@` in
  `bubble`, and `pair 2@` has it too.

| | startup | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|---|
| Laptop, before | 10.8 | 20.8 | 22.8 | 1.87 | 26.8 | 8.7 | 15.2 | 120.9 |
| Laptop, after | 11.0 | 24.1 | 12.4 | 1.73 | 18.3 | 8.6 | 15.2 | 115.5 |
| | | 1.16 | 0.54 | 0.92 | 0.68 | 0.99 | 1.01 | 0.96 |
| Pi, before | 49.2 | 103.8 | 192.5 | 14.5 | 228.0 | 39.3 | 81.9 | 625.0 |
| Pi, after | 49.6 | 104.2 | 113.4 | 14.5 | 185.5 | 40.5 | 86.2 | 593.9 |
| | | 1.00 | 0.59 | 1.00 | 0.81 | 1.03 | 1.05 | 0.95 |

Medians in ms, from three runs of each build in turn.

- **The kernels had said** 0.40 for the sieve's inner loop on the
  laptop and 0.43 on the Pi, and 0.68 and 0.42 for `bubble`'s. The
  programs came to 0.54 and 0.59, and 0.68 and 0.81. `bubble`'s kernel
  never swapped, and the program swaps.
- **Steps 20 and 21 together:** the sieve at 0.46 of its time on the
  laptop and 0.51 on the Pi, `bubble` at 0.61 and 0.79.
- **`fib` is slower on the laptop and has not changed.** `core.fs`
  compiles to 336 bytes less, so `fib` has the same instructions at
  another address, and "Where Code Sits" measured it between 19.7 and
  25.2 ms by address alone.
- **`cd16sim` is 5% slower on the Pi,** in all three runs, and it is
  fewer instructions. The only words of it that compile differently
  store a known 0: `mov x9, #0` and a store of X9 became a store of XZR.
  Everything behind each such store sits 4 bytes sooner. Moving all code
  by 16, 32 or 48 bytes changed either build by up to 4 ms and left the
  new one 2 to 3 ms behind at each, so it is where code sits inside a
  word, which moving whole words does not change.

### 22. The Index With a Scale and an Offset

After step 21, `i @` was one load, but an array is seldom read that way.
`arr i cells + @` pushed the address of `arr`, pushed the index, shifted
it, added, and loaded through the sum: ten instructions on x86-64. Each
word alone had little to give, `i 1+` one instruction and `i cells`
none. The gain was in taking the phrase as one item.

- **The `i` that waits got a scale and an offset.** `cells` and `2*`
  raise the scale, up to 8. `1+`, `1-`, `cell+`, `char+` and a number
  added or taken off go into the offset, and so does the address of the
  array, added on either side. None of these compiles anything.
- **The word that uses it compiles the address.** On x86-64 the sum of
  the two registers goes into RAX, and the instruction has the rest:
  `mov arr(,%rax,8),%r14`. On ARM64 it is the sum, the address of the
  array by `ADRP` and `ADD`, and `ldr x20, [x10, x11, lsl #3]`.
- **Anything else writes it out** as the push and the arithmetic it
  stood for.
- **`-rot` became a primitive** in the same step. It was `rot rot`.

Two hand-written kernels came first (`main3.c` on the branch
`scratch/loop-kernels`). They said the store with a known value would
come to about a third of its time on both machines, and that a loop
summing the array would not move on the laptop.

| A pass, in ns | `arr i cells + @ drop` | `7 arr i cells + !` |
|---|---|---|
| Laptop, before | 0.67 | 0.81 |
| Laptop, after | 0.19 | 0.05 |
| Pi, before | 1.69 | 3.89 |
| Pi, after | 0.60 | 0.29 |

Medians of three runs of each build in turn, with an empty loop of the
same shape taken off; the two rows are new in the bench.

- **The store came to less than the kernel said,** 0.06 and 0.07 of its
  time. The kernel's 0.35 had the loop's own add and branch in it, and
  the bench takes those off.
- **The seven programs did not move:** every one is within its spread on
  both machines, and on x86-64 the sieve and `matrix` compile to the
  same instructions as before. None of them indexes an array by `i cells`
  where its time goes.
- **Two loop rows measure slower on the Pi:** `i dup drop drop` 0.98 ns
  to 1.48, with the same instructions, and `i 1+ 1+ 1+ 1+ drop` 1.06 to
  1.79, with one add where there were four. Both push a cell and pop it
  again a few instructions later. Loops of that kind with the same
  instructions, timed apart, took from 446 to 598 ms for 200 million
  passes at different addresses, so the rows do not say the shorter code
  is slower.
- **`core.fs` compiles to 512 bytes less** on x86-64 and 304 less on
  ARM64.

### 23. Items in Registers Inside a Block

After step 22 the inner loop of `matrix` was 35 instructions a pass on
x86-64, and 8 of them were the work. The rest moved items between the
top register and memory for `over`, `swap`, `>r` and `r>`. Every word
left the stack the way a called word expects it: the top in R14, the
rest in memory, the pointer moved.

Kernels written by hand came first (`scratch/stack/RESULTS.md` on the
branch `scratch/stack-kernels`): four hot words with the stack kept that
way only at calls and branches. They ran in 0.35 to 0.85 of the time.

- **The compiler keeps a model of the top of the stack.** Each item is a
  number, an address, the loop's index, a register, or a cell that was
  on the stack already and is read when it is used.
- **A stack word changes the model and compiles nothing:** `dup drop
  swap over rot -rot nip tuck 2dup 2drop`.
- **A word with operands takes them where they are.** `over +` is
  `add (%r15),%r14`. `: square dup * ;` is `imul %r14,%r14`.
- **At a boundary everything is written out:** a call, a branch, a place
  a branch lands, `;`, a line's end, a word the model does not know. The
  pointer moves once, first if the stack grows and last if it shrinks.
  An item already in its place is left alone, and an item is stored
  only when nothing still reads the place it goes to. Items that go
  round in a circle are broken through a spare register.
- **A load, a store and a probe stay where their word stands,** so a
  word that runs out of items or reads a bad address stops at the same
  place with the same stores done. A fault empties the stack, so the
  items not yet written are never seen.
- **Six registers hold items** on x86-64 beside R14: RSI, RDI and R8 to
  R11. On ARM64 it is X1 to X8 beside X20. Eight items waiting, or too
  few registers free, is a boundary too.

x86-64 went in first and ARM64 a day later, by the same design. Where
they differ:

- **The load that is the new top.** x86-64 holds the last load back and
  lays it down at the write-out, into R14. ARM64 lays every instruction
  down, and at the write-out takes the last one back if its result is
  the new top, and lays it down again with X20 for its result.
- **Moving the pointer.** ARM64 moves X19 inside a store or a load that
  touches a cell anyway (`str x1, [x19, #-16]!`, `ldr x1, [x19], #8`),
  and two cells side by side are one `stp` or `ldp`.
- **A flag for `if`** is `cbz` or `cbnz` on the register it is in.

| Laptop, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 23.5 | 12.9 | 1.74 | 16.4 | 8.3 | 14.7 | 114 |
| After | 20.8 | 10.7 | 1.31 | 11.5 | 5.8 | 12.6 | 92 |
| Ratio | 0.88 | 0.83 | 0.76 | 0.70 | 0.70 | 0.86 | 0.81 |
| The kernel said | 0.85 | | 0.35 | 0.67 | 0.43 | | |

| Pi 400, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 104 | 114 | 14.5 | 185 | 41 | 86 | 599 |
| After | 78 | 107 | 10.6 | 97 | 28 | 64 | 449 |
| Ratio | 0.75 | 0.94 | 0.74 | 0.52 | 0.67 | 0.75 | 0.75 |
| The kernel said | 0.75 | | 0.34 | 0.56 | 0.57 | | |

Medians of three runs of each build in turn.

- **All seven moved on both machines,** the two real programs by 14% and
  19% on the laptop and by 25% each on the Pi.
- **`fib` and `bubble` came to what their kernels said.** On x86-64
  `fib` is the kernel's 19 instructions, and the inner loop of `bubble`
  its 6 without a swap and 10 with one. On ARM64 they are 20, 6, and 10
  where the kernel has 9.
- **`matrix` came part of the way.** Its inner loop is 28 instructions
  on x86-64 and 22 on ARM64 where the kernels have 13, and `step` of
  `mandel` 47 and 41 where they have 31 and 33. `>r`, `r>` and `pick`
  are still boundaries there.
- **Start-up did not grow on the laptop:** 11.1 ms before and 10.5
  after. On the Pi it measured 49.6 and 50.8, inside the spread of its
  runs. The compiler does more for each word, and `core.fs` compiles to
  82639 bytes of code on x86-64 where it was 103001, and 75632 on ARM64
  where it was 89332.
- **Loop rows:** `i dup drop drop`, `i 1+ 1+ 1+ 1+ drop`, `i 4 + drop`
  and `arr i cells + @ drop` measure the same as the empty loop.
- **`dis` names fewer words.** An instruction can come from several
  words, and a stack word from none.
- **On ARM64 a store by itself is one instruction longer,** and `drop
  drop drop` four where it was three: the probe is its own instruction.

The check was one that generates definitions at random and runs each
with the optimizations on and off (`tests/block_cases.py`), beside the
suites. A second generator, written apart from the first, with branches,
loops, calls, `>r` and faults in its definitions, ran 110,000 of them on
the x86-64 build with the optimizations on and off and on the build
before, and 90,000 the same three ways on the Pi: no difference.

### 24. The Return Stack, pick and Loop Bounds Inside a Block

After step 23 a pass of the inner loop of `matrix` was 28 instructions
on x86-64 where the kernel written by hand had 13. Its body is
`>r over @ over @ * r> + ...`, and `>r` and `r>` each wrote everything
out. `step` of `mandel` was 47 where the kernel had 31, for `pick`.
On ARM64 the two were 22 for 13 and 41 for 33. x86-64 went in first and
ARM64 the same day.

- **`>r` holds its item beside the model,** up to four of them, and
  `r>` and `r@` take it from there. Nothing is compiled for the three.
  At a boundary the held items are pushed, the oldest first, before
  anything else is written out, so the return stack is what a called
  word, `exit`, `catch` or `j` expects. With nothing held, `r>` and `r@`
  are the copied primitives as before.
- **`pick` with a number in front of it** is one more item, the same as
  the one it names, as `over` is.
- **`negate invert abs min max 2/`** work on a register: `neg`, `not`,
  a `cmp` and a `cmov` for `min` and `max`. A shift by a count that is
  on the stack moves the count to RCX.
- **`do` and `?do` take the limit and the start from the model.** They
  were written to the stack and read back.
- **The end of a line of a file ends no block.** Nothing of the program
  runs between two lines of a file, so what waits at the end of one
  waits on. A line typed at the prompt, and a line of `evaluate`, still
  end one. The worker that built the step added this; it was not in the
  plan, and every figure here was measured with it in.

Where ARM64 differs:

- **A held item is pushed with 16 bytes,** `str x1, [sp, #-16]!`, as
  `>r` does there to keep SP aligned. (Step 31 made both an `stp`
  with a zero.)
- **`abs` is `cmp` and `cneg`, `min` and `max` `cmp` and `csel`,** and a
  shift by a count in a register one instruction.
- **`pick` deeper than 3900 items** writes everything out first, so the
  offset always fits the load.
- **The load of the new top that `>r` makes** is taken back when nothing
  needs it.

| Laptop, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 20.0 | 11.2 | 1.37 | 9.8 | 5.6 | 12.9 | 93 |
| After | 17.0 | 10.0 | 0.66 | 9.8 | 3.7 | 12.0 | 87 |
| Ratio | 0.85 | 0.89 | 0.48 | 1.00 | 0.66 | 0.93 | 0.94 |
| Of the time before step 23 | 0.72 | 0.78 | 0.38 | 0.60 | 0.45 | 0.82 | 0.76 |
| The kernel said | 0.85 | | 0.35 | 0.67 | 0.43 | | |

| Pi 400, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 78 | 109 | 10.5 | 100 | 27 | 64 | 450 |
| After | 80 | 96 | 4.1 | 102 | 22 | 64 | 405 |
| Ratio | 1.03 | 0.88 | 0.39 | 1.02 | 0.82 | 0.99 | 0.90 |
| Of the time before step 23 | 0.77 | 0.84 | 0.28 | 0.55 | 0.55 | 0.74 | 0.68 |
| The kernel said | 0.75 | | 0.34 | 0.56 | 0.57 | | |

Medians of three runs of each build in turn. `bubble` on the laptop
measured 9.8 ms for both builds that day, where it was 11.5 the day
before; its three runs went from 8.1 to 11.1.

- **`matrix` came to its kernel on both:** the inner loop is the
  kernel's 13 instructions. On the laptop the program runs in 0.38 of
  its time before step 23, where the kernel said 0.35, and on the Pi in
  0.28, where it said 0.34.
- **`mandel` did too:** 0.45 on the laptop where its kernel said 0.43,
  and 0.55 on the Pi for 0.57. `step` is 30 instructions on x86-64
  where the kernel has 31, and the kernel's 33 on ARM64.
- **`fib` has the same instructions as before at another address.** It
  is 3 ms faster on the laptop and 2 ms slower on the Pi, where each of
  the three runs after was slower than each before. That was not looked
  into.
- **The sieve gained 12% on the Pi and `fcp` 10%.**
- **Start-up measured 11.1 ms before and 10.6 after on the laptop,** and
  49.9 and 50.2 on the Pi. `core.fs` compiles to 79136 bytes of code on
  x86-64 where it was 82639, and to 73692 on ARM64 where it was 75632.
- **`?dup` still ends a block:** how many items it leaves is not known
  when compiling. (Until step 31.) `2>r`, `2r>` and `2r@` were not tried.
- **`dis` names fewer words again:** `>r`, `negate`, `invert`, `abs`,
  `2/`, `min` and `max` have no line of their own.

The second generator from step 23 got the new forms (several `>r` in a
row, a loop between `>r` and `r>`, bounds and shift counts that are
computed) and ran 247,000 definitions on the x86-64 build with the
optimizations on and off and on the build before; the half without
faults was loaded as a file as well as typed. No difference. On the Pi
103,000 ran the same ways on the ARM64 build: no difference.

### 25. Items Carried Round a Loop

After step 24 a profile of both machines put half of the sieve in its
inner loop, `do 0 i c! dup +loop`, and 84% of `matrix` in the loop of
`innerproduct`. Both bodies are one block, and each wrote its items to
the stack at the branch back and read them again at the head: eight
instructions a round for the sieve on x86-64 and thirteen for `matrix`,
four of those loads and stores of two addresses. Kernels written by hand
with the items left in registers ran in 0.76 of the time for the sieve
and 0.81 for `matrix` on the laptop, and 0.78 and 0.53 on the Pi.

x86-64 went in first and ARM64 the same day, built from the design that
the x86-64 step wrote down.

- **The body is compiled twice.** Which cells it reads and changes is
  not known before its end. So it is compiled as any other code first,
  and each item and primitive that comes into the block is noted. At
  `loop` or `+loop` the code pointer goes back to the head, a load is
  laid down for each cell the body reads or changes, and what was noted
  is compiled again with those items in registers from the start.
  Nothing is parsed twice and no code is moved.
- **At the branch back each item goes to the register it had at the
  head,** in an order in which nothing is written that is still to be
  read. Behind the loop comes one store for each cell that changed.
- **`+loop` takes a step that is an item from where it is.** The `dup`
  of `dup +loop` compiles nothing.
- **A load moves in front of the loop only if the item is known to be
  there** before anything a program can see: known before `do`, or
  needed by the body before its first load or store at an address. So
  the message and the stores before an underflow are the same. The
  loads are behind the test for equal bounds, so a loop with no round
  touches nothing.
- **Any other loop is compiled as before:** a call, a branch, `leave`,
  a local or `j` in the body, a stack that is deeper or less deep after
  a round, a cell more than six down, more than five cells to load.
- **If the second time runs out of registers,** what was noted is
  compiled a third time as plain code, the same bytes as the first.

Where ARM64 differs:

- **Two loads side by side in front of the loop are one `ldp`,** and two
  stores behind it one `stp`.
- **The step is an operand of `adds`:** a register, or a number of 12
  bits. Anything else is made in X10 first.
- **A circle of registers is broken through X12,** where x86-64 uses
  RDX.
- **Five cells to load is the limit there too,** though it has two
  registers more: a word wants three of them free.

The inner loop of the sieve is three instructions a round on both, where
it was eight on x86-64 and six on ARM64, and that of `matrix` the
kernel's eight:

    movb $0x0,(%rbx,%rbp,1)      strb wzr, [x27, x28]    \ 0 i c!
    add  %r14,%rbx               adds x27, x27, x20      \ dup +loop
    jno  head                    b.vc head

| Laptop, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 20.2 | 9.5 | 0.69 | 10.3 | 3.1 | 11.9 | 87 |
| After | 19.7 | 8.3 | 0.49 | 10.5 | 3.6 | 11.4 | 89 |
| Ratio | 0.97 | 0.87 | 0.70 | 1.02 | 1.13 | 0.96 | 1.02 |
| The kernel said | | 0.76 | 0.81 | | | | |

| Pi 400, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 77 | 95 | 4.6 | 101 | 22 | 62 | 412 |
| After | 78 | 71 | 2.1 | 100 | 23 | 62 | 411 |
| Ratio | 1.01 | 0.75 | 0.45 | 0.98 | 1.03 | 1.00 | 1.00 |
| The kernel said | | 0.78 | 0.53 | | | | |

Medians of three runs of each build in turn.

- **The sieve and `matrix` are the two that changed,** on both machines.
  On the laptop `matrix` gained more than its kernel said and the sieve
  less; its three runs of `matrix` went from 0.65 to 0.69 before and
  from 0.48 to 0.64 after. On the Pi both gained a little more than
  their kernels said, and no run after overlapped one before.
- **The Pi gained more, as the kernels said it would.** A store to the
  stack and the load of it back cost more there (step 13).
- **`mandel` has the same instructions at the same addresses in both
  builds.** Run 200 times in one process it took 3.5 ms a run in each,
  and one process of six took 3.8. The 3.1 and 3.6 of the table are
  that spread between processes.
- **`core.fs` compiles to 79156 bytes of code on x86-64 and 73708 on
  ARM64, as before:** one of its 30 loops is compiled this way. The
  compiler itself is 2088 bytes longer on x86-64 and 2240 on ARM64.
- **A caught Ctrl-C finds other items under its -28:** those from
  before the loop, where it found those of some round.
- **`begin` loops carry nothing.**

The generator got two new kinds, loops whose body is one block and the
same with too few items or a bad address. The worker ran 1.4 million
definitions on x86-64 with the optimizations on and off, and the
conductor 840,000 more with other seeds, 600,000 of them the two new
kinds. On ARM64 300,000 ran under qemu and 360,000 more on the Pi. No
difference. On x86-64 four guards in the new code were caught by no test
when broken on purpose. The ARM64 step wrote tests for two of them, and
argues that no program can reach the other two (`docs/TODO.md`).

### 26. A Hashed Dictionary

This one is about loading, not running. A profile on 2026-12-26 put 90%
of start-up in `forth_find` on both machines: `core.fs` is 788 words on
top of some 270 built in, and each name in its source was looked up by a
walk from the newest word down. The name filter of 2026-12-14 would
have taken out only the lookups that find nothing.

- **256 chains.** A word is in one of them by a hash of its name: the
  length, then times 33 plus the character for each character, with bit
  5 set so that the case of a letter does not count. A lookup walks one
  chain, newest first, and compares as before.
- **The link of the chain is in front of the header,** 8 bytes more a
  word. Every offset from a header's address stays, so `core.fs` and
  the tools read headers as they did.
- **The list stays.** `words`, `marker` and whatever goes through all
  words walk it from the newest word. Each rollback takes out of the
  chains what it takes off the list: headers are built at rising
  addresses and a chain has its newest first, so a chain is cut from
  its start down to the first header below the mark.
- **A chain holds 4 headers on average after start-up and 10 at most,**
  and 8 and 15 with all 16 libraries loaded.
- **One word of `core.fs` changed:** a walk of the list in Forth that
  looked a header up by name now asks the chains.

Wall time, the mean of 10 runs, three sets of each build in turn, and
after it the share of user-mode cycles in the lookup:

| | Laptop before | after | Pi 400 before | after |
|---|---|---|---|---|
| start, then `bye` | 11.6 ms | 2.2 ms | 52 ms | 7.1 ms |
| start and all 16 libraries | 55 ms | 4.4 ms | 290 ms | 28 ms |
| start and the two font files | 27.7 ms | 2.6 ms | 140 ms | 9.0 ms |
| in the lookup, at start | 92% | about 29% | 91% | about 15% |

The suite's start-up row, which is user CPU time, went from 10.2 ms to
1.7 on the laptop and from 52 to 6.3 on the Pi.

| Laptop, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 19.1 | 9.1 | 0.53 | 11.2 | 3.3 | 11.7 | 89 |
| After | 20.6 | 9.2 | 0.49 | 13.3 | 3.8 | 12.2 | 88 |

| Pi 400, ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Before | 78 | 71 | 2.6 | 104 | 22 | 61 | 410 |
| After | 77 | 71 | 2.0 | 100 | 23 | 61 | 406 |

Medians of three runs of each build in turn.

- **The programs compile to the same instructions,** 112 bytes lower on
  x86-64 and 92 on ARM64, which is what the one changed word of
  `core.fs` lost. The scoreboard has no row for this step.
- **`bubble` on the laptop is the address again.** Run 60 times in one
  process it took 0.66 s before and 0.77 after. With one empty word
  defined in front of the program, which moves it 16 bytes up, it took
  0.66 after as well.
- **The Pi's rows did not move.**
- **Headers take 45,328 bytes after start-up, were 39,024.** The
  compiler is 160 bytes longer on x86-64 and 208 on ARM64, and the
  built-in headers 2192 bytes.
- **`find` in a worker thread works.** It hung on x86-64 and faulted on
  ARM64: a worker has no register that holds the newest word, and the
  chains are not reached through one.
- **ARM64 needed one more thing.** `>r` there writes 8 of its 16 bytes.
  A word that leaves an item on the return stack returns to what the
  other 8 held, and the tests expect that to be reported as a fault.
  It was one only by what the old `find`, with its four saved pairs,
  had left on the stack. The new one stores zeros there on purpose;
  `>r` storing a zero itself is on the list.

The worker wrote 29 tests and broke the lookup ten ways to see them
fail, and compared the new lookup with the old walks, kept beside it in
a scratch build, for every name in the dictionary as stored and in
upper case and for 5000 random names: no difference on either
architecture. The conductor ran a script of 129 lines of definitions,
markers, given-up definitions and lookups through the build before and
the build after on both machines, with the optimizations on and off:
the same output but for one address. With the cut of the chains taken
out, that script's output differs from its first lines on.

### 27. Locals in a Block

The steps before this one left locals where they were in August: each
reference fetched the pointer to the locals from thread-local storage,
pushed the top of the stack through memory and loaded the local, and
the frame was built and released by code of its own. The pair from
`tutorial Locals`, timed on the laptop on 2026-12-26, took 3.2 ns a
call with locals and 1.3 juggled. In August, when every stack word was
a call, the word with locals was the faster of the two.
No program in the suite uses a local, so nothing had shown it.

Kernels came first (`scratch/locals/RESULTS.md` on the branch
`scratch/locals-kernels`), three words written four ways. As ratios to
that day's code, laptop and Pi:

| | no call in the word | a local written in a loop | two calls |
|---|---|---|---|
| The pointer loaded once in a block | 0.74, 0.51 | 1.42 or 0.28, 0.56 or 0.68 | 0.81, 0.82 |
| Locals in registers, no frame | 0.54, 0.23 | 0.30, 0.30 | |
| The frame on the return stack | 0.54, 0.34 | 0.28, 0.68 | 0.69, 0.55 |

The work was split in three: a local as an item inside a block, locals
carried round a counted loop, and no frame for a word with no call or
branch. This section is the first. x86-64 went in first and ARM64 the
same day, built from the design that the x86-64 step wrote down.

- **A reference is a load that waits,** as a fetch from a variable
  is: one `mov` into a register when the item is used, or in front of
  the next `to`, so that a reference sees the value of its own moment.
- **The pointer has a register of its own from the first use on,** and
  no item gets that register meanwhile. It is good as long as the known
  count of items is: a call, a label and an immediate word end both.
- **`to` stores at once,** from the register, cell or number its value
  is in. The frame in memory is always up to date, and nothing about a
  local is pending at a call, a branch or a fault.
- **`{:` stores its arguments from where they are,** and the release
  at `;` is two instructions with the pointer still in its register
  and one, an add to the cell in thread-local storage, without.

`: f-locals {: a b c :} a b + b c + * ;` is 20 instructions, was 35:

    mov  0x10(%r15),%rax         \ the probe: three items are there
    mov  %fs:lp,%rsi             \ the pointer, once
    sub  $0x18,%rsi
    mov  %rsi,%fs:lp
    mov  %r14,0x10(%rsi)         \ c
    mov  (%r15),%rcx
    mov  %rcx,0x8(%rsi)          \ b
    mov  0x8(%r15),%rcx
    mov  %rcx,(%rsi)             \ a
    mov  (%rsi),%r14             \ a
    mov  0x8(%rsi),%rdi          \ b
    add  %rdi,%r14               \ +
    mov  0x8(%rsi),%rdi          \ b
    mov  0x10(%rsi),%r8          \ c
    add  %r8,%rdi                \ +
    imul %rdi,%r14               \ *
    add  $0x10,%r15
    add  $0x18,%rsi
    mov  %rsi,%fs:lp
    ret

| Laptop, a call | f-juggle | f-locals | sumsq, 100 rounds | twice |
|---|---|---|---|---|
| Before | 1.5 ns | 3.2 ns | 90 ns | 4.3 ns |
| After | 1.5 ns | 2.0 ns | 47 ns | 3.7 ns |
| Ratio | | 0.62 | 0.52 | 0.86 |
| The kernel said | | 0.74 | | 0.81 |

Each word called 100 million times from a loop, `sumsq` 3 million, on
one core, three runs of each build in turn; the middle one.

- **The slow kernel was one instruction form.** The 1.42 came from the
  add taking the local as an operand in memory right in front of the
  store to the same cell: 127 ns in a kernel rebuilt for it, against 45
  with the load as an instruction of its own. So a reference is never
  folded into another instruction, and a test holds that.
- **`f-locals` did better than its kernel said,** and `twice` a little
  worse.
- **The programs of the suite did not move:** none has a local, and
  `core.fs` compiles to the same 79044 bytes. Sixteen words of `pkg.fs`
  have locals, and each is shorter.

Where ARM64 differs:

- **Finding the pointer is two instructions, was four.** The offset of
  its cell from `tpidr_el0` fits in the load, so the address of the
  cell is never made: `mrs x9, tpidr_el0` and `ldr x1, [x9, #56]`.
- **A reference is loaded at once,** not when it is used.
- **Two stores to locals side by side are one `stp`,** and `{:` takes
  two arguments from the stack with one `ldp`.
- **The release finds `tpidr_el0` again** for its store: three
  instructions with the pointer in its register, four without.

`f-locals` there is 21 instructions, was 52, and a round of the loop of
`sumsq` nine, was 20:

    nop
    ldr  xzr, [x19, #16]         \ the probe
    mrs  x9, tpidr_el0
    ldr  x1, [x9, #56]           \ the pointer, once
    sub  x1, x1, #0x18
    str  x1, [x9, #56]
    str  x20, [x1, #16]          \ c
    ldp  x12, x9, [x19], #16
    stp  x9, x12, [x1]           \ a and b
    ldr  x20, [x1]               \ a
    ldr  x2, [x1, #8]            \ b
    add  x20, x20, x2            \ +
    ldr  x2, [x1, #8]            \ b
    ldr  x3, [x1, #16]           \ c
    add  x2, x2, x3              \ +
    mul  x20, x20, x2            \ *
    mrs  x9, tpidr_el0
    add  x1, x1, #0x18
    str  x1, [x9, #56]
    nop
    ret

| Pi 400, a call | f-juggle | f-locals | sumsq, 100 rounds | twice |
|---|---|---|---|---|
| Before | 5.9 ns | 19.9 ns | 584 ns | 29.7 ns |
| After | 5.9 ns | 11.7 ns | 399 ns | 25.4 ns |
| Ratio | | 0.59 | 0.68 | 0.86 |
| The kernel said | | 0.51 | 0.56 | 0.82 |

Each word called 30 million times from a loop, `sumsq` one million,
three runs of each build in turn; the middle one.

- **The Pi gained a little less than its kernels said** on all three.
  The kernel of `sumsq` loaded the pointer with four instructions a
  round and still came to 0.56.
- **`core.fs` compiles to the same 73616 bytes on ARM64.**

The generator got two kinds, words with locals and the same with too
few items or a bad address. The worker ran 418,000 of them and broke
the new code 21 ways: 15 were caught by the new tests, one only by the
random cases, and five by nothing (`docs/TODO.md`). The conductor ran
580,000 cases with other seeds on x86-64 and 120,000 on the Pi, and a
script of 31 words with locals through the builds before and after on
both machines, with the optimizations on and off. No difference. For
ARM64 the worker ran 240,000 cases under qemu and broke the code 34
ways, 28 caught and six not; the conductor ran 320,000 more on the Pi
and the same script again.

### 28. Locals Round a Loop

Step 27 left a loop with a local in its body out of step 25: the
pointer was fetched every round, and each reference and each `to` was a
load or a store. On x86-64 a round of

    : sumsq 0 {: n acc :} n 0 do i i * acc + to acc loop acc ;

was seven instructions. Now the body of such a loop is compiled twice,
as step 25 does it, and the second time each local is an item with a
register of its own:

    mov  %fs:lp,%rax
    mov  0x8(%rax),%rsi          \ acc, once
    lea  (%rbx,%rbp,1),%rdi      \ i            <- the round
    imul %rdi,%rdi               \ *
    add  %rdi,%rsi               \ acc + to acc
    add  $0x1,%rbx
    jno  round
    mov  %fs:lp,%rax
    mov  %rsi,0x8(%rax)          \ acc, once

- **A reference is a copy of the item** and `to` puts the newest item
  in its place. The last reference before a `to` hands its register
  over, so `acc + to acc` is one `add`.
- **A local that is written before it is read is not loaded,** and one
  that is only read is not stored.
- **The six registers go to the stack items first,** then to the locals,
  the most used first. If the body runs out, the least used local goes
  back to the frame and the body is compiled again; the pointer then
  has a register for the whole loop.
- **The frame is behind while the loop runs.** A fault or a Ctrl-C
  there releases it, so nothing that is still running reads it. A
  program that looks under the locals pointer afterwards finds the
  locals of before the loop.

| Laptop, user seconds | Before | After | Ratio |
|---|---|---|---|
| `sumsq`, 1000 rounds, a million calls | 0.40 | 0.26 | 0.65 |
| `sumsq`, 100 rounds, 3 million calls | 0.14 | 0.14 | 0.97 |
| the same, one empty word defined in front | 0.14 | 0.086 | 0.60 |
| two | 0.13 | 0.086 | 0.66 |
| three | 0.14 | 0.14 | 0.97 |
| `f-locals`, 100 million calls | 0.20 | 0.20 | |

Three runs of each build in turn, on one core; the middle one.

- **The kernel said 0.30** of the time before step 27, and step 27 had
  reached 0.52. From there 0.30 would be 0.58: two of the four
  positions get it and two get nothing.
- **Where the code lies decides it at 100 rounds.** The worker saw the
  same two speeds in a loop that keeps its sum on the stack and has no
  local. At 1000 rounds both positions that were tried gain alike.
  This is the third time the laptop has shown it, after `bubble` and
  `fib`.
- **The instructions went from 25.1 to 16.2 billion** in ten times the
  calls at the slow position, the worker found, and the cycles stayed
  at 6.9 billion.
- **The engine grew by 1320 bytes.** `core.fs` compiles to the same
  79044.

The generator got two more kinds, loops with locals in the body and the
same with faults. The worker ran 510,000 cases and broke the new code
60 ways: 55 were caught and five were not (`docs/TODO.md`). The
conductor ran 580,000 cases with other seeds, and 34 words of its own
and three with faults through the builds before and after, with the
optimizations on and off. No difference.

ARM64 followed a day later, by the same scheme. A round there is five
instructions too, was nine:

    mrs  x9, tpidr_el0
    ldr  x10, [x9, #56]
    ldr  x1, [x10, #8]           \ acc, once
    add  x2, x27, x28            \ i            <- the round
    mul  x2, x2, x2              \ *
    add  x1, x2, x1              \ acc + to acc
    adds x27, x27, #0x1
    b.vc round
    mrs  x9, tpidr_el0
    ldr  x10, [x9, #56]
    str  x1, [x10, #8]           \ acc, once

- **A result goes straight to the register of the local** that the
  next `to` is for, since an instruction there names its target. x86-64
  chooses which operand stays.
- **Two locals side by side are loaded by one `ldp`** in front and
  stored by one `stp` behind.

| Pi 400, user seconds | Before | After | Ratio |
|---|---|---|---|
| `sumsq`, 1000 rounds, 100,000 calls | 0.38 | 0.17 | 0.45 |
| `sumsq`, 100 rounds, a million calls | 0.36 | 0.19 | 0.53 |
| the same, one empty word defined in front | 0.39 | 0.19 | 0.49 |
| two | 0.39 | 0.19 | 0.49 |
| three | 0.35 | 0.19 | 0.56 |
| `f-locals`, 30 million calls | 0.35 | 0.35 | |

Three runs of each build in turn; the middle one. The runs before
spread from 0.31 to 0.41, those after from 0.19 to 0.20.

- **The Pi gains at every position.** A call with 100 rounds takes
  193 ns; it took 584 before step 27, which makes 0.33, and the kernel
  said 0.30.
- **The engine grew by 1400 bytes** on ARM64. `core.fs` compiles to the
  same 73616.

The worker broke the ARM64 code 101 ways: 92 were caught, one guard
proved needless and was removed, and eight are kept with no test that
needs them (`docs/TODO.md`). It ran 132,000 cases under qemu; the
conductor ran 345,000 more on the Pi and the same words as on x86-64.
No difference.

### 29. Locals Without a Frame

After steps 27 and 28 a word with locals still built a frame: fetch
the pointer, move it, store it, store each argument, and undo that at
the end. `f-locals` was 20 instructions on x86-64 and the same word
with `over` and `>r` was 8.

Inside one block the compiler knows where every item is, so the
arguments of `{:` can stay where they came in. What stops that is a
call or a branch: no word says what it does to the stack, so behind
one the compiler cannot find a local by its depth, and the frame is
how it finds it without knowing. So a definition that is one block
from `{:` to `;` gets no frame:

    : f-locals {: a b c :} a b + b c + * ;
    mov  0x10(%r15),%rax         \ probe: are there three?
    mov  0x8(%r15),%rsi          \ a b +
    add  (%r15),%rsi
    add  (%r15),%r14             \ b c +
    imul %rsi,%r14               \ *
    add  $0x10,%r15              \ two items fewer
    ret

- **It is known only at `;`.** The definition is compiled with its
  frame and what comes after `{:` is noted, as the body of a loop is in
  step 25. At `;`, if it all stayed one block, the compiler goes back
  to `{:` and compiles the notes again with each local as an item.
- **A local that is not read again has no register.** Its last
  reference takes the item itself, and an argument nothing reads is
  dropped.
- **If the registers run out** it goes back once more and lays down
  the frame as it was. That happened in 0.6% of the worker's random
  cases.
- **A call, a branch, a loop, `+to`, `[ ]` or a copied primitive such
  as `/`** after `{:` keeps the frame, and the code is the same as
  before, byte for byte.

| Laptop, user seconds, 100 million calls | Before | After |
|---|---|---|
| `f-locals` | 0.20 | 0.16 |
| `f-juggle` | 0.16 | 0.16 |
| `twice`, which has two calls | 0.38 | 0.38 |
| `sumsq`, 100 rounds, 3 million calls | 0.135 | 0.136 |

Three runs of each build in turn, on one core; they spread by 0.003.

- **A local now costs what the stack costs** in a word of this kind:
  1.6 ns a call both ways.
- **After a fault** in such a word the memory under the locals pointer
  does not hold its locals. Nothing else differs.
- **The engine grew by 576 bytes.**

The worker broke the code 44 ways and its tests caught 42; the two
left are guards older than this step (`docs/TODO.md`). It ran 400,000
random cases and compared the code of 100,000 definitions that keep
their frame with the build before: no difference. The conductor ran
440,000 more cases on other seeds, 35 words and 10 faults of its own
on both builds with optimizations on and off, and the gates on the
laptop and the Pi. No difference.

**ARM64** does the same:

    nop                          \ no return address to save
    ldr  xzr, [x19, #16]         \ probe: are there three?
    ldp  x1, x2, [x19], #16      \ b and a, and two items fewer
    add  x2, x2, x1              \ a b +
    add  x20, x1, x20            \ b c +
    mul  x20, x2, x20            \ *
    nop
    ret

That is 8 instructions where there were 21, and `f-juggle` is 10: its
`>r` makes it save the return address, and it probes twice.

- **Two instructions in front of `{:` are kept too** and put back when
  the compiler returns there. On ARM64 what is laid down later can
  change them: the last result is taken back when items are written
  out, and a load from the stack can become an `ldp` or be made to
  move X19.
- **A value for `to` goes to the register any result gets,** X20 if it
  is free. In a loop it goes to the register of the local.

| Pi 400, user seconds, 30 million calls | Before | After |
|---|---|---|
| `f-locals` | 0.35 | 0.16 |
| `f-juggle` | 0.18 | 0.18 |
| `twice`, which has two calls | 0.76 | 0.77 |
| `sumsq`, 100 rounds, a million calls | 0.19 | 0.19 |

Three runs of each build in turn; the middle one.

- **On the Pi the word with locals is the faster one now:** 5.2 ns a
  call against 6.0. It was 19.9 before step 27.
- **The engine grew by 688 bytes** on ARM64. `core.fs` compiles to the
  same code on both: it has no word with locals.

The worker broke the ARM64 code 35 ways and its tests caught 32
(`docs/TODO.md` has the three). It ran 160,000 random cases under qemu
and compared 14,000 definitions with the build before: those that keep
a frame have the same instructions. The conductor ran 320,000 more
cases on the Pi, its words and faults of all three steps on both
builds there, and the gates on the laptop and the Pi. No difference.

### 30. The Frame of Locals on the Return Stack

A word with a call, a branch or a loop after `{:` still needs a frame.
Until now it was on a stack of its own, the locals stack, and its
address was in thread-local memory: one instruction to fetch it on
x86-64 and two on ARM64, at every place where a call or a branch had
come between, and a load and a store of it to make the frame and to
release it. The return stack is in a register already. This step puts
the frame there, on x86-64 first.

This is `: twice {: a b c :} a b c f-juggle  c b a f-juggle  + ;`,
the start and the end of it:

    mov  0x10(%r15),%rax         \ probe: are there three?
    sub  $0x18,%rsp              \ room for three
    mov  %r14,0x10(%rsp)         \ c
    ...
    call f-juggle
    mov  0x10(%rsp),%rsi         \ c, with no pointer to fetch
    ...
    add  $0x18,%rsp              \ the frame goes
    ret

It is 26 instructions where it was 29, and none of them is a `%fs:`
access, where four were.

- **The compiler has to know what is on top of the frame.** A `>r`
  pushes a cell and a `do` pushes two, and the locals are then that
  much further from RSP. So the compiler counts what the code it has
  laid down has pushed, and adds it when it lays down a reference.
  Inside two loops with one `>r`, local 0 is at `0x28(%rsp)`.
- **Every path to a place has to agree on that count.** A branch
  forward keeps the count in the four bytes of its own offset until
  it is patched, and a `begin` or a `do` keeps it in its tag on the
  compile-time stack. Where they land the two are compared.
- **A word with locals that the compiler cannot count is refused:**
  `if >r then`; `{:` while a `>r` is held; an `r>` that would take
  what the word did not put there; `;` with something left. These are
  the cases the standard does not allow either. Words without locals
  are not checked.
- **A path that ends in `exit` does not count,** so
  `>r ... if r> drop exit then ... r>` is accepted.
- **Nothing has to release frames any more** when `throw`, a fault or
  `quit` resets the return stack.
- **It is the same with optimizations off.** A reference is then
  three instructions, a push of the top and one load from RSP, where
  it was four.

| Laptop, user seconds, 100 million calls | Before | After |
|---|---|---|
| `twice`, which has two calls | 0.40 | 0.32 |
| `f-locals` with a `[ ]`, which gives it a frame | 0.30 | 0.17 |
| `f-locals`, which has none | 0.17 | 0.17 |
| `sumsq`, 100 rounds, 3 million calls | 0.14 | 0.09 |

Three runs of each build in turn; the middle one.

- **`twice` is at 0.80 of its time before,** which had been 0.81 of
  its time before step 27: 0.65 together. The kernel written then
  for a frame on the return stack had said 0.69.
- **The loop of `sumsq` is the same five instructions.** Its code is
  46 bytes shorter and the loop sits at another address; step 28 had
  two times for that loop, by where it sits.
- **The eight programs of the suite have no locals** and their times
  are within the spread of two runs of each build.
- **Recursion with locals goes as deep as the return stack:** 100,000
  calls deep in a test, where 2048 cells of locals were the limit.
- **The engine grew by 272 bytes** on x86-64: the count and its
  checks came, and the code for the pointer went.

The worker broke the code 62 ways and its tests caught 60
(`docs/TODO.md` has the two). It ran 180,000 random cases, which now
hold items with `>r` around references and nest loops, and compared
12,000 words without locals and 571 without a frame with the build
before: the same instructions. The conductor ran 300,000 more cases on
its own seeds, half of the 240,000 with locals with optimizations off,
words and refusals of its own on both builds, and the gates on the
laptop and the Pi. No difference, but for what is refused now.

A review at the end of that session found that the count could come
round: it has 16 bits, and a definition that pushed 65536 cells was
taken to have pushed none. No program does that, but the count is the
one thing the frame is found by. It now stays within 28672 either
way. A word with locals that goes past that is refused, and one
without has lost its count, which `{:` refuses. Five tests that fail
on the build before go with it.

**ARM64** does the same. This is `twice` there, the start and the end:

    stp  x29, x30, [sp, #-16]!   \ it has calls: save the return address
    ldr  xzr, [x19, #16]         \ probe: are there three?
    sub  sp, sp, #0x20           \ room for three, in steps of 16 bytes
    str  x20, [sp, #16]          \ c
    ldp  x12, x9, [x19]          \ b and a
    stp  x9, x12, [sp]
    ...
    bl   f-juggle
    ldr  x1, [sp, #16]           \ c, with no pointer to fetch
    ...
    add  sp, sp, #0x20           \ the frame goes
    ldp  x29, x30, [sp], #16
    ret

It is 23 instructions where it was 31.

- **The pointer cost more there:** two instructions to fetch it, where
  x86-64 needed one, and four to make or release a frame.
- **Everything on the return stack takes 16 bytes** on ARM64: an item
  of `>r`, the pair of a loop, and a frame in steps of that. The count
  is in those slots.
- **A branch has no room for the note in its offset,** which may have
  19 bits. Until it is patched the whole instruction is the note,
  with a few bits that say which branch it is to become.
- **A load of a local that is taken back** when items are written
  out, and laid down again behind the pushes of what `>r` took, is
  corrected for those pushes.

| Pi 400, user seconds, 30 million calls | Before | After |
|---|---|---|
| `twice`, which has two calls | 0.77 | 0.55 |
| `f-locals` with a `[ ]`, which gives it a frame | 0.42 | 0.27 |
| `f-locals`, which has none | 0.16 | 0.15 |
| `sumsq`, 100 rounds, a million calls | 0.19 | 0.18 |

Three runs of each build in turn; the middle one.

- **`twice` is at 0.72 of its time before** on the Pi, which had been
  0.82 of its time before step 27: 0.59 together, where the kernel
  had said 0.55.
- **A frame now costs about 4 ns a call on the Pi,** 9.0 against 5.1
  for `f-locals` with and without one. It was 9 ns before this step.
- **The programs of the suite are within their spread** there too.
- **The engine grew by 1048 bytes** on ARM64.

The worker broke the ARM64 code 104 ways and its tests caught 99
(`docs/TODO.md` has the five). It ran 126,000 random cases under qemu
and compared 42,000 definitions with the build before: those with no
frame in both have the same instructions, and 44 have none now that
had one, since the pointer no longer takes a register. The conductor
ran 220,000 more cases on the Pi, its words, refusals and faults on
both builds there, and the gates on the laptop and the Pi. No
difference, but for what is refused now.

**The locals stack itself went last,** in a merge of its own that
changed no compiled code: the stack and its guard pages, the pointer
in thread-local memory, its slot in the frame of `catch`, its reset in
eight places that leave a word other than by a return, and the seven
words that built a frame by hand.

- **The eight places were the cost of a second stack.** Each had to
  put the pointer back, and a missed one leaked frames in silence.
  Now each resets the return stack, which it did already, and the
  frames go with it.
- **The same instructions:** the worker compared 14,037 generated
  definitions, the core and nine libraries with the build before, with
  optimizations on and off. On ARM64 7 of 1,244,478 instructions
  differ, each the address of an engine routine that moved.
- **The engine is about 760 bytes smaller** on each architecture, and
  a worker thread takes 106,552 bytes where it took 127,040.
- **Times are the same** on the Pi for the four words of the table
  above and for the programs of the suite, within their spread.

The worker broke the code 34 ways (wrong cell counts in `catch`,
`throw` and the interpreter's exits, a stack pointer not reset at each
of the eight places, wrong offsets in a worker's block) and its tests,
two of them added for breaks that got through at first, catch all 34.
The conductor ran its own words, refusals and faults on both builds on
both machines, 220,000 random cases on each machine, and the gates on
the laptop and the Pi.

### 31. A Small Batch: `?dup`, Known Bounds, and Three on ARM64

Five things seen in `dis` and in the profiles, none of them a step by
itself.

**`?dup` in front of a test.** `?dup` leaves one item or two, so the
compiler could not keep count past it: it was a call, and it ended a
block. In front of `if`, `while` or `until` the two cases part at the
branch, and each has a count that is known. So `?dup` waits as a
comparison does, and the branch tests the item itself. This is
`: a ?dup if 1+ then ;`:

    x86-64, before                       after
    call ?dup                            mov  (%r15),%rax      \ probe
    test %r14,%r14                       test %r14,%r14
    mov  (%r15),%r14                     jne  1f
    lea  0x8(%r15),%r15                  mov  (%r15),%r14      \ it is 0: gone
    je   1f                              add  $0x8,%r15
    mov  (%r15),%rax                     jmp  2f
    add  $0x1,%r14                    1: add  $0x1,%r14
 1: ret                               2: ret

On ARM64 the word had a frame for the call and is `cbnz`, a load and a
`b` now. `?dup 0= if` is the test with the other sense, and its drop
waits for the next word. Anywhere else `?dup` is a copy of the
primitive in place.

| 300M rounds, user s | laptop before | after | Pi before | after |
|---|---|---|---|---|
| `i 1 and ?dup if v ! then` | 0.41 | 0.13 | 1.93 | 1.09 |
| `i 1 and ?dup 0= if 7 then v !` | 0.35 | 0.13 | 1.92 | 0.97 |
| `i 1+ ?dup v ! v !` | 0.32 | 0.25 | 1.17 | 1.01 |

**A loop with two known bounds.** `10 0 do` compared its bounds and
branched past the loop if they were equal, though both are numbers.
Now the two registers are loaded with their values: `mov` and `mov` on
x86-64, where there were eight instructions, and three on ARM64 where
there were five. Equal bounds put a jump past the loop. An address is
known too, so `arr 80 + arr do` is such a loop. No time could be
measured: it is on the way in, and not in a pass.

**An address made once for a loop, on ARM64.** An address takes an
`adrp` and an `add` there, and they were in every pass. A carried loop
(step 25) is compiled twice already; now the first time notes the
addresses in its body, and the second puts up to five of them in
registers in front. A pass of `: sum 0 10 0 do arr i cells + @ + loop ;`
is five instructions, where it was seven:

    adrp x8, arr's page                  \ once
    add  x8, x8, #0xad8
 1: add  x11, x27, x28                   \ i
    ldr  x1, [x8, x11, lsl #3]
    add  x20, x20, x1
    adds x27, x27, #0x1
    b.vc 1b

The sum of a thousand cells, 200,000 times, is 0.23 s on the Pi where
it was 0.30. A loop with one variable in it, `1000 0 do i v +! loop`,
saves an instruction a pass and measured the same. x86-64 has the
address in the instruction that uses it.

**No saved return address for `>r` and `r>`, on ARM64.** Step 8 left
the pair out of a word that calls nothing, but any word with `>r` in
it counted as one that might reach a return address. The compiler
counts what a word has on the return stack since step 30. A word that
takes only what it put there, leaves nothing at any way out and calls
nothing has `nop` for its `stp` and `ldp` now, as `: mix >r 1+ r> + ;`.
It measured the same.

**`>r` writes a zero beside its item, on ARM64.** An item takes 16
bytes there and `>r` wrote 8. A word that left one, `: t 5 >r ;`,
returned to whatever the other 8 held; `find` stored zeros on the
stack so that a word run from the prompt found one there. Now `>r` is
`stp x20, xzr`, such a word faults at address 0 wherever it is called
from, and `find` stores nothing. Where a word puts back what it took,
`r> >r` on its own return address or on what `do` saved, the push is
still the `str`: the compiler's count says where that is.

- **The programs of the suite** are within their spread on both
  machines, or a little faster: `fcp`, which has `?dup` in its hot
  words, 90 ms to 82 on the laptop and 411 to 399 on the Pi, the
  second inside its spread.
- **The engine grew** by 600 bytes on x86-64 and 1688 on ARM64.
- **One kernel is slower on the laptop:** `3 mix drop` in a loop,
  0.104 s to 0.125, with the same instructions three bytes further
  on. See [Where Code Sits](#where-code-sits).

The worker's tests for each item fail on the build before. It ran
random cases on both architectures, compared 35,000 definitions with
the build before and sorted every difference into one of the five,
and broke the code on purpose: five breaks get past the tests
(`docs/TODO.md` has them). The conductor read the diff, ran its own
words and the return-stack idioms on both builds, and 51,000 random
definitions with `?dup`, known bounds, variables and arrays in loops
on the laptop and the Pi: the same on the build before, on this one,
and on this one with the optimizations off. The gates passed on both
machines.

## Still Open

- **A division by a known number is a divide.** A multiply and a shift
  give the same quotient for a divisor that is known when the word is
  compiled. On the Pi, Gforth is ahead on `i 7 /` (below).
- **`2>r`, `2r>` and `2r@` end a block.**
- **`i` in front of a called word, `i 3 *` and `i 3 mod`** still push
  it. `j` does not wait.
- **A short word with `[char]`, a string or a local in it is still
  called,** and so is a child of a defining word with two `does>`.
- **Start-up on the Pi is 2 ms slower after step 18.**
- **Three probes in a byte loop helped the Pi** (step 14). A loop of that
  shape in a program may be a few percent slower there without them.
- **`cd16sim` is 3% slower on the Pi after step 7.** Not explained.
- **Still called, and short:** `base`, `>in` and `state`.
  `and if` still makes a flag and tests it.

## Against Gforth

gforth-fast on the laptop, in ms, on the same programs. The rows were
measured on different days from 2026-12-21 on, and Gforth's runs spread
by 2 to 8 ms. The two rows of 2026-12-28 are the ones to compare: three
runs of each system in turn, the middle one.

| | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| BasicForth v0.24.0 | 104 | 158 | 27.7 | 531 | 82 | 618 | 1767 |
| BasicForth v0.25.0 | 21.6 | 40 | 3.3 | 37 | 11.4 | 84 | 193 |
| BasicForth after step 13 | 21.0 | 37 | 2.7 | 32 | 11.6 | 80 | 157 |
| BasicForth after step 14 | 18.6 | 36 | 2.3 | 29 | 10.8 | 72 | 150 |
| BasicForth after step 15 | 18.7 | 27 | 2.1 | 30 | 10.7 | 45 | 154 |
| BasicForth after step 16 | 17.8 | 25 | 2.1 | 29 | 10.6 | 38 | 124 |
| BasicForth after step 18 | 20.4 | 26 | 2.0 | 30 | 8.8 | 29 | 123 |
| BasicForth after step 19 | 20.8 | 25 | 2.1 | 31 | 8.5 | 14.6 | 121 |
| BasicForth after step 20 | 20.8 | 23 | 1.9 | 27 | 8.7 | 15.2 | 121 |
| BasicForth after step 21 | 24.1 | 12.4 | 1.7 | 18 | 8.6 | 15.2 | 115 |
| BasicForth after step 23 | 20.8 | 10.7 | 1.3 | 11.5 | 5.8 | 12.6 | 92 |
| BasicForth after step 24 | 17.0 | 10.0 | 0.66 | 9.8 | 3.7 | 12.0 | 87 |
| **BasicForth after step 31, 2026-12-28** | 16.8 | 8.0 | 0.51 | 13.4 | 3.8 | 12.4 | 85 |
| **gforth-fast 1.0.2, 2026-12-28** | 28.6 | 21 | 1.4 | 22 | 22 | 52 | 138 |
| gforth-fast 0.7.3 (2014) | 101 | 78 | 15.7 | 127 | 104 | 296 | 1216 |
| gforth-fast 1.0.2 (2026), 2026-12-23 | 29.4 | 20 | 1.5 | 23 | 24.2 | 55 | 142 |

- v0.24.0 was behind 0.7.3 on six of the seven. v0.25.0 is ahead of it on
  all seven.
- Against 1.0.2, v0.25.0 is ahead on `fib` and `mandel` and behind on the
  other five, by 1.4 to 2.2 times.
- After step 13 it is still ahead on those two and behind on the other
  five, by 1.1 to 1.9 times.
- After step 14 the five are behind by 1.1 to 1.8 times; `fcp` is 6%
  behind.
- After step 15 `cd16sim` is ahead as well, 45 ms to 55. The sieve,
  `matrix`, `bubble` and `fcp` are behind by 1.1 to 1.4 times.
- After step 16 `fcp` is ahead too, 124 ms to 142. The sieve, `matrix`
  and `bubble` are behind by 1.25 to 1.4 times.
- After step 18 `cd16sim` is at 29 ms to Gforth's 55 and `mandel` at 8.8
  to 24.2. The three behind are as they were.
- After step 19 `cd16sim` is at 14.6 ms to Gforth's 55.
- After step 20 the sieve is at 23 ms to Gforth's 20, and `bubble` at 27
  to 23.
- After step 21 the sieve is ahead, 12.4 ms to 20, and so is `bubble`,
  18 to 23. `matrix` is the one behind, 1.7 ms to 1.5.
- After step 23 `matrix` is at 1.3 ms to Gforth's 1.5, and all seven
  are ahead: by 1.1 times on `matrix`, 1.4 on `fib`, 1.5 on `fcp`, about
  2 on the sieve and `bubble`, and about 4 on `mandel` and `cd16sim`.
- After step 24 `matrix` is at 0.66 ms to Gforth's 1.5, ahead by 2.3
  times. The seven are ahead by 1.6 times (`fcp`) to 6.5 (`mandel`).
- After step 31, measured the same day, the seven are ahead by 1.6 times
  on `bubble` and `fcp`, 1.7 on `fib`, 2.6 on the sieve, 2.8 on `matrix`,
  4.1 on `cd16sim` and 5.9 on `mandel`. Starting and leaving takes
  1.1 ms of CPU time to Gforth's 7.2.
- In Gforth 1.0.2 the loops `i 1+ 1+ 1+ 1+ drop`, `var @ drop` and
  `i dup drop drop` measure within 0.2 ns of the empty loop. It keeps
  stack items in registers.

On the Pi 400, in ms. Gforth 1.0.2 was built there from source, except
for the file that holds its fast engine: compiling that took more memory
than the Pi has, so it was compiled on the laptop with a cross-compiler
(GCC 11 where the Pi has GCC 14). Gforth's own tests passed on the
result. Its runs spread by 9 to 34 ms.

| | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| BasicForth v0.24.0 | 294 | 585 | 50.7 | 1030 | 178 | 1299 | 3824 |
| BasicForth v0.25.0 | 180 | 451 | 30.1 | 403 | 150 | 654 | 1762 |
| BasicForth after step 13 | 111 | 308 | 18.1 | 249 | 59 | 411 | 756 |
| BasicForth after steps 14 and 15 | 104 | 221 | 15.9 | 237 | 58 | 200 | 746 |
| BasicForth after step 16 | 103 | 222 | 14.8 | 238 | 55 | 167 | 648 |
| BasicForth after step 18 | 106 | 222 | 15.2 | 232 | 42 | 134 | 644 |
| BasicForth after step 19 | 102 | 220 | 15.5 | 235 | 42 | 84 | 639 |
| BasicForth after step 20 | 102 | 192 | 14.7 | 230 | 40 | 82 | 624 |
| BasicForth after step 21 | 104 | 113 | 14.5 | 185 | 40 | 86 | 594 |
| BasicForth after step 23 | 78 | 107 | 10.6 | 97 | 28 | 64 | 449 |
| BasicForth after step 24 | 80 | 96 | 4.1 | 102 | 22 | 64 | 405 |
| **BasicForth after step 31, 2026-12-28** | 77 | 71 | 2.3 | 101 | 22 | 62 | 396 |
| **gforth-fast 1.0.2, 2026-12-28** | 177 | 200 | 9.6 | 196 | 100 | 629 | 970 |
| gforth-fast 1.0.2, 2026-12-23 | 179 | 201 | 9.2 | 188 | 94 | 638 | 941 |

- v0.25.0 is level on `fib` and `cd16sim` and behind on the other five,
  by 1.6 to 3.3 times: further behind than on the laptop.
- `i 1+ 1+ 1+ 1+ drop` takes 13.3 ns in v0.25.0 there and 0.9 ns in
  Gforth.
- After step 13 BasicForth is ahead on `fib`, `mandel`, `cd16sim` and
  `fcp`, and behind on the sieve, `bubble` and `matrix` by 1.3 to 2.0
  times. `i 1+ 1+ 1+ 1+ drop` takes 0.5 ns.
- After steps 14 and 15 it is ahead on the same four, `cd16sim` by 3.2
  times, and behind on the sieve, `bubble` and `matrix` by 1.1 to 1.7
  times.
- After step 16 it is ahead on the same four, `cd16sim` by 3.8 times,
  and behind on the sieve, `bubble` and `matrix` by 1.1 to 1.6 times.
- After step 18 `cd16sim` is ahead by 4.8 times and `mandel` by 2.2.
- After step 19 `cd16sim` is ahead by 7.6 times.
- After step 20 the sieve is ahead as well, 192 ms to 201. `bubble` and
  `matrix` are behind by 1.2 and 1.6 times.
- After step 21 the sieve is ahead by 1.8 times and `bubble` is level,
  185 ms to 188. `matrix` is behind by 1.6 times.
- After step 23 `bubble` is ahead by 1.9 times, and `matrix` is behind
  by 1.15 times, 10.6 ms to 9.2. The other five are ahead by 1.9 to 10
  times.
- After step 24 `matrix` is at 4.1 ms to Gforth's 9.2, and all seven
  are ahead: by 1.8 times on `bubble`, 2.1 to 2.3 on the sieve, `fib`,
  `matrix` and `fcp`, 4.2 on `mandel` and 10 on `cd16sim`.
- After step 31, measured the same day in turn, they are ahead by 1.9 times
  on `bubble`, 2.3 on `fib`, 2.5 on `fcp`, 2.8 on the sieve, 4.1 on
  `matrix`, 4.4 on `mandel` and 10 on `cd16sim`. Starting and leaving takes
  6.5 ms of CPU time to Gforth's 40.
- **Where Gforth is ahead there:** a division by a known number. A round
  with `i 7 /` in it takes 12.1 ns to Gforth's 10.6, loop included.

## What Comes Next

**Probes that a read already covers,** and the last move at a block's
end.

With the top three items in registers across calls too, only the kernel
of `matrix` gained more (0.26 on the laptop and 0.18 on the Pi). It is
not planned.

**Other words that loop over bytes in Forth.** `compare` and
`-trailing` are colon words that go a byte at a time.

**A push right after a `drop`** stores what the `drop` just loaded. It
is in `core.fs` 119 times and in `fcp` 29 times, and would be a rule of
the optimizer for the phrase. It is not decided.

Nine kernels were written by hand both ways before step 13 was built
(`scratch/tos/REPORT.md` on the branch `scratch/tos-experiment`). For
the laptop, without the probe, they gave 0.91 on `fib`, 0.86 on `bubble`
and 0.89 on the sieve; step 13, with it, came to 1.02, 0.85 and 0.94,
and step 14 on top of that to 0.95, 0.84 and 0.93. For the Pi they gave
0.53 to 0.61 on the three, and step 13 came to 0.60 to 0.67.

## Where the Ideas Came From

The techniques here are known ones:

- **A model of the stack while compiling,** written out at calls and
  branches: Stephen Pelc, "Inside the MPE VFX Code Generator", 2000
  ([notes](Papers/Inside-the-MPE-VFX-Code-Generator.md)), and static stack
  caching, M. Anton Ertl, "Stack Caching for Interpreters", 1995
  ([notes](Papers/Stack-Caching-for-Interpreters.md)).
- **Running a word while compiling when its inputs are known:** Matthias
  Koch's Mecrisp-Stellaris, described in *Vierte Dimension*, 2015 ARM
  special issue.
- **Compiling what a short word is made of in place of a call:** Pelc
  again, and David Gregg and M. Anton Ertl, "Inlining in Gforth: Early
  Experiences", 2004
  ([notes](Papers/Inlining-in-Gforth-Early-Experiences.md)), which also
  shows how many calls can become jumps.

What BasicForth does is put them together in one pass, in assembly on two
architectures, while you type. Numbers, results, the loop index, locals
and what short words are made of are all items in one queue, so each step
made the earlier ones worth more. A stack underflow is still reported
exactly. We have not looked for this combination in other systems beyond
the papers named here and in `docs/Papers/`.

## Doing It Again

    tests/bench/run.py --save before.json
    tests/bench/run.py --compare before.json

`tests/bench/README.md` has the rest, and names the saved result for each
step. To see a definition's code: `require disasm.fs`, then `dis` and the
word's name. To see it without the optimizations, start with
`BASICFORTH_OPTIMIZE=0 basicforth`.
