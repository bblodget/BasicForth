    .text
.macro ENTER
    push %rbx
    push %rbp
    push %r14
    push %r15
    mov %rdi,%r15
    mov %rcx,%r10
    mov %r8,%r14
    mov %rsi,%r8
    mov %rdx,%r9
.endm
.macro LEAVE
    mov %r14,%rax
    pop %r15
    pop %r14
    pop %rbp
    pop %rbx
    ret
.endm
.macro REGPAIR
    mov $0x8000000000000000,%rax
    mov %r9,%rbp
    sub %rax,%rbp
    xor %ebx,%ebx
    sub %rbp,%rbx
.endm
.macro NEXTREP
    dec %r10
    jnz 0b
    LEAVE
.endm
    .globl fa,fb,sa,sb
    .p2align 6
fa: ENTER
0:  REGPAIR
    xor %r14d,%r14d
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov %r8,%r14
    sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%r14
    shl $3,%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r14),%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r15),%rax
    add $1,%rbx
    jno 1b
    NEXTREP
    .p2align 6
fb: ENTER
0:  REGPAIR
    xor %r14d,%r14d
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%rax
    mov (%r8,%rax,8),%r14
    add (%r15),%r14
    add $8,%r15
    mov (%r15),%rax
    add $1,%rbx
    jno 1b
    NEXTREP
    .p2align 6
sa: ENTER
0:  REGPAIR
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov $7,%r14d
    sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%r14
    shl $3,%r14
    add %r8,%r14
    mov (%r15),%rcx
    mov 8(%r15),%rax
    mov %rcx,(%r14)
    add $16,%r15
    mov %rax,%r14
    add $1,%rbx
    jno 1b
    NEXTREP
    .p2align 6
sb: ENTER
0:  REGPAIR
    .p2align 4
1:  lea (%rbx,%rbp),%rax
    movq $7,(%r8,%rax,8)
    add $1,%rbx
    jno 1b
    NEXTREP
    .section .note.GNU-stack,"",@progbits
