// Variant A: what BasicForth compiles today. Made by capture.py from `dis`; do not edit.

    .balign 64
    PADDING
    .type w__rot, %function
w__rot:
    stp	x29, x30, [sp, #-16]!
    ldr	x9, [x19]                               // rot
    ldr	x10, [x19, #8]
    ldr	x11, [x19, #16]
    str	x10, [x19, #16]
    str	x9, [x19, #8]
    str	x11, [x19]
    ldr	x9, [x19]                               // rot
    ldr	x10, [x19, #8]
    ldr	x11, [x19, #16]
    str	x10, [x19, #16]
    str	x9, [x19, #8]
    str	x11, [x19]
    ldp	x29, x30, [sp], #16
    ret
    .size w__rot, . - w__rot

    .balign 64
    PADDING
    .type w_fill, %function
w_fill:
    stp	x29, x30, [sp, #-16]!
    bl	w__rot                                   // -rot
.Lw_fill_8:
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8
    cmp	x9, #0x0
    b.le	.Lw_fill_104
    ldr	x9, [x19], #8                           // >r
    str	x9, [sp, #-16]!
    ldr	x9, [x19]                               // 2dup
    ldr	x10, [x19, #8]
    sub	x19, x19, #0x10
    str	x9, [x19]
    str	x10, [x19, #8]
    ldr	x9, [x19], #8                           // c!
    ldr	x10, [x19], #8
    strb	w10, [x9]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [sp], #16                           // r>
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // 1-
    sub	x9, x9, #0x1
    str	x9, [x19]
    b	.Lw_fill_8
.Lw_fill_104:
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    ldr	x9, [x19]                               // 2drop
    ldr	x9, [x19, #8]
    add	x19, x19, #0x10
    ldp	x29, x30, [sp], #16
    ret
    .size w_fill, . - w_fill

    .balign 64
    PADDING
    .type w_k_empty, %function
w_k_empty:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_empty_60
    stp	x9, x10, [sp, #-16]!
.Lw_k_empty_36:
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_empty_60
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_empty_36
.Lw_k_empty_60:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_empty, . - w_k_empty

    .balign 64
    PADDING
    .type w_k_inc, %function
w_k_inc:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_inc_124
    stp	x9, x10, [sp, #-16]!
.Lw_k_inc_36:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_inc_124
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_inc_36
.Lw_k_inc_124:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_inc, . - w_k_inc

    .balign 64
    PADDING
    .type w_k_incsum, %function
w_k_incsum:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_incsum_156
    stp	x9, x10, [sp, #-16]!
.Lw_k_incsum_60:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_incsum_156
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_incsum_60
.Lw_k_incsum_156:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_incsum, . - w_k_incsum

    .balign 64
    PADDING
    .type w_k_dup, %function
w_k_dup:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_dup_92
    stp	x9, x10, [sp, #-16]!
.Lw_k_dup_36:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_dup_92
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_dup_36
.Lw_k_dup_92:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_dup, . - w_k_dup

    .balign 64
    PADDING
    .type w_fib, %function
w_fib:
    stp	x29, x30, [sp, #-16]!
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8
    cmp	x9, #0x2
    b.ge	.Lw_fib_44
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    mov	x9, #0x1
    str	x9, [x19, #-8]!
    b	.Lw_fib_116
.Lw_fib_44:
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // 1-
    sub	x9, x9, #0x1
    str	x9, [x19]
    bl	w_fib                                    // fib
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    ldr	x9, [x19]
    sub	x9, x9, #0x2
    str	x9, [x19]
    bl	w_fib                                    // fib
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
.Lw_fib_116:
    ldp	x29, x30, [sp], #16
    ret
    .size w_fib, . - w_fib

    .balign 64
    PADDING
    .type w_k_fib, %function
w_k_fib:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_fib_104
    stp	x9, x10, [sp, #-16]!
.Lw_k_fib_60:
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    mov	x9, #0x14
    str	x9, [x19, #-8]!
    bl	w_fib                                    // fib
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_fib_104
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_fib_60
.Lw_k_fib_104:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_fib, . - w_k_fib

    .balign 64
    PADDING
    .type w_k_bubble, %function
w_k_bubble:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_bubble_236
    stp	x9, x10, [sp, #-16]!
.Lw_k_bubble_36:
    adr	x9, cells_buf+8184                      // cells-buf + 8184
    str	x9, [x19, #-8]!
    adr	x9, cells_buf                           // cells-buf
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_bubble_212
    stp	x9, x10, [sp, #-16]!
.Lw_k_bubble_76:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // 2@
    ldp	x10, x11, [x9]
    stp	x10, x11, [x19, #-8]!
    ldp	x10, x9, [x19], #16
    cmp	x9, x10
    b.le	.Lw_k_bubble_168
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // 2@
    ldp	x10, x11, [x9]
    stp	x10, x11, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldp	x9, x10, [x19]                          // 2!
    ldr	x11, [x19, #16]
    stp	x10, x11, [x9]
    add	x19, x19, #0x18
.Lw_k_bubble_168:
    mov	x9, #0x8
    str	x9, [x19, #-8]!
    ldp	x9, x10, [sp], #16
    ldr	x11, [x19], #8
    sub	x16, x9, x10
    add	x9, x9, x11
    sub	x17, x9, x10
    eor	x16, x16, x17
    tbnz	x16, #63, .Lw_k_bubble_212
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_bubble_76
.Lw_k_bubble_212:
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_bubble_236
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_bubble_36
.Lw_k_bubble_236:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_bubble, . - w_k_bubble

    .balign 64
    PADDING
    .type w_primes, %function
w_primes:
    stp	x29, x30, [sp, #-16]!
    adr	x9, flags                               // flags
    str	x9, [x19, #-8]!
    mov	x9, #0x1ffe
    str	x9, [x19, #-8]!
    mov	x9, #0x1
    str	x9, [x19, #-8]!
    bl	w_fill                                   // fill
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    mov	x9, #0x3
    str	x9, [x19, #-8]!
    ldr	x9, eflag                               // eflag
    str	x9, [x19, #-8]!
    adr	x9, flags                               // flags
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_primes_404
    stp	x9, x10, [sp, #-16]!
.Lw_primes_88:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // c@
    ldrb	w9, [x9]
    str	x9, [x19]
    ldr	x9, [x19], #8
    cbz	x9, .Lw_primes_368
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldr	x9, eflag                               // eflag
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // <
    ldr	x10, [x19]
    cmp	x10, x9
    csetm	x10, lt
    str	x10, [x19]
    ldr	x9, [x19], #8
    cbz	x9, .Lw_primes_316
    ldr	x9, eflag                               // eflag
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_primes_312
    stp	x9, x10, [sp, #-16]!
.Lw_primes_240:
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // c!
    ldr	x10, [x19], #8
    strb	w10, [x9]
    ldr	x9, [x19]                               // dup
    str	x9, [x19, #-8]!
    ldp	x9, x10, [sp], #16
    ldr	x11, [x19], #8
    sub	x16, x9, x10
    add	x9, x9, x11
    sub	x17, x9, x10
    eor	x16, x16, x17
    tbnz	x16, #63, .Lw_primes_312
    stp	x9, x10, [sp, #-16]!
    b	.Lw_primes_240
.Lw_primes_312:
    b	.Lw_primes_324
.Lw_primes_316:
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
.Lw_primes_324:
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    ldr	x9, [x19]                               // 1+
    add	x9, x9, #0x1
    str	x9, [x19]
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
.Lw_primes_368:
    ldr	x9, [x19]
    add	x9, x9, #0x2
    str	x9, [x19]
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_primes_404
    stp	x9, x10, [sp, #-16]!
    b	.Lw_primes_88
.Lw_primes_404:
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    ldp	x29, x30, [sp], #16
    ret
    .size w_primes, . - w_primes

    .balign 64
    PADDING
    .type w_k_siev, %function
w_k_siev:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_siev_96
    stp	x9, x10, [sp, #-16]!
.Lw_k_siev_60:
    ldr	x9, [x19]                               // drop
    add	x19, x19, #0x8
    bl	w_primes                                 // primes
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_siev_96
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_siev_60
.Lw_k_siev_96:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_siev, . - w_k_siev

    .balign 64
    PADDING
    .type w_f_juggle, %function
w_f_juggle:
    stp	x29, x30, [sp, #-16]!
    ldr	x9, [x19, #8]                           // over
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldr	x9, [x19], #8                           // >r
    str	x9, [sp, #-16]!
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldr	x9, [sp], #16                           // r>
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // *
    ldr	x10, [x19]
    mul	x10, x10, x9
    str	x10, [x19]
    ldp	x29, x30, [sp], #16
    ret
    .size w_f_juggle, . - w_f_juggle

    .balign 64
    PADDING
    .type w_k_juggle, %function
w_k_juggle:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_juggle_128
    stp	x9, x10, [sp, #-16]!
.Lw_k_juggle_60:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    mov	x9, #0x3
    str	x9, [x19, #-8]!
    mov	x9, #0x5
    str	x9, [x19, #-8]!
    bl	w_f_juggle                               // f-juggle
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_juggle_128
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_juggle_60
.Lw_k_juggle_128:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_juggle, . - w_k_juggle

    .balign 64
    PADDING
    .type w_f_mix, %function
w_f_mix:
    stp	x29, x30, [sp, #-16]!
    ldr	x9, [x19]                               // rot
    ldr	x10, [x19, #8]
    ldr	x11, [x19, #16]
    str	x10, [x19, #16]
    str	x9, [x19, #8]
    str	x11, [x19]
    ldr	x9, [x19, #8]                           // over
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldr	x9, [x19], #8                           // >r
    str	x9, [sp, #-16]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    ldr	x9, [sp], #16                           // r>
    str	x9, [x19, #-8]!
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldp	x29, x30, [sp], #16
    ret
    .size w_f_mix, . - w_f_mix

    .balign 64
    PADDING
    .type w_k_mix, %function
w_k_mix:
    stp	x29, x30, [sp, #-16]!
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]                               // swap
    ldr	x10, [x19, #8]
    str	x10, [x19]
    str	x9, [x19, #8]
    mov	x9, #0x0
    str	x9, [x19, #-8]!
    ldr	x9, [x19]
    ldr	x10, [x19, #8]
    add	x19, x19, #0x10
    cmp	x9, x10
    b.eq	.Lw_k_mix_128
    stp	x9, x10, [sp, #-16]!
.Lw_k_mix_60:
    ldr	x9, [sp]                                // r@ or i
    str	x9, [x19, #-8]!
    mov	x9, #0x3
    str	x9, [x19, #-8]!
    mov	x9, #0x5
    str	x9, [x19, #-8]!
    bl	w_f_mix                                  // f-mix
    ldr	x9, [x19], #8                           // +
    ldr	x10, [x19]
    add	x10, x10, x9
    str	x10, [x19]
    ldp	x9, x10, [sp], #16
    add	x9, x9, #0x1
    cmp	x9, x10
    b.eq	.Lw_k_mix_128
    stp	x9, x10, [sp, #-16]!
    b	.Lw_k_mix_60
.Lw_k_mix_128:
    ldp	x29, x30, [sp], #16
    ret
    .size w_k_mix, . - w_k_mix
