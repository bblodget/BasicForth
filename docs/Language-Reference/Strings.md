# Strings

In BasicForth a string is usually an address/length pair on the stack:
`( c-addr u )` — a start address and a byte count. `s"` makes one, `type` prints
one, and the rest read, compare, and copy them. (`c-addr` means *character
address* — it has nothing to do with the C language. A *counted* string —
length byte first, unpacked by `count` — is the old Forth format; a
NUL-terminated *C* string is a `zaddr`, met only at the FFI border.)

`s"`, `s\"` and `."` work both ways: inside a definition they compile the string
into the word; at the prompt they act immediately.

At a glance:

    .(        ( "text)" -- )            print now, even while compiling
    ."        ( -- )                    print text (compiled into the word)
    s"        ( -- c-addr u )           make a string
    s\"       ( -- c-addr u )           make a string, with escapes like \n
    c"        ( -- c-addr )             make a counted string (compile-only)
    type      ( c-addr u -- )           print a string
    count     ( c-addr -- c-addr u )    counted string -> addr/len
    compare   ( c1 u1 c2 u2 -- n )      compare two strings (-1/0/1)
    /string   ( c u n -- c+n u-n )      drop n chars from the front
    -trailing ( c u -- c u2 )           drop trailing spaces
    bounds    ( c u -- c+u c )          a string as loop limits
    cmove     ( c1 c2 u -- )            copy u bytes, front to back
    cmove>    ( c1 c2 u -- )            copy u bytes, back to front
    blank     ( c u -- )                fill with spaces
    char      ( "name" -- c )           first char of the next word
    [char]    ( "name" -- c )           char, compile-time version

## .( ( "text)" -- )
Print text up to the closing `)` — immediately, even in the middle of
compiling. The classic use is progress messages from a file being loaded. The
text runs from after the space that ends `.(`; a second space is part of it.

    .( loading graphics...)   \ prints right now, compile mode or not
    7 . .( apples)            \ 7 apples

## ." ( -- )
Inside a definition: compile a string that is printed when the word runs. At
the prompt: print it right away. The text runs from after the space to the
closing `"`.

    : greet  ." hello" ;
    greet             \ hello
    ." hi there"      \ hi there

## s" ( -- c-addr u )
Inside a definition: compile a string and, at run time, push its address and
length. At the prompt: push the string via a transient buffer — valid until
the second-next interpreted `s"` (two can be live at once; max 256 chars).
A compiled string stays where it is for as long as the word exists. All of them
together have 128 KB, apart from the dictionary; past that a definition is
refused with `string space full`. Treat the text as read-only.

    : msg  s" abc" type ;
    msg               \ abc
    s" abc" type      \ abc

## s\" ( -- c-addr u )
`s"` with escapes: a backslash and what follows it stand for characters that
cannot be typed into a string.

    \n  newline (10)           \"  double quote
    \l  line feed (10)         \q  double quote
    \r  carriage return (13)   \\  backslash
    \m  the pair 13 10         \z  zero byte
    \t  tab (9)                \a  bell (7)
    \v  vertical tab (11)      \b  backspace (8)
    \f  form feed (12)         \e  escape (27)
    \x4A  the byte with that value, always two hex digits

The letters are lower case. Any other is an error: `bad escape: \d`. At the
prompt it uses the same two buffers as `s"`, with the same limit.

    s\" say \"hi\"\n" type     \ say "hi" and a new line
    s\" \x41\x42" type        \ AB

## c" ( -- c-addr )  (compile-only)
Compile a *counted* string and, at run time, push the address of its count byte.
`count` turns that into an address and length. For code written for counted
strings; elsewhere use `s"`. The text can be 255 characters long, the most a
byte can count.

    : msg  c" abc" ;
    msg count type    \ abc
    msg c@ .          \ 3

## type ( c-addr u -- )
Print `u` characters starting at `c-addr`.

    : msg  s" abc" type ;   msg       \ abc

## count ( c-addr -- c-addr u )
Convert a *counted* string (a length byte followed by the text) into an
address/length pair. Useful with `create`d strings.

    create cs  3 c, char a c, char b c, char c c,
    cs count type     \ abc

## compare ( c-addr1 u1 c-addr2 u2 -- n )
Compare two strings: `0` if equal, `-1` if the first is "less", `1` if "greater"
(lexicographic).

    : same  s" abc" s" abc" compare ;   same .    \ 0
    : diff  s" abc" s" abd" compare ;   diff .    \ -1

## /string ( c-addr u n -- c-addr+n u-n )
Drop the first `n` characters of a string (advance the address, shorten the
count).

    : tail  s" hello" 2 /string type ;
    tail              \ llo

## -trailing ( c-addr u -- c-addr u2 )
Shorten the count to drop trailing spaces.

    : trim  s" hi   " -trailing type ;
    trim              \ hi

## bounds ( addr u -- addr+u addr )
Turn an address and a size into the end and the start, which is what `do`
wants. Inside the loop `i` is the address of each character in turn, so there
is no pointer to carry on the stack. It works for any run of bytes, and with
`1 cells +loop` for a run of cells.

    : shout  s" hello" bounds do  i c@ 32 - emit  loop ;
    shout             \ HELLO

## cmove ( c-addr1 c-addr2 u -- )
Copy `u` bytes from the first address to the second, **low to high**. Correct
when the destination is below the source (or they don't overlap).

    create src 3 allot  create dst 3 allot
    char A src c!  char B src 1+ c!  char C src 2 + c!
    src dst 3 cmove  dst 3 type        \ ABC

## cmove> ( c-addr1 c-addr2 u -- )
Copy `u` bytes **high to low** — the right choice when the destination is above
the source and the regions overlap.

    create s2 3 allot  create d2 3 allot
    char X s2 c!  char Y s2 1+ c!  char Z s2 2 + c!
    s2 d2 3 cmove>  d2 3 type          \ XYZ

## blank ( c-addr u -- )
Fill `u` bytes with spaces (like `fill` with `bl`).

    create buf 3 allot  buf 3 blank  buf 3 type    \ (3 spaces)

## char ( "name" -- c )
Parse the next word and push the code of its first character — at the interpreter.

    char A .          \ 65

## [char] ( "name" -- c )  (compile-only)
The in-definition form of `char`: compile the next word's first character code as
a literal.

    : letterA  [char] A ;
    letterA .         \ 65

## See Also

- `help memory` — `fill`, `move`, and addresses behind these strings.
- `help printing` — `type` is also how pictured numeric output is printed.
- `help ffi` — passing strings to C: `>z` makes a NUL-terminated `zaddr`,
  `ztype` prints one a C function returned.
- docs/String_Words.md — the fuller treatment.
