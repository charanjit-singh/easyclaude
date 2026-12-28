import AppKit

/// Moves one agent to another account. A copy of the conversation is started there first, and the original
/// is only stopped once that copy is running, so a move that fails changes nothing.
/// It keeps its session ID. Claude's --fork-session would give it a new one, but then nothing is saved until the first message.
enum AgentMove {
    enum Problem: LocalizedError {
        case notTrusted, other(String)
        var errorDescription: String? {
            switch self {
            case .notTrusted: "Claude needs you to approve the folder on that account first."
            case .other(let why): why
            }
        }
    }

    private struct Job: Decodable { let sessionId: String?; let respawnFlags: [String]?; let worktreePath: String? }

    /// The folder Claude uses for an agent's account.
    private static func config(_ home: URL?) -> URL { home ?? AgentNote.configFolder }

    /// Returns the id of the agent on its new account. `account` is nil for the main one.
    static func start(_ agent: Agent, on account: Account?) throws -> (id: String, home: URL?) {
        let files = FileManager.default, from = config(agent.home)
        guard let data = try? Data(contentsOf: from.appendingPathComponent("jobs/\(agent.key)/state.json")),
              let job = try? JSONDecoder().decode(Job.self, from: data), let session = job.sessionId, UUID(uuidString: session) != nil,
              let cwd = agent.cwd, files.fileExists(atPath: cwd) else { throw Problem.other("Claude's notes about this agent, or its folder, couldn't be found.") }
        guard job.worktreePath == nil else { throw Problem.other("It works in its own git worktree, and those can't be moved yet.") }

        // The first time on an account, cswap makes its folder as Claude starts there.
        let start: [String], home: URL?
        if let account {
            home = Accounts.home(of: account)
            start = Accounts.command(account)
            guard home != nil else { throw Problem.notTrusted }
        } else {
            home = nil
            start = [Store.claudePath]
        }

        let projects = from.appendingPathComponent("projects")
        guard let old = (try? files.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil))?
            .map({ $0.appendingPathComponent(session + ".jsonl") }).first(where: { files.fileExists(atPath: $0.path) })
        else { throw Problem.other("Its conversation couldn't be found.") }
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

        let args = start + ["--bg", "--resume", session] + settings(job.respawnFlags ?? []) + ["--name", agent.title]
        let said = try run(args, in: cwd)
        guard let range = said.range(of: #"backgrounded\W+[0-9a-f]{8}"#, options: .regularExpression) else {
            throw said.contains("not trusted") ? Problem.notTrusted : Problem.other(String(said.suffix(400)))
        }
        let id = String(said[range].suffix(8))
        for _ in 0..<12 {
            if try Store.list(in: home).contains(where: { $0.key == id && $0.pid != nil }) { return (id, home) }
            usleep(500_000)
        }
        throw Problem.other("It started there but isn't in Claude's list. The original is still here.")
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
        let pinned = store.pins.contains(id), wasOpen = store.selection == .agent(id)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AgentMove.start(agent, on: account) }
            var left: Error?
            if case .success(let new) = result {
                if pinned { ClaudePins.queue.sync { ClaudePins.set([new.id], pinned: true, in: new.home) } }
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
                    // Stopping the original has already closed it here, which leads to agent view.
                    let reopen = wasOpen && [.agent(id), .home].contains(self.store.selection)
                    if left == nil || new.id == id { self.close(.agent(id)) }
                    self.store.moved(id, to: new.id, in: new.home, keepOld: left != nil) { if reopen { self.open(.agent(new.id)) } }
                    if let left { self.explain("“\(agent.title)” was moved, but the original is still in the list", left.localizedDescription) }
                case .failure(AgentMove.Problem.notTrusted):
                    self.askForTrust(agent, account)
                case .failure(let e):
                    self.explain("“\(agent.title)” wasn't moved", e.localizedDescription + "\n\nNothing has changed.")
                }
            }
        }
    }

    private func explain(_ title: String, _ text: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.beginSheetModal(for: window)
    }

    private func askForTrust(_ agent: Agent, _ account: Account?) {
        guard let window, let cwd = agent.cwd else { return }
        let alert = NSAlert()
        alert.messageText = "Approve \(agent.folder) on \(account?.name ?? "your main account") first"
        alert.informativeText = "Claude asks once for every folder on each account. Open Claude there, choose “Yes, I trust this folder”, close it, then move the agent again.\n\nNothing has changed yet."
        alert.addButton(withTitle: "Open Claude There")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.addLocal(cwd, claude: true, account: account) }
        }
    }
}
