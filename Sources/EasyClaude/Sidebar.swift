import SwiftUI

protocol SidebarActions: AnyObject {
    func open(_ pane: Pane)
    func close(_ pane: Pane)
    func requestClose(_ pane: Pane)
    func newShell(in cwd: String?)
    func newClaude(in cwd: String?)
    func stopAgent(_ agent: Agent)
}

struct Sidebar: View {
    @ObservedObject var store: Store
    weak var actions: SidebarActions?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Row(title: "Agent view", subtitle: nil, icon: "square.grid.2x2", dot: nil,
                        selected: store.selection == .home, opened: false, pinned: nil,
                        onPin: {}, onOpen: { actions?.open(.home) })

                    section("Pinned", store.pinned)
                    ForEach(Agent.Group.allCases, id: \.self) { g in
                        section(g.label, store.unpinned(g))
                    }
                    if !store.locals.isEmpty {
                        header("Terminals", store.locals.count)
                        ForEach(store.locals, id: \.id) { s in
                            let pane = Pane.local(s.id)
                            Row(title: s.title, subtitle: (s.cwd as NSString).abbreviatingWithTildeInPath,
                                icon: s.isClaude ? "sparkle" : "terminal", dot: nil,
                                selected: store.selection == pane, opened: false, pinned: nil,
                                onPin: {}, onOpen: { actions?.open(pane) },
                                onKill: { actions?.requestClose(pane) })
                            .contextMenu { Button("Kill Terminal") { actions?.requestClose(pane) } }
                        }
                    }
                }
                .padding(8)
            }
            if let e = store.error {
                Text(e).font(.caption).foregroundColor(.red).padding(8)
            }
            Divider()
            HStack {
                Button { actions?.newClaude(in: nil) } label: { Label("Claude", systemImage: "plus") }
                    .help("New Claude in a folder (⌘N)")
                Button { actions?.newShell(in: nil) } label: { Label("Shell", systemImage: "terminal") }
                    .help("New shell (⌘T)")
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }

    private func header(_ title: String, _ count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
        }
        .font(.caption.weight(.semibold))
        .foregroundColor(.secondary)
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [Agent]) -> some View {
        if !list.isEmpty {
            header(title, list.count)
            ForEach(list, id: \.key) { a in
                let pane = Pane.agent(a.key)
                let isPinned = store.pins.contains(a.key)
                Row(title: a.title, subtitle: a.folder, icon: nil, dot: Color(nsColor: a.group.color),
                    selected: store.selection == pane, opened: store.opened.contains(pane), pinned: isPinned,
                    onPin: { store.togglePin(a.key) }, onOpen: { actions?.open(pane) })
                .contextMenu {
                    Button(isPinned ? "Unpin" : "Pin") { store.togglePin(a.key) }
                    if isPinned {
                        Button("Move Up") { store.movePin(a.key, by: -1) }
                        Button("Move Down") { store.movePin(a.key, by: 1) }
                    }
                    Divider()
                    if let cwd = a.cwd {
                        Button("New Claude Here") { actions?.newClaude(in: cwd) }
                        Button("New Shell Here") { actions?.newShell(in: cwd) }
                        Button("Show Folder in Finder") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: cwd))
                        }
                    }
                    Divider()
                    if store.opened.contains(pane) {
                        Button("Detach (keeps running)") { actions?.close(pane) }
                    }
                    Button("Stop Agent…") { actions?.stopAgent(a) }
                }
            }
        }
    }
}

private struct Row: View {
    let title: String
    let subtitle: String?
    let icon: String?
    let dot: Color?
    let selected: Bool
    let opened: Bool
    let pinned: Bool?
    let onPin: () -> Void
    let onOpen: () -> Void
    var onKill: (() -> Void)?
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon { Image(systemName: icon).font(.system(size: 11)) }
                if let dot { Circle().fill(dot).frame(width: 8, height: 8) }
            }
            .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).fontWeight(opened || selected ? .semibold : .regular)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let onKill, hover || selected {
                Button(action: onKill) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help("Kill terminal (⌘W)")
                .accessibilityLabel("Kill terminal")
            }
            if let pinned, pinned || hover {
                Button(action: onPin) {
                    Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help(pinned ? "Unpin" : "Pin")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(selected ? Color.accentColor.opacity(0.3) : hover ? Color.primary.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hover = $0 }
        .help(title)
    }
}
