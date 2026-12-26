	.text
	.balign 64
	.skip 0
	.globl v0_bubble
v0_bubble:
	nop
	str	x20, [x19, #-8]!
	mov	x20, #0x1
	str	x20, [x19, #-8]!
	mov	x20, #0x1770
	str	x20, [x19, #-8]!
	mov	x20, #0x1
	mov	x9, x20
	ldp	x10, x20, [x19], #16
	cmp	x9, x10
	b.eq	.Lv0_47efb4
	stp	x27, x28, [sp, #-16]!
	eor	x28, x10, #0x8000000000000000
	sub	x27, x9, x28
.Lv0_47eef8:
	str	x20, [x19, #-8]!
	adrp x20, list_data
	add x20, x20, :lo12:list_data
	str	x20, [x19, #-8]!
	mov	x20, #0x1770
	add	x10, x27, x28
	sub	x20, x20, x10
	lsl	x20, x20, #3
	str	x20, [x19, #-8]!
	ldr	x20, [x19, #8]
	ldr	x9, [x19], #8
	add	x20, x9, x20
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	mov	x9, x20
	ldp	x10, x20, [x19], #16
	cmp	x9, x10
	b.eq	.Lv0_47efa8
	stp	x27, x28, [sp, #-16]!
	eor	x28, x10, #0x8000000000000000
	sub	x27, x9, x28
.Lv0_47ef50:
	str	x20, [x19, #-8]!
	add	x10, x27, x28
	ldp	x20, x9, [x10]
	str	x9, [x19, #-8]!
	mov	x10, x20
	ldp	x9, x20, [x19], #16
	cmp	x9, x10
	b.le	.Lv0_47ef9c
	str	x20, [x19, #-8]!
	add	x10, x27, x28
	ldp	x20, x9, [x10]
	str	x9, [x19, #-8]!
	ldr	x9, [x19]
	str	x20, [x19]
	mov	x20, x9
	add	x10, x27, x28
	mov	x9, x20
	ldp	x11, x20, [x19], #16
	stp	x9, x11, [x10]
.Lv0_47ef9c:
	adds	x27, x27, #0x8
	b.vc	.Lv0_47ef50
	ldp	x27, x28, [sp], #16
.Lv0_47efa8:
	adds	x27, x27, #0x1
	b.vc	.Lv0_47eef8
	ldp	x27, x28, [sp], #16
.Lv0_47efb4:
	nop
	ret
	.section .note.GNU-stack,"",%progbits
