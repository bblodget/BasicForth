# Compiler

The compile-time half of the interpreter — words that control what happens
*while* a definition is being compiled. Most are **compile-only** and only make
sense inside a `:` definition. The five bracket words near the end work
anywhere: they choose which source text is read at all. `optimize` chooses how
the definitions after it are compiled. The interpreter state itself lives in
the `state` variable (see `help variables-constants`).

At a glance:

    [         ( -- )       switch to interpreting, mid-definition
    ]         ( -- )       switch back to compiling
    literal   ( x -- )     compile a computed value as a literal
    postpone  ( "name" -- ) compile a word's compilation behavior
    compile,  ( xt -- )    compile a call to an xt
    [compile] ( "name" -- ) older form of postpone
    [if]      ( flag -- )  read on when true, else skip the text
    [else]    ( -- )       the other branch of [if]
    [then]    ( -- )       end of [if]
    [defined]    ( "name" -- flag )   is there such a word?
    [undefined]  ( "name" -- flag )   is there no such word?
    optimize  ( flag -- )  the compiler's optimizations, on or off

## [ ( -- )  (compile-only)
Leave compile mode and start interpreting — temporarily, in the middle of a
definition. Pairs with `]`.

## ] ( -- )
Resume compiling. Together, `[ … ]` runs code at compile time and is the usual
way to precompute a value to embed with `literal`.

`]` belongs inside a definition, after a `[`. With no definition open there is
nothing to compile into, so it is refused and the line stops there:

    \ ]
    \ no definition is open: ]

## literal ( x -- )  (compile-only)
Compile the value `x` so it is pushed when the word runs. Combined with `[ … ]`,
it bakes a computed constant into a definition.

    : circle-ish  [ 22 7 ] literal literal ;   \ (illustrative)
    : answer  [ 6 7 * ] literal ;
    answer .          \ 42  (computed once, at compile time)

## postpone ( "name" -- )  (compile-only)
Defer a word: compile it so it acts later. For an immediate word, `postpone`
compiles *it* into the new word instead of running it now — the standard way to
build words that build words.

    : endif  postpone then ; immediate    \ "endif" as a synonym for "then"
    : test   5 0> if 111 else 222 endif . ;
    test              \ 111

`s"`, `s\"`, `."` and `abort"` act at once at the prompt and compile in a definition,
but a postponed one always compiles, even between `[` and `]`:

    : hush"  postpone s"  postpone 2drop ; immediate
    : quiet  hush" not shown" ." shown" ;
    quiet             \ shown

Run with no definition open, it has nothing to compile into and is refused:
`no definition is open`. `'`, `to`, `is`, `+to` and `{:` still choose by
`state` when they run, postponed or not.

## compile, ( xt -- )
Append a call to the word with execution token `xt` into the definition currently
being compiled — the low-level "compile a call" used by defining words.

    \ ' + compile,     \ compile a call to +  (inside a compiling word)

It is always a call. `postpone` knows which word it was given, so a constant or
a variable is compiled as it would be by name, without one.

## [compile] ( "name" -- )  (compile-only)
Compile the next word even if it is immediate. For an immediate word it is
`postpone`; an ordinary word it just compiles, as if `[compile]` were not
there. That is the difference: `postpone dup` compiles a `dup` *later*.

    : endif  [compile] then ; immediate
    : test   5 0> if 111 else 222 endif . ;
    test              \ 111

It is here for older programs. The standard calls it obsolescent; write
`postpone` in new ones.

## [if] ( flag -- )
Choose source text by a flag. When it is true, reading goes on as usual. When
it is false, everything up to the matching `[else]` or `[then]` is skipped,
over as many lines as that takes. An `[if]` may stand inside another.

    1 [if]  .( new way)  [else]  .( old way)  [then]     \ new way

It works outside a definition, where `if` does not, and inside one, where it
picks what gets compiled:

    : cell-bits  [ 1 cells 8 = ] [if]  64  [else]  32  [then] ;
    cell-bits .       \ 64

Skipped text is not interpreted, but `[if]`, `[else]` and `[then]` count
wherever they stand as separate words in it, in a comment or a string too.

At the prompt, and on a pipe, a skip goes on reading lines until it finds its
`[then]`; the prompt is `... ` meanwhile, and Ctrl-D on an empty line ends the
skip. A skip that reaches the end of a file, or of a string under `evaluate`,
ends there without an error.

## [else] ( -- )
The other branch of `[if]`. Reached after a true branch, it skips to the
matching `[then]`.

## [then] ( -- )
Ends an `[if]`. It does nothing itself.

## [defined] ( "name" -- flag )
True if the dictionary has a word called `name`, false if not. Immediate, so
the flag is there for `[if]` inside a definition as well.

    [defined] dup .            \ -1
    [defined] no-such-word .   \ 0

## [undefined] ( "name" -- flag )
The opposite of `[defined]`. It is how a program brings a word only where one
is missing:

    [undefined] 3dup [if]
    : 3dup ( a b c -- a b c a b c )  2 pick 2 pick 2 pick ;
    [then]

## optimize ( flag -- )
Turn the compiler's optimizations off, or on again, for what is compiled from
here on:

    require disasm.fs
    false optimize
    : slow  3 4 + ;
    true optimize
    : fast  3 4 + ;
    dis slow          \ the 3, the 4 and a call to +
    dis fast          \ normally just the 7

Both give 7. Words you already have stay as they are, and so do BasicForth's
own. A file loaded while they are off is compiled that way too.

They are on when BasicForth starts. To compile the whole system without them,
start it with `BASICFORTH_OPTIMIZE=0` in the environment: `help unoptimized`,
which also says what is different in a program.

## See Also

- `help variables-constants` — the `state` variable this all hinges on.
- `help defining-words` — `'`, `[']`, `immediate`, and `does>`.
- `help conditionals` — `if … else … then`, which choose at run time.
- `tutorial Optimizing` — what the optimizations do, and how to see it.
- `help interpreter` — the run-time/interpret side (`evaluate`, `execute`, …).
- docs/Conditionals.md and docs/Compiler.md — deeper background.
