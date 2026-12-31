// BasicForth — Core ASM Primitives (ARM64)
// Copyright (C) 2026 Brandon Blodget
// SPDX-License-Identifier: GPL-2.0-only
//
// Platform-independent ARM64 assembly. Requires platform_linux.s (or equivalent).
//
// Register allocation:
//   X19 = Data stack pointer (DSP) — points to the second item on the stack
//         (equals sp0 when the stack is empty)
//   X20 = the top item on the data stack
//   X21 = code pointer (where the next code goes; HERE, for data, is data_here)
//   X22 = LATEST pointer (most recent dictionary entry)
//   SP  = Return stack
//   X27, X28 = the index of the innermost running loop, as a sum (see DO). A
//         routine that borrows one restores it on every way out
//
// The top of the data stack is in X20 and the rest of it is in memory, the
// second item at [X19]. The first push onto an empty stack saves whatever X20
// held in the cell under sp0, which belongs to no item: with a stack of N items,
// N cells are in use, and N-1 of them hold items. So the depth is
// (sp0 - DSP) / CELL. When the stack is empty, X20 means nothing.
//
// The page above sp0 cannot be read, and that is how too few items is noticed.
// Reading [X19, #(N-1)*CELL] faults if there are fewer than N. A word that takes
// N items has to touch that cell, before it changes anything. Most do as they
// drop them. One that leaves as many as it takes has a NEED.
//
// X19-X28 are callee-saved in the AAPCS64 ABI,
// so C functions won't clobber them. X23-X26 are in heavy scratch use here:
// save what you borrow.

// Tunable sizes (CELL, DATA_STACK_SIZE) live in one file
// shared with the x86-64 build, so a size cannot drift between architectures.
.include "../../config.inc"
.include "stack.inc"

// ---------- Dictionary Entry Layout ----------
// [Chain:8] [Link:8] [Flags+Len:1] [Flags2:1] [Name:N] [.balign 8] [CodePtr:8]
// [CodeLen:4] [SrcId:2] [Len:2] [Off:4], and the entry's address is that of Link
//
// The trailing 8-byte source-metadata block records where a word's source came
// from, for SEE — see docs/See_Metadata.md. It sits *after* CodePtr, so FIND and
// xt derivation are unchanged; only the code-start cursor (CodeLen field + 4 + 8)
// moves. Field sizes: SrcId u16 (source-table id), Len u16 (a single
// definition's source span is never near 64 KB), Off u32 (byte offset into the
// source file). SrcId = PRIM_SRCID for assembly primitives, 0 for REPL/no-file
// words, or a source-table id (>=1) for file-loaded words.
//
// Flags byte: bit 7 = IMMEDIATE, bit 6 = HIDDEN, bits 0-5 = name length
.equ F_IMMEDIATE,   0x80
.equ F_HIDDEN,      0x40
.equ F_HIDDEN_BIT,  6
.equ F_IMMEDIATE_BIT, 7
.equ F_COMPILE_ONLY,0x20
.equ F_LENMASK,     0x1F
// Second flags byte (Flags2) at entry+9: low nibble = word-type code, high
// nibble = flags. The code says how a compiled reference to the word may be
// made (compile_word), and what `to`, `is` and `see` may assume.
// Whatever builds a header sets it before clearing HIDDEN; (does>) changes the
// code of the word it patches. 0, plain code, is always a safe answer.
.equ F2_TYPE_MASK,  0x0F
.equ T_DEFER,       1
.equ T_VALUE,       2
.equ T_NONAME,      3
.equ T_CONSTANT,    4
.equ T_CREATE,      5               // create, and all built on it (variable)
.equ T_DOES,        6               // a word whose behavior does> has set
// The flags are for tail calls (compile_return). A header with neither is always
// safe: calls to it stay calls.
.equ F2_CLEAN,      0x10            // a colon word that touches no return address
                                    //   but its own, and calls only such words.
                                    //   `;` sets it
.equ F2_CALLED,     0x20            // a primitive that has to be called: it reads
                                    //   or moves its return address or the stack
                                    //   those are on, or runs an xt that may
// The other two say what may still be waiting when the word is met (wait_push).
.equ F2_PURE,       0x40            // a primitive whose results depend on its
                                    //   inputs alone and which cannot trap: with
                                    //   all of them known, the compiler runs it
.equ F2_WAITS,      0x80            // an immediate word that sees to the waiting
                                    //   items itself
// How a primitive compiles when its operands may still be waiting: the argument of DEFWORD
// behind the flags, and an index into known_table. The numbers are the same on both
// architectures.
.equ K_ADD, 1
.equ K_SUB, 2
.equ K_MUL, 3
.equ K_AND, 4
.equ K_OR, 5
.equ K_XOR, 6
.equ K_LSHIFT, 7
.equ K_RSHIFT, 8
.equ K_EQ, 9
.equ K_NE, 10
.equ K_LT, 11
.equ K_GT, 12
.equ K_LE, 13
.equ K_GE, 14
.equ K_ULT, 15
.equ K_ULE, 16
.equ K_UGE, 17
.equ K_UGT, 18
.equ K_ZEQ, 19                      // the zero tests. K_EQ to here, the
.equ K_ZNE, 20                      //   comparisons, are one range, and these
.equ K_ZLT, 21                      //   the end of it (known_word)
.equ K_ZGT, 22
.equ K_FETCH, 23
.equ K_CFETCH, 24
.equ K_WFETCH, 25
.equ K_LFETCH, 26
.equ K_STORE, 27
.equ K_CSTORE, 28
.equ K_WSTORE, 29
.equ K_LSTORE, 30
.equ K_PLUS_STORE, 31
.equ K_PICK, 32
.equ K_TWO_FETCH, 33
.equ K_TWO_STORE, 34
.equ K_ONE_PLUS, 35
.equ K_ONE_MINUS, 36
.equ K_CELL_PLUS, 37
.equ K_CELLS, 38
.equ K_TWO_STAR, 39
.equ K_NEGATE, 40
.equ K_INVERT, 41
.equ K_ABS, 42
.equ K_MIN, 43
.equ K_MAX, 44
.equ K_TWO_DIV, 45
.equ K_DUP, 46                      // from here on they only move items, and lay down
.equ K_DROP, 47                     //   nothing for that (model_word)
.equ K_SWAP, 48
.equ K_OVER, 49
.equ K_ROT, 50
.equ K_MINUS_ROT, 51
.equ K_NIP, 52
.equ K_TUCK, 53
.equ K_TWO_DUP, 54
.equ K_TWO_DROP, 55
.equ K_TO_R, 56
.equ K_R_FROM, 57
.equ K_R_FETCH, 58
// In no header, and only in wait_compare: ?DUP, and ?DUP 0=, that wait for a branch.
.equ K_QDUP, 64
.equ K_QDUP_ZEQ, 65
// The last argument of DEFWORD: the primitive is straight-line code that means the
// same wherever it sits, so a reference to it can be a copy of it (copy_word). One
// longer than COPY_MAX bytes is called all the same.
.equ COPY, 1
.equ COPY_MAX, 24                   // 6 instructions
// What `;` leaves in the last four bytes of the header of a colon word that is short
// enough to be compiled in place of a call (body_keep): in bits 0-7 how many items it is
// made of, BODY_KEPT, and from bit BODY_NUMBERS on a bit for each item, the first the
// lowest, which is set if it is a number. The items follow the header, a cell each: the
// number, or the header of a word. Without BODY_KEPT the word is always called.
//
// In a word with a does> it can be the code after that which is short. BODY_DOES says so,
// in place of BODY_KEPT, and the items are what that code is made of. Then it is a child
// that is compiled in place, as its address and the items, and the word itself is called.
//
// An item with BODY_ADDRESS added to the header is the address of a child by itself: the
// items of its does> are in the list behind it.
.equ BODY_KEPT, 0x100
.equ BODY_KEPT_BIT, 8
.equ BODY_DOES, 0x200
.equ BODY_DOES_BIT, 9
.equ BODY_ADDRESS, 1                // a header is at a multiple of 8
.equ BODY_ADDRESS_BIT, 0
.equ BODY_NUMBERS, 16
.if INLINE_MAX > 32 - BODY_NUMBERS
.error "INLINE_MAX: there is no room in the header for so many"
.endif
// Where the probe of a primitive that is copied is: its NEED, which a copy leaves
// out where the items are known to be there (depth_step). Without this it has no
// probe: it reads the deepest item it needs.
.equ P_FIRST, 1                     // the first instruction
// THROW code for an interpreter error that has ALREADY been reported by the
// word raising it -- EVALUATE prints "? token", INCLUDED prints "file:line: ?
// token". It joins -1 and -2 in THROW's silent set, or the uncaught handler
// would print "uncaught exception: N" underneath a message the user already
// has. Distinct from -2 rather than reusing it, because a program that catches
// has a fair claim to tell a user's ABORT" from broken text it evaluated.
// Forth 2012 leaves -256..-4095 to the implementation. The magnitude stays
// inside CMN's 12-bit immediate, so the uncaught test needs no scratch load.
.equ THROW_INTERP,  -260
// Ctrl-C: the Forth 2012 code for "user interrupt".
.equ THROW_BREAK,   -28

// Address of a thread-local variable (local-exec model): the thread pointer
// TPIDR_EL0 plus the offset the linker assigns. Replaces the ADR that would
// address a plain global — three instructions instead of one, no lock and no
// lookup. See the TLS block at the end of this file for which vars are
// per-thread and why. Writes only \reg.
.macro TLS_ADDR reg, sym
    MRS \reg, TPIDR_EL0
    ADD \reg, \reg, #:tprel_hi12:\sym, LSL #12
    ADD \reg, \reg, #:tprel_lo12_nc:\sym
.endm

// TAIL_RESET: forget the open definition. `:` and `:noname` start from this,
// `;` and every abort path leave it. DO nesting is in it because UNLOOP is
// counted against it. The first eight cells are tail_end to tail_restores.
// Changes X16 and X17.
.macro TAIL_RESET
    ADR X16, tail_end
    STP XZR, XZR, [X16]
    STP XZR, XZR, [X16, #16]
    STP XZR, XZR, [X16, #32]
    STP XZR, XZR, [X16, #48]
    ADR X16, rs_note                // and rs_lost
    STP XZR, XZR, [X16]
    STR XZR, [X16, #16]             // rs_locals
    ADR X16, do_depth
    STR XZR, [X16]
    ADR X16, leave_count
    STR XZR, [X16]
    ADR X16, wait_count             // and wait_direct, and the eight behind them
    STP XZR, XZR, [X16]
    STP XZR, XZR, [X16, #16]
    STP XZR, XZR, [X16, #32]
    STP XZR, XZR, [X16, #48]
    STP XZR, XZR, [X16, #64]
    ADR X16, wait_held
    STR XZR, [X16]
    ADR X16, depth_at
    STR XZR, [X16]
    ADR X16, lay_local_at           // and carry_on, carry_locals and carry_to
    STP XZR, XZR, [X16]
    STP XZR, XZR, [X16, #16]
    STP XZR, XZR, [X16, #32]        // carry_addrs and carry_addr_mask
    ADR X16, body_kind              // and body_count
    MOV X17, #-1
    STP XZR, X17, [X16]
.endm

// LAY tmpl: compile the instruction at tmpl. LAY2: the two there.  Clobber X9.
.macro LAY tmpl
    LDR W9, \tmpl
    STR W9, [X21], #4
.endm
.macro LAY2 tmpl
    LDR X9, \tmpl
    STR X9, [X21], #8
.endm

// TAIL_FLOW: a branch is compiled here, or lands here. One that starts or ends
// between an UNLOOP and its EXIT leaves the count of unloops unknown on one of
// its paths, so the definition is not clean. Nor is it known how many items are on
// the stack where a branch lands (depth_step).  Changes X16, X17.
.macro TAIL_FLOW
    ADR X16, depth_at
    STR XZR, [X16]
    ADR X16, carry_on
    STR XZR, [X16]
    ADR X16, tail_unloops
    LDR X16, [X16]
    CBZ X16, 771f
    ADR X17, tail_unclean
    MOV X16, #1                     // not the count: 2 has a meaning
    STR X16, [X17]
771:
.endm

// TAIL_BY_HAND: the program is laying down code itself, which nothing here can
// judge.  Changes X16, X17.
.macro TAIL_BY_HAND
    ADR X16, depth_at
    STR XZR, [X16]
    ADR X16, carry_on
    STR XZR, [X16]
    LDRB W16, [X22, #8]
    TST W16, #F_HIDDEN
    B.EQ 772f
    MOV X16, #1
    ADR X17, tail_by_hand
    STR X16, [X17]
    ADR X17, tail_unclean
    STR X16, [X17]
772:
.endm

// DEPTH need, net: what is laid down next needs so many items, and leaves so many
// more (depth_step). Then `B.HS` is taken if they are known to be there.
// DEPTH_MARK: that is laid down, and the count is good from here on.
// They change X16 and X17, and DEPTH_MARK no flag.
.macro DEPTH need, net
    STP X29, X30, [SP, #-16]!
    MOV X16, #\need
    MOV X17, #\net
    BL depth_step
    LDP X29, X30, [SP], #16
.endm
.macro DEPTH_MARK
    ADR X16, depth_at
    STR X21, [X16]
.endm

// Source-metadata: byte count of the trailing (SrcId,Len,Off) block, and the
// SrcId sentinel for assembly primitives.
.equ SRC_META_BYTES, 8
// The most a header takes (build_header has the layout): the fixed part and a name
// of F_LENMASK characters.
.equ HEADER_MAX, CELL + ((10 + F_LENMASK + CELL-1) & ~(CELL-1)) + CELL + 4 + SRC_META_BYTES + 4
.equ PRIM_SRCID,     0xFFFF

// Source table: maps a source-id (>=1) to the absolute path of a file loaded by
// forth_included, so SEE can re-open the file even if the CWD changes later.
// Lives in .bss (out of the dict). id k -> slot k-1. id 0 = REPL/no file.
.equ SRC_TABLE_MAX,  64             // max distinct source files per run
.equ SRC_PATH_MAX,   1024           // max bytes per stored (absolutized) path
.equ REDEF_FILE_MAX, 200            // file-name bytes shown in a "redefined" line
.equ REDEF_SEEN_MAX, 256            // notes remembered, so each prints once (2^n)
.equ ABS_PATH_MAX,   1024           // getcwd + path build buffer size


// CHECK_CODE n, CHECK_DATA n, CHECK_HEADER n: verify that n more bytes fit in the
// region, for code, for data or for headers. None has a guard page.  Clobber X9, X10.
.macro CHECK_CODE n
    ADR X9, code_limit
    LDR X9, [X9]
    ADD X10, X21, #\n
    CMP X10, X9
    B.HI code_full
.endm
.macro CHECK_DATA n
    ADR X9, data_limit
    LDR X9, [X9]
    ADR X10, data_here
    LDR X10, [X10]
    ADD X10, X10, #\n
    CMP X10, X9
    B.HI data_full
.endm
.macro CHECK_HEADER n
    ADR X9, header_limit
    LDR X9, [X9]
    ADR X10, header_here
    LDR X10, [X10]
    ADD X10, X10, #\n
    CMP X10, X9
    B.HI dict_full
.endm

// DEFWORD entry, name, label, link, flags
//   entry: label for this dictionary entry
//   name:  the Forth name string (lowercase)
//   label: the assembly code address
//   link:  label of previous entry (0 for first)
//   flags: optional flags byte (default 0)
//   type:  optional Flags2 byte
//   known: optional K_ code: how it compiles with its operands waiting
//   inputs: with F2_PURE, how many stack items it takes
//   copy:  COPY if a reference to it may be its own instructions and not a call.
//          They end at a label, .L<label>_end, in front of the RET
//   need, net, probe: for one that is copied, how many items there have to be, how
//          many more there are after it, and P_FIRST if it has a probe.
//          tests/check_copied_primitives.py holds them against the code
// A primitive has no source, so these go where a loaded word has its source offset
// and length. What is kept for `copy` is how many bytes to copy; for the last three,
// four bits each: need, net + 8, the bytes of a probe at the start, and 0, where
// x86-64 has the bytes of one at the end.
.macro DEFWORD entry, name, label, link, flags=0, type=0, known=0, inputs=0, copy=0, need=0, net=0, probe=0
.section .data
.balign 8
    .quad 0                         // the chain link (chains_fill)
\entry:
    .quad \link
\entry\()_flags:
    .byte ((\entry\()_name_end - \entry\()_name_start) | \flags)
\entry\()_flags2:
    .byte \type                     // Flags2: word-type code (0 = ordinary)
\entry\()_name_start:
    .ascii "\name"
\entry\()_name_end:
    .balign 8
\entry\()_xt:
    .quad \label
\entry\()_codelen:
    .long 0
\entry\()_srcid:
    .hword PRIM_SRCID               // SrcId:2 — assembly primitive (no captured source)
\entry\()_len:
    .if \copy == 0
    .hword 0                        // Len:2
    .elseif \probe == P_FIRST
    .hword \need | (\net + 8) << 4 | 4 << 8
    .else
    .hword \need | (\net + 8) << 4
    .endif
\entry\()_off:
    .byte \known, \inputs
    .if \copy
    .byte .L\label\()_end - \label, 0
    .else
    .hword 0
    .endif
    .balign 4
.text
.endm

// ---------- Primitives ----------

// DUP ( a -- a a )
.global forth_dup
forth_dup:
    NEED 1
    SAVE_TOP
.Lforth_dup_end:
    RET

// DROP ( a -- )
.global forth_drop
forth_drop:
    DROPN 1
.Lforth_drop_end:
    RET

// SWAP ( a b -- b a )
.global forth_swap
forth_swap:
    NEED 2
    LDR X9, [X19]              // a
    STR X20, [X19]             // second = b
    MOV X20, X9                // top = a
.Lforth_swap_end:
    RET

// OVER ( a b -- a b a )
.global forth_over
forth_over:
    NEED 2
    SAVE_TOP                   // b
    LDR X20, [X19, #CELL]      // a, now the third item
.Lforth_over_end:
    RET

// ROT ( a b c -- b c a )
.global forth_rot
forth_rot:
    NEED 3
    LDP X9, X10, [X19]         // X9 = b, X10 = a
    STP X20, X9, [X19]         // second = c, third = b
    MOV X20, X10               // top = a
.Lforth_rot_end:
    RET

// -ROT ( a b c -- c a b )
.global forth_minus_rot
forth_minus_rot:
    NEED 3
    LDP X9, X10, [X19]         // X9 = b, X10 = a
    STP X10, X20, [X19]        // second = a, third = c
    MOV X20, X9                // top = b
.Lforth_minus_rot_end:
    RET

// NIP ( a b -- b )
.global forth_nip
forth_nip:
    LDR XZR, [X19, #CELL]!     // a comes off, and NEED 2 in the same instruction
.Lforth_nip_end:
    RET

// TUCK ( a b -- b a b )
.global forth_tuck
forth_tuck:
    NEED 2
    LDR X9, [X19]              // a
    STR X9, [X19, #-CELL]!     // second = a
    STR X20, [X19, #CELL]      // third = b
.Lforth_tuck_end:
    RET

// 2DUP ( a b -- a b a b )
.global forth_two_dup
forth_two_dup:
    NEED 2
    LDR X9, [X19]              // a
    STP X9, X20, [X19, #-2*CELL]!  // second = a, third = b, over the first a
.Lforth_two_dup_end:
    RET

// 2DROP ( a b -- )
.global forth_two_drop
forth_two_drop:
    DROPN 2
.Lforth_two_drop_end:
    RET

// DEPTH ( -- n )
.global forth_depth
forth_depth:
    TLS_ADDR X9, sp0
    LDR X9, [X9]
    SUB X9, X9, X19            // X9 = sp0 - DSP (bytes)
    ASR X9, X9, #3             // X9 = count (cells)
    PUSH X9
    RET

// ?DUP ( x -- x x | 0 )
.global forth_question_dup
forth_question_dup:
    NEED 1
    CBZ X20, 1f
    SAVE_TOP
.Lforth_question_dup_end:
1:  RET

// >R ( x -- ) ( R: -- x )
// Move top of data stack to return stack. The return address is in X30 and not in
// the way, so these six do the same when they are copied into a definition.
// ARM64: BL puts return address in X30, not on SP, so we can push directly.
// Uses 16-byte slots to maintain SP alignment. The other half gets a 0: a word that leaves
// an item there, `5 >r ;`, loads its return address from that half, and address 0 faults.
// If a word has taken its own return address, `r> >r`, it is still in that half, and what DO
// saved is in both. What goes back there leaves the half alone: to_r_back (rs_below).
// Marked F_COMPILE_ONLY — outer interpreter rejects in interpret mode.
.global forth_to_r
forth_to_r:
    STP X20, XZR, [SP, #-16]!  // x to the return stack
    DROPN 1
.Lforth_to_r_end:
    RET
to_r_back:                         // the same, for that. As long as the other
    STR X20, [SP, #-16]!
    DROPN 1
    RET

// R> ( -- x ) ( R: x -- )
// Move top of return stack to data stack.
.global forth_r_from
forth_r_from:
    SAVE_TOP
    LDR X20, [SP], #16         // x from the return stack
.Lforth_r_from_end:
    RET

// R@ ( -- x ) ( R: x -- x )
// Copy top of return stack to data stack (non-destructive).
.global forth_r_fetch
forth_r_fetch:
    SAVE_TOP
    LDR X20, [SP]              // x, which stays there
.Lforth_r_fetch_end:
    RET

// 2>R ( x1 x2 -- ) ( R: -- x1 x2 )
// Move the top pair to the return stack in order, x2 on top: SWAP >R >R.
// Two 16-byte slots, one to an item, as two >R make: so R> and R@ work on them.
.global forth_two_to_r
forth_two_to_r:
    LDP X9, X10, [X19], #2*CELL    // X9 = x1, X10 = the new top
    STP X9, XZR, [SP, #-16]!   // x1
    STP X20, XZR, [SP, #-16]!  // x2, on top
    MOV X20, X10
.Lforth_two_to_r_end:
    RET
two_to_r_back:                     // as to_r_back
    LDP X9, X10, [X19], #2*CELL
    STR X9, [SP, #-16]!
    STR X20, [SP, #-16]!
    MOV X20, X10
    RET

// 2R> ( -- x1 x2 ) ( R: x1 x2 -- )
// Move the top pair of the return stack back: R> R> SWAP.
.global forth_two_r_from
forth_two_r_from:
    LDR X9, [SP], #16          // X9 = x2
    LDR X10, [SP], #16         // X10 = x1
    STP X10, X20, [X19, #-2*CELL]!  // x1 on what was the top
    MOV X20, X9                // top = x2
.Lforth_two_r_from_end:
    RET

// 2R@ ( -- x1 x2 ) ( R: x1 x2 -- x1 x2 )
// Copy the top pair of the return stack: R> R> 2DUP >R >R SWAP.
.global forth_two_r_fetch
forth_two_r_fetch:
    LDR X9, [SP]               // X9 = x2
    LDR X10, [SP, #16]         // X10 = x1, one slot down
    STP X10, X20, [X19, #-2*CELL]!  // x1 on what was the top
    MOV X20, X9                // top = x2
.Lforth_two_r_fetch_end:
    RET

// + ( a b -- a+b )
.global forth_add
forth_add:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    ADD X20, X9, X20
.Lforth_add_end:
    RET

// - ( a b -- a-b )
.global forth_sub
forth_sub:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    SUB X20, X9, X20
.Lforth_sub_end:
    RET

// NEGATE ( a -- -a )
.global forth_negate
forth_negate:
    NEED 1
    NEG X20, X20
.Lforth_negate_end:
    RET

// * ( a b -- a*b )
.global forth_mul
forth_mul:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    MUL X20, X9, X20
.Lforth_mul_end:
    RET

// /MOD ( a b -- rem quot )
// Division by zero returns 0 0.
.global forth_divmod
forth_divmod:
    NEED 2
    CBZ X20, .Ldivmod_zero
    LDR X10, [X19]             // dividend a
    SDIV X11, X10, X20         // quotient
    MSUB X12, X11, X20, X10    // remainder = a - quotient * b
    STR X12, [X19]
    MOV X20, X11
    RET
.Ldivmod_zero:
    STR XZR, [X19]
    MOV X20, XZR
    RET

// ---------- Double-Cell Arithmetic ----------

// S>D ( n -- d )  Sign-extend single to double.
// Double-cell: high word on top, low word below.
.global forth_s_to_d
forth_s_to_d:
    NEED 1
    SAVE_TOP                   // the low cell
    ASR X20, X20, #63          // the high cell: the sign, all through
.Lforth_s_to_d_end:
    RET

// UM* ( u1 u2 -- ud )  Unsigned multiply, 128-bit result.
// Double-cell result: high word on top, low word below.
.global forth_um_star
forth_um_star:
    NEED 2
    LDR X9, [X19]
    MUL X10, X9, X20           // low cell
    UMULH X20, X9, X20         // high cell, the top
    STR X10, [X19]
.Lforth_um_star_end:
    RET

// M* ( n1 n2 -- d )  Signed multiply, 128-bit result.
// Double-cell result: high word on top, low word below.
.global forth_m_star
forth_m_star:
    NEED 2
    LDR X9, [X19]
    MUL X10, X9, X20           // low cell
    SMULH X20, X9, X20         // high cell, the top
    STR X10, [X19]
.Lforth_m_star_end:
    RET

// UM/MOD ( ud u1 -- u2 u3 )  Unsigned double / single → remainder quotient.
// u2 = remainder, u3 = quotient.
// Division by zero returns 0 0.
// ARM64 has no 128/64 divide — use software binary long division.
.global forth_um_divmod
forth_um_divmod:
    NEED 3
    MOV X11, X20                // divisor
    CBZ X11, .Lum_divmod_zero
    LDR X10, [X19]              // ud-high (on top after divisor)
    LDR X9, [X19, #CELL]        // ud-low (deepest)
    // Fast path: if high word is 0, use hardware UDIV
    CBNZ X10, .Lum_divmod_full
    UDIV X12, X9, X11           // quotient = low / divisor
    MSUB X13, X12, X11, X9     // remainder = low - quot*divisor
    DROPN 1                     // drop one (3 in, 2 out)
    STR X13, [X19]              // remainder (second)
    MOV X20, X12                // quotient (top)
    RET
.Lum_divmod_full:
    // Full 128/64 binary long division
    // X9 = ud-low, X10 = ud-high, X11 = divisor
    // Algorithm: process 64 bits of ud-low through remainder
    // Start with remainder = ud-high (the partial remainder from high word)
    MOV X13, #0                 // remainder = 0
    MOV X12, #0                 // quotient = 0
    // First process the high word: 64 iterations
    MOV X14, #64                // counter
.Lum_div_hi_loop:
    // Shift remainder left by 1, pull top bit from ud-high
    LSL X13, X13, #1
    TST X10, #(1 << 63)
    B.EQ .Lum_div_hi_nobit
    ORR X13, X13, #1
.Lum_div_hi_nobit:
    LSL X10, X10, #1
    LSL X12, X12, #1
    CMP X13, X11
    B.LO .Lum_div_hi_skip
    SUB X13, X13, X11
    ORR X12, X12, #1
.Lum_div_hi_skip:
    SUBS X14, X14, #1
    B.NE .Lum_div_hi_loop
    // Now process the low word: 64 more iterations
    // X12 has partial quotient from high word (should be 0 if result fits in 64 bits)
    // Reset quotient for low word processing, keeping remainder
    MOV X12, #0
    MOV X14, #64
.Lum_div_lo_loop:
    // The remainder is below the divisor, so with a divisor above 2^63 its top
    // bit can be set, and shifting takes it to 65 bits. The 65th lands in the
    // carry. It means the remainder is past any divisor, so subtract without
    // comparing; the 64-bit subtraction wraps to the right answer. (The loop
    // above cannot get there: its remainder is at most the bits of ud-high
    // taken so far.)
    LSL X12, X12, #1
    ADDS X9, X9, X9             // top bit of ud-low into the carry
    ADCS X13, X13, X13          // shifted in; the bit shifted out is the carry
    B.CS .Lum_div_lo_sub
    CMP X13, X11
    B.LO .Lum_div_lo_skip
.Lum_div_lo_sub:
    SUB X13, X13, X11
    ORR X12, X12, #1
.Lum_div_lo_skip:
    SUBS X14, X14, #1
    B.NE .Lum_div_lo_loop
    // X12 = quotient, X13 = remainder
    DROPN 1
    STR X13, [X19]              // remainder (second)
    MOV X20, X12                // quotient (top)
    RET
.Lum_divmod_zero:
    DROPN 1
    STR XZR, [X19]
    MOV X20, XZR
    RET

// SM/REM ( d n1 -- n2 n3 )  Symmetric (truncating) signed divide.
// Implemented via UM/MOD with sign handling.
.global forth_sm_rem
forth_sm_rem:
    NEED 3
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X23, X20                // divisor (n1)
    CBZ X23, .Lsm_rem_zero
    LDR X24, [X19]              // d-high
    LDR X25, [X19, #CELL]       // d-low
    // Save signs: X26 = sign of dividend (d-high), X23 sign already in X23
    MOV X26, X24                // save d-high for sign
    // Make dividend positive
    TST X24, X24
    B.GE .Lsm_rem_pos_d
    // Negate 128-bit: ~(hi:lo) + 1
    MVN X25, X25
    MVN X24, X24
    ADDS X25, X25, #1
    ADC X24, X24, XZR
.Lsm_rem_pos_d:
    // Make divisor positive
    MOV X9, X23
    CMP X23, #0
    B.GE .Lsm_rem_pos_n
    NEG X9, X23
.Lsm_rem_pos_n:
    // Do unsigned divide: (X25:X24) / X9
    STR X25, [X19, #CELL]       // ud-low
    STR X24, [X19]              // ud-high
    MOV X20, X9                 // divisor (positive)
    BL forth_um_divmod           // ( rem quot )
    MOV X9, X20                 // quotient
    LDR X10, [X19]              // remainder
    // Fix signs: remainder has sign of dividend, quotient negative if signs differ
    // If dividend was negative, negate remainder
    TST X26, X26
    B.GE .Lsm_rem_rem_ok
    NEG X10, X10
.Lsm_rem_rem_ok:
    // If signs of dividend and divisor differ, negate quotient
    EOR X11, X26, X23
    TST X11, X11
    B.GE .Lsm_rem_quot_ok
    NEG X9, X9
.Lsm_rem_quot_ok:
    STR X10, [X19]              // remainder
    MOV X20, X9                 // quotient
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
.Lsm_rem_zero:
    DROPN 1
    STR XZR, [X19]
    MOV X20, XZR
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// FM/MOD ( d n1 -- n2 n3 )  Floored signed divide.
// Like SM/REM but adjusts when remainder and divisor have different signs.
.global forth_fm_mod
forth_fm_mod:
    NEED 3
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X23, X20                // divisor (n1)
    CBZ X23, .Lfm_mod_zero
    LDR X24, [X19]              // d-high
    LDR X25, [X19, #CELL]       // d-low
    MOV X26, X24                // save d-high for sign
    // Make dividend positive
    TST X24, X24
    B.GE .Lfm_pos_d
    MVN X25, X25
    MVN X24, X24
    ADDS X25, X25, #1
    ADC X24, X24, XZR
.Lfm_pos_d:
    // Make divisor positive
    MOV X9, X23
    CMP X23, #0
    B.GE .Lfm_pos_n
    NEG X9, X23
.Lfm_pos_n:
    // Unsigned divide: (X25:X24) / X9
    STR X25, [X19, #CELL]
    STR X24, [X19]
    MOV X20, X9
    BL forth_um_divmod
    MOV X9, X20                 // quotient
    LDR X10, [X19]              // remainder
    // Fix signs (same as SM/REM first)
    TST X26, X26
    B.GE .Lfm_rem_ok
    NEG X10, X10
.Lfm_rem_ok:
    EOR X11, X26, X23
    TST X11, X11
    B.GE .Lfm_quot_ok
    NEG X9, X9
.Lfm_quot_ok:
    // Floor adjustment: if remainder != 0 and signs of remainder and divisor differ
    CBZ X10, .Lfm_done
    EOR X11, X10, X23           // sign bits of remainder vs divisor
    TST X11, X11
    B.GE .Lfm_done              // same sign → no adjustment
    ADD X10, X10, X23           // remainder += divisor
    SUB X9, X9, #1              // quotient -= 1
.Lfm_done:
    STR X10, [X19]
    MOV X20, X9
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
.Lfm_mod_zero:
    DROPN 1
    STR XZR, [X19]
    MOV X20, XZR
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
.global forth_one_plus
forth_one_plus:
    NEED 1
    ADD X20, X20, #1
.Lforth_one_plus_end:
    RET

// 1- ( a -- a-1 )
.global forth_one_minus
forth_one_minus:
    NEED 1
    SUB X20, X20, #1
.Lforth_one_minus_end:
    RET

// CELL+ ( a-addr -- a-addr+8 )
.global forth_cell_plus
forth_cell_plus:
    NEED 1
    ADD X20, X20, #CELL
.Lforth_cell_plus_end:
    RET

// CELLS ( n -- n*8 )
.global forth_cells
forth_cells:
    NEED 1
    LSL X20, X20, #3
.Lforth_cells_end:
    RET

// ABS ( n -- |n| )
.global forth_abs
forth_abs:
    NEED 1
    CMP X20, #0
    CNEG X20, X20, LT
.Lforth_abs_end:
    RET

// MIN ( a b -- min )
.global forth_min
forth_min:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSEL X20, X9, X20, LE
.Lforth_min_end:
    RET

// MAX ( a b -- max )
.global forth_max
forth_max:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSEL X20, X9, X20, GE
.Lforth_max_end:
    RET

// = ( a b -- flag )
.global forth_equal
forth_equal:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, EQ
.Lforth_equal_end:
    RET

// <> ( a b -- flag )
.global forth_not_equal
forth_not_equal:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, NE
.Lforth_not_equal_end:
    RET

// < ( a b -- flag )
.global forth_less
forth_less:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, LT
.Lforth_less_end:
    RET

// > ( a b -- flag )
.global forth_greater
forth_greater:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, GT
.Lforth_greater_end:
    RET

// <= ( a b -- flag )
// Not in Forth 2012 CORE; provided because `> 0=` costs two extra calls to
// recompute a condition the CPU already has in its flags.
.global forth_le
forth_le:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, LE
.Lforth_le_end:
    RET

// >= ( a b -- flag )
.global forth_ge
forth_ge:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, GE
.Lforth_ge_end:
    RET

// 0= ( a -- flag )
.global forth_zero_equal
forth_zero_equal:
    NEED 1
    CMP X20, #0
    CSETM X20, EQ
.Lforth_zero_equal_end:
    RET

// 0<> ( a -- flag )
.global forth_zero_not_equal
forth_zero_not_equal:
    NEED 1
    CMP X20, #0
    CSETM X20, NE
.Lforth_zero_not_equal_end:
    RET

// 0< ( a -- flag )
.global forth_zero_less
forth_zero_less:
    NEED 1
    ASR X20, X20, #63      // all ones or all zeros
.Lforth_zero_less_end:
    RET

// 0> ( a -- flag )
.global forth_zero_greater
forth_zero_greater:
    NEED 1
    CMP X20, #0
    CSETM X20, GT
.Lforth_zero_greater_end:
    RET

// AND ( a b -- a&b )
.global forth_and
forth_and:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    AND X20, X9, X20
.Lforth_and_end:
    RET

// OR ( a b -- a|b )
.global forth_or
forth_or:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    ORR X20, X9, X20
.Lforth_or_end:
    RET

// XOR ( a b -- a^b )
.global forth_xor
forth_xor:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    EOR X20, X9, X20
.Lforth_xor_end:
    RET

// INVERT ( a -- ~a )
.global forth_invert
forth_invert:
    NEED 1
    MVN X20, X20
.Lforth_invert_end:
    RET

// POPCOUNT ( x -- n )
// Count the set bits in x. CNT counts per BYTE, so ADDV sums the eight
// per-byte counts into one. V0 is caller-saved scratch; CNT/ADDV are
// mandatory Advanced SIMD in ARMv8-A.
.global forth_popcount
forth_popcount:
    NEED 1
    FMOV D0, X20
    CNT V0.8B, V0.8B           // bits per byte
    ADDV B0, V0.8B             // sum the eight bytes
    FMOV W20, S0
    RET

// LSHIFT ( x1 u -- x2 )
// Logical left shift
.global forth_lshift
forth_lshift:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    LSL X20, X9, X20
.Lforth_lshift_end:
    RET

// RSHIFT ( x1 u -- x2 )
// Logical right shift
.global forth_rshift
forth_rshift:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    LSR X20, X9, X20
.Lforth_rshift_end:
    RET

// 2/ ( x -- x/2 )
// Arithmetic right shift by 1 (floor of x/2)
.global forth_two_div
forth_two_div:
    NEED 1
    ASR X20, X20, #1
.Lforth_two_div_end:
    RET

// 2* ( x -- x*2 )
.global forth_two_star
forth_two_star:
    NEED 1
    LSL X20, X20, #1
.Lforth_two_star_end:
    RET

// U< ( u1 u2 -- flag )
// Unsigned less-than comparison
.global forth_u_less
forth_u_less:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, LO
.Lforth_u_less_end:
    RET

// U<= ( u1 u2 -- flag )
// Unsigned less-or-equal
.global forth_u_le
forth_u_le:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, LS
.Lforth_u_le_end:
    RET

// U>= ( u1 u2 -- flag )
// Unsigned greater-or-equal
.global forth_u_ge
forth_u_ge:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, HS
.Lforth_u_ge_end:
    RET

// U> ( u1 u2 -- flag )
// Unsigned greater-than
.global forth_u_greater
forth_u_greater:
    NEED 2
    LDR X9, [X19], #CELL       // a, which comes off
    CMP X9, X20
    CSETM X20, HI
.Lforth_u_greater_end:
    RET

// ---------- Memory ----------

// @ (fetch) ( addr -- x )
// Read 8-byte cell from address
.global forth_fetch
forth_fetch:
    NEED 1
    LDR X20, [X20]
.Lforth_fetch_end:
    RET

// ! (store) ( x addr -- )
// Write 8-byte cell to address
.global forth_store
forth_store:
    LDP X9, X10, [X19], #2*CELL    // X9 = x, X10 = the new top
    STR X9, [X20]
    MOV X20, X10
.Lforth_store_end:
    RET

// +! ( n addr -- )
// Add n to the cell at address
.global forth_plus_store
forth_plus_store:
    LDP X9, X10, [X19], #2*CELL    // X9 = n, X10 = the new top
    LDR X11, [X20]
    ADD X11, X11, X9
    STR X11, [X20]
    MOV X20, X10
.Lforth_plus_store_end:
    RET

// 2! ( x1 x2 addr -- )
// Store x2 at address and x1 in the cell after it
// LDP and STP put their FIRST register at the LOWER address.
.global forth_two_store
forth_two_store:
    LDP X9, X10, [X19], #2*CELL    // X9 = x2, X10 = x1
    LDR X11, [X19], #CELL          // the new top
    STP X9, X10, [X20]
    MOV X20, X11
.Lforth_two_store_end:
    RET

// 2@ ( addr -- x1 x2 )
// Fetch x2 from address and x1 from the cell after it
.global forth_two_fetch
forth_two_fetch:
    NEED 1
    LDP X20, X9, [X20]             // x2 is the top, X9 = x1
    STR X9, [X19, #-CELL]!
.Lforth_two_fetch_end:
    RET

// C@ (char fetch) ( addr -- byte )
// Read 1 byte from address, zero-extended
.global forth_cfetch
forth_cfetch:
    NEED 1
    LDRB W20, [X20]
.Lforth_cfetch_end:
    RET

// C! (char store) ( byte addr -- )
// Write 1 byte to address
.global forth_cstore
forth_cstore:
    LDP X9, X10, [X19], #2*CELL    // X9 = x, X10 = the new top
    STRB W9, [X20]
    MOV X20, X10
.Lforth_cstore_end:
    RET

// W@ (16-bit fetch, zero-extended) ( addr -- u )
.global forth_wfetch
forth_wfetch:
    NEED 1
    LDRH W20, [X20]
.Lforth_wfetch_end:
    RET

// W! (16-bit store, low 16 bits) ( x addr -- )
.global forth_wstore
forth_wstore:
    LDP X9, X10, [X19], #2*CELL    // X9 = x, X10 = the new top
    STRH W9, [X20]
    MOV X20, X10
.Lforth_wstore_end:
    RET

// L@ (32-bit fetch, zero-extended) ( addr -- u )
.global forth_lfetch
forth_lfetch:
    NEED 1
    LDR W20, [X20]
.Lforth_lfetch_end:
    RET

// L! (32-bit store, low 32 bits) ( x addr -- )
.global forth_lstore
forth_lstore:
    LDP X9, X10, [X19], #2*CELL    // X9 = x, X10 = the new top
    STR W9, [X20]
    MOV X20, X10
.Lforth_lstore_end:
    RET

// (ioctl) ( fd request argp -- ret )
// Generic ioctl from Forth. ret = kernel result (negative errno on failure).
.global forth_ioctl
forth_ioctl:
    NEED 3
    MOV X2, X20                    // argp (top)
    LDP X1, X0, [X19], #2*CELL     // request, fd
    STP X29, X30, [SP, #-16]!
    BL platform_ioctl
    LDP X29, X30, [SP], #16
    MOV X20, X0
    RET

// (mmap-dev) ( fd offset size -- addr )
// Shared read/write mmap of a device fd at a byte offset (a device buffer).
.global forth_mmap_dev
forth_mmap_dev:
    NEED 3
    MOV X1, X20                    // size (top)
    LDP X2, X0, [X19], #2*CELL     // offset, fd
    STP X29, X30, [SP, #-16]!
    BL platform_mmap_dev
    LDP X29, X30, [SP], #16
    MOV X20, X0
    RET

// FILL32 ( value addr count -- )
// Store COUNT copies of the 32-bit VALUE starting at ADDR (4 bytes each).
// Fast block fill for 32bpp pixel buffers (clear, fill-rect rows).
.global forth_fill32
forth_fill32:
    MOV X2, X20              // count (top)
    LDR X1, [X19]            // addr
    LDR X0, [X19, #CELL]     // value (low 32 bits used)
    DROPN 3                  // pop all three
.Lfill32_loop:
    CBZ X2, .Lfill32_done
    STR W0, [X1], #4         // store value, post-increment addr by 4
    SUB X2, X2, #1
    B .Lfill32_loop
.Lfill32_done:
    RET

// ---------- FFI ----------
// (dlopen) ( zaddr -- handle )
// Load a shared library by NUL-terminated name/path. 0 on failure.
.global forth_dlopen
forth_dlopen:
    STP X29, X30, [SP, #-16]!
    BL platform_flush
    NEED 1
    MOV X0, X20
    BL platform_dlopen
    LDP X29, X30, [SP], #16
    MOV X20, X0
    B break_check

// (dlsym) ( handle zaddr -- fnptr )
// Resolve a symbol in an open library. 0 on failure.
.global forth_dlsym
forth_dlsym:
    NEED 2
    MOV X1, X20                    // zaddr (top)
    LDR X0, [X19], #CELL           // handle
    STP X29, X30, [SP, #-16]!
    BL platform_dlsym
    LDP X29, X30, [SP], #16
    MOV X20, X0
    B break_check

// (ccall) ( arg1 .. argN nargs fnptr -- ret )
// Call a C function through the AAPCS64 ABI with up to 6 integer/pointer args.
// arg1 (pushed first, deepest on the stack) becomes the first C parameter,
// so a call reads left-to-right like C: `ren fmt acc w h 5 fn (ccall)`.
// The C ABI preserves X19-X22 (DSP, top item, code pointer, LATEST) — callee-saved — and SP
// is always 16-byte aligned on ARM64.
.global forth_ccall
forth_ccall:
    STP X29, X30, [SP, #-16]!
    MOV X29, SP
    BL platform_flush        // the C function may print for itself, or wait
    POP X9                   // fnptr
    POP X10                  // nargs; the args remain
    SAVE_TOP                 // the last of them to memory, with the others
    LDR XZR, [X19, X10, LSL #3]     // are there that many?
    // arg K sits at [DSP + (nargs-K)*8]; load registers in C-parameter order
    CBZ X10, .Lccall_go
    SUB X11, X10, #1
    LDR X0, [X19, X11, LSL #3]  // arg1
    CMP X10, #2
    B.LO .Lccall_go
    SUB X11, X10, #2
    LDR X1, [X19, X11, LSL #3]  // arg2
    CMP X10, #3
    B.LO .Lccall_go
    SUB X11, X10, #3
    LDR X2, [X19, X11, LSL #3]  // arg3
    CMP X10, #4
    B.LO .Lccall_go
    SUB X11, X10, #4
    LDR X3, [X19, X11, LSL #3]  // arg4
    CMP X10, #5
    B.LO .Lccall_go
    SUB X11, X10, #5
    LDR X4, [X19, X11, LSL #3]  // arg5
    CMP X10, #6
    B.LO .Lccall_go
    SUB X11, X10, #6
    LDR X5, [X19, X11, LSL #3]  // arg6
.Lccall_go:
    ADD X19, X19, X10, LSL #3   // drop the args: [X19] is what was under them
    BLR X9
    MOV X20, X0                 // the C return value is the top
    LDP X29, X30, [SP], #16
    // falls through: a Ctrl-C that landed inside the C function is due now

// ---------- break_check ----------
// Ctrl-C cannot stop C code part way through: the library may hold a lock or
// be halfway through an update. The handler records it instead, and every path
// back from C ends here. Only the REPL thread answers; a worker's C call must
// not take a break meant for the program at the prompt.
.global break_check
break_check:
    ADR X9, break_pending
    LDR X9, [X9]
    CBNZ X9, .Lbc_pending
    RET
.Lbc_pending:
    TLS_ADDR X9, is_repl
    LDR X9, [X9]
    CBNZ X9, break_entry
    RET

// BUFFERED ( -- )   UNBUFFERED ( -- )   FLUSH ( -- )
// Whether output to stdout is saved up, and when it goes. See "Buffered output"
// in platform_linux.s.
.global forth_buffered
forth_buffered:
    B platform_buffered
.global forth_unbuffered
forth_unbuffered:
    B platform_unbuffered
.global forth_flush
forth_flush:
    B platform_flush

// (ccallf) ( iarg1..iargN farg1..fargM nint nfloat fnptr -- ret )
// Like (ccall), but some parameters are 32-bit floats. AAPCS64 fills separate
// register files -- integers in X0-X7, floats in V0-V7 -- and assigns each in
// its own order regardless of how they interleave in the C prototype, so
// grouping the floats after the integers on the Forth stack loses nothing.
//
// A float argument is its IEEE-754 single-precision BIT PATTERN in the low 32
// bits of a cell; >f32 builds one. Forth never holds a float, only its bits.
//
// Limits: 8 integer args, 8 float args, integer return only (a float return
// comes back in V0, which this does not read).
//
// The addresses are computed with ADD before each load: the register-offset
// form of a 32-bit LDR only accepts a shift of 0 or 2, not the LSL #3 that
// stepping over 64-bit cells needs.
// (ccallf>f) is the same call with the result taken from V0 as f32 bits,
// which is what makes the multi-float register path testable against libm.
.global forth_ccallf
forth_ccallf:
    STP X29, X30, [SP, #-16]!
    MOV X29, SP
    BL platform_flush
    STR X23, [SP, #-16]!
    MOV X23, #0                 // integer return
    B .Lccallf_common
.global forth_ccallf_f
forth_ccallf_f:
    STP X29, X30, [SP, #-16]!
    MOV X29, SP
    BL platform_flush
    STR X23, [SP, #-16]!
    MOV X23, #1                 // float return
.Lccallf_common:
    POP X9                      // fnptr
    POP X10                     // nfloat
    POP X11                     // nint; the args remain
    SAVE_TOP                    // the last of them to memory, with the others
    ADD X12, X10, X11
    LDR XZR, [X19, X12, LSL #3] // are there that many?
    // Floats sit on top: fargJ at [DSP + (nfloat-J)*8].
    CBZ X10, .Lccallf_ints
    SUB X12, X10, #1
    ADD X12, X19, X12, LSL #3
    LDR S0, [X12]
    CMP X10, #2
    B.LO .Lccallf_ints
    SUB X12, X10, #2
    ADD X12, X19, X12, LSL #3
    LDR S1, [X12]
    CMP X10, #3
    B.LO .Lccallf_ints
    SUB X12, X10, #3
    ADD X12, X19, X12, LSL #3
    LDR S2, [X12]
    CMP X10, #4
    B.LO .Lccallf_ints
    SUB X12, X10, #4
    ADD X12, X19, X12, LSL #3
    LDR S3, [X12]
    CMP X10, #5
    B.LO .Lccallf_ints
    SUB X12, X10, #5
    ADD X12, X19, X12, LSL #3
    LDR S4, [X12]
    CMP X10, #6
    B.LO .Lccallf_ints
    SUB X12, X10, #6
    ADD X12, X19, X12, LSL #3
    LDR S5, [X12]
    CMP X10, #7
    B.LO .Lccallf_ints
    SUB X12, X10, #7
    ADD X12, X19, X12, LSL #3
    LDR S6, [X12]
    CMP X10, #8
    B.LO .Lccallf_ints
    SUB X12, X10, #8
    ADD X12, X19, X12, LSL #3
    LDR S7, [X12]
.Lccallf_ints:
    // Integers sit under them: base = DSP + nfloat*8, iargK at base+(nint-K)*8.
    ADD X13, X19, X10, LSL #3
    CBZ X11, .Lccallf_go
    SUB X12, X11, #1
    LDR X0, [X13, X12, LSL #3]
    CMP X11, #2
    B.LO .Lccallf_go
    SUB X12, X11, #2
    LDR X1, [X13, X12, LSL #3]
    CMP X11, #3
    B.LO .Lccallf_go
    SUB X12, X11, #3
    LDR X2, [X13, X12, LSL #3]
    CMP X11, #4
    B.LO .Lccallf_go
    SUB X12, X11, #4
    LDR X3, [X13, X12, LSL #3]
    CMP X11, #5
    B.LO .Lccallf_go
    SUB X12, X11, #5
    LDR X4, [X13, X12, LSL #3]
    CMP X11, #6
    B.LO .Lccallf_go
    SUB X12, X11, #6
    LDR X5, [X13, X12, LSL #3]
    CMP X11, #7
    B.LO .Lccallf_go
    SUB X12, X11, #7
    LDR X6, [X13, X12, LSL #3]
    CMP X11, #8
    B.LO .Lccallf_go
    SUB X12, X11, #8
    LDR X7, [X13, X12, LSL #3]
.Lccallf_go:
    ADD X19, X19, X11, LSL #3  // pop the integer args
    ADD X19, X19, X10, LSL #3  // pop the float args
    BLR X9
    CBZ X23, 1f
    FMOV W0, S0                 // float return: hand back the f32 bit pattern
1:  MOV X20, X0                 // the C return value is the top
    LDR X23, [SP], #16
    LDP X29, X30, [SP], #16
    B break_check

// >f32 ( n d -- bits )
// The IEEE-754 single-precision bit pattern of n/d, as an integer. This is the
// only place the engine touches floating point, and the result is a bit
// pattern -- the Forth stack still never holds a float. d = 0 gives 0 rather
// than an infinity, so a bad ratio is silence and not a wild value.
.global forth_to_f32
forth_to_f32:
    NEED 2
    LDR X10, [X19], #CELL      // the number
    CBZ X20, 1f                // a scale of 0: the answer is 0.0
    SCVTF S0, X10
    SCVTF S1, X20
    FDIV S0, S0, S1
    FMOV W20, S0
    RET
1:  MOV X20, XZR
    RET

// ---------- EMIT (Forth-level) ----------
// ( char -- )
.global forth_emit
forth_emit:

    POP X0                    // pop char
    B platform_emit            // tail call

// ---------- KEY (Forth-level) ----------
// ( -- char )
.global forth_key
forth_key:

    STP X29, X30, [SP, #-16]!
    BL platform_raw_mode       // lazily enter raw mode on first interactive input
    BL platform_key            // X0 = character
    PUSH X0                   // push char
    LDP X29, X30, [SP], #16
    RET

// ---------- ACCEPT (Forth-level) ----------
// ( c-addr +n1 -- +n2 )
// Read a line from stdin into buffer at c-addr, max n1 chars.
// Handles backspace editing and echo. Returns actual count.
// At the end of the input it exits, as KEY does.
.global forth_accept
forth_accept:

    STP X29, X30, [SP, #-16]!
    BL accept_line              // X0 = count, X1 = the input ended
    LDP X29, X30, [SP], #16
    CBNZ X1, .Laccept_bye

    // Do NOT echo the newline — record that one is owed, so the next thing
    // written pays it. A line that prints nothing then keeps its ` ok` on the
    // command line. (platform_linux.s has the full rule.)
    ADR X9, pending_nl
    MOV X10, #1
    STR X10, [X9]

    // Push result: count
    PUSH X0
    RET
.Laccept_bye:
    B platform_bye

// accept_line: ACCEPT's work, for a caller that wants to know about the end of
// the input. Takes ( c-addr +n1 -- ) from the data stack; returns X0 = count
// and X1 = 1 if the input ended before a newline, else 0.
// Calls platform_key_or_eof and platform_emit directly (register level).
.global accept_line
accept_line:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!

    BL platform_raw_mode        // lazily enter raw mode on first interactive input

    // Pop args from data stack: top = max_len, second = buf_addr
    POP X24                    // X24 = max_len (top)
    POP X23                    // X23 = buf_addr (second)
    MOV X25, #0                 // X25 = count

.Laccept_loop:
    BL platform_key_or_eof      // X0 = char
    CMN X0, #1
    B.EQ .Laccept_eof

    // Check for LF (Enter)
    CMP X0, #10
    B.EQ .Laccept_done

    // Ctrl-C at the prompt (see platform_key): give up the line
    CMP X0, #3
    B.EQ .Laccept_break

    // Check for BS (8) or DEL (127)
    CMP X0, #8
    B.EQ .Laccept_bs
    CMP X0, #127
    B.EQ .Laccept_bs

    // Ignore non-printable (< 32 or > 126)
    CMP X0, #32
    B.LO .Laccept_loop
    CMP X0, #126
    B.HI .Laccept_loop

    // Buffer full?
    CMP X25, X24
    B.GE .Laccept_loop

    // Store char and echo
    STRB W0, [X23, X25]        // buf[count] = char
    ADD X25, X25, #1            // count++
    BL platform_emit            // echo (X0 still has char)
    B .Laccept_loop

.Laccept_bs:
    // Ignore backspace if buffer empty
    CBZ X25, .Laccept_loop
    SUB X25, X25, #1            // count--
    // Erase on screen: \b space \b
    MOV X0, #8
    BL platform_emit
    MOV X0, #32
    BL platform_emit
    MOV X0, #8
    BL platform_emit
    B .Laccept_loop

.Laccept_break:
    ADR X9, prompt_broken           // a plain 3 from a pipe is only a control
    LDR X9, [X9]                    //   character, ignored like the others
    CBZ X9, .Laccept_loop
    MOV X25, #0

.Laccept_done:
    MOV X1, #0
    B .Laccept_ret
.Laccept_eof:
    MOV X1, #1
.Laccept_ret:
    MOV X0, X25
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- NUMBER (Forth-level) ----------
// ( c-addr u -- n true | c-addr u false )
// Try to parse string as a number. Supports:
//   - Decimal (default, or # prefix)
//   - Hex ($ prefix)
//   - Binary (% prefix)
//   - Negative sign before or after prefix (-$FF or $-FF)
//   - Case-insensitive hex digits (a-f, A-F)
// Uses BASE variable for default base.
.global forth_number
forth_number:


    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    STP X27, X28, [SP, #-16]!

    // Pop args: top = len, second = addr
    POP X24                    // X24 = len (top)
    POP X23                    // X23 = addr (second)
    // Save original addr/len for failure case
    MOV X27, X23                // X27 = orig addr
    MOV X28, X24                // X28 = orig len

    // Empty string is not a number
    CBZ X24, .Lnum_fail

    MOV X25, #0                 // X25 = result
    MOV X26, #0                 // X26 = negate flag
    TLS_ADDR X9, base
    LDR X10, [X9]               // X10 = base

    // Check for leading '-'
    LDRB W9, [X23]
    CMP W9, #'-'
    B.NE .Lnum_check_prefix
    ADD X23, X23, #1
    SUB X24, X24, #1
    MOV X26, #1                 // set negate flag
    CBZ X24, .Lnum_fail

.Lnum_check_prefix:
    LDRB W9, [X23]
    CMP W9, #'$'
    B.EQ .Lnum_hex
    CMP W9, #'#'
    B.EQ .Lnum_decimal
    CMP W9, #'%'
    B.EQ .Lnum_binary
    B .Lnum_check_sign_after

.Lnum_hex:
    MOV X10, #16
    B .Lnum_consume_prefix
.Lnum_decimal:
    MOV X10, #10
    B .Lnum_consume_prefix
.Lnum_binary:
    MOV X10, #2
.Lnum_consume_prefix:
    ADD X23, X23, #1
    SUB X24, X24, #1
    CBZ X24, .Lnum_fail

.Lnum_check_sign_after:
    // Check for '-' after prefix (e.g., $-FF)
    CBNZ X26, .Lnum_parse       // already have sign
    LDRB W9, [X23]
    CMP W9, #'-'
    B.NE .Lnum_parse
    ADD X23, X23, #1
    SUB X24, X24, #1
    MOV X26, #1
    CBZ X24, .Lnum_fail

.Lnum_parse:
    // X23 = current char ptr, X24 = remaining len
    // X25 = result, X10 = base, X26 = negate flag
.Lnum_loop:
    CBZ X24, .Lnum_done
    LDRB W9, [X23]

    // Convert char to digit value
    CMP W9, #'0'
    B.LO .Lnum_fail
    CMP W9, #'9'
    B.LS .Lnum_digit_09

    CMP W9, #'A'
    B.LO .Lnum_fail
    CMP W9, #'Z'
    B.LS .Lnum_letter_upper

    CMP W9, #'a'
    B.LO .Lnum_fail
    CMP W9, #'z'
    B.HI .Lnum_fail

    // Lowercase letter
    SUB W9, W9, #('a' - 10)
    B .Lnum_check_digit

.Lnum_letter_upper:
    SUB W9, W9, #('A' - 10)
    B .Lnum_check_digit

.Lnum_digit_09:
    SUB W9, W9, #'0'

.Lnum_check_digit:
    // Check digit < base
    CMP X9, X10
    B.GE .Lnum_fail

    // result = result * base + digit
    MUL X25, X25, X10
    ADD X25, X25, X9

    ADD X23, X23, #1
    SUB X24, X24, #1
    B .Lnum_loop

.Lnum_done:
    // Apply negate
    CBZ X26, .Lnum_success
    NEG X25, X25

.Lnum_success:
    // Push n and true: ( -- n true )
    PUSH X25                   // push n
    MOV X9, #-1
    PUSH X9                    // push true (-1)
    B .Lnum_exit

.Lnum_fail:
    // Push c-addr, u, and false: ( -- c-addr u false )
    PUSH X27                   // push c-addr
    PUSH X28                   // push u
    PUSH XZR                   // push false (0)

.Lnum_exit:
    LDP X27, X28, [SP], #16
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- FIND (Forth-level) ----------
// ( c-addr u -- xt 1 | xt -1 | c-addr u 0 )
// Search dictionary for word by name. Case-insensitive.
// Returns: xt and 1 (immediate), xt and -1 (normal), or
//          original c-addr u and 0 (not found).
// An empty name is never found, though :NONAME leaves headers with one.
// An assembly caller also gets the header it matched in X1, 0 on a miss.
.global forth_find
forth_find:
    STP X29, X30, [SP, #-16]!

    // Pop args: top = u (length), second = c-addr
    POP X13                    // X13 = search length (top)
    POP X12                    // X12 = search c-addr (second)

    CBZ X13, .Lfind_not_found
    BL name_lookup             // X1 = the entry
    CBZ X1, .Lfind_not_found

    ADR X10, found_entry          // record the entry for TO/IS's type check
    STR X1, [X10]
    // CodePtr is at offset align8(10 + name_len) from entry start
    ADD X9, X13, #(10 + 7)      // 10 + len + 7
    AND X9, X9, #~7             // round down to 8-byte boundary
    // Push xt and flag
    LDR X9, [X1, X9]            // X9 = xt
    PUSH X9                     // push xt
    // Check flags: IMMEDIATE, COMPILE_ONLY, or normal
    // Flag encoding:  1 = IMMEDIATE
    //                -1 = normal
    //                -2 = COMPILE_ONLY (non-immediate)
    //                 2 = IMMEDIATE + COMPILE_ONLY
    LDRB W10, [X1, #8]
    MOV W11, #(F_IMMEDIATE | F_COMPILE_ONLY)
    AND W12, W10, W11
    CMP W12, W11
    MOV X9, #2                  // immediate + compile-only
    B.EQ .Lfind_flag
    MOV X9, #1                  // immediate
    TBNZ W10, #F_IMMEDIATE_BIT, .Lfind_flag
    MOV X9, #-2                 // compile-only
    TST W10, #F_COMPILE_ONLY
    B.NE .Lfind_flag
    MOV X9, #-1                 // normal
.Lfind_flag:
    PUSH X9
    LDP X29, X30, [SP], #16
    RET

.Lfind_not_found:
    // Return original c-addr u 0
    PUSH X12                    // push c-addr
    PUSH X13                    // push u
    PUSH XZR                    // push 0
    MOV X1, #0                  // no header
    LDP X29, X30, [SP], #16
    RET

// (find-nt) ( c-addr u -- nt | 0 )  The header FIND goes by, for tools. An empty
// name finds the newest :NONAME, as it does for (find-meta).
.global forth_find_nt
forth_find_nt:
    NEED 2
    STP X29, X30, [SP, #-16]!
    MOV X13, X20
    LDR X12, [X19], #CELL
    BL name_lookup
    MOV X20, X1
    LDP X29, X30, [SP], #16
    RET

// ---------- The chains ----------
// FIND does not walk the list that starts at LATEST. Each header is in one of
// CHAINS chains as well, which one by its name, and a chain has its newest header
// first, as the list has. The link of a header in its chain is the cell in front of it;
// the first cell of the header stays the link of the list. A header is
// in its chain from build_header on, hidden or not, and dict_restore takes
// out what it takes off the list. So the two always hold the same headers.
//
// dict_chains points to the first cells of the chains, and everything gets at them
// through it: another set of chains is another block of CHAINS cells.

// name_chain: X12 = a name, X13 = its length -> X9 = the cell that starts its chain.
// The hash starts as the length, and for each character it is 33 times what it was, plus
// the character with bit 5 set. That bit is what folds the case of a letter; that it
// makes [ and { one character too does no harm, since name_lookup compares.
// Clobbers X10, X11.
name_chain:
    MOV W9, W13
    MOV X10, #0
1:  CMP X10, X13
    B.HS 2f
    LDRB W11, [X12, X10]
    ORR W11, W11, #0x20
    ADD W9, W9, W9, LSL #5
    ADD W9, W9, W11
    ADD X10, X10, #1
    B 1b
2:  AND W9, W9, #CHAINS-1
    ADR X10, dict_chains
    LDR X10, [X10]
    ADD X9, X10, X9, LSL #3
    RET

// name_lookup: X12 = a name, X13 = its length -> X1 = the newest header with
// that name that is not hidden, or 0. The case of A to Z does not matter.
// Keeps X12 and X13.  Clobbers X9-X11, X14, X15. It has no frame: forth_find says why.
name_lookup:
    MOV X15, X30
    MOV X1, #0
    CMP X13, #F_LENMASK             // no header has a longer one
    B.HI .Lnl_done
    BL name_chain
    LDR X1, [X9]
.Lnl_entry:
    CBZ X1, .Lnl_done
    LDRB W9, [X1, #8]
    TBNZ W9, #F_HIDDEN_BIT, .Lnl_next
    AND W9, W9, #F_LENMASK
    CMP W9, W13
    B.NE .Lnl_next
    ADD X10, X1, #10                // its name, which is in lower case
    MOV X11, X13
.Lnl_char:                          // from the last character to the first
    CBZ X11, .Lnl_done              // all the same
    SUB X11, X11, #1
    LDRB W14, [X12, X11]
    SUB W9, W14, #'A'
    CMP W9, #'Z'-'A'
    B.HI 1f
    ADD W14, W14, #0x20
1:  LDRB W9, [X10, X11]
    CMP W14, W9
    B.EQ .Lnl_char
.Lnl_next:
    LDUR X1, [X1, #-CELL]
    B .Lnl_entry
.Lnl_done:
    RET X15

// chains_init: the first set of chains, filled from the list at LATEST. Called once,
// when LATEST has been set to the last of the built-in words.
// chains_fill: the chains hold what the list at LATEST has, and nothing else. The list
// is walked from its newest header, so each goes at the end of its chain.
// Both clobber X9-X14.
.global chains_init
chains_init:
    ADRP X9, chain_heads
    ADD X9, X9, :lo12:chain_heads
    ADR X10, dict_chains
    STR X9, [X10]
chains_fill:
    STP X29, X30, [SP, #-16]!
    ADR X9, dict_chains
    LDR X9, [X9]
    ADD X10, X9, #CHAINS*CELL
1:  STP XZR, XZR, [X9], #16
    CMP X9, X10
    B.NE 1b
    MOV X14, X22
1:  CBZ X14, 4f
    STUR XZR, [X14, #-CELL]
    LDRB W13, [X14, #8]
    AND W13, W13, #F_LENMASK
    ADD X12, X14, #10
    BL name_chain
2:  LDR X10, [X9]                   // to the cell at the end of the chain
    CBZ X10, 3f
    SUB X9, X10, #CELL
    B 2b
3:  STR X14, [X9]
    LDR X14, [X14]
    B 1b
4:  LDP X29, X30, [SP], #16
    RET

// ---------- PARSE-WORD (Forth-level) ----------
// ( -- c-addr u )
// Extract next space-delimited token from the input buffer.
// Reads source_addr, source_len, to_in globals.
// Returns 0 0 if no more tokens.
.global forth_parse_word
forth_parse_word:

    // Load globals
    ADR X9, source_addr
    LDR X10, [X9]                // X10 = buffer base
    ADR X9, source_len
    LDR X11, [X9]                // X11 = total length
    ADR X9, to_in
    LDR X12, [X9]                // X12 = current offset

    // Skip leading whitespace (space and all control chars: tab, CR, ...)
.Lpw_skip:
    CMP X12, X11
    B.GE .Lpw_empty
    LDRB W13, [X10, X12]
    CMP W13, #' '
    B.HI .Lpw_found              // unsigned: > 0x20 is a word char
    ADD X12, X12, #1
    B .Lpw_skip

.Lpw_empty:
    ADR X9, to_in
    STR X12, [X9]
    // No word: return ( 0 0 ). u = 0 is the signal; the c-addr is a deliberate
    // NULL — callers must check u before fetching (CHAR/[CHAR] do), never deref.
    PUSH XZR                     // c-addr = 0
    PUSH XZR                     // u = 0
    RET

.Lpw_found:
    ADD X14, X10, X12             // X14 = start of word

    // Scan to end of word (any char <= 0x20 delimits)
.Lpw_scan:
    CMP X12, X11
    B.GE .Lpw_done
    LDRB W13, [X10, X12]
    CMP W13, #' '
    B.LS .Lpw_done
    ADD X12, X12, #1
    B .Lpw_scan

.Lpw_done:
    ADR X9, to_in
    STR X12, [X9]                 // update to_in
    // len = current position - start
    ADD X15, X10, X12
    ADR X9, name_end
    STR X15, [X9]                 // for (name-end?)
    SUB X15, X15, X14             // X15 = length
    // Push c-addr and u (c-addr second, u on top)
    PUSH X14                      // push c-addr
    PUSH X15                      // push u (on top)
    RET

// (name-end?) ( -- flag )
// True if >IN is still where PARSE-WORD stopped, at the end of a name. The
// interpreter reads every name with it and leaves >IN on the space after, which
// the standard counts as part of parsing the name. So a word that parses text
// by another delimiter (WORD) drops that one space, and only then: after a
// PARSE, or a store to >IN, a space is text.
.global forth_name_end_query
forth_name_end_query:
    ADR X9, source_addr
    LDR X10, [X9]
    ADR X9, to_in
    LDR X11, [X9]
    ADD X10, X10, X11
    ADR X9, name_end
    LDR X11, [X9]
    CMP X10, X11
    CSETM X9, EQ
    PUSH X9
    RET

// ---------- EXECUTE (Forth-level) ----------
// ( xt -- )
// Call the execution token. Tail-call: word's RET returns to our caller.
.global forth_execute
forth_execute:

    POP X9                       // pop xt
    BR X9                         // tail-call

// ---------- print_signed (internal helper) ----------
// Print signed 64-bit integer from X0 to stdout.
// Uses stack buffer. Clobbers X0-X4, X9-X15.
// Caller must save X30 if needed.
.Lprint_signed:
    STP X29, X30, [SP, #-16]!
    SUB SP, SP, #32             // digit buffer

    MOV X9, X0                  // X9 = number

    // Handle negative
    MOV X11, #0                 // sign flag
    CMP X9, #0
    B.GE .Lps_positive
    NEG X9, X9
    MOV X11, #1
.Lps_positive:

    // Build digits right-to-left
    ADD X12, SP, #31            // X12 = end of buffer
    MOV X13, X12                // X13 = current position
    MOV X14, #10                // divisor

    // Handle zero
    CBNZ X9, .Lps_divloop
    SUB X13, X13, #1
    MOV W10, #'0'
    STRB W10, [X13]
    B .Lps_sign

.Lps_divloop:
    CBZ X9, .Lps_sign
    UDIV X10, X9, X14           // X10 = quotient
    MSUB X15, X10, X14, X9      // X15 = remainder
    ADD W15, W15, #'0'
    SUB X13, X13, #1
    STRB W15, [X13]
    MOV X9, X10
    B .Lps_divloop

.Lps_sign:
    CBZ X11, .Lps_print
    SUB X13, X13, #1
    MOV W10, #'-'
    STRB W10, [X13]

.Lps_print:
    // Print via platform_write(buf, len)
    MOV X0, X13                 // buf = start
    SUB X1, X12, X13            // len = end - start
    BL platform_write

    ADD SP, SP, #32
    LDP X29, X30, [SP], #16
    RET

// ---------- DOT (Forth-level) ----------
// ( n -- )
// Print top of stack as signed decimal with trailing space.
.global forth_dot
forth_dot:

    STP X29, X30, [SP, #-16]!
    POP X0                     // pop n
    BL .Lprint_signed
    MOV X0, #' '
    BL platform_emit
    LDP X29, X30, [SP], #16
    RET

// ---------- DOT-S (Forth-level) ----------
// ( -- )
// Print stack contents non-destructively as <depth> item1 item2 ...
.global forth_dot_s
forth_dot_s:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!

    // Compute depth = (sp0 - DSP) / CELL
    TLS_ADDR X9, sp0
    LDR X23, [X9]               // X23 = sp0
    SUB X23, X23, X19  // X23 = sp0 - DSP (byte diff)
    ASR X23, X23, #3            // X23 = depth

    // Print '<'
    MOV X0, #'<'
    BL platform_emit

    // Print depth
    MOV X0, X23
    BL .Lprint_signed

    // Print '> '
    MOV X0, #'>'
    BL platform_emit
    MOV X0, #' '
    BL platform_emit

    // If depth <= 0, nothing to print
    CMP X23, #0
    B.LE .Lds_done

    // Walk from the bottom (DSP + (depth-2)*CELL) to the second (DSP); then the top
    SUB X24, X23, #2
    ADD X24, X19, X24, LSL #3   // X24 = bottom item address

.Lds_loop:
    CMP X24, X19                // X24 >= DSP?
    B.LO .Lds_top
    LDR X0, [X24]               // load stack item
    BL .Lprint_signed
    MOV X0, #' '
    BL platform_emit
    SUB X24, X24, #CELL
    B .Lds_loop

.Lds_top:
    MOV X0, X20
    BL .Lprint_signed
    MOV X0, #' '
    BL platform_emit

.Lds_done:
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- BYE (Forth-level) ----------
// ( -- )
// Restore terminal and exit. "Goodbye!" is for a person: a command-line script
// whose output is not going to a terminal (a file, a pipe) leaves quietly, so
// the word does not end up in the data.
.global forth_bye
forth_bye:
    ADRP X9, script_running
    ADD  X9, X9, :lo12:script_running
    LDR X9, [X9]
    CBZ X9, .Lbye_say               // typed, or piped in: say it
    MOV X0, #1                      // fd 1 = stdout
    BL platform_isatty
    CBZ X0, .Lbye_quiet
.Lbye_say:
    ADR X0, bye_msg
    MOV X1, #bye_len
    BL platform_write
.Lbye_quiet:
    B platform_bye

.section .rodata
bye_msg:    .ascii "Goodbye!\n"
.equ bye_len, . - bye_msg
// Error-report prefixes. The reporter (repl_error in main.s, .Lincl_error
// below) prints err_pfx + the offending token, so an error site chooses its own
// wording by pointing err_pfx at one of these. Keeps every line error on one
// format -- "<why> <token>" -- and on one code path.
err_pfx_question: .ascii "? "
.equ err_pfx_question_len, . - err_pfx_question
err_pfx_conly:    .ascii "compile only: "
.equ err_pfx_conly_len, . - err_pfx_conly
msg_def_open: .ascii "definition still open: "
.equ msg_def_open_len, . - msg_def_open
msg_no_def: .ascii "no definition is open: "
.equ msg_no_def_len, . - msg_no_def
msg_unbalanced: .ascii "unresolved control flow: "
.equ msg_unbalanced_len, . - msg_unbalanced
msg_too_long: .ascii "definition too long: "
.equ msg_too_long_len, . - msg_too_long
msg_is_local: .ascii "is: that name is a local, not a deferred word: "
.equ msg_is_local_len, . - msg_is_local
msg_does_locals: .ascii "does> cannot see the defining word's locals: "
.equ msg_does_locals_len, . - msg_does_locals
msg_rs_paths: .ascii "paths meet with unequal return stacks (this word has locals): "
.equ msg_rs_paths_len, . - msg_rs_paths
msg_rs_start: .ascii "the return stack is not as it was at the start of the word: "
.equ msg_rs_start_len, . - msg_rs_start
msg_rs_none: .ascii "nothing of this word's own on the return stack (it has locals): "
.equ msg_rs_none_len, . - msg_rs_none
msg_rs_left: .ascii "something left on the return stack (this word has locals): "
.equ msg_rs_left_len, . - msg_rs_left
msg_rs_many: .ascii "too much on the return stack (this word has locals): "
.equ msg_rs_many_len, . - msg_rs_many
msg_cf_mismatch: .ascii "mismatched control flow: "
.equ msg_cf_mismatch_len, . - msg_cf_mismatch
msg_leave_full: .ascii "too many pending (limit 32): "   // the limit is MAX_LEAVES
.equ msg_leave_full_len, . - msg_leave_full
msg_redefined: .ascii "redefined "
.equ msg_redefined_len, . - msg_redefined
msg_redef_load: .ascii ": redefined "
.equ msg_redef_load_len, . - msg_redef_load
msg_redef_builtin: .ascii " (was built in)"
.equ msg_redef_builtin_len, . - msg_redef_builtin
msg_redef_wasin: .ascii " (was in "
.equ msg_redef_wasin_len, . - msg_redef_wasin
msg_one_space: .ascii " "
sq_unterminated_name: .ascii "unterminated string"
.equ sq_unterminated_name_len, . - sq_unterminated_name
msg_undef_defer: .ascii ": uninitialized deferred word\n"
.equ msg_undef_defer_len, . - msg_undef_defer
msg_defer_fetch: .ascii "defer@: not a deferred word\n"
.equ msg_defer_fetch_len, . - msg_defer_fetch
msg_does_colon: .ascii "does>: the newest word is a colon definition\n"
.equ msg_does_colon_len, . - msg_does_colon
msg_defer_store: .ascii "defer!"      // runs on into the next
msg_not_defer: .ascii ": not a deferred word\n"
.equ msg_not_defer_len, . - msg_not_defer
.equ msg_defer_store_len, . - msg_defer_store
msg_not_value: .ascii ": not a value or deferred word\n"
.equ msg_not_value_len, . - msg_not_value
msg_uncaught: .ascii "uncaught exception: "
.equ msg_uncaught_len, . - msg_uncaught
msg_uncaught_nl: .ascii "\n"
.text

// ---------- LIT (runtime) ----------
// Pushes the inline 8-byte value that follows the BL to forth_lit.
// At runtime, X30 (LR) points to the inline data.  We read the value,
// advance past it, and continue.
//
// Compiled code layout:
//   BL forth_lit        (4 bytes)
//   .quad <value>       (8 bytes)
//   <next instruction>
//
.global forth_lit
forth_lit:
    SAVE_TOP
    LDR X20, [X30], #CELL      // the value; LR past it
    RET

// ---------- compile_call (internal) ----------
// Compile a BL instruction at the code pointer to the address in X0.
// Advances the code pointer (X21) by 4 bytes.
// Clobbers X9, X10.
.global compile_call
compile_call:
    CHECK_CODE 4
    SUB X9, X0, X21                // X9 = offset in bytes
    ASR X9, X9, #2                 // X9 = offset in words (BL uses word offset)
    AND X9, X9, #0x3FFFFFF         // mask to 26 bits
    MOV X10, #0x94000000           // BL opcode
    ORR X10, X10, X9               // BL with offset
    STR W10, [X21]                 // write instruction at the code pointer
    ADD X21, X21, #4               // advance the code pointer
    RET

// ---------- compile_word (internal) ----------
// The one place that decides how a reference to a word compiles. The outer
// interpreter comes in at compile_ref, which may leave a number or an address
// waiting (wait_push). POSTPONE, what it leaves to run and COMPILE, come in at
// compile_word, which leaves nothing: a program's own code runs next, and that
// may look at the code pointer.
//
// The calls the compiler makes to its own helpers (forth_lit, the runtime behind
// does>, s" and `to`) are not word
// references and use compile_call directly.
//
// In: X0 = xt, X1 = the word's header, or 0 when the caller has only an xt.
//     With no header, or with (optimize) off, it is a plain call, which is
//     always right. So is LATEST, the one word (does>) can still change: inside
//     a definition LATEST is that definition, but `-1 state !` can compile with
//     none open.
// Clobbers X0-X2, X9-X17.
.global compile_word
compile_word:
    ADR X9, depth_at                // the program may have a branch land here
    STR XZR, [X9]
    ADR X9, carry_on                //   and it may look at the code pointer
    STR XZR, [X9]
    STP X29, X30, [SP, #-16]!
    BL compile_ref
    LDP X29, X30, [SP], #16
    B wait_flush

.global compile_ref
compile_ref:
    STP X29, X30, [SP, #-16]!
    BL rs_check                     // keeps X0 and X1
    LDP X29, X30, [SP], #16
    CBNZ X1, 1f
    ADR X9, tail_unclean            // an xt alone could be any word
    MOV X10, #1
    STR X10, [X9]
    B .Lcref_call
1:  STP X29, X30, [SP, #-16]!
    BL tail_judge                   // X12 = may a call to it become a jump?
    LDP X29, X30, [SP], #16
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, 2f
    CMP X1, X22
    B.EQ .Lcref_call
    LDRB W9, [X1, #9]              // Flags2
    AND W9, W9, #F2_TYPE_MASK
    ADR X10, compile_table
    LDR X10, [X10, X9, LSL #3]
    BR X10                         // X0 = xt, X1 = header, X13 = does_of's
.Lcref_call:
    STP X29, X30, [SP, #-16]!
    BL wait_flush                   // keeps X0
    LDP X29, X30, [SP], #16
2:  STP X29, X30, [SP, #-16]!
    BL rs_count
    LDP X29, X30, [SP], #16
    B compile_call

// How each type code compiles, one entry for every value the code can hold, so
// no header can index past the end. The routines go by the word's record, whose
// address is at xt-8 (data_stub_open). Nothing is recorded; the word stays as it
// is for ', execute, >body, `to` and `is`.
.section .data.rel.ro,"aw"
.balign 8
compile_table:
    .quad compile_plain_ref         // 0: plain code
    .quad compile_defer_ref         // T_DEFER
    .quad compile_value_ref         // T_VALUE
    .quad compile_plain_ref         // T_NONAME
    .quad compile_constant_ref      // T_CONSTANT
    .quad compile_create_ref        // T_CREATE
    .quad compile_does_ref          // T_DOES
    .rept F2_TYPE_MASK - T_DOES
    .quad compile_plain_ref         // unassigned
    .endr
.text

// A call, and one that may end the definition as a jump if X12 says so.
//                                                                1 instruction
// A primitive may not need the call (known_word), nor does a short colon word: what it
// is made of is compiled here instead, item by item, as if it had been typed. One that
// became immediate after its `;` is called.
compile_plain_ref:
    ADR X9, code_base
    LDR X9, [X9]
    CMP X0, X9
    B.LO known_word
    LDRB W9, [X1, #8]
    TST W9, #F_IMMEDIATE
    B.NE 1f
    STP X29, X30, [SP, #-16]!
    BL body_of                      // X10 = its CodePtr, W9 = what `;` left
    LDP X29, X30, [SP], #16
    TBNZ W9, #BODY_KEPT_BIT, body_replay
1:  STP X29, X30, [SP, #-16]!
    BL wait_flush                   // keeps X0 and X12
    LDP X29, X30, [SP], #16
.Lcpr_call:
    CBZ X12, compile_call
    // fall through

// ---------- compile_call_tail (internal) ----------
// compile_call, for a callee that does not care whether it was called or jumped
// to: a return compiled right after it becomes a jump (compile_return). The
// compiler's own calls to such helpers come here directly.
// X0 = target.  Clobbers X9, X10.
compile_call_tail:
    ADR X9, tail_target
    STR X0, [X9]
    STP X29, X30, [SP, #-16]!
    BL compile_call
    LDP X29, X30, [SP], #16
    ADR X9, tail_end
    STR X21, [X9]
    RET

// ---------- tail_judge (internal) ----------
// What a reference to a word means for tail calls. X0 = xt, X1 = its header,
// both kept. Returns X12 = 1 if a call to it may become a jump, else 0, and marks
// the open definition not clean if calling the word could let something reach a
// return address other than its own. For a does> child it leaves in X13 what does_of
// gives.  Clobbers X9, X10, X11, X13.
tail_judge:
    MOV X12, #0
    CMP X1, X22                     // LATEST: (does>) can still change it
    B.EQ .Ltj_unclean
    LDRB W9, [X1, #9]               // Flags2
    TST W9, #F2_CALLED
    B.NE .Ltj_called
    TST W9, #F2_CLEAN
    B.NE .Ltj_may
    AND W9, W9, #F2_TYPE_MASK
    CMP W9, #T_DEFER                // its action can be anything
    B.EQ .Ltj_unclean
    CMP W9, #T_VALUE                // a stub that pushes: nothing to jump to
    B.EQ .Ltj_done                  //   where it is compiled in place
    CMP W9, #T_CONSTANT
    B.EQ .Ltj_done
    CMP W9, #T_CREATE
    B.EQ .Ltj_done
    CMP W9, #T_DOES
    B.EQ .Ltj_does
    ADR X10, code_base              // a colon word, then, that is not clean, or
    LDR X10, [X10]                  //   a primitive with no F2_CALLED
    CMP X0, X10
    B.HS .Ltj_unclean
    B .Ltj_may
.Ltj_does:                          // the code is the word's that holds its does>
    STP X29, X30, [SP, #-16]!
    BL does_of                      // keeps X12
    LDP X29, X30, [SP], #16
    CBZ X13, .Ltj_unclean
    LDR W9, [X13, #12+SRC_META_BYTES]
    TBNZ W9, #BODY_DOES_BIT, .Ltj_may       // what is before the does> does not count
    LDRB W9, [X11, #9]
    TST W9, #F2_CLEAN
    B.EQ .Ltj_unclean
.Ltj_may:
    MOV X12, #1
    RET
.Ltj_called:                        // a word on the return stack, or LIT or EXECUTE
    STP X29, X30, [SP, #-16]!
    BL rs_find
    LDP X29, X30, [SP], #16
    CBZ X9, .Ltj_unclean
    ADR X9, tail_unclean
    LDR X10, [X9]
    CMP X10, #UNCLEAN_RS
    B.EQ .Ltj_done
    CBNZ X10, .Ltj_unclean
    MOV X10, #UNCLEAN_RS
    STR X10, [X9]
    RET
.Ltj_unclean:
    ADR X9, tail_unclean
    MOV X10, #1
    STR X10, [X9]
.Ltj_done:
    RET

// ---------- Short words ----------
// While a definition is open, the outer interpreter notes each number and each reference
// to a word that it compiles (body_number, body_ref). If that is all there is in the
// definition, and there are no more than INLINE_MAX, `;` keeps the list behind the
// header (body_keep), and a reference to the word compiles the list again in place of
// a call (body_replay). A short word in the definition gives the list its own items and
// not itself, so a list never leads to another, and the limit counts what is really
// laid down.
//
// Nothing has to say that it does not belong in a list. body_count is -1 except in a
// definition that `:` began, and becomes -1 for good when an immediate word runs other
// than a comment or `;`, and when the code pointer is not where the last item left it
// (body_at): then something else has laid down code, a local for one.
//
// `does>` starts a new list, of the code after it, and `;` keeps that one. A second does>
// in the definition ends it for good: from a child it could not be told whose it is.

// body_of — X1 = the header of a colon word, kept. W9 = what `;` left at the end of it
// (BODY_KEPT), X10 = where its CodePtr is.
body_of:
    LDRB W10, [X1, #8]
    AND X10, X10, #F_LENMASK
    ADD X10, X10, #17
    ADD X10, X10, X1
    AND X10, X10, #~7               // its CodePtr, as in meta_from_entry
    LDR W9, [X10, #12+SRC_META_BYTES]
    RET

// does_of — X1 = the header of a does> child and X0 = its xt, both kept. X11 = the
// header of the word that holds the does> it has now, and X13 = where the CodePtr of that
// is, or 0 if there is none. It is the newest word whose code starts at or below the code
// after the does>, since code is laid in order.  Clobbers X9, X10.
does_of:
    LDR X9, [X0, #-CELL]
    LDR X9, [X9, #CELL]             // the code after the does>
    MOV X11, X1
1:  MOV X13, #0
    LDR X11, [X11]
    CBZ X11, 2f
    LDRB W13, [X11, #8]
    AND X13, X13, #F_LENMASK
    ADD X13, X13, #17
    ADD X13, X13, X11
    AND X13, X13, #~7               // its CodePtr, as in meta_from_entry
    LDR X10, [X13]
    CMP X10, X9
    B.HI 1b
2:  RET

// body_replay — X10 and W9 from body_of. Compile the items of a short word.
body_replay:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    ADD X23, X10, #12+SRC_META_BYTES+4      // the first item
    AND X24, X9, #0xFF
    ADD X24, X23, X24, LSL #3               // the end of the last
    LSR W25, W9, #BODY_NUMBERS
1:  CMP X23, X24
    B.EQ 3f
    LDR X0, [X23], #CELL
    TST W25, #1
    LSR W25, W25, #1                // keeps the flags
    B.NE 2f
    AND X1, X0, #~BODY_ADDRESS
    MOV X11, X0
    BL body_of                      // keeps X11
    LDR X0, [X10]                   // its xt
    TBNZ X11, #BODY_ADDRESS_BIT, 4f
    BL compile_ref
    B 1b
2:  BL compile_number
    B 1b
4:  BL compile_create_ref           // the address of a child, and nothing else
    B 1b
3:  LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// body_number — X0 = a number that is about to be compiled.
// body_ref — X1 = the header of a word to which a reference is, X0 = its xt.
// Both keep X0 and X1.  Clobber X9-X17.
body_number:
    ADR X12, body_count
    LDP X11, X9, [X12]              // and body_at
    TBNZ X11, #63, 9f
    CMP X9, X21
    B.NE body_none
    CMP X11, #INLINE_MAX
    B.HS body_none
    MOV X9, #1
    LSL X9, X9, X11
    LDR X10, [X12, #16]             // body_kinds
    ORR X10, X10, X9
    STR X10, [X12, #16]
    MOV X13, X0
    B body_append
body_ref:
    ADR X12, body_count
    LDP X11, X9, [X12]
    TBNZ X11, #63, 9f
    CMP X9, X21
    B.NE body_none
    ADR X9, code_base
    LDR X9, [X9]
    CMP X0, X9
    B.LO 1f
    LDRB W9, [X1, #9]
    ANDS W9, W9, #F2_TYPE_MASK
    B.NE 4f                         // a data word
    MOV X17, X30
    BL body_of
    MOV X30, X17
    TBNZ W9, #BODY_KEPT_BIT, 2f
1:  CMP X11, #INLINE_MAX
    B.HS body_none
    MOV X13, X1
body_append:                        // X13 = the item, X11 = body_count, X12 its address
    ADD X9, X12, X11, LSL #3
    STR X13, [X9, #24]              // body_items
    ADD X11, X11, #1
    STR X11, [X12]
9:  RET
2:  ADD X10, X10, #12+SRC_META_BYTES+4      // a short word: take over its items
    LSR W14, W9, #BODY_NUMBERS
    LSL X14, X14, X11
    AND X13, X9, #0xFF
    ADD X13, X13, X11               // how many that makes
    CMP X13, #INLINE_MAX
    B.HI body_none
    LDR X9, [X12, #16]
    ORR X9, X9, X14
    STR X9, [X12, #16]
    STR X13, [X12]
    ADD X15, X12, #24               // body_items
3:  CMP X11, X13
    B.HS 9b
    LDR X9, [X10], #CELL
    STR X9, [X15, X11, LSL #3]
    ADD X11, X11, #1
    B 3b
4:  CMP W9, #T_DOES
    B.NE 1b
    MOV X16, X11
    MOV X17, X30
    BL does_of                      // keeps X12
    MOV X30, X17
    MOV X11, X16                    // body_count
    CBZ X13, 1b
    MOV X10, X13
    LDR W9, [X10, #12+SRC_META_BYTES]
    TBZ W9, #BODY_DOES_BIT, 1b
    CMP X11, #INLINE_MAX            // a child: its address, and then what its does> is
    B.HS body_none                  //   made of
    ADD X13, X1, #BODY_ADDRESS
    ADD X14, X12, #24               // body_items
    STR X13, [X14, X11, LSL #3]
    ADD X11, X11, #1
    B 2b
// Clobbers X9, X10.
body_none:
    ADR X9, body_count
    MOV X10, #-1
    STR X10, [X9]
    RET

// body_flush — wait_flush, where what waits is of the items noted.
// Clobbers X9-X11, X16, X17.
body_flush:
    ADR X9, body_at
    LDR X9, [X9]
    CMP X9, X21
    B.NE wait_flush
    STP X29, X30, [SP, #-16]!
    BL wait_flush
    LDP X29, X30, [SP], #16
    ADR X9, body_at
    STR X21, [X9]
    RET

// body_does — at `does>`, when all that is laid down for it is there: start the list of
// the code after it. That code runs by itself, so what came before does not make it
// unclean: tail_unclean goes from 1 to 2, and back to 1 if something after it does.
// Clobbers X9, X10.
body_does:
    ADR X9, tail_unclean
    LDR X10, [X9]
    CBZ X10, 1f
    MOV X10, #2
    STR X10, [X9]
1:  ADR X9, body_kind
    LDR X10, [X9]
    CBNZ X10, body_none             // the second in this definition
    MOV X10, #BODY_DOES
    STP X10, XZR, [X9]              // and body_count
    STP X21, XZR, [X9, #16]         // body_at and body_kinds
    RET

// body_keep — at `;`, in a definition that is complete, and clean, or clean from its
// does> on: put its list behind its header. If the region has no room for that the word is called, as any other.
// Clobbers X9-X15.
body_keep:
    ADR X9, body_count
    LDR X10, [X9], #24              // X9 = body_items
    TBNZ X10, #63, 2f
    ADR X11, colon_code_len_addr
    LDR X11, [X11]
    ADD X11, X11, #4+SRC_META_BYTES+4       // the end of the header
    ADD X12, X11, X10, LSL #3
    ADR X13, header_limit
    LDR X13, [X13]
    CMP X12, X13
    B.HI 2f
    LDUR X14, [X9, #-8]             // body_kinds
    LSL X14, X14, #BODY_NUMBERS
    LDUR X15, [X9, #-32]            // body_kind
    CMP X15, #0
    MOV X13, #BODY_KEPT
    CSEL X15, X15, X13, NE
    ORR X14, X14, X15
    ORR X14, X14, X10
    STUR W14, [X11, #-4]
1:  CMP X11, X12
    B.EQ 3f
    LDR X15, [X9], #CELL
    STR X15, [X11], #CELL
    B 1b
3:  ADR X9, header_here
    STR X12, [X9]
2:  RET

// ---------- What a definition has on the return stack ----------
// The locals of a definition with a frame are on the return stack, under all that the
// definition puts there after {: . So a reference has to know how much that is: rs_slots,
// the slots of 16 bytes that the code laid down so far has pushed and not taken off again. An
// item of >R has one to itself, and so has the pair of registers that a DO saves. It goes up
// and down where that code is laid down: for the six words of rs_table (rs_count), for what
// >R took and is pushed when the block is written out (lay_held), and for a DO. What >R took
// and is still held is not in it, and is not on the return stack either.
//
// The count is for every way to a place, so all that meet there have to agree. A forward branch
// has a note of it from when it is laid down until it is patched. The field for its offset may
// have 19 bits, which is too few, so the whole word is the note and what the instruction is to
// be (rs_put, rs_take). A CF_DEST has the note in the tag, above the lowest byte. Both go where
// the address goes, in whatever order a program has them on the stack. A path that has ended
// (RS_DEAD: behind EXIT, AGAIN, LEAVE and the jump of ELSE, REPEAT and ENDOF) does not count
// where another goes on.
//
// It is kept in every definition, from `:` on, since {: needs to know. But only one with
// locals (rs_locals) is refused if something is wrong with it: anything else may do what it
// likes with the return stack. That is noted (rs_lost), and {: refuses then.
//
// What makes rs_note, and a note of it: rs_slots in bits 0-15, rs_unloops in 16-23, and
.equ RS_DEAD_BIT, 24                // no way leads here
.equ RS_DEAD,    1 << RS_DEAD_BIT
.equ RS_BITS,    25
.equ RS_LOOPS,   32                 // with more loops open than this, R> in the innermost
                                    //   ones is not kept from what the loop saved
.equ RS_MAX,     0x7000             // rs_slots stays within this, either way: it is 16 bits

// rs_find — X9 = where in rs_table the primitive X0 is, or 0.  Clobbers X10.
rs_find:
    ADR X9, rs_table
1:  LDR X10, [X9]
    CBZ X10, 2f
    CMP X10, X0
    B.EQ 3f
    ADD X9, X9, #16
    B 1b
2:  MOV X9, XZR
3:  RET
.section .data.rel.ro,"aw"
.balign 8
rs_table:                           // how many slots it puts there, and how many it needs
    .quad forth_to_r
    .word 1, 0
    .quad forth_r_from
    .word -1, 1
    .quad forth_r_fetch
    .word 0, 1
    .quad forth_two_to_r
    .word 2, 0
    .quad forth_two_r_from
    .word -2, 2
    .quad forth_two_r_fetch
    .word 0, 2
    .quad 0
.text

// rs_count — a copy of the primitive X0 is laid down, or a call to it. If that has to do with
// what was there before the definition, its frame is wanted (tail_unclean). If it is >R or 2>R,
// and that puts something back there, X0 = the one that is for this.
// Clobbers X9, X10, X16.
rs_count:
    STP X29, X30, [SP, #-16]!
    BL rs_find
    LDP X29, X30, [SP], #16
    CBZ X9, 2f
    LDR W10, [X9, #12]              // does it take or read more than is there?
    ADR X16, rs_slots
    LDRSH X16, [X16]
    CMP X10, X16
    B.LE 3f
    ADR X10, tail_unclean
    MOV X16, #1
    STR X16, [X10]
3:  LDRSW X10, [X9, #8]
    CMP X10, #0
    B.LE rs_step
    STP X10, X30, [SP, #-16]!
    BL rs_below
    LDP X10, X30, [SP], #16
    B.GE rs_step
    CMP X10, #1
    ADR X0, to_r_back
    ADR X9, two_to_r_back
    CSEL X0, X0, X9, EQ
    // fall through

// rs_step — the code laid down puts X10 more slots there, or takes that many off if it is
// negative. The count has 16 bits, so it stays within RS_MAX: a word with locals that goes
// past it is refused, and in any other the count is lost (rs_lost), which {: refuses. Where
// no way leads the count is used for nothing, and stays as it is.  Clobbers X9, X10.
rs_step:
    ADR X9, rs_slots
    LDRSH X9, [X9]
    ADD X10, X10, X9
    CMP X10, #RS_MAX
    B.GT 1f
    CMN X10, #RS_MAX
    B.LT 1f
    ADR X9, rs_slots
    STRH W10, [X9]
2:  RET
1:  ADR X9, rs_note
    LDR W10, [X9]
    TBNZ W10, #RS_DEAD_BIT, 2b
    MOV X10, #1
    STR X10, [X9, #8]               // rs_lost
    LDR X10, [X9, #16]              // rs_locals
    CBNZ X10, rs_many
    RET

// rs_below — LT if what is pushed next goes to a slot that the definition did not make with >R:
// it has taken something from there before. That is so below what the innermost DO has put
// there, or in no loop below 0, and it may be so if the count is lost.  Clobbers X9, X10.
rs_below:
    STP X11, X12, [SP, #-16]!
    ADR X9, rs_lost
    LDR X9, [X9]
    CBNZ X9, 2f
    ADR X9, rs_note
    LDRB W10, [X9, #2]              // rs_unloops
    LDRSH X9, [X9]                  // rs_slots
    ADR X11, do_depth
    LDR X11, [X11]
    SUBS X10, X11, X10
    B.LE 1f
    CMP X10, #RS_LOOPS
    B.HI 2f
    ADR X11, rs_floors - CELL
    LDR X10, [X11, X10, LSL #3]
    CMP X9, X10
    B 3f
1:  CMP X9, #0
    B 3f
2:  MOV X9, #-1
    CMP X9, #0                      // LT
3:  LDP X11, X12, [SP], #16
    RET

// rs_check — the program refers to the primitive X0. In a word with locals R> and the like
// may take only what the word itself has put there, and in a loop only since the DO.
// Clobbers X9-X13.
rs_check:
    ADR X9, rs_locals
    LDR X9, [X9]
    CBZ X9, 9f
    ADR X9, rs_note
    LDR W9, [X9]
    TBNZ W9, #RS_DEAD_BIT, 9f
    STP X29, X30, [SP, #-16]!
    BL rs_find
    LDP X29, X30, [SP], #16
    CBZ X9, 9f
    LDR W13, [X9, #12]
    CBZ W13, 9f                     // X13 = how many it needs
    ADR X9, rs_note
    LDRSH X10, [X9]                 // rs_slots
    LDRB W11, [X9, #2]              // rs_unloops
    ADR X9, wait_held
    LDR X9, [X9]
    ADD X10, X10, X9                // X10 = what the program sees there
    ADR X9, do_depth
    LDR X9, [X9]
    SUBS X11, X9, X11               // the loop it is in, not counting those UNLOOP has left
    B.LE 2f
    CMP X11, #RS_LOOPS
    B.HI 2f
    ADR X12, rs_floors - CELL
1:  LDR X9, [X12, X11, LSL #3]
    CMP X10, X9                     // it can have left the loop around this one before
    B.GE 3f
    SUBS X11, X11, #1
    B.NE 1b
    MOV X9, XZR
3:  SUB X10, X10, X9
2:  CMP X10, X13
    B.LT rs_none
9:  RET

// The refusals. The word that the interpreter has at hand is named behind them.
rs_none:
    ADR X9, msg_rs_none
    MOV X10, #msg_rs_none_len
    B rs_refuse
rs_left:
    ADR X9, msg_rs_left
    MOV X10, #msg_rs_left_len
    B rs_refuse
rs_many:
    ADR X9, msg_rs_many
    MOV X10, #msg_rs_many_len
    B rs_refuse
rs_start:
    ADR X9, msg_rs_start
    MOV X10, #msg_rs_start_len
rs_refuse:
    ADR X11, err_pfx_addr
    STR X9, [X11]
    ADR X11, err_pfx_len
    STR X10, [X11]
    TAIL_RESET                      // something may be waiting
    B .Lcf_abort

// rs_put — the branch at X0, which has no offset yet, becomes the note of the return stack
// here, from bit 7 on, and in the bits below what it is:
//   CBZ, CBNZ      bit 6, bit 5 for CBNZ, and the register in bits 0-4
//   B.cond         the condition in bits 0-3
//   B              bit 4
// Clobbers X9-X11.
rs_put:
    LDR W9, [X0]
    AND W10, W9, #31
    TBNZ W9, #31, 1f                // CBZ and CBNZ
    TBNZ W9, #30, 2f                // B.cond
    MOV W10, #(1 << 4)
    B 2f
1:  UBFX W11, W9, #24, #1
    ORR W10, W10, W11, LSL #5
    ORR W10, W10, #(1 << 6)
2:  ADR X9, rs_note
    LDR W9, [X9]
    ORR W10, W10, W9, LSL #7
    STR W10, [X0]
    RET

// rs_take — it is the branch again, with offset 0, and X13 = the note.  Clobbers X9-X11.
rs_take:
    LDR W9, [X0]
    LSR W13, W9, #7
    AND W10, W9, #31
    TBNZ W9, #6, 1f
    MOV W11, #INSN_B
    TBNZ W9, #4, 2f
    MOV W11, #INSN_BEQ_0
    ORR W11, W11, W10
    B 2f
1:  MOV W11, #INSN_CBZ
    UBFX W9, W9, #5, #1
    ORR W11, W11, W9, LSL #24
    ORR W11, W11, W10
2:  STR W11, [X0]
    RET

// rs_join — a branch with the note X13 lands here.  Clobbers X9-X11.
rs_join:
    TBNZ W13, #RS_DEAD_BIT, 9f
    ADR X10, rs_note
    LDR W9, [X10]
    TBNZ W9, #RS_DEAD_BIT, 2f
rs_differ:                          // W9 = rs_note
    EOR W9, W9, W13
    TST W9, #0xFFFF                 // rs_slots
    B.EQ 9f
    ADR X9, rs_lost
    MOV X10, #1
    STR X10, [X9]
    ADR X9, rs_locals
    LDR X9, [X9]
    CBZ X9, 9f
    ADR X9, msg_rs_paths
    MOV X10, #msg_rs_paths_len
    B rs_refuse
2:  STR W13, [X10]                  // the only way to come here
9:  RET

// rs_back — a branch goes back to the place whose tag cf_check_tag saw last. If no way led to
// that place, a program has mixed up the branches so that one now does: then what was compiled
// there went by a count that nobody knows to be right, and that is a mismatch too.
// Clobbers X9-X11, X13.
rs_back:
    ADR X9, rs_note
    LDR W9, [X9]
    TBNZ W9, #RS_DEAD_BIT, 9b
    ADR X13, rs_dest
    LDR W13, [X13]
    TBZ W13, #RS_DEAD_BIT, rs_differ
    MVN W13, W9
    B rs_differ

// rs_dead — no way leads on from here.  Clobbers X9, X10.
rs_dead:
    ADR X9, rs_note
    LDR W10, [X9]
    ORR W10, W10, #RS_DEAD
    STR W10, [X9]
    RET

// rs_tag — X9 = the tag of a CF_DEST that is here.
rs_tag:
    ADR X9, rs_note
    LDR W9, [X9]
    LSL X9, X9, #8
    ORR X9, X9, #CF_DEST
    RET

// ---------- compile_return (internal) ----------
// Compile the way out of a definition, for `;` and EXIT: release the locals,
// restore the return address and return. If the last thing compiled is a call
// that allows it, that call is taken back and the definition ends in a jump to
// its callee:
//
//   BL foo ; <release> ; LDP ; RET      becomes      <release> ; LDP ; B foo
//
// Not when a branch lands on the return as well: that path has no call to turn
// into a jump. Not in a definition with bytes laid down by hand.
//
// A call to the definition itself (RECURSE) may become a jump only if the whole
// definition turns out clean, which is known at `;`. So EXIT compiles it plainly
// and notes where it is, and tail_self_exits goes back to it.
//
// In: X1 = 1 at `;`, 0 at EXIT.  Clobbers X0, X2, X9-X13, X16, X17.
compile_return:
    ADR X9, rs_note
    LDR W10, [X9]
    LDR X11, [X9, #16]              // rs_locals
    CBZ X11, 1f
    TBNZ W10, #RS_DEAD_BIT, 1f
    TST W10, #0xFFFF                // rs_slots: with locals nothing else may be left there
    B.NE rs_left
1:  TBNZ W10, #RS_DEAD_BIT, 2f
    TST W10, #0xFFFF                // what is left there is in front of the return address
    B.EQ 2f
    ADR X11, tail_unclean
    MOV X12, #1
    STR X12, [X11]
2:  ORR W10, W10, #RS_DEAD
    STR W10, [X9]
    ADR X9, tail_unloops            // what follows is reached some other way
    STR XZR, [X9]
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, .Lcr_plain
    ADR X9, tail_by_hand
    LDR X9, [X9]
    CBNZ X9, .Lcr_plain
    ADR X9, tail_end
    LDR X9, [X9]
    CMP X9, X21
    B.NE .Lcr_plain
    ADR X9, tail_join
    LDR X9, [X9]
    CMP X9, X21
    B.EQ .Lcr_plain
    ADR X9, colon_code_len_addr
    LDR X9, [X9]
    LDR X9, [X9, #-8]               // this definition's own code
    ADR X10, tail_target
    LDR X10, [X10]
    CMP X9, X10
    B.NE .Lcr_jump
    CBZ X1, .Lcr_self_exit
    ADR X9, tail_unclean
    LDR X9, [X9]
    CBNZ X9, .Lcr_plain
.Lcr_jump:
    STP X29, X30, [SP, #-16]!
    ADR X9, tail_end
    STR XZR, [X9]
    SUB X21, X21, #4                // take the call back
    BL compile_local_release
    CHECK_CODE 8
    ADR X9, tail_restores
    LDR X10, [X9]
    ADD X10, X10, #1
    STR X10, [X9]
    MOV W9, #0x7BFD                 // LDP X29, X30, [SP], #16 = 0xA8C17BFD
    MOVK W9, #0xA8C1, LSL #16
    STR W9, [X21], #4
    ADR X9, tail_target
    LDR X0, [X9]
    LDP X29, X30, [SP], #16
    B compile_branch_back           // B
.Lcr_plain:
    STP X29, X30, [SP, #-16]!
    ADR X9, tail_end
    STR XZR, [X9]
    BL compile_local_release
    LDP X29, X30, [SP], #16
    B compile_ret                   // LDP + RET
.Lcr_self_exit:
    ADR X9, tail_self_count
    LDR X10, [X9]
    CMP X10, #MAX_SELF_EXITS
    B.HS .Lcr_plain                 // no room to note it: it stays a call
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    SUB X23, X21, #4                // the call
    BL .Lcr_plain
    SUB X24, X21, #4                // the RET
    ADR X9, tail_self_count
    LDR X10, [X9]
    ADR X11, tail_self_sites
    ADD X11, X11, X10, LSL #4
    STP X23, X24, [X11]
    ADD X10, X10, #1
    STR X10, [X9]
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// tail_self_exits — at `;`, in a definition that is clean: turn each noted
// `recurse exit` into a jump to the start. The release code and the LDP move
// down over the call, the jump takes the word after them, and the RET is never
// reached. `;` flushes the I-cache over all of it afterwards.
// Clobbers X9-X14.
tail_self_exits:
    ADR X9, tail_self_count
    LDR X9, [X9]
.Ltse_next:
    CBZ X9, .Ltse_done
    SUB X9, X9, #1
    ADR X10, tail_self_sites
    ADD X10, X10, X9, LSL #4
    LDP X11, X12, [X10]             // the call, the RET
    SUB X12, X12, #4                // where the jump goes
.Ltse_move:
    CMP X11, X12
    B.HS .Ltse_jump
    LDR W13, [X11, #4]
    STR W13, [X11], #4
    B .Ltse_move
.Ltse_jump:
    ADR X10, colon_code_len_addr
    LDR X10, [X10]
    LDR X10, [X10, #-8]
    SUB X10, X10, X12
    ASR X10, X10, #2
    AND W10, W10, #0x3FFFFFF
    MOV W13, #0x14000000            // B
    ORR W13, W13, W10
    STR W13, [X12]
    B .Ltse_next
.Ltse_done:
    RET

// tail_no_frame — at `;`, after tail_self_exits, in a definition that is clean, or that is not
// only for >R and the like, and has nothing on the return stack at any way out (UNCLEAN_RS).
// If no call is left in it, nothing in it changes X30, and nothing in it or
// under it looks for the saved pair: so the STP that opens it and each LDP in
// front of a way out become NOPs. The code keeps its length, so no branch moves.
//
// It reads the definition to find out. A BL or a BLR, however it got there,
// keeps the frame. So does a second STP X29, X30 (the code after DOES>), and
// so does a count of LDP X29, X30 other than the count of those compiled
// (tail_restores): one of them is then not an instruction but text that looks
// like one, or was put there some other way. Text that looks like a BL only
// keeps a frame that could have gone.
// `;` flushes the I-cache afterwards.  Clobbers X9-X16.
tail_no_frame:
    ADR X9, colon_code_len_addr
    LDR X9, [X9]
    CBZ X9, .Ltnf_done              // :noname
    LDR X9, [X9, #-CELL]            // the code, from CodePtr
    MOV W11, #0x7BFD                // STP X29, X30, [SP, #-16]! = 0xA9BF7BFD
    MOVK W11, #0xA9BF, LSL #16
    MOV W12, #0x7BFD                // LDP X29, X30, [SP], #16 = 0xA8C17BFD
    MOVK W12, #0xA8C1, LSL #16
    LDR W10, [X9]
    CMP W10, W11
    B.NE .Ltnf_done
    MOV X13, #0                     // LDPs seen
    ADD X14, X9, #4
.Ltnf_look:
    CMP X14, X21
    B.HS .Ltnf_count
    LDR W10, [X14], #4
    AND W15, W10, #0xFC000000
    MOV W16, #0x94000000            // BL
    CMP W15, W16
    B.EQ .Ltnf_done
    AND W15, W10, #0xFFFFFC1F
    MOV W16, #0xD63F0000            // BLR Xn
    CMP W15, W16
    B.EQ .Ltnf_done
    CMP W10, W11
    B.EQ .Ltnf_done
    CMP W10, W12
    CINC X13, X13, EQ
    B .Ltnf_look
.Ltnf_count:
    ADR X10, tail_restores
    LDR X10, [X10]
    CMP X10, X13
    B.NE .Ltnf_done
    MOV W10, #0x201F                // NOP = 0xD503201F
    MOVK W10, #0xD503, LSL #16
    STR W10, [X9], #4
.Ltnf_patch:
    CMP X9, X21
    B.HS .Ltnf_done
    LDR W15, [X9], #4
    CMP W15, W12
    B.NE .Ltnf_patch
    STR W10, [X9, #-4]
    B .Ltnf_patch
.Ltnf_done:
    RET

// A constant's number and a created word's body address wait like a number that
// was typed. Each is the first cell of the word's record, and nothing writes that
// cell once the word is complete.  2 to 5 instructions if a number is pushed after
// all, 3 for an address: STR X20, [X19, #-8]! ; ADRP X20, body ; ADD X20, X20, #low
compile_constant_ref:
    LDR X0, [X0, #-CELL]
    LDR X0, [X0]
    MOV X1, #WAIT_NUMBER
    B wait_push
compile_create_ref:
    LDR X0, [X0, #-CELL]
    LDR X0, [X0]
    MOV X1, #WAIT_ADDRESS
    B wait_push

// Load the cell when the code runs, since `to` may write it at any time: what `cell @` would
// compile, the cell's address known.
compile_value_ref:
    STP X29, X30, [SP, #-16]!
    LDR X0, [X0, #-CELL]            // the cell
    MOV X1, #WAIT_ADDRESS
    BL wait_push
    LDP X29, X30, [SP], #16
    ADR X0, forth_fetch
    ADRP X1, dict_fetch
    ADD X1, X1, :lo12:dict_fetch
    B known_word

// Call through the cell, since `is` may write it at any time. Until it does, the
// cell holds the stub that reports the word as uninitialized.
//   ADRP X10, cell ; LDR X9, [X10, #low] ; BLR X9                3 instructions
compile_defer_ref:
    STP X29, X30, [SP, #-16]!
    BL wait_flush                   // keeps X0
    CHECK_CODE 24
    LDR X0, [X0, #-CELL]
    LDR W1, kt_fetch9
    BL lay_at
    LAY ref_blr_tmpl
    LDP X29, X30, [SP], #16
    RET

// Push the body address, then call the does> code: the two cells of the word's
// record.                                                        4 instructions
// If that code is short, the address waits, and what the code is made of is compiled
// here in place of the call. A child that became immediate is called, as a colon word is.
// X13 = from tail_judge, where the CodePtr of the word with the does> is, or 0.
compile_does_ref:
    CBZ X13, 1f
    LDRB W9, [X1, #8]
    TST W9, #F_IMMEDIATE
    B.NE 1f
    LDR W9, [X13, #12+SRC_META_BYTES]
    TBZ W9, #BODY_DOES_BIT, 1f
    STP X29, X30, [SP, #-16]!
    STP X9, X13, [SP, #-16]!
    BL compile_create_ref
    LDP X9, X10, [SP], #16
    LDP X29, X30, [SP], #16
    B body_replay
1:  STP X29, X30, [SP, #-16]!
    BL wait_flush                   // keeps X0 and X12
    LDR X9, [X0, #-CELL]
    LDP X0, X9, [X9]
    STP X9, XZR, [SP, #-16]!
    MOV X1, #WAIT_ADDRESS
    BL wait_push
    BL wait_flush                   // keeps X12
    LDP X0, X9, [SP], #16
    LDP X29, X30, [SP], #16
    B .Lcpr_call

// A template for the above, as for compile_literal_imm.
ref_blr_tmpl:
    BLR X9

// ---------- Waiting items: the top of the stack ----------
// What a word leaves on the stack is not put there when the word is compiled. The
// compiler keeps a model of the top of the stack instead: a queue of items (wait_items,
// the oldest first), each of which says where its value is, and how many items that were
// on the stack in front of all this have come off it (wait_taken). The next word takes its
// operands from where they are, and what it leaves is an item again. So a push, a pop and
// a SWAP lay down nothing, and X19 stays where it is until the items are written out.
//
// The rule: everything waiting is written out (wait_flush) before any call or branch, any
// place a branch lands, any immediate word without F2_WAITS, a word that has no
// K_ code, and the end of a line that is not one of a file. Then the stack is what it always
// is: the top in X20, the rest in memory, X19 at the second item. So nothing waits whenever
// anything but the outer interpreter's own loop is running, and the code pointer can be
// trusted there.
//
// Loads, stores and probes are laid down where their word stands. What is put off is only
// what the stack looks like.
//
// An item is a value and a type, and the type is one of these:
.equ WAIT_NUMBER,  0
.equ WAIT_ADDRESS, 1                // points into the dictionary
.equ WAIT_REG,     2                // in the register that bits 8-12 have the number of,
                                    //   and the value is still to be added to it. That is
                                    //   one an ADD or a SUB can hold (lay_imm12)
.equ WAIT_CELL,    4                // was on the stack before. The value is how many were
                                    //   above it, so it is at [X19, #8*(value-1)]. Bits
                                    //   8-12 have a register that it is in as well, if not 0
.equ WAIT_INDEX,   8                // the index of the innermost loop, which is in X27 and
                                    //   X28 (see DO), times a scale, and an offset. The
                                    //   value is the offset, and bit 0 says if that is an
                                    //   address
.equ WAIT_REG_BIT, 1
.equ WAIT_CELL_BIT, 2
.equ WAIT_INDEX_BIT, 3
.equ WAIT_SCALE_AT, 4               // bits 4-5: the scale, as a power of 2
.equ WAIT_SCALE,   0x30
.equ WAIT_REG_AT,  8
.equ WAIT_TOP,     WAIT_REG + (20 << WAIT_REG_AT)       // what was the top, in X20
.equ MAX_WAITING,  8
.equ MAX_HELD,     4
.equ CARRY_LOCALS, 8                // so many locals can be in registers in a loop
.equ MAX_TAKEN,    128              // more off the stack than this, and all is written out:
                                    //   an instruction can hold only so much of an offset
// The first two are known, and a pure word with nothing else for its inputs is worked out
// while compiling (known_fold). An index has a scale and an offset, and what only changes
// those lays down nothing: `arr i cells +` is one item (known_add, known_scale). So does
// what adds a number to an item in a register.
//
// The registers of the code that is laid down:
//   X20      an item, once what was the top is taken
//   X1-X8    items. No primitive that is copied, and no other emitter, has a use for them
//   X10 X11  an operand that is in no register, and what an address is made of
//   X9 X12   the value of a store, what +! adds, and in X9 what >R pushes
// and in the writing out X9 is the way from cell to cell, and X12-X15 break a circle.
.equ ITEM_REGS,    0x1FE            // X1-X8: a bit for the number of each. Not X0: that
                                    //   number is for no register
//
// Two things wait beside the queue:
// - What >R took from it (wait_held), until R> puts it back. These items are in front of
//   wait_items, the last one the lowest, so whatever looks for a register that is in use sees
//   them all in one go (ITEMS_ALL). If they are written out they are pushed, the oldest first.
//   While a loop is compiled for the second time, the locals it has in registers are the oldest
//   of these (carry_locals).
// - A comparison (wait_compare, its K_ code), for IF, WHILE or UNTIL to make one compare
//   and branch of it (compile_test). Its operands are still in the queue. Anything else that
//   touches the queue has it made a flag first (wait_flag).
//
// The routines from here to compile_test that begin with lay_, item_ and reg_ clobber X0-X2
// and X9-X14 and nothing else, but for what they say they return.

// ITEMS_ALL: X10 = where the first of all items is, those that >R holds and those in the queue,
// and X9 = how many they are.  Changes X11, and no flag.
.macro ITEMS_ALL
    ADR X11, wait_held
    LDR X9, [X11]
    ADR X10, wait_items
    SUB X10, X10, X9, LSL #4
    ADR X11, wait_count
    LDR X11, [X11]
    ADD X9, X9, X11
.endm

// compile_number — a number the program gives: X0.
// Clobbers X0, X1, X9-X11, X16, X17.
compile_number:
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, compile_literal_imm
    MOV X1, #WAIT_NUMBER
    // fall through

// wait_push — X0 = value, X1 = type. If there is no room, the others are
// written out first.  Clobbers X9-X11, X16, X17.
wait_push:
    STP X29, X30, [SP, #-16]!
    BL carry_note
    BL push_item
    ADR X9, carry_at
    STR X21, [X9]
    LDP X29, X30, [SP], #16
    RET
push_item:
    STP X29, X30, [SP, #-16]!
    BL wait_flag
    ADR X9, wait_count
    LDR X9, [X9]
    CMP X9, #MAX_WAITING
    B.LO 1f
    BL wait_flush
1:  DEPTH 0, 1
    DEPTH_MARK
    LDP X29, X30, [SP], #16
wait_append:
    ADR X9, wait_count
    LDR X10, [X9]
    ADR X11, wait_items
    ADD X11, X11, X10, LSL #4
    STP X0, X1, [X11]
    ADD X10, X10, #1
    STR X10, [X9]
    RET

// wait_settle — the end of a word with F2_WAITS that may leave something waiting.
// Only the outer interpreter knows what comes next. If a program ran the word
// (`postpone literal`), its own code comes next, and that may look at the code pointer.
wait_settle:
    ADR X9, wait_direct
    LDR X9, [X9]
    CBZ X9, wait_flush
    RET

// wait_forget — nothing waits any more, and nothing is laid down.  Changes X16.
wait_forget:
    ADR X16, wait_count
    STR XZR, [X16]
    STP XZR, XZR, [X16, #16]        // the eight cells from wait_taken on
    STP XZR, XZR, [X16, #32]
    STP XZR, XZR, [X16, #48]
    STP XZR, XZR, [X16, #64]
    ADR X16, wait_held
    STR XZR, [X16]
    ADR X16, lay_local_at           // and carry_on, carry_locals and carry_to
    STP XZR, XZR, [X16]
    STP XZR, XZR, [X16, #16]
    STP XZR, XZR, [X16, #32]        // carry_addrs and carry_addr_mask
    RET

// wait_room — is there room for whatever one word lays down, with everything written out
// in front of it?  Clobbers X9, X10.
.equ WAIT_ROOM, 640
wait_room:
    ADR X9, code_limit
    LDR X9, [X9]
    ADD X10, X21, #WAIT_ROOM
    CMP X10, X9
    B.HI 1f
    RET
1:  BL wait_forget
    B code_full

// wait_flag — a comparison that waits is wanted as a flag after all.
// wait_flush — write out everything that waits.
// Both clobber X9-X11, X16, X17.
wait_flag:
    ADR X9, wait_compare
    LDR X9, [X9]
    CBNZ X9, 1f
    RET
1:  ADR X11, lay_flag
    B 3f
.global wait_flush
wait_flush:
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]              // wait_taken
    ORR X10, X10, X11
    ADR X11, wait_held
    LDR X11, [X11]
    ORR X10, X10, X11
    CBNZ X10, 2f
    STP XZR, XZR, [X9, #32]         // lay_cell_at and lay_result_at: a probe can be all
    RET                             //   there was
2:  ADR X11, wait_write
3:  STP X29, X30, [SP, #-16]!
    STP X0, X1, [SP, #-16]!
    STP X2, X3, [SP, #-16]!
    STP X4, X5, [SP, #-16]!
    STP X6, X7, [SP, #-16]!
    STP X8, X12, [SP, #-16]!
    STP X13, X14, [SP, #-16]!
    STP X15, XZR, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    BLR X11
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X15, X9, [SP], #16
    LDP X13, X14, [SP], #16
    LDP X8, X12, [SP], #16
    LDP X6, X7, [SP], #16
    LDP X4, X5, [SP], #16
    LDP X2, X3, [SP], #16
    LDP X0, X1, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// wait_pull — make the queue at least X2 items long, with items from the stack under it.
// Clobbers X9-X14.
wait_pull:
    ADR X9, wait_count
    LDR X10, [X9]
    CMP X10, X2
    B.HS 3f
    ADR X11, wait_items
    ADD X12, X11, X10, LSL #4       // the others move up
1:  CMP X12, X11
    B.EQ 2f
    LDP X13, X14, [X12, #-16]!
    STP X13, X14, [X12, #16]
    B 1b
2:  ADD X10, X10, #1
    STR X10, [X9]
    LDR X12, [X9, #16]              // wait_taken
    CMP X12, #0
    MOV X13, #WAIT_CELL
    MOV X14, #WAIT_TOP
    CSEL X13, X13, X14, NE
    STP X12, X13, [X11]
    ADD X12, X12, #1
    STR X12, [X9, #16]
    B wait_pull
3:  RET

// operands — X23 = where the oldest of the X2 newest items is, pulled if need be.
// Clobbers X9-X14.
operands:
    STP X2, X30, [SP, #-16]!
    BL wait_pull
    LDP X2, X30, [SP], #16
    ADR X9, wait_count
    LDR X9, [X9]
    SUB X9, X9, X2
    ADR X23, wait_items
    ADD X23, X23, X9, LSL #4
    RET

// wait_less — X2 items fewer.  Clobbers X9, X10.
wait_less:
    ADR X9, wait_count
    LDR X10, [X9]
    SUB X10, X10, X2
    STR X10, [X9]
    RET

// wait_write — the work of wait_flush. Each item goes to its place: the newest to X20, and
// the others to cells. What is in its place already is left alone. An item may be on its
// way to a cell that another is still to be read from, or to X20 while that is, so nothing
// is written that is still wanted. If that holds up all of them they go round in a circle:
// then what is still in cells goes to X12-X15, which frees those. No instruction here
// changes the flags, for a compare in front of it.
//
// If there are more items than there were, the first store moves X19, and it is the one to
// the lowest cell. If there are fewer, X19 moves in the last instruction that has to do with
// a cell (lay_shrink). So nothing is ever written below it.
//
// If the last instruction laid down worked out what is the top now, and nothing else, it is
// taken back, and laid down again at the end with X20 for its result. So is the load of a new
// top (probe_top).
//
// What >R took is pushed first (lay_held), while each item is still where it was.
//
// X23 = the items, X24 = how many, X25 = the cell that the oldest goes to: item n goes to
// X25-n. X5 = those that are still to go, a bit each. X6 = the instruction that was taken
// back, or 0. X26 = is the count of items (depth_step) good?
wait_write:
    STP X29, X30, [SP, #-16]!
    ADR X9, carry_on                // the block ends here, and it was not a whole loop. The
    STP XZR, XZR, [X9]              //   locals it had are pushed with the rest: this is laid
                                    //   down again (carry_locals)
    ADR X9, wait_compare
    LDR X9, [X9]
    CBZ X9, 1f
    BL lay_flag
1:  BL wait_room
    ADR X9, depth_at                // it stays good
    LDR X9, [X9]
    CMP X9, X21
    CSET X26, EQ

    ADR X9, wait_count              // there has to be a top, and what was the top has to
    LDR X10, [X9]                   //   have a place
    LDR X11, [X9, #16]
    MOV X2, #1
    CBZ X10, 2f
    CBNZ X11, 3f
    ADD X2, X10, #1
2:  BL wait_pull
3:  ADR X9, wait_count
    LDR X24, [X9]
    LDR X25, [X9, #16]
    SUB X25, X25, #1
    ADR X23, wait_items

    MOV X6, #0
    ADD X3, X23, X24, LSL #4
    SUB X3, X3, #16                 // the top
    BL cell_take_back
    ADR X9, lay_result_at
    LDP X10, X2, [X9]               // and lay_result_reg
    CMP X10, X21
    B.NE .Lww_share
    LDP X0, X1, [X3]
    CBNZ X0, .Lww_share
    MOV X10, #WAIT_REG
    ORR X10, X10, X2, LSL #WAIT_REG_AT
    CMP X1, X10
    B.NE .Lww_share
    CMP X2, #20
    B.EQ .Lww_share
    BL reg_kept
    B.NE .Lww_share
    BL reg_shared
    B.NE .Lww_share
    LDR W6, [X21, #-4]!
    MOV W9, #20
    BFI W6, W9, #0, #5
    ADR X9, wait_held
    LDR X8, [X9]
    BL lay_held
    MOV W9, #0x03E0                 // is it the load of a local? What was pushed just now is
    MOVK W9, #0xFFC0, LSL #16       //   on top of that
    AND W9, W6, W9
    LDR W10, local_get_tmpl
    CMP W9, W10
    B.NE .Lww_places
    ADD W6, W6, W8, LSL #11         // two cells each
    BL local_not_r
    B .Lww_places                   // it may read any of the registers: leave them as they are

    // What two items have to have worked out, the same for both, is done once.
.Lww_share:
    BL lay_held
    MOV X3, X23
    MOV X4, X24
4:  LDP X0, X1, [X3]
    TBNZ X1, #WAIT_CELL_BIT, 5f
    BL item_twin
    B.NE 5f
    TBZ X1, #WAIT_REG_BIT, 6f
    CBZ X0, 5f
    BL reg_alone                    // in place, or not at all
    B.NE 5f
    LSR X2, X1, #WAIT_REG_AT
    BL reg_kept
    B.NE 5f
    B 7f
6:  CBNZ X1, 8f
    MVN X10, X0                     // a number that one instruction makes is not worth it
    LSR X9, X0, #16
    LSR X10, X10, #16
    CMP X9, #0
    CCMP X10, #0, #4, NE
    B.EQ 5f
8:  BL regs_free
    CBZ X9, 5f
7:  BL item_reg
5:  ADD X3, X3, #16
    SUBS X4, X4, #1
    B.NE 4b

.Lww_places:
    MOV X5, #0
    MOV X4, #0
1:  ADD X3, X23, X4, LSL #4
    LDP X0, X1, [X3]
    ADD X9, X4, #1
    CMP X9, X24
    B.EQ 3f
    TBZ X1, #WAIT_CELL_BIT, 2f
    SUB X9, X25, X4
    CMP X0, X9
    B.EQ 4f                         // it is there
2:  MOV X9, #1
    LSL X9, X9, X4
    ORR X5, X5, X9
4:  ADD X4, X4, #1
    B 1b
3:  LSR X9, X1, #WAIT_REG_AT        // the top
    CMP X9, #20
    B.NE 5f
    TBNZ X1, #WAIT_CELL_BIT, 6f     // the cell that is in X20 as well
    CBZ X0, 6f
5:  MOV X9, #1
    LSL X9, X9, X4
    ORR X5, X5, X9
6:
    SUB X7, X24, X25
    SUBS X7, X7, #1                 // so many cells more
    B.LE .Lww_round
    SUB X4, X24, #2                 // to the lowest of them. Nothing is read from there
    ADD X3, X23, X4, LSL #4
    BL item_source
    NEG X9, X7, LSL #3
    AND X9, X9, #0x1FF
    LDR W10, lay_push_tmpl
    ORR W10, W10, W9, LSL #12
    ORR W10, W10, W2
    ADR X9, lay_cell_at
    STR X21, [X9]
    STR W10, [X21], #4
    ADR X9, lay_bias                // the cells are that much further now
    STR X7, [X9]
    MOV X9, #1
    LSL X9, X9, X4
    BIC X5, X5, X9

.Lww_round:
    CBZ X5, .Lww_done
    MOV X8, X5
    SUB X4, X24, #1                 // the top is not one of these
1:  SUBS X4, X4, #1
    B.LO 3f
    LSR X9, X5, X4
    TBZ X9, #0, 1b
    SUB X0, X25, X4
    BL cell_wanted
    B.NE 1b
    ADD X3, X23, X4, LSL #4
    BL item_source
    LDR W0, lay_put_tmpl
    ORR W0, W0, W2
    SUB X1, X25, X4
    BL lay_cell
    MOV X9, #1
    LSL X9, X9, X4
    BIC X5, X5, X9
    B 1b
3:  SUB X4, X24, #1
    LSR X9, X5, X4
    TBZ X9, #0, 5f
    BL top_wanted
    B.NE 5f
    MOV X9, #1
    LSL X9, X9, X4
    BIC X5, X5, X9
    CBNZ W6, 4f
    ADD X3, X23, X4, LSL #4
    MOV X2, #20
    BL item_to
    B .Lww_round
4:  STR W6, [X21], #4
    B .Lww_round
5:  CMP X5, X8
    B.NE .Lww_round
    // A circle, or more than one. Four at a time are enough: each has one at least
    MOV X4, X24
    MOV X7, #12
6:  CBZ X4, .Lww_round
    SUB X4, X4, #1
    LSR X9, X5, X4
    TBZ X9, #0, 6b
    ADD X3, X23, X4, LSL #4
    LDP X1, X9, [X3]
    CMP X9, #WAIT_CELL
    B.NE 6b
    ORR X9, X9, X7, LSL #WAIT_REG_AT
    STR X9, [X3, #8]
    LDR W0, lay_get_tmpl
    ORR W0, W0, W7
    BL lay_cell
    ADD X7, X7, #1
    CMP X7, #16
    B.NE 6b
    B .Lww_round

.Lww_done:
    ADD X0, X25, #1
    SUBS X0, X0, X24
    B.LE 1f
    BL lay_shrink                   // so many cells less
1:  BL wait_done
    CBZ X26, 2f
    DEPTH_MARK
2:  LDP X29, X30, [SP], #16
    RET
// wait_done — nothing waits, and there is no last instruction to change.  Changes X9.
wait_done:
    ADR X9, wait_count
    STR XZR, [X9]
    STP XZR, XZR, [X9, #16]
    STP XZR, XZR, [X9, #32]
    STR XZR, [X9, #64]              // lay_bias. lay_keep is for who set it
    RET

// lay_held — push the items that >R took, the oldest first, 16 bytes for each, as >R does.
//   STP X1, XZR, [SP, #-16]!  and what makes it in X9 first, if it is in no register
// Clobbers X0-X4, X9-X14.
lay_held:
    ADR X9, wait_held
    LDR X4, [X9]
    CBZ X4, 2f
    STP X29, X30, [SP, #-16]!
    ADR X3, wait_items
1:  SUB X3, X3, #16
    BL item_source
    BL rs_below
    LDR W9, lay_held_tmpl
    LDR W10, lay_back_tmpl
    CSEL W9, W9, W10, GE
    ORR W9, W9, W2
    STR W9, [X21], #4
    MOV X10, #1
    BL rs_step
    SUBS X4, X4, #1
    B.NE 1b
    ADR X9, wait_held
    STR XZR, [X9]
    LDP X29, X30, [SP], #16
2:  RET
lay_held_tmpl:
    STP X0, XZR, [SP, #-16]!
lay_back_tmpl:
    STR X0, [SP, #-16]!             // where the other half is not >R's (rs_below)

// cell_take_back — if the last instruction is the load of the item at X3, which is a cell, and
// the register has no other use, it is taken back: the item is in its cell and nowhere else.
// Clobbers X0-X2, X9-X12.
cell_take_back:
    LDP X0, X1, [X3]
    TBZ X1, #WAIT_CELL_BIT, 1f
    LSR X2, X1, #WAIT_REG_AT
    CBZ X2, 1f
    CMP X2, #20                     // that is where it is to be
    B.EQ 1f
    ADR X12, lay_cell_at
    LDR X9, [X12]
    ADD X9, X9, #4
    CMP X9, X21
    B.NE 1f
    LDR W9, [X21, #-4]
    LSR W10, W9, #22
    CMP W10, #(0xF9400000 >> 22)    // not an LDP
    B.NE 1f
    AND W9, W9, #31
    CMP W9, W2
    B.NE 1f
    STP X29, X30, [SP, #-16]!
    BL reg_kept
    B.NE 2f
    BL reg_shared
    B.NE 2f
    SUB X21, X21, #4
    STR XZR, [X12]
    MOV X9, #WAIT_CELL
    STR X9, [X3, #8]
2:  LDP X29, X30, [SP], #16
1:  RET

lay_get_tmpl:
    LDR X0, [X19]
lay_put_tmpl:
    STR X0, [X19]
lay_push_tmpl:
    STR X0, [X19, #0]!

// cell_wanted — NE if an item of those in X5, but not number X4, is still to be read
// from cell X0.  top_wanted — the same for X20.  Clobber X9-X12.
cell_wanted:
    MOV X9, #0
1:  CMP X9, X24
    B.EQ 3f                         // EQ
    LSR X10, X5, X9
    TBZ X10, #0, 2f
    CMP X9, X4
    B.EQ 2f
    ADD X11, X23, X9, LSL #4
    LDP X10, X11, [X11]
    CMP X11, #WAIT_CELL             // with nothing in bits 8-12
    CCMP X10, X0, #0, EQ
    B.EQ 4f
2:  ADD X9, X9, #1
    B 1b
top_wanted:
    MOV X9, #0
5:  CMP X9, X24
    B.EQ 3f
    LSR X10, X5, X9
    TBZ X10, #0, 6f
    CMP X9, X4
    B.EQ 6f
    ADD X11, X23, X9, LSL #4
    LDR X11, [X11, #8]
    LSR X11, X11, #WAIT_REG_AT
    CMP X11, #20
    B.EQ 4f
6:  ADD X9, X9, #1
    B 5b
4:  CMP SP, #0                      // NE
3:  RET

// ---------- Registers for items ----------
// regs_used — X9 = the registers that items are in, a bit each. X20 is one until the top
// has been taken, and so are those in lay_keep and those of a loop's addresses.
// Clobbers X10-X12, X14.
regs_used:
    ADR X10, wait_count
    LDR X14, [X10, #56]             // lay_keep
    LDR X12, [X10, #16]             // wait_taken
    CBNZ X12, 1f
    ORR X14, X14, #(1 << 20)
1:  ADR X9, carry_addr_mask
    LDR X9, [X9]
    ORR X14, X14, X9
    ITEMS_ALL
2:  CBZ X9, 3f
    SUB X9, X9, #1
    LDR X12, [X10, #8]
    ADD X10, X10, #16
    LSR X12, X12, #WAIT_REG_AT      // 0 if it is in none
    MOV X11, #1
    LSL X12, X11, X12
    ORR X14, X14, X12
    B 2b
3:  MOV X9, X14
    RET

// reg_kept — NE if register X2 is one of those in lay_keep.  Changes X9.
reg_kept:
    ADR X9, lay_keep
    LDR X9, [X9]
    LSR X9, X9, X2
    TST X9, #1
    RET

// regs_free — X9 = those of X1-X8 that no item is in.  Clobbers X10-X12, X14.
regs_free:
    STP X29, X30, [SP, #-16]!
    BL regs_used
    MOV X10, #ITEM_REGS
    BIC X9, X10, X9
    LDP X29, X30, [SP], #16
    RET

// reg_new — X2 = a register that no item is in: X20 if it can be, since what is worked out
// last is mostly the top. There is one: wait_ready saw to that.  Clobbers X9-X12, X14.
reg_new:
    STP X29, X30, [SP, #-16]!
    BL regs_used
    MOV X2, #20
    TBZ X9, #20, 1f
    MOV X10, #ITEM_REGS
    BIC X9, X10, X9
    RBIT X9, X9
    CLZ X2, X9
1:  LDP X29, X30, [SP], #16
    RET

// reg_result — reg_new for what a word works out. If a `to` is next, for a local that is in a
// register all through the loop, that is the one the local has at the head of it (carry_to). If
// that is in use still, or the local has none yet, it is one that has no other owner there, so
// that nothing has to make way at the end of the round.  Clobbers X9-X14.
reg_result:
    ADR X9, carry_to
    LDR X9, [X9]
    CBZ X9, reg_new
    STP X29, X30, [SP, #-16]!
    LDRB W2, [X9]
    BL regs_used
    CBZ X2, 1f
    LSR X10, X9, X2
    TBZ X10, #0, 2f
1:  MOV X14, X9
    BL carry_owned
    ORR X9, X13, X14
    MOV X10, #ITEM_REGS
    BICS X9, X10, X9
    B.EQ 3f
    RBIT X9, X9
    CLZ X2, X9
2:  LDP X29, X30, [SP], #16
    RET
3:  LDP X29, X30, [SP], #16
    B reg_new

// wait_ready — room in the queue for what a word adds, and registers for what it works out:
// three, for operands that are in cells or have something to be added, and for the
// result. If not, everything is written out, as it is if very much has come off the
// stack.  Clobbers X9-X12, X14.
wait_ready:
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]
    CMP X11, #MAX_TAKEN
    B.HI wait_flush
    CMP X10, #MAX_WAITING
    B.HS wait_flush
    ADR X11, wait_held
    LDR X11, [X11]
    ADD X10, X10, X11
    ADR X11, carry_addrs
    LDR X11, [X11]
    ADD X10, X10, X11
    CMP X10, #6                     // fewer leave three
    B.LO 1f
    STP X29, X30, [SP, #-16]!
    BL regs_free
    LDP X29, X30, [SP], #16
    SUB X10, X9, #1                 // without the lowest, twice
    AND X9, X9, X10
    SUB X10, X9, #1
    ANDS X9, X9, X10
    B.EQ wait_flush
1:  RET

// reg_shared — NE if an item other than the one at X3 is in register X2.
// Clobbers X9-X11.
reg_shared:
    ITEMS_ALL
1:  CBZ X9, 3f
    SUB X9, X9, #1
    CMP X10, X3
    B.EQ 2f
    LDR X11, [X10, #8]
    CMP X2, X11, LSR #WAIT_REG_AT
    B.EQ 4f
2:  ADD X10, X10, #16
    B 1b
3:  CMP X9, X9                      // EQ
    RET
4:  CMP SP, #0                      // NE
    RET

// item_twin — EQ if another item is the same as the one at X3, which is X0, X1.
// Clobbers X9-X12.
item_twin:
    ITEMS_ALL
1:  CBZ X9, 4b                      // NE
    SUB X9, X9, #1
    CMP X10, X3
    B.EQ 2f
    LDP X11, X12, [X10]
    CMP X11, X0
    CCMP X12, X1, #0, EQ
    B.EQ 3b
2:  ADD X10, X10, #16
    B 1b

// reg_alone — EQ if every item that is in the same register as the item X0, X1 is the same
// as that: it may be changed in place.  Clobbers X9-X13.
reg_alone:
    ITEMS_ALL
    LSR X13, X1, #WAIT_REG_AT
1:  CBZ X9, 3b                      // EQ
    SUB X9, X9, #1
    LDP X11, X12, [X10], #16
    CMP X13, X12, LSR #WAIT_REG_AT
    B.NE 1b
    CMP X11, X0
    CCMP X12, X1, #0, EQ
    B.EQ 1b
    RET

// item_in — the item at X3 is what is in register X2.  Clobbers X9.
item_in:
    MOV X9, #WAIT_REG
    ORR X9, X9, X2, LSL #WAIT_REG_AT
    STP XZR, X9, [X3]
    RET

// item_reg — have the item at X3 in a register, X2, with all that is to be added to it.
// Others may be in it as well: every item that is the same goes there with it. What has
// something to be added is changed in place if nothing else is in its register.
item_reg:
    LDP X0, X1, [X3]
    LSR X2, X1, #WAIT_REG_AT
    TBNZ X1, #WAIT_CELL_BIT, 3f
    TBZ X1, #WAIT_REG_BIT, 2f
    CBZ X0, 9f
    STP X29, X30, [SP, #-16]!
    STP X2, X3, [SP, #-16]!
    BL reg_alone
    B.EQ 1f
    BL reg_new
1:  LDR X13, [SP]
    MOV X14, X2
    BL lay_add                      // keeps X0, X1
    LDP X2, X3, [SP], #16
    MOV X2, X14
    B 5f
2:  STP X29, X30, [SP, #-16]!
    BL reg_new
    STP X0, X1, [SP, #-16]!
    BL lay_value                    // keeps X2
    LDP X0, X1, [SP], #16
5:  MOV X13, #WAIT_REG
    MOV X14, #0
    B 6f
3:  CBNZ X2, 9f
    STP X29, X30, [SP, #-16]!
    BL reg_new
    STP X0, X1, [SP, #-16]!
    BL carry_read                   // keeps X0
    MOV X1, X0
    LDR W0, lay_get_tmpl
    ORR W0, W0, W2
    BL lay_cell                     // keeps X2
    LDP X0, X1, [SP], #16
    MOV X13, #WAIT_CELL             // it is still the cell, too
    MOV X14, X0
6:  ORR X13, X13, X2, LSL #WAIT_REG_AT
    ITEMS_ALL
7:  CBZ X9, 8f
    SUB X9, X9, #1
    LDP X11, X12, [X10], #16
    CMP X11, X0
    CCMP X12, X1, #0, EQ
    B.NE 7b
    STP X14, X13, [X10, #-16]
    B 7b
8:  LDP X29, X30, [SP], #16
9:  RET

// item_rm — X2 = a register that has the item at X3, for an operand. A 0 is XZR. What is in
// no register and in no cell goes to X4, unless another item is the same: then it is worked
// out for both.  item_rn is the same without XZR, which some instructions take for SP.
item_rm:
    LDP X0, X1, [X3]
    ORR X9, X0, X1
    MOV X2, #31
    CBZ X9, 1f
item_rn:
    LDP X0, X1, [X3]
    TST X1, #WAIT_REG + WAIT_CELL
    B.NE item_reg
    STP X29, X30, [SP, #-16]!
    TBZ X1, #WAIT_INDEX_BIT, 2f
    BL item_twin
    B.NE 2f
    LDP X29, X30, [SP], #16
    B item_reg
2:  CMP X1, #WAIT_ADDRESS
    B.NE 3f
    MOV X9, #2
    BL carry_address
    B.NE 4f
    MOV X2, X11
    B 5f
4:  MOV X2, X4
    BL lay_address_new
    B 5f
3:  MOV X2, X4
    BL lay_value
5:  LDP X29, X30, [SP], #16
1:  RET

// item_to — the item at X3 to register X2, whatever it is. Nothing if it is there.
// item_source — X2 = a register that has it: the one it is in, XZR for a 0, or X9.
// item_source_in — the same with register X14 for X9.
// These are for the writing out and for {: , and take no register for it.
item_source:
    MOV X14, #9
item_source_in:
    LDP X0, X1, [X3]
    MOV X2, #31
    ORR X9, X0, X1
    CBZ X9, 1b
    LSR X2, X1, #WAIT_REG_AT
    TBNZ X1, #WAIT_CELL_BIT, 1f
    TBZ X1, #WAIT_REG_BIT, 2f
    CBZ X0, 3f
    B 2f
1:  CBNZ X2, 3f
2:  MOV X2, X14
item_to:
    LDP X0, X1, [X3]
    LSR X13, X1, #WAIT_REG_AT
    TBNZ X1, #WAIT_CELL_BIT, 4f
    TBZ X1, #WAIT_REG_BIT, lay_value
    CBNZ X0, lay_add
5:  CMP X13, X2
    B.EQ 3f
    LDR W9, lay_mov_tmpl
    ORR W9, W9, W13, LSL #16
    ORR W9, W9, W2
    STR W9, [X21], #4
3:  RET
4:  CBNZ X13, 5b
    MOV X1, X0
    LDR W0, lay_get_tmpl
    ORR W0, W0, W2
    B lay_cell
lay_mov_tmpl:
    MOV X0, X0

// ---------- Laying down an instruction ----------
// lay_add — register X2 = register X13 and the number X0, which fits.  Clobbers X9-X11.
lay_add:
    STP X29, X30, [SP, #-16]!
    MOV X9, X0
    BL lay_imm12
    ADR X11, lay_add_tmpl
    LDR W11, [X11, X10]
    ORR W11, W11, W9
    ORR W11, W11, W13, LSL #5
    ORR W11, W11, W2
    STR W11, [X21], #4
    LDP X29, X30, [SP], #16
    RET

// lay_result — the instruction W0, whose result, in bits 0-4, is to go to register X2. The
// writing out may take it back. lay_noted: it has been laid down.  Clobber X9.
lay_result:
    ORR W0, W0, W2
    STR W0, [X21], #4
lay_noted:
    ADR X9, lay_result_at
    STP X21, X2, [X9]               // and lay_result_reg
    RET

// lay_over — the instruction W5, on the item or the two at X23, which its result replaces.
// X6 = how many they are.
lay_over:
    STP X29, X30, [SP, #-16]!
    MOV X2, X6
    BL wait_less
    BL reg_result                   // it can be one that they were in
    MOV W0, W5
    BL lay_result
    MOV X3, X23
    BL item_in
    MOV X2, #-1
    BL wait_less
    LDP X29, X30, [SP], #16
    RET

// lay_cell — the load or the store W0, one of a whole register at [X19], for the stack cell
// X1, counted as WAIT_CELL does. If the instruction in front of it is the same for the cell
// beside that, the two become one, but a probe stays by itself: LDP is not to have XZR
// twice, and a probe is easier to see.  Clobbers X0, X1, X9-X13.
lay_cell:
    ADR X9, lay_bias
    LDR X9, [X9]
    ADD X1, X1, X9
    SUB X1, X1, #1                  // in cells from X19
    ADR X13, lay_cell_at
    LDR X10, [X13]
    ADD X9, X10, #4
    CMP X9, X21
    B.NE 3f
    LDR W10, [X10]                  // the one in front
    MOV W9, #0x03E0                 // but for the offset and the register
    MOVK W9, #0xFFC0, LSL #16
    AND W12, W10, W9
    AND W9, W0, W9
    CMP W12, W9
    B.NE 2f
    TBZ W0, #22, 1f                 // two loads:
    AND W9, W10, #31
    CMP W9, #31
    B.EQ 3f
    AND W12, W0, #31
    CMP W12, #31
    B.EQ 3f
    CMP W12, W9
    B.EQ 3f
1:  UBFX W9, W10, #10, #12
    CMP X1, #63
    B.HI 3f
    SUB W12, W1, W9
    CMP W12, #1
    B.EQ 4f
    CMN W12, #1
    B.NE 3f
    MOV W12, W10                    // the new one is below that
    MOV W10, W0
    MOV W0, W12
    MOV W9, W1
4:  LDR W12, lay_pair_tmpl          // STP, or with bit 22 LDP
    AND W11, W0, #(1 << 22)
    ORR W12, W12, W11
    ORR W12, W12, W9, LSL #15
    BFI W12, W10, #0, #5
    BFI W12, W0, #10, #5
    STR W12, [X21, #-4]
    RET
2:  MOV W9, #0x0FE0                 // a store that moved X19?
    MOVK W9, #0xFFE0, LSL #16
    AND W12, W10, W9
    LDR W9, lay_push_tmpl
    CMP W12, W9
    B.NE 3f
    TBNZ W0, #22, 3f
    CMP X1, #1
    B.NE 3f
    LDR W12, lay_pushes_tmpl
    UBFX W9, W10, #15, #6           // the offset in cells, and it is a negative one
    ORR W9, W9, #0x40
    ORR W12, W12, W9, LSL #15
    BFI W12, W10, #0, #5
    BFI W12, W0, #10, #5
    STR W12, [X21, #-4]
    RET
3:  ORR W0, W0, W1, LSL #10
    STR X21, [X13]
    STR W0, [X21], #4
    RET
lay_pair_tmpl:
    STP X0, X0, [X19]
lay_pushes_tmpl:
    STP X0, X0, [X19, #0]!

// lay_shrink — X0 cells come off the stack. The last instruction that had to do with a cell
// moves X19, if it has a form for that:
//   LDR X1, [X19]          LDR X1, [X19], #n
//   LDR X1, [X19, #n]      LDR X1, [X19, #n]!       and so with STR, LDP, STP and a probe
//   LDR X1, [X19, #8]      LDP XZR, X1, [X19], #n
// or else ADD X19, X19, #n.  Clobbers X9-X13.
lay_shrink:
    ADR X9, lay_cell_at
    LDR X9, [X9]
    CBZ X9, 9f
    CMP X0, #31                     // what LDR can hold is 255 bytes
    B.HI 9f
    LDR W10, [X9]
    LSR W12, W10, #22
    CMP W12, #(0xF9400000 >> 22)
    B.EQ 1f
    CMP W12, #(0xF9000000 >> 22)
    B.EQ 2f
    CMP W12, #(0xA9400000 >> 22)
    B.EQ 4f
    CMP W12, #(0xA9000000 >> 22)
    B.EQ 5f
    B 9f
1:  UBFX W11, W10, #10, #12         // LDR
    LDR W12, shrink_post_tmpl
    CBZ W11, 3f
    LDR W12, shrink_pre_tmpl
    CMP W11, W0
    B.EQ 3f
    CMP W11, #1
    B.NE 9f
    AND W11, W10, #31
    CMP W11, #31
    B.EQ 9f
    LDR W12, shrink_second_tmpl
    ORR W12, W12, W11, LSL #10
    ORR W12, W12, W0, LSL #15
    STR W12, [X9]
    RET
2:  UBFX W11, W10, #10, #12         // STR
    LDR W12, shrink_store_tmpl
    CMP W11, W0
    B.NE 9f
3:  ORR W12, W12, W0, LSL #15       // in bytes, from bit 12 on
    BFI W12, W10, #0, #5
    STR W12, [X9]
    RET
4:  UBFX W11, W10, #15, #7          // LDP
    LDR W12, shrink_pairs_tmpl
    CBZ W11, 6f
    LDR W12, shrink_pair_tmpl
    CMP W11, W0
    B.NE 9f
    B 6f
5:  UBFX W11, W10, #15, #7          // STP
    LDR W12, lay_pushes_tmpl
    CMP W11, W0
    B.NE 9f
6:  ORR W12, W12, W0, LSL #15
    BFI W12, W10, #0, #5
    AND W10, W10, #(31 << 10)
    ORR W12, W12, W10
    STR W12, [X9]
    RET
9:  LDR W12, shrink_tmpl
    ORR W12, W12, W0, LSL #13       // in bytes, from bit 10 on
    STR W12, [X21], #4
    RET
shrink_tmpl:
    ADD X19, X19, #0
shrink_post_tmpl:
    LDR X0, [X19], #0
shrink_pre_tmpl:
    LDR X0, [X19, #0]!
shrink_store_tmpl:
    STR X0, [X19, #0]!
shrink_second_tmpl:
    LDP XZR, X0, [X19], #0
shrink_pairs_tmpl:
    .word 0xA8C00260                // LDP X0, X0, [X19], #0, which the assembler refuses
shrink_pair_tmpl:
    .word 0xA9C00260                // LDP X0, X0, [X19, #0]!

// lay_probe — read the cell that is there only if there are X0 items, for the fault. With
// the items that wait, and those that came off, that is not cell X0.
//   LDR XZR, [X19, #n]
lay_probe:
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]
    ADD X1, X0, X11
    SUBS X1, X1, X10
    B.LE 1f                         // it is not known, and they are there
    LDR W0, lay_get_tmpl
    ORR W0, W0, #31
    B lay_cell
1:  RET

// lay_off — the load or store W4 at the address in register X5 and the offset X6, in bytes.
// EQ, or NE and nothing laid down if it cannot hold that offset: 0 to 4095 times the size of
// what it moves, or -256 to 255.  Clobbers X4, X9-X11.
lay_off:
    BFI W4, W5, #5, #5
    LSR W9, W4, #30                 // log2 of the size
    LSR X10, X6, X9
    LSL X11, X10, X9
    CMP X11, X6
    B.NE 1f
    CMP X10, #0xFFF
    B.HI 1f
    ORR W4, W4, W10, LSL #10
    B 2f
1:  ADD X9, X6, #256
    CMP X9, #512
    B.HS 3f
    AND W9, W6, #0x1FF
    ORR W4, W4, W9, LSL #12
    AND W4, W4, #~(1 << 24)
2:  STR W4, [X21], #4
    CMP X9, X9
    RET
3:  CMP SP, #0                      // NE
    RET

// lay_mem — the load or store W4 at the address that the item X0, X1 is, which is not in a
// cell only. What it takes to make the address is in X10 and X11.
// Clobbers X4-X6 as well.
lay_mem:
    TST X1, #WAIT_REG + WAIT_CELL
    B.NE 1f
    MOV X2, X1
    MOV W1, W4
    B lay_at_item
1:  STP X29, X30, [SP, #-16]!
    LSR X5, X1, #WAIT_REG_AT
    MOV X6, X0
    TBZ X1, #WAIT_CELL_BIT, 2f
    MOV X6, #0
2:  STP X4, X5, [SP, #-16]!
    BL lay_off
    LDP X4, X13, [SP], #16
    B.EQ 3f
    MOV X2, #10                     // it has room for no such offset
    BL lay_add
    MOV X5, #10
    MOV X6, #0
    BL lay_off
3:  LDP X29, X30, [SP], #16
    RET

// lay_base — X5 = a register and X6 = an offset in bytes that together are the address that
// the item at X3 is, for what needs it twice, or for LDP and STP. X4 = 0 for those: the offset
// is a multiple of 8 from -512 to 504 then. Else it is one for a single cell. X11 may be
// used.  Clobbers X4 as well.
lay_base:
    STP X29, X30, [SP, #-16]!
    LDP X0, X1, [X3]
    TBNZ X1, #WAIT_CELL_BIT, 3f
    TBZ X1, #WAIT_REG_BIT, 1f
    MOV X6, X0
    LSR X5, X1, #WAIT_REG_AT
    BL base_fits
    B.EQ 9f
    MOV X13, X5
    MOV X2, #11
    BL lay_add
    B 4f
1:  TBZ X1, #WAIT_INDEX_BIT, 6f
    BL item_twin
    B.EQ 3f
    TBNZ X1, #0, 2f                 // WAIT_ADDRESS
    MOV X6, X0
    BL base_fits
    B.NE 2f
    STP X23, X24, [SP, #-16]!
    UBFX X24, X1, #WAIT_SCALE_AT, #2
    MOV X2, #11
    BL lay_index
    LDP X23, X24, [SP], #16
    MOV X5, #11
    B 9f
2:  MOV X2, #11
    BL lay_where
    B 4f
3:  BL item_reg
    MOV X5, X2
    MOV X6, #0
    B 9f
6:  MOV X9, #1                      // is it in a register for the loop?
    TST X0, #7
    CCMP X4, #0, #4, EQ
    CINC X9, X9, EQ
    BL carry_address
    B.NE 5f
    MOV X5, X11
    MOV X6, #0
    B 9f
5:  MOV X2, #11
    CBZ X4, 7f                      // how long this is does not depend on where it is
    TST X0, #7
    B.NE 7f
    BL lay_page
    B.NE 7f
    AND X6, X0, #0xFFF
    MOV X5, #11
    B 9f
7:  BL lay_address_new
4:  MOV X5, #11
    MOV X6, #0
9:  LDP X29, X30, [SP], #16
    RET
base_fits:                          // EQ if X6 does, for X4.  Clobbers X9
    TST X6, #7
    B.NE 2f
    CBZ X4, 1f
    LSR X9, X6, #15
    CBNZ X9, 2f
    B 3f
1:  ADD X9, X6, #512
    CMP X9, #1024
    B.HS 2f
3:  CMP X9, X9
    RET
2:  CMP SP, #0
    RET

// An address takes two instructions. ADRP puts the address of its 4 KB page in a
// register, anywhere within 4 GB of the code, and the next instruction adds the
// low 12 bits. The regions are close enough by far. An address that a program
// worked out for itself may be anywhere, and is then built like a number.
//
// lay_value — put X0, of type X1, in the register numbered X2. An address is an
// ADRP and an ADD, a number moves, 1 to 4 of them, and an index the sum (lay_sum).
// Clobbers X0, X9-X11.
lay_value:
    CBZ X1, lay_number
    // fall through

// lay_where — the same for what is used as an address: a number counts as one.
lay_where:
    TBZ X1, #WAIT_INDEX_BIT, lay_address
    // fall through

// lay_sum — the same for an index: X0 is the offset. 1 to 6 instructions, and they use no
// other register.
//   ADD X10, X27, X28 ; LSL X10, X10, #3 ; ADD X10, X10, #offset
// each as needed, or if the offset is an address or does not fit an ADD:
//   the offset in X10 ; ADD X10, X10, X27, LSL #3 ; ADD X10, X10, X28, LSL #3
lay_sum:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    UBFX X24, X1, #WAIT_SCALE_AT, #2
    ORR X23, X2, X2, LSL #5         // Rd and Rn
    TBNZ X1, #0, 1f                 // WAIT_ADDRESS
    MOV X9, X0
    BL lay_imm12
    B.NE 1f
    STP X9, X10, [SP, #-16]!
    BL lay_index
    LDP X9, X10, [SP], #16
    CBZ X0, 2f
    ADR X11, lay_add_tmpl
    LDR W11, [X11, X10]
    ORR W11, W11, W9
    ORR W11, W11, W23
    STR W11, [X21], #4
    B 2f
1:  TBZ X1, #0, 3f
    MOV X9, #2
    BL carry_address
    B.NE 3f
    BFI W23, W11, #5, #5            // Rn of the first, and nothing to make
    B 4f
3:  BL lay_offset
4:  LDR W9, lay_add27_tmpl
    ORR W9, W9, W23
    BFI W23, W23, #5, #5            // Rn of the second is Rd
    ORR W9, W9, W24, LSL #10
    LDR W10, lay_add28_tmpl
    ORR W10, W10, W23
    ORR W10, W10, W24, LSL #10
    STP W9, W10, [X21], #8
2:  LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
lay_add_tmpl:
    ADD X0, X0, #0
    SUB X0, X0, #0
lay_add27_tmpl:
    ADD X0, X0, X27
lay_add28_tmpl:
    ADD X0, X0, X28

// lay_index — the index of the loop times 2 to the X24, in the register numbered X2.
// 1 or 2 instructions.  Clobbers X9-X11.
lay_index:
    LDR W11, lay_index_tmpl
    ORR W11, W11, W2                // Rd
    STR W11, [X21], #4
    CBZ X24, 1f
    LDR W11, lay_shift_tmpl
    ORR W11, W11, W2
    ORR W11, W11, W2, LSL #5
    MOV W9, #64                     // LSL #n is UBFM #64-n, #63-n
    SUB W9, W9, W24
    ORR W11, W11, W9, LSL #16
    SUB W9, W9, #1
    ORR W11, W11, W9, LSL #10
    STR W11, [X21], #4
1:  RET
lay_index_tmpl:
    ADD X0, X27, X28
lay_shift_tmpl:
    UBFM X0, X0, #0, #0

// lay_offset — the offset X0 of an index of type X1, in the register numbered X2.
lay_offset:
    TBZ X1, #0, lay_number
    // fall through

// lay_address — the same for an address of any kind. A loop may have it in a register
// (carry_address), and then it is a MOV. Otherwise it is always two
// instructions if the ADRP reaches, so that how much room a definition takes does
// not depend on where it is.
lay_address:
    STP X29, X30, [SP, #-16]!
    MOV X9, #2
    BL carry_address
    LDP X29, X30, [SP], #16
    B.NE lay_address_new
    LDR W9, lay_mov_tmpl            // a loop has it in register X11
    ORR W9, W9, W11, LSL #16
    ORR W9, W9, W2
    STR W9, [X21], #4
    RET
lay_address_new:                    // without a look at carry_address
    STP X29, X30, [SP, #-16]!
    BL lay_page
    LDP X29, X30, [SP], #16
    B.NE lay_number
    AND X9, X0, #0xFFF
    LDR W11, lay_low_tmpl
    ORR W11, W11, W9, LSL #10
    ORR W11, W11, W2, LSL #5        // Rn
    ORR W11, W11, W2                // Rd
    STR W11, [X21], #4
    RET
lay_low_tmpl:
    ADD X0, X0, #0

// lay_page — the ADRP of the address X0 into the register numbered X2. Returns
// EQ, or NE and nothing laid if it does not reach.  Clobbers X9-X11.
lay_page:
    ASR X9, X0, #12
    SUB X9, X9, X21, ASR #12        // from this page to that one
    ASR X10, X9, #20                // within 2^20 pages either way?
    CMP X10, X9, ASR #63
    B.NE 1f
    AND X10, X9, #3                 // immlo, bits 30:29
    UBFX X9, X9, #2, #19            // immhi, bits 23:5
    LDR W11, lay_page_tmpl
    ORR W11, W11, W10, LSL #29
    ORR W11, W11, W9, LSL #5
    ORR W11, W11, W2                // Rd
    STR W11, [X21], #4
1:  RET
lay_page_tmpl:
    .word 0x90000000                // ADRP X0, with no distance

// lay_imm12 — does the number X9 fit an add or a subtract? The immediate is 12 bits, or 12
// bits times 4096, either sign. Returns EQ if it does, with X9 = the field for it, and
// X10 = 0, or 4 if it is the opposite instruction that is wanted.  Clobbers X11.
lay_imm12:
    MOV X10, XZR
    TBZ X9, #63, 1f
    NEG X9, X9
    MOV X10, #4
1:  LSR X11, X9, #12
    CBZ X11, 2f
    TST X9, #0xFFF
    B.NE 3f
    CMP X11, #0xFFF
    B.HI 3f
    MOV X9, X11
    ORR X9, X9, #(1 << 12)          // LSL #12
2:  LSL X9, X9, #10
    CMP X9, X9
3:  RET

// lay_at — a load or a store at the address X0. W1 = the instruction, which goes
// through X10 with no offset. The offset it can hold is counted in what it loads
// or stores, so the low bits of an address fit if that divides them.
//   ADRP X10, address ; LDR X9, [X10, #low]                                  2
//   ADRP X10, address ; ADD X10, X10, #low ; LDR X9, [X10]      unaligned    3
// and up to 5 with the address as a number.  Clobbers X0-X2, X9-X11.
lay_at:
    STP X29, X30, [SP, #-16]!
    LSR W9, W1, #30                 // log2 of the size
    MOV X10, #1
    LSL X10, X10, X9
    SUB X10, X10, #1
    TST X0, X10
    CSET X9, NE                     // unaligned
    MOV X2, X9
    ADD X9, X9, #1
    BL carry_address
    B.EQ 3f
    CMP X2, #0
    MOV X2, #10
    B.NE 1f
    BL lay_page
    B.NE 1f                         // out of reach: lay_address finds the same
    AND X9, X0, #0xFFF
    LSR W10, W1, #30
    LSR X9, X9, X10
    ORR W1, W1, W9, LSL #10
    B 2f
3:  BFI W1, W11, #5, #5             // a loop has it in this register
    B 2f
1:  BL lay_address_new
2:  STR W1, [X21], #4
    LDP X29, X30, [SP], #16
    RET

// lay_at_item — lay_at for the item X0 of type X2. For an index, whichever is the first
// that will do:
//   LDR X9, [X27, X28]                                          no scale and no offset
//   ADD X10, X27, X28 ; LDR X9, [X10, #offset]                  with an LSL for a scale
//   ADD X11, X27, X28 ; the offset in X10 ; LDR X9, [X10, X11, LSL #3]
//                                         no scale, or the size of what is moved
//   the sum in X10 (lay_sum) ; LDR X9, [X10]
// The third is not used if there is no scale and the offset fits an ADD: the last is no
// longer then.  1 to 7 instructions.  Clobbers X0-X2, X9-X11.
lay_at_item:
    TBZ X2, #WAIT_INDEX_BIT, lay_at
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV W23, W1                     // the instruction
    UBFX X24, X2, #WAIT_SCALE_AT, #2
    MOV X1, X2
    MOV X2, #10
    TBNZ X1, #0, 4f                 // WAIT_ADDRESS
    CBNZ X0, 1f
    CBNZ X24, 2f
    LDR W9, kt_fetch                // these two differ in where, and in nothing else
    LDR W10, kt_index
    B 6f
1:  LSR W9, W23, #30                // log2 of the size
    LSR X10, X0, X9
    LSL X11, X10, X9
    CMP X11, X0
    B.NE 3f                         // it is no multiple of that
    CMP X10, #0xFFF
    B.HI 3f
    ORR W23, W23, W10, LSL #10
2:  BL lay_index
    B 7f
3:  ADD X9, X0, #256                // LDUR and STUR: 9 bits, signed, of bytes
    CMP X9, #512
    B.HS 4f
    AND W9, W0, #0x1FF
    ORR W23, W23, W9, LSL #12
    AND W23, W23, #~(1 << 24)
    B 2b
4:  CBZ X24, 5f
    LSR W9, W23, #30
    CMP X24, X9
    B.EQ 8f
9:  BL lay_sum
    B 7f
5:  TBNZ X1, #0, 8f
    MOV X9, X0
    BL lay_imm12
    B.EQ 9b
8:  STP X24, X2, [SP, #-16]!
    MOV X24, XZR
    MOV X2, #11
    BL lay_index
    LDP X24, X2, [SP], #16
    TBZ X1, #0, 2f
    MOV X9, #2
    BL carry_address
    B.NE 2f
    BFI W23, W11, #5, #5            // a loop has the offset in this register
    B 3f
2:  BL lay_offset
3:  CBZ X24, 1f
    ORR W23, W23, #(1 << 12)        // LSL by the size
1:  LDR W9, kt_fetch
    LDR W10, kt_indexed
6:  EOR W9, W9, W10
    EOR W23, W23, W9
7:  STR W23, [X21], #4
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- copy_word (internal) ----------
// Compile a reference to a primitive as a copy of the primitive: X0 = xt, X2 =
// from its header, how many bytes of it there are before its RET, or 0 if it may
// not be copied; and in bits 16-31 what it needs and leaves (DEFWORD). Its probe is
// left out if the items are known to be there (depth_step). The instructions come
// from the routine itself, so the two cannot differ. `;` flushes the I-cache over
// them with the rest of the definition.
// If it is not copied it is a call, and copy_word goes by X12 as compile_plain_ref
// does.
// Clobbers X0, X9, X10, X16, X17.
copy_word:
    STP X29, X30, [SP, #-16]!
    BL rs_count
    LDP X29, X30, [SP], #16
    AND X9, X2, #0xFF
    SUB X9, X9, #1                  // 0 is over the limit too
    CMP X9, #COPY_MAX
    B.HS .Lcpr_call
    CHECK_CODE COPY_MAX
    STP X29, X30, [SP, #-16]!
    UBFX X16, X2, #16, #4           // need
    UBFX X17, X2, #20, #4
    SUB X17, X17, #8                // net
    BL depth_step                   // nothing up to the B.LO changes its answer
    LDP X29, X30, [SP], #16
    AND X10, X2, #0xFF
    B.LO 1f
    UBFX X9, X2, #24, #4            // a probe at the start
    ADD X0, X0, X9
    SUB X10, X10, X9
1:  LDR W9, [X0], #4
    STR W9, [X21], #4
    SUBS X10, X10, #4
    B.NE 1b
    DEPTH_MARK
    RET

// ---------- depth_step (internal) ----------
// How many items the code laid down so far is known to have on the stack. It could
// not have come this far with fewer, so the next instructions need no probe for
// them: `1+ 1+` probes once. depth_known is that number, and it holds only where the
// code pointer is depth_at. Code from an emitter that knows nothing of this moves the
// code pointer on, and that alone ends it: a call, a jump, a return. What ends it
// with no code laid down has to say so, by clearing depth_at: a place a branch lands
// (TAIL_FLOW), and anywhere a program's own code has run.
//
// An emitter calls this in front of what it lays down (DEPTH), and DEPTH_MARK after.
// In: X16 = how many items that needs, X17 = how many more it leaves. It has to
//     fault with fewer, by a probe or by a load it cannot do without.
// Returns the flags of comparing what was known with X16: `B.LO` is taken if the
// probe is needed.  Clobbers X16.
depth_step:
    STP X9, X10, [SP, #-16]!
    ADR X9, depth_at
    LDR X10, [X9]
    CMP X10, X21
    STR XZR, [X9]                   // until DEPTH_MARK
    B.EQ 1f
    ADR X10, lay_local_at           // what holds for the count holds for this (local_put)
    STR XZR, [X10]
1:  LDR X10, [X9, #-CELL]           // depth_known
    CSEL X10, X10, XZR, EQ
    CMP X10, X16
    CSEL X16, X10, X16, HS          // it has them, or it has faulted
    ADD X16, X16, X17
    STR X16, [X9, #-CELL]
    LDP X9, X10, [SP], #16
    RET

// ---------- known_word (internal) ----------
// A reference to a primitive. One that is a pure function of its inputs, all of
// them known, runs now, and its results wait in their place. One with a K_ code takes its
// operands from the items that wait, and what it leaves waits (model_word). Anything else has
// everything written out first, and then is a copy of the primitive if it is marked COPY,
// or a call.
// In: X0 = xt, X1 = header, X12 as for compile_plain_ref.
known_word:
    STP X29, X30, [SP, #-16]!
    BL carry_note
    BL lay_known_word
    ADR X9, carry_at
    STR X21, [X9]
    LDP X29, X30, [SP], #16
    RET
lay_known_word:
    ADR X9, wait_compare
    LDR X10, [X9]
    CMP X10, #K_QDUP
    B.NE 1f
    ADRP X10, dict_zero_equal
    ADD X10, X10, :lo12:dict_zero_equal
    CMP X10, X1
    B.NE 1f
    MOV X10, #K_QDUP_ZEQ
    STR X10, [X9]
    RET
1:  STP X29, X30, [SP, #-16]!
    BL wait_flag                    // keeps X0, X1 and X12
    MOV X10, X1
    BL meta_from_entry              // clobbers X11
    LDRB W13, [X10, #4]             // the K_ code
    LDRB W14, [X10, #5]             // how many inputs
    LDRH W15, [X10, #6]
    LDRH W9, [X10, #2]
    ORR X15, X15, X9, LSL #16       // what copy_word takes; nothing below changes X15
    CMP X13, #K_TO_R
    B.HS .Lkw_return
    CMP X13, #K_DUP
    B.HS model_word                 // the stack words need nothing worked out
    LDRB W9, [X1, #9]
    TST W9, #F2_PURE
    B.EQ 1f
    ADR X9, wait_count
    LDR X9, [X9]
    CMP X14, X9
    B.HI 1f                         // not all of them are known
    CMP X9, #MAX_WAITING
    B.HS 1f                         // ?DUP and the like have to have room
    ADR X10, wait_items
    ADD X10, X10, X9, LSL #4
    MOV X9, X14
2:  LDR X11, [X10, #-CELL]          // its type
    CMP X11, #WAIT_REG              // it waits, and is not known
    B.HS 1f
    SUB X10, X10, #2*CELL
    SUBS X9, X9, #1
    B.NE 2b
    LDP X29, X30, [SP], #16
    B known_fold
1:  ADRP X9, dict_question_dup
    ADD X9, X9, :lo12:dict_question_dup
    CMP X9, X1
    B.EQ .Lkw_question
    CBZ X13, .Lkw_none
    CMP X13, #K_PICK                // this has a form only for a number on top
    B.NE model_word
    BL known_top
    B.HS .Lkw_none
    CMP X9, #4095                   // as far as LDR reaches
    B.HI .Lkw_none
    LDP X29, X30, [SP], #16
    B known_pick
.Lkw_none:
    BL wait_flush                   // no comparison: wait_flag saw to that
    ADR X9, carry_on                // that may have had nothing to write out
    STR XZR, [X9]
    LDP X29, X30, [SP], #16
    MOV X2, X15
    B copy_word
// ?DUP waits. How many items there are behind it is not known, so no loop is carried round it.
.Lkw_question:
    BL wait_room
    BL wait_ready
    ADR X9, carry_on
    STR XZR, [X9]
    MOV X2, #1
    BL wait_pull
    MOV X10, #K_QDUP
    ADR X9, wait_compare
    STR X10, [X9]
    LDP X29, X30, [SP], #16
    RET
// >R, R> and R@. What >R took waits beside the queue, up to MAX_HELD of them. If none does,
// R> and R@ are for the return stack itself, and copied.
.Lkw_return:
    BL wait_room
    BL wait_ready                   // if that writes them out, there is none
    ADR X9, wait_held
    LDR X9, [X9]
    ADR X10, carry_locals
    LDR X10, [X10]
    SUB X9, X9, X10
    CMP X13, #K_TO_R
    B.EQ 4f
    CBZ X9, .Lkw_none
    B model_word
4:  CMP X9, #MAX_HELD
    B.LO model_word
    BL wait_flush
    B model_word

// known_top — `B.LO` if the newest item is a number or an address, and X9 is that.
// Clobbers X10.
known_top:
    ADR X10, wait_count
    LDR X10, [X10]
    CBZ X10, 1f
    ADR X9, wait_items - 2*CELL
    ADD X9, X9, X10, LSL #4
    LDP X9, X10, [X9]
    CMP X10, #WAIT_REG
    RET
1:  CMP XZR, XZR                    // HS
    RET

// model_word — the rest of known_word for a word that takes its operands from the items
// that wait: X13 = its K_ code, X15 = what its header says it needs and leaves. The routine
// in known_table does it. It finds the operands with `operands` and leaves the results
// there, with wait_count to match. It has X23-X26: X24 = what sets this word apart, X25 =
// the K_ code. In front of it goes a probe if the items are not known to be there. DROP, >R and
// the comparisons see to that themselves: X26 = how many items to probe for, or 0.
model_word:
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X25, X13
    BL wait_room
    BL wait_ready
    UBFX X16, X15, #16, #4          // need
    MOV X26, X16
    BL carry_access
    UBFX X17, X15, #20, #4
    SUB X17, X17, #8                // net
    BL depth_step
    B.HS 1f
    SUB X9, X25, #K_EQ              // a comparison has its probe when it is laid down
    CMP X9, #(K_ZGT - K_EQ)
    B.LS 2f
    ADR X9, carry_on
    LDR X9, [X9]
    CMP X9, #CARRY_LAY              // the new top is in the queue already
    B.EQ 3f
    CMP X25, #K_DROP                // so have these: it can be the load of the new top
    B.EQ 2f
    CMP X25, #K_TWO_DROP
    B.EQ 2f
    CMP X25, #K_TO_R
    B.EQ 2f
3:  MOV X0, X26
    BL lay_probe
1:  MOV X26, #0
2:  ADR X9, known_table - 16
    ADD X9, X9, X25, LSL #4
    LDP X10, X24, [X9]
    BLR X10
    DEPTH_MARK
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// known_fold — run the primitive at X0 on the X14 newest items. The answer is
// the primitive's own, so it cannot differ from what the call would leave.
// An answer that still points into the dictionary, worked out from an address,
// is an address.
known_fold:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X23, X19
    MOV X26, X14
    ADR X9, wait_count
    LDR X10, [X9]
    SUB X10, X10, X14
    STR X10, [X9]
    ADR X11, wait_items
    ADD X11, X11, X10, LSL #4       // the deepest of them
    MOV X24, XZR
1:  LDP X9, X10, [X11], #16
    PUSH X9
    ORR X24, X24, X10               // X24 = was any of them an address?
    SUB X14, X14, #1
    CBNZ X14, 1b
    BLR X0
    SUB X17, X23, X19               // so many more than there were at the start
    ASR X17, X17, #3
    SUB X17, X17, X26               // and than it took
    STP X26, X17, [SP, #-16]!
    CMP X19, X23
    B.EQ 4f                         // no results
    SUB X25, X23, #CELL             // what was the top item: the results are below
2:  CMP X25, X19                    // from the deepest result to the top
    B.LS 6f
    LDR X0, [X25, #-CELL]!
    BL 7f
    B 2b
6:  MOV X0, X20
    BL 7f
    MOV X19, X23
    LDR X20, [X19, #-CELL]          // where the first push saved it
4:  LDP X16, X17, [SP], #16
    BL depth_step
    DEPTH_MARK
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
// Result X0 waits in its turn.
7:  MOV X1, X24
    ADR X9, data_base
    LDR X9, [X9]
    CMP X0, X9
    B.LO 3f
    ADR X9, data_limit
    LDR X9, [X9]
    CMP X0, X9
    B.LO wait_append
3:  MOV X1, #WAIT_NUMBER
    B wait_append

// What to do for each K_ code: the routine, and what sets the word apart, which it finds in
// X24. For an operation and for a load or a store that is the address of templates, real
// instructions with zero in the fields that are filled in. For a comparison it is the
// condition.
.equ CC_EQ, 0
.equ CC_NE, 1
.equ CC_HS, 2
.equ CC_LO, 3
.equ CC_HI, 8
.equ CC_LS, 9
.equ CC_GE, 10
.equ CC_LT, 11
.equ CC_GT, 12
.equ CC_LE, 13
.section .data.rel.ro,"aw"
.balign 8
known_table:
    .quad known_add, kt_add         // K_ADD
    .quad known_sub, kt_sub         // K_SUB
    .quad known_alu, kt_mul         // K_MUL
    .quad known_alu, kt_and         // K_AND
    .quad known_alu, kt_orr         // K_OR
    .quad known_alu, kt_eor         // K_XOR
    .quad known_shift, 0            // K_LSHIFT
    .quad known_shift, 1            // K_RSHIFT
    // compare_cc reads the condition from here
    .quad known_compare, CC_EQ      // K_EQ
    .quad known_compare, CC_NE      // K_NE
    .quad known_compare, CC_LT      // K_LT
    .quad known_compare, CC_GT      // K_GT
    .quad known_compare, CC_LE      // K_LE
    .quad known_compare, CC_GE      // K_GE
    .quad known_compare, CC_LO      // K_ULT
    .quad known_compare, CC_LS      // K_ULE
    .quad known_compare, CC_HS      // K_UGE
    .quad known_compare, CC_HI      // K_UGT
    .quad known_compare, CC_EQ      // K_ZEQ
    .quad known_compare, CC_NE      // K_ZNE
    .quad known_compare, CC_LT      // K_ZLT
    .quad known_compare, CC_GT      // K_ZGT
    .quad known_fetch, kt_fetch     // K_FETCH
    .quad known_fetch, kt_cfetch    // K_CFETCH
    .quad known_fetch, kt_wfetch    // K_WFETCH
    .quad known_fetch, kt_lfetch    // K_LFETCH
    .quad known_store, kt_store     // K_STORE
    .quad known_store, kt_cstore    // K_CSTORE
    .quad known_store, kt_wstore    // K_WSTORE
    .quad known_store, kt_lstore    // K_LSTORE
    .quad known_plus_store, 0
    .quad 0, 0                      // K_PICK: known_pick, by itself
    .quad known_two_fetch, 0
    .quad known_two_store, 0
    .quad known_step, 1             // K_ONE_PLUS
    .quad known_step, -1            // K_ONE_MINUS
    .quad known_step, CELL          // K_CELL_PLUS
    .quad known_scale, 3            // K_CELLS
    .quad known_scale, 1            // K_TWO_STAR
    .quad known_unary, kt_neg       // K_NEGATE
    .quad known_unary, kt_mvn       // K_INVERT
    .quad known_abs, 0
    .quad known_min_max, kt_min     // K_MIN
    .quad known_min_max, kt_max     // K_MAX
    .quad known_two_div, 0
    .quad known_dup, 0              // K_DUP
    .quad known_drop, 1             // K_DROP
    .quad known_swap, 0             // K_SWAP
    .quad known_over, 0             // K_OVER
    .quad known_rot, 0              // K_ROT
    .quad known_minus_rot, 0        // K_MINUS_ROT
    .quad known_nip, 0              // K_NIP
    .quad known_tuck, 0             // K_TUCK
    .quad known_two_dup, 0          // K_TWO_DUP
    .quad known_drop, 2             // K_TWO_DROP
    .quad known_to_r, 0
    .quad known_r_from, 0
    .quad known_r_fetch, 0
.text

// With an immediate, with the immediate negated, and with a register.
kt_add:
    ADD X0, X0, #0
    SUB X0, X0, #0
    ADD X0, X0, X0
kt_sub:
    SUB X0, X0, #0
    ADD X0, X0, #0
    SUB X0, X0, X0
// #1 is a run of one 1, not rotated: zero in both the fields that say how long the run is
// and how far it is rotated. There is none negated.
kt_and:
    AND X0, X0, #1
    NOP
    AND X0, X0, X0
kt_orr:
    ORR X0, X0, #1
    NOP
    ORR X0, X0, X0
kt_eor:
    EOR X0, X0, #1
    NOP
    EOR X0, X0, X0
kt_mul:                             // only with a register
    NOP
    NOP
    MUL X0, X0, X0
kt_cmp:
    CMP X0, #0
    CMN X0, #0
    CMP X0, X0
// At the address in X10 (lay_at).
kt_fetch:   LDR X0, [X10]
kt_cfetch:  LDRB W0, [X10]
kt_wfetch:  LDRH W0, [X10]
kt_lfetch:  LDR W0, [X10]
kt_fetch9:  LDR X9, [X10]           // for a deferred word
kt_store:   STR X0, [X10]
kt_cstore:  STRB W0, [X10]
kt_wstore:  STRH W0, [X10]
kt_lstore:  STR W0, [X10]
kt_index:   LDR X0, [X27, X28]      // kt_fetch, from the index (lay_at_item)
kt_indexed: LDR X0, [X10, X11]      // and from an offset and the index

kt_flag:    CSETM X0, NE            // EQ is 0 in the condition field, and this has the
kt_bcond:   B.EQ .                  //   opposite one in it, as the branch is to have
kt_cbz:     CBZ X9, .
kt_shift:   UBFM X0, X0, #0, #0     // LSL and LSR are both this
kt_shifts:  LSL X0, X0, X0          // by a register: LSLV, and LSRV
            LSR X0, X0, X0
kt_neg:     NEG X0, X0
kt_mvn:     MVN X0, X0
kt_half:    ASR X0, X0, #1
kt_abs:     CNEG X0, X0, LT
kt_min:     CSEL X0, X0, X0, LE
kt_max:     CSEL X0, X0, X0, GE
kt_sign:    ASR X0, X0, #63
kt_ldr9:    LDR X9, [X0]
kt_str9:    STR X9, [X0]
kt_two_fetch:   .word 0xA9400000    // LDP X0, X0, [X0], which the assembler refuses
kt_two_store:   STP X0, X0, [X0]
// Two instructions, for LAY2.
kt_pop:     POP X9

// lay_arith — an add, subtract or compare of the top item, or of X9, and the item
// in X23 and X24, with the templates at X26. A number that does not fit the
// instruction (lay_imm12), an address and an index go through X10.
// Clobbers X0-X2, X9-X11.
lay_arith:
    CBNZ X24, 3f
    STP X29, X30, [SP, #-16]!
    MOV X9, X23
    BL lay_imm12
    LDP X29, X30, [SP], #16
    B.NE 3f
    LDR W11, [X26, X10]
    ORR W11, W11, W9
    STR W11, [X21], #4
    RET
3:  STP X29, X30, [SP, #-16]!
    MOV X0, X23
    MOV X1, X24
    MOV X2, #10
    BL lay_value
    LDP X29, X30, [SP], #16
    LDR W9, [X26, #8]
    STR W9, [X21], #4
    RET

// ---------- The stack words ----------
// They move items in the queue.
known_dup:
    MOV X2, #0
// item_copy — one more item, the same as the one with X2 others above it. If that is still on
// the stack it is pulled, or if that makes so many that registers may run out (wait_ready), the
// new item says which cell it is.
item_copy:
    ADR X9, wait_count
    LDR X10, [X9]
    CMP X10, X2
    B.HI 2f
    ADR X11, wait_held              // pulled, both have the register that it is loaded in
    LDR X11, [X11]
    ADD X11, X11, X2
    CMP X11, #3                     // with the two that this adds, five
    B.LS 3f
    LDR X11, [X9, #16]              // wait_taken
    ADD X11, X11, X2
    SUBS X0, X11, X10
    B.NE 1f
3:  STP X2, X30, [SP, #-16]!        // what was the top is in no cell
    ADD X2, X2, #1
    BL wait_pull
    LDP X2, X30, [SP], #16
    B item_copy
1:  MOV X1, #WAIT_CELL
    B wait_append
2:  SUB X10, X10, X2
    ADR X11, wait_items - 2*CELL
    ADD X11, X11, X10, LSL #4
    LDP X0, X1, [X11]
    B wait_append

known_two_dup:
    STP X29, X30, [SP, #-16]!
    BL known_over
    LDP X29, X30, [SP], #16
known_over:
    MOV X2, #1
    B item_copy

known_tuck:
    STP X29, X30, [SP, #-16]!
    BL known_swap
    LDP X29, X30, [SP], #16
    B known_over

known_swap:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDP X29, X30, [SP], #16
// items_swap — the two items at X23 change places.  Clobbers X9-X12.
items_swap:
    LDP X9, X10, [X23]
    LDP X11, X12, [X23, #16]
    STP X11, X12, [X23]
    STP X9, X10, [X23, #16]
    RET

known_rot:
    STP X29, X30, [SP, #-16]!
    MOV X2, #3
    BL operands
    LDP X9, X10, [X23]
    LDP X11, X12, [X23, #16]
    LDP X13, X14, [X23, #32]
    STP X11, X12, [X23]
    STP X13, X14, [X23, #16]
    STP X9, X10, [X23, #32]
    LDP X29, X30, [SP], #16
    RET

known_minus_rot:
    STP X29, X30, [SP, #-16]!
    MOV X2, #3
    BL operands
    LDP X9, X10, [X23]
    LDP X11, X12, [X23, #16]
    LDP X13, X14, [X23, #32]
    STP X13, X14, [X23]
    STP X9, X10, [X23, #16]
    STP X11, X12, [X23, #32]
    LDP X29, X30, [SP], #16
    RET

known_nip:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    ADR X9, wait_count
    LDR X10, [X9]
    CMP X10, #1
    B.HI 1f
    LDR X10, [X9, #16]              // it is still on the stack
    ADD X10, X10, #1
    STR X10, [X9, #16]
    B 2f
1:  SUB X10, X10, #1
    STR X10, [X9]
    LDP X11, X12, [X23]
    STP X11, X12, [X23, #-16]
2:  LDP X29, X30, [SP], #16
    RET

// DROP and 2DROP. X24 = how many come off. X26 is 0, or how many items have to be probed
// for.
known_drop:
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]
    ADD X1, X26, X11
    SUB X1, X1, X10                 // the cell for that, as in lay_probe
    CMP X26, #0
    CSEL X1, X1, XZR, NE
1:  CBZ X10, 2f
    SUB X10, X10, #1
    B 3f
2:  ADD X11, X11, #1
3:  SUBS X24, X24, #1
    B.NE 1b
    STR X10, [X9]
    STR X11, [X9, #16]
    // fall through

// probe_top — X1 = the cell that DROP or >R has to probe, as in lay_probe, or 0 or less for
// none. Nothing else is in the queue if there is one, or the items would be known to be there.
// So the new top comes from the stack, and the probe is the load of that: it is an item that is
// in its cell and in a register that is free, X20 unless >R has taken what was in that.
probe_top:
    CMP X1, #0
    B.LE 1f
    STP X1, X30, [SP, #-16]!
    ADR X9, wait_taken
    LDR X10, [X9]
    ADD X10, X10, #1
    STR X10, [X9]
    MOV X0, X1
    BL carry_read                   // what comes next may want it
    BL reg_new
    LDR X1, [SP]
    LDR W0, lay_get_tmpl
    ORR W0, W0, W2
    BL lay_cell                     // keeps X2
    LDP X0, X30, [SP], #16
    MOV X1, #WAIT_CELL
    ORR X1, X1, X2, LSL #WAIT_REG_AT
    B wait_append
1:  RET

// ---------- The return stack words ----------
// >R moves the newest item to the ones that are held, and R> takes the last of them back.
// X26 is as for DROP.
known_to_r:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    LDP X29, X30, [SP], #16
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]              // wait_taken
    ADD X1, X26, X11
    SUB X1, X1, X10                 // the cell for that, as in lay_probe
    CMP X26, #0
    CSEL X1, X1, XZR, NE
    SUB X10, X10, #1
    STR X10, [X9]
    LDP X13, X14, [X23]
    ADR X9, wait_held
    LDR X10, [X9]
    ADD X10, X10, #1
    STR X10, [X9]
    ADR X11, wait_items
    SUB X11, X11, X10, LSL #4
    STP X13, X14, [X11]
    B probe_top

known_r_from:
    STP X29, X30, [SP, #-16]!
    BL known_r_fetch
    ADR X9, wait_held
    LDR X10, [X9]
    SUB X10, X10, #1
    STR X10, [X9]
    LDP X29, X30, [SP], #16
    RET

known_r_fetch:
    ADR X9, wait_held
    LDR X10, [X9]
    ADR X11, wait_items
    SUB X11, X11, X10, LSL #4       // the last that >R took
    LDP X0, X1, [X11]
    B wait_append

// ---------- Arithmetic ----------
// 1+ 1- cell+ : a number to add, X24.
known_step:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    STP X24, XZR, [X23, #16]        // WAIT_NUMBER
    MOV X2, #-1
    BL wait_less
    BL add_known
    LDP X29, X30, [SP], #16
    RET

// `+` with a number or an address for one of the two: that goes into what is to be added to
// the other, and nothing is laid down. An index has room for any number. The sum is an
// address if one of them was. What is in a register has room for a number that an ADD or a
// SUB can hold.
known_add:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDP X29, X30, [SP], #16
    LDR X9, [X23, #24]
    CMP X9, #WAIT_REG
    B.LO add_known
    LDR X9, [X23, #8]
    CMP X9, #WAIT_REG
    B.HS alu_items
    MOV X13, X30
    BL items_swap
    MOV X30, X13
add_known:
    LDP X0, X1, [X23]
    LDP X9, X10, [X23, #16]
    TBZ X1, #WAIT_INDEX_BIT, 1f
    ADD X0, X0, X9
    ORR X1, X1, X10
    STP X0, X1, [X23]
    MOV X2, #1
    B wait_less
1:  CBNZ X10, .Lak_wide             // an address does not fit
    STP X29, X30, [SP, #-16]!
    BL lay_imm12
    B.NE 3f
    LDP X0, X1, [X23]
    TBZ X1, #WAIT_REG_BIT, 2f
    LDR X9, [X23, #16]
    ADD X9, X9, X0
    MOV X12, X9
    BL lay_imm12
    B.NE 2f                         // both do, and their sum does not
    LSR X2, X1, #WAIT_REG_AT
    B 4f
2:  MOV X3, X23
    BL item_reg
    LDR X12, [X23, #16]
4:  MOV X9, #WAIT_REG
    ORR X9, X9, X2, LSL #WAIT_REG_AT
    STP X12, X9, [X23]
    MOV X2, #1
    BL wait_less
    LDP X29, X30, [SP], #16
    RET
3:  LDP X29, X30, [SP], #16
.Lak_wide:
    B alu_items

// `-` with a number on top is `+` with the opposite one, also if that is the number itself, as
// for the lowest there is: 64 bits of the answer are kept. An address is not taken off an
// index like that.
known_sub:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDP X9, X10, [X23, #16]
    CBNZ X10, 2f                    // WAIT_NUMBER
    LDR X10, [X23, #8]
    TBNZ X10, #WAIT_INDEX_BIT, 1f
    BL lay_imm12                    // only if it will go in: ALU_ITEMS has the SUB
    B.NE 2f
1:  LDR X9, [X23, #16]
    NEG X9, X9
    STR X9, [X23, #16]
    LDP X29, X30, [SP], #16
    B add_known
2:  LDP X29, X30, [SP], #16
    B alu_items

known_alu:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDP X29, X30, [SP], #16
// alu_items — an operation on the two items at X23, the second on top, which leaves one. X24
// = its templates, X25 = its K_ code.
//   <op> X20, first, second     or  <op> X20, first, #n
// A number or an address that does not fit is made in X10 first, and so is an index. All but
// `-` can have the two the other way round, for a number to be the second.
alu_items:
    STP X29, X30, [SP, #-16]!
    LDR X9, [X23, #8]
    CMP X9, #WAIT_REG
    B.HS 1f
    ADR X9, kt_sub
    CMP X24, X9
    B.EQ 2f
    BL items_swap
1:  LDP X0, X9, [X23, #16]
    CBNZ X9, 2f                     // WAIT_NUMBER
    BL alu_known
    B.NE 2f
    MOV X3, X23
    MOV X4, #11
    BL item_rn
    B 3f
2:  ADD X3, X23, #16
    MOV X4, #10
    BL item_rm
    LDR W5, [X24, #8]
    ORR W5, W5, W2, LSL #16
    MOV X3, X23
    MOV X4, #11
    BL item_rm
3:  ORR W5, W5, W2, LSL #5
    MOV X6, #2
    BL lay_over
    LDP X29, X30, [SP], #16
    RET

// alu_known — W5 = the operation X24, X25 with the number X0 in it, and EQ, or NE if it does
// not fit. For `and` `or` `xor` it has to be a run of ones, wherever that starts.
// Clobbers X9-X11.
alu_known:
    CMP X25, #K_MUL
    B.LO 1f
    B.EQ 3f
    CBZ X0, 3f
    CMN X0, #1                      // neither all zeros nor all ones has a form
    B.EQ 3f
    RBIT X9, X0
    CLZ X9, X9                      // where the run starts
    LSR X10, X0, X9
    ADD X11, X10, #1
    TST X10, X11
    B.NE 2f                         // more than one run
    CLZ X10, X10
    MOV X11, #63
    SUB X11, X11, X10               // its length - 1
    NEG X9, X9
    AND X9, X9, #63                 // rotated right into place
    LDR W5, [X24]
    ORR W5, W5, W9, LSL #16
    ORR W5, W5, W11, LSL #10
    CMP X9, X9
2:  RET
1:  MOV X13, X30
    MOV X9, X0
    BL lay_imm12
    LDR W5, [X24, X10]
    ORR W5, W5, W9
    RET X13
3:  CMP SP, #0                      // NE
    RET

// cells 2* : an index has its scale and offset times 2 to the X24, as long as an instruction
// has such a scale. An address is not multiplied. Any other item is shifted.
known_scale:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    LDP X0, X1, [X23]
    TBZ X1, #WAIT_INDEX_BIT, 1f
    TBNZ X1, #0, 1f                 // WAIT_ADDRESS
    ADD X1, X1, X24, LSL #WAIT_SCALE_AT
    CMP X1, #(WAIT_INDEX + WAIT_SCALE)      // more than 8?
    B.HI 1f
    LSL X0, X0, X24
    STP X0, X1, [X23]
    B 2f
1:  MOV X5, X24
    MOV X6, #0
    BL shift_item
2:  LDP X29, X30, [SP], #16
    RET

// lshift rshift. A number on top is taken modulo 64, as LSLV and LSRV take any other count.
//   UBFM X20, X20, #r, #s     or  LSLV X20, value, count
known_shift:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDR X9, [X23, #24]
    CMP X9, #WAIT_REG
    B.LO 1f
    ADR X9, kt_shifts
    LDR W5, [X9, X24, LSL #2]
    BL two_registers
    BL lay_over
    LDP X29, X30, [SP], #16
    RET
1:  LDR X5, [X23, #16]
    AND X5, X5, #63
    MOV X6, X24
    MOV X2, #1
    BL wait_less
    BL shift_item
    LDP X29, X30, [SP], #16
    RET

// shift_item — the item at X23, the newest, X5 places to the left, or to the right if X6 is 1.
shift_item:
    STP X29, X30, [SP, #-16]!
    CBNZ X6, 1f
    NEG X9, X5
    AND X9, X9, #63                 // immr = -n mod 64
    MOV X10, #63
    SUB X10, X10, X5                // imms = 63 - n
    B 2f
1:  MOV X9, X5                      // immr = n
    MOV X10, #63                    // imms = 63
2:  LDR W5, kt_shift
    ORR W5, W5, W9, LSL #16
    ORR W5, W5, W10, LSL #10
    MOV X3, X23
    MOV X4, #10
    BL item_rm
    ORR W5, W5, W2, LSL #5
    MOV X6, #1
    BL lay_over
    LDP X29, X30, [SP], #16
    RET

// two_registers — put the numbers of the registers that have the two items at X23 into the
// instruction W5: the first in bits 5-9, the second in bits 16-20. X6 = 2, for lay_over.
// What is in no register is made in X11 and X10.
two_registers:
    STP X29, X30, [SP, #-16]!
    ADD X3, X23, #16
    MOV X4, #10
    BL item_rm
    ORR W5, W5, W2, LSL #16
    MOV X3, X23
    MOV X4, #11
    BL item_rm
    ORR W5, W5, W2, LSL #5
    MOV X6, #2
    LDP X29, X30, [SP], #16
    RET

// negate invert : one instruction, at X24.
known_unary:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    MOV X3, X23
    MOV X4, #10
    BL item_rm
    LDR W5, [X24]
    ORR W5, W5, W2, LSL #16
    MOV X6, #1
    BL lay_over
    LDP X29, X30, [SP], #16
    RET

known_two_div:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    MOV X3, X23
    MOV X4, #10
    BL item_rm
    LDR W5, kt_half
    ORR W5, W5, W2, LSL #5
    MOV X6, #1
    BL lay_over
    LDP X29, X30, [SP], #16
    RET

// CMP item, #0 ; CNEG X20, item, LT
known_abs:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    MOV X3, X23
    MOV X4, #10
    BL item_rn
    LDR W5, kt_cmp
    ORR W5, W5, W2, LSL #5
    STR W5, [X21], #4
    LDR W5, kt_abs
    ORR W5, W5, W2, LSL #5
    ORR W5, W5, W2, LSL #16
    MOV X6, #1
    BL lay_over
    LDP X29, X30, [SP], #16
    RET

// min max : CMP first, second ; CSEL X20, first, second, LE or GE. X24 = the CSEL.
known_min_max:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDR W5, kt_cmp + 8
    BL two_registers
    STR W5, [X21], #4
    LDR W9, kt_cmp + 8
    EOR W5, W5, W9                  // the two registers alone
    LDR W9, [X24]
    ORR W5, W5, W9
    BL lay_over
    LDP X29, X30, [SP], #16
    RET

// ---------- Comparisons ----------
// One waits, with its operands, for what comes next. X26 = what it has to probe for, or 0.
known_compare:
    ADR X9, wait_compare
    STR X25, [X9]
    ADR X9, wait_need
    STR X26, [X9]
    STP X29, X30, [SP, #-16]!
    BL compare_items
    LDP X29, X30, [SP], #16
    B wait_pull

// compare_items — X2 = how many operands the comparison that waits has.  Clobbers X9.
compare_items:
    ADR X9, wait_compare
    LDR X9, [X9]
    CMP X9, #K_ZEQ
    MOV X2, #1
    CINC X2, X2, LO
    RET

// compare_cc — X4 = the condition of the comparison that waits, X25 = its K_ code, and it
// waits no longer.  Clobbers X9.
compare_cc:
    ADR X9, wait_compare
    LDR X25, [X9]
    STR XZR, [X9]
    ADR X9, known_table - 8
    ADD X9, X9, X25, LSL #4
    LDR X4, [X9]
    RET

// lay_compare — the two items at X23, compared. X4 = the condition, and returns another if
// the two are compared the other way round.
//   CMP first, second      or  CMP first, #n  or  CMN first, #n
// What is in no register is made in X10 and X11.  Clobbers X3, X5, X6 as well.
lay_compare:
    STP X29, X30, [SP, #-16]!
    MOV X6, X4
    LDR X9, [X23, #8]               // a number is better as the second
    CMP X9, #WAIT_REG
    B.HS 1f
    LDR X9, [X23, #24]
    CMP X9, #WAIT_REG
    B.LO 1f
    BL items_swap
    CMP X6, #CC_NE
    B.LS 1f                         // = and <>
    MOV X9, #(CC_LT ^ CC_GT)        // the same for GE and LE
    MOV X10, #(CC_LO ^ CC_HI)       //   and for HS and LS
    CMP X6, #CC_GE
    CSEL X9, X9, X10, HS
    EOR X6, X6, X9
1:  LDP X0, X9, [X23, #16]
    CBNZ X9, 2f                     // WAIT_NUMBER
    MOV X9, X0
    BL lay_imm12
    B.NE 2f
    ADR X11, kt_cmp
    LDR W5, [X11, X10]
    ORR W5, W5, W9
    MOV X3, X23
    MOV X4, #11
    BL item_rn
    B 3f
2:  ADD X3, X23, #16
    MOV X4, #10
    BL item_rm
    LDR W5, kt_cmp + 8
    ORR W5, W5, W2, LSL #16
    MOV X3, X23
    MOV X4, #11
    BL item_rm
3:  ORR W5, W5, W2, LSL #5
    STR W5, [X21], #4
    MOV X4, X6
    LDP X29, X30, [SP], #16
    RET

// lay_flag — the comparison that waits is an item, its flag, after all.
//   CMP ; CSETM X20, cc         or for 0<  ASR X20, X20, #63
// Clobbers all but X19-X22, X27, X28.
lay_flag:
    ADR X9, wait_compare
    LDR X10, [X9]
    CMP X10, #K_QDUP
    B.HS lay_question
    STP X29, X30, [SP, #-16]!
    BL wait_room
    BL compare_items
    BL operands
    ADR X9, wait_need
    LDR X0, [X9]
    CBZ X0, 1f
    BL lay_probe
1:  BL compare_cc
    CMP X25, #K_ZLT
    B.NE 2f
    MOV X3, X23
    MOV X4, #10
    BL item_rm
    LDR W5, kt_sign
    ORR W5, W5, W2, LSL #5
    MOV X6, #1
    B 4f
2:  CMP X25, #K_ZEQ
    B.LO 3f
    STP XZR, XZR, [X23, #16]        // compared with the number 0
    MOV X2, #-1
    BL wait_less
3:  BL lay_compare
    LDR W5, kt_flag
    ORR W5, W5, W4, LSL #12
    EOR W5, W5, #(1 << 12)
    MOV X6, #2
4:  BL lay_over
    DEPTH_MARK
    LDP X29, X30, [SP], #16
    RET

// lay_question — ?DUP waits, and no branch comes: it is laid down as it is, behind all that
// waits, and the flag of its 0= behind that. X9 = wait_compare, X10 = what is there.
// Clobbers what lay_flag does.
lay_question:
    STP X29, X30, [SP, #-16]!
    STP X10, XZR, [SP, #-16]!
    STR XZR, [X9]
    BL wait_write
    ADRP X10, dict_question_dup
    ADD X10, X10, :lo12:dict_question_dup
    BL meta_from_entry
    LDRH W2, [X10, #6]
    LDRH W9, [X10, #2]
    ORR X2, X2, X9, LSL #16
    ADR X0, forth_question_dup
    BL copy_word
    LDP X10, X9, [SP], #16
    CMP X10, #K_QDUP
    B.EQ 1f
    ADR X0, forth_zero_equal
    ADRP X1, dict_zero_equal
    ADD X1, X1, :lo12:dict_zero_equal
    BL lay_known_word
    LDP X29, X30, [SP], #16
    B lay_flag
1:  LDP X29, X30, [SP], #16
    RET

// ---------- Memory ----------
// known_address — the address at X3, if it is on the stack, goes to a register, and so does an
// index with a scale or an offset if another item is the same.
known_address:
    LDP X0, X1, [X3]
    TBNZ X1, #WAIT_CELL_BIT, item_reg
    TBZ X1, #WAIT_INDEX_BIT, 1f
    ORR X9, X0, X1
    CMP X9, #WAIT_INDEX
    B.EQ 1f
    STP X29, X30, [SP, #-16]!
    BL item_twin
    LDP X29, X30, [SP], #16
    B.EQ item_reg
1:  RET

// @ c@ w@ l@
known_fetch:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    MOV X3, X23
    BL known_address
    MOV X2, #1
    BL wait_less
    BL reg_result                   // it can be the one that the address is in
    MOV X7, X2
    LDR W4, [X24]
    ORR W4, W4, W2
    LDP X0, X1, [X23]
    BL lay_mem
    MOV X2, X7
    BL lay_noted
    BL item_in
    MOV X2, #-1
    BL wait_less
    LDP X29, X30, [SP], #16
    RET

// 2@ : the cell behind the address goes under the one at it.
//   LDP X20, X1, [address]
known_two_fetch:
    STP X29, X30, [SP, #-16]!
    MOV X2, #1
    BL operands
    MOV X3, X23
    MOV X4, #0
    BL lay_base
    MOV X2, #1
    BL wait_less
    BL reg_new
    MOV X3, X23
    BL item_in
    MOV X7, X2                      // for the one at the address
    MOV X2, #-1
    BL wait_less
    BL reg_new                      // and for the one behind it
    ADD X3, X23, #16
    LDR W9, kt_two_fetch
    BL lay_pair
    BL item_in
    MOV X3, X23                     // that goes under it
    BL items_swap
    MOV X2, #-1
    BL wait_less
    LDP X29, X30, [SP], #16
    RET

// lay_pair — the LDP or the STP W9 of registers X7 and X2 at X5 + X6.  Clobbers X9, X10.
lay_pair:
    ORR W9, W9, W7
    ORR W9, W9, W2, LSL #10
    ORR W9, W9, W5, LSL #5
    UBFX W10, W6, #3, #7
    ORR W9, W9, W10, LSL #15
    STR W9, [X21], #4
    RET

// ! c! w! l!
//   STR X1, [address]          and a 0 is stored from XZR
known_store:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    MOV X3, X23
    MOV X4, #9
    BL item_rm
    MOV X7, X2
    ADD X3, X23, #16
    BL known_address
    LDR W4, [X24]
    ORR W4, W4, W7
    LDP X0, X1, [X23, #16]
    BL lay_mem
    MOV X2, #2
    BL wait_less
    LDP X29, X30, [SP], #16
    RET

// +!
//   LDR X9, [address] ; ADD X9, X9, X1 or #n ; STR X9, [address]
known_plus_store:
    STP X29, X30, [SP, #-16]!
    MOV X2, #2
    BL operands
    LDP X9, X10, [X23]
    CBNZ X10, 1f                    // WAIT_NUMBER
    BL lay_imm12
    B.NE 1f
    ADR X11, kt_add
    LDR W7, [X11, X10]
    ORR W7, W7, W9
    B 2f
1:  MOV X3, X23
    MOV X4, #12
    BL item_rm
    LDR W7, kt_add + 8
    ORR W7, W7, W2, LSL #16
2:  ORR W7, W7, #1                  // ADD X9, X9
    ORR W7, W7, #8
    ORR W7, W7, #(1 << 5)
    ORR W7, W7, #(8 << 5)
    ADD X3, X23, #16
    MOV X4, #1
    BL lay_base
    LDR W4, kt_ldr9
    BL lay_off
    STR W7, [X21], #4
    LDR W4, kt_str9
    BL lay_off
    MOV X2, #2
    BL wait_less
    LDP X29, X30, [SP], #16
    RET

// 2! : both cells are read before either is stored.
//   STP second, first, [address]
known_two_store:
    STP X29, X30, [SP, #-16]!
    MOV X2, #3
    BL operands
    ADD X3, X23, #16
    MOV X4, #9
    BL item_rm
    MOV X7, X2
    MOV X3, X23
    MOV X4, #12
    BL item_rm
    MOV X8, X2
    ADD X3, X23, #32
    MOV X4, #0
    BL lay_base
    MOV X2, X8
    LDR W9, kt_two_store
    BL lay_pair
    MOV X2, #3
    BL wait_less
    LDP X29, X30, [SP], #16
    RET

// PICK with the number X9 on top: one more item, the same as the one with so many above it.
// It is loaded when a word needs it, unless it is so deep that the instruction would have no
// room then for the items that come and go before that. In that case everything is written out
// first and it is loaded at once.
.equ PICK_NEAR, 3900                // LDR has room for 4095 cells
known_pick:
    STP X23, X30, [SP, #-16]!
    MOV X23, X9
    MOV X2, #1
    BL wait_less
    DEPTH 1, -1
    DEPTH_MARK
    CMP X23, #PICK_NEAR
    B.LS 2f
    BL wait_flush
2:  BL wait_room
    ADD X16, X23, #1
    MOV X17, #1
    BL depth_step
    B.HS 1f
    ADD X0, X23, #1
    BL lay_probe
1:  DEPTH_MARK
    MOV X2, X23
    BL item_copy
    CMP X23, #PICK_NEAR
    B.LS 3f
    ADR X9, wait_count
    LDR X9, [X9]
    ADR X3, wait_items - 2*CELL
    ADD X3, X3, X9, LSL #4
    BL item_reg
    BL item_in
    DEPTH_MARK
3:  LDP X23, X30, [SP], #16
    RET
kt_save:
    SAVE_TOP

// ---------- compile_prolog (internal) ----------
// Compile STP X29, X30, [SP, #-16]! at the code pointer.  Advances the code pointer by 4 bytes.
// This saves the link register so BL instructions within the compiled
// word don't clobber the return address.
// Clobbers X9.
.global compile_prolog
compile_prolog:
    CHECK_CODE 4
    // STP X29, X30, [SP, #-16]! = 0xA9BF7BFD
    MOV W9, #0x7BFD
    MOVK W9, #0xA9BF, LSL #16
    STR W9, [X21]
    ADD X21, X21, #4
    RET

// ---------- compile_ret (internal) ----------
// Compile the epilog: LDP X29, X30, [SP], #16 + RET.
// Advances the code pointer by 8 bytes.
// Clobbers X9, X16, X17.
.global compile_ret
compile_ret:
    CHECK_CODE 8
    ADR X16, tail_restores
    LDR X17, [X16]
    ADD X17, X17, #1
    STR X17, [X16]
    // LDP X29, X30, [SP], #16 = 0xA8C17BFD
    MOV W9, #0x7BFD
    MOVK W9, #0xA8C1, LSL #16
    STR W9, [X21]
    ADD X21, X21, #4
    // RET = 0xD65F03C0
    MOV W9, #0x03C0
    MOVK W9, #0xD65F, LSL #16
    STR W9, [X21]
    ADD X21, X21, #4
    RET

// ---------- compile_literal_imm (internal) ----------
// Compile "push X0's value" as an IMMEDIATE: no call, no inline data.
//
// compile_literal below emits a BL plus an 8-byte cell instead. It is for the
// places where something reads that cell back out of the code: `dis` names the
// word whose xt or header it holds. Everything else -- numbers, LITERAL, [char]
// -- is only pushed, and belongs here.
//
// forth_lit reaches its operand through its own return address and returns
// PAST it, so every literal mispredicts the return-stack predictor: 10.6 ns
// against 1.94 ns for a plain call on a Pi 400. Swapping one `dup` for one
// constant in an ordinary ?do loop cost 50%, so this is not a microbenchmark
// effect.
//
//   first              STR X20, [X19, #-8]!              1 instruction
//   0..0xFFFF          MOVZ X20, #v                      1
//   ~v fits 16 bits    MOVN X20, #~v                     1  (covers -1, -7, ...)
//   otherwise          MOVZ + MOVK per non-zero chunk    2..4
//
// The MOVN case is here because small NEGATIVE constants are common (-1 is
// `true`), and without it every one of them would cost the full four-chunk
// sequence. Each piece is a template with a zero immediate, patched with
// (hw << 21) | (imm16 << 5) -- the same field positions in all three of MOVZ,
// MOVN and MOVK, which is why one patch expression serves all of them.
// Nothing is hand-encoded.
.global compile_literal_imm
compile_literal_imm:
    CHECK_CODE 20                   // worst case: the save + 4 moves
    DEPTH 0, 1
    LAY kt_save
    MOV X2, #20
    STP X29, X30, [SP, #-16]!
    BL lay_number
    LDP X29, X30, [SP], #16
    DEPTH_MARK
    RET

// lay_number — the moves alone, into the register numbered X2. X0 = value.
// Clobbers X9-X11.
lay_number:
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X23, X0                     // the value
    LSR X9, X23, #16
    CBZ X9, .Lcli_movz_only         // fits in the low 16 bits
    MVN X24, X23
    LSR X9, X24, #16
    CBZ X9, .Lcli_movn_only         // its complement does
    // General case: MOVZ the lowest non-zero chunk, MOVK the rest.
    MOV X25, XZR                    // chunk index 0..3
    MOV X26, XZR                    // 0 until the MOVZ has been emitted
.Lcli_chunks:
    CMP X25, #4
    B.HS .Lcli_done
    LSL X9, X25, #4                 // shift = chunk * 16
    LSR X10, X23, X9
    AND X10, X10, #0xFFFF           // this chunk
    CBZ X10, .Lcli_next             // skip zero chunks entirely
    CBNZ X26, .Lcli_movk
    ADR X9, lit_movz_tmpl
    MOV X26, #1
    B .Lcli_emit
.Lcli_movk:
    ADR X9, lit_movk_tmpl
.Lcli_emit:
    LDR W11, [X9]
    ORR W11, W11, W10, LSL #5       // imm16
    ORR W11, W11, W25, LSL #21      // hw = chunk index
    ORR W11, W11, W2                // Rd
    STR W11, [X21], #4
.Lcli_next:
    ADD X25, X25, #1
    B .Lcli_chunks
.Lcli_movz_only:
    ADR X9, lit_movz_tmpl
    AND X10, X23, #0xFFFF
    B .Lcli_one
.Lcli_movn_only:
    ADR X9, lit_movn_tmpl
    AND X10, X24, #0xFFFF           // MOVN writes ~imm, so emit the complement
.Lcli_one:
    LDR W11, [X9]
    ORR W11, W11, W10, LSL #5
    ORR W11, W11, W2
    STR W11, [X21], #4
.Lcli_done:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    RET

// Templates for the above: real instructions with zero immediates, so the
// assembler owns every bit we do not deliberately set.
lit_movz_tmpl:
    MOVZ X0, #0
lit_movn_tmpl:
    MOVN X0, #0
lit_movk_tmpl:
    MOVK X0, #0


// ---------- compile_literal (internal) ----------
// Compile a BL to forth_lit followed by an 8-byte inline value.
// Value is taken from X0.  Advances the code pointer by 12 bytes.
// Clobbers X9, X10.
//
// Only for a cell that something reads back out of the code; compile_literal_imm
// above is for values that are only pushed.
.global compile_literal
compile_literal:
    CHECK_CODE 12
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X23, X0                    // save the literal value (callee-saved)
    ADR X0, forth_lit              // target = forth_lit
    BL compile_call                // emit BL forth_lit (4 bytes)
    STR X23, [X21]                 // emit inline 8-byte value
    ADD X21, X21, #CELL            // advance past value
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- Branch Compile Helpers ----------
// Internal routines for control flow words. Not exposed as Forth words.
//
// 0branch emits 12 bytes:
//   MOV X9, X20           the flag
//   LDR X20, [X19], #8    comes off
//   CBZ X9, +0            branch if 0
//
// compile_test does the same for a comparison that waits, with no flag. If one
// operand is known:
//   CMP X20, #n           or more, as lay_arith says
//   LDR X20, [X19], #8
//   B.cond +0             branch if false
// If that operand is 0, `=` and `<>` leave the CMP out, and so do `0=` and `0<>`:
//   MOV X9, X20
//   LDR X20, [X19], #8
//   CBNZ X9, +0           or CBZ
// With both on the stack:
//   MOV X10, X20
//   LDP X9, X20, [X19], #16
//   CMP X9, X10
//   B.cond +0
// If ?DUP waits, or ?DUP 0=, its item is dropped on one way only (.Lct_question). ?DUP by itself:
//   CBNZ X20, 1f
//   LDR X20, [X19], #8
//   B +0
// 1:
// and with 0=, where the LDR waits as what DROP leaves:
//   CBNZ X20, +0
//   LDR X20, [X19], #8
//
// branch emits 4 bytes:
//   B +0                  unconditional (0x14000000)
//
// ARM64 offset encoding:
//   B:   26-bit signed word offset in bits [25:0]
//   CBZ, CBNZ, B.cond: 19-bit signed word offset in bits [23:5], which is 1 MB
//        either way. No definition is longer (MAX_DEFINITION).


.equ INSN_B,                 0x14000000
.equ INSN_CBZ,               0xB4000000     // CBZ X0, +0
.equ INSN_BEQ_0,             0x54000000     // B.EQ +0

// compile_0branch — emit forward conditional branch with placeholder.
// The path that does not jump goes on with what is known of the stack.
// Returns: X0 = address of the CBZ instruction, which is a note until it is patched (rs_put).
compile_0branch:
    CHECK_CODE 12
    DEPTH 1, -1
    TAIL_FLOW
    LAY2 kt_pop
    LAY kt_cbz                     // CBZ X9, +0 (placeholder)
    DEPTH_MARK
    SUB X0, X21, #4                // X0 = address of CBZ instruction
    B rs_put

// compile_test — what IF, WHILE and UNTIL compile: a conditional branch with a
// placeholder, taken when what is tested is false. If a comparison waits it is
// used up here. Anything else is compared with 0. What else waits is written out between
// the compare and the branch, which leaves the flags alone. If what is compared with 0 is in
// a register that this leaves alone too, that is tested by the branch itself (lay_keep).
// Returns: X0 = address of the branch, which is a note until it is patched (rs_put). That is a
// B behind ?DUP.
compile_test:
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, compile_0branch
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    BL wait_room
    ADR X9, wait_compare
    LDR X9, [X9]
    CMP X9, #K_QDUP
    B.HS .Lct_question
    CBNZ X9, 1f
    BL wait_ready
    MOV X2, #1
    BL wait_pull
    MOV X10, #K_ZNE
    ADR X9, wait_compare
    STR X10, [X9]
1:  DEPTH 1, -1
    DEPTH_MARK
    BL compare_items
    MOV X26, X2                     // how many operands
    BL operands
    BL compare_cc                   // the load of the new top is the probe. If there is
                                    //   none, that waits, and these are known to be there
    MOV X24, XZR                    // the register that the branch tests, or 0
    CMP X26, #1
    B.NE 4f
    STP XZR, XZR, [X23, #16]        // the number 0
4:  LDP X9, X10, [X23, #16]
    ORR X9, X9, X10
    CBNZ X9, 6f
    CMP X4, #CC_NE
    B.HI 6f
    MOV X25, X4
    MOV X3, X23
    MOV X4, #10
    BL item_rn
    MOV X4, X25
    CMP X2, #20
    B.NE 5f
    ADR X9, wait_count              // X20 is written, unless what will be the top is in it
    LDR X9, [X9]
    CMP X9, X26
    B.EQ 6f
    LDP X9, X10, [X23, #-16]
    LSR X11, X10, #WAIT_REG_AT
    CMP X11, #20
    B.NE 6f
    TBNZ X10, #WAIT_CELL_BIT, 5f
    CBNZ X9, 6f
5:  MOV X24, X2
    MOV X9, #1
    LSL X9, X9, X24
    ADR X10, lay_keep
    STR X9, [X10]
    B 7f
6:  BL lay_compare
7:  MOV X25, X4
    DEPTH_MARK
    MOV X2, X26
    BL wait_less
    BL wait_flush
    ADR X9, lay_keep
    STR XZR, [X9]
    TAIL_FLOW
    CBZ X24, 8f
    EOR X25, X25, #1                // CBZ for NE, and for EQ CBNZ, which has bit 24 as well
    LDR W9, lay_cbz_tmpl
    ORR W9, W9, W25, LSL #24
    ORR W9, W9, W24
    B 9f
8:  EOR X25, X25, #1                // the opposite condition
    LDR W9, kt_bcond
    ORR W9, W9, W25
9:  STR W9, [X21]
    MOV X0, X21
    ADD X21, X21, #4
    DEPTH_MARK
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B rs_put
lay_cbz_tmpl:
    CBZ X0, .
// The item is in X20 on both ways, and all others are where they belong.
.Lct_question:
    STP X9, XZR, [SP, #-16]!
    ADR X9, wait_compare
    STR XZR, [X9]
    BL wait_write
    LDP X23, X9, [SP], #16
    DEPTH 1, 0
    B.HS 1f
    MOV X0, #1
    BL lay_probe
1:  TAIL_FLOW
    CMP X23, #K_QDUP
    B.EQ 2f
    MOV X0, X21
    LAY question_tmpl
    DEPTH_MARK
    BL rs_put
    MOV X23, X0
    ADR X0, forth_drop              // it is 0 here
    ADRP X1, dict_drop
    ADD X1, X1, :lo12:dict_drop
    BL compile_ref
    BL wait_settle
    MOV X0, X23
    B 3f
2:  LAY question_tmpl + 4
    LAY question_tmpl + 8
    MOV X0, X21
    LAY question_tmpl + 12
    ADR X9, tail_join
    STR X21, [X9]
    DEPTH_MARK
    BL rs_put
3:  LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET
question_tmpl:
    CBNZ X20, .
    CBNZ X20, . + 12
    LDR X20, [X19], #CELL
    B .

// compile_branch — emit forward unconditional branch with placeholder.
// Returns: X0 = address of the B instruction, which is a note until it is patched (rs_put).
compile_branch:
    CHECK_CODE 4
    TAIL_FLOW
    MOV W9, #0x0000
    MOVK W9, #0x1400, LSL #16     // B +0 (placeholder)
    MOV X0, X21                    // X0 = address of B instruction
    STR W9, [X21]
    ADD X21, X21, #4
    STP X29, X30, [SP, #-16]!
    BL rs_put
    LDP X29, X30, [SP], #16
    B rs_dead

// patch_forward — patch a forward branch to jump to the current code pointer.
// Input: X0 = address of the branch instruction to patch, as rs_put left it.
// Detects instruction type:
//   B (unconditional): bits [31:29] = 000 → 26-bit offset in [25:0]
//   CBZ / B.cond:      everything else    → 19-bit offset in [23:5]
// Or X0 is, with bit 63 set, a note of the return stack: from a DO that knows there is a
// round, and has no branch. What comes behind that loop goes on with the note all the same.
patch_forward:
    TAIL_FLOW
    MOV W13, W0
    TBNZ X0, #63, rs_join
    STP X29, X30, [SP, #-16]!
    BL rs_take
    BL rs_join
    LDP X29, X30, [SP], #16
    ADR X9, tail_join              // a return compiled here has two ways in
    STR X21, [X9]
    LDR W9, [X0]                   // read instruction
    SUB X10, X21, X0               // byte offset = the code pointer - instr_addr
    ASR X10, X10, #2               // word offset = byte_offset / 4
    // Check for B (unconditional): bits [31:29] = 000
.Lpf_offset:                        // UNTIL joins here
    LSR W11, W9, #29               // W11 = top 3 bits
    CBNZ W11, .Lpf_19bit           // non-zero → B.cond or CBZ
    // B: 26-bit offset in bits [25:0]
    AND W10, W10, #0x3FFFFFF        // mask to 26 bits
    BIC W9, W9, #0x3FFFFFF          // clear old offset
    ORR W9, W9, W10                 // insert new offset
    STR W9, [X0]
    RET
.Lpf_19bit:
    // CBZ or B.cond: 19-bit offset in bits [23:5]
    AND X10, X10, #0x7FFFF         // mask to 19 bits
    BIC W9, W9, #(0x7FFFF << 5)    // clear old offset bits
    ORR W9, W9, W10, LSL #5        // insert new offset
    STR W9, [X0]
    RET

// compile_branch_back — emit unconditional backward branch to known target.
// Input: X0 = target address.
compile_branch_back:
    CHECK_CODE 4
    TAIL_FLOW
    SUB X10, X0, X21               // byte offset = target - b_addr
    ASR X10, X10, #2               // word offset
    AND W10, W10, #0x3FFFFFF        // mask to 26 bits
    MOV W9, #0x0000
    MOVK W9, #0x1400, LSL #16     // B base
    ORR W9, W9, W10                 // insert offset
    STR W9, [X21]
    ADD X21, X21, #4
    B rs_dead

// ---------- source-metadata helpers ----------

// meta_from_entry: X10 = entry (header) -> X10 = address of its source-metadata
// block [SrcId:2][Len:2][Off:4]. Clobbers X11. Leaf (no BL).
meta_from_entry:
    LDRB W11, [X10, #8]            // flags+len byte
    AND W11, W11, #F_LENMASK       // name length
    ADD X11, X11, #17             // + 10 + 7  (so (namelen+10+7)&~7 = align8(10+namelen))
    AND X11, X11, #~7
    ADD X10, X10, X11             // entry + align8(10+namelen) = CodePtr cell
    ADD X10, X10, #12            // + CodePtr(8) + CodeLen(4) = metadata block
    RET

// src_register: X0 = path addr, X1 = path length -> X0 = source-id (>=1), or 0
// if the table is full. Dedups by (len, bytes) so repeated loads of the same
// file (e.g. reload) reuse one id. Clobbers X0-X3, X9-X15. Preserves X19-X28.
src_register:
    MOV X9, #0                     // X9 = slot index
.Lsr_scan:
    ADR X10, src_table_count
    LDR X10, [X10]
    CMP X9, X10
    B.GE .Lsr_new                  // past end -> add a new slot
    ADR X10, src_table_lens
    LDR X11, [X10, X9, LSL #3]     // X11 = slot len
    CMP X11, X1
    B.NE .Lsr_scan_next            // length differs
    MOV X12, #SRC_PATH_MAX
    MUL X12, X9, X12
    ADR X13, src_table_paths
    ADD X13, X13, X12              // X13 = slot path addr
    MOV X14, X0                    // input path
    MOV X15, X1                    // compare count
    CBZ X15, .Lsr_hit
.Lsr_cmp:
    LDRB W2, [X14], #1
    LDRB W3, [X13], #1
    CMP W2, W3
    B.NE .Lsr_scan_next
    SUB X15, X15, #1
    CBNZ X15, .Lsr_cmp
.Lsr_hit:
    ADD X0, X9, #1                 // id = slot + 1
    RET
.Lsr_scan_next:
    ADD X9, X9, #1
    B .Lsr_scan
.Lsr_new:
    ADR X10, src_table_count
    LDR X9, [X10]                  // new slot index
    CMP X9, #SRC_TABLE_MAX
    B.GE .Lsr_full
    MOV X12, #SRC_PATH_MAX         // clamp length to slot size
    CMP X1, X12
    B.LS .Lsr_len_ok
    MOV X1, X12
.Lsr_len_ok:
    ADR X10, src_table_lens
    STR X1, [X10, X9, LSL #3]      // store length
    MOV X12, #SRC_PATH_MAX
    MUL X12, X9, X12
    ADR X13, src_table_paths
    ADD X13, X13, X12              // dest slot
    MOV X14, X0
    MOV X15, X1
    CBZ X15, .Lsr_copied
.Lsr_copy:
    LDRB W2, [X14], #1
    STRB W2, [X13], #1
    SUB X15, X15, #1
    CBNZ X15, .Lsr_copy
.Lsr_copied:
    ADD X0, X9, #1                 // id = ++count
    ADR X10, src_table_count
    STR X0, [X10]
    RET
.Lsr_full:
    MOV X0, #0                     // table full -> 0 (word treated as no-source)
    RET

// make_absolute: X0 = path addr, X1 = path len -> X0 = path, X1 = len that SEE
// can re-open regardless of a later CWD change. An already-absolute path
// (leading '/') passes through unchanged. A relative path becomes
// getcwd()+'/'+path in abs_path_buf; if getcwd fails or the result would
// overflow, the original (relative) path is kept. Clobbers X0,X1,X9-X15.
make_absolute:
    STP X29, X30, [SP, #-16]!      // calls platform_getcwd via BL
    LDRB W9, [X0]
    CMP W9, #'/'
    B.EQ .Lma_done                 // already absolute -> unchanged
    STP X0, X1, [SP, #-16]!        // save rel addr/len across platform_getcwd
    ADR X0, abs_path_buf
    MOV X1, #ABS_PATH_MAX
    BL platform_getcwd            // -> X0 = bytes incl NUL, or -errno
    LDP X12, X13, [SP], #16       // X12 = rel addr, X13 = rel len
    CMP X0, #0
    B.LE .Lma_fail                // getcwd failed -> keep relative
    SUB X0, X0, #1                // X0 = cwd string length (drop NUL)
    ADD X9, X0, X13
    ADD X9, X9, #1                // total = cwd_len + '/' + rel_len
    CMP X9, #ABS_PATH_MAX
    B.GE .Lma_fail                // would overflow -> keep relative
    ADR X10, abs_path_buf
    ADD X11, X10, X0             // X11 = end of cwd
    MOV W9, #'/'
    STRB W9, [X11], #1
    MOV X14, X12                 // rel src
    MOV X15, X13                 // count
    CBZ X15, .Lma_built
.Lma_copy:
    LDRB W9, [X14], #1
    STRB W9, [X11], #1
    SUB X15, X15, #1
    CBNZ X15, .Lma_copy
.Lma_built:
    ADD X1, X0, X13             // abs len = cwd_len + rel_len
    ADD X1, X1, #1              //   + '/'
    ADR X0, abs_path_buf        // X0 = absolute path
    LDP X29, X30, [SP], #16
    RET
.Lma_fail:
    MOV X0, X12                 // restore the relative path
    MOV X1, X13
    LDP X29, X30, [SP], #16
    RET
.Lma_done:
    LDP X29, X30, [SP], #16
    RET

// src_finalize: X0 = end offset (next-line start within the current source).
// Fill Len for definitions completed on the line(s) just interpreted (HIDDEN
// defs are skipped, finalized on their own closing line; stops at a different
// source or an already-filled Len). Clobbers X9-X15. Preserves X19-X28.
src_finalize:
    STP X29, X30, [SP, #-16]!      // meta_from_entry is reached via BL
    MOV X12, X0                    // X12 = end
    MOV X9, X22                    // X9 = walk pointer = LATEST
.Lsf_loop:
    CBZ X9, .Lsf_done
    LDRB W10, [X9, #8]            // flags
    TST W10, #F_HIDDEN
    B.NE .Lsf_skip                // in-progress def -> leave for its closing line
    MOV X10, X9
    BL meta_from_entry            // X10 = meta (clobbers X11)
    LDRH W11, [X10]              // SrcId
    ADR X13, cur_source_id
    LDR X13, [X13]
    CMP X11, X13
    B.NE .Lsf_done                // different source -> done
    LDRH W11, [X10, #2]         // Len
    CBNZ X11, .Lsf_done          // already finalized -> done
    LDR W13, [X10, #4]          // Off (u32)
    SUB W13, W12, W13           // end - Off
    STRH W13, [X10, #2]         // store Len (u16)
.Lsf_skip:
    LDR X9, [X9]                  // follow link
    B .Lsf_loop
.Lsf_done:
    LDP X29, X30, [SP], #16
    RET

// (source-path) ( id -- c-addr u )  Resolved path for a source-id, or 0 0.
.global forth_source_path
forth_source_path:
    NEED 1
    MOV X0, X20                    // id
    CBZ X0, .Lsp_none
    ADR X9, src_table_count
    LDR X9, [X9]
    CMP X0, X9
    B.HI .Lsp_none                // id > count -> none
    SUB X1, X0, #1                // slot = id - 1
    MOV X9, #SRC_PATH_MAX
    MUL X9, X1, X9
    ADR X10, src_table_paths
    ADD X9, X10, X9               // X9 = path addr
    ADR X10, src_table_lens
    LDR X10, [X10, X1, LSL #3]    // X10 = len
    MOV X20, X9                   // replace id with c-addr
    PUSH X10                      // push len
    RET
.Lsp_none:
    MOV X20, XZR                 // c-addr = 0
    PUSH XZR                     // u = 0
    RET

// (cur-src) ( -- id )  The source-id INCLUDED is reading right now, 0 at the
// REPL. Saved and restored around every nested load, so it is the innermost
// file of the loads currently in progress — which is how core.fs's require
// cycle guard learns about a load that started here rather than through its
// own wrapper (the startup file, core.fs). Pair it with (source-path).
.global forth_cur_src
forth_cur_src:
    ADR X9, cur_source_id
    LDR X9, [X9]
    PUSH X9
    RET

// (find-meta) ( c-addr u -- xt off len srcid flag )
// Look up name (case-insensitive, skipping hidden words) and return its source
// metadata. flag = -1 found / 0 not found (other cells 0 when not found).
.global forth_find_meta
forth_find_meta:
    STP X29, X30, [SP, #-16]!      // meta_from_entry is reached via BL
    MOV X13, X20                   // X13 = u (name length)
    LDP X12, X20, [X19], #2*CELL   // X12 = c-addr
    BL name_lookup                 // X1 = the entry
    CBZ X1, .Lfm_notfound
    MOV X10, X1
    BL meta_from_entry            // X10 = meta (clobbers X11)
    LDUR X9, [X10, #-12]         // xt = CodePtr value (meta - 12)
    PUSH X9                       // xt
    LDR W9, [X10, #4]           // off (u32)
    PUSH X9                       // off
    LDRH W9, [X10, #2]          // len (u16)
    PUSH X9                       // len
    LDRH W9, [X10]              // srcid (u16)
    PUSH X9                       // srcid
    MOV X9, #-1
    PUSH X9                       // flag = found
    LDP X29, X30, [SP], #16
    RET
.Lfm_notfound:
    PUSH XZR                      // xt
    PUSH XZR                      // off
    PUSH XZR                      // len
    PUSH XZR                      // srcid
    PUSH XZR                      // flag = not found
    LDP X29, X30, [SP], #16
    RET

// ---------- Dictionary records ----------
// Where the dictionary is: everything a rollback has to put back, in one record.
// A record is taken at `:`, at `;`, at every prompt, by MARKER and at the start of
// the session. These two routines are the only code that knows what is in one, so
// a region with a pointer of its own is added here and nowhere else.
.equ DR_LATEST,  0
.equ DR_HERE,    8
.equ DR_STRINGS, 16
.equ DR_CODE,    24
.equ DR_HEADERS, 32
.equ DICT_RECORD, 5*CELL

// dict_save — note in the record at X16 where the dictionary is.  Clobbers X17.
// dict_anchor_save is for the anchor, which an error goes back to, and
// dict_open_save, for the start of a definition, for dict_open as well: that one
// stays while the definition is open, and the anchor moves on at every prompt.
// Both clobber X16 and X17.
dict_open_save:
    STP X29, X30, [SP, #-16]!
    ADR X16, dict_open
    BL dict_save
    LDP X29, X30, [SP], #16
.global dict_anchor_save
dict_anchor_save:
    ADR X16, dict_anchor
dict_save:
    ADR X17, string_here
    LDR X17, [X17]
    STR X17, [X16, #DR_STRINGS]
    ADR X17, data_here
    LDR X17, [X17]
    STR X17, [X16, #DR_HERE]
    ADR X17, header_here
    LDR X17, [X17]
    STR X17, [X16, #DR_HEADERS]
    STR X21, [X16, #DR_CODE]
    STR X22, [X16, #DR_LATEST]
    RET

// dict_restore — put the dictionary back to the record at X16, or for
// dict_anchor_restore to the anchor. The headers above the record's go out of the chains
// first, while everything still says that they are there: the next word is built
// over them. They were added in the order of their addresses, so in each chain
// they are the first ones. A built-in word is below the header region.
// LATEST goes last: until it does, an open
// definition is still seen to be open. Clobbers X10, X17, and the second X16.
// The fault handler calls it too, and moves X21 and X22 on to where they resume.
//
// A record can also be ahead: a fault right after (session-restore) goes back to the
// anchor of the prompt, and what was forgotten is there again. Then the chains are
// made anew from the list.
.global dict_anchor_restore
dict_anchor_restore:
    ADR X16, dict_anchor
dict_restore:
    STP X29, X30, [SP, #-64]!
    STP X9, X11, [SP, #16]
    STP X12, X13, [SP, #32]
    STR X14, [SP, #48]
    LDR X17, [X16, #DR_HEADERS]
    ADR X9, header_here
    LDR X9, [X9]
    CMP X17, X9
    CSET W12, HI                    // X12 = the record is ahead
    CBNZ X12, 4f
    ADR X9, dict_chains
    LDR X9, [X9]
    ADD X11, X9, #CHAINS*CELL
1:  LDR X10, [X9]
2:  CMP X10, X17
    B.LO 3f                         // it stays, or that is the end of the chain
    LDUR X10, [X10, #-CELL]
    B 2b
3:  STR X10, [X9], #CELL
    CMP X9, X11
    B.NE 1b
4:  ADR X17, string_here
    LDR X10, [X16, #DR_STRINGS]
    STR X10, [X17]
    ADR X17, data_here
    LDR X10, [X16, #DR_HERE]
    STR X10, [X17]
    ADR X17, header_here
    LDR X10, [X16, #DR_HEADERS]
    STR X10, [X17]
    LDR X21, [X16, #DR_CODE]
    LDR X22, [X16, #DR_LATEST]
    CBZ X12, 5f
    BL chains_fill
5:  LDR X14, [SP, #48]
    LDP X12, X13, [SP, #32]
    LDP X9, X11, [SP, #16]
    LDP X29, X30, [SP], #64
    RET

// ---------- build_header (internal helper) ----------
// Parse the next word and create a dictionary header, in the header region.
// Notes where the dictionary is for error recovery, updates LATEST to new entry.
// Entry is marked HIDDEN — caller must clear it when done.
// On return: header_here is behind the header, X21 = where its code goes, X22 = the new
// entry (LATEST).
// Uses X23-X26 internally (caller must save if needed).
// Returns: X0=0 on success, X0=1 on error (empty name). A full region does not return.
//
// Dictionary entry layout. The entry's address is that of Link, and the chain link
// is in front of it:
//   [Chain:8]
//   [Link:8] [Flags+Len:1] [Flags2:1] [Name:N] [.balign 8] [CodePtr:8] [CodeLen:4]
//   [SrcId:2] [Len:2] [Off:4] [Body:4]
// and behind that, for a short colon word, what it is made of (body_keep).
// That is a whole number of cells, and the next header follows at once: the region
// holds nothing else. HERE does not move. The code is in the code region, and
// CodePtr says where. It starts on a multiple of 16, so that where a word falls in a cache line depends on
// the words before it by whole steps only.
build_header:
    STP X29, X30, [SP, #-16]!
    LDRB W9, [X22, #8]             // a definition still open?
    TST W9, #F_HIDDEN
    B.NE .Lbh_open_named

    BL dict_open_save               // where an error goes back to

    // Parse name
    BL forth_parse_word             // ( -- c-addr u )
    POP X24                        // X24 = u (name length)
    POP X23                        // X23 = c-addr

    CBZ X24, .Lbh_err

    // Redefinition warning. Two forms, one question: does this name already
    // mean something the reader of this definition may not know about?
    //   at the prompt:  "redefined foo " inline (gforth's text), for any hit;
    //   inside a file:  "lib.fs:12: redefined foo (was in other.fs)" on stderr,
    //                   only when the earlier definition came from ELSEWHERE.
    // core.fs at boot is exempt outright (boot_load): it redefines assembly
    // words on purpose, and skipping the scan keeps startup free of it.
    ADR X9, boot_load
    LDR X9, [X9]
    CBNZ X9, .Lbh_build
    ADR X9, redef_quiet             // :e armed a one-shot skip?
    LDR X10, [X9]
    CBZ X10, .Lbh_dowarn
    STR XZR, [X9]                   // consume it
    B .Lbh_build
.Lbh_dowarn:
    STP X23, X24, [SP, #-16]!       // keep the name across find/write
    // "A file is loading" is in_load, not cur_source_id -- that is SEE metadata
    // from a 64-entry table, and answers 0 once full.
    ADR X9, in_load
    LDR X9, [X9]
    CBZ X9, .Lbh_prompt
    // A file is loading. Quiet when the earlier definition is this file's own
    // (a reload, a module replay, a second definition further down), and when
    // it has no file at all: srcid 0 is a word typed at the prompt -- saving
    // typed work to a module and loading it back must stay silent -- or a word
    // from past the 64-file source table, which cannot be told from one.
    PUSH X23                        // push c-addr
    PUSH X24                        // push u
    BL forth_find_meta              // ( xt off len srcid flag )
    MOV X9, X20                     // flag
    LDR X2, [X19]                   // srcid
    DROPN 5
    CBZ X9, .Lbh_checked            // a new name
    CBZ X2, .Lbh_checked            // typed, or unnameable
    ADR X9, cur_source_id
    LDR X9, [X9]
    CMP X2, X9
    B.EQ .Lbh_checked               // this file's own
    LDP X0, X1, [SP]                // the name, as the file spells it
    BL redef_load_warn              // X2 = where the earlier one came from
    B .Lbh_checked
.Lbh_prompt:
    PUSH X23                        // push c-addr for find
    PUSH X24                        // push u
    BL forth_find                   // hit: ( xt flag )  miss: ( c-addr u 0 )
    POP X9                          // pop flag
    CBZ X9, .Lbh_fresh
    DROPN 1                         // drop xt
    ADR X0, msg_redefined
    MOV X1, #msg_redefined_len
    BL platform_write
    LDP X23, X24, [SP]              // the name, as the user typed it
    MOV X0, X23
    MOV X1, X24
    BL platform_write
    ADR X0, msg_one_space
    MOV X1, #1
    BL platform_write
    B .Lbh_checked
.Lbh_fresh:
    DROPN 2                         // drop ( c-addr u ) — find keeps a miss
.Lbh_checked:
    LDP X23, X24, [SP], #16
    B .Lbh_build

// redef_load_warn: a file being loaded redefines a word that came from
// somewhere else. One line, on stderr so a script's own output stays clean:
//     <file>:<line>: redefined <name> (was built in)
//     <file>:<line>: redefined <name> (was in <other file>)
// <file>:<line>: is the prefix load errors use. The line is assembled first and
// written once, so it cannot interleave with anything else on the terminal.
// In: X0 = name, X1 = its length, X2 = the earlier definition's srcid
//     (65535 = an assembly primitive, otherwise a source-table id >= 1).
// Each distinct note prints once per session (see the key below).
// Clobbers X0-X3, X8-X15.
redef_load_warn:
    STP X29, X30, [SP, #-16]!
    MOV X14, X0                     // X14 = name
    MOV X15, X1                     // X15 = name length
    MOV X3, X2                      // X3 = earlier srcid
    // Once per session. A module reload forgets the session and replays its
    // file, so without this every `reload` -- and `edit` reloads twice --
    // repeated every note the file had ever earned. The key is what the note
    // says: this name (folded to lower case), where the earlier definition
    // came from, and the file now loading. FNV-1a, 64 bits. A collision added
    // to the file later has a new key, and is reported on the next reload.
    MOV X9, #0x2325                 // offset basis 0xcbf29ce484222325
    MOVK X9, #0x8422, LSL #16
    MOVK X9, #0x9ce4, LSL #32
    MOVK X9, #0xcbf2, LSL #48
    MOV X10, #0x1b3                 // prime 0x100000001b3
    MOVK X10, #0x100, LSL #32
    MOV X11, X14
    MOV X12, X15
.Lrw_hash:
    CBZ X12, .Lrw_hashed
    LDRB W13, [X11], #1
    CMP W13, #'A'
    B.LO .Lrw_hash_c
    CMP W13, #'Z'
    B.HI .Lrw_hash_c
    ORR W13, W13, #0x20
.Lrw_hash_c:
    EOR X9, X9, X13
    MUL X9, X9, X10
    SUB X12, X12, #1
    B .Lrw_hash
.Lrw_hashed:
    EOR X9, X9, X3
    MUL X9, X9, X10
    ADR X11, cur_source_id
    LDR X11, [X11]
    EOR X9, X9, X11
    MUL X9, X9, X10
    CMP X9, #0                      // 0 marks an empty slot
    CINC X9, X9, EQ
    ADR X11, redef_seen
    MOV X12, #REDEF_SEEN_MAX
.Lrw_seen:
    LDR X13, [X11], #8
    CMP X13, X9
    B.EQ .Lrw_out                   // said already
    SUBS X12, X12, #1
    B.NE .Lrw_seen
    ADR X11, redef_seen_n           // remember it; the oldest goes when full
    LDR X12, [X11]
    ADR X13, redef_seen
    STR X9, [X13, X12, LSL #3]
    ADD X12, X12, #1
    AND X12, X12, #(REDEF_SEEN_MAX - 1)
    STR X12, [X11]
    ADR X9, redef_buf               // X9 = write cursor, throughout
    ADR X10, file_name_addr
    LDR X10, [X10]
    ADR X11, file_name_len
    LDR X11, [X11]
    CMP X11, #REDEF_FILE_MAX
    B.LS .Lrw_file
    MOV X11, #REDEF_FILE_MAX
.Lrw_file:
    BL .Lrw_copy
    MOV W12, #':'
    STRB W12, [X9], #1
    ADR X10, file_line_num          // decimal, most significant digit first
    LDR X10, [X10]
    MOV X13, #10
    MOV X11, #0                     // digits pushed
.Lrw_digit:
    UDIV X12, X10, X13
    MSUB X8, X12, X13, X10          // X8 = X10 mod 10
    ADD X8, X8, #'0'
    STR X8, [SP, #-16]!
    ADD X11, X11, #1
    MOV X10, X12
    CBNZ X10, .Lrw_digit
.Lrw_emit:
    LDR X8, [SP], #16
    STRB W8, [X9], #1
    SUBS X11, X11, #1
    B.NE .Lrw_emit
    ADR X10, msg_redef_load
    MOV X11, #msg_redef_load_len
    BL .Lrw_copy
    MOV X10, X14
    MOV X11, X15
    CMP X11, #F_LENMASK             // the header keeps no more of it than this
    B.LS .Lrw_name
    MOV X11, #F_LENMASK
.Lrw_name:
    BL .Lrw_copy
    MOV X8, #65535
    CMP X3, X8
    B.EQ .Lrw_builtin
    ADR X8, src_table_count
    LDR X8, [X8]
    CMP X3, X8
    B.HI .Lrw_builtin               // not a registered id: claim no file
    ADR X10, msg_redef_wasin
    MOV X11, #msg_redef_wasin_len
    BL .Lrw_copy
    SUB X3, X3, #1                  // slot = id - 1
    ADR X8, src_table_lens
    LDR X11, [X8, X3, LSL #3]       // X11 = path length
    MOV X8, #SRC_PATH_MAX
    MUL X8, X3, X8
    ADR X10, src_table_paths
    ADD X10, X10, X8                // X10 = absolute path
    ADD X12, X10, X11               // X12 = one past its end
    MOV X13, X12
.Lrw_base:                          // back up to the last '/': the base name
    CMP X13, X10
    B.EQ .Lrw_base_done
    LDRB W8, [X13, #-1]
    CMP W8, #'/'
    B.EQ .Lrw_base_done
    SUB X13, X13, #1
    B .Lrw_base
.Lrw_base_done:
    SUB X11, X12, X13               // X11 = base name length
    MOV X10, X13
    CMP X11, #REDEF_FILE_MAX
    B.LS .Lrw_other
    MOV X11, #REDEF_FILE_MAX
.Lrw_other:
    BL .Lrw_copy
    MOV W12, #')'
    STRB W12, [X9], #1
    B .Lrw_send
.Lrw_builtin:
    ADR X10, msg_redef_builtin
    MOV X11, #msg_redef_builtin_len
    BL .Lrw_copy
.Lrw_send:
    MOV W12, #'\n'
    STRB W12, [X9], #1
    ADR X0, redef_buf
    SUB X1, X9, X0
    BL platform_write_err
.Lrw_out:
    LDP X29, X30, [SP], #16
    RET
// Append X11 bytes from X10 at the cursor X9. Clobbers X10-X12.
.Lrw_copy:
    CBZ X11, .Lrw_copied
    LDRB W12, [X10], #1
    STRB W12, [X9], #1
    SUB X11, X11, #1
    B .Lrw_copy
.Lrw_copied:
    RET

// build_header_anon: build_header with an EMPTY name (for :NONAME). A zero-
// length name is unfindable — find/(nt-by-name) compare lengths first and
// every token has length >= 1 — so the entry exists only for its metadata.
build_header_anon:
    STP X29, X30, [SP, #-16]!
    LDRB W9, [X22, #8]             // a definition still open?
    TST W9, #F_HIDDEN
    B.NE .Lbh_open
    BL dict_open_save
    MOV X24, #0                    // name length 0
    MOV X23, #0                    // no name bytes (copy loop is skipped)

.Lbh_build:
    CHECK_HEADER HEADER_MAX

    // Clamp name length
    CMP X24, #F_LENMASK
    B.LS .Lbh_len_ok
    MOV X24, #F_LENMASK
.Lbh_len_ok:

    // X10 is header_here until all of the header is written.
    ADR X10, header_here
    LDR X10, [X10]
    ADD X10, X10, #CELL             // the chain link is written last

    // Write link pointer
    MOV X25, X10                    // X25 = new entry address
    STR X22, [X10], #CELL

    // Write flags+len byte (HIDDEN | length)
    MOV W9, W24
    ORR W9, W9, #F_HIDDEN
    STRB W9, [X10], #1

    // Write Flags2 byte (type = 0, plain code; the defining word retags after)
    STRB WZR, [X10], #1

    // Write name (lowercase)
    MOV X26, X24
.Lbh_name:
    CBZ X26, .Lbh_name_done
    LDRB W9, [X23], #1
    CMP W9, #'A'
    B.LO .Lbh_store
    CMP W9, #'Z'
    B.HI .Lbh_store
    ADD W9, W9, #0x20
.Lbh_store:
    STRB W9, [X10], #1
    SUB X26, X26, #1
    B .Lbh_name

.Lbh_name_done:
    // Align to 8
    ADD X10, X10, #7
    AND X10, X10, #~7

    // Write code pointer — where the next code goes
    ADD X21, X21, #15
    AND X21, X21, #~15
    STR X21, [X10], #CELL

    // Write code_len placeholder (0), save its address
    ADR X9, colon_code_len_addr
    STR X10, [X9]
    STR WZR, [X10], #4

    // Write source metadata: SrcId/Off from the current source context (set by
    // forth_included; 0/0 at the REPL). Len stays 0 until the definition's span
    // is finalized at end of line.
    ADR X9, cur_source_id
    LDR X9, [X9]
    STRH W9, [X10]                 // SrcId:2
    STRH WZR, [X10, #2]           // Len:2 (filled at finalize)
    ADR X9, cur_line_off
    LDR X9, [X9]
    STR W9, [X10, #4]            // Off:4
    STR WZR, [X10, #SRC_META_BYTES] // not a short word, until `;` says so (body_keep)
    ADD X10, X10, #SRC_META_BYTES+4 // past metadata, to a cell boundary
    ADR X9, header_here
    STR X10, [X9]

    // Update LATEST, and put it at the start of its chain. That store comes last:
    // another thread can find the header from there on, and before header_here is
    // past it a Ctrl-C would leave it where the next one is built. The release is for
    // that thread: whoever gets the address sees what is in the header.
    ADD X12, X25, #10
    MOV X13, X24
    BL name_chain                  // X9 = the cell that starts it
    LDR X10, [X9]
    STUR X10, [X25, #-CELL]
    MOV X22, X25                   // LATEST = new entry (still HIDDEN)
    STLR X25, [X9]

    MOV X0, #0                     // success
    LDP X29, X30, [SP], #16
    RET

.Lbh_err:
    MOV X0, #1                     // error
    LDP X29, X30, [SP], #16
    RET

// A definition is still open: LATEST is hidden, and its code is being compiled at
// the code pointer. The code of a second word would land in the MIDDLE of that code,
// and `;` would clear HIDDEN on the newcomer instead of on the
// word being defined, stranding it hidden and unreachable forever.
//
// Refuse before touching dict_anchor and dict_open, or the recovery anchor moves
// to a point the rollback must never return to.
//
// STATE is not the test: `[` interprets inside an open definition, so a nested
// `create` or an `include` there sees state = 0 while a definition is very much
// open. The HIDDEN bit is what actually says "a definition is in progress".
// Refusing has to ABORT THE LINE, not report and return. Returning leaves the
// interpreter parsing what was meant to be the definition: first its name (a
// name that already exists then gets EXECUTED), and then its body one token at
// a time -- `: x canary ;` ran `canary`. Same cure as .Ltick_not_found above:
// set the token and the wording, then longjmp. No LDP epilog -- the longjmp
// abandons this frame with the rest.
//
// Named defining words parse their name first, so the report can name it and
// the name does not survive into the input stream.
.Lbh_open_named:
    BL forth_parse_word            // ( -- c-addr u )
    MOV X9, X20                    // u
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]                  // c-addr
    ADR X10, err_token_addr
    STR X9, [X10]
    DROPN 2                        // discard the name
    B .Lbh_open_raise

// :NONAME parses nothing, so err_token is still ":noname" -- exactly right.
.Lbh_open:
.Lbh_open_raise:
    ADR X9, msg_def_open
    ADR X10, err_pfx_addr
    STR X9, [X10]
    MOV X9, #msg_def_open_len
    ADR X10, err_pfx_len
    STR X9, [X10]
    // .Lcf_abort, NOT .Lcf_longjmp -- see the x86 mirror. The bare longjmp
    // leaves the open definition's header as LATEST and HIDDEN, after which
    // this guard refuses every later definition and the session can never
    // define another word.
    B .Lcf_abort

// ---------- COLON (Forth-level) ----------
// ( -- )
// Parse the next word, create a dictionary header, and enter
// compile mode.  The new entry is marked HIDDEN until ; completes it.
.global forth_colon
forth_colon:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!

    BL build_header
    CBNZ X0, .Lcolon_done          // error → bail

    // Compile prolog (STP X29, X30, [SP, #-16]!)
    BL compile_prolog

    TAIL_RESET
    ADR X9, body_count              // nothing in it so far (body_ref)
    STP XZR, X21, [X9]              // and body_at
    STR XZR, [X9, #16]              // body_kinds
    // Save data stack depth for control-flow balance check in ;
    ADR X9, colon_dsp
    STR X19, [X9]

    // Enter compile mode
    ADR X9, state
    MOV X10, #1
    STR X10, [X9]

.Lcolon_done:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- SEMICOLON (Forth-level, IMMEDIATE) ----------
// ( -- )
// End a colon definition: compile RET, fill code_len, clear HIDDEN,
// return to interpret mode.
//
.global forth_semicolon
forth_semicolon:
    // Guard: a definition must be open. That is LATEST's HIDDEN bit and not
    // STATE, which `[` makes 0 inside a definition: a word that postpones `;`
    // ends the definition from there too. STATE alone counts as well, for a
    // program that set it with nothing open.
    LDRB W9, [X22, #8]
    TST W9, #F_HIDDEN
    B.NE .Lsemi_open
    ADR X9, state
    LDR X9, [X9]
    CBZ X9, .Lsemi_err
.Lsemi_open:

    // Check control-flow stack balance: DSP must match what : saved
    ADR X9, colon_dsp
    LDR X9, [X9]
    CMP X19, X9
    B.NE .Lsemi_unbalanced

    STP X29, X30, [SP, #-16]!

    ADR X9, body_at                 // is there anything in it that was not noted?
    LDR X9, [X9]
    CMP X9, X21
    B.EQ 1f
    BL body_none
1:
    // Compile the return, which releases the frame first, then forget the names:
    // the list is per-definition, and a leftover would silently rename words in
    // the next.
    MOV X1, #1
    BL compile_return
    ADR X9, locals_count
    STR XZR, [X9]

    // Its size is final. IF, WHILE, UNTIL and ?DO branch 1 MB at most (.Lpf_19bit),
    // and none of them leaves its definition, so this one test covers them all.
    ADR X9, colon_code_len_addr
    LDR X9, [X9]
    CBZ X9, 1f
    LDR X9, [X9, #-CELL]
    SUB X9, X21, X9
    MOV X10, #MAX_DEFINITION
    CMP X9, X10
    B.HI .Lsemi_too_long
1:

    // Nothing in it reached past its own return address: say so in the header,
    // and let its own tail recursions jump. The list needs that only of the code it is
    // of (body_does).
    ADR X9, tail_unclean
    LDR X9, [X9]
    CMP X9, #1
    B.EQ .Lsemi_unclean
    LDRB W10, [X22, #8]             // LATEST is the word being ended, unless
    TST W10, #F_HIDDEN              //   STATE was set by hand with none open
    B.EQ .Lsemi_unclean
    CMP X9, #UNCLEAN_RS
    B.EQ .Lsemi_rstack
    BL body_keep
    ADR X9, tail_unclean
    LDR X9, [X9]
    CBNZ X9, .Lsemi_unclean
    LDRB W9, [X22, #9]
    ORR W9, W9, #F2_CLEAN
    STRB W9, [X22, #9]
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, .Lsemi_unclean
    BL tail_self_exits
    BL tail_no_frame
    B .Lsemi_unclean
.Lsemi_rstack:                      // >R and the like, that leave its frame alone. It is no
    ADR X9, optimize                //   clean word, but if it calls nothing it can do
    LDR X9, [X9]                    //   without one
    CBZ X9, .Lsemi_unclean
    ADR X9, rs_lost                 // is the count of what it has there right?
    LDR X9, [X9]
    CBNZ X9, .Lsemi_unclean
    BL tail_no_frame
.Lsemi_unclean:
    TAIL_RESET

    // Calculate code length and write it (skip for :NONAME)
    ADR X9, colon_code_len_addr
    LDR X9, [X9]                    // X9 = code_len field address
    CBZ X9, .Lsemi_noname           // :NONAME has no code_len field
    LDR X10, [X9, #-CELL]           // X10 = code start, from CodePtr
    SUB X11, X21, X10               // X11 = code length
    STR W11, [X9]                   // write code_len (32-bit)

    // Flush I-cache for compiled code (I-cache/D-cache not coherent on ARM64)
    MOV X0, X10                     // start = code start
    MOV X1, X21                     // end = the code pointer
    BL platform_flush_icache

    // Clear HIDDEN flag on new entry (LATEST + 8 is flags byte)
    LDRB W9, [X22, #8]
    AND W9, W9, #~F_HIDDEN
    STRB W9, [X22, #8]
    B .Lsemi_done

.Lsemi_noname:
    // Flush I-cache for :NONAME compiled code
    ADR X9, dict_open
    LDR X0, [X9, #DR_CODE]          // start = where the last definition's ends
    MOV X1, X21                     // end = the code pointer
    BL platform_flush_icache

.Lsemi_done:
    // Return to interpret mode
    ADR X9, state
    STR XZR, [X9]

    // A completed definition is a consistent recovery point: a later guard
    // fault rolls the dictionary back to here, not to before this definition
    // (build_header's entry snapshot covers a fault DURING one).
    BL dict_anchor_save

    LDP X29, X30, [SP], #16
    RET

.Lsemi_too_long:
    ADR X9, msg_too_long
    MOV X10, #msg_too_long_len
    B .Lsemi_refuse
.Lsemi_unbalanced:
    ADR X9, msg_unbalanced
    MOV X10, #msg_unbalanced_len
.Lsemi_refuse:
    // X9 and X10 = what is wrong with it. Report through the standard protocol
    // (err_pfx + err_token) rather than printing here, so a load gets its "file:line:"
    // prefix -- and that same error return STOPS the load. This label used to
    // print bare and RET, so the file went on loading against a word that
    // never got defined: one missing THEN reported with no location at all,
    // then a second, unrelated-looking "? name" wherever it was first used,
    // dozens of lines away. (Found 2026-08-11 in a large program: line 167
    // was the typo, line 213 was the only line number printed.)
    ADR X11, err_pfx_addr
    STR X9, [X11]
    ADR X11, err_pfx_len
    STR X10, [X11]

    // Name the definition, copied OUT of the partial header -- .Lcf_abort drops
    // that header and the next one goes over it, so err_token must not point into
    // reclaimed space. Two guards: F_HIDDEN, because only a header we opened is
    // ours to name, and a non-zero length, because :NONAME builds a real hidden
    // header too (type T_NONAME) with an EMPTY name -- without that test an
    // anonymous definition reported a bare "unresolved control flow: ". Either
    // way it falls back to whatever the interpreter parsed, which is `;`.
    // Name bytes start at +10: the flags byte is at +8 and Flags2 at +9.
    LDRB W9, [X22, #8]
    TST W9, #F_HIDDEN
    B.EQ .Lcf_abort
    AND X9, X9, #F_LENMASK
    CBZ X9, .Lcf_abort              // anonymous -- no name to give
    ADR X10, err_token_len
    STR X9, [X10]
    ADD X10, X22, #10               // source: the name bytes
    ADR X11, err_name_buf
    ADR X12, err_token_addr
    STR X11, [X12]
.Lsemi_ub_copy:
    LDRB W12, [X10], #1
    STRB W12, [X11], #1
    SUBS X9, X9, #1
    B.NE .Lsemi_ub_copy
    B .Lcf_abort                    // performs the identical rollback this
                                    //   label used to open-code

.Lsemi_err:
    // ; reached with nothing to end. The outer interpreter rejects a typed one
    // before here (F_COMPILE_ONLY on dict_semicolon, "compile only"); this is
    // the backstop for the paths that bypass that check, notably ' ; EXECUTE
    // and a word that postpones it.
    // Do nothing: compiling a RET at the code pointer would corrupt whatever is there.
    RET

// ---------- IMMEDIATE (Forth-level) ----------
// ( -- )
// Set the IMMEDIATE flag on the most recent dictionary entry.
.global forth_immediate
forth_immediate:
    LDRB W9, [X22, #8]
    ORR W9, W9, #F_IMMEDIATE
    STRB W9, [X22, #8]
    RET

// ---------- TICK (Forth-level, IMMEDIATE) ----------
// ( "<spaces>name" -- xt )
// Parse the next word and look it up in the dictionary.
// In interpret mode: pushes xt to stack.
// In compile mode: compiles xt as a literal (acts like ['] in std Forth).
.global forth_tick
forth_tick:
    STP X29, X30, [SP, #-16]!
    BL forth_parse_word             // ( -- c-addr u )
    BL forth_find                   // ( c-addr u -- xt flag | c-addr u 0 )

    // Check if found (flag != 0)
    MOV X9, X20                    // X9 = flag (top)
    CBZ X9, .Ltick_not_found

    // Found — drop flag, leave xt on top
    DROPN 1                        // drop flag, xt is now on top

    // If compiling, compile xt as a literal
    ADR X9, state
    LDR X9, [X9]
    CBZ X9, .Ltick_done             // interpreting -> leave on stack

    // Compiling — pop xt and compile as literal
    POP X0
    BL compile_literal
.Ltick_done:
    LDP X29, X30, [SP], #16
    RET

.Ltick_not_found:
    // Not found — report "? name" and abort the line. (This used to push 0
    // silently; EXECUTE or CATCH would then jump through it: segfault.)
    // No LDP epilog: both longjmp targets abandon this frame with the rest.
    DROPN 1                         // drop 0 flag
    MOV X9, X20                     // u
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]                   // c-addr
    ADR X10, err_token_addr
    STR X9, [X10]
    DROPN 2                         // drop c-addr u
    // Abandon the definition if one is open. STATE alone cannot decide -- `[`
    // interprets INSIDE an open definition -- so also check LATEST's hidden
    // bit, the same pair the ` ok` suppression and dict_full's rollback use.
    ADR X9, state
    LDR X9, [X9]
    CBNZ X9, .Lcf_abort             // compiling: abandon the definition
    LDRB W9, [X22, #8]              // LATEST flags
    TST W9, #F_HIDDEN               // definition open but interpreting?
    B.EQ .Lcf_longjmp
    // ...but only the OUTERMOST interpret_line may abandon it, for the reason
    // spelled out at .Lil_err_maybe_abort. This route is `'` failing to find a
    // name.
    ADR X9, il_sp
    LDR X9, [X9]
    LDR X9, [X9]                    // previous il_sp: 0 only at the top level
    CBNZ X9, .Lcf_longjmp
    B .Lcf_abort

// ---------- INTERPRET-LINE ----------
// ( -- ) Returns status in X0: 0=success, 1=error
// Caller must set source_addr, source_len, to_in before calling.
// On error: saves offending token in err_token_addr/err_token_len,
//           resets STATE and restores LATEST and the pointers if compiling.
// On success: cleans up stack, returns 0.
// interpret_more is the same for the next line of a file: nothing of the program's
// has run since the last one, so what is known of the stack still holds, and what waits
// at the end of a line waits on. walk_lines writes it out behind the last.
.global forth_interpret_line
forth_interpret_line:
    ADR X9, depth_at
    STR XZR, [X9]
    MOV X9, #1
    B 1f
interpret_more:
    MOV X9, #0                      // does nothing wait at the end of this line?
1:  STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    STP X27, X28, [SP, #-16]!
    // Save previous il_sp for nesting (EVALUATE inside INCLUDED etc.), and X9.
    // il_sp points at the first of the two.
    ADR X11, il_sp
    LDR X10, [X11]                  // X10 = old il_sp
    STP X10, X9, [SP, #-16]!
    MOV X10, SP
    STR X10, [X11]                  // il_sp = current SP

.Lil_loop:
    BL forth_parse_word             // ( -- c-addr u )

    // End of line? (u == 0)
    MOV X9, X20                     // u is on top
    CBZ X9, .Lil_done

    // Remember the token before FIND consumes it, so any error site below can
    // name it, and reset the wording to the default -- that reset is what stops
    // one error's wording leaking onto the next.
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]                   // c-addr
    ADR X10, err_token_addr
    STR X9, [X10]
    ADR X9, err_pfx_question
    ADR X10, err_pfx_addr
    STR X9, [X10]
    MOV X9, #err_pfx_question_len
    ADR X10, err_pfx_len
    STR X9, [X10]

    // A local in scope beats the dictionary -- that is what "locals shadow"
    // means, and it has to happen BEFORE find, or `{: i :}` would still get the
    // DO loop index. Gated on compiling AND a non-empty list, so a definition
    // that declares no locals pays one compare against zero.
    ADR X9, state
    LDR X9, [X9]
    CBZ X9, .Lil_not_local
    ADR X9, locals_count
    LDR X9, [X9]
    CBZ X9, .Lil_not_local
    BL locals_lookup                // X0 = index, or -1; args left on the stack
    CMN X0, #1
    B.EQ .Lil_not_local
    DROPN 2                         // drop c-addr u
    BL compile_local_fetch
    B .Lil_loop
.Lil_not_local:

    // FIND ( c-addr u -- xt flag | c-addr u 0 )
    BL forth_find

    // Found? (flag != 0)
    MOV X9, X20                     // flag is on top
    CBZ X9, .Lil_try_number

    // Found — top = flag, second = xt
    // Flags: 1=IMMEDIATE, -1=normal, -2=COMPILE_ONLY, 2=IMMEDIATE+COMPILE_ONLY
    // If interpreting (STATE==0): execute, but reject compile-only (flag==-2 or 2)
    // If compiling: IMMEDIATE (flag==1 or 2) → execute, else compile
    ADR X10, state
    LDR X10, [X10]
    CBZ X10, .Lil_found_interpret   // interpreting → check compile-only

    // Compiling — check IMMEDIATE flag (flag==1 or flag==2)
    MOV X9, X20
    CMP X9, #1
    B.EQ .Lil_immediate             // IMMEDIATE → execute
    CMP X9, #2
    B.EQ .Lil_immediate             // IMMEDIATE+COMPILE_ONLY → execute

    // Normal word in compile mode — compile a reference to it. X1 is still the
    // header forth_find left there.
    DROPN 1                         // drop flag
    POP X0                          // pop xt into X0
    BL body_ref
    BL compile_ref
    ADR X9, body_at
    STR X21, [X9]
    B .Lil_loop

    // An immediate word can do anything: lay down code, compile a
    // branch. So what is waiting is written out first, and nothing waits while a
    // program's own code runs. The few with F2_WAITS see to it themselves, and
    // wait_direct tells them that it was the interpreter that ran them.
    //
    // Where a program's code has run, a branch of its own may land, so nothing is
    // known of the stack there (depth_step). J is a word of ours that only
    // pushes, and those with F2_WAITS see to that too.
    //
    // It also ends the list of what the definition is made of (body_none), but for a
    // comment, which adds nothing, and `;`, which wants the list.
.Lil_immediate:
    LDRB W9, [X1, #9]               // X1 = header, from forth_find
    TST W9, #F2_WAITS
    B.NE 1f
    ADRP X9, dict_loop              // LOOP sees to the waiting too (carry_loop)
    ADD X9, X9, :lo12:dict_loop
    CMP X1, X9
    B.EQ 4f
    ADRP X9, dict_semicolon
    ADD X9, X9, :lo12:dict_semicolon
    CMP X1, X9
    B.NE 2f
    BL whole_end                    // with all of it in one block, it needs no frame
2:  ADR X9, carry_on
    STR XZR, [X9]
    BL body_flush                   // keeps X1
    ADRP X9, dict_semicolon
    ADD X9, X9, :lo12:dict_semicolon
    CMP X1, X9
    B.EQ .Lil_found_execute
    BL body_none                    // so does this
    ADRP X9, dict_j
    ADD X9, X9, :lo12:dict_j
    CMP X1, X9
    B.NE .Lil_found_execute
    DROPN 1                         // drop flag
    BL forth_execute
    B .Lil_loop
1:  ADRP X9, dict_paren
    ADD X9, X9, :lo12:dict_paren
    CMP X1, X9
    B.EQ 3f
    ADRP X9, dict_backslash
    ADD X9, X9, :lo12:dict_backslash
    CMP X1, X9
    B.EQ 3f
4:  BL body_none
3:  ADR X9, wait_direct
    MOV X10, #1
    STR X10, [X9]
    DROPN 1                         // drop flag
    BL forth_execute
    ADR X9, wait_direct
    STR XZR, [X9]
    B .Lil_loop

.Lil_found_interpret:
    // Interpreting — reject compile-only words (flag == -2 or flag == 2)
    MOV X9, X20
    CMN X9, #2                      // compare with -2
    B.EQ .Lil_compile_only
    CMP X9, #2
    B.EQ .Lil_compile_only
    // Fall through to execute

.Lil_found_execute:
    DROPN 1                         // drop flag
    BL forth_execute                // pops xt and jumps
    ADR X9, depth_at
    STR XZR, [X9]
    B .Lil_loop

.Lil_try_number:
    // Not in dictionary — drop 0 flag, try NUMBER
    DROPN 1                         // drop 0 flag ( c-addr u )

    // NUMBER ( c-addr u -- n true | c-addr u false )
    BL forth_number

    MOV X9, X20                     // top = true/false flag
    CBZ X9, .Lil_not_found

    // Parsed — drop true flag, number is on stack
    DROPN 1                         // drop true flag

    // If compiling, compile the number as a literal
    ADR X9, state
    LDR X9, [X9]
    CBZ X9, .Lil_loop               // interpreting → leave n on stack

    // Compiling — compile literal
    POP X0                          // pop number into X0
    BL body_number
    BL compile_number               // push the number; nothing reads it back
    ADR X9, body_at
    STR X21, [X9]
    B .Lil_loop

.Lil_not_found:
    // Neither word nor number — error
    DROPN 1                         // drop false flag ( c-addr u )

    // Save offending token info for caller to report
    MOV X9, X20                     // u (top)
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]                   // c-addr (second)
    ADR X10, err_token_addr
    STR X9, [X10]
    DROPN 2                         // clean up c-addr and u

    // If a definition is open, abort it. Not STATE alone: `[` interprets inside
    // an open definition, and gating on STATE left `: foo [ nosuchword` with a
    // live partial header, so the next `:` was refused and only `] ;` could
    // recover -- while the same typo OUTSIDE a bracket abandoned it cleanly.
.Lil_err_maybe_abort:               // shared: every error exit that may have a
    ADR X9, state                   // definition open behind it comes here
    LDR X10, [X9]
    CBNZ X10, .Lil_err_abort
    LDRB W10, [X22, #8]             // LATEST flags
    TST W10, #F_HIDDEN              // definition open but interpreting?
    B.EQ .Lil_err_return
    // On THIS route -- STATE 0 with a definition open, which is what the test
    // above newly reaches -- only the OUTERMOST interpret_line may abandon it.
    // The STATE != 0 arm above deliberately keeps its pre-existing behavior and
    // is NOT gated: a nested error while compiling still rolls back to the global
    // anchor and can take an outer definition with it. That is a real bug, filed
    // in TODO.md beside the swallowed-EVALUATE one, and not this change's to fix
    // -- skipping the abort there would leave a hidden header and STATE set,
    // which wedges the session harder than the bug being avoided.
    // Returning an error ends the LINE only at the top level; a nested one --
    // EVALUATE, or a load -- returns into a caller that carries on with the
    // rest of its own line, which left it compiling into a definition that no
    // longer existed. Derived from il_sp rather than counted, because the
    // longjmp path unwinds without running an epilogue.
    ADR X10, il_sp
    LDR X10, [X10]
    LDR X10, [X10]                  // previous il_sp: 0 only at the top level
    CBNZ X10, .Lil_err_return
.Lil_err_abort:
    STR XZR, [X9]                   // reset to interpret mode
    ADR X9, locals_count
    STR XZR, [X9]                   // ...and the names it declared
    BL restore_colon_stack          // drop the compile-time stack
    BL dict_anchor_restore          // LATEST and the regions' pointers
    BL drop_partial_header          // a definition spanning lines leaves one
    ADR X9, do_depth
    STR XZR, [X9]                   // reset DO nesting
    ADR X9, leave_count
    STR XZR, [X9]                   // reset leave chain

.Lil_err_return:
    MOV X0, #1                      // return 1 = error
    LDP X10, X9, [SP], #16
    ADR X9, il_sp
    STR X10, [X9]                   // restore previous il_sp
    LDP X27, X28, [SP], #16
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lil_done:
    LDR X9, [SP, #8]
    CBZ X9, 1f
    ADR X9, carry_on
    STR XZR, [X9]
    BL body_flush                   // what runs next may look at the code pointer
1:  // End of line — drop 0 0 from PARSE-WORD
    DROPN 2
    MOV X0, XZR                     // return 0 = success
    LDP X10, X9, [SP], #16
    ADR X9, il_sp
    STR X10, [X9]                   // restore previous il_sp
    LDP X27, X28, [SP], #16
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lil_compile_only:
    // Compile-only word used in interpret mode. This aborts the line, like every
    // other error: it used to print and keep parsing, so the rest of the line ran
    // anyway. `['] dup 999 .` then executed `dup` on an empty stack, and the
    // underflow -- not the real mistake -- was what you saw.
    DROPN 2                         // drop xt, flag
    ADR X9, err_pfx_conly           // report as "compile only: <token>"
    ADR X10, err_pfx_addr
    STR X9, [X10]
    MOV X9, #err_pfx_conly_len
    ADR X10, err_pfx_len
    STR X9, [X10]
    B .Lil_err_maybe_abort          // err_token was saved before FIND. Not
                                    // .Lil_err_return: this path skipped the
                                    // abort decision entirely, so `: foo [ if`
                                    // left the definition open where the same
                                    // mistake without the bracket did not.

// ---------- PAREN (comment word, IMMEDIATE) ----------
// ( "ccc)" -- )
// Skip input until closing ')' or end of line.
.global forth_paren
forth_paren:
    ADR X9, source_addr
    LDR X10, [X9]                   // X10 = buffer base
    ADR X9, source_len
    LDR X11, [X9]                   // X11 = total length
    ADR X9, to_in
    LDR X12, [X9]                   // X12 = current offset

.Lparen_scan:
    CMP X12, X11
    B.GE .Lparen_done               // end of input
    LDRB W13, [X10, X12]
    CMP W13, #')'
    B.EQ .Lparen_found
    ADD X12, X12, #1
    B .Lparen_scan

.Lparen_found:
    ADD X12, X12, #1                // skip past ')'
.Lparen_done:
    ADR X9, to_in
    STR X12, [X9]
    RET

// ---------- BACKSLASH (line comment, IMMEDIATE) ----------
// ( -- )
// Skip rest of current input line.
.global forth_backslash
forth_backslash:
    ADR X9, source_len
    LDR X10, [X9]
    ADR X9, to_in
    STR X10, [X9]
    RET

// ---------- The line walk: loading a buffer line by line, and REFILL ----------
// A file being loaded is a buffer interpreted one line at a time, and so is
// captured source being replayed (forth_evaluate_lines). Where the
// walk is lives in three globals, not in registers, because a word on the line
// being interpreted may move it on: that is what REFILL does.
//
//   walk_base   the buffer, or 0 when no buffer is being walked
//   walk_size   its length
//   walk_next   offset of the first line not yet handed out
//
// Both save all three around the walk, so walks nest. forth_evaluate
// clears walk_base around its string, which has no next line even when its text
// lies inside the file being loaded (S" returns such a string). CATCH keeps
// all three in its frame, and repl_loop clears walk_base, which covers every
// path that abandons a load.

// take_line: make the next line of the walk the current source line.
// Returns X0 = 1, or 0 (nothing changed) at the end of the buffer.
// Clobbers X9-X15.
take_line:
    ADR X9, walk_next
    LDR X10, [X9]                   // X10 = where this line starts
    ADR X11, walk_size
    LDR X11, [X11]
    CMP X10, X11
    B.GE .Ltl_none
    ADR X12, walk_base
    LDR X12, [X12]
    MOV X13, X10                    // X13 = scan position
.Ltl_scan:
    CMP X13, X11
    B.GE .Ltl_eol                   // end of buffer = end of line
    LDRB W14, [X12, X13]
    CMP W14, #'\n'
    B.EQ .Ltl_eol
    ADD X13, X13, #1
    B .Ltl_scan
.Ltl_eol:
    ADD X14, X13, #1
    STR X14, [X9]                   // walk_next = past the newline
    SUB X14, X13, X10
    ADR X15, source_len
    STR X14, [X15]
    ADD X14, X12, X10
    ADR X15, source_addr
    STR X14, [X15]
    ADR X15, to_in
    STR XZR, [X15]
    ADR X15, source_id              // a file's SOURCE-ID is its buffer
    LDR X15, [X15]
    CMP X15, X12
    B.NE .Ltl_taken
    ADR X15, cur_line_off           // this line's byte offset (source metadata)
    STR X10, [X15]
.Ltl_taken:
    MOV X0, #1
    RET
.Ltl_none:
    MOV X0, #0
    RET

// count_line: the walk moved on a line; a file's line number follows.
// Clobbers X9, X10.
count_line:
    ADR X9, walk_base
    LDR X9, [X9]
    ADR X10, source_id
    LDR X10, [X10]
    CMP X9, X10
    B.NE 1f
    ADR X9, file_line_num
    LDR X10, [X9]
    ADD X10, X10, #1
    STR X10, [X9]
1:  RET

// walk_lines: interpret the buffer from walk_next to its end.
// Returns X0 = 0, or 1 when a line failed (its error not yet printed, and
// file_line_num still naming it).
walk_lines:
    STP X29, X30, [SP, #-16]!
    ADR X9, depth_at
    STR XZR, [X9]
.Lwl_loop:
    BL take_line
    CBZ X0, .Lwl_ret                // past the end: X0 = 0 = success
    ADR X9, source_len
    LDR X9, [X9]
    CBZ X9, .Lwl_next               // skip empty lines
    BL interpret_more
    CBNZ X0, .Lwl_ret
    ADR X9, walk_base
    LDR X9, [X9]
    ADR X10, source_id
    LDR X10, [X10]
    CMP X9, X10
    B.NE .Lwl_loop                  // not a file: no metadata, no line number
    // Finalize source spans for any definitions completed on this line, or on
    // the ones REFILL added to it: walk_next is past the last of them.
    ADR X9, walk_next
    LDR X0, [X9]
    BL src_finalize
.Lwl_next:
    BL count_line
    B .Lwl_loop
.Lwl_ret:
    LDP X29, X30, [SP], #16
    B body_flush                    // keeps X0

// REFILL ( -- flag )  Make the next line of the input source the current one,
// or return false and change nothing when there is none.
.global forth_refill
forth_refill:
    STP X29, X30, [SP, #-16]!
    MOV X0, #0
    TLS_ADDR X9, is_repl            // a worker has no input source: the globals
    LDR X9, [X9]                    //   belong to the REPL thread
    CBZ X9, .Lrf_done
    ADR X9, walk_base
    LDR X9, [X9]
    CBZ X9, .Lrf_no_walk
    BL take_line
    CBZ X0, .Lrf_done
    BL count_line
    MOV X0, #-1
    B .Lrf_done
.Lrf_no_walk:
    ADR X9, source_id               // a string under EVALUATE has no next line
    LDR X9, [X9]
    CBNZ X9, .Lrf_done
    BL repl_refill                  // the prompt or a pipe: X0 = flag
.Lrf_done:
    PUSH X0
    LDP X29, X30, [SP], #16
    RET

// SAVE-INPUT ( -- xn ... x1 n )  Describe the current place in the input source,
// for RESTORE-INPUT. Everything REFILL moves is here, and what says which source
// it is a place in.
//
// The cells, from the top of the stack:
//   n in X20             [  0] input_lines    [  8] cur_line_off
//   [ 16] file_line_num  [ 24] walk_next      [ 32] walk_size
//   [ 40] walk_base      [ 48] source_id      [ 56] source_len
//   [ 64] source_addr    [ 72] to_in          [ 80] name_end
.equ SAVE_INPUT_CELLS, 11
.global forth_save_input
forth_save_input:
    ADR X9, to_in
    LDR X9, [X9]
    ADR X10, name_end
    LDR X10, [X10]
    STP X10, X20, [X19, #-16]!      // name_end, on what was the top
    ADR X10, source_addr
    LDR X10, [X10]
    STP X10, X9, [X19, #-16]!
    ADR X9, source_len
    LDR X9, [X9]
    ADR X10, source_id
    LDR X10, [X10]
    STP X10, X9, [X19, #-16]!
    ADR X9, walk_base
    LDR X9, [X9]
    ADR X10, walk_size
    LDR X10, [X10]
    STP X10, X9, [X19, #-16]!
    ADR X9, walk_next
    LDR X9, [X9]
    ADR X10, file_line_num
    LDR X10, [X10]
    STP X10, X9, [X19, #-16]!
    ADR X9, cur_line_off
    LDR X9, [X9]
    ADR X10, input_lines
    LDR X10, [X10]
    STP X10, X9, [X19, #-16]!
    MOV X20, #SAVE_INPUT_CELLS
    RET

// RESTORE-INPUT ( xn ... x1 n -- flag )  Go back to a place SAVE-INPUT described.
// FLAG is false when that was done, and true, with nothing changed, when it
// cannot be: the input source is another one than it was then, or the terminal or
// a pipe has handed out another line since, which leaves no way to read the ones
// between again.
.global forth_restore_input
forth_restore_input:
    STP X29, X30, [SP, #-16]!
    NEED 1
    MOV X9, X20
    LDR XZR, [X19, X9, LSL #3]      // NEED n+1, before anything changes
    CMP X9, #SAVE_INPUT_CELLS
    B.NE .Lri_no
    TLS_ADDR X9, is_repl            // a worker has no input source, as in REFILL
    LDR X9, [X9]
    CBZ X9, .Lri_no
    LDP X9, X10, [X19, #40]        //  X9 = walk_base, X10 = source_id, as saved
    ADR X11, source_id
    LDR X11, [X11]
    CMP X10, X11
    B.NE .Lri_no
    ADR X11, walk_base
    LDR X11, [X11]
    CMP X9, X11
    B.NE .Lri_no
    CBZ X9, .Lri_no_walk
    LDR X12, [X19, #4*CELL]         // a buffer read line by line: any line of it
    ADR X13, walk_size
    LDR X13, [X13]
    CMP X12, X13
    B.NE .Lri_no
    CMP X9, X10
    B.NE .Lri_yes
    ADR X9, walk_next               // a file: the definitions completed so far
    LDR X0, [X9]                    //   end here, not on the line we go back to
    BL src_finalize
    B .Lri_yes
.Lri_no_walk:                       // a string, or a typed line: this one only
    LDP X9, X10, [X19, #56]        //  X9 = source_len, X10 = source_addr
    ADR X11, source_addr
    LDR X11, [X11]
    CMP X10, X11
    B.NE .Lri_no
    ADR X11, source_len
    LDR X11, [X11]
    CMP X9, X11
    B.NE .Lri_no
    LDR X9, [X19]
    ADR X11, input_lines
    LDR X11, [X11]
    CMP X9, X11
    B.NE .Lri_no
.Lri_yes:
    LDP X9, X10, [X19, #72]
    ADR X11, to_in
    STR X9, [X11]
    ADR X11, name_end
    STR X10, [X11]
    LDP X9, X10, [X19, #56]
    ADR X11, source_len
    STR X9, [X11]
    ADR X11, source_addr
    STR X10, [X11]
    LDR X9, [X19, #3*CELL]
    ADR X11, walk_next
    STR X9, [X11]
    LDP X9, X10, [X19, #8]
    ADR X11, cur_line_off
    STR X9, [X11]
    ADR X11, file_line_num
    STR X10, [X11]
    MOV X0, #0
    B .Lri_done
.Lri_no:
    MOV X0, #-1
.Lri_done:
    MOV X9, X20                     // drop n and the n under it, push the flag
    ADD X19, X19, X9, LSL #3
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// ---------- EVALUATE ----------
// ( c-addr u -- )
// Interpret a string as Forth source. Saves and restores source context
// so nested EVALUATE and INCLUDED work correctly.
// Returns: X0 = 0 on success, 1 on error.
.global forth_evaluate
forth_evaluate:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    STP X27, X28, [SP, #-16]!

    // Pop c-addr and u from data stack
    MOV X9, X20                     // X9 = u (top)
    LDR X10, [X19]                  // X10 = c-addr (second)
    DROPN 2

    // Save current source context in callee-saved regs
    ADR X11, source_addr
    LDR X23, [X11]                  // save old source_addr
    ADR X12, source_len
    LDR X24, [X12]                  // save old source_len
    ADR X13, to_in
    LDR X25, [X13]                  // save old to_in
    ADR X14, source_id
    LDR X27, [X14]                  // save old source_id
    // The error wording belongs to the OUTER token being interpreted. The
    // nested interpret_line below resets it per token of its own string, so
    // without this an error raised later in the same outer token would inherit
    // the inner string's wording. Bracket it like the source context.
    // NOT X9/X10/X11-X14: X9 is u, X10 is c-addr, and X11-X14 hold the
    // source-context addresses the block below stores through.
    // name_end below it: the string's own names overwrite that.
    ADR X15, name_end
    LDR X15, [X15]
    STP X15, XZR, [SP, #-16]!       // name_end (+ padding)
    ADR X15, err_pfx_addr
    LDR X15, [X15]
    ADR X16, err_pfx_len
    LDR X16, [X16]
    STP X15, X16, [SP, #-16]!       // X15 at [SP], X16 at [SP+8]

    // Set new source context
    STR X10, [X11]                  // source_addr = c-addr
    STR X9, [X12]                   // source_len = u
    STR XZR, [X13]                  // to_in = 0
    MOV X9, #-1
    STR X9, [X14]                   // source_id = -1 (EVALUATE)

    // Interpret the string. It has no next line for REFILL, so no buffer is
    // being walked meanwhile.
    ADR X9, walk_base
    LDR X28, [X9]
    STR XZR, [X9]
    BL forth_interpret_line
    MOV X26, X0                     // save result
    ADR X9, walk_base
    STR X28, [X9]

    // Report HERE, before the restore below puts the outer token's wording back.
    // The error being reported is the INNER one, so it must be printed while the
    // inner wording is still live: `s" 999 if" evaluate` says "compile only: if",
    // not "? if". Printing after the restore got exactly that wrong on x86 and
    // would have got it wrong identically here.
    // X26 is callee-saved, so the status survives the call with no extra guard.
    CBZ X26, .Leval_no_report
    BL print_line_error
.Leval_no_report:

    // Restore source context
    ADR X9, source_addr
    STR X23, [X9]
    ADR X9, source_len
    STR X24, [X9]
    ADR X9, to_in
    STR X25, [X9]
    ADR X9, source_id
    STR X27, [X9]
    LDP X9, X10, [SP], #16          // err_pfx addr, len
    ADR X11, err_pfx_addr
    STR X9, [X11]
    ADR X11, err_pfx_len
    STR X10, [X11]
    LDP X9, X10, [SP], #16          // name_end, padding
    ADR X11, name_end
    STR X9, [X11]

    MOV X0, X26                     // restore result
    LDP X27, X28, [SP], #16
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    CBNZ X0, .Leval_failed
    RET

.Leval_failed:
    // Propagate. Returning the status was correct and useless: the only site
    // that could read it (.Lil_found_execute) never did, and when EVALUATE is
    // COMPILED into a definition there is no such site at all -- the body just
    // carries on. A throw is the one channel that unwinds a caller's body and
    // that CATCH can intercept.
    //
    // AFTER the restores above, deliberately, and after the report. The throw
    // skips this routine's epilogue, and CATCH's frame -- which does save the
    // source context and il_sp -- does NOT save err_pfx; EVALUATE brackets that
    // pair itself. Throw before restoring it and an error raised later in the
    // same OUTER token inherits this string's wording, which is the leak the
    // bracketing was added to close.
    MOV X9, #THROW_INTERP           // silent code: .Leval_no_report printed
    PUSH X9
    B forth_throw

// ---------- (EVALUATE-LINES) ----------
// ( c-addr u -- )
// Interpret a multi-line buffer the way a file is loaded, one line at a time:
// a `\` comment ends at its line, STATE carries over, and REFILL hands out the
// buffer's next line. core.fs replays captured source with it. Otherwise it is
// EVALUATE: SOURCE-ID is -1, no source metadata is recorded for the lines, the
// data stack holds nothing of ours, and an error is reported and thrown.
.global forth_evaluate_lines
forth_evaluate_lines:
    STP X29, X30, [SP, #-16]!
    ADR X9, name_end
    LDR X10, [X9]
    STP X10, XZR, [SP, #-16]!       // name_end (+ padding)
    ADR X9, source_addr
    LDR X10, [X9]
    ADR X9, source_len
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, to_in
    LDR X10, [X9]
    ADR X9, source_id
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, walk_base
    LDR X10, [X9]
    ADR X9, walk_size
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, err_pfx_addr
    LDR X10, [X9]
    ADR X9, err_pfx_len
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, walk_next
    LDR X10, [X9]
    STP X10, XZR, [SP, #-16]!       // walk_next, and a slot for the result
    POP X10                         // X10 = u (top)
    POP X11                         // X11 = c-addr
    STR XZR, [X9]                   // walk_next = 0
    ADR X9, walk_base
    STR X11, [X9]
    ADR X9, walk_size
    STR X10, [X9]
    ADR X9, source_id
    MOV X10, #-1
    STR X10, [X9]
    BL walk_lines
    STR X0, [SP, #8]
    CBZ X0, 1f
    BL print_line_error             // while the inner wording is still live
1:  LDP X10, X0, [SP], #16
    ADR X9, walk_next
    STR X10, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, err_pfx_addr
    STR X10, [X9]
    ADR X9, err_pfx_len
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, walk_base
    STR X10, [X9]
    ADR X9, walk_size
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, to_in
    STR X10, [X9]
    ADR X9, source_id
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, source_addr
    STR X10, [X9]
    ADR X9, source_len
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, name_end
    STR X10, [X9]
    LDP X29, X30, [SP], #16
    CBNZ X0, .Leval_failed
    RET

// ---------- INCLUDED ----------
// ( c-addr u -- )
// Load and interpret a Forth source file. Opens the file, mmaps it,
// processes line-by-line, then munmaps. Aborts on first error with
// filename:line: ? token  error format.
// Returns: X0 = 0 on success, 1 on error.
// Special: returns 0 silently if file not found (ENOENT = -2).
.global forth_included
forth_included:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    STP X27, X28, [SP, #-16]!
    // Save the source context (restored in .Lincl_pop_regs) so nested includes
    // don't clobber the parent's.
    ADR X9, cur_source_id
    LDR X10, [X9]
    ADR X9, cur_line_off
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    // "A file is loading", saved and restored the same way so nesting works.
    // SOURCE-ID is the other half of the pair: what it answered before this
    // file (0, -1 inside EVALUATE, or the file that included this one) comes
    // back at the shared epilogue, on every exit.
    ADR X9, source_id
    LDR X11, [X9]
    ADR X9, in_load
    LDR X10, [X9]
    STP X10, X11, [SP, #-16]!
    MOV X10, #1
    STR X10, [X9]
    // And what was already open before this load began, for the
    // unclosed-definition check at EOF (same nesting discipline).
    ADR X9, incl_entry_latest
    LDR X10, [X9]
    ADR X9, incl_entry_state
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    // And what the parent's errors name, its file and line, and how far the
    // parent has been read.
    ADR X9, file_name_addr
    LDR X10, [X9]
    ADR X9, file_name_len
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, file_line_num
    LDR X10, [X9]
    ADR X9, walk_base
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, walk_size
    LDR X10, [X9]
    ADR X9, walk_next
    LDR X11, [X9]
    STP X10, X11, [SP, #-16]!
    ADR X9, incl_entry_latest
    STR X22, [X9]
    ADR X9, state
    LDR X10, [X9]
    ADR X9, incl_entry_state
    STR X10, [X9]

    // Pop c-addr and u from data stack
    MOV X1, X20                     // X1 = u (filename length)
    LDR X0, [X19]                   // X0 = c-addr (filename)
    DROPN 2

    // Fresh open-tracking for THIS call: set again on a successful open, so
    // (inc-opened?) read right after an include tells whether the file was
    // actually found (a missing file is otherwise a silent success — the
    // startup loads depend on that; main.s reads the same flag for core.fs).
    ADR X9, incl_opened
    STR XZR, [X9]

    // Save filename for error reporting
    ADR X9, file_name_addr
    STR X0, [X9]
    ADR X9, file_name_len
    STR X1, [X9]

    // Default resolved path = the as-typed name (CWD hit). The BASICFORTH_PATH
    // fallback overrides this if a prefixed path opens the file instead.
    ADR X9, incl_resolved_addr
    STR X0, [X9]
    ADR X9, incl_resolved_len
    STR X1, [X9]

    // Open file (X0=path, X1=len)
    BL platform_open_file           // -> X0=fd
    CMP X0, #0
    B.LT .Lincl_open_err

.Lincl_open_ok:
    MOV X9, #1                      // the file was found and opened
    ADR X10, incl_opened
    STR X9, [X10]
    MOV X23, X0                     // X23 = fd

    // Register the resolved path -> source-id and set the current source context
    // so build_header stamps file-loaded words with it. (src_register dedups, so
    // a reload of the same file reuses one id.)
    ADR X9, incl_resolved_addr
    LDR X0, [X9]
    ADR X9, incl_resolved_len
    LDR X1, [X9]
    BL make_absolute                // X0/X1 -> CWD-independent absolute path
    BL src_register                 // -> X0 = id (preserves X23)
    ADR X9, cur_source_id
    STR X0, [X9]
    ADR X9, cur_line_off
    STR XZR, [X9]

    // Get file size
    MOV X0, X23
    BL platform_fstat               // -> X0=size
    MOV X24, X0                     // X24 = file size
    CMP X24, #0
    B.LT .Lincl_mmap_err            // fstat error (-errno) → report, don't fake "empty"
    B.EQ .Lincl_empty               // empty file → nothing to map

    // mmap the file
    MOV X0, X23                     // fd
    MOV X1, X24                     // size
    BL platform_mmap_file           // -> X0=addr
    TBNZ X0, #63, .Lincl_mmap_err   // raw mmap returns -errno on failure (ENODEV
                                    // for a directory), never just -1

    MOV X25, X0                     // X25 = mmap base address

    // Close fd (no longer needed)
    MOV X0, X23
    BL platform_close_file

    // SOURCE-ID inside this file: Forth 2012 asks for a file id, non-zero and
    // not -1. There is no open file to name -- the fd was closed just above,
    // the text is read from the mapping -- so the id is the mapping's address.
    // NOT the fd (closed, and its number is reused by the next open), and NOT
    // cur_source_id: that is 1, 2, 3..., which are also stdout and stderr, so
    // `source-id close-file` would close one of them; and it answers 0 once its
    // table is full. An address is never a descriptor: handed to a file word it
    // fails with EBADF and harms nothing.
    ADR X9, source_id
    STR X25, [X9]

    // Save the outer interpreter's source pointers. The line walk overwrites
    // source_addr/source_len/to_in; the caller must keep parsing its own line
    // after we return, and the mmap is freed on exit, so these are restored on
    // the loop-exit paths, and name_end with them. 32 bytes, SP 16-aligned.
    SUB SP, SP, #32
    ADR X9, source_addr
    LDR X10, [X9]
    STR X10, [SP, #0]
    ADR X9, source_len
    LDR X10, [X9]
    STR X10, [SP, #8]
    ADR X9, to_in
    LDR X10, [X9]
    STR X10, [SP, #16]
    ADR X9, name_end
    LDR X10, [X9]
    STR X10, [SP, #24]

    // Process file line by line
    ADR X9, walk_base
    STR X25, [X9]
    ADR X9, walk_size
    STR X24, [X9]
    ADR X9, walk_next
    STR XZR, [X9]
    MOV X9, #1
    ADR X10, file_line_num
    STR X9, [X10]                   // line counter = 1

    // Skip a leading "#!" shebang line so a Forth file can be a Unix
    // executable script (#!/usr/bin/env basicforth). Only the first line, and
    // only on an exact "#!" so a leading '#' decimal literal is unaffected.
    CMP X24, #2
    B.LT .Lincl_walk                // too short to be a shebang
    LDRB W9, [X25]
    CMP W9, #'#'
    B.NE .Lincl_walk
    LDRB W9, [X25, #1]
    CMP W9, #'!'
    B.NE .Lincl_walk
    MOV X26, #0
.Lincl_sb_scan:
    CMP X26, X24
    B.GE .Lincl_sb_skip             // no newline → whole file was shebang
    LDRB W9, [X25, X26]
    CMP W9, #'\n'
    B.EQ .Lincl_sb_eol
    ADD X26, X26, #1
    B .Lincl_sb_scan
.Lincl_sb_eol:
    ADD X26, X26, #1                // step past the newline
    MOV X9, #2
    ADR X10, file_line_num
    STR X9, [X10]                   // first real line is line 2
.Lincl_sb_skip:
    ADR X9, walk_next
    STR X26, [X9]

.Lincl_walk:
    BL walk_lines
    CBNZ X0, .Lincl_error

.Lincl_done:
    // Reached EOF. If a definition is still open — a missing ';' at the end of
    // the file, nearly always — this is a load error, not a success. Returning
    // success left the caller compiling: every line typed afterwards was
    // swallowed into the unterminated word, `bye` included, so the session
    // could only be escaped with Ctrl-D. A line error *inside* a definition
    // already recovers cleanly; this makes the quiet EOF take the same path.
    // Only what THIS file left behind counts. A load can begin inside an open
    // definition (`: foo [ include lib.fs ] ... ;`), and that one is not ours
    // to close — blaming the file for it, and rolling it back, would destroy
    // the caller's work. So compare against what was open on entry: a hidden
    // LATEST that is not the one we inherited means this file opened it, and a
    // STATE that differs from the caller's means this file left it that way (a
    // store to STATE, or a `]` when the load began inside a definition -- with
    // none open `]` refuses). STATE alone would not do even for our own file,
    // since `[` interprets inside an open definition.
    LDRB W10, [X22, #8]
    TST W10, #F_HIDDEN
    B.EQ .Lincl_chk_state
    ADR X9, incl_entry_latest
    LDR X10, [X9]
    CMP X10, X22
    B.NE .Lincl_unclosed            // a definition this file opened
.Lincl_chk_state:
    ADR X9, state
    LDR X10, [X9]
    ADR X9, incl_entry_state
    LDR X11, [X9]
    CMP X10, X11
    B.NE .Lincl_unclosed            // compile state left changed
    // Unmap file
    MOV X0, X25
    MOV X1, X24
    BL platform_munmap
    // Restore the outer interpreter's source pointers (saved before the loop)
    LDR X10, [SP, #0]
    ADR X9, source_addr
    STR X10, [X9]
    LDR X10, [SP, #8]
    ADR X9, source_len
    STR X10, [X9]
    LDR X10, [SP, #16]
    ADR X9, to_in
    STR X10, [X9]
    LDR X10, [SP, #24]
    ADR X9, name_end
    STR X10, [X9]
    ADD SP, SP, #32
    MOV X0, #0                      // return 0 = success
    B .Lincl_pop_regs

// Shared register epilogue (no source restore — for paths that never ran the
// line loop, so never saved the source pointers).
.Lincl_pop_regs:
    LDP X10, X11, [SP], #16         // (reverse order of the entry pushes)
    ADR X9, walk_size
    STR X10, [X9]
    ADR X9, walk_next
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, file_line_num
    STR X10, [X9]
    ADR X9, walk_base
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, file_name_addr
    STR X10, [X9]
    ADR X9, file_name_len
    STR X11, [X9]
    LDP X10, X11, [SP], #16
    ADR X9, incl_entry_latest
    STR X10, [X9]
    ADR X9, incl_entry_state
    STR X11, [X9]
    LDP X10, X11, [SP], #16         // in_load, and SOURCE-ID before this file
    ADR X9, in_load
    STR X10, [X9]
    ADR X9, source_id
    STR X11, [X9]
    LDP X10, X11, [SP], #16         // restore source context saved at entry
    ADR X9, cur_source_id
    STR X10, [X9]
    ADR X9, cur_line_off
    STR X11, [X9]
    LDP X27, X28, [SP], #16
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// Empty file (size 0): nothing was mapped, source pointers were not saved.
.Lincl_empty:
    MOV X0, X23                     // fd
    BL platform_close_file
    MOV X0, #0                      // return 0 = success
    B .Lincl_pop_regs

.Lincl_error:
    // Print "filename:line: ? token\n"
    // Print filename
    ADR X9, file_name_addr
    LDR X0, [X9]
    ADR X9, file_name_len
    LDR X1, [X9]
    BL platform_write
    // Print ":"
    MOV X0, #':'
    BL platform_emit
    // Print line number
    ADR X9, file_line_num
    LDR X0, [X9]
    BL .Lprint_signed
    // Print ": " then the error's own wording (see err_pfx_addr)
    ADR X0, incl_err_sep
    MOV X1, #incl_err_sep_len
    BL platform_write
    ADR X9, err_pfx_addr
    LDR X0, [X9]
    ADR X9, err_pfx_len
    LDR X1, [X9]
    BL platform_write
    // Print offending token
    ADR X9, err_token_addr
    LDR X0, [X9]
    ADR X9, err_token_len
    LDR X1, [X9]
    BL platform_write
    // Print newline
    MOV X0, #'\n'
    BL platform_emit

.Lincl_err_tail:
    // Unmap file
    MOV X0, X25
    MOV X1, X24
    BL platform_munmap
    // Restore the outer interpreter's source pointers (saved before the loop)
    LDR X10, [SP, #0]
    ADR X9, source_addr
    STR X10, [X9]
    LDR X10, [SP, #8]
    ADR X9, source_len
    STR X10, [X9]
    LDR X10, [SP, #16]
    ADR X9, to_in
    STR X10, [X9]
    LDR X10, [SP, #24]
    ADR X9, name_end
    STR X10, [X9]
    ADD SP, SP, #32
    MOV X0, #1                      // return 1 = error
    B .Lincl_pop_regs

// The file ended mid-definition. Report it like any other load error, abandon
// the partial definition, and return 1 so the caller applies its usual policy —
// drop to an interactive REPL, exit non-zero for a script.
.Lincl_unclosed:
    ADR X9, file_name_addr
    LDR X0, [X9]
    ADR X9, file_name_len
    LDR X1, [X9]
    BL platform_write
    ADR X0, incl_unclosed_msg
    MOV X1, #incl_unclosed_msg_len
    BL platform_write
    // Name the word, which is what you actually want to know in a long file —
    // more use than a line number, which at EOF points one line past the end.
    // LATEST still holds the unfinished entry (nothing has been rolled back
    // yet). Name it only if it is OURS (hidden, and not the definition we were
    // called inside); a zero length means :NONAME, so there is no name either.
    LDRB W10, [X22, #8]
    TST W10, #F_HIDDEN
    B.EQ .Lincl_unclosed_noname
    ADR X9, incl_entry_latest
    LDR X11, [X9]
    CMP X11, X22
    B.EQ .Lincl_unclosed_noname
    AND W26, W10, #F_LENMASK
    CBZ W26, .Lincl_unclosed_noname
    ADR X0, incl_unclosed_sep
    MOV X1, #incl_unclosed_sep_len
    BL platform_write
    ADD X0, X22, #10                // Name field: after Link(8)+Flags(1)+Flags2(1)
    MOV X1, X26
    BL platform_write
.Lincl_unclosed_noname:
    ADR X0, incl_unclosed_tail
    MOV X1, #incl_unclosed_tail_len
    BL platform_write
    // Abandon the definition, exactly as the line-error path does. STATE goes
    // back to what the caller had, not blindly to 0 — a load that began inside
    // a definition must be handed back still compiling. The dictionary rollback
    // applies only to a definition THIS file opened: a file that merely left
    // STATE set (see above) has nothing to roll back, colon_dsp and the
    // anchor would be stale from an earlier `:`, and an inherited definition belongs
    // to the caller.
    ADR X9, incl_entry_state
    LDR X10, [X9]
    ADR X9, state
    STR X10, [X9]
    LDRB W10, [X22, #8]
    TST W10, #F_HIDDEN
    B.EQ .Lincl_err_tail
    ADR X9, incl_entry_latest
    LDR X10, [X9]
    CMP X10, X22
    B.EQ .Lincl_err_tail
    BL restore_colon_stack          // drop the compile-time stack
    BL dict_anchor_restore          // LATEST and the regions' pointers
    // A definition spanning lines leaves a half-built header, and the snapshot
    // points AT it, so the restore above keeps its HIDDEN bit — drop it, or
    // every later "is a definition open?" test answers yes. But only when it is
    // OURS: the anchor's LATEST can BE the caller's still-open definition, because our
    // own `:` is what recorded it, and unlinking that deletes work in progress
    // and leaves `;` staring at a broken chain (verified: segfault).
    ADR X9, incl_entry_latest
    LDR X10, [X9]
    CMP X10, X22
    B.EQ .Lincl_unc_kept
    BL drop_partial_header
.Lincl_unc_kept:
    TAIL_RESET                      // with DO nesting and the leave chain
    B .Lincl_err_tail

.Lincl_open_err:
    // The CWD attempt failed — fall through to the BASICFORTH_PATH search, for
    // ANY reason it failed. This used to run only for "not found", and every
    // other errno abandoned the search: a plain FILE named like the first path
    // component (open → ENOTDIR) or an unreadable directory (EACCES) hid every
    // copy behind it. Harmless while requires were flat names, but a package is
    // loaded as `require <pkg>/<file>.fs`, so the first component is a DIRECTORY
    // name — and a `bin/mygame` script next to a `mygame` package is
    // exactly the collision that creates. The segment loop below already skips
    // a segment on any failure; this makes CWD behave the same way.
    //
    // A search path reporting one member's error as the whole lookup's is the
    // bug; "not found anywhere" is the right answer, and the Forth wrapper
    // already says so. (Which also ends a doubled message: this path printed
    // "Error: cannot open X" and the caller then printed "cannot open X".)

    // BASICFORTH_PATH is a colon-separated list of directories. Try each in
    // order; load the first match. CWD was already tried above. Empty segments
    // are skipped (CWD is the implicit first lookup, so we don't re-search it).
    //
    // Loop registers (callee-saved → survive BL platform_open_file; they are
    // reinitialized at .Lincl_open_ok on success):
    //   X23 = cursor into basicforth_path (current segment start)
    //   X24 = bytes remaining from the cursor
    //   X25 = length of the current segment
    ADR X9, basicforth_path
    LDR X23, [X9]
    CBZ X23, .Lincl_open_skip       // not set → silent skip
    ADR X9, basicforth_path_len
    LDR X24, [X9]

.Lincl_seg_loop:
    CBZ X24, .Lincl_open_skip       // no segments left → silent skip
    // Scan for ':' to find this segment's length
    MOV X25, #0                     // seg_len = 0
.Lincl_seg_scan:
    CMP X25, X24
    B.GE .Lincl_seg_have           // X25 >= remaining → end of segment
    LDRB W9, [X23, X25]
    CMP W9, #':'
    B.EQ .Lincl_seg_have
    ADD X25, X25, #1
    B .Lincl_seg_scan
.Lincl_seg_have:
    // X25 = segment length; skip empty segments
    CBZ X25, .Lincl_seg_next
    // Clamp total (seg + '/' + filename) to 511 bytes
    ADR X9, file_name_len
    LDR X4, [X9]                    // X4 = filename len
    ADD X5, X25, X4
    ADD X5, X5, #1                  // total = seglen + 1 + namelen
    CMP X5, #511
    B.GT .Lincl_seg_next           // too long → try next segment
    // Build "segment/filename" in incl_path_buf
    ADR X2, incl_path_buf
    MOV X0, X23                     // segment start
    MOV X1, X25                     // segment length
.Lincl_copy_path:
    CBZ X1, .Lincl_copy_slash
    LDRB W6, [X0], #1
    STRB W6, [X2], #1
    SUB X1, X1, #1
    B .Lincl_copy_path
.Lincl_copy_slash:
    MOV W6, #'/'
    STRB W6, [X2], #1
    // Copy filename
    ADR X9, file_name_addr
    LDR X0, [X9]
    ADR X9, file_name_len
    LDR X1, [X9]
.Lincl_copy_name:
    CBZ X1, .Lincl_try_open2
    LDRB W6, [X0], #1
    STRB W6, [X2], #1
    SUB X1, X1, #1
    B .Lincl_copy_name
.Lincl_try_open2:
    // Try opening the prefixed path
    ADR X0, incl_path_buf
    MOV X1, X25                     // segment length
    ADR X9, file_name_len
    LDR X9, [X9]
    ADD X1, X1, X9
    ADD X1, X1, #1                  // +1 for '/'
    BL platform_open_file
    CMP X0, #0
    B.LT .Lincl_seg_next           // failed → try next segment
    // Found. Keep the original filename for error reporting — incl_path_buf is
    // scratch only, so a nested INCLUDE that reuses it can't corrupt our error
    // context. But record incl_path_buf as the *resolved* path so SEE can
    // re-open the file. Don't touch X0 — .Lincl_open_ok consumes it as the fd.
    ADR X9, incl_path_buf
    ADR X10, incl_resolved_addr
    STR X9, [X10]
    MOV X9, X25                     // segment length
    ADR X10, file_name_len
    LDR X10, [X10]
    ADD X9, X9, X10                 // + filename
    ADD X9, X9, #1                  // + '/'
    ADR X10, incl_resolved_len
    STR X9, [X10]
    B .Lincl_open_ok
.Lincl_seg_next:
    // Advance past this segment, then skip the ':' delimiter if present
    ADD X23, X23, X25
    SUB X24, X24, X25
    CBZ X24, .Lincl_open_skip      // no trailing delimiter → done
    ADD X23, X23, #1               // skip ':'
    SUB X24, X24, #1
    B .Lincl_seg_loop

.Lincl_open_skip:
    MOV X0, #0                      // return 0 (not an error for ENOENT)
    B .Lincl_pop_regs

.Lincl_mmap_err:
    // mmap failed — close fd and print error
    MOV X0, X23
    BL platform_close_file
    ADR X0, incl_err_open
    MOV X1, #incl_err_open_len
    BL platform_write
    ADR X9, file_name_addr
    LDR X0, [X9]
    ADR X9, file_name_len
    LDR X1, [X9]
    BL platform_write
    MOV X0, #'\n'
    BL platform_emit
    MOV X0, #1
    B .Lincl_pop_regs

.section .rodata
incl_err_sep:    .ascii ": "
.equ incl_err_sep_len, . - incl_err_sep
incl_unclosed_msg: .ascii ": definition not closed"
.equ incl_unclosed_msg_len, . - incl_unclosed_msg
incl_unclosed_sep: .ascii ": "
.equ incl_unclosed_sep_len, . - incl_unclosed_sep
incl_unclosed_tail: .ascii " (missing ;)\n"
.equ incl_unclosed_tail_len, . - incl_unclosed_tail
incl_err_open:   .ascii "Error: cannot open "
.equ incl_err_open_len, . - incl_err_open
.text

// ---------- Control Flow Tag Constants ----------
.equ CF_ORIG, 1                     // forward reference (IF, ELSE, WHILE)
.equ CF_DEST, 2                     // backward target (BEGIN)
.equ CF_LEAVE, 3                    // saved leave count (DO)
// The CASE family needs three of its own. ENDOF has to tell ITS OWN pending
// OF-branch from a previous arm's exit branch — without that distinction an
// extra ENDOF silently patched the wrong one and arms ran each other's bodies.
// And with everything tagged, ENDOF/ENDCASE can no longer mistake IF's or DO's
// tag for an address and hand it to patch_forward (which segfaulted).
.equ CF_CASE, 4                     // CASE sentinel: the bottom of this CASE
.equ CF_OF, 5                       // OF's pending 0branch, consumed by ENDOF
.equ CF_ENDOF, 6                    // ENDOF's arm-exit branch, consumed by ENDCASE
.equ MAX_SELF_EXITS, 16             // most `recurse exit`s a definition can have
                                    //   made into jumps; the rest stay calls
.equ MAX_LEAVES, 32                 // most LEAVEs pending at once, in all the
                                    //   loops open (msg_leave_full says 32)

// restore_colon_stack — back to the data stack as deep as it was at `:`. What was
// the top then is in memory if anything has been pushed since, where the first
// push put it. If the definition took items that were there before, the depth comes
// back and their values do not.  Clobbers X9.
.global restore_colon_stack
restore_colon_stack:
    ADR X9, colon_dsp
    LDR X9, [X9]
    CMP X19, X9
    B.EQ 1f                         // X20 is the top
    LDUR X20, [X9, #-CELL]
    MOV X19, X9
1:  RET

// cf_check_tag — verify top of stack matches expected tag. A CF_DEST has a note of the return
// stack above its lowest byte, and that goes to rs_dest.
// Input: X0 = expected tag.  On mismatch, aborts compilation and
// jumps directly to repl_loop (does not return to caller).
cf_check_tag:
    // Nothing pushed since `:` means no construct is open -- a closer with no
    // opener. Bound the read by colon_dsp the way ENDCASE does, or we read off
    // the top of the compile-time stack and the guard-page fault reports a
    // stack underflow, naming the data stack for what is a compile error.
    ADR X9, colon_dsp
    LDR X9, [X9]
    CMP X19, X9
    B.HS .Lcf_mismatch
    CMP X0, #CF_DEST
    B.EQ 1f
    CMP X20, X0
    B.NE .Lcf_mismatch
    RET
1:  AND X9, X20, #0xFF
    CMP X9, X0
    B.NE .Lcf_mismatch
    LSR X9, X20, #8
    LSR X10, X9, #RS_BITS           // more than that is a number, or an address
    CBNZ X10, .Lcf_mismatch
    ADR X10, rs_dest
    STR X9, [X10]
    RET
.Lcf_mismatch:
    // The offending token is already in err_token: forth_interpret_line stores
    // every word there before FIND. So name the closer the user actually typed
    // ("then") and supply our own wording, rather than the default "? ", which
    // is the undefined-word marker and reads as if `then` did not exist.
    ADR X9, err_pfx_addr
    ADR X10, msg_cf_mismatch
    STR X10, [X9]
    ADR X9, err_pfx_len
    MOV X10, #msg_cf_mismatch_len
    STR X10, [X9]
    // Fall through to abort
.Lcf_abort:
    // Abort compilation — restore state and longjmp.
    // Caller must set err_token_addr/len before jumping here.
    BL restore_colon_stack          // drop the compile-time stack
    BL dict_anchor_restore          // LATEST and the regions' pointers
    BL drop_partial_header          // a definition spanning lines leaves one
    ADR X9, state
    STR XZR, [X9]                   // interpret mode
    ADR X9, locals_count
    STR XZR, [X9]                   // ...and the names it declared
    ADR X9, do_depth
    STR XZR, [X9]                   // reset DO nesting
    ADR X9, leave_count
    STR XZR, [X9]                   // reset leave chain
.Lcf_longjmp:
    // Bare error longjmp — report err_token and return error 1 from
    // interpret_line WITHOUT the compile-state restore above (entry point
    // for interpret-mode errors, which must leave the data stack alone).
    // Unlink exception frames inside the region this longjmp abandons
    // (return-stack addresses below il_sp). A CATCH established outside
    // this interpret_line nest (deeper stack, address >= il_sp) stays
    // armed — the error return unwinds to it cooperatively.
    ADR X9, il_sp
    LDR X10, [X9]
    TLS_ADDR X11, handler
    LDR X12, [X11]
.Lcf_unlink:
    CBZ X12, .Lcf_unlinked
    CMP X12, X10
    B.HS .Lcf_unlinked
    LDR X12, [X12]                  // follow the chain link
    B .Lcf_unlink
.Lcf_unlinked:
    STR X12, [X11]
    // Longjmp back to forth_interpret_line's error return
    ADR X9, il_sp
    LDR X10, [X9]
    MOV SP, X10                     // unwind to interpret_line's frame
    MOV X0, #1                      // return error
    LDP X10, X11, [SP], #16
    STR X10, [X9]                   // restore previous il_sp (nesting)
    LDP X27, X28, [SP], #16         // restore all callee-saved registers
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET                             // return from interpret_line

// ---------- IF / ELSE / THEN ----------

// IF ( C: -- orig )  IMMEDIATE, COMPILE_ONLY
.global forth_if
forth_if:
    STP X29, X30, [SP, #-16]!
    BL compile_test                 // X0 = patch addr
    PUSH X0                        // push patch address
    MOV X9, #CF_ORIG
    PUSH X9                        // push tag
    LDP X29, X30, [SP], #16
    RET

// THEN ( C: orig -- )  IMMEDIATE, COMPILE_ONLY
.global forth_then
forth_then:
    STP X29, X30, [SP, #-16]!
    MOV X0, #CF_ORIG
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X0                         // pop patch address
    BL patch_forward
    LDP X29, X30, [SP], #16
    RET

// ELSE ( C: orig1 -- orig2 )  IMMEDIATE, COMPILE_ONLY
.global forth_else
forth_else:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X0, #CF_ORIG
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X23                        // pop if-patch
    BL compile_branch               // X0 = else-patch
    PUSH X0                        // push else-patch
    MOV X9, #CF_ORIG
    PUSH X9                        // push tag
    MOV X0, X23
    BL patch_forward                // patch IF's CBZ to the code pointer
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- BEGIN / UNTIL / AGAIN / WHILE / REPEAT ----------

// BEGIN ( C: -- dest )  IMMEDIATE, COMPILE_ONLY
.global forth_begin
forth_begin:
    TAIL_FLOW
    ADR X9, tail_join               // the branch back lands here
    STR X21, [X9]
    PUSH X21                       // push the code pointer
    STP X29, X30, [SP, #-16]!
    BL rs_tag
    LDP X29, X30, [SP], #16
    PUSH X9                        // push tag
    RET

// UNTIL ( C: dest -- )  IMMEDIATE, COMPILE_ONLY
.global forth_until
forth_until:
    STP X29, X30, [SP, #-16]!
    MOV X0, #CF_DEST
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X9                         // pop begin-addr
    STR X9, [SP, #-16]!
    BL compile_test                 // X0 = the branch
    BL rs_take                      // it is patched here
    BL rs_back
    LDR X10, [SP], #16
    LDP X29, X30, [SP], #16
    SUB X10, X10, X0
    ASR X10, X10, #2                // word offset
    LDR W9, [X0]
    B .Lpf_offset

// AGAIN ( C: dest -- )  IMMEDIATE, COMPILE_ONLY
.global forth_again
forth_again:
    STP X29, X30, [SP, #-16]!
    MOV X0, #CF_DEST
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X0                         // pop begin-addr
    BL rs_back
    BL compile_branch_back
    LDP X29, X30, [SP], #16
    RET

// WHILE ( C: dest -- orig dest )  IMMEDIATE, COMPILE_ONLY
// Compile conditional forward branch (exit test). Like IF inside a loop.
// The branch goes UNDER the loop's start, so the loop stays the innermost thing
// open: another WHILE can follow, and any of REPEAT, UNTIL and AGAIN can close
// it. REPEAT resolves one WHILE, and THEN or ELSE after the loop each other one.
.global forth_while
forth_while:
    STP X29, X30, [SP, #-16]!
    // Verify BEGIN's tag is on top (peek, don't consume). cf_check_tag never
    // consumes either, so call it rather than inlining the compare -- inlining
    // is how WHILE alone kept reporting a stack underflow with no BEGIN open.
    MOV X0, #CF_DEST
    BL cf_check_tag
    BL compile_test                 // X0 = while-patch
    LDR X10, [X19]                  // begin-addr
    STR X0, [X19]                   // while-patch and its tag go below it
    MOV X11, X20                    // BEGIN's tag, with its note
    MOV X20, #CF_ORIG
    PUSH X10                       // the loop's start stays on top
    PUSH X11                       // push tag
    LDP X29, X30, [SP], #16
    RET

// REPEAT ( C: orig dest -- )  IMMEDIATE, COMPILE_ONLY
// Compile backward branch to BEGIN, patch WHILE's forward branch.
.global forth_repeat
forth_repeat:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X0, #CF_DEST                // check BEGIN's tag
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X24                        // pop begin-addr
    MOV X0, #CF_ORIG                // check WHILE's tag
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X23                        // pop while-patch
    // An IF from before the loop has the same tag, and so has a WHILE left by an
    // earlier loop. Only a WHILE of this loop branches from after its start.
    CMP X23, X24
    B.LO .Lcf_mismatch
    BL rs_back
    MOV X0, X24                     // X0 = begin-addr
    BL compile_branch_back          // B back to begin
    MOV X0, X23                     // X0 = while-patch
    BL patch_forward                // patch WHILE's CBZ to the code pointer
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- RECURSE ----------

// RECURSE ( -- )  IMMEDIATE, COMPILE_ONLY
.global forth_recurse
forth_recurse:
    STP X29, X30, [SP, #-16]!
    ADR X9, colon_code_len_addr
    LDR X9, [X9]                    // X9 = address of code_len field
    LDR X0, [X9, #-8]              // X0 = code entry point (CodePtr field)
    BL compile_call_tail
    LDP X29, X30, [SP], #16
    RET

// ---------- CASE / OF / ENDOF / ENDCASE ----------
// All IMMEDIATE + COMPILE_ONLY.

// CASE ( -- 0 )  Push sentinel on compile-time stack.
.global forth_case
forth_case:
    PUSH XZR                        // sentinel value (unused — keeps the shape)
    MOV X9, #CF_CASE
    PUSH X9                         // push tag: ENDCASE stops here
    RET

// OF ( x1 x2 -- | x1 )  Compile what OVER = IF DROP does: the comparison and its
// branch are one (compile_test), and OVER and DROP are copies.
.global forth_of
forth_of:
    STP X29, X30, [SP, #-16]!
    ADR X9, wait_direct
    LDR X9, [X9]
    CBNZ X9, 1f
    ADR X9, depth_at                // a program ran it, and may have a branch land here
    STR XZR, [X9]
1:  ADR X0, forth_over
    ADRP X1, dict_over
    ADD X1, X1, :lo12:dict_over
    BL compile_ref
    ADR X0, forth_equal
    ADRP X1, dict_equal
    ADD X1, X1, :lo12:dict_equal
    BL compile_ref
    BL compile_test                // X0 = patch address
    PUSH X0                        // for ENDOF
    MOV X9, #CF_OF
    PUSH X9                        // push tag: only ENDOF may consume this
    // Compile DROP. It may wait for the next word
    ADR X0, forth_drop
    ADRP X1, dict_drop
    ADD X1, X1, :lo12:dict_drop
    BL compile_ref
    LDP X29, X30, [SP], #16
    B wait_settle

// ENDOF ( -- )  Compile branch, patch OF's 0branch.
.global forth_endof
forth_endof:
    MOV X0, #CF_OF
    STP X29, X30, [SP, #-16]!
    BL cf_check_tag                // must be OUR arm's OF, not a previous
                                   //   arm's exit branch and not IF/DO/BEGIN
    LDP X29, X30, [SP], #16
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    // Pop OF's patch address (tag first)
    DROPN 1                        // drop tag
    POP X23
    // Compile unconditional branch
    BL compile_branch              // X0 = branch patch address
    MOV X24, X0                    // save branch patch
    // Patch OF's 0branch to the code pointer
    MOV X0, X23
    BL patch_forward
    // Push branch's patch address + tag for ENDCASE
    PUSH X24                       // push branch patch address
    MOV X9, #CF_ENDOF
    PUSH X9                        // push tag: only ENDCASE may consume this
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ENDCASE ( x -- )  Compile DROP, patch all ENDOF branches.
.global forth_endcase
forth_endcase:
    STP X29, X30, [SP, #-16]!
    // Compile DROP
    ADR X0, forth_drop
    ADRP X1, dict_drop
    ADD X1, X1, :lo12:dict_drop
    BL compile_word
.Lendcase_loop:
    // Bound the scan by the definition's control-flow base: with no CASE to
    // close, walk off the compile-time stack and we'd patch whatever follows.
    ADR X9, colon_dsp
    LDR X9, [X9]
    CMP X19, X9
    B.HS .Lendcase_bad             // nothing left in this definition
    MOV X9, X20                    // tag
    CMP X9, #CF_CASE
    B.EQ .Lendcase_done
    CMP X9, #CF_ENDOF
    B.NE .Lendcase_bad             // IF/DO/BEGIN left this — not ours to close
    DROPN 1                        // drop tag
    POP X0                         // arm-exit branch address
    BL patch_forward
    B .Lendcase_loop
.Lendcase_bad:
    LDP X29, X30, [SP], #16        // unwind our frame before the longjmp
    B .Lcf_mismatch
.Lendcase_done:
    DROPN 2                        // drop tag + sentinel
    LDP X29, X30, [SP], #16
    RET

// ---------- PARSE ----------
// PARSE ( char "ccc<char>" -- c-addr u )
// Parse input delimited by char. Does NOT skip leading delimiters.
.global forth_parse
forth_parse:
    POP X0                         // pop delimiter char

    // Load source context
    ADR X9, source_addr
    LDR X10, [X9]                   // X10 = buffer base
    ADR X9, source_len
    LDR X11, [X9]                   // X11 = total length
    ADR X9, to_in
    LDR X12, [X9]                   // X12 = current offset (>IN)

    // Start of parsed region
    ADD X14, X10, X12               // X14 = c-addr (start)
    MOV X15, X12                    // X15 = start offset (save)

    // Scan for delimiter
.Lparse_scan:
    CMP X12, X11
    B.GE .Lparse_end
    LDRB W13, [X10, X12]
    CMP W13, W0
    B.EQ .Lparse_found
    ADD X12, X12, #1
    B .Lparse_scan

.Lparse_found:
    // Delimiter found — advance >IN past it
    ADD X13, X12, #1
    ADR X9, to_in
    STR X13, [X9]
    B .Lparse_push

.Lparse_end:
    // End of input — >IN = source_len
    ADR X9, to_in
    STR X12, [X9]

.Lparse_push:
    // Length = X12 - start offset
    SUB X12, X12, X15
    PUSH X14                       // push c-addr
    PUSH X12                       // push u
    RET

// ---------- SOURCE-ID ----------
// SOURCE-ID ( -- n )
.global forth_source_id
forth_source_id:
    ADR X9, source_id
    LDR X9, [X9]
    PUSH X9
    RET

// ---------- Data words: one stub, one record ----------
// A constant, a value, a created word and a deferred word all have the same code
// and differ in two cells of data, the word's record:
//
//   record+0   what the word pushes: the constant's number, the value, the
//              address of the body, or the action of a deferred word
//   record+8   the code it goes on to: a return, the code after does>, or
//              EXECUTE for a deferred word
//
//   xt-8:  .quad record
//   xt:    LDR X9, xt-8
//          STR X20, [X19, #-8]!
//          LDP X20, X10, [X9]
//          BR  X10
//
// `to`, `is` and defer! write the first cell and (does>) the second, so none of
// them writes to code. The body of a created word is right behind the record.
//
// The record's address is at xt-8, in the code region, for the stub, and for
// whatever has only an xt or a header. Nothing assumes where the record is:
// data_stub_close is the one place that decides, and that is HERE. The stub
// reaches it at any distance.
.equ DATA_STUB, 16                  // bytes of code
.equ DATA_RECORD, 2*CELL

.balign 8                           // so that the LDR has the offset it is copied for
data_stub_tmpl:
    LDR X9, .-CELL
    SAVE_TOP
    LDP X20, X10, [X9]
    BR X10

// data_stub_open — after build_header: room for the record's address, and the
// stub. The code starts on a cell boundary, so the header's code pointer moves.
// Clobbers X9-X11.
data_stub_open:
    CHECK_CODE 2*CELL+DATA_STUB
    ADD X21, X21, #2*CELL-1
    AND X21, X21, #~(CELL-1)
    ADR X9, colon_code_len_addr
    LDR X9, [X9]
    STR X21, [X9, #-CELL]           // the header's CodePtr
    ADR X9, data_stub_tmpl
    LDP X10, X11, [X9]
    STP X10, X11, [X21], #DATA_STUB
    RET

// data_stub_close — lay down the record at HERE, and finish the code and the header.
// X0 = the record's first cell (a created word's is worked out here), X1 = its
// second, X2 = the type code. Leaves HERE behind the record.
// Clobbers X0-X6, X9-X11.
data_stub_close:
    CHECK_DATA CELL+DATA_RECORD
    ADR X9, colon_code_len_addr
    LDR X9, [X9]
    LDR X10, [X9, #-CELL]           // X10 = xt
    SUB X11, X21, X10
    STR W11, [X9]                   // CodeLen
    ADR X9, data_here
    LDR X11, [X9]                   // X11 = the record
    ADD X11, X11, #CELL-1
    AND X11, X11, #~(CELL-1)
    STR X11, [X10, #-CELL]
    CMP W2, #T_CREATE
    B.NE 1f
    ADD X0, X11, #DATA_RECORD       // the body
1:  STP X0, X1, [X11], #DATA_RECORD
    STR X11, [X9]
    STP X29, X30, [SP, #-16]!
    STP X2, XZR, [SP, #-16]!
    SUB X0, X10, #CELL
    MOV X1, X21
    BL platform_flush_icache
    LDP X2, X9, [SP], #16
    LDP X29, X30, [SP], #16
    // The type, then HIDDEN. HIDDEN goes last: it is what says the word is
    // unfinished if a Ctrl-C arrives here.
    STRB W2, [X22, #9]
    LDRB W9, [X22, #8]
    AND W9, W9, #~F_HIDDEN
    STRB W9, [X22, #8]
    RET

// What a data word goes on to when there is nothing more to do.
data_stub_done:
    RET

// data_record — X9 = an xt, kept. Returns X10 = the record of the data word it
// belongs to, or 0 if it is any other code: the stub is what tells.
// Clobbers X11, X12.
data_record:
    MOV X10, XZR
    ADR X12, data_stub_tmpl
    LDR X11, [X9]
    LDR X12, [X12]                  // the LDR of xt-8 and the STR
    CMP X11, X12
    B.NE 1f
    LDR X10, [X9, #-CELL]
1:  RET

// ---------- VALUE ----------
// VALUE ( x "name" -- )
// Create a named value: a data word whose first cell TO writes.
.global forth_value
forth_value:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!

    // Pop value, save on return stack
    POP X9
    STP X9, XZR, [SP, #-16]!

    BL build_header
    CBNZ X0, .Lvalue_err

    BL data_stub_open
    LDP X0, X9, [SP], #16          // restore value
    ADR X1, data_stub_done
    MOV X2, #T_VALUE
    BL data_stub_close

    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lvalue_err:
    LDP X9, X10, [SP], #16
    PUSH X9
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- TO ----------
// TO ( x "name" -- ) IMMEDIATE
// The cell written is the first of the word's record, whose address is at xt-8.
.global forth_to
.global forth_is
forth_is:
    MOV X9, #1                      // is: defers only
    ADR X10, tois_mode
    STR X9, [X10]
    B .Ltois_body
.global forth_to
forth_to:
    ADR X10, tois_mode              // to: values or defers
    STR XZR, [X10]
.Ltois_body:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    BL forth_parse_word

    // A local in scope beats a VALUE of the same name, exactly as it does when
    // read -- `to x` must not store into a global x the local is shadowing.
    // `is` is excluded: it targets deferred words, and a local is not one.
    ADR X9, state
    LDR X9, [X9]
    CBZ X9, .Lto_not_local
    ADR X9, locals_count
    LDR X9, [X9]
    CBZ X9, .Lto_not_local
    BL locals_lookup                // X0 = index, or -1; args left on the stack
    CMN X0, #1
    B.EQ .Lto_not_local
    // It IS a local. `is` targets deferred words and a local is not one -- but
    // falling through would find the SHADOWED global and write that instead,
    // silently, which is the same shape of bug as does> reading a dead frame.
    ADR X9, tois_mode
    LDR X9, [X9]
    CBNZ X9, .Lto_is_local
    DROPN 2                         // drop the name
    BL compile_local_store
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B wait_settle
.Lto_is_local:
    MOV X9, X20
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]
    ADR X10, err_token_addr
    STR X9, [X10]
    DROPN 2
    ADR X9, err_pfx_addr
    ADR X10, msg_is_local
    STR X10, [X9]
    ADR X9, err_pfx_len
    MOV X10, #msg_is_local_len
    STR X10, [X9]
    B .Lcf_abort
.Lto_not_local:

    // Stash the name for the type-error message (find consumes it)
    LDR X9, [X19]
    ADR X10, tois_name
    STR X9, [X10]
    MOV X9, X20
    ADR X10, tois_name_len
    STR X9, [X10]
    BL forth_find
    MOV X23, X20                    // flag
    CBZ X23, .Lto_not_found

    DROPN 1                         // drop flag
    POP X0                         // pop xt

    // Type check (Flags2 of the entry FIND matched). A store into an untyped
    // word would silently corrupt its compiled code.
    ADR X9, found_entry
    LDR X9, [X9]
    LDRB W9, [X9, #9]
    AND W9, W9, #F2_TYPE_MASK
    CMP W9, #T_DEFER
    B.EQ .Lto_target_ok
    ADR X10, tois_mode
    LDR X10, [X10]
    CBNZ X10, .Lto_type_err         // is: defers only
    CMP W9, #T_VALUE
    B.NE .Lto_type_err              // to: values or defers
.Lto_target_ok:

    LDR X23, [X0, #-CELL]           // X23 = the word's cell

    // Check STATE
    ADR X9, state
    LDR X9, [X9]
    CBNZ X9, .Lto_compile

    // Interpret mode: pop x, store to value address
    POP X9
    STR X9, [X23]
    MOV X9, #1                      // signal a direct TO/IS so the session log can
    ADR X10, assign_flag            //   persist this line (read via (assign?))
    STR X9, [X10]
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lto_compile:
    // Compile mode: what `cell !` would compile, the cell's address known
    MOV X0, X23
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, .Lto_plain
    MOV X1, #WAIT_ADDRESS
    BL wait_push
    ADR X0, forth_store
    ADRP X1, dict_store
    ADD  X1, X1, :lo12:dict_store
    BL compile_ref
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B wait_settle
.Lto_plain:                         // LITERAL(addr) + BL(forth_store)
    BL compile_literal_imm
    ADR X0, forth_store
    BL compile_call_tail
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lto_type_err:
    ADR X0, tois_name
    LDR X0, [X0]
    ADR X1, tois_name_len
    LDR X1, [X1]
    BL platform_write               // the offending name
    ADR X9, tois_mode
    LDR X9, [X9]
    CBZ X9, .Lto_err_to
    ADR X0, msg_not_defer
    MOV X1, #msg_not_defer_len
    B .Lto_err_say
.Lto_err_to:
    ADR X0, msg_not_value
    MOV X1, #msg_not_value_len
.Lto_err_say:
    BL platform_write
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B forth_abort

.Lto_not_found:
    DROPN 1                         // drop 0 flag
    MOV X9, X20
    CBZ X9, .Lto_type_err           // no name on the line: the message says more
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]
    ADR X10, err_token_addr
    STR X9, [X10]
    DROPN 2
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B .Lcf_abort

// ---------- (assign?) ----------
// (assign?) ( -- flag )  Read and clear the one-shot "a direct TO/IS happened"
// flag (set only by forth_to's interpret-mode store). Used by the session
// capture to persist an assignment line that defined no new word.
.global forth_assign_query
forth_assign_query:
    ADR X10, assign_flag
    LDR X9, [X10]
    STR XZR, [X10]
    PUSH X9
    RET

// ---------- DEFER ----------
// DEFER ( "name" -- )  Create a deferred (vectored) word. Executing it runs the
// xt in the first cell of its record, the cell VALUE keeps its number in; set
// that xt with IS. It is a data word that goes on to EXECUTE: it pushes the xt
// and branches, so the action runs in this word's place, with the caller's return
// address in X30, exactly as a reference compiled in place leaves it
// (compile_defer_ref). R> DROP in an action then means the same thing whichever
// way it was reached.
//
// The cell starts out pointing at a few instructions compiled behind the stub,
// which push this word's own header and report "<name>: uninitialized deferred
// word"; once IS has overwritten the cell nothing reaches them.
.global forth_defer
forth_defer:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!

    BL build_header
    CBNZ X0, .Ldefer_err

    BL data_stub_open
    MOV X23, X21                    // the first action: what comes next
    MOV X0, X22                     // this word's header (nt)
    BL compile_literal_imm
    ADR X0, forth_undef_defer
    BL compile_call                 // never returns, so it needs no prolog
    MOV X0, X23
    ADR X1, forth_execute
    MOV X2, #T_DEFER
    BL data_stub_close

    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Ldefer_err:
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// Uninitialized-defer trap ( nt -- ): print "<name>: uninitialized deferred
// word" and abort. Reached only from the code DEFER compiles behind the stub; nt
// is the deferred word's own header, pushed there.
.global forth_undef_defer
forth_undef_defer:
    POP X9                          // pop nt
    ADD X0, X9, #10                 // name text
    LDRB W1, [X9, #8]
    AND X1, X1, #F_LENMASK          // name length
    BL platform_write
    ADR X0, msg_undef_defer
    MOV X1, #msg_undef_defer_len
    BL platform_write
    B forth_abort

// defer! ( xt2 xt1 -- )  set the action of the deferred word xt1 to xt2. Standard
// Forth 2012. Like IS it refuses anything else, which has no such cell. An xt has
// no way back to its header, so this looks for what only a deferred word has: a
// record that goes on to EXECUTE.
.global forth_defer_store
forth_defer_store:
    NEED 2
    MOV X9, X20
    LDR X13, [X19]        //  X9 = xt1, X13 = xt2
    STP X29, X30, [SP, #-16]!
    BL data_record
    LDP X29, X30, [SP], #16
    CBZ X10, .Lds_type_err
    LDR X11, [X10, #CELL]
    ADR X12, forth_execute
    CMP X11, X12
    B.NE .Lds_type_err
    STR X13, [X10]
    DROPN 2
    RET
.Lds_type_err:
    ADR X0, msg_defer_store
    MOV X1, #msg_defer_store_len
    BL platform_write
    B forth_abort

// defer@ ( xt1 -- xt2 )  fetch a deferred word's current action, the cell IS
// writes. Standard Forth 2012. Like defer! it refuses anything else, and tells a
// deferred word the same way: a record that goes on to EXECUTE.
.global forth_defer_fetch
forth_defer_fetch:
    NEED 1
    MOV X9, X20                         // xt1
    STP X29, X30, [SP, #-16]!
    BL data_record
    LDP X29, X30, [SP], #16
    CBZ X10, .Ldf_type_err
    LDR X11, [X10, #CELL]
    ADR X12, forth_execute
    CMP X11, X12
    B.NE .Ldf_type_err
    LDR X9, [X10]
    MOV X20, X9
    RET
.Ldf_type_err:
    ADR X0, msg_defer_fetch
    MOV X1, #msg_defer_fetch_len
    BL platform_write
    B forth_abort

// ---------- :NONAME ----------
// :NONAME ( -- xt )
.global forth_noname
forth_noname:
    // Begin an anonymous colon definition. Builds a REAL dictionary header —
    // empty (unfindable) name, Flags2 type T_NONAME — so the body carries the
    // same source metadata as a named word: SEE can show a defer's :noname
    // action and the capture log can replay it. Pushes the xt (the code area, exactly
    // what the header's CodePtr points to); ; finishes it like a named word.
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!

    BL build_header_anon            // fails only if a definition is still open
    CBNZ X0, .Lnoname_done          // ...in which case touch nothing

    // Tag Flags2: anonymous definition (X22 = new entry)
    MOV W9, #T_NONAME
    STRB W9, [X22, #9]

    // xt = the code pointer (code area), saved before the prolog is compiled there
    MOV X23, X21

    // Compile prolog (STP X29, X30, [SP, #-16]!)
    BL compile_prolog

    // Push xt to data stack
    PUSH X23

    TAIL_RESET
    // Save DSP AFTER pushing xt (so ; sees balanced stack)
    ADR X9, colon_dsp
    STR X19, [X9]

    // Enter compile mode
    ADR X9, state
    MOV X10, #-1
    STR X10, [X9]

.Lnoname_done:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- ?DO ----------
// ?DO ( limit index -- ) (R: -- limit index)  IMMEDIATE, COMPILE_ONLY
// Skips the loop body if limit == index. In BasicForth this is the SAME code
// DO emits — both zero-trip on equal bounds; ?DO is kept as the standard,
// portable spelling.
.global forth_question_do
forth_question_do:
    B forth_do

// ---------- WORDS ----------
// WORDS ( -- )
// Print all words in the dictionary.
.global forth_words
forth_words:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    MOV X23, X22                    // X23 = current entry (start at LATEST)

.Lwords_loop:
    CBZ X23, .Lwords_done           // NULL link = end of dictionary

    // Extract name length from flags byte (offset 8)
    LDRB W9, [X23, #8]
    AND W9, W9, #F_LENMASK
    CBZ W9, .Lwords_next            // empty name (:NONAME entry) — skip

    // Name starts at offset 10
    ADD X0, X23, #10                // X0 = name address
    MOV X1, X9                      // X1 = name length
    BL platform_write

    // Print space
    SUB SP, SP, #16
    MOV W9, #' '
    STRB W9, [SP]
    MOV X0, SP
    MOV X1, #1
    BL platform_write
    ADD SP, SP, #16

.Lwords_next:
    // Follow link to next entry
    LDR X23, [X23]
    B .Lwords_loop

.Lwords_done:
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- KEY? ----------
// KEY? ( -- flag )
.global forth_key_q
forth_key_q:
    STP X29, X30, [SP, #-16]!
    BL platform_raw_mode            // lazily enter raw mode on first interactive input
    BL platform_key_ready           // X0 = count
    CMP X0, #0
    CSETM X9, NE                    // -1 if ready, 0 if not
    PUSH X9
    LDP X29, X30, [SP], #16
    RET

// ---------- MS ----------
// MS ( u -- )
.global forth_ms
forth_ms:
    STP X29, X30, [SP, #-16]!
    POP X0                         // pop milliseconds
    BL platform_ms
    LDP X29, X30, [SP], #16
    RET

// ---------- PAGE ----------
// PAGE ( -- )
.global forth_page
forth_page:
    STP X29, X30, [SP, #-16]!
    BL platform_page
    LDP X29, X30, [SP], #16
    RET

// ---------- AT-XY ----------
// AT-XY ( u1 u2 -- ) u1=column, u2=row
.global forth_at_xy
forth_at_xy:
    STP X29, X30, [SP, #-16]!
    POP X1                         // u2 = row (top)
    POP X0                         // u1 = col (second)
    BL platform_at_xy
    LDP X29, X30, [SP], #16
    RET

// ---------- (ATTR!) ----------
// (attr!) ( n -- )
// Semantic text-attribute request: 0-15 = foreground color (VGA/QBasic
// palette), 16 = bold, 17 = reverse, 18 = reset, 19 = italic, 20-35 = background
// color. The platform layer maps the code (ANSI SGR on Linux) and emits nothing
// when stdout is not a terminal. User-facing words COLOR / BACKGROUND / BOLD /
// REVERSE / NORMAL / ITALIC are defined in core.fs.
.global forth_text_attr
forth_text_attr:
    STP X29, X30, [SP, #-16]!
    POP X0                         // pop attribute code
    BL platform_text_attr
    LDP X29, X30, [SP], #16
    RET

// ---------- SCREEN-WIDTH ----------
// SCREEN-WIDTH ( -- u )
.global forth_screen_w
forth_screen_w:
    STP X29, X30, [SP, #-16]!
    BL platform_screen_width
    PUSH X0
    LDP X29, X30, [SP], #16
    RET

// ---------- SCREEN-HEIGHT ----------
// SCREEN-HEIGHT ( -- u )
.global forth_screen_h
forth_screen_h:
    STP X29, X30, [SP, #-16]!
    BL platform_screen_height
    PUSH X0
    LDP X29, X30, [SP], #16
    RET

// ---------- INCLUDE ----------
// INCLUDE ( "filename" -- )
// Parse the next word from input and load it as a Forth source file.
.global forth_include
forth_include:
    STP X29, X30, [SP, #-16]!
    BL forth_parse_word             // ( -- c-addr u )
    BL forth_included               // ( c-addr u -- )
    LDP X29, X30, [SP], #16
    RET

// ---------- Command-line arguments (Tier 3) ----------
// ARGC and ARGV are variables (mirroring gforth): they push the address of the
// mutable count/base cells, so `argc @` and `argv @` work. arg_base is a char**
// into the OS argv vector; SHIFT-ARGS / NEXT-ARG consume from the front.

// ARGC ( -- a-addr ) — address of the argument-count cell.
.global forth_argc
forth_argc:
    ADR X9, arg_count
    PUSH X9
    RET

// ARGV ( -- a-addr ) — address of the argv-base cell (a-addr @ -> char**).
.global forth_argv
forth_argv:
    ADR X9, arg_base
    PUSH X9
    RET

// ARG ( u -- c-addr u ) — the uth argument as a string; ( 0 0 ) if out of range.
.global forth_arg
forth_arg:
    NEED 1
    MOV X1, X20                     // X1 = u (index)
    ADR X9, arg_count
    LDR X2, [X9]                    // X2 = count
    CMP X1, X2
    B.HS .Larg_oob                  // u >= count (unsigned)
    ADR X9, arg_base
    LDR X3, [X9]                    // X3 = char** base
    LDR X4, [X3, X1, LSL #3]        // X4 = char* = base[u]
    MOV X5, #0                      // strlen
.Larg_strlen:
    LDRB W6, [X4, X5]
    CBZ W6, .Larg_done
    ADD X5, X5, #1
    B .Larg_strlen
.Larg_done:
    MOV X20, X4                     // replace u with c-addr
    PUSH X5                         // push len
    RET
.Larg_oob:
    MOV X9, #0
    MOV X20, X9                     // c-addr = 0
    PUSH X9                         // len = 0
    RET

// SHIFT-ARGS ( -- ) — delete arg[1], shifting the rest left and decrementing
// argc. O(1): copy arg[0] forward into slot 1, then advance the base by a cell
// (keeps arg[0] = program name). No-op when there is no arg[1] (count < 2).
.global forth_shift_args
forth_shift_args:
    ADR X9, arg_count
    LDR X0, [X9]
    CMP X0, #2
    B.LO .Lshift_done               // count < 2 -> nothing to shift
    ADR X10, arg_base
    LDR X1, [X10]                   // char** base
    LDR X2, [X1]                    // base[0] (program name)
    STR X2, [X1, #CELL]             // base[1] = base[0]
    ADD X1, X1, #CELL               // base += 1
    STR X1, [X10]
    SUB X0, X0, #1
    STR X0, [X9]                    // count -= 1
.Lshift_done:
    RET

// NEXT-ARG ( -- c-addr u ) — return arg[1] and consume it via SHIFT-ARGS;
// ( 0 0 ) when no argument remains.
.global forth_next_arg
forth_next_arg:
    ADR X9, arg_count
    LDR X0, [X9]
    CMP X0, #2
    B.LO .Lnext_empty               // no arg[1]
    ADR X10, arg_base
    LDR X1, [X10]
    LDR X4, [X1, #CELL]             // char* = base[1]
    MOV X5, #0                      // strlen
.Lnext_strlen:
    LDRB W6, [X4, X5]
    CBZ W6, .Lnext_got
    ADD X5, X5, #1
    B .Lnext_strlen
.Lnext_got:
    PUSH X4                         // push c-addr
    PUSH X5                         // push len
    STR X30, [SP, #-16]!            // save LR across the call
    BL forth_shift_args             // consume arg[1]
    LDR X30, [SP], #16
    RET
.Lnext_empty:
    MOV X9, #0
    PUSH X9                         // c-addr = 0
    PUSH X9                         // len = 0
    RET

// BYE-CODE ( n -- ) — exit with status n, silent (no "Goodbye!" banner) so a
// utility's output is not corrupted.
.global forth_bye_code
forth_bye_code:
    POP X0                          // status = TOS, pop
    B platform_exit

// ---------- WRITE-FILE ----------
// WRITE-FILE ( c-addr u fileid -- ior )
// Write u bytes at c-addr to the file descriptor fileid. Returns ior: 0 on
// success, else the positive errno. Loops over write() until ALL u bytes are
// written (a short write is not success), so a partial write can never silently
// truncate output. fileid is a raw OS fd (stdin/stdout/stderr = 0/1/2).
.global forth_write_file
forth_write_file:
    NEED 3
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!      // callee-saved: loop state across the syscall
    STR X25, [SP, #-16]!
    MOV X23, X20                   // fd
    LDR X25, [X19]                 // remaining = u
    LDR X24, [X19, #CELL]          // ptr = c-addr
    DROPN 2                        // pop fileid + u; TOS slot ← ior
.Lwf_loop:
    CBZ X25, .Lwf_ok               // all bytes written
    MOV X0, X23                    // fd
    MOV X1, X24                    // ptr
    MOV X2, X25                    // remaining
    BL platform_write_fd           // X0 = bytes written or -errno
    CMP X0, #0
    B.LT .Lwf_err                  // negative → error
    B.EQ .Lwf_zero                 // 0 bytes and no error → avoid spinning
    ADD X24, X24, X0               // ptr += n
    SUB X25, X25, X0               // remaining -= n
    B .Lwf_loop
.Lwf_ok:
    MOV X20, XZR                   // ior = 0 (success)
    B .Lwf_ret
.Lwf_zero:
    MOV X0, #5                     // EIO (5): made no progress
    MOV X20, X0
    B .Lwf_ret
.Lwf_err:
    NEG X0, X0                     // ior = errno (positive)
    MOV X20, X0
.Lwf_ret:
    LDR X25, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- File access (Phase 4) ----------
// fileid is a raw OS file descriptor; ior is 0 on success, else positive errno.

// OPEN-FILE   ( c-addr u fam -- fileid ior )  open an existing file
// CREATE-FILE ( c-addr u fam -- fileid ior )  create/truncate (mode 0666)
// fam is the access method from R/O (0), W/O (1) or R/W (2).
.global forth_open_file
forth_open_file:
    NEED 3
    STP X29, X30, [SP, #-16]!
    MOV X2, X20                     // fam (abstract: R/O=0 W/O=1 R/W=2; the
                                    //   platform layer maps it to OS flags)
    LDR X1, [X19]                   // u (path length)
    LDR X0, [X19, #CELL]            // c-addr (path)
    DROPN 1                         // pop fam → ( c-addr u )
    BL platform_open_file_mode      // X0 = fd or -errno
    B .Lopen_result
.global forth_create_file
forth_create_file:
    NEED 3
    STP X29, X30, [SP, #-16]!
    MOV X2, X20                     // fam (platform adds O_CREAT|O_TRUNC, mode 0666)
    LDR X1, [X19]                   // u (path length)
    LDR X0, [X19, #CELL]            // c-addr (path)
    DROPN 1                         // pop fam → ( c-addr u )
    BL platform_create_file         // X0 = fd or -errno
.Lopen_result:
    CMP X0, #0
    B.LT .Lopen_err
    STR X0, [X19]                   // fileid = fd (c-addr slot)
    MOV X20, XZR                    // ior = 0 (u slot)
    LDP X29, X30, [SP], #16
    RET
.Lopen_err:
    NEG X0, X0                      // errno
    STR XZR, [X19]                  // fileid = 0
    MOV X20, X0                     // ior = errno
    LDP X29, X30, [SP], #16
    RET

// CLOSE-FILE ( fileid -- ior )
.global forth_close_file
forth_close_file:
    NEED 1
    STP X29, X30, [SP, #-16]!
    MOV X0, X20                     // fileid
    BL platform_close_file          // X0 = 0 or -errno
    CMP X0, #0
    B.LT .Lclose_err
    MOV X20, XZR                    // ior = 0
    LDP X29, X30, [SP], #16
    RET
.Lclose_err:
    NEG X0, X0
    MOV X20, X0                     // ior = errno
    LDP X29, X30, [SP], #16
    RET

// READ-FILE ( c-addr u1 fileid -- u2 ior )  read up to u1 bytes; u2 = actual
.global forth_read_file
forth_read_file:
    NEED 3
    STP X29, X30, [SP, #-16]!
    MOV X0, X20                     // fileid
    LDR X2, [X19]                   // u1 (count)
    LDR X1, [X19, #CELL]            // c-addr (buffer)
    DROPN 1                         // pop fileid → ( c-addr u1 )
    BL platform_read_file           // X0 = bytes read or -errno
    CMP X0, #0
    B.LT .Lread_err
    STR X0, [X19]                   // u2 = bytes (c-addr slot)
    MOV X20, XZR                    // ior = 0
    LDP X29, X30, [SP], #16
    RET
.Lread_err:
    NEG X0, X0
    STR XZR, [X19]                  // u2 = 0
    MOV X20, X0                     // ior = errno
    LDP X29, X30, [SP], #16
    RET

// (getdents) ( fileid buf count -- n )  read directory entries into buf.
// n = bytes filled, 0 at end of directory, or a negative errno. The dirent
// records are parsed in core.fs; this is just the raw syscall.
.global forth_getdents
forth_getdents:
    NEED 3
    STP X29, X30, [SP, #-16]!
    MOV X2, X20                     // count
    LDR X1, [X19]                   // buf
    LDR X0, [X19, #CELL]            // fileid (fd)
    DROPN 2                         // pop count + buf; TOS slot ← n
    BL platform_getdents            // X0 = bytes or -errno
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// chdir ( c-addr u -- ior )  change the CWD to the path; ior 0 = ok, else -errno.
// The path is copied to a scratch buffer and NUL-terminated for the syscall.
.global forth_chdir
forth_chdir:
    NEED 2
    STP X29, X30, [SP, #-16]!
    MOV X2, X20                     // u (length)
    LDR X1, [X19]                   // c-addr
    DROPN 1                         // pop u; TOS slot ← ior
    CMP X2, #ABS_PATH_MAX
    B.HS .Lchdir_toolong            // u >= ABS_PATH_MAX -> no room for path + NUL
    ADR X3, chdir_buf
    MOV X4, #0                      // copy index
.Lchdir_copy:
    CMP X4, X2
    B.HS .Lchdir_copydone
    LDRB W5, [X1, X4]
    STRB W5, [X3, X4]
    ADD X4, X4, #1
    B .Lchdir_copy
.Lchdir_copydone:
    STRB WZR, [X3, X4]              // NUL-terminate
    ADR X0, chdir_buf
    BL platform_chdir               // X0 = 0 or -errno
    MOV X20, X0                     // ior
    LDP X29, X30, [SP], #16
    RET
.Lchdir_toolong:
    MOV X0, #-36                    // -ENAMETOOLONG
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// (exec?) ( c-addr u -- flag )  true if the path names a file this process can
// execute. Backs NEEDS-CMD's PATH walk, which asks this once per PATH element
// and wants a plain yes/no: every failure (absent, not executable, a directory,
// a dangling symlink) means the same thing to a search -- keep looking. A path
// too long for the buffer answers false for the same reason; there is nothing
// runnable at a name we cannot even form.
.global forth_exec_q
forth_exec_q:
    NEED 2
    STP X29, X30, [SP, #-16]!
    MOV X2, X20                     // u (length)
    LDR X1, [X19]                   // c-addr
    DROPN 1                         // pop u; TOS slot ← flag
    CMP X2, #ABS_PATH_MAX
    B.HS .Lexecq_no                 // u >= ABS_PATH_MAX -> no room for path + NUL
    ADR X3, access_buf
    MOV X4, #0                      // copy index
.Lexecq_copy:
    CMP X4, X2
    B.HS .Lexecq_copydone
    LDRB W5, [X1, X4]
    STRB W5, [X3, X4]
    ADD X4, X4, #1
    B .Lexecq_copy
.Lexecq_copydone:
    STRB WZR, [X3, X4]              // NUL-terminate
    ADR X0, access_buf
    BL platform_exec_q              // X0 = 0 if executable
    CBNZ X0, .Lexecq_no
    MOV X0, #-1                     // true
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET
.Lexecq_no:
    MOV X20, XZR                    // false
    LDP X29, X30, [SP], #16
    RET

// (startup-dir) ( -- c-addr u )  absolute directory BasicForth was launched in
// (u = 0 if getcwd failed at boot). Backs bare `cd` and session.fs pinning.
.global forth_startup_dir
forth_startup_dir:
    ADR X9, startup_dir
    PUSH X9                         // c-addr
    ADR X9, startup_dir_len
    LDR X9, [X9]
    PUSH X9                         // u
    RET

// (cwd) ( -- c-addr u )  the current working directory, freshly read via getcwd
// into a static buffer (u = 0 if getcwd fails). Backs `pwd`.
.global forth_cwd
forth_cwd:
    STP X29, X30, [SP, #-16]!
    ADR X0, cwd_buf
    MOV X1, #ABS_PATH_MAX
    BL platform_getcwd              // X0 = bytes incl NUL, or -errno
    CMP X0, #0
    B.GT .Lcwd_ok
    MOV X0, #0                      // failure -> length 0
    B .Lcwd_push
.Lcwd_ok:
    SUB X0, X0, #1                  // drop the trailing NUL
.Lcwd_push:
    ADR X9, cwd_buf
    PUSH X9                         // c-addr
    PUSH X0                         // u
    LDP X29, X30, [SP], #16
    RET

// (home-dir) ( -- c-addr u )  the HOME environment value and length (0 0 if HOME
// is unset). Backs `cd ~`.
.global forth_home_dir
forth_home_dir:
    ADR X9, home_ptr
    LDR X9, [X9]
    PUSH X9                         // c-addr
    ADR X9, home_len
    LDR X9, [X9]
    PUSH X9                         // u
    RET

// (docs-path) ( -- c-addr u )  the BASICFORTH_DOCS value and length (0 0 unset).
.global forth_docs_path
forth_docs_path:
    ADR X9, basicforth_docs
    LDR X0, [X9]
    PUSH X0                         // c-addr
    ADR X9, basicforth_docs_len
    LDR X0, [X9]
    PUSH X0                         // u
    RET

// (forth-path) ( -- c-addr u )  the BASICFORTH_PATH value and length (0 0 unset).
// The interpreter's own search path, which is NOT the same as getenv of that
// name: an installed binary derives it, so the environment can be empty while
// the path is set. Anything resolving a file must ask here, not the environment.
.global forth_forth_path
forth_forth_path:
    ADR X9, basicforth_path
    LDR X0, [X9]
    PUSH X0                         // c-addr
    ADR X9, basicforth_path_len
    LDR X0, [X9]
    PUSH X0                         // u
    RET

// (forth-path!) ( c-addr u -- )  replace the search path for the rest of the
// session. The string is NOT copied: the caller owns storage that must outlive
// the session (the dictionary does; PAD does not).
.global forth_forth_path_store
forth_forth_path_store:
    POP X0
    POP X1
    ADR X9, basicforth_path_len
    STR X0, [X9]
    ADR X9, basicforth_path
    STR X1, [X9]
    RET

// (docs-path!) ( c-addr u -- )  as above, for the help/tutorial search path.
.global forth_docs_path_store
forth_docs_path_store:
    POP X0
    POP X1
    ADR X9, basicforth_docs_len
    STR X0, [X9]
    ADR X9, basicforth_docs
    STR X1, [X9]
    RET

// FILE-SIZE ( fileid -- ud ior )  file size as a double cell, via fstat
.global forth_file_size
forth_file_size:
    NEED 1
    STP X29, X30, [SP, #-16]!
    MOV X0, X20                     // fileid
    BL platform_fstat               // X0 = size or -errno
    CMP X0, #0
    B.LT .Lfsize_err
    MOV X20, X0                     // ud-lo = size (overwrite fileid)
    PUSH XZR                        // push ud-hi = 0
    PUSH XZR                        // push ior = 0
    LDP X29, X30, [SP], #16
    RET
.Lfsize_err:
    NEG X0, X0                      // errno
    MOV X20, XZR                    // ud-lo = 0
    PUSH XZR                        // push ud-hi = 0
    PUSH X0                         // push ior = errno
    LDP X29, X30, [SP], #16
    RET

// RENAME-FILE ( c-addr1 u1 c-addr2 u2 -- ior )  rename file1 → file2 (atomic).
.global forth_rename_file
forth_rename_file:
    NEED 4
    STP X29, X30, [SP, #-16]!
    LDR X0, [X19, #2*CELL]          // c-addr1 (old)
    LDR X1, [X19, #CELL]            // u1
    LDR X2, [X19]                   // c-addr2 (new)
    MOV X3, X20                     // u2
    DROPN 3                         // pop 3 args; TOS slot ← ior
    BL platform_rename              // X0 = 0 or -errno
    CMP X0, #0
    B.LT .Lrename_err
    MOV X20, XZR                    // ior = 0
    LDP X29, X30, [SP], #16
    RET
.Lrename_err:
    NEG X0, X0
    MOV X20, X0                     // ior = errno
    LDP X29, X30, [SP], #16
    RET

// DELETE-FILE ( c-addr u -- ior )  remove the named file.
.global forth_delete_file
forth_delete_file:
    NEED 2
    STP X29, X30, [SP, #-16]!
    LDR X0, [X19]                   // c-addr
    POP X1                          // u; pop it, TOS slot ← ior
    BL platform_delete              // X0 = 0 or -errno
    NEG X0, X0
    MOV X20, X0                     // ior = 0 or errno
    LDP X29, X30, [SP], #16
    RET

// REPOSITION-FILE ( ud fileid -- ior )  the next read or write starts at byte ud.
// The platform takes a signed 64-bit offset, so a ud with a high cell can name
// no position: EINVAL, the answer lseek itself gives for a negative offset.
.global forth_reposition_file
forth_reposition_file:
    NEED 3
    STP X29, X30, [SP, #-16]!
    MOV X0, X20                     // fileid
    LDR X9, [X19]                   // ud-hi
    LDR X1, [X19, #CELL]            // ud-lo
    DROPN 2                         // pop 2; TOS slot ← ior
    CBNZ X9, .Lrepos_range
    BL platform_seek                // X0 = new offset or -errno
    CMP X0, #0
    B.LT .Lrepos_err
    MOV X20, XZR                    // ior = 0
    LDP X29, X30, [SP], #16
    RET
.Lrepos_err:
    NEG X0, X0
    MOV X20, X0                     // ior = errno
    LDP X29, X30, [SP], #16
    RET
.Lrepos_range:
    MOV X0, #22                     // EINVAL
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// GETENV ( c-addr u -- c-addr2 u2 )  the environment value named by c-addr/u.
// Length 0 means there is nothing to use; the ADDRESS then says which kind of
// nothing — 0 for unset, a real pointer for a variable set to the empty string.
// The result points into the process environment, not at a copy, so do not
// write through it and do not free it. Same depth in as out, so the name's
// cells are simply overwritten.
.global forth_getenv
forth_getenv:
    NEED 2
    STP X29, X30, [SP, #-16]!
    LDR X0, [X19]                   // c-addr (name)
    MOV X1, X20                     // u
    BL platform_getenv              // X0 = value, X1 = length (0 0 unset)
    STR X0, [X19]
    MOV X20, X1
    LDP X29, X30, [SP], #16
    RET

// entropy ( -- x ior )  one 64-bit value from the kernel's CSPRNG. ior is 0 on
// success; non-zero means X0 is meaningless, not that it is a bad number. The
// failure value cannot be folded into x: 0 is a legal random value, so a caller
// could not tell "unlucky" from "broken".
//
// Two STRs rather than one STP: STP would put its FIRST operand at the LOW
// address, which is TOS here, so the pair reads backwards from the stack
// comment. Spelling both stores out keeps the order impossible to misread.
.global forth_entropy
forth_entropy:
    STP X29, X30, [SP, #-16]!
    BL platform_random              // X0 = value, X1 = ior
    STP X0, X20, [X19, #-2*CELL]!  // on what was the top
    STR X0, [X19]                   // x
    MOV X20, X1                     // ior on top
    LDP X29, X30, [SP], #16
    RET

// (system) ( c-addr u -- status )  run a shell command via /bin/sh -c, blocking
// until it finishes; status is the child's exit code (0-255), or -1 on a
// fork/exec failure. The string is copied to a private NUL-terminated buffer
// (clamped to SYS_CMD_MAX-1). The foundation under `edit`'s external-editor
// spawn and any future `sh`/`!` words.
.equ SYS_CMD_MAX, 4096
.global forth_system
forth_system:
    NEED 2
    STR X30, [SP, #-16]!
    LDR X1, [X19]                   // c-addr (src)
    MOV X2, X20                     // u
    DROPN 1                         // pop u → TOS slot now = status
    MOV X3, #(SYS_CMD_MAX-1)
    CMP X2, X3
    CSEL X2, X2, X3, LS             // X2 = min(u, SYS_CMD_MAX-1)
    ADR X4, sys_cmd_buf
    MOV X5, #0
.Lsys_copy:
    CMP X5, X2
    B.GE .Lsys_copied
    LDRB W6, [X1, X5]
    STRB W6, [X4, X5]
    ADD X5, X5, #1
    B .Lsys_copy
.Lsys_copied:
    STRB WZR, [X4, X2]             // NUL-terminate
    MOV X0, X4                      // cmd ptr
    BL platform_system             // X0 = status
    LDR X30, [SP], #16
    MOV X20, X0
    RET

// (popen) ( c-addr u fam -- fd|-errno )  spawn a shell command with a pipe
// over its stdout (fam=r/o: read what it prints) or stdin (fam=w/o: write
// what it reads); returns the fd of our end, a plain fileid that read-file/
// read-line/write-file accept unchanged, or a negative errno. The command is
// copied to the (system) NUL buffer. Close with (pclose), never close-file.
.global forth_popen
forth_popen:
    NEED 3
    STR X30, [SP, #-16]!
    MOV X7, X20                     // fam
    LDR X2, [X19]                   // u
    LDR X1, [X19, #CELL]            // c-addr (src)
    DROPN 2                         // pop 2 → TOS slot = result
    MOV X3, #(SYS_CMD_MAX-1)
    CMP X2, X3
    CSEL X2, X2, X3, LS             // X2 = min(u, SYS_CMD_MAX-1)
    ADR X4, sys_cmd_buf
    MOV X5, #0
.Lpopen_copy:
    CMP X5, X2
    B.GE .Lpopen_copied
    LDRB W6, [X1, X5]
    STRB W6, [X4, X5]
    ADD X5, X5, #1
    B .Lpopen_copy
.Lpopen_copied:
    STRB WZR, [X4, X2]             // NUL-terminate
    MOV X0, X4                      // cmd ptr
    MOV X1, X7                      // fam
    BL platform_popen              // X0 = fd or -errno
    LDR X30, [SP], #16
    MOV X20, X0
    RET

// (pclose) ( fd -- status|-errno )  close a (popen) fd and reap the child;
// returns the child's exit status (0-255) or a negative errno.
.global forth_pclose
forth_pclose:
    NEED 1
    STR X30, [SP, #-16]!
    MOV X0, X20
    BL platform_pclose
    LDR X30, [SP], #16
    MOV X20, X0
    B break_check

// (tty?) ( -- f )  true when stdin is a terminal. Gates the dirty-guard prompt:
// an interactive session asks before discarding unsaved work; pipes and scripts
// never do.
.global forth_tty
forth_tty:
    STP X29, X30, [SP, #-16]!
    MOV X0, #0                      // fd 0 = stdin
    BL platform_isatty              // X0 = 1 tty / 0 not
    PUSH X0
    LDP X29, X30, [SP], #16
    RET

// (otty?) ( -- f )  true when stdout is a terminal. Gates output shaping (the
// pager's markdown rendering): a piped/redirected stdout must receive the
// file's bytes unchanged even when stdin is interactive — and vice versa.
.global forth_otty
forth_otty:
    STP X29, X30, [SP, #-16]!
    MOV X0, #1                      // fd 1 = stdout
    BL platform_isatty              // X0 = 1 tty / 0 not
    PUSH X0
    LDP X29, X30, [SP], #16
    RET

// ---------- Heap primitives (Phase 4) ----------
// Thin wrappers over the anonymous-mmap platform calls. The ANS MEMORY words
// ALLOCATE/FREE/RESIZE are built on these in core.fs; sign handling and the
// length-header bookkeeping live there.

// (mmap-anon) ( size -- addr )  addr is page-aligned, or a negative errno.
.global forth_mmap_anon
forth_mmap_anon:
    NEED 1
    STP X29, X30, [SP, #-16]!
    MOV X0, X20                     // size
    BL platform_mmap_anon           // X0 = addr or -errno
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// (munmap) ( addr size -- n )  n = 0 on success, or a negative errno.
.global forth_munmap
forth_munmap:
    NEED 2
    STP X29, X30, [SP, #-16]!
    POP X1                          // size, pop → TOS slot now = addr slot
    MOV X0, X20                     // addr
    BL platform_munmap              // X0 = 0 or -errno
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// ---------- Session hook registration (Phase 4) ----------
// (hook!) ( xt id -- )  register a session hook word by id: 0=session-seed,
// 1=capture-line, 2=capture-reset, 3=line-editor. core.fs registers its hook
// words here so the asm REPL/startup can call them; main.s reads
// session_hooks[id] and calls it.
.global forth_hook_store
forth_hook_store:
    POP X1                          // id, pop
    POP X0                          // xt, pop
    ADR X2, session_hooks
    STR X0, [X2, X1, LSL #3]        // session_hooks[id] = xt
    RET

// ---------- Dictionary restore points (MARKER) ----------
// (latest@) ( -- a )  push the LATEST register (newest dictionary entry).
.global forth_latest_at
forth_latest_at:
    PUSH X22                        // push LATEST (X22)
    RET

// (dict-record) ( -- u )  the size of a dictionary record, in bytes.
.global forth_dict_record
forth_dict_record:
    MOV X9, #DICT_RECORD
    PUSH X9
    RET

// (dict-save) ( a -- )  note in the record at a where the dictionary is now.
.global forth_dict_save
forth_dict_save:
    POP X16
    B dict_save

// (dict-restore) ( a -- )  rewind the dictionary to the record at a.
// MARKER's runtime calls this to forget everything defined after the marker.
.global forth_dict_restore
forth_dict_restore:
    STP X29, X30, [SP, #-16]!
    POP X16
    BL dict_restore
    LDP X29, X30, [SP], #16
    // Re-anchor fault recovery: without this, a guard fault after a forget
    // (-session/marker/reload) would restore the PRE-forget LATEST and the pointers and
    // resurrect the forgotten words.
    B dict_anchor_save

// (session-mark!) ( -- )  record where the dictionary is as the session restore
// point (set once at session startup, just past core.fs).
.global forth_session_mark
forth_session_mark:
    ADR X16, session_mark
    B dict_save

// (session-restore) ( -- )  rewind the dictionary to the session restore point,
// forgetting everything defined after it. No-op if no point was recorded.
.global forth_session_restore
forth_session_restore:
    ADR X16, session_mark
    LDR X17, [X16, #DR_LATEST]
    CBNZ X17, dict_restore
    RET

// (included?) ( c-addr u -- ior )  like INCLUDED, but leaves forth_included's
// result on the stack: 0 = clean load, non-zero = a line errored. RELOAD uses it
// to detect a bad session.fs (and skip re-syncing the log to a broken file).
.global forth_included_ior
forth_included_ior:
    STP X29, X30, [SP, #-16]!
    BL forth_included              // consumes ( c-addr u ); X0 = 0 or 1
    PUSH X0                        // push ior
    LDP X29, X30, [SP], #16
    RET

// ---------- (INC-OPENED?) ----------
// (INC-OPENED?) ( -- flag )
// True if the most recent include/included actually opened its file
// (incl_opened: cleared at forth_included entry, set on a successful open).
// core.fs builds REQUIRE and the interactive cannot-open report on this.
.global forth_inc_opened
forth_inc_opened:
    ADR X9, incl_opened
    LDR X9, [X9]
    CMP X9, #0
    CSETM X0, NE                   // 0 / -1 Forth flag
    PUSH X0                        // push flag
    RET

// ---------- MS@ ----------
// MS@ ( -- u )
// Return current monotonic milliseconds.
.global forth_ms_get
forth_ms_get:
    STP X29, X30, [SP, #-16]!
    BL platform_ms_get              // X0 = milliseconds
    PUSH X0
    LDP X29, X30, [SP], #16
    RET

// ---------- CURSOR-OFF ----------
// CURSOR-OFF ( -- )
// Hide the terminal cursor.
.global forth_cursor_off
forth_cursor_off:
    STP X29, X30, [SP, #-16]!
    BL platform_cursor_off
    LDP X29, X30, [SP], #16
    RET

// ---------- CURSOR-ON ----------
// CURSOR-ON ( -- )
// Show the terminal cursor.
.global forth_cursor_on
forth_cursor_on:
    STP X29, X30, [SP, #-16]!
    BL platform_cursor_on
    LDP X29, X30, [SP], #16
    RET

// ---------- HERE, ALLOT, COMMA, C-COMMA ----------

// HERE ( -- addr )
// Push where the next data goes. Inside a definition too: where its code goes is
// (code-here).
.global forth_here
forth_here:
    ADR X9, data_here
    LDR X9, [X9]
    PUSH X9
    RET

// ALLOT ( n -- )
.global forth_allot
forth_allot:
    POP X9                         // pop n
    // Bounds check: data_base <= HERE + n <= data_limit
    ADR X12, data_here
    LDR X10, [X12]
    ADD X10, X10, X9                // X10 = HERE + n
    ADR X11, data_base
    LDR X11, [X11]
    CMP X10, X11
    B.LO data_full
    ADR X11, data_limit
    LDR X11, [X11]
    CMP X10, X11
    B.HI data_full
    STR X10, [X12]
    RET

// , ( x -- )
.global forth_comma
forth_comma:
    CHECK_DATA 8
    POP X9                         // pop x
    STR X9, [X10, #-CELL]           // X10 = HERE + 8, from the check
    ADR X9, data_here
    STR X10, [X9]
    RET

// C, ( c -- )
.global forth_c_comma
forth_c_comma:
    CHECK_DATA 1
    POP X9                         // pop c
    STRB W9, [X10, #-1]             // X10 = HERE + 1, from the check
    ADR X9, data_here
    STR X10, [X9]
    RET

// ---------- CREATE ----------

// CREATE ( "name" -- )
// Parse name, build dictionary header, and make a data word that pushes the
// address of the data field, which starts at HERE. Does not enter compile mode.
.global forth_create
forth_create:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!

    BL build_header
    CBNZ X0, .Lcreate_done         // error → bail

    BL data_stub_open
    ADR X1, data_stub_done
    MOV X2, #T_CREATE
    BL data_stub_close

.Lcreate_done:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- CONSTANT ----------

// CONSTANT ( x "name" -- )
// Parse name, build dictionary header, and make a data word that pushes x.
.global forth_constant
forth_constant:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!

    // Pop value from data stack, save on return stack (build_header clobbers X23-X26)
    POP X9
    STP X9, XZR, [SP, #-16]!       // save value (+ padding for alignment)

    BL build_header
    CBNZ X0, .Lconst_err           // error → bail

    BL data_stub_open
    LDP X0, X9, [SP], #16          // restore value
    ADR X1, data_stub_done
    MOV X2, #T_CONSTANT
    BL data_stub_close

    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lconst_err:
    LDP X9, X10, [SP], #16         // restore saved value
    PUSH X9                        // push it back onto data stack
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// ---------- DOES> ----------

// (DOES>) runtime helper — called during defining word execution.
// Points the newest word at the does-body: the code it goes on to after it has
// pushed its cell is in the second cell of its record, so no code is written.
// does_body = X30 + 8 (skip LDP + RET compiled after BL to us).
//
// The word's type code changes with it. It is 0 while that is being done, since a
// Ctrl-C can stop here and a plain call is right either way.
//
// Two kinds of word are not data words. A colon definition, or a :noname, has no
// record and nothing to go on to: that is an error, and its code is left as it
// was. And after a marker run between CREATE and DOES>, LATEST is not the word
// that colon_code_len_addr was left at; that one is gone, and nothing is done.
.global forth_does_runtime
forth_does_runtime:
    STP X29, X30, [SP, #-16]!
    MOV X10, X22
    BL meta_from_entry              // X10 = its metadata block; clobbers X11
    LDP X29, X30, [SP], #16
    SUB X10, X10, #4                // its CodeLen field
    ADR X9, colon_code_len_addr
    LDR X9, [X9]
    CMP X10, X9
    B.NE 2f
    ADD X12, X30, #8                // X12 = does_body (skip LDP 4 + RET 4)
    LDRB W9, [X22, #9]
    AND W11, W9, #F2_TYPE_MASK
    CBZ W11, 1f
    CMP W11, #T_NONAME
    B.EQ 1f
    STRB WZR, [X22, #9]
    LDR X10, [X10, #-CELL]          // its xt
    LDR X10, [X10, #-CELL]          // its record
    STR X12, [X10, #CELL]
    MOV W9, #T_DOES
    STRB W9, [X22, #9]
2:  RET
1:  // A colon definition: refused
    ADR X0, msg_does_colon
    MOV X1, #msg_does_colon_len
    BL platform_write
    B forth_abort

// DOES> ( -- )  IMMEDIATE, COMPILE_ONLY
// Compile-time: emit BL (does>) + epilog, then compile prolog for
// the does-body. ; will close the does-body with its own epilog+RET.
.global forth_does
forth_does:
    // A does> body runs when the CREATED word is executed -- long after the
    // defining word returned and its frame was popped. A local referenced there
    // reads a dead slot: it did not crash, it returned a WRONG NUMBER.
    ADR X9, locals_count
    LDR X9, [X9]
    CBZ X9, .Ldoes_ok
    ADR X9, err_pfx_addr
    ADR X10, msg_does_locals
    STR X10, [X9]
    ADR X9, err_pfx_len
    MOV X10, #msg_does_locals_len
    STR X10, [X9]
    B .Lcf_abort
.Ldoes_ok:
    STP X29, X30, [SP, #-16]!
    // Compile BL forth_does_runtime
    ADR X0, forth_does_runtime
    BL compile_call
    // Compile epilog+RET (ends defining word's normal path)
    BL compile_ret
    // Compile prolog for does-body (needs its own frame for BL calls)
    BL compile_prolog
    // Does-body starts here. Subsequent words compile into it.
    // ; will close it with epilog+RET.
    ADR X9, rs_note                 // and finds nothing on the return stack
    STP XZR, XZR, [X9]              // and rs_lost
    LDP X29, X30, [SP], #16
    B body_does

// ---------- BASE / PAD ----------

// BASE ( -- a-addr )  Push address of BASE variable.
.global forth_base
forth_base:
    TLS_ADDR X9, base
    PUSH X9
    RET

// SEED ( -- a-addr )  Push the address of THIS thread's RNG state.
// An address, not a value, so `42 seed !` and `seed @` read exactly as they did
// when this was a Forth `variable` -- the cell simply moved into TLS.
.global forth_seed
forth_seed:
    TLS_ADDR X9, seed
    PUSH X9
    RET

// PAD ( -- c-addr )  Push address of PAD scratch buffer.
.global forth_pad
forth_pad:
    ADR X9, pad
    PUSH X9
    RET

// HLD ( -- a-addr )  Push address of HLD variable (for pictured output).
.global forth_hld
forth_hld:
    ADR X9, hld
    PUSH X9
    RET

// # ( ud1 -- ud2 )  Divide the double ud1 by BASE and HOLD the remainder as a
// digit: 0-9, then A-Z. ud2 is the quotient. One digit of pictured output.
//
// #S ( ud -- 0 0 )  Repeat # until the quotient is zero: at least one digit.
//
// Both leave the stack depth alone and write the digit BEFORE moving HLD, so
// a Ctrl-C that abandons one part-way leaves nothing half-updated. Only
// caller-saved registers are used, and the helper is reached by a plain
// branch and returns through X15, so X30 is never disturbed.
//
// A BASE below 2 cannot divide. It gives one '0' and a zero quotient, so #S
// always ends.
.global forth_sharp
forth_sharp:
    TLS_ADDR X9, base
    LDR X11, [X9]                   // X11 = BASE
    ADR X0, hld
    LDR X1, [X0]                    // X1 = HLD
    NEED 2
    MOV X10, X20                    // X10 = high cell
    LDR X9, [X19]                   // X9 = low cell
    ADR X15, 1f
    B sharp_digit
1:  STR X9, [X19]
    MOV X20, X10
    STR X1, [X0]
    RET

.global forth_sharp_s
forth_sharp_s:
    TLS_ADDR X9, base
    LDR X11, [X9]
    ADR X0, hld
    LDR X1, [X0]
    NEED 2
    MOV X10, X20
    LDR X9, [X19]
    ADR X15, 1f
0:  B sharp_digit
1:  ORR X12, X10, X9
    CBNZ X12, 0b
    STR X9, [X19]                   //
    MOV X20, X10                    //  both zero
    STR X1, [X0]
    RET

// sharp_digit (internal): one digit of X10:X9 (high:low) in base X11, stored
// at --X1. X10:X9 becomes the quotient. Returns to X15. Clobbers X12-X14, X2.
sharp_digit:
    CMP X11, #2
    B.LO .Lsharp_nobase
    MOV X13, #0                     // remainder so far
    CBZ X10, .Lsharp_low            // high cell zero: one division
    UDIV X12, X10, X11              // 0:high / base
    MSUB X13, X12, X11, X10         // remainder < base
    MOV X10, X12                    // quotient high
    CBNZ X13, .Lsharp_long
.Lsharp_low:
    UDIV X12, X9, X11
    MSUB X13, X12, X11, X9
    MOV X9, X12
.Lsharp_store:
    CMP X13, #10
    B.LO 2f
    ADD X13, X13, #7                // 10 -> 'A'
2:  ADD X13, X13, #48
    STRB W13, [X1, #-1]
    SUB X1, X1, #1
    BR X15
.Lsharp_long:
    // X13:X9 / X11 with X13 < X11: no 128-by-64 divide on this machine, so
    // shift and subtract, one quotient bit a turn.
    MOV X14, #64
    MOV X12, #0
3:  LSR X2, X13, #63                // the bit shifted out of the remainder
    LSL X13, X13, #1
    ORR X13, X13, X9, LSR #63
    LSL X9, X9, #1
    LSL X12, X12, #1
    CBNZ X2, 4f                     // carried out: certainly >= base
    CMP X13, X11
    B.LO 5f
4:  SUB X13, X13, X11
    ORR X12, X12, #1
5:  SUBS X14, X14, #1
    B.NE 3b
    MOV X9, X12
    B .Lsharp_store
.Lsharp_nobase:
    MOV X10, #0
    MOV X9, #0
    MOV W13, #48
    STRB W13, [X1, #-1]
    SUB X1, X1, #1
    BR X15

// UNUSED ( -- u )  Return number of free bytes in the data region.
.global forth_unused
forth_unused:
    ADR X9, data_limit
    LDR X9, [X9]
    ADR X10, data_here
    LDR X10, [X10]
    SUB X9, X9, X10                // end - HERE
    PUSH X9
    RET

// ---------- System Words ----------

// >BODY ( xt -- a-addr )  Convert execution token to data field address.
// What a data word pushes, the first cell of its record: a created word's body,
// and also a value's contents and a constant's number. Any other word has no
// record, and gives eight bytes of its code.
.global forth_to_body
forth_to_body:
    NEED 1
    MOV X9, X20                    // xt
    STP X29, X30, [SP, #-16]!
    BL data_record
    LDP X29, X30, [SP], #16
    CBNZ X10, 1f
    ADD X10, X9, #8
1:  LDR X9, [X10]
    MOV X20, X9
    RET

// >IN ( -- a-addr )  Push address of >IN variable.
.global forth_to_in
forth_to_in:
    ADR X9, to_in
    PUSH X9
    RET

// SOURCE ( -- c-addr u )  Push current input source address and length.
.global forth_source
forth_source:
    ADR X9, source_addr
    LDR X9, [X9]
    PUSH X9
    ADR X9, source_len
    LDR X9, [X9]
    PUSH X9
    RET

// ---------- Exception wordset: CATCH / THROW / ABORT / QUIT ----------
// handler holds the return-stack address of the innermost live exception
// frame (0 = none). CATCH pushes the frame; besides the chain link and the
// data-stack pointer it snapshots the input-source specification (Forth 2012:
// THROW restores the input source in use at the corresponding CATCH) plus the
// file-error-reporting context — exactly the state EVALUATE and INCLUDED keep
// in globals and restore cooperatively on normal return, which a THROW
// unwinds past. Open files/mmaps of an unwound INCLUDED are not cleaned up.
//
// Frame layout (relative to handler; return stack grows down, STP pairs so
// SP stays 16-byte aligned):
//   [  0] previous handler (chain link)
//   [  8] cur_line_off   [ 16] term_reads     [ 24] name_end
//   [ 32] walk_base      [ 40] walk_size      [ 48] in_load
//   [ 56] walk_next      [ 64] cur_source_id  [ 72] file_line_num
//   [ 80] file_name_len  [ 88] file_name_addr [ 96] il_sp
//   [104] source_id      [112] to_in          [120] source_len
//   [128] source_addr    [136] saved DSP      [144] (padding)
//   [152] LATEST         [160] X27 and        [168] X28: the loop that was
//   [176] X29            [184] X30                       running

// The compile-time locals table's shape. LOCALS_MAX 16 comfortably exceeds the
// 8 that Forth 2012 requires a system to accept; LOCAL_NAME_MAX matches the
// dictionary's own F_LENMASK, so a name that fits a definition fits a local.
.equ LOCALS_MAX,      16
.equ LOCAL_NAME_MAX,  31
.equ LOCAL_ENTRY,     32            // 1 length byte + 31 name bytes

// ---------- frame build templates ----------
// Every piece is a template with a zero immediate. The imm12 is at bits 10-21 in ADD and SUB
// and in the unsigned-offset form of LDR and STR alike. In a load or a store of 64 bits it is
// scaled by 8, so there the field is the number of the cell, and in ADD and SUB it is a count
// of bytes.
lframe_sp_tmpl:
    SUB SP, SP, #0
    ADD SP, SP, #0

// One argument: read it from the data stack, write it to its place. The last one is
// the top of the stack, and in X20.
lframe_top_tmpl:
    STR X20, [SP, #0]
lframe_arg_tmpl:
    LDR X11, [X19, #0]
    STR X11, [SP, #0]

// One of those behind the |: zeroed rather than left dirty.
lframe_val_tmpl:
    STR XZR, [SP, #0]

// Drop the arguments: the new top is under the last of them.
lframe_dsp_tmpl:
    LDR X20, [X19, #0]
    ADD X19, X19, #0

// ---------- Locals: compile-time name list ----------
// Set by `{:` and read by the outer interpreter, which must resolve a local
// BEFORE consulting the dictionary. Per DEFINITION compile-time state, needing
// its own reset wherever a definition is abandoned -- miss that and the NEXT
// definition inherits stale names, which would compile, and be wrong.

// locals_lookup — is this name a local in scope?
// Input:  ( c-addr u ) on the data stack, NOT consumed.
// Output: X0 = index, or -1 if no match. Clobbers X9-X14.
locals_lookup:
    MOV X10, X20                    // u
    CMP X10, #LOCAL_NAME_MAX
    B.HI .Lll_miss                  // too long to be one of ours
    LDR X11, [X19]                  // c-addr
    ADR X12, locals_count
    LDR X12, [X12]
    MOV X13, XZR                    // index
.Lll_entry:
    CMP X13, X12
    B.HS .Lll_miss
    ADR X14, locals_names
    ADD X14, X14, X13, LSL #5       // + index * LOCAL_ENTRY
    LDRB W9, [X14]                  // stored length
    CMP X9, X10
    B.NE .Lll_next
    ADD X14, X14, #1                // name bytes
    MOV X0, XZR                     // char index
.Lll_char:
    CMP X0, X10
    B.HS .Lll_hit                   // every byte matched
    LDRB W1, [X11, X0]
    LDRB W2, [X14, X0]
    // Case-insensitive, like the dictionary: fold both to lower.
    SUB W3, W1, #'A'
    CMP W3, #25
    B.HI 1f
    ADD W1, W1, #32
1:  SUB W3, W2, #'A'
    CMP W3, #25
    B.HI 2f
    ADD W2, W2, #32
2:  CMP W1, W2
    B.NE .Lll_next
    ADD X0, X0, #1
    B .Lll_char
.Lll_next:
    ADD X13, X13, #1
    B .Lll_entry
.Lll_hit:
    MOV X0, X13
    RET
.Lll_miss:
    MOV X0, #-1
    RET

// compile_local_fetch — a reference to local X0. With optimizations on it is an item of the
// block (local_fetch). With them off it is a push and a load: no call, no dispatch. This is the
// decision the whole feature rests on (docs/Locals.md): a reference that cost a
// create/does>-class call would make locals SLOWER than the stack juggling they replace, and no
// correctness test would ever notice.
//   STR X20, [X19, #-8]! ; LDR X20, [SP, #n]                      2 instructions, or 3
compile_local_fetch:
    ADR X9, optimize
    LDR X9, [X9]
    CBNZ X9, local_fetch
    CHECK_CODE 12
    DEPTH 0, 1
    STP X29, X30, [SP, #-16]!
    LAY kt_save
    MOV X2, #20
    LDR W1, local_get_tmpl
    BL lay_local
    DEPTH_MARK
    LDP X29, X30, [SP], #16
    RET

// compile_local_store — `to` local X0: local_store, or with optimizations off a store and a drop.
//   STR X20, [SP, #n] ; LDR X20, [X19], #8                        2 instructions, or 3
compile_local_store:
    ADR X9, optimize
    LDR X9, [X9]
    CBNZ X9, local_store
    CHECK_CODE 12
    DEPTH 1, -1
    STP X29, X30, [SP, #-16]!
    MOV X2, #20
    LDR W1, local_put_tmpl
    BL lay_local
    LAY kt_drop
    DEPTH_MARK
    LDP X29, X30, [SP], #16
    RET
kt_drop:
    LDR X20, [X19], #CELL

// local_cell — X9 = how many cells above SP local X0 is: two for each slot that the definition
// has pushed on top of the locals.
local_cell:
    ADR X9, rs_slots
    LDRSH X9, [X9]
    BIC X9, X9, X9, ASR #63         // less than none is only where no way leads
    ADD X9, X0, X9, LSL #1
    RET

// lay_local — the load or the store W1 of register X2, with local X0 as its operand.
//   LDR X1, [SP, #n]        or if that is too far:  ADD X1, SP, #high ; LDR X1, [X1, #low]
// A store has the address in X10 then.  Clobbers X1, X9-X12.
.equ LOCAL_NEAR, 4000               // LDR has room for 4095 cells, and what is taken back
                                    //   may have to go further (wait_write)
lay_local:
    STP X29, X30, [SP, #-16]!
    BL local_cell
    ORR W1, W1, W2
    CMP X9, #LOCAL_NEAR
    B.HI 1f
    ORR W1, W1, W9, LSL #10
    STP X6, XZR, [SP, #-16]!
    MOV W6, W1
    BL local_not_r
    STR W6, [X21], #4
    LDP X6, XZR, [SP], #16
    LDP X29, X30, [SP], #16
    RET
1:  MOV X10, #10
    TST W1, #(1 << 22)              // a load?
    CSEL X10, X10, X2, EQ
    LDR W11, local_far_tmpl
    ORR W11, W11, W10
    LSR X12, X9, #9                 // in steps of 4096 bytes
    ORR W11, W11, W12, LSL #10
    AND X9, X9, #0x1FF
    BFI W1, W10, #5, #5
    ORR W1, W1, W9, LSL #10
    STP W11, W1, [X21], #8
    LDP X29, X30, [SP], #16
    RET
local_far_tmpl:
    ADD X0, SP, #0, LSL #12

// local_not_r — if the load W6 is LDR X20, [SP], have it the other way that can be written: a
// push of the top in front of it would make it the code of R@, and DIS would say so.
// Clobbers W9.
local_not_r:
    LDR W9, local_top_tmpl
    CMP W6, W9
    B.NE 1f
    LDR W6, local_top_tmpl + 4
1:  RET
local_top_tmpl:
    LDR X20, [SP]
    LDUR X20, [SP]

// (lframe,) ( nargs ntotal -- )  Lay down the frame of {: . The return stack has to be as it was
// at the start of the definition, so that all that is on it above the frame is known (rs_note).
// With optimizations on it is local_frame. With them off, for nargs arguments and ntotal-nargs
// others:
//
//   SUB SP, SP, #n                      n = ntotal cells, and one more if that is odd
//   LDR X11, [X19, #(nargs-2-j)*8]    ] per argument j but the last -- x1 is
//   STR X11, [SP, #j*8]               ] DEEPEST and must land in slot 0
//   STR X20, [SP, #(nargs-1)*8]         the last, which is the top item
//   STR XZR, [SP, #k*8]                 the others: zeroed, not left dirty
//   LDR X20, [X19, #(nargs-1)*8]        drop the arguments: a stack underflow
//   ADD X19, X19, #nargs*8              if there were not that many
//
// A zero-cell frame emits NOTHING.
//
//   X23 = ntotal, X24 = nargs, X25 = walking index.
.global forth_lframe_comma
forth_lframe_comma:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    POP X23                         // ntotal
    POP X24                         // nargs
    CBZ X23, .Llfc_done             // no locals: emit nothing at all
    ADR X9, rs_lost
    LDR X9, [X9]
    CBNZ X9, rs_start
    ADR X9, rs_note
    LDR W10, [X9]
    TBNZ W10, #RS_DEAD_BIT, 1f      // behind an EXIT
    LDRSH X10, [X9]                 // rs_slots
    ADR X9, wait_held
    LDR X9, [X9]
    ADDS X10, X10, X9
    B.NE rs_start
    CBZ X9, 1f                      // `r> >r`: what the first took is held
    BL wait_flush
1:  ADR X9, rs_locals
    MOV X10, #1
    STR X10, [X9]
    ADR X9, optimize
    LDR X9, [X9]
    CBNZ X9, local_frame
    CHECK_CODE (4 + LOCALS_MAX * 8 + 8)     // an argument is two instructions, another one
    MOV X0, X23
    LDR W1, lframe_sp_tmpl
    BL lay_frame_move
    MOV X25, XZR                    // j = 0
.Llfc_args:
    CMP X25, X24
    B.HS .Llfc_vals
    SUB X26, X24, X25
    SUBS X26, X26, #2               // nargs-2-j, a scaled index: [X19] is 1 deep
    B.LO .Llfc_top
    LDR W12, lframe_arg_tmpl
    ORR W12, W12, W26, LSL #10
    LDR W11, lframe_arg_tmpl + 4
    ORR W11, W11, W25, LSL #10
    STP W12, W11, [X21], #8
    ADD X25, X25, #1
    B .Llfc_args
.Llfc_top:                          // the last argument: X20
    LDR W12, lframe_top_tmpl
    ORR W12, W12, W25, LSL #10
    STR W12, [X21], #4
    ADD X25, X25, #1
.Llfc_vals:
    CMP X25, X23
    B.HS .Llfc_dsp
    LDR W12, lframe_val_tmpl
    ORR W12, W12, W25, LSL #10
    STR W12, [X21], #4
    ADD X25, X25, #1
    B .Llfc_vals
.Llfc_dsp:
    CBZ X24, .Llfc_done             // `{: | a b :}` consumes nothing
    SUB X26, X24, #1
    LDR W12, lframe_dsp_tmpl
    ORR W12, W12, W26, LSL #10
    LDR W11, lframe_dsp_tmpl + 4
    ORR W11, W11, W24, LSL #13      // in bytes
    STP W12, W11, [X21], #8
.Llfc_done:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// lay_frame_move — the instruction W1, one of lframe_sp_tmpl: the return stack goes down by X0
// locals, or up again. SP is always at a multiple of 16.  Clobbers X0, X1.
//   SUB SP, SP, #n       or  ADD SP, SP, #n
lay_frame_move:
    ADD X0, X0, #1
    LSR X0, X0, #1
    ORR W1, W1, W0, LSL #14         // 16 bytes for two of them
    STR W1, [X21], #4
    RET

// compile_local_release — the frame of the definition goes, at `;` and EXIT, if it has one. That
// is in front of the LDP that restores X30, which is under it.
// Clobbers X0, X9, X10.
compile_local_release:
    ADR X9, locals_count
    LDR X0, [X9]
    CBZ X0, 1f
    CHECK_CODE 4
    STP X1, X30, [SP, #-16]!
    LDR W1, lframe_sp_tmpl + 4
    BL lay_frame_move
    LDP X1, X30, [SP], #16
1:  RET

// ---------- Locals in the block model ----------
// With optimizations on a local is an item like any other. A reference is a load into a
// register for items, `to` stores the newest item from where it is, and {: stores its
// arguments from where they are. So the frame in memory is up to date behind each of them,
// and nothing about a local is pending at a call, a branch or a fault. A loop that has them in
// registers is an exception, and so is a definition that has no frame (both below).
//
// Local n is at 8*n in the frame, and how far that is from SP is counted where the instruction
// is laid down (local_cell). A load that is taken back, and laid down again behind the pushes of
// what >R took, is corrected for those (wait_write).
//
// A loop that is one block has its locals in registers all the way round (carry_loop). For
// that a reference and a `to` are noted, like all else that comes into the body. So they are
// from {: on, and a definition that is one block from there to its end has no frame (whole_end).
local_get_tmpl:
    LDR X0, [SP]
local_put_tmpl:
    STR X0, [SP]
local_puts_tmpl:
    STP X0, X0, [SP]

// local_begin — in front of what the three do: X0 is kept. X16 = how many items it needs,
// X17 = how many more it leaves. The probe is laid down if one is needed.
// Clobbers X1, X2, X9-X14, X16, X17.
local_begin:
    STP X29, X30, [SP, #-16]!
    STP X16, X17, [SP, #-16]!
    STP X0, X16, [SP, #-16]!
    BL wait_flag
    BL wait_room
    BL wait_ready
    LDP X16, X17, [SP, #16]
    BL depth_step
    B.HS 1f
    LDR X0, [SP, #8]
    BL lay_probe
1:  LDP X0, X16, [SP], #16
    ADD SP, SP, #16
    LDP X29, X30, [SP], #16
    RET

// local_put — register X2 to local X0. If the instruction in front of it stores the local beside
// that, the two become one. That one is of the same block, or lay_local_at would be 0
// (depth_step).
//   STR X2, [SP, #n]       or  STP X1, X2, [SP, #n]
// local_get — the same for a load of it, in front of a loop (carry_enter).
// Both clobber X1, X2, X9-X12.
local_get:
    LDR W1, local_get_tmpl
    B 4f
local_put:
    LDR W1, local_put_tmpl
4:  STP X29, X30, [SP, #-16]!
    BL local_cell
    CMP X9, #63                     // as far as STP reaches
    B.HI 3f
    ADR X10, lay_local_at
    LDR X10, [X10]
    ADD X10, X10, #4
    CMP X10, X21
    B.NE 3f
    LDUR W10, [X21, #-4]
    MOV W11, #0x03E0                // but for the offset and the register
    MOVK W11, #0xFFC0, LSL #16
    AND W11, W10, W11
    CMP W11, W1
    B.NE 3f
    UBFX W11, W10, #10, #12         // which cell that is
    SUB W12, W9, W11
    CMP W12, #1
    B.EQ 1f
    CMN W12, #1
    B.NE 3f
    MOV W11, W9                     // this one is the lower
    BFI W2, W10, #5, #5             // X2 = both, the upper in bits 5-9
    B 2f
1:  AND W10, W10, #31
    ORR W2, W10, W2, LSL #5
2:  AND W12, W1, #(1 << 22)         // STP, or with that bit LDP
    LDR W9, local_puts_tmpl
    ORR W9, W9, W12
    ORR W9, W9, W11, LSL #15
    AND W10, W2, #31
    ORR W9, W9, W10
    UBFX W10, W2, #5, #5
    ORR W9, W9, W10, LSL #10
    STUR W9, [X21, #-4]
    LDP X29, X30, [SP], #16
    RET
3:  BL lay_local
    SUB X9, X21, #4
    ADR X10, lay_local_at
    STR X9, [X10]
    LDP X29, X30, [SP], #16
    RET

// local_fetch — a reference to local X0.
//   LDR X20, [SP, #n]
// local_store — `to` local X0.
local_fetch:
    STP X29, X30, [SP, #-16]!
    MOV X1, #NOTE_FETCH
    BL carry_note                   // keeps X0
    BL lay_local_fetch
1:  ADR X9, carry_at
    STR X21, [X9]
    LDP X29, X30, [SP], #16
    RET
local_store:
    STP X29, X30, [SP, #-16]!
    MOV X1, #NOTE_STORE
    BL carry_note
    BL lay_local_store
    B 1b
lay_local_fetch:
    STP X29, X30, [SP, #-16]!
    MOV X16, #0
    MOV X17, #1
    BL local_begin
    BL reg_result
    LDR W1, local_get_tmpl
    BL lay_local
    BL lay_noted
    MOV X0, XZR
    MOV X1, #WAIT_REG
    ORR X1, X1, X2, LSL #WAIT_REG_AT
    BL wait_append
    DEPTH_MARK
    LDP X29, X30, [SP], #16
    RET

lay_local_store:
    STP X29, X30, [SP, #-16]!
    STP X23, X0, [SP, #-16]!
    MOV X16, #1
    MOV X17, #-1
    BL local_begin
    MOV X2, #1
    BL operands
    MOV X3, X23
    MOV X4, #9
    BL item_rm
    LDR X0, [SP, #8]
    BL local_put
    MOV X2, #1
    BL wait_less
    DEPTH_MARK
    LDP X23, X0, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// local_frame — the rest of (lframe,): X24 arguments and X23 locals in all. The arguments are
// the newest items, and the other locals start at 0.
// If there is nothing but this block up to `;` it is taken back (whole_end).
local_frame:
    BL whole_keep
    BL lay_local_frame
    BL whole_begin
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B wait_settle
// The highest is stored first, two at a time, but the last argument by itself if their number is
// odd: it is mostly in X20, and the two under it are one LDP.
//   SUB SP, SP, #32 ; STR X20, [SP, #16] ; LDP X12, X9, [X19] ; STP X9, X12, [SP]
// Clobbers X0-X14, X16, X17, X23, X24.
lay_local_frame:
    STP X29, X30, [SP, #-16]!
    MOV X16, X24
    NEG X17, X24
    BL local_begin
    MOV X0, X23
    LDR W1, lframe_sp_tmpl
    BL lay_frame_move
1:  CMP X23, X24
    B.EQ 2f
    SUB X23, X23, #1
    MOV X0, X23
    MOV X2, #31
    BL local_put
    B 1b
2:  TBZ X24, #0, 3f
    SUB X24, X24, #1
    MOV X2, #1
    BL operands
    MOV X3, X23
    BL item_source
    MOV X0, X24
    BL local_put
    MOV X2, #1
    BL wait_less
3:  CBZ X24, 4f
    SUB X24, X24, #2
    MOV X2, #2
    BL operands
    MOV X3, X23
    BL item_source                  // in X9, if it is in no register,
    MOV X6, X2
    ADD X3, X23, #16
    MOV X14, #12                    //   and this in X12
    BL item_source_in
    MOV X7, X2
    MOV X0, X24
    MOV X2, X6
    BL local_put
    ADD X0, X24, #1
    MOV X2, X7
    BL local_put
    MOV X2, #2
    BL wait_less
    B 3b
4:  DEPTH_MARK
    LDP X29, X30, [SP], #16
    RET

// (cf-open?) ( -- flag )  Is anything on the compile-time stack?
// `{:` uses this: the frame is built where {: appears but released once at `;`,
// so a {: reached conditionally unbalances the pair, and the return address would
// not be where the LDP looks.
.global forth_cf_open
forth_cf_open:
    MOV X10, XZR                    // assume nothing open
    ADR X9, colon_dsp
    LDR X9, [X9]
    CMP X19, X9  // compare BEFORE pushing
    B.HS .Lcfo_done
    MOV X10, #-1
.Lcfo_done:
    PUSH X10
    RET

// (loc-add) ( c-addr u -- flag )  Record a local name. False if the table is
// full or the name too long; `{:` reports, so no message here.
.global forth_loc_add
forth_loc_add:
    POP X10                         // u
    POP X11                         // c-addr
    CBZ X10, .Lla_no
    CMP X10, #LOCAL_NAME_MAX
    B.HI .Lla_no
    ADR X12, locals_count
    LDR X13, [X12]
    CMP X13, #LOCALS_MAX
    B.HS .Lla_no
    ADR X14, locals_names
    ADD X14, X14, X13, LSL #5
    STRB W10, [X14]                 // length byte
    ADD X14, X14, #1
    MOV X0, XZR
.Lla_copy:
    CMP X0, X10
    B.HS .Lla_done
    LDRB W9, [X11, X0]
    STRB W9, [X14, X0]
    ADD X0, X0, #1
    B .Lla_copy
.Lla_done:
    ADD X13, X13, #1
    STR X13, [X12]
    MOV X9, #-1
    PUSH X9
    RET
.Lla_no:
    PUSH XZR
    RET

// (loading?) ( -- flag )  Is a file being loaded right now?
//
// in_load, a flag the loader sets. Three plausible alternatives are all wrong:
// source-id is -1 for a string a file EVALUATEs, though a file is loading
// (and answered 0 inside a file until it was fixed, so it has been wrong both
// ways); (ldg-n) is pushed by the FORTH `included` wrapper only, so a
// script named on the command line bypasses it; and cur_source_id is SEE
// metadata from a 64-entry table, so src_register answers 0 once it is full
// and the 65th file loads with the flag clear.
.global forth_loading
forth_loading:
    ADR X9, in_load
    LDR X9, [X9]
    CMP X9, XZR
    CSETM X9, NE                    // -1 when loading, 0 otherwise
    PUSH X9
    RET

// (loc-count) ( -- n )  How many locals the current definition declared.
.global forth_loc_count
forth_loc_count:
    ADR X9, locals_count
    LDR X9, [X9]
    PUSH X9
    RET

// (loc-clear) ( -- )  Forget them.
.global forth_loc_clear
forth_loc_clear:
    ADR X9, locals_count
    STR XZR, [X9]
    RET

// (loc-max) ( -- n )  The table's capacity, so `{:` can report a real limit.
.global forth_loc_max
forth_loc_max:
    MOV X9, #LOCALS_MAX
    PUSH X9
    RET

// (dstack-size) ( -- n )  Bytes of data stack, per thread. threads.fs sizes a
// worker's from this same constant the REPL's .bss stack uses.
.global forth_dstack_size
forth_dstack_size:
    MOV X9, #DATA_STACK_SIZE
    PUSH X9
    RET

// (thread-rsize) ( -- n )  Bytes of return stack per worker. Both exist so
// that threads.fs states no size of its own -- every tunable is in
// src/config.inc.
.global forth_thread_rsize
forth_thread_rsize:
    MOVZ X9, #(THREAD_RSTACK_SIZE & 0xFFFF)
    MOVK X9, #(THREAD_RSTACK_SIZE >> 16), LSL #16
    PUSH X9
    RET

// (guard-size) ( -- n )  Bytes of the guard at each end of a stack, for threads.fs.
.global forth_guard_size
forth_guard_size:
    MOV X9, #GUARD_SIZE
    PUSH X9
    RET

// ---------- Thread trampoline ----------
// pthread_create starts a thread as a C function on a C stack, with none of the
// Forth machine state: no DSP, no data stack, no return-stack convention. Hand
// it a Forth xt directly and it does not crash -- it runs with whatever DSP
// glibc's thread startup left behind and silently scribbles Forth cells onto
// random writable memory (measured: depth reported -17590946912746). This
// trampoline is the fix, and it is the whole reason threads need asm at all.
//
// Context block, allocated by `thread` in threads.fs and freed by `join`. It
// sits ABOVE both stacks, which grow down away from it, so a worker that
// overflows cannot rewrite the fields join depends on:
//   [ 0] xt          [ 8] data-stack top   [16] return-stack top
//   [24] ior         [32] tid              [40] state (1=running 2=finished)
//   [48] registry link
//
// void *forth_thread_tramp(void *ctx)   -- the pthread start routine, X0 = ctx.
//
// This is a C function as far as glibc's start_thread is concerned, so it owes
// AAPCS64 every callee-saved register: X19-X28 plus X29/X30. It clobbers X19
// (DSP), X21 (the code pointer) and X22 (LATEST) itself, and the Forth word it runs is free
// to use the rest. glibc's thread teardown runs after we return and expects
// them intact. (Unlike x86-64, where the return address is already on the C
// stack, X30 is live here and the BL below would destroy it.)
.global forth_thread_tramp
forth_thread_tramp:
    STP X29, X30, [SP, #-16]!
    STP X27, X28, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X21, X22, [SP, #-16]!
    STP X19, X20, [SP, #-16]!
    TLS_ADDR X9, thread_ctx
    STR X0, [X9]                    // survives the Forth call; no scratch
    TLS_ADDR X9, thread_csp         //   register does, and the engine
    MOV X10, SP                     //   registers are all spoken for
    STR X10, [X9]                   // our way back, out of the worker's reach

    // The fault handler's stack: the part of the C stack below here, which
    // nothing uses while the worker is on its own stacks. The gap keeps the way
    // out, which runs just below thread_csp, off it. X23 is saved above.
    MOV X23, X0
    SUB X0, X10, #512
    SUB X0, X0, #ALT_STACK_SIZE
    BL platform_sigstack            // refused: a fault ends the process
    MOV X0, X23

    // Seed this worker's RNG, BEFORE the stacks are switched below -- this is
    // the last point at which SP is still the C stack glibc gave us, and so
    // the last point where its 16-byte alignment is guaranteed. Seeding after
    // the switch would run platform_random (which does SUB SP, SP, #16) on the
    // worker's RETURN stack, whose alignment comes from ctx.rtop: an
    // allocation-derived address this code does not control, and AArch64
    // FAULTS on a misaligned SP access rather than tolerating it.
    //
    // It must happen somewhere, rather than in the .tdata image, because that
    // image is a constant: every worker would otherwise start from the same
    // number and replay the same sequence -- independent streams that are
    // identical, which is harder to notice than the shared cell it replaces.
    // One getrandom next to an mmap, a pthread_create and three mprotects.
    //
    // ctx rides in X23 across the call: it is callee-saved, this function
    // already spilled it above, and platform_random touches only X0-X2/X8.
    // No scratch register would survive, and X19/X21/X22 are engine registers.
    MOV X23, X0
    BL platform_random              // X0 = value, X1 = ior (0 = ok)
    CBZ X1, 1f
    // No kernel entropy (early boot, or no getrandom). Fall back to something
    // PER-THREAD -- a constant here would rebuild the bug this code exists to
    // fix. The context block is a separate allocation per worker, so its
    // address differs; scramble it so nearby blocks don't give nearby seeds.
    MOVZ X3, #0x7C15
    MOVK X3, #0x7F4A, LSL #16
    MOVK X3, #0x79B9, LSL #32
    MOVK X3, #0x9E37, LSL #48
    EOR X0, X23, X3
1:  TLS_ADDR X9, seed               // any value will do: splitmix64 has no bad
    STR X0, [X9]                    //   state, 0 included
    MOV X0, X23                     // ctx back where the rest of this expects it

    LDR X19, [X0, #8]              //  DSP = this thread's own data stack
    MOV X20, XZR                    //   and it is empty
    TLS_ADDR X9, sp0
    STR X19, [X9]                  //   so depth/.s measure against OUR stack
    LDR X10, [X0, #16]
    MOV SP, X10                     // return stack = this thread's own

    // Run the xt through CATCH, not by calling it: an uncaught THROW in a
    // worker would otherwise reset to the REPL, which is meaningless off the
    // REPL thread. Wrapped, a worker that blows up ends only itself and its
    // code comes back as join's ior.
    LDR X9, [X0]                    // xt
    PUSH X9                         // push it for CATCH
    BL forth_catch                  // ( xt -- 0 | n )
    POP X9                          // the ior

    TLS_ADDR X10, thread_csp
    LDR X11, [X10]
    MOV SP, X11                     // back onto the C stack glibc gave us
    TLS_ADDR X10, thread_ctx
    LDR X10, [X10]
// A fault comes here from sigsegv_handler, with SP, X10 and X9 set as above.
.global forth_thread_done
forth_thread_done:
    STR X9, [X10, #24]              // ctx.ior, collected by join
    // ctx.state = finished, published AFTER the result. Unlike x86-64's TSO,
    // ARM64 may reorder plain stores, so this is a store-RELEASE: it orders
    // the ior store before it, and a reader that sees 'finished' cannot see a
    // stale result. (join itself is safe either way -- pthread_join is a full
    // synchronization point -- but `threads` reads these fields live.)
    MOV X11, #2
    ADD X12, X10, #40
    STLR X11, [X12]
    MOV X0, #0
    BL platform_sigstack            // the C stack is glibc's again, all of it
    LDP X19, X20, [SP], #16
    LDP X21, X22, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X25, X26, [SP], #16
    LDP X27, X28, [SP], #16
    LDP X29, X30, [SP], #16
    MOV X0, #0                      // return NULL
    RET

// (acq@) ( a-addr -- x )  Fetch with ACQUIRE ordering: loads issued after this
// one cannot be reordered before it. Pairs with the STLR the trampoline uses to
// publish ctx.state, so a reader that sees `finished` is guaranteed to see the
// result stored before it. With a plain LDR on both sides ARM64 is free to
// hoist the following load and report a stale value.
.global forth_acq_fetch
forth_acq_fetch:
    NEED 1
    LDAR X20, [X20]
    RET

// (prot-none) ( addr u -- ior )  Fence off a page-aligned range: any access
// faults. 0 on success, a positive errno on failure.
.global forth_prot_none
forth_prot_none:
    NEED 2
    STP X29, X30, [SP, #-16]!
    MOV X1, X20                     // u
    LDR X0, [X19]                   // addr
    DROPN 1
    BL platform_prot_none
    NEG X0, X0                      // -errno -> positive ior; 0 stays 0
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// (thread-tramp) ( -- addr )  Address of the trampoline, for pthread_create.
.global forth_thread_tramp_addr
forth_thread_tramp_addr:
    ADRP X9, forth_thread_tramp
    ADD X9, X9, :lo12:forth_thread_tramp
    PUSH X9
    RET

// The interpreter's part of the frame: the pairs between the chain link's and
// source_addr's. A worker reserves them without writing them.
.equ CATCH_SOURCE, 7*16

// CATCH ( xt -- 0 | n )  Run xt; 0 on normal completion, n if it THROWs.
.global forth_catch
forth_catch:
    POP X9                          // pop xt (saved DSP excludes it)
    // The top item was the second until now, so it is in the cell under DSP as
    // well, and there THROW finds it by the saved DSP.
    STP X29, X30, [SP, #-16]!       // save frame pointer + return address
    STP X27, X28, [SP, #-16]!       // frame: the loop that is running (DO).
                                    //   THROW may leave loops that would put
                                    //   these back
    // Frame: LATEST, so that a Ctrl-C can tell a definition opened since from
    // one that was already open. A whole pair, since SP must stay 16-byte
    // aligned. The two THROW paths (worker and REPL) converge on it at
    // .Lthrow_frame.
    STP XZR, X22, [SP, #-16]!
    // The snapshot below is the interpreter's input source and error context --
    // process-wide globals. A worker never interprets (it runs compiled words
    // only), so it has nothing to save, and restoring its snapshot on THROW
    // would scribble over the line the REPL is parsing. Workers reserve the
    // same cells without touching shared state; THROW discards them. The frame
    // shape is identical either way -- note the saved DSP shares an STP with
    // source_addr, so that pair is still written on both paths.
    TLS_ADDR X14, is_repl
    LDR X14, [X14]
    CBZ X14, .Lcatch_no_source
    ADR X10, source_addr
    LDR X10, [X10]
    STP X10, X19, [SP, #-16]!  // frame: source_addr, data-stack pointer
    ADR X10, to_in
    LDR X10, [X10]
    ADR X11, source_len
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: to_in, source_len
    ADR X10, il_sp
    LDR X10, [X10]
    ADR X11, source_id
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: il_sp, source_id
    ADR X10, file_name_len
    LDR X10, [X10]
    ADR X11, file_name_addr
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: file_name_len, file_name_addr
    ADR X10, cur_source_id
    LDR X10, [X10]
    ADR X11, file_line_num
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: cur_source_id, file_line_num
    ADR X10, in_load
    LDR X10, [X10]
    ADR X11, walk_next
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: in_load, walk_next (how far the
                                    //   file has been read: REFILL may move it
                                    //   before the THROW)
    ADR X10, walk_base
    LDR X10, [X10]
    ADR X11, walk_size
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: walk_base, walk_size
    ADR X10, term_reads             // is the typed line still in its buffer?
    LDR X10, [X10]
    ADR X11, name_end
    LDR X11, [X11]
    STP X10, X11, [SP, #-16]!       // frame: term_reads, name_end
    ADR X11, cur_line_off
    LDR X11, [X11]
    B .Lcatch_link
.Lcatch_no_source:
    STP XZR, X19, [SP, #-16]!  // no source to save, but DSP still must be
    SUB SP, SP, #CATCH_SOURCE       //   reserved, never read (THROW discards)
    MOV X11, XZR
.Lcatch_link:
    TLS_ADDR X12, handler
    LDR X10, [X12]
    STP X10, X11, [SP, #-16]!       // frame: chain link, cur_line_off
    MOV X10, SP
    STR X10, [X12]                  // handler = this frame
    BLR X9                          // run the xt
    LDR X10, [SP]                   // normal return: unlink the frame,
    TLS_ADDR X11, handler
    STR X10, [X11]
    ADD SP, SP, #CATCH_SOURCE+64    //   discard the snapshot (globals are live)
                                    //   with LATEST's pair and the loop's
                                    //   above it
    LDP X29, X30, [SP], #16
    PUSH XZR                        // report success
    RET

// print_line_error ( -- )  Print a pending line error: the wording chosen by the
// site that raised it, then the offending token, then a newline. repl_error has
// printed this shape since the beginning and EVALUATE now needs an identical
// one, so it lives here rather than being written twice -- two copies that must
// agree on an output format is exactly how one of them goes stale.
// Uses platform_write, which pays any owed newline; a raw syscall would not.
.global print_line_error
print_line_error:
    STP X29, X30, [SP, #-16]!
    ADR X9, err_pfx_addr
    LDR X0, [X9]
    ADR X9, err_pfx_len
    LDR X1, [X9]
    BL platform_write
    ADR X9, err_token_len
    LDR X1, [X9]
    ADR X9, err_token_addr
    LDR X0, [X9]
    BL platform_write
    MOV X0, #'\n'
    BL platform_emit
    LDP X29, X30, [SP], #16
    RET

// THROW ( n -- | never returns locally )  0 throw is a no-op. Otherwise
// unwind to the innermost CATCH frame; with no handler, do what ABORT always
// did (clear both stacks, reset to the REPL), reporting n first unless it is
// -1 (ABORT: silent), -2 (ABORT": the thrower already printed its message) or
// THROW_INTERP (an interpreter error, likewise already printed).
.global forth_throw
forth_throw:
    POP X9                          // n
    CBZ X9, .Lthrow_noop
throw_x9:                           // break_entry joins here, with n in X9
    TLS_ADDR X10, handler
    LDR X11, [X10]
    CBZ X11, .Lthrow_uncaught
    MOV SP, X11                     // unwind the return stack to the frame
    LDP X12, X13, [SP], #16
    STR X12, [X10]                  // relink the previous handler
    TLS_ADDR X14, is_repl           // a worker's snapshot is reserved, not real
    LDR X14, [X14]                  //   -- discard it rather than write it back
    CBZ X14, .Lthrow_no_source
    // `to` can throw with items waiting, inside a definition that this CATCH
    // leaves open: it has them compiled, as it would with nothing waiting. A
    // Ctrl-C can come at any point, and then they are forgotten.
    ADR X10, wait_direct
    STR XZR, [X10]
    CMN X9, #-THROW_BREAK
    B.NE 1f
    BL wait_forget
1:  STP X9, X13, [SP, #-16]!
    BL wait_flush
    LDP X9, X13, [SP], #16
    ADR X10, cur_line_off
    STR X13, [X10]                  // restore input source + error context
    LDP X15, X13, [SP], #16         // X15 = term_reads as it was at CATCH
    ADR X10, name_end
    STR X13, [X10]
    LDP X12, X13, [SP], #16         // loading resumes after the line CATCH
    ADR X10, walk_base              //   was on
    STR X12, [X10]
    ADR X10, walk_size
    STR X13, [X10]
    LDP X12, X13, [SP], #16
    ADR X10, in_load                // is a file loading? As it was at CATCH
    STR X12, [X10]
    ADR X10, walk_next
    STR X13, [X10]
    LDP X12, X13, [SP], #16
    ADR X10, cur_source_id
    STR X12, [X10]
    ADR X10, file_line_num
    STR X13, [X10]
    LDP X12, X13, [SP], #16
    ADR X10, file_name_len
    STR X12, [X10]
    ADR X10, file_name_addr
    STR X13, [X10]
    LDP X12, X13, [SP], #16
    ADR X10, il_sp
    STR X12, [X10]
    ADR X10, source_id
    STR X13, [X10]
    LDP X12, X13, [SP], #16
    ADR X10, to_in
    STR X12, [X10]
    ADR X10, source_len
    STR X13, [X10]
    LDP X12, X19, [SP], #16         // source_addr + DSP saved by CATCH
    ADR X10, source_addr
    STR X12, [X10]
    // A line REFILL read from the terminal cannot be handed out again, but the
    // line CATCH was on usually still can: REFILL reads into two buffers in
    // turn, and not into the one the typed line is in. Only when CATCH was on a
    // refilled line and REFILL has read twice since has that line been written
    // over. Then the rest of it is gone, so skip it.
    ADR X10, term_reads
    LDR X13, [X10]
    SUB X13, X13, X15
    CMP X13, #2
    B.LO .Lthrow_frame
    ADR X10, refill_bufs
    CMP X12, X10
    B.LO .Lthrow_frame
    ADR X10, refill_bufs_end
    CMP X12, X10
    B.HS .Lthrow_frame
    ADR X10, source_len
    LDR X13, [X10]
    ADR X10, to_in
    STR X13, [X10]
    B .Lthrow_frame
.Lthrow_no_source:
    ADD SP, SP, #CATCH_SOURCE       // the reserved pairs, never written
    LDP X12, X19, [SP], #16         // the DSP still comes back
.Lthrow_frame:
    LDP X12, X13, [SP], #16         // X13 = LATEST when CATCH ran
    CMN X9, #-THROW_BREAK
    B.NE .Lthrow_pushn
    // A Ctrl-C can land half way through a definition the caught word was
    // loading or evaluating. Nothing will finish it, so drop it. One that was
    // already open when CATCH ran belongs to whoever opened it.
    CMP X22, X13
    B.EQ .Lthrow_pushn
    LDRB W10, [X22, #8]
    TST W10, #F_HIDDEN
    B.EQ .Lthrow_pushn
    BL drop_partial_header          // keeps X9; X30 comes back below
    ADR X10, state
    STR XZR, [X10]
    ADR X10, locals_count
    STR XZR, [X10]
.Lthrow_pushn:
    LDP X27, X28, [SP], #16         // the loop CATCH was in
    LDP X29, X30, [SP], #16         // CATCH's frame record
    LDUR X20, [X19, #-CELL]         // the top item, where CATCH left it
    PUSH X9                         // push n
.Lthrow_noop:
    RET                             // returns from CATCH to its caller
.Lthrow_uncaught:
    CMN X9, #1                      // n = -1 (ABORT)?
    B.EQ .Lthrow_reset
    CMN X9, #2                      // n = -2 (ABORT")?
    B.EQ .Lthrow_reset
    CMN X9, #-THROW_INTERP          // EVALUATE/INCLUDED already reported it
    B.EQ .Lthrow_reset
    CMN X9, #-THROW_BREAK           // Ctrl-C that nothing caught
    B.NE .Lthrow_report
    BL platform_break_report        // says so; a running script ends here
    B .Lthrow_reset
.Lthrow_report:
    MOV X23, X9                     // n survives platform_write in X23
    ADR X0, msg_uncaught
    MOV X1, #msg_uncaught_len
    BL platform_write
    MOV X0, X23
    BL .Lprint_signed               // decimal, like error line numbers
    ADR X0, msg_uncaught_nl
    MOV X1, #1
    BL platform_write
.Lthrow_reset:
    TLS_ADDR X9, sp0
    LDR X19, [X9]  // reset data stack
    ADR X9, rp0
    LDR X9, [X9]
    MOV SP, X9                      // reset return stack
    BL drop_partial_header          // uncaught throw abandons any open def
    ADR X9, state
    STR XZR, [X9]
    ADR X9, locals_count
    STR XZR, [X9]                   // ...and the names it declared
    ADR X9, in_load
    STR XZR, [X9]                   // ...and any abandoned loader frame
    ADR X9, source_id
    STR XZR, [X9]                   // ...and its SOURCE-ID, or EVALUATE's
    TLS_ADDR X9, handler
    STR XZR, [X9]                   // no live frames on a reset stack
    B repl_loop

// ---------- break_entry ----------
// Where a Ctrl-C re-enters Forth: the signal handler points the interrupted
// program here, or break_check jumps here on the way back from C. From then on
// it is an ordinary THROW, so CATCH sees THROW_BREAK and can clean up.
// Any register but X21/X22 (the code pointer/LATEST) may hold anything; THROW takes the
// stacks from the CATCH frame, or resets them.
.global break_entry
break_entry:
    ADR X9, break_pending
    STR XZR, [X9]
    ADR X9, break_warned
    STR XZR, [X9]
    ADR X9, break_force             // pressed twice quickly: go to the prompt
    LDR X10, [X9]                   //   whatever the program catches
    CBZ X10, 1f
    STR XZR, [X9]
    TLS_ADDR X9, handler
    STR XZR, [X9]
1:  // `;` clears HIDDEN and then STATE. Between the two the word is finished
    // but the compiler still looks busy: complete the second half.
    LDRB W9, [X22, #8]
    TST W9, #F_HIDDEN
    B.NE 2f
    ADR X9, state
    STR XZR, [X9]
    ADR X9, locals_count
    STR XZR, [X9]
2:  MOV X9, #THROW_BREAK
    B throw_x9

// (interrupted) ( -- )  Say that Ctrl-C stopped something, as THROW does when
// nothing catches it, for a caller that did catch it and carries on.
.global forth_interrupted
forth_interrupted:
    B platform_break_report

// ABORT ( i*x -- ) ( R: j*x -- )  Forth 2012 exception ext: ABORT is -1
// THROW, so a CATCH intercepts it; uncaught it resets to the REPL as before.
.global forth_abort
forth_abort:
    MOV X9, #-1
    PUSH X9
    B forth_throw

// ---------- drop_partial_header ----------
// After an abort, LATEST can be a HALF-BUILT definition: `:` built the header
// on an earlier input line, so the per-line recovery snapshot points AT it
// rather than before it. Nothing can ever complete it and FIND can never see
// it (F_HIDDEN is set), but leaving it as LATEST makes every "is a definition
// open?" test answer yes forever — the REPL's ok suppression and the Ctrl-D
// guard both read that bit. Unlink it and give the space back.
// Safe because only `:`/`:noname` set F_HIDDEN and only `;` clears it, so
// hidden => incomplete. Call this ONLY on abort paths: during a live `[ ... ]`
// inside a definition, STATE is 0 and the header is legitimately still hidden.
// Those paths reset SP or take X30 back from a frame, so it is free to use.
// Clobbers X10, X16, X17.
.global drop_partial_header
drop_partial_header:
    TAIL_RESET
    LDRB W16, [X22, #8]             // LATEST flags
    TST W16, #F_HIDDEN
    B.EQ .Ldph_done
    ADR X16, dict_open              // to where build_header found things
    B dict_restore
.Ldph_done:
    RET

// QUIT ( -- ) ( R: i*x -- )  Reset return stack, enter interpreter loop.
.global forth_quit
forth_quit:
    ADR X9, rp0
    LDR X9, [X9]
    MOV SP, X9                     // reset return stack
    BL drop_partial_header          // ABORT/THROW abandons any open definition
    ADR X9, state
    STR XZR, [X9]                  // reset compile state
    ADR X9, locals_count
    STR XZR, [X9]                  // ...and the names it declared
    ADR X9, in_load
    STR XZR, [X9]                  // ...and any abandoned loader frame
    ADR X9, source_id
    STR XZR, [X9]                  // ...and its SOURCE-ID, or EVALUATE's
    TLS_ADDR X9, handler
    STR XZR, [X9]                  // frames died with the return stack
    B repl_loop

// ---------- Compiler Words ----------

// STATE ( -- a-addr )  Push address of STATE variable.
.global forth_state
forth_state:
    ADR X9, state
    PUSH X9
    RET

// (redef-quiet) ( -- a-addr )
// Address of the one-shot redefinition-warning skip flag. Internal: :e
// stores 1 here before opening its definition; build_header consumes it.
.global forth_redef_quiet
forth_redef_quiet:
    ADR X9, redef_quiet
    PUSH X9
    RET

// (optimize) ( -- a-addr )
// Address of the flag compile_word reads: true lets a word compile the way its
// type allows, false makes every reference a plain call.
.global forth_optimize
forth_optimize:
    ADR X9, optimize
    PUSH X9
    RET

// ---------- compiler_state_save / compiler_state_restore (internal) ----------
// Copy the compiler-state block (see "Compiler state" below) to or from the
// COMPILER_STATE_SIZE bytes at X0. The registers and the data stack are the
// caller's to keep; the comment at the block lists them.
// Clobbers X0, X9, X10, X11.
.global compiler_state_save
compiler_state_save:
    ADR X9, compiler_state          // X9 = from, X0 = to
    B 1f
.global compiler_state_restore
compiler_state_restore:
    MOV X9, X0
    ADR X0, compiler_state
1:  MOV X10, #(COMPILER_STATE_SIZE / 8)
2:  LDR X11, [X9], #8
    STR X11, [X0], #8
    SUBS X10, X10, #1
    B.NE 2b
    RET

// [ ( -- )  Switch to interpret mode.  IMMEDIATE.
.global forth_left_bracket
forth_left_bracket:
    ADR X9, state
    STR XZR, [X9]
    RET

// ] ( -- )  Switch to compile mode -- inside a definition, where `[` left it.
// With no definition open there is nothing to compile INTO: what followed
// used to be compiled into dictionary space no word would ever reach, and the
// only symptom was the `...` prompt. Refused instead, as an interpret-mode
// error: the dictionary and the data stack are left exactly as they were.
// "A definition is open" is LATEST's F_HIDDEN, not STATE -- STATE is 0 here
// by construction, since `[` is how one gets to type `]`.
.global forth_right_bracket
forth_right_bracket:
    LDRB W9, [X22, #8]
    TST W9, #F_HIDDEN
    B.EQ .Lrb_no_def
    ADR X9, state
    MOV X10, #-1
    STR X10, [X9]
    RET
.Lrb_no_def:
    ADR X9, msg_no_def              // "no definition is open: ]"
    ADR X10, err_pfx_addr
    STR X9, [X10]
    MOV X9, #msg_no_def_len
    ADR X10, err_pfx_len
    STR X9, [X10]
    B .Lcf_longjmp

// LITERAL ( x -- )  Compile a literal at compile time.  IMMEDIATE+COMPILE_ONLY.
.global forth_literal
forth_literal:
    STP X29, X30, [SP, #-16]!
    POP X0                         // pop value
    BL compile_number
    LDP X29, X30, [SP], #16
    B wait_settle

// ['] ( "<spaces>name" -- )  Compile xt as literal.  IMMEDIATE+COMPILE_ONLY.
.global forth_bracket_tick
forth_bracket_tick:
    STP X29, X30, [SP, #-16]!
    BL forth_parse_word             // ( -- c-addr u )
    BL forth_find                   // ( c-addr u -- xt flag | c-addr u 0 )
    MOV X9, X20                     // flag
    CBZ X9, .Lbt_not_found
    DROPN 1                         // drop flag
    POP X0                         // pop xt
    BL compile_literal
    LDP X29, X30, [SP], #16
    RET
.Lbt_not_found:
    DROPN 3                         // drop flag, u, c-addr
    PUSH XZR                       // push 0 (invalid xt)
    LDP X29, X30, [SP], #16
    RET

// [CHAR] ( "<spaces>name" -- )  Compile char value as literal.  IMMEDIATE+COMPILE_ONLY.
.global forth_bracket_char
forth_bracket_char:
    STP X29, X30, [SP, #-16]!
    BL forth_parse_word             // ( -- c-addr u )
    MOV X10, X20                    // u (top)
    LDR X9, [X19]                  // c-addr (second item)
    DROPN 2                         // drop c-addr and u
    MOV W0, #0                      // default char = 0 (no word)
    CBZ X10, .Lbc_compile           // u == 0 → compile 0, do NOT deref c-addr
    LDRB W0, [X9]                   // first character
.Lbc_compile:
    BL compile_number
    LDP X29, X30, [SP], #16
    B wait_settle

// EXIT ( -- )  Compile a return instruction.  IMMEDIATE+COMPILE_ONLY.
.global forth_exit
forth_exit:
    // Every open loop has to have been unlooped by now, or the return takes a
    // loop's index for its address.
    ADR X9, do_depth
    LDR X9, [X9]
    ADR X10, tail_unloops
    LDR X10, [X10]
    CMP X9, X10
    B.EQ 1f
    ADR X9, tail_unclean
    MOV X10, #1
    STR X10, [X9]
1:  MOV X1, #0
    B compile_return                // an early exit leaves through the same door
                                    //   as `;` -- but the names stay in scope,
                                    //   since the definition is still open

// COMPILE, ( xt -- )  Compile a call to xt into the current definition.
.global forth_compile_comma
forth_compile_comma:
    STP X29, X30, [SP, #-16]!
    POP X0                         // pop xt
    MOV X1, #0                     // an xt alone: no header, so a plain call
    BL compile_word
    LDP X29, X30, [SP], #16
    RET

// (compile-name) ( nt -- )  Compile a reference to the word with this header.
// What POSTPONE of a non-immediate word leaves to be run.
.global forth_compile_name
forth_compile_name:
    STP X29, X30, [SP, #-16]!
    POP X1                         // pop the header
    MOV X10, X1
    BL meta_from_entry             // X10 = its metadata block; clobbers X11
    LDUR X0, [X10, #-12]           // CodePtr = xt
    BL compile_word
    LDP X29, X30, [SP], #16
    RET

// POSTPONE ( "<spaces>name" -- )  IMMEDIATE+COMPILE_ONLY.
.global forth_postpone
forth_postpone:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    BL forth_parse_word             // ( -- c-addr u )
    BL forth_find                   // ( c-addr u -- xt flag | c-addr u 0 )
    MOV X23, X20                    // flag
    CBZ X23, .Lpostpone_not_found

    DROPN 1                         // drop flag
    POP X0                         // pop xt

    // Is it IMMEDIATE? (flag == 1 or flag == 2)
    CMP X23, #1
    B.EQ .Lpostpone_immediate
    CMP X23, #2
    B.EQ .Lpostpone_immediate

    // Non-immediate: compile LITERAL(header) + BL(forth_compile_name). It carries
    // the header and not the xt, so the reference it defers compiles by the
    // word's type, like any other.
    MOV X0, X1                      // the header, from FIND
    BL compile_literal
    ADR X0, forth_compile_name
    BL compile_call_tail
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lpostpone_immediate:
    // IMMEDIATE: just compile a reference to it (X1 = its header, from FIND)
    BL compile_word
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Lpostpone_not_found:
    // Word not found — set error and abort
    DROPN 1                         // drop 0 flag
    MOV X9, X20                     // u
    ADR X10, err_token_len
    STR X9, [X10]
    LDR X9, [X19]                  // c-addr
    ADR X10, err_token_addr
    STR X9, [X10]
    DROPN 2                         // drop c-addr and u
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    B .Lcf_abort

// ---------- TYPE ----------

// TYPE ( c-addr u -- ) — write string to stdout
.global forth_type
forth_type:
    STP X29, X30, [SP, #-16]!
    MOV X1, X20                     // len
    LDP X0, X20, [X19], #2*CELL     // addr
    BL platform_write
    LDP X29, X30, [SP], #16
    RET

// ---------- PICK ----------

// PICK ( xu ... x1 x0 u -- xu ... x1 x0 xu )
// Copy the u-th item (0-indexed: 0 pick = dup).
.global forth_pick
forth_pick:
    NEED 1
    ADD X9, X20, #1
    LDR XZR, [X19, X9, LSL #3]     // NEED u+2
    LDR X20, [X19, X20, LSL #3]    // xu
.Lforth_pick_end:
    RET

// ROLL ( xu xu-1 ... x0 u -- xu-1 ... x0 xu )
// Move the u-th item to the top (0-indexed: 1 roll = swap, 2 roll = rot).
// The items above it move down by one, from the top. A u that is deeper than the
// stack is found out before any of them does.
.global forth_roll
forth_roll:
    POP X9                         // X9 = u
    LDR XZR, [X19, X9, LSL #3]     // NEED u+1, before anything moves
    CBZ X9, 2f
    MOV X10, X20                   // x0, the item in hand
    MOV X11, #0
1:  LDR X12, [X19, X11, LSL #3]    // put down the item in hand, take up the next
    STR X10, [X19, X11, LSL #3]
    MOV X10, X12
    ADD X11, X11, #1
    CMP X11, X9
    B.LO 1b
    MOV X20, X10                   // xu
2:  RET

// ---------- S" and ." ----------

// The text of a string in a definition is not in its code. It goes to the string
// space, each text followed by a zero byte, and what the code holds is numbers: for
// S" the address and the length, for C" the address of the count.

// string_lay — copy a text to the string space: X0 = its address, X1 = its
// length. Returns X0 = where it is now.  Clobbers X1, X9-X12.
// The text may already lie at string_here, as (str-room) has it put together.
string_lay:
    ADR X9, string_here
    LDR X10, [X9]
    ADR X11, string_limit
    LDR X11, [X11]
    SUB X11, X11, X10               // room left
    CMP X1, X11                     // unsigned, and it needs one more byte
    B.HS string_full
    MOV X11, X10
1:  CBZ X1, 2f
    LDRB W12, [X0], #1
    STRB W12, [X11], #1
    SUB X1, X1, #1
    B 1b
2:  STRB WZR, [X11], #1
    STR X11, [X9]                   // last: until now it was free space
    MOV X0, X10
    RET

// compile_s_quote — shared helper for S" and ."
// Parses input for closing ", and compiles the text as compile_string does.
compile_s_quote:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    // Load input state
    ADR X9, source_addr
    LDR X23, [X9]               // X23 = source_addr
    ADR X9, to_in
    LDR X24, [X9]               // X24 = to_in (current position)
    ADR X9, source_len
    LDR X25, [X9]               // X25 = source_len
    CMP X24, X25
    B.GE .Lsq_empty
    // Skip the space that ends a name just read, as WORD does: see (name-end?).
    // Anywhere else, as when one word runs S" twice, a space is text.
    ADD X9, X23, X24
    ADR X10, name_end
    LDR X10, [X10]
    CMP X9, X10
    B.NE .Lsq_scan
    LDRB W9, [X23, X24]
    CMP W9, #32
    B.NE .Lsq_scan
    ADD X24, X24, #1
.Lsq_scan:
    // Find closing " — X26 = string start
    MOV X26, X24
.Lsq_scan_loop:
    CMP X24, X25
    B.GE .Lsq_no_close
    LDRB W9, [X23, X24]
    CMP W9, #'"'
    B.EQ .Lsq_found
    ADD X24, X24, #1
    B .Lsq_scan_loop
.Lsq_found:
    // X26 = string start, X24 = position of closing "
    SUB X1, X24, X26            // X1 = string length
    ADD X0, X23, X26            // X0 = source string addr
    ADD X24, X24, #1            // advance past closing "
    ADR X9, to_in
    STR X24, [X9]               // update to_in
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    // fall through

// compile_string — compile a string: its text to the string space, its address
// and length as two numbers, which may wait for the next word as any other does.
// X0 = its address, X1 = its length.
// Clobbers what compile_number does, and X12.
compile_string:
    STP X1, X30, [SP, #-16]!        // the length
    BL string_lay
    BL compile_number               // the address
    LDP X0, X30, [SP], #16
    B compile_number
.Lsq_empty:
.Lsq_no_close:
    // No closing quote — abort compilation
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    ADR X9, err_token_addr
    ADR X10, sq_unterminated_name
    STR X10, [X9]
    ADR X9, err_token_len
    MOV X10, #sq_unterminated_name_len
    STR X10, [X9]
    B .Lcf_abort

// (string,) ( c-addr u -- )  Compile a string that is already in memory, as S"
// compiles the text it parses. For S\" in core.fs.
.global forth_string_comma
forth_string_comma:
    STP X29, X30, [SP, #-16]!
    MOV X1, X20                     // X1 = u
    LDP X0, X20, [X19], #2*CELL     // X0 = c-addr
    BL compile_string
    LDP X29, X30, [SP], #16
    B wait_settle

// (str,) ( c-addr u -- c-addr' )  Copy a text to the string space, and say where
// it is. For C" in core.fs.
.global forth_str_comma
forth_str_comma:
    NEED 2
    STP X29, X30, [SP, #-16]!
    MOV X1, X20                     // X1 = u
    LDR X0, [X19], #CELL            // X0 = c-addr
    BL string_lay
    MOV X20, X0
    LDP X29, X30, [SP], #16
    RET

// (str-room) ( u -- c-addr )  The free part of the string space, where a text of
// up to u bytes can be put together for (string,) or (str,) to take. No room for
// it is the error that laying it down would be.
.global forth_str_room
forth_str_room:
    NEED 1
    ADR X9, string_here
    LDR X9, [X9]
    ADR X10, string_limit
    LDR X10, [X10]
    SUB X10, X10, X9
    MOV X11, X20
    CMP X11, X10
    B.HS string_full
    MOV X20, X9
    RET

// (strings) ( -- c-addr u )  The part of the string space that is in use. For DIS
// and the tests.
.global forth_strings
forth_strings:
    ADR X9, string_base
    LDR X9, [X9]
    ADR X10, string_here
    LDR X10, [X10]
    SUB X10, X10, X9
    STP X9, X20, [X19, #-2*CELL]!   // c-addr, on what was the top
    MOV X20, X10                    // u
    RET

// ---------- Code laid by hand ----------

// (code-here) ( -- addr )  Where the next instruction goes.
.global forth_code_here
forth_code_here:
    PUSH X21
    RET

// (code,) ( x u -- )  Lay the low u bytes of x, the lowest first, as code. u is 0
// to 8, and is not checked. With 0 nothing is laid, and an open definition counts
// as holding code by hand all the same. Not listed by HELP: `,` and `c,` are for
// data.
.global forth_code_comma
forth_code_comma:
    CHECK_CODE 8
    POP X10                         // u
    POP X9                          // x
    TAIL_BY_HAND
    MOV X0, X21
.Lcode_comma_next:
    CBZ X10, .Lcode_comma_done
    STRB W9, [X21], #1
    LSR X9, X9, #8
    SUB X10, X10, #1
    B .Lcode_comma_next
.Lcode_comma_done:
    // `;` flushes a definition, but this may have been laid outside of one.
    MOV X1, X21
    B platform_flush_icache

// (regions) ( -- addr )  The region table, for tools and tests: eight cells, the
// start and the end of code, strings, data and headers. The ninth is dict_chains.
.global forth_regions
forth_regions:
    ADR X9, code_base
    PUSH X9
    RET

// (header-here) ( -- addr )  Where the next header goes, for tools and tests.
.global forth_header_here
forth_header_here:
    ADR X9, header_here
    LDR X9, [X9]
    PUSH X9
    RET

// S" ( -- c-addr u )  IMMEDIATE, COMPILE_ONLY
.global forth_s_quote
forth_s_quote:
    STP X29, X30, [SP, #-16]!
    BL compile_s_quote
    LDP X29, X30, [SP], #16
    B wait_settle

// ." ( -- )  IMMEDIATE, COMPILE_ONLY
// Like S" but also compiles BL forth_type after the string.
.global forth_dot_quote
forth_dot_quote:
    STP X29, X30, [SP, #-16]!
    BL compile_s_quote
    BL wait_flush                   // TYPE takes them from the stack
    ADR X0, forth_type
    BL compile_call_tail
    LDP X29, X30, [SP], #16
    RET

// ---------- DO / LOOP / +LOOP / I / J / UNLOOP ----------
// All IMMEDIATE + COMPILE_ONLY. They compile the code of a counted loop in place.
//
// While a loop runs its two numbers are in registers:
//
//   X28 = offset = limit - 2^63
//   X27 = biased = index - offset
//
// So the index is X27 + X28, and X27 goes over from the largest number to the
// smallest just where the index goes from limit-1 to limit. That is an overflow, in
// either direction, and it is the end of the loop: one add and one branch.
//
// DO saves the two registers on the return stack before it loads them, and every way
// out of the loop takes them back: the end of LOOP and +LOOP, LEAVE and UNLOOP. So
// they belong to the innermost loop that is running, in whichever word that is, and
// to a definition they are callee-saved, as they are in AAPCS64. Every primitive has
// to leave them as they were, too: tests/check_kept_registers.py.
//
// Return stack during a loop, two cells: [SP] = X27 and [SP, #8] = X28 of the loop
// around it, which J adds up. They are above the frame of the definition.

// compile_do_inline — emit the code of DO and ?DO (28 bytes, 7 instructions). It
// branches before it saves the registers, so a loop with equal bounds is skipped
// with nothing to undo.
// Returns: X0 = address of B.EQ instruction (for LOOP to patch).
compile_do_inline:
    CHECK_CODE 28
    LAY2 do_take_tmpl
    LAY do_cmp_tmpl
    MOV W9, #(INSN_BEQ_0 & 0xFFFF)
    MOVK W9, #(INSN_BEQ_0 >> 16), LSL #16
    MOV X0, X21                     // X0 = address of B.EQ (for patching)
    STR W9, [X21], #4
    LAY2 do_save_tmpl
    LAY do_biased_tmpl
    RET
do_take_tmpl:
    MOV X9, X20                     // index
    LDP X10, X20, [X19], #2*CELL    // limit, and the new top
do_cmp_tmpl:
    CMP X9, X10
do_save_tmpl:
    STP X27, X28, [SP, #-16]!
    EOR X28, X10, #0x8000000000000000   // offset = limit - 2^63
do_biased_tmpl:
    SUB X27, X9, X28                // biased = index - offset

// compile_do — the same for DO and ?DO when the limit and the start are items that wait, or
// the start does: they are taken from where they are. What is under them is written out in
// front of the compare. One in a register or a cell has to live through that: it gets a
// register that is not X20, and lay_keep has that until all is written out.
//   CMP start, limit ; B.EQ skip ; STP X27, X28, [SP, #-16]!
//   EOR X28, limit, #0x8000000000000000 ; SUB X27, start, X28
// If both are known, so are the two registers, and whether there is a round at all:
//   STP X27, X28, [SP, #-16]! ; the number limit-2^63 in X28 ; SUB X27, start, X28
// with a B past the loop in front if there is none.
// Returns X0 as compile_do_inline does, or 0 if there is no branch.
compile_do:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    BL wait_flag
    BL wait_room
    ADR X9, wait_count
    LDR X9, [X9]
    CBZ X9, 1f
    SUBS X9, X9, #2
    B.LO 4f
    ADR X10, wait_items
    ADD X10, X10, X9, LSL #4
    LDP X23, X11, [X10]             // the limit
    LDP X24, X12, [X10, #16]        // the start
    ORR X11, X11, X12
    CMP X11, #WAIT_REG
    B.LO .Ldo_known
4:  BL wait_ready
    ADR X9, wait_count
    LDR X9, [X9]
    CBNZ X9, 2f
1:  BL wait_flush
    BL compile_do_inline
    B 3f
2:  MOV X2, #2
    BL operands
    MOV X3, X23                     // no probe: if others wait under them, they are there,
    BL do_bound                     //   and if none does, the load of the new top is it
    ADD X3, X23, #16
    BL do_bound
    LDP X23, X24, [X23]             // the limit
    LDP X25, X26, [X3]              // the start
    MOV X2, #2
    BL wait_less
    BL wait_flush
    ADR X9, lay_keep
    STR XZR, [X9]
    BL wait_room
    ADR X3, wait_items              // nothing is in the queue now
    STP X23, X24, [X3]
    STP X25, X26, [X3, #16]
    ADR X23, wait_items
    MOV W5, WZR
    BL two_registers                // the start in bits 16-20, the limit in 5-9
    UBFX W10, W5, #5, #5
    UBFX W11, W5, #16, #5
    LDR W9, do_cmp_tmpl
    BFI W9, W11, #5, #5
    BFI W9, W10, #16, #5
    STR W9, [X21], #4
    MOV W9, #(INSN_BEQ_0 & 0xFFFF)
    MOVK W9, #(INSN_BEQ_0 >> 16), LSL #16
    MOV X0, X21
    STR W9, [X21], #4
    LDR W9, do_save_tmpl
    LDR W12, do_save_tmpl + 4
    BFI W12, W10, #5, #5
    STP W9, W12, [X21], #8
    LDR W9, do_biased_tmpl
    BFI W9, W11, #5, #5
    STR W9, [X21], #4
3:  LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

.Ldo_known:
    MOV X2, #2
    BL wait_less
    BL wait_flush                   // what is under them
    BL wait_room
    MOV X25, XZR                    // no branch
    CMP X23, X24
    B.NE 1f
    MOV X25, X21
    MOV W9, #INSN_B                 // no round
    STR W9, [X21], #4
1:  LAY do_save_tmpl
    EOR X23, X23, #0x8000000000000000
    MOV X0, X23
    MOV X2, #28
    BL lay_number
    MOV X2, #31                     // the start in X10, or XZR
    CBZ X24, 1f
    MOV X0, X24
    MOV X2, #10
    BL lay_number
1:  LDR W9, do_biased_tmpl
    BFI W9, W2, #5, #5
    STR W9, [X21], #4
    MOV X0, X25
    B 3b

// do_bound — the item at X3 goes to one of X1-X8, if it is not in one with nothing to be added,
// and lay_keep has that. Nothing for an item that is known, or an index.
// Clobbers X0-X2, X9-X14.
do_bound:
    LDP X0, X1, [X3]
    TST X1, #WAIT_REG + WAIT_CELL
    B.EQ 3f
    STP X29, X30, [SP, #-16]!
    LSR X2, X1, #WAIT_REG_AT
    CBZ X2, 1f
    CMP X2, #20
    B.EQ 1f
    TBNZ X1, #WAIT_CELL_BIT, 2f
    CBZ X0, 2f
1:  BL regs_free
    RBIT X9, X9
    CLZ X2, X9
    BL item_to
2:  BL item_in
    ADR X9, lay_keep
    LDR X10, [X9]
    MOV X11, #1
    LSL X11, X11, X2
    ORR X10, X10, X11
    STR X10, [X9]
    LDP X29, X30, [SP], #16
3:  RET

// What LOOP and +LOOP add. The branch after it goes by the overflow of the ADDS,
// and the load does not change the flags.
loop_tmpl:
    ADDS X27, X27, #1
plus_loop_tmpl:
    ADDS X27, X27, X20
    LDR X20, [X19], #CELL           // the step comes off
// With its step known, for lay_arith as kt_add is: an immediate, that negated, a register.
step_tmpl:
    ADDS X27, X27, #0
    SUBS X27, X27, #0
    ADDS X27, X27, X10
// Then back to the start of the loop, to be patched.
loop_back_tmpl:
    B.VC loop_back_tmpl
// The registers of the loop around come back: UNLOOP, and the end of a loop.
unloop_tmpl:
    LDP X27, X28, [SP], #16

// ---------- Items carried round a loop ----------
// A loop whose body is one block has its items in registers from one round to the next. The
// body is compiled twice. While it is compiled as any other code, what comes into the block
// is noted (carry_note): each item that joins the queue and each primitive. At the end of
// the loop the queue says which cells it leaves changed, and carry_reads which ones it has
// read. Then carry_loop goes back to the head, lays down a load for each of those cells, and
// compiles what is noted again, with those items in registers to begin with. Behind that each
// is put back in the register it had, and what has changed is stored once the loop is over:
//
//   <DO>                            up to the STP: a loop with no round is past by now
//   LDR XZR, [X19, #n]              the probe, if it is not known that the items are there
//   LDR X1, [X19, #n]               each item that the body reads or changes, two by LDP
// head:
//   <the body>
//   MOV X1, X2                      where the body has left it elsewhere
//   ADDS X27, X27, step ; B.VC head
//   STR X1, [X19, #n]               each that it changes, two by STP
//   LDP X27, X28, [SP], #16
//
// A load in front of the loop may find too few items on the stack. So may the body, but it
// can have stored something by then, or have run into a bad address. So a cell is loaded in
// front only if the items down to it are known to be there, before DO or in the body before
// its first load or store at an address (carry_access). If a cell that is changed is not one
// of those, or anything else does not fit, the loop stays as it was compiled first.
//
// Locals are carried in the same way. A reference and a `to` are noted, and the second time
// each local that the loop has in a register is an item too: a reference is a copy of it, and
// `to` puts another in its place. These items are beside the queue, the oldest of those that
// are held (wait_held), so whatever looks for a register that is in use sees them. If it has
// not been read before the first `to` it is not loaded in front of the loop. What `to` has
// changed goes back to the frame when the loop is over:
//
//   LDR X1, [SP, #n]                in front, with the loads of the cells: each local that is
//   ...                             read before it is changed, two by LDP
//   STR X1, [SP, #n]                behind the loop, with the stores of the cells: each that
//                                   `to` changes, two by STP
//
// Those that are used most come first (carry_choose). If the body runs out of registers, the
// last of them stays in the frame and the body is compiled once more, and so on (.Lcl_fewer).
//
// carry_on is cleared by all that ends a block or has a program's code run: wait_write,
// TAIL_FLOW, an immediate word, the end of a typed line, copy_word. Code that something else
// lays down moves the code pointer away from carry_at.
.equ CARRY_NOTE, 1                  // the body is being noted
.equ CARRY_LAY,  2                  // it is compiled again, with items in registers
.equ CARRY_WHOLE, 4                 // with one of those: it is no loop, but all that comes
                                    //   after {: (whole_begin)
.equ CARRY_WHOLE_BIT, 2
.equ CARRY_MAX,  64                 // more than this in a body, and it is not noted
.equ CARRY_DEEP, 6                  // the deepest cell that is carried: the queue has room
                                    //   for one more
.equ CARRY_CELLS, (2 << CARRY_DEEP) - 2     // the bits of cells 1 to CARRY_DEEP
.equ CARRY_ADDR_LIST, 8             // so many addresses of a body are looked at
.equ CARRY_ADDRS, 5                 // ...and so many of them can be in registers: with one more
                                    //   the three that wait_ready wants are never free
.equ NOTE_FETCH, 0x40               // noted in place of a type: a reference to a local...
.equ NOTE_STORE, 0x80               // ...and a `to`. The value is the local's number

// carry_note — X0, X1: a primitive's xt and header, or an item's value and type, or a local's
// number and NOTE_FETCH or NOTE_STORE.
// Clobbers X9-X11.
carry_note:
    ADR X9, carry_on
    LDR X10, [X9]
    TST X10, #CARRY_NOTE
    B.EQ 9f
    ADR X10, carry_at
    LDR X10, [X10]
    CMP X10, X21
    B.NE 8f
    ADR X10, carry_count
    LDR X11, [X10]
    CMP X11, #CARRY_MAX
    B.HS 8f
    ADR X9, carry_items
    ADD X9, X9, X11, LSL #4
    STP X0, X1, [X9]
    ADD X11, X11, #1
    STR X11, [X10]
9:  RET
8:  STR XZR, [X9]
    RET

// carry_read — the body reads cell X0.  Clobbers X9-X11.
carry_read:
    CMP X0, #64
    B.HS 1f
    ADR X9, carry_reads
    LDR X10, [X9]
    MOV X11, #1
    LSL X11, X11, X0
    ORR X10, X10, X11
    STR X10, [X9]
1:  RET

// carry_known — X9 = how many of the items that were there at the head of the loop are known
// to be, if the next word needs X16.  Clobbers X10, X11.
carry_known:
    MOV X9, X16
    ADR X10, depth_known
    LDP X11, X10, [X10]             // and depth_at
    CMP X10, X21
    B.NE 1f
    CMP X11, X9
    CSEL X9, X11, X9, HI
1:  ADR X10, wait_count
    LDR X11, [X10, #16]             // wait_taken
    ADD X9, X9, X11
    LDR X11, [X10]
    SUB X9, X9, X11
    RET

// carry_access — X25 = the K_ code of a word that needs X16 items. If it is the first in the
// body to use an address, note what is known by then: its own probe comes before that. A load
// from the data region cannot fault, and does not count.  Clobbers X9-X11.
carry_access:
    ADR X9, carry_on
    LDR X9, [X9]
    CMP X9, #CARRY_NOTE
    B.NE 9f
    ADR X9, carry_seen
    LDR X9, [X9]
    CBNZ X9, 9f
    CMP X25, #K_FETCH
    B.LO 9f
    CMP X25, #K_TWO_STORE
    B.HI 9f
    STP X29, X30, [SP, #-16]!
    CMP X25, #K_LFETCH
    B.LS 1f
    CMP X25, #K_TWO_FETCH
    B.NE 2f
1:  BL known_top                    // X9, and X10 = its type
    B.HS 2f
    CMP X10, #WAIT_ADDRESS
    B.NE 2f
    ADR X10, data_base
    LDR X10, [X10]
    CMP X9, X10
    B.LO 2f
    ADD X9, X9, #2*CELL
    ADR X10, data_limit
    LDR X10, [X10]
    CMP X9, X10
    B.LS 3f
2:  ADR X9, carry_seen
    MOV X10, #1
    STR X10, [X9]
    BL carry_surer
3:  LDP X29, X30, [SP], #16
9:  RET

// carry_surer — carry_sure is what carry_known says, if that is more.  Clobbers X9-X11.
carry_surer:
    STP X29, X30, [SP, #-16]!
    BL carry_known
    ADR X10, carry_sure
    LDR X11, [X10]
    CMP X9, X11
    CSEL X9, X9, X11, GT
    STR X9, [X10]
    LDP X29, X30, [SP], #16
    RET

// carry_before — in front of DO: carry_sure = how many items are known to be under its two.
// carry_begin — behind it: the body begins here. Keeps X0.  Both clobber X9-X11, X16, X17.
carry_before:
    STP X29, X30, [SP, #-16]!
    BL wait_flag
    ADR X9, depth_known
    LDP X9, X10, [X9]               // and depth_at
    CMP X10, X21
    CSEL X9, X9, XZR, EQ
    SUBS X9, X9, #2
    CSEL X9, X9, XZR, GE
    ADR X10, carry_sure
    STR X9, [X10]
    ADR X10, carry_under
    STR X9, [X10]
    LDP X29, X30, [SP], #16
    RET
carry_begin:
    ADR X9, carry_on
    STR XZR, [X9]
    ADR X10, optimize
    LDR X10, [X10]
    CBZ X10, 1f
    ADR X10, wait_direct            // a program runs it, and lays down the rest
    LDR X10, [X10]
    CBZ X10, 1f
    MOV X10, #CARRY_NOTE
    STR X10, [X9]
    ADR X9, carry_head
    STP X21, X21, [X9]              // and carry_at
    ADR X9, carry_seen
    STP XZR, XZR, [X9]              // and carry_reads
    ADR X9, carry_count
    STR XZR, [X9]
1:  RET

// carry_replay — compile again what is noted.  Clobbers X0-X17.
carry_replay:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    ADR X23, carry_items
    ADR X24, carry_count
    LDR X24, [X24]
1:  SUBS X24, X24, #1
    B.LO 3f
    LDP X0, X1, [X23], #16
    MOV X13, XZR                    // is a `to` next?
    CBZ X24, 5f
    LDP X9, X10, [X23]
    CMP X10, #NOTE_STORE
    B.NE 5f
    ADR X10, carry_on               // with no loop there is no head to be ready for
    LDR X10, [X10]
    TBNZ X10, #CARRY_WHOLE_BIT, 5f
    BL carry_find
    B.NE 5f
    ADR X13, carry_local_homes
    ADD X13, X13, X10
5:  ADR X9, carry_to
    STR X13, [X9]
    CMP X1, #(1 << (WAIT_REG_AT + 5))       // a type, or the address of a header?
    B.LO 2f
    MOV X12, XZR
    BL lay_known_word
    B 1b
2:  TST X1, #(NOTE_FETCH + NOTE_STORE)
    B.NE 4f
    BL push_item
    B 1b
4:  BL carry_local
    B 1b
3:  LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// carry_find — X10 = which of the locals that are in registers local X9 is, in the order of
// carry_number. NE if it is none of them.  Clobbers X11, X12.
carry_find:
    ADR X11, carry_locals
    LDR X11, [X11]
    MOV X10, XZR
1:  CMP X10, X11
    B.HS 2f
    ADR X12, carry_number
    LDRB W12, [X12, X10]
    CMP X12, X9
    B.EQ 3f
    ADD X10, X10, #1
    B 1b
2:  CMP SP, #0                      // NE
3:  RET

// carry_local — in carry_replay: a reference to local X0 or a `to`, as X1 says. X23 = what is
// noted behind it, and X24 = how much that is.  Clobbers X0-X17.
carry_local:
    STP X29, X30, [SP, #-16]!
    BL wait_flag                    // it may want a register: before one gets free
    MOV X9, X0
    BL carry_find
    B.NE 7f
    ADR X3, wait_items - 16         // X3 = where its item is
    SUB X3, X3, X10, LSL #4
    CMP X1, #NOTE_STORE
    B.EQ 5f
    // If the next thing it is used for is a `to`, this reference has the last use of the
    // value, and may have its register. A loop has another round, so there it does not if
    // there is nothing.
    MOV X9, X23
    MOV X10, X24
    BL local_next
    CMP X12, #NOTE_FETCH
    B.EQ 4f
    CBNZ X12, 1f
    ADR X9, carry_on
    LDR X9, [X9]
    TBZ X9, #CARRY_WHOLE_BIT, 4f
1:  LDP X0, X1, [X3]
    STP XZR, XZR, [X3]              // nothing, until then: a number has no register
    B 3f
4:  LDP X0, X1, [X3]
3:  LDP X29, X30, [SP], #16
    B push_item
5:  STP X23, X3, [SP, #-16]!
    STP X0, XZR, [SP, #-16]!
    BL wait_room
    MOV X16, #1
    MOV X17, #-1
    BL depth_step
    B.HS 6f
    MOV X0, #1
    BL lay_probe
6:  MOV X2, #1
    BL operands
    LDP X9, X10, [X23]
    LDP X0, XZR, [SP], #16
    LDP X23, X3, [SP], #16
    STP X9, X10, [X3]
    MOV X2, #1
    BL wait_less
    DEPTH_MARK
    LDP X29, X30, [SP], #16
    ADR X9, carry_on
    LDR X9, [X9]
    TBZ X9, #CARRY_WHOLE_BIT, 9f
    MOV X9, X23
    MOV X10, X24
// local_unread — nothing in the local at X3, if local X0 is not read before the next `to` in the
// X10 things noted from X9 on: then it keeps no register.  Clobbers X9-X12.
local_unread:
    STP X29, X30, [SP, #-16]!
    BL local_next
    LDP X29, X30, [SP], #16
    CMP X12, #NOTE_FETCH
    B.EQ 9f
    STP XZR, XZR, [X3]
9:  RET
7:  LDP X29, X30, [SP], #16         // it is in the frame
    CMP X1, #NOTE_STORE
    B.EQ lay_local_store
    B lay_local_fetch

// local_next — X12 = what comes first for local X0 in the X10 things noted from X9 on:
// NOTE_FETCH, NOTE_STORE, or 0 for neither.  Clobbers X9-X11.
local_next:
    CBZ X10, 2f
    SUB X10, X10, #1
    LDP X11, X12, [X9], #16
    CMP X12, #NOTE_STORE
    B.EQ 1f
    CMP X12, #NOTE_FETCH
    B.NE local_next
1:  CMP X11, X0
    B.NE local_next
    RET
2:  MOV X12, XZR
    RET

// carry_choose — which locals the body uses: carry_total = how many, carry_number = the number
// of each, the one that is used most first, and of two the one that came to it first. In
// carry_first bit n is set if local n is read before the first `to`, and in carry_set if there
// is a `to`.  Clobbers X0-X5, X9-X16.
carry_choose:
    ADR X10, carry_number
    ADR X11, carry_uses
    MOV X12, XZR                    // carry_total
    MOV X13, XZR                    // carry_first
    MOV X14, XZR                    // carry_set
    ADR X15, carry_items
    ADR X16, carry_count
    LDR X16, [X16]
1:  SUBS X16, X16, #1
    B.LO 9f
    LDP X0, X1, [X15], #16
    MOV X9, #1
    LSL X9, X9, X0
    CMP X1, #NOTE_FETCH
    B.EQ 2f
    CMP X1, #NOTE_STORE
    B.NE 1b
    ORR X14, X14, X9
2:  MOV X2, XZR
3:  CMP X2, X12
    B.EQ 4f
    LDRB W3, [X10, X2]
    CMP X3, X0
    B.EQ 5f
    ADD X2, X2, #1
    B 3b
4:  ADD X12, X12, #1
    STRB W0, [X10, X2]
    STRB WZR, [X11, X2]
    CMP X1, #NOTE_FETCH
    B.NE 5f
    ORR X13, X13, X9
5:  LDRB W3, [X11, X2]
    ADD W3, W3, #1
    STRB W3, [X11, X2]
6:  CBZ X2, 1b                      // it goes in front of those that are used less
    SUB X4, X2, #1
    LDRB W5, [X11, X4]
    CMP W5, W3
    B.HS 1b
    STRB W3, [X11, X4]
    STRB W5, [X11, X2]
    LDRB W5, [X10, X4]
    STRB W0, [X10, X4]
    STRB W5, [X10, X2]
    MOV X2, X4
    B 6b
9:  ADR X9, carry_total
    STR X12, [X9]
    ADR X9, carry_first
    STP X13, X14, [X9]              // and carry_set
    RET

// carry_enter — in front of the loop: the locals that are read before they are changed, in the
// order of the frame, for LDP. X25 = the registers that are free, a bit each. Each local gets
// its item. NE if there are too few registers.  Clobbers X0-X3, X9-X14, X23-X25.
carry_enter:
    STP X29, X30, [SP, #-16]!
    ADR X9, carry_want
    LDR X23, [X9]
    ADR X9, carry_first
    LDR X24, [X9]
    ADR X9, carry_locals
    STR X23, [X9]
    ADR X9, wait_held
    STR X23, [X9]
    ADR X9, wait_items              // none has a register, until it is loaded or there is a `to`
4:  STP XZR, XZR, [X9, #-16]!
    SUBS X23, X23, #1
    B.HI 4b
5:  CBZ X24, 6f
    RBIT X0, X24
    CLZ X0, X0                      // the lowest number that is left
    SUB X9, X24, #1
    AND X24, X24, X9
    MOV X9, X0
    BL carry_find
    B.NE 5b
    CBZ X25, 7f
    RBIT X2, X25
    CLZ X2, X2
    SUB X9, X25, #1
    AND X25, X25, X9
    ADR X9, carry_local_homes
    STRB W2, [X9, X10]
    ADR X9, wait_items - 16
    SUB X3, X9, X10, LSL #4
    BL item_in
    BL local_get
    B 5b
6:  CMP X9, X9                      // EQ
    LDP X29, X30, [SP], #16
    RET
7:  CMP SP, #0                      // NE
    LDP X29, X30, [SP], #16
    RET

// carry_address — X0 = an address that an instruction is to have, and X9 = how many
// instructions there are in a round for that. If the loop that is compiled again has it in a
// register: EQ, and X11 = that. If not, NE, and if the loop has none of them in a register so far
// it is noted: carry_addr_list, the one with the most instructions first.
// Clobbers X9-X11.
carry_address:
    ADR X10, carry_addrs
    LDR X10, [X10]
    CBZ X10, 4f
    STP X12, X13, [SP, #-16]!
    ADR X12, carry_addr_list
1:  SUBS X10, X10, #1
    B.LO 3f
    LDR X13, [X12, X10, LSL #3]
    CMP X13, X0
    B.NE 1b
    ADR X12, carry_addr_regs
    LDRB W11, [X12, X10]
    LDP X12, X13, [SP], #16         // EQ
    RET
3:  LDP X12, X13, [SP], #16
2:  CMP SP, #0                      // NE
    RET
4:  ADR X10, carry_on
    LDR X10, [X10]
    CMP X10, #CARRY_LAY
    B.NE 2b
    STP X12, X13, [SP, #-16]!
    STP X14, X15, [SP, #-16]!
    ADR X10, carry_addr_total
    LDR X11, [X10]
    ADR X12, carry_addr_list
    ADR X14, carry_addr_uses
    MOV X13, XZR
5:  CMP X13, X11
    B.EQ 6f
    LDR X15, [X12, X13, LSL #3]
    CMP X15, X0
    B.EQ 7f
    ADD X13, X13, #1
    B 5b
6:  CMP X11, #CARRY_ADDR_LIST
    B.HS 9f
    ADD X11, X11, #1
    STR X11, [X10]
    STR X0, [X12, X13, LSL #3]
    STRB WZR, [X14, X13]
7:  LDRB W15, [X14, X13]
    ADD W15, W15, W9
    MOV W9, #255
    CMP W15, W9
    CSEL W15, W15, W9, LO
    STRB W15, [X14, X13]
8:  CBZ X13, 9f                     // it goes in front of those with fewer
    SUB X10, X13, #1
    LDRB W9, [X14, X10]
    CMP W9, W15
    B.HS 9f
    STRB W15, [X14, X10]
    STRB W9, [X14, X13]
    LDR X9, [X12, X10, LSL #3]
    STR X0, [X12, X10, LSL #3]
    STR X9, [X12, X13, LSL #3]
    MOV X13, X10
    B 8b
9:  LDP X14, X15, [SP], #16
    B 3b

// carry_owned — X13 = the registers that something is in at the head of the loop, a bit each.
// Clobbers X9-X11.
carry_owned:
    ADR X9, carry_homes             // and carry_local_homes
    MOV X10, #(MAX_WAITING + 8 + CARRY_LOCALS)
    MOV X13, #(1 << 20)
1:  SUBS X10, X10, #1
    LDRB W11, [X9, X10]
    MOV X12, #1
    LSL X12, X12, X11               // bit 0 for none
    ORR X13, X13, X12
    B.NE 1b
    RET

// carry_settle — at the end of the body: a register for each local that had none at the head, to
// be in when the loop is over. That is the one it is in, unless that is the place of another,
// or else one that is free. NE if there is none.  Clobbers X0-X4, X9-X14.
carry_settle:
    STP X29, X30, [SP, #-16]!
    BL regs_used
    MOV X4, X9
    BL carry_owned
    ORR X4, X4, X13                 // X4 = those, and the ones in use
    ADR X0, carry_local_homes
    ADR X1, carry_locals
    LDR X1, [X1]
    ADR X3, wait_items
1:  CBZ X1, 4f
    SUB X1, X1, #1
    LDR X9, [X3, #-8]
    SUB X3, X3, #16
    LDRB W2, [X0], #1
    CBNZ X2, 1b
    LSR X2, X9, #WAIT_REG_AT        // 0 if it is in none, and that has a bit in X13
    LSR X10, X13, X2
    TBZ X10, #0, 3f
    MOV X9, #ITEM_REGS
    BICS X9, X9, X4
    B.EQ 5f
    RBIT X2, X9
    CLZ X2, X2
3:  STRB W2, [X0, #-1]
    MOV X9, #1
    LSL X9, X9, X2
    ORR X13, X13, X9
    ORR X4, X4, X9
    B 1b
4:  CMP X1, #0                      // EQ
    LDP X29, X30, [SP], #16
    RET
5:  CMP SP, #0                      // NE
    LDP X29, X30, [SP], #16
    RET

// carry_leave — behind the loop: each local that `to` has changed goes to the frame, in the
// order of that, for STP.  Clobbers X0-X2, X9-X12, X24.
carry_leave:
    STP X29, X30, [SP, #-16]!
    ADR X9, carry_set
    LDR X24, [X9]
1:  CBZ X24, 3f
    RBIT X0, X24
    CLZ X0, X0
    SUB X9, X24, #1
    AND X24, X24, X9
    MOV X9, X0
    BL carry_find
    B.NE 1b
    ADR X9, carry_local_homes
    LDRB W2, [X9, X10]
    BL local_put
    B 1b
3:  LDP X29, X30, [SP], #16
    RET

// carry_scan — what the body leaves of the X2 cells and the top that it has taken: X3 = the
// item behind those, X4 = the cells that hold another item than before, and in carry_reads
// the ones whose item is somewhere else.  Clobbers X0, X1, X5, X9-X11.
carry_scan:
    STP X29, X30, [SP, #-16]!
    ADR X3, wait_items
    MOV X4, XZR
    MOV X5, X2                      // the oldest is the deepest
1:  SUBS X5, X5, #1
    B.LO 4f
    LDP X0, X1, [X3], #16
    TBZ X1, #WAIT_CELL_BIT, 2f
    CMP X0, X5
    B.EQ 1b
    BL carry_read
2:  CBZ X5, 1b                      // the top has X20, whatever it is
    MOV X9, #1
    LSL X9, X9, X5
    ORR X4, X4, X9
    B 1b
4:  LDP X29, X30, [SP], #16
    RET

// carry_home — X6 = the register that item X4 of all (ITEMS_ALL) has at the head of the loop, or
// 0 if it stays in its cell, and that is X9 then. The locals come first.
carry_home:
    ADR X9, carry_locals
    LDR X9, [X9]
    SUBS X9, X9, X4
    B.LS 2f
    ADR X6, carry_local_homes - 1
    LDRB W6, [X6, X9]
    RET
2:  ADR X6, wait_count
    LDR X6, [X6]
    ADD X9, X9, X6
    MOV X6, #20
    SUBS X9, X9, #1
    B.EQ 1f
    ADR X6, carry_homes
    LDRB W6, [X6, X9]
1:  RET

// carry_wanted — NE if an item of those in X5, but not number X4, is in register X6.
// Clobbers X9-X13.
carry_wanted:
    ITEMS_ALL
    MOV X12, X9
    MOV X9, XZR
1:  CMP X9, X12
    B.EQ 3f                         // EQ
    LDR X11, [X10, #8]
    ADD X10, X10, #16
    CMP X9, X4
    B.EQ 2f
    CMP X6, X11, LSR #WAIT_REG_AT
    B.NE 2f
    LSR X11, X5, X9
    TBNZ X11, #0, 4f
2:  ADD X9, X9, #1
    B 1b
4:  CMP SP, #0                      // NE
3:  RET

// carry_back — each item goes to the register it had at the head of the loop. What others are
// still to be read from is not written. If that holds up all that are left they go round in
// circles: then the register that one of them goes to is copied to X12, for those that want it.
// NE if one has to go to a cell. The locals are among them.  Clobbers X0-X14.
//
// X4 = the number of an item, X5 = those that are still to go, a bit each, X6 = where it goes,
// X7 = where the first of all is.
carry_back:
    STP X29, X30, [SP, #-16]!
    ITEMS_ALL
    MOV X7, X10
    MOV X8, X9
    MOV X5, XZR
    MOV X4, XZR
1:  CMP X4, X8
    B.HS 4f
    ADD X9, X7, X4, LSL #4
    LDP X0, X1, [X9]
    BL carry_home
    CBNZ X6, 2f
    TBZ X1, #WAIT_CELL_BIT, 9f
    CMP X0, X9
    B.NE 9f
    B 3f
2:  MOV X9, #WAIT_REG
    ORR X9, X9, X6, LSL #WAIT_REG_AT
    CMP X1, X9
    CCMP X0, #0, #0, EQ
    B.EQ 3f                         // it is there
    MOV X9, #1
    LSL X9, X9, X4
    ORR X5, X5, X9
3:  ADD X4, X4, #1
    B 1b

4:  CMP X5, #0
    B.EQ 10f
    MOV X8, X5
    MOV X4, XZR
5:  LSR X9, X5, X4
    CBZ X9, 7f                      // none from here on
    TBZ X9, #0, 6f
    BL carry_home
    BL carry_wanted
    B.NE 6f
    ADD X3, X7, X4, LSL #4
    MOV X2, X6
    BL item_to
    MOV X9, #1
    LSL X9, X9, X4
    BIC X5, X5, X9
6:  ADD X4, X4, #1
    B 5b
7:  CMP X5, X8
    B.NE 4b
    RBIT X4, X5
    CLZ X4, X4
    BL carry_home
    LDR W9, lay_mov_tmpl            // MOV X12, reg
    ORR W9, W9, W6, LSL #16
    ORR W9, W9, #12
    STR W9, [X21], #4
    MOV X3, X7
    MOV X9, X5
8:  CBZ X9, 4b
    LDR X10, [X3, #8]
    TBZ X9, #0, 7f
    CMP X6, X10, LSR #WAIT_REG_AT
    B.NE 7f
    MOV X11, #12
    BFI X10, X11, #WAIT_REG_AT, #5
    STR X10, [X3, #8]
7:  ADD X3, X3, #16
    LSR X9, X9, #1
    B 8b
9:  CMP SP, #0                      // NE
10: LDP X29, X30, [SP], #16
    RET

// carry_loop — at LOOP, or with X0 = 1 at +LOOP: if the body is one block that has as many
// items at its end as at its start, compile it again as said above, with the end of the loop.
// Returns X2 = -1 if it did. If not, X2 = 0 and all is as it was, but a comparison that
// waited is a flag.  Clobbers X0-X17.
//
// X23 = how many items to begin with, X24 = the cells to load, X26 = is there a step on top of
// the others? After that X23 and X24 are the step, as an item, and X25 = the changed cells.
carry_loop:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    ADR X9, carry_step
    STR X0, [X9]
    ADR X9, carry_addr_total
    STP XZR, XZR, [X9]              // and carry_addr_want
    STP XZR, XZR, [X9, #16]         // carry_addr_tried and carry_only
    MOV X26, X0
    ADR X9, carry_on
    LDR X9, [X9]
    CMP X9, #CARRY_NOTE
    B.NE .Lcl_no
    ADR X9, wait_direct
    LDR X9, [X9]
    CBZ X9, .Lcl_no
    ADR X9, carry_head
    LDP X9, X10, [X9]               // and carry_at
    CMP X10, X21
    B.NE .Lcl_no
    LDR X10, [X19]                  // what DO left for LOOP
    CMP X9, X10
    B.NE .Lcl_no
    AND X10, X20, #0xFF
    CMP X10, #CF_DEST
    B.NE .Lcl_no
    BL wait_flag
    ADR X9, wait_held
    LDR X9, [X9]
    CBNZ X9, .Lcl_no
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]              // wait_taken
    SUBS X23, X10, X26
    B.MI .Lcl_no
    CMP X23, X11
    B.NE .Lcl_no
    BL carry_choose
    MOV X2, X23
    BL carry_scan                   // X4 = what is changed
    CBZ X26, 2f
    LDP X0, X1, [X3]
    CMP X1, #WAIT_CELL              // the step may be from a cell
    B.NE 1f
    BL carry_read
1:  CBNZ X1, 3f                     // WAIT_NUMBER
2:  ADR X9, carry_total             // nothing on the stack has to do with it, and no local
    LDR X9, [X9]
    ORR X9, X9, X23
    CBNZ X9, 3f
    ADR X9, carry_items             // but has it an address?
    ADR X10, carry_count
    LDR X10, [X10]
7:  SUBS X10, X10, #1
    B.LO .Lcl_no
    LDP XZR, X11, [X9], #16
    CMP X11, #WAIT_ADDRESS
    B.NE 7b
    MOV X10, #1
    ADR X9, carry_only
    STR X10, [X9]
3:  ADR X9, carry_seen
    LDR X9, [X9]
    CBNZ X9, 4f
    MOV X16, XZR
    BL carry_surer
4:  ADR X9, carry_sure              // X12 = the cells that may be loaded in front
    LDR X9, [X9]
    MOV X12, #CARRY_CELLS
    CMP X9, #CARRY_DEEP
    B.HS 5f
    MOV X12, #2
    LSL X12, X12, X9
    SUB X12, X12, #2
5:  BICS XZR, X4, X12
    B.NE .Lcl_no
    ADR X9, carry_changed
    STR X4, [X9]
    ADR X9, carry_reads
    LDR X9, [X9]
    AND X12, X12, X9
    ORR X24, X12, X4
    CMP X24, #CARRY_CELLS           // so many registers are there, but one
    B.EQ .Lcl_no
    CBZ X24, 6f
    CLZ X9, X24
    MOV X10, #64
    SUB X9, X10, X9
    CMP X23, X9
    CSEL X23, X23, X9, HI
6:  CMP X23, #(CARRY_DEEP + 1)
    B.HI .Lcl_no
    ADR X9, carry_begins
    STP X23, X24, [X9]              // and carry_load
    ADR X9, carry_total
    LDR X10, [X9]
    MOV X11, #CARRY_LOCALS
    CMP X10, X11
    CSEL X10, X10, X11, LO
    STR X10, [X9, #8]               // carry_want
    ADR X9, rs_note
    LDR W10, [X9]
    ADR X9, carry_rs
    STR X10, [X9]

.Lcl_try:                           // with carry_want of the locals in registers, and
    ADR X9, carry_step              //   carry_addr_want of the addresses
    LDR X26, [X9]
    ADR X9, carry_begins
    LDP X23, X24, [X9]
    BL wait_forget
    ADR X9, carry_rs                // the last try may have pushed something
    LDR X10, [X9]
    ADR X9, rs_note
    STR W10, [X9]
    ADR X9, carry_head
    LDR X21, [X9]
    BL wait_room
    ADR X9, carry_on
    MOV X10, #CARRY_LAY
    STR X10, [X9]
    ADR X9, carry_homes
    STP XZR, XZR, [X9]
    STR XZR, [X9, #16]              // carry_local_homes
    BL carry_probe
    MOV X25, #ITEM_REGS             // those that are free
1:  SUBS X23, X23, #1
    B.LO 4f
    MOV X1, #WAIT_TOP
    MOV X0, XZR
    B.EQ 2f
    MOV X1, #WAIT_CELL
    MOV X0, X23
    LSR X9, X24, X23
    TBZ X9, #0, 2f
    RBIT X2, X25
    CLZ X2, X2
    SUB X9, X25, #1
    AND X25, X25, X9
    ADR X9, carry_homes
    STRB W2, [X9, X23]
    LDR W0, lay_get_tmpl
    ORR W0, W0, W2
    MOV X1, X23
    BL lay_cell                     // keeps X2
    MOV X0, XZR
    MOV X1, #WAIT_REG
    ORR X1, X1, X2, LSL #WAIT_REG_AT
2:  BL wait_append
    ADR X9, wait_taken
    LDR X10, [X9]
    ADD X10, X10, #1
    STR X10, [X9]
    B 1b
4:  BL carry_enter
    B.NE .Lcl_fewer
    ADR X9, carry_addr_want         // the addresses, in the last registers that are free
    LDR X23, [X9]
    MOV X24, XZR
5:  CMP X24, X23
    B.EQ 6f
    CBZ X25, .Lcl_fewer
    CLZ X9, X25
    MOV X2, #63
    SUB X2, X2, X9
    MOV X9, #1
    LSL X9, X9, X2
    BIC X25, X25, X9
    ADR X10, carry_addr_mask
    LDR X11, [X10]
    ORR X11, X11, X9
    STR X11, [X10]
    ADR X9, carry_addr_regs
    STRB W2, [X9, X24]
    ADR X9, carry_addr_list
    LDR X0, [X9, X24, LSL #3]
    BL lay_address_new
    ADD X24, X24, #1
    B 5b
6:  ADR X9, carry_addrs
    STR X24, [X9]
    ADR X9, lay_cell_at             // no load in the body is to become one with these
    STR XZR, [X9]
    ADR X9, carry_sure
    LDR X10, [X9]
    ADR X9, depth_known
    STR X10, [X9]
    DEPTH_MARK
    ADR X9, carry_at                // where the loop goes back to
    STR X21, [X9]
    BL carry_replay
    BL wait_flag
    BL wait_room
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X11, [X9, #16]              // wait_taken
    SUB X10, X10, X26
    CMP X10, X11
    B.NE .Lcl_fewer
    ADR X11, carry_on               // was it written out on the way, for want of registers?
    LDR X11, [X11]
    CMP X11, #CARRY_LAY
    B.NE .Lcl_fewer
    BL carry_settle
    B.NE .Lcl_fewer
    ADR X9, wait_count
    LDR X10, [X9, #16]              // wait_taken: without the step
    STR X10, [X9]

    // The step stays where it is if nothing is written there, or goes to X10. LOOP has a
    // step of 1
    MOV X23, #1
    MOV X24, #WAIT_NUMBER
    CBZ X26, 3f
    ADR X3, wait_items
    ADD X3, X3, X10, LSL #4
    LDP X23, X24, [X3]
    TST X24, #WAIT_REG + WAIT_CELL
    B.EQ 3f                         // lay_arith makes it, after the others
    TBNZ X24, #WAIT_CELL_BIT, 1f
    CBNZ X23, 2f
1:  LSR X6, X24, #WAIT_REG_AT
    CBZ X6, 2f
    BL carry_kept
    B.EQ 3f
2:  MOV X2, #10
    BL item_to
    MOV X24, #(WAIT_REG + (10 << WAIT_REG_AT))
3:  BL carry_back
    B.NE .Lcl_fewer
    TST X24, #WAIT_REG + WAIT_CELL
    B.EQ 1f
    LSR X10, X24, #WAIT_REG_AT
    LDR W9, step_tmpl + 8           // ADDS X27, X27, step
    BFI W9, W10, #16, #5
    STR W9, [X21], #4
    B 2f
1:  ADR X26, step_tmpl
    BL lay_arith
2:  ADR X9, carry_at
    LDR X9, [X9]
    SUB X10, X9, X21                // B.VC back to the body
    ASR X10, X10, #2
    LDR W9, loop_back_tmpl
    BFI W9, W10, #5, #19
    STR W9, [X21], #4
    ADR X25, carry_changed
    LDR X25, [X25]
3:  CBZ X25, 4f
    CLZ X9, X25
    MOV X1, #63
    SUB X1, X1, X9
    MOV X9, #1
    LSL X9, X9, X1
    BIC X25, X25, X9
    ADR X9, carry_homes
    LDRB W9, [X9, X1]
    LDR W0, lay_put_tmpl
    ORR W0, W0, W9
    BL lay_cell
    B 3b
4:  BL carry_leave
    LAY unloop_tmpl
    ADR X9, carry_addr_want         // it does without the addresses. With them?
    LDP X10, X11, [X9]              // and carry_addr_tried
    CBNZ X11, 5f
    MOV X11, #1
    LDR X10, [X9, #-8]              // carry_addr_total
    CMP X10, #CARRY_ADDRS
    MOV X12, #CARRY_ADDRS
    CSEL X10, X10, X12, LO
    STP X10, X11, [X9]
    CBNZ X10, .Lcl_try
    LDR X11, [X9, #16]              // carry_only: there is nothing in it for the loop
    CBNZ X11, .Lcl_undo
5:  BL wait_forget
    MOV X2, #-1
    B .Lcl_out

.Lcl_fewer:                         // one address less, if there are any
    ADR X9, carry_addr_want
    LDR X10, [X9]
    CBZ X10, 1f
    SUBS X10, X10, #1
    STR X10, [X9]
    B.NE .Lcl_try
    LDR X11, [X9, #16]              // carry_only
    CBZ X11, .Lcl_try
    B .Lcl_undo
1:  ADR X9, carry_want              // or one local less
    LDR X10, [X9]
    SUBS X10, X10, #1
    STR X10, [X9]
    B.PL .Lcl_try
.Lcl_undo:                          // as it was: the same again, from the same start
    BL wait_forget
    ADR X9, depth_at
    STR XZR, [X9]
    ADR X9, carry_rs
    LDR X10, [X9]
    ADR X9, rs_note
    STR W10, [X9]
    ADR X9, carry_head
    LDR X21, [X9]
    BL carry_replay
    BL wait_flag
.Lcl_no:
    ADR X9, carry_on
    STR XZR, [X9]
    MOV X2, XZR
.Lcl_out:
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// carry_probe — X24 = the cells that get loaded: a probe for as many items as carry_sure says, if
// they were not known to be there in front of the loop and no load does it.
// Clobbers X0, X1, X9-X13.
carry_probe:
    ADR X9, carry_sure
    LDP X0, X9, [X9]                // and carry_under
    CMP X0, X9
    B.LE 1f
    CMP X0, #63
    B.HI lay_probe
    LSR X9, X24, X0
    TBZ X9, #0, lay_probe
1:  RET

// carry_kept — EQ if register X6 is as it is now when all the items are back in theirs.
// Clobbers X0, X1, X4-X11.
carry_kept:
    STP X29, X30, [SP, #-16]!
    ITEMS_ALL
    MOV X5, X10
    MOV X8, X9
    MOV X7, X6
    MOV X4, XZR
1:  CMP X4, X8
    B.EQ 2f                         // EQ
    BL carry_home
    LDP X0, X1, [X5], #16
    ADD X4, X4, #1
    CMP X6, X7
    B.NE 1b
    MOV X9, #WAIT_REG
    ORR X9, X9, X6, LSL #WAIT_REG_AT
    CMP X1, X9
    CCMP X0, #0, #0, EQ
2:  LDP X29, X30, [SP], #16
    RET

// ---------- A definition without a frame ----------
// If all that comes from {: to `;` is one block, the locals need no frame: each is an item
// from start to end, as in the body of a loop that is carried. That is known at `;`. So the
// definition is compiled with a frame, and what comes after {: is noted (carry_note). The
// state in front of {: is kept (whole_keep). At `;` whole_end goes back to that, and compiles
// what is noted again, with the arguments as items where they are:
//
//   LDR XZR, [X19, #n]              the probe, if it is not known that the arguments are there
//   <the rest>
//
// The locals are the oldest of the items that are held (carry_locals). A reference is a copy of
// the item, or the item itself if that is the last use of it, and `to` puts another in its place.
// At the end they are forgotten, and there is nothing to release. If it runs out of registers,
// so that something is written out on the way, all goes back once more and the code is what it
// was, frame and all.
//
// carry_on is CARRY_NOTE or CARRY_LAY for this too, with CARRY_WHOLE, and what clears it for a
// loop clears it for this. A loop in the definition ends the block, and has the notes for itself.

// whole_keep — in front of {: , with X24 arguments and X23 locals in all: keep the state there.
// Two instructions in front of the code pointer are of it: the last can become one with what
// comes behind it or be taken back, and the last that had to do with a stack cell can be made
// to move X19 (lay_cell, wait_write, lay_shrink).
// whole_back — go back to it, with no locals in registers. Nothing is on the return stack there.
// That is in front of `;`, which runs with wait_direct 0.
// Both clobber X9-X13.
whole_keep:
    ADR X9, whole_args
    STP X24, X23, [X9]              // and whole_total
    ADR X10, lay_cell_at
    LDR X10, [X10]
    SUB X12, X21, #4
    CMP X10, #0
    CSEL X10, X10, X12, NE
    LDR W11, [X10]
    LDR W12, [X12]
    STP X21, X10, [X9, #16]         // whole_head, whole_cell_at
    STP W11, W12, [X9, #32]         // whole_code
    ADR X9, wait_state
    ADR X10, whole_state
    B 1f
whole_back:
    ADR X9, carry_locals
    STR XZR, [X9]
    ADR X9, rs_slots
    STRH WZR, [X9]
    ADR X9, whole_head
    LDP X21, X10, [X9]
    LDP W11, W12, [X9, #16]
    STR W11, [X10]
    STR W12, [X21, #-4]
    ADR X9, whole_state
    STR XZR, [X9, #(wait_direct - wait_state)]
    ADR X10, wait_state
1:  MOV X11, #(WAIT_STATE_SIZE / 8)
2:  LDR X12, [X9], #8
    STR X12, [X10], #8
    SUBS X11, X11, #1
    B.NE 2b
    RET

// whole_begin — behind the frame: from here on it is noted, unless a program runs {: , or there
// are more locals than there is room for.  Clobbers X9, X10.
whole_begin:
    ADR X9, wait_direct
    LDR X9, [X9]
    CBZ X9, 1f
    ADR X9, whole_total
    LDR X9, [X9]
    CMP X9, #CARRY_LOCALS
    B.HI 1f
    ADR X9, carry_on
    MOV X10, #(CARRY_NOTE + CARRY_WHOLE)
    STR X10, [X9]
    ADR X9, carry_at
    STR X21, [X9]
    ADR X9, carry_count
    STR XZR, [X9]
1:  RET

// whole_end — at `;`, with nothing written out yet: if all since {: is one block, compile it
// again as said above. Then the definition has no locals any more, and what it leaves waits.
// Keeps X1.  Clobbers X0, X2-X17.
whole_end:
    ADR X9, carry_on
    LDR X10, [X9]
    CMP X10, #(CARRY_NOTE + CARRY_WHOLE)
    B.NE 9f
    ADR X10, carry_at
    LDR X10, [X10]
    CMP X10, X21
    B.NE 9f
    STP X29, X30, [SP, #-16]!
    STP X1, XZR, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    BL whole_back
    ADR X9, carry_on
    MOV X10, #(CARRY_LAY + CARRY_WHOLE)
    STR X10, [X9]
    BL wait_flag
    ADR X16, whole_args
    LDR X16, [X16]
    NEG X17, X16
    BL depth_step
    B.HS 1f
    ADR X0, whole_args
    LDR X0, [X0]
    BL lay_probe
1:  DEPTH_MARK
    ADR X2, whole_args
    LDR X2, [X2]
    BL operands                     // X23 = the first argument
    ADR X11, whole_total
    LDR X11, [X11]
    ADR X9, wait_held               // nothing is held: {: saw to that
    STR X11, [X9]
    ADR X3, wait_items
    MOV X0, XZR
4:  ADR X9, whole_args
    LDP X9, X10, [X9]               // and whole_total
    CMP X0, X10
    B.EQ 6f
    ADR X10, carry_number
    STRB W0, [X10, X0]
    STP XZR, XZR, [X3, #-16]!       // the number 0
    CMP X0, X9
    B.HS 5f
    LDP X9, X10, [X23], #16
    STP X9, X10, [X3]
5:  ADR X9, carry_items
    ADR X10, carry_count
    LDR X10, [X10]
    BL local_unread
    ADD X0, X0, #1
    B 4b
6:  ADR X10, carry_locals
    STR X0, [X10]
    MOV X2, X9
    BL wait_less
    BL carry_replay
    ADR X9, carry_on
    LDR X9, [X9]
    CMP X9, #(CARRY_LAY + CARRY_WHOLE)
    B.NE 7f                         // it was written out on the way
    ADR X9, carry_locals
    LDR X10, [X9]
    ADR X11, wait_held
    LDR X12, [X11]
    CMP X12, X10
    B.NE 7f                         // a >R without its R>
    STR XZR, [X11]
    ADR X9, locals_count            // nothing to release
    STR XZR, [X9]
    B 8f
7:  BL whole_back                   // as it was: the same again, from the same start
    ADR X24, whole_args
    LDP X24, X23, [X24]             // and whole_total
    BL lay_local_frame
    BL carry_replay
8:  LDP X23, X24, [SP], #16
    LDP X1, XZR, [SP], #16
    LDP X29, X30, [SP], #16
9:  RET

// DO ( limit index -- ) (R: -- x1 x2)  IMMEDIATE, COMPILE_ONLY
.global forth_do
forth_do:
    STP X29, X30, [SP, #-16]!
    BL carry_before
    BL compile_do                   // X0 = B.EQ patch address
    CBZ X0, 2f
    BL rs_put                       // that branch comes before the push
    B 3f
2:  ADR X9, rs_note                 // none: the note itself, for patch_forward
    LDR W0, [X9]
    ORR X0, X0, #(1 << 63)
3:  MOV X10, #1
    BL rs_step
    ADR X9, rs_unloops
    STRB WZR, [X9]
    BL carry_begin                  // keeps X0
    // Track nesting for LEAVE validation
    ADR X9, do_depth
    LDR X10, [X9]
    ADD X10, X10, #1
    STR X10, [X9]
    CMP X10, #RS_LOOPS
    B.HI 1f
    ADR X9, rs_slots
    LDRSH X9, [X9]
    ADR X11, rs_floors - CELL
    STR X9, [X11, X10, LSL #3]      // R> goes no further down in this loop
1:
    // Push (skip-patch CF_ORIG) (saved-leave CF_LEAVE) (body-addr CF_DEST)
    SUB X19, X19, #6*CELL
    STR X20, [X19, #5*CELL]        // what was the top
    STR X0, [X19, #4*CELL]         // skip-patch address
    MOV X9, #CF_ORIG
    STR X9, [X19, #3*CELL]         // tag
    ADR X9, leave_count
    LDR X10, [X9]                   // save current leave count
    STR X10, [X19, #2*CELL]
    MOV X9, #CF_LEAVE
    STR X9, [X19, #CELL]           // tag
    STR X21, [X19]                 // body address = the code pointer
    BL rs_tag
    MOV X20, X9                    // tag: CF_DEST
    LDP X29, X30, [SP], #16
    RET

// LOOP ( -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
.global forth_loop
forth_loop:
    STP X29, X30, [SP, #-16]!
    MOV X0, XZR
    BL carry_loop
    TBNZ X2, #63, 1f
    BL wait_flush
    ADR X1, loop_tmpl
    MOV X2, #1
1:  LDP X29, X30, [SP], #16
    B close_loop

// +LOOP ( n -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
// A number that waits is the step, and then none comes off the stack.
.global forth_plus_loop
forth_plus_loop:
    STP X29, X30, [SP, #-16]!
    MOV X0, #1
    BL carry_loop
    TBNZ X2, #63, 1b
    ADR X9, wait_count
    LDR X10, [X9]
    LDR X9, [X9, #24]               // wait_compare
    CBNZ X9, 3f
    CBZ X10, 3f
    BL known_top
    B.HS 3f
    CBNZ X10, 3f                    // WAIT_NUMBER
    MOV X1, X9
    MOV X2, #1
    BL wait_less
    DEPTH 1, -1
    DEPTH_MARK
    BL wait_flush                   // what was under it. Keeps X1
    LDP X29, X30, [SP], #16
    MOV X2, XZR
    B close_loop
3:  BL wait_flush
    LDP X29, X30, [SP], #16
    ADR X1, plus_loop_tmpl
    MOV X2, #2
    // fall through

// close_loop — the rest of LOOP and +LOOP: X1 = the instructions that add to the
// index (loop_tmpl or plus_loop_tmpl), X2 = how many. With X2 = 0 it is a +LOOP by
// the known step X1, and ADDS or SUBS adds that. The overflow is the same. With X2 = -1
// carry_loop has laid down the end already.
// Compiles 12 bytes for LOOP and 16 for +LOOP, or with a known step 12 to 28.
close_loop:
    STP X29, X30, [SP, #-16]!
    STP X23, X24, [SP, #-16]!
    STP X25, X26, [SP, #-16]!
    MOV X24, X1
    MOV X26, X2
    MOV X0, #CF_DEST
    BL cf_check_tag
    BL rs_back
    DROPN 1                         // drop tag
    POP X23                        // body address
    MOV X0, #CF_LEAVE
    BL cf_check_tag
    DROPN 1                         // drop tag
    POP X25                        // saved leave count
    MOV X0, #CF_ORIG
    BL cf_check_tag
    DROPN 1                         // drop tag
    TBNZ X26, #63, 3f
    CHECK_CODE 28
    CBNZ X26, 1f
    STP X23, X25, [SP, #-16]!
    MOV X23, X24
    MOV X24, #WAIT_NUMBER
    ADR X26, step_tmpl
    BL lay_arith
    LDP X23, X25, [SP], #16
    B 2f
1:  LDR W9, [X24], #4
    STR W9, [X21], #4
    SUBS X26, X26, #1
    B.NE 1b
2:  SUB X10, X23, X21               // B.VC back to the body
    ASR X10, X10, #2
    LDR W9, loop_back_tmpl
    BFI W9, W10, #5, #19
    STR W9, [X21], #4
    LAY unloop_tmpl
3:  POP X0                          // skip-patch address
    BL rs_dead                      // what the loop saved is off again: as before the DO,
    BL patch_forward                //   and DO's branch has the note of that
    // Patch all LEAVEs for this loop
    ADR X26, leave_count
    LDR X23, [X26]                  // current count
    CMP X25, X23
    B.EQ .Lloop_leave_done
    ADR X24, leave_stack
.Lloop_leave_patch:
    SUB X23, X23, #1
    LDR X0, [X24, X23, LSL #3]     // leave_stack[i]
    BL patch_forward
    CMP X25, X23
    B.NE .Lloop_leave_patch
.Lloop_leave_done:
    STR X25, [X26]                  // restore leave_count
    ADR X9, do_depth
    LDR X10, [X9]
    SUB X10, X10, #1
    STR X10, [X9]
    LDP X25, X26, [SP], #16
    LDP X23, X24, [SP], #16
    LDP X29, X30, [SP], #16
    RET

// I ( -- index )  IMMEDIATE, COMPILE_ONLY
// With no loop open here it is the index of the loop that is running, in the word that
// called this one or further up. It reads no return address, so tail calls are not
// its concern.
// It waits, so that the next word can take it from the registers (wait_push). If a
// program runs this (`postpone i`), its code is laid down at once.
.global forth_i
forth_i:
    ADR X9, wait_direct
    LDR X9, [X9]
    CBZ X9, 1f
    ADR X9, optimize
    LDR X9, [X9]
    CBZ X9, 1f
    MOV X0, XZR
    MOV X1, #WAIT_INDEX
    B wait_push
1:  CHECK_CODE 8
    DEPTH 0, 1
    LAY2 i_tmpl
    DEPTH_MARK
    RET
i_tmpl:
    SAVE_TOP
    ADD X20, X27, X28

// J ( -- index )  IMMEDIATE, COMPILE_ONLY
.global forth_j
forth_j:
    CHECK_CODE 12
    ADR X9, do_depth                // with no loop open it reads its frame
    LDR X9, [X9]
    ADR X10, tail_unloops
    LDR X10, [X10]
    SUB X9, X9, X10
    CMP X9, #1
    B.GE 1f
    ADR X9, tail_unclean
    MOV X10, #1
    STR X10, [X9]
1:
    DEPTH 0, 1
    LAY2 j_tmpl
    LAY j_add_tmpl
    DEPTH_MARK
    RET
j_tmpl:
    SAVE_TOP
    LDP X9, X10, [SP]
j_add_tmpl:
    ADD X20, X9, X10

// LEAVE ( -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
// Emit UNLOOP + forward B. Store patch address in leave_stack.
.global forth_leave
forth_leave:
    ADR X9, do_depth
    LDR X10, [X9]
    CBZ X10, .Lcf_mismatch         // not inside a DO loop
    ADR X9, leave_count
    LDR X10, [X9]
    CMP X10, #MAX_LEAVES
    B.HS .Lleave_full               // no room to note another
    STP X29, X30, [SP, #-16]!
    CHECK_CODE 4                    // UNLOOP = 4 bytes (compile_branch does its own)
    LAY unloop_tmpl
    MOV X10, #-1
    BL rs_step
    // Emit forward B
    BL compile_branch               // X0 = patch address
    // Store in leave array
    ADR X9, leave_count
    LDR X10, [X9]                   // count
    ADR X11, leave_stack
    STR X0, [X11, X10, LSL #3]     // leave_stack[count] = addr
    ADD X10, X10, #1
    STR X10, [X9]                   // leave_count++
    LDP X29, X30, [SP], #16
    RET
.Lleave_full:
    ADR X9, err_pfx_addr
    ADR X10, msg_leave_full
    STR X10, [X9]
    ADR X9, err_pfx_len
    MOV X10, #msg_leave_full_len
    STR X10, [X9]
    B .Lcf_abort

// UNLOOP ( -- ) (R: x1 x2 -- )  IMMEDIATE, COMPILE_ONLY
.global forth_unloop
forth_unloop:
    ADR X9, rs_note
    LDR W10, [X9]
    LDR X11, [X9, #16]              // rs_locals
    CBZ X11, 2f
    TBNZ W10, #RS_DEAD_BIT, 2f
    LDRSH X11, [X9]
    CMP X11, #1                     // it would take locals
    B.LT rs_none
2:  STP X29, X30, [SP, #-16]!
    MOV X10, #-1
    BL rs_step
    LDP X29, X30, [SP], #16
    ADR X9, rs_unloops
    LDRB W10, [X9]
    CMP W10, #255                   // it has 8 bits, and stays at the most they hold
    CINC W10, W10, NE
    STRB W10, [X9]
    CHECK_CODE 4
    ADR X9, tail_unloops            // one more than the loops open here takes
    LDR X10, [X9]                   //   return addresses off
    ADD X10, X10, #1
    STR X10, [X9]
    ADR X9, do_depth
    LDR X9, [X9]
    CMP X10, X9
    B.LS 1f
    ADR X9, tail_unclean
    MOV X10, #1
    STR X10, [X9]
1:
    LAY unloop_tmpl
    RET

// ---------- CMOVE, CMOVE>, MOVE, FILL ----------

// CMOVE ( c-addr1 c-addr2 u -- )
// Copy u bytes, the lowest address first. The result is that of one byte at a time:
// with c-addr2 just above c-addr1, the bytes between them repeat. Eight at a time
// give the same unless c-addr2 is 1 to 7 bytes above: only then does a store change a
// byte that was loaded with it. A u of zero or less copies nothing.
.global forth_cmove
forth_cmove:
    MOV X9, X20                     // u
    LDP X10, X11, [X19]             // c-addr2, c-addr1
    DROPN 3
    CMP X9, #0
    B.LE 4f
    SUB X12, X10, X11
    CMP X12, #8                     // unsigned: c-addr2 below is far as well
    B.LO 3f
.Lcopy_up:                          // X9 = how many are left, more than none
    SUBS X9, X9, #8
    B.LT 2f
1:  LDR X12, [X11], #8
    STR X12, [X10], #8
    SUBS X9, X9, #8
    B.GE 1b
2:  ADDS X9, X9, #8                 // 0 to 7 are left
    B.EQ 4f
3:  LDRB W12, [X11], #1
    STRB W12, [X10], #1
    SUBS X9, X9, #1
    B.NE 3b
4:  RET

// CMOVE> ( c-addr1 c-addr2 u -- )
// Copy u bytes, the highest address first, with the result of one byte at a time:
// CMOVE the other way around, so here it is c-addr2 1 to 7 bytes below that needs it.
.global forth_cmove_down
forth_cmove_down:
    MOV X9, X20                     // u
    LDP X10, X11, [X19]             // c-addr2, c-addr1
    DROPN 3
    CMP X9, #0
    B.LE 4f
    SUB X12, X11, X10
    ADD X10, X10, X9                // both one past the end
    ADD X11, X11, X9
    CMP X12, #8                     // unsigned: c-addr2 above is far as well
    B.LO 3f
.Lcopy_down:                        // X9 = how many are left, more than none
    SUBS X9, X9, #8
    B.LT 2f
1:  LDR X12, [X11, #-8]!
    STR X12, [X10, #-8]!
    SUBS X9, X9, #8
    B.GE 1b
2:  ADDS X9, X9, #8                 // 0 to 7 are left
    B.EQ 4f
3:  LDRB W12, [X11, #-1]!
    STRB W12, [X10, #-1]!
    SUBS X9, X9, #1
    B.NE 3b
4:  RET

// MOVE ( addr1 addr2 u -- )
// Copy u bytes so that addr2 has what addr1 had, however the two overlap: from the
// top down if addr2 is among the bytes to copy, and else from the bottom up. Eight at
// a time are right at any distance, since each load comes before the store over it.
.global forth_move
forth_move:
    MOV X9, X20                     // u
    LDP X10, X11, [X19]             // addr2, addr1
    DROPN 3
    CMP X9, #0
    B.LE 1f
    SUB X12, X10, X11
    CMP X12, X9                     // unsigned: addr2 below is far as well
    B.HS .Lcopy_up
    ADD X10, X10, X9                // both one past the end
    ADD X11, X11, X9
    B .Lcopy_down
1:  RET

// FILL ( c-addr u char -- )
// Store the low byte of char in u bytes. A u of zero or less stores nothing.
.global forth_fill
forth_fill:
    AND X12, X20, #0xFF             // char
    LDP X9, X10, [X19]              // u, c-addr
    DROPN 3
    CMP X9, #0
    B.LE 4f
    ORR X12, X12, X12, LSL #8       // eight of it
    ORR X12, X12, X12, LSL #16
    ORR X12, X12, X12, LSL #32
    SUBS X9, X9, #8
    B.LT 2f
1:  STR X12, [X10], #8
    SUBS X9, X9, #8
    B.GE 1b
2:  ADDS X9, X9, #8                 // 0 to 7 are left
    B.EQ 4f
3:  STRB W12, [X10], #1
    SUBS X9, X9, #1
    B.NE 3b
4:  RET

// ---------- Static Dictionary ----------

DEFWORD dict_dup,     "dup",     forth_dup,     0, 0, F2_PURE, K_DUP, 1, COPY, 1, 1, P_FIRST
DEFWORD dict_drop,    "drop",    forth_drop,    dict_dup, 0, F2_PURE, K_DROP, 1, COPY, 1, -1
DEFWORD dict_swap,    "swap",    forth_swap,    dict_drop, 0, F2_PURE, K_SWAP, 2, COPY, 2, 0, P_FIRST
DEFWORD dict_over,    "over",    forth_over,    dict_swap, 0, F2_PURE, K_OVER, 2, COPY, 2, 1, P_FIRST
DEFWORD dict_add,     "+",       forth_add,     dict_over, 0, F2_PURE, K_ADD, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_sub,     "-",       forth_sub,     dict_add, 0, F2_PURE, K_SUB, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_negate,  "negate",  forth_negate,  dict_sub, 0, F2_PURE, K_NEGATE, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_fetch,   "@",       forth_fetch,   dict_negate, 0, 0, K_FETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_store,   "!",       forth_store,   dict_fetch, 0, 0, K_STORE, 0, COPY, 2, -2
DEFWORD dict_plus_store, "+!",   forth_plus_store, dict_store, 0, 0, K_PLUS_STORE, 0, COPY, 2, -2
DEFWORD dict_two_store,  "2!",   forth_two_store,  dict_plus_store, 0, 0, K_TWO_STORE, 0, COPY, 3, -3
DEFWORD dict_two_fetch,  "2@",   forth_two_fetch,  dict_two_store, 0, 0, K_TWO_FETCH, 0, COPY, 1, 1, P_FIRST
DEFWORD dict_cfetch,  "c@",      forth_cfetch,  dict_two_fetch, 0, 0, K_CFETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_cstore,  "c!",      forth_cstore,  dict_cfetch, 0, 0, K_CSTORE, 0, COPY, 2, -2
DEFWORD dict_emit,    "emit",    forth_emit,    dict_cstore
DEFWORD dict_key,     "key",     forth_key,     dict_emit
DEFWORD dict_accept,  "accept",  forth_accept,  dict_key
DEFWORD dict_number,  "number",  forth_number,  dict_accept
DEFWORD dict_find,       "find",       forth_find,       dict_number
DEFWORD dict_parse_word, "parse-word", forth_parse_word, dict_find
DEFWORD dict_execute,    "execute",    forth_execute,    dict_parse_word, 0, F2_CALLED
DEFWORD dict_dot,        ".",          forth_dot,        dict_execute
DEFWORD dict_dot_s,      ".s",         forth_dot_s,      dict_dot
DEFWORD dict_bye,        "bye",        forth_bye,        dict_dot_s
DEFWORD dict_lit,        "lit",        forth_lit,        dict_bye, F_HIDDEN, F2_CALLED
DEFWORD dict_colon,      ":",          forth_colon,      dict_lit
DEFWORD dict_semicolon,  ";",          forth_semicolon,  dict_colon, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_immediate,  "immediate",  forth_immediate,  dict_semicolon
DEFWORD dict_mul,        "*",          forth_mul,         dict_immediate, 0, F2_PURE, K_MUL, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_divmod,     "/mod",       forth_divmod,      dict_mul
DEFWORD dict_one_plus,   "1+",         forth_one_plus,    dict_divmod, 0, F2_PURE, K_ONE_PLUS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_one_minus,  "1-",         forth_one_minus,   dict_one_plus, 0, F2_PURE, K_ONE_MINUS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_cell_plus,  "cell+",      forth_cell_plus,   dict_one_minus, 0, F2_PURE, K_CELL_PLUS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_cells,      "cells",      forth_cells,       dict_cell_plus, 0, F2_PURE, K_CELLS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_abs,        "abs",        forth_abs,         dict_cells, 0, F2_PURE, K_ABS, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_min,        "min",        forth_min,         dict_abs, 0, F2_PURE, K_MIN, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_max,        "max",        forth_max,         dict_min, 0, F2_PURE, K_MAX, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_equal,      "=",          forth_equal,       dict_max, 0, F2_PURE, K_EQ, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_not_equal,  "<>",         forth_not_equal,   dict_equal, 0, F2_PURE, K_NE, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_less,       "<",          forth_less,        dict_not_equal, 0, F2_PURE, K_LT, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_greater,    ">",          forth_greater,     dict_less, 0, F2_PURE, K_GT, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_le,         "<=",         forth_le,          dict_greater, 0, F2_PURE, K_LE, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_ge,         ">=",         forth_ge,          dict_le, 0, F2_PURE, K_GE, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_zero_equal, "0=",         forth_zero_equal,  dict_ge, 0, F2_PURE, K_ZEQ, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_zero_not_equal, "0<>",    forth_zero_not_equal, dict_zero_equal, 0, F2_PURE, K_ZNE, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_zero_less,  "0<",         forth_zero_less,   dict_zero_not_equal, 0, F2_PURE, K_ZLT, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_zero_greater, "0>",       forth_zero_greater, dict_zero_less, 0, F2_PURE, K_ZGT, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_and,        "and",        forth_and,         dict_zero_greater, 0, F2_PURE, K_AND, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_or,         "or",         forth_or,          dict_and, 0, F2_PURE, K_OR, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_xor,        "xor",        forth_xor,         dict_or, 0, F2_PURE, K_XOR, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_invert,     "invert",     forth_invert,      dict_xor, 0, F2_PURE, K_INVERT, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_popcount,   "popcount",   forth_popcount,    dict_invert, 0, F2_PURE, 0, 1
DEFWORD dict_rot,        "rot",        forth_rot,         dict_popcount, 0, F2_PURE, K_ROT, 3, COPY, 3, 0, P_FIRST
DEFWORD dict_minus_rot,  "-rot",       forth_minus_rot,   dict_rot, 0, F2_PURE, K_MINUS_ROT, 3, COPY, 3, 0, P_FIRST
DEFWORD dict_nip,        "nip",        forth_nip,         dict_minus_rot, 0, F2_PURE, K_NIP, 2, COPY, 2, -1
DEFWORD dict_tuck,       "tuck",       forth_tuck,        dict_nip, 0, F2_PURE, K_TUCK, 2, COPY, 2, 1, P_FIRST
DEFWORD dict_two_dup,    "2dup",       forth_two_dup,     dict_tuck, 0, F2_PURE, K_TWO_DUP, 2, COPY, 2, 2, P_FIRST
DEFWORD dict_two_drop,   "2drop",      forth_two_drop,    dict_two_dup, 0, F2_PURE, K_TWO_DROP, 2, COPY, 2, -2
DEFWORD dict_depth,      "depth",      forth_depth,       dict_two_drop
DEFWORD dict_question_dup, "?dup",     forth_question_dup, dict_depth, 0, F2_PURE, 0, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_to_r,       ">r",         forth_to_r,        dict_question_dup, F_COMPILE_ONLY, F2_CALLED, K_TO_R, 0, COPY, 1, -1
DEFWORD dict_r_from,     "r>",         forth_r_from,      dict_to_r, F_COMPILE_ONLY, F2_CALLED, K_R_FROM, 0, COPY, 0, 1
DEFWORD dict_r_fetch,    "r@",         forth_r_fetch,     dict_r_from, F_COMPILE_ONLY, F2_CALLED, K_R_FETCH, 0, COPY, 0, 1
DEFWORD dict_two_to_r,   "2>r",        forth_two_to_r,    dict_r_fetch, F_COMPILE_ONLY, F2_CALLED, 0, 0, COPY, 2, -2
DEFWORD dict_two_r_from, "2r>",        forth_two_r_from,  dict_two_to_r, F_COMPILE_ONLY, F2_CALLED, 0, 0, COPY, 0, 2
DEFWORD dict_two_r_fetch, "2r@",       forth_two_r_fetch, dict_two_r_from, F_COMPILE_ONLY, F2_CALLED, 0, 0, COPY, 0, 2
DEFWORD dict_tick,       "'",          forth_tick,        dict_two_r_fetch, F_IMMEDIATE
DEFWORD dict_paren,      "(",          forth_paren,       dict_tick, F_IMMEDIATE, F2_WAITS
DEFWORD dict_backslash,  "\\",         forth_backslash,   dict_paren, F_IMMEDIATE, F2_WAITS
DEFWORD dict_evaluate,   "evaluate",   forth_evaluate,    dict_backslash
DEFWORD dict_eval_lines, "(evaluate-lines)", forth_evaluate_lines, dict_evaluate
DEFWORD dict_included,   "included",   forth_included,    dict_eval_lines
DEFWORD dict_if,         "if",         forth_if,          dict_included,  F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_then,       "then",       forth_then,        dict_if,        F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_else,       "else",       forth_else,        dict_then,      F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_begin,      "begin",      forth_begin,       dict_else,      F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_until,      "until",      forth_until,       dict_begin,     F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_again,      "again",      forth_again,       dict_until,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_while,      "while",      forth_while,       dict_again,     F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_repeat,     "repeat",     forth_repeat,      dict_while,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_recurse,    "recurse",    forth_recurse,     dict_repeat,    F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_here,       "here",       forth_here,        dict_recurse
DEFWORD dict_allot,      "allot",      forth_allot,       dict_here
DEFWORD dict_comma,      ",",          forth_comma,       dict_allot
DEFWORD dict_c_comma,    "c,",         forth_c_comma,     dict_comma
DEFWORD dict_create,     "create",     forth_create,      dict_c_comma
DEFWORD dict_constant,   "constant",   forth_constant,    dict_create
DEFWORD dict_do,         "do",         forth_do,          dict_constant,  F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_loop,       "loop",       forth_loop,        dict_do,        F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_plus_loop,  "+loop",      forth_plus_loop,   dict_loop,      F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_i,          "i",          forth_i,           dict_plus_loop, F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_j,          "j",          forth_j,           dict_i,         F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_unloop,     "unloop",     forth_unloop,      dict_j,         F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_leave,      "leave",      forth_leave,       dict_unloop,    F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_does,       "does>",      forth_does,        dict_leave,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_type,       "type",       forth_type,        dict_does
DEFWORD dict_pick,       "pick",       forth_pick,        dict_type, 0, 0, K_PICK, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_roll,       "roll",       forth_roll,        dict_pick
DEFWORD dict_s_quote,    "s\"",        forth_s_quote,     dict_roll,      F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_dot_quote,  ".\"",        forth_dot_quote,   dict_s_quote,   F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_string_comma, "(string,)", forth_string_comma, dict_dot_quote
DEFWORD dict_str_comma,  "(str,)",     forth_str_comma,   dict_string_comma
DEFWORD dict_str_room,   "(str-room)", forth_str_room,    dict_str_comma
DEFWORD dict_strings,    "(strings)",  forth_strings,     dict_str_room
DEFWORD dict_s_to_d,     "s>d",        forth_s_to_d,      dict_strings, 0, F2_PURE, 0, 1, COPY, 1, 1, P_FIRST
DEFWORD dict_um_star,    "um*",        forth_um_star,     dict_s_to_d, 0, F2_PURE, 0, 2, COPY, 2, 0, P_FIRST
DEFWORD dict_m_star,     "m*",         forth_m_star,      dict_um_star, 0, F2_PURE, 0, 2, COPY, 2, 0, P_FIRST
DEFWORD dict_um_divmod,  "um/mod",     forth_um_divmod,   dict_m_star
DEFWORD dict_sm_rem,     "sm/rem",     forth_sm_rem,      dict_um_divmod
DEFWORD dict_fm_mod,     "fm/mod",     forth_fm_mod,      dict_sm_rem
DEFWORD dict_base,       "base",       forth_base,        dict_fm_mod
DEFWORD dict_seed,       "seed",       forth_seed,        dict_base
DEFWORD dict_pad,        "pad",        forth_pad,         dict_seed
DEFWORD dict_hld,        "hld",        forth_hld,         dict_pad
DEFWORD dict_lshift,     "lshift",     forth_lshift,      dict_hld, 0, F2_PURE, K_LSHIFT, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_rshift,     "rshift",     forth_rshift,      dict_lshift, 0, F2_PURE, K_RSHIFT, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_two_div,    "2/",         forth_two_div,     dict_rshift, 0, F2_PURE, K_TWO_DIV, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_two_star,   "2*",         forth_two_star,    dict_two_div, 0, F2_PURE, K_TWO_STAR, 1, COPY, 1, 0, P_FIRST
DEFWORD dict_u_less,     "u<",         forth_u_less,      dict_two_star, 0, F2_PURE, K_ULT, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_u_le,       "u<=",        forth_u_le,        dict_u_less, 0, F2_PURE, K_ULE, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_u_ge,       "u>=",        forth_u_ge,        dict_u_le, 0, F2_PURE, K_UGE, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_u_greater,  "u>",         forth_u_greater,   dict_u_ge, 0, F2_PURE, K_UGT, 2, COPY, 2, -1, P_FIRST
DEFWORD dict_state,      "state",      forth_state,       dict_u_greater
DEFWORD dict_redef_quiet, "(redef-quiet)", forth_redef_quiet, dict_state
DEFWORD dict_lbracket,   "[",          forth_left_bracket, dict_redef_quiet, F_IMMEDIATE
DEFWORD dict_rbracket,   "]",          forth_right_bracket, dict_lbracket
DEFWORD dict_literal,    "literal",    forth_literal,     dict_rbracket, F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_bracket_tick, "[']",      forth_bracket_tick, dict_literal, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_bracket_char, "[char]",   forth_bracket_char, dict_bracket_tick, F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_exit,       "exit",       forth_exit,        dict_bracket_char, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_compile_comma, "compile,", forth_compile_comma, dict_exit
DEFWORD dict_postpone,   "postpone",   forth_postpone,    dict_compile_comma, F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_to_body,    ">body",      forth_to_body,     dict_postpone
DEFWORD dict_to_in,      ">in",        forth_to_in,       dict_to_body
DEFWORD dict_source,     "source",     forth_source,      dict_to_in
DEFWORD dict_refill,     "refill",     forth_refill,      dict_source
DEFWORD dict_save_input, "save-input", forth_save_input,  dict_refill
DEFWORD dict_restore_input, "restore-input", forth_restore_input, dict_save_input
DEFWORD dict_name_end_q, "(name-end?)", forth_name_end_query, dict_restore_input
DEFWORD dict_abort,      "abort",      forth_abort,       dict_name_end_q
DEFWORD dict_quit,       "quit",       forth_quit,        dict_abort
DEFWORD dict_unused,     "unused",     forth_unused,      dict_quit
DEFWORD dict_case,       "case",       forth_case,        dict_unused,    F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_of,         "of",         forth_of,          dict_case,      F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_endof,      "endof",      forth_endof,       dict_of,        F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_endcase,    "endcase",    forth_endcase,     dict_endof,     F_IMMEDIATE+F_COMPILE_ONLY
DEFWORD dict_parse,      "parse",      forth_parse,       dict_endcase
DEFWORD dict_source_id,  "source-id",  forth_source_id,   dict_parse
DEFWORD dict_value,      "value",      forth_value,       dict_source_id
DEFWORD dict_to,         "to",         forth_to,          dict_value,     F_IMMEDIATE, F2_WAITS
DEFWORD dict_noname,     ":noname",    forth_noname,      dict_to
DEFWORD dict_question_do,"?do",        forth_question_do, dict_noname,    F_IMMEDIATE+F_COMPILE_ONLY, F2_WAITS
DEFWORD dict_words,      "words",      forth_words,       dict_question_do
DEFWORD dict_key_q,      "key?",       forth_key_q,       dict_words
DEFWORD dict_ms,         "ms",         forth_ms,          dict_key_q
DEFWORD dict_page,       "page",       forth_page,        dict_ms
DEFWORD dict_at_xy,      "at-xy",      forth_at_xy,       dict_page
DEFWORD dict_screen_w,   "screen-width",  forth_screen_w, dict_at_xy
DEFWORD dict_screen_h,   "screen-height", forth_screen_h, dict_screen_w
DEFWORD dict_ms_get,     "ms@",           forth_ms_get,    dict_screen_h
DEFWORD dict_cursor_off, "cursor-off",    forth_cursor_off, dict_ms_get
DEFWORD dict_cursor_on,  "cursor-on",     forth_cursor_on, dict_cursor_off
DEFWORD dict_include,    "include",       forth_include,   dict_cursor_on
DEFWORD dict_argc,       "argc",          forth_argc,      dict_include
DEFWORD dict_argv,       "argv",          forth_argv,      dict_argc
DEFWORD dict_arg,        "arg",           forth_arg,       dict_argv
DEFWORD dict_shift_args, "shift-args",    forth_shift_args, dict_arg
DEFWORD dict_next_arg,   "next-arg",      forth_next_arg,  dict_shift_args
DEFWORD dict_bye_code,   "bye-code",      forth_bye_code,  dict_next_arg
DEFWORD dict_write_file, "write-file",    forth_write_file, dict_bye_code
DEFWORD dict_open_file,   "open-file",    forth_open_file,   dict_write_file
DEFWORD dict_create_file, "create-file",  forth_create_file, dict_open_file
DEFWORD dict_close_file,  "close-file",   forth_close_file,  dict_create_file
DEFWORD dict_read_file,   "read-file",    forth_read_file,   dict_close_file
DEFWORD dict_getdents,    "(getdents)",   forth_getdents,    dict_read_file
DEFWORD dict_docs_path,   "(docs-path)",  forth_docs_path,   dict_getdents
DEFWORD dict_forth_path,  "(forth-path)", forth_forth_path,  dict_docs_path
DEFWORD dict_forth_path_st, "(forth-path!)", forth_forth_path_store, dict_forth_path
DEFWORD dict_docs_path_st, "(docs-path!)", forth_docs_path_store, dict_forth_path_st
DEFWORD dict_file_size,   "file-size",    forth_file_size,   dict_docs_path_st
DEFWORD dict_rename_file, "rename-file",  forth_rename_file, dict_file_size
DEFWORD dict_delete_file, "delete-file",  forth_delete_file, dict_rename_file
DEFWORD dict_reposition_file, "reposition-file", forth_reposition_file, dict_delete_file
DEFWORD dict_getenv,      "getenv",       forth_getenv,      dict_reposition_file
DEFWORD dict_entropy,     "entropy",      forth_entropy,     dict_getenv
DEFWORD dict_mmap_anon,   "(mmap-anon)",  forth_mmap_anon,   dict_entropy
DEFWORD dict_munmap,      "(munmap)",     forth_munmap,      dict_mmap_anon
DEFWORD dict_latest_at,   "(latest@)",    forth_latest_at,   dict_munmap
DEFWORD dict_dict_record, "(dict-record)", forth_dict_record, dict_latest_at
DEFWORD dict_dict_save,   "(dict-save)",  forth_dict_save,   dict_dict_record
DEFWORD dict_dict_restore,"(dict-restore)",forth_dict_restore,dict_dict_save
DEFWORD dict_session_mark,"(session-mark!)",forth_session_mark,dict_dict_restore
DEFWORD dict_session_restore,"(session-restore)",forth_session_restore,dict_session_mark
DEFWORD dict_included_ior,"(included?)",  forth_included_ior, dict_session_restore
DEFWORD dict_hook_store,  "(hook!)",      forth_hook_store,  dict_included_ior
DEFWORD dict_source_path, "(source-path)", forth_source_path, dict_hook_store
DEFWORD dict_cur_src,     "(cur-src)",    forth_cur_src,     dict_source_path
DEFWORD dict_find_meta,   "(find-meta)",  forth_find_meta,   dict_cur_src
DEFWORD dict_find_nt,     "(find-nt)",    forth_find_nt,     dict_find_meta
DEFWORD dict_version_str, "(version-str)", forth_version_str, dict_find_nt
DEFWORD dict_defer,       "defer",        forth_defer,       dict_version_str
DEFWORD dict_is,          "is",           forth_is,          dict_defer,     F_IMMEDIATE, F2_WAITS
DEFWORD dict_assign_query,"(assign?)",    forth_assign_query, dict_is
DEFWORD dict_chdir,       "chdir",        forth_chdir,       dict_assign_query
DEFWORD dict_exec_q,      "(exec?)",      forth_exec_q,      dict_chdir
DEFWORD dict_startup_dir, "(startup-dir)", forth_startup_dir, dict_exec_q
DEFWORD dict_cwd,         "(cwd)",        forth_cwd,         dict_startup_dir
DEFWORD dict_home_dir,    "(home-dir)",   forth_home_dir,    dict_cwd
DEFWORD dict_wfetch,      "w@",           forth_wfetch,      dict_home_dir, 0, 0, K_WFETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_wstore,      "w!",           forth_wstore,      dict_wfetch, 0, 0, K_WSTORE, 0, COPY, 2, -2
DEFWORD dict_lfetch,      "l@",           forth_lfetch,      dict_wstore, 0, 0, K_LFETCH, 0, COPY, 1, 0, P_FIRST
DEFWORD dict_lstore,      "l!",           forth_lstore,      dict_lfetch, 0, 0, K_LSTORE, 0, COPY, 2, -2
DEFWORD dict_ioctl,       "(ioctl)",      forth_ioctl,       dict_lstore
DEFWORD dict_mmap_dev,    "(mmap-dev)",   forth_mmap_dev,    dict_ioctl
DEFWORD dict_tty,         "(tty?)",       forth_tty,         dict_mmap_dev
DEFWORD dict_system,      "(system)",     forth_system,      dict_tty
DEFWORD dict_popen,       "(popen)",      forth_popen,       dict_system
DEFWORD dict_pclose,      "(pclose)",     forth_pclose,      dict_popen
DEFWORD dict_defer_fetch, "defer@",       forth_defer_fetch, dict_pclose
DEFWORD dict_defer_store, "defer!",       forth_defer_store, dict_defer_fetch
DEFWORD dict_fill32,      "fill32",       forth_fill32,      dict_defer_store
DEFWORD dict_dlopen,      "(dlopen)",     forth_dlopen,      dict_fill32
DEFWORD dict_dlsym,       "(dlsym)",      forth_dlsym,       dict_dlopen
DEFWORD dict_ccall,       "(ccall)",      forth_ccall,       dict_dlsym
DEFWORD dict_ccallf,      "(ccallf)",     forth_ccallf,      dict_ccall
DEFWORD dict_ccallf_f,    "(ccallf>f)",   forth_ccallf_f,    dict_ccallf
DEFWORD dict_to_f32,      ">f32",         forth_to_f32,      dict_ccallf_f
DEFWORD dict_text_attr,   "(attr!)",      forth_text_attr,   dict_to_f32
DEFWORD dict_otty,        "(otty?)",      forth_otty,        dict_text_attr
DEFWORD dict_inc_opened,  "(inc-opened?)", forth_inc_opened, dict_otty
DEFWORD dict_catch,       "catch",        forth_catch,       dict_inc_opened
DEFWORD dict_acq_fetch,   "(acq@)",       forth_acq_fetch,   dict_catch
DEFWORD dict_prot_none,   "(prot-none)",  forth_prot_none,   dict_acq_fetch
DEFWORD dict_thr_tramp,   "(thread-tramp)", forth_thread_tramp_addr, dict_prot_none
DEFWORD dict_lframe_comma, "(lframe,)",   forth_lframe_comma, dict_thr_tramp
DEFWORD dict_loading,     "(loading?)",   forth_loading,     dict_lframe_comma
DEFWORD dict_cf_open,     "(cf-open?)",   forth_cf_open,     dict_loading
DEFWORD dict_loc_add,     "(loc-add)",    forth_loc_add,     dict_cf_open
DEFWORD dict_loc_count,   "(loc-count)",  forth_loc_count,   dict_loc_add
DEFWORD dict_loc_clear,   "(loc-clear)",  forth_loc_clear,   dict_loc_count
DEFWORD dict_loc_max,     "(loc-max)",    forth_loc_max,     dict_loc_clear
DEFWORD dict_dstack_size, "(dstack-size)", forth_dstack_size, dict_loc_max
DEFWORD dict_thr_rsize,   "(thread-rsize)", forth_thread_rsize, dict_dstack_size
DEFWORD dict_guard_size,  "(guard-size)", forth_guard_size, dict_thr_rsize
DEFWORD dict_interrupted, "(interrupted)", forth_interrupted, dict_guard_size
DEFWORD dict_buffered,    "buffered",     forth_buffered,    dict_interrupted
DEFWORD dict_unbuffered,  "unbuffered",   forth_unbuffered,  dict_buffered
DEFWORD dict_flush,       "flush",        forth_flush,       dict_unbuffered
DEFWORD dict_sharp,       "#",            forth_sharp,       dict_flush
DEFWORD dict_sharp_s,     "#s",           forth_sharp_s,     dict_sharp
DEFWORD dict_optimize,    "(optimize)",   forth_optimize,    dict_sharp_s
DEFWORD dict_compile_name,"(compile-name)",forth_compile_name,dict_optimize
DEFWORD dict_code_here,   "(code-here)",  forth_code_here,   dict_compile_name
DEFWORD dict_code_comma,  "(code,)",      forth_code_comma,  dict_code_here
DEFWORD dict_regions,     "(regions)",    forth_regions,     dict_code_comma
DEFWORD dict_header_here, "(header-here)", forth_header_here, dict_regions
DEFWORD dict_throw,       "throw",        forth_throw,       dict_header_here
DEFWORD dict_cmove,       "cmove",        forth_cmove,       dict_throw
DEFWORD dict_cmove_down,  "cmove>",       forth_cmove_down,  dict_cmove
DEFWORD dict_move,        "move",         forth_move,        dict_cmove_down
DEFWORD dict_fill,        "fill",         forth_fill,        dict_move
.global dict_include
.global dict_hook_store
.global dict_find_meta
.global dict_version_str
.global dict_is
.global dict_assign_query
.global dict_startup_dir
.global dict_cwd
.global dict_home_dir
.global dict_lstore
.global dict_mmap_dev
.global dict_system
.global dict_fill32
.global dict_ccall
.global dict_text_attr
.global dict_otty
.global dict_inc_opened
.global dict_catch
.global dict_fill

// ---------- Data Stack Memory ----------
// Layout (grows downward):
//   guard_page_underflow  GUARD_SIZE bytes — mprotect PROT_NONE at startup
//   data_stack_top (sp0)  a multiple of GUARD_SIZE
//   data_stack            DATA_STACK_SIZE bytes
//   data_stack_bottom     a multiple of GUARD_SIZE
//   guard_page_overflow   GUARD_SIZE bytes — mprotect PROT_NONE at startup
.bss
// The chains FIND walks (name_chain): the newest header of each, or 0.
.align 4
chain_heads:
    .space CHAINS*CELL

// Scratch buffer for BASICFORTH_PATH/filename concatenation
.align 3
incl_path_buf:
    .space 512

// NUL-terminated scratch path for chdir (the syscall needs a C string).
.align 3
chdir_buf:
    .space ABS_PATH_MAX

// NUL-terminated scratch path for (exec?). Its own buffer, not chdir's: a PATH
// walk probes many candidates and must not disturb an unrelated pending path.
.align 3
access_buf:
    .space ABS_PATH_MAX

// Static buffer for (cwd)/pwd getcwd results.
.align 3
cwd_buf:
    .space ABS_PATH_MAX

// Source table (see SEE source-metadata). Parallel arrays indexed by slot = id-1.
.align 3
abs_path_buf:                       // scratch for getcwd()+'/'+path absolutization
    .space ABS_PATH_MAX
sys_cmd_buf:                        // NUL-terminated command for (system)
    .space SYS_CMD_MAX
found_entry:                        // header matched by the last successful FIND
    .space 8
tois_mode:                          // 0 = to, 1 = is (selects the type check)
    .space 8
tois_name:                          // TO/IS target name, for the type error
    .space 8
tois_name_len:
    .space 8
.global src_table_lens
src_table_lens:                     // length of each registered path (u64)
    .space SRC_TABLE_MAX * 8
.global src_table_paths
src_table_paths:                    // registered absolute path strings (SRC_PATH_MAX each)
    .space SRC_TABLE_MAX * SRC_PATH_MAX

.balign GUARD_SIZE
.global guard_page_overflow
guard_page_overflow:
    .space GUARD_SIZE
.global data_stack_bottom
data_stack_bottom:
    .space DATA_STACK_SIZE
.global data_stack_top
data_stack_top:
.global guard_page_underflow
guard_page_underflow:
    .space GUARD_SIZE

// ---------- Compiler state ----------
// Everything the compiler holds in memory while a definition is open, in one
// block, so that compiler_state_save and compiler_state_restore can set it
// aside while another definition is compiled inside this one. Nothing calls them
// yet. All of it belongs to the REPL thread, the only one that compiles, so none
// of it is TLS.
//
// What is NOT here, and what nesting a definition has to handle itself:
//
//   X22 LATEST    the open header is LATEST with F_HIDDEN set. build_header
//                 refuses while one is open, `;` clears HIDDEN on LATEST, and
//                 drop_partial_header unlinks one hidden header, not two.
//   X21 code ptr  code is laid down here; the inner code lands in the middle
//                 of the outer, which has to jump over it.
//   X19 DSP       open control flow (address and tag pairs) is on the data
//                 stack, between DSP and colon_dsp. It can stay there: a new
//                 colon_dsp below it hides it from the inner definition.
//   the anchor    dict_anchor is the global fault anchor, not a snapshot of this
//                 definition. `;`, every prompt and (dict-restore) move it
//                 forward, so an inner `;` leaves it inside the outer definition
//                 until it is restored. dict_open is the snapshot.
//   strings       string_here: the inner definition's text follows the outer's.
//   data          data_here: so does its data, if it is a data word.
//   headers       header_here: so does its header.
//   source spans  cur_source_id and cur_line_off say where the input is, not
//                 what is open, and are stamped into the header as it is built.
//                 src_finalize fills in Len at the end of the line, and stops
//                 at the first header that already has one.
//   a load        incl_entry_latest and incl_entry_state say what was open when
//                 the file began; forth_included keeps them in its frame.
//   an error      il_sp, the CATCH frames and err_pfx/err_token belong to the
//                 line being interpreted. Every abort path resets this block
//                 for one definition, the outermost.
//   core.fs       the capture log's (pend), (cap-latest) and (cap-used) follow a
//                 typed group of lines, however many definitions are in it.
//   the frame     a definition's locals are released by code `;` and EXIT lay
//                 down from locals_count; the inner one starts from 0.
.balign 8
.global compiler_state
compiler_state:
.global state
state:                              // 0 = interpret, non-zero = compile
    .space 8
.global colon_code_len_addr
colon_code_len_addr:                // the newest header's CodeLen field: `;` fills
    .space 8                        //   it in, RECURSE and (does>) start from it
.global colon_dsp
colon_dsp:                          // DSP at `:`, for the control-flow balance check
    .space 8
.global dict_anchor
dict_anchor:                        // the fault anchor: where to go back to when a
    .space DICT_RECORD              //   definition is abandoned (dict_save)
.global dict_open
dict_open:                          // where the newest header was started, for
    .space DICT_RECORD              //   drop_partial_header
.global do_depth
do_depth:                           // DO nesting depth (for LEAVE validation)
    .space 8
.global leave_count
leave_count:                        // number of pending LEAVE patch addresses
    .space 8
.global locals_count
locals_count:                       // locals this definition has declared
    .space 8
.global locals_names
locals_names:                       // their names
    .space LOCALS_MAX * LOCAL_ENTRY
.global leave_stack
leave_stack:                        // patch addresses of the pending LEAVEs;
    .space MAX_LEAVES * 8           //   LEAVE refuses one more than fits
// For tail calls (compile_return). TAIL_RESET clears all but the sites, and
// counts on the order.
.global tail_end
tail_end:                           // the code pointer just after a call that may become a
    .space 8                        //   jump; 0 when there is none
tail_target:                        // what that call calls
    .space 8
.global tail_join
tail_join:                          // the code pointer where a branch last landed
    .space 8
.global tail_unloops
tail_unloops:                       // UNLOOPs since the last way out
    .space 8
.global tail_unclean
tail_unclean:                       // true: this definition, or a word it calls,
    .space 8                        //   may touch a return address not its own.
                                    //   2: only in what is before its does>
.equ UNCLEAN_RS, 3                  //   3: it has words that work on the return stack, and
                                    //      none so far but for what it has put there itself
.global tail_by_hand
tail_by_hand:                       // true: `,` `c,` or `allot` ran in it
    .space 8
.global tail_self_count
tail_self_count:                    // `recurse exit`s waiting for `;`...
    .space 8
.global tail_restores
tail_restores:                      // how many LDP X29, X30 the definition has
    .space 8                        //   (tail_no_frame)
.global tail_self_sites
tail_self_sites:                    // ...each its call and its return
    .space MAX_SELF_EXITS * 16
// What it has on the return stack (rs_count). TAIL_RESET clears the first three cells, and
// others count on their order.
rs_note:                            // all of this in 32 bits, with RS_DEAD
rs_slots:                           // how many slots of 16 bytes
    .space 2
rs_unloops:                         // UNLOOPs since the innermost DO, on the way here
    .space 1
    .space 5
rs_lost:                            // true: paths have met that do not agree on it, or it went
    .space 8                        //   past RS_MAX
rs_locals:                          // true: the definition has locals, in a frame or not
    .space 8
rs_dest:                            // the note in the tag that cf_check_tag saw last
    .space 8
rs_floors:                          // rs_slots behind each DO that is open
    .space RS_LOOPS * 8
// What is waiting to be compiled (wait_push). TAIL_RESET forgets it, and counts
// on the order of these ten. All of it from here to wait_state_end is what whole_keep keeps.
wait_state:
.global wait_count
wait_count:                         // how many items
    .space 8
.global wait_direct
wait_direct:                        // true: the interpreter itself is running a
    .space 8                        //   word with F2_WAITS, so it may leave some
.global wait_taken
wait_taken:                         // how many items that were on the stack in front of
    .space 8                        //   them are in the queue, or gone (wait_pull)
.global wait_compare
wait_compare:                       // the K_ code of the comparison that waits, or 0
    .space 8
lay_cell_at:                        // the last instruction that has to do with a stack
    .space 8                        //   cell, or 0 (lay_cell)
lay_result_at:                      // the end of the last one that worked out an item, and
    .space 8                        //   did nothing else (lay_result)...
lay_result_reg:                     // ...and the register that is in
    .space 8
lay_keep:                           // the registers that are still wanted when all is written
    .space 8                        //   out, a bit each (compile_test, compile_do)
lay_bias:                           // how many cells X19 has moved down while they are
    .space 8                        //   written out
wait_need:                          // how many items the comparison has to probe for, or 0
    .space 8
.global depth_known
depth_known:                        // how many items are known to be on the stack
    .space 8                        //   (depth_step)...
.global depth_at
depth_at:                           // ...where the code pointer is this, and only
    .space 8                        //   there. 0: nowhere
.global wait_held
wait_held:                          // how many items >R has taken and R> has not. They end
    .space 8                        //   where wait_items begins, the last one first
    .space (MAX_HELD + CARRY_LOCALS) * 16
.global wait_items
wait_items:                         // each its value and its type, oldest first
    .space (MAX_WAITING + 4) * 16   //   and room for what one word adds or pulls
// The body of the loop that is open, if it is one block so far (carry_loop). Some of these are
// used in pairs, in this order.
lay_local_at:                       // the last instruction that stores a local, or loads one in
    .space 8                        //   front of a loop, or 0. Good as long as depth_known is
wait_state_end:
.equ WAIT_STATE_SIZE, wait_state_end - wait_state
carry_on:                           // 0, or CARRY_NOTE or CARRY_LAY. wait_forget clears these
    .space 8                        //   four
carry_locals:                       // how many of what wait_held counts are locals
    .space 8
carry_to:                           // if what is noted next is a `to` for one of those, where in
    .space 8                        //   carry_local_homes its register is. Else 0
carry_addrs:                        // how many of the addresses in carry_addr_list are in
    .space 8                        //   registers. wait_forget clears this and the next too
carry_addr_mask:                    // the registers, a bit each
    .space 8
carry_head:                         // where the body begins
    .space 8
carry_at:                           // the code pointer behind the last thing noted
    .space 8
carry_sure:                         // how many items are known to be there before the loop
    .space 8                        //   does anything that can be seen
carry_under:                        // ...and before DO
    .space 8
carry_seen:                         // true: it has done something that can
    .space 8
carry_reads:                        // bit n set: the body reads cell n
    .space 8
carry_changed:                      // bit n set: it leaves another item there
    .space 8
carry_homes:                        // the register of cell n between two rounds, or 0
    .space MAX_WAITING + 8
carry_local_homes:                  // the register of each local between two rounds, or 0
    .space CARRY_LOCALS
carry_rs:                           // rs_note at the head of the loop
    .space 8
carry_begins:                       // how many items are in the queue at the head...
    .space 8
carry_load:                         // ...and bit n set: cell n is loaded for that
    .space 8
// The locals of that loop (carry_choose)
carry_total:                        // how many the body uses...
    .space 8
carry_want:                         // ...and how many of them are to be in registers
    .space 8
carry_first:                        // bit n set: local n is read before it is changed
    .space 8
carry_set:                          // bit n set: it is changed
    .space 8
carry_number:                       // which local each of them is
    .space LOCALS_MAX
carry_uses:                         // how often it is used
    .space LOCALS_MAX
// The addresses that its body makes (carry_address), those that take most instructions first
carry_addr_total:                   // how many
    .space 8
carry_addr_want:                    // how many of them are to be in registers...
    .space 8
carry_addr_tried:                   // ...and true: that is decided (.Lcl_addresses)
    .space 8
carry_only:                         // true: the loop has nothing else to carry
    .space 8
carry_step:                         // true: it ends in +LOOP
    .space 8
carry_addr_list:
    .space CARRY_ADDR_LIST * 8
carry_addr_uses:                    // how many instructions each takes in a round, but one
    .space CARRY_ADDR_LIST          //   that uses it
carry_addr_regs:                    // the register of each that is in one
    .space CARRY_ADDR_LIST
carry_count:                        // how many things are noted
    .space 8
carry_items:                        // a primitive's xt and its header, or an item that
    .space CARRY_MAX * 16           //   joined the queue: its value and its type
// In front of {: , for a definition that may need no frame (whole_end). The first six are used
// in pairs, in this order.
whole_args:                         // how many arguments it has...
    .space 8
whole_total:                        // ...and how many locals in all
    .space 8
whole_head:                         // the code pointer
    .space 8
whole_cell_at:                      // where the last instruction is that had to do with a stack
    .space 8                        //   cell, or else the last of all
whole_code:                         // what is there, and the last of all
    .space 8
whole_state:                        // and the state of what waited there
    .space WAIT_STATE_SIZE
// What the definition is made of so far, for `;` to keep if it is short (body_ref).
// TAIL_RESET forgets it. These five are used in this order.
.global body_kind
body_kind:                          // BODY_DOES if it is of the code after a does>,
    .space 8                        //   else 0: of all of it
.global body_count
body_count:                         // how many items, or -1: it is not to be kept
    .space 8
.global body_at
body_at:                            // the code pointer behind the last of them
    .space 8
.global body_kinds
body_kinds:                         // bit n set: item n is a number, not a header
    .space 8
.global body_items
body_items:
    .space INLINE_MAX * CELL
.global compiler_state_end
compiler_state_end:
.equ COMPILER_STATE_SIZE, compiler_state_end - compiler_state

// ---------- Per-thread variables (TLS) ----------
// These three must read differently in each thread, so they live in thread-local
// storage rather than .data: the linker assigns each an offset and TLS_ADDR
// forms the address as TPIDR_EL0 + offset. No lock, no lookup — and glibc
// allocates every thread's copy inside pthread_create, initialized from the
// image below. A new thread therefore starts life with BASE decimal and no live
// CATCH frame, which is exactly right; its sp0 is filled in by the thread
// trampoline.
.section .tdata,"awT",%progbits
.align 3
.global base
base:                               // NUMBER base (default decimal)
    .quad 10
.global sp0
sp0:                                // This thread's initial DSP (for .S / depth)
    .quad 0
.global handler
handler:                            // Innermost CATCH frame on this thread's
    .quad 0                         //   return stack (0 = none)
.global is_repl
is_repl:                            // 1 on the REPL thread, 0 in a worker. The
    .quad 0                         //   .tdata image gives workers 0 for free;
                                    //   main.s sets its own copy to 1.
.global thread_ctx
thread_ctx:                         // This worker's context block (0 on the REPL
    .quad 0                         //   thread). Holds ctx across the Forth call,
                                    //   where no scratch register survives.
.global thread_csp
thread_csp:                         // The C stack pointer to return on. Kept in
    .quad 0                         //   TLS, NOT in the context block: the
                                    //   worker's data stack grows down toward
                                    //   its context, so an overflow there would
                                    //   otherwise rewrite our way back to glibc.
.global seed
seed:                               // splitmix64 state for THIS thread. Shared,
    .quad 0                         //   it was both wrong and slow: two threads
                                    //   read-modify-write one cell, so they draw
                                    //   from one interleaved stream (measured:
                                    //   1707 of 2000 values common to both) and
                                    //   lose updates, and the contended line ran
                                    //   4 threads 4x slower than 1.
                                    //
                                    //   The image here is a CONSTANT, so a
                                    //   worker starting from it would replay the
                                    //   REPL's sequence exactly -- independent
                                    //   but identical, which looks correct and
                                    //   is not. The trampoline therefore seeds
                                    //   every worker; 0 here means "nobody has
                                    //   seeded me yet", which only the REPL
                                    //   thread ever sees, and core.fs's
                                    //   (reseed) fixes that before first use.

// ---------- Variables ----------
.data
.align 3
.global source_addr
source_addr:                        // PARSE-WORD: pointer to input buffer
    .quad 0
.global source_len
source_len:                         // PARSE-WORD: total length of input
    .quad 0
.global to_in
to_in:                              // PARSE-WORD: current parse offset
    .quad 0
name_end:                           // PARSE-WORD: where the last name ended, an
    .quad 0                         //   address, so it is of one buffer only
.global optimize
optimize:                           // may compile_word choose anything but a call?
    .quad -1                        //   (optimize) in Forth; main.s clears it when
                                    //   BASICFORTH_OPTIMIZE is 0
redef_quiet:                        // one-shot: skip the next "redefined" warning
    .quad 0                         // (set by :e, whose whole job is redefinition)
// Ctrl-C. Set by the signal handler (platform_linux.s), answered here.
.global break_pending
break_pending:                      // arrived somewhere that could not stop
    .quad 0
.global break_hold
break_hold:                         // non-zero: do not stop here, set pending
    .quad 0
.global break_force
break_force:                        // second press in quick succession: the
    .quad 0                         //   program's own CATCH is bypassed
.global break_warned
break_warned:                       // "still busy" has been said once
    .quad 0
.global at_prompt
at_prompt:                          // the REPL itself is running, not a program
    .quad 0
.global prompt_broken
prompt_broken:                      // the line being typed was given up
    .quad 0
.global incl_opened
incl_opened:                        // set to 1 by forth_included when it opens a file
    .quad 0                         //   (lets main.s warn when core.fs is truly missing)
assign_flag:                        // one-shot: a direct (interpret-mode) TO/IS ran
    .quad 0                         //   this line. Read+cleared by (assign?).
.global session_hooks
session_hooks:                      // [0]=session-seed [1]=capture-line [2]=capture-reset
    .quad 0                         //   [3]=line-editor (edit-line)
    .quad 0                         //   [4]=refill-line [5]=capture-refill
    .quad 0                         //   xts; 0 = not registered. Set by (hook!).
    .quad 0
    .quad 0
    .quad 0
.global session_mark
session_mark:                       // session restore point, a dictionary record.
    .space DICT_RECORD              //   LATEST 0 = unset
.global string_here, data_here, header_here
string_here:                        // where the next compiled string goes
    .quad 0
data_here:                          // HERE: where the next data goes.
    .quad 0                         //   Where the next code goes is X21
header_here:                        // where the next header goes
    .quad 0
// The region table: where each region starts and where it ends. regions_init fills
// it in, and what asks about a region asks here: no other file names one. They are
// cells so that a test can set a lower limit instead of filling a region. No
// rollback puts a limit back. (regions) says where the table is, and tests go by
// the order.
.global code_base, code_limit, string_base, string_limit, data_base, data_limit
.global header_base, header_limit
code_base:                          // machine code
    .quad 0
code_limit:
    .quad 0
string_base:                        // the text of strings in definitions
    .quad 0
string_limit:
    .quad 0
data_base:                          // HERE's region: data
    .quad 0
data_limit:
    .quad 0
header_base:                        // the headers of words
    .quad 0
header_limit:
    .quad 0
dict_chains:                        // where the chains that FIND walks start (name_chain)
    .quad 0
.global rp0
rp0:                                // Return stack pointer at repl_loop entry
    .quad 0
.global err_pfx_addr
err_pfx_addr:                       // Wording for the current line error; the
    .quad 0                         //   reporter prints it, then err_token
.global err_pfx_len
err_pfx_len:
    .quad 0
.global il_sp
il_sp:                              // SP at interpret_line entry (for cf longjmp)
    .quad 0
.global in_load
in_load:                            // 1 while forth_included is running a file
    .space 8
.global boot_load
boot_load:                          // 1 while main.s loads core.fs at startup:
    .space 8                        //   no redefinition warning, and no scan.
redef_buf:                          // one load-time "redefined" line: two clamped
    .space 2*REDEF_FILE_MAX + 128   //   file names, a name, a number, the wording
redef_seen:                         // keys of the notes already printed this
    .space 8*REDEF_SEEN_MAX         //   session (0 = empty), a ring once full
redef_seen_n:
    .space 8
err_name_buf:                       // A name copied out of a header that is
    .space 32                       //   about to be reclaimed (F_LENMASK = 31)
.global err_token_addr
err_token_addr:                     // Address of last error token (set by interpret_line)
    .quad 0
.global err_token_len
err_token_len:                      // Length of last error token
    .quad 0
.global file_name_addr
file_name_addr:                     // Filename for INCLUDED error reporting
    .quad 0
.global file_name_len
file_name_len:
    .quad 0
.global cur_source_id
cur_source_id:                      // source-id being compiled from (0 = REPL/no file)
    .quad 0
.global cur_line_off
cur_line_off:                       // byte offset of the current line within cur source file
    .quad 0
// What was already open when the current include started, so its EOF check can
// tell a definition THIS file left open from one it merely inherited (a load
// can begin inside a definition: `: foo [ include lib.fs ] ... ;`). Saved and
// restored around nested includes, like the two above.
incl_entry_latest:                  // LATEST on entry to forth_included
    .quad 0
incl_entry_state:                   // STATE on entry to forth_included
    .quad 0
.global incl_resolved_addr
incl_resolved_addr:                 // resolved path that actually opened the current file
    .quad 0
.global incl_resolved_len
incl_resolved_len:
    .quad 0
.global src_table_count
src_table_count:                    // number of registered source files (id = index + 1)
    .quad 0
.global file_line_num
file_line_num:                      // Line number for INCLUDED error reporting
    .quad 0
// The line walk (see take_line): the buffer being interpreted line by line.
.global walk_base
walk_base:                          // its address; 0 = no buffer is being walked
    .quad 0
.global walk_size
walk_size:                          // its length
    .quad 0
.global walk_next
walk_next:                          // offset of the first line not yet handed out
    .quad 0
.global term_reads
term_reads:                         // how many times REFILL has read the terminal
    .quad 0                         //   or a pipe; THROW compares it
.global input_lines
input_lines:                        // how many lines the terminal or a pipe has
    .quad 0                         //   handed out; RESTORE-INPUT compares it
.global hld
hld:                                // Current HOLD pointer for pictured numeric output
    .quad 0
.global source_id
source_id:                          // Input source identifier (0=keyboard, -1=EVALUATE)
    .quad 0
.equ PAD_SIZE, 136                  // a double in binary (128 digits) + sign + padding;
                                    // `<#` and `#>` in core.fs carry the same number
.global pad
pad:
    .space PAD_SIZE

// Nothing here needs an executable stack. The linker asks for one unless every
// object file says so.
.section .note.GNU-stack,"",%progbits
