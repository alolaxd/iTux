// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import UIKit

/// What the loading screen shows, worked out from the VM's serial log.
struct BootStatus: Equatable {
    var title = "Starting"
    var detail: String?
    var fraction: Double?
    var ready = false
    var failed = false
}

/// Follows the markers printed by the guest services in Resources/Guest/credentials.json
/// (Scripts/make-credentials.py) and dnf's progress lines.
final class BootTracker {
    private(set) var status = BootStatus()
    private var partial = ""
    private var setup = false
    private var installing = false
    private static let counter = try! NSRegularExpression(pattern: #"\[\s*(\d+)/(\d+)\]\s+(\S+)"#)

    /// Feeds raw log text; returns the new status when it changed.
    func feed(_ text: String) -> BootStatus? {
        let before = status
        partial += text
        var lines = partial.components(separatedBy: "\n")
        partial = lines.removeLast()
        if partial.count > 4096 { partial = String(partial.suffix(1024)) }
        // dnf redraws progress lines without a newline; look at the unfinished line too.
        for line in lines + [partial] { read(line) }
        return status == before ? nil : status
    }

    private func read(_ line: String) {
        if line.contains("Linux version") {
            status = BootStatus(title: "Starting Linux"); setup = false; installing = false
        } else if line.contains("ITUX-GREW") {
            status.detail = "Making room on the disk"
        } else if line.contains("== setting up the iTux desktop") {
            setup = true; status = BootStatus(title: "Setting up the desktop", detail: "First start only, this takes a while")
        } else if line.contains("== updating the iTux desktop") {
            setup = true; status = BootStatus(title: "Updating the desktop", detail: "Getting the newest iTux bits")
        } else if line.contains("== waiting for the network") {
            status.detail = "Connecting to the internet"; status.fraction = nil
        } else if line.contains("== downloading and installing packages") {
            status.detail = "Getting the package list from Fedora"; status.fraction = nil
        } else if line.contains("Running transaction") {
            installing = true
        } else if setup, let (n, total, verb) = count(in: line) {
            if verb == nil && installing { return }
            status.detail = verb == nil ? "Downloading packages, \(n) of \(total)" : "Installing packages, \(n) of \(total)"
            status.fraction = Double(n) / Double(max(total, 1))
        } else if line.contains("== adding the iTux files") {
            status.detail = "Adding the iTux files"; status.fraction = nil
        } else if line.contains("== done, restarting into the desktop") {
            status = BootStatus(title: "Restarting", detail: "Into the desktop this time"); setup = false
        } else if line.contains("== done, starting the desktop") {
            status = BootStatus(title: "Starting the desktop"); setup = false
        } else if line.contains("will try again next boot"), let r = line.range(of: "== ") {
            status = BootStatus(title: "Setup couldn't finish", detail: String(line[r.upperBound...]).capitalizedFirst, failed: true)
        } else if !setup && (line.contains("ITUX-BOOTED") || line.contains("Reached target graphical")) {
            status = BootStatus(title: "Starting the desktop")
        } else if line.contains("ITUX-DESKTOP") && (line.contains("labwc") || !setup) {
            status.ready = true
        }
    }

    /// "[ 74/218] Installing foo" → (74, 218, "Installing"); "[ 40/211] foo 100% |" → (40, 211, nil)
    private func count(in line: String) -> (Int, Int, String?)? {
        let ns = line as NSString
        guard let m = Self.counter.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              let n = Int(ns.substring(with: m.range(at: 1))), let t = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        let word = ns.substring(with: m.range(at: 3))
        return (n, t, ["Installing", "Upgrading", "Reinstalling", "Running"].contains(word) ? word : nil)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

enum LoadingTips {
    /// "iPad" or "iPhone"
    private static let device = UIDevice.current.model
    static let all = [
        // Useful
        "Steam is in the top bar, the first time it downloads Valve's ARM64 client",
        "With a keyboard, Cmd Space searches your apps",
        "With a keyboard, Cmd Return opens a terminal",
        "With a mouse or trackpad, right click the desktop for every app",
        "Memory, cores, disk size and resolution are in Settings on the home screen",
        "The speedometer button shows FPS, CPU and memory",
        "The login is gamer and the password is gamer, change it with passwd",
        "Add mangohud %command% to a game's launch options in Steam to see its FPS",
        "sudo dnf install gets you almost any Linux app",
        "Something broke? Share the log from the home screen",
        "More memory helps Steam a lot, if your device can spare it",
        "The disk only takes up the space Fedora actually fills",
        // Not useful
        "It has not crashed",
        "Staring at the spinner does not make it faster",
        "The penguin is doing its best",
        "Great time to grab a snack",
        "Yes, this is really Linux on your \(device)",
        "Shaking your \(device) will not help",
        "Nobody tell Apple",
        "The spinner speeds up when it gets excited",
        "Turning it off and on again also works on penguins",
        "This is a loading screen, it loads things",
    ]
}
