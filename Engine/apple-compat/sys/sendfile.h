#pragma once
#include <sys/types.h>
#include <errno.h>
/* Linux sendfile: callers fall back when it fails. */
static inline ssize_t sendfile(int, int, off_t*, size_t) { errno = ENOSYS; return -1; }
