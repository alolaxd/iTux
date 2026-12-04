/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "winehost.h"
#include "wine/inproc.h"
#include "iTuxJIT.h"
#include <dirent.h>
#include <stdatomic.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

extern int pthread_fchdir_np(int fd);

#define MAX_PROCESSES 32
#define MAX_SIGNAL 32

struct wine_preload_info { void *addr; size_t size; };
static struct wine_preload_info no_reserved[1];
__attribute__((visibility("default"))) struct wine_preload_info *wine_main_preload_info = no_reserved;

struct process {
  struct wine_inproc params;
  struct sigaction handler[MAX_SIGNAL];
  wine_inproc_main_func main;
  int index, unixdir, argc, done, code;
  atomic_int threads;
  char lib_prefix[1100];
  char **argv;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cond = PTHREAD_COND_INITIALIZER;
static struct process *processes[MAX_PROCESSES];
static int count, server_started, server_result;
static int (*server_main)(void);
static char root[1024], libs[1024];

/* Signal handlers belong to the whole process: find the Windows process of the thread that got the signal. */
static void dispatch(int sig, siginfo_t *info, void *context) {
  struct process *p = pthread_getspecific(WINE_INPROC_CTX_SLOT);
  if (p && p->handler[sig].sa_sigaction) {
    p->handler[sig].sa_sigaction(sig, info, context);
    return;
  }
  if (sig == SIGSEGV || sig == SIGBUS || sig == SIGILL || sig == SIGTRAP || sig == SIGABRT || sig == SIGFPE)
    signal(sig, SIG_DFL); /* a real crash in the app */
}

static int set_handler(void *ctx, int sig, const struct sigaction *act) {
  struct process *p = ctx;
  if (sig <= 0 || sig >= MAX_SIGNAL) return -1;
  if (!(act->sa_flags & SA_SIGINFO)) return sigaction(sig, act, NULL); /* SIG_IGN for SIGPIPE */
  p->handler[sig] = *act;
  struct sigaction sa = *act;
  sa.sa_sigaction = dispatch;
  return sigaction(sig, &sa, NULL);
}

/* Code memory for all Windows processes, in 64K units of one big block of the iTuxJIT pool. */
#define UNIT 65536
static struct wine_inproc_pool pool;
static unsigned char *unit_used;
static size_t units;
static struct range { struct range *next; void *ptr; size_t size; uint32_t layout; struct process *owner; } *ranges;
static struct freed { struct freed *next; void *ptr; size_t size; uint32_t layout; } *freed;
static pthread_mutex_t pool_lock = PTHREAD_MUTEX_INITIALIZER;
static size_t pool_peak, pool_now;

/* Where the images go, planned before the pool exists: "<copies> <path below root>" per line of root/pool.txt. */
#define PAGE 16384
static struct slot { size_t offset, n; uint32_t layout; } *slots;
static size_t slot_count, fixed_size;
static itux_jit_hole *holes;
static size_t hole_count;

static void add_hole(size_t offset, size_t size) {
  itux_jit_hole *h = hole_count ? &holes[hole_count - 1] : NULL;
  if (h && h->offset + h->size == offset) { h->size += size; return; }
  holes = realloc(holes, (hole_count + 1) * sizeof *holes);
  holes[hole_count++] = (itux_jit_hole){offset, size};
}

/* Must agree with get_pool_layout() and map_pool_data() in Wine's virtual.c. */
static int plan_image(const char *file, int copies) {
  unsigned char buf[4096] = {0}, pages[4096];
  FILE *f = fopen(file, "rb");
  if (!f) return -1;
  size_t got = fread(buf, 1, sizeof buf, f);
  fclose(f);
  uint32_t pe, image, hash = 2166136261u, code = 0;
  uint16_t sections, opt;
  memcpy(&pe, buf + 60, 4);
  if (got < 64 || pe > got - 256) return -1;
  memcpy(&sections, buf + pe + 6, 2);
  memcpy(&opt, buf + pe + 20, 2);
  memcpy(&image, buf + pe + 24 + 56, 4);
  unsigned char *sec = buf + pe + 24 + opt;
  size_t n = (image + UNIT - 1) / UNIT, count = n * (UNIT / PAGE);
  if (sec + sections * 40 > buf + got || count > sizeof pages) return -1;
  memset(pages, 1, count);
  for (int i = 0; i < sections; i++, sec += 40) {
    uint32_t vsize, va, raw, flags;
    memcpy(&vsize, sec + 8, 4);
    memcpy(&va, sec + 12, 4);
    memcpy(&raw, sec + 16, 4);
    memcpy(&flags, sec + 36, 4);
    if (!(flags & 0x20000000) || !memcmp(sec, ".hexpthk", 8)) continue;
    if (va & (PAGE - 1)) return -1;
    hash = (hash ^ va) * 16777619u;
    hash = (hash ^ vsize) * 16777619u;
    code++;
    uint32_t len = vsize > raw ? vsize : raw;
    for (size_t p = va / PAGE; p < va / PAGE + (len + (va & (UNIT - 1)) + UNIT - 1) / UNIT * (UNIT / PAGE) && p < count; p++) pages[p] = 0;
  }
  if (!code) return -1;
  for (int c = 0; c < copies; c++) {
    slots = realloc(slots, (slot_count + 1) * sizeof *slots);
    slots[slot_count++] = (struct slot){fixed_size, n, hash ? hash : 1};
    for (size_t p = 0; p < count; p++)
      if (pages[p]) add_hole(fixed_size + p * PAGE, PAGE);
    fixed_size += n * UNIT;
  }
  return 0;
}

/* Unit 0 of the pool, for the iOS check: pages 0 and 2 are code, 1 and 3 are data. */
void *itux_wine_probe_image(void) { return fixed_size ? itux_jit_base() : NULL; }

int itux_wine_create_pool(const char *dir, size_t jit_size, char *msg, size_t msg_size) {
  char path[1200], line[512], name[400];
  int copies, bad = 0;
  itux_jit_status s;
  if (itux_jit_base()) { snprintf(msg, msg_size, "pool exists"); return 0; }
  slot_count = hole_count = fixed_size = 0;
  add_hole(PAGE, PAGE);
  add_hole(3 * PAGE, PAGE);
  fixed_size = UNIT;
  snprintf(path, sizeof path, "%s/pool.txt", dir);
  FILE *f = fopen(path, "r");
  if (!f) { snprintf(msg, msg_size, "no pool.txt"); return -1; }
  while (fgets(line, sizeof line, f)) {
    if (sscanf(line, "%d %399s", &copies, name) != 2) continue;
    snprintf(path, sizeof path, "%s/%s", dir, name);
    if (plan_image(path, copies)) bad++;
  }
  fclose(f);
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  s = itux_jit_init_layout(fixed_size + jit_size, fixed_size, holes, hole_count);
  clock_gettime(CLOCK_MONOTONIC, &b);
  size_t data = 0;
  for (size_t i = 0; i < hole_count; i++) data += holes[i].size;
  snprintf(msg, msg_size, "%s: %zu DLL slots, %zu MB code + %zu MB data in %zu pieces, %zu MB for FEX, %d unreadable, %.1f s",
           itux_jit_status_text(s), slot_count, (fixed_size - data) >> 20, data >> 20, 2 * hole_count + 1, jit_size >> 20, bad,
           (b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) / 1e9);
  if (s != ITUX_JIT_OK) fixed_size = 0;
  return s == ITUX_JIT_OK ? 0 : -1;
}

static int pool_init(void) {
  if (pool.size) return 0;
  itux_jit_stats s = itux_jit_get_stats();
  if (s.largest_free < 48 << 20) return -1;
  size_t keep = 8 << 20, size = s.largest_free - keep;
  char *p = itux_jit_alloc(size);
  if (!p) return -1;
  char *mine = (char *)(((uintptr_t)p + UNIT - 1) & ~(uintptr_t)(UNIT - 1)), *end = p + size;
  char *base = fixed_size ? itux_jit_base() : mine;
  pool.base = (uintptr_t)base;
  pool.size = (end - base) & ~(size_t)(UNIT - 1);
  pool.delta = itux_jit_write_offset();
  units = pool.size / UNIT;
  unit_used = calloc(units, 1);
  memset(unit_used, 1, (mine - base) / UNIT);   /* planned images and what others took */
  for (size_t i = slot_count; fixed_size && i-- > 0;) {
    struct freed *e = malloc(sizeof *e);
    *e = (struct freed){freed, base + slots[i].offset, slots[i].n, slots[i].layout};
    freed = e;
  }
  return 0;
}

static int note_layout(uint32_t layout, size_t n, int d) {   /* for make-pool-plan */
  static struct { uint32_t layout; int now, peak; } t[1024];
  for (size_t i = 0; i < 1024; i++) {
    if (t[i].layout && t[i].layout != layout) continue;
    t[i].layout = layout;
    t[i].now += d;
    if (t[i].now > t[i].peak) { t[i].peak = t[i].now; if (getenv("WINEHOST_LAYOUTS")) fprintf(stderr, "layout %08x %zu %d\n", layout, n, t[i].peak); }
    return 0;
  }
  return 0;
}

static void *pool_alloc(size_t size, uint32_t layout) {
  size_t n = (size + UNIT - 1) / UNIT, run = 0;
  void *r = NULL;
  pthread_mutex_lock(&pool_lock);
  for (struct freed **f = &freed, *e; layout && (e = *f); f = &e->next)
    if (e->layout == layout && e->size == n) {
      r = e->ptr;
      *f = e->next;
      free(e);
      break;
    }
  if (layout) note_layout(layout, n, 1);
  for (size_t i = 0; !r && !(layout && fixed_size) && i < units; i++) {
    run = unit_used[i] ? 0 : run + 1;
    if (run != n) continue;
    memset(unit_used + i + 1 - n, 1, n);
    r = (char *)pool.base + (i + 1 - n) * UNIT;
    pool_now += n;
    if (pool_now > pool_peak) pool_peak = pool_now;
  }
  if (r) {
    struct range *e = malloc(sizeof *e);
    *e = (struct range){ranges, r, n, layout, pthread_getspecific(WINE_INPROC_CTX_SLOT)};
    ranges = e;
  }
  pthread_mutex_unlock(&pool_lock);
  if (layout && getenv("WINEHOST_LAYOUTS")) fprintf(stderr, "alloc %08x %zu -> %p\n", layout, n, r);
  if (!r && layout && fixed_size) fprintf(stderr, "winehost: no slot was planned for an image of %zu KB (layout %08x)\n", size >> 10, layout);
  else if (!r) fprintf(stderr, "winehost: the code pool is full (%zu MB in use, %zu KB wanted)\n", pool_now >> 4, size >> 10);
  return r;
}

/* An image's data pages can't become code pages again: keep its range for the same image. */
static void give_back(void *ptr, size_t n, uint32_t layout) {
  if (layout) {
    struct freed *e = malloc(sizeof *e);
    *e = (struct freed){freed, ptr, n, layout};
    freed = e;
    note_layout(layout, n, -1);
  } else {
    memset(unit_used + ((uintptr_t)ptr - pool.base) / UNIT, 0, n);
    pool_now -= n;
  }
}

static void pool_free(void *ptr, size_t size, uint32_t layout) {
  pthread_mutex_lock(&pool_lock);
  for (struct range **r = &ranges, *e; (e = *r); r = &e->next) {
    if (e->ptr != ptr) continue;
    *r = e->next;
    give_back(e->ptr, e->size, e->layout);
    free(e);
    break;
  }
  pthread_mutex_unlock(&pool_lock);
}

/* The last thread of a Windows process is gone: nothing runs from its ranges any more. */
static void reclaim(struct process *p) {
  size_t count = 0, size = 0;
  pthread_mutex_lock(&pool_lock);
  for (struct range **r = &ranges, *e; (e = *r);) {
    if (e->owner != p) { r = &e->next; continue; }
    *r = e->next;
    count++;
    size += e->size;
    give_back(e->ptr, e->size, e->layout);
    free(e);
  }
  pthread_mutex_unlock(&pool_lock);
  if (getenv("WINEHOST_TRACE")) fprintf(stderr, "winehost: process %d gave back %zu ranges, %zu MB\n", p->index, count, size >> 4);
}
static void thread_started(void *ctx) { atomic_fetch_add(&((struct process *)ctx)->threads, 1); }
static void thread_ended(void *ctx) {
  struct process *p = ctx;
  if (atomic_fetch_sub(&p->threads, 1) == 1) reclaim(p);
}

static void pool_flush(void *ptr, size_t size) { itux_jit_flush(ptr, size); }

size_t itux_wine_pool_peak(void) { return pool_peak * UNIT; }

static int start_server(void) {
  pthread_mutex_lock(&lock);
  if (!server_started) {
    server_started = 1;
    server_result = server_main();
  }
  int r = server_result;
  pthread_mutex_unlock(&lock);
  return r;
}

static void exited(void *ctx, int status) {
  struct process *p = ctx;
  if (getenv("WINEHOST_TRACE")) fprintf(stderr, "winehost: process %d exited with %d\n", p->index, status);
  pthread_mutex_lock(&lock);
  if (!p->done) p->code = status;
  p->done = 1;
  pthread_cond_broadcast(&cond);
  pthread_mutex_unlock(&lock);
}

static void *run(void *arg) {
  struct process *p = arg;
  pthread_setspecific(WINE_INPROC_CTX_SLOT, p);
  if (p->unixdir != -1) {
    pthread_fchdir_np(p->unixdir);
    close(p->unixdir);
  }
  p->main(p->argc, p->argv, &p->params);
  return NULL;
}

static int spawn(int argc, char **argv, int socketfd, int unixdir) {
  char path[1200];
  pthread_mutex_lock(&lock);
  int index = count < MAX_PROCESSES ? count++ : -1;
  pthread_mutex_unlock(&lock);
  if (index < 0) goto fail;
  struct process *p = calloc(1, sizeof *p);
  p->index = index;
  p->unixdir = unixdir;
  snprintf(p->lib_prefix, sizeof p->lib_prefix, "%s/p%d-", libs, index);
  p->params = (struct wine_inproc){p, root, p->lib_prefix, socketfd, start_server, thread_started, exited, spawn, set_handler,
                                   pool.size ? &pool : NULL, pool_alloc, pool_free, pool_flush};
  p->argc = argc;
  p->argv = calloc(argc + 1, sizeof *p->argv);
  p->argv[0] = strdup("wine");
  for (int i = 1; i < argc; i++) p->argv[i] = strdup(argv[i]);
  if (getenv("WINEHOST_TRACE")) fprintf(stderr, "winehost: process %d: %s\n", index, argc > 1 ? argv[1] : "");
  snprintf(path, sizeof path, "%sntdll.dylib", p->lib_prefix);
  void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  p->main = lib ? (wine_inproc_main_func)dlsym(lib, "wine_inproc_main") : NULL;
  if (!p->main) {
    fprintf(stderr, "winehost: %s\n", dlerror());
    goto fail;
  }
  p->threads = 1;
  processes[index] = p;
  pthread_attr_t a;
  pthread_t t;
  pthread_attr_init(&a);
  pthread_attr_setstacksize(&a, 8 << 20);
  pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  if (!pthread_create(&t, &a, run, p)) return 0;
fail:
  if (socketfd != -1) close(socketfd);
  if (unixdir != -1) close(unixdir);
  return -1;
}

static void link_all(const char *from, const char *to, const char *ext) {
  DIR *d = opendir(from);
  for (struct dirent *e; d && (e = readdir(d));) {
    char src[1200], dst[1200], sub[1200];
    const char *x = strrchr(e->d_name, '.');
    if (e->d_name[0] == '.') continue;
    snprintf(src, sizeof src, "%s/%s", from, e->d_name);
    snprintf(sub, sizeof sub, "%s/aarch64-windows", src);
    if (!access(sub, F_OK)) { link_all(sub, to, ext); continue; }
    if (!x) continue;
    snprintf(dst, sizeof dst, "%s/%s%s", to, !strcmp(x, ".sys") ? "drivers/" : "", e->d_name);
    unlink(dst);
    symlink(src, dst);
  }
  if (d) closedir(d);
}

int itux_wine_prepare(const char *prefix, const char *dir) {
  static const char *const dirs[] = {"", "/dosdevices", "/drive_c", "/drive_c/windows", "/drive_c/windows/system32",
    "/drive_c/windows/system32/drivers", "/drive_c/windows/temp", "/drive_c/windows/inf", "/drive_c/users",
    "/drive_c/users/player", "/drive_c/users/player/AppData", "/drive_c/users/player/AppData/Local",
    "/drive_c/users/player/AppData/Local/Temp", "/drive_c/users/player/AppData/Roaming", "/drive_c/ProgramData"};
  static const char *const regs[] = {"system.reg", "user.reg", "userdef.reg", ".update-timestamp"};
  char a[1200], b[1200], buf[65536];
  for (size_t i = 0; i < sizeof dirs / sizeof *dirs; i++) {
    snprintf(a, sizeof a, "%s%s", prefix, dirs[i]);
    mkdir(a, 0700);
  }
  for (size_t i = 0; i < sizeof regs / sizeof *regs; i++) {
    snprintf(a, sizeof a, "%s/prefix/%s", dir, i == 3 ? "update-timestamp" : regs[i]);
    snprintf(b, sizeof b, "%s/%s", prefix, regs[i]);
    if (!access(b, F_OK)) continue;
    FILE *in = fopen(a, "r"), *out = fopen(b, "w");
    if (!in || !out) return -1;
    for (size_t n; (n = fread(buf, 1, sizeof buf, in)) > 0;) fwrite(buf, 1, n, out);
    fclose(in);
    fclose(out);
  }
  snprintf(a, sizeof a, "%s/dosdevices/c:", prefix);
  symlink("../drive_c", a);
  snprintf(b, sizeof b, "%s/drive_c/windows/system32", prefix);
  snprintf(a, sizeof a, "%s/dlls", dir);
  link_all(a, b, "");
  snprintf(a, sizeof a, "%s/programs", dir);
  link_all(a, b, "");
  return 0;
}

/* The TEB and process slots must be these exact keys; release the ones made on the way. */
static int take_slots(void) {
  static pthread_key_t key[768];
  static int taken;
  if (taken) return 0;
  int n = 0, teb = 0, ctx = 0;
  while (n < 768 && !(teb && ctx) && !pthread_key_create(&key[n], NULL)) {
    teb |= key[n] == WINE_INPROC_TEB_SLOT;
    ctx |= key[n] == WINE_INPROC_CTX_SLOT;
    n++;
  }
  if (teb && ctx) {   /* again, with a destructor: the only free key below the ones held here */
    pthread_key_t k;
    pthread_key_delete(WINE_INPROC_CTX_SLOT);
    ctx = !pthread_key_create(&k, thread_ended) && k == WINE_INPROC_CTX_SLOT;
  }
  for (int i = 0; i < n; i++)
    if (key[i] != WINE_INPROC_TEB_SLOT && key[i] != WINE_INPROC_CTX_SLOT) pthread_key_delete(key[i]);
  taken = teb && ctx;
  return taken ? 0 : -1;
}

static int slots_taken;
int itux_wine_ran(void) { return slots_taken; }
int itux_wine_run(const char *lib_dir, const char *dir, int argc, char *const argv[], int timeout_s, int *exit_code) {
  char path[1200], *args[16] = {"wine"};
  snprintf(root, sizeof root, "%s", dir);
  snprintf(libs, sizeof libs, "%s", lib_dir);
  snprintf(path, sizeof path, "%s/wineserver.dylib", libs);
  void *s = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  server_main = s ? (int (*)(void))dlsym(s, "wine_server_start_inproc") : NULL;
  if (!server_main) { fprintf(stderr, "winehost: %s\n", dlerror()); return -1; }
  if (!getenv("WINEHOST_NOPOOL") && pool_init()) { fprintf(stderr, "winehost: no JIT pool\n"); return -1; }
  if (take_slots()) { fprintf(stderr, "winehost: TSD slots are taken\n"); return -1; }
  slots_taken = 1;
  for (int i = 0; i < argc && i < 14; i++) args[i + 1] = argv[i];
  if (spawn(argc + 1, args, -1, -1)) return -1;
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  ts.tv_sec += timeout_s;
  pthread_mutex_lock(&lock);
  while (!processes[0]->done && !pthread_cond_timedwait(&cond, &lock, &ts)) {}
  int r = processes[0]->done ? 0 : -2;
  *exit_code = processes[0]->code;
  pthread_mutex_unlock(&lock);
  return r;
}
