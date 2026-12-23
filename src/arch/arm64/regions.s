// BasicForth — Regions (ARM64)
// Copyright (C) 2026 Brandon Blodget
// SPDX-License-Identifier: GPL-2.0-only
//
// Where compiled code, the text of strings and data go, and the one routine that
// says where each of them starts and ends. Everything else asks the region table
// in core.s, so to move a region or to give it another size is a change here and
// in config.inc.
//
// This file is linked last. The regions are large, and what lies behind them is
// out of reach of ADR.

.include "../../config.inc"

.bss
.balign REGION_ALIGN
string_space:
    .space STRING_SPACE_SIZE
string_space_end:
.balign REGION_ALIGN
dict_space:
    .space DICT_SPACE_SIZE
dict_space_end:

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
    SET_REGION code_base, dict_space
    SET_REGION code_limit, dict_space_end
    SET_REGION string_base, string_space
    SET_REGION string_here, string_space
    SET_REGION string_limit, string_space_end
    SET_REGION data_base, dict_space
    SET_REGION data_limit, dict_space_end
    RET
