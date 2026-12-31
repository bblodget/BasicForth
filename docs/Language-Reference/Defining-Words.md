# Defining Words

How you add to BasicForth's vocabulary: new commands with `:`, named values with
`constant`/`value`, storage with `variable`/`create`, and your own defining words
with `create … does>`.

At a glance:

    : name ... ;    ( "name" -- )      define a new word
    cancel;         ( -- )             abandon the definition being typed
    :noname ... ;   ( -- xt )          unnamed definition, leaves its xt
    variable        ( "name" -- )      one cell of storage; name pushes addr
    constant        ( x "name" -- )    name pushes x, fixed
    value           ( x "name" -- )    name pushes x, changeable with to
    to              ( x "name" -- )    store into a value (or deferred word)
    +to             ( n "name" -- )    add n to a value
    defer           ( "name" -- )      a word whose action comes later
    is              ( xt "name" -- )   install a deferred word's action
    defer@          ( xt1 -- xt2 )     fetch a deferred action (raw)
    defer!          ( xt2 xt1 -- )     install an action, given both xts
    action-of       ( "name" -- xt )   fetch a deferred action, checked
    create          ( "name" -- )      name pushes the address after it
    buffer:         ( u "name" -- )    name pushes the address of u bytes
    does>           ( -- )             run-time action for created words
    marker          ( "name" -- )      restore point; run name to forget
    '               ( "name" -- xt )   "tick": a word's execution token
    [']             ( "name" -- )      tick, compile-time version
    immediate       ( -- )             last word runs during compilation

## : ; ( "name" -- )
`:` begins a new definition, reads its name, and switches to compile mode; `;`
finishes it and returns to interpreting. Between them, words are compiled rather
than run.

    : square  dup * ;
    5 square .        \ 25

While a definition is open the prompt is `... ` and lines get no ` ok`.

`;` is **compile-only** — there is nothing for it to finish at the prompt, so a
stray one (a typo at the end of a line, usually) reports `compile only: ;` and
abandons the rest of the line, like any other error. The stack is untouched.

If the name already exists, the new definition shadows the old one and a
`redefined square` note is printed — it catches accidental name collisions
and confirms intentional ones. Every defining word does this (`create`,
`variable`, `constant`, `defer`, …). A file that is being loaded notes, on
stderr, a redefinition of a word from elsewhere (`help include`). Startup and
`:e` print no note.
Regret a redefinition? `delete <name>` removes it from the module file
and brings the previous definition back (`help modules`).

## cancel; ( -- )
Abandon the definition being typed (a `:`, `:noname`, or `:e`): nothing is
defined, the rest of the input line is discarded, and a pending `:e` splice
is disarmed. Immediate — it acts the moment it's read, even mid-line or on
a continuation line. At the prompt (nothing compiling) it's a no-op.

    : foo 1 2 cancel;     \ "canceled" — foo never existed

## :noname ( -- xt )
Like `:` but with no name: compile a definition and leave its *execution token*
(xt) on the stack instead. Run it with `execute`, or install it as a deferred
word's behavior with `is` — the seam-filling idiom from the Chase tutorial.
The definition's source is recorded like any word's, so `see` on a deferred
word shows its `:noname` action in full, and `save` replays it.

    :noname  dup * ;      \ compiles, leaves the xt on the stack
    5 swap execute .      \ 25

## variable ( "name" -- )   →   name: ( -- a-addr )
Create a named one-cell variable, **starting at 0**. Running the name pushes
its address; use `@` and `!` (see `help memory`). The zero is guaranteed every
time the definition runs, including after a `reload` replays it — the standard
leaves a new variable's contents undefined, BasicForth doesn't.

    variable v   v @ .            \ 0
    7 v !        v @ .            \ 7

## constant ( x "name" -- )   →   name: ( -- x )
Create a named constant. Running the name pushes the value.

    42 constant answer   answer .     \ 42

## 2variable ( "name" -- )   →   name: ( -- a-addr )
Create a named **two-cell** variable, both cells starting at 0. Running the name
pushes the address of the first; use `2@` and `2!`.

    2variable pos   pos 2@ . .        \ 0 0
    3 4 pos 2!      pos 2@ . .        \ 4 3

## 2constant ( x1 x2 "name" -- )   →   name: ( -- x1 x2 )
Create a named two-cell constant. Running the name pushes both values back in
the order they were given.

    11 22 2constant pair   pair . .   \ 22 11

The common use is a string, since a string is an address and a length — which
is how a package records where it lives while it loads:

    my-dir 2constant my-home          \ see `help my-dir`

## value ( x "name" -- )   →   name: ( -- x )
Like a constant, but reassignable with `to`. Running the name pushes the current
value.

    5 value count   count .       \ 5

Unlike a `variable` (whose `!` contents aren't saved), a `value` set with a
direct `to` at the prompt **persists across `save`/`reload`** — see `help modules`.

**Which to reach for.** Prefer `value` for anything you only ever read as a
number: it reads without `@`, and a forgotten `@` on a `variable` doesn't fail
— it silently hands you an address that looks like a plausible number. Use
`variable` when you need the **address**: `+!`, an `allot`ed array, a buffer,
an FFI out-parameter. Note also that `to` parses its target name when the line
is compiled, so a cell chosen at run time must be a `variable`.

## to ( x "name" -- )
Store a new value into a `value` (or a deferred word). Any other target is
refused — `x: not a value or deferred word` — since the store would corrupt an
ordinary word's compiled code.

    5 value count   9 to count   count .   \ 9

## +to ( n "name" -- )
Add `n` to a `value` or a local — `1 +to count` is `count 1 + to count`, said
once instead of naming the target twice. Works the same at the prompt and inside
a definition, including in a loop, and takes a negative `n` to subtract.

    5 value count   3 +to count   count .   \ 8
    : tick  1 +to count ;
    : sum  {: n | acc :}  n 0 do  i +to acc  loop  acc ;

The target must be a `value` or a local: anything else is refused by `to`
itself, with the same message a bare `to` would give. An extension, not Forth
2012 — spelled as gforth spells it.

## defer ( "name" -- )
Create a word whose behavior is filled in *later* — a named seam. Running it
before a behavior is installed aborts with `greet: uninitialized deferred word`.
The tool behind top-down design (`tutorial Chase`).

    defer greet
    :noname  ." Hello!" cr ;  is greet
    greet                 \ Hello!

## is ( xt "name" -- )
Install an execution token as a deferred word's behavior. Swappable **live**, any
time, without recompiling the word's callers — that's the point. A non-deferred
target is refused: `x: not a deferred word`.

    defer brain
    ' negate is brain   5 brain .    \ -5
    ' abs    is brain  -5 brain .    \ 5

A direct `is` typed at the prompt persists across `save`/`reload`, like `to` —
see `help modules`. Deeper dive: docs/Deferred_Words.md.

## defer@ ( xt1 -- xt2 )
Fetch a deferred word's current action from its xt. It is `action-of` for a
program that has the deferred word's xt and not its name. Anything but a
deferred word is refused: `defer@: not a deferred word`.

    defer brain   ' negate is brain
    ' brain defer@  ' negate = .     \ -1

## defer! ( xt2 xt1 -- )
Install `xt2` as the action of the deferred word whose xt is `xt1`. It is `is`
for a program that has the deferred word's xt and not its name. Anything but a
deferred word is refused: `defer!: not a deferred word`.

    defer greet   : hi ." hi" ;
    ' hi ' greet defer!   greet     \ hi

Unlike a direct `is` at the prompt, it is not kept by `save`.

## action-of ( "name" -- xt )
A deferred word's current action, by name — checked (`x: not a deferred word`
for anything else). With `see`, the way to ask "what does this seam do right
now?":

    defer greet   :noname ." hi" ; is greet
    action-of greet execute        \ hi
    see greet                      \ defer greet
                                   \ \ currently set by: :noname ." hi" ; is greet

## create ( "name" -- )   →   name: ( -- addr )
Create a named entry whose run-time behavior is to push the address of the space
that follows it — the basis for arrays and buffers. Reserve space after it with
`allot` (and fill with `,` / `c,`).

    create grades  3 cells allot
    90 grades !   85 grades cell+ !
    grades @ .        \ 90

## buffer: ( u "name" -- )   →   name: ( -- a-addr )
Reserve `u` bytes and name them: `create name u allot` in one word. The address
is cell-aligned. The contents are not cleared, so `erase` a buffer that has to
start out as zeros.

    80 buffer: line
    line 80 erase   65 line c!   line c@ .   \ 65

## does> ( -- )   →   the code after it starts with: ( -- addr )
Used inside a defining word to give the words it creates a custom run-time
action. Everything after `does>` runs when a created word is *used*, with that
word's data address on the stack.

    : constant2  create , does> @ ;   \ a home-grown CONSTANT
    99 constant2 x
    x .               \ 99

What the created word is given is under the address, so a word that takes an
index starts with a `swap`:

    : array  ( n -- )  create cells allot
       does> ( index addr -- addr' )  swap cells + ;
    10 array scores
    42 3 scores !
    3 scores @ .      \ 42

The newest word has to be one that `create` made (or a constant, value or
deferred word). On a colon definition `does>` is refused:
`does>: the newest word is a colon definition`. That is what a defining word
prints if it has no `create` in it.

## marker ( "name" -- )
Define a dictionary restore point. Running the name later forgets it and
everything defined after it, reclaiming the space — the basis of an
edit/compile/run loop. By convention a marker's name starts with `-`. See
docs/Marker.md.

    marker -work
    : temp  1 ;
    -work             \ forget temp and -work itself

## ' ( "name" -- xt )
"Tick": parse the next word and push its *execution token* (xt) — a handle you
can run with `execute` or store. An undefined name reports `? name` and
aborts the line (so a typo can't hand `execute` or `catch` a bogus xt).

    2 3 ' + execute .     \ 5

**`'` works at the prompt and inside a definition.** It is `immediate`, so when
the compiler meets it, it runs right then and compiles the xt as a literal —
the same thing `[']` does. Use `'` everywhere and you will not go wrong:

    : apply-add  ' + execute ;
    2 3 apply-add .       \ 5

The catch of being immediate is that there is no *run-time* tick: `'` always
resolves the name while compiling, so it cannot look up a name your program
chooses later. For that, parse and search at run time with `parse-name find`
(see `help interpreter` — note `find` keeps the string on a miss).

## ['] ( "name" -- )   compile-time; at run time: ( -- xt )
The standard-Forth spelling for ticking a name inside a definition. Here it does
exactly what `'` does when compiling — the difference is the other direction:
**`[']` is compile-only and errors at the prompt**, while `'` is happy in both
places.

    : apply-add  ['] + execute ;
    2 3 apply-add .       \ 5
    ['] +                 \ compile only

Reach for `[']` when you want code that ports to other Forths, where `'` is
*not* immediate and behaves differently inside a definition. Otherwise `'`
reads better and works in more places.

## immediate ( -- )
Mark the most recently defined word as *immediate*, so it runs during
compilation rather than being compiled. The building block for custom compiling
words; pairs with `postpone`/`literal` (see `help interpreter`).

## See Also

- `help memory` — `@` / `!` / `allot` for the storage these words create.
- `help interpreter` — `execute`, `postpone`, `literal`, and how compilation works.
- docs/Defining_Words.md, docs/Deferred_Words.md, and docs/Marker.md — deeper dives.
