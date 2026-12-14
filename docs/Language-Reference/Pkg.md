# Pkg — Installing, Listing and Removing Packages

Installing a package, from a checkout on this machine or by name from a
source you have added; seeing what is installed and what is on offer;
moving an installed package to a newer commit and back; and removing a
package again.
These words live in `pkg.fs`:

    require pkg.fs

The same words are available from a shell as the `chip` command: `help chip`.

At a glance:

    pkg-install <path> ( "path" -- )      link a checkout into the package root
    pkg-install <name> ( "name" -- )      fetch a package a source offers, and link it
    pkg-remove <name>  ( "name" -- )      unlink what pkg-install recorded
    packages [<name>]  ( ["name"] -- )    what is installed and on offer, or one package
    add-source <name> <address>           trust a source, and fetch what it offers
    sources            ( -- )             the sources you have added
    remove-source <name>                  stop using a source
    refresh            ( -- )             fetch every source's list again
    upgrade [<name>]   ( ["name"] -- )    move to the commit a source now pins
    rollback <name>    ( "name" -- )      back to the commit before the upgrade
    pkg-yes            ( -- flag )        true: never ask (y/n)
    pkg-root           ( -- c-addr u )    the package root
    pkg-bin            ( -- c-addr u )    where commands go

A package is a directory holding a `package.info` and a `src/`, with optional
`docs/Packages/*.md`, `docs/Tutorials/*.md` and `bin/<name>`. What each of
those becomes once installed, and why the package root is laid out the way it
is, is in the installing guide: `help package-root`.

Installing from a checkout copies nothing. **The checkout is the installed
copy**, reached through links — edit it and the installed package changes
with it. Installing by name fetches a copy of its own, at one exact commit.

## pkg-install ( "path-or-name" -- )
Install a package: the one at a path on this machine, or one a source offers
by name (below). Relative paths are taken from the current directory, and a
leading `~/` is expanded.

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

**By name.** A word with no `/` in it that is shaped like a package name is
looked up in your sources (`help add-source`):

    > pkg-install greeting
    From brandon, pinned at 3a490f5c.
    Fetching https://github.com/bblodget/basicforth-greeting ...
    Installing greeting:
      clone   -> /home/you/.basicforth/packages/greeting/3a490f5c...
      lib     -> /home/you/.basicforth/lib/greeting
      page    -> help greeting::lang-ref
      lesson  -> tutorial greeting::tutorial
    Install? (y/n) y
    greeting installed.

The package's repository is cloned **at the commit the source pins**, a full
40-digit commit id, into `packages/<name>/<commit>/` under the package root,
and the clone is checked to be at that commit before anything reads it. It is
then linked exactly as a checkout is. The fetch comes before the question,
because the plan is read off the tree; it writes only inside
`packages/<name>/`, runs nothing, and is taken away again if you answer `n`
or the package is refused.

By name it refuses when:

- no source offers the name, or more than one does (it names them)
- the package is already installed. `upgrade` is what moves an installed
  package to a newer commit
- the repository, at that commit, calls itself something else in its
  `package.info`

**A package directory right here wins.** If the word you typed is also a
directory in the current directory holding a `package.info`, that checkout is
what gets installed, and the plan says which source it is hiding:

    > pkg-install dark-star
    Installing dark-star from /home/you/Dev/dark-star:
      (the local directory here, not the dark-star that source brandon offers)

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

For a package installed from a checkout only links are removed, never what
they point at — the checkout is untouched.

A package installed by name also has its clone deleted, shown as a `delete`
line in the plan. That is the one recursive delete, so it is checked harder:
the clone must not be a link, its name must be a commit id, and its parent
must be `packages/<name>/` inside the real package root with no link
standing in for any directory on the way.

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
List the installed packages and what your sources offer, or show one package.

    > packages
    local:
      dark-star  installed  A sliding-robot puzzle game: 25 decks of power cells
    brandon:
      dark-star             A sliding-robot puzzle game: 25 decks of power cells
      greeting   installed  say hello -- a worked example of a BasicForth package

Each group is where its packages come from. `local` is checkouts on this
machine. A source's group is everything that source offers, marked
`installed` when you have it from there, and `outdated` when the source now
pins a different commit from the one you installed (`upgrade` moves it). A
package installed from a source that has since dropped it is listed last,
under its own heading.

The listing reads each source's list as it is on this machine. `refresh`
fetches the lists again.

With a name, the one package, and what to type to use each thing it
installed:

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

A package installed by name also shows the `repo` it was cloned from and the
`commit` it is at, and after an upgrade the commit that was `kept`. One that is only on offer shows what the source says about
it, and `not installed`; if two sources offer the name, both are shown.

A description is printed with any control characters replaced by `?`.

How the package root is laid out: `help package-root`.

## add-source ( "name" "address" -- )
Add a source: a git repository that lists packages. This is the trust
decision, so it says so and asks.

    > add-source brandon https://github.com/bblodget/basicforth-packages
    Adding a source is a decision to trust it. Packages from here run with
    your permissions, and a source can change what it offers at any time.
    Add brandon? (y/n) y
    brandon: 2 packages.

`name` is yours to choose, under the same rule as a package name. The
address may be `https://`, `ssh://`, `git@host:path` or an absolute path on
this machine. git also accepts address forms that run a command, so anything
else is refused — and the same check is applied to every address a source's
manifest gives for a package.

Run it again with the same name and address to **refetch** what the source
offers. That does not ask: the source is already trusted. A different
address for a name you already have is refused: `remove-source` it first.

A source is a repository with one file at its top, `packages`, holding a
block of `Key: value` lines per package:

    Package:     greeting
    Description: say hello -- a worked example of a BasicForth package
    Version:     0.1
    Repo:        https://github.com/bblodget/basicforth-greeting
    Commit:      3a490f5be36327392d3625b0c795bcf8877de69e

`Commit:` must be all 40 digits of a commit id. A tag can be moved by its
owner and a short id is only a prefix, so neither says which tree you get.
An entry whose name, address or commit id fails its check is not offered,
and `add-source` reports how many were passed over.

## sources ( -- )
List the sources you have added, with their addresses.

    > sources
      brandon  https://github.com/bblodget/basicforth-packages

The list is the file `sources` in the package root, one line per source: the
name, a tab, the address. Each source's repository is kept beside it, in
`index/<name>/`.

## remove-source ( "name" -- )
Stop using a source: take it off the list and delete its fetched manifest.

    > remove-source brandon
    Removing source brandon:
      address  https://github.com/bblodget/basicforth-packages
      delete   /home/you/.basicforth/index/brandon
      installed from it, and staying installed:
        greeting
    Remove? (y/n) y
    brandon is no longer a source.

Packages you installed from it are not touched. Each is a copy at one commit
and goes on working; `packages` lists them under "no longer offered by a
source", and `pkg-remove` takes them out as usual.

## refresh ( -- )
Fetch every source's list again.

    > refresh
    Refetching brandon...
    brandon: 2 packages.

Nothing installed changes. A package whose source now pins a different
commit shows as `outdated` in `packages`, and stays where it is until you
`upgrade` it. A source that cannot be fetched keeps the list it had, and the
others are still fetched.

`add-source` on a source you already have refetches that one source.

## upgrade ( ["name"] -- )
Move an installed package to the commit its source now pins.

    > upgrade dark-star
    Fetching https://github.com/bblodget/basicforth-dark-star ...
    Upgrading dark-star:
      commit   af941498 -> 7c2e91d0
      version  0.1 -> 0.2
      clone   -> /home/you/.basicforth/packages/dark-star/7c2e91d0...
      page    -> help dark-star::levels
      kept     /home/you/.basicforth/packages/dark-star/af941498...
    Upgrade? (y/n) y
    dark-star upgraded.
      rollback dark-star                  to go back to af941498

The plan shows only what moves: the commit, the version if it changed, and
any page, lesson or command the new commit adds or drops. Answer `n` and the
fetched clone is removed.

**`upgrade` does not fetch the lists.** It acts on what `packages` shows, so
what you read is what you are asked about. Run `refresh` first to learn of
newer commits; with nothing outdated, `upgrade` says so.

With no name it goes through every outdated package, asking about each.

**The clone it moves away from is kept**, so `rollback` works without the
network. One earlier commit is kept: the next upgrade deletes the older one,
and the plan says so with a `delete` line.

A package installed from a directory has no pin to move. A `git pull` in that
directory is its upgrade, and `pkg-install` on it again links any new page.

Before fetching anything, `upgrade` checks the package's links and clone
against its record, as `pkg-remove` does, and stops if they disagree.

## rollback ( "name" -- )
Return a package to the commit it was at before its last upgrade.

    > rollback dark-star
    Rolling back dark-star:
      commit   7c2e91d0 -> af941498
      version  0.2 -> 0.1
      unlink   /home/you/.basicforth/docs/Packages/dark-star::levels.md
      kept     /home/you/.basicforth/packages/dark-star/7c2e91d0...
    Roll back? (y/n) y
    dark-star rolled back to af941498.
      rollback dark-star                  to return to 7c2e91d0

It uses the clone the upgrade kept, so it fetches nothing. The commit it
leaves is kept in turn: a second `rollback` goes forward again, and so does
`upgrade`, also without fetching.

After a rollback the package shows as `outdated`, because its source still
pins the newer commit.

If the kept clone has been deleted there is nothing to go back to;
`rollback` says so and drops its record of it.

## pkg-yes ( -- flag )
A value. `true to pkg-yes` makes these words proceed without asking — for a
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

A package installed by name has its source in place of `local`, and one more
line, for the clone and the repository it came from:

    greeting  package  /home/you/.basicforth/packages/greeting/3a490f5c...  brandon  0.1
    greeting  clone    /home/you/.basicforth/packages/greeting/3a490f5c...  https://github.com/bblodget/basicforth-greeting

After an upgrade there is a `kept` line as well, in the same shape as the
`clone` line, for the clone `rollback` returns to.

It is rewritten whole — to a temporary file, then renamed into place — so an
interruption leaves it entirely old or entirely new.
