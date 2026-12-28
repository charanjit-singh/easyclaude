import AppKit
import SwiftTerm

/// Moves one agent to another account. A copy of the conversation is started there first, and the original
/// is only stopped once that copy is running, so a move that fails changes nothing.
/// It keeps its session ID. Claude's --fork-session would give it a new one, but then nothing is saved until the first message.
enum AgentMove {
    enum Problem: LocalizedError {
        case notTrusted, other(String)
        var errorDescription: String? {
            switch self {
            case .notTrusted: "The folder wasn't approved on that account."
            case .other(let why): why
            }
        }
    }

    private struct Job: Decodable { let sessionId: String?; let respawnFlags: [String]?; let worktreePath: String? }

    /// The folder Claude uses for an agent's account.
    private static func config(_ home: URL?) -> URL { home ?? AgentNote.configFolder }

    struct Plan {
        /// Continues the conversation on the new account.
        let command: [String]
        let cwd: String
        let home: URL?
        /// The agents already there.
        let before: Set<String>
        /// Runs the user's zsh startup files first, so it finds the same tools as in their terminal.
        var login = false
    }

    private static func home(of account: Account, _ cwd: String) throws -> URL {
        // The first time on an account, cswap makes its folder as Claude starts there.
        if Accounts.home(of: account) == nil { _ = try run(Accounts.command(account) + ["--version"], in: cwd) }
        guard let home = Accounts.home(of: account) else {
            throw Problem.other("cswap couldn't set up \(account.name). Try signing in to it again in the Accounts panel.")
        }
        return home
    }

    /// A new, empty session. `account` is nil for the main one.
    static func fresh(in cwd: String, on account: Account?) throws -> Plan {
        Plan(command: (account.map(Accounts.command) ?? [Store.claudePath]) + Store.permissionFlag.split(separator: " ").map(String.init),
             cwd: cwd, home: try account.map { try home(of: $0, cwd) }, before: [], login: true)
    }

    /// Where a conversation is saved. Nothing is, until the first message.
    static func transcript(_ session: String, in home: URL?) -> URL? {
        let files = FileManager.default
        return (try? files.contentsOfDirectory(at: config(home).appendingPathComponent("projects"), includingPropertiesForKeys: nil))?
            .map { $0.appendingPathComponent(session + ".jsonl") }.first { files.fileExists(atPath: $0.path) }
    }

    /// Copies the conversation over. `account` is nil for the main one.
    static func prepare(_ agent: Agent, on account: Account?) throws -> Plan {
        let files = FileManager.default, from = config(agent.home)
        guard let data = try? Data(contentsOf: from.appendingPathComponent("jobs/\(agent.key)/state.json")),
              let job = try? JSONDecoder().decode(Job.self, from: data), let session = job.sessionId, UUID(uuidString: session) != nil,
              let cwd = agent.cwd, files.fileExists(atPath: cwd) else { throw Problem.other("Claude's notes about this agent, or its folder, couldn't be found.") }
        guard job.worktreePath == nil else { throw Problem.other("It works in its own git worktree, and those can't be moved yet.") }

        let home = try account.map { try self.home(of: $0, cwd) }
        let start = account.map(Accounts.command) ?? [Store.claudePath]

        guard let old = transcript(session, in: agent.home) else { throw Problem.other("Its conversation isn't saved yet. Send it a message, then try again.") }
        let folder = config(home).appendingPathComponent("projects/" + old.deletingLastPathComponent().lastPathComponent)
        // cswap can be set up to share conversations between accounts. Then it's already there.
        if folder.resolvingSymlinksInPath() != old.deletingLastPathComponent().resolvingSymlinksInPath() {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // The conversation, and the folder of longer results beside it.
            for item in [old, old.deletingPathExtension()] where files.fileExists(atPath: item.path) {
                let copy = folder.appendingPathComponent(item.lastPathComponent)
                // A copy from before it moved away can go. One that was carried on there separately has to stay.
                if item == old, let last = lastMessage(copy), try Data(contentsOf: item).range(of: Data(last.utf8)) == nil {
                    throw Problem.other("This conversation was also continued on that account, so moving it would overwrite that.")
                }
                try? files.removeItem(at: copy)
                try files.copyItem(at: item, to: copy)
            }
        }

        return Plan(command: start + ["--resume", session] + settings(job.respawnFlags ?? []) + ["--name", agent.title], cwd: cwd, home: home,
                    before: Set(try Store.list(in: home).map(\.key)))
    }

    /// Starts it in the background. Returns the id of the agent on its new account.
    static func start(_ plan: Plan) throws -> String {
        let command = plan.command + ["--bg"]
        let said = try run(plan.login ? ["/bin/zsh", "-lic", "\"$@\"", "zsh"] + command : command, in: plan.cwd)
        guard let range = said.range(of: #"backgrounded\W+[0-9a-f]{8}"#, options: .regularExpression) else {
            throw said.contains("not trusted") ? Problem.notTrusted : Problem.other(String(said.suffix(400)))
        }
        let id = String(said[range].suffix(8))
        for _ in 0..<12 {
            if try Store.list(in: plan.home).contains(where: { $0.key == id && $0.pid != nil }) { return id }
            usleep(500_000)
        }
        throw Problem.other("It started there but isn't in Claude's list. The original is still here.")
    }

    private static var titles: [String: String] = [:]
    private static let titlesLock = NSLock()
    /// What Claude calls the conversation. Its list leaves that out for sessions that started without a message.
    static func title(of agent: Agent) -> String? {
        struct Line: Decodable { let type: String?; let aiTitle: String? }
        guard let session = agent.sessionId else { return nil }
        if let known = titlesLock.withLock({ titles[session] }) { return known }
        guard let file = transcript(session, in: agent.home), let data = try? Data(contentsOf: file) else { return nil }
        for line in data.split(separator: 10).reversed() where line.range(of: Data("\"ai-title\"".utf8)) != nil {
            guard let l = try? JSONDecoder().decode(Line.self, from: Data(line)), l.type == "ai-title", let t = l.aiTitle, !t.isEmpty else { continue }
            titlesLock.withLock { titles[session] = t }
            return t
        }
        return nil
    }

    /// The id of the last thing said in a conversation.
    static func lastMessage(_ file: URL) -> String? {
        struct Line: Decodable { let type: String?; let uuid: String? }
        guard let data = try? Data(contentsOf: file) else { return nil }
        for line in data.split(separator: 10).reversed() {
            if let l = try? JSONDecoder().decode(Line.self, from: Data(line)), ["user", "assistant"].contains(l.type) { return l.uuid }
        }
        return nil
    }

    /// The model, permissions and so on that it was started with, without the parts that are set again.
    static func settings(_ flags: [String]) -> [String] {
        var out: [String] = [], skip = false
        for f in flags {
            if skip { skip = false; if !f.hasPrefix("-") { continue } }
            if ["--name", "-n", "--resume", "-r", "--session-id"].contains(f) { skip = true; continue }
            if ["--bg", "--background", "--fork-session", "--continue", "-c"].contains(f) { continue }
            out.append(f)
        }
        return out
    }

    private static func run(_ command: [String], in cwd: String) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = command
        p.environment = Store.environment
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: watchdog)
        // Not until the end of the output: the background service it starts can hold that open.
        p.waitUntilExit()
        watchdog.cancel()
        let text = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        return text.isEmpty ? "Claude didn't answer." : text
    }
}

extension MainController {
    /// Where an agent can go: the other accounts, and the main one if it isn't there now.
    static func destinations(_ agent: Agent, _ accounts: [Account]) -> [Account] {
        accounts.filter { $0.active != true && !$0.needsSignIn && (agent.home == nil || Accounts.home(of: $0)?.path != agent.home?.path) }
    }

    /// `account` is nil for the main one, which follows whichever account you switch to.
    func moveAgent(_ id: String, to account: Account?) {
        guard let window, let agent = store.agent(id), !store.moving.contains(id) else { return }
        let alert = NSAlert()
        guard agent.group != .working else {
            alert.messageText = "“\(agent.title)” is busy"
            alert.informativeText = "Moving it now would interrupt its work. Try again when it's finished."
            alert.beginSheetModal(for: window)
            return
        }
        let main = store.accounts.first { $0.active == true }
        let name = account?.name ?? main?.name ?? "your main account"
        var notes = [
            "Everything said so far is copied to \(name) and will be read by that account.",
            "Anything it left running, like a dev server, stops.",
            "Its next message uses more of the limit than usual, because the whole conversation is read again.",
        ]
        if agent.group == .needsYou { notes.append("If it's asking you something now, that question is dropped. Answer first if it matters.") }
        if let term = terminals[.agent(id)], Prompt.read(term) == .draft { notes.append("The message you've typed but not sent is lost.") }
        if let used = (account ?? main)?.used, used >= 80 { notes.append("\(name) has already used \(Int(used))% of a limit.") }
        alert.alertStyle = .warning
        alert.messageText = account == nil ? "Move “\(agent.title)” back to your main account?" : "Move “\(agent.title)” to \(name)?"
        alert.informativeText = (account == nil
            ? "It continues on \(name), and follows along when you switch accounts."
            : "It continues on \(name) and stays there, even when you switch accounts.")
            + "\n\n" + notes.map { "• " + $0 }.joined(separator: "\n") + "\n\nYou can move it back at any time."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in if r == .alertFirstButtonReturn { self?.move(id, to: account) } }
    }

    private func move(_ id: String, to account: Account?) {
        // It may have started something while the question was open.
        guard let agent = store.agent(id), agent.group != .working else { return NSSound.beep() }
        store.moving.insert(id)
        let pinned = store.pins.contains(id)
        hold(.agent(id))
        DispatchQueue.global(qos: .userInitiated).async {
            var plan: AgentMove.Plan?
            let result = Result { () -> String in
                let p = try AgentMove.prepare(agent, on: account)
                plan = p
                return try AgentMove.start(p)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if case .failure(AgentMove.Problem.notTrusted) = result, let plan {
                    self.askForTrust(agent, account, plan) { self.finishMove(agent, $0, plan.home, pinned: pinned, approvedIn: $1) }
                } else {
                    self.finishMove(agent, result, plan?.home, pinned: pinned)
                }
            }
        }
    }

    /// Once it runs on its new account, takes the original away.
    private func finishMove(_ agent: Agent, _ result: Result<String, Error>, _ home: URL?, pinned: Bool, approvedIn terminal: Pane? = nil) {
        let id = agent.key
        DispatchQueue.global(qos: .userInitiated).async {
            var left: Error?
            if case .success(let new) = result {
                if pinned { ClaudePins.queue.sync { ClaudePins.set([new], pinned: true, in: home) } }
                // Its conversation stays on this Mac. Only the entry in the list goes.
                do {
                    if agent.pid != nil { try Store.run(["stop", id], extra: agent.environment) }
                    try Store.run(["rm", id], extra: agent.environment)
                    if pinned { ClaudePins.queue.sync { ClaudePins.set([id], pinned: false, in: agent.home) } }
                } catch { left = error }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.store.moving.remove(id)
                switch result {
                case .success(let new):
                    self.store.moved(id, to: new, in: home, keepOld: left != nil) {
                        self.replace(.agent(id), with: .agent(new))
                        if let terminal { self.replace(terminal, with: .agent(new)) }
                    }
                    if let left { self.explain("“\(agent.title)” was moved, but the original is still in the list", left.localizedDescription) }
                case .failure(let e):
                    self.release(.agent(id))
                    if let terminal { self.release(terminal) }
                    if e is CancellationError { return }
                    self.explain("“\(agent.title)” wasn't moved", e.localizedDescription + "\n\nNothing has changed.")
                }
            }
        }
    }

    func explain(_ title: String, _ text: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    /// Claude only asks this on screen, and for the home folder it asks every time. So open the conversation there,
    /// let the user answer, and then send it to the background.
    private func askForTrust(_ agent: Agent, _ account: Account?, _ plan: AgentMove.Plan, then: @escaping (Result<String, Error>, Pane?) -> Void) {
        guard let window else { return then(.failure(CancellationError()), nil) }
        let alert = NSAlert(), name = account?.name ?? "your main account"
        let folder = plan.cwd == NSHomeDirectory() ? "your home folder" : agent.folder
        alert.messageText = "Approve \(folder) on \(name)"
        alert.informativeText = "Claude asks before it works in a folder on another account. This opens “\(agent.title)” there, with its history. Choose “Yes, I trust this folder” and the move finishes by itself.\n\nUntil then the original keeps running."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .alertFirstButtonReturn else { return then(.failure(CancellationError()), nil) }
            let pane = self.addSession(agent.title, plan.command, in: plan.cwd, account: account)
            self.hold(pane)
            var sent = false, ready = 0, waited = 0, done = false
            func background(_ term: LocalProcessTerminalView) {
                term.send(txt: "/bg")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { term.send(txt: "\r") }
            }
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
                guard let self else { return timer.invalidate() }
                if !sent, !self.hasEnded(pane), let term = self.terminals[pane] {
                    // Still being answered, or still loading. An empty prompt twice in a row means it's ready.
                    if case .ready = Prompt.read(term) { ready += 1 } else { ready = 0 }
                    guard ready >= 2 else { return }
                    sent = true
                    background(term)
                    return
                }
                // Either it's on its way to the background, or the terminal was closed.
                waited += 1
                // Claude can be slow to take it. Never type over something the user has started.
                if [14, 26].contains(waited), !self.hasEnded(pane), let term = self.terminals[pane], case .ready = Prompt.read(term) { background(term) }
                if waited > (sent ? 40 : 6) {
                    timer.invalidate()
                    if !done { done = true; then(.failure(AgentMove.Problem.notTrusted), pane) }
                }
                guard waited % 2 == 0 else { return }
                DispatchQueue.global().async {
                    let new = (try? Store.list(in: plan.home))?.first { $0.pid != nil && $0.name == agent.title && !plan.before.contains($0.key) }
                    DispatchQueue.main.async {
                        guard let new, !done else { return }
                        done = true
                        timer.invalidate()
                        then(.success(new.key), pane)
                    }
                }
            }
        }
    }
}
