// SPDX-License-Identifier: GPL-2.0-or-later
// How often does the OS clobber x18, and on which events? (Wine's ARM64 ABIs
// keep the TEB there; Apple reserves it.) Compiled code never uses x18 here.
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include "x18probe.h"

#define MAGIC 0x1234567812345678ull
static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// Sets x18 and spins n iterations in one asm block; returns x18 at the end.
static uint64_t spin(uint64_t n, uint64_t *left)
{
    uint64_t out, magic = MAGIC;
    __asm__ volatile("mov x18, %[m]\n1: cmp x18, %[m]\n b.ne 2f\n subs %[n], %[n], #1\n b.ne 1b\n2: mov %[o], x18\n"
                     : [o] "=&r"(out), [n] "+r"(n) : [m] "r"(magic) : "x18", "cc");
    *left = n;
    return out;
}
// Through libc: the app makes no system calls of its own.
#define CALL_CLOBBERS "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "x30", "cc", "memory"
static uint64_t across_syscall(void)
{
    uint64_t magic = MAGIC;
    register uint64_t out __asm__("x19");
    __asm__ volatile("mov x18, %[m]\n bl _getppid\n mov %[o], x18\n" : [o] "=r"(out) : [m] "r"(magic) : CALL_CLOBBERS);
    return out;
}
static uint64_t across_fault(volatile uint32_t *page)
{
    uint64_t out, magic = MAGIC;
    __asm__ volatile("mov x18, %[m]\n str wzr, [%[p]]\n mov %[o], x18\n"
                     : [o] "=&r"(out) : [m] "r"(magic), [p] "r"(page) : "x18", "memory");
    return out;
}
static _Atomic uint64_t seen_in_handler;
static void on_sig(int s) { (void)s; uint64_t v; __asm__ volatile("mov %0, x18" : "=r"(v)); seen_in_handler = v; }
static uint64_t across_signal(void)
{
    uint64_t magic = MAGIC;
    register uint64_t out __asm__("x19");
    register uint64_t pid __asm__("x0") = (uint64_t)getpid();
    register uint64_t sig __asm__("x1") = SIGUSR1;
    __asm__ volatile("mov x18, %[m]\n bl _kill\n mov %[o], x18\n" : [o] "=r"(out), "+r"(pid), "+r"(sig) : [m] "r"(magic)
                     : "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "x30", "cc", "memory");
    return out;
}
static _Atomic int stop;
static void *hog(void *a) { (void)a; while (!stop) { __asm__ volatile("yield"); } return NULL; }

int itux_x18_probe(void (*out)(const char *))
{
    char line[256];
#define SAY(...) do { snprintf(line, sizeof line, __VA_ARGS__); out(line); } while (0)
    int sys = 0, flt = 0, sig = 0, N = 2000;
    uint64_t v = 0, bad = 0;
    for (int i = 0; i < N; i++) { v = across_syscall(); if (v != MAGIC) { sys++; bad = v; } }
    SAY("x18 across a system call: %d of %d lost (last value 0x%llx)\n", sys, N, sys ? bad : MAGIC);

    size_t ps = (size_t)getpagesize();
    uint8_t *m = mmap(NULL, ps * (size_t)N, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    for (int i = 0; i < N; i++) { v = across_fault((volatile uint32_t *)(m + ps * (size_t)i)); if (v != MAGIC) { flt++; bad = v; } }
    munmap(m, ps * (size_t)N);
    SAY("x18 across a page fault: %d of %d lost (last value 0x%llx)\n", flt, N, flt ? bad : MAGIC);

    struct sigaction act = { .sa_handler = on_sig }, old;
    sigaction(SIGUSR1, &act, &old);
    int hsig = 0;
    for (int i = 0; i < 500; i++) { seen_in_handler = 0; v = across_signal(); if (v != MAGIC) sig++; if (seen_in_handler != MAGIC) hsig++; }
    sigaction(SIGUSR1, &old, NULL);
    SAY("x18 across a signal: %d of 500 lost afterwards, %d of 500 lost inside the handler\n", sig, hsig);

    int lost = 0; uint64_t t0 = now_ns();
    pthread_t th[8];
    stop = 0;
    for (int i = 0; i < 8; i++) pthread_create(&th[i], NULL, hog, NULL);
    while (now_ns() - t0 < 3000000000ull) {
        uint64_t left; v = spin(5000000, &left);
        if (v != MAGIC) { lost++; bad = v; }
    }
    stop = 1;
    for (int i = 0; i < 8; i++) pthread_join(th[i], NULL);
    SAY("x18 in plain code for 3 s (timer interrupts, 8 busy threads): lost %d times (last value 0x%llx)\n", lost, lost ? bad : MAGIC);
    return sys + flt + sig + lost;
}
#ifndef ITUX_APP
static void put(const char *s) { fputs(s, stdout); }
int main(void) { setvbuf(stdout, NULL, _IONBF, 0); return itux_x18_probe(put) ? 1 : 0; }
#endif
