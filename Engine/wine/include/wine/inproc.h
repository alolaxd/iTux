/* iTux: several Windows processes inside one Unix process.
 *
 * Each one is a private copy of the Unix libraries. The host loads the copy,
 * calls wine_inproc_main() on a new thread and provides these callbacks.
 */
#ifndef __WINE_WINE_INPROC_H
#define __WINE_WINE_INPROC_H

#include <signal.h>
#include <stddef.h>
#include <stdint.h>

/* pthread TSD slots taken by the host before anything else runs */
#define WINE_INPROC_TEB_SLOT   500
#define WINE_INPROC_CTX_SLOT   501

/* All code runs from one pool: executable at base, writable at base + delta. Also read by FEX, through Peb->SparePointers[0]. */
struct wine_inproc_pool
{
    uintptr_t base, size;
    ptrdiff_t delta;
};

struct wine_inproc
{
    void  *ctx;                                                    /* stored in WINE_INPROC_CTX_SLOT by every Windows thread */
    const char *root;                                              /* directory with dlls/, programs/ and nls/ */
    const char *lib_prefix;                                        /* Unix library "x.so" is loaded from lib_prefix "x.dylib" */
    int    socketfd;                                               /* server socket, or -1 to connect */
    int  (*start_server)(void);
    void (*thread_started)( void *ctx );                           /* once for every thread but the first; its end is seen by the CTX key destructor */
    void (*exited)( void *ctx, int status );                       /* the Windows process ended; its last thread is about to exit */
    int  (*spawn)( int argc, char **argv, int socketfd, int unixdir ); /* takes ownership of the fds; 0 on success */
    int  (*set_handler)( void *ctx, int sig, const struct sigaction *act );
    const struct wine_inproc_pool *pool;                           /* NULL to let the kernel hand out executable memory */
    void *(*pool_alloc)( size_t size, uint32_t layout );           /* 64K aligned; layout != 0 may return a freed range of the same layout */
    void (*pool_free)( void *ptr, size_t size, uint32_t layout );
    void (*pool_flush)( void *ptr, size_t size );                  /* after writing code */
};

typedef void (*wine_inproc_main_func)( int argc, char *argv[], const struct wine_inproc *params );

#endif
