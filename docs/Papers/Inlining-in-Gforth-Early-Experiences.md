# Inlining in Gforth: Early Experiences

Notes on a paper, kept for the day the engine work starts again: what it
says and what it offers BasicForth. Nothing here is agreed, built or
measured.

Paper: David Gregg and M. Anton Ertl, "Inlining in Gforth: Early
Experiences", 2004, eight pages, about a first prototype. The sections
cited below are 3, 3.5 and 5. The PDF and the fuller reading notes are kept
with the other papers, outside this repository.

## What the Paper Says

Most simple optimizations work only on straight-line code, and in Forth
what breaks it up most is calls and returns: about a quarter of the
primitives executed. Inlining removes them and leaves the other
optimizations longer stretches to work on.

**How to inline (3).** Four ways:

- *Copy the native code.* Fast, but hard to optimize afterward, and calls
  inside the copy need relocating.
- *Compile the source text again.* Fully optimized, but names, the search
  order and `base` may have changed since, and it compiles slower.
- *Replay unoptimized threaded code.* Fully optimized with names already
  resolved; branch and call targets need relocating. This is Gforth's way.
- *Replay a record of compile actions.* As the last with no relocation;
  `if`, `s"` and their like need special handling. `abs` would be stored as
  a word that postpones `dup`, `0<`, `if`, `negate` and `endif`, and
  inlining it means running that word.

**What to inline (3.5).** Words the user marks, and words used only once,
which saves space too, though a Forth compiler cannot know that at the
first use. Not everything: Gforth's native code would grow from 200 KB to
7 MB. The prototype uses a size limit and skips recursive words and words
with an explicit `exit`.

**Results (5).** The authors call the timings disappointing. The one
benchmark reported, a matrix multiply, did not get faster, and code size
and startup time grew with the limit.

**Tail calls** were the interesting result. Of 7774 returns in the code,
3727 (48%) came directly after a call, where the call and the return can
become one jump. The authors say an optimizer that does only simple things
like this might be more cost-effective than a full inliner.

## What It Offers BasicForth

Read against the source on 2026-12-21.

**1. Tail calls.** When a definition ends with a call, `;` can emit a jump:

    call foo        ->      jmp foo
    ret

On ARM64 a colon word opens by saving its return address and closes with a
restore and `RET`, so the same change is the restore followed by `B foo` in
place of `BL foo`, the restore and `RET`. Today `;` always compiles the
return on both architectures. What it takes:

- The compiler has to know the last thing compiled was a call, by tracking
  it, not by reading the bytes back.
- A word with locals has its release compiled between the call and the
  return. It can release first and then jump; see
  [Automatic Scoping of Local Variables](Automatic-Scoping-of-Local-Variables.md).
- Not when the called word uses its return address: `forth_lit`, the `s"`
  runtime, the `does>` runtime, or a word that does `r> drop` to skip its
  caller.
- Where a branch lands on the return, as after `if ... then ;`, the return
  has to stay.
- `dis` and `see` have to cope with a definition that ends in a jump.
- To count first: how many definitions end in a call that qualifies.

**2. Full inlining can wait** until there is an optimizer to use the longer
straight-line code.

**3. If inlining is added, replay a record of compile actions,** the
fourth way above, with names already resolved. There is no threaded code to
replay, and compiling text again has the redefinition problem. The compact
ELF (`docs/WildIdeas.md`) needs nearly the same record.

**4. Flattening a program before compiling it for the compact ELF.** A step
in that build which expands small words into their callers.

- It works on the resolved record. Pasted text breaks on redefined names,
  locals, `exit` and return stack use.
- The whole program is known at that point, so uses can be counted. A word
  called exactly once can be inlined and its own copy dropped, unless its
  xt is also used. That is the case the paper says an ordinary Forth
  compiler cannot see.
- It stays selective: words used once, and words smaller than a call.
- The interactive compiler stays as it is, since this runs only when the
  ELF is built.

## Related

- [Inside the MPE VFX Code Generator](Inside-the-MPE-VFX-Code-Generator.md):
  inlining by compiling the source again.
- [The New Gforth Header](The-New-Gforth-Header.md)
