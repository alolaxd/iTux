/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "iTuxJIT.h"
#include <assert.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdio.h>
#include <unistd.h>
#undef NDEBUG
#define CHECK(x) do { if (!(x)) { printf("FAIL line %d: %s\n", __LINE__, #x); return 1; } } while (0)
static int prot_of(void *p) {
    vm_address_t a = (vm_address_t)p; vm_size_t sz; mach_port_t o;
    vm_region_basic_info_data_64_t i; mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
    return vm_region_64(mach_task_self(), &a, &sz, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&i, &n, &o) ? -1 : i.protection;
}
static int emit_and_run(int v) {                 /* mov w0,#v ; ret */
    uint32_t *rx = itux_jit_alloc(4096); if (!rx) return -1;
    uint32_t *rw = itux_jit_writable(rx);
    rw[0] = 0x52800000u | ((uint32_t)v << 5); rw[1] = 0xd65f03c0;
    itux_jit_flush(rx, 8);
    int r = ((int (*)(void))rx)();
    return itux_jit_free(rx) ? r : -1;
}
static void *worker(void *arg) {
    for (int i = 0; i < 5000; i++) { int v = ((int)(long)arg * 5000 + i) & 0xffff; if (emit_and_run(v) != v) return (void *)1; }
    return NULL;
}
int main(void) {
    size_t pg = getpagesize();
    CHECK(itux_jit_alloc(1) == NULL);
    CHECK(itux_jit_init(0) == ITUX_JIT_BAD_SIZE);
    CHECK(itux_jit_init(SIZE_MAX) == ITUX_JIT_BAD_SIZE);
    CHECK(itux_jit_init(16 << 20) == ITUX_JIT_OK);
    CHECK(itux_jit_init(16 << 20) == ITUX_JIT_ALREADY);
    void *a = itux_jit_alloc(1), *b = itux_jit_alloc(pg + 1), *c = itux_jit_alloc(pg);
    CHECK(a && b && c && (char *)b - (char *)a == (long)pg && (char *)c - (char *)b == (long)(2 * pg));
    CHECK(prot_of(a) == (VM_PROT_READ | VM_PROT_EXECUTE));
    CHECK(prot_of(itux_jit_writable(a)) == (VM_PROT_READ | VM_PROT_WRITE));
    CHECK(itux_jit_free(b) && !itux_jit_free(b) && !itux_jit_free((char *)a + 4));
    CHECK(itux_jit_alloc(2 * pg) == b);
    CHECK(itux_jit_free(a) && itux_jit_free(c) && itux_jit_free(b));
    itux_jit_stats s = itux_jit_get_stats();
    CHECK(s.used == 0 && s.largest_free == s.total && s.total == 16 << 20);
    CHECK(itux_jit_alloc(s.total + 1) == NULL);
    void *all = itux_jit_alloc(s.total); CHECK(all && !itux_jit_alloc(1) && itux_jit_free(all));
    CHECK(itux_jit_writable(&s) == NULL && !itux_jit_contains(&s));
    CHECK(emit_and_run(1234) == 1234);
    pthread_t t[4]; void *r;
    for (long i = 0; i < 4; i++) pthread_create(&t[i], 0, worker, (void *)i);
    for (int i = 0; i < 4; i++) { pthread_join(t[i], &r); CHECK(r == NULL); }
    s = itux_jit_get_stats(); CHECK(s.used == 0 && s.largest_free == s.total);
    puts("iTuxJIT: all tests passed"); return 0;
}
