// Standalone driver: PROGRAM KERNEL N REPS
// Runs a kernel REPS times with count N and writes eight 64-bit cells to stdout:
// CPU ns spent in the kernel, depth at the end, the four cells from the top of the
// stack down, a checksum of the memory the kernels write, and 0.
// Assemble with --defsym TOS=0|1 PROBE=0|1 PAD=bytes.

.macro PADDING
    .fill PAD/4, 4, 0xd503201f
.endm

.text
.if TOS
    .include "tos_arm64.inc"
    .include "b_kernels.s"
.else
    .include "a_arm64.s"
.endif

.globl _start
_start:
    ldr x0, [sp, #16]
    bl number
    mov x23, x0                 // X23 = kernel
    ldr x0, [sp, #24]
    bl number
    mov x24, x0                 // X24 = N
    ldr x0, [sp, #32]
    bl number
    mov x25, x0                 // X25 = REPS
    adr x26, out
    adr x0, flags
    add x0, x0, #4095
    add x0, x0, #4095
    adr x1, eflag
    str x0, [x1]
again:
    movz x0, #0x2403            // 74755, the generator bubble.fs uses
    movk x0, #1, lsl #16
    mov x1, #1309
    mov x2, #13849
    adr x3, cells_buf
    mov x4, #1024
1:  madd x0, x0, x1, x2
    and x0, x0, #65535
    str x0, [x3], #8
    subs x4, x4, #1
    b.ne 1b

    adr x19, stack_top          // 222 111 N, the last on top
    mov x0, #222
    mov x1, #111
.if TOS
    mov x2, #-1                 // the empty register goes to the first cell
    str x2, [x19, #-8]!
    str x0, [x19, #-8]!
    str x1, [x19, #-8]!
    mov x20, x24
.else
    str x0, [x19, #-8]!
    str x1, [x19, #-8]!
    str x24, [x19, #-8]!
.endif
    bl now
    ldr x1, [x26]
    sub x1, x1, x0
    str x1, [x26]
    adr x9, kernels
    ldr x9, [x9, x23, lsl #3]
    blr x9
    bl now
    ldr x1, [x26]
    add x1, x1, x0
    str x1, [x26]
    subs x25, x25, #1
    b.ne again

    adr x0, stack_top
.if TOS
    str x20, [x19, #-8]!        // the register to memory, so both look alike
    sub x0, x0, #8
.endif
    sub x0, x0, x19
    asr x0, x0, #3
    str x0, [x26, #8]
    mov x1, #0
    add x3, x26, #16
1:  mov x2, #0
    cmp x1, x0                  // cells past the depth read as 0
    b.ge 2f
    ldr x2, [x19, x1, lsl #3]
2:  str x2, [x3, x1, lsl #3]
    add x1, x1, #1
    cmp x1, #4
    b.ne 1b

    mov x0, #0
    mov x1, #31
    adr x3, cells_buf
    mov x4, #(1024*8+8192)/8
1:  ldr x2, [x3], #8
    madd x0, x0, x1, x2
    subs x4, x4, #1
    b.ne 1b
    str x0, [x26, #48]

    mov x0, #1                  // write(1, out, 64)
    mov x1, x26
    mov x2, #64
    mov x8, #64
    svc #0
    mov x0, #0
    mov x8, #93
    svc #0

now:                            // X0 = CPU time of this process, ns
    sub sp, sp, #16
    mov x0, #2                  // CLOCK_PROCESS_CPUTIME_ID
    mov x1, sp
    mov x8, #113                // clock_gettime
    svc #0
    ldp x0, x1, [sp], #16
    movz x2, #0xCA00            // 1,000,000,000
    movk x2, #0x3B9A, lsl #16
    madd x0, x0, x2, x1
    ret

number:                         // X0 = decimal string -> X0
    mov x1, x0
    mov x0, #0
    mov x3, #10
1:  ldrb w2, [x1], #1
    cbz w2, 2f
    sub w2, w2, #48
    madd x0, x0, x3, x2
    b 1b
2:  ret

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
flags:     .space 8192          // 8190 used
.balign 8
eflag:     .space 8
out:       .space 64
.section .note.GNU-stack,"",%progbits
