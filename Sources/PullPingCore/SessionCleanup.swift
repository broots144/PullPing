import Foundation

/// Settings → Automations → Clean up session links of finished pull requests (`AppSettings.sessionCleanup`, daily in the app)
/// and `pullping session prune`: drops a link once its pull request or issue was merged or closed `days` days ago. Links of
/// items PullPing no longer tracks are looked up on GitHub; one no account can read (gone, no access, offline, an error)
/// stays, like an open one. Beside it the older rules keep running: `AutomationStore.prune` (30 days after a link was set)
/// and `Store.tick` (an hour after a tracked pull request is merged or closed).
public enum SessionCleanup {
    /// A linked item's state, from tracked state or GitHub.
    public struct Item: Sendable, Equatable {
        public var state: PRState
        /// Merged: when it merged.
        public var closedAt: Date?
        public init(state: PRState, closedAt: Date?) { self.state = state; self.closedAt = closedAt }
    }

    /// An account that may look items up: its token and the owners whose items it tracks (asked first for those).
    public struct Reader: Sendable {
        public var login: String
        public var token: String
        public var owners: Set<String>
        public init(login: String, token: String, owners: Set<String> = []) { self.login = login; self.token = token; self.owners = owners }
    }

    /// What a run found: links removed (or, dry run, that would be), links kept because GitHub couldn't say, and links kept
    /// because their session is open now.
    public struct Outcome: Sendable {
        public var removed: [(link: SessionLink, item: Item)] = []
        public var unknown: [SessionLink] = []
        public var running: [SessionLink] = []
    }

    static let batch = 20

    /// `running` for the app and `session prune`: the candidates that are open in some terminal, registered live or by their agent's files.
    public static func openNow(_ links: [SessionLink]) async -> Set<String> {
        let env = ProcessInfo.processInfo.environment, live = Set(Live.agents(in: Live.directory(env: env)).map(\.conversation))
        return Set(links.filter { live.contains($0.sessionID) || DeliveryDesk.running($0.sessionID, agent: $0.agent, env: env, now: Date()) }.map(\.sessionID))
    }

    /// The enabled accounts as readers, each with the owners of the items it tracks.
    public static func readers(_ accounts: [Account], state: TrackedState, token: (Account) -> String) -> [Reader] {
        accounts.filter(\.enabled).map { a in
            Reader(login: a.login, token: token(a),
                   owners: Set(state.prs.values.filter { $0.accountID == a.id }.compactMap { $0.repo.split(separator: "/").first?.lowercased() }))
        }
    }

    public static func key(_ pr: PRRef) -> String { "\(pr.repo.lowercased())#\(pr.number)" }

    /// The tracked items by `key` (any account's copy).
    public static func tracked(_ state: TrackedState) -> [String: Item] {
        Dictionary(state.prs.values.map { (key(PRRef(repo: $0.repo, number: $0.number)), Item(state: $0.state, closedAt: $0.closedAt)) }) { a, _ in a }
    }

    /// The links to drop: merged or closed at least `days` days before `now`. Open, unknown (not in `known`) or without a
    /// close date: kept.
    public static func drops(_ links: [SessionLink], known: [String: Item], days: Int, now: Date) -> [SessionLink] {
        links.filter { link in
            guard let item = known[key(link.pr)], item.state != .open, let closed = item.closedAt else { return false }
            return now.timeIntervalSince(closed) >= Double(days) * 86_400
        }
    }

    /// `known` plus what GitHub says about the links not in it. Accounts that are the owner or track the owner's items go
    /// first; each asks only for what is still unknown, `batch` per query, one query at a time (GitHub stops a query at 10 s).
    /// A failed query leaves its links unknown.
    public static func resolve(_ links: [SessionLink], known: [String: Item], readers: [Reader], transport: GraphQLTransport) async -> [String: Item] {
        var result = known
        var left = Array(Set(links.map(\.pr).filter { result[key($0)] == nil && $0.repo.split(separator: "/").count == 2 }))
        func score(_ r: Reader) -> Int {
            left.filter { let owner = String($0.repo.split(separator: "/")[0]).lowercased(); return owner == r.login.lowercased() || r.owners.contains(owner) }.count
        }
        for reader in readers.filter({ !$0.token.isEmpty }).sorted(by: { score($0) > score($1) }) where !left.isEmpty {
            let client = GitHubClient(transport: transport, token: reader.token)
            for chunk in left.chunked(batch) {
                guard let found = try? await client.items(chunk) else { break }  // a bad token or a rate limit fails the rest too
                for (ref, item) in found { result[key(ref)] = item }
            }
            left.removeAll { result[key($0)] != nil }
        }
        return result
    }

    /// Looks the links up, then (not `dryRun`) removes the ones to drop from `store`, each only if it is still exactly as read
    /// (a link the CLI set meanwhile stays). `running`: the session ids among the candidates that are open now (kept).
    public static func run(store: AutomationStore, state: TrackedState, readers: [Reader], days: Int, now: Date, dryRun: Bool,
                           transport: GraphQLTransport, running: ([SessionLink]) async -> Set<String> = { _ in [] }) async -> Outcome {
        let links = store.load().sessions
        let known = await resolve(links, known: tracked(state), readers: readers, transport: transport)
        var outcome = Outcome()
        outcome.unknown = links.filter { known[key($0.pr)] == nil }
        var candidates = drops(links, known: known, days: days, now: now)
        if !candidates.isEmpty {
            let busy = await running(candidates)
            outcome.running = candidates.filter { busy.contains($0.sessionID) }
            candidates.removeAll { busy.contains($0.sessionID) }
        }
        let removed = dryRun ? candidates : store.mutate { file -> [SessionLink] in
            let gone = file.sessions.filter { candidates.contains($0) }
            file.sessions.removeAll { candidates.contains($0) }
            return gone
        }
        outcome.removed = removed.compactMap { link in known[key(link.pr)].map { (link, $0) } }
        return outcome
    }

    /// The activity log lines of a run's removals.
    public static func entries(_ outcome: Outcome, at: Date) -> [ActivityEntry] {
        outcome.removed.map { ActivityEntry(linkRemoved: $0.link, item: $0.item, at: at) }
    }
}

/// `GraphQL.items`: `[alias: repository?]`, each with its item (nil: not found, not visible).
private struct ItemRepo: Decodable {
    struct Node: Decodable { var state: String?; var issueState: String?; var closedAt: Date?; var mergedAt: Date? }
    var issueOrPullRequest: Node?
}

extension GitHubClient {
    /// The state of each item GitHub returns; the ones it doesn't are missing. Throws `AccountStatus` when the query fails.
    func items(_ refs: [PRRef]) async throws -> [PRRef: SessionCleanup.Item] {
        var variables: [String: Any] = [:]
        for (i, ref) in refs.enumerated() {
            let parts = ref.repo.split(separator: "/")
            (variables["o\(i)"], variables["n\(i)"], variables["k\(i)"]) = (String(parts[0]), String(parts[1]), ref.number)
        }
        let data: [String: ItemRepo?] = try await run(GraphQL.items(refs.count), variables)
        var result: [PRRef: SessionCleanup.Item] = [:]
        for (i, ref) in refs.enumerated() {
            guard let node = data["i\(i)"]??.issueOrPullRequest else { continue }
            switch node.state ?? node.issueState {
            case "OPEN": result[ref] = .init(state: .open, closedAt: nil)
            case "MERGED": result[ref] = .init(state: .merged, closedAt: node.mergedAt ?? node.closedAt)
            case "CLOSED": result[ref] = .init(state: .closed, closedAt: node.closedAt)
            default: continue
            }
        }
        return result
    }
}

extension AutomationCLI {
    /// `session prune [--older-than <days>] [--dry-run] [--json]`: the days (nil = the setting), dry run, JSON.
    public static func parsePrune(_ args: [String]) throws -> (days: Int?, dryRun: Bool, json: Bool) {
        let (values, flags, positional) = try parse(args, options: ["older-than"], flags: ["dry-run", "json"])
        try noArguments(positional)
        let days = try values["older-than"].map { raw in
            guard let n = Int(raw), (0...365).contains(n) else { throw Usage(message: "--older-than must be 0 to 365 days") }
            return n
        }
        return (days, flags.contains("dry-run"), flags.contains("json"))
    }

    /// `pullping session prune` (async, from `main`): the app's daily cleanup now, with the accounts in `prefs` and their
    /// keychain tokens (`token`), whatever the setting says. Removals go to the activity log at `log`.
    public static func prune(_ args: [String], store: AutomationStore, state: TrackedState, prefs: Prefs, token: (Account) -> String,
                             transport: GraphQLTransport, log: URL?, now: Date,
                             running: ([SessionLink]) async -> Set<String> = { _ in [] }) async -> (output: String, error: String, status: Int32) {
        let options: (days: Int?, dryRun: Bool, json: Bool)
        do { options = try parsePrune(args) } catch { return outcome(error, group: "session") }
        let settings = prefs.data(DefaultsKey.settings).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
        let accounts = (prefs.data(DefaultsKey.accounts).flatMap { try? JSONDecoder().decode([Account].self, from: $0) } ?? []).filter(\.enabled)
        let readers = SessionCleanup.readers(accounts, state: state, token: token)
        let days = options.days ?? settings.sessionCleanupDays
        let result = await SessionCleanup.run(store: store, state: state, readers: readers, days: days, now: now, dryRun: options.dryRun,
                                              transport: transport, running: running)
        if let failure = store.failure { return ("", "pullping: \(failure)", 1) }
        if !options.dryRun, let log { ActivityLog.write(SessionCleanup.entries(result, at: now), appendingTo: log) }
        func ref(_ link: SessionLink) -> String { "\(link.pr.repo) #\(link.pr.number)" }
        if options.json {
            func row(_ link: SessionLink) -> [String: Any] { ["repo": link.pr.repo, "number": link.pr.number, "session": link.sessionID] }
            return (json(["dryRun": options.dryRun, "days": days,
                          "removed": result.removed.map { row($0.link).merging(["state": $0.item.state.rawValue, "closedAt": $0.item.closedAt?.ISO8601Format() ?? ""]) { a, _ in a } },
                          "unknown": result.unknown.map(row), "running": result.running.map(row)]), "", 0)
        }
        var lines = ["\(options.dryRun ? "Would remove" : "Removed") \(result.removed.count) links (merged or closed \(days)+ days ago)\(result.removed.isEmpty ? "." : ":")"]
        lines += result.removed.map { "  \(ref($0.link))  \($0.item.state.rawValue) \($0.item.closedAt.map { String(stamp($0).prefix(10)) } ?? "")  \($0.link.sessionID.prefix(8))…" }
        if accounts.isEmpty { lines.append("No GitHub account in PullPing: only tracked pull requests were checked.") }
        if !result.unknown.isEmpty {
            lines.append("Kept \(result.unknown.count) PullPing couldn't look up on GitHub (no account sees them, or GitHub didn't answer):")
            lines += result.unknown.map { "  \(ref($0))  \($0.sessionID.prefix(8))…" }
        }
        if !result.running.isEmpty { lines.append("Kept \(result.running.count) whose session is open now: " + result.running.map(ref).joined(separator: ", ")) }
        return (lines.joined(separator: "\n"), "", 0)
    }
}
