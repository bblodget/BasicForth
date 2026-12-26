	.text
	.balign 64
	.skip 48
	.globl v0_primes
v0_primes:
	sub    $0x18,%r15
	mov    %r14,0x10(%r15)
	movq   $flags_data,0x8(%r15)
	movq   $0x1ffe,(%r15)
	mov    $0x1,%r14d
	call k_fill
	mov    eflag_var(%rip),%rsi
	sub    $0x10,%r15
	mov    %r14,0x8(%r15)
	movq   $0x0,(%r15)
	mov    $0x3,%r14d
	mov    $flags_data,%eax
	cmp    %rax,%rsi
	je     .Lv0_46aa37
	push   %rbp
	push   %rbx
	mov    %rsi,%rbp
	btc    $0x3f,%rbp
	mov    %rax,%rbx
	sub    %rbp,%rbx
.Lv0_46a98c:
	movzbl (%rbx,%rbp,1),%esi
	test   %rsi,%rsi
	je     .Lv0_46aa24
	mov    (%r15),%rax
	lea    (%rbx,%rbp,1),%rax
	mov    %r14,%rsi
	add    %rax,%rsi
	mov    eflag_var(%rip),%rdi
	cmp    %rdi,%rsi
	lea    -0x8(%r15),%r15
	mov    %r14,(%r15)
	mov    %rsi,%r14
	jge    .Lv0_46aa0f
	mov    eflag_var(%rip),%rsi
	mov    %r14,%rdi
	mov    (%r15),%r14
	add    $0x8,%r15
	cmp    %rdi,%rsi
	je     .Lv0_46aa0a
	push   %rbp
	push   %rbx
	mov    %rsi,%rbp
	btc    $0x3f,%rbp
	mov    %rdi,%rbx
	sub    %rbp,%rbx
.Lv0_46a9ea:
	movb   $0x0,(%rbx,%rbp,1)
	mov    (%r15),%rax
	sub    $0x8,%r15
	mov    %r14,(%r15)
	add    %r14,%rbx
	mov    (%r15),%r14
	lea    0x8(%r15),%r15
	jno    .Lv0_46a9ea
	pop    %rbx
	pop    %rbp
.Lv0_46aa0a:
	jmp    .Lv0_46aa16
.Lv0_46aa0f:
	mov    (%r15),%r14
	add    $0x8,%r15
.Lv0_46aa16:
	mov    0x8(%r15),%rax
	mov    (%r15),%rsi
	lea    0x1(%rsi),%rax
	mov    %rax,(%r15)
.Lv0_46aa24:
	mov    (%r15),%rax
	add    $0x2,%r14
	add    $0x1,%rbx
	jno    .Lv0_46a98c
	pop    %rbx
	pop    %rbp
.Lv0_46aa37:
	mov    (%r15),%r14
	add    $0x8,%r15
	ret
	.section .note.GNU-stack,"",@progbits
