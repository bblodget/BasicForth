# Exceptions — CATCH and THROW

The Forth 2012 exception wordset: `catch ( xt -- 0 | n )` runs a word while
trapping any `throw ( n -- )` raised inside it, restoring the stacks and
returning the thrown code instead of losing control to the REPL. Before this,
the only unwind was `abort` — "throw to top level" — so every library that
could fail needed a non-aborting `?`-variant (`snd-open?`, since retired);
`catch` is the
general case, and `allocate throw` / cleanup-then-rethrow become natural
idioms.

```forth
: game   ['] play catch          \ run the game, trapping any error
         snd-close sdl-close     \ cleanup happens on BOTH paths
         throw ;                 \ re-raise a real error; 0 throw is a no-op
```

## Semantics

- `catch` pops the xt and runs it like `execute`. Normal completion returns
  0 on top of whatever the word left. A `throw n` (n non-zero) anywhere below
  returns n instead, with **both stack pointers restored** to their values at
  `catch` time — the cells the xt consumed are still counted but their
  contents are unspecified (the usual idiom drops them).
- `0 throw` does nothing; an ior of 0 means "fine".
- Uncaught non-zero `throw` behaves like `abort` always has (clear stacks,
  reset to the prompt), first reporting `uncaught exception: n` — except for
  the codes -1 (`abort`), -2 (`abort"`) and -260 (an error in an `evaluate`
  or a load), which stay silent because any message was already printed, and
  -28 (Ctrl-C), which prints `interrupted` and puts back the terminal's color
  and cursor.
- **Ctrl-C is `-28 throw`**, raised wherever the program happens to be. See
  Ctrl-C below.
- `abort` **is** `-1 throw` and `abort"` throws `-2` (Forth 2012), so
  `catch` traps every `abort" ..."` guard in core.fs and the libraries.
  Deviation from the standard: our `abort"` prints its message at throw
  time and does not pass it to the handler, consistent with "errors are
  printed, not returned".
- Per the standard, `throw` also restores the **input source specification**
  in use at the `catch` — so throwing across `evaluate` or `included` leaves
  the interpreter parsing the right buffer (see below).
- `catch` restores the *stacks*, not the world: files, devices, heap blocks,
  and dictionary changes made before the throw stay as they are. Cleanup is
  the catcher's job (the `game` pattern above). A throw across a `marker`
  run does not un-run the marker.

## How it works (core.s, both architectures)

A `handler` global holds the return-stack address of the innermost live
exception frame (0 = none). `catch` pushes a frame on the return stack and
links it: the previous handler (chain link), the data-stack pointer, the two registers that
hold the index of a running loop (docs/Conditionals.md, "Counted Loops"), and the
interpreter's input-source + file-error context (`source_addr`/`source_len`/
`>in`/`source-id`, `il_rsp`/`il_sp`, whether a file is loading and how far it
has been read, and the INCLUDED error-reporting globals) — exactly the state `evaluate` and `included` save in their own
frames and restore cooperatively on normal return, which a throw unwinds
past. It also holds LATEST, which only a -28 looks at (below). `throw` sets the return-stack pointer to `handler`, pops the frame
back into the globals, and returns — landing in `catch`'s caller.

Because a stale handler pointing into an abandoned return stack would be
memory corruption, every path that abandons the return stack maintains it:

- `repl_loop` zeroes `handler` at the top of every line (this also covers
  the guard-page fault recovery, `dict_full` and its kin, which resume there);
  `quit` and the uncaught-throw reset zero it directly.
- The compile-error longjmp (`.Lcf_abort`) unwinds only to the innermost
  `forth_interpret_line`, so it *walks the chain*, unlinking just the frames
  inside the abandoned region — a `catch` armed outside an `evaluate`
  survives an undefined word inside it.

Frames are pushed with `STP` pairs on ARM64, keeping SP 16-byte aligned.

## Ctrl-C

The terminal turns Ctrl-C into SIGINT. `sigint_handler` (platform_linux.s)
does not unwind anything: it changes the interrupted context's program counter
to `break_entry` (core.s) and returns, and `break_entry` joins `throw` with
-28. A loop therefore pays nothing for being stoppable, and `catch`, the source
restore and the uncaught path are the ones every other throw uses.

It is installed only when stdin is a terminal, so a script fed through a pipe
dies of SIGINT as it always did. So does a file that is still loading from the
command line, unless it has a `catch` armed.

Stopping at *any* instruction is safe because of what each piece keeps true:

- **The stacks** come from the `catch` frame, or are reset. Nothing the
  interrupted code had in a register is used, except the code pointer and LATEST. The index of
  a loop around the `catch` comes from its frame as well.
- **The code pointer and LATEST** live in registers, so the engine must not borrow those
  registers for anything else on the REPL thread. The one place that does
  (`platform_popen`) holds breaks off.
- **A word being built is HIDDEN** until its last instruction clears the flag.
  If the break finds LATEST hidden, the definition can never be finished and is
  dropped. When something catches, that applies only to a definition opened
  since the `catch`, which is what LATEST in the frame is for.

Four places cannot be stopped where they stand:

| Where | What happens |
|-------|--------------|
| A child process has the terminal (`sh`, `edit`) | Ignored here: the key was for the child |
| The REPL is reading a line | `platform_key` returns 3; the line, and a definition still open, are dropped; the stack is kept |
| C code, or a stretch with `break_hold` set | Noted in `break_pending`; `break_check`, on the way back from every C call, raises it |
| Another thread took the signal | Passed on to the REPL thread |

Code counts as C when the program counter is outside the program's own image,
which contains the dictionary.

A program that catches everything in a loop would be impossible to stop, so a
second press within half a second skips its handlers. If a C call never
returns, a later press prints a warning and the next one ends the process.

Catch-all handlers in our own code must let -28 through: `(pk-up-name)` and
`(pk-refresh-line)` in pkg.fs carry on after a failure, but not after this one.

Not cleaned up, as with any throw: open files, windows, worker threads, and the
mapping of a file whose load was cut short.

## Interactions and limits

- **Faults are not throws.** A stack underflow or overflow, a full return stack or
  a bad address inside a caught word still recovers to the REPL (the fault handler cannot
  unwind to a Forth frame safely); the `catch` never returns. The session
  survives either way.
- **An interpreter error is a throw only in a nested line.** An undefined
  word inside an `evaluate`, or in a file loaded with `include`, `included`
  or `require`, is reported (`? word`, or `file:line: ? word`) and then
  thrown as -260, so an outer `catch` sees -260. In the line typed at the
  prompt it is no throw: the line ends, and the data stack is left alone.
- A throw out of an `included` file stops the load, and the file can be loaded
  again: `included` catches it, takes the file off the list of files being
  loaded, and throws it on. A fault skips that, so the next `included` clears
  the list when nothing is loading. The file's mmap and fd are not cleaned up
  (same class as the fault-time include leak already on the books — a
  fault-time cleanup registry would fix both).
- Codes: use positive numbers (or -1/-2 via `abort`/`abort"`) for your own
  errors; the standard reserves the rest of the negative range.

## Testing

Unit tests (both arches): clean catch returns 0, thrown code returned, depth
restored on throw, `0 throw` no-op — via `test_throw*` xt wrappers in the
test helpers. Integration tests (`CATCH / THROW` section): uncaught-throw
report + session survival, silent uncaught `abort`, `abort"` trapped as -2,
nested catch with rethrow, throw across `evaluate` and across `included`
(input source restored — the rest of the line runs), and an error inside a
caught `evaluate` leaving the outer handler armed. Ctrl-C needs a terminal, so
its tests are in `tests/test_line_editor_pty.py` (section 14).

## Scope / next

- Retiring `?`-variants: **`snd-open?` is gone** (2026-08-06). The estimate
  that they "cost nothing" was wrong twice over. The `?` read as a question
  when the word actually *opens*, so calling it to ask opened a second device
  and leaked the first; and its true-means-success flag fought `abort"`,
  which fires on true — `snd-open? abort" ..."` aborted precisely when the
  open worked. It is now one word, `snd-open ( -- ior )`, 0 for success like
  `allocate` and `open-file`, so `drop` and `abort"` both read straight. The
  question it was mistaken for is `snd-ready?`.
- **`pad-open?` went the same way** (2026-08-07), for the same two reasons —
  `pad-open ( n -- ior )` with `pad-why` for the detail, and `pad?` as the
  predicate it was mistaken for. No `?`-spelled opener remains.
- Whether `catch` should replace the remaining fallible-open pattern outright
  is still open; the ior convention is the smaller change and matches the
  rest of the system.
- Giving interpreter errors and guard faults the standard throw codes
  (-4 stack underflow, -13 undefined word, ...) would let programs tell the
  errors apart and trap faults too; revisit if a real need appears.
