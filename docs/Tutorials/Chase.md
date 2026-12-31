# Chase — Design a Game from the Top Down

In the Snake tutorial you built a game *bottom-up*: small words first, then
bigger words made from them, until the last word was the whole game. That's a
great way to learn the language.

This time we'll work the other way — *top-down*. We'll write the **whole game's
shape first**, as a handful of names that don't exist yet, run that empty shell
to prove the structure, and only then fill in the parts. The tool that makes
this possible is `defer`: it lets you *name* a word before you've written it.

The game is **Chase**: you're `@`, you roam a walled arena scooping up gold
`$`, and monsters `M` hunt you down. By the end, each monster will have its own
*brain* — one chases, one ambushes, one drifts — Pac-Man style.

This is hands-on. After each step BasicForth returns to the prompt so you can
**type the examples yourself**. Type `next` for the next step, `back` for the
one before, `step` to see this one again, `bye` to stop. Ready? Type `next` to
begin.

## Top-down — sketch the shape first

Before writing any code, decompose the game out loud. A game is three things in
a row — written as a comment, since none of them exist yet (`\` starts a
comment; everything after it on the line is ignored, so it's safe to type):

    \ setup   play   finish

`setup` builds the starting board, `play` runs until you lose, `finish` shows
your score. And `play` itself is a loop — every frame it does the same handful
of jobs — still just a sketch, so still comments:

    \ input     read the keyboard
    \ wipe      blank the old player/monster cells
    \ update    move everything, check for gold and crashes
    \ render    draw everything at its new spot
    \ wait      hold the frame to a steady speed

That list — a few named jobs — *is* the design. We haven't written one of them,
but we already know the program's whole shape. The plan is to **write that shape
down as real code now**, before the parts exist, and run it. For that we need a
way to use a word's name before we've defined it. Type `next`.

## defer — naming a word before you write it

Normally a word must exist before you can use it. `defer` breaks that rule: it
creates a word whose *behavior is filled in later*. Try it:

    defer greet
    greet                  \ aborts: "greet: uninitialized deferred word"

`greet` exists, but it has no body yet, so running it is an error. Now give it
one with `is`:

    :noname  ." Hello!" cr ;  is greet
    greet                  \ prints Hello!

`:noname ... ;` defines a word with no name and leaves its *execution token* on
the stack; `is greet` installs that token as `greet`'s behavior. The magic part
is that you can change it **live**, without recompiling anything that calls it:

    :noname  ." Hi again!" cr ;  is greet
    greet                  \ now prints Hi again!

That's the whole trick behind top-down design: every part of the game starts as
a deferred name, and we swap real behavior in as we go. Type `next`.

## The skeleton — write the top words as comments first

Here's how we want to start the game — the highest-level word, written exactly
as we think of it:

    \ : chase   setup play finish ;

We write it as a *comment* for now, because `setup`, `play`, and `finish` don't
exist yet. But seeing it spelled out tells us precisely what to build next.

`play` is the game loop. Let's sketch it the same way — a comment that says, in
order: note the start time (`ms@`), read the keyboard, erase the old frame,
update positions, draw the new frame, hold the pace, and stop when we're done:

    \ : play   begin  ms@  input wipe update render  frame-wait  done?  until ;

Two comments, and the entire program is on the page. Reading them off, the
words that don't exist yet are: `setup`, `finish`, `input`, `wipe`, `update`,
`render`, `frame-wait`, and `done?`. (`ms@` is built in.) That list of gaps is
exactly what we'll `defer` next. Type `next`.

## Defer the gaps, then run the empty skeleton

We discovered the missing words by writing the high-level words first. Now name
them all with `defer` — *then* the real `chase` and `play` will compile:

    defer setup  defer finish
    defer input  defer wipe  defer update  defer render
    defer frame-wait  defer done?

With every gap named, un-comment the two structural words and define them for
real:

    : play   begin  ms@  input wipe update render  frame-wait  done?  until ;
    : chase  setup play finish ;

Read `chase` as the design, verbatim: set up, play, finish. Now run it:

    chase                  \ aborts: "setup: uninitialized deferred word"

The whole program *runs* — and stops at the first empty part (`setup`). That's
the top-down payoff: the structure is real and proven before a single job is
written. Type `next`.

## Make the skeleton breathe — stubs

Let's give every gap a throwaway stub so the skeleton runs end to end. A stub is
just a `:noname` that does the least possible thing:

    :noname  page ;                       is setup
    :noname ;                             is input
    :noname ;                             is wipe
    :noname ;                             is update
    :noname  10 5 at-xy [char] @ emit ;   is render    \ draw @ at a fixed spot
    :noname  drop ;                       is frame-wait \ ignore the time
    :noname  key? ;                       is done?      \ stop on any key
    :noname ;                             is finish

Now run the shell:

    chase                  \ clears screen, draws @, exits when you press a key

It does almost nothing — but it *loops*, draws, and quits cleanly. The design is
alive end to end. From here we replace stubs with the real thing, one job at a
time, **defining each variable the moment we first need it**. Type `next`.

## The board and the player

Time for real graphics. The arena is `W` columns by `H` rows; the player has a
position and a heading; `caught` ends the game. Define them now, as we reach
for them:

    40 constant W            \ arena width  (columns 1..W)
    20 constant H            \ arena height (rows 1..H)

    variable px  variable py         \ player position
    variable pdx variable pdy        \ player heading (-1, 0, or 1 each)
    variable caught                  \ true when a monster gets you

`draw` puts one character at a spot; `draw-border` frames the arena with `#`
using two counted loops (top/bottom, then sides), exactly as in Snake:

    : draw ( x y char -- )  >r at-xy r> emit ;
    : draw-border
        W 2 + 0 do  i 0 [char] # draw   i H 1+ [char] # draw  loop
        H 2 + 0 do  0 i [char] # draw   W 1+ i [char] # draw  loop ;

State and walls in hand — next, the real `setup`. Type `next`.

## The real setup

`new-game` puts the player in the middle, standing still. Then we fill the
**real** `setup`: hide the cursor, start a new game, draw the walls:

    : new-game
        W 2 / px !  H 2 / py !  0 pdx !  0 pdy !  false caught ! ;
    :noname  page cursor-off  new-game  draw-border ;  is setup

Run it on its own to admire the arena (the player joins once the loop draws it):

    setup

One side effect: `setup` hid the terminal cursor (`cursor-off`), so your prompt
has no cursor right now. Bring it back while you experiment:

    cursor-on

The finished game restores it automatically — that's `finish`'s job, coming in
the collisions step. Type `next`.

## Steering — reading the keys

Now steering. `input` reads the arrow keys and sets the *heading* (`pdx`/`pdy`);
the player keeps moving that way every frame until you change it. `q` ends the
game. One subtlety: holding a key makes the terminal **autorepeat** it far
faster than frames tick, so reading a single key per frame would queue a
backlog — a new keypress would wait behind every stale repeat. So `input`
drains **all** pending keys each frame; the last one wins:

    : go ( dx dy -- )  pdy !  pdx ! ;
    :noname
        begin key? while
            key case
                KEY_UP    of  0 -1 go endof
                KEY_DOWN  of  0  1 go endof
                KEY_LEFT  of -1  0 go endof
                KEY_RIGHT of  1  0 go endof
                [char] q  of  true caught ! endof
            endcase
        repeat ;  is input

The heading is *set* now, but nothing applies it to the player's position yet —
that's stepping, next. Type `next`.

## Moving — stepping and the real frame

`step-player` advances by the heading, clamped so you can't cross a wall. One
wrinkle first: terminal cells are about **twice as tall as they are wide**, so
a one-row step *looks* twice as long as a one-column step. The fix (Snake uses
the same trick): x moves in **2-column strides**, and every x stays on the
even grid. The real `wipe` and `render` are a pair: wipe blanks the player's
*old* cell, render draws the *new* one — that split is why the player leaves
no trail:

    : step-player
        px @ pdx @ 2 * +  2 max W min  px !    \ 2-column stride
        py @ pdy @ +      1 max H min  py ! ;

    :noname  px @ py @ bl draw ;               is wipe
    :noname  px @ py @ [char] @ draw ;         is render

Last, give `frame-wait` its real body so the game runs at a steady speed: `ms@`
reads a millisecond clock and `ms` pauses, so each frame lasts about `FRAME` ms:

    120 constant FRAME       \ milliseconds per frame
    :noname ( t0 -- )  ms@ swap -  FRAME swap -  dup 0> if ms else drop then ;
        is frame-wait

`update` still does nothing, so the player won't move in-game yet. We wire that
up with the gold next. Type `next`.

## Gold

Gold sits still; stepping onto it scores a point and a new piece appears. Define
its state as we use it — and spawn gold on an **even column**, the grid the
player actually walks (remember the 2-column stride):

    variable gx  variable gy         \ gold position
    variable score

    : spawn-gold   W 2 / rnd 1+ 2 *  gx !  H rnd 1+ gy ! ;
    : eat?
        px @ gx @ =  py @ gy @ =  and
        if  1 score +!  spawn-gold  then ;

Teach `new-game` to zero the score and drop the first gold, draw the gold in
`render`, and fill the first real `update` (move the player, check for gold) and
the real `done?` (we're done when `caught`):

    : new-game
        W 2 / px !  H 2 / py !  0 pdx !  0 pdy !
        false caught !  0 score !  spawn-gold ;
    :noname  gx @ gy @ [char] $ draw  px @ py @ [char] @ draw ;  is render
    :noname  step-player  eat? ;  is update
    :noname  caught @ ;           is done?

(The `redefined new-game` note is BasicForth confirming the swap — your new
definition shadows the old one. You'll see it again each time we grow a word.)

Ready to play? Almost — there's a catch, and it's worth its own step. Type
`next`.

## Refresh the seam — a Forth lesson

The catch is a Forth lesson worth the whole tutorial. `setup` was
compiled with a **direct call** to the `new-game` that existed back in the board
step. Redefining `new-game` makes a *new* word; it does not rewire words already
compiled to call the old one (that's subroutine threading — it's why BasicForth
is fast). Deferred words are the exception: `is` re-points them any time. So
whenever a seam's *ingredients* change, refresh the seam — re-install `setup` so
it picks up the new `new-game`:

    :noname  page cursor-off  new-game  draw-border ;  is setup

Play the (monsterless) game — walk onto the `$` and watch your score climb, `q`
to quit:

    chase

It's a real game already, and we still haven't touched a monster. Curious what
you've built? At the prompt, type `.module` — it lists just the words *you've*
defined (skipping the thousand or so built-ins), so you can watch your vocabulary grow as
you fill in seams. Type `next`.

## A table of monsters

Monsters need positions too — but we'll have *several*, so instead of a pair of
variables we keep a **table**: parallel arrays indexed by monster number, just
like Snake's body ring. `mcount` says how many are live:

    8  constant MAXM                 \ most monsters the table can hold
    variable mcount
    create mxs  MAXM cells allot     \ x of each monster
    create mys  MAXM cells allot     \ y of each monster

    : mx@ ( i -- x )  cells mxs + @ ;
    : my@ ( i -- y )  cells mys + @ ;
    : mx! ( x i -- )  cells mxs + ! ;
    : my! ( y i -- )  cells mys + ! ;

`nudge-x` / `nudge-y` move monster `i` one step on an axis, clamped to the
arena so a monster can't climb the wall. Monsters obey the same 2-column
stride as the player, so `nudge-x` doubles the step — monster x stays on the
even grid and exact-match collisions keep working:

    : nudge-x ( i step -- )  2 *  over mx@ + 2 max W min swap mx! ;
    : nudge-y ( i step -- )        over my@ + 1 max H min swap my! ;

The table and its movers are ready — type `next` to put a monster on the board.

## Fielding the first monster

`place-monster` scatters monster `i` to a corner (an even column, like every
x), `draw-monsters` paints them all, and `new-game` fields one monster for
now:

    : place-monster ( i -- )
        dup 2 mod    if W 2 - else 2 then  over mx!
        dup 2 / 2 mod if H 1- else 2 then  swap my! ;
    : draw-monsters  mcount @ 0 ?do  i mx@ i my@ [char] M draw  loop ;

    : new-game
        W 2 / px !  H 2 / py !  0 pdx !  0 pdy !
        false caught !  0 score !
        1 mcount !  0 place-monster  spawn-gold ;

`new-game` grew again, so refresh the seam that calls it:

    :noname  page cursor-off  new-game  draw-border ;  is setup

Type `next` to give that monster a brain.

## The brain — one fair step

A *brain* is a word that takes a monster's index and moves it one step. Rule
one of any chase game: **a pursuer must never be faster than you**. You move
one cell per frame along *one* axis — so a brain gets one axis per frame too.
(Stepping both axes at once is a diagonal move: strictly faster, and no one
could ever escape.)

A pursuing brain picks an **aim point**, then closes the *longer* axis by one.
`toward` returns the sign of `target - current` — `-1`, `0`, or `+1`:

    : sgn ( n -- -1|0|1 )   dup 0> if drop 1 else 0< if -1 else 0 then then ;
    : toward ( cur target -- step )  swap - sgn ;

    variable tx  variable ty             \ where the current brain is aiming
    : aim! ( x y -- )  ty !  tx ! ;
    : step-toward ( i -- )               \ one step toward (tx,ty), one axis
        dup mx@ tx @ - abs  over my@ ty @ - abs  > if
            dup dup mx@ tx @ toward nudge-x
        else
            dup dup my@ ty @ toward nudge-y
        then drop ;

Aim and step in hand — but there's a rule two coming: *perfect* pursuit is no
fun either. Type `next`.

## No brain is perfect — dice

A pursuer that always takes the best step is a homing missile, not a game.
Give the brains dice: each frame, a brain takes the smart step only *pct%* of
the time — otherwise it takes one random one-axis step, a `wobble`. Those
fumbles are your chance to cut around a chaser:

    : wobble ( i -- )                \ one random one-axis step
        2 rnd if  dup 3 rnd 1- nudge-x  else  dup 3 rnd 1- nudge-y  then
        drop ;
    : pursue ( i pct -- )            \ pct%: smart step toward (tx,ty), else wobble
        100 rnd > if  step-toward  else  wobble  then ;

A brain is now two choices: **where it aims** and **how sharp it is**. Our
first brain, `hunt`, aims straight at the player — and even taking the smart
step only half the time, it presses hard (the numbers here came from
playtesting; tune them to taste):

    : hunt ( i -- )  px @ py @ aim!  50 pursue ;

Type `next` to wire brains into the game.

## The brain — a deferred seam

Here's the design move. We don't call `hunt` from the game directly — we drive
the monsters through a *deferred* `monster-brain`, so we can swap their mind
later. Defer it (the last gap, discovered now that we need it), have
`step-monsters` run the current brain on every monster, and install `hunt`:

    defer monster-brain
    : step-monsters  mcount @ 0 ?do  i monster-brain  loop ;
    ' hunt is monster-brain

`monster-brain` is one shared seam — every monster runs the same one — and
that's exactly the knob we'll turn shortly. The monsters don't move yet, because
`update` doesn't call `step-monsters`. Let's finish that wiring, with
collisions, next. Type `next`.

## Finishing the loop — collisions

A monster catching you ends the game. `collide?` checks the player against every
monster; `wipe` and `render` grow to cover the monsters; `update` now steps
them; `finish` shows your score:

    : collide?
        mcount @ 0 ?do
            px @ i mx@ =  py @ i my@ =  and
            if true caught ! then
        loop ;

    :noname  px @ py @ bl draw
             mcount @ 0 ?do  i mx@ i my@ bl draw  loop ;   is wipe
    :noname  gx @ gy @ [char] $ draw
             px @ py @ [char] @ draw  draw-monsters ;       is render
    :noname  step-player  step-monsters  eat?  collide? ;   is update

    :noname  cursor-on  0 H 3 + at-xy
             ." Caught!  Score: "  score @ .  cr ;          is finish

Now it's a complete game: one monster hunting you across the arena. Play it —
arrow keys to run, `q` to give up:

    chase

Type `next` to meet the reason we built it this way.

## Swap the brain, live

The monster runs through `monster-brain`, a deferred word — so we can replace
its mind *without recompiling the game*. Define a lazier brain: same aim,
barely any sharpness — it mostly wobbles, but about one frame in seven it
lunges at you. Dim, not blind:

    : drift ( i -- )  px @ py @ aim!  15 pursue ;

Now swap it in and play again — same `chase`, completely different monster:

    ' drift is monster-brain
    chase                  \ easy mode: the monster wanders

Swap back to `' hunt is monster-brain` for hard mode. *This* is what top-down
design with `defer` buys you: the seam between "the game" and "the monster's
mind" is a live knob you can turn any time. Type `next`.

## The limit of defer — many monsters, many minds

`monster-brain` is *one* binding shared by every monster. Add a second monster
and they'd think with the same brain — both hunt, or both drift, never one of
each. To give **each monster its own mind**, we can't use a single deferred
word; we need to store a brain *per monster* and run the right one for each.

The tool is the **execution token**. `'` (tick) fetches a word's token, and
`execute` runs a token. Try it at the prompt:

    ' hunt .               \ prints a number — hunt's execution token
    3 4  ' + execute  .    \ fetch +'s token and run it: prints 7

If we keep a token *in a variable*, we can change which word runs by changing
the variable — and an array of tokens gives every monster its own. Type `next`.

## A brain for every monster

Add a third parallel array — one token per monster — and a way to read and write
it:

    create mbrain  MAXM cells allot      \ execution token of each monster's brain
    : brain@ ( i -- xt )   cells mbrain + @ ;
    : brain! ( xt i -- )   cells mbrain + ! ;

Now `step-monsters` runs **each monster's own** brain. For monster `i` it pushes
`i` (the argument), fetches that monster's token, and `execute`s it:

    : step-monsters  mcount @ 0 ?do  i  i brain@  execute  loop ;

Give us a second personality. Remember: a brain is an aim point and a
sharpness. `ambush` aims a few cells *ahead* of the player's heading, to cut
you off — slightly jitterier than `hunt`:

    : ambush ( i -- )  px @ pdx @ 3 * +  py @ pdy @ 3 * +  aim!  40 pursue ;

Every monster can now run its own mind — type `next` to hand the minds out.

## Three monsters, three minds

`install-brains` hands each monster a different mind, and `new-game` now fields
three of them:

    : install-brains
        ' hunt   0 brain!
        ' ambush 1 brain!
        ' drift  2 brain! ;

    : new-game
        W 2 / px !  H 2 / py !  0 pdx !  0 pdy !
        false caught !  0 score !
        3 mcount !  mcount @ 0 ?do i place-monster loop
        install-brains  spawn-gold ;

Two words changed under their compiled callers this time, so refresh both
seams — `update` (it calls `step-monsters`) and `setup` (it calls `new-game`):

    :noname  step-player  step-monsters  eat?  collide? ;   is update
    :noname  page cursor-off  new-game  draw-border ;  is setup

Play it — three monsters, three minds, all from one table of tokens:

    chase

That's the Pac-Man trick: each ghost is the same code with a different brain in
its slot. Type `next`.

## Bake the design

The deferred seams were scaffolding for *building* the game top-down. Once a
design has settled, you can **bake** it: replace a `:noname ... is foo` seam
with an ordinary definition, which is a hair faster (no token lookup) and reads
straight through. For example the now-final `update`:

    : update  step-player  step-monsters  eat?  collide? ;

The finished program in `examples/chase.fs` is fully baked — every seam is a
plain `:` definition, and the only token indirection left is the per-monster
`mbrain` table, because *that one is the feature*, not scaffolding.

## Saving your work

A few notes for when you `save` your work (and check `.module` to see everything
you've defined):

- The saved file **replays to exactly this session**. A `:` redefinition you
  typed is kept as a layer — earlier words keep the version they captured,
  which is Forth's nature (and sometimes a feature). To *fix* a word
  everywhere instead, use the mutation verbs below: those rewrite the file in
  place, so nothing accumulates.
- A live `is`/`to` is saved **only** when you typed it straight at the prompt —
  an `is` buried inside another word isn't replayed. So keep your final brain
  assignments (`' hunt 0 brain!` …) at the top level, or fold them into
  `new-game` as we did.
- The seam-refresh dance you did for `setup` and `update` is automated for
  *named* words: **`edit <word>`** opens its source in your editor, and
  **`:e <word>`** lets you retype it at the prompt — either way, on finish the
  module file is updated in place and reloaded, so every word that calls it is
  rebuilt (unsaved work is saved for you first). `:noname` seams are refreshed
  the way you did it — by re-`is`-ing them. Type `next` for where to take it.

## Make it your own — toward Pac-Man

You designed a game top-down, and gave its monsters swappable minds. Now bend
it:

- **More monsters:** bump the count in `new-game` (up to `MAXM`) and hand each a
  brain in `install-brains`.
- **New brains:** write a `patrol` that paces a row, or a `flee` that runs from
  you — each is just a `( i -- )` word you drop into a `mbrain` slot, and a
  pursuer is often nothing more than an aim point and a sharpness
  (`aim!  <pct> pursue`).
- **Tune the chase:** lower `FRAME` for speed, raise `hunt`'s 50 for a
  killer (or drop it for a pushover).
- **Toward Pac-Man:** add **walls** inside the arena and have brains route
  around them. That's real maze pathfinding — the natural next project.

And when you start your **next** game, don't start from nothing:
`examples/game-template.fs` is this chapter's skeleton with all eight seams
deferred and runnable stubs installed — open it, `save mygame.fs`, and fill
the seams top-down, just like you did here.

The finished program is `examples/chase.fs`. For any word used here, the
Language Reference has a page per topic — try `help defining-words` (for `defer`,
`is`, `:noname`, and `'`), `help interpreter` (for `execute`), or `help loops`.
Type `back` to revisit any step. Happy hacking!
