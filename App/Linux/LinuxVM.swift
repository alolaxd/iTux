// SPDX-License-Identifier: GPL-2.0-or-later
import CoreGraphics
import Foundation
import IOSurface
import SwiftUI

/// Newest frame from the VM, handed to the render thread.
final class FrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var surface: IOSurfaceRef?
    private var width = 0, height = 0
    private var seq: UInt64 = 0

    func publish(_ s: IOSurfaceRef, width: Int, height: Int, seq: UInt64) {
        lock.lock(); defer { lock.unlock() }
        surface = s
        self.width = width; self.height = height; self.seq = seq
    }
    func latest() -> (IOSurfaceRef, UInt64)? {
        lock.lock(); defer { lock.unlock() }
        guard let surface else { return nil }
        return (surface, seq)
    }
    var size: (Int, Int) { lock.lock(); defer { lock.unlock() }; return (width, height) }
}

/// The Fedora VM. QEMU can run once per launch.
final class LinuxVM: NSObject, ObservableObject, URLSessionDownloadDelegate {
    enum State: Equatable { case noImage, downloading, checking, unpacking, ready, running, stopped }
    static let shared = LinuxVM()

    @Published private(set) var state = State.noImage
    @Published private(set) var progress = 0.0
    @Published private(set) var error: String?
    @Published private(set) var console = ""
    @Published private(set) var stats = ""
    @Published private(set) var boot = BootStatus()
    /// The screen size Fedora was started with: touches are sent in these coordinates.
    private(set) var displaySize = (1280, 720)
    let frames = FrameStore()

    private static let files = FileManager.default
    static let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static let folder = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("fedora")
    private let disk = folder.appendingPathComponent("disk.raw")
    private let vars = folder.appendingPathComponent("vars.fd")
    private let archive = folder.appendingPathComponent("image.xz")
    let logURL = documents.appendingPathComponent("fedora-log.txt")
    private let tracker = BootTracker()
    private let audio = AudioBridge()
    private var id: Int32 = -1
    private var task: URLSessionDownloadTask?
    private var resume: Data?
    private var log: FileHandle?
    private var started = Date()
    private var timer: Timer?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    private override init() {
        super.init()
        var folder = Self.folder
        try? Self.files.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        state = Self.files.fileExists(atPath: disk.path) ? .ready : .noImage
    }

    // MARK: image

    /// A .raw.xz that was put into iTux's folder with Files or Finder.
    var importable: URL? {
        (try? Self.files.contentsOfDirectory(at: Self.documents, includingPropertiesForKeys: nil))?
            .first { $0.lastPathComponent.hasSuffix(".raw.xz") }
    }

    func download() {
        guard state == .noImage else { return }
        error = nil; progress = 0; state = .downloading
        task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: FedoraImage.url)
        resume = nil
        task?.resume()
    }

    func cancel() {
        task?.cancel(byProducingResumeData: { data in DispatchQueue.main.async { self.resume = data } })
    }

    func importImage() {
        guard state == .noImage, let url = importable else { return }
        prepare(url, verify: false, delete: false)
    }

    /// The disk file's size, and how much of it Fedora has written (it is sparse).
    var diskSize: UInt64 { (try? Self.files.attributesOfItem(atPath: disk.path)[.size] as? UInt64) ?? 0 }
    var diskUsed: UInt64 {
        UInt64((try? disk.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
    }

    func deleteDisk() {
        guard state == .ready || state == .stopped else { return }
        try? Self.files.removeItem(at: disk)
        try? Self.files.removeItem(at: vars)
        state = .noImage
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten done: Int64, totalBytesExpectedToWrite total: Int64) {
        let value = total > 0 ? Double(done) / Double(total) : 0
        DispatchQueue.main.async { if value - self.progress > 0.002 || value < self.progress { self.progress = value } }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            guard code == 200 || code == 206 else { throw FedoraImage.Failure.http(code) }
            try? Self.files.removeItem(at: archive)
            try Self.files.moveItem(at: location, to: archive)
            DispatchQueue.main.async { self.prepare(self.archive, verify: true, delete: true) }
        } catch { fail(error.localizedDescription) }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        DispatchQueue.main.async { self.resume = data ?? self.resume }
        fail((error as NSError).code == NSURLErrorCancelled ? nil : error.localizedDescription)
    }

    private func fail(_ message: String?) {
        DispatchQueue.main.async { self.error = message; self.state = .noImage }
    }

    private func prepare(_ source: URL, verify: Bool, delete: Bool) {
        error = nil; progress = 0; state = verify ? .checking : .unpacking
        let disk = disk, vars = vars
        DispatchQueue.global(qos: .userInitiated).async {
            defer { if delete { try? Self.files.removeItem(at: source) } }
            do {
                if verify {
                    guard try FedoraImage.checksum(of: source) == FedoraImage.sha256 else { throw FedoraImage.Failure.checksum }
                    DispatchQueue.main.async { self.state = .unpacking }
                }
                try? Self.files.removeItem(at: vars)
                try FedoraImage.unpack(source, to: disk) { value in
                    DispatchQueue.main.async { if value - self.progress > 0.005 { self.progress = value } }
                }
                DispatchQueue.main.async { self.state = .ready }
            } catch { self.fail(error.localizedDescription) }
        }
    }

    // MARK: VM

    func start() {
        guard state == .ready else { return }
        error = nil
        guard let firmware = Bundle.main.path(forResource: "edk2-aarch64-code", ofType: "fd"),
              let text = Bundle.main.url(forResource: "credentials", withExtension: "json"),
              let data = try? Data(contentsOf: text),
              let credentials = try? JSONSerialization.jsonObject(with: data) else {
            error = "The app is missing its VM files."
            return
        }
        if !Self.files.fileExists(atPath: vars.path) { Self.files.createFile(atPath: vars.path, contents: nil) }
        let settings = VMSettings.shared
        // A bigger disk only needs a bigger (sparse) file: Fedora grows into it on boot.
        if diskSize < UInt64(settings.diskGB) << 30 { _ = truncate(disk.path, off_t(UInt64(settings.diskGB) << 30)) }
        let memory = ProcessInfo.processInfo.physicalMemory >> 20
        let (width, height) = settings.display.size
        displaySize = (width, height)
        var config: [String: Any] = [
            "efi_code": firmware, "efi_vars": vars.path, "disk": disk.path,
            "ram_mb": settings.memoryMB, "ram_reserve_mb": 900, "cpus": settings.cores,
            "gpu": "virgl", "display_width": width, "display_height": height,
            "network": true, "touch_device": "pointer", "credentials": credentials,
        ]
        if settings.sound { config["audio"] = true; config["sound_device"] = "virtio" }
        if !settings.arguments.isEmpty { config["extra_args"] = settings.arguments }
        guard let json = try? JSONSerialization.data(withJSONObject: config) else { return }
        id = ituxvm_vm_create(String(decoding: json, as: UTF8.self))
        guard id >= 0 else { error = String(cString: ituxvm_error()); return }

        Self.files.createFile(atPath: logURL.path, contents: nil)
        log = try? FileHandle(forWritingTo: logURL)
        record("build \(Bundle.main.infoDictionary?["iTuxBuild"] as? String ?? "?"), memory \(memory) MB, "
               + "available \(os_proc_available_memory() >> 20) MB, guest \(ituxvm_vm_guest_ram_mb(id)) MB, \(config["cpus"] ?? 0) CPUs\n")
        var calls = ituxvm_callbacks_t()
        calls.ctx = Unmanaged.passUnretained(self).toOpaque()
        calls.console = { bytes, count, ctx in
            guard let bytes, let ctx else { return }
            Unmanaged<LinuxVM>.fromOpaque(ctx).takeUnretainedValue().record(String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(count)), as: UTF8.self))
        }
        calls.on_exit = { status, ctx in
            guard let ctx else { return }
            let vm = Unmanaged<LinuxVM>.fromOpaque(ctx).takeUnretainedValue()
            vm.record("\nVM exited with \(status)\n")
            DispatchQueue.main.async {
                vm.audio.stop()
                vm.state = .stopped
                vm.error = status == 0 ? nil : "The VM stopped with code \(status)."
            }
        }
        calls.frame = { surface, w, h, seq, ctx in
            guard let surface, let ctx else { return }
            Unmanaged<LinuxVM>.fromOpaque(ctx).takeUnretainedValue()
                .frames.publish(surface, width: Int(w), height: Int(h), seq: seq)
        }
        started = Date()
        guard ituxvm_vm_start(id, &calls) == 0 else { error = "The VM did not start."; return }
        itux_crashlog_stage("fedora")
        if settings.sound { audio.start() }
        state = .running
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    }

    func shutDown() { _ = ituxvm_vm_stop(id) }
    func key(_ code: Int, down: Bool) { ituxvm_vm_send_key(id, Int32(code), down ? 1 : 0) }
    func touch(x: Int, y: Int, action: Int32) { ituxvm_vm_send_touch(id, 0, Int32(x), Int32(y), 1, action) }

    private var ticks = 0
    private func tick() {
        guard state == .running else { timer?.invalidate(); return }
        let s = ituxvm_vm_get_perf_stats(id)
        stats = String(format: "%.0f FPS, CPU %.0f%%, %llu MB, %d MB left", s.fps, s.cpu_percent, s.ram_used_bytes >> 20, Int(os_proc_available_memory() >> 20))
        ticks += 1
        if ticks % 10 == 0 { record("\n[iTux \(Int(Date().timeIntervalSince(started))) s: \(stats)]\n") }
    }

    private func record(_ text: String) {
        DispatchQueue.main.async {
            try? self.log?.write(contentsOf: Data(text.utf8))
            let plain = text.replacingOccurrences(of: "\u{1b}\\][^\u{7}\u{1b}]*(\u{7}|\u{1b}\\\\)|\u{1b}[\\[(][0-9;?!]*[a-zA-Z]|\r", with: "", options: .regularExpression)
            self.console = String((self.console + plain).suffix(20_000))
            if let status = self.tracker.feed(plain) { self.boot = status }
        }
    }
}
