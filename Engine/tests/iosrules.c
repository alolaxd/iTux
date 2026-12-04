// SPDX-License-Identifier: GPL-2.0-or-later
// Mac only: behave like iOS towards executable memory. Load with DYLD_INSERT_LIBRARIES.
#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

static int denied_count;
static int has_exec(void *addr, size_t len) {
  mach_vm_address_t a = (mach_vm_address_t)addr, end = a + len;
  while (a < end) {
    mach_vm_size_t size;
    vm_region_basic_info_data_64_t i;
    mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t o;
    if (mach_vm_region(mach_task_self(), &a, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&i, &n, &o) || a >= end) return 0;
    if (i.protection & VM_PROT_EXECUTE) return 1;
    a += size;
  }
  return 0;
}
static int deny(const char *what, void *p, size_t n) {
  if (denied_count++ < 20) fprintf(stderr, "iosrules: %s of executable %p+%zx denied\n", what, p, n);
  errno = EACCES;
  return -1;
}
static void *my_mmap(void *p, size_t n, int prot, int flags, int fd, off_t off) {
  if ((flags & MAP_FIXED) && has_exec(p, n)) { deny("replacement", p, n); return MAP_FAILED; }
  return mmap(p, n, prot, flags, fd, off);
}
static int my_munmap(void *p, size_t n) { return has_exec(p, n) ? deny("unmapping", p, n) : munmap(p, n); }
static int my_mprotect(void *p, size_t n, int prot) { return has_exec(p, n) && !(prot & PROT_EXEC) ? deny("protection change", p, n) : mprotect(p, n, prot); }
__attribute__((destructor)) static void report(void) { fprintf(stderr, "iosrules: %d denied\n", denied_count); }
#define INTERPOSE(f) __attribute__((used, section("__DATA,__interpose"))) static struct { void *a, *b; } i_##f = {(void *)my_##f, (void *)f};
INTERPOSE(mmap)
INTERPOSE(munmap)
INTERPOSE(mprotect)
