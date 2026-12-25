#include <stdio.h>
#include <stdlib.h>
#include <time.h>
typedef long (*kern)(long *ds, long start, long end, long reps, long tos);
#define D(n) long n(long*,long,long,long,long)
D(sa);D(sr);D(sf);D(sw);D(sd);D(ba);D(br);D(bw);
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec*1e-9;}
int main(int argc,char**argv){
  long reps = argc>1?atol(argv[1]):100000;
  static long lst[6001], stk[4096]; static char flags[8200];
  for(int i=0;i<6001;i++) lst[i]=6001-i;
  long f=(long)flags, l=(long)lst;
  struct {const char*n; kern f; long s,e,tos; double per;} K[]={
   {"sieve now                      ",sa,f,f+8190,3,2730.0},
   {"sieve pair in registers        ",sr,f,f+8190,3,2730.0},
   {"sieve i folded, pair in memory ",sf,f,f+8190,3,2730.0},
   {"sieve registers and i folded   ",sw,f,f+8190,3,2730.0},
   {"sieve ... and dup +loop as one ",sd,f,f+8190,3,2730.0},
   {"bubble now                     ",ba,l,l+48000,0,6000.0},
   {"bubble pair in registers       ",br,l,l+48000,0,6000.0},
   {"bubble registers, i, step known",bw,l,l+48000,0,6000.0}};
  for(int round=0;round<3;round++)
   for(unsigned k=0;k<sizeof K/sizeof K[0];k++){
    double t=now(); long r=K[k].f(stk+2048,K[k].s,K[k].e,reps,K[k].tos); t=now()-t;
    printf("%s %.3f ns/pass  (tos %ld)\n",K[k].n,t*1e9/(reps*K[k].per),r);
   }
  return 0;}
