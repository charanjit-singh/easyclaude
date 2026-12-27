import AppKit
import Combine

/// Keys worth having one tap away while Claude is asking something.
private let quickKeys: [(label: String, bytes: String)] = [
    ("1", "1"), ("2", "2"), ("3", "3"), ("4", "4"),
    ("↑", "\u{1b}[A"), ("↓", "\u{1b}[B"), ("⏎", "\r"),
    ("Mode", "\u{1b}[Z"), ("Interrupt", "\u{1b}"),
]

/// Private AppKit calls (the ones MTMR and Pock use) that let a bar cover the Control Strip.
/// If a macOS update removes them, `available` is false and the normal, narrower bar is used.
private enum FullWidth {
    private static let present = NSSelectorFromString("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:")
    private static let dismiss = NSSelectorFromString("dismissSystemModalTouchBar:")
    static let available = NSTouchBar.responds(to: present) && NSTouchBar.responds(to: dismiss)

    static func show(_ bar: NSTouchBar) {
        if let lib = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY),
           let sym = dlsym(lib, "DFRSystemModalShowsCloseBoxWhenFrontMost") {
            unsafeBitCast(sym, to: (@convention(c) (Bool) -> Void).self)(false)
        }
        guard let m = class_getClassMethod(NSTouchBar.self, present) else { return }
        typealias Fn = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString?) -> Void
        unsafeBitCast(method_getImplementation(m), to: Fn.self)(NSTouchBar.self, present, bar, 1, nil)
    }

    static func hide(_ bar: NSTouchBar) {
        _ = (NSTouchBar.self as AnyObject).perform(dismiss, with: bar)
    }
}

/// Fades its content when idle. The touch that wakes it never presses the button underneath.
final class FadingView: NSView {
    private let idleDelay: TimeInterval = 10
    private let content: NSView
    private var timer: Timer?
    private(set) var asleep = false
    let buddy = BuddyView()

    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        allowedTouchTypes = .direct
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        buddy.autoresizingMask = [.width, .height]
        addSubview(buddy)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        wake()
    }
    required init?(coder: NSCoder) { fatalError() }

    func wake() {
        asleep = false
        buddy.stop()
        fade(to: 1, over: 0.15)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: idleDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.asleep = true
            let company = self.buddy.mayPlay()
            self.fade(to: company ? 0 : 0.12, over: 1.2)
            if company { self.buddy.start() }
        }
    }

    private func fade(to alpha: CGFloat, over duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = duration
            content.animator().alphaValue = alpha
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard asleep else {
            wake()
            return super.hitTest(point)
        }
        // Delay, so every hit test belonging to this touch still lands here and not on a button.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.wake() }
        return self
    }
}

final class TouchBarController: NSObject, NSTouchBarDelegate {
    private static let itemID = NSTouchBarItem.Identifier("com.cjsingh.easyclaude.all")
    private let store: Store
    private let extensions: ExtensionHost
    private let info = NSTextField(labelWithString: "")
    private let open: (Pane) -> Void
    private let send: (String) -> Void
    private var bag = Set<AnyCancellable>()

    private lazy var homeButton = NSButton(title: "Agents", target: self, action: #selector(goHome))
    private lazy var nextButton = NSButton(title: "Next", target: self, action: #selector(goNext))
    private lazy var keysButton = NSButton(title: "", target: self, action: #selector(toggleKeys))
    private let chips = NSStackView()
    private let scroll = NSScrollView()
    private let keys = NSStackView()
    private lazy var alertButton = NSButton(title: "", target: self, action: #selector(jumpToAlert))
    private lazy var dismissButton = NSButton(title: "Later", target: self, action: #selector(dismissAlert))
    private var alertID: String?
    private var alertTimer: Timer?
    private var showingKeys = false
    private var chipIDs: [String] = []
    private var lastWaiting: Set<String>?
    private var lastSelection: Pane?
    private var lastWorking: Set<String> = []
    private(set) var fading: FadingView!
    private var bar: NSTouchBar!

    init(store: Store, extensions: ExtensionHost, open: @escaping (Pane) -> Void, send: @escaping (String) -> Void) {
        self.store = store
        self.extensions = extensions
        self.open = open
        self.send = send
        super.init()
        chips.orientation = .horizontal
        chips.spacing = 6
        scroll.documentView = chips
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.setContentHuggingPriority(.init(1), for: .horizontal)
        for (i, key) in quickKeys.enumerated() {
            let b = NSButton(title: key.label, target: self, action: #selector(sendKey(_:)))
            b.tag = i
            if key.label == "Interrupt" { b.bezelColor = .systemRed }
            keys.addArrangedSubview(b)
        }
        keys.spacing = 6
        keys.distribution = .fillEqually
        keysButton.imagePosition = .imageOnly
        alertButton.bezelColor = .systemOrange
        alertButton.setContentHuggingPriority(.init(1), for: .horizontal)

        let row = NSStackView(views: [homeButton, nextButton, scroll, keys, info, keysButton, alertButton, dismissButton])
        row.spacing = 8
        row.distribution = .fill
        info.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        info.textColor = .secondaryLabelColor
        for b in [homeButton, nextButton, info, keysButton, dismissButton] as [NSView] {
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        fading = FadingView(row)
        fading.buddy.mayPlay = { [weak self] in Store.buddy && NSApp.isActive
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && self?.alertID == nil }
        fading.buddy.working = { store.agents.filter { $0.group == .working }.count }
        // An item wider than the space it gets is dropped entirely, not shrunk.
        fading.widthAnchor.constraint(equalToConstant: FullWidth.available ? 1004 : 690).isActive = true
        fading.heightAnchor.constraint(equalToConstant: 30).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 30).isActive = true

        bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [Self.itemID]

        store.objectWillChange.merge(with: extensions.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.render() }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification, object: scroll)
            .sink { [weak self] _ in self?.fading.wake() }
            .store(in: &bag)
        render()
    }

    /// The regular bar, used only when full width isn't available.
    var fallbackBar: NSTouchBar? { FullWidth.available ? nil : bar }

    func appBecameActive() {
        fading.wake()
        if FullWidth.available { FullWidth.show(bar) }
    }
    func appResignedActive() {
        fading.buddy.stop()
        if FullWidth.available { FullWidth.hide(bar) }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = NSCustomTouchBarItem(identifier: id)
        item.view = fading
        return item
    }

    private func render() {
        let list = store.ordered
        let waitingIDs = Set(list.filter { $0.group == .needsYou }.map(\.key))
        if let alertID, !waitingIDs.contains(alertID) { clearAlert() }
        // Alert only for agents that start waiting while we watch, not the ones waiting at launch.
        if let before = lastWaiting,
           let new = list.first(where: { waitingIDs.contains($0.key) && !before.contains($0.key) }),
           !(NSApp.isActive && store.selection == .agent(new.key)) {
            showAlert(new)
        }
        if lastWaiting != nil || !list.isEmpty { lastWaiting = waitingIDs }
        if let done = list.first(where: { $0.group == .done && lastWorking.contains($0.key) }) {
            fading.buddy.finished = (String(done.title.prefix(28)), Date())
        }
        lastWorking = Set(list.filter { $0.group == .working }.map(\.key))
        if lastSelection != store.selection { fading.wake() }
        let alerting = alertID != nil
        homeButton.isHidden = alerting
        nextButton.isHidden = alerting
        keysButton.isHidden = alerting
        info.stringValue = String(extensions.touchBarText.prefix(32))
        info.isHidden = alerting || showingKeys || info.stringValue.isEmpty
        scroll.isHidden = alerting || showingKeys
        keys.isHidden = alerting || !showingKeys
        alertButton.isHidden = !alerting
        dismissButton.isHidden = !alerting
        lastSelection = store.selection
        keysButton.image = NSImage(systemSymbolName: showingKeys ? "xmark" : "keyboard",
                                   accessibilityDescription: showingKeys ? "Hide keys" : "Show keys")
        homeButton.bezelColor = store.selection == .home ? .controlAccentColor : nil
        let waiting = store.needsYouCount
        nextButton.title = waiting > 0 ? "Next (\(waiting))" : "Next"
        nextButton.isEnabled = waiting > 0
        nextButton.bezelColor = waiting > 0 ? .systemOrange : nil

        // Reuse buttons in place, so a refresh never cancels a touch or resets scrolling.
        let ids = list.map(\.key)
        if ids != chipIDs {
            while chips.arrangedSubviews.count > ids.count { chips.arrangedSubviews.last?.removeFromSuperview() }
            while chips.arrangedSubviews.count < ids.count {
                chips.addArrangedSubview(NSButton(title: "", target: self, action: #selector(tapChip(_:))))
            }
            chipIDs = ids
        }
        for (i, agent) in list.enumerated() {
            guard let b = chips.arrangedSubviews[i] as? NSButton else { continue }
            let name = agent.title.count > 16 ? agent.title.prefix(15) + "…" : agent.title[...]
            let selected = store.selection == .agent(agent.key)
            b.tag = i
            b.attributedTitle = NSAttributedString(string: (selected ? "▸ " : "") + name, attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 14, weight: selected ? .bold : .regular),
            ])
            let dimmed = agent.group.color.blended(withFraction: 0.45, of: .black)
            b.bezelColor = selected ? agent.group.color : dimmed
        }
        chips.setFrameSize(NSSize(width: chips.fittingSize.width, height: 30))
    }

    // MARK: "Needs you" alert

    /// Takes over the bar, even while another app is in front, then gives it back.
    func showAlert(_ agent: Agent) {
        alertID = agent.key
        alertButton.attributedTitle = NSAttributedString(string: "\(agent.title) needs you  ·  Jump", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 15, weight: .semibold)])
        fading.wake()
        if FullWidth.available, !NSApp.isActive { FullWidth.show(bar) }
        startAlertTimer()
        DispatchQueue.main.async { self.render() }
    }

    /// The Touch Bar switches off when the Mac is idle, so hold the alert until the user is back.
    private func startAlertTimer() {
        alertTimer?.invalidate()
        alertTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            let idle = CGEventSource.secondsSinceLastEventType(
                .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if idle > 15 { self?.startAlertTimer() } else { self?.clearAlert() }
        }
    }

    func clearAlert() {
        alertTimer?.invalidate()
        alertID = nil
        if FullWidth.available, !NSApp.isActive { FullWidth.hide(bar) }
        DispatchQueue.main.async { self.render() }
    }

    @objc private func dismissAlert() { clearAlert() }
    @objc private func jumpToAlert() {
        guard let id = alertID else { return }
        clearAlert()
        NSApp.activate(ignoringOtherApps: true)
        open(.agent(id))
    }

    @objc func toggleKeys() {
        showingKeys.toggle()
        render()
    }
    @objc private func goHome() { open(.home) }
    @objc private func goNext() { if let a = store.nextNeedingYou() { open(.agent(a.key)) } }
    @objc private func tapChip(_ b: NSButton) {
        guard chipIDs.indices.contains(b.tag) else { return }
        open(.agent(chipIDs[b.tag]))
    }
    @objc private func sendKey(_ b: NSButton) { send(quickKeys[b.tag].bytes) }
}
