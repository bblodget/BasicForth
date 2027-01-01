# BasicForth — Regions (x86-64)
# Copyright (C) 2026 Brandon Blodget
# SPDX-License-Identifier: GPL-2.0-only
#
# Where compiled code, the text of strings, headers and data go, and the one routine
# that says where each of them starts and ends. Everything else asks the region table
# in core.s, so to move a region or to give it another size is a change here and
# in config.inc. The data stack is here as well, in front of them.
#
# This file is linked last. The regions are large, and what lies behind them is
# far from everything else.

.include "../../config.inc"

# ---------- Data Stack Memory ----------
# Layout (grows downward):
#   guard_page_underflow  GUARD_SIZE bytes — mprotect PROT_NONE at startup
#   data_stack_top (sp0)  a multiple of GUARD_SIZE
#   data_stack            DATA_STACK_SIZE bytes
#   data_stack_bottom     a multiple of GUARD_SIZE
#   guard_page_overflow   GUARD_SIZE bytes — mprotect PROT_NONE at startup
#
# Reading past sp0 hits the underflow guard page → SIGSEGV → handler recovers.
# Writing past bottom hits the overflow guard page → SIGSEGV → handler recovers.
# With its guards it is large too, so it is not in the way of what core.s has.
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

# regions_init — fill in the region table, and start each region empty. Called
# once, before anything is compiled.  Clobbers RAX.
.global regions_init
regions_init:
    lea code_space(%rip), %rax
    mov %rax, code_base(%rip)
    lea code_space_end(%rip), %rax
    mov %rax, code_limit(%rip)
    lea string_space(%rip), %rax
    mov %rax, string_base(%rip)
    mov %rax, string_here(%rip)
    lea string_space_end(%rip), %rax
    mov %rax, string_limit(%rip)
    lea data_space(%rip), %rax
    mov %rax, data_base(%rip)
    mov %rax, data_here(%rip)
    lea data_space_end(%rip), %rax
    mov %rax, data_limit(%rip)
    lea header_space(%rip), %rax
    mov %rax, header_base(%rip)
    mov %rax, header_here(%rip)
    lea header_space_end(%rip), %rax
    mov %rax, header_limit(%rip)
    ret

# Nothing here needs an executable stack. The linker asks for one unless every
# object file says so.
.section .note.GNU-stack,"",@progbits
