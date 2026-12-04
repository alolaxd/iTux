/*
 * iTuxEngine — drives QEMU.framework in-process.
 */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <TargetConditionals.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <sys/mman.h>
#include <mach/mach.h>
#include <unistd.h>
#include <errno.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <mach/task_info.h>
#include <stdatomic.h>
#include "iTuxVM.h"
#include "qemu-ios-api.h"
#include <dlfcn.h>

/* QEMU is loaded only when a VM starts: it must not affect the Windows path. */
#define QEMU_FUNCTIONS(F) \
    F(qemu_ios_audio_set_callback) \
    F(qemu_ios_balloon_target_mb) \
    F(qemu_ios_console_read) \
    F(qemu_ios_console_write) \
    F(qemu_ios_display_set_callback) \
    F(qemu_ios_display_set_sync_event) \
    F(qemu_ios_free) \
    F(qemu_ios_main) \
    F(qemu_ios_pause) \
    F(qemu_ios_request_shutdown) \
    F(qemu_ios_resume) \
    F(qemu_ios_save_state) \
    F(qemu_ios_send_key) \
    F(qemu_ios_send_touch) \
    F(qemu_ios_jit_set_buffer)
#define DECLARE(f) static __typeof__(f) *p_##f;
QEMU_FUNCTIONS(DECLARE)
static const char *load_qemu(void) {
    void *h = dlopen("@rpath/QEMU.framework/QEMU", RTLD_NOW | RTLD_LOCAL);
    if (!h) return dlerror();
#define FIND(f) if (!(p_##f = (__typeof__(f) *)dlsym(h, #f))) return #f " is missing from QEMU";
    QEMU_FUNCTIONS(FIND)
    return NULL;
}
#define qemu_ios_audio_set_callback (*p_qemu_ios_audio_set_callback)
#define qemu_ios_balloon_target_mb (*p_qemu_ios_balloon_target_mb)
#define qemu_ios_console_read (*p_qemu_ios_console_read)
#define qemu_ios_console_write (*p_qemu_ios_console_write)
#define qemu_ios_display_set_callback (*p_qemu_ios_display_set_callback)
#define qemu_ios_display_set_sync_event (*p_qemu_ios_display_set_sync_event)
#define qemu_ios_free (*p_qemu_ios_free)
#define qemu_ios_main (*p_qemu_ios_main)
#define qemu_ios_pause (*p_qemu_ios_pause)
#define qemu_ios_request_shutdown (*p_qemu_ios_request_shutdown)
#define qemu_ios_resume (*p_qemu_ios_resume)
#define qemu_ios_save_state (*p_qemu_ios_save_state)
#define qemu_ios_send_key (*p_qemu_ios_send_key)
#define qemu_ios_send_touch (*p_qemu_ios_send_touch)
#define qemu_ios_jit_set_buffer (*p_qemu_ios_jit_set_buffer)

#define CONSOLE_ID "itux-con0"

/* ------------------------------------------------------------------- logging */

#include <os/log.h>
#if TARGET_OS_IPHONE
#include <os/proc.h>
#endif

static os_log_t engine_log(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("app.itux.engine", "engine"); });
    return log;
}
#define ELOG(fmt, ...) os_log(engine_log(), fmt, ##__VA_ARGS__)

/* ------------------------------------------------------------------ JIT */
#if TARGET_OS_IPHONE
#include "iTuxJIT.h"
#define CODE_BUFFER (192u << 20)
/* One JIT pool per launch, created while StikDebug is attached. NULL when ready. */
static const char *give_code_buffer(void) {
    itux_jit_status st = itux_jit_init(CODE_BUFFER);
    if (st == ITUX_JIT_ALREADY) return "Another engine already ran. Close iTux, open it again and enable JIT.";
    if (st != ITUX_JIT_OK) return itux_jit_status_text(st);
    void *rx = itux_jit_alloc(CODE_BUFFER);
    if (!rx) return "The JIT pool is too small.";
    qemu_ios_jit_set_buffer(rx, itux_jit_writable(rx), CODE_BUFFER);
    return NULL;
}
#else
static const char *give_code_buffer(void) { return NULL; }
#endif

/* -------------------------------------------------------------- memory budget */

/*
 * Guest RAM is mapped up front and faulted in as the guest touches it, so a
 * guest larger than what iOS lets this process use runs for a while and then
 * gets the app silently jetsam-killed. Without the increased-memory-limit /
 * extended-virtual-addressing entitlements that limit is low, so clamp:
 *   1. to os_proc_available_memory() minus our own overhead
 *      (256 MB TCG code buffer + ~512 MB QEMU, virgl, ANGLE, UI), and
 *   2. to what the address space can actually reserve.
 */
/* `reserve_mb`: memory kept for everything but guest RAM (QEMU, the 256 MB TCG
 * buffer, virgl/ANGLE/Metal, the UI). ~1.5 GB is safe even if the guest touches
 * all of its RAM. Less lets small devices give Android more; the memory watchdog
 * (below) then shrinks the guest before iOS runs out. */
static long guest_ram_budget_mb(long requested_mb, long reserve_mb) {
#if TARGET_OS_IPHONE
    long ram = requested_mb;
    const uint64_t overhead = (uint64_t)reserve_mb << 20;
    uint64_t avail = os_proc_available_memory();
    if (avail > overhead && ((uint64_t)ram << 20) + overhead > avail) {
        long fit = (long)((avail - overhead) >> 20) & ~255L;
        ram = fit < 1024 ? 1024 : fit;
    }
    while (ram > 1024) {
        void *p = mmap(NULL, (size_t)ram << 20, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p != MAP_FAILED) { munmap(p, (size_t)ram << 20); break; }
        ram -= 512;
    }
    ELOG("memory: requested %ld MB, available to process %llu MB, guest gets %ld MB%{public}s",
         requested_mb, avail >> 20, ram,
         ram < requested_mb ? " (clamped: memory entitlements probably not active)" : "");
    return ram;
#else
    return requested_mb;
#endif
}

/* ------------------------------------------------------------------ VM state */

static struct {
    bool created;
    _Atomic ituxvm_state_t state;
    NSArray<NSString *> *argv;
    char *cmdline;
    ituxvm_callbacks_t cb;
    _Atomic bool qemu_done;
    int disp_w, disp_h;
    long ram_mb;          /* after the memory-budget clamp */
    long balloon_mb;      /* current balloon target, 0 = none */
    /* touch: per-slot tracking ids, -1 = up */
    int tracking[10];
    int next_tracking_id;
    /* perf */
    _Atomic uint64_t frames;
    uint64_t last_frames;
    double last_wall, last_cpu, fps;
} vm;

static NSString *fmt(NSString *f, ...) NS_FORMAT_FUNCTION(1, 2);
static NSString *fmt(NSString *f, ...) {
    va_list ap; va_start(ap, f);
    NSString *s = [[NSString alloc] initWithFormat:f arguments:ap];
    va_end(ap);
    return s;
}

static NSArray<NSString *> *build_argv(NSDictionary *cfg) {
    NSMutableArray *a = [NSMutableArray arrayWithObject:@"qemu-system-aarch64"];
    long reserve = [cfg[@"ram_reserve_mb"] longValue] ?: 1536;
    long ram  = guest_ram_budget_mb([cfg[@"ram_mb"] longValue] ?: 1024, MAX(768, MIN(1536, reserve)));
    vm.ram_mb = ram;
    long cpus = [cfg[@"cpus"] longValue] ?: 1;
    NSString *gpu = cfg[@"gpu"] ?: @"none";
    vm.disp_w = [cfg[@"display_width"] intValue] ?: 1080;
    vm.disp_h = [cfg[@"display_height"] intValue] ?: 1920;

    if (cfg[@"firmware_dir"]) [a addObjectsFromArray:@[@"-L", cfg[@"firmware_dir"]]];
    [a addObjectsFromArray:@[
        @"-nodefaults",
        @"-M", @"virt,highmem=on,gic-version=3",
        // pauth-impdef: cheap PAC emulation; the architected QARMA is very slow under TCG.
        // sve/sme off: "max" advertises SVE and SME, so Android's bionic picks its
        // SVE memcpy/memset/strlen/strcmp (ifunc on HWCAP_SVE). TCG has no host
        // SVE to map those to, so every SVE instruction is a helper call and all
        // of Android's memory/string work takes the slow path. Without SVE bionic
        // uses its NEON routines, which TCG translates to host NEON. (Found in
        // Husk, github.com/Leviidev/Husk.) pauth stays on (impdef = cheap): with
        // no PAC the kernel enables its shadow-call-stack rewriting instead.
        @"-cpu", cfg[@"cpu"] ?: @"max,pauth-impdef=on,sve=off,sme=off",
        // split-wx: RX code buffer (debugger-prepared on iOS 26+ TXM devices) + RW alias.
        // This is how TCG JIT works under iOS W^X once a debugger grants CS_DEBUGGED.
        @"-accel", fmt(@"tcg,thread=%@,split-wx=on,tb-size=192", cpus > 1 ? @"multi" : @"single"),
        @"-m", fmt(@"%ld", ram),
        @"-smp", fmt(@"%ld", cpus),
        @"-monitor", @"none",
        @"-chardev", @"ringbuf,id=" CONSOLE_ID ",size=1048576",
        @"-serial", @"chardev:" CONSOLE_ID,
        @"-device", @"virtio-rng-pci",
        @"-device", @"virtio-balloon-pci,free-page-reporting=on",
    ]];

    if ([gpu isEqualToString:@"virgl"]) {
        // The GPU translation layer: virgl commands → virglrenderer → ANGLE → Metal.
        [a addObjectsFromArray:@[@"-display", @"ios,gl=es",
            @"-device", fmt(@"virtio-gpu-gl-pci,xres=%d,yres=%d", vm.disp_w, vm.disp_h)]];
    } else if ([gpu isEqualToString:@"2d"]) {
        [a addObjectsFromArray:@[@"-display", @"ios",
            @"-device", fmt(@"virtio-gpu-pci,xres=%d,yres=%d", vm.disp_w, vm.disp_h)]];
    } else {
        [a addObjectsFromArray:@[@"-display", @"none"]];
    }
    if (![gpu isEqualToString:@"none"]) {
        // "touch_device": "multitouch" (virtio, 10 points) | "tablet" (USB tablet +
        // keyboard: what UTM-targeted Android images such as LineageOS virtio expect).
        if ([cfg[@"touch_device"] isEqualToString:@"tablet"])
            [a addObjectsFromArray:@[@"-device", @"qemu-xhci,id=xhci",
                                     @"-device", @"usb-tablet,bus=xhci.0", @"-device", @"usb-kbd,bus=xhci.0"]];
        else if ([cfg[@"touch_device"] isEqualToString:@"pointer"])     /* desktop Linux, without USB polling */
            [a addObjectsFromArray:@[@"-device", @"virtio-tablet-pci", @"-device", @"virtio-keyboard-pci"]];
        else
            [a addObjectsFromArray:@[@"-device", @"virtio-multitouch-pci", @"-device", @"virtio-keyboard-pci"]];
    }
    int adb_port = [cfg[@"adb_port"] intValue];
    if ([cfg[@"network"] boolValue] || adb_port > 0) {
        // Network off but ADB on: restrict=on keeps the guest offline while the
        // host can still reach the forwarded port.
        NSMutableString *net = [([cfg[@"network"] boolValue] ? @"user,id=net0" : @"user,id=net0,restrict=on") mutableCopy];
        for (NSString *fwd in cfg[@"port_forwards"] ?: @[]) [net appendFormat:@",hostfwd=%@", fwd];
        // ADB for APK installs: loopback only, never reachable from the network.
        if (adb_port > 0) [net appendFormat:@",hostfwd=tcp:127.0.0.1:%d-:5555", adb_port];
        [a addObjectsFromArray:@[@"-netdev", net, @"-device", @"virtio-net-pci,netdev=net0,romfile="]];
    }
    if ([cfg[@"audio"] boolValue]) {
        // "sound_device": virtio (default) | ac97 | hda — match what the guest kernel drives.
        NSString *snd = cfg[@"sound_device"] ?: @"virtio";
        // The app plays 48 kHz stereo, so have QEMU mix to exactly that (its default is
        // 44.1 kHz: audio played ~9% fast and kept running dry). A 5 ms timer delivers
        // smaller, steadier chunks than the 10 ms default.
        [a addObjectsFromArray:@[@"-audiodev",
            @"ios,id=snd0,timer-period=5000,out.frequency=48000,out.channels=2,out.fixed-settings=on"]];
        if ([snd isEqualToString:@"ac97"])
            [a addObjectsFromArray:@[@"-device", @"AC97,audiodev=snd0,fixed-volume=on"]];
        else if ([snd isEqualToString:@"hda"])
            [a addObjectsFromArray:@[@"-device", @"intel-hda", @"-device", @"hda-output,audiodev=snd0"]];
        else
            [a addObjectsFromArray:@[@"-device", @"virtio-sound-pci,audiodev=snd0,streams=1"]];
    }
    // UEFI boot (edk2): read-only code + writable NVRAM vars, both 64 MiB pflash images.
    if (cfg[@"efi_code"]) {
        [a addObjectsFromArray:@[@"-drive", fmt(@"if=pflash,unit=0,format=raw,readonly=on,file=%@", cfg[@"efi_code"])]];
        if (cfg[@"efi_vars"]) {
            // virt's flash banks are exactly 64 MiB. UTM ships a short vars file
            // (the store lives at the start), so zero-extend it in place.
            struct stat st;
            const char *vp = [cfg[@"efi_vars"] fileSystemRepresentation];
            if (stat(vp, &st) == 0 && st.st_size < (64 << 20)) truncate(vp, 64 << 20);
            [a addObjectsFromArray:@[@"-drive", fmt(@"if=pflash,unit=1,format=raw,file=%@", cfg[@"efi_vars"])]];
        }
    }
    if (cfg[@"bios"])   [a addObjectsFromArray:@[@"-bios", cfg[@"bios"]]];
    if (cfg[@"kernel"]) [a addObjectsFromArray:@[@"-kernel", cfg[@"kernel"]]];
    if (cfg[@"initrd"]) [a addObjectsFromArray:@[@"-initrd", cfg[@"initrd"]]];
    if (cfg[@"dtb"])    [a addObjectsFromArray:@[@"-dtb", cfg[@"dtb"]]];
    if (cfg[@"kernel"]) [a addObjectsFromArray:@[@"-append", cfg[@"append"] ?: @"console=ttyAMA0 earlycon"]];
    // Disks: "disk" (single) and/or "disks" (ordered list; boot order = list order).
    NSMutableArray *disks = [NSMutableArray array];
    if (cfg[@"disk"]) [disks addObject:cfg[@"disk"]];
    for (id d in cfg[@"disks"] ?: @[]) if ([d isKindOfClass:NSString.class]) [disks addObject:d];
    [disks enumerateObjectsUsingBlock:^(NSString *d, NSUInteger i, BOOL *stop) {
        // threads AIO (no io_uring on iOS); unmap keeps qcow2 files small.
        [a addObjectsFromArray:@[
            @"-drive", fmt(@"if=none,id=hd%lu,file=%@,format=raw,cache=writeback,aio=threads,discard=unmap,detect-zeroes=unmap",
                           (unsigned long)i, d),
            @"-device", fmt(@"virtio-blk-pci,drive=hd%lu,bootindex=%lu", (unsigned long)i, (unsigned long)i)]];
    }];
    if (cfg[@"restore_from"]) [a addObjectsFromArray:@[@"-incoming", fmt(@"file:%@", cfg[@"restore_from"])]];
    // Guest screen density for the iTux images: their GRUB reads the SMBIOS
    // type 1 SKU string and passes it on as androidboot.lcd_density.
    // Read by the iTux images' GRUB: SKU = screen dpi, family = options.
    if ([cfg[@"lcd_density"] intValue] > 0 || adb_port > 0) {
        NSMutableString *smbios = [@"type=1" mutableCopy];
        if ([cfg[@"lcd_density"] intValue] > 0) [smbios appendFormat:@",sku=%d", [cfg[@"lcd_density"] intValue]];
        if (adb_port > 0) [smbios appendString:@",family=adb=1"];
        [a addObjectsFromArray:@[@"-smbios", smbios]];
    }
    // systemd credentials (first-boot settings for an unmodified image).
    NSDictionary *creds = cfg[@"credentials"];
    if ([creds isKindOfClass:NSDictionary.class])
        for (NSString *name in [creds.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSData *v = [[creds[name] description] dataUsingEncoding:NSUTF8StringEncoding];
            [a addObjectsFromArray:@[@"-smbios", fmt(@"type=11,value=io.systemd.credential.binary:%@=%@", name,
                                                     [v base64EncodedStringWithOptions:0])]];
        }
    for (id x in cfg[@"extra_args"] ?: @[]) if ([x isKindOfClass:NSString.class]) [a addObject:x];
    return a;
}

static const char *start_error;
const char *ituxvm_error(void) { return start_error ?: ""; }

int ituxvm_vm_create(const char *config_json) {
    // ANGLE backend. With nothing set, WebKit's ANGLE uses its OpenGL backend:
    // Apple's EAGL OpenGL ES driver on iOS, CGL on macOS. That is what renders
    // Android correctly today. "angle_backend": "metal" selects ANGLE's Metal
    // backend (UTM's default, ANGLE_DEFAULT_PLATFORM=metal), which enables
    // GPU-side frame sync (EGL_ANGLE_metal_shared_event_sync), but Android's
    // virgl-rendered GL content currently comes out black there (the CPU-
    // uploaded boot console is fine). Opt-in until that is fixed.
    {
        NSData *d = [NSData dataWithBytes:config_json length:strlen(config_json)];
        NSDictionary *c = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        NSString *backend = [c isKindOfClass:NSDictionary.class] ? c[@"angle_backend"] : nil;
        if ([backend isKindOfClass:NSString.class] && backend.length)
            setenv("ANGLE_DEFAULT_PLATFORM", backend.UTF8String, 1);
    }
    if (vm.created) return -1;
    if ((start_error = load_qemu()) || (start_error = give_code_buffer())) return -1;
    NSData *d = [NSData dataWithBytes:config_json length:strlen(config_json)];
    NSDictionary *cfg = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![cfg isKindOfClass:NSDictionary.class]) return -1;
    vm.argv = build_argv(cfg);
    vm.cmdline = strdup([[vm.argv componentsJoinedByString:@" "] UTF8String]);
    ELOG("VM created: %{public}s", vm.cmdline);
    for (int i = 0; i < 10; i++) vm.tracking[i] = -1;
    vm.created = true;
    vm.state = ITUXVM_STOPPED;
    return 0;
}

static void on_frame(void *surface, int w, int h, uint64_t seq, void *ctx) {
    if (atomic_fetch_add(&vm.frames, 1) == 0) ELOG("first guest frame %dx%d", w, h);
    if (vm.cb.frame) vm.cb.frame((IOSurfaceRef)surface, w, h, seq, vm.cb.ctx);
}

/* Single-producer (QEMU audio timer) / single-consumer (CoreAudio render)
 * ring of interleaved stereo s16 frames. ~0.68 s at 48 kHz. */
#define RING_FRAMES 32768
static int16_t ring[RING_FRAMES * 2];
static _Atomic uint64_t ring_w, ring_r;
static _Atomic int ring_rate;

static void on_audio(const int16_t *frames, int n, int rate, int ch, void *ctx) {
    atomic_store_explicit(&ring_rate, rate, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&ring_w, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&ring_r, memory_order_acquire);
    for (int i = 0; i < n; i++) {
        if (w - r >= RING_FRAMES) break;           /* full: drop newest */
        int16_t L = frames[i * ch], R = ch > 1 ? frames[i * ch + 1] : L;
        ring[(w % RING_FRAMES) * 2] = L;
        ring[(w % RING_FRAMES) * 2 + 1] = R;
        w++;
    }
    atomic_store_explicit(&ring_w, w, memory_order_release);
    if (vm.cb.audio) vm.cb.audio(frames, n, rate, ch, vm.cb.ctx);
}

int ituxvm_audio_read(float *left, float *right, int frames) {
    uint64_t r = atomic_load_explicit(&ring_r, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&ring_w, memory_order_acquire);
    int avail = (int)MIN((uint64_t)frames, w - r);
    for (int i = 0; i < avail; i++, r++) {
        left[i]  = ring[(r % RING_FRAMES) * 2] / 32768.0f;
        right[i] = ring[(r % RING_FRAMES) * 2 + 1] / 32768.0f;
    }
    for (int i = avail; i < frames; i++) left[i] = right[i] = 0;
    atomic_store_explicit(&ring_r, r, memory_order_release);
    return avail;
}

int ituxvm_audio_sample_rate(void) { return atomic_load_explicit(&ring_rate, memory_order_relaxed); }

/* ---- frame sync: MTLSharedEvent signalled with each frame's seq ---- */
static id<MTLSharedEvent> sync_event;

static void sync_cpu_signal(void *ev, uint64_t value) {
    ((__bridge id<MTLSharedEvent>)ev).signaledValue = value;
}

void *ituxvm_display_sync_event(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (getenv("ITUXVM_NO_GPU_SYNC")) return;     /* test override: no event at all */
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        sync_event = [dev newSharedEvent];
        if (sync_event) ELOG("frame sync: MTLSharedEvent on %{public}s", dev.name.UTF8String);
    });
    return (__bridge void *)sync_event;
}

static void *qemu_thread(void *unused) {
    int argc = (int)vm.argv.count;
    char **argv = calloc(argc + 1, sizeof(char *));
    for (int i = 0; i < argc; i++) argv[i] = strdup(vm.argv[i].UTF8String);
    qemu_ios_display_set_callback(on_frame, NULL);
    // NULL with ITUXVM_NO_GPU_SYNC (test override): QEMU then uses glFinish per
    // frame and the host never waits on the event.
    if (ituxvm_display_sync_event())
        qemu_ios_display_set_sync_event(ituxvm_display_sync_event(), sync_cpu_signal);
    qemu_ios_audio_set_callback(on_audio, NULL);
    vm.state = ITUXVM_RUNNING;
    ELOG("QEMU thread started (%d args)", argc);
    int status = qemu_ios_main(argc, argv);   /* blocks until the guest powers off */
    ELOG("QEMU exited with status %d", status);
    vm.qemu_done = true;
    vm.state = status == 0 ? ITUXVM_STOPPED : ITUXVM_ERROR;
    if (vm.cb.on_exit) vm.cb.on_exit(status, vm.cb.ctx);
    return NULL;
}

static void *console_thread(void *unused) {
    while (!vm.qemu_done) {
        if (vm.state == ITUXVM_RUNNING || vm.state == ITUXVM_PAUSED) {
            char *s = qemu_ios_console_read(CONSOLE_ID, 65536);
            if (s) {
                size_t n = strlen(s);
                if (n && vm.cb.console) vm.cb.console(s, (int)n, vm.cb.ctx);
                qemu_ios_free(s);
            }
        }
        usleep(16000);
    }
    return NULL;
}

/* Memory watchdog: iOS closes the app when it runs out of memory, and memory
 * warnings can arrive too late. Twice a second, if iOS has less than ~320 MB
 * left for the app, shrink the guest by 256 MB through virtio-balloon (Android
 * frees memory: caches first, then lmkd closes background apps). Grow it back
 * 256 MB at a time once there is plenty again. */
#define GUEST_MIN_MB 768
static void *memory_thread(void *unused) {
#if TARGET_OS_IPHONE
    double last_shrink = 0;
    while (!vm.qemu_done) {
        usleep(500000);
        if (vm.state != ITUXVM_RUNNING) continue;
        long avail = (long)(os_proc_available_memory() >> 20);
        long current = vm.balloon_mb ? vm.balloon_mb : vm.ram_mb;
        double now = CFAbsoluteTimeGetCurrent();
        long target = current;
        if (avail < 320 && current > GUEST_MIN_MB && now - last_shrink > 1.5) {
            target = MAX(GUEST_MIN_MB, current - 256);
            last_shrink = now;
        } else if (avail > 1024 && vm.balloon_mb && vm.balloon_mb < vm.ram_mb && now - last_shrink > 30) {
            target = MIN(vm.ram_mb, current + 256);
            last_shrink = now - 20;     /* next step up in >= 10 s */
        }
        if (target != current && qemu_ios_balloon_target_mb(target) == 0) {
            ELOG("memory watchdog: %ld MB left for the app, guest %ld -> %ld MB",
                 avail, current, target);
            vm.balloon_mb = target == vm.ram_mb ? 0 : target;
        }
    }
#endif
    return NULL;
}

static int spawn(void *(*fn)(void *), size_t stack, qos_class_t qos) {
    pthread_attr_t attr; pthread_t t;
    pthread_attr_init(&attr);
    pthread_attr_set_qos_class_np(&attr, qos, 0);
    pthread_attr_setstacksize(&attr, stack);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    int r = pthread_create(&t, &attr, fn, NULL);
    pthread_attr_destroy(&attr);
    return r;
}

int ituxvm_vm_start(int vm_id, const ituxvm_callbacks_t *callbacks) {
    if (vm_id != 0 || !vm.created || vm.state != ITUXVM_STOPPED || vm.qemu_done) return -1;
    if (callbacks) vm.cb = *callbacks;
    vm.state = ITUXVM_STARTING;
    // QEMU (main loop + vCPUs, which inherit it) at user-interactive QoS, as UTM
    // does: at default QoS iOS demotes it whenever the UI is idle or the device is hot.
    if (spawn(qemu_thread, 8 << 20, QOS_CLASS_USER_INTERACTIVE) != 0) { vm.state = ITUXVM_ERROR; return -1; }
    spawn(console_thread, 512 << 10, QOS_CLASS_UTILITY);
    spawn(memory_thread, 256 << 10, QOS_CLASS_UTILITY);
    return 0;
}

int ituxvm_vm_pause(int vm_id)  { if (vm.state != ITUXVM_RUNNING) return -1; qemu_ios_pause();  vm.state = ITUXVM_PAUSED;  return 0; }
int ituxvm_vm_resume(int vm_id) { if (vm.state != ITUXVM_PAUSED)  return -1; qemu_ios_resume(); vm.state = ITUXVM_RUNNING; return 0; }
int ituxvm_vm_stop(int vm_id)   { if (vm.state != ITUXVM_RUNNING && vm.state != ITUXVM_PAUSED) return -1; qemu_ios_request_shutdown(); return 0; }
ituxvm_state_t ituxvm_vm_get_state(int vm_id) { return vm.state; }
long ituxvm_vm_guest_ram_mb(int vm_id) { return vm.balloon_mb ? vm.balloon_mb : vm.ram_mb; }

static uint64_t phys_footprint(void) {
    task_vm_info_data_t info; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) == KERN_SUCCESS
        ? info.phys_footprint : 0;
}

long ituxvm_process_memory_limit_mb(void) {
#if TARGET_OS_IPHONE
    return (long)((os_proc_available_memory() + phys_footprint()) >> 20);
#else
    return 0;
#endif
}

/* Memory warning: shrink the guest 512 MB via virtio-balloon (not below 768 MB).
 * The guest hands pages back and QEMU releases them to iOS. */
long ituxvm_vm_relieve_memory_pressure(int vm_id) {
    if (vm.state != ITUXVM_RUNNING && vm.state != ITUXVM_PAUSED) return -1;
    long current = vm.balloon_mb ? vm.balloon_mb : vm.ram_mb;
    long target = current - 512;
    if (target < GUEST_MIN_MB) target = GUEST_MIN_MB;
    if (target >= current) return current;
    int r = qemu_ios_balloon_target_mb(target);
    ELOG("memory warning: balloon %ld -> %ld MB: %{public}s (footprint %llu MB, available %llu MB)",
         current, target, r == 0 ? "requested" : "no balloon / VM not ready",
         phys_footprint() >> 20,
#if TARGET_OS_IPHONE
         (unsigned long long)(os_proc_available_memory() >> 20)
#else
         0ULL
#endif
         );
    if (r == 0) vm.balloon_mb = target;
    return r == 0 ? target : -1;
}
const char *ituxvm_vm_command_line(int vm_id) { return vm.cmdline ?: ""; }

int ituxvm_vm_save_snapshot(int vm_id, const char *path, char *err, int err_len) {
    if (vm.state != ITUXVM_RUNNING && vm.state != ITUXVM_PAUSED) return -1;
    ituxvm_state_t prev = vm.state;
    vm.state = ITUXVM_SAVING;
    int r = qemu_ios_save_state(path, err, err_len);
    vm.state = (r == 0) ? ITUXVM_PAUSED : prev;
    return r;
}

/* The guest UART (PL011) often accepts only one byte at a time, so input is
 * queued and drip-fed on a serial queue. Gives up if the guest stops reading. */
int ituxvm_vm_console_send(int vm_id, const char *bytes, int len) {
    if (vm.state != ITUXVM_RUNNING || len <= 0) return -1;
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("itux.console.input", DISPATCH_QUEUE_SERIAL); });
    NSData *data = [NSData dataWithBytes:bytes length:len];
    dispatch_async(q, ^{
        const uint8_t *p = data.bytes;
        size_t left = data.length;
        int idle_ms = 0;
        while (left > 0 && !vm.qemu_done && idle_ms < 2000) {
            int n = qemu_ios_console_write(CONSOLE_ID, p, (int)MIN(left, 4096));
            if (n < 0) break;
            if (n == 0) { usleep(1000); idle_ms++; continue; }
            p += n; left -= n; idle_ms = 0;
        }
    });
    return len;
}

/* ------------------------------------------------------------------- input */

void ituxvm_vm_send_touch(int vm_id, int slot, int x, int y, int pressure, int action) {
    if (vm.state != ITUXVM_RUNNING || slot < 0 || slot >= 10) return;
    if (action == ITUXVM_TOUCH_DOWN) vm.tracking[slot] = vm.next_tracking_id++ & 0xffff;
    int tid = vm.tracking[slot];
    if (tid < 0) return;
    x = MAX(0, MIN(x, vm.disp_w - 1));
    y = MAX(0, MIN(y, vm.disp_h - 1));
    qemu_ios_send_touch(slot, tid, x, y, vm.disp_w, vm.disp_h, action);
    if (action == ITUXVM_TOUCH_UP || action == ITUXVM_TOUCH_CANCEL) vm.tracking[slot] = -1;
}

void ituxvm_vm_send_key(int vm_id, int keycode, int down) {
    if (vm.state != ITUXVM_RUNNING) return;
    qemu_ios_send_key(keycode, down);
}

/* -------------------------------------------------------------------- perf */

static double now_s(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static double cpu_s(void) {
    struct rusage ru; getrusage(RUSAGE_SELF, &ru);
    return ru.ru_utime.tv_sec + ru.ru_utime.tv_usec / 1e6 + ru.ru_stime.tv_sec + ru.ru_stime.tv_usec / 1e6;
}

ituxvm_perf_stats_t ituxvm_vm_get_perf_stats(int vm_id) {
    ituxvm_perf_stats_t st = {0};
    double t = now_s(), c = cpu_s();
    uint64_t f = atomic_load(&vm.frames);
    static double last_cpu_pct;
    if (vm.last_wall > 0 && t - vm.last_wall >= 0.25) {
        vm.fps = (f - vm.last_frames) / (t - vm.last_wall);
        last_cpu_pct = 100.0 * (c - vm.last_cpu) / (t - vm.last_wall);
        vm.last_wall = t; vm.last_cpu = c; vm.last_frames = f;
    } else if (vm.last_wall == 0) {
        vm.last_wall = t; vm.last_cpu = c; vm.last_frames = f;
    }
    st.fps = vm.fps;
    st.cpu_percent = last_cpu_pct;
    task_vm_info_data_t info; mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) == KERN_SUCCESS)
        st.ram_used_bytes = info.phys_footprint;
    return st;
}
