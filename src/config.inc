/*
 * config.inc -- tunable sizes, shared by both architectures.
 *
 * Included by core.s and main.s on both architectures. C-style comments
 * because this file is read by two assemblers whose line-comment characters
 * differ (`#` on x86, `//` on ARM64); a slash-star comment is accepted by both.
 *
 * Change a value here and both architectures pick it up. The Makefiles list
 * this file as a dependency of core.o and main.o, so editing it forces a
 * rebuild -- a size that changed without one would be far worse than no
 * sharing at all, because the guard pages and the stack they fence would
 * disagree.
 *
 * Sizes are BYTES. A cell is 8 bytes, so divide by 8 for the cell count.
 *
 * These bound different things and are not interchangeable:
 *
 *   DATA_STACK_SIZE    how much a single expression can hold, and how deep
 *                      recursion can go when each level leaves items behind.
 *   THREAD_RSTACK_SIZE how deep a worker can recurse. A level takes the return
 *                      address and the frame of a word with locals, a cell for
 *                      each: nine cells with eight locals on x86-64, ten on
 *                      ARM64, where the stack pointer moves by two at a time.
 *
 * Both are fenced by PROT_NONE guard pages, so overflowing either is a clean
 * reported error rather than corruption -- but it IS an error, and the size is
 * what decides when a legitimate program hits it.
 *
 * In .bss these cost address space, not memory: the kernel commits pages on
 * first touch, so a stack that is never deep is never resident.
 */

.equ CELL,              8       /* 64-bit cells, both architectures */

/* --- per thread, REPL and worker alike ----------------------------------- */
/*
 * ONE constant each, not one per thread kind. What a computation can hold, and
 * how deep it can recurse, must not depend on which thread happens to run it --
 * so there is deliberately no way to express a REPL/worker difference here.
 *
 * That is not tidiness. Until 2026-08-11 the two data stacks WERE separate
 * numbers in separate files (4096 in the assembler, 8192 in threads.fs) and had
 * silently drifted to different values, with nothing explaining why the thread
 * you actually type at got the smaller one. Two constants that are supposed to
 * stay equal is the arrangement that produced that; one makes it unrepresentable.
 */
.equ GUARD_SIZE,        0x10000 /* 64 KB: a guard, and what both ends of one
                                   are a multiple of. The kernel protects whole
                                   pages and refuses an address that does not
                                   start one. A page is 4 KB on x86-64, and
                                   4, 16 or 64 KB on ARM64, as the kernel was
                                   built: a Raspberry Pi 5 has 16. */
.equ DATA_STACK_SIZE,   0x10000 /* 8192 cells. There is a guard at each end, so
                                   it is a multiple of GUARD_SIZE. */

/* --- workers only -------------------------------------------------------- */

.equ THREAD_RSTACK_SIZE, 0x20000 /* 128 KB, a multiple of GUARD_SIZE too.
                                   The one size with no counterpart: the REPL's
                                   return stack is the process stack (~8 MB),
                                   handed to it by the kernel, so there is
                                   nothing here to unify it with. The
                                   frames of locals are on it too. */

.if (DATA_STACK_SIZE % GUARD_SIZE) || (THREAD_RSTACK_SIZE % GUARD_SIZE)
.error "a stack must be a multiple of GUARD_SIZE, or its guards cannot be set"
.endif

/* --- signals ------------------------------------------------------------- */

.equ ALT_STACK_SIZE,    32768   /* What the fault handler runs on, because the
                                   stack it interrupts may be the full one. The
                                   kernel puts every register there first, which
                                   is up to about 12 KB with the largest vector
                                   units. The REPL's is in platform_linux.s, a
                                   worker's is part of its C stack
                                   (forth_thread_tramp). */

/* --- regions ------------------------------------------------------------- */
/*
 * What a program is compiled into. regions.s reserves them, and nothing else
 * names one: the region table in core.s says where each starts and ends.
 */
.equ REGION_ALIGN,      0x10000 /* 64 KB, the largest page ARM64 Linux has */
.equ CODE_SPACE_SIZE,   0x4000000 /* 64 MB: machine code. ARM64 allows no more
                                   (regions.s) */
.equ STRING_SPACE_SIZE, 0x400000 /* 4 MB: the text of strings in definitions */
.equ HEADER_SPACE_SIZE, 0x1000000 /* 16 MB: the headers of words */
.equ DATA_SPACE_SIZE,   0x4000000 /* 64 MB: what HERE , and ALLOT work on */

/* --- the dictionary ------------------------------------------------------ */

.equ CHAINS,            256     /* FIND looks through one of this many chains of
                                   headers, and the name says which. A power of
                                   two. */

/* --- the compiler -------------------------------------------------------- */

.equ MAX_DEFINITION,    0x100000 /* The most code one definition may have. A
                                   conditional branch on ARM64 reaches 1 MB.
                                   x86-64 has no such limit and keeps to the
                                   same one, so that both take the same
                                   programs. */

.equ INLINE_MAX,        8       /* A colon word made of no more than this many
                                   numbers and words is compiled in place of
                                   a call to it. 16 is the most that can be
                                   kept (BODY_NUMBERS in core.s). */

/* The REPL's stacks are reserved in .bss by core.s; a worker's are carved from
 * the single allocate block in threads.fs. Different mechanisms, same numbers:
 * threads.fs repeats none of them, reading each back through the
 * (dstack-size) / (thread-rsize) / (guard-size) primitives, so the Forth side
 * and the assembler side cannot disagree about how big a stack is or where to
 * fence it. */
