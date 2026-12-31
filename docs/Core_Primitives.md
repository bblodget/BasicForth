# BasicForth — Core ASM Primitives

The core primitives layer is the middle layer of BasicForth's three-layer
architecture. It contains the minimum set of operations that must be
written in assembly — either because they directly manipulate the data
stack, or because they can't be expressed in Forth.

```
┌─────────────────────────────────────────────┐
│  core.fs          (pure Forth words)        │  Portable across all platforms
├─────────────────────────────────────────────┤
│  core.s           (asm primitives)     ◄──  │  THIS LAYER
├─────────────────────────────────────────────┤
│  platform_linux.s (Linux syscalls)          │  Per-arch, platform-specific
└─────────────────────────────────────────────┘
```

## Design Philosophy

- **Per-architecture, platform-independent.** Each architecture has its own
  core.s, but none of them reference the OS. They only call platform_linux.s
  functions for I/O.
- **Minimize this layer.** Anything that can be written in Forth should be
  in core.fs instead (see [Forth_Core_Words.md](Forth_Core_Words.md)). Only what *must* be asm belongs here.
- **Identical stack effects.** Every primitive has the same Forth-level
  behavior on both architectures. The assembly differs, the semantics don't.

## Data Stack

The data stack holds Forth values. The **top item is in a register**, X20 on ARM64 and
R14 on x86-64, and the others are in a memory region in .bss. The data stack pointer
(DSP) points to the **second item** (or equals `sp0` when the stack is empty).

```
                    Low addresses
                    ┊
  guard_page_overflow   64 KB        PROT_NONE
  ──────────────────────────────────────────────
  data_stack_bottom     64 KB aligned
                    │
                    │   ... unused space ...
                    │                                 X20 / R14: top item
          DSP ───► ├── second item
                    ├── third item
                    ┊
                    ├── bottom item
                    ├── a spare cell
  data_stack_top ──►
  ──────────────────────────────────────────────
  guard_page_underflow  64 KB        PROT_NONE
                    High addresses
```

The stack grows **downward**. Pushing decrements DSP, popping increments
it. When the stack is empty, DSP equals `sp0` (which points to
`data_stack_top`). Stack depth is `(sp0 - DSP) / CELL`: N items take N cells below
`sp0`, one of them spare. See
[The Top Item Is in a Register](#the-top-item-is-in-a-register) for the rules.

### Guard Pages

The data stack is bracketed by two 64 KB guard pages marked
`PROT_NONE` via `mprotect` at startup. Any access to a guard page
triggers a SIGSEGV, which our signal handler catches and recovers from,
as it does any other bad address in Forth code.
See [Error_Handling.md](Error_Handling.md) for details.

- **Underflow**: reading past `sp0` touches the underflow guard page.
- **Overflow**: pushing past `data_stack_bottom` touches the overflow
  guard page.

This is bounds checking by the CPU's MMU, as part of normal memory access, with no
compare and no branch. A word that would not read memory far enough down, since the top
item is in a register, reads a cell for this alone: see
[below](#the-top-item-is-in-a-register).

### Configuration

| Parameter       | Value                   | Notes                        |
|-----------------|-------------------------|------------------------------|
| CELL            | 8 bytes                 | 64-bit cells, native word    |
| DATA_STACK_SIZE | 65536                   | 8192 cells; src/config.inc   |
| GUARD_SIZE      | 65536                   | The largest page there is    |
| Alignment       | GUARD_SIZE              | Required for guard pages     |

### Register Allocation

| Register | ARM64 | x86-64 | Notes                                        |
|----------|-------|--------|----------------------------------------------|
| DSP      | X19   | R15    | Data stack pointer (the second item)         |
| top item | X20   | R14    | The top of the data stack                    |
| code pointer | X21 | R13  | Where the next machine code goes             |
| LATEST   | X22   | R12    | Most recent dictionary entry                 |
| RSP      | SP    | RSP    | Return stack (hardware stack)                |

All engine registers are **callee-saved** in their respective ABIs
(AAPCS64 for ARM64, System V AMD64 for x86-64). This means:

- C library functions won't clobber them
- Nested calls within BasicForth preserve them automatically
- Future C interop works without special save/restore code

### The Top Item Is in a Register

The rules are the same on both architectures. What follows says "the top register" for
X20 and R14.

| Depth | Top register | `[DSP]` | `[DSP + 8]` |
|---|---|---|---|
| 0 | anything | the underflow guard page | the guard page |
| 1 | the item | the spare cell | the guard page |
| 2 | the top | the second item | the spare cell |

- **The first push onto an empty stack stores the top register,** whatever is in it.
  That is what is in the spare cell, and nothing uses it.
- **N items are there if `[DSP + (N-1)*8]` can be read.** `sp0` is where the guard page
  starts, so that load faults with fewer. Every word that takes N items makes it, or a
  load just as deep in the course of its work, before it stores anything. (`>r` is the
  exception: it writes below the return stack first, and a stack underflow empties
  that stack.) A word that has no such load of its own gets one whose value is not
  used, a probe. It goes into XZR on ARM64, and on x86-64 into RAX, or another register
  that is free. A definition's copy of a word has no probe if the items are known
  to be there (see "Probes Left Out" in [Compiler.md](Compiler.md)).
- **A pop that takes the last item reads the spare cell.** The new top means nothing
  then.

**In a definition this is how the stack is at every call and branch,** and at the start and
the end. In between the compiler keeps items in other registers, and moves DSP once for all of
them (see "Items in Registers" in
[Compiler.md](Compiler.md)). The same goes for what `>r` puts on the return stack
("Items on the Return Stack" there). A primitive never sees that.

`stack.inc`, one in each directory of `src/arch/`, has macros for it:

| ARM64 | Code | x86-64 | Code | |
|---|---|---|---|---|
| `SAVE_TOP` | `STR X20, [X19, #-8]!` | `SAVE_TOP` | `sub $8, %r15`, `mov %r14, (%r15)` | the top item goes to memory, and its register may be written |
| `PUSH reg` | `SAVE_TOP`, `MOV X20, reg` | `DPUSH val` | `SAVE_TOP`, `movq val, %r14` | |
| `POP reg` | `MOV reg, X20`, `LDR X20, [X19], #8` | `DPOP reg` | `mov %r14, reg`, `DROPN 1` | probes for the one item |
| `DROPN n` | one or two loads | `DROPN n` | a load, and an `add` to R15 | drops n items, and probes for them |
| `NEED n` | `LDR XZR, [X19, #(n-1)*8]` | `NEED n, reg` | `mov (n-1)*8(%r15), reg` | a stack underflow with fewer than n items. `reg` is RAX if it is left out |

On ARM64 none of them changes the condition flags. On x86-64 all but `NEED` do. The
names are `DPUSH` and `DPOP` there because the assembler does not tell capitals from
small letters in the name of a macro, and `PUSH` would replace the instruction.

**Where the stack is given up or handed on, the top register goes with DSP:**

- When `catch` has popped its xt, the top item is still in the cell under DSP, and
  `throw` gets it back from there.
- An aborted definition goes back to the depth it had at `:`. If DSP has moved, the
  top item of that time is in the cell under it, since the first push put it there
  (`restore_colon_stack`).
- After a stack fault the stack is empty, and the top register means nothing.
- A worker starts with an empty stack of its own.
- The register is callee-saved, so a C function gives it back.

### Push and Pop

**Push a new value onto the stack:**
1. Decrement DSP by CELL
2. Store the old top item at the new DSP
3. Put the value in the top register

**Pop a value off the stack:**
1. Take the value from the top register
2. Load the new top item from DSP
3. Increment DSP by CELL

**ARM64:**

```asm
// Push value in X9 onto the stack
STR X20, [X19, #-CELL]!        // pre-decrement: X19 -= 8, store X20
MOV X20, X9

// Pop top of stack into X9
MOV X9, X20
LDR X20, [X19], #CELL          // post-increment: load, X19 += 8
```

ARM64's pre-decrement and post-increment addressing modes combine the
pointer arithmetic and memory access in a single instruction.

**x86-64:**

```asm
# Push value in %rax onto the stack
sub $CELL, %r15                # make room
mov %r14, (%r15)               # store the old top
mov %rax, %r14

# Pop top of stack into %rax
mov %r14, %rax
mov (%r15), %r14               # load the new top
add $CELL, %r15                # reclaim space
```

x86 doesn't have pre-decrement/post-increment addressing modes, so each takes one
instruction more. On both, a word that computes its result in the top register has no
`MOV`.

## What the Header Says About a Primitive

The last arguments of a primitive's `DEFWORD` tell the compiler what it may do
instead of calling it (see [Compiler.md](Compiler.md)). A new primitive needs
them if they apply, on both architectures:

| Argument | Meaning |
|---|---|
| `F2_CALLED` | it works on the return stack below its own frame, or jumps to an xt, so a definition may not end in a jump to it |
| `F2_PURE`, with the number of inputs | it only works on the data stack and registers and cannot trap, so with known inputs the compiler runs it and keeps the answer |
| `F2_WAITS` | an immediate word that sees to what is waiting to be compiled itself, or has no need to |
| a `K_` code | the compiler has a form of it that works on items in registers, or with an operand built in (`known_table`), or it is a comparison, which can join the branch after it |
| `COPY` | it is short, runs straight through to one `ret`, and means the same at any address, so a definition gets a copy of its instructions. It also needs the label `.L<label>_end:` in front of the `ret` |
| `COPY_FORM` | x86-64, a word on the return stack: what is copied, if a copy is what it compiles to, is a form of it that expects no return address there |
| after either: two numbers and a `P_` | how many items it needs, how many more it leaves, and where its probe is: `P_FIRST`, or nothing if it has none. On x86-64 also `P_LAST`, and `P_KEPT` for one in the middle |

```
DEFWORD dict_add, "+", forth_add, dict_over, 0, F2_PURE, K_ADD, 2, COPY, 2, -1, P_LAST
```

RBX and RBP on x86-64, and X27 and X28 on ARM64, hold the index of the loop that is
running ([Conditionals.md](Conditionals.md), "Counted Loops"). A primitive that
borrows one saves it first and restores it on every way out.
`tests/check_kept_registers.py` checks that in the built program. A new primitive also
gets a line in `tests/loop_words.fs`, which runs words in a loop.

`tests/check_called_primitives.py`, `tests/check_known_primitives.py` and
`tests/check_copied_primitives.py` compare
these with the code, and run as part of the integration suite. A `K_` form
has to do exactly what the primitive does, for every input: `tests/waiting.fs`
compares them. With `i` for the top operand it takes the index of a loop from its
registers, with a scale and an offset, and `tests/loop_index.fs` compares that.

## Where a Primitive Sits (x86-64)

The x86-64 primitives start on a 64-byte boundary, and each routine starts
on a 16-byte one: there is a `.balign 16` before every `.global forth_` in
`src/arch/x86/core.s`. A new primitive takes the same line. Where a short
routine falls against a cache line decides its speed by several percent, and
with the alignment a routine added among them moves the later ones by whole
steps of 16 and no less. ARM64 has no such line: the effect has not been seen
there.

## Current Primitives

### Stack Operations

#### DUP ( a -- a a )

Duplicate the top of stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19]`              | `mov (%r15), %rax`             |
| `STR X20, [X19, #-CELL]!`     | `sub $CELL, %r15`              |
|                                 | `mov %r14, (%r15)`             |

Store the top item. The store leaves the register as it is, and that is
the copy. The load in front is the probe: `dup` on an empty stack is an underflow.

#### DROP ( a -- )

Discard the top of stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR X20, [X19], #CELL`       | `mov (%r15), %r14`             |
|                                 | `add $CELL, %r15`              |

The load gets the new top. It is also what makes DROP on an empty stack an underflow:
moving DSP alone does not touch the guard page.

#### SWAP ( a b -- b a )

Exchange the top two stack items.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov CELL(%r15), %rax`         |
| `LDR X9, [X19]`               | `mov (%r15), %rax`             |
| `STR X20, [X19]`              | `mov %r14, (%r15)`             |
| `MOV X20, X9`                 | `mov %rax, %r14`               |

Only the second item is in memory. The first load is the probe for two items.
DSP doesn't move.

#### OVER ( a b -- a b a )

Copy the second item to the top.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov CELL(%r15), %rax`         |
| `STR X20, [X19, #-CELL]!`     | `sub $CELL, %r15`              |
| `LDR X20, [X19, #CELL]`       | `mov %r14, (%r15)`             |
|                                 | `mov CELL(%r15), %r14`         |

Push, and load what was the second item.

#### -ROT ( a b c -- c a b )

Move the top item down to third place.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #2*CELL]`     | `mov 2*CELL(%r15), %rax`       |
| `LDP X9, X10, [X19]`          | `mov (%r15), %rax`             |
| `STP X10, X20, [X19]`         | `mov CELL(%r15), %rcx`         |
| `MOV X20, X9`                 | `mov %r14, CELL(%r15)`         |
|                                 | `mov %rcx, (%r15)`             |
|                                 | `mov %rax, %r14`               |

A probe for three items, and each goes to its new place. `rot` is the same, with
the places the other way round.

### Arithmetic

#### + ( a b -- a+b )

Add the top two items.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `add (%r15), %r14`             |
| `LDR X9, [X19], #CELL`        | `add $CELL, %r15`              |
| `ADD X20, X9, X20`            | `mov (%r15), %rax`             |

x86-64 adds the second item from memory. The probe can come last there, since nothing
is stored: DSP has moved, so `(%r15)` is the cell that is there only with two items.
`and`, `or`, `xor` and `*` are the same with another instruction.

#### - ( a b -- a-b )

Subtract b from a.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov %r14, %rax`               |
| `LDR X9, [X19], #CELL`        | `mov (%r15), %r14`             |
| `SUB X20, X9, X20`            | `add $CELL, %r15`              |
|                                 | `mov (%r15), %rcx`             |
|                                 | `sub %rax, %r14`               |

Pop b, and leave the difference in the top register. The `mov` to RCX is the probe.

#### NEGATE ( a -- -a )

Negate the top of stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19]`              | `mov (%r15), %rax`             |
| `NEG X20, X20`                | `neg %r14`                     |

One instruction on the register, after a probe for the item.

### Copying Bytes

`cmove`, `cmove>`, `move` and `fill` all start the same way: the three operands go to
scratch registers, `DROPN 3` takes them off the stack and is the probe for them, and a
count of zero or less, as a signed number, returns there.

| Word | Goes | x86-64 | ARM64 |
|---|---|---|---|
| `cmove` | up | 8 bytes at a time, then the 0 to 7 that are left; from 256 bytes on, `rep movsb` | 8 bytes at a time, then the 0 to 7 that are left |
| `cmove>` | down | 8 bytes at a time, then the 0 to 7 that are left | the same |
| `move` | up, or down if `addr2` is one of the `u` bytes from `addr1` on | the loops of the other two | the same |
| `fill` | up | `rep stosb` | 8 bytes at a time, then the 0 to 7 that are left |

**`cmove` and `cmove>` give the result of one byte at a time.** With `c-addr2` one byte
above `c-addr1`, `cmove` fills the region with the first byte. A loop that loads eight
bytes before it stores any gives something else when the store lands on a byte that was
loaded with it, which is when the destination is 1 to 7 bytes above the source for
`cmove`, or below it for `cmove>`. Then the loop goes byte by byte.

**`rep movsb` is for long copies.** On a Ryzen 9 8945HS it takes 3 to 16 ns to start,
in which the loop copies a short string several times over, and from about 256 bytes
on it is as fast or faster. `rep stosb` starts in under 2 ns, so `fill` has no loop.

**`move` has no such case.** What it stores over has been loaded already, in the
direction it takes.

**The direction flag stays clear on x86-64.** Ctrl-C can end a primitive at any
instruction, and what runs next expects the flag clear, so `cmove>` is a loop and not
`std` and `rep movsb`.

An access of 8 bytes may be at any address, which ordinary memory allows. For memory
that a device answers, as `(mmap-dev)` can map it, use the word of the width the device
wants (`c@`, `w@`, `l@`, `@` and their stores).

`tests/copies.fs` compares all four with loops in Forth that copy one byte to a pass.

### I/O Wrappers

These primitives bridge the data stack to the platform layer. They move
values between the stack and the platform's argument/return registers.

#### forth_emit ( char -- )

Pop a character from the stack and write it to stdout.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `MOV X0, X20`                 | `mov %r14, %rdi`               |
| `LDR X20, [X19], #CELL`       | `mov (%r15), %r14`             |
| `B platform_emit`              | `add $CELL, %r15`              |
|                                 | `jmp platform_emit`            |

Pop the character into the platform's first argument register (X0 or
RDI) and tail-call `platform_emit`. Since there's nothing to do after
the platform call returns, the tail call lets `platform_emit`'s RET
return directly to the original caller.

#### forth_key ( -- char )

Read one character from stdin and push it onto the stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `STP X29, X30, [SP, #-16]!`   | `call platform_raw_mode`       |
| `BL platform_raw_mode`         | `call platform_key`            |
| `BL platform_key`              | `sub $CELL, %r15`              |
| `STR X20, [X19, #-CELL]!`     | `mov %r14, (%r15)`             |
| `MOV X20, X0`                 | `mov %rdi, %r14`               |
| `LDP X29, X30, [SP], #16`     | `ret`                          |
| `RET`                           |                                 |

Put the terminal in raw mode if it is not yet, call `platform_key`, push the
returned character. KEY cannot use a tail call because we need to push the
return value after the platform call.
ARM64 must save/restore X30 (link register) since BL overwrites it.

`platform_key` returns the character in X0 (ARM64) or RDI (x86-64).

## Data Stack Memory

Allocated in the .bss section, by `regions.s`. Both ends of each guard are a multiple
of `GUARD_SIZE`, so that it is whole pages whatever size the kernel's are:

```asm
.bss
.balign GUARD_SIZE
guard_page_overflow:                # mprotect PROT_NONE at startup
    .space GUARD_SIZE
data_stack_bottom:
    .space DATA_STACK_SIZE          # 65536 bytes = 8192 cells
.global data_stack_top
data_stack_top:                     # DSP starts here (empty stack)
guard_page_underflow:               # mprotect PROT_NONE at startup
    .space GUARD_SIZE
```

`data_stack_top` is exported as a global symbol so that main.s can
initialize the DSP register:

```asm
# ARM64:                                # x86-64:
ADRP X19, data_stack_top                lea data_stack_top(%rip), %r15
ADD X19, X19, :lo12:data_stack_top
```

On an empty stack, DSP equals `sp0` and no items exist, in memory or in a register.

## Additional Primitives (since initial documentation)

The following primitives have been added to core.s on both architectures.
See [Forth_Core_Words.md](Forth_Core_Words.md) for the full vocabulary.

### Stack (all in asm)

ROT, NIP, TUCK, 2DUP, 2DROP, DEPTH, ?DUP, >R, R>, R@, PICK

### Arithmetic (all in asm)

\*, /MOD (divide-by-zero safe), 1+, 1-, ABS, MIN, MAX, LSHIFT, RSHIFT, 2\*, 2/, CELLS, CELL+

### Double-Cell Arithmetic (all in asm)

S>D, UM\*, M\*, UM/MOD, SM/REM, FM/MOD

### Logic and Comparison (all in asm)

AND, OR, XOR, INVERT, =, <>, <, >, <=, >=, 0=, 0<>, 0<, 0>, U<, U>, U<=, U>=

### Memory and Dictionary

| Word     | Stack effect                | Notes                           |
|----------|-----------------------------|---------------------------------|
| +!       | ( n a-addr -- )             | Add n to the cell at a-addr     |
| 2!       | ( x1 x2 a-addr -- )         | x2 at a-addr, x1 in next cell   |
| 2@       | ( a-addr -- x1 x2 )         | x2 from a-addr, x1 from next cell |
| MOVE     | ( addr1 addr2 u -- )        | Copy u bytes, right at any overlap |
| CMOVE    | ( c-addr1 c-addr2 u -- )    | Copy u bytes, lowest address first |
| CMOVE>   | ( c-addr1 c-addr2 u -- )    | Copy u bytes, highest address first |
| FILL     | ( c-addr u char -- )        | Store char in u bytes           |
| HERE     | ( -- addr )                 | Push where the next data goes   |
| ALLOT    | ( n -- )                    | Bounds-checked both directions  |
| ,        | ( x -- )                    | Store cell at HERE, advance     |
| C,       | ( char -- )                 | Store byte at HERE, advance     |
| CREATE   | ( "name" -- )               | Make a word that pushes its data address |
| CONSTANT | ( x "name" -- )             | Make a word that pushes x       |
| VALUE    | ( x "name" -- )             | Like CONSTANT, mutable via TO   |
| DOES>    | ( -- a-addr )               | Attach runtime to CREATE'd word, by a cell of data |
| >BODY    | ( xt -- a-addr )            | xt to data field address        |
| TYPE     | ( c-addr u -- )             | Write string to stdout          |
| S"       | ( "ccc" -- c-addr u )       | String literal, text in the string space (IMM+CO) |
| ."       | ( "ccc" -- )                | Compile string + TYPE (IMM+CO)  |

### Variables (all in asm)

| Word   | Stack effect    | Notes                              |
|--------|-----------------|------------------------------------|
| BASE   | ( -- a-addr )   | Number base variable               |
| STATE  | ( -- a-addr )   | Compile/interpret flag variable    |
| >IN    | ( -- a-addr )   | Input parse position variable      |
| SOURCE    | ( -- c-addr u ) | Current input buffer addr + length |
| SOURCE-ID | ( -- n )        | Input source: 0=keyboard, -1=EVALUATE |
| PAD       | ( -- c-addr )   | Scratch buffer address             |
| HLD       | ( -- a-addr )   | Pictured output pointer variable   |
| UNUSED    | ( -- u )        | Free bytes in the data region      |

### Interpreter and Compiler

| Word       | Stack effect          | Notes                              |
|------------|-----------------------|------------------------------------|
| LIT        | ( -- x )              | Push inline literal (hidden)       |
| EXECUTE    | ( xt -- )             | Call execution token               |
| :          | ( "name" -- )         | Begin colon definition             |
| ;          | ( -- )                | End definition (IMMEDIATE)         |
| IMMEDIATE  | ( -- )                | Mark word as immediate             |
| '          | ( "name" -- xt )      | Find xt (IMMEDIATE)                |
| (          | ( "ccc)" -- )         | Paren comment (IMMEDIATE)          |
| \          | ( "ccc" -- )          | Line comment (IMMEDIATE)           |
| EVALUATE   | ( c-addr u -- )       | Interpret string as Forth          |
| INCLUDED   | ( c-addr u -- )       | Load and interpret a source file   |
| INCLUDE    | ( "name" -- )         | Parse filename and load it         |
| LITERAL    | ( x -- )              | Compile inline literal (IMM+CO)    |
| POSTPONE   | ( "name" -- )         | Compile compilation semantics (IMM+CO) |
| [']        | ( "name" -- )         | Compile xt as literal (IMM+CO)     |
| [CHAR]     | ( "name" -- )         | Compile char as literal (IMM+CO)   |
| [          | ( -- )                | Switch to interpret mode (IMM)     |
| ]          | ( -- )                | Switch to compile mode             |
| EXIT       | ( -- )                | Compile RET, or a jump to the last word called (IMM+CO) |
| COMPILE,   | ( xt -- )             | Compile call to xt                 |
| TO         | ( x "name" -- )       | Assign to VALUE (IMMEDIATE)        |
| :NONAME    | ( -- xt )             | Begin anonymous colon definition   |
| PARSE      | ( char -- c-addr u )  | Parse with delimiter               |
| WORDS      | ( -- )                | List all dictionary words          |

### Control Flow (all IMMEDIATE + COMPILE_ONLY, compile inline branches)

IF, ELSE, THEN, BEGIN, UNTIL, AGAIN, WHILE, REPEAT, RECURSE,
DO, LOOP, +LOOP, I, J, UNLOOP, LEAVE, ?DO,
CASE, OF, ENDOF, ENDCASE

### System

| Word   | Stack effect          | Notes                            |
|--------|-----------------------|----------------------------------|
| ABORT  | ( i\*x -- )           | Clear stacks, reset to REPL      |
| QUIT   | ( -- )                | Reset return stack, enter REPL   |

### Facility (asm wrappers calling platform layer)

| Word          | Stack effect      | Notes                              |
|---------------|-------------------|------------------------------------|
| KEY?          | ( -- flag )       | Non-blocking input check           |
| MS            | ( u -- )          | Delay u milliseconds               |
| MS@           | ( -- u )          | Monotonic millisecond timestamp    |
| PAGE          | ( -- )            | Clear screen, cursor home          |
| AT-XY         | ( col row -- )    | Position cursor (0-based)          |
| CURSOR-OFF    | ( -- )            | Hide terminal cursor               |
| CURSOR-ON     | ( -- )            | Show terminal cursor               |
| SCREEN-WIDTH  | ( -- u )          | Terminal width in columns           |
| SCREEN-HEIGHT | ( -- u )          | Terminal height in rows             |

### Scripting and file descriptors (all in asm)

For running Forth files as Unix utilities — command-line arguments, exit
status, and writing to arbitrary file descriptors. `argc`/`argv` push the
address of mutable count/base cells (gforth-style variables). A fileid is a
raw OS file descriptor (`stdin`/`stdout`/`stderr` = 0/1/2, defined in core.fs).

| Word        | Stack effect           | Notes                                    |
|-------------|------------------------|------------------------------------------|
| ARGC        | ( -- a-addr )          | Address of the argument-count cell       |
| ARGV        | ( -- a-addr )          | Address of the argv-base cell (char\*\*) |
| ARG         | ( u -- c-addr u )      | uth argument as a string; 0 0 if none    |
| NEXT-ARG    | ( -- c-addr u )        | Next argument, consumed; 0 0 when empty  |
| SHIFT-ARGS  | ( -- )                 | Drop arg[1], decrement argc (O(1))       |
| BYE-CODE    | ( n -- )               | Exit with status n, silently             |
| WRITE-FILE  | ( c-addr u fileid -- ior ) | Write bytes to fileid; ior 0 = ok    |

### File access (all in asm)

ANS File-Access wordset over the same fileid (raw fd) and ior conventions.
`R/O`/`W/O`/`R/W` and `BIN` are defined in core.fs. `ior` is 0 on success,
else the positive errno.

| Word        | Stack effect                  | Notes                                |
|-------------|-------------------------------|--------------------------------------|
| OPEN-FILE   | ( c-addr u fam -- fileid ior )| Open an existing file                |
| CREATE-FILE | ( c-addr u fam -- fileid ior )| Create/truncate, mode 0666           |
| CLOSE-FILE  | ( fileid -- ior )             | Close                                |
| READ-FILE   | ( c-addr u1 fileid -- u2 ior )| Read up to u1 bytes; u2 = actual     |
| FILE-SIZE   | ( fileid -- ud ior )          | Size in bytes, as a double           |
| REPOSITION-FILE | ( ud fileid -- ior )      | Next read/write at byte ud           |
| DELETE-FILE | ( c-addr u -- ior )           | Remove a file; not a directory       |
