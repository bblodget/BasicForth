# BasicForth — Error Handling

BasicForth uses a combination of hardware-assisted guard pages and
software checks to catch errors and recover gracefully without crashing.
The goal is that a programming mistake at the REPL never kills the
program — the user always gets an error message and a clean prompt.

## Guard Pages (Stack Underflow/Overflow)

The data stack is bracketed by two **guard pages** — 64 KB memory
regions (`GUARD_SIZE` in `src/config.inc`) marked `PROT_NONE` via
`mprotect` at startup.  Any read or write to a guard page triggers a
hardware page fault (SIGSEGV), which our signal handler catches and
recovers from.

### Memory Layout

```
  guard_page_underflow   65536 bytes  PROT_NONE
  ──────────────────────────────────────────────
  data_stack_top (sp0)   64 KB aligned            ← DSP starts here (empty)
  data_stack             65536 bytes  PROT_READ|PROT_WRITE (8192 cells)
  data_stack_bottom      64 KB aligned
  ──────────────────────────────────────────────
  guard_page_overflow    65536 bytes  PROT_NONE
```

The kernel protects whole pages, and refuses an address that does not start
one. How large a page is depends on the kernel: 4 KB on x86-64, and 4, 16 or
64 KB on ARM64. A Raspberry Pi 5 normally has 16 KB (`getconf PAGESIZE` shows
it). So both ends of a guard are a multiple of 64 KB, and the size of a stack
is too, on every machine alike. It costs address space, not memory.

Stack grows downward.  The top item is in a register (X20 on ARM64, R14 on
x86-64) and DSP points to the second (or equals sp0 when the stack is empty).

- **Underflow**: popping or reading past sp0 touches the underflow guard
  page.  Example: `.` on an empty stack reads `[DSP]` which is in the
  guard page.
- **Overflow**: pushing past the bottom of the stack touches the overflow
  guard page.  Example: a DUP loop that exceeds 8192 cells.

### Zero Runtime Cost

Unlike explicit depth checks (which add 2-4 instructions per primitive),
guard pages are checked by the CPU's memory management unit (MMU) as part
of normal memory access.  There is **no overhead** in the normal case —
the check happens in hardware, at the speed of every other memory access.

### Setup (platform_linux.s)

At startup, `platform_init_guard_pages` does five things:

1. `mprotect(guard_page_underflow, GUARD_SIZE, PROT_NONE)` — make the underflow
   page inaccessible
2. `mprotect(guard_page_overflow, GUARD_SIZE, PROT_NONE)` — make the overflow
   page inaccessible
3. `mprotect(code_base, code_limit - code_base, PROT_READ|PROT_WRITE|PROT_EXEC)`
   — make the code region executable, and only that region
4. `sigaltstack` — give the handler a stack of its own (below)
5. `rt_sigaction(SIGSEGV, handler, SA_SIGINFO | SA_ONSTACK)`, and the same for
   SIGBUS — register the signal handler

On x86-64, the kernel requires `SA_RESTORER` with an `rt_sigreturn`
trampoline.  ARM64 does not need a restorer.

The signal mask of the handler is full, so nothing interrupts it: a Ctrl-C waits
until it has returned. `rt_sigreturn` puts the old mask back, so the handler can
fire again on the next fault. A fault inside the handler finds SIGSEGV blocked, and
for that the kernel ends the process.

SIGBUS is there for ARM64, where a branch to an odd address is one.

### The Alternate Stack

The return stack is the machine stack. When it is full, the kernel has nowhere to
put a signal frame, and without an alternate stack it ends the process before any
handler runs. `alt_stack` in platform_linux.s is `ALT_STACK_SIZE` bytes (32 KB,
config.inc) of `.bss` for this. An alternate stack belongs to one thread; a worker's
is described in [Threading.md](Threading.md).

### Signal Handler

When SIGSEGV fires, the kernel calls our handler with three arguments:

| Argument | x86-64 | ARM64 | Content                         |
|----------|--------|-------|---------------------------------|
| signum   | RDI    | X0    | Signal number (11 = SIGSEGV)    |
| siginfo  | RSI    | X1    | Pointer to `siginfo_t` struct   |
| ucontext | RDX    | X2    | Pointer to `ucontext_t` struct  |

The handler:

1. **Reads `si_code` and `si_addr`** from siginfo (offsets 8 and 16). A code of 0 or
   less means that another program sent the signal, and is not recovered.
   Otherwise `si_addr` is the faulting address.

2. **Sorts the fault**, in this order:

   | The fault | Message |
   |---|---|
   | In Forth code, within 1 KB of the stack pointer, below the top of the return stack | `return stack overflow` |
   | ...the same, above the top: popped too far | `invalid memory address` |
   | In the page above or below the data stack | `stack underflow`, `stack overflow` |
   | Any other, in Forth code | `invalid memory address` |
   | Any other, in C code | none: the default action, which ends the process |

   The guard pages of the main thread count from C code too.

3. **Prints the message** using raw `SYS_write` (async-signal-safe).

4. **Modifies the saved registers** in the `ucontext_t` structure:

   | Register | x86-64 offset | ARM64 offset | Set to           |
   |----------|---------------|--------------|------------------|
   | RIP / PC | 168           | 440          | `repl_loop`      |
   | RSP / SP | 160           | 432          | `rp0`            |
   | R15 / X19| 96            | 336          | `sp0` (DSP=empty)|
   | R12 / X22| 72            | 360          | LATEST           |
   | R13 / X21| 80            | 352          | the code pointer |

   The register of the top item (R14, X20) is left as it is: with an empty stack it means nothing.

   The handler also resets `state` to 0 (interpret mode). The dictionary goes back
   by the routines every other rollback uses, `dict_anchor_restore` and
   `drop_partial_header`. They load LATEST and the code pointer, which the handler then
   copies to the table above; HERE and the string pointer are in memory.

5. **Returns**.  The kernel restores the modified register context, and
   execution resumes at `repl_loop` with a clean stack and prompt.

### Where the Return Stack Ends

There is no number for it. The kernel makes the main thread's stack longer when an
address below it is touched, down to the limit (`ulimit -s`), so a fault right beside
the stack pointer can only mean that there is no more to be had. `RS_REACH` is how
far beside: more than the largest frame a routine of ours makes. With
`ulimit -s unlimited` there is no end to run into, and recursion that never stops
takes memory until the system has no more.

### Forth Code or C Code

A C function may hold a lock or be halfway through an update, so a fault in one is
not recovered. `fault_in_forth` decides, from the program counter: Forth is the code
region and the program's own `.text`.

After a jump to a bad address the program counter is that address, and what counts is
who jumped:

- `execute`, and any call, leaves a return address: on the stack on x86-64, in X30 on
  ARM64. If that is in the program's own image, it was Forth.
- `: t 5 >r ;` returns to 5, and `exit` out of a `do` loop returns to a number that `do` saved.
  What lies under that on the return stack may be another number. So the handler goes
  up the stack, past every cell that is the address of nothing or of the stack itself,
  to the first that is something else, and asks the same of that.

Whether there is something at an address is a question for the kernel:
`rt_sigprocmask` reads a set of signals there, or says EFAULT. The set changes
nothing, because every signal is blocked already.

A C function that ends in a jump to a bad address leaves Forth's return address, and
counts as Forth.

A system call that is given a bad address does not fault. It returns an error, so
`0 10 type` prints nothing and goes on.

### A Prompt That Faults

The way back to the prompt runs code, the line editor among it, and what a program
overwrote may make that fault too. `fault_busy` is set on the way there and cleared
when the prompt has read a line. A fault while it is set gets the default action
and ends the process.

### ucontext Register Offsets

These are Linux-specific and differ between architectures.  The offsets
were determined from kernel headers (`sys/ucontext.h`, `asm/sigcontext.h`)
and verified with `offsetof()` test programs.

**x86-64**: `ucontext_t.uc_mcontext.gregs[]` starts at byte 40.  Each
`greg_t` is 8 bytes.  The register indices (REG_R12=4, REG_R13=5,
REG_R15=7, REG_RSP=15, REG_RIP=16) give the final offsets.

**ARM64**: `ucontext_t.uc_mcontext` starts at byte 176.  General
registers `regs[0..30]` start at byte 184 (after `fault_address`).
`sp` is at offset 432, `pc` at offset 440.

### Important: Saving the ucontext Pointer

The handler must save the ucontext pointer (RDX on x86-64, X2 on ARM64)
in a callee-saved register before calling `SYS_write`, because the
syscall clobbers argument registers.  We use RBX (x86-64) and X23
(ARM64) for this.

### Words That Would Not Touch the Missing Item

The guard page fires when memory is touched. A primitive that pops an item loads the
new top from `[DSP]`, and that faults when the stack is empty. But the top item is in a
register, and some words would not touch memory at all, or not far enough down: `1+`
works on the register alone, and `+` needs one cell when two items have to be there.
Each of them reads the cell that is only there with enough items, and does not use the
value. ARM64 reads it into XZR, x86-64 into a register that is free (see
[Core_Primitives.md](Core_Primitives.md#the-top-item-is-in-a-register)).

On both architectures a primitive makes that read before it stores anything, so too few
items change no memory.

## Code, Header and Data Space Full (Software Checks)

The regions for code, headers and data ([Dictionary.md](Dictionary.md#the-regions))
have no guard page. Instead, three macros check that `n` more bytes fit before
anything is written:

- `CHECK_CODE n` stands at the start of everything that lays down code:
  `compile_call`, the copy of a primitive, a branch, a number, a data word's stub.
- `CHECK_HEADER n` is for `build_header`. It asks for `HEADER_MAX`, the 80 bytes that
  the longest name takes, whatever the name is.
- `CHECK_DATA n` is for data: `,` and `c,` and a data word's record. `allot` compares by
  itself, since it can go back as well.

If a check fails, execution jumps to `code_full`, `dict_full` or `data_full` in main.s,
which prints "code space full", "dictionary full" or "data space full", drops the open
definition, resets DSP, RSP, and compile state, and returns to the REPL.

## String Space Full (Software Check)

The string space (4 MB, `STRING_SPACE_SIZE`) holds the text of
compiled strings and has no guard page either. `string_lay`, which copies a text
there, and `(str-room)`, which hands out the free part, check first that it
fits. If it does not, execution goes to `string_full`, which prints
"string space full" and goes on as `dict_full` does.

## Error During Compilation

When an error occurs while compiling a definition (either a guard page
fault or a "word not found" error), the system must undo the partial
definition.  This is handled by:

1. `build_header` notes where the dictionary is (LATEST, HERE, the header pointer, the
   code pointer and the string pointer) in two records, `dict_anchor` and `dict_open`, before modifying
   anything. See "Dictionary Records" in [Compiler.md](Compiler.md).
2. `repl_loop` takes the anchor again at the start of each line, so it always
   reflects the most recent good state.
3. On error, the recovery code (the signal handler, or `.Lil_not_found` and
   the other abort routes in `core.s`) goes back to the anchor. If a definition
   is still open there, it was begun on an earlier line, and
   `drop_partial_header` goes back to `dict_open`. STATE is reset to 0.

This ensures that:
- The partial definition is fully discarded
- Earlier completed definitions on the same line are preserved
- The user returns to a clean interpret-mode prompt

**"Is a definition open" is not `STATE`.** `[` interprets *inside* an open
definition, so the test is `STATE` **or** `F_HIDDEN` on LATEST. Conflating the
two has produced seven separate bugs, each one silent. Every route that decides
whether to roll back is listed in [Abort_Routes.md](Abort_Routes.md), along
with which of them are gated by nesting depth and which are not.

## Recovery State

There are **three** recovery shapes, and they differ in what happens to the
data stack. Confusing them is easy, because all three end at a fresh prompt.

**Full reset** — a fault (guard page, full return stack, bad address), `code_full`, `dict_full`, `data_full`, `string_full`, and an uncaught `THROW`
(including `ABORT`, which is `-1 THROW`). These abandon every nesting level at
once and resume at `repl_loop`:

| State       | Value                                     |
|-------------|-------------------------------------------|
| DSP         | sp0 (empty data stack)                    |
| RSP / SP    | rp0 (clean return stack)                  |
| LATEST, HERE, the header, code and string pointers | From `dict_anchor`, or as before the open definition |
| STATE       | 0 (interpreting)                          |
| Execution   | Resumes at `repl_loop` (prints prompt) — but see "Startup Script Errors" below |

**`QUIT`** — resets the return stack and lands at `repl_loop` like the
above, but **leaves the data stack untouched**:

    > 1 2 quit
    > .s
    <2> 1 2  ok

That is Forth 2012: `QUIT ( -- ) ( R: i*x -- )` empties the *return* stack and
says nothing about the data stack — emptying that one is `ABORT`'s job. Neither
architecture's `forth_quit` writes DSP. Worth stating because `QUIT` sits beside
the full-reset paths in the source and reads like one of them.

**Interpreter error return** — an undefined word, a compile-only word used
while interpreting, a control-flow mismatch. In the line typed at the prompt
these return a status from `forth_interpret_line` rather than resetting, and
**deliberately leave the data stack alone**:

    > 1 2 nosuchword
    ? nosuchword
    > .s
    <2> 1 2  ok

That is intentional: the values you had are usually the ones you wanted, and
clearing them turns a typo into lost work. `.Lcf_longjmp` exists precisely as
the entry point that skips the compile-state restore for this reason. The return
stack goes back to where it was at *entry* to that `interpret_line`, and not to
`rp0`: at nesting depth those differ, and what is in between is a caller's, with its
frame of locals. See [Abort_Routes.md](Abort_Routes.md).

## Recoverable Errors (CATCH / THROW)

The resets above go all the way to the REPL. The Forth 2012 exception
wordset bounds that: `catch` snapshots both stack pointers (plus the input
source) in a frame on the return stack, and a `throw` — including `abort`,
which is `-1 throw` — restores to that frame instead of to `sp0`/`rp0`.
Guard-page faults are *not* throws, nor is an interpreter error in the line
typed at the prompt: they recover as described here. An interpreter error
inside an `evaluate` or a load is reported and then thrown as -260, and if
nothing catches that it is a full reset, which empties the data stack. Design
and safety rules (the `handler` chain, who clears it where):
[Exceptions.md](Exceptions.md).

## Startup Script Errors (Exit Non-Zero)

The recovery above returns to the interactive REPL, which is correct when a
human is at the keyboard. But a Forth file run as a utility (`basicforth
foo.fs` or `./foo.fs`) should *fail* on an error, not silently drop the user
into a prompt. So an error that occurs while the startup script is running
exits the process with a non-zero status instead, unless the session is
interactive.

A `script_running` flag (in `main.s`) is set around the user-script load and
cleared on clean completion. Both error channels honor it:

- **Line errors** — an undefined word or failed parse makes `INCLUDED` print
  `file:line: ? token` and return a non-zero code; `main.s` checks that return
  and exits 1 (see below).
- **Faults / `ABORT` / `QUIT`** — these recover through `repl_loop` as above,
  but a guard at the top of `repl_loop` sees `script_running` still set and
  does the same.

Both exit only if the session would not be interactive. `BASICFORTH_SESSION`
decides if it is set: `0` exits, `1` goes on. If it is unset, they exit when
stdin is not a terminal. Otherwise `script_running` is cleared and the REPL
starts, so that a broken file can be fixed in place.

For the fault path to work, `rp0` is initialized *before* the startup load,
so a fault during startup recovers onto a valid return stack. Errors while
loading `core.fs` are deliberately excluded — a broken bootstrap drops to the
REPL for debugging. See also `bye-code` in `docs/Language-Reference/Scripting.md`.

## Error Messages

| Error             | Source              | Message              |
|-------------------|---------------------|----------------------|
| Stack underflow   | Guard page (SIGSEGV)| `stack underflow`    |
| Stack overflow    | Guard page (SIGSEGV)| `stack overflow`     |
| Return stack overflow | SIGSEGV beside SP | `return stack overflow` |
| Bad address: fetch, store, `execute`, return | Any other SIGSEGV or SIGBUS in Forth code | `invalid memory address` |
| Code space full   | CHECK_CODE macro    | `code space full`    |
| Header space full | CHECK_HEADER macro  | `dictionary full`    |
| Data space full   | CHECK_DATA macro, `allot` | `data space full` |
| Over 1 MB of code | `;`                 | `definition too long: <name>` |
| String space full | `string_lay`        | `string space full`  |
| Word not found    | Outer interpreter   | `? <token>`          |
| Ctrl-C            | SIGINT, as a THROW  | `interrupted`        |

Ctrl-C is described in [Exceptions.md](Exceptions.md): unlike the guard pages
it goes through `throw`, so a program can catch it.

## Limitations

- **Guard pages are Linux-specific**.  A bare-metal port would need a
  different mechanism (e.g., explicit checks or MPU regions).
- **QEMU user-mode** emulates signals correctly for our use case, but
  behavior may differ from real hardware in edge cases. qemu-user 6.2 lets data be
  executed. Without `-R` its own memory can turn up at address 0; the Makefile
  passes it.
- **The underflow guard page is 64 KB** (8192 cells).  A single word
  cannot underflow by more than 8192 cells without going past the guard
  page.  What it reaches there may be memory in use, or `invalid memory address`.
- **A bad address that is mapped is no fault.** A store through a wrong pointer
  into memory the process owns goes ahead.
- **The four regions** use software checks and have no guard pages.

## Inspiration

This approach is used by production runtimes:

- **JVM**: guard pages for thread stack overflow detection
- **V8/SpiderMonkey**: guard pages for WebAssembly bounds checking
- **Go**: guard pages for goroutine stack overflow

See also BareMetalForth Lesson 37 (Memory Protection and JIT
Compilation) for background on ELF memory permissions, the NX bit, and
`READ_IMPLIES_EXEC`.
