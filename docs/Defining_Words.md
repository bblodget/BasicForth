# BasicForth — Defining Words

Defining words create new dictionary entries with compiled code.
BasicForth follows the Subroutine Threaded Code (STC) approach — each
defining word compiles real machine code into the dictionary entry, so
calling the defined word executes native instructions directly.

That code is the word's **stub**. It runs when the word is typed, ticked and
executed, or reached by `compile,`. A definition that names a constant, a
variable or another data word does not call the stub: the compiler reads the
word's data and does the same work in place. See
[Compiler.md](Compiler.md#words-compiled-in-place).

## Dictionary Entry Layout

Every word in the dictionary has this layout:

```
[Chain:8][Link:8][Flags+Len:1][Flags2:1][Name:N][align8][CodePtr:8][CodeLen:4][source:8][Body:4]
```

| Field    | Size    | Description                                       |
|----------|---------|---------------------------------------------------|
| Chain    | 8 bytes | Pointer to the next older entry in the chain where `find` looks for the name (or 0), see [Dictionary.md](Dictionary.md#the-chains) |
| Link     | 8 bytes | Pointer to previous dictionary entry (or 0). The entry's address is that of this field |
| Flags+Len| 1 byte  | Upper bits = flags, lower 5 bits = name length    |
| Flags2   | 1 byte  | Word-type code (low nibble, see below) + four flags for the compiler |
| Name     | N bytes | Word name, in lower case (the lookup is case-insensitive) |
| align    | 0-7     | Padding to 8-byte boundary                        |
| CodePtr  | 8 bytes | Pointer to the start of compiled code              |
| CodeLen  | 4 bytes | Length of compiled code in bytes                   |
| source   | 8 bytes | Where the definition was read: file, length, offset |
| Body     | 4 bytes | Whether this is a short word, and then a cell for each thing it is made of follows ([Dictionary.md](Dictionary.md#what-a-short-word-is-made-of)) |

The `build_header` helper creates this structure. It is shared by `:`,
CREATE, and CONSTANT — each calls `build_header` then compiles different code.

The header is in the header region and the code in the code region
([Dictionary.md](Dictionary.md#the-regions)). The code of a colon word starts on a
multiple of 16. That of a constant, a variable or another data word starts 8 bytes
behind one, with the address of its record in between. Nothing works out where the
code is from where the header is: everything goes through CodePtr.

### The Type Code

The low nibble of Flags2 says what kind of word this is. The compiler picks
how to compile a reference to the word by it (`compile_word`, see
[Compiler.md](Compiler.md)), `to` and `is` check their target against it, and
`see` and `action-of` read it.

| Code | Name         | Set by |
|------|--------------|--------|
| 0    |              | `build_header`, so `:` and every assembly primitive |
| 1    | `T_DEFER`    | `defer` |
| 2    | `T_VALUE`    | `value` |
| 3    | `T_NONAME`   | `:noname` |
| 4    | `T_CONSTANT` | `constant` |
| 5    | `T_CREATE`   | `create`, and so `variable`, `2variable` and anything else built on it |
| 6    | `T_DOES`     | the runtime half of `does>`, on the word it changes (`2constant` is one) |

Each defining word sets its code when the word is complete, just before it
clears HIDDEN. 0 is always a safe answer: it means plain code, to be called, or compiled
in place if it is a short word.

### The `redefined` note

`build_header` is also where a redefinition is noticed, since every defining
word passes through it. One lookup of the new name, in two forms:

- **At the prompt:** `redefined foo ` inline, for any name already defined.
- **Inside a file:** one line on stderr, `lib.fs:12: redefined foo (was in
  other.fs)` or `(was built in)`, and only when the earlier definition came
  from elsewhere. The earlier header's `SrcId` decides: equal to the file now
  loading is that file's own word (a reload, a module replay, a second
  definition further down) and is quiet; `0` is a word typed at the prompt,
  or one from past the 64-file source table, and is quiet; `65535` is an
  assembly primitive; anything else names a file in the source table.

Each distinct file-load note prints once per session. The loader keeps a key
for every note it has printed (a hash of the name, the earlier definition's
`SrcId` and the loading file's), 256 of them, and stays quiet on a match. That
is what keeps a module reload silent: `reload` forgets the session and replays
the file, so every definition in it meets the same earlier definition again.
A collision added to the file since has a new key and is reported.

`core.fs` at boot is exempt outright: `main.s` sets `boot_load` around that one
load, so startup does not pay for the lookups. `(redef-quiet)` is a one-shot
skip of the next note, armed by `:e`, whose whole job is redefinition.

## Data Words

A constant, a variable or other `create`d word, a value, a deferred word and a
word that `does>` has changed all have **the same code**. What makes them differ
is two cells of data, the word's **record**:

| Kind | First cell: what it pushes | Second cell: the code it goes on to |
|---|---|---|
| constant | the number | a return |
| `create`, `variable` | the address of the body | a return |
| value | its contents; `to` writes them | a return |
| deferred word | the xt of its action; `is` and `defer!` write it | `execute` |
| `does>` child | the address of the body | the code after `does>` |

The stub pushes the first cell and jumps through the second. The address of the
record is in the 8 bytes in front of the code, at xt-8.

**x86-64** (20 bytes):
```
xt-8:      .quad record
Offset 0:  sub  $8, %r15                ; 4 bytes
Offset 4:  mov  %r14, (%r15)            ; 3, the top item goes to memory
Offset 7:  mov  record(%rip), %r14      ; 7, the first cell is the new top
Offset 14: jmp  *record+8(%rip)         ; 6
```

**ARM64** (16 bytes):
```
xt-8:      .quad record
Offset 0:  LDR X9, xt-8                 ; the address of the record
Offset 4:  STR X20, [X19, #-8]!         ; the top item goes to memory
Offset 8:  LDP X20, X10, [X9]           ; both cells: the first is the new top
Offset 12: BR  X10
```

- **Nothing that changes is in the code.** `to`, `is` and `defer!` write the first
  cell and `does>` the second.
- **Whatever has an xt or a header finds the record** through xt-8: `>body`,
  `to`, `is`, `defer!`, `defer@`, `action-of`, `does>`, `dis`, and the compiler.
- **Nothing assumes where the record is.** `data_stub_close` decides, in one
  place: at HERE, on a cell boundary, in the data region. The ARM64 stub gets
  the address from its own code and so reaches a record at any distance; the
  x86-64 one reaches 2 GB.
- **An aligned cell** is written and read in one piece on both architectures, so a
  thread that reads a value while another runs `to` gets the old one or the new.

`data_stub_open` (after `build_header`) makes room for the address and the stub,
and `data_stub_close` lays down both and the record, fills in CodeLen and the type
code and clears HIDDEN. `data_record` says for any xt whether it is a data word's,
by looking for the stub.

A record takes 16 bytes of data. In the code region its address takes 8 and the stub 20
or 16, and what follows starts on a multiple of 16.

## CREATE

`CREATE ( "name" -- )`

Parse a name, build a dictionary header, and make a data word that pushes the
**data field address**. Does not enter compile mode. The data field starts right
behind the record, at HERE, always on a cell boundary.

## CONSTANT

`CONSTANT ( x "name" -- )`

Pop a value from the stack, parse a name, build a dictionary header, and make a
data word that pushes the value. CONSTANT has no data field.

## VARIABLE

`VARIABLE ( "name" -- )`

Defined in `core.fs` as:

```forth
: variable  create 0 , ;
```

Creates a word via CREATE with one cell (8 bytes) of data space, which
holds 0. At runtime, the word pushes the address of that cell.

## DOES>

`DOES> ( -- )` — IMMEDIATE, COMPILE_ONLY

Attaches custom runtime behavior to words made by CREATE. Used inside
defining words to specify what the defined word does when executed.

### Two-Phase Behavior

**Phase 1 — Compile time** (when the defining word is compiled):

DOES> is IMMEDIATE, so it executes during compilation. It:

1. Compiles `CALL/BL forth_does_runtime` — the runtime helper below
2. Compiles epilog+RET — ends the defining word's normal code path
3. On ARM64: compiles a prolog (STP) for the does-body
4. Starts the list of what the does-body is made of (see "The Code After does>" in
   [Compiler.md](Compiler.md)), and returns — subsequent words compile into the does-body
5. `;` closes the does-body as it does any definition: epilog+RET, or a jump to
   the last word called. The RET of step 2 is never a jump: `(does>)` finds the
   does-body right behind it.

**Phase 2 — Run time** (when the defining word executes):

The `(does>)` runtime helper:

1. Calculates the does-body address from its return address
2. Finds the record of LATEST, the most recently defined word
3. Stores the does-body address in the record's second cell
4. Sets the word's type code to `T_DOES`, so a reference compiled from then on
   pushes the data field address and calls the does-body, or has what a short does-body
   is made of in place of the call
5. Returns normally to the defining word's caller

No code is written. The stub is the same before and after, so an xt taken earlier
and a call compiled earlier both reach the does-body, and a second `does>` just
stores another address. The type code is 0 while this is being done, since a
Ctrl-C can stop in the middle.

It works on any data word, not only a `create`d one: on a constant the does-body
finds the number, on a value its contents, on a deferred word the xt of its action.

**On a colon definition** or a `:noname` there is no record, and `does>` is
refused: `does>: the newest word is a colon definition`, and an abort. The word
is left as it was. So nothing in the engine writes to the code of a finished
word.

After a `marker` that ran between `create` and `does>`, the word is gone and
`does>` does nothing.

### Compiled Code for a Defining Word

For `: myconst CREATE , DOES> @ ;`:

**x86-64:**
```
CALL forth_create         ; CREATE
CALL forth_comma          ; ,
CALL forth_does_runtime   ; (DOES>) runtime helper
RET                       ; end of defining word's normal path
; ---- does-body starts here ----
MOV (%r15), %rax          ; @, compiled in place: its probe...
MOV (%r14), %r14          ; ...and the fetch
RET
```

**ARM64:**
```
STP X29, X30, [SP, #-16]!   ; defining word prolog
BL forth_create               ; CREATE
BL forth_comma                ; ,
BL forth_does_runtime         ; (DOES>) runtime helper
LDP X29, X30, [SP], #16     ; defining word epilog
RET                           ; end of defining word's normal path
; ---- does-body starts here ----
STP X29, X30, [SP, #-16]!   ; does-body prolog
LDR XZR, [X19]              ; @, compiled in place: its probe...
LDR X20, [X20]              ; ...and the fetch
LDP X29, X30, [SP], #16     ; does-body epilog
RET
```

### The Record, Before and After

When `42 myconst answer` runs, `create` makes the word and `(does>)` changes one
cell. `dis` shows them after the code:

```
> 42 myconst answer
 ok
> dis answer
answer: 20 bytes at 0045D348 (dictionary)
  45d348:  49 83 ef 08             sub    r15,0x8
  45d34c:  4d 89 37                mov    QWORD PTR [r15],r14
  45d34f:  4c 8b 35 3a f4 3e 05    mov    r14,QWORD PTR [rip+0x53ef43a]        # 0x584c790
  45d356:  ff 25 3c f4 3e 05       jmp    QWORD PTR [rip+0x53ef43c]        # 0x584c798
  584c790:  a0 c7 84 05 00 00 00 00  \ pushes: its body
  584c798:  30 d3 45 00 00 00 00 00  \ then: does> of myconst
```

Without `does>` the last line is `\ then: return`.

### Execution Flow

When `answer`'s stub runs:

1. The stub pushes the data field address onto the stack
2. It jumps to the does-body (no return address pushed)
3. The does-body executes `@` — fetching the value from the data field
4. The RET of the does-body, or of the word it jumps to last, returns to
   `answer`'s caller

The does-body is a standalone subroutine. On ARM64, the stub leaves X30 alone, so
the does-body receives the caller's return address and can save/restore it with its
own prolog/epilog.

**A definition that uses `answer` does not run the stub.** It pushes the data field
address itself and calls the does-body, which cannot tell the difference: the stack is
the same, and it returns to the definition.

**A short does-body is not called either.** If it is no more than eight numbers and words,
with no control flow, local or string in it, a definition that uses the child gets the
does-body compiled in place, as if it had been typed after the address. `answer` in a
definition is one load. Put `[ ]` in the does-body to have it called. "The Code After
does>" in [Compiler.md](Compiler.md) has the rules. The list of what the does-body is made of
is kept behind the header of the defining word, and the does-body is there in any case, for
`execute` and the prompt.

## Word Reference

### CREATE ( "name" -- )
Parse name, build dictionary header, and make a word that pushes the data
field address at runtime. The data field starts at HERE (aligned to 8 bytes).

### CONSTANT ( x "name" -- )
Pop value, parse name, build dictionary header, and make a word that pushes
the value at runtime. No data field — a definition that uses the word has the
value in its own code.

### VARIABLE ( "name" -- )
Defined in core.fs. Equivalent to `CREATE 0 ,`. The word pushes the
address of one cell, which starts at 0.

### DOES> ( -- )
Compile-time: end the defining word's code path, begin compiling the
does-body. Runtime: make the most recently CREATE'd word go on to the
does-body after pushing its data field address.

### HERE ( -- addr )
Push the address where the next data goes, in the data region. Inside a definition
too: its code is in another region.

### ALLOT ( n -- )
Reserve n bytes of data space. Bounds-checked in both directions.

### , ( x -- )
Store a cell (8 bytes) in data space at HERE, and advance HERE.

### C, ( c -- )
Store a byte in data space at HERE, and advance HERE.

## Examples

```forth
\ CONSTANT is built in, but could be defined with DOES>:
: my-constant  create , does> @ ;
42 my-constant answer
answer .   \ prints 42

\ Array defining word
: array  create cells allot does> swap cells + ;
5 array data
10 0 data !   20 1 data !   30 2 data !
0 data @ .    \ prints 10
1 data @ .    \ prints 20

\ Simple VARIABLE could also use DOES>:
: my-var  create 0 , does> ;
my-var counter
42 counter !
counter @ .   \ prints 42

\ Array of bytes
: bytes:  create allot does> + ;
256 bytes: line
0 line c@ .   \ access first byte
```
