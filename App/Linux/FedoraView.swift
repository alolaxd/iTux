// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct FedoraView: View {
    @ObservedObject private var vm = LinuxVM.shared
    @ObservedObject private var test = EngineTest.shared
    @State private var keyboard = false
    @State private var console = false
    @State private var deleting = false
    private let poll = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            Group {
                if vm.state == .running { screen } else { setup.padding() }
            }
            .navigationTitle("Fedora")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { tools }
        }
        .onReceive(poll) { _ in test.refresh() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .confirmationDialog("Delete this Fedora disk and everything on it?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { vm.deleteDisk() }
        }
    }

    private var screen: some View {
        VStack(spacing: 0) {
            if console { consoleText } else { LinuxDisplay(keyboard: keyboard) }
            Text(vm.stats).font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(4)
        }
        .ignoresSafeArea(.keyboard)
    }

    private var consoleText: some View {
        ScrollView {
            Text(vm.console).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .defaultScrollBottom()
    }

    @ViewBuilder private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch vm.state {
            case .noImage:
                Text("\(FedoraImage.name) is downloaded from fedoraproject.org (723 MB). With the desktop it needs about 6 GB of space.")
                Button("Download Fedora") { vm.download() }.buttonStyle(.borderedProminent)
                if let file = vm.importable { Button("Use \(file.lastPathComponent)") { vm.importImage() }.buttonStyle(.bordered) }
            case .downloading:
                ProgressView("Downloading", value: vm.progress)
                Button("Cancel") { vm.cancel() }.buttonStyle(.bordered)
            case .checking:
                ProgressView("Checking the download")
            case .unpacking:
                ProgressView("Unpacking", value: vm.progress)
            case .ready:
                if test.jit {
                    Button("Start Fedora") { vm.start() }.buttonStyle(.borderedProminent)
                    Text("The first start installs the desktop from Fedora and takes 5 to 20 minutes. After that it starts in about a minute.").foregroundStyle(.secondary)
                } else {
                    Text("JIT is off. Enable it for iTux in StikDebug.")
                    Button("Enable JIT") { enableJIT() }.buttonStyle(.borderedProminent)
                }
            case .stopped:
                Text("Fedora is off. Close iTux and open it again to start it.")
                if !vm.console.isEmpty { consoleText }
            case .running:
                EmptyView()
            }
            if let error = vm.error { Text(error).foregroundStyle(.red) }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if vm.state == .running {
                Button { keyboard.toggle() } label: { Image(systemName: "keyboard") }.accessibilityLabel("Keyboard")
                Button { console.toggle() } label: { Image(systemName: console ? "display" : "text.alignleft") }
                    .accessibilityLabel(console ? "Screen" : "Boot log")
                Button { vm.shutDown() } label: { Image(systemName: "power") }.accessibilityLabel("Shut down")
            } else {
                if vm.state == .ready { Button { deleting = true } label: { Image(systemName: "trash") }.accessibilityLabel("Delete disk") }
                NavigationLink("Engine tests") { EngineTestView() }
            }
        }
    }
}

private extension View {
    @ViewBuilder func defaultScrollBottom() -> some View {
        if #available(iOS 17, *) { defaultScrollAnchor(.bottom) } else { self }
    }
}
