import AppKit
import SwiftUI

/// What an extension prints. See docs/EXTENSIONS.md.
struct ExtensionOutput: Decodable, Equatable {
    struct Option: Decodable, Equatable {
        let title: String
        var detail: String?
        var active: Bool?
        var disabled: Bool?
        var action: String?
        var confirm: String?
        /// A program and its arguments, run in a new terminal pane.
        var terminal: [String]?
        /// Text to send to the session you're looking at.
        var send: String?
        /// Opens another page in the panel.
        var page: String?
        var icon: String?
        /// Wheel only: "escape" interrupts Claude.
        var key: String?
        /// A submenu.
        var options: [Option]?

        var isDivider: Bool { title == "-" }
        var isRunnable: Bool { (action != nil || send != nil || page != nil || terminal?.isEmpty == false) && disabled != true }
        /// Everything that can be chosen, with submenus opened up.
        var choices: [Option] { disabled == true ? [] : options.map { $0.flatMap(\.choices) } ?? (isRunnable ? [self] : []) }
    }
    /// One thing to draw. `type` decides which of these matter.
    struct Item: Decodable, Equatable {
        var type = "text"
        var label = ""
        var detail, note, icon, color: String?
        var value: Double?
        var active, disabled, collapsed: Bool?
        var options: [Option]?
        var items: [Item]?
        // What clicking it does
        var action, send, page, confirm: String?
        var terminal: [String]?
        // Content
        var text, language, path: String?
        var values: [Double]?

        private enum CodingKeys: String, CodingKey {
            case type, label, detail, note, icon, color, value, active, disabled, collapsed, options, items
            case action, send, page, confirm, terminal, text, language, path, values
        }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys) throws -> T? { try c.decodeIfPresent(T.self, forKey: k) }
            type = try get(.type) ?? "text"
            label = try get(.label) ?? ""
            (detail, note, icon, color) = (try get(.detail), try get(.note), try get(.icon), try get(.color))
            (value, active, disabled, collapsed) = (try get(.value), try get(.active), try get(.disabled), try get(.collapsed))
            (options, items) = (try get(.options), try get(.items))
            (action, send, page, confirm, terminal) = (try get(.action), try get(.send), try get(.page), try get(.confirm), try get(.terminal))
            (text, language, path, values) = (try get(.text), try get(.language), try get(.path), try get(.values))
        }

        var command: Option {
            Option(title: label, disabled: disabled, action: action, confirm: confirm, terminal: terminal, send: send, page: page)
        }
        var tint: Color? { ExtensionOutput.tint(color) }
        /// Every menu choice inside, for search.
        var choices: [Option] { (options ?? []).flatMap(\.choices) + (items ?? []).flatMap(\.choices) }
    }
    /// Something to tell you even while you're in another app. Shown once for each `id`.
    struct Alert: Decodable, Equatable {
        let id: String
        let title: String
        var text, icon, color: String?
        /// "card", the default, or "screen".
        var style: String?
        /// 0 to 100, as a ring around the icon.
        var value: Double?
        var buttons: [Option]?
        /// An action to run when it's closed without choosing a button.
        var dismiss: String?
    }
    static func tint(_ color: String?) -> Color? {
        switch color {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        case "pink": .pink
        case "gray": .gray
        default: color.flatMap { Hex($0)?.ui }
        }
    }
    var alert: Alert?
    /// Its name and SF Symbol in the sidebar and the panel.
    var title: String?
    var icon: String?
    /// A few characters beside the icon, and a ring around it from 0 to 100.
    var status: String?
    var value: Double?
    /// What the panel shows, with `footer` fixed at the bottom.
    var items: [Item] = []
    var footer: [Item] = []
    /// The panel's content comes from running the script as `panel`, and only while it's open.
    var lazy: Bool?
    var touchBar: String?
    var refresh: Double?
    var wheel: WheelConfig?
    /// Adds "Edit … Settings" to the Extensions menu, which runs the action "settings".
    var settings: Bool?
    /// It's about the session you're looking at, so it runs again whenever you switch.
    var session: Bool?

    private enum CodingKeys: String, CodingKey { case title, icon, status, value, footer, lazy, items, touchBar, refresh, wheel, settings, session, alert }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        footer = try c.decodeIfPresent([Item].self, forKey: .footer) ?? []
        title = try c.decodeIfPresent(String.self, forKey: .title)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        lazy = try c.decodeIfPresent(Bool.self, forKey: .lazy)
        touchBar = try c.decodeIfPresent(String.self, forKey: .touchBar)
        refresh = try c.decodeIfPresent(Double.self, forKey: .refresh)
        wheel = try c.decodeIfPresent(WheelConfig.self, forKey: .wheel)
        settings = try c.decodeIfPresent(Bool.self, forKey: .settings)
        session = try c.decodeIfPresent(Bool.self, forKey: .session)
        alert = try c.decodeIfPresent(Alert.self, forKey: .alert)
    }
}

/// Runs small executables that print JSON. Bundled ones live in the app, the user's in
/// ~/.config/easyclaude/extensions, where a file with the same name replaces the bundled one.
final class ExtensionHost: ObservableObject {
    struct Ext: Identifiable, Equatable {
        let url: URL
        var id: String { url.deletingPathExtension().lastPathComponent }
    }

    @Published private(set) var all: [Ext] = []
    @Published private(set) var output: [String: ExtensionOutput] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private var disabled = Set(UserDefaults.standard.stringArray(forKey: "disabledExtensions") ?? [])

    /// Opens a terminal pane: title, then the program and its arguments.
    var openTerminal: ((String, [String]) -> Void)?

    /// Sends a message to the session you're looking at.
    var send: ((String) -> Void)?
    /// Describes that session to extensions: EASYCLAUDE_AGENT and EASYCLAUDE_FOLDER.
    var session: () -> [String: String] = { [:] }

    // MARK: Panel

    struct Page: Equatable { let id: String; let title: String }
    /// The extension open in the panel. Nil when the panel is closed.
    @Published private(set) var open = UserDefaults.standard.string(forKey: "panel")
    @Published private(set) var pages: [Page] = []
    @Published private var fetched: ExtensionOutput?
    @Published private(set) var panelError: String?
    private var nextPanel = Date.distantPast
    /// Goes up whenever the panel should show something else, so late answers can be ignored.
    private var visit = 0

    /// Extensions with something to show.
    var visible: [Ext] {
        enabled.filter { e in errors[e.id] != nil || output[e.id].map { !$0.items.isEmpty || $0.lazy == true } == true }
    }
    var openExt: Ext? { visible.first { $0.id == open } }
    var content: ExtensionOutput? {
        guard let e = openExt else { return nil }
        return pages.isEmpty && output[e.id]?.lazy != true ? output[e.id] : fetched
    }
    func title(_ e: Ext) -> String { output[e.id]?.title ?? e.id.capitalized }

    /// Opens an extension in the panel, or closes the panel when it's already there.
    func toggle(panel id: String?) {
        let id = id ?? open ?? UserDefaults.standard.string(forKey: "lastPanel").flatMap { last in visible.contains { $0.id == last } ? last : nil } ?? visible.first?.id
        show(id == open && pages.isEmpty ? nil : id, pages: [])
    }
    func closePanel() { show(nil, pages: []) }
    func back() { show(open, pages: pages.dropLast()) }

    private func show(_ id: String?, pages: [Page]) {
        (open, self.pages, fetched, panelError) = (id, pages, nil, nil)
        UserDefaults.standard.set(id, forKey: "panel")
        if let id { UserDefaults.standard.set(id, forKey: "lastPanel") }
        visit += 1
        nextPanel = .distantPast
        refreshPanel()
    }

    /// Something may have changed while another app was in front.
    func checkPanel() { nextPanel = .distantPast }

    private func refreshPanel() {
        guard let e = openExt, !pages.isEmpty || output[e.id]?.lazy == true else { return }
        nextPanel = .distantFuture
        let now = visit, session = session(), page = pages.last
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try JSONDecoder().decode(ExtensionOutput.self, from: Store.run(["panel"] + (page.map { [$0.id] } ?? []), executable: e.url, extra: session)) }
            DispatchQueue.main.async {
                guard now == self.visit else { return }
                switch result {
                case .success(let out):
                    if self.fetched != out { self.fetched = out }
                    if self.panelError != nil { self.panelError = nil }
                case .failure(let error): self.panelError = Self.describe(error)
                }
                self.nextPanel = Date().addingTimeInterval(max(self.fetched?.refresh ?? 10, 2))
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        error is DecodingError ? "Printed something that isn't valid JSON." : error.localizedDescription
    }

    // MARK: Running

    private var nextRun: [String: Date] = [:]
    private var running = Set<String>()
    /// Asked to refresh while already running, so that run may have read old data.
    private var stale = Set<String>()
    private var timer: Timer?

    static let userFolder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent(".config/easyclaude/extensions")

    private static var folders: [URL] {
        // Lets the demo show only its own invented data.
        if let only = ProcessInfo.processInfo.environment["EASYCLAUDE_EXTENSIONS"] { return [URL(fileURLWithPath: only)] }
        return [Bundle.main.resourceURL?.appendingPathComponent("extensions"), userFolder].compactMap { $0 }
    }

    var enabled: [Ext] { all.filter { !disabled.contains($0.id) } }
    func isEnabled(_ id: String) -> Bool { !disabled.contains(id) }
    var touchBarText: String {
        enabled.compactMap { output[$0.id]?.touchBar }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    /// The first extension that provides a wheel.
    var wheel: (ext: Ext, config: WheelConfig)? {
        for e in enabled { if let w = output[e.id]?.wheel { return (e, w) } }
        return nil
    }

    func start() {
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
    }

    func reload() {
        var found: [String: Ext] = [:]
        for folder in Self.folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
            for f in files where !f.lastPathComponent.hasPrefix(".")
                && (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                && FileManager.default.isExecutableFile(atPath: f.path) {
                let e = Ext(url: f)
                found[e.id] = e
            }
        }
        all = found.values.sorted { $0.id < $1.id }
        output = output.filter { found[$0.key] != nil }
        errors = errors.filter { found[$0.key] != nil }
        refreshAll()
    }

    func toggle(_ id: String) {
        if disabled.remove(id) == nil { disabled.insert(id) }
        UserDefaults.standard.set(disabled.sorted(), forKey: "disabledExtensions")
        nextRun[id] = nil
        tick()
    }

    /// Runs everything again now, for example after a terminal that may have changed something closes.
    func refreshAll() {
        nextRun = [:]
        stale = running
        tick()
    }

    /// Clears what was shown for the last session right away, so nothing acts on the wrong folder.
    func sessionChanged() {
        if let open, output[open]?.session == true { show(open, pages: []) }
        for e in enabled where output[e.id]?.session == true {
            output[e.id]?.items = []
            output[e.id]?.footer = []
            output[e.id]?.status = nil
            output[e.id]?.value = nil
            nextRun[e.id] = nil
            if running.contains(e.id) { stale.insert(e.id) }
        }
        tick()
    }

    /// Shows or hides alerts, whenever something may have changed.
    var checkAlerts: (() -> Void)?

    private func tick() {
        checkAlerts?()
        for e in enabled where !running.contains(e.id) && Date() >= nextRun[e.id] ?? .distantPast { refresh(e) }
        // Only while you're using the app: nobody sees the panel otherwise.
        if open != nil, NSApp.isActive, Date() >= nextPanel { refreshPanel() }
    }

    private func refresh(_ e: Ext) {
        running.insert(e.id)
        let session = session()
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try JSONDecoder().decode(ExtensionOutput.self, from: Store.run([], executable: e.url, extra: session)) }
            DispatchQueue.main.async {
                self.running.remove(e.id)
                // You switched while it ran, so this is about another session.
                if case .success(let out) = result, out.session == true, session != self.session() {
                    self.stale.remove(e.id)
                    self.nextRun[e.id] = nil
                    return self.tick()
                }
                var wait = 60.0
                switch result {
                case .success(let out):
                    wait = max(out.refresh ?? 60, 5)
                    let begins = out.lazy == true && self.output[e.id]?.lazy != true
                    if self.output[e.id] != out { self.output[e.id] = out }
                    if begins, e.id == self.open { self.refreshPanel() } // its panel was waiting for this
                    if self.errors[e.id] != nil { self.errors[e.id] = nil }
                case .failure(let error):
                    let text = Self.describe(error)
                    if self.errors[e.id] != text { self.errors[e.id] = text }
                }
                self.checkAlerts?()
                self.nextRun[e.id] = self.stale.remove(e.id) != nil ? nil : Date().addingTimeInterval(wait)
            }
        }
    }

    /// `value` is what was typed, or "on" or "off" for a switch.
    func perform(_ option: ExtensionOutput.Option, in e: Ext, value: String? = nil) {
        guard option.isRunnable else { return }
        if let question = option.confirm {
            let alert = NSAlert()
            alert.messageText = option.title
            alert.informativeText = question
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if let command = option.terminal {
            openTerminal?(option.title.replacingOccurrences(of: "…", with: ""), command)
            return
        }
        if let page = option.page { return show(e.id, pages: (e.id == open ? pages : []) + [Page(id: page, title: option.title)]) }
        if let text = option.send { send?(text); return }
        guard let action = option.action else { return }
        run(action, value, in: e)
    }

    func run(_ action: String, _ value: String? = nil, in e: Ext) {
        let session = session()
        DispatchQueue.global().async {
            let result = Result { try Store.run(["action", action] + (value.map { [$0] } ?? []), executable: e.url, extra: session) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { NSAlert(error: error).runModal() }
                self.nextRun[e.id] = nil
                if e.id == self.open { self.visit += 1; self.refreshPanel() }
                self.tick()
            }
        }
    }
}

struct OptionList: View {
    let options: [ExtensionOutput.Option]
    let choose: (ExtensionOutput.Option) -> Void

    var body: some View {
        ForEach(options.indices, id: \.self) { i in
            let o = options[i]
            if o.isDivider {
                Divider()
            } else if let inner = o.options {
                Menu(o.title) { OptionList(options: inner, choose: choose) }.disabled(o.disabled == true)
            } else {
                Button { choose(o) } label: {
                    Text((o.active == true ? "✓ " : "") + o.title + (o.detail.flatMap { $0.isEmpty ? nil : "   \($0)" } ?? ""))
                }
                .disabled(!o.isRunnable)
            }
        }
    }
}

struct Bar: View {
    let value: Double
    var warning: Color?
    @ObservedObject private var themes = Themes.shared

    var body: some View {
        let t = themes.current, part = min(max(value, 0), 100) / 100, color = warning ?? t.progress?.ui ?? t.ink
        if t.look == .bevel || t.look == .glossy {
            // Old progress bars filled up in blocks.
            Canvas { ctx, size in
                let inner = size.width - 6, blocks = max(1, Int((inner * part / 8).rounded(.up)))
                for i in 0..<blocks {
                    let x = 3 + CGFloat(i) * 8
                    ctx.fill(Path(CGRect(x: x, y: 3, width: min(6, size.width - 3 - x), height: size.height - 6)), with: .color(color))
                }
            }
            .frame(height: 12)
            .background(t.look == .bevel ? Color.white.opacity(0.55) : Color.black.opacity(0.28))
            .overlay { if t.look == .bevel { Bevel(sunken: true) } }
            .clipShape(RoundedRectangle(cornerRadius: t.radius(3)))
        } else {
            GeometryReader { g in
                Capsule().fill(t.ink.opacity(t.scheme == .light ? 0.18 : 0.1))
                Capsule().fill(color.opacity(0.85))
                    .frame(width: max(3, g.size.width * part))
                    .animation(.spring(response: 0.6), value: value)
            }
            .frame(height: 3)
        }
    }
}

struct Meter: View {
    let label: String
    let value: Double
    let detail: String?

    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }
    private var warning: Color? { Self.warning(value, theme) }
    static func warning(_ value: Double, _ theme: Theme) -> Color? {
        value >= 90 ? .red : value >= 70 ? (theme.scheme == .light ? Color(red: 0.76, green: 0.34, blue: 0) : .orange) : nil
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(label)
                Text("\(Int(value.rounded()))%").foregroundColor(warning != nil ? warning : theme.look == .glass ? .secondary : theme.ink.opacity(theme.faint(0.5))).monospacedDigit()
                Spacer(minLength: 4)
                if let detail { Text(detail).foregroundColor(theme.look == .glass ? .secondary : theme.ink.opacity(theme.faint(0.5))).lineLimit(1) }
            }
            .font(theme.font(11.5))
            Bar(value: value, warning: warning)
        }
        .accessibilityElement(children: .combine)
    }
}
