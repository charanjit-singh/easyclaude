import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// Keeps the visible terminal filling the pane, so Claude always learns its real width.
final class PaneView: NSView {
    var terminalFrame: NSRect { bounds.insetBy(dx: 8, dy: 6) }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }
    override func layout() {
        super.layout()
        fit()
    }
    private func fit() {
        for v in subviews where v.frame != terminalFrame { v.frame = terminalFrame }
    }
}

final class MainController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, SidebarActions, LocalProcessTerminalViewDelegate {
    let store: Store
    private let content = PaneView()
    private var sidebarPane: NSSplitViewItem?
    private var terminals: [Pane: LocalProcessTerminalView] = [:]
    private var fontSize = UserDefaults.standard.object(forKey: "fontSize") as? Double ?? 13
    private lazy var bar = TouchBarController(
        store: store, open: { [weak self] in self?.open($0) }, send: { [weak self] in self?.send($0) })

    init(store: Store) {
        self.store = store
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "EasyClaude"
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 640, height: 360)
        window.tabbingMode = .disallowed
        window.delegate = self

        let split = NSSplitViewController()
        let side = NSSplitViewItem(sidebarWithViewController:
            NSHostingController(rootView: Sidebar(store: store, actions: self)))
        side.minimumThickness = 190
        side.maximumThickness = 380
        let mainVC = NSViewController()
        content.wantsLayer = true
        content.layer?.backgroundColor = Self.background.cgColor
        mainVC.view = content
        let main = NSSplitViewItem(viewController: mainVC)
        main.minimumThickness = 400
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        split.splitView.autosaveName = "EasyClaudeSplit"
        side.canCollapse = true
        sidebarPane = side
        window.contentViewController = split
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.setContentSize(NSSize(width: 1240, height: 780))
        window.center()
        window.setFrameAutosaveName("EasyClaudeMain")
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

    override func makeTouchBar() -> NSTouchBar? { bar.fallbackBar }
    func appBecameActive() { bar.appBecameActive() }
    func appResignedActive() { bar.appResignedActive() }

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
            content.subviews.forEach { $0.removeFromSuperview() }
            term.frame = content.terminalFrame
            content.addSubview(term)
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
    private func launch(_ pane: Pane, _ command: String?, arg: String = "", cwd: String?, login: Bool = true) {
        let term = LocalProcessTerminalView(frame: content.terminalFrame)
        term.processDelegate = self
        term.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        term.nativeBackgroundColor = Self.background
        term.nativeForegroundColor = NSColor(white: 0.9, alpha: 1)
        term.optionAsMetaKey = true
        terminals[pane] = term
        store.opened.insert(pane)

        var dir = cwd ?? NSHomeDirectory()
        if !FileManager.default.fileExists(atPath: dir) { dir = NSHomeDirectory() }
        let args = command.map {
            [login ? "-lic" : "-fc", "\($0) || { print; read -sk '?Exited with an error. Press any key to close.' }", "zsh", arg, Store.claudePath]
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
        if case .local(let id) = pane { store.locals.removeAll { $0.id == id } }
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

    // MARK: Menu actions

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

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = Store()
    private var main: MainController!
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        main = MainController(store: store)
        buildMenu()
        main.showWindow(nil)
        main.open(.home)
        store.start()
        store.$agents.receive(on: RunLoop.main).sink { [weak self] _ in
            let n = self?.store.needsYouCount ?? 0
            NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        }.store(in: &bag)
        // Shift-Return: newline in Claude's prompt instead of submit.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 36,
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
    func applicationDidResignActive(_ n: Notification) { main.appResignedActive() }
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
        add(agents, "Agent View", #selector(MainController.goHome), "0", target: main)
        add(agents, "Next Needing You", #selector(MainController.goNext), "j", target: main)
        add(agents, "Pin or Unpin", #selector(MainController.togglePin), "d", target: main)
        agents.addItem(.separator())
        add(agents, "Skip Permission Prompts", #selector(MainController.toggleSkipPermissions), "", target: main)
        agents.addItem(.separator())
        for i in 0..<9 {
            add(agents, "Go to Agent \(i + 1)", #selector(MainController.goIndex(_:)), "\(i + 1)", target: main, tag: i)
        }
        NSApp.mainMenu = root
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
