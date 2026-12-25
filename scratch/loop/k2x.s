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
.macro MEMPAIR
    mov %r8,%rax
    mov %r9,%rdx
    push %rdx
    push %rax
.endm
.macro REGPAIR
    mov $0x8000000000000000,%rax
    mov %r9,%rbp
    sub %rax,%rbp
    mov %r8,%rbx
    sub %rbp,%rbx
.endm
.macro OLDPLUSLOOP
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
.endm
.macro NEXTREP
    dec %r10
    jnz 0b
    LEAVE
.endm
    .globl sa,sr,sf,sw,sd,ba,br,bw
    .p2align 6
sa: ENTER
0:  MEMPAIR
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov $0,%r14d
    sub $8,%r15
    mov %r14,(%r15)
    mov (%rsp),%r14
    mov (%r15),%rcx
    mov 8(%r15),%rax
    mov %cl,(%r14)
    add $16,%r15
    mov %rax,%r14
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    OLDPLUSLOOP
2:  NEXTREP
    .p2align 6
sr: ENTER
0:  REGPAIR
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov $0,%r14d
    sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%r14
    mov (%r15),%rcx
    mov 8(%r15),%rax
    mov %cl,(%r14)
    add $16,%r15
    mov %rax,%r14
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    add %r14,%rbx
    mov (%r15),%r14
    lea 8(%r15),%r15
    jno 1b
    NEXTREP
    .p2align 6
sf: ENTER
0:  MEMPAIR
    .p2align 4
1:  mov (%rsp),%rax
    movb $0,(%rax)
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    OLDPLUSLOOP
2:  NEXTREP
    .p2align 6
sw: ENTER
0:  REGPAIR
    .p2align 4
1:  movb $0,(%rbx,%rbp)
    mov (%r15),%rax
    sub $8,%r15
    mov %r14,(%r15)
    add %r14,%rbx
    mov (%r15),%r14
    lea 8(%r15),%r15
    jno 1b
    NEXTREP
    .p2align 6
sd: ENTER
0:  REGPAIR
    .p2align 4
1:  movb $0,(%rbx,%rbp)
    mov (%r15),%rax
    add %r14,%rbx
    jno 1b
    NEXTREP
    .p2align 6
ba: ENTER
0:  MEMPAIR
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov (%rsp),%r14
    mov 8(%r14),%rax
    mov (%r14),%r14
    sub $8,%r15
    mov %rax,(%r15)
    cmp %r14,(%r15)
    mov 8(%r15),%r14
    lea 16(%r15),%r15
    jle 3f
    ud2
3:  sub $8,%r15
    mov %r14,(%r15)
    mov $8,%r14d
    OLDPLUSLOOP
2:  NEXTREP
    .p2align 6
br: ENTER
0:  REGPAIR
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    lea (%rbx,%rbp),%r14
    mov 8(%r14),%rax
    mov (%r14),%r14
    sub $8,%r15
    mov %rax,(%r15)
    cmp %r14,(%r15)
    mov 8(%r15),%r14
    lea 16(%r15),%r15
    jle 3f
    ud2
3:  sub $8,%r15
    mov %r14,(%r15)
    mov $8,%r14d
    add %r14,%rbx
    mov (%r15),%r14
    lea 8(%r15),%r15
    jno 1b
    NEXTREP
    .p2align 6
bw: ENTER
0:  REGPAIR
    .p2align 4
1:  sub $8,%r15
    mov %r14,(%r15)
    mov 8(%rbx,%rbp),%rax
    mov (%rbx,%rbp),%r14
    sub $8,%r15
    mov %rax,(%r15)
    cmp %r14,(%r15)
    mov 8(%r15),%r14
    lea 16(%r15),%r15
    jle 3f
    ud2
3:  add $8,%rbx
    jno 1b
    NEXTREP
    .section .note.GNU-stack,"",@progbits
