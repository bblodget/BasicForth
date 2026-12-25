    .text
.macro ENTER
    stp x19,x20,[sp,#-16]!
    stp x27,x28,[sp,#-16]!
    mov x19,x0
    mov x12,x1
    mov x13,x2
    mov x14,x3
    mov x20,x4
.endm
.macro LEAVE
    mov x0,x20
    ldp x27,x28,[sp],#16
    ldp x19,x20,[sp],#16
    ret
.endm
.macro REGPAIR
    mov x9,#0x8000000000000000
    sub x28,x13,x9
    neg x27,x28
.endm
.macro NEXTREP
    subs x14,x14,#1
    b.ne 0b
    LEAVE
.endm
    .globl fa,fb,sa,sb
    .p2align 6
fa: ENTER
0:  REGPAIR
    mov x20,#0
    .p2align 4
1:  str x20,[x19,#-8]!
    mov x20,x12
    add x20,x20,#0
    str x20,[x19,#-8]!
    add x20,x27,x28
    lsl x20,x20,#3
    ldr xzr,[x19,#8]
    ldr x9,[x19],#8
    add x20,x9,x20
    ldr x20,[x20]
    ldr x9,[x19],#8
    add x20,x9,x20
    adds x27,x27,#1
    b.vc 1b
    NEXTREP
    .p2align 6
fb: ENTER
0:  REGPAIR
    mov x20,#0
    .p2align 4
1:  str x20,[x19,#-8]!
    add x9,x27,x28
    mov x10,x12
    add x10,x10,#0
    ldr x20,[x10,x9,lsl #3]
    ldr x9,[x19],#8
    add x20,x9,x20
    adds x27,x27,#1
    b.vc 1b
    NEXTREP
    .p2align 6
sa: ENTER
0:  REGPAIR
    .p2align 4
1:  str x20,[x19,#-8]!
    mov x20,#7
    str x20,[x19,#-8]!
    add x20,x27,x28
    lsl x20,x20,#3
    mov x10,x12
    add x10,x10,#0
    add x20,x20,x10
    ldp x9,x10,[x19],#16
    str x9,[x20]
    mov x20,x10
    adds x27,x27,#1
    b.vc 1b
    NEXTREP
    .p2align 6
sb: ENTER
0:  REGPAIR
    .p2align 4
1:  add x9,x27,x28
    mov x10,x12
    add x10,x10,#0
    mov x11,#7
    str x11,[x10,x9,lsl #3]
    adds x27,x27,#1
    b.vc 1b
    NEXTREP
    .section .note.GNU-stack,"",%progbits
