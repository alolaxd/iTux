/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "winehost.h"
#include "iTuxJIT.h"
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static int run(int argc, char **argv) {
  int code = -1;
  if (argc < 4) return 2;
  if (getenv("WINERUN_NOPLAN")) {
    itux_jit_status s = itux_jit_init(512 << 20);
    if (s) fprintf(stderr, "winerun: %s\n", itux_jit_status_text(s));
  } else {
    char msg[256];
    int bad = itux_wine_create_pool(argv[2], 96 << 20, msg, sizeof msg);
    fprintf(stderr, "winerun: %s\n", msg);
    if (bad) return 2;
  }
  if (getenv("WINEPREFIX")) itux_wine_prepare(getenv("WINEPREFIX"), argv[2]);
  int r = itux_wine_run(argv[1], argv[2], argc - 3, argv + 3, getenv("WINERUN_TIMEOUT") ? atoi(getenv("WINERUN_TIMEOUT")) : 60, &code);
  fprintf(stderr, "winerun: result %d, exit code %d, pool peak %lu MB, still one process (pid %d)\n", r, code, itux_wine_pool_peak() >> 20, getpid());
  return r ? 3 : code;
}
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
static int ac;
static char **av;
static void *runner(void *arg) { exit(run(ac, av)); }
/* Graphics code uses the main thread, as in the app, so it must keep running its loop. */
int main(int argc, char **argv) {
  pthread_t t;
  pthread_attr_t a;
  ac = argc;
  av = argv;
  pthread_attr_init(&a);
  pthread_attr_setstacksize(&a, 8 << 20);
  pthread_create(&t, &a, runner, NULL);
  CFRunLoopAddTimer(CFRunLoopGetMain(), CFRunLoopTimerCreate(NULL, 1e12, 1e9, 0, 0, NULL, NULL), kCFRunLoopCommonModes);
  CFRunLoopRun();
  return 0;
}
#endif
