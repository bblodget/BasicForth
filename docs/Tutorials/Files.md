# Files — Data That Outlives the Program

A variable is gone the moment you type `bye`. A file is not. This lesson
writes a file, reads it back, adds to it, and ends with a best score that is
still there tomorrow. About fifteen minutes, typing as you go.

It makes two files in the current directory, `scores.txt` and `best.txt`, and
deletes them at the end. If you already have files with those names, `cd`
somewhere else first.

This is a *lesson*: short steps, one idea each. After each step you're back at
the prompt to try it. Type `next` to continue, `back` for the step before,
`step` to see this one again, and `end-tutorial` to stop (your definitions
stay).

Type `next` to begin.

## Make a file

`create-file` takes a name and a way to open it. `w/o` means write only:

    s" scores.txt" w/o create-file .s

It leaves two numbers. The top one is the **ior**, the I/O result: 0 means it
worked. Under it is the **fileid**, the number every other file word will ask
you for. Yours may differ from mine.

## Write to it

Put the fileid in a variable, then write two lines and close the file:

    variable fid
    drop  fid !
    s" Ada 120" fid @ write-line .
    s" Grace 95" fid @ write-line .
    fid @ close-file .

Three more iors, all 0. The `drop` threw away the first one. Now look at what
you made:

    cat scores.txt

## When it goes wrong

Files fail for reasons your program does not control. Open one that isn't
there:

    s" nope.txt" r/o open-file .

Not 0 this time. On Linux, 2 means there is no such file. `open-file` did not
stop you: it left the number and carried on, and the fileid under it is
useless. Throw it away:

    drop

## A word that checks

Looking at every ior yourself gets old, and dropping them hides trouble. Let a
word do it:

    : must ( ior -- )  abort" file trouble" ;

0 passes through quietly. Anything else prints the message and stops:

    s" nope.txt" r/o open-file must

From here on, every file word is followed by `must`.

## Read a line

Reading needs somewhere to put the text. Make 80 bytes, then open the file to
read, `r/o`:

    create buf 80 allot
    s" scores.txt" r/o open-file must fid !
    buf 80 fid @ read-line .s

Three results: the line's length, a flag, and the ior on top. The text itself
is in `buf`. Check the ior, drop the flag, and use the length to print it:

    must drop  buf swap type

## The end of the file

Each `read-line` carries on where the last one stopped:

    buf 80 fid @ read-line must . .     \ -1 8

The flag is -1, true: there was a line, 8 characters long. Again:

    buf 80 fid @ read-line must . .     \ 0 0

Now the flag is 0. That is how you know the file has ended. Don't go by the
length: a blank line has length 0 too, but its flag is still true.

    fid @ close-file must

## Read them all

Keep going while the flag is true, and you have a loop:

    : show ( c-addr u -- )
        r/o open-file must fid !
        begin  buf 80 fid @ read-line must  while
            buf swap type cr
        repeat  drop
        fid @ close-file must ;

    s" scores.txt" show

`while` uses up the flag and leaves the length for `type`. The `drop` is for
the last length, the 0 that came with the end of the file. A line too long for
`buf` is cut to 80 characters.

## Count instead

The loop is the pattern, and the middle is yours. This one never looks at the
text:

    : count-lines ( c-addr u -- n )
        r/o open-file must fid !
        0  begin  buf 80 fid @ read-line must nip  while  1+  repeat
        fid @ close-file must ;

    s" scores.txt" count-lines .      \ 2

`nip` drops the length from under the flag.

## Emptied in one word

`create-file` does not mind if the file already exists. It empties it:

    s" scores.txt" w/o create-file must fid !
    fid @ close-file must
    s" scores.txt" count-lines .      \ 0

Ada and Grace are gone, with no question asked. Use `create-file` to start a
file, and `open-file` for one you want to keep.

## Add to the end

A freshly opened file starts at its first byte, so writing would go over what
is there. `reposition-file` moves you. `file-size` says how far:

    : add-line ( c-addr u -- )
        s" scores.txt" r/w open-file must fid !
        fid @ file-size must  fid @ reposition-file must
        fid @ write-line must
        fid @ close-file must ;

    s" Ada 120" add-line
    s" Grace 95" add-line
    s" scores.txt" show

`r/w` is read and write. Both lines are there, because each one went after the
last.

## Save a number

A file holds text, so a number has to become text first. `<# #s #>` does that,
as in `tutorial Printing`:

    variable best
    : save-best ( -- )
        s" best.txt" w/o create-file must fid !
        best @ s>d <# #s #>  fid @ write-line must
        fid @ close-file must ;

    120 best !  save-best
    cat best.txt

Emptying the old file is just what you want here: there is only ever one best
score.

## Load it back

`>number` turns text into a number again:

    : load-best ( -- )
        s" best.txt" r/o open-file if  drop exit  then  fid !
        buf 80 fid @ read-line must drop >r
        0 0 buf r> >number 2drop drop best !
        fid @ close-file must ;

    0 best !  load-best  best @ .     \ 120

The first line uses `if`, not `must`. The first time anyone plays there is no
`best.txt`, and that is not trouble. `best` simply stays as it was.

## A score that stays

Put the two together:

    : try-score ( n -- )
        dup best @ > if  best ! save-best ." New best!"
        else  drop ." Not this time."  then cr ;

    150 try-score
    90 try-score

The first is a new best, so it goes to disk. The second changes nothing.

## Leave and come back

150 is in `best.txt` now, whatever happens to `best`. To watch it survive,
save your words, quit, and start again with the file you saved:

    \ save hiscore.fs
    \ bye
    \ $ basicforth hiscore.fs
    \ > load-best  best @ .           (150)
    \ > tutorial Files 15             (back to this step)

Quitting ends the lesson, and the last line picks it up again here. Or skip
this one and type `next`.

## Tidy up

`delete-file` takes a name and leaves an ior. There is no undo:

    s" scores.txt" delete-file .      \ 0
    s" best.txt" delete-file .        \ 0

Ask again and the answer is 2, no such file:

    s" best.txt" delete-file .        \ 2

`load-best` still works. With nothing to read, it leaves `best` alone. If you
saved `hiscore.fs`, it is yours to keep or delete.

## Where to go next

The whole pattern is **open, check, read or write, close**. `help files` has
the rest: `read-file` and `write-file` for data that isn't lines, `rename-file`,
and `open-pipe`, which reads a shell command's output with the `read-line` loop
you already know. `examples/lines.fs` and `examples/sort.fs` are small programs
built from these words. `tutorial Modules` is about the other kind of file, the
one your program lives in.

    tutorials          \ pick your next lesson

Type `end-tutorial` to wrap up. Your words stay defined.
