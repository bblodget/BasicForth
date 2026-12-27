# BasicForth Manual

A modern Forth environment for Linux, inspired by 1980s BASIC. Boot up and
start coding — games, robots, whatever you want.

## Prerequisites

```
sudo apt install git binutils gcc make
```

That is the whole list — `git` to fetch the source, and `binutils`, `gcc` and
`make` to build it. The source is assembly, and every library BasicForth can
use (SDL3, flite, a speech engine) is `dlopen`ed on demand rather than linked,
so none of them is needed to build or to run.

**[Install.md](Guides/Install.md)** covers the rest: the ARM64 cross-compile, the
optional libraries and what each one buys, and `setup.sh`.

## Building and Running

Run `make help` for a full list of targets.

### Native build

```
make
cd src/arch/x86        # or arm64
./basicforth
```

This auto-detects your architecture — builds x86-64 on x86 hosts, ARM64 on ARM64 hosts.

### x86-64 (explicit)

```
make x86
./src/arch/x86/basicforth
```

### ARM64 (cross-compile and run via QEMU)

```
make arm64
make run-arm64
```

### ARM64 (deploy to a remote board)

See `src/arch/arm64/deploy_template.sh` — copy it to `deploy.sh` and
customize with your board's SSH hostname.

### How QEMU User-Mode Works

When you run `make run-arm64` on an x86-64 host, the Makefile invokes
`qemu-aarch64-static` to run the ARM64 binary. This is QEMU **user-mode
emulation** — it translates ARM64 instructions to x86-64 on the fly
(dynamic binary translation), while Linux syscalls pass straight through
to the host kernel.

No virtual machine, no emulated OS — just CPU translation. That's why it's
fast and why our syscall-based programs work perfectly.

The `qemu-user-static` package also registers with the kernel via
**binfmt_misc**, which teaches Linux to recognize ARM64 ELF binaries and
run them through QEMU automatically. So `./basicforth` just works, even
though it's an ARM64 binary on an x86 machine.

**Limitation:** user-mode QEMU only emulates the CPU, not hardware. Programs
that access framebuffers, GPIO, or device-specific ioctls need real hardware.

### Unit Tests

```
make run-test-x86
make run-test-arm64
```

## Usage

```
./basicforth                        # interactive REPL
./basicforth file.fs                # load file, then enter REPL
```

Run from the build directory (`src/arch/x86/` or `src/arch/arm64/`)
where `core.fs` is located, or set `BASICFORTH_PATH` to find library
files from any directory:

```
BASICFORTH_PATH=src/forth src/arch/x86/basicforth
```

`BASICFORTH_PATH` accepts a colon-separated list of directories, like
`PATH`. For example, to find both `core.fs` and the bundled examples:

```
BASICFORTH_PATH=src/forth:examples src/arch/x86/basicforth snake.fs
```

The `basicforth` binary contains only the assembly primitives; everything else
(`cr`, `.`, `if`, `marker`, `save`, the help words, …) lives in `core.fs`, loaded
at startup. If `core.fs` is found neither in the current directory nor via
`BASICFORTH_PATH`, BasicForth prints a warning to **stderr** and comes up with
only the primitives:

```
basicforth: core.fs not found - only built-in primitives are available.
  Set BASICFORTH_PATH to the directory containing core.fs.
```

If you see that, point `BASICFORTH_PATH` at the directory holding `core.fs`
(typically `…/src/forth`).

### Environment Variables

| Variable          | Description                                              |
|-------------------|---------------------------------------------------------|
| `BASICFORTH_PATH` | Colon-separated directories searched when a file is not found in CWD |
| `BASICFORTH_SESSION` | `1` forces the interactive session (SAVE) on, `0` forces it off; unset = on at a terminal |
| `BASICFORTH_EDITOR` | `1` forces the line editor on, `0` forces it off; unset = on when stdin is a terminal |
| `BASICFORTH_DOCS` | Colon-separated directories of `*.md` topics for the `help` / `tutorials` / `apropos` words |

`INCLUDE`, `INCLUDED` and the startup `core.fs` load search three places, in
order: the directory of the **file doing the requiring**, the **current
directory**, then each directory in `$BASICFORTH_PATH`, loading the first match
(`$DIR/filename`). Beside-first is what lets an installed package load its own
siblings rather than a same-named file where you happen to be standing; at the
prompt there is no file being loaded, so the current directory comes first.
Empty segments (e.g. from a leading, trailing, or doubled `:`) are skipped. If
the variable is not set, only the first two are searched.

Rather than setting these by hand, source the script that ships with the
source tree:

```
. ./setup.sh
```

(The leading `./` matters: POSIX `.` searches `$PATH` when its operand has
no slash.)

It puts this machine's `basicforth` on your `PATH` — `src/arch/arm64` on an
ARM64 host, `src/arch/x86` otherwise, the same `uname -m` test the top-level
Makefile uses to pick its native target — and sets `BASICFORTH_PATH` and
`BASICFORTH_DOCS` to this checkout's `src/forth`, `examples`, and `docs`
directories. The root is derived from the script's own location, so the
same file is correct in every clone and every `git worktree` with no
editing — sourcing the copy from the wrong checkout can't silently point
the library search at another tree. Works in bash, zsh, and a plain POSIX
`sh`; under a strict `sh` the script cannot see its own path, so it falls
back to the working directory and tells you if that isn't a checkout.

It is a convenience for interactive work only. The test suites do not
depend on it: they set `BASICFORTH_PATH` from their own location, so
`make run-integration` and `make run-pty` pass in a bare shell.

### Startup Sequence

At startup, BasicForth:
1. Loads `core.fs` from CWD, falling back to `$BASICFORTH_PATH/core.fs`
2. If a filename argument was given, loads it via INCLUDED
3. Enters the interactive REPL

### The prompt

BasicForth prompts with `> ` and answers ` ok` on the next line. Most Forths
print no prompt at all and append ` ok` to the line you typed; we depart from
that deliberately, for the BASIC feel and because it keeps input and output
separable (which copy-paste, the docs, and the test harnesses all rely on).
Two consequences worth knowing: write `cr` **after** your text, not before,
and no ` ok` appears while a definition is still open — the `... `
continuation prompt says that already. The reasoning, and the experiment
where we tried it the other way, are in `docs/Outer_Interpreter.md`.

### Loading Files from the REPL

```
> include ../../../examples/snake.fs
 ok
> snake
```

`INCLUDE` parses the next word as a filename and loads it. Paths are
relative to the current working directory (the build directory).

`INCLUDED` takes the path as a string instead — `S"` works at the prompt
(the string is returned in a transient buffer) as well as in a definition:

```
> s" ../../../examples/snake.fs" included
```

`REQUIRE` (and its string form `REQUIRED`) is `include` that loads a file
only once — asking again is a no-op. It's how libraries declare their
dependencies: `sdl3.fs` begins with `require ffi.fs require graphics.fs`,
so `require sdl3.fs` brings up the whole graphics stack in one line, and a
file required by several libraries still loads once. After editing a file,
use `include` to force a reload. A missing file is an error for both
(`cannot open <name>`); only the silent startup loads (core.fs, the session
file) skip quietly.

Those `require` lines, together with any `needs-cmd` / `needs-lib` (things the
*machine* must supply, whose absence stops the load) and their soft
counterparts `wants-cmd` / `wants-lib` (declared but not checked, for files
that work without them), make up a file's **dep block** — everything it needs
before its first definition. `DEPS` reads that block and reports it against
this machine without loading anything:

```
> deps sdl3
sdl3.fs
  require ffi.fs            loaded
  require graphics.fs       found
  needs-lib libSDL3.so.0    MISSING -- see help install
sdl3.fs will not load: 1 requirement missing.
```

It follows `require` into the files named there, and prints a nested file's
section only when something in it is missing. See `help deps`.

### Executable Scripts (`#!`)

A Forth file can be run directly as a Unix executable script. Give it a
`#!` first line pointing at the interpreter, make it executable, and run
it:

```
#!/usr/bin/env basicforth
.( Hello from BasicForth) cr
bye
```

```
$ chmod +x hello.fs
$ ./hello.fs
Hello from BasicForth
```

BasicForth ignores a leading `#!` line (only the first line, and only an
exact `#!` — a leading `#` decimal literal such as `#10` is unaffected).
Error line numbers still count the shebang as line 1, so they match the
file's physical lines.

Notes:
- End the script with `bye` (or `0 bye-code`); otherwise BasicForth enters
  the interactive REPL after the script runs.
- If the script hits an error (an undefined word, a failed parse, a stack
  underflow, a bad memory address, `ABORT`, …), BasicForth prints the diagnostic and exits with a
  non-zero status instead of dropping into the REPL — so a Forth utility fails
  like any other Unix program. (Errors while loading `core.fs` still drop to
  the REPL, since a broken bootstrap is a development problem, not a script
  failure.)
- **A file that ends in the middle of a definition** — a missing `;` — counts
  as one of those errors. It reports the unfinished word
  (`game.fs: definition not closed: draw-ship (missing ;)`) and abandons it,
  so an interactive session comes back at a working prompt rather than
  silently compiling everything you type next.
- `core.fs` is still loaded from the current directory or `BASICFORTH_PATH`,
  so set `BASICFORTH_PATH` if the script is run from an arbitrary directory.
- With `#!/usr/bin/env basicforth`, `basicforth` must be on your `PATH`;
  alternatively use an absolute path to the binary.
- The startup banner is printed only when BasicForth enters the interactive
  REPL (a script ending in `bye`/`bye-code` exits first) and only when stdout
  is a terminal, so a script run as a utility produces clean output whether its
  output goes to a terminal, a pipe, or a file.
- `basicforth -v` (or `--version`) prints the version **line** and exits
  immediately. Unlike the startup banner it is not gated on a terminal, so it
  works through a pipe, and it is always exactly one line — the banner's other
  two lines are deliberately kept out of it so scripts can parse it. At the
  REPL, the `version` word prints that same line.

The interactive banner is three lines:

    *** BasicForth v0.12.0 (Linux/x86-64) ***
    Copyright (C) 2026 Brandon Blodget.  No warranty; type `license'.
    Type `help' for the manual, `tutorials' to learn, `bye' to exit.

`license` prints the copyright and warranty notice in full. It is built into
the binary rather than read from the `LICENSE` file, so it still works from an
installed copy with no source tree — a banner that names a word must never be
able to fail. BasicForth is free software under the GNU General Public License,
version 2; the complete text ships as `LICENSE` in the source distribution.

### Command-Line Arguments

Scripts can read their arguments, mirroring gforth:

| Word | Stack | Description |
|------|-------|-------------|
| `argc` | ( -- a-addr ) | variable: number of arguments (`argc @`) |
| `argv` | ( -- a-addr ) | variable: pointer to the argument vector |
| `arg` | ( u -- c-addr u ) | the uth argument as a string; `0 0` if out of range |
| `next-arg` | ( -- c-addr u ) | return the next argument and consume it; `0 0` when none remain |
| `shift-args` | ( -- ) | drop the first argument, decrementing `argc` |

The auto-loaded script itself is removed from the vector at startup, so a
script's own first argument is `arg[1]` and the first `next-arg`. `arg[0]`
is the interpreter name. Both of these pass `level1.txt` as the first
argument:

```
basicforth game.fs level1.txt        # game.fs is the script
./game.fs level1.txt                 # shebang launcher, same result
```

### Exiting With a Status

`bye-code ( n -- )` exits with status `n` (visible to the shell as `$?`)
and prints nothing, so a utility's output is not corrupted. Plain `bye`
exits 0 and says `Goodbye!`, except in a script whose output goes to a file
or a pipe, where it says nothing.

```forth
matched? if  0 bye-code  else  1 bye-code  then
```

A script that errors before reaching `bye`/`bye-code` exits with status `1`
automatically (see the Notes above), so you only need an explicit `bye-code`
to return a *specific* status on success or on a handled condition.

See `examples/echo.fs` for a small Unix utility (a Forth `echo`) that uses
`next-arg` and `bye-code`.

### Writing to stdout, stderr, and files

`TYPE` and `EMIT` always write to standard output. To target a specific
stream — in particular standard error, so error text stays out of a utility's
real output — use the file-output words. A *fileid* is a raw OS file
descriptor; the three standard streams are predefined:

| Word | Stack | Description |
|------|-------|-------------|
| `stdin` | ( -- 0 ) | the standard-input fileid (0) |
| `stdout` | ( -- 1 ) | the standard-output fileid (1) |
| `stderr` | ( -- 2 ) | the standard-error fileid (2) |
| `write-file` | ( c-addr u fileid -- ior ) | write `u` bytes to `fileid` |
| `write-line` | ( c-addr u fileid -- ior ) | write `u` bytes plus a newline |

Both return an `ior` (I/O result): `0` on success, otherwise the positive
`errno` (e.g. `9` = `EBADF` for a bad descriptor). For example, a utility that
reports a problem without corrupting its stdout:

```forth
: warn ( c-addr u -- ) stderr write-line drop ;
: main ... ok? 0= if  s" input out of range" warn  1 bye-code  then ... ;
```

(`S"` also works interpreted — at the prompt it returns the string in a
transient buffer, so `s" input out of range" warn` is fine outside a
definition too.)

Note: `write-file`/`write-line` loop over `write(2)` until **all** the bytes are
written, so a short write never silently truncates output; the `ior` is non-zero
only on a real error.

See `examples/lines.fs` for a small utility that writes its data to stdout and
its diagnostics to stderr, so `./lines.fs a b > out` leaves clean data in `out`
while the log stays on the terminal.

### Reading and Writing Files

Files are opened by name and accessed through a *fileid* (a raw OS file
descriptor, the same kind of value as `stdin`/`stdout`/`stderr`). These follow
the ANS File-Access wordset:

| Word | Stack | Description |
|------|-------|-------------|
| `r/o` `w/o` `r/w` | ( -- fam ) | access method: read-only / write-only / read-write |
| `bin` | ( fam1 -- fam2 ) | binary mode — a no-op on Linux |
| `open-file` | ( c-addr u fam -- fileid ior ) | open an existing file |
| `create-file` | ( c-addr u fam -- fileid ior ) | create or truncate, then open (mode 0666) |
| `close-file` | ( fileid -- ior ) | close |
| `read-file` | ( c-addr u1 fileid -- u2 ior ) | read up to u1 bytes; u2 = actual, 0 at end of file |
| `read-line` | ( c-addr u1 fileid -- u2 flag ior ) | read one line (≤ u1 chars); newline not stored; flag false only at end of file |
| `file-size` | ( fileid -- ud ior ) | size in bytes, as a double |
| `reposition-file` | ( ud fileid -- ior ) | the next read or write starts at byte ud |
| `rename-file` | ( c-addr1 u1 c-addr2 u2 -- ior ) | rename/replace file1 → file2 (atomic) |
| `delete-file` | ( c-addr u -- ior ) | delete a file (not a directory) |

Every operation returns an `ior` (`0` success, else the positive `errno`).
A typical read-a-whole-file-in-chunks loop:

```forth
create buf 4096 allot
: dump ( c-addr u -- )
    r/o open-file if drop exit then        ( fileid )       \ bail on open error
    >r
    begin  buf 4096 r@ read-file drop  dup 0>  while         ( u2 )
        buf swap stdout write-file drop
    repeat drop
    r> close-file drop ;
```

`read-line` returns one line per call into a buffer — the newline (and a CR
immediately before it) are not stored, and `flag` is false only once end of
file is reached with nothing left to read, which is the loop's stop signal. At
most `u1` characters are stored, so size the buffer for your longest line; a
line longer than `u1` fills the buffer and the rest of that line is discarded,
so the next call starts at the following line.

```forth
create line 256 allot
: cat-lines ( c-addr u -- )
    r/o open-file if drop exit then        ( fileid )       \ bail on open error
    >r
    begin  line 256 r@ read-line drop  while                 ( u2 )
        line swap stdout write-line drop   \ write-line re-adds the newline
    repeat drop
    r> close-file drop ;
```

`create-file` pairs with `write-file` (above) to produce files. See
`examples/cat.fs` for a complete Forth `cat` — args → `open-file` → `read-file`
loop → `write-file` to stdout → `close-file`, with errors on stderr and a
non-zero exit on failure. `examples/cat-lines.fs` is the same program written
with `read-line`/`write-line` instead, so you can compare the byte-exact and
line-oriented styles side by side (the line version normalizes CRLF to LF).
`examples/sort.fs` goes further: it slurps a file with `file-size`/`read-file`,
sorts the lines with `compare`, and writes `<name>_sorted.<ext>` with
`create-file`/`write-line`.

### Dynamic memory

The dictionary is a fixed arena, so for large or variable-size buffers there is
a heap — memory obtained from the kernel on demand (via anonymous `mmap`) and
kept separate from the dictionary. It is the standard ANS MEMORY wordset:

| Word | Stack effect | Meaning |
|------|--------------|---------|
| `allocate` | ( u -- a-addr ior ) | reserve `u` bytes; `ior` 0 on success, else the `errno` (and `a-addr` 0) |
| `free` | ( a-addr -- ior ) | release a block from `allocate`/`resize` |
| `resize` | ( a-addr1 u -- a-addr2 ior ) | change a block's size, preserving contents up to the smaller of old/new; may move it |

`allocate` of `0` bytes is rejected with a non-zero `ior` (nothing is
allocated). On a `resize` failure the original block is unchanged and
`a-addr2 = a-addr1`. Allocations are page-granular (rounded up to 4 KB), so the
heap suits a handful of large buffers rather than many tiny ones.

```forth
1024 allocate  ( a-addr ior )
if   drop                  \ failed: discard the (zero) a-addr
     ." out of memory" cr
else ( a-addr )
    dup 42 swap !          \ use the block...
    free drop              \ ...then return it
then
```

`examples/tac.fs` (the Unix `tac` — print stdin's lines in reverse) is the
worked example: a pipe's size is unknown, so it slurps stdin into an
`allocate`d buffer that doubles with `resize` whenever it fills, then emits the
lines back-to-front and `free`s it. It has no fixed input limit, in contrast to
`sort.fs`, which relies on `file-size` and a fixed buffer.

### Saving your work — modules

The words you define are a **module** you can save to a named file and load
back, like 1980s BASIC's `SAVE "GAME"` / `LOAD "GAME"`:

```
> : greet ." hello!" cr ;
> : double dup + ;
> save mygame.fs
saved to mygame.fs
> bye
$ basicforth mygame.fs     # later — open the module
> greet
hello!
```

`basicforth <file>` opens a module (defines its words, makes it the current
file); mid-session, `load <file>` does the same; `new` clears to a blank slate.
A bare `save` re-writes the **current file** wherever it lives (it's remembered
as an absolute path, so `cd` can't move it); `save <name>` is "save as" in the
current directory.

`save` records the *source* of your definitions (not a memory image), so a module
file is a readable, editable Forth file. Only definitions are captured —
transient actions like `5 double .` are not. The saved file **replays to
exactly the live session**: the file text is kept as-is (comments and layout
survive) and your definitions append in the order you typed them. A plain `:`
redefinition *appends* — earlier words keep the definition they captured
(Forth is **hyper-static**; that's a feature, like a local rebinding). A word
changed with **`edit`** is different: that's a *fix*, so its definition is
replaced where it stands and edit history never accumulates — saving twice
writes a byte-identical file. Capture is interactive-only: a piped script
captures nothing. (There is no `compact`: fixes don't accumulate, and
deduping deliberate rebindings would change what earlier words mean.)

For an edit/compile/run loop, type bare **`edit`** (no word name): it opens the
current module file in your editor and `reload`s it when you save and quit
(untouched → no reload). Or edit the file in another terminal and type `reload`
yourself to pull the changes in (it forgets the module and re-reads the current
file).
Files stay pure definitions (the `-session`/`reload`/`load`/`save` lines are never
written into them). When you have unsaved changes, `new`/`load`/`bye` ask
"save first? (y/n)" at the terminal before discarding (`reload` doesn't — it
always pulls from disk; pipes and scripts never prompt). See `docs/Persistence.md`
for the full module model and limitations (notably: variable/value *contents* are
not persisted, only the definitions).

#### Setup lines — `keep`

`save` keeps a line that changed your program — one that defines a word, or one
that fills dictionary space like the rows of `,` after a `create`. A line that
does neither only made something *happen*, so it stays out of the file. `keep`
overrides that for one line:

```
> 320 180 sdl-open  keep       \ the module reopens its window when it loads
> 1000 hi-score !  keep        \ a variable's contents, otherwise lost
```

The line is written verbatim where you typed it. Those are the two cases it's
for: setup the module needs on load, and a `variable`'s contents (a `value` set
with a direct `to` is saved already). `keep` acts only at the keyboard, so the
copy saved in your file is an inert token when the module reloads.

#### Starting and stopping — `on-start` / `on-stop`

Reloading a module forgets its words and replays the file, so everything the
file builds comes back. What doesn't come back is anything the module was
*holding* — a window, an audio device, an open file. The handle lived in a
`value`, the rollback took it, and the resource is still there with nothing left
to reach it. Define either of these names and BasicForth will call them:

```
> : on-start  320 180 sdl-open ;    \ after the module's file is (re)read
> : on-stop   sdl-close ;           \ before its words are forgotten
```

`on-start` runs at startup, after `load`, and after every `reload` — including
the ones `edit` and `:e` do for you. `on-stop` runs first on the way down, while
the handles are still valid, which is why it can't be replaced by a line at the
top of your file (that runs *after* the rollback, too late).

With both defined you can `:e` a word while the program is running and the
window closes, reloads and reopens by itself. Both are optional, and a hook that
fails reports rather than aborting the reload.

### Looking at a definition (`see`)

`see <name>` prints the source of a word's most recent definition — exactly what
you typed, comments and all:

```
> : square dup * ;   \ a number times itself
> see square
: square dup * ;   \ a number times itself
```

It covers words you define interactively this session (it reads the same capture
log as `save`). A redefinition shadows the earlier one, and `see` works for any
defining word, not just `:`. See `docs/See.md`.

### Listing your words (`.module`)

`words` lists the entire dictionary — every built-in plus your own, hundreds of
names. Usually you only want to see *your* words, so `.module` lists just the
ones you've defined on top of `core.fs` — your module — newest first, with a
count:

```
> 22 constant W   variable score   : tick  score @ 1+ score ! ;
> .module
3 words in this module (newest first):
tick score W
```

It's the BASIC `LIST` — *"what have I built so far?"* — and it counts every kind
of definition (`:`, `variable`, `constant`, `defer`, …). The module's own file
counts too, when you start with one or `load` it. Words from other files, such as
a library you `require`, are only counted:

```
> .module
11 words in this module (newest first):
try-score load-best save-best best add-line count-lines count-line show buf must fid
and 81 from disasm.fs, shellutil.fs
```

### Finding references (`uses`)

Where `.module` lists your words and `see` shows one definition, `uses
<word>` greps across them — it lists the module words whose source mentions
`<word>` as a whole word (case-insensitive), so you can answer *"if I rename
this, what do I touch?"*:

```
> uses score
score is used by: tick
```

Like `see`, it finds each word's source either way — from the interactive
capture log for words you typed, or from the file for words loaded as a startup
argument, via `load`, or via `include` — so it covers everything
`.module` lists. It skips `<word>`'s own defining line.

Anonymous actions count too: a `:noname … ; is x` group that is the current
action of a deferred word is scanned like any definition and reported by the
word it powers:

```
> uses score
score is used by: tick (:noname is on-win)
```

A superseded group — one whose deferred word has since been re-bound — is dead
code and is not listed. And `uses x` on the deferred word itself skips `x`'s
own binding group, just as a named word's own definition is skipped.

### Forgetting definitions (`marker`)

`marker <name>` sets a restore point in the dictionary. Running `<name>` later
forgets `<name>` and everything defined after it, reclaiming the space — the
standard way to undo a batch of definitions and the basis of an
edit/compile/run loop.

```
> marker -work
> : double  dup + ;
> 5 double .
10
> -work          \ forget double and -work itself
> double
? double         \ gone
```

By convention marker names start with `-`. See `docs/Marker.md` for details
(nesting, what is and isn't reclaimed, and the planned tie-in with sessions).

### Deferred words (`defer` / `is`)

`defer <name>` creates a word whose behavior you set — and can change — later
with `is`. It lets you write the high-level structure first and fill in (or swap)
the parts without recompiling the callers:

```
> defer play
> : game  ." [" play ." ]" cr ;   \ compiles now; play is deferred
> :noname ." stub" ; is play
> game
[stub]
> : real  ." REAL" ;
> ' real is play                  \ swap the action; game is NOT recompiled
> game
[REAL]
```

`is` is state-aware like `to`, so it works inside definitions too. An
uninitialized deferred word aborts with a message if run. See
`docs/Deferred_Words.md`, and `docs/Redo.md` for recompiling ordinary words.

### Recompiling a word (`redo`)

Because compiled calls are baked in, redefining a leaf word does not change words
already compiled to call it. `redo <name>` recompiles `<name>` from the source
you typed, so it picks up the redefined leaf:

```
> : setup ." OLD" cr ;
> : snake setup ;
> : setup ." NEW" cr ;   \ improved leaf
redefined setup
> snake
OLD                       \ still the old setup
> redo snake
redefined snake           \ redo's whole job is redefinition
> snake
NEW                       \ recompiled against the new setup
```

`redo` works on words defined at the REPL this session; for file-loaded words it
points you to edit-and-`reload`, and primitives have no source. See
`docs/Redo.md`.

## Calling C Libraries (FFI)

`require ffi.fs`, then `dlopen` a library, `dlsym` a function, and `(ccall)`
it with up to 6 integer/pointer arguments in C parameter order:

```
> require ffi.fs
 ok
> : pid ( -- n ) s" libc.so.6" dlopen s" getpid" dlsym >r 0 r> (ccall) ;
 ok
> pid .
48213  ok
```

This is how the SDL3 graphics backend reaches the display. C code has no
safety net — see `help ffi` and `docs/FFI.md`.

## Graphics (2D in a window)

Software 2D drawing presented in an SDL3 window (or on the raw console on a
desktop-less system). Pixels, lines, rectangles, circles, and color-keyed
sprites, all clipped; `sdl-scale` sets the pixel size — a 320×180 surface at
scale 4 fills a 1280×720 window with big crisp pixels (and 1/16 the drawing
work):

```
> require sdl3.fs
 ok
> s" Demo" sdl-title
 ok
> 4 to sdl-scale  320 180 sdl-open
 ok
> sdl-frame  black clear  yellow 160 90 40 fill-circle
> white 0 0 320 180 rect  red 0 0 319 179 line  sdl-show
 ok
```

Each frame draws from scratch between `sdl-frame` and `sdl-show`, which paces
the loop to `sdl-fps` (default 60) — so a `begin ... until` game loop needs no
timer of its own. `sdl-title` names the window and works before or after
`sdl-open`; without it every window is called `BasicForth`. See `help graphics`
and `help sdl3`, `docs/Graphics.md`, and the demo `examples/bounce.fs`.

## Sound (SDL3 audio)

Square-wave tones through the default playback device, queued so your code
keeps running while they play:

```
> require sound.fs
 ok
> snd-open drop  440 200 tone  beep  snd-wait  snd-close
 ok
```

`tone ( freq ms -- )` returns immediately; `snd-wait` blocks until the queue
drains (use it before `bye`). With no device open the sound words are silent
no-ops — games open with `snd-open drop` to run soundless on a system with
no audio instead of aborting. See `help sound` and `docs/Sound.md`; the
bouncing-ball demo `examples/bounce.fs` blips off the walls.

## Recoverable Errors (catch / throw)

An `abort` or an uncaught `throw` clears the stacks and returns to the prompt
(an ordinary typo does not — a word the interpreter cannot find leaves your
stack as it was). `catch` runs a
word while trapping that: it returns 0 if the word completed, or the thrown
code with the stacks restored, and your code keeps control — so a game can
close its window and audio device on the way out instead of aborting with
them open:

```
> : risky  true abort" went boom" ;
 ok
> ' risky catch .
went boom
-2  ok
> : game  ['] play catch  snd-close sdl-close  throw ;
```

`throw ( n -- )` raises a code for the nearest `catch` (`0 throw` is a no-op,
so `allocate throw`-style ior checks read naturally); uncaught, it resets to
the REPL like `abort`. `abort` and `abort"` are throws themselves (-1/-2), so
`catch` traps them too. See `help catch` and `docs/Exceptions.md`.

## Looking Under the Hood (dis)

`see` shows a word's source; `dis` shows the machine code it compiled to,
decoded by the system's `objdump`. Colon words are listed from the
dictionary with every `call` annotated with the word it targets, and a short
primitive that was copied in place as it is with its name — a readable view of what `:` actually built — and primitives are listed from the binary
itself:

```
> require disasm.fs
 ok
> : sq dup * ;
 ok
> dis sq
sq: 8 bytes at 0046BBE0 (dictionary)
  46bbe0:  49 8b 07     mov    (%r15),%rax
  46bbe3:  4d 0f af f6  imul   %r14,%r14
  46bbe7:  c3           ret
 ok
```

`dup` and `*` are short, so `sq` calls neither. The first instruction sees that there is an
item, and the second multiplies the register that holds it by itself: the `dup` never goes to
memory. A word of your own that
is made of only a few others, as `sq` is, goes into the words that use it in the same way.
A longer one is called. If it comes last it is jumped to, and returns
straight to whoever called the definition.

Works on both architectures (objdump does the decoding). `dis` also knows
where the compiler keeps data in the code — the 8 bytes after a `call lit`, a
string's length+characters after its runtime call — and prints those spans
as data instead of letting the decoder chew them into garbage:
`\ s" hi there"`, and `['] dup` reads as `\ xt: dup`.
A plain number needs none of that: it compiles to an immediate, so the
value is legible in the instruction itself. A `constant`, a `value`, a
`create`d word and a deferred word keep their data behind their code, and
`dis` shows it there: `\ pushes: 42`.
A definition that uses one of those does not call it: the
number or address is built in, and `dis` puts the word's name beside the
address. See `docs/Disassembler.md`, or take the interactive lesson:
`tutorial machine-code`.

## How Fast Is It (time)

`time <word>` runs a word and prints the wall clock it took, so the other
half of "look under the hood" is one line away:

```
> : bench 1000000000 0 do loop ;
 ok
> time bench
0.203 s
 ok
```

A billion iterations in 0.20 s — `do`/`loop` compiles fully inline and keeps
its index in registers, so an empty loop is two instructions, takes about half
the time of unoptimized C and is about 5× as fast as gforth-fast. Put one `1+` in the body
and it is still 0.20 s: a short primitive is compiled into the loop and not called, and
`dis` shows you exactly that. So is what a short word of your own is made of, and
short code after a `does>`. A longer
one, or one with an `if` in it, is called, which adds a few
tenths of a nanosecond each time.

`time` leaves the stack as it found it, so words that take arguments work
(`50000000 time spin`) and results come back normally. Its resolution is
one millisecond; time fast things by running them in a loop.

`docs/Performance.md` has the full cross-system table, the annotated
disassembly behind each number, and the optimizer work that is planned.

## Built-in Help

BasicForth can browse its own documentation. Point `BASICFORTH_DOCS` at one or
more directories of `*.md` files (colon-separated, like `BASICFORTH_PATH`):

```
$ BASICFORTH_DOCS=docs/Language-Reference:docs/Tutorials:docs/Guides ./basicforth
> help                           \ list the topics, three to a row
Language-Reference
  Arithmetic           Comparison           Compiler
  ...
Guides
  Install
Tutorials:  type  tutorials  to list the interactive tutorials.

help <topic>  - that topic's summary       (help stack)
help <word>   - one word's entry           (help allot)
> help stack                     \ a topic: its summary + at-a-glance table
# Stack Manipulation
...
> help allot                     \ a word: just its reference entry
Memory:

## allot ( n -- )
Reserve `n` bytes of dictionary space (advance `here`). ...
> apropos dup                    \ which topics mention "dup"?
Stack (Language-Reference)
Snake (Tutorials)
```

- Each directory in `BASICFORTH_DOCS` is a **section**, named by the directory's
  last path component. Bare `help` lists every `*.md` topic under its section
  header — except the Tutorials section, which `tutorials` lists instead.
- `help <topic>` finds `<topic>.md` case-insensitively, folding `-`/`_`, and
  prints the page's summary: its preamble up to the first `## ` entry.
- `help <word>` scans the reference pages for the `## ` entries documenting
  that word and prints each one — `help allot`, `help to`, `help ;`;
  `help begin` shows all three `begin …` loop forms. Each page's group of
  entries opens with a `<Topic>:` header naming the page it came from —
  the place to `help` for the related words.
- `apropos <keyword>` lists the topics whose file contains `<keyword>`
  (case-insensitive substring match), each labeled with its section.
- Long output pages a screenful at a time — space for the next page, `q` to stop.
- On a terminal the pages are rendered: headings and `**bold**` come out bold,
  `*italic*` italic, `` `code` `` and the indented examples cyan. Piped output stays plain text,
  byte-identical to the file.

If `BASICFORTH_DOCS` is unset, each word prints `(BASICFORTH_DOCS not set)`.
See `docs/Help_System.md` for details.

### Interactive tutorials

Where `help` prints and returns, `tutorial` walks a lesson **one step at a
time** and returns to the prompt after each step, so you can try the examples
before moving on:

```
> tutorial Snake                \ start a lesson (case-insensitive name)
...
[ step 1:  next   back   step [n] = replay/jump   end-tutorial ]
> next                          \ next step    (back = previous, step = replay)
> step 7                        \ jump straight to step 7
```

Each step opens on a cleared screen (interactive sessions only). `step` reprints
the current step — handy after running something that drew over it — and
`end-tutorial` leaves the tutorial without touching anything you defined. To
resume a lesson later, note the step number in the footer and start with
`tutorial Snake 10` — or keep a bookmark in your module: `11 value tstep`
(persisted by `save`, updated with `to tstep`), then `tutorial Snake tstep`.

Steps are split on the file's `## ` headings, so any docs file can be walked this
way. See `docs/Tutorial_System.md`.

`tutorials` lists what ships, one title per line (a *lesson* is just a short
tutorial — one topic, ten minutes; a *project* builds a whole program):

- `tutorial Arrays` — your first data structure: `create`, `allot`, `cells`,
  and the loop/index idiom, in about ten minutes.
- `tutorial Strings` — text as an address/length pair: `s"`, `type`, slicing,
  comparing, and keeping a copy in your own buffer.
- `tutorial Files` — write lines to a file, read them back, add to the end, and
  keep a best score that is still there the next time you start.
- `tutorial Snake` — learn the language *bottom-up*, one small word at a time,
  until the last word is the whole game. Finished program: `examples/snake-mini.fs`.
- `tutorial Chase` — learn to *design* a game *top-down*: sketch the whole shape
  first with `defer`, run the empty skeleton, then fill in the parts and give each
  monster its own swappable brain. Finished program: `examples/chase.fs`.

## Shell-Like Words

Navigate and inspect the filesystem from the REPL without leaving BasicForth:

```
> pwd                            \ print the current directory
/home/you/project
> ls                             \ list the current directory (or: ls <dir>)
core.fs   notes.txt   src
> cat notes.txt                  \ dump a file to stdout (more <file> to page it)
remember to feed the snake
> cd src                         \ change directory; bare `cd` returns to startup
> pushd /tmp                     \ save the current dir and cd to another
> popd                           \ return to the saved dir (dirs lists the stack)
```

| Word | Stack | Meaning |
|------|-------|---------|
| `pwd` | ( -- ) | print the current working directory |
| `cd` | ( "dir" -- ) | change directory; **bare `cd`** returns to the startup directory; `cd ~` expands `~` to `$HOME` |
| `ls` | ( "[dir]" -- ) | list a directory (current by default), one entry per line |
| `cat` | ( "file" -- ) | write a file to stdout |
| `more` | ( "file" -- ) | page a file a screenful at a time (`page` already means clear-screen) |
| `pushd` | ( "dir" -- ) | save the current directory, then `cd` to `<dir>` |
| `popd` | ( -- ) | return to the most recently `pushd`-ed directory |
| `dirs` | ( -- ) | list the directory stack: current first, then saved (top first) |

- `cd` changes the **real process directory**, so relative `include`,
  `open-file`, and `save <name>` agree with it. Bare `cd` (no argument) returns
  to the startup directory. (A bare `save` still rewrites the current module
  wherever it lives — its path is remembered absolute — so `cd` can't move it.)
- A failed command (missing file/directory, bad path) prints an error and
  signals failure — the REPL shows the message and **no `ok`** — rather than
  silently succeeding.
- Paths come from the next word, so they cannot contain spaces yet.

See `docs/Shell_Words.md` for details.

### Running real Linux programs (`sh`)

The words above are small built-ins. For everything else — flags, pipes, `git`,
`grep`, any installed program — **`sh`** runs the rest of the line as a real
shell command:

```
> sh ls -la                      \ GNU ls with flags (the built-in ls takes none)
> sh grep -n drift chase.fs
> sh git status
```

With no command, `sh` opens your own shell; type `exit` to come back to
BasicForth. The built-in words only look around, so this is also the way to move,
copy or delete files.

`sh` goes through `/bin/sh -c`, so pipes, globs, and `$VARS` all work, and the
whole line is the command (no single-word path limit). Output goes to the
terminal and nothing is captured to your module. The underlying primitive,
`(system) ( c-addr u -- status )`, returns the command's exit status for use in
code. BasicForth runs these as separate programs (spawn, not link), so it stays a
small static binary. See `docs/Shelling_Out.md`.

To capture a command's output in code (or feed its stdin), use
`open-pipe ( c-addr u fam -- fileid ior )`: with `r/o` the fileid reads what
the command prints (via the ordinary `read-line`/`read-file`), with `w/o` it
writes to the command's stdin. Finish with
`close-pipe ( fileid -- wretval wior )` — it also reaps the command and
returns its exit status. See `docs/Shelling_Out.md` for examples.

## The Prompt

BasicForth presents an interactive prompt:

```
> 
```

Type Forth expressions and press Enter. Type `bye` to exit.

### Line Editing

At a terminal the prompt is a small line editor: move the cursor with the
**left/right arrows**, jump to the start/end with **Ctrl-A/Ctrl-E**, and
insert or delete (Backspace) anywhere in the line. The **up/down arrows** recall
previous lines from the command history, which you can edit before pressing
Enter. A line wider than the terminal **scrolls sideways** instead of wrapping.
**Ctrl-D** on an empty line exits like a typed `bye` — including the save-first
prompt when there's unsaved work.

**Ctrl-C** stops a running program and returns to the prompt. Everything you
defined is still there, so an endless loop costs nothing:

```forth
: hello  begin ." Hello, World! " again ;
hello                       \ press Ctrl-C
```

At the prompt it gives up the line you were typing. It does not exit: use `bye`
or Ctrl-D. A program can catch it to clean up after itself (`help catch`).

A `:` definition can span several lines; while one is open the prompt becomes
`... ` until `;` closes it. **`edit <word>`** opens an existing definition in your
editor (`$VISUAL`/`$EDITOR`/`vi`); when you save and quit, BasicForth **splices
the new text into the module file** and **reloads the module**, so the change is
on disk and every caller is rebuilt — multi-line formatting preserved. (The
reload resets runtime state — variables and values return to their file-time
contents.) If you leave without changing the file (vi's `:q!`, for example),
nothing happens: `edit` compares the file to what it wrote, not just the
editor's exit status. On a **deferred word**, `edit` follows the binding: a
`:noname` action opens *its* source (the reload re-binds the defer), a named
action points you at that word, an uninitialized defer tells you to `is` it
first.
**`define <word>`** is `edit` for a word that doesn't exist yet: it opens the
editor on a `: word` / `;` template, and the saved definition is compiled and
logged like one typed at the prompt (an existing word is refused — use
`edit`). **`:e <word>`** is `edit` without the editor: retype the definition
inline (multi-line works) and on `;` the file is spliced and reloaded — or
type **`cancel;`** to abandon the definition mid-way (works for a plain `:`
too; nothing is defined or spliced). **`delete <word>`** is `:e` with nothing
as the replacement: the word's newest definition is spliced **out** of the
file and the module reloads (`deleted word`). Deleting a word you just
redefined brings the previous definition back — the undo the `redefined`
note invites; deleting a word something else calls surfaces the dependent
as an honest `? name` on reload. Bare **`edit`** (no name) opens the
whole module file and `reload`s it on change. **`list`** pages your whole
program, BASIC-style — the file image, so words defined since the last
`save` are in the listing too, and a scratch session lists before it saves.
See `docs/Line_Editor.md` for the full key list and details.

## Numbers

BasicForth parses number literals in several bases. The default base is
decimal (10), controlled by the `BASE` variable.

### Decimal

Plain digits are parsed in the current base (decimal by default):

```
> 42
= 42
> 0
= 0
```

The `#` prefix forces decimal regardless of the current base:

```
> #99
= 99
```

### Hexadecimal

The `$` prefix selects base 16. Hex digits A–F are case-insensitive:

```
> $FF
= 255
> $ff
= 255
> $1A3
= 419
```

### Binary

The `%` prefix selects base 2:

```
> %1010
= 10
> %11111111
= 255
```

### Negative Numbers

A `-` sign can appear before or after the base prefix:

```
> -7
= -7
> -$10
= -16
> $-10
= -16
```

Both forms are equivalent.

### Invalid Input

If the input cannot be parsed as a number, BasicForth reports an error:

```
> hello
  Not a number
> $GG
  Not a number
> %2
  Not a number
```

Digits are validated against the current base — `G` is not a valid hex digit,
and `2` is not a valid binary digit.

## Stack

BasicForth uses a data stack to pass values between words. Numbers are pushed
onto the stack as they are entered. `help stack` is the full reference; the
table below is the handful you reach for constantly, and `## Locals` below
covers what to do when juggling them stops being readable.

### Stack Words

| Word         | Effect             | Description                   |
|--------------|--------------------|-------------------------------|
| `DUP`        | `( a -- a a )`     | Duplicate top of stack        |
| `DROP`       | `( a -- )`         | Remove top of stack           |
| `SWAP`       | `( a b -- b a )`   | Exchange top two items        |
| `OVER`       | `( a b -- a b a )` | Copy second item to top       |
| `.S`         | `( -- )`           | Display the stack (non-destructive) |
| `CLEARSTACK` | `( ... -- )`       | Discard everything on the stack |

See `help stack` for the full set of stack manipulation words.

## Locals

Three arguments is roughly where `rot swap over` stops being readable. `{: … :}`
takes items off the stack and gives them names for the rest of the definition:

```
> : tween ( a b pct -- n )  {: a b pct :}  b a -  pct 100 */  a + ;
 ok
> 0 100 50 tween .
50  ok
```

The line is now the formula. Written by juggling it is `>r over - r> 100 */ +`,
where the `>r` and the `over` are bookkeeping rather than arithmetic — a name
stays available whether or not you have used it already, so nothing needs
parking or copying.

Names are listed in stack order, deepest first, the same order you write a
stack comment in. Names after `|` take nothing from the stack and start at zero
— a counter or accumulator belonging to the word rather than its caller — and
anything after `--` is ignored, so the declaration can carry its own stack
comment and stop it drifting: `{: x1 y1 r1 x2 y2 r2 -- flag :}`. `to` writes a
local, following the same resolution order as reading one.

A reference is **open-coded** — a memory load written into your word, never a
call — which is what makes locals worth having at all: a call there would have
made them far slower than the juggling they replace. On x86-64 a word with no call, branch or
loop after `{:` as a rule pays nothing for them: its locals stay in the registers and stack cells they came in.
Any other word, and every word on ARM64, does pay something: the
frame has to be built and released, and a reference is a load, with one instruction more on x86-64
and two on ARM64 for the first one after a call or a branch, to find the frame.
`dis` shows both, and `tests/bench-locals.fs` measures them.

Locals live on their own per-thread stack, so they neither use nor disturb the
return stack, and a worker cannot reach another thread's frames. `{:` may appear
once per definition, where no control structure is still open. `tutorial Locals`
works through all of it; `help locals` is the reference, and `docs/Locals.md`
records the design and the measurements.
