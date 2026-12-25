\ BasicForth — intro, the program from the "Introducing BasicForth" video
\ Copyright (C) 2026 Brandon Blodget
\ SPDX-License-Identifier: GPL-2.0-only
\
\ The video builds this one word at a time at the prompt. It asks your
\ name, draws a red border, and says hello in the middle of the screen
\ in colors that change until you press a key.
\
\ The words have the names and the bodies they have in the video, in the
\ order it defines them. Words that were only practice are left out.
\
\ Usage:
\
\   basicforth examples/intro.fs
\
\ The last line defines `on-start`, so the show runs as soon as the file
\ has loaded, and the prompt follows it. `show` runs it again.

\ --- Hello, World ---

: hi  ( -- )  ." Hello, World! " ;

\ The first program many people typed into a home computer. It never
\ ends: Ctrl-C brings the prompt back.
: hello  ( -- )  begin hi cr again ;

\ --- A buffer for a name ---

create name 32 allot            \ room for 32 characters
variable name-len               \ how many of them are used

\ --- Make it personal ---

: ask  ( -- )
    ." What is your name? "
    name 32 accept  name-len ! ;

: you  ( -- c-addr u )  name name-len @ ;

: greet  ( -- )  ." Hello, " you type ." !" ;

\ --- Put it in the middle ---

\ Move the cursor to where the greeting starts when it is centered.
\ "Hello, " and "!" are 8 characters; the name is the rest.
: middle  ( -- )
    screen-width  name-len @ 8 +  -  2/
    screen-height 2/
    at-xy ;

\ --- Give it a border ---

: red-background  ( -- )  4 background page normal ;

\ Blank every row but the first and last, two columns in from each side.
: carve  ( -- )
    screen-height 1- 1 do
        2 i at-xy
        screen-width 4 - spaces
    loop ;

: border  ( -- )  red-background carve ;

\ --- Make it move ---

: rnd-color  ( -- )  15 rnd 1+ color ;           \ one of colors 1 to 15

\ Type a string with each character in a color of its own.
: sparkle  ( c-addr u -- )  bounds do rnd-color i c@ emit loop ;

: title  ( -- )  middle  s" Hello, " sparkle  you sparkle  s" !" sparkle ;

\ Draw the title again ten times a second until a key is pressed.
: shimmer  ( -- )  begin title 100 ms key? until  key drop normal ;

\ --- Put it all together ---

: show  ( -- )  ask border cursor-off shimmer cursor-on page ;

\ --- Turn it on ---

\ BasicForth runs a word of this name when the file has loaded.
: on-start  ( -- )  show ;
