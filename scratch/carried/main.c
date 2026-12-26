/* Two loops timed as BasicForth compiles them today (v0) and by hand with the stack
 * items of the loop kept in registers across its branch back (v2). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
long enter1(void *word, long *dsp, long tos, long **dsp_out);
#define W(n) void n(void)
W(v0_primes); W(v2a_primes); W(v2b_primes); W(v0_innerproduct); W(v2_innerproduct);
unsigned char flags_data[8192]; long eflag_var;
static long ima[10000], imb[10000], stk[8192];
#define SP (stk + 4096)
static long seed, *out, depth_wrong;
static long rnd(void) { seed = (seed * 1309 + 13849) & 65535; return seed; }
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec * 1e-6; }
static long siev(void *w) {
    long sum = 0;
    eflag_var = (long)flags_data + 8190;
    for (int i = 0; i < 1000; i++) { sum += enter1(w, SP, 7, &out); depth_wrong += out != SP - 1 || SP[-1] != 7; }
    for (int i = 0; i < 8190; i++) sum = sum * 31 + flags_data[i];
    return sum;
}
static long matrix(void *w) {
    long sum = 0;
    for (int i = 0; i < 100; i++)
        for (int j = 0; j < 100; j++) {
            SP[0] = (long)&ima[i * 100];
            sum = sum * 31 + enter1(w, SP, (long)&imb[j], &out); depth_wrong += out != SP + 1;
        }
    return sum;
}
struct k { const char *prog, *how; long (*run)(void *); void *w; int reps; };
int main(int argc, char **argv) {
    int rounds = argc > 1 ? atoi(argv[1]) : 5;
    seed = 74755;
    for (int i = 0; i < 10000; i++) { long r = rnd(); ima[i] = r - r / 120 * 120 - 60; }
    for (int i = 0; i < 10000; i++) { long r = rnd(); imb[i] = r - r / 120 * 120 - 60; }
    struct k K[] = {
        {"siev", "v0", siev, v0_primes, 3}, {"siev", "v2a", siev, v2a_primes, 3}, {"siev", "v2b", siev, v2b_primes, 3},
        {"matrix", "v0", matrix, v0_innerproduct, 40}, {"matrix", "v2", matrix, v2_innerproduct, 40},
    };
    int n = sizeof K / sizeof *K; double best[8]; long res[8];
    for (int k = 0; k < n; k++) best[k] = 1e30;
    for (int r = 0; r < rounds; r++)
        for (int k = 0; k < n; k++) {
            double t = now();
            for (int i = 0; i < K[k].reps; i++) res[k] = K[k].run(K[k].w);
            t = (now() - t) / K[k].reps;
            if (t < best[k]) best[k] = t;
        }
    int bad = 0;
    for (int k = 0; k < n; k++) {
        int base = k; while (strcmp(K[base].how, "v0")) base--;
        int same = res[k] == res[base]; bad += !same;
        printf("%-7s %-3s %8.3f ms  %.2f  %s\n", K[k].prog, K[k].how, best[k], best[k] / best[base], same ? "" : "WRONG RESULT");
    }
    if (depth_wrong) printf("stack depth wrong %ld times\n", depth_wrong);
    return bad || depth_wrong;
}
