/*
 * iTuxEngine — public C API exposed to Swift.
 *
 * Drives QEMU.framework in-process. Graphics path when "gpu" is "virgl":
 *   guest GLES (Mesa virgl) → virtio-gpu → virglrenderer → libepoxy
 *     → ANGLE (GLES on Metal) → IOSurface → host MTKView
 */
#ifndef ITUX_VM_H
#define ITUX_VM_H

#include <stdint.h>
#include <stdbool.h>
#include <IOSurface/IOSurfaceRef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    ITUXVM_STOPPED = 0,
    ITUXVM_STARTING,
    ITUXVM_RUNNING,
    ITUXVM_PAUSED,
    ITUXVM_SAVING,
    ITUXVM_ERROR,
} ituxvm_state_t;

/* Why the last ituxvm_vm_create() failed. */
const char *ituxvm_error(void);

/* ---- callbacks (all invoked on engine threads, never the main thread) ---- */
typedef void (*ituxvm_console_callback)(const char *bytes, int len, void *ctx);
typedef void (*ituxvm_exit_callback)(int status, void *ctx);
/* New frame in `surface` (BGRA). Same surface until the resolution changes. */
typedef void (*ituxvm_frame_callback)(IOSurfaceRef surface, int width, int height,
                                    uint64_t seq, void *ctx);
/* Frame completion event: an id<MTLSharedEvent> on the system default Metal
 * device. Frame `seq` is safe to sample once its signaledValue >= seq (the
 * host's command buffer can wait for that on the GPU: encodeWaitForEvent). */
void *ituxvm_display_sync_event(void);

/* Interleaved native-endian s16 PCM. */
typedef void (*ituxvm_audio_callback)(const int16_t *samples, int frames,
                                    int sample_rate, int channels, void *ctx);

typedef struct {
    ituxvm_console_callback console;
    ituxvm_exit_callback on_exit;
    ituxvm_frame_callback frame;     /* optional */
    ituxvm_audio_callback audio;     /* optional */
    void *ctx;
} ituxvm_callbacks_t;

/*
 * Create the VM from a JSON config. Keys:
 *   "kernel", "initrd", "dtb", "append", "bios", "disk"   (paths / strings)
 *   "disks" (array of paths, boot order = array order)
 *   "efi_code", "efi_vars" (UEFI pflash: edk2 code read-only, NVRAM vars writable)
 *   "ram_mb" (default 1024), "cpus" (default 1)
 *   "ram_reserve_mb" (default 1536, 768-1536): memory kept for QEMU/GPU/UI; guest
 *     RAM is lowered at boot if ram_mb + this exceeds what iOS allows the app.
 *     A memory watchdog shrinks the guest (virtio-balloon) when iOS runs low.
 *   "lcd_density" (UEFI images from iTux: guest screen dpi via SMBIOS)
 *   "adb_port": forward 127.0.0.1:<port> to the guest's adbd (5555) and ask the
 *     iTux images to run adbd without authentication (SMBIOS family adb=1)
 *   "gpu": "virgl" (ANGLE/Metal 3D) | "2d" | "none" (default "none")
 *   "display_width", "display_height" (guest resolution, default 1080x1920)
 *   "network" (bool, default false) and "port_forwards" (["tcp::5555-:5555", ...])
 *   "audio" (bool, default false: guest sound → AVAudioEngine)
 *   "sound_device": "virtio" (default) | "ac97" | "hda"
 *   "touch_device": "multitouch" (default, virtio) | "tablet" (USB tablet + keyboard)
 *   "restore_from" (path written by ituxvm_vm_save_snapshot)
 *   "firmware_dir" (-L), "extra_args" (array of strings, appended verbatim)
 * This build uses TCG's native JIT backend; it cannot run without JIT.
 * Returns a VM id >= 0, or -1. Only one VM per process (QEMU limitation).
 */
int ituxvm_vm_create(const char *config_json);
int ituxvm_vm_start(int vm_id, const ituxvm_callbacks_t *callbacks);
int ituxvm_vm_pause(int vm_id);
int ituxvm_vm_resume(int vm_id);
int ituxvm_vm_stop(int vm_id);
ituxvm_state_t ituxvm_vm_get_state(int vm_id);
/* Guest RAM actually configured (may be lower than requested: see memory budget). */
long ituxvm_vm_guest_ram_mb(int vm_id);
/* Memory warning: shrink the guest by 512 MB through virtio-balloon (min 768 MB).
 * Returns the new target in MB, or -1. Frees host memory; the VM keeps running. */
long ituxvm_vm_relieve_memory_pressure(int vm_id);
/* What iOS lets this process use in total (available + current footprint), MB.
 * ~3.5 GB on 8 GB iPhones without increased-memory-limit, ~6 GB with it. */
long ituxvm_process_memory_limit_mb(void);

/* Save full VM state to `path` (pauses the guest). 0 on success. The device
 * set must be migratable: virgl ("gpu":"virgl") is not, so this fails there. */
int ituxvm_vm_save_snapshot(int vm_id, const char *path, char *err, int err_len);

/* ---- input --------------------------------------------------------------- */
enum { ITUXVM_TOUCH_DOWN = 0, ITUXVM_TOUCH_MOVE = 1, ITUXVM_TOUCH_UP = 2, ITUXVM_TOUCH_CANCEL = 3 };
/* x/y in guest display pixels; slot 0-9. */
void ituxvm_vm_send_touch(int vm_id, int slot, int x, int y, int pressure, int action);
/* Linux evdev keycode (KEY_*). */
void ituxvm_vm_send_key(int vm_id, int keycode, int down);
/* Bytes to the guest serial console. */
int ituxvm_vm_console_send(int vm_id, const char *bytes, int len);

/* ---- audio pull (for AVAudioSourceNode's render block; lock-free SPSC) ---- */
/* Fills `frames` stereo float frames into left/right; returns frames that were
 * real audio (the rest is zero-filled). Real-time safe. */
int ituxvm_audio_read(float *left, float *right, int frames);
int ituxvm_audio_sample_rate(void);   /* 0 until the guest opens a stream */

/* ---- info ---------------------------------------------------------------- */
typedef struct {
    double fps;                 /* guest frames delivered per second */
    double cpu_percent;         /* process CPU, 100 = one core */
    uint64_t ram_used_bytes;    /* process physical footprint */
    double thermal_pressure;    /* 0..1, filled in by the app */
} ituxvm_perf_stats_t;
ituxvm_perf_stats_t ituxvm_vm_get_perf_stats(int vm_id);

const char *ituxvm_vm_command_line(int vm_id);

#ifdef __cplusplus
}
#endif

#endif /* ITUX_VM_H */
