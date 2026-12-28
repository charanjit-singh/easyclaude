import AppKit
import SwiftUI

/// Whether there's a newer Claude, and which sessions still run an older one. Claude moves idle sessions over by
/// itself, but not one that's kept busy, for example by a timer. Sleeping ones use the new version once they're opened.
final class ClaudeUpdate: ObservableObject {
    enum Step { case none, updating, restarting(String) }
    @Published private(set) var latest: String?
    @Published private(set) var installed = ClaudeUpdate.current
    @Published var step = Step.none
    private var timer: Timer?
    private var looked = Date.distantPast

    var isAvailable: Bool {
        guard let latest, let installed else { return false }
        return latest.compare(installed, options: .numeric) == .orderedDescending
    }

    func start() {
        look()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.look() }
    }

    /// A few times a day is plenty. The version may also have changed outside the app, which costs nothing to notice.
    func look() {
        if installed != Self.current { installed = Self.current }
        guard installed != nil, -looked.timeIntervalSinceNow > 6 * 3600 else { return }
        looked = Date()
        let url = URL(string: "https://downloads.claude.ai/claude-code-releases/" + Self.channel)!
        URLSession(configuration: .ephemeral).dataTask(with: url) { [weak self] data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data,
                  let v = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  v.range(of: #"^\d+(\.\d+)+$"#, options: .regularExpression) != nil else { return }
            DispatchQueue.main.async { self?.latest = v }
        }.resume()
    }

    private static var channel: String {
        struct Settings: Decodable { let autoUpdatesChannel: String? }
        let file = AgentNote.configFolder.appendingPathComponent("settings.json")
        let s = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        return s?.autoUpdatesChannel == "stable" ? "stable" : "latest"
    }

    /// Nil when Claude came from Homebrew or npm, which have their own ways to update.
    static var current: String? { version(URL(fileURLWithPath: Store.claudePath).resolvingSymlinksInPath().path) }

    private static func version(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        return parts.dropLast().suffix(2) == ["claude", "versions"] ? parts.last.map(String.init) : nil
    }

    func isOld(_ agent: Agent) -> Bool {
        guard let pid = agent.pid, let installed else { return false }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(Int32(pid), &buffer, UInt32(buffer.count)) > 0, let v = Self.version(String(cString: buffer)) else { return false }
        return installed.compare(v, options: .numeric) == .orderedDescending
    }
}

/// At the top right, and only when there's something to do.
struct UpdateButton: View {
    @ObservedObject var update: ClaudeUpdate
    @ObservedObject var store: Store
    let act: () -> Void
    @State private var hover = false
    @ObservedObject private var themes = Themes.shared

    static func title(_ update: ClaudeUpdate, _ store: Store) -> String? {
        switch update.step {
        case .updating: return "Updating Claude…"
        case .restarting: return "Restarting…"
        case .none: break
        }
        if update.isAvailable { return "Update Claude" }
        if case .agent(let id) = store.selection, let a = store.agent(id), !store.moving.contains(id), update.isOld(a) { return "Restart to update" }
        return nil
    }

    var body: some View {
        let theme = themes.current, ink = theme.titleBar?.isLight == true ? UIColor.black : UIColor.white
        HStack {
            Spacer(minLength: 0)
            if let title = Self.title(update, store) {
                Button(action: act) {
                    Text(title).font(theme.font(11.5)).lineLimit(1).fixedSize()
                        .foregroundColor(ink.opacity(hover ? 1 : 0.75))
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: theme.radius(7), style: .continuous).fill(ink.opacity(hover ? 0.16 : 0.09)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hover = $0 }
                .help(update.isAvailable ? "Claude \(update.latest ?? "") is out" : "This session still runs an older Claude")
            }
        }
        .padding(.trailing, 10)
        .frame(width: 150, height: 28)
    }
}

extension MainController {
    @objc func updateOrRestart(_ s: Any?) {
        guard case .none = update.step else { return }
        if update.isAvailable { return updateClaude() }
        if case .agent(let id) = store.selection, let a = store.agent(id), update.isOld(a) { restart(a) }
    }

    private func updateClaude() {
        update.step = .updating
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Store.run(["update"], timeout: 600, errors: true) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.update.step = .none
                self.update.look()
                if case .failure(let e) = result { self.explain("Claude wasn't updated", e.localizedDescription) }
                else if self.update.isAvailable { self.explain("Claude is still on \(self.update.installed ?? "the old version")", String(decoding: (try? result.get()) ?? Data(), as: UTF8.self).suffix(400).trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
    }

    /// Commands Claude started, like a dev server, carry on through this. So it only asks if something else would be lost.
    private func restart(_ agent: Agent) {
        let pane = Pane.agent(agent.key)
        var lost: [String] = []
        if agent.status == "busy" { lost.append("It's working right now. That stops, and you may have to tell it to go on.") }
        if AgentNote.load(agent)?.watches == true { lost.append("Its timers, watchers or teammates may stop.") }
        if let term = terminals[pane], case .draft = Prompt.read(term) { lost.append("What you've typed but not sent is lost.") }
        guard !lost.isEmpty, let window else { return respawn(agent, pane) }
        let alert = NSAlert()
        alert.messageText = "Restart “\(agent.title)” now?"
        alert.informativeText = lost.map { "• " + $0 }.joined(separator: "\n") + "\n\nThe conversation is kept, and so are commands it runs, like a dev server."
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in if r == .alertFirstButtonReturn { self?.respawn(agent, pane) } }
    }

    private func respawn(_ agent: Agent, _ pane: Pane) {
        guard case .none = update.step else { return }
        update.step = .restarting(agent.key)
        hold(pane)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> Void in
                do { try Store.run(["respawn", agent.key], extra: agent.environment, timeout: 60, errors: true) } catch {
                    // Claude asks about the home folder every time, and can only do that on screen. Opening a stopped session does.
                    guard error.localizedDescription.contains("not trusted") else { throw error }
                    try Store.run(["stop", agent.key], extra: agent.environment, errors: true)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.update.step = .none
                switch result {
                case .success: self.replace(pane, with: pane)
                case .failure(let e):
                    self.release(pane)
                    self.explain("“\(agent.title)” wasn't restarted", e.localizedDescription)
                }
                self.store.refresh()
            }
        }
    }
}
