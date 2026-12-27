# BasicForth — Core ASM Primitives (x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Platform-independent x86-64 assembly. Requires platform_linux.s (or equivalent).
#
# Register allocation:
#   R15 = Data stack pointer (DSP) — points to the second item on the stack
#         (equals sp0 when the stack is empty)
#   R14 = the top item on the data stack
#   R13 = code pointer (where the next code goes; HERE, for data, is data_here)
#   R12 = LATEST pointer (most recent dictionary entry)
#   RSP = Return stack
#   RBX, RBP = the index of the innermost running loop, as a sum (see DO). A
#         routine that borrows one restores it on every way out
#
# The top of the data stack is in R14 and the rest of it is in memory, the
# second item at (R15). The first push onto an empty stack saves whatever R14
# held in the cell under sp0, which belongs to no item: with a stack of N items,
# N cells are in use, and N-1 of them hold items. So the depth is
# (sp0 - DSP) / CELL. When the stack is empty, R14 means nothing.
#
# The page above sp0 cannot be read, and that is how too few items is noticed.
# Reading (N-1)*CELL(R15) faults if there are fewer than N. A word that takes N
# items has to touch that cell, before it changes anything in memory. Most do as
# they drop them. One that leaves a result has a NEED. After a pop, a NEED for
# what was there before it is one cell less: NEED 1 after one item came off is
# a shorter instruction than NEED 2 in front.
#
# R12-R15 are callee-saved in the System V AMD64 ABI,
# so C functions won't clobber them.

# Tunable sizes (CELL, DATA_STACK_SIZE, LOCALS_STACK_SIZE) live in one file
# shared with the ARM64 build, so a size cannot drift between architectures.
.include "../../config.inc"
.include "stack.inc"

# ---------- Dictionary Entry Layout ----------
# [Chain:8] [Link:8] [Flags+Len:1] [Flags2:1] [Name:N] [.balign 8] [CodePtr:8]
# [CodeLen:4] [SrcId:2] [Len:2] [Off:4], and the entry's address is that of Link
#
# The trailing 8-byte source-metadata block records where a word's source came
# from, for SEE — see docs/See_Metadata.md. It sits *after* CodePtr, so FIND and
# xt derivation are unchanged; only the code-start cursor (CodeLen field + 4 + 8)
# moves. Field sizes: SrcId u16 (source-table id), Len u16 (a single
# definition's source span is never near 64 KB), Off u32 (byte offset into the
# source file). SrcId = PRIM_SRCID for assembly primitives, 0 for REPL/no-file
# words, or a source-table id (>=1) for file-loaded words.
#
# Flags byte: bit 7 = IMMEDIATE, bit 6 = HIDDEN, bits 0-5 = name length
.equ F_IMMEDIATE,   0x80
.equ F_HIDDEN,      0x40
.equ F_COMPILE_ONLY,0x20
.equ F_LENMASK,     0x1F
# Second flags byte (Flags2) at entry+9: low nibble = word-type code, high
# nibble = flags. The code says how a compiled reference to the word may be
# made (compile_word), and what `to`, `is` and `see` may assume.
# Whatever builds a header sets it before clearing HIDDEN; (does>) changes the
# code of the word it patches. 0, plain code, is always a safe answer.
.equ F2_TYPE_MASK,  0x0F
.equ T_DEFER,       1
.equ T_VALUE,       2
.equ T_NONAME,      3
.equ T_CONSTANT,    4
.equ T_CREATE,      5               # create, and all built on it (variable)
.equ T_DOES,        6               # a word whose behavior does> has set
# The flags are for tail calls (compile_return). A header with neither is always
# safe: calls to it stay calls.
.equ F2_CLEAN,      0x10            # a colon word that touches no return address
                                    #   but its own, and calls only such words.
                                    #   `;` sets it
.equ F2_CALLED,     0x20            # a primitive that has to be called: it reads
                                    #   or moves its return address, or runs an
                                    #   xt that may
# The other two say what may still be waiting when the word is met (wait_push).
.equ F2_PURE,       0x40            # a primitive whose results depend on its
                                    #   inputs alone and which cannot trap: with
                                    #   all of them known, the compiler runs it
.equ F2_WAITS,      0x80            # an immediate word that sees to the waiting
                                    #   items itself
# How a primitive compiles when its operands may still be waiting: the argument of DEFWORD
# behind the flags, and an index into known_table. The numbers are the same on both
# architectures.
.equ K_ADD, 1
.equ K_SUB, 2
.equ K_MUL, 3
.equ K_AND, 4
.equ K_OR, 5
.equ K_XOR, 6
.equ K_LSHIFT, 7
.equ K_RSHIFT, 8
.equ K_EQ, 9
.equ K_NE, 10
.equ K_LT, 11
.equ K_GT, 12
.equ K_LE, 13
.equ K_GE, 14
.equ K_ULT, 15
.equ K_ULE, 16
.equ K_UGE, 17
.equ K_UGT, 18
.equ K_ZEQ, 19                      # the zero tests. K_EQ to here, the
.equ K_ZNE, 20                      #   comparisons, are one range, and these
.equ K_ZLT, 21                      #   the end of it (known_word)
.equ K_ZGT, 22
.equ K_FETCH, 23
.equ K_CFETCH, 24
.equ K_WFETCH, 25
.equ K_LFETCH, 26
.equ K_STORE, 27
.equ K_CSTORE, 28
.equ K_WSTORE, 29
.equ K_LSTORE, 30
.equ K_PLUS_STORE, 31
.equ K_PICK, 32
.equ K_TWO_FETCH, 33
.equ K_TWO_STORE, 34
.equ K_ONE_PLUS, 35
.equ K_ONE_MINUS, 36
.equ K_CELL_PLUS, 37
.equ K_CELLS, 38
.equ K_TWO_STAR, 39
.equ K_NEGATE, 40
.equ K_INVERT, 41
.equ K_ABS, 42
.equ K_MIN, 43
.equ K_MAX, 44
.equ K_TWO_DIV, 45
.equ K_DUP, 46                      # from here on they only move items, and lay down
.equ K_DROP, 47                     #   nothing for that (model_word)
.equ K_SWAP, 48
.equ K_OVER, 49
.equ K_ROT, 50
.equ K_MINUS_ROT, 51
.equ K_NIP, 52
.equ K_TUCK, 53
.equ K_TWO_DUP, 54
.equ K_TWO_DROP, 55
.equ K_TO_R, 56
.equ K_R_FROM, 57
.equ K_R_FETCH, 58
# The last argument of DEFWORD: the primitive is straight-line code that means the
# same wherever it sits, so a reference to it can be a copy of it (copy_word). One
# longer than COPY_MAX bytes is called all the same.
.equ COPY, 1
.equ COPY_FORM, 2
.equ COPY_MAX, 24
# What `;` leaves in the last four bytes of the header of a colon word that is short
# enough to be compiled in place of a call (body_keep): in bits 0-7 how many items it is
# made of, BODY_KEPT, and from bit BODY_NUMBERS on a bit for each item, the first the
# lowest, which is set if it is a number. The items follow the header, a cell each: the
# number, or the header of a word. Without BODY_KEPT the word is always called.
#
# In a word with a does> it can be the code after that which is short. BODY_DOES says so,
# in place of BODY_KEPT, and the items are what that code is made of. Then it is a child
# that is compiled in place, as its address and the items, and the word itself is called.
#
# An item with BODY_ADDRESS added to the header is the address of a child by itself: the
# items of its does> are in the list behind it.
.equ BODY_KEPT, 0x100
.equ BODY_DOES, 0x200
.equ BODY_ADDRESS, 1                # a header is at a multiple of 8
.equ BODY_NUMBERS, 16
.if INLINE_MAX > 32 - BODY_NUMBERS
.error "INLINE_MAX: there is no room in the header for so many"
.endif
# Where the probe of a primitive that is copied is: its NEED, which a copy leaves
# out where the items are known to be there (depth_step). With none of these it has
# no probe: it reads the deepest item it needs.
.equ P_FIRST, 1                     # the first instruction
.equ P_LAST, 2                      # the last: NEED 1, after an item came off
.equ P_KEPT, 3                      # among the others, and always copied
# THROW code for an interpreter error that has ALREADY been reported by the
# word raising it -- EVALUATE prints "? token", INCLUDED prints "file:line: ?
# token". It joins -1 and -2 in THROW's silent set, or the uncaught handler
# would print "uncaught exception: N" underneath a message the user already
# has. Distinct from -2 rather than reusing it, because a program that catches
# has a fair claim to tell a user's ABORT" from broken text it evaluated.
# Forth 2012 leaves -256..-4095 to the implementation.
.equ THROW_INTERP,  -260
# Ctrl-C: the Forth 2012 code for "user interrupt".
.equ THROW_BREAK,   -28

# Source-metadata: byte count of the trailing (SrcId,Len,Off) block, and the
# SrcId sentinel for assembly primitives.
.equ SRC_META_BYTES, 8
# The most a header takes (build_header has the layout): the fixed part and a name
# of F_LENMASK characters.
.equ HEADER_MAX, CELL + ((10 + F_LENMASK + CELL-1) & ~(CELL-1)) + CELL + 4 + SRC_META_BYTES + 4
.equ PRIM_SRCID,     0xFFFF

# Source table: maps a source-id (>=1) to the absolute path of a file loaded by
# forth_included, so SEE can re-open the file and show a word's span — even if
# the CWD changes later. Lives in .bss (out of the dictionary). id k -> slot k-1.
# id 0 = REPL/no file.
.equ SRC_TABLE_MAX,  64             # max distinct source files per run
.equ SRC_PATH_MAX,   1024           # max bytes per stored (absolutized) path
.equ REDEF_FILE_MAX, 200            # file-name bytes shown in a "redefined" line
.equ REDEF_SEEN_MAX, 256            # notes remembered, so each prints once (2^n)
.equ ABS_PATH_MAX,   1024           # getcwd + path build buffer size


# CHECK_CODE n, CHECK_DATA n, CHECK_HEADER n: verify that n more bytes fit in the
# region, for code, for data or for headers. None has a guard page.  Clobber RCX, RDX.
.macro CHECK_CODE n
    mov code_limit(%rip), %rcx
    lea \n(%r13), %rdx
    cmp %rcx, %rdx
    ja code_full
.endm
.macro CHECK_DATA n
    mov data_here(%rip), %rdx
    add $\n, %rdx
    cmp data_limit(%rip), %rdx
    ja data_full
.endm
.macro CHECK_HEADER n
    mov header_here(%rip), %rdx
    add $\n, %rdx
    cmp header_limit(%rip), %rdx
    ja dict_full
.endm

# DEFWORD entry, name, label, link, flags
#   entry: label for this dictionary entry
#   name:  the Forth name string (lowercase)
#   label: the assembly code address
#   link:  label of previous entry (0 for first)
#   flags: optional flags byte (default 0)
#   type:  optional Flags2 byte
#   known: optional K_ code: how it compiles with its top operand known
#   inputs: with F2_PURE, how many stack items it takes
#   copy:  COPY if a reference to it may be its own instructions and not a call.
#          They end at a label, .L<label>_end, in front of the ret.
#          COPY_FORM if other instructions do it instead: those from .L<label>_form
#          to .L<label>_form_end, after the routine
#   need, net, probe: for one that is copied, how many items there have to be, how
#          many more there are after it, and a P_ value.
#          tests/check_copied_primitives.py holds them against the code
# A primitive has no source, so these go where a loaded word has its source offset
# and length. What is kept for `copy` is how many bytes to copy, and how far into
# the routine they start; for the last three, four bits each: need, net + 8, the
# bytes of a probe at the start and the bytes of one at the end.
.macro DEFWORD entry, name, label, link, flags=0, type=0, known=0, inputs=0, copy=0, need=0, net=0, probe=0
.section .data
.balign 8
    .quad 0                         # the chain link (chains_fill)
\entry:
    .quad \link
\entry\()_flags:
    .byte ((\entry\()_name_end - \entry\()_name_start) | \flags)
\entry\()_flags2:
    .byte \type                     # Flags2: word-type code (0 = ordinary)
\entry\()_name_start:
    .ascii "\name"
\entry\()_name_end:
    .balign 8
\entry\()_xt:
    .quad \label
\entry\()_codelen:
    .long 0
\entry\()_srcid:
    .word PRIM_SRCID                 # assembly primitive — no captured source
\entry\()_len:
    .if \copy == 0
    .word 0
    .elseif \probe == P_LAST
    .word \need | (\net + 8) << 4 | 3 << 12
    .elseif \probe == P_FIRST && \need == 1
    .word \need | (\net + 8) << 4 | 3 << 8
    .elseif \probe == P_FIRST
    .word \need | (\net + 8) << 4 | 4 << 8
    .else
    .word \need | (\net + 8) << 4
    .endif
\entry\()_off:
    .byte \known, \inputs
    .if \copy == COPY_FORM
    .byte .L\label\()_form_end - .L\label\()_form, .L\label\()_form - \label
    .elseif \copy == COPY
    .byte .L\label\()_end - \label, 0
    .else
    .word 0
    .endif
    .balign 4
.text
.endm

# TAIL_FLOW: a branch is compiled here, or lands here. One that starts or ends
# between an UNLOOP and its EXIT leaves the count of unloops unknown on one of
# its paths, so the definition is not clean. Nor is it known how many items are on
# the stack where a branch lands (depth_step).  Changes no register.
.macro TAIL_FLOW
    movq $0, depth_at(%rip)
    movq $0, carry_on(%rip)
    cmpq $0, tail_unloops(%rip)
    je 771f
    movq $1, tail_unclean(%rip)
771:
.endm

# TAIL_BY_HAND: the program is laying down code itself, which nothing here can
# judge.  Changes no register.
.macro TAIL_BY_HAND
    movq $0, depth_at(%rip)
    movq $0, carry_on(%rip)
    testb $F_HIDDEN, 8(%r12)
    jz 772f
    movq $1, tail_by_hand(%rip)
    movq $1, tail_unclean(%rip)
772:
.endm

# DEPTH need, net: what is laid down next needs so many items, and leaves so many
# more (depth_step). Then `jae` is taken if they are known to be there.
# DEPTH_MARK: that is laid down, and the count is good from here on.
# Neither changes a register, and DEPTH_MARK no flag.
.macro DEPTH need, net
    push %rcx
    push %rdx
    mov $\need, %ecx
    mov $\net, %rdx
    call depth_step
    pop %rdx
    pop %rcx
.endm
.macro DEPTH_MARK
    mov %r13, depth_at(%rip)
.endm

# ---------- Primitives ----------
# On a cache line of their own, so that code added ahead of them (main.s) does
# not move them. 38 bytes there once cost fib 5% and mandel 8%.
#
# And each routine on a 16-byte boundary (the .balign 16 before every
# `.global forth_`), so that a routine added or lengthened among them moves the
# later ones by whole steps of 16. Without it, three unrelated additions put 2@
# across a cache line and a bubble sort ran 11% slower. A new primitive takes
# the same line.
.balign 64

# DUP ( a -- a a )
.balign 16
.global forth_dup
forth_dup:
    NEED 1
    SAVE_TOP
.Lforth_dup_end:
    ret

# DROP ( a -- )
.balign 16
.global forth_drop
forth_drop:
    DROPN 1
.Lforth_drop_end:
    ret

# SWAP ( a b -- b a )
.balign 16
.global forth_swap
forth_swap:
    NEED 2
    mov (%r15), %rax            # a
    mov %r14, (%r15)            # second = b
    mov %rax, %r14              # top = a
.Lforth_swap_end:
    ret

# OVER ( a b -- a b a )
.balign 16
.global forth_over
forth_over:
    NEED 2
    SAVE_TOP                    # b
    mov CELL(%r15), %r14        # a, now the third item
.Lforth_over_end:
    ret

# ROT ( a b c -- b c a )
.balign 16
.global forth_rot
forth_rot:
    NEED 3
    mov (%r15), %rax            # rax = b
    mov CELL(%r15), %rcx        # rcx = a
    mov %rax, CELL(%r15)        # third = b
    mov %r14, (%r15)            # second = c
    mov %rcx, %r14              # top = a
.Lforth_rot_end:
    ret

# -ROT ( a b c -- c a b )
.balign 16
.global forth_minus_rot
forth_minus_rot:
    NEED 3
    mov (%r15), %rax            # rax = b
    mov CELL(%r15), %rcx        # rcx = a
    mov %r14, CELL(%r15)        # third = c
    mov %rcx, (%r15)            # second = a
    mov %rax, %r14              # top = b
.Lforth_minus_rot_end:
    ret

# NIP ( a b -- b )
.balign 16
.global forth_nip
forth_nip:
    NEED 2
    add $CELL, %r15             # a comes off
.Lforth_nip_end:
    ret

# TUCK ( a b -- b a b )
.balign 16
.global forth_tuck
forth_tuck:
    NEED 2
    mov (%r15), %rax            # rax = a
    sub $CELL, %r15
    mov %rax, (%r15)            # second = a
    mov %r14, CELL(%r15)        # third = b
.Lforth_tuck_end:
    ret

# 2DUP ( a b -- a b a b )
.balign 16
.global forth_two_dup
forth_two_dup:
    NEED 2
    mov (%r15), %rax            # rax = a
    sub $2*CELL, %r15
    mov %r14, CELL(%r15)        # third = b, over the first a
    mov %rax, (%r15)            # second = a
.Lforth_two_dup_end:
    ret

# 2DROP ( a b -- )
.balign 16
.global forth_two_drop
forth_two_drop:
    DROPN 2
.Lforth_two_drop_end:
    ret

# DEPTH ( -- n )
.balign 16
.global forth_depth
forth_depth:
    mov %fs:sp0@tpoff, %rax
    sub %r15, %rax              # rax = sp0 - DSP (bytes)
    sar $3, %rax                # rax = depth (cells = bytes / 8)
    DPUSH %rax
    ret

# ?DUP ( x -- x x | 0 )
.balign 16
.global forth_question_dup
forth_question_dup:
    NEED 1
    test %r14, %r14
    jz 1f
    SAVE_TOP
1:  ret

# >R ( x -- ) ( R: -- x )
# Move top of data stack to return stack.
# Must juggle around the return address left by CALL. In a definition there is
# none in the way, so what is copied there (COPY_FORM) is the code at _form.
# Marked F_COMPILE_ONLY — outer interpreter rejects in interpret mode.
.balign 16
.global forth_to_r
forth_to_r:
    pop %rax                    # rax = return address
    push %r14                   # push x to return stack
    push %rax                   # restore return address
    DROPN 1
    ret
.Lforth_to_r_form:
    push %r14
    DROPN 1
.Lforth_to_r_form_end:
    ret

# R> ( -- x ) ( R: x -- )
# Move top of return stack to data stack.
.balign 16
.global forth_r_from
forth_r_from:
    SAVE_TOP
    pop %rax                    # rax = return address
    pop %r14                    # x from return stack
    push %rax                   # restore return address
    ret
.Lforth_r_from_form:
    SAVE_TOP
    pop %r14
.Lforth_r_from_form_end:
    ret

# R@ ( -- x ) ( R: x -- x )
# Copy top of return stack to data stack (non-destructive).
.balign 16
.global forth_r_fetch
forth_r_fetch:
    SAVE_TOP
    mov 8(%rsp), %r14           # x is just below the return address
    ret
.Lforth_r_fetch_form:
    SAVE_TOP
    mov (%rsp), %r14
.Lforth_r_fetch_form_end:
    ret

# 2>R ( x1 x2 -- ) ( R: -- x1 x2 )
# Move the top pair to the return stack in order, x2 on top: SWAP >R >R.
.balign 16
.global forth_two_to_r
forth_two_to_r:
    pop %rax                    # rax = return address
    pushq (%r15)                # x1
    push %r14                   # x2, on top
    push %rax                   # restore return address
    DROPN 2
    ret
.Lforth_two_to_r_form:
    pushq (%r15)
    push %r14
    DROPN 2
.Lforth_two_to_r_form_end:
    ret

# 2R> ( -- x1 x2 ) ( R: x1 x2 -- )
# Move the top pair of the return stack back: R> R> SWAP.
.balign 16
.global forth_two_r_from
forth_two_r_from:
    pop %rax                    # rax = return address
    sub $2*CELL, %r15
    mov %r14, CELL(%r15)
    pop %r14                    # x2
    pop %rcx                    # rcx = x1
    mov %rcx, (%r15)
    push %rax                   # restore return address
    ret
.Lforth_two_r_from_form:
    sub $2*CELL, %r15
    mov %r14, CELL(%r15)
    pop %r14
    pop %rcx
    mov %rcx, (%r15)
.Lforth_two_r_from_form_end:
    ret

# 2R@ ( -- x1 x2 ) ( R: x1 x2 -- x1 x2 )
# Copy the top pair of the return stack: R> R> 2DUP >R >R SWAP.
.balign 16
.global forth_two_r_fetch
forth_two_r_fetch:
    sub $2*CELL, %r15
    mov %r14, CELL(%r15)
    mov 16(%rsp), %rcx          # x1: x2 and the return address are above it
    mov 8(%rsp), %r14           # x2 is just below the return address
    mov %rcx, (%r15)
    ret
.Lforth_two_r_fetch_form:
    sub $2*CELL, %r15
    mov %r14, CELL(%r15)
    mov CELL(%rsp), %rcx
    mov (%rsp), %r14
    mov %rcx, (%r15)
.Lforth_two_r_fetch_form_end:
    ret

# + ( a b -- a+b )
.balign 16
.global forth_add
forth_add:
    add (%r15), %r14            # top = a + b
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_add_end:
    ret

# - ( a b -- a-b )
.balign 16
.global forth_sub
forth_sub:
    DPOP %rax                   # rax = b
    NEED 1, %rcx                # there have to have been two
    sub %rax, %r14              # top = a - b
.Lforth_sub_end:
    ret

# NEGATE ( a -- -a )
.balign 16
.global forth_negate
forth_negate:
    NEED 1
    neg %r14
.Lforth_negate_end:
    ret

# * ( a b -- a*b )
.balign 16
.global forth_mul
forth_mul:
    imul (%r15), %r14           # top = low 64 bits of a * b
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_mul_end:
    ret

# /MOD ( a b -- rem quot )
# Division by zero returns 0 0.
# INT64_MIN / -1 returns 0 INT64_MIN (matches ARM64 SDIV behavior).
.balign 16
.global forth_divmod
forth_divmod:
    NEED 2
    test %r14, %r14             # b (divisor)
    jz .Ldivmod_zero
    mov (%r15), %rax            # rax = a (dividend)
    # Check for INT64_MIN / -1 overflow (idiv would raise SIGFPE)
    cmp $-1, %r14
    jne .Ldivmod_ok
    movabs $0x8000000000000000, %rdx
    cmp %rdx, %rax
    je .Ldivmod_overflow
.Ldivmod_ok:
    cqo                         # sign-extend rax into rdx:rax
    idiv %r14                   # rax = quot, rdx = rem
    mov %rdx, (%r15)            # second = rem
    mov %rax, %r14              # top = quot
    ret
.Ldivmod_zero:
    movq $0, (%r15)             # rem = 0
    ret                         # quot = 0 (already on top)
.Ldivmod_overflow:
    movq $0, (%r15)             # rem = 0
    mov %rax, %r14              # quot = INT64_MIN
    ret
# ---------- Double-Cell Arithmetic ----------

# S>D ( n -- d )  Sign-extend single to double.
# Double-cell: high word on top, low word below.
.balign 16
.global forth_s_to_d
forth_s_to_d:
    NEED 1
    SAVE_TOP                    # low word (second)
    sar $63, %r14               # high word on top: the sign
.Lforth_s_to_d_end:
    ret

# UM* ( u1 u2 -- ud )  Unsigned multiply, 128-bit result.
# Double-cell result: high word on top, low word below.
.balign 16
.global forth_um_star
forth_um_star:
    NEED 2
    mov %r14, %rax              # u2
    mulq (%r15)             # RDX:RAX = RAX * u1 (unsigned)
    mov %rax, (%r15)            # low word (second)
    mov %rdx, %r14              # high word (top)
.Lforth_um_star_end:
    ret

# M* ( n1 n2 -- d )  Signed multiply, 128-bit result.
# Double-cell result: high word on top, low word below.
.balign 16
.global forth_m_star
forth_m_star:
    NEED 2
    mov %r14, %rax              # n2
    imulq (%r15)            # RDX:RAX = RAX * n1 (signed)
    mov %rax, (%r15)            # low word (second)
    mov %rdx, %r14              # high word (top)
.Lforth_m_star_end:
    ret

# DIV faults, and the process dies, when the quotient does not fit a cell. That
# is when the high cell is not below the divisor. Divide the high cell first
# then: what is left of it is below, and the quotient comes out as its low 64
# bits, with the true remainder -- what ARM64's long division gives.

# UM/MOD ( ud u1 -- u2 u3 )  Unsigned double / single → remainder quotient.
# u2 = remainder, u3 = quotient.
# Division by zero returns 0 0.
.balign 16
.global forth_um_divmod
forth_um_divmod:
    NEED 3
    mov %r14, %rcx              # divisor
    test %rcx, %rcx
    jz divide_by_zero
    mov CELL(%r15), %rax        # ud-low (deepest)
    mov (%r15), %rdx            # ud-high (second)
    cmp %rcx, %rdx
    jae .Lum_divmod_wide
.Lum_divmod_div:
    div %rcx                    # RAX = quotient, RDX = remainder
    add $CELL, %r15             # drop one (3 in, 2 out)
    mov %rdx, (%r15)            # remainder (second)
    mov %rax, %r14              # quotient (top)
    ret
.Lum_divmod_wide:
    mov %rax, %rsi
    mov %rdx, %rax
    xor %edx, %edx
    div %rcx                    # RDX = ud-high mod divisor
    mov %rsi, %rax
    jmp .Lum_divmod_div

# A zero divisor gives 0 0 ( x x x -- 0 0 ). Jumped to.
divide_by_zero:
    add $CELL, %r15
    movq $0, (%r15)
    xor %r14d, %r14d
    ret

# signed_divide (internal): RDX:RAX / RCX, toward zero, for any divisor but 0.
# Returns RAX = quotient, RDX = remainder, with the dividend's sign. IDIV would
# fault on more than DIV does, so divide the magnitudes and put the signs back.
# Keeps RCX. Clobbers RSI, RDI, R8.
signed_divide:
    mov %rdx, %rsi              # RSI = the dividend's sign
    mov %rcx, %rdi              # RDI = the divisor's magnitude
    test %rdx, %rdx
    jns 1f
    neg %rax                    # negate RDX:RAX
    adc $0, %rdx
    neg %rdx
1:  test %rdi, %rdi
    jns 2f
    neg %rdi
2:  cmp %rdi, %rdx              # would the quotient pass 64 bits?
    jb 3f
    mov %rax, %r8               # then the high cell first, as in UM/MOD
    mov %rdx, %rax
    xor %edx, %edx
    div %rdi
    mov %r8, %rax
3:  div %rdi
    test %rsi, %rsi
    jns 4f
    neg %rdx                    # remainder: the dividend's sign
4:  xor %rcx, %rsi
    jns 5f
    neg %rax                    # quotient: negative if the signs differ
5:  ret

# SM/REM ( d n1 -- n2 n3 )  Symmetric (truncating) signed divide.
# n2 = remainder, n3 = quotient, its low 64 bits if it does not fit.
# Division by zero returns 0 0.
.balign 16
.global forth_sm_rem
forth_sm_rem:
    NEED 3
    mov %r14, %rcx              # divisor
    test %rcx, %rcx
    jz divide_by_zero
    mov CELL(%r15), %rax        # d-low (deepest)
    mov (%r15), %rdx            # d-high (second)
    call signed_divide
    add $CELL, %r15
    mov %rdx, (%r15)            # remainder
    mov %rax, %r14              # quotient
    ret

# FM/MOD ( d n1 -- n2 n3 )  Floored signed divide.
# Like SM/REM but adjusts when remainder and divisor have different signs.
# Division by zero returns 0 0.
.balign 16
.global forth_fm_mod
forth_fm_mod:
    NEED 3
    mov %r14, %rcx              # divisor
    test %rcx, %rcx
    jz divide_by_zero
    mov CELL(%r15), %rax        # d-low (deepest)
    mov (%r15), %rdx            # d-high (second)
    call signed_divide
    # Floor adjustment: if remainder != 0 and signs of remainder and divisor differ
    test %rdx, %rdx
    jz .Lfm_mod_done            # remainder == 0 → no adjustment
    mov %rdx, %rsi
    xor %rcx, %rsi              # sign bits differ?
    jns .Lfm_mod_done           # same sign → no adjustment
    add %rcx, %rdx              # remainder += divisor
    dec %rax                    # quotient -= 1
.Lfm_mod_done:
    add $CELL, %r15
    mov %rdx, (%r15)            # remainder
    mov %rax, %r14              # quotient
    ret

# 1+ ( a -- a+1 )
.balign 16
.global forth_one_plus
forth_one_plus:
    NEED 1
    add $1, %r14
.Lforth_one_plus_end:
    ret

# 1- ( a -- a-1 )
.balign 16
.global forth_one_minus
forth_one_minus:
    NEED 1
    sub $1, %r14
.Lforth_one_minus_end:
    ret

# CELL+ ( a-addr -- a-addr+8 )
.balign 16
.global forth_cell_plus
forth_cell_plus:
    NEED 1
    add $CELL, %r14
.Lforth_cell_plus_end:
    ret

# CELLS ( n -- n*8 )
.balign 16
.global forth_cells
forth_cells:
    NEED 1
    shl $3, %r14
.Lforth_cells_end:
    ret

# ABS ( n -- |n| )
.balign 16
.global forth_abs
forth_abs:
    NEED 1
    mov %r14, %rax
    cqo                         # rdx = sign extension (-1 or 0)
    xor %rdx, %r14              # if negative: bitwise NOT
    sub %rdx, %r14              # if negative: +1 (two's complement abs)
.Lforth_abs_end:
    ret

# MIN and MAX pick their result with CMOVcc, not a conditional jump, for the
# same reason as the comparisons after them.

# MIN ( a b -- min )
.balign 16
.global forth_min
forth_min:
    DPOP %rax                   # rax = b
    NEED 1, %rcx                # there have to have been two
    cmp %rax, %r14              # compare a with b
    cmovg %rax, %r14            # a > b, so take b
.Lforth_min_end:
    ret

# MAX ( a b -- max )
.balign 16
.global forth_max
forth_max:
    DPOP %rax                   # rax = b
    NEED 1, %rcx                # there have to have been two
    cmp %rax, %r14              # compare a with b
    cmovl %rax, %r14            # a < b, so take b
.Lforth_max_end:
    ret

# The comparisons below build their flag with SETcc and NEG, not a conditional
# jump, so their cost does not depend on how well the result can be predicted.
# The XOR that clears RCX comes before the CMP because it changes the flags.

# = ( a b -- flag )
.balign 16
.global forth_equal
forth_equal:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare a with b
    sete %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_equal_end:
    ret

# <> ( a b -- flag )
.balign 16
.global forth_not_equal
forth_not_equal:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare a with b
    setne %cl                   # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_not_equal_end:
    ret

# < ( a b -- flag )
.balign 16
.global forth_less
forth_less:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare a with b
    setl %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_less_end:
    ret

# > ( a b -- flag )
.balign 16
.global forth_greater
forth_greater:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare a with b
    setg %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_greater_end:
    ret

# <= ( a b -- flag )
# Not in Forth 2012 CORE; provided because `> 0=` costs two extra calls to
# recompute a condition the CPU already has in its flags.
.balign 16
.global forth_le
forth_le:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare a with b
    setle %cl                   # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_le_end:
    ret

# >= ( a b -- flag )
.balign 16
.global forth_ge
forth_ge:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare a with b
    setge %cl                   # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_ge_end:
    ret

# 0= ( a -- flag )
.balign 16
.global forth_zero_equal
forth_zero_equal:
    NEED 1
    xor %ecx, %ecx              # rcx = 0
    test %r14, %r14
    sete %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
.Lforth_zero_equal_end:
    ret

# 0<> ( a -- flag )
.balign 16
.global forth_zero_not_equal
forth_zero_not_equal:
    NEED 1
    xor %ecx, %ecx              # rcx = 0
    test %r14, %r14
    setne %cl                   # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
.Lforth_zero_not_equal_end:
    ret

# 0< ( a -- flag )
.balign 16
.global forth_zero_less
forth_zero_less:
    NEED 1
    sar $63, %r14               # -1 if negative, 0 if non-negative
.Lforth_zero_less_end:
    ret

# 0> ( a -- flag )
.balign 16
.global forth_zero_greater
forth_zero_greater:
    NEED 1
    xor %ecx, %ecx              # rcx = 0
    test %r14, %r14
    setg %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
.Lforth_zero_greater_end:
    ret

# AND ( a b -- a&b )
.balign 16
.global forth_and
forth_and:
    and (%r15), %r14            # top = a & b
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_and_end:
    ret

# OR ( a b -- a|b )
.balign 16
.global forth_or
forth_or:
    or (%r15), %r14             # top = a | b
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_or_end:
    ret

# XOR ( a b -- a^b )
.balign 16
.global forth_xor
forth_xor:
    xor (%r15), %r14            # top = a ^ b
    add $CELL, %r15             # a comes off
    NEED 1                      # and there have to have been two
.Lforth_xor_end:
    ret

# INVERT ( a -- ~a )
.balign 16
.global forth_invert
forth_invert:
    NEED 1
    not %r14
.Lforth_invert_end:
    ret

# POPCOUNT ( x -- n )
# Count the set bits in x, by the SWAR method: pairs, then nibbles, then the
# multiply that sums all eight bytes into the top one.
#
# Deliberately NOT the POPCNT instruction. POPCNT is x86-64-v2, and we build
# with no -march flag — every other primitive here is baseline x86-64, so
# using it would quietly raise the CPU requirement for the whole system, and
# an older machine would die on SIGILL with nothing to explain it. This costs
# a handful of cycles that no caller will notice. (ARM64 can use CNT: unlike
# POPCNT it is mandatory in ARMv8-A, so it raises nothing.)
.balign 16
.global forth_popcount
forth_popcount:

    NEED 1
    mov %r14, %rax
    mov %rax, %rdx
    shr $1, %rdx
    movabs $0x5555555555555555, %rcx
    and %rcx, %rdx
    sub %rdx, %rax                  # pairs: count of each 2 bits
    movabs $0x3333333333333333, %rcx
    mov %rax, %rdx
    and %rcx, %rdx
    shr $2, %rax
    and %rcx, %rax
    add %rdx, %rax                  # nibbles
    mov %rax, %rdx
    shr $4, %rdx
    add %rdx, %rax
    movabs $0x0F0F0F0F0F0F0F0F, %rcx
    and %rcx, %rax                  # bytes
    movabs $0x0101010101010101, %rcx
    imul %rcx, %rax                 # sum of bytes lands in the top byte
    shr $56, %rax
    mov %rax, %r14
    ret

# LSHIFT ( x1 u -- x2 )
# Logical left shift
.balign 16
.global forth_lshift
forth_lshift:
    DPOP %rcx                   # rcx = shift count
    NEED 1                      # there have to have been two
    shl %cl, %r14               # top = x1 << u
.Lforth_lshift_end:
    ret

# RSHIFT ( x1 u -- x2 )
# Logical right shift
.balign 16
.global forth_rshift
forth_rshift:
    DPOP %rcx                   # rcx = shift count
    NEED 1                      # there have to have been two
    shr %cl, %r14               # top = x1 >> u (logical)
.Lforth_rshift_end:
    ret

# 2/ ( x -- x/2 )
# Arithmetic right shift by 1 (floor of x/2)
.balign 16
.global forth_two_div
forth_two_div:
    NEED 1
    sar $1, %r14
.Lforth_two_div_end:
    ret

# 2* ( x -- x*2 )
.balign 16
.global forth_two_star
forth_two_star:
    NEED 1
    add %r14, %r14
.Lforth_two_star_end:
    ret

# U< ( u1 u2 -- flag )
# Unsigned less-than comparison
.balign 16
.global forth_u_less
forth_u_less:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare u1 - u2 (unsigned)
    setb %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # u1 comes off
    NEED 1                      # and there have to have been two
.Lforth_u_less_end:
    ret

# U<= ( u1 u2 -- flag )
# Unsigned less-or-equal
.balign 16
.global forth_u_le
forth_u_le:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare u1 - u2 (unsigned)
    setbe %cl                   # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # u1 comes off
    NEED 1                      # and there have to have been two
.Lforth_u_le_end:
    ret

# U>= ( u1 u2 -- flag )
# Unsigned greater-or-equal
.balign 16
.global forth_u_ge
forth_u_ge:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare u1 - u2 (unsigned)
    setae %cl                   # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # u1 comes off
    NEED 1                      # and there have to have been two
.Lforth_u_ge_end:
    ret

# U> ( u1 u2 -- flag )
# Unsigned greater-than
.balign 16
.global forth_u_greater
forth_u_greater:
    xor %ecx, %ecx              # rcx = 0
    cmp %r14, (%r15)            # compare u1 - u2 (unsigned)
    seta %cl                    # rcx = 1 if true, else 0
    neg %rcx                    # rcx = -1 if true, else 0
    mov %rcx, %r14
    add $CELL, %r15             # u1 comes off
    NEED 1                      # and there have to have been two
.Lforth_u_greater_end:
    ret

# ---------- Memory ----------

# @ (fetch) ( addr -- x )
# Read 8-byte cell from address
.balign 16
.global forth_fetch
forth_fetch:
    NEED 1
    mov (%r14), %r14            # [addr]
.Lforth_fetch_end:
    ret

# ! (store) ( x addr -- )
# Write 8-byte cell to address
.balign 16
.global forth_store
forth_store:
    mov (%r15), %rcx            # rcx = x
    mov CELL(%r15), %rax        # rax = the new top
    mov %rcx, (%r14)            # [addr] = x
    add $2*CELL, %r15
    mov %rax, %r14
.Lforth_store_end:
    ret

# +! ( n addr -- )
# Add n to the cell at address
# A separate load, add and store, not one ADD to memory: a variable's cell sits
# beside its own running code, and there the single instruction costs about 70
# cycles more a call (Zen 4).
.balign 16
.global forth_plus_store
forth_plus_store:
    mov (%r15), %rcx            # rcx = n
    mov CELL(%r15), %rax        # rax = the new top
    add (%r14), %rcx            # rcx = [addr] + n
    mov %rcx, (%r14)            # [addr] = the sum
    add $2*CELL, %r15
    mov %rax, %r14
.Lforth_plus_store_end:
    ret

# 2! ( x1 x2 addr -- )
# Store x2 at address and x1 in the cell after it
.balign 16
.global forth_two_store
forth_two_store:
    mov (%r15), %rcx            # rcx = x2
    mov CELL(%r15), %rdx        # rdx = x1
    mov 2*CELL(%r15), %rax      # rax = the new top
    mov %rcx, (%r14)            # [addr] = x2
    mov %rdx, CELL(%r14)        # [addr+CELL] = x1
    add $3*CELL, %r15
    xchg %rax, %r14             # a MOV is one byte longer, and then over COPY_MAX
.Lforth_two_store_end:
    ret

# 2@ ( addr -- x1 x2 )
# Fetch x2 from address and x1 from the cell after it
.balign 16
.global forth_two_fetch
forth_two_fetch:
    NEED 1
    mov CELL(%r14), %rax        # rax = x1 = [addr+CELL]
    mov (%r14), %r14            # top = x2 = [addr]
    sub $CELL, %r15
    mov %rax, (%r15)            # second = x1
.Lforth_two_fetch_end:
    ret

# C@ (char fetch) ( addr -- byte )
# Read 1 byte from address, zero-extended
.balign 16
.global forth_cfetch
forth_cfetch:
    NEED 1
    movzbl (%r14), %r14d
.Lforth_cfetch_end:
    ret

# C! (char store) ( byte addr -- )
# Write 1 byte to address
.balign 16
.global forth_cstore
forth_cstore:
    mov (%r15), %rcx            # rcx = byte
    mov CELL(%r15), %rax        # rax = the new top
    movb %cl, (%r14)
    add $2*CELL, %r15
    mov %rax, %r14
.Lforth_cstore_end:
    ret

# W@ (16-bit fetch, zero-extended) ( addr -- u )
.balign 16
.global forth_wfetch
forth_wfetch:
    NEED 1
    movzwl (%r14), %r14d
.Lforth_wfetch_end:
    ret

# W! (16-bit store, low 16 bits) ( x addr -- )
.balign 16
.global forth_wstore
forth_wstore:
    mov (%r15), %rcx            # rcx = x
    mov CELL(%r15), %rax        # rax = the new top
    movw %cx, (%r14)
    add $2*CELL, %r15
    mov %rax, %r14
.Lforth_wstore_end:
    ret

# L@ (32-bit fetch, zero-extended) ( addr -- u )
.balign 16
.global forth_lfetch
forth_lfetch:
    NEED 1
    movl (%r14), %r14d          # 32-bit load zero-extends into r14
.Lforth_lfetch_end:
    ret

# L! (32-bit store, low 32 bits) ( x addr -- )
.balign 16
.global forth_lstore
forth_lstore:
    mov (%r15), %rcx            # rcx = x
    mov CELL(%r15), %rax        # rax = the new top
    movl %ecx, (%r14)
    add $2*CELL, %r15
    mov %rax, %r14
.Lforth_lstore_end:
    ret

# (ioctl) ( fd request argp -- ret )
# Generic ioctl from Forth. ret is the kernel result (0/positive ok, negative
# errno). The direct device-control gateway (GPIO/I2C/evdev, device nodes).
.balign 16
.global forth_ioctl
forth_ioctl:
    NEED 3
    mov %r14, %rdx              # argp (top)
    mov (%r15), %rsi            # request
    mov CELL(%r15), %rdi        # fd
    add $2*CELL, %r15           # two off, and the result replaces the third
    call platform_ioctl
    mov %rax, %r14
    ret

# (mmap-dev) ( fd offset size -- addr )
# Shared read/write mmap of a device fd at a byte offset (a device buffer).
# addr is the mapping base, or a negative errno on failure.
.balign 16
.global forth_mmap_dev
forth_mmap_dev:
    NEED 3
    mov %r14, %rsi              # size (top)
    mov (%r15), %rdx            # offset
    mov CELL(%r15), %rdi        # fd
    add $2*CELL, %r15
    call platform_mmap_dev
    mov %rax, %r14
    ret

# FILL32 ( value addr count -- )
# Store COUNT copies of the 32-bit VALUE starting at ADDR (4 bytes each).
# Fast block fill for 32bpp pixel buffers (clear, fill-rect rows).
.balign 16
.global forth_fill32
forth_fill32:
    mov %r14, %rcx              # count (top)
    mov (%r15), %rdi            # addr
    mov CELL(%r15), %rax        # value (only low 32 bits used)
    DROPN 3                     # pop all three
    cld                         # forward direction for stos
    rep stosl                   # store EAX -> [RDI], RCX times
    ret

# ---------- FFI ----------
# (dlopen) ( zaddr -- handle )
# Load a shared library by NUL-terminated name/path. 0 on failure.
.balign 16
.global forth_dlopen
forth_dlopen:
    call platform_flush
    NEED 1
    mov %r14, %rdi
    call platform_dlopen
    mov %rax, %r14
    jmp break_check

# (dlsym) ( handle zaddr -- fnptr )
# Resolve a symbol in an open library. 0 on failure.
.balign 16
.global forth_dlsym
forth_dlsym:
    NEED 2
    mov %r14, %rsi              # zaddr (top)
    mov (%r15), %rdi            # handle
    add $CELL, %r15
    call platform_dlsym
    mov %rax, %r14
    jmp break_check

# (ccall) ( arg1 .. argN nargs fnptr -- ret )
# Call a C function through the SysV ABI with up to 6 integer/pointer args.
# arg1 (pushed first, deepest on the stack) becomes the first C parameter,
# so a call reads left-to-right like C: `ren fmt acc w h 5 fn (ccall)`.
# AL=0 tells variadic callees there are no vector-register args. The C ABI
# preserves R12-R15 (LATEST, code pointer, top item, DSP) — callee-saved — and requires RSP
# 16-byte aligned at the call, which our return stack doesn't guarantee, so
# align around the call.
.balign 16
.global forth_ccall
forth_ccall:
    call platform_flush         # the C function may print for itself, or wait
    push %rbp
    mov %rsp, %rbp
    push %rbx
    mov %r14, %rbx              # fnptr (top)
    mov (%r15), %rax            # nargs
    DROPN 2                         # pop fnptr + nargs; args remain
    SAVE_TOP                    # the last of them to memory, with the others
    mov (%r15,%rax,8), %rcx     # are there that many?
    # arg K sits at [DSP + (nargs-K)*8]; load registers in C-parameter order
    test %rax, %rax
    jz .Lccall_go
    mov -8(%r15,%rax,8), %rdi   # arg1
    cmp $2, %rax
    jb .Lccall_go
    mov -16(%r15,%rax,8), %rsi  # arg2
    cmp $3, %rax
    jb .Lccall_go
    mov -24(%r15,%rax,8), %rdx  # arg3
    cmp $4, %rax
    jb .Lccall_go
    mov -32(%r15,%rax,8), %rcx  # arg4
    cmp $5, %rax
    jb .Lccall_go
    mov -40(%r15,%rax,8), %r8   # arg5
    cmp $6, %rax
    jb .Lccall_go
    mov -48(%r15,%rax,8), %r9   # arg6
.Lccall_go:
    lea (%r15,%rax,8), %r15     # drop the args: (%r15) is what was under them
    and $-16, %rsp
    xor %eax, %eax              # AL = 0 (no vector args)
    call *%rbx
    mov %rax, %r14              # the C return value is the top
    lea -8(%rbp), %rsp
    pop %rbx
    pop %rbp
    # falls through: a Ctrl-C that landed inside the C function is due now

# ---------- break_check ----------
# Ctrl-C cannot stop C code part way through: the library may hold a lock or
# be halfway through an update. The handler records it instead, and every path
# back from C ends here. Only the REPL thread answers; a worker's C call must
# not take a break meant for the program at the prompt.
.global break_check
break_check:
    cmpq $0, break_pending(%rip)
    jne .Lbc_pending
    ret
.Lbc_pending:
    cmpq $0, %fs:is_repl@tpoff
    jne break_entry
    ret

# BUFFERED ( -- )   UNBUFFERED ( -- )   FLUSH ( -- )
# Whether output to stdout is saved up, and when it goes. See "Buffered output"
# in platform_linux.s.
.balign 16
.global forth_buffered
forth_buffered:
    jmp platform_buffered
.balign 16
.global forth_unbuffered
forth_unbuffered:
    jmp platform_unbuffered
.balign 16
.global forth_flush
forth_flush:
    jmp platform_flush

# (ccallf) ( iarg1..iargN farg1..fargM nint nfloat fnptr -- ret )
# Like (ccall), but some parameters are 32-bit floats. The two ABIs fill
# separate register files -- integers in RDI/RSI/RDX/RCX/R8/R9, floats in
# XMM0-7 -- and each is assigned in its own order regardless of how they are
# interleaved in the C prototype. So grouping the floats after the integers on
# the Forth stack loses nothing, and saves passing a mask.
#
# A float argument is its IEEE-754 single-precision BIT PATTERN in the low 32
# bits of a cell; >f32 builds one. Forth never holds a float, only its bits.
#
# Limits: 6 integer args, 8 float args, integer return only (a float return
# comes back in XMM0, which this does not read).
# (ccallf>f) is the same call with the result taken from XMM0 as f32 bits,
# which is what makes the multi-float register path testable against libm.
.balign 16
.global forth_ccallf
forth_ccallf:
    call platform_flush
    # R12/R13 are never borrowed on the REPL thread: a Ctrl-C can take it out
    # of any instruction here, and they must still be LATEST and the code pointer.
    push %rbp
    mov %rsp, %rbp
    push %rbx
    pushq $0                    # integer return
    jmp .Lccallf_common
.balign 16
.global forth_ccallf_f
forth_ccallf_f:
    call platform_flush
    push %rbp
    mov %rsp, %rbp
    push %rbx
    pushq $1                    # float return
.Lccallf_common:
    mov %r14, %rbx              # fnptr (top)
    mov (%r15), %r10            # nfloat
    mov CELL(%r15), %rax        # nint
    DROPN 3                     # pop fnptr + nfloat + nint; args remain
    SAVE_TOP                    # the last of them to memory, with the others
    lea (%rax,%r10), %rcx
    mov (%r15,%rcx,8), %rcx     # are there that many?
    # Floats sit on top: fargJ at [DSP + (nfloat-J)*8].
    test %r10, %r10
    jz .Lccallf_ints
    movss -8(%r15,%r10,8), %xmm0
    cmp $2, %r10
    jb .Lccallf_ints
    movss -16(%r15,%r10,8), %xmm1
    cmp $3, %r10
    jb .Lccallf_ints
    movss -24(%r15,%r10,8), %xmm2
    cmp $4, %r10
    jb .Lccallf_ints
    movss -32(%r15,%r10,8), %xmm3
    cmp $5, %r10
    jb .Lccallf_ints
    movss -40(%r15,%r10,8), %xmm4
    cmp $6, %r10
    jb .Lccallf_ints
    movss -48(%r15,%r10,8), %xmm5
    cmp $7, %r10
    jb .Lccallf_ints
    movss -56(%r15,%r10,8), %xmm6
    cmp $8, %r10
    jb .Lccallf_ints
    movss -64(%r15,%r10,8), %xmm7
.Lccallf_ints:
    # Integers sit under them: base = DSP + nfloat*8, iargK at base+(nint-K)*8.
    # R11 holds the base because RCX/RDI/RSI are themselves argument registers.
    lea (%r15,%r10,8), %r11
    test %rax, %rax
    jz .Lccallf_go
    mov -8(%r11,%rax,8), %rdi   # arg1
    cmp $2, %rax
    jb .Lccallf_go
    mov -16(%r11,%rax,8), %rsi  # arg2
    cmp $3, %rax
    jb .Lccallf_go
    mov -24(%r11,%rax,8), %rdx  # arg3
    cmp $4, %rax
    jb .Lccallf_go
    mov -32(%r11,%rax,8), %rcx  # arg4
    cmp $5, %rax
    jb .Lccallf_go
    mov -40(%r11,%rax,8), %r8   # arg5
    cmp $6, %rax
    jb .Lccallf_go
    mov -48(%r11,%rax,8), %r9   # arg6
.Lccallf_go:
    lea (%r15,%rax,8), %r15     # pop the integer args
    lea (%r15,%r10,8), %r15     # pop the float args
    and $-16, %rsp
    mov %r10d, %eax             # AL = vector registers used (varargs contract)
    call *%rbx
    cmpq $0, -16(%rbp)          # the float-return flag pushed on entry
    je 1f
    movd %xmm0, %eax            # float return: hand back the f32 bit pattern
1:  mov %rax, %r14              # the C return value is the top
    lea -8(%rbp), %rsp
    pop %rbx
    pop %rbp
    jmp break_check

# >f32 ( n d -- bits )
# The IEEE-754 single-precision bit pattern of n/d, as an integer. This is the
# only place the engine touches floating point, and the result is a bit
# pattern -- the Forth stack still never holds a float. d = 0 gives 0 rather
# than an infinity, so a bad ratio is silence and not a wild value.
.balign 16
.global forth_to_f32
forth_to_f32:
    NEED 2
    mov %r14, %rcx              # d
    mov (%r15), %rax            # n
    add $CELL, %r15             # pop d
    test %rcx, %rcx
    jz 1f
    cvtsi2ssq %rax, %xmm0
    cvtsi2ssq %rcx, %xmm1
    divss %xmm1, %xmm0
    movd %xmm0, %eax
    mov %rax, %r14
    ret
1:  xor %r14d, %r14d
    ret

# ---------- EMIT (Forth-level) ----------
# ( char -- )
.balign 16
.global forth_emit
forth_emit:

    DPOP %rdi                   # char
    jmp platform_emit           # tail call

# ---------- KEY (Forth-level) ----------
# ( -- char )
.balign 16
.global forth_key
forth_key:

    call platform_raw_mode      # lazily enter raw mode on first interactive input
    call platform_key           # RDI = character
    DPUSH %rdi
    ret

# ---------- ACCEPT (Forth-level) ----------
# ( c-addr +n1 -- +n2 )
# Read a line from stdin into buffer at c-addr, max n1 chars.
# Handles backspace editing and echo. Returns actual count.
# At the end of the input it exits, as KEY does.
.balign 16
.global forth_accept
forth_accept:

    call accept_line            # RAX = count, RDX = the input ended
    test %rdx, %rdx
    jnz platform_bye

    # Do NOT echo the newline — record that one is owed, so the next thing
    # written pays it. A line that prints nothing then keeps its ` ok` on the
    # command line. (platform_linux.s has the full rule.)
    movq $1, pending_nl(%rip)

    # Push result: count
    DPUSH %rax
    ret

# accept_line: ACCEPT's work, for a caller that wants to know about the end of
# the input. Takes ( c-addr +n1 -- ) from the data stack; returns RAX = count
# and RDX = 1 if the input ended before a newline, else 0.
# Calls platform_key_or_eof and platform_emit directly (register level).
.global accept_line
accept_line:
    call platform_raw_mode      # lazily enter raw mode on first interactive input
    push %rbx
    push %rbp
    pushq $0                    # [RSP] = count = 0

    # Pop args from data stack
    mov %r14, %rbp              # RBP = max_len (top)
    mov (%r15), %rbx            # RBX = buf_addr (second)
    DROPN 2

.Laccept_loop:
    call platform_key_or_eof    # RDI = char
    cmp $-1, %rdi
    je .Laccept_eof

    # Check for LF (Enter)
    cmp $10, %rdi
    je .Laccept_done

    # Ctrl-C at the prompt (see platform_key): give up the line
    cmp $3, %rdi
    je .Laccept_break

    # Check for BS (8) or DEL (127)
    cmp $8, %rdi
    je .Laccept_bs
    cmp $127, %rdi
    je .Laccept_bs

    # Ignore non-printable (< 32 or > 126)
    cmp $32, %rdi
    jb .Laccept_loop
    cmp $126, %rdi
    ja .Laccept_loop

    # Buffer full?
    mov (%rsp), %rax
    cmp %rbp, %rax
    jge .Laccept_loop

    # Store char and echo
    movb %dil, (%rbx,%rax)      # buf[count] = char
    incq (%rsp)                 # count++
    call platform_emit          # echo (RDI still has char)
    jmp .Laccept_loop

.Laccept_bs:
    # Ignore backspace if buffer empty
    cmpq $0, (%rsp)
    je .Laccept_loop
    decq (%rsp)                 # count--
    # Erase on screen: \b space \b
    mov $8, %rdi
    call platform_emit
    mov $32, %rdi
    call platform_emit
    mov $8, %rdi
    call platform_emit
    jmp .Laccept_loop

.Laccept_break:
    cmpq $0, prompt_broken(%rip)    # a plain 3 from a pipe is only a control
    je .Laccept_loop                #   character, ignored like the others
    movq $0, (%rsp)

.Laccept_done:
    xor %edx, %edx
    jmp .Laccept_ret
.Laccept_eof:
    mov $1, %edx
.Laccept_ret:
    pop %rax                    # the count
    pop %rbp
    pop %rbx
    ret

# ---------- NUMBER (Forth-level) ----------
# ( c-addr u -- n true | c-addr u false )
# Try to parse string as a number. Supports:
#   - Decimal (default, or # prefix)
#   - Hex ($ prefix)
#   - Binary (% prefix)
#   - Negative sign before or after prefix (-$FF or $-FF)
#   - Case-insensitive hex digits (a-f, A-F)
# Uses BASE variable for default base.
.balign 16
.global forth_number
forth_number:


    push %rbx
    push %rbp

    # Pop args: top = len, second = addr
    mov %r14, %rcx                  # RCX = len
    mov (%r15), %rbx                # RBX = addr
    DROPN 2
    # Save originals for failure case
    mov %rbx, %r8              # R8 = orig addr
    mov %rcx, %r9              # R9 = orig len

    # Empty string is not a number
    test %rcx, %rcx
    jz .Lnum_fail

    xor %eax, %eax              # RAX = result = 0
    xor %edx, %edx              # RDX = negate flag = 0
    mov %fs:base@tpoff, %rbp        # RBP = base

    # Check for leading '-'
    movzbl (%rbx), %edi
    cmp $'-', %edi
    jne .Lnum_check_prefix
    inc %rbx
    dec %rcx
    mov $1, %edx                # set negate flag
    test %rcx, %rcx
    jz .Lnum_fail

.Lnum_check_prefix:
    movzbl (%rbx), %edi
    cmp $'$', %edi
    je .Lnum_hex
    cmp $'#', %edi
    je .Lnum_decimal
    cmp $'%', %edi
    je .Lnum_binary
    jmp .Lnum_check_sign_after

.Lnum_hex:
    mov $16, %rbp
    jmp .Lnum_consume_prefix
.Lnum_decimal:
    mov $10, %rbp
    jmp .Lnum_consume_prefix
.Lnum_binary:
    mov $2, %rbp
.Lnum_consume_prefix:
    inc %rbx
    dec %rcx
    test %rcx, %rcx
    jz .Lnum_fail

.Lnum_check_sign_after:
    # Check for '-' after prefix (e.g., $-FF)
    test %edx, %edx
    jnz .Lnum_save_and_parse    # already have sign
    movzbl (%rbx), %edi
    cmp $'-', %edi
    jne .Lnum_save_and_parse
    inc %rbx
    dec %rcx
    mov $1, %edx
    test %rcx, %rcx
    jz .Lnum_fail

.Lnum_save_and_parse:
    # Save negate flag on stack (RDX is clobbered by imul on some paths)
    push %rdx                   # negate flag on return stack

    # RAX = result, RBX = ptr, RCX = remaining, RBP = base
.Lnum_loop:
    test %rcx, %rcx
    jz .Lnum_done
    movzbl (%rbx), %edi         # RDI = char

    # Convert char to digit value
    cmp $'0', %edi
    jb .Lnum_fail2
    cmp $'9', %edi
    jbe .Lnum_digit_09

    cmp $'A', %edi
    jb .Lnum_fail2
    cmp $'Z', %edi
    jbe .Lnum_letter_upper

    cmp $'a', %edi
    jb .Lnum_fail2
    cmp $'z', %edi
    ja .Lnum_fail2

    # Lowercase letter
    sub $('a' - 10), %edi
    jmp .Lnum_check_digit

.Lnum_letter_upper:
    sub $('A' - 10), %edi
    jmp .Lnum_check_digit

.Lnum_digit_09:
    sub $'0', %edi

.Lnum_check_digit:
    # Check digit < base
    cmp %rbp, %rdi
    jge .Lnum_fail2

    # result = result * base + digit
    imul %rbp, %rax             # RAX = RAX * base
    add %rdi, %rax              # RAX += digit

    inc %rbx
    dec %rcx
    jmp .Lnum_loop

.Lnum_done:
    pop %rdx                    # restore negate flag
    test %edx, %edx
    jz .Lnum_success
    neg %rax

.Lnum_success:
    # Push n and true: ( -- n true )
    DPUSH %rax                  # push n
    DPUSH $-1                   # push true (-1)
    jmp .Lnum_exit

.Lnum_fail2:
    pop %rdx                    # clean up negate flag from stack
.Lnum_fail:
    # Push c-addr, u, and false: ( -- c-addr u false )
    DPUSH %r8                   # push orig c-addr
    DPUSH %r9                   # push orig u
    DPUSH $0                    # push false

.Lnum_exit:
    pop %rbp
    pop %rbx
    ret

# ---------- FIND (Forth-level) ----------
# ( c-addr u -- xt 1 | xt -1 | c-addr u 0 )
# Search dictionary for word by name. Case-insensitive.
# Returns: xt and 1 (immediate), xt and -1 (normal), or
#          original c-addr u and 0 (not found).
# An empty name is never found, though :NONAME leaves headers with one.
# An assembly caller also gets the header it matched in RDX, 0 on a miss.
.balign 16
.global forth_find
forth_find:
    # Pop args: top = u (length), second = c-addr
    mov %r14, %rcx              # RCX = search length
    mov (%r15), %rsi            # RSI = search c-addr
    DROPN 2

    test %rcx, %rcx
    jz .Lfind_not_found
    call name_lookup            # RDX = the entry
    test %rdx, %rdx
    jz .Lfind_not_found

    mov %rdx, found_entry(%rip)  # record the entry for TO/IS's type check
    # CodePtr is at offset align8(10 + name_len) from entry start
    lea 10+7(%rcx), %rax        # 10 + len + 7
    and $~7, %rax               # round down to 8-byte boundary
    # Push xt and flag
    mov (%rdx,%rax), %rax       # RAX = xt
    DPUSH %rax                  # push xt
    # Check flags: IMMEDIATE, COMPILE_ONLY, or normal
    # Flag encoding:  1 = IMMEDIATE
    #                -1 = normal
    #                -2 = COMPILE_ONLY (non-immediate)
    #                 2 = IMMEDIATE + COMPILE_ONLY
    movzbl 8(%rdx), %ecx
    and $(F_IMMEDIATE | F_COMPILE_ONLY), %ecx
    cmp $(F_IMMEDIATE | F_COMPILE_ONLY), %ecx
    je .Lfind_imm_co
    test $F_IMMEDIATE, %ecx
    jnz .Lfind_imm
    test $F_COMPILE_ONLY, %ecx
    jnz .Lfind_co
    # Normal word
    DPUSH $-1                       # push -1 (normal)
    ret
.Lfind_imm:
    DPUSH $1                        # push 1 (immediate)
    ret
.Lfind_co:
    DPUSH $-2                       # push -2 (compile-only)
    ret
.Lfind_imm_co:
    DPUSH $2                    # push 2 (immediate + compile-only)
    ret

.Lfind_not_found:
    # Return original c-addr u 0
    DPUSH %rsi                  # push c-addr
    DPUSH %rcx                  # push u
    DPUSH $0                    # push 0
    xor %edx, %edx              # no header
    ret

# (find-nt) ( c-addr u -- nt | 0 )  The header FIND goes by, for tools. An empty
# name finds the newest :NONAME, as it does for (find-meta).
.balign 16
.global forth_find_nt
forth_find_nt:
    NEED 2
    mov %r14, %rcx
    mov (%r15), %rsi
    call name_lookup
    add $CELL, %r15
    mov %rdx, %r14
    ret

# ---------- The chains ----------
# FIND does not walk the list that starts at LATEST. Each header is in one of
# CHAINS chains as well, which one by its name, and a chain has its newest header
# first, as the list has. The link of a header in its chain is the cell in front of it;
# the first cell of the header stays the link of the list. A header is
# in its chain from build_header on, hidden or not, and dict_restore takes
# out what it takes off the list. So the two always hold the same headers.
#
# dict_chains points to the first cells of the chains, and everything gets at them
# through it: another set of chains is another block of CHAINS cells.

# name_chain: RSI = a name, RCX = its length -> RAX = the cell that starts its chain.
# The hash starts as the length, and for each character it is 33 times what it was, plus
# the character with bit 5 set. That bit is what folds the case of a letter; that it
# makes [ and { one character too does no harm, since name_lookup compares.
# Clobbers RDX, RDI, R8.
name_chain:
    mov %ecx, %eax
    xor %edi, %edi
1:  cmp %rcx, %rdi
    jae 2f
    movzbl (%rsi,%rdi), %edx
    or $0x20, %edx
    mov %eax, %r8d
    shl $5, %r8d
    add %r8d, %eax
    add %edx, %eax
    inc %rdi
    jmp 1b
2:  and $CHAINS-1, %eax
    mov dict_chains(%rip), %rdx
    lea (%rdx,%rax,CELL), %rax
    ret

# name_lookup: RSI = a name, RCX = its length -> RDX = the newest header with
# that name that is not hidden, or 0. The case of A to Z does not matter.
# Keeps RSI and RCX.  Clobbers RAX, RDI, R8.
name_lookup:
    xor %edx, %edx
    cmp $F_LENMASK, %rcx            # no header has a longer one
    ja .Lnl_done
    call name_chain
    mov (%rax), %rdx
.Lnl_entry:
    test %rdx, %rdx
    jz .Lnl_done
    movzbl 8(%rdx), %eax            # with F_HIDDEN set it is no length at all
    and $(F_HIDDEN | F_LENMASK), %eax
    cmp %ecx, %eax
    jne .Lnl_next
    mov %rcx, %r8
.Lnl_char:                          # from the last character to the first
    sub $1, %r8
    jb .Lnl_done                    # all the same
    movzbl (%rsi,%r8), %eax
    cmp $'A', %al
    jb 1f
    cmp $'Z', %al
    ja 1f
    add $0x20, %al
1:  cmp %al, 10(%rdx,%r8)           # a header has its name in lower case
    je .Lnl_char
.Lnl_next:
    mov -CELL(%rdx), %rdx
    jmp .Lnl_entry
.Lnl_done:
    ret

# chains_init: the first set of chains, filled from the list at LATEST. Called once,
# when LATEST has been set to the last of the built-in words.
# chains_fill: the chains hold what the list at LATEST has, and nothing else. The list
# is walked from its newest header, so each goes at the end of its chain.
# Both clobber RAX, RCX, RDX, RSI, RDI, R8.
.global chains_init
chains_init:
    lea chain_heads(%rip), %rax
    mov %rax, dict_chains(%rip)
chains_fill:
    mov dict_chains(%rip), %rdi
    mov $CHAINS, %ecx
    xor %eax, %eax
    cld
    rep stosq
    push %rbx
    mov %r12, %rbx
1:  test %rbx, %rbx
    jz 4f
    movq $0, -CELL(%rbx)
    movzbl 8(%rbx), %ecx
    and $F_LENMASK, %ecx
    lea 10(%rbx), %rsi
    call name_chain
2:  mov (%rax), %rdx                # to the cell at the end of the chain
    test %rdx, %rdx
    jz 3f
    lea -CELL(%rdx), %rax
    jmp 2b
3:  mov %rbx, (%rax)
    mov (%rbx), %rbx
    jmp 1b
4:  pop %rbx
    ret

# ---------- PARSE-WORD (Forth-level) ----------
# ( -- c-addr u )
# Extract next space-delimited token from the input buffer.
# Reads source_addr, source_len, to_in globals.
# Returns 0 0 if no more tokens.
.balign 16
.global forth_parse_word
forth_parse_word:

    # Load globals
    mov source_addr(%rip), %rsi   # RSI = buffer base
    mov source_len(%rip), %rcx    # RCX = total length
    mov to_in(%rip), %rdx         # RDX = current offset

    # Skip leading whitespace (space and all control chars: tab, CR, ...)
.Lpw_skip:
    cmp %rcx, %rdx
    jge .Lpw_empty
    cmpb $' ', (%rsi,%rdx)
    ja .Lpw_found                 # unsigned: > 0x20 is a word char
    inc %rdx
    jmp .Lpw_skip

.Lpw_empty:
    mov %rdx, to_in(%rip)
    # No word: return ( 0 0 ). u = 0 is the signal; the c-addr is a deliberate
    # NULL — callers must check u before fetching (CHAR/[CHAR] do), never deref.
    DPUSH $0                        # c-addr = 0
    DPUSH $0                        # u = 0
    ret

.Lpw_found:
    lea (%rsi,%rdx), %rdi         # RDI = start of word

    # Scan to end of word (any char <= 0x20 delimits)
.Lpw_scan:
    cmp %rcx, %rdx
    jge .Lpw_done
    cmpb $' ', (%rsi,%rdx)
    jbe .Lpw_done
    inc %rdx
    jmp .Lpw_scan

.Lpw_done:
    mov %rdx, to_in(%rip)         # update to_in
    # len = current position - start
    lea (%rsi,%rdx), %rax
    mov %rax, name_end(%rip)      # for (name-end?)
    sub %rdi, %rax                # RAX = length
    # Push c-addr and u (c-addr second, u on top)
    DPUSH %rdi                      # push c-addr
    DPUSH %rax                      # push u (on top)
    ret

# (name-end?) ( -- flag )
# True if >IN is still where PARSE-WORD stopped, at the end of a name. The
# interpreter reads every name with it and leaves >IN on the space after, which
# the standard counts as part of parsing the name. So a word that parses text
# by another delimiter (WORD) drops that one space, and only then: after a
# PARSE, or a store to >IN, a space is text.
.balign 16
.global forth_name_end_query
forth_name_end_query:
    mov source_addr(%rip), %rax
    add to_in(%rip), %rax
    xor %ecx, %ecx
    cmp name_end(%rip), %rax
    sete %cl
    neg %rcx
    DPUSH %rcx
    ret

# ---------- EXECUTE (Forth-level) ----------
# ( xt -- )
# Call the execution token. Tail-call: word's RET returns to our caller.
.balign 16
.global forth_execute
forth_execute:

    DPOP %rax
    jmp *%rax                     # tail-call

# ---------- print_signed (internal helper) ----------
# Print signed 64-bit integer from RAX to stdout.
# Uses stack buffer. Clobbers RAX, RCX, RDX, RSI, RDI, R8.
# Caller must save any registers it needs preserved.
.Lprint_signed:
    sub $32, %rsp               # digit buffer

    # Handle negative
    xor %ecx, %ecx              # sign flag = 0
    test %rax, %rax
    jns .Lps_positive
    neg %rax
    mov $1, %ecx
.Lps_positive:
    push %rcx                   # save sign flag

    # Build digits right-to-left
    lea 39(%rsp), %rsi          # RSI = end of buffer
    mov %rsi, %rdi              # RDI = current position
    mov $10, %r8

    # Handle zero
    test %rax, %rax
    jnz .Lps_divloop
    dec %rdi
    movb $'0', (%rdi)
    jmp .Lps_sign

.Lps_divloop:
    test %rax, %rax
    jz .Lps_sign
    xor %edx, %edx
    div %r8
    add $'0', %dl
    dec %rdi
    movb %dl, (%rdi)
    jmp .Lps_divloop

.Lps_sign:
    pop %rcx
    test %ecx, %ecx
    jz .Lps_print
    dec %rdi
    movb $'-', (%rdi)

.Lps_print:
    mov %rsi, %rdx              # length = end - start
    sub %rdi, %rdx
    mov %rdi, %rsi              # buf = start
    call platform_write

    add $32, %rsp
    ret

# ---------- DOT (Forth-level) ----------
# ( n -- )
# Print top of stack as signed decimal with trailing space.
.balign 16
.global forth_dot
forth_dot:

    push %rbx
    DPOP %rax                       # RAX = number to print
    call .Lprint_signed
    mov $' ', %rdi
    call platform_emit
    pop %rbx
    ret

# ---------- DOT-S (Forth-level) ----------
# ( -- )
# Print stack contents non-destructively as <depth> item1 item2 ...
.balign 16
.global forth_dot_s
forth_dot_s:
    push %rbx
    push %rbp

    # Compute depth = (sp0 - DSP) / CELL
    mov %fs:sp0@tpoff, %rbx
    sub %r15, %rbx
    sar $3, %rbx                # rbx = depth

    # Print '<'
    mov $'<', %rdi
    call platform_emit

    # Print depth
    mov %rbx, %rax
    call .Lprint_signed

    # Print '> '
    mov $'>', %rdi
    call platform_emit
    mov $' ', %rdi
    call platform_emit

    # If depth <= 0, done
    test %rbx, %rbx
    jle .Lds_done

    # Walk from bottom (DSP + (depth-2)*CELL) to the second (DSP); then the top
    lea -2(%rbx), %rbp
    shl $3, %rbp
    add %r15, %rbp              # rbp = bottom item address

.Lds_loop:
    cmp %r15, %rbp
    jb .Lds_top
    mov (%rbp), %rax
    call .Lprint_signed
    mov $' ', %rdi
    call platform_emit
    sub $CELL, %rbp
    jmp .Lds_loop

.Lds_top:
    mov %r14, %rax
    call .Lprint_signed
    mov $' ', %rdi
    call platform_emit

.Lds_done:
    pop %rbp
    pop %rbx
    ret

# ---------- BYE (Forth-level) ----------
# ( -- )
# Restore terminal and exit. "Goodbye!" is for a person: a command-line script
# whose output is not going to a terminal (a file, a pipe) leaves quietly, so
# the word does not end up in the data.
.balign 16
.global forth_bye
forth_bye:
    cmpq $0, script_running(%rip)
    je .Lbye_say                    # typed, or piped in: say it
    mov $1, %rdi                    # fd 1 = stdout
    call platform_isatty
    test %rax, %rax
    jz .Lbye_quiet
.Lbye_say:
    lea bye_msg(%rip), %rsi
    mov $bye_len, %rdx
    call platform_write
.Lbye_quiet:
    jmp platform_bye

.section .rodata
bye_msg:    .ascii "Goodbye!\n"
.equ bye_len, . - bye_msg
# Error-report prefixes. The reporter (repl_error in main.s, .Lincl_error
# below) prints err_pfx + the offending token, so an error site chooses its own
# wording by pointing err_pfx at one of these. Keeps every line error on one
# format -- "<why> <token>" -- and on one code path.
err_pfx_question: .ascii "? "
.equ err_pfx_question_len, . - err_pfx_question
err_pfx_conly:    .ascii "compile only: "
.equ err_pfx_conly_len, . - err_pfx_conly
msg_def_open: .ascii "definition still open: "
.equ msg_def_open_len, . - msg_def_open
msg_no_def: .ascii "no definition is open: "
.equ msg_no_def_len, . - msg_no_def
msg_unbalanced: .ascii "unresolved control flow: "
.equ msg_unbalanced_len, . - msg_unbalanced
msg_too_long: .ascii "definition too long: "
.equ msg_too_long_len, . - msg_too_long
msg_is_local: .ascii "is: that name is a local, not a deferred word: "
.equ msg_is_local_len, . - msg_is_local
msg_does_locals: .ascii "does> cannot see the defining word's locals: "
.equ msg_does_locals_len, . - msg_does_locals
msg_rs_paths: .ascii "paths meet with unequal return stacks (this word has locals): "
.equ msg_rs_paths_len, . - msg_rs_paths
msg_rs_start: .ascii "the return stack is not as it was at the start of the word: "
.equ msg_rs_start_len, . - msg_rs_start
msg_rs_none: .ascii "nothing of this word's own on the return stack (it has locals): "
.equ msg_rs_none_len, . - msg_rs_none
msg_rs_left: .ascii "something left on the return stack (this word has locals): "
.equ msg_rs_left_len, . - msg_rs_left
msg_rs_many: .ascii "too much on the return stack (this word has locals): "
.equ msg_rs_many_len, . - msg_rs_many
msg_cf_mismatch: .ascii "mismatched control flow: "
.equ msg_cf_mismatch_len, . - msg_cf_mismatch
msg_leave_full: .ascii "too many pending (limit 32): "   # the limit is MAX_LEAVES
.equ msg_leave_full_len, . - msg_leave_full
msg_redefined: .ascii "redefined "
.equ msg_redefined_len, . - msg_redefined
msg_redef_load: .ascii ": redefined "
.equ msg_redef_load_len, . - msg_redef_load
msg_redef_builtin: .ascii " (was built in)"
.equ msg_redef_builtin_len, . - msg_redef_builtin
msg_redef_wasin: .ascii " (was in "
.equ msg_redef_wasin_len, . - msg_redef_wasin
msg_one_space: .ascii " "
sq_unterminated_name: .ascii "unterminated string"
.equ sq_unterminated_name_len, . - sq_unterminated_name
msg_undef_defer: .ascii ": uninitialized deferred word\n"
.equ msg_undef_defer_len, . - msg_undef_defer
msg_defer_store: .ascii "defer!"      # runs on into the next
msg_not_defer: .ascii ": not a deferred word\n"
.equ msg_not_defer_len, . - msg_not_defer
.equ msg_defer_store_len, . - msg_defer_store
msg_defer_fetch: .ascii "defer@: not a deferred word\n"
.equ msg_defer_fetch_len, . - msg_defer_fetch
msg_does_colon: .ascii "does>: the newest word is a colon definition\n"
.equ msg_does_colon_len, . - msg_does_colon
msg_not_value: .ascii ": not a value or deferred word\n"
.equ msg_not_value_len, . - msg_not_value
msg_uncaught: .ascii "uncaught exception: "
.equ msg_uncaught_len, . - msg_uncaught
msg_uncaught_nl: .ascii "\n"
.text

# ---------- LIT (runtime) ----------
# Pushes the inline 8-byte value that follows the CALL to forth_lit.
# At runtime, the return address on the hardware stack points to the
# inline data.  We read the value, advance past it, and continue.
#
# Compiled code layout:
#   CALL forth_lit      (5 bytes)
#   .quad <value>       (8 bytes)
#   <next instruction>
#
.balign 16
.global forth_lit
forth_lit:

    pop %rax                        # return addr = pointer to inline value
    SAVE_TOP
    mov (%rax), %r14                # the inline value
    add $CELL, %rax                 # skip past inline value
    jmp *%rax                       # continue

# ---------- compile_call (internal) ----------
# Compile a CALL instruction at the code pointer to the address in RAX.
# Advances the code pointer (R13) by 5 bytes.
# Clobbers RCX.
.global compile_call
compile_call:
    CHECK_CODE 5
    movb $0xE8, (%r13)             # E8 opcode (CALL rel32)
    lea 5(%r13), %rcx              # RCX = address after the CALL
    sub %rcx, %rax                 # RAX = relative offset
    mov %eax, 1(%r13)              # write 32-bit relative offset
    add $5, %r13                   # advance the code pointer
    ret

# ---------- compile_word (internal) ----------
# The one place that decides how a reference to a word compiles. The outer
# interpreter comes in at compile_ref, which may leave a number or an address
# waiting (wait_push). POSTPONE, what it leaves to run and COMPILE, come in at
# compile_word, which leaves nothing: a program's own code runs next, and that
# may look at the code pointer.
#
# The calls the compiler makes to its own helpers (forth_lit, the runtime behind
# does>, s" and `to`) are not word
# references and use compile_call directly.
#
# In: RAX = xt, RDX = the word's header, or 0 when the caller has only an xt.
#     With no header, or with (optimize) off, it is a plain call, which is
#     always right. So is LATEST, the one word (does>) can still change: inside
#     a definition LATEST is that definition, but `-1 state !` can compile with
#     none open.
# Clobbers RAX, RCX, RDX, RSI, RDI, R8, R9, R11.
.global compile_word
compile_word:
    movq $0, depth_at(%rip)         # the program may have a branch land here
    movq $0, carry_on(%rip)         #   and it may look at the code pointer
    call compile_ref
    jmp wait_flush

.global compile_ref
compile_ref:
    call rs_check
    test %rdx, %rdx
    jnz 1f
    movq $1, tail_unclean(%rip)     # an xt alone could be any word
    jmp .Lcref_call
1:  call tail_judge                 # RSI = may a call to it become a jump?
    cmpq $0, optimize(%rip)
    je 2f
    cmp %r12, %rdx
    je .Lcref_call
    movzbl 9(%rdx), %edi            # Flags2
    and $F2_TYPE_MASK, %edi
    lea compile_table(%rip), %r8
    jmp *(%r8,%rdi,8)               # RAX = xt, RDX = header, RCX = does_of's
.Lcref_call:
    call wait_flush
2:  call rs_count
    jmp compile_call

# How each type code compiles, one entry for every value the code can hold, so
# no header can index past the end. The routines go by the word's record, whose
# address is at xt-8 (data_stub_open). Nothing is recorded; the word stays as it
# is for ', execute, >body, `to` and `is`.
.section .data.rel.ro,"aw"
.balign 8
compile_table:
    .quad compile_plain_ref         # 0: plain code
    .quad compile_defer_ref         # T_DEFER
    .quad compile_value_ref         # T_VALUE
    .quad compile_plain_ref         # T_NONAME
    .quad compile_constant_ref      # T_CONSTANT
    .quad compile_create_ref        # T_CREATE
    .quad compile_does_ref          # T_DOES
    .rept F2_TYPE_MASK - T_DOES
    .quad compile_plain_ref         # unassigned
    .endr
.text

# A call, and one that may end the definition as a jump if RSI says so.  5 bytes
# A primitive may not need the call (known_word), nor does a short colon word: what it
# is made of is compiled here instead, item by item, as if it had been typed. One that
# became immediate after its `;` is called.
compile_plain_ref:
    cmp code_base(%rip), %rax
    jb known_word
    testb $F_IMMEDIATE, 8(%rdx)
    jnz 1f
    call body_of
    test $BODY_KEPT, %edi
    jnz body_replay
1:  call wait_flush
.Lcpr_call:
    test %rsi, %rsi
    jz compile_call
    # fall through

# ---------- compile_call_tail (internal) ----------
# compile_call, for a callee that does not care whether it was called or jumped
# to: a return compiled right after it becomes a jump (compile_return). The
# compiler's own calls to such helpers come here directly.
# RAX = target.  Clobbers RAX, RCX, RDX.
compile_call_tail:
    mov %rax, tail_target(%rip)
    call compile_call
    mov %r13, tail_end(%rip)
    ret

# ---------- tail_judge (internal) ----------
# What a reference to a word means for tail calls. RAX = xt, RDX = its header,
# both kept. Returns RSI = 1 if a call to it may become a jump, else 0, and marks
# the open definition not clean if calling the word could let something reach a
# return address other than its own. For a does> child it leaves in RCX what does_of
# gives.  Clobbers RCX, RDI.
tail_judge:
    xor %esi, %esi
    cmp %r12, %rdx                  # LATEST: (does>) can still change it
    je .Ltj_unclean
    movzbl 9(%rdx), %ecx            # Flags2
    test $F2_CALLED, %cl
    jnz .Ltj_unclean
    test $F2_CLEAN, %cl
    jnz .Ltj_may
    and $F2_TYPE_MASK, %ecx
    cmp $T_DEFER, %ecx              # its action can be anything
    je .Ltj_unclean
    cmp $T_VALUE, %ecx              # a stub that pushes: nothing to jump to
    je .Ltj_done                    #   where it is compiled in place
    cmp $T_CONSTANT, %ecx
    je .Ltj_done
    cmp $T_CREATE, %ecx
    je .Ltj_done
    cmp $T_DOES, %ecx
    je .Ltj_does
    cmp code_base(%rip), %rax       # a colon word, then, that is not clean, or
                                    #   a primitive with no F2_CALLED
    jae .Ltj_unclean
    jmp .Ltj_may
.Ltj_does:                          # the code is the word's that holds its does>
    call does_of
    test %rcx, %rcx
    jz .Ltj_unclean
    testl $BODY_DOES, 12+SRC_META_BYTES(%rcx)
    jnz .Ltj_may                    # what is before the does> does not count
    testb $F2_CLEAN, 9(%rdi)
    jz .Ltj_unclean
.Ltj_may:
    inc %esi
    ret
.Ltj_unclean:
    movq $1, tail_unclean(%rip)
.Ltj_done:
    ret

# ---------- Short words ----------
# While a definition is open, the outer interpreter notes each number and each reference
# to a word that it compiles (body_number, body_ref). If that is all there is in the
# definition, and there are no more than INLINE_MAX, `;` keeps the list behind the
# header (body_keep), and a reference to the word compiles the list again in place of
# a call (body_replay). A short word in the definition gives the list its own items and
# not itself, so a list never leads to another, and the limit counts what is really
# laid down.
#
# Nothing has to say that it does not belong in a list. body_count is -1 except in a
# definition that `:` began, and becomes -1 for good when an immediate word runs other
# than a comment or `;`, and when the code pointer is not where the last item left it
# (body_at): then something else has laid down code. A definition with locals has run {: .
#
# `does>` starts a new list, of the code after it, and `;` keeps that one. A second does>
# in the definition ends it for good: from a child it could not be told whose it is.

# body_of — RDX = the header of a colon word, kept. EDI = what `;` left at the end of it
# (BODY_KEPT), RCX = where its CodePtr is.
body_of:
    movzbl 8(%rdx), %ecx
    and $F_LENMASK, %ecx
    lea 17(%rdx,%rcx), %rcx
    and $~7, %rcx                   # its CodePtr, as in meta_from_entry
    mov 12+SRC_META_BYTES(%rcx), %edi
    ret

# does_of — RDX = the header of a does> child and RAX = its xt, both kept. RDI = the
# header of the word that holds the does> it has now, and RCX = where the CodePtr of that
# is, or 0 if there is none. It is the newest word whose code starts at or below the code
# after the does>, since code is laid in order.
does_of:
    push %rsi
    mov -CELL(%rax), %rsi
    mov CELL(%rsi), %rsi            # the code after the does>
    mov %rdx, %rdi
1:  xor %ecx, %ecx
    mov (%rdi), %rdi
    test %rdi, %rdi
    jz 2f
    movzbl 8(%rdi), %ecx
    and $F_LENMASK, %ecx
    lea 17(%rdi,%rcx), %rcx
    and $~7, %rcx                   # its CodePtr, as in meta_from_entry
    cmp %rsi, (%rcx)
    ja 1b
2:  pop %rsi
    ret

# body_replay — RCX and EDI from body_of. Compile the items of a short word.
body_replay:
    push %rbx
    push %rbp
    movzbl %dil, %eax
    lea 12+SRC_META_BYTES+4(%rcx), %rbx     # the first item
    lea (%rbx,%rax,CELL), %rax
    push %rax                               # the end of the last
    mov %edi, %ebp
    shr $BODY_NUMBERS, %ebp
1:  cmp (%rsp), %rbx
    je 3f
    mov (%rbx), %rax
    add $CELL, %rbx
    shr $1, %ebp
    jc 2f
    mov %rax, %rdx
    and $~BODY_ADDRESS, %rdx
    push %rax
    call body_of
    pop %rdi
    mov (%rcx), %rax                # its xt
    test $BODY_ADDRESS, %dil
    jnz 4f
    call compile_ref
    jmp 1b
2:  call compile_number
    jmp 1b
4:  call compile_create_ref         # the address of a child, and nothing else
    jmp 1b
3:  pop %rax
    pop %rbp
    pop %rbx
    ret

# body_number — RAX = a number that is about to be compiled.
# body_ref — RDX = the header of a word to which a reference is, RAX = its xt.
# Both keep RAX and RDX.  Clobber RCX, RSI, RDI, R8, R9.
body_number:
    mov body_count(%rip), %rcx
    test %rcx, %rcx
    js 9f
    cmp %r13, body_at(%rip)
    jne body_none
    cmp $INLINE_MAX, %rcx
    jae body_none
    bts %rcx, body_kinds(%rip)
    mov %rax, %rdi
    jmp body_append
body_ref:
    mov body_count(%rip), %rcx
    test %rcx, %rcx
    js 9f
    cmp %r13, body_at(%rip)
    jne body_none
    cmp code_base(%rip), %rax
    jb 1f
    movzbl 9(%rdx), %esi
    and $F2_TYPE_MASK, %esi
    jnz 4f                          # a data word
    call body_of
    test $BODY_KEPT, %edi
    jnz 2f
5:  mov body_count(%rip), %rcx
1:  cmp $INLINE_MAX, %rcx
    jae body_none
    mov %rdx, %rdi
body_append:                        # RDI = the item, RCX = body_count
    lea body_items(%rip), %rsi
    mov %rdi, (%rsi,%rcx,CELL)
    inc %rcx
    mov %rcx, body_count(%rip)
9:  ret
2:  lea 12+SRC_META_BYTES+4(%rcx), %rsi     # a short word: take over its items
    mov %edi, %r8d
    shr $BODY_NUMBERS, %r8d
    mov body_count(%rip), %rcx
    shl %cl, %r8
    movzbl %dil, %edi
    add %rcx, %rdi                  # how many that makes
    cmp $INLINE_MAX, %rdi
    ja body_none
    or %r8, body_kinds(%rip)
    lea body_items(%rip), %r8
    mov %rdi, body_count(%rip)
3:  cmp %rdi, %rcx
    jae 9b
    push (%rsi)
    pop (%r8,%rcx,CELL)
    add $CELL, %rsi
    inc %rcx
    jmp 3b
4:  cmp $T_DOES, %esi
    jne 1b
    call does_of
    test %rcx, %rcx
    jz 5b
    mov 12+SRC_META_BYTES(%rcx), %edi
    test $BODY_DOES, %edi
    jz 5b
    mov body_count(%rip), %rsi      # a child: its address, and then what its does> is
    cmp $INLINE_MAX, %rsi           #   made of
    jae body_none
    lea body_items(%rip), %r8
    lea BODY_ADDRESS(%rdx), %r9
    mov %r9, (%r8,%rsi,CELL)
    incq body_count(%rip)
    jmp 2b
body_none:
    movq $-1, body_count(%rip)
    ret

# body_flush — wait_flush, where what waits is of the items noted.
# Changes no register but the flags.
body_flush:
    cmp %r13, body_at(%rip)
    jne wait_flush
    call wait_flush
    mov %r13, body_at(%rip)
    ret

# body_does — at `does>`, when all that is laid down for it is there: start the list of
# the code after it. That code runs by itself, so what came before does not make it
# unclean: tail_unclean goes from 1 to 2, and back to 1 if something after it does.
# Clobbers RCX.
body_does:
    cmpq $0, tail_unclean(%rip)
    je 1f
    movq $2, tail_unclean(%rip)
1:  cmpq $0, body_kind(%rip)
    jne body_none                   # the second in this definition
    movq $BODY_DOES, body_kind(%rip)
    movq $0, body_count(%rip)
    movq $0, body_kinds(%rip)
    mov %r13, body_at(%rip)
    ret

# body_keep — at `;`, in a definition that is complete, and clean, or clean from its
# does> on: put its list behind its header. If the region has no room for that the word is called, as any other.
# Clobbers RAX, RCX, RDX, RSI, RDI.
body_keep:
    mov body_count(%rip), %rcx
    test %rcx, %rcx
    js 1f
    mov colon_code_len_addr(%rip), %rdi
    add $4+SRC_META_BYTES+4, %rdi   # the end of the header
    lea (%rdi,%rcx,CELL), %rdx
    cmp header_limit(%rip), %rdx
    ja 1f
    mov body_kinds(%rip), %rax
    shl $BODY_NUMBERS, %eax
    add %ecx, %eax
    mov $BODY_KEPT, %esi
    cmpq $0, body_kind(%rip)
    cmovne body_kind(%rip), %esi
    or %esi, %eax
    mov %eax, -4(%rdi)
    lea body_items(%rip), %rsi
    cld
    rep movsq
    mov %rdx, header_here(%rip)
1:  ret

# ---------- What a definition has on the return stack ----------
# The locals of a definition with a frame are on the return stack, under all that the
# definition puts there after {: . So a reference has to know how much that is: rs_cells,
# the cells that the code laid down so far has pushed and not taken off again. It goes up
# and down where that code is laid down: for the six words of rs_table (rs_count), for what
# >R took and is pushed when the block is written out (lay_held), and for the two cells of a
# DO. What >R took and is still held is not in it, and is not on the return stack either.
#
# The count is for every way to a place, so all that meet there have to agree. A branch has a
# note of it in the four bytes of its offset until it is patched, and a CF_DEST has it in the
# tag, above the lowest byte. Both go where the address goes, in whatever order a program has
# them on the stack. A path that has ended (RS_DEAD: behind EXIT, AGAIN, LEAVE and the jump of
# ELSE, REPEAT and ENDOF) does not count where another goes on.
#
# It is kept in every definition, from `:` on, since {: needs to know. But only one with
# locals (rs_locals) is refused if something is wrong with it: anything else may do what it
# likes with the return stack. That is noted (rs_lost), and {: refuses then.
#
# What makes rs_note, and a note of it:
.equ RS_CELLS,   0xFFFF             # rs_cells
.equ RS_DEAD,    1 << 24            # above rs_unloops. No way leads here
.equ RS_BITS,    25
.equ RS_LOOPS,   32                 # with more loops open than this, R> in the innermost
                                    #   ones is not kept from what the loop saved
.equ RS_MAX,     0x7000             # rs_cells stays within this, either way: it is 16 bits

# rs_find — RCX = where in rs_table the primitive RAX is, or 0.
rs_find:
    lea rs_table(%rip), %rcx
1:  cmp (%rcx), %rax
    je 2f
    add $16, %rcx
    cmpq $0, (%rcx)
    jne 1b
    xor %ecx, %ecx
2:  ret
.section .data.rel.ro,"aw"
.balign 8
rs_table:                           # how many cells it puts there, and how many it needs
    .quad forth_to_r
    .long 1, 0
    .quad forth_r_from
    .long -1, 1
    .quad forth_r_fetch
    .long 0, 1
    .quad forth_two_to_r
    .long 2, 0
    .quad forth_two_r_from
    .long -2, 2
    .quad forth_two_r_fetch
    .long 0, 2
    .quad 0
.text

# rs_count — a copy of the primitive RAX is laid down, or a call to it.
# Changes no register but the flags.
rs_count:
    push %rcx
    call rs_find
    test %rcx, %rcx
    jz 1f
    movslq 8(%rcx), %rcx
    call rs_step
1:  pop %rcx
    ret

# rs_step — the code laid down puts ECX more cells there, or takes that many off if it is
# negative. The count has 16 bits, so it stays within RS_MAX: a word with locals that goes
# past it is refused, and in any other the count is lost (rs_lost), which {: refuses. Where
# no way leads the count is used for nothing, and stays as it is.
# Changes no register but the flags.
rs_step:
    push %rax
    movswl rs_cells(%rip), %eax
    add %ecx, %eax
    cmp $RS_MAX, %eax
    jg 1f
    cmp $-RS_MAX, %eax
    jl 1f
    mov %ax, rs_cells(%rip)
    pop %rax
    ret
1:  pop %rax
    testl $RS_DEAD, rs_note(%rip)
    jnz 2f
    movq $1, rs_lost(%rip)
    cmpq $0, rs_locals(%rip)
    jne rs_many
2:  ret

# rs_check — the program refers to the primitive RAX. In a word with locals R> and the like
# may take only what the word itself has put there, and in a loop only since the DO.
# Changes no register but the flags.
rs_check:
    cmpq $0, rs_locals(%rip)
    je 9f
    testl $RS_DEAD, rs_note(%rip)
    jnz 9f
    push %rcx
    push %rdx
    push %rsi
    call rs_find
    test %rcx, %rcx
    jz 8f
    movslq 12(%rcx), %rcx
    jrcxz 8f
    movswq rs_cells(%rip), %rdx
    add wait_held(%rip), %rdx       # RDX = what the program sees there
    movzbl rs_unloops(%rip), %esi
    neg %rsi
    add do_depth(%rip), %rsi        # the loop it is in, not counting those UNLOOP has left
    jle 2f
    cmp $RS_LOOPS, %rsi
    ja 2f
    push %rdi
    lea rs_floors-8(%rip), %rdi
1:  cmp (%rdi,%rsi,8), %rdx         # it can have left the loop around this one before
    jge 3f
    dec %rsi
    jnz 1b
    xor %edi, %edi
    jmp 4f
3:  mov (%rdi,%rsi,8), %rdi
4:  sub %rdi, %rdx
    pop %rdi
2:  cmp %rcx, %rdx
    jl rs_none
8:  pop %rsi
    pop %rdx
    pop %rcx
9:  ret

# The refusals. The word that the interpreter has at hand is named behind them.
rs_none:
    lea msg_rs_none(%rip), %rax
    mov $msg_rs_none_len, %edx
    jmp rs_refuse
rs_left:
    lea msg_rs_left(%rip), %rax
    mov $msg_rs_left_len, %edx
    jmp rs_refuse
rs_many:
    lea msg_rs_many(%rip), %rax
    mov $msg_rs_many_len, %edx
    jmp rs_refuse
rs_start:
    lea msg_rs_start(%rip), %rax
    mov $msg_rs_start_len, %edx
rs_refuse:
    mov %rax, err_pfx_addr(%rip)
    mov %rdx, err_pfx_len(%rip)
    call tail_reset                 # something may be waiting
    jmp .Lcf_abort

# rs_join — a branch with the note ECX lands here.  Changes no register but RCX and the flags.
rs_join:
    test $RS_DEAD, %ecx
    jnz 9f
    testl $RS_DEAD, rs_note(%rip)
    jnz 2f
rs_differ:
    xor rs_note(%rip), %ecx
    test $RS_CELLS, %ecx
    jz 9f
    movq $1, rs_lost(%rip)
    cmpq $0, rs_locals(%rip)
    je 9f
    lea msg_rs_paths(%rip), %rax
    mov $msg_rs_paths_len, %edx
    jmp rs_refuse
2:  mov %ecx, rs_note(%rip)         # the only way to come here
9:  ret

# rs_back — a branch goes back to the place whose tag cf_check_tag saw last. If no way led to
# that place, a program has mixed up the branches so that one now does: then what was compiled
# there went by a count that nobody knows to be right, and that is a mismatch too.
# Changes no register but the flags.
rs_back:
    testl $RS_DEAD, rs_note(%rip)
    jnz 9b
    push %rcx
    mov rs_dest(%rip), %ecx
    test $RS_DEAD, %ecx
    jz 1f
    mov rs_note(%rip), %ecx
    not %ecx
1:  call rs_differ
    pop %rcx
    ret

# rs_tag — RCX = the tag of a CF_DEST that is here.
rs_tag:
    mov rs_note(%rip), %ecx
    shl $8, %rcx
    or $CF_DEST, %rcx
    ret

# ---------- tail_reset (internal) ----------
# Forget the open definition: `:` and `:noname` start from this, `;` and every
# abort path leave it. DO nesting is in it because UNLOOP is counted against it.
# Changes no register.
.global tail_reset
tail_reset:
    movq $0, tail_end(%rip)
    movq $0, tail_target(%rip)
    movq $0, tail_join(%rip)
    movq $0, tail_unloops(%rip)
    movq $0, tail_unclean(%rip)
    movq $0, tail_by_hand(%rip)
    movq $0, tail_self_count(%rip)
    movq $-1, body_count(%rip)
    movq $0, body_kind(%rip)
    movq $0, rs_note(%rip)
    movq $0, rs_lost(%rip)
    movq $0, rs_locals(%rip)
    call wait_forget
    movq $0, wait_direct(%rip)
    movq $0, depth_at(%rip)
    movq $0, do_depth(%rip)
    movq $0, leave_count(%rip)
    ret

# ---------- compile_return (internal) ----------
# Compile the way out of a definition, for `;` and EXIT: release the locals and
# return. If the last thing compiled is a call that allows it, that call is taken
# back and the definition ends in a jump to its callee:
#
#   call foo ; <release> ; ret      becomes      <release> ; jmp foo
#
# Not when a branch lands on the return as well: that path has no call to turn
# into a jump. Not in a definition with bytes laid down by hand.
#
# A call to the definition itself (RECURSE) may become a jump only if the whole
# definition turns out clean, which is known at `;`. So EXIT compiles it plainly
# and notes where it is, and tail_self_exits goes back to it.
#
# In: RDX = 1 at `;`, 0 at EXIT.  Clobbers RAX, RCX, RDX, RSI, RDI.
compile_return:
    cmpq $0, rs_locals(%rip)
    je 1f
    testl $RS_DEAD, rs_note(%rip)
    jnz 1f
    cmpw $0, rs_cells(%rip)         # with locals nothing else may be left there
    jne rs_left
1:  orl $RS_DEAD, rs_note(%rip)
    movq $0, tail_unloops(%rip)     # what follows is reached some other way
    cmpq $0, optimize(%rip)
    je .Lcr_plain
    cmpq $0, tail_by_hand(%rip)
    jne .Lcr_plain
    cmp %r13, tail_end(%rip)
    jne .Lcr_plain
    cmp %r13, tail_join(%rip)
    je .Lcr_plain
    mov colon_code_len_addr(%rip), %rax
    mov -8(%rax), %rax              # this definition's own code
    cmp %rax, tail_target(%rip)
    jne .Lcr_jump
    test %rdx, %rdx
    jz .Lcr_self_exit
    cmpq $0, tail_unclean(%rip)
    jne .Lcr_plain
.Lcr_jump:
    movq $0, tail_end(%rip)
    sub $5, %r13                    # take the call back
    call compile_local_release
    mov tail_target(%rip), %rax
    jmp compile_branch_back         # JMP rel32
.Lcr_plain:
    movq $0, tail_end(%rip)
    call compile_local_release
    jmp compile_ret
.Lcr_self_exit:
    cmpq $MAX_SELF_EXITS, tail_self_count(%rip)
    jae .Lcr_plain                  # no room to note it: it stays a call
    lea -5(%r13), %rax
    push %rax                       # the call
    call .Lcr_plain
    pop %rax
    mov tail_self_count(%rip), %rcx
    lea tail_self_sites(%rip), %rdx
    shl $4, %rcx
    mov %rax, (%rdx,%rcx)
    lea -1(%r13), %rax
    mov %rax, 8(%rdx,%rcx)          # the RET
    incq tail_self_count(%rip)
    ret

# tail_self_exits — at `;`, in a definition that is clean: turn each noted
# `recurse exit` into a jump to the start. The release code moves down over the
# call, the jump takes the five bytes after it, and the RET is never reached.
# Clobbers RAX, RCX, RDX, RSI, RDI.
tail_self_exits:
    mov tail_self_count(%rip), %rdx
.Ltse_next:
    dec %rdx
    js .Ltse_done
    mov %rdx, %rax
    shl $4, %rax
    lea tail_self_sites(%rip), %rcx
    mov (%rcx,%rax), %rdi           # the call
    mov 8(%rcx,%rax), %rax          # the RET
    lea 5(%rdi), %rsi
    mov %rax, %rcx
    sub %rsi, %rcx                  # length of the release code
    cld
    rep movsb                       # leaves RDI five bytes before the RET
    movb $0xE9, (%rdi)
    mov colon_code_len_addr(%rip), %rcx
    mov -8(%rcx), %rcx
    sub %rax, %rcx                  # the jump ends where the RET is
    mov %ecx, 1(%rdi)
    jmp .Ltse_next
.Ltse_done:
    ret

# A constant's number and a created word's body address wait like a number that
# was typed. Each is the first cell of the word's record, and nothing writes that
# cell once the word is complete.
#                 13 bytes if it is pushed after all, or up to 17
compile_constant_ref:
    mov -CELL(%rax), %rax
    mov (%rax), %rax
    xor %ecx, %ecx                  # WAIT_NUMBER
    jmp wait_push
compile_create_ref:
    mov -CELL(%rax), %rax
    mov (%rax), %rax
    mov $WAIT_ADDRESS, %ecx
    jmp wait_push

# Load the cell when the code runs, since `to` may write it at any time: what `cell @` would
# compile, the cell's address known.
compile_value_ref:
    mov -CELL(%rax), %rax
    mov $WAIT_ADDRESS, %ecx
    call wait_push
    lea dict_fetch(%rip), %rdx
    lea forth_fetch(%rip), %rax
    jmp known_word
# Call through the cell, since `is` may write it at any time. Until it does, the
# cell holds the stub that reports the word as uninitialized.
#   call *cell(%rip)                                                 6 bytes
compile_defer_ref:
    call wait_flush
    CHECK_CODE 6
    movb $0xFF, 0(%r13)
    movb $0x15, 1(%r13)
    mov -CELL(%rax), %rax
    lea 6(%r13), %rcx
    sub %rcx, %rax
    mov %eax, 2(%r13)
    add $6, %r13
    ret

# Push the body address, then call the does> code: the two cells of the word's
# record.                                                    18 to 22 bytes
# If that code is short, the address waits, and what the code is made of is compiled
# here in place of the call. A child that became immediate is called, as a colon word is.
# RCX = from tail_judge, where the CodePtr of the word with the does> is, or 0.
compile_does_ref:
    test %rcx, %rcx
    jz 1f
    testb $F_IMMEDIATE, 8(%rdx)
    jnz 1f
    mov 12+SRC_META_BYTES(%rcx), %edi
    test $BODY_DOES, %edi
    jz 1f
    push %rcx
    push %rdi
    call compile_create_ref
    pop %rdi
    pop %rcx
    jmp body_replay
1:  call wait_flush
    mov -CELL(%rax), %rax
    push %rax
    mov (%rax), %rax
    call compile_literal_imm
    pop %rax
    mov CELL(%rax), %rax
    jmp .Lcpr_call

# ---------- Waiting items: the top of the stack ----------
# What a word leaves on the stack is not put there when the word is compiled. The
# compiler keeps a model of the top of the stack instead: a queue of items (wait_items,
# the oldest first), each of which says where its value is, and how many items that were
# on the stack in front of all this have come off it (wait_taken). The next word takes its
# operands from where they are, and what it leaves is an item again. So a push, a pop and
# a SWAP lay down nothing, and R15 stays where it is until the items are written out.
#
# The rule: everything waiting is written out (wait_flush) before any call or branch, any
# place a branch lands, any immediate word without F2_WAITS, a word that has no
# K_ code, and the end of a line that is not one of a file. Then the stack is what it always
# is: the top in R14, the rest in memory, R15 at the second item. So nothing waits whenever
# anything but the outer interpreter's own loop is running, and the code pointer can be
# trusted there.
#
# Loads, stores and probes are laid down where their word stands. What is put off is only
# what the stack looks like.
#
# An item is a value and a type, and the type is one of these:
.equ WAIT_NUMBER,  0
.equ WAIT_ADDRESS, 1                # points into the dictionary
.equ WAIT_REG,     2                # in the register that bits 8-11 have the number of,
                                    #   and the value is still to be added to it
.equ WAIT_CELL,    4                # was on the stack before. The value is how many were
                                    #   above it, so it is at 8*(value-1)(%r15). Bits 8-11
                                    #   have a register that it is in as well, if not 0
.equ WAIT_INDEX,   8                # the index of the innermost loop, which is in RBX and
                                    #   RBP (see DO), times a scale, and an offset. The
                                    #   value is the offset, and bit 0 says if that is an
                                    #   address
.equ WAIT_SCALE_AT, 4               # bits 4-5: the scale, as a power of 2
.equ WAIT_SCALE,   0x30
.equ WAIT_REG_AT,  8
.equ WAIT_TOP,     WAIT_REG + (14 << WAIT_REG_AT)       # what was the top, in R14
.equ MAX_WAITING,  8
.equ MAX_HELD,     4
.equ CARRY_LOCALS, 8                # so many locals can be in registers in a loop
# The first two are known, and a pure word with nothing else for its inputs is worked out
# while compiling (known_fold). An index has a scale and an offset, and what only changes
# those lays down nothing: `arr i cells +` is one item (known_add, known_scale). So does
# what adds a number to an item in a register.
#
# Items are in R14, once what was the top is taken, and in RSI, RDI and R8-R11. RAX, RCX
# and RDX are free for what one word does with its operands, or the writing out.
.equ ITEM_REGS,    0xFC0            # RSI, RDI, R8-R11: a bit for the number of each
#
# Three things wait beside the queue:
# - What >R took from it (wait_held), until R> puts it back. These items are in front of
#   wait_items, the last one the lowest, so whatever looks for a register that is in use sees
#   them all in one go (items_all). If they are written out they are pushed, the oldest first.
#   While a loop is compiled for the second time, the locals it has in registers are the oldest
#   of these (carry_locals).
# - A comparison (wait_compare, its K_ code), for IF, WHILE or UNTIL to make one compare
#   and jump of it (compile_test). Its operands are still in the queue. Anything else that
#   touches the queue has it made a flag first (wait_flag).
# - The last load (wait_late), whose item is in the queue as the register it will be in.
#   If that turns out to be the top when the items are written out, it goes to R14 at
#   once. It is laid down before anything else is. The load of the new top that is the probe
#   of DROP or >R waits in the same way (probe_top).

# compile_number — a number the program gives: RAX.  Clobbers RAX, RCX, RDX, RSI.
compile_number:
    cmpq $0, optimize(%rip)
    je compile_literal_imm
    xor %ecx, %ecx                  # WAIT_NUMBER
    # fall through

# wait_push — RAX = value, RCX = type. If there is no room, the others are
# written out first.  Clobbers RDX, RSI.
wait_push:
    call carry_note_item
    call push_item
    mov %r13, carry_at(%rip)
    ret
push_item:
    call wait_flag
    cmpq $MAX_WAITING, wait_count(%rip)
    jb 1f
    call wait_flush
1:  DEPTH 0, 1
    DEPTH_MARK
wait_append:
    mov wait_count(%rip), %rdx
    shl $4, %rdx
    lea wait_items(%rip), %rsi
    mov %rax, (%rsi,%rdx)
    mov %rcx, 8(%rsi,%rdx)
    incq wait_count(%rip)
    ret

# wait_settle — the end of a word with F2_WAITS that may leave something waiting.
# Only the outer interpreter knows what comes next. If a program ran the word
# (`postpone literal`), its own code comes next, and that may look at the code pointer.
wait_settle:
    cmpq $0, wait_direct(%rip)
    je wait_flush
    ret

# wait_forget — nothing waits any more, and nothing is laid down.  Changes no register.
wait_forget:
    movq $0, wait_count(%rip)
    movq $0, wait_held(%rip)
    movq $0, wait_taken(%rip)
    movq $0, wait_compare(%rip)
    movq $0, wait_late(%rip)
    movq $0, lay_bias(%rip)
    movq $0, lay_flags(%rip)
    movq $0, carry_on(%rip)
    movq $0, carry_locals(%rip)
    ret

# wait_room — is there room for whatever one word lays down, with everything written out
# in front of it?  Clobbers RCX, RDX.
.equ WAIT_ROOM, 640
wait_room:
    mov code_limit(%rip), %rcx
    lea WAIT_ROOM(%r13), %rdx
    cmp %rcx, %rdx
    ja 1f
    ret
1:  call wait_forget
    jmp code_full

# wait_flag — a comparison that waits is wanted as a flag after all.
# wait_flush — write out everything that waits.
# Neither changes a register but the flags.
wait_flag:
    cmpq $0, wait_compare(%rip)
    jne 1f
    ret
1:  push %rax
    mov $1, %eax
    jmp 1f
.global wait_flush
wait_flush:
    cmpq $0, wait_count(%rip)
    jne 2f
    cmpq $0, wait_taken(%rip)
    jne 2f
    cmpq $0, wait_held(%rip)
    jne 2f
    cmpq $0, wait_late(%rip)        # its item can have been dropped
    jne 2f
    ret
2:  push %rax
    xor %eax, %eax
1:  push %rbx
    push %rcx
    push %rdx
    push %rsi
    push %rdi
    push %rbp
    push %r8
    push %r9
    push %r10
    push %r11
    test %eax, %eax
    jnz 3f
    call wait_write
    jmp 4f
3:  call lay_flag
4:  pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rbp
    pop %rdi
    pop %rsi
    pop %rdx
    pop %rcx
    pop %rbx
    pop %rax
    ret

# wait_pull — make the queue at least ECX items long, with items from the stack under it.
# Clobbers RAX, RCX, RDX, R8, R11.
wait_pull:
    mov wait_count(%rip), %rax
    cmp %rcx, %rax
    jae 3f
    lea wait_items(%rip), %r11
    mov %rax, %rdx
    shl $4, %rdx
    add %r11, %rdx                  # the others move up
1:  cmp %r11, %rdx
    je 2f
    sub $16, %rdx
    mov (%rdx), %r8
    mov %r8, 16(%rdx)
    mov 8(%rdx), %r8
    mov %r8, 24(%rdx)
    jmp 1b
2:  mov wait_taken(%rip), %rax
    mov $WAIT_CELL, %edx
    test %rax, %rax
    mov $WAIT_TOP, %r8d
    cmovz %r8d, %edx
    mov %rax, (%r11)
    mov %rdx, 8(%r11)
    incq wait_taken(%rip)
    incq wait_count(%rip)
    jmp wait_pull
3:  ret

# operands — RBX = where the oldest of the ECX newest items is, pulled if need be.
# Clobbers as wait_pull does.
operands:
    push %rcx
    call wait_pull
    pop %rcx
    mov wait_count(%rip), %rbx
    sub %rcx, %rbx
    shl $4, %rbx
    lea wait_items(%rip), %rax
    add %rax, %rbx
    ret

# wait_write — the work of wait_flush. Each item goes to its place: the newest to R14, and
# the others to cells. What is in its place already is left alone. An item may be on its
# way to a cell that another is still to be read from, or to R14 while that is, so nothing
# is written that is still wanted. If that holds up all of them they go round in a circle:
# then one of them goes to RDX, which frees the place it was in. RAX is the way from cell
# to cell. The flags are kept if lay_flags is set, for a compare in front of it.
# Clobbers all but R12, R14, R15.
wait_write:
    movq $0, carry_on(%rip)         # the block ends here, and it was not a whole loop
    movq $0, carry_locals(%rip)     # they are pushed with the rest: this is laid down again
    cmpq $0, wait_compare(%rip)
    je 1f
    call lay_flag
1:  call wait_room
    xor %eax, %eax
    cmp %r13, depth_at(%rip)        # is the count of items good? It stays so
    sete %al
    push %rax

    cmpq $0, wait_late(%rip)        # is the last load the top, and nothing else?
    je 3f
    mov wait_count(%rip), %rsi
    test %rsi, %rsi
    jz 2f
    lea wait_items-16(%rip), %rax
    shl $4, %rsi
    add %rax, %rsi
    mov wait_late_reg(%rip), %r9
    mov %r9, %rax
    shl $WAIT_REG_AT, %rax
    cmpq $WAIT_REG + (15 << WAIT_REG_AT), wait_late_item+8(%rip)
    jne 1f
    or $WAIT_CELL, %rax             # the load of a new top: a word that puts others under it
    cmp %rax, 8(%rsi)               #   has a probe in front of it, and then this waits no more
    jne 2f
    jmp 4f
1:  cmpq $0, (%rsi)
    jne 2f
    or $WAIT_REG, %rax
    cmp %rax, 8(%rsi)
    jne 2f
4:  call reg_shared
    jz 3f
2:  call lay_late
3:  call lay_held                   # while each is still where it was
    mov $1, %ecx                    # there has to be a top, and what was the top has to
    mov wait_count(%rip), %rax      #   have a place
    test %rax, %rax
    jz 4f
    cmpq $0, wait_taken(%rip)
    jne 5f
    lea 1(%rax), %rcx
4:  call wait_pull
5:  mov wait_taken(%rip), %rbp
    mov %rbp, %rcx
    sub wait_count(%rip), %rcx      # so many cells less
    push %rcx
    jns 6f
    neg %rcx
    shl $3, %rcx
    mov %rcx, lay_bias(%rip)        # R15 moves first, and the cells are that much further
    neg %rcx
    call lay_move_dsp
6:  dec %rbp                        # item n goes to cell RBP-n
    lea wait_items(%rip), %rbx

    # EDI = the items that are still to go, a bit each
    xor %edi, %edi
    xor %esi, %esi
    mov %rbx, %rdx
    mov %rbp, %rax
    mov wait_count(%rip), %rcx
1:  bts %esi, %edi
    dec %rcx
    jz 3f                           # the top
    testb $WAIT_CELL, 8(%rdx)
    jz 2f
    cmp %rax, (%rdx)
    jne 2f
    btr %esi, %edi                  # it is there
2:  inc %esi
    dec %rax
    add $16, %rdx
    jmp 1b
3:
    cmpq $0, wait_late(%rip)        # its address may be in one of those registers
    jne .Lww_round
    mov %rbx, %rsi                  # what two of them share is worked out once
    mov wait_count(%rip), %rdx
4:  mov 8(%rsi), %r9
    testb $WAIT_REG, %r9b
    jz 5f
    cmpq $0, (%rsi)
    je 5f
    shr $WAIT_REG_AT, %r9d
    call reg_shared
    jz 5f
    call add_in_place
5:  add $16, %rsi
    dec %rdx
    jnz 4b
.Lww_round:
    test %edi, %edi
    jz .Lww_done
    push %rdi
    xor %esi, %esi
1:  lea 1(%rsi), %eax
    cmp wait_count(%rip), %rax
    jae 3f                          # the top is not one of these
    bt %esi, %edi
    jnc 2f
    mov %rbp, %rax
    sub %rsi, %rax
    call cell_wanted
    jnz 2f
    call lay_item_cell
    btr %esi, %edi
2:  inc %esi
    jmp 1b
3:  pop %rax
    bt %esi, %edi                   # ESI = the top's number
    jnc 4f
    call top_wanted
    jnz 4f
    btr %esi, %edi
    cmpq $0, wait_late(%rip)
    jne 5f
    call item_at
    mov $14, %r9d
    call lay_to
    jmp .Lww_round
5:  movq $14, wait_late_reg(%rip)
    call lay_late
    jmp .Lww_round
4:  cmp %eax, %edi
    jne .Lww_round
    # A circle. The top is the one to take out of it, or else the oldest
    bt %esi, %edi
    jnc 6f
    call item_at
    cmp $WAIT_CELL, %r10
    je 8f
6:  xor %esi, %esi
7:  bt %esi, %edi
    jnc 9f
    call item_at
    cmp $WAIT_CELL, %r10
    je 8f
9:  inc %esi
    jmp 7b
8:  mov $2, %r9d
    push %r11
    call lay_to
    pop %r11
    orq $2 << WAIT_REG_AT, 8(%r11)
    jmp .Lww_round
.Lww_done:
    pop %rcx
    test %rcx, %rcx
    jle 1f
    shl $3, %rcx
    call lay_move_dsp               # it moves last, when cells come off
1:  movq $0, wait_count(%rip)
    movq $0, wait_taken(%rip)
    movq $0, lay_bias(%rip)
    pop %rax
    test %eax, %eax
    jz 1f
    DEPTH_MARK
1:  ret

# item_at — RAX = the value of item number ESI, R10 = its type, R11 = where that is.
item_at:
    mov %esi, %r11d
    shl $4, %r11d
    add %rbx, %r11
    mov (%r11), %rax
    mov 8(%r11), %r10
    ret

# cell_wanted — `jnz` if an item of those in EDI, but not number ESI, is still to be read
# from cell RAX.  top_wanted — the same for R14.  Clobber RCX, RDX, R11.
cell_wanted:
    mov %rax, %r11
    mov $WAIT_CELL, %edx
    jmp 1f
top_wanted:
    mov $14 << WAIT_REG_AT, %edx
1:  mov wait_count(%rip), %rcx
2:  dec %rcx
    js 5f
    bt %ecx, %edi
    jnc 2b
    cmp %esi, %ecx
    je 2b
    mov %rcx, %r8
    shl $4, %r8
    add %rbx, %r8
    cmp $WAIT_CELL, %edx
    jne 3f
    cmp %rdx, 8(%r8)
    jne 2b
    cmp %r11, (%r8)
    jne 2b
    jmp 4f
3:  mov 8(%r8), %r8
    and $~0xFF, %r8d
    cmp %edx, %r8d
    jne 2b
4:  test %rsp, %rsp
    ret
5:  xor %ecx, %ecx
    ret

# lay_item_cell — item number ESI, to its cell. RAX is written on the way unless it is in
# a register or a number of 32 bits.  Keeps RBX, RBP, RSI, RDI.
lay_item_cell:
    call item_at
    cmp $WAIT_REG, %r10
    jae 1f
    movslq %eax, %rcx
    cmp %rax, %rcx
    jne 2f
    push %rax
    mov $0xC7 + OP_W, %edx          # movq $n, cell
    xor %r9d, %r9d
    call 3f
    pop %rax
    mov %eax, (%r13)
    add $4, %r13
    ret
1:  testb $WAIT_REG + WAIT_CELL, %r10b
    jz 2f
    mov %r10d, %r9d
    shr $WAIT_REG_AT, %r9d
    testb $WAIT_CELL, %r10b
    jz 4f
    test %r9d, %r9d
    jz 2f
    jmp 5f
4:  test %rax, %rax
    jz 5f
2:  xor %r9d, %r9d
    call lay_to
5:  mov $0x89 + OP_W, %edx          # mov reg, cell
3:  mov %rbp, %rax
    sub %rsi, %rax
    jmp lay_cell

# lay_held — push the items that >R took, the oldest first. None of these changes the flags.
#   push reg   or  push cell   or  push $n   or  what makes it in RAX ; push %rax
# Clobbers RAX, RCX, RDX, RSI, R8, R9, R10, R11.
lay_held:
    lea wait_items(%rip), %rsi
1:  cmpq $0, wait_held(%rip)
    je 9f
    decq wait_held(%rip)
    push %rcx
    mov $1, %ecx
    call rs_step                    # one of the pushes below
    pop %rcx
    sub $16, %rsi
    mov (%rsi), %rax
    mov 8(%rsi), %r10
    mov %r10d, %r9d
    shr $WAIT_REG_AT, %r9d
    testb $WAIT_CELL, %r10b
    jz 2f
    test %r9d, %r9d
    jnz 5f
    mov $6, %r9d
    mov $0xFF, %edx                 # pushq cell
    call lay_cell
    jmp 1b
2:  testb $WAIT_REG, %r10b
    jz 3f
    test %rax, %rax
    jz 5f
    jmp 4f
3:  testb $WAIT_INDEX, %r10b
    jnz 4f
    movslq %eax, %rcx
    cmp %rax, %rcx
    jne 4f
    movb $0x68, (%r13)              # pushq $n, 32 bits signed
    mov %eax, 1(%r13)
    add $5, %r13
    jmp 1b
4:  xor %r9d, %r9d
    call lay_to
5:  cmp $8, %r9d
    jb 6f
    movb $0x41, (%r13)
    inc %r13
6:  and $7, %r9d
    or $0x50, %r9d
    movb %r9b, (%r13)
    inc %r13
    jmp 1b
9:  ret

# lay_move_dsp — RCX = how many bytes R15 goes up, or down if it is negative.
#   add $n, %r15 or sub $n, %r15, or lea n(%r15), %r15 to keep the flags
lay_move_dsp:
    cmpq $0, lay_flags(%rip)
    jne 1f
    mov $WAIT_REG + (15 << WAIT_REG_AT), %r10d
    xor %edx, %edx
    mov %rcx, %rdi
    test %rcx, %rcx
    jns lay_op_imm
    neg %rdi
    mov $0x28, %edx
    jmp lay_op_imm
1:  mov %rcx, %rax
    mov $0x8D + OP_W, %edx
    mov $15, %r9d
    mov $15, %r11d
    jmp lay_rb

# ---------- Laying down an instruction ----------
# An opcode is one byte, and what goes with it:
.equ OP_0F,   0x100                 # 0F in front of it
.equ OP_16,   0x200                 # 66 in front of it: 16 bits
.equ OP_W,    0x400                 # 64 bits
.equ OP_BYTE, 0x800                 # the register is one of 8 bits
.equ OP_IMM_AT, 28                  # bits 28-30: how many bytes follow the operands
# In all of these EDX = the opcode and R9 = the register in it, or the digit that belongs
# to the opcode. They keep RDX, R9 and all the registers they do not name.

# lay_head — the prefixes and the opcode. ECX = 1 if the other register is one of R8-R15.
# Clobbers RCX, R8.
lay_head:
    testl $OP_16, %edx
    jz 1f
    movb $0x66, (%r13)
    inc %r13
1:  mov %r9d, %r8d
    shr $3, %r8d
    lea (%rcx,%r8,4), %ecx          # REX.R and REX.B
    testl $OP_W, %edx
    jz 1f
    or $0x08, %ecx
1:  test %ecx, %ecx
    jnz 2f
    testl $OP_BYTE, %edx            # SIL and DIL need a REX, whatever is in it
    jz 3f
    cmp $4, %r9d
    jb 3f
2:  or $0x40, %ecx
    movb %cl, (%r13)
    inc %r13
3:  testl $OP_0F, %edx
    jz 4f
    movb $0x0F, (%r13)
    inc %r13
4:  movb %dl, (%r13)
    inc %r13
    ret

# lay_rr — the other operand is register R11.  Clobbers RCX, R8, R11.
lay_rr:
    mov %r11d, %ecx
    shr $3, %ecx
    call lay_head
    mov %r9d, %ecx
    and $7, %ecx
    and $7, %r11d
    lea 0xC0(%r11,%rcx,8), %ecx
    movb %cl, (%r13)
    inc %r13
    ret

# lay_rb — it is the memory at EAX(R11), for any register but RBP, R12 and R13. For RSP that
# is counted from the locals, so what the definition has pushed on top of them comes to it.
# Clobbers RCX, R8, R11.
lay_rb:
    cmp $4, %r11d
    je .Llrb_local
    mov %r11d, %ecx
    shr $3, %ecx
    call lay_head
    mov %r9d, %ecx
    and $7, %ecx
    and $7, %r11d
    lea (%r11,%rcx,8), %ecx
    test %eax, %eax
    jz 2f
    movsbl %al, %r11d
    cmp %eax, %r11d
    jne 1f
    or $0x40, %ecx
    movb %cl, (%r13)
    movb %al, 1(%r13)
    add $2, %r13
    ret
1:  or $0x80, %ecx
    movb %cl, (%r13)
    mov %eax, 1(%r13)
    add $5, %r13
    ret
2:  movb %cl, (%r13)
    inc %r13
    ret
.Llrb_local:
    xor %ecx, %ecx
    call lay_head
    movswl rs_cells(%rip), %r11d
    lea (%rax,%r11,CELL), %r11d
    mov %r9d, %ecx
    and $7, %ecx
    lea 0x04(,%rcx,8), %ecx
    movb $0x24, 1(%r13)             # the SIB byte that RSP has to have
    test %r11d, %r11d
    jnz 3f
    cmp $14, %r9d                   # or else a push of it would be the code of R@, and DIS
    jne 2f                          #   would say so
3:  movsbl %r11b, %r8d
    cmp %r11d, %r8d
    jne 1f
    or $0x40, %ecx
    movb %cl, (%r13)
    movb %r11b, 2(%r13)
    add $3, %r13
    ret
1:  or $0x80, %ecx
    movb %cl, (%r13)
    mov %r11d, 2(%r13)
    add $6, %r13
    ret
2:  movb %cl, (%r13)
    add $2, %r13
    ret

# lay_cell — it is the stack cell RAX, counted as WAIT_CELL does.
# Clobbers RAX, RCX, R8, R11.
lay_cell:
    lea -CELL(,%rax,CELL), %rax
    add lay_bias(%rip), %rax
    mov $15, %r11d
    jmp lay_rb

# lay_val — it is the item with the value RAX and the type R10, which is in a register, with
# nothing to add to it, or in a cell.  Clobbers RAX, RCX, R8, R11.
lay_val:
    mov %r10d, %r11d
    shr $WAIT_REG_AT, %r11d
    testb $WAIT_CELL, %r10b
    jz lay_rr
    test %r11d, %r11d
    jnz lay_rr
    call carry_read
    jmp lay_cell

# lay_mem — it is the memory at the address that the item RAX, R10 is. RAX is written on
# the way if that is a cell, an address too far from here, or an index with a scale, and
# the instruction may then not store it.
# Clobbers RAX, RCX, R8, R10, R11.
lay_mem:
    testb $WAIT_INDEX, %r10b
    jnz .Llm_index
    testb $WAIT_REG + WAIT_CELL, %r10b
    jz 2f
    mov %r10d, %r11d
    shr $WAIT_REG_AT, %r11d
    testb $WAIT_CELL, %r10b
    jz lay_rb                       # n(%reg)
    test %r11d, %r11d
    jnz 1f
    call carry_read
    push %rdx
    push %r9
    mov $0x8B + OP_W, %edx          # mov cell, %rax
    xor %r9d, %r9d
    call lay_cell
    pop %r9
    pop %rdx
    xor %r11d, %r11d
1:  xor %eax, %eax
    jmp lay_rb
2:  mov %rax, %rcx
    sub %r13, %rcx
    movslq %ecx, %r11
    cmp %rcx, %r11
    jne 3f
    sub $32, %rcx                   # more than there is to its end
    movslq %ecx, %r11
    cmp %rcx, %r11
    jne 3f
    xor %ecx, %ecx
    call lay_head
    mov %r9d, %ecx
    and $7, %ecx
    lea 0x05(,%rcx,8), %ecx         # n(%rip)
    movb %cl, (%r13)
    mov %edx, %ecx
    shr $OP_IMM_AT, %ecx
    lea 5(%r13,%rcx), %r8           # counted from where the instruction ends
    sub %r8, %rax
    mov %eax, 1(%r13)
    add $5, %r13
    ret
3:  push %r9
    xor %r9d, %r9d
    call lay_imm
    pop %r9
    xor %r11d, %r11d
    xor %eax, %eax
    jmp lay_rb
.Llm_index:
    testl $0xFF00, %r10d
    jnz 1f
    xor %ecx, %ecx
    call lay_reach
1:  xor %ecx, %ecx
    call lay_head
    mov %r9d, %r11d
    and $7, %r11d
    lea 0x04(,%r11,8), %r11d        # the registers are in the next byte
    mov %r10d, %ecx
    shr $8, %ecx
    movb %r11b, (%r13)
    movb %cl, 1(%r13)
    add $2, %r13
    and $7, %ecx
    cmp $5, %ecx                    # no base: the offset is 32 bits, whatever it is
    je 5f
    test %eax, %eax
    jz 6f
    movsbl %al, %ecx
    cmp %eax, %ecx
    jne 4f
    orb $0x40, -2(%r13)             # disp8
    movb %al, (%r13)
    inc %r13
    ret
4:  orb $0x80, -2(%r13)             # disp32
5:  mov %eax, (%r13)
    add $4, %r13
6:  ret

# lay_reach — make the memory at an index item something that one instruction can have
# as its operand, by way of the register numbered RCX: 0 for RAX, or 1 for RCX.
#   nothing                                   offset(%rbx,%rbp), with a scale of 1
#   lea (%rbx,%rbp), %rax                     offset(,%rax,8)
#   mov $offset, %rax ; lea (%rax,%rbx,8), %rax          (%rax,%rbp,8), at any distance
# In: RAX = the offset, R10 = the type. Returns them for lay_mem, with the byte that
# names the registers in bits 8-15 of R10. The cell behind it is in reach as well, by 8
# more in RAX.  Clobbers RCX, R11.
lay_reach:
    push %rdx
    mov %r10d, %r11d
    and $WAIT_SCALE, %r11d
    shl $6 - WAIT_SCALE_AT, %r11d   # where that byte has the scale
    movslq %eax, %rdx
    cmp %rax, %rdx
    jne 2f
    lea CELL(%rax), %rdx
    push %rcx
    movslq %edx, %rcx
    cmp %rcx, %rdx
    pop %rcx
    jne 2f
    test %r11d, %r11d
    jnz 1f
    mov $0x2B, %r11d                # (%rbx,%rbp)
    jmp 3f
1:  movl $0x2B048D48, (%r13)        # lea (%rbx,%rbp), %rax
    shl $3, %ecx
    orb %cl, 2(%r13)                # or %rcx
    add $4, %r13
    lea 0x05(%r11,%rcx), %r11d      # (,%rax,scale), and always 32 bits of offset
    jmp 3f
2:  movw $0xB848, (%r13)            # mov $imm64, %rax
    orb %cl, 1(%r13)
    mov %rax, 2(%r13)
    movl $0x00048D48, 10(%r13)      # lea (%rax,%rbx,scale), %rax
    lea (,%rcx,8), %edx
    orb %dl, 12(%r13)
    lea 0x18(%r11,%rcx), %edx
    movb %dl, 13(%r13)
    add $14, %r13
    lea 0x28(%r11,%rcx), %r11d      # (%rax,%rbp,scale)
    xor %eax, %eax
3:  shl $8, %r11d
    movzbl %r10b, %r10d
    or %r11d, %r10d
    pop %rdx
    ret

# lay_imm — mov $RAX, register R9: 5, 7 or 10 bytes, and one more for the first with one of
# R8-R15.  Clobbers RCX, R8.
lay_imm:
    mov %r9d, %r8d
    shr $3, %r8d                    # REX.B
    mov %eax, %ecx                  # clears the upper half
    cmp %rax, %rcx
    jne 2f
    test %r8d, %r8d
    jz 1f
    movb $0x41, (%r13)
    inc %r13
1:  mov %r9d, %ecx
    and $7, %ecx
    or $0xB8, %ecx                  # mov $imm32, %r32
    movb %cl, (%r13)
    mov %eax, 1(%r13)
    add $5, %r13
    ret
2:  or $0x48, %r8d
    movb %r8b, (%r13)
    mov %r9d, %r8d
    and $7, %r8d
    movslq %eax, %rcx
    cmp %rax, %rcx
    jne 3f
    or $0xC0, %r8d
    movb $0xC7, 1(%r13)             # movq $imm32, %r64   [sign-extended]
    movb %r8b, 2(%r13)
    mov %eax, 3(%r13)
    add $7, %r13
    ret
3:  or $0xB8, %r8d
    movb %r8b, 1(%r13)              # mov $imm64, %r64
    mov %rax, 2(%r13)
    add $10, %r13
    ret

# lay_op_imm — <op> $RDI, item. EDX = the operation, as in 81 /digit, times 8. The item is
# one for lay_val, and RDI has to fit in 32 bits.  Clobbers RAX, RCX, R8, R11.
lay_op_imm:
    push %rdx
    push %r9
    mov %edx, %r9d
    shr $3, %r9d
    movsbq %dil, %rcx
    cmp %rdi, %rcx
    mov $0x81 + OP_W, %edx
    jne 1f
    mov $0x83 + OP_W, %edx
1:  call lay_val
    cmpb $0x83, %dl
    pop %r9
    pop %rdx
    jne 2f
    movb %dil, (%r13)
    inc %r13
    ret
2:  mov %edi, (%r13)
    add $4, %r13
    ret

# lay_to — the item RAX, R10, whatever it is, to register R9. RAX may be written on the way
# if it is an index. Nothing if it is there. Keeps the flags if lay_flags is set.
# Clobbers RAX, RCX, R8, R10, R11.
lay_to:
    push %rdx
    testb $WAIT_REG + WAIT_CELL, %r10b
    jnz 1f
    testb $WAIT_INDEX, %r10b
    jnz .Llt_sum
    call lay_imm
    pop %rdx
    ret
1:  mov %r10d, %r11d
    shr $WAIT_REG_AT, %r11d
    testb $WAIT_CELL, %r10b
    jz 2f
    test %r11d, %r11d
    jz 4f
    jmp 3f
2:  test %rax, %rax
    jnz 5f
3:  cmp %r11d, %r9d
    je 9f
4:  mov $0x8B + OP_W, %edx          # mov reg or cell, reg
    call lay_val
9:  pop %rdx
    ret
5:  cmp %r11d, %r9d                 # there is something to add
    jne 6f
    cmpq $0, lay_flags(%rip)
    jne 6f
    push %rdi
    xor %edx, %edx                  # add $n, reg
    mov %rax, %rdi
    test %rax, %rax
    jns 7f
    cmp $-128, %rax                 # one byte only as it is
    je 7f
    cmp $-0x80000000, %rax          # and this has no opposite in 32 bits
    je 7f
    neg %rdi
    mov $0x28, %edx                 # sub $n, reg
7:  call lay_op_imm
    pop %rdi
    pop %rdx
    ret
6:  mov $0x8D + OP_W, %edx          # lea n(reg), reg
    call lay_rb
    pop %rdx
    ret

# An index:
#   lea offset(%rbx,%rbp), reg
#   lea (%rbx,%rbp), reg ; shl $3, reg                no offset. For 2 it is an ADD
#   lea (%rbx,%rbp), %rax ; lea offset(,%rax,8), reg
#   mov $offset, %rax ; lea (%rax,%rbx,8), %rax ; lea (%rax,%rbp,8), reg     a wide one
.Llt_sum:
    mov $0x8D + OP_W, %edx
    test %rax, %rax
    jnz 3f
    cmpq $0, lay_flags(%rip)
    jne 3f
    testb $WAIT_SCALE, %r10b
    jz 3f
    push %r10
    mov $WAIT_INDEX, %r10d
    call lay_mem
    pop %r10
    and $WAIT_SCALE, %r10d
    shr $WAIT_SCALE_AT, %r10d
    mov %r9d, %r11d
    call lay_shl
    pop %rdx
    ret
3:  xor %ecx, %ecx
    cmp $1, %r9d
    sete %cl                        # on the way in RCX, if that is where it goes
    call lay_reach
    call lay_mem
    pop %rdx
    ret

# lay_shl — register R9 times 2 to the R10: an ADD for one, or a SHL.
# Clobbers RCX, RDX, R8, R11.
lay_shl:
    mov %r9d, %r11d
    mov $0x01 + OP_W, %edx
    cmp $1, %r10d
    je lay_rr
    mov $0xE0, %edx                 # shl
# lay_shift — register R9, by R10 places. EDX = the last byte of the opcode.
lay_shift:
    mov %r9d, %ecx
    shr $3, %ecx
    or $0x48, %ecx
    movb %cl, (%r13)
    movb $0xC1, 1(%r13)
    mov %r9d, %ecx
    and $7, %ecx
    or %edx, %ecx
    movb %cl, 2(%r13)
    add $3, %r13
    cmp $1, %r10d
    je 1f
    movb %r10b, (%r13)
    inc %r13
    ret
1:  movb $0xD1, -2(%r13)            # by one place, and that is not in it
    ret

# lay_late — the load that waits, if there is one.  Changes no register but the flags.
lay_late:
    cmpq $0, wait_late(%rip)
    jne 1f
    ret
1:  push %rax
    push %rcx
    push %rdx
    push %r8
    push %r9
    push %r10
    push %r11
    mov wait_late(%rip), %rdx
    movq $0, wait_late(%rip)
    mov wait_late_reg(%rip), %r9
    mov wait_late_item(%rip), %rax
    mov wait_late_item+8(%rip), %r10
    call lay_mem
    pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rdx
    pop %rcx
    pop %rax
    ret

# lay_probe — read the cell that is there only if there are ECX items, for the fault. With
# the items that wait, and those that came off, that is not cell ECX.
#   mov n(%r15), register R9
# Clobbers RAX, RCX, RDX, R8, R11.
lay_probe:
    xor %r9d, %r9d
lay_probe_to:
    mov %ecx, %eax
    add wait_taken(%rip), %rax
    sub wait_count(%rip), %rax
    jle 1f                          # it is not known, and they are there
    mov $0x8B + OP_W, %edx
    jmp lay_cell
1:  ret

# The emitters for the code of a value, a local with optimizations off, and J, which push
# and pop as the primitives do.
# lay_save_top — sub $8,%r15 ; mov %r14,(%r15)                         7 bytes
# Changes no register but R13. The caller has seen that there is room.
lay_save_top:
    movl $0x08EF8349, (%r13)
    movl $0x0037894D, 4(%r13)
    DEPTH 0, 1
    add $7, %r13
    DEPTH_MARK
    ret

# lay_drop — mov (%r15), %r14 ; add $8, %r15                            7 bytes
lay_drop:
    movl $0x49378B4D, (%r13)
    movl $0x0008C783, 4(%r13)
    DEPTH 1, -1
    add $7, %r13
    DEPTH_MARK
    ret

# ---------- Registers for items ----------
# items_all — R11 = where the first of all items is, those that >R holds and those in the queue,
# and RCX = how many they are.
items_all:
    mov wait_held(%rip), %rcx
    shl $4, %rcx
    lea wait_items(%rip), %r11
    sub %rcx, %r11
    shr $4, %rcx
    add wait_count(%rip), %rcx
    ret

# reg_shared — `jnz` if an item other than the one at RSI is in register R9.
# Clobbers RCX, R8, R11.
reg_shared:
    call items_all
1:  dec %rcx
    js 3f
    cmp %rsi, %r11
    je 2f
    mov 8(%r11), %r8
    testb $WAIT_REG + WAIT_CELL, %r8b
    jz 2f
    shr $WAIT_REG_AT, %r8d
    cmp %r9d, %r8d
    je 4f
2:  add $16, %r11
    jmp 1b
3:  xor %ecx, %ecx
    ret
4:  test %rsp, %rsp
    ret

# reg_own — `jz` if the item at RSI is in a register that may be written when the item is
# used up, and that is R9.  Clobbers RCX, R8, R11.
reg_own:
    mov 8(%rsi), %r9
    testb $WAIT_REG + WAIT_CELL, %r9b
    jz 4b
    shr $WAIT_REG_AT, %r9d
    jz 4b                           # RAX, or none
    jmp reg_shared

# regs_used — R8 = the registers that items are in, a bit each. R14 is one until the top
# has been taken.  Clobbers RCX, R9, R11.
regs_used:
    xor %r8d, %r8d
    cmpq $0, wait_taken(%rip)
    jne 1f
    mov $1 << 14, %r8d
1:  call items_all
2:  dec %rcx
    js 3f
    mov 8(%r11), %r9
    add $16, %r11
    testb $WAIT_REG + WAIT_CELL, %r9b
    jz 2b
    shr $WAIT_REG_AT, %r9d
    bts %r9d, %r8d
    jmp 2b
3:  ret

# reg_new — R9 = a register that no item is in: R14 if it can be, since what is worked out
# last is mostly the top.  Clobbers RCX, R8, R11.
reg_new:
    call regs_used
    mov $14, %r9d
    bt $14, %r8d
    jnc 1f
    not %r8d
    and $ITEM_REGS, %r8d
    bsf %r8d, %r9d                  # there is one: wait_ready saw to that
1:  ret

# wait_ready — room in the queue for what a word adds, and registers for what it works out:
# one for an operand that is in a cell, and one for the result. If not, everything is written
# out.  wait_ready_3 — one more, for the two results of 2@.  Clobber RCX, R8, R9, R11.
wait_ready_3:
    call wait_ready
    call regs_free
    lea -1(%r8), %ecx               # without the lowest, twice
    and %ecx, %r8d
    jmp 2f
wait_ready:
    mov wait_count(%rip), %rcx
    cmp $MAX_WAITING, %rcx
    jae wait_flush
    add wait_held(%rip), %rcx
    cmp $5, %rcx                    # fewer leave two
    jb 1f
    call regs_free
2:  lea -1(%r8), %ecx
    and %ecx, %r8d
    jz wait_flush
1:  ret

# regs_free — R8 = the registers for items that no item is in, but for R14, a bit each.
# Clobbers RCX, R9, R11.
regs_free:
    call regs_used
    not %r8d
    and $ITEM_REGS, %r8d
    ret

# own — the item at RSI goes to a register that nothing else is in, R9, with all that is to
# be added to it. That may be the one it is in.  Clobbers RAX, RCX, R8, R10, R11.
own:
    call reg_own
    je 1f
    call reg_new
1:  mov (%rsi), %rax
    mov 8(%rsi), %r10
    call lay_to
# item_in — the item at RSI is what is in register R9.  Clobbers RCX.
item_in:
    movq $0, (%rsi)
    mov %r9d, %ecx
    shl $WAIT_REG_AT, %ecx
    or $WAIT_REG, %ecx
    mov %rcx, 8(%rsi)
    ret

# item_reg — the item at RSI is one in a register or a cell. Have it in a register, which
# others may be in as well: every item that is this cell is in it from now on.
# Clobbers RAX, RCX, R8, R9, R10, R11.
item_reg:
    mov 8(%rsi), %r9
    testb $WAIT_REG, %r9b
    jnz 1f
    shr $WAIT_REG_AT, %r9d
    jnz item_in
    call reg_new
    mov (%rsi), %rax
    mov $WAIT_CELL, %r10d
    push %rax
    call lay_to
    pop %rax
    call items_all
    mov %r9d, %r8d
    shl $WAIT_REG_AT, %r8d
    or $WAIT_CELL, %r8d
2:  dec %rcx
    js item_in
    cmpq $WAIT_CELL, 8(%r11)
    jne 3f
    cmp %rax, (%r11)
    jne 3f
    mov %r8, 8(%r11)
3:  add $16, %r11
    jmp 2b
1:  ret

# add_in_place — the item at RSI is in a register and has something to be added. If all that
# are in it have the same to add, it is added there, and `jz`. RCX = how many they are.
# Clobbers RAX, RCX, R8, R10, R11.
add_in_place:
    push %r9
    push %rdx
    mov (%rsi), %rax
    mov 8(%rsi), %r10
    xor %r9d, %r9d
    call items_all
1:  dec %rcx
    js 3f
    mov 8(%r11), %r8
    testb $WAIT_REG + WAIT_CELL, %r8b
    jz 2f
    xor %r10d, %r8d
    cmp $1 << WAIT_REG_AT, %r8d
    jae 2f                          # in another
    test %r8d, %r8d                 # it is the cell itself, with nothing to add
    jnz 6f
    cmp %rax, (%r11)
    jne 6f
    inc %r9d
2:  add $16, %r11
    jmp 1b
3:  push %r9
    mov %r10d, %r9d
    shr $WAIT_REG_AT, %r9d
    push %r10
    call lay_to
    pop %r10
    call items_all
4:  dec %rcx
    js 5f
    cmp %r10, 8(%r11)
    jne 7f
    movq $0, (%r11)
7:  add $16, %r11
    jmp 4b
5:  pop %rcx
    xor %eax, %eax
6:  pop %rdx
    pop %r9
    ret

# item_val — make the item at RSI one for lay_val, by way of register R9 if it is not.
# item_val_reg — and one that is in a register.  Clobber RAX, RCX, R8, R10, R11.
item_val_reg:
    cmpq $WAIT_CELL, 8(%rsi)
    je 2f
item_val:
    mov 8(%rsi), %r10
    testb $WAIT_CELL, %r10b
    jnz 1f
    testb $WAIT_REG, %r10b
    jz 2f
    cmpq $0, (%rsi)
    je 1f
    call add_in_place
    jz 1f
2:  mov (%rsi), %rax
    mov 8(%rsi), %r10
    call lay_to
    jmp item_in
1:  ret

# ---------- copy_word (internal) ----------
# Compile a reference to a primitive as a copy of the primitive: RAX = xt, R10 =
# from its header, how many bytes of it there are before its ret, or 0 if it may
# not be copied; and in bits 16-31 what it needs and leaves (DEFWORD). Its probe is
# left out if the items are known to be there (depth_step). The instructions come from the
# routine itself, so the two cannot differ.
# The words on the return stack find a return address in their way when they are
# called and none in a definition. Theirs is a form of its own, beside the routine,
# and bits 8-15 of R10 say how far into the routine it starts.
# If it is not copied it is a call, and copy_word goes by RSI as compile_plain_ref
# does.
# Clobbers RAX, RCX, RDX, R10.
copy_word:
    call rs_count
    movzbl %r10b, %ecx
    dec %ecx                        # 0 is over the limit too
    cmp $COPY_MAX, %ecx
    jae .Lcpr_call
    CHECK_CODE COPY_MAX
    push %rsi
    push %rdi
    mov %r10d, %ecx
    shr $16, %ecx
    mov %ecx, %edx
    and $15, %ecx                   # need
    shr $4, %edx
    and $15, %edx
    sub $8, %rdx                    # net
    call depth_step                 # the MOVs up to the JB keep its answer
    mov %r10d, %edx
    movzbl %dh, %edx
    lea (%rax,%rdx), %rsi
    movzbl %r10b, %ecx
    jb 1f
    shr $24, %r10d
    mov %r10d, %edx
    and $15, %edx                   # a probe at the start
    add %rdx, %rsi
    sub %edx, %ecx
    shr $4, %r10d                   # or at the end
    sub %r10d, %ecx
1:  mov %r13, %rdi
    cld
    rep movsb
    mov %rdi, %r13
    DEPTH_MARK
    pop %rdi
    pop %rsi
    ret

# ---------- depth_step (internal) ----------
# How many items the code laid down so far is known to have on the stack. It could
# not have come this far with fewer, so the next instructions need no probe for
# them: `1+ 1+` probes once. depth_known is that number, and it holds only where the
# code pointer is depth_at. Code from an emitter that knows nothing of this moves the
# code pointer on, and that alone ends it: a call, a jump, a return. What ends it
# with no code laid down has to say so, by clearing depth_at: a place a branch lands
# (TAIL_FLOW), and anywhere a program's own code has run.
#
# An emitter calls this in front of what it lays down (DEPTH), and DEPTH_MARK after.
# In: RCX = how many items that needs, RDX = how many more it leaves. It has to
#     fault with fewer, by a probe or by a load it cannot do without.
# Returns the flags of comparing what was known with RCX: `jb` is taken if the
# probe is needed.  Changes no register.
depth_step:
    push %rax
    push %rcx
    xor %eax, %eax
    cmp %r13, depth_at(%rip)
    cmove depth_known(%rip), %rax
    movq $0, depth_at(%rip)         # until DEPTH_MARK
    cmp %rax, %rcx
    cmovb %rax, %rcx                # it has them, or it has faulted
    add %rdx, %rcx
    mov %rcx, depth_known(%rip)
    pop %rcx
    cmp %rcx, %rax
    pop %rax
    ret

# ---------- known_word (internal) ----------
# A reference to a primitive. One that is a pure function of its inputs, all of
# them known, runs now, and its results wait in their place. One with a K_ code takes its
# operands from the items that wait, and what it leaves waits (model_word). Anything else has
# everything written out first, and then is a copy of the primitive if it is marked COPY,
# or a call.
# In: RAX = xt, RDX = header, RSI as for compile_plain_ref.
known_word:
    call carry_note
    call lay_known_word
    mov %r13, carry_at(%rip)
    ret
lay_known_word:
    call wait_flag
    push %rax
    push %rsi
    mov %rdx, %rax
    call meta_from_entry            # clobbers RCX
    movzwl 4(%rax), %ecx            # CL = K_ code, CH = inputs
    movzwl 2(%rax), %r10d
    movzwl 6(%rax), %edi
    shl $16, %r10d
    or %edi, %r10d                  # what copy_word takes
    cmp $K_TO_R, %cl
    jae .Lkw_return
    cmp $K_DUP, %cl
    jae .Lkw_model                  # the stack words need nothing worked out
    testb $F2_PURE, 9(%rdx)
    jz 1f
    movzbl %ch, %edi
    cmp wait_count(%rip), %rdi
    ja 1f                           # not all of them are known
    cmpq $MAX_WAITING, wait_count(%rip)
    jae 1f                          # ?DUP and the like have to have room
    mov wait_count(%rip), %rsi
    shl $4, %rsi
    lea wait_items(%rip), %rax
    add %rax, %rsi
    mov %rdi, %rax
2:  sub $16, %rsi
    cmpq $WAIT_REG, 8(%rsi)         # it waits, and is not known
    jae 1f
    dec %rax
    jnz 2b
    pop %rsi
    pop %rax
    jmp known_fold
1:  test %cl, %cl
    jz .Lkw_none
    cmp $K_PICK, %cl                # this has a form only for a number on top
    jne .Lkw_model
    call known_top
    jae .Lkw_none
    cmp $4094, %rax                 # as far as ARM64's LDR reaches
    ja .Lkw_none
    pop %rsi
    pop %rcx
    jmp known_pick
.Lkw_none:
    pop %rsi
    pop %rax
    call wait_flush                 # no comparison: wait_flag saw to that
    movq $0, carry_on(%rip)         # that may have had nothing to write out
    jmp copy_word
# >R, R> and R@. What >R took waits beside the queue, up to MAX_HELD of them. If none does,
# R> and R@ are for the return stack itself, and copied.
.Lkw_return:
    push %rcx
    call wait_room
    call wait_ready                 # if that writes them out, there is none
    pop %rcx
    mov wait_held(%rip), %rax
    sub carry_locals(%rip), %rax
    cmp $K_TO_R, %cl
    je 3f
    test %rax, %rax
    jz .Lkw_none
    jmp .Lkw_model
3:  cmp $MAX_HELD, %rax
    jb .Lkw_model
    call wait_flush
.Lkw_model:
    pop %rsi
    pop %rax
    # fall through

# model_word — CL = the K_ code of a word that takes its operands from the items that wait,
# R10 = what its header says it needs and leaves. The routine in known_table does it. It
# finds the operands with `operands` and leaves the results there, with wait_count to match.
# In front of it goes the load that waited, and a probe if the items are not known to be
# there. Those that only move items (from K_DUP on) let the load wait on.
model_word:
    push %rbx
    push %rbp
    movzbl %cl, %edi
    call wait_room
    call wait_ready
    cmp $K_TWO_FETCH, %edi
    jne 1f
    call wait_ready_3
1:
    mov %r10d, %ecx
    shr $16, %ecx
    mov %ecx, %edx
    and $15, %ecx                   # need
    shr $4, %edx
    and $15, %edx
    sub $8, %rdx                    # net
    call carry_access
    call depth_step
    jae 1f
    cmp $K_EQ, %edi                 # a comparison has its probe when it is laid down
    jb 2f
    cmp $K_ZGT, %edi
    ja 2f
    mov %rcx, wait_need(%rip)
    jmp 3f
2:  call lay_late
    cmpq $CARRY_LAY, carry_on(%rip) # the new top is in the queue already
    je 5f
    cmp $K_DROP, %edi               # so have these: it can be the load of the new top
    je 3f
    cmp $K_TO_R, %edi
    je 3f
    cmp $K_TWO_DROP, %edi
    je 3f
5:  call lay_probe
1:  xor %ecx, %ecx                  # RCX = what DROP and >R have to probe for
3:  cmp $K_DUP, %edi
    jae 4f
    call lay_late
4:  shl $4, %edi
    lea known_table-16(%rip), %rax
    mov 8(%rax,%rdi), %rbp          # what sets this word apart from its kind
    call *(%rax,%rdi)
    DEPTH_MARK
    pop %rbp
    pop %rbx
    ret

# known_top — `jb` if the newest item is a number or an address, and RAX is that.
known_top:
    mov wait_count(%rip), %rsi
    test %rsi, %rsi
    jz 1f
    shl $4, %rsi
    lea wait_items-16(%rip), %rax
    add %rax, %rsi
    mov (%rsi), %rax
    cmpq $WAIT_REG, 8(%rsi)
1:  ret                             # TEST leaves no carry

# known_fold — run the primitive at RAX on the RDI newest items. The answer is
# the primitive's own, so it cannot differ from what the call would leave.
# An answer that still points into the dictionary, worked out from an address,
# is an address.
known_fold:
    push %rbx
    push %rbp
    push %rdi
    mov %r15, %rbx
    mov wait_count(%rip), %rcx
    sub %rdi, %rcx
    mov %rcx, wait_count(%rip)
    push %rcx
    shl $4, %rcx
    lea wait_items(%rip), %rsi
    add %rcx, %rsi                  # the deepest of them
    xor %ebp, %ebp
1:  DPUSH (%rsi)
    or 8(%rsi), %rbp                # RBP = was any of them an address?
    add $16, %rsi
    dec %rdi
    jnz 1b
    call *%rax
    cmp %rbx, %r15
    je 4f                           # no results
    lea -CELL(%rbx), %rdi           # what was the top item: the results are below
2:  cmp %r15, %rdi                  # from the deepest result to the top
    jbe 6f
    sub $CELL, %rdi
    mov (%rdi), %rax
    call 7f
    jmp 2b
6:  mov %r14, %rax
    call 7f
    mov %rbx, %r15
    mov -CELL(%r15), %r14           # where the first push saved it
4:  pop %rdx
    pop %rcx
    neg %rdx
    add wait_count(%rip), %rdx
    sub %rcx, %rdx                  # so many more than it took
    call depth_step
    DEPTH_MARK
    pop %rbp
    pop %rbx
    ret
# Result RAX waits in its turn.
7:  mov %rbp, %rcx
    cmp data_base(%rip), %rax
    jb 3f
    cmp data_limit(%rip), %rax
    jb wait_append
3:  xor %ecx, %ecx                  # WAIT_NUMBER
    jmp wait_append

# What to do for each K_ code: the routine, and what sets the word apart, which it finds
# in RBP. In the second column a load and a store have their opcode, and a store in bits
# 32-63 the one for a value that is an immediate.
.section .data.rel.ro,"aw"
.balign 8
known_table:
    .quad known_add, 0x00           # K_ADD: the operation, as in 81 /digit, times 8
    .quad known_sub, 0x28           # K_SUB
    .quad known_mul, 0
    .quad known_alu, 0x20           # K_AND
    .quad known_alu, 0x08           # K_OR
    .quad known_alu, 0x30           # K_XOR
    .quad known_shift, 0xE0         # K_LSHIFT: the last byte of the opcode
    .quad known_shift, 0xE8         # K_RSHIFT
    # compare_cc reads the second byte of SETcc from here
    .quad known_compare, 0x94       # K_EQ
    .quad known_compare, 0x95       # K_NE
    .quad known_compare, 0x9C       # K_LT
    .quad known_compare, 0x9F       # K_GT
    .quad known_compare, 0x9E       # K_LE
    .quad known_compare, 0x9D       # K_GE
    .quad known_compare, 0x92       # K_ULT
    .quad known_compare, 0x96       # K_ULE
    .quad known_compare, 0x93       # K_UGE
    .quad known_compare, 0x97       # K_UGT
    .quad known_compare, 0x94       # K_ZEQ
    .quad known_compare, 0x95       # K_ZNE
    .quad known_compare, 0x9C       # K_ZLT
    .quad known_compare, 0x9F       # K_ZGT
    .quad known_fetch, 0x8B + OP_W              # K_FETCH:  mov    mem, %r64
    .quad known_fetch, 0xB6 + OP_0F             # K_CFETCH: movzbl mem, %r32
    .quad known_fetch, 0xB7 + OP_0F             # K_WFETCH: movzwl mem, %r32
    .quad known_fetch, 0x8B                     # K_LFETCH: mov    mem, %r32
    .quad known_store, 0x89 + OP_W + ((0xC7 + OP_W + (4 << OP_IMM_AT)) << 32)   # K_STORE
    .quad known_store, 0x88 + OP_BYTE + ((0xC6 + (1 << OP_IMM_AT)) << 32)       # K_CSTORE
    .quad known_store, 0x89 + OP_16 + ((0xC7 + OP_16 + (2 << OP_IMM_AT)) << 32) # K_WSTORE
    .quad known_store, 0x89 + ((0xC7 + (4 << OP_IMM_AT)) << 32)                 # K_LSTORE
    .quad known_plus_store, 0
    .quad 0, 0                      # K_PICK: known_pick, by itself
    .quad known_two_fetch, 0
    .quad known_two_store, 0
    .quad known_step, 1             # K_ONE_PLUS
    .quad known_step, -1            # K_ONE_MINUS
    .quad known_step, CELL          # K_CELL_PLUS
    .quad known_scale, 3            # K_CELLS
    .quad known_scale, 1            # K_TWO_STAR
    .quad known_unary, 3            # K_NEGATE: the digit in F7 /digit
    .quad known_unary, 2            # K_INVERT
    .quad known_abs, 0
    .quad known_min_max, -0x4F      # K_MIN: less than 0, the second byte of CMOVcc
    .quad known_min_max, -0x4C      # K_MAX
    .quad known_two_div, 0
    .quad known_dup, 0              # K_DUP
    .quad known_drop, 1             # K_DROP
    .quad known_swap, 0             # K_SWAP
    .quad known_over, 0             # K_OVER
    .quad known_rot, 0              # K_ROT
    .quad known_minus_rot, 0        # K_MINUS_ROT
    .quad known_nip, 0              # K_NIP
    .quad known_tuck, 0             # K_TUCK
    .quad known_two_dup, 0          # K_TWO_DUP
    .quad known_drop, 2             # K_TWO_DROP
    .quad known_to_r, 0
    .quad known_r_from, 0
    .quad known_r_fetch, 0
.text

# ---------- The stack words ----------
# They move items in the queue.
known_dup:
    xor %ecx, %ecx
# item_copy — one more item, the same as the one with ECX others above it. If that is still
# on the stack it is pulled, or if there are many already, the new item says which cell it is.
item_copy:
    mov wait_count(%rip), %rax
    cmp %rcx, %rax
    ja 2f
    lea 2(%rcx), %rdx               # pulled, both have the register that it is loaded in
    add wait_held(%rip), %rdx
    cmp $4, %rdx
    jbe 3f
    mov wait_taken(%rip), %rdx
    add %rcx, %rdx
    sub %rax, %rdx
    jnz 1f
3:  push %rcx                       # what was the top is in no cell
    inc %ecx
    call wait_pull
    pop %rcx
    jmp item_copy
1:  mov %rdx, %rax
    mov $WAIT_CELL, %ecx
    jmp wait_append
2:  sub %rcx, %rax
    shl $4, %rax
    lea wait_items-16(%rip), %rdx
    add %rax, %rdx
    mov (%rdx), %rax
    mov 8(%rdx), %rcx
    jmp wait_append

known_two_dup:
    call known_over
known_over:
    mov $1, %ecx
    jmp item_copy

known_tuck:
    call known_swap
    jmp known_over

known_swap:
    mov $2, %ecx
    call operands
    movups (%rbx), %xmm0
    movups 16(%rbx), %xmm1
    movups %xmm1, (%rbx)
    movups %xmm0, 16(%rbx)
    ret

known_rot:
    mov $3, %ecx
    call operands
    movups (%rbx), %xmm0
    movups 16(%rbx), %xmm1
    movups 32(%rbx), %xmm2
    movups %xmm1, (%rbx)
    movups %xmm2, 16(%rbx)
    movups %xmm0, 32(%rbx)
    ret

known_minus_rot:
    mov $3, %ecx
    call operands
    movups (%rbx), %xmm0
    movups 16(%rbx), %xmm1
    movups 32(%rbx), %xmm2
    movups %xmm2, (%rbx)
    movups %xmm0, 16(%rbx)
    movups %xmm1, 32(%rbx)
    ret

known_nip:
    mov $1, %ecx
    call operands
    cmpq $1, wait_count(%rip)
    ja 1f
    incq wait_taken(%rip)           # it is still on the stack
    ret
1:  movups (%rbx), %xmm0
    movups %xmm0, -16(%rbx)
    decq wait_count(%rip)
    ret

# DROP and 2DROP. RBP = how many come off. RCX is 0, or how many items have to be probed
# for.
known_drop:
    mov %ecx, %eax
    add wait_taken(%rip), %rax
    sub wait_count(%rip), %rax      # the cell for that, as in lay_probe
    test %ecx, %ecx
    mov $0, %edx
    cmovz %rdx, %rax
1:  cmpq $0, wait_count(%rip)
    je 2f
    decq wait_count(%rip)
    jmp 3f
2:  incq wait_taken(%rip)
3:  dec %ebp
    jnz 1b
    # fall through

# probe_top — RAX = the cell that DROP or >R has to probe, as in lay_probe, or 0 or less for
# none. Nothing else waits if there is one, so the new top comes from the stack and the probe
# is the load of that: it is an item that is in its cell and in a register that is free, R14
# unless >R has taken what was in that. It waits as any load does.
probe_top:
    test %rax, %rax
    jle 1f
    call carry_read                 # what comes next may want it
    push %rax                       # it can go to R14 yet, if >R has that
    call reg_new
    pop %rax
    lea -CELL(,%rax,CELL), %rcx
    mov %rcx, wait_late_item(%rip)
    movq $WAIT_REG + (15 << WAIT_REG_AT), wait_late_item+8(%rip)
    mov %r9, wait_late_reg(%rip)
    movq $0x8B + OP_W, wait_late(%rip)
    incq wait_taken(%rip)
    mov %r9d, %ecx
    shl $WAIT_REG_AT, %ecx
    or $WAIT_CELL, %ecx
    jmp wait_append
1:  ret

# ---------- The return stack words ----------
# >R moves the newest item to the ones that are held, and R> takes the last of them back.
known_to_r:
    mov %ecx, %ebp
    mov $1, %ecx
    call operands
    mov %ebp, %eax
    test %eax, %eax
    jz 1f
    add wait_taken(%rip), %rax
    sub wait_count(%rip), %rax      # the cell for that, as in lay_probe
1:  movups (%rbx), %xmm0
    decq wait_count(%rip)
    incq wait_held(%rip)
    push %rax
    call held_newest
    movups %xmm0, (%rdx)
    pop %rax
    jmp probe_top

known_r_from:
    call known_r_fetch
    decq wait_held(%rip)
    ret

known_r_fetch:
    call held_newest
    mov (%rdx), %rax
    mov 8(%rdx), %rcx
    jmp wait_append

# held_newest — RDX = where the last item that >R took is.
held_newest:
    mov wait_held(%rip), %rdx
    shl $4, %rdx
    neg %rdx
    lea wait_items(%rip), %rax
    add %rax, %rdx
    ret

# ---------- Arithmetic ----------
# 1+ 1- cell+ : a number to add, RBP.
known_step:
    mov $1, %ecx
    call operands
    mov %rbp, 16(%rbx)
    movq $WAIT_NUMBER, 24(%rbx)
    incq wait_count(%rip)
    xor %ebp, %ebp
    jmp add_known

# `+` with a number or an address for one of the two: that goes into what is to be added to
# the other, and nothing is laid down. An index has room for any number. The sum is an
# address if one of them was. What is in a register has room for 32 bits.
known_add:
    mov $2, %ecx
    call operands
    cmpq $WAIT_REG, 24(%rbx)
    jb add_known
    cmpq $WAIT_REG, 8(%rbx)
    jae alu_items
    call items_swap
add_known:
    mov 16(%rbx), %rax
    mov 8(%rbx), %rcx
    testb $WAIT_INDEX, %cl
    jz 1f
    mov 24(%rbx), %rcx
    or %rcx, 8(%rbx)
    add %rax, (%rbx)
    decq wait_count(%rip)
    ret
1:  testb $WAIT_REG, %cl
    jz 2f
    add (%rbx), %rax
    jo alu_items
2:  call fits_offset
    jne alu_items
    testb $WAIT_CELL, %cl
    jz 3f
    push %rax
    mov %rbx, %rsi
    call item_reg
    pop %rax
3:  mov %rax, (%rbx)
    decq wait_count(%rip)
    ret

# fits_offset — `je` if RAX, and the cell behind it, is in reach of an instruction with 32
# bits for the offset.  Clobbers RDX, R8.
fits_offset:
    movslq %eax, %rdx
    cmp %rax, %rdx
    jne 1f
    lea 2*CELL(%rax), %rdx
    movslq %edx, %r8
    cmp %rdx, %r8
1:  ret

# `-` with a number on top is `+` with the opposite one, also if that is the number itself, as
# for the lowest there is: 64 bits of the answer are kept. An address can be taken off what is
# in a register, but not off an index.
known_sub:
    mov $2, %ecx
    call operands
    mov 24(%rbx), %rcx
    cmp $WAIT_REG, %rcx
    jae alu_items
    mov 16(%rbx), %rax
    neg %rax
    testb $WAIT_INDEX, 8(%rbx)
    jnz 1f
    call fits_offset                # only if it will go in: ALU_ITEMS has the SUB
    jne alu_items
    jmp 2f
1:  cmp $WAIT_NUMBER, %rcx
    jne alu_items
2:  mov %rax, 16(%rbx)
    movq $WAIT_NUMBER, 24(%rbx)
    xor %ebp, %ebp
    jmp add_known

# items_swap — the two items at RBX change places.
items_swap:
    movups (%rbx), %xmm0
    movups 16(%rbx), %xmm1
    movups %xmm1, (%rbx)
    movups %xmm0, 16(%rbx)
    ret

known_mul:
    mov $-1, %rbp
known_min_max:
known_alu:
    mov $2, %ecx
    call operands
# alu_items — an operation on the two items at RBX, the second on top, which leaves one. RBP
# = the operation, as in 81 /digit, times 8, or -1 for `*`, or as known_table has it for MIN
# and MAX. The first goes to a register of
# its own, if it is not in one that is free after this, and the second is the operand:
#   <op> second, reg          or  <op> $n, reg          or  mov $n, %rax ; <op> %rax, reg
# All but `-` can have the two the other way round, for a number to be the operand, or
# for one in a register to stay there.
alu_items:
    cmpq $WAIT_REG, 8(%rbx)
    jae 1f
    cmp $0x28, %ebp
    je .Lai_general
    call items_swap
1:  cmpq $WAIT_REG, 24(%rbx)
    jae 3f
    mov 16(%rbx), %rdi              # a number on top
    mov %rbx, %rsi
    movslq %edi, %rax
    cmp %rdi, %rax
    jne .Lai_general
    cmp $-1, %ebp
    jl .Lai_general
    decq wait_count(%rip)
    test %ebp, %ebp
    js 2f
    call own
    mov 8(%rbx), %r10
    mov %ebp, %edx
    jmp lay_op_imm
2:  call mul_known
    jmp item_in
3:  mov (%rbx), %rax                # the same item twice?
    cmp 16(%rbx), %rax
    jne .Lai_general
    mov 8(%rbx), %rax
    cmp 24(%rbx), %rax
    jne .Lai_general
    decq wait_count(%rip)
    mov %rbx, %rsi
    call own
    mov 8(%rbx), %r10
    jmp .Lai_op
.Lai_general:
    mov %rbx, %rsi
    call reg_own
    jne 4f
    cmp $0x28, %ebp                 # the first can stay where it is. If the second is in
    je 6f                           #   R14, that is the better place
    mov %r9d, %r10d
    lea 16(%rbx), %rsi
    call reg_own
    jne 6f
    cmpq $0, carry_locals(%rip)
    jne 1f
    cmp $14, %r9d
    jne 6f
    jmp 5f
1:  cmp $14, %r9d                   # Or if it is in the register that a local has all through
    je 2f                           #   the loop. If the choice is between the two, the local
    call carry_local_home           #   has it if a `to` is next
    jne 6f
    mov %r10d, %r9d
    call carry_local_home           # both are: the first stays
    je 6f
    cmp $14, %r9d
    jne 5f
    cmpq $0, carry_to(%rip)
    je 6f
    jmp 5f
2:  mov %r10d, %r9d
    call carry_local_home
    jne 5f
    cmpq $0, carry_to(%rip)
    jne 6f
    jmp 5f
4:  lea 16(%rbx), %rsi
    call reg_own
    jne 6f
    cmp $0x28, %ebp
    jne 5f
    cmp $14, %r9d                   # a - b is a + -b, and that can be in R14
    jne 6f
    testb $WAIT_REG + WAIT_CELL, 8(%rbx)
    jz 6f
    call own
    mov %r9d, %r11d
    mov $3, %r9d                    # neg reg
    mov $0xF7 + OP_W, %edx
    call lay_rr
    xor %ebp, %ebp
5:  call items_swap
6:  lea 16(%rbx), %rsi              # the operand first: own may change its register
    xor %r9d, %r9d
    testb $WAIT_INDEX, 8(%rbx)
    jz 7f
    inc %r9d                        # RAX is on the way to an index
7:  call item_val
    mov %rbx, %rsi
    call own
    mov 16(%rbx), %rax
    mov 24(%rbx), %r10
    decq wait_count(%rip)
.Lai_op:                            # <op> item, reg
    lea 0x03 + OP_W(%rbp), %edx
    test %ebp, %ebp
    jns lay_val
    mov $0xAF + OP_0F + OP_W, %edx  # imul
    cmp $-1, %ebp
    je lay_val
    push %rax                       # cmp item, reg ; cmovCC item, reg
    mov $0x3B + OP_W, %edx
    call lay_val
    pop %rax
    mov $OP_0F + OP_W, %edx
    sub %ebp, %edx
    jmp lay_val

# mul_known — imul $RDI, item at RSI, R9 = a register for the result
mul_known:
    testb $WAIT_CELL, 8(%rsi)
    jnz 1f
    testb $WAIT_INDEX, 8(%rsi)
    jnz 2f
    cmpq $0, (%rsi)
    je 1f
2:  call own
1:  call reg_own
    je 3f
    call reg_new
3:  mov $0x6B + OP_W, %edx
    movsbq %dil, %rcx
    cmp %rdi, %rcx
    je 4f
    mov $0x69 + OP_W, %edx
4:  mov (%rsi), %rax
    mov 8(%rsi), %r10
    call lay_val
    mov %edi, (%r13)
    inc %r13
    cmp $0x6B, %dl
    je 5f
    add $3, %r13
5:  ret

# cells 2* : an index has its scale and offset times 2 to the RBP, as long as an instruction
# has such a scale. An address is not multiplied. Any other item is shifted.
known_scale:
    mov $1, %ecx
    call operands
    mov 8(%rbx), %rax
    testb $WAIT_INDEX, %al
    jz 1f
    testb $WAIT_ADDRESS, %al
    jnz 1f
    mov %ebp, %ecx
    mov %ebp, %edx
    shl $WAIT_SCALE_AT, %edx
    add %rdx, %rax
    cmp $WAIT_INDEX + WAIT_SCALE, %rax      # more than 8?
    ja 1f
    mov %rax, 8(%rbx)
    shlq %cl, (%rbx)
    ret
1:  mov %rbx, %rsi
    call own
    mov %ebp, %r10d
    jmp lay_shl

# lshift rshift. A number on top is taken modulo 64, as the shift by CL takes any other.
#   shl $n, reg       or  mov count, %rcx ; shl %cl, reg
known_shift:
    mov $2, %ecx
    call operands
    lea 16(%rbx), %rsi
    cmpq $WAIT_REG, 8(%rsi)
    jb 1f
    mov $1, %r9d
    mov (%rsi), %rax
    mov 8(%rsi), %r10
    call lay_to
    decq wait_count(%rip)
    mov %rbx, %rsi
    call own
    mov %r9d, %r11d
    mov %ebp, %r9d
    shr $3, %r9d
    and $7, %r9d                    # the digit in the byte that known_table has
    mov $0xD3 + OP_W, %edx
    jmp lay_rr
1:  decq wait_count(%rip)
    mov %rbx, %rsi
    call own
    mov 16(%rbx), %r10
    and $63, %r10d
    mov %ebp, %edx
    jmp lay_shift

# negate invert : the instruction on a register of its own. RBP = the digit in it.
known_unary:
    mov $1, %ecx
    call operands
    mov %rbx, %rsi
    call own
    mov %r9d, %r11d
    mov %ebp, %r9d
    mov $0xF7 + OP_W, %edx
    jmp lay_rr

known_two_div:
    mov $1, %ecx
    call operands
    mov %rbx, %rsi
    call own
    mov $1, %r10d
    mov $0xF8, %edx                 # sar
    jmp lay_shift

#   mov reg, %rax ; neg %rax ; cmovns %rax, reg
known_abs:
    mov $1, %ecx
    call operands
    mov %rbx, %rsi
    call own
    push %r9
    mov %r9d, %r11d
    xor %r9d, %r9d
    mov $0x8B + OP_W, %edx
    call lay_rr
    movl $0xD8F748, (%r13)
    add $3, %r13
    pop %r9
    xor %r11d, %r11d
    mov $0x49 + OP_0F + OP_W, %edx
    jmp lay_rr

# ---------- Comparisons ----------
# One waits, with its operands, for what comes next. K_ code: from the place in the table.
known_compare:
    mov %ecx, %ebp                  # what it has to probe for, or 0
    mov %rdi, %rax
    shr $4, %eax
    mov %rax, wait_compare(%rip)
    mov %rbp, wait_need(%rip)
    call compare_items
    jmp wait_pull

# compare_items — ECX = how many operands the comparison that waits has.
compare_items:
    mov $2, %ecx
    cmpq $K_ZEQ, wait_compare(%rip)
    jb 1f
    dec %ecx
1:  ret

# compare_cc — RDX = the second byte of the SETcc for the comparison that waits.
compare_cc:
    mov wait_compare(%rip), %rdx
    shl $4, %edx
    lea known_table-8(%rip), %rcx
    mov (%rcx,%rdx), %rdx
    ret

# lay_compare — the two items at RBX, compared: the flags say what the second byte RDX of a
# SETcc says. Returns that byte, another one if the two are compared the other way round.
#   cmp second, first         or  cmp $n, first        or  test first, first for 0
# What is in a cell can be one of the operands. RAX and RCX are for what cannot.
# Clobbers all but RBX and RBP.
lay_compare:
    push %rdx
    cmpq $WAIT_REG, 8(%rbx)         # a number is better as the second
    jae 2f
    cmpq $WAIT_REG, 24(%rbx)
    jb 2f
    call items_swap
    mov (%rsp), %rdx
    mov %edx, %eax
    and $0x0E, %eax
    cmp $0x04, %eax                 # = and <>
    je 2f
    mov $3, %ecx                    # l and g, le and ge
    cmp $0x0C, %eax
    jae 1f
    mov $5, %ecx                    # b and a, be and ae
1:  xor %rcx, (%rsp)
2:  mov $1, %r9d
    lea 16(%rbx), %rsi
    mov (%rsi), %rdi
    cmpq $WAIT_REG, 8(%rsi)
    jae 3f
    movslq %edi, %rax
    cmp %rdi, %rax
    jne 3f
    xor %r9d, %r9d                  # a number that fits
    mov %rbx, %rsi
    call item_val
    mov (%rbx), %rax
    mov 8(%rbx), %r10
    test %rdi, %rdi
    jnz 4f
    cmp $WAIT_CELL, %r10
    je 4f
    mov %r10d, %r11d
    shr $WAIT_REG_AT, %r11d
    mov %r11d, %r9d
    mov $0x85 + OP_W, %edx          # test reg, reg
    call lay_rr
    jmp 9f
4:  mov $0x38, %edx
    call lay_op_imm
    jmp 9f
3:  call item_val                   # the second first: RAX may be on the way to it
    mov %rbx, %rsi
    xor %r9d, %r9d
    call item_val
    cmpq $WAIT_CELL, 8(%rbx)
    jne 6f
    mov 24(%rbx), %r9
    cmp $WAIT_CELL, %r9
    je 5f
    shr $WAIT_REG_AT, %r9d          # only the first is in a cell
    mov (%rbx), %rax
    mov 8(%rbx), %r10
    mov $0x39 + OP_W, %edx          # cmp reg, cell
    call lay_val
    jmp 9f
5:  xor %r9d, %r9d
    call item_val_reg
6:  mov 8(%rbx), %r9
    shr $WAIT_REG_AT, %r9d
    mov 16(%rbx), %rax
    mov 24(%rbx), %r10
    mov $0x3B + OP_W, %edx          # cmp item, reg
    call lay_val
9:  pop %rdx
    ret

# lay_flag — the comparison that waits is an item, its flag, after all.
#   compare ; setCC %r8 ; movzbl %r8, %r32 ; neg %r64
#   cmp $1, item ; sbb %r64, %r64                    0=, and a NOT behind it for 0<>
#   sar $63, %r64                                    0<
# U< and U>= have the carry for their answer too.  Clobbers all but R12, R14, R15.
lay_flag:
    call wait_room
    call compare_items
    call operands
    mov wait_need(%rip), %rcx
    test %rcx, %rcx
    jz 1f
    call lay_probe
1:  cmpq $K_ZLT, wait_compare(%rip)
    jne 2f
    movq $0, wait_compare(%rip)
    mov %rbx, %rsi
    call own
    mov $63, %r10d
    mov $0xF8, %edx
    call lay_shift
    DEPTH_MARK
    ret
2:  call compare_cc
    cmpq $K_ZEQ, wait_compare(%rip)
    jb 4f
    movq $0, 16(%rbx)
    movq $WAIT_NUMBER, 24(%rbx)
    cmp $0x9F, %edx                 # 0>
    je 3f
    movq $1, 16(%rbx)               # below 1 is 0
    sub $2, %edx                    # e to b, ne to ae
3:  incq wait_count(%rip)
4:  movq $0, wait_compare(%rip)
    call lay_compare
    subq $2, wait_count(%rip)
    push %rdx
    call reg_new
    pop %rdx
    mov %r9d, %r11d
    cmp $0x92, %edx
    je 5f
    cmp $0x93, %edx
    je 5f
    mov %r9d, %r8d
    shr $3, %r8d
    or $0x40, %r8d
    movb %r8b, (%r13)               # setCC reg
    movb $0x0F, 1(%r13)
    movb %dl, 2(%r13)
    mov %r9d, %r8d
    and $7, %r8d
    or $0xC0, %r8d
    movb %r8b, 3(%r13)
    add $4, %r13
    mov $0xB6 + OP_0F + OP_BYTE, %edx       # movzbl reg, reg
    call lay_rr
    mov $0xF7 + OP_W, %edx
    push %r9
    mov %r9d, %r11d
    mov $3, %r9d                    # neg reg
    jmp 7f
5:  push %rdx
    mov $0x19 + OP_W, %edx          # sbb reg, reg
    call lay_rr
    pop %rdx
    push %r9
    cmp $0x92, %edx
    je 8f
    mov %r9d, %r11d
    mov $2, %r9d                    # not reg
    mov $0xF7 + OP_W, %edx
7:  call lay_rr
8:  pop %r9
    mov %rbx, %rsi
    incq wait_count(%rip)
    call item_in
    DEPTH_MARK
    ret

# ---------- Memory ----------
# known_address — the address at RBX, if it is on the stack, goes to a register.
known_address:
    mov %rbx, %rsi
    testb $WAIT_CELL, 8(%rsi)
    jnz item_reg
    ret

# @ c@ w@ l@ : the load waits (wait_late), and the item is the register it goes to.
known_fetch:
    mov $1, %ecx
    call operands
    call known_address
    mov %rbx, %rsi
    call reg_own
    je 1f
    call reg_new
1:  mov (%rbx), %rax
    mov 8(%rbx), %rcx
load_waits:
    mov %rax, wait_late_item(%rip)
    mov %rcx, wait_late_item+8(%rip)
    mov %r9, wait_late_reg(%rip)
    mov %rbp, wait_late(%rip)
    jmp item_in

# 2@ : the cell behind the address goes under the one at it.
#   mov addr+8, reg1 ; mov addr, reg2
known_two_fetch:
    mov $1, %ecx
    call operands
    call known_address
    mov %rbx, %rsi
    call reg_own
    mov %r9d, %ebp
    je 1f
    xor %ebp, %ebp                  # RBP = the register of the address, if it is free then
1:  call reg_new
    mov (%rbx), %rax
    mov 8(%rbx), %r10
    testb $WAIT_INDEX, %r10b
    jz 2f
    mov $1, %ecx                    # RCX is not written before the second load
    call lay_reach
2:  push %rax
    push %r10
    add $CELL, %rax
    mov $0x8B + OP_W, %edx
    call lay_mem
    movups (%rbx), %xmm0            # so that its register is not taken for the second
    movups %xmm0, 16(%rbx)
    incq wait_count(%rip)
    call item_in
    mov %ebp, %r9d
    test %ebp, %ebp
    jnz 3f
    call reg_new
3:  lea 16(%rbx), %rsi
    pop %rcx
    pop %rax
    mov $0x8B + OP_W, %ebp
    jmp load_waits

# store_item — the item at RSI to the address that is the item at RDI. RBP = the opcodes, as
# known_table has them. A number that fits is in the instruction, and anything else goes by
# a register: the one it is in, or R9.  Clobbers RAX, RCX, RDX, R8, R9, R10, R11.
store_ready:                        # what of that has to be done before any store is
    cmpq $WAIT_REG, 8(%rsi)
    jae item_val_reg
    testl $OP_W, %ebp               # only a whole cell can be too wide for its immediate,
    jz 1f                           #   which is signed
    movslq (%rsi), %rcx
    cmp (%rsi), %rcx
    jne item_val_reg
1:  ret
store_item:
    mov (%rdi), %rax
    mov 8(%rdi), %r10
    mov 8(%rsi), %r9
    cmp $WAIT_REG, %r9
    jb 1f
    shr $WAIT_REG_AT, %r9d
    mov %ebp, %edx
    jmp lay_mem
1:  mov %rbp, %rdx
    shr $32, %rdx
    xor %r9d, %r9d
    call lay_mem
    mov (%rsi), %rax
    mov %eax, (%r13)
    shr $OP_IMM_AT, %edx
    add %rdx, %r13
    ret

# ! c! w! l!
#   mov reg, addr       or  movq $value, addr
known_store:
    mov $2, %ecx
    call operands
    mov %rbx, %rsi
    lea 16(%rbx), %rdi
    mov $1, %r9d
    call store_ready
    call store_item
    subq $2, wait_count(%rip)
    ret

# +!
#   add reg, addr       or  addq $n, addr
known_plus_store:
    mov $2, %ecx
    call operands
    mov %rbx, %rsi
    lea 16(%rbx), %rdi
    mov $1, %r9d
    movabs $0x01 + OP_W + ((0x81 + OP_W + (4 << OP_IMM_AT)) << 32), %rbp
    call store_ready
    movsbq (%rsi), %rax
    cmp (%rsi), %rax
    jne 1f
    movabs $0x01 + OP_W + ((0x83 + OP_W + (1 << OP_IMM_AT)) << 32), %rbp
1:  call store_item
    subq $2, wait_count(%rip)
    ret

# 2! : both cells are read before the first is stored.
#   mov second, addr ; mov first, addr+8
known_two_store:
    mov $3, %ecx
    call operands
    movabs $0x89 + OP_W + ((0xC7 + OP_W + (4 << OP_IMM_AT)) << 32), %rbp
    lea 16(%rbx), %rsi
    mov $1, %r9d
    call store_ready
    mov %rbx, %rsi
    mov $2, %r9d
    call store_ready
    lea 32(%rbx), %rdi              # the address, once for the two
    mov (%rdi), %rax
    mov 8(%rdi), %r10
    cmp $WAIT_CELL, %r10
    je 1f
    testb $WAIT_INDEX, %r10b
    jz 2f
    xor %ecx, %ecx
    call lay_reach
    mov %rax, (%rdi)
    mov %r10, 8(%rdi)
    jmp 2f
1:  xor %r9d, %r9d
    mov %rdi, %rsi
    call item_val_reg
2:  lea 16(%rbx), %rsi
    call store_item
    testb $WAIT_CELL, 8(%rdi)       # in a register, which 8 can be added to
    jz 3f
    andq $~0xFF, 8(%rdi)
    orq $WAIT_REG, 8(%rdi)
    movq $0, (%rdi)
3:  addq $CELL, (%rdi)
    mov %rbx, %rsi
    call store_item
    subq $3, wait_count(%rip)
    ret

# PICK with a number RAX on top: one more item, the same as the one with so many above it.
known_pick:
    decq wait_count(%rip)
    DEPTH 1, -1
    DEPTH_MARK
    push %rax
    call wait_room
    mov (%rsp), %rcx
    inc %ecx
    mov $1, %edx
    call depth_step
    jae 1f
    call lay_late
    call lay_probe
1:  DEPTH_MARK
    pop %rcx
    jmp item_copy

# ---------- compile_ret (internal) ----------
# Compile a RET instruction at the code pointer.  Advances the code pointer by 1 byte.
.global compile_ret
compile_ret:
    CHECK_CODE 1
    movb $0xC3, (%r13)             # C3 opcode (RET)
    inc %r13                       # advance the code pointer
    ret

# ---------- compile_literal_imm (internal) ----------
# Compile "push RAX's value" as an IMMEDIATE, with no call and no inline data.
#
# compile_literal below emits a CALL plus an 8-byte cell instead. It is for the
# places where something reads that cell back out of the code: `dis` names the
# word whose xt or header it holds. Everything else -- a number, LITERAL, [char]
# -- is only ever pushed, and belongs here.
#
# Why it is worth a second emitter: forth_lit reaches its operand through its
# own return address and returns PAST it, so every literal mispredicts the
# return-stack predictor. Measured on a Pi 400, a literal costs 10.6 ns against
# 1.94 ns for a plain call -- five times a call -- and 1.68 vs 0.80 on x86.
# Swapping one `dup` for one constant in an ordinary ?do loop made it 50%
# slower, so this is not a microbenchmark effect.
#
#   sub $8,%r15 ; mov %r14,(%r15) ; and then one of
#     mov $imm32,%r14d      0 to 2^32-1                      13 bytes in all
#     movq $imm32,%r14      a negative number of 32 bits     14
#     mov $imm64,%r14       any other                        17
#
# A write to R14D clears the upper half of R14; MOVQ sign-extends its imm32. The
# common case is no longer than the 13 bytes the call idiom costs.
.global compile_literal_imm
compile_literal_imm:
    CHECK_CODE 17
    call lay_save_top
    mov %eax, %ecx                  # clears the upper half
    cmp %rax, %rcx
    jne 1f
    movw $0xBE41, 0(%r13)           # mov $imm32, %r14d
    mov %eax, 2(%r13)
    add $6, %r13
    DEPTH_MARK
    ret
1:  movslq %eax, %rcx
    cmp %rax, %rcx
    jne 2f
    movw $0xC749, 0(%r13)           # movq $imm32, %r14   [sign-extended]
    movb $0xC6, 2(%r13)
    mov %eax, 3(%r13)
    add $7, %r13
    DEPTH_MARK
    ret
2:  movw $0xBE49, 0(%r13)           # mov $imm64, %r14
    mov %rax, 2(%r13)
    add $10, %r13
    DEPTH_MARK
    ret
# ---------- compile_literal (internal) ----------
# Compile a CALL to forth_lit followed by an 8-byte inline value.
# Value is taken from RAX.  Advances the code pointer by 13 bytes.
# Clobbers RCX.
#
# Only for a cell that something reads back out of the code (see
# compile_literal_imm above). For a value that is only pushed,
# compile_literal_imm is faster and usually smaller.
.global compile_literal
compile_literal:
    CHECK_CODE 13
    push %rax                       # save the literal value
    lea forth_lit(%rip), %rax       # target = forth_lit
    call compile_call               # emit CALL forth_lit (5 bytes)
    pop %rax
    mov %rax, (%r13)               # emit inline 8-byte value
    add $CELL, %r13                # advance past value
    ret

# ---------- Branch Compile Helpers ----------
# Internal routines for control flow words. Not exposed as Forth words.
#
# 0branch emits 16 bytes:
#   4D 85 F6           test %r14, %r14      (3)
#   4D 8B 37           mov (%r15), %r14     (3)
#   4D 8D 7F 08        lea 8(%r15), %r15    (4)   keeps the flags
#   0F 84 [offset32]   jz rel32             (6)
#
# compile_test does the same for a comparison that waits, with no flag. If one
# operand is known, and for the zero tests, where it is 0:
#   49 83 FE [n]       cmp $n, %r14         (4, or 3, 7 or 13: see lay_compare)
#   4D 8B 37           mov (%r15), %r14     (3)
#   4D 8D 7F 08        lea 8(%r15), %r15    (4)
#   0F 8x [offset32]   jCC rel32            (6)
# and with both on the stack:
#   4D 39 37           cmp %r14, (%r15)     (3)
#   4D 8B 77 08        mov 8(%r15), %r14    (4)
#   4D 8D 7F 10        lea 16(%r15), %r15   (4)
#   0F 8x [offset32]   jCC rel32            (6)
# The jump is taken when the comparison is false.
#
# branch emits 5 bytes:
#   E9 [offset32]      jmp rel32            (5)
#
# Offset formula for all of them: target - (offset_field_addr + 4)

# compile_0branch — emit forward conditional branch with placeholder offset.
# The path that does not jump goes on with what is known of the stack.
# Returns: RAX = address of the 4-byte offset field (for patching).
compile_0branch:
    CHECK_CODE 16
    DEPTH 1, -1
    TAIL_FLOW
    movl $0x4DF6854D, (%r13)        # test %r14, %r14
    movl $0x8D4D378B, 4(%r13)       # mov (%r15), %r14
    movl $0x840F087F, 8(%r13)       # lea 8(%r15), %r15 ; jz rel32
    mov rs_note(%rip), %ecx
    mov %ecx, 12(%r13)             # in place of the offset, for rs_join
    lea 12(%r13), %rax             # RAX = address of offset field
    add $16, %r13                  # advance the code pointer
    DEPTH_MARK
    ret
# compile_test — what IF, WHILE and UNTIL compile: a conditional branch with a
# placeholder offset, taken when what is tested is false. If a comparison waits
# it is used up here. Anything else is compared with 0. What else waits is written out
# between the compare and the branch, which leaves the flags alone (lay_flags).
# Returns: RAX = address of the 4-byte offset field (for patching).
compile_test:
    cmpq $0, optimize(%rip)
    je compile_0branch
    push %rbx
    push %rbp
    call wait_room
    cmpq $0, wait_compare(%rip)
    jne 1f
    call wait_ready
    call lay_late
    mov $1, %ecx
    call wait_pull
    movq $K_ZNE, wait_compare(%rip)
    movq $0, wait_need(%rip)
    DEPTH 1, -1
    jae 2f
    movq $1, wait_need(%rip)
    jmp 2f
1:  DEPTH 1, -1
2:  DEPTH_MARK
    call compare_items
    push %rcx
    call operands
    pop %rbp                        # how many operands
    mov wait_need(%rip), %rcx
    test %ecx, %ecx                 # a probe is needed
    jz 3f
    cmp %rbp, wait_count(%rip)      # with nothing under them the load of the new top is that
    je 3f
    call lay_probe
    DEPTH_MARK
3:  call compare_cc
    movq $0, wait_compare(%rip)
    cmp $1, %ebp
    jne 4f
    movq $0, 16(%rbx)
    movq $WAIT_NUMBER, 24(%rbx)
4:  call lay_compare
    DEPTH_MARK
    sub %rbp, wait_count(%rip)
    movq $1, lay_flags(%rip)
    call wait_flush
    movq $0, lay_flags(%rip)
    TAIL_FLOW
    xor $0x11, %edx                 # SETcc to Jcc, and the opposite condition
    movb $0x0F, (%r13)
    movb %dl, 1(%r13)
    mov rs_note(%rip), %ecx
    mov %ecx, 2(%r13)               # in place of the offset, for rs_join
    lea 2(%r13), %rax
    add $6, %r13
    DEPTH_MARK
    pop %rbp
    pop %rbx
    ret

# compile_branch — emit forward unconditional branch with placeholder offset.
# Returns: RAX = address of the 4-byte offset field (for patching).
compile_branch:
    CHECK_CODE 5
    TAIL_FLOW
    movb $0xE9, (%r13)             # jmp rel32
    mov rs_note(%rip), %ecx
    mov %ecx, 1(%r13)              # in place of the offset, for rs_join
    orl $RS_DEAD, rs_note(%rip)
    lea 1(%r13), %rax              # RAX = address of offset field
    add $5, %r13                   # advance the code pointer
    ret

# patch_forward — patch a forward branch to jump to the current code pointer.
# Input: RAX = address of the 4-byte offset field.
patch_forward:
    TAIL_FLOW
    mov (%rax), %ecx
    call rs_join
    mov %r13, tail_join(%rip)      # a return compiled here has two ways in
    mov %r13, %rcx                 # RCX = the code pointer (target)
    sub %rax, %rcx                 # RCX = the code pointer - offset_addr
    sub $4, %rcx                   # RCX = the code pointer - (offset_addr + 4)
    mov %ecx, (%rax)               # write 32-bit offset
    ret

# compile_branch_back — emit unconditional backward branch to known target.
# Input: RAX = target address.
compile_branch_back:
    CHECK_CODE 5
    TAIL_FLOW
    movb $0xE9, (%r13)             # jmp rel32
    lea 5(%r13), %rcx              # RCX = address after instruction
    sub %rcx, %rax                 # RAX = target - (the code pointer + 5)
    mov %eax, 1(%r13)              # write offset
    add $5, %r13                   # advance the code pointer
    orl $RS_DEAD, rs_note(%rip)
    ret

# ---------- source-metadata helpers ----------

# meta_from_entry: RAX = entry (header) -> RAX = address of its source-metadata
# block [SrcId:2][Len:2][Off:4]. Clobbers RCX.
meta_from_entry:
    movzbl 8(%rax), %ecx            # flags+len byte
    and $F_LENMASK, %ecx            # name length
    add $17, %rcx                   # + 10 + 7  (so (namelen+10+7)&~7 = align8(10+namelen))
    and $~7, %rcx
    add %rcx, %rax                  # entry + align8(10+namelen) = CodePtr cell
    add $12, %rax                   # + CodePtr(8) + CodeLen(4) = metadata block
    ret

# src_register: RSI = path addr, RDX = path length -> RAX = source-id (>=1), or
# 0 if the table is full. Dedups by (len, bytes) so repeated loads of the same
# file (e.g. reload) reuse one id. Clobbers RAX,RCX,RSI,RDI,R9,R10,R11.
src_register:
    xor %r9, %r9                    # r9 = slot index
.Lsr_scan:
    cmp src_table_count(%rip), %r9
    jae .Lsr_new                    # past end -> add a new slot
    lea src_table_lens(%rip), %rax
    mov (%rax,%r9,8), %rcx          # rcx = slot len
    cmp %rcx, %rdx
    jne .Lsr_scan_next              # length differs -> not this slot
    mov %r9, %rax
    imul $SRC_PATH_MAX, %rax, %rax
    lea src_table_paths(%rip), %r10
    add %rax, %r10                  # r10 = slot path addr
    mov %rsi, %r11                  # r11 = input path
    mov %rdx, %rcx                  # rcx = compare count
    test %rcx, %rcx
    jz .Lsr_hit                     # both empty -> match
.Lsr_cmp:
    mov (%r11), %al
    cmp %al, (%r10)
    jne .Lsr_scan_next
    inc %r11
    inc %r10
    dec %rcx
    jnz .Lsr_cmp
.Lsr_hit:
    lea 1(%r9), %rax                # id = slot + 1
    ret
.Lsr_scan_next:
    inc %r9
    jmp .Lsr_scan
.Lsr_new:
    mov src_table_count(%rip), %r9  # new slot index
    cmp $SRC_TABLE_MAX, %r9
    jae .Lsr_full
    cmp $SRC_PATH_MAX, %rdx         # clamp length to the slot size
    jbe .Lsr_len_ok
    mov $SRC_PATH_MAX, %rdx
.Lsr_len_ok:
    lea src_table_lens(%rip), %rax
    mov %rdx, (%rax,%r9,8)          # store length
    mov %r9, %rax
    imul $SRC_PATH_MAX, %rax, %rax
    lea src_table_paths(%rip), %rdi
    add %rax, %rdi                  # rdi = dest slot
    mov %rdx, %rcx
    cld
    rep movsb                       # copy path bytes (clobbers RSI, RDI)
    lea 1(%r9), %rax                # id = ++count
    mov %rax, src_table_count(%rip)
    ret
.Lsr_full:
    xor %rax, %rax                  # table full -> 0 (word treated as no-source)
    ret

# make_absolute: RSI = path addr, RDX = path len -> RSI = path, RDX = len that
# SEE can re-open regardless of a later CWD change. An already-absolute path
# (leading '/') passes through unchanged. A relative path becomes
# getcwd()+'/'+path in abs_path_buf; if getcwd fails or the result would
# overflow, the original (relative) path is kept. Clobbers RAX,RCX,RDI,RSI,RDX,
# R8,R9,R10,R11.
make_absolute:
    cmpb $'/', (%rsi)
    je .Lma_done                    # already absolute -> unchanged
    push %rsi                       # save relative path addr
    push %rdx                       #   and length (syscall clobbers RCX/R11)
    lea abs_path_buf(%rip), %rdi
    mov $ABS_PATH_MAX, %rsi
    call platform_getcwd            # -> RAX = bytes incl NUL, or -errno
    pop %r11                        # r11 = rel len
    pop %r10                        # r10 = rel addr
    test %rax, %rax
    jle .Lma_fail                   # getcwd failed -> keep relative
    dec %rax                        # RAX = cwd string length (drop NUL)
    lea 1(%rax,%r11), %rcx          # total = cwd_len + '/' + rel_len
    cmp $ABS_PATH_MAX, %rcx
    jae .Lma_fail                   # would overflow -> keep relative
    lea abs_path_buf(%rip), %rdi
    add %rax, %rdi                  # rdi = end of cwd
    movb $'/', (%rdi)
    inc %rdi
    mov %r10, %rsi                  # rel path
    mov %r11, %rcx                  # rel len
    cld
    rep movsb                       # append rel path after "cwd/"
    lea abs_path_buf(%rip), %rsi    # RSI = absolute path
    lea 1(%rax,%r11), %rdx          # RDX = total length
    ret
.Lma_fail:
    mov %r10, %rsi                  # restore the relative path
    mov %r11, %rdx
.Lma_done:
    ret

# src_finalize: RDI = end offset (next-line start within the current source).
# Fill Len for definitions completed on the line(s) just interpreted: walk the
# LATEST chain back, stamping each not-yet-finalized word of the current source
# with Len = end - Off. Skips HIDDEN (still-compiling) defs so they are filled
# on their own closing line; stops at a different source or an already-filled
# Len (which bounds the walk to this file's newly added words).
# Clobbers RAX,RCX,RDX,RSI,R9.
src_finalize:
    mov %r12, %r9                  # r9 = walk pointer = LATEST
.Lsf_loop:
    test %r9, %r9
    jz .Lsf_done
    testb $F_HIDDEN, 8(%r9)
    jnz .Lsf_skip                   # in-progress def -> leave for its closing line
    mov %r9, %rax
    call meta_from_entry            # rax = meta (clobbers rcx)
    movzwl (%rax), %ecx             # SrcId
    cmp cur_source_id(%rip), %rcx
    jne .Lsf_done                   # different source -> done
    movzwl 2(%rax), %edx            # Len
    test %edx, %edx
    jnz .Lsf_done                   # already finalized -> done
    mov 4(%rax), %esi               # Off (u32)
    mov %edi, %edx                  # end
    sub %esi, %edx                  # edx = end - Off
    mov %dx, 2(%rax)                # store Len (u16)
.Lsf_skip:
    mov (%r9), %r9                  # follow link
    jmp .Lsf_loop
.Lsf_done:
    ret

# (source-path) ( id -- c-addr u )  Resolved path for a source-id, or 0 0.
.balign 16
.global forth_source_path
forth_source_path:
    NEED 1
    mov %r14, %rax                  # id
    test %rax, %rax
    jz .Lsp_none
    cmp src_table_count(%rip), %rax
    ja .Lsp_none                    # id > count -> none
    dec %rax                        # slot = id - 1
    mov %rax, %rcx                  # save slot
    imul $SRC_PATH_MAX, %rax, %rax
    lea src_table_paths(%rip), %rdx
    add %rdx, %rax                  # rax = path addr
    lea src_table_lens(%rip), %rdx
    mov (%rdx,%rcx,8), %rcx         # rcx = len
    mov %rax, %r14                  # replace id with c-addr
    DPUSH %rcx                      # push len
    ret
.Lsp_none:
    xor %r14d, %r14d                # c-addr = 0
    DPUSH $0                        # u = 0
    ret

# (cur-src) ( -- id )  The source-id INCLUDED is reading right now, 0 at the
# REPL. Saved and restored around every nested load, so it is the innermost
# file of the loads currently in progress — which is how core.fs's require
# cycle guard learns about a load that started here rather than through its
# own wrapper (the startup file, core.fs). Pair it with (source-path).
.balign 16
.global forth_cur_src
forth_cur_src:
    SAVE_TOP
    mov cur_source_id(%rip), %r14
    ret

# (find-meta) ( c-addr u -- xt off len srcid flag )
# Look up name (case-insensitive, skipping hidden words) and return its source
# metadata. flag = -1 found / 0 not found (other cells 0 when not found).
.balign 16
.global forth_find_meta
forth_find_meta:
    mov %r14, %rcx                  # rcx = u (name length)
    mov (%r15), %rsi                # rsi = c-addr
    DROPN 2
    call name_lookup                # rdx = the entry
    test %rdx, %rdx
    jz .Lfm_notfound
    mov %rdx, %rax
    call meta_from_entry           # rax = meta addr (clobbers rcx)
    mov %rax, %r11                 # r11 = meta
    mov -12(%r11), %rax            # xt = CodePtr value (meta - 12)
    DPUSH %rax                      # xt
    movl 4(%r11), %eax             # off (u32)
    DPUSH %rax                      # off
    movzwl 2(%r11), %eax           # len (u16)
    DPUSH %rax                      # len
    movzwl (%r11), %eax            # srcid (u16)
    DPUSH %rax                      # srcid
    DPUSH $-1                       # flag = found
    ret
.Lfm_notfound:
    DPUSH $0                        # xt
    DPUSH $0                        # off
    DPUSH $0                        # len
    DPUSH $0                        # srcid
    DPUSH $0                        # flag = not found
    ret

# ---------- Dictionary records ----------
# Where the dictionary is: everything a rollback has to put back, in one record.
# A record is taken at `:`, at `;`, at every prompt, by MARKER and at the start of
# the session. These two routines are the only code that knows what is in one, so
# a region with a pointer of its own is added here and nowhere else.
.equ DR_LATEST,  0
.equ DR_HERE,    8
.equ DR_STRINGS, 16
.equ DR_CODE,    24
.equ DR_HEADERS, 32
.equ DICT_RECORD, 5*CELL

# dict_save — note in the record at RDX where the dictionary is.  Clobbers RCX.
# dict_anchor_save is for the anchor, which an error goes back to, and
# dict_open_save, for the start of a definition, for dict_open as well: that one
# stays while the definition is open, and the anchor moves on at every prompt.
# Both clobber RCX and RDX.
dict_open_save:
    lea dict_open(%rip), %rdx
    call dict_save
.global dict_anchor_save
dict_anchor_save:
    lea dict_anchor(%rip), %rdx
dict_save:
    mov string_here(%rip), %rcx
    mov %rcx, DR_STRINGS(%rdx)
    mov data_here(%rip), %rcx
    mov %rcx, DR_HERE(%rdx)
    mov header_here(%rip), %rcx
    mov %rcx, DR_HEADERS(%rdx)
    mov %r13, DR_CODE(%rdx)
    mov %r12, DR_LATEST(%rdx)
    ret

# dict_restore — put the dictionary back to the record at RDX, or for
# dict_anchor_restore to the anchor. The headers above the record's go out of the chains
# first, while everything still says that they are there: the next word is built
# over them. They were added in the order of their addresses, so in each chain
# they are the first ones. A built-in word is below the header region.
# LATEST goes last: until it does, an open
# definition is still seen to be open. Clobbers RCX, and the second RDX.
# The fault handler calls it too, and moves R12 and R13 on to where they resume.
#
# A record can also be ahead: a fault right after (session-restore) goes back to the
# anchor of the prompt, and what was forgotten is there again. Then the chains are
# made anew from the list.
.global dict_anchor_restore
dict_anchor_restore:
    lea dict_anchor(%rip), %rdx
dict_restore:
    push %rax
    push %rsi
    push %rdi
    mov DR_HEADERS(%rdx), %rcx
    cmp header_here(%rip), %rcx
    ja .Ldr_ahead
    mov dict_chains(%rip), %rsi
    lea CHAINS*CELL(%rsi), %rdi
1:  mov (%rsi), %rax
2:  cmp %rcx, %rax
    jb 3f                           # it stays, or that is the end of the chain
    mov -CELL(%rax), %rax
    jmp 2b
3:  mov %rax, (%rsi)
    add $CELL, %rsi
    cmp %rdi, %rsi
    jne 1b
    call .Ldr_pointers
    jmp 4f
.Ldr_ahead:
    call .Ldr_pointers
    push %rdx
    push %r8
    call chains_fill
    pop %r8
    pop %rdx
4:  pop %rdi
    pop %rsi
    pop %rax
    ret
.Ldr_pointers:
    mov DR_STRINGS(%rdx), %rcx
    mov %rcx, string_here(%rip)
    mov DR_HERE(%rdx), %rcx
    mov %rcx, data_here(%rip)
    mov DR_HEADERS(%rdx), %rcx
    mov %rcx, header_here(%rip)
    mov DR_CODE(%rdx), %r13
    mov DR_LATEST(%rdx), %r12
    ret

# ---------- build_header (internal helper) ----------
# Parse the next word and create a dictionary header, in the header region.
# Notes where the dictionary is for error recovery, updates LATEST to new entry.
# Entry is marked HIDDEN — caller must clear it when done.
# On return: header_here is behind the header, R13 = where its code goes, R12 = RBX = the
# new entry (LATEST).
# Uses RBX, RBP internally (caller must save if needed).
# Returns: CF=0 on success, CF=1 on error (empty name). A full region does not return.
#
# Dictionary entry layout. The entry's address is that of Link, and the chain link
# is in front of it:
#   [Chain:8]
#   [Link:8] [Flags+Len:1] [Flags2:1] [Name:N] [.balign 8] [CodePtr:8] [CodeLen:4]
#   [SrcId:2] [Len:2] [Off:4] [Body:4]
# and behind that, for a short colon word, what it is made of (body_keep).
# That is a whole number of cells, and the next header follows at once: the region
# holds nothing else. HERE does not move. The code is in the code region, and
# CodePtr says where. It starts on a multiple of 16, so that where a word falls in a cache line depends on
# the words before it by whole steps only.
build_header:
    testb $F_HIDDEN, 8(%r12)        # a definition is still open?
    jnz .Lbh_open_named
    call dict_open_save             # where an error goes back to

    # Parse name
    call forth_parse_word           # ( -- c-addr u )
    mov %r14, %rcx                  # RCX = u (name length, on top)
    mov (%r15), %rsi                # RSI = c-addr (second)
    DROPN 2

    test %rcx, %rcx
    jz .Lbh_err                     # empty name — bail

    # Redefinition warning. Two forms, one question: does this name already
    # mean something the reader of this definition may not know about?
    #   at the prompt:  "redefined foo " inline (gforth's text), for any hit;
    #   inside a file:  "lib.fs:12: redefined foo (was in other.fs)" on stderr,
    #                   only when the earlier definition came from ELSEWHERE.
    # core.fs at boot is exempt outright (boot_load): it redefines assembly
    # words on purpose, and skipping the scan keeps startup free of it.
    cmpq $0, boot_load(%rip)
    jne .Lbh_build
    cmpq $0, redef_quiet(%rip)      # :e armed a one-shot skip?
    je .Lbh_dowarn
    movq $0, redef_quiet(%rip)      # consume it
    jmp .Lbh_build
.Lbh_dowarn:
    cmpq $0, in_load(%rip)
    je .Lbh_prompt
    # A file is loading. Quiet when the earlier definition is this file's own
    # (a reload, a module replay, a second definition further down), and when
    # it has no file at all: srcid 0 is a word typed at the prompt -- saving
    # typed work to a module and loading it back must stay silent -- or a word
    # from past the 64-file source table, which cannot be told from one.
    push %rsi                       # keep the name across the lookup
    push %rcx
    DPUSH %rsi                      # ( c-addr u )
    DPUSH %rcx
    call forth_find_meta            # ( xt off len srcid flag )
    mov %r14, %rax                  # flag
    mov (%r15), %rdx                # srcid
    DROPN 5
    test %rax, %rax
    jz .Lbh_checked                 # a new name
    test %rdx, %rdx
    jz .Lbh_checked                 # typed, or unnameable
    cmp cur_source_id(%rip), %rdx
    je .Lbh_checked                 # this file's own
    mov CELL(%rsp), %rsi            # the name, as the file spells it
    mov (%rsp), %rcx
    call redef_load_warn            # RDX = where the earlier one came from
    jmp .Lbh_checked
.Lbh_prompt:
    push %rsi                       # keep the name across find/write
    push %rcx
    DPUSH %rsi                      # ( c-addr u ) for find
    DPUSH %rcx
    call forth_find                 # hit: ( xt flag )  miss: ( c-addr u 0 )
    test %r14, %r14
    jz .Lbh_fresh
    DROPN 2                         # drop xt + flag
    lea msg_redefined(%rip), %rsi
    mov $msg_redefined_len, %rdx
    call platform_write
    mov CELL(%rsp), %rsi            # the name, as the user typed it
    mov (%rsp), %rdx
    call platform_write
    lea msg_one_space(%rip), %rsi
    mov $1, %rdx
    call platform_write
    jmp .Lbh_checked
.Lbh_fresh:
    DROPN 3                         # drop ( c-addr u 0 ) — find keeps a miss
.Lbh_checked:
    pop %rcx
    pop %rsi
    jmp .Lbh_build

# redef_load_warn: a file being loaded redefines a word that came from
# somewhere else. One line, on stderr so a script's own output stays clean:
#     <file>:<line>: redefined <name> (was built in)
#     <file>:<line>: redefined <name> (was in <other file>)
# <file>:<line>: is the prefix load errors use. The line is assembled first and
# written once, so it cannot interleave with anything else on the terminal.
# In: RSI = name, RCX = its length, RDX = the earlier definition's srcid
#     (65535 = an assembly primitive, otherwise a source-table id >= 1).
# Each distinct note prints once per session (see the key below).
# Clobbers RAX, RCX, RDX, RSI, RDI, R8, R9.
redef_load_warn:
    push %rbx
    push %rbp
    mov %rsi, %rbx                  # RBX = name
    mov %rcx, %rbp                  # RBP = name length
    mov %rdx, %r9                   # R9 = earlier srcid
    # Once per session. A module reload forgets the session and replays its
    # file, so without this every `reload` -- and `edit` reloads twice --
    # repeated every note the file had ever earned. The key is what the note
    # says: this name (folded to lower case), where the earlier definition
    # came from, and the file now loading. FNV-1a, 64 bits. A collision added
    # to the file later has a new key, and is reported on the next reload.
    mov $0xcbf29ce484222325, %rax
    mov $0x100000001b3, %r8
.Lrw_hash:
    test %rcx, %rcx
    jz .Lrw_hashed
    movzbl (%rsi), %edx
    cmp $'A', %dl
    jb .Lrw_hash_c
    cmp $'Z', %dl
    ja .Lrw_hash_c
    or $0x20, %dl
.Lrw_hash_c:
    xor %rdx, %rax
    imul %r8, %rax
    inc %rsi
    dec %rcx
    jmp .Lrw_hash
.Lrw_hashed:
    xor %r9, %rax
    imul %r8, %rax
    xor cur_source_id(%rip), %rax
    imul %r8, %rax
    test %rax, %rax                 # 0 marks an empty slot
    jnz .Lrw_key
    inc %rax
.Lrw_key:
    lea redef_seen(%rip), %rdi
    mov $REDEF_SEEN_MAX, %ecx
.Lrw_seen:
    cmp %rax, (%rdi)
    je .Lrw_out                     # said already
    add $8, %rdi
    dec %ecx
    jnz .Lrw_seen
    mov redef_seen_n(%rip), %rcx    # remember it; the oldest goes when full
    lea redef_seen(%rip), %rdi
    mov %rax, (%rdi,%rcx,8)
    inc %rcx
    and $(REDEF_SEEN_MAX - 1), %rcx
    mov %rcx, redef_seen_n(%rip)
    lea redef_buf(%rip), %rdi       # RDI = write cursor, throughout
    mov file_name_addr(%rip), %rsi
    mov file_name_len(%rip), %rcx
    cmp $REDEF_FILE_MAX, %rcx
    jbe .Lrw_file
    mov $REDEF_FILE_MAX, %rcx
.Lrw_file:
    rep movsb
    movb $':', (%rdi)
    inc %rdi
    mov file_line_num(%rip), %rax   # decimal, most significant digit first
    xor %ecx, %ecx
    mov $10, %r8
.Lrw_digit:
    xor %edx, %edx
    div %r8
    add $'0', %edx
    push %rdx
    inc %ecx
    test %rax, %rax
    jnz .Lrw_digit
.Lrw_emit:
    pop %rax
    stosb
    dec %ecx
    jnz .Lrw_emit
    lea msg_redef_load(%rip), %rsi
    mov $msg_redef_load_len, %ecx
    rep movsb
    mov %rbx, %rsi
    mov %rbp, %rcx
    cmp $F_LENMASK, %rcx            # the header keeps no more of it than this
    jbe .Lrw_name
    mov $F_LENMASK, %rcx
.Lrw_name:
    rep movsb
    cmp $65535, %r9
    je .Lrw_builtin
    cmp src_table_count(%rip), %r9
    ja .Lrw_builtin                 # not a registered id: claim no file
    lea msg_redef_wasin(%rip), %rsi
    mov $msg_redef_wasin_len, %ecx
    rep movsb
    lea -1(%r9), %rax               # slot = id - 1
    lea src_table_lens(%rip), %rdx
    mov (%rdx,%rax,8), %rcx         # RCX = path length
    imul $SRC_PATH_MAX, %rax, %rax
    lea src_table_paths(%rip), %rsi
    add %rax, %rsi                  # RSI = absolute path
    lea (%rsi,%rcx), %rdx           # RDX = one past its end
.Lrw_base:                          # back up to the last '/': the base name
    cmp %rsi, %rdx
    je .Lrw_base_done
    cmpb $'/', -1(%rdx)
    je .Lrw_base_done
    dec %rdx
    jmp .Lrw_base
.Lrw_base_done:
    lea (%rsi,%rcx), %rcx
    sub %rdx, %rcx                  # RCX = base name length
    mov %rdx, %rsi
    cmp $REDEF_FILE_MAX, %rcx
    jbe .Lrw_other
    mov $REDEF_FILE_MAX, %rcx
.Lrw_other:
    rep movsb
    movb $')', (%rdi)
    inc %rdi
    jmp .Lrw_send
.Lrw_builtin:
    lea msg_redef_builtin(%rip), %rsi
    mov $msg_redef_builtin_len, %ecx
    rep movsb
.Lrw_send:
    movb $'\n', (%rdi)
    inc %rdi
    lea redef_buf(%rip), %rsi
    mov %rdi, %rdx
    sub %rsi, %rdx
    call platform_write_err
.Lrw_out:
    pop %rbp
    pop %rbx
    ret

# build_header_anon: build_header with an EMPTY name (for :NONAME). A zero-
# length name is unfindable — find/(nt-by-name) compare lengths first and
# every token has length >= 1 — so the entry exists only for its metadata.
build_header_anon:
    testb $F_HIDDEN, 8(%r12)        # a definition is still open?
    jnz .Lbh_open
    call dict_open_save
    xor %ecx, %ecx                  # name length 0
    xor %esi, %esi                  # no name bytes (copy loop is skipped)

.Lbh_build:
    CHECK_HEADER HEADER_MAX
    push %rbx
    push %rbp

    # Clamp name length to F_LENMASK (31) max
    cmp $F_LENMASK, %rcx
    jbe .Lbh_len_ok
    mov $F_LENMASK, %rcx
.Lbh_len_ok:

    # RDI is header_here until all of the header is written.
    mov header_here(%rip), %rdi
    add $CELL, %rdi                 # the chain link is written last

    # Write link pointer (8 bytes) — points to old LATEST
    mov %r12, (%rdi)
    mov %rdi, %rbx                  # RBX = new entry address
    add $CELL, %rdi

    # Write flags+len byte (HIDDEN | length)
    mov %ecx, %eax
    or $F_HIDDEN, %al
    movb %al, (%rdi)
    inc %rdi

    # Write Flags2 byte (type = 0, plain code; the defining word retags after)
    movb $0, (%rdi)
    inc %rdi

    # Write name (lowercase)
    mov %rcx, %rbp
.Lbh_name:
    test %rbp, %rbp
    jz .Lbh_name_done
    movzbl (%rsi), %eax
    cmp $'A', %al
    jb .Lbh_store
    cmp $'Z', %al
    ja .Lbh_store
    add $0x20, %al
.Lbh_store:
    movb %al, (%rdi)
    inc %rdi
    inc %rsi
    dec %rbp
    jmp .Lbh_name

.Lbh_name_done:
    # Align to 8
    add $7, %rdi
    and $~7, %rdi

    # Write code pointer — where the next code goes
    add $15, %r13
    and $~15, %r13
    mov %r13, (%rdi)
    add $CELL, %rdi                 # past CodePtr

    # Write code_len placeholder (0), save its address
    mov %rdi, colon_code_len_addr(%rip)
    movl $0, (%rdi)
    add $4, %rdi                    # past CodeLen

    # Write source metadata: SrcId/Off from the current source context (set by
    # forth_included; 0/0 at the REPL). Len stays 0 until the definition's span
    # is finalized at end of line.
    mov cur_source_id(%rip), %rax
    mov %ax, (%rdi)                 # SrcId:2
    movw $0, 2(%rdi)               # Len:2 (filled at finalize)
    mov cur_line_off(%rip), %rax
    mov %eax, 4(%rdi)             # Off:4
    movl $0, SRC_META_BYTES(%rdi)   # not a short word, until `;` says so (body_keep)
    add $SRC_META_BYTES+4, %rdi     # past metadata, to a cell boundary
    mov %rdi, header_here(%rip)

    # Update LATEST, and put it at the start of its chain. That store comes last:
    # another thread can find the header from there on, and before header_here is
    # past it a Ctrl-C would leave it where the next one is built.
    lea 10(%rbx), %rsi              # RCX is still the length
    call name_chain                 # RAX = the cell that starts it
    mov (%rax), %rdx
    mov %rdx, -CELL(%rbx)
    mov %rbx, %r12                  # LATEST = new entry (still HIDDEN)
    mov %rbx, (%rax)

    pop %rbp
    pop %rbx
    clc                             # success
    ret

.Lbh_err:
    stc                             # error
    ret

# A definition is still open: LATEST is hidden, and its code is being compiled at
# the code pointer. The code of a second word would land in the MIDDLE of that code,
# and `;` would clear HIDDEN on the newcomer instead of on the
# word being defined, stranding it hidden and unreachable forever.
#
# Refuse before touching dict_anchor and dict_open, or the recovery anchor moves
# to a point the rollback must never return to.
#
# STATE is not the test: `[` interprets inside an open definition, so a nested
# `create` or an `include` there sees state = 0 while a definition is very much
# open. The HIDDEN bit is what actually says "a definition is in progress".
# Refusing has to ABORT THE LINE, not report and return. Returning leaves the
# interpreter parsing what was meant to be the definition: first its name (a
# name that already exists then gets EXECUTED), and then its body one token at
# a time -- `: x canary ;` ran `canary`. This is the same mistake .Lil_compile_only
# was fixed for; it takes the same cure, the standard error protocol. Set the
# token and the wording, then longjmp out. The caller prints it, with the
# file:line prefix on a load.
#
# Named defining words parse their name first, so the report can name it and
# the name does not survive into the input stream.
.Lbh_open_named:
    call forth_parse_word           # ( -- c-addr u )
    mov %r14, err_token_len(%rip)
    mov (%r15), %rax
    mov %rax, err_token_addr(%rip)
    DROPN 2                         # discard the name
    jmp .Lbh_open_raise

# :NONAME parses nothing, so err_token is still ":noname" -- exactly right.
.Lbh_open:
.Lbh_open_raise:
    lea msg_def_open(%rip), %rax
    mov %rax, err_pfx_addr(%rip)
    movq $msg_def_open_len, err_pfx_len(%rip)
    # .Lcf_abort, NOT .Lcf_longjmp. The bare longjmp is for interpret-mode
    # errors and leaves the dictionary alone -- but a definition is open by
    # definition here, so its header would stay LATEST and stay HIDDEN, and
    # this very guard would then refuse EVERY later definition: the session
    # could never define another word. .Lcf_abort rolls LATEST and the pointers back to
    # the anchor, which still points before the open definition precisely
    # because the guard refused before touching it.
    #
    # STATE is not the test for which of the two to use (`[` makes it 0 while
    # a definition is open). The tick-not-found site was assumed to be exempt
    # -- "it cannot be inside brackets" -- and that was simply wrong: `: foo
    # [ ' nosuchword` reaches it with STATE 0 and a definition open. It now
    # tests F_HIDDEN as well, gated to the outermost interpret_line.
    jmp .Lcf_abort

# ---------- COLON (Forth-level) ----------
# ( -- )
# Parse the next word, create a dictionary header, and enter
# compile mode.  The new entry is marked HIDDEN until ; completes it.
.balign 16
.global forth_colon
forth_colon:
    push %rbx
    push %rbp

    call build_header
    jc .Lcolon_done                 # error → bail

    call tail_reset
    movq $0, body_count(%rip)       # nothing in it so far (body_ref)
    movq $0, body_kinds(%rip)
    mov %r13, body_at(%rip)
    # Save data stack depth for control-flow balance check in ;
    mov %r15, colon_dsp(%rip)

    # Enter compile mode
    movq $1, state(%rip)

.Lcolon_done:
    pop %rbp
    pop %rbx
    ret

# ---------- SEMICOLON (Forth-level, IMMEDIATE) ----------
# ( -- )
# End a colon definition: compile RET, fill code_len, clear HIDDEN,
# return to interpret mode.
#
.balign 16
.global forth_semicolon
forth_semicolon:
    # Guard: a definition must be open. That is LATEST's HIDDEN bit and not
    # STATE, which `[` makes 0 inside a definition: a word that postpones `;`
    # ends the definition from there too. STATE alone counts as well, for a
    # program that set it with nothing open.
    testb $F_HIDDEN, 8(%r12)
    jnz .Lsemi_open
    cmpq $0, state(%rip)
    je .Lsemi_err
.Lsemi_open:

    # Check control-flow stack balance: DSP must match what : saved
    mov colon_dsp(%rip), %rax
    cmp %rax, %r15
    jne .Lsemi_unbalanced

    cmp %r13, body_at(%rip)         # is there anything in it that was not noted?
    je 1f
    call body_none
1:
    # Compile the return, which releases the frame first, then forget the names:
    # the list is per-definition, and a leftover would silently rename words in
    # the next one.
    mov $1, %edx
    call compile_return
    movq $0, locals_count(%rip)

    # Its size is final. ARM64 cannot branch across more than this, and a program
    # that one of the two takes should not be refused by the other.
    mov colon_code_len_addr(%rip), %rax
    test %rax, %rax
    jz 1f
    mov %r13, %rcx
    sub -CELL(%rax), %rcx
    cmp $MAX_DEFINITION, %rcx
    ja .Lsemi_too_long
1:

    # Nothing in it reached past its own return address: say so in the header,
    # and let its own tail recursions jump. The list needs that only of the code it is
    # of (body_does).
    cmpq $1, tail_unclean(%rip)
    je .Lsemi_unclean
    testb $F_HIDDEN, 8(%r12)        # LATEST is the word being ended, unless
    jz .Lsemi_unclean               #   STATE was set by hand with none open
    call body_keep
    cmpq $0, tail_unclean(%rip)
    jne .Lsemi_unclean
    orb $F2_CLEAN, 9(%r12)
    cmpq $0, optimize(%rip)
    je .Lsemi_unclean
    call tail_self_exits
.Lsemi_unclean:
    call tail_reset

    # Calculate code length and write it (skip for :NONAME)
    mov colon_code_len_addr(%rip), %rax   # RAX = code_len field address
    test %rax, %rax
    jz .Lsemi_noname                      # :NONAME has no code_len field
    mov -CELL(%rax), %rcx                 # RCX = code start, from CodePtr
    mov %r13, %rdx                        # RDX = the code pointer (right after last instruction)
    sub %rcx, %rdx                        # RDX = code length
    mov %edx, (%rax)                      # write code_len (32-bit)

    # Clear HIDDEN flag on new entry (LATEST + 8 is flags byte)
    andb $~F_HIDDEN, 8(%r12)

.Lsemi_noname:
    # Return to interpret mode
    movq $0, state(%rip)
    # A completed definition is a consistent recovery point: a later guard
    # fault rolls the dictionary back to here, not to before this definition
    # (build_header's entry snapshot covers a fault DURING one).
    jmp dict_anchor_save

.Lsemi_too_long:
    lea msg_too_long(%rip), %rax
    mov $msg_too_long_len, %edx
    jmp .Lsemi_refuse
.Lsemi_unbalanced:
    lea msg_unbalanced(%rip), %rax
    mov $msg_unbalanced_len, %edx
.Lsemi_refuse:
    # RAX and RDX = what is wrong with it. Report through the standard protocol
    # (err_pfx + err_token) rather than printing here, so a load gets its "file:line:"
    # prefix -- and that same error return STOPS the load. This label used to
    # print bare and `ret`, so the file went on loading against a word that
    # never got defined: one missing THEN reported with no location at all,
    # then a second, unrelated-looking "? name" wherever it was first used,
    # dozens of lines away. (Found 2026-08-11 in a large program: line 167
    # was the typo, line 213 was the only line number printed.)
    mov %rax, err_pfx_addr(%rip)
    mov %rdx, err_pfx_len(%rip)

    # Name the definition, copied OUT of the partial header -- .Lcf_abort drops
    # that header and the next one goes over it, so err_token must not point into
    # reclaimed space. Two guards: F_HIDDEN, because only a header we opened is
    # ours to name, and a non-zero length, because :NONAME builds a real hidden
    # header too (type T_NONAME) with an EMPTY name -- without that test an
    # anonymous definition reported a bare "unresolved control flow: ". Either
    # way it falls back to whatever the interpreter parsed, which is `;`.
    # Name bytes start at +10: the flags byte is at +8 and Flags2 at +9.
    testb $F_HIDDEN, 8(%r12)
    jz .Lcf_abort
    movzbl 8(%r12), %ecx
    and $F_LENMASK, %ecx
    jz .Lcf_abort                   # anonymous -- no name to give
    mov %rcx, err_token_len(%rip)
    lea 10(%r12), %rsi
    lea err_name_buf(%rip), %rdi
    mov %rdi, err_token_addr(%rip)
    rep movsb
    jmp .Lcf_abort                  # performs the identical rollback this
                                    #   label used to open-code

.Lsemi_err:
    # ; reached with nothing to end. The outer interpreter rejects a typed one
    # before here (F_COMPILE_ONLY on dict_semicolon, "compile only"); this is
    # the backstop for the paths that bypass that check, notably ' ; EXECUTE
    # and a word that postpones it.
    # Do nothing: compiling a RET at the code pointer would corrupt whatever is there.
    ret

# ---------- IMMEDIATE (Forth-level) ----------
# ( -- )
# Set the IMMEDIATE flag on the most recent dictionary entry.
.balign 16
.global forth_immediate
forth_immediate:
    orb $F_IMMEDIATE, 8(%r12)
    ret

# ---------- TICK (Forth-level, IMMEDIATE) ----------
# ( "<spaces>name" -- xt )
# Parse the next word and look it up in the dictionary.
# In interpret mode: pushes xt to stack.
# In compile mode: compiles xt as a literal (acts like ['] in std Forth).
.balign 16
.global forth_tick
forth_tick:
    call forth_parse_word           # ( -- c-addr u )
    call forth_find                 # ( c-addr u -- xt flag | c-addr u 0 )

    # Check if found (flag != 0)
    test %r14, %r14                 # flag (top)
    jz .Ltick_not_found

    # Found — drop flag, leave xt on top
    DROPN 1                         # drop flag, xt is now on top

    # If compiling, compile xt as a literal
    cmpq $0, state(%rip)
    je .Ltick_done                  # interpreting -> leave on stack

    # Compiling — pop xt and compile it. Deliberately the CALL idiom, not an
    # immediate: `dis` splits that inline cell out and names the xt (\ xt: dup),
    # which the Machine-Code tutorial teaches. An xt push is never hot enough to
    # trade that for.
    DPOP %rax
    call compile_literal
.Ltick_done:
    ret

.Ltick_not_found:
    # Not found — report "? name" and abort the line. (This used to push 0
    # silently; EXECUTE or CATCH would then jump through it: segfault.)
    DROPN 1                         # drop 0 flag
    mov %r14, err_token_len(%rip)   # u
    mov (%r15), %rax            # c-addr
    mov %rax, err_token_addr(%rip)
    DROPN 2             # drop c-addr u
    # Abandon the definition if one is open. STATE alone cannot decide -- `[`
    # interprets INSIDE an open definition -- so also check LATEST's hidden
    # bit, the same pair the ` ok` suppression and dict_full's rollback use.
    # Gated on STATE alone, `: foo [ if` left the partial header alive and the
    # definition-open guard then refused every later `:`, naming the WRONG word
    # ("definition still open: bar" when it is foo that is open).
    cmpq $0, state(%rip)
    jne .Lcf_abort                  # compiling: abandon the definition
    testb $F_HIDDEN, 8(%r12)        # definition open but interpreting?
    jz .Lcf_longjmp
    # ...but only the OUTERMOST interpret_line may abandon it, for the reason
    # spelled out at .Lil_err_maybe_abort: a nested one returns into a caller
    # that carries on with the rest of ITS line. This route is `'` failing to
    # find a name, and it needs the same gate -- without it,
    # `: foo [ s" ' nosuchword" evaluate ] ;` destroyed foo mid-line.
    mov il_rsp(%rip), %rax
    cmpq $0, 8(%rax)                # previous il_rsp: 0 only at the top level
    jne .Lcf_longjmp
    jmp .Lcf_abort
    # (fall-through impossible; both arms jump)

# ---------- INTERPRET-LINE ----------
# ( -- ) Returns status in RAX: 0=success, 1=error
# Caller must set source_addr, source_len, to_in before calling.
# On error: saves offending token in err_token_addr/err_token_len,
#           resets STATE and restores LATEST and the pointers if compiling.
# On success: cleans up stack, returns 0.
# interpret_more is the same for the next line of a file: nothing of the program's
# has run since the last one, so what is known of the stack still holds, and what waits
# at the end of a line waits on. walk_lines writes it out behind the last.
.balign 16
.global forth_interpret_line
forth_interpret_line:
    movq $0, depth_at(%rip)
    mov $1, %eax
    jmp 1f
interpret_more:
    xor %eax, %eax
1:  push %rbx                       # preserve callee-saved registers
    push %rbp
    push %rax                       # does nothing wait at the end of this line?
    pushq il_rsp(%rip)              # save previous il_rsp (for nesting)
    # LP at entry, saved in place of what used to be alignment padding (still
    # 5 pushes + ret addr = 48, still 16-byte aligned).
    #
    # NOT lp0 on the error path, which is the trap: interpret_line NESTS. A
    # compiled word holding locals can call EVALUATE, and an error inside that
    # evaluation longjmps to the INNER frame -- resetting to lp0 there would
    # discard the caller's live frame and it would keep running against freed
    # slots. Restoring to entry is right at any nesting depth, and at the
    # outermost level entry IS lp0.
    mov %fs:lp@tpoff, %rax
    push %rax
    mov %rsp, il_rsp(%rip)          # save RSP for cf_check_tag recovery

.Lil_loop:
    call forth_parse_word           # ( -- c-addr u )

    # End of line? (u == 0)
    test %r14, %r14                 # u is on top
    jz .Lil_done

    # Remember the token before FIND consumes it, so any error site below can
    # name it, and reset the wording to the default -- that reset is what stops
    # one error's wording leaking onto the next. Two stores per word in the
    # outer interpreter only; the inner loop of a compiled word never comes here.
    mov %r14, err_token_len(%rip)
    mov (%r15), %rax                # c-addr
    mov %rax, err_token_addr(%rip)
    lea err_pfx_question(%rip), %rax
    mov %rax, err_pfx_addr(%rip)
    movq $err_pfx_question_len, err_pfx_len(%rip)

    # A local in scope beats the dictionary -- that is what "locals shadow"
    # means, and it has to happen BEFORE find, or `{: i :}` would still get the
    # DO loop index. Gated on compiling AND a non-empty list, so a definition
    # that declares no locals pays one compare against zero.
    cmpq $0, state(%rip)
    je .Lil_not_local
    cmpq $0, locals_count(%rip)
    je .Lil_not_local
    call locals_lookup              # RAX = index, or -1; args left on the stack
    cmp $-1, %rax
    je .Lil_not_local
    DROPN 2                         # drop c-addr u
    call compile_local_fetch
    jmp .Lil_loop
.Lil_not_local:

    # FIND ( c-addr u -- xt flag | c-addr u 0 )
    call forth_find

    # Found? (flag != 0)
    test %r14, %r14                 # flag is on top
    jz .Lil_try_number

    # Found — top = flag, second = xt
    # Flags: 1=IMMEDIATE, -1=normal, -2=COMPILE_ONLY, 2=IMMEDIATE+COMPILE_ONLY
    # If interpreting (STATE==0): execute, but reject compile-only (flag==-2 or 2)
    # If compiling: IMMEDIATE (flag==1 or 2) → execute, else compile
    cmpq $0, state(%rip)
    je .Lil_found_interpret         # interpreting → check compile-only

    # Compiling — check IMMEDIATE flag (flag==1 or flag==2)
    cmp $1, %r14
    je .Lil_immediate               # IMMEDIATE → execute
    cmp $2, %r14
    je .Lil_immediate               # IMMEDIATE+COMPILE_ONLY → execute

    # Normal word in compile mode — compile a reference to it. RDX is still the
    # header forth_find left there.
    DROPN 1                         # drop flag
    DPOP %rax                       # RAX = xt
    call body_ref
    call compile_ref
    mov %r13, body_at(%rip)
    jmp .Lil_loop

    # An immediate word can do anything: lay down code, compile a
    # branch. So what is waiting is written out first, and nothing waits while a
    # program's own code runs. The few with F2_WAITS see to it themselves, and
    # wait_direct tells them that it was the interpreter that ran them.
    #
    # Where a program's code has run, a branch of its own may land, so nothing is
    # known of the stack there (depth_step). J is a word of ours that only
    # pushes, and those with F2_WAITS see to that too.
    #
    # It also ends the list of what the definition is made of (body_none), but for a
    # comment, which adds nothing, and `;`, which wants the list.
.Lil_immediate:
    testb $F2_WAITS, 9(%rdx)        # RDX = header, from forth_find
    jnz 1f
    lea dict_loop(%rip), %rcx       # LOOP sees to the waiting too (carry_loop)
    cmp %rcx, %rdx
    je 4f
    lea dict_semicolon(%rip), %rcx
    cmp %rcx, %rdx
    jne 2f
    call whole_end                  # with all of it in one block, it needs no frame
2:  movq $0, carry_on(%rip)
    call body_flush
    lea dict_semicolon(%rip), %rcx
    cmp %rcx, %rdx
    je .Lil_found_execute
    call body_none
    lea dict_j(%rip), %rcx
    cmp %rcx, %rdx
    jne .Lil_found_execute
    DROPN 1                         # drop flag
    call forth_execute
    jmp .Lil_loop
1:  lea dict_paren(%rip), %rcx
    cmp %rcx, %rdx
    je 3f
    lea dict_backslash(%rip), %rcx
    cmp %rcx, %rdx
    je 3f
4:  call body_none
3:  movq $1, wait_direct(%rip)
    DROPN 1                         # drop flag
    call forth_execute
    movq $0, wait_direct(%rip)
    jmp .Lil_loop

.Lil_found_interpret:
    # Interpreting — reject compile-only words (flag == -2 or flag == 2)
    cmp $-2, %r14
    je .Lil_compile_only
    cmp $2, %r14
    je .Lil_compile_only
    # Fall through to execute

.Lil_found_execute:
    DROPN 1                         # drop flag
    call forth_execute              # pops xt and jumps
    movq $0, depth_at(%rip)
    jmp .Lil_loop

.Lil_try_number:
    # Not in dictionary — drop 0 flag, try NUMBER
    DROPN 1                         # drop 0 flag ( c-addr u )

    # NUMBER ( c-addr u -- n true | c-addr u false )
    call forth_number

    test %r14, %r14                 # top = true/false flag
    jz .Lil_not_found

    # Parsed — drop true flag, number is on stack
    DROPN 1                         # drop true flag

    # If compiling, compile the number as a literal
    cmpq $0, state(%rip)
    je .Lil_loop                    # interpreting → leave n on stack

    # Compiling — compile literal
    DPOP %rax                       # RAX = number
    call body_number
    call compile_number             # push the number; nothing reads it back
    mov %r13, body_at(%rip)
    jmp .Lil_loop

.Lil_not_found:
    # Neither word nor number — error
    DROPN 1                         # drop false flag ( c-addr u )

    # Save offending token info for caller to report
    mov %r14, err_token_len(%rip)   # u (top)
    mov (%r15), %rax            # c-addr (second)
    mov %rax, err_token_addr(%rip)
    DROPN 2             # clean up c-addr and u
                                    # wording stays the per-token default, "? "

    # If a definition is open, abort it. Not STATE alone: `[` interprets inside
    # an open definition, and gating on STATE left `: foo [ nosuchword` with a
    # live partial header, so the next `:` was refused and only `] ;` could
    # recover -- while the same typo OUTSIDE a bracket abandoned the definition
    # cleanly. The two now behave the same.
.Lil_err_maybe_abort:               # shared: every error exit that may have a
    cmpq $0, state(%rip)            # definition open behind it comes through here
    jne .Lil_err_abort
    testb $F_HIDDEN, 8(%r12)        # definition open but interpreting?
    jz .Lil_err_return
    # On THIS route -- STATE 0 with a definition open, which is what the test
    # above newly reaches -- only the OUTERMOST interpret_line may abandon it.
    # The STATE != 0 arm above deliberately keeps its pre-existing behavior and
    # is NOT gated: a nested error while compiling still rolls back to the global
    # anchor and can take an outer definition with it. That is a real bug, filed
    # in TODO.md beside the swallowed-EVALUATE one, and not this change's to fix
    # -- skipping the abort there would leave a hidden header and STATE set,
    # which wedges the session harder than the bug being avoided.
    # Returning an error ends the LINE only at the top level; a nested one --
    # EVALUATE, or a load -- returns into a caller that carries on with the rest
    # of its own line. Dropping the header there left the outer line compiling
    # into a definition that no longer existed, and its `;` operating on whatever
    # LATEST had become. il_rsp is saved and restored around each nesting level,
    # so the previous value being zero IS "outermost"; it is derived rather than
    # counted because the longjmp path unwinds without running an epilogue.
    mov il_rsp(%rip), %rax
    cmpq $0, 8(%rax)                # previous il_rsp: 0 only at the top level
    jne .Lil_err_return
.Lil_err_abort:
    movq $0, state(%rip)            # reset to interpret mode
    movq $0, locals_count(%rip)     # ...and the names it declared
    call restore_colon_stack        # drop the compile-time stack
    call dict_anchor_restore        # LATEST and the regions' pointers
    call drop_partial_header        # a definition spanning lines leaves one
    movq $0, do_depth(%rip)         # reset DO nesting
    movq $0, leave_count(%rip)      # reset leave chain

.Lil_err_return:
    mov $1, %eax                    # return 1 = error
    pop %rcx                        # LP at entry -- this is an error exit like
    mov %rcx, %fs:lp@tpoff          #   .Lcf_longjmp, and needs the same release
    popq il_rsp(%rip)               # restore previous il_rsp
    pop %rcx
    pop %rbp
    pop %rbx
    ret

.Lil_done:
    cmpq $0, 16(%rsp)
    je 1f
    movq $0, carry_on(%rip)
    call body_flush                 # what runs next may look at the code pointer
1:
    # End of line — drop 0 0 from PARSE-WORD
    DROPN 2
    xor %eax, %eax                  # return 0 = success
    # Discard the saved LP without applying it. A balanced line has already
    # left LP where it found it; restoring here anyway would REPAIR a leaked
    # frame instead of letting it show, and a silently repaired leak is the one
    # thing the locals tests cannot catch.
    add $8, %rsp
    popq il_rsp(%rip)               # restore previous il_rsp
    pop %rcx
    pop %rbp
    pop %rbx
    ret

.Lil_compile_only:
    # Compile-only word used in interpret mode. This aborts the line, like every
    # other error: it used to print and keep parsing, so the rest of the line ran
    # anyway. `['] dup 999 .` then executed `dup` on an empty stack, and the
    # underflow -- not the real mistake -- was what you saw.
    DROPN 2                         # drop xt, flag
    lea err_pfx_conly(%rip), %rax   # report as "compile only: <token>"
    mov %rax, err_pfx_addr(%rip)
    movq $err_pfx_conly_len, err_pfx_len(%rip)
    jmp .Lil_err_maybe_abort        # err_token was saved before FIND. Not
                                    # .Lil_err_return: this path skipped the
                                    # abort decision entirely, so `: foo [ if`
                                    # left the definition open where the same
                                    # mistake without the bracket did not.

# ---------- PAREN (comment word, IMMEDIATE) ----------
# ( "ccc)" -- )
# Skip input until closing ')' or end of line.
.balign 16
.global forth_paren
forth_paren:
    mov source_addr(%rip), %rsi     # RSI = buffer base
    mov source_len(%rip), %rcx      # RCX = total length
    mov to_in(%rip), %rdx           # RDX = current offset

.Lparen_scan:
    cmp %rcx, %rdx
    jge .Lparen_done                # end of input
    cmpb $')', (%rsi,%rdx)
    je .Lparen_found
    inc %rdx
    jmp .Lparen_scan

.Lparen_found:
    inc %rdx                        # skip past ')'
.Lparen_done:
    mov %rdx, to_in(%rip)
    ret

# ---------- BACKSLASH (line comment, IMMEDIATE) ----------
# ( -- )
# Skip rest of current input line.
.balign 16
.global forth_backslash
forth_backslash:
    mov source_len(%rip), %rax
    mov %rax, to_in(%rip)
    ret

# ---------- The line walk: loading a buffer line by line, and REFILL ----------
# A file being loaded is a buffer interpreted one line at a time, and so is
# captured source being replayed (forth_evaluate_lines). Where the
# walk is lives in three globals, not in registers, because a word on the line
# being interpreted may move it on: that is what REFILL does.
#
#   walk_base   the buffer, or 0 when no buffer is being walked
#   walk_size   its length
#   walk_next   offset of the first line not yet handed out
#
# Both save all three around the walk, so walks nest. forth_evaluate
# clears walk_base around its string, which has no next line even when its text
# lies inside the file being loaded (S" returns such a string). CATCH keeps
# all three in its frame, and repl_loop clears walk_base, which covers every
# path that abandons a load.

# take_line: make the next line of the walk the current source line.
# Returns RAX = 1, or 0 (nothing changed) at the end of the buffer.
# Clobbers RCX, RDX, RSI, RDI.
take_line:
    mov walk_next(%rip), %rdx       # RDX = where this line starts
    mov walk_size(%rip), %rcx
    cmp %rcx, %rdx
    jge .Ltl_none
    mov walk_base(%rip), %rsi
    mov %rdx, %rax                  # RAX = scan position
.Ltl_scan:
    cmp %rcx, %rax
    jge .Ltl_eol                    # end of buffer = end of line
    cmpb $'\n', (%rsi,%rax)
    je .Ltl_eol
    inc %rax
    jmp .Ltl_scan
.Ltl_eol:
    lea 1(%rax), %rdi
    mov %rdi, walk_next(%rip)
    sub %rdx, %rax
    mov %rax, source_len(%rip)
    lea (%rsi,%rdx), %rdi
    mov %rdi, source_addr(%rip)
    movq $0, to_in(%rip)
    cmp %rsi, source_id(%rip)       # a file's SOURCE-ID is its buffer
    jne .Ltl_taken
    mov %rdx, cur_line_off(%rip)    # this line's byte offset (source metadata)
.Ltl_taken:
    mov $1, %eax
    ret
.Ltl_none:
    xor %eax, %eax
    ret

# count_line: the walk moved on a line; a file's line number follows.
# Clobbers RAX.
count_line:
    mov walk_base(%rip), %rax
    cmp %rax, source_id(%rip)
    jne 1f
    incq file_line_num(%rip)
1:  ret

# walk_lines: interpret the buffer from walk_next to its end.
# Returns RAX = 0, or 1 when a line failed (its error not yet printed, and
# file_line_num still naming it).
# No pushes: everything it needs is in the globals, and the callers enter with
# RSP%16 == 8 before the call, so RSP is 16-aligned here.
walk_lines:
    movq $0, depth_at(%rip)
.Lwl_line:
    call take_line
    test %rax, %rax
    jz .Lwl_ret                     # past the end: RAX = 0 = success
    cmpq $0, source_len(%rip)
    je .Lwl_next                    # skip empty lines
    call interpret_more
    test %rax, %rax
    jnz .Lwl_ret
    mov walk_base(%rip), %rax
    cmp %rax, source_id(%rip)
    jne .Lwl_line                   # not a file: no metadata, no line number
    # Finalize source spans for any definitions completed on this line, or on
    # the ones REFILL added to it: walk_next is past the last of them.
    mov walk_next(%rip), %rdi
    call src_finalize
.Lwl_next:
    call count_line
    jmp .Lwl_line
.Lwl_ret:
    jmp body_flush                  # keeps RAX

# REFILL ( -- flag )  Make the next line of the input source the current one,
# or return false and change nothing when there is none.
.balign 16
.global forth_refill
forth_refill:
    xor %eax, %eax
    cmpq $0, %fs:is_repl@tpoff      # a worker has no input source: the globals
    je .Lrf_done                    #   belong to the REPL thread
    cmpq $0, walk_base(%rip)
    je .Lrf_no_walk
    call take_line
    test %rax, %rax
    jz .Lrf_done
    call count_line
    mov $-1, %rax
    jmp .Lrf_done
.Lrf_no_walk:
    cmpq $0, source_id(%rip)        # a string under EVALUATE has no next line
    jne .Lrf_done
    call repl_refill                # the prompt or a pipe: RAX = flag
.Lrf_done:
    DPUSH %rax
    ret

# SAVE-INPUT ( -- xn ... x1 n )  Describe the current place in the input source,
# for RESTORE-INPUT. Everything REFILL moves is here, and what says which source
# it is a place in.
#
# The cells, from the top of the stack (the first is in R14, so each of the others
# is at 8 less from R15):
#   [  0] n              [  8] input_lines    [ 16] cur_line_off
#   [ 24] file_line_num  [ 32] walk_next      [ 40] walk_size
#   [ 48] walk_base      [ 56] source_id      [ 64] source_len
#   [ 72] source_addr    [ 80] to_in          [ 88] name_end
.equ SAVE_INPUT_CELLS, 11
.balign 16
.global forth_save_input
forth_save_input:
    sub $(SAVE_INPUT_CELLS+1)*CELL, %r15
    mov %r14, 88(%r15)              # what was the top
    mov name_end(%rip), %rax
    mov %rax, 80(%r15)
    mov to_in(%rip), %rax
    mov %rax, 72(%r15)
    mov source_addr(%rip), %rax
    mov %rax, 64(%r15)
    mov source_len(%rip), %rax
    mov %rax, 56(%r15)
    mov source_id(%rip), %rax
    mov %rax, 48(%r15)
    mov walk_base(%rip), %rax
    mov %rax, 40(%r15)
    mov walk_size(%rip), %rax
    mov %rax, 32(%r15)
    mov walk_next(%rip), %rax
    mov %rax, 24(%r15)
    mov file_line_num(%rip), %rax
    mov %rax, 16(%r15)
    mov cur_line_off(%rip), %rax
    mov %rax, 8(%r15)
    mov input_lines(%rip), %rax
    mov %rax, (%r15)
    movq $SAVE_INPUT_CELLS, %r14
    ret

# RESTORE-INPUT ( xn ... x1 n -- flag )  Go back to a place SAVE-INPUT described.
# FLAG is false when that was done, and true, with nothing changed, when it
# cannot be: the input source is another one than it was then, or the terminal or
# a pipe has handed out another line since, which leaves no way to read the ones
# between again.
.balign 16
.global forth_restore_input
forth_restore_input:
    NEED 1
    mov (%r15,%r14,CELL), %rax      # NEED n+1, before anything changes
    cmp $SAVE_INPUT_CELLS, %r14
    jne .Lri_no
    cmpq $0, %fs:is_repl@tpoff      # a worker has no input source, as in REFILL
    je .Lri_no
    mov 48(%r15), %rax
    cmp source_id(%rip), %rax
    jne .Lri_no
    mov 40(%r15), %rax
    cmp walk_base(%rip), %rax
    jne .Lri_no
    test %rax, %rax
    jz .Lri_no_walk
    mov 32(%r15), %rcx              # a buffer read line by line: any line of it
    cmp walk_size(%rip), %rcx
    jne .Lri_no
    cmp source_id(%rip), %rax
    jne .Lri_yes
    mov walk_next(%rip), %rdi       # a file: the definitions completed so far
    call src_finalize               #   end here, not on the line we go back to
    jmp .Lri_yes
.Lri_no_walk:                       # a string, or a typed line: this one only
    mov 64(%r15), %rax
    cmp source_addr(%rip), %rax
    jne .Lri_no
    mov 56(%r15), %rax
    cmp source_len(%rip), %rax
    jne .Lri_no
    mov (%r15), %rax
    cmp input_lines(%rip), %rax
    jne .Lri_no
.Lri_yes:
    mov 80(%r15), %rax
    mov %rax, name_end(%rip)
    mov 72(%r15), %rax
    mov %rax, to_in(%rip)
    mov 64(%r15), %rax
    mov %rax, source_addr(%rip)
    mov 56(%r15), %rax
    mov %rax, source_len(%rip)
    mov 24(%r15), %rax
    mov %rax, walk_next(%rip)
    mov 16(%r15), %rax
    mov %rax, file_line_num(%rip)
    mov 8(%r15), %rax
    mov %rax, cur_line_off(%rip)
    xor %eax, %eax
    jmp .Lri_done
.Lri_no:
    mov $-1, %rax
.Lri_done:
    lea (%r15,%r14,CELL), %r15      # drop the n under it, and the flag replaces n
    mov %rax, %r14
    ret

# ---------- EVALUATE ----------
# ( c-addr u -- )
# Interpret a string as Forth source. Saves and restores source context
# so nested EVALUATE and INCLUDED work correctly.
# Returns: RAX = 0 on success, 1 on error.
.balign 16
.global forth_evaluate
forth_evaluate:
    push %rbx
    push %rbp
    pushq to_in(%rip)               # where the outer source has been read to
    push %r8

    # Pop c-addr and u from data stack
    mov %r14, %rcx                  # RCX = u (top)
    mov (%r15), %rsi                # RSI = c-addr (second)
    DROPN 2

    # Save the rest of the current source context in registers
    mov source_addr(%rip), %rbx     # save old source_addr
    mov source_len(%rip), %rbp      # save old source_len
    mov source_id(%rip), %r8        # save old source_id
    # The error wording belongs to the OUTER token being interpreted. The nested
    # interpret_line below resets it per token of its own string, so without
    # this an error raised later in the same outer token would inherit the inner
    # string's wording. Bracket it like the source context.
    pushq err_pfx_addr(%rip)
    pushq err_pfx_len(%rip)

    # Set new source context
    mov %rsi, source_addr(%rip)
    mov %rcx, source_len(%rip)
    movq $0, to_in(%rip)
    movq $-1, source_id(%rip)       # EVALUATE = -1

    # Interpret the string. %r8, the saved source_id, is caller-saved under
    # SysV and forth_interpret_line does not keep it: restoring from the bare
    # register put whatever the string's last call left there into source_id
    # (`s" nosuchword" evaluate`, then `source-id .` at the prompt, said 10).
    # walk_base beside it: a string has no next line for REFILL. And name_end,
    # which the string's own names overwrite. An even number of slots, so the
    # stack's parity is what it was.
    push %r8
    pushq walk_base(%rip)
    pushq name_end(%rip)
    pushq name_end(%rip)            # (padding)
    movq $0, walk_base(%rip)
    call forth_interpret_line
    popq name_end(%rip)
    popq name_end(%rip)
    popq walk_base(%rip)
    pop %r8
    push %rax                       # save result

    # Report HERE, before the restore below puts the outer token's wording back.
    # The error being reported is the INNER one, so it must be printed while the
    # inner wording is still live: `s" 999 if" evaluate` says "compile only: if",
    # not "? if". Printing after the restore got exactly that wrong.
    # %r8 holds the saved source_id across this call and is caller-saved under
    # SysV, so it is protected explicitly. The push/pop is balanced, leaving the
    # RSP-relative offsets in the restore below unchanged.
    test %rax, %rax
    jz .Leval_no_report
    push %r8
    call print_line_error
    pop %r8
.Leval_no_report:

    # Restore source context
    mov 8(%rsp), %rcx               # err_pfx_len  (result is at 0(%rsp))
    mov %rcx, err_pfx_len(%rip)
    mov 16(%rsp), %rcx              # err_pfx_addr
    mov %rcx, err_pfx_addr(%rip)
    mov %rbx, source_addr(%rip)
    mov %rbp, source_len(%rip)
    mov %r8, source_id(%rip)

    pop %rax                        # restore result
    add $2*CELL, %rsp               # drop the saved err_pfx pair
    pop %r8
    popq to_in(%rip)
    pop %rbp
    pop %rbx
    test %rax, %rax
    jnz .Leval_failed
    ret

.Leval_failed:
    # Propagate. Returning the status was correct and useless: the only site
    # that could read it (.Lil_found_execute) never did, and when EVALUATE is
    # COMPILED into a definition there is no such site at all -- the body just
    # carries on. A throw is the one channel that unwinds a caller's body and
    # that CATCH can intercept.
    #
    # AFTER the restores above, deliberately, and after the report. The throw
    # skips this routine's epilogue, and CATCH's frame -- which does save the
    # source context and il_rsp -- does NOT save err_pfx; EVALUATE brackets that
    # pair itself. Throw before restoring it and an error raised later in the
    # same OUTER token inherits this string's wording, which is the leak the
    # bracketing was added to close.
    DPUSH $THROW_INTERP             # silent code: .Leval_no_report printed
    jmp forth_throw

# ---------- (EVALUATE-LINES) ----------
# ( c-addr u -- )
# Interpret a multi-line buffer the way a file is loaded, one line at a time:
# a `\` comment ends at its line, STATE carries over, and REFILL hands out the
# buffer's next line. core.fs replays captured source with it. Otherwise it is
# EVALUATE: SOURCE-ID is -1, no source metadata is recorded for the lines, the
# data stack holds nothing of ours, and an error is reported and thrown.
.balign 16
.global forth_evaluate_lines
forth_evaluate_lines:
    pushq name_end(%rip)
    pushq name_end(%rip)            # (padding)
    pushq source_addr(%rip)
    pushq source_len(%rip)
    pushq to_in(%rip)
    pushq source_id(%rip)
    pushq walk_base(%rip)
    pushq walk_size(%rip)
    pushq walk_next(%rip)
    pushq err_pfx_addr(%rip)        # the outer token's wording: see EVALUATE
    pushq err_pfx_len(%rip)
    push %rax                       # a slot for the result; 12 pushes in all
                                    #   leave RSP as walk_lines wants it
    mov %r14, %rcx                  # RCX = u (top)
    mov (%r15), %rax                # RAX = c-addr
    DROPN 2
    mov %rax, walk_base(%rip)
    mov %rcx, walk_size(%rip)
    movq $0, walk_next(%rip)
    movq $-1, source_id(%rip)
    call walk_lines
    mov %rax, (%rsp)
    test %rax, %rax
    jz 1f
    call print_line_error           # while the inner wording is still live
1:  pop %rax
    popq err_pfx_len(%rip)
    popq err_pfx_addr(%rip)
    popq walk_next(%rip)
    popq walk_size(%rip)
    popq walk_base(%rip)
    popq source_id(%rip)
    popq to_in(%rip)
    popq source_len(%rip)
    popq source_addr(%rip)
    popq name_end(%rip)
    popq name_end(%rip)
    test %rax, %rax
    jnz .Leval_failed
    ret

# ---------- INCLUDED ----------
# ( c-addr u -- )
# Load and interpret a Forth source file. Opens the file, mmaps it,
# processes line-by-line, then munmaps. Aborts on first error with
# filename:line: ? token  error format.
# Returns: RAX = 0 on success, 1 on error.
# Special: returns 0 silently if file not found (ENOENT = -2).
.balign 16
.global forth_included
forth_included:
    push %rbx
    push %rbp
    push %r8                        # (padding)
    push %r8
    pushq in_load(%rip)             # "a file is loading" -- saved/restored like
    pushq source_id(%rip)           #   the source context, so nesting works.
                                    #   SOURCE-ID is the other half of the
                                    #   pair: what it answered before this file
                                    #   (0, -1 inside EVALUATE, or the file that
                                    #   included this one) comes back at the
                                    #   shared epilogue, on every exit.
                                    #   Keep the number of entry pushes even:
                                    #   the code below counts its own alignment
                                    #   from here ("3 pushes + an 8-byte pad"),
                                    #   and an odd number silently flips what
                                    #   that padding achieves.
    movq $1, in_load(%rip)
    pushq cur_source_id(%rip)       # save source context (restored in .Lincl_pop_regs)
    pushq cur_line_off(%rip)        #   so nested includes don't clobber the parent's
    pushq incl_entry_latest(%rip)   # and what was open before this load began,
    pushq incl_entry_state(%rip)    #   for the unclosed-definition check at EOF
    pushq file_name_addr(%rip)      # and what the parent's errors name: its
    pushq file_name_len(%rip)       #   file and line
    pushq file_line_num(%rip)
    pushq walk_base(%rip)           # and how far the parent has been read
    pushq walk_size(%rip)
    pushq walk_next(%rip)
    mov %r12, incl_entry_latest(%rip)
    mov state(%rip), %rax
    mov %rax, incl_entry_state(%rip)

    # Pop c-addr and u from data stack
    mov %r14, %rdx                  # RDX = u (filename length)
    mov (%r15), %rsi                # RSI = c-addr (filename)
    DROPN 2

    # Fresh open-tracking for THIS call: set again on a successful open, so
    # (inc-opened?) read right after an include tells whether the file was
    # actually found (a missing file is otherwise a silent success — the
    # startup loads depend on that; main.s reads the same flag for core.fs).
    movq $0, incl_opened(%rip)

    # Save filename for error reporting
    mov %rsi, file_name_addr(%rip)
    mov %rdx, file_name_len(%rip)

    # Default resolved path = the as-typed name (CWD hit). The BASICFORTH_PATH
    # fallback overrides this if a prefixed path opens the file instead.
    mov %rsi, incl_resolved_addr(%rip)
    mov %rdx, incl_resolved_len(%rip)

    # Open file
    call platform_open_file         # RSI=path, RDX=len → RAX=fd
    test %rax, %rax
    js .Lincl_open_err

.Lincl_open_ok:
    movq $1, incl_opened(%rip)      # the file was found and opened
    mov %rax, %rbx                  # RBX = fd

    # Register the resolved path -> source-id and set the current source context
    # so build_header stamps file-loaded words with it. (src_register dedups, so
    # a reload of the same file reuses one id.)
    mov incl_resolved_addr(%rip), %rsi
    mov incl_resolved_len(%rip), %rdx
    call make_absolute              # RSI/RDX -> CWD-independent absolute path
    call src_register               # -> RAX = id (clobbers RSI,RDI,RCX,R8-R11)
    mov %rax, cur_source_id(%rip)
    movq $0, cur_line_off(%rip)

    # Get file size
    mov %rbx, %rdi
    call platform_fstat             # RDI=fd → RAX=size
    mov %rax, %rbp                  # RBP = file size
    test %rbp, %rbp
    js .Lincl_mmap_err              # fstat error (-errno) → report, don't fake "empty"
    jz .Lincl_empty                 # empty file → nothing to map

    # mmap the file
    mov %rbx, %rdi                  # fd
    mov %rbp, %rsi                  # size
    call platform_mmap_file         # → RAX=addr
    test %rax, %rax                 # raw mmap returns -errno on failure (ENODEV
    js .Lincl_mmap_err              # for a directory), never just -1

    push %rax                       # save mmap addr

    # Close fd (no longer needed)
    mov %rbx, %rdi
    call platform_close_file

    pop %rbx                        # RBX = mmap base address

    # SOURCE-ID inside this file: Forth 2012 asks for a file id, non-zero and
    # not -1. There is no open file to name -- the fd was closed just above,
    # the text is read from the mapping -- so the id is the mapping's address.
    # NOT the fd (closed, and its number is reused by the next open), and NOT
    # cur_source_id: that is 1, 2, 3..., which are also stdout and stderr, so
    # `source-id close-file` would close one of them; and it answers 0 once its
    # table is full. An address is never a descriptor: handed to a file word it
    # fails with EBADF and harms nothing.
    mov %rbx, source_id(%rip)

    # Save the outer interpreter's source pointers. The line walk below
    # overwrites source_addr/source_len/to_in to point at this file's lines;
    # the caller must keep parsing its own line after we return, and the mmap is
    # freed on exit — so these must be restored (otherwise a later parse reads a
    # freed page). name_end goes with them. 4 pushes keep the 16-byte call
    # alignment.
    pushq source_addr(%rip)
    pushq source_len(%rip)
    pushq to_in(%rip)
    pushq name_end(%rip)

    # Process file line by line
    mov %rbx, walk_base(%rip)
    mov %rbp, walk_size(%rip)
    movq $0, walk_next(%rip)
    movq $1, file_line_num(%rip)    # line counter = 1

    # Skip a leading "#!" shebang line so a Forth file can be a Unix
    # executable script (#!/usr/bin/env basicforth). Only the first line, and
    # only on an exact "#!" so a leading '#' decimal literal is unaffected.
    cmp $2, %rbp
    jl .Lincl_walk                  # too short to be a shebang
    cmpb $'#', (%rbx)
    jne .Lincl_walk
    cmpb $'!', 1(%rbx)
    jne .Lincl_walk
    xor %ecx, %ecx
.Lincl_sb_scan:
    cmp %rbp, %rcx
    jge .Lincl_sb_skip              # no newline → whole file was shebang
    cmpb $'\n', (%rbx,%rcx)
    je .Lincl_sb_eol
    inc %rcx
    jmp .Lincl_sb_scan
.Lincl_sb_eol:
    inc %rcx                        # step past the newline
    movq $2, file_line_num(%rip)    # first real line is line 2
.Lincl_sb_skip:
    mov %rcx, walk_next(%rip)

.Lincl_walk:
    call walk_lines
    test %rax, %rax
    jnz .Lincl_error

.Lincl_done:
    # Reached EOF. If a definition is still open — a missing ';' at the end of
    # the file, nearly always — this is a load error, not a success. Returning
    # success left the caller compiling: every line typed afterwards was
    # swallowed into the unterminated word, `bye` included, so the session
    # could only be escaped with Ctrl-D. A line error *inside* a definition
    # already recovers cleanly; this makes the quiet EOF take the same path.
    # Only what THIS file left behind counts. A load can begin inside an open
    # definition (`: foo [ include lib.fs ] ... ;`), and that one is not ours
    # to close — blaming the file for it, and rolling it back, would destroy
    # the caller's work. So compare against what was open on entry: a hidden
    # LATEST that is not the one we inherited means this file opened it, and a
    # STATE that differs from the caller's means this file left it that way (a
    # store to STATE, or a `]` when the load began inside a definition -- with
    # none open `]` refuses). STATE alone would not do even for our own file,
    # since `[` interprets inside an open definition.
    testb $F_HIDDEN, 8(%r12)
    jz .Lincl_chk_state
    mov incl_entry_latest(%rip), %rax
    cmp %rax, %r12
    jne .Lincl_unclosed             # a definition this file opened
.Lincl_chk_state:
    mov state(%rip), %rax
    cmp incl_entry_state(%rip), %rax
    jne .Lincl_unclosed             # compile state left changed
    # Unmap file
    mov %rbx, %rdi
    mov %rbp, %rsi
    call platform_munmap
    # Restore the outer interpreter's source pointers (saved before the loop)
    popq name_end(%rip)
    popq to_in(%rip)
    popq source_len(%rip)
    popq source_addr(%rip)
    xor %eax, %eax                  # return 0 = success
    jmp .Lincl_pop_regs

# Shared register epilogue (no source restore — for paths that never ran the
# line loop, so never saved the source pointers).
.Lincl_pop_regs:
    popq walk_next(%rip)            # (reverse order of the entry pushes)
    popq walk_size(%rip)
    popq walk_base(%rip)
    popq file_line_num(%rip)
    popq file_name_len(%rip)
    popq file_name_addr(%rip)
    popq incl_entry_state(%rip)
    popq incl_entry_latest(%rip)
    popq cur_line_off(%rip)         # restore source context saved at entry
    popq cur_source_id(%rip)
    popq source_id(%rip)            # what SOURCE-ID answered before this file
    popq in_load(%rip)
    pop %r8
    pop %r8                         # (padding)
    pop %rbp
    pop %rbx
    ret

# Empty file (size 0): nothing was mapped, source pointers were not saved.
.Lincl_empty:
    mov %rbx, %rdi                  # fd
    call platform_close_file
    xor %eax, %eax                  # return 0 = success
    jmp .Lincl_pop_regs

.Lincl_error:
    # Print "filename:line: ? token\n"
    # Print filename
    mov file_name_addr(%rip), %rsi
    mov file_name_len(%rip), %rdx
    call platform_write
    # Print ":"
    mov $':', %rdi
    call platform_emit
    # Print line number
    mov file_line_num(%rip), %rax
    call .Lprint_signed
    # Print ": " then the error's own wording (see err_pfx_addr)
    lea incl_err_sep(%rip), %rsi
    mov $incl_err_sep_len, %rdx
    call platform_write
    mov err_pfx_addr(%rip), %rsi
    mov err_pfx_len(%rip), %rdx
    call platform_write
    # Print offending token
    mov err_token_addr(%rip), %rsi
    mov err_token_len(%rip), %rdx
    call platform_write
    # Print newline
    mov $'\n', %rdi
    call platform_emit

.Lincl_err_tail:
    # Unmap file
    mov %rbx, %rdi
    mov %rbp, %rsi
    call platform_munmap
    # Restore the outer interpreter's source pointers (saved before the loop)
    popq name_end(%rip)
    popq to_in(%rip)
    popq source_len(%rip)
    popq source_addr(%rip)
    mov $1, %eax                    # return 1 = error
    jmp .Lincl_pop_regs

# The file ended mid-definition. Report it like any other load error
# ("filename:line: definition not closed (missing ;)"), abandon the partial
# definition, and return 1 so the caller applies its usual policy — drop to an
# interactive REPL, exit non-zero for a script.
.Lincl_unclosed:
    mov file_name_addr(%rip), %rsi
    mov file_name_len(%rip), %rdx
    call platform_write
    lea incl_unclosed_msg(%rip), %rsi
    mov $incl_unclosed_msg_len, %rdx
    call platform_write
    # Name the word, which is what you actually want to know in a long file —
    # more use than a line number, which at EOF points one line past the end.
    # LATEST still holds the unfinished entry (nothing has been rolled back
    # yet). Name it only if it is OURS (hidden, and not the definition we were
    # called inside); a zero length means :NONAME, so there is no name either.
    testb $F_HIDDEN, 8(%r12)
    jz .Lincl_unclosed_noname
    mov incl_entry_latest(%rip), %rax
    cmp %rax, %r12
    je .Lincl_unclosed_noname
    movzbl 8(%r12), %edx
    and $F_LENMASK, %edx
    jz .Lincl_unclosed_noname
    push %rdx
    lea incl_unclosed_sep(%rip), %rsi
    mov $incl_unclosed_sep_len, %rdx
    call platform_write
    pop %rdx
    lea 10(%r12), %rsi              # Name field: after Link(8)+Flags(1)+Flags2(1)
    call platform_write
.Lincl_unclosed_noname:
    lea incl_unclosed_tail(%rip), %rsi
    mov $incl_unclosed_tail_len, %rdx
    call platform_write
    # Abandon the definition, exactly as the line-error path does. STATE goes
    # back to what the caller had, not blindly to 0 — a load that began inside
    # a definition must be handed back still compiling. The dictionary rollback
    # applies only to a definition THIS file opened: a file that merely left
    # STATE set (see above) has nothing to roll back, colon_dsp and the
    # anchor would be stale from an earlier `:`, and an inherited definition belongs
    # to the caller.
    mov incl_entry_state(%rip), %rax
    mov %rax, state(%rip)
    testb $F_HIDDEN, 8(%r12)
    jz .Lincl_err_tail
    mov incl_entry_latest(%rip), %rax
    cmp %rax, %r12
    je .Lincl_err_tail
    call restore_colon_stack        # drop the compile-time stack
    call dict_anchor_restore        # LATEST and the regions' pointers
    # A definition spanning lines leaves a half-built header, and the snapshot
    # points AT it, so the restore above keeps its HIDDEN bit — drop it, or
    # every later "is a definition open?" test answers yes. But only when it is
    # OURS: the anchor's LATEST can BE the caller's still-open definition, because our
    # own `:` is what recorded it, and unlinking that deletes work in progress
    # and leaves `;` staring at a broken chain (verified: segfault).
    mov incl_entry_latest(%rip), %rax
    cmp %rax, %r12
    je .Lincl_unc_kept
    call drop_partial_header
.Lincl_unc_kept:
    call tail_reset                 # with DO nesting and the leave chain
    jmp .Lincl_err_tail

.Lincl_open_err:
    # The CWD attempt failed — fall through to the BASICFORTH_PATH search, for
    # ANY reason it failed. This used to run only for "not found", and every
    # other errno abandoned the search: a plain FILE named like the first path
    # component (open → ENOTDIR) or an unreadable directory (EACCES) hid every
    # copy behind it. Harmless while requires were flat names, but a package is
    # loaded as `require <pkg>/<file>.fs`, so the first component is a DIRECTORY
    # name — and a `bin/mygame` script next to a `mygame` package is
    # exactly the collision that creates. The segment loop below already skips
    # a segment on any failure; this makes CWD behave the same way.
    #
    # A search path reporting one member's error as the whole lookup's is the
    # bug; "not found anywhere" is the right answer, and the Forth wrapper
    # already says so. (Which also ends a doubled message: this path printed
    # "Error: cannot open X" and the caller then printed "cannot open X".)

    # BASICFORTH_PATH is a colon-separated list of directories. Try each in
    # order; load the first match. CWD was already tried above. Empty segments
    # are skipped (CWD is the implicit first lookup, so we don't re-search it).
    #
    # RBP and RBX are callee-saved, so they survive platform_open_file:
    #   RBP = cursor into basicforth_path (current segment start)
    #   RBX = length of the current segment
    #   RCX = bytes remaining from the cursor, worked out again for each segment
    mov basicforth_path(%rip), %rbp
    test %rbp, %rbp
    jz .Lincl_open_skip             # not set → silent skip

.Lincl_seg_loop:
    mov basicforth_path(%rip), %rcx
    add basicforth_path_len(%rip), %rcx
    sub %rbp, %rcx
    jz .Lincl_open_skip             # no segments left → silent skip
    # Scan for ':' to find this segment's length
    xor %rbx, %rbx                  # seg_len = 0
.Lincl_seg_scan:
    cmp %rcx, %rbx
    jge .Lincl_seg_have            # rbx >= remaining → end of segment
    cmpb $':', (%rbp,%rbx)
    je .Lincl_seg_have
    inc %rbx
    jmp .Lincl_seg_scan
.Lincl_seg_have:
    # RBX = segment length; skip empty segments
    test %rbx, %rbx
    jz .Lincl_seg_next
    # Clamp total (seg + '/' + filename) to 511 bytes
    mov file_name_len(%rip), %rdx
    lea 1(%rbx,%rdx), %rax          # total = seglen + 1 + namelen
    cmp $511, %rax
    jg .Lincl_seg_next             # too long → try next segment
    # Build "segment/filename" in incl_path_buf
    cld
    lea incl_path_buf(%rip), %rdi
    mov %rbp, %rsi                  # segment start
    mov %rbx, %rcx                  # segment length
    rep movsb
    movb $'/', (%rdi)
    inc %rdi
    mov file_name_addr(%rip), %rsi
    mov file_name_len(%rip), %rcx
    rep movsb
    # Try opening the prefixed path
    lea incl_path_buf(%rip), %rsi
    mov %rbx, %rdx
    add file_name_len(%rip), %rdx
    inc %rdx                         # +1 for '/'
    call platform_open_file
    test %rax, %rax
    js .Lincl_seg_next             # failed → try next segment
    # Found. Keep the original filename for error reporting — incl_path_buf is
    # scratch only, so a nested INCLUDE that reuses it can't corrupt our error
    # context. But record incl_path_buf as the *resolved* path so SEE can
    # re-open the file (the as-typed name alone wouldn't be found from the CWD).
    # RAX holds the fd that .Lincl_open_ok consumes, so use RCX as scratch here.
    lea incl_path_buf(%rip), %rcx
    mov %rcx, incl_resolved_addr(%rip)
    mov %rbx, %rcx                  # segment length
    add file_name_len(%rip), %rcx   # + filename
    inc %rcx                         # + '/'
    mov %rcx, incl_resolved_len(%rip)
    jmp .Lincl_open_ok
.Lincl_seg_next:
    # Advance past this segment, then skip the ':' delimiter if present
    add %rbx, %rbp
    mov basicforth_path(%rip), %rcx
    add basicforth_path_len(%rip), %rcx
    cmp %rcx, %rbp
    je .Lincl_open_skip             # no trailing delimiter → done
    inc %rbp                        # skip ':'
    jmp .Lincl_seg_loop

.Lincl_open_skip:
    xor %eax, %eax                  # return 0 (not an error for ENOENT)
    jmp .Lincl_pop_regs

.Lincl_mmap_err:
    # mmap failed — close fd and print error
    mov %rbx, %rdi
    call platform_close_file
    lea incl_err_open(%rip), %rsi
    mov $incl_err_open_len, %rdx
    call platform_write
    mov file_name_addr(%rip), %rsi
    mov file_name_len(%rip), %rdx
    call platform_write
    mov $'\n', %rdi
    call platform_emit
    mov $1, %eax
    jmp .Lincl_pop_regs

.section .rodata
incl_err_sep:    .ascii ": "
.equ incl_err_sep_len, . - incl_err_sep
incl_unclosed_msg: .ascii ": definition not closed"
.equ incl_unclosed_msg_len, . - incl_unclosed_msg
incl_unclosed_sep: .ascii ": "
.equ incl_unclosed_sep_len, . - incl_unclosed_sep
incl_unclosed_tail: .ascii " (missing ;)\n"
.equ incl_unclosed_tail_len, . - incl_unclosed_tail
incl_err_open:   .ascii "Error: cannot open "
.equ incl_err_open_len, . - incl_err_open
.text

# ---------- Control Flow Tag Constants ----------
# Pushed alongside addresses on the compile-time stack to detect
# mis-paired control structures (e.g. BEGIN ... THEN).
.equ CF_ORIG, 1                     # forward reference (IF, ELSE, WHILE)
.equ CF_DEST, 2                     # backward target (BEGIN)
.equ CF_LEAVE, 3                    # saved leave count (DO)
# The CASE family needs three of its own. ENDOF has to tell ITS OWN pending
# OF-branch from a previous arm's exit branch — without that distinction an
# extra ENDOF silently patched the wrong one and arms ran each other's bodies.
# And with everything tagged, ENDOF/ENDCASE can no longer mistake IF's or DO's
# tag for an address and hand it to patch_forward (which segfaulted).
.equ CF_CASE, 4                     # CASE sentinel: the bottom of this CASE
.equ CF_OF, 5                       # OF's pending 0branch, consumed by ENDOF
.equ CF_ENDOF, 6                    # ENDOF's arm-exit branch, consumed by ENDCASE
.equ MAX_SELF_EXITS, 16             # most `recurse exit`s a definition can have
                                    #   made into jumps; the rest stay calls
.equ MAX_LEAVES, 32                 # most LEAVEs pending at once, in all the
                                    #   loops open (msg_leave_full says 32)

# restore_colon_stack — back to the data stack as deep as it was at `:`. What was
# on top of it then is still in R14 if DSP has not moved, and otherwise in the cell
# under it, where the first push saved it.
# Clobbers RCX.
.global restore_colon_stack
restore_colon_stack:
    mov colon_dsp(%rip), %rcx
    cmp %rcx, %r15
    je 1f                           # R14 is the top
    mov -CELL(%rcx), %r14
    mov %rcx, %r15
1:  ret

# cf_check_tag — verify top of stack matches expected tag. A CF_DEST has a note of the return
# stack above its lowest byte, and that goes to rs_dest.
# Input: RAX = expected tag.  On mismatch, aborts compilation and
# jumps directly to repl_loop (does not return to caller).
cf_check_tag:
    # Nothing pushed since `:` means no construct is open -- a closer with no
    # opener. Bound the read by colon_dsp the way ENDCASE does, or we read off
    # the top of the compile-time stack and the guard-page fault reports a
    # stack underflow, naming the data stack for what is a compile error.
    cmp colon_dsp(%rip), %r15
    jae .Lcf_mismatch
    cmp $CF_DEST, %rax
    je 1f
    cmp %r14, %rax
    jne .Lcf_mismatch
    ret
1:  cmp %r14b, %al
    jne .Lcf_mismatch
    push %rcx
    mov %r14, %rcx
    shr $8, %rcx
    mov %rcx, rs_dest(%rip)
    shr $RS_BITS, %rcx              # more than that is a number, or an address
    pop %rcx
    jnz .Lcf_mismatch
    ret
.Lcf_mismatch:
    # The offending token is already in err_token: forth_interpret_line stores
    # every word there before FIND. So name the closer the user actually typed
    # ("then") and supply our own wording, rather than the default "? ", which
    # is the undefined-word marker and reads as if `then` did not exist.
    lea msg_cf_mismatch(%rip), %rax
    mov %rax, err_pfx_addr(%rip)
    movq $msg_cf_mismatch_len, err_pfx_len(%rip)
    # Fall through to abort
.Lcf_abort:
    # Abort compilation — restore state and longjmp.
    # Caller must set err_token_addr/len before jumping here.
    call restore_colon_stack        # drop the compile-time stack
    call dict_anchor_restore        # LATEST and the regions' pointers
    call drop_partial_header        # a definition spanning lines leaves one
    movq $0, state(%rip)            # interpret mode
    movq $0, locals_count(%rip)     # ...and the names it declared
    movq $0, do_depth(%rip)         # reset DO nesting
    movq $0, leave_count(%rip)      # reset leave chain
.Lcf_longjmp:
    # Bare error longjmp — report err_token and return error 1 from
    # interpret_line WITHOUT the compile-state restore above (entry point
    # for interpret-mode errors, which must leave the data stack alone).
    # Unlink exception frames inside the region this longjmp abandons
    # (return-stack addresses below il_rsp). A CATCH established outside
    # this interpret_line nest (deeper stack, address >= il_rsp) stays
    # armed — the error return unwinds to it cooperatively.
    mov %fs:handler@tpoff, %rax
.Lcf_unlink:
    test %rax, %rax
    jz .Lcf_unlinked
    cmp il_rsp(%rip), %rax
    jae .Lcf_unlinked
    mov (%rax), %rax                # follow the chain link
    jmp .Lcf_unlink
.Lcf_unlinked:
    mov %rax, %fs:handler@tpoff
    # Longjmp back to forth_interpret_line's error return
    mov il_rsp(%rip), %rsp          # unwind to interpret_line's frame
    mov $1, %eax                    # return error
    pop %rcx                        # LP at this interpret_line's entry
    mov %rcx, %fs:lp@tpoff          #   -- release every frame opened since
    popq il_rsp(%rip)               # restore previous il_rsp (nesting)
    pop %rcx
    pop %rbp                        # restore callee-saved registers
    pop %rbx
    ret                             # return from interpret_line

# ---------- IF / ELSE / THEN ----------

# IF ( C: -- orig )  IMMEDIATE, COMPILE_ONLY
# Compile conditional forward branch. Push (patch-addr CF_ORIG).
.balign 16
.global forth_if
forth_if:
    call compile_test               # RAX = patch addr
    DPUSH %rax                      # push patch address
    DPUSH $CF_ORIG                  # push tag
    ret

# THEN ( C: orig -- )  IMMEDIATE, COMPILE_ONLY
# Patch a forward branch (from IF or ELSE) to land here.
.balign 16
.global forth_then
forth_then:
    mov $CF_ORIG, %rax
    call cf_check_tag
    DROPN 1                         # drop tag
    DPOP %rax                       # pop patch address
    call patch_forward
    ret

# ELSE ( C: orig1 -- orig2 )  IMMEDIATE, COMPILE_ONLY
# Compile unconditional forward branch (for skip-over), patch IF's branch.
.balign 16
.global forth_else
forth_else:
    mov $CF_ORIG, %rax
    call cf_check_tag
    DROPN 1                         # drop tag
    push %r14                       # pop if-patch
    DROPN 1
    call compile_branch             # RAX = else-patch
    pop %rcx                        # restore if-patch
    DPUSH %rax                      # push else-patch
    DPUSH $CF_ORIG                  # push tag
    mov %rcx, %rax
    call patch_forward              # patch IF's JZ to the code pointer
    ret

# ---------- BEGIN / UNTIL / AGAIN / WHILE / REPEAT ----------

# BEGIN ( C: -- dest )  IMMEDIATE, COMPILE_ONLY
# Mark loop start by pushing (the code pointer CF_DEST).
.balign 16
.global forth_begin
forth_begin:
    TAIL_FLOW
    mov %r13, tail_join(%rip)       # the branch back lands here
    DPUSH %r13                      # push the code pointer
    call rs_tag
    DPUSH %rcx                      # push tag
    ret

# UNTIL ( C: dest -- )  IMMEDIATE, COMPILE_ONLY
# Compile conditional backward branch to BEGIN.
.balign 16
.global forth_until
forth_until:
    mov $CF_DEST, %rax
    call cf_check_tag
    DROPN 1                         # drop tag
    push %r14                       # pop begin-addr
    DROPN 1
    call compile_test               # RAX = offset field
    call rs_back
    pop %rcx
    sub %rax, %rcx
    sub $4, %rcx                    # from the end of the field
    mov %ecx, (%rax)
    ret

# AGAIN ( C: dest -- )  IMMEDIATE, COMPILE_ONLY
# Compile unconditional backward branch to BEGIN.
.balign 16
.global forth_again
forth_again:
    mov $CF_DEST, %rax
    call cf_check_tag
    DROPN 1                         # drop tag
    DPOP %rax                       # pop begin-addr
    call rs_back
    call compile_branch_back
    ret

# WHILE ( C: dest -- orig dest )  IMMEDIATE, COMPILE_ONLY
# Compile conditional forward branch (exit test). Like IF inside a loop.
# The branch goes UNDER the loop's start, so the loop stays the innermost thing
# open: another WHILE can follow, and any of REPEAT, UNTIL and AGAIN can close
# it. REPEAT resolves one WHILE, and THEN or ELSE after the loop each other one.
.balign 16
.global forth_while
forth_while:
    # Verify BEGIN's tag is on top (peek, don't consume). cf_check_tag never
    # consumes either, so call it rather than inlining the compare -- inlining
    # is how WHILE alone kept reporting a stack underflow with no BEGIN open.
    mov $CF_DEST, %rax
    call cf_check_tag
    call compile_test               # RAX = while-patch
    mov (%r15), %rcx                # begin-addr
    sub $2*CELL, %r15
    mov %rcx, (%r15)                # the loop's start stays on top, with its tag
    mov %rax, 2*CELL(%r15)          # while-patch and its tag below it
    movq $CF_ORIG, CELL(%r15)
    ret

# REPEAT ( C: orig dest -- )  IMMEDIATE, COMPILE_ONLY
# Compile backward branch to BEGIN, patch WHILE's forward branch.
.balign 16
.global forth_repeat
forth_repeat:
    mov $CF_DEST, %rax              # check BEGIN's tag
    call cf_check_tag
    DROPN 1                         # drop tag
    DPOP %rcx                       # pop begin-addr
    mov $CF_ORIG, %rax              # check WHILE's tag
    call cf_check_tag
    DROPN 1                         # drop tag
    DPOP %rax                       # pop while-patch
    # An IF from before the loop has the same tag, and so has a WHILE left by an
    # earlier loop. Only a WHILE of this loop branches from after its start.
    cmp %rcx, %rax
    jb .Lcf_mismatch
    push %rax                       # save while-patch
    mov %rcx, %rax                  # RAX = begin-addr
    call rs_back
    call compile_branch_back        # JMP back to begin
    pop %rax                        # RAX = while-patch
    call patch_forward              # patch WHILE's JZ to the code pointer
    ret

# ---------- RECURSE ----------

# RECURSE ( -- )  IMMEDIATE, COMPILE_ONLY
# Compile a call to the current definition being compiled.
.balign 16
.global forth_recurse
forth_recurse:
    mov colon_code_len_addr(%rip), %rax
    mov -8(%rax), %rax              # RAX = code entry point (CodePtr field)
    call compile_call_tail
    ret

# ---------- CASE / OF / ENDOF / ENDCASE ----------
# All IMMEDIATE + COMPILE_ONLY.

# CASE ( -- 0 )  Push sentinel on compile-time stack.
.balign 16
.global forth_case
forth_case:
    DPUSH $0                        # sentinel value (unused — keeps the pair shape)
    DPUSH $CF_CASE                  # tag: ENDCASE stops here
    ret

# OF ( x1 x2 -- | x1 )  Compile what OVER = IF DROP does: the comparison and its
# branch are one (compile_test), and OVER and DROP are copies.
# Leaves forward reference on compile-time stack.
.balign 16
.global forth_of
forth_of:
    cmpq $0, wait_direct(%rip)
    jne 1f
    movq $0, depth_at(%rip)         # a program ran it, and may have a branch land here
1:  lea forth_over(%rip), %rax
    lea dict_over(%rip), %rdx
    call compile_ref
    lea forth_equal(%rip), %rax
    lea dict_equal(%rip), %rdx
    call compile_ref
    call compile_test               # RAX = patch address
    DPUSH %rax                      # for ENDOF
    DPUSH $CF_OF                    # tag: only ENDOF may consume this
    # Compile DROP (remove test value on match). It may wait for the next word
    lea forth_drop(%rip), %rax
    lea dict_drop(%rip), %rdx
    call compile_ref
    jmp wait_settle

# ENDOF ( -- )  Compile unconditional branch, patch OF's 0branch.
.balign 16
.global forth_endof
forth_endof:
    mov $CF_OF, %rax
    call cf_check_tag               # must be OUR arm's OF, not a previous
                                    #   arm's exit branch and not IF/DO/BEGIN
    push %rbx
    # Pop OF's patch address
    DROPN 1                         # drop tag
    DPOP %rbx                       # save of-patch
    # Compile branch (unconditional forward jump)
    call compile_branch             # RAX = branch patch address
    push %rax                       # save for pushing later
    # Patch OF's 0branch to here
    mov %rbx, %rax
    call patch_forward
    # Push branch's patch address for ENDCASE
    pop %rax
    DPUSH %rax
    DPUSH $CF_ENDOF                 # tag: only ENDCASE may consume this
    pop %rbx
    ret

# ENDCASE ( x -- )  Compile DROP, patch all ENDOF branches.
.balign 16
.global forth_endcase
forth_endcase:
    # Compile DROP (discard the selector for default path)
    push %rbx
    lea forth_drop(%rip), %rax
    lea dict_drop(%rip), %rdx
    call compile_word
    # Patch each arm's exit branch, stopping at this CASE's sentinel.
.Lendcase_loop:
    # Bound the scan by the definition's control-flow base: with no CASE to
    # close, walk off the compile-time stack and we'd patch whatever follows.
    mov colon_dsp(%rip), %rax
    cmp %rax, %r15
    jae .Lendcase_bad               # nothing left in this definition
    cmp $CF_CASE, %r14              # tag
    je .Lendcase_done
    cmp $CF_ENDOF, %r14
    jne .Lendcase_bad               # IF/DO/BEGIN left this — not ours to close
    DROPN 1                         # drop tag
    DPOP %rax                       # arm-exit branch address
    call patch_forward
    jmp .Lendcase_loop
.Lendcase_bad:
    pop %rbx                        # unwind our frame before the longjmp
    jmp .Lcf_mismatch
.Lendcase_done:
    DROPN 2                         # drop tag + sentinel
    pop %rbx
    ret

# ---------- PARSE ----------
# PARSE ( char "ccc<char>" -- c-addr u )
# Parse input delimited by char. Does NOT skip leading delimiters.
# Advances >IN past the delimiter (or to end of input).
.balign 16
.global forth_parse
forth_parse:
    push %rbx
    DPOP %rax                       # RAX = delimiter char

    # Load source context
    mov source_addr(%rip), %rsi     # RSI = buffer base
    mov source_len(%rip), %rcx      # RCX = total length
    mov to_in(%rip), %rdx           # RDX = current offset (>IN)

    # Start of parsed region
    lea (%rsi,%rdx), %rdi           # RDI = c-addr (start of string)
    mov %rdx, %rbx                  # save start offset

    # Scan for delimiter
.Lparse_scan:
    cmp %rcx, %rdx
    jge .Lparse_end                 # end of input
    cmpb %al, (%rsi,%rdx)
    je .Lparse_found
    inc %rdx
    jmp .Lparse_scan

.Lparse_found:
    # Delimiter found at rdx — advance >IN past it
    lea 1(%rdx), %rcx
    mov %rcx, to_in(%rip)
    jmp .Lparse_push

.Lparse_end:
    # End of input — >IN = source_len
    mov %rdx, to_in(%rip)

.Lparse_push:
    # Length = rdx - start
    sub %rbx, %rdx                  # RDX = string length
    DPUSH %rdi                      # push c-addr
    DPUSH %rdx                      # push u
    pop %rbx
    ret

# ---------- SOURCE-ID ----------
# SOURCE-ID ( -- n )
# Returns 0 for keyboard input, -1 for EVALUATE string.
.balign 16
.global forth_source_id
forth_source_id:
    SAVE_TOP
    mov source_id(%rip), %r14
    ret

# ---------- Data words: one stub, one record ----------
# A constant, a value, a created word and a deferred word all have the same code
# and differ in two cells of data, the word's record:
#
#   record+0   what the word pushes: the constant's number, the value, the
#              address of the body, or the action of a deferred word
#   record+8   the code it goes on to: a return, the code after does>, or
#              EXECUTE for a deferred word
#
#   xt-8:  .quad record                                          8 bytes
#   xt:    sub  $8, %r15                                         4
#          mov  %r14, (%r15)                                     3
#          mov  record(%rip), %r14                               7
#          jmp  *record+8(%rip)                                  6
#
# `to`, `is` and defer! write the first cell and (does>) the second, so none of
# them writes to code. The body of a created word is right behind the record.
#
# The record's address is at xt-8, in the code region, for whatever has only an xt
# or a header. Nothing assumes where the record is: data_stub_close is the one
# place that decides, and that is HERE.
.equ DATA_STUB, 20                  # bytes of code
.equ DATA_RECORD, 2*CELL

# data_stub_open — after build_header: room for the record's address and the
# stub. The code starts on a cell boundary, so the header's code pointer moves.
# Clobbers RAX, RCX, RDX.
data_stub_open:
    CHECK_CODE 2*CELL+DATA_STUB
    add $2*CELL-1, %r13
    and $~(CELL-1), %r13
    mov colon_code_len_addr(%rip), %rax
    mov %r13, -CELL(%rax)           # the header's CodePtr
    add $DATA_STUB, %r13
    ret

# data_stub_close — lay down the record at HERE and the stub, and finish the
# header. RAX = the record's first cell (a created word's is worked out here), RBX =
# its second, ECX = the type code. Leaves HERE behind the record.
# Clobbers RAX, RCX, RDX, RDI.
data_stub_close:
    push %rax
    push %rcx
    CHECK_DATA CELL+DATA_RECORD
    mov colon_code_len_addr(%rip), %rdx
    mov -CELL(%rdx), %rdi           # RDI = xt
    mov %r13, %rax
    sub %rdi, %rax
    mov %eax, (%rdx)                # CodeLen
    mov data_here(%rip), %rdx       # RDX = the record
    add $CELL-1, %rdx
    and $~(CELL-1), %rdx
    mov %rdx, -CELL(%rdi)
    lea -14(%rdx), %rax
    sub %rdi, %rax                  # from the end of the mov to the record
    movl $0x08EF8349, 0(%rdi)       # sub $8, %r15
    movl $0x4C37894D, 4(%rdi)       # mov %r14, (%r15)
    movw $0x358B, 8(%rdi)           # mov rel32(%rip), %r14
    mov %eax, 10(%rdi)
    movw $0x25FF, 14(%rdi)          # jmp *rel32(%rip)
    sub $DATA_STUB-14-CELL, %eax    # from the end of the jmp to its second cell
    mov %eax, 16(%rdi)
    pop %rcx
    pop %rax
    cmp $T_CREATE, %ecx
    jne 1f
    lea DATA_RECORD(%rdx), %rax     # the body
1:  mov %rax, (%rdx)
    mov %rbx, CELL(%rdx)
    add $DATA_RECORD, %rdx
    mov %rdx, data_here(%rip)
    # The type, then HIDDEN. HIDDEN goes last: it is what says the word is
    # unfinished if a Ctrl-C arrives here.
    movb %cl, 9(%r12)
    andb $~F_HIDDEN, 8(%r12)
    ret

# What a data word goes on to when there is nothing more to do.
.balign 16
data_stub_done:
    ret

# data_record — RAX = an xt, kept. Returns RDX = the record of the data word it
# belongs to, or 0 if it is any other code: the stub is what tells, by an
# instruction that reads the very address at xt-8.  Clobbers RCX.
data_record:
    xor %edx, %edx
    mov 7(%rax), %ecx
    and $0xFFFFFF, %ecx
    cmp $0x358B4C, %ecx             # mov rel32(%rip), %r14
    jne 1f
    movslq 10(%rax), %rcx
    lea 14(%rax,%rcx), %rcx
    cmp %rcx, -CELL(%rax)
    jne 1f
    mov %rcx, %rdx
1:  ret

# ---------- VALUE ----------
# VALUE ( x "name" -- )
# Create a named value: a data word whose first cell TO writes.
.balign 16
.global forth_value
forth_value:
    push %rbx
    push %rbp

    # Pop value from data stack BEFORE build_header
    DPOP %rax
    push %rax                       # save value

    call build_header
    jc .Lvalue_err

    call data_stub_open
    pop %rax                        # restore value
    lea data_stub_done(%rip), %rbx
    mov $T_VALUE, %ecx
    call data_stub_close

    pop %rbp
    pop %rbx
    ret

.Lvalue_err:
    pop %rax                        # restore saved value
    DPUSH %rax                      # push it back
    pop %rbp
    pop %rbx
    ret

# ---------- TO ----------
# TO ( x "name" -- ) IMMEDIATE
# Assign a new value to a VALUE word. In interpret mode, stores immediately.
# In compile mode, compiles code to store at runtime.
# The cell written is the first of the word's record, whose address is at xt-8.
.balign 16
.global forth_is
forth_is:
    movq $1, tois_mode(%rip)        # is: defers only
    jmp .Ltois_body
.balign 16
.global forth_to
forth_to:
    movq $0, tois_mode(%rip)        # to: values or defers
.Ltois_body:
    push %rbx
    call forth_parse_word           # ( -- c-addr u )

    # A local in scope beats a VALUE of the same name, exactly as it does when
    # read -- `to x` must not store into a global x that the local is shadowing.
    # `is` is excluded: it targets deferred words, and a local is not one.
    cmpq $0, state(%rip)
    je .Lto_not_local
    cmpq $0, locals_count(%rip)
    je .Lto_not_local
    call locals_lookup              # RAX = index, or -1; args left on the stack
    cmp $-1, %rax
    je .Lto_not_local
    # It IS a local. `is` targets deferred words and a local is not one -- but
    # falling through would find the SHADOWED global and write that instead,
    # silently, which is the same shape of bug as does> reading a dead frame.
    cmpq $0, tois_mode(%rip)
    jne .Lto_is_local
    DROPN 2                         # drop the name
    pop %rbx
    call compile_local_store
    jmp wait_settle
.Lto_is_local:
    mov %r14, err_token_len(%rip)
    mov (%r15), %rax
    mov %rax, err_token_addr(%rip)
    DROPN 2
    lea msg_is_local(%rip), %rax
    mov %rax, err_pfx_addr(%rip)
    movq $msg_is_local_len, err_pfx_len(%rip)
    jmp .Lcf_abort
.Lto_not_local:

    # Stash the name for the type-error message (find consumes it)
    mov (%r15), %rax
    mov %rax, tois_name(%rip)
    mov %r14, tois_name_len(%rip)
    call forth_find                 # ( c-addr u -- xt flag | c-addr u 0 )
    test %r14, %r14                 # flag
    jz .Lto_not_found
    DROPN 1                         # drop flag
    DPOP %rax                       # xt

    # Type check (Flags2 of the entry FIND matched). A store into an untyped
    # word would silently corrupt its compiled code.
    mov found_entry(%rip), %rcx
    movzbl 9(%rcx), %ecx
    and $F2_TYPE_MASK, %ecx
    cmp $T_DEFER, %ecx
    je .Lto_target_ok
    cmpq $0, tois_mode(%rip)
    jne .Lto_type_err               # is: defers only
    cmp $T_VALUE, %ecx
    jne .Lto_type_err               # to: values or defers
.Lto_target_ok:

    mov -CELL(%rax), %rbx           # RBX = the word's cell

    # Check STATE
    cmpq $0, state(%rip)
    jne .Lto_compile

    # Interpret mode: pop x from stack, store to value address
    DPOP %rax                       # x
    mov %rax, (%rbx)
    movq $1, assign_flag(%rip)      # signal a direct TO/IS so the session log
    pop %rbx                        #   can persist this line (read via (assign?))
    ret

.Lto_compile:
    # Compile mode: what `cell !` would compile, the cell's address known
    mov %rbx, %rax
    cmpq $0, optimize(%rip)
    je .Lto_plain
    mov $WAIT_ADDRESS, %ecx
    call wait_push
    lea dict_store(%rip), %rdx
    lea forth_store(%rip), %rax
    call compile_ref
    pop %rbx
    jmp wait_settle
.Lto_plain:                         # LITERAL(addr) + CALL(forth_store)
    call compile_literal_imm        # compile addr as an immediate
    lea forth_store(%rip), %rax
    call compile_call_tail          # compile call to !
    pop %rbx
    ret

.Lto_type_err:
    mov tois_name(%rip), %rsi
    mov tois_name_len(%rip), %rdx
    call platform_write             # the offending name
    cmpq $0, tois_mode(%rip)
    je .Lto_err_to
    lea msg_not_defer(%rip), %rsi
    mov $msg_not_defer_len, %rdx
    jmp .Lto_err_say
.Lto_err_to:
    lea msg_not_value(%rip), %rsi
    mov $msg_not_value_len, %rdx
.Lto_err_say:
    call platform_write
    pop %rbx
    jmp forth_abort

.Lto_not_found:
    # Word not found — set error token and abort
    DROPN 1                         # drop 0 flag
    test %r14, %r14                 # u
    jz .Lto_type_err                # no name on the line: the message says more
    mov %r14, err_token_len(%rip)
    mov (%r15), %rax                # c-addr
    mov %rax, err_token_addr(%rip)
    DROPN 2
    pop %rbx
    jmp .Lcf_abort

# ---------- (assign?) ----------
# (assign?) ( -- flag )  Read and clear the one-shot "a direct TO/IS happened"
# flag. The session capture (capture-line) uses it to persist an assignment line
# that defined no new word; (capture-reset) clears a stale flag from an errored
# line. Set only by forth_to's interpret-mode store (not the compiled path).
.balign 16
.global forth_assign_query
forth_assign_query:
    mov assign_flag(%rip), %rax
    movq $0, assign_flag(%rip)
    DPUSH %rax
    ret

# ---------- DEFER ----------
# DEFER ( "name" -- )  Create a deferred (vectored) word. Executing it runs the
# xt in the first cell of its record, the cell VALUE keeps its number in; set
# that xt with IS. It is a data word that goes on to EXECUTE: it pushes the xt
# and jumps, so the action runs in this word's place, with the caller's return
# address on top, exactly as a reference compiled in place runs it
# (compile_defer_ref). R> DROP in an action then means the same thing whichever
# way it was reached.
#
# The cell starts out pointing at a few instructions compiled behind the stub,
# which push this word's own header and report "<name>: uninitialized deferred
# word"; once IS has overwritten the cell nothing reaches them.
.balign 16
.global forth_defer
forth_defer:
    push %rbx
    push %rbp

    call build_header
    jc .Ldefer_err

    call data_stub_open
    push %r13                           # the first action: what comes next
    mov %r12, %rax                      # this word's header (nt)
    call compile_literal_imm
    lea forth_undef_defer(%rip), %rax
    call compile_call                   # never returns
    pop %rax
    lea forth_execute(%rip), %rbx
    mov $T_DEFER, %ecx
    call data_stub_close

    pop %rbp
    pop %rbx
    ret

.Ldefer_err:
    pop %rbp
    pop %rbx
    ret

# Uninitialized-defer trap ( nt -- ): print "<name>: uninitialized deferred
# word" and abort. Reached only from the code DEFER compiles behind the stub; nt
# is the deferred word's own header, pushed there.
.balign 16
.global forth_undef_defer
forth_undef_defer:
    DPOP %rax                           # nt
    lea 10(%rax), %rsi                  # name text
    movzbl 8(%rax), %edx
    and $F_LENMASK, %edx                # name length
    call platform_write
    lea msg_undef_defer(%rip), %rsi
    mov $msg_undef_defer_len, %rdx
    call platform_write
    jmp forth_abort

# defer! ( xt2 xt1 -- )  set the action of the deferred word xt1 to xt2. Standard
# Forth 2012. Like IS it refuses anything else, which has no such cell. An xt has
# no way back to its header, so this looks for what only a deferred word has: a
# record that goes on to EXECUTE.
.balign 16
.global forth_defer_store
forth_defer_store:
    NEED 1
    mov %r14, %rax                      # xt1
    call data_record
    test %rdx, %rdx
    jz .Lds_type_err
    lea forth_execute(%rip), %rcx
    cmp %rcx, CELL(%rdx)
    jne .Lds_type_err
    mov (%r15), %rcx                    # xt2
    DROPN 2
    mov %rcx, (%rdx)
    ret
.Lds_type_err:
    lea msg_defer_store(%rip), %rsi
    mov $msg_defer_store_len, %rdx
    call platform_write
    jmp forth_abort

# defer@ ( xt1 -- xt2 )  fetch a deferred word's current action, the cell IS
# writes. Standard Forth 2012. Like defer! it refuses anything else, and tells a
# deferred word the same way: a record that goes on to EXECUTE.
.balign 16
.global forth_defer_fetch
forth_defer_fetch:
    NEED 1
    mov %r14, %rax                      # xt1
    call data_record
    test %rdx, %rdx
    jz .Ldf_type_err
    lea forth_execute(%rip), %rcx
    cmp %rcx, CELL(%rdx)
    jne .Ldf_type_err
    mov (%rdx), %r14
    ret
.Ldf_type_err:
    lea msg_defer_fetch(%rip), %rsi
    mov $msg_defer_fetch_len, %rdx
    call platform_write
    jmp forth_abort

# ---------- :NONAME ----------
# :NONAME ( -- xt )
# Begin an anonymous colon definition. Builds a REAL dictionary header — with
# an empty (unfindable) name and Flags2 type T_NONAME — so the body carries
# the same source metadata as a named word: SEE can show a defer's :noname
# action and the capture log can replay it. Pushes the xt (the code area, exactly
# what the header's CodePtr points to); ; finishes it like a named word.
.balign 16
.global forth_noname
forth_noname:
    push %rbx
    push %rbp

    call build_header_anon          # fails only if a definition is still open
    jc .Lnoname_done                # ...in which case touch nothing

    # Tag Flags2: anonymous definition (LATEST = new entry)
    movb $T_NONAME, 9(%r12)

    # Push xt (the code pointer = code area)
    DPUSH %r13

    call tail_reset
    # Save DSP AFTER pushing xt (so ; sees balanced stack)
    mov %r15, colon_dsp(%rip)

    # Enter compile mode
    movq $-1, state(%rip)

.Lnoname_done:
    pop %rbp
    pop %rbx
    ret

# ---------- ?DO ----------
# ?DO ( limit index -- ) (R: -- x1 x2)  IMMEDIATE, COMPILE_ONLY
# Skips the loop body if limit == index. In BasicForth this is the SAME code
# DO emits — both zero-trip on equal bounds; ?DO is kept as the standard,
# portable spelling.
.balign 16
.global forth_question_do
forth_question_do:
    jmp forth_do

# ---------- WORDS ----------
# WORDS ( -- )
# Print all words in the dictionary, walking from LATEST to end.
.balign 16
.global forth_words
forth_words:
    push %rbx
    push %rbp
    mov %r12, %rbx                  # RBX = current entry (start at LATEST)

.Lwords_loop:
    test %rbx, %rbx
    jz .Lwords_done                 # NULL link = end of dictionary

    # Extract name length from flags byte (offset 8 from entry)
    movzbl 8(%rbx), %eax            # flags+len byte
    and $F_LENMASK, %eax            # mask to get length
    jz .Lwords_next                 # empty name (:NONAME entry) — skip
    mov %rax, %rbp                  # RBP = name length

    # Name starts at offset 10
    lea 10(%rbx), %rsi              # RSI = name address
    mov %rbp, %rdx                  # RDX = name length
    call platform_write

    # Print space
    sub $16, %rsp
    movb $' ', (%rsp)
    lea (%rsp), %rsi
    mov $1, %rdx
    call platform_write
    add $16, %rsp

.Lwords_next:
    # Follow link to next entry
    mov (%rbx), %rbx
    jmp .Lwords_loop

.Lwords_done:
    pop %rbp
    pop %rbx
    ret

# ---------- KEY? ----------
# KEY? ( -- flag )
# Non-blocking check if input is available. Returns -1 if key ready, 0 if not.
.balign 16
.global forth_key_q
forth_key_q:
    call platform_raw_mode          # lazily enter raw mode on first interactive input
    call platform_key_ready         # RDI = count (>0 if ready)
    test %edi, %edi
    jz .Lkq_no
    mov $-1, %rax                   # TRUE
    jmp .Lkq_push
.Lkq_no:
    xor %eax, %eax                  # FALSE
.Lkq_push:
    DPUSH %rax
    ret

# ---------- MS ----------
# MS ( u -- )
# Pause for u milliseconds.
.balign 16
.global forth_ms
forth_ms:
    DPOP %rdi                       # pop milliseconds
    call platform_ms
    ret

# ---------- PAGE ----------
# PAGE ( -- )
# Clear the screen and move cursor to home position.
.balign 16
.global forth_page
forth_page:
    call platform_page
    ret

# ---------- AT-XY ----------
# AT-XY ( u1 u2 -- )
# Move cursor. u1=column, u2=row (both 0-based per ANS standard).
.balign 16
.global forth_at_xy
forth_at_xy:
    mov %r14, %rsi                  # u2 = row (top)
    mov (%r15), %rdi                # u1 = col (second)
    DROPN 2
    call platform_at_xy
    ret

# ---------- (ATTR!) ----------
# (attr!) ( n -- )
# Semantic text-attribute request: 0-15 = foreground color (VGA/QBasic
# palette), 16 = bold, 17 = reverse, 18 = reset, 19 = italic, 20-35 = background
# color. The platform layer maps the code (ANSI SGR on Linux) and emits nothing
# when stdout is not a terminal. User-facing words COLOR / BACKGROUND / BOLD /
# REVERSE / NORMAL / ITALIC are defined in core.fs.
.balign 16
.global forth_text_attr
forth_text_attr:
    DPOP %rdi                       # pop attribute code
    call platform_text_attr
    ret

# ---------- SCREEN-WIDTH ----------
# SCREEN-WIDTH ( -- u )
.balign 16
.global forth_screen_w
forth_screen_w:
    call platform_screen_width      # RAX = columns
    DPUSH %rax
    ret

# ---------- SCREEN-HEIGHT ----------
# SCREEN-HEIGHT ( -- u )
.balign 16
.global forth_screen_h
forth_screen_h:
    call platform_screen_height     # RAX = rows
    DPUSH %rax
    ret

# ---------- INCLUDE ----------
# INCLUDE ( "filename" -- )
# Parse the next word from input and load it as a Forth source file.
# Convenience wrapper: INCLUDE foo.fs  is equivalent to  s" foo.fs" included
.balign 16
.global forth_include
forth_include:
    call forth_parse_word           # ( -- c-addr u )
    call forth_included             # ( c-addr u -- )
    ret

# ---------- Command-line arguments (Tier 3) ----------
# ARGC and ARGV are variables (mirroring gforth): they push the address of the
# mutable count/base cells, so `argc @` and `argv @` work. arg_base is a char**
# into the OS argv vector; SHIFT-ARGS / NEXT-ARG consume from the front.

# ARGC ( -- a-addr ) — address of the argument-count cell.
.balign 16
.global forth_argc
forth_argc:
    lea arg_count(%rip), %rax
    DPUSH %rax
    ret

# ARGV ( -- a-addr ) — address of the argv-base cell (a-addr @ -> char**).
.balign 16
.global forth_argv
forth_argv:
    lea arg_base(%rip), %rax
    DPUSH %rax
    ret

# ARG ( u -- c-addr u ) — the uth argument as a string; ( 0 0 ) if out of range.
.balign 16
.global forth_arg
forth_arg:
    NEED 1
    mov %r14, %rcx                  # rcx = u (index)
    mov arg_count(%rip), %rax
    cmp %rax, %rcx
    jae .Larg_oob                   # u >= count (unsigned) -> out of range
    mov arg_base(%rip), %rdx        # char** base
    mov (%rdx,%rcx,8), %rsi         # char* = base[u]
    xor %rcx, %rcx                  # strlen
.Larg_strlen:
    cmpb $0, (%rsi,%rcx)
    je .Larg_done
    inc %rcx
    jmp .Larg_strlen
.Larg_done:
    mov %rsi, %r14                  # replace u with c-addr
    DPUSH %rcx                      # push len
    ret
.Larg_oob:
    xor %r14d, %r14d                # c-addr = 0
    DPUSH $0                        # len = 0
    ret

# SHIFT-ARGS ( -- ) — delete arg[1], shifting the rest left and decrementing
# argc. O(1): copy arg[0] forward into slot 1, then advance the base by a cell
# (keeps arg[0] = program name). No-op when there is no arg[1] (count < 2).
.balign 16
.global forth_shift_args
forth_shift_args:
    mov arg_count(%rip), %rax
    cmp $2, %rax
    jb .Lshift_done
    mov arg_base(%rip), %rdx
    mov (%rdx), %rcx                # base[0] (program name)
    mov %rcx, CELL(%rdx)            # base[1] = base[0]
    add $CELL, %rdx                 # base += 1
    mov %rdx, arg_base(%rip)
    decq arg_count(%rip)
.Lshift_done:
    ret

# NEXT-ARG ( -- c-addr u ) — return arg[1] and consume it via SHIFT-ARGS;
# ( 0 0 ) when no argument remains.
.balign 16
.global forth_next_arg
forth_next_arg:
    mov arg_count(%rip), %rax
    cmp $2, %rax
    jb .Lnext_empty                 # no arg[1]
    mov arg_base(%rip), %rdx
    mov CELL(%rdx), %rsi            # char* = base[1]
    xor %rcx, %rcx                  # strlen
.Lnext_strlen:
    cmpb $0, (%rsi,%rcx)
    je .Lnext_got
    inc %rcx
    jmp .Lnext_strlen
.Lnext_got:
    DPUSH %rsi                      # push c-addr
    DPUSH %rcx                      # push len
    call forth_shift_args           # consume arg[1]
    ret
.Lnext_empty:
    DPUSH $0                        # c-addr = 0
    DPUSH $0                        # len = 0
    ret

# BYE-CODE ( n -- ) — exit with status n, silent (no "Goodbye!" banner) so a
# utility's output is not corrupted.
.balign 16
.global forth_bye_code
forth_bye_code:
    DPOP %rdi                       # status = TOS
    jmp platform_exit

# ---------- WRITE-FILE ----------
# WRITE-FILE ( c-addr u fileid -- ior )
# Write u bytes at c-addr to the file descriptor fileid. Returns ior: 0 on
# success, else the positive errno. Loops over write() until ALL u bytes are
# written (a short write is not success), so a partial write can never silently
# truncate output. fileid is a raw OS fd (stdin/stdout/stderr = 0/1/2).
.balign 16
.global forth_write_file
forth_write_file:
    push %rbx                       # callee-saved: loop state across the syscall
    push %rbp
    NEED 3
    push %r14                       # [RSP] = fd
    mov (%r15), %rbp                # remaining = u
    mov CELL(%r15), %rbx            # ptr = c-addr
    add $2*CELL, %r15               # two off, and the ior replaces the third
.Lwf_loop:
    test %rbp, %rbp
    jz .Lwf_ok                      # all bytes written
    mov (%rsp), %rdi                # fd
    mov %rbx, %rsi                  # ptr
    mov %rbp, %rdx                  # remaining
    call platform_write_fd          # RAX = bytes written or -errno
    test %rax, %rax
    js .Lwf_err                     # negative → error
    jz .Lwf_zero                    # 0 bytes and no error → avoid spinning
    add %rax, %rbx                  # ptr += n
    sub %rax, %rbp                  # remaining -= n
    jmp .Lwf_loop
.Lwf_ok:
    xor %r14d, %r14d                # ior = 0 (success)
    jmp .Lwf_ret
.Lwf_zero:
    movq $5, %r14                   # ior = EIO (5): made no progress
    jmp .Lwf_ret
.Lwf_err:
    neg %rax                        # ior = errno (positive)
    mov %rax, %r14
.Lwf_ret:
    pop %rcx                        # the fd
    pop %rbp
    pop %rbx
    ret

# ---------- File access (Phase 4) ----------
# fileid is a raw OS file descriptor; ior is 0 on success, else positive errno.

# OPEN-FILE   ( c-addr u fam -- fileid ior )  open an existing file
# CREATE-FILE ( c-addr u fam -- fileid ior )  create/truncate (mode 0666)
# fam is the access method from R/O (0), W/O (1) or R/W (2).
.balign 16
.global forth_open_file
forth_open_file:
    NEED 3
    mov %r14, %r8                   # fam (abstract: R/O=0 W/O=1 R/W=2; the
                                    #   platform layer maps it to OS flags)
    mov (%r15), %rdx                # u (path length)
    mov CELL(%r15), %rsi            # c-addr (path)
    add $CELL, %r15                 # pop fam → ( c-addr u )
    call platform_open_file_mode    # RAX = fd or -errno
    jmp .Lopen_result
.balign 16
.global forth_create_file
forth_create_file:
    NEED 3
    mov %r14, %r8                   # fam (platform adds O_CREAT|O_TRUNC, mode 0666)
    mov (%r15), %rdx                # u (path length)
    mov CELL(%r15), %rsi            # c-addr (path)
    add $CELL, %r15                 # pop fam → ( c-addr u )
    call platform_create_file       # RAX = fd or -errno
.Lopen_result:
    test %rax, %rax
    js .Lopen_err
    mov %rax, (%r15)                # fileid = fd (overwrite c-addr slot)
    xor %r14d, %r14d                # ior = 0
    ret
.Lopen_err:
    movq $0, (%r15)                 # fileid = 0
    neg %rax
    mov %rax, %r14                  # ior = errno
    ret

# CLOSE-FILE ( fileid -- ior )
.balign 16
.global forth_close_file
forth_close_file:
    NEED 1
    mov %r14, %rdi                  # fileid
    call platform_close_file        # RAX = 0 or -errno
    test %rax, %rax
    js .Lclose_err
    xor %r14d, %r14d                # ior = 0
    ret
.Lclose_err:
    neg %rax
    mov %rax, %r14                  # ior = errno
    ret

# READ-FILE ( c-addr u1 fileid -- u2 ior )  read up to u1 bytes; u2 = actual
.balign 16
.global forth_read_file
forth_read_file:
    NEED 3
    mov %r14, %rdi                  # fileid
    mov (%r15), %rdx                # u1 (count)
    mov CELL(%r15), %rsi            # c-addr (buffer)
    add $CELL, %r15                 # pop fileid → ( c-addr u1 )
    call platform_read_file         # RAX = bytes read or -errno
    test %rax, %rax
    js .Lread_err
    mov %rax, (%r15)                # u2 = bytes (overwrite c-addr slot)
    xor %r14d, %r14d                # ior = 0
    ret
.Lread_err:
    movq $0, (%r15)                 # u2 = 0
    neg %rax
    mov %rax, %r14                  # ior = errno
    ret

# (getdents) ( fileid buf count -- n )  read directory entries into buf.
# n = bytes filled, 0 at end of directory, or a negative errno. The dirent
# records are parsed in core.fs; this is just the raw syscall.
.balign 16
.global forth_getdents
forth_getdents:
    NEED 3
    mov %r14, %rdx                  # count
    mov (%r15), %rsi                # buf
    mov CELL(%r15), %rdi            # fileid (fd)
    add $2*CELL, %r15               # two off, and n replaces the third
    call platform_getdents          # RAX = bytes or -errno
    mov %rax, %r14
    ret

# chdir ( c-addr u -- ior )  change the CWD to the path; ior 0 = ok, else -errno.
# The path is copied to a scratch buffer and NUL-terminated for the syscall.
.balign 16
.global forth_chdir
forth_chdir:
    NEED 2
    mov %r14, %rdx                  # u (length)
    mov (%r15), %rsi                # c-addr
    add $CELL, %r15                 # one off, and the ior replaces the other
    cmp $ABS_PATH_MAX, %rdx
    jae .Lchdir_toolong             # no room for path + NUL
    lea chdir_buf(%rip), %rdi
    push %rdi                       # save buffer start across the copy
    mov %rdx, %rcx
    cld
    rep movsb                       # copy path bytes (RDI advances to the end)
    movb $0, (%rdi)                 # NUL-terminate
    pop %rdi                        # RDI = buffer start
    call platform_chdir             # RAX = 0 or -errno
    mov %rax, %r14                  # ior
    ret
.Lchdir_toolong:
    movq $-36, %r14                 # -ENAMETOOLONG
    ret

# (exec?) ( c-addr u -- flag )  true if the path names a file this process can
# execute. Backs NEEDS-CMD's PATH walk, which asks this once per PATH element
# and wants a plain yes/no: every failure (absent, not executable, a directory,
# a dangling symlink) means the same thing to a search — keep looking. A path
# too long for the buffer answers false for the same reason; there is nothing
# runnable at a name we cannot even form.
.balign 16
.global forth_exec_q
forth_exec_q:
    NEED 2
    mov %r14, %rdx                  # u (length)
    mov (%r15), %rsi                # c-addr
    add $CELL, %r15                 # one off, and the flag replaces the other
    cmp $ABS_PATH_MAX, %rdx
    jae .Lexecq_no                  # no room for path + NUL
    lea access_buf(%rip), %rdi
    push %rdi                       # save buffer start across the copy
    mov %rdx, %rcx
    cld
    rep movsb                       # RDI advances to the end
    movb $0, (%rdi)                 # NUL-terminate
    pop %rdi                        # RDI = buffer start
    call platform_exec_q            # RAX = 0 if executable
    test %rax, %rax
    jnz .Lexecq_no
    movq $-1, %r14                  # true
    ret
.Lexecq_no:
    xor %r14d, %r14d                # false
    ret

# (startup-dir) ( -- c-addr u )  absolute directory BasicForth was launched in
# (u = 0 if getcwd failed at boot). Backs bare `cd` and session.fs pinning.
.balign 16
.global forth_startup_dir
forth_startup_dir:
    lea startup_dir(%rip), %rax
    DPUSH %rax                      # c-addr
    mov startup_dir_len(%rip), %rax
    DPUSH %rax                      # u
    ret

# (cwd) ( -- c-addr u )  the current working directory, freshly read via getcwd
# into a static buffer (u = 0 if getcwd fails). Backs `pwd`.
.balign 16
.global forth_cwd
forth_cwd:
    lea cwd_buf(%rip), %rdi
    mov $ABS_PATH_MAX, %rsi
    call platform_getcwd            # RAX = bytes incl NUL, or -errno
    test %rax, %rax
    jg .Lcwd_ok
    xor %eax, %eax                  # failure -> length 0
    jmp .Lcwd_push
.Lcwd_ok:
    dec %rax                        # drop the trailing NUL
.Lcwd_push:
    lea cwd_buf(%rip), %rcx
    DPUSH %rcx                      # c-addr
    DPUSH %rax                      # u
    ret

# (home-dir) ( -- c-addr u )  the HOME environment value and length (0 0 if HOME
# is unset). Backs `cd ~`.
.balign 16
.global forth_home_dir
forth_home_dir:
    mov home_ptr(%rip), %rax
    DPUSH %rax                      # c-addr
    mov home_len(%rip), %rax
    DPUSH %rax                      # u
    ret

# (docs-path) ( -- c-addr u )  the BASICFORTH_DOCS value and length (0 0 unset).
.balign 16
.global forth_docs_path
forth_docs_path:
    mov basicforth_docs(%rip), %rax
    DPUSH %rax                      # c-addr
    mov basicforth_docs_len(%rip), %rax
    DPUSH %rax                      # u
    ret

# (forth-path) ( -- c-addr u )  the BASICFORTH_PATH value and length (0 0 unset).
# The interpreter's own search path, which is NOT the same as getenv of that
# name: an installed binary derives it, so the environment can be empty while
# the path is set. Anything resolving a file must ask here, not the environment.
.balign 16
.global forth_forth_path
forth_forth_path:
    mov basicforth_path(%rip), %rax
    DPUSH %rax                      # c-addr
    mov basicforth_path_len(%rip), %rax
    DPUSH %rax                      # u
    ret

# (forth-path!) ( c-addr u -- )  replace the search path for the rest of the
# session. The string is NOT copied: the caller owns storage that must outlive
# the session (the dictionary does; PAD does not).
.balign 16
.global forth_forth_path_store
forth_forth_path_store:
    NEED 2
    mov %r14, basicforth_path_len(%rip) # u
    mov (%r15), %rax                # c-addr
    mov %rax, basicforth_path(%rip)
    DROPN 2
    ret

# (docs-path!) ( c-addr u -- )  as above, for the help/tutorial search path.
.balign 16
.global forth_docs_path_store
forth_docs_path_store:
    NEED 2
    mov %r14, basicforth_docs_len(%rip) # u
    mov (%r15), %rax                # c-addr
    mov %rax, basicforth_docs(%rip)
    DROPN 2
    ret

# FILE-SIZE ( fileid -- ud ior )  file size as a double cell, via fstat
.balign 16
.global forth_file_size
forth_file_size:
    NEED 1
    mov %r14, %rdi                  # fileid
    call platform_fstat             # RAX = size or -errno
    test %rax, %rax
    js .Lfsize_err
    mov %rax, %r14                  # ud-lo = size (overwrite fileid)
    DPUSH $0                        # ud-hi = 0
    DPUSH $0                        # ior = 0
    ret
.Lfsize_err:
    neg %rax                        # errno
    mov %rax, %rcx
    xor %r14d, %r14d                # ud-lo = 0
    DPUSH $0                        # ud-hi = 0
    DPUSH %rcx                      # ior = errno
    ret

# RENAME-FILE ( c-addr1 u1 c-addr2 u2 -- ior )  rename file1 → file2 (atomic).
.balign 16
.global forth_rename_file
forth_rename_file:
    NEED 4
    mov 2*CELL(%r15), %rdi          # c-addr1 (old)
    mov CELL(%r15), %rsi            # u1
    mov (%r15), %rdx                # c-addr2 (new)
    mov %r14, %rcx                  # u2
    add $3*CELL, %r15               # three off, and the ior replaces the fourth
    call platform_rename            # RAX = 0 or -errno
    test %rax, %rax
    js .Lrename_err
    xor %r14d, %r14d                # ior = 0
    ret
.Lrename_err:
    neg %rax
    mov %rax, %r14                  # ior = errno
    ret

# DELETE-FILE ( c-addr u -- ior )  remove the named file.
.balign 16
.global forth_delete_file
forth_delete_file:
    NEED 2
    mov (%r15), %rdi                # c-addr
    DPOP %rsi                       # u
    call platform_delete            # RAX = 0 or -errno
    neg %rax
    mov %rax, %r14                  # ior = 0 or errno
    ret

# REPOSITION-FILE ( ud fileid -- ior )  the next read or write starts at byte ud.
# The platform takes a signed 64-bit offset, so a ud with a high cell can name
# no position: EINVAL, the answer lseek itself gives for a negative offset.
.balign 16
.global forth_reposition_file
forth_reposition_file:
    NEED 3
    mov %r14, %rdi                  # fileid
    mov (%r15), %rax                # ud-hi
    mov CELL(%r15), %rsi            # ud-lo
    add $2*CELL, %r15               # two off, and the ior replaces the third
    test %rax, %rax
    jnz .Lrepos_range
    call platform_seek              # RAX = new offset or -errno
    test %rax, %rax
    js .Lrepos_err
    xor %r14d, %r14d                # ior = 0
    ret
.Lrepos_err:
    neg %rax
    mov %rax, %r14                  # ior = errno
    ret
.Lrepos_range:
    movq $22, %r14                  # ior = EINVAL
    ret

# GETENV ( c-addr u -- c-addr2 u2 )  the environment value named by c-addr/u.
# Length 0 means there is nothing to use; the ADDRESS then says which kind of
# nothing — 0 for unset, a real pointer for a variable set to the empty string.
# The result points into the process environment, not at a copy, so do not
# write through it and do not free it. Same depth in as out, so the name's
# cells are simply overwritten.
.balign 16
.global forth_getenv
forth_getenv:
    NEED 2
    mov (%r15), %rdi                # c-addr (name)
    mov %r14, %rsi                  # u
    call platform_getenv            # RAX = value, RDX = length (0 0 unset)
    mov %rax, (%r15)
    mov %rdx, %r14
    ret

# entropy ( -- x ior )  one 64-bit value from the kernel's CSPRNG. ior is 0 on
# success; non-zero means x is meaningless, not that x is a bad number. The
# failure value cannot be folded into x: 0 is a legal random value, so a caller
# could not tell "unlucky" from "broken".
.balign 16
.global forth_entropy
forth_entropy:
    call platform_random            # RAX = value, RDX = ior
    DPUSH %rax                      # x
    DPUSH %rdx                      # ior on top
    ret

# (system) ( c-addr u -- status )  run a shell command via /bin/sh -c, blocking
# until it finishes; status is the child's exit code (0-255), or -1 on a
# fork/exec failure. The string is copied to a private NUL-terminated buffer
# (clamped to SYS_CMD_MAX-1). The foundation under `edit`'s external-editor
# spawn and any future `sh`/`!` words.
.equ SYS_CMD_MAX, 4096
.balign 16
.global forth_system
forth_system:
    NEED 2
    mov %r14, %rcx                  # u
    mov (%r15), %rsi                # c-addr (src)
    add $CELL, %r15                 # one off, and the status replaces the other
    cmp $SYS_CMD_MAX-1, %rcx
    jbe .Lsys_len_ok
    mov $SYS_CMD_MAX-1, %rcx
.Lsys_len_ok:
    lea sys_cmd_buf(%rip), %rdi
    mov %rcx, %rdx                 # remember length for the NUL terminator
    cld
    rep movsb
    lea sys_cmd_buf(%rip), %rdi
    movb $0, (%rdi,%rdx)           # NUL-terminate
    call platform_system           # RDI = buf → RAX = status
    mov %rax, %r14
    ret

# (popen) ( c-addr u fam -- fd|-errno )  spawn a shell command with a pipe
# over its stdout (fam=r/o: read what it prints) or stdin (fam=w/o: write
# what it reads); returns the fd of our end, a plain fileid that read-file/
# read-line/write-file accept unchanged, or a negative errno. The command is
# copied to the (system) NUL buffer. Close with (pclose), never close-file.
.balign 16
.global forth_popen
forth_popen:
    push %rbx
    NEED 3
    mov %r14, %rbx                  # fam
    mov (%r15), %rcx               # u
    mov CELL(%r15), %rsi           # c-addr (src)
    add $2*CELL, %r15               # two off, and the result replaces the third
    cmp $SYS_CMD_MAX-1, %rcx
    jbe .Lpopen_len_ok
    mov $SYS_CMD_MAX-1, %rcx
.Lpopen_len_ok:
    lea sys_cmd_buf(%rip), %rdi
    mov %rcx, %rdx                 # remember length for the NUL terminator
    cld
    rep movsb
    lea sys_cmd_buf(%rip), %rdi
    movb $0, (%rdi,%rdx)           # NUL-terminate
    mov %rbx, %rsi                 # fam
    call platform_popen            # → RAX = fd or -errno
    mov %rax, %r14
    pop %rbx
    ret

# (pclose) ( fd -- status|-errno )  close a (popen) fd and reap the child;
# returns the child's exit status (0-255) or a negative errno.
.balign 16
.global forth_pclose
forth_pclose:
    NEED 1
    mov %r14, %rdi
    call platform_pclose
    mov %rax, %r14
    jmp break_check

# (tty?) ( -- f )  true when stdin is a terminal. Gates the dirty-guard prompt:
# an interactive session asks before discarding unsaved work; pipes and scripts
# never do.
.balign 16
.global forth_tty
forth_tty:
    xor %edi, %edi                 # fd 0 = stdin
    call platform_isatty           # RAX = 1 tty / 0 not
    DPUSH %rax
    ret

# (otty?) ( -- f )  true when stdout is a terminal. Gates output shaping (the
# pager's markdown rendering): a piped/redirected stdout must receive the
# file's bytes unchanged even when stdin is interactive — and vice versa.
.balign 16
.global forth_otty
forth_otty:
    mov $1, %edi                   # fd 1 = stdout
    call platform_isatty           # RAX = 1 tty / 0 not
    DPUSH %rax
    ret

# ---------- Heap primitives (Phase 4) ----------
# Thin wrappers over the anonymous-mmap platform calls. The ANS MEMORY words
# ALLOCATE/FREE/RESIZE are built on these in core.fs; sign handling and the
# length-header bookkeeping live there.

# (mmap-anon) ( size -- addr )  addr is page-aligned, or a negative errno.
.balign 16
.global forth_mmap_anon
forth_mmap_anon:
    NEED 1
    mov %r14, %rdi                  # size
    call platform_mmap_anon         # RAX = addr or -errno
    mov %rax, %r14
    ret

# (munmap) ( addr size -- n )  n = 0 on success, or a negative errno.
.balign 16
.global forth_munmap
forth_munmap:
    NEED 2
    mov %r14, %rsi                  # size
    mov (%r15), %rdi                # addr
    add $CELL, %r15                 # one off, and n replaces the other
    call platform_munmap            # RAX = 0 or -errno
    mov %rax, %r14
    ret

# ---------- Session hook registration (Phase 4) ----------
# (hook!) ( xt id -- )  register a session hook word by id: 0=session-boot,
# 1=capture-line, 2=capture-reset, 3=line-editor. core.fs registers its hook
# words here so the asm REPL/startup can call them; main.s reads
# session_hooks[id] and calls it.
.balign 16
.global forth_hook_store
forth_hook_store:
    mov %r14, %rax                  # id
    mov (%r15), %rdx                # xt
    DROPN 2                         # pop id + xt
    lea session_hooks(%rip), %rcx
    mov %rdx, (%rcx,%rax,8)         # session_hooks[id] = xt
    ret

# ---------- Dictionary restore points (MARKER) ----------
# (latest@) ( -- a )  push the LATEST register (newest dictionary entry).
.balign 16
.global forth_latest_at
forth_latest_at:
    DPUSH %r12                      # push LATEST (R12)
    ret

# (dict-record) ( -- u )  the size of a dictionary record, in bytes.
.balign 16
.global forth_dict_record
forth_dict_record:
    DPUSH $DICT_RECORD
    ret

# (dict-save) ( a -- )  note in the record at a where the dictionary is now.
.balign 16
.global forth_dict_save
forth_dict_save:
    DPOP %rdx
    jmp dict_save

# (dict-restore) ( a -- )  rewind the dictionary to the record at a.
# MARKER's runtime calls this to forget everything defined after the marker.
.balign 16
.global forth_dict_restore
forth_dict_restore:
    DPOP %rdx
    call dict_restore
    # Re-anchor fault recovery: without this, a guard fault after a forget
    # (-session/marker/reload) would restore the PRE-forget LATEST and the pointers and
    # resurrect the forgotten words.
    jmp dict_anchor_save

# (session-mark!) ( -- )  record where the dictionary is as the session restore
# point (set once at session startup, just past core.fs).
.balign 16
.global forth_session_mark
forth_session_mark:
    lea session_mark(%rip), %rdx
    jmp dict_save

# (session-restore) ( -- )  rewind the dictionary to the session restore point,
# forgetting everything defined after it. No-op if no point was recorded.
.balign 16
.global forth_session_restore
forth_session_restore:
    lea session_mark(%rip), %rdx
    cmpq $0, DR_LATEST(%rdx)
    jne dict_restore
    ret

# (included?) ( c-addr u -- ior )  like INCLUDED, but leaves forth_included's
# result on the stack: 0 = clean load, non-zero = a line errored. RELOAD uses it
# to detect a bad session.fs (and skip re-syncing the log to a broken file).
.balign 16
.global forth_included_ior
forth_included_ior:
    call forth_included            # consumes ( c-addr u ); RAX = 0 or 1
    DPUSH %rax                      # push ior
    ret

# ---------- (INC-OPENED?) ----------
# (INC-OPENED?) ( -- flag )
# True if the most recent include/included actually opened its file
# (incl_opened: cleared at forth_included entry, set on a successful open).
# core.fs builds REQUIRE and the interactive cannot-open report on this.
.balign 16
.global forth_inc_opened
forth_inc_opened:
    xor %rax, %rax
    cmpq $0, incl_opened(%rip)
    setne %al
    neg %rax                        # 0 / -1 Forth flag
    DPUSH %rax
    ret

# ---------- MS@ ----------
# MS@ ( -- u )
# Return current monotonic milliseconds.
.balign 16
.global forth_ms_get
forth_ms_get:
    call platform_ms_get            # RAX = milliseconds
    DPUSH %rax
    ret

# ---------- CURSOR-OFF ----------
# CURSOR-OFF ( -- )
# Hide the terminal cursor.
.balign 16
.global forth_cursor_off
forth_cursor_off:
    call platform_cursor_off
    ret

# ---------- CURSOR-ON ----------
# CURSOR-ON ( -- )
# Show the terminal cursor.
.balign 16
.global forth_cursor_on
forth_cursor_on:
    call platform_cursor_on
    ret

# ---------- HERE, ALLOT, COMMA, C-COMMA ----------

# HERE ( -- addr )
# Push where the next data goes. Inside a definition too: where its code goes is
# (code-here).
.balign 16
.global forth_here
forth_here:
    mov data_here(%rip), %rax
    DPUSH %rax
    ret

# ALLOT ( n -- )
# Reserve n bytes of data space.
.balign 16
.global forth_allot
forth_allot:
    DPOP %rax
    # Bounds check: data_base <= HERE + n <= data_limit
    add data_here(%rip), %rax       # RAX = HERE + n
    cmp data_base(%rip), %rax
    jb data_full
    cmp data_limit(%rip), %rax
    ja data_full
    mov %rax, data_here(%rip)
    ret

# , ( x -- )
# Store x at HERE and advance HERE by one cell.
.balign 16
.global forth_comma
forth_comma:
    CHECK_DATA 8
    DPOP %rax
    mov %rax, -CELL(%rdx)           # RDX = HERE + 8, from the check
    mov %rdx, data_here(%rip)
    ret

# C, ( c -- )
# Store byte at HERE and advance HERE by one byte.
.balign 16
.global forth_c_comma
forth_c_comma:
    CHECK_DATA 1
    DPOP %rax
    movb %al, -1(%rdx)              # RDX = HERE + 1, from the check
    mov %rdx, data_here(%rip)
    ret

# ---------- CREATE ----------

# CREATE ( "name" -- )
# Parse name, build dictionary header, and make a data word that pushes the
# address of the data field, which starts at HERE. Does not enter compile mode.
.balign 16
.global forth_create
forth_create:
    push %rbx
    push %rbp

    call build_header
    jc .Lcreate_done                # error → bail

    call data_stub_open
    lea data_stub_done(%rip), %rbx
    mov $T_CREATE, %ecx
    call data_stub_close

.Lcreate_done:
    pop %rbp
    pop %rbx
    ret

# ---------- CONSTANT ----------

# CONSTANT ( x "name" -- )
# Parse name, build dictionary header, and make a data word that pushes x.
.balign 16
.global forth_constant
forth_constant:
    push %rbx
    push %rbp

    # Pop value from data stack BEFORE build_header (which parses name)
    DPOP %rax
    push %rax                       # save value on return stack

    call build_header
    jc .Lconst_err                  # error → bail

    call data_stub_open
    pop %rax                        # restore value
    lea data_stub_done(%rip), %rbx
    mov $T_CONSTANT, %ecx
    call data_stub_close

    pop %rbp
    pop %rbx
    ret

.Lconst_err:
    pop %rax                        # restore saved value
    DPUSH %rax                      # push it back onto data stack
    pop %rbp
    pop %rbx
    ret

# ---------- DOES> ----------

# (DOES>) runtime helper — called during defining word execution.
# Points the newest word at the does-body: the code it goes on to after it has
# pushed its cell is in the second cell of its record, so no code is written.
# does_body = our return address + 1 (skip the RET byte after CALL us).
#
# The word's type code changes with it. It is 0 while that is being done, since a
# Ctrl-C can stop here and a plain call is right either way.
#
# Two kinds of word are not data words. A colon definition, or a :noname, has no
# record and nothing to go on to: that is an error, and its code is left as it
# was. And after a marker run between CREATE and DOES>, LATEST is not the word
# that colon_code_len_addr was left at; that one is gone, and nothing is done.
.balign 16
.global forth_does_runtime
forth_does_runtime:
    mov %r12, %rax
    call meta_from_entry           # RAX = its metadata block; clobbers RCX
    sub $4, %rax                   # its CodeLen field
    cmp colon_code_len_addr(%rip), %rax
    jne 2f
    mov (%rsp), %rcx               # our return address
    inc %rcx                       # RCX = does_body (skip the 1-byte RET)
    movzbl 9(%r12), %edx
    and $F2_TYPE_MASK, %edx
    jz 1f
    cmp $T_NONAME, %edx
    je 1f
    movb $0, 9(%r12)
    mov -CELL(%rax), %rax          # its xt
    mov -CELL(%rax), %rax          # its record
    mov %rcx, CELL(%rax)
    movb $T_DOES, 9(%r12)
2:  ret
1:  # A colon definition: refused
    lea msg_does_colon(%rip), %rsi
    mov $msg_does_colon_len, %rdx
    call platform_write
    jmp forth_abort

# DOES> ( -- )  IMMEDIATE, COMPILE_ONLY
# Compile-time: emit CALL (does>) + RET, then continue compiling
# the does-body. ; will close the does-body with its own RET.
.balign 16
.global forth_does
forth_does:
    # A does> body runs when the CREATED word is executed -- long after the
    # defining word returned and its frame was popped. A local referenced there
    # reads a dead slot: `: mk {: v :} create v , does> @ v + ;` did not crash,
    # it returned a WRONG NUMBER, which is worse. Refuse at compile time.
    cmpq $0, locals_count(%rip)
    je .Ldoes_ok
    lea msg_does_locals(%rip), %rax
    mov %rax, err_pfx_addr(%rip)
    movq $msg_does_locals_len, err_pfx_len(%rip)
    jmp .Lcf_abort
.Ldoes_ok:
    # Compile CALL forth_does_runtime
    lea forth_does_runtime(%rip), %rax
    call compile_call
    # Compile RET (ends defining word's normal path)
    call compile_ret
    # Does-body starts at the code pointer now. Subsequent words compile into it.
    # ; will close it with RET.
    movq $0, rs_note(%rip)          # and finds nothing on the return stack
    movq $0, rs_lost(%rip)
    jmp body_does

# ---------- BASE / PAD ----------

# BASE ( -- a-addr )  Push address of BASE variable.
.balign 16
.global forth_base
forth_base:
    SAVE_TOP
    mov %fs:0, %rax                 # thread pointer (TCB self-pointer)
    lea base@tpoff(%rax), %r14      # this thread's own BASE cell
    ret

# SEED ( -- a-addr )  Push the address of THIS thread's RNG state.
# An address, not a value, so `42 seed !` and `seed @` read exactly as they did
# when this was a Forth `variable` -- the cell simply moved into TLS.
.balign 16
.global forth_seed
forth_seed:
    SAVE_TOP
    mov %fs:0, %rax                 # thread pointer (TCB self-pointer)
    lea seed@tpoff(%rax), %r14      # this thread's own seed cell
    ret

# PAD ( -- c-addr )  Push address of PAD scratch buffer.
.balign 16
.global forth_pad
forth_pad:
    SAVE_TOP
    lea pad(%rip), %r14
    ret

# HLD ( -- a-addr )  Push address of HLD variable (for pictured output).
.balign 16
.global forth_hld
forth_hld:
    SAVE_TOP
    lea hld(%rip), %r14
    ret

# # ( ud1 -- ud2 )  Divide the double ud1 by BASE and HOLD the remainder as a
# digit: 0-9, then A-Z. ud2 is the quotient. One digit of pictured output.
#
# #S ( ud -- 0 0 )  Repeat # until the quotient is zero: at least one digit.
#
# Both leave the stack depth alone and write the digit BEFORE moving HLD, so
# a Ctrl-C that abandons one part-way leaves nothing half-updated. Only
# caller-saved registers are used, for the same reason.
#
# A BASE below 2 cannot divide. It gives one '0' and a zero quotient, so #S
# always ends.
.balign 16
.global forth_sharp
forth_sharp:
    mov %fs:0, %rax
    mov base@tpoff(%rax), %rcx      # RCX = BASE
    mov hld(%rip), %rsi             # RSI = HLD
    NEED 2, %r9
    mov %r14, %r8                   # R8 = high cell
    mov (%r15), %r9                 # R9 = low cell
    call sharp_digit
    mov %r8, %r14
    mov %r9, (%r15)
    mov %rsi, hld(%rip)
    ret

.balign 16
.global forth_sharp_s
forth_sharp_s:
    mov %fs:0, %rax
    mov base@tpoff(%rax), %rcx
    mov hld(%rip), %rsi
    NEED 2, %r9
    mov %r14, %r8
    mov (%r15), %r9
.Lsharp_s_loop:
    call sharp_digit
    mov %r8, %rax
    or %r9, %rax
    jnz .Lsharp_s_loop
    mov %r8, %r14                   # both zero
    mov %r9, (%r15)
    mov %rsi, hld(%rip)
    ret

# sharp_digit (internal): one digit of R8:R9 (high:low) in base RCX, stored
# at --RSI. R8:R9 becomes the quotient. Clobbers RAX, RDX.
sharp_digit:
    cmp $2, %rcx
    jb .Lsharp_nobase
    xor %edx, %edx
    test %r8, %r8
    jz .Lsharp_low                  # high cell zero: one division, not two
    mov %r8, %rax
    div %rcx                        # 0:high / base
    mov %rax, %r8                   # quotient high; RDX = remainder < base
.Lsharp_low:
    mov %r9, %rax
    div %rcx                        # rem:low / base, quotient fits (rem < base)
    mov %rax, %r9
    cmp $10, %rdx
    jb .Lsharp_09
    add $7, %rdx                    # 10 -> 'A'
.Lsharp_09:
    add $48, %rdx
    dec %rsi
    mov %dl, (%rsi)
    ret
.Lsharp_nobase:
    xor %r8d, %r8d
    xor %r9d, %r9d
    dec %rsi
    movb $48, (%rsi)
    ret

# UNUSED ( -- u )  Return number of free bytes in the data region.
.balign 16
.global forth_unused
forth_unused:
    SAVE_TOP
    mov data_limit(%rip), %r14
    sub data_here(%rip), %r14       # end - HERE
    ret

# ---------- System Words ----------

# >BODY ( xt -- a-addr )  Convert execution token to data field address.
# What a data word pushes, the first cell of its record: a created word's body,
# and also a value's contents and a constant's number. Any other word has no
# record, and gives eight bytes of its code.
.balign 16
.global forth_to_body
forth_to_body:
    NEED 1
    mov %r14, %rax                  # xt
    call data_record
    test %rdx, %rdx
    jnz 1f
    lea 5(%rax), %rdx
1:  mov (%rdx), %r14
    ret

# >IN ( -- a-addr )  Push address of >IN variable.
.balign 16
.global forth_to_in
forth_to_in:
    SAVE_TOP
    lea to_in(%rip), %r14
    ret

# SOURCE ( -- c-addr u )  Push current input source address and length.
.balign 16
.global forth_source
forth_source:
    SAVE_TOP
    mov source_addr(%rip), %r14
    SAVE_TOP
    mov source_len(%rip), %r14
    ret

# ---------- Exception wordset: CATCH / THROW / ABORT / QUIT ----------
# handler holds the return-stack address of the innermost live exception
# frame (0 = none). CATCH pushes the frame; besides the chain link and the
# data-stack pointer it snapshots the input-source specification (Forth 2012:
# THROW restores the input source in use at the corresponding CATCH) plus the
# file-error-reporting context — exactly the state EVALUATE and INCLUDED keep
# in globals and restore cooperatively on normal return, which a THROW
# unwinds past. Open files/mmaps of an unwound INCLUDED are not cleaned up.
#
# Frame layout (relative to handler; return stack grows down):
#   [  0] previous handler (chain link)
#   [  8] term_reads     [ 16] walk_next     [ 24] walk_size
#   [ 32] walk_base      [ 40] in_load       [ 48] cur_line_off
#   [ 56] cur_source_id  [ 64] file_line_num [ 72] file_name_len
#   [ 80] file_name_addr [ 88] il_rsp        [ 96] source_id
#   [104] name_end       [112] (padding)     [120] to_in
#   [128] source_len     [136] source_addr   [144] LATEST
#   [152] saved LP       [160] saved DSP     [168] RBX, and
#   [176] RBP: the loop that was running     [184] CATCH's return address
.equ CATCH_SOURCE, 17*CELL          # the interpreter's part: [8] up to [144]

# The compile-time locals table's shape. LOCALS_MAX 16 comfortably exceeds the
# 8 that Forth 2012 requires a system to accept; LOCAL_NAME_MAX matches the
# dictionary's own F_LENMASK, so a name that fits a definition fits a local.
.equ LOCALS_MAX,      16
.equ LOCAL_NAME_MAX,  31
.equ LOCAL_ENTRY,     32            # 1 length byte + 31 name bytes

# ---------- Locals frame primitives ----------
# Frames on a stack of their own, with no syntax on top: for a program that calls
# these words. What the compiler lays down for {: does not use them. The frame of
# a word with locals is on the return stack (compile_local_fetch, rs_note).
#
# The frame is n cells at LP, first-declared local at offset 0. Teardown is a
# fixed add, because n is known at compile time -- so no per-frame size field
# and no saved-LP cell.

# (lframe) ( x1 .. xn n -- )  Push a frame of n cells; x1 becomes local 0.
.balign 16
.global forth_lframe
forth_lframe:
    DPOP %rcx                       # n
    test %rcx, %rcx
    jz .Llframe_done                # a zero-cell frame is a no-op, not a fault
    SAVE_TOP                        # xn to memory, with the others
    mov (%r15,%rcx,CELL), %rax      # are there n of them?
    mov %fs:lp@tpoff, %rdx
    lea (,%rcx,CELL), %rax
    sub %rax, %rdx                  # LP -= n cells
    mov %rdx, %fs:lp@tpoff
    # x1 is DEEPEST on the data stack ((n-1)*CELL above DSP) and must land at
    # offset 0, so the copy runs backwards: source j from the top maps to
    # local (n-1-j).
    xor %eax, %eax                  # j = 0
.Llframe_copy:
    mov (%r15,%rax,CELL), %rsi      # x(n-j)
    mov %rcx, %rdi
    sub %rax, %rdi
    dec %rdi                        # n-1-j
    mov %rsi, (%rdx,%rdi,CELL)
    inc %rax
    cmp %rcx, %rax
    jb .Llframe_copy
    lea CELL(%r15,%rcx,CELL), %r15  # drop x1..xn
    mov -CELL(%r15), %r14           # and what was under them is the top
.Llframe_done:
    ret

# (lunframe) ( n -- )  Pop a frame of n cells.
.balign 16
.global forth_lunframe
forth_lunframe:
    DPOP %rax                       # n
    shl $3, %rax                    # n cells
    add %fs:lp@tpoff, %rax
    mov %rax, %fs:lp@tpoff
    ret

# (l@) ( i -- x )  Fetch local i of the current frame.
.balign 16
.global forth_local_fetch
forth_local_fetch:
    NEED 1
    mov %fs:lp@tpoff, %rdx
    mov (%rdx,%r14,CELL), %r14
    ret

# (l!) ( x i -- )  Store to local i of the current frame. Locals are
# assignable; this is what `to <local>` will compile to.
.balign 16
.global forth_local_store
forth_local_store:
    mov %r14, %rax                  # i
    mov (%r15), %rcx                # x
    DROPN 2
    mov %fs:lp@tpoff, %rdx
    mov %rcx, (%rdx,%rax,CELL)
    ret

# (lp@) ( -- a )  Current locals pointer.
.balign 16
.global forth_lp_fetch
forth_lp_fetch:
    SAVE_TOP
    mov %fs:lp@tpoff, %r14
    ret

# (lp0@) ( -- a )  This thread's empty mark. `(lp@) (lp0@) =` is the assertion
# every unwind test makes.
.balign 16
.global forth_lp0_fetch
forth_lp0_fetch:
    SAVE_TOP
    mov %fs:lp0@tpoff, %r14
    ret

# (lstack-size) ( -- n )  Bytes per locals stack. threads.fs reads this rather
# than keeping its own copy, so the worker stacks cannot drift from the REPL's.
.balign 16
.global forth_lstack_size
forth_lstack_size:
    DPUSH $LOCALS_STACK_SIZE
    ret

# ---------- Locals: compile-time name list ----------
# Set by `{:` and read by the outer interpreter, which must resolve a local
# BEFORE consulting the dictionary. That is why this lives here and not in
# core.fs -- name resolution IS the outer interpreter.
#
# This is per-DEFINITION compile-time state, distinct from the runtime LP, and
# it needs its own reset on every path that abandons a definition. Miss that
# and the NEXT definition inherits stale names -- which would compile, and be
# wrong, which is worse than a crash.

# locals_lookup — is this name a local in scope?
# Input:  ( c-addr u ) on the data stack, NOT consumed.
# Output: RAX = index, or -1 if no match. Clobbers RCX, RDX, RSI, RDI, R8-R11.
locals_lookup:
    mov %r14, %rcx                  # u
    cmp $LOCAL_NAME_MAX, %rcx
    ja .Lll_miss                    # too long to be one of ours
    mov (%r15), %rsi                # c-addr
    xor %r8, %r8                    # index
.Lll_entry:
    cmp locals_count(%rip), %r8
    jae .Lll_miss
    mov %r8, %rax
    shl $5, %rax                    # index * LOCAL_ENTRY
    lea locals_names(%rip), %rdi
    add %rax, %rdi                  # RDI = entry
    movzbq (%rdi), %rdx             # stored length
    cmp %rcx, %rdx
    jne .Lll_next
    inc %rdi                        # name bytes
    xor %r9, %r9
.Lll_char:
    cmp %rcx, %r9
    jae .Lll_hit                    # all bytes matched
    movzbl (%rsi,%r9), %eax
    movzbl (%rdi,%r9), %r10d
    # Case-insensitive, like the dictionary: fold both to lower.
    cmp $'A', %al
    jb 1f
    cmp $'Z', %al
    ja 1f
    add $32, %al
1:  cmp $'A', %r10b
    jb 2f
    cmp $'Z', %r10b
    ja 2f
    add $32, %r10b
2:  cmp %r10b, %al
    jne .Lll_next
    inc %r9
    jmp .Lll_char
.Lll_next:
    inc %r8
    jmp .Lll_entry
.Lll_hit:
    mov %r8, %rax
    ret
.Lll_miss:
    mov $-1, %rax
    ret

# compile_local_fetch — a reference to local RAX. With optimizations on it is an item of the
# block (local_fetch). With them off it is a push and a load: no call, no dispatch. This is the
# decision the whole feature rests on (docs/Locals.md): a reference that cost a
# create/does>-class call would make locals SLOWER than the stack juggling they replace, and no
# correctness test would ever notice.
#   sub $8, %r15 ; mov %r14, (%r15) ; mov n(%rsp), %r14                 up to 15 bytes
compile_local_fetch:
    cmpq $0, optimize(%rip)
    jne local_fetch
    CHECK_CODE 15
    call lay_save_top
    mov $14, %r9d
    mov $0x8B + OP_W, %edx
    call lay_local
    DEPTH_MARK
    ret

# compile_local_store — `to` local RAX: local_store, or with optimizations off a store and a drop.
#   mov %r14, n(%rsp) ; mov (%r15), %r14 ; add $8, %r15                 up to 15 bytes
compile_local_store:
    cmpq $0, optimize(%rip)
    jne local_store
    CHECK_CODE 15
    DEPTH 0, 0
    mov $14, %r9d
    mov $0x89 + OP_W, %edx
    call lay_local
    DEPTH_MARK
    jmp lay_drop

# lay_local — the instruction EDX with register R9, and local RAX as its operand.
# Clobbers RAX, RCX, R8, R11.
lay_local:
    shl $3, %eax
    mov $4, %r11d
    jmp lay_rb

# (lframe,) ( nargs ntotal -- )  Lay down the frame of {: . The return stack has to be as it was
# at the start of the definition, so that all that is on it above the frame is known (rs_note).
# With optimizations on it is local_frame. With them off, for nargs arguments and ntotal-nargs
# others:
#
#   sub $ntotal*CELL, %rsp
#   mov (nargs-2-j)*CELL(%r15), %rdx  ] per argument j but the last -- x1 is
#   mov %rdx, j*CELL(%rsp)            ] DEEPEST and must land in slot 0
#   mov %r14, (nargs-1)*CELL(%rsp)      the last, which is the top item
#   movq $0, k*CELL(%rsp)               the others: zeroed, not left dirty
#   mov (nargs-1)*CELL(%r15), %r14      drop the arguments: a stack underflow
#   add $nargs*CELL, %r15               if there were not that many
#
# A zero-cell frame emits NOTHING, matching (lframe)'s own no-op case.
.balign 16
.global forth_lframe_comma
forth_lframe_comma:
    mov %r14, %rax                  # ntotal
    mov (%r15), %rsi                # nargs -- RSI survives CHECK_CODE
    DROPN 2
    test %rax, %rax
    jz .Llfc_done                   # no locals: emit nothing at all
    cmpq $0, rs_lost(%rip)
    jne rs_start
    testl $RS_DEAD, rs_note(%rip)
    jnz 1f                          # behind an EXIT
    movswq rs_cells(%rip), %rcx
    add wait_held(%rip), %rcx
    jnz rs_start
    cmpq $0, wait_held(%rip)        # `r> >r`: what the first took is held
    je 1f
    call wait_flush
1:  movq $1, rs_locals(%rip)
    cmpq $0, optimize(%rip)
    jne local_frame
    CHECK_CODE (7 + LOCALS_MAX * 9 + 11)
    push %rbx
    push %rbp
    mov %rax, %rbx                  # RBX = ntotal
    mov %rsi, %rbp                  # RBP = nargs
    mov %rax, %rdi
    mov $0x28, %edx
    call lay_frame_move
    xor %esi, %esi                  # RSI = the local
1:  cmp %rbp, %rsi
    jae 3f
    mov $14, %r9d
    mov %rbp, %rax
    sub %rsi, %rax
    dec %rax                        # its cell, or 0 if it is the top
    jz 2f
    mov $2, %r9d
    mov $0x8B + OP_W, %edx
    call lay_cell
2:  mov $0x89 + OP_W, %edx
    mov %rsi, %rax
    call lay_local
    jmp 4f
3:  cmp %rbx, %rsi
    jae 5f
    xor %r9d, %r9d
    mov $0xC7 + OP_W, %edx
    mov %rsi, %rax
    call lay_local
    movl $0, (%r13)
    add $4, %r13
4:  inc %rsi
    jmp 1b
5:  test %rbp, %rbp
    jz 6f                           # `{: | a b :}` consumes nothing
    mov $14, %r9d
    mov $0x8B + OP_W, %edx
    mov %rbp, %rax
    call lay_cell
    lea (,%rbp,CELL), %rcx
    call lay_move_dsp
6:  pop %rbp
    pop %rbx
.Llfc_done:
    ret

# lay_frame_move — the return stack goes down by RDI locals, or up again. EDX = 0x28 or 0: a SUB
# or an ADD.  Clobbers RAX, RCX, RDI, R8, R10, R11.
#   sub $n, %rsp       or  add $n, %rsp
lay_frame_move:
    shl $3, %edi
    mov $LOCAL_BASE, %r10d
    jmp lay_op_imm

# compile_local_release — the frame of the definition goes, at `;` and EXIT, if it has one.
# Clobbers RAX, RCX, RDX, RSI, RDI.
compile_local_release:
    mov locals_count(%rip), %rdi
    test %rdi, %rdi
    jz 1f
    CHECK_CODE 7
    push %r8
    push %r10
    push %r11
    xor %edx, %edx
    call lay_frame_move
    pop %r11
    pop %r10
    pop %r8
1:  ret

# ---------- Locals in the block model ----------
# With optimizations on a local is an item like any other. A reference is a load that waits
# (wait_late), `to` stores the newest item from where it is, and {: stores its arguments from
# where they are. So the frame in memory is up to date behind each of them, and nothing about
# a local is pending at a call, a branch or a fault. A loop that has them in registers is an
# exception, and so is a definition that has no frame (both below).
#
# Local n is at 8*n in the frame, and that is how the load that waits has it, as an item in
# RSP. How far the frame is from RSP then is counted where the load is laid down (lay_rb): by
# that time what >R took may have been pushed.
#
# A loop that is one block has its locals in registers all the way round (carry_loop). For
# that a reference and a `to` are noted, like all else that comes into the body. So they are
# from {: on, and a definition that is one block from there to its end has no frame (whole_end).
.equ LOCAL_BASE, WAIT_REG + (4 << WAIT_REG_AT)      # the frame, as an address

# local_begin — in front of what the three do: RAX is kept. RCX = how many items it needs,
# RDX = how many more it leaves. The probe is laid down if one is needed.
# Clobbers RCX, RDX, R8, R9, R11.
local_begin:
    call wait_flag
    push %rax
    push %rdx
    push %rcx
    call wait_room
    call wait_ready
    pop %rcx
    pop %rdx
    call depth_step                 # first: the load that waits moves the code pointer
    jae 1f
    call lay_late
    call lay_probe
1:  call lay_late
    pop %rax
    ret

# local_fetch — a reference to local RAX.
local_fetch:
    mov $NOTE_FETCH, %edx
    call carry_note
    call lay_local_fetch
    mov %r13, carry_at(%rip)
    ret
#   mov n(%rsp), reg
lay_local_fetch:
    push %rbp
    xor %ecx, %ecx
    mov $1, %edx
    call local_begin
    call reg_new
    shl $3, %rax                    # the load, as known_fetch leaves it
    mov $LOCAL_BASE, %ecx
    mov wait_count(%rip), %rsi
    incq wait_count(%rip)
    shl $4, %rsi
    lea wait_items(%rip), %rdx
    add %rdx, %rsi
    mov $0x8B + OP_W, %ebp
    call load_waits
    DEPTH_MARK
    pop %rbp
    ret

# local_store — `to` local RAX.
local_store:
    mov $NOTE_STORE, %edx
    call carry_note
    call lay_local_store
    mov %r13, carry_at(%rip)
    ret
#   mov reg, n(%rsp)       or  mov cell, %rcx ; mov %rcx, n(%rsp)      or  movq $x, n(%rsp)
lay_local_store:
    push %rbx
    push %rbp
    mov $1, %ecx
    mov $-1, %rdx
    call local_begin
    call local_keep
    DEPTH_MARK
    pop %rbp
    pop %rbx
    ret

# local_keep — the newest item goes to local RAX, and is used up.
# Clobbers all but R12, R14, R15.
local_keep:
    pushq $LOCAL_BASE               # its address, as an item for store_item
    shl $3, %rax
    push %rax
    mov $1, %ecx
    call operands
    mov %rbx, %rsi
    mov %rsp, %rdi
    mov $1, %r9d
    movabs $0x89 + OP_W + ((0xC7 + OP_W + (4 << OP_IMM_AT)) << 32), %rbp
    call store_ready
    call store_item
    decq wait_count(%rip)
    pop %rax
    pop %rax
    ret

# local_frame — the frame of {: , RSI arguments and RAX locals in all. The arguments are
# the newest items, and the other locals start at 0.
# If there is nothing but this block up to `;` it is taken back (whole_end).
local_frame:
    call whole_keep
    call lay_local_frame
    call whole_begin
    jmp wait_settle
#   sub $n, %rsp ; a store for each
lay_local_frame:
    push %rbx
    push %rbp
    push %rsi
    push %rax
    mov %rsi, %rcx
    mov %rsi, %rdx
    neg %rdx
    call local_begin
    mov (%rsp), %rdi
    mov $0x28, %edx                 # sub
    call lay_frame_move
1:  decq (%rsp)
    js 3f
    mov (%rsp), %rax                # the last one first: that argument is on top
    cmp 8(%rsp), %rax
    jb 2f
    xor %eax, %eax
    xor %ecx, %ecx                  # WAIT_NUMBER
    call wait_append
    mov (%rsp), %rax
2:  call local_keep
    jmp 1b
3:  DEPTH_MARK
    pop %rax
    pop %rsi
    pop %rbp
    pop %rbx
    ret

# (loc-add) ( c-addr u -- flag )  Record a local name. False if the table is
# full or the name is too long; `{:` reports, so no message here.
.balign 16
.global forth_loc_add
forth_loc_add:
    mov %r14, %rcx                  # u
    mov (%r15), %rsi                # c-addr
    DROPN 2
    test %rcx, %rcx
    jz .Lla_no
    cmp $LOCAL_NAME_MAX, %rcx
    ja .Lla_no
    mov locals_count(%rip), %rax
    cmp $LOCALS_MAX, %rax
    jae .Lla_no
    mov %rax, %rdx
    shl $5, %rdx
    lea locals_names(%rip), %rdi
    add %rdx, %rdi
    mov %cl, (%rdi)                 # length byte
    inc %rdi
    push %rcx
    cld
    rep movsb
    pop %rcx
    incq locals_count(%rip)
    DPUSH $-1
    ret
.Lla_no:
    DPUSH $0
    ret

# (cf-open?) ( -- flag )  Is a control-flow construct open right now?
# True when anything has been pushed on the compile-time stack since `:`.
#
# `{:` uses this to refuse a declaration inside `if`/`begin`/`do`. The frame is
# built where `{:` appears but released unconditionally at `;`, so a `{:` in a
# branch that a call does not take releases a frame that call never built,
# and the return address would not be where RET looks. Inside a loop
# it is the opposite: a frame per iteration, released once.
.balign 16
.global forth_cf_open
forth_cf_open:
    xor %edx, %edx                  # assume nothing open
    mov colon_dsp(%rip), %rax
    cmp %rax, %r15                  # compare BEFORE pushing: our own push would
    jae .Lcfo_done                  #   otherwise look like an open construct
    mov $-1, %rdx
.Lcfo_done:
    DPUSH %rdx
    ret

# (loading?) ( -- flag )  Is a file being loaded right now?
#
# in_load, a flag the loader sets. Three plausible alternatives are all wrong:
# source-id is -1 for a string a file EVALUATEs, though a file is loading
# (and answered 0 inside a file until it was fixed, so it has been wrong both
# ways); (ldg-n) is pushed by the FORTH `included` wrapper only, so a
# script named on the command line bypasses it; and cur_source_id is SEE
# metadata from a 64-entry table, so src_register answers 0 once it is full and
# the 65th file would load with the flag clear. `redefined` gates on the same
# flag -- one notion of "loading", not three approximations.
.balign 16
.global forth_loading
forth_loading:
    DPUSH $0
    cmpq $0, in_load(%rip)
    je .Lloading_done
    movq $-1, %r14
.Lloading_done:
    ret

# (loc-count) ( -- n )  How many locals the current definition declared.
.balign 16
.global forth_loc_count
forth_loc_count:
    SAVE_TOP
    mov locals_count(%rip), %r14
    ret

# (loc-clear) ( -- )  Forget them. `;` calls this, and so does every path that
# abandons a definition.
.balign 16
.global forth_loc_clear
forth_loc_clear:
    movq $0, locals_count(%rip)
    ret

# (loc-max) ( -- n )  The table's capacity, so `{:` can report a real limit.
.balign 16
.global forth_loc_max
forth_loc_max:
    DPUSH $LOCALS_MAX
    ret

# (dstack-size) ( -- n )  Bytes of data stack, per thread. threads.fs sizes a
# worker's from this same constant the REPL's .bss stack uses.
.balign 16
.global forth_dstack_size
forth_dstack_size:
    DPUSH $DATA_STACK_SIZE
    ret

# (thread-rsize) ( -- n )  Bytes of return stack per worker. Both exist so that
# threads.fs states no size of its own -- every tunable is in src/config.inc.
.balign 16
.global forth_thread_rsize
forth_thread_rsize:
    DPUSH $THREAD_RSTACK_SIZE
    ret

# ---------- Thread trampoline ----------
# pthread_create starts a thread as a C function on a C stack, with none of the
# Forth machine state: no DSP, no data stack, no return-stack convention. Hand
# it a Forth xt directly and it does not crash -- it runs with whatever DSP
# glibc's thread startup left behind and silently scribbles Forth cells onto
# random writable memory (measured: depth reported -17590946912746). This
# trampoline is the fix, and it is the whole reason threads need asm at all.
#
# Context block, allocated by `thread` in threads.fs and freed by `join`. It
# sits ABOVE both stacks, which grow down away from it, so a worker that
# overflows cannot rewrite the fields join depends on:
#   [ 0] xt          [ 8] data-stack top   [16] return-stack top
#   [24] ior         [32] tid              [40] state (1=running 2=finished)
#   [48] registry link
#
# void *forth_thread_tramp(void *ctx)   -- the pthread start routine.
#
# This is a C function as far as glibc's start_thread is concerned, so it owes
# the SysV ABI every callee-saved register: RBX, RBP, R12-R15. It clobbers R15
# (DSP), R13 (the code pointer) and R12 (LATEST) itself, and the Forth word it runs is free
# to use the rest. glibc's thread teardown runs after we return and expects
# them intact.
.balign 16
.global forth_thread_tramp
forth_thread_tramp:
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15
    mov %rdi, %fs:thread_ctx@tpoff  # survives the Forth call; no scratch
                                    #   register does, and the engine
                                    #   registers are all spoken for
    mov %rsp, %fs:thread_csp@tpoff  # our way back, kept out of the worker's
                                    #   reach (see thread_csp in the TLS block)

    # The fault handler's stack: the part of the C stack below here, which
    # nothing uses while the worker is on its own stacks. The gap keeps the way
    # out, which runs just below thread_csp, off it.
    push %rdi
    lea -(ALT_STACK_SIZE + 512)(%rsp), %rdi
    call platform_sigstack          # refused: a fault ends the process
    pop %rdi

    # Seed this worker's RNG, BEFORE the stacks are switched below -- this is
    # the last point at which we are still on the C stack glibc gave us, and
    # so the last point where the SysV alignment guarantee holds. Seeding after
    # the switch would call on the worker's RETURN stack, whose alignment comes
    # from ctx.rtop: an allocation-derived address this code does not control.
    #
    # It must happen somewhere, rather than in the .tdata image, because that
    # image is a constant: every worker would otherwise start from the same
    # number and replay the same sequence -- independent streams that are
    # identical, which is harder to notice than the shared cell it replaces.
    # One getrandom next to an mmap, a pthread_create and three mprotects.
    #
    # ctx rides in RBX: callee-saved, already spilled above, and not an engine
    # register (those are R15/R13/R12). No scratch register survives a call,
    # and RDI is clobbered by platform_random itself.
    mov %rdi, %rbx
    sub $8, %rsp                    # SysV wants RSP 16-byte aligned AT the
                                    #   call. Entry leaves it 8 mod 16 (the
                                    #   caller's return address) and six 8-byte
                                    #   pushes preserve that, so pad by 8.
    call platform_random            # RAX = value, RDX = ior (0 = ok)
    add $8, %rsp
    test %rdx, %rdx
    jz .Ltramp_seed
    # No kernel entropy (early boot, or no getrandom). Fall back to something
    # PER-THREAD -- a constant here would rebuild the bug this code exists to
    # fix. The context block is a separate allocation per worker, so its
    # address differs; scramble it so nearby blocks don't give nearby seeds.
    mov %rbx, %rax
    movabs $0x9E3779B97F4A7C15, %rdx
    xor %rdx, %rax
.Ltramp_seed:
    mov %rax, %fs:seed@tpoff        # any value will do: splitmix64 has no bad
                                    #   state, 0 included
    mov %rbx, %rdi                  # ctx back where the rest of this expects it

    mov 8(%rdi), %r15               # DSP = this thread's own data stack
    mov %r15, %fs:sp0@tpoff         # so depth/.s measure against OUR stack
    xor %r14d, %r14d                # nothing on top yet
    mov 16(%rdi), %rsp              # return stack = this thread's own
    mov 56(%rdi), %rax              # ctx.locals-top (the spare cell in the 64
    mov %rax, %fs:lp@tpoff          #   byte context block, see threads.fs)
    mov %rax, %fs:lp0@tpoff         # a worker's empty mark is its OWN, so an
                                    #   unwind here cannot reset LP onto the
                                    #   REPL thread's stack

    # Run the xt through CATCH, not by calling it: an uncaught THROW in a
    # worker would otherwise reset to the REPL, which is meaningless off the
    # REPL thread. Wrapped, a worker that blows up ends only itself and its
    # code comes back as join's ior.
    mov (%rdi), %rax                # xt
    DPUSH %rax                      # push it for CATCH
    call forth_catch                # ( xt -- 0 | n )
    DPOP %rax                       # the ior

    mov %fs:thread_csp@tpoff, %rsp  # back onto the C stack glibc gave us
    mov %fs:thread_ctx@tpoff, %rdi
# A fault comes here from sigsegv_handler, with RSP, RDI and RAX set as above.
.global forth_thread_done
forth_thread_done:
    mov %rax, 24(%rdi)              # ctx.ior, collected by join
    movq $2, 40(%rdi)               # ctx.state = finished, published AFTER the
                                    #   result. x86-64 is TSO -- stores retire
                                    #   in order -- so no barrier is needed for
                                    #   a reader that sees 'finished' to also
                                    #   see the ior. ARM64 needs STLR here.
    xor %edi, %edi
    call platform_sigstack          # the C stack is glibc's again, all of it
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    xor %eax, %eax                  # return NULL
    ret

# (acq@) ( a-addr -- x )  Fetch with ACQUIRE ordering: loads issued after this
# one cannot be reordered before it. Pairs with the store-release the
# trampoline uses to publish ctx.state, so a reader that sees `finished` is
# guaranteed to see the result stored before it -- a plain @ on both sides
# would let ARM64 hoist the second load and report a stale value.
# On x86-64 every load already has acquire semantics (TSO), so this is a plain
# load; the word exists so callers need not know which arch they are on.
.balign 16
.global forth_acq_fetch
forth_acq_fetch:
    NEED 1
    mov (%r14), %r14
    ret

# (prot-none) ( addr u -- ior )  Fence off a page-aligned range: any access
# faults. 0 on success, a positive errno on failure.
.balign 16
.global forth_prot_none
forth_prot_none:
    NEED 2
    mov %r14, %rsi                  # u
    mov (%r15), %rdi                # addr
    add $CELL, %r15                 # one off, and the ior replaces the other
    call platform_prot_none
    neg %rax                        # -errno -> positive ior; 0 stays 0
    mov %rax, %r14
    ret

# (thread-tramp) ( -- addr )  Address of the trampoline, for pthread_create.
.balign 16
.global forth_thread_tramp_addr
forth_thread_tramp_addr:
    SAVE_TOP
    lea forth_thread_tramp(%rip), %r14
    ret

# CATCH ( xt -- 0 | n )  Run xt; 0 on normal completion, n if it THROWs.
.balign 16
.global forth_catch
forth_catch:
    DPOP %rax                       # xt
    push %rbp                       # frame: the loop that is running (DO). THROW
    push %rbx                       #   may leave loops that would put these back
    push %r15                       # frame: data-stack pointer
    # Frame: locals pointer. The one place a saved LP is unavoidable -- every
    # other release is a compile-time add of a known frame size, but THROW
    # unwinds past an arbitrary number of frames at once and cannot know how
    # many. RDX, not RAX: RAX holds the xt until the `call *%rax` below.
    mov %fs:lp@tpoff, %rdx
    push %rdx
    push %r12                       # frame: LATEST, so that a Ctrl-C can tell a
                                    #   definition opened since from one that
                                    #   was already open
    # The snapshot below is the interpreter's input source and error context --
    # process-wide globals. A worker never interprets (it runs compiled words
    # only), so it has nothing to save, and restoring its snapshot on THROW
    # would scribble over the line the REPL is parsing. Workers therefore
    # reserve the same CATCH_SOURCE bytes without touching shared state; THROW discards
    # them instead of writing them back. Frame shape stays identical either way.
    cmpq $0, %fs:is_repl@tpoff
    je .Lcatch_no_source
    pushq source_addr(%rip)         # frame: input source + error context
    pushq source_len(%rip)
    pushq to_in(%rip)
    pushq name_end(%rip)            # (padding: an even number of cells)
    pushq name_end(%rip)
    pushq source_id(%rip)
    pushq il_rsp(%rip)
    pushq file_name_addr(%rip)
    pushq file_name_len(%rip)
    pushq file_line_num(%rip)
    pushq cur_source_id(%rip)
    pushq cur_line_off(%rip)
    pushq in_load(%rip)
    pushq walk_base(%rip)           # how far the file has been read: REFILL
    pushq walk_size(%rip)           #   may move it before the THROW
    pushq walk_next(%rip)
    pushq term_reads(%rip)          # is the typed line still in its buffer?
    jmp .Lcatch_link
.Lcatch_no_source:
    sub $CATCH_SOURCE, %rsp         # reserve, never read (THROW discards it)
.Lcatch_link:
    pushq %fs:handler@tpoff             # frame: chain link
    mov %rsp, %fs:handler@tpoff
    call *%rax
    popq %fs:handler@tpoff              # normal return: unlink the frame,
    add $CATCH_SOURCE+5*CELL, %rsp  #   discard the snapshot (globals are live)
                                    #   with LATEST, LP, DSP and the loop above it
    DPUSH $0                        # report success
    ret

# print_line_error ( -- )  Print a pending line error: the wording chosen by the
# site that raised it, then the offending token, then a newline. repl_error has
# printed this shape since the beginning and EVALUATE now needs an identical
# one, so it lives here rather than being written twice -- two copies that must
# agree on an output format is exactly how one of them goes stale.
# Uses platform_write, which pays any owed newline; a raw syscall would not.
.global print_line_error
print_line_error:
    mov err_pfx_addr(%rip), %rsi
    mov err_pfx_len(%rip), %rdx
    call platform_write
    mov err_token_len(%rip), %rdx
    mov err_token_addr(%rip), %rsi
    call platform_write
    mov $'\n', %rdi
    call platform_emit
    ret

# THROW ( n -- | never returns locally )  0 throw is a no-op. Otherwise
# unwind to the innermost CATCH frame; with no handler, do what ABORT always
# did (clear both stacks, reset to the REPL), reporting n first unless it is
# -1 (ABORT: silent), -2 (ABORT": the thrower already printed its message) or
# THROW_INTERP (an interpreter error, likewise already printed).
.balign 16
.global forth_throw
forth_throw:
    DPOP %rax                       # n
    test %rax, %rax
    jz .Lthrow_noop
throw_rax:                          # break_entry joins here, with n in RAX
    mov %fs:handler@tpoff, %rcx
    test %rcx, %rcx
    jz .Lthrow_uncaught
    mov %rcx, %rsp                  # unwind the return stack to the frame
    popq %fs:handler@tpoff              # relink the previous handler
    cmpq $0, %fs:is_repl@tpoff      # a worker's snapshot is reserved, not real
    je .Lthrow_no_source            #   -- discard it rather than write it back
    # `to` can throw with items waiting, inside a definition that this CATCH
    # leaves open: it has them compiled, as it would with nothing waiting. A
    # Ctrl-C can come at any point, and then they are forgotten.
    movq $0, wait_direct(%rip)
    cmp $THROW_BREAK, %rax
    jne 1f
    call wait_forget
1:  call wait_flush                 # keeps RAX
    popq %rcx                       # term_reads as it was at CATCH
    popq walk_next(%rip)            # loading resumes after the line CATCH was on
    popq walk_size(%rip)
    popq walk_base(%rip)
    popq in_load(%rip)              # is a file loading? As it was at CATCH
    popq cur_line_off(%rip)         # restore input source + error context
    popq cur_source_id(%rip)
    popq file_line_num(%rip)
    popq file_name_len(%rip)
    popq file_name_addr(%rip)
    popq il_rsp(%rip)
    popq source_id(%rip)
    popq name_end(%rip)
    popq name_end(%rip)
    popq to_in(%rip)
    popq source_len(%rip)
    popq source_addr(%rip)
    # A line REFILL read from the terminal cannot be handed out again, but the
    # line CATCH was on usually still can: REFILL reads into two buffers in
    # turn, and not into the one the typed line is in. Only when CATCH was on a
    # refilled line and REFILL has read twice since has that line been written
    # over. Then the rest of it is gone, so skip it.
    mov term_reads(%rip), %rdx
    sub %rcx, %rdx
    cmp $2, %rdx
    jb .Lthrow_dsp
    lea refill_bufs(%rip), %rdx
    cmp %rdx, source_addr(%rip)
    jb .Lthrow_dsp
    lea refill_bufs_end(%rip), %rdx
    cmp %rdx, source_addr(%rip)
    jae .Lthrow_dsp
    mov source_len(%rip), %rdx
    mov %rdx, to_in(%rip)
    jmp .Lthrow_dsp
.Lthrow_no_source:
    add $CATCH_SOURCE, %rsp
.Lthrow_dsp:
    pop %rdx                        # LATEST when CATCH ran
    cmp $THROW_BREAK, %rax
    jne .Lthrow_lp
    # A Ctrl-C can land half way through a definition the caught word was
    # loading or evaluating. Nothing will finish it, so drop it. One that was
    # already open when CATCH ran belongs to whoever opened it.
    cmp %rdx, %r12
    je .Lthrow_lp
    testb $F_HIDDEN, 8(%r12)
    jz .Lthrow_lp
    call drop_partial_header
    movq $0, state(%rip)
    movq $0, locals_count(%rip)
    movq $0, do_depth(%rip)
    movq $0, leave_count(%rip)
.Lthrow_lp:
    pop %rcx                        # restore LP saved by CATCH: releases every
    mov %rcx, %fs:lp@tpoff          #   frame opened inside the caught word
    pop %r15                        # restore DSP saved by CATCH
    pop %rbx                        # and its loop
    pop %rbp
    sub $CELL, %r15                 # push n: the top then is still in the cell
    mov %rax, %r14                  #   that CATCH took the xt's place from
.Lthrow_noop:
    ret                             # returns from CATCH to its caller
.Lthrow_uncaught:
    cmp $-1, %rax
    je .Lthrow_reset
    cmp $-2, %rax
    je .Lthrow_reset
    cmp $THROW_INTERP, %rax         # EVALUATE/INCLUDED already reported it
    je .Lthrow_reset
    cmp $THROW_BREAK, %rax          # Ctrl-C that nothing caught
    jne .Lthrow_report
    call platform_break_report      # says so; a running script ends here
    jmp .Lthrow_reset
.Lthrow_report:
    mov %rax, %rbx                  # n survives platform_write (callee-saved)
    lea msg_uncaught(%rip), %rsi
    mov $msg_uncaught_len, %rdx
    call platform_write
    mov %rbx, %rax
    call .Lprint_signed             # decimal, like error line numbers
    lea msg_uncaught_nl(%rip), %rsi
    mov $1, %rdx
    call platform_write
.Lthrow_reset:
    mov %fs:sp0@tpoff, %r15             # reset data stack
    mov rp0(%rip), %rsp             # reset return stack
    mov %fs:lp0@tpoff, %rax         # reset locals stack -- the return stack
    mov %rax, %fs:lp@tpoff          #   unwinds itself, this one does not
    call drop_partial_header        # an uncaught throw abandons any open def
    movq $0, state(%rip)            # reset compile state
    movq $0, locals_count(%rip)     # ...and the names it declared
    movq $0, in_load(%rip)          # ...and the loader's frame went with it, so
                                    #   its saved flag will never be restored
    movq $0, source_id(%rip)        # ...nor will EVALUATE's or the loader's
                                    #   saved SOURCE-ID: the prompt is next
    movq $0, %fs:handler@tpoff          # no live frames on a reset stack
    jmp repl_loop

# ---------- break_entry ----------
# Where a Ctrl-C re-enters Forth: the signal handler points the interrupted
# program here, or break_check jumps here on the way back from C. From then on
# it is an ordinary THROW, so CATCH sees THROW_BREAK and can clean up.
# Any register but R12/R13 (LATEST/code pointer) may hold anything; THROW takes the
# stacks from the CATCH frame, or resets them.
.global break_entry
break_entry:
    movq $0, break_pending(%rip)
    movq $0, break_warned(%rip)
    cmpq $0, break_force(%rip)      # pressed twice quickly: go to the prompt
    je 1f                           #   whatever the program catches
    movq $0, break_force(%rip)
    movq $0, %fs:handler@tpoff
1:  # `;` clears HIDDEN and then STATE. Between the two the word is finished
    # but the compiler still looks busy: complete the second half.
    testb $F_HIDDEN, 8(%r12)
    jnz 2f
    movq $0, state(%rip)
    movq $0, locals_count(%rip)
2:  mov $THROW_BREAK, %rax
    jmp throw_rax

# (interrupted) ( -- )  Say that Ctrl-C stopped something, as THROW does when
# nothing catches it, for a caller that did catch it and carries on.
.balign 16
.global forth_interrupted
forth_interrupted:
    jmp platform_break_report

# ABORT ( i*x -- ) ( R: j*x -- )  Forth 2012 exception ext: ABORT is -1
# THROW, so a CATCH intercepts it; uncaught it resets to the REPL as before.
.balign 16
.global forth_abort
forth_abort:
    DPUSH $-1
    jmp forth_throw

# ---------- drop_partial_header ----------
# After an abort, LATEST can be a HALF-BUILT definition: `:` built the header
# on an earlier input line, so the per-line recovery snapshot points AT it
# rather than before it. Nothing can ever complete it and FIND can never see
# it (F_HIDDEN is set), but leaving it as LATEST makes every "is a definition
# open?" test answer yes forever — the REPL's ok suppression and the Ctrl-D
# guard both read that bit. Unlink it and give the space back.
# Safe because only `:`/`:noname` set F_HIDDEN and only `;` clears it, so
# hidden ⇒ incomplete. Call this ONLY on abort paths: during a live `[ ... ]`
# inside a definition, STATE is 0 and the header is legitimately still hidden.
# Clobbers RCX, RDX.
.global drop_partial_header
drop_partial_header:
    call tail_reset
    testb $F_HIDDEN, 8(%r12)
    jz .Ldph_done
    lea dict_open(%rip), %rdx       # to where build_header found things
    jmp dict_restore
.Ldph_done:
    ret

# QUIT ( -- ) ( R: i*x -- )  Reset return stack, enter interpreter loop.
.balign 16
.global forth_quit
forth_quit:
    mov rp0(%rip), %rsp             # reset return stack
    mov %fs:lp0@tpoff, %rax         # and the locals stack with it
    mov %rax, %fs:lp@tpoff
    call drop_partial_header        # ABORT/THROW abandons any open definition
    movq $0, state(%rip)            # reset compile state
    movq $0, locals_count(%rip)     # ...and the names it declared
    movq $0, in_load(%rip)          # ...and any abandoned loader frame
    movq $0, source_id(%rip)        # ...and its SOURCE-ID, or EVALUATE's
    movq $0, %fs:handler@tpoff          # frames died with the return stack
    jmp repl_loop

# ---------- Compiler Words ----------

# STATE ( -- a-addr )  Push address of STATE variable.
.balign 16
.global forth_state
forth_state:
    SAVE_TOP
    lea state(%rip), %r14
    ret

# (redef-quiet) ( -- a-addr )
# Address of the one-shot redefinition-warning skip flag. Internal: :e
# stores 1 here before opening its definition; build_header consumes it.
.balign 16
.global forth_redef_quiet
forth_redef_quiet:
    SAVE_TOP
    lea redef_quiet(%rip), %r14
    ret

# (optimize) ( -- a-addr )
# Address of the flag compile_word reads: true lets a word compile the way its
# type allows, false makes every reference a plain call.
.balign 16
.global forth_optimize
forth_optimize:
    SAVE_TOP
    lea optimize(%rip), %r14
    ret

# ---------- compiler_state_save / compiler_state_restore (internal) ----------
# Copy the compiler-state block (see "Compiler state" below) to or from the
# COMPILER_STATE_SIZE bytes at RDI. The registers and the data stack are the
# caller's to keep; the comment at the block lists them.
# Clobbers RCX, RSI, RDI.
.global compiler_state_save
compiler_state_save:
    lea compiler_state(%rip), %rsi
    jmp 1f
.global compiler_state_restore
compiler_state_restore:
    mov %rdi, %rsi
    lea compiler_state(%rip), %rdi
1:  mov $(COMPILER_STATE_SIZE / 8), %ecx
    cld
    rep movsq
    ret

# [ ( -- )  Switch to interpret mode.  IMMEDIATE.
.balign 16
.global forth_left_bracket
forth_left_bracket:
    movq $0, state(%rip)
    ret

# ] ( -- )  Switch to compile mode -- inside a definition, where `[` left it.
# With no definition open there is nothing to compile INTO: what followed
# used to be compiled into dictionary space no word would ever reach, and the
# only symptom was the `...` prompt. Refused instead, as an interpret-mode
# error: the dictionary and the data stack are left exactly as they were.
# "A definition is open" is LATEST's F_HIDDEN, not STATE -- STATE is 0 here
# by construction, since `[` is how one gets to type `]`.
.balign 16
.global forth_right_bracket
forth_right_bracket:
    testb $F_HIDDEN, 8(%r12)
    jz .Lrb_no_def
    movq $-1, state(%rip)
    ret
.Lrb_no_def:
    lea msg_no_def(%rip), %rax      # "no definition is open: ]"
    mov %rax, err_pfx_addr(%rip)
    movq $msg_no_def_len, err_pfx_len(%rip)
    jmp .Lcf_longjmp

# LITERAL ( x -- )  Compile a literal at compile time.  IMMEDIATE+COMPILE_ONLY.
# Takes x from the data stack and compiles an immediate push into the current
# definition -- no call, no inline cell (see compile_literal_imm).
.balign 16
.global forth_literal
forth_literal:
    DPOP %rax
    call compile_number
    jmp wait_settle

# ['] ( "<spaces>name" -- )  Compile xt as literal.  IMMEDIATE+COMPILE_ONLY.
# Same as ' but always compiles (compile-only).
.balign 16
.global forth_bracket_tick
forth_bracket_tick:
    call forth_parse_word           # ( -- c-addr u )
    call forth_find                 # ( c-addr u -- xt flag | c-addr u 0 )
    test %r14, %r14                 # flag
    jz .Lbt_not_found
    DROPN 1                         # drop flag
    DPOP %rax                       # xt
    call compile_literal            # xt: keep the annotated form (see ')
    ret
.Lbt_not_found:
    DROPN 3                         # drop flag, u, c-addr
    DPUSH $0                        # push 0 (invalid xt)
    ret

# [CHAR] ( "<spaces>name" -- )  Compile char value as literal.  IMMEDIATE+COMPILE_ONLY.
.balign 16
.global forth_bracket_char
forth_bracket_char:
    call forth_parse_word           # ( -- c-addr u )
    mov %r14, %rdx                  # u (top)
    mov (%r15), %rax                # c-addr
    DROPN 2                         # drop c-addr and u
    test %rdx, %rdx
    jz .Lbc_zero                    # no word → compile 0 (do NOT deref c-addr)
    movzbl (%rax), %eax             # first character
    jmp .Lbc_compile
.Lbc_zero:
    xor %eax, %eax
.Lbc_compile:
    call compile_number             # compile char as an immediate
    jmp wait_settle

# EXIT ( -- )  Compile a return instruction.  IMMEDIATE+COMPILE_ONLY.
.balign 16
.global forth_exit
forth_exit:
    # Every open loop has to have been unlooped by now, or the return takes a
    # loop's index for its address.
    mov do_depth(%rip), %rax
    cmp %rax, tail_unloops(%rip)
    je 1f
    movq $1, tail_unclean(%rip)
1:  xor %edx, %edx
    jmp compile_return              # an early exit leaves through the same door
                                    #   as `;` -- but the names stay in scope,
                                    #   since the definition is still open

# COMPILE, ( xt -- )  Compile a call to xt into the current definition.
.balign 16
.global forth_compile_comma
forth_compile_comma:
    DPOP %rax
    xor %edx, %edx                  # an xt alone: no header, so a plain call
    jmp compile_word                # tail call

# (compile-name) ( nt -- )  Compile a reference to the word with this header.
# What POSTPONE of a non-immediate word leaves to be run.
.balign 16
.global forth_compile_name
forth_compile_name:
    DPOP %rdx
    mov %rdx, %rax
    call meta_from_entry            # RAX = its metadata block; clobbers RCX
    mov -12(%rax), %rax             # CodePtr = xt
    jmp compile_word                # tail call

# POSTPONE ( "<spaces>name" -- )  IMMEDIATE+COMPILE_ONLY.
# If the word is IMMEDIATE: compile a CALL to it (so it runs at runtime).
# If non-immediate: compile code that will compile a reference to it at runtime.
# This is: compile LITERAL(header) + compile CALL(forth_compile_name)
# It carries the header and not the xt, so the reference it defers compiles by
# the word's type, like any other.
.balign 16
.global forth_postpone
forth_postpone:
    push %rbx
    call forth_parse_word           # ( -- c-addr u )
    call forth_find                 # ( c-addr u -- xt flag | c-addr u 0 )
    test %r14, %r14                 # flag
    jz .Lpostpone_not_found
    mov %r14, %rbx                  # save flag
    DROPN 1                         # drop flag
    DPOP %rax                       # xt

    # Is it IMMEDIATE? (flag == 1 or flag == 2)
    cmpq $1, %rbx
    je .Lpostpone_immediate
    cmpq $2, %rbx
    je .Lpostpone_immediate

    # Non-immediate: compile LITERAL(header) + CALL(forth_compile_name)
    mov %rdx, %rax                  # the header, from FIND
    call compile_literal            # keep the annotated form (see ')
    lea forth_compile_name(%rip), %rax
    call compile_call_tail
    pop %rbx
    ret

.Lpostpone_immediate:
    # IMMEDIATE: just compile a reference to it (RDX = its header, from FIND)
    call compile_word
    pop %rbx
    ret

.Lpostpone_not_found:
    # Word not found — set error and abort
    DROPN 1                         # drop 0 flag
    # c-addr and u are still on stack — set error token
    mov %r14, err_token_len(%rip)   # u
    mov (%r15), %rax            # c-addr
    mov %rax, err_token_addr(%rip)
    DROPN 2             # drop c-addr and u
    pop %rbx
    jmp .Lcf_abort

# ---------- TYPE ----------

# TYPE ( c-addr u -- ) — write string to stdout
.balign 16
.global forth_type
forth_type:
    mov %r14, %rdx                  # u (length)
    mov (%r15), %rsi                # c-addr
    DROPN 2                         # pop both
    call platform_write
    ret

# ---------- PICK ----------

# PICK ( xu ... x1 x0 u -- xu ... x1 x0 xu )
# Copy the u-th item (0-indexed: 0 pick = dup).
.balign 16
.global forth_pick
forth_pick:
    NEED 1
    mov CELL(%r15,%r14,CELL), %rax  # are there u+2 items?
    mov (%r15,%r14,CELL), %r14      # xu: u+1 below u, which was the top
.Lforth_pick_end:
    ret

# ROLL ( xu xu-1 ... x0 u -- xu-1 ... x0 xu )
# Move the u-th item to the top (0-indexed: 1 roll = swap, 2 roll = rot).
# The items above it move down by one, from the top: each cell is read before it
# is written, so a u that is deeper than the stack runs into the guard page
# without having written outside the stack.
.balign 16
.global forth_roll
forth_roll:
    DPOP %rcx                       # u
    mov (%r15,%rcx,CELL), %rax      # are there u+1 items?
    xor %edx, %edx                  # k = 0, the second item
    jmp 2f
1:  mov (%r15,%rdx,CELL), %rax      # put down the item in hand, take up the next
    mov %r14, (%r15,%rdx,CELL)
    mov %rax, %r14
    inc %rdx
2:  cmp %rcx, %rdx
    jb 1b                           # up to and including where xu was
    ret
# ---------- S" and ." ----------

# The text of a string in a definition is not in its code. It goes to the string
# space, each text followed by a zero byte, and what the code holds is numbers: for
# S" the address and the length, for C" the address of the count.

# string_lay — copy a text to the string space: RSI = its address, RAX = its
# length. Returns RAX = where it is now.  Clobbers RCX, RDX, RSI, RDI.
# The text may already lie at string_here, as (str-room) has it put together.
string_lay:
    mov string_here(%rip), %rdi
    mov string_limit(%rip), %rcx
    sub %rdi, %rcx                  # room left
    cmp %rcx, %rax                  # unsigned, and it needs one more byte
    jae string_full
    mov %rax, %rcx
    mov %rdi, %rax
    cld
    rep movsb
    movb $0, (%rdi)
    inc %rdi
    mov %rdi, string_here(%rip)     # last: until now it was free space
    ret

# S" compile helper — shared by S" and ."
# Parses input for closing ", and compiles the text as compile_string does.
compile_s_quote:
    push %rbx
    push %rbp
    mov source_addr(%rip), %rsi
    mov to_in(%rip), %rbx       # current parse position
    mov source_len(%rip), %rcx
    cmp %rcx, %rbx
    jge .Lsq_empty              # to_in >= source_len → no input
    # Skip the space that ends a name just read, as WORD does: see (name-end?).
    # Anywhere else, as when one word runs S" twice, a space is text.
    lea (%rsi,%rbx), %rax
    cmp name_end(%rip), %rax
    jne .Lsq_scan
    cmpb $32, (%rsi,%rbx)
    jne .Lsq_scan
    inc %rbx
.Lsq_scan:
    # Find closing "
    mov %rbx, %rbp              # RBP = string start in input
.Lsq_scan_loop:
    cmp %rcx, %rbx
    jge .Lsq_no_close           # to_in >= source_len → no closing "
    cmpb $'"', (%rsi,%rbx)
    je .Lsq_found
    inc %rbx
    jmp .Lsq_scan_loop
.Lsq_found:
    # RBP = start of string, RBX = position of closing "
    mov %rbx, %rax
    sub %rbp, %rax              # RAX = string length
    lea 1(%rbx), %rbx
    mov %rbx, to_in(%rip)      # advance to_in past closing "
    add %rbp, %rsi              # RSI = source string addr
    pop %rbp
    pop %rbx
    # fall through

# compile_string — compile a string: its text to the string space, its address
# and length as two numbers, which may wait for the next word as any other does.
# RSI = its address, RAX = its length.
# Clobbers RAX, RCX, RDX, RSI, RDI.
compile_string:
    push %rax                       # the length
    call string_lay
    call compile_number             # the address
    pop %rax
    jmp compile_number
.Lsq_empty:
.Lsq_no_close:
    # No closing quote — abort compilation
    pop %rbp
    pop %rbx
    lea sq_unterminated_name(%rip), %rax
    mov %rax, err_token_addr(%rip)
    movq $sq_unterminated_name_len, err_token_len(%rip)
    jmp .Lcf_abort

# (string,) ( c-addr u -- )  Compile a string that is already in memory, as S"
# compiles the text it parses. For S\" in core.fs.
.balign 16
.global forth_string_comma
forth_string_comma:
    mov %r14, %rax                  # u
    mov (%r15), %rsi                # c-addr
    DROPN 2
    call compile_string
    jmp wait_settle

# (str,) ( c-addr u -- c-addr' )  Copy a text to the string space, and say where
# it is. For C" in core.fs.
.balign 16
.global forth_str_comma
forth_str_comma:
    NEED 2
    mov %r14, %rax                  # u
    mov (%r15), %rsi                # c-addr
    add $CELL, %r15                 # one off, and c-addr' replaces the other
    call string_lay
    mov %rax, %r14
    ret

# (str-room) ( u -- c-addr )  The free part of the string space, where a text of
# up to u bytes can be put together for (string,) or (str,) to take. No room for
# it is the error that laying it down would be.
.balign 16
.global forth_str_room
forth_str_room:
    NEED 1
    mov string_here(%rip), %rax
    mov string_limit(%rip), %rcx
    sub %rax, %rcx
    cmp %rcx, %r14
    jae string_full
    mov %rax, %r14
    ret

# (strings) ( -- c-addr u )  The part of the string space that is in use. For DIS
# and the tests.
.balign 16
.global forth_strings
forth_strings:
    mov string_base(%rip), %rax
    mov string_here(%rip), %rcx
    sub %rax, %rcx
    DPUSH %rax
    DPUSH %rcx
    ret

# ---------- Code laid by hand ----------

# (code-here) ( -- addr )  Where the next instruction goes.
.balign 16
.global forth_code_here
forth_code_here:
    DPUSH %r13
    ret

# (code,) ( x u -- )  Lay the low u bytes of x, the lowest first, as code. u is 0
# to 8, and is not checked. With 0 nothing is laid, and an open definition counts
# as holding code by hand all the same. Not listed by HELP: `,` and `c,` are for
# data.
.balign 16
.global forth_code_comma
forth_code_comma:
    CHECK_CODE 8
    TAIL_BY_HAND
    mov %r14, %rcx                  # u
    mov (%r15), %rax                # x
    DROPN 2
.Lcode_comma_next:
    test %rcx, %rcx
    jz .Lcode_comma_done
    mov %al, (%r13)
    inc %r13
    shr $8, %rax
    dec %rcx
    jmp .Lcode_comma_next
.Lcode_comma_done:
    ret

# (regions) ( -- addr )  The region table, for tools and tests: eight cells, the
# start and the end of code, strings, data and headers. The ninth is dict_chains.
.balign 16
.global forth_regions
forth_regions:
    lea code_base(%rip), %rax
    DPUSH %rax
    ret

# (header-here) ( -- addr )  Where the next header goes, for tools and tests.
.balign 16
.global forth_header_here
forth_header_here:
    mov header_here(%rip), %rax
    DPUSH %rax
    ret

# S" ( -- c-addr u )  IMMEDIATE, COMPILE_ONLY
.balign 16
.global forth_s_quote
forth_s_quote:
    call compile_s_quote
    jmp wait_settle

# ." ( -- )  IMMEDIATE, COMPILE_ONLY
# Like S" but also compiles CALL forth_type after the string.
.balign 16
.global forth_dot_quote
forth_dot_quote:
    call compile_s_quote
    call wait_flush                 # TYPE takes them from the stack
    lea forth_type(%rip), %rax
    call compile_call_tail
    ret

# ---------- DO / LOOP / +LOOP / I / J / UNLOOP ----------
# All IMMEDIATE + COMPILE_ONLY. They compile the code of a counted loop in place.
#
# While a loop runs its two numbers are in registers:
#
#   RBP = offset = limit - 2^63
#   RBX = biased = index - offset
#
# So the index is RBX + RBP, and RBX goes over from the largest number to the
# smallest just where the index goes from limit-1 to limit. That is an overflow, in
# either direction, and it is the end of the loop: one add and one branch.
#
# DO saves the two registers on the return stack before it loads them, and every way
# out of the loop takes them back: the end of LOOP and +LOOP, LEAVE and UNLOOP. So
# they belong to the innermost loop that is running, in whichever word that is, and
# to a definition they are callee-saved, as they are in the SysV ABI. Every
# primitive has to leave them as they were, too: tests/check_kept_registers.py.
#
# Return stack during a loop, two cells: [RSP] = RBX and [RSP+8] = RBP of the loop
# around it, which J adds up.

# lay_code — copy ECX bytes of code from RSI to the code pointer.
# Clobbers RCX, RSI, RDI.
lay_code:
    mov %r13, %rdi
    cld
    rep movsb
    mov %rdi, %r13
    ret

# compile_do_inline — emit the code of DO and ?DO (39 bytes). It branches before it
# saves the registers, so a loop with equal bounds is skipped with nothing to undo.
# Returns: RAX = address of JE offset field (for LOOP to patch).
compile_do_inline:
    CHECK_CODE .Ldo_code_end-.Ldo_code
    lea .Ldo_code_skip-.Ldo_code(%r13), %rax
    lea .Ldo_code(%rip), %rsi
    mov $.Ldo_code_end - .Ldo_code, %ecx
    jmp lay_code
.Ldo_code:
    mov %r14, %rax                  # index
    mov (%r15), %rdx                # limit
    mov CELL(%r15), %r14            # the new top
    add $2*CELL, %r15
    cmp %rax, %rdx
    .byte 0x0F, 0x84                # je rel32: skip if equal
.Ldo_code_skip:
    .long 0
    push %rbp
    push %rbx
    mov %rdx, %rbp
    btc $63, %rbp                   # offset = limit - 2^63
    mov %rax, %rbx
    sub %rbp, %rbx                  # biased = index - offset
.Ldo_code_end:

# compile_do — the same for DO and ?DO when the limit and the start are items that wait, or
# the start does: they are taken from where they are. What is under them is written out in
# front of the compare. One in a register or a cell has to live through that, and gets a
# register for itself, which is not R14.
#   cmp start, limit ; je skip ; push %rbp ; push %rbx
#   mov limit, %rbp ; btc $63, %rbp ; mov start, %rbx ; sub %rbp, %rbx
# Returns RAX as compile_do_inline does.
compile_do:
    cmpq $0, optimize(%rip)
    je compile_do_inline
    call wait_flag
    call wait_room
    cmpq $0, wait_count(%rip)
    je 1f
    call wait_ready
    cmpq $0, wait_count(%rip)
    jne 2f
1:  call wait_flush
    jmp compile_do_inline
2:  push %rbx
    push %rbp
    call lay_late
    mov $2, %ecx
    call operands
    mov %rbx, %rsi                  # no probe: if others wait under them, they are there,
    call own_low                    #   and if none does, the load of the new top is it
    lea 16(%rbx), %rsi
    call own_low
    pushq 24(%rbx)
    pushq 16(%rbx)
    pushq 8(%rbx)
    pushq (%rbx)
    subq $2, wait_count(%rip)
    call wait_flush
    call wait_room
    pop %rax
    pop %r10
    mov $2, %r9d
    call do_operand
    mov %r9d, %ebp                  # the register of the limit
    pop %rax
    pop %r10
    xor %r9d, %r9d
    call do_operand
    mov %r9d, %ebx                  # and of the start
    mov %ebp, %r9d
    mov %ebx, %r11d
    mov $0x3B + OP_W, %edx          # cmp start, limit
    call lay_rr
    movw $0x840F, (%r13)            # je rel32: skip if equal
    movl $0, 2(%r13)
    lea 2(%r13), %rax
    push %rax
    movw $0x5355, 6(%r13)           # push %rbp ; push %rbx
    add $8, %r13
    mov $5, %r9d
    mov %ebp, %r11d
    mov $0x8B + OP_W, %edx          # mov limit, %rbp
    call lay_rr
    movl $0xFDBA0F48, (%r13)        # btc $63, %rbp
    movb $0x3F, 4(%r13)
    add $5, %r13
    mov $3, %r9d
    mov %ebx, %r11d
    call lay_rr                     # mov start, %rbx
    movl $0xEB2948, (%r13)          # sub %rbp, %rbx
    add $3, %r13
    pop %rax
    pop %rbp
    pop %rbx
    ret

# do_operand — the item RAX, R10 is in a register, with nothing to add: R9 is that. Or else it
# is known, or an index, and it is made in the register R9.  Clobbers RAX, RCX, R8, R10, R11.
do_operand:
    testb $WAIT_REG, %r10b
    jz lay_to
    mov %r10d, %r9d
    shr $WAIT_REG_AT, %r9d
    ret

# own_low — own, for one of the registers for items and not R14. Nothing for an item that is
# known, or an index.  Clobbers RAX, RCX, R8, R9, R10, R11.
own_low:
    testb $WAIT_REG + WAIT_CELL, 8(%rsi)
    jz 3f
    call reg_own
    jne 1f
    cmp $14, %r9d
    jne 2f
1:  call regs_free
    bsf %r8d, %r9d
2:  mov (%rsi), %rax
    mov 8(%rsi), %r10
    call lay_to
    jmp item_in
3:  ret

# What LOOP and +LOOP add. The branch after it goes by the overflow of the ADD, and
# neither MOV nor LEA changes the flags.
.Lloop_code:
    add $1, %rbx
.Lloop_code_end:
.Lplus_loop_code:
    add %r14, %rbx
    mov (%r15), %r14                # the step comes off
    lea CELL(%r15), %r15
.Lplus_loop_code_end:

# The registers of the loop around come back: UNLOOP, and the end of a loop.
.equ UNLOOP_CODE, 0x5D5B            # pop %rbx ; pop %rbp

# lay_step — add $RCX, %rbx, for a +LOOP that knows its step: 4 bytes if that fits a
# signed byte, 7 if it fits 32 bits, or 13 through RAX. The flags are those of adding
# the number, however it is written.  Clobbers RDX.
lay_step:
    movsbq %cl, %rdx
    cmp %rcx, %rdx
    jne 1f
    movl $0x00C38348, (%r13)
    movb %cl, 3(%r13)
    add $4, %r13
    ret
1:  movslq %ecx, %rdx
    cmp %rcx, %rdx
    jne 2f
    movl $0x00C38148, (%r13)
    mov %ecx, 3(%r13)
    add $7, %r13
    ret
2:  movw $0xB848, (%r13)            # mov $imm64, %rax
    mov %rcx, 2(%r13)
    movl $0x00C30148, 10(%r13)      # add %rax, %rbx
    add $13, %r13
    ret

# compile_loop_end — emit the end of a loop: the bytes at RSI, ECX of them (.Lloop_code
# or .Lplus_loop_code), the branch back and what the loop does when it is over. With
# RSI = 0 it is a +LOOP by the known step RCX. LOOP is 12 bytes, +LOOP 18, or with a
# known step 12, 15 or 21.  Input: RAX = loop body address (backward target).
compile_loop_end:
    push %rcx
    CHECK_CODE 21
    pop %rcx
    test %rsi, %rsi
    jnz 1f
    call lay_step
    jmp 2f
1:  call lay_code
2:  movw $0x810F, 0(%r13)           # jno rel32
    lea 6(%r13), %rcx               # address after it
    sub %rcx, %rax                  # offset = target - after
    mov %eax, 2(%r13)
    movw $UNLOOP_CODE, 6(%r13)
    add $8, %r13
    ret

# ---------- Items carried round a loop ----------
# A loop whose body is one block has its items in registers from one round to the next. The
# body is compiled twice. While it is compiled as any other code, what comes into the block
# is noted (carry_note): each item that joins the queue and each primitive. At the end of
# the loop the queue says which cells it leaves changed, and carry_reads which ones it has
# read. Then carry_loop goes back to the head, lays down a load for each of those cells, and
# compiles what is noted again, with those items in registers to begin with. Behind that each
# is put back in the register it had, and what has changed is stored once the loop is over:
#
#   <DO>                            up to the PUSHes: a loop with no round is past by now
#   mov n(%r15), %rax               the probe, if it is not known that the items are there
#   mov n(%r15), reg                each item that the body reads or changes
# head:
#   <the body>
#   mov reg, reg                    where the body has left it elsewhere
#   add step, %rbx ; jno head
#   mov reg, n(%r15)                each that it changes
#   pop %rbx ; pop %rbp
#
# A load in front of the loop may find too few items on the stack. So may the body, but it
# can have stored something by then, or have run into a bad address. So a cell is loaded in
# front only if the items down to it are known to be there, before DO or in the body before
# its first load or store at an address (carry_access). If a cell that is changed is not one
# of those, or anything else does not fit, the loop stays as it was compiled first.
#
# Locals are carried in the same way. A reference and a `to` are noted, and the second time
# each local that the loop has in a register is an item too: a reference is a copy of it, and
# `to` puts another in its place. These items are beside the queue, the oldest of those that
# are held (wait_held), so whatever looks for a register that is in use sees them. If it has
# not been read before the first `to` it is not loaded in front of the loop. What `to` has
# changed goes back to the frame when the loop is over:
#
#   mov n(%rsp), reg                in front, with the loads of the cells: each local that is
#   ...                             read before it is changed
#   mov reg, n(%rsp)                behind the loop, with the stores of the cells: each that
#                                   `to` changes
#
# Those that are used most come first (carry_choose). If the body runs out of registers, the
# last of them stays in the frame and the body is compiled once more, and so on (.Lcl_fewer).
#
# carry_on is cleared by all that ends a block or has a program's code run: wait_write,
# TAIL_FLOW, an immediate word, the end of a typed line, copy_word. Code that something else
# lays down moves the code pointer away from carry_at.
.equ CARRY_NOTE, 1                  # the body is being noted
.equ CARRY_LAY,  2                  # it is compiled again, with items in registers
.equ CARRY_WHOLE, 4                 # with one of those: it is no loop, but all that comes
                                    #   after {: (whole_begin)
.equ CARRY_MAX,  64                 # more than this in a body, and it is not noted
.equ CARRY_DEEP, 6                  # the deepest cell that is carried: the queue has room
                                    #   for one more
.equ CARRY_CELLS, 5                 # so many cells of the stack are loaded for it, at most
.equ NOTE_FETCH, 0x40               # noted in place of a type: a reference to a local...
.equ NOTE_STORE, 0x80               # ...and a `to`. The value is the local's number

# carry_note — RAX, RDX: a primitive's xt and header.
# carry_note_item — RAX, RCX: an item's value and type.  Change no register but the flags.
carry_note_item:
    push %rdx
    mov %rcx, %rdx
    call carry_note
    pop %rdx
    ret
carry_note:
    testb $CARRY_NOTE, carry_on(%rip)
    jz 9f
    cmp %r13, carry_at(%rip)
    jne 8f
    cmpq $CARRY_MAX, carry_count(%rip)
    jae 8f
    push %rcx
    push %rsi
    mov carry_count(%rip), %rcx
    shl $4, %rcx
    lea carry_items(%rip), %rsi
    mov %rax, (%rsi,%rcx)
    mov %rdx, 8(%rsi,%rcx)
    incq carry_count(%rip)
    pop %rsi
    pop %rcx
9:  ret
8:  movq $0, carry_on(%rip)
    ret

# carry_read — the body reads cell RAX.  Changes no register but the flags.
carry_read:
    cmp $64, %rax
    jae 1f
    bts %rax, carry_reads(%rip)
1:  ret

# carry_known — RAX = how many of the items that were there at the head of the loop are known
# to be, if the next word needs RCX.  Changes no other register.
carry_known:
    push %rcx
    cmp %r13, depth_at(%rip)
    jne 1f
    cmp depth_known(%rip), %rcx
    cmovb depth_known(%rip), %rcx
1:  mov %rcx, %rax
    add wait_taken(%rip), %rax
    sub wait_count(%rip), %rax
    pop %rcx
    ret

# carry_access — EDI = the K_ code of a word that needs RCX items. If it is the first in the
# body to use an address, note what is known by then: its own probe comes before that. A load
# from the data region cannot fault, and does not count.  Changes no register but the flags.
carry_access:
    cmpq $CARRY_NOTE, carry_on(%rip)
    jne 9f
    cmpq $0, carry_seen(%rip)
    jne 9f
    cmp $K_FETCH, %edi
    jb 9f
    cmp $K_TWO_STORE, %edi
    ja 9f
    push %rax
    push %rsi
    cmp $K_LFETCH, %edi
    jbe 1f
    cmp $K_TWO_FETCH, %edi
    jne 2f
1:  call known_top
    jae 2f
    cmpq $WAIT_ADDRESS, 8(%rsi)
    jne 2f
    cmp data_base(%rip), %rax
    jb 2f
    add $2*CELL, %rax
    cmp data_limit(%rip), %rax
    jbe 3f
2:  movq $1, carry_seen(%rip)
    call carry_known
    cmp carry_sure(%rip), %rax
    jle 3f
    mov %rax, carry_sure(%rip)
3:  pop %rsi
    pop %rax
9:  ret

# carry_before — in front of DO: carry_sure = how many items are known to be under its two.
# carry_begin — behind it: the body begins here.  Neither changes a register but the flags.
carry_before:
    push %rax
    xor %eax, %eax
    call wait_flag
    cmp %r13, depth_at(%rip)
    cmove depth_known(%rip), %rax
    sub $2, %rax
    jns 1f
    xor %eax, %eax
1:  mov %rax, carry_sure(%rip)
    mov %rax, carry_under(%rip)
    pop %rax
    ret
carry_begin:
    movq $0, carry_on(%rip)
    cmpq $0, optimize(%rip)
    je 1f
    cmpq $0, wait_direct(%rip)      # a program runs it, and lays down the rest
    je 1f
    movq $CARRY_NOTE, carry_on(%rip)
    mov %r13, carry_head(%rip)
    mov %r13, carry_at(%rip)
    movq $0, carry_seen(%rip)
    movq $0, carry_reads(%rip)
    movq $0, carry_count(%rip)
1:  ret

# carry_replay — compile again what is noted.  Clobbers all but RBX, RBP, R12, R14, R15.
carry_replay:
    push %rbx
    push %rbp
    lea carry_items(%rip), %rbx
    mov carry_count(%rip), %rbp
1:  dec %rbp
    js 3f
    mov (%rbx), %rax
    mov 8(%rbx), %rdx
    add $16, %rbx
    xor %ecx, %ecx
    test %rbp, %rbp
    jz 5f
    cmpq $NOTE_STORE, 8(%rbx)
    sete %cl
5:  mov %rcx, carry_to(%rip)
    cmp $1 << (WAIT_REG_AT + 4), %rdx       # a type, or the address of a header?
    jb 2f
    xor %esi, %esi
    call lay_known_word
    jmp 1b
2:  mov %rdx, %rcx
    test $NOTE_FETCH + NOTE_STORE, %cl
    jnz 4f
    call push_item
    jmp 1b
4:  call carry_local
    jmp 1b
3:  pop %rbp
    pop %rbx
    ret

# carry_local — in carry_replay: a reference to local RAX or a `to`, as ECX says. RBX = what is
# noted behind it, and RBP = how much that is.  Clobbers all but RBX, RBP, R12, R14, R15.
carry_local:
    push %rcx
    call wait_flag                  # it may want a register: before one gets free
    lea carry_number(%rip), %rcx
    lea wait_items(%rip), %rdi
    xor %edx, %edx
1:  cmp carry_locals(%rip), %rdx
    jae 7f
    sub $16, %rdi                   # RDI = where its item is
    cmp %al, (%rcx,%rdx)
    je 2f
    inc %edx
    jmp 1b
2:  pop %rcx
    cmp $NOTE_STORE, %ecx
    je 5f
    # If the next thing it is used for is a `to`, this reference has the last use of the
    # value, and may have its register. A loop has another round, so there it does not if
    # there is nothing.
    mov %rbx, %rsi
    mov %rbp, %rdx
    call local_next
    cmp $NOTE_FETCH, %ecx
    je 4f
    test %ecx, %ecx
    jnz 3f
    testb $CARRY_WHOLE, carry_on(%rip)
    jz 4f
3:  mov (%rdi), %rax
    mov 8(%rdi), %rcx
    movq $0, (%rdi)                 # nothing, until then: a number has no register
    movq $WAIT_NUMBER, 8(%rdi)
    jmp push_item
4:  mov (%rdi), %rax
    mov 8(%rdi), %rcx
    jmp push_item
5:  push %rbx
    push %rbp
    push %rax
    push %rdi
    call wait_room
    mov $1, %ecx
    mov $-1, %rdx
    call depth_step
    jae 6f
    call lay_late
    call lay_probe
6:  mov $1, %ecx
    call operands
    pop %rdi
    pop %rax
    movups (%rbx), %xmm0
    movups %xmm0, (%rdi)
    decq wait_count(%rip)
    DEPTH_MARK
    pop %rbp
    pop %rbx
    testb $CARRY_WHOLE, carry_on(%rip)
    jz 8f
    mov %rbx, %rsi
    mov %rbp, %rdx
# local_unread — nothing in the local at RDI, if local RAX is not read before the next `to` in
# the RDX things noted from RSI on: then it keeps no register.  Clobbers RCX, RDX, RSI.
local_unread:
    call local_next
    cmp $NOTE_FETCH, %ecx
    je 8f
    movq $0, (%rdi)
    movq $WAIT_NUMBER, 8(%rdi)
8:  ret
7:  pop %rcx                        # it is in the frame
    cmp $NOTE_STORE, %ecx
    je lay_local_store
    jmp lay_local_fetch

# local_next — ECX = what comes first for local RAX in the RDX things noted from RSI on:
# NOTE_FETCH, NOTE_STORE, or 0 for neither.  Clobbers RDX, RSI.
local_next:
    dec %rdx
    js 2f
    mov 8(%rsi), %rcx
    add $16, %rsi
    cmp $NOTE_STORE, %rcx
    je 1f
    cmp $NOTE_FETCH, %rcx
    jne local_next
1:  cmp %rax, -16(%rsi)
    jne local_next
    ret
2:  xor %ecx, %ecx
    ret

# carry_choose — which locals the body uses: carry_total = how many, carry_number = the number
# of each, the one that is used most first, and of two the one that came to it first. In
# carry_first bit n is set if local n is read before the first `to`, and in carry_set if there
# is a `to`.  Changes no register but the flags.
carry_choose:
    push %rax
    push %rcx
    push %rdx
    push %rsi
    push %rdi
    push %r8
    push %r9
    movq $0, carry_total(%rip)
    movq $0, carry_first(%rip)
    movq $0, carry_set(%rip)
    lea carry_number(%rip), %rdi
    lea carry_uses(%rip), %r8
    lea carry_items(%rip), %rsi
    mov carry_count(%rip), %r9
1:  dec %r9
    js 9f
    mov (%rsi), %rax
    mov 8(%rsi), %rdx
    add $16, %rsi
    cmp $NOTE_FETCH, %rdx
    je 2f
    cmp $NOTE_STORE, %rdx
    jne 1b
    bts %rax, carry_set(%rip)
2:  xor %ecx, %ecx
3:  cmp carry_total(%rip), %rcx
    je 4f
    cmp %al, (%rdi,%rcx)
    je 5f
    inc %ecx
    jmp 3b
4:  incq carry_total(%rip)
    movb %al, (%rdi,%rcx)
    movb $0, (%r8,%rcx)
    cmp $NOTE_FETCH, %rdx
    jne 5f
    bts %rax, carry_first(%rip)
5:  incb (%r8,%rcx)
6:  test %ecx, %ecx                 # it goes in front of those that are used less
    jz 1b
    movb (%r8,%rcx), %al
    cmp %al, -1(%r8,%rcx)
    jae 1b
    xchgb %al, -1(%r8,%rcx)
    movb %al, (%r8,%rcx)
    movb (%rdi,%rcx), %al
    xchgb %al, -1(%rdi,%rcx)
    movb %al, (%rdi,%rcx)
    dec %ecx
    jmp 6b
9:  pop %r9
    pop %r8
    pop %rdi
    pop %rsi
    pop %rdx
    pop %rcx
    pop %rax
    ret

# carry_enter — in front of the loop: the locals that are read before they are changed. EDI =
# the registers that are free, a bit each. Each local gets its item. Returns the carry flag if
# there are too few registers.
# Clobbers RAX, RCX, RDX, RSI, R8, R9, R11.
carry_enter:
    lea wait_items(%rip), %rsi
    xor %edx, %edx
4:  cmp carry_want(%rip), %rdx
    jae 6f
    sub $16, %rsi
    lea carry_number(%rip), %rcx
    movzbl (%rcx,%rdx), %eax
    xor %r9d, %r9d                  # none, until there is a `to`
    bt %rax, carry_first(%rip)
    jnc 5f
    bsf %edi, %r9d
    jz 8f
    btr %r9d, %edi
    push %rdx
    shl $3, %eax
    mov $4, %r11d
    mov $0x8B + OP_W, %edx          # mov n(%rsp), reg
    call lay_rb
    pop %rdx
5:  lea carry_local_homes(%rip), %rcx
    movb %r9b, (%rcx,%rdx)
    movq $0, (%rsi)
    shl $WAIT_REG_AT, %r9d
    jz 7f
    or $WAIT_REG, %r9d
7:  mov %r9, 8(%rsi)
    inc %edx
    jmp 4b
6:  mov %rdx, carry_locals(%rip)
    mov %rdx, wait_held(%rip)
    clc
    ret
8:  stc
    ret

# carry_settle — at the end of the body: a register for each local that had none at the head, to
# be in when the loop is over. That is the one it is in, unless that is the place of another,
# or else one that is free. `jnz` if there is none.  Clobbers all but RBX, RBP, R12-R15.
carry_settle:
    call regs_used
    lea carry_homes(%rip), %rsi     # EDI = the registers that belong to something
    mov $1 << 14, %edi
    mov $MAX_WAITING, %ecx
1:  movzbl -1(%rsi,%rcx), %eax
    bts %eax, %edi
    dec %ecx
    jnz 1b
    lea carry_local_homes(%rip), %rsi
    mov carry_locals(%rip), %rcx
2:  dec %rcx
    js 3f
    movzbl (%rsi,%rcx), %eax
    bts %eax, %edi
    jmp 2b
3:  or %edi, %r8d                   # R8 = those, and the ones in use
    lea wait_items(%rip), %rdx
    xor %ecx, %ecx
4:  cmp carry_locals(%rip), %rcx
    je 8f
    sub $16, %rdx
    cmpb $0, (%rsi,%rcx)
    jne 7f
    mov 8(%rdx), %rax
    testb $WAIT_REG + WAIT_CELL, %al
    jz 5f
    shr $WAIT_REG_AT, %eax
    jz 5f
    bt %eax, %edi
    jnc 6f
5:  mov %r8d, %eax
    not %eax
    and $ITEM_REGS, %eax
    jz 9f
    bsf %eax, %eax
6:  bts %eax, %edi
    bts %eax, %r8d
    movb %al, (%rsi,%rcx)
7:  inc %ecx
    jmp 4b
8:  xor %eax, %eax
    ret
9:  test %rsp, %rsp
    ret

# carry_leave — behind the loop: each local that `to` has changed goes to the frame.
# Clobbers RAX, RCX, RDX, RSI, R8, R9, R11.
carry_leave:
    xor %esi, %esi
1:  cmp carry_locals(%rip), %rsi
    je 4f
    lea carry_number(%rip), %rcx
    movzbl (%rcx,%rsi), %eax
    bt %rax, carry_set(%rip)
    jnc 3f
    lea carry_local_homes(%rip), %rcx
    movzbl (%rcx,%rsi), %r9d
    shl $3, %eax
    mov $4, %r11d
    mov $0x89 + OP_W, %edx          # mov reg, n(%rsp)
    call lay_rb
3:  inc %esi
    jmp 1b
4:  ret

# carry_local_home — `je` if register R9 is the one that a local has all through the loop.
# Changes no register but the flags.
carry_local_home:
    push %rcx
    push %rsi
    lea carry_local_homes(%rip), %rsi
    mov carry_locals(%rip), %rcx
1:  dec %rcx
    js 2f
    cmpb %r9b, (%rsi,%rcx)
    jne 1b
2:  pop %rsi                        # DEC and CMP have left JNE for none
    pop %rcx
    ret

# carry_scan — what the body leaves of the RCX cells and the top that it has taken: R9 = the
# item behind those, RSI = the cells that hold another item than before, and in carry_reads
# the ones whose item is somewhere else.  Clobbers R8, R10, R11.
carry_scan:
    lea wait_items(%rip), %r9
    lea -1(%rcx), %r8               # the oldest is the deepest
    xor %esi, %esi
1:  test %r8, %r8
    js 4f
    testb $WAIT_CELL, 8(%r9)
    jz 2f
    mov (%r9), %r11
    cmp %r8, %r11
    je 3f
    cmp $64, %r11
    jae 2f
    bts %r11, carry_reads(%rip)
2:  test %r8, %r8                   # the top has R14, whatever it is
    jz 3f
    bts %r8, %rsi
3:  add $16, %r9
    dec %r8
    jmp 1b
4:  ret

# carry_home — R9 = the register that item ESI of all (items_all) has at the head of the loop, or
# 0 if it stays in its cell, and that is RCX. The locals come first.
carry_home:
    mov carry_locals(%rip), %rcx
    sub %rsi, %rcx
    jbe 2f
    lea carry_local_homes-1(%rip), %r9
    movzbl (%r9,%rcx), %r9d
    ret
2:  add wait_count(%rip), %rcx
    dec %rcx
    mov $14, %r9d
    jz 1f
    lea carry_homes(%rip), %r9
    movzbl (%r9,%rcx), %r9d
1:  ret

# carry_wanted — `jnz` if an item of those in EDI, but not number ESI, is in register R9. RBX =
# where the first of all is.  Clobbers RAX, RCX, R8.
carry_wanted:
    mov %rbx, %r8
    xor %ecx, %ecx
1:  cmp carry_end(%rip), %rcx
    je 3f
    cmp %esi, %ecx
    je 2f
    bt %ecx, %edi
    jnc 2f
    mov 8(%r8), %rax
    testb $WAIT_REG + WAIT_CELL, %al
    jz 2f
    shr $WAIT_REG_AT, %eax
    cmp %r9d, %eax
    je 4f
2:  add $16, %r8
    inc %ecx
    jmp 1b
3:  xor %ecx, %ecx
    ret
4:  test %rsp, %rsp
    ret

# carry_back — each item goes to the register it had at the head of the loop. What others are still
# to be read from is not written. If that holds up all that are left they go round in circles:
# then the register that one of them goes to is copied to RDX, for those that want it.
# `jnz` if one has to go to a cell. The locals are among them.  Clobbers all but R12, R14, R15.
carry_back:
    call items_all
    mov %r11, %rbx
    mov %rcx, carry_end(%rip)
    xor %edi, %edi                  # those that are still to go
    xor %esi, %esi
1:  cmp carry_end(%rip), %rsi
    jae 4f
    call item_at
    call carry_home
    test %r9d, %r9d
    jnz 2f
    testb $WAIT_CELL, %r10b         # RCX = the cell
    jz 9f
    cmp %rcx, %rax
    jne 9f
    jmp 3f
2:  mov %r9d, %ecx
    shl $WAIT_REG_AT, %ecx
    or $WAIT_REG, %ecx
    cmp %rcx, %r10
    jne 5f
    test %rax, %rax
    jz 3f                           # it is there
5:  bts %esi, %edi
3:  inc %esi
    jmp 1b
4:  test %edi, %edi
    jz 9f
    mov %edi, %ebp
    xor %esi, %esi
5:  bt %esi, %edi
    jnc 6f
    call carry_home
    call carry_wanted
    jnz 6f
    call item_at
    call lay_to
    btr %esi, %edi
6:  inc %esi
    cmp carry_end(%rip), %rsi
    jb 5b
    cmp %edi, %ebp
    jne 4b
    bsf %edi, %esi
    call carry_home
    mov %r9d, %ebp
    mov %r9d, %r11d
    mov $2, %r9d
    mov $0x8B + OP_W, %edx          # mov reg, %rdx
    call lay_rr
    xor %esi, %esi
7:  bt %esi, %edi
    jnc 8f
    call item_at
    testb $WAIT_REG + WAIT_CELL, %r10b
    jz 8f
    mov %r10d, %ecx
    shr $WAIT_REG_AT, %ecx
    cmp %ebp, %ecx
    jne 8f
    movb $2, 9(%r11)                # bits 8-15 of its type
8:  inc %esi
    cmp carry_end(%rip), %rsi
    jb 7b
    jmp 4b
9:  test %edi, %edi                 # none are left, or it stopped at one
    jnz 1f
    cmp carry_end(%rip), %rsi
    jae 2f
    test %rsp, %rsp
1:  ret
2:  xor %ecx, %ecx
    ret

# carry_loop — at LOOP, or with EDX = 1 at +LOOP: if the body is one block that has as many
# items at its end as at its start, compile it again as said above, with the end of the loop.
# Returns the carry flag and RSI = -1 if it did. If not, all is as it was, but a comparison
# that waited is a flag.  Clobbers RAX, RCX, RDX, RSI, RDI, R8-R11.
carry_loop:
    push %rbx
    push %rbp
    push %rdx                       # is there a step on top of the others?
    cmpq $CARRY_NOTE, carry_on(%rip)
    jne .Lcl_no
    cmpq $0, wait_direct(%rip)
    je .Lcl_no
    cmp %r13, carry_at(%rip)
    jne .Lcl_no
    mov carry_head(%rip), %rax
    cmp %rax, (%r15)                # what DO left for LOOP
    jne .Lcl_no
    cmpb $CF_DEST, %r14b
    jne .Lcl_no
    call wait_flag
    cmpq $0, wait_held(%rip)
    jne .Lcl_no
    mov wait_count(%rip), %rcx
    sub (%rsp), %rcx
    js .Lcl_no
    cmp wait_taken(%rip), %rcx
    jne .Lcl_no
    call carry_choose
    call carry_scan                 # RSI = what is changed
    mov %rcx, %rbx
    cmpq $0, (%rsp)
    je 2f
    cmpq $WAIT_CELL, 8(%r9)         # the step may be from a cell
    jne 1f
    mov (%r9), %rax
    call carry_read
1:  cmpq $WAIT_NUMBER, 8(%r9)
    je 2f
    jmp 3f
2:  mov carry_total(%rip), %rax     # nothing on the stack has to do with it, and no local
    or %rcx, %rax
    jz .Lcl_no
3:  cmpq $0, carry_seen(%rip)
    jne 4f
    xor %ecx, %ecx
    call carry_known
    cmp carry_sure(%rip), %rax
    jle 4f
    mov %rax, carry_sure(%rip)
4:  mov carry_sure(%rip), %rcx      # RDX = the cells that may be loaded in front
    mov $(2 << CARRY_DEEP) - 2, %edx
    cmp $CARRY_DEEP, %rcx
    jae 5f
    mov $2, %edx
    shl %cl, %edx
    sub $2, %edx
5:  mov %rdx, %rax
    not %rax
    test %rax, %rsi
    jnz .Lcl_no
    mov %rsi, carry_changed(%rip)
    and carry_reads(%rip), %rdx
    or %rsi, %rdx
    jz 6f
    bsr %rdx, %rax                  # RBX = how many items to begin with
    inc %rax
    cmp %rax, %rbx
    cmovb %rax, %rbx
6:  cmp $CARRY_DEEP + 1, %rbx
    ja .Lcl_no
    popcnt %rdx, %rax
    cmp $CARRY_CELLS, %rax
    ja .Lcl_no
    mov %rbx, carry_begins(%rip)
    mov %rdx, carry_load(%rip)
    mov carry_total(%rip), %rax
    mov $CARRY_LOCALS, %ecx
    cmp %rcx, %rax
    cmova %rcx, %rax
    mov %rax, carry_want(%rip)
    mov rs_note(%rip), %eax
    mov %rax, carry_rs(%rip)

.Lcl_try:                           # with carry_want of the locals in registers
    mov carry_begins(%rip), %rbx
    mov carry_load(%rip), %rbp      # RBP = the cells to load
    call wait_forget
    mov carry_rs(%rip), %rax        # the last try may have pushed something
    mov %rax, rs_note(%rip)
    mov carry_head(%rip), %r13
    call wait_room
    movq $CARRY_LAY, carry_on(%rip)
    xor %eax, %eax
    mov %rax, carry_homes(%rip)
    mov %rax, carry_homes+8(%rip)
    mov carry_sure(%rip), %rcx
    call carry_probe
    mov $ITEM_REGS, %edi            # those that are free
1:  dec %rbx
    js 4f
    jz 3f
    mov %rbx, %rax
    mov $WAIT_CELL, %ecx
    bt %rbx, %rbp
    jnc 2f
    bsf %edi, %r9d
    btr %r9d, %edi
    lea carry_homes(%rip), %rcx
    movb %r9b, (%rcx,%rbx)
    mov $0x8B + OP_W, %edx
    call lay_cell
    xor %eax, %eax
    mov %r9d, %ecx
    shl $WAIT_REG_AT, %ecx
    or $WAIT_REG, %ecx
2:  call wait_append
    incq wait_taken(%rip)
    jmp 1b
3:  xor %eax, %eax
    mov $WAIT_TOP, %ecx
    jmp 2b
4:  cmpq $0, carry_total(%rip)
    je 5f
    call carry_enter
    jc .Lcl_fewer
5:  mov carry_sure(%rip), %rax
    mov %rax, depth_known(%rip)
    DEPTH_MARK
    mov %r13, carry_at(%rip)        # where the loop goes back to
    call carry_replay
    call wait_flag
    call wait_room
    call lay_late
    mov wait_count(%rip), %rax
    sub (%rsp), %rax
    cmp %rax, wait_taken(%rip)
    jne .Lcl_fewer
    cmpq $CARRY_LAY, carry_on(%rip) # was it written out on the way, for want of registers?
    jne .Lcl_fewer
    mov carry_locals(%rip), %rcx
    jrcxz 1f
    push %rax
    call carry_settle
    pop %rax
    jnz .Lcl_fewer
1:  mov %rax, wait_count(%rip)

    # The step stays where it is if nothing is written there, or goes to RCX. RBP = its item
    shl $4, %rax
    lea wait_items(%rip), %rbp
    add %rax, %rbp
    cmpq $0, (%rsp)
    je 3f
    mov 8(%rbp), %r10
    cmp $WAIT_NUMBER, %r10
    je 3f
    mov (%rbp), %rax
    testb $WAIT_CELL, %r10b
    jnz 1f
    testb $WAIT_REG, %r10b
    jz 2f
    test %rax, %rax
    jnz 2f
1:  shr $WAIT_REG_AT, %r10d
    jz 3f                           # a cell: none is written before the loop is over
    call carry_kept
    jz 3f
2:  mov (%rbp), %rax
    mov 8(%rbp), %r10
    mov $1, %r9d
    call lay_to
    movq $0, (%rbp)
    movq $WAIT_REG + (1 << WAIT_REG_AT), 8(%rbp)
3:  push %rbp
    call carry_back
    pop %rbp
    jnz .Lcl_fewer
    cmpq $0, (%rsp)
    mov $1, %ecx
    je 1f
    mov (%rbp), %rax
    mov 8(%rbp), %r10
    mov %rax, %rcx
    cmp $WAIT_NUMBER, %r10
    je 1f
    mov $3, %r9d
    mov $0x03 + OP_W, %edx          # add step, %rbx
    call lay_val
    jmp 2f
1:  call lay_step
2:  movw $0x810F, (%r13)            # jno rel32
    add $6, %r13
    mov carry_at(%rip), %rax
    sub %r13, %rax
    mov %eax, -4(%r13)
    mov carry_changed(%rip), %rsi
3:  bsr %rsi, %rax
    jz 4f
    btr %rax, %rsi
    lea carry_homes(%rip), %rcx
    movzbl (%rcx,%rax), %r9d
    mov $0x89 + OP_W, %edx          # mov reg, cell
    call lay_cell
    jmp 3b
4:  call carry_leave
    movw $UNLOOP_CODE, (%r13)
    add $2, %r13
    call wait_forget
    mov $-1, %rsi
    pop %rdx
    pop %rbp
    pop %rbx
    stc
    ret

.Lcl_fewer:                         # one local less, if there are any
    decq carry_want(%rip)
    jns .Lcl_try
.Lcl_undo:                          # as it was: the same again, from the same start
    call wait_forget
    movq $0, depth_at(%rip)
    mov carry_rs(%rip), %rax
    mov %rax, rs_note(%rip)
    mov carry_head(%rip), %r13
    call carry_replay
    call wait_flag
.Lcl_no:
    movq $0, carry_on(%rip)
    pop %rdx
    pop %rbp
    pop %rbx
    clc
    ret

# carry_probe — RCX = carry_sure and RBP = the cells that get loaded: a probe for so many, if
# they were not known to be there in front of the loop and no load does it.
# Clobbers RAX, RCX, RDX, R8, R9, R11.
carry_probe:
    cmp carry_under(%rip), %rcx
    jle 1f
    cmp $63, %rcx
    ja lay_probe
    bt %rcx, %rbp
    jnc lay_probe
1:  ret

# carry_kept — `jz` if register R10 is as it is now when all the items are back in theirs.
# Clobbers RAX, RCX, RSI, R8, R9, R11.
carry_kept:
    call items_all
    mov %r11, %r8
    mov %rcx, %rax
    xor %esi, %esi
1:  cmp %rax, %rsi
    jae 3f
    call carry_home
    cmp %r9d, %r10d
    jne 2f
    shl $WAIT_REG_AT, %r9d
    or $WAIT_REG, %r9d
    cmp %r9, 8(%r8)
    jne 4f
    cmpq $0, (%r8)
    ret
2:  add $16, %r8
    inc %esi
    jmp 1b
3:  xor %ecx, %ecx
4:  ret

# ---------- A definition without a frame ----------
# If all that comes from {: to `;` is one block, the locals need no frame: each is an item
# from start to end, as in the body of a loop that is carried. That is known at `;`. So the
# definition is compiled with a frame, and what comes after {: is noted (carry_note). The
# state in front of {: is kept (whole_keep). At `;` whole_end goes back to that, and compiles
# what is noted again, with the arguments as items where they are:
#
#   mov n(%r15), %rax               the probe, if it is not known that the arguments are there
#   <the rest>
#
# The locals are the oldest of the items that are held (carry_locals). A reference is a copy of
# the item, or the item itself if that is the last use of it, and `to` puts another in its place.
# At the end they are forgotten, and there is nothing to release. If it runs out of registers,
# so that something is written out on the way, all goes back once more and the code is what it
# was, frame and all.
#
# carry_on is CARRY_NOTE or CARRY_LAY for this too, with CARRY_WHOLE, and what clears it for a
# loop clears it for this. A loop in the definition ends the block, and has the notes for itself.

# whole_keep — in front of {: , with RSI arguments and RAX locals in all: keep the state there.
# whole_back — go back to it, with no locals in registers. Nothing is on the return stack there.
# Neither changes RAX, RDX or RSI.
whole_keep:
    mov %rsi, whole_args(%rip)
    mov %rax, whole_total(%rip)
    mov %r13, whole_head(%rip)
    push %rsi
    lea wait_state(%rip), %rsi
    lea whole_state(%rip), %rdi
    jmp 1f
whole_back:
    movq $0, carry_locals(%rip)
    movw $0, rs_cells(%rip)
    mov whole_head(%rip), %r13
    push %rsi
    lea whole_state(%rip), %rsi
    lea wait_state(%rip), %rdi
1:  mov $WAIT_STATE_SIZE / 8, %ecx
    cld
    rep movsq
    pop %rsi
    ret

# whole_begin — behind the frame: from here on it is noted, unless a program runs {: , or there
# are more locals than there is room for.  Changes no register but the flags.
whole_begin:
    cmpq $0, wait_direct(%rip)
    je 1f
    cmpq $CARRY_LOCALS, whole_total(%rip)
    ja 1f
    movq $CARRY_NOTE + CARRY_WHOLE, carry_on(%rip)
    mov %r13, carry_at(%rip)
    movq $0, carry_count(%rip)
1:  ret

# whole_end — at `;`, with nothing written out yet: if all since {: is one block, compile it
# again as said above. Then the definition has no locals any more, and what it leaves waits.
# Keeps RDX.  Clobbers the others but RBX, RBP, R12, R14, R15.
whole_end:
    cmpq $CARRY_NOTE + CARRY_WHOLE, carry_on(%rip)
    jne 9f
    cmp %r13, carry_at(%rip)
    jne 9f
    push %rbx
    push %rbp
    push %rdx
    call whole_back
    movq $CARRY_LAY + CARRY_WHOLE, carry_on(%rip)
    call wait_flag
    mov whole_args(%rip), %rcx
    mov %rcx, %rdx
    neg %rdx
    call depth_step
    jae 1f
    call lay_late
    call lay_probe
1:  DEPTH_MARK
    mov whole_args(%rip), %rcx
    call operands                   # RBX = the first argument
    lea wait_items(%rip), %rdi      # nothing is held: {: saw to that
    xor %eax, %eax
2:  cmp whole_total(%rip), %rax
    je 4f
    lea carry_number(%rip), %rcx
    movb %al, (%rcx,%rax)
    sub $16, %rdi
    xorps %xmm0, %xmm0              # the number 0
    cmp whole_args(%rip), %rax
    jae 3f
    movups (%rbx), %xmm0
    add $16, %rbx
3:  movups %xmm0, (%rdi)
    lea carry_items(%rip), %rsi
    mov carry_count(%rip), %rdx
    call local_unread
    inc %eax
    jmp 2b
4:  mov %rax, carry_locals(%rip)
    mov %rax, wait_held(%rip)
    mov whole_args(%rip), %rax
    sub %rax, wait_count(%rip)
    movq $0, carry_local_homes(%rip)        # alu_items asks for them: there are none
    call carry_replay
    mov carry_locals(%rip), %rax
    cmpq $CARRY_LAY + CARRY_WHOLE, carry_on(%rip)
    jne 5f                          # it was written out on the way
    cmp %rax, wait_held(%rip)
    jne 5f                          # a >R without its R>
    movq $0, wait_held(%rip)
    movq $0, locals_count(%rip)     # nothing to release
    jmp 6f
5:  call whole_back                 # as it was: the same again, from the same start
    mov whole_args(%rip), %rsi
    mov whole_total(%rip), %rax
    call lay_local_frame
    call carry_replay
6:  pop %rdx
    pop %rbp
    pop %rbx
9:  ret

# DO ( limit index -- ) (R: -- x1 x2)  IMMEDIATE, COMPILE_ONLY
.balign 16
.global forth_do
forth_do:
    call carry_before
    call compile_do                 # RAX = skip-patch address
    mov rs_note(%rip), %ecx         # that branch comes before the two pushes
    mov %ecx, (%rax)
    mov $2, %ecx
    call rs_step
    movb $0, rs_unloops(%rip)
    call carry_begin
    incq do_depth(%rip)             # track nesting for LEAVE
    mov do_depth(%rip), %rcx
    cmp $RS_LOOPS, %rcx
    ja 1f
    movswq rs_cells(%rip), %rdx
    lea rs_floors-8(%rip), %rsi
    mov %rdx, (%rsi,%rcx,8)         # R> goes no further down in this loop
1:  call rs_tag
    sub $6*CELL, %r15
    mov %r14, 5*CELL(%r15)          # what was the top
    mov %rax, 4*CELL(%r15)          # skip-patch address
    movq $CF_ORIG, 3*CELL(%r15)     # tag
    mov leave_count(%rip), %rax    # save current leave count
    mov %rax, 2*CELL(%r15)
    movq $CF_LEAVE, CELL(%r15)      # tag
    mov %r13, (%r15)                # body address = the code pointer
    mov %rcx, %r14                  # tag: CF_DEST
    ret

# LOOP ( -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
.balign 16
.global forth_loop
forth_loop:
    xor %edx, %edx
    call carry_loop
    jc close_loop
    call wait_flush
    lea .Lloop_code(%rip), %rsi
    mov $.Lloop_code_end - .Lloop_code, %ecx
    jmp close_loop

# +LOOP ( n -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
# A number that waits is the step, and then none comes off the stack.
.balign 16
.global forth_plus_loop
forth_plus_loop:
    mov $1, %edx
    call carry_loop
    jc close_loop
    cmpq $0, wait_compare(%rip)
    jne 1f
    mov wait_count(%rip), %rcx
    test %rcx, %rcx
    jz 1f
    shl $4, %rcx
    lea wait_items-16(%rip), %rax
    cmpq $WAIT_NUMBER, 8(%rax,%rcx)
    jne 1f
    mov (%rax,%rcx), %rax
    decq wait_count(%rip)
    DEPTH 1, -1
    DEPTH_MARK
    call wait_flush                 # what was under it. Keeps RAX
    xor %esi, %esi
    mov %rax, %rcx
    jmp close_loop
1:  call wait_flush
    lea .Lplus_loop_code(%rip), %rsi
    mov $.Lplus_loop_code_end - .Lplus_loop_code, %ecx
    # fall through

# close_loop — the rest of LOOP and +LOOP. RSI and RCX are for compile_loop_end, or RSI is
# -1 if carry_loop has laid down the end already.
close_loop:
    push %rbx
    mov $CF_DEST, %rax
    call cf_check_tag
    call rs_back
    DROPN 1                         # drop tag
    push %r14                       # body address
    DROPN 1
    mov $CF_LEAVE, %rax
    call cf_check_tag
    DROPN 1                         # drop tag
    DPOP %rbx                       # saved leave count
    mov $CF_ORIG, %rax
    call cf_check_tag
    DROPN 1                         # drop tag
    pop %rax                        # body address
    cmp $-1, %rsi
    je 3f
    call compile_loop_end
3:  DPOP %rax                       # skip-patch address
    orl $RS_DEAD, rs_note(%rip)     # what the loop saved is off again: as before the DO,
    call patch_forward              #   and DO's JE has the note of that
    # Patch all LEAVEs for this loop, down to the count that DO saved
1:  mov leave_count(%rip), %rax
    cmp %rbx, %rax
    je 2f
    dec %rax
    mov %rax, leave_count(%rip)
    lea leave_stack(%rip), %rdx
    mov (%rdx,%rax,8), %rax
    call patch_forward
    jmp 1b
2:  decq do_depth(%rip)
    pop %rbx
    ret

# I ( -- index )  IMMEDIATE, COMPILE_ONLY
# With no loop open here it is the index of the loop that is running, in the word that
# called this one or further up. It reads no return address, so tail calls are not
# its concern.
# It waits, so that the next word can take it from the registers (wait_push). If a
# program runs this (`postpone i`), its code is laid down at once.
.balign 16
.global forth_i
forth_i:
    cmpq $0, wait_direct(%rip)
    je lay_push_index
    cmpq $0, optimize(%rip)
    je lay_push_index
    xor %eax, %eax
    mov $WAIT_INDEX, %ecx
    jmp wait_push

# lay_push_index — push the index of the loop. Clobbers RCX, RDX.
lay_push_index:
    CHECK_CODE 11
    call lay_save_top               # sub $8, %r15 ; mov %r14, (%r15)
    movl $0x2B348D4C, 0(%r13)       # lea (%rbx,%rbp), %r14
    add $4, %r13
    DEPTH_MARK
    ret

# J ( -- index )  IMMEDIATE, COMPILE_ONLY
.balign 16
.global forth_j
forth_j:
    CHECK_CODE 16
    mov do_depth(%rip), %rax        # with no loop open it reads the return
    sub tail_unloops(%rip), %rax    #   address
    cmp $1, %rax
    jge 1f
    movq $1, tail_unclean(%rip)
1:
    call lay_save_top               # sub $8, %r15 ; mov %r14, (%r15)
    movl $0x24348B4C, 0(%r13)       # mov (%rsp), %r14
    movl $0x2474034C, 4(%r13)       # add 8(%rsp), %r14
    movb $0x08, 8(%r13)
    add $9, %r13
    DEPTH_MARK
    ret

# LEAVE ( -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
# Emit UNLOOP + forward JMP. Store patch address in leave_stack.
.balign 16
.global forth_leave
forth_leave:
    cmpq $0, do_depth(%rip)         # inside a DO loop?
    je .Lcf_mismatch                # no — trigger mismatch error
    cmpq $MAX_LEAVES, leave_count(%rip)
    jae .Lleave_full                # no room to note another
    CHECK_CODE 2                    # UNLOOP (compile_branch does its own CHECK_CODE)
    movw $UNLOOP_CODE, (%r13)
    add $2, %r13
    mov $-2, %ecx
    call rs_step
    call compile_branch             # RAX = patch address of forward JMP
    mov leave_count(%rip), %rcx
    lea leave_stack(%rip), %rdx
    mov %rax, (%rdx,%rcx,8)        # leave_stack[count] = patch_addr
    inc %rcx
    mov %rcx, leave_count(%rip)
    ret
.Lleave_full:
    lea msg_leave_full(%rip), %rax
    mov %rax, err_pfx_addr(%rip)
    movq $msg_leave_full_len, err_pfx_len(%rip)
    jmp .Lcf_abort

# UNLOOP ( -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
.balign 16
.global forth_unloop
forth_unloop:
    cmpq $0, rs_locals(%rip)
    je 1f
    testl $RS_DEAD, rs_note(%rip)
    jnz 1f
    cmpw $2, rs_cells(%rip)         # it would take locals
    jl rs_none
1:  mov $-2, %ecx
    call rs_step
    incb rs_unloops(%rip)
    jnz 1f
    decb rs_unloops(%rip)           # it has 8 bits, and stays at the most they hold
1:
    CHECK_CODE 2
    incq tail_unloops(%rip)         # one more than the loops open here takes
    mov do_depth(%rip), %rax        #   return addresses off
    cmp %rax, tail_unloops(%rip)
    jbe 1f
    movq $1, tail_unclean(%rip)
1:
    movw $UNLOOP_CODE, (%r13)
    add $2, %r13
    ret

# ---------- CMOVE, CMOVE>, MOVE, FILL ----------

# CMOVE ( c-addr1 c-addr2 u -- )
# Copy u bytes, the lowest address first. The result is that of one byte at a time:
# with c-addr2 just above c-addr1, the bytes between them repeat. Eight at a time
# give the same unless c-addr2 is 1 to 7 bytes above: only then does a store change a
# byte that was loaded with it. `rep movsb` promises it at any distance, and is the
# fastest for many bytes, but takes a while to start. A u of zero or less copies
# nothing.
.equ COPY_LONG, 256                 # from here on `rep movsb` is as fast
.balign 16
.global forth_cmove
forth_cmove:
    mov %r14, %rcx                  # u
    mov (%r15), %rdi                # c-addr2
    mov CELL(%r15), %rsi            # c-addr1
    DROPN 3
    test %rcx, %rcx
    jle 4f
    mov %rdi, %rax
    sub %rsi, %rax
    cmp $8, %rax                    # unsigned: c-addr2 below is far as well
    jb 3f
.Lcopy_up:                          # RCX = how many are left, more than none
    cmp $COPY_LONG, %rcx
    jae 5f
    sub $8, %rcx
    jl 2f
1:  mov (%rsi), %rax
    mov %rax, (%rdi)
    add $8, %rsi
    add $8, %rdi
    sub $8, %rcx
    jge 1b
2:  add $8, %rcx                    # 0 to 7 are left
    jz 4f
3:  movzbl (%rsi), %eax
    mov %al, (%rdi)
    inc %rsi
    inc %rdi
    dec %rcx
    jnz 3b
4:  ret
5:  cld
    rep movsb
    ret

# CMOVE> ( c-addr1 c-addr2 u -- )
# Copy u bytes, the highest address first, with the result of one byte at a time.
# Eight at a time give the same unless c-addr2 is 1 to 7 bytes below c-addr1: only
# then does a store change a byte that was loaded with it. The direction flag stays
# clear throughout, since a Ctrl-C can end this anywhere and would leave it set.
.balign 16
.global forth_cmove_down
forth_cmove_down:
    mov %r14, %rcx                  # u
    mov (%r15), %rdi                # c-addr2
    mov CELL(%r15), %rsi            # c-addr1
    DROPN 3
    test %rcx, %rcx
    jle 4f
    mov %rsi, %rax
    sub %rdi, %rax
    cmp $8, %rax                    # unsigned: c-addr2 above is far as well
    jb 3f
.Lcopy_down:                        # RCX = how many are left, more than none
    sub $8, %rcx
    jl 2f
1:  mov (%rsi,%rcx), %rax
    mov %rax, (%rdi,%rcx)
    sub $8, %rcx
    jge 1b
2:  add $8, %rcx                    # 0 to 7 are left
    jz 4f
3:  movzbl -1(%rsi,%rcx), %eax
    mov %al, -1(%rdi,%rcx)
    dec %rcx
    jnz 3b
4:  ret

# MOVE ( addr1 addr2 u -- )
# Copy u bytes so that addr2 has what addr1 had, however the two overlap: from the
# top down if addr2 is among the bytes to copy, and else from the bottom up.
.balign 16
.global forth_move
forth_move:
    mov %r14, %rcx                  # u
    mov (%r15), %rdi                # addr2
    mov CELL(%r15), %rsi            # addr1
    DROPN 3
    test %rcx, %rcx
    jle 1f
    mov %rdi, %rax
    sub %rsi, %rax
    cmp %rcx, %rax                  # unsigned: addr2 below is far as well
    jae .Lcopy_up
    jmp .Lcopy_down
1:  ret

# FILL ( c-addr u char -- )
# Store the low byte of char in u bytes. A u of zero or less stores nothing.
.balign 16
.global forth_fill
forth_fill:
    mov %r14, %rax                  # char
    mov (%r15), %rcx                # u
    mov CELL(%r15), %rdi            # c-addr
    DROPN 3
    test %rcx, %rcx
    jle 1f
    cld
    rep stosb
1:  ret

# ---------- Static Dictionary ----------

DEFWORD dict_dup,     "dup",     forth_dup,     0, 0, F2_PURE, K_DUP, 1, COPY, 1, 1, P_FIRST
DEFWORD dict_drop,    "drop",    forth_drop,    dict_dup, 0, F2_PURE, K_DROP, 1, COPY, 1, -1
DEFWORD dict_swap,    "swap",    forth_swap,    dict_drop, 0, F2_PURE, K_SWAP, 2, COPY, 2, 0, P_FIRST
DEFWORD dict_over,    "over",    forth_over,    dict_swap, 0, F2_PURE, K_OVER, 2, COPY, 2, 1, P_FIRST
DEFWORD dict_add,     "+",       forth_add,     dict_over, 0, F2_PURE, K_ADD, 2, COPY, 2, -1, P_LAST
DEFWORD dict_sub,     "-",       forth_sub,     dict_add, 0, F2_PURE, K_SUB, 2, COPY, 2, -1, P_KEPT
DEFWORD dict_negate,  "negate",  forth_negate,  dict_sub, 0, F2_PURE, K_NEGATE, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_fetch,   "@",       forth_fetch,   dict_negate, 0, 0, K_FETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_store,   "!",       forth_store,   dict_fetch, 0, 0, K_STORE, 0, COPY, 2, -2
DEFWORD dict_plus_store, "+!",   forth_plus_store, dict_store, 0, 0, K_PLUS_STORE, 0, COPY, 2, -2
DEFWORD dict_two_store,  "2!",   forth_two_store,  dict_plus_store, 0, 0, K_TWO_STORE, 0, COPY, 3, -3
DEFWORD dict_two_fetch,  "2@",   forth_two_fetch,  dict_two_store, 0, 0, K_TWO_FETCH, 0, COPY, 1, 1, P_FIRST
DEFWORD dict_cfetch,  "c@",      forth_cfetch,  dict_two_fetch, 0, 0, K_CFETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_cstore,  "c!",      forth_cstore,  dict_cfetch, 0, 0, K_CSTORE, 0, COPY, 2, -2
DEFWORD dict_emit,    "emit",    forth_emit,    dict_cstore
DEFWORD dict_key,     "key",     forth_key,     dict_emit
DEFWORD dict_accept,  "accept",  forth_accept,  dict_key
DEFWORD dict_number,  "number",  forth_number,  dict_accept
DEFWORD dict_find,       "find",       forth_find,       dict_number
DEFWORD dict_parse_word, "parse-word", forth_parse_word, dict_find
DEFWORD dict_execute,    "execute",    forth_execute,    dict_parse_word, 0, F2_CALLED
DEFWORD dict_dot,        ".",          forth_dot,        dict_execute
DEFWORD dict_dot_s,      ".s",         forth_dot_s,      dict_dot
DEFWORD dict_bye,        "bye",        forth_bye,        dict_dot_s
DEFWORD dict_lit,        "lit",        forth_lit,        dict_bye, F_HIDDEN, F2_CALLED
DEFWORD dict_colon,      ":",          forth_colon,      dict_lit
DEFWORD dict_semicolon,  ";",          forth_semicolon,  dict_colon, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_immediate,  "immediate",  forth_immediate,  dict_semicolon
DEFWORD dict_mul,        "*",          forth_mul,         dict_immediate, 0, F2_PURE, K_MUL, 2, COPY, 2, -1, P_LAST
DEFWORD dict_divmod,     "/mod",       forth_divmod,      dict_mul
DEFWORD dict_one_plus,   "1+",         forth_one_plus,    dict_divmod, 0, F2_PURE, K_ONE_PLUS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_one_minus,  "1-",         forth_one_minus,   dict_one_plus, 0, F2_PURE, K_ONE_MINUS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_cell_plus,  "cell+",      forth_cell_plus,   dict_one_minus, 0, F2_PURE, K_CELL_PLUS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_cells,      "cells",      forth_cells,       dict_cell_plus, 0, F2_PURE, K_CELLS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_abs,        "abs",        forth_abs,         dict_cells, 0, F2_PURE, K_ABS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_min,        "min",        forth_min,         dict_abs, 0, F2_PURE, K_MIN, 2, COPY, 2, -1, P_KEPT
DEFWORD dict_max,        "max",        forth_max,         dict_min, 0, F2_PURE, K_MAX, 2, COPY, 2, -1, P_KEPT
DEFWORD dict_equal,      "=",          forth_equal,       dict_max, 0, F2_PURE, K_EQ, 2, COPY, 2, -1, P_LAST
DEFWORD dict_not_equal,  "<>",         forth_not_equal,   dict_equal, 0, F2_PURE, K_NE, 2, COPY, 2, -1, P_LAST
DEFWORD dict_less,       "<",          forth_less,        dict_not_equal, 0, F2_PURE, K_LT, 2, COPY, 2, -1, P_LAST
DEFWORD dict_greater,    ">",          forth_greater,     dict_less, 0, F2_PURE, K_GT, 2, COPY, 2, -1, P_LAST
DEFWORD dict_le,         "<=",         forth_le,          dict_greater, 0, F2_PURE, K_LE, 2, COPY, 2, -1, P_LAST
DEFWORD dict_ge,         ">=",         forth_ge,          dict_le, 0, F2_PURE, K_GE, 2, COPY, 2, -1, P_LAST
DEFWORD dict_zero_equal, "0=",         forth_zero_equal,  dict_ge, 0, F2_PURE, K_ZEQ, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_zero_not_equal, "0<>",    forth_zero_not_equal, dict_zero_equal, 0, F2_PURE, K_ZNE, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_zero_less,  "0<",         forth_zero_less,   dict_zero_not_equal, 0, F2_PURE, K_ZLT, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_zero_greater, "0>",       forth_zero_greater, dict_zero_less, 0, F2_PURE, K_ZGT, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_and,        "and",        forth_and,         dict_zero_greater, 0, F2_PURE, K_AND, 2, COPY, 2, -1, P_LAST
DEFWORD dict_or,         "or",         forth_or,          dict_and, 0, F2_PURE, K_OR, 2, COPY, 2, -1, P_LAST
DEFWORD dict_xor,        "xor",        forth_xor,         dict_or, 0, F2_PURE, K_XOR, 2, COPY, 2, -1, P_LAST
DEFWORD dict_invert,     "invert",     forth_invert,      dict_xor, 0, F2_PURE, K_INVERT, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_popcount,   "popcount",   forth_popcount,    dict_invert, 0, F2_PURE, 0, 1
DEFWORD dict_rot,        "rot",        forth_rot,         dict_popcount, 0, F2_PURE, K_ROT, 3, COPY, 3, 0, P_FIRST
DEFWORD dict_minus_rot,  "-rot",       forth_minus_rot,   dict_rot, 0, F2_PURE, K_MINUS_ROT, 3, COPY, 3, 0, P_FIRST
DEFWORD dict_nip,        "nip",        forth_nip,         dict_minus_rot, 0, F2_PURE, K_NIP, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_tuck,       "tuck",       forth_tuck,        dict_nip, 0, F2_PURE, K_TUCK, 2, COPY, 2, 1, P_FIRST
DEFWORD dict_two_dup,    "2dup",       forth_two_dup,     dict_tuck, 0, F2_PURE, K_TWO_DUP, 2, COPY, 2, 2, P_FIRST
DEFWORD dict_two_drop,   "2drop",      forth_two_drop,    dict_two_dup, 0, F2_PURE, K_TWO_DROP, 2, COPY, 2, -2
DEFWORD dict_depth,      "depth",      forth_depth,       dict_two_drop
DEFWORD dict_question_dup, "?dup",     forth_question_dup, dict_depth, 0, F2_PURE, 0, 1
DEFWORD dict_to_r,       ">r",         forth_to_r,        dict_question_dup, F_COMPILE_ONLY, F2_CALLED, K_TO_R, 0, COPY_FORM, 1, -1
DEFWORD dict_r_from,     "r>",         forth_r_from,      dict_to_r, F_COMPILE_ONLY, F2_CALLED, K_R_FROM, 0, COPY_FORM, 0, 1
DEFWORD dict_r_fetch,    "r@",         forth_r_fetch,     dict_r_from, F_COMPILE_ONLY, F2_CALLED, K_R_FETCH, 0, COPY_FORM, 0, 1
DEFWORD dict_two_to_r,   "2>r",        forth_two_to_r,    dict_r_fetch, F_COMPILE_ONLY, F2_CALLED, 0, 0, COPY_FORM, 2, -2
DEFWORD dict_two_r_from, "2r>",        forth_two_r_from,  dict_two_to_r, F_COMPILE_ONLY, F2_CALLED, 0, 0, COPY_FORM, 0, 2
DEFWORD dict_two_r_fetch, "2r@",       forth_two_r_fetch, dict_two_r_from, F_COMPILE_ONLY, F2_CALLED, 0, 0, COPY_FORM, 0, 2
DEFWORD dict_tick,       "'",          forth_tick,        dict_two_r_fetch, F_IMMEDIATE
DEFWORD dict_paren,      "(",          forth_paren,       dict_tick, F_IMMEDIATE, F2_WAITS
DEFWORD dict_backslash,  "\\",         forth_backslash,   dict_paren, F_IMMEDIATE, F2_WAITS
DEFWORD dict_evaluate,   "evaluate",   forth_evaluate,    dict_backslash
DEFWORD dict_eval_lines, "(evaluate-lines)", forth_evaluate_lines, dict_evaluate
DEFWORD dict_included,   "included",   forth_included,    dict_eval_lines
DEFWORD dict_if,         "if",         forth_if,          dict_included,  F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_then,       "then",       forth_then,        dict_if,        F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_else,       "else",       forth_else,        dict_then,      F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_begin,      "begin",      forth_begin,       dict_else,      F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_until,      "until",      forth_until,       dict_begin,     F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_again,      "again",      forth_again,       dict_until,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_while,      "while",      forth_while,       dict_again,     F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_repeat,     "repeat",     forth_repeat,      dict_while,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_recurse,    "recurse",    forth_recurse,     dict_repeat,    F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_here,       "here",       forth_here,        dict_recurse
DEFWORD dict_allot,      "allot",      forth_allot,       dict_here
DEFWORD dict_comma,      ",",          forth_comma,       dict_allot
DEFWORD dict_c_comma,    "c,",         forth_c_comma,     dict_comma
DEFWORD dict_create,     "create",     forth_create,      dict_c_comma
DEFWORD dict_constant,   "constant",   forth_constant,    dict_create
DEFWORD dict_do,         "do",         forth_do,          dict_constant,  F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_loop,       "loop",       forth_loop,        dict_do,        F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_plus_loop,  "+loop",      forth_plus_loop,   dict_loop,      F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_i,          "i",          forth_i,           dict_plus_loop, F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_j,          "j",          forth_j,           dict_i,         F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_unloop,     "unloop",     forth_unloop,      dict_j,         F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_leave,      "leave",      forth_leave,       dict_unloop,    F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_does,       "does>",      forth_does,        dict_leave,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_type,       "type",       forth_type,        dict_does
DEFWORD dict_pick,       "pick",       forth_pick,        dict_type, 0, 0, K_PICK, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_roll,       "roll",       forth_roll,        dict_pick
DEFWORD dict_s_quote,    "s\"",        forth_s_quote,     dict_roll,      F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_dot_quote,  ".\"",        forth_dot_quote,   dict_s_quote,   F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_string_comma, "(string,)", forth_string_comma, dict_dot_quote
DEFWORD dict_str_comma,  "(str,)",     forth_str_comma,   dict_string_comma
DEFWORD dict_str_room,   "(str-room)", forth_str_room,    dict_str_comma
DEFWORD dict_strings,    "(strings)",  forth_strings,     dict_str_room
DEFWORD dict_s_to_d,     "s>d",        forth_s_to_d,      dict_strings, 0, F2_PURE, 0, 1, COPY, 1, 1, P_FIRST
DEFWORD dict_um_star,    "um*",        forth_um_star,     dict_s_to_d, 0, F2_PURE, 0, 2, COPY, 2, 0, P_FIRST
DEFWORD dict_m_star,     "m*",         forth_m_star,      dict_um_star, 0, F2_PURE, 0, 2, COPY, 2, 0, P_FIRST
DEFWORD dict_um_divmod,  "um/mod",     forth_um_divmod,   dict_m_star
DEFWORD dict_sm_rem,     "sm/rem",     forth_sm_rem,      dict_um_divmod
DEFWORD dict_fm_mod,     "fm/mod",     forth_fm_mod,      dict_sm_rem
DEFWORD dict_base,       "base",       forth_base,        dict_fm_mod
DEFWORD dict_seed,       "seed",       forth_seed,        dict_base
DEFWORD dict_pad,        "pad",        forth_pad,         dict_seed
DEFWORD dict_hld,        "hld",        forth_hld,         dict_pad
DEFWORD dict_lshift,     "lshift",     forth_lshift,      dict_hld, 0, F2_PURE, K_LSHIFT, 2, COPY, 2, -1, P_KEPT
DEFWORD dict_rshift,     "rshift",     forth_rshift,      dict_lshift, 0, F2_PURE, K_RSHIFT, 2, COPY, 2, -1, P_KEPT
DEFWORD dict_two_div,    "2/",         forth_two_div,     dict_rshift, 0, F2_PURE, K_TWO_DIV, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_two_star,   "2*",         forth_two_star,    dict_two_div, 0, F2_PURE, K_TWO_STAR, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_u_less,     "u<",         forth_u_less,      dict_two_star, 0, F2_PURE, K_ULT, 2, COPY, 2, -1, P_LAST
DEFWORD dict_u_le,       "u<=",        forth_u_le,        dict_u_less, 0, F2_PURE, K_ULE, 2, COPY, 2, -1, P_LAST
DEFWORD dict_u_ge,       "u>=",        forth_u_ge,        dict_u_le, 0, F2_PURE, K_UGE, 2, COPY, 2, -1, P_LAST
DEFWORD dict_u_greater,  "u>",         forth_u_greater,   dict_u_ge, 0, F2_PURE, K_UGT, 2, COPY, 2, -1, P_LAST
DEFWORD dict_state,      "state",      forth_state,       dict_u_greater
DEFWORD dict_redef_quiet, "(redef-quiet)", forth_redef_quiet, dict_state
DEFWORD dict_lbracket,   "[",          forth_left_bracket, dict_redef_quiet, F_IMMEDIATE
DEFWORD dict_rbracket,   "]",          forth_right_bracket, dict_lbracket
DEFWORD dict_literal,    "literal",    forth_literal,     dict_rbracket, F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_bracket_tick, "[']",      forth_bracket_tick, dict_literal, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_bracket_char, "[char]",   forth_bracket_char, dict_bracket_tick, F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_exit,       "exit",       forth_exit,        dict_bracket_char, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_compile_comma, "compile,", forth_compile_comma, dict_exit
DEFWORD dict_postpone,   "postpone",   forth_postpone,    dict_compile_comma, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_to_body,    ">body",      forth_to_body,     dict_postpone
DEFWORD dict_to_in,      ">in",        forth_to_in,       dict_to_body
DEFWORD dict_source,     "source",     forth_source,      dict_to_in
DEFWORD dict_refill,     "refill",     forth_refill,      dict_source
DEFWORD dict_save_input, "save-input", forth_save_input,  dict_refill
DEFWORD dict_restore_input, "restore-input", forth_restore_input, dict_save_input
DEFWORD dict_name_end_q, "(name-end?)", forth_name_end_query, dict_restore_input
DEFWORD dict_abort,      "abort",      forth_abort,       dict_name_end_q
DEFWORD dict_quit,       "quit",       forth_quit,        dict_abort
DEFWORD dict_unused,     "unused",     forth_unused,      dict_quit
DEFWORD dict_case,       "case",       forth_case,        dict_unused,    F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_of,         "of",         forth_of,          dict_case,      F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_endof,      "endof",      forth_endof,       dict_of,        F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_endcase,    "endcase",    forth_endcase,     dict_endof,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_parse,      "parse",      forth_parse,       dict_endcase
DEFWORD dict_source_id,  "source-id",  forth_source_id,   dict_parse
DEFWORD dict_value,      "value",      forth_value,       dict_source_id
DEFWORD dict_to,         "to",         forth_to,          dict_value,     F_IMMEDIATE, F2_WAITS
DEFWORD dict_noname,     ":noname",    forth_noname,      dict_to
DEFWORD dict_question_do,"?do",        forth_question_do, dict_noname,    F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_words,      "words",      forth_words,       dict_question_do
DEFWORD dict_key_q,      "key?",       forth_key_q,       dict_words
DEFWORD dict_ms,         "ms",         forth_ms,          dict_key_q
DEFWORD dict_page,       "page",       forth_page,        dict_ms
DEFWORD dict_at_xy,      "at-xy",      forth_at_xy,       dict_page
DEFWORD dict_screen_w,   "screen-width",  forth_screen_w, dict_at_xy
DEFWORD dict_screen_h,   "screen-height", forth_screen_h, dict_screen_w
DEFWORD dict_ms_get,     "ms@",           forth_ms_get,    dict_screen_h
DEFWORD dict_cursor_off, "cursor-off",    forth_cursor_off, dict_ms_get
DEFWORD dict_cursor_on,  "cursor-on",     forth_cursor_on, dict_cursor_off
DEFWORD dict_include,    "include",       forth_include,   dict_cursor_on
DEFWORD dict_argc,       "argc",          forth_argc,      dict_include
DEFWORD dict_argv,       "argv",          forth_argv,      dict_argc
DEFWORD dict_arg,        "arg",           forth_arg,       dict_argv
DEFWORD dict_shift_args, "shift-args",    forth_shift_args, dict_arg
DEFWORD dict_next_arg,   "next-arg",      forth_next_arg,  dict_shift_args
DEFWORD dict_bye_code,   "bye-code",      forth_bye_code,  dict_next_arg
DEFWORD dict_write_file, "write-file",    forth_write_file, dict_bye_code
DEFWORD dict_open_file,   "open-file",    forth_open_file,   dict_write_file
DEFWORD dict_create_file, "create-file",  forth_create_file, dict_open_file
DEFWORD dict_close_file,  "close-file",   forth_close_file,  dict_create_file
DEFWORD dict_read_file,   "read-file",    forth_read_file,   dict_close_file
DEFWORD dict_getdents,    "(getdents)",   forth_getdents,    dict_read_file
DEFWORD dict_docs_path,   "(docs-path)",  forth_docs_path,   dict_getdents
DEFWORD dict_forth_path,  "(forth-path)", forth_forth_path,  dict_docs_path
DEFWORD dict_forth_path_st, "(forth-path!)", forth_forth_path_store, dict_forth_path
DEFWORD dict_docs_path_st, "(docs-path!)", forth_docs_path_store, dict_forth_path_st
DEFWORD dict_file_size,   "file-size",    forth_file_size,   dict_docs_path_st
DEFWORD dict_rename_file, "rename-file",  forth_rename_file, dict_file_size
DEFWORD dict_delete_file, "delete-file",  forth_delete_file, dict_rename_file
DEFWORD dict_reposition_file, "reposition-file", forth_reposition_file, dict_delete_file
DEFWORD dict_getenv,      "getenv",       forth_getenv,      dict_reposition_file
DEFWORD dict_entropy,     "entropy",      forth_entropy,     dict_getenv
DEFWORD dict_mmap_anon,   "(mmap-anon)",  forth_mmap_anon,   dict_entropy
DEFWORD dict_munmap,      "(munmap)",     forth_munmap,      dict_mmap_anon
DEFWORD dict_latest_at,   "(latest@)",    forth_latest_at,   dict_munmap
DEFWORD dict_dict_record, "(dict-record)", forth_dict_record, dict_latest_at
DEFWORD dict_dict_save,   "(dict-save)",  forth_dict_save,   dict_dict_record
DEFWORD dict_dict_restore,"(dict-restore)",forth_dict_restore,dict_dict_save
DEFWORD dict_session_mark,"(session-mark!)",forth_session_mark,dict_dict_restore
DEFWORD dict_session_restore,"(session-restore)",forth_session_restore,dict_session_mark
DEFWORD dict_included_ior,"(included?)",  forth_included_ior, dict_session_restore
DEFWORD dict_hook_store,  "(hook!)",      forth_hook_store,  dict_included_ior
DEFWORD dict_source_path, "(source-path)", forth_source_path, dict_hook_store
DEFWORD dict_cur_src,     "(cur-src)",    forth_cur_src,     dict_source_path
DEFWORD dict_find_meta,   "(find-meta)",  forth_find_meta,   dict_cur_src
DEFWORD dict_find_nt,     "(find-nt)",    forth_find_nt,     dict_find_meta
DEFWORD dict_version_str, "(version-str)", forth_version_str, dict_find_nt
DEFWORD dict_defer,       "defer",        forth_defer,       dict_version_str
DEFWORD dict_is,          "is",           forth_is,          dict_defer,     F_IMMEDIATE, F2_WAITS
DEFWORD dict_assign_query,"(assign?)",    forth_assign_query, dict_is
DEFWORD dict_chdir,       "chdir",        forth_chdir,       dict_assign_query
DEFWORD dict_exec_q,      "(exec?)",      forth_exec_q,      dict_chdir
DEFWORD dict_startup_dir, "(startup-dir)", forth_startup_dir, dict_exec_q
DEFWORD dict_cwd,         "(cwd)",        forth_cwd,         dict_startup_dir
DEFWORD dict_home_dir,    "(home-dir)",   forth_home_dir,    dict_cwd
DEFWORD dict_wfetch,      "w@",           forth_wfetch,      dict_home_dir, 0, 0, K_WFETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_wstore,      "w!",           forth_wstore,      dict_wfetch, 0, 0, K_WSTORE, 0, COPY, 2, -2
DEFWORD dict_lfetch,      "l@",           forth_lfetch,      dict_wstore, 0, 0, K_LFETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_lstore,      "l!",           forth_lstore,      dict_lfetch, 0, 0, K_LSTORE, 0, COPY, 2, -2
DEFWORD dict_ioctl,       "(ioctl)",      forth_ioctl,       dict_lstore
DEFWORD dict_mmap_dev,    "(mmap-dev)",   forth_mmap_dev,    dict_ioctl
DEFWORD dict_tty,         "(tty?)",       forth_tty,         dict_mmap_dev
DEFWORD dict_system,      "(system)",     forth_system,      dict_tty
DEFWORD dict_popen,       "(popen)",      forth_popen,       dict_system
DEFWORD dict_pclose,      "(pclose)",     forth_pclose,      dict_popen
DEFWORD dict_defer_fetch, "defer@",       forth_defer_fetch, dict_pclose
DEFWORD dict_defer_store, "defer!",       forth_defer_store, dict_defer_fetch
DEFWORD dict_fill32,      "fill32",       forth_fill32,      dict_defer_store
DEFWORD dict_dlopen,      "(dlopen)",     forth_dlopen,      dict_fill32
DEFWORD dict_dlsym,       "(dlsym)",      forth_dlsym,       dict_dlopen
DEFWORD dict_ccall,       "(ccall)",      forth_ccall,       dict_dlsym
DEFWORD dict_ccallf,      "(ccallf)",     forth_ccallf,      dict_ccall
DEFWORD dict_ccallf_f,    "(ccallf>f)",   forth_ccallf_f,    dict_ccallf
DEFWORD dict_to_f32,      ">f32",         forth_to_f32,      dict_ccallf_f
DEFWORD dict_text_attr,   "(attr!)",      forth_text_attr,   dict_to_f32
DEFWORD dict_otty,        "(otty?)",      forth_otty,        dict_text_attr
DEFWORD dict_inc_opened,  "(inc-opened?)", forth_inc_opened, dict_otty
DEFWORD dict_catch,       "catch",        forth_catch,       dict_inc_opened
DEFWORD dict_acq_fetch,   "(acq@)",       forth_acq_fetch,   dict_catch
DEFWORD dict_prot_none,   "(prot-none)",  forth_prot_none,   dict_acq_fetch
DEFWORD dict_thr_tramp,   "(thread-tramp)", forth_thread_tramp_addr, dict_prot_none
DEFWORD dict_lframe,      "(lframe)",     forth_lframe,      dict_thr_tramp
DEFWORD dict_lunframe,    "(lunframe)",   forth_lunframe,    dict_lframe
DEFWORD dict_lframe_comma, "(lframe,)",   forth_lframe_comma, dict_lunframe
DEFWORD dict_local_fetch, "(local@)",     forth_local_fetch, dict_lframe_comma
DEFWORD dict_local_store, "(local!)",     forth_local_store, dict_local_fetch
DEFWORD dict_lp_fetch,    "(lp@)",        forth_lp_fetch,    dict_local_store
DEFWORD dict_lp0_fetch,   "(lp0@)",       forth_lp0_fetch,   dict_lp_fetch
DEFWORD dict_lstack_size, "(lstack-size)", forth_lstack_size, dict_lp0_fetch
DEFWORD dict_loading,     "(loading?)",   forth_loading,     dict_lstack_size
DEFWORD dict_cf_open,     "(cf-open?)",   forth_cf_open,     dict_loading
DEFWORD dict_loc_add,     "(loc-add)",    forth_loc_add,     dict_cf_open
DEFWORD dict_loc_count,   "(loc-count)",  forth_loc_count,   dict_loc_add
DEFWORD dict_loc_clear,   "(loc-clear)",  forth_loc_clear,   dict_loc_count
DEFWORD dict_loc_max,     "(loc-max)",    forth_loc_max,     dict_loc_clear
DEFWORD dict_dstack_size, "(dstack-size)", forth_dstack_size, dict_loc_max
DEFWORD dict_thr_rsize,   "(thread-rsize)", forth_thread_rsize, dict_dstack_size
DEFWORD dict_interrupted, "(interrupted)", forth_interrupted, dict_thr_rsize
DEFWORD dict_buffered,    "buffered",     forth_buffered,    dict_interrupted
DEFWORD dict_unbuffered,  "unbuffered",   forth_unbuffered,  dict_buffered
DEFWORD dict_flush,       "flush",        forth_flush,       dict_unbuffered
DEFWORD dict_sharp,       "#",            forth_sharp,       dict_flush
DEFWORD dict_sharp_s,     "#s",           forth_sharp_s,     dict_sharp
DEFWORD dict_optimize,    "(optimize)",   forth_optimize,    dict_sharp_s
DEFWORD dict_compile_name,"(compile-name)",forth_compile_name,dict_optimize
DEFWORD dict_code_here,   "(code-here)",  forth_code_here,   dict_compile_name
DEFWORD dict_code_comma,  "(code,)",      forth_code_comma,  dict_code_here
DEFWORD dict_regions,     "(regions)",    forth_regions,     dict_code_comma
DEFWORD dict_header_here, "(header-here)", forth_header_here, dict_regions
DEFWORD dict_throw,       "throw",        forth_throw,       dict_header_here
DEFWORD dict_cmove,       "cmove",        forth_cmove,       dict_throw
DEFWORD dict_cmove_down,  "cmove>",       forth_cmove_down,  dict_cmove
DEFWORD dict_move,        "move",         forth_move,        dict_cmove_down
DEFWORD dict_fill,        "fill",         forth_fill,        dict_move
.global dict_include
.global dict_hook_store
.global dict_find_meta
.global dict_version_str
.global dict_is
.global dict_assign_query
.global dict_startup_dir
.global dict_cwd
.global dict_home_dir
.global dict_lstore
.global dict_mmap_dev
.global dict_system
.global dict_fill32
.global dict_ccall
.global dict_text_attr
.global dict_otty
.global dict_inc_opened
.global dict_catch
.global dict_fill

# ---------- Data Stack Memory ----------
# Layout (grows downward):
#   guard_page_underflow  4096 bytes — mprotect PROT_NONE at startup
#   data_stack_top (sp0)  page-aligned
#   data_stack            4096 bytes (512 cells)
#   data_stack_bottom     page-aligned
#   guard_page_overflow   4096 bytes — mprotect PROT_NONE at startup
#
# Reading past sp0 hits the underflow guard page → SIGSEGV → handler recovers.
# Writing past bottom hits the overflow guard page → SIGSEGV → handler recovers.
.bss
# The chains FIND walks (name_chain): the newest header of each, or 0.
.align 8
chain_heads:
    .space CHAINS*CELL

# Scratch buffer for BASICFORTH_PATH/filename concatenation
.align 8
incl_path_buf:
    .space 512

# NUL-terminated scratch path for chdir (the syscall needs a C string).
.align 8
chdir_buf:
    .space ABS_PATH_MAX

# NUL-terminated scratch path for (exec?). Its own buffer, not chdir's: a PATH
# walk probes many candidates and must not disturb an unrelated pending path.
.align 8
access_buf:
    .space ABS_PATH_MAX

# Static buffer for (cwd)/pwd getcwd results.
.align 8
cwd_buf:
    .space ABS_PATH_MAX

# Source table (see SEE source-metadata). Parallel arrays indexed by slot = id-1.
.align 8
abs_path_buf:                       # scratch for getcwd()+'/'+path absolutization
    .space ABS_PATH_MAX
sys_cmd_buf:                        # NUL-terminated command for (system)
    .space SYS_CMD_MAX
found_entry:                        # header matched by the last successful FIND
    .space 8
tois_mode:                          # 0 = to, 1 = is (selects the type check)
    .space 8
tois_name:                          # TO/IS target name, for the type error
    .space 8
tois_name_len:
    .space 8
.global src_table_lens
src_table_lens:                     # length of each registered path (u64)
    .space SRC_TABLE_MAX * 8
.global src_table_paths
src_table_paths:                    # registered absolute path strings (SRC_PATH_MAX each)
    .space SRC_TABLE_MAX * SRC_PATH_MAX

.balign 4096
.global guard_page_overflow
guard_page_overflow:
    .space 4096
.global data_stack_bottom
data_stack_bottom:
    .space DATA_STACK_SIZE
.global data_stack_top
data_stack_top:
.global guard_page_underflow
guard_page_underflow:
    .space 4096

# ---------- Compiler state ----------
# Everything the compiler holds in memory while a definition is open, in one
# block, so that compiler_state_save and compiler_state_restore can set it
# aside while another definition is compiled inside this one. Nothing calls them
# yet. All of it belongs to the REPL thread, the only one that compiles, so none
# of it is TLS.
#
# What is NOT here, and what nesting a definition has to handle itself:
#
#   R12 LATEST    the open header is LATEST with F_HIDDEN set. build_header
#                 refuses while one is open, `;` clears HIDDEN on LATEST, and
#                 drop_partial_header unlinks one hidden header, not two.
#   R13 code ptr  code is laid down here; the inner code lands in the middle
#                 of the outer, which has to jump over it.
#   R15 DSP       open control flow (address and tag pairs) is on the data
#                 stack, between DSP and colon_dsp. It can stay there: a new
#                 colon_dsp below it hides it from the inner definition.
#   the anchor    dict_anchor is the global fault anchor, not a snapshot of this
#                 definition. `;`, every prompt and (dict-restore) move it
#                 forward, so an inner `;` leaves it inside the outer definition
#                 until it is restored. dict_open is the snapshot.
#   strings       string_here: the inner definition's text follows the outer's.
#   data          data_here: so does its data, if it is a data word.
#   headers       header_here: so does its header.
#   source spans  cur_source_id and cur_line_off say where the input is, not
#                 what is open, and are stamped into the header as it is built.
#                 src_finalize fills in Len at the end of the line, and stops
#                 at the first header that already has one.
#   a load        incl_entry_latest and incl_entry_state say what was open when
#                 the file began; forth_included keeps them in its frame.
#   an error      il_rsp, the CATCH frames and err_pfx/err_token belong to the
#                 line being interpreted. Every abort path resets this block
#                 for one definition, the outermost.
#   core.fs       the capture log's (pend), (cap-latest) and (cap-used) follow a
#                 typed group of lines, however many definitions are in it.
#   the frame     a definition's locals are released by code `;` and EXIT lay
#                 down from locals_count; the inner one starts from 0.
.balign 8
.global compiler_state
compiler_state:
.global state
state:                              # 0 = interpret, non-zero = compile
    .space 8
.global colon_code_len_addr
colon_code_len_addr:                # the newest header's CodeLen field: `;` fills
    .space 8                        #   it in, RECURSE and (does>) start from it
.global colon_dsp
colon_dsp:                          # DSP at `:`, for the control-flow balance check
    .space 8
.global dict_anchor
dict_anchor:                        # the fault anchor: where to go back to when a
    .space DICT_RECORD              #   definition is abandoned (dict_save)
.global dict_open
dict_open:                          # where the newest header was started, for
    .space DICT_RECORD              #   drop_partial_header
.global do_depth
do_depth:                           # DO nesting depth (for LEAVE validation)
    .space 8
.global leave_count
leave_count:                        # number of pending LEAVE patch addresses
    .space 8
.global locals_count
locals_count:                       # locals this definition has declared
    .space 8
.global locals_names
locals_names:                       # their names
    .space LOCALS_MAX * LOCAL_ENTRY
.global leave_stack
leave_stack:                        # patch addresses of the pending LEAVEs;
    .space MAX_LEAVES * 8           #   LEAVE refuses one more than fits
# For tail calls (compile_return). tail_reset clears all but the sites.
.global tail_end
tail_end:                           # the code pointer just after a call that may become a
    .space 8                        #   jump; 0 when there is none
tail_target:                        # what that call calls
    .space 8
.global tail_join
tail_join:                          # the code pointer where a branch last landed
    .space 8
.global tail_unloops
tail_unloops:                       # UNLOOPs since the last way out
    .space 8
.global tail_unclean
tail_unclean:                       # true: this definition, or a word it calls,
    .space 8                        #   may touch a return address not its own.
                                    #   2: only in what is before its does>
.global tail_by_hand
tail_by_hand:                       # true: `,` `c,` or `allot` ran in it
    .space 8
.global tail_self_count
tail_self_count:                    # `recurse exit`s waiting for `;`...
    .space 8
.global tail_self_sites
tail_self_sites:                    # ...each its call and its return
    .space MAX_SELF_EXITS * 16
# What it has on the return stack (rs_count). tail_reset clears all but the last two.
rs_note:                            # all of this in 32 bits, with RS_DEAD
rs_cells:                           # how many cells
    .space 2
rs_unloops:                         # UNLOOPs since the innermost DO, on the way here
    .space 1
    .space 5
rs_lost:                            # true: paths have met that do not agree on it
    .space 8
rs_locals:                          # true: the definition has locals, in a frame or not
    .space 8
rs_dest:                            # the note in the tag that cf_check_tag saw last
    .space 8
rs_floors:                          # rs_cells behind each DO that is open
    .space RS_LOOPS * 8
.global wait_direct
wait_direct:                        # true: the interpreter itself is running a
    .space 8                        #   word with F2_WAITS, so it may leave some
# What is waiting to be compiled (wait_push). tail_reset forgets it. All of it from here to
# wait_state_end is what whole_keep keeps.
wait_state:
.global wait_count
wait_count:                         # how many items
    .space 8
.global depth_known
depth_known:                        # how many items are known to be on the stack
    .space 8                        #   (depth_step)...
.global depth_at
depth_at:                           # ...where the code pointer is this, and only
    .space 8                        #   there. 0: nowhere
.global wait_held
wait_held:                          # how many items >R has taken and R> has not. They end
    .space 8                        #   where wait_items begins, the last one first
    .space (MAX_HELD + CARRY_LOCALS) * 16
.global wait_items
wait_items:                         # each its value and its type, oldest first
    .space (MAX_WAITING + 4) * 16   #   and room for what one word adds or pulls
.global wait_taken
wait_taken:                         # how many items that were on the stack in front of
    .space 8                        #   them are in the queue, or gone (wait_pull)
.global wait_compare
wait_compare:                       # the K_ code of the comparison that waits, or 0...
    .space 8
wait_need:                          # ...and how many items it has to probe for, or 0
    .space 8
.global wait_late
wait_late:                          # the opcode of the load that waits, or 0...
    .space 8
wait_late_reg:                      # ...the register it goes to...
    .space 8
wait_late_item:                     # ...and its address, as an item
    .space 16
lay_bias:                           # what R15 has moved down while they are written out
    .space 8
lay_flags:                          # true: with instructions that leave the flags alone
    .space 8
wait_state_end:
.equ WAIT_STATE_SIZE, wait_state_end - wait_state
# The body of the loop that is open, if it is one block so far (carry_loop).
carry_on:                           # 0, or CARRY_NOTE or CARRY_LAY. wait_forget clears it
    .space 8
carry_head:                         # where the body begins
    .space 8
carry_at:                           # the code pointer behind the last thing noted
    .space 8
carry_sure:                         # how many items are known to be there before the loop
    .space 8                        #   does anything that can be seen
carry_under:                        # ...and before DO
    .space 8
carry_seen:                         # true: it has done something that can
    .space 8
carry_reads:                        # bit n set: the body reads cell n
    .space 8
carry_changed:                      # bit n set: it leaves another item there
    .space 8
carry_homes:                        # the register of cell n between two rounds, or 0
    .space MAX_WAITING + 8
carry_end:                          # how many items carry_back has to do with
    .space 8
carry_begins:                       # how many items are in the queue at the head...
    .space 8
carry_load:                         # ...and bit n set: cell n is loaded for that
    .space 8
# The locals of that loop (carry_choose), and the ones that are in registers
carry_total:                        # how many the body uses
    .space 8
carry_want:                         # how many of them are to be in registers
    .space 8
carry_locals:                       # how many of what wait_held counts are locals
    .space 8
carry_first:                        # bit n set: local n is read before it is changed
    .space 8
carry_set:                          # bit n set: it is changed
    .space 8
carry_to:                           # true: what is noted next is a `to`
    .space 8
carry_rs:                           # rs_note at the head of the loop
    .space 8
carry_number:                       # which local each of them is
    .space LOCALS_MAX
carry_uses:                         # how often it is used
    .space LOCALS_MAX
carry_local_homes:                  # the register it has between two rounds, or 0
    .space CARRY_LOCALS
carry_count:                        # how many things are noted
    .space 8
carry_items:                        # a primitive's xt and its header, or an item that
    .space CARRY_MAX * 16           #   joined the queue: its value and its type
# In front of {: , for a definition that may need no frame (whole_end)
whole_args:                         # how many arguments it has...
    .space 8
whole_total:                        # ...and how many locals in all
    .space 8
whole_head:                         # the code pointer
    .space 8
whole_state:                        # and the state of what waited there
    .space WAIT_STATE_SIZE
# What the definition is made of so far, for `;` to keep if it is short (body_ref).
# tail_reset forgets it.
.global body_kind
body_kind:                          # BODY_DOES if it is of the code after a does>,
    .space 8                        #   else 0: of all of it
.global body_count
body_count:                         # how many items, or -1: it is not to be kept
    .space 8
.global body_at
body_at:                            # the code pointer behind the last of them
    .space 8
.global body_kinds
body_kinds:                         # bit n set: item n is a number, not a header
    .space 8
.global body_items
body_items:
    .space INLINE_MAX * CELL
.global compiler_state_end
compiler_state_end:
.equ COMPILER_STATE_SIZE, compiler_state_end - compiler_state

# ---------- Locals Stack Memory ----------
# Same shape as the data stack above, and fenced the same way, so overflowing a
# locals frame is a reported error rather than a silent walk into whatever
# follows. Only (lframe) and (lunframe) move LP: {: has its frame on the return
# stack.
#
# This is the REPL thread's. Each worker gets its own from the block threads.fs
# allocates, because LP is per-thread (see the .tdata block).
.balign 4096
.global lguard_page_overflow
lguard_page_overflow:
    .space 4096
.global locals_stack_bottom
locals_stack_bottom:
    .space LOCALS_STACK_SIZE
.global locals_stack_top
locals_stack_top:
.global lguard_page_underflow
lguard_page_underflow:
    .space 4096

# ---------- Per-thread variables (TLS) ----------
# These three must read differently in each thread, so they live in thread-local
# storage rather than .data: the linker assigns each an offset and the access is
# %fs:<name>@tpoff, i.e. thread-pointer + offset. Same instruction count as a
# RIP-relative global, no lock, no lookup — and glibc allocates every thread's
# copy inside pthread_create, initialized from the image below. A new thread
# therefore starts life with BASE decimal and no live CATCH frame, which is
# exactly right; its sp0 is filled in by the thread trampoline.
.section .tdata,"awT",@progbits
.align 8
.global base
base:                               # NUMBER base (default decimal)
    .quad 10
.global sp0
sp0:                                # This thread's initial DSP (for .S / depth)
    .quad 0
.global handler
handler:                            # Innermost CATCH frame on this thread's
    .quad 0                         #   return stack (0 = none)
.global is_repl
is_repl:                            # 1 on the REPL thread, 0 in a worker. The
    .quad 0                         #   .tdata image gives workers 0 for free;
                                    #   main.s sets its own copy to 1.
.global thread_ctx
thread_ctx:                         # This worker's context block (0 on the REPL
    .quad 0                         #   thread). Holds ctx across the Forth call,
                                    #   where no scratch register survives.
.global lp
lp:                                 # Locals pointer: the current frame's first
    .quad 0                         #   local. Grows down, like the data stack.
                                    #   In TLS rather than a register: they are
                                    #   all taken, R14 by the top of the data
                                    #   stack and the rest by live scratch use.
.global lp0
lp0:                                # This thread's empty-locals-stack mark. The
    .quad 0                         #   unwind contract is "every path that
                                    #   reaches repl_loop with a reset return
                                    #   stack resets LP to this".
.global thread_csp
thread_csp:                         # The C stack pointer to return on. Kept in
    .quad 0                         #   TLS, NOT in the context block: the
                                    #   worker's data stack grows down toward
                                    #   its context, so an overflow there would
                                    #   otherwise rewrite our way back to glibc.
.global seed
seed:                               # splitmix64 state for THIS thread. Shared,
    .quad 0                         #   it was both wrong and slow: two threads
                                    #   read-modify-write one cell, so they draw
                                    #   from one interleaved stream (measured:
                                    #   1707 of 2000 values common to both) and
                                    #   lose updates, and the contended line ran
                                    #   4 threads 4x slower than 1.
                                    #
                                    #   The image below is a CONSTANT, so a
                                    #   worker starting from it would replay the
                                    #   REPL's sequence exactly -- independent
                                    #   but identical, which looks correct and
                                    #   is not. The trampoline therefore seeds
                                    #   every worker; 0 here means "nobody has
                                    #   seeded me yet", which only the REPL
                                    #   thread ever sees, and core.fs's
                                    #   (reseed) fixes that before first use.

# ---------- Variables ----------
.data
.align 8
.global source_addr
source_addr:                        # PARSE-WORD: pointer to input buffer
    .quad 0
.global source_len
source_len:                         # PARSE-WORD: total length of input
    .quad 0
.global to_in
to_in:                              # PARSE-WORD: current parse offset
    .quad 0
name_end:                           # PARSE-WORD: where the last name ended, an
    .quad 0                         #   address, so it is of one buffer only
.global optimize
optimize:                           # may compile_word choose anything but a call?
    .quad -1                        #   (optimize) in Forth; main.s clears it when
                                    #   BASICFORTH_OPTIMIZE is 0
redef_quiet:                        # one-shot: skip the next "redefined" warning
    .quad 0                         # (set by :e, whose whole job is redefinition)
# Ctrl-C. Set by the signal handler (platform_linux.s), answered here.
.global break_pending
break_pending:                      # arrived somewhere that could not stop
    .quad 0
.global break_hold
break_hold:                         # non-zero: do not stop here, set pending
    .quad 0
.global break_force
break_force:                        # second press in quick succession: the
    .quad 0                         #   program's own CATCH is bypassed
.global break_warned
break_warned:                       # "still busy" has been said once
    .quad 0
.global at_prompt
at_prompt:                          # the REPL itself is running, not a program
    .quad 0
.global prompt_broken
prompt_broken:                      # the line being typed was given up
    .quad 0
.global incl_opened
incl_opened:                        # set to 1 by forth_included when it opens a file
    .quad 0                         #   (lets main.s warn when core.fs is truly missing)
assign_flag:                        # one-shot: a direct (interpret-mode) TO/IS ran
    .quad 0                         #   this line. Read+cleared by (assign?).
.global session_hooks
session_hooks:                      # [0]=session-boot [1]=capture-line [2]=capture-reset
    .quad 0                         #   [3]=line-editor (edit-line)
    .quad 0                         #   [4]=refill-line [5]=capture-refill
    .quad 0                         #   xts; 0 = not registered. Set by (hook!).
    .quad 0
    .quad 0
    .quad 0
.global session_mark
session_mark:                       # session restore point, a dictionary record.
    .space DICT_RECORD              #   LATEST 0 = unset
.global string_here, data_here, header_here
string_here:                        # where the next compiled string goes
    .quad 0
data_here:                          # HERE: where the next data goes.
    .quad 0                         #   Where the next code goes is R13
header_here:                        # where the next header goes
    .quad 0
# The region table: where each region starts and where it ends. regions_init fills
# it in, and what asks about a region asks here: no other file names one. They are
# cells so that a test can set a lower limit instead of filling a region. No
# rollback puts a limit back. (regions) says where the table is, and tests go by
# the order.
.global code_base, code_limit, string_base, string_limit, data_base, data_limit
.global header_base, header_limit
code_base:                          # machine code
    .quad 0
code_limit:
    .quad 0
string_base:                        # the text of strings in definitions
    .quad 0
string_limit:
    .quad 0
data_base:                          # HERE's region: data
    .quad 0
data_limit:
    .quad 0
header_base:                        # the headers of words
    .quad 0
header_limit:
    .quad 0
dict_chains:                        # where the chains that FIND walks start (name_chain)
    .quad 0
.global rp0
rp0:                                # Return stack pointer at repl_loop entry
    .quad 0
.global err_pfx_addr
err_pfx_addr:                       # Wording for the current line error; the
    .quad 0                         #   reporter prints it, then err_token
.global err_pfx_len
err_pfx_len:
    .quad 0
.global il_rsp
il_rsp:                             # RSP at interpret_line entry (for cf longjmp)
    .quad 0
.global boot_load
boot_load:                          # 1 while main.s loads core.fs at startup:
    .space 8                        #   no redefinition warning, and no scan.
redef_buf:                          # one load-time "redefined" line: two clamped
    .space 2*REDEF_FILE_MAX + 128   #   file names, a name, a number, the wording
redef_seen:                         # keys of the notes already printed this
    .space 8*REDEF_SEEN_MAX         #   session (0 = empty), a ring once full
redef_seen_n:
    .space 8
.global in_load
in_load:                            # 1 while forth_included is running a file.
    .space 8                        #   NOT cur_source_id: that is SEE metadata
                                    #   from a 64-entry table, and src_register
                                    #   answers 0 once the table is full -- so a
                                    #   65th file would load with the flag clear
                                    #   and every load-time warning would fire.
err_name_buf:                       # A name copied out of a header that is
    .space 32                       #   about to be reclaimed (F_LENMASK = 31)
.global err_token_addr
err_token_addr:                     # Address of last error token (set by interpret_line)
    .quad 0
.global err_token_len
err_token_len:                      # Length of last error token
    .quad 0
.global file_name_addr
file_name_addr:                     # Filename for INCLUDED error reporting
    .quad 0
.global file_name_len
file_name_len:
    .quad 0
.global cur_source_id
cur_source_id:                      # source-id being compiled from (0 = REPL/no file)
    .quad 0
.global cur_line_off
cur_line_off:                       # byte offset of the current line within cur source file
    .quad 0
# What was already open when the current include started, so its EOF check can
# tell a definition THIS file left open from one it merely inherited (a load
# can begin inside a definition: `: foo [ include lib.fs ] ... ;`). Saved and
# restored around nested includes, like the two above.
incl_entry_latest:                  # LATEST on entry to forth_included
    .quad 0
incl_entry_state:                   # STATE on entry to forth_included
    .quad 0
.global incl_resolved_addr
incl_resolved_addr:                 # resolved path that actually opened the current file
    .quad 0
.global incl_resolved_len
incl_resolved_len:
    .quad 0
.global src_table_count
src_table_count:                    # number of registered source files (id = index + 1)
    .quad 0
.global file_line_num
file_line_num:                      # Line number for INCLUDED error reporting
    .quad 0
# The line walk (see take_line): the buffer being interpreted line by line.
.global walk_base
walk_base:                          # its address; 0 = no buffer is being walked
    .quad 0
.global walk_size
walk_size:                          # its length
    .quad 0
.global walk_next
walk_next:                          # offset of the first line not yet handed out
    .quad 0
.global term_reads
term_reads:                         # how many times REFILL has read the terminal
    .quad 0                         #   or a pipe; THROW compares it
.global input_lines
input_lines:                        # how many lines the terminal or a pipe has
    .quad 0                         #   handed out; RESTORE-INPUT compares it
.global hld
hld:                                # Current HOLD pointer for pictured numeric output
    .quad 0
.global source_id
source_id:                          # Input source identifier (0=keyboard, -1=EVALUATE)
    .quad 0
.equ PAD_SIZE, 136                  # a double in binary (128 digits) + sign + padding;
                                    # `<#` and `#>` in core.fs carry the same number
.global pad
pad:
    .space PAD_SIZE

# Nothing here needs an executable stack. The linker asks for one unless every
# object file says so.
.section .note.GNU-stack,"",@progbits
