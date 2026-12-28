import AppKit
import CoreAudio
import SwiftUI

/// Shows what an extension wants you to know: a small card in the corner, or the whole screen.
/// One at a time, never while you're away or typing, and each can always be closed.
final class Alerts {
    typealias Content = ExtensionOutput.Alert
    private let host: ExtensionHost
    private var showing: (ext: ExtensionHost.Ext, alert: Content, panel: AlertPanel, since: Date)?
    /// It closed by itself because nobody was there, and shows again when you're back.
    private var waiting = false
    /// The last alert you closed from each extension, so it doesn't come back.
    private var closed = UserDefaults.standard.dictionary(forKey: "closedAlerts") as? [String: String] ?? [:]

    init(_ host: ExtensionHost) {
        self.host = host
        host.checkAlerts = { [weak self] in self?.check() }
    }

    private func check() {
        if let s = showing {
            // Gone from the extension's output, or replaced by another one.
            guard host.enabled.contains(s.ext), host.output[s.ext.id]?.alert?.id == s.alert.id else { return hide() }
            if Date().timeIntervalSince(s.since) > 60, Self.idle(nil) > 60 {
                hide()
                waiting = true
            }
            return
        }
        for e in host.enabled {
            guard let a = host.output[e.id]?.alert, closed[e.id] != a.id else { continue }
            let full = a.style == "screen" && !Self.inCall
            guard Self.idle(nil) < (waiting ? 5 : 180), !full || Self.idle(.keyDown) > 2 else { return } // tried again in a moment
            return show(a, from: e, full: full)
        }
    }

    /// Seconds since the last key press, or since anything at all.
    static var idle: (CGEventType?) -> Double = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0 ?? CGEventType(rawValue: ~0)!)
    }

    /// Someone is using the microphone, so this is a bad time to cover the screen.
    private static var inCall: Bool {
        func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
            var at = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0, size: UInt32 = 4
            return AudioObjectGetPropertyData(object, &at, 0, nil, &size, &value) == noErr ? value : 0
        }
        let mic = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        return mic != 0 && read(mic, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
    }

    private func show(_ a: Content, from e: ExtensionHost.Ext, full: Bool) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        let panel = AlertPanel(full: full)
        panel.title = a.title
        panel.close = { [weak self] in self?.choose(nil) }
        let view = AlertHost(rootView: AlertView(alert: a, full: full) { [weak self] in self?.choose($0) })
        if full {
            let blur = NSVisualEffectView()
            (blur.material, blur.blendingMode, blur.state) = (.fullScreenUI, .behindWindow, .active)
            blur.appearance = NSAppearance(named: .darkAqua)
            view.autoresizingMask = [.width, .height]
            blur.addSubview(view)
            panel.contentView = blur
            panel.setFrame(screen.frame, display: false)
            view.frame = blur.bounds
        } else {
            panel.contentView = view
            let size = view.fittingSize, area = screen.visibleFrame
            panel.setFrame(NSRect(x: area.maxX - size.width - 4, y: area.maxY - size.height - 4, width: size.width, height: size.height), display: false)
        }
        showing = (e, a, panel, Date())
        waiting = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true // a click already on its way was meant for something else
        // The app in front stays in front, and gets the keyboard back afterwards.
        if full { panel.makeKeyAndOrderFront(nil) }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.5; panel.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { panel.ignoresMouseEvents = false }
    }

    /// Nil when it was closed without choosing.
    private func choose(_ option: ExtensionOutput.Option?) {
        guard let s = showing else { return }
        closed[s.ext.id] = s.alert.id
        UserDefaults.standard.set(closed, forKey: "closedAlerts")
        hide()
        if let option, option.isRunnable {
            // Anything but an action shows its result in the window.
            if option.action == nil { NSApp.activate(ignoringOtherApps: true) }
            host.perform(option, in: s.ext)
        } else if let action = s.alert.dismiss {
            host.run(action, in: s.ext)
        }
    }

    private func hide() {
        guard let panel = showing?.panel else { return }
        showing = nil
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }, completionHandler: { panel.orderOut(nil) })
    }
}

/// Floats over every app and space without taking over from the one you're in.
private final class AlertPanel: NSPanel {
    var close: (() -> Void)?
    private let full: Bool

    init(full: Bool) {
        self.full = full
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = full ? .screenSaver : .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
    }
    override var canBecomeKey: Bool { full }
    override func cancelOperation(_ s: Any?) { close?() }
    /// Only Escape means anything here.
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { close?() } }
}

/// Buttons work on the first click, though another app is in front.
private final class AlertHost: NSHostingView<AlertView> {
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
}

private struct AlertView: View {
    let alert: ExtensionOutput.Alert
    let full: Bool
    let choose: (ExtensionOutput.Option?) -> Void
    @State private var filled = false
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }
    private var tint: Color { ExtensionOutput.tint(alert.color) ?? theme.progress?.ui ?? .accentColor }
    private var buttons: [ExtensionOutput.Option] { Array((alert.buttons ?? []).filter { $0.isRunnable }.prefix(3)) }

    var body: some View {
        if full { screen } else { card }
    }

    private var screen: some View {
        VStack(spacing: 0) {
            symbol(size: 190, line: 9)
            Text(alert.title).font(theme.font(44, .semibold)).multilineTextAlignment(.center).padding(.top, 38)
            if let t = alert.text { Text(t).font(theme.font(19)).foregroundColor(.white.opacity(0.72)).multilineTextAlignment(.center).padding(.top, 10) }
            HStack(spacing: 14) {
                ForEach(buttons.indices, id: \.self) { i in big(buttons[i].title, buttons[i].icon, primary: i == 0) { choose(buttons[i]) } }
                if buttons.isEmpty { big("Dismiss", nil, primary: true) { choose(nil) } }
            }
            .padding(.top, 44)
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
        .background(Color.black.opacity(0.45))
        .overlay(alignment: .topTrailing) {
            Button { choose(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 42, height: 42)
                    .background(Circle().fill(.white.opacity(0.14))).contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundColor(.white).help("Close (Esc)").accessibilityLabel("Close").padding(.top, 48).padding(.trailing, 36)
        }
        .environment(\.colorScheme, .dark)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                symbol(size: 40, line: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.title).font(theme.font(14, .semibold)).lineLimit(2)
                    if let t = alert.text { Text(t).font(theme.font(12)).opacity(theme.faint(0.6)).lineLimit(6) }
                }
                Spacer(minLength: 0)
                Button { choose(nil) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).opacity(theme.faint(0.6)).help("Close").accessibilityLabel("Close").frame(maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(buttons.indices, id: \.self) { i in
                        CardButton(title: buttons[i].title, icon: buttons[i].icon, primary: i == 0) { choose(buttons[i]) }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .background { if theme.look == .glass { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.09).opacity(0.94)) } }
        .themedPopup(18)
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        .padding(20)
        .foregroundColor(theme.ink)
        .environment(\.colorScheme, theme.scheme)
    }

    /// The icon, inside a ring that fills up when there's a value.
    private func symbol(size: CGFloat, line: CGFloat) -> some View {
        ZStack {
            Circle().fill(tint.opacity(0.16))
            if let v = alert.value {
                Circle().stroke(tint.opacity(0.22), lineWidth: line)
                Circle().trim(from: 0, to: filled ? min(max(v, 0), 100) / 100 : 0)
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            Image(systemName: alert.icon ?? "bell.fill").font(.system(size: size * 0.4)).foregroundColor(tint)
        }
        .frame(width: size, height: size)
        .onAppear { withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 1.2).delay(0.3)) { filled = true } }
        .accessibilityHidden(true)
    }

    private func big(_ title: String, _ icon: String?, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title).lineLimit(1)
            }
            .font(theme.font(17, .semibold)).foregroundColor(primary ? .black.opacity(0.85) : .white)
            .padding(.horizontal, 26).frame(height: 50)
            .background(Capsule().fill(primary ? tint : .white.opacity(0.14))).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
