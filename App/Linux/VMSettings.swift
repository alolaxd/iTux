// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UIKit

/// How the Fedora VM is set up. Changes apply the next time it starts.
final class VMSettings: ObservableObject {
    static let shared = VMSettings()

    enum Display: String, CaseIterable, Identifiable {
        case fit, hd, hdPlus, fullHD
        var id: String { rawValue }
        var label: String {
            switch self {
            case .fit: return "Fit screen"
            case .hd: return "1280 × 720"
            case .hdPlus: return "1600 × 900"
            case .fullHD: return "1920 × 1080"
            }
        }
        /// Guest pixels. "Fit screen" uses the screen's shape at half its native pixels (Retina 2x).
        var size: (Int, Int) {
            switch self {
            case .hd: return (1280, 720)
            case .hdPlus: return (1600, 900)
            case .fullHD: return (1920, 1080)
            case .fit:
                let b = UIScreen.main.nativeBounds.size
                let (long, short) = (max(b.width, b.height), min(b.width, b.height))
                let scale = min(1, 1280 / (long / 2))          // keep about 720p of work for the GPU
                func even(_ v: CGFloat) -> Int { Int(v / 2 * scale) / 8 * 8 }
                return (even(long), even(short))
            }
        }
    }

    static let deviceMB = Int(ProcessInfo.processInfo.physicalMemory >> 20)
    static let cores = ProcessInfo.processInfo.activeProcessorCount
    static let recommendedMemory = deviceMB < 5000 ? 1536 : deviceMB < 7000 ? 2560 : 4096
    /// iOS, the app and QEMU itself need about 1.5 GB next to the guest.
    static let maxMemory = max(1024, (deviceMB - 1536) / 256 * 256)
    static let recommendedCores = max(2, min(4, cores - 2))
    static let diskSizes = [16, 32, 64, 128, 256]

    private let store = UserDefaults.standard
    @Published var memoryMB: Int { didSet { store.set(memoryMB, forKey: "vm.memory") } }
    @Published var cores: Int { didSet { store.set(cores, forKey: "vm.cores") } }
    @Published var diskGB: Int { didSet { store.set(diskGB, forKey: "vm.disk") } }
    @Published var display: Display { didSet { store.set(display.rawValue, forKey: "vm.display") } }
    @Published var sound: Bool { didSet { store.set(sound, forKey: "vm.sound") } }
    @Published var expert: Bool { didSet { store.set(expert, forKey: "vm.expert") } }
    @Published var extraArgs: String { didSet { store.set(extraArgs, forKey: "vm.args") } }

    private init() {
        let s = UserDefaults.standard
        memoryMB = s.object(forKey: "vm.memory") as? Int ?? Self.recommendedMemory
        cores = s.object(forKey: "vm.cores") as? Int ?? Self.recommendedCores
        diskGB = s.object(forKey: "vm.disk") as? Int ?? 32
        display = Display(rawValue: s.string(forKey: "vm.display") ?? "") ?? .fit
        sound = s.object(forKey: "vm.sound") as? Bool ?? true
        expert = s.bool(forKey: "vm.expert")
        extraArgs = s.string(forKey: "vm.args") ?? ""
    }

    func reset() {
        memoryMB = Self.recommendedMemory; cores = Self.recommendedCores
        display = .fit; sound = true; extraArgs = ""
    }

    /// Extra QEMU arguments, split like a shell would (quotes group words). Only in expert mode.
    var arguments: [String] {
        guard expert else { return [] }
        var out: [String] = [], word = "", quote: Character?, any = false
        for c in extraArgs {
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            if c == "\"" || c == "'" { quote = c; any = true }
            else if c.isWhitespace { if any || !word.isEmpty { out.append(word) }; word = ""; any = false }
            else { word.append(c) }
        }
        if any || !word.isEmpty { out.append(word) }
        return out
    }
}

extension Int {
    /// 1536 → "1.5 GB"
    var memoryText: String {
        self % 1024 == 0 ? "\(self / 1024) GB" : String(format: "%.1f GB", Double(self) / 1024)
    }
}
