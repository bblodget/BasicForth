// BasicForth — Test Helper (ARM64)
// Copyright (C) 2026 Brandon Blodget
// SPDX-License-Identifier: GPL-2.0-only
//
// Bridge between C test harness and assembly primitives.
// Provides call_primitive(), init_engine(), and platform/error stubs.
//
// The C side has the whole data stack in memory, DSP pointing to the top item, on
// both architectures. The engine here has:
//   X19 = DSP (points to the second item; sp0 when empty), X20 = the top item
//   X21 = code pointer, X22 = LATEST
// So call_primitive moves the other items over by a cell, there and back.

.equ CELL, 8
.include "stack.inc"

// call_primitive(fn, dsp_in, dsp_out_ptr)
//   X0 = function pointer to call
//   X1 = DSP value to set (X19)
//   X2 = pointer to store DSP result
.global call_primitive
call_primitive:
    STP X29, X30, [SP, #-16]!
    STP X19, X20, [SP, #-16]!
    STP X21, X22, [SP, #-16]!
    STP X23, X24, [SP, #-16]!

    // Save output pointer in callee-saved reg
    MOV X23, X2                 // X23 = dsp_out_ptr

    // Set engine registers
    MOV X19, X1                 // DSP
    MRS X9, TPIDR_EL0
    ADD X9, X9, #:tprel_hi12:sp0, LSL #12
    ADD X9, X9, #:tprel_lo12_nc:sp0
    LDR X24, [X9]               // X24 = sp0
    MOV X20, XZR
    CMP X19, X24
    B.HS 2f                     // empty
    LDR X20, [X19]              // the top item
    ADD X10, X19, #CELL         // and the others one cell down
1:  CMP X10, X24
    B.HS 2f
    LDR X9, [X10]
    STUR X9, [X10, #-CELL]
    ADD X10, X10, #CELL
    B 1b
2:
    // X21 (code pointer) and X22 (LATEST) preserved from init_engine

    // Call the primitive
    BLR X0

    // Store result, with everything in memory again
    SUB X10, X24, #CELL         // from the bottom, one cell up
1:  CMP X10, X19
    B.LS 2f
    LDUR X9, [X10, #-CELL]
    STR X9, [X10], #-CELL
    B 1b
2:  B.NE 3f                     // empty
    STR X20, [X19]
3:  STR X19, [X23]              // *dsp_out = DSP

    LDP X23, X24, [SP], #16
    LDP X21, X22, [SP], #16
    LDP X19, X20, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// init_engine(latest_val): every region empty, the chains as the list has it, and
//   X0 = LATEST value (X22)
.global init_engine
init_engine:
    STP X29, X30, [SP, #-16]!
    MOV X22, X0
    BL regions_init
    ADRP X21, code_base
    LDR X21, [X21, :lo12:code_base]
    BL chains_init
    LDP X29, X30, [SP], #16
    RET

// ---------- Platform stubs ----------

.global platform_emit
platform_emit:
    RET

.global platform_buffered
platform_buffered:
    RET

.global platform_unbuffered
platform_unbuffered:
    RET

.global platform_flush
platform_flush:
    RET

.global platform_key
platform_key:
    MOV X0, #0
    RET

.global platform_key_or_eof
platform_key_or_eof:
    MOV X0, #-1
    RET

.global repl_refill
repl_refill:
    MOV X0, #0
    RET

.global platform_raw_mode
platform_raw_mode:
    RET

.global platform_write
platform_write:
    RET

// The unit tests run without a saved envp, so every name reads as unset.
.global platform_getenv
platform_getenv:
    MOV X0, #0
    MOV X1, #0
    RET

// Always "no entropy available": the unit tests must not depend on a syscall,
// and the caller's clock fallback is the path this exercises.
.global platform_sigstack
platform_sigstack:
    MOV X0, #0
    RET

.global platform_random
platform_random:
    MOV X0, #0
    MOV X1, #1
    RET

.global platform_write_fd
platform_write_fd:
    RET

.global platform_write_err
platform_write_err:
    RET

.global platform_bye
platform_bye:
    RET

.global platform_exit
platform_exit:
    RET

.global platform_open_file
platform_open_file:
    MOV X0, #-2                     // return -ENOENT
    RET

.global platform_open_file_mode
platform_open_file_mode:
    MOV X0, #-2                     // return -ENOENT
    RET

.global platform_create_file
platform_create_file:
    MOV X0, #-2                     // return -ENOENT
    RET

.global platform_read_file
platform_read_file:
    MOV X0, #0                      // return 0 (EOF)
    RET

.global platform_getdents
platform_getdents:
    MOV X0, #0                      // return 0 (end of directory)
    RET

.global platform_fstat
platform_fstat:
    MOV X0, #0
    RET

.global platform_getcwd
platform_getcwd:
    MOV X0, #-1                     // return error → make_absolute keeps relative path
    RET

.global platform_chdir
platform_chdir:
    MOV X0, #0                      // pretend success
    RET

.global platform_exec_q
platform_exec_q:
    MOV X0, #-2                     // -ENOENT: nothing is executable in the unit tests
    RET

.global platform_mmap_file
platform_mmap_file:
    MOV X0, #-1                     // return MAP_FAILED
    RET

.global platform_mmap_anon
platform_mmap_anon:
    MOV X0, #-1                     // return MAP_FAILED
    RET

.global platform_munmap
platform_munmap:
    RET

.global platform_prot_none
platform_prot_none:
    RET

.global platform_ioctl
platform_ioctl:
    MOV X0, #-1                     // return error
    RET

.global platform_mmap_dev
platform_mmap_dev:
    MOV X0, #-1                     // return MAP_FAILED
    RET

.global platform_dlopen
platform_dlopen:
    MOV X0, #0                      // return NULL (no dynamic loading in unit tests)
    RET

.global platform_dlsym
platform_dlsym:
    MOV X0, #0                      // return NULL
    RET

.global platform_rename
platform_rename:
    MOV X0, #0                      // return 0 (success)
    RET

.global platform_delete
platform_delete:
    MOV X0, #0                      // return 0 (success)
    RET

.global platform_seek
platform_seek:
    MOV X0, X1                      // return the offset asked for
    RET

.global platform_system
platform_system:
    MOV X0, #0                      // return status 0 (not exercised by unit tests)
    RET

.global platform_popen
platform_popen:
    MOV X0, #-9                     // -EBADF: no pipes in the unit harness
    RET

.global platform_pclose
platform_pclose:
    MOV X0, #-9                     // -EBADF: no pipes in the unit harness
    RET

.global platform_isatty
platform_isatty:
    MOV X0, #0                      // not a tty (unit tests run headless)
    RET

.global platform_close_file
platform_close_file:
    RET

.global platform_key_ready
platform_key_ready:
    MOV X0, #0
    RET

.global platform_ms
platform_ms:
    RET

.global platform_page
platform_page:
    RET

.global platform_at_xy
platform_at_xy:
    RET

.global platform_text_attr
platform_text_attr:
    RET

.global platform_screen_width
platform_screen_width:
    MOV X0, #80
    RET

.global platform_screen_height
platform_screen_height:
    MOV X0, #25
    RET

// BASICFORTH_PATH variables (defined in main.s, needed by forth_included)
.data
.align 3
.global basicforth_path
basicforth_path:
    .quad 0
.global basicforth_path_len
basicforth_path_len:
    .quad 0
.global basicforth_docs
basicforth_docs:
    .quad 0
.global basicforth_docs_len
basicforth_docs_len:
    .quad 0
.global arg_count
arg_count:
    .quad 0
.global arg_base
arg_base:
    .quad 0
.global startup_dir_len
startup_dir_len:
    .quad 0
.global startup_dir
startup_dir:
    .space 1024
.global home_ptr
home_ptr:
    .quad 0
.global home_len
home_len:
    .quad 0

.text
.global platform_ms_get
platform_ms_get:
    MOV X0, #12345
    RET

.global platform_cursor_off
platform_cursor_off:
    RET

.global platform_cursor_on
platform_cursor_on:
    RET

// I-cache flush for compiled code (same as platform_linux.s).
// Needed by compiler tests that execute code written to the code region.
// Reads CTR_EL0 to determine cache line sizes (varies by CPU).
.global platform_flush_icache
platform_flush_icache:
    MRS X3, CTR_EL0
    UBFX X4, X3, #16, #4
    MOV X5, #4
    LSL X4, X5, X4                  // X4 = D-cache line size
    // Start at the line the range begins in: stepping by the line size from an
    // unaligned start misses the last line of the range (see platform_linux.s).
    SUB X6, X4, #1
    BIC X2, X0, X6
1:  DC CVAU, X2
    ADD X2, X2, X4
    CMP X2, X1
    B.LO 1b
    DSB ISH
    UBFX X4, X3, #0, #4
    LSL X4, X5, X4                  // X4 = I-cache line size
    SUB X6, X4, #1
    BIC X2, X0, X6
2:  IC IVAU, X2
    ADD X2, X2, X4
    CMP X2, X1
    B.LO 2b
    DSB ISH
    ISB
    RET

// --- Return stack test wrappers ---
// These call >R / R> / R@ within a single stack frame so the return
// stack context is correct. Called via call_primitive like any other word.

// test_to_r_r_from: ( x -- x )  round-trip through return stack
.global test_to_r_r_from
test_to_r_r_from:
    STP X29, X30, [SP, #-16]!
    BL forth_to_r               // data->return
    BL forth_r_from             // return->data
    LDP X29, X30, [SP], #16
    RET

// test_to_r_r_fetch_r_from: ( x -- x x )  >R R@ R> leaves copy + original
.global test_to_r_r_fetch_r_from
test_to_r_r_fetch_r_from:
    STP X29, X30, [SP, #-16]!
    BL forth_to_r               // data->return
    BL forth_r_fetch            // copy to data (non-destructive)
    BL forth_r_from             // return->data
    LDP X29, X30, [SP], #16
    RET

// test_two_r_forms: ( x1 x2 -- r1 r2 r3 r4 y1 y2 z1 z2 )
// 2>R, then 2R@, then R@ R> R> and again with 2R>: what the pair words leave
// where the single ones can see it, and the other way round.
.global test_two_r_forms
test_two_r_forms:
    STP X29, X30, [SP, #-16]!
    BL forth_two_to_r           // ( ) ( R: x1 x2 )
    BL forth_two_r_fetch        // x1 x2
    BL forth_r_from             // x2
    BL forth_r_from             // x1
    LDP X9, X10, [X19, #8]      // X9 = x2, X10 = x1, from the 2R@
    PUSH X9
    PUSH X10                    // ( ... x2 x1 ), so >R >R puts x2 on top
    BL forth_to_r
    BL forth_to_r
    BL forth_two_r_fetch        // x1 x2
    BL forth_two_r_from         // x1 x2
    LDP X29, X30, [SP], #16
    RET

// --- CATCH/THROW test xts ---
// Only caught throws are unit-testable: an uncaught throw jumps to the
// repl_loop stub with an unwound stack. Uncaught behavior is covered by
// the integration suite.

// test_throw7: ( -- )  throw 7
.global test_throw7
test_throw7:
    MOV X9, #7
    PUSH X9
    B forth_throw

// Two words laid out as DEFER lays one out, in memory that can be written: the
// address of the record, the stub, and the record: the action, and where the stub
// goes on to, which must be forth_execute. The second one's goes somewhere else.
.data
.balign 8
.quad test_defer_word_record
.global test_defer_word
test_defer_word:
    LDR X9, test_defer_word-8
    SAVE_TOP
    LDP X20, X10, [X9]
    BR X10
test_defer_word_record:
    .quad 11
    .quad forth_execute
.quad test_not_defer_word_record
.global test_not_defer_word
test_not_defer_word:
    LDR X9, test_not_defer_word-8
    SAVE_TOP
    LDP X20, X10, [X9]
    BR X10
test_not_defer_word_record:
    .quad 11
    .quad forth_dup
.text

// test_throw_deep: ( -- )  push two cells of garbage, then throw 9 —
// CATCH must restore the pre-CATCH stack depth.
.global test_throw_deep
test_throw_deep:
    MOV X9, #111
    PUSH X9
    MOV X9, #222
    PUSH X9
    MOV X9, #9
    PUSH X9
    B forth_throw

// Error handler stubs — set a flag so C tests can detect guard triggers.
.data
.global error_flag
error_flag:
    .quad 0                     // 0=none, 1=underflow, 2=overflow, 3=dict_full, 4=string_full, 5=code_full, 6=data_full

.text
.global stack_underflow
stack_underflow:
    ADR X9, error_flag
    MOV X10, #1
    STR X10, [X9]
    RET

.global stack_overflow
stack_overflow:
    ADR X9, error_flag
    MOV X10, #2
    STR X10, [X9]
    RET

.global dict_full
dict_full:
    ADR X9, error_flag
    MOV X10, #3
    STR X10, [X9]
    RET

.global data_full
data_full:
    ADR X9, error_flag
    MOV X10, #6
    STR X10, [X9]
    RET

.global code_full
code_full:
    ADR X9, error_flag
    MOV X10, #5
    STR X10, [X9]
    RET

.global string_full
string_full:
    ADR X9, error_flag
    MOV X10, #4
    STR X10, [X9]
    RET

.global repl_loop
repl_loop:
    RET

// (version-str) lives in main.s (needs version.inc); stub it for the unit-test
// link. Pushes a fixed test string so the data-stack discipline stays correct.
.data
hv_str: .ascii "BasicForth (test)\n"
.equ hv_len, . - hv_str
.text
.global forth_version_str
forth_version_str:
    ADR X9, hv_str
    PUSH X9
    MOV X9, #hv_len
    PUSH X9
    RET

// Data symbol owned by platform_linux.s in the real binary: the owed-newline
// flag ACCEPT sets instead of echoing a newline. Writable here — forth_accept
// stores to it — and never read, since this harness has no terminal.
.data
.balign 8
// THROW checks whether a saved source line lies in here (main.s).
.global refill_bufs, refill_bufs_end
refill_bufs: .quad 0
refill_bufs_end:

.global pending_nl
pending_nl: .quad 0
// forth_bye reads it (main.s owns the real one): never a command-line script here.
.global script_running
script_running: .quad 0
.text

// What an uncaught Ctrl-C prints (platform_linux.s). No terminal here.
.global platform_break_report
platform_break_report:
    RET


// Nothing here needs an executable stack. The linker asks for one unless every
// object file says so.
.section .note.GNU-stack,"",%progbits
