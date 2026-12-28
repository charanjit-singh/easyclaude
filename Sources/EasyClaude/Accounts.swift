import AppKit
import SwiftTerm
import SwiftUI

/// A Claude account saved in cswap.
struct Account: Decodable, Equatable {
    struct Usage: Decodable, Equatable {
        struct Window: Decodable, Equatable { let pct: Double? }
        let fiveHour, sevenDay: Window?
    }
    let number: Int
    let email: String
    let alias: String?
    let organizationUuid: String?
    let active: Bool?
    let usage: Usage?
    let usageStatus: String?

    /// Stays the same when cswap renumbers its accounts.
    var key: String { email + "|" + (organizationUuid ?? "") }
    var name: String { alias ?? Self.short(email) }
    var needsSignIn: Bool { ["relogin_required", "no_credentials"].contains(usageStatus) }
    /// How close it is to its nearest limit.
    var used: Double? { [usage?.fiveHour?.pct, usage?.sevenDay?.pct].compactMap { $0 }.max() }

    static func short(_ email: String) -> String { String(email.prefix { $0 != "@" }) }
    /// Short enough for the sidebar.
    static func label(_ name: String) -> String { name.count > 13 ? name.prefix(12) + "…" : name }
}

/// Claude keeps a separate folder, with its own list of agents, for every account cswap has started it as.
enum Accounts {
    private static let env = ProcessInfo.processInfo.environment
    private static let demo = env["EASYCLAUDE_CLI"] != nil
    /// Nil when trying the app with made-up agents, so real ones never show up.
    private static let folder: URL? = (env["EASYCLAUDE_ACCOUNTS"] ?? (demo ? nil : NSHomeDirectory() + "/.claude-swap-backup/sessions"))
        .map { URL(fileURLWithPath: $0) }

    /// The accounts cswap knows, from the last time we asked.
    private(set) static var all: [Account] = []
    private(set) static var loaded = Date.distantPast

    /// Folders of other accounts that have had background agents.
    static func homes() -> [URL] {
        let all = folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        return all.filter { home in
            let jobs = try? FileManager.default.contentsOfDirectory(at: home.appendingPathComponent("jobs"), includingPropertiesForKeys: [.isDirectoryKey])
            return jobs?.contains { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && $0.pathExtension != "lock" } == true
        }.sorted { $0.path < $1.path }
    }

    static func home(of a: Account) -> URL? {
        let files = folder.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
        return files?.first { $0.lastPathComponent.hasPrefix("\(a.number)-") }
    }

    /// Who is signed in to a Claude folder, or to Claude itself when there's no folder.
    static func email(in home: URL?) -> String? {
        struct Config: Decodable { struct Login: Decodable { let emailAddress: String? }; let oauthAccount: Login? }
        if home == nil, demo { return env["EASYCLAUDE_ACCOUNTS"] == nil ? nil : "personal@example.com" }
        let file = home?.appendingPathComponent(".claude.json") ?? URL(fileURLWithPath: NSHomeDirectory() + "/.claude.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }?.oauthAccount?.emailAddress
    }

    /// Asks cswap, off the main thread. Empty unless it's connected in the Accounts panel, and new enough to start sessions like this.
    static func load(_ done: @escaping ([Account]) -> Void) {
        var waiting = true
        func finish() { if waiting { waiting = false; done(all) } }
        DispatchQueue.global(qos: .userInitiated).async {
            let list = fetch()
            DispatchQueue.main.async { all = list ?? all; loaded = Date(); finish() }
        }
        // On a slow connection, go with what it said last time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: finish)
    }

    /// Nil if cswap didn't answer.
    private static func fetch() -> [Account]? {
        struct List: Decodable { let accounts: [Account] }
        let tool = env["EASYCLAUDE_CSWAP"]
        guard tool != nil || !demo && FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.cache/easyclaude/cswap-connected") else { return [] }
        func ask(_ args: String...) -> Data? {
            try? Store.run([tool ?? "cswap"] + args, executable: URL(fileURLWithPath: "/usr/bin/env"))
        }
        let version = String(decoding: ask("--version") ?? Data(), as: UTF8.self).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard version.count > 1, (version[0], version[1]) >= (1, 8) else { return [] }
        return ask("list", "--json").flatMap { try? JSONDecoder().decode(List.self, from: $0) }?.accounts
    }

    /// The command that starts Claude as this account.
    static func command(_ a: Account) -> [String] {
        // Conversations stay with their account, unless cswap was already set up to share them.
        let shared = home(of: a).map { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.appendingPathComponent("projects").path)) != nil } ?? false
        return [env["EASYCLAUDE_CSWAP"] ?? "cswap", "run", String(a.number)] + (shared ? [] : ["--no-share-history"]) + ["--require-session", "--"]
    }

    // MARK: Choosing

    static let automatic = "automatic"

    static func mostLeft(_ list: [Account]) -> Account? {
        let ready = list.filter { !$0.needsSignIn && $0.used != nil }
        // The one in use wins a tie, because it needs nothing set up.
        return ready.min { ($0.used ?? 0, $0.active == true ? 0 : 1) < ($1.used ?? 0, $1.active == true ? 0 : 1) } ?? list.first { $0.active == true }
    }

    /// What you chose to remember for each folder: an account's key, or "automatic".
    static func remembered(_ folder: String) -> String? { (UserDefaults.standard.dictionary(forKey: "folderAccounts") as? [String: String])?[folder] }
    static func remember(_ choice: String?, for folder: String) {
        var all = UserDefaults.standard.dictionary(forKey: "folderAccounts") as? [String: String] ?? [:]
        all[folder] = choice
        UserDefaults.standard.set(all, forKey: "folderAccounts")
    }
}

final class AccountModel: ObservableObject {
    let folder: String
    let accounts: [Account]
    let best: Account?
    @Published var choice: String
    @Published var remember = true

    init(folder: String, accounts: [Account]) {
        self.folder = folder
        self.accounts = accounts
        best = Accounts.mostLeft(accounts)
        let old = Accounts.remembered(folder)
        choice = accounts.contains { $0.key == old && !$0.needsSignIn } ? old! : Accounts.automatic
    }

    var chosen: Account? { choice == Accounts.automatic ? best : accounts.first { $0.key == choice } }

    /// Moves the choice up or down, skipping accounts that need signing in to.
    func move(_ by: Int) {
        let options = [Accounts.automatic] + accounts.filter { !$0.needsSignIn }.map(\.key)
        let i = options.firstIndex(of: choice) ?? 0
        choice = options[(i + by + options.count) % options.count]
    }
}

struct AccountCard: View {
    @ObservedObject var model: AccountModel
    let start: () -> Void
    let dismiss: () -> Void
    @ObservedObject private var themes = Themes.shared
    private var theme: Theme { themes.current }

    var body: some View {
        OverlayCard(width: 500, dismiss: dismiss) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Claude in \((model.folder as NSString).lastPathComponent)").font(theme.font(15, .semibold)).lineLimit(1)
                Text("Which account should it use?").font(theme.font(13)).opacity(theme.faint(0.6)).padding(.bottom, 8)
                ScrollView {
                    VStack(spacing: 4) {
                        option(Accounts.automatic, "Automatic", "Picks the one with most left" + (model.best.map { ": " + $0.name } ?? ""), nil)
                        ForEach(model.accounts, id: \.key) { a in
                            option(a.key, a.name, a.needsSignIn ? "Sign in again in the Accounts panel" : a.active == true ? "In use now" : nil, a)
                                .disabled(a.needsSignIn).opacity(a.needsSignIn ? 0.45 : 1)
                        }
                    }
                }
                .frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Toggle("Remember for this folder", isOn: $model.remember).toggleStyle(.checkbox).font(theme.font(12.5))
                    Spacer()
                    CardButton(title: "Cancel", action: dismiss)
                    CardButton(title: "Start", primary: true, disabled: model.chosen == nil, action: start)
                }
                .padding(.top, 12)
            }
            .padding(18)
        }
    }

    private func option(_ key: String, _ title: String, _ detail: String?, _ a: Account?) -> some View {
        let on = model.choice == key
        return Button { model.choice = key } label: {
            HStack(spacing: 11) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.system(size: 14)).opacity(on ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(theme.font(13.5, .medium)).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(theme.font(11)).opacity(theme.faint(0.6)).lineLimit(1) }
                }
                Spacer(minLength: 8)
                if let a, !a.needsSignIn {
                    if a.usage == nil {
                        Text(a.usageStatus == "unavailable" ? "checking…" : "").font(theme.font(11)).opacity(theme.faint(0.6))
                    } else {
                        meter("5 hours", a.usage?.fiveHour?.pct)
                        meter("Week", a.usage?.sevenDay?.pct)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: theme.radius(10), style: .continuous).fill(theme.ink.opacity(on ? 0.14 : 0.001)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func meter(_ label: String, _ pct: Double?) -> some View {
        if let pct {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(label) \(Int(pct.rounded()))%").font(theme.font(10.5)).monospacedDigit().lineLimit(1)
                Capsule().fill(theme.ink.opacity(0.16)).frame(height: 4).overlay(alignment: .leading) {
                    Capsule().fill(pct >= 90 ? Color.red : pct >= 70 ? .orange : theme.ink.opacity(0.75)).frame(width: 92 * min(max(pct, 0), 100) / 100)
                }
            }
            .frame(width: 92)
        }
    }
}

extension MainController {
    /// Starts Claude in a folder, asking for the account first if there's more than one and you haven't settled on one.
    func startClaude(in folder: String, ask: Bool = false) {
        Accounts.load { [weak self] list in
            guard let self else { return }
            guard list.count > 1 else { return self.addClaude(in: folder, as: nil) }
            let model = AccountModel(folder: folder, accounts: list)
            let old = Accounts.remembered(folder)
            if !ask, old == model.choice, let a = model.chosen { return self.addClaude(in: folder, as: a) }
            let start = { [weak self] in
                guard let a = model.chosen else { return }
                Accounts.remember(model.remember ? model.choice : nil, for: folder)
                self?.dismissOverlay()
                self?.addClaude(in: folder, as: a)
            }
            self.present(AccountCard(model: model, start: start, dismiss: { [weak self] in self?.dismissOverlay() }), owner: model, closed: {}, key: { e in
                switch e.keyCode {
                case 36, 76: start()
                case 125: model.move(1)
                case 126: model.move(-1)
                default: return false
                }
                return true
            })
        }
    }

    private func addClaude(in folder: String, as account: Account?) {
        // The account in use needs nothing special.
        let other = account.flatMap { $0.active == true ? nil : $0 }
        let from = store.selection
        store.starting = true
        DispatchQueue.global(qos: .userInitiated).async {
            var plan: AgentMove.Plan?
            let result = Result { () -> String in
                let p = try AgentMove.fresh(in: folder, on: other)
                plan = p
                return try AgentMove.start(p)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if case .success(let id) = result, let plan {
                    return self.store.moved(id, to: id, in: plan.home, keepOld: true) {
                        self.store.starting = false
                        // Unless the user went somewhere else in the meantime.
                        if self.store.selection == from { self.open(.agent(id)) }
                    }
                }
                self.store.starting = false
                // Claude has something to ask first, or can say best itself what's wrong.
                self.addLocal(folder, claude: true, account: other)
                if let plan, case .local(let id) = self.store.selection { self.settle(id, plan) }
            }
        }
    }

    /// Claude only starts in the background in folders you trust, and asks that on screen. This waits for the answer.
    /// Your home folder is trusted one session at a time, so there it needs the conversation itself, and that needs a first message.
    func settle(_ id: UUID, _ plan: AgentMove.Plan) {
        let pane = Pane.local(id)
        var ready = 0, tries = 0, sent: Date?, before = Set<String>()
        hold(pane)
        func toBackground(_ term: LocalProcessTerminalView) {
            sent = Date()
            tries += 1
            term.send(txt: "/bg")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { term.send(txt: "\r") }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self, self.terminals[pane] != nil else { return timer.invalidate() }
            let term = self.terminals[pane]!
            if let at = sent {
                self.store.refresh()
                if let new = self.store.agents.first(where: { $0.pid != nil && $0.cwd == plan.cwd && !before.contains($0.key) && $0.home == plan.home }) {
                    timer.invalidate()
                    return self.replace(pane, with: .agent(new.key))
                }
                guard Date().timeIntervalSince(at) > 12 else { return }
                if tries < 3, !self.hasEnded(pane), case .ready = Prompt.read(term) { return toBackground(term) }
                timer.invalidate()
                return self.release(pane)
            }
            guard !self.hasEnded(pane) else { timer.invalidate(); return self.release(pane) }
            // Twice in a row, because it can look ready for a moment while it's still loading.
            guard case .ready = Prompt.read(term) else { ready = 0; return }
            guard let live = self.live(id), live.status == "idle", let session = live.sessionId else { ready = 0; return self.store.refresh() }
            ready += 1
            guard ready >= 2 else { return }
            before = Set(self.store.agents.map(\.key))
            if AgentMove.transcript(session, in: plan.home).flatMap(AgentMove.lastMessage) != nil { return toBackground(term) }
            guard plan.cwd != NSHomeDirectory() else { return }
            // Trusted now, and nothing has been said yet, so start it properly.
            timer.invalidate()
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try AgentMove.start(plan) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard case .success(let new) = result else { return self.release(pane) }
                    self.store.moved(new, to: new, in: plan.home, keepOld: true) { self.replace(pane, with: .agent(new)) }
                }
            }
        }
    }

    /// The Claude session in one of the terminals here.
    private func live(_ id: UUID) -> Agent? {
        guard let shell = Keeper.pid(id) ?? terminals[.local(id)]?.process.shellPid, shell > 0 else { return nil }
        return store.inTerminals.first { a in
            var pid = pid_t(a.pid ?? 0)
            for _ in 0..<8 where pid > 1 {
                if pid == shell { return true }
                var info = proc_bsdinfo()
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return false }
                pid = pid_t(info.pbi_ppid)
            }
            return false
        }
    }
}
