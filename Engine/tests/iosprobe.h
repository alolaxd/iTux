/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once
/* Checks what single-process Wine needs from iOS. image: itux_wine_probe_image(); wine_ran: Wine has run in this
   launch and owns the TSD slot. Returns the number of failures. */
int itux_ios_probe(void (*out)(const char *), void *image, int wine_ran);
