	.text
	.balign 64
	.skip 16
	.globl v0_escaped_
v0_escaped_:
	nop
	ldr	xzr, [x19]
	str	x20, [x19, #-8]!
	ldr	x9, [x19], #8
	mul	x20, x9, x20
	mov	x10, #0x4000000000000
	add	x20, x20, x10
	lsr	x20, x20, #14
	mov	x10, #0x1000000000
	sub	x20, x20, x10
	ldr	xzr, [x19, #8]
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	str	x20, [x19, #-8]!
	ldr	x9, [x19], #8
	mul	x20, x9, x20
	mov	x10, #0x4000000000000
	add	x20, x20, x10
	lsr	x20, x20, #14
	mov	x10, #0x1000000000
	sub	x20, x20, x10
	ldr	x9, [x19], #8
	add	x20, x9, x20
	cmp	x20, #0x10, lsl #12
	csetm	x20, gt
	nop
	ret
	.skip 0
	.globl v0_step
v0_step:
	stp	x29, x30, [sp, #-16]!
	ldr	xzr, [x19, #8]
	ldr	x9, [x19]
	stp	x9, x20, [x19, #-16]!
	ldr	x9, [x19], #8
	mul	x20, x9, x20
	mov	x10, #0x4000000000000
	add	x20, x20, x10
	lsr	x20, x20, #14
	mov	x10, #0x1000000000
	sub	x20, x20, x10
	lsl	x20, x20, #1
	ldr	xzr, [x19, #24]
	str	x20, [x19, #-8]!
	ldr	x20, [x19, #24]
	ldr	x9, [x19], #8
	add	x20, x9, x20
	str	x20, [sp, #-16]!
	ldr	x20, [x19], #8
	str	x20, [x19, #-8]!
	ldr	x9, [x19], #8
	mul	x20, x9, x20
	mov	x10, #0x4000000000000
	add	x20, x20, x10
	lsr	x20, x20, #14
	mov	x10, #0x1000000000
	sub	x20, x20, x10
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	str	x20, [x19, #-8]!
	ldr	x9, [x19], #8
	mul	x20, x9, x20
	mov	x10, #0x4000000000000
	add	x20, x20, x10
	lsr	x20, x20, #14
	mov	x10, #0x1000000000
	sub	x20, x20, x10
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	ldr	x9, [x19], #8
	sub	x20, x9, x20
	ldr	xzr, [x19, #16]
	str	x20, [x19, #-8]!
	ldr	x20, [x19, #16]
	ldr	x9, [x19], #8
	add	x20, x9, x20
	str	x20, [x19, #-8]!
	ldr	x20, [sp], #16
	ldp	x29, x30, [sp], #16
	ret
	.skip 0
	.globl v0_iterations
v0_iterations:
	stp	x29, x30, [sp, #-16]!
	str	x20, [x19, #-8]!
	mov	x20, #0x0
	str	x20, [x19, #-8]!
	mov	x20, #0x0
	str	x20, [x19, #-8]!
	mov	x20, #0x64
	str	x20, [x19, #-8]!
	mov	x20, #0x0
	mov	x9, x20
	ldp	x10, x20, [x19], #16
	cmp	x9, x10
	b.eq	.Lv0_47ef18
	stp	x27, x28, [sp, #-16]!
	eor	x28, x10, #0x8000000000000000
	sub	x27, x9, x28
.Lv0_47eed0:
	ldr	xzr, [x19, #8]
	ldr	x9, [x19]
	stp	x9, x20, [x19, #-16]!
	bl	v0_escaped_
	mov	x9, x20
	ldr	x20, [x19], #8
	cbz	x9, .Lv0_47ef08
	ldp	xzr, x20, [x19], #16
	ldp	xzr, x20, [x19], #16
	str	x20, [x19, #-8]!
	add	x20, x27, x28
	ldp	x27, x28, [sp], #16
	ldp	x29, x30, [sp], #16
	ret
.Lv0_47ef08:
	bl	v0_step
	adds	x27, x27, #0x1
	b.vc	.Lv0_47eed0
	ldp	x27, x28, [sp], #16
.Lv0_47ef18:
	ldp	xzr, x20, [x19], #16
	ldp	xzr, x20, [x19], #16
	str	x20, [x19, #-8]!
	mov	x20, #0x64
	ldp	x29, x30, [sp], #16
	ret
	.section .note.GNU-stack,"",%progbits
