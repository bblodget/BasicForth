// BasicForth — Platform Layer (Linux/ARM64)
// Copyright (C) 2026 Brandon Blodget
// SPDX-License-Identifier: GPL-2.0-only
//
// Linux-specific I/O via syscalls. Swap this file to port to bare metal.

.include "../../config.inc"

.equ SYS_ioctl,          29
.equ SYS_read,           63
.equ SYS_write,          64
.equ SYS_exit_group,     94     // not SYS_exit (93): that ends only the calling
                                // thread, and SDL spawns audio/video threads
                                // that would keep a bye'd process alive
.equ SYS_clone,          220
.equ SYS_execve,         221
.equ SYS_wait4,          260
.equ SYS_dup3,           24
.equ SYS_pipe2,          59
.equ SIGCHLD,            17
.equ SYS_clock_gettime,  113
.equ SYS_getdents64,     61
.equ SYS_getrandom,      278
.equ GRND_NONBLOCK,      0x0001

.equ CLOCK_MONOTONIC, 1

.equ STDIN,  0
.equ STDOUT, 1
.equ STDERR, 2

// Terminal ioctl commands
.equ TCGETS, 0x5401
.equ TCSETS, 0x5402

// termios struct offsets (Linux aarch64)
// c_iflag:  offset 0   (4 bytes)
// c_oflag:  offset 4   (4 bytes)
// c_cflag:  offset 8   (4 bytes)
// c_lflag:  offset 12  (4 bytes)
// c_line:   offset 16  (1 byte)
// c_cc[19]: offset 17  (19 bytes)
// Total: 36 bytes
.equ TERMIOS_SIZE, 36
.equ OFFSET_IFLAG, 0
.equ OFFSET_LFLAG, 12
.equ OFFSET_CC,    17

// c_iflag bits
.equ IXON,   0x400          // XON/XOFF flow control (Ctrl+S/Ctrl+Q)

// c_lflag bits
.equ ECHO,   0x08           // echo input
.equ ICANON, 0x02           // canonical (line-buffered) mode

// Additional ioctl commands
.equ FIONREAD, 0x541B       // get bytes available to read (for future KEY?)

// c_cc indices
.equ VTIME, 5
.equ VMIN,  6

// ---------- RAW MODE ----------
// Switch terminal to raw mode for character-at-a-time input.
// Saves original settings for restore on exit.
// Address of a thread-local variable (local-exec model): the thread pointer
// TPIDR_EL0 plus the offset the linker assigns. See the TLS block in core.s
// for which vars are per-thread and why. Writes only \reg.
.macro TLS_ADDR reg, sym
    MRS \reg, TPIDR_EL0
    ADD \reg, \reg, #:tprel_hi12:\sym, LSL #12
    ADD \reg, \reg, #:tprel_lo12_nc:\sym
.endm

.global platform_raw_mode
platform_raw_mode:
    STR X30, [SP, #-16]!

    // Lazy and idempotent: called at the start of every interactive input
    // (KEY / KEY? / ACCEPT). Switch to raw mode the first time, and only when
    // stdin is a terminal. A program that never reads input (e.g. a script run
    // as `tool.fs | less`) never touches the terminal; and we key off stdin
    // (the thing we read), not stdout, so an interactive session still gets
    // raw mode even when its stdout is piped/redirected.
    ADR X9, term_is_raw
    LDR X9, [X9]
    CBNZ X9, .Lraw_skip             // already raw — nothing to do
    MOV X0, #STDIN
    BL platform_isatty
    CBZ X0, .Lraw_skip              // stdin not a tty → stay cooked

    // TCGETS: read current terminal settings into orig_termios
    MOV X0, #STDIN
    MOV X1, #TCGETS
    ADR X2, orig_termios
    MOV X8, #SYS_ioctl
    SVC #0
    CMP X0, #0
    B.LT .Lraw_skip                // TCGETS failed → orig_termios invalid, bail

    // Copy orig_termios to raw_termios
    ADR X0, orig_termios
    ADR X1, raw_termios
    MOV X2, #TERMIOS_SIZE
1:  LDRB W3, [X0], #1
    STRB W3, [X1], #1
    SUBS X2, X2, #1
    B.NE 1b

    // Modify raw_termios for raw mode
    ADR X0, raw_termios

    // Clear IXON in c_iflag (free Ctrl+S and Ctrl+Q for input)
    LDR W1, [X0, #OFFSET_IFLAG]
    MOV W2, #IXON
    BIC W1, W1, W2
    STR W1, [X0, #OFFSET_IFLAG]
    // Note: ICRNL left ON — terminal converts CR to NL for us

    // Clear ECHO, ICANON in c_lflag (keep ISIG for Ctrl+C)
    LDR W1, [X0, #OFFSET_LFLAG]
    MOV W2, #(ECHO | ICANON)
    BIC W1, W1, W2
    STR W1, [X0, #OFFSET_LFLAG]

    // Set VMIN=1, VTIME=0 (blocking read, one char at a time)
    MOV W1, #1
    STRB W1, [X0, #(OFFSET_CC + VMIN)]
    MOV W1, #0
    STRB W1, [X0, #(OFFSET_CC + VTIME)]

    // TCSETS: apply raw settings
    MOV X0, #STDIN
    MOV X1, #TCSETS
    ADR X2, raw_termios
    MOV X8, #SYS_ioctl
    SVC #0
    CMP X0, #0
    B.LT .Lraw_skip                // apply failed → terminal unchanged, don't mark

    MOV X9, #1
    ADR X10, term_is_raw            // raw applied and orig_termios valid
    STR X9, [X10]
.Lraw_skip:
    LDR X30, [SP], #16
    RET

// ---------- RESTORE TERMINAL ----------
// Restore original terminal settings (call before exit). No-op if we never
// entered raw mode — otherwise we'd write an uninitialized orig_termios and
// corrupt a terminal we never touched.
.global platform_restore_term
platform_restore_term:
    STR X30, [SP, #-16]!

    ADR X9, term_is_raw
    LDR X9, [X9]
    CBZ X9, .Lrestore_skip

    MOV X0, #STDIN
    MOV X1, #TCSETS
    ADR X2, orig_termios
    MOV X8, #SYS_ioctl
    SVC #0

    ADR X9, term_is_raw
    STR XZR, [X9]
.Lrestore_skip:
    LDR X30, [SP], #16
    RET

// ---------- ISATTY ----------
// platform_isatty ( X0=fd -- X0=1 if fd is a terminal, 0 otherwise )
// Probes with TCGETS: it succeeds on a tty and fails (-ENOTTY) on a
// pipe/file/redirect. Uses a private scratch buffer so it never disturbs the
// saved orig_termios used for restore.
.global platform_isatty
platform_isatty:
    MOV X1, #TCGETS
    ADR X2, isatty_termios
    MOV X8, #SYS_ioctl
    SVC #0
    CMP X0, #0
    B.LT .Lisatty_no               // negative errno -> not a tty
    MOV X0, #1
    RET
.Lisatty_no:
    MOV X0, #0
    RET

// ---------- KEY ----------
// Read one character from stdin.
// Returns: X0 = character read
// On EOF (read returns 0), exits silently via platform_bye.
// Parses ANSI escape sequences for arrow keys:
//   ESC [ A → 129 (KEY_UP)    ESC [ B → 130 (KEY_DOWN)
//   ESC [ C → 131 (KEY_RIGHT) ESC [ D → 132 (KEY_LEFT)
// Standalone ESC (no following bytes) returns 27.
.global platform_key
platform_key:
    STP X29, X30, [SP, #-16]!
    BL platform_key_or_eof
    LDP X29, X30, [SP], #16
    CMN X0, #1
    B.EQ platform_bye              // silent exit on EOF
    RET

// The same, for a caller that can use the news: returns X0 = -1 on EOF.
.global platform_key_or_eof
platform_key_or_eof:
    STP X29, X30, [SP, #-32]!      // 32 bytes: LR + scratch space
    BL platform_flush              // about to wait: show what led up to it
    // Read one byte. From here to the syscall a Ctrl-C at the prompt is sent
    // to .Lkey_break by the handler. Testing the flag inside that window
    // leaves no gap between the test and the read for one to be lost in.
.Lkey_window:
    ADR X9, break_key
    LDR X9, [X9]
    CBNZ X9, .Lkey_break
    MOV X0, #STDIN
    ADD X1, SP, #16                 // buffer in stack scratch
    MOV X2, #1
    MOV X8, #SYS_read
.Lkey_syscall:
    SVC #0
    CMP X0, #0
    B.LE .Lkey_eof
    LDRB W0, [SP, #16]
    CMP W0, #27                     // ESC?
    B.EQ .Lkey_esc
    LDP X29, X30, [SP], #32
    RET

.Lkey_break:
    ADR X9, break_key
    STR XZR, [X9]
    ADR X9, prompt_broken
    MOV X10, #1
    STR X10, [X9]
    MOV X0, #3                      // what Ctrl-C would have typed
    LDP X29, X30, [SP], #32
    RET

.Lkey_esc:
    // Check if more bytes available (FIONREAD)
    STR XZR, [SP, #16]             // zero count
    MOV X8, #SYS_ioctl
    MOV X0, #STDIN
    MOV X1, #FIONREAD
    ADD X2, SP, #16
    SVC #0
    LDR W9, [SP, #16]
    CBZ W9, .Lkey_esc_standalone

    // Read next byte — expect '['
    MOV X0, #STDIN
    ADD X1, SP, #16
    MOV X2, #1
    MOV X8, #SYS_read
    SVC #0
    CMP X0, #0
    B.LE .Lkey_esc_standalone
    LDRB W9, [SP, #16]
    CMP W9, #'['
    B.NE .Lkey_esc_standalone

    // Read final byte
    MOV X0, #STDIN
    ADD X1, SP, #16
    MOV X2, #1
    MOV X8, #SYS_read
    SVC #0
    CMP X0, #0
    B.LE .Lkey_esc_standalone
    LDRB W9, [SP, #16]

    // Map A/B/C/D → 129-132
    CMP W9, #'A'
    B.EQ .Lkey_up
    CMP W9, #'B'
    B.EQ .Lkey_down
    CMP W9, #'C'
    B.EQ .Lkey_right
    CMP W9, #'D'
    B.EQ .Lkey_left
    B .Lkey_esc_standalone

.Lkey_up:
    MOV X0, #129
    LDP X29, X30, [SP], #32
    RET
.Lkey_down:
    MOV X0, #130
    LDP X29, X30, [SP], #32
    RET
.Lkey_right:
    MOV X0, #131
    LDP X29, X30, [SP], #32
    RET
.Lkey_left:
    MOV X0, #132
    LDP X29, X30, [SP], #32
    RET

.Lkey_esc_standalone:
    MOV X0, #27
    LDP X29, X30, [SP], #32
    RET

.Lkey_eof:
    MOV X0, #-1
    LDP X29, X30, [SP], #32
    RET

// ---------- EMIT ----------
// Write one character to stdout.
// Input: X0 = character to write
// Called by forth_emit in core.s, which handles the data stack.
.global platform_emit
platform_emit:
    STP X0, X30, [SP, #-16]!
    BL pay_pending_nl
    LDP X0, X30, [SP], #16
    STR X30, [SP, #-16]!
    STRB W0, [SP, #8]          // store char byte in stack padding area
    ADD X1, SP, #8             // X1 = pointer to the char
    MOV X2, #1                 // count = 1
    BL out_bytes
    LDR X30, [SP], #16
    RET

// ---------- The owed newline ----------
// Pressing Enter does not print a newline. Instead the input paths record that
// one is OWED, and the next thing written to stdout pays it — so a line that
// prints nothing keeps its ` ok` on the command line, while a line that prints
// anything still gets its output on a fresh line. See docs/Outer_Interpreter.md.
//
// The invariant: ` ok` is the only message allowed to append. Everything else
// flushes first — output, errors, and prompts. Prompts matter: an empty Enter
// would otherwise let prompts pile up sideways (`>  >  > `).
.global pending_nl
.data
pending_nl: .quad 0            // non-zero: a newline is owed to stdout
nl_byte:    .byte 10
.text

pay_pending_nl:
    ADR X9, pending_nl
    LDR X10, [X9]
    CBZ X10, .Lpay_done
    STR XZR, [X9]              // clear FIRST: the write below must not recurse
    STP X0, X1, [SP, #-32]!
    STP X2, X30, [SP, #16]
    ADR X1, nl_byte
    MOV X2, #1
    BL out_bytes
    LDP X2, X30, [SP, #16]
    LDP X0, X1, [SP], #32
.Lpay_done:
    RET

// ---------- Buffered output ----------
// Output goes out as it is printed unless a program says BUFFERED; then what it
// prints to stdout collects in out_buf. platform_flush sends it, and everything
// that waits, hands the terminal to someone else, or ends the program calls
// that first. Only the REPL thread saves up, so the buffer needs no lock.
//
// A Ctrl-C can take this thread out of any instruction here and never come
// back, so each step leaves the buffer true: bytes are copied before they are
// counted, and one store empties it. The gap that leaves -- written, but not
// yet counted as sent -- is closed by sigint_handler, between .Lflush_ret and
// .Lflush_kept.
.equ OUT_MAX, 8192
.equ EINTR,   4
.equ EBUSY,   16
.equ SYS_fcntl, 25
.equ SYS_sched_yield, 124
.equ F_GETFD, 1

.bss
.align 3
out_on:     .space 8                // non-zero: the program said BUFFERED
out_want:   .space 8                // non-zero: it is on, or about to be
out_closing: .space 8               // workers inside a close of stdout
out_len:    .space 4                // bytes in out_buf...
out_pos:    .space 4                //   ...and how many of them are sent
out_buf:    .space OUT_MAX
.text

// platform_buffered ( -- )   Start saving up. Nothing happens in a worker, nor
// while stdout is closed: what was saved would go to whatever file any thread
// opened next, because that file is given stdout's number.
//
// A worker may be closing stdout at this moment. Each side announces itself
// (out_want here, out_closing in platform_close_file) BEFORE it looks for the
// other, with a full barrier between, so they cannot both miss: the worker
// backs off, or this waits for the close to finish and then finds stdout
// closed. out_want is set whenever out_on is; sigint_handler puts it right if
// a Ctrl-C ends this between the two.
.global platform_buffered
platform_buffered:
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, 1f
    ADR X9, out_want
    MOV X10, #1
    STR X10, [X9]
    DMB ISH
3:  ADR X9, out_closing
    LDAR X10, [X9]
    CBZ X10, 4f
    MOV X8, #SYS_sched_yield
    SVC #0
    B 3b
4:
    MOV X0, #STDOUT
    MOV X1, #F_GETFD
    MOV X8, #SYS_fcntl
    SVC #0
    TBNZ X0, #63, 2f
    ADR X9, out_on
    MOV X10, #1
    STR X10, [X9]
    B out_sigs_on
1:  RET
2:  B platform_unbuffered

// platform_unbuffered ( -- )   Send what is saved and go back to printing at once.
.global platform_unbuffered
platform_unbuffered:
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, 1f
    STP X29, X30, [SP, #-16]!
    BL platform_flush
    ADR X9, out_on
    STR XZR, [X9]
    BL out_sigs_off
    LDP X29, X30, [SP], #16
    ADR X9, out_want
    STLR XZR, [X9]                  // last: a worker may close stdout from here
1:  RET

// ---------- Saved output and the signals that end a program ----------
// kill, timeout and a closed terminal end a program where it stands, and what
// it had saved would go with it. So while output is being saved, SIGTERM,
// SIGHUP and SIGINT are caught: die_handler sends what is saved and then dies
// of the same signal, so whoever started the program sees what it always saw.
//
// Only a signal still at its default is taken. One that came to us ignored
// (nohup) stays ignored, and one somebody else catches stays theirs: Ctrl-C
// when there is a prompt, or a C library with a handler of its own. All three
// are given back when saving ends, so a program that never says BUFFERED is
// never touched.
//
// out_sigs has a bit for each signal taken. The bit is set BEFORE the handler
// goes in and cleared AFTER it comes out, so a Ctrl-C that ends either routine
// part-way leaves at worst a bit with nothing behind it, and out_sigs_off
// looks before it gives anything back.
.equ SIGHUP,        1
.equ SIGTERM,       15
.equ DIE_MASK,      (1 << (SIGHUP-1)) | (1 << (2-1)) | (1 << (SIGTERM-1))   // 2 = SIGINT
.equ SIGACT_SIZE,   160             // room for the kernel's struct, 16-aligned
.equ SYS_ppoll,     73
.equ POLLOUT,       4
.equ DIE_WAIT_S,    1               // how long a send may wait for room
.equ DIE_PIECE,     4096            // PIPE_BUF: a pipe with room takes this whole

.bss
.align 3
out_sigs:   .space 8
.text

// out_sigs_on ( -- )   Keeps X0-X8. Uses X9-X13.
out_sigs_on:
    STP X29, X30, [SP, #-64]!
    STP X0, X1, [SP, #16]
    STP X2, X3, [SP, #32]
    STR X8, [SP, #48]
    MOV X12, #SIGTERM
    BL .Lsig_take
    MOV X12, #SIGHUP
    BL .Lsig_take
    MOV X12, #SIGINT
    BL .Lsig_take
    LDR X8, [SP, #48]
    LDP X2, X3, [SP, #32]
    LDP X0, X1, [SP, #16]
    LDP X29, X30, [SP], #64
    RET

// out_sigs_off ( -- )   Keeps X0-X8. Uses X9-X13.
out_sigs_off:
    ADR X9, out_sigs
    LDR X9, [X9]
    CBZ X9, 1f
    STP X29, X30, [SP, #-64]!
    STP X0, X1, [SP, #16]
    STP X2, X3, [SP, #32]
    STR X8, [SP, #48]
    MOV X12, #SIGTERM
    BL .Lsig_give
    MOV X12, #SIGHUP
    BL .Lsig_give
    MOV X12, #SIGINT
    BL .Lsig_give
    LDR X8, [SP, #48]
    LDP X2, X3, [SP, #32]
    LDP X0, X1, [SP, #16]
    LDP X29, X30, [SP], #64
1:  RET

// X12 = signal (kept). X13 = the bit for it.
.Lsig_take:
    SUB SP, SP, #SIGACT_SIZE
    MOV X0, X12
    MOV X1, #0
    MOV X2, SP                      // what it is set to now
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    CBNZ X0, 9f
    LDR X9, [SP]
    CBNZ X9, 9f                     // not SIG_DFL
    MOV X13, #1
    LSL X13, X13, X12
    ADR X9, out_sigs
    LDR X10, [X9]
    ORR X10, X10, X13
    STR X10, [X9]
    ADR X9, die_handler
    STR X9, [SP]
    MOV X9, #0x04                   // SA_SIGINFO
    STR X9, [SP, #8]
    // All three are held off while the handler runs. `timeout` sends its
    // signal twice, a moment apart, and the second must wait for the send; and
    // a Ctrl-C must not have sigint_handler pull this thread out of it.
    MOV X9, #DIE_MASK
    STR X9, [SP, #16]
    MOV X0, X12
    MOV X1, SP
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
9:  ADD SP, SP, #SIGACT_SIZE
    RET

.Lsig_give:
    MOV X13, #1
    LSL X13, X13, X12
    ADR X9, out_sigs
    LDR X10, [X9]
    TST X10, X13
    B.EQ 9f
    SUB SP, SP, #SIGACT_SIZE
    MOV X0, X12
    MOV X1, #0
    MOV X2, SP
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    CBNZ X0, 8f
    LDR X9, [SP]
    ADR X10, die_handler
    CMP X9, X10                     // still ours?
    B.NE 8f
    STP XZR, XZR, [SP]              // SIG_DFL, no flags
    STR XZR, [SP, #16]
    MOV X0, X12
    MOV X1, SP
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
8:  ADD SP, SP, #SIGACT_SIZE
    ADR X9, out_sigs
    LDR X10, [X9]
    BIC X10, X10, X13
    STR X10, [X9]
9:  RET
.ltorg

// die_send ( -- )   Send what is saved, from a handler that is about to end
// the program. Not platform_flush: that waits as long as it takes, and a
// program that cannot be killed while its reader is not reading is worse than
// one that loses the end of its output.
//
// Two things bound it. ppoll asks whether there is room, and gives up after
// DIE_WAIT_S; that also sees a reader that has gone away, where writing would
// kill us with SIGPIPE in place of the signal we were sent. But room is not a
// promise: a terminal with a little room takes part of a write and blocks for
// the rest, and a thread can fill a pipe between the question and the write.
// So die_clock starts a timer first, and its tick ends whatever call is
// waiting. It keeps ticking, because one tick can land between the test of
// die_late and the call that follows it.
.equ SIGALRM,           14
.equ SYS_setitimer,     103
.equ SYS_rt_sigprocmask, 135
.equ SIG_UNBLOCK,       1
.equ DIE_TICK_US,       250000      // each tick after the first (DIE_WAIT_S)

.bss
.align 3
die_late:   .space 8                // the timer has gone off: stop sending
.text

die_send:
    SUB SP, SP, #32                 // [SP] pollfd, [SP+16] timespec
1:  ADR X9, die_late
    LDR X9, [X9]
    CBNZ X9, 9f
    ADR X9, out_len
    LDR W10, [X9]
    LDR W11, [X9, #4]               // out_pos
    SUBS W12, W10, W11
    B.LS 9f
    MOV X9, #STDOUT
    MOVK X9, #POLLOUT, LSL #32      // pollfd: fd, events; revents 0
    STR X9, [SP]
    MOV X9, #DIE_WAIT_S             // the kernel may count this down: set each time
    STP X9, XZR, [SP, #16]
    MOV X0, SP
    MOV X1, #1
    ADD X2, SP, #16
    MOV X3, #0
    MOV X4, #8
    MOV X8, #SYS_ppoll
    SVC #0
    CMP X0, #1
    B.NE 9f
    LDRH W9, [SP, #6]
    CMP W9, #POLLOUT                // room, and nothing else to report
    B.NE 9f
    ADR X9, die_late
    LDR X9, [X9]
    CBNZ X9, 9f
    ADR X9, out_len
    LDR W10, [X9]
    LDR W11, [X9, #4]
    SUB W2, W10, W11
    CMP W2, #DIE_PIECE
    B.LS 2f
    MOV W2, #DIE_PIECE
2:  ADR X1, out_buf
    ADD X1, X1, X11
    MOV X0, #STDOUT
    MOV X8, #SYS_write
    SVC #0
    CMP X0, #0
    B.LE 9f                         // an error, or the tick (EINTR)
    ADR X9, out_pos
    LDR W10, [X9]
    ADD W10, W10, W0
    STR W10, [X9]
    B 1b
9:  ADD SP, SP, #32
    RET

// die_clock ( -- X0=0, or non-zero if there is no timer )
// Start the timer die_send relies on. SIGALRM is ours from here on, whoever had
// it: the program is ending. No SA_RESTART, or the tick would not end a write.
// Any step can be refused (a sandbox that filters system calls), and then
// nothing bounds the send: the caller must not make it.
die_clock:
    SUB SP, SP, #SIGACT_SIZE
    ADR X9, die_late
    STR XZR, [X9]
    ADR X9, die_alarm
    STR X9, [SP]
    MOV X9, #0x04                   // SA_SIGINFO
    STR X9, [SP, #8]
    STR XZR, [SP, #16]
    MOV X0, #SIGALRM
    MOV X1, SP
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    CBNZ X0, 9f
    MOV X9, #(1 << (SIGALRM-1))     // it may have come to us blocked
    STR X9, [SP]
    MOV X0, #SIG_UNBLOCK
    MOV X1, SP
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigprocmask
    SVC #0
    CBNZ X0, 9f
    LDR X9, =DIE_TICK_US            // itimerval: interval, then the first wait
    STP XZR, X9, [SP]
    MOV X9, #DIE_WAIT_S
    STP X9, XZR, [SP, #16]
    MOV X0, #0                      // ITIMER_REAL
    MOV X1, SP
    MOV X2, #0
    MOV X8, #SYS_setitimer
    SVC #0                          // X0 = 0, or why not
9:  ADD SP, SP, #SIGACT_SIZE
    RET
.ltorg

// The tick. It only has to arrive: that ends the call the REPL thread is
// waiting in. If another thread was given it, pass it on.
die_alarm:
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, 1f
    ADR X9, die_late
    MOV X10, #1
    STR X10, [X9]
    RET
1:  MOV X8, #SYS_getpid
    SVC #0
    MOV X1, X0
    MOV X2, #SIGALRM
    MOV X8, #SYS_tgkill
    SVC #0
    RET

// Called with: X0 = signum, X1 = siginfo_t*, X2 = ucontext_t*
die_handler:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X23, X2                     // X23 = ucontext
    MOV X24, X0                     // X24 = signal
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, .Ldie_forward           // the buffer belongs to the REPL thread
    // Caught between a flush's write and the count of it? Count it here, or
    // the same bytes would go out twice. (sigint_handler does the same.)
    LDR X9, [X23, #UC_PC]
    ADR X10, .Lflush_ret
    CMP X9, X10
    B.LO 1f
    ADR X10, .Lflush_kept
    CMP X9, X10
    B.HS 1f
    LDR X11, [X23, #UC_X0]
    CMP X11, #0
    B.LE 1f
    ADR X9, out_pos
    LDR W12, [X9]
    ADD W12, W12, W11
    STR W12, [X9]
    STR X10, [X23, #UC_PC]
1:  BL die_clock
    CBNZ X0, 3f                     // no timer: what is saved is lost, as it
    BL die_send                     //   was before any of this, but we do end
3:  BL platform_restore_term
    SUB SP, SP, #SIGACT_SIZE
    STP XZR, XZR, [SP]              // SIG_DFL, no flags
    STR XZR, [SP, #16]
    MOV X0, X24
    MOV X1, SP
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    ADD SP, SP, #SIGACT_SIZE
    MOV X8, #SYS_getpid
    SVC #0
    MOV X1, X24
    MOV X8, #SYS_kill               // held off until this handler returns,
    SVC #0                          //   and then the default ends the program
    B 2f
.Ldie_forward:
    MOV X8, #SYS_getpid             // the REPL is the first thread: tid == pid
    SVC #0
    MOV X1, X0
    MOV X2, X24
    MOV X8, #SYS_tgkill
    SVC #0
2:  LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// platform_flush ( -- )   Send what is saved. Keeps X0-X7.
// An error drops the rest, as it would have for a direct write.
.global platform_flush
platform_flush:
    ADR X9, out_len
    LDR W10, [X9]
    CBZ W10, .Lflush_none
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, .Lflush_none
    STP X0, X1, [SP, #-32]!
    STP X2, X30, [SP, #16]
.Lflush_more:
    ADR X9, out_len
    LDP W2, W10, [X9]               // W2 = out_len, W10 = out_pos
    SUBS W2, W2, W10
    B.LS .Lflush_empty
    ADR X1, out_buf
    ADD X1, X1, X10
    MOV X0, #STDOUT
    MOV X8, #SYS_write
    SVC #0
.Lflush_ret:
    CMP X0, #0
    B.LE .Lflush_err
    ADR X9, out_pos
    LDR W10, [X9]
    ADD W10, W10, W0
    STR W10, [X9]
.Lflush_kept:
    B .Lflush_more
.Lflush_err:
    CMN X0, #EINTR
    B.EQ .Lflush_more
.Lflush_empty:
    ADR X9, out_len
    STR XZR, [X9]                   // out_len and out_pos together
    LDP X2, X30, [SP, #16]
    LDP X0, X1, [SP], #32
.Lflush_none:
    RET

// flush_if_stdout ( X0=fd )   The same, when the call about to be made is on
// stdout itself: closing it, or asking where it is. Keeps X0-X7.
flush_if_stdout:
    CMP X0, #STDOUT
    B.EQ platform_flush
    RET

// Settle the line and the buffer, before something else writes to the terminal.
// Keeps X0-X2.
pay_and_flush:
    STP X29, X30, [SP, #-16]!
    BL pay_pending_nl
    LDP X29, X30, [SP], #16
    B platform_flush

// out_bytes ( X1=buffer X2=length -- X0=bytes taken or -errno )
// Bytes for stdout: saved if this thread is saving up, else written now.
out_bytes:
    ADR X9, out_on
    LDR X9, [X9]
    CBZ X9, .Lout_now
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, .Lout_now
    CMP X2, #OUT_MAX
    B.HI .Lout_big                  // would never fit
    ADR X9, out_len
    LDR W10, [X9]
    ADD X10, X10, X2
    CMP X10, #OUT_MAX
    B.LS .Lout_fits
    STP X29, X30, [SP, #-16]!
    BL platform_flush
    LDP X29, X30, [SP], #16
.Lout_fits:
    ADR X9, out_len
    LDR W10, [X9]
    ADR X11, out_buf
    ADD X11, X11, X10               // X11 = where they go
    ADD W10, W10, W2                // W10 = the length once they are there
    MOV X12, X1
    MOV X13, X2
1:  SUBS X13, X13, #8
    B.LO 2f
    LDR X14, [X12], #8
    STR X14, [X11], #8
    B 1b
2:  ADDS X13, X13, #8
    B.EQ 4f
3:  LDRB W14, [X12], #1
    STRB W14, [X11], #1
    SUBS X13, X13, #1
    B.NE 3b
4:  STR W10, [X9]
    MOV X0, X2
    RET
.Lout_big:
    STP X29, X30, [SP, #-16]!
    BL platform_flush
    LDP X29, X30, [SP], #16
.Lout_now:
    MOV X0, #STDOUT
    MOV X8, #SYS_write
    SVC #0
    RET

// ---------- WRITE ----------
// platform_write_fd ( X0=fd, X1=buffer, X2=length -- X0=bytes written or -errno )
// Generic write to any file descriptor. Returns the raw syscall result so
// callers (e.g. WRITE-FILE) can derive an ior.
.global platform_write_fd
platform_write_fd:
    CMP X0, #STDOUT            // only stdout owes a newline; a write to a FILE
    B.NE .Lwfd_go              //   must not push a stray byte to the terminal
    STP X0, X1, [SP, #-32]!
    STP X2, X30, [SP, #16]
    BL pay_pending_nl
    LDP X2, X30, [SP, #16]
    LDP X0, X1, [SP], #32
    B out_bytes
.Lwfd_go:
    CMP X0, #STDERR            // the same screen: keep the two in order
    B.NE 1f
    STP X29, X30, [SP, #-16]!
    BL platform_flush          // keeps X0-X2
    LDP X29, X30, [SP], #16
1:
    MOV X8, #SYS_write
    SVC #0
    RET

// platform_write ( X0=buffer, X1=length ) — write to stdout.
// Thin wrapper so existing callers (TYPE, banner, error messages) are unchanged.
.global platform_write
platform_write:
    MOV X2, X1                  // count
    MOV X1, X0                  // buf
    MOV X0, #STDOUT
    B platform_write_fd

// platform_write_err ( X0=buffer, X1=length ) — write to stderr.
// Pays the newline owed to stdout first: on a terminal the two are one screen,
// and a warning must not land on the command line the user just typed.
.global platform_write_err
platform_write_err:
    STP X29, X30, [SP, #-16]!
    BL pay_and_flush            // keeps X0-X2
    MOV X2, X1                  // count
    MOV X1, X0                  // buf
    MOV X0, #STDERR
    MOV X8, #SYS_write
    SVC #0
    LDP X29, X30, [SP], #16
    RET

// ---------- FLUSH ICACHE ----------
// Flush instruction cache for a range of addresses.
// Input: X0 = start address, X1 = end address (exclusive)
// Required after writing code to memory on ARM64 (I-cache/D-cache not coherent).
// Reads CTR_EL0 to determine cache line sizes (varies by CPU).
.global platform_flush_icache
platform_flush_icache:
    MRS X3, CTR_EL0                 // read Cache Type Register

    // D-cache line size: DminLine = CTR_EL0[19:16], size = 4 << DminLine
    UBFX X4, X3, #16, #4           // X4 = DminLine
    MOV X5, #4
    LSL X4, X5, X4                  // X4 = D-cache line size

    // Clean each cache line from D-cache to point of unification.
    // Start at the LINE the range begins in, not at the address itself: DC
    // operates on whole lines, so stepping by the line size from an unaligned
    // start walks past the final line whenever the last byte of the range
    // lands beyond the last address visited. Callers pass a code start that is
    // only 4-byte aligned, so that is the common case, not a corner one --
    // and the line it misses is the tail of a freshly compiled word.
    SUB X6, X4, #1                  // X6 = line size - 1
    BIC X2, X0, X6                  // X2 = start, aligned down to a line
1:  DC CVAU, X2
    ADD X2, X2, X4
    CMP X2, X1
    B.LO 1b
    DSB ISH

    // I-cache line size: IminLine = CTR_EL0[3:0], size = 4 << IminLine
    UBFX X4, X3, #0, #4            // X4 = IminLine
    LSL X4, X5, X4                  // X4 = I-cache line size

    // Invalidate each cache line in I-cache. Aligned down for the same reason,
    // and against IminLine -- the two caches may report different line sizes,
    // so each loop must use its own.
    SUB X6, X4, #1                  // X6 = line size - 1
    BIC X2, X0, X6                  // X2 = start, aligned down to a line
2:  IC IVAU, X2
    ADD X2, X2, X4
    CMP X2, X1
    B.LO 2b
    DSB ISH
    ISB
    RET

// ---------- BYE ----------
// platform_exit ( X0=status ) — restore terminal and exit with status.
.global platform_exit
platform_exit:
    STP X0, X30, [SP, #-16]!        // preserve status + LR across the calls
    BL pay_and_flush                // don't hand the shell a half-finished line
    MOV X0, #18                     // reset text attributes (tty only; no
    BL platform_text_attr           // escape bytes reach a piped stdout)
    BL platform_flush
    BL platform_restore_term
    LDP X0, X30, [SP], #16
    MOV X8, #SYS_exit_group
    SVC #0

// Restore terminal and exit with status 0.
.global platform_bye
platform_bye:
    MOV X0, #0
    B platform_exit

// ---------- Guard Pages ----------
// mprotect the guard pages around the data and locals stacks, and set up the
// handler for the faults they and any other bad address cause. Must be called before platform_raw_mode (early in startup).

.equ SYS_mprotect,     226
.equ SYS_rt_sigaction, 134
.equ SIGSEGV,          11
.equ PROT_NONE,        0
.equ SA_SIGINFO,       0x04
.equ SIGBUS,           7
.equ SA_ONSTACK,       0x08000000
.equ SYS_sigaltstack,  132
.equ SS_DISABLE,       2
.equ PAGE_SIZE,        4096

// ucontext_t offsets for ARM64 (from kernel headers)
// uc_mcontext starts at offset 176
// uc_mcontext.regs[0..30] at 176+8 = 184 (after fault_address)
// X19 = regs[19] = 184 + 19*8 = 336
// X21 = regs[21] = 184 + 21*8 = 352
// X22 = regs[22] = 184 + 22*8 = 360
// sp  = 176 + 256 = 432
// pc  = 176 + 264 = 440
.equ UC_X0,  184
.equ UC_X9,  256                 // regs[9], and X10 behind it
.equ UC_X19, 336
.equ UC_X21, 352
.equ UC_X22, 360
.equ UC_X30, 424
.equ UC_SP,  432
.equ UC_PC,  440

// siginfo_t offsets
.equ SI_CODE, 8                 // 0 or less: sent by a kill
.equ SI_ADDR, 16

.global platform_init_guard_pages
platform_init_guard_pages:
    STP X29, X30, [SP, #-16]!

    // mprotect(guard_page_underflow, PAGE_SIZE, PROT_NONE)
    ADR X0, guard_page_underflow
    MOV X1, #PAGE_SIZE
    MOV X2, #PROT_NONE
    MOV X8, #SYS_mprotect
    SVC #0
    CBNZ X0, .Lguard_fail

    // mprotect(guard_page_overflow, PAGE_SIZE, PROT_NONE)
    ADR X0, guard_page_overflow
    MOV X1, #PAGE_SIZE
    MOV X2, #PROT_NONE
    MOV X8, #SYS_mprotect
    SVC #0
    CBNZ X0, .Lguard_fail

    // The locals stack is fenced the same way. Its underflow guard catches an
    // unbalanced teardown (an engine bug, not a user one); its overflow guard
    // catches recursion deeper than LOCALS_STACK_SIZE allows.
    ADR X0, lguard_page_underflow
    MOV X1, #PAGE_SIZE
    MOV X2, #PROT_NONE
    MOV X8, #SYS_mprotect
    SVC #0
    CBNZ X0, .Lguard_fail

    ADR X0, lguard_page_overflow
    MOV X1, #PAGE_SIZE
    MOV X2, #PROT_NONE
    MOV X8, #SYS_mprotect
    SVC #0
    CBNZ X0, .Lguard_fail

    // mprotect(code_base, code_limit - code_base, RWX)
    // The compiler writes machine code into the code region, which is .bss and so
    // readable and writable only. The other regions stay as they are: what is in
    // them is not code, and a jump there faults.
    ADRP X0, code_base
    LDR X0, [X0, :lo12:code_base]
    ADRP X1, code_limit
    LDR X1, [X1, :lo12:code_limit]
    SUB X1, X1, X0
    MOV X2, #7                     // PROT_READ|PROT_WRITE|PROT_EXEC
    MOV X8, #SYS_mprotect
    SVC #0
    CBNZ X0, .Lguard_fail

    ADRP X0, alt_stack
    ADD X0, X0, :lo12:alt_stack
    BL platform_sigstack
    CBNZ X0, .Lguard_fail

    // rt_sigaction(SIGSEGV, &sigact, NULL, sizeof(sigset_t)), and SIGBUS
    // Kernel sigaction struct: [handler:8][flags:8][mask:128]
    // (ARM64 has no sa_restorer field)
    ADR X9, sigact

    // Set handler
    ADR X10, sigsegv_handler
    STR X10, [X9]

    // SA_ONSTACK: the return stack may be what is full.
    LDR X10, =(SA_SIGINFO | SA_ONSTACK)
    STR X10, [X9, #8]

    // Block every signal while the handler runs. A Ctrl-C waits until it is
    // done, and a second fault inside it ends the process: the kernel gives a
    // blocked SIGSEGV its default action. fault_in_forth relies on it too.
    MOV X10, #-1
    STR X10, [X9, #16]          // mask: 8 bytes are all the kernel reads

    // rt_sigaction syscall
    MOV X0, #SIGSEGV
    MOV X1, X9                  // &sigact
    MOV X2, #0                  // old = NULL
    MOV X3, #8                  // sizeof(sigset_t) for kernel
    MOV X8, #SYS_rt_sigaction
    SVC #0
    CBNZ X0, .Lguard_fail

    MOV X0, #SIGBUS             // a branch to an odd address is one of these
    ADR X1, sigact
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    CBNZ X0, .Lguard_fail

    LDP X29, X30, [SP], #16
    RET

// platform_sigstack ( X0=lowest address, or 0 for none -- X0=0 or -errno )
// Give the calling thread ALT_STACK_SIZE bytes there for its fault handler.
// Changes X0, X1, X2 and X8 only.
.global platform_sigstack
platform_sigstack:
    SUB SP, SP, #32                 // stack_t: sp, flags, size
    CMP X0, #0
    MOV X1, #SS_DISABLE
    CSEL X1, X1, XZR, EQ
    STP X0, X1, [SP]
    MOV X2, #ALT_STACK_SIZE
    STR X2, [SP, #16]
    MOV X0, SP
    MOV X1, #0
    MOV X8, #SYS_sigaltstack
    SVC #0
    ADD SP, SP, #32
    RET

.Lguard_fail:
    // Fatal: guard page setup failed — exit with error message
    MOV X0, #STDOUT
    ADR X1, msg_guard_fail
    MOV X2, #msg_guard_fail_len
    MOV X8, #SYS_write
    SVC #0
    MOV X0, #1
    MOV X8, #SYS_exit_group
    SVC #0

// ---------- Ctrl-C ----------
// SIGINT becomes a THROW (THROW_BREAK in core.s) in the program it interrupts.
// The handler does not unwind anything itself: it points the interrupted
// context at break_entry and returns, and the kernel resumes there.
//
// Four places cannot be stopped where they stand:
//   - a child process has the terminal: the key was meant for the child.
//   - the REPL is reading a line: the line is dropped, nothing is thrown.
//   - C code (anything but this program's own and what it compiled), or a stretch that
//     set break_hold: noted in break_pending, answered at break_check.
//   - another thread took the signal: passed on to the REPL thread.

.equ SIGINT,        2
.equ SA_RESTART,    0x10000000
.equ SYS_kill,      129
.equ SYS_tgkill,    131
.equ SYS_getpid,    172
.equ BREAK_QUICK_MS, 500        // two presses closer than this are "quick"
.equ BREAK_REPEAT_MS, 150       // closer than this is a key held down

// platform_break_init ( -- )
// Install the handler. The caller decides whether to: without a terminal on
// stdin there is no prompt to return to, and SIGINT keeps its default. With one
// it is installed even if SIGINT came to us ignored, which is what a shell does
// to anything it starts in the background.
.global platform_break_init
platform_break_init:
    ADR X1, sigact
    ADR X9, sigint_handler
    STR X9, [X1]
    // SA_RESTART: a press that is only noted must not make a read or a wait
    // fail with EINTR.
    LDR X9, =(SA_SIGINFO | SA_RESTART)
    STR X9, [X1, #8]
    STR XZR, [X1, #16]              // mask: 8 bytes are all the kernel reads
    MOV X0, #SIGINT
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    RET

// Called with: X0 = signum, X1 = siginfo_t*, X2 = ucontext_t*
sigint_handler:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X23, X2                     // X23 = ucontext
    ADR X9, in_child
    LDR X9, [X9]
    CBNZ X9, .Lint_done
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, .Lint_forward
    // Caught between a flush's write and the count of it? Count it here, and
    // resume after, or the same bytes would go out twice.
    LDR X9, [X23, #UC_PC]
    ADR X10, .Lflush_ret
    CMP X9, X10
    B.LO 7f
    ADR X10, .Lflush_kept
    CMP X9, X10
    B.HS 7f
    LDR X11, [X23, #UC_X0]
    CMP X11, #0
    B.LE 7f
    ADR X9, out_pos
    LDR W12, [X9]
    ADD W12, W12, W11
    STR W12, [X9]
    STR X10, [X23, #UC_PC]
7:
    ADR X9, at_prompt
    LDR X9, [X9]
    CBNZ X9, .Lint_prompt

    // A script with no CATCH of its own dies of it, as any command does.
    ADR X9, script_running
    LDR X9, [X9]
    CBZ X9, 1f
    TLS_ADDR X9, handler
    LDR X9, [X9]
    CBZ X9, .Lint_die
1:
    SUB SP, SP, #16
    MOV X0, #1                      // CLOCK_MONOTONIC
    MOV X1, SP
    MOV X8, #SYS_clock_gettime
    SVC #0
    LDP X10, X11, [SP], #16
    MOV X12, #1000
    MUL X10, X10, X12
    LDR X12, =1000000
    UDIV X11, X11, X12
    ADD X24, X10, X11               // X24 = now, in ms
    ADR X9, break_last
    LDR X10, [X9]
    SUB X10, X24, X10               // X10 = ms since the last press that counted

    ADR X11, break_hold
    LDR X11, [X11]
    CBNZ X11, .Lint_defer
    LDR X11, [X23, #UC_PC]          // in Forth, or in C? Forth is what the
    ADRP X12, code_base             //   compiler wrote...
    LDR X12, [X12, :lo12:code_base]
    CMP X11, X12
    B.LO 1f
    ADRP X12, code_limit
    LDR X12, [X12, :lo12:code_limit]
    CMP X11, X12
    B.LO .Lint_forth
1:  ADRP X12, __executable_start    // ...and our own program
    ADD X12, X12, :lo12:__executable_start
    CMP X11, X12
    B.LO .Lint_defer
    ADRP X12, _etext
    ADD X12, X12, :lo12:_etext
    CMP X11, X12
    B.HS .Lint_defer
.Lint_forth:

    STR X24, [X9]                   // break_last = now
    CMP X10, #BREAK_QUICK_MS
    B.HS 2f
    ADR X11, break_force
    MOV X12, #1
    STR X12, [X11]
    // The interrupted code never resumes. If that was the middle of BUFFERED
    // or UNBUFFERED, out_want is still set with nothing being saved.
2:  ADR X11, out_on
    LDR X11, [X11]
    CBNZ X11, 8f
    ADR X11, out_want
    STLR XZR, [X11]
8:  ADR X11, break_entry
    STR X11, [X23, #UC_PC]
    B .Lint_done

.Lint_defer:
    ADR X11, break_warned           // told once already: this one means it,
    LDR X11, [X11]                  //   unless it is only the key repeating
    CBZ X11, 6f
    CMP X10, #BREAK_REPEAT_MS
    B.LO .Lint_done
    B .Lint_die
6:  MOV X12, #1
    ADR X13, break_pending
    CMP X10, #BREAK_QUICK_MS
    B.HS 3f
    ADR X11, break_force
    STR X12, [X11]
    STR X12, [X13]
    B .Lint_done
3:  STR X24, [X9]                   // break_last = now
    LDR X11, [X13]
    CBNZ X11, 4f
    STR X12, [X13]
    B .Lint_done
    // An earlier press is still waiting for C to return. It may never, and then
    // leaving is the only way out -- but that loses unsaved work, so say so
    // before doing it.
4:  ADR X11, break_warned
    STR X12, [X11]
    MOV X0, #STDOUT
    ADR X1, msg_busy
    MOV X2, #msg_busy_len
    MOV X8, #SYS_write
    SVC #0
    B .Lint_done

.Lint_prompt:
    LDR X9, [X23, #UC_PC]
    ADR X10, .Lkey_window
    CMP X9, X10
    B.LO 5f
    ADR X10, .Lkey_syscall          // SA_RESTART rewinds to the syscall itself
    CMP X9, X10
    B.HI 5f
    ADR X10, .Lkey_break
    STR X10, [X23, #UC_PC]
    B .Lint_done
5:  ADR X9, break_key               // not reading yet: platform_key will see it
    MOV X10, #1
    STR X10, [X9]
    B .Lint_done

.Lint_forward:
    MOV X8, #SYS_getpid             // the REPL is the first thread: tid == pid
    SVC #0
    MOV X1, X0
    MOV X2, #SIGINT
    MOV X8, #SYS_tgkill
    SVC #0
    B .Lint_done

.Lint_die:
    BL break_die                    // delivered when this handler returns
.Lint_done:
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
.ltorg

// End the process by SIGINT itself rather than with an exit code, so the shell
// that started it knows it was interrupted (and stops its own loop).
break_die:
    STP X29, X30, [SP, #-16]!
    BL platform_flush
    BL platform_restore_term
    ADR X1, sigact
    STR XZR, [X1]                   // SIG_DFL
    STR XZR, [X1, #8]
    STR XZR, [X1, #16]
    MOV X0, #SIGINT
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    MOV X8, #SYS_getpid
    SVC #0
    MOV X1, #SIGINT
    MOV X8, #SYS_kill
    SVC #0
    LDP X29, X30, [SP], #16
    RET

// platform_break_report ( -- )
// A break reached the top with nothing to catch it. Put back what a program is
// likely to have left changed on the terminal (color, hidden cursor) and say
// what happened, on a line of its own. A running script ends here instead.
.global platform_break_report
platform_break_report:
    STP X29, X30, [SP, #-16]!
    ADR X9, script_running
    LDR X9, [X9]
    CBZ X9, 1f
    BL break_die
1:  ADR X9, pending_nl              // nothing printed since Enter: the owed
    LDR X9, [X9]                    //   newline is the fresh line we want
    CBNZ X9, 2f
    MOV X0, #'\n'
    BL platform_emit
2:  MOV X0, #STDOUT
    BL platform_isatty
    CBZ X0, 3f
    ADR X0, msg_unstyle
    MOV X1, #msg_unstyle_len
    BL platform_write
3:  ADR X0, msg_int
    MOV X1, #msg_int_len
    BL platform_write
    LDP X29, X30, [SP], #16
    RET

// ---------- Faults ----------
// How far from the stack pointer an instruction of ours reaches: more than the
// largest frame any routine here makes.
.equ RS_REACH, 1024
// How many cells fault_in_forth looks at.
.equ RS_LOOK, 4096

// fault_in_forth ( X3=address X23=ucontext X4=top of the return stack -- X5 )
// X5 = 1 if the code that faulted is Forth, 0 if it is C. Keeps X3 and X4;
// changes X0-X2 and X8-X13.
//
// Mostly the program counter says so. It does not when the fault is a jump to a
// bad address: then it IS that address, and what is asked is who jumped. A call,
// or EXECUTE, which ends in a jump, left the return address in X30. A return
// took a cell that was no return address (`: t 5 >r ;`, or EXIT out of a DO
// loop); then X30 is that cell, and there may be more of those on the stack. So:
// skip what is the address of nothing, or of the return stack itself, and look
// at the first cell that is something else. (Every 8 bytes: our routines save X29
// and X30 as a pair, a cell of >R has nothing in its other half.)
fault_in_forth:
    MOV X5, #1
    LDR X9, [X23, #UC_PC]
    ADRP X10, code_base             // what the compiler wrote?
    LDR X10, [X10, :lo12:code_base]
    CMP X9, X10
    B.LO 1f
    ADRP X10, code_limit
    LDR X10, [X10, :lo12:code_limit]
    CMP X9, X10
    B.LO 9f
1:  ADRP X11, __executable_start    // our own program?
    ADD X11, X11, :lo12:__executable_start
    CMP X9, X11
    B.LO 2f
    ADRP X10, _etext
    ADD X10, X10, :lo12:_etext
    CMP X9, X10
    B.LO 9f
2:  CMP X9, X3                      // a jump?
    B.EQ 3f
    TST X9, #3                      // or to where no instruction can be, which
    B.NE 3f                         //   need not come with the address
    LSR X9, X9, #48
    CBZ X9, 8f
3:  ADRP X12, _end
    ADD X12, X12, :lo12:_end
    LDR X10, [X23, #UC_SP]
    MOV X13, #RS_LOOK
    LDR X9, [X23, #UC_X30]
4:  CMP X9, X11                     // ours, code or data
    B.LO 5f
    CMP X9, X12
    B.LO 9f
    // Is there anything at X9? The kernel reads 8 bytes there and says so. They
    // name signals to block, and here every one is blocked already. For a 0 it
    // would read nothing, and call that fine.
5:  CBZ X9, 6f
    LDR X0, [X23, #UC_SP]
    CMP X9, X0
    CCMP X9, X4, #2, HS             // (#2: as if higher)
    B.LS 6f
    TLS_ADDR X0, thread_csp         // nor the frame pointer glibc started a
    LDR X0, [X0]                    //   worker with, just above there (0 here
    SUB X0, X9, X0                  //   on the REPL thread)
    CMP X0, #4096
    B.LO 6f
    MOV X0, #0                      // SIG_BLOCK
    MOV X1, X9
    MOV X2, #0
    MOV X8, #SYS_rt_sigprocmask
    STP X3, X4, [SP, #-16]!
    MOV X3, #8
    SVC #0
    LDP X3, X4, [SP], #16
    CBZ X0, 8f                      // somebody else's: C
6:  CMP X10, X4                     // nothing up to the top: not C, which would
    B.HS 9f                         //   have (ccall) above it
    LDR X9, [X10], #8
    SUBS X13, X13, #1
    B.NE 4b
8:  MOV X5, #0
9:  RET

// The handler for SIGSEGV and SIGBUS
// Called with: X0 = signum, X1 = siginfo_t*, X2 = ucontext_t*
//
// It runs on the alternate stack, with every signal blocked. It sorts the fault,
// says what it was, and goes back to the prompt, or in a worker ends the thread.
// What it does not know, or may not unwind, gets the default action.
sigsegv_handler:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X23, X2                 // X23 = ucontext (save before syscalls clobber X2)
    MOV X25, X0                 // X25 = signal

    LDR W9, [X1, #SI_CODE]     // not a fault: another program sent it
    CMP W9, #0
    B.LE .Lsig_unknown
    LDR X3, [X1, #SI_ADDR]     // X3 = faulting address

    // Whose stacks? X4 = the top of this thread's return stack.
    TLS_ADDR X9, is_repl
    LDR X26, [X9]               // X26 = is this the REPL thread
    CBZ X26, 1f
    ADRP X9, fault_busy         // the prompt itself faults: do not go back there
    LDR X9, [X9, :lo12:fault_busy]
    CBNZ X9, .Lsig_unknown
    ADR X4, rp0
    LDR X4, [X4]
    B 2f
1:  TLS_ADDR X9, thread_ctx
    LDR X9, [X9]
    CBZ X9, .Lsig_unknown       // a thread of a C library's
    LDR X4, [X9, #16]           // ctx.return-stack top
2:  BL fault_in_forth           // X5

    // The return stack. All of it that exists can be written, and the kernel
    // makes the REPL's longer as it is used. So a fault beside the stack
    // pointer means there is no more to be had, wherever the end may be. Above
    // the top it is the other end, a return stack popped too far. In a worker
    // the pages at both ends guard another stack too, so this comes first.
    CBZ X5, 3f
    LDR X9, [X23, #UC_PC]       // not if it was a jump there
    CMP X9, X3
    B.EQ 3f
    LDR X9, [X23, #UC_SP]
    SUB X9, X3, X9
    ADD X9, X9, #RS_REACH
    CMP X9, #(2*RS_REACH)
    B.HS 3f
    CMP X3, X4
    B.HS .Lsig_badaddr
    B .Lsig_rsover

    // The guard pages of the data stack, then the locals stack: a page above
    // where it starts, and a page below its end. The locals stack's are named
    // separately so a report says which stack went, rather than sending someone
    // to look at the wrong one. On the REPL thread these count even if C ran
    // into them.
3:  ORR X9, X5, X26
    CBZ X9, .Lsig_unknown
    TLS_ADDR X9, sp0
    LDR X9, [X9]
    SUB X9, X3, X9
    CMP X9, #PAGE_SIZE
    B.LO .Lsig_underflow
    LDR X10, =(DATA_STACK_SIZE + PAGE_SIZE)
    ADD X9, X9, X10
    CMP X9, #PAGE_SIZE
    B.LO .Lsig_overflow
    TLS_ADDR X9, lp0
    LDR X9, [X9]
    SUB X9, X3, X9
    CMP X9, #PAGE_SIZE
    B.LO .Lsig_lunderflow
    LDR X10, =(LOCALS_STACK_SIZE + PAGE_SIZE)
    ADD X9, X9, X10
    CMP X9, #PAGE_SIZE
    B.LO .Lsig_loverflow

    CBNZ X5, .Lsig_badaddr
    // C code. It may hold a lock or be halfway through an update, so there is
    // no going on without it.

.Lsig_unknown:
    // Not ours to recover — re-raise with the default action
    BL platform_flush          // the last thing it printed may say why
    ADR X1, sigact
    STR XZR, [X1]              // handler = SIG_DFL
    STR XZR, [X1, #8]         // flags = 0
    MOV X0, X25
    MOV X2, #0
    MOV X3, #8
    MOV X8, #SYS_rt_sigaction
    SVC #0
    // Return — faulting instruction re-executes with default handler → crash
    B .Lsig_done

    // What happened, and the code JOIN gives if it was in a worker: the one
    // Forth 2012 has for it.
.Lsig_underflow:
    ADR X1, msg_underflow
    MOV X2, #msg_underflow_len
    MOV X24, #-4
    B .Lsig_report
.Lsig_overflow:
    ADR X1, msg_overflow
    MOV X2, #msg_overflow_len
    MOV X24, #-3
    B .Lsig_report
.Lsig_lunderflow:
    // LP went back above lp0: a frame was torn down that was never set up.
    // That is an engine bug, not a program one, so say so -- there is no Forth
    // code that can cause it.
    ADR X1, msg_lunderflow
    MOV X2, #msg_lunderflow_len
    MOV X24, #-4
    B .Lsig_report
.Lsig_loverflow:
    ADR X1, msg_loverflow
    MOV X2, #msg_loverflow_len
    MOV X24, #-3
    B .Lsig_report
.Lsig_rsover:
    ADR X1, msg_rsover
    MOV X2, #msg_rsover_len
    MOV X24, #-5
    B .Lsig_report
.Lsig_badaddr:
    ADR X1, msg_badaddr
    MOV X2, #msg_badaddr_len
    MOV X24, #-9

.Lsig_report:
    // The message goes out with a raw syscall rather than platform_write, so it
    // must pay the owed newline itself or it lands on the command line
    // (`> dropstack underflow`). Safe from a signal handler: pay_and_flush only
    // touches globals and write(2), and leaves X23-X26 alone; X30 is restored
    // on the way out.
    STP X1, X2, [SP, #-16]!
    BL pay_and_flush
    LDP X1, X2, [SP], #16
    MOV X0, #STDOUT
    MOV X8, #SYS_write
    SVC #0
    CBNZ X26, .Lsig_recover

    // A worker: go on in the trampoline, where a word that is done or has
    // thrown goes on. Its context is forgotten here, so a fault on the way out
    // finds none and is not caught again.
    TLS_ADDR X9, thread_ctx
    LDR X10, [X9]
    STR XZR, [X9]
    STP X24, X10, [X23, #UC_X9]        // X9 = ior, X10 = ctx
    TLS_ADDR X9, thread_csp
    LDR X9, [X9]
    STR X9, [X23, #UC_SP]
    ADRP X9, forth_thread_done
    ADD X9, X9, :lo12:forth_thread_done
    STR X9, [X23, #UC_PC]
    B .Lsig_done
.ltorg

.Lsig_recover:
    // Modify ucontext registers to resume at repl_loop with clean state
    // X23 = ucontext_t* (saved at handler entry)
    ADRP X3, fault_busy
    MOV X4, #1
    STR X4, [X3, :lo12:fault_busy]
    ADR X3, repl_loop
    STR X3, [X23, #UC_PC]              // PC = repl_loop

    ADR X3, rp0
    LDR X3, [X3]
    STR X3, [X23, #UC_SP]              // SP = rp0

    TLS_ADDR X3, sp0
    LDR X3, [X3]
    STR X3, [X23, #UC_X19]             // X19 = sp0 (DSP = empty)

    // LP back to empty. This is one of the eight reset paths, and the awkward
    // one: recovery here happens by REWRITING the ucontext, not by executing a
    // reset, which is why grepping for the usual rp0 idiom does not find it.
    // LP lives in TLS rather than a register, so the handler stores to it
    // directly -- no ucontext edit needed, but it must be remembered. A leaked
    // frame is silent until the locals stack overflows, much later, in
    // unrelated code.
    TLS_ADDR X3, lp0
    LDR X3, [X3]
    TLS_ADDR X4, lp
    STR X3, [X4]
    ADR X3, locals_count
    STR XZR, [X3]                      // the names die with the definition
    ADR X3, in_load
    STR XZR, [X3]                      // and any abandoned loader frame
    ADR X3, source_id
    STR XZR, [X3]                      // and its SOURCE-ID, or EVALUATE's

    // Always restore the dictionary — a fault during forth_colon may
    // have partially modified X21/X22 before STATE was set to compiling.
    ADR X3, state
    STR XZR, [X3]                       // state = 0
    BL dict_anchor_restore             // X21 and X22 here, and what is in memory
    BL drop_partial_header             // begun on an earlier line, it goes too
    STR X22, [X23, #UC_X22]            // X22 = saved LATEST
    STR X21, [X23, #UC_X21]            // X21 = saved code pointer

.Lsig_done:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- Signal Handler Messages ----------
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

// ---------- Terminal Data ----------
.bss
.align 2
orig_termios:
    .space TERMIOS_SIZE
raw_termios:
    .space TERMIOS_SIZE
isatty_termios:
    .space TERMIOS_SIZE
// Ctrl-C state private to this file and main.s (the rest is in core.s)
.align 3
.global break_last
break_last:                         // when the last press counted, in ms
    .space 8
.global break_key
break_key:                          // a press at the prompt, not yet read
    .space 8
// Set when a fault goes back to the prompt, cleared when the prompt has read a
// line. A fault in between is one the prompt runs into by itself.
.global fault_busy
fault_busy:
    .space 8
.balign 16
alt_stack:
    .space ALT_STACK_SIZE
in_child:                           // a child process has the terminal
    .space 8
// Non-zero once platform_raw_mode has actually switched the terminal to raw,
// so platform_restore_term knows whether it has anything to restore.
term_is_raw:
    .space 8

// Kernel sigaction struct (144 bytes on ARM64: handler+flags+mask, no restorer)
.align 3
sigact:
    .space 144

// File I/O scratch buffers
.align 3
path_scratch:
    .space 256
path_scratch2:
    .space 256
stat_buf:
    .space 144

// ---------- File I/O ----------
// Internal platform routines for INCLUDED.

.equ SYS_close,   57
.equ SYS_openat,  56
.equ SYS_unlinkat, 35
.equ SYS_fstat,   80
.equ SYS_lseek,   62
.equ SYS_mmap,    222
.equ SYS_munmap,  215
.equ SYS_getcwd,  17
.equ SYS_chdir,   49
.equ SYS_renameat, 38
.equ SYS_readlinkat, 78
.equ SYS_faccessat, 48
.equ SYS_newfstatat, 79

.equ AT_FDCWD,    -100
.equ X_OK,        1         // faccessat: test for execute permission
.equ O_RDONLY,    0
.equ O_WRONLY,    1
.equ O_RDWR,      2
.equ O_CREAT,     64        // 0100 octal
.equ O_TRUNC,     512       // 01000 octal
.equ CREATE_MODE, 438       // 0666 octal
.equ PROT_READ_V, 1
.equ PROT_WRITE_V, 2
.equ MAP_PRIVATE_V, 2
.equ MAP_SHARED_V, 1
.equ MAP_ANONYMOUS_V, 0x20

// st_size is at offset 48 in struct stat (ARM64)
.equ STAT_ST_SIZE, 48
.equ STAT_ST_MODE, 16       // aarch64 struct stat: st_mode precedes st_nlink
.equ S_IFMT,       0xF000
.equ S_IFREG,      0x8000

.text

.section .rodata
.balign 8

// The one path platform_self_exe reads. Linux-specific by nature, which is why
// it lives below the platform boundary rather than in main.s: another OS answers
// the same question a different way, and only this file should know how.
proc_self_exe: .asciz "/proc/self/exe"

// fam → native open(2) flags. fam is the backend-neutral file-access enum
// (0=read 1=write 2=read/write — see Platform_Layer.md); only the platform
// layer turns it into OS flag bits. Identity on Linux, but the translation
// is explicit so the decision lives below the boundary.
fam_flags: .quad O_RDONLY, O_WRONLY, O_RDWR
.text

// .Lopen_at ( X0=path X1=len X2=native flags X3=mode -- X0=fd )
// Internal: copies path to scratch buffer, null-terminates, openat()s with
// the given NATIVE flags and mode. Returns fd (>=0) or negative errno. The
// copy uses X9-X11 so the incoming X2 (flags) and X3 (mode) survive.
.Lopen_at:
    STP X29, X30, [SP, #-16]!

    // Copy path to scratch buffer and null-terminate
    ADR X9, path_scratch
    MOV X10, X1                     // X10 = len
    CMP X10, #255                   // clamp to buffer size - 1
    B.LE .Lopenm_copy
    MOV X10, #255
.Lopenm_copy:
    CBZ X10, .Lopenm_null
    LDRB W11, [X0], #1
    STRB W11, [X9], #1
    SUB X10, X10, #1
    B .Lopenm_copy
.Lopenm_null:
    STRB WZR, [X9]                  // null terminate

    // openat(AT_FDCWD, path, flags, mode)
    MOV X0, #AT_FDCWD
    ADR X1, path_scratch
    // X2 = flags, X3 = mode (preserved above)
    MOV X8, #SYS_openat
    SVC #0

    // Handed descriptor 1? Then C code closed stdout (platform_close_file ends
    // the saving), and anything saved since was printed to nowhere. It must not
    // turn up in this file.
    CMP X0, #STDOUT
    B.NE 1f
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, 1f
    ADR X9, out_len
    STR XZR, [X9]                   // out_len and out_pos together
1:
    LDP X29, X30, [SP], #16
    RET

// platform_open_file_mode ( X0=path X1=len X2=fam -- X0=fd )
// Open an existing file by abstract fam. Out-of-range fam fails like a
// failed open, with -EINVAL.
.global platform_open_file_mode
platform_open_file_mode:
    CMP X2, #2
    B.HI .Lfam_bad
    ADR X9, fam_flags
    LDR X2, [X9, X2, LSL #3]       // translate fam → native flags
    MOV X3, #0                     // mode unused for plain open
    B .Lopen_at
.Lfam_bad:
    MOV X0, #-22                   // -EINVAL
    RET

// platform_open_file ( X0=path X1=len -- X0=fd )
// Thin wrapper: open existing file read-only (used by INCLUDED).
.global platform_open_file
platform_open_file:
    MOV X2, #O_RDONLY              // native flags
    MOV X3, #0                     // mode
    B .Lopen_at

// platform_create_file ( X0=path X1=len X2=fam -- X0=fd )
// Create or truncate a file: translated fam | O_CREAT | O_TRUNC, mode 0666.
.global platform_create_file
platform_create_file:
    CMP X2, #2
    B.HI .Lfam_bad
    ADR X9, fam_flags
    LDR X2, [X9, X2, LSL #3]       // translate fam → native flags
    MOV X9, #(O_CREAT | O_TRUNC)
    ORR X2, X2, X9
    MOV X3, #CREATE_MODE           // mode
    B .Lopen_at

// platform_rename ( X0=old X1=old_len X2=new X3=new_len -- X0=0 or -errno )
// Copies both paths into null-terminated scratch buffers, then renameat() —
// an atomic replace, so it can't half-write the destination. Makes no calls,
// so it needs no frame; clobbers only caller-saved temporaries.
.global platform_rename
platform_rename:
    MOV X4, X2                      // save new ptr
    MOV X5, X3                      // save new len
    // copy old (X0,X1) → path_scratch, clamped to 255
    ADR X9, path_scratch
    MOV X10, X1
    CMP X10, #255
    B.LE .Lren_c1
    MOV X10, #255
.Lren_c1:
    CBZ X10, .Lren_c1e
.Lren_c1l:
    LDRB W11, [X0], #1
    STRB W11, [X9], #1
    SUB X10, X10, #1
    CBNZ X10, .Lren_c1l
.Lren_c1e:
    STRB WZR, [X9]                  // null terminate
    // copy new (X4,X5) → path_scratch2, clamped to 255
    ADR X9, path_scratch2
    MOV X10, X5
    CMP X10, #255
    B.LE .Lren_c2
    MOV X10, #255
.Lren_c2:
    CBZ X10, .Lren_c2e
.Lren_c2l:
    LDRB W11, [X4], #1
    STRB W11, [X9], #1
    SUB X10, X10, #1
    CBNZ X10, .Lren_c2l
.Lren_c2e:
    STRB WZR, [X9]
    // renameat(AT_FDCWD, path_scratch, AT_FDCWD, path_scratch2)
    MOV X0, #AT_FDCWD
    ADR X1, path_scratch
    MOV X2, #AT_FDCWD
    ADR X3, path_scratch2
    MOV X8, #SYS_renameat
    SVC #0
    RET

// platform_delete ( X0=path X1=len -- X0=0 or -errno )
// Remove a file's name with unlinkat(). A path too long for the scratch buffer
// is refused, not clamped as the opens do: a clamped path names another file,
// and this call would remove it. A directory answers -EISDIR. Makes no calls,
// so it needs no frame.
.global platform_delete
platform_delete:
    CMP X1, #255
    B.HI .Ldel_long
    ADR X9, path_scratch
    CBZ X1, .Ldel_copied
.Ldel_copy:
    LDRB W11, [X0], #1
    STRB W11, [X9], #1
    SUB X1, X1, #1
    CBNZ X1, .Ldel_copy
.Ldel_copied:
    STRB WZR, [X9]                  // null terminate
    // unlinkat(AT_FDCWD, path_scratch, 0)
    MOV X0, #AT_FDCWD
    ADR X1, path_scratch
    MOV X2, #0
    MOV X8, #SYS_unlinkat
    SVC #0
    RET
.Ldel_long:
    MOV X0, #-36                    // -ENAMETOOLONG
    RET

// platform_seek ( X0=fd X1=offset -- X0=new offset or -errno )
// Set the read/write position, counted in bytes from the start of the file.
.global platform_seek
platform_seek:
    STP X29, X30, [SP, #-16]!
    BL flush_if_stdout          // keeps X0-X2
    LDP X29, X30, [SP], #16
    MOV X2, #0                      // whence = SEEK_SET
    MOV X8, #SYS_lseek
    SVC #0
    RET

// platform_system ( X0=NUL-terminated command string -- X0=status )
// Run "/bin/sh -c <cmd>", wait for it, and return the child's exit status
// (0-255), or -1 on a fork/exec failure. Restores the terminal to cooked mode
// around the child so a full-screen program (an editor) starts from a clean
// state; the next interactive read re-enters raw mode lazily. environ is passed
// through so $EDITOR/$PATH/$TERM reach the child (start_envp, saved in main.s).
// AArch64 has no fork syscall, so clone(SIGCHLD, stack=0, ...) gives fork
// semantics (child gets a copy-on-write image and shares the parent SP).
.global platform_system
platform_system:
    STP X29, X30, [SP, #-16]!
    MOV X29, SP
    STP X23, X24, [SP, #-16]!       // X24 holds cmd ptr across calls
    MOV X24, X0                     // save cmd ptr
    ADR X9, in_child                // Ctrl-C belongs to the child until it ends
    MOV X10, #1
    STR X10, [X9]
    // The child writes to fd 1 itself, so none of our write paths run and the
    // owed newline would never be paid -- its first line would land on the
    // command line. Settle it before handing the terminal over.
    BL pay_and_flush
    BL platform_restore_term        // terminal → cooked for the child
    // build argv = ["/bin/sh", "-c", cmd, NULL]
    ADR X1, sh_path
    ADR X2, spawn_argv
    STR X1, [X2, #0]
    ADR X1, sh_dashc
    STR X1, [X2, #8]
    STR X24, [X2, #16]
    STR XZR, [X2, #24]
    // clone(SIGCHLD, 0, 0, 0, 0)
    MOV X0, #SIGCHLD
    MOV X1, #0
    MOV X2, #0
    MOV X3, #0
    MOV X4, #0
    MOV X8, #SYS_clone
    SVC #0
    CMP X0, #0
    B.LT .Lsys_fail                 // clone failed
    B.GT .Lsys_parent               // X0 = child pid → parent
    // ---- child ----
    ADR X0, sh_path
    ADR X1, spawn_argv
    ADR X2, start_envp
    LDR X2, [X2]
    MOV X8, #SYS_execve
    SVC #0
    MOV X0, #127                    // execve returned → exit(127)
    MOV X8, #SYS_exit_group
    SVC #0
    // ---- parent ----  (X0 = child pid)
.Lsys_parent:
    ADR X1, sys_wstatus             // &status
    MOV X2, #0                      // options = 0
    MOV X3, #0                      // rusage = NULL
    MOV X8, #SYS_wait4
    SVC #0
    ADR X0, sys_wstatus             // WEXITSTATUS: (status >> 8) & 0xff
    LDR W0, [X0]
    ASR W0, W0, #8
    AND X0, X0, #0xff
    B .Lsys_done
.Lsys_fail:
    MOV X0, #-1
.Lsys_done:
    ADR X9, in_child
    STR XZR, [X9]
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// An fd→pid table lets several pipes be open at once; pclose looks up which
// child to reap by fd. PIPE_MAX concurrent pipes is plenty for a REPL.
.equ PIPE_MAX, 8

.section .rodata
sh_path:   .asciz "/bin/sh"
sh_dashc:  .asciz "-c"
.bss
.balign 8
spawn_argv:   .space 32           // ["/bin/sh","-c",cmd,NULL]
sys_wstatus:  .space 8            // wait4 status word
pipe_fds:     .space 8            // int[2] filled by pipe2
pipe_tab:     .space PIPE_MAX*16  // (fd, pid) pairs; pid == 0 → slot free
.text

// ---------- PROCESS ENVIRONMENT ----------
// platform_getenv ( X0=name, X1=namelen -- X0=value, X1=valuelen )
// Look a variable up in the environment this process started with. X0=0 and
// X1=0 when it is not set.
//
// The value is a pointer INTO the environment block, not a copy: those strings
// sit in the initial process stack and live as long as the process, so there is
// nothing to own and nothing to free. platform_system already hands the same
// block to execve, and the HOME pointer kept for `cd ~` is the same kind of
// borrow.
//
// A name must match up to a following '=' — comparing the prefix alone would
// make "PATH" match "PATHOLOGICAL=1". An empty name matches nothing rather
// than matching an entry that begins with '=', which some systems do produce.
//
// A leaf: no BL, so no frame. X2-X6 are scratch (caller-saved), and X19/X21/X22
// (DSP/code pointer/LATEST) are untouched.
.global platform_getenv
platform_getenv:
    CBZ X1, .Lgenv_none             // empty name: never a match
    ADR X2, start_envp
    LDR X2, [X2]                    // X2 = &envp[0]
    CBZ X2, .Lgenv_none             // no environment at all
.Lgenv_loop:
    LDR X3, [X2]                    // X3 = envp[i]
    CBZ X3, .Lgenv_none             // NULL terminates envp
    MOV X4, #0                      // X4 = offset into the name
.Lgenv_cmp:
    CMP X4, X1
    B.EQ .Lgenv_eq                  // whole name matched — need '=' next
    LDRB W5, [X3, X4]
    LDRB W6, [X0, X4]
    CMP W5, W6
    B.NE .Lgenv_next                // differs (an entry's NUL never matches)
    ADD X4, X4, #1
    B .Lgenv_cmp
.Lgenv_eq:
    LDRB W5, [X3, X4]
    CMP W5, #'='
    B.NE .Lgenv_next                // a longer name that merely starts the same
    ADD X0, X3, X4
    ADD X0, X0, #1                  // value begins past the '='
    MOV X1, #0
.Lgenv_strlen:
    LDRB W5, [X0, X1]
    CBZ W5, .Lgenv_done
    ADD X1, X1, #1
    B .Lgenv_strlen
.Lgenv_done:
    RET
.Lgenv_next:
    ADD X2, X2, #8
    B .Lgenv_loop
.Lgenv_none:
    MOV X0, #0
    MOV X1, #0
    RET

// ---------- KERNEL ENTROPY ----------
// platform_random ( -- X0=value, X1=ior )
// One 64-bit value from the kernel's CSPRNG. X1=0 on success; non-zero means
// nothing was produced and X0 is meaningless.
//
// GRND_NONBLOCK: before the pool is initialized (very early boot) getrandom
// would otherwise BLOCK, and hanging at startup is worse than a weaker seed.
// EAGAIN comes back instead and the caller falls back to the clock. An old
// kernel without the call (pre-3.17) returns -ENOSYS through the same path.
//
// A short read is a failure too, not a partial success: seeding from 3 bytes
// of entropy and 5 bytes of stack garbage would look like it worked.
//
// A leaf, but it needs 16 bytes of buffer, so it moves SP rather than keeping
// a frame. X2/X8 are scratch; X19/X21/X22 (DSP/code pointer/LATEST) are untouched.
.global platform_random
platform_random:
    SUB SP, SP, #16
    MOV X0, SP                      // buf
    MOV X1, #8                      // count
    MOV X2, #GRND_NONBLOCK          // flags
    MOV X8, #SYS_getrandom
    SVC #0
    CMP X0, #8                      // anything but all 8 bytes is a failure
    B.NE .Lrand_fail
    LDR X0, [SP]
    MOV X1, #0
    ADD SP, SP, #16
    RET
.Lrand_fail:
    MOV X0, #0
    MOV X1, #1
    ADD SP, SP, #16
    RET

// ---------- PIPES (popen / pclose) ----------

// platform_popen ( X0=NUL-terminated command, X1=fam -- X0=fd or -errno )
// Run "/bin/sh -c <cmd>" with one end of a pipe replacing the child's stdout
// (fam=R/O 0: we read what it prints) or stdin (fam=W/O 1: we write what it
// reads). The returned fd is an ordinary fileid — platform_read_file /
// platform_write_fd accept it unchanged. Any other fam → -EINVAL (R/W is
// refused: one process blocking on both pipe directions is a deadlock trap).
// Close with platform_pclose, which also reaps the child. Restores cooked
// terminal mode around the spawn like platform_system; raw mode re-enters
// lazily on the next interactive read. Fork via clone(SIGCHLD) as in
// platform_system (AArch64 has no fork syscall).
.global platform_popen
platform_popen:
    STP X29, X30, [SP, #-16]!
    // Held: X21/X22 are borrowed below, and stopping between the fork and the
    // table entry would lose track of the child.
    ADR X9, break_hold
    MOV X10, #1
    STR X10, [X9]
    MOV X29, SP
    STP X21, X22, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X24, X0                     // cmd ptr
    MOV X21, X1                     // fam
    CMP X21, #1
    B.HI .Lpo_einval                // fam must be R/O (0) or W/O (1)
    // claim a free table slot (pid == 0) before doing anything visible
    ADR X22, pipe_tab
    MOV X9, #0
.Lpo_slot:
    LDR X10, [X22, #8]
    CBZ X10, .Lpo_have_slot
    ADD X22, X22, #16
    ADD X9, X9, #1
    CMP X9, #PIPE_MAX
    B.LO .Lpo_slot
    MOV X0, #-24                    // -EMFILE: all pipe slots busy
    B .Lpo_ret
.Lpo_have_slot:
    // Both directions pay. A W/O child keeps the terminal for its stdout, and
    // an R/O child -- whose stdout is the pipe -- still inherits STDERR, so it
    // can dirty the line too. The cost is one line break on a line that
    // captures silently; mashed-up error text is worse.
    BL pay_and_flush
    BL platform_restore_term        // terminal → cooked for the child
    ADR X0, pipe_fds
    MOV X1, #0                      // flags = 0
    MOV X8, #SYS_pipe2
    SVC #0
    TBNZ X0, #63, .Lpo_ret          // pipe2 failed → -errno
    // build argv = ["/bin/sh", "-c", cmd, NULL]
    ADR X1, sh_path
    ADR X2, spawn_argv
    STR X1, [X2, #0]
    ADR X1, sh_dashc
    STR X1, [X2, #8]
    STR X24, [X2, #16]
    STR XZR, [X2, #24]
    // clone(SIGCHLD, 0, 0, 0, 0)
    MOV X0, #SIGCHLD
    MOV X1, #0
    MOV X2, #0
    MOV X3, #0
    MOV X4, #0
    MOV X8, #SYS_clone
    SVC #0
    CMP X0, #0
    B.LT .Lpo_fork_err              // clone failed → -errno
    B.GT .Lpo_parent                // X0 = child pid → parent
    // ---- child ----
    // wire the pipe over stdout (fam=0) or stdin (fam=1), shed both raw ends
    ADR X9, pipe_fds
    CBNZ X21, .Lpo_child_wo
    LDR W0, [X9, #4]                // write end
    MOV X1, #STDOUT
    B .Lpo_child_dup
.Lpo_child_wo:
    LDR W0, [X9]                    // read end
    MOV X1, #STDIN
.Lpo_child_dup:
    MOV X2, #0                      // flags = 0
    MOV X8, #SYS_dup3
    SVC #0
    ADR X9, pipe_fds
    LDR W0, [X9]
    MOV X8, #SYS_close
    SVC #0
    ADR X9, pipe_fds
    LDR W0, [X9, #4]
    MOV X8, #SYS_close
    SVC #0
    ADR X0, sh_path
    ADR X1, spawn_argv
    ADR X2, start_envp
    LDR X2, [X2]
    MOV X8, #SYS_execve
    SVC #0
    MOV X0, #127                    // execve returned → exit(127)
    MOV X8, #SYS_exit_group
    SVC #0
    // ---- parent ----  (X0 = child pid)
.Lpo_parent:
    STR X0, [X22, #8]               // record child pid → slot claimed
    ADR X9, pipe_fds
    CBNZ X21, .Lpo_keep_write
    LDR W10, [X9]                   // keep read end (child's stdout)
    LDR W0, [X9, #4]                // close write end
    B .Lpo_close_other
.Lpo_keep_write:
    LDR W10, [X9, #4]               // keep write end (feed child's stdin)
    LDR W0, [X9]                    // close read end
.Lpo_close_other:
    STR X10, [X22]                  // record our fd
    MOV X8, #SYS_close
    SVC #0
    LDR X0, [X22]                   // return the fd
    B .Lpo_ret
.Lpo_fork_err:
    MOV X23, X0                     // keep -errno across the cleanup closes
    ADR X9, pipe_fds
    LDR W0, [X9]
    MOV X8, #SYS_close
    SVC #0
    ADR X9, pipe_fds
    LDR W0, [X9, #4]
    MOV X8, #SYS_close
    SVC #0
    MOV X0, X23
    B .Lpo_ret
.Lpo_einval:
    MOV X0, #-22                    // -EINVAL: fam out of range
.Lpo_ret:
    LDP X23, X24, [SP], #16
    LDP X21, X22, [SP], #16
    LDP X29, X30, [SP], #16
    ADR X9, break_hold
    STR XZR, [X9]
    RET                             // a press noted here waits: the caller needs
                                    //   the fd to close the pipe

// platform_pclose ( X0=fd -- X0=exit status or -errno )
// Close our end of the pipe (a W/O child sees EOF on its stdin), reap the
// child with wait4, and return its exit status (0-255). An fd that did not
// come from platform_popen returns -EBADF; close-file would close the fd but
// leak a zombie child, which is why the Forth layer documents close-pipe as
// the only correct way to finish a pipe.
.global platform_pclose
platform_pclose:
    STP X29, X30, [SP, #-16]!
    BL platform_flush               // the child may print as it finishes
    LDP X29, X30, [SP], #16
    ADR X9, break_hold              // the child must be reaped once begun
    MOV X10, #1
    STR X10, [X9]
    MOV X9, X0                      // fd
    ADR X10, pipe_tab
    MOV X11, #0
.Lpc_find:
    LDR X12, [X10, #8]              // slot in use?
    CBZ X12, .Lpc_next
    LDR X12, [X10]
    CMP X12, X9
    B.EQ .Lpc_found
.Lpc_next:
    ADD X10, X10, #16
    ADD X11, X11, #1
    CMP X11, #PIPE_MAX
    B.LO .Lpc_find
    MOV X0, #-9                     // -EBADF: not a live popen fd
    B .Lpc_done
.Lpc_found:
    MOV X0, X9
    STP X10, X30, [SP, #-16]!
    BL platform_close_file          // close before waiting: child sees EOF.
    LDP X10, X30, [SP], #16         //   Through there, as the pipe can have
    CMN X0, #EBUSY                  //   been given stdout's number
    B.EQ .Lpc_done
    LDR X0, [X10, #8]               // child pid
    STR XZR, [X10, #8]              // free the slot
    ADR X1, sys_wstatus
    MOV X2, #0                      // options = 0
    MOV X3, #0                      // rusage = NULL
    MOV X8, #SYS_wait4
    SVC #0
    TBNZ X0, #63, .Lpc_done         // wait4 failed → -errno
    ADR X0, sys_wstatus             // WEXITSTATUS: (status >> 8) & 0xff
    LDR W0, [X0]
    ASR W0, W0, #8
    AND X0, X0, #0xff
.Lpc_done:
    ADR X9, break_hold
    STR XZR, [X9]
    RET

// platform_fstat ( X0=fd -- X0=size )
// Returns file size via fstat, or a negative errno if the fstat syscall fails.
.global platform_fstat
platform_fstat:
    STP X29, X30, [SP, #-16]!
    BL flush_if_stdout          // keeps X0-X2
    LDP X29, X30, [SP], #16
    // fstat(fd, &stat_buf)
    ADR X1, stat_buf
    MOV X8, #SYS_fstat
    SVC #0
    CMP X0, #0
    B.LT .Lfstat_done              // syscall failed → return -errno (in X0)
    // Extract st_size
    ADR X9, stat_buf
    LDR X0, [X9, #STAT_ST_SIZE]
.Lfstat_done:
    RET

// platform_getcwd ( X0=buf X1=size -- X0=n )
// Raw getcwd: fills buf with the absolute current working directory
// (NUL-terminated). Returns the number of bytes written including the NUL, or a
// negative errno on failure.
.global platform_getcwd
platform_getcwd:
    MOV X8, #SYS_getcwd
    SVC #0
    RET

// platform_self_exe ( X0=buf X1=cap -- X0=len or -errno )
// The absolute path of the running binary, read from /proc/self/exe. The
// result is NOT NUL-terminated -- readlink never terminates -- so the caller
// keeps the length. A truncated answer is indistinguishable from an exact fit,
// which is why the caller passes a buffer far larger than any real path.
//
// This is what lets an INSTALLED binary find core.fs and the docs without any
// environment: the install prefix is two directories above this path. Deriving
// it beats recording it at build time -- the tree stays relocatable, and the
// binary the suites test is byte-for-byte the one that gets installed.
//
// readlinkat, not readlink: ARM64 has no plain readlink syscall, so the `at`
// form is the one spelling that exists on both architectures.
//
// qemu-user answers with the GUEST binary's path rather than qemu's own
// (verified 2026-08-17), so the ARM64 suites exercise the same derivation the
// board does instead of silently taking a different branch.
.global platform_self_exe
platform_self_exe:
    MOV X2, X0                  // buf
    MOV X3, X1                  // bufsiz
    ADR X1, proc_self_exe
    MOV X0, #AT_FDCWD
    MOV X8, #SYS_readlinkat
    SVC #0
    RET

// platform_chdir ( X0=path -- X0=0 or -errno )
// Raw chdir: path is a NUL-terminated absolute or relative directory path.
.global platform_chdir
platform_chdir:
    MOV X8, #SYS_chdir
    SVC #0
    RET

// platform_exec_q ( X0=path -- X0=0 if runnable, else nonzero )
// "Is there a command here?" -- two questions, because either alone answers
// wrongly:
//   faccessat(X_OK)  can THIS process execute it (ownership, ACLs, mount
//                    flags), which mode bits alone cannot tell you. It tests
//                    the REAL uid, exactly as a shell's PATH search does.
//   newfstatat       is it a regular FILE. X_OK on a directory means
//                    "searchable", so /bin passes X_OK and `needs-cmd bin`
//                    would find a directory and report a command.
// Both follow symlinks, so a dangling link fails at the stat. AArch64 has no
// bare access(2) or stat(2); the *at forms are the only spelling.
.global platform_exec_q
platform_exec_q:
    // No frame: nothing here is a call, and the kernel preserves everything
    // but X0 across an SVC, so X9-X11 are free scratch.
    MOV X9, X0                      // keep pathname across both syscalls
    MOV X1, X0                      // pathname
    MOV X0, #AT_FDCWD
    MOV X2, #X_OK
    MOV X8, #SYS_faccessat
    SVC #0
    CBNZ X0, .Lexq_ret              // not executable → -errno
    MOV X0, #AT_FDCWD
    MOV X1, X9
    ADR X2, stat_buf
    MOV X3, #0                      // flags = 0 (follow symlinks)
    MOV X8, #SYS_newfstatat
    SVC #0
    CBNZ X0, .Lexq_ret              // stat failed → -errno
    ADR X9, stat_buf
    LDR W10, [X9, #STAT_ST_MODE]
    MOV W11, #S_IFMT
    AND W10, W10, W11
    MOV W11, #S_IFREG
    CMP W10, W11
    B.EQ .Lexq_ret                  // X0 is already 0 from the stat
    MOV X0, #1                      // executable, but not a regular file
.Lexq_ret:
    RET

// platform_mmap_file ( X0=fd X1=size -- X0=addr )
// Maps file with PROT_READ, MAP_PRIVATE.
.global platform_mmap_file
platform_mmap_file:
    MOV X5, #0                      // offset = 0
    MOV X4, X0                      // fd
    MOV X3, #MAP_PRIVATE_V          // flags
    MOV X2, #PROT_READ_V            // prot
    // X1 already = size (length)
    MOV X0, #0                      // addr = NULL
    MOV X8, #SYS_mmap
    SVC #0
    RET

// platform_ioctl ( X0=fd X1=request X2=argp -- X0=ret )
// Generic ioctl passthrough. Returns the kernel result (negative errno on fail).
.global platform_ioctl
platform_ioctl:
    MOV X8, #SYS_ioctl
    SVC #0
    RET

// platform_mmap_dev ( X0=fd X1=size X2=offset -- X0=addr )
// Shared read/write mapping of a device fd at a byte offset (device buffer).
.global platform_mmap_dev
platform_mmap_dev:
    MOV X4, X0                      // fd      -> arg5 (before clobbering X0)
    MOV X5, X2                      // offset  -> arg6 (before clobbering X2)
    // X1 already = size (arg2 length)
    MOV X0, #0                      // addr = NULL (arg1)
    MOV X2, #3                      // prot = PROT_READ|PROT_WRITE (arg3)
    MOV X3, #MAP_SHARED_V           // flags (arg4)
    MOV X8, #SYS_mmap
    SVC #0
    RET

// platform_mmap_anon ( X0=size -- X0=addr )
// Anonymous private read/write mapping (heap memory backed by no file). Returns
// the page-aligned base address, or a negative errno on failure (MAP_FAILED).
// Page-granular: the kernel rounds size up to a whole page.
.global platform_mmap_anon
platform_mmap_anon:
    MOV X1, X0                      // length = size
    MOV X0, #0                      // addr = NULL (let kernel choose)
    MOV X2, #(PROT_READ_V | PROT_WRITE_V)        // prot (data, no exec)
    MOV X3, #(MAP_PRIVATE_V | MAP_ANONYMOUS_V)   // flags
    MOV X4, #-1                     // fd = -1 (required for MAP_ANONYMOUS)
    MOV X5, #0                      // offset = 0
    MOV X8, #SYS_mmap
    SVC #0
    RET

// platform_munmap ( X0=addr X1=size -- )
.global platform_munmap
platform_munmap:
    MOV X8, #SYS_munmap
    SVC #0
    RET

// platform_prot_none(addr, len) -> 0 or -errno
// Make a page-aligned range unreadable and unwritable, so touching it faults.
// Used to fence a worker thread's stacks: without it an overflowing worker
// silently walks into the neighboring stack instead of dying loudly.
.global platform_prot_none
platform_prot_none:
    MOV X2, #0                      // PROT_NONE
    MOV X8, #226                    // SYS_mprotect
    SVC #0
    RET

// ---------- FFI: dynamic libraries ----------
// The one place the platform layer calls the C library instead of the kernel:
// loading shared libraries needs ld.so, which only libc's dlopen/dlsym reach.

.equ RTLD_NOW, 2

// platform_dlopen ( X0=zpath -- X0=handle or 0 )
// zpath is a NUL-terminated library name/path (e.g. "libSDL3.so.0").
.global platform_dlopen
platform_dlopen:
    STP X29, X30, [SP, #-16]!
    MOV X29, SP
    MOV X1, #RTLD_NOW
    BL dlopen
    LDP X29, X30, [SP], #16
    RET

// platform_dlsym ( X0=handle X1=zname -- X0=fnptr or 0 )
.global platform_dlsym
platform_dlsym:
    STP X29, X30, [SP, #-16]!
    MOV X29, SP
    BL dlsym
    LDP X29, X30, [SP], #16
    RET

// platform_close_file ( X0=fd -- X0=0 or -errno )
.global platform_close_file
platform_close_file:
    CMP X0, #STDOUT
    B.NE 2f
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBZ X9, 1f
    STP X29, X30, [SP, #-16]!
    BL platform_unbuffered          // nothing may be saved for a closed stdout
    LDP X29, X30, [SP], #16         //   (keeps X0)
    B 2f
    // A worker cannot send what the REPL thread has saved, so it may not close
    // stdout while there is saving. See platform_buffered for the order here.
1:  ADR X9, out_closing
4:  LDAXR X10, [X9]
    ADD X10, X10, #1
    STLXR W11, X10, [X9]
    CBNZ W11, 4b
    DMB ISH
    ADR X10, out_want
    LDAR X10, [X10]
    CBNZ X10, 3f
    MOV X8, #SYS_close
    SVC #0
    B 5f
3:  MOV X0, #-EBUSY
5:  ADR X9, out_closing
6:  LDAXR X10, [X9]
    SUB X10, X10, #1
    STLXR W11, X10, [X9]
    CBNZ W11, 6b
    RET
2:
    MOV X8, #SYS_close
    SVC #0
    RET

// platform_read_file ( X0=fd X1=buf X2=count -- X0=bytes read or -errno )
// Single read() of up to count bytes. X0 is 0 at end of file.
.global platform_read_file
platform_read_file:
    CMP X0, #STDOUT                 // waiting on the terminal, or reading back
    B.HI 1f                         //   what was printed; not any other file
    STP X29, X30, [SP, #-16]!
    BL platform_flush               // keeps X0-X2
    LDP X29, X30, [SP], #16
1:
    MOV X8, #SYS_read
    SVC #0
    RET

// platform_getdents ( X0=fd X1=buf X2=count -- X0=bytes or -errno )
// getdents64: read directory entries (linux_dirent64 records) into buf. X0 is
// the bytes filled, 0 at end of the directory, or a negative errno. The fd must
// be a directory opened read-only (open-file with R/O works on Linux).
.global platform_getdents
platform_getdents:
    MOV X8, #SYS_getdents64
    SVC #0
    RET

// ---------- Facility Platform Functions ----------

.equ SYS_nanosleep, 101
.equ TIOCGWINSZ,    0x5413

// platform_key_ready ( -- X0=flag )
// Non-blocking check if a key is available on stdin.
.global platform_key_ready
platform_key_ready:
    STP X29, X30, [SP, #-16]!
    BL platform_flush
    SUB SP, SP, #16
    STR XZR, [SP]                   // zero the count
    MOV X8, #SYS_ioctl
    MOV X0, #STDIN
    MOV X1, #FIONREAD
    MOV X2, SP
    SVC #0
    CMP X0, #0
    B.LT .Lkr_none
    LDR W0, [SP]                    // count of bytes available
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET
.Lkr_none:
    MOV X0, #0
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET

// platform_ms ( X0=milliseconds -- )
// Sleep for the given number of milliseconds.
.global platform_ms
platform_ms:
    STP X29, X30, [SP, #-16]!
    BL platform_flush               // keeps X0
    SUB SP, SP, #16                 // timespec: tv_sec(8), tv_nsec(8)
    // tv_sec = ms / 1000
    MOV X1, #1000
    UDIV X2, X0, X1                 // X2 = seconds
    MSUB X3, X2, X1, X0            // X3 = remainder ms
    STR X2, [SP]                    // tv_sec
    // tv_nsec = (ms % 1000) * 1000000
    MOV X4, #0x4240
    MOVK X4, #0xF, LSL #16          // X4 = 1000000
    MUL X3, X3, X4
    STR X3, [SP, #8]               // tv_nsec
    MOV X8, #SYS_nanosleep
    MOV X0, SP                      // req
    MOV X1, #0                      // rem = NULL
    SVC #0
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET

// platform_page ( -- )
// Clear screen using ANSI escape sequences.
.global platform_page
platform_page:
    STP X29, X30, [SP, #-16]!
    ADR X0, ansi_page
    MOV X1, #ansi_page_len
    BL platform_write
    LDP X29, X30, [SP], #16
    RET

// platform_at_xy ( X0=col X1=row -- )
// Move cursor using ANSI escape sequence ESC[row+1;col+1H.
.global platform_at_xy
platform_at_xy:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    ADD X23, X0, #1                 // col+1 (1-based)
    ADD X24, X1, #1                 // row+1 (1-based)
    SUB SP, SP, #32                 // buffer

    // Build ESC[row;colH
    MOV X0, SP
    MOV W9, #0x1b                   // ESC
    STRB W9, [X0], #1
    MOV W9, #'['
    STRB W9, [X0], #1

    // Convert row to decimal
    MOV X1, X24
    BL .Latxy_itoa_arm64

    MOV W9, #';'
    STRB W9, [X0], #1

    // Convert col to decimal
    MOV X1, X23
    BL .Latxy_itoa_arm64

    MOV W9, #'H'
    STRB W9, [X0], #1

    // Write escape sequence
    MOV X1, X0
    MOV X0, SP
    SUB X1, X1, X0                  // length
    BL platform_write

    ADD SP, SP, #32
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// Helper: write unsigned integer X1 as decimal to [X0], advance X0
.Latxy_itoa_arm64:
    STP X29, X30, [SP, #-16]!
    SUB SP, SP, #32                 // temp digit buffer
    MOV X2, #0                      // digit count
    MOV X3, SP
    MOV X4, #10
.Latxy_div:
    UDIV X5, X1, X4
    MSUB X6, X5, X4, X1            // X6 = remainder
    ADD W6, W6, #'0'
    STRB W6, [X3, X2]
    ADD X2, X2, #1
    MOV X1, X5
    CBNZ X1, .Latxy_div
    // Digits are in reverse — emit backwards
    SUB X2, X2, #1
.Latxy_emit:
    LDRB W6, [X3, X2]
    STRB W6, [X0], #1
    SUBS X2, X2, #1
    B.GE .Latxy_emit
    ADD SP, SP, #32
    LDP X29, X30, [SP], #16
    RET

// platform_screen_width ( -- X0=cols )
// Query terminal width. Default 80 on failure.
.global platform_screen_width
platform_screen_width:
    STP X29, X30, [SP, #-16]!
    SUB SP, SP, #16
    MOV X8, #SYS_ioctl
    MOV X0, #STDOUT
    MOV X1, #TIOCGWINSZ
    MOV X2, SP
    SVC #0
    CMP X0, #0
    B.LT .Lsw_def
    LDRH W0, [SP, #2]              // ws_col at offset 2
    CBZ W0, .Lsw_def
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET
.Lsw_def:
    MOV X0, #80
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET

// platform_screen_height ( -- X0=rows )
// Query terminal height. Default 25 on failure.
.global platform_screen_height
platform_screen_height:
    STP X29, X30, [SP, #-16]!
    SUB SP, SP, #16
    MOV X8, #SYS_ioctl
    MOV X0, #STDOUT
    MOV X1, #TIOCGWINSZ
    MOV X2, SP
    SVC #0
    CMP X0, #0
    B.LT .Lsh_def
    LDRH W0, [SP]                   // ws_row at offset 0
    CBZ W0, .Lsh_def
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET
.Lsh_def:
    MOV X0, #25
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET

// ---------- MS@ (Millisecond Timestamp) ----------
// platform_ms_get ( -- X0=milliseconds )
// Returns monotonic milliseconds via clock_gettime(CLOCK_MONOTONIC).
.global platform_ms_get
platform_ms_get:
    STP X29, X30, [SP, #-16]!
    SUB SP, SP, #16                 // timespec: tv_sec(8), tv_nsec(8)
    MOV X0, #CLOCK_MONOTONIC
    MOV X1, SP
    MOV X8, #SYS_clock_gettime
    SVC #0
    // ms = tv_sec * 1000 + tv_nsec / 1000000
    LDR X0, [SP]                    // tv_sec
    MOV X1, #1000
    MUL X0, X0, X1                  // tv_sec * 1000
    LDR X2, [SP, #8]               // tv_nsec
    MOV X3, #0x4240
    MOVK X3, #0xF, LSL #16          // X3 = 1000000
    UDIV X2, X2, X3                 // tv_nsec / 1000000
    ADD X0, X0, X2                  // total ms
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET

// ---------- Cursor Visibility ----------
// platform_cursor_off ( -- )
// Hide cursor using ANSI escape sequence ESC[?25l.
.global platform_cursor_off
platform_cursor_off:
    STP X29, X30, [SP, #-16]!
    ADR X0, ansi_cursor_off
    MOV X1, #ansi_cursor_off_len
    BL platform_write
    LDP X29, X30, [SP], #16
    RET

// platform_cursor_on ( -- )
// Show cursor using ANSI escape sequence ESC[?25h.
.global platform_cursor_on
platform_cursor_on:
    STP X29, X30, [SP, #-16]!
    ADR X0, ansi_cursor_on
    MOV X1, #ansi_cursor_on_len
    BL platform_write
    LDP X29, X30, [SP], #16
    RET

// ---------- TEXT ATTRIBUTES ----------
// platform_text_attr ( X0=code -- )
// Semantic text-attribute request; each platform maps codes to its own
// attribute mechanism (ANSI SGR here; a framebuffer target would set hardware
// attributes). Codes: 0-15 = foreground color (VGA/QBasic palette, full 16),
// 16 = bold on, 17 = reverse video on, 18 = reset all attributes, 19 = italic
// on, 20-35 = background color (the same palette). NO-OP when stdout is not a
// terminal, so piped/redirected output never contains escape bytes. Unknown
// codes are ignored.
.global platform_text_attr
platform_text_attr:
    CMP X0, #35
    B.HI .Lattr_done                // unknown code: ignore
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X23, X0                     // X23 = code
    MOV X0, #STDOUT
    BL platform_isatty
    CBZ X0, .Lattr_ret              // not a terminal: emit nothing
    SUB SP, SP, #16
    MOV X0, SP                      // build ESC [ ... m on the stack
    MOV W9, #0x1b
    STRB W9, [X0], #1
    MOV W9, #'['
    STRB W9, [X0], #1
    MOV W24, #0                     // foreground: nothing to add
    CMP X23, #20
    B.LO 3f
    SUB X23, X23, #20               // background: the same color, 10 further on
    MOV W24, #10
    B 4f
3:  CMP X23, #16
    B.HS .Lattr_mode
    // Color 0-15: VGA order -> ANSI 30-37, bright (8-15) -> 90-97; as a
    // background 40-47 and 100-107.
4:  ADR X10, vga_ansi_fg
    AND X11, X23, #7
    LDRB W12, [X10, X11]            // base ANSI code 30-37
    ADD W12, W12, W24
    CMP X23, #8
    B.LO 1f
    ADD W12, W12, #60               // bright variant
1:  CMP W12, #100
    B.LO 2f
    MOV W9, #'1'                    // 100-107: a third digit in front
    STRB W9, [X0], #1
    SUB W12, W12, #100
2:  MOV W13, #10                    // two decimal digits
    UDIV W14, W12, W13              // tens
    MSUB W15, W14, W13, W12         // ones
    ADD W14, W14, #'0'
    ADD W15, W15, #'0'
    STRB W14, [X0], #1
    STRB W15, [X0], #1
    MOV W9, #'m'
    STRB W9, [X0], #1
    B .Lattr_write
.Lattr_mode:
    // 16/17/18/19 -> ESC[1m bold / ESC[7m reverse / ESC[0m reset / ESC[3m italic
    ADR X10, attr_mode_ch
    SUB X11, X23, #16
    LDRB W12, [X10, X11]
    STRB W12, [X0], #1
    MOV W9, #'m'
    STRB W9, [X0], #1
.Lattr_write:
    MOV X1, X0
    MOV X0, SP
    SUB X1, X1, X0                  // length
    BL platform_write
    ADD SP, SP, #16
.Lattr_ret:
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
.Lattr_done:
    RET

// ---------- ANSI Escape Sequences ----------
.section .rodata
// VGA/QBasic color order (black blue green cyan red magenta brown gray)
// mapped to the ANSI SGR foreground codes.
vga_ansi_fg:
    .byte 30, 34, 32, 36, 31, 35, 33, 37
attr_mode_ch:
    .ascii "1703"                   // bold, reverse, reset, italic SGR digits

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

// Nothing here needs an executable stack. The linker asks for one unless every
// object file says so.
.section .note.GNU-stack,"",%progbits
