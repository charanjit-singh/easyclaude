import AppKit
import Combine
import SwiftTerm
import SwiftUI
import UniformTypeIdentifiers

/// Keeps the visible terminal filling the pane, so Claude always learns its real width.
final class PaneView: NSView {
    private var lastSize = NSSize.zero
    var terminalFrame: NSRect {
        // The window's content runs under the title bar, so start below it.
        let top = max(safeAreaInsets.top, 6)
        return NSRect(x: 10, y: 8, width: max(bounds.width - 20, 1), height: max(bounds.height - top - 10, 1))
    }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }
    override func layout() {
        super.layout()
        fit()
        needsDisplay = true
        moved?(convert(screenFrame, to: nil))
    }
    /// Told where the session's screen is, in window coordinates.
    var moved: ((NSRect) -> Void)?
    /// Told when the room for a terminal changes.
    var resized: (() -> Void)?
    private func fit() {
        defer { if terminalFrame.size != lastSize { lastSize = terminalFrame.size; resized?() } }
        for v in subviews {
            let f = v is LocalProcessTerminalView ? terminalFrame : v is ScanlinesView ? screenFrame : bounds
            if v.frame != f { v.frame = f }
        }
    }

    // MARK: Theme

    var theme = Theme.glass { didSet { needsLayout = true } }
    /// Over a picture the screen fills the whole side, so there's no bright gap around it.
    private var fillsPane: Bool { theme.look == .flat && theme.image != nil }
    private var screenFrame: NSRect {
        fillsPane ? NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - safeAreaInsets.top) : terminalFrame.insetBy(dx: -5, dy: -4)
    }

    /// Themes give the session a screen of its own; on glass it sits straight on the window.
    override func draw(_ dirty: NSRect) {
        guard theme.look != .glass else { return }
        (theme.terminal?.background?.ns ?? .black).setFill()
        let r = fillsPane ? 0 : theme.radius(8)
        NSBezierPath(roundedRect: screenFrame, xRadius: r, yRadius: r).fill()
        guard theme.look == .bevel else { return }
        paintBevel(screenFrame.insetBy(dx: -2, dy: -2), sunken: true, flipped: false)
    }
}

/// The faint lines of an old tube screen. A tiled picture, so it costs nothing to keep up.
final class ScanlinesView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let tile = NSImage(size: NSSize(width: 4, height: 3), flipped: false) { _ in
            NSColor(white: 0, alpha: 0.28).setFill()
            NSRect(x: 0, y: 0, width: 4, height: 1).fill()
            return true
        }
        layer?.backgroundColor = NSColor(patternImage: tile).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class MainController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, SidebarActions, LocalProcessTerminalViewDelegate {
    let store: Store
    let extensions: ExtensionHost
    private let content = PaneView()
    let wheel = WheelView(frame: .zero)
    private let scanlines = ScanlinesView(frame: .zero)
    private let backdrop = BackdropView()
    private let splitView = SeamlessSplitView()
    private let retroButtons = NSTitlebarAccessoryViewController()
    let update = ClaudeUpdate()
    private let updateButton = NSTitlebarAccessoryViewController()
    private var bag = Set<AnyCancellable>()
    private var sidebarPane: NSSplitViewItem?
    private var panelPane: NSSplitViewItem?
    private(set) var terminals: [Pane: LocalProcessTerminalView] = [:]
    private var fontSize = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 13
    private lazy var bar = TouchBarController(
        store: store, extensions: extensions, open: { [weak self] in self?.open($0) }, send: { [weak self] in self?.send($0) })

    init(store: Store, extensions: ExtensionHost) {
        self.store = store
        self.extensions = extensions
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        extensions.openTerminal = { [weak self] in self?.runInTerminal($0, $1) }
        extensions.send = { [weak self] text in
            // Only to Claude: a shell would run the message as a command.
            guard let self, case .agent = self.store.selection, let term = self.terminals[self.store.selection] else { return NSSound.beep() }
            self.say(text, to: term)
        }
        extensions.session = { [weak store] in
            switch store?.selection {
            case .agent(let id):
                ["EASYCLAUDE_AGENT": id, "EASYCLAUDE_FOLDER": store?.agent(id)?.cwd ?? "",
                 "EASYCLAUDE_CONFIG": (store?.agent(id)?.home ?? AgentNote.configFolder).path]
            case .local(let id): ["EASYCLAUDE_FOLDER": store?.locals.first { $0.id == id }?.cwd ?? ""]
            default: [:]
            }
        }
        window.title = "EasyClaude"
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 640, height: 360)
        window.tabbingMode = .disallowed
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.delegate = self

        let split = NSSplitViewController()
        splitView.isVertical = true
        split.splitView = splitView
        // A plain item, not a "sidebar" one: macOS 26 draws those as a floating card.
        let side = NSSplitViewItem(viewController:
            NSHostingController(rootView: Sidebar(store: store, extensions: extensions, actions: self)))
        side.minimumThickness = 200
        side.maximumThickness = 380
        side.holdingPriority = .init(260)
        let mainVC = NSViewController()
        mainVC.view = content
        let main = NSSplitViewItem(viewController: mainVC)
        main.minimumThickness = 360
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        let panel = NSSplitViewItem(viewController: NSHostingController(rootView: SidePanel(host: extensions)))
        panel.minimumThickness = 240
        panel.maximumThickness = 720
        panel.holdingPriority = .init(255)
        panel.canCollapse = true
        split.addSplitViewItem(panel)
        panelPane = panel
        split.splitView.autosaveName = "EasyClaudePanes"
        backdrop.autoresizingMask = [.width, .height]
        content.resized = { [weak self] in
            // Once the size settles, not for every step of a drag.
            self?.fitTimer?.invalidate()
            self?.fitTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { _ in self?.fitHidden() }
        }
        backdrop.frame = split.view.bounds
        split.view.addSubview(backdrop, positioned: .below, relativeTo: nil)
        side.canCollapse = true
        sidebarPane = side
        window.contentViewController = split
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.setContentSize(NSSize(width: 1240, height: 780))
        if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames EasyClaudePanes") == nil {
            splitView.setPosition(250, ofDividerAt: 0)
            splitView.setPosition(1240 - 320, ofDividerAt: 1)
        }
        window.center()
        window.setFrameAutosaveName("EasyClaudeMain")

        extensions.$open.map { $0 != nil }.removeDuplicates().sink { [weak self] open in
            self?.panelPane?.isCollapsed = !open
            self?.window?.layoutIfNeeded()
            if !open { self?.focusTerminal() }
        }.store(in: &bag)

        content.moved = { [weak self] in self?.backdrop.session = $0 }
        content.addSubview(scanlines)
        wheel.frame = content.bounds
        content.addSubview(wheel)
        let buttons = NSHostingView(rootView: RetroWindowButtons(window: window))
        buttons.frame.size = NSSize(width: 84, height: 28)
        retroButtons.view = buttons
        retroButtons.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(retroButtons)
        let button = NSHostingView(rootView: UpdateButton(update: update, store: store) { [weak self] in self?.updateOrRestart(nil) })
        button.frame.size = NSSize(width: 150, height: 28)
        updateButton.view = button
        updateButton.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(updateButton)
        store.objectWillChange.merge(with: update.objectWillChange).receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            let hide = UpdateButton.title(self.update, self.store) == nil // hidden, so that corner still drags the window
            if self.updateButton.isHidden != hide { self.updateButton.isHidden = hide }
        }.store(in: &bag)
        updateButton.isHidden = true
        Themes.shared.$current.sink { [weak self] in self?.apply($0) }.store(in: &bag)
        wheel.prepare = { [weak self] in self?.wheelContent() }
        wheel.choose = { [weak self] in self?.choose($0) }
        store.objectWillChange.merge(with: extensions.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateWheel() }
            .store(in: &bag)
        updateWheel()
    }
    required init?(coder: NSCoder) { fatalError() }

    static let background = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)

    // MARK: Themes

    private func apply(_ t: Theme) {
        backdrop.show(t)
        content.theme = t
        splitView.shade = t.look == .flat && t.image != nil ? t.terminal?.background?.ns ?? .black : nil
        scanlines.isHidden = t.terminal?.scanlines != true
        window?.appearance = NSAppearance(named: t.titleBar?.isLight == true ? .aqua : .darkAqua)
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(b)?.isHidden = t.windowButtons != nil
        }
        retroButtons.view.frame.size.width = t.windowButtons == nil ? 0 : 84
        retroButtons.isHidden = t.windowButtons == nil // hidden, so that corner still drags the window
        terminals.values.forEach { style($0, t) }
    }

    private func style(_ term: LocalProcessTerminalView, _ t: Theme) {
        let screen = t.terminal
        term.font = t.terminalFont(fontSize)
        term.installColors(screen?.colors?.map(\.term) ?? SwiftTerm.Color.terminalAppColors)
        term.nativeBackgroundColor = t.look == .glass ? Self.background : screen?.background?.solid ?? .black
        term.backgroundOpacity = 0 // the window or the theme's screen shows through
        term.nativeForegroundColor = screen?.text?.solid ?? NSColor(white: 0.9, alpha: 1)
        term.minimumContrastRatio = t.contrast
        term.caretColor = screen?.cursor?.solid ?? .selectedControlColor
    }

    @objc func chooseTheme(_ i: NSMenuItem) { Themes.shared.select(i.representedObject as? String ?? "glass") }
    @objc func toggleMotion(_ s: Any?) { Motion.isOn.toggle() }
    @objc func openThemes(_ s: Any?) {
        try? FileManager.default.createDirectory(at: Themes.userFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Themes.userFolder)
    }
    @objc func usePicture(_ s: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture. EasyClaude keeps its own copy and makes a theme from it."
        panel.prompt = "Use Picture"
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let url = panel.url else { return }
            do { try Themes.shared.add(picture: url) } catch { NSAlert(error: error).runModal() }
        }
    }

    // The system .toggleSidebar item only shows in full-size-content windows, so use our own.
    private static let sidebarItem = NSToolbarItem.Identifier("sidebar")
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.sidebarItem] }
    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.sidebarItem] }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle Sidebar")
        item.label = "Sidebar"
        item.toolTip = "Show or hide the sidebar (⌘B)"
        item.isBordered = true
        item.isNavigational = true
        item.target = self
        item.action = #selector(flipSidebar)
        return item
    }
    func startRename(_ id: String) {
        sidebarPane?.isCollapsed = false
        store.editing = id
    }
    @objc func flipPanel(_ s: Any?) { extensions.toggle(panel: nil) }
    @objc func flipSidebar(_ s: Any?) {
        // Not animated: every frame would resize the terminal and make Claude redraw.
        sidebarPane?.isCollapsed.toggle()
        window?.layoutIfNeeded()
    }

    // In full screen macOS draws the toolbar on its own opaque strip, which would break the single surface.
    func windowWillEnterFullScreen(_ n: Notification) { window?.toolbar?.isVisible = false }
    func windowDidExitFullScreen(_ n: Notification) { window?.toolbar?.isVisible = true }

    override func makeTouchBar() -> NSTouchBar? { bar.fallbackBar }
    func appBecameActive() {
        bar.appBecameActive()
        checkFit()
    }
    func appResignedActive() {
        bar.appResignedActive()
        wheel.close()
    }

    // MARK: Panes
    //
    // How moving around works, so it never surprises anyone:
    // 1. Only the user changes what's on screen. Something ending in the background never does.
    // 2. When what's on screen closes or ends, go back to where the user was. Agent view is for when nothing else is open.
    // 3. When it's replaced, like an agent that moved to another account, the new one takes its place directly (see `hold`).
    // 4. Going back by itself never takes the keyboard from a card, a search or a name being typed.

    /// Where the user has been, latest last. Without the current pane.
    private var visited: [Pane] = []
    /// Panes about to be replaced. They stay on screen even if their program ends, which is then true here.
    private var held: [Pane: Bool] = [:]

    func open(_ pane: Pane) { open(pane, byItself: false) }

    private func open(_ pane: Pane, byItself: Bool) {
        // Claude can move between the list and an agent inside one pane, so check what is on screen.
        if let term = terminals[pane] {
            let footer = Self.footer(of: term)
            switch pane {
            case .home where footer.range(of: "← (\\d+ )?agent", options: .regularExpression) != nil:
                term.send(txt: "\u{1b}[D") // Claude's own "back to agent view" key
            case .agent where footer.contains("describe a task for a new session"):
                term.processDelegate = nil
                term.terminate()
                term.removeFromSuperview()
                terminals[pane] = nil
            default: break
            }
        }
        if terminals[pane] == nil {
            switch pane {
            case .home:
                launch(pane, "\"$2\" agents" + Store.permissionFlag, cwd: nil)
            case .agent(let id):
                launch(pane, "\"$2\" attach \"$1\"", arg: id, cwd: store.agent(id)?.cwd, login: false, env: store.agent(id)?.environment ?? [:])
            case .local:
                return
            }
        }
        show(pane, byItself: byItself)
    }

    private func goBackToLast() {
        // As it was left. Only what's still open, because opening a sleeping agent would wake it.
        if let last = visited.last(where: { terminals[$0] != nil }) { show(last, byItself: true) } else { open(.home, byItself: true) }
    }

    /// Puts it away or takes it out. Whatever runs in it keeps running.
    func toggleArchive(_ pane: Pane) {
        if case .agent(let id) = pane, store.moving.contains(id) { return NSSound.beep() }
        let on = !store.isArchived(pane)
        store.setArchived(pane, on)
        guard on, terminals[pane] != nil else { return }
        // Out of sight, so not something to come back to either.
        if case .agent = pane { return close(pane) }
        if store.selection == pane { goBackToLast() }
        visited.removeAll { $0 == pane }
    }

    /// Where the app was when it last quit.
    func openLast() {
        let saved = UserDefaults.standard.string(forKey: "lastPane") ?? ""
        if let id = UUID(uuidString: saved), terminals[.local(id)] != nil { return open(.local(id)) }
        guard saved.hasPrefix("agent:") else { return open(.home) }
        // An agent's account and folder come with the first list.
        let id = String(saved.dropFirst(6)), start = Date()
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self, self.shown == false else { return timer.invalidate() }
            let late = Date().timeIntervalSince(start) > 5
            guard !self.store.agents.isEmpty || self.store.error != nil || late else { return }
            timer.invalidate()
            // One that was stopped stays stopped.
            self.open(self.store.agent(id)?.pid != nil ? .agent(id) : .home)
        }
    }
    private var shown = false

    /// The last few non-empty rows on screen, where Claude draws its prompt and key hints.
    private static func footer(of view: LocalProcessTerminalView) -> String {
        String(decoding: view.getBufferAsData(), as: UTF8.self)
            .split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(5).joined(separator: "\n")
    }

    private func show(_ pane: Pane, byItself: Bool = false) {
        let typing = byItself && (overlay != nil || palette != nil || store.editing != nil)
        if !typing { dismissOverlay() }
        guard let term = terminals[pane] else { return }
        if term.superview !== content {
            content.subviews.filter { $0 is LocalProcessTerminalView }.forEach { $0.removeFromSuperview() }
            term.frame = content.terminalFrame
            content.addSubview(term, positioned: .below, relativeTo: scanlines)
        }
        defer { checkFit() }
        if !typing { window?.makeFirstResponder(term) }
        let moved = store.selection != pane
        visited.removeAll { $0 == pane || $0 == store.selection }
        if moved, terminals[store.selection] != nil { visited.append(store.selection) }
        store.selection = pane
        shown = true
        switch pane {
        case .home: UserDefaults.standard.removeObject(forKey: "lastPane")
        case .agent(let id): UserDefaults.standard.set("agent:" + id, forKey: "lastPane")
        case .local(let id): UserDefaults.standard.set(id.uuidString, forKey: "lastPane")
        }
        if moved { extensions.sessionChanged() }
        updateTitle()
    }

    // MARK: Size

    /// Claude draws a session at one size, even when it's open in two places. So everything of ours stays
    /// the same size, or the prompt could end up cut off or floating above empty rows.
    private func fitHidden() {
        let size = content.terminalFrame.size
        for t in Array(terminals.values) + hidden.allObjects where t.superview == nil && t.frame.size != size { t.setFrameSize(size) }
    }

    /// Something else, like another terminal window, can still leave a session at the wrong size. The one in front wins.
    private func checkFit() {
        guard case .agent = store.selection, let term = terminals[store.selection] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak term] in
            guard let self, let term, term.superview === self.content, let size = term.terminalInputStateSnapshot()?.dimensions else { return }
            let rows = term.visibleRowsText(0..<500).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let last = rows.lastIndex(where: { !$0.isEmpty }) else { return }
            let rule = rows.filter { $0.hasPrefix("──") }.map(\.count).max() ?? 0
            if size.rows - 1 - last > 1 || rule < size.cols - 2 { self.redraw(term) }
        }
    }

    /// Asks Claude to draw everything again, by changing the size for a moment.
    private func redraw(_ term: LocalProcessTerminalView) {
        let size = term.frame.size
        term.setFrameSize(NSSize(width: size.width, height: size.height - 40))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak term] in
            guard let self, let term else { return }
            term.setFrameSize(self.content.terminalFrame.size)
        }
    }
    @objc func redrawSession(_ s: Any?) { if let t = terminals[store.selection] { redraw(t) } }

    func focusTerminal() { if let term = terminals[store.selection] { window?.makeFirstResponder(term) } }

    func updateTitle() {
        switch store.selection {
        case .home: window?.title = "Agent view"
        case .agent(let id): window?.title = store.agent(id)?.title ?? id
        case .local(let id): window?.title = store.locals.first { $0.id == id }?.title ?? "Terminal"
        }
    }

    /// `login` runs the user's zsh startup files so PATH matches their terminal. Attaching skips that
    /// (the agent already has its own environment) to open instantly.
    /// $1 is `arg` and $2 the claude binary, passed as arguments and never spliced into the command.
    /// Anything in `extra` follows as $3 and up.
    private func launch(_ pane: Pane, _ command: String?, arg: String = "", extra: [String] = [], cwd: String?, login: Bool = true,
                        env: [String: String] = [:], restore: Bool = false) {
        let term = LocalProcessTerminalView(frame: content.terminalFrame)
        term.processDelegate = self
        style(term, Themes.shared.current)
        term.optionAsMetaKey = true
        terminals[pane] = term
        store.opened.insert(pane)
        var keep: UUID?
        if case .local(let id) = pane { keep = id }
        start(term, command, arg: arg, extra: extra, cwd: cwd, login: login, env: env, keep: keep, restore: restore)
    }

    /// Brings back the terminals that kept running after the app was last closed.
    func restoreTerminals() {
        let running = Keeper.running()
        store.locals = running
        for s in running {
            launch(.local(s.id), nil, cwd: s.cwd, restore: true)
            // It may still have been waiting for its first message.
            if s.isClaude, s.account == nil, let plan = try? AgentMove.fresh(in: s.cwd, on: nil) { settle(s.id, plan) }
        }
    }

    /// Ends every terminal before the app quits.
    func endTerminals() {
        let ids = store.locals.map(\.id)
        DispatchQueue.concurrentPerform(iterations: ids.count) { Keeper.run("kill", ids[$0]) }
        store.locals = []
    }

    private func start(_ term: LocalProcessTerminalView, _ command: String?, arg: String = "", extra: [String] = [], cwd: String?,
                       login: Bool, env: [String: String] = [:], pauseOnError: Bool = true, keep: UUID? = nil, restore: Bool = false) {
        var dir = cwd ?? NSHomeDirectory()
        if !FileManager.default.fileExists(atPath: dir) { dir = NSHomeDirectory() }
        let args = command.map {
            [login ? "-lic" : "-fc", $0 + (pauseOnError ? " || { print; read -sk '?Exited with an error. Press any key to close.' }" : ""), "zsh", arg, Store.claudePath] + extra
        } ?? ["-li"]
        var program = "/bin/zsh", all = args
        if let keep, let helper = Keeper.helper {
            program = helper
            all = restore ? ["attach", Keeper.socket(keep)] : ["open", Keeper.socket(keep), "/bin/zsh"] + args
        }
        term.startProcess(executable: program, args: all,
                          environment: Store.environment.merging(env) { $1 }.map { "\($0.key)=\($0.value)" },
                          execName: nil, currentDirectory: dir)
    }

    func close(_ pane: Pane) { close(pane, next: nil) }

    private func close(_ pane: Pane, next: Pane?) {
        guard let term = terminals[pane] else { return }
        term.processDelegate = nil
        if case .local(let id) = pane, Keeper.helper != nil {
            // Stopping only what's on screen here would leave the terminal running.
            DispatchQueue.global().async { Keeper.run("kill", id) }
        } else if held[pane] != true {
            term.terminate()
        }
        forget(pane, next: next)
    }

    /// Keeps a pane on screen until `replace` or `release`, even if its program ends.
    func hold(_ pane: Pane) { if terminals[pane] != nil { held[pane] = false } }
    func hasEnded(_ pane: Pane) -> Bool { terminals[pane] == nil || held[pane] == true }
    /// Closes it. If it's on screen, `new` takes its place.
    func replace(_ pane: Pane, with new: Pane) { close(pane, next: new) }
    func release(_ pane: Pane) { if held.removeValue(forKey: pane) == true { forget(pane) } }

    /// Ends a terminal, asking first. Agents are only detached, so they close without a question.
    func requestClose(_ pane: Pane) {
        if case .agent(let id) = pane, let a = store.agent(id), a.isNew, a.isIdle, let term = terminals[pane], Prompt.read(term) != .draft {
            // Nothing was ever said to it, so there's nothing to keep.
            close(pane)
            return DispatchQueue.global().async {
                guard AgentNote.load(a)?.isIdle == true, let s = a.sessionId, AgentMove.transcript(s, in: a.home).flatMap(AgentMove.lastMessage) == nil else { return }
                _ = try? Store.run(["stop", id], extra: a.environment)
                _ = try? Store.run(["rm", id], extra: a.environment)
                DispatchQueue.main.async { [weak self] in self?.store.refresh() }
            }
        }
        guard case .local(let id) = pane, let term = terminals[pane], let window else { return close(pane) }
        let busy = Self.hasChildren(Keeper.pid(id) ?? term.process.shellPid)
        let alert = NSAlert()
        alert.messageText = "End “\(store.locals.first { $0.id == id }?.title ?? "this terminal")”?"
        alert.informativeText = busy ? "Something is still running in it and will be stopped." : "Nothing is running in it, but what it shows will be gone."
        alert.addButton(withTitle: "End")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.close(pane) }
        }
    }

    private static func hasChildren(_ pid: pid_t) -> Bool {
        pid > 0 && proc_listchildpids(pid, nil, 0) > 0 && {
            var pids = [pid_t](repeating: 0, count: 64)
            return proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)) > 0
        }()
    }

    private func forget(_ pane: Pane, next: Pane? = nil) {
        terminals.removeValue(forKey: pane)?.removeFromSuperview()
        visited.removeAll { $0 == pane }
        held[pane] = nil
        store.opened.remove(pane)
        if case .local(let id) = pane {
            store.setArchived(pane, false)
            store.locals.removeAll { $0.id == id }
            extensions.refreshAll()
        }
        // Leaving agent view itself just restarts it, so there is always something on screen.
        if store.selection == pane {
            if let next = next ?? (pane == .home ? .home : nil) { open(next, byItself: true) } else { goBackToLast() }
        }
        store.refresh()
    }

    func newShell(in cwd: String?) { addLocal(cwd ?? NSHomeDirectory(), claude: false) }

    /// `ask` shows the choice of account even if one is remembered for the folder.
    func newClaude(in cwd: String?) { newClaude(in: cwd, ask: false) }
    func newClaude(in cwd: String?, ask: Bool) {
        if let cwd { return startClaude(in: cwd, ask: ask) }
        Accounts.load { _ in } // ready by the time you've picked a folder
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Start Claude"
        panel.message = "Choose the project folder for the new Claude session"
        if let window {
            panel.beginSheetModal(for: window) { [weak self] r in
                if r == .OK, let url = panel.url { self?.startClaude(in: url.path, ask: ask) }
            }
        }
    }

    func addLocal(_ cwd: String, claude: Bool, account: Account? = nil) {
        let s = LocalSession(id: UUID(), title: (cwd as NSString).lastPathComponent, cwd: cwd, isClaude: claude, account: account?.name)
        store.locals.append(s)
        if let account {
            launch(.local(s.id), "shift 2; \"$@\"" + Store.permissionFlag, extra: Accounts.command(account), cwd: cwd)
        } else {
            launch(.local(s.id), claude ? "\"$2\"" + Store.permissionFlag : nil, cwd: cwd)
        }
        show(.local(s.id))
    }

    /// A terminal running one particular Claude session.
    func addSession(_ title: String, _ command: [String], in cwd: String, account: Account?) -> Pane {
        let s = LocalSession(id: UUID(), title: title, cwd: cwd, isClaude: true, account: account?.name)
        store.locals.append(s)
        launch(.local(s.id), "shift 2; \"$@\"", extra: command, cwd: cwd)
        show(.local(s.id))
        return .local(s.id)
    }

    /// Runs one program for an extension. The pane closes when it finishes, and stays open if it fails.
    private func runInTerminal(_ title: String, _ command: [String]) {
        let s = LocalSession(id: UUID(), title: title, cwd: NSHomeDirectory(), isClaude: false)
        store.locals.append(s)
        launch(.local(s.id), "shift 2; \"$@\"", extra: command, cwd: nil)
        show(.local(s.id))
    }

    func stopAgent(_ agent: Agent) {
        let alert = NSAlert()
        alert.messageText = "Stop “\(agent.title)”?"
        alert.informativeText = "Any work in progress is interrupted. The conversation is kept."
        alert.addButton(withTitle: "Stop")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            DispatchQueue.global().async {
                let result = Result { try Store.run(["stop", agent.key], extra: agent.environment) }
                DispatchQueue.main.async {
                    if case .failure(let e) = result { NSAlert(error: e).runModal() }
                    self?.store.refresh()
                }
            }
        }
    }

    func send(_ text: String) { terminals[store.selection]?.send(txt: text) }

    // MARK: Wheel

    private func updateWheel() {
        wheel.config = extensions.wheel?.config
        var isClaude = false
        switch store.selection {
        case .agent: isClaude = true
        case .local(let id): isClaude = store.locals.first { $0.id == id }?.isClaude == true
        case .home: break
        }
        wheel.isHidden = wheel.config == nil || !isClaude
        if wheel.isHidden { wheel.close() }
    }

    private func screen(_ term: LocalProcessTerminalView) -> String {
        String(decoding: term.getBufferAsData(), as: UTF8.self)
    }

    private func wheelContent() -> WheelContent? {
        guard palette == nil, overlay == nil, let term = terminals[store.selection], let config = extensions.wheel?.config else { return nil }
        // Just the visible rows: the whole scrollback can be long, and this runs as the wheel opens.
        let text = term.visibleRowsText(0..<500).joined(separator: "\n"), answers = Question.answers(in: text)
        var group = Agent.Group.done, name = "Claude"
        if case .agent(let id) = store.selection, let a = store.agent(id) {
            (group, name) = (a.group, a.title)
        } else if text.suffix(1500).contains("esc to interrupt") {
            group = .working
        }
        if answers != nil { group = .needsYou }
        var items: [WheelItem] = []
        if config.answers != false {
            items = (answers ?? [:]).sorted { $0.key < $1.key }.prefix(5).map {
                WheelItem(title: $0.value, detail: "Answers \($0.key)", action: .answer($0.key, $0.value))
            }
        }
        items += config.options(group).map {
            WheelItem(title: $0.title, detail: $0.detail ?? $0.send ?? ($0.key == "escape" ? "Interrupts Claude" : ""), action: .option($0))
        }
        return WheelContent(heading: name, status: group.label, color: Color(nsColor: group.color), items: Array(items.prefix(8)))
    }

    private func choose(_ item: WheelItem) {
        guard let term = terminals[store.selection] else { return }
        switch item.action {
        case .answer(let n, let label):
            // The question may have changed while the wheel was open.
            guard Question.answers(in: screen(term))?[n] == label else { return NSSound.beep() }
            term.send(txt: "\(n)")
        case .option(let o):
            if o.key == "escape" {
                term.send(txt: "\u{1b}")
            } else if let text = o.send {
                say(text, to: term)
            } else if let e = extensions.wheel?.ext {
                extensions.perform(o, in: e)
            }
        }
    }

    /// Types and submits a message. A question on screen is dismissed first, since Return would answer it.
    private func say(_ text: String, to term: LocalProcessTerminalView) {
        let asking = Question.answers(in: screen(term)) != nil
        if asking { term.send(txt: "\u{1b}") }
        DispatchQueue.main.asyncAfter(deadline: .now() + (asking ? 0.6 : 0)) { [weak self, weak term] in
            guard let self, let term else { return }
            guard Question.answers(in: self.screen(term)) == nil else { return NSSound.beep() }
            term.send(txt: "\u{1b}[200~\(text)\u{1b}[201~")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak term] in term?.send(txt: "\r") }
        }
    }

    // MARK: Search

    private var palette: (view: NSView, model: PaletteModel)?
    /// Connections used for replies and renames.
    private let hidden = NSHashTable<LocalProcessTerminalView>.weakObjects()
    private var fitTimer: Timer?
    private(set) var overlay: (view: NSView, owner: AnyObject, closed: () -> Void, key: (NSEvent) -> Bool)?
    /// Agents already dealt with in this round of replies.
    var replied = Set<String>()

    func showPalette() {
        guard palette == nil, let root = window?.contentView else { return dismissPalette() }
        dismissOverlay()
        let model = PaletteModel(items: paletteItems())
        let view = NSHostingView(rootView: PaletteView(
            model: model,
            choose: { [weak self] in self?.choose($0) },
            dismiss: { [weak self] in self?.dismissPalette() }))
        view.frame = root.bounds
        view.autoresizingMask = [.width, .height]
        root.addSubview(view)
        palette = (view, model)
    }

    // MARK: Cards

    /// Shows a card over the window. `key` gets key presses first, and `closed` runs however it goes away.
    func present<V: View>(_ view: V, owner: AnyObject, closed: @escaping () -> Void, key: @escaping (NSEvent) -> Bool) {
        guard let root = window?.contentView else { return closed() }
        dismissPalette()
        dismissOverlay()
        wheel.close()
        let host = NSHostingView(rootView: view)
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        overlay = (host, owner, closed, key)
    }

    func dismissOverlay() {
        guard let o = overlay else { return }
        overlay = nil
        o.view.removeFromSuperview()
        o.closed()
        if let term = terminals[store.selection] { window?.makeFirstResponder(term) }
    }

    func overlayKey(_ e: NSEvent) -> Bool {
        guard let o = overlay, e.window === window else { return false }
        if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if e.keyCode == 53 { dismissOverlay(); return true }
        return o.key(e)
    }

    /// Attached to an agent but never shown, for reading its prompt and replying.
    func hiddenTerminal(attachedTo a: Agent) -> LocalProcessTerminalView {
        let term = LocalProcessTerminalView(frame: content.terminalFrame)
        // The same font, so it also has the same number of rows and columns (see fitHidden).
        style(term, Themes.shared.current)
        hidden.add(term)
        start(term, "\"$2\" attach \"$1\"", arg: a.key, cwd: a.cwd, login: false, env: a.environment, pauseOnError: false)
        return term
    }

    private func dismissPalette() {
        guard palette != nil else { return }
        palette?.view.removeFromSuperview()
        palette = nil
        if let term = terminals[store.selection] { window?.makeFirstResponder(term) }
    }

    private func choose(_ item: PaletteItem) {
        dismissPalette()
        item.run()
    }

    /// Handles the search's navigation keys. Returns true when the key was used.
    func paletteKey(_ e: NSEvent) -> Bool {
        guard let model = palette?.model else { return false }
        // Let an input method finish composing before Return or Escape means anything here.
        if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let ctrl = e.modifierFlags.contains(.control)
        switch (e.keyCode, ctrl) {
        case (53, _): dismissPalette()
        case (125, _), (45, true): model.move(1)   // down, ctrl-n
        case (126, _), (35, true): model.move(-1)  // up, ctrl-p
        case (36, _), (76, _):
            let r = model.results
            if r.indices.contains(model.selected) { choose(r[model.selected]) }
        default: return false
        }
        return true
    }

    private func paletteItems() -> [PaletteItem] {
        var items = store.ordered.enumerated().map { i, a in
            PaletteItem(id: a.key, title: a.title, detail: a.folder, group: a.group,
                        shortcut: i < 9 ? "⌘\(i + 1)" : "", run: { [weak self] in self?.open(.agent(a.key)) })
        }
        items += store.archivedAgents.map { a in
            PaletteItem(id: a.key, title: a.title, detail: "Archived", group: a.group, whenTyped: true, run: { [weak self] in self?.open(.agent(a.key)) })
        }
        items += store.locals.map { s in
            PaletteItem(id: s.id.uuidString, title: s.title, detail: "Terminal", icon: s.isClaude ? "sparkle" : "terminal",
                        run: { [weak self] in self?.open(.local(s.id)) })
        }
        func command(_ title: String, _ icon: String, _ key: String, _ run: @escaping () -> Void) {
            items.append(PaletteItem(id: title, title: title, icon: icon, shortcut: key, run: run))
        }
        command("Next Needing You", "bell", "⌘J") { [weak self] in self?.goNext(nil) }
        command("Reply to Waiting Agents", "arrowshape.turn.up.left", "⌘R") { [weak self] in self?.replyToWaiting(nil) }
        if case .agent(let id) = store.selection, let a = store.agent(id) {
            command("Rename \(a.title)", "pencil", "") { [weak self] in self?.startRename(id) }
        }
        if case .local(let id) = store.selection, let s = store.locals.first(where: { $0.id == id }) {
            command("Rename \(s.title)", "pencil", "") { [weak self] in self?.startRename(id.uuidString) }
        }
        command("Agent View", "square.grid.2x2", "⌘0") { [weak self] in self?.open(.home) }
        command("New Claude…", "plus", "⌘N") { [weak self] in self?.newClaude(in: nil) }
        command("New Shell", "terminal", "⌘T") { [weak self] in self?.newShell(in: nil) }
        if case .agent(let id) = store.selection, let a = store.agent(id) {
            command(store.pins.contains(id) ? "Unpin \(a.title)" : "Pin \(a.title)", "pin", "⌘D") { [weak self] in self?.store.togglePin(id) }
            command(store.isArchived(.agent(id)) ? "Take \(a.title) out of Archive" : "Archive \(a.title)", "archivebox", "⌘E") { [weak self] in self?.toggleArchive(.agent(id)) }
            if let cwd = a.cwd {
                command("New Claude in \(a.folder)", "plus", "") { [weak self] in self?.newClaude(in: cwd) }
                command("New Shell in \(a.folder)", "terminal", "") { [weak self] in self?.newShell(in: cwd) }
            }
        }
        if let title = UpdateButton.title(update, store) { command(title, "arrow.down.circle", "") { [weak self] in self?.updateOrRestart(nil) } }
        command("Toggle Sidebar", "sidebar.left", "⌘B") { [weak self] in self?.flipSidebar(nil) }
        command("Toggle Panel", "sidebar.right", "⌘I") { [weak self] in self?.flipPanel(nil) }
        for t in Themes.shared.all where t.id != Themes.shared.current.id {
            items.append(PaletteItem(id: "theme/\(t.id)", title: t.name, detail: t.movieURL == nil ? "Theme" : "Theme, can move", icon: "paintpalette", whenTyped: true,
                                     run: { Themes.shared.select(t.id) }))
        }
        if Themes.shared.current.movieURL != nil {
            items.append(PaletteItem(id: "theme/motion", title: Motion.isOn ? "Stop Background Motion" : "Allow Background Motion", detail: "Theme",
                                     icon: "wind", whenTyped: true, run: { Motion.isOn.toggle() }))
        }
        items.append(PaletteItem(id: "theme/picture", title: "Use a Picture as Background…", detail: "Theme", icon: "photo", whenTyped: true,
                                 run: { [weak self] in self?.usePicture(nil) }))
        for e in extensions.visible {
            command("Show \(extensions.title(e))", extensions.output[e.id]?.icon ?? "puzzlepiece.extension", "") { [weak self] in
                if self?.extensions.open != e.id { self?.extensions.toggle(panel: e.id) }
            }
            for option in (extensions.output[e.id]?.items ?? []).flatMap(\.choices)
            where option.active != true {
                items.append(PaletteItem(id: "\(e.id)/\(option.title)", title: option.title, detail: e.id, icon: "puzzlepiece.extension",
                                         run: { [weak self] in self?.extensions.perform(option, in: e) }))
            }
        }
        return items
    }

    // MARK: Menu actions

    @objc func search(_ s: Any?) { showPalette() }
    @objc func goForward(_ s: Any?) { step(1) }
    @objc func goBack(_ s: Any?) { step(-1) }
    /// Moves through the sidebar in the order it's shown.
    private func step(_ d: Int) {
        let panes = [Pane.home] + store.ordered.map { .agent($0.key) } + store.shownLocals.map { .local($0.id) }
        let i = panes.firstIndex(of: store.selection) ?? 0
        open(panes[(i + d + panes.count) % panes.count])
    }

    @objc func goHome(_ s: Any?) { open(.home) }
    @objc func goNext(_ s: Any?) { if let a = store.nextNeedingYou() { open(.agent(a.key)) } }
    @objc func goIndex(_ s: NSMenuItem) {
        let list = store.ordered
        if list.indices.contains(s.tag) { open(.agent(list[s.tag].key)) }
    }
    @objc func togglePin(_ s: Any?) { if case .agent(let id) = store.selection { store.togglePin(id) } }
    @objc func archiveCurrent(_ s: Any?) { if store.selection != .home { toggleArchive(store.selection) } }
    @objc func menuNewClaude(_ s: Any?) { newClaude(in: nil) }
    @objc func menuNewClaudeAs(_ s: Any?) { newClaude(in: nil, ask: true) }
    @objc func menuNewShell(_ s: Any?) { newShell(in: nil) }
    @objc func closePane(_ s: Any?) { if store.selection != .home { requestClose(store.selection) } }
    @objc func toggleBuddy(_ s: Any?) {
        Store.buddy.toggle()
        bar.fading.wake()
    }
    @objc func toggleSkipPermissions(_ s: Any?) {
        if !Store.skipPermissions {
            let alert = NSAlert()
            alert.messageText = "Skip permission prompts?"
            alert.informativeText = "New sessions will run commands and edit files without asking you first. "
                + "Only use this where you trust the project."
            alert.addButton(withTitle: "Skip Prompts")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Store.skipPermissions.toggle()
        // Agent view carries the mode, so restart it. Agents themselves are untouched.
        close(.home)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleBuddy) { item.state = Store.buddy ? .on : .off }
        if item.action == #selector(toggleSkipPermissions) { item.state = Store.skipPermissions ? .on : .off }
        return true
    }
    @objc func bigger(_ s: Any?) { setFont(fontSize + 1) }
    @objc func smaller(_ s: Any?) { setFont(fontSize - 1) }

    private func setFont(_ size: Double) {
        fontSize = min(max(size, 8), 32)
        UserDefaults.standard.set(fontSize, forKey: "fontSize")
        terminals.values.forEach { $0.font = Themes.shared.current.terminalFont(fontSize) }
    }

    // MARK: Terminal delegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            guard let pane = self.terminals.first(where: { $0.value === source })?.key else { return }
            if self.held[pane] != nil { self.held[pane] = true } else { self.forget(pane) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = Store()
    private let extensions = ExtensionHost()
    private var alerts: Alerts?
    private var main: MainController!
    private var accountsTimer: Timer?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        main = MainController(store: store, extensions: extensions)
        buildMenu()
        main.showWindow(nil)
        main.restoreTerminals()
        store.start()
        main.update.start()
        main.openLast()
        alerts = Alerts(extensions)
        extensions.start()
        store.$agents.receive(on: RunLoop.main).sink { [weak self] _ in
            let n = self?.store.needsYouCount ?? 0
            NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        }.store(in: &bag)
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let held = e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            if let store = self?.store, store.showNumbers != held { store.showNumbers = held }
            self?.optionHeld(e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option)
            if self?.main.window?.isKeyWindow == true { self?.main.wheel.modifiersChanged(e) }
            return e
        }
        // Shift-Return: newline in Claude's prompt instead of submit.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if self.main.paletteKey(e) || self.main.overlayKey(e) || self.main.wheel.handleKey(e) { return nil }
            guard e.keyCode == 36,
                  e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift,
                  self.main.window?.firstResponder is TerminalView else { return e }
            self.main.send("\u{1b}\r")
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidBecomeActive(_ n: Notification) {
        store.refresh()
        store.refreshAccounts()
        main.appBecameActive()
        extensions.checkPanel()
    }
    func applicationDidResignActive(_ n: Notification) {
        main.appResignedActive()
        store.showNumbers = false
        optionHeld(false)
    }
    /// Only after a moment, because Option is also used while typing.
    private func optionHeld(_ held: Bool) {
        accountsTimer?.invalidate()
        guard held else { if store.showAccounts { store.showAccounts = false }; return }
        accountsTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in self?.store.showAccounts = true }
    }
    /// Quitting with the full-width bar still up can leave the system's Control Strip missing.
    func applicationWillTerminate(_ n: Notification) { main.appResignedActive() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        main.showWindow(nil)
        return true
    }

    /// Background agents always survive quitting. Terminals do if you want them to.
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        let n = store.locals.count
        // Logging out or restarting ends them anyway, so don't hold that up with a question.
        let leaving = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        guard n > 0, !leaving else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = n == 1 ? "Keep your terminal running?" : "Keep your \(n) terminals running?"
        alert.informativeText = Keeper.helper == nil
            ? "They end when EasyClaude quits. Background agents keep running."
            : "They'll be here when you open EasyClaude again, until you restart the Mac. Background agents keep running either way."
        if Keeper.helper != nil { alert.addButton(withTitle: "Keep Running") }
        alert.addButton(withTitle: n == 1 ? "End It" : "End Them")
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        let answer = alert.runModal()
        if answer == .alertFirstButtonReturn, Keeper.helper != nil { return .terminateNow }
        if answer == (Keeper.helper == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
            main.endTerminals()
            return .terminateNow
        }
        return .terminateCancel
    }

    private func buildMenu() {
        let root = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let m = NSMenu(title: title)
            item.submenu = m
            root.addItem(item)
            return m
        }
        func add(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String, target: AnyObject? = nil, tag: Int = 0) {
            let i = m.addItem(withTitle: title, action: action, keyEquivalent: key)
            i.target = target
            i.tag = tag
        }
        let app = menu("EasyClaude")
        add(app, "Hide EasyClaude", #selector(NSApplication.hide(_:)), "h")
        add(app, "Quit EasyClaude", #selector(NSApplication.terminate(_:)), "q")

        let file = menu("File")
        add(file, "New Claude…", #selector(MainController.menuNewClaude), "n", target: main)
        add(file, "New Claude, Choose Account…", #selector(MainController.menuNewClaudeAs), "N", target: main)
        add(file, "New Shell", #selector(MainController.menuNewShell), "t", target: main)
        add(file, "Close or Detach", #selector(MainController.closePane), "w", target: main)

        let edit = menu("Edit")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let view = menu("View")
        add(view, "Toggle Sidebar", #selector(MainController.flipSidebar), "b", target: main)
        add(view, "Toggle Panel", #selector(MainController.flipPanel), "i", target: main)
        add(view, "Redraw Session", #selector(MainController.redrawSession), "", target: main)
        add(view, "Bigger", #selector(MainController.bigger), "=", target: main)
        add(view, "Smaller", #selector(MainController.smaller), "-", target: main)
        view.addItem(.separator())
        let themes = NSMenu(title: "Theme")
        themes.delegate = self
        view.addItem(withTitle: "Theme", action: nil, keyEquivalent: "").submenu = themes

        let agents = menu("Agents")
        add(agents, "Search…", #selector(MainController.search), "k", target: main)
        agents.addItem(.separator())
        add(agents, "Previous", #selector(MainController.goBack), "[", target: main)
        add(agents, "Next", #selector(MainController.goForward), "]", target: main)
        add(agents, "Agent View", #selector(MainController.goHome), "0", target: main)
        add(agents, "Next Needing You", #selector(MainController.goNext), "j", target: main)
        add(agents, "Reply to Waiting Agents", #selector(MainController.replyToWaiting), "r", target: main)
        add(agents, "Pin or Unpin", #selector(MainController.togglePin), "d", target: main)
        add(agents, "Archive or Take Out", #selector(MainController.archiveCurrent), "e", target: main)
        agents.addItem(.separator())
        add(agents, "Skip Permission Prompts", #selector(MainController.toggleSkipPermissions), "", target: main)
        add(agents, "Touch Bar Buddy", #selector(MainController.toggleBuddy), "", target: main)
        agents.addItem(.separator())
        for i in 0..<9 {
            add(agents, "Go to Agent \(i + 1)", #selector(MainController.goIndex(_:)), "\(i + 1)", target: main, tag: i)
        }
        menu("Extensions").delegate = self
        NSApp.mainMenu = root
    }

    /// The Extensions menu is rebuilt each time it opens, so it always matches the folder.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == "Theme" { return listThemes(menu) }
        for e in extensions.all {
            let i = menu.addItem(withTitle: e.id, action: #selector(toggleExtension(_:)), keyEquivalent: "")
            i.target = self
            i.state = extensions.isEnabled(e.id) ? .on : .off
            i.toolTip = extensions.errors[e.id]
        }
        if !extensions.all.isEmpty { menu.addItem(.separator()) }
        for e in extensions.enabled where extensions.output[e.id]?.settings == true {
            let i = menu.addItem(withTitle: "Edit \(e.id.capitalized) Settings…", action: #selector(editSettings(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = e.id
        }
        menu.addItem(withTitle: "Open Extensions Folder", action: #selector(openExtensions), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reload Extensions", action: #selector(reloadExtensions), keyEquivalent: "").target = self
    }
    private func listThemes(_ menu: NSMenu) {
        let themes = Themes.shared
        themes.reload()
        func add(_ t: Theme) {
            let i = menu.addItem(withTitle: t.name, action: #selector(MainController.chooseTheme(_:)), keyEquivalent: "")
            i.target = main
            i.representedObject = t.id
            i.state = t.id == themes.current.id ? .on : .off
            if t.id == "glass" { menu.addItem(.separator()) }
        }
        let moving = themes.all.filter { $0.movieURL != nil }
        themes.all.filter { $0.movieURL == nil }.forEach(add)
        if !moving.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Can Move", action: nil, keyEquivalent: "")
            moving.forEach(add)
            let i = menu.addItem(withTitle: "Allow Motion", action: #selector(MainController.toggleMotion(_:)), keyEquivalent: "")
            i.target = main
            i.state = Motion.isOn ? .on : .off
            i.toolTip = "Rests while you're in another app, on battery, or if your Mac is set to reduce motion."
        }
        for e in themes.errors { menu.addItem(withTitle: "⚠️ " + e, action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Use a Picture…", action: #selector(MainController.usePicture(_:)), keyEquivalent: "").target = main
        menu.addItem(withTitle: "Open Themes Folder", action: #selector(MainController.openThemes(_:)), keyEquivalent: "").target = main
    }
    @objc private func toggleExtension(_ i: NSMenuItem) { extensions.toggle(i.title) }
    @objc private func editSettings(_ i: NSMenuItem) {
        if let e = extensions.enabled.first(where: { $0.id == i.representedObject as? String }) { extensions.run("settings", in: e) }
    }
    @objc private func reloadExtensions() { extensions.reload() }
    @objc private func openExtensions() {
        try? FileManager.default.createDirectory(at: ExtensionHost.userFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(ExtensionHost.userFolder)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
