	.text
	.balign 64
	.skip 48
	.globl v2_innerproduct
v2_innerproduct:
	sub    $0x8,%r15
	mov    %r14,(%r15)
	mov    $0x0,%r14d
	mov    $0x64,%edx
	mov    $0x0,%eax
	cmp    %rax,%rdx
	je     .Lv2_46ab56
	push   %rbp
	push   %rbx
	mov    %rdx,%rbp
	btc    $0x3f,%rbp
	mov    %rax,%rbx
	sub    %rbp,%rbx
	mov    0x10(%r15),%rax
	mov    (%r15),%rsi
	mov    0x8(%r15),%rdi
.Lv2_46ab20:
	mov    (%rdi),%r8
	mov    (%rsi),%r9
	imul   %r9,%r8
	add    %r8,%r14
	add    $0x8,%rdi
	add    $0x320,%rsi
	add    $0x1,%rbx
	jno    .Lv2_46ab20
	mov    %rdi,0x8(%r15)
	mov    %rsi,(%r15)
	pop    %rbx
	pop    %rbp
.Lv2_46ab56:
	mov    (%r15),%rsi
	mov    0x10(%r15),%rsi
	add    $0x10,%r15
	ret
	.section .note.GNU-stack,"",@progbits
