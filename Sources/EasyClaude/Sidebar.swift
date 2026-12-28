import SwiftUI

protocol SidebarActions: AnyObject {
    func open(_ pane: Pane)
    func close(_ pane: Pane)
    func requestClose(_ pane: Pane)
    func newShell(in cwd: String?)
    func newClaude(in cwd: String?)
    func stopAgent(_ agent: Agent)
    func moveAgent(_ id: String, to account: Account?)
    func toggleArchive(_ pane: Pane)
    func showPalette()
    func showReply(_ id: String)
    func startRename(_ id: String)
    func rename(_ id: String, to name: String?)
    func rename(terminal id: UUID, to name: String?)
}

struct Sidebar: View {
    @ObservedObject var store: Store
    let extensions: ExtensionHost
    weak var actions: SidebarActions?
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }
    @Namespace private var glass

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 1) {
                    CommandRow(title: "Search", icon: "magnifyingglass", keys: "⌘K", help: "Search agents and commands") { actions?.showPalette() }
                    row(.home, "Agent view", icon: "square.grid.2x2")
                    CommandRow(title: store.starting ? "Starting Claude…" : "New Claude", icon: "plus", keys: "⌘N", help: "New Claude in a folder") { actions?.newClaude(in: nil) }
                    CommandRow(title: "New shell", icon: "terminal", keys: "⌘T", help: "New shell") { actions?.newShell(in: nil) }
                    section("Pinned", store.pinned)
                    // Claude in a terminal is on its way to becoming an agent, so it sits with them.
                    let claudes = store.shownLocals.filter(\.isClaude), shells = store.shownLocals.filter { !$0.isClaude }
                    ForEach(Agent.Group.allCases, id: \.self) { g in section(g.label, store.unpinned(g), g == .done ? claudes : []) }
                    if !shells.isEmpty {
                        header("Terminals", shells.count)
                        ForEach(shells.filter { isShown(.local($0.id), in: "Terminals") }, id: \.id) { terminal($0) }
                    }
                    let agents = store.archivedAgents, locals = store.archivedLocals
                    if agents.count + locals.count > 0 {
                        header("Archived", agents.count + locals.count)
                        ForEach(agents.filter { isShown(.agent($0.key), in: "Archived") }, id: \.key) { agent($0) }
                        ForEach(locals.filter { isShown(.local($0.id), in: "Archived") }, id: \.id) { terminal($0) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 16)
                .animation(.spring(response: 0.32, dampingFraction: 0.8), value: store.selection)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: store.ordered.map(\.key) + store.archive)
            }
            // Fade rows out at the bottom instead of cutting them with a line.
            .mask(VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
            })
            if let e = store.error {
                Text(e).font(theme.font(11)).foregroundColor(.orange).padding(.horizontal, 18).padding(.bottom, 8)
            }
            ExtensionStrip(host: extensions).padding(.bottom, 10)
        }
        .background { if let fill = theme.sidebar { Rectangle().fill(fill.ui) } }
        .foregroundColor(theme.look == .glass ? nil : theme.ink)
        .environment(\.colorScheme, theme.scheme)
    }

    private func number(_ a: Agent) -> String? {
        guard store.showNumbers, let i = store.ordered.firstIndex(where: { $0.key == a.key }), i < 9 else { return nil }
        return "⌘\(i + 1)"
    }

    private func header(_ title: String, _ count: Int) -> some View {
        GroupHeader(title: title, count: count, collapsed: store.collapsed.contains(title)) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { store.toggleCollapsed(title) }
        }
    }

    /// A closed group still shows the agent you're looking at, so the selection never disappears.
    private func isShown(_ pane: Pane, in title: String) -> Bool {
        !store.collapsed.contains(title) || store.selection == pane
    }

    private func row(_ pane: Pane, _ title: String, detail: String? = nil, account: String? = nil, isOther: Bool = true, icon: String? = nil,
                     group: Agent.Group? = nil, asleep: Bool = false, buttonIcon: String? = nil, buttonHelp: String = "",
                     onReply: (() -> Void)? = nil, onRename: (() -> Void)? = nil, onButton: @escaping () -> Void = {}) -> some View {
        Row(title: title, detail: store.showAccounts ? account.map(Account.label) ?? detail : detail, account: account, isOther: isOther, detailFirst: store.showAccounts && account != nil, icon: icon, group: group, asleep: asleep,
            selected: store.selection == pane, glass: glass,
            buttonIcon: buttonIcon, buttonHelp: buttonHelp,
            onReply: onReply, onRename: onRename, onButton: onButton, onOpen: { actions?.open(pane) })
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [Agent], _ claudes: [LocalSession] = []) -> some View {
        if list.count + claudes.count > 0 {
            header(title, list.count + claudes.count)
            ForEach(claudes.filter { isShown(.local($0.id), in: title) }, id: \.id) { terminal($0) }
            ForEach(list.filter { isShown(.agent($0.key), in: title) }, id: \.key) { agent($0) }
        }
    }

    @ViewBuilder
    private func agent(_ a: Agent) -> some View {
        let pane = Pane.agent(a.key), isArchived = store.isArchived(pane)
        let isPinned = store.pins.contains(a.key)
        if store.editing == a.key {
            NameField(name: a.title) { actions?.rename(a.key, to: $0) }
        } else {
        row(pane, a.title, detail: store.moving.contains(a.key) ? "moving…" : number(a) ?? (a.cwd == NSHomeDirectory() ? "~" : a.folder), account: a.account, isOther: a.home != nil, group: a.group, asleep: a.isAsleep,
            buttonIcon: isArchived ? "tray.and.arrow.up" : isPinned ? "pin.slash" : "pin",
            buttonHelp: isArchived ? "Take out of archive" : isPinned ? "Unpin" : "Pin",
            onReply: a.group == .needsYou ? { actions?.showReply(a.key) } : nil,
            onRename: { actions?.startRename(a.key) },
            onButton: { if isArchived { actions?.toggleArchive(pane) } else { store.togglePin(a.key) } })
        .contextMenu {
            Button("Reply…") { actions?.showReply(a.key) }
            Button("Rename…") { actions?.startRename(a.key) }
            Button(isPinned ? "Unpin" : "Pin") { store.togglePin(a.key) }
            Button(isArchived ? "Take Out of Archive" : "Archive") { actions?.toggleArchive(pane) }
            if isPinned {
                Button("Move Up") { store.movePin(a.key, by: -1) }
                Button("Move Down") { store.movePin(a.key, by: 1) }
            }
            Divider()
            if let cwd = a.cwd {
                Button("New Claude Here") { actions?.newClaude(in: cwd) }
                Button("New Shell Here") { actions?.newShell(in: cwd) }
                Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: cwd)) }
            }
            Divider()
            if store.opened.contains(pane) {
                Button("Detach (keeps running)") { actions?.close(pane) }
            }
            let others = MainController.destinations(a, store.accounts)
            if !others.isEmpty || a.home != nil {
                Menu("Move to Another Account") {
                    if a.home != nil {
                        let main = store.accounts.first { $0.active == true }
                        Button("Back to Main Account" + (main.map { " (\($0.name))" } ?? "") + "…") { actions?.moveAgent(a.key, to: nil) }
                        if !others.isEmpty { Divider() }
                    }
                    ForEach(others, id: \.key) { to in
                        Button(to.name + (to.used.map { " (\(Int($0))% used)" } ?? "") + "…") { actions?.moveAgent(a.key, to: to) }
                    }
                }
            }
            if a.pid != nil { Button("Stop Agent…") { actions?.stopAgent(a) } }
        }
        }
    }

    @ViewBuilder
    private func terminal(_ s: LocalSession) -> some View {
        let pane = Pane.local(s.id)
        if store.editing == s.id.uuidString {
            NameField(name: s.title) { actions?.rename(terminal: s.id, to: $0) }
        } else {
            row(pane, s.isClaude && s.title == (s.cwd as NSString).lastPathComponent ? "New Claude" : s.title, account: s.account, icon: s.isClaude ? "sparkle" : "terminal",
                buttonIcon: "xmark", buttonHelp: "End terminal (⌘W)",
                onRename: { actions?.startRename(s.id.uuidString) },
                onButton: { actions?.requestClose(pane) })
            .contextMenu {
                Button("Rename…") { actions?.startRename(s.id.uuidString) }
                Button(store.isArchived(pane) ? "Take Out of Archive" : "Archive") { actions?.toggleArchive(pane) }
                Button("End Terminal…") { actions?.requestClose(pane) }
            }
        }
    }
}

/// Edits a name in place. Return saves, Escape or clicking elsewhere cancels.
private struct NameField: View {
    @State var name: String
    let done: (String?) -> Void
    @State private var finished = false
    @FocusState private var focused: Bool
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current
        TextField("Name", text: $name)
            .textFieldStyle(.plain)
            .font(theme.font(13))
            .focused($focused)
            .padding(.leading, 32).padding(.trailing, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: theme.radius(10), style: .continuous).fill(theme.ink.opacity(0.12)))
            .onSubmit { finish(name) }
            .onExitCommand { finish(nil) }
            .onChange(of: focused) { if !$0 { finish(nil) } }
            .onAppear { DispatchQueue.main.async { focused = true } }
    }
    private func finish(_ name: String?) {
        guard !finished else { return }
        finished = true
        done(name)
    }
}

private struct GroupHeader: View {
    let title: String
    let count: Int
    let collapsed: Bool
    let toggle: () -> Void
    @State private var hover = false
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .opacity(hover || collapsed ? 1 : 0)
                Spacer()
                if collapsed { Text("\(count)").monospacedDigit() }
            }
            .font(themes.current.font(11, .medium))
            .foregroundColor(themes.current.ink.opacity(themes.current.faint(hover ? 0.6 : 0.38)))
            .padding(.leading, 9)
            .padding(.trailing, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(title), \(count)")
        .accessibilityHint(collapsed ? "Expands the group" : "Collapses the group")
    }
}

/// Something to do rather than somewhere to go, so it's never selected.
private struct CommandRow: View {
    let title: String, icon: String, keys: String, help: String
    let action: () -> Void
    @State private var hover = false
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let theme = themes.current
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 11)).foregroundColor(theme.ink.opacity(theme.faint(0.7))).frame(width: 16, height: 16)
                Text(title).font(theme.font(13)).foregroundColor(theme.ink.opacity(hover ? 1 : 0.8)).lineLimit(1)
                Spacer(minLength: 6)
                Text(keys).font(theme.font(11)).foregroundColor(theme.ink.opacity(theme.faint(0.3)))
            }
            .padding(.leading, 9).padding(.trailing, 10)
            .frame(height: 30)
            .background { if hover { RoundedRectangle(cornerRadius: theme.radius(10), style: .continuous).fill(theme.ink.opacity(0.07)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("\(help) (\(keys))")
    }
}

private struct Row: View {
    let title: String
    let detail: String?
    let account: String?
    /// On another account than the one in use, which is worth pointing out.
    let isOther: Bool
    /// Shorten the title rather than leave the detail out.
    let detailFirst: Bool
    let icon: String?
    let group: Agent.Group?
    let asleep: Bool
    let selected: Bool
    let glass: Namespace.ID
    let buttonIcon: String?
    let buttonHelp: String
    let onReply: (() -> Void)?
    let onRename: (() -> Void)?
    let onButton: () -> Void
    let onOpen: () -> Void
    @State private var hover = false
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }
    private var ink: Color { selected ? theme.selectedInk : theme.ink }

    private var brightness: Double { selected || hover || group == .needsYou ? 1 : group == .done ? 0.55 : 0.8 }

    var body: some View {
        HStack(spacing: 7) {
            Group {
                if let icon { Image(systemName: icon).font(.system(size: 11)).foregroundColor(ink.opacity(theme.faint(0.7))) }
                if let group { StatusDot(group: group, asleep: asleep) }
            }
            .frame(width: 16, height: 16)
            Text(title)
                .font(theme.font(13, selected ? .semibold : .regular))
                .foregroundColor(ink.opacity(theme.look == .glass ? brightness : max(brightness, 0.75)))
                .lineLimit(1)
                .layoutPriority(detailFirst ? 0 : 1)
            Spacer(minLength: 6)
            if hover, !detailFirst, let buttonIcon {
                if let account, isOther {
                    Text(Account.label(account)).font(theme.font(11)).lineLimit(1).foregroundColor(ink.opacity(theme.faint(0.5)))
                }
                if let onReply { button("arrowshape.turn.up.left", "Reply without opening", onReply) }
                if let onRename { button("pencil", "Rename", onRename) }
                button(buttonIcon, buttonHelp, onButton)
            } else if detailFirst, let detail {
                Text(detail).font(theme.font(11)).foregroundColor(ink.opacity(theme.faint(0.5))).fixedSize()
            } else if let detail, detail != title {
                // Show the folder whole or not at all.
                ViewThatFits(in: .horizontal) {
                    Text(detail).font(theme.font(11)).foregroundColor(ink.opacity(theme.faint(0.3))).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, hover && !detailFirst && buttonIcon != nil ? 6 : 10)
        .frame(height: 30)
        .background {
            if selected {
                Color.clear.themedSelection(10).matchedGeometryEffect(id: "selection", in: glass)
            } else if hover {
                RoundedRectangle(cornerRadius: theme.radius(10), style: .continuous).fill(theme.ink.opacity(0.07))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hover = $0 }
        .help((detail.map { "\(title) in \($0)" } ?? title) + (account.map { "\nAccount: \($0)" } ?? ""))
    }

    private func button(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .medium))
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(ink.opacity(theme.faint(0.6)))
        .help(help)
        .accessibilityLabel(help)
    }
}
