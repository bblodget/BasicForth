# Disassembler — `dis`, machine code via objdump

`see` shows a word's *source*; `dis` shows its *machine code*. It is an
on-demand Linux dev module:

```
> require disasm.fs
 ok
> : sq dup * ;
 ok
> dis sq
sq: 19 bytes at 00460250 (dictionary)
  460250:  49 8b 07          mov    (%r15),%rax  \ dup
  460253:  49 83 ef 08       sub    $0x8,%r15
  460257:  4d 89 37          mov    %r14,(%r15)
  46025a:  4d 0f af 37       imul   (%r15),%r14  \ *
  46025e:  49 83 c7 08       add    $0x8,%r15
  460262:  c3                ret
> : cube dup sq * ;
 ok
> dis cube
cube: 34 bytes at 00460270 (dictionary)
  460270:  49 8b 07          mov    (%r15),%rax  \ dup
  460273:  49 83 ef 08       sub    $0x8,%r15
  460277:  4d 89 37          mov    %r14,(%r15)
  46027a:  49 83 ef 08       sub    $0x8,%r15  \ dup
  46027e:  4d 89 37          mov    %r14,(%r15)
  460281:  4d 0f af 37       imul   (%r15),%r14  \ *
  460285:  49 83 c7 08       add    $0x8,%r15
  460289:  4d 0f af 37       imul   (%r15),%r14  \ *
  46028d:  49 83 c7 08       add    $0x8,%r15
  460291:  c3                ret
> dis dup
dup: primitive at 00401B40 (in the binary)
0000000000401b40 <forth_dup>:
  401b40:  49 8b 07         mov    (%r15),%rax
  401b43:  49 83 ef 08      sub    $0x8,%r15
  401b47:  4d 89 37         mov    %r14,(%r15)
  401b4a:  c3               ret
  401b4b:  0f 1f 44 00 00   nopl   0x0(%rax,%rax,1)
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
  4602d7:  e8 c4 ff ff ff    call   0x4602a0  \ clip
```

That turns the listing into a readable decompile of the definition.

**A short primitive is not called but copied** (see docs/Compiler.md, "Primitives
Copied in Place"). The first instruction of the copy has the primitive's name
beside it, and the rest of it follows with none, as `dup` and `*` do above. The
compiler keeps no record of a copy: `dis` compares the bytes of the listing with
every primitive that may be copied, with its probe and without (see "Probes
Left Out" there), and takes the longest that matches. Some things follow from that:

- **Other code with the same bytes gets the name.** `1 +` compiles to what `1+` is,
  and is shown as `\ 1+`, `8 +` as `\ cell+` and `3 lshift` as `\ cells`.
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
- **Every pop has a `drop` in it:** the load that makes the second item the top, and on
  x86-64 the `add` after it. After a `mov` of the top register (`x20`, `%r14`) to another
  one it is part of something else and has no name. The same goes for ARM64's in front of a
  conditional branch. On x86-64 an `if` moves `%r15` with `lea`, so its code is not a `drop`.
- **`dup` without its probe is how every push starts.** A push that goes on to load the
  top register has no name. On x86-64 `nip` without its probe is the end of every pop, and
  that `add` has none either, right after the load of a pop.

In this loop the push of `i @` is two instructions with no name, as that of `v @` is. The
last two are `8 +loop`:

```
> : total ( addr u -- n )  cells over + 0 -rot swap do i @ + 8 +loop ;
 ok
> dis total
total: 141 bytes at 004632F0 (dictionary)
  ...
  46335b:  49 83 ef 08            sub    $0x8,%r15
  46335f:  4d 89 37               mov    %r14,(%r15)
  463362:  4c 8b 34 2b            mov    (%rbx,%rbp,1),%r14  \ i @
  463366:  4d 03 37               add    (%r15),%r14  \ +
  463369:  49 83 c7 08            add    $0x8,%r15
  46336d:  49 8b 07               mov    (%r15),%rax
  463370:  48 83 c3 08            add    $0x8,%rbx
  463374:  0f 81 e1 ff ff ff      jno    0x46335b
  ...
```

With an array the load has its address as well, and the index is added up first:

```
> create arr 100 cells allot
 ok
> : sum ( -- n )  0 100 0 do arr i cells + @ + loop ;
 ok
> dis sum
sum: 120 bytes at 00463310 (dictionary)
  ...
  46335e:  49 83 ef 08              sub    $0x8,%r15
  463362:  4d 89 37                 mov    %r14,(%r15)
  463365:  48 8d 04 2b              lea    (%rbx,%rbp,1),%rax  \ i
  463369:  4c 8b 34 c5 d0 ca 84     mov    0x584cad0(,%rax,8),%r14  \ i cells arr + @
  463370:  05
  463371:  4d 03 37                 add    (%r15),%r14  \ +
  463374:  49 83 c7 08              add    $0x8,%r15
  463378:  49 8b 07                 mov    (%r15),%rax
  46337b:  48 83 c3 01              add    $0x1,%rbx
  46337f:  0f 81 d9 ff ff ff        jno    0x46335e
  ...
```

**A short word of your own is not called either.** What it is made of is compiled in its
place (see docs/Compiler.md, "Short Words Compiled in Place"). In `cube` above the second
`dup` and the first `*` are `sq`. Nothing says so: the compiler keeps no record of it, and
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
low: 25 bytes at 004602A0 (dictionary)
  4602a0:  49 83 ef 08           sub    $0x8,%r15
  4602a4:  4d 89 37              mov    %r14,(%r15)
  4602a7:  4c 8b 35 22 c5 3e 05  mov    0x53ec522(%rip),%r14        # 0x584c7d0  \ &lo
  4602ae:  4d 23 37              and    (%r15),%r14  \ and
  4602b1:  49 83 c7 08           add    $0x8,%r15
  4602b5:  49 8b 07              mov    (%r15),%rax
  4602b8:  c3                    ret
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
  45d328:  49 83 ef 08             sub    $0x8,%r15
  45d32c:  4d 89 37                mov    %r14,(%r15)
  45d32f:  4c 8b 35 5a f4 3e 05    mov    0x53ef45a(%rip),%r14        # 0x584c790
  45d336:  ff 25 5c f4 3e 05       jmp    *0x53ef45c(%rip)        # 0x584c798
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
t: 35 bytes at 0045D390 (dictionary)
  45d390:  49 83 ef 08           sub    $0x8,%r15
  45d394:  4d 89 37              mov    %r14,(%r15)
  45d397:  4c 8b 35 02 f4 3e 05  mov    0x53ef402(%rip),%r14        # 0x584c7a0  \ hits
  45d39e:  49 83 ef 08           sub    $0x8,%r15
  45d3a2:  4d 89 37              mov    %r14,(%r15)
  45d3a5:  4c 8b 35 fc f3 3e 05  mov    0x53ef3fc(%rip),%r14        # 0x584c7a8  \ lives
  45d3ac:  ff 15 06 f4 3e 05     call   *0x53ef406(%rip)        # 0x584c7b8  \ brain
  45d3b2:  c3                    ret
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
docs/Compiler.md), and there is no name to show for it. What it works on is named:

```
> variable v   create buf 40 allot
 ok
> : t 4 + v @ 5 v ! buf 16 + c@ ;
 ok
> dis t
t: 48 bytes at 0045D360 (dictionary)
  45d360:  49 8b 07                mov    (%r15),%rax
  45d363:  49 83 c6 04             add    $0x4,%r14
  45d367:  49 83 ef 08             sub    $0x8,%r15
  45d36b:  4d 89 37                mov    %r14,(%r15)
  45d36e:  4c 8b 35 2b f4 3e 05    mov    0x53ef42b(%rip),%r14        # 0x584c7a0  \ v
  45d375:  48 c7 05 20 f4 3e 05    movq   $0x5,0x53ef420(%rip)        # 0x584c7a0  \ v
  45d37c:  05 00 00 00
  45d380:  49 83 ef 08             sub    $0x8,%r15
  45d384:  4d 89 37                mov    %r14,(%r15)
  45d387:  44 0f b6 35 39 f4 3e    movzbl 0x53ef439(%rip),%r14d        # 0x584c7c8  \ buf + 16
  45d38e:  05
  45d38f:  c3                      ret
```

**A comparison in front of `if`, `while` or `until` has no name either.** The two are a
compare and a jump, and the jump is the opposite of the comparison, since it is
taken when the answer is false:

```
> : t 5 < if 1 else 2 then ;
 ok
> dis t
t: 49 bytes at 0045D320 (dictionary)
  45d320:  49 83 fe 05           cmp    $0x5,%r14
  45d324:  4d 8b 37              mov    (%r15),%r14
  45d327:  4d 8d 7f 08           lea    0x8(%r15),%r15
  45d32b:  0f 8d 12 00 00 00     jge    0x45d343
  45d331:  49 83 ef 08           sub    $0x8,%r15
  45d335:  4d 89 37              mov    %r14,(%r15)
  45d338:  41 be 01 00 00 00     mov    $0x1,%r14d
  45d33e:  e9 0d 00 00 00        jmp    0x45d350
  45d343:  49 83 ef 08           sub    $0x8,%r15
  45d347:  4d 89 37              mov    %r14,(%r15)
  45d34a:  41 be 02 00 00 00     mov    $0x2,%r14d
  45d350:  c3                    ret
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
hi: 31 bytes at 0045D320 (dictionary)
  45d320:  49 83 ef 08           sub    $0x8,%r15
  45d324:  4d 89 37              mov    %r14,(%r15)
  45d327:  41 be df 1e 44 04     mov    $0x4441edf,%r14d  \ s" hello"
  45d32d:  49 83 ef 08           sub    $0x8,%r15
  45d331:  4d 89 37              mov    %r14,(%r15)
  45d334:  41 be 05 00 00 00     mov    $0x5,%r14d
  45d33a:  e9 f1 9c fa ff        jmp    0x407030  \ type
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
