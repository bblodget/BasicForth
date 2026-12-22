# BasicForth — Compiler

The compiler lets users define new words with `: NAME ... ;`.  In compile
mode, the outer interpreter emits native machine code into dictionary space
instead of executing words immediately.  This is the core of Forth's
extensibility — every user-defined word becomes a first-class citizen,
indistinguishable from built-in primitives.

## Subroutine Threaded Code (STC)

BasicForth uses STC — compiled words are sequences of native CALL (x86) or
BL (ARM64) instructions.  Each call targets the code address of the word
being compiled, unless the word only holds data (see
[below](#words-compiled-in-place)):

```
x86-64:                     ARM64:
  call forth_dup              stp x29, x30, [sp, #-16]!   (prolog)
  call forth_add              bl  forth_dup
  ret                         bl  forth_add
                              ldp x29, x30, [sp], #16     (epilog)
                              ret
```

ARM64 compiled words have a prolog/epilog to save and restore the link
register (X30), because BL overwrites it.  On x86, CALL pushes the return
address onto the hardware stack, so no prolog is needed.

### Instruction Sizes

| Architecture | CALL/BL | RET     | Number (immediate) | Patchable cell (CALL LIT + value) |
|--------------|---------|---------|--------------------|-----------------------------------|
| x86-64       | 5 bytes | 1 byte  | 11 or 17 bytes     | 13 bytes                          |
| ARM64        | 4 bytes | 4 bytes | 8 to 20 bytes      | 12 bytes                          |

A number compiles to an **immediate** — the value built into the instruction
stream, no call and no inline data. x86 uses 11 bytes when the value fits a
signed 32-bit immediate (smaller than the old idiom) and 17 otherwise; ARM64
needs one `MOVZ`, or one `MOVN` for a small negative, up to four moves for an
arbitrary 64-bit value, plus the push.

The `CALL LIT` + cell form remains where the cell is **storage** rather than a
value: `>body` reads it, `TO` writes it, `IS` patches a deferred word's xt, and
a `CREATE` body holds its data-field address there. `[']` and `POSTPONE` also
keep it, so `dis` can still name the word.

ARM64 prolog (STP) and epilog (LDP + RET) add 4 + 8 = 12 bytes of overhead
per compiled word.

## STATE Variable

The `state` variable (in `.data`) controls the outer interpreter's behavior:

| Value    | Mode        | Behavior                              |
|----------|-------------|---------------------------------------|
| 0        | Interpreting | Words execute, numbers push to stack |
| non-zero | Compiling    | Words are compiled, numbers become literals |

Only `:` sets state to compiling.  `;` and the error handler reset it to
interpreting.

## Compile-Mode Dispatch

When the outer interpreter finds a word (via FIND), the dispatch depends on
both STATE and the word's IMMEDIATE flag:

```
FIND returns ( xt flag ):
  flag == 0    not found        try NUMBER
  flag != 0    found:
    STATE == 0?                 EXECUTE (always, when interpreting)
    flag == 1  (IMMEDIATE)?     EXECUTE (even in compile mode)
    flag == -1 (normal)?        compile_word (compile a reference to xt)
```

For numbers:

```
NUMBER returns ( n true ):
  STATE == 0?     leave n on stack (interpreting)
  STATE != 0?     compile_literal_imm (build the value into an instruction)
```

## One Place That Compiles a Word: compile_word

Every reference to a word goes through `compile_word`, one routine per
architecture. It takes the xt and the word's dictionary header, reads the type
code from the header's Flags2 byte (see
[Defining_Words.md](Defining_Words.md)), and jumps through `compile_table`,
which holds one compile routine for each of the sixteen values the code can
have. A colon word, a primitive and an unassigned code compile as a plain call.

| Comes from | Header |
|---|---|
| the outer interpreter, a normal word while compiling | the one FIND matched |
| `postpone` of an immediate word | the one FIND matched |
| `postpone` of `s"`, `."` or `abort"` | none: `core.fs` compiles a call to the word's compiling half, by its xt |
| `postpone` of any other word | the one FIND matched, kept as a literal in front of a call to `(compile-name)` |
| `compile,` | none: it has only an xt |

`forth_find` leaves the header it matched in a register (RDX on x86-64, X1 on
ARM64) for its assembly callers. What the Forth word `find` returns is only
the xt and the flag. With no header, `compile_word` compiles a plain call,
which is right for any word. It never searches the dictionary for one.

These emit calls that are not references to a word, and use `compile_call`
directly: literals (`forth_lit`), `does>`, `s"` and `."`, `to`, the bodies
`defer` builds, locals, the primitives `of` and `endcase` lay down, and
`recurse`, whose target is always the open definition.

### Words Compiled in Place

A word that holds data has a small stub of code, which pushes the word's cell
or calls through it (see [Defining_Words.md](Defining_Words.md)). A compiled
reference does the stub's work itself and does not call it.

| Kind | Compiled code | x86-64 | ARM64 |
|---|---|---|---|
| constant | push its number, an immediate | 11 or 17 bytes | 8 to 20 bytes |
| `create`, `variable` | push the body's address, an immediate | 11 | 8 |
| value | load its cell, push that | 14 | 8 |
| deferred word | call through its cell | 6 | 8 |
| `does>` word | push the body's address, call the code after `does>` | 16 | 12 |

```
x86-64                               ARM64
  sub  $8,%r15                         adr x9, body           \ variable
  movq $body,(%r15)                    str x9, [x19,#-8]!

  mov  cell(%rip),%rax                 ldr x9, cell           \ value
  sub  $8,%r15                         str x9, [x19,#-8]!
  mov  %rax,(%r15)

  call *cell(%rip)                     ldr x9, cell           \ deferred word
                                       blr x9
```

- **Read when compiled:** a constant's number, a body's address and the address
  of the `does>` code. None of them changes once the word is complete.
- **Read when run:** a value's cell and a deferred word's, so `to` and `is`
  reach code that is already compiled.
- **The word itself is not touched.** Its stub is what `'`, `execute`,
  `compile,`, `>body`, `to` and `is` work on, and what runs at the prompt.
- **No record is kept** of what was compiled in place. `dis` finds the name by
  looking the address up.
- **ARM64 reach:** `ADR` and `LDR` of a label reach 1 MB. Both ends are in the
  dictionary, and the assembly stops with an error if that ever grows past it.

A reference to LATEST is always a call. `does>` can only change the word that is
LATEST, so any older word is settled and safe to compile in place. Inside a
definition LATEST is the definition itself, and `create` is refused until it
ends, so the case comes up only for code that sets `state` by hand.

### The Off Switch

`compile_word` compiles a plain call for everything when the flag at
`(optimize)` is false. It is on by default. `BASICFORTH_OPTIMIZE=0` in the
environment turns it off before `core.fs` loads, so the whole system is
compiled that way; any other value leaves it on. A change while running applies
to what is compiled after it. `make gates` runs the integration, lessons and
standard suites both ways.

## Defining a Word: `:` and `;`

### COLON (`:`)

When `:` executes, it:

1. Saves LATEST and HERE for error recovery
2. Parses the next word (the new word's name)
3. Aligns HERE to 8 bytes
4. Builds a dictionary header at HERE:
   - Link pointer (8 bytes) = current LATEST
   - Flags+len byte (1 byte) with F_HIDDEN set
   - Name, lowercased (N bytes)
   - Alignment padding to 8 bytes
   - Code pointer (8 bytes) = address where code will start
   - Code length placeholder (4 bytes, filled by `;`)
5. On ARM64: compiles the prolog (`STP X29, X30, [SP, #-16]!`)
6. Updates LATEST to the new entry
7. Sets STATE = compiling

The HIDDEN flag prevents the partially-defined word from being found by
FIND during its own definition.

### SEMICOLON (`;`) — IMMEDIATE

When `;` executes (it runs even in compile mode because it is IMMEDIATE):

1. Guards against use outside compile mode (no-op if STATE == 0)
2. Compiles the epilog:
   - x86: RET (1 byte)
   - ARM64: LDP + RET (8 bytes)
3. Calculates code length = HERE - code start
4. Writes code length to the placeholder reserved by `:`
5. Clears F_HIDDEN on the new entry (makes it findable)
6. Sets STATE = 0 (back to interpreting)

## Inline Literals: LIT

Numbers inside a definition are compiled as inline data using the LIT
primitive.  `compile_literal` emits a CALL/BL to `forth_lit` followed by
the 8-byte value:

```
x86-64 (13 bytes):          ARM64 (12 bytes):
  call forth_lit               bl  forth_lit
  .quad <value>                .quad <value>
```

At runtime, `forth_lit`:

- **x86**: pops the return address (which points to the inline value), reads
  the 8-byte value, pushes it to the data stack, then jumps past the value
  to continue execution.
- **ARM64**: reads the value from X30 (LR points past the BL to the inline
  data), pushes it, advances X30 by 8, and returns to the updated address.

`forth_lit` is marked F_HIDDEN in the dictionary so it cannot be called
directly from the REPL (which would crash, since there is no inline value
to read).

## Execution Token and TICK (`'`)

`'` (TICK) is IMMEDIATE and dual-mode:

- **Interpret mode**: parses the next word, looks it up, pushes its xt
  (code address) to the data stack.
- **Compile mode**: parses the next word at compile time and compiles its
  xt as an inline literal.  This is equivalent to standard Forth's `[']`.

Example:

```
' dup execute       \ interpret: push dup's xt, then execute it
: run-dup ' dup execute ;   \ compile: dup's xt compiled as literal
5 run-dup .         \ prints 5 (dup duplicated 5, then . printed one copy)
```

## Error Recovery

If an error occurs during compilation (e.g., an unknown word), the outer
interpreter:

1. Prints the error message (`? token`)
2. Resets STATE to 0 (interpreting)
3. Restores LATEST and HERE to the values saved by `:` before it started
   building the header

This per-definition rollback ensures that:

- The partial definition is fully discarded (LATEST and HERE rewind)
- Earlier completed definitions on the same line are preserved
- The user returns to a clean interpret-mode prompt

Example:

```
: FOO 42 ; : BAR typo
```

FOO completes successfully.  BAR hits `? typo`, rolls back BAR only.
FOO survives and is callable.

## RWX Segments

Compiled code lives in `dict_space` (`.bss`), which is normally not
executable.  The linker flag `ld -N` (OMAGIC) creates a binary where all
segments are RWX, allowing execution of compiled code.

A future improvement is to use `mprotect` at startup to add PROT_EXEC to
only the dict_space pages, leaving the rest of the binary properly
protected.  See BareMetalForth Lesson 37 for background on memory
protection and JIT compilation.

## I-Cache Flush (ARM64)

On ARM64, writing code to `dict_space` updates the data cache but not
the instruction cache.  Without an explicit flush, the CPU may execute
stale or zeroed instructions, causing intermittent "Illegal instruction"
crashes on real hardware (QEMU and x86-64 are unaffected).

`forth_semicolon` calls `platform_flush_icache` after compilation to
clean the D-cache and invalidate the I-cache for the compiled range.
See [Platform_Layer.md](Platform_Layer.md#i-cache-coherency-arm64) for
the full technical details.

## Dictionary Chain

The static dictionary includes these compiler-related entries:

| Entry          | Word        | Flags     | Purpose                        |
|----------------|-------------|-----------|--------------------------------|
| dict_lit       | lit         | HIDDEN    | Runtime literal (not callable) |
| dict_colon     | :           | (none)    | Start a new definition         |
| dict_semicolon | ;           | IMMEDIATE | End a definition               |
| dict_immediate | immediate   | (none)    | Mark latest word as immediate  |
| dict_tick      | '           | IMMEDIATE | Find xt / compile xt           |

These are chained after `dict_bye` at the end of the built-in dictionary.

## Compiler Variables

| Variable             | Purpose                                          |
|----------------------|--------------------------------------------------|
| `state`              | 0 = interpreting, non-zero = compiling           |
| `colon_code_len_addr`| Address of code_len field to fill when `;` runs  |
| `saved_latest`       | LATEST before current `:` (for error recovery)   |
| `saved_here`         | HERE before current `:` (for error recovery)     |
| `do_depth`           | how many DO loops are open                       |
| `leave_count`, `leave_stack` | the LEAVE branches waiting for their loop to end, at most 32 (`MAX_LEAVES`) |
| `locals_count`, `locals_names` | the locals this definition has declared  |
| `optimize`           | the off switch, `(optimize)` in Forth            |

### Saving and Restoring the Compiler's State

All of these except `optimize` sit in one block, `compiler_state` in
`core.s`. `compiler_state_save` copies it to a buffer of `COMPILER_STATE_SIZE`
bytes and `compiler_state_restore` copies it back, so that a definition can be
compiled inside another. Nothing calls them outside the unit tests.

The block is not everything. A nested definition also has to deal with:

- **LATEST.** The open header is LATEST with `F_HIDDEN` set. `build_header`
  refuses to start a definition while one is open, `;` clears the flag on
  LATEST, and `drop_partial_header` unlinks one hidden header, not two.
- **HERE.** The inner code lands in the middle of the outer code, which has to
  jump over it.
- **The data stack.** Open control flow is on it, as address and tag pairs
  between DSP and `colon_dsp`. It can stay there: a new `colon_dsp` below it
  hides it from the inner definition.
- **The recovery anchor.** `saved_latest` and `saved_here` are one global
  anchor and not a snapshot of the open definition. `;`, every prompt and
  `(restore-dict)` move it forward, so after an inner `;` it points inside the
  outer definition until the block is restored.
- **Source spans.** `cur_source_id` and `cur_line_off` say where the input is,
  and are stamped into a header as it is built. `src_finalize` fills in the
  length at the end of the line and stops at the first header that has one.
- **A load.** `incl_entry_latest` and `incl_entry_state` say what was open when
  the file began. `forth_included` keeps them in its own frame.
- **An error.** Every abort path resets the block for one definition, the
  outermost.
- **The capture log.** `(pend)`, `(cap-latest)` and `(cap-here)` in `core.fs`
  follow a typed group of lines, not a definition.
- **The locals frame.** `;` and `exit` compile the code that releases it from
  `locals_count`, so the inner definition starts from 0.

## Internal Helpers

These are not in the dictionary — they are called by the compiler
internally:

| Helper            | x86-64        | ARM64         | Purpose                    |
|-------------------|---------------|---------------|----------------------------|
| `compile_word`    | 5-17 bytes    | 4-20 bytes    | Compile a reference to a word, by its type |
| `compile_call`    | 5 bytes/call  | 4 bytes/call  | Emit CALL/BL at HERE       |
| `compile_ret`     | 1 byte        | 8 bytes       | Emit RET or LDP+RET epilog |
| `compile_literal_imm` | 11/17 bytes | 8-20 bytes | Build a value into an immediate — no call |
| `compile_literal` | 13 bytes      | 12 bytes      | Emit CALL LIT + 8-byte value (a PATCHABLE cell) |
| `compile_prolog`  | n/a           | 4 bytes       | Emit STP prolog (ARM64 only) |
