	.text
	.balign 64
	.skip 0
	.globl v0_primes
v0_primes:
	stp	x29, x30, [sp, #-16]!
	mov	x9, #0x1ffe
	str	x9, [x19, #-24]!
	adrp x9, flags_data
	add x9, x9, :lo12:flags_data
	stp	x9, x20, [x19, #8]
	mov	x20, #0x1
	bl k_fill
	adrp x10, eflag_var
	ldr	x1, [x10, :lo12:eflag_var]
	stp	xzr, x20, [x19, #-16]!
	mov	x20, #0x3
	adrp x10, flags_data
	add x10, x10, :lo12:flags_data
	cmp	x10, x1
	b.eq	.Lv0_478f24
	stp	x27, x28, [sp, #-16]!
	eor	x28, x1, #0x8000000000000000
	sub	x27, x10, x28
.Lv0_478e8c:
	ldrb	w1, [x27, x28]
	cbz	x1, .Lv0_478f10
	ldr	xzr, [x19]
	add	x10, x27, x28
	add	x1, x20, x10
	adrp x10, eflag_var
	ldr	x2, [x10, :lo12:eflag_var]
	cmp	x1, x2
	str	x20, [x19, #-8]!
	mov	x20, x1
	b.ge	.Lv0_478efc
	adrp x10, eflag_var
	ldr	x1, [x10, :lo12:eflag_var]
	mov	x2, x20
	ldr	x20, [x19], #8
	cmp	x2, x1
	b.eq	.Lv0_478ef8
	stp	x27, x28, [sp, #-16]!
	eor	x28, x1, #0x8000000000000000
	sub	x27, x2, x28
.Lv0_478edc:
	strb	wzr, [x27, x28]
	ldr	xzr, [x19]
	str	x20, [x19, #-8]!
	adds	x27, x27, x20
	ldr	x20, [x19], #8
	b.vc	.Lv0_478edc
	ldp	x27, x28, [sp], #16
.Lv0_478ef8:
	b	.Lv0_478f00
.Lv0_478efc:
	ldr	x20, [x19], #8
.Lv0_478f00:
	ldr	xzr, [x19, #8]
	ldr	x1, [x19]
	add	x9, x1, #0x1
	str	x9, [x19]
.Lv0_478f10:
	ldr	xzr, [x19]
	add	x20, x20, #0x2
	adds	x27, x27, #0x1
	b.vc	.Lv0_478e8c
	ldp	x27, x28, [sp], #16
.Lv0_478f24:
	ldr	x20, [x19], #8
	ldp	x29, x30, [sp], #16
	ret
	.section .note.GNU-stack,"",%progbits
