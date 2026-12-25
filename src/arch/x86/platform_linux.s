# BasicForth — Platform Layer (Linux/x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Linux-specific I/O via syscalls. Swap this file to port to bare metal.
#
# x86-64 Linux syscall ABI:
#   syscall #: RAX
#   args:      RDI, RSI, RDX, R10, R8, R9
#   invoke:    syscall
#   return:    RAX (result or negative errno)
#   clobbered: RCX, R11

.include "../../config.inc"

.equ SYS_ioctl,          16
.equ SYS_read,           0
.equ SYS_write,          1
.equ SYS_exit_group,     231    # not SYS_exit (60): that ends only the calling
                                # thread, and SDL spawns audio/video threads
                                # that would keep a bye'd process alive
.equ SYS_fork,           57
.equ SYS_execve,         59
.equ SYS_wait4,          61
.equ SYS_dup3,           292
.equ SYS_pipe2,          293
.equ SYS_clock_gettime,  228
.equ SYS_getdents64,     217
.equ SYS_getrandom,      318
.equ GRND_NONBLOCK,      0x0001

.equ CLOCK_MONOTONIC, 1

.equ STDIN,  0
.equ STDOUT, 1
.equ STDERR, 2

# Terminal ioctl commands
.equ TCGETS, 0x5401
.equ TCSETS, 0x5402

# termios struct offsets (Linux x86-64)
# c_iflag:  offset 0   (4 bytes)
# c_oflag:  offset 4   (4 bytes)
# c_cflag:  offset 8   (4 bytes)
# c_lflag:  offset 12  (4 bytes)
# c_line:   offset 16  (1 byte)
# c_cc[32]: offset 17  (32 bytes)
# c_ispeed: offset 52  (4 bytes)
# c_ospeed: offset 56  (4 bytes)
# Total: 60 bytes
.equ TERMIOS_SIZE, 60
.equ OFFSET_IFLAG, 0
.equ OFFSET_LFLAG, 12
.equ OFFSET_CC,    17

# c_iflag bits
.equ IXON,   0x400              # XON/XOFF flow control (Ctrl+S/Ctrl+Q)

# c_lflag bits
.equ ECHO,   0x08               # echo input
.equ ICANON, 0x02               # canonical (line-buffered) mode

# Additional ioctl commands
.equ FIONREAD, 0x541B           # get bytes available to read (for future KEY?)

# c_cc indices
.equ VTIME, 5
.equ VMIN,  6

# ---------- RAW MODE ----------
# Switch terminal to raw mode for character-at-a-time input.
# Saves original settings for restore on exit.
.global platform_raw_mode
platform_raw_mode:
    # Lazy and idempotent: called at the start of every interactive input
    # (KEY / KEY? / ACCEPT). Switch to raw mode the first time, and only when
    # stdin is a terminal. Consequences:
    #   - A program that never reads input (e.g. `tool.fs | less`) never
    #     touches the terminal, so it can't leave it in raw mode for a
    #     downstream program to capture and later restore.
    #   - We key off stdin (the thing we read), not stdout, so an interactive
    #     session still gets raw mode even when its stdout is piped/redirected.
    cmpq $0, term_is_raw(%rip)
    jne .Lraw_skip                  # already raw — nothing to do
    mov $STDIN, %rdi
    call platform_isatty
    test %rax, %rax
    jz .Lraw_skip                   # stdin not a tty → stay cooked

    # TCGETS: read current terminal settings into orig_termios
    mov $SYS_ioctl, %rax
    mov $STDIN, %rdi
    mov $TCGETS, %rsi
    lea orig_termios(%rip), %rdx
    syscall
    test %rax, %rax
    js .Lraw_skip                   # TCGETS failed → orig_termios invalid, bail

    # Copy orig_termios to raw_termios
    lea orig_termios(%rip), %rsi
    lea raw_termios(%rip), %rdi
    mov $TERMIOS_SIZE, %rcx
    cld
    rep movsb

    # Modify raw_termios for raw mode
    lea raw_termios(%rip), %rdi

    # Clear IXON in c_iflag (free Ctrl+S and Ctrl+Q for input)
    movl OFFSET_IFLAG(%rdi), %eax
    andl $~IXON, %eax
    movl %eax, OFFSET_IFLAG(%rdi)
    # Note: ICRNL left ON — terminal converts CR to NL for us

    # Clear ECHO, ICANON in c_lflag (keep ISIG for Ctrl+C)
    movl OFFSET_LFLAG(%rdi), %eax
    andl $~(ECHO | ICANON), %eax
    movl %eax, OFFSET_LFLAG(%rdi)

    # Set VMIN=1, VTIME=0 (blocking read, one char at a time)
    movb $1, (OFFSET_CC + VMIN)(%rdi)
    movb $0, (OFFSET_CC + VTIME)(%rdi)

    # TCSETS: apply raw settings
    mov $SYS_ioctl, %rax
    mov $STDIN, %rdi
    mov $TCSETS, %rsi
    lea raw_termios(%rip), %rdx
    syscall
    test %rax, %rax
    js .Lraw_skip                   # apply failed → terminal unchanged, don't mark

    movq $1, term_is_raw(%rip)      # raw applied and orig_termios valid
.Lraw_skip:
    ret

# ---------- RESTORE TERMINAL ----------
# Restore original terminal settings (call before exit). No-op if we never
# entered raw mode — otherwise we'd write an uninitialized orig_termios and
# corrupt a terminal we never touched.
.global platform_restore_term
platform_restore_term:
    cmpq $0, term_is_raw(%rip)
    je .Lrestore_skip
    mov $SYS_ioctl, %rax
    mov $STDIN, %rdi
    mov $TCSETS, %rsi
    lea orig_termios(%rip), %rdx
    syscall
    movq $0, term_is_raw(%rip)
.Lrestore_skip:
    ret

# ---------- ISATTY ----------
# platform_isatty ( RDI=fd -- RAX=1 if fd is a terminal, 0 otherwise )
# Probes with TCGETS: it succeeds on a tty and fails (-ENOTTY) on a
# pipe/file/redirect. Uses a private scratch buffer so it never disturbs the
# saved orig_termios used for restore.
.global platform_isatty
platform_isatty:
    mov $SYS_ioctl, %rax
    mov $TCGETS, %rsi
    lea isatty_termios(%rip), %rdx
    syscall
    test %rax, %rax
    js .Lisatty_no             # negative errno -> not a tty
    mov $1, %eax
    ret
.Lisatty_no:
    xor %eax, %eax
    ret

# ---------- KEY ----------
# Read one character from stdin.
# Returns: RDI = character read (for forth_key to push)
# On EOF (read returns 0), exits silently via platform_bye.
# Parses ANSI escape sequences for arrow keys:
#   ESC [ A → 129 (KEY_UP)    ESC [ B → 130 (KEY_DOWN)
#   ESC [ C → 131 (KEY_RIGHT) ESC [ D → 132 (KEY_LEFT)
# Standalone ESC (no following bytes) returns 27.
.global platform_key
platform_key:
    call platform_key_or_eof
    cmp $-1, %rdi
    je platform_bye             # silent exit on EOF
    ret

# The same, for a caller that can use the news: returns RDI = -1 on EOF.
.global platform_key_or_eof
platform_key_or_eof:
    call platform_flush         # about to wait: show what led up to it
    sub $16, %rsp               # allocate buffer on stack
    # From here to the syscall a Ctrl-C at the prompt is sent to .Lkey_break by
    # the handler. Testing the flag inside that window leaves no gap between
    # the test and the read for one to be lost in.
.Lkey_window:
    cmpq $0, break_key(%rip)
    jne .Lkey_break
    mov $SYS_read, %rax
    mov $STDIN, %rdi
    lea 8(%rsp), %rsi          # buffer
    mov $1, %rdx               # count = 1
.Lkey_syscall:
    syscall
    test %rax, %rax             # EOF? (read returned 0)
    jle .Lkey_eof
    movzbl 8(%rsp), %edi       # char in RDI
    cmp $27, %edi               # ESC?
    je .Lkey_esc
    add $16, %rsp
    ret

.Lkey_break:
    movq $0, break_key(%rip)
    movq $1, prompt_broken(%rip)
    mov $3, %edi                # what Ctrl-C would have typed
    add $16, %rsp
    ret

.Lkey_esc:
    # Check if more bytes are available (FIONREAD)
    movq $0, (%rsp)
    mov $SYS_ioctl, %rax
    mov $STDIN, %rdi
    mov $FIONREAD, %rsi
    lea (%rsp), %rdx
    syscall
    cmpl $0, (%rsp)
    jle .Lkey_esc_standalone    # no more bytes → standalone ESC

    # Read next byte — expect '['
    mov $SYS_read, %rax
    mov $STDIN, %rdi
    lea 8(%rsp), %rsi
    mov $1, %rdx
    syscall
    test %rax, %rax
    jle .Lkey_esc_standalone
    cmpb $'[', 8(%rsp)
    jne .Lkey_esc_standalone    # not '[' → return ESC (discard byte)

    # Read the final byte of the escape sequence
    mov $SYS_read, %rax
    mov $STDIN, %rdi
    lea 8(%rsp), %rsi
    mov $1, %rdx
    syscall
    test %rax, %rax
    jle .Lkey_esc_standalone
    movzbl 8(%rsp), %edi

    # Map A/B/C/D to abstract key codes 129-132
    cmp $'A', %edi
    je .Lkey_up
    cmp $'B', %edi
    je .Lkey_down
    cmp $'C', %edi
    je .Lkey_right
    cmp $'D', %edi
    je .Lkey_left
    # Unknown sequence — return ESC
    jmp .Lkey_esc_standalone

.Lkey_up:
    mov $129, %edi
    add $16, %rsp
    ret
.Lkey_down:
    mov $130, %edi
    add $16, %rsp
    ret
.Lkey_right:
    mov $131, %edi
    add $16, %rsp
    ret
.Lkey_left:
    mov $132, %edi
    add $16, %rsp
    ret

.Lkey_esc_standalone:
    mov $27, %edi
    add $16, %rsp
    ret

.Lkey_eof:
    mov $-1, %rdi
    add $16, %rsp
    ret

# ---------- EMIT ----------
# ---------- The owed newline ----------
# Pressing Enter does not print a newline. Instead the input paths record that
# one is OWED, and the next thing written to stdout pays it — so a line that
# prints nothing keeps its ` ok` on the command line, while a line that prints
# anything still gets its output on a fresh line. See docs/Outer_Interpreter.md.
#
# The invariant: ` ok` is the only message allowed to append. Everything else
# flushes first — output, errors, and prompts. Prompts matter: an empty Enter
# would otherwise let prompts pile up sideways (`>  >  > `).
.global pending_nl
.data
pending_nl: .quad 0             # non-zero: a newline is owed to stdout
nl_byte:    .byte 10
.text

# Pay the owed newline if there is one. Clobbers RAX/RCX/R11 (syscall) only —
# callers below save whatever else they need.
pay_pending_nl:
    cmpq $0, pending_nl(%rip)
    je .Lpay_done
    movq $0, pending_nl(%rip)   # clear FIRST: the write below must not recurse
    push %rdi
    push %rsi
    push %rdx
    mov $STDOUT, %rdi
    lea nl_byte(%rip), %rsi
    mov $1, %rdx
    call out_bytes
    pop %rdx
    pop %rsi
    pop %rdi
.Lpay_done:
    ret

# ---------- Buffered output ----------
# Output goes out as it is printed unless a program says BUFFERED; then what it
# prints to stdout collects in out_buf. platform_flush sends it, and everything
# that waits, hands the terminal to someone else, or ends the program calls
# that first. Only the REPL thread saves up, so the buffer needs no lock.
#
# A Ctrl-C can take this thread out of any instruction here and never come
# back, so each step leaves the buffer true: bytes are copied before they are
# counted, and one store empties it. The gap that leaves -- written, but not
# yet counted as sent -- is closed by sigint_handler, between .Lflush_ret and
# .Lflush_kept.
.equ OUT_MAX, 8192
.equ EINTR,   4
.equ EBUSY,   16
.equ SYS_fcntl, 72
.equ SYS_sched_yield, 24
.equ F_GETFD, 1

.bss
.align 8
out_on:     .space 8                # non-zero: the program said BUFFERED
out_want:   .space 8                # non-zero: it is on, or about to be
out_closing: .space 8               # workers inside a close of stdout
out_len:    .space 4                # bytes in out_buf...
out_pos:    .space 4                #   ...and how many of them are sent
out_buf:    .space OUT_MAX
.text

# platform_buffered ( -- )   Start saving up. Nothing happens in a worker, nor
# while stdout is closed: what was saved would go to whatever file any thread
# opened next, because that file is given stdout's number.
#
# A worker may be closing stdout at this moment. Each side announces itself
# (out_want here, out_closing in platform_close_file) BEFORE it looks for the
# other, with a full barrier between, so they cannot both miss: the worker backs
# off, or this waits for the close to finish and then finds stdout closed.
# out_want is set whenever out_on is; sigint_handler puts it right if a Ctrl-C
# ends this between the two.
.global platform_buffered
platform_buffered:
    cmpq $0, %fs:is_repl@tpoff
    je 1f
    mov $1, %eax
    xchg %rax, out_want(%rip)       # xchg is a full barrier
3:  cmpq $0, out_closing(%rip)
    je 4f
    mov $SYS_sched_yield, %eax
    syscall
    jmp 3b
4:  mov $SYS_fcntl, %eax
    mov $STDOUT, %edi
    mov $F_GETFD, %esi
    syscall
    test %rax, %rax
    js 2f
    movq $1, out_on(%rip)
    jmp out_sigs_on
1:  ret
2:  jmp platform_unbuffered

# platform_unbuffered ( -- )   Send what is saved and go back to printing at once.
.global platform_unbuffered
platform_unbuffered:
    cmpq $0, %fs:is_repl@tpoff
    je 1f
    call platform_flush
    movq $0, out_on(%rip)
    call out_sigs_off
    movq $0, out_want(%rip)         # last: a worker may close stdout from here
1:  ret

# ---------- Saved output and the signals that end a program ----------
# kill, timeout and a closed terminal end a program where it stands, and what
# it had saved would go with it. So while output is being saved, SIGTERM,
# SIGHUP and SIGINT are caught: die_handler sends what is saved and then dies
# of the same signal, so whoever started the program sees what it always saw.
#
# Only a signal still at its default is taken. One that came to us ignored
# (nohup) stays ignored, and one somebody else catches stays theirs: Ctrl-C
# when there is a prompt, or a C library with a handler of its own. All three
# are given back when saving ends, so a program that never says BUFFERED is
# never touched.
#
# out_sigs has a bit for each signal taken. The bit is set BEFORE the handler
# goes in and cleared AFTER it comes out, so a Ctrl-C that ends either routine
# part-way leaves at worst a bit with nothing behind it, and out_sigs_off
# looks before it gives anything back.
.equ SIGHUP,        1
.equ SIGTERM,       15
.equ DIE_MASK,      (1 << (SIGHUP-1)) | (1 << (SIGINT-1)) | (1 << (SIGTERM-1))
.equ SIGACT_SIZE,   160             # room for the kernel's struct (152), kept 16-aligned
.equ SYS_poll,      7
.equ POLLOUT,       4
.equ DIE_WAIT_MS,   1000            # how long a send may wait for room
.equ DIE_PIECE,     4096            # PIPE_BUF: a pipe with room takes this whole

.bss
.align 8
out_sigs:   .space 8
.text

# out_sigs_on ( -- )   Clobbers RAX/RCX/R11 only.
out_sigs_on:
    push %rdi
    push %rsi
    push %rdx
    push %r10
    mov $SIGTERM, %edi
    call .Lsig_take
    mov $SIGHUP, %edi
    call .Lsig_take
    mov $SIGINT, %edi
    call .Lsig_take
    pop %r10
    pop %rdx
    pop %rsi
    pop %rdi
    ret

# out_sigs_off ( -- )   Clobbers RAX/RCX/R11 only.
out_sigs_off:
    cmpq $0, out_sigs(%rip)
    je 1f
    push %rdi
    push %rsi
    push %rdx
    push %r10
    mov $SIGTERM, %edi
    call .Lsig_give
    mov $SIGHUP, %edi
    call .Lsig_give
    mov $SIGINT, %edi
    call .Lsig_give
    pop %r10
    pop %rdx
    pop %rsi
    pop %rdi
1:  ret

# RDI = signal (kept: the kernel preserves it across a syscall).
.Lsig_take:
    sub $SIGACT_SIZE, %rsp
    xor %esi, %esi
    mov %rsp, %rdx                  # what it is set to now
    mov $8, %r10
    mov $SYS_rt_sigaction, %eax
    syscall
    test %rax, %rax
    jnz 9f
    cmpq $0, (%rsp)                 # SIG_DFL?
    jne 9f
    btsq %rdi, out_sigs(%rip)
    lea die_handler(%rip), %rax
    mov %rax, (%rsp)
    movq $(SA_SIGINFO | SA_RESTORER), 8(%rsp)
    lea sa_restorer_trampoline(%rip), %rax
    mov %rax, 16(%rsp)
    # All three are held off while the handler runs. `timeout` sends its
    # signal twice, a moment apart, and the second must wait for the send; and
    # a Ctrl-C must not have sigint_handler pull this thread out of it.
    movq $DIE_MASK, 24(%rsp)
    mov %rsp, %rsi
    xor %edx, %edx
    mov $8, %r10
    mov $SYS_rt_sigaction, %eax
    syscall
9:  add $SIGACT_SIZE, %rsp
    ret

.Lsig_give:
    btq %rdi, out_sigs(%rip)
    jnc 9f
    sub $SIGACT_SIZE, %rsp
    xor %esi, %esi
    mov %rsp, %rdx
    mov $8, %r10
    mov $SYS_rt_sigaction, %eax
    syscall
    test %rax, %rax
    jnz 8f
    lea die_handler(%rip), %rax
    cmp %rax, (%rsp)                # still ours?
    jne 8f
    call .Lsig_default
8:  add $SIGACT_SIZE, %rsp
    btrq %rdi, out_sigs(%rip)
9:  ret

# Set signal RDI to its default. The caller has SIGACT_SIZE bytes of scratch
# just above the return address.
.Lsig_default:
    movq $0, 8(%rsp)                # SIG_DFL
    movq $SA_RESTORER, 16(%rsp)
    lea sa_restorer_trampoline(%rip), %rax
    mov %rax, 24(%rsp)
    movq $0, 32(%rsp)
    lea 8(%rsp), %rsi
    xor %edx, %edx
    mov $8, %r10
    mov $SYS_rt_sigaction, %eax
    syscall
    ret

# die_send ( -- )   Send what is saved, from a handler that is about to end
# the program. Not platform_flush: that waits as long as it takes, and a
# program that cannot be killed while its reader is not reading is worse than
# one that loses the end of its output.
#
# Two things bound it. poll asks whether there is room, and gives up after
# DIE_WAIT_MS; that also sees a reader that has gone away, where writing would
# kill us with SIGPIPE in place of the signal we were sent. But room is not a
# promise: a terminal with a little room takes part of a write and blocks for
# the rest, and a thread can fill a pipe between the question and the write.
# So die_clock starts a timer first, and its tick ends whatever call is
# waiting. It keeps ticking, because one tick can land between the test of
# die_late and the call that follows it.
.equ SIGALRM,           14
.equ SYS_rt_sigprocmask, 14
.equ SYS_setitimer,     38
.equ SIG_UNBLOCK,       1
.equ DIE_WAIT_S,        1           # the first tick...
.equ DIE_TICK_US,       250000      #   ...and each one after it

.bss
.align 8
die_late:   .space 8                # the timer has gone off: stop sending
.text

die_send:
    sub $16, %rsp
1:  cmpq $0, die_late(%rip)
    jne 9f
    movl out_len(%rip), %edx
    movl out_pos(%rip), %eax
    sub %eax, %edx
    jbe 9f
    movabs $((POLLOUT << 32) | STDOUT), %rax    # pollfd: fd, events; revents 0
    mov %rax, (%rsp)
    mov %rsp, %rdi
    mov $1, %esi
    mov $DIE_WAIT_MS, %edx
    mov $SYS_poll, %eax
    syscall
    cmp $1, %rax
    jne 9f
    cmpw $POLLOUT, 6(%rsp)          # room, and nothing else to report
    jne 9f
    cmpq $0, die_late(%rip)
    jne 9f
    movl out_len(%rip), %edx
    movl out_pos(%rip), %eax
    sub %eax, %edx
    cmp $DIE_PIECE, %edx
    jbe 2f
    mov $DIE_PIECE, %edx
2:  lea out_buf(%rip), %rsi
    add %rax, %rsi
    mov $STDOUT, %edi
    mov $SYS_write, %eax
    syscall
    test %rax, %rax
    jle 9f                          # an error, or the tick (EINTR)
    addl %eax, out_pos(%rip)
    jmp 1b
9:  add $16, %rsp
    ret

# die_clock ( -- RAX=0, or non-zero if there is no timer )
# Start the timer die_send relies on. SIGALRM is ours from here on, whoever had
# it: the program is ending. No SA_RESTART, or the tick would not end a write.
# Any step can be refused (a sandbox that filters system calls), and then
# nothing bounds the send: the caller must not make it.
die_clock:
    sub $SIGACT_SIZE, %rsp
    movq $0, die_late(%rip)
    lea die_alarm(%rip), %rax
    mov %rax, (%rsp)
    movq $(SA_SIGINFO | SA_RESTORER), 8(%rsp)
    lea sa_restorer_trampoline(%rip), %rax
    mov %rax, 16(%rsp)
    movq $0, 24(%rsp)
    mov $SIGALRM, %edi
    mov %rsp, %rsi
    xor %edx, %edx
    mov $8, %r10
    mov $SYS_rt_sigaction, %eax
    syscall
    test %rax, %rax
    jnz 9f
    movq $(1 << (SIGALRM-1)), (%rsp)    # it may have come to us blocked
    mov $SIG_UNBLOCK, %edi
    mov %rsp, %rsi
    xor %edx, %edx
    mov $8, %r10
    mov $SYS_rt_sigprocmask, %eax
    syscall
    test %rax, %rax
    jnz 9f
    movq $0, (%rsp)                 # itimerval: interval, then the first wait
    movq $DIE_TICK_US, 8(%rsp)
    movq $DIE_WAIT_S, 16(%rsp)
    movq $0, 24(%rsp)
    xor %edi, %edi                  # ITIMER_REAL
    mov %rsp, %rsi
    xor %edx, %edx
    mov $SYS_setitimer, %eax
    syscall                         # RAX = 0, or why not
9:  add $SIGACT_SIZE, %rsp
    ret

# The tick. It only has to arrive: that ends the call the REPL thread is
# waiting in. If another thread was given it, pass it on.
die_alarm:
    cmpq $0, %fs:is_repl@tpoff
    je 1f
    movq $1, die_late(%rip)
    ret
1:  mov $SYS_getpid, %rax
    syscall
    mov %rax, %rdi
    mov %rax, %rsi
    mov $SIGALRM, %edx
    mov $SYS_tgkill, %rax
    syscall
    ret

# Called with: RDI = signum, RSI = siginfo_t*, RDX = ucontext_t*
die_handler:
    push %rbx
    push %rbp
    mov %rdx, %rbx                  # RBX = ucontext
    mov %rdi, %rbp                  # RBP = signal
    cmpq $0, %fs:is_repl@tpoff
    je .Ldie_forward                # the buffer belongs to the REPL thread
    # Caught between a flush's write and the count of it? Count it here, or
    # the same bytes would go out twice. (sigint_handler does the same.)
    mov GREGS_RIP(%rbx), %rdx
    lea .Lflush_ret(%rip), %rax
    cmp %rax, %rdx
    jb 1f
    lea .Lflush_kept(%rip), %rax
    cmp %rax, %rdx
    jae 1f
    mov GREGS_RAX(%rbx), %rcx
    test %rcx, %rcx
    jle 1f
    addl %ecx, out_pos(%rip)
    mov %rax, GREGS_RIP(%rbx)
1:  call die_clock
    test %rax, %rax
    jnz 3f                          # no timer: what is saved is lost, as it
    call die_send                   #   was before any of this, but we do end
3:  call platform_restore_term
    mov %rbp, %rdi
    sub $SIGACT_SIZE, %rsp
    call .Lsig_default
    add $SIGACT_SIZE, %rsp
    mov $SYS_getpid, %rax
    syscall
    mov %rax, %rdi
    mov %rbp, %rsi
    mov $SYS_kill, %rax             # held off until this handler returns,
    syscall                         #   and then the default ends the program
    jmp 2f
.Ldie_forward:
    mov $SYS_getpid, %rax           # the REPL is the first thread: tid == pid
    syscall
    mov %rax, %rdi
    mov %rax, %rsi
    mov %rbp, %rdx
    mov $SYS_tgkill, %rax
    syscall
2:  pop %rbp
    pop %rbx
    ret

# platform_flush ( -- )   Send what is saved. Clobbers RAX/RCX/R11 only.
# An error drops the rest, as it would have for a direct write.
.global platform_flush
platform_flush:
    cmpl $0, out_len(%rip)
    je .Lflush_none
    cmpq $0, %fs:is_repl@tpoff
    je .Lflush_none
    push %rdi
    push %rsi
    push %rdx
.Lflush_more:
    movl out_len(%rip), %edx
    movl out_pos(%rip), %eax
    sub %eax, %edx
    jbe .Lflush_empty
    lea out_buf(%rip), %rsi
    add %rax, %rsi
    mov $STDOUT, %edi
    mov $SYS_write, %eax
    syscall
.Lflush_ret:
    test %rax, %rax
    jle .Lflush_err
    addl %eax, out_pos(%rip)
.Lflush_kept:
    jmp .Lflush_more
.Lflush_err:
    cmp $-EINTR, %rax
    je .Lflush_more
.Lflush_empty:
    movq $0, out_len(%rip)          # out_len and out_pos together
    pop %rdx
    pop %rsi
    pop %rdi
.Lflush_none:
    ret

# flush_if_stdout ( RDI=fd )   The same, when the call about to be made is on
# stdout itself: closing it, or asking where it is. Clobbers RAX/RCX/R11 only.
flush_if_stdout:
    cmp $STDOUT, %rdi
    je platform_flush
    ret

# Settle the line and the buffer, before something else writes to the terminal.
pay_and_flush:
    call pay_pending_nl
    jmp platform_flush

# out_bytes ( RSI=buffer RDX=length -- RAX=bytes taken or -errno )
# Bytes for stdout: saved if this thread is saving up, else written now.
out_bytes:
    cmpq $0, out_on(%rip)
    je .Lout_now
    cmpq $0, %fs:is_repl@tpoff
    je .Lout_now
    cmp $OUT_MAX, %rdx
    ja .Lout_big                    # would never fit
    movl out_len(%rip), %eax
    add %rdx, %rax
    cmp $OUT_MAX, %rax
    jbe .Lout_fits
    call platform_flush
.Lout_fits:
    push %rdi
    push %rsi
    movl out_len(%rip), %eax
    lea out_buf(%rip), %rdi
    add %rax, %rdi
    mov %rdx, %rcx
    cld
    rep movsb
    addl %edx, out_len(%rip)
    pop %rsi
    pop %rdi
    mov %rdx, %rax
    ret
.Lout_big:
    call platform_flush
.Lout_now:
    mov $STDOUT, %edi
    mov $SYS_write, %eax
    syscall
    ret

# Write one character to stdout.
# Input: RDI = character to write
# Called by forth_emit in core.s, which handles the data stack.
.global platform_emit
platform_emit:
    push %rdi
    call pay_pending_nl
    pop %rdi
    sub $16, %rsp               # allocate buffer on stack
    movb %dil, 8(%rsp)         # store char byte
    lea 8(%rsp), %rsi          # buf
    mov $1, %rdx               # count = 1
    call out_bytes
    add $16, %rsp
    ret

# ---------- WRITE ----------
# platform_write_fd ( RDI=fd, RSI=buffer, RDX=length -- RAX=bytes written or -errno )
# Generic write to any file descriptor. Returns the raw syscall result so
# callers (e.g. WRITE-FILE) can derive an ior.
.global platform_write_fd
platform_write_fd:
    cmp $STDOUT, %rdi           # only stdout owes a newline; a write to a FILE
    jne .Lwfd_go                #   must not push a stray byte to the terminal
    call pay_pending_nl
    jmp out_bytes
.Lwfd_go:
    cmp $STDERR, %rdi           # the same screen: keep the two in order
    jne 1f
    call platform_flush
1:
    mov $SYS_write, %rax
    syscall
    ret

# platform_write ( RSI=buffer, RDX=length ) — write to stdout.
# Thin wrapper so existing callers (TYPE, banner, error messages) are unchanged.
.global platform_write
platform_write:
    mov $STDOUT, %rdi
    jmp platform_write_fd

# platform_write_err ( RSI=buffer, RDX=length ) — write to stderr.
# Pays the newline owed to stdout first: on a terminal the two are one screen,
# and a warning must not land on the command line the user just typed.
.global platform_write_err
platform_write_err:
    call pay_and_flush
    mov $STDERR, %rdi
    mov $SYS_write, %rax
    syscall
    ret

# ---------- BYE ----------
# Restore terminal and exit.
# platform_exit ( RDI=status -- ) — restore terminal and exit with status.
.global platform_exit
platform_exit:
    push %rdi                   # preserve status across the calls below
    call pay_and_flush          # don't hand the shell a half-finished line
    mov $18, %rdi               # reset text attributes (tty only; no escape
    call platform_text_attr     # bytes reach a piped/redirected stdout)
    call platform_flush
    call platform_restore_term
    pop %rdi
    mov $SYS_exit_group, %rax
    syscall

.global platform_bye
platform_bye:
    xor %rdi, %rdi             # status = 0
    jmp platform_exit

# ---------- Guard Pages ----------
# mprotect the guard pages around the data and locals stacks, and set up the
# handler for the faults they and any other bad address cause. Must be called before platform_raw_mode (early in startup).

.equ SYS_mprotect,     10
.equ SYS_rt_sigaction, 13
.equ SIGSEGV,          11
.equ PROT_NONE,        0
.equ SA_SIGINFO,       0x04
.equ SIGBUS,           7
.equ SA_ONSTACK,       0x08000000
.equ SYS_sigaltstack,  131
.equ SS_DISABLE,       2
.equ SA_RESTORER,      0x04000000
.equ PAGE_SIZE,        4096

# ucontext_t offsets for x86-64 (from kernel headers)
.equ UC_MCONTEXT_GREGS, 40       # offset of uc_mcontext.gregs in ucontext_t
.equ GREGS_R12,  72              # UC_MCONTEXT_GREGS + 4*8  (REG_R12=4)
.equ GREGS_R13,  80              # UC_MCONTEXT_GREGS + 5*8  (REG_R13=5)
.equ GREGS_R15,  96              # UC_MCONTEXT_GREGS + 7*8  (REG_R15=7)
.equ GREGS_RDI, 104              # UC_MCONTEXT_GREGS + 8*8  (REG_RDI=8)
.equ GREGS_RAX, 144              # UC_MCONTEXT_GREGS + 13*8 (REG_RAX=13)
.equ GREGS_RSP, 160              # UC_MCONTEXT_GREGS + 15*8 (REG_RSP=15)
.equ GREGS_RIP, 168              # UC_MCONTEXT_GREGS + 16*8 (REG_RIP=16)

# siginfo_t offsets
.equ SI_CODE, 8                  # offset of si_code: 0 or less, sent by a kill
.equ SI_ADDR, 16                 # offset of si_addr in siginfo_t

.global platform_init_guard_pages
platform_init_guard_pages:
    push %rbx

    # mprotect(guard_page_underflow, PAGE_SIZE, PROT_NONE)
    mov $SYS_mprotect, %rax
    lea guard_page_underflow(%rip), %rdi
    mov $PAGE_SIZE, %rsi
    xor %edx, %edx              # PROT_NONE = 0
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    # mprotect(guard_page_overflow, PAGE_SIZE, PROT_NONE)
    mov $SYS_mprotect, %rax
    lea guard_page_overflow(%rip), %rdi
    mov $PAGE_SIZE, %rsi
    xor %edx, %edx
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    # The locals stack is fenced the same way. Its underflow guard catches an
    # unbalanced teardown (an engine bug, not a user one); its overflow guard
    # catches recursion deeper than LOCALS_STACK_SIZE allows.
    mov $SYS_mprotect, %rax
    lea lguard_page_underflow(%rip), %rdi
    mov $PAGE_SIZE, %rsi
    xor %edx, %edx
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    mov $SYS_mprotect, %rax
    lea lguard_page_overflow(%rip), %rdi
    mov $PAGE_SIZE, %rsi
    xor %edx, %edx
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    # mprotect(code_base, code_limit - code_base, RWX)
    # The compiler writes machine code into the code region, which is .bss and so
    # readable and writable only. The other regions stay as they are: what is in
    # them is not code, and a jump there faults.
    mov $SYS_mprotect, %rax
    mov code_base(%rip), %rdi
    mov code_limit(%rip), %rsi
    sub %rdi, %rsi
    mov $7, %rdx                # PROT_READ|PROT_WRITE|PROT_EXEC
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    lea alt_stack(%rip), %rdi
    call platform_sigstack
    test %rax, %rax
    jnz .Lguard_fail

    # rt_sigaction(SIGSEGV, &sigact, NULL, 8), and the same for SIGBUS
    # Kernel sigaction struct: [handler:8][flags:8][restorer:8][mask:128]
    lea sigact(%rip), %rbx

    # Set handler
    lea sigsegv_handler(%rip), %rax
    mov %rax, (%rbx)

    # SA_ONSTACK: the return stack may be what is full.
    movq $(SA_SIGINFO | SA_ONSTACK | SA_RESTORER), 8(%rbx)

    # Set restorer (required by kernel on x86-64)
    lea sa_restorer_trampoline(%rip), %rax
    mov %rax, 16(%rbx)

    # Block every signal while the handler runs. A Ctrl-C waits until it is
    # done, and a second fault inside it ends the process: the kernel gives a
    # blocked SIGSEGV its default action. fault_in_forth relies on it too.
    movq $-1, 24(%rbx)          # mask: 8 bytes are all the kernel reads

    # rt_sigaction(SIGSEGV, &sigact, NULL, sizeof(sigset_t))
    mov $SYS_rt_sigaction, %rax
    mov $SIGSEGV, %rdi
    mov %rbx, %rsi              # &sigact
    xor %edx, %edx              # old = NULL
    mov $8, %r10                # sizeof(sigset_t) for kernel
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    mov $SYS_rt_sigaction, %rax
    mov $SIGBUS, %rdi
    mov %rbx, %rsi
    xor %edx, %edx
    mov $8, %r10
    syscall
    test %rax, %rax
    jnz .Lguard_fail

    pop %rbx
    ret

# platform_sigstack ( RDI=lowest address, or 0 for none -- RAX=0 or -errno )
# Give the calling thread ALT_STACK_SIZE bytes there for its fault handler.
.global platform_sigstack
platform_sigstack:
    sub $24, %rsp                   # stack_t: sp, flags, size
    mov %rdi, (%rsp)
    movq $0, 8(%rsp)
    movq $ALT_STACK_SIZE, 16(%rsp)
    test %rdi, %rdi
    jnz 1f
    movq $SS_DISABLE, 8(%rsp)
1:  mov %rsp, %rdi
    xor %esi, %esi
    mov $SYS_sigaltstack, %eax
    syscall
    add $24, %rsp
    ret

.Lguard_fail:
    # Fatal: guard page setup failed — exit with error message
    mov $SYS_write, %rax
    mov $STDOUT, %rdi
    lea msg_guard_fail(%rip), %rsi
    mov $msg_guard_fail_len, %rdx
    syscall
    mov $SYS_exit_group, %rax
    mov $1, %rdi
    syscall

# sa_restorer trampoline — kernel requires this for signal return
sa_restorer_trampoline:
    mov $15, %rax               # SYS_rt_sigreturn
    syscall

# ---------- Ctrl-C ----------
# SIGINT becomes a THROW (THROW_BREAK in core.s) in the program it interrupts.
# The handler does not unwind anything itself: it points the interrupted
# context at break_entry and returns, and the kernel resumes there.
#
# Four places cannot be stopped where they stand:
#   - a child process has the terminal: the key was meant for the child.
#   - the REPL is reading a line: the line is dropped, nothing is thrown.
#   - C code (anything but this program's own and what it compiled), or a stretch that
#     set break_hold: noted in break_pending, answered at break_check.
#   - another thread took the signal: passed on to the REPL thread.

.equ SIGINT,        2
.equ SA_RESTART,    0x10000000
.equ SYS_getpid,    39
.equ SYS_kill,      62
.equ SYS_clock_gettime, 228
.equ SYS_tgkill,    234
.equ BREAK_QUICK_MS, 500        # two presses closer than this are "quick"
.equ BREAK_REPEAT_MS, 150       # closer than this is a key held down

# platform_break_init ( -- )
# Install the handler. The caller decides whether to: without a terminal on
# stdin there is no prompt to return to, and SIGINT keeps its default. With one
# it is installed even if SIGINT came to us ignored, which is what a shell does
# to anything it starts in the background.
.global platform_break_init
platform_break_init:
    lea sigact(%rip), %rsi
    lea sigint_handler(%rip), %rax
    mov %rax, (%rsi)
    # SA_RESTART: a press that is only noted must not make a read or a wait
    # fail with EINTR.
    movq $(SA_SIGINFO | SA_RESTART | SA_RESTORER), 8(%rsi)
    lea sa_restorer_trampoline(%rip), %rax
    mov %rax, 16(%rsi)
    movq $0, 24(%rsi)               # mask: 8 bytes are all the kernel reads
    mov $SYS_rt_sigaction, %rax
    mov $SIGINT, %rdi
    xor %edx, %edx
    mov $8, %r10
    syscall
    ret

# Called with: RDI = signum, RSI = siginfo_t*, RDX = ucontext_t*
sigint_handler:
    push %rbx
    push %rbp
    mov %rdx, %rbx                  # RBX = ucontext
    cmpq $0, in_child(%rip)
    jne .Lint_done
    cmpq $0, %fs:is_repl@tpoff
    je .Lint_forward
    # Caught between a flush's write and the count of it? Count it here, and
    # resume after, or the same bytes would go out twice.
    mov GREGS_RIP(%rbx), %rdx
    lea .Lflush_ret(%rip), %rax
    cmp %rax, %rdx
    jb 7f
    lea .Lflush_kept(%rip), %rax
    cmp %rax, %rdx
    jae 7f
    mov GREGS_RAX(%rbx), %rcx
    test %rcx, %rcx
    jle 7f
    addl %ecx, out_pos(%rip)
    mov %rax, GREGS_RIP(%rbx)
7:  cmpq $0, at_prompt(%rip)
    jne .Lint_prompt

    # A script with no CATCH of its own dies of it, as any command does.
    cmpq $0, script_running(%rip)
    je 1f
    cmpq $0, %fs:handler@tpoff
    je .Lint_die
1:
    sub $16, %rsp
    mov $SYS_clock_gettime, %rax
    mov $1, %rdi                    # CLOCK_MONOTONIC
    mov %rsp, %rsi
    syscall
    imulq $1000, (%rsp), %rbp
    mov 8(%rsp), %rax
    xor %edx, %edx
    mov $1000000, %rcx
    div %rcx
    add %rax, %rbp                  # RBP = now, in ms
    add $16, %rsp
    mov %rbp, %rcx
    sub break_last(%rip), %rcx      # RCX = ms since the last press that counted

    cmpq $0, break_hold(%rip)
    jne .Lint_defer
    mov GREGS_RIP(%rbx), %rdx       # in Forth, or in C? Forth is what the
    cmp code_base(%rip), %rdx       #   compiler wrote...
    jb 1f
    cmp code_limit(%rip), %rdx
    jb .Lint_forth
1:  lea __executable_start(%rip), %rax      # ...and our own program
    cmp %rax, %rdx
    jb .Lint_defer
    lea _etext(%rip), %rax
    cmp %rax, %rdx
    jae .Lint_defer
.Lint_forth:

    mov %rbp, break_last(%rip)
    cmp $BREAK_QUICK_MS, %rcx
    jae 2f
    movq $1, break_force(%rip)
    # The interrupted code never resumes. If that was the middle of BUFFERED or
    # UNBUFFERED, out_want is still set with nothing being saved.
2:  cmpq $0, out_on(%rip)
    jne 8f
    movq $0, out_want(%rip)
8:  lea break_entry(%rip), %rax
    mov %rax, GREGS_RIP(%rbx)
    jmp .Lint_done

.Lint_defer:
    cmpq $0, break_warned(%rip)     # told once already: this one means it,
    je 6f                           #   unless it is only the key repeating
    cmp $BREAK_REPEAT_MS, %rcx
    jb .Lint_done
    jmp .Lint_die
6:  cmp $BREAK_QUICK_MS, %rcx
    jae 3f
    movq $1, break_force(%rip)
    movq $1, break_pending(%rip)
    jmp .Lint_done
3:  mov %rbp, break_last(%rip)
    cmpq $0, break_pending(%rip)
    jne 4f
    movq $1, break_pending(%rip)
    jmp .Lint_done
    # An earlier press is still waiting for C to return. It may never, and then
    # leaving is the only way out -- but that loses unsaved work, so say so
    # before doing it.
4:  movq $1, break_warned(%rip)
    mov $SYS_write, %rax
    mov $STDOUT, %rdi
    lea msg_busy(%rip), %rsi
    mov $msg_busy_len, %rdx
    syscall
    jmp .Lint_done

.Lint_prompt:
    mov GREGS_RIP(%rbx), %rcx
    lea .Lkey_window(%rip), %rax
    cmp %rax, %rcx
    jb 5f
    lea .Lkey_syscall(%rip), %rax   # SA_RESTART rewinds to the syscall itself
    cmp %rax, %rcx
    ja 5f
    lea .Lkey_break(%rip), %rax
    mov %rax, GREGS_RIP(%rbx)
    jmp .Lint_done
5:  movq $1, break_key(%rip)        # not reading yet: platform_key will see it
    jmp .Lint_done

.Lint_forward:
    mov $SYS_getpid, %rax           # the REPL is the first thread: tid == pid
    syscall
    mov %rax, %rdi
    mov %rax, %rsi
    mov $SIGINT, %rdx
    mov $SYS_tgkill, %rax
    syscall
    jmp .Lint_done

.Lint_die:
    call break_die                  # delivered when this handler returns
.Lint_done:
    pop %rbp
    pop %rbx
    ret

# End the process by SIGINT itself rather than with an exit code, so the shell
# that started it knows it was interrupted (and stops its own loop).
break_die:
    call platform_flush
    call platform_restore_term
    lea sigact(%rip), %rsi
    movq $0, (%rsi)                 # SIG_DFL
    movq $SA_RESTORER, 8(%rsi)
    movq $0, 24(%rsi)
    mov $SYS_rt_sigaction, %rax
    mov $SIGINT, %rdi
    xor %edx, %edx
    mov $8, %r10
    syscall
    mov $SYS_getpid, %rax
    syscall
    mov %rax, %rdi
    mov $SIGINT, %rsi
    mov $SYS_kill, %rax
    syscall
    ret

# platform_break_report ( -- )
# A break reached the top with nothing to catch it. Put back what a program is
# likely to have left changed on the terminal (color, hidden cursor) and say
# what happened, on a line of its own. A running script ends here instead.
.global platform_break_report
platform_break_report:
    cmpq $0, script_running(%rip)
    je 1f
    call break_die
1:  cmpq $0, pending_nl(%rip)       # nothing printed since Enter: the owed
    jne 2f                          #   newline is the fresh line we want
    mov $'\n', %rdi
    call platform_emit
2:  mov $STDOUT, %rdi
    call platform_isatty
    test %rax, %rax
    jz 3f
    lea msg_unstyle(%rip), %rsi
    mov $msg_unstyle_len, %rdx
    call platform_write             # pays an owed newline
3:  lea msg_int(%rip), %rsi
    mov $msg_int_len, %rdx
    call platform_write
    ret

# ---------- Faults ----------
# How far from the stack pointer an instruction of ours reaches: more than the
# largest frame any routine here makes.
.equ RS_REACH, 1024
# How many cells fault_in_forth looks at.
.equ RS_LOOK, 4096

# fault_in_forth ( RAX=address RBX=ucontext R8=top of the return stack -- R9 )
# R9 = 1 if the code that faulted is Forth, 0 if it is C. Keeps RAX and R8.
#
# Mostly the program counter says so. It does not when the fault is a jump to a
# bad address: then it IS that address, and what is asked is who jumped. A call,
# or EXECUTE, which ends in a jump, left the return address on the stack. A
# return took a cell that was no return address (`: t 5 >r ;`, or EXIT out of a
# DO loop), and there may be more of those. So: skip what is the address of
# nothing, or of the return stack itself, and look at the first cell that is
# something else.
fault_in_forth:
    push %rax
    push %r14
    mov GREGS_RIP(%rbx), %rdx
    cmp code_base(%rip), %rdx       # what the compiler wrote?
    jb 1f
    cmp code_limit(%rip), %rdx
    jb .Lfif_yes
1:  lea __executable_start(%rip), %rcx  # our own program?
    cmp %rcx, %rdx
    jb 2f
    lea _etext(%rip), %rcx
    cmp %rcx, %rdx
    jb .Lfif_yes
2:  cmp %rax, %rdx                  # a jump?
    je 3f
    shr $47, %rdx                   # an address the CPU cannot have gets here
    jz .Lfif_no                     #   with no fault address
3:  mov GREGS_RSP(%rbx), %r14
    mov $RS_LOOK, %r9d
4:  cmp %r8, %r14                   # nothing up to the top: not C, which would
    jae .Lfif_yes                   #   have (ccall) above it
    mov (%r14), %rsi
    lea __executable_start(%rip), %rcx  # ours, code or data
    cmp %rcx, %rsi
    jb 5f
    lea _end(%rip), %rcx
    cmp %rcx, %rsi
    jb .Lfif_yes
    # Is there anything at RSI? The kernel reads 8 bytes there and says so. They
    # name signals to block, and here every one is blocked already. For a 0 it
    # would read nothing, and call that fine.
5:  test %rsi, %rsi
    jz 7f
    cmp GREGS_RSP(%rbx), %rsi
    jb 8f
    cmp %r8, %rsi
    jbe 7f
8:  mov %rsi, %rdx                  # nor the frame pointer glibc started a
    sub %fs:thread_csp@tpoff, %rdx  #   worker with, just above there (0 here
    cmp $4096, %rdx                 #   on the REPL thread)
    jb 7f
    xor %edi, %edi                  # SIG_BLOCK
    xor %edx, %edx
    mov $8, %r10
    mov $SYS_rt_sigprocmask, %eax
    syscall
    test %rax, %rax
    jz .Lfif_no                     # somebody else's: C
7:  add $8, %r14
    dec %r9d
    jnz 4b
.Lfif_no:
    xor %r9d, %r9d
    jmp 6f
.Lfif_yes:
    mov $1, %r9d
6:  pop %r14
    pop %rax
    ret

# The handler for SIGSEGV and SIGBUS
# Called with: RDI = signum, RSI = siginfo_t*, RDX = ucontext_t*
#
# It runs on the alternate stack, with every signal blocked. It sorts the fault,
# says what it was, and goes back to the prompt, or in a worker ends the thread.
# What it does not know, or may not unwind, gets the default action.
sigsegv_handler:
    push %rbx
    push %rbp
    push %r14
    mov %rdx, %rbx              # RBX = ucontext (save before syscalls clobber RDX)
    mov %rdi, %rbp              # RBP = signal

    cmpl $0, SI_CODE(%rsi)      # not a fault: another program sent it
    jle .Lsig_unknown
    mov SI_ADDR(%rsi), %rax     # RAX = faulting address

    # Whose stacks? R8 = the top of this thread's return stack.
    cmpq $0, %fs:is_repl@tpoff
    je 1f
    cmpq $0, fault_busy(%rip)   # the prompt itself faults: do not go back there
    jne .Lsig_unknown
    mov rp0(%rip), %r8
    jmp 2f
1:  mov %fs:thread_ctx@tpoff, %r8
    test %r8, %r8               # a thread of a C library's
    jz .Lsig_unknown
    mov 16(%r8), %r8            # ctx.return-stack top
2:  call fault_in_forth         # R9

    # The return stack. All of it that exists can be written, and the kernel
    # makes the REPL's longer as it is used. So a fault beside the stack
    # pointer means there is no more to be had, wherever the end may be. Above
    # the top it is the other end, a return stack popped too far. In a worker
    # the pages at both ends guard another stack too, so this comes first.
    test %r9d, %r9d
    jz 3f
    cmp GREGS_RIP(%rbx), %rax   # not if it was a jump there
    je 3f
    mov %rax, %rdx
    sub GREGS_RSP(%rbx), %rdx
    add $RS_REACH, %rdx
    cmp $(2*RS_REACH), %rdx
    jae 3f
    cmp %r8, %rax
    jae .Lsig_badaddr
    jmp .Lsig_rsover

    # The guard pages of the data stack, then the locals stack: a page above
    # where it starts, and a page below its end. The locals stack's are named
    # separately so a report says which stack went, rather than sending someone
    # to look at the wrong one -- the whole lesson of the control-flow closer
    # errors. On the REPL thread these count even if C ran into them.
3:  mov %r9, %rdx
    or %fs:is_repl@tpoff, %rdx
    jz .Lsig_unknown
    mov %rax, %rdx
    sub %fs:sp0@tpoff, %rdx
    cmp $PAGE_SIZE, %rdx
    jb .Lsig_underflow
    add $(DATA_STACK_SIZE + PAGE_SIZE), %rdx
    cmp $PAGE_SIZE, %rdx
    jb .Lsig_overflow
    mov %rax, %rdx
    sub %fs:lp0@tpoff, %rdx
    cmp $PAGE_SIZE, %rdx
    jb .Lsig_lunderflow
    add $(LOCALS_STACK_SIZE + PAGE_SIZE), %rdx
    cmp $PAGE_SIZE, %rdx
    jb .Lsig_loverflow

    test %r9d, %r9d
    jnz .Lsig_badaddr
    # C code. It may hold a lock or be halfway through an update, so there is
    # no going on without it.

.Lsig_unknown:
    # Not ours to recover — re-raise with the default action
    call platform_flush         # the last thing it printed may say why
    # Reset handler to SIG_DFL (0) and re-raise
    lea sigact(%rip), %rsi
    movq $0, (%rsi)             # handler = SIG_DFL
    movq $0, 8(%rsi)            # flags = 0
    mov $SYS_rt_sigaction, %rax
    mov %rbp, %rdi
    xor %edx, %edx
    mov $8, %r10
    syscall
    # Return from handler — the faulting instruction re-executes,
    # this time with default handler → crash with core dump
    jmp .Lsig_done

    # What happened, and the code JOIN gives if it was in a worker: the one
    # Forth 2012 has for it.
.Lsig_underflow:
    lea msg_underflow(%rip), %rsi
    mov $msg_underflow_len, %edx
    mov $-4, %r14
    jmp .Lsig_report
.Lsig_overflow:
    lea msg_overflow(%rip), %rsi
    mov $msg_overflow_len, %edx
    mov $-3, %r14
    jmp .Lsig_report
.Lsig_lunderflow:
    # LP went back above lp0: a frame was torn down that was never set up. That
    # is an engine bug, not a program one, so say so rather than implying the
    # user did something -- there is no Forth code that can cause it.
    lea msg_lunderflow(%rip), %rsi
    mov $msg_lunderflow_len, %edx
    mov $-4, %r14
    jmp .Lsig_report
.Lsig_loverflow:
    lea msg_loverflow(%rip), %rsi
    mov $msg_loverflow_len, %edx
    mov $-3, %r14
    jmp .Lsig_report
.Lsig_rsover:
    lea msg_rsover(%rip), %rsi
    mov $msg_rsover_len, %edx
    mov $-5, %r14
    jmp .Lsig_report
.Lsig_badaddr:
    lea msg_badaddr(%rip), %rsi
    mov $msg_badaddr_len, %edx
    mov $-9, %r14

.Lsig_report:
    # The message goes out with a raw syscall rather than platform_write, so it
    # must pay the owed newline itself or it lands on the command line
    # (`> dropstack underflow`). Safe from a signal handler: pay_and_flush only
    # touches globals and write(2), and leaves RBX and R14 alone.
    push %rsi
    push %rdx
    call pay_and_flush
    pop %rdx
    pop %rsi
    mov $SYS_write, %rax
    mov $STDOUT, %rdi
    syscall
    cmpq $0, %fs:is_repl@tpoff
    jne .Lsig_recover

    # A worker: go on in the trampoline, where a word that is done or has
    # thrown goes on. Its context is forgotten here, so a fault on the way out
    # finds none and is not caught again.
    mov %fs:thread_ctx@tpoff, %rax
    mov %rax, GREGS_RDI(%rbx)
    movq $0, %fs:thread_ctx@tpoff
    mov %r14, GREGS_RAX(%rbx)
    mov %fs:thread_csp@tpoff, %rax
    mov %rax, GREGS_RSP(%rbx)
    lea forth_thread_done(%rip), %rax
    mov %rax, GREGS_RIP(%rbx)
    jmp .Lsig_done

.Lsig_recover:
    # Modify ucontext registers to resume at repl_loop with clean state
    # RBX = ucontext_t* (saved at handler entry)
    movq $1, fault_busy(%rip)
    lea repl_loop(%rip), %rax
    mov %rax, GREGS_RIP(%rbx)           # RIP = repl_loop

    mov rp0(%rip), %rax
    mov %rax, GREGS_RSP(%rbx)           # RSP = rp0

    mov %fs:sp0@tpoff, %rax
    mov %rax, GREGS_R15(%rbx)           # R15 = sp0 (DSP = empty)

    # LP back to empty. This is one of the eight reset paths, and the awkward
    # one: recovery here happens by REWRITING the ucontext, not by executing a
    # reset, which is why grepping for the usual `rp0(%rip), %rsp` idiom does
    # not find it. LP lives in TLS rather than a register, so the handler can
    # store to it directly -- no ucontext edit needed, but it does have to be
    # remembered. A leaked frame is silent until the locals stack overflows,
    # much later, in unrelated code.
    mov %fs:lp0@tpoff, %rax
    mov %rax, %fs:lp@tpoff

    # Always restore the dictionary — a fault during forth_colon may
    # have partially modified R12/R13 before STATE was set to compiling.
    movq $0, state(%rip)
    movq $0, locals_count(%rip)         # the names die with the definition
    movq $0, in_load(%rip)              # and any abandoned loader frame
    movq $0, source_id(%rip)            # and its SOURCE-ID, or EVALUATE's
    call dict_anchor_restore            # R12 and R13 here, and what is in memory
    call drop_partial_header            # begun on an earlier line, it goes too
    mov %r12, GREGS_R12(%rbx)           # R12 = saved LATEST
    mov %r13, GREGS_R13(%rbx)           # R13 = saved code pointer

.Lsig_done:
    # Return from signal handler — kernel restores modified ucontext
    pop %r14
    pop %rbp
    pop %rbx
    ret

# ---------- Signal Handler Messages ----------
.section .rodata
msg_unstyle:    .ascii "\033[0m\033[?25h"
.equ msg_unstyle_len, . - msg_unstyle
msg_int:        .ascii "interrupted\n"
.equ msg_int_len, . - msg_int
msg_busy:       .ascii "\nstill busy -- Ctrl-C again quits BasicForth, unsaved work is lost\n"
.equ msg_busy_len, . - msg_busy
msg_underflow:  .ascii "stack underflow\n"
.equ msg_underflow_len, . - msg_underflow
msg_overflow:   .ascii "stack overflow\n"
.equ msg_overflow_len, . - msg_overflow
msg_loverflow:  .ascii "locals stack overflow\n"
.equ msg_loverflow_len, . - msg_loverflow
msg_lunderflow: .ascii "locals stack underflow (engine bug -- please report)\n"
.equ msg_lunderflow_len, . - msg_lunderflow
msg_rsover:     .ascii "return stack overflow\n"
.equ msg_rsover_len, . - msg_rsover
msg_badaddr:    .ascii "invalid memory address\n"
.equ msg_badaddr_len, . - msg_badaddr
msg_guard_fail: .ascii "fatal: guard page setup failed\n"
.equ msg_guard_fail_len, . - msg_guard_fail

# ---------- Terminal Data ----------
.bss
.align 4
orig_termios:
    .space TERMIOS_SIZE
raw_termios:
    .space TERMIOS_SIZE
isatty_termios:
    .space TERMIOS_SIZE
# Non-zero once platform_raw_mode has actually switched the terminal to raw,
# so platform_restore_term knows whether it has anything to restore.
term_is_raw:
    .space 8

# Kernel sigaction struct (152 bytes)
.align 8
sigact:
    .space 152

# Ctrl-C state private to this file (the rest is in core.s)
.global break_last
break_last:                         # when the last press counted, in ms
    .space 8
.global break_key
break_key:                          # a press at the prompt, not yet read
    .space 8
# Set when a fault goes back to the prompt, cleared when the prompt has read a
# line. A fault in between is one the prompt runs into by itself.
.global fault_busy
fault_busy:
    .space 8
.balign 16
alt_stack:
    .space ALT_STACK_SIZE
in_child:                           # a child process has the terminal
    .space 8

# File I/O scratch buffers
.align 8
path_scratch:
    .space 256
path_scratch2:
    .space 256
stat_buf:
    .space 144

# ---------- File I/O ----------
# Internal platform routines for INCLUDED.

.equ SYS_close,   3
.equ SYS_fstat,   5
.equ SYS_lseek,   8
.equ SYS_mmap,    9
.equ SYS_munmap,  11
.equ SYS_getcwd,  79
.equ SYS_chdir,   80
.equ SYS_openat,  257
.equ SYS_unlinkat, 263
.equ SYS_renameat, 264
.equ SYS_readlinkat, 267
.equ SYS_faccessat, 269
.equ SYS_newfstatat, 262

.equ AT_FDCWD,    -100
.equ X_OK,        1         # faccessat: test for execute permission
.equ O_RDONLY,    0
.equ O_WRONLY,    1
.equ O_RDWR,      2
.equ O_CREAT,     64        # 0100 octal
.equ O_TRUNC,     512       # 01000 octal
.equ CREATE_MODE, 438       # 0666 octal
.equ PROT_READ,   1
.equ PROT_WRITE,  2
.equ MAP_PRIVATE, 2
.equ MAP_SHARED,  1
.equ MAP_ANONYMOUS, 0x20

# st_size is at offset 48 in struct stat (x86-64)
.equ STAT_ST_SIZE, 48
.equ STAT_ST_MODE, 24       # x86-64 struct stat: st_mode follows st_nlink
.equ S_IFMT,       0xF000
.equ S_IFREG,      0x8000

.text

.section .rodata
.balign 8

# The one path platform_self_exe reads. Linux-specific by nature, which is why
# it lives below the platform boundary rather than in main.s: another OS answers
# the same question a different way, and only this file should know how.
proc_self_exe: .asciz "/proc/self/exe"

# fam → native open(2) flags. fam is the backend-neutral file-access enum
# (0=read 1=write 2=read/write — see Platform_Layer.md); only the platform
# layer turns it into OS flag bits. Identity on Linux, but the translation
# is explicit so the decision lives below the boundary.
fam_flags: .quad O_RDONLY, O_WRONLY, O_RDWR
.text

# .Lopen_at ( RSI=path RDX=len R8=native flags R9=mode -- RAX=fd )
# Internal: copies path to scratch buffer, null-terminates, openat()s with
# the given NATIVE flags and mode. Returns fd (>=0) or negative errno.
# R8/R9 survive the path copy (rep movsb only touches RDI/RSI/RCX).
.Lopen_at:
    # Copy path to scratch buffer and null-terminate
    lea path_scratch(%rip), %rdi
    mov %rdx, %rcx              # count = len
    cmp $255, %rcx              # clamp to buffer size - 1
    jbe .Lopen_copy
    mov $255, %rcx
.Lopen_copy:
    cld
    rep movsb
    movb $0, (%rdi)             # null terminate

    # openat(AT_FDCWD, path, flags, mode)
    mov $SYS_openat, %rax
    mov $AT_FDCWD, %rdi
    lea path_scratch(%rip), %rsi
    mov %r8, %rdx              # flags
    mov %r9, %r10             # mode
    syscall
    # Handed descriptor 1? Then C code closed stdout (platform_close_file ends
    # the saving), and anything saved since was printed to nowhere. It must not
    # turn up in this file.
    cmp $STDOUT, %rax
    jne 1f
    cmpq $0, %fs:is_repl@tpoff
    je 1f
    movq $0, out_len(%rip)      # out_len and out_pos together
1:  ret

# platform_open_file_mode ( RSI=path RDX=len R8=fam -- RAX=fd )
# Open an existing file by abstract fam. Out-of-range fam fails like a
# failed open, with -EINVAL.
.global platform_open_file_mode
platform_open_file_mode:
    cmp $2, %r8
    ja .Lfam_bad
    mov fam_flags(,%r8,8), %r8  # translate fam → native flags
    xor %r9d, %r9d              # mode unused for plain open
    jmp .Lopen_at
.Lfam_bad:
    mov $-22, %rax              # -EINVAL
    ret

# platform_open_file ( RSI=path RDX=len -- RAX=fd )
# Thin wrapper: open existing file read-only (used by INCLUDED).
.global platform_open_file
platform_open_file:
    xor %r8d, %r8d             # native flags = O_RDONLY
    xor %r9d, %r9d             # mode = 0
    jmp .Lopen_at

# platform_create_file ( RSI=path RDX=len R8=fam -- RAX=fd )
# Create or truncate a file: translated fam | O_CREAT | O_TRUNC, mode 0666.
.global platform_create_file
platform_create_file:
    cmp $2, %r8
    ja .Lfam_bad
    mov fam_flags(,%r8,8), %r8  # translate fam → native flags
    or $(O_CREAT | O_TRUNC), %r8
    mov $CREATE_MODE, %r9
    jmp .Lopen_at

# platform_rename ( RDI=old RSI=old_len RDX=new RCX=new_len -- RAX=0 or -errno )
# Copies both paths into null-terminated scratch buffers, then renameat() —
# an atomic replace, so it can't half-write the destination.
.global platform_rename
platform_rename:
    push %rdx                   # save new ptr
    push %rcx                   # save new len
    # copy old (RDI) → path_scratch, clamped to 255
    mov %rsi, %rcx              # count = old_len
    cmp $255, %rcx
    jbe .Lren_c1
    mov $255, %rcx
.Lren_c1:
    mov %rdi, %rsi             # src = old
    lea path_scratch(%rip), %rdi
    cld
    rep movsb
    movb $0, (%rdi)            # null terminate
    # copy new → path_scratch2
    pop %rcx                   # new len
    pop %rsi                   # new ptr
    cmp $255, %rcx
    jbe .Lren_c2
    mov $255, %rcx
.Lren_c2:
    lea path_scratch2(%rip), %rdi
    rep movsb
    movb $0, (%rdi)
    # renameat(AT_FDCWD, path_scratch, AT_FDCWD, path_scratch2)
    mov $SYS_renameat, %rax
    mov $AT_FDCWD, %rdi
    lea path_scratch(%rip), %rsi
    mov $AT_FDCWD, %rdx
    lea path_scratch2(%rip), %r10
    syscall
    ret

# platform_delete ( RDI=path RSI=len -- RAX=0 or -errno )
# Remove a file's name with unlinkat(). A path too long for the scratch buffer
# is refused, not clamped as the opens do: a clamped path names another file,
# and this call would remove it. A directory answers -EISDIR.
.global platform_delete
platform_delete:
    cmp $255, %rsi
    ja .Ldel_long
    mov %rsi, %rcx              # count = len
    mov %rdi, %rsi              # src = path
    lea path_scratch(%rip), %rdi
    cld
    rep movsb
    movb $0, (%rdi)             # null terminate
    # unlinkat(AT_FDCWD, path_scratch, 0)
    mov $SYS_unlinkat, %rax
    mov $AT_FDCWD, %rdi
    lea path_scratch(%rip), %rsi
    xor %edx, %edx
    syscall
    ret
.Ldel_long:
    mov $-36, %rax              # -ENAMETOOLONG
    ret

# platform_seek ( RDI=fd RSI=offset -- RAX=new offset or -errno )
# Set the read/write position, counted in bytes from the start of the file.
.global platform_seek
platform_seek:
    call flush_if_stdout
    xor %edx, %edx              # whence = SEEK_SET
    mov $SYS_lseek, %rax
    syscall
    ret

# platform_system ( RDI=NUL-terminated command string -- RAX=status )
# Run "/bin/sh -c <cmd>", wait for it, and return the child's exit status
# (0-255), or -1 on a fork/exec failure. Restores the terminal to cooked mode
# around the child so a full-screen program (an editor) starts from a clean
# state; the next interactive read re-enters raw mode lazily. environ is passed
# through so $EDITOR/$PATH/$TERM reach the child (start_envp, saved in main.s).
.global platform_system
platform_system:
    push %rbx
    movq $1, in_child(%rip)         # Ctrl-C belongs to the child until it ends
    mov %rdi, %rbx                  # save cmd ptr (callee-saved across restore_term)
    # The child writes to fd 1 itself, so none of our write paths run and the
    # owed newline would never be paid -- its first line would land on the
    # command line. Settle it before handing the terminal over.
    call pay_and_flush
    call platform_restore_term      # terminal → cooked for the child
    # build argv = ["/bin/sh", "-c", cmd, NULL]
    lea sh_path(%rip), %rax
    mov %rax, spawn_argv+0(%rip)
    lea sh_dashc(%rip), %rax
    mov %rax, spawn_argv+8(%rip)
    mov %rbx, spawn_argv+16(%rip)
    movq $0, spawn_argv+24(%rip)
    mov $SYS_fork, %rax
    syscall
    test %rax, %rax
    js .Lsys_fail                   # fork failed
    jnz .Lsys_parent                # RAX = child pid → parent
    # ---- child ----
    lea sh_path(%rip), %rdi
    lea spawn_argv(%rip), %rsi
    mov start_envp(%rip), %rdx
    mov $SYS_execve, %rax
    syscall
    mov $127, %rdi                  # execve returned → _exit(127)
    mov $SYS_exit_group, %rax
    syscall
    # ---- parent ----
.Lsys_parent:
    mov %rax, %rdi                  # pid
    lea sys_wstatus(%rip), %rsi     # &status
    xor %edx, %edx                  # options = 0
    xor %r10, %r10                  # rusage = NULL
    mov $SYS_wait4, %rax
    syscall
    movl sys_wstatus(%rip), %eax    # WEXITSTATUS: (status >> 8) & 0xff
    sarl $8, %eax
    movzbl %al, %eax
    movq $0, in_child(%rip)
    pop %rbx
    ret
.Lsys_fail:
    mov $-1, %rax
    movq $0, in_child(%rip)
    pop %rbx
    ret

# An fd→pid table lets several pipes be open at once; pclose looks up which
# child to reap by fd. PIPE_MAX concurrent pipes is plenty for a REPL.
.equ PIPE_MAX, 8

.section .rodata
sh_path:   .asciz "/bin/sh"
sh_dashc:  .asciz "-c"
.bss
.balign 8
spawn_argv:   .space 32           # ["/bin/sh","-c",cmd,NULL]
sys_wstatus:  .space 8            # wait4 status word
pipe_fds:     .space 8            # int[2] filled by pipe2
pipe_tab:     .space PIPE_MAX*16  # (fd, pid) pairs; pid == 0 → slot free
.text

# ---------- PROCESS ENVIRONMENT ----------
# platform_getenv ( RDI=name, RSI=namelen -- RAX=value, RDX=valuelen )
# Look a variable up in the environment this process started with. RAX=0 and
# RDX=0 when it is not set.
#
# The value is a pointer INTO the environment block, not a copy: those strings
# sit in the initial process stack and live as long as the process, so there is
# nothing to own and nothing to free. platform_system already hands the same
# block to execve, and the HOME pointer kept for `cd ~` is the same kind of
# borrow.
#
# A name must match up to a following '=' — comparing the prefix alone would
# make "PATH" match "PATHOLOGICAL=1". An empty name matches nothing rather
# than matching an entry that begins with '=', which some systems do produce.
.global platform_getenv
platform_getenv:
    test %rsi, %rsi
    jz .Lgenv_none                  # empty name: never a match
    mov start_envp(%rip), %r8
    test %r8, %r8
    jz .Lgenv_none                  # no environment at all
.Lgenv_loop:
    mov (%r8), %r9                  # R9 = envp[i]
    test %r9, %r9
    jz .Lgenv_none                  # NULL terminates envp
    xor %ecx, %ecx                  # RCX = offset into the name
.Lgenv_cmp:
    cmp %rsi, %rcx
    je .Lgenv_eq                    # whole name matched — need '=' next
    movzbl (%r9,%rcx), %eax
    cmpb (%rdi,%rcx), %al
    jne .Lgenv_next                 # differs (an entry's NUL never matches)
    inc %rcx
    jmp .Lgenv_cmp
.Lgenv_eq:
    cmpb $'=', (%r9,%rcx)
    jne .Lgenv_next                 # a longer name that merely starts the same
    lea 1(%r9,%rcx), %rax           # value begins past the '='
    xor %edx, %edx
.Lgenv_strlen:
    cmpb $0, (%rax,%rdx)
    je .Lgenv_done
    inc %rdx
    jmp .Lgenv_strlen
.Lgenv_done:
    ret
.Lgenv_next:
    add $8, %r8
    jmp .Lgenv_loop
.Lgenv_none:
    xor %eax, %eax
    xor %edx, %edx
    ret

# ---------- KERNEL ENTROPY ----------
# platform_random ( -- RAX=value, RDX=ior )
# One 64-bit value from the kernel's CSPRNG. RDX=0 on success; non-zero means
# nothing was produced and RAX is meaningless.
#
# GRND_NONBLOCK: before the pool is initialized (very early boot) getrandom
# would otherwise BLOCK, and hanging at startup is worse than a weaker seed.
# EAGAIN comes back instead and the caller falls back to the clock. An old
# kernel without the call (pre-3.17) returns -ENOSYS through the same path.
#
# A short read is a failure too, not a partial success: seeding from 3 bytes
# of entropy and 5 bytes of stack garbage would look like it worked.
.global platform_random
platform_random:
    sub $16, %rsp
    mov %rsp, %rdi                  # buf
    mov $8, %esi                    # count
    mov $GRND_NONBLOCK, %edx        # flags
    mov $SYS_getrandom, %eax
    syscall
    cmp $8, %rax                    # anything but all 8 bytes is a failure
    jne .Lrand_fail
    mov (%rsp), %rax
    xor %edx, %edx
    add $16, %rsp
    ret
.Lrand_fail:
    xor %eax, %eax
    mov $1, %edx
    add $16, %rsp
    ret

# ---------- PIPES (popen / pclose) ----------

# platform_popen ( RDI=NUL-terminated command, RSI=fam -- RAX=fd or -errno )
# Run "/bin/sh -c <cmd>" with one end of a pipe replacing the child's stdout
# (fam=R/O 0: we read what it prints) or stdin (fam=W/O 1: we write what it
# reads). The returned fd is an ordinary fileid — platform_read_file /
# platform_write_fd accept it unchanged. Any other fam → -EINVAL (R/W is
# refused: one process blocking on both pipe directions is a deadlock trap).
# Close with platform_pclose, which also reaps the child. Restores cooked
# terminal mode around the spawn like platform_system; raw mode re-enters
# lazily on the next interactive read.
.global platform_popen
platform_popen:
    # Held: R12/R13 are borrowed below, and stopping between the fork and the
    # table entry would lose track of the child.
    movq $1, break_hold(%rip)
    push %rbx
    push %r12
    push %r13
    mov %rdi, %rbx                  # cmd ptr
    mov %rsi, %r12                  # fam
    cmp $1, %r12
    ja .Lpo_einval                  # fam must be R/O (0) or W/O (1)
    # claim a free table slot (pid == 0) before doing anything visible
    lea pipe_tab(%rip), %r13
    xor %ecx, %ecx
.Lpo_slot:
    cmpq $0, 8(%r13)
    je .Lpo_have_slot
    add $16, %r13
    inc %ecx
    cmp $PIPE_MAX, %ecx
    jb .Lpo_slot
    mov $-24, %rax                  # -EMFILE: all pipe slots busy
    jmp .Lpo_ret
.Lpo_have_slot:
    # Both directions pay. A W/O child keeps the terminal for its stdout, and
    # an R/O child -- whose stdout is the pipe -- still inherits STDERR, so it
    # can dirty the line too: `s" ls /nope" r/o open-pipe` otherwise prints the
    # error straight onto the command line.
    # The cost is one newline on a line that captures silently, and pending_nl
    # is set once per input line, so it is one line break at worst -- the same
    # price any line pays for producing output. Mashed-up error text is worse.
    call pay_and_flush
    call platform_restore_term      # terminal → cooked for the child
    lea pipe_fds(%rip), %rdi
    xor %esi, %esi                  # flags = 0
    mov $SYS_pipe2, %rax
    syscall
    test %rax, %rax
    js .Lpo_ret                     # pipe2 failed → -errno
    # build argv = ["/bin/sh", "-c", cmd, NULL]
    lea sh_path(%rip), %rax
    mov %rax, spawn_argv+0(%rip)
    lea sh_dashc(%rip), %rax
    mov %rax, spawn_argv+8(%rip)
    mov %rbx, spawn_argv+16(%rip)
    movq $0, spawn_argv+24(%rip)
    mov $SYS_fork, %rax
    syscall
    test %rax, %rax
    js .Lpo_fork_err
    jnz .Lpo_parent
    # ---- child ----
    # wire the pipe over stdout (fam=0) or stdin (fam=1), shed both raw ends
    movl pipe_fds+4(%rip), %edi     # write end
    mov $STDOUT, %esi
    test %r12, %r12
    jz .Lpo_dup
    movl pipe_fds(%rip), %edi       # read end
    mov $STDIN, %esi
.Lpo_dup:
    xor %edx, %edx                  # flags = 0
    mov $SYS_dup3, %rax
    syscall
    movl pipe_fds(%rip), %edi
    mov $SYS_close, %rax
    syscall
    movl pipe_fds+4(%rip), %edi
    mov $SYS_close, %rax
    syscall
    lea sh_path(%rip), %rdi
    lea spawn_argv(%rip), %rsi
    mov start_envp(%rip), %rdx
    mov $SYS_execve, %rax
    syscall
    mov $127, %rdi                  # execve returned → _exit(127)
    mov $SYS_exit_group, %rax
    syscall
    # ---- parent ----
.Lpo_parent:
    mov %rax, 8(%r13)               # record child pid → slot claimed
    test %r12, %r12
    jz .Lpo_keep_read
    movl pipe_fds+4(%rip), %eax     # keep write end (feed child's stdin)
    movl pipe_fds(%rip), %edi       # close read end
    jmp .Lpo_close_other
.Lpo_keep_read:
    movl pipe_fds(%rip), %eax       # keep read end (child's stdout)
    movl pipe_fds+4(%rip), %edi     # close write end
.Lpo_close_other:
    mov %rax, (%r13)                # record our fd
    mov $SYS_close, %rax
    syscall
    mov (%r13), %rax                # return the fd
    jmp .Lpo_ret
.Lpo_fork_err:
    mov %rax, %r12                  # keep -errno across the cleanup closes
    movl pipe_fds(%rip), %edi
    mov $SYS_close, %rax
    syscall
    movl pipe_fds+4(%rip), %edi
    mov $SYS_close, %rax
    syscall
    mov %r12, %rax
    jmp .Lpo_ret
.Lpo_einval:
    mov $-22, %rax                  # -EINVAL: fam out of range
.Lpo_ret:
    pop %r13
    pop %r12
    pop %rbx
    movq $0, break_hold(%rip)
    ret                             # a press noted here waits: the caller needs
                                    #   the fd to close the pipe

# platform_pclose ( RDI=fd -- RAX=exit status or -errno )
# Close our end of the pipe (a W/O child sees EOF on its stdin), reap the
# child with wait4, and return its exit status (0-255). An fd that did not
# come from platform_popen returns -EBADF; close-file would close the fd but
# leak a zombie child, which is why the Forth layer documents close-pipe as
# the only correct way to finish a pipe.
.global platform_pclose
platform_pclose:
    call platform_flush             # the child may print as it finishes
    movq $1, break_hold(%rip)       # the child must be reaped once begun
    push %rbx
    mov %rdi, %rbx                  # fd
    lea pipe_tab(%rip), %r10
    xor %ecx, %ecx
.Lpc_find:
    cmpq $0, 8(%r10)                # slot in use?
    je .Lpc_next
    cmp %rbx, (%r10)
    je .Lpc_found
.Lpc_next:
    add $16, %r10
    inc %ecx
    cmp $PIPE_MAX, %ecx
    jb .Lpc_find
    mov $-9, %rax                   # -EBADF: not a live popen fd
    jmp .Lpc_ret
.Lpc_found:
    mov %rbx, %rdi
    push %r10
    call platform_close_file        # close before waiting: child sees EOF.
    pop %r10                        #   Through there, as the pipe can have
    cmp $-EBUSY, %rax               #   been given stdout's number
    je .Lpc_ret
    mov 8(%r10), %rdi               # child pid
    movq $0, 8(%r10)                # free the slot
    lea sys_wstatus(%rip), %rsi
    xor %edx, %edx                  # options = 0
    xor %r10, %r10                  # rusage = NULL
    mov $SYS_wait4, %rax
    syscall
    test %rax, %rax
    js .Lpc_ret                     # wait4 failed → -errno
    movl sys_wstatus(%rip), %eax    # WEXITSTATUS: (status >> 8) & 0xff
    sarl $8, %eax
    movzbl %al, %eax
.Lpc_ret:
    pop %rbx
    movq $0, break_hold(%rip)
    ret

# platform_fstat ( RDI=fd -- RAX=size )
# Returns file size via fstat, or a negative errno if the fstat syscall fails.
.global platform_fstat
platform_fstat:
    call flush_if_stdout
    mov $SYS_fstat, %rax
    # RDI already = fd
    lea stat_buf(%rip), %rsi
    syscall
    test %rax, %rax
    js .Lfstat_done            # syscall failed → return -errno (already in RAX)
    # Extract st_size
    mov stat_buf+STAT_ST_SIZE(%rip), %rax
.Lfstat_done:
    ret

# platform_getcwd ( RDI=buf RSI=size -- RAX=n )
# Raw getcwd: fills buf with the absolute current working directory
# (NUL-terminated). Returns the number of bytes written including the NUL, or a
# negative errno on failure.
.global platform_getcwd
platform_getcwd:
    mov $SYS_getcwd, %rax
    syscall
    ret

# platform_self_exe ( RDI=buf RSI=cap -- RAX=len or -errno )
# The absolute path of the running binary, read from /proc/self/exe. The
# result is NOT NUL-terminated -- readlink never terminates -- so the caller
# keeps the length. A truncated answer is indistinguishable from an exact fit,
# which is why the caller passes a buffer far larger than any real path.
#
# This is what lets an INSTALLED binary find core.fs and the docs without any
# environment: the install prefix is two directories above this path. Deriving
# it beats recording it at build time -- the tree stays relocatable, and the
# binary the suites test is byte-for-byte the one that gets installed.
#
# readlinkat, not readlink: ARM64 has no plain readlink syscall, so the `at`
# form is the one spelling that exists on both architectures.
#
# qemu-user answers with the GUEST binary's path rather than qemu's own
# (verified 2026-08-17), so the ARM64 suites exercise the same derivation the
# board does instead of silently taking a different branch.
.global platform_self_exe
platform_self_exe:
    mov %rsi, %r10              # bufsiz
    mov %rdi, %rdx              # buf
    lea proc_self_exe(%rip), %rsi
    mov $AT_FDCWD, %rdi
    mov $SYS_readlinkat, %rax
    syscall
    ret

# platform_chdir ( RDI=path -- RAX=0 or -errno )
# Raw chdir: path is a NUL-terminated absolute or relative directory path.
.global platform_chdir
platform_chdir:
    mov $SYS_chdir, %rax
    syscall
    ret

# platform_exec_q ( RDI=path -- RAX=0 if runnable, else nonzero )
# "Is there a command here?" — two questions, because either alone answers
# wrongly:
#   faccessat(X_OK)  can THIS process execute it (ownership, ACLs, mount
#                    flags), which mode bits alone cannot tell you. It tests
#                    the REAL uid, exactly as a shell's PATH search does.
#   newfstatat       is it a regular FILE. X_OK on a directory means
#                    "searchable", so /bin passes X_OK and `needs-cmd bin`
#                    would find a directory and report a command.
# Both follow symlinks, so a dangling link fails at the stat.
.global platform_exec_q
platform_exec_q:
    push %rbx
    mov %rdi, %rbx                  # keep pathname across both syscalls
    mov %rdi, %rsi                  # pathname
    mov $AT_FDCWD, %rdi
    mov $X_OK, %rdx
    mov $SYS_faccessat, %rax
    syscall
    test %rax, %rax
    jnz .Lexq_ret                   # not executable → -errno
    mov $AT_FDCWD, %rdi
    mov %rbx, %rsi
    lea stat_buf(%rip), %rdx
    xor %r10d, %r10d                # flags = 0 (follow symlinks)
    mov $SYS_newfstatat, %rax
    syscall
    test %rax, %rax
    jnz .Lexq_ret                   # stat failed → -errno
    movl stat_buf+STAT_ST_MODE(%rip), %eax
    and $S_IFMT, %eax
    cmp $S_IFREG, %eax
    je .Lexq_yes
    mov $1, %rax                    # executable, but not a regular file
    jmp .Lexq_ret
.Lexq_yes:
    xor %eax, %eax
.Lexq_ret:
    pop %rbx
    ret

# platform_mmap_file ( RDI=fd RSI=size -- RAX=addr )
# Maps file with PROT_READ, MAP_PRIVATE.
.global platform_mmap_file
platform_mmap_file:
    # NB: do not touch %rbx — it is callee-saved and forth_included holds the fd
    # there across this call. size already arrives in %rsi (= mmap arg2/length).
    mov %rdi, %r8               # arg5 = fd (save before clobbering %rdi)
    mov $SYS_mmap, %rax
    xor %edi, %edi              # arg1 = addr = NULL
    mov $PROT_READ, %edx        # arg3 = prot
    mov $MAP_PRIVATE, %r10d     # arg4 = flags
    xor %r9d, %r9d              # arg6 = offset = 0
    syscall
    ret

# platform_ioctl ( RDI=fd RSI=request RDX=argp -- RAX=ret )
# Generic ioctl passthrough. Returns the kernel result (0/positive on success,
# negative errno on failure). The gateway for direct device control from Forth
# (GPIO/I2C/evdev, and any other device node).
.global platform_ioctl
platform_ioctl:
    mov $SYS_ioctl, %rax
    syscall
    ret

# platform_mmap_dev ( RDI=fd RSI=size RDX=offset -- RAX=addr )
# Shared read/write mapping of a device fd at a byte offset (e.g. a mappable
# frame/sample buffer a driver hands out). Returns addr or negative errno.
.global platform_mmap_dev
platform_mmap_dev:
    mov %rdi, %r8               # arg5 = fd (before clobbering %rdi)
    mov %rdx, %r9               # arg6 = offset (before clobbering %rdx)
    # %rsi already = size (arg2 length)
    xor %edi, %edi              # arg1 = addr = NULL
    mov $(PROT_READ | PROT_WRITE), %edx   # arg3 = prot
    mov $MAP_SHARED, %r10d      # arg4 = flags
    mov $SYS_mmap, %rax
    syscall
    ret

# platform_mmap_anon ( RDI=size -- RAX=addr )
# Anonymous private read/write mapping (heap memory backed by no file). Returns
# the page-aligned base address, or a negative errno on failure (MAP_FAILED).
# Page-granular: the kernel rounds size up to a whole page.
.global platform_mmap_anon
platform_mmap_anon:
    mov %rdi, %rsi              # arg2 = length = size
    mov $SYS_mmap, %rax
    xor %edi, %edi              # arg1 = addr = NULL (let kernel choose)
    mov $(PROT_READ | PROT_WRITE), %edx          # arg3 = prot (data, no exec)
    mov $(MAP_PRIVATE | MAP_ANONYMOUS), %r10d    # arg4 = flags
    mov $-1, %r8               # arg5 = fd = -1 (required for MAP_ANONYMOUS)
    xor %r9d, %r9d            # arg6 = offset = 0
    syscall
    ret

# platform_munmap ( RDI=addr RSI=size -- )
.global platform_munmap
platform_munmap:
    mov $SYS_munmap, %rax
    syscall
    ret

# platform_prot_none(addr, len) -> 0 or -errno
# Make a page-aligned range unreadable and unwritable, so touching it faults.
# Used to fence a worker thread's stacks: without it an overflowing worker
# silently walks into the neighboring stack instead of dying loudly.
.global platform_prot_none
platform_prot_none:
    mov $10, %rax                   # SYS_mprotect
    xor %edx, %edx                  # PROT_NONE
    syscall
    ret

# ---------- FFI: dynamic libraries ----------
# The one place the platform layer calls the C library instead of the kernel:
# loading shared libraries needs ld.so, which only libc's dlopen/dlsym reach.
# The C ABI requires RSP 16-byte aligned at the call, and our RSP (the Forth
# return stack) has no such guarantee — so align around each call.

.equ RTLD_NOW, 2

# platform_dlopen ( RDI=zpath -- RAX=handle or 0 )
# zpath is a NUL-terminated library name/path (e.g. "libSDL3.so.0").
.global platform_dlopen
platform_dlopen:
    push %rbp
    mov %rsp, %rbp
    and $-16, %rsp
    mov $RTLD_NOW, %esi
    call dlopen
    mov %rbp, %rsp
    pop %rbp
    ret

# platform_dlsym ( RDI=handle RSI=zname -- RAX=fnptr or 0 )
.global platform_dlsym
platform_dlsym:
    push %rbp
    mov %rsp, %rbp
    and $-16, %rsp
    call dlsym
    mov %rbp, %rsp
    pop %rbp
    ret

# platform_close_file ( RDI=fd -- RAX=0 or -errno )
.global platform_close_file
platform_close_file:
    cmp $STDOUT, %rdi
    jne 2f
    cmpq $0, %fs:is_repl@tpoff
    je 1f
    call platform_unbuffered        # nothing may be saved for a closed stdout
    jmp 2f
    # A worker cannot send what the REPL thread has saved, so it may not close
    # stdout while there is saving. See platform_buffered for the order here.
1:  lock incq out_closing(%rip)
    mov $-EBUSY, %rax
    cmpq $0, out_want(%rip)
    jne 3f
    mov $SYS_close, %rax
    syscall
3:  lock decq out_closing(%rip)
    ret
2:
    mov $SYS_close, %rax
    syscall
    ret

# platform_read_file ( RDI=fd RSI=buf RDX=count -- RAX=bytes read or -errno )
# Single read() of up to count bytes. RAX is 0 at end of file.
.global platform_read_file
platform_read_file:
    cmp $STDOUT, %rdi               # waiting on the terminal, or reading back
    ja 1f                           #   what was printed; not any other file
    call platform_flush
1:
    mov $SYS_read, %rax
    syscall
    ret

# platform_getdents ( RDI=fd RSI=buf RDX=count -- RAX=bytes or -errno )
# getdents64: read directory entries (linux_dirent64 records) into buf. RAX is
# the bytes filled, 0 at end of the directory, or a negative errno. The fd must
# be a directory opened read-only (open-file with R/O works on Linux).
.global platform_getdents
platform_getdents:
    mov $SYS_getdents64, %rax
    syscall
    ret

# ---------- Facility Platform Functions ----------

.equ SYS_nanosleep, 35
.equ TIOCGWINSZ,    0x5413

# platform_key_ready ( -- RDI=flag )
# Non-blocking check if a key is available on stdin.
# Uses ioctl(FIONREAD) to check bytes available.
.global platform_key_ready
platform_key_ready:
    call platform_flush
    sub $16, %rsp                   # allocate space for count
    movq $0, (%rsp)                 # zero it
    mov $SYS_ioctl, %rax
    mov $STDIN, %rdi
    mov $FIONREAD, %rsi
    lea (%rsp), %rdx
    syscall
    test %rax, %rax
    js .Lkr_none                    # ioctl failed → no key
    mov (%rsp), %edi                # count of bytes available
    add $16, %rsp
    ret
.Lkr_none:
    xor %edi, %edi
    add $16, %rsp
    ret

# platform_ms ( RDI=milliseconds -- )
# Sleep for the given number of milliseconds using nanosleep.
.global platform_ms
platform_ms:
    call platform_flush
    sub $32, %rsp                   # timespec: tv_sec(8), tv_nsec(8)
    # tv_sec = ms / 1000
    mov %rdi, %rax
    xor %edx, %edx
    mov $1000, %rcx
    div %rcx                        # RAX = seconds, RDX = remainder ms
    mov %rax, (%rsp)                # tv_sec
    # tv_nsec = (ms % 1000) * 1000000
    imul $1000000, %rdx, %rdx
    mov %rdx, 8(%rsp)              # tv_nsec
    mov $SYS_nanosleep, %rax
    lea (%rsp), %rdi                # req
    xor %esi, %esi                  # rem = NULL
    syscall
    add $32, %rsp
    ret

# platform_page ( -- )
# Clear the screen and move cursor to home using ANSI escape sequences.
.global platform_page
platform_page:
    lea ansi_page(%rip), %rsi
    mov $ansi_page_len, %rdx
    call platform_write
    ret

# platform_at_xy ( RDI=col RSI=row -- )
# Move cursor to (col, row) using ANSI escape sequence ESC[row+1;col+1H.
# Builds the escape string on the stack.
.global platform_at_xy
platform_at_xy:
    push %rbx
    push %rbp
    mov %rdi, %rbx                  # RBX = col (0-based)
    mov %rsi, %rbp                  # RBP = row (0-based)
    sub $32, %rsp

    # Build ESC[row+1;col+1H in stack buffer
    mov %rsp, %rdi                  # RDI = buffer
    movb $0x1b, (%rdi)              # ESC
    movb $'[', 1(%rdi)
    lea 2(%rdi), %rdi

    # Convert row+1 to decimal
    lea 1(%rbp), %rax
    call .Latxy_itoa                # writes digits, RDI advances

    movb $';', (%rdi)
    inc %rdi

    # Convert col+1 to decimal
    lea 1(%rbx), %rax
    call .Latxy_itoa

    movb $'H', (%rdi)
    inc %rdi

    # Write the escape sequence
    mov %rdi, %rdx
    lea (%rsp), %rsi
    sub %rsi, %rdx                  # length
    call platform_write

    add $32, %rsp
    pop %rbp
    pop %rbx
    ret

# Helper: write unsigned integer in RAX as decimal ASCII to [RDI], advance RDI
.Latxy_itoa:
    # Convert to decimal digits on a mini stack
    push %rcx
    mov %rdi, %rcx                  # save start
    mov $10, %r9
    xor %r8d, %r8d                  # digit count
.Latxy_div:
    xor %edx, %edx
    div %r9                         # RAX = quot, RDX = rem
    add $'0', %dl
    push %rdx                       # save digit
    inc %r8d
    test %rax, %rax
    jnz .Latxy_div
.Latxy_emit:
    pop %rdx
    movb %dl, (%rdi)
    inc %rdi
    dec %r8d
    jnz .Latxy_emit
    pop %rcx
    ret

# platform_screen_width ( -- RAX=cols )
# Query terminal width via ioctl(TIOCGWINSZ). Default 80 on failure.
.global platform_screen_width
platform_screen_width:
    sub $16, %rsp
    mov $SYS_ioctl, %rax
    mov $STDOUT, %rdi
    mov $TIOCGWINSZ, %rsi
    lea (%rsp), %rdx
    syscall
    test %rax, %rax
    js .Lsw_default
    movzwl 2(%rsp), %eax            # ws_col at offset 2
    test %eax, %eax
    jz .Lsw_default
    add $16, %rsp
    ret
.Lsw_default:
    mov $80, %eax
    add $16, %rsp
    ret

# platform_screen_height ( -- RAX=rows )
# Query terminal height via ioctl(TIOCGWINSZ). Default 25 on failure.
.global platform_screen_height
platform_screen_height:
    sub $16, %rsp
    mov $SYS_ioctl, %rax
    mov $STDOUT, %rdi
    mov $TIOCGWINSZ, %rsi
    lea (%rsp), %rdx
    syscall
    test %rax, %rax
    js .Lsh_default
    movzwl (%rsp), %eax             # ws_row at offset 0
    test %eax, %eax
    jz .Lsh_default
    add $16, %rsp
    ret
.Lsh_default:
    mov $25, %eax
    add $16, %rsp
    ret

# ---------- MS@ (Millisecond Timestamp) ----------
# platform_ms_get ( -- RAX=milliseconds )
# Returns monotonic milliseconds via clock_gettime(CLOCK_MONOTONIC).
.global platform_ms_get
platform_ms_get:
    sub $32, %rsp                   # timespec: tv_sec(8), tv_nsec(8)
    mov $SYS_clock_gettime, %rax
    mov $CLOCK_MONOTONIC, %rdi
    lea (%rsp), %rsi
    syscall
    # ms = tv_sec * 1000 + tv_nsec / 1000000
    mov (%rsp), %rax                # tv_sec
    imul $1000, %rax                # tv_sec * 1000
    mov 8(%rsp), %rcx              # tv_nsec
    mov $1000000, %rdx
    push %rax                       # save sec*1000
    mov %rcx, %rax
    xor %edx, %edx
    mov $1000000, %rcx
    div %rcx                        # RAX = tv_nsec / 1000000
    pop %rcx                        # sec*1000
    add %rcx, %rax                  # total ms
    add $32, %rsp
    ret

# ---------- Cursor Visibility ----------
# platform_cursor_off ( -- )
# Hide cursor using ANSI escape sequence ESC[?25l.
.global platform_cursor_off
platform_cursor_off:
    lea ansi_cursor_off(%rip), %rsi
    mov $ansi_cursor_off_len, %rdx
    call platform_write
    ret

# platform_cursor_on ( -- )
# Show cursor using ANSI escape sequence ESC[?25h.
.global platform_cursor_on
platform_cursor_on:
    lea ansi_cursor_on(%rip), %rsi
    mov $ansi_cursor_on_len, %rdx
    call platform_write
    ret

# ---------- TEXT ATTRIBUTES ----------
# platform_text_attr ( RDI=code -- )
# Semantic text-attribute request; each platform maps codes to its own
# attribute mechanism (ANSI SGR here; a framebuffer target would set hardware
# attributes). Codes: 0-15 = foreground color (VGA/QBasic palette, full 16),
# 16 = bold on, 17 = reverse video on, 18 = reset all attributes, 19 = italic
# on, 20-35 = background color (the same palette). NO-OP when stdout is not a
# terminal, so piped/redirected output never contains escape bytes. Unknown
# codes are ignored.
.global platform_text_attr
platform_text_attr:
    cmp $35, %rdi
    ja .Lattr_done                  # unknown code: ignore
    push %rdi
    mov $STDOUT, %rdi
    call platform_isatty
    pop %rdi
    test %rax, %rax
    jz .Lattr_done                  # not a terminal: emit nothing
    sub $16, %rsp
    movb $0x1b, (%rsp)              # build ESC [ ... m on the stack
    movb $'[', 1(%rsp)
    xor %esi, %esi                  # foreground: nothing to add
    cmp $20, %rdi
    jb 3f
    sub $20, %rdi                   # background: the same color, 10 further on
    mov $10, %esi
    jmp 4f
3:  cmp $16, %rdi
    jae .Lattr_mode
    # Color 0-15: VGA order -> ANSI 30-37, bright (8-15) -> 90-97; as a
    # background 40-47 and 100-107.
4:  lea vga_ansi_fg(%rip), %rax
    mov %rdi, %rcx
    and $7, %rcx
    movzbl (%rax,%rcx), %eax        # base ANSI code 30-37
    add %esi, %eax
    cmp $8, %rdi
    jb 1f
    add $60, %eax                   # bright variant
1:  lea 2(%rsp), %rsi               # where the digits go
    cmp $100, %eax
    jb 2f
    movb $'1', (%rsi)               # 100-107: a third digit in front
    inc %rsi
    sub $100, %eax
2:  mov $10, %ecx                   # two decimal digits
    xor %edx, %edx
    div %ecx                        # EAX = tens, EDX = ones
    add $'0', %al
    add $'0', %dl
    movb %al, (%rsi)
    movb %dl, 1(%rsi)
    movb $'m', 2(%rsi)
    lea 3(%rsi), %rdx
    sub %rsp, %rdx                  # length
    jmp .Lattr_write
.Lattr_mode:
    # 16/17/18/19 -> ESC[1m bold / ESC[7m reverse / ESC[0m reset / ESC[3m italic
    lea attr_mode_ch(%rip), %rax
    movzbl -16(%rax,%rdi), %eax
    movb %al, 2(%rsp)
    movb $'m', 3(%rsp)
    mov $4, %edx
.Lattr_write:
    lea (%rsp), %rsi
    call platform_write
    add $16, %rsp
.Lattr_done:
    ret

# ---------- ANSI Escape Sequences ----------
.section .rodata
# VGA/QBasic color order (black blue green cyan red magenta brown gray)
# mapped to the ANSI SGR foreground codes.
vga_ansi_fg:
    .byte 30, 34, 32, 36, 31, 35, 33, 37
attr_mode_ch:
    .ascii "1703"                   # bold, reverse, reset, italic SGR digits

ansi_page:
    .byte 0x1b
    .ascii "[2J"
    .byte 0x1b
    .ascii "[H"
.equ ansi_page_len, . - ansi_page

ansi_cursor_off:
    .byte 0x1b
    .ascii "[?25l"
.equ ansi_cursor_off_len, . - ansi_cursor_off

ansi_cursor_on:
    .byte 0x1b
    .ascii "[?25h"
.equ ansi_cursor_on_len, . - ansi_cursor_on

# Nothing here needs an executable stack. The linker asks for one unless every
# object file says so.
.section .note.GNU-stack,"",@progbits
