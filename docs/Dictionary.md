# BasicForth — Dictionary

The dictionary is a list of word entries that maps names to executable
code. Each entry is linked in two ways: into one list of all the words, newest first,
and into one of 256 [chains](#the-chains), where `find` looks names up. It is the central data structure in a Forth system — every defined word
lives here, from primitives like `DUP` and `+` to user-defined words.

## Entry Layout

Each dictionary entry has a fixed header with variable-length name:

```
Offset    Size    Field
------    ----    -----
-8        8       Chain       Pointer to the next older entry in its chain (0 = end)
0         8       Link        Pointer to previous entry (0 = end of list)
8         1       Flags+Len   Flags (bits 7-5) + name length (bits 4-0)
9         1       Flags2      Word-type code (low nibble) + flag bits
10        N       Name        Word name (N = length from Flags+Len, max 31 chars)
10+N      pad     Padding     .balign 8 (zero bytes to next 8-byte boundary)
aligned   8       CodePtr     Execution token — address of the code to run
aligned+8 4       CodeLen     Length of code in bytes (0 for ASM primitives)
+12       8       source      File, length and offset of the definition's text
+20       4       Body        Whether the word is short, and how many items follow
+24       8*n     items       What a short word, or the code after its does>, is made of
```

The address of an entry is that of its Link. The chain link is in front of it, so that
no other offset depends on it.

The next header, with its chain link, starts right behind this, and the code is in a region of its own
([below](#the-regions)). CodePtr is what says where. See "Data Words" in
[Defining_Words.md](Defining_Words.md).

### What a Short Word Is Made Of

A reference to a short colon word compiles what the word is made of and not a call
(see "Short Words Compiled in Place" in [Compiler.md](Compiler.md)). `;` leaves the list
behind the header, and says so in the last four bytes of it:

```
Bits 0-7      how many items, 0 to 8
Bit 8         BODY_KEPT       this is a short word
Bit 9         BODY_DOES       the code after its does> is short, and this is what that is made of
Bits 16-31    one bit for each item, the first the lowest: 1 = a number, 0 = a word
```

An item is a cell: the number, or the address of the word's header. With 1 added
(`BODY_ADDRESS`) it is the header of a `does>` child and means the address of its body
alone. The items of the child's `does>` follow it.

A word has one of the two bits at most. With `BODY_DOES` the word itself is called, and its
children are compiled in place (see "The Code After does>" in [Compiler.md](Compiler.md)). The
four bytes are 0 for every other word made while running. A primitive has no such field.

### Alignment

The name is variable-length, so padding is inserted after it to align the
CodePtr field to an 8-byte boundary. This ensures:

- 8-byte pointer loads are naturally aligned on both architectures
- ARM64 code (if inline) starts on a 4-byte boundary (instructions must be
  aligned)

### Flags Byte

```
Bit 7 (0x80)  IMMEDIATE      Word executes during compilation instead of being compiled
Bit 6 (0x40)  HIDDEN         Word is invisible to FIND (used during definition)
Bit 5 (0x20)  COMPILE_ONLY   Word can only be used inside a definition (: ... ;)
Bits 0-4      Length          Name length (0-31 characters)
```

Words can combine flags. For example, IF is both IMMEDIATE and
COMPILE_ONLY — it executes at compile time (not compiled as a call)
and is rejected if used outside a definition.

### Flags2 Byte

A second flags byte at offset 9, added for growing room once the first byte
filled up (its low 5 bits are the name length, its top 3 bits are all spoken
for). The low nibble is a **word-type code**; the high nibble holds flags.

```
Bits 0-3      Type            0 = ordinary code, 1 = deferred word (DEFER),
                              2 = VALUE, 3 = :NONAME (anonymous definition),
                              4 = CONSTANT, 5 = CREATE (and VARIABLE),
                              6 = behavior set by DOES>
Bit 4         F2_CLEAN        a colon word that touches no return address but its
                              own, and calls only such words
Bit 5         F2_CALLED       a primitive that has to be called, not jumped to
Bit 6         F2_PURE         a primitive the compiler may run, given known inputs
Bit 7         F2_WAITS        an immediate word that may run with something waiting
```

Bits 4 and 5 say whether a definition that ends in the word may end in a jump
to it: see "Tail Calls" in [Compiler.md](Compiler.md). Bits 6 and 7 are described
there under "Waiting Items". Code that reads the type
has to mask it with 15.

The type code lets tools identify what a word *is* without heuristics —
`is`/`to` can type-check their target, and `see` can recognize a deferred
word and show its current binding. The compiler chooses by it how to compile a
reference to the word. [Defining_Words.md](Defining_Words.md) says which word
sets which code.

A `:noname` definition gets a real dictionary entry with an **empty name**
(length 0). It is unfindable by construction — `find` refuses an empty name,
and every typed token has length ≥ 1 — and `words`/`.module` skip it, so the
entry exists purely to carry metadata: its code pointer and source record let
`see` print a defer's anonymous action and let `save` carry it in the module
file.

## Engine Registers

Two dedicated registers track dictionary state:

| Register     | ARM64 | x86-64 | Purpose                            |
|--------------|-------|--------|------------------------------------|
| **LATEST**   | X22   | R12    | Points to most recent dictionary entry |
| **code pointer** | X21 | R13 | Where the next machine code goes, in the code region |

Both are callee-saved registers, preserved across C function calls. **HERE**, where
the next data goes, is a cell in memory, `data_here`, and so is the place of the
next header, `header_here`.

## The Regions

What a program adds to the dictionary goes to four regions, by what it is. They
lie side by side in `.bss`, in this order:

| Region | Size | Holds | Next free byte | In `src/config.inc` |
|---|---|---|---|---|
| code | 64 MB | machine code, and in front of a data word's stub the address of its record | R13 / X21, `(code-here)` | `CODE_SPACE_SIZE` |
| strings | 4 MB | the text of strings in definitions ([String_Words.md](String_Words.md)) | `string_here`, `(strings)` | `STRING_SPACE_SIZE` |
| headers | 16 MB | the entry of every word, one behind the other | `header_here`, `(header-here)` | `HEADER_SPACE_SIZE` |
| data | 64 MB | the records of data words, and all that `,` `c,` `allot` and `create` lay down | `data_here`, `here` | `DATA_SPACE_SIZE` |

The regions are memory that is zero until it is written and takes real pages only
where it is touched, so the sizes cost nothing until they are used. Only code can be
executed (see "Where Code Goes" in [Compiler.md](Compiler.md)).

A region cannot borrow from another. A full one is an error, `code space full`,
`string space full`, `dictionary full` for headers or `data space full`, and what was
being defined is dropped. (Only the list of a short word is no error: with no room for it,
the word, or the child of one with a `does>`, is called like any other.) `unused` reports what is left for data. `core.fs` takes about
90 KB of code on x86-64 and 83 KB on ARM64, 7 KB of strings, 45 KB of headers and 45 KB of data.

**A header takes `align8(10 + N) + 32` bytes**, the chain link included, for a name of N
characters: 48 for one of up to 6, or for a `:noname`, and 80 for the longest, 31. A short word, or one with short code after its `does>`, takes 8 more for
each thing in the list, 64 at most. Headers follow each other
with nothing in between, so the region has no other bytes in it. A new header is always
at a higher address than the ones before it.

**HERE moves only for data.** A colon definition or a `:noname` leaves it where it is.
From a cell boundary, `constant`, `value`, `defer` and `create` move it by 16 bytes, the
word's record; `variable` by 24, the record and a cell; and `marker` by 56, the record and
the [dictionary record](Compiler.md#dictionary-records) it goes back to.

**One place says where the regions are.** `regions_init` in `src/arch/*/regions.s` runs
at startup and fills in the **region table**, eight cells in `core.s`. A ninth,
`dict_chains`, says where [the chains](#the-chains) start:

```
code_base  code_limit  string_base  string_limit  data_base  data_limit
header_base  header_limit  dict_chains
```

Whatever asks about a region reads the table, and no other file names a region's
label. `(regions) ( -- a )` gives its address, so a test can lower a limit instead of
filling 64 MB:

```
> here 100 + (regions) 40 + !  unused .
100  ok
```

`regions.o` is linked last, so the regions come after the program's own variables. The
primitives reach those with instructions that span 1 MB on ARM64.

Static (built-in) primitives live in `.data` and are not in the regions — they are assembled at build time and linked into the binary.

## DEFWORD Macro

Static dictionary entries are created at assembly time using the `DEFWORD`
macro:

```
DEFWORD entry, "name", label, link, flags, type, known, inputs, copy, need, net, probe
```

| Parameter | Description                                      |
|-----------|--------------------------------------------------|
| `entry`   | Assembly label for this entry (e.g., `dict_dup`) |
| `name`    | Forth name string, lowercase (e.g., `"dup"`)     |
| `label`   | Code address (e.g., `forth_dup`)                 |
| `link`    | Previous entry label, or `0` for end of list     |
| `flags`   | Optional flags byte (default 0)                  |
| `type`    | Optional Flags2 byte (default 0): `F2_CALLED`, `F2_PURE`, `F2_WAITS` |
| `known`   | Optional `K_` code (default 0): how the word compiles when its top operand is known |
| `inputs`  | With `F2_PURE`, how many stack items the word takes |
| `copy`    | Optional `COPY`: a definition gets a copy of the code and not a call to it. The label `.L<label>_end` has to stand in front of the `ret`. `COPY_FORM` on x86-64: the copy is of the code from `.L<label>_form` to `.L<label>_form_end`, after the routine |
| `need`    | With `copy`: how many stack items there have to be |
| `net`     | With `copy`: how many more there are after it, and for `?dup` the fewer of its two |
| `probe`   | With `copy`: `P_FIRST` if it has a load that is there only to fault with too few items, and that is the first instruction. On x86-64 also `P_LAST` and `P_KEPT`, for the last and for one in the middle |

A primitive has no source text, so the four bytes of the header's source offset
hold `known`, `inputs`, the number of bytes to copy (0 without `COPY`), and how far
into the routine they start (0 without `COPY_FORM`). The two bytes of the
source length hold four numbers of four bits each, the lowest first: `need`, `net` + 8, how
many bytes of a probe are at the start of the copy, and how many at the end (0 on ARM64).
See "Probes Left Out" in [Compiler.md](Compiler.md) for those.
See "Primitives Copied in Place" in [Compiler.md](Compiler.md).

Entries are linked newest-first. The last entry defined is the head of the
list, pointed to by LATEST. The macro leaves the chain link 0, and `chains_init` fills it in.

### Example

```
DEFWORD dict_dup,     "dup",     forth_dup,     0
DEFWORD dict_drop,    "drop",    forth_drop,    dict_dup
DEFWORD dict_swap,    "swap",    forth_swap,    dict_drop
```

This creates three entries: `dict_swap` → `dict_drop` → `dict_dup` → 0.

## Built-in Words

The static dictionary includes entries for all assembly primitives,
linked newest-first via DEFWORD macros in core.s. The list starts
at `dict_dup` (tail, link=0) and ends at the last DEFWORD entry
(head, pointed to by LATEST). Categories include:

- **Stack**: dup, drop, swap, over, rot, -rot, nip, tuck, 2dup, 2drop, depth, ?dup, pick
- **Arithmetic**: +, -, negate, *, /mod, 1+, 1-, abs, min, max
- **Comparison**: =, <, >, 0=, 0<
- **Logic**: and, or, xor, invert
- **Memory**: @, !, c@, c!
- **I/O**: emit, key, accept, type, .", s", write-file
- **File access**: open-file, create-file, close-file, read-file, read-line, file-size, reposition-file, rename-file, delete-file
- **Dynamic memory**: allocate, free, resize (heap separate from the dictionary, via mmap)
- **Module persistence**: save \<name\> (write the module's definitions to a file), load \<file\> (open a module), new (clear it), reload (re-read the current file), -session (forget the module's words), see (print a word's most recent source)
- **Help system**: help (list topics / topic summary / one word's entry), tutorials (list lessons), apropos (keyword search) — docs found via BASICFORTH_DOCS
- **Return stack**: >r, r>, r@ (COMPILE_ONLY)
- **Compiler**: :, ;, immediate, ', evaluate, included
- **Control flow**: if, then, else, begin, until, again, while, repeat, recurse, do, loop, +loop, i, j, unloop, leave (IMMEDIATE+COMPILE_ONLY)
- **Defining**: here, allot, , (comma), c,, create, constant, does>, marker
- **Scripting**: argc, argv, arg, next-arg, shift-args, bye-code
- **Other**: find, parse-word, execute, ., .s, bye, number, lit (HIDDEN)

See docs/Forth_Core_Words.md for the complete vocabulary with stack effects.

## FIND

`FIND` searches the dictionary for a word by name.

### Stack Effect

```
( c-addr u -- xt flag | c-addr u 0 )
```

| Flag | Meaning                          | Outer interpreter action          |
|------|----------------------------------|-----------------------------------|
|  1   | IMMEDIATE                        | Execute in both modes             |
| -1   | Normal word                      | Execute (interpret) or compile    |
|  2   | IMMEDIATE + COMPILE_ONLY         | Execute in compile mode, reject in interpret mode |
| -2   | COMPILE_ONLY (non-immediate)     | Compile only, reject in interpret mode |
|  0   | Not found                        | Try NUMBER, then error            |

### Algorithm

1. An empty name, or one of more than 31 characters, is not found. No entry has a
   longer one
2. Work out from the name which chain it would be in, and start at the newest entry there
3. For each entry:
   - Skip it if the HIDDEN flag is set
   - Compare name lengths (masked with 0x1F)
   - If the lengths match, compare the names character by character. The entry's is in
     lower case, and the letters `A` to `Z` of the other are converted
4. On match: compute the CodePtr offset as `align8(10 + name_len)` from the entry's
   address, load the execution token, and return it with the appropriate flag
   (checks both IMMEDIATE and COMPILE_ONLY bits to determine flag value)
5. On mismatch: follow the chain link to the next older entry in the chain
6. If that is 0: return 0 with original `c-addr u` preserved

`name_lookup` in `core.s` does this for everything that takes a name: `find`, the outer
interpreter, `'` and its kin, `to` and `is`, `(find-meta)`, which `see` and `where` go by, and
`(find-nt) ( c-addr u -- nt | 0 )`, which gives the entry's address.

### The Chains

Which of the 256 chains (`CHAINS` in `src/config.inc`) an entry is in comes from its name:

```
h = N                            the length
h = h * 33 + (c | 0x20)          for each character c
chain = h mod 256
```

`| 0x20` makes `A` and `a` one character, so the case of a letter does not matter. It also
does that to a few that are no letters, `[` and `{` for one. They only share a chain:
the comparison keeps them apart.

After `core.fs` a chain has 4 entries on average and 10 at most, and with all the libraries
loaded 8 and 15. A word that is there is found at the 3rd entry on average, and at the 5th.

A chain has its newest entry first, as the list has. So the newest of several words
with one name is found, and a word that is being defined, whose entry is in its
chain but HIDDEN, is passed over in favor of an older one with its name.

- **At startup** `chains_init` puts every built-in word in its chain.
- **`build_header`** puts a new entry at the start of its chain, right after LATEST has
  become that entry. A `:noname` is in a chain too, the one of the empty name.
- **A rollback** takes the entries that go off the list out of the chains
  (`dict_restore`; see "Dictionary Records" in [Compiler.md](Compiler.md#dictionary-records)).

So the chains hold just the entries that the list holds. Everything gets at the chains
through one pointer, `dict_chains`. The list is what `words`, `.module`,
`see` and the disassembler walk when they go through all words, or look for a word by its address.

Returning the original string on failure allows the outer interpreter to
fall through to NUMBER parsing — the same pattern NUMBER uses when it
fails (returning the original `c-addr u` for error reporting).

### CodePtr Offset Calculation

Given an entry at address `E` with name length `N`:

```
CodePtr address = E + align8(10 + N)
                = E + ((10 + N + 7) & ~7)
```

The `10` accounts for the 8-byte link field plus the two 1-byte flag fields. The chain
link is in front of `E` and does not count.

## Execution Tokens

An execution token (xt) is the address stored in the CodePtr field. For
assembly primitives, it points directly to the code in `.text`. For future
compiled words, it will point to inline STC code in the code region.

To execute an xt: load it into a register and call it (`call *%rax` on
x86-64, `BLR X9` on ARM64).

## Walking the List: WORDS and .module

`WORDS` walks the list from `LATEST` to the end (`link = 0`), printing each
entry's name (offset 10, length from the low 5 bits at offset 8). `.module`
walks the same list but stops early, at a **module boundary** — the value of
`LATEST` captured the moment `core.fs` finished loading. Everything newer than
that boundary was added on top of the core vocabulary, which spares the reader the
~330 built-ins. Within that range each header's `SrcId` says where the word came
from: typed words (0) and words from the module's own file are listed, and words
from any other file are counted per file. The boundary is recorded in
a plain Forth variable on the last line of `core.fs` (`(latest@) (sw-mark) !`),
so `.module` and its helpers — defined just before it — fall below the mark and
never list themselves. The same end-of-`core.fs` point is also the `-session`
restore mark, so `-session`/`new`/`load` forget the whole module.
