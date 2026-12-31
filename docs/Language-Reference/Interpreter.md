# Interpreter

The words behind BasicForth's outer interpreter: looking words up, parsing input,
running execution tokens, evaluating strings, and resetting on error. (The
compile-time half — `[`, `]`, `literal`, `postpone` — is in `help compiler`.)

At a glance:

    words        ( -- )                 list the whole vocabulary
    find         ( c-addr u -- xt n | c-addr u 0 )  look a word up
    execute      ( xt -- )              run an execution token
    evaluate     ( i*x c u -- j*x )     interpret a string
    \            ( -- )                 comment to end of line
    (            ( "text)" -- )         inline comment, to the closing )
    parse-word   ( -- c-addr u )        next whitespace-delimited token
    parse-name   ( -- c-addr u )        standard alias of parse-word
    parse        ( char -- c-addr u )   parse up to a delimiter
    word         ( char -- c-addr )     parse to a counted string
    source       ( -- c-addr u )        the current input line
    source-id    ( -- 0|-1|fileid )     where input is coming from
    refill       ( -- flag )            make the next line the current one
    save-input   ( -- xn .. x1 n )      note the place in the input source
    restore-input ( xn .. x1 n -- flag ) go back to it; true if it cannot
    >in          ( -- a-addr )          variable: parse position in source
    >body        ( xt -- a-addr )       a CREATEd word's data field (only those)
    unused       ( -- u )               dictionary space remaining
    environment? ( c-addr u -- ... )    standard environment query
    catch        ( xt -- 0 | n )        run xt, trapping any throw
    throw        ( n -- )               jump back to the nearest catch
    quit         ( -- )                 restart the interpreter loop
    abort        ( -- )                 clear the stacks, restart
    abort"       ( flag -- )            abort with a message when flag set
    bye          ( -- )                 leave BasicForth

## words ( -- )
List every word currently in the dictionary, newest first.

    \ words            \ prints the whole vocabulary

## find ( c-addr u -- xt n | c-addr u 0 )
Look up a name. On success it **replaces** the name with `xt n`, where `n` is
non-zero: `-1` for a normal word, `1` for an immediate one, `2` for immediate
*and* compile-only (`if`, `[char]`). On failure it **leaves the name alone**
and pushes `0` — so the two cases leave different stack depths, and a caller
that may miss must drop two cells, not one. An empty name is never found.

    : run  ( c-addr u -- )  find 0= if  2drop  ." missing" cr  else  execute  then ;
    s" cr" run

Testing the flag with `nip` reads well but only balances on the success path:

    : found?  s" dup" find nip . ;  found?            \ -1
    : missing?  s" nope" find nip . drop ;  missing?   \ 0, and drop the name

## execute ( xt -- )
Run the word identified by an execution token (from `'` or `find`).

    2 3 ' + execute .     \ 5

## evaluate ( i*x c-addr u -- j*x )
Interpret the text in a string as if it were typed — compiling or executing it.

    : run  s" 2 3 +" evaluate . ;   run      \ 5

## \ ( -- )
Comment: ignore everything to the end of the line. In a file, that's the end
of the source line.

    1 2 + . \ this text is ignored     \ 3

## ( ( "text)" -- )
Inline comment: ignore everything up to the closing `)`. The convention is
stack-effect comments in definitions — `( n1 n2 -- n3 )`.

    : add5  ( n -- n+5 )  5 + ;
    1 ( ignored ) 2 + .    \ 3

## parse-word ( -- c-addr u )
Skip leading spaces and parse the next space-delimited word from the input,
returning it as a string. The basis of words that read their own arguments.

    \ : tick  parse-word find drop ;   \ (a simplified ')

## parse-name ( -- c-addr u )
The Forth-2012 standard name for `parse-word` — an alias; the two are
interchangeable.

## parse ( char -- c-addr u )
Parse from the input up to the next occurrence of `char` (no leading-space skip),
returning the text between.

    \ : rest-of-line  10 parse type ;

## word ( char -- c-addr )
Like `parse`, but skips leading delimiters and returns a *counted* string (use
`count` to get an address/length pair — see `help strings`).

    : shout  [char] ! word count type ;
    shout !!hey you! 5 .     \ hey you5

The one space or tab that ends the name before the text is skipped too,
whatever the delimiter. Any other space is part of the text, so a word that
runs `word` twice gets the one after the first delimiter:

    : two  2 0 do  [char] , word count type [char] | emit  loop ;
    two one, two,           \ one| two|

With a space as the delimiter (`bl word`), any white space counts as one. The
string is empty when nothing is left on the line. It sits at `here`, so use it
or copy it before anything else is put there. The count is one byte: text of
more than 255 characters does not fit, and `parse` has no such limit.

## source ( -- c-addr u )
The current input buffer (the line or string being interpreted).

## source-id ( -- 0 | -1 | fileid )
Where input is coming from: `0` for the terminal, `-1` for an `evaluate`d string,
or a file id when loading a file.

    source-id .       \ 0   (at the terminal)

The file id is some number that is neither `0` nor `-1`, and differs between
two files that are loading at once. Test it; do not hand it to the file words.
A file is read whole before any of it runs, so there is no open file behind
the id, and `read-line` or `close-file` given one fails.

    : typed? ( -- flag )  source-id 0= ;     \ true only at the terminal

## refill ( -- flag )
Fetch the next line of the input source and make it the line being
interpreted: `source` returns it and `>in` is 0. `false` means there was no
next line, and then nothing has changed. This is how a parsing word goes on
past the end of its line:

    : skip-to-end ( "... end-skip" -- )
        begin
            parse-word dup 0= if
                2drop  refill 0= if  exit  then     \ out of lines
            else
                s" end-skip" compare 0= if  exit  then
            then
        again ; immediate

    skip-to-end   nothing here is interpreted,
    however many lines it takes  end-skip  ." and on we go"

What the next line is depends on where input is coming from:

- **A file being loaded**: the file's next line, an empty one included. Loading
  goes on after the last line taken. A definition may start on one line and
  close on a refilled one; `see` shows all of it.
- **The prompt**: another line from the keyboard, read under the `... ` prompt
  with the same editing and history. Ctrl-D on an empty line answers `false`.
  Ctrl-C drops the whole group of lines and returns to the prompt. `see`,
  `redo` and `save` keep a group's lines together.
- **A pipe**: the next line of standard input, `false` at its end.
- **A string under `evaluate`**: there is none, so `false`.

In a worker thread `refill` is always `false`: the input source belongs to the
prompt's thread. A `throw` puts the input source back to where the `catch` was,
so a file's lines that `refill` took since then are read again. Lines typed or
piped in are not.

## save-input ( -- xn ... x1 n )
Leave a description of the current place in the input source: `n` cells and
their count, for `restore-input`. What the cells hold is BasicForth's business;
a program only keeps them.

## restore-input ( xn ... x1 n -- flag )
Go back to the place `save-input` described, so that the text after it is read
again. `false` means it was done. `true` means it cannot be, and then nothing
has changed. What stands after `restore-input` on its line is not read, unless
the way back leads through it again, so test the flag inside a definition:

    variable passes   0 passes !
    : rewind ( xn ... x1 n -- )  restore-input abort" cannot go back" ;
    save-input   .( hello )
    passes @ 0= [if]  1 passes !  rewind  [then]   \ in a file: hello hello

How far back it can go depends on where input is coming from:

- **A file being loaded**: any line of the same file, however many have been
  read since. Error messages name the right line again.
- **A string under `evaluate`**: anywhere in the same string.
- **The prompt or a pipe**: the line `save-input` ran on. Once another line has
  been read the answer is `true`.

It is also `true` when input comes from somewhere else than it did then, inside
an `evaluate`d string or a nested file, and in a worker thread. After that
string or file has ended it works again.

## >in ( -- a-addr )
A variable holding the parse position — the offset into `source` where the
interpreter will read next. Parsing words advance it; storing into it makes
the interpreter re-read (or skip) part of the line. Sharp tool.

    : parse2  >in @  parse-word type space  >in !  parse-word type ;
    parse2 hello      \ hello hello   (same token parsed twice)

## >body ( xt -- a-addr )
Given the xt of a **`create`d word** — which includes `variable` — return the
address of its data field.

    create cx 5 ,   ' cx >body @ .    \ 5
    variable vv     ' vv >body vv = . \ -1  (the variable itself)

**Only those.** A `create`d word stores a *pointer* to its data field, and
`>body` gives you that; a value or a constant keeps its number in the same cell,
and `>body` hands back whatever is there:

    99 value val    ' val >body .     \ 99   — the value, NOT an address
    42 constant kk  ' kk  >body .     \ 42   — likewise

So the result *looks* like a number you could use, and `@` on it will fault.
Any other word has no such cell, and gives a number that means nothing.
The standard says as much: `>BODY` is defined for `CREATE`d words and leaves
everything else undefined. (Gforth returns a real address in every case, which
it can because its bodies sit at a fixed offset from the xt; ours don't, so the
two disagree outside `create`.) No word gives the address of a value's cell —
read it by name and write it with `to`.

## unused ( -- u )
The number of free bytes left for data: what `allot`, `,`, `variable` and `create` take.
There are 64 MB of it. Compiled code has another 64 MB, the names of words 16 MB and
the text of compiled strings 4 MB, and none of those counts here.

    unused .          \ e.g. 67000000-ish

## environment? ( c-addr u -- false | i*x true )
Query a system attribute by name (e.g. `/COUNTED-STRING`, `MAX-N`). In the
standard the answer is `false` for a name the system does not know, otherwise
the value(s) and `true`. BasicForth answers `false` to every name.

## catch ( i*x xt -- j*x 0 | i*x n )
Run the execution token like `execute`, but trap any `throw` (or `abort`)
that happens inside it. Returns 0 on top if the word completed normally;
otherwise the thrown code n, with the stack depth restored to what it was
before `catch` ran (the cells the word consumed are unspecified — usually
you drop them). This is how a word cleans up after a failure instead of
losing control to the REPL:

    : risky  true abort" went boom" ;
    ' risky catch .        \ went boom, then -2   (we kept control)
    : game  ['] play catch  snd-close sdl-close  throw ;

The final `throw` re-raises a non-zero code after the cleanup — and is a
no-op for the normal 0.

**Ctrl-C** arrives as code -28, so `game` above also closes its window when you
stop it that way. A program can act on it:

    : play-on  ['] play catch
        dup -28 = if  drop ." Thanks for playing!"  else  throw  then ;

Uncaught, it prints `interrupted` and you are back at the prompt. At the prompt
itself Ctrl-C gives up the line you were typing, and a definition left open; it
does not leave BasicForth. Pressing it
twice quickly goes to the prompt whatever the program catches. It cannot stop a
C library part way: the break waits for the call to return, and if the call
never does, Ctrl-C warns you and the next one ends BasicForth. Worker threads
keep running.

## throw ( n -- )
If n is non-zero, jump back to the nearest enclosing `catch`, which returns
n; the stacks and input source are restored to their state at that `catch`.
`0 throw` does nothing (so an error code of 0 means "fine"). With no
enclosing `catch`, non-zero n resets to the REPL like `abort`, reporting
`uncaught exception: n` first — except for the standard codes -1 (`abort`)
and -2 (`abort"`), which stay silent because their message, if any, was
already printed, and -28 (Ctrl-C), which prints `interrupted`.

Some mistakes are no `throw`, and no `catch` sees them. They print one of these
and go to the prompt, with both stacks empty and your definitions kept:

    stack underflow           a word needed more items than there were
    stack overflow            more than 1024 items
    return stack overflow     recursion that never ends, or `>r` in a loop
    invalid memory address    `@`, `!`, `execute` or a return, to nowhere

    : must-fit ( n -- )  10 > if 1 throw then ;
    : try  ['] must-fit catch if ." too big" cr then ;

Codes are yours to define, but keep to positive numbers or the three standard
negatives above — the standard reserves the rest of the negative range.
`catch` restores the *stacks*, not the world: files, devices, and allocated
memory opened by the aborted word are still open (clean up like `game`
above).

## quit ( -- )
Reset the return stack and re-enter the interpreter loop, without clearing the
data stack — the normal "stop what you're doing and listen" reset.

## abort ( -- )
Clear the data stack and `quit`. The blunt-instrument error recovery.
Equivalent to `-1 throw`, so a `catch` traps it.

A word the interpreter cannot find is not an `abort`: it prints `? name`, skips
the rest of the line and leaves the stack as it was.

## abort" ( flag -- )  (text follows)
If the flag is true, print the message and `-2 throw` (the standard `abort"`
code) — a `catch` traps it as -2, message already printed. False consumes the
flag and carries on.

    : checked  1 abort" went boom" ;
    checked           \ went boom  (and aborts)

Inside a definition it compiles a guard that runs when the word does. Outside
one it acts immediately, which is what makes the everyday allocation check
work at the top of a file:

    1024 allocate abort" out of memory" value buf

`allocate` leaves an address *and* an error code; `abort"` takes the code, so
`value` gets the address.

## bye ( -- )
Leave BasicForth, restoring the terminal. If the session has unsaved work,
the dirty-guard asks first. A session with no file, in which all you typed
that would be saved is `require <file>` lines, is not unsaved work. (Scripts that need an exit *status* use
`bye-code` — `help scripting`.)

Ctrl-D on an empty line at the `> ` prompt is the same as typing `bye`, save
question included.

`bye` says `Goodbye!` as it goes. A script run from the command line with its
output sent to a file or a pipe leaves without it, so the file holds only what
the script printed.

    bye               \ Goodbye!

## See Also

- `help compiler` — `[`, `]`, `literal`, `postpone`, `compile,`.
- `help defining-words` — `'`, `[']`, and the words `>body` inspects.
- docs/Outer_Interpreter.md — how the REPL ties these together.
- docs/Exceptions.md — how `catch`/`throw` are built and their limits.
