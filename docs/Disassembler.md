# Disassembler — `dis`, machine code via objdump

`see` shows a word's *source*; `dis` shows its *machine code*. It is an
on-demand Linux dev module:

```
> require disasm.fs
 ok
> : sq dup * ;
 ok
> dis sq
sq: 24 bytes at 0045C0D0 (dictionary)
  45c0d0:  49 8b 07          mov    (%r15),%rax  \ dup
  45c0d3:  49 83 ef 08       sub    $0x8,%r15
  45c0d7:  49 89 07          mov    %rax,(%r15)
  45c0da:  49 8b 07          mov    (%r15),%rax  \ *
  45c0dd:  49 83 c7 08       add    $0x8,%r15
  45c0e1:  49 f7 2f          imulq  (%r15)
  45c0e4:  49 89 07          mov    %rax,(%r15)
  45c0e7:  c3                ret
> : cube dup sq * ;
 ok
> dis cube
cube: 29 bytes at 0045C0F0 (dictionary)
  45c0f0:  49 8b 07          mov    (%r15),%rax  \ dup
  45c0f3:  49 83 ef 08       sub    $0x8,%r15
  45c0f7:  49 89 07          mov    %rax,(%r15)
  45c0fa:  e8 d1 ff ff ff    call   0x45c0d0  \ sq
  45c0ff:  49 8b 07          mov    (%r15),%rax  \ *
  45c102:  49 83 c7 08       add    $0x8,%r15
  45c106:  49 f7 2f          imulq  (%r15)
  45c109:  49 89 07          mov    %rax,(%r15)
  45c10c:  c3                ret
> dis dup
dup: primitive at 00401B00 (in the binary)
0000000000401b00 <forth_dup>:
  401b00:  49 8b 07          mov    (%r15),%rax
  401b03:  49 83 ef 08       sub    $0x8,%r15
  401b07:  49 89 07          mov    %rax,(%r15)
  401b0a:  c3                ret
  401b0b:  0f 1f 44 00 00    nopl   0x0(%rax,%rax,1)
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

## Annotation — the STC payoff

Compiled code under Subroutine Threaded Code calls one word after another,
but a raw listing shows only target addresses. `dis` reverse-maps each
line's target through the dictionary (walking the `LATEST` chain, matching
the header `CodePtr` fields) and appends the word's name:

```
  45e3c6:  e8 b1 ff ff ff    call   0x45e37c  \ sq
```

That turns the listing into a readable decompile of the definition.

**A short primitive is not called but copied** (see docs/Compiler.md, "Primitives
Copied in Place"). The first instruction of the copy has the primitive's name
beside it, and the rest of it follows with none, as `dup` and `*` do above. The
compiler keeps no record of a copy: `dis` compares the bytes of the listing with
every primitive that may be copied and takes the longest that matches. Four
things follow from that:

- **Other code with the same bytes gets the name.** `1 +` compiles to what `1+` is,
  and is shown as `\ 1+`.
- **`i` and `r@` are the same instructions,** since the index of a loop is on top of
  the return stack. Both are shown as `\ r@ or i`.
- **The code of an `if` starts like a `drop`** on x86-64. The `test` that comes
  after it tells them apart, so an `if` has no name.
- **Every pop ends like a `drop`** on ARM64, where `drop` is one instruction: the one that
  makes the second item the top. After a `mov` of `x20` to another register, or in front
  of a conditional branch, it is part of something else and has no name.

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
answer: 20 bytes at 0045C118 (dictionary)
  45c118:  48 8b 05 59 06 3f 05     mov    0x53f0659(%rip),%rax        # 0x584c778
  45c11f:  49 83 ef 08              sub    $0x8,%r15
  45c123:  49 89 07                 mov    %rax,(%r15)
  45c126:  ff 25 54 06 3f 05        jmp    *0x53f0654(%rip)        # 0x584c780
  584c778:  2a 00 00 00 00 00 00 00  \ pushes: 42
  584c780:  e0 4e 40 00 00 00 00 00  \ then: return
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
t: 35 bytes at 0045C1A0 (dictionary)
  45c1a0:  48 8b 05 f1 05 3f 05   mov    0x53f05f1(%rip),%rax        # 0x584c798  \ hits
  45c1a7:  49 83 ef 08            sub    $0x8,%r15
  45c1ab:  49 89 07               mov    %rax,(%r15)
  45c1ae:  48 8b 05 eb 05 3f 05   mov    0x53f05eb(%rip),%rax        # 0x584c7a0  \ lives
  45c1b5:  49 83 ef 08            sub    $0x8,%r15
  45c1b9:  49 89 07               mov    %rax,(%r15)
  45c1bc:  ff 15 ee 05 3f 05      call   *0x53f05ee(%rip)        # 0x584c7b0  \ brain
  45c1c2:  c3                     ret
```

| Address found | Shown as |
|---|---|
| a word's code | `\ name` |
| the body of a `create`d or `does>` word | `\ name` |
| the cell of a value or a deferred word | `\ name` |
| further into the body of a `create`d word | `\ name + 16`, in bytes |
| the middle of another word: the code after its `does>` | `\ does> of name` |

A constant leaves only its number, so its name is not shown. A number that
happens to equal one of these addresses is named as if it were one. The body of a
word ends where the record of the next data word starts, or at `here` for the newest. So
data laid down after a colon definition is named for the `create`d word in front of it,
and the byte right behind a body may be the next word's cell, and is then named for that.

**A primitive may leave neither a call nor a copy.** With a number or an address in front of
it, it is compiled as the instructions that do its work (see "Waiting Items" in
docs/Compiler.md), and there is no name to show for it. What it works on is named:

```
> variable v   create buf 40 allot
 ok
> : t 4 + v @ 5 v ! buf 16 + c@ ;
 ok
> dis t
t: 44 bytes at 0045C210 (dictionary)
  45c210:  49 83 07 04            addq   $0x4,(%r15)
  45c214:  48 8b 05 b5 05 3f 05   mov    0x53f05b5(%rip),%rax        # 0x584c7d0  \ v
  45c21b:  49 83 ef 08            sub    $0x8,%r15
  45c21f:  49 89 07               mov    %rax,(%r15)
  45c222:  48 c7 05 a3 05 3f 05   movq   $0x5,0x53f05a3(%rip)        # 0x584c7d0  \ v
  45c229:  05 00 00 00
  45c22d:  0f b6 05 c4 05 3f 05   movzbl 0x53f05c4(%rip),%eax        # 0x584c7f8  \ buf + 16
  45c234:  49 83 ef 08            sub    $0x8,%r15
  45c238:  49 89 07               mov    %rax,(%r15)
  45c23b:  c3                     ret
```

**A comparison in front of `if`, `while` or `until` has no name either.** The two are a
compare and a jump, and the jump is the opposite of the comparison, since it is
taken when the answer is false:

```
> : t 5 < if 1 else 2 then ;
 ok
> dis t
t: 42 bytes at 0045C240 (dictionary)
  45c240:  49 83 3f 05           cmpq   $0x5,(%r15)
  45c244:  4d 8d 7f 08           lea    0x8(%r15),%r15
  45c248:  0f 8d 10 00 00 00     jge    0x45c25e
  45c24e:  49 83 ef 08           sub    $0x8,%r15
  45c252:  49 c7 07 01 00 00 00  movq   $0x1,(%r15)
  45c259:  e9 0b 00 00 00        jmp    0x45c269
  45c25e:  49 83 ef 08           sub    $0x8,%r15
  45c262:  49 c7 07 02 00 00 00  movq   $0x2,(%r15)
  45c269:  c3                    ret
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
hi: 27 bytes at 0045C270 (dictionary)
  45c270:  49 83 ef 08           sub    $0x8,%r15
  45c274:  49 c7 07 df 1e 44 04  movq   $0x4441edf,(%r15)  \ s" hello"
  45c27b:  49 83 ef 08           sub    $0x8,%r15
  45c27f:  49 c7 07 05 00 00 00  movq   $0x5,(%r15)
  45c286:  e9 c5 a7 fa ff        jmp    0x406a50  \ type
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
