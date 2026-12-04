// SPDX-License-Identifier: GPL-2.0-or-later
import QuartzCore
import SwiftUI
import UIKit

/// Linux key codes for characters and hardware keys (Resources/Guest/keymaps.json).
enum Keys {
    private struct Maps: Decodable { let characters: [String: [Int]]; let hidToLinux: [String: Int] }
    private static let maps: Maps? = Bundle.main.url(forResource: "keymaps", withExtension: "json")
        .flatMap { try? JSONDecoder().decode(Maps.self, from: Data(contentsOf: $0)) }
    static let escape = 1, backspace = 14, tab = 15, enter = 28, control = 29, shift = 42, alt = 56
    static let up = 103, left = 105, right = 106, down = 108
    static func code(hid: Int) -> Int? { maps?.hidToLinux[String(hid)] }

    static func press(_ code: Int, with modifiers: [Int] = []) {
        for m in modifiers { LinuxVM.shared.key(m, down: true) }
        LinuxVM.shared.key(code, down: true)
        LinuxVM.shared.key(code, down: false)
        for m in modifiers.reversed() { LinuxVM.shared.key(m, down: false) }
    }
    static func type(_ text: String, with modifiers: [Int] = []) {
        for c in text {
            if c == "\n" { press(enter, with: modifiers) }
            else if c == "\t" { press(tab, with: modifiers) }
            else if let k = maps?.characters[String(c)], k.count == 2 { press(k[0], with: modifiers + (k[1] != 0 ? [shift] : [])) }
        }
    }
}

/// The VM's screen: touches move the pointer and click, keys go to Linux.
final class LinuxScreen: UIView, UIKeyInput {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var renderer: MetalRenderer?
    private var touch: UITouch?
    private var held: Set<Int> = []
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var spellCheckingType = UITextSpellCheckingType.no
    var keyboardType = UIKeyboardType.asciiCapable

    /// First responder stays on for hardware keys; the software keyboard is shown on request.
    var showsKeyboard = false { didSet { if showsKeyboard != oldValue { becomeFirstResponder(); reloadInputViews() } } }
    private let none = UIView()
    override var inputView: UIView? { showsKeyboard ? nil : none }
    override var inputAccessoryView: UIView? { showsKeyboard ? bar : nil }
    private lazy var bar: UIToolbar = {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 400, height: 44))
        func key(_ title: String, _ code: Int) -> UIBarButtonItem {
            UIBarButtonItem(title: title, primaryAction: UIAction(title: title) { [weak self] _ in self?.send(code) })
        }
        func sticky(_ title: String, _ code: Int) -> UIBarButtonItem {
            let item = UIBarButtonItem(title: title, primaryAction: nil)
            item.primaryAction = UIAction(title: title) { [weak self, weak item] _ in
                guard let self else { return }
                if self.held.remove(code) == nil { self.held.insert(code) }
                item?.style = self.held.contains(code) ? .done : .plain
            }
            return item
        }
        bar.items = [key("Esc", Keys.escape), key("Tab", Keys.tab), sticky("Ctrl", Keys.control), sticky("Alt", Keys.alt), .flexibleSpace(),
                     key("←", Keys.left), key("↑", Keys.up), key("↓", Keys.down), key("→", Keys.right)]
        return bar
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = false
        renderer = MetalRenderer(frames: LinuxVM.shared.frames)
        renderer?.attach(to: layer as! CAMetalLayer, maxFPS: UIScreen.main.maximumFramesPerSecond)
    }
    required init?(coder: NSCoder) { nil }
    func stop() { renderer?.stop(); renderer = nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        layer.contentsScale = scale
        (layer as! CAMetalLayer).drawableSize = size
        renderer?.resize(drawableSize: size, scale: scale)
    }

    private func send(_ t: UITouch, _ action: Int32) {
        let size = LinuxVM.shared.frames.size
        guard let (x, y) = renderer?.guestPoint(t.location(in: self), guestSize: size) else {
            if action == Int32(ITUXVM_TOUCH_UP) { LinuxVM.shared.touch(x: 0, y: 0, action: Int32(ITUXVM_TOUCH_CANCEL)) }
            return
        }
        // The engine expects the size Fedora was started with; the guest's current mode can differ.
        let (w, h) = LinuxVM.shared.displaySize
        LinuxVM.shared.touch(x: x * w / max(1, size.0), y: y * h / max(1, size.1), action: action)
    }
    override func touchesBegan(_ ts: Set<UITouch>, with e: UIEvent?) { touch = ts.first; if let touch { send(touch, Int32(ITUXVM_TOUCH_DOWN)) } }
    override func touchesMoved(_ ts: Set<UITouch>, with e: UIEvent?) { if let touch, ts.contains(touch) { send(touch, Int32(ITUXVM_TOUCH_MOVE)) } }
    override func touchesEnded(_ ts: Set<UITouch>, with e: UIEvent?) { if let touch, ts.contains(touch) { send(touch, Int32(ITUXVM_TOUCH_UP)); self.touch = nil } }
    override func touchesCancelled(_ ts: Set<UITouch>, with e: UIEvent?) { touchesEnded(ts, with: e) }

    override var canBecomeFirstResponder: Bool { true }
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { becomeFirstResponder() } }
    var hasText: Bool { true }
    private func modifiers() -> [Int] { defer { held = []; bar.items?.forEach { $0.style = .plain } }; return Array(held) }
    private func send(_ code: Int) { Keys.press(code, with: modifiers()) }
    func insertText(_ text: String) { Keys.type(text, with: modifiers()) }
    func deleteBackward() { send(Keys.backspace) }

    private func hardware(_ presses: Set<UIPress>, _ down: Bool) -> Bool {
        let codes = presses.compactMap { $0.key.flatMap { Keys.code(hid: $0.keyCode.rawValue) } }
        codes.forEach { LinuxVM.shared.key($0, down: down) }
        return !codes.isEmpty
    }
    override func pressesBegan(_ p: Set<UIPress>, with e: UIPressesEvent?) { if !hardware(p, true) { super.pressesBegan(p, with: e) } }
    override func pressesEnded(_ p: Set<UIPress>, with e: UIPressesEvent?) { if !hardware(p, false) { super.pressesEnded(p, with: e) } }
    override func pressesCancelled(_ p: Set<UIPress>, with e: UIPressesEvent?) { if !hardware(p, false) { super.pressesCancelled(p, with: e) } }
}

struct LinuxDisplay: UIViewRepresentable {
    let keyboard: Bool
    func makeUIView(context: Context) -> LinuxScreen { LinuxScreen(frame: .zero) }
    func updateUIView(_ view: LinuxScreen, context: Context) { view.showsKeyboard = keyboard }
    static func dismantleUIView(_ view: LinuxScreen, coordinator: ()) { view.stop() }
}
