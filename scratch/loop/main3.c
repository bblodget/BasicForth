#include <stdio.h>
#include <stdlib.h>
#include <time.h>
typedef long (*kern)(long *ds, long *arr, long n, long reps, long tos);
#define D(n) long n(long*,long*,long,long,long)
D(fa);D(fb);D(sa);D(sb);
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec*1e-9;}
int main(int argc,char**argv){
  long reps = argc>1?atol(argv[1]):100000;
  static long lst[6000], stk[4096];
  for(int i=0;i<6000;i++) lst[i]=i;
  struct {const char*n; kern f;} K[]={
   {"arr i cells + @ +   as compiled ",fa},
   {"arr i cells + @ +   as one item ",fb},
   {"7 arr i cells + !   as compiled ",sa},
   {"7 arr i cells + !   as one item ",sb}};
  for(int round=0;round<3;round++)
   for(unsigned k=0;k<4;k++){
    double t=now(); long r=K[k].f(stk+2048,lst,6000,reps,0); t=now()-t;
    printf("%s %.3f ns/pass  (tos %ld, a[5] %ld)\n",K[k].n,t*1e9/(reps*6000.0),r,lst[5]);
    for(int i=0;i<6000;i++) lst[i]=i;
   }
  return 0;}
