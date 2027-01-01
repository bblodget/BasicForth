// BasicForth — Regions (ARM64)
// Copyright (C) 2026 Brandon Blodget
// SPDX-License-Identifier: GPL-2.0-only
//
// Where compiled code, the text of strings, headers and data go, and the one routine
// that says where each of them starts and ends. Everything else asks the region table
// in core.s, so to move a region or to give it another size is a change here and
// in config.inc. The data stack is here as well, in front of them.
//
// This file is linked last. The regions are large, and what lies behind them is
// out of reach of ADR.

.include "../../config.inc"

// BL and B reach 128 MB. The farthest is from the last byte of code back to the
// first of the program's own, and the code region is nearly all of that way. What
// is behind the code region does not count.
.if CODE_SPACE_SIZE > 0x4000000
.error "a BL from the end of the code region may not reach the primitives"
.endif

// ---------- Data Stack Memory ----------
// Layout (grows downward):
//   guard_page_underflow  GUARD_SIZE bytes — mprotect PROT_NONE at startup
//   data_stack_top (sp0)  a multiple of GUARD_SIZE
//   data_stack            DATA_STACK_SIZE bytes
//   data_stack_bottom     a multiple of GUARD_SIZE
//   guard_page_overflow   GUARD_SIZE bytes — mprotect PROT_NONE at startup
//
// Reading past sp0 hits the underflow guard page → SIGSEGV → handler recovers.
// Writing past bottom hits the overflow guard page → SIGSEGV → handler recovers.
// With its guards it is large too, so it is not in the way of what core.s has.
.bss
.balign GUARD_SIZE
.global guard_page_overflow
guard_page_overflow:
    .space GUARD_SIZE
.global data_stack_bottom
data_stack_bottom:
    .space DATA_STACK_SIZE
.global data_stack_top
data_stack_top:
.global guard_page_underflow
guard_page_underflow:
    .space GUARD_SIZE

.balign REGION_ALIGN
code_space:
    .space CODE_SPACE_SIZE
code_space_end:
string_space:
    .space STRING_SPACE_SIZE
string_space_end:
header_space:
    .space HEADER_SPACE_SIZE
header_space_end:
data_space:
    .space DATA_SPACE_SIZE
data_space_end:

.text

// SET_REGION cell, label: the cell in the region table = where the label is.
.macro SET_REGION cell, label
    ADRP X9, \label
    ADD  X9, X9, :lo12:\label
    ADRP X10, \cell
    STR  X9, [X10, :lo12:\cell]
.endm

// regions_init — fill in the region table, and start each region empty. Called
// once, before anything is compiled.  Clobbers X9, X10.
.global regions_init
regions_init:
    SET_REGION code_base, code_space
    SET_REGION code_limit, code_space_end
    SET_REGION string_base, string_space
    SET_REGION string_here, string_space
    SET_REGION string_limit, string_space_end
    SET_REGION data_base, data_space
    SET_REGION data_here, data_space
    SET_REGION data_limit, data_space_end
    SET_REGION header_base, header_space
    SET_REGION header_here, header_space
    SET_REGION header_limit, header_space_end
    RET

// Nothing here needs an executable stack. The linker asks for one unless every
// object file says so.
.section .note.GNU-stack,"",%progbits
