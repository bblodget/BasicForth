# Pkg — Installing, Listing and Removing Packages

Installing a package from a checkout on this machine, seeing what is
installed, and removing it again.
These words live in `pkg.fs`:

    require pkg.fs

At a glance:

    pkg-install <path> ( "path" -- )      link a checkout into the package root
    pkg-remove <name>  ( "name" -- )      unlink what pkg-install recorded
    packages [<name>]  ( ["name"] -- )    what is installed, or one package
    pkg-yes            ( -- flag )        true: never ask (y/n)
    pkg-root           ( -- c-addr u )    the package root
    pkg-bin            ( -- c-addr u )    where commands go

A package is a directory holding a `package.info` and a `src/`, with optional
`docs/Packages/*.md`, `docs/Tutorials/*.md` and `bin/<name>`. What each of
those becomes once installed, and why the package root is laid out the way it
is, is in the installing guide: `help package-root`.

Neither word copies anything. **The checkout is the installed copy**, reached
through links — edit it and the installed package changes with it.

## pkg-install ( "path" -- )
Install the package at `path`, a directory on this machine. Relative paths
are taken from the current directory, and a leading `~/` is expanded.

    > pkg-install ~/Dev/dark-star
    Installing dark-star from /home/you/Dev/dark-star:
      lib     -> /home/you/.basicforth/lib/dark-star
      page    -> help dark-star::instructions
      command -> /home/you/.local/bin/dark-star
    Install? (y/n) y
    dark-star installed.
      require dark-star/dark-star.fs      to use it here
      dark-star                           to run it from a shell
    dark-star/dark-star.fs
      require sdl3.fs           loaded
      ...
    dark-star/dark-star.fs: all 6 requirements met.

The plan is every link it will make, and nothing is touched until you answer
`y`. It then links `src/` as `lib/<name>`, each `docs/Packages/<page>.md` as
`docs/Packages/<name>::<page>.md`, each lesson likewise under
`docs/Tutorials/`, and `bin/<name>` as `<name>` in the command directory —
the one write outside the package root, and the reason it asks.

It ends by running `deps` on the package's entry file, so a missing library or
command is reported now rather than on the first `require`.

`package.info` is read as data, never executed, and only three keys matter
here: `Package:` (the name), `Version:`, and `Entry:` (a file under `src/`).
The name must be lowercase letters, digits and internal dashes, because it is
spliced into every path above — a name shaped like a path would land outside
the root, so one is refused. The same rule applies to a page's filename.

Run it again on a package that is already installed and it **refreshes**
the install. `src/` is one link to a directory, so a `git pull` in the
checkout is live at once; pages, lessons and the command are linked a file at
a time, and one the checkout has gained or lost since is what a refresh
catches:

    > pkg-install ~/Dev/dark-star
    Refreshing dark-star from /home/you/Dev/dark-star:
      page    -> help dark-star::levels
      unlink   /home/you/.basicforth/docs/Packages/dark-star::old-notes.md
    Refresh? (y/n)

It shows only the difference, asks once, and with nothing to change says so
and asks nothing. A link to take away is checked the way `pkg-remove` checks
it, and a recorded link deleted by hand is put back. A changed `Version:` is
recorded too.

It refuses, changing nothing, when:

- the name is already installed from a **different** directory —
  `pkg-remove` it first
- something else stands at a path it needs: a file, a directory, or a link to
  somewhere else. A link that **already leads to the same place** is adopted
  and recorded instead, which is how a layout made by hand before `pkg.fs`
  existed becomes a managed one: install over it.
- `package.info` is missing, names no valid package, or its `Entry:` is not a
  file under `src/`

If the package root did not exist yet it is created — and since the search
paths are set at startup, the new package is found by `require` and `help`
from the next session on. `pkg-install` says so when that is the case.

## pkg-remove ( "name" -- )
Undo a `pkg-install`: unlink everything it recorded for `name` and drop the
record.

    > pkg-remove dark-star
    Removing dark-star:
      unlink   /home/you/.basicforth/lib/dark-star
      unlink   /home/you/.basicforth/docs/Packages/dark-star::instructions.md
      unlink   /home/you/.local/bin/dark-star
    Remove? (y/n) y
    dark-star removed.

Only links are removed, never what they point at, and nothing is deleted
recursively — the checkout is untouched.

Every recorded path is checked **before** anything is deleted, and each has to
pass two tests: the manifest names it, and it still looks like what install
made — a symlink, in the directory install uses for that kind of entry, whose
name has the shape install gives, pointing where the record says. A path that
fails stops the whole remove and is named, because it means the manifest and
the disk disagree, and the manifest is a text file anything can edit. A
recorded link that is simply gone is not a disagreement: it is skipped, which
is how an interrupted install is cleaned up.

A package the manifest does not know cannot be removed — `pkg-remove` says it
did not install it. Links made by hand are adopted by installing over them
(see `pkg-install`), after which `pkg-remove` owns them too.

## packages ( ["name"] -- )
List the installed packages, or show one of them.

    > packages
    local:
      greeting   installed  say hello -- a worked example of a BasicForth package
      dark-star  installed  A sliding-robot puzzle game: 25 decks of power cells

`local` is where they came from: a checkout on this machine. With a name, the
one package, and what to type to use each thing it installed:

    > packages dark-star
    dark-star           local
      A sliding-robot puzzle game: 25 decks of power cells
      version  0.1
      home     https://github.com/you/dark-star
      from     /home/you/Dev/dark-star
      use      require dark-star/dark-star.fs
      page     help dark-star::instructions
      run      dark-star
      installed

Which packages are installed, and their links, come from the record
`pkg-install` keeps. The description, version and home page are read from the
package's own `package.info` each time, so they follow the checkout: edit that
file and the listing changes with it. If the file is gone the package is still
listed, with a note where its description would be.

A description is printed with any control characters replaced by `?`.

How the package root is laid out: `help package-root`.

## pkg-yes ( -- flag )
A value. `true to pkg-yes` makes both words proceed without asking — for a
script, or for a suite. The prompt reads a key, so with a pipe on standard
input the answer can also just be the next line.

## pkg-root ( -- c-addr u )
The package root: `$BASICFORTH_PACKAGES` if set, else `$HOME/.basicforth`.
The same rule startup uses to append `lib/` and the two docs directories to
the search paths. Point `BASICFORTH_PACKAGES` at a scratch directory to try an
install without touching your own.

## pkg-bin ( -- c-addr u )
Where a package's command goes: `$BASICFORTH_BIN` if set, else
`$HOME/.local/bin`. That directory is on `PATH` in a standard login shell; if
yours does not find an installed command, `help path` covers it.

## The manifest
`<root>/installed`, one tab-separated line per thing install made, so a later
`pkg-remove` knows both the path and what it pointed at:

    dark-star  package  /home/you/Dev/dark-star  local  0.1
    dark-star  lib      /home/you/.basicforth/lib/dark-star  /home/you/Dev/dark-star/src
    dark-star  command  /home/you/.local/bin/dark-star       /home/you/Dev/dark-star/bin/dark-star

It is rewritten whole — to a temporary file, then renamed into place — so an
interruption leaves it entirely old or entirely new.
