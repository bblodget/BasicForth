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

The data stack holds Forth values, in a memory region in .bss. On x86-64 every item
is there, and the data stack pointer (DSP) always points to the **top item** (or
equals `sp0` when the stack is empty). That is the picture below. On ARM64 the top
item is in a register, X20, and DSP points to the **second** one: see
[The Top Item Is in a Register](#the-top-item-is-in-a-register-arm64).

```
                    Low addresses
                    ┊
  guard_page_overflow   4096 bytes   PROT_NONE
  ──────────────────────────────────────────────
  data_stack_bottom     page-aligned
                    │
                    │   ... unused space ...
                    │
          DSP ───► ├── top item
                    ├── second item
                    ┊
  data_stack_top ──► ├── bottom item
  ──────────────────────────────────────────────
  guard_page_underflow  4096 bytes   PROT_NONE
                    High addresses
```

The stack grows **downward**. Pushing decrements DSP, popping increments
it. When the stack is empty, DSP equals `sp0` (which points to
`data_stack_top`). Stack depth is `(sp0 - DSP) / CELL`.

### Guard Pages

The data stack is bracketed by two 4096-byte guard pages marked
`PROT_NONE` via `mprotect` at startup. Any access to a guard page
triggers a SIGSEGV, which our signal handler catches and recovers from.
See [Error_Handling.md](Error_Handling.md) for details.

- **Underflow**: reading past `sp0` touches the underflow guard page.
- **Overflow**: pushing past `data_stack_bottom` touches the overflow
  guard page.

This provides zero-cost bounds checking — the CPU's MMU does the work as
part of normal memory access, with no extra instructions in the normal case.

On ARM64 the top item is in a register, and a word that would not read memory far
enough down reads a cell for this alone: see
[below](#the-top-item-is-in-a-register-arm64).

### Configuration

| Parameter       | Value                   | Notes                        |
|-----------------|-------------------------|------------------------------|
| CELL            | 8 bytes                 | 64-bit cells, native word    |
| DATA_STACK_SIZE | 8192                    | 1024 cells; src/config.inc   |
| Alignment       | page-aligned            | Required for guard pages     |

### Register Allocation

| Register | ARM64 | x86-64 | Notes                                        |
|----------|-------|--------|----------------------------------------------|
| DSP      | X19   | R15    | Data stack pointer (ARM64: the second item; x86-64: the top item) |
| top item | X20   | —      | The top of the data stack. In memory on x86-64 |
| code pointer | X21 | R13  | Where the next machine code goes             |
| LATEST   | X22   | R12    | Most recent dictionary entry                 |
| RSP      | SP    | RSP    | Return stack (hardware stack)                |

All engine registers are **callee-saved** in their respective ABIs
(AAPCS64 for ARM64, System V AMD64 for x86-64). This means:

- C library functions won't clobber them
- Nested calls within BasicForth preserve them automatically
- Future C interop works without special save/restore code

### The Top Item Is in a Register (ARM64)

X20 holds the top item, and `[X19]` is the second one. The depth is `(sp0 - X19) / 8`
as on x86-64: N items take N cells below `sp0`. The items under the top fill the lower
ones, and the cell right under `sp0` is spare.

| Depth | X20 | `[X19]` | `[X19, #8]` |
|---|---|---|---|
| 0 | anything | the underflow guard page | the guard page |
| 1 | the item | the spare cell | the guard page |
| 2 | the top | the second item | the spare cell |

- **The first push onto an empty stack stores X20,** whatever is in it. That is what
  is in the spare cell, and nothing uses it.
- **N items are there if `[X19, #(N-1)*8]` can be read.** `sp0` is where the guard page
  starts, so that load faults with fewer. Every word that takes N items makes it, or a
  load just as deep in the course of its work, before it stores anything. (`>r` is the
  exception: it writes below the return stack first, and a stack underflow empties
  that stack.) A word that has no such load of its own gets one into XZR, a probe.
- **A pop that takes the last item reads the spare cell.** The new X20 means nothing
  then.

`src/arch/arm64/stack.inc` has macros for it. None of them changes the condition
flags:

| Macro | Code | |
|---|---|---|
| `SAVE_TOP` | `STR X20, [X19, #-8]!` | the top item goes to memory, and X20 may be written |
| `PUSH reg` | `SAVE_TOP`, `MOV X20, reg` | |
| `POP reg` | `MOV reg, X20`, `LDR X20, [X19], #8` | probes for the one item |
| `DROPN n` | one or two loads | drops n items, and probes for them |
| `NEED n` | `LDR XZR, [X19, #(n-1)*8]` | a stack underflow with fewer than n items |

**Where the stack is given up or handed on, X20 goes with X19:**

- When `catch` has popped its xt, the top item is still in the cell under DSP, and
  `throw` gets it back from there.
- An aborted definition goes back to the depth it had at `:`. If DSP has moved, the
  top item of that time is in the cell under it, since the first push put it there
  (`restore_colon_stack`).
- After a stack fault the stack is empty, and X20 means nothing.
- A worker starts with an empty stack of its own.
- X20 is callee-saved, so a C function gives it back.

### Push and Pop

**Push a new value onto the stack:**
1. Decrement DSP by CELL
2. Store the value at the new DSP (on ARM64 the old top item, and the value goes to X20)

**Pop a value off the stack:**
1. Load the value from DSP (on ARM64 it is in X20, and the load gets the new top)
2. Increment DSP by CELL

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
pointer arithmetic and memory access in a single instruction. A word that computes
its result in X20 has no `MOV`.

**x86-64:**

```asm
# Push value in %rax onto the stack
sub $CELL, %r15                 # make room
mov %rax, (%r15)               # store value

# Pop top of stack into %rax
mov (%r15), %rax               # load value
add $CELL, %r15                # reclaim space
```

x86 doesn't have pre-decrement/post-increment addressing modes, so push
and pop are each two instructions.

## What the Header Says About a Primitive

The last arguments of a primitive's `DEFWORD` tell the compiler what it may do
instead of calling it (see [Compiler.md](Compiler.md)). A new primitive needs
them if they apply, on both architectures:

| Argument | Meaning |
|---|---|
| `F2_CALLED` | it works on the return stack below its own frame, or jumps to an xt, so a definition may not end in a jump to it |
| `F2_PURE`, with the number of inputs | it only works on the data stack and registers and cannot trap, so with known inputs the compiler runs it and keeps the answer |
| `F2_WAITS` | an immediate word that sees to what is waiting to be compiled itself, or has no need to |
| a `K_` code | the compiler has a form of it with the top operand built in (`known_table`), or it is a comparison, which can join the branch after it |
| `COPY` | it is short, runs straight through to one `ret`, and means the same at any address, so a definition gets a copy of its instructions. It also needs the label `.L<label>_end:` in front of the `ret` |
| `COPY_FORM` | x86-64, a word on the return stack: what is copied is a form of it that expects no return address there |

```
DEFWORD dict_add, "+", forth_add, dict_rot, 0, F2_PURE, K_ADD, 2, COPY
```

`tests/check_called_primitives.py`, `tests/check_known_primitives.py` and
`tests/check_copied_primitives.py` compare
these with the code, and run as part of the integration suite. A `K_` form
has to do exactly what the primitive does, for every input: `tests/waiting.fs`
compares them.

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
|                                 | `mov %rax, (%r15)`             |

Load the top item, then push a copy. ARM64's store leaves X20 as it is, and that is
the copy. The load in front is the probe: `dup` on an empty stack is an underflow.

#### DROP ( a -- )

Discard the top of stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR X20, [X19], #CELL`       | `mov (%r15), %rax`             |
|                                 | `add $CELL, %r15`              |

On x86-64 the load reads the current top before incrementing DSP, and its value is
never used. This is essential: without it, DROP on an empty stack
would silently move DSP into the guard page without faulting. The load
ensures the guard page triggers immediately. On ARM64 it gets the new top, and faults
just the same.

#### SWAP ( a b -- b a )

Exchange the top two stack items.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov (%r15), %rax`             |
| `LDR X9, [X19]`               | `mov CELL(%r15), %rcx`         |
| `STR X20, [X19]`              | `mov %rcx, (%r15)`             |
| `MOV X20, X9`                 | `mov %rax, CELL(%r15)`         |

Exchange the two items. On ARM64 only the second is in memory.
DSP doesn't move.

#### OVER ( a b -- a b a )

Copy the second item to the top.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov CELL(%r15), %rax`         |
| `STR X20, [X19, #-CELL]!`     | `sub $CELL, %r15`              |
| `LDR X20, [X19, #CELL]`       | `mov %rax, (%r15)`             |

Push, and load what was the second item.

### Arithmetic

#### + ( a b -- a+b )

Add the top two items.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov (%r15), %rax`             |
| `LDR X9, [X19], #CELL`        | `add $CELL, %r15`              |
| `ADD X20, X9, X20`            | `add %rax, (%r15)`             |

ARM64 pops a and leaves the sum in X20. x86's `add %rax, (%r15)` adds a register
directly to memory, making this compact.

#### - ( a b -- a-b )

Subtract b from a.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19, #CELL]`       | `mov (%r15), %rax`             |
| `LDR X9, [X19], #CELL`        | `add $CELL, %r15`              |
| `SUB X20, X9, X20`            | `sub %rax, (%r15)`             |

ARM64 pops a and leaves the difference in X20. x86's `sub %rax, (%r15)` computes
`[r15] - rax` and stores back, which is exactly `a - b`.

#### NEGATE ( a -- -a )

Negate the top of stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `LDR XZR, [X19]`              | `negq (%r15)`                  |
| `NEG X20, X20`                |                                 |

ARM64 works on X20, after a probe for the item. x86's `negq` operates directly on
memory in one instruction, and faults by itself.

### I/O Wrappers

These primitives bridge the data stack to the platform layer. They move
values between the stack and the platform's argument/return registers.

#### forth_emit ( char -- )

Pop a character from the stack and write it to stdout.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `MOV X0, X20`                 | `mov (%r15), %rdi`             |
| `LDR X20, [X19], #CELL`       | `add $CELL, %r15`              |
| `B platform_emit`              | `jmp platform_emit`            |

Pop the character into the platform's first argument register (X0 or
RDI) and tail-call `platform_emit`. Since there's nothing to do after
the platform call returns, the tail call lets `platform_emit`'s RET
return directly to the original caller.

#### forth_key ( -- char )

Read one character from stdin and push it onto the stack.

| ARM64                           | x86-64                         |
|---------------------------------|--------------------------------|
| `STP X29, X30, [SP, #-16]!`   | `call platform_key`            |
| `BL platform_key`              | `sub $CELL, %r15`              |
| `STR X20, [X19, #-CELL]!`     | `mov %rdi, (%r15)`             |
| `MOV X20, X0`                 | `ret`                          |
| `LDP X29, X30, [SP], #16`     |                                 |
| `RET`                           |                                 |

Call `platform_key`, push the returned character. KEY cannot use a tail
call because we need to push the return value after the platform call.
ARM64 must save/restore X30 (link register) since BL overwrites it.

`platform_key` returns the character in X0 (ARM64) or RDI (x86-64).

## Data Stack Memory

Allocated in the .bss section with page-aligned guard pages:

```asm
.bss
.balign 4096
guard_page_overflow:                # mprotect PROT_NONE at startup
    .space 4096
.balign 4096
data_stack_bottom:
    .space DATA_STACK_SIZE          # 8192 bytes = 1024 cells
.global data_stack_top
data_stack_top:                     # DSP starts here (empty stack)
.balign 4096
guard_page_underflow:               # mprotect PROT_NONE at startup
    .space 4096
```

`data_stack_top` is exported as a global symbol so that main.s can
initialize the DSP register:

```asm
# ARM64:                          # x86-64:
ADR X19, data_stack_top           lea data_stack_top(%rip), %r15
```

On an empty stack, DSP equals `sp0` and no items exist, in memory or in X20.

## Additional Primitives (since initial documentation)

The following primitives have been added to core.s on both architectures.
See [Forth_Core_Words.md](Forth_Core_Words.md) for the full vocabulary.

### Stack (all in asm)

ROT, NIP, TUCK, 2DUP, 2DROP, DEPTH, ?DUP, >R, R>, R@, PICK

### Arithmetic (all in asm)

\*, /MOD (divide-by-zero safe), 1+, 1-, ABS, MIN, MAX, LSHIFT, RSHIFT, 2/

### Double-Cell Arithmetic (all in asm)

S>D, UM\*, M\*, UM/MOD, SM/REM, FM/MOD

### Logic and Comparison (all in asm)

AND, OR, XOR, INVERT, =, <>, <, >, <=, >=, 0=, 0<>, 0<, 0>, U<, U<=, U>=

### Memory and Dictionary

| Word     | Stack effect                | Notes                           |
|----------|-----------------------------|---------------------------------|
| +!       | ( n a-addr -- )             | Add n to the cell at a-addr     |
| 2!       | ( x1 x2 a-addr -- )         | x2 at a-addr, x1 in next cell   |
| 2@       | ( a-addr -- x1 x2 )         | x2 from a-addr, x1 from next cell |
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
