import Foundation

/// Terminals started here run inside a small helper (Sources/keeper), so they carry on when the app quits.
/// Each has a socket named after it, and `list.json` remembers their names and order.
enum Keeper {
    static let folder: URL = {
        let env = ProcessInfo.processInfo.environment
        // Trying the app with demo agents must never show real terminals.
        let path = env["EASYCLAUDE_STATE"] ?? (env["EASYCLAUDE_CLI"] == nil
            ? NSHomeDirectory() + "/.local/state/easyclaude" : "/tmp/easyclaude-demo-\(getpid())")
        let url = URL(fileURLWithPath: path) // short, because a socket's path can't be longer than 103 bytes
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }()
    private static var list: URL { folder.appendingPathComponent("list.json") }

    /// The helper sits next to the app's own binary.
    static let helper: String? = {
        let path = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
            .resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("keeper").path
        return FileManager.default.isExecutableFile(atPath: path) && socket(UUID()).utf8.count < 104 ? path : nil
    }()

    static func socket(_ id: UUID) -> String { folder.appendingPathComponent(id.uuidString).path }

    /// The program running in a terminal, rather than the helper showing it.
    static func pid(_ id: UUID) -> pid_t? {
        (try? String(contentsOfFile: socket(id) + ".pid", encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .newlines)) }
    }

    static func save(_ all: [LocalSession]) {
        guard helper != nil, let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: list, options: .atomic)
    }

    /// The terminals from last time that are still running. None are after a restart of the Mac.
    static func running() -> [LocalSession] {
        guard helper != nil, let data = try? Data(contentsOf: list),
              let all = try? JSONDecoder().decode([LocalSession].self, from: data) else { return [] }
        return all.filter { run("check", $0.id) }
    }

    @discardableResult
    static func run(_ command: String, _ id: UUID) -> Bool {
        guard let helper, FileManager.default.fileExists(atPath: socket(id)) else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: helper)
        p.arguments = [command, socket(id)]
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
