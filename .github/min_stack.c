#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static void *nothing(void *p) { return p; }
__attribute__((constructor)) static void measure(void) {
    unsetenv("LD_PRELOAD");
    for (size_t size = 16384; size <= 1048576; size += 4096) {
        pthread_attr_t attr; pthread_t thread;
        pthread_attr_init(&attr);
        if (pthread_attr_setstacksize(&attr, size)) continue;
        pthread_attr_setguardsize(&attr, sysconf(_SC_PAGESIZE));
        if (pthread_create(&thread, &attr, nothing, 0) == 0) {
            pthread_join(thread, 0);
            dprintf(2, "smallest accepted stack %zu bytes\n", size); return;
        }
    }
    dprintf(2, "no stack size accepted\n");
}
