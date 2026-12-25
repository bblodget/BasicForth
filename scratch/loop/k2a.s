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
.macro MEMPAIR
    mov x9,x12
    mov x10,x13
    stp x9,x10,[sp,#-16]!
.endm
.macro REGPAIR
    mov x9,#0x8000000000000000
    sub x28,x13,x9
    sub x27,x12,x28
.endm
.macro OLDPLUSLOOP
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
.endm
.macro NEXTREP
    subs x14,x14,#1
    b.ne 0b
    LEAVE
.endm
    .globl sa,sr,sf,sw,sd,ba,br,bw
    .p2align 6
sa: ENTER
0:  MEMPAIR
    .p2align 4
1:  str x20,[x19,#-8]!
    mov x20,#0
    str x20,[x19,#-8]!
    ldr x20,[sp]
    ldp x9,x10,[x19],#16
    strb w9,[x20]
    mov x20,x10
    ldr xzr,[x19]
    str x20,[x19,#-8]!
    OLDPLUSLOOP
2:  NEXTREP
    .p2align 6
sr: ENTER
0:  REGPAIR
    .p2align 4
1:  str x20,[x19,#-8]!
    mov x20,#0
    str x20,[x19,#-8]!
    add x20,x27,x28
    ldp x9,x10,[x19],#16
    strb w9,[x20]
    mov x20,x10
    ldr xzr,[x19]
    str x20,[x19,#-8]!
    adds x27,x27,x20
    ldr x20,[x19],#8
    b.vc 1b
    NEXTREP
    .p2align 6
sf: ENTER
0:  MEMPAIR
    .p2align 4
1:  ldr x9,[sp]
    strb wzr,[x9]
    ldr xzr,[x19]
    str x20,[x19,#-8]!
    OLDPLUSLOOP
2:  NEXTREP
    .p2align 6
sw: ENTER
0:  REGPAIR
    .p2align 4
1:  strb wzr,[x27,x28]
    ldr xzr,[x19]
    str x20,[x19,#-8]!
    adds x27,x27,x20
    ldr x20,[x19],#8
    b.vc 1b
    NEXTREP
    .p2align 6
sd: ENTER
0:  REGPAIR
    .p2align 4
1:  strb wzr,[x27,x28]
    ldr xzr,[x19]
    adds x27,x27,x20
    b.vc 1b
    NEXTREP
    .p2align 6
ba: ENTER
0:  MEMPAIR
    .p2align 4
1:  str x20,[x19,#-8]!
    ldr x20,[sp]
    ldp x20,x9,[x20]
    str x9,[x19,#-8]!
    mov x10,x20
    ldp x9,x20,[x19],#16
    cmp x9,x10
    b.le 3f
    brk #1
3:  str x20,[x19,#-8]!
    mov x20,#8
    OLDPLUSLOOP
2:  NEXTREP
    .p2align 6
br: ENTER
0:  REGPAIR
    .p2align 4
1:  str x20,[x19,#-8]!
    add x20,x27,x28
    ldp x20,x9,[x20]
    str x9,[x19,#-8]!
    mov x10,x20
    ldp x9,x20,[x19],#16
    cmp x9,x10
    b.le 3f
    brk #1
3:  str x20,[x19,#-8]!
    mov x20,#8
    adds x27,x27,x20
    ldr x20,[x19],#8
    b.vc 1b
    NEXTREP
    .p2align 6
bw: ENTER
0:  REGPAIR
    .p2align 4
1:  str x20,[x19,#-8]!
    add x9,x27,x28
    ldp x20,x9,[x9]
    str x9,[x19,#-8]!
    mov x10,x20
    ldp x9,x20,[x19],#16
    cmp x9,x10
    b.le 3f
    brk #1
3:  adds x27,x27,#8
    b.vc 1b
    NEXTREP
    .section .note.GNU-stack,"",%progbits
