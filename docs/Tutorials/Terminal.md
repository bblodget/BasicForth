# Terminal — Color, Position and Keys

BASIC had `COLOR`, `LOCATE` and `INKEY$`, and with those three the screen was
yours. BasicForth has the same powers: `color` and `background`, `at-xy`, and
`key`. This lesson works through them and ends with a character you steer
around the screen with the arrow keys. About ten minutes, typing as you go.

This is a *lesson*: short steps, one idea each. After each step you're back at
the prompt to try it. Type `next` to continue, `back` for the step before,
`step` to see this one again, and `end-tutorial` to stop (your definitions
stay).

Some steps clear the screen or draw over it. Type `step` to see the current
step again.

Type `next` to begin.

## `color` — sixteen to choose from

    4 color ." warning!" normal cr
    : rainbow ( -- )  16 0 do  i color  i 3 .r  loop  normal cr ;
    rainbow

`color` takes a number from 0 to 15, and everything printed after it comes
out in that color. 0 to 7 are black, blue, green, cyan, red, magenta, brown
and white; 8 to 15 are the same again, brighter. (On a dark screen the `0` in
`rainbow` is there, just black.)

`normal` puts things back. Leave it off and the color stays, prompt and all:
try `2 color`, type a little, then `normal`.

## `background` — the color behind

    15 color 1 background ."  white on blue " normal cr
    : swatches ( -- )  16 0 do  i background  ."   "  loop  normal cr ;
    swatches

`background` takes the same sixteen numbers and colors what is *behind* each
character. A space has nothing in front, so two spaces make a block of pure
color, and `swatches` is the whole palette in a row.

`normal` resets the background along with the color.

## A whole screen of it

`page` clears the screen and puts the cursor at the top left. Set a
background first and, on most terminals, `page` clears to that color:

    1 background 14 color page

Yellow on blue, the whole screen. This step went with it, so type the next
line from memory, and then `step` to read this again:

    normal page

## `bold`, `italic` and `reverse`

    bold ." loud " normal  italic ." leaning" normal cr
    : status ( -- )  reverse ."  score 42   lives 3 " normal cr ;
    status

`bold` and `italic` change the weight and slant. `reverse` swaps the color
and the background, which makes a bar that stands out on any screen, whatever
colors its owner picked. It is the classic status line.

All three stay on until `normal`, just as the colors do.

## `at-xy` — print anywhere

`at-xy` moves the cursor: column first, then row, counting from `0 0` at the
top left. Whatever prints next starts there.

    : put ( x y -- )  at-xy ." *" ;
    page  3 3 put  20 8 put  40 2 put  0 12 at-xy

Three stars on a cleared screen. The last `at-xy` prints nothing: it parks
the cursor below the stars, because the prompt comes back wherever the cursor
was left. Try `page 30 10 at-xy` to see the prompt land mid-screen.

(`step` brings this text back.)

## How big is the screen?

    screen-width .  screen-height .

Columns and rows, as the window is right now. Resize it and ask again. With
those two a word can place things by proportion instead of by guesswork:

    : centered ( c-addr u -- )
        screen-width over - 2/  screen-height 2/  at-xy  type ;
    page  s" BasicForth" centered  0 0 at-xy

`screen-width over -` is the room left over once the text is in, and half of
that is where the text starts.

## `key` — wait for a keypress

    : pause ( -- )  cursor-off  ." press a key "  key drop  cursor-on ;

Type `pause`. Nothing happens until you press something: `key` waits for one
keypress and leaves its code on the stack. `pause` has no use for the code,
so it drops it.

`cursor-off` hides the blinking cursor while it waits, and `cursor-on` brings
it back.

## Every key has a code

    : codes ( -- )  begin  key dup .  [char] q = until ;

Type `codes` and press some keys; `q` stops it. Each turn of the loop reads a
key, prints its code, and goes round again unless the key was `q`.

Letters give their character codes. The arrow keys give 129 to 132, and those
have names: `key_up`, `key_down`, `key_right`, `key_left`.

## `key?` — is a key waiting?

`key` stops everything until a key arrives. A game cannot stop, so it asks
first: `key?` answers at once, true or false.

    : slide ( -- )  page cursor-off  0
        begin
            dup 5 at-xy ." *"  40 ms
            dup 5 at-xy space
            1+ screen-width mod
        key? until
        drop  key drop  cursor-on ;

Type `slide`, and press any key to stop it. Each turn draws a star, waits 40
milliseconds, rubs it out with a space, and steps one column on. `key drop`
takes the key that stopped it, so it does not turn up at the prompt.

## Somewhere to stand

The last program of the lesson moves a character with the arrow keys. It
needs a place to keep the position, and a way to stay on the screen:

    variable col  variable row
    : inside ( -- )
        col @ 0 max  screen-width 1- min  col !
        row @ 0 max  screen-height 1- min  row ! ;
    : show ( char -- )  col @ row @ at-xy emit ;

`inside` pulls `col` and `row` back to the nearest edge whenever they stray
past one. `show` prints one character at the position:

    page  10 col !  5 row !  char @ show  0 8 at-xy

## Which way?

    : walk ( key -- )
        case
            key_up    of  -1 row +!  endof
            key_down  of   1 row +!  endof
            key_left  of  -1 col +!  endof
            key_right of   1 col +!  endof
        endcase  inside ;

`walk` takes a key code and moves the position one place. `case` picks the
branch that matches; any other key matches nothing and moves nothing.

    key_right walk  key_down walk  col @ . row @ .    \ one right, one down

## Steer

    : steer ( -- )  page cursor-off  10 col !  5 row !
        begin
            [char] @ show  key  bl show
            dup walk
        [char] q = until
        cursor-on ;

Type `steer` and use the arrow keys; `q` stops. Each turn shows the `@`,
waits for a key, rubs the `@` out with a blank (`bl` is the code for a
space), and walks. Hold a key down and it runs to the edge and stops there:
that is `inside` at work.

## Make it your own

Two small changes to `steer` and it is a different program:

    : sketch ( -- )  page cursor-off  10 col !  5 row !
        begin
            row @ 15 mod 1+ color  [char] @ show
            key dup walk
        [char] q = until
        cursor-on normal ;

Type `sketch` and draw. With `bl show` gone nothing is rubbed out, so the `@`
leaves a trail, and each turn picks its `color` from the row.

For a paint program, use `background` in place of `color` and `bl show` in
place of `[char] @ show`.

## Where to go next

You have the whole kit: `color` `background` `bold` `italic` `reverse`
`normal` for how text looks, `page` `at-xy` `screen-width` `screen-height`
for where it goes, and `key` `key?` `ms` for a program that listens while it
moves. `help terminal` is the reference for all of them.

A game is these words plus a loop. `tutorial Snake` builds one from nothing,
and `buffered`, at the end of `tutorial Printing`, makes a full-screen
redraw arrive in one piece.

    tutorials          \ pick another lesson

Type `end-tutorial` to wrap up. Your `steer` and `sketch` words stay defined.
