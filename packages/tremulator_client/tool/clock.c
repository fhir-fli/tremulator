// Clocks a test can move, preloaded (LD_PRELOAD): see tool/client_suite.sh.
//   r55_set(s): CLOCK_REALTIME moved by s seconds for openmls's library only
//     (test/review55_test.dart).
//   r56_set(s): moved by s seconds for everybody (test/review56_test.dart).
#define _GNU_SOURCE
#include <dlfcn.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
static volatile long openmls_s = 0, all_s = 0, openmls_hits = 0, all_hits = 0;
void r55_set(long s) { openmls_s = s; }
long r55_hits(void) { return openmls_hits; }
void r56_set(long s) { all_s = s; }
long r56_hits(void) { return all_hits; }
int clock_gettime(clockid_t id, struct timespec *t) {
  int r = syscall(SYS_clock_gettime, id, t);
  if (id != CLOCK_REALTIME) return r;
  if (all_s != 0) { t->tv_sec += all_s; all_hits++; }
  if (openmls_s != 0) {
    Dl_info i;
    if (dladdr(__builtin_return_address(0), &i) && i.dli_fname &&
        strstr(i.dli_fname, "openmls")) { t->tv_sec += openmls_s; openmls_hits++; }
  }
  return r;
}
int gettimeofday(struct timeval *t, void *z) {
  struct timespec n;
  int r = syscall(SYS_clock_gettime, CLOCK_REALTIME, &n);
  (void)z;
  t->tv_sec = n.tv_sec + all_s;
  t->tv_usec = n.tv_nsec / 1000;
  if (all_s != 0) all_hits++;
  return r;
}
