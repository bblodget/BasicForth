# BasicForth — Outer Interpreter

The outer interpreter is the main REPL loop that makes BasicForth
interactive. It reads lines of input, breaks them into words, and for
each word either executes it, compiles it, or parses it as a number —
depending on the current STATE.

## REPL Loop

```
_start
  ├── Save argc/argv[1] + the full argv vector (arg_count/arg_base)
  ├── Initialize engine registers (DSP, code pointer, LATEST), HERE, sp0 and rp0
  ├── Set up guard pages (raw terminal mode is entered lazily on first input)
  ├── Load core.fs via INCLUDED (silent skip if not found)
  ├── If argv[1] given (a script):
  │     ├── shift-args (drop the script from the arg vector)
  │     ├── set script_running, load it via INCLUDED
  │     └── on error → exit non-zero (don't enter the REPL)
  ├── Print startup banner — only here (so a script that ended in
  │     bye/bye-code already exited) and only when stdout is a tty
  │
  └── repl_loop:
        ├── If script_running still set (a fault recovered here) → exit non-zero
        ├── Save rp0 and dict_anchor (for error recovery)
        ├── Print "> " prompt
        ├── ACCEPT a line into input buffer (Enter leaves a newline OWED;
        │     the next write to stdout pays it — see below)
        ├── Empty line? → re-prompt
        ├── Set source_addr, source_len, to_in (and cap_line_addr/len, the
        │     line the capture log gets when this one succeeds)
        ├── DROP the count
        │
        ├── call forth_interpret_line
        │   ├── returns 0? → print " ok\n" unless a definition is open,
        │   │                goto repl_loop
        │   └── returns 1? → print "? " + err_token + "\n", goto repl_loop
```

## The prompt, and what follows from it

Classic Forth prints **no readiness prompt**. It appends ` ok` to the line you
typed, so your input and its result share one line:

    : hello ." Hello World" cr ;  ok
    hello Hello World
     ok

That is a convention, not a rule — neither ANS Forth nor Forth 2012 specifies
a prompt or the `ok` — but it is near-universal, and gforth, SwiftForth and
VFX all follow it. The reasoning behind it is sound: in a Forth you are
*always* at the interpreter, so a readiness marker carries no information.
`ok` is a **completion** marker, and completion is the only news.

BasicForth departs from it on purpose, printing `> ` and putting output and
` ok` on the following lines. Four reasons:

1. **The pitch.** BasicForth is "boot up and start coding" like 1980s BASIC,
   and BASIC gave you a cursor as well as its `Ok`. Silence-until-you-type is
   the most common "is it hung?" reaction newcomers have to Forth.
2. **Input and output can never be confused.** That matters for the lessons
   and the reference pages, and concretely for `tests/test_lessons.py`, which
   locates a failing line by the echoed `> ` with no marker injection.
3. **Copy-paste safety.** With output on the input line, copying a session
   transcript back into the REPL re-feeds the output as input — paste
   `1 2 3 + + . 6` and the trailing `6` (which was *output*) gets pushed.
4. It is consistent across the pipe path, the PTY path, the `... `
   continuation prompt, and error reporting.

The cost we accept is one extra line per interaction. We tried the classic
format (2026-07-26) and reverted it: with no newline after the input, every
multi-line display — `list`, `see`, `help`, `.module` — began on the command
line (`> list : row ( n -- ) 8 .r cr ;`), bare Enter piled prompts sideways
(`>  >  > `), and errors landed on the echoed line where the lesson harness
does not look for them.

What we kept from that review is the **owed newline** (2026-07-28): Enter
prints no newline, and the next write to stdout pays it. A line that prints
nothing therefore keeps its ` ok` on the command line —

    > : foo 1 ;  ok
    > variable v  ok
    > 1 2 3 + + .
    6  ok

— while anything that prints still starts on a fresh line, because its first
byte pays the debt. It changes exactly one case (the silent line) and asks
nothing of how you write Forth: no leading-`cr` sweep, no display word needing
special care. The rule that makes it safe is that ` ok` is the only message
allowed to append; output, errors and prompts all flush first. See
docs/Platform_Layer.md for where the flag lives.

The other follow-up from that review — dropping ` ok` altogether — was decided
against on 2026-07-28: it is the most recognizable trait of a Forth REPL, and
a prompt reads as house style where its absence reads as a different language.
docs/TODO.md keeps the reasoning, including the variant that would pay for
itself (drop `ok`, show stack depth in the prompt).

### Why `cr` goes *after* your text here

The two conventions are coupled. gforth's `cr ." Hello"` exists to escape the
input line; we already start on a fresh one, so a leading `cr` just prints a
blank line. Ours is `." Hello" cr`.

This is not the deviation it first looks like: gforth's own library uses
`." …" cr` about 290 times against 47 for the leading form. Trailing `cr` is
the normal way to write Forth *code*; the leading form belongs to interactive
one-liners and the books that teach at the prompt. A word that ends its own
line composes the same everywhere.

The one place a leading `cr` earns its keep here is deliberate vertical space
— the tutorial footer does it to separate the bar from the step text.

### No `ok` while a definition is open

The `... ` continuation prompt already says "still compiling", so an `ok`
after every line just doubled the height of every multi-line definition. The
REPL suppresses it while a definition is open; errors still report normally.
gforth solves the same problem by printing `compiled` instead of `ok`, which
costs it nothing because its marker is inline.

"Open" cannot be judged from `STATE` alone — `[` interprets *inside* a
definition — so the test also reads LATEST's `F_HIDDEN` bit, which `:` sets
and `;` clears. The Ctrl-D guard asks the same question the same way.

That shared test is why an abandoned definition must not linger: the
per-line recovery snapshot points **at** the half-built header for a
definition spanning lines, so restoring it left `F_HIDDEN` set forever, and
everything that asked "is a definition open?" answered yes for the rest of
the session. Every abort path (`drop_partial_header` in core.s, a macro on
ARM64) now unlinks that header and gives its space back.

## forth_interpret_line

The interpret loop is a callable subroutine in core.s (not main.s), so
EVALUATE and INCLUDED can reuse it. It assumes the caller has set
`source_addr`, `source_len`, and `to_in`.

```
forth_interpret_line:
  loop:
    ├── PARSE-WORD → ( c-addr u )
    ├── u == 0? → drop 0 0, return 0 (success)
    │
    ├── compiling, and a local has that name? → DROP c-addr u, compile the local, loop
    ├── FIND → ( xt flag | c-addr u 0 )
    │   ├── flag == 0?  → not found, fall through to NUMBER
    │   ├── STATE == 0? → check compile-only (flag 2 or -2), EXECUTE xt, loop
    │   ├── flag == 1 or 2?   → IMMEDIATE: EXECUTE xt, loop
    │   └── flag == -1 or -2? → normal: compile_ref xt + header, loop
    │
    ├── DROP 0 flag
    ├── NUMBER → ( n true | c-addr u false )
    │   ├── false?     → not a number, fall through to error
    │   ├── STATE == 0? → DROP flag, leave n on stack, loop
    │   └── STATE != 0? → DROP flag, compile_number n, loop
    │
    └── Error:
        Save token in err_token_addr/err_token_len
        If a definition is open: reset STATE, go back to dict_open
        return 1 (error)
```

Returns: 0 = success, 1 = error. On error, the offending token is stored
in `err_token_addr` and `err_token_len` for the caller to format its own
error message.

## Data Flow

The key design is that FIND and NUMBER both preserve the original
`c-addr u` on failure, so they chain naturally:

1. **PARSE-WORD** returns `( c-addr u )` pointing into the input buffer
2. **FIND** tries to look it up. On failure returns `( c-addr u 0 )` —
   the original string is preserved
3. After dropping the 0, **NUMBER** gets `( c-addr u )` — the same string
4. If NUMBER also fails, `( c-addr u )` is still available for the error
   message

## Interpret vs Compile Mode

The STATE variable controls whether the interpreter executes or compiles:

| STATE    | Words                    | Numbers                   |
|----------|--------------------------|---------------------------|
| 0        | EXECUTE immediately      | Push to data stack        |
| non-zero | `compile_ref` (compile a reference) | `compile_number` (compile the number) |

**IMMEDIATE words always execute**, even in compile mode. This is how `;`
can end a definition and `'` can parse the next word at compile time.

The FIND return flag distinguishes the cases:
- `flag == 1` — word is IMMEDIATE (always execute)
- `flag == -1` — word is normal (compile in compile mode)
- `flag == 2` — IMMEDIATE and compile-only: an error in interpret mode
- `flag == -2` — normal and compile-only: an error in interpret mode

## Input Buffer Variables

Four global variables in `core.s` manage the input source:

| Variable      | Purpose                                          |
|---------------|--------------------------------------------------|
| `source_addr` | Pointer to the current input buffer              |
| `source_len`  | Total length of the input line                   |
| `to_in`       | Current parse offset (advanced by PARSE-WORD)    |
| `name_end`    | Address where PARSE-WORD last ended a name       |

The first three are set by the REPL after each ACCEPT and read by PARSE-WORD.
Multiple calls to PARSE-WORD within one line advance `to_in` to extract
successive tokens. It is left on the space after a token. `(name-end?)` is true
while it is still there, by `name_end`: WORD drops that one space, which belongs
to the name, and keeps any other.

EVALUATE and INCLUDED save and restore these variables so nested input
sources work correctly. EVALUATE saves them in callee-saved registers and on the return stack;
INCLUDED sets them per-line as it processes the file.

## Loading a file: the line walk

INCLUDED maps the file and interprets it one line at a time. Where it is lives
in globals, because a word on the line being interpreted may move it on:

| Variable        | Purpose                                                   |
|-----------------|-----------------------------------------------------------|
| `walk_base`     | The buffer being walked, 0 when there is none             |
| `walk_size`     | Its length                                                |
| `walk_next`     | Offset of the first line not yet handed out               |
| `file_line_num` | Number of the current line, for error messages            |
| `cur_line_off`  | Offset of the current line, for `see` and `where`         |

`take_line` hands out the line at `walk_next`: it sets the three input buffer
variables and `cur_line_off`, and moves `walk_next` past the line. `walk_lines`
is the loop: take a line, interpret it unless it is empty, let `src_finalize`
record where the definitions completed on it end, count it, until the buffer
runs out or a line fails.

In a file, REFILL takes a line and counts it in the same way, from inside
`forth_interpret_line`. The interpreter rereads the input buffer variables for
every word, so it goes on with the new line, and the loop goes on after it. The
loop gives `src_finalize` the value `walk_next` has *after* the line, which is
past every line REFILL added, so a definition that closes on one of them is
recorded whole.

Captured source is replayed (`redo`, `define`) by the same loop, through
`(evaluate-lines) ( c-addr u -- )`, so REFILL finds the lines of a typed group
again. There `source_id` is -1 as under EVALUATE. In a file it is the buffer's
address, and only then are `file_line_num`, `cur_line_off` and the definitions'
spans kept.

Who keeps the walk:

- **`(evaluate-lines)`** saves and restores the walk around its buffer.
- **INCLUDED** saves the walk, the line number and the file name on entry and
  restores them on every exit, so a nested load leaves its parent's place alone.
- **EVALUATE** sets `walk_base` to 0 for the length of its string, so REFILL is
  false there. The address of the string would not do as a test: `s"` at the
  prompt or in a file returns text inside the line itself, and so inside the
  buffer being walked.
- **CATCH** has the walk in its frame. A throw goes back to the line the
  `catch` was on, and loading resumes with the one after it, even if REFILL had
  gone further.
- **`repl_loop`** sets `walk_base` to 0. Every path that abandons a load
  without unwinding it (an uncaught throw, `quit`, a stack fault, a full
  dictionary) ends there.

## REFILL at the prompt and on a pipe

When no buffer is being walked and `source_id` is 0, REFILL calls `repl_refill`
in main.s. It prints the `... ` prompt and reads a line the way the REPL does:
through the line editor hook when that is engaged (`(refill-line)` in core.fs,
which is `(edit-line)` with the wider prompt margin, and with Ctrl-D meaning
the end of the input), otherwise through `accept_line`.

- **The end of the input.** `accept_line` is ACCEPT without the exit: it reads
  with `platform_key_or_eof` and reports the end. `accept` and `key` still end
  the process there, so the REPL does too. Text after the last newline counts
  as a line.
- **Where the line goes.** Into one of two buffers, whichever the current line
  is not in; the line typed at the prompt keeps `input_buf`. So a read that
  comes to nothing leaves the current line alone, and a throw can return to the
  typed line however many lines were read since. A `catch` on a refilled line
  loses that line at the second REFILL after it. The frame holds `term_reads`,
  the number of reads so far, by which `throw` can tell; it then skips the rest
  of the line.
- **The capture log.** The REPL hands `(capture-line)` one line, after it has
  succeeded. Before REFILL replaces a line it hands it to `(capture-refill)`,
  which adds it to the pending group, and it points `cap_line_addr` and
  `cap_line_len` at the new one. The group ends up with every line in order. An
  error, or Ctrl-C, drops the group through `(capture-reset)`.
- **Ctrl-C.** A program is running, so it is a `-28 throw` like any other.

## SAVE-INPUT and RESTORE-INPUT

SAVE-INPUT leaves eleven cells and their count: the input buffer variables with
`name_end`, `source_id`, the walk, `file_line_num`, `cur_line_off`, and
`input_lines`, the number of lines the terminal or a pipe has handed out.
RESTORE-INPUT first asks whether it is a place in the current source, and
answers true without touching anything if it is not:

- **A buffer being walked** (a file, or captured source being replayed): the
  same `source_id`, `walk_base` and `walk_size`. The buffer is all in memory, so
  any line of it will do, before or after the current one. In a file
  `src_finalize` runs first, because the definitions completed on the lines
  being left end there, and the loop will only see `walk_next` moved back.
- **Anything else** has only its current line: the same `source_addr`,
  `source_len` and `input_lines`. The count is what tells a typed line from the
  next one, which is read into the same place.

A worker thread has no input source, as for REFILL.

## Words Used by the Interpreter

| Word             | Stack Effect                                       | Role                     |
|------------------|----------------------------------------------------|--------------------------|
| `ACCEPT`         | `( c-addr max -- count )`                          | Read a line with editing |
| `PARSE-WORD`     | `( -- c-addr u )`                                  | Extract next token       |
| `FIND`           | `( c-addr u -- xt flag \| c-addr u 0 )`           | Dictionary lookup; flag 1, -1, 2 or -2 |
| `NUMBER`         | `( c-addr u -- n true \| c-addr u false )`         | Parse as number          |
| `EXECUTE`        | `( xt -- )`                                        | Call execution token     |
| `compile_ref`    | xt in RAX/X0, header in RDX/X1                     | Compile a reference to a word (see [Compiler.md](Compiler.md)) |
| `compile_number` | consumes value from RAX/X0                         | Compile a number, as an instruction that pushes it or as part of another one (see [Compiler.md](Compiler.md)) |
| `DROP`           | `( a -- )`                                         | Clean up flags           |

## Stack Persistence

The data stack persists across lines. Items pushed on one line are
available on the next:

```
> 3 4
 ok
> + .
7  ok
```

## Error Handling

When a token is neither a dictionary word nor a valid number, the
interpreter prints `? <token>` and aborts the rest of the line. Items
already pushed or executed on that line remain on the stack.

```
> 1 2 hello 3
? hello
> .s
<2> 1 2
```

In this example, `1` and `2` were pushed before the error. `3` was never
reached because `hello` caused an abort.

### Error During Compilation

If an error occurs while compiling a definition, the interpreter also:

1. Resets STATE to 0 (back to interpreting)
2. Puts LATEST, HERE and the header, code and string pointers back to what `:` saved
   before it started ([Compiler.md](Compiler.md#dictionary-records))

This discards the partial definition completely. Earlier definitions on the
same line are not affected — the save point is per-definition (set by `:`),
not per-line.

```
> : FOO 42 ; : BAR typo
? typo
> FOO .
42  ok
```

FOO completed before the error and survives. BAR is rolled back.
