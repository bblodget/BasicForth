# BasicForth — Control Flow

BasicForth compiles control flow as inline native branch instructions,
following the Subroutine Threaded Code (STC) approach. There are no
BRANCH or 0BRANCH runtime primitives — the compiler emits real machine
code directly.

## How It Works

All control flow words are **IMMEDIATE** and **COMPILE_ONLY**. They run
at compile time (inside `: ... ;`) and emit branch instructions into the
definition being compiled. At runtime, the CPU executes those branches
natively.

### Forward References (IF, ELSE, WHILE)

When IF compiles a conditional branch, it doesn't yet know where THEN
will be. So it:

1. Emits the branch instruction with a **placeholder offset** (0)
2. Pushes the **patch address** onto the data stack (compile-time stack)

When THEN runs later, it:

1. Pops the patch address
2. Calculates the offset from the branch to the current HERE
3. **Patches** the placeholder with the real offset

### Backward References (BEGIN, UNTIL, AGAIN)

BEGIN just pushes the current HERE — the loop start address. When UNTIL
or AGAIN runs, the target is already known, so it emits the branch with
the correct offset immediately. No patching needed.

## Branch Encoding

### x86-64

**Conditional (0branch)** — 16 bytes of inline code:
```
test %r14, %r14        # the flag, the top item        [4D 85 F6]
mov (%r15), %r14       # the item under it is the top  [4D 8B 37]
lea 8(%r15), %r15      # pop, flags unchanged          [4D 8D 7F 08]
jz rel32               # jump if false                 [0F 84 xx xx xx xx]
```

**With a comparison in front** — 16 to 26 bytes, and no flag. For `5 < if`:
```
cmp $5, %r14           # compare the item              [49 83 FE 05]
mov (%r15), %r14       # the new top                   [4D 8B 37]
lea 8(%r15), %r15      # pop, flags unchanged          [4D 8D 7F 08]
jge rel32              # jump if false                 [0F 8D xx xx xx xx]
```

**Unconditional (branch)** — 5 bytes:
```
jmp rel32              # always jump                   [E9 xx xx xx xx]
```

All use the same offset formula: `target - (offset_field_addr + 4)`.

### ARM64

**Conditional (0branch)** — 12 bytes (3 instructions):
```
CMP X20, #0            # the flag, the top item        [F100029F]
LDR X20, [X19], #8     # the item under it is the top  [F8408674]
B.EQ offset            # branch if zero                [54000000 + offset]
```
With the optimizations off it is `MOV X9, X20`, the same `LDR`, and
`CBZ X9, offset`. A flag that is in another register is tested there, with
`CBZ` on that register.

**With a comparison in front** — 12 to 28 bytes, and no flag. For `5 < if`:
```
CMP X20, #5            #                               [F100169F]
LDR X20, [X19], #8     # pop, flags unchanged          [F8408674]
B.GE offset            # branch if false               [5400000A + offset]
```

**Unconditional (branch)** — 4 bytes:
```
B offset               # always branch                 [14000000 + offset]
```

ARM64 offsets are encoded as bitfields within the instruction word:
- **B**: 26-bit signed word offset in bits [25:0] (range: +/-128 MB)
- **CBZ**, **CBNZ**, **B.cond**: 19-bit signed word offset in bits [23:5]
  (range: +/-1 MB)

`if`, `while` and `until` compile a comparison right in front of them and their
branch as one. [Compiler.md](Compiler.md) has every form, under "A Comparison and
Its Branch".

Until it is patched, a branch forward has a note of the compiler's in its place
([Compiler.md](Compiler.md#what-is-on-the-return-stack)). Patching makes the instruction of that,
tells B from the others by its top three bits, calculates the word offset, and encodes it into the appropriate bitfield.

## Compile-Time Stack Tags

To detect mis-paired control structures (e.g., `BEGIN ... THEN`), each
control flow word pushes a **tag** alongside its address:

| Tag      | Value | Pushed by              | Expected by                    |
|----------|-------|------------------------|--------------------------------|
| CF_ORIG  | 1     | IF, ELSE, WHILE, DO    | THEN, ELSE, REPEAT, LOOP       |
| CF_DEST  | 2     | BEGIN, DO              | UNTIL, AGAIN, WHILE, REPEAT, LOOP |
| CF_LEAVE | 3     | DO (saved leave count) | LOOP, +LOOP                    |
| CF_CASE  | 4     | CASE                   | ENDCASE                        |
| CF_OF    | 5     | OF                     | ENDOF                          |
| CF_ENDOF | 6     | ENDOF                  | ENDCASE                        |

Only the lowest byte of a CF_DEST tag is the 2. Above it is a note of what the
definition has on the return stack at that place, which a branch back is compared with
([Compiler.md](Compiler.md#what-is-on-the-return-stack)). A branch forward has that note in its
offset until it is patched, and on ARM64 in the whole instruction.

The compile-time stack for `: test IF 42 THEN ;` looks like:

```
After IF:    ( patch-addr CF_ORIG )
After THEN:  ( )  — consumed and patched
```

For `: test BEGIN ... WHILE ... REPEAT ;`:

```
After BEGIN:   ( begin-addr CF_DEST )
After WHILE:   ( while-patch CF_ORIG begin-addr CF_DEST )
After REPEAT:  ( )  — both consumed
```

WHILE puts its branch *under* the loop's start, so the loop is still the
innermost thing open. That is what lets a loop have several WHILEs, and lets
UNTIL or AGAIN close one that has a WHILE. REPEAT resolves the last WHILE; each
other one is resolved after the loop, by a THEN or an ELSE ... THEN. For
`: test BEGIN ... WHILE ... WHILE ... REPEAT ... ELSE ... THEN ;`:

```
After BEGIN:   ( begin-addr CF_DEST )
After WHILE:   ( while1 CF_ORIG begin-addr CF_DEST )
After WHILE:   ( while1 CF_ORIG while2 CF_ORIG begin-addr CF_DEST )
After REPEAT:  ( while1 CF_ORIG )  — while2 lands here
After ELSE:    ( else-patch CF_ORIG )  — while1 lands here
After THEN:    ( )
```

An IF and a WHILE have the same tag, so REPEAT also compares addresses: the
branch it takes has to come after the loop's start. `IF BEGIN REPEAT` is
refused, and so is a REPEAT that would take a WHILE left by an earlier loop.

If a tag doesn't match, the compiler prints
`"mismatched control flow: <word>"` — naming the closer you typed — and rolls
back the definition.

## Error Detection

Three levels of protection:

1. **Compile-only enforcement**: Using IF, THEN, BEGIN, etc. outside a
   definition prints `"compile only"`.

2. **Tag mismatch**: `BEGIN ... THEN` prints
   `"mismatched control flow: then"` and rolls back the definition. So do
   `IF ... UNTIL`, and a THEN or ELSE for a WHILE whose loop is still open. A closer
   with *nothing* open (`: q THEN ;`) reports the same way — `cf_check_tag`
   bounds its read by `colon_dsp`, so it never walks off the top of the
   compile-time stack.

3. **Balance check**: `;` verifies the data stack depth matches what `:`
   saved. Unresolved forward references (e.g., `IF` without `THEN`) print
   `"unresolved control flow: <name>"` — naming the definition, read off its
   own half-built header — and roll back. An anonymous definition has no name
   to give, so a `:NONAME` reports the token instead: `... : ;`.

All three recover cleanly — subsequent definitions work normally.

All three also **stop a file load** at the offending line, and are reported
with the usual `file:line:` prefix. That matters more than it sounds: a
definition that fails to compile leaves the rest of the file referring to a
word that does not exist, so letting the load continue buries the real error
under a pile of consequential ones, the first of which may be a long way from
the mistake.

## Mismatch Recovery

On a tag mismatch, the compiler needs to abort cleanly even when called
from nested contexts (EVALUATE inside INCLUDED). The mechanism:

1. `forth_interpret_line` pushes the callee-saved registers that are not
   the engine's own (RBX and RBP; X23 to X30) and the previous
   `il_rsp`/`il_sp`, which makes it nest, and then notes RSP/SP in
   `il_rsp`/`il_sp`.

2. On mismatch, `cf_check_tag` restores DSP, LATEST, HERE and the other
   region pointers, and STATE, then "longjmps" back to
   `forth_interpret_line` by restoring RSP/SP and popping those registers.

3. `forth_interpret_line` returns error (1) to its caller, which handles
   it through the normal error path — whether that's the REPL printing
   `"mismatched control flow: then"`, or INCLUDED printing
   `"file:line: mismatched control flow: then"`.

## Word Reference

### IF ( flag -- )
Compile: emit conditional forward branch, push patch address. A comparison in front of it, or a
`?dup`, is part of the test (see [Compiler.md](Compiler.md#a-comparison-and-its-branch)).
Runtime: pop flag; if false, skip to matching THEN or ELSE.

### THEN ( -- )
Compile: patch the forward branch from IF or ELSE to land here.
Runtime: no code emitted — just a compile-time patch point.

### ELSE ( -- )
Compile: emit unconditional forward branch (skip ELSE body), patch IF's
branch to land here (start of ELSE body).
Runtime: if IF's condition was true, skip over ELSE body.

### BEGIN ( -- )
Compile: push current HERE as loop start address.
Runtime: no code emitted — just a compile-time marker.

### UNTIL ( flag -- )
Compile: emit conditional backward branch to BEGIN.
Runtime: pop flag; if false, loop back to BEGIN.

### AGAIN ( -- )
Compile: emit unconditional backward branch to BEGIN.
Runtime: always loop back to BEGIN (infinite loop).

### WHILE ( flag -- )
Compile: emit conditional forward branch (exit test), push patch address
under the loop's start.
Runtime: pop flag; if false, exit loop. The last WHILE before a REPEAT jumps
past the REPEAT; any other jumps to the THEN or ELSE that resolves it.

### REPEAT ( -- )
Compile: emit unconditional backward branch to BEGIN, patch the last WHILE's
forward branch to land here.
Runtime: always loop back to BEGIN.

### RECURSE ( -- )
Compile: emit a CALL/BL to the current definition's code entry point.
Runtime: call self recursively.

### DO ( limit index -- ) (R: -- loop-sys )
Compile: emit inline code to pop limit and index from the data stack,
compare, skip the loop if equal, save the two loop registers on the return
stack and load them (see [Counted Loops](#counted-loops)). A limit or an index that
the words in front of it have in a register, or a number, is taken from there and never pushed.
If both are known, as in `10 0 DO`, there is no compare: the loop runs, or an unconditional branch skips it
(see [Compiler.md](Compiler.md#the-bounds-of-a-loop)).
Pushes three pairs to the compile-time stack: (skip-patch, CF_ORIG), where skip-patch has bit 63 set if there
is no branch to patch,
(saved-leave-count, CF_LEAVE), (body-addr, CF_DEST).
Runtime: set up counted loop. If limit == index, skip the body entirely.
`?DO` is the same.

### LOOP ( -- ) (R: loop-sys -- )
Compile: emit inline code to add 1 to the biased index and branch back to the
loop body if that did not overflow, and behind it the code that restores the
two registers. Patches DO's skip-if-equal forward branch and all LEAVE forward
branches to land after that. Restores the leave count for nesting.
A loop whose body has no call or branch in it is compiled with its stack items in
registers all the way round, if it can be: they are loaded in front of the loop and stored behind
it (see [Compiler.md](Compiler.md#items-carried-round-a-loop)).
Runtime: increment and test counted loop.

### +LOOP ( n -- ) (R: loop-sys -- )
Compile: like LOOP, but adds the item on the data stack and pops it. If the step is a
number that is [waiting](Compiler.md#the-index-of-a-loop), as in `8 +LOOP`, it is added
from the instruction and nothing is popped. Nor is it if the loop has its items in registers,
as in `dup +LOOP`. The loop
ends when the index crosses the boundary between the limit and the number below
it, in either direction, so a step need not land on the limit:
`10 0 DO ... 3 +LOOP` exits after 0, 3, 6, 9.

### I ( -- index )
Compile: leave the index waiting, for the next word to take it from the two loop
registers: `i @` is one load (see [Compiler.md](Compiler.md#the-index-of-a-loop)). What
`cells`, `1+` or `arr +` does to it waits along with it, so the address in `arr i cells + @` is
all in the load. If the next word has no use for it, emit inline code to add the two
registers and push the sum.
Runtime: push current loop index.

### J ( -- index )
Compile: emit inline code to add the two cells on top of the return stack and
push the sum. They are the registers of the loop around the innermost one,
as DO saved them.
Runtime: push outer loop index.

### LEAVE ( -- ) (R: loop-sys -- )
Compile: emit UNLOOP followed by an
unconditional forward branch. The branch is patched by LOOP or +LOOP to
land after the loop. Multiple LEAVEs per loop are supported; all are
patched when LOOP/+LOOP compiles. Up to 32 (`MAX_LEAVES`) can be waiting at
once, counting every loop that is open. One more is refused with
`"too many pending (limit 32): leave"`, and the definition is rolled back.
Runtime: exit the innermost DO loop immediately, continuing after LOOP/+LOOP.

### UNLOOP ( -- ) (R: loop-sys -- )
Compile: emit inline code to restore the two loop registers from the return
stack.
Runtime: end the innermost loop without testing. Required before returning
early from a word containing a DO loop: it takes the loop's two cells off the
return stack, and gives the loop around it, which may be in a word that called
this one, its index back.

## Counted Loops

The innermost loop that is running has its index in two registers:

| | x86-64 | ARM64 |
|---|---|---|
| `biased` = index - `offset` | RBX | X27 |
| `offset` = limit - 0x8000000000000000 | RBP | X28 |

The index is `biased + offset`. The offset is chosen so that `biased` is the
largest number there is when the index is one below the limit. One more
overflows, and the processor notes that by itself, so the end of a loop is an
addition and a branch, with no compare and no limit to fetch:

```
x86-64:                          ARM64:
  add $1,%rbx                      adds x27, x27, #1
  jno body                         b.vc body
```

`+LOOP` adds the step in the same way. A step up overflows when the index goes
from below the limit to the limit or above, and a step down when it goes from
the limit or above to below it, which is where a loop has to end. The step is
popped by instructions that leave the flags alone, `mov` and `lea` on x86-64
and `ldr` on ARM64. A loop [that has its items in
registers](Compiler.md#items-carried-round-a-loop) adds the step from the register it is in, and
`DO 0 I C! DUP +LOOP` is three instructions a round, or four if the item has to be probed for. A step that is known when compiling is in the addition itself:
`8 +LOOP` is `add $8,%rbx` and `jno`, or `adds x27, x27, #8` and `b.vc`. All of it is arithmetic that wraps, so a loop may run up to the largest
number or start at the smallest.

Subtracting 0x8000000000000000 changes only the top bit. `do` does it with `btc`
on x86-64 and `eor` on ARM64.

### What Is on the Return Stack

The registers may belong to a loop already, in the same word or in one that
called it. So DO saves both before it loads them, and every way out of the
loop restores them: the end of LOOP and +LOOP, LEAVE and UNLOOP. That is two
cells for each open loop:

```
x86-64:                  ARM64:
[RSP+0]  = saved RBX     [SP+0]  = saved X27    ← J adds these two
[RSP+8]  = saved RBP     [SP+8]  = saved X28
[RSP+16] = ...           [SP+16] = ...
```

They are the biased index and the offset of the loop around it. `r@` in a loop
gives the first of them, which is not an index. `i` reads no memory, so it
gives the index whatever is on the return stack. `j` needs these two cells to be
on top, so it does not work between a `>r` and its `r>`.

On ARM64, DO uses `STP` to push both values as a 16-byte aligned pair.
The colon definition's prolog frame (X29/X30) sits below them,
since DO pushes above it.

### Who Has to Keep the Registers

Every routine that a loop body can call returns with both registers as it found
them. That goes for all of `core.s` and `platform_linux.s`. A
primitive that borrows one saves it first, and C functions do so by the ABI. Two
tests see to it (docs/Testing_Framework.md): one runs a long list of words in
the inner of two loops, the other follows every path through the machine code of
every routine.

A `throw` leaves words without going through their ways out. `catch` therefore saves the pair in
its frame, and a `throw` that lands there restores it (docs/Exceptions.md). An
error that goes to the prompt has no loop to go back to. Each thread has its own
registers.

## Examples

```forth
\ Absolute value
: abs   dup 0< if negate then ;

\ Sign function (-1, 0, or 1)
: sign  dup 0< if drop -1 else
        dup 0= if drop 0 else drop 1 then then ;

\ Countdown using BEGIN/UNTIL
: countdown  5 begin dup . 1- dup 0= until drop ;

\ Countdown using BEGIN/WHILE/REPEAT
: countdown2  5 begin dup 0 > while dup . 1- repeat drop ;

\ Two WHILEs: which test ended the loop?
: near  begin dup 0 > while dup 10 < while 1+ repeat
        ." reached ten" else ." not positive" then drop ;

\ Factorial using RECURSE
: fact  dup 1 > if dup 1- recurse * then ;

\ DO/LOOP basics
: stars  0 do 42 emit loop ;
5 stars    \ prints *****

\ I and J in nested loops
: table  3 0 do  3 0 do  j . i . 32 emit  loop cr loop ;

\ +LOOP with non-unit increment
: evens  10 0 do i . 2 +loop ;   \ prints 0 2 4 6 8

\ Factorial with DO/LOOP
: fact  1 swap 1+ 1 do i * loop ;
6 fact .   \ prints 720

\ Sum of 0..N-1
: sum  0 swap 0 do i + loop ;
10 sum .   \ prints 45

\ LEAVE — exit loop early
: find-first  10 0 do i 5 = if leave then i . loop ;
find-first   \ prints 0 1 2 3 4 (exits before printing 5)

\ CASE/OF/ENDOF/ENDCASE — multi-way branching
: describe  case
    1 of ." one"   endof
    2 of ." two"   endof
    3 of ." three" endof
    ." other"
  endcase ;
2 describe   \ prints "two"
7 describe   \ prints "other"

\ CASE with computed result (default uses SWAP to keep value, DROP by ENDCASE)
: test  case
    1 of 10 endof
    2 of 20 endof
    0 swap               \ default: push 0, swap selector to top for DROP
  endcase ;
1 test .   \ 10
3 test .   \ 0
```

## CASE / OF / ENDOF / ENDCASE

Multi-way branching, similar to C's `switch` statement. All four words
are IMMEDIATE + COMPILE_ONLY.

### Compile-Time Stack Protocol

CASE/OF/ENDOF/ENDCASE use the data stack at compile time to track
forward branch addresses, each with a tag:

```
CASE      pushes (0, CF_CASE); the 0 only fills the pair
OF        pushes (patch address of its branch, CF_OF)
ENDOF     takes OF's pair, pushes (patch address of its own branch, CF_ENDOF)
ENDCASE   takes and patches every CF_ENDOF pair, down to CF_CASE
```

### Compiled Code

OF compiles what `over = if drop` does:
1. `over` — duplicate the selector value
2. a compare and a branch forward, as one — skip to after ENDOF if there is no match
3. `drop` — on match, remove the selector

There is no call and no flag. `case 5 of endof endcase` in full. The `over` and the 5
are no more than what the compare works on:

```
x86-64                               ARM64
  mov  (%r15),%rax                     ldr  xzr, [x19]          \ 5 of
  cmp  $5,%r14                         cmp  x20, #5
  jne  1f                              b.ne 1f
  mov  (%r15),%r14                     ldr  x20, [x19], #8      \     drop
  add  $8,%r15
  jmp  2f                              b    2f                  \ endof
1:mov  (%r15),%r14                   1:ldr  x20, [x19], #8      \ endcase: drop
  add  $8,%r15
2:                                   2:
```

With the optimizations off (`BASICFORTH_OPTIMIZE=0`) `over`, `=` and `drop` are calls,
and the branch is one on a flag. See [Compiler.md](Compiler.md).

ENDOF compiles a `branch(forward)` to skip past remaining cases, then
patches the OF's branch to land here (after the branch).

ENDCASE compiles a `drop` in place (discard selector on the default
path), then loops through the compile-time stack patching all ENDOF
forward branches to jump to HERE.

### Runtime Flow

For `: test case 1 of 10 endof 2 of 20 endof 0 swap endcase ;`:

```
2 test
  Stack: ( 2 )
  1 OF:  push 1 → ( 2 1 ), OVER → ( 2 1 2 ), compare 1 and 2 → ( 2 )
         not equal → branch taken (skip to after ENDOF 1)
  2 OF:  push 2 → ( 2 2 ), OVER → ( 2 2 2 ), compare 2 and 2 → ( 2 )
         equal → branch not taken, DROP → ( ), push 20 → ( 20 )
         ENDOF branch → jump to after ENDCASE
  ENDCASE: (arrived via ENDOF branch, skip DROP)
  Result: 20
```

### Default Case

Code between the last ENDOF and ENDCASE runs when no OF matched. The
selector value is still on the stack. ENDCASE always compiles DROP to
discard it. A common idiom for returning a default value:

```forth
0 swap     \ push default, move selector to top for DROP
endcase    \ ENDCASE drops the selector, leaving the default
```
