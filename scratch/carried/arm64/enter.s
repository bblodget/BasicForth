// long enter1(void *word, long *dsp, long tos, long **dsp_out)
// long enter3(void *word, long *dsp, long tos, long nos, long third, long **dsp_out)
    .text
    .globl enter1, enter3
enter1:
    mov x5, x3
    mov x3, #0
    mov x4, #0
enter3:
    stp x29, x30, [sp, #-64]!
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x27, x28, [sp, #48]
    stp x5, x5, [sp, #-16]!
    mov x19, x1
    mov x20, x2
    mov x21, x3
    mov x22, x4
    blr x0
    ldp x5, x9, [sp], #16
    str x19, [x5]
    mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x27, x28, [sp, #48]
    ldp x29, x30, [sp], #64
    ret
    .section .note.GNU-stack,"",%progbits
