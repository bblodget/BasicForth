# MARKER — Dictionary Restore Points

`MARKER` creates a named restore point in the dictionary. Running that word
later "rewinds" the dictionary to the moment the marker was defined — forgetting
the marker and everything defined after it, and reclaiming the space. It is the
modern, standard replacement for `FORGET`, and the key tool for an
edit / compile / run loop.

## Word

| Word | Stack effect | Meaning |
|------|--------------|---------|
| `marker` | ( "name" -- ) | define `name`; running `name` later forgets `name` and all later definitions |

## Example

```
> marker -work
> : double  dup + ;
> : square  dup * ;
> 5 double .
10
> -work            \ forget double, square, and -work itself
> double
? double           \ undefined again
```

By convention marker names start with `-` (e.g. `-work`, `-session`), a visual
cue that the word *removes* things.

## What gets forgotten

Running the marker restores `HERE` (where the next data goes), the place of the next header, the code pointer,
`LATEST` (the newest-word pointer) and the end of the string space to their values
from just before the marker was created. So everything defined *after* the marker — words, `variable`s,
`create`d data, the marker itself — is forgotten, and `HERE` returns to exactly
its earlier value, making the space available again:

```
> here marker -m : a 1 ; : b 2 ; -m here =  .
-1                 \ HERE is bit-for-bit back where it started
```

Markers nest naturally: running an *outer* marker also forgets any inner markers
(and their definitions) made after it.

## Caveats

- A marker only rewinds the dictionary. It does **not** undo side effects — files
  written, variables in the heap, terminal output, etc.
- After a marker runs, any words you defined after it are gone; holding an
  execution token (`'`) to a forgotten word and then executing it is undefined.
- Markers are forward-only restore points. To partially roll back, place several
  markers and run the earliest one you want to keep *below*.

## Relation to modules (SAVE / LOAD)

The module system uses this idea for its edit/compile/run loop. Rather than
writing a marker into the module file, BasicForth records a restore point at the
end of `core.fs`; `-session` rewinds to it (forgetting the whole module) and
`reload` does `-session` + re-`include` of the current module file. So the file
stays pure definitions and is cleanly reloadable after a hand-edit. See
[Persistence.md](Persistence.md).

## How it works

`MARKER` is defined in `core.fs` with `CREATE ... DOES>`, much like `CONSTANT`,
but its body is a dictionary record, taken *before* `CREATE` builds its own
header, and on execution it goes back to that instead of fetching:

```forth
create (mark-rec)  (dict-record) allot
: marker ( "name" -- )
    (mark-rec) (dict-save)
    create  (mark-rec) here  (dict-record) dup allot  move
  does> ( body -- )  (dict-restore) ;
```

Three small assembly primitives back it (both architectures):

- `(dict-record) ( -- u )` — the size of a record.
- `(dict-save) ( a -- )` — note in the record at `a` where the dictionary is.
- `(dict-restore) ( a -- )` — go back to it.

What is in a record is described under "Dictionary Records" in
[Compiler.md](Compiler.md). No rollback in the system moves a pointer in any other
way.

When the marker runs, `(dict-restore)` moves the pointers back; the marker's own
header, record and code are then above them, and the next definition overwrites
them.
