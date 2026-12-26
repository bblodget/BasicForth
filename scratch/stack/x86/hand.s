# The same words by hand, as two compilers that keep stack items in registers
# would lay them down.
#
# v1: inside a block, items are where they were computed or are read from their
#     cells when used, and the stack pointer moves once. At every branch, branch
#     target, call and return the stack is as today: the top in R14, the rest in
#     memory. Changed cells are written back there. Every probe today's code has
#     is kept.
# v4: the same, but the top three items are in R14, R13 and R12 at those places,
#     also across a call.
#
# What neither does: keep anything across a branch target that today's code
# reads again (the second `i 2@` in bubble), or use a memory operand where a
# value is used twice.
    .text

.macro DESCALE r                    # 1125899906842624 + 14 rshift 68719476736 -
    movabs $0x4000000000000, %rax
    add %rax, \r
    shr $14, \r
    movabs $0x1000000000, %rax
    sub %rax, \r
.endm
.macro DO_SETUP skip                # do, with the index in RAX and the limit in RDX
    cmp %rax, %rdx
    je \skip
    push %rbp
    push %rbx
    mov %rdx, %rbp
    btc $63, %rbp
    mov %rax, %rbx
    sub %rbp, %rbx
.endm

# ------------------------------------------------------------------ matrix
# : innerproduct ( a b -- n )  0 row-size 0 do  >r over @ over @ * r> + >r
#     swap cell+ swap row-byte-size +  r>  loop  >r 2drop r> ;
    .balign 64
    .globl v1_innerproduct
v1_innerproduct:
    sub $8, %r15
    mov %r14, (%r15)
    mov $0, %r14d
    mov $0, %eax
    mov $100, %edx
    DO_SETUP 2f
1:  mov 8(%r15), %rax               # the probe of `over`
    mov 8(%r15), %rcx               # a
    mov (%rcx), %rax
    mov (%r15), %rdx                # b
    mov (%rdx), %rsi
    imul %rsi, %rax
    add %rax, %r14
    add $8, %rcx
    add $800, %rdx
    mov %rcx, 8(%r15)
    mov %rdx, (%r15)
    add $1, %rbx
    jno 1b
    pop %rbx
    pop %rbp
2:  add $16, %r15
    ret

    .balign 64
    .globl v4_innerproduct
v4_innerproduct:                    # R13 = a, R14 = b
    sub $8, %r15
    mov %r12, (%r15)
    mov %r13, %r12
    mov %r14, %r13
    mov $0, %r14d
    mov $0, %eax
    mov $100, %edx
    DO_SETUP 2f
1:  mov (%r15), %rax                # the probe
    mov (%r12), %rax
    mov (%r13), %rsi
    imul %rsi, %rax
    add %rax, %r14
    add $8, %r12
    add $800, %r13
    add $1, %rbx
    jno 1b
    pop %rbx
    pop %rbp
2:  mov (%r15), %r13
    mov 8(%r15), %r12
    add $16, %r15
    ret

# ------------------------------------------------------------------ bubble
# : bubble  1 elements 1 do  list elements i - cells mybounds do
#     i 2@ > if i 2@ swap i 2! then  cell +loop  loop ;
    .balign 64
    .globl v1_bubble
v1_bubble:
    sub $8, %r15
    mov %r14, (%r15)
    mov $1, %r14d
    mov $1, %eax
    mov $6000, %edx
    DO_SETUP 5f
1:  mov $6000, %edx
    lea (%rbx,%rbp), %rax
    sub %rax, %rdx
    shl $3, %rdx
    add $list_data, %rdx
    mov $list_data, %eax
    DO_SETUP 4f
2:  mov 8(%rbx,%rbp), %rax
    mov (%rbx,%rbp), %rcx
    cmp %rcx, %rax
    jle 3f
    mov 8(%rbx,%rbp), %rax
    mov (%rbx,%rbp), %rcx
    mov %rax, (%rbx,%rbp)
    mov %rcx, 8(%rbx,%rbp)
3:  add $8, %rbx
    jno 2b
    pop %rbx
    pop %rbp
4:  add $1, %rbx
    jno 1b
    pop %rbx
    pop %rbp
5:  ret

# ------------------------------------------------------------------ mandel
# : escaped? ( zr zi -- flag )  square swap square + limit > ;
    .balign 64
    .globl v1_escaped
v1_escaped:
    mov (%r15), %rax                # probe
    imul %r14, %r14
    DESCALE %r14
    mov 8(%r15), %rax               # probe
    mov (%r15), %rcx
    imul %rcx, %rcx
    DESCALE %rcx
    add %rcx, %r14
    add $8, %r15
    xor %ecx, %ecx
    cmp $0x10000, %r14
    setg %cl
    neg %rcx
    mov %rcx, %r14
    ret

# : step ( cr ci zr zi -- cr ci zr' zi' )
#   2dup fx* 2* 3 pick + >r  square swap square swap - 2 pick + r> ;
    .balign 64
    .globl v1_step
v1_step:
    mov 8(%r15), %rax               # probe
    mov (%r15), %rcx                # zr
    mov %rcx, %rdx
    imul %r14, %rdx
    DESCALE %rdx
    add %rdx, %rdx
    mov 16(%r15), %rax              # probe
    add 8(%r15), %rdx               # + ci
    imul %r14, %r14
    DESCALE %r14
    imul %rcx, %rcx
    DESCALE %rcx
    mov (%r15), %rax                # probe
    sub %r14, %rcx
    mov 16(%r15), %rax              # probe
    add 16(%r15), %rcx              # + cr
    mov %rcx, (%r15)
    mov %rdx, %r14
    ret

# : iterations ( cr ci -- n )  0 0 max-iter 0 do
#     2dup escaped? if 2drop 2drop i unloop exit then  step  loop
#   2drop 2drop max-iter ;
    .balign 64
    .globl v1_iterations
v1_iterations:
    sub $16, %r15
    mov %r14, 8(%r15)
    movq $0, (%r15)
    mov $0, %r14d
    mov $0, %eax
    mov $100, %edx
    DO_SETUP 3f
1:  mov 8(%r15), %rax               # probe
    mov (%r15), %rax
    sub $16, %r15
    mov %r14, 8(%r15)
    mov %rax, (%r15)
    call v1_escaped
    test %r14, %r14
    mov (%r15), %r14
    lea 8(%r15), %r15
    je 2f
    mov 24(%r15), %rax              # probe
    lea (%rbx,%rbp), %r14
    add $24, %r15
    pop %rbx
    pop %rbp
    ret
2:  call v1_step
    add $1, %rbx
    jno 1b
    pop %rbx
    pop %rbp
3:  mov 24(%r15), %rax              # probe
    add $24, %r15
    mov $100, %r14d
    ret

    .balign 64
    .globl v4_escaped
v4_escaped:                         # R13 = zr, R14 = zi
    mov (%r15), %rax                # probe
    imul %r14, %r14
    DESCALE %r14
    mov (%r15), %rax                # probe
    imul %r13, %r13
    DESCALE %r13
    add %r13, %r14
    xor %ecx, %ecx
    cmp $0x10000, %r14
    setg %cl
    neg %rcx
    mov %rcx, %r14
    mov %r12, %r13
    mov (%r15), %r12
    add $8, %r15
    ret

    .balign 64
    .globl v4_step
v4_step:                            # (%r15) = cr, R12 = ci, R13 = zr, R14 = zi
    mov (%r15), %rax                # probe
    mov %r13, %rdx
    imul %r14, %rdx
    DESCALE %rdx
    add %rdx, %rdx
    mov (%r15), %rax                # probe
    add %r12, %rdx
    imul %r14, %r14
    DESCALE %r14
    imul %r13, %r13
    DESCALE %r13
    mov (%r15), %rax                # probe
    sub %r14, %r13
    mov (%r15), %rax                # probe
    add (%r15), %r13
    mov %rdx, %r14
    ret

    .balign 64
    .globl v4_iterations
v4_iterations:                      # R13 = cr, R14 = ci
    sub $16, %r15
    mov %r12, 8(%r15)
    mov %r13, (%r15)
    mov %r14, %r12
    mov $0, %r13d
    mov $0, %r14d
    mov $0, %eax
    mov $100, %edx
    DO_SETUP 3f
1:  mov (%r15), %rax                # probe
    sub $16, %r15
    mov %r12, 8(%r15)
    mov %r13, (%r15)
    mov %r14, %r12
    call v4_escaped
    test %r14, %r14
    mov %r13, %r14
    mov %r12, %r13
    mov (%r15), %r12
    lea 8(%r15), %r15
    je 2f
    mov 16(%r15), %rax              # probe
    lea (%rbx,%rbp), %r14
    mov 8(%r15), %r13
    mov 16(%r15), %r12
    add $24, %r15
    pop %rbx
    pop %rbp
    ret
2:  call v4_step
    add $1, %rbx
    jno 1b
    pop %rbx
    pop %rbp
3:  mov 16(%r15), %rax              # probe
    mov $100, %r14d
    mov 8(%r15), %r13
    mov 16(%r15), %r12
    add $24, %r15
    ret

# ------------------------------------------------------------------ fib
# : fib  dup 2 < if drop 1 else dup 1- recurse swap 2 - recurse + then ;
    .balign 64
    .globl v1_fib
v1_fib:
    mov (%r15), %rax                # probe
    cmp $2, %r14
    jge 1f
    mov $1, %r14d
    jmp 2f
1:  mov (%r15), %rax                # probe
    sub $8, %r15
    mov %r14, (%r15)
    sub $1, %r14
    call v1_fib
    mov 8(%r15), %rax               # probe
    mov (%r15), %rax
    mov %r14, (%r15)
    lea -2(%rax), %r14
    call v1_fib
    add (%r15), %r14
    add $8, %r15
    mov (%r15), %rax                # probe
2:  ret

    .balign 64
    .globl v4_fib
v4_fib:
    mov (%r15), %rax                # probe
    cmp $2, %r14
    jge 1f
    mov $1, %r14d
    jmp 2f
1:  mov (%r15), %rax                # probe
    sub $8, %r15
    mov %r12, (%r15)
    mov %r13, %r12
    mov %r14, %r13
    sub $1, %r14
    call v4_fib
    mov (%r15), %rax                # probe
    mov %r13, %rax
    mov %r14, %r13
    lea -2(%rax), %r14
    call v4_fib
    add %r13, %r14
    mov %r12, %r13
    mov (%r15), %r12
    add $8, %r15
    mov (%r15), %rax                # probe
2:  ret
    .section .note.GNU-stack,"",@progbits
