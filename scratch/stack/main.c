/* Four benchmarks' hot words, timed as BasicForth compiles them today (v0) and as
 * written by hand for two ways of keeping stack items in registers (v1, v4).
 * See RESULTS.md. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* enter1: a word that has the top of the stack in one register, and the rest in
 * memory at dsp. enter3: the top three in registers. Both give back the top. */
long enter1(void *word, long *dsp, long tos, long **dsp_out);
long enter3(void *word, long *dsp, long tos, long nos, long third, long **dsp_out);

#define W(n) void n(void)
W(v0_innerproduct); W(v1_innerproduct); W(v4_innerproduct);
W(v0_bubble); W(v1_bubble);
W(v0_iterations); W(v1_iterations); W(v4_iterations);
W(v0_fib); W(v1_fib); W(v4_fib);

long list_data[6000];
static long pristine[6000], ima[10000], imb[10000];
static long stk[8192];
#define SP (stk + 4096)
static long seed;
static long rnd(void) { seed = (seed * 1309 + 13849) & 65535; return seed; }
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec * 1e-6; }
static long *out;
static long depth_wrong;

static long call2(void *w, int regs, long a, long b) {      /* ( a b -- x ) */
    long r;
    if (regs == 3) { r = enter3(w, SP, b, a, 0, &out); depth_wrong += out != SP + 1; }
    else { SP[0] = a; r = enter1(w, SP, b, &out); depth_wrong += out != SP + 1; }
    return r;
}

static long matrix(void *w, int regs) {
    long sum = 0;
    for (int i = 0; i < 100; i++)
        for (int j = 0; j < 100; j++)
            sum = sum * 31 + call2(w, regs, (long)&ima[i * 100], (long)&imb[j]);
    return sum;
}
static long bubble(void *w, int regs) {
    long sum = 0;
    memcpy(list_data, pristine, sizeof pristine);
    enter1(w, SP, 0, &out); depth_wrong += out != SP - 1;
    for (int i = 0; i < 6000; i++) sum = sum * 31 + list_data[i];
    return sum;
}
static long mandel(void *w, int regs) {
    long sum = 0;
    for (long y = 0; y < 160; y++)
        for (long x = 0; x < 240; x++)
            sum += call2(w, regs, x * 49152 / 240 - 32768, y * 32768 / 160 - 16384);
    return sum;
}
static long fib(void *w, int regs) {
    long r;
    if (regs == 3) { r = enter3(w, SP, 34, 0, 0, &out); depth_wrong += out != SP; }
    else { r = enter1(w, SP, 34, &out); depth_wrong += out != SP; }
    return r;
}

struct k { const char *prog, *how; long (*run)(void *, int); void *w; int regs; int reps; };
int main(int argc, char **argv) {
    int rounds = argc > 1 ? atoi(argv[1]) : 5;
    seed = 74755;
    for (int i = 0; i < 6000; i++) pristine[i] = rnd();
    seed = 74755;
    for (int i = 0; i < 10000; i++) { long r = rnd(); ima[i] = r - r / 120 * 120 - 60; }
    for (int i = 0; i < 10000; i++) { long r = rnd(); imb[i] = r - r / 120 * 120 - 60; }
    struct k K[] = {
        {"matrix", "v0", matrix, v0_innerproduct, 1, 40},
        {"matrix", "v1", matrix, v1_innerproduct, 1, 40},
        {"matrix", "v4", matrix, v4_innerproduct, 3, 40},
        {"bubble", "v0", bubble, v0_bubble, 1, 3},
        {"bubble", "v1", bubble, v1_bubble, 1, 3},
        {"mandel", "v0", mandel, v0_iterations, 1, 8},
        {"mandel", "v1", mandel, v1_iterations, 1, 8},
        {"mandel", "v4", mandel, v4_iterations, 3, 8},
        {"fib", "v0", fib, v0_fib, 1, 2},
        {"fib", "v1", fib, v1_fib, 1, 2},
        {"fib", "v4", fib, v4_fib, 3, 2},
    };
    int n = sizeof K / sizeof *K;
    double best[32]; long res[32];
    for (int k = 0; k < n; k++) best[k] = 1e30;
    for (int r = 0; r < rounds; r++)
        for (int k = 0; k < n; k++) {
            double t = now();
            for (int i = 0; i < K[k].reps; i++) res[k] = K[k].run(K[k].w, K[k].regs);
            t = (now() - t) / K[k].reps;
            if (t < best[k]) best[k] = t;
        }
    int bad = 0;
    for (int k = 0; k < n; k++) {
        int base = k; while (strcmp(K[base].how, "v0")) base--;
        int same = res[k] == res[base]; bad += !same;
        printf("%-7s %s  %8.3f ms  %.2f  %s\n", K[k].prog, K[k].how, best[k], best[k] / best[base], same ? "" : "WRONG RESULT");
    }
    if (depth_wrong) printf("stack depth wrong %ld times\n", depth_wrong);
    return bad || depth_wrong;
}
