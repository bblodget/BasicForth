# Automatic Scoping of Local Variables

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
tried.

Paper: M. Anton Ertl, "Automatic Scoping of Local Variables", EuroForth
1994, seven pages on defining locals anywhere in a word, including inside
control structures, in what became Gforth. The PDF and the fuller reading
notes are kept with the other papers, outside this repository.

## What the Paper Says

- **The visibility rule.** A local is visible only in places that cannot
  be reached without passing through its definition.
  - After `if`, both branches see the locals from before it.
  - After `then`, only the locals both paths had are visible. A path that
    cannot get there, such as one that ended in `exit`, does not count.
  - At `begin` the compiler guesses that the current locals stay visible,
    checks the guess at `until` or `again`, and warns if it was wrong.
  - `scope ... endscope` ends visibility early.
- **Lifetime.** A local lives as long as it is visible, and its address is
  invalid after that.
- **Code.** Locals have their own stack. `again`, `until` and `then`
  adjust its pointer so that paths that meet agree; `if` and `begin` need
  no code.
- **Compiler data.** Each unfinished `if` or `begin` also holds the list
  of locals visible there, and a flag marks places that cannot be reached.
- **Style.** If a loop can define fresh locals, `to` is not needed. Each
  local then has one value, which is easier to read, analyze and optimize.
- **Speed.** Words with locals were 1.2 to 1.3 times slower in the
  threaded-code system of 1994. The author expects a good native compiler
  to put locals in registers.

## What It Offers BasicForth

Read against the source and `docs/Locals.md` on 2026-12-21. `{: ... :}`
has its frame on the return stack, with reads, writes and frames compiled
open-coded. A word has one declaration, outside control structures.

### Tail calls in a word with locals

The tail-call item in `docs/TODO.md` first ruled these out. That was
stricter than needed. The word can release its frame and then jump: the
called word takes its arguments from the data stack, and the release
compiled at `;` only moves the stack pointer. It would be unsafe only if
the address of a local could be passed on, and `{: ... :}` locals do not
give out addresses. What it costs the compiler: today the release is
compiled after the last call, so `;` has to take that call back, compile
the release, and then compile the jump.

### Inlining a word that has locals

This needs nested frames and not the visibility rules. An inlined word
builds its frame at its start and releases it at its end, on the same
path, so it can sit inside the caller's `if` or loop. Simplest first:

1. **Call it.** A good first version: the best words to inline are tiny,
   and most of those have no locals.
2. **Copy its machine code.** Reads and writes are relative to the stack
   pointer, so the copied frame works on top of the caller's. Each return
   has to become a jump to the end of the copy, after its release, and
   relative calls to other words have to be adjusted for the new address.
3. **Compile it again, from source or a saved list.** The compiler saves
   the caller's names and frame, sets up the inlined word's, keeps the two
   sets of names apart, and restores the caller's afterward.

### Later

- A local never changed with `to` has one value for its whole life. That
  makes it a candidate for a register, and after inlining one that
  receives a literal becomes a constant that can be folded.
- The compiler knows this only at the end of the word, since a `to` may
  still come. That suits the saved lists of the compact ELF
  (`docs/WildIdeas.md`) better than one-pass compiling.
- An inlined word's frame could be merged into the caller's.

### A separate feature: locals declared inside `if` or a loop

This is what needs the paper's rules, and it would be for readability, not
for inlining. `if` and `begin` already push a tag and an address while
compiling. A simple version would add the number of live locals, and have
`then`, `until`, `again`, `repeat` and `leave` adjust the pointer. Not
requested.

## Related

- [Inlining in Gforth: Early Experiences](Inlining-in-Gforth-Early-Experiences.md):
  tail calls.
- [The Structure of a Forth Native Code Compiler](The-Structure-of-a-Forth-Native-Code-Compiler.md):
  the saved lists.
