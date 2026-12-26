import Foundation
import os

/// One line of the activity log: an event PullPing saw and what it did with it, a run it started, or (`action`) what I did
/// with a pop-up (local usage analytics, `UsageReport`: the entries never leave the Mac, no titles or text; not shown in Activity).
public struct ActivityEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case event, run, handler, action }

    /// How a pop-up item left the screen (`Kind.action`), or `windowOpened`.
    public enum UsageAction: String, Codable, Sendable, CaseIterable {
        /// Its buttons: Open (the item, or the group block's Open PullPing), an automation's Run (`automation` = its id), Handle
        /// with Agent's Resume Session / New Session / other choices, Snooze (`automation` = the option), Mute, Dismiss.
        case open, openApp, run, resume, newSession, agentMenu, snooze, mute, dismissItem
        /// Closed without acting: its ✕ (the pop-up's or the group row's), Close All, the auto-hide timer.
        case dismissed, dismissedRow, closedAll, autoHidden
        /// PullPing took it away: handled elsewhere (the list, the menu) or it no longer asks (a review done meanwhile).
        case resolved
        /// The main window opened (no pop-up).
        case windowOpened

        /// A button on the pop-up was used.
        public var acted: Bool { [.open, .openApp, .run, .resume, .newSession, .agentMenu, .snooze, .mute, .dismissItem].contains(self) }
        /// Closed or timed out without a button.
        public var ignored: Bool { [.dismissed, .dismissedRow, .closedAll, .autoHidden].contains(self) }
    }
    /// What the notification panel did with an event; `notShown` comes with a `quiet` reason.
    public enum Panel: String, Codable, Sendable { case banner, alert, notShown }

    /// Why an event showed no panel, in the order `Store.show` checks.
    public enum Quiet: String, Codable, Sendable, CaseIterable {
        /// `activityOnly`: the event asks nothing of me (`Notify.reason` nil). `styleOff`: its reason is Off in Settings
        /// (before 0.7.0: its kind).
        /// `bot`: by a bot or CI, silenced by `AppSettings.ignoreBots`.
        case own, activityOnly, notificationsOff, paused, muted, snoozed, styleOff, bot, dismissed

        /// "Not shown: muted" (app) and the CLI.
        public var label: String {
            switch self {
            case .own: "your own"
            case .activityOnly: "activity only"
            case .notificationsOff: "notifications off"
            case .paused: "paused"
            case .muted: "muted"
            case .snoozed: "snoozed"
            case .styleOff: "off in Settings"
            case .bot: "a bot"
            case .dismissed: "dismissed"
            }
        }

        /// nil = the event gets a panel. `offered`: an ask-mode automation offers a Run button on it, which shows the panel
        /// whatever its reason and style, also for an own event. A dismissed item is quiet only for what does not bring it back (`Attention.bringsBack`).
        public static func reason(_ event: PREvent, pr: TrackedPR, settings: AppSettings, offered: Bool, now: Date) -> Quiet? {
            if event.isOwn && !offered { return event.bot == true ? .bot : .own }
            let need = Notify.reason(event, pr: pr, updates: settings.updates)
            if need == nil && !offered { return .activityOnly }
            if !settings.notificationsEnabled { return .notificationsOff }
            if settings.isPaused(now) { return .paused }
            if pr.muted { return .muted }
            if pr.hidden { return .dismissed }
            if (pr.snoozedUntil ?? .distantPast) > now { return .snoozed }
            if !offered, let need, settings.needStyle(need) == .off { return .styleOff }
            return nil
        }
    }

    public var at: Date
    public var kind: Kind
    /// The account's login, kept after the account is removed.
    public var account = ""
    public var accountID: UUID?
    public var prID: String?
    public var repo = ""
    public var number = 0
    /// Written by others on GitHub: cleaned, at most 200 characters.
    public var title = ""
    public var url: URL?
    // Events (runs: the event that started them, if any).
    public var event: EventKind?
    public var actor: String?
    public var summary: String?
    public var panel: Panel?
    public var quiet: Quiet?
    public var phone: Bool?
    public var own: Bool?
    /// What the event asked of me (`Notify.reason`); nil = Activity only, and on lines from before 0.7.0.
    public var need: NeedReason?
    // Runs and Handle with Agent launches.
    public var automation: String?
    public var ok: Bool?
    public var error: String?
    /// Background runs: the run's id (its draft) and what happened to it.
    public var runID: String?
    public var stage: Stage?
    // Actions (`Kind.action`; `event`, `need` and `automation` as above).
    public var usage: UsageAction?
    /// The pop-up's style (`digest`: a group block row).
    public var style: AlertStyle?
    /// Seconds from shown to `usage`.
    public var seconds: Double?
    /// The pop-up carried an automation's Run button (an ask-mode rule's offer).
    public var offered: Bool?

    /// A background run's step in the log: started, its draft ready, failed (also cancelled, timed out, interrupted), not
    /// started (a cap or a gate), its draft discarded or posted.
    public enum Stage: String, Codable, Sendable {
        case started, ready, failed, refused, discarded, posted

        public var label: String {
            switch self {
            case .started: "Started"
            case .ready: "Ready"
            case .failed: "Failed"
            case .refused: "Not started"
            case .discarded: "Discarded"
            case .posted: "Posted"
            }
        }
    }

    /// The item it is about; its address says whether that is a discussion.
    public var ref: PRRef { PRRef(repo: repo, number: number, page: url?.absoluteString ?? "") }

    public init(at: Date, kind: Kind, pr: TrackedPR, account: String) {
        self.at = at
        self.kind = kind
        self.account = account
        accountID = pr.accountID
        prID = pr.id
        repo = pr.repo
        number = pr.number
        title = PromptTemplate.clean(pr.title, max: 200)
        url = pr.url
    }

    /// A poll event or reminder and what PullPing did with it.
    public init(event e: PREvent, pr: TrackedPR, account: String, panel: Panel, quiet: Quiet?, phone: Bool, updates: UpdateRules, at: Date) {
        self.init(at: at, kind: .event, pr: pr, account: account)
        url = e.url ?? pr.url
        event = e.kind
        actor = e.actor
        summary = e.summary.isEmpty ? nil : e.summary
        self.panel = panel
        self.quiet = quiet
        self.phone = phone
        own = e.isOwn && e.bot != true ? true : nil
        need = quiet == .activityOnly ? nil : Notify.reason(e, pr: pr, updates: updates)
    }

    /// A launch PullPing started (app or `pullping run`); `error` nil = it started.
    /// `scenario` / `prompt`: the handler's run name (`AutomationCLI.runName`).
    public init(run a: Automation, pr: TrackedPR, account: String, event: EventKind?, error: String?, at: Date, scenario: Scenario? = nil,
                prompt: Bool = true) {
        let handler = a.id == Automation.handlerID
        self.init(at: at, kind: handler ? .handler : .run, pr: pr, account: account)
        self.event = event
        automation = AutomationCLI.runName(a, scenario: scenario, prompt: prompt)
        ok = error == nil
        self.error = error
    }

    /// A background run's step; `what` the action ("Review in Background") or, posted, "Review: Request changes as @login".
    public init(background what: String, stage: Stage, pr: TrackedPR, account: String, runID: String?, error: String? = nil, at: Date) {
        self.init(at: at, kind: .run, pr: pr, account: account)
        automation = what
        self.stage = stage
        self.runID = runID
        ok = stage == .failed ? false : stage == .refused ? nil : true
        self.error = error
    }

    /// A switch a `pullping` command flipped, with no pull request: "Background Runs" · "Turned on" · "From the command line".
    public init(setting: String, what: String, by: String, at: Date) {
        self.at = at
        kind = .run
        title = setting
        automation = what
        summary = "From the command line" + (by.isEmpty ? "" : " (by \(by))")
        ok = true
    }

    /// A session link the cleanup removed (`SessionCleanup`): "Linked Sessions" · "Removed octo-org/widgets #12" · "Merged
    /// 2026-11-20 · session 1a2b3c4d". No `prID` (the item may not be tracked), so it is no run in `pullping analytics`.
    public init(linkRemoved link: SessionLink, item: SessionCleanup.Item, at: Date) {
        self.at = at
        kind = .run
        repo = link.pr.repo
        number = link.pr.number
        title = "Linked Sessions"
        if link.pr.discussion == true { url = URL(string: link.pr.text) }  // `ref` reads the kind from it
        automation = "Removed \(link.pr.words)"
        summary = "\(item.state == .merged ? "Merged" : "Closed") \(item.closedAt?.formatted(date: .abbreviated, time: .omitted) ?? "") · session \(link.sessionID.prefix(8))"
        ok = true
    }

    /// A pop-up item that left the screen, or the window opening (`style` nil). No pull request fields: nothing written by others.
    public init(usage: UsageAction, style: AlertStyle? = nil, need: NeedReason? = nil, event: EventKind? = nil, offered: Bool = false,
                seconds: Double? = nil, detail: String? = nil, at: Date) {
        self.at = at
        kind = .action
        self.usage = usage
        self.style = style
        self.need = need
        self.event = event
        self.offered = offered ? true : nil
        self.seconds = seconds
        automation = detail
    }

    /// Lenient: a missing or unreadable field takes its default; only `at` and `kind` are required.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        at = try c.decode(Date.self, forKey: .at)
        kind = try c.decode(Kind.self, forKey: .kind)
        account = value(.account) ?? ""
        accountID = value(.accountID)
        prID = value(.prID)
        repo = value(.repo) ?? ""
        number = value(.number) ?? 0
        title = value(.title) ?? ""
        url = value(.url)
        event = value(.event)
        actor = value(.actor)
        summary = value(.summary)
        panel = value(.panel)
        quiet = value(.quiet)
        phone = value(.phone)
        own = value(.own)
        need = value(.need)
        automation = value(.automation)
        ok = value(.ok)
        error = value(.error)
        runID = value(.runID)
        stage = value(.stage)
        usage = value(.usage)
        style = value(.style)
        seconds = value(.seconds)
        offered = value(.offered)
    }

    /// "Review approved · alice", "Ran Fix CI", "Failed: Fix CI", "Asked: Fix CI": the app row and `pullping activity`.
    public var what: String {
        if let usage { return "Pop-up: \(usage.rawValue)" }
        if let stage { return "\(stage.label): \(automation ?? "")" }
        if prID == nil, kind != .event { return automation ?? "" }  // a setting
        guard kind == .event else { return (ok == false ? "Failed: " : ok == nil ? "Asked: " : "Ran ") + (automation ?? "") }
        let label = event?.label ?? ""
        return actor.map { $0.isEmpty || $0 == "CI" ? label : "\(label) · \($0)" } ?? label
    }

    /// "banner, phone", "not shown: muted", "OK", "failed: <error>"; a run not started (`ok` nil): why, e.g. "its linked session is
    /// working: asked instead".
    public var outcome: String {
        guard kind == .event else { return ok == false ? "failed: \(error ?? "")" : ok == nil ? error ?? "" : "OK" }
        let panel = quiet.map { "not shown: \($0.label)" } ?? self.panel?.rawValue ?? "not shown"
        return phone == true ? "\(panel), phone" : panel
    }
}

/// `activity.jsonl` beside state.json: one JSON object per line, oldest first. Appends never rewrite the file; `compact` drops
/// entries past the kept days or `maxEntries` with one atomic rewrite. File work runs on a background queue, never the caller's.
public final class ActivityLog: @unchecked Sendable {
    public static let maxEntries = 5000
    private static let log = Logger(subsystem: "com.padina.pullping", category: "activity")

    /// `PULLPING_ACTIVITY=<path>` points the app and the CLI at another file (tests, scratch runs).
    public static func defaultURL(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = env["PULLPING_ACTIVITY"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return StateStore.defaultURL.deletingLastPathComponent().appendingPathComponent("activity.jsonl")
    }

    /// nil = memory only (demo, screenshots).
    public let url: URL?
    private let queue = DispatchQueue(label: "com.padina.pullping.activity", qos: .utility)
    /// The queue's copy of the log, oldest first.
    private var entries: [ActivityEntry] = []

    public init(url: URL?) { self.url = url }

    /// Appends to the file and the copy, then hands the whole log, oldest first, to `done` (on the background queue).
    public func append(_ new: [ActivityEntry], done: @escaping @Sendable ([ActivityEntry]) -> Void = { _ in }) {
        guard !new.isEmpty else { return }
        queue.async { [self] in
            if let url { Self.write(new, appendingTo: url) }
            entries += new
            if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }  // the file waits for `compact`
            done(entries)
        }
    }

    /// Re-reads the file (`pullping run` appends too), keeps the last `days` days and at most `maxEntries`, and rewrites the file
    /// when that dropped any. Launch, daily, and when the Activity list appears.
    public func compact(days: Int, now: Date, done: @escaping @Sendable ([ActivityEntry]) -> Void = { _ in }) {
        queue.async { [self] in
            if let url { entries = Self.read(url) }
            let kept = Self.compacted(entries, days: days, now: now)
            // shortcut: a `pullping run` line appended between this read and the rewrite is lost; rare (CLI runs only), fine for a log.
            if kept.count < entries.count, let url { Self.rewrite(kept, to: url) }
            entries = kept
            done(entries)
        }
    }

    /// Waits for the queued file work (tests).
    public func flush() { queue.sync {} }

    public static func compacted(_ entries: [ActivityEntry], days: Int, now: Date) -> [ActivityEntry] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return Array(entries.filter { $0.at >= cutoff }.suffix(maxEntries))
    }

    /// Every line that decodes, oldest first; a missing file is empty, a corrupt line is skipped.
    public static func read(_ url: URL) -> [ActivityEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(ActivityEntry.self, from: Data($0)) }
    }

    /// One `O_APPEND` write, so the app and `pullping run` can both append. Synchronous: the CLI's path.
    public static func write(_ entries: [ActivityEntry], appendingTo url: URL) {
        let data = lines(entries)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return log.error("activity append failed: errno \(errno)") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: data) } catch { log.error("activity append failed: \(error.localizedDescription, privacy: .public)") }
    }

    private static func rewrite(_ entries: [ActivityEntry], to url: URL) {
        do { try lines(entries).write(to: url, options: .atomic) } catch {
            log.error("activity compaction failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func lines(_ entries: [ActivityEntry]) -> Data {
        var data = Data()
        for entry in entries {
            guard let line = try? encoder.encode(entry) else { continue }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        return data
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]  // one line per entry
        return encoder
    }()

    static let decoder = StateStore.decoder
}
