// SPDX-License-Identifier: GPL-2.0-or-later
#include "iTuxJIT.h"
#include "iTuxVM.h"
int itux_fex_test(const char *elf, const char *tso, void (*out)(const char *));
void itux_crashlog_start(const char *path);
void itux_crashlog_stage(const char *name);
int itux_ios_probe(void (*out)(const char *), void *image, int wine_ran);
int itux_wine_ran(void);
int itux_wine_create_pool(const char *root, unsigned long jit_size, char *msg, unsigned long msg_size);
void *itux_wine_probe_image(void);
extern void *(*itux_layer_for_window)(unsigned long hwnd);
int itux_gfx_test(const char *libs, const char *root, const char *exe, const char *prefix, int frames, int w, int h, void (*out)(const char *));
int itux_wine_test(const char *libs, const char *root, const char *exe, const char *prefix, void (*out)(const char *));
