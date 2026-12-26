# BasicForth — String Words

BasicForth provides string output and string literals. TYPE is
an ASM primitive that writes strings to stdout. Inside a definition,
S" and ." copy the text to the [string space](#the-string-space) and compile
its address and length as two numbers. No text is in the code.
At the interpreter prompt (and at the top level of included files) they
also work directly: S" returns the string in a transient buffer and ."
types it immediately (see "Interpreted S" and ."" below).

## TYPE

`TYPE ( c-addr u -- )`

Pops a string address and length from the data stack, writes the string
to stdout via `platform_write`. This is the fundamental string output
word — all other string printing builds on it.

## S" — String Literal

`S" ( -- c-addr u )` — IMMEDIATE (STATE-smart)

When compiling, S" parses the input buffer for the closing `"`, copies the
text to the string space, and compiles its address and its length. At run time
those are two numbers that are pushed like any other. When
interpreting, it returns the string in a transient buffer (see
"Interpreted S" and ."" below).

The ASM primitive handles the compile path; a STATE-smart wrapper in
core.fs (which shadows it) adds the interpretation semantics and
delegates compilation to the primitive, so compiled code is identical
either way.

### Compiled Output

For `: test s" Hello" type ;`:

**x86-64:**
```
sub  $16,%r15                 ; room for two, and the top to memory, 8 bytes
mov  %r14,8(%r15)
movq $address,(%r15)          ; the address, 7
mov  $5,%r14d                 ; the length, 6
jmp  forth_type               ; TYPE, the last call, is a jump
```

**ARM64:**
```
nop
mov  x9, #address, low 16 bits
movk x9, #address, high 16 bits
stp  x9, x20, [x19, #-16]!    ; room for two: the address, and the top to memory
mov  x20, #5                  ; the length
nop
b    forth_type               ; TYPE, the last call, is a jump
```

They go through `compile_number`, as a number that was typed does, so they wait
for the next word (see "Waiting Items" in [Compiler.md](Compiler.md)):
`s" abc" nip` compiles one number, 3, and `s" abc" 2drop` compiles nothing. With
the optimizations off they are two plain pushes.

S" and S\" and C" are among the words with `F2_WAITS`: they lay down no code that
could care what waits in front of them. The primitive has the flag in its
`DEFWORD`, and in core.fs `(waits)` sets it.

## The String Space

The text of every string compiled into a definition is in one region, 4 MB
(`STRING_SPACE_SIZE` in `src/config.inc`), between the code and the data
([Dictionary.md](Dictionary.md#the-regions)). It is not executable, and nothing
writes to a text once it is there.

- **A text is its bytes and a zero byte after them.** There is no alignment and
  no length in front. The length is a number in the code; the zero byte tells
  `dis` where to stop.
- **C" puts the count in front,** as part of the text, and compiles the address of
  the count.
- **Every string has its own text.** Two that are the same are stored twice.

`string_lay` is the one routine that puts text there. The place is held in three
cells:

| Cell | Holds |
|---|---|
| `string_here` | where the next text goes |
| `string_base`, `string_limit` | where the space starts and ends |

`strings_init` sets them at startup, and is the only code that names the region.
They are memory and not registers, since only the REPL thread compiles.

`string_here` goes back when a definition is given up or a `marker` runs, as HERE
does. It is part of the dictionary record: see "Dictionary Records" in
[Compiler.md](Compiler.md).

When a text does not fit, the message is `string space full`. The definition is
given up and the prompt comes back, as when the dictionary is full (see
[Error_Handling.md](Error_Handling.md)).

`core.fs` has 6,913 bytes there. With nine libraries loaded it is 17,496.

Three primitives work on it, for core.fs, `dis` and the tests:

| Word | |
|---|---|
| `(str-room) ( u -- c-addr )` | the free part, once it is known that `u` bytes fit |
| `(str,) ( c-addr u -- c-addr' )` | copy a text there, and say where it is |
| `(strings) ( -- c-addr u )` | the part in use |

## ." — Print String Literal

`." ( -- )` — IMMEDIATE (STATE-smart)

Like S" but also compiles a call to TYPE. The
string is printed at runtime without leaving anything on the stack.
When interpreting, ." types the string immediately.

`: greet ." Hello!" ;` compiles what `: greet s" Hello!" type ;` does.

Both S" and ." share the same compile-time helper (`compile_s_quote`)
that parses the input and compiles the string. ." writes out what waits, and
compiles a call to `forth_type`.

## Interpreted S" and ."

Outside a definition — at the prompt, at the top level of an included
file, or in an EVALUATE'd string — S" and ." work directly:

```forth
s" hello.txt" included        \ no colon definition needed
." Loading..." cr
```

This is implemented by STATE-smart wrappers in core.fs that shadow the
ASM primitives. When STATE is compiling they EXECUTE the primitive
(which parses and compiles the string); when
interpreting:

- **S"** parses to the closing `"` and copies the string into one of
  **two alternating transient buffers** of 256 bytes each, then pushes
  the buffer address and length. Per ANS Forth 2012, the string remains
  valid until the *second-next* interpreted S" — so two strings can be
  live at once (`s" abc" s" def" compare`), but the third reuses the
  first buffer. Copying matters because the input buffer itself is
  overwritten by the next line.
- **."** parses to the closing `"` and TYPEs it immediately, straight
  from the input buffer (no copy needed).

A string longer than 256 characters aborts with
`interpreted string too long`. **ABORT"** is STATE-smart the same way, and
for the same reason — ANS leaves its interpretation semantics undefined, but
`allocate abort" out of memory" value buf` at the top of a file is worth more
than the license to refuse it. Interpreted, it tests the flag there and then.

A postponed S", S\", ." or ABORT" compiles whatever STATE is when it runs, which is
0 between `[` and `]`. Each has a compiling half, `(s",)`, `(s\",)`, `(.",)`
and `(abort",)`, that does not look at STATE, and `postpone` in core.fs compiles a
call to that half in place of the word. A half that runs with no definition
open is refused with `no definition is open`.

## S\" and C"

Both are in core.fs. S\" ends in the primitive `(string,) ( c-addr u -- )`, which
compiles a string that is already in memory: the second half of what S" does
with the text it parsed. So the compiled code is the same as for S".

**S\"** cannot use PARSE, since the `\"` in its text is not the end of it. It
takes one character at a time and translates the escapes as it goes.
Interpreting, the text goes into one of the two S" buffers. Compiling, it is put
together at the free end of the string space, where `(string,)` leaves it. There
has to be room for as much text as the line it is on, whatever its length turns
out to be. An escape that is not in the standard's list is refused
with `bad escape: \d`.

**C"** puts the count and the text together in the same place. `(str,)` takes them
as one text, and LITERAL compiles its address. It
does not look at STATE, so a postponed one needs no compiling half. A text of
more than 255 characters aborts with `counted string too long`.

## COUNT

`COUNT ( c-addr -- c-addr+1 u )`

Converts a counted string (where the first byte is the length) into
an address-length pair suitable for TYPE. Defined in core.fs:

```forth
: COUNT  dup 1+ swap c@ ;
```

## PICK

`PICK ( xu ... x1 x0 u -- xu ... x1 x0 xu )`

Copy the u-th item from the stack (0-indexed: `0 pick` is equivalent
to `dup`). Implemented as an ASM primitive since it requires direct
stack-relative addressing.

Used by 2OVER in core.fs: `: 2OVER 3 pick 3 pick ;`

## Bounds Checking

`string_lay` checks that the text and its zero byte fit in the string space before
it writes anything, and goes to `string_full` if they do not. The two numbers are
checked against the dictionary as any code is.

## Word Reference

### TYPE ( c-addr u -- )
Write u characters starting at c-addr to stdout.

### S" ( -- c-addr u )
Compiling: parse to closing `"`, copy the text to the string space; at runtime
push its address and length. Interpreting: parse to closing `"`,
return the string in a transient buffer (two alternate, 256 bytes each).

### ." ( -- )
Compiling: parse to closing `"`, the same, and TYPE; the
string prints at runtime. Interpreting: type the string immediately.

### COUNT ( c-addr -- c-addr+1 u )
Convert counted string to address-length pair. Defined in core.fs.

### PICK ( xu ... x1 x0 u -- xu ... x1 x0 xu )
Copy the u-th stack item. 0 pick = dup.

## Examples

```forth
\ Print a greeting
: greet  ." Hello, World!" cr ;
greet   \ prints: Hello, World!

\ Build a string and print it
: test  s" BasicForth" type ;
test    \ prints: BasicForth

\ Interpreted use — no colon definition needed
s" BasicForth" type      \ prints: BasicForth
." Hello from the prompt" cr

\ Multiple strings in one definition
: banner  ." *** " ." Welcome " ." ***" cr ;
banner  \ prints: *** Welcome ***

\ Counted string
create msg  5 c, 72 c, 101 c, 108 c, 108 c, 111 c,
msg count type   \ prints: Hello

\ PICK for deep stack access
1 2 3 4 5  3 pick .   \ prints: 2
```
