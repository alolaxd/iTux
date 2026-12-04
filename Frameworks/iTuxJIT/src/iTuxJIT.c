/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "iTuxJIT.h"
#include <TargetConditionals.h>
#include <dirent.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <unistd.h>

#define ON_DEVICE (TARGET_OS_IOS && !TARGET_OS_SIMULATOR)

const char *itux_jit_status_text(itux_jit_status s)
{
    switch (s) {
    case ITUX_JIT_OK:           return "JIT is ready";
    case ITUX_JIT_NO_DEBUGGER:  return "JIT is off: enable it for iTux in StikDebug";
    case ITUX_JIT_NEEDS_SCRIPT: return "StikDebug did not prepare the JIT memory: use its universal.js script";
    case ITUX_JIT_MAP_FAILED:   return "iOS refused to map the JIT memory";
    case ITUX_JIT_ALREADY:      return "the JIT pool already exists";
    case ITUX_JIT_BAD_SIZE:     return "bad JIT pool size";
    }
    return "unknown JIT status";
}

/* ---------------------------------------------------------- StikDebug / TXM */

#if ON_DEVICE
extern int csops(pid_t pid, unsigned int ops, void *addr, size_t size);
#define CS_OPS_STATUS 0
#define CS_DEBUGGED   0x10000000

/* The kernel's version (Darwin 25 = iOS 26). Availability checks can be given
 * an older version when the executable claims an old SDK. */
static bool ios26(void)
{
    char r[32] = "";
    size_t n = sizeof r - 1;
    return sysctlbyname("kern.osrelease", r, &n, NULL, 0) == 0 && atoi(r) >= 25;
}

static bool txm_assumed;
static bool txm_firmware_in(const char *base, bool *looked)
{
    DIR *d = opendir(base);
    struct dirent *e;
    bool found = false;
    if (!d) return false;
    while (!found && (e = readdir(d))) {
        if (strlen(e->d_name) != 96) continue;       /* boot manifest hash */
        char p[1024];
        snprintf(p, sizeof p, "%s/%s/usr/standalone/firmware/FUD/Ap,TrustedExecutionMonitor.img4",
                 base, e->d_name);
        *looked = true;
        found = access(p, F_OK) == 0;
    }
    closedir(d);
    return found;
}

static bool detect_txm(void)
{
    bool looked = false, found = false;
    if (!ios26()) return false;                      /* only iOS 26+ enforces it */
    DIR *d = opendir("/System/Volumes/Preboot");
    struct dirent *e;
    while (d && !found && (e = readdir(d))) {
        if (strlen(e->d_name) != 36) continue;       /* boot UUID */
        char p[512];
        snprintf(p, sizeof p, "/System/Volumes/Preboot/%s/boot", e->d_name);
        found = txm_firmware_in(p, &looked);
    }
    if (d) closedir(d);
    if (!found) found = txm_firmware_in("/private/preboot", &looked);
    txm_assumed = !found && !looked;
    /* Unknown: assume TXM. Preparing needlessly is slow; not preparing is fatal. */
    return found || !looked;
}

/* A brk nobody handles raises SIGTRAP. Turn that into an error, not a crash. */
static volatile sig_atomic_t trapped;
static void on_trap(int sig, siginfo_t *si, void *uc)
{
    (void)sig; (void)si;
    trapped = 1;
    ucontext_t *u = uc;
    __darwin_arm_thread_state64_set_pc_fptr(u->uc_mcontext->__ss,
        (void *)(__darwin_arm_thread_state64_get_pc(u->uc_mcontext->__ss) + 4));
}

/* StikDebug universal.js: x16 = command, x0/x1 = region, brk #0xf00d. */
static void *stik_call(uint64_t command, void *addr, size_t len)
{
    struct sigaction act = {0}, prev;
    act.sa_sigaction = on_trap;
    act.sa_flags = SA_SIGINFO;
    sigemptyset(&act.sa_mask);
    trapped = 0;
    sigaction(SIGTRAP, &act, &prev);
    register void  *x0  __asm__("x0")  = addr;
    register size_t x1  __asm__("x1")  = len;
    register uint64_t x16 __asm__("x16") = command;
    __asm__ volatile("brk #0xf00d" : "+r"(x0), "+r"(x1), "+r"(x16) :: "memory", "cc");
    sigaction(SIGTRAP, &prev, NULL);
    return trapped ? NULL : x0;
}
#endif

bool itux_jit_debugger_seen(void)
{
#if ON_DEVICE
    uint32_t flags = 0;
    return csops(getpid(), CS_OPS_STATUS, &flags, sizeof flags) == 0 && (flags & CS_DEBUGGED);
#else
    return true;
#endif
}

bool itux_jit_device_has_txm(void)
{
#if ON_DEVICE
    static int known = -1;       /* idempotent, so a race is harmless */
    if (known < 0) known = detect_txm();
    return known;
#else
    return false;
#endif
}

bool itux_jit_txm_assumed(void)
{
#if ON_DEVICE
    return itux_jit_device_has_txm() && txm_assumed;
#else
    return false;
#endif
}

/* --------------------------------------------------------------------- pool */

typedef struct block { size_t off, size; bool used; struct block *next; } block;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *pool_rx, *pool_rw;
static size_t pool_size;
static block *blocks;                                /* sorted, covers the pool */

/* Maps [off, off+size) of the pool as code. Executable pages can never be replaced or unmapped on iOS. */
static itux_jit_status map_code(uint8_t *rx, uint8_t *rw, size_t off, size_t size)
{
    vm_prot_t cur, max;
    bool rx_first = false;
#if ON_DEVICE
    rx_first = ios26();
#endif
    /* iOS 26+: pages must be born RX, and the alias becomes RW.
     * Earlier (and macOS): pages are born RW, and the alias becomes RX. */
    uint8_t *first = (rx_first ? rx : rw) + off, *second = (rx_first ? rw : rx) + off;
    if (mmap(first, size, rx_first ? PROT_READ | PROT_EXEC : PROT_READ | PROT_WRITE,
             MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED) return ITUX_JIT_MAP_FAILED;
#if ON_DEVICE
    if (itux_jit_device_has_txm() && stik_call(1, first, size) != first) return ITUX_JIT_NEEDS_SCRIPT;
#endif
    vm_address_t alias = (vm_address_t)second;
    if (vm_remap(mach_task_self(), &alias, size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(),
                 (vm_address_t)first, false, &cur, &max, VM_INHERIT_NONE) != KERN_SUCCESS) return ITUX_JIT_MAP_FAILED;
    if (mprotect(second, size, rx_first ? PROT_READ | PROT_WRITE : PROT_READ | PROT_EXEC)) return ITUX_JIT_MAP_FAILED;
    return ITUX_JIT_OK;
}

#define POOL_ALIGN 65536
static uint8_t *reserve(size_t size)
{
    uint8_t *p = mmap(NULL, size + POOL_ALIGN, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    return p == MAP_FAILED ? NULL : (uint8_t *)(((uintptr_t)p + POOL_ALIGN - 1) & ~(uintptr_t)(POOL_ALIGN - 1));
}

static itux_jit_status map_pool(size_t size, size_t fixed, const itux_jit_hole *holes, size_t n)
{
    itux_jit_status s = ITUX_JIT_OK;
    uint8_t *rx = reserve(size), *rw = reserve(size);
    block *b = calloc(1, sizeof *b), *f = fixed ? calloc(1, sizeof *f) : NULL;
    size_t pos = 0;
    if (!rx || !rw || !b || (fixed && !f)) return ITUX_JIT_MAP_FAILED;   /* nothing to undo but reservations */
    for (size_t i = 0; s == ITUX_JIT_OK && i <= n; i++) {
        size_t end = i < n ? holes[i].offset : size;
        if (end > pos) s = map_code(rx, rw, pos, end - pos);
        if (s != ITUX_JIT_OK || i == n) break;
        if (mmap(rx + holes[i].offset, holes[i].size, PROT_READ | PROT_WRITE,
                 MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED) s = ITUX_JIT_MAP_FAILED;
        pos = holes[i].offset + holes[i].size;
    }
    if (s == ITUX_JIT_OK) {
        *b = (block){ fixed, size - fixed, false, NULL };
        if (f) *f = (block){ 0, fixed, true, b };
        blocks = f ? f : b; pool_rx = rx; pool_rw = rw; pool_size = size;
    }
#if ON_DEVICE
    if (s != ITUX_JIT_NEEDS_SCRIPT && itux_jit_device_has_txm()) stik_call(0, NULL, 0);     /* detach */
#endif
    return s;
}

static size_t round_page_up(size_t n)
{
    size_t p = (size_t)getpagesize();
    return n > SIZE_MAX - p ? 0 : (n + p - 1) / p * p;
}

itux_jit_status itux_jit_init(size_t size) { return itux_jit_init_layout(size, 0, NULL, 0); }

itux_jit_status itux_jit_init_layout(size_t size, size_t fixed, const itux_jit_hole *holes, size_t n)
{
    itux_jit_status s;
    size_t mask = (size_t)getpagesize() - 1, pos = 0;
    size = round_page_up(size);
    if (!size || fixed >= size || (fixed & mask)) return ITUX_JIT_BAD_SIZE;
    for (size_t i = 0; i < n; i++) {
        if (holes[i].offset < pos || !holes[i].size || ((holes[i].offset | holes[i].size) & mask) ||
            holes[i].offset + holes[i].size > fixed) return ITUX_JIT_BAD_SIZE;
        pos = holes[i].offset + holes[i].size;
    }
    pthread_mutex_lock(&lock);
    if (pool_rx) s = ITUX_JIT_ALREADY;
    else if (!itux_jit_debugger_seen()) s = ITUX_JIT_NO_DEBUGGER;
    else s = map_pool(size, fixed, holes, n);
    pthread_mutex_unlock(&lock);
    return s;
}

void *itux_jit_base(void) { return pool_rx; }

void *itux_jit_alloc(size_t size)
{
    void *r = NULL;
    size = round_page_up(size);
    if (!size) return NULL;
    pthread_mutex_lock(&lock);
    for (block *b = blocks; b; b = b->next) {
        if (b->used || b->size < size) continue;
        if (b->size > size) {
            block *rest = calloc(1, sizeof *rest);
            if (!rest) break;
            *rest = (block){ b->off + size, b->size - size, false, b->next };
            b->next = rest;
            b->size = size;
        }
        b->used = true;
        r = pool_rx + b->off;
        break;
    }
    pthread_mutex_unlock(&lock);
    return r;
}

bool itux_jit_free(void *rx)
{
    bool ok = false;
    pthread_mutex_lock(&lock);
    block *prev = NULL;
    for (block *b = blocks; b; prev = b, b = b->next) {
        if (!b->used || pool_rx + b->off != (uint8_t *)rx) continue;
        b->used = false;
        ok = true;
        block *n = b->next;
        if (n && !n->used) { b->size += n->size; b->next = n->next; free(n); }
        if (prev && !prev->used) { prev->size += b->size; prev->next = b->next; free(b); }
        break;
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

bool itux_jit_contains(const void *p)
{
    return pool_rx && (const uint8_t *)p >= pool_rx && (const uint8_t *)p < pool_rx + pool_size;
}
ptrdiff_t itux_jit_write_offset(void) { return pool_rw - pool_rx; }
void *itux_jit_writable(const void *rx)
{
    return itux_jit_contains(rx) ? (uint8_t *)rx + itux_jit_write_offset() : NULL;
}

void itux_jit_flush(void *rx, size_t size)
{
    /* Clean the data side through the alias it was written by, then
     * invalidate instructions at the address they run from. */
    void *rw = itux_jit_writable(rx);
    if (rw) sys_dcache_flush(rw, size);
    sys_icache_invalidate(rx, size);
}

itux_jit_stats itux_jit_get_stats(void)
{
    itux_jit_stats s = {0};
    pthread_mutex_lock(&lock);
    s.total = pool_size;
    for (block *b = blocks; b; b = b->next) {
        if (b->used) s.used += b->size;
        else if (b->size > s.largest_free) s.largest_free = b->size;
    }
    pthread_mutex_unlock(&lock);
    return s;
}
