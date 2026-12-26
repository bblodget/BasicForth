	.text
	.balign 64
	.skip 48
	.globl v0_innerproduct
v0_innerproduct:
	sub    $0x8,%r15
	mov    %r14,(%r15)
	mov    $0x0,%r14d
	mov    $0x64,%edx
	mov    $0x0,%eax
	cmp    %rax,%rdx
	je     .Lv0_46ab56
	push   %rbp
	push   %rbx
	mov    %rdx,%rbp
	btc    $0x3f,%rbp
	mov    %rax,%rbx
	sub    %rbp,%rbx
.Lv0_46ab20:
	mov    (%r15),%rsi
	mov    0x10(%r15),%rax
	mov    0x8(%r15),%rdi
	mov    (%rdi),%r8
	mov    (%rsi),%r9
	imul   %r9,%r8
	add    %r8,%r14
	lea    0x8(%rdi),%rax
	mov    %rax,0x8(%r15)
	lea    0x320(%rsi),%rax
	mov    %rax,(%r15)
	add    $0x1,%rbx
	jno    .Lv0_46ab20
	pop    %rbx
	pop    %rbp
.Lv0_46ab56:
	mov    (%r15),%rsi
	mov    0x10(%r15),%rsi
	add    $0x10,%r15
	ret
	.section .note.GNU-stack,"",@progbits
