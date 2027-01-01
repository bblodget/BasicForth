# Disassembler — `dis`, machine code via objdump

`see` shows a word's *source*; `dis` shows its *machine code*. It is an
on-demand Linux dev module:

```
> require disasm.fs
 ok
> : sq dup * ;
 ok
> dis sq
sq: 8 bytes at 0046BBE0 (dictionary)
  46bbe0:  49 8b 07     mov    rax,QWORD PTR [r15]
  46bbe3:  4d 0f af f6  imul   r14,r14
  46bbe7:  c3           ret
> : cube dup sq * ;
 ok
> dis cube
cube: 15 bytes at 0046BBF0 (dictionary)
  46bbf0:  49 8b 07     mov    rax,QWORD PTR [r15]
  46bbf3:  49 8b f6     mov    rsi,r14
  46bbf6:  48 0f af f6  imul   rsi,rsi
  46bbfa:  4c 0f af f6  imul   r14,rsi
  46bbfe:  c3           ret
> dis dup
dup: primitive at 00401B40 (in the binary)
0000000000401b40 <forth_dup>:
  401b40:  49 8b 07         mov    rax,QWORD PTR [r15]
  401b43:  49 83 ef 08      sub    r15,0x8
  401b47:  4d 89 37         mov    QWORD PTR [r15],r14
  401b4a:  c3               ret
  401b4b:  0f 1f 44 00 00   nop    DWORD PTR [rax+rax*1+0x0]
```

(The `nopl` after the `ret` is never run. It fills up to the next primitive, which
starts on a multiple of 16.)

The decoding itself is **binutils `objdump`** — already a build dependency,
and it speaks x86-64 *and* aarch64, so the same pure-Forth module works on
both architectures with no hand-rolled per-arch decoder. What `dis` adds on
top is the half no external tool can do: it knows the dictionary.

## Two paths

BasicForth code lives in two places, and each dictionary header records
which (the `CodeLen` field — see docs/Defining_Words.md):

- **Dictionary words** (`CodeLen` ≠ 0): colon definitions, `create` /
  `constant` / `variable` / `defer` stubs. The code bytes sit in the
  code region, in memory, which objdump cannot see — so `dis` writes the word's
  byte range (`xt .. xt+CodeLen`) to a temp file and runs `objdump -D -b
  binary -m <arch> --adjust-vma=<xt>`; the same shell command removes the
  temp file, and every error path between creating it and that command
  removes it explicitly, so nothing is left behind. The file is made by
  `mktemp` under `$TMPDIR` (default `/tmp`) — mode 0600 and an
  unpredictable name, so a predictable-name symlink attack has nothing to
  aim at. Addresses in the listing are the word's real
  addresses.

- **Primitives** (`CodeLen` = 0): the code is in the binary's own `.text`.
  BasicForth links `-no-pie` and unstripped, so runtime addresses equal
  file addresses and every primitive has a symbol: `objdump -d
  --start-address=<xt>` on the binary starts at exactly our word, the
  symbol table bounds the listing (`dis` stops at the next symbol header),
  and objdump labels call targets and globals by name for free.

## Intel and AT&T syntax

On x86-64 `dis` adds `-M intel` to the `objdump` commands. Intel syntax is the one in the
processor manuals, and it has the destination first, as ARM64 does. `dis-att` leaves the
option out, and `objdump` then prints AT&T syntax, which is what `core.s` is written in.
Each of the two sets `(d-intel)`, so neither depends on which was used last. ARM64 has
one syntax: `dis` shows it, and `dis-att` only says so.

Most of the names come from the bytes of the code, and those do not change. Two things
are read from the text of the line, and allow for the syntax:

- **Which number is the address.** In Intel syntax `(d-find-0x)` takes the first one in
  the line, and in AT&T and on ARM64 the last. An address objdump adds in a comment,
  `# 0x`, is last in each, and is the one to take.
- **Whether a number is data.** In Intel syntax it is a second operand, after a comma, or
  what `push` has. AT&T has a `$` in front of it.

## Annotation — the STC payoff

Compiled code under Subroutine Threaded Code calls one word after another,
but a raw listing shows only target addresses. `dis` reverse-maps each
line's target through the dictionary (walking the list from `LATEST`, matching
the header `CodePtr` fields) and appends the word's name:

```
  4602d7:  e8 c4 ff ff ff    call   0x4602a0  \ clip
```

That turns the listing into a readable decompile of the definition.

**A short primitive is not called but copied** (see docs/Compiler.md, "Primitives
Copied in Place"). The first instruction of the copy has the primitive's name
beside it, and the rest of it follows with none. The compiler keeps no record of a copy:
`dis` compares the bytes of the listing with every primitive that may be copied, with its
probe and without (see "Probes Left Out" there), and takes the longest that matches:

```
> : names s>d um* ;
 ok
> dis names
names: 27 bytes at 0046A9A0 (dictionary)
  46a9a0:  49 8b 07     mov    rax,QWORD PTR [r15]  \ s>d
  46a9a3:  49 83 ef 08  sub    r15,0x8
  46a9a7:  4d 89 37     mov    QWORD PTR [r15],r14
  46a9aa:  49 c1 fe 3f  sar    r14,0x3f
  46a9ae:  4c 89 f0     mov    rax,r14              \ um*
  46a9b1:  49 f7 27     mul    QWORD PTR [r15]
  46a9b4:  49 89 07     mov    QWORD PTR [r15],rax
  46a9b7:  49 89 d6     mov    r14,rdx
  46a9ba:  c3           ret
```

**That is only for the words whose copy is laid down as it is.** `dup` `swap` `+`
`*` `@` `<` `negate` `min` `>r` and the others that work on items in registers (see "Items in
Registers" there) have no code of their own to look for: what they compile to depends on where their operands
are, and a stack word mostly compiles to nothing. So `sq` above is a probe and a multiply of the
top register by itself, with no name.

Some things follow from the way names are found:

- **Other code with the same bytes gets the name.** On ARM64 `dup 0<` compiles to just what
  `s>d` is, and is shown as `\ s>d`.
- **`i` and `j` are named like a copied primitive,** though they are not on that list:
  `i` adds the two registers of the loop, `j` the two cells on top of the return stack, and
  `r@` copies the first of those. The code of `do`, `loop`, `leave` and `unloop` has no name.
- **A word that takes `i` from its registers itself** (see "The Index of a Loop" there) is
  named on the line of its load or store: `\ i @`, `\ i c!`, `\ i 2@`. If the index has a
  scale and an offset, the line shows them, as they could be typed: `\ i cells arr + @`,
  `\ i 4 - c!`. The offset is always last, whichever way round it was in the source, and
  a scale of 2 or 4 is shown as `2*` or `2* 2*`. An offset further into a body is `arr + 8 +`.
- **A line that adds the index up in a scratch register** for an instruction further on says
  what is in the register: `\ i`, `\ i cells`, `\ i cells arr +`. What is then done with it
  has no name, such as the `add` of `i +`, unless it is a load or a store.
- **On ARM64 an address takes two instructions,** and the name is beside the one that completes
  it. There may be others between the two. `dis` follows what each register holds from line to
  line, for this and for the index, as far as the next branch or place where one lands. So where a loop has an
  address in a register, the name is beside the `add` in front of the loop, and the loads and stores in
  it that use the register have none.

In this loop `i @` loads into a register that is free, and what is added to is in `r14` all
along. The last two are `8 +loop`:

```
> : total ( addr u -- n )  cells over + 0 -rot swap do i @ + 8 +loop ;
 ok
> dis total
total: 75 bytes at 0046A940 (dictionary)
  ...
  46a977:  48 8b 34 2b        mov    rsi,QWORD PTR [rbx+rbp*1]  \ i @
  46a97b:  4c 03 f6           add    r14,rsi
  46a97e:  48 83 c3 08        add    rbx,0x8
  46a982:  0f 81 ef ff ff ff  jno    0x46a977
  ...
```

On ARM64 the same four are

```
  478ee4:	f87c6b61 	ldr	x1, [x27, x28]  \ i @
  478ee8:	8b010294 	add	x20, x20, x1
  478eec:	b100237b 	adds	x27, x27, #0x8
  478ef0:	54ffffa7 	b.vc	0x478ee4
```

With an array the load has its address as well, and the index is added up first:

```
> create arr 100 cells allot
 ok
> : sum ( -- n )  0 100 0 do arr i cells + @ + loop ;
 ok
> dis sum
sum: 63 bytes at 0046A8B0 (dictionary)
  ...
  46a8d3:  48 8d 04 2b           lea    rax,[rbx+rbp*1]                  \ i
  46a8d7:  48 8b 34 c5 10 cb 85  mov    rsi,QWORD PTR [rax*8+0x585cb10]  \ i cells arr + @
  46a8de:  05
  46a8df:  4c 03 f6              add    r14,rsi
  46a8e2:  48 83 c3 01           add    rbx,0x1
  46a8e6:  0f 81 e7 ff ff ff     jno    0x46a8d3
  ...
```

**A short word of your own is not called either.** What it is made of is compiled in its
place (see docs/Compiler.md, "Short Words Compiled in Place"). In `cube` above the first
`imul` is `sq`. Nothing says so: the compiler keeps no record of it, and
unlike a primitive a short word has no bytes of its own to compare with, since what they are
depends on what is around them. `see` shows the word that was typed. A word that
has `[ ]` in it is always called, for a listing with the calls in it.

**The code after a `does>` is compiled in place as well, if it is short,** in a word that
uses a child (see "The Code After does>" there). The listing names the child, by the address of
its body, and shows no `\ does> of`:

```
> : mask ( n <name> -- )  create ,  does> @ and ;
 ok
> $FF mask &lo
 ok
> : low ( n -- u )  &lo ;
 ok
> dis low
low: 14 bytes at 0046BD40 (dictionary)
  46bd40:  48 8b 35 b9 10 3f 05  mov    rsi,QWORD PTR [rip+0x53f10b9]        # 0x585ce00  \ &lo
  46bd47:  49 8b 07              mov    rax,QWORD PTR [r15]
  46bd4a:  4c 23 f6              and    r14,rsi
  46bd4d:  c3                    ret
```

**A definition may end in a jump, with no return.** A call in the last place is
compiled as a jump to the word (see docs/Compiler.md, "Tail Calls"), and the
listing names it as it does a call. There is a `ret` when the last thing is not
such a call. With `BASICFORTH_OPTIMIZE=0` every definition ends in one. The
listing stops where the header's `CodeLen` says, not at a `ret`. After a
`recurse exit` that became a jump there is one `ret` that nothing reaches.

**A word that holds data is a few instructions and two cells.** A constant, a
variable, a value, a deferred word and a `does>` word have the same code, and work on
two cells of data in the data region (see "Data Words" in docs/Defining_Words.md). `dis`
prints those after the code, as what they are:

```
> 42 constant answer
 ok
> dis answer
answer: 20 bytes at 0045D328 (dictionary)
  45d328:  49 83 ef 08             sub    r15,0x8
  45d32c:  4d 89 37                mov    QWORD PTR [r15],r14
  45d32f:  4c 8b 35 5a f4 3e 05    mov    r14,QWORD PTR [rip+0x53ef45a]        # 0x584c790
  45d336:  ff 25 5c f4 3e 05       jmp    QWORD PTR [rip+0x53ef45c]        # 0x584c798
  584c790:  2a 00 00 00 00 00 00 00  \ pushes: 42
  584c798:  50 53 40 00 00 00 00 00  \ then: return
```

| First cell | Shown as |
|---|---|
| a constant's number, a value's contents | `\ pushes: 42` |
| the address of a `create`d or `does>` word's body | `\ pushes: its body` |
| the action of a deferred word | `\ action: name`, or `\ action: no named word` |

| Second cell | Shown as |
|---|---|
| nothing more to do | `\ then: return` |
| the code after a `does>` | `\ then: does> of name` |
| in a deferred word | `\ then: execute` |

On ARM64 the first instruction loads the address of the two cells from the 8 bytes
in front of the code. The byte count in the first line is that of the code.

**A word that holds data leaves an address, not a call.** A reference to a
variable, a value, a deferred word or a `does>` word is compiled in place (see
docs/Compiler.md), and nothing records which word it was. `dis` looks for the
word that owns the address:

```
> variable hits   5 value lives   defer brain
 ok
> : t hits @ lives brain ;
 ok
> dis t
t: 32 bytes at 0046BDC0 (dictionary)
  46bdc0:  48 8b 35 51 10 3f 05  mov    rsi,QWORD PTR [rip+0x53f1051]        # 0x585ce18  \ hits
  46bdc7:  49 83 ef 10           sub    r15,0x10
  46bdcb:  4d 89 77 08           mov    QWORD PTR [r15+0x8],r14
  46bdcf:  49 89 37              mov    QWORD PTR [r15],rsi
  46bdd2:  4c 8b 35 47 10 3f 05  mov    r14,QWORD PTR [rip+0x53f1047]        # 0x585ce20  \ lives
  46bdd9:  ff 15 51 10 3f 05     call   QWORD PTR [rip+0x53f1051]        # 0x585ce30  \ brain
  46bddf:  c3                    ret
```

| Address found | Shown as |
|---|---|
| a word's code | `\ name` |
| the body of a `create`d or `does>` word | `\ name` |
| the cell of a value or a deferred word | `\ name` |
| further into the body of a `create`d word | `\ name + 16`, in bytes |
| the middle of another word: the code after its `does>`, where that is called | `\ does> of name` |

A constant leaves only its number, so its name is not shown. A number that
happens to equal one of these addresses is named as if it were one. The body of a
word ends where the record of the next data word starts, or at `here` for the newest. So
data laid down after a colon definition is named for the `create`d word in front of it,
and the byte right behind a body may be the next word's cell, and is then named for that.

**A primitive may leave neither a call nor a copy.** With a number or an address in front of
it, it is compiled as the instructions that do its work (see "Waiting Items" in
docs/Compiler.md), and there is no name to show for it. What it works on is named. (What
is worked out waits in a register, and the pushes for `4 +` and `v @` come together, at the last
place that needs them.)

```
> variable v   create buf 40 allot
 ok
> : t 4 + v @ 5 v ! buf 16 + c@ ;
 ok
> dis t
t: 45 bytes at 0046BE20 (dictionary)
  46be20:  49 8b 07              mov    rax,QWORD PTR [r15]
  46be23:  48 8b 35 26 10 3f 05  mov    rsi,QWORD PTR [rip+0x53f1026]        # 0x585ce50  \ v
  46be2a:  48 c7 05 1b 10 3f 05  mov    QWORD PTR [rip+0x53f101b],0x5        # 0x585ce50  \ v
  46be31:  05 00 00 00
  46be35:  49 83 ef 10           sub    r15,0x10
  46be39:  49 8d 46 04           lea    rax,[r14+0x4]
  46be3d:  49 89 47 08           mov    QWORD PTR [r15+0x8],rax
  46be41:  49 89 37              mov    QWORD PTR [r15],rsi
  46be44:  44 0f b6 35 2c 10 3f  movzx  r14d,BYTE PTR [rip+0x53f102c]        # 0x585ce78  \ buf + 16
  46be4b:  05
  46be4c:  c3                    ret
```

**A comparison in front of `if`, `while` or `until` has no name either.** The two are a
compare and a jump, and the jump is the opposite of the comparison, since it is
taken when the answer is false:

```
> : t 5 < if 1 else 2 then ;
 ok
> dis t
t: 49 bytes at 0046BE50 (dictionary)
  46be50:  49 83 fe 05        cmp    r14,0x5
  46be54:  4d 8b 37           mov    r14,QWORD PTR [r15]
  46be57:  4d 8d 7f 08        lea    r15,[r15+0x8]
  46be5b:  0f 8d 12 00 00 00  jge    0x46be73
  46be61:  49 83 ef 08        sub    r15,0x8
  46be65:  4d 89 37           mov    QWORD PTR [r15],r14
  46be68:  41 be 01 00 00 00  mov    r14d,0x1
  46be6e:  e9 0d 00 00 00     jmp    0x46be80
  46be73:  49 83 ef 08        sub    r15,0x8
  46be77:  4d 89 37           mov    QWORD PTR [r15],r14
  46be7a:  41 be 02 00 00 00  mov    r14d,0x2
  46be80:  c3                 ret
```

## Idiom-aware listings

Compiled code embeds data in the instruction stream in one shape: `call lit` and
8 value bytes. It is what `[']` and `postpone` compile, so that the word whose xt or
header it holds can be named. A linear disassembler decodes that data as garbage
instructions — on x86 the variable-width decode can even lose step and
swallow the following real instructions.

A plain number is not one of them. It compiles to
an immediate — the value is built into an instruction, with no call and no
inline cell — so there is nothing to split and nothing to annotate.

The dict path *scans* the word first, splitting
it into code spans (each decoded by objdump with `--start/--stop-address`
over one shared temp file) and data spans, which are printed as what they
are — hex column intact, meaning in the margin:

```
  45c225:  00 1b 40 00 00 00 00 00   \ xt: dup
```

A literal that matches a word's `CodePtr` is named (`['] dup` reads as
`\ xt: dup`), and so is the header that `postpone` leaves in front of a call to
`(compile-name)` (`\ nt: dup`), or of the jump to it that ends a definition.

The address of `lit` is **self-calibrated**: at load time the module
compiles a `:noname` probe that holds `['] dup` and reads the call target
back out of its own compiled bytes. No dependence on internal names, and
if the core ever moves the helper, `dis` recalibrates on the next
load. If calibration fails, the address stays 0, no call ever matches,
and the scanner degrades to whole-range listings.

## Strings

The text of a compiled string is not in the code. It is in the string space (see
docs/String_Words.md), and the code holds its address and its length, two numbers. A
number that is an address in the string space has the text beside it:

```
> : hi ." hello" ;
 ok
> dis hi
hi: 26 bytes at 0046BE90 (dictionary)
  46be90:  49 83 ef 10           sub    r15,0x10
  46be94:  4d 89 77 08           mov    QWORD PTR [r15+0x8],r14
  46be98:  49 c7 07 40 1f 45 04  mov    QWORD PTR [r15],0x4451f40  \ s" hello"
  46be9f:  41 be 05 00 00 00     mov    r14d,0x5
  46bea5:  e9 96 c6 f9 ff        jmp    0x408540                  \ type
```

On ARM64 the address is built by a `mov` and a `movk`, and the text is beside
the `movk`.

The length is another number, further on, so `dis` goes by the zero byte that ends
every text. That has three consequences:

- **A text with a zero byte in it** is shown as far as that byte.
- **`\ c" abc"`** stands beside a text whose first byte is the number of the
  characters after it. The text of an `s"` that happens to be like that is shown so.
- **`s\"` shows what was stored,** with a dot for a byte that does not print, and
  not the escapes that were typed.

A string that is dropped again leaves nothing to show: `s" abc" 2drop` compiles no
code, and `s" abc" nip` compiles 3. Any number that happens to be an address in the
string space is taken for a string. `(strings)` is what says where that is.

## Finding the binary and its architecture

Both paths need to know which file is running and what `-m` to hand
objdump. `dis` reads the answer from the source of truth:

- The binary path is `argv[0]` (`0 arg`), resolved against `(startup-dir)`
  when relative, with `readlink /proc/$PPID/exe` as a fallback (`$PPID`
  because the probe runs in a `/bin/sh` child, whose parent is this
  process). argv[0] is checked first because under qemu user-mode
  emulation `/proc/$PPID/exe` names *qemu*, not the guest Forth.
- The architecture comes from the binary's own ELF header (`e_machine` at
  offset 18): `0x3E` → `i386:x86-64`, `0xB7` → `aarch64`. No shell-out,
  and immune to the qemu host/guest mismatch (`uname -m` in a child would
  report the host).
- When the target is aarch64 and `aarch64-linux-gnu-objdump` exists, it is
  preferred — a plain host objdump often lacks aarch64 support (this is
  what makes `dis` work under qemu on the dev laptop; the board's native
  objdump handles aarch64 itself).

The shell plumbing — bounds-checked command composition, quoting, capture,
and the mktemp pattern — lives in `shellutil.fs` (pulled in by `require`),
so every path spliced into a command is single-quoted with embedded quotes
escaped: a directory name with spaces or shell metacharacters is data,
never syntax. See docs/Shelling_Out.md.

The probes run once, on first use, and are retried until they succeed — so
installing binutils mid-session just works. Without objdump, `dis` prints
`dis: needs the command objdump -- install binutils` and returns; it is never
loaded on a system where you don't ask for it (`require disasm.fs`).

That reads like `needs-cmd`, and says the same thing on purpose — but it is
deliberately *not* `needs-cmd`, which stops the load. A requirement checked at
load time cannot be satisfied without reloading the file, and retrying is the
whole point here.

The file's dep block therefore declares objdump *softly*:

    wants-cmd objdump         install binutils

`wants-cmd` does nothing at load time — no probe, no message, no abort. The two
do different jobs and both are needed: the runtime probe is what lets `dis`
recover when you install binutils mid-session, and the declaration is what lets
`deps disasm` tell you objdump is missing before you wonder why.

## Limits

- **`:noname` code has no header**, so there is no `CodeLen` to bound it
  and nothing to look up — `dis` needs a name.
- **Hidden words** (`lit` and friends) are not findable by `dis <name>`,
  though the annotator still names them when they are call targets.
- A **stripped or PIE build** would break the primitive path (no symbols /
  shifted addresses). The stock build is neither.
- **With `BASICFORTH_OPTIMIZE=0`, on ARM64, the cell a compiled `to` or `is`
  writes is not named.** Its address is built as a number, by a `mov` and a `movk`, and only an
  address in the string space is looked for there.
- Long strings show their first 40 characters with an
  ellipsis; unprintable bytes display as dots, like `dump`.

## Testing

Integration tests (`tests/test_integration.sh`, "DIS" section) cover both
paths, the annotation, the error messages, and temp-file cleanup. They skip
when objdump is missing, and under qemu when no aarch64-capable objdump is
on the host.

## See Also

- docs/Defining_Words.md — the dictionary entry layout (`CodePtr`,
  `CodeLen`).
- docs/Shelling_Out.md — `(system)` / `open-pipe`, and the `shellutil.fs`
  composition layer `dis` is built on.
- docs/See.md — `see`, the source-level view.
- `help tools` — the reference entry for `dis`.
- docs/Tutorials/Machine-Code.md — the interactive lesson
  (`tutorial machine-code`).
