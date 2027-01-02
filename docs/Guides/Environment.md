# Environment

Every variable BasicForth reads, what it does, and what happens when it is
unset. **Nothing here is required.** An installed binary works with an
empty environment — it derives where its files live from the path of the
running binary — and a checkout works once `setup.sh` is sourced. These are
the overrides for when the defaults are wrong.

At a glance:

    BASICFORTH_PATH       where include / require look for .fs files
    BASICFORTH_DOCS       where help / apropos / tutorial look for .md pages
    BASICFORTH_PACKAGES   your own package directory (default ~/.basicforth)
    BASICFORTH_BIN        where pkg-install puts a package's command
    BASICFORTH_SESSION    force the interactive session on or off
    BASICFORTH_EDITOR     force the line editor on or off
    BASICFORTH_OPTIMIZE   0 turns the compiler's optimizations off
    VOICE_ENGINE_CMD      the command `voice` shells out to
    VISUAL / EDITOR       which editor `edit` opens
    HOME                  `cd ~`, and the default package directory
    PATH                  searched by `needs-cmd`

The sections — each of these is `help <topic>`:

    search          where include, require, help and apropos look
    packagedir      your own package directory
    session         forcing the interactive session on or off
    editing         which editor `edit` opens, and the line editor
    unoptimized     turning the compiler's optimizations off
    speaking        the command `voice` shells out to
    display         SDL: X11 or Wayland, no window at all, the ibus hang
    system          HOME and PATH
    setup           what `. ./setup.sh` exports, and why
    precedence      why the environment beats an installed binary

## search

**`BASICFORTH_PATH`** — colon-separated directories that `include` and
`require` search. Two directories are tried ahead of it and are not part of it:
the directory of the **file doing the requiring**, then the **current
directory**. Beside-first is what lets an installed package load its own
siblings — its `require art.fs` finds *its* `art.fs`, not one that happens to
sit where you are standing. At the prompt there is no file being loaded, so the
current directory is the first thing tried. An empty entry in the list, from a
leading, trailing or doubled `:`, is skipped.

**`BASICFORTH_DOCS`** — colon-separated directories that `help`, `apropos`,
`tutorials` and `tutorial` search. A directory's *role* comes from its last
path component: one named `Tutorials` holds lessons and is left out of `help`'s
topic listing, one named `Guides` may use single-word headings, and anything
else is a reference section listed under that name.

**Unset?** An installed binary derives both from its own location —
`<prefix>/bin/basicforth` implies `<prefix>/share/basicforth/{forth,docs}` — so
`help` and `require` work under `env -i`. A checkout has no such structure, so
without `setup.sh` you get built-in primitives and no documentation.
A binary that finds no `core.fs` says so as it starts, with
`core.fs not found - only built-in primitives are available`; set
`BASICFORTH_PATH` to the directory that holds it (`src/forth` in a checkout).

## packagedir

**`BASICFORTH_PACKAGES`** — the root of your own package directory, default
`$HOME/.basicforth`. It names the directory itself, not its parent, so
`BASICFORTH_PACKAGES=/opt/bf` means `/opt/bf/lib`.

Three directories under it are appended to the searches above, if they exist:

    lib/<package>/      the package's own files; `require <package>/<file>.fs`
    docs/Packages/      a .md page here answers `help`
    docs/Tutorials/     a lesson here is listed by `tutorials`

**Appended, never prepended** — nothing you install can shadow a library, help
topic or lesson that ships with BasicForth, and a copy in the directory you are
working in still beats both. (A file being loaded searches beside itself before
any of this; see `BASICFORTH_PATH` above.)

**`BASICFORTH_BIN`** — where `pkg-install` links a package's `bin/<name>`,
default `$HOME/.local/bin`. The one place an install writes outside the
package directory; point both variables at scratch directories to try an
install without touching your own (`help pkg-install`).

Point it at a directory that does not exist and the whole mechanism sits out.
That is not a workaround; it is how the test suites stay independent of
whatever the person running them has installed. Set neither it nor `HOME` and
the same applies. See `help package-root`.

## session

**`BASICFORTH_SESSION`** — overrides the terminal check that decides whether
you get an interactive session. `0` forces it off; **any other value, including
an empty one, forces it on**; unset keeps the default, which is "on when stdin
is a terminal".

Useful when driving BasicForth from a script or a test harness that wants REPL
behavior without a terminal attached.

## editing

**`BASICFORTH_EDITOR`** — the same shape of override for the line editor
(history, arrow keys, the continuation prompt). `0` forces it off, any other
value forces it on, unset means "on when stdin is a terminal". Turning it off is
what keeps piped input and script loading behaving like plain reads.

**`VISUAL`, then `EDITOR`, then `vi`** — which external editor `edit` and
`define` open, in that order. Set `VISUAL` if you have both and they disagree.

## unoptimized

**`BASICFORTH_OPTIMIZE`** — `0` turns the compiler's optimizations off;
any other value, or unset, leaves them on. It is read before `core.fs`
loads, so the whole system is compiled that way, not only your words:

    BASICFORTH_OPTIMIZE=0 basicforth

To turn them off for a few definitions in a running session, use the word
`optimize` (`help optimize`).

With them off a word in a definition is compiled as a plain call, all but
numbers, strings, locals, control flow, `i` and `j`:
no number is folded into the word that uses it, no short word is copied
in place, and every definition ends in a return. The same program runs
slower, and its code is about the same size.

Two uses. `dis` then shows a definition one call per word, which is
the easiest listing to read (`tutorial Machine-Code`). And a program
that behaves differently with them off points at the compiler, which is
worth a bug report.

One difference is expected. With them on, a definition that ends by
calling a word jumps to it and uses no return-stack space, so a word
that ends by calling itself can repeat without limit. With them off
each of those calls takes a cell of the return stack, two on ARM64, and a
deep enough run of them overflows it.

## speaking

**`VOICE_ENGINE_CMD`** — the command template `voice.fs` runs to turn text into
a WAV. Nothing binds BasicForth to a particular speech engine; the template
takes `%o` for the output file and `%t` for the text. `setup.sh` builds one for
piper when piper is on your `PATH`, and clears it when it is not. See
`help engines`.

## display

Not read by BasicForth, but they change what it does through SDL, and both are
worth knowing about:

**`XMODIFIERS=@im=none`** — skips the X input-method handshake, which can hang
`SDL_Init` on a desktop with a wedged ibus. `setup.sh` sets it.

**`SDL_VIDEO_DRIVER`** — which video driver SDL uses: `x11`, `wayland`,
`kmsdrm`, or several with commas between them, tried in order. Unset,
`sdl-open` asks for `x11,wayland,kmsdrm`. X11 is first because a Wayland
desktop checks that each window still answers, and a window does not answer
while BasicForth waits at the prompt: with `wayland`, GNOME may say that
`basicforth` is not responding. Nothing is wrong, and **Wait** closes the
message.

**`SDL_VIDEO_DRIVER=dummy`** — runs the graphics words with no window at all.
This is how the lesson suite exercises the drawing lessons on a machine with no
display, and it is a good way to smoke-test a game without one.

## system

**`HOME`** — expanded by `cd ~`, and the default root of the package directory
above. Unset, `cd ~` leaves the token alone and fails rather than guessing.

**`PATH`** — walked by `needs-cmd` when a library declares it needs an external
program. BasicForth reads it the way a shell does, so a `needs-cmd objdump`
finds the same `objdump` your shell would.

## setup

`setup.sh` sets these, from the checkout it lives in:

    BASICFORTH_HOME     its OWN record of the checkout root -- see below
    PATH                PREPENDS the build directory for this machine, so
                        `basicforth` runs from anywhere
    BASICFORTH_PATH     src/forth, then examples
    BASICFORTH_DOCS     Language-Reference, Tutorials and Guides

And these two, which deliberately do *not* come from the checkout:

    XMODIFIERS          the constant @im=none -- see `display` above
    VOICE_ENGINE_CMD    only when `command -v piper` finds one, and UNSET
                        otherwise, so a value inherited from another checkout
                        cannot outlive the shell that set it. Never a path
                        inside a checkout: several worktrees source this file,
                        and one checkout's venv would then serve all of them

If it cannot find `src/forth/core.fs` it sets **nothing** and returns 1.
Sourcing it from outside a checkout is not a partial setup; it is no setup.
bash finds the checkout from the script's own path, from any directory. A plain
POSIX `sh` cannot, so there source it from the top of the checkout.

**It does not set `BASICFORTH_PACKAGES`,** deliberately. A checkout is not a
package directory, so a development shell uses `~/.basicforth` like any other.

**`BASICFORTH_HOME` is not read by BasicForth at all.** It is `setup.sh`'s own
record of the checkout root, and what it builds is `PATH`, `BASICFORTH_PATH` and
`BASICFORTH_DOCS` — nothing else. Do not confuse it with `BASICFORTH_PACKAGES`;
they are unrelated, and one names a source checkout while the other names your
package directory.

## precedence

The environment always wins over what an installed binary derives from its own
path. That is what lets a checkout with `setup.sh` sourced keep using the
checkout even with a copy installed system-wide, and it is why every test suite
sets these variables itself rather than trusting the machine it runs on.
