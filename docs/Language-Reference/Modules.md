# Modules

Your interactive work is a **module**: the words you've defined on top of
core, which you can write to a file and load back (BASIC's `SAVE`/`LOAD`).
Definitions append; a word changed with `edit`/`:e` is *mutated* — replaced
where it stands in the file. What you type is captured when input is a terminal:
a piped script captures nothing. Full story: docs/Persistence.md.

At a glance:

    save <name>   ( "name" -- )    write the module to a file (bare: re-save)
    load <name>   ( "name" -- )    switch to a module file
    new           ( -- )           clear the module, clean slate
    list          ( -- )           page your whole program, unsaved lines too
    reload        ( -- )           re-read the current file from disk
    .module       ( -- )           list the words you have defined
    uses <name>   ( "name" -- )    which of your words mention <name>?
    edit <name>   ( "name" | -- )  revise a word in your editor (bare: the file)
    define <name> ( "name" -- )    write a new word in your editor
    :e <name> ...;                 retype one definition at the prompt
    delete <name> ( "name" -- )    remove a word from the module file
    redo <name>   ( "name" -- )    re-evaluate a word's source
    keep          ( -- )           save this line too, though it defined nothing
    on-start      ( -- )           you define it: runs after the module loads
    on-stop       ( -- )           you define it: runs before it is torn down
    -session      ( -- )           low-level: forget all module words

## save ( "name" -- )  /  save ( -- )
`save <name>` writes the module to `<name>` (relative to the current directory)
and makes it the current file; bare `save` re-writes the current file, which is
remembered as a full path, so a `cd` since then makes no difference. The
file text is kept byte-for-byte (comments, layout, every definition in order)
and the session's definitions and direct `is`/`to` assignments append in the
order they happened, so the file **replays to exactly the live state** — a
plain `:` redefinition appends (earlier words keep the binding they captured;
Forth is hyper-static). The exception: a word changed with **`edit`** is a
*mutation* — its definition is replaced where it stands, so edit history
never accumulates and saving twice is byte-identical. Writes atomically, so
a failure never corrupts an existing file.

## load ( "name" -- )
Open `<file>` as the module — forget the old one, load the new one, make it
current. Like `basicforth <file>`, mid-session. If you have unsaved changes it
asks "save first? (y/n)" at the terminal.

## new ( -- )
Clear the module — forget every definition, back to a clean slate (core only).
If you have unsaved changes it asks "save first? (y/n)" at the terminal.

## list ( -- )
Page your whole program at once — BASIC's `LIST`. It lists the *capture log*,
which is the file image: the text loaded from disk plus every line you have
typed since. So a word defined seconds ago lists like one read from the file,
and you can `list` before you have ever `save`d — a scratch session shows what
you have built so far. `q` stops the listing. Only an empty session has
nothing to show.

## reload ( -- )
Re-read the current file from disk — the edit/compile/run loop (`-session` then
re-load the current module file). It does not ask about unsaved work. (The
"save first?" question of `load`, `new` and `bye` is asked only at a terminal.)

## .module ( -- )
List just the words **you** have defined — the ones you typed and the ones in the
module's own file — newest first, with a count. The BASIC `LIST`: *"what have I
built?"*

Words from any other file, whether you or the module loaded it, are counted on a
last line and not listed, so a library does not bury your program.

    \ : sq dup * ;   variable n   .module
    \ 2 words in this module (newest first):
    \ n sq

    \ 11 words in this module (newest first):
    \ try-score load-best save-best best add-line ...
    \ and 81 from disasm.fs, shellutil.fs

## uses ( "name" -- )
List the module words whose source mentions `<name>` as a whole token
(case-insensitive) — a grep over your own definitions, handy before renaming
something. It reads each word's source the way `see` does — from the interactive
capture log for words you typed, or from the file for words loaded via a startup
argument, `load`, or `include` — so it covers everything `.module` lists, and the
words of other files that `.module` only counts.
`<name>`'s own defining line is not counted. A `:noname … ; is x` group that
is the current action of a deferred word is scanned too, reported as
`(:noname is x)`; superseded groups are skipped, and so is the binding group
of `<name>` itself when `<name>` is a deferred word.

    \ variable mcount  : step  mcount @ . ;  : tick  mcount 1+ . ;
    \ uses mcount
    \ mcount is used by: tick step

## edit ( "name" | -- )
`edit <word>` opens the word's source in your editor (`$VISUAL`, else
`$EDITOR`, else `vi`); saving and
quitting **mutates** the word — the file is spliced in place and reloaded, so
callers rebuild against the new definition. Bare `edit` opens the whole
current module file. The temp file is `<module>.edit.fs`, so editors
syntax-highlight it as Forth. Quit without changes and nothing happens
("edit: unchanged").

On a deferred word, `edit` follows the binding. A `:noname` action opens its
source. A named action is pointed out instead, and a word with no action yet
asks you to set one with `is` first:

    edit r    \ edit: r is deferred — its action is dup; edit dup instead

## define ( "name" -- )
`edit`'s creating twin: open your editor on a skeleton for a **new** word
named `<name>`, and append it to the module on save. Refused if the name
already exists (that's what `edit` is for).

## :e ( "name body... ;" -- )
Mutate a word by retyping it at the prompt — `edit` without the editor
round-trip, for one-line fixes. Same splice-and-reload semantics and guards
as `edit`. Abandon a half-typed `:e` with `cancel;`
(`help defining-words`).

    \ :e square  dup * ;      \ square replaced, callers rebuilt

**Type only the body — `:e` supplies the `:` and the name.** Reaching for the
familiar `: square dup * ;` after `:e square` would define a word inside a
word; a body that *starts* with `:` (or `:noname`) is refused, with the file
left untouched. Only that leading position is judged, so a colon anywhere else
in the body is ordinary text and passes — quoted (`[char] :`), inside a string
(`s" : " type`), or in a comment.

## delete ( "name" -- )
Remove `<name>`'s definition from the module file and reload — `:e` with
nothing as the replacement. Prints `deleted <name>`. Deleting a word you just
redefined **resurrects the previous definition** (the newest group is removed;
the reload replays the survivor) — the undo that the `redefined <name>` note
invites. A word that *called* the deleted one fails its replay line with an
honest `? name`, pointing at what to fix next. Only file-backed words qualify;
in a scratch session use `marker` or `new` instead.

    \ : greet ." hi" ;   save hello.fs
    \ : greet ." yo" ;         \ redefined greet
    \ delete greet             \ deleted greet — the ." hi" version is back

## redo ( "name" -- )
Re-evaluate a word's source — the text you typed when you defined it — layering
a fresh binding that picks up the *current* definitions of everything it calls.
The by-hand escape hatch when you've redefined a leaf and want one caller to
notice (hyper-static words otherwise keep the bindings they captured). It works
on words typed at the prompt. For a word from a file, edit the file and
`reload`; a primitive has no source.

    \ redo snake              \ recompile snake from its source

## keep ( -- )
Put **this line** in the module even though it changed no dictionary. `save`
records a line that defines a word or fills dictionary space; a line that does
neither only made something happen, and is left out. `keep` overrides that —
the line is written verbatim, where you typed it.

    \ 320 180 sdl-open  keep    \ the module reopens its window on load
    \ 1000 hi-score !  keep     \ a variable's contents, otherwise lost

Those are the two cases: **setup** the module needs when it loads, and **state**
a `variable` holds (a `value` set with a direct `to` is captured already). Rows
of `,` after a `create` do *not* need it — they move the dictionary pointer, so
they save on their own.

It can go anywhere on the line, not just last, and on a line already being
captured it does nothing. `keep` only acts at the terminal, so the copy written
into the file is an inert token when the module reloads — nothing to clean up.

## on-start on-stop ( -- )
Not words BasicForth defines — words **you** may define in a module, which it
then calls at the right moment:

    : on-start  320 180 sdl-open ;    \ after the module's file has loaded
    : on-stop   sdl-close ;           \ before its words are forgotten

`on-start` runs when the module is opened — at startup (`basicforth game.fs`),
after `load`, and after every `reload`, including the reloads that `edit` and
`:e` perform. Use it to (re)acquire whatever the module needs to run. To do
something on a real start only, ask `booting?` (below).

`on-stop` runs just before the module's words are thrown away, by `reload`,
`load`, `new` or `-session`. This is where you release things the *system* is
holding for you — a window, an audio device, an open file. Reloading rebuilds
everything in the file, but a handle stored in a `value` is zeroed by the
rollback while the resource itself lives on, unreachable. `on-stop` still has
the valid handle, so it can close it properly.

Both are optional; a module that defines neither behaves exactly as before. If
a hook fails it reports (`error in on-start hook: -4`) and the load continues —
a broken hook can't leave you with no module at all.

**A `:e` in an unsaved session runs the pair twice, and that is expected.** An
unsaved session is saved before it is mutated, and the save reloads; then the
splice reloads again. So `on-stop`/`on-start` run once per reload — two full
cycles — and a window is closed and reopened twice, which is the blink you see
on the first edit after typing something new. Nothing leaks: each `on-start`
is matched by an `on-stop`. Save first (or edit a clean session) and it is one
cycle. Keep the hooks **idempotent** for the same reason — acquire and release,
not "reset the score" or "start the music", since those would happen twice.

Careful with an `on-start` that never returns: it runs *during* the load, so a
bare `begin … again` never gives you a prompt back. A game loop with an exit
key is fine — the prompt returns when the loop does.

## booting? ( -- flag )
Ask, inside `on-start`, whether this load is **starting** the program or
starting it **over**. True at startup (`basicforth game.fs`) and for `load`,
which both take you from not running the program to running it; false for
`reload`, `edit`, `:e` and `delete`, which rebuild a module you already had.

    : on-start
        booting? if  play  then           \ launch, but only on a real start
        320 180 sdl-open ;                \ reopen the window every time

Without the guard the same line replays the game on every edit — twice per
edit, in fact, since a `:e` on an unsaved module reloads once to save and once
to splice. With it, `basicforth invaders.fs` starts the game once; you quit it
with its exit key, land at the prompt, and from there `:e` a word and try again
with `play` — the rebuild no longer drags you back into a fresh game. The
window survives the edit, since `on-start` reopens it every time, so the shape
you just changed is on screen the moment you redraw it.

`load game.fs` counts as a start, so it is also how you test the boot path
without leaving the session. Outside `on-start` the answer is always false.

## -session ( -- )
Low-level "forget the module's words" back to the end of `core.fs` — the helper
`new` / `load` / `reload` build on. Runs `on-stop` first, which is why every one
of those verbs releases the module's resources.

## See Also

- `tutorial Modules` — the ten-minute walk through this page: save, `list`,
  `:e`, `delete`, `reload`, `keep`, `on-start`.
- `help defining-words` — `:`, `cancel;`, `marker`.
- `help tools` — `see` / `words` / `sh`, and browsing these docs.
- docs/Persistence.md — the full module story: capture, the dirty-guard, limits.
- docs/Line_Editor.md — the editor integration (`edit`, `define`, `:e`).
- docs/Redo.md — `redo` and hyper-static binding, in depth.
