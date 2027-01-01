# ARM64 registers and machine code

What you are looking at when `dis` prints a listing. BasicForth compiles
straight to machine code, so a definition is not a thread of tokens to be
decoded — it is AArch64, and `objdump` will show you every byte of it. The
vocabulary is small: five reserved registers, two for the index of a loop, and
a few dozen instructions that come up again and again.

This is the reading guide, not an assembler tutorial. For the instruction
set itself see `docs/ARM64_Quick_Reference.md` in the source tree, and
`help dis` for the disassembler's own behavior.

At a glance:

    X19    DSP      data stack pointer — the second item is [X19]
    X20    TOP      the top item of the data stack
    X21    CODE     where the next compiled code goes
    X22    LATEST   most recent dictionary entry
    SP     return stack — the hardware stack, used as Forth's
    X30    LR, the link register — written by every BL

    X20                top of stack       [X19]       second item
    str x20,[x19,#-8]!  make room for a new top
    ldr x20,[x19],#8    drop the top: the second item takes its place
    ldr xzr,[x19]       fault if there is nothing on the stack
    bl <addr>  \ name  a Forth word
    stp x29,x30,[sp,#-16]!   /   ldp x29,x30,[sp],#16
                       the prologue and epilogue of a definition

**Destination first**, then the sources: `add x19, x19, #8` is
`x19 = x19 + 8`. On x86-64 `dis` shows the same order, but the x86 assembly
source of BasicForth is in AT&T syntax, where the destination comes last — the
single easiest thing to trip over when reading both. See `help x86-att`.

The sections — each of these is `help <topic>`:

    arm64-reserved  the five registers holding engine state
    arm64-frame     the stp/ldp prologue, and why x86 has no equivalent
    arm64-regs      the whole register file, and what each one is for
    arm64-stack     push, pop and top-of-stack as instruction shapes
    arm64-literal   numbers, strings, and a cell embedded in the code
    arm64-calls     calling a word, control flow, and words that hold data
    arm64-abi       the C and syscall conventions, for FFI and platform code
    arm64-worked    a whole definition read end to end
    arm64-see-also  related pages

## arm64-reserved

Five registers carry engine state, and they hold it across every call:

| Register | Holds                       | Notes                              |
|----------|-----------------------------|------------------------------------|
| `X19`      | DSP, the data stack pointer | Points **at** the second item          |
| `X20`      | The top of the data stack   | The item itself, not its address   |
| `X21`      | The code pointer            | Where the next compiled byte lands |
| `X22`      | LATEST, newest dict entry   | Head of the list `words` walks       |
| `SP`       | The return stack            | The machine stack, used as Forth's |

All five are **callee-saved** in the AAPCS64 ABI, and that is the whole
reason they were chosen. A C function reached through the FFI — an SDL
call, `dlopen`, anything — is obliged to give them back untouched, so the
Forth engine survives arbitrary foreign code without saving and restoring
state around every call.

The corollary matters if you write inline machine code: **clobber one of
these and you corrupt the interpreter**, usually not at the instruction
that did it. If your word needs a register, use a scratch one, or save and
restore the callee-saved register you borrow.

**Everything else is scratch, including the registers that look spare.**
`X9`–`X15` are caller-saved temporaries and used freely. `X1`–`X8` hold stack items
in a definition, between two calls or branches (`help arm64-stack`).
`X23`–`X26` are callee-saved but *not* reserved: they are in live scratch
use throughout `core.s`, borrowed by whichever primitive needs them and
saved on entry — `X23`/`X24` are pushed as a pair at some 40 sites.

**`X27` and `X28` hold the index of a loop,** the innermost `do` loop that is
running, in whichever word that is. The index is their sum. `do` saves both and
the end of the loop restores them. Save what you borrow here too: the loop
your word is called in will not end where it should if you do not.

`X16` and `X17` are linker veneer scratch and `X18` is platform-reserved:
avoid all three. `SP` must stay 16-byte aligned.

## arm64-frame

**This is the difference that will confuse you first.** A colon
definition with a `bl` in it opens and closes with a pair of
instructions that have no x86 counterpart:

    stp x29, x30, [sp, #-16]!      // prologue: save frame pointer and LR
    ...
    ldp x29, x30, [sp], #16        // epilogue: restore them
    ret

x86's `call` pushes the return address to memory, so a definition can begin
with its first real instruction. ARM64's `BL` instead writes the return
address into **X30, the link register** — a register, not the stack. That
is faster for a leaf function and fatal for a nested one: the moment a
definition calls another word, that `BL` overwrites X30 and the way home is
gone.

So a definition with a `BL` in it must spill X30 before the first one and
restore it before it leaves. BasicForth spills X29 alongside it to keep SP
16-byte aligned, which the ABI requires.

Two practical consequences when reading a listing:

- The first and last instructions are bookkeeping. **The word's actual
  behavior starts on line two.** The prologue is four bytes and the epilogue
  eight, where x86 has no prologue and a one-byte `ret`.
- **A definition whose last word is a call ends in a jump to it.** Any `ldp`
  comes first and a `b` takes the place of the `bl` and the `ret`, so that
  word returns straight to the caller.
- **A definition with no `bl` in it has a `nop` in their place.** X30 still
  holds the way home at the end, so there is nothing to save. `: sq dup * ;`
  starts with a `nop` and ends `nop`, `ret`; `: hi ." hello" ;`, whose only
  call is its last word, starts with a `nop` and ends `nop`, `b`. A word
  that uses `r>` for more than its own `>r` has put on the return stack keeps the pair.
- **Primitives usually have no prologue.** `dis dup` is three instructions
  with no `stp`, because it calls nothing and never disturbs X30. A `stp`
  at the top of a primitive means it makes a call.

## arm64-regs

The whole register file, and what each one means here. ARM64 has thirty-one
general-purpose registers — nearly twice x86's — which is why primitives
here rarely spill anything.

| Register | 32-bit view | Role in BasicForth                               |
|----------|-------------|--------------------------------------------------|
| `X0`–`X7`    | `W0`–`W7`       | C arguments 1–8; `X0` returns. Items in `X1`–`X7`      |
| `X8`       | `W8`          | An item. **Syscall number**; AAPCS indirect          |
| `X9`–`X15`   | `W9`–`W15`      | Caller-saved temporaries — the workhorses here   |
| `X16` `X17`  | `W16` `W17`     | IP0/IP1, linker veneer scratch — **avoid**           |
| `X18`      | `W18`         | Platform register — **avoid**                        |
| `X19`      | `W19`         | **Reserved: DSP**                                    |
| `X20`      | `W20`         | **Reserved: the top of the data stack**              |
| `X21`      | `W21`         | **Reserved: the code pointer**                       |
| `X22`      | `W22`         | **Reserved: LATEST**                                 |
| `X23`–`X26`  | `W23`–`W26`     | Callee-saved scratch — save what you borrow      |
| `X27` `X28`  | `W27` `W28`     | **The loop index**, as a sum — save what you borrow  |
| `X29`      | `W29`         | Frame pointer; spilled for SP alignment          |
| `X30`      | `W30`         | **LR** — written by every `BL`; see below              |
| `SP`       | `WSP`         | **Reserved: the return stack**, 16-byte aligned      |
| `XZR`      | `WZR`         | Reads as 0, writes are discarded                 |
| `PC`       | —           | Not addressable; reach it via `ADR`/`ADRP`           |
| `V0`–`V31`   | `Bn`…`Qn`       | FP/SIMD — see below                              |
| `NZCV`     | —           | Condition flags — set only by the `S` forms (`ADDS`) |

`Wn` is the bottom half of `Xn`, and **writing `Wn` zeroes the top half** —
there is no way to write just 32 bits and keep the rest, unlike x86's `%ax`
and `%al`.

**There is no register 31.** That encoding means `XZR` in most instructions
and `SP` in a few (`ADD`, `SUB`, and the load/store base), decided by the
instruction rather than by the operand. So `MOV X9, SP` and `MOV X9, XZR`
are genuinely different instructions that look nearly identical in the
encoding — worth remembering when a listing seems to move the stack pointer
somewhere surprising.

The SIMD file is a separate bank: `V0`'s low 64 bits are `D0`, its low 32
are `S0`, and `FMOV` is how a value crosses between `Xn` and that bank
without going through memory. Two things use it. The FFI passes float
arguments in `V0`–`V7` and takes a float return from `V0`, counted in their
own sequence independently of the integer arguments. And `popcount` borrows
`V0` for a trick with no integer equivalent: `FMOV` the cell across, `CNT`
counts the bits in all eight bytes at once, and `ADDV` sums those eight
per-byte counts into one.

## arm64-stack

The top of the data stack is in a register, `X20`. The rest is a plain array of 8-byte
cells that grows **downward**, with `X19` pointing at the second item. A word that only
changes the top works in `X20` and has nothing to store.

**Square brackets mean "the memory at"**, as they do in an x86 listing —
`X19` is the address, `[X19]` is what is stored there. Unlike x86 there is
no exception to learn: brackets appear only on `LDR`/`STR` and their kin,
because arithmetic here never touches memory. To get an address without
loading from it, use `ADR`/`ADRP` rather than a `lea`-style trick.

Three instructions make up most of a listing. ARM64's indexed addressing modes do the
pointer update along with the memory access:

    str x20, [x19, #-8]!       // the top goes to memory, and X20 is free for a new one
    ldr x20, [x19], #8         // the second item becomes the top
    ldr xzr, [x19]             // is there an item at all?

The `!` is the tell. `[x19, #-8]!` writes X19 back *before* the access;
`[x19], #8` writes it back *after*. A push is the first of these and then whatever puts
the new value in X20. A pop is a use of X20 and then the second, so `drop` is that one
instruction alone.

**Why there are loads into `xzr`.** `xzr` throws away what is written to it, so
the load looks dead, and it isn't. `dis 1+` shows this:

    ldr xzr, [x19]
    add x20, x20, #0x1
    ret

The stack is bracketed by two
`PROT_NONE` guard pages, so overflow and underflow arrive as a SIGSEGV the
handler turns into a Forth error. But working in a register never faults —
only touching memory does. Without that read, `1+` on an empty stack
would add 1 to nothing in particular and go on, and the error
would surface later, inside some unrelated word, or never. The cell at `[x19]` is
in the guard page exactly when the stack is empty. A word that needs two
items reads `[x19, #8]`, which is there only if two are.

Once is enough. In a definition the compiler leaves such a load out if the items are
known to be there, because an instruction before it has read them or put them there. From
`: up3  negate negate negate ;`:

    nop
    ldr xzr, [x19]  \ negate
    neg x20, x20
    neg x20, x20  \ negate
    neg x20, x20  \ negate
    nop
    ret

It starts afresh after a call, and wherever a branch can land.

**A definition moves the stack pointer once, for a whole run of words.** Between two calls or
branches the compiler knows which item is in which register or cell, so `dup`, `swap`, `over`
and the like are not in the listing. They only change what it knows. What a word works out is
in one of `x1` to `x8` until it has to be on the stack, or in `x20` if that is free. This is
`: a  over + ;`:

    ldr xzr, [x19, #8]         // are there two?
    ldr x1, [x19]              // the one under the top
    add x20, x20, x1           // and the sum

And this is `: s  swap 2 - ;`:

    ldr xzr, [x19, #8]         // are there two?
    ldr x1, [x19]              // the second item
    str x20, [x19]             // the top goes where that was
    sub x20, x1, #0x2          // and the second item less 2 is the top

In front of a call or a branch everything is where it belongs: the top in `x20` and the
others in memory.

**`>r` and its `r>` are not in the listing either,** if there is no call or branch between them.
The item stays where it was. This is `: k  swap >r 1+ r> * ;`:

    ldr xzr, [x19, #8]         // are there two?
    ldr x1, [x19], #8          // the one that is put aside
    add x20, x20, #0x1         // 1+
    mul x20, x20, x1           // times that

With a call between them it is a store in front of the call, `stp x9, xzr, [sp, #-16]!`, and behind it
`r>` is

    str x20, [x19, #-8]!       // room for one more
    ldr x20, [sp], #16

An item takes 16 bytes of the return stack, since `sp` has to stay a multiple of that. The other 8
are 0.

**Two cells beside each other** are loaded by one `ldp` or stored by one `stp`, whose first
register is the one at the lower address. The last instruction that has to do with a cell
moves `x19` as well, if it can: `ldr x1, [x19], #8`.

## arm64-literal

A number compiles to an **immediate** — the value is built into the
instruction, with no call and no inline data:

    str x20, [x19, #-8]!       // make room
    mov x20, #0x3              // #3

Two instructions, and `objdump` helpfully prints the decimal value in the
margin. That is the common case and it needs no annotation.

`[']` and `postpone` compile another shape, a `bl lit` followed by an 8-byte
cell, so that `dis` can read the cell and name the word it stands for. It prints
the cell as data rather than decoding it as instructions:

    bl  0x401d40  \ lit
    98 0d 40 00 00 00 00 00      \ xt: dup

Strings are not in the code. Their text is in a place of its own, and what the
code holds is two numbers, the address and the length. `dis` follows the
address and shows the text beside it. From `: greet  s" hi" type cr ;`:

    mov x9, #0x1f40            // #8000
    movk x9, #0x445, lsl #16   \ s" hi"
    stp x9, x20, [x19, #-16]!  // make room for two, and push the first
    mov x20, #0x2              // #2
    bl  0x4065f4               \ type

An address needs more than the 16 bits one `mov` carries, so it takes a `mov`
and a `movk`, which fills in the next 16.

## arm64-calls

Under Subroutine Threaded Code, calling a Forth word is calling a
subroutine. There is no inner interpreter and no dispatch loop:

    bl  0x46c7f0  \ clip

The `\ clip` is `dis` reverse-mapping the target through the dictionary —
`objdump` supplies the address, BasicForth supplies the name.

**A short primitive is not called.** Its own instructions are in the definition. If they are
copied as they are, `dis` puts the primitive's name beside the first of them:

    str x20, [x19, #-8]!  \ s>d
    asr x20, x20, #63

A word that takes its operands from wherever they are, such as `+`, `@`, `<` or `negate`, has no
instructions that are always the same, and so no name in the listing.

**A short word of your own is not called either.** If it is made of no more than eight
numbers and words, with no `if`, loop, local or string in it, what it is made of is compiled
where the call would be. The listing of a word that uses `: sq dup * ;` shows a `mul`,
and nothing says that it came from `sq`.

**A word that holds data is not called.** Its number or address is built in
where it is used, and `dis` names the word the address belongs to:

    str  x20, [x19, #-8]!         // variable, create: push the body's address
    adrp x20, 0x4866000
    add  x20, x20, #0xce0  \ hits

    adrp x10, 0x4866000           // value: load its cell
    str  x20, [x19, #-8]!
    ldr  x20, [x10, #3408] \ lives

    adrp x10, 0x4866000           // deferred word: call through its cell
    ldr  x9, [x10, #3464] \ brain
    blr  x9

The data is too far from the code for one instruction to reach. `adrp` makes the
address of the 4 KB page it is on, and another instruction adds the place in the page.

A constant is just its number, with no name to show. A word made with `does>`
is its body's address and then the code after `does>`. If that is as short as a short word
it is compiled right there, and else it is a call, shown as `\ does> of` and the defining
word.

Control flow compiles to ordinary branches over the same stack idioms.
`if` tests a flag and takes it off the stack:

    cmp x20, #0x0              // the flag
    ldr x20, [x19], #8         // ...comes off the stack
    b.eq 0x45c858              // ...to the else branch

If the flag is in a register that is not needed for the stack, one instruction does it:
`dup if` is a `cbz x20`, which compares with zero and branches.

`do`/`loop` keeps the index in two registers, `x27` and `x28`, whose sum it is. What
they held goes on the return stack, for the loop around this one. Here the limit was
on the stack and comes in `x1`, and the start in `x10`, as in `1 do`:

    cmp x10, x1                // the same? Then no round at all
    b.eq 0x46caec
    stp x27, x28, [sp, #-16]!              // the loop around it
    eor x28, x1, #0x8000000000000000       // from the limit
    sub x27, x10, x28                      // from the index
    str x20, [x19, #-8]!       // i: make room
    add x20, x27, x28          // ...and get it
    ...
    adds x27, x27, #0x1        // the next index
    b.vc 0x46cad0              // back, until that overflows
    ldp x27, x28, [sp], #16    // done

The numbers are chosen so that the addition overflows just when the index reaches
the limit. That saves the compare: `b.vc` branches if there was no overflow.

If both are numbers, as in `10 0 do`, it is known that the loop runs, and what the two registers get:

    stp x27, x28, [sp, #-16]!
    mov x28, #0xa                          // the limit...
    movk x28, #0x8000, lsl #48             // ...with its top bit turned over
    neg x27, x28                           // the start, which is 0, less that

A word that can take the index from the two registers does, and then `i` is not pushed.
These are `i @`, `0 i c!` and `8 +loop`:

    str x20, [x19, #-8]!       // room for what is fetched
    ldr x20, [x27, x28]        // ...from the address that is the index

    strb wzr, [x27, x28]       // a store, with nothing on the stack

    adds x27, x27, #0x8        // the step is in the instruction
    b.vc 0x467d30

If a loop has no call and no branch in its body, its stack items may stay in registers all the way
round. This is `do 0 i c! dup +loop`, where the step is on the stack:

    strb wzr, [x27, x28]       // 0 i c!
    adds x27, x27, x20         // dup +loop
    b.vc 0x478e64

What is under the top is loaded in front of such a loop, and stored behind it.

What is done to the index on the way to an address is in the address as well. With an
array `arr`, these are `arr i cells + @` and `7 arr i cells + !`:

    add x11, x27, x28          // the index
    adrp x10, 0x585c000        // where arr is
    add x10, x10, #0xad0
    str x20, [x19, #-8]!
    ldr x20, [x10, x11, lsl #3]    // ...and the index times 8 further

    mov x9, #0x7
    add x11, x27, x28
    adrp x10, 0x585c000
    add x10, x10, #0xad0
    str x9, [x10, x11, lsl #3]     // nothing on the stack here either

In a loop with no call and no branch the address is made once, in front of it, and
stays in a register. This is `0 10 0 do arr i cells + @ + loop` from there on:

    adrp x8, 0x585c000
    add x8, x8, #0xad0
    add x11, x27, x28              // back to here
    ldr x1, [x8, x11, lsl #3]
    add x20, x20, x1
    adds x27, x27, #0x1
    b.vc 0x478dc4

Locals have their frame on the return stack, so each thread has its own. An ordinary
load from SP reads one. What the word itself has put there with `>r` or `do` is on top of
the frame, and the compiler adds that to the offset.

This is `: f {: a b :} a b + [ ] ;`, between the two NOPs. The `[ ]` is there because a word
with no call, branch or loop needs no frame:

    ldr xzr, [x19, #8]         // are there two?
    sub sp, sp, #0x10          // room for two, and always a multiple of 16 bytes
    ldr x9, [x19], #8          // a, and one item fewer
    stp x9, x20, [sp]          // a and b
    ldur x20, [sp]             // a b +
    ldr x1, [sp, #8]
    add x20, x20, x1
    add sp, sp, #0x10          // the frame goes

**A `b` where you expect a `ret`** ends a definition whose last word is a call:
it goes to that word, named beside it.

**A word that holds data has two cells behind its code.** A constant, a variable,
a value, a deferred word and a `does>` word all have the same four instructions:

    ldr  x9, 0x46eca0          // the address of the cells, in front of the code
    str  x20, [x19, #-8]!      // make room
    ldp  x20, x10, [x9]        // both of them: push the first
    br   x10                   // go on to the second
    2a 00 00 00 00 00 00 00      \ pushes: 42
    b0 49 40 00 00 00 00 00      \ then: return

For a constant the second is the address of a lone `ret`. Attach a `does>` and
only that cell changes:

    0c ee 46 00 00 00 00 00      \ then: does> of doubled

## arm64-abi

Everything above concerns Forth code calling Forth code. Two other calling
conventions show up in listings — in `dis` of a platform word, and any time
you read FFI or inline assembly.

**AAPCS64, for C calls:**

| Category            | Registers                                     |
|---------------------|-----------------------------------------------|
| Arguments, in order | `X0`–`X7`                                         |
| Return value        | `X0` (and `X1` for 128-bit)                       |
| Caller-saved        | `X0`–`X15` (X9–X15 are the pure temporaries)      |
| Callee-saved        | `X19`–`X28`                                       |
| Special             | `X16`/`X17` veneers, `X18` platform, `X29` FP, `X30` LR |

`SP` must be 16-byte aligned at all times, not merely at a call — a stricter
rule than x86's. Forth's return stack keeps to that too: an item, a call and a
loop each take a multiple of 16 bytes. So `(ccall)` moves the arguments from
the data stack to their registers and makes the call, with nothing to realign.

**Linux syscalls**, which the platform layer uses instead of libc:

|                |                         |
|----------------|-------------------------|
| Syscall number | `X8`                      |
| Arguments      | `X0`–`X5`                   |
| Instruction    | `svc #0`                  |
| Return         | `X0`, negative for `-errno` |

The number goes in X8 rather than X0 precisely so the arguments can stay in
the ordinary argument registers. A listing that loads X8 with a constant and
executes `svc` is talking to the kernel.

## arm64-worked

A whole definition, end to end:

    > : far-row 80 * + . ;
    > : t dup 3 * + far-row ;
    > dis t
    t: 32 bytes at 004699C0 (dictionary)
      4699c0:  a9bf7bfd  stp  x29, x30, [sp, #-16]!
      4699c4:  f940027f  ldr  xzr, [x19]
      4699c8:  d280006a  mov  x10, #0x3
      4699cc:  9b0a7e81  mul  x1, x20, x10
      4699d0:  8b010294  add  x20, x20, x1
      4699d4:  97ffffef  bl   0x469990  \ far-row
      4699d8:  a8c17bfd  ldp  x29, x30, [sp], #16
      4699dc:  d65f03c0  ret

Line by line: save the link register; a load that sees that there is an item to copy; the 3;
three times the top, in `x1`; the top plus that; a call to `far-row`; restore the link
register; return. The `dup` is nowhere to be seen. It is why the multiply leaves its result in
another register: the top is still wanted. The source, in order,
wrapped in the frame that keeps the way home. (The call is not a jump because
`far-row` ends in `.`, which uses the return stack.) Note every instruction is exactly four bytes — the
addresses climb by four all the way down, which is a useful sanity check
that you are looking at code and not at data.

The header line tells you which of the two worlds you are in.
`(dictionary)` means the word was compiled at run time, and its code lives in the
code region. The other case is a primitive, which lives in the binary's
`.text` and comes with a real symbol:

    > dis dup
    dup: primitive at 00400E00 (in the binary)
    0000000000400e00 <forth_dup>:
      400e00:  f940027f  ldr  xzr, [x19]
      400e04:  f81f8e74  str  x20, [x19, #-8]!
      400e08:  d65f03c0  ret

See that there is an item, and store it: X20 still has it, and that is the copy. No
prologue, because `dup` calls nothing. `dup` is three instructions.

## arm64-see-also

- `help dis` — the disassembler word itself, and what it needs installed.
- `help x86` — the same guide for the other architecture.
- `docs/ARM64_Quick_Reference.md` — the instruction set and syntax.
- `docs/Core_Primitives.md` — the stack layout, guard pages, and the C
  boundary.
