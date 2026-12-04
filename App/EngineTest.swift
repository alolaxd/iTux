// SPDX-License-Identifier: GPL-2.0-or-later
import Metal
import SwiftUI

/// Runs the engine tests one stage at a time. Nothing runs until a stage is started.
final class EngineTest: ObservableObject {
    enum Stage: String, CaseIterable, Identifiable {
        case fex, ios, wine, graphics
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fex: return "1. FEX"
            case .ios: return "2. iOS checks"
            case .wine: return "3. Wine"
            case .graphics: return "4. Graphics"
            }
        }
    }
    static let shared = EngineTest()

    @Published private(set) var running: Stage?
    @Published private(set) var results: [Stage: Bool] = [:]
    @Published private(set) var log = ""
    @Published private(set) var jit = false
    /// Where a running game draws.
    let screen = GameLayerView(frame: .zero)
    private static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private let logURL = documents.appendingPathComponent("engine-test.txt")

    private static var layer: Unmanaged<CALayer>?

    private init() {
        itux_layer_for_window = { _ in
            guard let layer = EngineTest.layer else { return nil }
            return layer.toOpaque()
        }
        let files = FileManager.default
        let crash = Self.documents.appendingPathComponent("last-run.txt")
        let old = Self.documents.appendingPathComponent("engine-test-previous.txt")
        let last = (try? String(contentsOf: crash, encoding: .utf8)) ?? ""
        if files.fileExists(atPath: logURL.path) {
            try? files.removeItem(at: old)
            try? files.moveItem(at: logURL, to: old)
        }
        itux_crashlog_start(crash.path)
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        append("build \(Bundle.main.infoDictionary?["iTuxBuild"] as? String ?? "?")\n")
        append("\(model), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion), "
               + "\(ProcessInfo.processInfo.physicalMemory >> 20) MB, available \(os_proc_available_memory() >> 20) MB\n")
        if let gpu = MTLCreateSystemDefaultDevice() {
            let family = [MTLGPUFamily.apple9, .apple8, .apple7, .apple6].first { gpu.supportsFamily($0) }
            let bc = if #available(iOS 16.4, *) { gpu.supportsBCTextureCompression ? "yes" : "NO" } else { "unknown" }
            append("GPU \(gpu.name), Apple family \(family.map { String($0.rawValue - 1000) } ?? "older"), BC textures \(bc)\n")
        }
        append(last.isEmpty ? "no earlier run recorded\n" : "last run:\n\(last)\n")
    }

    func refresh() {
        let seen = itux_jit_debugger_seen()
        if seen != jit { jit = seen }
    }

    func start(_ stage: Stage) {
        guard running == nil else { return }
        running = stage
        if stage == .graphics { Self.layer = Unmanaged.passUnretained(screen.layer) }
        itux_crashlog_stage(stage.rawValue)
        append("-- \(stage.rawValue)\n")
        let thread = Thread {
            let ok = Self.run(stage)
            itux_crashlog_stage("idle")
            EngineTest.shared.append("\(stage.rawValue) \(ok ? "PASS" : "FAIL")\n")
            DispatchQueue.main.async {
                EngineTest.shared.results[stage] = ok
                EngineTest.shared.running = nil
            }
        }
        thread.stackSize = 64 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private static func run(_ stage: Stage) -> Bool {
        let out: @convention(c) (UnsafePointer<CChar>?) -> Void = { text in
            guard let text else { return }
            EngineTest.shared.append(String(cString: text))
        }
        var message = [CChar](repeating: 0, count: 300)
        let bad = itux_wine_create_pool(Bundle.main.bundlePath + "/wine-root", 96 << 20, &message, 300)
        EngineTest.shared.append("pool: \(String(cString: message))\n")
        if bad != 0 { return false }
        switch stage {
        case .fex:
            guard let elf = Bundle.main.path(forResource: "kernels", ofType: "elf") else {
                EngineTest.shared.append("kernels.elf is missing from the app\n")
                return false
            }
            return itux_fex_test(elf, "1", out) == 0
        case .ios:
            EngineTest.shared.append(Self.entitlements())
            return itux_ios_probe(out, itux_wine_probe_image(), itux_wine_ran()) == 0
        case .wine:
            let bundle = Bundle.main.bundlePath
            let prefix = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
            return itux_wine_test(bundle + "/Frameworks", bundle + "/wine-root", bundle + "/wintest.exe",
                                  prefix.appendingPathComponent("windows").path, out) == 0
        case .graphics:
            let bundle = Bundle.main.bundlePath
            let prefix = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
            return itux_gfx_test(bundle + "/Frameworks", bundle + "/wine-root", bundle + "/gfxtest.exe",
                                 prefix.appendingPathComponent("windows").path, 1200, 1280, 720, out) == 0
        }
    }

    /// Which memory entitlements the sideloading tool kept. Reads only the two names.
    private static func entitlements() -> String {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path) else { return "ios note: no provisioning profile found\n" }
        let names = ["extended-virtual-addressing", "increased-memory-limit"]
        let found = names.map { "\($0) \(data.range(of: Data($0.utf8)) != nil ? "yes" : "NO")" }
        return "ios note: profile allows \(found.joined(separator: ", "))\n"
    }

    private func append(_ text: String) {
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: logURL)
        }
        DispatchQueue.main.async { self.log += text }
    }
}

/// A view whose layer is the Metal layer DXMT draws into.
final class GameLayerView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
}

struct GameScreen: UIViewRepresentable {
    func makeUIView(context: Context) -> GameLayerView { EngineTest.shared.screen }
    func updateUIView(_ view: GameLayerView, context: Context) {}
}

struct EngineTestView: View {
    @ObservedObject private var test = EngineTest.shared
    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 16) {
                status
                if test.running == .graphics {
                    GameScreen().aspectRatio(16 / 9, contentMode: .fit)
                }
                ScrollView([.vertical, .horizontal]) {
                    Text(test.log)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .navigationTitle("iTux Engine Test")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onReceive(poll) { _ in test.refresh() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }

    @ViewBuilder private var status: some View {
        if !test.jit {
            HStack {
                Text("JIT is off. Enable it for iTux in StikDebug.")
                Spacer()
                Button("Enable JIT", action: enableJIT).buttonStyle(.bordered)
            }
        }
        ForEach(EngineTest.Stage.allCases) { stage in
            HStack {
                Text(stage.title)
                Spacer()
                if test.running == stage { ProgressView() }
                else if let ok = test.results[stage] { Image(systemName: ok ? "checkmark.circle" : "xmark.circle") }
                Button("Run") { test.start(stage) }
                    .buttonStyle(.bordered)
                    .disabled(test.running != nil || !test.jit)
            }
        }
    }

}

extension View {
    func enableJIT() {
        var link = URLComponents()
        link.scheme = "stikdebug"
        link.host = "enable-jit"
        link.queryItems = [
            URLQueryItem(name: "bundle-id", value: Bundle.main.bundleIdentifier),
            URLQueryItem(name: "pid", value: String(getpid())),
        ]
        if let url = link.url { UIApplication.shared.open(url) }
    }
}
