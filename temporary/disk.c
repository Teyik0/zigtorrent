#define _GNU_SOURCE
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/uio.h>
#include <time.h>
static ssize_t (*real)(int,const struct iovec*,int,off64_t);
static int64_t rate, latency_ns, free_at, flip_ns, born;
static pthread_mutex_t lock=PTHREAD_MUTEX_INITIALIZER;
static atomic_int active, peak, writes;
static int64_t now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1000000000LL+t.tv_nsec;}
static void until(int64_t at){struct timespec t={at/1000000000LL,at%1000000000LL};while(clock_nanosleep(CLOCK_MONOTONIC,TIMER_ABSTIME,&t,0)){}}
__attribute__((constructor)) static void begin(void){
  real=dlsym(RTLD_NEXT,"pwritev64");
  if(getenv("DISK_MBPS"))rate=atoll(getenv("DISK_MBPS"))*1000000;
  if(getenv("DISK_LATENCY_US"))latency_ns=atoll(getenv("DISK_LATENCY_US"))*1000;
  if(getenv("DISK_FLIP_MS"))flip_ns=atoll(getenv("DISK_FLIP_MS"))*1000000;
  born=now();
}
__attribute__((destructor)) static void end(void){
  if(writes&&getenv("DISK_LOG")){FILE*f=fopen(getenv("DISK_LOG"),"w");if(f){fprintf(f,"%d %d\n",writes,peak);fclose(f);}}
}
ssize_t pwritev64(int fd,const struct iovec*v,int n,off64_t at){
  size_t len=0;for(int i=0;i<n;i++)len+=v[i].iov_len;
  if(len<4096)return real(fd,v,n,at);
  int a=atomic_fetch_add(&active,1)+1,p=peak;while(a>p&&!atomic_compare_exchange_weak(&peak,&p,a)){}
  atomic_fetch_add(&writes,1);
  if(rate){pthread_mutex_lock(&lock);int64_t t=now();if(free_at<t)free_at=t;free_at+=(int64_t)len*1000000000LL/rate;t=free_at;pthread_mutex_unlock(&lock);until(t);}
  if(latency_ns&&(!flip_ns||(now()-born)/flip_ns%2==0))until(now()+latency_ns);
  ssize_t r=real(fd,v,n,at);atomic_fetch_sub(&active,1);return r;
}
ssize_t pwritev(int fd,const struct iovec*v,int n,off64_t at){return pwritev64(fd,v,n,at);}
