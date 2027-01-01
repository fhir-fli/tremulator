// clock_gettime(CLOCK_REALTIME) moved by r55_offset seconds for calls that
// come from openmls's library only.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <string.h>
#include <time.h>
#include <sys/syscall.h>
#include <unistd.h>
static volatile long offset_s = 0;
static volatile long hits = 0;
void r55_set(long s) { offset_s = s; }
long r55_hits(void) { return hits; }
int clock_gettime(clockid_t id, struct timespec *t) {
  int r = syscall(SYS_clock_gettime, id, t);
  if (id == CLOCK_REALTIME && offset_s != 0) {
    Dl_info i;
    if (dladdr(__builtin_return_address(0), &i) && i.dli_fname &&
        strstr(i.dli_fname, "openmls")) { t->tv_sec += offset_s; hits++; }
  }
  return r;
}
