	.text
	.balign 64
	.skip 32
	.globl v2_innerproduct
v2_innerproduct:
	stp	x29, x30, [sp, #-16]!
	str	x20, [x19, #-8]!
	mov	x20, #0x0
	mov	x11, #0x64
	cmp	xzr, x11
	b.eq	.Lv2_47907c
	stp	x27, x28, [sp, #-16]!
	eor	x28, x11, #0x8000000000000000
	neg	x27, x28
	ldr	xzr, [x19, #16]
	ldr	x1, [x19]
	ldr	x2, [x19, #8]
.Lv2_479044:
	ldr	x3, [x2]
	ldr	x4, [x1]
	mul	x3, x3, x4
	add	x20, x3, x20
	add	x1, x1, #0x320
	add	x2, x2, #0x8
	adds	x27, x27, #0x1
	b.vc	.Lv2_479044
	str	x1, [x19]
	str	x2, [x19, #8]
	ldp	x27, x28, [sp], #16
.Lv2_47907c:
	ldr	x1, [x19]
	ldr	x1, [x19, #16]!
	ldp	x29, x30, [sp], #16
	ret
	.section .note.GNU-stack,"",%progbits
