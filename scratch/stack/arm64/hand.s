// The same words by hand, as two compilers that keep stack items in registers
// would lay them down. See x86/hand.s for what v1 and v4 are. Here v4 has the
// top three items in X20, X21 and X22.
    .text

.macro DESCALE r                    // 1125899906842624 + 14 rshift 68719476736 -
    mov x10, #0x4000000000000
    add \r, \r, x10
    lsr \r, \r, #14
    mov x10, #0x1000000000
    sub \r, \r, x10
.endm
.macro DO_SETUP skip                // do, with the index in X9 and the limit in X10
    cmp x9, x10
    b.eq \skip
    stp x27, x28, [sp, #-16]!
    eor x28, x10, #0x8000000000000000
    sub x27, x9, x28
.endm

// ------------------------------------------------------------------ matrix
    .balign 64
    .globl v1_innerproduct
v1_innerproduct:
    stp x29, x30, [sp, #-16]!
    str x20, [x19, #-8]!
    mov x20, #0
    mov x9, #0
    mov x10, #100
    DO_SETUP 2f
1:  ldr xzr, [x19, #8]              // the probe of `over`
    ldr x9, [x19, #8]               // a
    ldr x10, [x9]
    ldr x11, [x19]                  // b
    ldr x12, [x11]
    mul x10, x10, x12
    add x20, x10, x20
    add x9, x9, #8
    add x11, x11, #0x320
    str x9, [x19, #8]
    str x11, [x19]
    adds x27, x27, #1
    b.vc 1b
    ldp x27, x28, [sp], #16
2:  add x19, x19, #16
    ldp x29, x30, [sp], #16
    ret

    .balign 64
    .globl v4_innerproduct
v4_innerproduct:                    // X21 = a, X20 = b
    stp x29, x30, [sp, #-16]!
    str x22, [x19, #-8]!
    mov x22, x21
    mov x21, x20
    mov x20, #0
    mov x9, #0
    mov x10, #100
    DO_SETUP 2f
1:  ldr xzr, [x19]                  // the probe
    ldr x10, [x22]
    ldr x12, [x21]
    mul x10, x10, x12
    add x20, x10, x20
    add x22, x22, #8
    add x21, x21, #0x320
    adds x27, x27, #1
    b.vc 1b
    ldp x27, x28, [sp], #16
2:  ldp x21, x22, [x19], #16
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------------ bubble
    .balign 64
    .globl v1_bubble
v1_bubble:
    nop
    str x20, [x19, #-8]!
    mov x20, #1
    mov x9, #1
    mov x10, #6000
    DO_SETUP 5f
1:  mov x10, #6000
    add x11, x27, x28
    sub x10, x10, x11
    lsl x10, x10, #3
    adrp x9, list_data
    add x9, x9, :lo12:list_data
    add x10, x9, x10
    DO_SETUP 4f
2:  add x10, x27, x28
    ldp x11, x9, [x10]
    cmp x9, x11
    b.le 3f
    add x10, x27, x28
    ldp x11, x9, [x10]
    stp x9, x11, [x10]
3:  adds x27, x27, #8
    b.vc 2b
    ldp x27, x28, [sp], #16
4:  adds x27, x27, #1
    b.vc 1b
    ldp x27, x28, [sp], #16
5:  nop
    ret

// ------------------------------------------------------------------ mandel
    .balign 64
    .globl v1_escaped
v1_escaped:
    nop
    ldr xzr, [x19]                  // probe
    mul x20, x20, x20
    DESCALE x20
    ldr xzr, [x19, #8]              // probe
    ldr x9, [x19], #8
    mul x9, x9, x9
    DESCALE x9
    add x20, x9, x20
    cmp x20, #0x10, lsl #12
    csetm x20, gt
    nop
    ret

    .balign 64
    .globl v1_step
v1_step:
    stp x29, x30, [sp, #-16]!
    ldr xzr, [x19, #8]              // probe
    ldr x9, [x19]                   // zr
    mul x11, x9, x20
    DESCALE x11
    lsl x11, x11, #1
    ldr xzr, [x19, #16]             // probe
    ldr x12, [x19, #8]              // ci
    add x11, x12, x11
    mul x20, x20, x20
    DESCALE x20
    mul x9, x9, x9
    DESCALE x9
    sub x9, x9, x20
    ldr xzr, [x19, #16]             // probe
    ldr x12, [x19, #16]             // cr
    add x9, x12, x9
    str x9, [x19]
    mov x20, x11
    ldp x29, x30, [sp], #16
    ret

    .balign 64
    .globl v1_iterations
v1_iterations:
    stp x29, x30, [sp, #-16]!
    str x20, [x19, #-8]!
    str xzr, [x19, #-8]!
    mov x20, #0
    mov x9, #0
    mov x10, #100
    DO_SETUP 3f
1:  ldr xzr, [x19, #8]              // probe
    ldr x9, [x19]
    stp x9, x20, [x19, #-16]!
    bl v1_escaped
    mov x9, x20
    ldr x20, [x19], #8
    cbz x9, 2f
    ldr xzr, [x19, #24]             // probe
    add x20, x27, x28
    add x19, x19, #24
    ldp x27, x28, [sp], #16
    ldp x29, x30, [sp], #16
    ret
2:  bl v1_step
    adds x27, x27, #1
    b.vc 1b
    ldp x27, x28, [sp], #16
3:  ldr xzr, [x19, #24]             // probe
    add x19, x19, #24
    mov x20, #100
    ldp x29, x30, [sp], #16
    ret

    .balign 64
    .globl v4_escaped
v4_escaped:                         // X21 = zr, X20 = zi
    nop
    ldr xzr, [x19]                  // probe
    mul x20, x20, x20
    DESCALE x20
    ldr xzr, [x19]                  // probe
    mul x9, x21, x21
    DESCALE x9
    add x20, x9, x20
    cmp x20, #0x10, lsl #12
    csetm x20, gt
    mov x21, x22
    ldr x22, [x19], #8
    nop
    ret

    .balign 64
    .globl v4_step
v4_step:                            // [X19] = cr, X22 = ci, X21 = zr, X20 = zi
    stp x29, x30, [sp, #-16]!
    ldr xzr, [x19]                  // probe
    mul x11, x21, x20
    DESCALE x11
    lsl x11, x11, #1
    ldr xzr, [x19]                  // probe
    add x11, x22, x11
    mul x20, x20, x20
    DESCALE x20
    mul x9, x21, x21
    DESCALE x9
    sub x9, x9, x20
    ldr xzr, [x19]                  // probe
    ldr x12, [x19]                  // cr
    add x21, x12, x9
    mov x20, x11
    ldp x29, x30, [sp], #16
    ret

    .balign 64
    .globl v4_iterations
v4_iterations:                      // X21 = cr, X20 = ci
    stp x29, x30, [sp, #-16]!
    stp x21, x22, [x19, #-16]!
    mov x22, x20
    mov x21, #0
    mov x20, #0
    mov x9, #0
    mov x10, #100
    DO_SETUP 3f
1:  ldr xzr, [x19]                  // probe
    stp x21, x22, [x19, #-16]!
    mov x22, x20
    bl v4_escaped
    mov x9, x20
    mov x20, x21
    mov x21, x22
    ldr x22, [x19], #8
    cbz x9, 2f
    ldr xzr, [x19, #16]             // probe
    add x20, x27, x28
    ldp x21, x22, [x19, #8]
    add x19, x19, #24
    ldp x27, x28, [sp], #16
    ldp x29, x30, [sp], #16
    ret
2:  bl v4_step
    adds x27, x27, #1
    b.vc 1b
    ldp x27, x28, [sp], #16
3:  ldr xzr, [x19, #16]             // probe
    mov x20, #100
    ldp x21, x22, [x19, #8]
    add x19, x19, #24
    ldp x29, x30, [sp], #16
    ret

// ------------------------------------------------------------------ fib
    .balign 64
    .globl v1_fib
v1_fib:
    stp x29, x30, [sp, #-16]!
    ldr xzr, [x19]                  // probe
    cmp x20, #2
    b.ge 1f
    mov x20, #1
    b 2f
1:  ldr xzr, [x19]                  // probe
    str x20, [x19, #-8]!
    sub x20, x20, #1
    bl v1_fib
    ldr xzr, [x19, #8]              // probe
    ldr x9, [x19]
    str x20, [x19]
    sub x20, x9, #2
    bl v1_fib
    ldr xzr, [x19, #8]              // probe
    ldr x9, [x19], #8
    add x20, x9, x20
2:  ldp x29, x30, [sp], #16
    ret

    .balign 64
    .globl v4_fib
v4_fib:
    stp x29, x30, [sp, #-16]!
    ldr xzr, [x19]                  // probe
    cmp x20, #2
    b.ge 1f
    mov x20, #1
    b 2f
1:  ldr xzr, [x19]                  // probe
    str x22, [x19, #-8]!
    mov x22, x21
    mov x21, x20
    sub x20, x20, #1
    bl v4_fib
    ldr xzr, [x19]                  // probe
    mov x9, x21
    mov x21, x20
    sub x20, x9, #2
    bl v4_fib
    ldr xzr, [x19]                  // probe
    add x20, x21, x20
    mov x21, x22
    ldr x22, [x19], #8
2:  ldp x29, x30, [sp], #16
    ret
    .section .note.GNU-stack,"",%progbits
