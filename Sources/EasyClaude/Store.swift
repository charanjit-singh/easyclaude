import AppKit
import Combine

struct Agent: Decodable, Equatable {
    let id: String?
    let name: String?
    let cwd: String?
    let state: String?
    let status: String?
    let pid: Int?
    let startedAt: Double?

    var key: String { id ?? "" }
    var title: String { (name?.isEmpty == false ? name : nil) ?? key }
    var folder: String { ((cwd ?? "") as NSString).lastPathComponent }

    enum Group: Int, CaseIterable { case needsYou, working, done }
    var group: Group {
        switch state {
        case "blocked": return .needsYou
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

struct LocalSession: Equatable {
    let id: UUID
    let title: String
    let cwd: String
    let isClaude: Bool
}

/// Single source of truth for the sidebar, the menu and the Touch Bar.
final class Store: ObservableObject {
    @Published private(set) var agents: [Agent] = []
    @Published private(set) var pins: [String] = UserDefaults.standard.stringArray(forKey: "pins") ?? []
    @Published private(set) var error: String?
    @Published var locals: [LocalSession] = []
    @Published var selection: Pane = .home
    @Published var opened: Set<Pane> = []
    /// True while Command is held, to show each agent's number.
    @Published var showNumbers = false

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
        agents.filter { $0.group == group && !pins.contains($0.key) }
    }

    /// Sidebar order, reused by the Touch Bar and Cmd-1...9.
    var ordered: [Agent] { pinned + Agent.Group.allCases.flatMap(unpinned) }

    var needsYouCount: Int { agents.filter { $0.group == .needsYou }.count }

    func agent(_ id: String) -> Agent? { agents.first { $0.key == id } }

    func nextNeedingYou() -> Agent? {
        let waiting = ordered.filter { $0.group == .needsYou }
        guard case .agent(let current) = selection,
              let i = waiting.firstIndex(where: { $0.key == current }) else { return waiting.first }
        return waiting[(i + 1) % waiting.count]
    }

    // MARK: Collapsed sidebar groups

    @Published private(set) var collapsed = Set(UserDefaults.standard.stringArray(forKey: "collapsedGroups") ?? [])

    func toggleCollapsed(_ title: String) {
        if collapsed.remove(title) == nil { collapsed.insert(title) }
        UserDefaults.standard.set(collapsed.sorted(), forKey: "collapsedGroups")
    }

    // MARK: Pins

    func togglePin(_ id: String) {
        if let i = pins.firstIndex(of: id) { pins.remove(at: i) } else { pins.append(id) }
        savePins()
    }

    func movePin(_ id: String, by offset: Int) {
        guard let i = pins.firstIndex(of: id), pins.indices.contains(i + offset) else { return }
        pins.swapAt(i, i + offset)
        savePins()
    }

    private func savePins() { UserDefaults.standard.set(pins, forKey: "pins") }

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
        DispatchQueue.global(qos: .utility).async {
            let result = Self.fetch()
            DispatchQueue.main.async {
                self.polling = false
                switch result {
                case .success(let list):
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
            let data = try run(["agents", "--json"])
            return try JSONDecoder().decode([Agent].self, from: data)
                .filter { $0.id != nil }
                .sorted { ($0.startedAt ?? 0, $0.key) > ($1.startedAt ?? 0, $1.key) }
        }
    }

    @discardableResult
    static func run(_ args: [String], executable: URL = URL(fileURLWithPath: claudePath)) throws -> Data {
        let p = Process()
        p.executableURL = executable
        p.arguments = args
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        // A hung CLI must not freeze the sidebar for good.
        let watchdog = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        watchdog.cancel()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "EasyClaude", code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "\(executable.lastPathComponent) \(args.first ?? "") failed (exit \(p.terminationStatus))"])
        }
        return data
    }
}
