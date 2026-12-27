import AppKit
import SwiftUI

extension View {
    /// Liquid Glass on macOS 26, a plain translucent fill before that.
    @ViewBuilder
    func glass(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            fallbackGlass(cornerRadius)
        }
        #else
        fallbackGlass(cornerRadius)
        #endif
    }

    private func fallbackGlass(_ radius: CGFloat) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
    }
}

/// The single sheet everything sits on: blurred desktop, darkened enough to keep text readable.
final class BackdropView: NSVisualEffectView {
    private let tint = CALayer()

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        tint.backgroundColor = NSColor(srgbRed: 0.04, green: 0.04, blue: 0.055, alpha: 0.76).cgColor
        layer?.addSublayer(tint)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        CATransaction.commit()
    }
}

/// Split view with no visible divider, so both sides read as one surface.
final class SeamlessSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { 1 }
    override func drawDivider(in rect: NSRect) {}
}

/// Status dot. The pulse is a Core Animation loop, so it costs the app nothing while it runs.
struct StatusDot: NSViewRepresentable {
    let group: Agent.Group

    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ view: DotView, context: Context) { view.show(group) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: DotView, context: Context) -> CGSize? {
        CGSize(width: 16, height: 16)
    }

    final class DotView: NSView {
        private let ring = CALayer()
        private let dot = CALayer()
        private var group: Agent.Group?

        override init(frame: NSRect) {
            super.init(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            wantsLayer = true
            for l in [ring, dot] {
                l.frame = CGRect(x: 4.5, y: 4.5, width: 7, height: 7)
                l.cornerRadius = 3.5
                layer?.addSublayer(l)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        func show(_ new: Agent.Group) {
            guard new != group else { return }
            group = new
            restart()
        }
        /// Layers drop their animations when they leave a window.
        override func viewDidMoveToWindow() { if window != nil { restart() } }

        private func restart() {
            guard let group else { return }
            dot.backgroundColor = group.color.withAlphaComponent(group == .done ? 0.55 : 1).cgColor
            dot.shadowColor = group.color.cgColor
            dot.shadowOpacity = group == .needsYou ? 0.9 : 0
            dot.shadowRadius = 4
            dot.shadowOffset = .zero
            ring.backgroundColor = group.color.cgColor
            ring.opacity = 0
            ring.removeAllAnimations()
            guard group == .working, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 2.3
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.55
            fade.toValue = 0
            let pulse = CAAnimationGroup()
            pulse.animations = [scale, fade]
            pulse.duration = 1.8
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(pulse, forKey: "pulse")
        }
    }
}
