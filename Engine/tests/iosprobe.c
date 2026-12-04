/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Checks what single-process Wine needs from iOS. Call itux_ios_probe() once the JIT pool exists. */
#include "iosprobe.h"
#include "iTuxJIT.h"
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

extern int pthread_fchdir_np(int fd);
extern int __pthread_kill(mach_port_t, int);
#define SLOT 500

static void (*out)(const char *);
static int failed, wine_has_slot;
static void say(const char *f, ...) {
  char b[256];
  va_list a;
  va_start(a, f);
  vsnprintf(b, sizeof b, f, a);
  va_end(a);
  out(b);
}
static void check(const char *name, int ok, const char *f, ...) {
  char b[160];
  va_list a;
  va_start(a, f);
  vsnprintf(b, sizeof b, f, a);
  va_end(a);
  say("ios %-10s %s  %s\n", name, ok ? "ok  " : "FAIL", b);
  if (!ok) failed++;
}
static double ms(uint64_t t) {
  mach_timebase_info_data_t i;
  mach_timebase_info(&i);
  return (double)t * i.numer / i.denom / 1e6;
}

/* Windows programs linked without relocations load at 0x140000000. Claim it before malloc grows into it. */
static void *low_image;
static int low_errno;
static void reserve_low(void) {
  for (size_t mb = 768; mb >= 12 && !low_image; mb /= 2) {
    mach_vm_address_t a = 0x140000000ULL;
    vm_address_t v = (vm_address_t)a;
    kern_return_t k = vm_allocate(mach_task_self(), &v, mb << 20, VM_FLAGS_FIXED);
    if (!k) { low_image = (void *)v; low_errno = (int)mb; vm_protect(mach_task_self(), v, mb << 20, 0, VM_PROT_NONE); }
  }
}

/* The TEB route: pthread TSD slot read through TPIDRRO_EL0, from pool code. */
static void *(*read_slot)(void);
static atomic_int tsd_bad, tsd_reads, tsd_sig, tsd_sig_bad;
static void on_usr1(int s, siginfo_t *i, void *c) {
  atomic_fetch_add(&tsd_sig, 1);
  if (!pthread_getspecific(SLOT)) return;   /* the thread has not set it yet, or is ending */
  if (read_slot && (uintptr_t)read_slot() != (uintptr_t)pthread_self()) atomic_fetch_add(&tsd_sig_bad, 1);
}
static void *tsd_thread(void *arg) {
  pthread_setspecific(SLOT, pthread_self());
  for (int i = 0; i < 4000; i++) {
    if (i % 8 == 0) usleep(1);
    for (int k = 0; k < 64; k++)
      if ((uintptr_t)read_slot() != (uintptr_t)pthread_self()) atomic_fetch_add(&tsd_bad, 1);
    atomic_fetch_add(&tsd_reads, 64);
  }
  return NULL;
}
static void probe_tsd(void) {
  if (wine_has_slot) { say("ios note: tsd skipped, Wine is using slot %d in this launch; reopen the app to test it\n", SLOT); return; }
  pthread_key_t k[768];
  int n = 0, got = 0;
  while (n < 768 && !pthread_key_create(&k[n], NULL)) if (k[n++] == SLOT) { got = 1; break; }
  for (int i = 0; i < n - got; i++) pthread_key_delete(k[i]);
  if (!got) { check("tsd", 0, "slot %d not available (%d keys)", SLOT, n); return; }
  uint32_t *rx = itux_jit_alloc(16384);
  if (!rx) { check("tsd", 0, "pool full"); return; }
  uint32_t *rw = itux_jit_writable(rx);
  rw[0] = 0xd53bd060;                           /* mrs x0, tpidrro_el0 */
  rw[1] = 0x927df000;                           /* and x0, x0, #~7 */
  rw[2] = 0xf9400000 | (uint32_t)SLOT << 10;    /* ldr x0, [x0, #SLOT*8] */
  rw[3] = 0xd65f03c0;
  itux_jit_flush(rx, 16);
  read_slot = (void *(*)(void))rx;
  struct sigaction sa = {.sa_sigaction = on_usr1, .sa_flags = SA_SIGINFO | SA_ONSTACK}, old;
  sigaction(SIGUSR1, &sa, &old);
  pthread_t t[8];
  for (int i = 0; i < 8; i++) pthread_create(&t[i], NULL, tsd_thread, NULL);
  for (int i = 0; i < 2000; i++) { pthread_kill(t[i % 8], SIGUSR1); if (i % 16 == 0) usleep(50); }
  for (int i = 0; i < 8; i++) pthread_join(t[i], NULL);
  sigaction(SIGUSR1, &old, NULL);
  read_slot = NULL;
  check("tsd", !tsd_bad && !tsd_sig_bad && tsd_sig, "%d reads %d wrong, %d signals %d wrong", tsd_reads, tsd_bad, tsd_sig, tsd_sig_bad);
  pthread_key_delete(SLOT);   /* Wine takes it next */
  itux_jit_free(rx);
}

/* A Windows DLL in the pool: code pages execute, data pages next to them are ordinary memory. */
static void probe_image(char *rx) {
  char *p = itux_jit_alloc(2 * 16384);
  if (p) {                                      /* what iOS allows on a code page; both pages are given up */
    void *m = mmap(p, 16384, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0);
    int e1 = m == MAP_FAILED ? errno : 0, e2 = mprotect(p + 16384, 16384, PROT_READ | PROT_WRITE) ? errno : 0;
    say("ios note: code page replaced: %s, made writable: %s\n", e1 ? strerror(e1) : "yes", e2 ? strerror(e2) : "yes");
  }
  if (!rx) { check("image", 0, "the pool has no prepared image"); return; }
  for (int p = 0; p < 4; p += 2) {              /* pages 0 and 2: code; 1 and 3: data */
    uint32_t *c = (uint32_t *)(rx + itux_jit_write_offset()) + p * 4096;
    c[0] = 0x90000008 | (4 & 3) << 29 | (4 >> 2) << 5; /* adrp x8, +16K */
    c[1] = 0xb9400100;                          /* ldr w0, [x8] */
    c[2] = 0x11000400;                          /* add w0, w0, #1 */
    c[3] = 0xb9000100;                          /* str w0, [x8] */
    c[4] = 0xd65f03c0;
    itux_jit_flush(rx + p * 16384, 64);
  }
  for (int p = 1; p < 4; p += 2)                /* as Wine does for every new image */
    if (mmap(rx + p * 16384, 16384, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED) {
      check("image", 0, "data page: %s", strerror(errno));
      return;
    }
  int v = 0;
  for (int i = 0; i < 1000; i++) v = ((int (*)(void))rx)() + ((int (*)(void))(rx + 2 * 16384))();
  check("image", v == 2000, "1000 calls, code and data pages side by side, result %d", v);
}

/* Write watching at 16K, as used for 4K protections and self-modifying code. */
static char *watch;
static size_t watch_size;
static atomic_int watch_faults, watch_sig;
static void on_fault(int s, siginfo_t *i, void *c) {
  char *a = (char *)((uintptr_t)i->si_addr & ~16383ULL);
  if (a < watch || a >= watch + watch_size) { signal(s, SIG_DFL); return; }
  atomic_fetch_add(&watch_faults, 1);
  watch_sig = s;
  mprotect(a, 16384, PROT_READ | PROT_WRITE);
}
static void probe_protect(void) {
  watch_size = 256 * 16384;
  watch = mmap(NULL, watch_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  memset(watch, 1, watch_size);
  struct sigaction sa = {.sa_sigaction = on_fault, .sa_flags = SA_SIGINFO}, ob, os;
  sigaction(SIGBUS, &sa, &ob);
  sigaction(SIGSEGV, &sa, &os);
  mprotect(watch, watch_size, PROT_READ);
  uint64_t t = mach_absolute_time();
  for (size_t i = 0; i < watch_size; i += 16384) *(volatile char *)(watch + i + 4096) = 7;
  t = mach_absolute_time() - t;
  sigaction(SIGBUS, &ob, NULL);
  sigaction(SIGSEGV, &os, NULL);
  check("watch16k", watch_faults == 256 && watch[4096] == 7, "%d of 256 writes caught (signal %d), %.1f us each", watch_faults, watch_sig, ms(t) * 1000 / 256);
  munmap(watch, watch_size);
}

/* The server thread: own working directory, a socket, fds passed over it, shared memory, a lock. */
static char dir[512];
static int ready[2];
static atomic_int server_ok;
static void *server_thread(void *arg) {
  int d = open(dir, O_RDONLY), s = socket(AF_UNIX, SOCK_STREAM, 0);
  struct sockaddr_un u = {.sun_family = AF_UNIX, .sun_path = "probe-sock"};
  char c = 0;
  if (d < 0 || pthread_fchdir_np(d)) { c = 1; goto done; }
  unlink("probe-sock");
  int l = open("probe-lock", O_CREAT | O_RDWR, 0600);
  struct flock fl = {.l_type = F_WRLCK, .l_whence = SEEK_SET, .l_len = 1};
  if (l < 0 || fcntl(l, F_SETLK, &fl)) { c = 2; goto done; }
  if (bind(s, (struct sockaddr *)&u, sizeof u)) { c = 3; goto done; }
  if (listen(s, 5)) { c = 4; goto done; }
  write(ready[1], &c, 1);
  int k = accept(s, NULL, NULL);
  int m = open("probe-shm", O_CREAT | O_RDWR | O_TRUNC, 0600);
  ftruncate(m, 65536);
  char *p = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, m, 0);
  if (p == MAP_FAILED) return NULL;
  strcpy(p, "shared");
  char cb[CMSG_SPACE(sizeof(int))];
  struct iovec io = {&c, 1};
  struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = cb, .msg_controllen = sizeof cb};
  struct cmsghdr *cm = CMSG_FIRSTHDR(&h);
  cm->cmsg_level = SOL_SOCKET;
  cm->cmsg_type = SCM_RIGHTS;
  cm->cmsg_len = CMSG_LEN(sizeof(int));
  memcpy(CMSG_DATA(cm), &m, sizeof m);
  sendmsg(k, &h, 0);
  read(k, &c, 1);
  server_ok = !strcmp(p, "answer");
  write(k, &c, 1);
  return NULL;
done:
  say("ios server step %d: %s\n", c, strerror(errno));
  write(ready[1], &c, 1);
  return NULL;
}
static void probe_server(void) {
  char before[1024], after[1024], c = 9;
  snprintf(dir, sizeof dir, "%s/itux-probe", getenv("TMPDIR") ?: "/tmp");
  mkdir(dir, 0700);
  getcwd(before, sizeof before);
  pipe(ready);
  pthread_t t;
  pthread_create(&t, NULL, server_thread, NULL);
  read(ready[0], &c, 1);
  if (c) { check("server", 0, "thread could not listen"); pthread_join(t, NULL); return; }
  int d = open(dir, O_RDONLY), s = socket(AF_UNIX, SOCK_STREAM, 0), back = open(before, O_RDONLY);
  struct sockaddr_un u = {.sun_family = AF_UNIX, .sun_path = "probe-sock"};
  pthread_fchdir_np(d);
  int r = connect(s, (struct sockaddr *)&u, sizeof u);
  pthread_fchdir_np(back);
  char cb[CMSG_SPACE(sizeof(int))];
  struct iovec io = {&c, 1};
  struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = cb, .msg_controllen = sizeof cb};
  int m = -1, ok = 0;
  if (!r && recvmsg(s, &h, 0) == 1 && CMSG_FIRSTHDR(&h)) {
    memcpy(&m, CMSG_DATA(CMSG_FIRSTHDR(&h)), sizeof m);
    char *p = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, m, 0);
    if (p != MAP_FAILED && !strcmp(p, "shared")) { strcpy(p, "answer"); ok = 1; }
    write(s, &c, 1);
    read(s, &c, 1);
  } else say("ios server connect: %s\n", strerror(errno));
  getcwd(after, sizeof after);
  if (!r) pthread_join(t, NULL);
  check("server", ok && server_ok, "thread socket, passed fd, shared memory, file lock");
  check("cwd", !strcmp(before, after), "working directory is per thread");
}

/* The server suspends and kills client threads with signals through their Mach ports. */
static atomic_int kicked, stop;
static void on_usr2(int s) { atomic_fetch_add(&kicked, 1); }
static void on_quit(int s) { pthread_exit((void *)77); }
static mach_port_t victim_port;
static void *victim(void *arg) {
  victim_port = pthread_mach_thread_np(pthread_self());
  write(ready[1], "", 1);
  while (!stop) pause();
  return NULL;
}
static void probe_signals(void) {
  struct sigaction a = {.sa_handler = on_usr2}, q = {.sa_handler = on_quit}, oa, oq;
  sigaction(SIGUSR2, &a, &oa);
  sigaction(SIGQUIT, &q, &oq);
  pthread_t t;
  char c;
  void *ret = NULL;
  pthread_create(&t, NULL, victim, NULL);
  read(ready[0], &c, 1);
  int r = 0;
  for (int i = 0; i < 100; i++) { r |= __pthread_kill(victim_port, SIGUSR2); usleep(200); }
  r |= __pthread_kill(victim_port, SIGQUIT);
  pthread_join(t, &ret);
  sigaction(SIGUSR2, &oa, NULL);
  sigaction(SIGQUIT, &oq, NULL);
  check("signals", !r && kicked && ret == (void *)77, "%d suspends, thread killed, process alive", kicked);
}

static void probe_space(void) {
  size_t best = 0;
  for (size_t gb = 4; gb <= 4096; gb *= 2) {
    void *p = mmap(NULL, gb << 30, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) break;
    best = gb;
    munmap(p, gb << 30);
  }
  task_vm_info_data_t vi;
  mach_msg_type_number_t vn = TASK_VM_INFO_COUNT;
  unsigned long long top = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vi, &vn) ? 0 : vi.max_address;
  check("space", best >= 4, "can reserve %zu GB at once, addresses end at %llu GB", best, top >> 30);
  unsigned long long gap = 0, total = 0, biggest = 0, prev = 1ULL << 32;
  for (mach_vm_address_t a = prev; a < top;) {     /* free address space, without the GPU's 64 to 448 GB */
    mach_vm_size_t size = 0;
    vm_region_basic_info_data_64_t ri;
    mach_msg_type_number_t rn = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t ro;
    if (vm_region_64(mach_task_self(), (vm_address_t *)&a, (vm_size_t *)&size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&ri, &rn, &ro)) a = top, size = 0;
    unsigned long long lo = prev, hi = a < top ? a : top;
    if (lo < 0x1000000000ULL && hi > 0x1000000000ULL) {
      gap = 0x1000000000ULL - lo;
      total += gap;
      if (gap > biggest) biggest = gap;
      lo = 0x7000000000ULL;
    } else if (lo >= 0x1000000000ULL && lo < 0x7000000000ULL) lo = 0x7000000000ULL;
    if (hi > lo) { gap = hi - lo; total += gap; if (gap > biggest) biggest = gap; }
    prev = a + size;
    a = prev;
  }
  say("ios note: free address space %.1f GB, biggest piece %.1f GB\n", total / 1073741824.0, biggest / 1073741824.0);
  /* Not a failure: iOS places malloc memory at random, sometimes here. Wine then relocates the program;
     only a program without relocations cannot run in that launch. */
  if (low_image) check("base", 1, "0x140000000 reserved, %d MB", low_errno);
  else say("ios note: 0x140000000 is taken in this launch; programs are relocated, ones without relocations will not start\n");
  if (low_image) { vm_deallocate(mach_task_self(), (vm_address_t)low_image, (vm_size_t)low_errno << 20); low_image = NULL; }  /* Wine needs it */
  /* Games read the Windows shared page directly; iOS cannot map it, so it must fault cleanly. */
  void *u = mmap((void *)0x7ffe0000, 16384, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
  say("ios note: 0x7ffe0000 %s\n", u == (void *)0x7ffe0000 ? "can be mapped" : "cannot be mapped");
  if (u != MAP_FAILED) munmap(u, 16384);
}

int itux_ios_probe(void (*o)(const char *), void *image, int wine_ran) {
  out = o;
  wine_has_slot = wine_ran;
  failed = 0;
  /* Nothing may carry over from an earlier run in this launch. */
  tsd_bad = tsd_reads = tsd_sig = tsd_sig_bad = 0;
  watch_faults = watch_sig = 0;
  server_ok = kicked = 0;
  if (!low_image) reserve_low();
  probe_space();
  probe_tsd();
  probe_image(image);
  probe_protect();
  probe_server();
  probe_signals();
  close(ready[0]);
  close(ready[1]);
  return failed;
}
