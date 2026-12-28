import AppKit
import Combine

struct Agent: Decodable, Equatable {
    let id: String?
    var name: String?
    let cwd: String?
    let state: String?
    let status: String?
    let pid: Int?
    let startedAt: Double?
    var sessionId: String?
    /// The Claude folder of the account it runs on. Nil for the usual one.
    var home: URL?
    /// Whose account it runs on. Nil when there's only one, so there's nothing to tell apart.
    var account: String?
    /// Only waiting for something to do, like one that was just started or moved. Claude calls that blocked too.
    var isIdle = false

    private enum CodingKeys: String, CodingKey { case id, name, cwd, state, status, pid, startedAt, sessionId }
    /// Points Claude at the right account.
    var environment: [String: String] { home.map { ["CLAUDE_CONFIG_DIR": $0.path] } ?? [:] }

    var key: String { id ?? "" }
    /// Nothing has been said to it yet. Claude then uses its id as its name.
    var isNew: Bool { name == nil || name == "" || name == id }
    var title: String { isNew ? "New Claude" : name! }
    var folder: String { ((cwd ?? "") as NSString).lastPathComponent }

    /// Finished and no longer running. Opening it wakes it up.
    var isAsleep: Bool { pid == nil && group == .done }

    enum Group: Int, CaseIterable { case needsYou, working, done }
    var group: Group {
        switch state {
        case "blocked": return isIdle ? .done : .needsYou
        case "working": return .working
        default: return status == "busy" ? .working : .done
        }
    }
}

extension Agent.Group {
    var label: String { ["Needs you", "Working", "Done"][rawValue] }
    var color: NSColor { [.systemOrange, .systemBlue, .systemGreen][rawValue] }
}

enum Pane: Hashable {
    case home
    case agent(String)
    case local(UUID)
}

struct LocalSession: Equatable, Codable {
    let id: UUID
    var title: String
    let cwd: String
    let isClaude: Bool
    /// Set when it runs on another account than the one in use.
    var account: String?
}

/// Single source of truth for the sidebar, the menu and the Touch Bar.
final class Store: ObservableObject {
    @Published private(set) var agents: [Agent] = []
    @Published private(set) var pins = (UserDefaults.standard.stringArray(forKey: "pins") ?? [])
        .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    @Published private(set) var error: String?
    @Published var locals: [LocalSession] = [] { didSet { if locals != oldValue { Keeper.save(locals) } } }
    @Published var selection: Pane = .home
    @Published var opened: Set<Pane> = []
    /// True while Command is held, to show each agent's number.
    @Published var showNumbers = false
    /// True while Option is held, to show each agent's account.
    @Published var showAccounts = false
    /// Saved accounts, for the menus.
    @Published private(set) var accounts: [Account] = []
    /// True while a new Claude is on its way.
    @Published var starting = false
    /// Claude sessions running in a terminal, here or in another app, rather than in the background.
    private(set) var inTerminals: [Agent] = []
    /// Agents on their way to another account.
    @Published var moving: Set<String> = []

    func refreshAccounts() {
        guard Date().timeIntervalSince(Accounts.loaded) > 60 else { return }
        Accounts.load { [weak self] in if self?.accounts != $0 { self?.accounts = $0 } }
    }

    /// Waits for the moved agent to show up, in the same place among the pins.
    func moved(_ old: String, to new: String, in home: URL?, keepOld: Bool, then: @escaping () -> Void) {
        if old != new, pins.contains(old) {
            // Claude's own pins may have brought the new one in already.
            var list = pins.filter { $0 != new }
            let i = list.firstIndex(of: old)!
            if keepOld { list.insert(new, at: i) } else { list[i] = new }
            pins = list
            savePins()
        }
        if old != new, archive.contains(old) { archive = archive.map { $0 == old ? new : $0 } }
        if !keepOld { agents.removeAll { $0.key == old } }
        var tries = 0
        func check() {
            tries += 1
            if agent(new).map({ $0.home?.path == home?.path }) == true || tries > 20 { return then() }
            refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check)
        }
        check()
    }

    private var timer: Timer?
    private var polling = false
    private var lastPoll = Date.distantPast

    static let claudePath: String = {
        let home = NSHomeDirectory()
        // Point this at another binary to try the app without real sessions (see scripts/demo-claude).
        if let custom = ProcessInfo.processInfo.environment["EASYCLAUDE_CLI"] { return custom }
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "\(home)/.local/bin/claude"
    }()

    /// Our environment without variables leaked from a Claude session that launched us.
    static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("CLAUDE") && $0.key != "AI_AGENT" && $0.key != "NO_COLOR"
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "EasyClaude"
        // Apps opened from Finder get a bare PATH; extensions need the usual tool folders.
        env["PATH"] = ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                       env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }()

    /// Off by default. When on, new sessions start with --dangerously-skip-permissions.
    static var skipPermissions: Bool {
        get { UserDefaults.standard.bool(forKey: "skipPermissions") }
        set { UserDefaults.standard.set(newValue, forKey: "skipPermissions") }
    }
    static var permissionFlag: String { skipPermissions ? " --dangerously-skip-permissions" : "" }

    /// The critter that visits the Touch Bar while it's faded. On by default.
    static var buddy: Bool {
        get { UserDefaults.standard.object(forKey: "buddy") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "buddy") }
    }

    // MARK: Ordering

    var pinned: [Agent] { pins.compactMap { id in agents.first { $0.key == id } } }

    func unpinned(_ group: Agent.Group) -> [Agent] {
        let list = agents.filter { $0.group == group && !pins.contains($0.key) && !archive.contains($0.key) }
        return list.filter { !$0.isAsleep } + list.filter(\.isAsleep)
    }

    /// Sidebar order, reused by the Touch Bar and Cmd-1...9.
    var ordered: [Agent] { pinned + Agent.Group.allCases.flatMap(unpinned) }

    var needsYouCount: Int { ordered.filter { $0.group == .needsYou }.count }

    func agent(_ id: String) -> Agent? { agents.first { $0.key == id } }

    func nextNeedingYou() -> Agent? {
        let waiting = ordered.filter { $0.group == .needsYou }
        guard case .agent(let current) = selection,
              let i = waiting.firstIndex(where: { $0.key == current }) else { return waiting.first }
        return waiting[(i + 1) % waiting.count]
    }

    // MARK: Archive

    /// Agents and terminals put out of sight, newest first. They keep running, but don't alert, count or get a number.
    /// Pinning one, here or in agent view, takes it out.
    @Published private(set) var archive = UserDefaults.standard.stringArray(forKey: "archive") ?? [] {
        didSet { UserDefaults.standard.set(archive, forKey: "archive") }
    }

    var archivedAgents: [Agent] { archive.compactMap(agent) }
    var archivedLocals: [LocalSession] { archive.compactMap { id in locals.first { $0.id.uuidString == id } } }
    var shownLocals: [LocalSession] { locals.filter { !archive.contains($0.id.uuidString) } }

    func isArchived(_ pane: Pane) -> Bool {
        switch pane {
        case .home: return false
        case .agent(let id): return archive.contains(id)
        case .local(let id): return archive.contains(id.uuidString)
        }
    }

    func setArchived(_ pane: Pane, _ on: Bool) {
        let id: String
        switch pane {
        case .home: return
        case .agent(let key): id = key
        case .local(let uuid): id = uuid.uuidString
        }
        // Closed until you open it, or archiving wouldn't put anything out of sight.
        if on, archivedAgents.isEmpty, archivedLocals.isEmpty, !collapsed.contains("Archived") { toggleCollapsed("Archived") }
        if on, pins.contains(id) { togglePin(id) }
        archive = (on ? [id] : []) + archive.filter { $0 != id }
    }

    // MARK: Collapsed sidebar groups

    @Published private(set) var collapsed = Set(UserDefaults.standard.stringArray(forKey: "collapsedGroups") ?? [])

    func toggleCollapsed(_ title: String) {
        if collapsed.remove(title) == nil { collapsed.insert(title) }
        UserDefaults.standard.set(collapsed.sorted(), forKey: "collapsedGroups")
    }

    // MARK: Pins

    func togglePin(_ id: String) {
        let pin = !pins.contains(id)
        if pin { pins.append(id) } else { pins.removeAll { $0 == id } }
        savePins()
        pinChanges += 1
        let home = agent(id)?.home
        ClaudePins.queue.async { ClaudePins.set([id], pinned: pin, in: home) }
    }

    /// Agent view and the sidebar show the same pins. The order here stays your own.
    private func share(_ claude: [String]) {
        guard !UserDefaults.standard.bool(forKey: "pinsShared") else {
            let merged = pins.filter(claude.contains) + claude.filter { !pins.contains($0) }
            if merged != pins { pins = merged; savePins() }
            return
        }
        // The first time, keep what was pinned on either side.
        UserDefaults.standard.set(true, forKey: "pinsShared")
        let mine = pins.filter { !claude.contains($0) }
        pins += claude.filter { !pins.contains($0) }
        savePins()
        if !mine.isEmpty { ClaudePins.queue.async { ClaudePins.set(mine, pinned: true, in: nil) } }
    }

    // MARK: Names

    /// The agent whose name is being edited in the sidebar.
    @Published var editing: String?
    /// New names Claude hasn't reported back yet.
    private var renamed: [String: String] = [:]

    func setName(_ id: String, _ name: String?) {
        renamed[id] = name
        if let name, let i = agents.firstIndex(where: { $0.key == id }) { agents[i].name = name }
    }

    func movePin(_ id: String, by offset: Int) {
        guard let i = pins.firstIndex(of: id), pins.indices.contains(i + offset) else { return }
        pins.swapAt(i, i + offset)
        savePins()
    }

    private func savePins() {
        UserDefaults.standard.set(pins, forKey: "pins")
        if archive.contains(where: pins.contains) { archive.removeAll(where: pins.contains) }
    }
    /// So a list read just before you changed a pin can't undo it.
    private var pinChanges = 0

    // MARK: Polling

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Keep checking in the background: that is when "needs you" alerts matter most.
            let interval: TimeInterval = NSApp.isActive ? 3 : 10
            if Date().timeIntervalSince(self.lastPoll) >= interval { self.refresh() }
        }
    }

    func refresh() {
        guard !polling else { return }
        polling = true
        lastPoll = Date()
        let changes = pinChanges
        DispatchQueue.global(qos: .utility).async {
            let result = Self.fetch()
            // On the pins queue, so a pin you just changed is written before it's read back.
            let homes = [nil] + Set((try? result.get())?.compactMap(\.home) ?? [])
            let shared = ClaudePins.queue.sync { () -> [String]? in
                let each = homes.map { ClaudePins.read(in: $0) ?? ($0.map(ClaudePins.exists) == false ? [] : nil) }
                return each.contains { $0 == nil } ? nil : each.flatMap { $0! }
            }
            DispatchQueue.main.async {
                self.polling = false
                switch result {
                case .success(let all):
                    self.inTerminals = all.filter { $0.id == nil }
                    var list = all.filter { $0.id != nil }
                    for i in list.indices {
                        guard let name = self.renamed[list[i].key] else { continue }
                        if list[i].name == name { self.renamed[list[i].key] = nil } else { list[i].name = name }
                    }
                    if let shared, changes == self.pinChanges { self.share(shared) }
                    if list != self.agents { self.agents = list }
                    if self.error != nil { self.error = nil }
                case .failure(let e):
                    self.error = e.localizedDescription
                }
            }
        }
    }

    private static func fetch() -> Result<[Agent], Error> {
        Result {
            let homes = Accounts.homes()
            var others = [[Agent]](repeating: [], count: homes.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: homes.count) { i in
                // Trouble with one account shouldn't hide its agents, or anyone else's.
                let list = (try? everything(in: homes[i])) ?? lock.withLock { last[homes[i]] } ?? []
                lock.withLock { others[i] = list; last[homes[i]] = list }
            }
            var all = try everything(in: nil)
            let more = others.flatMap { $0 }
            if !more.isEmpty {
                let me = Accounts.email(in: nil).map(Account.short)
                for i in all.indices { all[i].account = me }
                all += more
            }
            all.sort { ($0.startedAt ?? 0, $0.key) > ($1.startedAt ?? 0, $1.key) }
            // While an agent moves to another account it's briefly on both. Show the one that's running.
            let ids = Dictionary(grouping: all.filter { $0.id != nil }, by: \.key).filter { $1.count > 1 }.compactMapValues { $0.first { $0.pid != nil } ?? $0.first }
            return ids.isEmpty ? all : all.filter { a in ids[a.key].map { $0.home == a.home } ?? true }
        }
    }

    /// The last list from each of the other accounts.
    private static var last: [URL: [Agent]] = [:]

    static func list(in home: URL?) throws -> [Agent] { try everything(in: home).filter { $0.id != nil } }

    private static func everything(in home: URL?) throws -> [Agent] {
        let data = try run(["agents", "--json", "--all"], extra: home.map { ["CLAUDE_CONFIG_DIR": $0.path] } ?? [:])
        let account = home.flatMap { Accounts.email(in: $0) }.map(Account.short)
        return try JSONDecoder().decode([Agent].self, from: data).map {
            var a = $0
            (a.home, a.account) = (home, account)
            if a.id != nil, a.isNew, let title = AgentMove.title(of: a) { a.name = title }
            if a.group == .needsYou { a.isIdle = AgentNote.load(a)?.isIdle == true }
            return a
        }
    }

    @discardableResult
    static func run(_ args: [String], executable: URL = URL(fileURLWithPath: claudePath), extra: [String: String] = [:],
                    timeout: Double = 20, errors: Bool = false) throws -> Data {
        let p = Process()
        p.executableURL = executable
        p.arguments = args
        p.environment = environment.merging(extra) { $1 }
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let out = Pipe()
        p.standardOutput = out
        p.standardError = errors ? out : FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // A hung CLI must not freeze the sidebar for good.
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        watchdog.cancel()
        guard p.terminationStatus == 0 else {
            // Whatever it printed explains the problem best.
            let said = String(decoding: data.prefix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "EasyClaude", code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: !said.isEmpty ? said : "\(executable.lastPathComponent) \(args.first ?? "") failed (exit \(p.terminationStatus))"])
        }
        return data
    }
}

/// The pins in Claude's own agent view. Every account has its own.
enum ClaudePins {
    static let queue = DispatchQueue(label: "pins")
    /// Nil when trying the app with made-up agents, so they never end up in your real pins.
    private static let main: URL? = {
        let env = ProcessInfo.processInfo.environment
        return env["EASYCLAUDE_CLI"] != nil && env["CLAUDE_CONFIG_DIR"] == nil ? nil : AgentNote.configFolder
    }()
    private static func file(_ home: URL?) -> URL? { (home ?? main)?.appendingPathComponent("jobs/pins.json") }

    static func exists(in home: URL) -> Bool { file(home).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    static func read(in home: URL?) -> [String]? {
        file(home).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    }

    static func set(_ ids: [String], pinned: Bool, in home: URL?) {
        guard let file = file(home) else { return }
        // Claude guards this file with a lock folder. Hold the same one, so neither side loses a change.
        let lock = file.path + ".lock"
        // Left behind by something that crashed. Claude also gives up on it after 10 seconds.
        if let made = (try? FileManager.default.attributesOfItem(atPath: lock))?[.modificationDate] as? Date, -made.timeIntervalSinceNow > 10 { rmdir(lock) }
        var held = false
        for _ in 0..<20 where !held {
            held = mkdir(lock, 0o755) == 0
            if !held { usleep(50_000) }
        }
        guard held else { return }
        defer { rmdir(lock) }
        // An unreadable file is left alone.
        guard var list = read(in: home) ?? (FileManager.default.fileExists(atPath: file.path) ? nil : []) else { return }
        list.removeAll(where: ids.contains)
        if pinned { list += ids }
        let coder = JSONEncoder()
        coder.outputFormatting = .prettyPrinted
        try? coder.encode(list).write(to: file, options: .atomic)
    }
}
