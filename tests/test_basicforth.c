/*
 * BasicForth — Unit Test Harness
 * Copyright (C) 2026 Brandon Blodget
 * SPDX-License-Identifier: GPL-2.0-only
 *
 * Tests core assembly primitives by calling them directly from C.
 * Links against core.o and a per-architecture test_helper.s that
 * bridges C calling conventions to the engine register (DSP).
 *
 * Here the data stack is all in memory, and DSP points to the top item. On ARM64
 * the engine has the top item in a register: call_primitive converts both ways.
 *
 * Build: gcc -o test_basicforth test_basicforth.c test_helper_<arch>.s core.o
 * Run:   ./test_basicforth
 */

#include <stdio.h>
#include <stdarg.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>

/* --- Assembly interface --- */

extern void call_primitive(void *fn, int64_t *dsp_in, int64_t **dsp_out);

/* Core primitives */
extern void forth_dup(void);
extern void forth_drop(void);
extern void forth_swap(void);
extern void forth_over(void);
extern void forth_add(void);
extern void forth_sub(void);
extern void forth_negate(void);
extern void forth_number(void);
extern void forth_fetch(void);
extern void forth_store(void);
extern void forth_plus_store(void);
extern void forth_two_store(void);
extern void forth_two_fetch(void);
extern void forth_cfetch(void);
extern void forth_cstore(void);
extern void forth_cmove(void);
extern void forth_cmove_down(void);
extern void forth_move(void);
extern void forth_fill(void);
extern void forth_emit(void);
extern void forth_key(void);
extern void forth_accept(void);
extern void forth_find(void);
extern void forth_parse_word(void);
extern void forth_execute(void);
extern void forth_mul(void);
extern void forth_divmod(void);
extern void forth_m_star(void);
extern void forth_sm_rem(void);
extern void forth_fm_mod(void);
extern void forth_um_divmod(void);
extern void forth_one_plus(void);
extern void forth_one_minus(void);
extern void forth_abs(void);
extern void forth_min(void);
extern void forth_max(void);
extern void forth_equal(void);
extern void forth_not_equal(void);
extern void forth_less(void);
extern void forth_greater(void);
extern void forth_le(void);
extern void forth_ge(void);
extern void forth_u_less(void);
extern void forth_u_le(void);
extern void forth_u_ge(void);
extern void forth_u_greater(void);
extern void forth_two_star(void);
extern void forth_cells(void);
extern void forth_cell_plus(void);
extern void forth_zero_equal(void);
extern void forth_zero_not_equal(void);
extern void forth_zero_less(void);
extern void forth_zero_greater(void);
extern void forth_and(void);
extern void forth_or(void);
extern void forth_xor(void);
extern void forth_invert(void);
extern void forth_rot(void);
extern void forth_nip(void);
extern void forth_tuck(void);
extern void forth_two_dup(void);
extern void forth_two_drop(void);
extern void forth_depth(void);
extern void forth_question_dup(void);
extern void forth_to_r(void);
extern void forth_r_from(void);
extern void forth_r_fetch(void);
extern void forth_paren(void);
extern void forth_backslash(void);
extern void forth_evaluate(void);

/* Return stack test wrappers (defined in test_helper) */
extern void test_to_r_r_from(void);
extern void test_to_r_r_fetch_r_from(void);

/* Engine init (defined in test_helper) */
extern void init_engine(int64_t latest_val);

/* Data stack and dictionary (defined in core.s) */
extern char data_stack_top;
extern int64_t code_base, code_limit;
extern void regions_init(void);
extern char dict_include;
/* base and sp0 live in thread-local storage (see the TLS block in core.s), so
   they must be declared __thread here or the link fails on a TLS/non-TLS
   symbol mismatch. The test harness is single-threaded, so it simply sees the
   main thread's copy. */
extern __thread int64_t base;
extern int64_t source_addr;
extern int64_t source_len;
extern int64_t to_in;
extern __thread int64_t sp0;
extern int64_t error_flag;

/* --- Test framework --- */

static int passed = 0;
static int failed = 0;

static void pass(const char *name)
{
    printf("  \033[32mPASS\033[0m  %s\n", name);
    passed++;
}

static void fail(const char *name, const char *fmt, ...)
{
    printf("  \033[31mFAIL\033[0m  %s — ", name);
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    putchar('\n');
    failed++;
}

static void section(const char *name)
{
    printf("\n--- %s ---\n", name);
}

/* --- Stack helpers --- */

/*
 * Pure memory data stack model:
 *   DSP points to the top item on stack (grows downward from data_stack_top).
 *   Stack depth = (stack_top() - dsp).
 *   An empty stack has DSP = stack_top() (depth 0).
 *
 * Items are listed bottom-to-top: setup_2(a, b) places a below b.
 *   [DSP+8] = a (bottom), [DSP] = b (top)
 */

static int64_t *stack_top(void)
{
    return (int64_t *)&data_stack_top;
}

static int stack_depth(int64_t *dsp)
{
    return (int)(stack_top() - dsp);
}

/* Empty stack (depth 0): DSP = stack_top */
static int64_t *setup_0(void)
{
    return stack_top();
}

/* 1 item: [DSP] = a */
static int64_t *setup_1(int64_t a)
{
    int64_t *sp = stack_top();
    *(--sp) = a;
    return sp;
}

/* 2 items: [DSP+8] = a (bottom), [DSP] = b (top) */
static int64_t *setup_2(int64_t a, int64_t b)
{
    int64_t *sp = stack_top();
    *(--sp) = a;
    *(--sp) = b;
    return sp;
}

/* 3 items: a (bottom), b (middle), c (top) */
static int64_t *setup_3(int64_t a, int64_t b, int64_t c)
{
    int64_t *sp = stack_top();
    *(--sp) = a;
    *(--sp) = b;
    *(--sp) = c;
    return sp;
}

/* --- Primitive tests --- */

static void test_dup(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(forth_dup, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 42 && dsp_out[1] == 42)
        pass("DUP ( 42 -- 42 42 )");
    else
        fail("DUP ( 42 -- 42 42 )",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

static void test_drop(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_drop, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 10)
        pass("DROP ( 10 20 -- 10 )");
    else
        fail("DROP ( 10 20 -- 10 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_swap(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_swap, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 10 && dsp_out[1] == 20)
        pass("SWAP ( 10 20 -- 20 10 )");
    else
        fail("SWAP ( 10 20 -- 20 10 )",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

static void test_over(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_over, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 3 && dsp_out[0] == 10
        && dsp_out[1] == 20 && dsp_out[2] == 10)
        pass("OVER ( 10 20 -- 10 20 10 )");
    else
        fail("OVER ( 10 20 -- 10 20 10 )",
             "[0]=%ld [1]=%ld [2]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out) >= 3 ? dsp_out[2] : -1,
             stack_depth(dsp_out));
}

static void test_add(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_add, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 30)
        pass("+ ( 10 20 -- 30 )");
    else
        fail("+ ( 10 20 -- 30 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_add_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, -3);
    call_primitive(forth_add, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 7)
        pass("+ ( 10 -3 -- 7 )");
    else
        fail("+ ( 10 -3 -- 7 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_sub(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 3);
    call_primitive(forth_sub, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 7)
        pass("- ( 10 3 -- 7 )");
    else
        fail("- ( 10 3 -- 7 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_negate(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(forth_negate, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -42)
        pass("NEGATE ( 42 -- -42 )");
    else
        fail("NEGATE ( 42 -- -42 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_negate_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(-7);
    call_primitive(forth_negate, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 7)
        pass("NEGATE ( -7 -- 7 )");
    else
        fail("NEGATE ( -7 -- 7 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_mul(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(6, 7);
    call_primitive(forth_mul, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 42)
        pass("* ( 6 7 -- 42 )");
    else
        fail("* ( 6 7 -- 42 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_mul_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(-3, 4);
    call_primitive(forth_mul, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -12)
        pass("* ( -3 4 -- -12 )");
    else
        fail("* ( -3 4 -- -12 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_divmod(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(17, 5);
    call_primitive(forth_divmod, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[1] == 2 && dsp_out[0] == 3)
        pass("/MOD ( 17 5 -- 2 3 )");
    else
        fail("/MOD ( 17 5 -- 2 3 )",
             "rem=%ld quot=%ld depth=%d",
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             dsp_out[0], stack_depth(dsp_out));
}

static void test_divmod_exact(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(20, 4);
    call_primitive(forth_divmod, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[1] == 0 && dsp_out[0] == 5)
        pass("/MOD ( 20 4 -- 0 5 )");
    else
        fail("/MOD ( 20 4 -- 0 5 )",
             "rem=%ld quot=%ld depth=%d",
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             dsp_out[0], stack_depth(dsp_out));
}

static void test_divmod_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(-7, 2);
    call_primitive(forth_divmod, dsp_in, &dsp_out);

    /* C/asm truncated division: -7/2 = -3 rem -1 */
    if (stack_depth(dsp_out) == 2 && dsp_out[1] == -1 && dsp_out[0] == -3)
        pass("/MOD ( -7 2 -- -1 -3 )");
    else
        fail("/MOD ( -7 2 -- -1 -3 )",
             "rem=%ld quot=%ld depth=%d",
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             dsp_out[0], stack_depth(dsp_out));
}

static void test_divmod_overflow(void)
{
    int64_t *dsp_in, *dsp_out;
    int64_t int64_min = (int64_t)0x8000000000000000LL;

    dsp_in = setup_2(int64_min, -1);
    call_primitive(forth_divmod, dsp_in, &dsp_out);

    /* INT64_MIN / -1 overflows; we return 0 INT64_MIN (matches ARM64 SDIV) */
    if (stack_depth(dsp_out) == 2 && dsp_out[1] == 0 && dsp_out[0] == int64_min)
        pass("/MOD ( INT64_MIN -1 -- 0 INT64_MIN )");
    else
        fail("/MOD ( INT64_MIN -1 -- 0 INT64_MIN )",
             "rem=%ld quot=%ld depth=%d",
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             dsp_out[0], stack_depth(dsp_out));
}

static void test_divmod_by_zero(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 0);
    call_primitive(forth_divmod, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[1] == 0 && dsp_out[0] == 0)
        pass("/MOD ( 10 0 -- 0 0 )");
    else
        fail("/MOD ( 10 0 -- 0 0 )",
             "rem=%ld quot=%ld depth=%d",
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             dsp_out[0], stack_depth(dsp_out));
}

/* M* and then SM/REM is what star-slash and star-slash-MOD run. C divides
 * toward zero too.
 * A quotient that does not fit a cell is left out: the standard leaves the
 * result open. */
static void test_m_star_sm_rem(void)
{
    static const int64_t v[] = { 0, 1, -1, 2, -2, 3, -3, 7, -7, 1000, -1000,
        INT64_MAX, INT64_MAX - 1, -INT64_MAX, INT64_MIN };
    const int n = sizeof v / sizeof v[0];
    int64_t *dsp_in, *dsp_out;
    int tried = 0;

    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++)
            for (int k = 0; k < n; k++) {
                __int128 p = (__int128)v[i] * v[j], q, r;
                if (v[k] == 0)
                    continue;
                q = p / v[k];
                r = p % v[k];
                if (q > INT64_MAX || q < INT64_MIN)
                    continue;
                dsp_in = setup_3(v[i], v[j], v[k]);
                call_primitive(forth_m_star, dsp_in + 1, &dsp_out);
                call_primitive(forth_sm_rem, dsp_in, &dsp_out);
                tried++;
                if (stack_depth(dsp_out) != 2 || dsp_out[1] != (int64_t)r
                        || dsp_out[0] != (int64_t)q) {
                    fail("M* SM/REM: as C divides",
                         "%ld %ld %ld: rem=%ld quot=%ld depth=%d", v[i], v[j],
                         v[k], dsp_out[1], dsp_out[0], stack_depth(dsp_out));
                    return;
                }
            }
    if (tried > 1000)
        pass("M* SM/REM: as C divides");
    else
        fail("M* SM/REM: as C divides", "only %d cases", tried);
}

/* Every dividing primitive over every pair or triple of boundary values. A
 * quotient that does not fit a cell comes out as its low 64 bits, with the true
 * remainder, and a zero divisor gives 0 0, on both architectures. */
static const int64_t edges[] = { 0, 1, -1, 2, -2, 3, -3, 5, 7, -7, 1000, -1000,
    INT64_MAX, INT64_MAX - 1, -INT64_MAX, INT64_MIN, INT64_MIN / 2, INT64_MAX / 2 };
#define EDGES ((int)(sizeof edges / sizeof edges[0]))

static int divides_to(const char *name, void (*prim)(void), int64_t *dsp_in,
                      int64_t rem, int64_t quot)
{
    /* The primitive writes over its operands: keep them for the message. */
    int64_t n = dsp_in[0], hi = dsp_in[1], lo = dsp_in[2];
    int64_t *dsp_out;

    call_primitive(prim, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) == 2 && dsp_out[1] == rem && dsp_out[0] == quot)
        return 1;
    fail(name, "stack %ld %ld %ld: rem=%ld quot=%ld depth=%d, not %ld %ld",
         lo, hi, n, dsp_out[1], dsp_out[0], stack_depth(dsp_out), rem, quot);
    return 0;
}

static void test_divide_edges(void)
{
    const char *name = "/MOD: every pair of boundary values";

    for (int i = 0; i < EDGES; i++)
        for (int j = 0; j < EDGES; j++) {
            __int128 a = edges[i], b = edges[j];
            if (!divides_to(name, forth_divmod, setup_2(edges[i], edges[j]),
                            b ? (int64_t)(a % b) : 0, b ? (int64_t)(a / b) : 0))
                return;
        }
    pass(name);
}

static void test_double_divide_edges(void)
{
    static const char *const names[] = {
        "UM/MOD: every triple of boundary values",
        "SM/REM: every triple of boundary values",
        "FM/MOD: every triple of boundary values" };
    static void (*const prims[])(void) = {
        forth_um_divmod, forth_sm_rem, forth_fm_mod };

    for (int w = 0; w < 3; w++) {
        int ok = 1;
        for (int i = 0; ok && i < EDGES; i++)
            for (int j = 0; ok && j < EDGES; j++)
                for (int k = 0; ok && k < EDGES; k++) {
                    unsigned __int128 ud = (unsigned __int128)(uint64_t)edges[j] << 64
                                           | (uint64_t)edges[i];
                    int64_t n = edges[k], rem = 0, quot = 0;
                    if (n && w == 0) {
                        rem = (int64_t)(ud % (uint64_t)n);
                        quot = (int64_t)(ud / (uint64_t)n);
                    } else if (n) {
                        /* By magnitudes: C leaves -2^127 / -1 undefined. */
                        int neg = edges[j] < 0;
                        unsigned __int128 m = neg ? -ud : ud;
                        uint64_t d = n < 0 ? -(uint64_t)n : (uint64_t)n;
                        uint64_t r = (uint64_t)(m % d), q = (uint64_t)(m / d);
                        if (neg)
                            r = -r;
                        if (neg != (n < 0))
                            q = -q;
                        if (w == 2 && r && neg != (n < 0)) {
                            r += (uint64_t)n;
                            q -= 1;
                        }
                        rem = (int64_t)r;
                        quot = (int64_t)q;
                    }
                    ok = divides_to(names[w], prims[w],
                                    setup_3(edges[i], edges[j], n), rem, quot);
                }
        if (ok)
            pass(names[w]);
    }
}

static void test_one_plus(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(41);
    call_primitive(forth_one_plus, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 42)
        pass("1+ ( 41 -- 42 )");
    else
        fail("1+ ( 41 -- 42 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* The ones that scale, against C, from both ends of the range. */
static void test_scaling(void)
{
    static const int64_t v[] = { INT64_MIN, INT64_MIN + 1, -9, -1, 0, 1, 7,
                                 INT64_MAX / 8 + 1, INT64_MAX };
    static const struct { const char *name; void (*fn)(void); int mul, add; } ops[] = {
        { "2* over the range", forth_two_star, 2, 0 },
        { "CELLS over the range", forth_cells, 8, 0 },
        { "CELL+ over the range", forth_cell_plus, 1, 8 },
    };

    for (unsigned op = 0; op < sizeof ops / sizeof ops[0]; op++) {
        int bad = 0;
        for (unsigned i = 0; i < sizeof v / sizeof v[0]; i++) {
            int64_t want = (int64_t)((uint64_t)v[i] * ops[op].mul + ops[op].add);
            int64_t *dsp_in = setup_2(77, v[i]), *dsp_out;
            call_primitive(ops[op].fn, dsp_in, &dsp_out);
            if (stack_depth(dsp_out) != 2 || dsp_out[1] != 77 || dsp_out[0] != want)
                bad++;
        }
        if (bad == 0) pass(ops[op].name);
        else fail(ops[op].name, "%d wrong", bad);
    }
}

static void test_one_minus(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(forth_one_minus, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 41)
        pass("1- ( 42 -- 41 )");
    else
        fail("1- ( 42 -- 41 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_abs(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(-42);
    call_primitive(forth_abs, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 42)
        pass("ABS ( -42 -- 42 )");
    else
        fail("ABS ( -42 -- 42 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_abs_positive(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(7);
    call_primitive(forth_abs, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 7)
        pass("ABS ( 7 -- 7 )");
    else
        fail("ABS ( 7 -- 7 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_min(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 3);
    call_primitive(forth_min, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 3)
        pass("MIN ( 10 3 -- 3 )");
    else
        fail("MIN ( 10 3 -- 3 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_min_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(-5, 3);
    call_primitive(forth_min, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -5)
        pass("MIN ( -5 3 -- -5 )");
    else
        fail("MIN ( -5 3 -- -5 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_max(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 3);
    call_primitive(forth_max, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 10)
        pass("MAX ( 10 3 -- 10 )");
    else
        fail("MAX ( 10 3 -- 10 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_max_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(-5, 3);
    call_primitive(forth_max, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 3)
        pass("MAX ( -5 3 -- 3 )");
    else
        fail("MAX ( -5 3 -- 3 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* MIN and MAX against what C says, over all pairs from a set that reaches both
 * ends of the signed range. The cell below the operands must survive. */
static void test_min_max_table(void)
{
    static const int64_t v[] = { INT64_MIN, INT64_MIN + 1, -2, -1, 0, 1, 2,
                                 INT64_MAX - 1, INT64_MAX };
    static const struct { const char *name; void (*fn)(void); } ops[] = {
        { "MIN", forth_min }, { "MAX", forth_max },
    };
    const int n = sizeof v / sizeof v[0];

    for (int op = 0; op < 2; op++) {
        char name[64];
        int bad = 0;
        int64_t bad_a = 0, bad_b = 0, bad_got = 0;

        for (int i = 0; i < n * n; i++) {
            int64_t a = v[i / n], b = v[i % n];
            int64_t want = op == 0 ? (a < b ? a : b) : (a > b ? a : b);
            int64_t *dsp_in, *dsp_out;

            dsp_in = setup_3(77, a, b);
            call_primitive(ops[op].fn, dsp_in, &dsp_out);
            if (stack_depth(dsp_out) != 2 || dsp_out[1] != 77
                || dsp_out[0] != want) {
                bad++;
                bad_a = a; bad_b = b; bad_got = dsp_out[0];
            }
        }
        snprintf(name, sizeof name, "%s agrees with C on %d boundary pairs",
                 ops[op].name, n * n);
        if (bad == 0)
            pass(name);
        else
            fail(name, "%d wrong, last ( %ld %ld -- %ld )",
                 bad, bad_a, bad_b, bad_got);
    }
}

/* --- Comparison tests --- */

static void test_equal_true(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(42, 42);
    call_primitive(forth_equal, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("= ( 42 42 -- -1 )");
    else
        fail("= ( 42 42 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_equal_false(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(42, 7);
    call_primitive(forth_equal, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("= ( 42 7 -- 0 )");
    else
        fail("= ( 42 7 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_less_true(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(3, 10);
    call_primitive(forth_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("< ( 3 10 -- -1 )");
    else
        fail("< ( 3 10 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_less_false(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 3);
    call_primitive(forth_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("< ( 10 3 -- 0 )");
    else
        fail("< ( 10 3 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_less_equal(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(5, 5);
    call_primitive(forth_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("< ( 5 5 -- 0 )");
    else
        fail("< ( 5 5 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_less_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(-5, 3);
    call_primitive(forth_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("< ( -5 3 -- -1 )");
    else
        fail("< ( -5 3 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_greater_true(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 3);
    call_primitive(forth_greater, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("> ( 10 3 -- -1 )");
    else
        fail("> ( 10 3 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_greater_false(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(3, 10);
    call_primitive(forth_greater, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("> ( 3 10 -- 0 )");
    else
        fail("> ( 3 10 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* Every two-operand comparison against what C says, over all pairs from a set
 * that spans the signed and unsigned boundaries. The flag must be exactly -1
 * or 0, and the cell below the operands must survive. */
static void test_comparison_table(void)
{
    static const int64_t v[] = { INT64_MIN, INT64_MIN + 1, -2, -1, 0, 1, 2,
                                 INT64_MAX - 1, INT64_MAX };
    static const struct { const char *name; void (*fn)(void); } ops[] = {
        { "=", forth_equal }, { "<", forth_less }, { ">", forth_greater },
        { "<=", forth_le }, { ">=", forth_ge },
        { "U<", forth_u_less }, { "U<=", forth_u_le }, { "U>=", forth_u_ge },
        { "<>", forth_not_equal }, { "U>", forth_u_greater },
    };
    const int n = sizeof v / sizeof v[0];

    for (int op = 0; op < (int)(sizeof ops / sizeof ops[0]); op++) {
        char name[64];
        int bad = 0;
        int64_t bad_a = 0, bad_b = 0, bad_got = 0;

        for (int i = 0; i < n * n; i++) {
            int64_t a = v[i / n], b = v[i % n];
            uint64_t ua = (uint64_t)a, ub = (uint64_t)b;
            int64_t *dsp_in, *dsp_out;
            int truth = 0;

            switch (op) {
            case 0: truth = a == b; break;
            case 1: truth = a < b; break;
            case 2: truth = a > b; break;
            case 3: truth = a <= b; break;
            case 4: truth = a >= b; break;
            case 5: truth = ua < ub; break;
            case 6: truth = ua <= ub; break;
            case 7: truth = ua >= ub; break;
            case 8: truth = a != b; break;
            case 9: truth = ua > ub; break;
            }
            dsp_in = setup_3(77, a, b);
            call_primitive(ops[op].fn, dsp_in, &dsp_out);
            if (stack_depth(dsp_out) != 2 || dsp_out[1] != 77
                || dsp_out[0] != (truth ? -1 : 0)) {
                bad++;
                bad_a = a; bad_b = b; bad_got = dsp_out[0];
            }
        }
        snprintf(name, sizeof name, "%s agrees with C on %d boundary pairs",
                 ops[op].name, n * n);
        if (bad == 0)
            pass(name);
        else
            fail(name, "%d wrong, last ( %ld %ld -- %ld )",
                 bad, bad_a, bad_b, bad_got);
    }
}

/* The same for the comparisons with zero. */
static void test_zero_comparison_table(void)
{
    static const int64_t v[] = { INT64_MIN, INT64_MIN + 1, -2, -1, 0, 1, 2,
                                 (int64_t)1 << 32, -((int64_t)1 << 32),
                                 INT64_MAX - 1, INT64_MAX };
    static const struct { const char *name; void (*fn)(void); } ops[] = {
        { "0=", forth_zero_equal }, { "0<>", forth_zero_not_equal },
        { "0<", forth_zero_less }, { "0>", forth_zero_greater },
    };
    const int n = sizeof v / sizeof v[0];

    for (int op = 0; op < (int)(sizeof ops / sizeof ops[0]); op++) {
        char name[64];
        int bad = 0;
        int64_t bad_a = 0, bad_got = 0;

        for (int i = 0; i < n; i++) {
            int64_t a = v[i];
            int64_t *dsp_in, *dsp_out;
            int truth = 0;

            switch (op) {
            case 0: truth = a == 0; break;
            case 1: truth = a != 0; break;
            case 2: truth = a < 0; break;
            case 3: truth = a > 0; break;
            }
            dsp_in = setup_2(77, a);
            call_primitive(ops[op].fn, dsp_in, &dsp_out);
            if (stack_depth(dsp_out) != 2 || dsp_out[1] != 77
                || dsp_out[0] != (truth ? -1 : 0)) {
                bad++;
                bad_a = a; bad_got = dsp_out[0];
            }
        }
        snprintf(name, sizeof name, "%s agrees with C on %d boundary values",
                 ops[op].name, n);
        if (bad == 0)
            pass(name);
        else
            fail(name, "%d wrong, last ( %ld -- %ld )", bad, bad_a, bad_got);
    }
}

static void test_zero_equal_true(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(0);
    call_primitive(forth_zero_equal, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("0= ( 0 -- -1 )");
    else
        fail("0= ( 0 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_zero_equal_false(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(forth_zero_equal, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("0= ( 42 -- 0 )");
    else
        fail("0= ( 42 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_zero_less_true(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(-7);
    call_primitive(forth_zero_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("0< ( -7 -- -1 )");
    else
        fail("0< ( -7 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_zero_less_false(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(7);
    call_primitive(forth_zero_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("0< ( 7 -- 0 )");
    else
        fail("0< ( 7 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_zero_less_zero(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(0);
    call_primitive(forth_zero_less, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("0< ( 0 -- 0 )");
    else
        fail("0< ( 0 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* --- Logic tests --- */

static void test_and(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(0xFF00, 0x0FF0);
    call_primitive(forth_and, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0x0F00)
        pass("AND ( $FF00 $0FF0 -- $0F00 )");
    else
        fail("AND ( $FF00 $0FF0 -- $0F00 )",
             "[0]=$%lx depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_or(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(0xFF00, 0x0FF0);
    call_primitive(forth_or, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0xFFF0)
        pass("OR ( $FF00 $0FF0 -- $FFF0 )");
    else
        fail("OR ( $FF00 $0FF0 -- $FFF0 )",
             "[0]=$%lx depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_xor(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(0xFF00, 0x0FF0);
    call_primitive(forth_xor, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0xF0F0)
        pass("XOR ( $FF00 $0FF0 -- $F0F0 )");
    else
        fail("XOR ( $FF00 $0FF0 -- $F0F0 )",
             "[0]=$%lx depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_invert(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(0);
    call_primitive(forth_invert, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -1)
        pass("INVERT ( 0 -- -1 )");
    else
        fail("INVERT ( 0 -- -1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_invert_true(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(-1);
    call_primitive(forth_invert, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("INVERT ( -1 -- 0 )");
    else
        fail("INVERT ( -1 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* --- Stack operation tests --- */

static void test_rot(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_3(1, 2, 3);
    call_primitive(forth_rot, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 3
        && dsp_out[0] == 1 && dsp_out[1] == 3 && dsp_out[2] == 2)
        pass("ROT ( 1 2 3 -- 2 3 1 )");
    else
        fail("ROT ( 1 2 3 -- 2 3 1 )",
             "[0]=%ld [1]=%ld [2]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out) >= 3 ? dsp_out[2] : -1,
             stack_depth(dsp_out));
}

static void test_nip(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_nip, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 20)
        pass("NIP ( 10 20 -- 20 )");
    else
        fail("NIP ( 10 20 -- 20 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_tuck(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_tuck, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 3
        && dsp_out[0] == 20 && dsp_out[1] == 10 && dsp_out[2] == 20)
        pass("TUCK ( 10 20 -- 20 10 20 )");
    else
        fail("TUCK ( 10 20 -- 20 10 20 )",
             "[0]=%ld [1]=%ld [2]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out) >= 3 ? dsp_out[2] : -1,
             stack_depth(dsp_out));
}

static void test_two_dup(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(10, 20);
    call_primitive(forth_two_dup, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 4
        && dsp_out[0] == 20 && dsp_out[1] == 10
        && dsp_out[2] == 20 && dsp_out[3] == 10)
        pass("2DUP ( 10 20 -- 10 20 10 20 )");
    else
        fail("2DUP ( 10 20 -- 10 20 10 20 )",
             "[0]=%ld [1]=%ld [2]=%ld [3]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out) >= 3 ? dsp_out[2] : -1,
             stack_depth(dsp_out) >= 4 ? dsp_out[3] : -1,
             stack_depth(dsp_out));
}

static void test_two_drop(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_3(1, 2, 3);
    call_primitive(forth_two_drop, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 1)
        pass("2DROP ( 1 2 3 -- 1 )");
    else
        fail("2DROP ( 1 2 3 -- 1 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_depth_empty(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_0();
    call_primitive(forth_depth, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("DEPTH ( empty -- 0 )");
    else
        fail("DEPTH ( empty -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_depth_three(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_3(1, 2, 3);
    call_primitive(forth_depth, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 4 && dsp_out[0] == 3)
        pass("DEPTH ( 1 2 3 -- 1 2 3 3 )");
    else
        fail("DEPTH ( 1 2 3 -- 1 2 3 3 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_question_dup_nonzero(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(forth_question_dup, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 42 && dsp_out[1] == 42)
        pass("?DUP ( 42 -- 42 42 )");
    else
        fail("?DUP ( 42 -- 42 42 )",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

static void test_question_dup_zero(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(0);
    call_primitive(forth_question_dup, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0)
        pass("?DUP ( 0 -- 0 )");
    else
        fail("?DUP ( 0 -- 0 )",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* --- Return stack tests --- */

static void test_to_r_r_from_round_trip(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(test_to_r_r_from, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 42)
        pass(">R R> ( 42 -- 42 ) round-trip");
    else
        fail(">R R> ( 42 -- 42 ) round-trip",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_r_fetch(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(99);
    call_primitive(test_to_r_r_fetch_r_from, dsp_in, &dsp_out);

    /* >R R@ R> leaves: original on top, copy below */
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 99 && dsp_out[1] == 99)
        pass(">R R@ R> ( 99 -- 99 99 )");
    else
        fail(">R R@ R> ( 99 -- 99 99 )",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

/* 2>R 2R> 2R@: the order of the pair, on the return stack and off it, and the
 * same slots >R R> use. The helper returns eight cells above what was there. */
extern void test_two_r_forms(void);

static void test_two_r(void)
{
    int64_t *dsp_in, *dsp_out;
    static const int64_t want[] = { 2, 1, 2, 1, 1, 2, 2, 1, 77 };
    int ok;

    dsp_in = setup_3(77, 1, 2);
    call_primitive(test_two_r_forms, dsp_in, &dsp_out);
    ok = stack_depth(dsp_out) == 9;
    for (int i = 0; ok && i < 9; i++)       /* [0] is the top */
        ok = dsp_out[i] == want[i];
    if (ok)
        pass("2>R 2R@ 2R>: in order, and in the slots of >R R>");
    else
        fail("2>R 2R@ 2R>: in order, and in the slots of >R R>",
             "depth=%d top=%ld %ld %ld %ld %ld %ld %ld %ld", stack_depth(dsp_out),
             dsp_out[0], dsp_out[1], dsp_out[2], dsp_out[3],
             dsp_out[4], dsp_out[5], dsp_out[6], dsp_out[7]);
}

/* --- ROLL tests --- */

extern void forth_roll(void);

/* Every u from 0 to 40 on 42 items, against a model: the item leaves its place
 * and lands on top, and the ones below it and the depth do not change. */
static void test_roll(void)
{
    int64_t *dsp_in, *dsp_out;

    for (int u = 0; u <= 40; u++) {
        dsp_in = (int64_t *)sp0 - 43;       /* 42 items, and u on top */
        dsp_in[0] = u;
        for (int i = 0; i < 42; i++)
            dsp_in[i + 1] = 1000 + i;       /* xi, counting from the top */
        call_primitive(forth_roll, dsp_in, &dsp_out);
        int bad = stack_depth(dsp_out) != 42;
        for (int i = 0; !bad && i < 42; i++) {
            int64_t want = i == 0 ? 1000 + u : i <= u ? 1000 + i - 1 : 1000 + i;
            bad = dsp_out[i] != want;
        }
        if (bad) {
            fail("ROLL: 0 to 40, on 42 items", "u=%d depth=%d top=%ld", u,
                 stack_depth(dsp_out), dsp_out[0]);
            return;
        }
    }
    pass("ROLL: 0 to 40, on 42 items");
}

/* The whole stack: u is the bottom item. */
static void test_roll_bottom(void)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2(9, 0);
    call_primitive(forth_roll, dsp_in, &dsp_out);
    int one = stack_depth(dsp_out) == 1 && dsp_out[0] == 9;
    dsp_in = setup_3(7, 9, 1);
    call_primitive(forth_roll, dsp_in, &dsp_out);
    if (one && stack_depth(dsp_out) == 2 && dsp_out[0] == 7 && dsp_out[1] == 9)
        pass("ROLL: the bottom item, of one and of two");
    else
        fail("ROLL: the bottom item, of one and of two", "one=%d [0]=%ld [1]=%ld",
             one, dsp_out[0], dsp_out[1]);
}

/* --- NUMBER tests --- */

/*
 * test_number_ok: parse string, expect success with given value.
 * test_number_fail: parse string, expect failure.
 *
 * NUMBER stack effect: ( c-addr u -- n true | c-addr u false )
 *   Success: depth 2, [1] = n (bottom), [0] = -1 (true, top)
 *   Failure: depth 3, [2] = c-addr, [1] = u, [0] = 0 (false)
 */

static void test_number_ok(const char *name, const char *input,
                           int64_t expected)
{
    char buf[80];
    int64_t len = (int64_t)strlen(input);
    memcpy(buf, input, len);

    int64_t *dsp_in, *dsp_out;

    /* Stack: ( c-addr u ) → [DSP+8] = c-addr, [DSP] = u */
    dsp_in = setup_2((int64_t)buf, len);
    call_primitive(forth_number, dsp_in, &dsp_out);

    /* Success: [0] = true (-1), [1] = n */
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == -1
        && dsp_out[1] == expected)
        pass(name);
    else
        fail(name, "[0]=%ld [1]=%ld depth=%d (expected [0]=-1 [1]=%ld)",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out), expected);
}

static void test_number_fail_case(const char *name, const char *input)
{
    char buf[80];
    int64_t len = (int64_t)strlen(input);
    memcpy(buf, input, len);

    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2((int64_t)buf, len);
    call_primitive(forth_number, dsp_in, &dsp_out);

    /* Failure: [0] = false (0) */
    if (dsp_out[0] == 0)
        pass(name);
    else
        fail(name, "[0]=%ld (expected 0)", dsp_out[0]);
}

static void test_number(void)
{
    /* Decimal */
    test_number_ok("NUMBER: 0",          "0",       0);
    test_number_ok("NUMBER: 42",         "42",      42);
    test_number_ok("NUMBER: 1000",       "1000",    1000);
    test_number_ok("NUMBER: -7",         "-7",      -7);
    test_number_ok("NUMBER: -1",         "-1",      -1);
    test_number_ok("NUMBER: #99",        "#99",     99);

    /* Hex */
    test_number_ok("NUMBER: $FF",        "$FF",     255);
    test_number_ok("NUMBER: $ff",        "$ff",     255);
    test_number_ok("NUMBER: $1A3",       "$1A3",    419);
    test_number_ok("NUMBER: $0",         "$0",      0);

    /* Binary */
    test_number_ok("NUMBER: %1010",      "%1010",   10);
    test_number_ok("NUMBER: %11111111",  "%11111111", 255);
    test_number_ok("NUMBER: %0",         "%0",      0);

    /* Negative with prefix */
    test_number_ok("NUMBER: -$10",       "-$10",    -16);
    test_number_ok("NUMBER: $-10",       "$-10",    -16);
    test_number_ok("NUMBER: -%1010",     "-%1010",  -10);
    test_number_ok("NUMBER: %-1010",     "%-1010",  -10);

    /* Failure cases */
    test_number_fail_case("NUMBER: empty",       "");
    test_number_fail_case("NUMBER: hello",       "hello");
    test_number_fail_case("NUMBER: $GG",         "$GG");
    test_number_fail_case("NUMBER: %2",          "%2");
    test_number_fail_case("NUMBER: -",           "-");
    test_number_fail_case("NUMBER: $",           "$");
    test_number_fail_case("NUMBER: $-",          "$-");
    test_number_fail_case("NUMBER: 12abc",       "12abc");
}

/* --- Memory tests --- */

static void test_fetch(void)
{
    int64_t cell = 0xDEADBEEF12345678LL;
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1((int64_t)&cell);
    call_primitive(forth_fetch, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0xDEADBEEF12345678LL)
        pass("@ ( addr -- x )");
    else
        fail("@ ( addr -- x )",
             "[0]=0x%lx depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_store(void)
{
    int64_t cell = 0;
    int64_t *dsp_in, *dsp_out;

    /* ! ( x addr -- ) : consumes both, depth 0 after */
    dsp_in = setup_2(0x1234567890ABCDEFLL, (int64_t)&cell);
    call_primitive(forth_store, dsp_in, &dsp_out);

    if (cell == 0x1234567890ABCDEFLL && stack_depth(dsp_out) == 0)
        pass("! ( x addr -- )");
    else
        fail("! ( x addr -- )",
             "cell=0x%lx depth=%d", cell, stack_depth(dsp_out));
}

static void plus_store_case(const char *name, int64_t start, int64_t n,
                            int64_t want)
{
    /* Neighbors on both sides, to catch a write to the wrong cell. */
    int64_t cells[3] = { 111, start, 333 };
    int64_t *dsp_in, *dsp_out;

    /* +! ( n addr -- ) : 77 is below the arguments and must survive */
    dsp_in = setup_3(77, n, (int64_t)&cells[1]);
    call_primitive(forth_plus_store, dsp_in, &dsp_out);

    if (cells[0] == 111 && cells[1] == want && cells[2] == 333
        && stack_depth(dsp_out) == 1 && dsp_out[0] == 77)
        pass(name);
    else
        fail(name, "cells=%ld %ld %ld depth=%d",
             cells[0], cells[1], cells[2], stack_depth(dsp_out));
}

static void test_plus_store(void)
{
    plus_store_case("+! ( 5 addr -- ) 10 becomes 15", 10, 5, 15);
    plus_store_case("+! ( -15 addr -- ) 10 becomes -5", 10, -15, -5);
    plus_store_case("+! carries past 32 bits", 0xFFFFFFFFLL, 1, 0x100000000LL);
    plus_store_case("+! wraps at the largest cell", INT64_MAX, 1, INT64_MIN);
}

static void test_two_store(void)
{
    int64_t cells[4] = { 111, 0, 0, 444 };
    int64_t *dsp_in, *dsp_out;

    /* 2! ( x1 x2 addr -- ) : x2 at addr, x1 in the next cell */
    dsp_in = setup_3(0x1111111122222222LL, -2, (int64_t)&cells[1]);
    call_primitive(forth_two_store, dsp_in, &dsp_out);

    if (cells[0] == 111 && cells[1] == -2
        && cells[2] == 0x1111111122222222LL && cells[3] == 444
        && stack_depth(dsp_out) == 0)
        pass("2! ( x1 x2 addr -- ) x2 at addr, x1 at addr+CELL");
    else
        fail("2! ( x1 x2 addr -- ) x2 at addr, x1 at addr+CELL",
             "cells=0x%lx 0x%lx 0x%lx 0x%lx depth=%d",
             cells[0], cells[1], cells[2], cells[3], stack_depth(dsp_out));
}

static void test_two_fetch(void)
{
    int64_t cells[2] = { -2, 0x1111111122222222LL };
    int64_t *dsp_in, *dsp_out;

    /* 2@ ( addr -- x1 x2 ) : x2 from addr on top, x1 from the next cell.
     * 77 is below the argument and must survive. */
    dsp_in = setup_2(77, (int64_t)&cells[0]);
    call_primitive(forth_two_fetch, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 3 && dsp_out[0] == -2
        && dsp_out[1] == 0x1111111122222222LL && dsp_out[2] == 77
        && cells[0] == -2 && cells[1] == 0x1111111122222222LL)
        pass("2@ ( addr -- x1 x2 ) x2 from addr, x1 from addr+CELL");
    else
        fail("2@ ( addr -- x1 x2 ) x2 from addr, x1 from addr+CELL",
             "[0]=0x%lx [1]=0x%lx depth=%d",
             dsp_out[0], dsp_out[1], stack_depth(dsp_out));
}

/* What the words that copy mean, a byte at a time. */
static void ref_cmove(uint8_t *a, uint8_t *b, int64_t u)
{
    for (int64_t i = 0; i < u; i++) ((volatile uint8_t *)b)[i] = a[i];
}

static void ref_cmove_down(uint8_t *a, uint8_t *b, int64_t u)
{
    while (u > 0) { u--; ((volatile uint8_t *)b)[u] = a[u]; }
}

static void ref_move(uint8_t *a, uint8_t *b, int64_t u)
{
    if (u > 0) memmove(b, a, u);
}

static const int64_t copy_lengths[] = {
    INT64_MIN, -8, -1, 0, 1, 7, 8, 9, 15, 16, 17, 100, 300 };
#define N_LENGTHS (sizeof copy_lengths / sizeof copy_lengths[0])

/* Every length, with the destination from 110 bytes below the source to 110 above.
 * The whole of the buffer is compared, and 77 is under the operands. */
static void copy_case(const char *name, void (*fn)(void),
                      void (*ref)(uint8_t *, uint8_t *, int64_t))
{
    uint8_t got[600], want[600];
    int64_t *dsp_in, *dsp_out;
    for (unsigned n = 0; n < N_LENGTHS; n++)
        for (int off = -110; off <= 110; off++) {
            int64_t u = copy_lengths[n];
            for (int i = 0; i < 600; i++) got[i] = want[i] = (i * 167 + (i >> 3)) & 0xFF;
            dsp_in = stack_top();
            *(--dsp_in) = 77;
            *(--dsp_in) = (int64_t)&got[150];
            *(--dsp_in) = (int64_t)&got[150 + off];
            *(--dsp_in) = u;
            call_primitive(fn, dsp_in, &dsp_out);
            ref(&want[150], &want[150 + off], u);
            if (stack_depth(dsp_out) != 1 || dsp_out[0] != 77
                || memcmp(got, want, sizeof got)) {
                fail(name, "u=%ld, destination %d from the source, depth=%d",
                     u, off, stack_depth(dsp_out));
                return;
            }
        }
    pass(name);
}

static void test_copies(void)
{
    copy_case("CMOVE is a byte at a time, going up", forth_cmove, ref_cmove);
    copy_case("CMOVE> is a byte at a time, going down", forth_cmove_down, ref_cmove_down);
    copy_case("MOVE copies what was there, at any overlap", forth_move, ref_move);
}

static void test_fill(void)
{
    static const int64_t chars[] = { 0, 65, 255, 0x1FF, -1, 0x1234567800 };
    uint8_t got[600], want[600];
    int64_t *dsp_in, *dsp_out;
    for (unsigned n = 0; n < N_LENGTHS; n++)
        for (unsigned c = 0; c < sizeof chars / sizeof chars[0]; c++)
            for (int at = 150; at < 159; at++) {
                int64_t u = copy_lengths[n];
                memset(got, 0xA5, sizeof got);
                memset(want, 0xA5, sizeof want);
                dsp_in = stack_top();
                *(--dsp_in) = 77;
                *(--dsp_in) = (int64_t)&got[at];
                *(--dsp_in) = u;
                *(--dsp_in) = chars[c];
                call_primitive(forth_fill, dsp_in, &dsp_out);
                if (u > 0) memset(&want[at], chars[c] & 0xFF, u);
                if (stack_depth(dsp_out) != 1 || dsp_out[0] != 77
                    || memcmp(got, want, sizeof got)) {
                    fail("FILL stores the low byte in u bytes", "u=%ld char=0x%lx at=%d",
                         u, chars[c], at);
                    return;
                }
            }
    pass("FILL stores the low byte in u bytes");
}

static void test_cfetch(void)
{
    unsigned char byte = 0xA5;
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1((int64_t)&byte);
    call_primitive(forth_cfetch, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 0xA5)
        pass("C@ ( addr -- byte )");
    else
        fail("C@ ( addr -- byte )",
             "[0]=0x%lx depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_cstore(void)
{
    unsigned char byte = 0;
    int64_t *dsp_in, *dsp_out;

    /* C! ( byte addr -- ) : consumes both, depth 0 after */
    dsp_in = setup_2(0x42, (int64_t)&byte);
    call_primitive(forth_cstore, dsp_in, &dsp_out);

    if (byte == 0x42 && stack_depth(dsp_out) == 0)
        pass("C! ( byte addr -- )");
    else
        fail("C! ( byte addr -- )",
             "byte=0x%x depth=%d", byte, stack_depth(dsp_out));
}

/* --- FIND tests --- */

/*
 * FIND stack effect: ( c-addr u -- xt 1 | xt -1 | c-addr u 0 )
 *   Match, immediate: depth 2, [1]=xt, [0]=1
 *   Match, normal:    depth 2, [1]=xt, [0]=-1
 *   Not found:        depth 3, [2]=c-addr, [1]=u, [0]=0
 */

static void test_find_ok(const char *test_name, const char *word,
                         void *expected_xt, int64_t expected_flag)
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_2((int64_t)word, (int64_t)strlen(word));
    call_primitive(forth_find, dsp_in, &dsp_out);

    /* [0] = flag, [1] = xt */
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == expected_flag
        && dsp_out[1] == (int64_t)expected_xt)
        pass(test_name);
    else
        fail(test_name, "flag=%ld xt=%p expected_flag=%ld expected_xt=%p depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? (void *)dsp_out[1] : NULL,
             expected_flag, expected_xt, stack_depth(dsp_out));
}

static void test_find_not_found(const char *test_name, const char *word)
{
    int64_t *dsp_in, *dsp_out;
    int64_t len = (int64_t)strlen(word);

    dsp_in = setup_2((int64_t)word, len);
    call_primitive(forth_find, dsp_in, &dsp_out);

    /* [0] = 0, [1] = u, [2] = c-addr */
    if (stack_depth(dsp_out) == 3 && dsp_out[0] == 0
        && dsp_out[1] == len && dsp_out[2] == (int64_t)word)
        pass(test_name);
    else
        fail(test_name, "flag=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_find(void)
{
    /* Basic lookups (all normal, flag = -1) */
    test_find_ok("FIND: dup",     "dup",     forth_dup,     -1);
    test_find_ok("FIND: drop",    "drop",    forth_drop,    -1);
    test_find_ok("FIND: swap",    "swap",    forth_swap,    -1);
    test_find_ok("FIND: over",    "over",    forth_over,    -1);
    test_find_ok("FIND: negate",  "negate",  forth_negate,  -1);
    test_find_ok("FIND: accept",  "accept",  forth_accept,  -1);
    test_find_ok("FIND: find",    "find",    forth_find,    -1);

    /* Single-char and symbol names */
    test_find_ok("FIND: +",       "+",       forth_add,     -1);
    test_find_ok("FIND: -",       "-",       forth_sub,     -1);
    test_find_ok("FIND: @",       "@",       forth_fetch,   -1);
    test_find_ok("FIND: !",       "!",       forth_store,   -1);
    test_find_ok("FIND: +!",      "+!",      forth_plus_store, -1);
    test_find_ok("FIND: 2!",      "2!",      forth_two_store,  -1);
    test_find_ok("FIND: 2@",      "2@",      forth_two_fetch,  -1);
    test_find_ok("FIND: <>",      "<>",      forth_not_equal,  -1);
    test_find_ok("FIND: 0<>",     "0<>",     forth_zero_not_equal, -1);
    test_find_ok("FIND: 0>",      "0>",      forth_zero_greater, -1);
    test_find_ok("FIND: c@",      "c@",      forth_cfetch,  -1);
    test_find_ok("FIND: c!",      "c!",      forth_cstore,  -1);

    /* Case insensitive */
    test_find_ok("FIND: DUP",     "DUP",     forth_dup,     -1);
    test_find_ok("FIND: Swap",    "Swap",    forth_swap,    -1);
    test_find_ok("FIND: NEGATE",  "NEGATE",  forth_negate,  -1);
    test_find_ok("FIND: C@",      "C@",      forth_cfetch,  -1);

    /* Not found — original c-addr u preserved */
    test_find_not_found("FIND: xyzzy",    "xyzzy");
    test_find_not_found("FIND: du",       "du");
    test_find_not_found("FIND: drops",    "drops");
    test_find_not_found("FIND: empty",    "");

    /* :NONAME leaves a header whose name is empty: the chain link, and then what
     * its address is that of: link, flags and length, a pad byte, then the code
     * pointer on the next cell. */
    static struct { void *chain; void *link; uint8_t flags_len; void *code; } noname;
    noname.link = &dict_include;
    noname.code = (void *)forth_dup;
    init_engine((int64_t)&noname.link);
    test_find_not_found("FIND: empty, past a :noname header", "");
    test_find_ok("FIND: the words behind a :noname header", "swap", forth_swap, -1);
    init_engine((int64_t)&dict_include);
}

/* --- PARSE-WORD tests --- */

static void setup_source(const char *input)
{
    source_addr = (int64_t)input;
    source_len = (int64_t)strlen(input);
    to_in = 0;
}

static void test_parse_word_single(void)
{
    setup_source("hello");
    int64_t *dsp_in, *dsp_out;

    /* Empty stack — PARSE-WORD pushes ( c-addr u ) */
    dsp_in = setup_0();
    call_primitive(forth_parse_word, dsp_in, &dsp_out);

    /* Stack: ( c-addr u ) — [0]=u (top), [1]=c-addr (bottom) */
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 5
        && memcmp((void *)dsp_out[1], "hello", 5) == 0)
        pass("PARSE-WORD: hello");
    else
        fail("PARSE-WORD: hello",
             "u=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_parse_word_spaces(void)
{
    setup_source("  foo  bar  ");
    int64_t *dsp_in, *dsp_out;

    /* First word: "foo" */
    dsp_in = setup_0();
    call_primitive(forth_parse_word, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 3
        && memcmp((void *)dsp_out[1], "foo", 3) == 0)
        pass("PARSE-WORD: leading spaces -> foo");
    else
        fail("PARSE-WORD: leading spaces -> foo",
             "u=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));

    /* Second word: "bar" — call again with fresh stack but same globals */
    dsp_in = setup_0();
    call_primitive(forth_parse_word, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 3
        && memcmp((void *)dsp_out[1], "bar", 3) == 0)
        pass("PARSE-WORD: second word -> bar");
    else
        fail("PARSE-WORD: second word -> bar",
             "u=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));

    /* Third call: no more tokens — returns ( 0 0 ). u=0 signals "no word"; the
     * c-addr is NULL, and callers must check u before fetching it. */
    dsp_in = setup_0();
    call_primitive(forth_parse_word, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 0 && dsp_out[1] == 0)
        pass("PARSE-WORD: end of input -> 0 0");
    else
        fail("PARSE-WORD: end of input -> 0 0",
             "u=%ld c-addr=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

static void test_parse_word_empty(void)
{
    setup_source("");
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_0();
    call_primitive(forth_parse_word, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 0 && dsp_out[1] == 0)
        pass("PARSE-WORD: empty input");
    else
        fail("PARSE-WORD: empty input",
             "u=%ld c-addr=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

/* --- Comment word tests --- */

static void test_paren(void)
{
    int64_t *dsp_in, *dsp_out;

    /* "( comment ) 42" — paren should skip to ), leaving to_in past it */
    setup_source("comment ) 42");
    dsp_in = setup_0();
    call_primitive(forth_paren, dsp_in, &dsp_out);

    /* Stack should be unchanged (no items pushed) */
    /* "comment ) 42" — ')' is at index 8, to_in should be 9 (past ')') */
    if (stack_depth(dsp_out) == 0 && to_in == 9)
        pass("( skips to closing paren");
    else
        fail("( skips to closing paren",
             "depth=%d to_in=%ld (expected 9)", stack_depth(dsp_out), to_in);
}

static void test_paren_no_close(void)
{
    int64_t *dsp_in, *dsp_out;

    /* No closing paren — should consume to end of input */
    setup_source("no close here");
    dsp_in = setup_0();
    call_primitive(forth_paren, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 0 && to_in == 13)
        pass("( without close consumes rest");
    else
        fail("( without close consumes rest",
             "depth=%d to_in=%ld (expected 13)", stack_depth(dsp_out), to_in);
}

static void test_backslash(void)
{
    int64_t *dsp_in, *dsp_out;

    /* Backslash should set to_in = source_len */
    setup_source("rest of line");
    to_in = 5;  /* pretend we've parsed "rest " already */
    dsp_in = setup_0();
    call_primitive(forth_backslash, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 0 && to_in == 12)
        pass("\\ skips rest of line");
    else
        fail("\\ skips rest of line",
             "depth=%d to_in=%ld (expected 12)", stack_depth(dsp_out), to_in);
}

/* --- EVALUATE tests --- */

static void test_evaluate_number(void)
{
    int64_t *dsp_in, *dsp_out;
    const char *src = "42";

    init_engine((int64_t)&dict_include);

    /* Push c-addr and u for "42" */
    dsp_in = setup_2((int64_t)src, (int64_t)strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);

    /* After EVALUATE: 42 should be on the stack */
    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 42)
        pass("EVALUATE: number");
    else
        fail("EVALUATE: number",
             "depth=%d [0]=%ld", stack_depth(dsp_out),
             stack_depth(dsp_out) >= 1 ? dsp_out[0] : -1);
}

static void test_evaluate_expression(void)
{
    int64_t *dsp_in, *dsp_out;
    const char *src = "3 4 +";

    init_engine((int64_t)&dict_include);

    dsp_in = setup_2((int64_t)src, (int64_t)strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 7)
        pass("EVALUATE: expression");
    else
        fail("EVALUATE: expression",
             "depth=%d [0]=%ld", stack_depth(dsp_out),
             stack_depth(dsp_out) >= 1 ? dsp_out[0] : -1);
}

static void test_evaluate_preserves_source(void)
{
    int64_t *dsp_in, *dsp_out;
    const char *src = "99";

    init_engine((int64_t)&dict_include);

    /* Set up outer source context */
    setup_source("outer context here");
    to_in = 6;  /* pretend we've parsed "outer " */
    int64_t saved_addr = source_addr;
    int64_t saved_len = source_len;
    int64_t saved_in = to_in;

    /* EVALUATE should save/restore source vars */
    dsp_in = setup_2((int64_t)src, (int64_t)strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);

    if (source_addr == saved_addr && source_len == saved_len
        && to_in == saved_in && stack_depth(dsp_out) == 1 && dsp_out[0] == 99)
        pass("EVALUATE: preserves source context");
    else
        fail("EVALUATE: preserves source context",
             "addr=%d len=%d to_in=%d depth=%d",
             source_addr == saved_addr, source_len == saved_len,
             to_in == saved_in, stack_depth(dsp_out));
}

/* --- REFILL tests --- */

extern void forth_refill(void);
extern int64_t walk_base, walk_size, walk_next;
extern int64_t source_id, file_line_num;
extern __thread int64_t is_repl;

/* Walk a buffer by hand, as a file being loaded would be: its SOURCE-ID is its
 * address. Every line comes back, the empty one too, then false. */
static void test_refill_buffer(void)
{
    int64_t *dsp_in, *dsp_out;
    static const char buf[] = "ab\n\ncde";
    static const struct { int off, len; } want[] = { {0, 2}, {3, 0}, {4, 3} };
    int64_t was_repl = is_repl, was_id = source_id;
    int ok = 1;

    is_repl = 1;
    walk_base = source_id = (int64_t)buf;
    walk_size = (int64_t)strlen(buf);
    walk_next = 0;
    file_line_num = 0;
    for (int i = 0; i < 3; i++) {
        to_in = 99;
        dsp_in = setup_1(42);
        call_primitive(forth_refill, dsp_in, &dsp_out);
        ok = ok && stack_depth(dsp_out) == 2 && dsp_out[0] == -1
             && source_addr == (int64_t)buf + want[i].off
             && source_len == want[i].len && to_in == 0
             && file_line_num == i + 1;
    }
    if (ok) pass("REFILL: takes each line of a buffer, an empty one too");
    else    fail("REFILL: takes each line of a buffer, an empty one too",
                 "line=%ld len=%ld", file_line_num, source_len);

    to_in = 2;
    dsp_in = setup_1(42);
    call_primitive(forth_refill, dsp_in, &dsp_out);
    if (dsp_out[0] == 0 && to_in == 2 && source_len == 3 && file_line_num == 3)
        pass("REFILL: false at the end, and nothing moves");
    else
        fail("REFILL: false at the end, and nothing moves",
             "flag=%ld to_in=%ld line=%ld", dsp_out[0], to_in, file_line_num);

    walk_next = 0;
    is_repl = 0;
    dsp_in = setup_1(42);
    call_primitive(forth_refill, dsp_in, &dsp_out);
    if (dsp_out[0] == 0 && walk_next == 0)
        pass("REFILL: false in a worker thread");
    else
        fail("REFILL: false in a worker thread", "flag=%ld", dsp_out[0]);

    walk_base = 0;
    source_id = was_id;
    is_repl = was_repl;
}

/* --- SAVE-INPUT and RESTORE-INPUT tests --- */

extern void forth_save_input(void);
extern void forth_restore_input(void);
extern int64_t input_lines;

/* Save, run CHANGE, restore. Returns the flag, or 99 if the stack is wrong. */
static int64_t save_and_restore(void (*change)(void))
{
    int64_t *dsp_in, *dsp_out;

    dsp_in = setup_1(42);
    call_primitive(forth_save_input, dsp_in, &dsp_out);
    if (dsp_out[0] < 1 || stack_depth(dsp_out) != dsp_out[0] + 2)
        return 99;
    change();
    dsp_in = dsp_out;
    call_primitive(forth_restore_input, dsp_in, &dsp_out);
    return stack_depth(dsp_out) == 2 && dsp_out[1] == 42 ? dsp_out[0] : 99;
}

static void si_nothing(void)  { }
static void si_parse(void)    { to_in = 9; }
static void si_line(void)     { input_lines++; to_in = 9; }
static void si_string(void)   { source_id = -1; to_in = 9; }
static void si_addr(void)     { source_addr++; to_in = 9; }
static void si_len(void)      { source_len--; to_in = 9; }
static void si_walk(void)     { walk_base = 1; to_in = 9; }
static void si_worker(void)   { is_repl = 0; to_in = 9; }
static void si_size(void)     { walk_size--; to_in = 9; }
static void si_forward(void)
{
    source_addr += 4; source_len = 1; to_in = 9; walk_next = 6; file_line_num = 3;
}

static void test_save_input(void)
{
    static const char buf[] = "ab c\nd\ne";
    static const struct {
        const char *name; int64_t id; int walk; void (*change)(void);
        int64_t flag;
    } t[] = {
        { "nothing happened",            0, 0, si_nothing, 0 },
        { "typed line: >IN moved",       0, 0, si_parse,   0 },
        { "typed line: another since",   0, 0, si_line,   -1 },
        { "typed line: now in a string", 0, 0, si_string, -1 },
        { "typed line: now in a file",   0, 0, si_walk,   -1 },
        { "string: >IN moved",          -1, 0, si_parse,   0 },
        { "string: another address",    -1, 0, si_addr,   -1 },
        { "string: another length",     -1, 0, si_len,    -1 },
        { "file: >IN moved",             1, 1, si_parse,   0 },
        { "file: two lines on",          1, 1, si_forward, 0 },
        { "file: another size",          1, 1, si_size,   -1 },
        { "file: now in a string",       1, 1, si_string, -1 },
        { "replay: two lines on",       -1, 1, si_forward, 0 },
        { "in a worker thread",          0, 0, si_worker, -1 },
    };
    int64_t was_repl = is_repl;
    char name[80];

    for (size_t i = 0; i < sizeof t / sizeof *t; i++) {
        is_repl = 1;
        source_addr = (int64_t)buf;
        source_len = 4;
        to_in = 2;
        source_id = t[i].id == 1 ? (int64_t)buf : t[i].id;
        walk_base = t[i].walk ? (int64_t)buf : 0;
        walk_size = 8;
        walk_next = 5;
        file_line_num = 1;
        int64_t flag = save_and_restore(t[i].change);
        /* Back where it was, or left as the change had it. */
        int ok = flag == t[i].flag;
        if (t[i].flag == 0)
            ok = ok && to_in == 2 && source_addr == (int64_t)buf && source_len == 4
                 && walk_next == 5 && file_line_num == 1;
        else
            ok = ok && to_in == 9;
        snprintf(name, sizeof name, "SAVE-INPUT RESTORE-INPUT: %s", t[i].name);
        if (ok) pass(name);
        else    fail(name, "flag=%ld to_in=%ld len=%ld next=%ld line=%ld", flag,
                     to_in, source_len, walk_next, file_line_num);
    }

    /* A count SAVE-INPUT does not give: that many cells go, and it is refused. */
    int64_t *dsp_in = setup_3(42, 5, 1), *dsp_out;
    is_repl = 1;
    call_primitive(forth_restore_input, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == -1 && dsp_out[1] == 42)
        pass("RESTORE-INPUT: another count is refused, its cells dropped");
    else
        fail("RESTORE-INPUT: another count is refused, its cells dropped",
             "depth=%d [0]=%ld", stack_depth(dsp_out), dsp_out[0]);

    walk_base = 0;
    source_id = 0;
    is_repl = was_repl;
}

/* --- EXECUTE tests --- */

static void test_execute(void)
{
    int64_t *dsp_in, *dsp_out;

    /* Stack: ( 42 xt_dup ). EXECUTE consumes xt, runs DUP on 42. */
    dsp_in = setup_2(42, (int64_t)forth_dup);
    call_primitive(forth_execute, dsp_in, &dsp_out);

    /* After EXECUTE: DUP ran on 42 → ( 42 42 ) */
    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 42 && dsp_out[1] == 42)
        pass("EXECUTE: dup via xt");
    else
        fail("EXECUTE: dup via xt",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

static void test_execute_add(void)
{
    int64_t *dsp_in, *dsp_out;

    /* Stack: ( 10 20 xt_add ). EXECUTE consumes xt, runs + on 10 20. */
    dsp_in = setup_3(10, 20, (int64_t)forth_add);
    call_primitive(forth_execute, dsp_in, &dsp_out);

    /* After EXECUTE: + ran → ( 30 ) */
    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 30)
        pass("EXECUTE: + via xt");
    else
        fail("EXECUTE: + via xt",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* --- CATCH/THROW tests --- */

extern void forth_catch(void);
extern void forth_throw(void);
extern void test_throw7(void);
extern void test_throw_deep(void);

static void test_catch_clean(void)
{
    int64_t *dsp_in, *dsp_out;

    /* Stack: ( 42 xt_dup ). CATCH runs DUP, then pushes 0 (no throw). */
    dsp_in = setup_2(42, (int64_t)forth_dup);
    call_primitive(forth_catch, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 3 && dsp_out[0] == 0
        && dsp_out[1] == 42 && dsp_out[2] == 42)
        pass("CATCH: clean xt returns 0");
    else
        fail("CATCH: clean xt returns 0",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

/* --- DEFER! tests --- */

extern void forth_defer_store(void);
extern void forth_defer_fetch(void);
extern void forth_to_body(void);
extern char test_defer_word[], test_not_defer_word[];

static void test_defer_store(void)
{
    static const struct { const char *name; int64_t action; } t[] = {
        { "an xt",       (int64_t)forth_dup },
        { "all bits",    -1 },
        { "the top bit", INT64_MIN },
        { "zero",        0 },
    };
    int64_t *dsp_in, *dsp_out, *got;
    char before[16], name[60];

    for (size_t i = 0; i < sizeof t / sizeof *t; i++) {
        memcpy(before, test_defer_word, sizeof before);
        dsp_in = setup_3(42, t[i].action, (int64_t)test_defer_word);
        call_primitive(forth_defer_store, dsp_in, &dsp_out);
        int ok = stack_depth(dsp_out) == 1 && dsp_out[0] == 42;
        dsp_in = setup_1((int64_t)test_defer_word);
        call_primitive(forth_defer_fetch, dsp_in, &got);
        /* The code is as it was. */
        ok = ok && got[0] == t[i].action && !memcmp(before, test_defer_word, sizeof before);
        snprintf(name, sizeof name, "DEFER!: %s, read back by DEFER@", t[i].name);
        if (ok) pass(name);
        else    fail(name, "got=%ld", got[0]);
    }

    /* The same code but for where it jumps: refused, and not written to. */
    dsp_in = setup_3(5, (int64_t)test_not_defer_word, (int64_t)forth_defer_store);
    call_primitive(forth_catch, dsp_in, &dsp_out);
    int64_t thrown = dsp_out[0];
    dsp_in = setup_1((int64_t)test_not_defer_word);
    call_primitive(forth_to_body, dsp_in, &got);
    if (thrown != 0 && got[0] == 11)
        pass("DEFER!: another word is refused, and left alone");
    else
        fail("DEFER!: another word is refused, and left alone",
             "thrown=%ld cell=%ld", thrown, got[0]);

    /* DEFER@ refuses the same word, and a deferred one it reads. */
    dsp_in = setup_2((int64_t)test_not_defer_word, (int64_t)forth_defer_fetch);
    call_primitive(forth_catch, dsp_in, &dsp_out);
    thrown = dsp_out[0];
    dsp_in = setup_2((int64_t)forth_dup, (int64_t)test_defer_word);
    call_primitive(forth_defer_store, dsp_in, &dsp_out);
    dsp_in = setup_2((int64_t)test_defer_word, (int64_t)forth_defer_fetch);
    call_primitive(forth_catch, dsp_in, &dsp_out);
    if (thrown == -1 && dsp_out[0] == 0 && dsp_out[1] == (int64_t)forth_dup)
        pass("DEFER@: another word is refused");
    else
        fail("DEFER@: another word is refused",
             "thrown=%ld then=%ld cell=%ld", thrown, dsp_out[0], dsp_out[1]);
}

static void test_catch_throw(void)
{
    int64_t *dsp_in, *dsp_out;

    /* xt throws 7: CATCH returns 7 with the pre-CATCH depth. */
    dsp_in = setup_1((int64_t)test_throw7);
    call_primitive(forth_catch, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 7)
        pass("CATCH: thrown 7 returned");
    else
        fail("CATCH: thrown 7 returned",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_catch_depth_restore(void)
{
    int64_t *dsp_in, *dsp_out;

    /* xt pushes two garbage cells before throwing 9: the throw must
     * restore the data-stack pointer CATCH saved, leaving ( 5 9 ). */
    dsp_in = setup_2(5, (int64_t)test_throw_deep);
    call_primitive(forth_catch, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 2 && dsp_out[0] == 9 && dsp_out[1] == 5)
        pass("CATCH: depth restored on throw");
    else
        fail("CATCH: depth restored on throw",
             "[0]=%ld [1]=%ld depth=%d",
             dsp_out[0],
             stack_depth(dsp_out) >= 2 ? dsp_out[1] : -1,
             stack_depth(dsp_out));
}

static void test_throw_zero(void)
{
    int64_t *dsp_in, *dsp_out;

    /* 0 THROW is a no-op: drops the 0, keeps the rest. */
    dsp_in = setup_2(5, 0);
    call_primitive(forth_throw, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 5)
        pass("THROW: 0 throw is a no-op");
    else
        fail("THROW: 0 throw is a no-op",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

/* --- Compiler tests --- */

extern void forth_lit(void);
extern void compile_call(void);
extern void compile_ret(void);
extern void compile_literal(void);
extern int64_t state;
extern void forth_colon(void);
extern void forth_semicolon(void);

/*
 * Test forth_lit: compile a tiny code sequence in the code region that
 * calls forth_lit with inline value 42, then returns.
 * Execute it via call_primitive to verify the literal lands on stack.
 *
 * For x86-64 the compiled code is:
 *   CALL forth_lit   (5 bytes)
 *   .quad 42         (8 bytes)
 *   RET              (1 byte)
 *
 * For ARM64 the compiled code is:
 *   STP X29, X30, [SP, #-16]!  (4 bytes, prolog)
 *   BL forth_lit                (4 bytes)
 *   .quad 42                    (8 bytes)
 *   LDP X29, X30, [SP], #16    (4 bytes, epilog)
 *   RET                         (4 bytes)
 */
static void test_lit(void)
{
    int64_t *dsp_in, *dsp_out;

    /* Build a tiny function in the code region that pushes literal 42 */
    init_engine((int64_t)&dict_include);

    uint8_t *code = (uint8_t *)code_base;

#if defined(__x86_64__)
    /* CALL forth_lit (E8 + rel32) */
    code[0] = 0xE8;
    int32_t offset = (int32_t)((uint8_t *)forth_lit - (code + 5));
    *(int32_t *)(code + 1) = offset;
    /* inline value */
    *(int64_t *)(code + 5) = 42;
    /* RET */
    code[13] = 0xC3;
#elif defined(__aarch64__)
    /* STP X29, X30, [SP, #-16]! = 0xA9BF7BFD */
    *(uint32_t *)(code + 0) = 0xA9BF7BFD;
    /* BL forth_lit */
    int32_t bl_offset = (int32_t)((uint8_t *)forth_lit - (code + 4)) >> 2;
    *(uint32_t *)(code + 4) = 0x94000000 | (bl_offset & 0x03FFFFFF);
    /* inline value */
    *(int64_t *)(code + 8) = 42;
    /* LDP X29, X30, [SP], #16 = 0xA8C17BFD */
    *(uint32_t *)(code + 16) = 0xA8C17BFD;
    /* RET = 0xD65F03C0 */
    *(uint32_t *)(code + 20) = 0xD65F03C0;
    __builtin___clear_cache((char *)code, (char *)(code + 24));
#endif

    dsp_in = setup_0();
    call_primitive((void *)code, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == 42)
        pass("LIT: pushes inline 42");
    else
        fail("LIT: pushes inline 42",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

static void test_lit_negative(void)
{
    int64_t *dsp_in, *dsp_out;

    init_engine((int64_t)&dict_include);

    uint8_t *code = (uint8_t *)code_base;

#if defined(__x86_64__)
    code[0] = 0xE8;
    int32_t offset = (int32_t)((uint8_t *)forth_lit - (code + 5));
    *(int32_t *)(code + 1) = offset;
    *(int64_t *)(code + 5) = -7;
    code[13] = 0xC3;
#elif defined(__aarch64__)
    *(uint32_t *)(code + 0) = 0xA9BF7BFD;
    int32_t bl_offset = (int32_t)((uint8_t *)forth_lit - (code + 4)) >> 2;
    *(uint32_t *)(code + 4) = 0x94000000 | (bl_offset & 0x03FFFFFF);
    *(int64_t *)(code + 8) = -7;
    *(uint32_t *)(code + 16) = 0xA8C17BFD;
    *(uint32_t *)(code + 20) = 0xD65F03C0;
    __builtin___clear_cache((char *)code, (char *)(code + 24));
#endif

    dsp_in = setup_0();
    call_primitive((void *)code, dsp_in, &dsp_out);

    if (stack_depth(dsp_out) == 1 && dsp_out[0] == -7)
        pass("LIT: pushes inline -7");
    else
        fail("LIT: pushes inline -7",
             "[0]=%ld depth=%d", dsp_out[0], stack_depth(dsp_out));
}

extern char dict_fill;         /* the newest built-in word: all of them */

/* Evaluate a line that leaves one number. */
static int64_t eval_1(const char *src, int *depth)
{
    int64_t *dsp_in, *dsp_out;
    init_engine((int64_t)&dict_fill);
    dsp_in = setup_2((int64_t)src, strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);
    *depth = stack_depth(dsp_out);
    return *depth >= 1 ? dsp_out[0] : -1;
}

/* The word-type code each defining word leaves in the header (Flags2). */
static void test_type_codes(void)
{
    static const struct { const char *name, *src; int64_t want; } t[] = {
        { "type code: colon word 0",  ": w 1 ; (latest@) 9 + c@ 15 and", 0 },
        { "type code: defer 1",       "defer w (latest@) 9 + c@", 1 },
        { "type code: value 2",       "5 value w (latest@) 9 + c@", 2 },
        { "type code: constant 4",    "5 constant w (latest@) 9 + c@", 4 },
        { "type code: create 5",      "create w (latest@) 9 + c@", 5 },
        { "type code: does> 6",
          ": mk create does> ; mk w (latest@) 9 + c@", 6 },
        /* A header is in a region of its own. HERE is for data. */
        { "header: a colon word's is 48 bytes",
          "(header-here) : w [ ] 1 ; (header-here) swap -", 48 },
        { "header: ...and a short one's has a cell for each number and word in it",
          "(header-here) : w 1 2 + ( a ) ; (header-here) swap -", 72 },
        { "header: ...and it does not move HERE", "here : w 1 ; here swap -", 0 },
        { "header: a created word's does not move HERE, its record does",
          "here create w here swap -", 16 },
    };
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        int depth;
        int64_t got = eval_1(t[i].src, &depth);
        if (depth == 1 && got == t[i].want) pass(t[i].name);
        else fail(t[i].name, "got %ld depth=%d", got, depth);
    }
}

/* (name-end?): true where PARSE-WORD left >IN, false once something else moved
 * it, and true again after a nested EVALUATE. */
static void test_name_end(void)
{
    static const struct { const char *name, *src; int64_t want; } t[] = {
        { "(name-end?): after PARSE-WORD, not after PARSE",
          ": t parse-word 2drop (name-end?) 10 * 41 parse 2drop (name-end?) + ;"
          " t ab x)", -10 },
        { "(name-end?): not when >IN has moved",
          ": t 1 >in +! (name-end?) ; t  ", 0 },
        { "(name-end?): kept across EVALUATE",
          ": t s\" 1 drop\" evaluate (name-end?) ; t", -1 },
    };
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        int depth;
        int64_t got = eval_1(t[i].src, &depth);
        if (depth == 1 && got == t[i].want) pass(t[i].name);
        else fail(t[i].name, "got %ld depth=%d", got, depth);
    }
}

/* `;` goes by the open header, not by STATE, which `[` has made 0. */
static void test_semicolon_state_0(void)
{
    static const struct { const char *name, *src; int64_t want; } t[] = {
        { "; ends a definition while STATE is 0",
          ": p postpone ; ; : w 42 [ p (latest@) 8 + c@ 64 and", 0 },
        { "; with nothing open compiles nothing",
          ": p postpone ; ; create x (code-here) p (code-here) -", 0 },
    };
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        int depth;
        int64_t got = eval_1(t[i].src, &depth);
        if (depth == 1 && got == t[i].want) pass(t[i].name);
        else fail(t[i].name, "got %ld depth=%d", got, depth);
    }
}

extern char compiler_state, compiler_state_end;
extern int64_t colon_code_len_addr, colon_dsp;
extern char dict_anchor, dict_open;
extern int64_t do_depth, leave_count, locals_count;
extern char locals_names, leave_stack;
extern int64_t tail_end, tail_join, tail_unloops, tail_unclean, tail_by_hand;
extern int64_t tail_self_count, tail_self_sites;
extern int64_t wait_count, wait_direct, wait_items;
extern int64_t body_kind, body_count, body_at, body_kinds, body_items;
extern int64_t optimize;
extern void compiler_state_save(void *buf);
extern void compiler_state_restore(const void *buf);

static void test_compiler_state(void)
{
    static uint8_t was[4096], buf[4096];
    uint8_t *cs = (uint8_t *)&compiler_state;
    size_t n = &compiler_state_end - &compiler_state, i;
    const void *parts[] = { &state, &colon_code_len_addr, &colon_dsp,
        &dict_anchor, &dict_open, &do_depth, &leave_count, &locals_count,
        &locals_names, &leave_stack, &tail_end, &tail_join, &tail_unloops,
        &tail_unclean, &tail_by_hand, &tail_self_count, &tail_self_sites,
        &wait_count, &wait_direct, &wait_items,
        &body_kind, &body_count, &body_at, &body_kinds, &body_items };
    int ok = n > 0 && n % 8 == 0 && n + 16 <= sizeof buf;

    for (i = 0; i < sizeof parts / sizeof parts[0]; i++)
        ok = ok && (uint8_t *)parts[i] >= cs && (uint8_t *)parts[i] < cs + n;
    if (!ok) { fail("compiler state: one block", "size=%zu", n); return; }
    pass("compiler state: one block");

    memcpy(was, cs, n);
    for (i = 0; i < n; i++) cs[i] = (uint8_t)(i * 7 + (i >> 8) + 1);
    state = 1; do_depth = 2; leave_count = 3; locals_count = 4;
    memset(buf, 0xA5, sizeof buf);
    compiler_state_save(buf + 8);
    ok = memcmp(buf + 8, cs, n) == 0;
    for (i = 0; i < 8; i++) ok = ok && buf[i] == 0xA5 && buf[8 + n + i] == 0xA5;
    if (ok) pass("compiler state: save copies the block and no more");
    else    fail("compiler state: save copies the block and no more", "size=%zu", n);

    uint8_t before = cs[-1], after = cs[n];
    memset(cs, 0, n);
    compiler_state_restore(buf + 8);
    if (memcmp(buf + 8, cs, n) == 0 && state == 1 && do_depth == 2
        && leave_count == 3 && locals_count == 4
        && cs[-1] == before && cs[n] == after)
        pass("compiler state: restore puts it all back");
    else
        fail("compiler state: restore puts it all back",
             "state=%ld do_depth=%ld", state, do_depth);
    memcpy(cs, was, n);
}

/* --- Tail calls --- */

/* What the last instructions of `t` are, for a definition compiled by src, which
 * leaves ( xt-of-t end-of-t callee ). A jump: x86-64 E9 rel32; ARM64 the LDP of
 * the return address and then B. Returns 'j', 'c' for a call and a return, or
 * '?' for anything else; the target has to be the callee in both. */
static int last_way_out(const char *src)
{
    int64_t *dsp_in, *dsp_out;
    init_engine((int64_t)&dict_fill);
    dsp_in = setup_2((int64_t)src, strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);
    if (stack_depth(dsp_out) != 3) return '?';
    int64_t callee = dsp_out[0], end = dsp_out[1], xt = dsp_out[2];
#if defined(__x86_64__)
    uint8_t *e = (uint8_t *)end;
    if (end - 5 >= xt && e[-5] == 0xE9 && end + *(int32_t *)(e - 4) == callee)
        return 'j';
    if (end - 6 >= xt && e[-1] == 0xC3 && e[-6] == 0xE8
        && end - 1 + *(int32_t *)(e - 5) == callee)
        return 'c';
#else
    uint32_t *e = (uint32_t *)end;
    #define REL26(w) ((int64_t)((int32_t)((w) << 6) >> 6) * 4)
    /* A definition left with no call has a NOP where the LDP was. */
    if (end - 8 >= xt && (e[-2] == 0xA8C17BFD || e[-2] == 0xD503201F)
        && (e[-1] & 0xFC000000) == 0x14000000 && end - 4 + REL26(e[-1]) == callee)
        return 'j';
    if (end - 12 >= xt && e[-1] == 0xD65F03C0 && e[-2] == 0xA8C17BFD
        && (e[-3] & 0xFC000000) == 0x94000000 && end - 12 + REL26(e[-3]) == callee)
        return 'c';
#endif
    return '?';
}

static void test_tail_calls(void)
{
    static const struct { const char *name, *src; int on; int want; } t[] = {
        { "tail call: a colon word is jumped to",
          ": p [ ] 1 drop ; : t p ; ' t (code-here) ' p", 1, 'j' },
        { "tail call: a primitive is jumped to",
          ": t depth ; ' t (code-here) ' depth", 1, 'j' },
        { "tail call: recurse is jumped to",
          ": t 1 drop recurse ; ' t (code-here) over", 1, 'j' },
        { "tail call: r> stays a call, when it is one",
          ": t [ ' r> compile, ] ; ' t (code-here) ' r>", 1, 'c' },
        { "tail call: execute stays a call",
          ": t execute ; ' t (code-here) ' execute", 1, 'c' },
        { "tail call: a word that is not clean stays a call",
          ": p r> drop ; : t p ; ' t (code-here) ' p", 1, 'c' },
        { "tail call: a return a branch lands on stays",
          ": p [ ] 1 drop ; : t if p then ; ' t (code-here) ' p", 1, 'c' },
        { "tail call: none with the switch off",
          ": p [ ] 1 drop ; : t p ; ' t (code-here) ' p", 0, 'c' },
    };
    int64_t was = optimize;
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        optimize = t[i].on ? -1 : 0;
        int got = last_way_out(t[i].src);
        if (got == t[i].want) pass(t[i].name);
        else fail(t[i].name, "got '%c', expected '%c'", got, t[i].want);
    }
    optimize = was;
}

/* --- Waiting constants --- */

#if defined(__x86_64__)
#define SHAPE(x86, arm) x86
#else
#define SHAPE(x86, arm) arm
#endif

/* The code of `t` in hex, for a definition compiled by src, which leaves
 * ( addr xt-of-t end-of-t ). On ARM64 it is one word at a time, without the STP
 * it starts with. An instruction that holds addr has its offset replaced by "@",
 * so what matches is that it reaches addr and not where t happens to be. On ARM64
 * two of them do: "PAGEn@", an ADRP of register n, and any after it that adds the low
 * 12 bits to that register. */
static void shape(const char *src, char *out, size_t room)
{
    int64_t *dsp_in, *dsp_out;
    init_engine((int64_t)&dict_fill);
    dsp_in = setup_2((int64_t)src, strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);
    *out = 0;
    if (stack_depth(dsp_out) != 3) { snprintf(out, room, "did not compile"); return; }
    int64_t end = dsp_out[0], xt = dsp_out[1], addr = dsp_out[2];
    size_t n = 0;
#if defined(__x86_64__)
    for (uint8_t *p = (uint8_t *)xt; (int64_t)p < end && n + 8 < room; p++) {
        int64_t next = (int64_t)p + 4 + *(int32_t *)p;
        /* an immediate after the offset counts: up to four bytes */
        if ((int64_t)p + 4 <= end && addr >= next && addr <= next + 4) {
            n += snprintf(out + n, room - n, "@");
            p += 3;
        } else n += snprintf(out + n, room - n, "%02X", *p);
    }
#else
    uint32_t paged = 32;                /* the register its page is in */
    for (uint32_t *p = (uint32_t *)xt + 1; (int64_t)p < end && n + 12 < room; p++) {
        uint32_t w = *p;
        int64_t rel = (int64_t)((int32_t)(w << 8) >> 13);       /* bits 23:5 */
        /* an ADD, or a load or a store, which counts in what it moves */
        int low = (w & 0xFFC00000) == 0x91000000 ? 0
                : (w & 0x3F000000) == 0x39000000 ? (int)(w >> 30) : -1;
        if ((w & 0x9F000000) == 0x90000000
            && ((int64_t)p >> 12) + rel * 4 + (w >> 29 & 3) == addr >> 12) {
            n += snprintf(out + n, room - n, "PAGE%u@ ", w & 31);
            paged = w & 31;
            continue;
        }
        if ((w >> 5 & 31) == paged && low >= 0
            && (int64_t)(w >> 10 & 0xFFF) << low == (addr & 0xFFF))
            n += snprintf(out + n, room - n, "%08X@ ", w & ~(0xFFFu << 10));
        else n += snprintf(out + n, room - n, "%08X ", w);
    }
#endif
}

static void test_waiting_shapes(void)
{
#define T(code) "create v 0 , v : t " code " ; ' t (code-here)"
#define NEED "F940027F "            /* LDR XZR, [X19] */
#define SAVE "F81F8E74 "            /* STR X20, [X19, #-8]! */
#define POP  "F8408674 "            /* LDR X20, [X19], #8 */
#define OUT  "D503201F D65F03C0 "   /* NOP ; RET: none of these makes a call */
#define NEEDX "498B07"              /* mov (%r15), %rax */
#define SAVEX "4983EF084D8937"      /* sub $8, %r15 ; mov %r14, (%r15) */
    static const struct { const char *name, *src, *want; } t[] = {
        { "waiting: 1024 4 * is one number", T("1024 4 *"),
          SHAPE(SAVEX "41BE00100000C3", SAVE "D2820014 " OUT) },
        { "waiting: 4 + is one add", T("4 +"),
          SHAPE(NEEDX "4983C604C3", NEED "91001294 " OUT) },
        { "waiting: -4 + is one subtract", T("-4 +"),
          SHAPE(NEEDX "4983EE04C3", NEED "D1001294 " OUT) },
        { "waiting: 4095 + is the last plain immediate on ARM64", T("4095 +"),
          SHAPE(NEEDX "4981C6FF0F0000C3", NEED "913FFE94 " OUT) },
        { "waiting: 4096 + is shifted on ARM64", T("4096 +"),
          SHAPE(NEEDX "4981C600100000C3", NEED "91400694 " OUT) },
        { "waiting: 4097 + needs a register on ARM64", T("4097 +"),
          SHAPE(NEEDX "4981C601100000C3", NEED "D282002A 8B0A0294 " OUT) },
        { "waiting: 127 and", T("127 and"),
          SHAPE(NEEDX "4983E67FC3", NEED "92401A94 " OUT) },
        { "waiting: 4080 or, a run in the middle", T("4080 or"),
          SHAPE(NEEDX "4981CEF00F0000C3", NEED "B27C1E94 " OUT) },
        { "waiting: 10 xor, no run", T("10 xor"),
          SHAPE(NEEDX "4983F60AC3", NEED "D280014A CA0A0294 " OUT) },
        { "waiting: 3 lshift", T("3 lshift"),
          SHAPE(NEEDX "49C1E603C3", NEED "D37DF294 " OUT) },
        { "waiting: 67 rshift counts modulo 64", T("67 rshift"),
          SHAPE(NEEDX "49C1EE03C3", NEED "D343FE94 " OUT) },
        { "waiting: 5 <", T("5 <"),
          SHAPE(NEEDX "4983FE05410F9CC6450FB6F649F7DEC3", NEED "F100169F DA9FA3F4 " OUT) },
        { "waiting: v @ is one load", T("v @"),
          SHAPE(SAVEX "4C8B35@C3", "PAGE10@ " SAVE "F9400154@ " OUT) },
        { "waiting: v c@", T("v c@"),
          SHAPE(SAVEX "440FB635@C3", "PAGE10@ " SAVE "39400154@ " OUT) },
        { "waiting: v ! is one store", T("v !"),
          SHAPE(NEEDX "4C8935@4D8B374983C708C3", NEED "PAGE10@ F9000154@ " POP OUT) },
        { "waiting: 5 v !", T("5 v !"),
          SHAPE("48C705@05000000C3", "D28000A9 PAGE10@ F9000149@ " OUT) },
        { "waiting: 1 v +!", T("1 v +!"),
          SHAPE("488305@01C3", "PAGE11@ F9400169@ 91000529 F9000169@ " OUT) },
        { "waiting: v alone is its address", T("v"),
          SHAPE(NULL, SAVE "PAGE20@ 91000294@ " OUT) },
        { "copied: dup is its own instructions", T("dup"),
          SHAPE(NEEDX SAVEX "C3", NEED SAVE OUT) },
        { "swap, among everything that waits", T("5 dup invert v @ swap"),
          SHAPE("488B35@" "4983EF18" "4D897710" "49C7470805000000" "498937" "49C7C6FAFFFFFFC3",
                "PAGE10@ F9400141@ "        /* LDR X1, v */
                "F81E8E61 "                 /* STR X1, [X19, #-24]! */
                "D28000A9 A900D269 "        /* MOV X9, #5 ; STP X9, X20, [X19, #8] */
                "928000B4 " OUT) },
        { "waiting: 2 pick", T("2 pick"),
          SHAPE("498B4710" SAVEX "4D8B7710C3", "F9400A7F " SAVE "F9400A74 " OUT) },
    };
    int64_t was = optimize;
    char got[256];
    optimize = -1;
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        if (!t[i].want) continue;           /* x86-64 holds the address itself */
        shape(t[i].src, got, sizeof got);
        if (strcmp(got, t[i].want) == 0) pass(t[i].name);
        else fail(t[i].name, "got %s, expected %s", got, t[i].want);
    }
    optimize = was;
}

/* After each line nothing may wait, however the line ended. */
static void test_waiting_forgotten(void)
{
    static const struct { const char *name, *src; } t[] = {
        { "waiting: nothing after `;`",               ": t 5 ;" },
        { "waiting: nothing after an unfinished line", ": t 5" },
        { "waiting: nothing after `[`",               ": t 5 [" },
    };
    int64_t was = optimize, *dsp_in, *dsp_out;
    optimize = -1;
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        init_engine((int64_t)&dict_fill);
        dsp_in = setup_2((int64_t)t[i].src, strlen(t[i].src));
        call_primitive(forth_evaluate, dsp_in, &dsp_out);
        if (wait_count == 0 && wait_direct == 0) pass(t[i].name);
        else fail(t[i].name, "wait_count=%ld wait_direct=%ld", wait_count, wait_direct);
        state = 0;
    }
    optimize = was;
}

/* What waits has a fixed room. Words that add items must not run past its end,
 * where nothing else would notice at once. */
static void test_waiting_room(void)
{
    const char *src = ": t 1 2 2dup 2dup 2dup 2dup 2dup 2dup 2dup 2dup 2dup 2dup"
                      " dup dup dup tuck tuck over over ; t";
    int64_t was = optimize, *dsp_in, *dsp_out;
    uint8_t *end = (uint8_t *)&compiler_state_end, keep[256];
    int ok = 1;
    optimize = -1;
    init_engine((int64_t)&dict_fill);
    memcpy(keep, end, sizeof keep);
    memset(end, 0xA5, sizeof keep);
    dsp_in = setup_2((int64_t)src, strlen(src));
    call_primitive(forth_evaluate, dsp_in, &dsp_out);
    for (unsigned i = 0; i < sizeof keep; i++) ok = ok && end[i] == 0xA5;
    memcpy(end, keep, sizeof keep);
    if (ok && stack_depth(dsp_out) == 29) pass("waiting: more than there is room for");
    else fail("waiting: more than there is room for", "%s, depth=%d",
              ok ? "in bounds" : "ran past the end", stack_depth(dsp_out));
    optimize = was;
}

/* --- Stack guard tests --- */

/* Helper: call primitive with given stack setup and return the error_flag */
static int64_t call_check_error(void *fn, int64_t *dsp_in)
{
    int64_t *dsp_out;
    error_flag = 0;
    call_primitive(fn, dsp_in, &dsp_out);
    return error_flag;
}

/* + on empty stack should trigger underflow */
static void test_underflow_add(void)
{
    int64_t err = call_check_error(forth_add, setup_0());
    if (err == 1)
        pass("guard: + on empty stack triggers underflow");
    else
        fail("guard: + on empty stack triggers underflow",
             "error_flag=%ld (expected 1)", err);
}

/* SWAP on 1 item should trigger underflow */
static void test_underflow_swap(void)
{
    int64_t err = call_check_error(forth_swap, setup_1(42));
    if (err == 1)
        pass("guard: SWAP on 1 item triggers underflow");
    else
        fail("guard: SWAP on 1 item triggers underflow",
             "error_flag=%ld (expected 1)", err);
}

/* ! on 1 item should trigger underflow (needs 2) */
static void test_underflow_store(void)
{
    int64_t dummy = 0;
    int64_t err = call_check_error(forth_store, setup_1((int64_t)&dummy));
    if (err == 1)
        pass("guard: ! on 1 item triggers underflow");
    else
        fail("guard: ! on 1 item triggers underflow",
             "error_flag=%ld (expected 1)", err);
}

/* DUP in a loop should eventually trigger overflow */
static void test_overflow_dup(void)
{
    int64_t *dsp_out;
    int64_t *dsp = setup_1(1);

    error_flag = 0;
    /* DUP 600 times — stack is 512 cells, should overflow */
    for (int i = 0; i < 600 && error_flag == 0; i++) {
        call_primitive(forth_dup, dsp, &dsp_out);
        dsp = dsp_out;
    }
    if (error_flag == 2)
        pass("guard: DUP loop triggers overflow");
    else
        fail("guard: DUP loop triggers overflow",
             "error_flag=%ld (expected 2)", error_flag);
}

/* + with valid 2 items should NOT trigger error */
static void test_no_underflow_add(void)
{
    int64_t *dsp_in, *dsp_out;
    dsp_in = setup_2(10, 20);
    error_flag = 0;
    call_primitive(forth_add, dsp_in, &dsp_out);
    if (error_flag == 0 && stack_depth(dsp_out) == 1 && dsp_out[0] == 30)
        pass("guard: + with 2 items succeeds (no false alarm)");
    else
        fail("guard: + with 2 items succeeds (no false alarm)",
             "error_flag=%ld [0]=%ld depth=%d",
             error_flag, dsp_out[0], stack_depth(dsp_out));
}

/* --- Main --- */

int main(void)
{
    printf("BasicForth Unit Tests\n");
    printf("=====================\n");

    /* Initialize sp0 so stack guards work correctly */
    sp0 = (int64_t)&data_stack_top;

    section("Stack Primitives");
    test_dup();
    test_drop();
    test_swap();
    test_over();

    section("Arithmetic");
    test_add();
    test_add_negative();
    test_sub();
    test_negate();
    test_negate_negative();
    test_mul();
    test_mul_negative();
    test_divmod();
    test_divmod_exact();
    test_divmod_negative();
    test_divmod_overflow();
    test_divmod_by_zero();
    test_m_star_sm_rem();
    test_divide_edges();
    test_double_divide_edges();
    test_one_plus();
    test_one_minus();
    test_scaling();
    test_abs();
    test_abs_positive();
    test_min();
    test_min_negative();
    test_max();
    test_max_negative();
    test_min_max_table();

    section("Comparisons");
    test_equal_true();
    test_equal_false();
    test_less_true();
    test_less_false();
    test_less_equal();
    test_less_negative();
    test_greater_true();
    test_greater_false();
    test_comparison_table();
    test_zero_comparison_table();
    test_zero_equal_true();
    test_zero_equal_false();
    test_zero_less_true();
    test_zero_less_false();
    test_zero_less_zero();

    section("Logic");
    test_and();
    test_or();
    test_xor();
    test_invert();
    test_invert_true();

    section("Stack Operations");
    test_rot();
    test_nip();
    test_tuck();
    test_two_dup();
    test_two_drop();
    test_depth_empty();
    test_depth_three();
    test_question_dup_nonzero();
    test_question_dup_zero();

    section("Return Stack");
    test_to_r_r_from_round_trip();
    test_r_fetch();
    test_two_r();

    section("Roll");
    test_roll();
    test_roll_bottom();

    section("Number Parsing");
    base = 10;
    test_number();

    section("Memory Access");
    test_fetch();
    test_store();
    test_plus_store();
    test_two_store();
    test_copies();
    test_fill();
    test_two_fetch();
    test_cfetch();
    test_cstore();

    section("Dictionary Lookup");
    init_engine((int64_t)&dict_include);
    test_find();

    section("Parse Word");
    test_parse_word_single();
    test_parse_word_spaces();
    test_parse_word_empty();

    section("Comment Words");
    test_paren();
    test_paren_no_close();
    test_backslash();

    section("Evaluate");
    test_evaluate_number();
    test_evaluate_expression();
    test_evaluate_preserves_source();
    test_refill_buffer();
    test_save_input();

    section("Execute");
    test_execute();
    test_execute_add();

    section("Catch/Throw");
    test_catch_clean();
    test_defer_store();
    test_catch_throw();
    test_catch_depth_restore();
    test_throw_zero();

    section("Compiler");
    /* The code region is executable in the real program. */
    regions_init();
    mprotect((void *)code_base, code_limit - code_base, PROT_READ | PROT_WRITE | PROT_EXEC);
    test_lit();
    test_lit_negative();
    test_type_codes();
    test_semicolon_state_0();
    test_name_end();
    test_compiler_state();

    section("Tail Calls");
    test_tail_calls();

    section("Waiting Constants");
    test_waiting_shapes();
    test_waiting_forgotten();
    test_waiting_room();

    /* Stack underflow/overflow is caught by guard pages (SIGSEGV handler)
     * in the real binary. Guard pages don't exist in the test binary, so
     * we only test that valid operations don't produce false alarms. */
    section("Stack Guards");
    test_no_underflow_add();

    printf("\n=====================\n");
    printf("%d passed, %d failed, %d total\n", passed, failed, passed + failed);

    return failed ? 1 : 0;
}
