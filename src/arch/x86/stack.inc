# BasicForth — Data Stack Macros (x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Included by core.s, main.s and the unit tests' helper. The top of core.s says
# how the stack is laid out: R14 is the top item, and R15 points to the second.
# It is written with CELL, which each of them has.
#
# All but NEED change the condition flags. None changes a register other than R14,
# R15 and the one that is named. The names DPUSH and DPOP are not PUSH and POP
# because the assembler does not tell capitals from small letters in a macro's
# name, and would take the instructions for them.
#
# SAVE_TOP: the top item goes to memory. R14 still has it, for a copy, and is
# free for the new top.
.macro SAVE_TOP
    sub $CELL, %r15
    mov %r14, (%r15)
.endm
.macro DPUSH val
    SAVE_TOP
    movq \val, %r14
.endm
# DPOP and DROPN fault if there are too few items.
.macro DPOP reg
    mov %r14, \reg
    DROPN 1
.endm
.macro DROPN n
    .if \n == 1
    mov (%r15), %r14
    .else
    mov (\n - 1)*CELL(%r15), %r14
    .endif
    add $\n*CELL, %r15
.endm
# NEED n: fault if there are fewer than n items. It loads the cell that is there
# only if there are, into RAX or the register given: use one that is free.
.macro NEED n, reg=%rax
    .if \n == 1
    mov (%r15), \reg
    .else
    mov (\n - 1)*CELL(%r15), \reg
    .endif
.endm
