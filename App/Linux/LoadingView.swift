// SPDX-License-Identifier: GPL-2.0-or-later
import Combine
import SwiftUI

/// Covers the VM screen until the desktop is up (Linux's console and "display output is not active").
struct LoadingView: View {
    let status: BootStatus
    let log: String
    @State private var showLog = false
    @State private var tip = LoadingTips.all.randomElement()!
    private let tipTimer = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(spacing: 22) {
                if status.failed {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 40)).foregroundStyle(.orange)
                } else {
                    Spinner()
                }
                VStack(spacing: 6) {
                    Text(status.title).font(.title3.weight(.semibold)).foregroundStyle(.white)
                    if let detail = status.detail {
                        Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center).monospacedDigit()
                    }
                }
                if let fraction = status.fraction {
                    ProgressView(value: fraction).tint(Spinner.blue).frame(width: 220)
                }
                if !status.failed {
                    (Text(Image(systemName: "lightbulb")) + Text("  Tip: ").fontWeight(.semibold) + Text(tip))
                        .font(.footnote).foregroundStyle(.white.opacity(0.5))
                        .multilineTextAlignment(.center).id(tip)
                        .transition(.opacity)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 32)
            Spacer(minLength: 24)
            if showLog { logPanel }
            Button(showLog ? "Hide boot log" : "Show boot log") { withAnimation(.easeInOut(duration: 0.25)) { showLog.toggle() } }
                .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.114, green: 0.133, blue: 0.149))
        .onReceive(tipTimer) { _ in
            withAnimation(.easeInOut(duration: 0.5)) {
                tip = LoadingTips.all.filter { $0 != tip }.randomElement()!
            }
        }
        .onAppear { if status.failed { showLog = true } }
    }

    private var logPanel: some View {
        ScrollView {
            Text(log.suffix(12_000))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.75))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .defaultScrollBottom()
        .frame(maxHeight: 280)
        .background(Color.black.opacity(0.35))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// A blue arc that turns slowly, then does a big quick spin, then slows down again, without jerks:
/// the quick spin eases in and out on top of the slow speed, so the speed never jumps.
struct Spinner: View {
    static let blue = Color(red: 0.26, green: 0.55, blue: 0.95)
    var size: CGFloat = 54

    var body: some View {
        TimelineView(.animation) { context in
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 5)
                Circle().trim(from: 0, to: 0.7)
                    .stroke(Self.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(Self.angle(at: context.date.timeIntervalSinceReferenceDate)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Loading")
    }

    static func angle(at t: Double) -> Double {
        let slow = 1.4, fast = 0.7, speed = 260.0, burst = 450.0     // seconds, degrees/second, degrees
        let period = slow + fast
        let cycles = (t / period).rounded(.down)
        let c = t - cycles * period
        var a = speed * c + (cycles * (speed * period + burst)).truncatingRemainder(dividingBy: 360)
        if c > slow {
            let u = (c - slow) / fast
            a += burst * u * u * u * (u * (u * 6 - 15) + 10)            // smootherstep: zero speed change at both ends
        }
        return a.truncatingRemainder(dividingBy: 360)
    }
}

extension View {
    @ViewBuilder func defaultScrollBottom() -> some View {
        if #available(iOS 17, *) { defaultScrollAnchor(.bottom) } else { self }
    }
}
