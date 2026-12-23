# BasicForth — Regions (x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Where compiled code, the text of strings and data go, and the one routine that
# says where each of them starts and ends. Everything else asks the region table
# in core.s, so to move a region or to give it another size is a change here and
# in config.inc.
#
# This file is linked last. The regions are large, and what lies behind them is
# far from everything else.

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

# regions_init — fill in the region table, and start each region empty. Called
# once, before anything is compiled.  Clobbers RAX.
.global regions_init
regions_init:
    lea dict_space(%rip), %rax
    mov %rax, code_base(%rip)
    mov %rax, data_base(%rip)
    lea dict_space_end(%rip), %rax
    mov %rax, code_limit(%rip)
    mov %rax, data_limit(%rip)
    lea string_space(%rip), %rax
    mov %rax, string_base(%rip)
    mov %rax, string_here(%rip)
    lea string_space_end(%rip), %rax
    mov %rax, string_limit(%rip)
    ret
