	.text
	.balign 64
	.skip 48
	.globl v0_fib
v0_fib:
	mov    (%r15),%rax
	sub    $0x8,%r15
	mov    %r14,(%r15)
	cmp    $0x2,%r14
	mov    (%r15),%r14
	lea    0x8(%r15),%r15
	jge    .Lv0_463324
	mov    (%r15),%r14
	add    $0x8,%r15
	sub    $0x8,%r15
	mov    %r14,(%r15)
	mov    $0x1,%r14d
	jmp    .Lv0_463357
.Lv0_463324:
	mov    (%r15),%rax
	sub    $0x8,%r15
	mov    %r14,(%r15)
	sub    $0x1,%r14
	call   v0_fib
	mov    0x8(%r15),%rax
	mov    (%r15),%rax
	mov    %r14,(%r15)
	mov    %rax,%r14
	sub    $0x2,%r14
	call   v0_fib
	add    (%r15),%r14
	add    $0x8,%r15
	mov    (%r15),%rax
.Lv0_463357:
	ret
	.section .note.GNU-stack,"",@progbits
