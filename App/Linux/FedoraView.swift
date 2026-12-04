// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

/// Root: the home screen, or Fedora full screen while it runs.
struct FedoraView: View {
    @ObservedObject private var vm = LinuxVM.shared
    @ObservedObject private var test = EngineTest.shared
    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if vm.state == .running { RunningView() } else { NavigationStack { HomeView() } }
        }
        .onReceive(poll) { _ in test.refresh() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }
}

// MARK: - Home

private struct HomeView: View {
    @ObservedObject private var vm = LinuxVM.shared
    @ObservedObject private var test = EngineTest.shared
    @ObservedObject private var settings = VMSettings.shared
    @State private var deleting = false

    var body: some View {
        List {
            Section { header; action }
            Section {
                LabeledContent("Memory", value: settings.memoryMB.memoryText)
                LabeledContent("Processors", value: "\(settings.cores) cores")
                LabeledContent("Storage", value: storageText)
                LabeledContent("Display", value: settings.display.label)
                NavigationLink("Settings") { SettingsView() }
            } header: { Text("Machine") }
            Section {
                NavigationLink("Boot log") { LogView() }
                ShareLink(item: vm.logURL) { Text("Share log") }
            } header: { Text("Help") }
            Section {
                NavigationLink("Engine tests") { EngineTestView() }
                if vm.state == .ready || vm.state == .stopped {
                    Button("Delete Fedora", role: .destructive) { deleting = true }
                }
            } header: { Text("Advanced") } footer: { Text(version).frame(maxWidth: .infinity).padding(.top, 12) }
        }
        .navigationTitle("iTux")
        .confirmationDialog("Delete Fedora and everything in it?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { vm.deleteDisk() }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image("Logo").resizable().frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Fedora 45").font(.title3.weight(.semibold))
                Text(statusText).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var action: some View {
        switch vm.state {
        case .noImage:
            VStack(alignment: .leading, spacing: 10) {
                Button { vm.download() } label: { Text("Download Fedora").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Text("723 MB from fedoraproject.org. The desktop installs itself on the first start.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let file = vm.importable {
                    Button("Use \(file.lastPathComponent) instead") { vm.importImage() }.font(.footnote)
                }
            }
            .padding(.vertical, 4)
        case .downloading:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: vm.progress)
                HStack {
                    Text("\(Int(vm.progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { vm.cancel() }
                }
                .font(.footnote)
            }
            .padding(.vertical, 4)
        case .checking, .unpacking:
            ProgressView(value: vm.state == .checking ? nil : vm.progress)
                .padding(.vertical, 6)
        case .ready:
            if test.jit {
                Button { vm.start() } label: { Text("Start").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Button { enableJIT() } label: { Text("Turn on JIT").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    Text("Fedora needs JIT. Turn it on for iTux in StikDebug.").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        case .stopped:
            Text("Fedora is off. Close iTux and open it again to start it.").font(.subheadline)
        case .running:
            EmptyView()
        }
        if let error = vm.error { Text(error).font(.footnote).foregroundStyle(.red) }
    }

    private var statusText: String {
        switch vm.state {
        case .noImage: return "Not downloaded"
        case .downloading: return "Downloading"
        case .checking: return "Checking the download"
        case .unpacking: return "Unpacking"
        case .ready: return "Ready"
        case .stopped: return "Off"
        case .running: return "Running"
        }
    }

    private var storageText: String {
        let size = "\(settings.diskGB) GB"
        guard vm.state != .noImage else { return size }
        return "\(size), \(ByteCountFormatter.string(fromByteCount: Int64(vm.diskUsed), countStyle: .file)) used"
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "iTux \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["iTuxBuild"] as? String ?? "dev"))"
    }
}

// MARK: - Settings

private struct SettingsView: View {
    @ObservedObject private var settings = VMSettings.shared
    @ObservedObject private var vm = LinuxVM.shared

    var body: some View {
        Form {
            Section {
                Stepper(value: $settings.memoryMB, in: 1024...VMSettings.maxMemory, step: 256) {
                    LabeledContent("Memory", value: settings.memoryMB.memoryText)
                }
            } footer: {
                Text("Recommended: \(VMSettings.recommendedMemory.memoryText) of this device's \(VMSettings.deviceMB.roundedGB). More helps Steam and games, but iOS can close iTux if memory runs out.")
            }
            Section {
                Stepper(value: $settings.cores, in: 1...VMSettings.cores) {
                    LabeledContent("Processors", value: "\(settings.cores) cores")
                }
            } footer: {
                Text("Recommended: \(VMSettings.recommendedCores). This device has \(VMSettings.cores).")
            }
            Section {
                Picker("Storage", selection: $settings.diskGB) {
                    ForEach(VMSettings.diskSizes.filter { UInt64($0) << 30 >= vm.diskSize }, id: \.self) { Text("\($0) GB") }
                }
            } footer: {
                Text("Fedora only takes the space it fills\(usedText). The disk can grow but not shrink. \(freeText) free on this device.")
            }
            Section {
                Picker("Display", selection: $settings.display) {
                    ForEach(VMSettings.Display.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Sound", isOn: $settings.sound)
            } footer: {
                Text("Fit screen matches your screen's shape. Bigger resolutions are sharper but slower.")
            }
            Section {
                Toggle("Expert mode", isOn: $settings.expert.animation())
                if settings.expert {
                    TextField("-device usb-ehci", text: $settings.extraArgs, axis: .vertical)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .lineLimit(3...8)
                }
            } footer: {
                Text(settings.expert ? "Added to the end of QEMU's command line. Wrong arguments can stop Fedora from starting." : "Lets you add your own QEMU arguments.")
            }
            Section {
                Button("Reset to recommended") { settings.reset() }
            } footer: {
                Text("Changes apply the next time Fedora starts.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var usedText: String {
        vm.state == .noImage ? "" : ", right now \(ByteCountFormatter.string(fromByteCount: Int64(vm.diskUsed), countStyle: .file))"
    }
    private var freeText: String {
        let free = (try? LinuxVM.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        return ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
    }
}

private extension Int {
    var roundedGB: String { "\(Int((Double(self) / 1024).rounded())) GB" }
}

// MARK: - Log

private struct LogView: View {
    @ObservedObject private var vm = LinuxVM.shared
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing yet. The log fills in when Fedora starts." : text)
                .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .defaultScrollBottom()
        .navigationTitle("Boot log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: vm.logURL) }
        .onAppear {
            let data = (try? Data(contentsOf: vm.logURL)) ?? Data()
            text = vm.console.isEmpty ? String(decoding: data.suffix(40_000), as: UTF8.self) : vm.console
        }
    }
}

// MARK: - Running

private struct RunningView: View {
    @ObservedObject private var vm = LinuxVM.shared
    @State private var keyboard = false
    @State private var showStats = false
    @State private var confirmOff = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LinuxDisplay(keyboard: keyboard).ignoresSafeArea(.container)
            if !vm.boot.ready {
                LoadingView(status: vm.boot, log: vm.console).ignoresSafeArea().transition(.opacity)
            }
            if showStats {
                Text(vm.stats).font(.caption2.monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(10)
            }
            controls.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(10)
        }
        .animation(.easeInOut(duration: 0.6), value: vm.boot.ready)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .ignoresSafeArea(.keyboard)
        .confirmationDialog("Turn Fedora off?", isPresented: $confirmOff, titleVisibility: .visible) {
            Button("Shut down", role: .destructive) { vm.shutDown() }
        } message: { Text("Save your work in Fedora first.") }
    }

    private var controls: some View {
        HStack(spacing: 2) {
            if vm.boot.ready {
                control("keyboard", "Keyboard", on: keyboard) { keyboard.toggle() }
                control("speedometer", "Performance", on: showStats) { showStats.toggle() }
            }
            control("power", "Shut down", on: false) { confirmOff = true }
        }
        .padding(3)
        .background(.black.opacity(0.45), in: Capsule())
    }

    private func control(_ icon: String, _ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? Spinner.blue : .white.opacity(0.85))
                .frame(width: 34, height: 30)
        }
        .accessibilityLabel(label)
    }
}
