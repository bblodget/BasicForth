# BasicForth — Outer Interpreter (x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Register convention (pure memory stack):
#   R15 = DSP (data stack pointer, points to top item; equals sp0 when empty)
#   R13 = code pointer (where the next code goes)
#   R12 = LATEST (most recent dictionary entry)
#   RSP = Return stack
#
# R14 is not reserved — freed when TOS-in-register was dropped, and since
# taken back into ordinary scratch use. Save it if you borrow it.

.include "version.inc"

.global _start

# Tunable sizes, shared with core.s and the ARM64 build. CELL comes from
# here rather than being redefined per file -- three copies of the one value
# this file exists to keep single is exactly the drift it prevents.
.include "../../config.inc"
.equ INPUT_BUF_SIZE, 256
.equ STARTUP_DIR_MAX, 1024          # buffer for the absolute startup directory
# Install-tree derivation. PREFIX_MAX is the binding one: the platform layer
# copies every path through a 255-byte scratch, so a prefix near that would
# fail later, in a place with no way to say why. Refuse it here instead. The
# derived buffers then cannot overflow -- the longest template holds three
# prefixes and ~110 fixed bytes.
.equ EXE_BUF_MAX,     1024          # /proc/self/exe answer
.equ PREFIX_MAX,       160          # install prefix we are willing to use
.equ PROBE_BUF_MAX,    256          # "<prefix>/share/basicforth/forth/core.fs"
.equ DERIVED_BUF_MAX,  768          # built BASICFORTH_PATH / BASICFORTH_DOCS
.equ F_HIDDEN, 0x40                 # header flags2 bit; must match core.s

_start:
    # Save argc and argv[1] before stack is used for anything else
    # Linux _start stack: [RSP]=argc, [RSP+8]=argv[0], [RSP+16]=argv[1]
    # envp starts at [RSP + (argc+2)*8]
    mov (%rsp), %rax
    mov %rax, start_argc(%rip)
    mov %rax, arg_count(%rip)       # mutable count behind the ARGC variable
    lea 8(%rsp), %rdx               # &argv[0]
    mov %rdx, arg_base(%rip)        # mutable base behind the ARGV variable
    cmp $2, %rax
    jl .Lno_argv1
    mov 16(%rsp), %rax
    mov %rax, start_argv1(%rip)
.Lno_argv1:

    # Save &envp[0] for platform_system (execve's third arg). envp[0] sits at
    # [rsp + 16 + argc*8] = [rsp + 8 + (argc+1)*8], just past argv's NULL.
    mov start_argc(%rip), %rcx
    lea 16(%rsp,%rcx,8), %rax
    mov %rax, start_envp(%rip)

    # -v / --version: print the version string to stdout and exit 0, before any
    # startup work. An explicit request, so it is NOT gated on isatty (unlike the
    # banner) — `basicforth --version | cat` still prints.
    cmpq $2, start_argc(%rip)
    jl .Lno_version_flag
    mov start_argv1(%rip), %rdi
    lea opt_v(%rip), %rsi
    call cstr_eq
    test %rax, %rax
    jnz .Lprint_version
    mov start_argv1(%rip), %rdi
    lea opt_version(%rip), %rsi
    call cstr_eq
    test %rax, %rax
    jz .Lno_version_flag
.Lprint_version:
    lea version_str(%rip), %rsi
    mov $version_len, %rdx
    call platform_write             # stdout
    xor %edi, %edi                  # exit status 0
    jmp platform_exit
.Lno_version_flag:

    # The environment BasicForth reads for itself. platform_getenv walks
    # start_envp (saved just above) and returns a pointer INTO the environment
    # block plus its length — the strings live as long as the process, so
    # nothing here is copied or owned. Each name matches only up to a following
    # '=', so BASICFORTH_PATH cannot be answered by BASICFORTH_PATHOLOGICAL.
    # Unset gives 0/0, which is what these already hold.
    lea env_name(%rip), %rdi
    mov $env_name_len, %esi
    call platform_getenv
    mov %rax, basicforth_path(%rip)
    mov %rdx, basicforth_path_len(%rip)

    # BASICFORTH_SESSION — override the isatty gate for the interactive
    # session: '0' forces off, any other value forces on, unset keeps the
    # default. A value that is EMPTY counts as "any other value", since its
    # first byte is the terminating NUL — which is what the hand-written walk
    # did, and what the tests pin.
    movq $0, session_env(%rip)      # 0 = unset (use default isatty gate)
    lea sess_name(%rip), %rdi
    mov $sess_name_len, %esi
    call platform_getenv
    test %rax, %rax
    jz .Lsenv_done
    movq $1, session_env(%rip)      # set → force on...
    cmpb $'0', (%rax)
    jne .Lsenv_done
    movq $2, session_env(%rip)      # ...unless it starts with '0'
.Lsenv_done:

    # BASICFORTH_EDITOR — the same gate for the line editor.
    movq $0, editor_env(%rip)       # 0 = unset (use default isatty gate)
    lea edit_name(%rip), %rdi
    mov $edit_name_len, %esi
    call platform_getenv
    test %rax, %rax
    jz .Leenv_done
    movq $1, editor_env(%rip)
    cmpb $'0', (%rax)
    jne .Leenv_done
    movq $2, editor_env(%rip)
.Leenv_done:

    # BASICFORTH_OPTIMIZE — '0' compiles every word as a plain call. Read before
    # core.fs loads, so core.fs is compiled the same way.
    lea opt_name(%rip), %rdi
    mov $opt_name_len, %esi
    call platform_getenv
    test %rax, %rax
    jz .Loenv_done
    cmpb $'0', (%rax)
    jne .Loenv_done
    movq $0, optimize(%rip)         # core.s starts it on
.Loenv_done:

    # BASICFORTH_DOCS — colon-separated docs directories for help / tutorials
    # / apropos.
    lea docs_name(%rip), %rdi
    mov $docs_name_len, %esi
    call platform_getenv
    mov %rax, basicforth_docs(%rip)
    mov %rdx, basicforth_docs_len(%rip)

    # HOME — used by `cd ~`.
    lea home_name(%rip), %rdi
    mov $home_name_len, %esi
    call platform_getenv
    mov %rax, home_ptr(%rip)
    mov %rdx, home_len(%rip)

    # Fall back to the install tree for anything the environment did not set.
    # Must run after all the getenv calls above and before core.fs is loaded.
    call derive_install_paths

    # Capture the absolute startup directory, so `cd` with no argument can return
    # here and session.fs stays pinned to it no matter where a later `cd` goes.
    # Done before core.fs loads, while the CWD is still the launch directory.
    lea startup_dir(%rip), %rdi
    mov $STARTUP_DIR_MAX, %rsi
    call platform_getcwd            # RAX = bytes incl NUL, or -errno
    test %rax, %rax
    jle .Lno_startup_dir            # getcwd failed -> leave length 0
    dec %rax                        # drop the trailing NUL
    mov %rax, startup_dir_len(%rip)
.Lno_startup_dir:

    # Initialize engine registers
    lea data_stack_top(%rip), %r15  # DSP = sp0 (empty stack)
    mov %r15, %fs:sp0@tpoff             # save initial DSP for .S / guards
    movq $1, %fs:is_repl@tpoff      # this is the REPL thread; workers get 0
    lea locals_stack_top(%rip), %rax    # LP = lp0 (no frames)
    mov %rax, %fs:lp@tpoff
    mov %rax, %fs:lp0@tpoff
    call regions_init
    mov code_base(%rip), %r13       # where the next code goes
    lea dict_throw(%rip), %r12      # LATEST (head of the built-in dictionary chain)

    # Initialize saved state for error recovery
    call dict_anchor_save

    call platform_init_guard_pages
    # Raw terminal mode is entered lazily on the first interactive input
    # (KEY / KEY? / ACCEPT), so a script that only writes never touches the tty.

    # Initialize rp0 before any startup load, so a fault/ABORT during core.fs
    # or the script recovers onto a valid return stack (repl_loop re-saves it).
    mov %rsp, rp0(%rip)

    # Try to load core.fs (silent skip if not found)
    movq $0, incl_opened(%rip)      # forth_included sets this to 1 iff it opens a file
    lea core_fs_name(%rip), %rax
    sub $CELL, %r15
    mov %rax, (%r15)                # push c-addr
    sub $CELL, %r15
    movq $core_fs_len, (%r15)       # push length
    movq $1, boot_load(%rip)        # core.fs redefines assembly words on purpose
    call forth_included
    movq $0, boot_load(%rip)

    # Warn (to stderr) if core.fs was not found. forth_included returns 0 for a
    # not-found file (silent skip), so the return value can't tell us — but it
    # sets incl_opened only when it actually opens a file. If it's still 0, core.fs
    # was reachable nowhere (CWD or BASICFORTH_PATH), so the user has only the
    # assembly primitives (no CR, IF, ., etc.) — surface it instead of failing
    # mysteriously. (An empty/comment-only core.fs still opens, so it won't warn.)
    cmpq $0, incl_opened(%rip)
    jne .Lcore_loaded
    mov $2, %rdi                    # fd 2 = stderr
    lea warn_no_core(%rip), %rsi
    mov $warn_no_core_len, %rdx
    call platform_write_fd
.Lcore_loaded:

    # With a terminal on stdin, Ctrl-C interrupts the running program rather
    # than ending BasicForth. Installed before the command-line file loads.
    xor %edi, %edi
    call platform_isatty
    test %rax, %rax
    jz .Lno_break
    call platform_break_init
.Lno_break:

    # If argv[1] was given, load it as a Forth source file
    cmpq $2, start_argc(%rip)
    jl .Lno_cmdline_file
    # Shift the script (argv[1]) out of the arg vector FIRST, so that while the
    # script runs its own first argument is arg[1] / the first NEXT-ARG (like
    # gforth). Loading uses start_argv1, which is independent of the vector.
    call forth_shift_args
    # Find string length (null-terminated argv)
    mov start_argv1(%rip), %rdi
    mov %rdi, %rsi                  # RSI = start of string
    xor %ecx, %ecx
.Largv_len:
    cmpb $0, (%rdi,%rcx)
    je .Largv_len_done
    inc %ecx
    jmp .Largv_len
.Largv_len_done:
    # Push ( c-addr u ) and call INCLUDED
    sub $CELL, %r15
    mov %rsi, (%r15)                # push c-addr
    sub $CELL, %r15
    movslq %ecx, %rax
    mov %rax, (%r15)                # push length
    # Mark that we are running the user script: any error (a line error
    # returned here, or a fault/ABORT that recovers into repl_loop) must exit
    # non-zero instead of dropping into the REPL, like a failing Unix utility.
    movq $1, script_running(%rip)
    call forth_included
    test %rax, %rax
    jz .Lcmdline_done               # loaded cleanly
    # Load error. Drop to the REPL only when we'll be interactive (same rule as
    # the session below: BASICFORTH_SESSION=1, or unset and stdin is a terminal),
    # so a broken module can be fixed in place. A script/pipe exits non-zero, like
    # a failing Unix utility.
    cmpq $2, session_env(%rip)
    je .Lscript_error               # BASICFORTH_SESSION=0 → exit
    cmpq $1, session_env(%rip)
    je .Lcmdline_done               # BASICFORTH_SESSION=1 → drop to the REPL
    xor %edi, %edi
    call platform_isatty
    test %rax, %rax
    jz .Lscript_error               # not a terminal → exit
.Lcmdline_done:
    movq $0, script_running(%rip)   # done loading (clean, or interactive recovery)
.Lno_cmdline_file:

    # Print the startup banner now, only when actually entering the interactive
    # REPL — a script that ends in bye/bye-code exits before reaching here — and
    # only when stdout is a terminal, so piped/redirected output stays clean.
    # This block sits before the repl_loop label, so it runs exactly once.
    mov $1, %rdi                    # STDOUT
    call platform_isatty
    test %rax, %rax
    jz .Lno_banner
    lea version_str(%rip), %rsi
    mov $version_len, %rdx
    call platform_write
    lea banner_str(%rip), %rsi
    mov $banner_len, %rdx
    call platform_write
.Lno_banner:

    # Resolve once whether the line editor engages. BASICFORTH_EDITOR overrides
    # the default: =0 forces off, any other value forces on; unset → the editor
    # engages only when stdin is an interactive terminal (so piped/redirected
    # stdin uses forth_accept and script loading / integration tests are
    # unchanged). Decided before the session starts: that runs the file's
    # ON-START, and a Ctrl-C there comes straight to repl_loop.
    cmpq $2, editor_env(%rip)
    je .Linput_off
    cmpq $1, editor_env(%rip)
    je .Linput_on
    xor %edi, %edi                  # STDIN
    call platform_isatty
    mov %rax, input_interactive(%rip)
    jmp .Linput_done
.Linput_on:
    movq $1, input_interactive(%rip)
    jmp .Linput_done
.Linput_off:
    movq $0, input_interactive(%rip)
.Linput_done:

    # ---- Interactive session: capture, seeded from the startup file if any ----
    # On when BASICFORTH_SESSION forces it on, or stdin is a terminal. A file
    # argument no longer disables it: we drop to the REPL with capture on and the
    # log seeded from that file (named-file model — there is no magic session.fs).
    movq $0, session_active(%rip)
    cmpq $2, session_env(%rip)
    je .Lsession_decided            # BASICFORTH_SESSION=0 → forced off
    cmpq $1, session_env(%rip)
    je .Lsession_on                 # BASICFORTH_SESSION=1 → forced on
    xor %edi, %edi                  # else default: is stdin a terminal?
    call platform_isatty
    test %rax, %rax
    jz .Lsession_decided
.Lsession_on:
    movq $1, session_active(%rip)
    # Call session-init ( c-addr u -- ) with the startup file path, or ( 0 0 ) if
    # no file argument was given. The hook records the -session restore point,
    # sets the current file, and seeds the log from it.
    cmpq $2, start_argc(%rip)
    jl .Lsess_nofile
    mov start_argv1(%rip), %rsi     # RSI = path
    xor %ecx, %ecx                  # ECX = strlen
.Lsess_arglen:
    cmpb $0, (%rsi,%rcx)
    je .Lsess_arglen_done
    inc %ecx
    jmp .Lsess_arglen
.Lsess_arglen_done:
    sub $CELL, %r15
    mov %rsi, (%r15)                # push c-addr
    sub $CELL, %r15
    movslq %ecx, %rax
    mov %rax, (%r15)                # push length
    jmp .Lsess_init
.Lsess_nofile:
    sub $CELL, %r15
    movq $0, (%r15)                 # push 0  (no file)
    sub $CELL, %r15
    movq $0, (%r15)                 # push 0
.Lsess_init:
    mov session_hooks+0(%rip), %rax # [0] = session-init ( c-addr u -- )
    test %rax, %rax
    jnz .Lsess_call
    add $(2*CELL), %r15             # no hook registered → drop the 2 args
    jmp .Lsession_decided
.Lsess_call:
    call *%rax
.Lsession_decided:


.global repl_loop
repl_loop:
    movq $1, at_prompt(%rip)            # no program running: see sigint_handler
    movq $0, break_hold(%rip)
    call platform_unbuffered            # BUFFERED lasts until the prompt
    movq $0, cur_source_id(%rip)        # no file either: a load that faulted
                                        #   never put this back
    movq $0, walk_base(%rip)            # nor this, which REFILL reads from
    # If a startup script faulted, ABORTed, or (since EVALUATE and INCLUDED
    # propagate) threw out of a nested load, recovery lands here with
    # script_running still set — the clean-completion path clears it first.
    #
    # Apply the SAME policy the command-line loader applies to a load error it
    # gets as a return value, rather than exiting unconditionally. The two used
    # to disagree, and nothing reached the disagreement until errors began
    # propagating: a broken module dropped you to a fixable REPL or exited
    # depending on which of the two routes its failure happened to take.
    cmpq $0, script_running(%rip)
    je .Lrepl_not_script
    cmpq $2, session_env(%rip)
    je .Lscript_error                   # BASICFORTH_SESSION=0 → exit
    cmpq $1, session_env(%rip)
    je .Lrepl_script_recover            # BASICFORTH_SESSION=1 → REPL
    xor %edi, %edi
    call platform_isatty
    test %rax, %rax
    jz .Lscript_error                   # not a terminal → exit
.Lrepl_script_recover:
    movq $0, script_running(%rip)       # recovered; this is now a normal session
.Lrepl_not_script:

    # Save return stack pointer for error recovery
    mov %rsp, rp0(%rip)
    movq $0, %fs:handler@tpoff          # any CATCH frames died with the last line

    # Note where the dictionary is, for guard page recovery
    call dict_anchor_save

    # Session capture: discard any pending partial definition left over from a
    # prior line error or fault (the hook drops it only when STATE = interpret).
    cmpq $0, session_active(%rip)
    je .Lno_reset
    mov session_hooks+16(%rip), %rax   # [2] = capture-reset
    test %rax, %rax
    jz .Lno_reset
    sub $CELL, %r15
    mov %r12, (%r15)                   # push LATEST ( latest -- )
    call *%rax
.Lno_reset:

    # Print prompt — a continuation prompt ("... ") while a definition is open
    # (STATE compiling), otherwise the normal "> ". The line editor's scroll
    # margin tracks STATE the same way (so the two stay aligned).
    cmpq $0, state(%rip)
    je .Lprompt_normal
    lea cont_prompt_msg(%rip), %rsi
    mov $cont_prompt_len, %rdx
    jmp .Lprompt_show
.Lprompt_normal:
    lea prompt_msg(%rip), %rsi
    mov $prompt_len, %rdx
.Lprompt_show:
    call platform_write

    movq $0, break_pending(%rip)        # a press the program outran: it has
    movq $0, break_force(%rip)          #   ended, so there is nothing to stop
    movq $0, break_key(%rip)
    movq $0, break_last(%rip)

    # Read a line ( c-addr max -- count ). When stdin is interactive and the
    # line-editor hook (slot 3) is registered, use it; otherwise fall back to the
    # plain asm forth_accept (piped input, and the window before core.fs runs).
    lea input_buf(%rip), %rax
    sub $CELL, %r15
    mov %rax, (%r15)                # push c-addr
    sub $CELL, %r15
    movq $INPUT_BUF_SIZE, (%r15)    # push max
    cmpq $0, input_interactive(%rip)
    je .Lrepl_accept
    mov session_hooks+24(%rip), %rax   # [3] = line-editor (edit-line)
    test %rax, %rax
    jz .Lrepl_accept
    call *%rax                      # ( c-addr max -- count )
    jmp .Lrepl_have_line
.Lrepl_accept:
    call forth_accept               # ( c-addr max -- count )
.Lrepl_have_line:
    cmpq $0, prompt_broken(%rip)
    jne repl_broken
    # Enter printed no newline; one is owed. The next write to stdout pays it
    # (platform_linux.s), so output and errors still start on a fresh line
    # while a silent line keeps its ` ok` up here on the command line.
    # forth_accept sets this itself for direct ACCEPT callers; setting it here
    # covers the line-editor path too, and setting it twice is harmless.
    movq $1, pending_nl(%rip)

    # Empty line → re-prompt (count == 0)
    mov (%r15), %rax
    test %rax, %rax
    jz repl_empty

    # Set up source variables for PARSE-WORD
    mov (%r15), %rax                # count
    mov %rax, source_len(%rip)
    mov %rax, cap_line_len(%rip)    # remember raw line length for session capture
    lea input_buf(%rip), %rax
    mov %rax, source_addr(%rip)
    mov %rax, cap_line_addr(%rip)
    movq $0, to_in(%rip)
    incq input_lines(%rip)

    # Drop count
    add $CELL, %r15

    # Interpret the line
    movq $0, at_prompt(%rip)            # a program may run: Ctrl-C stops it
    call forth_interpret_line
    movq $1, at_prompt(%rip)
    test %rax, %rax
    jnz repl_error

    # Session capture: hand the raw line to (capture-line) ( c-addr u -- ).
    cmpq $0, session_active(%rip)
    je .Lno_cap_line
    mov session_hooks+8(%rip), %rax    # [1] = capture-line
    test %rax, %rax
    jz .Lno_cap_line
    mov cap_line_addr(%rip), %rdx
    sub $CELL, %r15
    mov %rdx, (%r15)                    # push c-addr = the line, or REFILL's last
    mov cap_line_len(%rip), %rdx
    sub $CELL, %r15
    mov %rdx, (%r15)                    # push u = line length
    sub $CELL, %r15
    mov %r12, (%r15)                    # push LATEST
    call *%rax                          # (capture-line) ( c-addr u latest -- )
.Lno_cap_line:

    # Success — print " ok\n", unless a definition is still open. The "... "
    # continuation prompt already says "still compiling", so an ok after every
    # line is noise: a four-line definition printed four of them, doubling its
    # height on screen. STATE alone can't decide — `[` interprets inside an
    # open definition — so also check LATEST's hidden bit, which `:` sets and
    # `;` clears (the same pair the Ctrl-D guard uses).
    cmpq $0, state(%rip)
    jne repl_loop                       # compiling → say nothing
    testb $F_HIDDEN, 8(%r12)            # definition open but interpreting?
    jnz repl_loop
    # ` ok` is the ONE message that appends rather than flushing: drop the owed
    # newline so a silent line reads `> : foo 1 ;  ok` on one line. Its own
    # trailing \n ends the line. Anything the line printed already paid.
    movq $0, pending_nl(%rip)
    lea ok_msg(%rip), %rsi
    mov $ok_len, %rdx
    call platform_write
    jmp repl_loop

repl_error:
    # Print the error's own wording + token + newline. The wording is chosen by
    # the site that raised it (see err_pfx_addr in core.s) so every line error
    # reads the same shape: "? nosuchword", "compile only: dup". EVALUATE prints
    # the identical shape before it throws, so the sequence lives once, in
    # core.s, rather than in two places that have to agree.
    call print_line_error
    jmp repl_loop

repl_empty:
    add $CELL, %r15                 # drop 0 count
    jmp repl_loop

# Ctrl-C at the prompt: give up the line, and with it a definition that is
# still open, since the line was part of it. Otherwise the stack is untouched.
repl_broken:
    add $CELL, %r15                 # drop the count
    movq $0, prompt_broken(%rip)
    movq $0, pending_nl(%rip)
    lea break_msg(%rip), %rsi
    mov $break_len, %rdx
    call platform_write
    testb $F_HIDDEN, 8(%r12)
    jz repl_loop
    call drop_partial_header
    mov colon_dsp(%rip), %r15       # and what it had on the stack
    movq $0, state(%rip)
    movq $0, locals_count(%rip)
    movq $0, do_depth(%rip)
    movq $0, leave_count(%rip)
    jmp repl_loop

# ---------- repl_refill ----------
# REFILL at the prompt or on a pipe: read another line, under the prompt that
# says there is more to come, and make it the current one. Returns RAX = -1, or
# 0 at the end of the input with the source as it was.
#
# The line goes into whichever of two buffers the current line is not in, so
# that a read that comes to nothing leaves the current line alone. The line
# typed at the prompt keeps its own buffer throughout.
.global repl_refill
repl_refill:
    push %rbx
    lea cont_prompt_msg(%rip), %rsi
    mov $cont_prompt_len, %rdx
    call platform_write
    incq term_reads(%rip)
    lea refill_bufs(%rip), %rbx     # RBX = the buffer to read into
    cmp %rbx, source_addr(%rip)
    jne 1f
    add $INPUT_BUF_SIZE, %rbx
1:  sub $2*CELL, %r15
    mov %rbx, CELL(%r15)            # ( c-addr max )
    movq $INPUT_BUF_SIZE, (%r15)
    cmpq $0, input_interactive(%rip)
    je 2f
    mov session_hooks+32(%rip), %rax   # [4] = refill-line
    test %rax, %rax
    jz 2f
    push %rbx                       # Forth code may use it
    call *%rax                      # ( c-addr max -- count | -1 )
    pop %rbx
    mov (%r15), %rax
    add $CELL, %r15
    jmp 3f
2:  call accept_line                # RAX = count, RDX = the input ended
    test %rdx, %rdx
    jz 3f
    test %rax, %rax                 # text with no newline after it is a line
    jnz 3f
    mov $-1, %rax
3:  movq $1, pending_nl(%rip)       # Enter printed no newline: one is owed
    cmpq $0, prompt_broken(%rip)    # Ctrl-C while the REPL's own work ran this
    jne 5f                          #   (:e's reload running ON-START)
    test %rax, %rax
    js 4f
    # The line being replaced goes to the capture log now; the REPL hands over
    # only the last line of the group.
    push %rax                       # the new line's length
    cmpq $0, session_active(%rip)
    je 6f
    mov session_hooks+40(%rip), %rax   # [5] = capture-refill
    test %rax, %rax
    jz 6f
    mov cap_line_addr(%rip), %rdx
    test %rdx, %rdx                 # no line typed yet: ON-START at startup
    jz 6f
    sub $2*CELL, %r15
    mov %rdx, CELL(%r15)
    mov cap_line_len(%rip), %rdx
    mov %rdx, (%r15)
    push %rbx
    call *%rax                      # ( c-addr u -- )
    pop %rbx
6:  pop %rax
    mov %rbx, source_addr(%rip)
    mov %rax, source_len(%rip)
    movq $0, to_in(%rip)
    incq input_lines(%rip)
    mov %rbx, cap_line_addr(%rip)
    mov %rax, cap_line_len(%rip)
    mov $-1, %rax
    pop %rbx
    ret
4:  xor %eax, %eax
    pop %rbx
    ret
5:  movq $0, prompt_broken(%rip)
    jmp break_entry

repl_bye:
    add $CELL, %r15                 # drop 0 count
    jmp forth_bye

# A startup script aborted — either INCLUDED returned an error for a bad line,
# or a fault/ABORT/QUIT recovered into repl_loop with script_running still set.
# Exit non-zero (silently; the diagnostic was already printed) so the script
# fails like a Unix utility instead of dropping into the REPL.
.Lscript_error:
    movq $0, script_running(%rip)
    mov $1, %rdi
    jmp platform_exit

# cstr_eq ( RDI=a RSI=b -- RAX=1 if equal else 0 ) — compare null-terminated
# strings byte for byte. Used to recognize the -v / --version option.
# ---------- Install-tree fallback ----------
# An installed binary has no setup.sh behind it, so BASICFORTH_PATH and
# BASICFORTH_DOCS arrive unset and `include`, `help` and `tutorial` would all
# come up empty. Derive them from where the binary actually is:
#
#     <prefix>/bin/basicforth  ->  <prefix>/share/basicforth/{forth,docs,...}
#
# DERIVED, not compiled in. The tree stays relocatable, and the binary the
# suites test is byte-for-byte the one that ships -- a baked-in prefix would
# make the tested build and the installed build different objects.
#
# The environment always wins. A repo checkout (setup.sh, or the suites, which
# set the variables themselves) never reaches the probe below, so this whole
# path costs a running-from-the-repo session two loads and a branch.
#
# expand_prefix ( RDI=tmpl RSI=tmpl_len RDX=dest RCX=cap -- RAX=len, 0 = would not fit )
# Copy tmpl to dest, expanding each '%' to the install prefix. One loop rather
# than open-coded concatenation, because the three templates below differ only
# in how many times the prefix appears.
expand_prefix:
    push %rbx
    push %r12
    push %r13
    xor %r8, %r8                    # out index
    xor %r9, %r9                    # in index
.Lxp_loop:
    cmp %rsi, %r9
    jae .Lxp_done
    movzbl (%rdi,%r9,1), %eax
    inc %r9
    cmp $'%', %al
    je .Lxp_prefix
    cmp %r8, %rcx                   # room for one more byte?
    jbe .Lxp_overflow
    mov %al, (%rdx,%r8,1)
    inc %r8
    jmp .Lxp_loop
.Lxp_prefix:
    lea exe_buf(%rip), %r12
    mov install_prefix_len(%rip), %r13
    xor %rbx, %rbx
.Lxp_pfx_loop:
    cmp %r13, %rbx
    jae .Lxp_loop
    cmp %r8, %rcx
    jbe .Lxp_overflow
    movzbl (%r12,%rbx,1), %eax
    mov %al, (%rdx,%r8,1)
    inc %r8
    inc %rbx
    jmp .Lxp_pfx_loop
.Lxp_overflow:
    xor %rax, %rax                  # 0 = did not fit; caller leaves things unset
    jmp .Lxp_ret
.Lxp_done:
    mov %r8, %rax
.Lxp_ret:
    pop %r13
    pop %r12
    pop %rbx
    ret

derive_install_paths:
    push %rbx
    # Nothing to do when the environment supplied both.
    cmpq $0, basicforth_path_len(%rip)
    je .Ldip_needed
    cmpq $0, basicforth_docs_len(%rip)
    jne .Ldip_ret
.Ldip_needed:
    lea exe_buf(%rip), %rdi
    mov $EXE_BUF_MAX, %rsi
    call platform_self_exe          # RAX = length, or -errno
    test %rax, %rax
    jle .Ldip_ret
    cmp $EXE_BUF_MAX, %rax
    jae .Ldip_ret                   # filled the buffer: possibly truncated, so
    mov %rax, %rbx                  #   do not trust it
    # Strip two path components: ".../bin/basicforth" -> ".../bin" -> "..."
    # The base is hoisted: RIP-relative addressing cannot also carry an index.
    lea exe_buf(%rip), %r8
    mov $2, %ecx
.Ldip_strip:
    test %rbx, %rbx
    jz .Ldip_ret
.Ldip_scan:
    dec %rbx
    jz .Ldip_ret                    # hit the leading '/': no prefix above it
    cmpb $'/', (%r8,%rbx,1)
    jne .Ldip_scan
    dec %ecx
    jnz .Ldip_strip
    # A prefix long enough to overflow the include path's own 255-byte scratch
    # would fail later in a place that could not explain itself. Refuse here.
    cmp $PREFIX_MAX, %rbx
    ja .Ldip_ret
    mov %rbx, install_prefix_len(%rip)

    # Is this actually an install tree? Probe for the one file that decides it.
    # Without this check a repo build would publish two directories that do not
    # exist, and `help` would report a docs path rather than saying it has none.
    lea tmpl_probe(%rip), %rdi
    mov $tmpl_probe_len, %rsi
    lea probe_buf(%rip), %rdx
    mov $PROBE_BUF_MAX, %rcx
    call expand_prefix
    test %rax, %rax
    jz .Ldip_ret
    lea probe_buf(%rip), %rsi
    mov %rax, %rdx
    call platform_open_file         # RAX = fd, or negative
    test %rax, %rax
    js .Ldip_ret                    # not installed here; leave everything unset
    mov %rax, %rdi
    call platform_close_file

    cmpq $0, basicforth_path_len(%rip)
    jne .Ldip_docs
    lea tmpl_path(%rip), %rdi
    mov $tmpl_path_len, %rsi
    lea derived_path(%rip), %rdx
    mov $DERIVED_BUF_MAX, %rcx
    call expand_prefix
    test %rax, %rax
    jz .Ldip_docs
    mov %rax, basicforth_path_len(%rip)
    lea derived_path(%rip), %rax
    mov %rax, basicforth_path(%rip)
.Ldip_docs:
    cmpq $0, basicforth_docs_len(%rip)
    jne .Ldip_ret
    lea tmpl_docs(%rip), %rdi
    mov $tmpl_docs_len, %rsi
    lea derived_docs(%rip), %rdx
    mov $DERIVED_BUF_MAX, %rcx
    call expand_prefix
    test %rax, %rax
    jz .Ldip_ret
    mov %rax, basicforth_docs_len(%rip)
    lea derived_docs(%rip), %rax
    mov %rax, basicforth_docs(%rip)
.Ldip_ret:
    pop %rbx
    ret

cstr_eq:
.Lce_loop:
    movzbl (%rdi), %eax
    movzbl (%rsi), %ecx
    cmpb %cl, %al
    jne .Lce_ne
    testb %al, %al
    jz .Lce_eq                      # both hit NUL at the same spot → equal
    inc %rdi
    inc %rsi
    jmp .Lce_loop
.Lce_eq:
    mov $1, %eax
    ret
.Lce_ne:
    xor %eax, %eax
    ret

# (version-str) ( -- c-addr u ) — push the version/banner string. Backs the
# Forth `version` word; defined here so it can see version_str/version_len.
.global forth_version_str
forth_version_str:
    lea version_str(%rip), %rax
    sub $CELL, %r15
    mov %rax, (%r15)                # c-addr
    sub $CELL, %r15
    movq $version_len, (%r15)       # u
    ret

# ---------- Error Handlers ----------
# Stack underflow/overflow are caught by guard pages (SIGSEGV handler
# in platform_linux.s). The regions of the dictionary have no guard page:
# what would write past the end of one comes here instead.

.global string_full
string_full:
    lea msg_string_full(%rip), %rsi
    mov $msg_string_full_len, %rdx
    jmp .Ldf_report
.global code_full
code_full:
    lea msg_code_full(%rip), %rsi
    mov $msg_code_full_len, %rdx
    jmp .Ldf_report
.global data_full
data_full:
    lea msg_data_full(%rip), %rsi
    mov $msg_data_full_len, %rdx
    jmp .Ldf_report
.global dict_full
dict_full:                          # no room for a header
    lea msg_dict_full(%rip), %rsi
    mov $msg_dict_full_len, %rdx
.Ldf_report:
    call platform_write

    # Reset return stack, data stack and locals stack
    mov rp0(%rip), %rsp
    mov %fs:sp0@tpoff, %r15
    mov %fs:lp0@tpoff, %rax
    mov %rax, %fs:lp@tpoff

    # UNCONDITIONAL, above the STATE test below: we are going to repl_loop
    # either way, and neither of these is tied to being mid-definition.
    # in_load is not about compiling at all, and `[` makes STATE 0 *inside* an
    # open definition, so gating either on STATE skips exactly the cases that
    # need them -- a dictionary exhausted while interpreting a file left
    # "a file is loading" set for the rest of the session.
    movq $0, locals_count(%rip)     # the names die with the definition
    movq $0, in_load(%rip)          # and any abandoned loader frame
    movq $0, source_id(%rip)        # and its SOURCE-ID, or EVALUATE's

    # Roll back an open definition. STATE alone cannot decide -- `[` interprets
    # INSIDE an open definition -- so also check LATEST's hidden bit, the same
    # pair the ` ok` suppression above uses. Gating on STATE alone left the
    # partial header alive when the dictionary ran out inside `[ ... ]`, and
    # the definition-open guard then refused every LATER definition: the
    # session was wedged, with nothing on screen to explain it.
    cmpq $0, state(%rip)
    jne .Ldf_rollback
    testb $F_HIDDEN, 8(%r12)            # definition open but interpreting?
    jz repl_loop
.Ldf_rollback:
    movq $0, state(%rip)
    call dict_anchor_restore
    call drop_partial_header            # the anchor may still point AT it

    jmp repl_loop

# ---------- Data ----------
.section .rodata
prompt_msg: .ascii "> "
.equ prompt_len, . - prompt_msg
cont_prompt_msg: .ascii "... "
.equ cont_prompt_len, . - cont_prompt_msg
break_msg:  .ascii "^C\n"
.equ break_len, . - break_msg
ok_msg:     .ascii " ok\n"
.equ ok_len, . - ok_msg
err_msg:    .ascii "? "
.equ err_len, . - err_msg
msg_dict_full:  .ascii "dictionary full\n"
.equ msg_dict_full_len, . - msg_dict_full
msg_data_full:  .ascii "data space full\n"
.equ msg_data_full_len, . - msg_data_full
msg_code_full:  .ascii "code space full\n"
.equ msg_code_full_len, . - msg_code_full
msg_string_full: .ascii "string space full\n"
.equ msg_string_full_len, . - msg_string_full
# Lines 2-3 of the interactive banner. Kept here rather than in the generated
# version.inc because nothing in them varies with the build; version.inc stays
# a single line so `basicforth -v` prints exactly one line for scripts.
banner_str: .ascii "Copyright (C) 2026 Brandon Blodget.  No warranty; type `license'.\nType `help' for the manual, `tutorials' to learn, `bye' to exit.\n"
.equ banner_len, . - banner_str
core_fs_name:   .ascii "core.fs"
.equ core_fs_len, . - core_fs_name
warn_no_core:   .ascii "basicforth: core.fs not found - only built-in primitives are available.\n  Set BASICFORTH_PATH to the directory containing core.fs.\n"
.equ warn_no_core_len, . - warn_no_core
session_fs_name: .ascii "session.fs"
.equ session_fs_len, . - session_fs_name
# Variable NAMES, without the '=' — platform_getenv matches the name and
# requires the '=' itself, so spelling it here would look for "NAME==".
env_name:       .ascii "BASICFORTH_PATH"
.equ env_name_len, . - env_name
sess_name:      .ascii "BASICFORTH_SESSION"
.equ sess_name_len, . - sess_name
edit_name:      .ascii "BASICFORTH_EDITOR"
.equ edit_name_len, . - edit_name
opt_name:       .ascii "BASICFORTH_OPTIMIZE"
.equ opt_name_len, . - opt_name
docs_name:      .ascii "BASICFORTH_DOCS"
.equ docs_name_len, . - docs_name
home_name:      .ascii "HOME"
.equ home_name_len, . - home_name
opt_v:          .asciz "-v"
opt_version:    .asciz "--version"

# Install-tree templates. '%' expands to the derived prefix (expand_prefix).
# The layout these describe is the one `make install` writes, and the two are
# checked against each other by the install test rather than by eye.
tmpl_probe:     .ascii "%/share/basicforth/forth/core.fs"
.equ tmpl_probe_len, . - tmpl_probe
tmpl_path:      .ascii "%/share/basicforth/forth:%/share/basicforth/examples"
.equ tmpl_path_len, . - tmpl_path
tmpl_docs:      .ascii "%/share/basicforth/docs/Language-Reference:%/share/basicforth/docs/Tutorials:%/share/basicforth/docs/Guides"
.equ tmpl_docs_len, . - tmpl_docs

.data
.align 8
start_argc:
    .quad 0
start_argv1:
    .quad 0
# Interactive-session state. session_env: 0=unset, 1=force on, 2=force off (from
# BASICFORTH_SESSION). session_active: resolved on/off for this run. cap_line_len:
# length of the current REPL line, saved for the capture hook, and
# cap_line_addr: where it is. After a REFILL both describe the line it read.
session_env:
    .quad 0
# Line-editor override: 0=unset (default isatty gate), 1=force on, 2=force off
# (from BASICFORTH_EDITOR). Lets the integration suite drive the editor over a
# pipe, where stdin is not a tty.
editor_env:
    .quad 0
session_active:
    .quad 0
cap_line_len:
    .quad 0
cap_line_addr:
    .quad 0
# Non-zero while the startup script (argv[1]) is executing; an error during that
# window exits non-zero instead of dropping into the REPL. Only main.s uses it.
.global script_running
script_running:
    .quad 0
# Non-zero when stdin is an interactive terminal (resolved once at startup). The
# REPL engages the line-editor hook (session_hooks[3]) only then; piped input
# falls back to the plain forth_accept.
input_interactive:
    .quad 0
# Mutable cells exposed to Forth as the ARGC and ARGV variables. arg_base is a
# char** into the OS argv vector; NEXT-ARG / SHIFT-ARGS consume from the front.
.global arg_count
arg_count:
    .quad 0
.global arg_base
arg_base:
    .quad 0
.global basicforth_path
basicforth_path:
    .quad 0
.global basicforth_path_len
basicforth_path_len:
    .quad 0
# BASICFORTH_DOCS value pointer + length (the help system's docs search path).
.global basicforth_docs
basicforth_docs:
    .quad 0
.global basicforth_docs_len
basicforth_docs_len:
    .quad 0
# Length of the captured absolute startup directory (0 if getcwd failed at boot).
.global startup_dir_len
startup_dir_len:
    .quad 0
# HOME environment value (pointer into envp) + its length, for `cd ~`. 0 = unset.
.global home_ptr
home_ptr:
    .quad 0
.global home_len
home_len:
    .quad 0
# &envp[0], captured at _start, passed to execve by platform_system so a spawned
# program inherits the environment (e.g. $EDITOR/$PATH/$TERM for `edit`).
.global start_envp
start_envp:
    .quad 0

.bss
.align 8
input_buf:
    .space INPUT_BUF_SIZE
# The lines REFILL reads, by turns (repl_refill; THROW checks the bounds).
.global refill_bufs
refill_bufs:
    .space 2*INPUT_BUF_SIZE
.global refill_bufs_end
refill_bufs_end:
# Absolute startup directory, captured once at boot (NUL-terminated by getcwd).
.global startup_dir
startup_dir:
    .space STARTUP_DIR_MAX
# Install-tree derivation (derive_install_paths). exe_buf holds the answer from
# /proc/self/exe; install_prefix_len is how much of it is the prefix, so the
# prefix needs no copy of its own. The derived strings must OUTLIVE the
# derivation -- basicforth_path points into them for the whole session, exactly
# as it otherwise points into the environment block.
exe_buf:
    .space EXE_BUF_MAX
install_prefix_len:
    .quad 0
probe_buf:
    .space PROBE_BUF_MAX
derived_path:
    .space DERIVED_BUF_MAX
derived_docs:
    .space DERIVED_BUF_MAX

# Nothing here needs an executable stack. The linker asks for one unless every
# object file says so.
.section .note.GNU-stack,"",@progbits
