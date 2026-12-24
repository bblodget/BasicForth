// BasicForth — Data Stack Macros (ARM64)
// Copyright (C) 2026 Brandon Blodget
// SPDX-License-Identifier: GPL-2.0-only
//
// Included by core.s, main.s and the unit tests' helper. The top of core.s says
// how the stack is laid out: X20 is the top item, and X19 points to the second.
// It is written with CELL, which each of them has.
//
// None of these changes the condition flags, or a register other
// than X19, X20 and the one that is named.
//
// SAVE_TOP: the top item goes to memory. X20 still has it, for a copy, and is
// free for the new top.
.macro SAVE_TOP
    STR X20, [X19, #-CELL]!
.endm
.macro PUSH reg
    SAVE_TOP
    MOV X20, \reg
.endm
// POP and DROPN fault if there are too few items.
.macro POP reg
    MOV \reg, X20
    LDR X20, [X19], #CELL
.endm
.macro DROPN n
    .if \n == 1
    LDR X20, [X19], #CELL
    .elseif \n == 2
    LDP XZR, X20, [X19], #2*CELL
    .else
    LDR X20, [X19, #(\n - 1)*CELL]
    ADD X19, X19, #\n*CELL
    .endif
.endm
// NEED n: fault if there are fewer than n items.
.macro NEED n
    LDR XZR, [X19, #(\n - 1)*CELL]
.endm
