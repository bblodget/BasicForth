	.text
	.balign 64
	.skip 0
	.globl v0_fib
v0_fib:
	stp	x29, x30, [sp, #-16]!
	ldr	xzr, [x19]
	str	x20, [x19, #-8]!
	cmp	x20, #0x2
	ldr	x20, [x19], #8
	b.ge	.Lv0_47ec68
	ldr	x20, [x19], #8
	str	x20, [x19, #-8]!
	mov	x20, #0x1
	b	.Lv0_47ec9c
.Lv0_47ec68:
	ldr	xzr, [x19]
	str	x20, [x19, #-8]!
	sub	x20, x20, #0x1
	bl	v0_fib
	ldr	xzr, [x19, #8]
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	sub	x20, x20, #0x2
	bl	v0_fib
	ldr	xzr, [x19, #8]
	ldr	x9, [x19], #8
	add	x20, x9, x20
.Lv0_47ec9c:
	ldp	x29, x30, [sp], #16
	ret
	.section .note.GNU-stack,"",%progbits
