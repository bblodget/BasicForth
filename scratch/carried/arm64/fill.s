// k_fill ( addr u char -- ) with the top in x20
    .text
    .globl k_fill
k_fill:
    ldr x9, [x19, #8]
    ldr x10, [x19]
    cbz x10, 2f
1:  strb w20, [x9], #1
    subs x10, x10, #1
    b.ne 1b
2:  ldr x20, [x19, #16]
    add x19, x19, #24
    ret
    .section .note.GNU-stack,"",%progbits
