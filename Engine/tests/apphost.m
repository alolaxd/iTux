/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Runs the app's Wine (0) or graphics (1) stage on a Mac: apphost LIBS ROOT EXE PREFIX STAGE */
#import <Foundation/Foundation.h>
#include <pthread.h>
#include "winehost.h"
int itux_wine_test(const char *, const char *, const char *, const char *, void (*)(const char *));
int itux_gfx_test(const char *, const char *, const char *, const char *, int, int, int, void (*)(const char *));
static int e;
static char **v;
static void o(const char *s) { write(e, s, strlen(s)); }
static void *go(void *a) {
  char m[300];
  itux_wine_create_pool(v[2], 96 << 20, m, sizeof m);
  dprintf(e, "pool: %s\n", m);
  int r = atoi(v[5]) ? itux_gfx_test(v[1], v[2], v[3], v[4], 240, 1280, 720, o) : itux_wine_test(v[1], v[2], v[3], v[4], o);
  dprintf(e, "stage result %s\n", r ? "FAIL" : "PASS");
  exit(r);
}
int main(int c, char **av) {
  v = av;
  e = dup(2);
  pthread_t t;
  pthread_attr_t a;
  pthread_attr_init(&a);
  pthread_attr_setstacksize(&a, 64 << 20);
  pthread_create(&t, &a, go, 0);
  [[NSRunLoop mainRunLoop] addPort:[NSMachPort port] forMode:NSDefaultRunLoopMode];
  [[NSRunLoop mainRunLoop] run];
}
