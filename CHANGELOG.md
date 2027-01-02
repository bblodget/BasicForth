# Changelog

## Unreleased

### Changed: `dis` shows Intel syntax on x86-64

A listing has the destination first, as on ARM64 and in the processor manuals, and no `%`
or `$`: `mov r14,QWORD PTR [r15]` where it was `mov (%r15),%r14`. The names beside the
instructions are the same. On ARM64 nothing changes. The x86 guide (`help x86`) and the
lesson `Machine-Code` show the new listings.

### Changed: `sdl-open` asks for X11 first

On a recent Wayland desktop such as Ubuntu 26.04, GNOME could say that `basicforth` was
not responding while a window was open and BasicForth waited at the prompt. `sdl-open` now
asks SDL for X11, then Wayland, then the bare console, and X11 windows are not checked
that way. Set `SDL_VIDEO_DRIVER` to choose another driver; see `help display`.

### Added: `dis-att`

`dis-att <name>` shows a word in AT&T syntax, as `dis` did before. The assembly source is
written in that, and `help x86-att` explains it.

### Fixed: `dis cr`

It stopped with `stack underflow` in v0.32.2, since `cr` is the first word in the code
region and `dis` looked at what was in front of it. No other word was affected.

### Fixed: building SDL3 on Ubuntu 24.04

`help sdl3-source` left out the development packages SDL needs, and its `cmake` step
stopped without them. They are in the first command now.

## v0.32.2 — 2026-12-31

### Fixed: BasicForth starts on a Raspberry Pi 5

It stopped with `fatal: guard page setup failed` where the kernel's memory
pages are larger than 4 KB. A Raspberry Pi 5 normally has pages of 16 KB, and
some other ARM64 systems have 64 KB. The guards around the data stack, and
those around the stacks of a thread, now fit all three.

- **The data stack holds 8192 items,** where it was 1024, on every machine. A
  word that leaves items behind in an endless loop still stops with
  `stack overflow`, a little later.
- **A thread's data stack is 64 KB,** where it was 8, and its return stack 128
  KB, where it was 80. `thread-dstack` and `thread-rstack` in `threads.fs`
  say so.

## v0.32.1 — 2026-12-31

### Added: `tutorial Optimizing`

A lesson on how the compiler thinks: why a sum of numbers, a stack word, a
short word or a local costs little or nothing, and what makes a loop slow.
It goes on from `tutorial Machine-Code`.

- **The page on `BASICFORTH_OPTIMIZE`** is now `help unoptimized`. `help
  optimizing` shows the lesson, and `help optimize` the new word.

### Added: `optimize`

`false optimize` turns the compiler's optimizations off for the definitions
that follow, and `true optimize` turns them on again, so one session can hold
a word compiled both ways. `BASICFORTH_OPTIMIZE=0` still turns them off for
the whole system.

### Fixed: bold and italic text that goes over a line break

`help` and `tutorial` ended every span at the end of its line, so where one
went on to the next line, the wrong words were bold, italic or colored. A
span now goes on to the end of its paragraph.

### Added: an exception to the license, for programs

BasicForth is under the GPL, version 2 only, as before. The new file
`LICENSE-EXCEPTION` lets a program written in BasicForth be distributed with
it, or as one executable with it, under any license its author chooses.
Changes to BasicForth itself stay under the GPL. `license` says so.

### Changed: `require` loads a file in decimal

`require` and `required` set BASE to decimal while the file loads, and put
it back afterward, also when the load fails. Before, a library loaded in
`hex` had its own numbers read as hex, with no message: `dis` then said
`cannot identify the running binary`.

- **A file that sets BASE for whoever loads it** does so only through
  `include` or `included`, which leave BASE as the file leaves it.

## v0.32.0 — 2026-12-28

### Changed: locals are kept in registers

A word written with `{:` compiles to much less code, on both
architectures, and often to what the same word written with `over` and
`>r` compiles to.

- **A definition with no call, no branch and no loop** between `{:` and
  `;` builds no frame. Its arguments stay in the registers and stack
  cells they arrived in. `: f {: a b c :} a b + b c + * ;` is 7
  instructions on x86-64, where it was 35, and 8 on ARM64, where it was
  52. The juggled word, `over + >r + r> *`, is 8 and 10.
- **A `do` or `?do` loop with no call and no branch in its body** loads
  the locals it reads once, in front of the loop, and stores those that
  `to` changed once, behind it. The loop of
  `: sumsq 0 {: n acc :} n 0 do i i * acc + to acc loop acc ;` is five
  instructions a round, none of which reads or writes memory, where it
  was 18 on x86-64 and 20 on ARM64. Up to eight locals are kept; if the
  registers do not suffice, the ones used least stay in the frame.
- **Everywhere else** a reference is one load into a register, with no
  push through the data stack, `to` stores the value from where it is,
  and `{:` takes its arguments from where they are.

| s | Laptop, before | after | Pi 400, before | after |
|---|---|---|---|---|
| `f`, 100 million calls | 0.33 | 0.16 | 1.99 | 0.45 |
| the same, juggled | 0.17 | 0.16 | 0.56 | 0.51 |
| `sumsq` of 100, a million calls | 0.10 | 0.03 | 0.63 | 0.18 |
| a word with a frame and two calls, 100 million calls | 0.34 | 0.29 | 2.13 | 1.12 |

- **Results are the same,** and so are the messages and what is stored
  before a fault. A loop that has no round changes no local.
- **Which words keep a frame:** one with a call, `if`, a loop, `exit`,
  `+to`, `[ ]`, or a word that is compiled as a copy, such as `/`,
  after `{:`; one with more than eight locals; one typed over several
  lines at the prompt (in a file it may span lines); and any word with
  `BASICFORTH_OPTIMIZE=0`. A loop with `+to` in its body keeps nothing
  in registers from round to round.
- **`tutorial Locals`** now says that a word without a frame costs what
  its juggled twin costs, and what a frame costs where there is one.

### Changed: the frame of locals is on the return stack

A word that keeps a frame for its locals (one with a call, a branch or
a loop after `{:`) now has it on the return stack, on both
architectures, with optimizations on and off.

- **What it does to code:** the frame is one `sub` from the stack
  pointer and one `add`, and a reference is one load from it. Nothing
  reaches into thread-local memory. `: two {: a b c :} a sq b sq + c + ;`,
  where `sq` is called, is 21 instructions on x86-64, where it was 33,
  and 19 on ARM64, where it was 47. On ARM64 a frame is a multiple of
  16 bytes.
- **Recursion in a word with locals goes deeper.** The locals stack
  had room for 2048 cells. The return stack of the main thread is the
  stack of the process, about 8 MB. A runaway recursion now reports
  `return stack overflow`, and `-5` from a worker's `join` where it
  was `-3`.
- **A worker thread has 80 KB of return stack,** where it had 64 KB,
  on both architectures: `(thread-rsize)` says 81920.
- **`>r` and `r>` work beside locals as before,** inside loops too.
  The compiler counts what the word has put on the return stack and
  finds the locals under it.
- **A word with locals is refused, while it is compiled, where that
  count cannot be kept.** Each of these compiled before, and only
  words with locals are checked:
  - `if >r then`, or a loop that leaves more or less there each
    round: `paths meet with unequal return stacks (this word has
    locals)`. A path that ends in `exit` does not count, so
    `>r ... if r> drop exit then ... r>` is accepted.
  - `{:` while a `>r` in front of it is still held: `the return stack
    is not as it was at the start of the word`. This worked before.
  - `r>`, `r@`, `2r>`, `2r@` or `unloop` that would take what the word
    did not put there: `nothing of this word's own on the return
    stack (it has locals)`. Before, `r>` took the return address.
  - `;` or `exit` with something left there: `something left on the
    return stack (this word has locals)`.
  - More than 28672 items put there by one word: `too much on the
    return stack (this word has locals)`.
- **A called word that changes the return stack of its caller breaks
  a caller with a frame.** `: c r> drop ;` called from a word with
  locals returned past that word before, and now returns into its
  locals. The compiler cannot see it. A caller without locals is as
  before.
- **A number left on the stack between `[` and `]` is taken for the
  mark of `begin` more often** if its lowest byte is 2 and it is
  below 2^33. It was a `mismatched control flow` before, for all but
  the number 2.
- **`tutorial Locals`** says where the frames are now, and its runaway
  example recurses in a place that is not the last: as it was written
  it had run forever since calls in the last place became jumps.

### Removed: the locals stack

With every frame on the return stack, the stack that locals had to
themselves is gone, on both architectures.

- **Seven words are gone:** `(lframe)`, `(lunframe)`, `(local@)`,
  `(local!)`, `(lp@)`, `(lp0@)` and `(lstack-size)`. They were the
  frame built by hand, for tests and for `threads.fs`.
- **`locals stack overflow` is no longer a message.** A recursion
  with locals that runs away is a `return stack overflow` (above).
- **A worker thread takes 106,552 bytes,** where it took 127,040: it
  has no locals stack and one fence less.
- **Compiled code is the same.** What went is in the engine: the
  pointer, and its save and restore in `catch`, `throw`, the
  interpreter and every reset, about 760 bytes on each architecture.

### Changed: a counted loop keeps its stack items in registers

A `do` or `?do` loop whose body has no call and no branch in it loads
the stack items it works on once, in front of the loop, keeps them in
registers from round to round, and stores those it changed once, behind
the loop. `+loop` takes a step that is a stack item from where it is. Both
architectures do this.

- **What it does to code:** the inner loop of a sieve,
  `do 0 i c! dup +loop`, is three instructions a round, where it was
  eight on x86-64 and six on ARM64, and the inner loop of a matrix
  product eight where it was thirteen.
- **Results are the same,** and so are the message and the stores made
  before a stack underflow or a bad address. A loop that has no round
  touches nothing.
- **A caught Ctrl-C can see a difference.** `catch` gives back the depth
  as before. The cells under the -28 hold what the stack had before the
  loop, where they held the items of some round.
- **A step made by `dup` or `over` is not pushed** in such a loop, so the
  loop needs one cell of stack less.
- **Which loops:** the body must leave the stack as deep as it found it,
  and work no deeper than six cells down. A loop with a call, a branch,
  `leave`, `unloop` or `j` in its body compiles as before, and
  so does every loop with `BASICFORTH_OPTIMIZE=0`.

The programs of the benchmark suite, against v0.31.0. The sieve and
`matrix` are the ones with such loops:

| ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Laptop, before | 16.5 | 10.6 | 0.65 | 10.7 | 3.5 | 11.9 | 89 |
| Laptop, after | 16.5 | 7.4 | 0.60 | 11.7 | 3.7 | 11.5 | 85 |
| Pi 400, before | 77 | 95 | 4.5 | 98 | 23 | 65 | 406 |
| Pi 400, after | 77 | 71 | 2.4 | 101 | 22 | 62 | 397 |

Medians of three runs of each build in turn. The differences in the
other programs are inside the spread of their runs. `bubble` on the
laptop takes 11 to 14 ms in both builds, by where its code lies in
memory.

### Changed: a name is looked up in one of 256 chains

`find`, the interpreter, `'`, `to`, `is` and `see` no longer walk the
whole dictionary for a name. Each word is in one of 256 chains as well,
picked by a hash of its name, and a lookup walks only that chain.

- **Starting and loading are faster.** Wall time, the mean of 10 runs:

  | | Laptop, before | after | Pi 400, before | after |
  |---|---|---|---|---|
  | start, then `bye` | 11.6 ms | 2.2 ms | 52 ms | 7.1 ms |
  | start and all 16 libraries | 55 ms | 4.4 ms | 290 ms | 28 ms |
  | start and the two font files | 27.7 ms | 2.6 ms | 140 ms | 9.0 ms |

- **What is found is the same:** the newest word of a name, in any
  case of its letters, and never a word that is still being defined.
  `words` and `marker` go by the list from the newest word, as
  before, and that list has the same order.
- **A header is 8 bytes longer.** The link of its chain is in front of
  it, so every offset from a header's address is what it was. A header
  with a name of up to 6 characters takes 48 bytes of the header region.
- **Compiled code is the same.**
- **New word:** `(find-nt) ( c-addr u -- nt | 0 )` gives the header a
  name is found at.

### Changed: `?dup` in front of a test is part of the test

`?dup if`, `?dup 0= if`, and the same in front of `while` and `until`
compile to one test and a branch, on both architectures. `?dup` was a
call.

- **300 million rounds of `?dup if`** take 0.13 s on the laptop where
  they took 0.41, and 1.09 s on a Raspberry Pi 400 where they took
  1.93.
- **Anywhere else `?dup` is laid down in place** of the call: 18 bytes
  on x86-64 where the call was 5, and about a fifth faster on the
  laptop.
- **`dis` shows the test** and no `?dup`.

### Changed: a loop with two known bounds has no compare

`10 0 do` loads the loop's two registers with their values. It used
to compare the bounds and branch past the loop if they were equal,
though both are numbers.

- **Two instructions on x86-64** where there were eight, and three on
  ARM64 where there were five. They are on the way in, so a loop that
  is entered often gains and a long one does not.
- **Equal bounds** compile a jump past the loop. The body is compiled
  all the same, so an error in it is still reported.
- **An address is a known bound too,** as in `arr 80 + arr do`.

### Changed: three smaller things on ARM64

- **An address used in a counted loop is made once,** in front of the
  loop, and kept in a register: up to five of them. A pass of
  `0 1000 0 do arr i cells + @ + loop` is five instructions where it
  was eight, and 300,000 of them take 0.35 s on a Raspberry Pi 400
  where they took 0.55.
- **A word with `>r` and `r>` that calls nothing saves no return
  address,** if it takes back what it put there:
  `: mix >r 1+ r> + ;` begins and ends with a `nop`.
- **`>r` and `2>r` write a zero in the half of their 16 bytes that
  holds no item.** A word that leaves an item on the return stack,
  `: t 5 >r ;`, now stops with `invalid memory address` wherever it
  is called from. Before, that was sure only for a word typed at the
  prompt; called from another word it returned to whatever was there.
  A word that takes its own return address and puts it back,
  `r> >r`, works as before.

### Added: `cell`, the size of a cell

`cell` is a constant, 8: the same as `1 cells`, under the name Gforth
gives it. It is not in the standard. `cell +loop` steps a loop over an
array of cells and compiles to an add of 8 (`help cell`).

### Changed: the manual is a short front door

`docs/BasicForth_Manual.md` is 139 lines where it was 1184: how to get
to a prompt, a first session, how to find things with `help` and
`tutorial`, and where everything is documented.

- **What it said and no other page did is in the reference pages and
  the guides now,** under the word it belongs to: what a failing
  script does, Ctrl-C and Ctrl-D at the prompt, `edit` on a deferred
  word, what `save` and `reload` do after a `cd`, `read-line` and a
  CR, the mode of a created file, what a block of the heap is, how
  `help` pages its output, and more of that kind.
- **Two things it said were not so,** and are right where they are
  now: a script that fails exits with status 1 only when its input is
  not a terminal, and at a terminal goes to the prompt; and an ARM64
  binary run by name under QEMU needs
  `QEMU_LD_PREFIX=/usr/aarch64-linux-gnu`.
- **Three reference pages disagreed and now agree:** a file that is
  loaded does note a redefinition, on stderr; `edit` takes `$VISUAL`,
  then `$EDITOR`, then `vi`; and `docs/Shelling_Out.md` no longer
  calls the binary statically linked.
- `README.md` no longer says that `edit` recalls a definition onto
  the prompt or that a `session.fs` is loaded.

### Fixed: `allocate` and `resize` refuse a size within a cell of 2^64

`-1 allocate` gave ior 0 and an address: the size and the cell that
`allocate` keeps in front of a block came round to 7 bytes, which the
system granted, and the caller was told it had all it asked for.
`-1 resize` did the same and the block then faulted. Both now give a
non-zero ior, 12, and `resize` leaves the block as it was.

### Fixed: `find` in a worker thread

A thread started with `thread` could not look a name up: `find` never
came back on x86-64, and ended the thread with `invalid memory address`
on ARM64. It finds what the main thread finds.

## v0.31.0 — 2026-12-26

### Changed: `>r`, `r>`, `pick` and the bounds of a loop stay in registers

More words work on the items where they are, as in the entry below, and
no longer end a block. Both architectures do this.

- **`>r` holds its item, and `r>` and `r@` take it from there.** Up to
  four are held. At a call, a branch or any other boundary they are
  pushed on the return stack in order, so a word that returns to what
  `>r` took, or drops what its caller pushed, does what it did. With
  nothing held, `r>` and `r@` read the return stack as before.
- **`pick` with a number in front of it** is one more item, the same as
  the one it names.
- **`negate invert abs min max 2/`,** and a shift by a count that is on
  the stack, take their operands where they are.
- **`do` and `?do` take the limit and the start from where they are,**
  and no longer write them to the stack to read them back.
- **The end of a line in a file does not end a block.** A definition
  written over several lines compiles as if it were on one. A line typed
  at the prompt and a line of `evaluate` still end one.
- **These still end a block:** `?dup`, `2>r 2r> 2r@`, division, and any
  word that is called.

| ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Laptop, before | 20.0 | 11.2 | 1.37 | 9.8 | 5.6 | 12.9 | 93 |
| Laptop, after | 17.0 | 10.0 | 0.66 | 9.8 | 3.7 | 12.0 | 87 |
| Pi 400, before | 78 | 109 | 10.5 | 100 | 27 | 64 | 450 |
| Pi 400, after | 80 | 96 | 4.1 | 102 | 22 | 64 | 405 |

Medians of three runs of each build in turn. Start-up measured 11.1 ms
before and 10.6 after on the laptop, and 49.9 and 50.2 on the Pi.
`core.fs` compiles to 79136 bytes of code on x86-64 where it was 82639,
and to 73692 on ARM64 where it was 75632. A pass of the inner loop of
`matrix` is 13 instructions on both, where it was 28 and 22. `fib` on
the Pi is the same instructions at another address, and its three runs
were 1 to 4 ms slower.

What a program or a reader may notice:

- **`dis` no longer names** `>r`, `negate`, `invert`, `abs`, `2/`,
  `min` and `max`. `tutorial Machine-Code` uses `m*` and `s>d` for its
  examples of a named primitive.
- With `BASICFORTH_OPTIMIZE=0` nothing here applies.

### Changed: the top of the stack stays in registers between two boundaries

Between one call or branch and the next, the compiler keeps track of
where each item is: a register, a cell already on the stack, a number,
or the loop's index. A word takes its operands from where they are. At
every call, branch, place a branch lands, `;` and line end the items are
written out, and the stack is as it was before: the top in R14 or X20,
the rest in memory. Both architectures do this.

- **Nothing is compiled for** `dup drop swap over rot -rot nip tuck 2dup
  2drop`. `2swap`, `2over` and `char+` are made of these and gain with
  them. `: square dup * ;` is a probe and one multiply: `imul %r14,%r14`
  or `mul x20, x20, x20`.
- **These take their operands where they are:** `+ - * and or xor`,
  `1+ 1- cell+ cells 2*`, a shift by a known count, the loads and
  stores, `+!`, `2@ 2!`, the comparisons, and a comparison in front of
  `if`, `while` or `until`.
- **The stack pointer moves once in a block,** and a load, a store and a
  probe stay where their word stands. A program computes what it did,
  with the same message and the same stores done when it runs out of
  items or reads a bad address.

| ms | fib | siev | matrix | bubble | mandel | cd16sim | fcp |
|---|---|---|---|---|---|---|---|
| Laptop, before | 23.5 | 12.9 | 1.74 | 16.4 | 8.3 | 14.7 | 114 |
| Laptop, after | 20.8 | 10.7 | 1.31 | 11.5 | 5.8 | 12.6 | 92 |
| Pi 400, before | 104 | 114 | 14.5 | 185 | 41 | 86 | 599 |
| Pi 400, after | 78 | 107 | 10.6 | 97 | 28 | 64 | 449 |

Medians of three runs of each build in turn. Start-up measured 11.1 ms
before and 10.5 after on the laptop, and 49.6 and 50.8 on the Pi, inside
the spread of its runs. `core.fs` compiles to 82639 bytes of code on
x86-64 where it was 103001, and to 75632 on ARM64 where it was 89332.

What a program or a reader may notice:

- **`dis` names fewer words.** `dup`, `+`, `@` and the others above have
  no instructions of their own to put a name beside. A copied primitive
  such as `s>d` is still named, and so are an address and `i`.
  `tutorial Machine-Code` shows the new listing.
- **`code space full` is reported with up to 640 bytes still free.**
- **On ARM64 a store by itself is one instruction longer,** and `drop
  drop drop` is four where it was three: the probe is an instruction of
  its own now.
- **A full stack is reported only when an item is written to it.** An
  item that is pushed and taken off again inside one block never leaves
  the registers, so `dup drop` on a full stack is not a stack overflow.
- With `BASICFORTH_OPTIMIZE=0` nothing here applies.

### Changed: an array indexed by `i` is one load or one store

What is done to `i` on the way to a load or a store no longer compiles
on its own. `cells`, `2*`, `1+`, `1-`, `cell+`, `char+`, a number added
or taken off, and the address of the array added on either side are kept
with the `i` that waits, as a scale and an offset. The word that uses it
compiles the whole address: `arr i cells + @` is the sum of the loop's
two registers and one load, and `7 arr i cells + !` the sum and one
store.

| A pass, in ns | `arr i cells + @ drop` | `7 arr i cells + !` |
|---|---|---|
| Laptop, before | 0.67 | 0.81 |
| Laptop, after | 0.19 | 0.05 |
| Pi 400, before | 1.69 | 3.89 |
| Pi 400, after | 0.60 | 0.29 |

The seven benchmark programs are within their run-to-run spread on both
machines; none of them indexes an array this way where it counts.

- **Which words use it:** the ones that took `i` before: `@ c@ w@ l@
  2@`, `! c! w! l! 2! +!`, `+ - * and or xor`, the comparisons, and `i`
  as the value of a store.
- **The scale stops at 8.** `i cells cells` is written out as before,
  and so is anything in front of a word with no use for it.
- **What you can see:** `dis` marks the line with the phrase, offset
  last: `\ i cells arr + @`. A program computes what it did, and with
  `BASICFORTH_OPTIMIZE=0` nothing here applies.

### Changed: `-rot` is a primitive

`-rot` was `rot rot` in `core.fs`. It is assembly now, and is compiled
in place as five instructions on x86-64 and three on ARM64, where it was
ten and six. `see -rot` says it is a primitive.

## v0.30.0 — 2026-12-25

### Changed: a counted loop keeps its index in registers

`do ... loop` and `+loop` no longer keep the index and the limit on the
return stack and take both off and put both back on every pass. The two
are in registers while the loop runs (RBX and RBP on x86-64, X27 and X28
on ARM64), and the end of a loop is an add and a branch.

| | sieve | empty loop, a pass |
|---|---|---|
| Laptop, before | 26.9 ms | 0.41 ns |
| Laptop, after | 22.5 ms | 0.20 ns |
| Pi 400, before | 221.8 ms | 3.97 ns |
| Pi 400, after | 191.5 ms | 1.12 ns |

On the Pi `matrix`, `bubble`, `mandel` and `fcp` are 3% to 5% faster as
well. A loop computes what it did. What a program may notice:

- **`i` after a `>r`** inside a loop gives the index. It gave what `>r`
  had put there.
- **`r@` inside a loop** is not the index. It was, by the way loops were
  built.
- **`i` in a word that has no loop of its own** gives the index of the
  loop that called it. It gave a return address.
- **Taking a loop's two cells off the return stack by hand,** in place
  of `unloop`, breaks the loop around it: those cells now hold that
  loop's registers.
- **`+loop` ends only where the index crosses the limit,** as the
  standard has it. It also ended where the index crossed the point 2^63
  away from the limit.
- **`dis`** names `i`, `j` and `r@` each, and shows `i` as the sum of the
  two registers.
- With `BASICFORTH_OPTIMIZE=0` loops are built the same way.

### Changed: `i` is used where it is, and `+loop` adds a known step

`i` is no longer pushed for the word behind it to pop. `i @` is one load
through the loop's two registers, `0 i c!` one store, `i +` an add, and
`1 cells +loop` an add of 8 and a branch.

| | sieve | bubble |
|---|---|---|
| Laptop, before | 22.8 ms | 26.8 ms |
| Laptop, after | 12.4 ms | 18.3 ms |
| Pi 400, before | 192.5 ms | 228.0 ms |
| Pi 400, after | 113.4 ms | 185.5 ms |

"Before" has the index in registers already. `fcp` is 4% to 5% faster on
both machines and `matrix` 8% on the laptop.

- **Which words take `i`:** `@ c@ w@ l@ 2@`, `! c! w! l! 2! +!`,
  `+ - * and or xor`, the ten comparisons of two items, and `i` as the
  value of a store (`i v !`, `i to x`). In front of anything else `i` is
  pushed as before.
- **`+loop`** takes its step from a number or a constant in front of it.
- **`2@` and `2!`** have a short form for any known address: `pair 2@`
  is two loads.
- **What you can see:** `dis` marks the lines `\ i @`, `\ i c!` and so
  on. A program computes what it did, and with `BASICFORTH_OPTIMIZE=0`
  nothing here applies.
- `fib` on the laptop measures 24.1 ms where it was 20.8, with the same
  instructions at another address, as in v0.29.0. `cd16sim` on the Pi
  measures 86.2 ms where it was 81.9.

## v0.29.0 — 2026-12-25

### Changed: a short colon word is compiled in place of a call

A colon word made of up to 8 numbers and words, such as
`: square dup * ;`, is no longer called from a definition that uses it:
what it is made of is compiled there again, as if it had been typed. The
optimizer then works across it, so `: t 3 square ;` compiles to a 9.

| | mandel | cd16sim | fcp | start-up |
|---|---|---|---|---|
| Laptop, before | 10.4 ms | 38.6 ms | 126.3 ms | 11.7 ms |
| Laptop, after | 8.8 ms | 28.8 ms | 122.5 ms | 11.9 ms |
| Pi 400, before | 55.2 ms | 167.8 ms | 653.6 ms | 48.3 ms |
| Pi 400, after | 42.0 ms | 134.1 ms | 643.5 ms | 50.2 ms |

- **What qualifies:** no more than 8 items; no `if`, loop, `exit`,
  `recurse`, local, string or other immediate word in it (comments are
  fine); nothing that touches a return address. Anything else is called
  as before, and so is every word with `BASICFORTH_OPTIMIZE=0`.
- **What you can see:** `dis` shows the word's instructions where the
  call was, and does not name the word. `see`, `'` and `execute` are as
  before.
- **Redefining a word** still leaves earlier definitions as they were.
- **To keep a call,** put `[ ]` in the word: `: square [ ] dup * ;`.
- **Start-up is 2 ms slower on the Pi** and about 1% on the laptop:
  `core.fs` compiles to more code (9.7 KB on x86-64, 7.3 KB on ARM64).
- `fib` on the laptop measures 20.4 ms where it was 18.4, with the same
  instructions at a different address. It is unchanged on the Pi.

### Changed: a short `does>` is compiled in place of a call

A word made by a defining word, such as `&lo` from
`: mask create , does> @ and ;  $FF mask &lo`, is no longer called from a
definition that uses it when the code after `does>` is short. Its address
and that code are compiled there, and the optimizer works across them:
`&lo` is a load and an `and`. A child with nothing after its `does>` is
its address, so for `: w: create -1 , does> ;  w: a` the phrase `a @` is
one load.

| | cd16sim before | cd16sim after |
|---|---|---|
| Laptop | 28.6 ms | 14.6 ms |
| Pi 400 | 131.8 ms | 84.2 ms |

The other six benchmarks are within 4% on the laptop and 2% on the Pi.
Start-up is unchanged on both.

- **What qualifies:** the rules of a short word, for what is after the
  `does>`: no more than 8 items, no `if`, loop, `exit`, `recurse`, local,
  string or other immediate word, nothing that touches a return address.
  What is in front of the `does>` can be anything.
- **Still called:** a child of a defining word with more than one
  `does>`, and every child with `BASICFORTH_OPTIMIZE=0`.
- **What you can see:** `dis` shows the child's address and the
  instructions where the call was. `see`, `'`, `execute` and `>body` are
  as before.
- **To keep a call,** put `[ ]` after the `does>`:
  `: mask create , does> [ ] @ and ;`.

### Fixed: a bad address and a full return stack no longer end the session

`0 @`, a store to an address that is not there, `execute` of a number,
and a return to something that was never a return address now print
`invalid memory address`. Recursion that never ends, or `>r` in a loop,
prints `return stack overflow`. Both then go to the prompt the way a
stack underflow does: stacks empty, definitions kept. Before, each ended
BasicForth with a segmentation fault.

    > 0 @
    invalid memory address
    > : t recurse 1+ ; t
    return stack overflow
    > 1 2 + .
    3  ok

- `catch` does not see these, as it does not see a stack underflow.
- A fault inside a C library called through the FFI still ends the
  process: the library may hold a lock or be halfway through an update.

### Changed: a fault in a worker thread ends that thread, not the process

A worker that underflows or overflows a stack, fills its return stack or
uses a bad address prints the message and ends. `join` gives the code
Forth 2012 has for it: -3 stack overflow, -4 stack underflow, -5 return
stack overflow, -9 invalid memory address. Before, any of these in a
worker ended BasicForth. A lock the worker held stays held, as with an
uncaught `throw`.

### Changed: `true`, `false` and `bl` are constants

They were colon words, and `true` was the most called word in `core.fs`
(126 calls). As constants they compile to a number in place, which the
optimizer can fold into the word after it. `see true` shows
`-1 constant TRUE`. The compiled code of `core.fs` is 1.1 KB longer. The
seven benchmark programs and start-up run as before on both machines.

### Added: `examples/intro.fs`, the program from the introductory video

The video "Introducing BasicForth" builds a program a word at a time at
the prompt: it asks your name, draws a red border and says hello in the
middle of the screen in changing colors until a key is pressed. This is
that program, with the same words in the same order and a comment for
each part. `basicforth examples/intro.fs` runs it.

## v0.28.0 — 2026-12-24

Three changes to compiled code, each with its own entry below. Together,
against v0.27.0, in ms:

    Pi 400     fib      111 to 103      bubble   249 to 235      cd16sim   411 to 167
               sieve    308 to 223      mandel    59 to  55      fcp       756 to 643
               matrix  18.1 to 14.7

    laptop     fib     21.0 to 17.8     bubble  32.1 to 29.1     cd16sim  79.5 to 37.8
               sieve   37.3 to 25.0     mandel  11.6 to 10.6     fcp       158 to 124
               matrix   2.7 to  2.1

### Changed: a definition checks for a stack item once

A word that touches no memory has a load in front of it that checks its
items are there. The compiler now leaves that load out where the code
before it, in the same definition, has already shown that they are:
`1+ 1+ 1+` checks once. On the Pi 400, in ms:

    fib     111 to 104      bubble  252 to 237      cd16sim  204 to 200
    sieve   228 to 221      mandel   59 to  58      fcp      759 to 746
    matrix  18.4 to 15.9

On the laptop:

    fib     20.1 to 18.6     mandel   11.8 to 11.2     fcp   157 to 152
    matrix  2.76 to 2.31     cd16sim  79.4 to 74.8

The sieve and `bubble` are within 1% there.

- **A program computes what it did, and stack underflow is reported as
  before:** by the word that found too few items, before it changed
  anything. The compiler starts counting afresh in each definition,
  after a call and wherever a branch lands.
- **`dis` shows fewer instructions.** `help x86-stack` and
  `help arm64-stack` have an example.
- **Compiled code is smaller.** That of `core.fs` is 2,405 bytes
  smaller on x86-64 and 3,216 on ARM64.
- **`BASICFORTH_OPTIMIZE=0` is as it was** on both.

### Changed: `move`, `cmove`, `cmove>` and `fill` are primitives

They were colon words that handled one byte in each pass of a loop. Now
they are assembly, 8 bytes at a time where that gives the same result.
For 4,096 bytes `move` takes 0.02 ns a byte on the laptop, from 2.3, and
0.15 on the Pi 400, from 13.4. Programs that copy or fill, in ms:

    Pi 400     cd16sim   410 to 204      sieve  310 to 228
    laptop     cd16sim  74.1 to 44.8     sieve  36.5 to 26.5

- **The results are the same.** `move` is right at any overlap. `cmove`
  and `cmove>` give what one byte at a time gives, so `cmove` to one
  byte above still repeats the first byte. A count of zero or less
  does nothing.
- **Too few items is reported by the word itself,** before it stores
  anything.
- **`see move` says it is a primitive,** as for the other three.
- **A copy may load and store 8 bytes at any address.** For memory that
  a device answers, mapped with `(mmap-dev)`, use the fetch and store
  of the width the device wants.

### Changed: `cells`, `cell+`, `2*` and `u>` are primitives, and `of` compiles in place

The four were colon words, reached by a call. They are assembly now, and
the compiler lays them down in place like `1+`: `cells` is one shift.
`u>` in front of `if`, `while` or `until` is one compare and one jump.
`of` lays down what `over = if drop` does where it laid down calls to
`over`, `=` and `drop`, and `endcase` its `drop` in place. In ms:

    Pi 400     cd16sim   200 to 167      fcp   745 to 648      mandel  58.0 to 54.6
    laptop     cd16sim  47.2 to 40.3     fcp   156 to 130      mandel  11.7 to 11.2

- **Results are the same,** and so are the errors of `case`, `of`,
  `endof` and `endcase`.
- **`see cells` says it is a primitive,** as for the other three.
- **`dis` names by what the code is.** `8 +` and `cell+` are the same
  instruction and show as `cell+`; `3 lshift` shows as `cells`.
- **With `BASICFORTH_OPTIMIZE=0`** `of` and `endcase` lay down calls as
  before.

## v0.27.0 — 2026-12-24

### Changed: the top of the data stack is in a register

The top item is in a register, X20 on ARM64 and R14 on x86-64, and the
rest of the stack is in memory as before. A word that only changes the
top item no longer loads it and stores it. On the Pi 400, in ms:

    fib      180 to 111      bubble   412 to 249      cd16sim   636 to 411
    sieve    461 to 308      mandel   151 to  59      fcp      1734 to 756
    matrix  29.9 to 18.1

On the laptop the gain is smaller, and one program is slower:

    sieve   40.2 to 37.7     bubble  36.3 to 30.9     mandel  11.1 to 11.8
    matrix  3.26 to 2.74     fcp      195 to 159

`fib` and `cd16sim` are within 2% of what they were there.

- **A program computes what it did,** with `BASICFORTH_OPTIMIZE=0` as
  well: the register is how the primitives themselves work.
- **Stack underflow is reported as before,** by the word that found too
  few items, and before that word has changed anything.
- **`dis` shows other instructions.** `help ARM64`, `help x86` and the
  Machine-Code tutorial describe the new ones. A load into `xzr` on
  ARM64, or into a register nothing reads on x86-64, is a check that an
  item is there.
- **Two cases that have no defined result give another one.** `-1 pick`
  returns a different value. After a `throw` that is caught, or a
  definition that is abandoned, the depth is what it was, as before; if
  the code had taken items that were on the stack before it started, the
  value of the top one of those may differ from what it was in v0.26.0.
- **Compiled code is smaller on ARM64 and larger on x86-64.** On ARM64
  `core.fs` takes 87,032 bytes of code where it took 91,004; with
  `BASICFORTH_OPTIMIZE=0` it takes 72,512 where it took 69,388. On
  x86-64 it takes 96,876 where it took 91,985.

## v0.26.0 — 2026-12-23

**Code, headers, data and the text of strings each have a region of
their own.** In v0.25.0 they lay one after another in a dictionary of
512 KB. Start-up is faster, there is room for far larger programs, and
only code can be run. Assembly changed on both architectures.

### Changed: code, headers, data and strings each have a region of their own

A word's machine code goes to a code region and its header (its name, its
flags and where its code is) to a region for headers. The data region
holds only what `here`, `,`, `c,`, `allot` and `create` work on, and the
text of strings has a space of its own (below).

    start-up        19 ms to 10    (laptop)    83 ms to 48    (Pi 400)

Looking up a word walks the headers, and they no longer have code and
data between them. Programs run as fast as before on both machines.

What changes for a program:

- **Room:** 64 MB for code, 64 MB for data, 16 MB for headers and 4 MB
  for the text of strings. The dictionary was 512 KB for all four.
  `unused` reports the room left for data. Memory is used only where
  it is written: the program takes 1.3 MB after start-up, as before.
- **`here`, `,`, `c,` and `allot` mean data inside a definition too.**
  `[ $90 c, ]` in a definition used to lay a byte of code; it now lays a
  byte of data, and the definition's code is not touched. A program that
  laid machine code this way has to change. The internal words
  `(code-here)` and `(code,)` are what the tests use for it.
- **Defining a word moves `here` only by its data.** `:` and `:noname`
  leave `here` alone, and do not align it. A constant, a value, a
  deferred word or `create` moves it by 16 bytes, a variable by 24. A
  program that measured a definition by the distance `here` moved gets
  another number.
- **Only code can be run.** The code region and the program's own code
  are executable; the data region, the headers, the string space and
  the stacks are not. A jump into data ends the program, as any wild
  jump does.
- **New errors.** `code space full`, when the code region is full, and
  `data space full`, when the data region is. `dictionary full` now
  means there is no room for another header. And `definition too long:
  name`, for a single definition with more than 1 MB of code, on both
  architectures: an ARM64 conditional branch reaches no further.
- **A word that uses `,`, `c,` or `allot` between `[` and `]`** can now
  end in a tail call, and be the target of one.
- **ARM64:** code that uses a variable, a value or a deferred word is
  one instruction longer, since data is further away. The timings are
  within their spread.
- **`dis`** shows a word's data at its address in the data region, takes
  it to end where the next data word's begins, and on ARM64 names the
  address an `ADRP` pair builds.
- **`tutorial Machine-Code`:** the step "Data behind the code" is now
  "Data apart from the code".

### Faster: a string in a definition

The text of `s"`, `s\"`, `."`, `c"` and `abort"` is no longer in the code
of the definition that uses it. It goes to a string space of its own, and
the code holds two plain numbers, the address and the length. Nothing is
called to fetch a string, and the numbers can be used directly by the next
word: `s" abc" nip` compiles the number 3.

    a string handed to a word        5.2 ns to 0.6    (laptop)
    s" abc" 2drop                    4.5 ns to none   12.4 ns to none

(laptop, then Pi 400.) Programs run as fast as before on both machines.

What changes for a program:

- **The string space holds 4 MB.** `core.fs` uses 7 KB of it, and 17 KB
  with nine libraries loaded. Past the end is an error like a full
  dictionary: `string space full`, the definition given up, and the
  prompt again.
- **A `marker`, an error in a definition and Ctrl-C** give back the string
  text with the rest.
- **`dis`** shows the text beside its address: `\ s" hello"`.
- **`tutorial Machine-Code`:** the step on text is now "Text becomes two
  numbers".

### Fixed: `:` refused once after a stack fault in a long definition

A stack underflow or overflow on the second or later line of a definition
left that definition half open, and the next `:` answered that a
definition was still open. The fault now drops the whole definition.

### Faster: a constant, variable, value or deferred word reached by `execute`

These words, and the children of a `does>` word, now share one short piece
of code and keep what they push in two cells of data beside it. `to`, `is`,
`defer!` and `does>` write those cells and no longer write into code.

A definition that names such a word already compiled it in place, so
programs run as fast as before. What gains is the word reached another
way: by `execute`, through a tick, or as the action of a deferred word.

    a constant, by execute                  5.5 ns to 1.5    14.2 ns to 4.6
    a deferred word, by execute             6.1 ns to 1.8    34.9 ns to 7.3
    a constant, as a deferred word's action 5.1 ns to 0.6    11.0 ns to 0.9

(laptop, then Pi 400.)

What changes for a program:

- **Each such word takes about 32 bytes more.** `core.fs` takes 188 KB
  over the four regions, was 171.
- **`dis` of such a word** shows the shared code and then its two cells,
  as `\ pushes: 42` and `\ then: return`.
- **`>body` of a colon word** gave the first number in its code. It gives
  a number that means nothing; the standard defines `>body` only for a
  word made with `create`.
- **`tutorial Machine-Code`** has a new step on where such a word keeps
  its data, and a `does>` example.

### Changed: `does>` on a colon definition, and `defer@` on a word that is not deferred, are errors

- **`does>` run when the newest word is a colon definition or a `:noname`**
  prints `does>: the newest word is a colon definition` and aborts. It
  used to overwrite the middle of that word's code; on x86-64 the word
  could then not be run at all. A defining word with no `create` in it now
  says so the first time it is used. `does>` on a constant, a value or a
  deferred word works as before.
- **`defer@` given an xt that is not a deferred word's** prints
  `defer@: not a deferred word` and aborts, as `defer!` does. It used to
  return a number that meant nothing.

Both can be caught with `catch`, as -1.

### Fixed: `does>` twice on a constant or a value (x86-64)

A second `does>` applied to a word made by `constant` or `value` wrote
past the end of that word's code, and whatever was laid down next with
`,` was corrupted. ARM64 was right.

## v0.25.0 — 2026-12-23

**The compiler optimizes, and the standard's core tests pass.** A
definition's numbers, constants, variables and comparisons compile into
the word that uses them, short words are copied in place, and a call
that ends a definition is a jump. Since v0.24.0 a program runs in this
much of its time, on a laptop and on a Pi 400:

    bubble sort        0.07   0.39
    chess (fcp)        0.11   0.46
    matrix multiply    0.12   0.59
    CPU simulator      0.14   0.50
    mandelbrot         0.14   0.84
    fib                0.21   0.61
    sieve              0.25   0.77

Starting up takes longer: 19 ms on the laptop, was 16, and 83 ms on the
Pi, was 76. `BASICFORTH_OPTIMIZE=0` in the environment turns the
optimizations off (`help optimizing`).

Every word of the standard's CORE and CORE EXT sets is defined, and
822 of the 824 lines of the standard's core tests pass.

Assembly changed on both architectures; the suites ran at `bb96508` on
x86-64, under qemu, and on the Pi 400, and only release notes changed
after it.

### Faster: short words are copied into a definition, not called

`dup`, `drop`, `swap`, `+`, `@`, `!`, `>r`, `r>` and 54 more short
primitives no longer compile as a call. Their own instructions are
copied to where they are used, so on x86-64 `: sq dup * ;` is
seven instructions and a return, and makes no call.

Against the build before it, on a laptop and on a Pi 400:

    matrix multiply    0.31   1.00
    fib                0.32   0.79
    sieve              0.40   0.89
    mandelbrot         0.41   0.97
    CPU simulator      0.48   1.03
    chess (fcp)        0.53   0.98
    bubble sort        0.74   0.97

The laptop gains two to three times. The Pi gains on two programs and
runs the CPU simulator 3% slower.

What changes for a program:

- **Nothing in what it does.** `BASICFORTH_OPTIMIZE=0` turns this off
  with the rest.
- **It takes more of the dictionary.** `core.fs` takes 171 KB, was 157
  (on ARM64 170, was 150).
- **`dis` shows the copied instructions,** each group with the name of
  its word. `i` and `r@` are the same instructions and show as
  `r@ or i`; `1 +` shows as `1+`.
- **The Locals lesson's timing step says something else now.** A word
  that juggles the stack is a little faster than the same word with
  locals: for ten million calls, 0.022 s against 0.033 s on the laptop
  and 0.17 s against 0.27 s on the Pi 400.

### Faster: numbers, constants, variables and comparisons compile into the next word

A number, a constant or a variable's address is no longer pushed and
then used. It waits for the word that follows:

    1024 4 *        one number, 4096
    4 +             one add instruction
    total @         one load
    x total !       one store
    1 total +!      one add to memory

A comparison directly in front of `if`, `while` or `until` is one
compare and one jump, with no flag in between:

    5 < if          cmpq $5,(%r15) ; jge
    0= until        cmpq $0,(%r15) ; jne

That alone takes a bubble sort to 0.70 of its time on the laptop and
0.82 on the Pi.

With tail calls, against the build before both and without the compare
and jump, on a laptop and on a Pi 400:

    mandelbrot         0.50   1.02
    chess (fcp)        0.68   0.87
    fib                0.80   0.90
    CPU simulator      0.81   0.92
    matrix multiply    0.88   0.88

Nothing changes in what a program does; `dis`
(`require disasm.fs`) shows the new code. `BASICFORTH_OPTIMIZE=0` turns this off with the rest.

### Faster: constants, variables, values and deferred words

A definition that names a constant, a variable, a value, a deferred word
or a word made with `create ... does>` no longer calls that word. The
number or the address is compiled into the definition itself; a value is
read from its cell and a deferred word is called through its cell, so
`to` and `is` still take effect on code already compiled.

Against v0.24.0, on a laptop and on a Pi 400:

    bubble sort        0.12   0.48
    chess (fcp)        0.31   0.58
    CPU simulator      0.35   0.56
    matrix multiply    0.47   0.72
    mandelbrot         0.68   0.95

A store to a variable inside a loop went from 30 ns to under 1 on the
laptop. Nothing changes in what a program does. `dis` shows the new code
and still names the word (`\ hits`); `tutorial Machine-Code` has a step
on it.

One thing a program could notice: a deferred word now runs its action in
its own place. An action that ends with `r> drop` leaves the word that
called the deferred word; before, it only left the deferred word.

### Faster: `2@`, `2!`, `+!` and comparisons

`2@`, `2!` and `+!` are machine code now, on x86-64 and ARM64. They were
Forth words that made five or six calls each. A loop that reads a pair
with `2@` takes a little over half the time it did, on both machines.

On x86-64, `=` `<` `>` `<=` `>=` `0=` `u<` `u<=` and `u>=` no longer
contain a conditional jump, so they cost the same whichever way the
answer goes. A bubble sort of 6000 numbers runs in 0.59 of its v0.24.0
time on a laptop and 0.55 on a Pi 400.

`min` and `max` on x86-64 have no conditional jump either, and `<>`,
`0<>` and `0>` are machine code on both architectures. `see <>` now
reports a primitive where it showed Forth source.

Nothing changes in what any of these words do.

### Faster on ARM64: a word that calls nothing does not save its return address

A definition used to open by saving X29 and X30 and load them back at
each way out. One with no call left in it has a `nop` in each of those
places:

    : sq dup * ;        nop ; dup ; * ; nop ; ret
    : a2 a1 ;           nop ; nop ; b a1

A word that uses `>r`, `r>` or `r@`, or calls a word that might, keeps
the pair. On a Pi 400 a chain of three words that each only call the
next takes 3.1 ns, was 9.7; the matrix multiply and mandelbrot run in
0.92 of their time. `dis` shows the `nop`s. `BASICFORTH_OPTIMIZE=0`
turns it off with the rest. x86-64 never had the pair.

### New: tail calls, and tail recursion that does not use the return stack

A definition that ends by calling another word now jumps to it. A word
that calls itself last, with `recurse`, loops:

    : countdown  dup 0> if 1- recurse exit then drop ;
    10000000 countdown

runs ten million deep, where it overflowed the return stack. An endless
`: forever recurse ;` runs until Ctrl-C.

A word that reaches for return addresses (`r> drop` to leave its caller,
and the like) keeps working: the compiler follows which words do that,
and leaves their calls as calls. `dis` shows the jump in place of the
call and the `ret`.

With `BASICFORTH_OPTIMIZE=0` in the environment no call becomes a jump,
so a deeply tail-recursive word can overflow there. That variable turns
off this and the other compiler optimizations; it is for finding out
whether one of them is behind a problem.

### New: the standard core tests

`make run-standard` runs the core tests that most Forth systems are
checked with, and `make gates` includes it. 822 of 824 test lines pass;
the two that do not are `find`, which takes an address and a length
here, and are listed in `tests/standard/expected-failures.txt`. `make
coverage` reports which of the standard's words are defined: 242 of 435.

### New: the rest of CORE EXT

Eleven standard words: `2>r` `2r>` `2r@`, `roll`, `buffer:`, `c"`,
`s\"`, `defer!`, `[compile]`, `save-input` and `restore-input`. Every
word of the standard's CORE and CORE EXT sets is now defined. Each has a
`help` page.

    s\" one\ttwo\n" type        a tab between, a line end after
    1 2 3 2 roll . . .           1 3 2
    100 buffer: scratch          100 bytes, named

An unknown escape in `s\"` is an error (`bad escape: \d`).
`examples/dice.fs` called its die `roll`; it is `d4` now.

### New: `[if]` `[else]` `[then]` `[defined]` `[undefined]`

Conditional compilation, as the standard has it. A file can now say

    [undefined] 2rot [if]
    : 2rot  >r >r 2swap r> r> 2swap ;
    [then]

and the definition is read only where it is needed. The skipped text can
run over any number of lines, in a file or typed at the prompt.

### New: `refill`

`refill ( -- flag )` takes the next line of the input and makes it the
line being read: the next line of a file being loaded, another line from
the keyboard (under the `... ` prompt) or from a pipe. It answers false
when there is no more, and always inside `evaluate`. A word can now read
past the end of its own line, which is what `[if]` will be built on.

Lines read this way at the prompt are kept with the line that started
them, so `see`, `save` and `redo` have the whole group. `help refill`.

### Changed: `*/`, `;`, `s"`, `."`, `abort"` and `word`, to the standard

- **`*/` and `*/mod` round toward zero,** as `/`, `mod` and `/mod` do.
  Only a negative result with a remainder changes: `-7 2 3 */ .` was
  -5 and is -4, and `-7 2 3 */mod . .` was `-5 1` and is `-4 -2`.
- **A postponed `;`, `s"`, `."` or `abort"` compiles whatever STATE is.**
  A word that postpones `;` can end a definition from between `[` and
  `]`. Typed ones are as before, at the prompt too. One thing that
  worked is now refused: an immediate word that postpones `s"`, `."` or
  `abort"`, run at the prompt with no definition open, says `no
  definition is open` where it used to interpret.
- **`word` keeps a space that is part of the text.** It dropped one
  space before every parse, and drops only the one that ends a name:
  `: two 2 0 do [char] , word count type [char] | emit loop ;` then
  `two one, two,` printed `one|two|` and prints `one| two|`.

### Fixed: division overflow, strings run twice, `.(`, and more

- **x86-64: a quotient too big for a cell killed BasicForth.**
  `-9223372036854775808 1 -1 */ .` ended the process with a floating
  point exception. `*/` `*/mod` `sm/rem` `fm/mod` and `um/mod` now give
  what ARM64 gives for every input.
- **`.(` printed a space in front of its text.** `7 . .( hello)`
  printed `7  hello` and prints `7 hello`. `examples/hello.fs` prints
  its lines without the leading space.
- **`s"`, `."` and `abort"` lost a space when one word ran them twice.**
  The second text of `: two postpone s" postpone s" ; immediate` lost
  its first space.
- **`'` or `postpone` with no name after it** quietly used an unrelated
  word. It is an error now, and `find` does not find an empty name.
- **ARM64: `quit` inside `[ ]` left the definition open,** and Ctrl-D
  did nothing afterwards.
- **`help` read its pages one character at a time.** Under ARM64
  emulation `help [if]` took 20 s; it takes 1.

### Fixed: four bugs the standard tests found

- **`um/mod` on ARM64** gave wrong answers for a divisor above 2^63:
  `-1 -1 um* -1 um/mod` answered 0 0. x86-64 was right.
- **A loop can have more than one `while`,** and `until` or `again` can
  close a loop that has one, as the standard allows:
  `begin … while … while … repeat … then`. Two forms that were never
  standard but used to compile are now refused:
  `begin … while … else … repeat` and `begin … while … then … until`.
- **`leave`** kept only 8 pending exits and wrote past its table on the
  ninth. It keeps 32, and says `too many pending (limit 32): leave` for
  one more.
- **`word`** stopped at white space whatever delimiter it was given. It
  parses up to its delimiter now.

### Fixed: `deps` and a long path

`deps` and `word-deps` refused a file whose path was longer than 63
characters, with `deps: name too long` or a check that "did not finish".
An install under a deep directory met it. A path of up to 255 characters
is taken now.

## v0.24.0 — 2026-12-18

**Ctrl-C stops the program, not BasicForth, and output can be `buffered`.**
Assembly changed on both architectures; the suites ran at `af57150` on x86-64,
under qemu, and on the Pi 400, and only release notes changed after it.

### Changed: Ctrl-C stops the program, not BasicForth

An endless loop used to take your session with it. Now you get the prompt back,
with everything you defined:

    > : hello  begin ." Hello, World! " again ;  ok
    > hello
    Hello, World! Hello, World! Hello, World!
    interrupted
    >

At the prompt, Ctrl-C gives up the line you were typing. **It no longer exits**:
use `bye` or Ctrl-D. In `sh` and other commands it stops the command only.

A program can catch it, as code -28, to clean up or say goodbye (`help catch`).
Pressing it twice quickly goes to the prompt whatever the program catches.
Scripts still end on Ctrl-C.

### New: `buffered`, `unbuffered` and `flush`

A program that prints a lot can save its output up and send it in large pieces:

    : hello  buffered  0 begin  ." Hello World " 1+ dup . cr  again ;

A loop like that one runs about eight times as fast. A game that says
`buffered` sends each frame in one piece, so it never shows half drawn;
`examples/snake.fs` now does. `flush` sends what is saved so far, and
`unbuffered` goes back to normal. Programs that do not ask print exactly as
before. See `help buffered`, or the end of `tutorial Printing`.

### Changed: `buffered` output survives `kill`

A `buffered` program stopped from outside used to lose what it had saved, up
to 8 KB: the end of its log. Now `kill`, `timeout`, a closed terminal, and
Ctrl-C on a script with its input redirected all send it first. The program
still ends the same way, with the same exit status. `kill -9` cannot be
helped.

A script that writes a lot to a file or a pipe should say `buffered` on its
first line: a million rows take 0.1 s in place of 2.7 s. See `help buffered`.

### Faster: printing numbers

`.`, `u.`, `.r` and anything else built on `<# #s #>` turn a number into
digits six to seven times as fast. A loop that prints a line of text and a
number runs nearly four times as fast on a laptop and nearly three times as
fast on a Raspberry Pi 400. Nothing prints differently.

### New: `tutorial Terminal`

A lesson on the screen and the keyboard: `color` and `background`, `bold`,
`italic` and `reverse`, `at-xy`, the screen's size, `key` and `key?`. It ends
with a character you steer with the arrow keys, and a sketch pad made from
it. Fourteen short steps, about ten minutes.

### New: `background`

`background ( n -- )` sets the color behind the text, from the same sixteen
colors as `color`. `normal` puts it back.

    15 color 1 background ."  white on blue " normal cr

`1 background page` clears the whole screen to blue on most terminals. See
`help background`.

### New: `bounds`

`bounds ( addr u -- addr+u addr )` turns a string into loop limits, so `i` is
the address of each character:

    : shout  s" hello" bounds do  i c@ 32 - emit  loop ;   shout    \ HELLO

It is not in the Forth standard, but most Forths have it under this name. See
`help bounds`, or the new step "Walking a string" in `tutorial Strings`.

### Added: `tutorial Files`

A 16-step lesson on reading and writing files: make one, check that it worked,
read it a line at a time, add to the end, and keep a best score between runs.

### Added: `delete-file` and `reposition-file`

Two words from the standard File-Access set. `delete-file` deletes a file by
name. `reposition-file` moves to a byte position in an open file, so a program
can go back to the start, or go to the end and add to it:

    r@ file-size abort" size"  r@ reposition-file abort" seek"

`delete-file` refuses a directory, and refuses a name longer than 255
characters rather than shortening it and deleting a different file.
`help files` describes both.

### Added: bare `sh` opens a shell

    > sh
    Starting a bash sub-shell; type exit to return to BasicForth.

It runs `$SHELL`, or `/bin/sh` if that is not set. Without a terminal it prints
the usage line, as before. `help shell` now says where the line is drawn: the
built-in words look around, and changing files is done through `sh`.

### Changed: `bye` in a script keeps quiet when nobody is watching

A script that ended with `bye` used to leave `Goodbye!` as the last line of a
file or a pipe its output was sent to. Now it says nothing there. At the
prompt, and in a script printing to a terminal, `bye` says `Goodbye!` as
before.

### Changed: `.module` lists only your words

Words that came from other files are counted on one line instead of listed, so a
library no longer buries your program:

    > .module
    11 words in this module (newest first):
    try-score load-best save-best best add-line count-lines count-line show buf must fid
    and 81 from disasm.fs, shellutil.fs

Yours are the words you typed and the words in the file you started with or
loaded with `load`.

### Changed: `where` prints the line as well as the file

    > where pad-use
    /usr/local/share/basicforth/forth/pad.fs:308

The line is where the definition starts, in the same form as a load error. A
word that takes a filename, such as `more` or `deps`, wants the path without
the line; `word-deps <name>` runs `deps` on a word's file directly, and
`where-path` still returns the path alone.

### Fixed: a color left on no longer tints `help` or a tutorial step

With a `color` or `background` still on, `help` printed its first line in it,
and a tutorial step cleared the whole screen to it and then drew its text in
bars of the normal color. Both now reset to `normal` first.

### Fixed: formatting a very large double in binary

`<# #s #>` on a double with more than 68 binary digits wrote past the start of
its buffer. The buffer now holds all 128.

### Fixed: a file that stopped with an error can be loaded again

After an `abort"`, a `throw` or a stack underflow in a file you were loading,
every later attempt said the file was "already loading — skipped" until you
restarted BasicForth.

## v0.23.0 — 2026-12-15

**A file that redefines a word says so.** Assembly changed on both
architectures; the suites ran at `dd229a8` on x86-64, under qemu, and on the
Pi 400, and only release notes changed after it.

### Added: CI on GitHub Actions

Every push to `staging` and `main`, and every pull request, now runs the four
suites on GitHub's runners: once on x86-64 and once on ARM64, each built and
run natively. The run also fails when a test skips that is not on the list
in `tests/ci-skips.txt`, so a package missing from the runner cannot quietly
switch a section off. CI reports and does not gate; the Pi is still the run
that decides a release. `docs/Versioning.md` §On every push has the details.

### Added: a file that redefines a word says so

Loading a file that redefines a word from somewhere else now prints one line
and carries on:

    dice.fs:14: redefined seed (was built in)
    mylib.fs:52: redefined sq (was in math.fs)

Until now the `redefined` note appeared only at the prompt, so a library could
replace a core word for everything loaded after it without a sound. The note
goes to stderr, so a script's output is unchanged. A file's own words, a
reload of the same file, a module loaded back, and words typed at the prompt
get no note; `core.fs` at startup is exempt. Each note is printed once per
session, so `reload` and `edit` do not repeat it. `help include` describes it.

### Changed: `pad` in `pad.fs` is now `pad-use`

`pad.fs` named its "choose a controller slot" word `pad`, which replaced the
standard `pad` scratch buffer in any program that loaded the library. The
slot word is now `pad-use`, and `pad` is the buffer again everywhere:

    0 pad-use  pad-dx p1-walk
    1 pad-use  pad-dx p2-walk

A program that calls `<n> pad` to choose a slot must change to `<n> pad-use`.
Left alone it still loads, and is wrong: `pad` leaves the number where it was
and puts the buffer's address on top of it.

The new note found five more collisions in the stock tree, all renamed:
`disasm.fs`'s private `(xt>nt)`, which had a different stack effect from the
one in `core.fs`; three SDL bindings and `(c-bool)` that `sound.fs` and
`sdl3.fs` each declared; the Chase lesson's and `game-template.fs`'s `erase`
seam, now `wipe`, which had replaced the standard `erase`; `step` in
`examples/cam.fs`, now `evolve`; and the entry word of `examples/cat.fs`, now
`main`, which had replaced the built-in `cat`.

### Fixed: `]` with no definition open compiled into nowhere

Typing `]` outside a definition switched to compile mode with nothing to
compile into. Whatever followed was compiled into dictionary space no word
could reach, and the only sign was the `...` prompt, with no hint that `[` was
the way back. `]` now refuses there and the line stops:

    > ]
    no definition is open: ]

`[ ... ]` inside `:` and `:noname` is unchanged. A stray `]` in a file is now
a load error on its own line.

### Fixed: `source-id` inside a file, and after an error

`source-id` answered 0 inside a file being loaded, the same as at the
terminal. It now answers a file id there: a number that is neither 0 nor -1,
and differs between two files loading at once. It is a value to test, not a
handle: a file is read whole before it runs, so the file words refuse it.

Two errors left it wrong at the prompt for the rest of the session, and
`keep`, which tests it for 0, then did nothing without saying so:

- A throw inside `evaluate` that nothing caught left it at -1.
- On x86-64, an `evaluate` that failed could leave it at an arbitrary number.

Both are fixed, on both architectures.

### Fixed: a sound test that raced the audio thread

"tone sequencing on tone-ch" asked for the tone channel to grow by exactly
one tone's bytes, while the audio thread was draining it. On a slower machine
a buffer went in between and the test failed. It now asks that the queue
grew, and by no more than one tone. Only the test changed.

## v0.22.0 — 2026-12-13

**`chip`: packages from a shell.** The packaging words now have a command
line of their own, installed beside `basicforth`. No assembly changed since
v0.21.0; the suites ran at `8ea87d1` on x86-64, under qemu, and on the
Pi 400, and `08a51be`, the merge released here, is the same tree.

### Added: `chip`, the packaging commands from a shell

`chip` — *CHIP Handles Installing Packages* — runs the words in `pkg.fs`
without opening BasicForth. `make install` puts it beside `basicforth`.

    chip add-source brandon https://github.com/bblodget/basicforth-packages
    chip install greeting
    chip refresh
    chip upgrade --yes

- The commands are `install`, `remove`, `packages`, `upgrade`, `rollback`,
  `add-source`, `remove-source`, `sources` and `refresh`. Each is the word of
  that name, with `install` and `remove` standing for `pkg-install` and
  `pkg-remove`. `chip help` lists them, and `help chip` in BasicForth
  describes them.
- `--yes` (or `-y`) answers every question yes.
- With no terminal to ask on, a question goes unanswered: `chip` says so,
  does nothing, and exits 1. A pipe or a cron job does not get to say yes.
- The exit status is 0 when what was asked for was done or declined with `n`,
  1 when it was refused or failed, and 2 for a command line that made no
  sense.
- An argument reaches its word as a string and is never read as Forth.
- Under `chip`, messages name the command as you typed it (`chip install:`),
  and hints name `chip` commands.

## v0.21.0 — 2026-12-13

**Move an installed package to a newer commit, and back.** `refresh` fetches
the sources' lists, `upgrade` moves a package to the commit its source now
pins, and `rollback` returns to the one before. No assembly changed since
v0.20.0; the suites ran at `ea1f894` on x86-64 and under qemu, and on the
Pi 400 at `e03cb97`, which is the same tree.

### Added: `refresh`, `upgrade` and `rollback`

A package installed by name stays at its commit until you move it.

    refresh
    packages
    upgrade dark-star
    rollback dark-star

- `refresh` fetches every source's list again and changes nothing installed.
  A source that cannot be fetched keeps the list it had.
- `upgrade <name>` moves a package to the commit its source now pins. It
  clones that commit beside the current one, shows the old and new commit,
  the version, and any page, lesson or command added or dropped, and asks.
  Answer `n` and the new clone is removed. With no name it goes through every
  outdated package, asking about each.
- `upgrade` does not fetch the lists: it acts on what `packages` shows, and
  `refresh` is the step that learns of newer commits.
- `rollback <name>` returns to the clone the upgrade kept, with no network.
  The commit it leaves is kept in turn, so a second `rollback` goes forward
  again. One earlier commit is kept; the next upgrade deletes the older one.
- Both check the package's links and clones against the record before
  changing anything, as `pkg-remove` does.
- Both first repoint every link to where the record says, so a move that
  starts from an interrupted one, or fails partway itself, leaves a package
  `rollback` and `pkg-remove` still accept.
- `pkg-remove` deletes the kept clone along with the live one, and
  `packages <name>` shows the kept commit.
- The record of installed packages gains a `kept` line. A BasicForth older
  than this one stops with a message at a record that has one.

## v0.20.0 — 2026-12-13

**Install a package by name.** Add a source once, and `pkg-install <name>`
fetches a package at the commit that source pins. No assembly changed since
v0.19.0; the suites ran at `c4422e2` on x86-64, under qemu, and on the Pi 400.

### Added: sources — `add-source`, `sources`, `remove-source`, and `pkg-install <name>`

A **source** is a git repository holding one file, `packages`, that
lists packages: for each, a description, the package's own repository, and
the full commit id the source's keeper read.

    require pkg.fs
    add-source brandon https://github.com/bblodget/basicforth-packages
    packages
    pkg-install greeting

- `add-source <name> <address>` is the trust decision: it says what trusting
  a source means, asks, and fetches the manifest. Run again on a source you
  already have, it refetches without asking. `sources` lists them, and
  `remove-source <name>` takes one off the list; what you installed from it
  stays installed.
- `pkg-install <name>` clones the package **at the pinned commit** into
  `~/.basicforth/packages/<name>/<commit>/`, checks the clone is at that
  commit, and links it the way a checkout is linked. The fetch comes before
  the plan, because the plan is read off the tree; answer `n` and the clone
  is removed.
- `packages` now also lists what each source offers, marked `installed`, or
  `outdated` when the source's pin has moved on from yours. `packages <name>`
  works for a package that is only on offer.
- `pkg-remove` deletes the clone of a package installed by name, after
  checking it is a real directory inside the real package root.
- A bare name that is also a package directory in the current directory
  means the directory, and the plan names the source it is hiding.

What a source says is treated as remote data. A package name, an address and
a commit id are each checked when read, and an entry that fails is not
offered. Addresses are limited to `https://`, `ssh://`, `git@host:path` and
absolute paths, because git accepts address forms that run a command.

Not in this release: moving an installed package to a newer commit
(`pkg-remove` it and install again), and choosing between two sources that
offer the same name (it refuses and names both).

## v0.19.0 — 2026-12-13

**See what is installed, and keep it current.** `packages` lists what
`pkg-install` has put in place, and `pkg-install` on a package that is already
installed now refreshes it instead of refusing. **Still the local half
only.** Adding a source, installing by name and the `chip` command line remain
the design in `docs/Package_Install.md`. No assembly changed in this release;
all four suites ran on the Pi 400 at `532426a`.

### Added: `packages` — what is installed

`packages` lists the installed packages with their descriptions, and
`packages <name>` shows one: its version, home page, where its checkout is,
and what to type for each thing it installed (`require`, `help`, `tutorial`,
the command). In `pkg.fs` with `pkg-install` and `pkg-remove`; `help packages`.

Which packages are installed comes from the record `pkg-install` keeps. What a
package says about itself is read from its `package.info` each time, so it
follows the checkout, and it is printed with control characters replaced: a
description cannot send escape sequences to the terminal. A `package.info`
that has since been edited into something `pkg-install` would refuse, or
deleted, is noted beside that package and does not stop the listing.

Only installed packages are listed. Packages that could be installed from a
source are still the design in `docs/Package_Install.md`.

`help packages` now answers with this word. The installing guide's section on
the package directory, which had that name, is `help package-root`.

### Changed: `pkg-install` on an installed package refreshes it

A local install is links into the checkout, so a `git pull` there was already
live for everything under `src/`. A page, lesson or command the pull ADDED was
not, and `pkg-install` answered "is already installed". It now compares the
checkout with what it recorded, shows only the difference (links to make,
links to take away, a changed version), and asks once. With nothing to change
it says so and asks nothing. A link to take away gets the same checks
`pkg-remove` makes, and a recorded link deleted by hand is put back. The same
name from a different directory is still refused.

### Changed: `bye` no longer asks after nothing but a `require`

A typed `require` that defines words is captured, so `save` keeps it, and
that marked the session as having unsaved changes. Loading a library to run
one word, `require pkg.fs` then `packages`, ended every session on "unsaved
changes — save first?". In a session with no current file, a line that is
nothing but `require <file>` is now captured without counting as unsaved
work: `save <name>` still writes it, and `bye`, `new` and `load` do not ask
about it alone. A definition typed as well, or anything else on the line,
and they ask as before. With a current file nothing changes: a `require`
typed there is a change to that module.

### Added: `make gates` — the pre-merge checks as one command

`make gates` runs the four suites for this machine's architecture (unit,
integration, PTY, lessons) with `BASICFORTH_PATH` and `BASICFORTH_DOCS`
cleared, so the result does not depend on the shell it was run from.
`make gates-all` adds the ARM64 suites under qemu.

## v0.18.0 — 2026-12-12

**One word to install a package.** `pkg-install` links a package checkout into
`~/.basicforth`, and `pkg-remove` takes it out again, which retires the install
script each package had been carrying by hand. **This is the local half
only.** The package has to be on your machine already: listing what is
available, adding a source, installing by name and the `chip` command line are
still the design in `docs/Package_Install.md`.

### Added: `pkg-install` and `pkg-remove` — the first packaging verbs

- `require pkg.fs` brings two words that replace the per-package
  `install-package.sh` script:

      pkg-install ~/Dev/dark-star       \ link a checkout into ~/.basicforth
      pkg-remove dark-star

  `pkg-install` reads the checkout's `package.info`, shows every link it will
  make — `lib/<name>`, each `docs/Packages` page and `docs/Tutorials` lesson
  as `<name>::<page>.md`, and `bin/<name>` in `~/.local/bin` — asks, links,
  records what it made in `<root>/installed`, and ends with the entry file's
  `deps` report.

- **Deletion is bounded twice.** `pkg-remove` deletes only what the manifest
  authorizes *and* what still has the shape install gives — a symlink, in the
  directory install uses, pointing where the record says. Either alone is too
  weak: the manifest is editable text, and the shape rule alone would claim
  links made by hand. Every entry is checked before any is deleted, nothing is
  followed or removed recursively, and a link that is simply gone is treated
  as already done, so an interrupted install is undone by `pkg-remove`.

- **A hand-made layout is adopted by installing over it.** A link that already
  leads to the same target is recorded rather than refused, so the two
  packages on a machine that predate `pkg.fs` become managed with one
  `pkg-install` each. A link to anywhere else, or a file where the command
  would go, is refused with the path named.

- **Names are validated on read**, not trusted: `Package:` and page filenames
  are lowercase letters, digits and internal dashes, because both are spliced
  into paths under the root and `../../x` fits that pattern perfectly.

- Not `install`/`remove`: those verbs are reserved for the `chip` command line
  (still to come), where they have a namespace of their own. In the flat
  dictionary `remove` is a name any list library wants, and `help install`
  already answers with the installing guide. `pkg-` follows `snd-`, `pad-`,
  `wav-`.

- `pkg-yes`, `pkg-root` and `pkg-bin` round it out; `BASICFORTH_BIN` moves the
  command directory the way `BASICFORTH_PACKAGES` moves the root, which is
  what lets the suite install into throwaway directories. Reference:
  `help pkg-install`.

### Added

- **`s,` and `nl,`** — append the bytes of a string, and a newline, to the
  dictionary. `,` and `c,` existed for cells and bytes; a string is the obvious
  third, and anything laying down text data had been writing its own. No count
  is stored and nothing is aligned, so `s" ..." s, nl,` lines run together into
  one blob that `text` draws in a single call. Written for Dark Star's
  instruction pages.

### Fixed

- **`deps` called a package's own sibling file MISSING.** `require` looks
  beside the requiring file before the current directory or `BASICFORTH_PATH`;
  `deps` only looked in the last two. So from any directory but the package's
  own, `deps dark-star/dark-star.fs` ended "will not load: 1 requirement
  missing" over `require art.fs`, and `require` then loaded it. `pkg-install`
  finishes with that report, which put a wrong verdict at the end of every
  multi-file install. `deps` now resolves each requirement from the file that
  states it, through as many files as the chain runs, and a same-named file in
  the working directory no longer stands in for the sibling. The miss text
  reads "not beside it, in . or on BASICFORTH_PATH".

- **`+to` on a local stored the increment instead of adding it.** `1 +to n`
  in a loop gave `1 1 1 1 1`, silently, where a `value` gave `1 2 3 4 5`. The
  fetch was compiled by looking the name up with `find`, and a local is not in
  the dictionary — the interpreter resolves it before `find` is ever asked. So
  nothing was fetched, nothing was added, and `to` stored the bare `n`. The
  fetch now goes through `evaluate`, which is the interpreter, so a local
  resolves — and shadows a `value` of the same name — exactly as it does when
  read. `+to` on a `value` and on a variable are unchanged, and the error paths
  are still `to`'s, verbatim. Found writing Dark Star's intro loop.

- **Three `help` assertions in the integration suite read the developer's
  environment.** They took their docs path from the surrounding shell: green
  after `. ./setup.sh`, and `(BASICFORTH_DOCS not set)` in a clean one. One of
  the three checked only that "no help for" was absent, which it also is when
  help cannot run at all, so it passed hardest when help was most broken. The
  suite sets the path itself now and passes in a bare shell. Found by running
  v0.17.0's suites on a machine with no `~/.basicforth`.

### Changed

- **The README opens with a Quick Install**: the commands from a bare Debian,
  Ubuntu or Raspberry Pi OS machine to a `basicforth` prompt, then the optional
  libraries.
- **`make help` says `uninstall` needs the `PREFIX` you installed with**, and
  the install guide says to build as yourself before `sudo make install`, since
  building under `sudo` leaves root-owned files in the checkout.


## v0.17.0 — 2026-08-23

**The package system is still being built.** What lands here is the groundwork
under it: somewhere for packages to live, a naming scheme that lets two of them
coexist, and resolution rules that let a package find its own files from any
working directory. All of that is usable today by hand — you can put a directory
in `~/.basicforth/lib/` and `require` it. The layer above, which would fetch and
manage packages for you, is still a design sketch
(`docs/Package_Registry.md`). The plumbing ships first because anything wrong in
it is far cheaper to fix before a package format is published.

### Added: `make install`

- There was no install target at all: BasicForth ran from its checkout, with
  `setup.sh` sourced to point it at its own files. Now:

      sudo make install                 # to /usr/local
      make install PREFIX=~/.local      # or somewhere needing no root

  `make uninstall` removes it, `DESTDIR` is honored for packagers.

- **An installed binary needs no environment at all.** It derives where its
  files are from the path of the running binary — `<prefix>/bin/basicforth`
  implies `<prefix>/share/basicforth/{forth,examples,docs}` — so `help`,
  `tutorial`, `include` and `require` all work under `env -i`.

- **Derived, not compiled in.** No prefix is baked at build time, which keeps
  two properties worth having: the installed tree is **relocatable** (move it,
  no rebuild, nothing to edit), and the binary the test suites exercise is
  byte-for-byte the one that gets installed rather than a differently-built
  object.

- **The environment still wins.** `BASICFORTH_PATH` and `BASICFORTH_DOCS`
  override the derived defaults, so a checkout with `setup.sh` sourced keeps
  using the checkout even with a copy installed system-wide — and every test
  suite is unaffected, since they set those variables themselves.

- `make install` prints the `PATH` line to add when the install's `bin`
  directory is not on `PATH` — the usual outcome of `PREFIX=~/.local`, and
  otherwise a correct install that reports `command not found`.

### Added: your own package directory

- Files in `~/.basicforth/` are now found from **any** working directory, with
  nothing to set up:

      ~/.basicforth/lib/<package>/    the package's files, `require pkg/file.fs`
      ~/.basicforth/docs/Packages/    a .md page here answers `help`
      ~/.basicforth/docs/Tutorials/   a lesson here is listed by `tutorials`

  This is where installed packages will live. Nothing creates the directory for
  you — `make install` deliberately does not, since it may run as root and this
  one is yours. `help packages` has the details.

- **Searched last, always.** The current directory first, then
  `BASICFORTH_PATH`, then your package directory. An installed file can never
  shadow a bundled library, help topic or lesson, and a copy in the directory
  you are working in still beats both. One rule for code and for docs.

- **Your pages get their own `help` section**, listed as `Packages`, so you can
  see which topics came from something you installed. Mirroring our own section
  names was tried first and printed `Language-Reference` twice — `help` iterates
  directories, not names.

- `BASICFORTH_PACKAGES` relocates the whole thing. Pointed at a directory that does
  not exist, the mechanism sits out entirely — which is how the test suites keep
  a developer's own installed packages out of a test run.

  It was called `BASICFORTH_HOME` for a day and a half, which collided with
  `setup.sh`'s variable of that name — the checkout root — so in any shell that
  had sourced `setup.sh` the feature silently looked in the wrong place and
  found nothing. Every suite sets these variables itself, so twelve green suite
  runs never saw it; five minutes of interactive use did.

### Changed: a package gets a directory under `lib/`

- `~/.basicforth/lib/<package>/` — a symlink to the package's own source
  directory — rather than a loose entry file. You load it as
  `require greeting/greeting.fs`, and the directory is the scope: two packages
  can each ship an `art.fs`, one package can carry as many files as it likes,
  and the name you type says where the code came from. The same job `pkg::page`
  does for documentation pages. A single loose `.fs` in `lib/` still works.

- **Link the directory, not the files inside it.** A package finds its siblings
  beside the path it was *reached by*, not beside whatever a symlink points at.
  Put a decoy `helper.fs` next to a symlinked entry file and the decoy is what
  loads — which is how you can tell this apart from the file merely being
  absent:

      lib/pkg -> src/                     require pkg/entry.fs   sibling found
      lib/pkg/entry.fs -> src/entry.fs    require pkg/entry.fs   sibling missed

  Resolution could in principle read through the link instead; it does not, and
  linking directories makes that moot. The trap: a one-file package survives the
  wrong form, having no siblings to miss, so the mistake ships looking fine.

### Added: a package can find its own files

- A package is rarely one file. It has libraries beside its entry point, and
  artwork or sounds beside those — and until now it could only find them from
  the directory you happened to be standing in. Installed anywhere else, it
  failed. Two changes fix that:

- **`require` and `include` look beside the file doing the requiring, first.**
  A package's own `require art.fs` finds *its* `art.fs`, from any working
  directory. Nothing in the package changes.

- **`my-dir ( -- c-addr u )`** — the directory of the file currently being
  loaded, for everything that is not Forth source. Artwork and sounds are
  opened by name and get no search path at all, so a package records where it
  lives while it loads:

      my-dir 2constant my-home
      : my-file ( c-addr u -- c-addr' u' )  my-home 2swap path-join ;

  Capturing it is not optional: once the file has finished loading there is no
  current file, so `my-dir` inside a word that runs *later* answers nothing.

- **`path-join ( dir-a dir-u name-a name-u -- path-a path-u )`** joins the two,
  and owns the length check. That check is one line and it is the line every
  package would forget — a home directory is however long the machine it was
  installed on makes it, and writing past the buffer corrupts the dictionary on
  somebody else's machine rather than yours.

### Fixed: a library could load your file instead of its own

- Name a file of your own `font.fs`, and a library requiring `font.fs` found
  yours — because the search began in the current directory. `core.fs` records
  this happening, with the library requiring *itself* until the data stack hit
  its guard page. Looking beside the loading file first means a library gets
  its own neighbors. Typing `require font.fs` at the prompt still finds yours,
  which is what you meant.

### Fixed: a file in your working directory could hide an installed package

- The search tries the current directory first, and used to give up entirely
  unless that attempt failed with exactly "not found". Anything else — a plain
  **file** sitting where a directory name was expected, or a directory you may
  not read — abandoned the rest of the search, so nothing on `BASICFORTH_PATH`
  or in your package directory was ever reached:

      require greeting/greeting.fs      ok
      touch greeting                    a file, not a directory
      require greeting/greeting.fs      cannot open greeting/greeting.fs

- **Old code, new exposure.** While libraries were loaded by flat name
  (`require sdl3.fs`), a file of that name in your working directory was a file
  you *meant* to load. A package is loaded as `require <package>/<file>.fs`, so
  the first component is now a **directory** name — and a `bin/mygame`
  launcher script beside a `mygame` package is exactly that collision. The
  script blocked its own package.

- Every place on the search is now tried, and one that cannot be opened is
  passed over. That is what the `BASICFORTH_PATH` segments already did; the
  current-directory attempt now behaves the same way. A file that genuinely is
  not anywhere still reports `cannot open <name>` — **once**. It used to be
  reported twice in the blocked case, once by the loader and once by its caller.

### Fixed: `deps` could not see the interpreter's own search path

- It asked the environment for `BASICFORTH_PATH` instead of asking the
  interpreter. On an installed binary, which *derives* its path rather than
  reading one, that meant `require sound.fs` loaded the file while
  `deps sound.fs` answered `cannot find` for the same name.

### Changed: the lessons directory is `Tutorials`

- The docs sections were `Language-Reference`, `Guides`, `Packages` and
  `Tutorial` — three plural and one singular, while the *word* that lists them
  has always been `tutorials`. The directory is now **`Tutorials`**, and the
  interface carries one spelling for one thing.

- **A clean break, no dual spelling.** A directory still named `Tutorial` stops
  being a lessons section: `tutorials` no longer lists what is in it, and its
  pages start appearing in bare `help` as an ordinary reference section called
  "Tutorial" — their step headings indexed as if they were word entries.
  `tutorial <Name>` does still find one, because a name that matches nothing in
  a lessons directory falls back to searching every docs directory. So the
  failure is quiet rather than loud, which is the reason to rename promptly:

      mv ~/.basicforth/docs/Tutorial ~/.basicforth/docs/Tutorials
      # and in any package repo of your own: docs/Tutorial -> docs/Tutorials

  Re-source `setup.sh` afterwards. A shell still holding the old
  `BASICFORTH_DOCS` points at a directory that no longer exists, so lessons
  vanish until it does — self-correcting, but alarming if you have forgotten
  this note.

- **Done now because the package format was about to freeze it.** A package
  ships `docs/Tutorials/` in its own repo, and `Package_Registry.md` marks the
  format as a v1.0 lock. Renaming after that would have broken every published
  package.

- **The name now lives in one place.** `core.fs` asked "is this the lessons
  directory?" in four places and spelled the answer out each time, plus a fifth
  literal for the path it appends to `BASICFORTH_DOCS`. There is now a single
  `(lessons-sub)`, with the basename test derived from it rather than agreeing
  with it by hand. Looking for those five turned up a sixth of the same kind —
  the `Guides` check that exempts single-word headings — now `(guides?)`.
  Outside Forth the name still appears in `setup.sh`, the `Makefile` install
  target and `tmpl_docs` in both `main.s`; those cannot share a constant across
  four languages, and the install test is what checks them against each other.

### Fixed: `tutorials` listed a name you could not type

- The listing printed each lesson's **title line**; `tutorial <name>` matches
  its **filename**. Nothing kept the two equal, and for every bundled lesson
  they agree by luck — `Snake.md` happens to be titled `# Snake — …`. An
  installed package is where they part:

      > tutorials
        Greeting — Your First Installed Package
      > tutorial Greeting
      no tutorial named Greeting (try TUTORIALS)

  The name that worked was `greeting::tutorial`, which the listing never
  showed. A listing's job is to tell you what to type.

- **The listing now prints the name, then the description** — what the title
  says after its em dash:

      Arrays              Your First Data Structure
      Snake               Build Your First Game
      greeting::tutorial  Your First Installed Package

  The name column is 20 wide. A longer name pushes its own description right
  rather than being truncated, because the name is the one part you have to
  type.

- **Titles outside the convention still read sensibly.** The description is
  what follows the em dash; failing that, the whole title *minus a leading copy
  of the name* — otherwise `# Nodash a plain title` rendered as
  `Nodash    Nodash a plain title`, printing the name twice. A plain `-` or `:`
  where the em dash should be is absorbed the same way. A title that is only
  the name, or no title line at all, lists the name alone.

  The name is dropped only when it is a **whole leading word**, followed by the
  end of the title or a separator. A title that merely begins with the same
  letters keeps them: `Sound.md` titled `# Soundtracks and How They Work` lists
  in full, rather than as `tracks and How They Work`.

- **This is why a package's files are named `<package>::<page>`.** The prefix
  is a scope: two packages can each ship a `sound` page, one package can ship
  several lessons, and the flat directory they share stays unambiguous. `::`
  rather than a hyphen because a hyphen is a legitimate part of a page name —
  `Machine-Code.md` is a bundled lesson — so only `::` makes the prefix
  distinguishable from a name that merely contains one.

### Added: `where <word>` — which file did this word come from?

- `see` already knows: it finds a word's source metadata on the way to printing
  the text. `where` asks the same question and stops at the answer, for when you
  want the filename rather than a screenful of source — typically to hand to
  `deps`:

      > require disasm.fs
      > where dis
      /usr/local/share/basicforth/forth/disasm.fs
      > deps /usr/local/share/basicforth/forth/disasm.fs

- **The answer is a full path, not a bare name.** `deps` accepts a path, so it
  is still exactly the argument the file words want — and since `make install`,
  a checkout and an installed tree can both hold a `disasm.fs`. Which copy is in
  force is the question `where` exists to settle, and only the path answers it.

- The same four cases `see` handles: a file gives its path, an assembly
  primitive says so, a word typed this session says so, an undefined name
  reports `not found`.

- **A word can come from a file BasicForth cannot name, and it says so.** Source
  ids come from a 64-entry table; once it is full, every later file is stamped
  with the same id a REPL-typed word carries, so the two become genuinely
  indistinguishable. Rather than report the wrong origin confidently, `where`
  reports that it cannot tell:

      > where f70
      where: f70 came from a file this run cannot name
      where: the source table is full (64 files)

  Named `where`, not `which`: `which` is the shell's word for executables on
  `$PATH`, and BasicForth already has a shell vocabulary.

- **`where-path ( c-addr u -- c-addr u true | false )` returns the path instead
  of printing it**, so you can build on it. Only a file-loaded word has a path;
  a primitive, a word typed this session, an undefined name and a word past the
  64-file table all answer `false` — none of them names a file you could open.

### Added: `word-deps` and `deps-path`

- **`word-deps <name>`** — what the file that defines a word requires. `deps`
  reached through the dictionary rather than through a filename, for when you
  are holding a word and not a file:

      > require disasm.fs
      > word-deps dis
      /usr/local/share/basicforth/forth/disasm.fs
        require shellutil.fs      loaded
        wants-cmd objdump         ok -- /usr/bin/objdump

- **`deps-path ( c-addr u -- )`** — `deps` over a path you already hold, with no
  name to parse and no search. `deps` itself now ends there.

- It is a third word rather than a smarter `deps`, because resolving a *name* to
  a file does not belong in the layer that handles filenames. `word-deps` is
  just `where-path` feeding `deps-path`, and `see word-deps` shows the join.

- **`deps-path` is public so that composing does not mean reaching for
  internals.** The first draft of this documented the composition using
  `(dp-run)` and `(dp-verdict)` — real words, but parenthesized, which by
  convention means internal and which the reference audit therefore skips. The
  result was an example whose every step answered `no help for`. A documented
  example is a promise that its parts can be looked up.
### Added: `help environment`

- One page listing every environment variable BasicForth reads, what each one
  does, and what happens when it is unset — including the two that are read by
  SDL rather than by us, and the one `setup.sh` exports that BasicForth never
  reads at all.

### Changed: the dictionary is 512 KB, was 256 KB

- Free space after `core.fs` goes from about 131 KB to about 384 KB.

- The reason was a tripwire rather than a shortage: `include core.fs` loads a
  second complete copy into the same dictionary, and `core.fs` had grown to
  half of it. That test finished with 54 bytes to spare, so **every byte added
  to `core.fs` cost two** — and the failure would have been a bare
  `dictionary full` naming neither the cause nor the file.

- It costs address space, not disk: the arena is `.bss`, and the binary is the
  same size as before.

- **ARM64 needed a code change for it**, which x86 did not. `ADR` reaches only
  +/- 1 MB, and putting 512 KB of dictionary in front of `dict_space_end` took
  it out of range — the linker refused with `relocation truncated to fit`. All
  six sites now use `ADRP` + `ADD :lo12:`, which reaches +/- 4 GB. x86 was
  unaffected because `lea sym(%rip)` carries a 32-bit displacement.

### Added: `2constant` and `2variable`

- The Forth 2012 double-cell pair, missing until now. `2variable` zero-inits
  both cells, like `variable` does.

### Fixed: an error inside `evaluate` is no longer swallowed

- `s" nosuchword" evaluate` printed ` ok` and carried on. No message, no
  failure — the interpreter's worst failure class, since the line kept running
  as though the evaluation had succeeded. It now reports and aborts the line,
  and a `catch` around it sees the error instead of being told all is well.

- **The bug was wider than the report.** It was filed against `[ ]` inside a
  definition, but brackets had nothing to do with it. All four of these were
  silent, and all four now report:

      s" nosuchword" evaluate                     \ at a bare prompt
      s" nosuchword" evaluate 7 .                 \ ...and `7` used to print
      : q s" nosuchword" evaluate 42 . ;  q       \ ...and `42`
      : z 1 [ s" nosuchword" evaluate ] 2 + . ;   \ the form as filed

  The compiled case is why the fix is a `throw` rather than a better return
  value: nothing survives to be inspected after the body moves on.

- **Nothing upstream was broken.** `EVALUATE` and `INCLUDED` both computed the
  right status all along — `INCLUDED` even printed `file:line: ? token` and
  returned 1. The status was dropped at a single site, the one place in the
  interpreter that could have read it. So the repair is a channel, not a
  correction.

- **`include` propagates too**: a file whose dependency fails to load now stops
  rather than compiling on against words that were never defined, turning one
  reported error into a cascade of unreported ones. `(included?)` still hands
  back a status as a value, and a failing startup script still exits non-zero
  or drops to a fixable REPL by exactly the rule it always used.

- **A failed load stays retryable.** Fix the typo and load it again — `include`
  reports afresh, and `require` no longer treats a file that failed halfway as
  loaded. Both were briefly broken while this change was being written: the
  file stayed on the loading stack and every later attempt answered *"is
  already loading — skipped"*, which would have made the edit-fix-reload cycle
  fail silently.

- An uncaught interpreter error is `-260`, which joins `-1` and `-2` as a code
  that prints nothing further because the thrower already spoke.

- Every abort route in the engine is now written down, with the design
  reasoning and the three rejected alternatives: `docs/Abort_Routes.md`.

### Fixed: a script that failed one way exited, another way dropped to the REPL

- `repl_loop` exited non-zero for any script failure that reached it, while the
  command-line loader dropped you to a fixable REPL when the session was
  interactive. Whether a broken module was fixable therefore depended on which
  route its failure took. They now use the same rule.
### Fixed: a missing docs directory made `help` repeat a section

- A directory on `BASICFORTH_DOCS` that could not be opened left the *previous*
  directory's topics collected, so `help` printed that whole section a second
  time. It looked like a duplicate listing rather than a missing one.


## v0.16.0 — 2026-08-16

Three headline changes: **local variables** (`{: a b c :}`), a compiler change
that makes **a number an immediate** instead of a call, and **`deps`**, which
answers what a file needs before you load it.

It is also the first release exercised on real ARM64 hardware rather than under
emulation, and that is where the `SIGILL` fix below came from — a bug that every
QEMU suite had passed, because QEMU does not model an incoherent instruction
cache.

### Added: local variables — `{: a b c :}`

- Forth 2012 section 13. Names the top n stack items for the rest of the
  definition, so a word with three or four arguments stops being an exercise in
  `rot swap over`:

      : clamp ( n lo hi -- n )  {: n lo hi :}
          n lo < if lo exit then
          n hi > if hi exit then
          n ;

- **A local reference is open-coded** — three loads and a store on x86-64, six
  instructions on ARM64, and no call on either. That was the condition the whole
  feature rested on: a reference costing a `create`/`does>`-class call would
  have made locals *slower* than the juggling they replace, and no correctness
  test would have noticed. Measured on a Raspberry Pi 400: 0.62 ns a reference,
  against 2.24 ns for the `dup` it replaces.
- **The frame is open-coded too**, and that took a second pass to get right.
  Building and releasing it are once-per-call, so a call there looked free —
  but the cell count reached the runtime as a `LITERAL`, twice per invocation
  plus one per `|` local, and a literal was the most expensive thing the engine
  did. The frame cost 27.8 ns on ARM64 and was *flat* in the number of locals,
  which is the tell: frame cost that ignores frame size is not frame work. Now
  **0.4 ns**. On x86-64 a three-argument word written with locals went from
  15.2 ns to 6.4 ns, beating the juggled spelling's 8.6. On ARM64 the same word
  is 26 ns against 19.6 juggled — still behind, because locating the locals
  pointer takes four instructions there and one on x86-64. `docs/Locals.md`
  records the measurements and the experiment that did not close it.
- **A definition that declares no locals is byte-for-byte unchanged.**
  `: sq dup * ;` is still 11 bytes on x86-64.
- Locals live on **their own per-thread stack**, fenced by its own guard pages,
  with `lp`/`lp0` in the existing TLS block — so they do not interact with
  `>r`/`r>` or with `do`/`loop` control parameters, and a worker cannot disturb
  another thread's frames. `see` prints them verbatim; `help {:` documents them.
- A separate stack is not unwound by anything that unwinds the return stack, so
  **every reset path releases it by hand**: caught and uncaught `throw`, `QUIT`,
  an aborted definition, both guard-page faults, `dict_full`, and worker exit.
  A missed one leaks silently — nothing fails until the locals stack overflows
  much later, in unrelated code — so each has an assertion that `lp` came back,
  which is a different question from "does it work". Overflowing it reports
  `locals stack overflow`, distinct from the data stack's message, so a report
  points at the right stack.
- The one unconditional cost anywhere else is a cell in the `catch` frame,
  which `throw` needs because it unwinds past an arbitrary number of frames at
  once. Frame setup happens only where locals are declared, and teardown is a
  fixed add, because the frame size is known at compile time.
- The frame primitives underneath — `(lframe)`, `(lunframe)`, `(local@)`,
  `(local!)`, `(lp@)`, `(lp0@)`, `(lstack-size)` — shipped and were tested
  before any syntax existed, so the part that actually goes wrong could be
  exercised on its own.
- **Locals shadow, including verbs.** `{: i :}` beats the `DO` loop index inside
  that definition. That is what the standard requires and what every language
  does for variables, but Forth lets you shadow *verbs*, so it bites harder —
  `i` and `j` are the names to watch, since they are the natural names for a
  counter *and* the loop indices. The compiler says so when it happens
  (`note: local i shadows an existing word`), interactively only, so a
  `require`d library never nags about its own locals.
- **`{:` may appear once per definition, where the compile-time stack is
  empty** — in practice, not inside an unclosed `if`, `begin`, `do` or `case`. A
  closed one before it is fine. The frame is built where `{:` appears but
  released once when the definition returns, so anything that makes the build
  conditional, or repeats it, unbalances the pair: each of those cases leaked
  8 bytes of the locals stack per call, silently, until it walked into its guard
  page.
- **`does>` cannot refer to them**, and says so at compile time. Its body runs
  when the *created* word is executed, long after the defining word's frame was
  released — which did not crash, it returned a wrong number from a dead slot.
- **The full Forth 2012 declaration**: `{: <arg>… [| <val>…] [-- comment] :}`.
  Names after `|` take nothing from the stack and start at zero — a counter or
  accumulator that belongs to the word rather than its caller — and everything
  after `--` is ignored, so a declaration can carry its own stack comment.
  Without `|` an accumulator had to be faked by pushing a `0` before `{:`,
  which reads like idiom but is a workaround, and quietly makes the word take
  an argument it does not want.
- **`to` writes a local**, following the same resolution order as reading one,
  so it can never write through a shadow to a global `value` of the same name.
  The write is open-coded like the read — `to x` in a loop is as hot as reading
  `x`. `is` is the exception: it targets deferred words, and a local is not one,
  so `is` on a local name is a compile error rather than a silent write to
  whatever it was shadowing.
- **The compiler says when a local shadows an existing word** —
  `note: local i shadows an existing word`. A note, not an error: shadowing is
  what locals are for. Prompt only, like the `redefined` warning, so a library
  declaring a local named `i` does not nag on every load.

### Added: `tutorial Locals` — stop juggling the stack

- Sixteen steps, from a three-argument word written by juggling to a
  six-argument circle-collision test. Covers `{: a b c :}`, `|` locals, `to`,
  and using `--` inside the declaration so the stack comment stops being a
  comment.
- **It measures rather than asserts.** One step defines the same function both
  ways and times them, and the next explains why the answer differs by
  architecture — locals win on x86-64 and lose on ARM64, because a reference is
  four instructions there against six — so neither result reads as a fault. Nothing is promised about the numbers themselves, and the
  step warns that a timing taken under emulation describes the translator and
  the host CPU — emulation does not preserve what instructions cost relative to
  one another, so the result belongs to neither machine.
- Teaches the two traps directly: a local shadowing `i` inside a `DO` loop, and
  `{:` refused where a control structure is still open. Both are shown
  happening rather than described.

### Changed: the docs catch up with locals and `deps`

- **`tutorial Modules` gains two steps**: `require`, and the dep block that
  `deps` reads. Nine lessons opened with `require sdl3.fs` as a magic
  prerequisite line and none of them explained it; the lesson about keeping
  your work as a program is where a program's dependencies belong. It uses
  `fontcore.fs`, which is pure Forth, so the steps work with no library
  installed — and shows that a `require` typed at the prompt is captured like a
  definition, so `save` writes it into the file.
- **README's "What's next" listed two shipped features as future work** — the
  locals word set, and speech at the prompt without writing a file first, which
  is `say`. The README's own feature list documented `SAY` thirty lines above.
- **README gains locals and dependency-declaration entries** in the feature
  list, where two of this release's three headline changes were missing.
- **The Manual gains a `## Locals` section** and its `## Stack` section stops
  saying that stack words "will be documented here as they become available".

### Changed: a number compiles to an immediate, not a call

`5` inside a definition used to compile a call to `lit` followed by eight bytes
of payload; `lit` reached that operand through its own return address and
returned past it, so **every literal mispredicted the return-stack predictor**.
It was the most expensive step in the engine — 10.6 ns on a Raspberry Pi 400,
against 1.94 ns for an ordinary call.

The value is now built straight into an instruction. No call, no inline data.

- **An ordinary loop containing one constant is 2.6x faster on ARM64** (0.172 s
  → 0.065 s over ten million iterations), 1.6x on x86-64. A loop with a
  constant in it is now *faster* than the same loop with a `dup`, where before
  it was two and a half times slower.
- `begin 1+ dup <n> = until` over 10^9 iterations: **3.66 s → 2.90 s**, so the
  gap between choosing `do`/`loop` and choosing `begin`/`until` narrows from 9x
  to 7x. `docs/Performance.md` is re-measured.
- Usually *smaller*, not just faster, since the old form always carried an
  8-byte payload. x86-64: **13 bytes before, 11 now** for a value fitting a
  signed 32-bit immediate, 17 for one that does not. ARM64: **12 before, 8 now**
  for a small value — one `MOVZ` plus the push — rising to 20 for an arbitrary
  64-bit constant. A small negative also takes the 8-byte form, via `MOVN`,
  because `-1` is `true` and deserved better than a four-move sequence.
- **The call form is deliberately kept where the inline cell is *storage*** —
  `>body` reads it, `TO` writes it, `IS` patches a deferred word's xt, a
  `CREATE` body holds its data-field address there. `[']` and `POSTPONE` keep it
  too, so `dis` can still name what it points at (`\ xt: dup`). Only values that
  are purely pushed became immediates.
- `dis` follows: a plain number now reads as the instruction it is, while a
  `constant`, `value`, `create` body or deferred word still has its data split
  out and labeled. The `tutorial machine-code` step that taught this uses a
  constant for the demonstration now, because a plain number no longer hides
  anything.

### Added: a file can say what it needs from the machine

- `needs-cmd <name>` and `needs-lib <soname>` go at the top of a file with its
  `require` lines. If the command is not on `PATH`, or the library will not
  `dlopen`, the load stops **there** — before any of the file's definitions
  exist, so a package never half-loads. It is a `-2 throw`, like `abort"`, so
  `catch` sees it.
- Everything after the name is a hint for whoever has to fix it, which is the
  point: `objdump` does not say "binutils", and `libSDL3.so.0` does not say
  "on Debian you build it from source". The hint stops at a `\`, so an ordinary
  trailing comment still works.

      needs-cmd objdump         install binutils
      needs-lib libSDL3.so.0    see help install

      disasm.fs: needs the command objdump -- install binutils

- What counts as a command is what a shell would accept: a **regular file this
  user can execute**. Both halves matter and each has its own test — `X_OK`
  alone accepts a *directory* (on a directory it means "searchable", so `/bin`
  passes), and the mode bits alone ignore ownership, ACLs and mount flags. The
  new `(exec?)` primitive asks `faccessat` and `newfstatat` and requires both.
- The `PATH` walk follows the shell's rules, including the two that catch
  people out: an **empty element means the current directory** (and `PATH` has
  one more element than it has colons, so `:x`, `x:`, `x::y` and `""` all
  contain one), while an **unset** `PATH` falls back to `/bin:/usr/bin` and
  does not search the current directory. Both were measured against `/bin/sh`
  rather than read off the spec, because the shell is what ends up running the
  command — a walk that stopped when the characters ran out would report a
  command missing that `(cmd-run)` would then happily run.
- `needs-lib` probes by actually opening the library, so it answers the
  question that matters — will this load, here, now — rather than guessing from
  a filename. The handle is kept and handed to the next `dlopen` of the same
  name, so declaring a library costs nothing over binding it, and the library
  that was checked is the one that gets bound.
- `dlopen` now names the library it could not load. "cannot load library" in a
  session that has required three of them says nothing.

### Changed: sdl3.fs and sound.fs declare the library they need

- Both now open with a dep block, so a machine without SDL3 is told which file
  wanted the library and what to do about it, instead of being told only that
  something could not be loaded:

      require sdl3.fs
      sdl3.fs: needs the library libSDL3.so.0 -- see help install

  The pointer earns its place here: SDL3 is not packaged on Debian or Ubuntu
  yet, so "install libsdl3" is not advice anyone can act on, and `help install`
  has the cmake recipe.
- The failure point is unchanged — `dlopen` already aborted the load — and the
  probe hands its handle to the bind that follows, so declaring the
  requirement costs no second `dlopen`.
- **Deliberately not adopted** by `speech.fs`, `voice.fs` and `disasm.fs`.
  Those three do not abort today: they return an `ior`, or probe at first use
  and retry, so a game runs without flite and installing binutils mid-session
  works. `needs-lib` stops the load, which would turn `require speech.fs` into
  a hard failure on any machine without flite and break a published stack
  effect. `disasm.fs` now *words* its message like `needs-cmd` — same
  sentence, same shape — while still firing at first use, not at load. (The
  soft forms below give those three a dep block after all, without the abort.)
- `docs/Guides/` is a third help section, and `Install.md` moved into it. The
  hint says `see help install`, and that has to be true at the prompt where
  the error appears — but `docs/` itself is design and implementation notes,
  which `help` should never offer, so the page had nowhere reachable to live.
  `setup.sh` exports the new section; `help install` answers; `help` lists
  Guides beside Language-Reference and Tutorial. Guides is for user-facing
  pages that are neither word references nor lessons, and installing is only
  the first.
- A dep block that promises `help <x>` is now **checked**: the suite extracts
  every such hint from `src/forth/*.fs` and asks the help system, against the
  docs path *read from* `setup.sh` rather than a copy of it — a copy would keep
  passing after `setup.sh` changed, which is the same bug one level up.
  `help install` had been a broken promise from the moment it was written, and
  prose asserting a capability is not checked by anything unless you check it.
- Guides headings are checked too: each must be one token, and one that no
  reference page already answers. `help` does not *lose* a collision, it
  appends — a `## allot` in a guide would leave `help allot` printing Memory's
  entry with a slab of the install guide after it.
- The degraded path is now tested where it is actually used. It ran only under
  QEMU before, where the SDL tests are skipped wholesale, so "library missing"
  was never asserted anywhere. The suite now hides libSDL3 with `bwrap` on a
  machine that has it, and checks the message, the surviving session, and the
  absent words.

### Added: `wants-cmd` / `wants-lib` — requirements a file can live without

- Same syntax as `needs-cmd`/`needs-lib`, opposite behavior: no probe, no
  message, and the load never stops. A soft requirement is a **declaration,
  not a check** — it exists to be read by `deps`.

      wants-cmd piper           the default engine; voice-cmd! takes another
      wants-lib libflite.so.1   install flite

- `disasm.fs`, `speech.fs` and `voice.fs` now carry a dep block for the first
  time. Each deliberately keeps working without its dependency — `disasm.fs`
  re-probes for objdump on every `dis`, so installing binutils mid-session
  works without a reload; `voice.fs` treats piper as a default that
  `voice-cmd!` replaces; `speech.fs` answers `speech-open ( -- ior )`. Using
  `needs-*` in any of them would have broken a contract the file publishes on
  purpose, which is why they had no dep block at all until now — and why
  `deps speech` used to be able to say nothing about the one optional
  dependency worth checking.
- The silence is deliberate. A warning on every load would nag every user who
  is running perfectly well without the thing.

### Added: `deps <file>` — what a file needs, without loading it

- `deps sdl3` reads a file's leading dep block and reports each requirement
  against this machine, without running a line of the file:

      deps sdl3
      sdl3.fs
        require ffi.fs            loaded
        require graphics.fs       found
        needs-lib libSDL3.so.0    MISSING -- see help install
      sdl3.fs will not load: 1 requirement missing.

  `.fs` is added if you leave it off, and the file is looked for in the current
  directory first and then on `BASICFORTH_PATH` — the same order `require`
  uses, so `deps` answers for the file the load would actually pick.
- **One parser, not two.** `deps` re-runs the block with a mode flag set, and
  each word takes a reporting branch through the same parse and the same probe
  it uses at load time. A second implementation of the syntax would have been
  free to drift from the first, and would eventually have said a file loads
  when it does not.
- **It follows `require`,** because the flat answer can lie: `require sound.fs
  found` is no comfort on a machine where sound.fs itself cannot load for want
  of SDL3. Nested files print **only if something in them is missing**, so a
  healthy machine sees one short list and a broken one sees exactly the section
  that explains itself. A file already loaded is not followed — it is in
  memory, so its requirements were met when it got there.
- A `require` reads `loaded`, `found` or `MISSING`; the verdict has three forms
  too — all met, will-load-but-degraded, and will-not-load.
- **The traversal is bounded at 64 files, and says so when it runs out** rather
  than reporting on the part it managed to read. A real game already follows
  11 files, so the bound is reachable, and a quiet truncation would have
  produced the one thing this word exists to prevent — a confident "all
  requirements met" from a check that stopped looking.

### Fixed: ARM64 could not run at all on a Cortex-A72

- `platform_flush_icache` stepped from the caller's start address by the cache
  line size. `DC CVAU` and `IC IVAU` act on the whole line containing an
  address, so from an unaligned start the loop walked past the **final** line
  whenever the range's last byte fell beyond the last address visited — leaving
  it neither cleaned to the point of unification nor invalidated. Both loops
  now align the start down, each against its own cache's line size.
- Callers pass a code start that is only 4-byte aligned, so this was the common
  case, and the line it missed was the tail of a word about to be called. On a
  Raspberry Pi 400 `basicforth` died with `SIGILL` while loading `core.fs`,
  before printing anything: `dict_space` is BSS, and the all-zero word is a
  permanently undefined encoding on AArch64.
- **Nothing could have caught this in emulation.** qemu does not model an
  incoherent instruction cache, x86-64 keeps its caches coherent in hardware
  and needs no maintenance at all, and the C unit tests write one small
  function into a cold region and call it once — the pattern that happens to be
  safe. It is microarchitecture dependent, which is why an earlier ARM board
  ran the interpreter fine.
- All four suites now pass on the hardware: 123 unit, 1022 integration, 36 pty,
  23 lessons (8 skipped for libSDL3).

### Added: `ch-claim` / `ch-release` — keeping a channel

- `next-ch` treats a channel as busy only while audio is **queued** on it, so a
  channel held for later came straight back into rotation the moment it fell
  silent. "Keep a channel" was therefore not something a caller could do, and
  nothing said so: measured, a held channel was handed back out **3 times in
  200 calls**, which is how speech ended up sharing a queue with sound effects.
- `ch-claim ( ch -- ch flag )` takes a channel out of the rotation until
  `ch-release ( ch -- )` puts it back. `next-ch` skips claimed channels in both
  passes — the round-robin scan and the steal-the-oldest fallback — and answers
  `-1` when there is nothing to give, which `ch-claim` refuses and every
  channel word ignores. The channel comes back on the stack so the usual
  phrasing reads straight: `next-ch ch-claim if to music-ch else drop ... then`.
- **The only check `ch-claim` makes is whether somebody already holds it.** A
  claim is a note in a table, not a capability: anyone can release anyone's
  channel, the same way anyone can `ch-stop` anyone's sound. An earlier version
  of this grew claim tokens and an ownership predicate to make that impossible;
  it was deleted. Forth hands you the machine, and a program wanting guarantees
  can build them on top.
- **A claim outlives a device cycle.** `snd-open` no longer clears the claim
  table, because a claim belongs to whoever took it rather than to the device.
  That single decision removes a whole family of defects rather than guarding
  against them: with claims cleared, a subsystem holding a channel silently
  lost it on `snd-close`/`snd-open` and went on playing onto a channel
  `next-ch` had since given to someone else — and detecting *that* is what
  drove the tokens, which in turn needed identity a channel number could not
  carry. Nothing invalidates the number behind the holder's back now, so there
  is nothing to detect. Each owner releases its own: `snd-close` drops `tone`'s,
  `speech-close` drops speech's.

### Changed: `tone` claims a channel instead of owning channel 0

- `snd-open` can now fail because there is no channel left for `tone` — only
  reachable if something claimed every channel while the device was shut, since
  `snd-close` frees `tone`'s own. It reports **its own ior and its own reason**
  rather than going through the SDL failure path, which would have handed back
  SDL's last error: reproduced before fixing as ior 1 with an *empty*
  `snd-why`, and ior 1 is what a failed `SDL_Init` returns, so the caller was
  told the wrong thing twice over.

- `tone-ch` was `0 constant` and `next-ch` was written never to return it.
  Now `snd-open` **claims** a channel for `tone` like any other subsystem, and
  `snd-close` releases it; `tone-ch` is a `value`, `-1` while closed.
- Same guarantee, no special case: `next-ch` skips it because it is claimed,
  not because of its number. A run of tones still cannot be interrupted by a
  sound effect, and `next-ch`'s exhaustion path no longer has to decide whether
  handing back the tone channel is acceptable — it never was.
- `tutorial Sound` taught that `tone-ch` is a **constant** and demonstrated
  that `to tone-ch` fails. The practice is unchanged and the *reason* is
  rewritten: what makes the channel `tone`'s is the claim, not the number.

### Changed: `snd-channels` is a constant, 64

- It was a settable `value`, clamped at open. **Nothing outside its own tests
  ever changed it** — no example, no lesson, no library — and the stated
  justification (letting the suite force channel reuse cheaply) was stale: the
  stealing test fills all 64 and pays the 228 ms. Measured, 64 vs 4 channels is
  228 ms vs 11 ms for that one fill.
- Removing it deletes the clamp in `snd-open`, the ordering hazard where the
  close had to come *before* the change, `snd-close`'s walk-to-the-ceiling
  subtlety, the two tests that only tested the feature — one of them the
  regression test for a dangling-handle bug that can no longer happen — and a
  claim-leak corner where a claim could outlive the channel it named.
- `snd-max-channels` went with it; the two names now meant the same number.
  One line to make it settable again if a target ever needs fewer.

### Added: `speech.fs` — `say`, speaking text with no file anywhere

- `say ( c-addr u -- )` synthesizes through flite into memory and queues the
  samples on a channel. Nothing is rendered, nothing is loaded, nothing touches
  disk — the complement to `voice.fs`, which records a phrase properly and is
  what a game should use.
- **`say` blocks while it synthesizes, and that is the whole reason both exist.**
  Measured with `cmu_us_slt`: 7 ms for "Go!", 16 ms for a two-word phrase,
  38 ms for a full sentence. A frame at 60 Hz is 16.7 ms. Instant at a prompt,
  frame-dropping in a loop. The docs say that with the numbers rather than as a
  vague caution.
- Speech takes **its own channel** at open time and keeps it. A channel is a
  sequential queue, so one decision buys two properties: successive `say`s wait
  for each other instead of talking over themselves, and a phrase never queues
  up behind a sound effect.
- Binding is lazy, so `require speech.fs` never touches flite and a machine
  without it gets an `ior` from `speech-open` rather than an abort mid-load —
  the shape `snd-open` already uses for a machine without audio.
- The voice is a library/symbol pair (`speech-voice!`) rather than a short name.
  Deriving `register_cmu_us_slt` from `slt` would have broken for the `indic`
  and `grapheme` voices, which are exactly the ones someone goes looking for.
  The soname matters too: a runtime install has `libflite.so.1` and no
  `libflite.so`, because the bare name ships in the `-dev` package.
- `say` refuses a phrase over `say-max` (240) with a reason. The FFI's
  NUL-terminating buffer is 256 bytes and aborts past it; checking first means
  the complaint names the phrase rather than a buffer the caller never
  mentioned.
- `speech-ready?` asks two things: is the voice bound, and is speech's channel
  live. Nothing more is needed, because a claim outlives a device cycle — the
  channel speech took is still speech's when the device comes back. Getting
  there took several passes, all chasing the same question the wrong way: the
  channel number (reissued after a cycle), then the channel's stream pointer
  (an address is not an identity — over 40 cycles one came back 8 times), then
  a claim token. Making claims survive the cycle deleted the question instead
  of answering it.
- `speech-open` checks for a device **before** checking idempotence. The other
  order reported success after `snd-close`, with no device to speak through.
- Found while testing: `say` leaked a cell. `dup >r` put the `cst_wave` on both
  stacks and only the return-stack copy was consumed, so every call grew the
  stack by one. Caught because a timing harness printed a nonsense number, then
  pinned by running `say` with junk underneath and checking `depth` — the test
  that now guards it.
- The missing-libflite path cannot be reached on a machine that has flite, so
  its test masks the library with `bwrap`. Without that, both the `ior` branch
  and the promise that `require` never aborts would have shipped unexercised.
- The audio-word reference audit now `require`s `speech.fs` as well as `wav.fs`
  — a library it does not require is invisible to it, the same gap that let
  `snd-dev` and `snd-stream` ship undocumented. It caught `speech-ready?`
  immediately.

### Changed: `random` is splitmix64, and has no bad seed

- xorshift64 had a **fixed point at 0** — the state stayed there and every draw
  was 0 forever — so `0 seed !`, the obvious thing to type after reading that a
  known seed makes runs repeatable, quietly killed the generator. That needed a
  special case inside `random` and a paragraph explaining it in `help random`.
  splitmix64 has no bad state, so the guard, the paragraph and the `1 or` idiom
  in the seeding examples are all gone.
- The deeper reason: xorshift64 is **F2-linear**, so the 64 bits of one output
  are linear combinations of each other. Invisible while you take a couple of
  bits per draw, and wrong the moment you slice one draw into several numbers —
  `examples/dice.fs` packs 32 two-bit rolls into one value and got a tail ~50%
  too heavy, while matching bit-for-bit on a naive counter, on the mean and on
  the standard deviation. A generator you can slice is worth more here than one
  saved instruction.
- Speed is a wash: 20M draws, alternating, xorshift 1086/1061 ms against
  splitmix 1221/1027 ms. In an STC threaded interpreter the two multiplies
  disappear into dispatch cost.
- Sequences change for a given seed. Nothing depended on a literal value —
  every test and example asserted a property (repeats, differs, non-zero) — so
  no documented output moved.
- Two new tests. One pins the algorithm to the **published reference vectors**
  (seed 0 gives `E220A8397B1DCDAF`, `6E789E6AA1B965F4`), since a
  merely-self-consistent generator passes every property test. The other checks
  the generator is **not xor-additive**: F2-linearity means
  `f(a) xor f(b) = f(a xor b)` exactly, which xorshift64 satisfies and
  splitmix64 does not. A marginal-uniformity test was written first and thrown
  away — both generators pass it, because the fields are individually uniform
  and only jointly dependent.

### Fixed: `seed` is per-thread, so `random` works from a worker

- `random` and `rnd` read one global `seed` cell, mixed it, and wrote it back
  — with no atomicity and no per-thread state. Two workers therefore drew from
  a **single interleaved stream** and lost each other's updates: measured,
  1707 of one worker's 2000 values also appeared in the other's, and a
  duplicate appeared *inside* a single worker's own draws, which xorshift64
  cannot produce in 2000 tries. It was also slow — 4 threads ran **4× slower**
  than 1, purely from two cores writing one cache line, no lock involved.
- The cell moves into thread-local storage on both architectures, exposed by
  an ASM word `seed ( -- a-addr )` in the same shape as `base`. Nothing about
  the API changes: `42 seed !`, `0 seed !` and `seed @` behave exactly as
  before, per thread. Overlap between two workers is now **0 of 2000**.
- **Each worker is seeded in the thread trampoline**, not by the `.tdata`
  image. That image is a constant, so seeding from it would start every worker
  at the same number and replay the same sequence — independent streams that
  are identical, which is harder to notice than the shared cell it replaces,
  since from inside one thread it looks perfect. Entropy failure falls back to
  the context-block address scrambled by the golden-ratio constant, which is
  per-thread for the same reason: a constant fallback would rebuild the bug.
- The seeding happens **before** the trampoline switches to the worker's
  stacks — the last point where the C stack, and therefore its ABI-guaranteed
  alignment, is still in hand. Seeding afterwards would have called on the
  worker's *return* stack, whose alignment derives from `ctx.rtop`, an
  allocation address this code does not control; on ARM64 a misaligned `SP`
  faults outright. x86-64 additionally pads by 8 so `RSP` is 16-byte aligned
  at the `call`, as SysV requires. Measured at the call site: 8 without the
  pad, 0 with it.
- A worker still cannot be made repeatable from outside, since no thread can
  reach another's cell — `help random` shows the pattern for a worker that
  seeds itself from a number the parent leaves for it.
- The test for this was written wrong first, in a way worth recording: "the
  worker's value differs from the REPL's" **passes with the fix removed**,
  because a shared seed also hands the worker a different (merely next) value.
  Both shipped tests were checked against a deliberately broken build.
- `examples/dice.fs` is **28 lines shorter and 13% faster**, because the two
  changes above let it delete what it was carrying: its private splitmix64
  (`(mix)`, `(next)`), the state-address threaded through `battle`, `4roll`,
  and `escape`'s `allocate`/`free` pair, and a dozen lines of open/read/close
  on `/dev/urandom` that `entropy` now does in one word. `battle` is a loop
  over `random`. 200M battles at 1/4/16 workers: 71.8/18.5/6.44 s, against
  82.1/21.1/6.68 s — dropping the address-passing dropped real per-iteration
  stack shuffling.
- It also says where the problem comes from — Pokémon soft-lock picking, and
  the Python script that brute-forces it — and what the escape actually costs:
  P(177 or better in 231 rolls) is **1.2e-60**, one battle in 8.3e59, so at the
  3.5e7 battles/second this reaches on 8 cores a single hit is 7.5e44 years
  away, about 5e34 times the age of the universe.
- And what the speedup really is, measured rather than claimed: the video's
  Python script does 1,447 battles/s (a billion in ~8 days), one worker here
  does 2,824,021, and 16 workers do 35,335,689 — a billion in 28 s, 24,400x.
  Only **12.5x of that is threads** (good scaling for 8 cores with SMT); the
  other 1,950x is one worker against one Python process. Threading is the
  multiplier people reach for first and the smallest one here.
- Plus a table of what `Best` should be at each battle count, with the caveat
  that `Best` is a *maximum* and wanders: only the outer column, the 1-in-1000
  bound, means anything is wrong.
- Its value `SEED` is renamed `RUN-SEED`. The dictionary is case-insensitive,
  so it had been silently redefining the core `seed` for months; harmless
  until the file wanted to use the core word, then `seed !` wrote through an
  integer and segfaulted. Worth knowing generally: the redefinition warning is
  **interactive-only**, so a library loaded with `require` can shadow a core
  word with no sign at all.

### Fixed: a control-flow closer with nothing open blamed the data stack

- `: q then ;` reported `stack underflow`. So did `else`, `until`, `repeat`,
  `while`, `again`, `loop`, `+loop`, `endof` and `endcase` — the whole family.
  `cf_check_tag` read the top of the compile-time stack before checking
  anything, so with nothing open it walked off the top, hit the guard page, and
  the fault handler got there first. The definition rolled back correctly and no
  wrong code was ever emitted; the message simply named the wrong thing, and
  sent a beginner who typed `then` with no `if` off to look at their stack.
  It now bounds the read by `colon_dsp`, the way `ENDCASE` already did.
- `WHILE` needed its own fix: it inlined the tag compare instead of calling
  `cf_check_tag` (which only peeks — it never consumed), so it kept reporting a
  stack underflow after the shared fix landed.

### Fixed: an unbalanced definition reported nowhere, then let the load run on

- `: Say ... if ... ;` with the `then` left off printed a bare
  `unresolved control flow` — no file, no line, no name — and then **returned**,
  so the file went on loading against a word that never got defined. The only
  line number you ever saw came from the first *call* to the missing word.
  Found in a large program under development, where the typo was on line 167
  and the sole reported location was 213.
- It now reports like every other compile error, naming the definition read out
  of its own half-built header:
  `mygame.fs:167: unresolved control flow: say`. Being an error return, it
  also stops the load at that line instead of producing a second, unrelated
  looking failure further down. `;` was the last compile error that let a load
  continue.
- A `:noname` has no name to give — it builds a hidden header with an empty
  name — so it reports the token instead: `unresolved control flow: ;`.
- Names print as the dictionary stores them, which is lower case.

### Changed: control-flow errors name the word you typed

- `? mismatched-control-flow` is now `mismatched control flow: then`. The `?`
  prefix is BasicForth's *undefined word* marker, so the old report read as
  though `then` did not exist, and the token position was spent on a fixed
  string that said nothing the prefix had not. The outer interpreter already
  banks each word in `err_token` before `FIND`, so naming the actual closer
  cost nothing — and inside a file you get
  `game.fs:2: mismatched control flow: then`.
- One wrinkle worth knowing: the token is the last word the **outer
  interpreter** parsed. That is the closer for ordinary source, but the
  enclosing word when a closer is reached at run time through
  `' then execute` — a construction that is already undefined, since it
  bypasses the compile-only check.

### Fixed: an error inside `[ ... ]` left the definition open

`[` interprets *inside* an open definition, so `STATE` is 0 there while a
half-built word is still on the dictionary. Two error paths asked `STATE`
whether to abandon that definition, and so did not:

    : foo [ nosuchword
    ? nosuchword
    : bar 1 ;
    definition still open: bar        \ ...and it is foo that is open

The next `:` was refused for the rest of the session unless you knew to type
`] ;`, and the message named the word being defined rather than the one
actually open. The identical typo one word to the left — `: foo nosuchword` —
abandoned the definition cleanly, which is the behavior both now share. The
compile-only path (`: foo [ if`) was the same bug one step worse: it jumped
straight to the error return and never consulted `STATE` at all.

The abort is gated to the outermost `interpret_line`, because returning an
error ends the *line* only at the top level — a nested one (an `EVALUATE`, or a
load) returns into a caller that carries on with the rest of its own line.
Without that gate, `: foo [ s" nosuchword" evaluate ] ;` tore the enclosing
definition down mid-line while the line kept compiling into the hole. Two
routes needed it: the shared error exit, and `'` failing to find a name.

The same flaw on the *compiling* arm is older and still there — an error inside
a nested evaluation while `STATE` is set rolls back to the global anchor and
takes the enclosing definition with it. Unchanged by this work, pinned by a
test, and filed: the real repair is for `EVALUATE` to propagate the error so
the outer line aborts too.

Found by sweeping every `state` read on both architectures for the same
confusion, which had already produced four bugs — three of them silent session
wedges. Most reads turned out to be legitimate: an IMMEDIATE word choosing
compile-vs-interpret behavior is what `STATE` is *for*, and so is the locals
lookup, since a local does not exist at compile time and must not resolve
inside `[ ]`. The continuation prompt stays `STATE`-only on purpose — inside
`[` you really are interpreting, and the line editor's scroll margin tracks it
the same way.

### Changed: tunable sizes live in one shared file

- `src/config.inc` now holds every tunable size — `CELL`, `DATA_STACK_SIZE`,
  `LOCALS_STACK_SIZE` and `THREAD_RSTACK_SIZE` — included by `core.s` and
  `main.s` on both architectures. The Makefiles depend on it, so changing a
  value forces a rebuild: a stack assembled from a different number than its
  guard pages would be worse than no sharing at all.
- `threads.fs` states no size of its own. `thread-dstack`, `thread-rstack` and
  the worker locals stack read back through `(dstack-size)`, `(thread-rsize)`
  and `(lstack-size)`, so the Forth side cannot disagree with the assembler
  about how big a stack is or where to fence it.

### Changed: the data stack is 1024 cells, and one size for every thread

- Collecting the numbers in one file exposed that the REPL's data stack was
  **half a worker's** — 4096 bytes against 8192 — set in two files, in two
  languages, with nothing explaining why the thread you actually type at got
  the smaller one.
- Now a single `DATA_STACK_SIZE` of **8192 bytes (1024 cells)** serves both, so
  a REPL/worker difference cannot be expressed at all. Two constants that are
  supposed to stay equal is the arrangement that produced the drift. Raised
  rather than lowered: no working program breaks by being given more room.
- Same principle as `LOCALS_STACK_SIZE`, which was shared from the start —
  what a computation can hold, and how deep it can recurse, should not depend
  on which thread runs it. `THREAD_RSTACK_SIZE` stays alone, since the REPL's
  return stack is the process stack handed over by the kernel.

### Added: `docs/Install.md` — clone to a working prompt

- There was no single place saying what BasicForth needs. The build toolchain
  was documented twice (`README.md` and the Manual, free to drift), SDL3 had
  no install instructions at all beyond a parenthetical in `Graphics.md`,
  flite was undocumented, piper was documented only inside `Speech.md`, and
  neither `git clone` nor `. ./setup.sh` appeared anywhere as a step.
- The page leads with what none of that made visible: **nothing is required
  to build but `binutils`, `gcc` and `make`.** Every library is `dlopen`ed on
  demand, so a missing one cannot break the build, cannot stop the binary
  starting, and costs exactly its own feature. `ldd` on the binary lists libc
  and nothing else.
- **`gcc` is required to build, not just to run the unit tests** — the README
  and the Manual both said otherwise. It links the binary, which is what
  makes the FFI's `dlopen` work at all.
- A missing library does not degrade the way the "loaded on demand" story
  might suggest, and the page says so: `require sdl3.fs` reports
  `sdl3.fs: needs the library libSDL3.so.0 -- see help install` and the session
  continues, but loading stops there, so the words are absent and a later
  `snd-open` reports `? snd-open`.
- The SDL3-from-source recipe was verified end to end rather than written
  from memory — built into a scratch prefix, confirmed with `LD_DEBUG=libs`
  that BasicForth loaded that build, then opened a window and drew on it. Two
  traps documented: cmake's "Enabled backends" summary is the check that
  matters, since SDL builds happily with no video backend when the dev
  headers are missing and only fails later at `sdl-open`; and `sudo ldconfig`
  after installing to `/usr/local` is required, not optional.
- `README.md` and `docs/BasicForth_Manual.md` lose their duplicate
  §Prerequisites and point at the page. `Graphics.md` and `Speech.md` gain
  cross-references.

### Changed: `help libraries` leads with the one command that usually works

- **SDL3 is packaged now**, on Debian 13 (trixie) and Raspberry Pi OS 64-bit
  among others, so the optional half of the install is `sudo apt install
  libsdl3-dev libflite1` and nothing else. The page used to say "from source,
  see below" unconditionally and then spend fifty lines on cmake — a build
  most readers no longer need, presented as the only route.
- The from-source recipe is intact, moved to its own topic: `help
  sdl3-source`. Nothing was cut, only reordered so the common case is not
  behind the rare one. flite and the speech engines moved out the same way, to
  `help flite` and `help engines`. **A `###` subsection does not end a `help`
  topic** — the page is read to the next `##` — so a detail section only stops
  padding the overview once it becomes a topic in its own right. `help
  libraries` is 37 source lines where it was 96.
- **`help install` now answers with the commands, not with a table of
  contents.** The complete install — build tools, clone, `make`, `setup.sh`,
  and the one `apt` line that buys graphics, sound, gamepads and `say` — is in
  the first screen, before the topic list. `help quickstart` carries the same
  commands with a line on what each is for.
- **`help engines` carries the piper install itself.** It used to point at
  `docs/Speech.md`, which is design documentation and deliberately off
  `BASICFORTH_DOCS` — so from the prompt, where the reader is, the pointer went
  nowhere. Same broken promise `help install` was created to fix. Speech.md
  keeps the reasoning; the guide keeps the commands and the one trap that
  silently costs you the engine (`pipx ensurepath` needs a fresh shell).
- **The version gap is documented as checked rather than hoped.** Debian ships
  SDL 3.2.10 where BasicForth is developed against 3.4.12: every SDL function
  the Forth side binds is present in 3.2.10, and all 51 constants and struct
  offsets are identical between the two. `tools/sdl3off.c` is what settles
  this, and `help sdl3-source` now says so, since the question recurs with
  every distribution.

### Changed: the default piper voice is `en_US-libritts-high`

- **The old default was the wrong thing to point people at.** It is trained on
  the Blizzard Challenge 2013 Lessac data, whose license restricts use to
  "Research Purposes" and excludes "any commercial purpose" — while the
  workflow these pages recommend is to render a vocabulary once and *ship the
  WAVs*. Whatever one concludes about generated audio specifically, a default
  should not put that question in front of every user.
- `en_US-libritts-high` is **trained from scratch** on LibriTTS
  (openslr.org/60), which is **CC BY 4.0**. Switched everywhere the old voice
  was named — `setup.sh`, `voice.fs`'s built-in template, three suite
  assertions and four documentation pages.
- **A permissive dataset license is not enough on its own, which is the trap
  worth writing down.** Most piper voices are *fine-tuned from* the Lessac
  model, so the restriction travels into voices whose own dataset is
  perfectly free: `en_US-libritts_r-medium` advertises CC BY 4.0 and is
  "fine-tuned from English lessac medium". The first replacement chosen here
  was that voice, for exactly that reason. A voice is clear only if its
  dataset license *and* its training lineage are both clear, and the docs now
  say so.
- **The docs record where the terms are, and stop reasoning about how they
  combine.** Three things carry their own — the engine (`piper-tts`,
  GPL-3.0-or-later by its package metadata), the voice model, and its training
  data — and what that means for generated audio is a question for the reader,
  not for an install guide. Earlier drafts of this entry answered it three
  different ways and each was an overreach, so the pages now give the facts
  and the sources: `pip show piper-tts`, and the model cards at
  huggingface.co/rhasspy/piper-voices, which `download_voices` does not
  fetch.
- `voice.fs` runs the engine as a separate program and never links against it,
  which is stated as the architectural fact it is, without the conclusion the
  earlier drafts drew from it.

### Fixed: `help see` printed 29 sections, and eight other words were padded

- A `## ` heading with no stack effect is a prose section, not a word entry —
  but every word in it was being indexed as one, and a collision **appends**
  rather than shadows. `## See Also` appears in 29 reference pages, so
  `help see` printed its real entry followed by 28 unrelated cross-reference
  blocks. `## Double and mixed precision` did the same to `help and`,
  `## Errors come back as a value` to `help value`, and so on for `words`,
  `back`, `is`, `space` and `#`.
- A word entry now has to **state a stack effect** to be indexed as one, which
  fixes all nine without touching a page and drops about 490 junk topic names
  (`help precision`, `help prefixes`, `help heap`). `help see` prints one
  section.
- Sections differ, and now say so in one place: **Tutorial** contributes no
  word entries (a lesson step is not a definition — already true), **Guides**
  indexes every word of its single-token headings by design, and
  **Language-Reference** requires the effect. `docs/Help_System.md` documents
  the rule and why.
- **A locals declaration is not a stack effect**, and `## clamp {: n lo hi :}`
  is therefore prose. Deliberate: `{: a b | c :}` leaves `c` off the stack
  entirely, everything after `--` inside `{: … :}` is text the compiler
  ignores, and it says nothing about what the word *leaves*. Locals are how a
  word is built, not what it takes — `see` is there for the implementation, and
  `{:` documents itself in stack notation.
- **The old rule was hiding an undocumented word.** `number
  ( c-addr u -- n true | c-addr u false )` had no entry at all and answered "no
  help"; the audit passed anyway because `## Number prefixes ($ hex, % binary,
  # decimal)` published the token `Number`. It is now documented, including the
  asymmetric stack effect it shares with `find` — success replaces the string,
  failure keeps it, so the miss path has to clean up — and that `base` decides
  whether `12ab` is a number at all.
- The coverage audit re-implements the heading rule in `awk` and had to be
  changed with it. Verified by breaking a heading rather than by reading:
  before the audit was updated, `## dup {: x :}` still read as documenting
  `dup` while `help dup` answered nothing. There is now also a test that asks
  the **binary** what a fixture page indexes, so the two models cannot drift
  apart in silence again.

### Fixed: four `help` entries were unreachable by their second name

- `help on-stop`, `help pad-closeall`, `help pad-hasaxis?` and `help pad-dy`
  all answered "no help", while the first name of each pair worked. The
  headings read `## a ( eff ) / b ( eff )`, and the index takes the words up to
  the first `(` — so only `a` was ever registered. The supported form is
  `## a b ( eff )`.
- Nothing caught it because the reference audit never `require`s `pad.fs`, the
  same blind spot that let `snd-dev` ship undocumented. Adding it turns the
  audit red with about 40 further names, in two groups — described-but-unindexed
  in `pad.fs`, and genuinely undocumented raw handles in `sdl3.fs` — so that is
  filed in `docs/TODO.md` rather than bolted on here.

### Fixed: `help <word>` missed 53 names across six libraries

- The reference audit swept the core dictionary, the wav/audio tree and
  `speech.fs` and stopped there — and a library the audit does not `require`
  is invisible to it. So `help pad-south`, `help sdl-width`, `help font-h`,
  `help bad-handle` and 49 others answered "no help", several of them for
  names the page beside them explains in full.
- **31 in `pad.fs`** — the button, axis and event constants. They now have
  **7 grouped headings** (`## pad-south pad-east pad-west pad-north ( -- b )`
  and so on) rather than 31 stubs: a heading indexes every name before its
  `( `, which holds to at least 15. The alternative — teaching the audit that
  a name in an at-a-glance table counts — was rejected because it would have
  turned the audit green while `help pad-south` still failed. The audit is the
  proxy; `help <word>` is the contract.
- **12 raw SDL names** — 11 in `sdl3.fs` plus `SDL_INIT_GAMEPAD` in
  `pad.fs` — split by the existing rule (a name you pass to
  something is API; a handle or internal enum is parenthesized). `sdl-width`,
  `sdl-height`, `sdl-event` and `sdl-error` are documented — the first two
  are what a game clamps against, and `sdl-event` is the buffer `pad.fs`
  itself reads offsets from. `sdl-win`, `sdl-ren`, `sdl-tex` and the five raw
  SDL enums became `(sdl-win)`, `(XRGB8888)` and friends.
- **10 the estimate never counted.** Measuring every library rather than the
  two named found 3 more in `fontcore.fs`, 5 in `threads.fs`, and the two font
  **selector words** `terminus-8x16` and `vga-8x8` — the words you call to
  switch fonts, documented in prose but never as entries. `running` and
  `finished` became `(running)` / `(finished)`: internal ctx.state values, and
  as bare names in a flat dictionary two of the likeliest words a game would
  want for itself.
- **A third broken heading separator**, which is why `fontcore` had a group at
  all: `## font-w ( -- n ) · font-h ( -- n )` — a middle dot, where the
  earlier fix was for `/`. The index stops at the first `(`, so every name
  after it was lost. Two headings used it; both converted.
- The audit now `require`s **every** library in `src/forth`, and a second
  check proves it: `require` leaves an `(inc:<file>)` guard word per file, so
  the dictionary itself reports what was loaded, and a new `.fs` nobody added
  to the list fails by name. The first version of this fix listed five
  libraries and carried a comment claiming the other four came in
  transitively — `graphics.fs` did, but `shellutil.fs`, `voice.fs` and
  `disasm.fs` were simply absent, which is the very hole the audit exists to
  close. A comment cannot be the thing that keeps a sweep complete.
- Both checks need libSDL3 to load the libraries at all, so under QEMU or on a
  machine without SDL3 they now print two `SKIP` lines rather than one — the
  new check would otherwise have disappeared there without saying so.

### Fixed: the docs still said frames present vsync'd

- Pacing moved to the `sdl-fps` timer in v0.12.0 because
  `SDL_SetRenderVSync(1)` blocks the present under a compositing desktop —
  Mutter throttles the swap to about 1 fps once the window settles. The
  reference page (`help sdl3`) was updated then; nowhere else was, and
  `sdl3.fs` ended up **contradicting itself**, its file header promising
  "vsync paces the loop" a hundred lines above the comment explaining why
  vsync is off.
- Corrected in `docs/Graphics.md` (five claims, including `sdl-show` "blocks
  until the display refresh" and the demo running "one step per display
  refresh"), `sdl3.fs`'s own header, `examples/bounce.fs`'s header,
  `docs/Planning.md`, and two completed `docs/TODO.md` entries that were the
  only record there of how pacing works and recorded it wrongly.
- `docs/Graphics.md` gains a **Frame pacing** section stating the mechanism
  and, more importantly, *why it is not vsync* — the missing "why" is what let
  a settled decision read as an oversight waiting to be tidied up. `sdl-fps`
  is now in the word table too; it was absent.

### Fixed: `make` now refreshes the build directory's copy of `core.fs`

- The binary reads `core.fs` at startup from beside itself, and that copy was
  made by a `cp` line inside each `run-*` target. So a plain `make` left it
  alone: edit `src/forth/core.fs`, run the binary directly, and you were
  testing new machine code against an old core — with nothing on screen to say
  so. It is now a real rule, `core.fs: $(FORTH_DIR)/core.fs`, and the default
  goal builds it alongside the binary.
- The copy was also `cp ... 2>/dev/null || true`, so a copy that *failed* said
  nothing either, and the same line appearing in five targets meant two
  concurrent `run-*` targets could copy over the file the other was reading.
  One rule fixes all three, and a failure now stops the build.
- The rule compares by **content**, not by timestamp. A timestamp rule misses
  an edit made in the same clock tick as the previous copy — the kernel's
  coarse clock gives both files the identical mtime and `make` reads "not
  older" as "up to date". Measured while building this: two of three
  back-to-back edits were skipped. Scripts write files back to back and people
  do not, which is exactly what would make it an hour lost to a phantom bug.
- Deliberate behavior change: a missing `src/forth/core.fs` is now a build
  error rather than a silent skip. The binary cannot start without it, so the
  build had nothing to gain by continuing.
- The binary is **not** made to depend on `core.fs`. It genuinely does not —
  saying otherwise would relink on every edit to a `.fs` file and assert a
  relationship that is not there.

### Fixed: the integration suite assumed the machine it was written on

Five defects, all found by running the suite on a Raspberry Pi 400 the day
SDL3 was installed there. Each reported something other than itself, which is
what made them worth fixing rather than merely correcting.

- **Two `wav-play` tests loaded `/usr/share/sounds/sound-icons/pipe.wav`** — a
  file from Debian's `sound-icons` package, which the suite never installs and
  Raspberry Pi OS does not ship. Without it `wav-load` failed, both `wav-play`
  calls returned the same inert channel, and the failure read as a fault in a
  perfectly good SDL3. The sample now lives in the repo as
  `tests/sample-16k-mono.wav`, so it cannot be missing and cannot fail to
  build. (The `wavcore.fs` fixtures next to it are still built in Forth, for a
  reason that does not apply here: there the byte layout *is* what is under
  test, malformed chunks and all, while this one only has to be a valid sample
  of a known length.) It is deliberately 16 kHz against a 44100 device, because
  a sample that agreed with the device would make the format assertion vacuous.
  Both expected strings are unchanged, which is what shows this was an
  environment fix rather than a re-baseline.
- **The no-libflite test hard-coded `/lib/x86_64-linux-gnu/libflite.so.1`.**
  On any other architecture `bwrap` failed to bind over a file that was not
  there and the test reported *that* as the speech output — so the degraded
  path went untested on precisely the machines it was not written on. The path
  now comes from `ldconfig`, which is not merely portable but correct:
  `speech.fs` dlopens the bare SONAME, so the file `ldconfig` names is by
  construction the one the loader would have opened.
- **Every "is this library installed" gate read `ldconfig` off `$PATH`, and
  failed silently to good news.** `ldconfig` lives in `/sbin`, which is not on
  every developer's `PATH` — and `! ldconfig -p | grep -q libSDL3` is *true*
  when the command is missing, so the SDL, sound and speech sections all
  skipped and the run still ended `0 failed`. Nothing was red; the tests simply
  did not happen. Resolved once now, by absolute path when the bare name is not
  found. This was invisible on both machines' interactive shells and appeared
  only over `ssh`, which is how the ARM64 runs are driven.
- **`VISUAL` in the environment failed 18 `edit` tests.** `core.fs` runs the
  editor as `${VISUAL:-${EDITOR:-vi}}`, so a `VISUAL` inherited from a
  developer's shell outranks the `EDITOR` each test sets for itself: the real
  editor opened, waited for a human, and was killed by the per-test timeout —
  18 failures whose output mentions neither `VISUAL` nor the environment, on a
  suite documented as environment-independent. The Pi had both set, which is an
  entirely ordinary thing to have. `test_lessons.py` had been passing
  `VISUAL="true"` all along; the integration suite never got the same
  treatment. **Stripping variables finds what a suite needs; it cannot find
  what a suite is poisoned by**, so run it in a normal developer environment as
  well as a bare one.
- **A binary that cannot start reported a thousand assertion failures instead
  of saying so.** Every assertion compares captured output against an
  expectation, so a dead binary produced ~1000 identical-looking failures that
  never said why — indistinguishable from `core.fs` not being found, which
  sends you off checking `BASICFORTH_PATH`. That is exactly what happened when
  the ARM64 I-cache bug above made `basicforth` die with `SIGILL` before
  printing a byte. The suite now runs one trivial command first and stops with
  a specific reason: killed by a named signal, timed out, or exited non-zero.
  Missing `core.fs` is deliberately a warning rather than fatal — tested rather
  than assumed, since a binary without it still starts and still evaluates
  `3 4 + .` from its built-in primitives.

### Fixed: the lesson suite stopped recognizing a missing libSDL3

The graphics and sound lessons are meant to SKIP where libSDL3 is absent, which
under QEMU is always. The gate matched one literal string, `dlopen: cannot load
library` — and that message had changed twice, first to name the library and
later to be intercepted by `needs-lib`. Six lessons had been *failing* rather
than skipping, and the sentinel had been dead since well before the change that
exposed it.

Worse in the other direction: `needs-lib`'s wording matched none of the error
patterns, so `examples/bounce.fs` and `examples/gamepad.fs` reported **PASS on
ARM64 having loaded nothing at all**. That only surfaced because the pass count
*fell* when the skip came back.

The soname is now read from `sdl3.fs`'s own `needs-lib` line rather than spelled
in the test, and the library named in a failure is compared with `=`, so it
cannot prefix-match a different library. A missing library that is *not* SDL is
now a failure rather than a skip wearing SDL's name.

## v0.15.1 — 2026-08-10

A patch release: two crash/data-loss fixes, no new features and no changed
wording anywhere else.

### Fixed: `include` of a file that leaves stack items segfaulted the session

- **Any `.fs` file ending with a value on the data stack crashed BasicForth**,
  in v0.15.0 and every release before it. `1 2 3` in a file was enough. A
  config-style file that ends in a number was all it took.
- `included` held the file's path — `( c-addr u )` — on the data stack across
  the load. A loaded file may legitimately leave items there, and they land on
  top of the path, so the sentinel-recording step afterwards read the file's
  values as an address and a length: `c@` on address 3.
- The path now waits on the **return** stack. That nests, so a file which
  includes another file is safe; two variables would not have been.
- A file's stack items now survive the load, in order, which is what the
  standard asks for: `include cfg.fs` then `.s` shows `<3> 1 2 3`.

### Fixed: a definition could be left hidden and unreachable

- `: foo [ include lib.fs ] 42 ;` defined the library's words and left **`foo`
  itself hidden and unreachable** — `? foo`.
- The root was general rather than about `include`. A definition's code is
  compiled straight into the dictionary at HERE, so **any** header built while
  a definition is open lands in the middle of that code, and `;` then clears
  the hidden flag on the newcomer instead of on the word being defined.
- Building a header while a definition is open is now refused, naming the word:
  `definition still open: keeper`. The check is the hidden flag on LATEST, not
  `STATE` — `[` interprets inside an open definition, which is how the case
  arises at all — and it refuses before touching the recovery anchor, since
  moving that was part of the damage.
- `include` mid-definition is refused earlier and more gently, so one message
  replaces a cascade of per-header refusals and the open definition survives to
  be finished by `]` and `;`.

### Also

- `docs/Locals.md` — a design note for the planned locals word set: what a
  runtime frame costs (measured), the paths that must release it, and the
  decisions taken. No code; the feature is not built.


## v0.15.0 — 2026-08-09

### Added: `entropy` — kernel randomness, and a seed worth having

- `entropy ( -- x ior )` returns one 64-bit value from the kernel's CSPRNG via
  `getrandom` (318 on x86-64, 278 on arm64). Two cells because the failure
  could not be folded into the value: 0 is a legal random number **and** the
  one seed that stops xorshift dead, so a caller could not tell "unlucky" from
  "broken".
- **The generator is now seeded from it, not from the clock.** `ms@` alone gave
  every process started in the same millisecond an identical stream: 200
  parallel launches produced **87 distinct** first values. It also left that
  first value nearly linear in the launch time — consecutive runs shared their
  top eight digits and stepped by a near-constant ~2.16×10⁹ per millisecond,
  because one xorshift round does not hide the structure of a seed that varies
  only in its low bits. The same measurement now gives 200 of 200.
- Sequential launches were never the problem, and still aren't: 300 launches of
  `6 rnd` were uniform before and after (χ²≈2.8, df=5). What was broken was
  anything launched in parallel, and anything reading a single random number at
  startup.
- `GRND_NONBLOCK`, so an uninitialized pool early in boot returns a failure
  rather than **blocking** — hanging at startup is worse than a weaker seed.
  A kernel without the call (pre-3.17) fails the same way, and both fall back
  to `ms@`. That fallback is the one path with no automated coverage: forcing
  it needs seccomp. It was verified by forcing the branch by hand.

### Fixed: `0 seed !` silently killed the random generator

- Zero is xorshift's fixed point, so every subsequent `random` returned 0 and
  every `rnd` returned 0 — forever, with nothing reported. `random` now folds a
  zero state to a fixed constant, which makes `0` an ordinary repeatable seed
  like any other value. No other seed changes, so every existing sequence is
  the same as before.
- `help seed` had warned never to use 0. A warning is the wrong shape for this:
  the value is one someone reaches for precisely *because* the docs say a known
  seed makes runs repeatable, and nothing enforced it. The warning is gone
  because the trap is.
- Free in practice — 3M `random` calls measured 147–149 ms with the guard
  against 142–149 ms without, the loop being dominated by STC dispatch.
- The test for this passed against a deliberately broken build at first:
  `assert_output` matches a substring of output that still contains the echoed
  input, and the input `0 seed ! random 0= .` contains a `0`. Moved to
  `assert_result`, which strips the echo — the hole that helper exists for.

### Fixed: a wrapped `code span` inverted code and prose in `help`

- The renderer clears its span state at every newline, so an inline span that
  opened on one line and closed on the next left the second line's backtick
  parity **inverted**: the closing backtick opened a span instead, and from
  there code rendered as prose and prose as code until the next backtick
  rebalanced it. `help fonts` said `require font-terminus-8x16.fs` in plain
  text with the words around it colored.
- Nine spans shipped that way: four reference entries (`help fonts`,
  `help font!`, `help thread`, `help defer`) and five tutorial steps across
  four lessons — Graphics, Bitmaps, Modules, and Sound twice. All rewrapped;
  no wording changed, and no lesson step grew a line, so nothing that fitted
  a screen now pages.
- Rewrapping to fit the spans left the paragraphs ragged at first — lines wrap
  on **source** width here (median 75, p90 78 across 2108 prose lines), and
  breaking early to keep a span whole left some rendered lines at 51 columns
  beside neighbors at 77. Reflowed properly, with each span treated as one
  unbreakable token. A few lines stay short where a long span cannot fit
  beside anything.
- **The docs were fixed, not the renderer.** Carrying span state across a
  newline is the more correct fix — CommonMark allows the wrap — but every
  boundary would then need to clear it (headings, code blocks, blank lines,
  each rendered section, and the pager's reverse-video prompt), or an inverted
  line becomes color bleeding across a page break. The constraint is cheap to
  obey while the docs are hand-wrapped, so it is enforced instead.
- A lint fails the build on any line with an odd backtick count, over both
  `BASICFORTH_DOCS` directories. It sits beside the intraword-`*` lint, which
  guards the same class of fault: prose that reads fine in the file and is
  broken where it counts. Fenced blocks are skipped so a future fence is not
  reported as a wrapped span — there are none in those directories today.
- Found from the other direction: `help snd-wait` described waiting for every
  channel without naming `ch-wait`, which waits for one, and `help sound`'s
  at-a-glance list omitted it. Adding that cross-reference introduced a
  wrapped span, which is how the nine came to light. `ch-wait` drains the
  whole channel, not one sound — two 300 ms tones queued on channel 1 hold it
  for 666 ms.

### Changed: startup reads its environment through `platform_getenv`

- `main.s` open-coded the same envp walk **five times** on each architecture —
  ten copies — for `BASICFORTH_PATH`, `BASICFORTH_SESSION`,
  `BASICFORTH_EDITOR`, `BASICFORTH_DOCS` and `HOME`. Each is now one call.
  About 200 lines of assembly removed, and the OS knowledge lives in the
  platform layer, which is what it is for.
- **Behavior is unchanged, and that was checked rather than assumed.** The
  same matrix was run against binaries built before and after, on both
  architectures: all five `BASICFORTH_SESSION` states (unset / `0` / `1` /
  other / empty), plus `BASICFORTH_DOCS`, `HOME` and the library path.
  Identical output every time.
- The subtle case that had to survive: an **empty** `BASICFORTH_SESSION=`
  counts as "force on", because the hand-written walk read the first byte of
  the value and compared it to `'0'`, and for an empty value that byte is the
  terminating NUL. Preserved deliberately.
- The names lost their trailing `=`. The old walks compared a prefix that
  *included* it, which is why they were exact-match; `platform_getenv` matches
  the name and requires the `=` itself, so keeping it would have looked for
  `NAME==`. Both directions are now tested at startup, not just in the Forth
  word: `BASICFORTH_DOCSX` must be ignored, and `BASICFORTH_DOCS` must still
  be read.
- Startup no longer reads `argv`/`envp` off the stack outside the handful of
  instructions that save them at `_start`, so it no longer depends on the
  stack pointer still addressing the initial frame.

### Changed: `voice.fs` reads `$VOICE_ENGINE_CMD` when it loads

- `. ./setup.sh` then `require voice.fs` is now the whole setup — no template
  to paste at the prompt. Precedence is `voice-cmd!` > `$VOICE_ENGINE_CMD` >
  the built-in default, and `voice-from-env` re-reads the variable after
  experimenting with another engine.
- Found by using it. `setup.sh` exported a correct template, `voice.fs`
  ignored it and installed its own default — which names piper with **no
  `--data-dir`** — and the render failed with piper's `unable to find voice`.
  That message says nothing about which template asked, so the environment
  being right and unread is a genuinely confusing state to debug.
- An **unusable** variable — unset, empty, or longer than the 512-character
  template buffer — leaves the default alone. The guard is load-bearing in
  both directions: `voice-cmd!` refuses a zero-length *and* an oversized
  template by storing nothing, which is right for an explicit call that must
  not silently do something else, and wrong for an opportunistic one. Without
  it, a misconfigured variable leaves a session with "no engine command set"
  when it had a perfectly good default — worse than never reading the
  environment at all. Accepts exactly 512, refuses 513.
- The stand-in-engine tests now clear `VOICE_ENGINE_CMD` explicitly, since a
  library that reads the environment would otherwise make the suite's answers
  depend on whose shell it ran in.

### Added: `getenv` — read the process environment

- `getenv ( c-addr u -- c-addr2 u2 )` answers with an environment variable's
  value, or a length of 0 when it is unset. A conspicuous gap for a Forth that
  ships `#!` scripts, `ARGC`/`ARGV` and shell words: scripts want `$HOME`,
  `$EDITOR`, `$PAGER`.
- **In the platform layer, where OS knowledge belongs** — `platform_getenv`
  walks the same `start_envp` that `platform_system` already hands to
  `execve`. No syscall; the environment is just memory the kernel left on the
  stack.
- The result **points into the environment block** rather than copying: those
  strings live as long as the process, so there is nothing to own and nothing
  to free. The `HOME` pointer kept for `cd ~` is the same kind of borrow.
- **A name matches only up to a following `=`.** A prefix comparison alone
  would make `PAT` answer with `PATHOLOGICAL`'s value, and `PATH` shadow it.
  Both directions are tested, because only one of them is obvious from reading
  the code. An empty name matches nothing rather than matching an entry
  beginning with `=`, which some systems do produce.
- **Unset and set-to-empty are both length 0, and the ADDRESS separates them**
  — 0 for unset, a real pointer for a variable set to the empty string. So
  `nip 0=` is true when there is nothing to use (unset and empty alike) and
  `drop 0=` is true only when unset, at the cost of no flag and no second
  return value. That avoids
  `find`'s asymmetric two-answer shape, which has caught us out before.
- Both architectures verified against a deliberately broken build: dropping
  the `=` check fails exactly the prefix test, and an off-by-one on the value
  pointer fails exactly the four that read a value. Identical on x86-64 and
  ARM64, and the well-formed path is asserted on both — not just the failures.

### Added: `voice.fs` — rendering speech to WAV files

- `voice-render ( text u path u -- ior )` speaks text into a WAV file by
  driving an external text-to-speech program. The result is an ordinary
  sample: `wav-load` it and play it like any other sound.
- **The engine is not baked in.** `voice-cmd!` takes a command template with
  two placeholders — `%t` for the text, `%o` for the output path — and
  everything else passes through as shell syntax. That is what lets one word
  drive engines whose flags disagree (`piper … -f %o -- %t`, `espeak-ng -w %o
  -- %t`, or `printf '%s' %t | engine --out %o` for the ones reading stdin),
  and it means **nothing in this repo binds to a TTS engine**. Only `%o` and
  `%t` expand, so a literal `printf %s` survives.
- Both substitutions are quoted through `shellutil.fs`, so a phrase
  containing an apostrophe, a `$`, a backtick or a semicolon is data and
  never syntax. Tested with a canary payload; the test fails if the quoting
  is swapped for a plain append.
- **Rendering is deliberately an offline step.** Measured with flite's `slt`
  voice: 8.7 ms of work for 0.72 s of audio, 35.8 ms for 2.97 s — about 80×
  real time, and still one to two dropped frames at 60 Hz. A neural engine
  loads a model first and is heavier again. So a game renders its vocabulary
  once and plays samples at run time, which is what the TI-99/4A's
  fixed-vocabulary speech ROM amounted to as well.
- `voice.fs` requires only `shellutil.fs` — no FFI, no SDL, no WAV decoder —
  so it works on a machine with no audio hardware, including the board and
  the QEMU aarch64 run. Same reasoning that keeps `wavcore.fs` dependency-free.
  Its tests drive a stand-in shell script rather than requiring a TTS engine,
  so every one of them runs on both architectures. The one question a
  stand-in cannot answer — does a *real* engine's WAV decode? — is a separate
  check gated on `VOICE_ENGINE_CMD` (exported from `setup.sh`), skipping with
  a reason when no engine is configured. Verified against piper: 22050 Hz
  mono, decoded by `wavcore.fs` and played.
- **An engine that exits 0 having written nothing is its own failure code.**
  piper does exactly that when its voice model is missing, and a caller
  trusting the exit status would go on to `wav-load` an empty file — so
  `voice-render` checks the output file itself. `voice-why` names every
  failure by hand; an overlong command is refused rather than run truncated,
  since a truncated command could have lost the flag naming its output file.
- The output file is **removed before the engine runs**, so that check is
  about this render rather than about whatever was at the path already.
  Without it the worst version of the same failure survives: re-rendering a
  vocabulary whose voice model has gone missing reports success for every
  phrase while leaving the previous take on disk, and nothing looks wrong
  until you listen. The command is composed twice to get the ordering right —
  once to learn whether it fits, again after the removal, since removing runs
  through the same shared command buffer — so a render that *cannot* run
  never destroys the previous take.
- The removal is then **verified**, because it can fail silently: `rm` cannot
  unlink from a read-only directory, and `(sh-rm)` drops the shell's status.
  A stale file surviving removal would answer "yes, there is audio here" for a
  render that produced none, so `voice-render` asks whether the path is
  actually clear and reports ior 5 if not. This also catches a `path` naming a
  directory — `open-file` succeeds on one, so a size-based check would read it
  as 4096 bytes of existing audio.
- New docs: `help voice`, `docs/Speech.md` (which tier to reach for, and how
  to install an engine).

### Changed: `snd-alloc` is now `next-ch`

- `alloc` promised two things it never delivered: memory, and a matching
  release. Nothing is allocated — the channels are a fixed set — and there is
  no `free`, because a channel returns to the rotation by itself once it falls
  silent. The name described a lifecycle that does not exist.
- Worse in this language than it would be elsewhere. "Allocate a channel" is
  ordinary usage for pooled resources generally, but `allocate` here is the
  heap word, and the Sound lesson has the reader call it for real a few steps
  after meeting `snd-alloc`.
- `next-ch` is shaped like `tone-ch`, which answers the same kind of question:
  that is the channel `tone` uses, this is the next channel to use. It also
  moves the word out of the `snd-` group (the device: open, close, wait) where
  it never belonged, since it returns a channel.
- 31 call sites — `sound.fs`, `wav.fs`, four doc pages, the lesson, and ten
  integration tests. No alias; the old name is gone.

### Changed: `snd-vol` is now `tone-amp`

- Both halves of the old name misled. `snd-` reads as device-wide, like its
  neighbors `snd-open`, `snd-close`, `snd-wait`, `snd-channels` — but it
  touches nothing except `tone` and `beep`. And `-vol` collided with the actual
  volume system, `ch-vol!` / `ch-vol@` / `snd-unity`, which is a *different
  quantity*: a gain of 0..256 applied to any audio on its way out, versus a
  sample height of 0..32767 baked in at generation time.
- `tone-amp` says both things. It is named for `tone` exactly as `tone-ch` is —
  the channel `tone` uses, the amplitude `tone` uses — and calling it an
  amplitude rather than a volume is the point, since that is what distinguishes
  it from the gain.
- No alias; the old name is gone. Callers: two lines in `sound.fs`, the
  reference pages, and the lesson. Nothing in `examples/` or the suites used it.
- The reference entry was also wrong in a second way, fixed here: it claimed
  `snd-vol ( -- a-addr )`, "volume variable". It has been a `value` returning a
  number, not an address, for some time — `a-addr` would have sent a reader to
  `@` and `!` on it.

### Documented: `>body` is for `create`d words only

- No behavior change — the reference page was wrong and the trap was
  undocumented. It said `>body` worked for "`create`d (or `variable`/
  `constant`)" words; **`constant` was never true**. A created word stores a
  *pointer* to its data field and `>body` follows it, but a `value`, `constant`
  or colon word keeps something else in that slot, so `>body` returns whatever
  is there — `' val >body` on `99 value val` gives **99**, and `@` on it faults.
- The standard leaves those cases undefined, so this is a legal reading, but a
  plausible-looking number is a poor way to say "undefined". The page now names
  each case that misbehaves, and four tests pin them so the answers can't drift
  silently.
- Gforth returns a real address for *every* word type, which it can because its
  bodies sit at a fixed offset from the xt. Ours don't — `create` compiles a
  literal pointing at a data field stored elsewhere — so matching it would mean
  changing `create`'s layout. Recorded as a deliberate divergence rather than
  something to fix.

### Changed: `snd-open` returns an ior, and `snd-open?` is gone

- **`snd-open ( -- ior )`** — 0 for success, like `allocate` and `open-file`.
  One word now serves both callers, with no `0=` in either:

      snd-open drop                     \ don't care; soundless is fine
      snd-open abort" no audio device"  \ sound is a requirement
      snd-open if snd-why type cr then  \ handle it, with SDL's own reason

- **`snd-open?` is deleted.** Its `?` read as a question while the word
  actually *opened*, and both halves of that mistake drew blood. Calling it to
  ask "is sound on?" opened a **second device and leaked the first** —
  measured at 21, 25, 29 across three calls, with `snd-close` reclaiming only
  the last. And its true-means-success flag fought `abort"`, which fires on
  true: `snd-open? abort" no sound"` aborted precisely when the open
  *succeeded*, and let a real failure through silently. An ior gets both right
  because the interesting case is non-zero either way.
- **`snd-ready? ( -- flag )`** is the question it was mistaken for.
- **`snd-why ( -- c-addr u )`** gives SDL's reason for the last failure, the
  detail an opaque ior cannot carry — the same shape as `wav-load`/`wav-why`.
  The message is *copied* at the moment of failure: `SDL_GetError` is only
  valid until the next SDL call, and every failure path runs `snd-close`,
  whose `SDL_QuitSubSystem` would replace it.
- **Opening an already-open device succeeds and does nothing.** A redundant
  call is now free — an `on-start` hook runs twice after a dirty `:e` — where
  before it leaked. Deliberately a guard rather than a close-then-open, which
  would clear every queue, reset every volume and pop the device; the real
  reopen is spelled `snd-close snd-open drop`.
- Closes a decision `docs/Exceptions.md` had recorded as deferred on the
  grounds that `?`-variants "cost nothing".

### Fixed: `snd-close` left dangling stream handles after a `snd-channels` shrink

- `snd-close` walked `snd-channels` slots, but `snd-channels` is a *value* the
  caller can write. Shrink it while a device is open and the tail of the table
  falls outside its own cleanup: `snd-open drop  4 to snd-channels  snd-close`
  destroyed 4 streams and left **60 stale handles** in a table this word
  promises to empty.
- Scope, measured rather than assumed: it is **not** a memory leak — the
  `SDL_QuitSubSystem` at the end of `snd-close` frees every remaining audio
  object, and 50 open/shrink/close cycles move RSS by nothing. Nor does
  touching one fault today: SDL rejects the freed pointer and `ch-queued`
  reads 0. What is left is 60 dangling handles and a broken invariant, with
  the not-faulting part being SDL's defensiveness rather than a contract.
- It now walks `snd-max-channels` — what the table is sized to, and what the
  comment above it already claimed ("a fixed ceiling means snd-close can
  always clear every slot"). `(ch-reset)` had it right; only the close path
  used the mutable bound.
- Found reviewing the `snd-channels` default change — and the shrink-then-close
  order was the one this changelog's own first draft recommended. The docs now
  put `snd-close` **before** the change, which also avoids orphaning anything
  still playing above the new count.

### Changed: `snd-channels` now defaults to 64, the ceiling

- Measured rather than assumed. Against 16: **+104 KB** peak RSS, identical
  open time and CPU over three seconds of playback, and `snd-pump` at 0.94 µs
  instead of 0.25 µs — 3.8× on a ratio, 0.006% of a frame at 60 fps. The
  per-channel Forth tables were already sized at `snd-max-channels`, so the
  only real cost is the extra SDL streams.
- `next-ch` therefore never has to steal in practice, and nobody has to know
  the knob exists. It survives for the case that actually wants it: shrinking
  to force channel reuse in a test costs 10 ms at 4 channels against 218 ms
  at 64.

### Added: `pad.fs` — game controllers

- `require pad.fs` reads game controllers through SDL's *gamepad* layer, so
  hundreds of pads — Xbox, DualShock/DualSense, Switch Pro, Steam and anything
  in SDL's mapping database — all answer the same words.
- Buttons are named by **position**, not by letter: the bottom face button is
  `pad-south` on every controller, where it is printed A on an Xbox pad, B on a
  Nintendo one and ✕ on a PlayStation one. No letter is true of all three.
- Held state rather than events: `pad-held? ( button -- flag )`,
  `pad-axis ( axis -- -32768..32767 )`. Events still arrive through `sdl-poll`
  (`ev-pad-down`, `ev-pad-added`, …) for programs that want edges.
- `pad-dx` / `pad-dy` fold the d-pad and the left stick into one −1/0/1 answer,
  which is what a grid game actually wants. **When the two disagree the d-pad
  wins** — a worn stick resting off center must never cancel a deliberate
  press. `pad-dead` (default 8000) is the dead zone, and a value, so a tired
  pad can be tuned at the prompt. `pad-dir` applies the same treatment to any
  axis, for the right stick and the triggers.
- Up to four controllers open at once, in slots 0–3: `pad-open` opens one,
  `pad` selects which the queries act on, so a two-player loop is
  `0 pad … 1 pad …`.
- **`pad-open ( n -- ior )`** answers `0` for success rather than aborting,
  because a missing controller is an ordinary state of the world. All three
  reactions read straight, with no `0=` anywhere: `0 pad-open drop` to run
  keyboard-only, `0 pad-open abort" no controller"` to insist, `0 pad-open if
  … then` to handle it. A flag would invert one of those — with true meaning
  success, `abort"` fires exactly when the pad opens — which is the mistake
  `sound.fs` shipped as `snd-open?`, so neither library now spells an opener
  with a `?`. **`pad-why ( -- c-addr u )`** carries the detail, since "nothing
  plugged in" is worth retrying next frame and "no mapping for this device"
  never will be until `pad-map` runs; it is emptied by a successful open, so
  it never reports a stale reason.
- A slot that cannot exist still aborts: no controller at slot 1 is the
  everyday case `pad-open` reports, slot 9 is a caller bug, and one shared
  non-zero would bury it in the branch written to ignore failure.
- With nothing plugged in every query answers 0 or false, so a game runs
  keyboard-only on a machine with no controller.
- `pad-has?` / `pad-hasaxis?` ask whether a pad even has a control, since not
  all of them do; `pad-map` teaches SDL a controller it does not recognize.
- Hotplug works: `pad-update` (and `pads`) pump the event queue, which is where
  SDL detects devices arriving and leaving, and `pad?` reports whether a
  controller is still *attached* rather than merely opened. Re-opening a slot
  closes the stale handle first, so recovering from an unplug is one line:
  `0 pad-open drop`, retried each frame until it takes.
- `examples/gamepad.fs` is a live readout of every control — the quickest way
  to check a new pad is mapped as expected. Full reference in `help pad`.
- **`tutorial Gamepad`** teaches it hands-on, in 20 steps at the prompt with no
  window: open a pad, watch a stick that reads 128 with nobody touching it,
  find out what too small a dead zone does to a game, and end at `pad-dx`. A
  reader with no controller can still do the whole lesson — every reading is
  `0`, and "there might not be a pad" is one of the things being taught rather
  than a gap being worked around.

### Changed: `free` on a null address now succeeds

- **`0 free` returned ior 22 and now returns 0**, doing nothing — the same as
  C's `free(NULL)` and gforth. It was never a dereference either way; only the
  reported result changes.
- The reason is the idiom it was blocking. Freeing a *live* block twice hands
  the memory back while something else may already own it, and that is fatal
  rather than an ior you get to inspect. What prevents it is "free, then zero
  the variable" — after which a second cleanup pass frees a null. With the old
  result that second pass reported an error, so the contract punished the one
  habit that avoids the fatal case. Found writing an `on-stop` hook that a
  dirty `:e` reloads twice.
- `resize` is deliberately left strict. A null there is a mistake rather than
  an idiom, and quietly turning it into a fresh allocation would hide one.
- `help memory` now states the null contract for both, which it never did in
  either direction.

### Added: `popcount` — how many bits of a cell are set

- `popcount ( x -- n )`, 0 to 64. The reason to want it is packing: thirty-two
  2-bit fields fit in a cell, and asking "how many are zero" costs a shift, an
  `or`, an `invert`, an `and` and one `popcount` — no loop, and the same work
  whether one field matches or all of them do. `help popcount` shows the idiom.
- **x86 does NOT use the `POPCNT` instruction.** It is x86-64-v2, we build with
  no `-march` flag, and every other primitive here is baseline x86-64 — so
  using it would quietly raise the CPU requirement of the whole system, and an
  older machine would die on `SIGILL` with nothing to explain it. The SWAR
  sequence costs a handful of cycles instead, ~10% on a benchmark that calls it
  in a tight loop and nothing at all anywhere else.
- ARM64 *does* use the hardware `CNT`, because unlike `POPCNT` it is mandatory
  Advanced SIMD in ARMv8-A and raises nothing. `CNT` counts per byte, so `ADDV`
  sums the lanes. Both files say why they differ.

### Added: `examples/dice.fs` — a threaded Monte Carlo simulation

- Throw a d4 231 times, count the 1s, repeat a billion times, report the most
  ever seen. A billion battles runs in about 40 seconds on 8 cores.
- It is really three lessons about making threaded code fast, in the order the
  gains actually arrive: giving each worker its **own cache line** (a shared
  RNG seed made 4 threads run 4x *slower* than 1, with no lock anywhere in
  sight), then **batching 32 throws into one 64-bit value** and counting them
  with `popcount` (~20x), and only then the threads themselves (~11x).
- And a lesson in verifying an optimization. The batched version passed a
  bit-exact check against a naive counter, and reproduced the mean and standard
  deviation exactly — while inflating the far tail by ~50%, the only region the
  program measures. xorshift64 is F2-linear, so 32 fields sliced out of one
  output are not independent. splitmix64's output mix is what makes batching
  legitimate; `battle-slow` stays in the file as the reference.

### Fixed: the Concurrency lesson could freeze at the step that defines `run2`

- The lesson showed `run2` four steps before anything aimed the workers, and
  invited the reader back to the prompt after every step. Typing the word that
  had just appeared on screen ran `0 0 (count)` — a loop stepping by **zero**,
  never reaching `LIMIT` — in two threads at once, and `join` waited on workers
  that could not finish. Only Ctrl-C got the session back.
- The counters and start positions are now `value`s with their starting numbers
  in the definition, so `run2` works the moment it exists. `value` requires an
  initial value, which makes the bug unrepresentable rather than merely fixed.
- The lesson suite covers it now: the step runs `run2 .`, so a lesson that
  wedges is reported as a failing lesson instead of a hang.
- The helpers step was split in two, since adding a line pushed it past a
  20-row terminal.

### Changed: tutorials prefer `value` over `variable` for plain numbers

- A forgotten `@` on a `variable` doesn't fail — it hands you an address that
  looks like a plausible number. A `value` has nothing to forget. `variable`
  stays for anything that needs the **address**: `+!`, `allot`ed arrays,
  buffers, FFI out-parameters, and any cell chosen at run time (`to` parses its
  target name when the line is compiled).
- The rule is stated in `help defining-words` under `value`, and the Snake
  lesson mentions it where it introduces `variable`. Snake's variables step was
  split so the note doesn't push it past a 24-row terminal.
- The Concurrency lesson's shared-counter warning now names `+to` alongside
  `+!`: both are read-modify-write, and the sugar hides the race rather than
  removing it.

### Added: `tutorial Sound`

- Twenty-eight steps on the one thing a single stream of Forth words cannot
  express: two sounds at the same time. The spine is measured rather than
  asserted — `time` on two tones is about 0.65 s, the same two on separate
  channels about 0.35 s — because "they queue" and "they mix" look identical
  in source.
- Covers channels, `next-ch`, per-channel volume, `ch-stop`, and `ch-fade`
  with the point that made it worth a step of its own: a fade sets a
  **deadline** and only `snd-pump` applies it, so 500 ms spent not pumping is
  500 ms of the fade gone.
- The second half goes down a level. Fill a buffer with a square wave, hand it
  over with `ch-format!` and `ch-put` — the machinery `tone` was using all
  along — then wrap those same bytes in a 44-byte RIFF header and give them to
  `wav-from`. So the lesson ships no binary asset, builds the file it decodes,
  and `wav-from` earns its keep rather than being asserted useful.
- It ends by giving everything back, and then by making that safe: `free`
  alone leaves the `value` naming the buffer pointing at released memory, and
  the lesson explicitly leaves your definitions behind. So `square` and `riff`
  are written with a null guard from the start and the cleanup zeroes what it
  frees — which turns a word that would have written 4410 samples through a
  null pointer into one that does nothing, and makes the whole step repeatable.
- Replayed by `make run-lessons` under the dummy audio driver, which consumes
  audio in real time, so `snd-wait` and the fade loop terminate. Nothing can be
  heard there, so almost every step also *shows* something — a channel count, a
  byte count, a duration. The exception is the step contrasting `tone` with
  `snd-wait`, where the observation is **when** a message appears (3 ms against
  2059 ms) rather than what it says; that one is for a reader at a terminal.
- Steps with a clock in them are single words (`cut`, `fading`, `fade-out`)
  rather than lines typed in sequence. A `200 ms` between two typed lines is
  lost in how long the reader takes to read the second — and the harness types
  infinitely fast, so it can never notice. Verified by replaying with seconds
  injected between every line, not just at native speed.

### Fixed: `abort"` did nothing outside a definition

- `-1 abort" boom"` at the prompt, or at the top level of a `.fs` file, printed
  nothing and did not abort. It is `IMMEDIATE` with no interpreting branch, so
  it *ran*: `postpone`d its guard into the dictionary where nothing would ever
  call it, and returned — **without consuming its flag**. Its own comment
  claimed `COMPILE_ONLY`, but `; immediate` sets only the immediate bit, so the
  check that would have refused it never fired.
- The leftover flag is what made it harmful rather than merely useless. The
  everyday idiom at the top of a file

      1024 allocate abort" out of memory" value buf

  left `( addr ior )` intact, so `buf` bound the **error code** and the address
  was orphaned on the stack. `buf` was 0, and the first store into it faulted —
  a segfault several lines from the cause.
- `abort"` is now STATE-smart, exactly like `s"` and `."` beside it, and lives
  with them because its interpreting half needs the same parser. Compiled code
  is unchanged. Both branches parse the message, so the rest of the line is
  consumed whether the flag was true or not.
- The message now ends its own line. It never paid the owed newline, so an
  `abort"` firing at the prompt ran straight into the next one (`went boom> `).
  Four pages showed the old run-together form and have been corrected — the
  manual, the `Interpreter` and `String_Words` references, and the `Exceptions`
  lesson, whose replay stayed green because the harness checks for errors, not
  for the values a lesson claims.
- Nothing shipped was affected: every `abort"` in `core.fs` and the libraries
  is inside a definition, where it always compiled correctly. That is also why
  no suite caught it — found while writing a lesson that used the idiom.

## v0.14.0 — 2026-08-02

### Added: `wav-from` — decode a `.wav` already in memory

- `wav-load` reads a file. `wav-from ( c-addr u -- sample|0 )` takes the same
  bytes from anywhere else: compiled into a program, read down a pipe, built by
  a tool. Everything the file loader accepts, refuses and reports, this does
  too — the decoder was already two halves internally, and this exposes the
  second one.
- The image is **copied**. A sample points into its own block and `wav-free`
  releases it, so adopting the caller's bytes would hand it memory the caller
  still owns — and those bytes may be in the dictionary or about to be reused.
- This is how a sound can ship as Forth source rather than a separate file: a
  generated `.fs` holds the bytes and calls `wav-from`, so `require` finds it on
  `BASICFORTH_PATH` like any other library. The bundled fonts already work this
  way, which is what makes it the natural answer rather than teaching
  `wav-load` to search a path — searching is for **code**, and a sound file
  found on the library path instead of your own directory would be a trap.
- Not needed for audio you generate yourself: raw samples go straight to
  `ch-put` once the channel knows their format.

### Fixed: `sh` output ran onto the command line

- `sh echo hello` printed `> sh echo hellohello`. The owed newline is paid by
  our own write paths, and a **child process writes to fd 1 itself**, so none
  of them run — the newline was still owed when the child's first line came
  out. `platform_system` now settles it before handing the terminal over, and
  so does `platform_popen`, whose `w/o` child keeps the terminal for its
  stdout.
- Third writer-we-don't-own found since the owed newline shipped, after the
  SIGSEGV guard messages and the prompts. The lesson each time is the same:
  enumerate every route to fd 1, not just the ones inside `platform_write_fd`.
- One consequence: a shell command that prints **nothing** now costs a newline
  where it used to keep ` ok` on the command line. Whether the child will print
  cannot be known in advance, and a command that prints is the common case.

### Fixed: several reference entries were empty at the prompt

- A `## ` heading immediately followed by another leaves the first entry
  **blank** in `help`, because it shows one heading and the text beneath it.
  Stacking them reads perfectly well in the file and is broken where it counts.
  Five entries shipped that way — `AUDIO_S16LE`, `AUDIO_S32LE`, `AUDIO_F32LE`,
  `wav-loop-start` and `(ccallf)` — plus one that predated this work,
  `(dlopen)`. All six now have their own text, and a lint fails the build on
  any entry with nothing under it. The lint's first version only looked for two
  headings on consecutive lines, and so missed the same fault with a blank line
  between them — caught in review. It now checks for an empty body, and only
  for WORD entries: a heading with a stack effect. Headings without one are
  section titles, which legitimately have nothing but more headings beneath.
- Also found this way: the reference audit only swept the CORE dictionary, so
  anything appearing after a `require` was invisible to it. `sound.fs` had
  `snd-dev` and `snd-stream` — raw SDL handles with undecorated, undocumented
  names. They are `(parenthesized)` now, the format constants users actually
  pass to `ch-format!` are documented, and a second audit covers the audio
  library tree. The other libraries have the same shape and are filed in
  `docs/TODO.md`.

### Added: playing WAV files (`wav.fs`), and audio volume that actually works

- **`wav-play` plays a loaded sample on a mixing channel**, `wav-play-on`
  picks the channel, `wav-ms` says how long it runs. Sounds on different
  channels play together; the same sample can be sounding on several at once,
  because nothing is copied or modified. `help playing`.
- **Volume is now SDL's per-stream gain**, set through the new float FFI, and
  that is strictly better than the sample-scaling it replaces: it changes
  sound *already playing*, costs nothing at queue time, needs no copy of the
  caller's samples, and works whatever format the channel carries. The whole
  scale-into-a-copy path is gone.
- **`ch-fade ( ms ch -- )` fades out and stops** — the soft counterpart to
  `ch-stop`, which cuts the waveform wherever it happens to be and can click.
  This is what could not be built in the channels release: fading needed to
  re-queue ramped source data, and SDL cannot read back what is queued. With
  gain it is just a value moving over time.
- **A fade belongs to the sound it was started on**, and queueing anything new
  on the channel cancels it. Without that rule a fade reaches past its own
  sound: a short sound that ends before the fade does leaves the deadline
  armed, and the next sound on that channel — very likely an unrelated one,
  since `snd-alloc` hands out channels that fell silent — gets stopped when it
  arrives. Found in review; the first fix covered only an explicit `ch-stop`
  and missed both the natural-completion and the reallocation paths.
- **Changing the volume during a fade works.** A fade moves the gain and never
  the setting, so `ch-vol@` reports what you chose throughout, the ramp carries
  on from the new level, and the new level is what remains when the fade ends.
  Also a review finding: the first version snapshotted the volume at `ch-fade`
  time and wrote it back afterwards, silently reverting any change made while
  fading. The fix was to delete the snapshot — with the gain and the setting
  kept separate there is nothing to save and restore. A third finding in the
  same area: `ch-vol!` also applied the gain directly, so a volume change
  mid-fade jumped the gain to full for one frame before the next pump snapped
  it back. While a fade runs the gain belongs to the fade, and `ch-vol!` now
  only records.
- **`snd-pump` services the channels; call it once a frame.** Nothing else
  can: SDL pulls audio on its own thread and a Forth word cannot be a C
  callback, so the program's loop is the only clock available.
- Volume must be set **before** the audio is queued: SDL pulls on its own
  schedule and can take the first chunk before a later `ch-vol!` lands, so the
  sound starts at the channel's previous level. `snd-alloc`, set, then
  `wav-play-on`. Documented in `help playing`; `wav-play` cannot help, since it
  does not hand back the channel until after queueing.
- **Per-channel formats and rates** (`ch-format!`, `ch-format@`). A 48 kHz
  stereo float file and a 16 kHz mono one can play in the same moment; SDL
  converts each. Each queued chunk keeps the format it was queued with, so the
  format can change while audio is still playing. Whoever queues sets it —
  `tone-on` does too, so a channel that last carried a wav does not
  reinterpret a square wave.

### Fixed: a channel playing at a rate other than the device's never finished

- Found while preparing an interactive demo, and missed by every test because
  they all used the device's own rate so nothing resampled. A stream that IS
  resampling holds a few input bytes back waiting for more input, so a channel
  fed a 16 kHz sample against a 44.1 kHz device sat at 14 bytes queued for
  ever. `snd-wait` spun on it, and `snd-alloc` never saw that channel free
  again — after enough sounds every channel looks permanently busy.
- `ch-playing?` now asks the **output** side, which does reach zero. What the
  stream holds back is a fraction of a millisecond and is never heard.
- The first fix was to flush the stream after every `ch-put`, which also
  works — but flushing declares end-of-input, and SDL warns of a gap at the
  join, so it would have put a gap between consecutive tones. That is exactly
  the seamless sequencing `tone` has always had, and the reason channel 0 is
  reserved for it. Caught in review before it shipped; there is now a test
  asserting consecutive tones queue as one unbroken run.
- `ch-queued` is left meaning what it says — bytes put in, not yet converted —
  and documented as such rather than quietly redefined.
- The bytes a resampling stream holds back are **never converted and never
  heard**, so reporting the channel finished is accurate rather than early.
  Measured: a channel left with 8 bytes still shows 8 queued and 0 available
  half a second later. The amount is bounded by the resampler's window — about
  14 bytes, under half a millisecond — and the consequence, that a sound
  shorter than that is dropped entirely, is documented in `help channels`.
  Avoiding the drop would mean flushing after every sound, which costs an
  audible gap between consecutive sounds; losing a quarter of a millisecond
  does not.

### Added: 8, 24 and 32-bit WAV files

- `wavcore.fs` accepted only 16-bit PCM. Measured against a real GrandOrgue
  sample set, that read **406 of 13,529 files — 3%**. The rest were 24-bit
  (12,235) and 32-bit float (888): 16-bit is what game assets and TTS output
  use, not what anything professionally recorded uses.
- Now accepts 8, 16 and 32-bit integer and 32-bit float — every depth SDL has
  a format for, handed to the device untouched — plus 24-bit. **All 13,529
  load.**
- **24-bit is the only conversion, because SDL has no 24-bit format at all.**
  It is widened to 32-bit by shifting up 8, which is lossless and puts the
  sign bit where a 32-bit sample wants it without a sign test. Narrowing to 16
  would discard a third of every sample for no gain. Verified sample-for-sample
  against a reference decoder, negatives included.
- Bit depth does not imply float-ness — 32-bit files come both ways — so the
  format code decides, and `wav-float?` reports it. `wav-bits` reports the
  depth **as stored**, so a widened 24-bit file says 32.

### Added: OS threads — `thread` and `join`

- `require threads.fs` and a Forth word runs on a real OS thread, alongside the
  prompt:

      variable c
      : work  1000 0 do 1 c +! loop ;
      : go    ['] work thread drop join drop  c @ . ;
      go                \ 1000

- `thread ( xt -- t ior )` starts it; `join ( t -- result status )` waits, frees
  its stacks, and reports; `threads ( -- )` lists what is outstanding. The
  handle is the thread's context block rather than the raw pthread id, because
  `join` cannot find the stacks to free from an id alone.
- **`join` returns two values on purpose.** A worker throwing `35` and a join
  failing with `EDEADLK 35` are different events — one is your program's logic,
  the other a misuse of threads — and a single code could not tell them apart.
  `status` is on top: 0 means the join worked and `result` is the worker's throw
  code. Positive statuses are the system's `errno`, negative ones are ours.
- **`threads` lists the live workers** with `running`/`finished` and, once
  finished, the result waiting to be collected. A thread stays listed until you
  `join` it, so the listing doubles as the reclaim to-do list.
- **Joining twice no longer crashes.** A registry of live handles — linked
  through the context blocks, so nothing extra is allocated — lets `join`
  reject a spent handle with `-60` instead of reading freed memory.
- **Each worker gets its own data and return stacks**, so `depth` inside a
  worker starts at 0. This is the whole reason threads need assembly: handing a
  Forth xt straight to `pthread_create` does not crash, it runs with whatever
  DSP glibc's thread startup left in the register and silently writes Forth
  cells onto random memory — `depth` read -17590946912746 in a spike. A small
  per-arch trampoline sets up the thread's machine state first.
- **A worker that throws ends only itself.** The trampoline runs the word
  through `catch`, so an uncaught `throw` in a worker is a value you handle
  rather than a session you lose. `catch` works normally inside a worker too.
- Fixed as part of this: a `CATCH` frame also snapshots ten shared globals (the
  interpreter's input source and file-error context) which `THROW` writes back.
  A worker throwing while the prompt was parsing restored its stale snapshot
  over the prompt's input source, and the REPL re-parsed fragments of its own
  line. Workers now skip that snapshot entirely — they never interpret, so they
  have no input source to save. There is a regression test.
- **The rule: the prompt owns the dictionary.** Workers run already-compiled
  words — no `:`, `create`, interpret-time `s"`, `save` or `load`. Documented,
  not enforced. `help concurrency` covers it, and `docs/Threading.md` has the
  design.
- The trampoline is a C function as far as glibc's `start_thread` is concerned,
  so it saves and restores every callee-saved register — `RBX`/`RBP`/`R12`-`R15`
  on x86-64, `X19`-`X28` on ARM64. It clobbers DSP, HERE and LATEST itself, and
  glibc's thread teardown runs after it returns and expects them intact.
- A worker's block is laid out `[ data stack ][ return stack ][ context ]`, both
  stacks growing **down, away from the context**, so an overflowing worker
  cannot corrupt the thread id `join` needs. The trampoline keeps its return
  path in TLS for the same reason — in the context block it would have been
  writable by an overflow, turning a stack overflow into a wild jump.
- A **failed** `join` frees nothing: the thread may still be running, and its
  stacks are inside the block, so freeing there would unmap memory a live thread
  is executing on — a leak is recoverable, a use-after-free is not. The block
  leaks by design and the handle is spent; **a failed join must not be
  retried**, since the usual cause is another thread already joining, whose
  success frees the block. Give each handle one owner and join it exactly once
  — a successful join frees it.
- **A worker's stacks are fenced.** A `PROT_NONE` page sits below the data
  stack, between the two stacks, and above the return stack. Without them the
  two stacks were neighbors, and the failure was the quiet kind: a return
  stack that overflowed walked into the data stack, and a data stack popped
  past empty read the return stack — wrong answers, no crash, nothing to
  debug. Now either overrun dies at once. This needed no change to the fault
  path: the SIGSEGV handler only *recovers* faults inside the main thread's own
  guard pages, so a worker's fence fault falls through to the default handler.
- Not yet: channels for communication.

### Fixed: a compile-only word no longer lets the rest of the line run

- Using a compile-only word at the prompt printed `compile only` and then **kept
  interpreting the line**, so the real mistake was buried under whatever
  happened next:

      ['] dup 999 .
      compile only
      stack underflow          \ `dup` ran on an empty stack; 999 never printed

  Every other line error aborts the line. This one now does too, and it names
  the word:

      ['] dup 999 .
      compile only: [']

- The misdirection is not hypothetical. It cost real debugging time: `['] hi`
  reported `compile only` and then ran `hi`, whose output read exactly like the
  success of the thing being tested.
- Line errors now share one shape, `<why> <token>`, because the reporter prints
  a prefix the error site chooses rather than a hardcoded `? `. So `? nosuchword`
  and `compile only: ;` come out of the same code path, at the prompt and in
  `file.fs:12:` reports alike.
- `evaluate` brackets that wording the way it already brackets the input source.
  Without it, a nested `evaluate` — a whole interpret loop running inside one
  outer token — left its wording behind, and an error later in the same token
  reported as `compile only: mismatched-control-flow`.
- Known and unchanged: `evaluate` swallows the report either way — it returns
  the status to its caller and nothing prints it, which is equally true of an
  undefined word there. What is observable is that the offending line stops.

### Clearer help for `'` and `[']`

- `help '` did not mention that tick is `immediate`, so it reads as though it
  only works at the prompt. It works inside a definition too, compiling the xt
  as a literal — the same thing `[']` does.
- `help [']` called itself "the compile-time form of `'`", implying `'` was not.
  The real difference runs the other way: `[']` is the one with a restriction,
  being compile-only, while `'` is happy in both places. Use `'` unless you are
  writing code to port to other Forths, where `'` is not immediate.
- Both entries now say why there is no run-time tick (`'` resolves the name
  while compiling) and point at `parse-name find` for a name chosen at run time.

### Groundwork: BASE, sp0 and handler are now per-thread (TLS)

- First step toward concurrency (`docs/Threading.md`), and **nothing observable
  changes yet** — no threads are created. `base`, `sp0` and `handler` simply
  moved out of `.data` into thread-local storage, so that when worker threads
  do arrive, each one gets its own copy.
- Why those three: `depth` is computed as `(sp0 - DSP)/CELL`, so a worker
  measuring against the REPL's `sp0` would report nonsense; and `handler`, the
  head of the `catch` chain, would corrupt the REPL's chain if a worker spliced
  into it. `base` came along because it is free to do so — a worker switching
  to `hex` now cannot disturb the prompt.
- Mechanism is the **hardware thread pointer** — `%fs` on x86-64, `TPIDR_EL0`
  on ARM64 — so access stays a single instruction on x86 (`%fs:sp0@tpoff`) and
  a three-instruction `TLS_ADDR` macro on ARM64. No lock, no lookup, and glibc
  allocates each thread's copy inside `pthread_create`. The rejected
  alternatives were a reserved register (31 scratch uses of `%r14` to audit)
  and `pthread_getspecific` (a function call inside `depth`).
- A new thread's TLS block is initialized from `.tdata`, so a worker will start
  with `BASE` decimal and no live `CATCH` frame for free.
- This lifts one restriction the threading design had planned to ship with:
  `BASE` need not be read-only in workers. It does **not** yet make
  `catch`/`throw` safe in a worker — a `CATCH` frame also snapshots ten shared
  globals (the input source and file-error context) that `THROW` writes back,
  so a worker's throw would still clobber the line the REPL is parsing. Only
  the chain head moved. `docs/Threading.md` records the intended fix (skip the
  snapshot off the REPL thread) for step 1, where a trampoline makes it
  testable.
- The C unit-test harness needed `__thread` on its `extern base`/`extern sp0`
  declarations; without it the link fails on a TLS/non-TLS symbol mismatch.
### Added: float arguments in the FFI (`(ccallf)`, `>f32`)

- **The FFI could not call a C function that takes a float**, and three
  separate features had already been bent around that one gap:
  `SDL_SetAudioStreamGain(stream, float)`, sherpa-onnx's TTS entry point, and
  per-channel audio volume. Floats travel in their own register file
  (XMM0–7 / V0–V7), which `(ccall)` never touched.
- `(ccallf)` and `(ccallf>f)` take the integer arguments, then the float ones,
  then both counts. Grouping them costs nothing: each ABI fills its two
  register files independently of how the parameters interleave in the C
  prototype, so the groups still land where C expects them.
- `>f32 ( n d -- bits )` builds an IEEE-754 single from a ratio. **Forth still
  never holds a float** — a float argument is an opaque bit pattern in an
  ordinary cell. `>f32` is the only place the engine touches floating-point
  hardware, and a zero denominator gives `0` rather than an infinity.
- Verified against libm rather than by inspection, because exact functions turn
  a misplaced register into a wrong *number* instead of a crash: `fdimf` is
  asymmetric so it checks argument **order**, `fmaf` exercises three float
  registers at once, and `ldexpf` mixes an integer with a float. 7 tests on
  both architectures, each confirmed to fail when the corresponding register
  path is deliberately broken.
- `(ccall)` is untouched, so every existing binding is unaffected.

### Faster: `lshift` and `rshift` on x86-64

- **Shifting was twice the cost of multiplying**, which is backwards — a shift
  is the cheaper operation on every machine. `2 *` timed 0.199 s where
  `1 lshift` timed 0.314 s over the same 30 million calls.
- Cause: both shifts operated on the top-of-stack cell **in place in memory**
  with a variable count — `shlq %cl, (%r15)`. That form is disproportionately
  expensive on the Zen 4 test machine. They now load the cell into a register,
  shift it there, and store it back. One extra instruction, roughly half the
  time: `1 lshift` drops from 0.390 s to 0.184 s, level with `2 *` at 0.185 s.
- It is specifically the **variable count** that is slow, not the in-place
  memory write. Every other primitive that writes the stack cell directly —
  `+`, `-`, `and`, `or`, `xor`, `invert`, `negate`, `1+`, `1-`, and `2/`'s
  `sarq $1, (%r15)` with its immediate count — was measured and is already at
  the floor, costing nothing beyond its call. Nothing else needed changing.
- ARM64 was never affected: with no memory read-modify-write to reach for, it
  already loaded, shifted, and stored. The two architectures now match.
- `2*` is defined as `1 lshift`, so it gets the same speedup.
### Added: WAV decoding (`wavcore.fs`)

- **`wav-load` reads a `.wav` file into a sample handle**, with `wav-frames`,
  `wav-rate`, `wav-chans`, `wav-bytes`, `wav-data`, `wav-loop?`,
  `wav-loop-start`, `wav-loop-end` and `wav-free`. Documented in
  `help samples`.
- Accepts uncompressed **16-bit PCM, mono or stereo**. Anything else is
  refused *by name* through `wav-why` rather than mis-decoded into noise —
  a wrong bit depth otherwise plays as loud static.
- Chunks are walked properly, so a file carrying `LIST` or `fact` metadata
  before its audio loads correctly. Audio only begins at byte 44 in the
  simplest files, and assuming it is a common way to get this wrong.
- Loop points are read from the `smpl` chunk, and **validated**: a loop whose
  start is not before its end, or whose end is not inside the audio, is
  dropped rather than trusted, so `wav-loop?` true means the range is real.
  The end point is **inclusive** (the spec calls it the last sample played),
  so on an n-frame sample the largest legal end is `n-1` — an off-by-one here
  accepts `n` and reads one frame past the buffer on every loop. Caught in
  review; the original tests looped well inside the sample and never touched
  the boundary, which is why it survived them.
- A partial trailing frame is trimmed at load, so `wav-bytes` is always a
  whole number of frames.
- The file is read once and kept, with the sample pointing into that image
  rather than copying the audio out — one read, one file's worth of memory,
  and `wav-free` releases both blocks.
- **Requires nothing.** No FFI, no SDL. `require sound.fs` aborts on a machine
  without libSDL3, which includes the aarch64 QEMU run, so a decoder living
  inside `sound.fs` could not be tested on half our architectures. Split out,
  its 3 tests run on **both** arches while only playback skips.
- Test fixtures are built in Forth rather than committed as binaries, so the
  bytes under test are readable in `tests/test_integration.sh`. Each test was
  confirmed to fail when the parser is deliberately broken.

### Added: mixing sound channels

- **Sounds can now play at the same time.** The audio device holds
  `snd-channels` streams (default 16, ceiling 64), all bound to one logical
  device, and SDL mixes them — sounds on different channels overlap, sounds
  queued on one channel still play in sequence. There is no mixer code here;
  SDL does the mixing.
- New words: `tone-on`, `ch-put`, `snd-alloc`, `ch-playing?`, `ch-queued`,
  `ch-stop`, `snd-stop`, `ch-wait`, `ch-vol!`, `ch-vol@`, plus `snd-channels`,
  `snd-max-channels`, `tone-ch` and `snd-unity`. Documented in
  `help channels`; every one is a silent no-op with no device open, the same
  contract `tone` already had.
- **`tone` is unaffected.** It owns channel 0, so a run of plain tones plays
  back-to-back exactly as before — existing programs, including a siren built
  from consecutive tones, need no changes. `tone-on` is the opt-in overlap.
- `snd-alloc` hands out channels round-robin and **steals the least recently
  allocated** when all are busy: a program firing more sounds than it has
  channels loses its stalest sound rather than refusing the newest. Round-robin
  rather than lowest-free because a channel only counts as busy once audio is
  queued, so two allocations in a row would otherwise both return channel 1.
- Per-channel volume scales samples **as they are queued**, into a copy so
  shared sample data is never modified. Not `SDL_SetAudioStreamGain`, which
  takes a `float` — the FFI passes integers only.
- **Needed the plain device API.** `SDL_OpenAudioDeviceStream`, the one-call
  setup this used before, welds the device to the single stream it returns;
  binding a second fails with *"Cannot change stream bindings on device opened
  with SDL_OpenAudioDeviceStream"*. Nothing in the SDL3 header says so — it
  surfaces only as a runtime error. Now opens with `SDL_OpenAudioDevice` and
  binds each stream explicitly. Written up in `docs/Sound.md`.
- 7 tests via SDL's dummy audio driver, each confirmed to fail when the
  behavior it covers is deliberately broken — including a regression guard
  that bare `tone` still queues on the tone channel.

### Fixed: closing the window killed the sound

- **`sdl-close` tore down the audio device too**, so a game that opened both a
  window and a sound stream lost its audio the moment it closed the window —
  and did not find out until the next note, which wrote into freed memory and
  aborted inside SDL's own audio thread:

      __pthread_tpp_change_priority: Assertion `new_prio == -1 || ...' failed.
      Aborted (core dumped)

  Nothing in the message points at Forth, at `sdl-close`, or at the fact that
  the two calls were minutes apart. Found while adding sound to a game.
- Cause: `sdl-close` called **`SDL_Quit()`**, which ends *every* initialized
  subsystem, not the one `sdl-open` started. `sound.fs` had it right all along
  — `snd-close` quits only `SDL_INIT_AUDIO` — so the asymmetry was one-sided.
- **`tone`'s guard could not catch it.** It skips when `snd-stream` is zero,
  but `SDL_Quit()` frees the device behind `sound.fs`'s back and leaves the
  handle set, so the guard saw a live-looking stream. A dangling pointer is
  invisible to a null check, which is why this surfaced as a core dump rather
  than a Forth error.
- `sdl-close` now calls `SDL_QuitSubSystem(SDL_INIT_VIDEO)`, mirroring
  `sdl-open`'s init exactly. Quitting a subsystem that was never started is a
  no-op, so `sdl-close` is still safe to call when no window was opened — which
  is what an `on-stop` hook relies on. Dropping `SDL_Quit()` costs nothing:
  it releases global state at process exit, and exiting does that anyway.
- Two tests, both under the existing SDL gate but running for real against
  SDL's dummy video and audio drivers, so no display or sound card is needed:
  a window opened and closed around a live audio stream, then a note played;
  and the mirror, audio closed under a live window, then a pixel drawn and read
  back. The first one core-dumps against the old `sdl-close`.

### Added: `<=`, `>=`, `u<=`, `u>=`

- **The standard comparison set stops at `<` and `>`**, leaving you to write
  `> 0=` for less-or-equal. That is correct but wasteful: the compare already
  set the processor's flags, and `> 0=` discards the one it wanted, builds a
  flag in memory, then reads it back to invert it. Two calls, or three if you
  wrap it in a definition.
- Each new word is a **single primitive** — `forth_le` is `forth_less` with one
  condition code changed (`jg` for `jge` on x86, `CSETM LE` for `LT` on ARM64)
  — so `<=` costs exactly what `<` costs. Measured at 20×10^6 iterations, the
  comparison itself drops from ~3.0 ns to ~1.6 ns against inline `> 0=`, and
  from ~3.4 ns against a colon definition. Written up in `docs/Performance.md`.
- These are **extensions, not Forth 2012 CORE**, and are listed as such in
  `docs/Forth_Core_Words.md`. gforth provides the same four.
- 28 tests, both architectures, concentrated on the cases that separate a real
  implementation from a plausible one: equal operands, and the signed pair
  whose difference overflows a cell (`MAX MIN <=`), which is wrong for anything
  built on `-` and a sign test. Plus a differential sweep checking all four
  against the slow forms they replace across 49 value pairs spanning both
  signed and unsigned boundaries. Each was confirmed to fail when the
  corresponding primitive is deliberately broken.

### Documented: why there is no `not`

- A recurring question, now answered in `help comparison`. "Not" has two
  meanings that disagree on anything that isn't already a flag — `3 invert` is
  `-4`, a *true* flag, while `3 0=` is false. FORTH-83 spelled the bitwise one
  `NOT` and other systems spelled the logical one `NOT`, so the standard
  dropped the name and kept `INVERT` and `0=`, which say which they mean. We
  follow that, and now say so rather than looking merely incomplete.

### Fixed: an integration assertion could pass no matter what the code did

- `assert_output` matches by substring, and the captured output **includes the
  echoed input** — so any expectation that also appears in the input was green
  unconditionally. `'-1 1 <= .'` expecting `-1` would have passed against a
  completely broken `<=`.
- Added `assert_result`, which strips the echo (both the `> ` line and the
  `... ` continuations a multi-line input produces) before matching, and used
  it for the new comparison block. Found by deliberately breaking each new
  primitive and noticing which tests stayed green. Pre-existing tests are
  unaffected but have not been audited for the same hazard — filed in
  `docs/TODO.md`.

## v0.13.0 — 2026-07-30

### Fixed: unbalanced `CASE` arms compiled silently, and mixing `CASE` with `IF`/`DO`/`BEGIN` segfaulted
- **An extra `ENDOF` emitted wrong code without a word of complaint.** Branch
  targets were mis-resolved, so an arm ran another arm's body and the case
  value was never consumed — a `stack underflow` surfaced later, several steps
  from the cause. Found while working on a large program; pre-existing, not from
  the recent branches.
- **Closing a non-`CASE` construct with a `CASE` word crashed the process** —
  `: bad if 1 endcase ;` and friends segfaulted rather than aborting, so a file
  load took the session with it. Same for an `IF` opened inside an arm and
  closed out of order (`case 1 of if 2 endof then endcase`), which is the
  likeliest of these to be typed by accident.
- Cause: the `CASE` family pushed **untagged** values — a bare `0` sentinel and
  raw patch addresses — while every other control-flow word pushes an
  `(address, tag)` pair. `ENDOF` therefore couldn't tell its own pending branch
  from a previous arm's, and both `ENDOF` and `ENDCASE` could hand a *tag* to
  the patcher as an address (`if 1 endcase` wrote to address 1).
- Now tagged with three of its own — sentinel, pending-`OF`, pending-`ENDOF` —
  checked through the existing `mismatched-control-flow` machinery, with
  `ENDCASE`'s scan bounded so a missing `CASE` can't walk off the compile-time
  stack. Every malformed shape aborts cleanly on both architectures; correct
  code, including nesting either way, is unaffected. 12 tests.

### Fixed: a missing `;` at the end of a file wedged the session

- **A file that stops mid-definition is now a load error.** It used to load
  *successfully* — `forth_included` only reported errors raised per line, and
  "the file just stopped" is not one — so the caller was left compiling.
  Everything typed afterwards was swallowed into the unterminated word,
  **`bye` included**, which meant a session could only be escaped with Ctrl-D.
  The trigger is a missing `;` at the end of a file, about as ordinary a
  mistake as exists.
- The recovery already existed and already worked: a line error *inside* a
  definition resets STATE, drops the compile-time stack and rolls HERE and
  LATEST back. The quiet EOF simply never checked. It does now, and takes
  that same path — so an interactive session drops to a REPL that works, and
  a script exits non-zero like any other failing Unix utility.
- **The report names the unfinished word** — `game.fs: definition not closed:
  draw-ship (missing ;)` — rather than a line number, which at EOF points one
  line past the end of the file. In a long file the name is the question you
  actually have.
- **Only what the file itself left open counts.** A load can *begin* inside an
  open definition — `: foo [ include lib.fs ] 42 ;` — and that definition
  belongs to the caller. So the check compares against what was open when the
  load started (saved and restored around nested includes, like the source
  context already is): a hidden LATEST that differs from the inherited one
  means this file opened it, and a STATE that differs from the caller's means
  this file left it changed. STATE alone would not do even for the file's own
  definition, since `[` interprets inside an open one.
- Recovery is scoped the same way: STATE is restored to **what the caller
  had**, not blindly to zero, and the dictionary is rolled back only for a
  definition this file opened — a stray `]` has nothing to roll back and the
  saved rollback registers would be stale from an earlier `:`. An unclosed
  *nested* include reports and lets the outer load continue, matching how a
  line error in a nested file already behaves.
- What it deliberately does **not** touch: `saved_latest`/`saved_here`/
  `colon_dsp`, the rollback anchor. A nested file's `:` does overwrite it, so
  an outer file's rollback can restore the wrong point — but those are not
  per-definition snapshots, they are the *global fault-recovery anchor*, moved
  forward by every completed `;` on purpose ("a completed definition is a
  consistent recovery point"). Saving and restoring them per load rewinds that
  anchor past everything the load defined; with `colon_dsp` included it also
  rewinds across the `core.fs` load itself, so the next `abort` sets the data
  stack pointer to zero and the process dies. Tried, measured, reverted — the
  real defect is recorded in docs/TODO.md instead.

### A line that prints nothing keeps its ` ok` on the command line
- **Enter no longer prints a newline — one is *owed*, and the next write to
  stdout pays it.** So a silent line closes on the line you typed:

      > : foo 1 ;  ok
      > variable v  ok
      > 1 2 3 + + .
      6  ok

  Anything that prints still starts on a fresh line, because its first byte
  pays the debt. This changes exactly one case, the silent line — every line
  that produces output behaves precisely as before.
- "Silent" is broader than one-line definitions: `variable`/`constant`/
  `create`/`value`, `to`/`+to`, a successful `include`/`require`, lines that
  only push — **and the closing line of a multi-line definition**. A
  four-line definition now takes 4 screen lines; before yesterday's
  quiet-compile it took 9.
- The rule that keeps it safe: **` ok` is the only message allowed to append.
  Output, errors, and prompts all flush first.** Prompts matter — Enter on an
  empty line leaves a newline owed and the next prompt pays it, so prompts
  can't pile up sideways (`>  >  > `), which is what sank the inline-format
  experiment two days ago. Errors keep their own line, so nothing about error
  reporting or the lesson harness changes.
- Implementation is one flag in the platform layer, paid by `platform_emit`
  and by `platform_write_fd` **for stdout only** (a write to a *file* must not
  push a stray byte to the terminal), plus `platform_exit` so the shell prompt
  never lands on a half-finished line. Nothing changes about how you write
  Forth: no leading-`cr` convention, no display word needing special care.
### `key-enter`, `key-tab`, `key-backspace`
- **Three more SDL keycode constants.** The list in `sdl3.fs` was whatever
  `bounce.fs` needed — esc, space, q, arrows — so a game wanting Enter had to
  find `SDLK_RETURN` in the SDL headers and write `$0d`. Enter is about as
  common as Esc in a game loop; tab and backspace come along rather than be
  fetched one at a time later.
- **`help sdl3` now says the thing that was missing**: a printable key needs
  no constant at all, because SDL's keycode for it *is* its ASCII code —
  `[char] w` names the W key, and `key-q` was only `[char] q` spelled the long
  way. The arrows are what the list exists for: no ASCII value, so SDL puts
  them at `$4000004f` and up where you can only reach them by name.
- A test pins all nine against `SDL_keycode.h`, plus `key-q = char q`. A wrong
  keycode fails silently at run time — a key that simply never matches — so
  it is worth one assertion.

### Docs: storing into a `value` costs 2 ns, into a `variable` 28 ns

- **Measured, because it is expensive to rediscover and impossible to guess
  from first principles.** In a tight loop `1 +to n` beats `1 v !` by 12×,
  reproducibly. Reads are within a few percent of each other; only the write
  differs. `docs/Performance.md` has the table and the reasoning.
- The counterintuitive part is that the *fast* one is the bigger code. Both
  compile to three calls, and `to` emits 32 bytes against `v !`'s 24, because
  `to` inlines the address as a literal where a `variable` is a call.
- What differs is **where the store lands relative to code being executed**.
  `v !` calls `v`'s push-the-address stub and then writes the cell sitting
  immediately next to that stub — in a dictionary that is RWX with code and
  data interleaved, which is the pattern a CPU treats as self-modifying code
  and pays for with pipeline machine clears. Pointing the same store at a
  heap cell took 0.56 s to 0.21 s, most of the gap; it does not account for
  the remaining 4×, so the page says "well-supported" rather than settled.
- **This is now a performance argument for a TODO item that was filed as
  hygiene**: replacing `ld -N` (OMAGIC, every segment RWX) with `mprotect` on
  just the dictionary. Separating code from data pages is exactly what would
  remove the effect.
- The practical takeaway is narrow and stated as such. A hot per-frame scalar
  wants `value` + `to`, which is also the shape that cannot print an address
  by forgetting `@`; anything needing an address still wants a `variable`; and
  below a tight loop, 28 ns is nothing against a frame.

### No ` ok` while a definition is open
- **A multi-line definition no longer prints ` ok` after every line.** The
  `... ` continuation prompt already says "still compiling", so the ok was
  noise — and expensive noise: a four-line definition took nine lines of
  screen, five of them just ` ok`. Now one ok, when the definition closes.
  gforth solves the same problem by printing `compiled` instead, which costs
  it nothing because its marker sits on the input line.
- "Open" can't be judged from `STATE` alone (`[` interprets *inside* a
  definition), so the REPL also reads LATEST's hidden bit — the same test the
  Ctrl-D guard uses.

### Fixed: an aborted definition disabled Ctrl-D for the rest of the session
- **A typo inside a multi-line `:` left a half-built header as LATEST** with
  its hidden bit set. The per-line error-recovery snapshot points *at* that
  header rather than before it, so restoring it preserved the bit, and
  everything that asks "is a definition open?" answered yes forever after.
  Ctrl-D — which must not exit mid-definition — therefore did nothing for the
  rest of the session, silently. `cancel;` had the same effect.
- Every abort path now unlinks the abandoned header and reclaims its space:
  the undefined-word path, the unresolved-control-flow path, the compile
  abort, and an uncaught `throw` (which is where `abort` and `cancel;` land).
  Shared as `drop_partial_header` in core.s, a macro on ARM64 where the sites
  are reached mid-unwind and the link register isn't ours to clobber.
- Found by the ok-suppression above, which asks the same question and so
  inherited the same wrong answer — a second symptom of a bug that had been
  shipping silently.

### Docs: why BasicForth prompts, and why `cr` goes last
- `docs/Outer_Interpreter.md` now records the REPL-format decision: what the
  classic convention is (no prompt, ` ok` appended — a convention, not
  anything the standard requires), why we depart, the cost we accept, and the
  experiment where we tried the classic format and reverted it (multi-line
  displays began on the command line, bare Enter piled prompts sideways,
  errors landed where the lesson harness doesn't look).
- It also explains the coupling nobody writes down: **leading `cr` exists to
  escape the input line**, so it belongs to systems whose `ok` is inline. In
  code, trailing `cr` is normal everywhere — gforth's own library uses it
  ~290 times against 47. `help terminal`'s `cr` entry says so where someone
  typing `cr` will see it.

### `tutorial Printing` — make numbers look right
- **A lesson for output**, in two halves: placement (`.` and its trailing
  space, `cr`, `space`, `spaces`, `emit`, `.r` for columns, `u.0r` for a
  zero-padded clock) and format — pictured numeric output introduced one word
  at a time, `<# … #>` then `#s`, `hold`, `#`, `sign`, `holds`, building up to
  a `money` word that prints `$12.34` and `-$0.50`.
- Pictured output is the strangest thing a newcomer meets in Forth — a number
  assembled **right to left** — and it had only a reference page and a design
  doc, both written for someone who already knew what they were for. Thirteen
  short steps, no setup, every line typed at the prompt.
- Scoped against its neighbors rather than repeating them: text (`."`,
  `type`) stays in `tutorial Strings`, bases stay in `help numbers`, and this
  lesson spends one step on the base gotcha (`255 hex .` prints `FF`, and
  after `hex` the digits you *type* change meaning too).
- `help printing` and docs/Pictured_Numeric_Output.md now point at it.

### `:e` refuses a body that opens its own definition

- **`:e <name>` followed by `: <name> ... ;` no longer corrupts the module
  file.** `:e` already supplies the `:` and the name, but `: name ... ;` is
  the muscle memory for defining a word and is what hands reach for — and it
  used to be accepted, because at the prompt the *old* definition is still
  findable so the group compiles. The spliced file (`: val` then
  `: val 42 ;`) then could not be replayed: from a clean file the name is
  hidden inside its own unfinished definition, so the reload failed with
  `? val`, the word was gone, and neither `:e` nor `delete` could reach it —
  the only way out was to leave the session and hand-edit the file.
- The body's **first token** is now checked before the splice. The file is
  never written, the session is put back on the version still on disk, and the
  message says what to type instead. Only that leading position is judged, and
  deliberately so: a bare `:` token appears in plenty of valid bodies — quoted
  (`[char] :`), inside a string (`s" : " type`), or in a comment — and telling
  those apart would need a full comment/string lexer. A guard that blocks a
  legitimate edit would be worse than the corruption it prevents, so it only
  fires where a `:` can never be correct.
- Found by an interaction sweep, by making the mistake: the failing input was
  the first thing typed before reading the contract. Note the contrast with an
  ordinary typo (`:e beta alpha nosuchword + ;`), which was already caught
  before the splice with the file untouched — this was one specific hole where
  validation against the live session disagreed with what a replay would do.

### Docs: a dirty `:e` runs the module hooks twice, by design

- `help modules` now states it plainly: an unsaved session is saved before it
  is mutated (one reload) and then spliced (a second), so `on-stop`/`on-start`
  run two full cycles and a window is closed and reopened twice — the blink on
  the first edit after typing something new. Nothing leaks; each start is
  matched by a stop. Save first for a single cycle, and keep the hooks
  idempotent — acquire and release, not "reset the score".

### Fixed: a stray `;` at the prompt was accepted in silence
- **`;` is now compile-only**, like the six words it belongs with. `if`, `then`,
  `begin`, `loop`, `does>`, `recurse` and `exit` all report `compile only` when
  typed outside a definition; `;` alone returned quietly, so a typo at the end
  of a REPL line — `f DrawTimeBar s ;` — looked like it had worked.
- Reported, not fatal: the rest of the line still runs and the stack is
  untouched, the same as its siblings. Nothing was ever corrupted by the old
  behavior (the silent path deliberately did nothing, so no `ret` was compiled
  and `here` did not move) — the cost was only the missing message.
- It needed no new mechanism, just the `F_COMPILE_ONLY` flag the others carry:
  the outer interpreter already executes an immediate+compile-only word while
  compiling and rejects it while interpreting, and `postpone` already reads
  that flag combination. The assembly guard inside `;` stays as the backstop
  for `' ; execute`, which bypasses the interpreter's check.

### A second font: `font-vga-8x8.fs`
- **`require font-vga-8x8.fs`** gives a half-height alternative to Terminus:
  the IBM PC's 8×8 character-ROM face, the one 1980s machines put 24 lines of
  text on a screen with. Same `text`/`glyph`/`font-scale`; only `font-h`
  changes. It is public domain (Debian's console-setup copyright: "All console
  fonts are public domain by nature"), so unlike Terminus it carries no license
  obligation — the generated file says so in its header.
- **Both fonts load together and switch with a word** — `terminus-8x16` and
  `vga-8x8`. That is what the `fontcore.fs` engine split was for, now with a
  second font to prove it: a tall title and a short status line in one frame.
  Layout written as `row font-h *` follows the switch by itself.
- **`tools/psf2font.py` takes the cell height from the PSF header** instead of
  assuming 16, so any 8-pixel-wide console font converts, and it checks the
  height against the output filename (`font-vga-8x8.fs` from an 8×8 PSF, or it
  refuses). Licensing is no longer hard-coded to Terminus: each family has an
  entry giving its provenance, and a font with no entry is refused rather than
  shipped under the wrong header. Regenerating Terminus produces the identical
  file, byte for byte.
- **`>xy ( col row -- x y )`** in `fontcore.fs` turns a character cell into its
  pixel corner, so a panel is laid out as `0 19 >xy text` rather than in
  pixels. It multiplies by the cell `text` itself advances by — `font-scale`
  included, which is the part that is easy to get wrong by hand — so a layout
  written this way survives both a font switch and a scale change. It returns
  coordinates rather than moving anything, so it positions `fill-rect` and
  sprites on the text grid too. (The terminal's `at-xy`, which really does move
  a cursor, is unrelated and unchanged.)
- `help fonts` covers picking between the two; `tutorial Fonts` gains a step
  that loads the second font and switches back. That lesson's closing pointer
  at 2× headings said `stamp-scale` was "coming" — it shipped in the previous
  release, and now says so.
### `tutorial Modules` — the save/edit/reload loop, hands on
- **A lesson for the module workflow**, the part of BasicForth that had the
  most surface and no teaching material: `save`, `list`, `:e`, `delete`,
  `reload`, `uses`, `keep`, `on-start`/`booting?`, `new`. Fifteen short steps
  built around one score keeper the reader grows and saves as `score.fs`.
- It teaches the two ideas the reference pages state but never show: editing
  **mutates the file in place** (which is why callers rebuild, and why a plain
  `:` prints `redefined` instead), and a reload rebuilds your program from the
  file — so the program survives but what it was *holding* does not, which is
  what `keep` is for.
- Covered by `make run-lessons` from the moment it landed.

### `variable` starts at zero
- **A new variable now reads 0**, guaranteed every time its definition runs.
  `: VARIABLE create 1 cells allot ;` became `: VARIABLE create 0 , ;` — same
  one cell, same layout, but the cell is written rather than merely reserved.
- The bug this fixes is invisible in a fresh session and routine in the module
  workflow: `allot` hands back whatever the dictionary last held at that
  address, which is zeros on first use but **stale bytes after any
  rollback-and-replay** — `reload`, `:e`, `delete`, a `marker`. So a variable
  that read 0 before an edit could read `-116649486398485164` after one. Found
  while writing the Modules lesson, where a step printed exactly that.
- The standard leaves a new variable's contents undefined, so this is a
  promise BasicForth can make for free, and the one a reader coming from BASIC
  expects. gforth prints `0` for the same program.
- Regression test uses a `marker` rollback over dirtied space, since a fresh
  dictionary is zeros anyway and would pass either way.

### `+to` — add to a value
- **`+to ( n "name" -- )`** does what `count 1 + to count` did, without naming
  the value twice: `1 +to count`. Works identically at the prompt and compiled
  into a definition, loops included, and takes a negative `n` to subtract.
  An extension rather than Forth 2012, spelled as gforth spells it.
- It leans on `to` rather than duplicating it. `+to` parses the name only to
  *fetch* the current contents, rewinds `>in` to where the name began, and
  hands the store to `to` untouched — so every rejection is `to`'s own, word
  for word: a `variable` gives `v: not a value or deferred word`, an unknown
  name gives `? name`, and no name at all behaves like a bare `to`. Nothing is
  caught and re-reported, so there is no second message to keep in step.

### The optimizer path is deferred, with the conditions that would reopen it

- **The peephole inliner and the registerized loop are worth doing, and are
  not being done yet.** Both were open items under "Performance / Optimizer";
  the section is now closed deliberately rather than left to drift, because
  the base underneath them is still moving — eleven features landed in the
  week to 2026-07-25 and several interact (`delete` + `redefined` + `save`;
  `booting?` + `:e` + `reload`), each tested alone, the combinations unproven.
- The hazard is not lost time, it is **ambiguous debugging**: an optimizer
  that miscompiles surfaces as "this new feature is broken", and the hunt
  starts in the feature instead of the compiler. Optimizers want a stable,
  well-covered base underneath precisely so a regression says which layer
  moved.
- **Two conditions reopen it, and both must hold**: the interface has stopped
  changing shape, *and* a profile of a real program — a game, a control loop,
  not a microbenchmark — puts word dispatch among the top costs. `time`
  shipped for exactly that measurement. Every number in `docs/Performance.md`
  measures an empty loop, the one case where dispatch dominates because
  nothing else is happening; in a 60 fps frame it may not show up at all. If
  a real profile says dispatch is irrelevant the section should be *closed*,
  not built — a deferral that can only resolve toward "do it" is just a delay.
- **What reading the compiler turned up is preserved** so it need not be
  re-derived: the hook is exactly one site per architecture, the other 15
  `compile_call` uses are structural, and `see`/redefinition semantics are
  untouched — so the change is structurally small and the risk is all in the
  bytes. A curated candidate table duplicates definitions and drifts silently
  into miscompilation; `lit` cannot be inlined at all, since it reads its
  operand relative to its return address; scanning for the terminating `ret`
  is safe on ARM64 but not on x86, where `0xC3` occurs inside other
  instructions. It also costs `dis` its named call annotation, which the
  Machine-Code lesson teaches from — a real price, not a cosmetic one.
- The registerized loop is marked as the one to do first when the path
  reopens: local to one construct, no machine-code copying, no candidate
  table, `dis` annotation untouched.

### Lessons are tested now — `make run-lessons`
- **`tests/test_lessons.py` replays every lesson** in `docs/Tutorial/` the way
  a reader walks it: one session per lesson, steps in order, state carrying
  from step to step, failing on any error the lesson did not set out to teach.
  Executable documentation was previously unchecked — a shipped feature could
  change under a lesson and leave it quietly wrong. It also runs every
  `examples/*.fs` to completion, since a lesson that points at a demo is only
  as good as the demo.
- Steps that cannot finish on a pipe (four in Chase that launch the playable
  game, one in Graphics that starts the bounce demo) are skipped **with a
  printed reason**, so coverage can never shrink silently; errors a lesson
  deliberately teaches (`greet: uninitialized deferred word`, `dis nosuchword`)
  are listed per lesson rather than blanket-ignored. Lessons needing libSDL3
  SKIP under QEMU or on a host without it, the same rule the integration
  suite already applies — detected from the FFI's own failure message, so a
  lesson that starts using SDL is covered without editing the harness.
- Found by the first full run: two blocks in Chase that read as typeable but
  are design sketches — typing the second gave `stack underflow` from `erase`,
  a real core word. Both are now comments, the convention the lesson itself
  adopts a few steps later. The Graphics lesson's closing pointer at
  `bounce.fs` now says where the demo lives, and `help files` documents the
  search order (current directory first, then `BASICFORTH_PATH` in order) —
  previously no help topic said where a file is looked up.

### Fixed: the test suites depended on a file that isn't in the repo

- **`make run-integration` and `make run-pty` now pass in a bare shell.**
  Both harnesses drove the binary with whatever environment the caller had,
  so tests whose fixtures `require` a library — the fonts, three of `list`'s
  new cases, some `dis`/`shellutil` cases — resolved only because a sourced
  `setup.sh` had exported `BASICFORTH_PATH`. That file is a local
  convenience, so a fresh clone or a CI runner saw 14 failures with no
  obvious cause. Each harness now sets the library path from **its own
  location**, which is where the truth already lived: `run_forth` for every
  pipe test, `REPO_ROOT` in the PTY harness (matching how it already handled
  `BASICFORTH_DOCS`), and the three `TMPDIR` cases that bypass `run_forth`.
  A test that wants a different path still sets its own, which wins.
- One of them was a **false pass**: "dis cleans up its temp file" asserted an
  empty temp dir, and in a bare environment `disasm.fs` never loaded, so
  nothing ran, so nothing was left behind, so it passed. It now runs `dis`.
- **A tracked `setup.sh` at the top of the tree** (`. ./setup.sh`) derives
  `BASICFORTH_HOME` from its own path, so one file serves every clone and
  every `git worktree` — no more hand-edited per-tree copies, and sourcing
  the wrong one can't point the library search at a different checkout. It
  stays a convenience for interactive work; nothing in the test path needs
  it. Sourcing works in bash, zsh, and a plain POSIX `sh` — the last cannot
  show a script its own path, so it falls back to the working directory and
  says so plainly when that isn't a checkout, rather than exporting a wrong
  root. The `basicforth` it puts on `PATH` is **this machine's build**,
  chosen by the same `uname -m` test the Makefile uses, so the ARM64 board
  gets `src/arch/arm64` instead of a nonexistent x86 directory.

### `booting?` — a module can launch itself once and still be edited
- **`booting? ( -- flag )`**, asked inside `on-start`, says whether this load is
  *starting* the program or starting it *over*. So a module can launch itself on
  a real start without relaunching every time you edit it:

      : on-start
          booting? if  play  then       \ launch, but only on a real start
          320 180 sdl-open ;            \ reopen the window every time

  Before this there was no way to tell: `basicforth invaders.fs` starting the
  game meant every `:e` re-ran it — twice, since a `:e` on an unsaved module
  reloads once to save and once to splice. Quit the game, edit a word, try
  again with `play`; the rebuild no longer drags you into a fresh game, and the
  window survives it.
- True at startup and for `load`, false for `reload`, `edit`, `:e` and
  `delete`. `load` counts as a start because it is the same act as
  `basicforth <file>`, one session later — which also makes `load game.fs` the
  way to test the boot path without leaving the REPL.
- `on-start` stays `( -- )`: the hook *asks* rather than being handed an
  argument, so a module that does not care is unaffected and nothing is left on
  the stack for it to trip over.

### `time <word>` — benchmarking at the prompt

- **`time <name>`** runs a word and prints the wall clock it took, as
  seconds with three decimals (`time bench` → `0.419 s`). It is a
  transparent wrapper: the data stack going in is untouched, so a word that
  takes arguments works (`50000000 time spin`), and anything the word
  leaves is still there afterwards — the start timestamp rides on the
  return stack for exactly that reason. Resolution is `ms@`'s millisecond
  tick, so sub-millisecond words read `0.000 s`; measuring one operation
  means running it a few million times anyway, and then the tick is far
  below the noise.
- The duration prints in **decimal whatever `BASE` is** — `.r` and `u.0r`
  both follow `BASE`, and 250 ms reading as `0.0FA s` in hex is a
  misreading waiting to happen — and `BASE` is restored afterwards, so a
  word that deliberately changes it still does.
- Pure Forth in `core.fs` (`ms@` + `find` + `execute`), so both
  architectures get it with no new primitive.

### Docs: `docs/Performance.md` — measured speed, and the code behind it

- The count-to-a-billion benchmark written up honestly: a cross-system
  table (C++ `-O0`, gforth/gforth-fast, Python), the annotated `dis`
  listings for all three loop shapes, and a body-word scaling series
  measured against gforth-fast. Two things it establishes — **`do`/`loop`
  compiles with zero calls per iteration**, which is why an empty counted
  loop runs at unoptimized-C speed and 2.5× gforth-fast; and **each word in
  a hot body costs 0.84 ns against gforth-fast's 0.45**, because our
  dispatch is a plain `call` into a primitive that read-modify-writes a
  memory stack. Those cross over between one and two body words, so the
  page says plainly where we lose and links the planned inliner that would
  fix it.
- The `-O2` C++ comparison is called out rather than quietly used: the
  optimizer proves the loop's result and deletes it, so the fair reference
  is unoptimized C compiling the loop you actually wrote.
- A Manual section ("How Fast Is It") and a `time` entry under `help
  tools` make the whole story reachable from inside the system.

### Fixed: a `require`/`include` cycle blew the data stack
- **A file that loads itself now stops instead of recursing.** The load-once
  sentinel is recorded only *after* a file finishes — deliberately, so a failed
  load stays retryable — which left a file that requires itself matching
  nothing on the way back in, recursing until the data stack hit its guard page
  (`stack overflow`). `include`/`require` now also track what is *currently*
  loading and skip a file already in progress, so a self-require and a ring of
  mutually-requiring libraries both settle after one pass.
- Easier to hit than it sounds: the search starts in the current directory, so
  a user module named `font.fs` shadowed the library and required itself. The
  skip reports itself — `require: font.fs is already loading — skipped` — since
  the library's words are then missing, and silence would surface only as an
  unexplained `? name` wherever the first one is used.
- **A startup file that requires itself no longer runs twice.** `main.s` loads
  the command-line file by calling the assembly `INCLUDED` directly, so that
  load was invisible to the guard and the file's body — every definition, and
  every error in it — executed a second time. A new internal primitive
  `(cur-src)` exposes the source-id the interpreter is currently reading, which
  is enough to put that load on the list too.
- A load nested deeper than the tracking buffer holds now reports
  `require: loads nested too deep` rather than overflowing, and neither a
  cannot-open error nor an error inside the file leaves a file stuck marked as
  loading.

### `list` shows your whole program, unsaved lines included
- **`list` now pages the capture log instead of the module file.** The log is
  the file image — the text loaded from disk plus every line captured since —
  so a word defined seconds ago lists like one read from the file. The
  `(unsaved changes - save to include them)` caveat is gone: there is nothing
  left for it to warn about. Found walking the Arrays lesson, where a word
  defined at the prompt was simply missing from `list`.
- **A scratch session can `list`.** With no current file the old `list`
  refused; the log accumulates from boot (that is what a bare `save <name>`
  writes), so now you can list a program before you have ever saved it — the
  way BASIC lists before `SAVE`. Only an empty log has nothing to show:
  `nothing to list — define a word, or load <name>`.
- New pager entry point `(page-mem) ( c-addr u -- )` beside `page-file`: the
  same screenful-at-a-time loop and `q`, over a block of memory. It types
  slices in place, so listed lines are no longer capped at the 256-byte
  `(pg-buf)` the file path copies through. The pause is terminal-only, so
  the PTY suite covers it (pause, `q`, prompt still live).
- **Fixed: a module file with no trailing newline lost a line.** Seeding ran
  its last line together with the first line captured this session — visible
  in `list`, and *written that way* by `save` (`: tail 2 ;: extra 5 ;`, one
  unparseable line). `(seed-log)` now tops up the missing newline; the log is
  line-structured by contract.

### Ctrl-D exits the REPL — through the save-first guard
- **Ctrl-D on an empty line ends the session**, the exit every shell-trained
  hand expects. It submits `bye` (echoed, like bash's `exit`), so it gets
  identical semantics to typing it: with unsaved work the dirty guard asks
  `save first? (y/n)` — `y` saves, `n` discards, any other key cancels back
  to the prompt. Mid-line it is ignored, and while a definition is open
  too: continuation text compiles, so a stuffed `bye` would not run. "Open"
  is judged by the definition's hidden header, not STATE alone, so `[ ... ]`
  inside a definition doesn't open an escape hatch. Terminal-only by
  construction (pipes never reach the line editor; scripts keep the
  never-block policy).

### `delete <name>` — remove a definition from the module file
- **`delete <name>`** splices `<name>`'s newest definition out of the current
  module file and reloads — `:e` with nothing as the replacement — and prints
  `deleted name`. It completes the `redefined name` warning's story: deleting
  the redefinition you regret **resurrects the previous definition** (the
  reload replays what the file still holds).
- No dictionary surgery: under subroutine-threaded code callers hold compiled
  call addresses, so removal is file-level and the reload rebuilds the world.
  A word that *called* the deleted one fails its replay line with an honest
  `? name` — the dependency surfaces instead of dangling. The name follows
  BASIC's `DELETE`; classic `FORGET`'s everything-after semantics (dropped by
  Forth 2012) was considered and rejected.
- Guards match the `edit` family: unknown word, primitives, a word not in the
  module file, no current file. A dirty session auto-saves first, so `delete`
  right after a redefinition does what you mean.

### Scalable sprites and text: `stamp-scale` and `font-scale`
- **`stamp-scale ( color src x y w h n -- )`** draws a 1-bit sprite with each
  set bit blown up to an `n`×`n` block, so a small sprite or a glyph can be
  magnified without re-authoring the art. Each block is one `fill-rect` burst,
  not `n`×`n` separate pixel plots, so large magnifications stay cheap; `n` of 1
  (or less) is exactly `stamp`, so it is a drop-in that costs nothing at 1×.
  Transparency, MSB-first bit order, `ceil(w/8)` stride and edge clipping all
  behave as in `stamp`.
- **Text magnification is a sticky `font-scale` value** (default 1, the
  `sdl-scale` idiom), not a new word: `text` and `glyph` read it, so their
  stack signatures are unchanged and existing code keeps working. The pen
  advance scales too, so scaled text never overlaps. Integer scales only —
  fractional-nearest is lumpy and fractional-smooth fights the crisp bitmap
  look; whole-screen zoom belongs at `sdl-scale`, and the two compose (a 3×
  font in a 2× window is 6× on screen).
- **Fonts are now an engine plus data.** The drawing words —
  `text`/`glyph`/`>glyph`/`font-scale`/`font-w`/`font-h` — moved into a shared
  engine `fontcore.fs` that draws a *current font*, so a font file no longer
  carries its own copy of them. A font data file (`font-terminus-8x16.fs`) is
  now just its glyph table plus a selector word (`terminus-8x16`) that registers
  itself with **`font! ( data w h -- )`** and is called on load. Several fonts
  can be loaded at once and switched between with the selector word, and `font!`
  derives the row stride from the width, so a font wider than 8 px works.
  `tools/psf2font.py` emits this data-plus-selector form. `font-w`/`font-h`
  became `value`s tracking the current font (same read behavior).

### Text on the framebuffer: `require font-terminus-8x16.fs`
- **`text ( color c-addr u x y -- )`** draws a string on the graphics surface,
  and **`glyph ( color ch x y -- )`** one character. A glyph is a 1-bit sprite
  and the color is chosen at draw time, so `text` is a thin loop over `stamp`
  (see the Bitmaps lesson): 0-bits are transparent, everything clips off the
  edges, and the same string is any color you pass. Fixed-width 8×16, so
  layout is arithmetic — column `c`, row `r` is `c font-w *  r font-h *`. A
  newline (10) wraps to the start column and drops `font-h`; a carriage
  return (13) is ignored. Also `>glyph ( ch -- addr )` for a glyph's bitmap
  and the cell-size constants `font-w`/`font-h`.
- **The font is Terminus 8×16, full CP437** — printable ASCII plus
  box-drawing, block shading and accented letters. It ships as generated
  BasicForth source (`src/forth/font-terminus-8x16.fs`), so no build-time step
  is needed; `tools/psf2font.py` regenerates it from a PSF console font. The
  glyph data is derived from Terminus Font under the SIL Open Font License 1.1
  (`fonts/OFL.txt`) — the first non-GPL artifact in the tree, kept clearly
  scoped: the file's header dual-licenses by content (GPL code, OFL data) and
  marks it a Modified Version (format changed, a few block glyphs synthesized).
- **The file name carries the font family and size** — `font-terminus-8x16.fs`
  — so a second font is just another file (`font-<family>-<size>.fs`), and it
  does not shadow a user module named `font.fs`. ("Terminus" as a filename
  credits the source, as Debian's own `*Terminus*.psf` packaging does; the
  Reserved Font Name governs the presented font name, not the file.)
- **`tutorial Fonts`** — nine steps building a score display and a box-framed
  panel, showing that a letter is just a `stamp` and that fixed-width layout
  is multiplication.
- Named `glyph`, not `char`: `char ( "name" -- c )` is the standard word you
  use to *get* a character code to pass in.

### Startup banner and `license`
- **The interactive banner is three lines**, following the convention GPL
  programs use (and gforth's shape), but spending the third line on what to
  type next rather than on more legal text:

      *** BasicForth v0.12.0 (Linux/x86-64) ***
      Copyright (C) 2026 Brandon Blodget.  No warranty; type `license'.
      Type `help' for the manual, `tutorials' to learn, `bye' to exit.

  `bye` is the least useful word to advertise on its own — BasicForth has a
  built-in manual and seven interactive lessons that a newcomer is far better
  off meeting first — so `help` and `tutorials` lead and `bye` comes last.
- **`license` ( -- )** — print the copyright and warranty notice, as line 2
  invites. Built into the binary rather than read from the `LICENSE` file: an
  installed copy has no source tree to look in, and a banner that names a word
  must not be able to fail.
- **`basicforth -v` is unchanged and still exactly one line.** The two new
  lines live in `main.s` rather than the generated `version.inc`, so scripts
  parsing `-v` see what they always did; a test now pins the line count. The
  `version` word likewise prints the one line, not the banner.
- The banner remains gated on stdout being a terminal and is printed after
  `core.fs` and any command-line file load, so piped and scripted runs are
  untouched — which is also why its three lines are covered by the PTY suite
  rather than the pipe suite.

## v0.12.0 — 2026-07-22

### Zero-padded numeric output
- **`u.0r` ( u width -- )** — `u.r` with zeros for padding, so a value whose
  width is part of its meaning keeps it: `hex FF00 6 u.0r` prints `00FF00`
  rather than `FF00`, and a column of colors lines up. It follows `base` and
  leaves it alone — no save/restore — which is what lets one word serve both
  `$RRGGBB` colors and 8-bit bitmap rows. A number wider than the field
  prints in full, as with `u.r`.
- Reading a bitmap row needs the `#` prefix: `binary inv c@ 8 u.0r` cannot
  work, because in base 2 the *width* literal `8` has no reading. `#8` forces
  decimal. That disposed of the `.hex`/`.bits` wrappers this looked like it
  needed — they would have hidden two things the lessons already teach.

### Redefinition warning
- **Defining a name that already exists now prints `redefined foo`**
  (gforth's text) — every defining word (`:`, `create`, `variable`,
  `constant`, `defer`, …; they share one header path), but only for
  definitions typed at the prompt: startup, `include`/`require`, and
  module reloads redefine silently on purpose, and the gate runs before
  the dictionary scan so file loads pay nothing. `redo foo` confirms
  itself with `redefined foo` — that's its whole job — while `:e foo`
  stays quiet: it *requires* the word to exist, so the note would be
  pure noise (a one-shot internal flag skips it). Both architectures.

### Help browser: 2,500x fewer syscalls
- **The docs browser reads files through a buffered line reader.** `read-line`
  deliberately does one `read()` syscall per byte (stateless, safe on pipes);
  fine for a line, brutal for `help <word>`, which scans the whole reference
  corpus — one lookup cost ~546,000 syscalls. The pager, `help`, `apropos`,
  tutorial titles and the tutorial runner now share a 4 KB-chunk reader
  (`(bl-line)`), dropping that to ~213 reads; `help allot` sys time fell from
  134 ms to 2 ms. `read-line` itself is unchanged — its documented
  stateless contract still holds everywhere else (pipes, user fds).
- **The arm64 PTY suite is green under qemu (22/22, was 18/22).** The four
  markdown-rendering failures were the harness draining a fixed 0.7 s after
  `help allot`, which under emulation takes ~10 s of CPU (the scan itself,
  not syscalls — qemu executes the per-character Forth loop slowly). The
  harness now queues a sentinel line behind the command and reads until its
  output appears, so the step is deterministic at any host speed.

### `save` keeps data laid down after a `create`
- **Fixed silent data loss.** Capture logged a line only when `latest` moved
  forward, so `create tbl` was recorded and the rows of `,` / `c,` / `l,`
  that filled it were not. `save` wrote a bare `create`, `list` showed a bare
  `create`, and the reloaded word pointed at whatever bytes happened to
  follow — no error, no warning, wrong data. Found when a saved Sprites
  session came back with the art missing.
- A line that moves **`here`** forward is now logged too: filling the
  dictionary changes the program, so a faithful replay needs it. The line
  gets no `see` record, since it defines nothing. Both tests stay `u>`, so
  rollbacks (`marker`, `-session`) are still excluded, and a line that moves
  neither pointer is still dropped — which is what keeps a module file from
  becoming a transcript.
- The rule was chosen **by measurement, not guesswork**: every ordinary
  transient leaves `here` unmoved — `.s`, `words`, `see`, `.module`, `type`,
  `.`, `help`, `apropos`, `pwd`, `ls`, `dis`, and critically
  `save`/`list`/`reload`/`-session`, so the module verbs cannot write
  themselves into the file. Only `require`/`include` (which also move
  `latest`, so were already captured) and `align` move it. The narrower
  "only while a `create` is the newest header" rule was rejected as more
  fragile — `variable` is `create`+`allot` — and it would drop a meaningful
  `allot` after a colon definition.
- **`keep` now has a clear boundary**: it covers lines that move *neither*
  pointer — `320 180 sdl-open`, `1000 hi-score !`. Its docs and examples were
  rewritten accordingly.
- Two tests that asserted the old behavior were **inverted, not worked
  around**: the integration test requiring a bare `100 allot` to be absent
  (it is dictionary state and belongs in the file), and the PTY block that
  deliberately pinned the drop-the-rows bug.

### `dis` stage 2: idiom-aware listings
- **Listings stay truthful through literals and strings.** The dictionary
  path now scans a word for the compiler's two inline-data idioms before
  decoding — `call lit` plus an 8-byte value, and the `s"`/`."` runtime plus
  length plus characters (4-aligned on ARM64). Code spans go to objdump; data
  spans print synthetically with the hex column kept: `\ literal: 5`,
  `\ s" hi there"`, and an xt-valued literal named as `\ xt: dup`. x86's
  variable-width decoder no longer loses the `ret` after a literal, and ARM64
  shows no more `udf` lines.
- **Idiom addresses are self-calibrated at load** — two `:noname` probes are
  compiled and their call targets read back out of their own bytes, so
  nothing depends on internal symbol names. If calibration fails the
  addresses stay 0, nothing matches, and the scanner degrades cleanly to the
  stage-1 whole-range listing.

### Help polish
- **`help <word>` names the topic page each entry came from.** Every page's
  group of entries now opens with a bold `<Topic>:` header — `help allocate`
  starts with `Memory:`, which is also where the related words live
  (`help memory`). One header per page: `help begin` shows a single
  `Loops:` label over all three loop forms, while a word documented on two
  pages gets each group labeled. Piped output stays escape-free as always.

### Machine-Code lesson
- **`tutorial Machine-Code`** — twelve steps on reading what your words
  compile to: subroutine-threaded code (a call per word, `ret` for `;`),
  inside a primitive, user words called exactly like built-ins, the
  literal-in-the-code-stream desync, `if` compiling to test-and-branch, the
  `create` stub and how `does>` patches it (nops on x86-64, the `ret`
  overwritten with a branch on ARM64), and reading `forth_catch` with
  objdump's named globals. Output is described in prose rather than
  `\` comments, since dictionary addresses vary per session and build; every
  code line is validated on both architectures.

### Module lifecycle: `keep`, `on-start`/`on-stop`
- **`on-start` / `on-stop`** — names a module may define, called around its
  own teardown and rebuild. A reload replays the file, so anything the file
  *builds* comes back; but a resource the module was *holding* — an SDL
  window, an audio stream, a fileid — was stranded, its handle zeroed by the
  rollback while the resource lived on. `on-stop` runs **before** the
  rollback, while the handles are still valid, so no orphan is made. One hook
  point covers everything: `-session`, the chokepoint every rollback goes
  through (`reload`, `load`, `new`, `:e`, `edit`). `on-start` runs at the end
  of `(open-module)` *and* of `(session-init)` — the startup file loads
  before that boot hook, so without the second call a fresh
  `basicforth game.fs` would not open the window a reload does.
- Hook errors are **caught and reported, never fatal**: a broken hook must
  not leave you with neither the old module nor the new. A flag held for the
  hook's dynamic extent stops a hook that reloads from recursing.
- **`keep` ( -- )** — put *this* line into the module even though it defined
  nothing, for setup that capture cannot see. It acts only when `source-id`
  is 0, which is what makes the saved token safe to replay: reloaded from the
  file it is inert, so nothing has to strip it out and re-saving stays
  byte-identical.
- **`sdl-title` ( c-addr u -- )** — name the window, before or after
  `sdl-open` (SDL retitles a live window). It gets its own static buffer
  rather than a `>z` result: SDL only borrows the pointer, and that scratch is
  reused. Sticky across `sdl-close`, like `sdl-scale`; over-long names
  truncate rather than abort.
- Fixed: `find` leaves `( c-addr u 0 )` on failure — it *keeps* the name — but
  Interpreter.md documented a flat `( c-addr u -- xt n )` and its own example
  leaked a cell. The entry, the example, and the third flag value (`2` =
  immediate and compile-only) are all corrected.

### `dis` — read what your words compile to
- **`require disasm.fs` gives `dis <name>`.** Colon words are dumped from the
  dictionary (bounded by the header's CodeLen field) and decoded with
  `objdump -D -b binary`, every call target reverse-looked-up through `latest`
  and annotated with the word's name. Primitives are listed from the
  unstripped binary via `--start-address`, bounded by symbol. The binary is
  found via `argv[0]` and its architecture read from the ELF `e_machine`, so
  `dis` decodes correctly under qemu user-mode emulation too.
- **`shellutil.fs`** — the shell plumbing, require-able on its own: a
  bounds-checked command builder that single-quote escapes every interpolated
  path, pipe capture, and a guarded `mktemp` pattern (mode 0600, unpredictable
  name; the child shell removes its own file when the path exceeds our
  buffers, so an overlong `TMPDIR` cannot leak). Overflowed commands refuse to
  run and `mktemp` stems are validated against shell syntax — both
  regression-tested with harmless canaries.

### Binary sprites
- **`tutorial Bitmaps`** — the fifth topic lesson (19 steps): one bit per
  pixel with the color chosen at draw time, art typed first as `%` binary
  rows and then with `row,` strings, the same-shape-six-colors payoff that
  full-color sprites can't do, free transparency, rows wider than 8, the 32x
  size win, two-frame animation, a colored marching row, and an honest
  `stamp` vs `blit` comparison. It's also the first lesson to keep a session:
  `save bitmaps.fs` early, `save`/`list` at the end to see the whole thing,
  and a closing `:e` showing art mutated *in place* rather than appended.
- **`row,` ( c-addr u -- )** — compile a row of bitmap art from a string, so
  the source looks like the picture: `s" ..####.." row,` compiles exactly the
  byte `%00111100 c,` would. `.`, space and `0` leave a pixel clear; anything
  else (`#`, `*`, `X`, `1`) sets it. A row of `u` characters compiles
  `ceil(u/8)` bytes with a partial last byte left-aligned.
- Fixed: the Graphics lesson told readers to expect a `redefined scene`
  message. BasicForth prints no such message — `:` redefines silently. (Added
  as a TODO: it arguably *should* say something.)
- **`stamp` ( color src x y w h -- )** — draw a **1-bit** sprite in a color
  supplied at draw time, so one shape can be drawn in any color; 1-bits are
  painted, 0-bits are transparent. This is the TI-99/4A model, where a sprite
  is a bit pattern with a separate color attribute (TurboForth exposes it as
  `SPRITE`/`SPRCOL`/`SPRPAT`).
- Bits are **most significant first**, rows in reading order, stride
  `ceil(w/8)`; bits past `w` in a row's last byte are ignored. Combined with
  `%` binary literals and `c,`, that puts the graph paper straight in the
  source — `%00111100 c,` *is* the row it draws — with no new defining syntax.
- A binary sprite is **32x smaller** than the same art in full color (a 16x16
  is 32 bytes against 1024), so art can live in the dictionary instead of
  needing `allocate`. Use `blit`/`blit-key` for multi-color sprites, `stamp`
  when a solid color will do.
- No per-sprite scale for now: `sdl-scale` already provides the chunky look,
  and a second composing scale is easy to add later as a defaulted `value`
  if font work wants big and small text (recorded in TODO.md).

### Exceptions: `catch` / `throw`
- **The Forth 2012 exception wordset**, both architectures. `catch
  ( xt -- 0 | n )` and `throw ( n -- )` as primitives with a handler chain on
  the return stack; frames snapshot the input-source spec and file error
  context, so a `throw` across `evaluate`/`included` restores the interpreter,
  as the standard requires. `abort` is now `-1 throw` and `abort"` prints then
  throws `-2`, so every existing guard is catchable; uncaught behavior is
  unchanged (`-1`/`-2` silent, other codes report `uncaught exception: n`).
- Handler staleness is handled at each exit: the REPL clears per line
  (covering fault recovery and a full dictionary), `quit` and the uncaught
  reset clear directly, and the compile-error longjmp unlinks only frames
  inside the abandoned region.
- **`tutorial Exceptions`** — twelve steps, output-validated.
- Fixed en route, found while live-testing the lesson: tick of an undefined
  word silently pushed 0, and `catch`/`execute` then jumped through it — a
  segfault, pre-existing on main. Tick now errors `? name` in both modes.

### Sprites lesson
- **`tutorial Sprites`** — the fourth topic lesson (14 steps), the sequel to
  `tutorial Graphics`: a sprite is just packed 32-bpp pixels, `grab` copies
  one off the live frame (inside the sandwich — the only moment there's
  anything to copy), `blit` stamps it, hand-typed art with `l,`, the
  opaque-box problem and `blit-key` transparency, free clipping at the edges,
  two-frame animation, motion, and a marching row of aliens.
- **`l,` ( color -- )** in `graphics.fs` — compile one pixel into the
  dictionary, the 32-bit counterpart of `,` (a pixel is 4 bytes, a cell is 8,
  so `,` would leave a gap between every pixel). Lets sprite art be typed as
  a `create` table with one row of pixels per source line. It leaves the
  dictionary 4-byte rather than cell aligned, which is harmless — the next
  definition aligns itself (verified on both architectures).
- **Fixed: `help grab` rendered "(wh4 bytes)".** A bare intraword `*` in help
  prose is emphasis, not multiplication — `w*h*4` becomes `w<i>h</i>4` and a
  lone `w*4` italicizes the rest of the line. This is correct CommonMark (and
  GitHub renders the file the same way); the source was wrong. Four spots in
  `Graphics.md` are now backticked, and a new integration lint fails on any
  unbackticked intraword `*` in help prose, so it can't creep back.
- **The lesson's art tables are built in a colon word** (`: inv-art … ;` then
  `create inv inv-art`) rather than as rows of `l,` after a bare `create`.
  The capture log only records a line that moved LATEST forward, so the bare
  form saves as `create inv` with the art silently dropped — a reload gets a
  sprite pointing at whatever dictionary bytes follow. A multi-line `:` is
  captured as one group, so the word form round-trips; the lesson explains
  why, a PTY test pins it, and the underlying gap is filed in TODO.md.
- **Fixed: the Sprites lesson claimed a fresh `allocate` block holds garbage.**
  It arrives zeroed (the kernel always hands over zeroed pages), which as
  pixels is a black square — the lesson now says so and suggests `dump`.

### Graphics lesson
- **`tutorial Graphics`** — the third topic lesson (~10 minutes, 14 steps),
  and the first with a live window open beside the prompt: `require
  sdl3.fs`, opening a scaled window (`4 to sdl-scale`), the frame sandwich
  (`sdl-frame` … `sdl-show`) and the frames-start-blank rule (with the
  `: f`/`: s` helper idiom), pixel/rect/line/circle, clipping, `$RRGGBB`
  colors, composing a `scene` word and redefining it live, and a paced
  `do`-loop animation. Ends pointing at `help graphics`/`help sdl3`,
  bounce.fs, and the future sprites lesson.
- **Frame pacing is now a timer, not vsync.** `SDL_SetRenderVSync(1)` blocks
  the present under a compositing desktop — GNOME/Mutter throttled the
  lesson's animation to ~1 fps once the window settled, regardless of render
  driver (OpenGL and software both) or the WM-ping hint. `sdl-open` now turns
  vsync off and `sdl-show` paces with `SDL_Delay` to a new `sdl-fps` value
  (default 60; `120 to sdl-fps`, `0` = uncapped). Same pacing on desktop,
  console, and a future bare-metal target — where vsync doesn't exist at all;
  under a compositor the final output is still vsync'd, so nothing tears.
- **`sdl-show` also pumps the event queue each frame** (`SDL_PumpEvents`): a
  pure drawing loop that never reads events stays responsive to the desktop.
  Pumping doesn't consume events — `sdl-poll` still sees everything.
- The SDL3 reference page is now **`help sdl3`** (was `help window`), matching
  its include file `sdl3.fs` — so every library page's topic name matches its
  filename (ffi/sound/graphics/sdl3).

### Strings lesson
- **`tutorial Strings`** — the second topic lesson (~10 minutes, 11 steps):
  a string is an address/length pair — `s"`/`type`/`.s`, printing with
  `."`, strings as byte arrays, slicing with `/string`/`-trailing`,
  `char`/`emit`, the `compare 0=` idiom, the transient-buffer gotcha
  (prompt-level `s"` strings are borrowed — the third `s"` reuses the
  oldest slot), and keeping a copy in your own `create`/`allot` buffer.
- **Fixed: `tutorial <name>` let a reference page shadow a same-named
  lesson** (`tutorial Strings` opened Language-Reference/Strings.md — the
  first hit on the docs path won). `Tutorial` directories — the set
  `tutorials` lists — are now searched first; other docs pages second, so
  walking any docs file step by step still works.

### `require` — load a file only once
- **New words `require <file>` / `required ( c-addr u -- )`** (gforth
  compatible): like `include`/`included`, but a no-op if the file was
  already loaded. Libraries now declare their own dependencies —
  `sdl3.fs` requires `ffi.fs` + `graphics.fs`, `sound.fs` requires
  `ffi.fs`, `bounce.fs` requires the whole stack — so `require sdl3.fs`
  (or one `include bounce.fs`) brings up everything, in order, once.
  The include litany is gone from the docs.
- Loaded-ness lives in the dictionary: each load defines a no-op sentinel
  `(inc:<basename>)` *after* the file's words, so a `marker` (or
  `new`/`load`) that forgets a library forgets the sentinel too — `require`
  then reloads it. `include` still always loads (edit-and-reload).
- **Bug fix: interactive `include`/`included`/`require` of a missing file
  now reports `cannot open <name>`** instead of silently printing ` ok`
  (the long-standing typo trap). The deliberate silent-skip remains only
  for the startup loads (core.fs, session file), which enter through the
  assembly path. New primitive `(inc-opened?)` exposes the existing
  `incl_opened` flag; the rest is pure core.fs.

### Polish
- **`see`/`edit` on a primitive now point at `help`** — the "is a
  primitive (assembly)" message ends with *— try: help \<name\>*, since the
  reference entry is where a primitive's documentation actually lives.

### 2D shapes, sprites, and chunky pixels
- **New drawing words** in `graphics.fs` (all clipped, pure Forth):
  `line` (Bresenham, fast H/V paths), `rect` (outline), `circle` /
  `fill-circle` (midpoint, shared walk), and sprites — `blit` (packed
  32-bpp block), `blit-key` (color-key transparency), `grab` (surface →
  buffer, the inverse).
- **`sdl-scale`** (PixelGameEngine-style pixel size): `4 to sdl-scale
  320 180 sdl-open` opens a 1280×720 window with a 320×180 logical
  surface — crisp GPU-stretched nearest-neighbor blocks (new
  `SDL_SetTextureScaleMode` binding), 1/16 the pixels to draw.
- `examples/bounce.fs` is now a bouncing ball (`fill-circle`) in `rect`
  walls at 320×180×4.
- **REPL-friendly windows**: `sdl-open` disables the WM liveness ping
  (`SDL_VIDEO_X11_NET_WM_PING`), so a window sitting at an idle prompt no
  longer draws "application is not responding" dialogs — draw one frame
  at a time, interactively.
- New reference pages `help graphics` and `help window`; Manual section;
  Graphics.md updated (incl. a wedged-ibus troubleshooting note); 12 new
  integration tests (heap-surface readback + dummy-driver sdl-scale).
- Every `src/forth` library now has a reference page (core.fs = the rest
  of the reference; ffi/sound/graphics/window). `ztype` moved from
  duplicate definitions in `sdl3.fs`/`sound.fs` into `ffi.fs` and gained
  an FFI reference entry; the surface variables (`gr-base` & co.) are
  documented too.

### First topic lesson (Arrays) + descriptive tutorial listing
- **`tutorial Arrays`** — the first *topic lesson*: a ~10-minute, 14-step
  walk through `create` / `allot` / `cells`, the index-word idiom
  (`: nth cells nums + ;`), loop fill/print, `,`-tables, `erase`, byte
  arrays with `c@`/`c!`, and an honest step on unchecked indexing. Lessons
  are ordinary tutorials — same engine, same `tutorial` command — written
  in a shorter style (one idea and one thing to type per step, ending with
  reference pointers). It also finally gives `allot` a narrative home.
- **`tutorials` now lists each tutorial's title line** instead of bare
  names — our `# <Name> — <what you'll learn>` convention makes the title
  double as the description (`Snake — Build Your First Game`). Files
  without a title still list by name. Author conventions documented in
  Tutorial_System.md (which also had stale `man`-era notes cleaned up).

### Markdown-rendered help + text attributes
- **Help pages and tutorials render on the terminal**: `## ` headings print
  bold with the hashes stripped, the indented at-a-glance tables and code
  examples print cyan, inline `` `code` `` prints cyan, `**bold**` bold,
  and `*italic*` italic with the markers stripped, and the `-- more --` bar
  is reverse video.
  Piped/redirected output is untouched — byte-identical to the file — and
  `more`/`list` stay plain (they page Forth source, not markdown). The
  render pass is pure Forth in the pager's line printer; assembly knows
  nothing about markdown.
- **New words `color` / `bold` / `reverse` / `italic` / `normal`** — terminal
  attributes for your own programs (status bars, game screens):
  `color ( n -- )` takes the 16-color QBasic/VGA palette (4 = red, 14 =
  yellow, …); `normal` resets everything, and BasicForth also resets on
  exit. All four are silent when stdout is piped, so scripts stay clean.
  Built on one new platform call, `platform_text_attr`, that maps semantic
  codes to ANSI (a future bare-metal target would map the same codes to
  hardware attributes). New primitives: `(attr!)`, `(otty?)` (stdout
  isatty — the render gate; the `--more--` pause still keys off stdin).
- **`.s` now follows `base`** like `.` — `binary 110 .s` shows `110`, and
  hex stacks dump in hex. (The asm primitive's printer hard-coded decimal;
  `.s` is now redefined in core.fs over `depth`/`pick`. `dump`, `h.2`, and
  `h.addr` remain intentionally hex.)

## v0.11.0 — 2026-07-19

### `help` — the reference manual, from the prompt
- **New word `help`**, replacing `man` and `topics` (both retired; `apropos`
  is unchanged). Three forms:
  - `help` — every topic, three aligned columns per section, with a two-line
    footer showing the other forms.
  - `help <topic>` — the topic's **summary**: its page preamble (title, short
    intro, at-a-glance table), not the whole file. Topic names fold case and
    `-`/`_`, so `help help-system` finds `Help_System.md`.
  - `help <word>` — that word's reference entries: every `## word ( effect )`
    block naming it, so `help begin` shows all three loop forms and shared
    headings show once per page. Works for punctuation words too
    (`help ;`, `help (`, `help \`), and for shared headings
    (`help stdout` → the `stdin stdout stderr` entry).
- **New word `tutorials`** lists the interactive tutorials (the Tutorial
  section is left out of bare `help` and pointed there); bare `tutorial`
  now shows it.
- Docs swept for the new interface: Help_System.md rewritten, Manual's
  "Built-in Help" section redone, `man <topic>` cross-references updated
  everywhere (including both tutorials — Snake also pointed at the renamed
  Terminal page).
- **New word `binary`** switches `base` to 2, beside `decimal` and `hex`
  (the name `bin` was taken by the file-access modifier).
- **Coverage is now tested**: the integration suite audits the live `words`
  list against the Language-Reference `## ` headings, so a new word without
  a reference entry (or a heading `help <word>` can't find) fails the build.
- `list`, bare `edit`, and `reload` with no current file now give the same
  guidance — `save <name> to start one, or load <name>` — instead of three
  different messages (only one of which mentioned `load`, none `save`).

### Language Reference: complete coverage, at-a-glance tables
- **Every user-facing word now has a reference entry.** A words-vs-headings
  audit found 79 gaps; all are closed (the survivors are 8 internal helpers,
  deliberately excluded). Highlights: the whole dictionary-space vocabulary
  (`here` `allot` `,` `c,` `align` `aligned`), sized access (`w@ w! l@ l!`),
  `dump`/`?`, double comparisons (`d= d< d0= d0<`) and `d.`, the `$`/`%`/`#`
  number prefixes, `r/w`, `stdin`/`stdout`/`stderr`, the `key_*` game
  constants, comments (`\` and `(`), `>in`, `parse-name`, `bye`, `version`,
  and the tutorial words.
- **Every page now opens with an "At a glance" block** — the whole vocabulary
  with stack effects on one screen, before the per-word entries. This is the
  page preamble the planned `help <topic>` will print (`help <word>` will
  print a single entry); cross-references already use the `help` spelling
  (`man` still works until `help` lands).
- **New pages:** Modules.md (`save`/`load`/`edit`/`:e`/`define`/`redo` and
  friends, split out of Tools.md), Numbers.md (bases, the `$`/`%`/`#`
  prefixes, `>number` — reading numbers, split from the printing page),
  Shell.md (`ls`/`cd`/`cat`/...), Scripting.md
  (`arg`/`next-arg`/`bye-code`/shebang), Random.md (`random`/`rnd`/`seed`).
- **Topic names follow a convention now: lowercase-typeable, kebab-case, no
  connector words, one word when one word will do.** Renamed:
  Number-Output → **Printing**, Comparison-and-Logic → **Comparison**,
  Constants-and-Variables → **Variables-Constants**, Terminal-IO →
  **Terminal**.
- Fixed stale facts found on the way: `.s` documented as decimal-only, the
  dictionary is 256 KB (not 64 KB), no `bin` base word exists (that name is
  the file-mode modifier), and an example that shadowed `value`.

### New `examples/cam.fs` — a 1-D cellular automata machine
- Inspired by Toffoli & Margolus, *Cellular Automata Machines*: a 64-cell
  toroidal universe with a table-driven update. A rule is one colon
  definition over pseudo-neighbor words (`west2`…`east2`); `table!`
  enumerates all 32 neighborhood configs through it into a lookup table,
  so the inner loop is a table fetch. Ships three rules: `1d-life`
  (survive {2,4} / born {2,3}), `parity` (linear XOR — superposition,
  self-reproducing seeds), and `echo`.
- Patterns are strings — `s" #.###" 10 place-pattern` — so new specimens
  can be pasted straight from a run's output. Includes a zoo of
  discovered objects (gliders, a 7-generation diehard, oscillators of
  period 2, 3, and 6) and the reactions that create them: glider
  collisions produce, depending on impact phase, an explosion or the
  period-2 blinker, and glider–blinker hits transmute the blinker into
  the period-3 or period-6 oscillator.
- Grew out of interactive sessions using the v0.10.0 module workflow
  (`edit`, string seeds, `see`); the whole file is REPL-driveable:
  `start`, `go`, `20 collide`, `0 to tick` for instant sweeps.

### Fault recovery can no longer lose your work
- **A `reload` (or `edit`/`:e` reload) that crashes partway — e.g. a stack
  underflow in the file — used to leave the capture log holding the
  PREVIOUS module, so a later `save` silently reverted the file on disk,
  wiping edits.** The log is now seeded from the file BEFORE it is
  evaluated, so after any failed load `save` writes back exactly the file
  it read.
- **Definitions completed before the bad line now survive the crash.**
  The fault-recovery snapshot is re-anchored at every completed `;` (it
  used to roll back to the start of the last definition, losing it), so
  the module stays loaded up to the point of the error — the first
  missing word points at the culprit line.
- A fault on the same line as a forget (`marker`/`-session`) no longer
  resurrects the forgotten words: the forget re-anchors the snapshot too.
  (Both architectures.)

### Quick wins from v0.10.0 use testing
- **The edit temp file is now `<module>.edit.fs`** (was `<module>.edit`),
  so editors filetype-detect Forth and syntax-highlight it.
- **New word: `list`** — page the current module file, BASIC-style: your
  whole program at once. A session with unsaved bindings prints
  "(unsaved changes - save to include them)" first, since those live in
  the capture log until a save writes them.
- **New word: `cancel;`** — abandon the definition being typed (`:`,
  `:noname`, or `:e`): nothing is defined, the rest of the line is
  discarded, and a pending `:e` is disarmed (nothing spliced). Immediate,
  so it works mid-line or on a continuation line; a no-op at the prompt.
  Before this, the only way out of a `:e` was typing an undefined word to
  force an error.

## v0.10.0 — 2026-07-13

### Cleanup: `compact` and the propagation machinery removed (stage 4)
- **`compact` is gone.** Deduping a hyper-static module file rewires
  bindings (a word that captured an earlier definition would come back
  bound to the latest one), and since mutations splice in place, nothing
  accumulates to compact. Use `save` — it is replay-faithful by design.
- **The caller-propagation machinery is deleted.** Reload rebuilds every
  caller by construction (words are defined before use in a file), so the
  recompile-the-callers pass that `edit` used before the splice+reload
  model has been dead code since stage 2; it and the save-time mutation
  tags are removed. `save` now writes the capture log verbatim (the seeded
  file text plus your session's bindings, in order). No user-visible
  behavior changes.
- Stale comments fixed: `do` and `?do` compile identical code in
  BasicForth (equal bounds skip the loop for both); the asm sources no
  longer claim otherwise. `?do` remains the portable spelling.

### Mutations auto-save; forward references warn
- **`edit <word>`, `:e`, and bare `edit` no longer prompt "save first?"** —
  unsaved session work is auto-saved (and for the word mutations, the
  module reloaded so spans are fresh) before the edit proceeds. An edit
  implies the file is current; snapshots are git's job (`sh git commit`).
  The discard verbs (`new`/`load`/`bye`) keep their prompt — they throw
  work away by intent. Scripts no longer need an explicit `save` before
  editing.
- **A mutation that newly calls a later-defined word warns.** If the
  edited definition now uses a word defined further down the file (e.g. a
  helper you typed moments ago that the auto-save appended), the splice
  proceeds in place with a warning naming each such word; the reload's
  line error then points at the fix — bare `edit`, move the helper up. (A
  designed auto-fix — move the dependencies up — is recorded in
  Module_Architecture.md for if the warning proves a pain.)

### Tutorial footer shows progress
- The step footer now reads `[ step 7/24: ... ]` — the step scan continues
  to the end of the file counting headings, so you can see how far along a
  tutorial you are. The total appears once known (a scan interrupted by a
  pager quit before EOF shows plain `step 7` until the next full step).

### New word: `:e` — retype a definition inline (stage 3)
- **`:e <name>`** is `edit <name>` with the prompt as the editor: type the
  new definition inline (multi-line, with the usual `... ` continuation
  prompt), and when `;` closes it the text is spliced into the module file
  over the word's newest definition and the module reloads — same mutation
  semantics and guards as `edit`. A deferred word redirects to its action;
  unsaved work prompts at a terminal and is refused in a script; a refusal
  discards the rest of the input line (it was the definition body). If the
  file changed on disk mid-definition, the new definition stays live as an
  unsaved binding instead. The verb grid is complete: `:` binds, `define`
  creates in the editor, `:e` fixes inline, `edit` fixes in the editor.

### Pipes: capture a command's output, feed its stdin
- New `open-pipe ( c-addr u fam -- fileid ior )` / `close-pipe ( fileid --
  wretval wior )` (gforth-compatible): run `/bin/sh -c <cmd>` with a pipe
  over its stdout (`r/o`) or stdin (`w/o`). The fileid is ordinary — the
  existing `read-line`/`read-file`/`write-line`/`write-file` work on it
  unchanged; `close-pipe` reaps the child and returns its exit status.
  `r/w` is refused (EINVAL — deadlock trap); up to 8 pipes at once;
  `close-pipe` on a non-pipe fd is EBADF. New platform calls
  `platform_popen`/`platform_pclose` under `(popen)`/`(pclose)` primitives
  (both architectures). See docs/Shelling_Out.md.

### Sound: SDL3 audio via `sound.fs`
- New `sound.fs` (load after `ffi.fs`) plays integer square-wave tones
  through SDL3's default playback device: `snd-open`, `tone ( hz ms -- )`,
  `beep`, `snd-wait`, `snd-close`. `tone` queues samples and returns at
  once (SDL's audio thread drains the queue), so game loops keep running
  while a sound plays. `snd-open?` lets a game run soundless on a system
  with no audio instead of aborting. Independent of graphics — terminal
  programs can beep too. Struct offsets verified against the SDL3 headers
  by `tools/sdl3off.c`. See docs/Sound.md and `man Sound`.
- **`bye` no longer freezes when SDL threads are running** — the platform
  exit uses `SYS_exit_group` (kill all threads), not `SYS_exit` (both
  architectures).

### `edit <word>` splices the module file and reloads (stage 2)
- **An edit is now a file operation.** On save-and-quit, the edited word's
  new text is spliced into the module file over its definition (verified
  against the expected text, written atomically) and the module reloads —
  the change is on disk and every caller is rebuilt by construction, with
  no propagation pass and no after-edit "unsaved changes" state. Editing a
  deferred word's `:noname` action splices *its* group; the reload
  re-binds. The trade-off: the reload resets runtime state (variables,
  values) — growth (`define`, `:`, defer swaps) stays hot; only revising a
  definition restarts the module.
- **The dirty-guard runs before any edit-reload**: y saves first (the
  reload replays the saved work), n discards, anything else cancels.
  Non-interactive sessions refuse (`edit: unsaved changes — save first`)
  instead of silently discarding. A word typed this session must be saved
  before it can be edited; a scratch session is told to `save <name>`
  first.
- **The temp file is module-adjacent** (`<module>.edit`, removed after the
  cycle) instead of the fixed `/tmp/basicforth-edit.fs`, so parallel
  sessions no longer clobber each other's edits.
- The propagation machinery (`(propagate)`, the dirty-set walk, the anon
  group re-runs) is now uncalled and will be deleted in the stage-4
  cleanup; `uses` is unaffected.

### `save` honors bind vs mutate (the hyper-static principle)
- **The saved file now replays to exactly the live session.** Forth's
  dictionary is hyper-static: `:` never changes an existing definition, it
  layers a new *binding*, and earlier words keep what they captured. `save`
  now reflects that faithfully — the file text is kept byte-for-byte
  (comments, layout, every binding in order) and the session's definitions
  and direct `is`/`to` assignments append in the order they happened. A
  plain `: thrust 25 ;` appends; words defined before it keep the old
  `thrust`, live and after reload alike.
- **`edit` is a *mutation* and no longer pollutes the file.** An edited
  word's new text replaces the binding it actually edited — its newest
  prior definition, whether in the file text or appended earlier this
  session — and the propagation re-logs splice onto themselves, so edit
  history never accumulates and saving twice is byte-identical. Previously
  one edit appended the word plus every recompiled caller.
  (Module_Architecture.md stage 1; mutations are tagged at capture time,
  and the log/`see`/`uses` are untouched.)
- **`compact` is deprecated** — mutations don't accumulate, and deduping
  deliberate `:` rebindings would *rewire* them (earlier words would come
  back bound to the latest definition — semantically wrong, not just
  lossy). It remains temporarily and will be removed in the stage-4
  cleanup.

### Platform boundary tightened (Platform_Layer_Review findings #1–#4, #6)
- **Return-value contract written down** (Platform_Layer.md): platform calls
  return 0/positive on success, -errno on failure; callers above the boundary
  use sign/zero tests only, and error magnitudes are opaque — with exactly one
  sanctioned exception, the new **`platform_err_not_found`** data symbol the
  platform layer exports (-ENOENT on Linux).
- **`INCLUDED` no longer hardcodes ENOENT**: the `BASICFORTH_PATH` fallback
  compared the open error against a literal `-2` in core.s (both arches); it
  now compares against `platform_err_not_found`, so a backend with different
  error numbering keeps the path search working.
- **`fam` is now an abstract enum translated below the boundary**:
  `platform_open_file_mode` / `platform_create_file` take `r/o`=0 `w/o`=1
  `r/w`=2 and translate to native open flags via a table (identity on Linux,
  but the decision now lives in the platform layer). An out-of-range fam
  fails like a failed open with ior EINVAL instead of reaching the OS as
  arbitrary flag bits.
- **Named the magic numbers**: the three hardcoded `22`s in
  ALLOCATE/FREE/RESIZE are now a single `EINVAL` constant, and
  `stdin`/`stdout`/`stderr` are documented as abstract handles the platform
  layer defines (identity with the OS fd on POSIX).
- Finding #5 (`/tmp`, `$EDITOR`, `/` in `edit`/`define`) is recorded and
  deferred until a second hosted OS is attempted.

### `include <directory>` no longer segfaults
- `include /tmp` (or any directory path) crashed: `open(2)` succeeds on a
  directory, and the raw `mmap` syscall then fails returning **-errno**
  (`-19`, ENODEV) — but `INCLUDED` checked for exactly `-1`, so the error
  code was used as the file's base address. The mmap check now treats any
  negative return as failure, and an `fstat` error is reported instead of
  being silently treated as an empty file. `include /tmp` now prints
  `Error: cannot open /tmp` and the session continues. Both architectures.

### Bare `edit` opens the module file
- **`edit` with no word name** opens the current module file itself in the
  editor (in place on disk) and `reload`s it on a change — the edit-on-disk
  loop (edit in another terminal + `reload`) in one word. An untouched file
  skips the reload. A dirty module prompts "save first? (y/n)" *before* the
  editor opens, so answering y lets the editor see the session's state.

### New word: `define`
- **`define <word>`** opens `$VISUAL`/`$EDITOR`/`vi` on a fresh `: word` /
  `;` template and compiles + logs whatever you save — `edit` for a word
  that doesn't exist yet, so multi-line definitions with comments can be
  written in a real editor from the start. An existing word is refused
  ("use edit"); an untouched template defines nothing. The shared editor
  cycle now reports under the command you typed (`edit:` / `define:`).

### New word: `clearstack`
- **`clearstack ( ... -- )`** discards everything on the data stack. Unlike
  `abort` it is not an error path — it just empties the stack and carries on,
  so it also works inside a running program or a loaded file. Documented in
  `man stack` and the manual's stack-words table.

### `uses` and edit-propagation see `:noname` actions
- **`uses` now reports live anonymous actions.** A `:noname … ; is x` group
  that is the *current* action of a deferred word is scanned like any
  definition and shown as `(:noname is x)` — resolved by walking the deferred
  words and matching the action cell to the anonymous entry's xt. Superseded
  groups (actions a defer has been re-pointed away from) are dead code and
  are not listed; `uses x` on the deferred word itself skips its own binding
  group, matching the own-definition rule for named words.
- **`edit` propagation reaches every `:noname`-bound defer.** When an edited
  word is called from a live `:noname` group, the whole group is re-run —
  the trailing `is` re-binds the defer to freshly compiled code — and the
  report shows `(:noname is x)`. Previously the empty-name source lookup
  accidentally matched only the *newest* anonymous entry, so with two
  `:noname`-bound defers calling the edited word, one updated and the other
  silently kept calling the old code. Superseded groups are skipped
  (re-running one would drag the defer back to its old binding), and the
  defer's own callers are never recompiled — they reach it through the
  action cell.
- `(word-src)` now refuses nameless entries outright, killing the accidental
  newest-anon match at its root; anonymous sources are resolved per-entry
  via the header's own metadata instead.

### `:noname` definitions carry real source metadata
- `:noname` now builds a genuine dictionary entry — with an **empty name**
  (unfindable by construction: lookup compares lengths first and every typed
  token has length ≥ 1) and word-type code 3 — so an anonymous definition
  carries the same code pointer and source record as a named word.
  `words`/`.module` skip the nameless entries. What falls out:
- **`see` on a deferred word shows its `:noname` action in full**, straight
  from the recorded source — multi-line included. The old log-scanning
  heuristic (which could only show the group's last line) is gone.
- **`compact` replays `:noname` bindings correctly.** The whole
  `:noname ... ; is x` group is emitted as a definition (re-running it
  re-binds), and no separate assignment line is appended for a defer whose
  action is anonymous. Previously a *multi-line* `:noname` binding compacted
  to just its last line — a file that failed to load.
- **`edit` on a deferred word follows the binding**: a `:noname` action opens
  *its* source in your editor, and saving re-binds the defer (no caller
  recompilation needed — callers go through the defer). A named action
  prints "edit `<word>` instead"; an uninitialized defer says to `is` it
  first. The old behavior — opening the `defer` declaration line and
  re-running it on save, which redefined every defer on that line as fresh
  and uninitialized — is gone.
- Fixed a segfault when re-evaluating a **multi-line** `:noname` group
  (`edit` of such a binding): the group parks its xt on the data stack
  between lines, and the line-replay loop kept its own bookkeeping there
  too — the xt shadowed it, corrupting the walk and eventually feeding a
  buffer *length* to `free`. The loop now keeps all state in variables, and
  `(eval+log)` drops any leftovers a malformed group leaves so a caller's
  stack frame can never shift again.

### `edit` with an untouched file is a no-op
- Leaving the editor without saving (vi's `:q!`) exits with status **0**, so
  `edit` re-submitted the unchanged source anyway — recompiling the word and
  its callers. For a deferred word this was destructive: the defer line was
  re-run, redefining the defer (and any siblings on the same line) as fresh
  *uninitialized* words, silently dropping their `is` bindings. `edit` now
  keeps the temp file's pre-editor image and compares after the editor
  exits: identical bytes → `edit: unchanged`, nothing recompiled, bindings
  intact. Only a real change is resubmitted and propagated.

### Tabs are whitespace
- `parse-word` delimited on the space character only, so a source file with a
  real tab — a tab-indented definition, or a tab between tokens — failed to
  load with a baffling unknown-word error (`? <tab>W`). The tokenizer now
  treats every character ≤ 0x20 (tab, CR, ...) as a delimiter, the classic
  Forth rule. Explicit-delimiter parsing (`."`, `s"`, `(`) is unchanged.

### `random` is now xorshift64 — `rnd`'s low bits were broken
- The old LCG returned its raw seed, and `rnd` reduces with `mod`, which
  uses the **low bits** — an LCG's weakest: bit 0 alternates with period 2,
  so `2 rnd` flip-flopped deterministically and small moduli cycled. In
  Chase this made `wobble`'s coin-flip axis choice alternate and skewed the
  brains' dice, seed-dependently (caught by a statistical test flaking per
  run). `random` is now Marsaglia xorshift64 (13/7/17): same speed, every
  output bit well-mixed. Seed still comes from `ms@`, forced nonzero.

### Chase: fair, imperfect monsters
- `hunt` and `ambush` stepped **both** axes every frame — a diagonal move,
  strictly faster than the player's one-axis step, so escape was impossible.
  Brains are now built on a shared aim point: `aim!` sets where a brain is
  aiming and `step-toward` closes the **longer** axis by one, so a pursuer
  moves exactly as fast as you.
- And no brain is perfect: `pursue ( i pct -- )` takes the smart step only
  *pct*% of frames, otherwise one random one-axis `wobble` — the fumbles are
  the player's fighting chance. Every brain is now a one-liner of aim +
  sharpness, with values settled by playtesting: `hunt` 50%, `ambush` 40%,
  `drift` 15% (it wanders, but lunges about one frame in seven — dim, not
  blind). New tutorial step "No brain is perfect — dice" teaches the
  pattern; `examples/chase.fs` matches.
- Equal *visual* speed on both axes: terminal cells are ~2x taller than
  wide, so vertical movement looked twice as fast. Chase now moves x in
  **2-column strides** (the same trick `snake.fs` uses) — player, monsters,
  and gold all live on the even-column grid, so exact-match collisions still
  work.

### Game input: drain the key queue every frame
- Holding an arrow key autorepeats far faster than frames tick; the games
  read **one** key per frame, so a new direction had to wait for the stale
  backlog to unwind, one repeat per frame. `input` in `examples/chase.fs` /
  `snake-mini.fs` (and `get-key` in `snake.fs`) now drains **all** pending
  keys each frame — `begin key? while ... repeat` — so the last key wins and
  steering is immediate. Both tutorials teach the pattern, and the game
  template's `input` seam comment hints it.

### Tutorial UX: cleared steps, `step`, `end-tutorial`
- `tutorial` / `next` / `back` now clear the screen before printing a step
  (interactive sessions only — piped input stays plain text). Each step reads
  like a fresh page, the `--More--` pager's line count finally matches the
  real screen, and the display recovers cleanly after steps that draw with
  `at-xy` (like playing Chase mid-tutorial).
- New **`step`** replays the current step — handy after running something
  that drew over it. New **`end-tutorial`** leaves the tutorial: it forgets
  which step `next` would show and nothing else — your definitions remain
  (unlike `-session`, it touches no dictionary state). The step footer now
  advertises all four: `[ step 6:  next   back   step = replay
  end-tutorial ]`.
- The `--more--` pager pause is now **interactive-only**: piped `man` and
  `tutorial` output prints straight through instead of silently eating input
  lines as pager keystrokes.
- Resume where you left off: **`tutorial <name> [step]`** starts at a given
  step — `tutorial chase 10` picks up yesterday's session — and **`step [n]`**
  jumps straight to step *n* (bare `step` still replays the current one).
  The argument may also be the name of a **`value`**, identified by its
  word-type tag and read side-effect-free — the bookmark pattern:
  `11 value tstep` in your saved module, `tutorial chase tstep` tomorrow
  (`to tstep` as you advance; `save` persists it). Variables are refused —
  `save` doesn't persist a variable's contents. Anything that isn't a number
  or a value is left for the interpreter.
- The Chase tutorial's five over-long steps were each split in two (22 steps
  now), so every step fits in half–two-thirds of a screen with room to type
  below — the sharpened authoring rule is in docs/Tutorial_System.md. Step
  "The real setup" also now tells you `cursor-on` brings the cursor back
  after running `setup` by hand.

### `examples/game-template.fs` — a starting point for your own game
- The Chase tutorial's skeleton, generalized into a blank-slate template: the
  frame-loop engine (`play`, `game`) with all eight seams deferred (`setup`,
  `finish`, `input`, `erase`, `update`, `render`, `frame-wait`, `done?`) and
  runnable stubs installed, so `game` works out of the box — a blank frame
  loop that exits on any key. `FRAME` is a `value` (tune live with
  `90 to FRAME`). Workflow: `basicforth game-template.fs`, then
  `save mygame.fs` first (save-as, so the template stays clean), then replace
  seams one at a time with `:noname ... ; is update` and bake them when
  settled. The Chase tutorial's closing step points here.

### Interpreted `s"` and `."`
- `s"` and `."` now work outside definitions — at the prompt, at the top
  level of included files, and under `evaluate`. STATE-smart wrappers in
  core.fs shadow the ASM primitives: when compiling they delegate to the
  primitive (compiled code is byte-identical, `see` string recognition
  unchanged); when interpreting, `s"` returns the string in one of **two
  alternating 256-byte transient buffers** (ANS 2012 — valid until the
  second-next interpreted `s"`) and `."` types immediately. Strings over
  256 chars abort with `interpreted string too long`. `abort"` remains
  compile-only. This removes the gotcha that forced sdl3.fs to wrap its
  binding strings in a word — `s" file.fs" included`, `s" cmd" (system)`,
  and one-off FFI calls now work straight from the prompt.

## v0.9.0 — 2026-07-03

### `compact` keeps final `is`/`to` bindings
- A definitions-only snapshot lost a deferred word's binding and a `value`'s
  contents — `cat game.compact.fs` had a dead `defer brain` and every brain
  defined but none installed. `compact` now appends, after the deduped
  definitions, the **last logged direct `is`/`to` assignment for each
  value/deferred word in the module** (found with the same log scanner `see`'s
  binding report uses), so the compacted file loads to the same behavior as
  `save`'s output.

### `defer@`, `action-of`, and a defer-aware `see`
- New standard words: **`defer@ ( xt1 -- xt2 )`** reads a deferred word's
  current action; **`action-of <name>`** is the checked, named form. And
  **`see`** on a deferred word now reports its current binding —
  `\ currently: uninitialized`, `\ currently: ' hunt is monster-brain`, or
  (for a `:noname`) `\ currently set by: <the logged assignment line>`. The
  first two read the live action cell; the `:noname` form is recovered from the
  capture log's last direct assignment, so it's best-effort (an `is` run inside
  another word leaves no logged line). See docs/Deferred_Words.md.

### `is`/`to` are type-checked (no more silent code corruption)
- `is` now requires a **deferred** target (`x: not a deferred word` otherwise);
  `to` accepts a **value or deferred** target (`x: not a value or deferred
  word` otherwise). Previously `5 to square` or `' w is square` silently
  overwrote a cell inside `square`'s compiled code. The check rides on the new
  Flags2 word-type code (`value` now tags its words too) and fires at compile
  time inside definitions. `' w to d` on a defer remains allowed, as
  documented. Constants are refused (they were never assignable — the store
  just used to "work").

### Dictionary header: second flags byte (Flags2) with a word-type code
- Each dictionary entry gains a **Flags2** byte between the flags+len byte and
  the name: low nibble = word-type code (0 = ordinary code, 1 = deferred),
  high nibble reserved. The first flags byte was full (3 flag bits + 5 length
  bits), and a type code lets tools identify what a word *is* without
  heuristics — the base for `is`/`to` type checking and a defer-aware `see`.
  `defer` tags its words; everything else is type 0. Internal layout change
  only (the name moved from offset 9 to 10) — BasicForth has no binary image
  format, so nothing external depends on the layout. See docs/Dictionary.md.

### Uninitialized deferred words name themselves
- Running a deferred word before `is` now reports **which** word is empty —
  `setup: uninitialized deferred word` instead of the anonymous message. `defer`
  compiles a small per-word stub after the body that knows its own header; `is`
  overwrites the action cell as before, after which the stub is dead code. No
  change to the happy path or to `is`/`to`.

### Dirty-guard: `new`/`load`/`bye` ask before discarding unsaved work
- BasicForth now tracks whether the module is **dirty** — the capture log holds
  changes `save` hasn't written (a definition, a direct `to`/`is`, an `edit`).
  When it is, `new`, `load`, `bye`, and `bye-code` ask
  `unsaved changes — save first? (y/n)`: **y** saves to the current file first
  (with no current file it hints `save <name>` and cancels), **n** discards, any
  other key cancels back to the REPL. The flag clears on `save` and whenever the
  log is rebuilt from a file (`load`/`reload`/`new`/startup).
- `reload` deliberately stays unguarded — it is the pull-from-disk verb, and a
  save-first there would overwrite the very file edits being pulled in. The
  prompt only appears at a real terminal (new `(tty?)` primitive): pipes and
  scripts proceed silently, so automation never blocks. `bye`/`bye-code` are now
  thin guarded Forth words over the assembly primitives. See docs/Persistence.md.
- `sh <command...>` runs the rest of the input line as a shell command via the
  `(system)` primitive (`/bin/sh -c`), the way you'd type it at a terminal —
  `sh ls -la`, `sh git status`. Output goes to the terminal; the command is
  transient (nothing captured to the module). It complements the built-in
  `pwd`/`cd`/`ls`/`cat` words by reaching the real Linux programs and the full
  shell (pipes, globs, `$VARS`). New **docs/Shelling_Out.md** explains the
  spawn-not-link architecture.

### `edit` opens an external editor (`$EDITOR`) — multi-line, formatting preserved
- `edit <word>` now writes the word's source to a temp file and opens it in your
  editor (`$VISUAL`, else `$EDITOR`, else `vi`); on a clean exit it re-reads the
  file, recompiles the word, and propagates to callers (below). Because the source
  is a real multi-line file, **indentation, line breaks, and `\` comments survive**
  — replacing the previous one-line flattened recall. Works for capture-log and
  file-loaded words alike (a file word's edit is logged like a REPL redefinition,
  so `save` persists it); a primitive or unknown name reports instead of opening
  the editor, and a non-zero editor exit leaves the word unchanged.
- New `(system) ( c-addr u -- status )` primitive runs a command via `/bin/sh -c`
  (x86 `fork`/`execve`/`wait4`; ARM64 `clone`/`execve`/`wait4`), restoring the
  terminal around the child. It's the foundation under `edit` and any future
  `sh`/`!`/`history | grep` words. The edit temp file is a fixed path
  (`/tmp/basicforth-edit.fs`) in this first cut.

### `compact` — a deduped snapshot of the module
- `save` rewrites the whole loaded file (comments and all) plus your edits, so
  redefinitions accumulate. `compact <name>` instead writes each module word's
  latest source **once**, in dependency order (walking the `.module` chain
  oldest-first and resolving each word's in-force source from the log or file),
  to a sibling **`<base>.compact<.ext>`** (e.g. `game.fs` → `game.compact.fs`) so
  you can `diff` it against `save`'s output. It drops between-definition comments
  (definitions only); a structure-preserving compact is future work. Bare
  `compact` uses the current file. See `man Tools` / docs/Persistence.md.

### `edit` recompiles a word's callers (the edit goes live)
- BasicForth is subroutine-threaded, so redefining a word doesn't update its
  already-compiled callers. Now `edit <word>` follows the edit by **recompiling
  every module word that transitively uses it** — found via the `uses` caller
  graph, recompiled from each one's source (capture log or file) in dependency
  order, and re-logged so `see`/`uses`/`save` stay correct. It prints what it
  touched, e.g. `updated: init-game setup chase`. So editing a leaf word is live
  everywhere with no manual recompiling. (Re-typing a `:` definition by hand
  stays a local redefinition.) See docs/Line_Editor.md.

### Modules: named `save` / `load`, replacing the magic `session.fs`
- Your interactive definitions are now a **module** you save to and load from
  **named files** (BASIC's `SAVE` / `LOAD`), instead of an implicit `session.fs`:
  - `save <name>` writes the module to `<name>` (cwd-relative) and makes it the
    current file; bare `save` rewrites the current file — remembered as an
    absolute path, so a later `cd` can't move it (editor-style "save").
  - `load <file>` opens a module mid-session (forget the old, load the new);
    `basicforth <file>` does the same at launch.
  - `new` clears the module to a clean slate (core only).
  - `reload` re-reads the current file (the edit/compile/run loop).
  - `-session` is now the low-level "forget the module's words" helper.
- **Capture is on with a file argument now.** Loading a module and editing it
  interactively works — `see` / `uses` / `save` cover your edits (previously a
  file argument silently disabled capture). A `bye`-script still captures nothing.
- **A broken module** with a compile error: an interactive `basicforth game.fs`
  reports the error and **drops to the REPL** so you can fix it; a non-interactive
  run exits non-zero, like a failing Unix utility.
- The `-session` restore mark now sits at the end of `core.fs`, so
  `-session` / `new` / `load` forget the *whole* module (the loaded file's words
  plus interactive ones).
- `.session` is renamed **`.module`** (breaking change since v0.8.0).
- **Migration:** there is no more `session.fs` auto-load — an existing
  `session.fs` is loaded explicitly with `basicforth session.fs`. `save` / `reload`
  are now cwd-relative (the old startup-directory pinning is gone). `load` / `new`
  / `reload` discard unsaved changes (a "save first?" prompt is planned). See
  docs/Persistence.md.

### `uses <word>` — find which module words reference a word
- `uses <word>` lists the module words whose source mentions `<word>` as a
  whole token (case-insensitive) — a grep over your own definitions, handy
  before renaming something. It reads each word's source the way `see` does —
  from the interactive capture log for words you typed, or from the source file
  for words loaded as a startup argument, via `load`, or via `include` —
  so it covers everything `.module` lists, skipping only `<word>`'s own defining
  line. Pure Forth (reuses the `see` capture log, per-word source metadata, and
  file reader; reads each source file once); no assembly. See `man Tools`.

### New tutorial: `tutorial Chase` — top-down game design
- A second interactive tutorial that teaches how to *design* a program from the
  top down with `defer`: write the whole game's shape first as deferred seams,
  run the empty skeleton to prove the structure, then fill in the parts and give
  each monster its own swappable brain via an execution-token table (the Pac-Man
  trick). Builds a complete terminal chase game. Finished program:
  `examples/chase.fs`; tutorial in `docs/Tutorial/Chase.md`.
### SDL3 display backend: a window at last (`sdl3.fs` + `bounce`)
- New on-demand **`src/forth/sdl3.fs`** — the display backend behind the
  graphics.fs surface, bound through the FFI (no glue code in C or asm):
  `sdl-open ( w h -- )`, then per frame `sdl-frame` (lock the streaming
  texture, point the surface at its pixels) → draw → `sdl-show` (present,
  vsync-paced), plus `sdl-poll`/`sdl-event-type`/`sdl-key` and event/keycode
  constants. Works in a desktop window; on a console-only system SDL's KMSDRM
  driver takes the display directly. Constants/offsets verified against the
  SDL3 headers by the new `tools/sdl3off.c`.
- New **`examples/bounce.fs`**: a yellow square bouncing in a 640×360 window
  at the display refresh rate — the first BasicForth graphics you can see
  without leaving the desktop. ESC/q/close quits.
- Integration test drives the whole stack headless via SDL's dummy video
  driver (open → lock → draw → read back); skipped where libSDL3 is absent.
- Requires SDL3 (laptop: built from source into /usr/local; board: added to
  the Pumpkian image). docs/Graphics.md covers the API and frame cycle.

### FFI: call C libraries from Forth (`dlopen` / `dlsym` / `(ccall)`)
- New primitives **`(dlopen)`**, **`(dlsym)`**, and **`(ccall)`** ( arg1 ..
  argN nargs fnptr -- ret ): load a shared C library and call its functions
  with up to 6 integer/pointer arguments, passed in C parameter order (a call
  site reads left-to-right like the C prototype). On x86-64 AL is zeroed so
  variadic functions (printf-family) work. New on-demand `src/forth/ffi.fs`
  adds `>z` (NUL-terminate a string) and aborting `dlopen`/`dlsym` wrappers.
  See docs/FFI.md and `man ffi`.
- **The binary is now dynamically linked** (`gcc -nostartfiles -no-pie`,
  keeping our own `_start`) so ld.so and `dlopen` are available. The platform
  layer still makes raw syscalls for all OS work — libc is bypassed except
  `dlopen`/`dlsym`. The dictionary is `mprotect`ed RWX at startup (STC
  compiles machine code into it; the old `ld -N` single-RWX-segment layout
  doesn't survive dynamic linking). Under QEMU, run with
  `-L /usr/aarch64-linux-gnu` so the emulated ld.so is found (Makefile
  handles it).
- This is the enabling step for the SDL3 graphics backend — and for any
  future C library.

### Graphics pivot: SDL3 replaces the direct DRM/KMS backend
- **Removed the DRM/KMS display backend** (`drm.fs` with `drm-open`/`drm-show`/
  `drm-close`/`drm-demo`, `tools/drmoff.c`, and its gated integration test),
  introduced in v0.8.0. It worked — but on any desktop the compositor owns the
  display, so a direct-DRM program can never show a *window*, only take over a
  text VT. The display backend is pivoting to **SDL3** (desktop window now;
  SDL's KMSDRM driver covers the console/board case; SDL_GPU is the 3D path).
  The revised philosophy and roadmap are in docs/Planning.md ("Graphics
  Direction"); the removed code stays in git history.
- **Kept and unaffected:** the device gateway (`(ioctl)`, `(mmap-dev)`,
  `w@`/`w!`/`l@`/`l!`) — it exists for GPIO/I2C/evdev as much as for graphics —
  and all of `graphics.fs` (the backend-agnostic surface + drawing words).
- **New primitive `fill32` ( value addr count -- )**: 32-bit block fill
  (`rep stosl` on x86, store loop on ARM64). `fill-rect` now clips the
  rectangle once and fills each visible row in a single `fill32` burst, so a
  full-screen `clear` is effectively instant instead of taking seconds.

## v0.8.0 — 2026-06-29

### Line editor: `edit <word>`, horizontal scrolling, continuation prompt
- **`edit <word>`** recalls a word's source onto the next prompt, pre-filled and
  editable, so you can tweak and resubmit a definition instead of retyping it.
  Works for words defined this session (capture log) and file-loaded words
  (`core.fs` / `include`d, via the source metadata `see` uses); primitives and
  unknown names report a short message. The source is flattened to one line, and
  a `\` line comment is rewritten as a self-terminating `( comment )` so it does
  not swallow the rest of the definition once everything is on one line.
- **Horizontal scrolling**: a line wider than the terminal now scrolls sideways
  instead of wrapping and scrambling the cursor. The editor paints a one-row
  window onto the line, sliding it to keep the cursor visible.
- **Continuation prompt**: while a `:` definition is open the REPL prompts with
  `... ` instead of `> `, so multi-line definitions read clearly; it returns to
  `> ` once `;` closes the definition.
- All in the shared `core.fs` editor (`(edit-line)`), with the continuation
  prompt printed by `main.s` on both architectures. New `tests/test_line_editor_pty.py`
  (`make run-pty`) covers scrolling and the continuation prompt under a
  pseudo-terminal. See docs/Line_Editor.md.

### `.session` — list the words you've defined this session
- `.session` lists just the words you've added on top of `core.fs` (interactive
  definitions, a reloaded `session.fs`, or anything `INCLUDE`d), newest first,
  with a count — the BASIC `LIST` to `WORDS`' full dump of ~330 built-ins. It
  walks the dictionary chain back to a session boundary (`LATEST` captured on the
  last line of `core.fs`), so it needs no assembly and lists no built-ins. See
  docs/Dictionary.md and `man Tools`.

### Docs
- `man Defining-Words` now notes, at the `value` entry, that a `value` set with a
  direct `to` persists across `save`/`reload` while a `variable`'s `!` contents do
  not — a cross-reference to `man Persistence` at the point you choose between them.

### Graphics: software 2D over DRM/KMS (Phase 5, step 1)
- Put pixels on a modern display straight from Forth — via `/dev/dri/cardN`
  `ioctl`s, with **no libdrm, no X/Wayland, no GPU library**. This is the first
  step of the graphics direction recorded in docs/Planning.md (direct,
  library-free display + software 2D, with a backend-agnostic surface API a
  Vulkan GPU backend can later sit behind).
- New on-demand `src/forth/graphics.fs`: a *surface* (base/width/height/stride)
  plus `set-surface`, `pixel`, `fill-rect`, `clear`, and named colors. 32bpp;
  drawing words are oblivious to where the pixels live (heap buffer or video
  memory), so they're testable by read-back.
- New on-demand `src/forth/drm.fs`: `drm-open` (enumerate → connected connector
  and mode → dumb framebuffer → map → point the surface at it), `drm-show`
  (become DRM master and `SETCRTC` to scan out), `drm-close`, and a `drm-demo`.
- New primitives: `(ioctl) ( fd request argp -- ret )` and
  `(mmap-dev) ( fd offset size -- addr )` — the direct device-control gateway
  (DRM now; GPIO/I2C/evdev later), backed by `platform_ioctl`/`platform_mmap_dev`.
  Also `w@`/`w!`/`l@`/`l!` (16/32-bit memory access) for pixels and ioctl structs.
- Verified on real hardware (2560×1600): drawing + read-back works as an ordinary
  DRM client (even under a compositor); from a text VT, `drm-show` returns 0 and
  the demo renders to the panel. The DRM integration test is gated — it runs on a
  real DRM host and skips under QEMU and where there is no card node.
- Docs: docs/Graphics.md (surface model, DRM words, manual VT/board visual test),
  docs/Planning.md (graphics direction), tools/drmoff.c (struct-offset reference).

## v0.7.0 — 2026-06-27

### Shell-like words: `pwd` / `cd` / `ls` / `cat` / `more` / `pushd` / `popd` / `dirs`
- Navigate and inspect the filesystem from the REPL. `cd` changes the real
  working directory — relative, absolute, bare `cd` (returns to the startup
  directory), and `~` / `~/sub` (expands to `$HOME`); `pwd` prints it; `ls [dir]`
  lists a directory; `cat` dumps a file and `more` pages it; `pushd` / `popd` /
  `dirs` are a directory stack.
- `session.fs` is now pinned to the **startup directory**, so `save` / `reload`
  always use the launch directory no matter where you `cd`.
- New platform call `chdir`; primitives `chdir`, `(cwd)`, `(startup-dir)`,
  `(home-dir)`. All path-taking words share one `~`-expanding parser. Error paths
  abort, so a failed command shows its message and no `ok`. See
  docs/Shell_Words.md.

### Interactive line editor with command history
- The REPL prompt is now an in-line editor at a terminal: move with the
  left/right arrows, jump to the start/end with Ctrl-A/Ctrl-E, and insert or
  delete (Backspace) anywhere in the line — not just at the end.
- The up/down arrows recall previous lines from a command history (the most
  recent 64 lines; consecutive duplicates are not stored). A recalled line can
  be edited before submitting, and Down past the newest entry restores the line
  you were typing. History is in-memory for the session.
- The editor engages only when stdin is a terminal; piped/redirected input still
  uses the plain `ACCEPT` reader, so scripts and the test suite are unchanged.
  The new `BASICFORTH_EDITOR` environment variable overrides the check (`1` on,
  `0` off). `ACCEPT` itself is unchanged.
- Implemented in Forth in `core.fs` (shared by both architectures) behind a new
  REPL input hook in `main.s`; arrow keys are decoded by the platform layer and
  the history ring is heap-allocated. See docs/Line_Editor.md.

### `version` word and `-v` / `--version` flag
- `basicforth -v` (or `--version`) prints the version/banner string to stdout
  and exits 0, before any startup work. Unlike the interactive startup banner,
  it is **not** gated on a tty, so `basicforth --version | cat` still prints.
- New Forth word `version ( -- )` prints the same banner string at the REPL,
  backed by a new `(version-str) ( -- c-addr u )` primitive so the text always
  matches the build. The startup banner (shown only when entering the
  interactive REPL on a terminal) is unchanged.

### `DEFER` / `IS` (vectored words) and `REDO` (recompile a definition)
- `defer <name>` creates a word whose action is an execution token stored in a
  cell; `is <name>` (state-aware, like `TO`) sets it. This gives late binding: a
  high-level word can call deferred parts that are filled in or swapped later
  without recompiling its callers. An unset deferred word aborts with
  *uninitialized deferred word*. See docs/Deferred_Words.md.
- `redo <name>` recompiles a REPL-defined word from its captured source, so
  callers compiled against an earlier version of a leaf it uses pick up the change
  — subroutine threading bakes call targets, so redefining a leaf alone doesn't
  update existing callers. See docs/Redo.md.

### Persist direct `to` / `is` assignments across `save` / `reload`
- The session log previously captured only lines that defined a new word, so a
  bare `to` on a value or `is` on a deferred word — which mutate an existing
  word's cell rather than defining a word — were lost on `save` / `reload` (a
  reloaded deferred word came back uninitialized). Those assignment lines are now
  captured and replayed, via a new one-shot `(assign?)` primitive.

### Fixed: `MOVE` overlap direction and `CMOVE>` zero-count
- `MOVE` now copies in the correct direction for overlapping regions, and
  `CMOVE>` no longer corrupts the stack on a zero count.

## v0.6.0 — 2026-06-27

### `see` shows the source of any word via dictionary source-metadata
- `see <word>` now shows the source of **any** word currently in force — from
  `core.fs`, any `include`d file, `session.fs`, or your interactive session —
  read straight from the word's source file. Assembly primitives are labeled
  *`<name>` is a primitive (assembly)*; an unknown word reports *not found*.
- Every compiled word's dictionary header gains a small 8-byte source-metadata
  block `(source-id, offset, length)`, stamped at **compile time** by the file
  loader (`forth_included` → `build_header`). It sits past `CodePtr`, so `FIND`
  and xt derivation are unchanged. A source-id table (in `.bss`, out of the
  dictionary) maps ids to **absolute** file paths — absolutized at load time via
  a new `getcwd` so `see` re-opens files even if the working directory changes.
- This covers what the interim text-parsing seeded indexer could not — in
  particular words created by **custom defining words** loaded from a file
  (`: my-const create , does> @ ;` then `5 my-const x`). Interactive (unsaved)
  words are still shown from the session capture log. New internal words
  `(find-meta)`, `(source-path)`; new platform call `getcwd`. The dictionary
  arena is also enlarged 64 KB → 256 KB. See docs/See.md and docs/See_Metadata.md.

### Fixed: `examples/snake.fs` could spawn food on the snake
- The fuller Snake example placed food at a random cell with no body check. Its
  collision test is screen-based, so food landing on the just-vacated tail could
  be eaten without the overlap being noticed. `update-food` now places food on an
  empty cell, so food never spawns on the snake or border. (The tutorial's
  `examples/snake-mini.fs` handles the same case in its collision check.)
- The placement search is bounded — a capped number of random tries, then a
  scan for an empty cell, and if no reachable cell is free the game ends (you
  won) — so it can never spin forever on a crowded/small board. Both the random
  and scan paths cover exactly the reachable cells — even columns `2..WIDTH-2`
  (the snake moves in x by ±2 from an even start; `WIDTH-1` is the border) and
  rows `1..HEIGHT-2` — so food is never stranded on an unreachable column nor
  withheld from the last reachable one.

### Added: "Snake" tutorial — build a game step by step
- `docs/Tutorial/Snake.md`, the first interactive tutorial: walked with
  `tutorial Snake`, it builds a playable terminal Snake game one word at a time,
  touching nearly the whole language (stack, defining words, variables,
  constants, arrays/`create`+`allot`, `if`/`case`, `do`/`begin` loops, the
  keyboard, `at-xy` drawing, `ms` timing, `rnd`). Each step ends at the REPL so
  the reader types and tests the piece they just learned.
- The finished program ships as `examples/snake-mini.fs` (the tutorial's answer
  key; a fuller version remains in `examples/snake.fs`). An integration test
  loads it headlessly and verifies the eat-and-grow logic.
- Replaces the thin `Getting-Started` pilot — the starting tutorial now builds
  toward a real project. Tutorial files drop the numeric name prefix (it's
  `tutorial Snake`, not `01-…`); each tutorial is a self-contained subject.

### Added: interactive tutorial (`tutorial` / `next` / `back`)
- `tutorial <name>` walks one of the `BASICFORTH_DOCS` Markdown files **one step
  at a time**, returning to the REPL after each step so you can type the examples
  before advancing with `next` (or reviewing with `back`). Steps are split on the
  file's `## ` headings — no special format, and the same file still reads under
  `man`. The name resolves case-insensitively across the docs sections, exactly
  like `man`.
- `back` clamps at step 1; stepping past the last step prints `-- end of '<name>'
  --` and stays on the last step. Typing `next`/`back` before starting, or naming
  a non-existent tutorial, reports the problem instead of failing silently.
- Built on the existing docs-browser machinery (`(each-dir)`, the `(getdents)`
  scan, `(build-path)`, `read-line`, and the pager line-printer), so an over-long
  step auto-pages. New internal words `(tut-go)`, `(print-step)`, `(tut-in)`,
  `(tut-head?)`. See `docs/Tutorial_System.md`.

### `see` now covers definitions loaded from `session.fs`
*(Superseded by the source-metadata `see` above. The interim text-parsing
indexer — `(index-seeded)` and its ~20 helper words — has now been removed; `see`
relies entirely on the per-word file metadata for `session.fs`/file-loaded words.
The interactive capture path below is unchanged.)*
- `see` previously only showed words you defined *interactively* this session;
  words loaded from `session.fs` (at startup or by `reload`) reported *defined,
  but no source captured*. New `(index-seeded)` closes the gap: after the file
  loads (first REPL tick at startup, end of `reload`) it parses the seeded log
  into definition groups and indexes each, so `see` covers anything that can be
  written to or loaded from `session.fs`.
- The parser is comment/string aware (`\`, `( )`, `." "`/`s" "` are skipped, so a
  `;` inside them doesn't end a definition) and handles `:` definitions plus the
  single-line defining words `variable`/`constant`/`value`/`create`/`marker`/
  `2variable`/`2constant` (matched case-insensitively, so an uppercase `VARIABLE`
  in a hand-edited file still indexes). Each name is resolved to its live `xt` via `FIND`, so
  seeded records key the same way as captured ones. Best-effort: a mis-delimited
  group only makes `see` show slightly wrong text — it never touches the
  dictionary, `save`, or `reload`. See docs/See.md; long-term direction (source
  metadata in the dictionary header) recorded in WildIdeas.

### Changed: `topics` lists each section's topics alphabetically
- `topics` previously printed topic names in filesystem order (effectively
  random). It now collects each section's `.md` names into a heap buffer (the
  getdents buffer is reused across reads, so name pointers into it aren't
  stable), sorts them, and prints them in alphabetical order — so the listing,
  and especially numbered tutorial lessons (`01-…`, `02-…`), read in sequence.
  New internal words `(tn-collect)`, `(tn-sort)`, `(tn-cmp)`.

### Fixed: `see` missed words not defined last on their input line
- The capture index recorded one record per input line, keyed to the final
  `LATEST`, so a line that defined several words (`: a ;  : b ;`) indexed only
  the last one — `see a` reported *not found* even though `a` was a valid
  interactively-defined word. `(capture-line)` now walks the dictionary link
  chain from the new `LATEST` back to the group's baseline and indexes every
  word defined in the group (each sharing that line's captured source). New
  internal word `(dir-add-group)`.
- `see` of a word that is defined but has no captured source (a primitive, a
  `core.fs` word, or one loaded from `session.fs`) now reports *defined, but no
  source captured* rather than the misleading *not found*.

### Added: help-system sections (grouped `topics`, labeled `apropos`)
- Each directory in `BASICFORTH_DOCS` is now treated as a named **section** (its
  last path component). `topics` groups its listing under one header per section
  instead of printing a flat list, and `apropos` tags each hit with its section
  (e.g. `Stack (Language-Reference)`). `man` still searches across all sections.
- A section header is printed lazily, so a directory with no `.md` files adds no
  header. New internal word `(basename)` extracts the section name.
- First user-facing docs landed under this scheme: `Language-Reference/Stack.md`
  and `Tutorial/01-Getting-Started.md`.

### `see` — show a word's source
- `see <name>` prints the source of a word's definition — exactly what you typed
  (spacing, comments, multiple lines), since it reads the session capture log
  rather than decompiling. Covers words defined interactively this session and
  works for any defining word (`:`, `variable`, `constant`, `value`, `create`,
  `marker`).
- `see` resolves the name with `FIND` and matches the **live execution token**,
  so it only ever shows the definition currently in force: a redefinition shadows
  the older source, and a word forgotten by `-session` or a marker (which can
  restore an older same-named word) is reported *not found* rather than showing
  stale source.
- Built on a small directory index over the capture log (3-cell records:
  log-offset, log-length, xt), reset alongside the log in `(seed-log)`. No new
  assembly primitive — the header is read through the existing `(latest@)` view.
  Words loaded from `session.fs` (startup/reload) are not indexed yet (they live
  in the editable file on disk). See `docs/See.md`.

### Added: warn when `core.fs` is not found
- The `basicforth` binary holds only the assembly primitives; everything else
  lives in `core.fs`, loaded at startup from CWD or `BASICFORTH_PATH`. Previously,
  if `core.fs` was reachable nowhere the load was *silently* skipped, leaving a
  baffling REPL with no `cr`/`.`/`if`/`marker`/etc. and no explanation. BasicForth
  now prints a one-line warning to **stderr** in that case, naming the cause and
  the fix (`set BASICFORTH_PATH`). `forth_included` returns 0 for a not-found file
  (silent skip), so detection uses a new `incl_opened` flag it sets only when it
  actually opens a file — an empty or comment-only `core.fs` opens and so does not
  warn. Both architectures; the warning goes to stderr so it never pollutes
  output.

### Added: interactive help system (`man` / `topics` / `apropos`)
- A docs browser reads the `docs/*.md` files in the colon-separated directories
  named by the `BASICFORTH_DOCS` environment variable (same convention as
  `BASICFORTH_PATH`). `topics` lists the available topics; `man <topic>` finds
  `<topic>.md` (case-insensitive) and pages it a screenful at a time
  (space = next page, q = quit); `apropos <keyword>` lists the topics whose file
  contains the keyword (case-insensitive substring).
- New primitives back the feature: `(getdents)` wraps the `getdents64` syscall
  for directory enumeration, and `(docs-path)` exposes `BASICFORTH_DOCS`. The
  getdents and pager line buffers live on the heap (`allocate`), so the feature
  costs little dictionary space.
- See docs/Help_System.md.

### Fixed: `char` / `[char]` could segfault on missing input
- `parse-word` returns `( 0 0 )` when there is no next word; `char`
  (`parse-word drop c@`) and `[char]` both fetched that `c-addr` *without
  checking the length*, dereferencing a NULL (or, at the end of a page-sized
  included file, an unmapped) address. So `: star char * emit ;` then `star` (a
  misuse — `[char]` is the in-definition form), a bare `char`, or an `[char]` at
  the very end of a file all crashed. Fix: the callers now check `u` before
  fetching — `char` returns 0 when there is no word, and `[char]` compiles 0 —
  so the invalid `c-addr` is never dereferenced. `[char] *` and interpret-time
  `char *` are unchanged.

### Fixed: INCLUDE left the interpreter parsing a freed file mapping
- `forth_included` set `source_addr`/`source_len`/`to_in` to the included file's
  lines but never restored the caller's values, then `munmap`ed the file — so
  after the include the outer interpreter parsed from a freed mapping. It only
  worked when `include` was the last token of a line and the file was fully
  consumed; a leftover token, or a compile-time error inside the file (an
  undefined word inside a `:`), dereferenced the freed page and wedged the REPL
  or segfaulted (with the SAVE capture hooks active). `forth_included` now saves
  and restores the source pointers around the line loop on both architectures.
- Bonus: tokens after `include <file>` on the same line now run correctly, and
  `reload` recovers cleanly from a `session.fs` with an error.

### Session reload — edit/compile/run loop
- `-session ( -- )` forgets everything defined since startup (the session
  definitions and anything entered interactively), keeping `core.fs` and the
  session words. `reload ( -- )` does `-session` then re-`include`s the
  (possibly hand-edited) `session.fs`. Built on a restore point recorded just
  past `core.fs` at startup (`(session-mark!)`/`(session-restore)` primitives,
  both arches), so the file needs no marker header.
- `session.fs` now stays *pure definitions*: capture is forward-only (a marker
  run / `-session` moves `LATEST` backward and is not logged), and `reload`
  suppresses its own line. After a clean reload the in-memory log is re-seeded
  from the file, so a later `save` matches the edited file. If `session.fs` has
  an error, `reload` reports it (`reload: …`), leaves the log untouched (so
  `save` can't persist a broken file), and the REPL keeps running.
- Clarified in TODO: `INCLUDED` from inside a colon word is **not** buggy; it is
  `( c-addr u -- )` per ANS (the earlier "underflow" was a stray `included drop`).

### MARKER — dictionary restore points
- `marker ( "name" -- )` defines a word that, when run, restores `HERE` and
  `LATEST` to their values from just before the marker — forgetting the marker
  and every later definition and reclaiming the dictionary space. The modern
  replacement for `FORGET`; the basis of an edit/compile/run loop and (soon) a
  cleanly reloadable `session.fs`. Markers nest.
- Defined in core.fs with `CREATE ... DOES>`, on two small primitives:
  `(latest@) ( -- a )` and `(restore-dict) ( here latest -- )`, on both
  architectures. New docs/Marker.md.

### Fixed: INCLUDE/INCLUDED of an empty or tiny file
- `forth_included` could close a standard file descriptor when loading a 0-, 1-,
  or 2-byte file: x86 `platform_mmap_file` clobbered the callee-saved `%rbx`
  (which `forth_included` used for the fd), so the subsequent close ran
  `close(file_size)` — `close(0/1/2)` = stdin/stdout/stderr. For larger files it
  closed an unopened fd (a harmless leak), which is why it went unnoticed until
  empty-`session.fs` auto-load hit it. `platform_mmap_file` now leaves `%rbx`
  alone, and `forth_included` treats a 0-byte file as a clean no-op (skips
  `mmap`). Empty/whitespace source files now load correctly.

### Session persistence — SAVE (Phase 4)
- `save ( -- )` writes the words you define interactively to `session.fs` in the
  current directory; an interactive session auto-loads `session.fs` at startup
  (after `core.fs`). `save` writes a temporary file and atomically `rename-file`s
  it into place, so a write failure can never destroy an existing `session.fs`.
- New `rename-file ( c-addr1 u1 c-addr2 u2 -- ior )` (ANS FILE-EXT) and a
  `platform_rename` syscall wrapper (`renameat`) on both architectures.
- `write-file` (and thus `write-line`) now loops over `write(2)` until all bytes
  are written; a short write is no longer reported as success, so output — and
  the temp file `save` renames into place — can never be silently truncated. Persistence is source-replay: it records the *source text*
  of definitions, not a binary image. Capture excludes transient actions (only
  lines that advance the dictionary are kept), handles multi-line definitions,
  and discards a definition that errors partway. `save` is idempotent and
  cumulative, and a no-op when nothing was captured (no empty file).
- Active only in an interactive terminal session (stdin is a TTY, no script
  argument); `BASICFORTH_SESSION=1`/`0` forces it on/off. Scripts and pipes
  never auto-load or capture.
- The capture log is heap-backed (grows via `RESIZE`). The REPL drives three
  `core.fs` hook words — `(session-seed)`, `(capture-line)`, `(capture-reset)` —
  registered via a new `(hook!)` primitive; `session.fs` is loaded in asm by
  `main.s` (like `core.fs`). New docs/Persistence.md.

### Dynamic memory — ANS MEMORY wordset (Phase 4)
- `allocate ( u -- a-addr ior )`, `free ( a-addr -- ior )`, and
  `resize ( a-addr1 u -- a-addr2 ior )` provide a heap separate from the
  dictionary, obtained from the kernel on demand. Backed by anonymous `mmap`
  (one mapping per allocation), data-only (no execute permission). `allocate 0`
  is rejected with a non-zero `ior`; `resize` preserves contents up to the
  smaller of old/new and may move the block. Allocations are page-granular.
- New platform call `platform_mmap_anon` (anonymous `PROT_READ|PROT_WRITE`,
  `MAP_PRIVATE|MAP_ANONYMOUS`) on both architectures; `munmap` reused for
  release. `ALLOCATE`/`FREE`/`RESIZE` live in core.fs on top of the
  `(mmap-anon)`/`(munmap)` primitives, with the length-header bookkeeping and a
  portable allocate-copy-free `RESIZE` in Forth — so the internals can later be
  re-backed by a finer-grained allocator behind the same interface.
- New `examples/tac.fs` — the Unix `tac` (reverse the lines of stdin), the
  heap showcase: stdin's size is unknown, so it slurps into an `ALLOCATE`d
  buffer that doubles with `RESIZE` as it fills, then emits the lines in reverse
  and `FREE`s it. No fixed input limit, unlike the fixed-buffer `sort.fs`.

### `read-line` — line-at-a-time file reading (Phase 4)
- `read-line ( c-addr u1 fileid -- u2 flag ior )` returns exactly one line per
  call. It stores at most u1 characters (u2 <= u1) and consumes the line
  terminator without storing it. The terminator is LF; a CR immediately before
  it is removed, so CRLF files read cleanly. `flag` is false only at end of file
  with nothing read (the loop's stop signal); `ior` is 0 (incl. normal EOF) or a
  positive errno. A line longer than u1 fills the buffer and the rest of that
  line is read and discarded, so the next call starts at the following line
  (truncation, a deliberate choice over ANS "continuation"). No state is kept
  between calls, so reading several files or reused fds is always safe. Defined
  in core.fs on top of `read-file` (one byte per read()); a buffered version can
  replace it later behind the same interface.
- New `examples/cat-lines.fs` — the `cat` program rewritten with
  `read-line`/`write-line`, a line-oriented companion to the byte-exact
  `examples/cat.fs` (it normalizes CRLF to LF).

### File-access words (read & write files) (Phase 4)
- `open-file`/`create-file ( c-addr u fam -- fileid ior )`, `close-file
  ( fileid -- ior )`, `read-file ( c-addr u1 fileid -- u2 ior )`, and
  `file-size ( fileid -- ud ior )`. With `write-file` from the previous slice,
  scripts can now read and write data files. fileid is a raw OS fd; `ior` is 0
  on success else the positive errno.
- Access methods `r/o`/`w/o`/`r/w` (= the OS open flags) and `bin` (a no-op on
  Linux), defined in core.fs.
- Platform layer: new `platform_read_file`; `platform_open_file` split into
  `platform_open_file_mode` (flags + mode) with a read-only wrapper, plus
  `platform_create_file`; `platform_fstat` now returns a negative errno on
  failure so `file-size` can report it. `INCLUDED` is unchanged.
- New `examples/cat.fs` — a Forth `cat` (args → open → read loop → write to
  stdout → close; errors on stderr, non-zero exit on failure).
- New `examples/sort.fs` — sort a file's lines into `<name>_sorted.<ext>`
  (slurp with `read-file`, sort with `compare`, emit with `write-line`).

### Fixed: raw mode no longer corrupts the terminal for piped scripts
- BasicForth entered raw mode (echo off) on *every* startup, even for a
  non-interactive script. With `tool.fs | less`, `less` would start while the
  terminal was raw, save that as its "restore-to" state, and on quit put the
  terminal back into raw mode — leaving the shell with no echo.
- Raw mode is now entered **lazily, on the first interactive input**
  (`KEY`/`KEY?`/`ACCEPT`), and only when **stdin is a terminal**. A program
  that never reads input never touches the terminal; and keying off stdin
  (not stdout) means an interactive session still gets raw mode when its
  stdout is piped or redirected. `platform_restore_term` is a matching no-op
  when raw mode was never entered.

### Script arguments and exit status (Unix `#!` Tier 3)
- Command-line arguments are now exposed to Forth, mirroring gforth:
  - `argc` — variable holding the current argument count
  - `argv` — variable holding a pointer to the argument vector
  - `arg ( u -- c-addr u )` — the uth argument as a string (`0 0` if out of range)
  - `next-arg ( -- c-addr u )` — return the next argument and consume it
  - `shift-args ( -- )` — drop the first argument, decrementing `argc`
  - At startup the auto-loaded script is shifted out, so a script's first
    argument is `arg[1]` / the first `next-arg`.
- `bye-code ( n -- )` — exit with status `n`, silently (no "Goodbye!"), so a
  utility's stdout is not corrupted. Plain `bye` is unchanged.
- The startup banner is now printed only when entering the interactive REPL
  (a script ending in `bye`/`bye-code` exits first) and only when stdout is a
  terminal, so a script used as a Unix utility produces clean stdout whether
  its output goes to a terminal, a pipe, or a file. New platform calls:
  `platform_exit`, `platform_isatty`.
- New `examples/echo.fs` — a Forth `echo` utility (executable `#!` script).
- Fixed three integration tests that had been matching substrings in the
  startup banner (`0` from `v0.5.0`, `64` from `x86-64`) rather than real
  command output; they now assert actual output.

### Scripts exit non-zero on error
- A startup script that errors — an undefined word, a failed parse, a stack
  underflow, `ABORT`/`QUIT` — now prints its diagnostic and exits with a
  non-zero status instead of dropping into the interactive REPL, so a Forth
  utility fails like any other Unix program. Errors while loading `core.fs`
  still drop to the REPL (a broken bootstrap is a development problem).
- Internally: a `script_running` flag scopes this to the user script, and
  `rp0` is now initialized before the startup load so a fault during it
  recovers onto a valid return stack (previously `rp0` was only set on REPL
  entry — a latent bug for faults during startup).

### File-output words (stdout / stderr / fileid) (Phase 4)
- `stdin`/`stdout`/`stderr` push the standard fileids (0/1/2); a fileid is a
  raw OS file descriptor.
- `write-file ( c-addr u fileid -- ior )` and `write-line ( c-addr u fileid --
  ior )` write to any fileid, returning an `ior` (0 on success, else the
  positive `errno`). `write-line` appends a newline. This lets a utility write
  diagnostics to `stderr` without corrupting its stdout.
- `TYPE`/`EMIT` are unchanged (still stdout). Internally `platform_write` was
  split into `platform_write_fd ( fd buf len )` with a stdout wrapper; a single
  `write(2)` is issued (a partial write on a pipe counts as success).
- New `examples/lines.fs` — a utility that writes data to stdout and its count
  to stderr, demonstrating the stdout/stderr split.

### BASICFORTH_PATH multi-directory search
- `BASICFORTH_PATH` now accepts a colon-separated list of directories
  (like `PATH`). On a CWD miss, each directory is searched in order and
  the first match is loaded. Empty segments (leading/trailing/doubled
  `:`) are skipped. Applies to `INCLUDE`, `INCLUDED`, the command-line
  file argument, and the startup `core.fs` load.
- Single-directory and unset behavior are unchanged.

### Nested INCLUDED error reporting fix
- A file that `INCLUDE`d another file could report the wrong filename and
  line number for its own later errors: the nested call clobbered the
  `file_name_addr`/`file_name_len`/`file_line_num` globals and the shared
  path-resolution buffer. `forth_included` now saves and restores those
  globals around each line, and the resolved-path buffer is scratch-only.
- On a `BASICFORTH_PATH` hit, error messages now show the filename as
  typed rather than the resolved path (the trade for correct, nesting-safe
  reporting).

### Unix `#!` script support (Tier 1)
- `forth_included` skips a leading `#!` shebang line, so a Forth file can be
  made executable (`chmod +x foo.fs`) and run directly via
  `#!/usr/bin/env basicforth`. The check matches an exact `#!`, so a leading
  `#` decimal literal is unaffected, and the shebang counts as line 1 so
  error line numbers stay accurate. Scripts currently end with `bye` to exit
  (run-and-exit flag and `ARGC`/`ARGV` are planned follow-ups).
- New `examples/hello.fs` — an executable `#!` script demonstrating the
  feature.

### Bug fixes
- `.(` no longer leaks the parsed text onto the data stack (it pushed one
  cell per character). Redefined as the standard `[char] ) parse type`.

### Testing
- 119 unit tests + 309 integration tests (multi-directory, nested-INCLUDE
  error-context, `#!` script, script-argument/`bye-code`, and bundled-example
  cases)

---

## v0.5.0 — 2026-04-12

Snake game port from BareMetalForth, plus platform and Forth additions
to support interactive games, convenient file loading, and flexible
library search.

### Platform Layer
- `platform_key`: ANSI escape sequence parsing — arrow keys (ESC[A/B/C/D)
  return abstract key codes 129-132, standalone ESC returns 27
- `platform_ms_get`: monotonic millisecond timestamp via clock_gettime
- `platform_cursor_off`, `platform_cursor_on`: ANSI cursor visibility

### New Forth Words (asm)
- `MS@` ( -- u ) — monotonic millisecond timestamp
- `CURSOR-OFF` ( -- ) — hide terminal cursor
- `CURSOR-ON` ( -- ) — show terminal cursor
- `INCLUDE` ( "name" -- ) — parse filename and load it (convenience wrapper for INCLUDED)

### New Forth Words (core.fs)
- Key constants: `KEY_ESCAPE` (27), `KEY_UP` (129), `KEY_DOWN` (130),
  `KEY_RIGHT` (131), `KEY_LEFT` (132)
- `random` ( -- n ) — LCG random number generator, seeded from MS@
- `rnd` ( n -- 0..n-1 ) — random number in range

### Command-Line File Loading
- `./basicforth filename.fs` loads a Forth file at startup before the REPL
- Saves argc/argv[1] at `_start`, loads after core.fs

### BASICFORTH_PATH Environment Variable
- Fallback search directory for `INCLUDE`, `INCLUDED`, and startup core.fs
- `BASICFORTH_PATH=src/forth ./basicforth` finds core.fs from any CWD
- CWD is always tried first (existing behavior unchanged)

### Snake Game
- `examples/snake.fs` — terminal-based snake game
- Adaptive frame timing, score overlay, game-over screen
- Works on both x86-64 and ARM64 (tested on Pumpkin board)

### Testing
- 119 unit tests + 295 integration tests

---

## v0.4.0 — 2026-04-12

Core extensions complete, plus words from four additional standard word
sets: Programming-Tools, String, Facility, and Double-Number. Platform
layer extended with terminal query and timing functions, enabling games
and interactive applications.

### Core Extension Words (completing section 6.2)
- `?DO` — skip-if-equal counted loop
- `VALUE`, `TO` — named mutable values with interpret/compile dual behavior
- `:NONAME` — anonymous colon definitions (pushes xt)
- `PARSE` — parse with arbitrary delimiter character
- `PARSE-NAME` — standard alias for PARSE-WORD
- `SOURCE-ID` — input source identifier (0=keyboard, -1=EVALUATE)

### Programming-Tools Words (section 15)
- `WORDS` — list all dictionary words
- `DUMP` — hex+ASCII memory dump
- `?` — fetch and print shorthand

### String Words (section 17)
- `/STRING` — adjust string address and length
- `COMPARE` — lexicographic string comparison
- `CMOVE`, `CMOVE>` — forward and backward byte copy
- `-TRAILING` — remove trailing spaces
- `BLANK` — fill with spaces

### Facility Words (section 10)
- `KEY?` — non-blocking input check
- `MS` — millisecond delay
- `PAGE` — clear screen (ANSI)
- `AT-XY` — cursor positioning (ANSI)
- `SCREEN-WIDTH`, `SCREEN-HEIGHT` — terminal size query

### Double-Number Words (section 8)
- `D+`, `D-` — double-cell addition and subtraction
- `D.` — print signed double-cell number
- `D0=`, `D0<` — double-cell zero tests
- `D=`, `D<` — double-cell comparison

### Platform Layer
- 6 new platform functions: `platform_key_ready`, `platform_ms`,
  `platform_page`, `platform_at_xy`, `platform_screen_width`,
  `platform_screen_height`
- Linux: FIONREAD ioctl, nanosleep, TIOCGWINSZ ioctl, ANSI escapes
- Clean abstraction for future Windows/bare-metal ports

### Testing
- 119 unit tests (C harness)
- 280 integration tests (shell-based, piped I/O)

---

## v0.3.0 — 2026-04-11

Full ANS Forth core word set (section 6.1). All 133 required core words
are now implemented, plus many useful core extension words. BasicForth
is a standards-compliant Forth environment.

### Defining Words
- `CREATE`, `CONSTANT`, `VARIABLE`, `DOES>`, `>BODY`
- `HERE`, `ALLOT`, `,`, `C,`

### Counted Loops
- `DO`, `LOOP`, `+LOOP`, `I`, `J`, `UNLOOP`, `LEAVE`

### Multi-Way Branching
- `CASE`, `OF`, `ENDOF`, `ENDCASE`

### Double-Cell Arithmetic
- `S>D`, `UM*`, `M*`, `UM/MOD`, `SM/REM`, `FM/MOD`
- `DNEGATE`, `DABS` (helpers in core.fs)

### Pictured Numeric Output
- `<#`, `#`, `#S`, `#>`, `HOLD`, `HOLDS`, `SIGN`
- `BASE`, `PAD`, `HLD`, `DECIMAL`, `HEX`
- `.` redefined using pictured output (respects BASE)
- `U.`, `.R`, `U.R`, `*/MOD`, `*/`

### Compiler Words
- `STATE`, `[`, `]`, `LITERAL`, `POSTPONE`, `COMPILE,`
- `[']`, `[CHAR]`, `EXIT`

### System Words
- `>IN`, `SOURCE`, `>NUMBER`, `WORD`, `ENVIRONMENT?`
- `ABORT`, `ABORT"`, `QUIT`

### String Words
- `TYPE`, `S"`, `."`, `COUNT`, `CHAR`, `PICK`
- Unterminated string error detection

### Simple Core Words
- Arithmetic: `LSHIFT`, `RSHIFT`, `2*`, `2/`, `+!`
- Memory: `2!`, `2@`, `FILL`, `MOVE`, `ALIGN`, `ALIGNED`, `CHAR+`, `CHARS`
- Comparison: `U<`
- Stack: `-ROT`

### Core Extension Words
- `0>`, `U>`, `WITHIN`, `ERASE`, `UNUSED`
- `.(` (immediate print)

### Bug Fixes
- ARM64 `+LOOP` off-by-one branch offset (TBNZ +2 → +3)
- `LEAVE` outside DO now detected at compile time
- Stale compiler state (do_depth, leave_count) reset on error
- Unknown-word compile abort restores DSP
- `compile_s_quote` bounds check and unterminated string detection
- `.R` signed-number handling with double-cell DABS
- `.` handles INT64_MIN correctly via DNEGATE
- Missing `.global forth_one_plus` on ARM64

### Architecture
- Per-test timing in integration tests with slow-test threshold
- ARM64 software 128/64-bit division for UM/MOD
- DOES> patching: x86 RET+NOPs → JMP rel32, ARM64 RET → B
- POSTPONE handles both IMMEDIATE and non-IMMEDIATE words

### Documentation
- docs/Defining_Words.md — dictionary layout, CREATE, DOES>
- docs/String_Words.md — inline string compilation
- docs/Pictured_Numeric_Output.md — number formatting, double-cell math
- Updated Core_Primitives.md, Conditionals.md, Forth_Core_Words.md

### Testing
- 119 unit tests (C harness)
- 236 integration tests (shell-based, piped I/O)

---

## v0.2.0 — 2026-04-09

Control flow, file loading, and the core.fs bootstrap. BasicForth can now
load Forth source files and compile definitions with conditionals, loops,
and recursion.

### Features
- Control flow: `IF`, `ELSE`, `THEN`, `BEGIN`, `UNTIL`, `AGAIN`, `WHILE`, `REPEAT`
- Recursion: `RECURSE` (compile call to current definition)
- Comments: `(` paren comments, `\` line comments
- `EVALUATE` — interpret a string as Forth source
- `INCLUDED` — load and interpret a Forth source file (via mmap)
- Startup auto-load of `core.fs` (silent skip if not found)
- core.fs words: `CR`, `SPACE`, `BL`, `TRUE`, `FALSE`, `MOD`, `/`, `CELL+`, `CELLS`, `<>`, `0<>`
- Control-flow safety: tag checking detects mismatched pairs (e.g., `BEGIN...THEN`)
- Unresolved control flow detected by `;` with clean rollback
- File error reporting with filename and line number

### Architecture
- Inline native branches (not BRANCH/0BRANCH primitives) — true STC
- x86-64: `JZ`/`JMP` rel32 with forward-reference patching
- ARM64: `CBZ`/`B` with bitfield offset encoding and I-cache flush
- Nest-safe longjmp recovery for errors inside EVALUATE/INCLUDED
- FIND returns flag=2 for IMMEDIATE+COMPILE_ONLY words
- Platform file I/O: `open`, `fstat`, `mmap`, `munmap`, `close` syscalls

### Testing
- 119 unit tests (C harness)
- 113 integration tests (shell-based, piped I/O)

---

## v0.1.0 — 2026-04-08

Initial tagged release. Interactive REPL with compiler on ARM64 and x86-64.

### Features
- Interactive REPL with line editing (backspace, Ctrl+C)
- Colon definitions (`: square dup * ;`)
- Integer literals: decimal, `$hex`, `%binary`, `#decimal`, negative
- Arithmetic: `+ - * /MOD ABS MIN MAX NEGATE 1+ 1-`
- Comparisons: `= < > 0= 0<`
- Logic: `AND OR XOR INVERT`
- Stack: `DUP DROP SWAP OVER ROT NIP TUCK 2DUP 2DROP DEPTH ?DUP`
- Return stack: `>R R> R@` (compile-only)
- Memory: `@ ! C@ C!`
- I/O: `EMIT KEY . .S`
- Dictionary: `FIND WORDS IMMEDIATE '`
- Guard pages catch stack overflow/underflow with clean recovery
- ARM64 I-cache flush for compiled code
- Startup banner with version from git tags
- EOF handling for piped input
- BYE word prints "Goodbye!" and exits

### Testing
- 113 unit tests (C harness)
- 75 integration tests (shell-based, piped I/O)

### Build System
- Native architecture auto-detection (`make` builds for host)
- Cross-compile ARM64 from x86 with QEMU support
- Targets: `make`, `make run`, `make test`, `make run-test`, `make run-integration`
