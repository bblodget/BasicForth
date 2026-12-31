# BasicForth — Compiler

The compiler lets users define new words with `: NAME ... ;`.  In compile
mode, the outer interpreter emits native machine code into the
[code region](#where-code-goes) instead of executing words immediately.  This is the core of Forth's
extensibility — every user-defined word becomes a first-class citizen,
indistinguishable from built-in primitives.

## Subroutine Threaded Code (STC)

BasicForth uses STC — compiled words are sequences of native CALL (x86) or
BL (ARM64) instructions.  Each call targets the code address of the word
being compiled:

```
x86-64:                     ARM64:
  call depth                  stp x29, x30, [sp, #-16]!   (prolog)
  call foo                    bl  depth
  <push 5>                    bl  foo
  ret                         <push 5>
                              ldp x29, x30, [sp], #16     (epilog)
                              ret
```

Not everything is a call. A word that only holds data is
[compiled in place](#words-compiled-in-place), and so is a short primitive such
as `negate` or `+`. Its own instructions are
[copied into the definition](#primitives-copied-in-place), or, for most, the compiler
lays down what does its work on [items in registers](#items-in-registers). A colon word made of a few
others is compiled as [what it is made of](#short-words-compiled-in-place).

A definition whose last word is a call ends in a jump to it instead, with no
return of its own (see [Tail Calls](#tail-calls)).

ARM64 compiled words have a prolog/epilog to save and restore the link
register (X30), because BL overwrites it.  On x86, CALL pushes the return
address onto the hardware stack, so no prolog is needed. A definition with no
call in it has nothing to save: see
[ARM64: No Saved Return Address Without a Call](#arm64-no-saved-return-address-without-a-call).

### Instruction Sizes

| Architecture | CALL/BL | RET     | Number (immediate) | Named cell (CALL LIT + value) |
|--------------|---------|---------|--------------------|-------------------------------|
| x86-64       | 5 bytes | 1 byte  | 13, 14 or 17 bytes | 13 bytes                      |
| ARM64        | 4 bytes | 4 bytes | 8 to 20 bytes      | 12 bytes                      |

A number compiles to an **immediate** — the value built into the instruction
stream, no call and no inline data. x86 uses 13 bytes for a value of 0 to
2^32-1, 14 for a negative one that fits a signed 32-bit immediate, and 17
otherwise; ARM64 needs one `MOVZ`, or one `MOVN` for a small negative, up to
four moves for an arbitrary 64-bit value, plus the push.

The `CALL LIT` + cell form is what `[']` and `POSTPONE` compile, so that `dis` can
read the xt or the header back out of the code and name the word. Nothing writes
such a cell. What `to`, `is` and `does>` write is data, outside the code (see "Data
Words" in [Defining_Words.md](Defining_Words.md)).

ARM64 prolog (STP) and epilog (LDP + RET) add 4 + 8 = 12 bytes of overhead
per compiled word, or 8 when the word ends in a jump. The bytes are there in a
definition with no call too, as NOPs.

### ARM64: No Saved Return Address Without a Call

The STP is there because a BL would overwrite X30. A definition with no BL in
it keeps its return address in X30 from start to finish, so it does not save
it. `:` cannot know that, and compiles the STP as always. `;` knows, and
`tail_no_frame` turns the STP and each LDP in front of a way out into a NOP:

```
: sq dup * ;                        : a2 a1 ;       \ a1 is not a short word
  nop                                 nop
  ldr xzr, [x19]        \ the probe   nop
  mul x20, x20, x20                   b   a1
  nop
  ret
```

The code keeps its length, so no branch in it moves and nothing that reads a
definition by offset changes.

It applies to a definition that is clean (F2_CLEAN, under
[Tail Calls](#tail-calls)) with the optimizations on. That leaves out any that calls
a word that might look for a return address. A `do` loop is no obstacle: what it saves goes on the
return stack and comes off again, and nothing in the loop looks below it.

A definition with `>r` `r>` `r@` `2>r` `2r>` or `2r@` is not clean, but it can do without the pair too
if they stay with what it has put there itself. The compiler
[counts that](#what-is-on-the-return-stack), and `tail_unclean` is `UNCLEAN_RS` as long as

- nothing else made the definition unclean;
- none of the six takes or reads more than is there (`rs_count`);
- nothing is left there at any `exit` or at `;` (`compile_return`), and all paths that meet agree on
  how much it is (`rs_lost`).

So `: mix >r 1+ r> + ;` has no pair, and `: q r> drop ;` and `: t >r ;` have theirs.

Whether a call is left is read from the code itself, after the tail calls are
jumps. One BL or BLR anywhere in the definition, however it got there, keeps
the pair. So does a second STP (the code after `does>`), and so does finding a
different number of LDPs than were compiled, which would mean one of them is
not an instruction. The text of a string is not in the code at all.

On the Pi 400 three words that each call the next, and do nothing else, went from
9.7 ns to between 3.0 and 3.4 ns, and `matrix` and `mandel` to 0.92 of their
time.

## STATE Variable

The `state` variable (in `.bss`, at the start of `compiler_state`) controls the
outer interpreter's behavior:

| Value    | Mode        | Behavior                              |
|----------|-------------|---------------------------------------|
| 0        | Interpreting | Words execute, numbers push to stack |
| non-zero | Compiling    | Words are compiled, numbers become literals |

`:` and `:noname` set state to compiling, and so does `]` inside a definition.
`;`, `[` and the error handler reset it to interpreting.

## Compile-Mode Dispatch

When the outer interpreter finds a word (via FIND), the dispatch depends on
both STATE and the word's IMMEDIATE and compile-only flags:

```
FIND returns ( xt flag ):
  flag == 0    not found        try NUMBER
  flag != 0    found:
    STATE == 0?                 EXECUTE, but a compile-only word (flag 2 or -2) is refused
    flag == 1 or 2 (IMMEDIATE)? EXECUTE (even in compile mode)
    flag == -1 or -2?           compile_ref (compile a reference to xt)
```

For numbers:

```
NUMBER returns ( n true ):
  STATE == 0?     leave n on stack (interpreting)
  STATE != 0?     compile_number (the number waits for the next word)
```

A number is compiled when something needs it to be: see
[Waiting Items](#waiting-items).

## One Place That Compiles a Word: compile_word

Every reference to a word goes through `compile_word`, one routine per
architecture. It is `compile_ref`, which the outer interpreter calls, followed by
writing out whatever that left [waiting](#waiting-items). It takes the xt and the word's dictionary header, reads the type
code from the header's Flags2 byte (see
[Defining_Words.md](Defining_Words.md)), and jumps through `compile_table`,
which holds one compile routine for each of the sixteen values the code can
have. A colon word and an unassigned code compile as a plain call, which may
become a jump at the end of the definition (see [Tail Calls](#tail-calls)), unless it is
a [short word](#short-words-compiled-in-place). So
does a primitive, unless one of the forms below applies to it.

| Comes from | Header |
|---|---|
| the outer interpreter, a normal word while compiling | the one FIND matched |
| `postpone` of an immediate word | the one FIND matched |
| `postpone` of `s"`, `s\"`, `."` or `abort"` | none: `core.fs` compiles a call to the word's compiling half, by its xt |
| `postpone` of any other word | the one FIND matched, kept as a literal in front of a call to `(compile-name)` |
| `compile,` | none: it has only an xt |

`forth_find` leaves the header it matched in a register (RDX on x86-64, X1 on
ARM64) for its assembly callers. What the Forth word `find` returns is only
the xt and the flag. With no header, `compile_word` compiles a plain call,
which is right for any word. It never searches the dictionary for one.

These emit calls that are not references to a word, and use `compile_call` or
`compile_call_tail` directly: literals (`forth_lit`), `does>`, the `type` of `."`, `to`,
what an uninitialized deferred word runs, and
`recurse`, whose target is always the open definition.

### Words Compiled in Place

A word that holds data has a small stub of code, which works on the two cells of
the word's record (see [Defining_Words.md](Defining_Words.md)). A compiled
reference does the stub's work itself and does not call it. It finds the record
as everything else does, by the address in front of the word's code.

| Kind | Compiled code | x86-64 | ARM64 |
|---|---|---|---|
| constant | push its number, an immediate | 13, 14 or 17 bytes | 8 to 20 bytes |
| `create`, `variable` | push the body's address, an immediate | 13 | 12 |
| value | load its cell, push that | 14 | 12 |
| deferred word | call through its cell | 6 | 12 |
| `does>` word | push the body's address, call the code after `does>`. If that is short there is [no call](#the-code-after-does) | 18 | 16 |

```
x86-64                               ARM64
  sub  $8,%r15                         str  x20, [x19,#-8]!   \ variable
  mov  %r14,(%r15)                     adrp x20, body's page
  mov  $body,%r14d                     add  x20, x20, #offset

  sub  $8,%r15                         str  x20, [x19,#-8]!   \ value
  mov  %r14,(%r15)                     adrp x10, cell's page
  mov  cell(%rip),%r14                 ldr  x20, [x10,#offset]

  call *cell(%rip)                     adrp x10, cell's page  \ deferred word
                                       ldr  x9, [x10,#offset]
                                       blr  x9
```

- **Read when compiled:** a constant's number, a body's address and the address
  of the `does>` code. They are cells of the record that nothing changes once the
  word is complete.
- **Read when run:** a value's cell and a deferred word's, so `to` and `is`
  reach code that is already compiled.
- **The word itself is not touched.** Its stub is what `'`, `execute`,
  `compile,`, `>body`, `to` and `is` work on, and what runs at the prompt.
- **No record is kept** of what was compiled in place. `dis` finds the name by
  looking the address up.
- **ARM64 reach:** the data is in another region than the code, up to 132 MB away,
  and `ADR` and `LDR` of a label reach 1 MB. So `ADRP` gives the address of the
  4 KB page the data is in, and the load or the store that follows has the rest in
  its own offset, if that is a multiple of what it loads. If it is not, an `ADD`
  comes between. An address that is itself what is pushed takes the `ADD` too.

A reference to LATEST is always a call. `does>` can only change the word that is
LATEST, so any older word is settled and safe to compile in place. Inside a
definition LATEST is the definition itself, and `create` is refused until it
ends, so the case comes up only for code that sets `state` by hand.

A constant's number and a body's address wait like a number that was typed, and so does
the body's address of a `does>` word that is not called, so
the shapes above are what they compile to when the next word has no use for
them.

### Primitives Copied in Place

A reference to a short primitive compiles as the primitive's own instructions,
without the return. `s>d um*` inside a definition is these, and no call:

```
x86-64                               ARM64
  mov  (%r15),%rax     \ s>d           ldr   xzr, [x19]        \ s>d
  sub  $8,%r15                         str   x20, [x19, #-8]!
  mov  %r14,(%r15)                     asr   x20, x20, #63
  sar  $63,%r14                        ldr   x9, [x19]         \ um*
  mov  %r14,%rax       \ um*           mul   x10, x9, x20
  mulq (%r15)                          umulh x20, x9, x20
  mov  %rax,(%r15)                     str   x10, [x19]
  mov  %rdx,%r14
```

Most of the words below take their operands from
[registers](#items-in-registers) and have a shape that depends on where those are. A
copy is what these are:

- `s>d` `um*` `m*` `2>r` `2r>` `2r@`, and `pick` when the number on top is not known;
- `r>` and `r@`, when [nothing that `>r` took is held](#items-on-the-return-stack).

The bytes come from the primitive itself, in the running binary. There is no
second version of it to keep in step, so a copy does what a call does, down to
the item it reads first and the `stack underflow` that ends in.

A push that follows a pop stays: nothing is taken out between two copies. A copy may be
without its probe, where the items are known to be there
([Probes Left Out](#probes-left-out)): the `um*` above is.

These are marked as ones that may be copied, 65 of them, the same on both architectures:

| Group | Words |
|---|---|
| stack | `dup` `?dup` `drop` `swap` `over` `rot` `-rot` `nip` `tuck` `2dup` `2drop` `pick` |
| arithmetic | `+` `-` `*` `negate` `abs` `1+` `1-` `2*` `2/` `cells` `cell+` `min` `max` `s>d` `um*` `m*` |
| bits | `and` `or` `xor` `invert` `lshift` `rshift` |
| comparison | `=` `<>` `<` `>` `<=` `>=` `u<` `u>` `u<=` `u>=` `0=` `0<>` `0<` `0>` |
| memory | `@` `!` `+!` `2@` `2!` `c@` `c!` `w@` `w!` `l@` `l!` |
| return stack | `>r` `r>` `r@` `2>r` `2r>` `2r@` |

**Which primitives can be.** One whose code means the same at another address and
without a return address under it: straight through from its first instruction to
a single return at the end, with no call, no jump, no address of a variable or of
another routine, and no use of the return stack.

`?dup` has a jump, to its own return, and may be copied too. In a copy the jump goes to what is
behind it. That is a place where a branch lands, and the count of
[items known to be there](#probes-left-out) goes on with the fewer of the two ways.

**The return stack words are the exception.** When `>r` is called, its own return
address is on the return stack in front of the caller's items. When it is copied
there is none. On ARM64 that makes no difference, since the address is in X30, and
the routines are copied as they are. On x86-64 each of the six has a second form
for a definition, written by hand and laid down behind the routine:

```
forth_to_r:                          .Lforth_to_r_form:
    pop  %rax                            push %r14
    push %r14                            DROPN 1
    push %rax                        .Lforth_to_r_form_end:
    DROPN 1                              ret
    ret
```

`DEFWORD` says `COPY_FORM` for these, and the header holds how far into the routine
the form starts. A definition that uses one of them is still
[not clean](#which-callees-are-safe): what they take may be its return address.

**The mark is a length.** A primitive's `DEFWORD` has `COPY` in it, and a label
stands in front of its `ret`:

```
DEFWORD dict_dup, "dup", forth_dup, 0, 0, F2_PURE, K_DUP, 1, COPY, 1, 1, P_FIRST
forth_dup:
    ...
.Lforth_dup_end:
    ret
```

The assembler works out the distance from the first instruction to that label and
`DEFWORD` keeps it in the header (see [Dictionary.md](Dictionary.md)). It is the
number of bytes `copy_word` copies. In a primitive without the mark it is 0. What
follows `COPY` is for
[leaving out the probe](#probes-left-out).

**A copy is the last resort.** A primitive is folded if all its operands are known.
If it has a [`K_` code](#one-known-operand) it works on
[items in registers](#items-in-registers), and a comparison
[waits for a branch](#a-comparison-and-its-branch). Only what would then be a
call is copied, and what waits is written out in front of it.

**The limit is `COPY_MAX`,** 24 bytes: six instructions on ARM64. All the words
above fit in it on both architectures, so the same words are copied on both. It
is also how much room `copy_word` asks for, so running out of code space
stops it before it has written anything.

**These stay calls:**

- a primitive that is not marked, because it loops, branches, calls, traps, or
  uses an address: `/mod` `depth` `base` `popcount` `execute` `>body` `type`;
- a reference with no header, from `compile,`;
- a reference to LATEST;
- the calls the compiler lays down itself, such as the `type` of `."`.

**At the end of a definition** a copy is not a call, so there is nothing to turn
into a jump. The code pointer has moved past `tail_end`, and the definition ends in a return.
It leaves the definition [clean](#which-callees-are-safe) or not, as the call would.

**No record is kept** of what was copied. `dis` finds the name by comparing the
bytes with the primitives (see [Disassembler.md](Disassembler.md)).

**A fault or a Ctrl-C** inside a copy is one inside the definition. The handlers
recover both from wherever they happen, so nothing here is special to them.

`tests/check_copied_primitives.py` reads the machine code of both `core.s` files
and fails the integration suite if a marked primitive could not be copied, if its
label is not at its return, if it is over the limit, or if the architectures mark
different words. It fails as well for a primitive that could be copied and is not
marked, unless the script's own list gives a reason. It also works out what
each one needs on the stack, what it leaves and where its probe is, and compares that
with the header.

### Probes Left Out

A word that touches no memory reads the deepest item it needs, to fault if that is
missing (see [Core_Primitives.md](Core_Primitives.md#the-top-item-is-in-a-register)).
`negate negate negate` would do that three times, and only the first can ever fault. The
compiler keeps a count of the items that are known to be on the stack, and leaves out a
probe for one of them:

```
x86-64                               ARM64
  mov  (%r15),%rax                     ldr xzr, [x19]         \ negate negate negate
  neg  %r14                            neg x20, x20
  neg  %r14                            neg x20, x20
  neg  %r14                            neg x20, x20
```

**The count** goes up and down as the code is laid down (`depth_step`). For an
instruction sequence that needs `need` items and leaves `net` more:

    known = max(known, need) + net

If it ran, `need` items were there: its probe saw to that, or a load it cannot do
without. The probe is left out if `known` was no less than `need` already.

| After | Known |
|---|---|
| the start of a definition, a call, `exit`, `then`, `else`, `begin`, `do`, `loop` and all else a branch lands on | 0 |
| `dup` there | 2, with a probe |
| `5`, `v @`, a value, `i`, `i cells`, `i @`, a local | one more |
| `+` | at least 1 |
| `if`, `while`, `until`, where they do not jump | one less, or two less with a comparison of two items |
| `of`, where it does not jump | two less |

**A probe is laid down where its word stands,** also when the items of a block are
in registers and the word itself lays down nothing. It reads the cell that the deepest item
needed is in, by where DSP is at that place. In front of an `if` that takes the only item
that waits, and for a `drop` with nothing on top of it, the load of the new top is that read.

A place where a branch lands is a fresh start, also when both ways there have the items.
So in `dup 0< if negate then 1+` the `negate` has no probe and the `1+` has one.

**It cannot be left standing by mistake.** The count (`depth_known`) comes with the
place where it holds (`depth_at`), and is good only while the code pointer is there.
Whatever lays down code and knows nothing of the count moves the code pointer, and
that ends it. So a call and a jump need do nothing. An emitter that does know says
what its code needs and leaves in front of it (`DEPTH`), and that it is laid down
after it (`DEPTH_MARK`). What ends the count without laying down code says so:

- `TAIL_FLOW`, at each place a branch starts or lands;
- `TAIL_BY_HAND`, `compile_word`, and the interpreter when a word has run while a
  definition is open. A program may take the code pointer for a place to branch to. The
  words marked `F2_WAITS` are the compiler's own and do no such thing, and neither does
  `j`;
- the start of each line, unless it is the next line of a file.

**These keep the count:** copied primitives, numbers and addresses, the
[short forms](#one-known-operand), a comparison kept as its flag, `if` `while` `until` `of`,
a value, `i`, `j`, and a local read or written.

**In a copied primitive** the last three arguments of its `DEFWORD` are `need`, `net`
and where the probe is. On ARM64 it is the first instruction (`P_FIRST`) in all 50 that
have one, and the copy starts after it. The other 15 are those of the last row below, and
`nip`, whose one instruction reads the second item and moves X19. On x86-64 the probe is
the first instruction or the last, so the copy starts later or ends sooner, or it is
among the others and stays:

| x86-64 | Words | |
|---|---|---|
| `P_FIRST` | `dup` `?dup` `swap` `over` `rot` `-rot` `nip` `tuck` `2dup` `pick` `negate` `abs` `1+` `1-` `2*` `2/` `cells` `cell+` `invert` `s>d` `um*` `m*` `0=` `0<>` `0<` `0>` `@` `c@` `w@` `l@` `2@` | 31 |
| `P_LAST` | `+` `*` `and` `or` `xor` `=` `<>` `<` `>` `<=` `>=` `u<` `u>` `u<=` `u>=` | 15 |
| `P_KEPT` | `-` `min` `max` `lshift` `rshift`: it is among the others, and stays | 5 |
| none | `drop` `2drop` `!` `c!` `w!` `l!` `+!` `2!` and the six on the return stack, whose own loads do it or which take nothing | 14 |

**A stack underflow is reported as before:** by the word that finds too few items, before
it has changed any. `tests/probe_cases.py` generates definitions for the integration
suite that run each copied primitive and each emitter with every number of items that is
too few, some from the caller and the others from the definition, and with just enough.

### Short Words Compiled in Place

A colon word that is made of no more than eight numbers and words is not called. What
it is made of is compiled where the call would be, as if it had been typed there:

```
: descale 12 rshift ;   : fx* * descale ;   : area fx* 1+ ;

area on x86-64                       area on ARM64, between the two NOPs
  mov  8(%r15),%rax                    ldr xzr, [x19, #8]     \ *
  imul (%r15),%r14                     ldr x1, [x19], #8
                                       mul x20, x1, x20
  shr  $12,%r14                        lsr x20, x20, #12      \ 12 rshift
  add  $1,%r14                         add x20, x20, #1       \ 1+
  add  $8,%r15
```

It is the same code as `* 12 rshift 1+` gives. Whatever the compiler does with one word
and the next, it does across the edge of a short word too: `3 sq` compiles the number 9,
`: small? 5 < ;` and `small? if` one compare and one jump, and the count of
[items known to be there](#probes-left-out) goes on. No bytes are copied, so there is
nothing to relocate.

**The list.** While a definition is open, the outer interpreter notes each number and
each reference to a word that it compiles (`body_number`, `body_ref`). `;` keeps the list
in the header region, right behind the header, if the word qualifies (`body_keep`, and
[Dictionary.md](Dictionary.md#what-a-short-word-is-made-of) for how it is laid out). It
is given back with the header, by a `marker`, an error or the end of a session.
`body_replay` compiles it, item by item, through `compile_number` and `compile_ref`.

**Which words qualify:**

- **at most `INLINE_MAX` items,** 8, in `src/config.inc`. An item is a number or a word.
  A short word in the definition gives the list its own items and not itself, so the limit
  counts what is really laid down, and a list never leads to another. A word that is not
  short is one item, a call. No items at all is a short word too, and compiles to nothing;
- **nothing else in it.** An immediate word ends the list for good, and so do a local and
  code laid down by a program. That leaves out `if` and all control flow, `exit`,
  `recurse`, `i`, strings, `[char]`, `[']`, `to`, `is`, `literal`, `postpone`, `does>` and
  `[`. Comments are allowed;
- **it is [clean](#which-callees-are-safe).** A word that returns past its caller has to find
  that caller there. That leaves out the return stack words, `execute`, a deferred word,
  and any word that calls one that is not clean.

A `:noname` and a deferred word have no list. A word with a `does>` has one of the
[code after it](#the-code-after-does).

**There is no table of what is not allowed.** `:` starts an empty list, and
`body_count` is -1 at any other time. It becomes -1, which is for good, when the
interpreter runs an immediate word other than `(` `\` and `;`, when there are too many
items, and when the code pointer is not where the last item left it (`body_at`). So code
that came from anywhere else rules the word out. `does>` alone starts a list again.

**These stay calls:**

- a word that became `immediate` after its `;`, when it is postponed;
- a reference with no header, from `compile,`, and one to LATEST;
- everything with [the switch](#the-off-switch) off. The list is kept then as well, so that
  a word compiled with it off can be compiled in place later.

**The word itself is as it was.** It has its own code, and `'`, `execute`, `see` and the
prompt use that. The list holds the headers of the words that were found when it was
made, so redefining one of them changes nothing. A word with `[ ]` in it is always called,
which is how to have a call where one is wanted.

**No record is kept** of what was compiled in place. `dis` shows the instructions and
cannot name the word they came from.

On the laptop `mandel` takes about 0.49 of the time it takes with calls and `cd16sim` 0.59,
and `core.fs` is 86 KB of code on x86-64 where calls would make it 81 KB.

### The Code After does>

The code that a defining word has after its `does>` is compiled in place too, in a
reference to a child, if it is as short as a short word. The address of the child's body
waits, as that of a `create`d word does, and what the code is made of follows it:

```
: mask ( n <name> -- )  create ,  does> @ and ;     $FF mask &lo
: low? ( n -- f )  &lo 5 < ;

low? on x86-64, up to the compare    low? on ARM64, behind the NOP
  mov  0x53f0e19(%rip),%rsi            adrp x10, 0x585c000      \ &lo
                                       ldr  x1, [x10, #2000]
  mov  (%r15),%rax                     ldr  xzr, [x19]          \ and
  and  %rsi,%r14                       and  x20, x20, x1
```

The address went into the load that `@` is. It goes into whatever can take it, so for
`: array create cells allot does> swap cells + ;` and `10 array a` all of `3 a @` is one
load from `a + 24`. A child with nothing after its `does>` is its address and no more.

**The list is the defining word's.** `does>` starts a new one, of the code after it
(`body_does`), and `;` keeps that behind the header of the defining word, marked
`BODY_DOES` and not `BODY_KEPT`, so a reference to the defining word itself is a call. A
`marker`, an error or the end of a session gives it back with that header. No child can be
left without it: a child is always newer than the word whose `does>` it has.

**How a child finds it.** The child's record has the address of the code after the
`does>`. `does_of` goes down the dictionary from the child to the newest word whose code
starts at or below that address, which is the word it is in, since code is laid in order.
`tail_judge` needs that word [as well](#which-callees-are-safe), so `compile_does_ref` goes
by what it found. The child is read when the reference to it is compiled, so the code is
that of the last `does>` that changed it.

**Which code qualifies.** The rules are those of a short word, for what is after the
`does>`: at most `INLINE_MAX` items, without the address; nothing else in it; and clean.
What is in front of the `does>` can be anything. If something there is not clean, that
does not count (`body_does` makes `tail_unclean` 2, and only what comes later makes it 1
again).

**These stay calls,** besides those of a short word:

- **A child of a word with more than one `does>`,** whichever of them it has. The second
  one ends the list for good.
- **A child that is `immediate`,** when it is postponed.

A `:noname` with a `does>` has a header, so its children are compiled in place like any
other's. `does>` is compile-only and cannot be typed at the prompt.

**A child in a short word** gives the list its address and the items of its `does>`, each
of them one item, so the limit counts what is laid down here too. The address is the
header of the child with `BODY_ADDRESS` added. A child that is called is one item, its
header. The same goes for a child in the code after another `does>`.

**The child itself is as it was.** `'`, `execute`, `>body`, `see` and the prompt use its
own stub, which goes on to the one copy of the code in the defining word.

### The Off Switch

`compile_word` compiles a plain call for everything when the flag at
`(optimize)` is false. Nothing waits, no primitive is copied, no short word or code after a
`does>` is compiled in place, no probe is left out,
and every definition ends in a return. It is on by default. `BASICFORTH_OPTIMIZE=0` in the environment turns it off before
`core.fs` loads, so the whole system is compiled that way; any other value
leaves it on. `optimize` changes it while running, for what is compiled after it.
`make gates` runs the integration, lessons and standard suites both ways.

## Waiting Items

A number is not compiled when the compiler meets it. It waits, so that the next
word can use it. A comparison waits too, and so does [the index of a
loop](#the-index-of-a-loop). The items that were on the stack already, and the
results of the words that work on them, are in the same queue: see
[Items in Registers](#items-in-registers). Four things can come of that beside:

- **Folding.** `1024 4 *` compiles one number, 4096.
- **One known operand.** `4 +` compiles one add that holds the 4, and `v @` one
  load that holds the address of `v`. There is no push and no call.
- **A comparison and its branch.** `5 < if` compiles one compare and one jump, and
  no flag.
- **The index taken from its registers.** `i @` compiles one load, with no push of `i`,
  and `8 +loop` one add. `i cells` and `arr i cells +` compile nothing, and the load or
  store after them has it all in its address.

If the next word can use none of it, what waits is written out: the stack is what it would
have been.

What waits is a queue of up to eight items (`wait_items`), oldest first. (What
`>r` has taken [waits beside it](#items-on-the-return-stack).) Each is a value and a type:

| Type | From | Pushed as |
|---|---|---|
| `WAIT_NUMBER` | a number, `[char]`, `literal`, a constant, the address and the length of a string | an immediate |
| `WAIT_ADDRESS` | a `create`d word or variable, the cell that `to` or `is` writes | an immediate on x86-64, `ADRP` and `ADD` on ARM64 |
| `WAIT_REG` | what a word worked out, or the old top of the stack | the register, and what is to be added to it |
| `WAIT_CELL` | an item that was on the stack in front of all of them | the cell |
| `WAIT_INDEX` | `i`, and `i` with a [scale and an offset](#a-scale-and-an-offset) | the sum of the two registers of the innermost loop, times the scale, plus the offset |

The value of a `WAIT_INDEX` is its offset. Its type has the scale in bits 4 and 5, as a
power of 2, and bit 0 set if the offset is an address. For a plain `i` all of that is 0.

A comparison is no item. Its `K_` code
is in `wait_compare`, and its operands are the newest one or two items in the queue.

The answer to a fold is an address if one of its inputs was and the answer is
still inside the dictionary, so `buf 16 +` is an address and `end buf -` a number.

### When Items Are Written Out

`wait_flush` writes out everything that waits: [each item goes to its
place](#writing-out). **It runs before
anything that could tell the difference:** a call, a branch, a place where a branch
lands, a deferred word, any immediate word, and the end of
the line. A value is none of them: it is the `@` of its cell. Nor is a [local](#locals). The queue is
empty whenever anything but the interpreter's own loop runs, so a program that looks at the
code pointer, or lays down code, sees what it would have seen without a queue.

The end of a line in a file is no such place: nothing runs between it and the
next one. A block goes on there, and a definition compiles the same however it is broken into
lines. `walk_lines` has everything written out behind the last line, or the one with an error in
it. A line that is typed, and the text of an `evaluate`, end with it.

| Where | What it covers |
|---|---|
| the outer interpreter, before an immediate word | `[` `;` `exit` `else` `then` `begin` `do` `loop` `leave` `unloop` `j` `does>` `recurse` `[']`, `."`, `abort"`, and every immediate word of a program's |
| the outer interpreter, at the end of a line, but not of one in a file | what runs between lines |
| `compile_ref` | calls, copied primitives, deferred words, `does>` words that are called. Not a short word or the code after a `does>`: what it is made of comes through here itself |
| `compile_word` | `postpone` and `compile,`, which leave nothing waiting |

Nineteen immediate words are exceptions, marked `F2_WAITS` in the header (Flags2 bit
7). `if` `while` and `until` [take a comparison](#a-comparison-and-its-branch) or a [`?dup`](#dup-and-a-test) and
write out anything else. `+loop` [takes a number](#the-index-of-a-loop) and does the same.
`loop` and `+loop` first see if [the loop can keep its items in
registers](#items-carried-round-a-loop), and then nothing is written out until it is over.
`;` first sees if [the definition can do without a frame](#locals-without-a-frame) in the
same way, and has what is left written out.
`do` and `?do` [take the limit and the start](#the-bounds-of-a-loop), and write out the rest.
`i` joins the queue. `{:` [takes its arguments](#locals) and leaves the rest waiting. `of` compiles `over = if drop` as if
it were typed. `literal` `[char]` `to` `is` `s"` `s\"` `c"` `case` `(` and `\`
either add an item or have nothing to do with the code, so `5 ( five ) +` is still
one add. While the interpreter runs one of them, `wait_direct` is true. When a program runs one
instead, `: lit, postpone literal ;`, `wait_direct` is false and the word writes
its item out before it returns (`wait_settle`), since the program's code runs next.

**Giving up a definition forgets what waits.** `tail_reset` clears the queue, and
so does the fault handler. A THROW that is caught inside an open definition
writes it out instead, because that definition may go on. After a Ctrl-C it is
forgotten there too, since that can arrive at any instruction.

### Folding

A primitive marked `F2_PURE` (Flags2 bit 6) depends on nothing but its inputs and
cannot trap. When all its inputs are waiting, `known_fold` puts them on the data
stack, **calls the primitive**, and queues what it leaves. The compiler has no
arithmetic of its own, so the answer cannot differ from what the call gives. The index of a
loop waits and is not known, so nothing is folded with one. What `cells` or `4 +` does to an
index that waits is a change of [its scale or its offset](#a-scale-and-an-offset).

| Group | Words |
|---|---|
| stack | `dup` `?dup` `drop` `swap` `over` `rot` `-rot` `nip` `tuck` `2dup` `2drop` |
| arithmetic | `+` `-` `*` `negate` `abs` `1+` `1-` `2*` `2/` `cells` `cell+` `min` `max` `s>d` `um*` `m*` |
| bits | `and` `or` `xor` `invert` `lshift` `rshift` `popcount` |
| comparison | `=` `<>` `<` `>` `<=` `>=` `u<` `u>` `u<=` `u>=` `0=` `0<>` `0<` `0>` |

Division is not folded, whatever the operands. Only primitives can carry the flag. A
[short word](#short-words-compiled-in-place) made of them, such as `char+`, is folded as they
are.

### One Known Operand

A primitive with a `K_` code has a short form for when its top operand is known.
`known_table` holds a routine for each code, and the codes are the same on both
architectures. The same routines take operands of
[every kind](#items-in-registers), and the table shows what they come to with the other
operands on the stack. The codes from `K_DUP` on are those of the stack words.

| Words | x86-64 | ARM64 |
|---|---|---|
| `+` `-` `and` `or` `xor` | a probe, and one instruction on R14 | a probe, and one instruction on X20 |
| `*` | a probe, and `imul` | a probe, `MOV` and `MUL` |
| `lshift` `rshift` | a probe, and one shift, the count modulo 64 | a probe, and one shift |
| `=` `<>` `<` `>` `<=` `>=` `u<` `u>` `u<=` `u>=`, when the flag is kept | a probe, compare, `setcc`, `movzbl`, `neg` | a probe, `CMP` and `CSETM` |
| `@` `c@` `w@` `l@` | a push, and a load | address, a push, load |
| `!` `c!` `w!` `l!` | a probe, store, pop | a probe, address, store, pop |
| `+!` | a probe, one add to memory, pop | a probe, address, load, add, store, pop |
| `2@` | two loads, a push of both | address, `LDP`, a push of both |
| `2!` | a probe, a load of the second, two stores, pop two | a probe, a load of the second, address, `STP`, pop two |
| `pick`, up to 4094 on x86-64 and 4095 on ARM64 | a probe, a push, and a load | a probe, a push, and a load |

The top item is in a register, so a word that only changes it needs no memory. The
probe is a load of the deepest cell the word needs, its value not used, there for the
fault it ends in when the item is missing (see
[Core_Primitives.md](Core_Primitives.md#the-top-item-is-in-a-register)). It is
[left out](#probes-left-out) if the item is known to be there.

With the value known as well, `5 v !` pops nothing: it is one instruction on
x86-64. A 0 on ARM64 is stored from `XZR`, with no register to load. `9 to b` compiles as
`9 v !` does.

```
x86-64                               ARM64
  mov  (%r15),%rax                     ldr xzr, [x19]         \ 4 +
  add  $4,%r14                         add x20, x20, #4

  sub  $8,%r15                         adrp x10, v's page     \ v @
  mov  %r14,(%r15)                     str  x20, [x19,#-8]!
  mov  v(%rip),%r14                    ldr  x20, [x10,#offset]

  movq $5,v(%rip)                      mov  x9, #5            \ 5 v !
                                       adrp x10, v's page
                                       str  x9, [x10,#offset]
```

- **The stack is touched as the primitive touches it.** A short form reads or
  writes the deepest item the primitive would, so too few items still end in
  `stack underflow`. `0 +` and `0 lshift` compile their instruction for that
  reason, though it changes nothing.
- **Immediates on x86-64** are 8 bits if the number fits, then 32, both signed.
  A wider number is built in RAX, or in RCX to be stored or compared with.
- **Immediates on ARM64** depend on the instruction. An add, a subtract or a
  compare takes 12 bits, or 12 bits times 4096, of either sign: a negative number
  uses the opposite instruction. `and`, `or` and `xor` take a single run of
  ones, such as 255 or 4080 or -8. Anything else is built in X10.
- **Addresses** are relative to the instruction when they are in reach: 2 GB on
  x86-64, 4 GB on ARM64. A number may be used as an address, and an address the
  system gave, from `allocate`, is out of reach. Those are built in a register.
  On ARM64 that is an `ADRP`, and the load or the store has the rest of the address
  in its offset, which counts in units of what it moves. An address that is no multiple of that
  takes an `ADD` in between.
- **It is not the last call.** `foo 4 +` ends in an add, the code pointer has moved past
  `tail_end`, and the definition ends in a return.

A primitive's `DEFWORD` says all of this in three arguments: the flags, the `K_`
code and, for a pure one, the number of inputs.
`tests/check_known_primitives.py` reads both `core.s` files and fails the
integration suite if a primitive with `F2_PURE` does anything but work on the data
stack, if one that could have the flag does not, if the number of inputs is
wrong, or if the architectures differ.

### A Comparison and Its Branch

`=` `<>` `<` `>` `<=` `>=` `u<` `u>` `u<=` `u>=` and the zero tests `0=` `0<>` `0<` `0>`
wait when they are met, unless every operand is known and the answer can be
folded. If the next word is `if`, `while` or `until`, `compile_test` compiles the
two as one: a compare, and a jump taken when the comparison is false.

```
x86-64                               ARM64
  cmp  $5,%r14                         cmp x20, #5            \ 5 < if
  mov  (%r15),%r14                     ldr x20, [x19], #8
  lea  8(%r15),%r15                    b.ge ...
  jge  ...

  cmp  %r14,(%r15)                     ldr x1, [x19]          \ < if
  mov  8(%r15),%r14                    cmp x1, x20
  lea  16(%r15),%r15                   ldp xzr, x20, [x19], #16
  jge  ...                             b.ge ...

  test %r14,%r14                       cmp x20, #0            \ 0= if
  mov  (%r15),%r14                     ldr x20, [x19], #8
  lea  8(%r15),%r15                    b.ne ...
  jne  ...

  mov  (%r15),%rax                     ldr xzr, [x19]         \ dup 0= if
  test %r14,%r14                       cbnz x20, ...
  jne  ...
```

| In front of the branch | x86-64 | ARM64 |
|---|---|---|
| a comparison, one operand known | 17, 20 or 26 bytes | 12 to 28 |
| `0=` `0<>`, and `0 =` `0 <>` | 16 | 12 |
| `0<` `0>` | 16 | 12 |
| a comparison of two stack items | 17 | 16 |
| any other flag | 16 | 12 |

- **A zero test is a comparison with a known 0**, and compiles as one. On x86-64 the
  compare with 0 is a `test`.
- **Known operands** take the immediates and registers given above.
- **On x86-64 the stack pointer moves by `lea`** after the compare, since `add`
  would change the flags. No load, store or `ADD` that ARM64 writes out with does that.
- **ARM64 has `CBZ` and `CBNZ`,** which test a register for 0 and need no compare. They come
  last, so the register has to have in it still what is tested when all else is written out.
  That is so for X1 to X8, which `lay_keep` keeps from being changed, and for X20 if what was
  in it stays the top. A flag that comes off the stack is in X20 and is replaced, so
  that takes a `CMP`.
- **The stack is touched as before,** so too few items still end in `stack
  underflow`.
- **It is the same branch to everything else.** `compile_test` returns the address
  that `then`, `else` and `repeat` patch, `until` patches it at once, and
  `TAIL_FLOW` and `tail_join` see it as they see the branch on a plain flag.
- **ARM64 reach:** `B.cond` and `CBNZ` reach 1 MB, as `CBZ` does. Both ends are in
  the same definition, and `;` refuses one with more code than that, on both
  architectures: `definition too long`. `TBNZ`, which would test a sign in one instruction,
  reaches 32 KB and is not used.

**Only one comparison waits.** Anything that joins the queue after it, and any primitive, has
it made a flag first (`wait_flag`). So `known_fold` and the `known_` routines never meet one.

**A comparison that no branch takes is compiled as its flag,** an item in a register. On
ARM64 that is a `CSETM`, and on x86-64 `u<` `u>=` `0=` `0<>` get it from
the carry with an `sbb`. `5 < 0= if` makes a flag of `5 <` and one compare and jump of
`0= if`.

#### `?dup` and a Test

`?dup` leaves one item or two, and the queue has no room for a number that it does not know. In
front of a branch the two are apart: the item is there on one way, and on the other it is a 0 that
nobody has a use for. So `?dup` waits too, in the place of a comparison (`K_QDUP` in
`wait_compare`), and so does `?dup 0=` (`K_QDUP_ZEQ`). `if`, `while` and `until` compile a test with it:

```
x86-64                               ARM64
  mov  (%r15),%rax                     ldr  xzr, [x19]        \ ?dup if:  the probe
  test %r14,%r14                       cbnz x20, 1f
  jne  1f                              ldr  x20, [x19], #8    \ it is 0: gone
  mov  (%r15),%r14                     b    ...               \ to `else` or `then`
  add  $8,%r15                       1:                       \ it is still in X20
  jmp  ...
1:

  mov  (%r15),%rax                     ldr  xzr, [x19]        \ ?dup 0= if
  test %r14,%r14                       cbnz x20, ...
  jne  ...                             ldr  x20, [x19], #8    \ as DROP leaves it
  mov  (%r15),%r14
  add  $8,%r15
```

- **Everything else is written out in front of the test,** and the item is in R14 or X20 on
  both ways.
- **The way that goes on has its count of items:** as many as before `?dup` behind `?dup if`, and one
  less behind `?dup 0= if`. The `drop` there waits for the next word, so in `?dup 0= if 3 then` the 3
  is moved to the top's register and nothing else.
- **`?dup if` has the branch that `then`, `else` and `repeat` patch behind the test,** a `JMP` or a `B`. `until` patches
  one as well.
- **Anything else that comes has `?dup` laid down** (`lay_question`), as a copy of the primitive, with the flag of
  the `0=` behind it. That ends the block, and a loop round it is
  [not carried](#items-carried-round-a-loop).
- **A `?dup` with a known operand** is [folded](#folding), as in `5 ?dup`.

`of` compiles its `=` and its branch as one too (see [Conditionals.md](Conditionals.md)).

These are not taken as one:

- a comparison and its branch with `[ ]` between them, or on different lines, unless they are
  lines of a file;
- a branch that a macro compiles, since `postpone` leaves nothing waiting;
- `within`, which is a colon word;
- `?do`, which has a compare of its own. Its limit and start may be
  [in registers](#the-bounds-of-a-loop).

### The Index of a Loop

The index of the innermost loop is the sum of two registers (see
[Conditionals.md](Conditionals.md#counted-loops)), and an instruction can use such a sum
as an address. So `i` waits, and the words with a `K_` code take it from there:

```
x86-64                               ARM64
  sub  $8,%r15                         str  x20, [x19,#-8]!   \ i @
  mov  %r14,(%r15)                     ldr  x20, [x27,x28]
  mov  (%rbx,%rbp),%r14

  movb $0,(%rbx,%rbp)                  strb wzr, [x27,x28]    \ 0 i c!

  lea  (%rbx,%rbp),%rax                add  x10, x27, x28     \ i +, the probe left out
  add  %rax,%r14                       add  x20, x20, x10
```

| Words | What they do with a plain `i` |
|---|---|
| `@` `c@` `w@` `l@` `!` `c!` `w!` `l!` | the two registers are the address, in the one load or store |
| `2@` `2!` `+!` | on x86-64 the same, in two loads or stores for `2@` and `2!`. ARM64 adds them up in a register first: `LDP` and `STP` take no address of two registers, and the load and the store of `+!` share it |
| `+` `-` `*` `and` `or` `xor` | the sum in a scratch register, and the one instruction on the top item |
| the comparisons of two items | the same, in front of a branch or as a flag |
| `!` and its kin, with `i` for the value: `i v !`, `i to u` | the sum in a scratch register, and the store |

`dup` and the other stack words
move or copy the item as it is, and so does `>r`. A shift has the sum made in a register, and
so have `negate` `invert` `abs` `2/` `min` and `max`.
Any other word has it written out, as the push of the sum. That goes for `pick` with an index
on top, since its short form holds a number.

- **It is not known.** `known_fold` leaves alone what has an index among its operands.
- **It is the index of the loop that is running there.** Everything that changes the two
  registers, `loop` `+loop` `leave` and `unloop`, has it written out first, and so have
  a call and a branch, by [the rule for them all](#when-items-are-written-out). `do` does so
  as well, or takes it for a bound before it changes them.
- **The stack is touched as before,** so `i !` with nothing under it ends in `stack
  underflow` and stores nothing.
- **When a program runs it,** by `postpone i`, its code is laid down at once.

#### A Scale and an Offset

An index that waits is `i * scale + offset`. The scale is 1, 2, 4 or 8, and the offset a
number or an address. These words change the two and compile nothing:

| Words | What they change |
|---|---|
| `cells`, `2*` | the scale and the offset, times 8 or 2 |
| `1+` `1-` `cell+`, and `char+`, which is a [short word](#short-words-compiled-in-place) | the offset |
| `4 +` `4 -` `arr +` | the offset |
| `+` with the index on top, and a number or an address waiting under it: `arr i cells +`, `4 i +` | the offset |

So `i 1+ cells` is `i * 8 + 8`, and `arr i cells +` and `i cells arr +` are the same item. The
offset wraps around as the addition would. The sum is made in a register, and the word works
on that, when

- the scale would be more than 8: `i cells cells`;
- `cells` or `2*` meets an offset that is an address;
- `-` has an address on top, `i arr -`, or the index: `arr i -`;
- both items are indexes: `i i +`.

Each of the words that take a plain `i` takes such an item too:

```
x86-64                               ARM64
  lea  (%rbx,%rbp),%rax                mov  x9, #7            \ 7 arr i cells + !
  movq $7,arr(,%rax,8)                 add  x11, x27, x28
                                       adrp x10, arr's page
                                       add  x10, x10, #offset
                                       str  x9, [x10,x11,lsl #3]

  sub  $8,%r15                         add  x10, x27, x28     \ i 4 + @
  mov  %r14,(%r15)                     str  x20, [x19,#-8]!
  mov  4(%rbx,%rbp),%r14               ldur x20, [x10,#4]

  lea  (%rbx,%rbp),%rax                add  x10, x27, x28     \ i cells 8 + +
  lea  8(,%rax,8),%rax                 lsl  x10, x10, #3      \ the probe left out
  add  %rax,%r14                       add  x10, x10, #8
                                       add  x20, x20, x10
```

**On x86-64** `lay_reach` makes a memory operand of it, and a `lea` with the same operand
gives the sum where that is what is wanted:

| Item | First | Operand |
|---|---|---|
| a scale of 1 | nothing | `offset(%rbx,%rbp)` |
| another scale | `lea (%rbx,%rbp),%rax` | `offset(,%rax,scale)` |
| an offset wider than 32 bits, signed | `mov $offset,%rax`, `lea (%rax,%rbx,scale),%rax` | `(%rax,%rbp,scale)` |

An address in the dictionary fits in 32 bits. RCX takes the place of RAX in `2@`, whose
second load may come after RAX has been used, and for an index that is the value of a store.

**On ARM64** a load or a store (`lay_at_item`) is the first of these that will do:

| Item | Instructions, with the load or store last |
|---|---|
| a plain `i` | `[x27,x28]` |
| an offset that a load or store can hold: 0 to 4095 times the size of what it moves, or -256 to 255 bytes | `ADD x10,x27,x28`, `LSL` for a scale, `[x10,#offset]` |
| a scale of 1, and an offset that an `ADD` or `SUB` can hold | the sum in X10, `[x10]` |
| a scale of 1, or of the size that is moved | `ADD x11,x27,x28`, the offset in X10, `[x10,x11,lsl #n]` |
| any other | the sum in X10, `[x10]` |

The sum (`lay_sum`) is an `ADD` of the two registers, an `LSL` for a scale and an `ADD` or `SUB`
of the offset. If the offset is an address or does not fit, it is built in the register
first, and X27 and X28 are added to it, each shifted by the scale. `2@`, `2!` and `+!` have the
sum in a register, and only the offset in the instruction if that has room for it.

**Written out,** the item is that sum, made in the top register, or in RAX or X9 for one
that goes to a cell.

#### The Step of a Loop

**`+loop` takes a number that waits as its step,** and adds it to the register itself:

```
x86-64                               ARM64
  add  $8,%rbx                         adds x27, x27, #8      \ 8 +loop
  jno  ...                             b.vc ...
```

The immediates are those of `+` above. A negative step is added on x86-64 and subtracted on
ARM64, and either overflows just where adding the same number from a register does. An
address or an index is written out and comes off the stack, as does a step that a branch
leads to. In a loop that [keeps its items in registers](#items-carried-round-a-loop) any step is
taken from where it is.

#### The Bounds of a Loop

**`do` and `?do` take the limit and the start from where they are** (`compile_do`).
Each goes to a register for items, not the one of the top, or if it is known or an index it is
made in RDX or RAX, or in X11 or X10. What is under them is written out, and the loop starts from
the two registers. This is all of `0 do` with only the limit on the stack:

```
x86-64                               ARM64
  mov  %r14,%rsi                       mov  x1, x20               \ the limit
  mov  (%r15),%r14                     ldr  x20, [x19], #8        \ what was under it, and the probe
  add  $8,%r15
  mov  $0,%eax                                                    \ the start
  cmp  %rax,%rsi                       cmp  xzr, x1
  je   ...                             b.eq ...                   \ no round at all
  push %rbp                            stp  x27, x28, [sp, #-16]! \ the loop around it
  push %rbx
  mov  %rsi,%rbp                       eor  x28, x1, #0x8000000000000000
  btc  $63,%rbp
  mov  %rax,%rbx                       neg  x27, x28
  sub  %rbp,%rbx
```

ARM64 has a 0 in `XZR`. It keeps the registers of the two in `lay_keep` while the rest is written
out, so that nothing else goes there. On x86-64 each has its register to itself.

**If both are known, there is no compare.** Whether the loop runs is known too, and so is what its two
registers start with: the limit less 2<sup>63</sup>, and the start less that. This is all of `10 0 do`:

```
x86-64                               ARM64
  push %rbp                            stp  x27, x28, [sp, #-16]! \ the loop around it
  push %rbx
  mov  $0x800000000000000a,%rbp        mov  x28, #0xa             \ the limit, with its top bit
  mov  $0x7ffffffffffffff6,%rbx        movk x28, #0x8000, lsl #48 \ turned over
                                       neg  x27, x28              \ the start is 0
```

A start that is not 0 is made in X10 on ARM64, and X28 taken from it. An address is known as well: `arr 80 + arr do`
is such a loop. If the two are the same, a jump past the loop comes first. The
body is compiled all the same, since what is wrong in it has to be found, but nothing gets to it.

`compile_do` gives `do` no branch to resolve if the loop runs. What it hands to `loop` on the compile-time
stack is then the [count of the return stack](#what-is-on-the-return-stack) alone, with bit 63 set, and `patch_forward`
only joins that count at the end of the loop.

If nothing waits, or without optimizations, the two come off the stack
([Conditionals.md](Conditionals.md#counted-loops)).

### Items in Registers

The queue is a model of the top of the stack. Between two boundaries the compiler
knows where each item is, and works on it there. The stack in memory, the top register and DSP
are made what they should be at the next boundary, all at once. On x86-64:

```
: a over + ;                         : s swap 2 - ;
  mov  8(%r15),%rax    \ probe         mov  8(%r15),%rax    \ probe
  add  (%r15),%r14                     mov  (%r15),%rsi
                                       mov  %r14,(%r15)
: c dup * ;                            lea  -2(%rsi),%r14
  mov  (%r15),%rax     \ probe
  imul %r14,%r14

: d over over < if swap then ;
  mov  8(%r15),%rax    \ probe
  cmp  %r14,(%r15)     \ over over <
  jge  1f
  mov  (%r15),%rdx     \ swap
  mov  %r14,(%r15)
  mov  %rdx,%r14
1:
```

and the same on ARM64, between the two NOPs:

```
: a over + ;                         : s swap 2 - ;
  ldr xzr, [x19, #8]   \ probe         ldr xzr, [x19, #8]   \ probe
  ldr x1, [x19]                        ldr x1, [x19]
  add x20, x20, x1                     str x20, [x19]
                                       sub x20, x1, #2
: c dup * ;
  ldr xzr, [x19]       \ probe
  mul x20, x20, x20

: d over over < if swap then ;
  ldr xzr, [x19, #8]   \ probe
  ldr x1, [x19]        \ over over <
  cmp x1, x20
  b.ge 1f
  ldr x12, [x19]       \ swap
  str x20, [x19]
  mov x20, x12
1:
```

**Two kinds of item** are there for that:

| Type | Where it is | Value |
|---|---|---|
| `WAIT_REG` | in a register, whose number is in the type from bit 8 on | what is still to be added to it: 32 bits on x86-64, and on ARM64 what an `ADD` or `SUB` can hold |
| `WAIT_CELL` | in the cell at `DSP + 8*(value-1)` | which item it is, counted down from the top as it was |

What was the top when the block began is a `WAIT_REG` in the top register. A cell is not
loaded until something needs its value. On x86-64 most instructions can have it as their memory
operand. On ARM64 it goes to a register first, and is still the cell as well. When it
has been loaded, the type has the register, and every item that is that cell
has it from there.

**The queue lies on the stack.** `wait_taken` is how many items of the stack are in the queue,
or were and have been used up. A word that needs more operands than there are in the queue
pulls the next ones off the stack (`wait_pull`): they join at the bottom, with no code laid
down.

**The registers.** A result goes to the top register if that is free, since what is worked out
last is mostly the top. It is free once the top has been taken.

| | x86-64 | ARM64 |
|---|---|---|
| items | R14, RSI, RDI, R8 to R11 | X20, X1 to X8 |
| within one word | RAX, RCX, RDX | X9 to X15 |
| [the index](#the-index-of-a-loop) | RBX, RBP | X27, X28 |

RAX, RCX and RDX hold nothing from one word to the next but the address of a
load that waits. X1 to X8 are what neither the copied primitives nor the other emitters have a
use for. X0 is left out so that 0 in a type can say that there is no register. What `>r` has
taken keeps its register for as long as it is held.

**What a word does** (`model_word`):

| Words | What they do |
|---|---|
| `dup` `drop` `swap` `over` `rot` `-rot` `nip` `tuck` `2dup` `2drop` | move, copy or take away items, and lay down nothing |
| `+` `-` with a number or an address, `1+` `1-` `cell+` | add it to the value of the item |
| `+` `-` `*` `and` `or` `xor` | on x86-64 one instruction on the register of an operand that nothing else is in, or on a copy. On ARM64 one that has its result in a register of its own |
| `cells` `2*`, `lshift` `rshift` by a number | a shift there |
| `lshift` `rshift` by an item | on x86-64 the count goes to RCX, and a shift there. On ARM64 one instruction |
| `negate` `invert` `2/` | one instruction there |
| `abs` | on x86-64 a copy in RAX, a `neg` of that and a `cmovns`. On ARM64 a `CMP` and a `CNEG` |
| `min` `max` | a compare, and a `cmovg` or `cmovl`, or a `CSEL` |
| `pick` with a number in front | a probe of the cell the item was in, and a copy like that of `over`. On ARM64 it is loaded at once if it is more than 3900 deep (`PICK_NEAR`), with everything written out first |
| `>r` `r>` `r@` | [move or copy the item, and lay down nothing](#items-on-the-return-stack) |
| `do` `?do` | [take the two bounds](#the-bounds-of-a-loop), and end the block |
| `@` `c@` `w@` `l@` `2@` | a load, into the register of the address if nothing else is in that |
| `!` `c!` `w!` `l!` `+!` `2!` | the store, with a number in the instruction |
| the comparisons | [wait for a branch](#a-comparison-and-its-branch) with their operands where they are |

`2over`, `char+` and the like are [short words](#short-words-compiled-in-place) made
of these. `2swap` uses `>r` and `r>`, so it is a call. Every other word has all of it
written out first.

- **Loads, stores and probes are laid down where their word stands.** Only pushes, pops and
  the moves of stack words are put off. A `0 @` faults behind the store in front of it and
  before the one after it, also when what it loads is dropped.
- **Nothing is remembered about memory.** The second `i 2@` in
  `i 2@ > if i 2@ swap i 2! then` loads again.
- **Nothing is kept across a boundary** but what the stack convention gives. The branch back of
  a counted loop [can be an exception](#items-carried-round-a-loop).
- **On x86-64 the last load waits** (`wait_late`) for the next thing that lays down code. If that
  is the writing out, and the item is the top, the load goes to R14 itself. So `v @ foo` is a
  push, a load and a call.
- **On ARM64 the last result is taken back** (`lay_result_at`). If the last instruction before
  the writing out worked out what is now the top, and nothing else has a use for the register,
  it is laid down again at the end, with X20 for its result. The load of a new top that is the
  probe of `>r` is taken back in the same way (`cell_take_back`).
- **A fault ends the block with nothing on the stack,** as a stack underflow does, so what was
  not written out yet cannot be seen.
- **A program that reaches into the stack by address** sees what is written out, and that is
  up to date at every boundary. `depth` is one, as every call is.

#### Items on the Return Stack

**What `>r` takes is held** and not pushed. `r>` takes back the last one that is held,
and `r@` copies it. If the pair is in one block nothing goes to the return stack at all:

```
: k ( a b -- n )  swap >r 1+ r> * ;
x86-64                               ARM64, between the two NOPs
  mov  8(%r15),%rax                    ldr xzr, [x19, #8]    \ probe
                                       ldr x1, [x19], #8
  add  $1,%r14                         add x20, x20, #1
  imul (%r15),%r14                     mul x20, x20, x1
  add  $8,%r15
```

`wait_held` counts them. They are entries like those of the queue, in front of it, the newest
beside it, so that what looks for the items that are in a register looks at them too (`items_all`,
or on ARM64 the macro `ITEMS_ALL`).

**`wait_write` pushes them** (`lay_held`), the oldest first, before it moves DSP or stores
anything. On ARM64 each takes the 16 bytes that `>r` gives it, so SP stays aligned:
`stp x9, xzr, [sp, #-16]!`. The zero is where a word that leaves the item there, `: t 5 >r ;`,
loads its return address from, and address 0 is a fault that is reported. A word that has taken its own return address
and puts it back, `r> >r`, has that in the other half still. So where a push goes below what the definition
has put there, or what the innermost `do` has (`rs_below`), it is `str x9, [sp, #-16]!` and leaves that half
alone. `to_r_back` and `two_to_r_back` are `>r` and `2>r` for that. So at every boundary the return stack is what it always is: at a call, for a `throw`
and its `catch`, for a `>r` whose `r>` is on the other side of an `if`, and at `exit`, where
what `>r` took may be the return address. A push changes no flags, so that goes for the
place between a compare and its branch as well.

- **`r>` or `r@` with none held** has the rest written out and is a copy of the primitive, which
  takes what is on the return stack.
- **`2>r` `2r>` `2r@` are always copies.** What is held is written out in front of them.
- **Four can be held** (`MAX_HELD`). A fifth `>r` has everything written out first.
- **The probe of `>r`** is the load of the new top, as that of `drop` is.
- **`j` and `unloop` read the return stack** and are immediate words, so all of it is there.

#### Writing Out

`wait_write` makes the stack what it would be without a queue. It knows the place of each
item from how many there are: the newest goes to the top register and the one under it to the
cell above the others. An item that is in its place already is left alone, so in `over +` nothing is
stored.

1. The comparison that waits is made a flag. On x86-64 the load that waits is laid down, and on
   ARM64 the last result is taken back if it can be. What `>r` has taken is pushed.
2. If there are more items than were taken, DSP moves down. If there are fewer, it moves up at the
   end, so nothing is ever below it.
3. Each item goes to its place as soon as no other is still to be read from there. A cell goes
   to a cell by way of RAX or X9.
4. If all that are left wait for each other, they go round in a circle, as in `swap`. On x86-64
   one of them is loaded into RDX, and then its place is free. On ARM64 up to four are
   loaded into X12 to X15.

In front of a branch the compare has set the flags, so R15 is moved by `lea`, and sums are made
by it (`lay_flags`).

**ARM64 moves X19 in an instruction that is there anyway.** Going down that is the first
store, to the lowest cell: `str x9, [x19, #-24]!`. Going up it is the last instruction that
has to do with a cell (`lay_shrink`), which gets a form that moves X19 as well:

| It is | For n cells it becomes |
|---|---|
| `ldr x1, [x19]`, `ldp x1, x2, [x19]` | the same with `[x19], #8*n` |
| a load or a store at `[x19, #8*n]` | the same with `[x19, #8*n]!` |
| `ldr x1, [x19, #8]` | `ldp xzr, x1, [x19], #8*n` |
| any other, or none | as it was, and `add x19, x19, #8*n` at the end |

No cell is read or written after it, so nothing that is laid down counts from the old X19.

**Two loads or two stores of cells side by side are one** `LDP` or `STP` (`lay_cell`), if
nothing is laid down between them. A probe stays by itself.

**What ends a block:** all that is in [the table above](#when-items-are-written-out): a call,
a copied primitive, a branch and a place where one lands, an immediate word but for the
nineteen, and the end of a line. Besides those

- `if` `while` and `until` write out what is under their operands, between the compare and the
  jump, and so do `do` and `?do`, in front of the compare;
- a word has everything written out first if eight items wait, or if too few of the
  registers for items are free (`wait_ready`): fewer than three on ARM64, and on x86-64 fewer than
  two that are not R14, or three for `2@`. On ARM64 that goes for 128 items that have come
  off the stack too, since an instruction has only so much room for how far away a cell is.

`?dup` ends a block on both, unless its operand is known: how many items it leaves is not
known when compiling, and the queue has to know it. In front of a branch that is
[known on each way](#dup-and-a-test).

`tests/block_cases.py` compiles random phrases with optimizations and without, runs both and
compares the stacks and the memory. The integration suite has a few thousand, and it takes a
number for a longer run.

#### Items Carried Round a Loop

**A `do` or `?do` loop whose body is one block keeps its items in registers from one
round to the next.** They are loaded once in front of the loop and stored once behind it. On x86-64:

```
: turn ( a b n -- b' a' )  0 do swap 1+ loop ;
  ...                          \ the bounds, `je` past it all if they are equal, the index
  mov  0x8(%r15),%rax          \ the probe, for two items
  mov  (%r15),%rsi             \ the item under the top
head:
  mov  %rsi,%rdx               \ swap 1+: the two change registers
  mov  %r14,%rsi
  lea  0x1(%rdx),%r14
  add  $0x1,%rbx
  jno  head
  mov  %rsi,(%r15)             \ stored once
  pop  %rbx
  pop  %rbp
```

and on ARM64:

```
  ...                          \ the bounds, `b.eq` past it all if they are equal, the index
  ldr  xzr, [x19, #8]          \ the probe, for two items
  ldr  x1, [x19]               \ the item under the top
head:
  mov  x12, x1                 \ swap 1+: the two change registers
  mov  x1, x20
  add  x20, x12, #0x1
  adds x27, x27, #0x1
  b.vc head
  str  x1, [x19]               \ stored once
  ldp  x27, x28, [sp], #16
```

DSP is the same all the way round, and the top is in R14 or X20 at the head and at the end, as at any
other boundary. `+loop` takes its step from where that is: in a register, a cell, a number or the index.
The inner loop of a sieve, `do 0 i c! dup +loop`, is a store, an addition and a branch, and there is
nothing of the `dup`:

```
x86-64                               ARM64
head:                                head:
  movb $0x0,(%rbx,%rbp,1)              strb wzr, [x27, x28]    \ 0 i c!
  add  %r14,%rbx                       adds x27, x27, x20      \ dup +loop
  jno  head                            b.vc head
```

That of a matrix product, in a file and with `row-byte-size` 800:

```
0 row-size 0 do  >r over @ over @ * r> + >r  swap cell+ swap row-byte-size +  r> loop
x86-64                               ARM64
  mov  0x10(%r15),%rax                 ldr  xzr, [x19, #16]    \ the probe
  mov  0x8(%r15),%rsi                  ldp  x2, x1, [x19]      \ the two addresses
  mov  (%r15),%rdi
head:                                head:
  mov  (%rsi),%r8                      ldr  x3, [x1]
  mov  (%rdi),%r9                      ldr  x4, [x2]
  imul %r9,%r8                         mul  x3, x3, x4
  add  %r8,%r14                        add  x20, x3, x20
  add  $0x8,%rsi                       add  x1, x1, #0x8
  add  $0x320,%rdi                     add  x2, x2, #0x320
  add  $0x1,%rbx                       adds x27, x27, #0x1
  jno  head                            b.vc head
  mov  %rsi,0x8(%r15)                  stp  x2, x1, [x19]
  mov  %rdi,(%r15)
```

**The body is compiled twice.** Which cells it reads and changes is not known before its end, and
which registers it has room for depends on that. So the first time it is compiled as any other code,
and what comes into the block is noted. At the end of the loop the code pointer goes back to the head,
the loads are laid down, and what was noted is compiled again with those items in registers from the
start. Nothing is parsed or run again, since what is noted is values and primitives, and no code is
moved.

1. **`do`** (`carry_begin`) starts the list behind the code of `compile_do`: `carry_head` is
   the code pointer there. In front of its own code `carry_before` has put the number of items that
   are [known to be there](#probes-left-out), less its two, in `carry_sure`.
2. **While the body is compiled** (`carry_on` = `CARRY_NOTE`) `wait_push` notes each item that joins
   the queue, a value and a type, and `known_word` each primitive, by its xt and header. A short
   word comes through there a word at a time, and so do constants, `i`, strings and values.
   `carry_reads` has a bit for each cell that an instruction has read, but for probes.
   `carry_at` follows the code pointer: if the next word finds it elsewhere, something else has
   laid down code.
3. **`loop` and `+loop`** (`carry_loop`) look at the queue. With the step left out it has to have
   as many items as were taken from the stack. An item that is not in its place is a cell that is
   *changed* (`carry_scan`). The cells that are changed or read are the ones to load. If one that is
   changed [may not be loaded in front](#which-loads-move), or there is nothing that the
   loop could have in a register, the loop stays as it is.
4. **The second time** (`CARRY_LAY`) starts from an empty queue at `carry_head`. The probe is laid
   down if there has to be one, then a load for each cell, the deepest first, and the queue is what it
   would be if the body had pulled those items itself, but in registers. `carry_homes` has the
   register of each. What was noted goes through `lay_known_word` and `push_item`, as it did
   before. An item in a register has no cell to be read from, so the instructions are the ones for
   registers.
5. **At the branch back** the step is left where it is, unless something is about to go to that register:
   then it goes to RCX, or X10. Each item goes to the register it had at the head (`carry_back`), in an
   order in which nothing is written that is still to be read. If they go round in a circle, one of
   them goes by way of RDX, or X12. Then come the addition, the branch, a store for each cell that is
   changed, and the registers of the loop around it.

If the second time runs out of registers, so that `wait_write` runs (which clears `carry_on`), or the
queue is not as long as it was, the code pointer goes back to the head once more and what was noted
is compiled as it was the first time (`.Lcl_undo`). That gives the same code, byte for byte, since it
starts from the same state.

**What ARM64 does its own way:**

- **`lay_cell` makes one `LDP` of two loads side by side,** and one `STP` of two stores. That goes for
  the ones in front of the loop and behind it. `lay_cell_at` is cleared at the head, so a load in
  the body never becomes one with a load in front of it.
- **A cell that the body only reads from memory in each round** goes to a register there, and is
  noted in `carry_reads` where that is laid down (`item_reg`, `probe_top`). x86-64 notes it where the
  cell becomes a memory operand (`lay_val`, `lay_mem`).
- **The step is an operand of `ADDS`,** a register or an immediate of 12 bits (`lay_arith`, as for
  `8 +loop`). Any other number, an address, an index and a cell are made in X10.
- **There are eight registers for items that are not the top,** two more than on x86-64, but a
  word wants three free if six items wait or are held (`wait_ready`). So five cells to load is the
  limit there too.

##### Addresses In Front of the Loop

**On ARM64 an address that is known takes an instruction or two each time it is used,** an `ADRP` and an `ADD`,
or an `ADRP` with the rest in the load or the store. In a loop that is carried it is made once, in
front, and stays in a register all the way round:

```
create arr 80 allot
: sum 0 10 0 do arr i cells + @ + loop ;
  ...                                  \ the bounds
  adrp x8, arr's page
  add  x8, x8, #offset
head:
  add  x11, x27, x28                   \ i
  ldr  x1, [x8, x11, lsl #3]           \ arr i cells + @
  add  x20, x20, x1                    \ +
  adds x27, x27, #0x1
  b.vc head
```

1. **The body is compiled the second time without them.** Whatever is about to lay down the address
   of a load, a store, a sum or an item asks `carry_address` first. That notes the address and adds
   up how many instructions a round spends on it, in `carry_addr_list` and `carry_addr_uses`.
2. **If that went well and there are any,** the body is compiled once more. Behind the loads in front of the loop
   each address goes to a register, the last one that is free. Now `carry_address` says which that
   is, and it takes the place of X10 or X11 in the instruction. Where the address is wanted in a certain register
   it is a `MOV`.
3. **The registers** are in `carry_addr_mask`, which `regs_used` counts as in use, and `wait_ready` counts
   each address as an item.

**How many.** The cells of the stack and the locals have their registers before the addresses. A word wants three of the
eight free, so there are five for addresses at most (`CARRY_ADDRS`), out of the first eight that a body has
(`CARRY_ADDR_LIST`). Those that take the most instructions in a round come first. If the registers run out,
the last of them goes back into the body and that is compiled again, until it fits (`.Lcl_fewer`).

An address is one that is known in full: `arr`, `arr 8 +`, a variable, the cell of a value, or a number
that is used as an address. `arr` and `arr 8 +` are two. A loop with an address has a reason to be carried, so
it can be one that has nothing on the stack and no local, as `10 0 do i v +! loop`. If it turns out
that no register is free, that one stays as it was compiled first (`carry_only`).

x86-64 has the address in the instruction that uses it, and nothing of this.

##### Which Loops

The loop is compiled as it would be without all this if

- anything ends the block before its end: a branch, a call, a copied primitive, `j`,
  `leave`, `unloop`, `r>` of what is on the return stack, any immediate word that does not
  [wait](#when-items-are-written-out), or the end of a line that is typed;
- there is nothing in it but the index: no item of the stack,
  [no local](#locals-carried-round-a-loop), and on ARM64 [no address](#addresses-in-front-of-the-loop);
- the stack is deeper or less deep after a round, or something that `>r` took is still held;
- it reads or changes a cell more than 6 deep (`CARRY_DEEP`), has more than five cells to load, or
  runs out of registers;
- the body has more than 64 items and words in it (`CARRY_MAX`);
- a program runs `do` or `loop`, as `postpone do` has it, or optimizations are off.

So in a nest of loops it is the innermost that may have its items carried. `loop` is an immediate word without
`F2_WAITS`, and the interpreter lets it find the queue as it is all the same.

##### Which Loads Move

A load in front of the loop finds out about a stack that is too short before the first round. The
body would find that out too, but it may have stored something by then, or have run into an address
that cannot be read. **So a cell is loaded in front only if it is known that a stack without that item
is found out before anything else can be seen.** That is so for as many items as `carry_sure` says:

- those that are known to be there in front of `do`, less its two, and
- those that the body is known to need before its first load or store at an address, with the
  probe of that word itself (`carry_access`). A load from the data region at an address that is
  known, such as `v @`, cannot fault, and does not count.

| Loop | Under the top |
|---|---|
| `do swap 1+ swap 7 v ! loop` | loaded in front: the probe of the first `swap` comes before the store |
| `do 7 v ! swap 1+ swap loop` | as it was: with one item on the stack `v` is 7 when the underflow is found |
| `over over do 7 v ! swap 1+ swap loop` | loaded in front: `over` has seen to it |

A probe for that many is laid down in front of the loop, unless they are known already. A cell that is
only read, and is not one of those, stays in memory, and is read from there in each round. The probes
of the body that are not covered stay where they are, as the one in `do 0 i c! dup +loop`
does behind the store.

All of it is behind the branch for equal bounds, or behind the jump if they are
[known to be equal](#the-bounds-of-a-loop), so a loop that has no round touches nothing.

##### What Can Be Seen

- **A fault in the loop** empties the stack, and its message and the stores before it are the same.
- **Ctrl-C** at the prompt empties the stack. Caught by `catch`, it gives back the depth.
  What is in the cells under the -28 is what was in memory when it came: in a loop like this the
  items from before the loop, and in any other those from some round of it. A `throw` is a call, so no
  loop that has one is compiled like this.

- **The locals in the frame** are what they were before the loop until it is over. See
  [below](#locals-carried-round-a-loop).

`tests/block_cases.py` has two kinds for loops, `loops` and `loopfaults`.

#### Locals

**A local is an item,** and its cell is in a frame on the return stack, so the stack pointer finds it.
That is so in a definition that has a call, a branch or a loop behind `{:`. One that has none
[has no frame at all](#locals-without-a-frame). With a call at the end, on x86-64:

```
: f ( a b c -- )  {: a b c :} a b + b c + * . ;
  mov  0x10(%r15),%rax                 \ probe: are there three?
  sub  $0x18,%rsp                      \ three cells down
  mov  %r14,0x10(%rsp)                 \ c
  mov  (%r15),%rcx                     \ b
  mov  %rcx,0x8(%rsp)
  mov  0x8(%r15),%rcx                  \ a
  mov  %rcx,(%rsp)
  mov  0x0(%rsp),%r14                  \ a b +
  mov  0x8(%rsp),%rsi
  add  %rsi,%r14
  mov  0x8(%rsp),%rsi                  \ b c +
  mov  0x10(%rsp),%rdi
  add  %rdi,%rsi
  imul %rsi,%r14                       \ *
  add  $0x10,%r15                      \ two items fewer
  call .
  add  $0x18,%rsp                      \ the frame goes
  ret
```

and the same on ARM64, between the `STP` and the `LDP` of X30:

```
  ldr  xzr, [x19, #16]                 \ probe: are there three?
  sub  sp, sp, #0x20                   \ three cells down, and one to have a multiple of 16
  str  x20, [sp, #16]                  \ c
  ldp  x12, x9, [x19], #16             \ a and b, and two items fewer
  stp  x9, x12, [sp]
  ldur x20, [sp]                       \ a b +
  ldr  x1, [sp, #8]
  add  x20, x20, x1
  ldr  x1, [sp, #8]                    \ b c +
  ldr  x2, [sp, #16]
  add  x1, x1, x2
  mul  x20, x20, x1                    \ *
  bl   .
  add  sp, sp, #0x20                   \ the frame goes
```

Local `n` is the cell at `8*n` from the stack pointer, and further up by
[what the definition has put on the return stack](#what-is-on-the-return-stack) since. Between the
frame and the release three things are laid down for locals, all in the block:

| Source | Routine | What it does |
|---|---|---|
| `a` | `local_fetch` | a load into a new register, and that is the item. On x86-64 it lays down nothing yet: the load [waits](#items-in-registers) (`wait_late`). On ARM64 it is laid down at once, and taken back like any last result if the item turns out to be the top |
| `to a` | `local_store` | stores the newest item from the register, cell or number it is in, and takes it off the queue |
| `{: a b \| c :}` | `local_frame` | moves the stack pointer. Then it stores each argument from where it is, and a 0 for each local after the `\|`, the last one first. On ARM64 two at a time |
| `;` `exit` | `compile_local_release` | moves the stack pointer back |

`compile_local_fetch`, `compile_local_store` and `(lframe,)` go to these
when optimizations are on. With them off they lay down the code of a reference, a store and a frame
that stand by themselves.

**The frame in memory is up to date at every boundary.** `to` stores at once, so nothing about a
local is pending at a call, a branch, a fault, a `throw` or a Ctrl-C. A loop that
[carries its locals](#locals-carried-round-a-loop) is an exception, and a definition
[without a frame](#locals-without-a-frame) has none to keep up to date. A reference has the value the local has
at that place: on x86-64 the load that waits is laid down in front of the next `to`.
So `: t {: a :} a 5 to a a + ;` gives 6 for `1 t`.

**In front of each** `local_begin` does what is done for a word with a `K_` code:
a comparison that waits is made a flag, `wait_room` and `wait_ready` see that there is room in the queue
and in the registers, and the probe is laid down if the arguments of `{:` or the value for `to` are
not known to be there. On x86-64 `depth_step` comes before the load that waits, since that load
moves the code pointer, and the count and the pointer hold only where that is `depth_at`.

**A reference is a load by itself,** also where the word that takes it could have the cell as
its operand: `mov 0x8(%rsp),%rsi` and `add %rsi,%r14`, and not `add 0x8(%rsp),%r14`. In a loop that
adds to a local and stores it again, 100 rounds of the second form took 127 ns on a Ryzen 9 8945HS, and
of the first 45 ns.

**When a program runs `to` or `{:`,** both end with `wait_settle`, and nothing waits behind them.

##### What Is on the Return Stack

The items of `>r` and what a `do` saves are on top of the frame, so the compiler
counts them. `rs_cells` is the number of cells that the code laid down so far has pushed and not taken off
again. On ARM64 it is `rs_slots`, the number of times 16 bytes, which is what `>r` moves SP by. On x86-64:

```
: h ( a b -- n )  {: a b :} a >r  b .  a r> + ;
  mov  0x8(%r15),%rax
  sub  $0x10,%rsp
  mov  %r14,0x8(%rsp)                  \ b is at 8
  mov  (%r15),%rcx
  mov  %rcx,(%rsp)                     \ a is at 0
  mov  0x0(%rsp),%r14
  push %r14                            \ a >r
  mov  0x10(%rsp),%r14                 \ b is at 8+8 now
  ...
```

| What | `rs_cells`, and `rs_slots` if it is another | Where it is counted |
|---|---|---|
| `>r` `2>r` `r>` `2r>` as a call or a copy | 1, 2, -1, -2 | `rs_count`, with `rs_table`, in `compile_ref` and `copy_word` |
| an item that `>r` took and that waits (`wait_held`) | 1 when it is pushed | `lay_held` |
| `do` `?do` | 2, on ARM64 1: a pair of registers | `forth_do`, behind the branch past the loop |
| `loop` `+loop` | -2, or -1 | `close_loop`: the count is again that of the branch in front of the loop |
| `leave` `unloop` | -2, or -1, for the way out only | `forth_leave`, `forth_unloop` |

The words are known by their xt, so it is the same if `postpone >r` or `compile,` lays them down.
`lay_rb`, on ARM64 `local_cell`, adds the count to the offset when the instruction is laid down. What waits
is on the return stack only from then on, so a load of a local that was put off has the right offset too.
On ARM64 a load that is taken back and laid down again behind the pushes has its offset corrected
(`wait_write`).

**The count holds for every way to a place.** The code goes on from a branch with the count of
the branch. So each branch has a note of it (`rs_note`), and where it lands `patch_forward` compares that
with the count there (`rs_join`). On x86-64 the note is in the four bytes of the branch's own offset, which are free until
it is patched. On ARM64 an offset has 19 bits in most branches, which is too few, so the note takes the whole
instruction, but for the seven bits that say which branch it is and what it tests. `rs_put` lays that down in the place
of the branch, and `rs_take` makes the branch of it again, for `patch_forward`. For a branch back it is in the [tag](Conditionals.md) of the `begin` or `do`,
above the lowest byte (`rs_tag`, `rs_back`). So it goes where the address goes, in whatever order
a program puts them. A way that has ended does not count (`RS_DEAD`): behind `exit`, `again`, `leave` and the
jump of `else`, `repeat` and `endof` there is none, until a branch lands. So this compiles:

```
: t {: a b :} a >r  b if  r> drop  exit then  b r> + ;
```

**What is refused,** in a definition with locals only, each with the word that was read last
behind the message:

| Message | When |
|---|---|
| `paths meet with unequal return stacks (this word has locals):` | two ways to a place have different counts, or a branch goes back to a place that no way led to |
| `the return stack is not as it was at the start of the word:` | at `{:` something from `>r` is still there, or something is missing, or ways with different counts have met in front of it (`rs_lost`) |
| `nothing of this word's own on the return stack (it has locals):` | `r>` `r@` `2r>` `2r@` with fewer items there than they take, or in a loop with fewer since its `do` (`rs_floors`, for up to 32 loops in one another), or `unloop` with fewer than two cells, on ARM64 with none (`rs_check`, `forth_unloop`) |
| `something left on the return stack (this word has locals):` | `;` or `exit` with something of the definition's own still there (`compile_return`) |
| `too much on the return stack (this word has locals):` | the count would go past 28672 (`RS_MAX`, `rs_step`) |

The count is kept in every definition, since a `{:` may come later. A `does>` starts it again from 0.
It has 16 bits, so `rs_step` keeps it within `RS_MAX` in both directions: a definition without locals that
goes past that has lost its count (`rs_lost`), as if two ways had met that do not agree. The `unloop`s since
the innermost `do` have 8 bits and stay at 255.

**What it does not see** is a called word that changes the return stack of its caller, as in
`: c r> drop ;`, and code that a program lays down by itself with `(code,)`. In a definition with a frame
those take what is there, which may be a local.

**The return stack goes back as a whole** after a fault, an `abort` or `quit`, and to the `catch` with a
`throw`, and so the frames go with it. A worker's return stack has 80 KB (`THREAD_RSTACK_SIZE`), 16 KB of which are for
frames.

##### What ARM64 Does Its Own Way With a Frame

- **A frame has a multiple of 16 bytes,** as the processor wants of SP, so that of an odd number of
  locals has a cell that is not used.
- **Two stores side by side are one `STP`** (`local_put`), if they are of neighboring locals and nothing is
  laid down between them: `0 to a 0 to b`, and the zeros of `{:`. `lay_local_at` is where the last one ends.
  `depth_step` clears it when it finds that the [count of items](#probes-left-out) does not hold, so the two are
  of one block and no branch lands between them.
- **`local_frame` takes the arguments in pairs from the top down,** with X9 and X12 for those that are in
  no register, so two cells are an `LDP` and an `STP`. If their number is odd the last is stored by
  itself: it is mostly in X20.
- **Two loads of locals side by side stay two.**
- **The load of a cell at SP is an `LDUR`** (`local_not_r`) where the register is X20: the push of an item and
  `ldr x20, [sp]` would be the instructions of `r@`, and `dis` would call it that.
- **A cell more than 32,000 bytes up takes two instructions** (`LOCAL_NEAR`): an `ADD` for the high part of the
  distance, and the load or the store with the rest.

`tests/block_cases.py` has two kinds for locals, `locals` and `localfaults`.

#### Locals Carried Round a Loop

**A loop that is [one block](#which-loops) has the locals that its body uses in registers
all the way round.** They are loaded in front of the loop, and what `to` has changed goes to the
frame behind it. On x86-64:

```
: sumsq ( n -- n' )  0 {: n acc :}  n 0 do  i i * acc + to acc  loop  acc ;
  ...                                  \ the frame, the bounds, `je` past it all, the index
  mov  0x18(%rsp),%rsi                 \ acc: it is at 8, and two cells of the loop are on top
head:
  lea  (%rbx,%rbp,1),%rdi              \ i i *
  imul %rdi,%rdi
  add  %rdi,%rsi                       \ acc + to acc
  add  $0x1,%rbx
  jno  head
  mov  %rsi,0x18(%rsp)                 \ stored once
  pop  %rbx
  pop  %rbp
```

and on ARM64:

```
  ...                                  \ the frame, the bounds, `b.eq` past it all, the index
  ldr  x1, [sp, #24]                   \ acc: it is at 8, and the pair of the loop is on top
head:
  add  x2, x27, x28                    \ i i *
  mul  x2, x2, x2
  add  x1, x2, x1                      \ acc + to acc
  adds x27, x27, #0x1
  b.vc head
  str  x1, [sp, #24]                   \ stored once
  ldp  x27, x28, [sp], #16
```

It is the same mechanism as for [items of the stack](#items-carried-round-a-loop), and a loop can have
both. What it adds:

1. **While the body is compiled** `local_fetch` and `local_store` note the reference or the `to`, as
   `NOTE_FETCH` or `NOTE_STORE` in the place of a type and the number of the local for the value. The code
   is the one with loads and stores, and stays if the loop is not carried.
2. **`carry_choose`** goes through what is noted: which locals there are, how often each is used, which
   are read before the first `to` in a round (`carry_first`), and which have a `to` (`carry_set`).
3. **In front of the loop** `carry_enter` lays down a load for each local that is
   read before it is changed. A local that has its `to` first is not loaded, and takes no
   register until then.
4. **The second time** each of these locals is an item, beside the queue. They are the oldest of those that
   are held (`carry_locals` of `wait_held`), so all that looks for a register that is in use sees them. A
   reference puts a copy of the item in the queue (`carry_local`), and `to` moves the newest item to the
   local: neither lays down anything but a probe that is missing. So a local can be a number, a sum or the
   index for a part of the round.
5. **The last reference before a `to`** takes the item itself, and nothing is left there until
   the `to`. So what is worked out from it can be worked out in its register. If both operands may be
   written, `alu_items` takes the register that the local has at the head on x86-64. ARM64 has
   [a rule for the result](#what-arm64-does-its-own-way-with-them).
6. **At the branch back** `carry_back` brings each local to the register it had at the head, together with the
   items of the stack. One that had none gets the register it is in, or one that is free
   (`carry_settle`).
7. **Behind the loop** `carry_leave` stores the ones in `carry_set`.

**Which locals.** The six registers for items, eight on ARM64, are for the cells of the stack that are loaded, which come
first, for the locals that are read first, and for the results of the body. The locals that are used
most are tried first, and of two that are used as often the one that came to that number first, up to
eight of them (`CARRY_LOCALS`). If the registers do not suffice, the one that is used least goes back to
the frame and the body is compiled again, until it fits (`.Lcl_fewer`). If it does not fit
with all of them in the frame, the loop stays as it was compiled first.

**The ways out.** `loop` and `+loop` have the stores behind them. Each other way out (`leave`, and
`unloop` with `exit`) ends the block, so a loop that has one is not carried, and neither is one with a call, an `if`
or `+to`, which runs `evaluate`. A `do` or `?do` that has no round jumps past the loads and
the stores.

**What can be seen.** Nothing, but for a program that reads the frame by address:

- **A fault** goes to the prompt, past any `catch`, and the return stack is where
  it was when nothing had a frame. A word that is started later fills its own frame before it reads it.
- **Ctrl-C** is a `throw`. The frame of the word with the loop goes, and the `catch` is in a word that made a
  call, so its own locals are in memory.
- **No other `throw`** comes from a loop like this, since that takes a call.
- What is left below the stack pointer after one of these is what the locals were before the loop,
  and not in the round that it stopped in.

##### What ARM64 Does Its Own Way With Them

- **A result goes to the register where it is wanted.** An instruction has a register for the result
  that need not be one of its operands. While what was noted is compiled again, `carry_to` says that a
  `to` comes next, and for which local. Then `reg_result` takes the register that this local has
  at the head, if nothing is in that any more. If something is, or if the local has none yet, it takes
  one that is free and that nothing has at the head (`carry_owned`). So a round of `a b dup to a + to b`
  is an addition and two moves, with no circle.
- **Neighbors in the frame are loaded with one `LDP` and stored with one `STP`.** `carry_enter` and
  `carry_leave` go through the locals in the order of the frame, with `local_get` and `local_put`.
  Both look at the instruction in front, which has to be of the same kind and to end at `lay_local_at`.
- **A word wants three of the eight registers free** (`wait_ready`), so five are for the cells and the
  locals when a word like `+` comes. A local without a value for a part of the round
  takes none.

`tests/block_cases.py` has two kinds for these, `localloops` and `localloopfaults`.

#### Locals Without a Frame

**A definition that is one block from `{:` to `;` has no frame.** The stack pointer
is not moved for it, and nothing goes to memory. The arguments are items where they
are. On x86-64:

```
: g ( a b c -- n )  {: a b c :} a b + b c + * ;
  mov  0x10(%r15),%rax                 \ probe: are there three?
  mov  0x8(%r15),%rsi                  \ a b +
  add  (%r15),%rsi
  add  (%r15),%r14                     \ b c +
  imul %rsi,%r14                       \ *
  add  $0x10,%r15                      \ two items fewer
  ret
```

and on ARM64:

```
  nop                                  \ no return address to save
  ldr  xzr, [x19, #16]                 \ probe: are there three?
  ldp  x1, x2, [x19], #16              \ b and a, and two items fewer
  add  x2, x2, x1                      \ a b +
  add  x20, x1, x20                    \ b c +
  mul  x20, x2, x20                    \ *
  nop
  ret
```

It is what the body of a [loop that carries its locals](#locals-carried-round-a-loop) does, for all
that comes after `{:`, and it uses the same notes:

1. **At `{:`** `whole_keep` copies the state of the queue, all from `wait_state` to `wait_state_end`, and
   the code pointer. The frame is laid down as [above](#locals), and `whole_begin` starts the
   notes, with `carry_on` = `CARRY_NOTE` + `CARRY_WHOLE`.
2. **Up to `;`** the code is the one with the frame. All that ends a block clears `carry_on`, as it does
   for a loop, and a loop takes the notes for itself.
3. **At `;`,** which the interpreter lets find the queue as it is, `whole_end` goes back to that state. It lays
   down the probe for the arguments if one is needed, and moves them from the queue to the items that are
   held, as the oldest of them (`carry_locals`). Nothing that `>r` took is held there, as `{:` refuses that. A local after the `|` is the number 0. Then `carry_replay` compiles what is noted, with
   `carry_on` = `CARRY_LAY` + `CARRY_WHOLE`.
4. **Behind that** the locals are forgotten. `locals_count` is 0, so `compile_return` has nothing to
   release, and what is left in the queue is written out as at any `;`.

A reference is a copy of the item, and `to` puts the newest item in its place. So a local can be a cell,
a number or a sum, and `5 7 {: a b :} a b *` compiles as `35`. **A local that is not read any
more has no register:** its last reference before a `to`, or before the end, takes the item itself, and
an argument or a value from `to` that nothing reads is dropped (`local_next`, `local_unread`). Its probe or its load
is laid down all the same.

**The definition keeps its frame,** and its code is the one it has without all this, if

- there is a call (as in `/`, which calls `/mod`), a branch, a loop, an `exit`, `+to`, `[ ]`, a copied
  primitive such as `um*`, or anything else behind `{:` that [ends a block](#writing-out), the end of a
  typed line among them. In a file the definition can go on over lines;
- it has more than eight locals (`CARRY_LOCALS`), or more than 64 items and words behind `{:` (`CARRY_MAX`);
- it runs out of registers the second time, so that something is written out on the way, or something that `>r` took
  is still held at the end. Then `whole_end` goes back once more, and lays down the frame and what is noted
  as it was the first time;
- a program runs `{:`, or optimizations are off.

What comes in front of `{:` does not matter: it may have calls and branches.

**What can be seen.** After a fault the memory where a frame would have been does not have the locals of such a
word. The stack pointer is what it was, and the stack, the message and the stores in front of the fault are the
same. A chain of calls that ends in such a word takes that much less of the stack with the frames.

**What ARM64 does its own way:**

- **`whole_keep` keeps two instructions as well,** the last one in front of `{:` and the last that had to do
  with a stack cell (`lay_cell_at`), and `whole_back` puts them back. What is laid down behind them can
  change both: the last result is taken back when the items are
  [written out](#writing-out), and a load can become an `LDP` or be made to move X19.
- **Nothing says where a value for `to` is to go** (`carry_to` is 0). There is no head of a loop to be ready for, so
  `reg_result` takes the register that any result gets, X20 if it is free.
- **Such a word has no BL,** unless there is one in front of `{:`, and so
  [saves no return address](#arm64-no-saved-return-address-without-a-call). The same holds as for any other
  word: `>r`, `r>` and `r@` are no obstacle if they stay with what the word has put there itself.

The kinds `locals` and `localfaults` of `tests/block_cases.py` have about as many words that are one block
as others, and say how many had no frame.

#### Adding a Word

A word that works on items has a `K_` code in its `DEFWORD`, on both architectures, and a row
in `known_table`: the routine, and a value that sets it apart from others with the same
routine. `model_word` calls the routine with a probe laid
down in front of it if one is needed, with that value in RBP or X24, and with the queue neither
full nor short of registers. The routine

1. calls `operands` with the number of operands in ECX or X2. RBX or X23 is where the deepest of
   them is, and each is 16 bytes, a value and a type;
2. lays down its code, with these to help it:

| x86-64 | What it does with the item at RSI |
|---|---|
| `own` | has it in a register that nothing else is in, R9, to be written |
| `item_reg` | has it in a register, which others may be in as well |
| `item_val` | makes it something that `lay_val` can have as an operand, by way of the register in R9 if it is an index, a number or a sum |
| `reg_new` | R9 = a register that is free |
| `item_in` | says that it is now in R9 |
| `lay_val`, `lay_mem` | an instruction with an item for its operand, or with what the item is the address of |

| ARM64 | What it does with the item at X3 |
|---|---|
| `item_reg` | has it in a register, X2, which others may be in as well |
| `item_rm`, `item_rn` | X2 = a register with it for an operand: the one it is in, or X4 with a number, an address or an index made there. `item_rm` gives XZR for a 0 |
| `reg_new` | X2 = a register that is free |
| `item_in` | says that it is now in X2 |
| `two_registers` | for the two items at X23: their registers go into the instruction in W5 |
| `lay_over` | the instruction in W5, but for the register of its result. That is a new one, and an item in place of the X6 newest |
| `lay_mem`, `lay_base` | the load or store in W4 at what the item is the address of, or a register and an offset for that |

3. leaves the results in the queue, and `wait_count` to match.

A word that needs more new registers than `wait_ready` sees to, or lays down more than
`WAIT_ROOM` bytes with the writing out, has to say so there or in `wait_room`. On x86-64
`tests/check_kept_registers.py` has a list of the routines that use RBX and RBP without keeping
them, `INNER`, and a new routine goes there. On ARM64 these routines hand each other nothing in
X27 and X28.

### Adding a Type

A new kind of item needs a type and a way to write it out: a case in `lay_to` on x86-64 and in
`item_to` on ARM64, which bring any item to a register. `known_word` has to see that
`known_fold` gets none, unless it is a number or an address. `wait_flag` keeps a comparison
from all of them.

## Tail Calls

When the last thing a definition does is call a word, itself or as the last item of a
[short word](#short-words-compiled-in-place), it jumps to that word
instead. The callee then returns straight to the definition's caller. The same
holds for the way out that `exit` compiles.

```
x86-64:                             ARM64:
  call foo                            bl  foo
  <release the locals>                <release the locals>
  ret                                 ldp x29, x30, [sp], #16
                                      ret
becomes                             becomes
  <release the locals>                <release the locals>
  jmp foo                             ldp x29, x30, [sp], #16
                                      b   foo
```

It saves one byte on x86-64 and four on ARM64, and the return stack space of one
return address (two cells on ARM64). `compile_return` does it, for `;` and
`exit`: it takes the call back, compiles the release of the locals if there are
any, and compiles the jump.

### Which Returns Are Converted

`compile_return` converts a return when all of these hold. Both architectures
apply the same rules, so they convert the same returns.

- **A call that may be a jump was the last thing compiled.** `compile_call_tail`
  notes where such a call ends (`tail_end`), and the note counts only while the
  code pointer is still there. A number, a value, a copied primitive or inline data after the
  call ends it. So
  does the return that follows `(does>)` in a defining word, which is not
  compiled this way.
- **No branch lands on the return** (`tail_join`). In `if foo then ;` the path
  that skips `foo` needs the return, so it stays, and `foo` stays a call.
- **The callee is safe to jump to** (`tail_judge`, below).
- **No code was laid down by hand** in the definition so far (`tail_by_hand`).
  `(code,)` sets this while a definition is open. The last bytes could be anything.
  `,` `c,` and `allot` do not: they lay down data, which is not in the code.
- **The switch is on.**

### Which Callees Are Safe

A word that was jumped to finds its caller's return address missing. Most words
never look. One that ends in `r> drop`, to return past its caller, would return
past one word too many.

So each colon word carries a flag, `F2_CLEAN` (Flags2 bit 4): the word touches no
return address but its own, **and calls only words of which that is true**. The
second half is what makes it sound, since a word three calls down can drop as
many return addresses as it likes.

| Callee | A call to it may become a jump | Leaves the caller clean |
|---|---|---|
| clean colon word | yes, if it is a call | yes |
| colon word that is not clean | no | no |
| primitive | yes, if it is a call | yes |
| primitive with `F2_CALLED` | no | no |
| `does>` child of a clean defining word | yes, to the code after `does>`, if it is a call | yes |
| `does>` child of another defining word, if the code after `does>` is [short](#the-code-after-does) | yes, if it is a call | yes |
| any other `does>` child | no | no |
| deferred word | no | no |
| constant, `create`d word, value | there is no call | yes |
| a bare xt, from `compile,` | no | no |
| the definition itself, by `recurse` | yes, if it is clean | yes |

A deferred word can be given any action, and `execute` runs any xt, so neither
is ever a jump. An action or an executed word that ends in `r> drop` therefore
leaves the word that ran it, wherever in the definition that was.

`F2_CALLED` (bit 5) marks the primitives that depend on having been called:
`>r` `r>` `r@`, `2>r` `2r>` `2r@` and `lit`, which work on what is under their own return address,
and `execute`. The first six are normally copied and not called. The flag still
says that what they take may be the return address of the definition they are in. The runtime of `does>` depends on it too. It has no
header, and the compiler calls it itself with a plain `compile_call`. A new
primitive that pops, moves or reads past its own frame, or jumps to an xt, needs
the flag: it goes in the `type` argument of `DEFWORD`. `tests/check_called_primitives.py`
follows every path through every primitive in both `core.s` files and fails the
integration suite if a flag is missing, or is there for nothing.

The compiler's own calls to helpers use `compile_call_tail` where the helper is
an ordinary primitive, such as the `type` that `."` ends with, and
`compile_call` where it is not.

### What Makes a Definition Unclean

`tail_unclean` collects it while the definition is compiled, and `;` sets
`F2_CLEAN` in the header if nothing did. The flag is kept with the switch off as
well, so that a word compiled then can be called by one compiled later with the
switch on.

- A callee that is not clean, from the table above.
- `j` with no loop open: it reads what is on the return stack, which is a return
  address. With one loop open it reads what that loop saved, and `i` reads two
  registers ([Conditionals.md](Conditionals.md), "Counted Loops").
- **An `unloop` too many.** The compiler knows how many `do` loops are open
  (`do_depth`) and counts the `unloop`s since the last way out (`tail_unloops`).
  More `unloop`s than loops take return addresses off. So does a branch, or a
  place a branch lands, between an `unloop` and its `exit`: from there on the
  count would be different on different paths, so any such definition is not
  clean. `unloop unloop exit` out of two loops is clean.
- `exit` with a loop still open.
- **Code laid down by hand**, `[ $58 1 (code,) ]`, which nothing here can
  judge. A return that an earlier `exit` had already converted stays a jump. That
  is safe, since what matters there is the callee.

### Tail Recursion

`recurse` is a call to the open definition, so it may be a jump if the definition
is clean, and that is known only at `;`. A `recurse` right before `;` is decided
there. For `recurse exit` the compiler lays down the plain call and return, notes
where they are (`tail_self_sites`, at most 16 in a definition; any more stay
calls), and `tail_self_exits` rewrites them at `;`. The return that is left behind
such a jump is never reached. The I-cache flush in `;` covers the whole
definition, so it covers these.

A clean word that calls itself last runs in constant return stack, however deep.
With the switch off it does not, and can overflow.

## Defining a Word: `:` and `;`

### COLON (`:`)

When `:` executes, it:

1. Notes where the dictionary is, for error recovery (see
   [Dictionary Records](#dictionary-records))
2. Parses the next word (the new word's name)
3. Aligns the code pointer to 16
4. Builds a dictionary header at `header_here`, in the header region:
   - Link pointer (8 bytes) = current LATEST
   - Flags+len byte (1 byte) with F_HIDDEN set, and Flags2 (1 byte)
   - Name, lowercased (N bytes)
   - Alignment padding to 8 bytes
   - Code pointer (8 bytes) = where the code will start, in the code region
   - Code length placeholder (4 bytes, filled by `;`)
   - Where the source is (8 bytes)
   - 0 (4 bytes): not a short word, so far
5. On ARM64: compiles the prolog (`STP X29, X30, [SP, #-16]!`)
6. Updates LATEST to the new entry, and puts the entry at the start of its
   [chain](Dictionary.md#the-chains)
7. Starts the list of what the word is made of (see
   [Short Words](#short-words-compiled-in-place))
8. Sets STATE = compiling

The HIDDEN flag prevents the partially-defined word from being found by
FIND during its own definition.

### SEMICOLON (`;`) — IMMEDIATE

When `;` executes (it runs even in compile mode because it is IMMEDIATE):

1. Does nothing if no definition is open (LATEST is not hidden and STATE == 0).
   STATE alone does not decide, since `[` makes it 0 inside a definition
2. Compiles the way out: the release of the locals, if there are any, and
   - x86: RET (1 byte), or JMP in place of a last CALL
   - ARM64: LDP + RET (8 bytes), or LDP + B in place of a last BL
3. Sets F2_CLEAN if nothing in the definition ruled it out, and turns any
   `recurse exit` in it into a jump. A short word, or one with short code after its
   `does>`, gets its list behind the header. On
   ARM64, if the definition is clean and
   no call is left in it, the STP and each LDP become NOPs
4. Calculates code length = code pointer - code start, and refuses a definition
   with more than 1 MB (`MAX_DEFINITION`)
5. Writes code length to the placeholder reserved by `:`
6. Clears F_HIDDEN on the new entry (makes it findable)
7. Sets STATE = 0 (back to interpreting)

## Inline Literals: LIT

A cell inside a definition that something later reads back is compiled as
inline data using the LIT primitive: the xt that `[']` holds and the header that
`POSTPONE` does, for `dis` to name.  `compile_literal` emits a CALL/BL to `forth_lit` followed by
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
3. Puts LATEST, HERE, the header pointer, the code pointer and the string pointer back
   to where they were before `:` started building the header

This per-definition rollback ensures that:

- The partial definition is fully discarded, with the text of its strings and any
  data it laid down
- Earlier completed definitions on the same line are preserved
- The user returns to a clean interpret-mode prompt

Example:

```
: FOO 42 ; : BAR typo
```

FOO completes successfully.  BAR hits `? typo`, rolls back BAR only.
FOO survives and is callable.

### Dictionary Records

Where the dictionary is takes more than one pointer, and a rollback has to move
them all. A record holds them, `DICT_RECORD` bytes:

| Cell | |
|---|---|
| `DR_LATEST` | the newest header |
| `DR_HERE` | HERE, the end of the data region in use |
| `DR_STRINGS` | the end of the string region in use |
| `DR_CODE` | the code pointer, the end of the code region in use |
| `DR_HEADERS` | the end of the header region in use |

`dict_save` fills one in and `dict_restore` goes back to it. **They are the only
code that knows what is in a record,** so another pointer means a change to those
two and to nothing that calls them. In Forth they are `(dict-save) ( a -- )` and
`(dict-restore) ( a -- )`, and `(dict-record) ( -- u )` is the size.

| Record | Taken | Gone back to |
|---|---|---|
| `dict_anchor` | when a header is begun, at `;`, at every prompt, after `(dict-restore)` | when an error gives up a definition, and by the fault handler |
| `dict_open` | when a header is begun | by `drop_partial_header`, for a definition that is still open |
| `session_mark` | at the end of `core.fs` | by `-session`, `reload` and their kin |
| the body of a `marker` | when the marker is made | when it runs |

The anchor moves on at every prompt, so in a definition of several lines it is in
the middle. `dict_open` stays at the start. `drop_partial_header` runs on every
route that abandons a definition, and gives back all it took.

`dict_restore` also takes the headers that go out of the [chains](Dictionary.md#the-chains)
that FIND walks. Headers are built at rising addresses and a chain has its newest
first, so for each chain it drops entries from the start until one is below
the record's `DR_HEADERS`. It does so before it moves any pointer, as the next header is
built over the ones that went. A record can also be ahead of where the dictionary
is: `-session` does not move the anchor, so a fault later on its line brings the forgotten words back.
Then the chains are filled anew from the list.

`dict_restore` writes LATEST last. A Ctrl-C can land between any two of its
instructions, and until LATEST has moved the definition is still seen to be open
and is dropped again.

## Where Code Goes

Machine code has a region of its own, 64 MB (`CODE_SPACE_SIZE` in `src/config.inc`),
apart from the text of strings, from headers and from data. [Dictionary.md](Dictionary.md#the-regions)
describes all four. The register that every emitter writes through (R13 on x86-64, X21
on ARM64) is the **code pointer**. HERE is a cell in memory, `data_here`, and no
emitter uses it.

- **`here` `,` `c,` `allot` and `create` mean data,** inside a definition too. In
  `: t [ 5 , ] ... ;` the 5 goes to the data region, and the code of `t` is the
  same as without it.
- **`(code-here) ( -- a )`** is the code pointer, and **`(code,) ( x u -- )`** lays
  the low `u` bytes of `x`, the lowest first, as code, for a definition with
  machine code in it by hand. `u` is 0 to 8 and is not checked. `help` lists
  neither.
- **Every emitter begins with `CHECK_CODE n`.** If `n` more bytes would not fit it
  goes to `code_full`: the message is `code space full`, and the definition is
  dropped.
- **The code region is readable, writable and executable,** which
  `platform_init_guard_pages` asks of `mprotect` at startup. The data region, the
  headers, the strings and the stack are not executable. A jump into data is
  reported as any wild jump is, with `invalid memory address`.
- **Code starts on a multiple of 16.** What a word does to a loop's place in the
  cache lines is then a whole step or nothing.
- **ARM64 reach:** a `BL` from the last byte of the region to the first of `.text` has to
  span less than 128 MB. The region is placed right behind the program's own
  variables for that, and the assembly stops with an error if it is made larger
  than 64 MB.

## I-Cache Flush (ARM64)

On ARM64, writing code to the code region updates the data cache but not
the instruction cache.  Without an explicit flush, the CPU may execute
stale or zeroed instructions, causing intermittent "Illegal instruction"
crashes on real hardware (QEMU and x86-64 are unaffected).

`forth_semicolon` calls `platform_flush_icache` after compilation to
clean the D-cache and invalidate the I-cache for the compiled range.
See [Platform_Layer.md](Platform_Layer.md#i-cache-coherency-arm64) for
the full technical details.

## Dictionary Chain

The static dictionary includes these compiler-related entries:

| Entry          | Word        | Flags                   | Purpose                        |
|----------------|-------------|-------------------------|--------------------------------|
| dict_lit       | lit         | HIDDEN                  | Runtime literal (not callable) |
| dict_colon     | :           | (none)                  | Start a new definition         |
| dict_semicolon | ;           | IMMEDIATE, COMPILE_ONLY | End a definition               |
| dict_immediate | immediate   | (none)                  | Mark latest word as immediate  |
| dict_tick      | '           | IMMEDIATE               | Find xt / compile xt           |

The first four follow `dict_bye`, and `dict_tick` comes after the return stack
words.

## Compiler Variables

| Variable             | Purpose                                          |
|----------------------|--------------------------------------------------|
| `state`              | 0 = interpreting, non-zero = compiling           |
| `colon_code_len_addr`| Address of code_len field to fill when `;` runs  |
| `dict_anchor`        | where an error goes back to: a [record](#dictionary-records) |
| `dict_open`          | where the newest header was begun: another       |
| `do_depth`           | how many DO loops are open                       |
| `leave_count`, `leave_stack` | the LEAVE branches waiting for their loop to end, at most 32 (`MAX_LEAVES`) |
| `locals_count`, `locals_names` | the locals this definition has declared  |
| `tail_end`, `tail_target` | where the last call that may become a jump ends, and what it calls |
| `tail_join`          | where a branch last landed                       |
| `tail_unloops`       | `unloop`s since the last way out                 |
| `tail_unclean`       | true once something has ruled out `F2_CLEAN`     |
| `tail_by_hand`       | true once code has been laid down by hand        |
| `tail_self_count`, `tail_self_sites` | each `recurse exit` in the definition, at most 16 (`MAX_SELF_EXITS`) |
| `wait_count`, `wait_items` | what is waiting to be compiled: at most 8 (`MAX_WAITING`), each a value and a type |
| `wait_taken`         | how many items of the stack are in the queue, or used up |
| `wait_held`          | how many items `>r` has taken, at most 4 (`MAX_HELD`). They are in front of `wait_items` |
| `wait_compare`, `wait_need` | the `K_` code of the comparison that waits, and how many items it has to probe for |
| `lay_bias`           | while items are written out, how far DSP has moved |
| `wait_late`, `wait_late_reg`, `wait_late_item`, `lay_flags` | x86-64: the load that waits, its opcode, where to, and where from, and that the flags are kept while items are written out |
| `lay_cell_at`, `lay_result_at`, `lay_result_reg`, `lay_keep` | ARM64: the last instruction that has to do with a cell, the end of the last result and its register, and which registers are still wanted when all is written out, a bit each |
| `wait_direct`        | true while the interpreter runs a word with `F2_WAITS` |
| `rs_note`            | the count of [what is on the return stack](#what-is-on-the-return-stack) (`rs_cells`, on ARM64 `rs_slots`), the `unloop`s since the innermost `do` (`rs_unloops`), and whether no way leads here (`RS_DEAD`), all in 32 bits |
| `rs_lost`, `rs_locals`, `rs_dest`, `rs_floors` | whether ways with different counts have met, whether there was a `{:`, the note in the tag that was looked at last, and the count behind each open `do` |
| `carry_rs`           | `rs_note` at the head of the loop that is compiled again |
| `lay_local_at`       | ARM64: where the last load or store of a local [ends](#what-arm64-does-its-own-way-with-a-frame), or 0 |
| `carry_on`, `carry_head`, `carry_at` | whether the body of a loop is being noted or compiled again, where it begins, and where the code pointer was after the last word of it |
| `carry_count`, `carry_items` | what is noted, at most 64 (`CARRY_MAX`), each a value and a type or an xt and a header |
| `carry_sure`, `carry_under`, `carry_seen` | how many items may be loaded in front of the loop, how many are known in front of `do`, and whether the body has used an address |
| `carry_reads`, `carry_changed`, `carry_homes` | the cells that the body reads and changes, a bit each, and the register of each at the head |
| `carry_total`, `carry_number`, `carry_uses` | how many locals the body uses, which they are, the one that is used most first, and how often |
| `carry_first`, `carry_set` | the locals that are read before the first `to` in a round, and those that have a `to`, a bit each |
| `carry_want`, `carry_locals`, `carry_local_homes` | how many of them are to be in registers, how many are among the items that `wait_held` counts, and the register of each at the head |
| `carry_to`           | whether what is noted next is a `to`. On ARM64 that is where in `carry_local_homes` the register of its local is, or 0 |
| `carry_addr_total`, `carry_addr_list`, `carry_addr_uses` | ARM64: how many addresses the body makes, which, and how many instructions a round spends on each. The most first |
| `carry_addr_want`, `carry_addrs`, `carry_addr_regs`, `carry_addr_mask` | ARM64: how many of them are to be in registers, how many are, and in which |
| `carry_addr_tried`, `carry_only` | ARM64: whether the body has been compiled again with them, and whether the loop has nothing else to carry |
| `body_count`, `body_items`, `body_kinds` | the list of what the definition is made of, at most `INLINE_MAX` items, and which are numbers. The count is -1 if there is to be no list |
| `body_at`            | the code pointer behind the last item |
| `optimize`           | the off switch, `(optimize)` in Forth            |

### Saving and Restoring the Compiler's State

All of these except `optimize` sit in one block, `compiler_state` in
`core.s`. `compiler_state_save` copies it to a buffer of `COMPILER_STATE_SIZE`
bytes and `compiler_state_restore` copies it back, so that a definition can be
compiled inside another. Nothing calls them outside the unit tests.

`tail_reset` clears the `tail_` cells, the loop state, the count of the return stack and the waiting items, and sets
`body_count` to -1. `:` and `:noname` start
from it, and `;` and every path that gives up a definition end with it.

The block is not everything. A nested definition also has to deal with:

- **LATEST.** The open header is LATEST with `F_HIDDEN` set. `build_header`
  refuses to start a definition while one is open, `;` clears the flag on
  LATEST, and `drop_partial_header` unlinks one hidden header, not two.
- **The code pointer.** The inner code lands in the middle of the outer code, which has to
  jump over it.
- **The string pointer.** The inner definition's text follows the outer's, which is
  no trouble unless the outer one is given up and the inner one kept.
- **The data stack.** Open control flow is on it, as address and tag pairs
  between DSP and `colon_dsp`. It can stay there: a new `colon_dsp` below it
  hides it from the inner definition.
- **The recovery anchor.** `dict_anchor` is one global
  anchor and not a snapshot of the open definition. `;`, every prompt and
  `(dict-restore)` move it forward, so after an inner `;` it points inside the
  outer definition until the block is restored.
- **Source spans.** `cur_source_id` and `cur_line_off` say where the input is,
  and are stamped into a header as it is built. `src_finalize` fills in the
  length at the end of the line and stops at the first header that has one.
- **A load.** `incl_entry_latest` and `incl_entry_state` say what was open when
  the file began. `forth_included` keeps them in its own frame.
- **An error.** Every abort path resets the block for one definition, the
  outermost.
- **The capture log.** `(pend)`, `(cap-latest)` and `(cap-used)` in `core.fs`
  follow a typed group of lines, not a definition.
- **The locals frame.** `;` and `exit` compile the code that releases it from
  `locals_count`, so the inner definition starts from 0.

## Internal Helpers

These are not in the dictionary — they are called by the compiler
internally:

| Helper            | x86-64        | ARM64         | Purpose                    |
|-------------------|---------------|---------------|----------------------------|
| `compile_word`    | what the word takes: 5 for a call | what the word takes: 4 for a call | Compile a reference to a word, by its type |
| `compile_ref`     | the same      | the same      | The same, and may leave a number, an address or a comparison waiting |
| `wait_push`       | nothing       | nothing       | Add a number or an address to what waits |
| `wait_flush`      | each item's   | each item's   | Write out everything that waits |
| `wait_flag`       | 4-35 bytes    | 8-28 bytes    | Compile a comparison that waits as its flag |
| `compile_test`    | from 9 bytes  | from 4 bytes  | The branch of `if`, `while`, `until` and `of`, with a comparison if one waits. What else waits is written out in it |
| `body_replay`     | each item's   | each item's   | Compile a short word in place of a call to it |
| `body_ref`, `body_number` | nothing | nothing     | Add a word or a number to the list of what the definition is made of |
| `body_keep`       | nothing       | nothing       | At `;`: keep that list behind the header |
| `known_word`      | what it takes | 0-44 bytes    | Fold a primitive, let a comparison wait, or compile it with its operands where they are |
| `carry_loop`      | the body and the end of the loop | the same | At `loop` and `+loop`: compile the body again with its items in registers |
| `compile_call`    | 5 bytes/call  | 4 bytes/call  | Emit CALL/BL at the code pointer |
| `compile_call_tail` | 5 bytes/call | 4 bytes/call | The same, for a call that may become a jump |
| `tail_judge`      | nothing       | nothing       | Decide that for a word, from its header |
| `compile_return`  | 1 byte, or 5 for the call's 5 | 8 bytes, or 8 for the call's 4 | The way out of a definition: a return, or a jump in place of the last call |
| `compile_ret`     | 1 byte        | 8 bytes       | Emit RET or LDP+RET epilog |
| `compile_literal_imm` | 13/14/17 bytes | 8-20 bytes | Build a value into an immediate — no call |
| `compile_literal` | 13 bytes      | 12 bytes      | Emit CALL LIT + 8-byte value, a cell that `dis` reads back |
| `data_stub_open`  | 8 + 20 bytes  | 8 + 16 bytes  | After a header: room for the record's address and the stub of a data word |
| `data_stub_close` | 16 bytes      | 16 bytes      | Lay down the stub and the record, and finish the header |
| `data_record`     | nothing       | nothing       | Find the record of an xt, or say that it is no data word |
| `compile_prolog`  | n/a           | 4 bytes       | Emit STP prolog (ARM64 only) |
