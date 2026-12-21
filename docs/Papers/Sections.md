# Sections

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed or built.

Paper: M. Anton Ertl, "Sections", EuroForth 2016, three pages. The sections
cited below are 2.1, 2.2, 3 and 4. The PDF and the fuller reading notes are
kept with the other papers, outside this repository.

## What the Paper Says

A section is a region of memory that grows at its end, as the dictionary
does, with its own start, end and pointer (what `here` returns). Assemblers
and linkers have had several for decades. Forth has mostly had one.

**Building one thing in the middle of another (2.1).**

- *String and float literals.* The usual form compiles a call followed by
  the data; the called word finds the data through its return address and
  moves the return address past it. That costs a misprediction, about 20
  cycles. Jumping over the data avoids the misprediction and makes the code
  bigger. Data in another section avoids both. The paper's example is a
  float literal in VFX on Ivy Bridge: 48 cycles inline, 6.5 out of line.
- *Quotations.* `[: ... ;]` compiles one definition inside another. Gforth
  jumps over it. Quotations nest, so this needs a stack of sections.
- *Local names*, needed only until the definition ends, and *recognizers*
  that create a temporary word.

**Separating code and data (2.2).** Data stays in the ordinary dictionary
and code moves to its own section. Systems without sections pad between
code and data instead. VFX pads to 32 bytes; 64 is needed on recent Intel
CPUs, and where padding is missing a loop can cost 350 to 500 cycles per
iteration in VFX and SwiftForth.

**The words (3).** `.sections` lists them. `next-section` and
`previous-section` move along a stack of sections, and `here` and `allot`
act on the current one. `extra-section ( size "name" -- )` makes a named
stack. Each task needs its own section pointers.

**Saving an image (4).** The hard part. Gforth folds every section into one
image. The other choice, described as untested, is one ELF section per
Forth section at a fixed address.

## What It Adds to the Words Paper

[How to Implement Words (Efficiently)](How-to-Implement-Words-Efficiently.md)
says to keep code away from written data. This one says how: data stays
where it is and code moves; literals inside definitions move too, not only
the cells of variables and `does>` words; and 64 bytes is the padding that
works where there is no split.

## What It Offers BasicForth

Read against the source on 2026-12-21. The dictionary is one region,
`dict_space`, with HERE in R13 on x86-64 and X21 on ARM64, and code and data
are compiled into it side by side.

Three steps, in the order suggested:

1. **Pad as a stopgap.** `create` aligns a body to 8 bytes. A body padded to
   its own 64-byte line, before and after, should lose the false sharing
   with no split, at up to about 126 bytes per variable. The backing is the
   earlier measurement: a store in the line next to running code cost 135
   cycles, one line away 10.5. Padding itself has not been tried.
2. **Keep `s"` text out of line.** `forth_s_quote_runtime` pops its return
   address, moves it past the string and returns, so every `s"`
   mispredicts: 28.5 cycles for `s" abc" 2drop`. With the text in a string
   area, `s"` compiles as two literals. Strings are never written, so this
   can come before the full split.
3. **Split with data staying put.** `here`, `,`, `allot` and `create` keep
   their meaning. Only the compiler writes to the code section, through its
   own pointer, so the one HERE register becomes two. `>body` has to look
   up the body where today it assumes the body follows the code.

Of less use:

- Local names already live in `locals_names`, outside the dictionary.
- `save` writes source, so the image-saving half does not apply. It would
  apply to a standalone ELF (`docs/WildIdeas.md`, Option D).
- The user words can wait. The engine needs two or three regions, not a
  stack. Quotations are what would call for the stack.

## Ideas From the Reading

Each is recorded where it belongs:

- Quotations, `[: ... ;]`, and a section per module: `docs/TODO.md`, under
  "Bigger than a week".
- A standalone ELF written from the compiled dictionary, and a J1 target:
  `docs/WildIdeas.md`.
