// Primitives with the top of the stack in X20 and the second item at [X19].
// X9 X10 X11 X16 X17 are scratch, as today. Loads and stores are paired only
// where today's primitive pairs them.
//
// PROBE=1 (variant P) adds to each word that needs items and leaves a result a
// load of the cell under the deepest item it needs. See "The empty stack" in
// REPORT.md.

.macro PROBE_AT offset
  .if PROBE
    ldr x9, [x19, #\offset]
  .endif
.endm
.macro SAVE_TOP                 // every push starts with this
    str x20, [x19, #-8]!
.endm

.macro COLON name
    .balign 64
    PADDING
    .type \name, %function
\name:
    stp x29, x30, [sp, #-16]!
.endm
.macro EXIT name
    ldp x29, x30, [sp], #16
    ret
    .size \name, . - \name
.endm
.macro CALL_WORD name
    bl \name
.endm
.macro JUMP to
    b \to
.endm

.macro LIT n                    // ( -- n )
    SAVE_TOP
    mov x20, #\n
.endm
.macro LIT_ADDR a               // ( -- addr )
    SAVE_TOP
    adr x20, \a
.endm
.macro VAR_FETCH a              // variable @  ( -- x )
    SAVE_TOP
    ldr x20, \a
.endm
.macro I                        // ( -- x )
    SAVE_TOP
    ldr x20, [sp]
.endm
.macro DUP                      // ( x -- x x )
    PROBE_AT 0
    SAVE_TOP
.endm
.macro DROP                     // ( x -- )
    ldr x20, [x19], #8
.endm
.macro SWAP                     // ( a b -- b a )
    PROBE_AT 8
    ldr x9, [x19]
    str x20, [x19]
    mov x20, x9
.endm
.macro OVER                     // ( a b -- a b a )
    PROBE_AT 8
    SAVE_TOP
    ldr x20, [x19, #8]
.endm
.macro ROT                      // ( a b c -- b c a )
    PROBE_AT 16
    ldr x9, [x19]
    ldr x10, [x19, #8]
    str x9, [x19, #8]
    str x20, [x19]
    mov x20, x10
.endm
.macro TWO_DUP                  // ( a b -- a b a b )
    PROBE_AT 8
    ldr x9, [x19]
    sub x19, x19, #16
    str x20, [x19, #8]
    str x9, [x19]
.endm
.macro TWO_DROP                 // ( a b -- )
    ldr x20, [x19, #8]
    add x19, x19, #16
.endm
.macro PLUS                     // ( a b -- a+b )
    PROBE_AT 8
    ldr x9, [x19], #8
    add x20, x9, x20
.endm
.macro STAR                     // ( a b -- a*b )
    PROBE_AT 8
    ldr x9, [x19], #8
    mul x20, x9, x20
.endm
.macro ONE_PLUS
    PROBE_AT 0
    add x20, x20, #1
.endm
.macro ONE_MINUS
    PROBE_AT 0
    sub x20, x20, #1
.endm
.macro N_PLUS n                 // n +
    PROBE_AT 0
    add x20, x20, #\n
.endm
.macro N_MINUS n                // n -
    PROBE_AT 0
    sub x20, x20, #\n
.endm
.macro LESS                     // ( a b -- flag )
    PROBE_AT 8
    ldr x9, [x19], #8
    cmp x9, x20
    csetm x20, lt
.endm
.macro C_FETCH                  // ( a -- c )
    PROBE_AT 0
    ldrb w20, [x20]
.endm
.macro C_STORE                  // ( c a -- )
    ldr x9, [x19], #8
    ldr x10, [x19], #8
    strb w9, [x20]
    mov x20, x10
.endm
.macro TWO_FETCH                // ( a -- x1 x2 )  x2 at a, x1 in the next cell
    PROBE_AT 0
    ldp x10, x11, [x20]
    str x11, [x19, #-8]!
    mov x20, x10
.endm
.macro TWO_STORE                // ( x1 x2 a -- )
    ldp x9, x10, [x19]
    ldr x11, [x19, #16]
    stp x9, x10, [x20]
    mov x20, x11
    add x19, x19, #24
.endm
.macro TO_R                     // ( x -- ) ( R: -- x )
    str x20, [sp, #-16]!
    ldr x20, [x19], #8
.endm
.macro R_FROM                   // ( -- x ) ( R: x -- )
    SAVE_TOP
    ldr x20, [sp], #16
.endm

.macro IF skip                  // ( flag -- )
    mov x9, x20
    ldr x20, [x19], #8
    cbz x9, \skip
.endm
.macro IFN_LT n, skip           // n < if  ( x -- )
    cmp x20, #\n
    ldr x20, [x19], #8
    b.ge \skip
.endm
.macro IFN_GT n, skip           // n > if  ( x -- )
    cmp x20, #\n
    ldr x20, [x19], #8
    b.le \skip
.endm
.macro IF_GT skip               // > if  ( a b -- )
    mov x10, x20
    ldp x9, x20, [x19], #16
    cmp x9, x10
    b.le \skip
.endm

.macro QDO skip                 // ( limit start -- ) ( R: -- limit index )
    mov x9, x20
    ldr x10, [x19]
    ldr x20, [x19, #8]
    add x19, x19, #16
    cmp x9, x10
    b.eq \skip
    stp x9, x10, [sp, #-16]!
.endm
.macro LOOP top, out            // no data stack: the same as today
    ldp x9, x10, [sp], #16
    add x9, x9, #1
    cmp x9, x10
    b.eq \out
    stp x9, x10, [sp, #-16]!
    b \top
.endm
.macro PLUS_LOOP top, out       // ( n -- )
    ldp x9, x10, [sp], #16
    mov x11, x20
    ldr x20, [x19], #8
    sub x16, x9, x10
    add x9, x9, x11
    sub x17, x9, x10
    eor x16, x16, x17
    tbnz x16, #63, \out
    stp x9, x10, [sp, #-16]!
    b \top
.endm
