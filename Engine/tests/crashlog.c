// SPDX-License-Identifier: GPL-2.0-or-later
// Writes the fatal signal and where it happened to a file, for the next launch to show.
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <sys/ucontext.h>
#include <unistd.h>
#include "crashlog.h"

static int fd = -1;
static uintptr_t image;
static char stage[64] = "launch";
static void put(const char *s) { (void)write(fd, s, strlen(s)); }
static void hex(uint64_t v) {
  char b[19] = "0x";
  for (int i = 0; i < 16; i++) b[2 + i] = "0123456789abcdef"[(v >> (60 - 4 * i)) & 15];
  (void)write(fd, b, 18);
}
static void on_fatal(int sig, siginfo_t *info, void *uc) {
  static volatile sig_atomic_t once;
  if (!once) {
    once = 1;
    ucontext_t *c = uc;
    char n[3] = {(char)('0' + sig / 10), (char)('0' + sig % 10), 0};
    put("crash: signal "); put(n); put(" in stage "); put(stage);
    put("\n  address "); hex((uint64_t)info->si_addr);
    put(" pc "); hex(c->uc_mcontext->__ss.__pc);
    put(" lr "); hex(c->uc_mcontext->__ss.__lr);
    put("\n  app base "); hex(image); put("\n");
    fsync(fd);
  }
  signal(sig, SIG_DFL);
}
void itux_crashlog_stage(const char *name) {
  strncpy(stage, name, sizeof stage - 1);
  if (fd >= 0) { put("stage: "); put(stage); put("\n"); fsync(fd); }
}
void itux_crashlog_start(const char *path) {
  fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0600);
  image = (uintptr_t)_dyld_get_image_header(0);
  struct sigaction a = {.sa_sigaction = on_fatal, .sa_flags = SA_SIGINFO | SA_ONSTACK};
  int sigs[] = {SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGSYS};   // not SIGTRAP: StikDebug uses it
  for (unsigned i = 0; i < sizeof sigs / sizeof *sigs; i++) sigaction(sigs[i], &a, NULL);
}
