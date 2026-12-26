# long enter1(void *word, long *dsp, long tos, long **dsp_out)
# long enter3(void *word, long *dsp, long tos, long nos, long third, long **dsp_out)
    .text
    .globl enter1, enter3
enter1:
    mov %rcx, %r9
    xor %ecx, %ecx
    xor %r8d, %r8d
enter3:
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15
    push %r9
    mov %rsi, %r15
    mov %rdx, %r14
    mov %rcx, %r13
    mov %r8, %r12
    call *%rdi
    pop %r9
    mov %r15, (%r9)
    mov %r14, %rax
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret
    .section .note.GNU-stack,"",@progbits
