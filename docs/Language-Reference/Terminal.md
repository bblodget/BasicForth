# Terminal I/O

Reading the keyboard and writing to the screen: characters, lines, cursor
positioning, and timing. Words that read keys or move the cursor only do
something useful at an interactive terminal, so a few below are described rather
than shown.

At a glance:

    emit        ( char -- )       print one character
    cr          ( -- )            newline
    space       ( -- )            one space
    spaces      ( n -- )          n spaces
    key         ( -- char )       wait for a keypress
    key?        ( -- flag )       has a key been pressed?
    accept      ( c u1 -- u2 )    read a line into a buffer
    page        ( -- )            clear the screen
    at-xy       ( x y -- )        move the cursor (0,0 = top left)
    screen-width  ( -- n )        terminal width in columns
    screen-height ( -- n )        terminal height in rows
    cursor-off  ( -- )            hide the cursor
    cursor-on   ( -- )            show it again
    color       ( n -- )          text color (0-15, QBasic palette)
    background  ( n -- )          color behind the text (same palette)
    bold        ( -- )            bold text on
    italic      ( -- )            italic text on
    reverse     ( -- )            reverse video on
    normal      ( -- )            reset color/background/bold/italic/reverse
    buffered    ( -- )            save up output instead of printing at once
    flush       ( -- )            send what is saved up
    unbuffered  ( -- )            print at once again
    ms          ( n -- )          sleep n milliseconds
    ms@         ( -- n )          monotonic milliseconds counter
    key_up key_down key_left key_right key_escape
                ( -- code )       arrow/escape key codes from key

## emit ( char -- )
Print one character by its code.

    65 emit           \ A

## cr ( -- )
Start a new line. Put it **after** what you print — `." Hello" cr` — so a word
ends its own line:

    : two  ." line1" cr ." line2" cr ;
    two               \ line1 / line2

Books and interactive examples from other Forths often put `cr` first
(`cr ." Hello"`). That is for systems whose ` ok` sits on the line you typed,
where output needs a newline to escape it; BasicForth's `> ` prompt already
leaves you on a fresh line, so a leading `cr` prints a blank one. In *code*
the trailing form is standard everywhere — gforth's own library uses it about
six times as often. See docs/Outer_Interpreter.md for the full story.

## space ( -- )
Print one space.

    : ab  ." a" space ." b" ;   ab    \ a b

## spaces ( n -- )
Print `n` spaces.

    : ab  ." a" 3 spaces ." b" ;   ab \ a   b

## key ( -- char )
Wait for a keypress and return its character code. Blocks until a key is pressed.

    \ : pause  ." press a key" key drop ;

## key? ( -- flag )
True if a key is waiting to be read — a non-blocking check you can poll in a loop
without stopping for input.

    \ begin key? until      \ spin until a key is available

## accept ( c-addr +n1 -- +n2 )
Read a line of input (up to `n1` characters) into the buffer at `c-addr`, with
backspace editing, and return the number of characters actually read.

    \ : ask  pad 80 accept  pad swap type ;

## page ( -- )
Clear the screen and move the cursor to the top-left.

## at-xy ( x y -- )
Move the cursor to column `x`, row `y` (counting from `0 0` at the top-left).

    \ : hi  page  10 5 at-xy  ." here" ;

## screen-width ( -- n )
The terminal width in columns.

    screen-width .    \ 80

## screen-height ( -- n )
The terminal height in rows.

    screen-height .   \ 25

## cursor-off ( -- )
Hide the text cursor (useful while drawing).

## cursor-on ( -- )
Show the text cursor again.

## color ( n -- )
Set the text (foreground) color from the 16-color QBasic/VGA palette: 0 black,
1 blue, 2 green, 3 cyan, 4 red, 5 magenta, 6 brown, 7 white, and 8–15 the
bright variants (14 is yellow, 15 bright white). Stays in effect until
changed or `normal`. Like all the attribute words, it emits nothing when
output is piped or redirected, so scripts stay clean.

    \ 4 color ." warning!" normal cr

## background ( n -- )
Set the color behind the text, from the same 16-color palette as `color`.
Stays in effect until changed or `normal`. Only the characters printed after
it get the color; `page` right after it clears the whole screen to that color
on most terminals.

    \ 15 color 1 background ."  white on blue " normal cr
    \ 1 background page

## bold ( -- )
Turn on bold text. `normal` turns it off.

    \ bold ." heading" normal cr

## italic ( -- )
Turn on italic text. `normal` turns it off. (How italics look depends on
the terminal — a few older ones show them as color or reverse instead.)

    \ italic ." emphasis" normal cr

## reverse ( -- )
Turn on reverse video (swap foreground and background) — good for status bars
and highlights. `normal` turns it off.

    \ reverse ."  -- score: 42 --  " normal cr

## normal ( -- )
Reset all text attributes: color, background, bold, italic, and reverse. BasicForth also
resets attributes automatically on exit.

## buffered ( -- )
Save up what the program prints and send it in large pieces. Output normally
goes to the terminal as it is printed, one small piece at a time, which is
slow when there is a lot of it and can show a half-drawn screen.

    : lines  buffered  1000 0 do  i . cr  loop ;
    lines             \ 0 to 999, several times faster

A program that redraws the screen says `buffered` once, at the start, and each
frame then appears all at once:

    \ : game  buffered page  begin frame 50 ms done? until  unbuffered ;

What is saved is sent when there are 8192 bytes of it, and before anything that
waits or that writes to the terminal some other way: `key`, `key?`, `accept`,
`ms`, `sh`, a call into a C library, output to `stderr`, `stdout close-file`,
an error, Ctrl-C, the
prompt, and the end of the program. Returning to the prompt also ends
`buffered`.

A program that prints a little and then computes for a while needs `flush`, or
nothing shows until later. Only `stdout` is saved up, wherever it goes, and
only for the main program: a thread's output is printed at once. If something
outside stops the program (`kill`, `timeout`, its terminal closing), what was
saved is sent first. Only `kill -9` loses it.

A script that writes a lot to a file or a pipe should say `buffered` on its
first line. There it lasts for the whole run:

    buffered
    : rows  1000000 0 do  i . i i * . cr  loop ;
    rows  bye

Run as `basicforth rows.fs > rows.txt`, that is many times faster than without
the first line, and the file is the same.

`stdout close-file` ends `buffered` too, and `buffered` does nothing while
`stdout` is closed. In a thread, `stdout close-file` returns an `ior` of 16
(busy) while the main program is buffered.

## flush ( -- )
Send what `buffered` has saved so far, and carry on saving.

    : work  ms@ 300 +  begin ms@ over > until  drop ;
    : dots  buffered  5 0 do  ." ."  flush work  loop ;
    dots              \ one dot at a time; without flush, all at the end

In the standard, `flush` belongs to the optional block words, which BasicForth
does not have. A program that brings its own replaces this one.

## unbuffered ( -- )
Send what is saved and go back to printing at once.

    \ unbuffered       \ when the drawing is over

## ms ( n -- )
Pause for `n` milliseconds.

    \ 500 ms           \ wait half a second

## ms@ ( -- n )
A free-running millisecond counter — read it twice and subtract to time an
operation.

    \ ms@  ... work ...  ms@ swap -  .   \ elapsed ms

## key_up key_down key_left key_right key_escape ( -- code )
Constants for the abstract key codes `key` returns for the arrow keys (the
platform layer parses their escape sequences into single codes: 129–132) and
Escape (27). The game-loop idiom:

    : steer  key? if key case
        key_up    of  go-up     endof
        key_left  of  go-left   endof
        key_escape of quit-game endof
      endcase then ;

## See Also

- `tutorial Terminal` — the hands-on version: colors, `at-xy`, and a
  character steered with the arrow keys.
- `help printing` — `.`, `.s`, and friends for printing numbers.
- `help strings` — `type` and `."` for printing text.
- docs/Platform_Layer.md — how these map to terminal/syscall operations.
