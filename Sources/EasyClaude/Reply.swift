import AppKit
import SwiftTerm
import SwiftUI

/// What Claude notes down about a background agent. It's an internal file, so every part is optional.
struct AgentNote: Decodable {
    struct Output: Decodable { let result: String? }
    var needs: String?
    var detail: String?
    var suggestedReply: String?
    var output: Output?
    var linkScanPath: String?
    struct Running: Decodable { let kinds: [String]? }
    var inFlight: Running?
    /// Running things that don't survive a restart, unlike plain commands.
    var watches: Bool { !Set(inFlight?.kinds ?? []).isDisjoint(with: ["monitor", "session_cron", "in_process_teammate"]) }

    var isIdle: Bool { needs == "send a prompt to start" }

    static let configFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude")

    static func load(_ agent: Agent) -> AgentNote? {
        let id = agent.key
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        let file = (agent.home ?? configFolder).appendingPathComponent("jobs/\(id)/state.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AgentNote.self, from: $0) }
    }
}

/// What an agent's screen is ready for, read from the bottom of its terminal.
enum Prompt: Equatable {
    /// A numbered question, with the lines above it.
    case question([Int: String], about: String)
    /// An empty prompt box, with Claude's own greyed-out suggestion if there is one.
    case ready(hint: String?)
    /// Someone has typed something that isn't sent yet.
    case draft
    case unknown

    static func read(_ term: TerminalView) -> Prompt {
        guard let snapshot = term.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) else { return .unknown }
        return read(snapshot.rows.map { row in
            (row.text, row.cells.map { (text: $0.text, faint: $0.attribute.style.contains(.dim), blank: $0.isBlank) })
        })
    }

    typealias Row = (text: String, cells: [(text: String, faint: Bool, blank: Bool)])

    static func read(_ rows: [Row]) -> Prompt {
        let lines = rows.map(\.text)
        if let answers = Question.answers(in: lines.joined(separator: "\n")) {
            return .question(answers, about: context(of: lines))
        }
        // The prompt sits between two rules. The same shape in the agent list starts a new session, so skip that one.
        guard !lines.suffix(8).contains(where: { $0.contains("describe a task for a new session") }),
              let i = rows.lastIndex(where: { $0.text.hasPrefix("❯") }), i > 0, lines[i - 1].hasPrefix("──"),
              let end = lines[(i + 1)...].firstIndex(where: { $0.hasPrefix("──") }) else { return .unknown }
        let typed = Array(rows[i].cells.dropFirst()) + rows[(i + 1)..<end].flatMap(\.cells)
        let visible = typed.filter { !$0.blank && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if visible.contains(where: { !$0.faint }) { return .draft }
        let hint = lines[i..<end].joined(separator: " ").dropFirst().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return .ready(hint: hint.isEmpty || hint.hasPrefix("Try \"") ? nil : hint)
    }

    /// The text between the last rule and the first answer: usually the question, or the command to approve.
    private static func context(of lines: [String]) -> String {
        guard let first = lines.lastIndex(where: { $0.range(of: #"^[\s│]*❯?\s*1\.\s"#, options: .regularExpression) != nil }) else { return "" }
        let start = lines[..<first].lastIndex { $0.hasPrefix("──") || $0.hasPrefix("╭") }.map { $0 + 1 } ?? max(0, first - 8)
        return lines[start..<first].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │\u{a0}")) }
            .suffix(14).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class ReplyModel: ObservableObject {
    enum Phase: Equatable { case idle, sending, sent, failed(String) }
    let agent: Agent
    let note: AgentNote?
    let remaining: Int
    @Published var text = ""
    @Published var prompt = Prompt.unknown
    @Published var phase = Phase.idle

    init(agent: Agent, remaining: Int) {
        self.agent = agent
        self.remaining = remaining
        note = AgentNote.load(agent)
    }

    var answers: [(Int, String)] {
        if case .question(let a, _) = prompt { return a.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
        return []
    }
    var question: String {
        if case .question(_, let about) = prompt, !about.isEmpty { return about }
        if note?.isIdle == true { return "Ready for its next message." }
        return note?.needs ?? note?.output?.result ?? note?.detail ?? "\(agent.title) hasn't said what it needs."
    }
    var hint: String? {
        guard answers.isEmpty else { return nil }
        if case .ready(let h?) = prompt { return h }
        return note?.suggestedReply
    }
}

struct ReplyCard: View {
    @ObservedObject var model: ReplyModel
    let answer: (Int, String) -> Void
    let send: (String) -> Void
    let skip: () -> Void
    let open: () -> Void
    let dismiss: () -> Void
    @FocusState private var focused: Bool
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }

    var body: some View {
        OverlayCard(width: 560, dismiss: dismiss) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    StatusDot(group: model.agent.group)
                    Text(model.agent.title).font(theme.font(15, .semibold)).lineLimit(1)
                    Text(model.agent.folder).font(theme.font(12)).opacity(theme.faint(0.4)).lineLimit(1)
                    Spacer()
                    if model.remaining > 0 { Text("\(model.remaining) more waiting").font(theme.font(12)).opacity(theme.faint(0.5)) }
                }
                ScrollView {
                    Text(model.question).font(theme.font(14)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200).fixedSize(horizontal: false, vertical: true)
                ForEach(model.answers, id: \.0) { n, label in
                    choice(key: "\(n)", label) { answer(n, label) }
                }
                if let hint = model.hint { choice(key: "⇥", hint) { send(hint) } }
                TextField(model.answers.isEmpty ? "Reply" : "Or say something else", text: $model.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(theme.font(14))
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: theme.radius(10), style: .continuous).fill(theme.ink.opacity(0.09)))
                HStack(spacing: 8) {
                    status
                    Spacer()
                    CardButton(title: "Open", action: open)
                    if model.remaining > 0 { CardButton(title: "Skip", action: skip) }
                    CardButton(title: "Send", primary: true, disabled: busy || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { send(model.text) }
                }
            }
            .padding(18)
            .disabled(busy)
        }
        .onAppear { focused = true }
    }

    private var busy: Bool { model.phase == .sending || model.phase == .sent }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .idle: EmptyView()
        case .sending: ProgressView().controlSize(.small)
        case .sent: Label("Sent", systemImage: "checkmark").font(theme.font(12, .medium))
        case .failed(let why): Text(why).font(theme.font(12)).foregroundColor(theme.scheme == .light ? .red : .orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choice(key: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(key).font(theme.font(12, .medium)).opacity(0.55).frame(width: 14)
                Text(label).font(theme.font(13.5)).multilineTextAlignment(.leading).lineLimit(3)
                Spacer(minLength: 0)
            }
            .foregroundColor(theme.look == .glass ? theme.ink : theme.buttonInk)
            .padding(.horizontal, 11).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(ChoiceFill())
    }
}

private struct ChoiceFill: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        Group {
            if Themes.shared.current.look == .glass {
                content.background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hover ? 0.17 : 0.09)))
            } else {
                content.themedButton(10).brightness(hover ? 0.06 : 0)
            }
        }
        .onHover { hover = $0 }
    }
}

/// Talks to one agent through a hidden terminal of its own, so nothing you have open changes.
final class ReplyLine {
    private let term: LocalProcessTerminalView
    init(_ term: LocalProcessTerminalView) { self.term = term }

    var prompt: Prompt { Prompt.read(term) }
    var isOpen: Bool { term.process.running }
    func close() { if term.process.running { term.terminate() } }

    private static let changed = "The question changed, so nothing was sent."

    /// Presses a number, but only if that exact answer is still on offer.
    @MainActor func answer(_ n: Int, _ label: String) async -> String? {
        guard case .question(let now, _) = prompt, now[n] == label else { return Self.changed }
        term.send(txt: "\(n)")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if case .question(let after, _) = prompt, after == now { return "Claude didn't take that answer. Open the session to reply." }
        return nil
    }

    /// Uses Claude's own /rename, but never in the middle of a question.
    @MainActor func rename(to name: String) async -> String? {
        guard await wait(20, until: { $0 != .unknown }) else {
            return isOpen ? "Claude's prompt didn't appear. Try again in a moment." : "Couldn't connect to this agent."
        }
        if case .question = prompt { return "Claude is asking a question. Answer it first, then rename." }
        return await say("/rename " + name)
    }

    /// Submits a message. Returns what went wrong, or nil once Claude has taken it.
    @MainActor func say(_ message: String) async -> String? {
        // Control characters would act as key presses.
        let text = String(message.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "There's nothing to send." }
        guard await wait(20, until: { if case .unknown = $0 { return false } else { return true } }) else {
            return isOpen ? "Claude's prompt didn't appear. Open the session to reply." : "Couldn't connect to this agent."
        }
        if case .question = prompt {
            term.send(txt: "\u{1b}")
            guard await wait(4, until: { if case .question = $0 { return false } else { return $0 != .unknown } }) else {
                return "Claude is still asking its question. Open the session to reply."
            }
        }
        guard case .ready = prompt else { return "There's a half-typed message in this session. Open it to finish or clear that first." }
        term.send(txt: "\u{1b}[200~\(text)\u{1b}[201~")
        // Wait for the text to land, so Return can't arrive before it.
        guard await wait(4, until: { $0 == .draft }) else { return "Claude didn't take the message. Open the session to check." }
        term.send(txt: "\r")
        guard await wait(5, until: { $0 != .draft }) else { return "The message is typed but not sent. Open the session and press Return." }
        return nil
    }

    @MainActor private func wait(_ seconds: Double, until done: (Prompt) -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done(prompt) { return true }
            if !isOpen { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }
}

extension MainController {
    func rename(terminal id: UUID, to name: String?) {
        store.editing = nil
        focusTerminal()
        guard let name = name.map(Self.tidy), !name.isEmpty, let i = store.locals.firstIndex(where: { $0.id == id }) else { return }
        store.locals[i].title = name
        updateTitle()
    }

    private static func tidy(_ name: String) -> String {
        String(name.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
    }

    func rename(_ id: String, to name: String?) {
        store.editing = nil
        focusTerminal()
        guard let agent = store.agent(id), let name else { return }
        let new = Self.tidy(name)
        guard !new.isEmpty, new != agent.title else { return }
        store.setName(id, new)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let line = ReplyLine(self.hiddenTerminal(attachedTo: agent))
            let problem = await line.rename(to: new)
            // Give Claude a moment to save it before hanging up.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            line.close()
            if let problem, let window = self.window {
                self.store.setName(id, nil)
                let alert = NSAlert()
                alert.messageText = "Couldn't rename “\(agent.title)”"
                alert.informativeText = problem
                _ = await alert.beginSheetModal(for: window)
            }
            self.store.refresh()
        }
    }

    /// ⌘R: goes through everyone who is waiting, one card at a time.
    @objc func replyToWaiting(_ s: Any?) {
        replied = []
        guard let first = store.ordered.first(where: { $0.group == .needsYou }) else { return NSSound.beep() }
        showReply(first.key)
    }

    func showReply(_ id: String) {
        guard let agent = store.agent(id) else { return }
        let waiting = store.ordered.filter { $0.group == .needsYou && $0.key != id && !replied.contains($0.key) }
        let model = ReplyModel(agent: agent, remaining: waiting.count)
        var line: ReplyLine?
        func connect() -> ReplyLine {
            if let line, line.isOpen { return line }
            let l = ReplyLine(hiddenTerminal(attachedTo: agent))
            line = l
            return l
        }
        // A stopped agent is only woken up if you actually reply.
        if agent.pid != nil { _ = connect() }
        let watcher = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            guard let line, model.phase != .sending, model.phase != .sent else { return }
            let now = line.prompt
            if now != model.prompt { model.prompt = now }
        }

        func next() {
            replied.insert(id)
            if let n = waiting.first { showReply(n.key) } else { dismissOverlay() }
        }
        func attempt(_ work: @escaping (ReplyLine) async -> String?) {
            guard model.phase != .sending, model.phase != .sent else { return }
            model.phase = .sending
            Task { @MainActor [weak self] in
                let l = connect()
                if let problem = await work(l) { model.phase = .failed(problem); return }
                self?.store.refresh()
                // Claude sometimes asks several things in a row.
                if case .question = l.prompt { model.prompt = l.prompt; model.phase = .idle; return }
                model.phase = .sent
                try? await Task.sleep(nanoseconds: 500_000_000)
                if self?.overlay?.owner === model { next() }
            }
        }
        let answer: (Int, String) -> Void = { n, label in attempt { await $0.answer(n, label) } }
        let send: (String) -> Void = { message in attempt { await $0.say(message) } }

        let card = ReplyCard(model: model, answer: answer, send: send, skip: next,
                             open: { [weak self] in self?.open(.agent(id)) },
                             dismiss: { [weak self] in self?.dismissOverlay() })
        present(card, owner: model, closed: {
            watcher.invalidate()
            // A message on its way still needs its connection.
            let l = line
            func finish() { if model.phase == .sending { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: finish) } else { l?.close() } }
            finish()
        }, key: { e in
            let command = e.modifierFlags.contains(.command), empty = model.text.isEmpty
            switch e.keyCode {
            case 36, 76:
                if e.modifierFlags.contains(.shift) { return false }
                if !empty { send(model.text) }
                return true
            case 48:
                if empty, let hint = model.hint { send(hint) }
                return true
            default:
                guard empty, !command, let n = e.charactersIgnoringModifiers.flatMap(Int.init),
                      let a = model.answers.first(where: { $0.0 == n }) else { return false }
                answer(a.0, a.1)
                return true
            }
        })
    }
}
