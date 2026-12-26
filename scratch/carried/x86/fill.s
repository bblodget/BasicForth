# k_fill ( addr u char -- ) with the top in r14
    .text
    .globl k_fill
k_fill:
    push %rdi
    push %rcx
    mov 0x8(%r15), %rdi
    mov (%r15), %rcx
    mov %r14b, %al
    rep stosb
    mov 0x10(%r15), %r14
    add $0x18, %r15
    pop %rcx
    pop %rdi
    ret
    .section .note.GNU-stack,"",@progbits
