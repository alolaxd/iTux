/* Linux names FEXCore expects, on Darwin. Force-included into C++ sources.
 * SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once
#ifdef __cplusplus
#include <cerrno>
#include <cstddef>
#include <optional>
#include <type_traits>
#include <climits>
#include <cmath>
#include <limits.h>
#include <csignal>
#include <cstdint>
#include <cstdlib>
#include <ctime>
#include <malloc/malloc.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#undef SYS_futex
#undef SYS_rt_sigprocmask
#undef SYS_gettid
namespace itux_compat { struct Futex {}; struct SigMask {}; }
#define SYS_futex (::itux_compat::Futex {})
#define SYS_rt_sigprocmask (::itux_compat::SigMask {})

#define FUTEX_WAIT 0
#define FUTEX_WAKE 1
#define FUTEX_WAIT_BITSET 9
#define FUTEX_WAKE_BITSET 10
#define FUTEX_PRIVATE_FLAG 128
#define MADV_HUGEPAGE 14
#define MADV_NOHUGEPAGE 15

extern "C" int __ulock_wait(uint32_t op, void* addr, uint64_t value, uint32_t timeout_us);
extern "C" int __ulock_wake(uint32_t op, void* addr, uint64_t value);

/* ulock has no bitsets, so a bitset wake wakes everyone; all FEX waiters
 * re-check their condition in a loop. */
inline long syscall(itux_compat::Futex, void* addr, int op, uint32_t val, const struct timespec* ts = nullptr, void* = nullptr, uint32_t = 0) {
  const int cmd = op & ~FUTEX_PRIVATE_FLAG;
  if (cmd == FUTEX_WAIT || cmd == FUTEX_WAIT_BITSET) {
    uint64_t us = 0; /* 0 = forever */
    if (ts) {
      us = uint64_t(ts->tv_sec) * 1000000 + ts->tv_nsec / 1000;
      us = us == 0 ? 1 : us > UINT32_MAX ? UINT32_MAX : us;
    }
    return __ulock_wait(1 /* UL_COMPARE_AND_WAIT */, addr, val, uint32_t(us)) < 0 ? -1 : 0;
  }
  const bool all = cmd == FUTEX_WAKE_BITSET || val > 1;
  return __ulock_wake(1 | (all ? 0x100 /* ULF_WAKE_ALL */ : 0), addr, 0) < 0 ? -1 : 0;
}
inline long syscall(itux_compat::Futex f, void* addr, int op, uint32_t val, int, void* a2, uint32_t v3) {
  return syscall(f, addr, op, val, static_cast<const struct timespec*>(nullptr), a2, v3);
}
/* FEX passes a 64-bit kernel mask (bit n-1 = signal n); Darwin's is 32-bit. */
template<typename Old>
inline long syscall(itux_compat::SigMask, int how, const uint64_t* set, Old old, size_t) {
  sigset_t s = set ? sigset_t(*set) : 0, o = 0;
  const int r = pthread_sigmask(how, set ? &s : nullptr, &o);
  if constexpr (!std::is_same_v<Old, std::nullptr_t>) { if (old) *old = o; }
  return r ? (errno = r, -1) : 0;
}
template<typename Old>
inline long syscall(itux_compat::SigMask t, int how, const std::optional<uint64_t>* set, Old old, size_t n) {
  return syscall(t, how, set && *set ? &**set : nullptr, old, n);
}

inline pid_t gettid() { uint64_t id = 0; pthread_threadid_np(nullptr, &id); return pid_t(id); }
inline int tgkill(pid_t, pid_t, int) { errno = ENOSYS; return -1; }
inline int renameat2(int a, const char* b, int c, const char* d, unsigned) { return ::renameat(a, b, c, d); }
inline int getcpu(uint32_t* c, uint32_t* n) { if (c) *c = 0; if (n) *n = 0; return 0; }
inline long getrandom_compat(void* p, size_t n) { arc4random_buf(p, n); return long(n); }
namespace itux_compat { struct GetRandom {}; }
#undef SYS_getrandom
#define SYS_getrandom (::itux_compat::GetRandom {})
inline long syscall(itux_compat::GetRandom, void* p, size_t n, unsigned = 0) { return getrandom_compat(p, n); }
inline void sincos(double x, double* s, double* c) { __sincos(x, s, c); }
inline int prctl(int, ...) { errno = ENOSYS; return -1; }
inline void* memalign(size_t a, size_t n) { void* p = nullptr; return posix_memalign(&p, a < sizeof(void*) ? sizeof(void*) : a, n) ? nullptr : p; }
inline size_t malloc_usable_size(void* p) { return ::malloc_size(p); }
#endif
