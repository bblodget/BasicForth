# Help System — Docs Browser (`help` / `tutorials` / `apropos`)

BasicForth can browse its own Markdown documentation from the REPL. The docs
browser reads the `*.md` files in the directories named by the `BASICFORTH_DOCS`
environment variable; `help` is the front door.

## Words

| Word | Stack effect | Meaning |
|------|--------------|---------|
| `help` | ( -- ) | list every topic, three to a row, grouped by section (the Tutorials section is left to `tutorials`) |
| `help <topic>` | ( "topic" -- ) | print the topic's **summary**: the page's preamble — title, short intro, and "At a glance" table |
| `help <word>` | ( "word" -- ) | print that word's reference entries — every `## ` block naming it, on whatever pages document it |
| `tutorials` | ( -- ) | list the interactive tutorials (start one with `tutorial <name>`) |
| `apropos` | ( "keyword" -- ) | list the topics whose file contains `<keyword>` (case-insensitive), each labeled with its section |

## Resolution

`help <name>` tries a **topic first, then a word**:

1. **Topic**: `<name>` matches a `<topic>.md` file case-insensitively, folding
   `-` and `_` — `help help-system`, `help Help_System`, and `help HELP-SYSTEM`
   all find `Help_System.md`. On a match, the page's preamble is printed: top
   of the file to the first `## ` heading.
2. **Word**: otherwise the reference pages are scanned for `## ` headings that
   name `<name>` (case-insensitive), and **every** matching entry block —
   heading to the next `## ` — is printed. A word like `begin` heads three
   entries (`begin…until`, `begin…again`, `begin…while…repeat`); all three
   appear, in page order. Each page's group of entries opens with a
   `<Topic>:` header naming the page it came from — `help allocate` starts
   with `Memory:`, which is also where the related words live (`help
   memory`). One header per page, so a word documented on two pages shows
   two labeled groups. Tutorials sections are skipped in this pass; their
   `## ` headings are lesson steps, not word entries.

When neither matches: `no help for <name>  (try:  help  or  apropos <keyword>)`.

## The Page Convention

The browser does no Markdown parsing; it leans on the layout every
`docs/Language-Reference/*.md` page follows:

- The **preamble** — title, a short intro paragraph, and an indented
  "At a glance" table — runs from the top of the file to the first `## `
  heading. That is exactly what `help <topic>` prints.
- Each **entry** starts with `## <word(s)> ( stack-effect )` and runs to the
  next `## ` heading. A heading may name several words that share one entry
  (`## stdin stdout stderr ( -- fileid )`); the token scan stops at the `(`
  that opens the stack effect, so effect names like `n` or `flag` are not
  matchable words.
- **The stack effect is required, and is what marks the heading as an entry.**
  A `## ` heading without one is an ordinary prose section — `## Notes`,
  `## The heap` — and contributes no word names at all.

Keep new pages to this shape and they are automatically browsable.

### Why an entry must state its effect

Without that test every word of a prose heading registered as an entry, and a
collision **appends** rather than shadows — so `## See Also`, which appears in
29 reference pages, made `help see` print its real entry followed by 28
unrelated cross-reference blocks. `## Double and mixed precision` did the same
to `help and`, `## Errors come back as a value` to `help value`. Requiring the
effect fixed all of it without touching a page.

**A locals declaration is not a stack effect and must not be written as one.**
`## clamp {: n lo hi :}` does not document `clamp` — it is prose as far as the
index is concerned, and `help clamp` answers nothing. That is deliberate:

- `{: a b | c :}` leaves `c` off the stack entirely, so the effect is
  `( a b -- )`, not `( a b c -- )`;
- everything after `--` inside `{: … :}` is free-form text the compiler
  ignores, so nothing keeps it honest the way a stack comment is kept honest;
- it says nothing about what the word *leaves*, which is half of an effect.

Locals are how a word is built, not what it takes. `see` prints the definition
for a reader who wants the implementation. Even `{:` documents itself in stack
notation: `## {: … :} ( x1 … xn -- )`.

The reference-coverage audit is the backstop: a heading that loses its effect
makes its word undocumented, and the suite fails naming that word. That audit
re-implements the heading rule in `awk`, so **the two must be changed
together** — when they drifted apart, `## dup {: x :}` still read as
documenting `dup` while `help dup` answered nothing.

### Guides pages

`docs/Guides` holds the user-facing pages that are neither word references nor
lessons — installing, and whatever joins it. They follow the same shape for the
same reason: the preamble is what `help install` prints, so it has to work as a
summary, and it lists the sub-topics the way a reference page lists its words.

The difference is the headings. A reference entry names words and then opens a
stack effect, and the token scan stops at the `(`. A Guide has no stack effect
to stop at, so **every word of the heading becomes a topic name**. `## Get the
source` published `help Get` and `help source` — the second colliding with a
real word — which is why a Guide's headings are single tokens: `## clone`,
`## build`, `## libraries`. Pick one that no reference page already answers
(`next` belongs to Tools). The integration suite checks both properties.

## Sections

Each directory in `BASICFORTH_DOCS` is a **section**, named by the directory's
last path component. `help` groups its listing under one header per section,
and `apropos` tags each hit with the section it came from. A section named
`Tutorials` is the one exception: bare `help` points at `tutorials` instead of
listing it, so lessons don't crowd the reference topics.

A typical setup:

```
$ BASICFORTH_DOCS=docs/Language-Reference:docs/Tutorials:docs/Guides ./basicforth
```

## Configuration

Set `BASICFORTH_DOCS` to one or more directories of `*.md` files, colon-separated
(the same convention as `BASICFORTH_PATH`):

```
$ BASICFORTH_DOCS=docs ./basicforth
$ BASICFORTH_DOCS=docs:/usr/share/basicforth/docs ./basicforth
```

Empty segments (from a leading, trailing, or doubled `:`) are skipped. If the
variable is unset, every help word prints `(BASICFORTH_DOCS not set)`.

## Example

```
> help
Language-Reference
  Arithmetic           Comparison           Compiler
  Conditionals         Defining-Words       FFI
  ...
Guides
  Install
Tutorials:  type  tutorials  to list the interactive tutorials.

help <topic>  - that topic's summary       (help stack)
help <word>   - one word's entry           (help allot)
> help stack
# Stack Manipulation
...the page preamble, ending at its "At a glance" table...
> help allot
Memory:

## allot ( n -- )
Reserve `n` bytes of dictionary space (advance `here`). ...
> apropos dup
Stack (Language-Reference)
Snake (Tutorials)
```

Long output still pages a screenful at a time at a terminal
(space = next page, q = quit); piped output never pauses.

## How It Works

- **Directory enumeration** uses the `(getdents)` primitive, a thin wrapper over
  the Linux `getdents64` syscall, to read directory entries into a buffer and
  walk the `linux_dirent64` records (16-bit `d_reclen` at offset 16, the
  null-terminated `d_name` at offset 19). Only entries ending in `.md` are
  treated as topics.
- **The docs path** comes from the `(docs-path)` primitive, which returns the
  value of `BASICFORTH_DOCS` (address and length); `(each-dir)` splits it on `:`
  and runs a handler per directory.
- **Section listing** uses `(basename)` for the section name. `help` collects a
  directory's topic names into a heap buffer (the getdents buffer is reused
  across reads, so name pointers into it aren't stable), sorts them
  alphabetically, then prints them three to a row padded to the longest name.
- **Topic lookup** compares names with `(fd=)`, a case-insensitive equality that
  also folds `-`/`_`; the preamble pager `(page-preamble)` stops at the first
  `## ` line. **Word lookup** tokenizes each `## ` heading — `(head-word?)` —
  and `(page-entry)` prints every matching entry (each heading re-decides
  whether the lines after it print), scanning all pages even after a hit.
  The `<Topic>:` group header is printed lazily by `(hw-head)` — the scan
  streams, so a hit is only known once it is already inside the file; the
  page name is passed in via `(hw-t)`/`(hw-tn)` and the header prints just
  before the file's first matched heading, routed through the pager's row
  accounting so `--more--` pauses stay aligned.
- **Paging** reads the file with `read-line` and prints `screen-height - 1`
  lines before pausing for a key. The getdents buffer and the line buffer are
  allocated on the heap (`allocate`) on first use, so the feature adds very
  little to the dictionary footprint.

All of the helper words are internal (parenthesized names like `(getdents)`,
`(each-dir)`, `(page-entry)`); only `help`, `tutorials`, and `apropos` are
meant to be called directly.

## Markdown Rendering

On a terminal, help pages and tutorial steps are lightly rendered as they are
paged:

- `## ` headings print **bold** with the hashes stripped
- lines indented four or more spaces (the at-a-glance tables and code
  examples) print in cyan
- inline `` `code` `` spans print cyan, `**bold**` spans bold, and
  `*italic*` spans italic, with the markers stripped; a span closing inside
  another (code inside bold, italic inside bold) re-opens the survivor. A
  lone star in prose (`5 * 3`) opens nothing — a single `*` starts an
  italic span only when a printable character follows it. A span may go on
  over several lines, up to the end of its paragraph, list item or table row
- the `-- more --` pause bar prints in reverse video

The render pass lives in `(mk-line)`, called from the pager's one line-printing
choke point `(pg-line)`; no markdown knowledge exists in assembly. Each line
that set an attribute ends with a reset, so quitting mid-page never leaves the
terminal colored. Two gates keep non-interactive output exact:

- the render pass runs only when **stdout is a terminal** (`(otty?)`), so
  piped or redirected output is byte-identical to the file — tests and
  scripts depend on this;
- only pages known to be markdown opt in (the `(mk?)` flag, set by the help
  and tutorial pagers) — `more` and `list` page Forth source and stay plain.

`help` resets the attributes once before it prints anything, so a color or
background left on at the prompt does not reach the page's first line.

The attributes themselves are the user-facing words `color` / `background` /
`bold` / `reverse` / `normal` / `italic` (see `help terminal`), built on the
`(attr!)` primitive: a semantic request (0–15 = QBasic/VGA color, 16 bold,
17 reverse, 18 reset, 19 italic, 20–35 background color) that each platform maps to its own mechanism — ANSI SGR
on Linux, hardware attributes on a future framebuffer target.

## History

`help` replaced the original `man` / `topics` pair in v0.11.0: `topics`'s
listing became bare `help`, and `man`'s whole-file paging was split into the
topic-summary and per-word forms. `apropos` is unchanged.

## See Also

- `docs/Tutorial_System.md` — `tutorial` / `next` / `back`, an interactive walk
  through a docs file one `## ` step at a time, built on this same machinery.
- `docs/Language-Reference/Tools.md` — "Browsing the docs", what a user sees
  of this, and `docs/Guides/Environment.md` for the `BASICFORTH_DOCS`
  environment variable.
- `docs/Outer_Interpreter.md` — `INCLUDED` and file loading, which share the
  `BASICFORTH_PATH` directory-search convention that `BASICFORTH_DOCS` mirrors.
