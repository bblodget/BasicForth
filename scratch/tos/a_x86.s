# Variant A: what BasicForth compiles today. Made by capture.py from `dis`; do not edit.

    .balign 64
    PADDING
    .type w__rot, %function
w__rot:
    mov    (%r15),%rax                          # rot
    mov    0x8(%r15),%rcx
    mov    0x10(%r15),%rdx
    mov    %rcx,0x10(%r15)
    mov    %rax,0x8(%r15)
    mov    %rdx,(%r15)
    mov    (%r15),%rax                          # rot
    mov    0x8(%r15),%rcx
    mov    0x10(%r15),%rdx
    mov    %rcx,0x10(%r15)
    mov    %rax,0x8(%r15)
    mov    %rdx,(%r15)
    ret
    .size w__rot, . - w__rot

    .balign 64
    PADDING
    .type w_fill, %function
w_fill:
    call   w__rot                               # -rot
.Lw_fill_5:
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    cmpq   $0x0,(%r15)
    lea    0x8(%r15),%r15
    {disp32} jle    .Lw_fill_89
    mov    (%r15),%rax                          # >r
    add    $0x8,%r15
    push   %rax
    mov    (%r15),%rax                          # 2dup
    mov    0x8(%r15),%rcx
    sub    $0x10,%r15
    mov    %rax,(%r15)
    mov    %rcx,0x8(%r15)
    mov    (%r15),%rax                          # c!
    mov    0x8(%r15),%rcx
    mov    %cl,(%rax)
    add    $0x10,%r15
    addq   $0x1,(%r15)                          # 1+
    pop    %rax                                 # r>
    sub    $0x8,%r15
    mov    %rax,(%r15)
    subq   $0x1,(%r15)                          # 1-
    {disp32} jmp    .Lw_fill_5
.Lw_fill_89:
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    mov    (%r15),%rax                          # 2drop
    mov    0x8(%r15),%rax
    add    $0x10,%r15
    ret
    .size w_fill, . - w_fill

    .balign 64
    PADDING
    .type w_k_empty, %function
w_k_empty:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_empty_50
    push   %rdx
    push   %rax
.Lw_k_empty_33:
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_empty_50
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_empty_33
.Lw_k_empty_50:
    ret
    .size w_k_empty, . - w_k_empty

    .balign 64
    PADDING
    .type w_k_inc, %function
w_k_inc:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_inc_84
    push   %rdx
    push   %rax
.Lw_k_inc_33:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    addq   $0x1,(%r15)                          # 1+
    addq   $0x1,(%r15)                          # 1+
    addq   $0x1,(%r15)                          # 1+
    addq   $0x1,(%r15)                          # 1+
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_inc_84
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_inc_33
.Lw_k_inc_84:
    ret
    .size w_k_inc, . - w_k_inc

    .balign 64
    PADDING
    .type w_k_incsum, %function
w_k_incsum:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_incsum_112
    push   %rdx
    push   %rax
.Lw_k_incsum_58:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    addq   $0x1,(%r15)                          # 1+
    addq   $0x1,(%r15)                          # 1+
    addq   $0x1,(%r15)                          # 1+
    addq   $0x1,(%r15)                          # 1+
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_incsum_112
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_incsum_58
.Lw_k_incsum_112:
    ret
    .size w_k_incsum, . - w_k_incsum

    .balign 64
    PADDING
    .type w_k_dup, %function
w_k_dup:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_dup_85
    push   %rdx
    push   %rax
.Lw_k_dup_33:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_dup_85
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_dup_33
.Lw_k_dup_85:
    ret
    .size w_k_dup, . - w_k_dup

    .balign 64
    PADDING
    .type w_fib, %function
w_fib:
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    cmpq   $0x2,(%r15)
    lea    0x8(%r15),%r15
    {disp32} jge    .Lw_fib_47
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    sub    $0x8,%r15
    movq   $0x1,(%r15)
    {disp32} jmp    .Lw_fib_99
.Lw_fib_47:
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    subq   $0x1,(%r15)                          # 1-
    call   w_fib                                # fib
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    subq   $0x2,(%r15)
    call   w_fib                                # fib
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
.Lw_fib_99:
    ret
    .size w_fib, . - w_fib

    .balign 64
    PADDING
    .type w_k_fib, %function
w_k_fib:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_fib_98
    push   %rdx
    push   %rax
.Lw_k_fib_58:
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    sub    $0x8,%r15
    movq   $0x14,(%r15)
    call   w_fib                                # fib
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_fib_98
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_fib_58
.Lw_k_fib_98:
    ret
    .size w_k_fib, . - w_k_fib

    .balign 64
    PADDING
    .type w_k_bubble, %function
w_k_bubble:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_bubble_267
    push   %rdx
    push   %rax
.Lw_k_bubble_33:
    sub    $0x8,%r15
    movq   $cells_buf+8184,(%r15)               # cells-buf + 8184
    sub    $0x8,%r15
    movq   $cells_buf,(%r15)                    # cells-buf
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_bubble_250
    push   %rdx
    push   %rax
.Lw_k_bubble_77:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # 2@
    mov    (%rax),%rcx
    mov    0x8(%rax),%rdx
    mov    %rdx,(%r15)
    sub    $0x8,%r15
    mov    %rcx,(%r15)
    mov    (%r15),%rax
    add    $0x10,%r15
    cmp    %rax,-0x8(%r15)
    {disp32} jle    .Lw_k_bubble_203
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # 2@
    mov    (%rax),%rcx
    mov    0x8(%rax),%rdx
    mov    %rdx,(%r15)
    sub    $0x8,%r15
    mov    %rcx,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # 2!
    mov    0x8(%r15),%rcx
    mov    0x10(%r15),%rdx
    mov    %rcx,(%rax)
    mov    %rdx,0x8(%rax)
    add    $0x18,%r15
.Lw_k_bubble_203:
    sub    $0x8,%r15
    movq   $0x8,(%r15)
    pop    %rax
    pop    %rdx
    mov    (%r15),%rcx
    add    $0x8,%r15
    mov    %rax,%rsi
    sub    %rdx,%rsi
    add    %rcx,%rax
    mov    %rax,%rdi
    sub    %rdx,%rdi
    xor    %rdi,%rsi
    js     .Lw_k_bubble_250
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_bubble_77
.Lw_k_bubble_250:
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_bubble_267
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_bubble_33
.Lw_k_bubble_267:
    ret
    .size w_k_bubble, . - w_k_bubble

    .balign 64
    PADDING
    .type w_primes, %function
w_primes:
    sub    $0x8,%r15
    movq   $flags,(%r15)                        # flags
    sub    $0x8,%r15
    movq   $0x1ffe,(%r15)
    sub    $0x8,%r15
    movq   $0x1,(%r15)
    call   w_fill                               # fill
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    sub    $0x8,%r15
    movq   $0x3,(%r15)
    mov    eflag(%rip),%rax                     # eflag
    sub    $0x8,%r15
    mov    %rax,(%r15)
    sub    $0x8,%r15
    movq   $flags,(%r15)                        # flags
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_primes_431
    push   %rdx
    push   %rax
.Lw_primes_107:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # c@
    movzbl (%rax),%eax
    mov    %rax,(%r15)
    mov    (%r15),%rax
    add    $0x8,%r15
    test   %rax,%rax
    {disp32} je     .Lw_primes_410
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    eflag(%rip),%rax                     # eflag
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # <
    add    $0x8,%r15
    xor    %ecx,%ecx
    cmp    %rax,(%r15)
    setl   %cl
    neg    %rcx
    mov    %rcx,(%r15)
    mov    (%r15),%rax
    add    $0x8,%r15
    test   %rax,%rax
    {disp32} je     .Lw_primes_371
    mov    eflag(%rip),%rax                     # eflag
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_primes_366
    push   %rdx
    push   %rax
.Lw_primes_285:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # c!
    mov    0x8(%r15),%rcx
    mov    %cl,(%rax)
    add    $0x10,%r15
    mov    (%r15),%rax                          # dup
    sub    $0x8,%r15
    mov    %rax,(%r15)
    pop    %rax
    pop    %rdx
    mov    (%r15),%rcx
    add    $0x8,%r15
    mov    %rax,%rsi
    sub    %rdx,%rsi
    add    %rcx,%rax
    mov    %rax,%rdi
    sub    %rdx,%rdi
    xor    %rdi,%rsi
    js     .Lw_primes_366
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_primes_285
.Lw_primes_366:
    {disp32} jmp    .Lw_primes_378
.Lw_primes_371:
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
.Lw_primes_378:
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    addq   $0x1,(%r15)                          # 1+
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
.Lw_primes_410:
    addq   $0x2,(%r15)
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_primes_431
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_primes_107
.Lw_primes_431:
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    ret
    .size w_primes, . - w_primes

    .balign 64
    PADDING
    .type w_k_siev, %function
w_k_siev:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_siev_87
    push   %rdx
    push   %rax
.Lw_k_siev_58:
    mov    (%r15),%rax                          # drop
    add    $0x8,%r15
    call   w_primes                             # primes
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_siev_87
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_siev_58
.Lw_k_siev_87:
    ret
    .size w_k_siev, . - w_k_siev

    .balign 64
    PADDING
    .type w_f_juggle, %function
w_f_juggle:
    mov    0x8(%r15),%rax                       # over
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    mov    (%r15),%rax                          # >r
    add    $0x8,%r15
    push   %rax
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    pop    %rax                                 # r>
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # *
    add    $0x8,%r15
    imulq  (%r15)
    mov    %rax,(%r15)
    ret
    .size w_f_juggle, . - w_f_juggle

    .balign 64
    PADDING
    .type w_k_juggle, %function
w_k_juggle:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_juggle_123
    push   %rdx
    push   %rax
.Lw_k_juggle_58:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    sub    $0x8,%r15
    movq   $0x3,(%r15)
    sub    $0x8,%r15
    movq   $0x5,(%r15)
    call   w_f_juggle                           # f-juggle
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_juggle_123
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_juggle_58
.Lw_k_juggle_123:
    ret
    .size w_k_juggle, . - w_k_juggle

    .balign 64
    PADDING
    .type w_f_mix, %function
w_f_mix:
    mov    (%r15),%rax                          # rot
    mov    0x8(%r15),%rcx
    mov    0x10(%r15),%rdx
    mov    %rcx,0x10(%r15)
    mov    %rax,0x8(%r15)
    mov    %rdx,(%r15)
    mov    0x8(%r15),%rax                       # over
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    mov    (%r15),%rax                          # >r
    add    $0x8,%r15
    push   %rax
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    pop    %rax                                 # r>
    sub    $0x8,%r15
    mov    %rax,(%r15)
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    ret
    .size w_f_mix, . - w_f_mix

    .balign 64
    PADDING
    .type w_k_mix, %function
w_k_mix:
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax                          # swap
    mov    0x8(%r15),%rcx
    mov    %rcx,(%r15)
    mov    %rax,0x8(%r15)
    sub    $0x8,%r15
    movq   $0x0,(%r15)
    mov    (%r15),%rax
    mov    0x8(%r15),%rdx
    add    $0x10,%r15
    cmp    %rax,%rdx
    {disp32} je     .Lw_k_mix_123
    push   %rdx
    push   %rax
.Lw_k_mix_58:
    mov    (%rsp),%rax                          # r@ or i
    sub    $0x8,%r15
    mov    %rax,(%r15)
    sub    $0x8,%r15
    movq   $0x3,(%r15)
    sub    $0x8,%r15
    movq   $0x5,(%r15)
    call   w_f_mix                              # f-mix
    mov    (%r15),%rax                          # +
    add    $0x8,%r15
    add    %rax,(%r15)
    pop    %rax
    pop    %rdx
    inc    %rax
    cmp    %rax,%rdx
    je     .Lw_k_mix_123
    push   %rdx
    push   %rax
    {disp32} jmp    .Lw_k_mix_58
.Lw_k_mix_123:
    ret
    .size w_k_mix, . - w_k_mix
