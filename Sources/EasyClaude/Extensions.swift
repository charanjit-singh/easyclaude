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
        /// Wheel only: text to send to the session, or "escape" to interrupt it.
        var send: String?
        var key: String?
        /// A submenu.
        var options: [Option]?

        var isDivider: Bool { title == "-" }
        var isRunnable: Bool { (action != nil || terminal?.isEmpty == false) && disabled != true }
        /// Everything that can be chosen, with submenus opened up.
        var choices: [Option] { disabled == true ? [] : options.map { $0.flatMap(\.choices) } ?? (isRunnable ? [self] : []) }
    }
    struct Item: Decodable, Equatable {
        /// "meter", "text" or "menu"
        let type: String
        let label: String
        var value: Double?
        var detail: String?
        var options: [Option]?
    }
    var items: [Item] = []
    var touchBar: String?
    var refresh: Double?
    var wheel: WheelConfig?
    /// Adds "Edit … Settings" to the Extensions menu, which runs the action "settings".
    var settings: Bool?

    private enum CodingKeys: String, CodingKey { case items, touchBar, refresh, wheel, settings }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        touchBar = try c.decodeIfPresent(String.self, forKey: .touchBar)
        refresh = try c.decodeIfPresent(Double.self, forKey: .refresh)
        wheel = try c.decodeIfPresent(WheelConfig.self, forKey: .wheel)
        settings = try c.decodeIfPresent(Bool.self, forKey: .settings)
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

    private func tick() {
        for e in enabled where !running.contains(e.id) && Date() >= nextRun[e.id] ?? .distantPast { refresh(e) }
    }

    private func refresh(_ e: Ext) {
        running.insert(e.id)
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try JSONDecoder().decode(ExtensionOutput.self, from: Store.run([], executable: e.url)) }
            DispatchQueue.main.async {
                self.running.remove(e.id)
                var wait = 60.0
                switch result {
                case .success(let out):
                    wait = max(out.refresh ?? 60, 5)
                    if self.output[e.id] != out { self.output[e.id] = out }
                    if self.errors[e.id] != nil { self.errors[e.id] = nil }
                case .failure(let error):
                    let text = error is DecodingError ? "printed something that isn't valid JSON" : error.localizedDescription
                    if self.errors[e.id] != text { self.errors[e.id] = text }
                }
                self.nextRun[e.id] = self.stale.remove(e.id) != nil ? nil : Date().addingTimeInterval(wait)
            }
        }
    }

    func perform(_ option: ExtensionOutput.Option, in e: Ext) {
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
        guard let action = option.action else { return }
        run(action, in: e)
    }

    func run(_ action: String, in e: Ext) {
        DispatchQueue.global().async {
            let result = Result { try Store.run(["action", action], executable: e.url) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { NSAlert(error: error).runModal() }
                self.nextRun[e.id] = nil
                self.tick()
            }
        }
    }
}

/// Extension output at the foot of the sidebar.
struct ExtensionsPanel: View {
    @ObservedObject var host: ExtensionHost

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(host.enabled) { e in
                if let error = host.errors[e.id] {
                    Text("\(e.id): \(error)").font(.system(size: 11)).foregroundColor(.orange).lineLimit(2)
                } else if let items = host.output[e.id]?.items {
                    ForEach(items.indices, id: \.self) { i in view(items[i], e) }
                }
            }
        }
        .padding(.horizontal, 18)
    }

    @ViewBuilder
    private func view(_ item: ExtensionOutput.Item, _ e: ExtensionHost.Ext) -> some View {
        switch item.type {
        case "meter": Meter(label: item.label, value: item.value ?? 0, detail: item.detail)
        case "menu":
            VStack(spacing: 5) {
                Menu { OptionList(options: item.options ?? []) { host.perform($0, in: e) } } label: { line(item, icon: "chevron.up.chevron.down").contentShape(Rectangle()) }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                if let v = item.value { Bar(value: v, color: .white) }
            }
        default: line(item)
        }
    }

    private func line(_ item: ExtensionOutput.Item, icon: String? = nil) -> some View {
        HStack {
            Text(item.label).lineLimit(1)
            Spacer(minLength: 6)
            if let d = item.detail { Text(d).foregroundColor(.secondary).lineLimit(1) }
            if let icon { Image(systemName: icon).font(.system(size: 9)).foregroundColor(.secondary) }
        }
        .font(.system(size: 11.5))
    }
}

private struct OptionList: View {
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

private struct Bar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { g in
            Capsule().fill(Color.white.opacity(0.1))
            Capsule().fill(color.opacity(0.85))
                .frame(width: max(3, g.size.width * min(max(value, 0), 100) / 100))
                .animation(.spring(response: 0.6), value: value)
        }
        .frame(height: 3)
    }
}

private struct Meter: View {
    let label: String
    let value: Double
    let detail: String?

    private var color: Color { value >= 90 ? .red : value >= 70 ? .orange : .white }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text(label)
                Text("\(Int(value.rounded()))%").foregroundColor(value >= 70 ? color : .secondary).monospacedDigit()
                Spacer(minLength: 4)
                if let detail { Text(detail).foregroundColor(.secondary).lineLimit(1) }
            }
            .font(.system(size: 11.5))
            Bar(value: value, color: color)
        }
        .accessibilityElement(children: .combine)
    }
}
