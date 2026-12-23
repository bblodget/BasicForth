# Primitives with the top of the stack in R14 and the second item at (%r15).
# RAX RCX RDX RSI RDI are scratch, as today. `lea` moves R15 where the flags of a
# compare must live on, as today.
#
# PROBE=1 (variant P) adds to each word that needs items and leaves a result a
# load of the cell under the deepest item it needs. See "The empty stack" in
# REPORT.md.

.macro PROBE_AT offset
  .if PROBE
    mov \offset(%r15), %rax
  .endif
.endm
.macro SAVE_TOP                 # every push starts with this
    sub $8, %r15
    mov %r14, (%r15)
.endm

.macro COLON name
    .balign 64
    PADDING
    .type \name, %function
\name:
.endm
.macro EXIT name
    ret
    .size \name, . - \name
.endm
.macro CALL_WORD name
    call \name
.endm
.macro JUMP to
    {disp32} jmp \to
.endm

.macro LIT n                    # ( -- n )
    SAVE_TOP
    movq $\n, %r14
.endm
.macro LIT_ADDR a               # ( -- addr )
    SAVE_TOP
    movq $\a, %r14
.endm
.macro VAR_FETCH a              # variable @  ( -- x )
    SAVE_TOP
    mov \a(%rip), %r14
.endm
.macro I                        # ( -- x )
    SAVE_TOP
    mov (%rsp), %r14
.endm
.macro DUP                      # ( x -- x x )
    PROBE_AT 0
    SAVE_TOP
.endm
.macro DROP                     # ( x -- )
    mov (%r15), %r14
    add $8, %r15
.endm
.macro SWAP                     # ( a b -- b a )
    PROBE_AT 8
    mov (%r15), %rax
    mov %r14, (%r15)
    mov %rax, %r14
.endm
.macro OVER                     # ( a b -- a b a )
    PROBE_AT 8
    SAVE_TOP
    mov 8(%r15), %r14
.endm
.macro ROT                      # ( a b c -- b c a )
    PROBE_AT 16
    mov (%r15), %rax
    mov 8(%r15), %rcx
    mov %rax, 8(%r15)
    mov %r14, (%r15)
    mov %rcx, %r14
.endm
.macro TWO_DUP                  # ( a b -- a b a b )
    PROBE_AT 8
    mov (%r15), %rax
    sub $16, %r15
    mov %r14, 8(%r15)
    mov %rax, (%r15)
.endm
.macro TWO_DROP                 # ( a b -- )
    mov 8(%r15), %r14
    add $16, %r15
.endm
.macro PLUS                     # ( a b -- a+b )
    PROBE_AT 8
    add (%r15), %r14
    add $8, %r15
.endm
.macro STAR                     # ( a b -- a*b )
    PROBE_AT 8
    imul (%r15), %r14
    add $8, %r15
.endm
.macro ONE_PLUS
    PROBE_AT 0
    add $1, %r14
.endm
.macro ONE_MINUS
    PROBE_AT 0
    sub $1, %r14
.endm
.macro N_PLUS n                 # n +
    PROBE_AT 0
    add $\n, %r14
.endm
.macro N_MINUS n                # n -
    PROBE_AT 0
    sub $\n, %r14
.endm
.macro LESS                     # ( a b -- flag )
    PROBE_AT 8
    xor %ecx, %ecx
    cmp %r14, (%r15)
    setl %cl
    neg %rcx
    mov %rcx, %r14
    add $8, %r15
.endm
.macro C_FETCH                  # ( a -- c )
    PROBE_AT 0
    movzbl (%r14), %r14d
.endm
.macro C_STORE                  # ( c a -- )
    mov (%r15), %rcx
    mov 8(%r15), %rdx
    mov %cl, (%r14)
    mov %rdx, %r14
    add $16, %r15
.endm
.macro TWO_FETCH                # ( a -- x1 x2 )  x2 at a, x1 in the next cell
    PROBE_AT 0
    mov (%r14), %rcx
    mov 8(%r14), %rdx
    sub $8, %r15
    mov %rdx, (%r15)
    mov %rcx, %r14
.endm
.macro TWO_STORE                # ( x1 x2 a -- )
    mov (%r15), %rcx
    mov 8(%r15), %rdx
    mov 16(%r15), %rax
    mov %rcx, (%r14)
    mov %rdx, 8(%r14)
    mov %rax, %r14
    add $24, %r15
.endm
.macro TO_R                     # ( x -- ) ( R: -- x )
    push %r14
    mov (%r15), %r14
    add $8, %r15
.endm
.macro R_FROM                   # ( -- x ) ( R: x -- )
    SAVE_TOP
    pop %r14
.endm

.macro IF skip                  # ( flag -- )
    test %r14, %r14
    mov (%r15), %r14
    lea 8(%r15), %r15
    {disp32} je \skip
.endm
.macro IFN_LT n, skip           # n < if  ( x -- )
    cmp $\n, %r14
    mov (%r15), %r14
    lea 8(%r15), %r15
    {disp32} jge \skip
.endm
.macro IFN_GT n, skip           # n > if  ( x -- )
    cmp $\n, %r14
    mov (%r15), %r14
    lea 8(%r15), %r15
    {disp32} jle \skip
.endm
.macro IF_GT skip               # > if  ( a b -- )
    cmp %r14, (%r15)
    mov 8(%r15), %r14
    lea 16(%r15), %r15
    {disp32} jle \skip
.endm

.macro QDO skip                 # ( limit start -- ) ( R: -- limit index )
    mov %r14, %rax
    mov (%r15), %rdx
    mov 8(%r15), %r14
    add $16, %r15
    cmp %rax, %rdx
    {disp32} je \skip
    push %rdx
    push %rax
.endm
.macro LOOP top, out            # no data stack: the same as today
    pop %rax
    pop %rdx
    inc %rax
    cmp %rax, %rdx
    je \out
    push %rdx
    push %rax
    {disp32} jmp \top
.endm
.macro PLUS_LOOP top, out       # ( n -- )
    pop %rax
    pop %rdx
    mov %r14, %rcx
    mov (%r15), %r14
    add $8, %r15
    mov %rax, %rsi
    sub %rdx, %rsi
    add %rcx, %rax
    mov %rax, %rdi
    sub %rdx, %rdi
    xor %rdi, %rsi
    js \out
    push %rdx
    push %rax
    {disp32} jmp \top
.endm
