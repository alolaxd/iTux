/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Runs wintest.exe or gfxtest.exe in the app and forwards its output. */
#include "winehost.h"
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static void (*out)(const char *);
static int pipefd[2];
static int passed, failed, finished;
static const char *tag = "win ";

static void *reader(void *arg) {
  char line[512];
  FILE *f = fdopen(pipefd[0], "r");
  while (fgets(line, sizeof line, f)) {
    if (!strncmp(line, tag, 4)) {
      if (strstr(line, " ok")) passed++;
      if (strstr(line, "FAIL")) failed++;
      if (!strncmp(line + 4, "PASS", 4)) finished = 1;
    }
    out(line);
  }
  return NULL;
}

static int run(const char *libs, const char *root, const char *exe, const char *prefix, int argc, char **args, int checks, void (*o)(const char *)) {
  char path[1200], msg[256];
  int code = -1;
  static int ran;
  out = o;
  if (ran++) { out("wine already ran: close and reopen the app to run it again\n"); return 1; }
  setenv("WINEPREFIX", prefix, 1);
  setenv("WINESERVERDIR", getenv("TMPDIR") ?: "/tmp", 1);
  snprintf(path, sizeof path, "%s/nls", root);
  setenv("WINESERVERNLS", path, 1);
  setenv("WINEDEBUG", "-all,err+all", 1);
  setenv("WINEHOST_TRACE", "1", 1);
  setenv("USER", "player", 1);
  mkdir(prefix, 0700);
  if (itux_wine_prepare(prefix, root)) { out("wine could not prepare the Windows folder\n"); return 1; }
  snprintf(path, sizeof path, "%s/drive_c/%s", prefix, strrchr(exe, '/') + 1);
  unlink(path);
  if (symlink(exe, path)) { out("wine could not add the test program\n"); return 1; }

  int old1 = dup(1), old2 = dup(2);
  pthread_t t;
  pipe(pipefd);
  dup2(pipefd[1], 1);
  dup2(pipefd[1], 2);
  pthread_create(&t, NULL, reader, NULL);
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  int r = itux_wine_run(libs, root, argc, args, 120, &code);
  clock_gettime(CLOCK_MONOTONIC, &b);
  usleep(300000);
  fflush(stdout);
  dup2(old1, 1);
  dup2(old2, 2);
  snprintf(msg, sizeof msg, "wine result %d, exit code %d, %d checks ok, %d failed, %.1f s, code pool %lu MB\n", r, code, passed, failed,
           (b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) / 1e9, itux_wine_pool_peak() >> 20);
  out(msg);
  return !(r == 0 && code == 42 && finished && passed == checks && !failed);
}

int itux_wine_test(const char *libs, const char *root, const char *exe, const char *prefix, void (*o)(const char *)) {
  char *args[] = {"C:\\wintest.exe"};
  return run(libs, root, exe, prefix, 1, args, 12, o);
}

/* Direct3D 11 through DXMT: a spinning triangle for the given number of frames. */
int itux_gfx_test(const char *libs, const char *root, const char *exe, const char *prefix, int frames, int w, int h, void (*o)(const char *)) {
  char n[3][16];
  char *args[] = {"C:\\gfxtest.exe", n[0], n[1], n[2]};
  snprintf(n[0], 16, "%d", frames);
  snprintf(n[1], 16, "%d", w);
  snprintf(n[2], 16, "%d", h);
  tag = "gfx ";
  return run(libs, root, exe, prefix, 4, args, 6, o);
}
