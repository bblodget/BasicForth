# Standalone driver: PROGRAM KERNEL N REPS
# Runs a kernel REPS times with count N and writes eight 64-bit cells to stdout:
# CPU ns spent in the kernel, depth at the end, the four cells from the top of the
# stack down, a checksum of the memory the kernels write, and 0.
# Assemble with --defsym TOS=0|1 PROBE=0|1 PAD=bytes.

.macro PADDING
    .fill PAD, 1, 0x90
.endm

.text
.if TOS
    .include "tos_x86.inc"
    .include "b_kernels.s"
.else
    .include "a_x86.s"
.endif

.globl _start
_start:
    mov 16(%rsp), %rdi
    call number
    mov %rax, %rbx              # RBX = kernel
    mov 24(%rsp), %rdi
    call number
    mov %rax, %r12              # R12 = N
    mov 32(%rsp), %rdi
    call number
    mov %rax, %r13              # R13 = REPS
    lea flags+8190(%rip), %rax
    mov %rax, eflag(%rip)
again:
    mov $74755, %eax            # the generator bubble.fs uses
    lea cells_buf(%rip), %rdi
    mov $1024, %ecx
1:  imul $1309, %rax, %rax
    add $13849, %rax
    and $65535, %eax
    mov %rax, (%rdi)
    add $8, %rdi
    dec %ecx
    jnz 1b

    lea stack_top(%rip), %r15   # 222 111 N, the last on top
.if TOS
    sub $24, %r15               # the empty register goes to the first cell
    movq $-1, 16(%r15)
    movq $222, 8(%r15)
    movq $111, (%r15)
    mov %r12, %r14
.else
    sub $24, %r15
    movq $222, 16(%r15)
    movq $111, 8(%r15)
    mov %r12, (%r15)
.endif
    call now
    sub %rax, out(%rip)
    lea kernels(%rip), %rax
    call *(%rax,%rbx,8)
    call now
    add %rax, out(%rip)
    dec %r13
    jnz again

.if TOS
    sub $8, %r15                # the register to memory, so both look alike
    mov %r14, (%r15)
    lea stack_top-8(%rip), %rax
.else
    lea stack_top(%rip), %rax
.endif
    sub %r15, %rax
    sar $3, %rax
    lea out(%rip), %rsi
    mov %rax, 8(%rsi)
    xor %ecx, %ecx
1:  xor %edx, %edx
    cmp %rax, %rcx              # cells past the depth read as 0
    jge 2f
    mov (%r15,%rcx,8), %rdx
2:  mov %rdx, 16(%rsi,%rcx,8)
    inc %ecx
    cmp $4, %ecx
    jne 1b

    xor %eax, %eax
    lea cells_buf(%rip), %rdi
    mov $(1024*8+8192)/8, %ecx
1:  imul $31, %rax, %rax
    add (%rdi), %rax
    add $8, %rdi
    dec %ecx
    jnz 1b
    mov %rax, 48(%rsi)

    mov $1, %eax                # write(1, out, 64)
    mov $1, %edi
    mov $64, %edx
    syscall
    mov $60, %eax
    xor %edi, %edi
    syscall

now:                            # RAX = CPU time of this process, ns
    sub $24, %rsp
    mov $228, %eax              # clock_gettime
    mov $2, %edi                # CLOCK_PROCESS_CPUTIME_ID
    mov %rsp, %rsi
    syscall
    imul $1000000000, (%rsp), %rax
    add 8(%rsp), %rax
    add $24, %rsp
    ret

number:                         # RDI = decimal string -> RAX
    xor %eax, %eax
1:  movzbl (%rdi), %ecx
    test %ecx, %ecx
    jz 2f
    imul $10, %rax, %rax
    lea -48(%rax,%rcx), %rax
    inc %rdi
    jmp 1b
2:  ret

.section .rodata
.balign 8
kernels:
    .quad w_k_empty, w_k_inc, w_k_incsum, w_k_dup, w_k_fib
    .quad w_k_bubble, w_k_siev, w_k_juggle, w_k_mix

.bss
.balign 4096
    .space 8192
stack_top:
    .space 4096
cells_buf: .space 1024*8
flags:     .space 8192          # 8190 used
eflag:     .space 8
out:       .space 64
.section .note.GNU-stack,"",%progbits
