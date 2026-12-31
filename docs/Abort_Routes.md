# Abort Routes

Every way an error reaches `forth_interpret_line`'s error exit, and what each
one does to an open definition on the way.

Line numbers are omitted deliberately — they rot. Labels are stable and
greppable, and both architectures use the same ones.

**One global is spelled differently per arch**: x86 calls it `il_rsp`, ARM64
calls it `il_sp`. This file writes `il_rsp` for both; grep for `il_sp` on
ARM64.


## The callers of `forth_interpret_line`

It returns a status: **0 = success, 1 = error**. Every caller reads it.

| Caller | File | What it does with the status |
|---|---|---|
| `repl_loop` | `main.s` | Non-zero → `repl_error`: print `? <token>`, next prompt |
| `forth_evaluate` | `core.s` | Non-zero → prints the error, restores the source context, throws -260 |
| `walk_lines`, for `forth_included` and `(evaluate-lines)` | `core.s` | Enters at `interpret_more`. Non-zero → stops and returns it. `forth_included` then reports `file:line: ? token` at `.Lincl_error` and returns 1; `(evaluate-lines)` does as `forth_evaluate` |

`forth_evaluate` and `forth_included` both nest: either can be reached from
inside a line the other is already interpreting. That nesting is what the whole
problem is about.


## Two mechanisms reach the error exit

**A — ordinary return.** Errors raised in `forth_interpret_line`'s own token
loop fall through to `.Lil_err_return`, which sets the status to 1 and runs the
epilogue normally.

**B — longjmp.** Errors raised *inside a called word*, at arbitrary call depth,
jump to `.Lcf_longjmp`. It resets the stack pointer to `il_rsp` and then runs
the same epilogue. This is why the nesting level cannot be tracked with a
counter: the longjmp path unwinds without any intervening frame running its own
epilogue, so a counter would never be decremented. The depth is *derived* from
the saved `il_rsp` chain instead.

Before unwinding, `.Lcf_longjmp` unlinks any exception frame **inside** the
region it abandons (return-stack address below `il_rsp`). A `CATCH` established
*outside* this nest stays armed and is reached cooperatively by the error
return. Getting this backwards would either leave dangling handler frames or
disarm a `CATCH` that should still fire.

Both mechanisms converge on one epilogue. It leaves the return stack as it was at
*entry*, and not at `rp0`: at any nesting depth there is a caller in between, with its
return addresses and its frame of locals, that goes on.


## The abort decision

`.Lil_err_maybe_abort` is the shared decision point — every error exit that may
have an open definition behind it routes through it. It is three-way:

| STATE | `F_HIDDEN` on LATEST | Nesting | Result |
|---|---|---|---|
| non-zero | — | **not consulted** | Abort: roll back to the global anchor |
| 0 | clear | — | Return 1, no rollback |
| 0 | set | outermost only | Abort |
| 0 | set | nested | Return 1, no rollback |

The middle rows are the `STATE`-is-not-definition-open lesson: `[` interprets
*inside* an open definition, so `STATE` alone answers "am I compiling", never
"is a definition open". The pair is `STATE` **or** `F_HIDDEN` at LATEST+8.

On the first row, the compiling arm, the abort is not gated by nesting at all,
so an error inside a nested evaluation rolls back to the *global* anchor and
takes the enclosing definition with it. **Gating it is not a fix** — skipping
the abort there would leave a hidden header with `STATE` still set, wedging the
session.

"Outermost" is read as *previous `il_rsp` == 0*. That is the last thing the entry
pushes, so it is at `+0` of the stack pointer that `il_rsp` holds, on both architectures. Beside
it is the flag that says whether something may wait at the end of the line.


## The sites

**Into `.Lcf_abort`** (roll back, then longjmp) — nine, and both architectures
carry the same nine in the same order:

| Label | Raised by |
|---|---|
| `rs_refuse` | what the definition has on the return stack does not fit its locals, its loops or its branches ([Compiler.md](Compiler.md#what-is-on-the-return-stack)) |
| `.Lbh_open_raise` | `:` while a definition is already open |
| `.Lsemi_refuse` | `;` with unbalanced control flow, or of a definition with over 1 MB of code |
| `.Lto_is_local` | `is <local>` — refused; it wrote the shadowed global |
| `.Lto_not_found` | `to` / `is` naming an unknown word |
| `forth_does` | `does>` in a definition with locals — refused |
| `.Lpostpone_not_found` | `postpone` naming an unknown word |
| `.Lsq_no_close` | `s"` with no closing quote |
| `.Lleave_full` | `leave` with 32 already waiting for their loops to end |

**Into `.Lcf_mismatch` → `.Lcf_abort`** — four ways in, and only the first
goes through `cf_check_tag`:

- **`cf_check_tag`**, called by `then`, `else`, `until`, `again`, `while`,
  `repeat` (twice), `endof`, and `close_loop`, which `loop` and `+loop` share
  (three times). One decision, eleven call sites.
- **`forth_endcase`** does *not* use it. It walks the compile-time stack
  itself, bounded by `colon_dsp`, and jumps to `.Lcf_mismatch` from
  `.Lendcase_bad` — popping its own frame first, since it is jumping out of a
  call rather than returning from one.
- **`forth_repeat`** jumps there directly when the branch it would resolve comes
  from before the loop's start, and so is not this loop's WHILE.
- **`forth_leave`** jumps to `.Lcf_mismatch` directly when it is not inside a
  `DO` loop.

Worth stating because "the closers all funnel through `cf_check_tag`" is the
obvious summary and it is wrong: three of the sites bypass it, and a change made
to `cf_check_tag` alone would miss them.

**Into `.Lil_err_maybe_abort`** from `forth_interpret_line`'s own loop:

- `.Lil_not_found` — the token is neither a word nor a number
- `.Lil_compile_only` — a compile-only word used while interpreting

**Gated separately**: `.Ltick_not_found` (`'` failing to find a name) runs its
own copy of the outermost test before choosing `.Lcf_abort` or `.Lcf_longjmp`.
It was assumed exempt — "it cannot be inside brackets" — and that comment was
simply wrong; `: foo [ ' nosuchword` reaches it with `STATE` 0 and a definition
open. A stale comment asserting an exemption is why the second regression in
the `STATE` sweep was missed.

**Straight into `.Lcf_longjmp`**: `.Lrb_no_def`, for `]` with no definition
open. There is nothing to roll back, so the dictionary and the data stack stay
as they are.


## Resets that bypass `interpret_line` entirely

These do not return a status to anyone. They rewrite the machine state and
resume at `repl_loop`, abandoning every nesting level at once — but they do
*not* all reset the same things:

| Route | Trigger | Data stack |
|---|---|---|
| `forth_quit` | `QUIT` | **preserved** |
| `.Lthrow_uncaught` → `.Lthrow_reset` | `THROW`/`ABORT` with no handler | emptied |
| `code_full`, `dict_full`, `data_full`, `string_full` (`main.s`) | A region exhausted | emptied |
| `sigsegv_handler` (`platform_linux.s`) | A guard page of the data stack, a full return stack, or a bad address, in Forth code | emptied |

`QUIT` is the exception and reads like it is not: it sits beside the others in
the source and resets the return stack the same way, but neither arch's
`forth_quit` writes DSP. That is Forth 2012 — `QUIT` empties the return stack,
`ABORT` is what empties the data stack.

The signal handler is the awkward one: it recovers by **rewriting the ucontext**
(RIP/RSP/DSP) rather than by executing a reset, so grepping for the usual reset
idiom does not find it. All of its
faults take the one route, `.Lsig_recover`, and differ in the message only.

It has two ways out that are not that route. A fault in C code, or one while the
prompt is on its way back from another (`fault_busy`), gets the default action and
ends the process. A fault in a worker goes to `forth_thread_done` in the thread
trampoline, which ends that thread and touches nothing of the dictionary or the
interpreter ([Threading.md](Threading.md)).

None of these go by the error exit — they already abort everything. They
matter here because they are the four places that must stay correct if the
recovery anchor or the loader flag changes meaning.


## How an error leaves a nested line

`forth_evaluate` prints the error (`print_line_error`) while the inner wording
is still in place, restores the source and the wording of the outer token, and
throws -260 (`THROW_INTERP`), which is not reported a second time.
`(evaluate-lines)` does the same. The order matters: a throw skips the rest of
the routine, and `CATCH`'s frame does not hold the error wording.

`forth_included` prints `file:line:` and the error and returns 1. It does not
throw, because its callers have work to do after it. The word `included` in
`core.fs` first takes the file off the list of files being loaded, does not
record it as loaded, and then throws -260. `main.s` reads the status itself for
the file on the command line.

In the line typed at the prompt an error is no throw, and the data stack is left
alone.

A word that throws where it returned before skips whatever its callers do after the
call. So a change here needs each caller looked at: if anything comes after the
call, it needs a `catch`, or the throw has to come later.

`tests/test_integration.sh` checks that an error inside a nested `evaluate` is
reported, ends the outer line and gives up the outer definition.
