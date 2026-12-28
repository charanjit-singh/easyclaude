import AppKit
import IOKit.ps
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

/// The single sheet everything sits on. Glass is the blurred desktop, darkened enough to keep text readable;
/// other themes paint their own colours and picture, with a strip for the title bar.
final class BackdropView: NSView {
    private let blur = NSVisualEffectView()
    private let tint = CALayer()
    private let scene = NSView()
    private let base = CAGradientLayer()
    private let picture = CALayer()
    private let title = CAGradientLayer()
    /// A softened copy of the picture, shown only behind the session so its detail doesn't fight the text.
    private let pane = CALayer()
    private let soft = CALayer()
    private var theme = Theme.glass
    /// Stopped before it is let go, so a late frame can't land on the next picture.
    private var motion: Motion? { willSet { motion?.isPlaying = false } }
    var session = NSRect.zero { didSet { if session != oldValue { needsLayout = true } } }

    init() {
        super.init(frame: .zero)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        tint.backgroundColor = NSColor(srgbRed: 0.04, green: 0.04, blue: 0.055, alpha: 0.76).cgColor
        blur.layer?.addSublayer(tint)
        scene.wantsLayer = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        soft.contentsGravity = .resizeAspectFill
        soft.masksToBounds = true
        pane.masksToBounds = true
        pane.addSublayer(soft)
        for l in [base, picture, pane, title] { scene.layer?.addSublayer(l) }
        for v in [blur, scene] {
            v.autoresizingMask = [.width, .height]
            addSubview(v)
        }
        let center = NotificationCenter.default
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, .NSProcessInfoPowerStateDidChange,
                  NSWindow.didChangeOcclusionStateNotification, Motion.changed] {
            center.addObserver(self, selector: #selector(moveOrRest), name: n, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(moveOrRest),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        // Plugged in or unplugged. This view lives as long as the app.
        if let plug = IOPSNotificationCreateRunLoopSource({ BackdropView.from($0)?.moveOrRest() }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), plug, .defaultMode)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private static func from(_ p: UnsafeMutableRawPointer?) -> BackdropView? { p.map { Unmanaged.fromOpaque($0).takeUnretainedValue() } }

    /// Moves only while the app is in front, in view, plugged in, and nobody asked for less motion.
    @objc private func moveOrRest() {
        guard Thread.isMainThread else { return DispatchQueue.main.async { self.moveOrRest() } }
        guard Motion.isOn, let url = theme.movieURL else {
            if motion != nil { motion = nil; still() }
            return
        }
        if motion == nil {
            motion = Motion(url, blur: theme.blur) { [weak self] frame, soft in
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self?.picture.contents = frame
                self?.soft.contents = soft
                CATransaction.commit()
            }
        }
        motion?.isPlaying = NSApp.isActive && window?.occlusionState.contains(.visible) == true && !Motion.onBattery
            && !ProcessInfo.processInfo.isLowPowerModeEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func still() {
        let image = theme.look == .glass ? nil : theme.imageURL.flatMap(Themes.load)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        soft.contents = image?.softened(theme.blur)
        CATransaction.commit()
    }

    func show(_ t: Theme) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blur.isHidden = t.look != .glass
        scene.isHidden = t.look == .glass
        Self.paint(base, t.background ?? Fill([Hex("#141418")!]))
        title.isHidden = t.titleBar == nil
        if let bar = t.titleBar { Self.paint(title, bar) }
        theme = t
        motion = nil
        still()
        pane.cornerRadius = t.look == .flat ? 0 : t.radius(8)
        CATransaction.commit()
        needsLayout = true
        moveOrRest()
    }

    private static func paint(_ l: CAGradientLayer, _ f: Fill) {
        let c = f.colors.map(\.ns.cgColor)
        l.colors = c.count == 1 ? c + c : c
        // Layers here count from the bottom, and themes list colours from the top.
        l.startPoint = CGPoint(x: 0.5, y: 1)
        l.endPoint = CGPoint(x: 0.5, y: 0)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [tint, base, picture] { l.frame = bounds }
        pane.frame = convert(session, from: nil)
        soft.frame = CGRect(x: -pane.frame.minX, y: -pane.frame.minY, width: bounds.width, height: bounds.height)
        let top = safeAreaInsets.top
        title.frame = CGRect(x: 0, y: bounds.height - top, width: bounds.width, height: top)
        CATransaction.commit()
    }
}

/// Split view with no visible divider, so both sides read as one surface.
final class SeamlessSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { 1 }
    /// Continues the session's shade over a picture, which would otherwise shine through the gap.
    var shade: NSColor? { didSet { needsDisplay = true } }
    override func drawDivider(in rect: NSRect) {
        guard let shade else { return }
        shade.setFill()
        let top = safeAreaInsets.top
        NSRect(x: rect.minX, y: isFlipped ? max(rect.minY, top) : rect.minY, width: rect.width, height: rect.height - top).fill()
    }
}

/// Status dot. The pulse is a Core Animation loop, so it costs the app nothing while it runs.
struct StatusDot: NSViewRepresentable {
    let group: Agent.Group
    var asleep = false

    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ view: DotView, context: Context) {
        view.show(group)
        view.asleep = asleep
    }
    func sizeThatFits(_ p: ProposedViewSize, nsView: DotView, context: Context) -> CGSize? {
        CGSize(width: 16, height: 16)
    }

    final class DotView: NSView {
        private let ring = CALayer()
        private let dot = CALayer()
        private var group: Agent.Group?
        /// A small dot, like the one agent view uses for finished agents that aren't running.
        var asleep = false {
            didSet { if asleep != oldValue { dot.transform = asleep ? CATransform3DMakeScale(0.5, 0.5, 1) : CATransform3DIdentity } }
        }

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
            // Every frame makes macOS blur the desktop behind the window again, so a slow pulse needs few of them.
            pulse.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(pulse, forKey: "pulse")
        }
    }
}
