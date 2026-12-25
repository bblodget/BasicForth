    .text
.macro ENTER
    stp x19,x20,[sp,#-16]!
    stp x27,x28,[sp,#-16]!
    mov x19,x0
    mov x12,x1
    mov x13,x2
    mov x14,x3
.endm
.macro LEAVE
    mov x0,x20
    ldp x27,x28,[sp],#16
    ldp x19,x20,[sp],#16
    ret
.endm
    .globl ka,kb,kc,kd,ea,eb
    .p2align 6
ka: ENTER
0:  mov x20,#0
    mov x9,x12
    mov x10,x13
    stp x9,x10,[sp,#-16]!
    .p2align 4
1:  str x20,[x19,#-8]!
    ldr x20,[sp]
    ldr x20,[x20]
    ldr xzr,[x19,#8]
    ldr x9,[x19],#8
    add x20,x9,x20
    str x20,[x19,#-8]!
    mov x20,#8
    ldp x9,x10,[sp],#16
    mov x11,x20
    ldr x20,[x19],#8
    sub x16,x9,x10
    add x9,x9,x11
    sub x17,x9,x10
    eor x16,x16,x17
    tbnz x16,#63,2f
    stp x9,x10,[sp,#-16]!
    b 1b
2:  subs x14,x14,#1
    b.ne 0b
    LEAVE
    .p2align 6
kc: ENTER
0:  mov x20,#0
    mov x27,x12
    mov x28,x13
    .p2align 4
1:  str x20,[x19,#-8]!
    mov x20,x27
    ldr x20,[x20]
    ldr xzr,[x19,#8]
    ldr x9,[x19],#8
    add x20,x9,x20
    str x20,[x19,#-8]!
    mov x20,#8
    mov x11,x20
    ldr x20,[x19],#8
    sub x16,x27,x28
    add x27,x27,x11
    sub x17,x27,x28
    eor x16,x16,x17
    tbz x16,#63,1b
    subs x14,x14,#1
    b.ne 0b
    LEAVE
    .p2align 6
kd: ENTER
0:  mov x20,#0
    mov x9,#0x8000000000000000
    sub x28,x13,x9
    sub x27,x12,x28
    .p2align 4
1:  str x20,[x19,#-8]!
    add x20,x27,x28
    ldr x20,[x20]
    ldr xzr,[x19,#8]
    ldr x9,[x19],#8
    add x20,x9,x20
    str x20,[x19,#-8]!
    mov x20,#8
    adds x27,x27,x20
    ldr x20,[x19],#8
    b.vc 1b
    subs x14,x14,#1
    b.ne 0b
    LEAVE
    .p2align 6
kb: ENTER
0:  mov x20,#0
    mov x9,#0x8000000000000000
    sub x28,x13,x9
    sub x27,x12,x28
    .p2align 4
1:  str x20,[x19,#-8]!
    add x20,x27,x28
    ldr x20,[x20]
    ldr xzr,[x19,#8]
    ldr x9,[x19],#8
    add x20,x9,x20
    adds x27,x27,#8
    b.vc 1b
    subs x14,x14,#1
    b.ne 0b
    LEAVE
    .p2align 6
ea: ENTER
0:  mov x20,#0
    mov x9,x12
    mov x10,x13
    stp x9,x10,[sp,#-16]!
    .p2align 4
1:  ldp x9,x10,[sp],#16
    add x9,x9,#1
    cmp x9,x10
    b.eq 2f
    stp x9,x10,[sp,#-16]!
    b 1b
2:  subs x14,x14,#1
    b.ne 0b
    LEAVE
    .p2align 6
eb: ENTER
0:  mov x20,#0
    mov x9,#0x8000000000000000
    sub x28,x13,x9
    sub x27,x12,x28
    .p2align 4
1:  adds x27,x27,#1
    b.vc 1b
    subs x14,x14,#1
    b.ne 0b
    LEAVE
    .section .note.GNU-stack,"",%progbits
