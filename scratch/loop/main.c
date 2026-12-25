#include <stdio.h>
#include <stdlib.h>
#include <time.h>
typedef long (*kern)(long *ds, long *start, long *end, long reps);
long ka(long*,long*,long*,long), kb(long*,long*,long*,long), kc(long*,long*,long*,long), kd(long*,long*,long*,long);
long ea(long*,long*,long*,long), eb(long*,long*,long*,long);
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec*1e-9;}
int main(int argc,char**argv){
  long reps = argc>1?atol(argv[1]):100000;
  static long lst[6000], stk[4096];
  for(int i=0;i<6000;i++) lst[i]=i;
  struct {const char*n; kern f; long *s,*e; long r; double per;} K[]={
   {"+loop now            ",ka,lst,lst+6000,reps,6000.0},
   {"+loop reg, as today  ",kc,lst,lst+6000,reps,6000.0},
   {"+loop reg, overflow  ",kd,lst,lst+6000,reps,6000.0},
   {"+loop reg, ovf, lit  ",kb,lst,lst+6000,reps,6000.0},
   {"empty loop now       ",ea,(long*)0,(long*)6000,reps,6000.0},
   {"empty loop reg       ",eb,(long*)0,(long*)6000,reps,6000.0}};
  for(int round=0;round<3;round++)
   for(unsigned k=0;k<sizeof K/sizeof K[0];k++){
    double t=now(); long r=K[k].f(stk+2048,K[k].s,K[k].e,K[k].r); t=now()-t;
    printf("%s %.3f ns/pass  (result %ld)\n",K[k].n,t*1e9/(K[k].r*K[k].per),r);
   }
  return 0;}
