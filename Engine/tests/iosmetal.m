/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Mac interposer: stops on Metal options that iOS rejects (managed storage, render target barriers, macOS-only
   device calls), so iOS builds of DXMT can be checked on a Mac. DYLD_INSERT_LIBRARIES=build/iosmetal.dylib */
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>
static int checked;
static void bad(const char *what) { fprintf(stderr, "iosmetal: iOS rejects this: %s\n", what); abort(); }
static void opts(MTLResourceOptions o, const char *w) { checked++; if (((o >> 4) & 15) == 1) bad(w); }
#define HOOK(cls, sel, ret, args, call, check) do { Method m = class_getInstanceMethod(cls, sel); \
  if (m) { ret (*old)(id, SEL, ...) = (void *)method_getImplementation(m); (void)old; \
    class_replaceMethod(cls, sel, imp_implementationWithBlock(^ret args { check; return call; }), method_getTypeEncoding(m)); } } while (0)
typedef id (*F2)(id, SEL, NSUInteger, MTLResourceOptions);
typedef id (*F4)(id, SEL, void *, NSUInteger, MTLResourceOptions, id);
typedef id (*F1)(id, SEL, id);
typedef void (*FB)(id, SEL, MTLBarrierScope);
typedef void (*FB3)(id, SEL, MTLBarrierScope, MTLRenderStages, MTLRenderStages);
#define IMP_OF(cls, sel) method_getImplementation(class_getInstanceMethod(cls, sel))
static void hook(Class c, SEL s, id block) { Method m = class_getInstanceMethod(c, s); class_replaceMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m)); }
static void encoders(id<MTLDevice> d) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
    t.usage = MTLTextureUsageRenderTarget; t.storageMode = MTLStorageModePrivate;
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = [d newTextureWithDescriptor:t];
    id<MTLCommandBuffer> b = [[d newCommandQueue] commandBuffer];
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:p];
    Class c = object_getClass(e);
    SEL s = @selector(memoryBarrierWithScope:afterStages:beforeStages:);
    FB3 old = (FB3)IMP_OF(c, s);
    hook(c, s, ^(id o, MTLBarrierScope x, MTLRenderStages a, MTLRenderStages f) { checked++; if (x & 4) bad("render target barrier"); old(o, s, x, a, f); });
    [e endEncoding];
  });
}
__attribute__((constructor)) static void start(void) {
  @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    Class c = object_getClass(d);
    encoders(d);
    SEL s1 = @selector(newBufferWithLength:options:), s2 = @selector(newBufferWithBytesNoCopy:length:options:deallocator:),
        s3 = @selector(newTextureWithDescriptor:), s4 = @selector(newHeapWithDescriptor:), s5 = NSSelectorFromString(@"setShouldMaximizeConcurrentCompilation:");
    F2 o1 = (F2)IMP_OF(c, s1); F4 o2 = (F4)IMP_OF(c, s2); F1 o3 = (F1)IMP_OF(c, s3), o4 = (F1)IMP_OF(c, s4);
    hook(c, s1, ^id(id o, NSUInteger n, MTLResourceOptions x) { opts(x, "managed buffer"); return o1(o, s1, n, x); });
    hook(c, s2, ^id(id o, void *p, NSUInteger n, MTLResourceOptions x, id b) { opts(x, "managed buffer over memory"); return o2(o, s2, p, n, x, b); });
    hook(c, s3, ^id(id o, MTLTextureDescriptor *t) { opts(t.resourceOptions, "managed texture"); if (t.pixelFormat == 255) bad("D24S8 texture"); return o3(o, s3, t); });
    hook(c, s4, ^id(id o, MTLHeapDescriptor *h) { opts(h.resourceOptions, "managed heap"); return o4(o, s4, h); });
    if ([d respondsToSelector:s5]) hook(c, s5, ^(id o, BOOL b) { bad("setShouldMaximizeConcurrentCompilation"); });
    atexit_b(^{ fprintf(stderr, "iosmetal: %d calls checked\n", checked); });
  }
}
