# BasicForth — Test Helper (x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Bridge between C test harness and assembly primitives.
# Provides call_primitive(), init_engine(), and platform/error stubs.
#
# The C side has the whole data stack in memory, DSP pointing to the top item, on
# both architectures. The engine here has:
#   R15 = DSP (points to the second item; sp0 when empty), R14 = the top item
#   R13 = code pointer, R12 = LATEST
# So call_primitive moves the other items over by a cell, there and back.

.equ CELL, 8
.include "stack.inc"

# call_primitive(fn, dsp_in, dsp_out_ptr)
#   RDI = function pointer to call
#   RSI = DSP value to set (R15)
#   RDX = pointer to store DSP result
.global call_primitive
call_primitive:
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15

    # Save output pointer in callee-saved reg
    mov %rdx, %rbx              # RBX = dsp_out_ptr

    # Set engine registers
    mov %rsi, %r15              # DSP
    mov %fs:sp0@tpoff, %rbp     # RBP = sp0
    xor %r14d, %r14d
    cmp %rbp, %r15
    jae 2f                      # empty
    mov (%r15), %r14            # the top item
    lea CELL(%r15), %rcx        # and the others one cell down
1:  cmp %rbp, %rcx
    jae 2f
    mov (%rcx), %rax
    mov %rax, -CELL(%rcx)
    add $CELL, %rcx
    jmp 1b
2:
    # R13 (code pointer) and R12 (LATEST) preserved from init_engine

    # Call the primitive
    call *%rdi

    # Store result, with everything in memory again
    lea -CELL(%rbp), %rcx       # from the bottom, one cell up
1:  cmp %r15, %rcx
    jbe 2f
    mov -CELL(%rcx), %rax
    mov %rax, (%rcx)
    sub $CELL, %rcx
    jmp 1b
2:  jne 3f                      # empty
    mov %r14, (%r15)
3:  mov %r15, (%rbx)            # *dsp_out = DSP

    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret

# init_engine(latest_val): every region empty, the chains as the list has it, and
#   RDI = LATEST value (R12)
.global init_engine
init_engine:
    mov %rdi, %r12
    call regions_init
    mov code_base(%rip), %r13
    jmp chains_init

# ---------- Platform stubs ----------
# These satisfy linker references from core.o.
# Not exercised by unit tests.

.global platform_emit
platform_emit:
    ret

.global platform_buffered
platform_buffered:
    ret

.global platform_unbuffered
platform_unbuffered:
    ret

.global platform_flush
platform_flush:
    ret

.global platform_key
platform_key:
    xor %edi, %edi
    ret

.global platform_key_or_eof
platform_key_or_eof:
    mov $-1, %rdi
    ret

.global repl_refill
repl_refill:
    xor %eax, %eax
    ret

.global platform_raw_mode
platform_raw_mode:
    ret

.global platform_write
platform_write:
    ret

# The unit tests run without a saved envp, so every name reads as unset.
.global platform_getenv
platform_getenv:
    xor %eax, %eax
    xor %edx, %edx
    ret

# Always "no entropy available": the unit tests must not depend on a syscall,
# and the caller's clock fallback is the path this exercises.
.global platform_sigstack
platform_sigstack:
    xor %eax, %eax
    ret

.global platform_random
platform_random:
    xor %eax, %eax
    mov $1, %edx
    ret

.global platform_write_fd
platform_write_fd:
    ret

.global platform_write_err
platform_write_err:
    ret

.global platform_bye
platform_bye:
    ret

.global platform_exit
platform_exit:
    ret

.global platform_open_file
platform_open_file:
    mov $-2, %rax               # return -ENOENT
    ret

.global platform_open_file_mode
platform_open_file_mode:
    mov $-2, %rax               # return -ENOENT
    ret

.global platform_create_file
platform_create_file:
    mov $-2, %rax               # return -ENOENT
    ret

.global platform_read_file
platform_read_file:
    xor %eax, %eax              # return 0 (EOF)
    ret

.global platform_getdents
platform_getdents:
    xor %eax, %eax              # return 0 (end of directory)
    ret

.global platform_fstat
platform_fstat:
    xor %eax, %eax
    ret

.global platform_getcwd
platform_getcwd:
    mov $-1, %rax               # return error → make_absolute keeps relative path
    ret

.global platform_mmap_file
platform_mmap_file:
    mov $-1, %rax               # return MAP_FAILED
    ret

.global platform_mmap_anon
platform_mmap_anon:
    mov $-1, %rax               # return MAP_FAILED
    ret

.global platform_munmap
platform_munmap:
    ret

.global platform_prot_none
platform_prot_none:
    ret

.global platform_ioctl
platform_ioctl:
    mov $-1, %rax               # return error
    ret

.global platform_mmap_dev
platform_mmap_dev:
    mov $-1, %rax               # return MAP_FAILED
    ret

.global platform_dlopen
platform_dlopen:
    xor %eax, %eax              # return NULL (no dynamic loading in unit tests)
    ret

.global platform_dlsym
platform_dlsym:
    xor %eax, %eax              # return NULL
    ret

.global platform_rename
platform_rename:
    xor %eax, %eax              # return 0 (success)
    ret

.global platform_delete
platform_delete:
    xor %eax, %eax              # return 0 (success)
    ret

.global platform_seek
platform_seek:
    mov %rsi, %rax              # return the offset asked for
    ret

.global platform_system
platform_system:
    xor %eax, %eax              # return status 0 (not exercised by unit tests)
    ret

.global platform_popen
platform_popen:
    mov $-9, %rax               # -EBADF: no pipes in the unit harness
    ret

.global platform_pclose
platform_pclose:
    mov $-9, %rax               # -EBADF: no pipes in the unit harness
    ret

.global platform_isatty
platform_isatty:
    xor %eax, %eax              # not a tty (unit tests run headless)
    ret

.global platform_close_file
platform_close_file:
    ret

.global platform_key_ready
platform_key_ready:
    xor %edi, %edi
    ret

.global platform_ms
platform_ms:
    ret

.global platform_page
platform_page:
    ret

.global platform_at_xy
platform_at_xy:
    ret

.global platform_text_attr
platform_text_attr:
    ret

.global platform_screen_width
platform_screen_width:
    mov $80, %eax
    ret

.global platform_screen_height
platform_screen_height:
    mov $25, %eax
    ret

.global platform_chdir
platform_chdir:
    xor %eax, %eax              # pretend success
    ret

.global platform_exec_q
platform_exec_q:
    mov $-2, %rax               # -ENOENT: nothing is executable in the unit tests
    ret

# BASICFORTH_PATH variables (defined in main.s, needed by forth_included)
.data
.align 8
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
    mov $12345, %eax
    ret

.global platform_cursor_off
platform_cursor_off:
    ret

.global platform_cursor_on
platform_cursor_on:
    ret

# --- Return stack test wrappers ---
# These call >R / R> / R@ within a single stack frame so the return
# stack context is correct. Called via call_primitive like any other word.

# test_to_r_r_from: ( x -- x )  round-trip through return stack
.global test_to_r_r_from
test_to_r_r_from:
    call forth_to_r             # data->return
    call forth_r_from           # return->data
    ret

# test_to_r_r_fetch_r_from: ( x -- x x )  >R R@ R> leaves copy + original
.global test_to_r_r_fetch_r_from
test_to_r_r_fetch_r_from:
    call forth_to_r             # data->return
    call forth_r_fetch          # copy to data (non-destructive)
    call forth_r_from           # return->data
    ret

# test_two_r_forms: ( x1 x2 -- r1 r2 r3 r4 y1 y2 z1 z2 )
# 2>R, then 2R@, then R@ R> R> and again with 2R>: what the pair words leave
# where the single ones can see it, and the other way round.
.global test_two_r_forms
test_two_r_forms:
    call forth_two_to_r         # ( ) ( R: x1 x2 )
    call forth_two_r_fetch      # x1 x2
    call forth_r_from           # x2
    call forth_r_from           # x1
    mov 8(%r15), %rcx           # x2, from the 2R@
    mov 16(%r15), %rax          # x1
    DPUSH %rcx                   # and again, by >R >R this time:
    DPUSH %rax                   # ( ... x2 x1 ), so >R >R puts x2 on top
    call forth_to_r
    call forth_to_r
    call forth_two_r_fetch      # x1 x2
    call forth_two_r_from       # x1 x2
    ret

# --- CATCH/THROW test xts ---
# Only caught throws are unit-testable: an uncaught throw jumps to the
# repl_loop stub with an unwound stack. Uncaught behavior is covered by
# the integration suite.

# test_throw7: ( -- )  throw 7
.global test_throw7
test_throw7:
    DPUSH $7
    jmp forth_throw

# Two words laid out as DEFER lays one out, in memory that can be written: the
# address of the record, the stub, and the record: the action, and where the stub
# goes on to, which must be forth_execute. The second one's goes somewhere else.
.data
.balign 8
.quad test_defer_word_record
.global test_defer_word
test_defer_word:
    SAVE_TOP
    mov test_defer_word_record(%rip), %r14
    jmp *test_defer_word_record+8(%rip)
.balign 8
test_defer_word_record:
    .quad 11
    .quad forth_execute
.quad test_not_defer_word_record
.global test_not_defer_word
test_not_defer_word:
    SAVE_TOP
    mov test_not_defer_word_record(%rip), %r14
    jmp *test_not_defer_word_record+8(%rip)
.balign 8
test_not_defer_word_record:
    .quad 11
    .quad forth_dup
.text

# test_throw_deep: ( -- )  push two cells of garbage, then throw 9 —
# CATCH must restore the pre-CATCH stack depth.
.global test_throw_deep
test_throw_deep:
    DPUSH $111
    DPUSH $222
    DPUSH $9
    jmp forth_throw

# Error handler stubs for test harness.
# Guard pages don't exist in the test binary, so stack_underflow/overflow
# are stubs. The _full ones are what CHECK_CODE and its kin go to.
.data
.global error_flag
error_flag:
    .quad 0                     # 0=none, 1=underflow, 2=overflow, 3=dict_full, 4=string_full, 5=code_full, 6=data_full

.text
.global stack_underflow
stack_underflow:
    movq $1, error_flag(%rip)
    ret

.global stack_overflow
stack_overflow:
    movq $2, error_flag(%rip)
    ret

.global dict_full
dict_full:
    movq $3, error_flag(%rip)
    ret

.global data_full
data_full:
    movq $6, error_flag(%rip)
    ret

.global code_full
code_full:
    movq $5, error_flag(%rip)
    ret

.global string_full
string_full:
    movq $4, error_flag(%rip)
    ret

.global repl_loop
repl_loop:
    ret

# (version-str) lives in main.s (needs version.inc); stub it for the unit-test
# link. Pushes a fixed test string so the data-stack discipline stays correct.
.data
hv_str: .ascii "BasicForth (test)\n"
.equ hv_len, . - hv_str
.text
.global forth_version_str
forth_version_str:
    lea hv_str(%rip), %rax
    DPUSH %rax
    DPUSH $hv_len
    ret

# Data symbol owned by platform_linux.s in the real binary: the owed-newline
# flag ACCEPT sets instead of echoing a newline. Writable here — forth_accept
# stores to it — and never read, since this harness has no terminal.
.data
.balign 8
# THROW checks whether a saved source line lies in here (main.s).
.global refill_bufs, refill_bufs_end
refill_bufs: .quad 0
refill_bufs_end:

.global pending_nl
pending_nl: .quad 0
# forth_bye reads it (main.s owns the real one): never a command-line script here.
.global script_running
script_running: .quad 0
.text

# What an uncaught Ctrl-C prints (platform_linux.s). No terminal here.
.global platform_break_report
platform_break_report:
    ret


# Nothing here needs an executable stack. The linker asks for one unless every
# object file says so.
.section .note.GNU-stack,"",@progbits
