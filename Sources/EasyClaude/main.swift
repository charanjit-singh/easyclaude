import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// Keeps the visible terminal filling the pane, so Claude always learns its real width.
final class PaneView: NSView {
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
    }
    private func fit() {
        for v in subviews {
            let f = v is WheelView ? bounds : terminalFrame
            if v.frame != f { v.frame = f }
        }
    }
}

final class MainController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, SidebarActions, LocalProcessTerminalViewDelegate {
    let store: Store
    let extensions: ExtensionHost
    private let content = PaneView()
    let wheel = WheelView(frame: .zero)
    private var bag = Set<AnyCancellable>()
    private var sidebarPane: NSSplitViewItem?
    private var terminals: [Pane: LocalProcessTerminalView] = [:]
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
        let splitView = SeamlessSplitView()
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
        main.minimumThickness = 400
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        split.splitView.autosaveName = "EasyClaudeSplit"
        let backdrop = BackdropView()
        backdrop.autoresizingMask = [.width, .height]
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
        if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames EasyClaudeSplit") == nil {
            splitView.setPosition(250, ofDividerAt: 0)
        }
        window.center()
        window.setFrameAutosaveName("EasyClaudeMain")

        wheel.frame = content.bounds
        content.addSubview(wheel)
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
    @objc func flipSidebar(_ s: Any?) {
        // Not animated: every frame would resize the terminal and make Claude redraw.
        sidebarPane?.isCollapsed.toggle()
        window?.layoutIfNeeded()
    }

    // In full screen macOS draws the toolbar on its own opaque strip, which would break the single surface.
    func windowWillEnterFullScreen(_ n: Notification) { window?.toolbar?.isVisible = false }
    func windowDidExitFullScreen(_ n: Notification) { window?.toolbar?.isVisible = true }

    override func makeTouchBar() -> NSTouchBar? { bar.fallbackBar }
    func appBecameActive() { bar.appBecameActive() }
    func appResignedActive() {
        bar.appResignedActive()
        wheel.close()
    }

    // MARK: Panes

    func open(_ pane: Pane) {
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
                launch(pane, "\"$2\" attach \"$1\"", arg: id, cwd: store.agent(id)?.cwd, login: false)
            case .local:
                return
            }
        }
        show(pane)
    }

    /// The last few non-empty rows on screen, where Claude draws its prompt and key hints.
    private static func footer(of view: LocalProcessTerminalView) -> String {
        String(decoding: view.getBufferAsData(), as: UTF8.self)
            .split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(5).joined(separator: "\n")
    }

    private func show(_ pane: Pane) {
        guard let term = terminals[pane] else { return }
        if term.superview !== content {
            content.subviews.filter { $0 !== wheel }.forEach { $0.removeFromSuperview() }
            term.frame = content.terminalFrame
            content.addSubview(term, positioned: .below, relativeTo: wheel)
        }
        window?.makeFirstResponder(term)
        store.selection = pane
        updateTitle()
    }

    private func updateTitle() {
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
    private func launch(_ pane: Pane, _ command: String?, arg: String = "", extra: [String] = [], cwd: String?, login: Bool = true) {
        let term = LocalProcessTerminalView(frame: content.terminalFrame)
        term.processDelegate = self
        term.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        term.nativeBackgroundColor = Self.background
        term.backgroundOpacity = 0 // the window's glass shows through
        term.nativeForegroundColor = NSColor(white: 0.9, alpha: 1)
        term.optionAsMetaKey = true
        terminals[pane] = term
        store.opened.insert(pane)

        var dir = cwd ?? NSHomeDirectory()
        if !FileManager.default.fileExists(atPath: dir) { dir = NSHomeDirectory() }
        let args = command.map {
            [login ? "-lic" : "-fc", "\($0) || { print; read -sk '?Exited with an error. Press any key to close.' }", "zsh", arg, Store.claudePath] + extra
        } ?? ["-li"]
        term.startProcess(executable: "/bin/zsh", args: args,
                          environment: Store.environment.map { "\($0.key)=\($0.value)" },
                          execName: nil, currentDirectory: dir)
    }

    func close(_ pane: Pane) {
        guard let term = terminals[pane] else { return }
        term.processDelegate = nil
        term.terminate()
        forget(pane)
    }

    /// Kills a terminal, asking first only when a program is still running in it.
    func requestClose(_ pane: Pane) {
        guard case .local = pane, let term = terminals[pane], let window,
              Self.hasChildren(term.process.shellPid) else { return close(pane) }
        let alert = NSAlert()
        alert.messageText = "Kill this terminal?"
        alert.informativeText = "Something is still running in it and will be ended."
        alert.addButton(withTitle: "Kill")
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

    private func forget(_ pane: Pane) {
        terminals.removeValue(forKey: pane)?.removeFromSuperview()
        store.opened.remove(pane)
        if case .local(let id) = pane {
            store.locals.removeAll { $0.id == id }
            extensions.refreshAll()
        }
        // Leaving agent view itself just restarts it, so there is always something on screen.
        if store.selection == pane { open(.home) }
        store.refresh()
    }

    func newShell(in cwd: String?) { addLocal(cwd ?? NSHomeDirectory(), claude: false) }

    func newClaude(in cwd: String?) {
        if let cwd { return addLocal(cwd, claude: true) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Start Claude"
        panel.message = "Choose the project folder for the new Claude session"
        if let window {
            panel.beginSheetModal(for: window) { [weak self] r in
                if r == .OK, let url = panel.url { self?.addLocal(url.path, claude: true) }
            }
        }
    }

    private func addLocal(_ cwd: String, claude: Bool) {
        let s = LocalSession(id: UUID(), title: (cwd as NSString).lastPathComponent, cwd: cwd, isClaude: claude)
        store.locals.append(s)
        launch(.local(s.id), claude ? "\"$2\"" + Store.permissionFlag : nil, cwd: cwd)
        show(.local(s.id))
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
                let result = Result { try Store.run(["stop", agent.key]) }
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
        guard palette == nil, let term = terminals[store.selection], let config = extensions.wheel?.config else { return nil }
        let text = screen(term), answers = Question.answers(in: text)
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

    func showPalette() {
        guard palette == nil, let root = window?.contentView else { return dismissPalette() }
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

    private func dismissPalette() {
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
        items += store.locals.map { s in
            PaletteItem(id: s.id.uuidString, title: s.title, detail: "Terminal", icon: s.isClaude ? "sparkle" : "terminal",
                        run: { [weak self] in self?.open(.local(s.id)) })
        }
        func command(_ title: String, _ icon: String, _ key: String, _ run: @escaping () -> Void) {
            items.append(PaletteItem(id: title, title: title, icon: icon, shortcut: key, run: run))
        }
        command("Next Needing You", "bell", "⌘J") { [weak self] in self?.goNext(nil) }
        command("Agent View", "square.grid.2x2", "⌘0") { [weak self] in self?.open(.home) }
        command("New Claude…", "plus", "⌘N") { [weak self] in self?.newClaude(in: nil) }
        command("New Shell", "terminal", "⌘T") { [weak self] in self?.newShell(in: nil) }
        if case .agent(let id) = store.selection, let a = store.agent(id) {
            command(store.pins.contains(id) ? "Unpin \(a.title)" : "Pin \(a.title)", "pin", "⌘D") { [weak self] in self?.store.togglePin(id) }
            if let cwd = a.cwd {
                command("New Claude in \(a.folder)", "plus", "") { [weak self] in self?.newClaude(in: cwd) }
                command("New Shell in \(a.folder)", "terminal", "") { [weak self] in self?.newShell(in: cwd) }
            }
        }
        command("Toggle Sidebar", "sidebar.left", "⌘B") { [weak self] in self?.flipSidebar(nil) }
        for e in extensions.enabled {
            for option in (extensions.output[e.id]?.items ?? []).flatMap({ $0.options ?? [] }).flatMap(\.choices)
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
        let panes = [Pane.home] + store.ordered.map { .agent($0.key) } + store.locals.map { .local($0.id) }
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
    @objc func menuNewClaude(_ s: Any?) { newClaude(in: nil) }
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
        let current = store.selection
        close(.home)
        if current != .home { open(current) }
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
        terminals.values.forEach { $0.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular) }
    }

    // MARK: Terminal delegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            if let pane = self.terminals.first(where: { $0.value === source })?.key { self.forget(pane) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = Store()
    private let extensions = ExtensionHost()
    private var main: MainController!
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        main = MainController(store: store, extensions: extensions)
        buildMenu()
        main.showWindow(nil)
        main.open(.home)
        store.start()
        extensions.start()
        store.$agents.receive(on: RunLoop.main).sink { [weak self] _ in
            let n = self?.store.needsYouCount ?? 0
            NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        }.store(in: &bag)
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let held = e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            if let store = self?.store, store.showNumbers != held { store.showNumbers = held }
            if self?.main.window?.isKeyWindow == true { self?.main.wheel.modifiersChanged(e) }
            return e
        }
        // Shift-Return: newline in Claude's prompt instead of submit.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if self.main.paletteKey(e) || self.main.wheel.handleKey(e) { return nil }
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
        main.appBecameActive()
    }
    func applicationDidResignActive(_ n: Notification) {
        main.appResignedActive()
        store.showNumbers = false
    }
    /// Quitting with the full-width bar still up can leave the system's Control Strip missing.
    func applicationWillTerminate(_ n: Notification) { main.appResignedActive() }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        main.showWindow(nil)
        return true
    }

    /// Background agents survive quitting; terminals started here do not.
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        guard !store.locals.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit and end \(store.locals.count) open terminal(s)?"
        alert.informativeText = "Background agents keep running. Only sessions listed under Terminals are ended."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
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
        add(file, "New Shell", #selector(MainController.menuNewShell), "t", target: main)
        add(file, "Close or Detach", #selector(MainController.closePane), "w", target: main)

        let edit = menu("Edit")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let view = menu("View")
        add(view, "Toggle Sidebar", #selector(MainController.flipSidebar), "b", target: main)
        add(view, "Bigger", #selector(MainController.bigger), "=", target: main)
        add(view, "Smaller", #selector(MainController.smaller), "-", target: main)

        let agents = menu("Agents")
        add(agents, "Search…", #selector(MainController.search), "k", target: main)
        agents.addItem(.separator())
        add(agents, "Previous", #selector(MainController.goBack), "[", target: main)
        add(agents, "Next", #selector(MainController.goForward), "]", target: main)
        add(agents, "Agent View", #selector(MainController.goHome), "0", target: main)
        add(agents, "Next Needing You", #selector(MainController.goNext), "j", target: main)
        add(agents, "Pin or Unpin", #selector(MainController.togglePin), "d", target: main)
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
