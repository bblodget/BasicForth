	.text
	.balign 64
	.skip 16
	.globl v0_innerproduct
v0_innerproduct:
	stp	x29, x30, [sp, #-16]!
	str	x20, [x19, #-8]!
	mov	x20, #0x0
	str	x20, [x19, #-8]!
	mov	x20, #0x64
	str	x20, [x19, #-8]!
	mov	x20, #0x0
	mov	x9, x20
	ldp	x10, x20, [x19], #16
	cmp	x9, x10
	b.eq	.Lv0_47ef40
	stp	x27, x28, [sp, #-16]!
	eor	x28, x10, #0x8000000000000000
	sub	x27, x9, x28
.Lv0_47eec8:
	str	x20, [sp, #-16]!
	ldr	x20, [x19], #8
	ldr	xzr, [x19, #8]
	str	x20, [x19, #-8]!
	ldr	x20, [x19, #8]
	ldr	x20, [x20]
	str	x20, [x19, #-8]!
	ldr	x20, [x19, #8]
	ldr	x20, [x20]
	ldr	x9, [x19], #8
	mul	x20, x9, x20
	str	x20, [x19, #-8]!
	ldr	x20, [sp], #16
	ldr	x9, [x19], #8
	add	x20, x9, x20
	str	x20, [sp, #-16]!
	ldr	x20, [x19], #8
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	add	x20, x20, #0x8
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	add	x20, x20, #0x320
	str	x20, [x19, #-8]!
	ldr	x20, [sp], #16
	adds	x27, x27, #0x1
	b.vc	.Lv0_47eec8
	ldp	x27, x28, [sp], #16
.Lv0_47ef40:
	str	x20, [sp, #-16]!
	ldr	x20, [x19], #8
	ldp	xzr, x20, [x19], #16
	str	x20, [x19, #-8]!
	ldr	x20, [sp], #16
	ldp	x29, x30, [sp], #16
	ret
	.section .note.GNU-stack,"",%progbits
