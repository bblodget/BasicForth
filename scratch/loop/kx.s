    .text
.macro ENTER
    push %rbx
    push %rbp
    push %r14
    push %r15
    mov %rdi,%r15
    mov %rsi,%r8
    mov %rdx,%r9
    mov %rcx,%r10
.endm
.macro LEAVE
    mov %r14,%rax
    pop %r15
    pop %r14
    pop %rbp
    pop %rbx
    ret
.endm
    .globl ka,kb,kc,kd,ea,eb
    .p2align 6
ka: ENTER
0:  xor %r14d,%r14d
    mov %r8,%rax
    mov %r9,%rdx
    push %rdx
    push %rax
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov (%rsp),%r14
    mov (%r14),%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    mov $8,%r14d
    pop %rax
    pop %rdx
    mov %rax,%rsi
    sub %rdx,%rsi
    add %r14,%rax
    mov (%r15),%r14
    add $8,%r15
    mov %rax,%rdi
    sub %rdx,%rdi
    xor %rdi,%rsi
    js 2f
    push %rdx
    push %rax
    jmp 1b
2:  dec %r10
    jnz 0b
    LEAVE
    .p2align 6
kc: ENTER
0:  xor %r14d,%r14d
    mov %r8,%rbx
    mov %r9,%rbp
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov %rbx,%r14
    mov (%r14),%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    mov $8,%r14d
    mov %rbx,%rsi
    sub %rbp,%rsi
    add %r14,%rbx
    mov (%r15),%r14
    add $8,%r15
    mov %rbx,%rdi
    sub %rbp,%rdi
    xor %rdi,%rsi
    jns 1b
    dec %r10
    jnz 0b
    LEAVE
    .p2align 6
kd: ENTER
0:  xor %r14d,%r14d
    mov $0x8000000000000000,%rax
    mov %r9,%rbp
    sub %rax,%rbp
    mov %r8,%rbx
    sub %rbp,%rbx
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%r14
    mov (%r14),%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    mov $8,%r14d
    add %r14,%rbx
    mov (%r15),%r14
    lea 8(%r15),%r15
    jno 1b
    dec %r10
    jnz 0b
    LEAVE
    .p2align 6
kb: ENTER
0:  xor %r14d,%r14d
    mov $0x8000000000000000,%rax
    mov %r9,%rbp
    sub %rax,%rbp
    mov %r8,%rbx
    sub %rbp,%rbx
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%r14
    mov (%r14),%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r15),%rax
    add $8,%rbx
    jno 1b
    dec %r10
    jnz 0b
    LEAVE
    .p2align 6
ea: ENTER
0:  xor %r14d,%r14d
    mov %r8,%rax
    mov %r9,%rdx
    push %rdx
    push %rax
    .p2align 4
1:  pop %rax
    pop %rdx
    inc %rax
    cmp %rax,%rdx
    je 2f
    push %rdx
    push %rax
    jmp 1b
2:  dec %r10
    jnz 0b
    LEAVE
    .p2align 6
eb: ENTER
0:  xor %r14d,%r14d
    mov $0x8000000000000000,%rax
    mov %r9,%rbp
    sub %rax,%rbp
    mov %r8,%rbx
    sub %rbp,%rbx
    .p2align 4
1:  add $1,%rbx
    jno 1b
    dec %r10
    jnz 0b
    LEAVE
    .section .note.GNU-stack,"",@progbits
