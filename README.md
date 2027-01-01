# BasicForth

[![CI](https://github.com/bblodget/BasicForth/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/bblodget/BasicForth/actions/workflows/ci.yml)

A "basic" Forth system written in pure assembly for ARM64 and x86-64 Linux.

Inspired by 1980s BASIC — boot up and start coding. Raw Linux syscalls, no
runtime written in C — pure assembly source, plus an FFI that can call into
any C library (SDL3 for graphics). Subroutine
Threaded Code (STC) with 64-bit cells.

Goal:  Fun, retro-inspired Forth environment for graphics, sounds, games
and robotics on modern ARM64 and x86-64 hardware.

**New here?** Watch [Introducing BasicForth](https://youtu.be/CuPTiRLcroM)
(41 minutes): a tour of the system and a short Forth primer that builds a
shimmering hello-world one word at a time. The finished program is
`examples/intro.fs`: at the prompt of an installed copy, type
`include intro.fs` and then `show`.

## Quick Install

Debian or Ubuntu, including Raspberry Pi OS:

```sh
sudo apt install git binutils gcc make
git clone https://github.com/bblodget/BasicForth.git
cd BasicForth
make
sudo make install              # or, without root: make install PREFIX=~/.local
basicforth
```

The `~/.local` form needs `~/.local/bin` on your `PATH`; most distributions
add it only if the directory existed at login, so a first install may need
one log out and back in.

To use the graphics, sound, gamepad or speech libraries, install them too;
each is loaded on demand, so a missing one costs exactly its own feature:

```sh
sudo apt install libsdl3-dev libflite1
```

To remove it, `sudo make uninstall`, or `make uninstall` with the same
`PREFIX` you installed with.

Building from the checkout instead, the ARM64 cross-compile, and what
`setup.sh` exports: **[Building](#building)** below, or the full
**[install guide](docs/Guides/Install.md)** — also `help install` at the
prompt.

## Philosophy

BasicForth grows out of my earlier bare-metal x86-32 Forth project. The
guiding ideas:

- **BASIC for modern computers** — an interactive environment you can boot
  straight into and start coding, the way 1980s home computers dropped you at a
  prompt. The eventual target is a minimal Linux image with BasicForth as PID 1,
  booting directly to a Forth prompt.
- **Linux first** — let the kernel handle the hard parts (USB, display, storage,
  networking) and own everything above the syscall boundary. Bare metal is
  fascinating but impractical for supporting modern peripherals; the platform
  layer stays isolated so a bare-metal or other-OS backend remains possible.
- **Low-level but practical** — raw syscalls by default (the platform layer
  never calls libc), plus an FFI (`dlopen`/`dlsym`/`(ccall)`) for the few
  capabilities sealed behind libraries (graphics, sound). Engine registers
  follow each platform's C calling convention, which is what lets Forth call
  straight into C libraries.
- **Target applications** — video games and robotics on real ARM64 and x86-64
  hardware.

See [docs/Planning.md](docs/Planning.md) for the full vision, design decisions,
and project phases.

## Status

**v0.32.2** — **BasicForth starts on a Raspberry Pi 5.** It stopped with
`fatal: guard page setup failed` on a system whose memory pages are larger
than 4 KB. The data stack now holds 8192 items, where it was 1024.

**v0.32.1** — **A lesson on the optimizations, and a switch for them.**
`tutorial Optimizing` shows what a sum of numbers, a stack word, a short word
or a local costs, and what makes a loop slow. `false optimize` compiles the
definitions after it without the optimizations, and `true optimize` turns
them on again. `require` loads a file in decimal, whatever the base is, and
bold and italic text in `help` and `tutorial` goes on over a line break. A
program written in BasicForth may be distributed with it under any license
its author chooses ([LICENSE-EXCEPTION](LICENSE-EXCEPTION)).

**v0.32.0** — **Locals and loops stay in registers.** A word written
with `{: a b c :}` compiles to about what the same word written with
`over` and `>r` does: with no call, branch or loop in it, it has no frame
at all. A counted loop with no call or branch in its body loads the locals
and stack items it works on once, and keeps them in registers from round
to round. A name is looked up by a hash, so starting takes about a fifth of
the time on a laptop and a seventh on a Pi 400.

Against v0.31.0:

    Pi 400     start-up      51 ms to 7       sieve   95 ms to 71     matrix  4.5 ms to 2.4
               (a+b)*(b+c) with locals, 100 million calls    1.99 s to 0.45
               a sum of squares in a local, 100 million rounds    0.63 s to 0.18
    laptop     start-up    11.7 ms to 2.5     sieve  10.6 ms to 7.4
               (a+b)*(b+c) with locals, 100 million calls    0.33 s to 0.16
               a sum of squares in a local, 100 million rounds    0.10 s to 0.03

**What a program may notice:** a word's locals are on the return stack,
so `r>` in a word with locals takes only what that word put there, and a
definition where the compiler cannot keep count, such as `if >r then`, is
refused with a message. A called word that drops its caller's return
address (`r> drop`) must not be called from a word with locals. Recursion
with locals goes deeper, and `locals stack overflow` is gone. Words
without locals are not checked.
[CHANGELOG.md](CHANGELOG.md) has each of these.

Builds on v0.31.0, in which stack items stay in registers between one
call or branch and the next, on v0.30.0, in which a counted loop keeps its index in registers
and `i` is used where it is, on v0.29.0, in which a short word and the
code after a short `does>` are compiled in place of a call and a bad address goes back to
the prompt, on v0.28.0, in which a definition checks for a stack item once
and the copying words are assembly, on v0.27.0, in which the top of the
data stack is in a register (X20 on ARM64, R14 on x86-64), on v0.26.0, in which code, headers, data
and strings each have a region of their own (64 MB for code, 64 MB for
data, 16 MB for headers and 4 MB for string text) and only code can be
run, and on v0.25.0, in which the compiler optimizes: numbers,
constants, variables and comparisons compile into the word that uses
them, short words are copied in place, and tail recursion does not use
the return stack. `dis` shows the code, and `BASICFORTH_OPTIMIZE=0`
turns the optimizations off for the whole system (`help unoptimized`).
242 unit tests, 5401 integration tests, 166 PTY tests, 36 lesson replays and
822 lines of the standard's core tests.
See [CHANGELOG.md](CHANGELOG.md) for the full history.

What works today:

- **ANS Forth core word set** — all 133 required words from section 6.1
- **Core extensions** — every word of section 6.2
- An optimizing compiler: numbers, constants, variables and comparisons
  compile into the word that uses them, short primitives, short colon
  words and the code after a short `does>` are compiled in place, stack
  items and locals stay in registers between one call or branch and the next,
  a counted loop keeps its index, and in a short body its items and locals, in
  registers, and a call that ends a definition is a jump
- Conditional compilation: `[IF]`, `[ELSE]`, `[THEN]`, `[DEFINED]`,
  `[UNDEFINED]`, and `REFILL`
- Interactive REPL with a full line editor: arrow-key cursor movement,
  Ctrl-A/Ctrl-E, insert/delete anywhere, up/down command history, horizontal
  scrolling for long lines, and a `...` continuation prompt for open definitions
- `EDIT <word>` opens a definition in your editor and recompiles it when you save
- Colon definitions (`: square dup * ;`) and anonymous (`:NONAME`)
- Defining words: `CREATE`, `CONSTANT`, `VARIABLE`, `VALUE`/`TO`, `DOES>`
- Locals (Forth 2012 section 13): `{: a b c :}` names a word's arguments so
  three of them stop being an exercise in `rot swap over`; `| t` adds a
  zeroed scratch value the caller never supplies, `TO` writes one, and a
  trailing `-- comment` lets the declaration carry its own stack comment.
  A local stays in a register where it can; a word that needs a frame has it on
  the return stack, so locals are per-thread
- Late binding & redefinition: `DEFER`/`IS` (vectored words), `REDO`
- Control flow: `IF ELSE THEN`, `BEGIN UNTIL AGAIN WHILE REPEAT`
- Counted loops: `DO LOOP +LOOP I J UNLOOP LEAVE`, `?DO` (skip-if-equal)
- Multi-way branching: `CASE OF ENDOF ENDCASE`
- Compiler words: `LITERAL`, `POSTPONE`, `[COMPILE]`, `[']`, `[CHAR]`, `EXIT`, `STATE`, `[ ]`
- Double-cell arithmetic: `S>D`, `UM*`, `M*`, `UM/MOD`, `SM/REM`, `FM/MOD`, `D+`, `D-`, `D.`
- Pictured numeric output: `<# # #S #> HOLD SIGN`, `BASE`, `HEX`, `DECIMAL`, `BINARY`
- Formatted output: `.` (base-aware), `U.`, `.R`, `U.R`, `U.0R` (zero-padded)
- String words: `TYPE`, `S"`, `S\"`, `C"`, `."`, `COUNT`, `COMPARE`, `CMOVE`, `/STRING`, `-TRAILING`, `BOUNDS`
- Exceptions: `CATCH`, `THROW` (Forth 2012) — `ABORT`/`ABORT"` are catchable
- System: `ABORT`, `ABORT"`, `QUIT`, `>NUMBER`, `SOURCE`, `>IN`, `EVALUATE`, `INCLUDED`, `INCLUDE`
- Facility: `KEY?`, `MS`, `MS@`, `PAGE`, `AT-XY`, `CURSOR-OFF`, `CURSOR-ON`, `SCREEN-WIDTH`, `SCREEN-HEIGHT`
- Text attributes: `COLOR`, `BACKGROUND`, `BOLD`, `ITALIC`, `REVERSE`, `NORMAL`
- Buffered output: `BUFFERED`, `UNBUFFERED`, `FLUSH`
- File access: `OPEN-FILE`, `CREATE-FILE`, `CLOSE-FILE`, `READ-FILE`, `READ-LINE`,
  `WRITE-FILE`, `WRITE-LINE`, `FILE-SIZE`, `REPOSITION-FILE`, `RENAME-FILE`,
  `DELETE-FILE` (methods `R/O W/O R/W BIN`)
- Dynamic memory (ANS MEMORY): `ALLOCATE`, `FREE`, `RESIZE`
- Modules: `SAVE <name>` / `LOAD <name>` / `NEW` / `RELOAD` / `USES`
  (named source-replay files) and `MARKER` dictionary restore points;
  `ON-START`/`ON-STOP` hand a held resource across a reload, `KEEP` records
  a setup line that defined nothing, `BOOTING?` tells a start from a restart,
  `LIST` pages the whole program, and `DELETE <name>` removes a definition
- Editing: `EDIT <word>` / `:E <word>` / `DEFINE <word>` / bare `EDIT` —
  fix a definition in `$EDITOR` or at the prompt, draft a new one, or open
  the whole module; mutations splice the module file and reload it
- Help system: `HELP` (topic list / topic summary / per-word entry),
  `TUTORIALS`, `APROPOS`, interactive `TUTORIAL`/`NEXT`/`BACK`,
  and `SEE` (show a word's source via dictionary metadata)
- Shell-like words: `PWD`, `CD`, `LS`, `CAT`, `MORE`, `PUSHD`, `POPD`, `DIRS`
- Graphics (Phase 5): software 2D on a backend-agnostic surface — `set-surface`,
  `pixel`, `fill-rect`, `clear`, `fill32`, named colors (`graphics.fs`) —
  plus lines, rects and circles, full-color sprites (`GRAB`/`BLIT`/`BLIT-KEY`)
  and 1-bit sprites colored at draw time (`STAMP`/`ROW,`) — presented in a
  desktop window via the SDL3 backend (`sdl3.fs`): timer-paced frames
  (`SDL-FPS`), `SDL-SCALE` chunky pixels, `SDL-TITLE`, keyboard/quit events;
  try `examples/bounce.fs`
- Text: `TEXT`/`GLYPH` draw strings and characters on the surface, rendered
  through `STAMP` so text is any color and clips like a sprite. Two bundled
  CP437 faces — Terminus 8×16 (SIL OFL 1.1) and the IBM PC 8×8 (public
  domain) — load together and switch by name; `FONT-SCALE` magnifies them as
  `STAMP-SCALE` does sprites, and `>XY` turns a character cell into its pixel
  corner with the scale folded in, so a layout survives both a font switch
  and a scale change
- Sound: mixing channels through SDL3's playback device (`sound.fs`) —
  `SND-OPEN`, `TONE`, `BEEP`, `TONE-ON`, `SND-WAIT`. Sounds on different
  channels play together, sounds queued on one play in turn; `CH-VOL!` is
  SDL's own gain so it reaches audio already playing, and `CH-FADE` +
  `SND-PUMP` take a channel down gently
- Samples: `WAV-LOAD` reads a `.wav` (8/16/32-bit integer and 32-bit float,
  mono or stereo, 24-bit widened losslessly), `WAV-FROM` decodes one already
  in memory, and `WAV-PLAY` puts it on a channel (`wavcore.fs`, `wav.fs`)
- Speech: `VOICE-RENDER` speaks text into a WAV file through whatever
  text-to-speech engine the machine has (`voice.fs`) — the engine is a
  settable command template, so nothing here is tied to one — and `SAY`
  speaks arbitrary text on the spot through flite, synthesized into memory
  with no file at all (`speech.fs`)
- Threads: `THREAD` runs a Forth word on an OS thread, `JOIN` waits for it,
  `THREADS` lists them — `BASE`, `sp0` and the exception handler are
  thread-local, and worker stacks are fenced with guard pages
- FFI: `dlopen`/`dlsym`/`(ccall)` call any C library directly from Forth
  (`ffi.fs`) — SDL3 is bound this way, with zero C glue code. `(CCALLF)` and
  `>F32` pass float arguments, which integer-only cells otherwise cannot
- Tools: `WORDS`, `.MODULE` (list the module's words), `DUMP`, `.S`,
  `VERSION` (also `basicforth -v`), and `DIS` — disassemble any word, your
  own or a primitive, with call targets named (`disasm.fs`)
- Unix integration: `#!` shebang scripts, `ARGC`/`ARGV`/`ARG`/`NEXT-ARG`/`SHIFT-ARGS`,
  `GETENV`, `BYE-CODE` (exit status), clean stdout for use as a pipe/utility
- Game controllers: `PAD-OPEN` claims one of four player slots (`pad.fs`),
  reporting an `ior` rather than aborting, with buttons named
  by **position** (`PAD-SOUTH`/`PAD-EAST`/`PAD-WEST`/`PAD-NORTH`) rather than
  by a letter that moves between Xbox, Nintendo and PlayStation, plus sticks,
  triggers, and a d-pad that wins over the analog stick when both are pushed
- Game support: arrow key parsing, key constants, and a random number generator
  seeded from the kernel (`RANDOM`, `RND`, `ENTROPY`)
- Examples: Snake (`snake.fs`, `snake-mini.fs`) plus Unix-style utilities
  (`cat.fs`, `sort.fs`, `tac.fs`, `echo.fs`, `lines.fs`) — x86-64 and ARM64
- File loading: auto-load `core.fs` at startup;
  `BASICFORTH_PATH` multi-directory search
- Dependencies: a file states what it needs at the top — `NEEDS-CMD` and
  `NEEDS-LIB` stop the load with an actionable message rather than half-loading,
  `WANTS-CMD`/`WANTS-LIB` declare what it can run degraded without, and
  `DEPS <file>` reports the lot against this machine without loading a line
- Installing: `make install` puts a relocatable copy under a prefix, and the
  binary finds its library and documentation from its own path, so an
  installed BasicForth needs no environment
- Packages: `~/.basicforth/lib/<name>/` is a package's own directory, loaded as
  `require <name>/<file>.fs` from anywhere; a file finds its siblings beside
  itself first. `PKG-INSTALL` and `PKG-REMOVE` link a checkout in and out,
  `ADD-SOURCE` trusts a git repository that lists packages, `PKG-INSTALL
  <name>` fetches one at the commit that source pins, `REFRESH` and `UPGRADE`
  move it to a newer one, `ROLLBACK` goes back, and `PACKAGES` lists what is
  installed and on offer. The `chip` command runs the same words from a shell
- `WHERE <word>` prints the file a word came from, and `WORD-DEPS <word>`
  reports what that file requires
- Integer literals (decimal, `$hex`, `%binary`, `#decimal`)
- Stack overflow and underflow, a full return stack and a bad memory address are
  reported, and return to the prompt with the session intact
- Control-flow safety: tag mismatch and balance checking

What's next: a GPU backend (SDL_GPU) behind the surface API and sockets —
plus the rest of the package registry and more games. (Threading shipped in
v0.14.0; rendering speech to a file in v0.15.0, and in v0.16.0 both `say`, so
speech at the prompt needs no file at all, and the locals word set.)

## Building

The whole thing, on a current Debian or Ubuntu:

```sh
sudo apt install git binutils gcc make
git clone https://github.com/bblodget/BasicForth.git
cd BasicForth
make
. ./setup.sh
sudo apt install libsdl3-dev libflite1    # graphics, sound, gamepads, say
basicforth
```

The last `apt` line is the optional half: skip it and everything still builds
and runs, without a window or a sound. SDL3 and flite are `dlopen`ed on
demand, so a missing one costs exactly its own feature and nothing else. If
`apt` reports no `libsdl3-dev`, your distribution predates SDL3 and builds it
from source instead.

See **[docs/Guides/Install.md](docs/Guides/Install.md)** for that, the ARM64
cross-compile, rendering speech to WAV files, and what `setup.sh` does — or
`help install` at the prompt, which is the same page.

### Build Commands

```sh
make              # Build for native architecture
make all          # Build all architectures
make x86          # Build x86-64 binary
make arm64        # Build ARM64 binary (cross-compile or native)
make clean        # Remove build artifacts
```

### Running

```sh
make run-x86      # Run x86-64 binary
make run-arm64    # Run ARM64 binary (native or via QEMU)

# Or directly:
src/arch/x86/basicforth
src/arch/x86/basicforth examples/snake.fs   # load a file at startup
```

### Unit Tests

```sh
make run-test-x86     # Run x86-64 tests
make run-test-arm64   # Run ARM64 tests
```

### Deploy to ARM64 Board

For deploying to a remote ARM64 board, see
`src/arch/arm64/deploy_template.sh`.

## Example Session

```
> 6 7 * .
42  ok
> : square dup * ;
 ok
> 9 square .
81  ok
> : fact  1 swap 1+ 1 do i * loop ;
 ok
> 6 fact .
720  ok
> hex FF . decimal
FF  ok
> : describe  case
    1 of ." one"   endof
    2 of ." two"   endof
    3 of ." three" endof
    ." other"
  endcase ;
 ok
> 2 describe
two ok
> : make-adder  create ,  does> @ + ;
 ok
> 5 make-adder add5
 ok
> 10 add5 .
15  ok
```

## Architecture

BasicForth uses a three-layer design:

```
+---------------------------------------------+
|  core.fs          (pure Forth words)        |  Portable across all platforms
+---------------------------------------------+
|  core.s           (asm primitives)          |  Per-arch, platform-independent
+---------------------------------------------+
|  platform_linux.s (Linux syscalls)          |  OS-specific
+---------------------------------------------+
```

- **Subroutine Threaded Code (STC)**: a compiled word is native machine code
  that ends in a return. What it uses is called (`CALL` on x86-64, `BL` on
  ARM64) or, if it is short, compiled in place. No interpreter overhead.
- **Data stack**: its top item is in a register, X20 on ARM64 and R14 on x86-64,
  and the rest is in memory, from `[DSP]` on.
- **64-bit cells**: native word size on both architectures.
- **Raw syscalls**: all OS work goes through `syscall` (x86) / `SVC #0`
  (ARM64) in the platform layer — never through libc. The binary is
  dynamically linked only so the FFI can `dlopen` C libraries (SDL3);
  libc is bypassed except `dlopen`/`dlsym`.

### Register Allocation

| Register     | ARM64    | x86-64   | Purpose                                      |
|--------------|----------|----------|----------------------------------------------|
| DSP          | X19      | R15      | Data stack pointer, at the second item       |
| Top item     | X20      | R14      | The top of the data stack                    |
| Code pointer | X21      | R13      | Where the next compiled code goes            |
| LATEST       | X22      | R12      | Latest dictionary entry                      |
| RSP          | SP       | RSP      | Return stack                                 |
| Loop index   | X27, X28 | RBX, RBP | The index of the innermost running `do` loop |

## Project Structure

```
BasicForth/
  Makefile                  Top-level build (dispatches to arch dirs)
  src/
    arch/
      arm64/
        main.s              Outer interpreter
        core.s              Assembly primitives + dictionary
        platform_linux.s    Linux syscalls, guard pages, I-cache flush
        Makefile
      x86/
        main.s              Outer interpreter
        core.s              Assembly primitives + dictionary
        platform_linux.s    Linux syscalls, guard pages
        Makefile
    forth/
      core.fs               Forth-defined words (loaded at startup)
      graphics.fs           Software 2D surface API (on-demand)
      ffi.fs                dlopen/dlsym wrappers for C libraries (on-demand)
      sdl3.fs               SDL3 display backend (on-demand)
      sound.fs              SDL3 audio backend (on-demand)
  tests/
    test_basicforth.c       Unit test harness
    test_integration.sh     Integration tests (piped I/O)
    test_line_editor_pty.py Line-editor tests under a pseudo-terminal
    test_helper_arm64.s     ARM64 test bridge
    test_helper_x86.s       x86-64 test bridge
  examples/
    intro.fs                The program built in the introductory video
    snake.fs                Snake game (full version)
    snake-mini.fs           Snake game (tutorial answer key)
    cat.fs / cat-lines.fs   Unix `cat` (byte-exact / line-oriented)
    sort.fs / tac.fs        Sort lines / reverse lines (heap demo)
    echo.fs / hello.fs      `#!` script utilities
    lines.fs                stdout/stderr split demo
  docs/                     Design documentation
    Guides/                 Task pages, readable at the prompt (help install)
    Tutorials/              Interactive tutorials (tutorial Snake)
    Language-Reference/     Per-topic reference (help stack, …)
```

## Target Hardware

- **Development**: x86-64 Linux laptop
- **ARM64 board**: any ARM64 Linux board (Raspberry Pi 4/5, etc.)
  running a 64-bit OS

## License

This program is free software; you can redistribute it and/or modify it
under the terms of the GNU General Public License version 2 as published
by the Free Software Foundation. See [LICENSE](LICENSE) for details.

A program you write in BasicForth is yours, under any license you choose, also
when it is distributed together with BasicForth or as one executable with it.
Changes to BasicForth itself stay under the GPL.
[LICENSE-EXCEPTION](LICENSE-EXCEPTION) says this exactly.
