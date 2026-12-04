/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
/* Creates or refreshes the Windows folder from the read-only files in root. 0 on success. */
int itux_wine_prepare(const char *prefix, const char *root);
/* Runs a Windows program, its child processes and wineserver as threads of this process. Needs the iTuxJIT pool.
 * libs: directory with wineserver.dylib and the per-process copies p<N>-<library>.dylib; root: dlls/, programs/, nls/.
 * Environment: WINEPREFIX, WINESERVERDIR, WINESERVERNLS.
 * Returns 0: the program ended and *exit_code is set; -1: could not start; -2: timed out. */
/* Wine has run in this launch and keeps its TSD slots. */
int itux_wine_ran(void);
int itux_wine_run(const char *libs, const char *root, int argc, char *const argv[], int timeout_s, int *exit_code);
unsigned long itux_wine_pool_peak(void);
/* Creates the iTuxJIT pool with a slot for every DLL in root/pool.txt. msg says what happened. 0 on success. */
int itux_wine_create_pool(const char *root, unsigned long jit_size, char *msg, unsigned long msg_size);
void *itux_wine_probe_image(void);
#ifdef __cplusplus
}
#endif
