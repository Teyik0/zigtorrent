#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#define BLOCK 16384
#define FRAME (BLOCK + 13)
#define RING 65536
typedef struct { int64_t due; uint32_t block; int kind; } item;
typedef struct { item *v; uint32_t h, t; } ring;
typedef struct { int port; int64_t rate; int id; } peer;
static unsigned char *frames;
static uint32_t blocks, per_piece;
static int64_t half_ns; static int honors, corrupt_peers;
static atomic_uint sent, unique, used, wrong; static atomic_uchar *seen;
static atomic_llong first_ns, t95_ns, t100_ns;
static int64_t now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1000000000LL+t.tv_nsec;}
static void push(ring *r,item i){r->v[r->t++%RING]=i;}
static void put32(unsigned char*p,uint32_t v){v=htonl(v);memcpy(p,&v,4);}
static uint32_t get32(const unsigned char*p){uint32_t v;memcpy(&v,p,4);return ntohl(v);}
static void delivered(uint32_t b){
  if(atomic_exchange(&seen[b],1))return;
  uint32_t n=atomic_fetch_add(&unique,1)+1;
  if(n==(blocks*95+99)/100)atomic_store(&t95_ns,now());
  if(n==blocks)atomic_store(&t100_ns,now());
}
static void serve(int fd,peer *p){
  static __thread unsigned char in[1<<20], bad[FRAME]; size_t have=0; int greeted=0;
  ring arriving={calloc(RING,sizeof(item))},out={calloc(RING,sizeof(item))};
  uint32_t *ready=calloc(RING,4); uint32_t rn=0; int64_t free_at=0;
  size_t at=0; unsigned char rej[17]; int one=1, gave=0;
  setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&one,sizeof one); fcntl(fd,F_SETFL,O_NONBLOCK);
  for(;;){
    int64_t t=now(), next=t+1000000000LL; int want=0;
    while(arriving.h!=arriving.t&&arriving.v[arriving.h%RING].due<=t){
      item i=arriving.v[arriving.h++%RING];
      if(i.kind==6){ready[rn++]=i.block;continue;}
      if(!honors)continue;
      for(uint32_t k=0;k<rn;k++)if(ready[k]==i.block){
        memmove(ready+k,ready+k+1,(rn-k-1)*4);rn--;
        push(&out,(item){t+half_ns,i.block,16});break;}
    }
    if(arriving.h!=arriving.t&&arriving.v[arriving.h%RING].due<next)next=arriving.v[arriving.h%RING].due;
    while(rn){
      if(p->rate){
        if(free_at>t){if(free_at<next)next=free_at;break;}
        if(t-free_at>2000000)free_at=t;
        free_at+=(int64_t)BLOCK*1000000000LL/p->rate;
      } else if(out.h!=out.t)break;
      uint32_t b=ready[0];memmove(ready,ready+1,(--rn)*4);
      atomic_fetch_add(&sent,1);if(!gave){gave=1;atomic_fetch_add(&used,1);}
      push(&out,(item){(p->rate?free_at:t)+half_ns,b,7});
    }
    while(out.h!=out.t){
      item *i=&out.v[out.h%RING];
      if(i->due>t){if(i->due<next)next=i->due;break;}
      const unsigned char*src;size_t len;
      if(i->kind==7){src=frames+(size_t)i->block*FRAME;len=FRAME;if(p->id<corrupt_peers&&i->block%7==3){memcpy(bad,src,FRAME);bad[5000]^=1;src=bad;atomic_fetch_add(&wrong,1);}}
      else{put32(rej,13);rej[4]=16;put32(rej+5,i->block/per_piece);put32(rej+9,i->block%per_piece*BLOCK);put32(rej+13,BLOCK);src=rej;len=17;}
      ssize_t n=send(fd,src+at,len-at,MSG_NOSIGNAL);
      if(n<0){if(errno==EAGAIN){want=1;break;}goto done;}
      at+=n;if(at<len){want=1;break;}
      at=0;if(i->kind==7)delivered(i->block);out.h++;
      if(!p->rate&&rn){next=t;}
    }
    if(rn&&!p->rate&&out.h==out.t)next=t;
    struct pollfd q={fd,POLLIN|(want?POLLOUT:0),0};
    int64_t w=next-now();if(w<0)w=0;struct timespec ts={w/1000000000LL,w%1000000000LL};
    ppoll(&q,1,&ts,0);
    for(;;){
      ssize_t n=recv(fd,in+have,sizeof in-have,0);
      if(n==0)goto done;
      if(n<0){if(errno==EAGAIN)break;goto done;}
      have+=n;size_t o=0;int64_t r=now();
      if(!greeted){
        if(have<68)continue;
        unsigned char h[78];memcpy(h,in,68);memset(h+20,0,8);h[27]=4;
        char id[21];snprintf(id,21,"-FS0001-%012d",p->port);memcpy(h+48,id,20);
        memcpy(h+68,"\0\0\0\1\x0e\0\0\0\1\1",10);
        if(write(fd,h,78)!=78)goto done;greeted=1;o=68;
      }
      while(have-o>=4){
        uint32_t len=get32(in+o);if(len>200000)goto done;if(have-o<len+4)break;
        int k=in[o+4];
        if(len==13&&(k==6||k==8)){
          uint32_t b=get32(in+o+5)*per_piece+get32(in+o+9)/BLOCK;
          if(b>=blocks)goto done;
          long long zero=0;atomic_compare_exchange_strong(&first_ns,&zero,r);
          push(&arriving,(item){r+half_ns,b,k});
        }
        o+=len+4;
      }
      memmove(in,in+o,have-o);have-=o;
    }
  }
done: close(fd);free(arriving.v);free(out.v);free(ready);
}
static int listener[256];
static void *run(void *a){peer*p=a;for(;;){int fd=accept(listener[p->id],0,0);if(fd>=0)serve(fd,p);}return 0;}
int main(int n,char**v){
  if(n<7)return 2;
  if(getenv("CORRUPT"))corrupt_peers=atoi(getenv("CORRUPT"));
  FILE*f=fopen(v[1],"rb");fseek(f,0,SEEK_END);size_t size=ftell(f);rewind(f);
  frames=malloc(size);if(fread(frames,1,size,f)!=size)return 1;
  blocks=size/FRAME;per_piece=atoi(v[2])*1024/BLOCK;half_ns=atof(v[3])*500000;honors=atoi(v[4]);
  int base=atoi(v[5]);seen=calloc(blocks,1);
  sigset_t s;sigemptyset(&s);sigaddset(&s,SIGTERM);pthread_sigmask(SIG_BLOCK,&s,0);
  for(int i=6;i<n;i++){
    peer*p=malloc(sizeof *p);*p=(peer){base+i-6,atoll(v[i])*1000,i-6};
    int one=1,q=socket(AF_INET,SOCK_STREAM,0);setsockopt(q,SOL_SOCKET,SO_REUSEADDR,&one,sizeof one);
    struct sockaddr_in a={.sin_family=AF_INET,.sin_port=htons(p->port)};a.sin_addr.s_addr=htonl(INADDR_ANY);
    if(bind(q,(void*)&a,sizeof a)){perror("bind");return 1;}listen(q,8);listener[p->id]=q;
    pthread_t t;pthread_create(&t,0,run,p);pthread_detach(t);
  }
  puts("ready");fflush(stdout);int g;sigwait(&s,&g);
  printf("{\"wrong\":%u,\"used\":%u,\"sent\":%u,\"unique\":%u,\"blocks\":%u,\"total_ms\":%.1f,\"tail_ms\":%.1f}\n",wrong,used,sent,unique,blocks,(t100_ns-first_ns)/1e6,(t100_ns-t95_ns)/1e6);
  fflush(stdout);_exit(0);
}
