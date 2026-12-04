/*
 * iTuxJIT: executable memory for an in-process JIT on iOS, through StikDebug.
 * SPDX-License-Identifier: GPL-2.0-or-later
 *
 * Every page of generated or loaded code (FEX, Wine PE images) comes from ONE
 * pool. On iOS 26+ devices with TXM (A15 and later) the attached debugger must
 * prepare executable regions, and it is detached once the pool exists so that
 * the guest's signals do not stop in it. The pool therefore cannot grow.
 *
 * The pool is mapped twice: code runs at its RX address and is only ever
 * written through the RW alias. No page is writable and executable at once.
 */
#ifndef ITUX_JIT_H
#define ITUX_JIT_H
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    ITUX_JIT_OK = 0,
    ITUX_JIT_NO_DEBUGGER,     /* CS_DEBUGGED unset: enable JIT in StikDebug */
    ITUX_JIT_NEEDS_SCRIPT,    /* TXM device: StikDebug must use universal.js */
    ITUX_JIT_MAP_FAILED,      /* mmap / vm_remap / mprotect failed */
    ITUX_JIT_ALREADY,         /* the pool already exists */
    ITUX_JIT_BAD_SIZE,
} itux_jit_status;

const char *itux_jit_status_text(itux_jit_status s);

/* Cheap check for the UI. Never executes code or traps. */
bool itux_jit_debugger_seen(void);
bool itux_jit_device_has_txm(void);
/* True when that was a guess because the firmware could not be inspected. */
bool itux_jit_txm_assumed(void);

/* Creates the pool (size is rounded up to whole pages), then detaches the
 * debugger on TXM devices. Call once, with StikDebug attached. */
itux_jit_status itux_jit_init(size_t size);

/* The same, with the first `fixed` bytes laid out by the caller: `holes` (sorted, page-granular) are ordinary
 * read-write memory, the rest of the pool is code. iOS never lets a code page become anything else later. */
typedef struct { size_t offset, size; } itux_jit_hole;
itux_jit_status itux_jit_init_layout(size_t size, size_t fixed, const itux_jit_hole *holes, size_t n);
/* 64K aligned start of the pool, NULL before it exists. */
void *itux_jit_base(void);

/* Page-granular; returns an RX address, or NULL when the pool is full. */
void *itux_jit_alloc(size_t size);
bool  itux_jit_free(void *rx);

/* RX address -> RW alias. NULL if `rx` is outside the pool. */
void *itux_jit_writable(const void *rx);
/* Constant RW-RX distance, for emitters that keep one cursor. */
ptrdiff_t itux_jit_write_offset(void);
bool  itux_jit_contains(const void *p);
/* Call after writing code and before running it. Takes the RX address. */
void  itux_jit_flush(void *rx, size_t size);

typedef struct { size_t total, used, largest_free; } itux_jit_stats;
itux_jit_stats itux_jit_get_stats(void);

#ifdef __cplusplus
}
#endif
#endif
