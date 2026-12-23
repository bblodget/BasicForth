/* Variant B: the kernels with the top of the stack in a register.
 *
 * One macro per word of the source, in source order, on both architectures;
 * the macros are in tos_x86.inc and tos_arm64.inc. A constant is folded into
 * the next word, and a comparison fused with its branch, exactly where variant A
 * has it: compare each word here with the same one in a_x86.s.
 */

    COLON w__rot
    ROT
    ROT
    EXIT w__rot

    COLON w_fill
    CALL_WORD w__rot
1:  DUP
    IFN_GT 0, 2f                /* 0 > if */
    TO_R
    TWO_DUP
    C_STORE
    ONE_PLUS
    R_FROM
    ONE_MINUS
    JUMP 1b
2:  DROP
    TWO_DROP
    EXIT w_fill

    COLON w_k_empty
    LIT 0
    QDO 9f
1:  LOOP 1b, 9f
9:  EXIT w_k_empty

    COLON w_k_inc
    LIT 0
    QDO 9f
1:  I
    ONE_PLUS
    ONE_PLUS
    ONE_PLUS
    ONE_PLUS
    DROP
    LOOP 1b, 9f
9:  EXIT w_k_inc

    COLON w_k_incsum
    LIT 0
    SWAP
    LIT 0
    QDO 9f
1:  I
    ONE_PLUS
    ONE_PLUS
    ONE_PLUS
    ONE_PLUS
    PLUS
    LOOP 1b, 9f
9:  EXIT w_k_incsum

    COLON w_k_dup
    LIT 0
    QDO 9f
1:  I
    DUP
    DROP
    DROP
    LOOP 1b, 9f
9:  EXIT w_k_dup

    COLON w_fib
    DUP
    IFN_LT 2, 1f                /* 2 < if */
    DROP
    LIT 1
    JUMP 2f                     /* else */
1:  DUP
    ONE_MINUS
    CALL_WORD w_fib
    SWAP
    N_MINUS 2
    CALL_WORD w_fib
    PLUS
2:  EXIT w_fib

    COLON w_k_fib
    LIT 0
    SWAP
    LIT 0
    QDO 9f
1:  DROP
    LIT 20
    CALL_WORD w_fib
    LOOP 1b, 9f
9:  EXIT w_k_fib

    COLON w_k_bubble
    LIT 0
    QDO 9f
1:  LIT_ADDR cells_buf+8184
    LIT_ADDR cells_buf
    QDO 8f
2:  I
    TWO_FETCH
    IF_GT 3f                    /* > if */
    I
    TWO_FETCH
    SWAP
    I
    TWO_STORE
3:  LIT 8
    PLUS_LOOP 2b, 8f
8:  LOOP 1b, 9f
9:  EXIT w_k_bubble

    COLON w_primes
    LIT_ADDR flags
    LIT 8190
    LIT 1
    CALL_WORD w_fill
    LIT 0
    LIT 3
    VAR_FETCH eflag
    LIT_ADDR flags
    QDO 9f
1:  I
    C_FETCH
    IF 6f
    DUP
    I
    PLUS
    DUP
    VAR_FETCH eflag
    LESS                        /* `if` is on the next line, so not fused */
    IF 4f
    VAR_FETCH eflag
    SWAP
    QDO 3f
2:  LIT 0
    I
    C_STORE
    DUP
    PLUS_LOOP 2b, 3f
3:  JUMP 5f                     /* else */
4:  DROP
5:  SWAP
    ONE_PLUS
    SWAP
6:  N_PLUS 2
    LOOP 1b, 9f
9:  DROP
    EXIT w_primes

    COLON w_k_siev
    LIT 0
    SWAP
    LIT 0
    QDO 9f
1:  DROP
    CALL_WORD w_primes
    LOOP 1b, 9f
9:  EXIT w_k_siev

    COLON w_f_juggle
    OVER
    PLUS
    TO_R
    PLUS
    R_FROM
    STAR
    EXIT w_f_juggle

    COLON w_k_juggle
    LIT 0
    SWAP
    LIT 0
    QDO 9f
1:  I
    LIT 3
    LIT 5
    CALL_WORD w_f_juggle
    PLUS
    LOOP 1b, 9f
9:  EXIT w_k_juggle

    COLON w_f_mix
    ROT
    OVER
    PLUS
    TO_R
    SWAP
    R_FROM
    PLUS
    PLUS
    EXIT w_f_mix

    COLON w_k_mix
    LIT 0
    SWAP
    LIT 0
    QDO 9f
1:  I
    LIT 3
    LIT 5
    CALL_WORD w_f_mix
    PLUS
    LOOP 1b, 9f
9:  EXIT w_k_mix
