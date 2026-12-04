// SPDX-License-Identifier: GPL-2.0-or-later
// CPU kernels built twice: for x86-64 (run through FEX) and natively. Each
// returns a checksum, so a wrong translation shows up as a mismatch.
#include <stdint.h>
typedef uint64_t u64;
typedef float v4f __attribute__((vector_size(16)));
typedef uint32_t v4u __attribute__((vector_size(16)));
#define NI __attribute__((noinline, used, visibility("default")))
static inline u64 bits(double d) { u64 v; __builtin_memcpy(&v, &d, 8); return v; }

NI u64 k_int(long n) { u64 x = 88172645463325252ull, s = 0; for (long i = 0; i < n; i++) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; s += x * 0x9E3779B97F4A7C15ull; } return s; }
NI u64 k_branch(long n) { u64 x = 1, s = 0; for (long i = 0; i < n; i++) { x = x * 6364136223846793005ull + 1442695040888963407ull; if (x >> 63) s += i; else if ((x >> 40) & 1) s ^= i; else s -= 3; } return s; }
static u64 chain[1 << 15];
NI u64 k_ptrchase(long n) { for (int i = 0; i < 1 << 15; i++) chain[i] = (i * 12289 + 1) & ((1 << 15) - 1); u64 p = 0; for (long i = 0; i < n; i++) p = chain[p]; return p; }
NI u64 k_double(long n) { double zr = 0, zi = 0, s = 0; for (long i = 0; i < n; i++) { double r = zr * zr - zi * zi + 0.1, j = 2 * zr * zi + 0.1; zr = r; zi = j; s += r / (1.5 + j); } return bits(s); }
NI u64 k_mat4(long n) { // float mat4 * vec4, the core of game math
  v4f m0 = {1, .1f, 0, 0}, m1 = {-.1f, 1, 0, 0}, m2 = {0, 0, 1, 0}, m3 = {0, 0, 0, 1}, v = {1, 2, 3, 1}, k = {.995f, .995f, .995f, .995f};
  for (long i = 0; i < n; i++) { v4f x = __builtin_shufflevector(v, v, 0, 0, 0, 0), y = __builtin_shufflevector(v, v, 1, 1, 1, 1), z = __builtin_shufflevector(v, v, 2, 2, 2, 2), w = __builtin_shufflevector(v, v, 3, 3, 3, 3); v = (m0 * x + m1 * y + m2 * z + m3 * w) * k; }
  return bits((double)v[0] + v[1] * 3.0); }
NI u64 k_vecint(long n) { v4u a = {1, 2, 3, 4}, b = {5, 6, 7, 8}; for (long i = 0; i < n; i++) { a += b; b ^= a << 3; a -= b >> 5; } return a[0] ^ ((u64)b[3] << 32); }
static volatile u64 mem[64];
NI u64 k_loadstore(long n) { u64 s = 0; for (long i = 0; i < n; i++) { u64 v = mem[i & 63] + i; mem[(i * 7) & 63] = v; s += v; } return s; }
NI u64 f_a(u64 x) { return x * 3 + 1; } NI u64 f_b(u64 x) { return x ^ 0x55; } NI u64 f_c(u64 x) { return (x >> 1) + 7; } NI u64 f_d(u64 x) { return x - 9; }
NI u64 k_callind(long n) { // virtual-call style dispatch; pointers built at run time (no relocations)
  u64 (*volatile t[4])(u64) = {f_a, f_b, f_c, f_d}; u64 x = 1; for (long i = 0; i < n; i++) x = t[(x ^ i) & 3](x); return x; }
NI u64 k_fib(long n) { return n < 2 ? (u64)n : k_fib(n - 1) + k_fib(n - 2); }
// Accesses that straddle 16 bytes: ldapr/stlr fault on these and FEX backpatches.
static unsigned char ub[4096];
NI u64 k_unaligned(long n) { u64 s = 0; volatile unsigned char *p = ub; for (long i = 0; i < n; i++) { u64 v; unsigned char *q = (unsigned char *)p + ((i * 24) % 4000) + 11; __builtin_memcpy(&v, q, 8); __asm__ volatile("" ::: "memory"); v += i; __builtin_memcpy(q, &v, 8); __asm__ volatile("" ::: "memory"); s += v; } return s; }
// Deeper than FEX's call-return stack, forcing its guard pages.
NI u64 deep(long n, volatile u64 *a) { if (!n) return 1; u64 r = deep(n - 1, a); *a += r; return r + (*a & 3); }
NI u64 k_deep(long n) { volatile u64 a = 0; return deep(n, &a) + a; }
NI u64 k_divsd(long n) { double a = 1, b = 0; for (long i = 1; i <= n; i++) { a = a / 1.0000001 + (float)i * .5f; b += __builtin_sqrt(a); } return bits(a + b); }
NI u64 k_atomic(long n) { static u64 c; c = 0; u64 s = 0; for (long i = 0; i < n; i++) s += __atomic_fetch_add(&c, i, __ATOMIC_SEQ_CST); return s; }
// One large straight-line block, so translation needs a big buffer.
#define R1 x = (x ^ (x >> 7)) * 0x9E3779B97F4A7C15ull + (x << 3);
#define R8 R1 R1 R1 R1 R1 R1 R1 R1
#define R64 R8 R8 R8 R8 R8 R8 R8 R8
NI u64 k_bigblock(long n) { u64 x = 1; for (long i = 0; i < n; i++) { R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 R64 } return x; }
