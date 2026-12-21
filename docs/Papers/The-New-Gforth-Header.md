# The New Gforth Header

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed or built.

Paper: Bernd Paysan and M. Anton Ertl, "The New Gforth Header", EuroForth
2019, 16 pages. The sections cited below are 3, 4 and 6. The PDF and the
fuller reading notes are kept with the other papers, outside this
repository.

## What the Paper Says

Words come in kinds, and the compiler treats each kind differently. The old
Gforth header marked the kind with flags and code addresses, and `compile,`,
`to` and others tested them in chains of `if`s; a new kind of word meant
editing every chain. The new header makes each word an object: it points to
a table of methods, and `compile,` or `to` calls the word's own.

**xt and nt (3).** An xt stands for what a word does, an nt for its named
entry. They differ because names and actions do not match one to one:
`:noname` has no name, synonyms share an action, and `to` and `s"` act
differently interpreted and compiled. Gforth makes both the same address,
the code field. For a system that keeps headers apart from code, the paper
gives three choices:

- *xt and nt differ.* Simplest. Going from xt to nt is slow or needs a back
  pointer.
- *The name field address for both.* Headers cannot easily be dropped, and
  `execute` takes an extra step.
- *The code field address for both.* A synonym reports the original's name.

**Methods (4.2).** `compile,`, `(to)` (also used by `is`), `defer@`,
`does`, `name>interpret`, `name>compile`, `name>string` and `name>link`.
`execute` stays in the code field. `immediate` needs no flag: it makes
`name>compile` return `execute` in place of `compile,`.

`compile,` matters most: 98.8% of the primitives executed come from code it
generated. What it compiles must behave the same as running the word. For a
constant, in ARM64 instructions executed: 14 in the general form, 11 as a
`does>` word, 2 with the value compiled as a literal.

**Other points.**

- *Shared tables (4.6, 4.7).* Words with the same methods share a table:
  117 tables for about 4,000 words.
- *`to` (4.4).* `to x` compiles the address of `x`'s data and a store.
- *Hash table (4.8).* Lookups use a table outside the headers, built at
  startup from the links and rebuilt when needed.

**Results (6).** The goal was a cleaner design, not speed. Choosing what to
compile for a primitive fell from 235 cycles to 12, and the whole
`compile,` from 1013 to 985. `find-name` rose from 3184 to 3855. These are
compile-time costs; the paper does not time compiled programs.

## What It Offers BasicForth

Read against the source on 2026-12-21. The header holds the link, flags and
length, Flags2, the name, a code pointer, the code length and the source
fields. Flags2 holds a type code: ordinary, `defer`, `value` or `:noname`.
`to` and `is` test it, the old Gforth way. `compile,` ignores it and always
compiles a call.

1. **A `compile,` that chooses by type can start from Flags2.** A type for
   constants and one for variables, with a small table of compile routines
   indexed by type, and no growth of the header. A constant compiles its
   number. A value compiles a load from its cell, since the number can
   change. A hand-written sieve with its variables and constants as
   literals ran 5.4 times faster than the same sieve as written today
   (x86-64, 2026-12-21), which is the most this step could give that
   program.
2. **The snag: `compile,` gets only an xt, and the type is in the header.**
   The outer interpreter's compile path has the same gap, since `find`
   hands it an xt and a flag. Going from xt to header today is `(xt>nt)`,
   a walk of the whole dictionary. Either the header found is kept in hand
   for the compile step, or there is a quick way back from an xt.
3. **A middle step, if types are not enough:** one header field holding
   each word's own `compile,` routine, which would let a user-defined word
   supply its own.
4. **The hashed dictionary can be a side table.** The TODO's measurement
   (2026-12-14) has lookups at close to 90% of a load. A table beside the
   dictionary, built from the links as Gforth's is, leaves the header
   alone. New words go at the front of their bucket, and `marker` can
   simply trigger a rebuild.
5. **Keep xt and nt apart.** The xt is the plain code address and the
   header points to it. That suits leaving headers out of a standalone ELF
   (`docs/WildIdeas.md`, Option D), and it is the simplest of the paper's
   three choices for a system that splits code from data.

Of less use now: full method tables, and `addr`, which `variable` already
covers. `+to` is already in `core.fs`.

## Related

- [How to Implement Words (Efficiently)](How-to-Implement-Words-Efficiently.md):
  why inline constants and variables are faster, with measurements.
- [Sections](Sections.md): where code and data go once they are apart.
