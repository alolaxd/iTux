/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The Metal layer a Windows game draws into. Without a screen attached it is an off-screen layer. */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

void *(*itux_layer_for_window)(uintptr_t hwnd);   /* set by the app to show a window on screen */

__attribute__((visibility("default"), used)) void *itux_create_metal_layer(uintptr_t hwnd, void *device, void **view) {
  CAMetalLayer *layer = itux_layer_for_window ? (__bridge CAMetalLayer *)itux_layer_for_window(hwnd) : nil;
  if (!layer) layer = [CAMetalLayer layer];
  void (^set)(void) = ^{   /* a layer on screen belongs to the main thread */
    layer.device = (__bridge id<MTLDevice>)device;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  };
  if ([NSThread isMainThread]) set(); else dispatch_sync(dispatch_get_main_queue(), set);
  *view = (void *)CFBridgingRetain(layer);
  return *view;
}
__attribute__((visibility("default"), used)) void itux_release_metal_layer(void *view) {
  if (view) CFRelease(view);
}

/* Named Mach ports shared between Windows processes, which are all in this task. */
#include <mach/mach.h>
#include <pthread.h>
#include <string.h>
static pthread_mutex_t port_lock = PTHREAD_MUTEX_INITIALIZER;
static struct { char name[128]; mach_port_t port; } ports[64];
static int port_next;
__attribute__((visibility("default"), used)) int itux_port_register(const char *name, mach_port_t port) {
  pthread_mutex_lock(&port_lock);
  int n = -1;
  for (int i = 0; i < 64; i++) if (!strcmp(ports[i].name, name)) n = i;
  if (n < 0) n = port_next++ % 64;
  if (ports[n].port) mach_port_deallocate(mach_task_self(), ports[n].port);
  mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_SEND, 1);
  strlcpy(ports[n].name, name, sizeof ports[n].name);
  ports[n].port = port;
  pthread_mutex_unlock(&port_lock);
  return 0;
}
__attribute__((visibility("default"), used)) mach_port_t itux_port_find(const char *name) {
  mach_port_t p = 0;
  pthread_mutex_lock(&port_lock);
  for (int i = 0; i < 64; i++) if (ports[i].port && !strcmp(ports[i].name, name)) p = ports[i].port;
  if (p && mach_port_mod_refs(mach_task_self(), p, MACH_PORT_RIGHT_SEND, 1)) p = 0;
  pthread_mutex_unlock(&port_lock);
  return p;
}
