import AppKit
import Observation
import PullPingCore

/// Sidebar rows and status panel filters: whose turn it is (0.7.0 design §2.1). Needs Me gathers the items that need me
/// from the other rows; every item lives in one of the others (`home`). Hidden items show only under Muted & Hidden.
/// Raw values are stored (panel filter); an unknown one falls back to Needs Me.
enum Filter: String, CaseIterable {
    case needsMe, myPRs, reviews, issues, watching, closed, mutedHidden

    var title: String {
        switch self {
        case .needsMe: "Needs Me"
        case .myPRs: "My Pull Requests"
        case .reviews: "Reviews"
        case .issues: "Issues"
        case .watching: "Watching"
        case .closed: "Closed"
        case .mutedHidden: "Muted & Hidden"
        }
    }

    var symbol: String {
        switch self {
        case .needsMe: "tray"
        case .myPRs: "person"
        case .reviews: "eye"
        case .issues: "smallcircle.filled.circle"
        case .watching: "bubble.left.and.bubble.right"
        case .closed: "archivebox"
        case .mutedHidden: "bell.slash"
        }
    }

    /// The row an item lives in: its bucket's area, or Muted & Hidden while hidden. Never Needs Me.
    static func home(_ pr: TrackedPR) -> Filter {
        if pr.hidden { return .mutedHidden }
        switch Attention.bucket(pr) {
        case .fix, .merge, .waitingReview, .waitingCI, .waitingMerge, .draft: return .myPRs
        case .review, .reReview, .teamReview, .reviewed: return .reviews
        case .issueAssigned, .issueMine, .issueWatched, .issueMentioned: return .issues
        case .watching: return .watching
        case .closed: return .closed
        }
    }

    /// `counting`: the reasons that count (Settings > Menu Bar), for Needs Me.
    func matches(_ pr: TrackedPR, counting: Set<NeedReason>) -> Bool {
        switch self {
        case .needsMe: Attention.needReason(pr, counting: counting) != nil
        case .mutedHidden: pr.muted || pr.hidden
        default: Filter.home(pr) == self
        }
    }

    /// The row's number and dot from a scope's `Store.signals` map. The number counts only the row's "your turn" sections
    /// (Waiting on Others, Reviewed and the rest never count); the dot covers every item the row lists, so Needs Me's is
    /// `newNeeds`. Muted & Hidden has neither.
    func signal(_ map: [Bucket: Signal]) -> Signal {
        func sum(_ buckets: [Bucket]) -> Signal { buckets.compactMap { map[$0] }.reduce(Signal(), +) }
        let reviews: [Bucket] = [.review, .reReview, .teamReview], issues: [Bucket] = [.issueAssigned, .issueMine, .issueWatched, .issueMentioned]
        switch self {
        case .needsMe:
            let all = sum(Bucket.allCases)
            return Signal(needs: all.needs, new: all.newNeeds)
        case .myPRs: return Signal(needs: sum([.fix, .merge]).needs, new: sum([.fix, .merge, .waitingReview, .waitingCI, .waitingMerge, .draft]).new)
        case .reviews: return Signal(needs: sum(reviews).needs, new: sum(reviews + [.reviewed]).new)
        case .issues: return Signal(needs: sum(issues).needs, new: sum(issues).new)
        case .watching: return Signal(new: sum([.watching]).new)
        case .closed: return Signal(new: sum([.closed]).new)
        case .mutedHidden: return Signal()
        }
    }

    /// The list's sections in order, empty ones dropped. `prs` come in `Attention.sorted` order; sections that are not
    /// somebody's queue (Waiting on Others, Reviewed, Watching, Closed…) are re-sorted by latest activity.
    func sections(_ prs: [TrackedPR]) -> [ListSection] {
        func by(_ pr: TrackedPR) -> String {
            let bucket = Attention.bucket(pr)
            switch self {
            case .needsMe:
                if [.review, .reReview, .teamReview].contains(bucket) { return "To Review" }
                if bucket == .issueWatched { return "Issues in My Repositories" }  // by bucket: reading it doesn't move the row
                return !pr.isIssue && pr.roles.contains(.author) ? "Your Pull Requests" : "Mentions, Assigned & Reminders"
            case .myPRs: return [.fix, .merge].contains(bucket) ? "Your Turn" : bucket == .draft ? "Drafts" : "Waiting on Others"
            case .reviews: return [.review, .reReview].contains(bucket) ? "Needs Your Review" : bucket == .teamReview ? "Team Requests" : "Reviewed"
            case .issues:
                return bucket == .issueAssigned ? "Assigned to Me" : bucket == .issueMine ? "Opened by Me" : bucket == .issueWatched ? "In My Repositories" : "Mentioned"
            case .watching, .closed: return ""
            case .mutedHidden: return pr.hidden ? "Hidden" : "Muted"
            }
        }
        let order: [String] = switch self {
        case .needsMe: ["To Review", "Your Pull Requests", "Mentions, Assigned & Reminders", "Issues in My Repositories"]
        case .myPRs: ["Your Turn", "Waiting on Others", "Drafts"]
        case .reviews: ["Needs Your Review", "Team Requests", "Reviewed"]
        case .issues: ["Assigned to Me", "Opened by Me", "In My Repositories", "Mentioned"]
        case .watching, .closed: [""]
        case .mutedHidden: ["Muted", "Hidden"]
        }
        let queues: Set<String> = ["To Review", "Your Pull Requests", "Mentions, Assigned & Reminders", "Your Turn", "Needs Your Review", "Team Requests",
                                   "Assigned to Me", "Opened by Me", "Mentioned", "Issues in My Repositories", "In My Repositories"]
        let grouped = Dictionary(grouping: prs, by: by)
        return order.compactMap { title in
            grouped[title].map { ListSection(title: title, prs: queues.contains(title) ? $0 : Attention.sorted($0, counting: []), collapsed: title == "Drafts") }
        }
    }
}

/// One titled part of a list ("" = untitled); `collapsed` until opened (Drafts).
struct ListSection {
    let title: String
    let prs: [TrackedPR]
    var collapsed = false
}

/// Which accounts a list shows.
enum Scope: Hashable {
    case all, account(UUID)

    func matches(_ pr: TrackedPR) -> Bool {
        if case .account(let id) = self { return pr.accountID == id }
        return true
    }

    func matches(_ entry: ActivityEntry) -> Bool {
        if case .account(let id) = self { return entry.accountID == id }
        return true
    }

    /// `DefaultsKey.panelAccount` value: empty for All Accounts.
    var key: String {
        if case .account(let id) = self { return id.uuidString }
        return ""
    }
}

/// A main-window sidebar row: All Accounts or one account, plus a filter or Activity.
struct SidebarItem: Hashable {
    var scope: Scope
    var filter: Filter
    /// The scope's activity log instead of a pull request list (`filter` unused).
    var activity = false
}

enum Snooze: CaseIterable {
    case minutes15, hour1, hours3, tomorrow

    var title: String {
        switch self {
        case .minutes15: "15 Minutes"
        case .hour1: "1 Hour"
        case .hours3: "3 Hours"
        case .tomorrow: "Tomorrow at 9:00"
        }
    }

    func until(from now: Date) -> Date {
        switch self {
        case .minutes15: now.addingTimeInterval(15 * 60)
        case .hour1: now.addingTimeInterval(3600)
        case .hours3: now.addingTimeInterval(3 * 3600)
        case .tomorrow:
            Calendar.current.date(bySettingHour: 9, minute: 0, second: 0,
                                  of: Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now) ?? now.addingTimeInterval(86_400)
        }
    }
}

extension AccountStatus {
    var word: String {
        switch self {
        case .ok: "Connected"
        case .syncing: "Syncing"
        case .badToken: "Token rejected"
        case .missingScope(let scope): "Missing \(scope) scope"
        case .missingPermission(let permission): permission.isEmpty ? "Missing permission" : "Missing \(permission) permission"
        case .ssoRequired: "Needs SSO"
        case .rateLimited(let resetAt): "Rate limited until \(resetAt.formatted(date: .omitted, time: .shortened))"
        case .offline: "Offline"
        case .failed(let message): "Failed: \(message)"
        }
    }

    var isError: Bool {
        switch self {
        case .ok, .syncing, .offline: false
        default: true
        }
    }
}

/// UI facade over Core. The StateStore does not publish: every change goes through `mutate`, which re-reads it.
@MainActor @Observable
final class Store {
    @ObservationIgnored let state: StateStore
    @ObservationIgnored let undoManager = UndoManager()
    /// false = demo and screenshots: accounts and settings are never written to UserDefaults.
    @ObservationIgnored private let persist: Bool
    @ObservationIgnored private var poller: Poller?
    @ObservationIgnored private var clock: Timer?
    /// Rules and agent hooks, shared with the `pullping hook` CLI; memory only when `!persist`.
    @ObservationIgnored let automationStore: AutomationStore
    /// Runs being launched, by automation · pull request · event (handler: "handler|<pull request>"): a double click starts one.
    @ObservationIgnored private var launching: Set<String> = []
    /// Test seams (QA harness H2/H3): the launcher and the installed-apps check a run uses, and where a failed run's note goes
    /// instead of a beep and a panel. Production leaves the defaults.
    @ObservationIgnored var launcher: (LaunchPlan) async -> (error: String?, note: String, ref: String?) = { await AgentLauncher.launch($0) }
    @ObservationIgnored var installed: (Launcher) -> Bool = { $0.isInstalled }
    @ObservationIgnored private var releasing = false
    /// Sessions a run just started on: Ghostex and the agent don't show it at once, so the next look must not start another.
    @ObservationIgnored private var justStarted: [String: Date] = [:]
    @ObservationIgnored var sessionStates: ([String]) async -> [String: SessionState] = { await AgentLauncher.sessionStates($0) }
    @ObservationIgnored var sessionCloser: ([OpenedSession], [String: String]) async -> [SessionClose.Verdict]? = { await AgentLauncher.closeFinished($0, linked: $1) }
    /// The last look at the sessions to close, and whether one is running.
    @ObservationIgnored private var closeLookAt = Date.distantPast
    @ObservationIgnored private var closing = false
    @ObservationIgnored var failureSink: ((String, String) -> Void)?
    /// Tests: the limit notice's title, text and buttons instead of a note panel.
    @ObservationIgnored var limitSink: ((String, String, [PanelAction]) -> Void)?
    /// Linked pull requests seen tracked since launch: one that leaves tracking loses its link a day later (`tick`).
    @ObservationIgnored private var trackedLinks: Set<String> = []
    /// The clones under Repository Folders (`RepoLocator`), rescanned at a launch when older than a minute or the folders changed.
    @ObservationIgnored private var repoIndex: RepoIndex?
    /// Earlier-session searches run one at a time, after the previous one.
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var finding: Set<String> = []
    /// Background runs whose process runs now, by run id (at most `BackgroundSettings.maxRunning`).
    @ObservationIgnored private var backgroundJobs: [String: BackgroundJob] = [:]
    /// Everything PullPing saw and did (`activity.jsonl`); memory only when `!persist`.
    @ObservationIgnored let activityLog: ActivityLog
    @ObservationIgnored private var activityCompactedAt = Date.distantPast
    /// The last session-link cleanup (`cleanUpSessions`): the first clock tick after launch runs one.
    @ObservationIgnored private var sessionCleanupAt = Date.distantPast
    /// The activity log, oldest first, without pop-up usage lines; the file's copy, updated after each write.
    private(set) var activity: [ActivityEntry] = []
    /// Earlier sessions found per pull request (`SessionFinder`), misses too; kept 10 minutes.
    private(set) var found: [String: (candidate: SessionCandidate?, scanned: Int, at: Date)] = [:]

    /// Saved merged with what is stored (`Account.merged`, `AppSettings.merged`): a `pullping accounts|settings` change since the
    /// last reload survives the save, and comes into these on the next tick (`reloadPrefs`).
    var accounts: [Account] {
        didSet {
            if persist { Account.save(Account.merged(stored: UserDefaults.standard.data(forKey: DefaultsKey.accounts), old: oldValue, new: accounts)) }
            pruneRepoFilters()
        }
    }
    var settings: AppSettings {
        didSet { if persist { AppSettings.merged(stored: UserDefaults.standard.data(forKey: DefaultsKey.settings), old: oldValue, new: settings).save() } }
    }
    private(set) var tracked: TrackedState
    /// Re-read from disk with `tracked` (no cache): a CLI change shows within one clock tick.
    private(set) var automationFile: AutomationFile
    var statuses: [UUID: AccountStatus] = [:]
    var syncing = false
    var offline = false
    /// Re-read every 30 s so relative times stay current without a per-view timer.
    private(set) var now = Date()
    /// Main-window sidebar row; nil only in screenshots. Read `listSelection`.
    var selection: SidebarItem? = SidebarItem(scope: .all, filter: .needsMe)
    /// Main-window selection; the Pull Request menu acts on it.
    var selectedIDs: Set<String> = []
    /// The selected item while exactly one is selected (the detail pane, auto mark-read); setting it selects only that one.
    var selectedID: String? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }
    /// The Remind Me sheet's items (Custom…, R, ⌃⌘R); nil = no sheet.
    var remindIDs: Set<String>?
    /// The lists' Repository choice (`owner/name`, "" = All Repositories): the main window's and the menu-bar panel's, apart
    /// like their account and filter. A view option only: counts, dots and notifications never follow it. Memory only, so
    /// an update or a relaunch never comes back hiding rows.
    var repoFilter = ""
    var panelRepoFilter = ""
    /// Activity entries after this are new: the sidebar dot and the feed's New section. Set when the feed is left.
    var activitySeenAt: Date { didSet { if persist { UserDefaults.standard.set(activitySeenAt, forKey: DefaultsKey.activitySeenAt) } } }
    /// Phone notification secrets: keychain only. The demo store never reads or writes the keychain.
    var ntfyToken: String { didSet { if persist { Keychain.set(Keychain.ntfyTokenService, ntfyToken) } } }
    var ntfyFallbackURL: String { didSet { if persist { Keychain.set(Keychain.ntfyFallbackService, ntfyFallbackURL) } } }

    init(state: StateStore, accounts: [Account], settings: AppSettings, persist: Bool) {
        self.state = state
        self.accounts = accounts
        self.settings = settings
        self.persist = persist
        tracked = state.state
        automationStore = AutomationStore(url: persist ? AutomationStore.defaultURL : nil)
        automationFile = automationStore.load()
        activityLog = ActivityLog(url: persist ? ActivityLog.defaultURL() : nil)
        activitySeenAt = persist ? UserDefaults.standard.object(forKey: DefaultsKey.activitySeenAt) as? Date ?? Date() : Date()
        ntfyToken = persist ? Keychain.get(Keychain.ntfyTokenService) : ""
        ntfyFallbackURL = persist ? Keychain.get(Keychain.ntfyFallbackService) : ""
    }

    /// The running app: the real state file, or a memory-only fixture store with `PULLPING_DEMO=1`.
    static func launch() -> Store {
        if ProcessInfo.processInfo.environment["PULLPING_DEMO"] == "1" {
            let store = Fixtures.sampleStore()
            store.startClock()
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                store.show(Fixtures.demoEvents(store))
            }
            return store
        }
        let store = Store(state: StateStore(url: StateStore.defaultURL), accounts: Account.load(), settings: AppSettings.load(), persist: true)
        store.start()
        return store
    }

    func start() {
        let poller = Poller(transport: URLSessionTransport(), tokenProvider: { Keychain.get($0.tokenService) },
                            refreshToken: { Keychain.get($0.refreshService) },
                            saveTokens: { await self.saveTokens($0, $1) },
                            state: state, settings: { AppSettings.load() })
        self.poller = poller
        syncing = !accounts.filter(\.enabled).isEmpty
        Task { await poller.start(accounts: { await self.accounts }, onReport: { await self.handle($0) }) }
        startClock()
        compactActivity()
        applyRequests()  // queued while PullPing was not running
        // Runs that were running when PullPing quit stay interrupted; the queue goes on.
        automationStore.mutate { BackgroundQueue.recover(&$0.runs, now: Date()) }
        reload()
        pumpBackground()
    }

    private func startClock() {
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        timer.tolerance = 3
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    // MARK: Derived

    var enabledIDs: Set<UUID> { Set(accounts.filter(\.enabled).map(\.id)) }

    /// PRs of enabled accounts in `Attention.sorted` order.
    var prs: [TrackedPR] {
        let enabled = enabledIDs
        return Attention.sorted(tracked.prs.values.filter { enabled.contains($0.accountID) }, counting: settings.badgeReasons)
    }

    /// The menu-bar number (Settings > Menu Bar > Menu bar count).
    var badgeCount: Int { Attention.badgeCount(Array(tracked.prs.values), enabledAccounts: enabledIDs, mode: settings.badgeMode, counting: settings.badgeReasons) }
    /// "2 to review · 1 ready to merge": the status item's label (the panel header takes its segment's).
    var breakdown: String { Attention.breakdown(prs, counting: settings.badgeReasons) }
    var isPaused: Bool { settings.isPaused(now) }

    /// `repo`: only that repository (`activeRepo`); nil = all.
    func prs(_ scope: Scope, _ filter: Filter, repo: String? = nil) -> [TrackedPR] {
        prs.filter { scope.matches($0) && filter.matches($0, counting: settings.badgeReasons) && RepoFilter.matches($0.repo, repo) }
    }

    /// The Repository choices: the repositories of every tracked item in the scope (closed, muted and hidden ones too).
    func repos(_ scope: Scope) -> [String] {
        let enabled = enabledIDs  // not `prs`: a name list needs no `Attention.sorted` pass
        return RepoFilter.repos(tracked.prs.values.lazy.filter { enabled.contains($0.accountID) && scope.matches($0) })
    }

    /// A stored Repository choice in the scope's spelling; nil (All Repositories) when the scope has no such repository.
    func activeRepo(_ stored: String, _ scope: Scope) -> String? { stored.isEmpty ? nil : RepoFilter.active(stored, in: repos(scope)) }

    /// A Repository choice no enabled account tracks any more goes back to All Repositories, so a new item there weeks later
    /// does not narrow the list again on its own. A scope switch keeps it (another account may still have it).
    private func pruneRepoFilters() {
        guard !repoFilter.isEmpty || !panelRepoFilter.isEmpty else { return }
        let all = repos(.all)
        if !repoFilter.isEmpty, RepoFilter.active(repoFilter, in: all) == nil { repoFilter = "" }
        if !panelRepoFilter.isEmpty, RepoFilter.active(panelRepoFilter, in: all) == nil { panelRepoFilter = "" }
    }

    /// The scope's indicators by bucket (enabled accounts only): read rows with `Filter.signal`, a whole scope (account
    /// segment, header) with `values.reduce(Signal(), +)`. In the app the number always means "need you", whatever the
    /// menu-bar count shows. Call once per view body.
    func signals(_ scope: Scope) -> [Bucket: Signal] {
        let enabled = enabledIDs
        return Attention.signals(tracked.prs.values.lazy.filter { enabled.contains($0.accountID) && scope.matches($0) },
                                 counting: settings.badgeReasons, now: now)
    }

    /// Items new in any enabled account: the menu-bar dot and its "N new".
    var newCount: Int { signals(.all).values.reduce(0) { $0 + $1.new } }
    /// Settings > Menu Bar: the menu-bar dot is on, and the count isn't All unread (that number already counts unread).
    var menuBarDot: Bool { settings.menuBarDot && settings.badgeMode != .allUnread }

    /// The sidebar row the list shows: per-account layout has no All Accounts rows, a removed account falls back.
    var listSelection: SidebarItem {
        var item = selection ?? SidebarItem(scope: .all, filter: .needsMe)
        item.scope = resolve(item.scope)
        return item
    }

    /// Status panel scope from its stored account id.
    func panelScope(_ key: String) -> Scope { resolve(UUID(uuidString: key).map(Scope.account) ?? .all) }

    private func resolve(_ scope: Scope) -> Scope {
        if case .account(let id) = scope, account(id) != nil { return scope }
        return settings.inboxLayout == .perAccount ? accounts.first.map { .account($0.id) } ?? .all : .all
    }
    var multiAccount: Bool { accounts.count > 1 }
    var lastPollAt: Date? { tracked.lastPollAt.filter { enabledIDs.contains($0.key) }.values.max() }
    var selectedPR: TrackedPR? { selectedID.flatMap { tracked.prs[$0] } }
    var errorAccounts: [Account] { accounts.filter { $0.enabled && statuses[$0.id]?.isError == true } }
    var hasError: Bool { !errorAccounts.isEmpty }
    /// Enabled accounts that have never finished a poll.
    var firstSync: [Account] { accounts.filter { $0.enabled && tracked.lastPollAt[$0.id] == nil } }

    /// The scope has activity after `activitySeenAt` (the log is oldest first).
    func hasNewActivity(_ scope: Scope) -> Bool { (activity.last { scope.matches($0) }?.at ?? .distantPast) > activitySeenAt }

    func account(_ id: UUID) -> Account? { accounts.first { $0.id == id } }
    func login(for pr: TrackedPR) -> String? { multiAccount ? account(pr.accountID).map(\.displayName) : nil }

    /// Status item accessibility label (MBX-6): what the count means, and Pause.
    var menuBarLabel: String {
        if hasError { return "PullPing, account error" }
        if offline { return "PullPing, offline" }
        var parts = ["PullPing"]
        switch settings.badgeMode {
        case .needsMe where !breakdown.isEmpty: parts.append(breakdown)
        case .allUnread where badgeCount > 0: parts.append("\(badgeCount) need attention")
        default: break
        }
        let new = menuBarDot ? newCount : 0
        if new > 0 { parts.append("\(new) new") }
        if let until = settings.pausedUntil, isPaused { parts.append("notifications paused until \(until.formatted(date: .omitted, time: .shortened))") }
        return parts.joined(separator: ", ")
    }

    var freshness: String {
        if syncing { return "Syncing…" }
        let age = lastPollAt.map { relativeAge($0, now: now) }
        if offline { return age.map { "Offline — showing data from \($0)" } ?? "Offline" }
        return age.map { "Updated \($0)" } ?? "Not updated yet"
    }

    // MARK: Polling

    func refresh() { poll(.manual) }

    func poll(_ reason: PollReason) {
        guard let poller else { return }
        syncing = true
        let accounts = self.accounts
        Task {
            await handle(await poller.pollAll(accounts: accounts, reason: reason))
        }
    }

    func setPaused(_ paused: Bool) {
        guard let poller else { return }
        Task { await poller.setPaused(paused) }
        if !paused { poll(.wake) }
    }

    func handle(_ report: PollReport) async {
        syncing = false
        offline = report.offline
        for (id, result) in report.results { statuses[id] = result.status }
        reload()
        let resumed = await resumeWaiting()
        // Pushes that wait for a first review: is that review's session still working?
        let first = Dictionary(automationFile.queuedRuns.filter { $0.firstReview != nil }.compactMap { q in
            tracked.prs[q.event.prID].flatMap { link(for: $0) }.map { (q.event.prID, $0.sessionID) }
        }, uniquingKeysWith: { a, _ in a })
        let reviewing = first.isEmpty ? [:] : await states(Array(Set(first.values)))
        let idle = first.filter { _, id in
            switch reviewing[id] { case .closed, .open: true; case .busy, nil: false }
        }
        let stacks = Set(Stacks.keys(tracked.prs).keys)
        let missed = report.offline ? [] : catchUp(report.events, started: resumed)
        let plan = AutomationMatcher.plan(events: report.events, prs: tracked.prs, automations: automationFile.automations, runs: automationFile.runs,
                                          settingsEnabled: automationFile.enabled, paused: isPaused, accounts: accounts, now: now,
                                          sessions: automationFile.sessions, background: automationFile.background.enabled,
                                          queue: automationFile.queuedRuns + missed, budget: settings.autoRunsPerPoll, started: resumed, stacked: stacks,
                                          idle: Set(idle.keys))
        let wasQueued = Set(automationFile.queuedRuns.map { "\($0.event.prID)|\($0.event.id)" })
        saveQueue(plan.queued, logged: plan.auto + plan.offers + plan.limited + plan.failed + plan.skipped.map { $0.0 })
        let going = Set((plan.auto.map(\.event) + plan.queued.map(\.event)).map { "\($0.prID)|\($0.id)" })
        record(missed.filter { going.contains("\($0.event.prID)|\($0.event.id)") }.compactMap { q in
            guard let pr = tracked.prs[q.event.prID], let a = automationFile.automations.first(where: { $0.id == q.automationID }) else { return nil }
            var entry = ActivityEntry(run: a, pr: pr, account: account(pr.accountID)?.login ?? "", event: q.event.kind, error: nil, at: Date())
            (entry.ok, entry.error) = (nil, "missed earlier, starting now")
            return entry
        })
        record(plan.skipped.map { m, why in
            var entry = ActivityEntry(run: m.automation, pr: m.pr, account: account(m.pr.accountID)?.login ?? "", event: m.event.kind, error: nil, at: Date())
            entry.ok = nil
            entry.error = "not started: \(why)"
            return entry
        })
        record(plan.limited.map { m in
            var entry = ActivityEntry(run: m.automation, pr: m.pr, account: account(m.pr.accountID)?.login ?? "", event: m.event.kind, error: nil, at: Date())
            entry.ok = nil
            entry.error = "not started: \(limitWords(m)) (Runs per \(m.automation.itemNoun))"
            return entry
        })
        noticeLimit(plan.limited)
        record(plan.failed.map { m in
            var entry = ActivityEntry(run: m.automation, pr: m.pr, account: account(m.pr.accountID)?.login ?? "", event: m.event.kind, error: nil, at: Date())
            entry.ok = nil
            entry.error = "not started: \(AutomationMatcher.failureCap) starts failed here, the last with: \(lastError(m)). A new commit gets new tries"
            return entry
        })
        noticeFailed(plan.failed)
        // An automatic run never focuses a session, and never types into one the user may be typing in: one that is busy in
        // Ghostex becomes an offer with Go to Session.
        // It waits (`waitingRuns`) and starts once that session is free.
        let stacked = plan.auto.filter { stacks.contains($0.pr.id) && Stacks.holds($0.automation, $0.event) }
        hold(stacked)
        let (live, unsure) = await startAutomatic(plan.auto.filter { !stacked.contains($0) }, taken: Set(resumed.compactMap(ghostexSession)))
        await releaseStacks()
        // Before the new events: a panel about a review that already happened goes first.
        NotificationPanels.shared.dropStaleReviews(tracked.prs)
        // A new pull request's seeded history stays out of panels and the activity log. Own events go on: `show` logs them
        // and shows one only when an automation offers to run on it ("when I merge it, …").
        // A queued run that comes back as an offer (or live in Ghostex) has no event in this report: show its panel again
        // with the button, without a second phone push or Activity line.
        let inReport = Set(report.events.map { "\($0.prID)|\($0.id)" })
        var seen = inReport
        let offers = plan.offers + live + unsure
        let replay = offers.map(\.event).filter { wasQueued.contains("\($0.prID)|\($0.id)") && seen.insert("\($0.prID)|\($0.id)").inserted }
        show(report.events.filter { $0.seeded != true } + replay, offers: offers, live: live,
             replayed: Set(replay.map { "\($0.prID)|\($0.id)" }))
    }

    /// Runs an automatic review rule missed (`CatchUp`), for this check's queue. Saved before anything starts: once per commit.
    private func catchUp(_ events: [PREvent], started: [AutomationMatcher.Match]) -> [QueuedRun] {
        guard automationFile.enabled, !isPaused else { return [] }
        let busy = automationFile.queuedRuns.map(\.event.prID) + (automationFile.waitingRuns + automationFile.stackRuns).map(\.event.prID) + started.map(\.pr.id)
        var heads = automationFile.heads
        let missed = CatchUp.missed(heads: &heads, prs: tracked.prs, automations: automationFile.automations, runs: automationFile.runs, busy: Set(busy),
                                    events: events, accounts: accounts, sessions: automationFile.sessions, now: now)
        if heads != automationFile.heads {
            automationStore.mutate { $0.heads = heads }
            automationFile.heads = heads
        }
        return missed
    }

    private func limitWords(_ m: AutomationMatcher.Match) -> String {
        let n = m.automation.maxRunsPerPR
        return "it already ran \(n) \(n == 1 ? "time" : "times") on this \(m.automation.itemNoun)"
    }

    /// Automatic runs that only their rule's runs per pull request stopped: one notice per rule and pull request
    /// (`AutomationFile.noteLimit`), whose Run Anyway goes past the limit once.
    private func noticeLimit(_ stopped: [AutomationMatcher.Match]) {
        guard settings.notificationsEnabled, !stopped.isEmpty else { return }
        let new = automationStore.mutate { file in stopped.filter { file.noteLimit($0.automation, prID: $0.pr.id) } }
        automationFile.limitNotices = automationStore.load().limitNotices
        for m in new {
            let a = m.automation
            notice(m, title: "\(a.name) reached its limit",
                   text: "\(m.pr.repo) #\(m.pr.number): \(limitWords(m)). Raise Runs per \(a.itemNoun) in Settings → Automations.", pastLimit: true)
        }
    }

    private func lastError(_ m: AutomationMatcher.Match) -> String {
        automationFile.runs.last { $0.automationID == m.automation.id && $0.prID == m.pr.id && !$0.ok }?.detail ?? "unknown error"
    }

    /// Automatic runs stopped by failed starts: one notice per rule and pull request, and one for an error that hits several
    /// (`AutomationFile.noteFailure`).
    private func noticeFailed(_ stopped: [AutomationMatcher.Match]) {
        guard settings.notificationsEnabled, !stopped.isEmpty else { return }
        let now = Date()
        let new = automationStore.mutate { file in stopped.filter { file.noteFailure($0.automation, prID: $0.pr.id, error: lastError($0), now: now) } }
        automationFile.failureNotices = automationStore.load().failureNotices
        for m in new {
            notice(m, title: "\(m.automation.name) can't start",
                   text: "\(m.pr.repo) #\(m.pr.number): \(AutomationMatcher.failureCap) starts failed, the last with: \(lastError(m)). It tries again after the next commit. The same error on other pull requests is only listed in Activity.",
                   pastLimit: false)
        }
    }

    private func notice(_ m: AutomationMatcher.Match, title: String, text: String, pastLimit: Bool) {
        let a = m.automation
        let actions = [
            PanelAction(id: a.id, title: "Run Anyway", run: { [weak self] in
                self?.run(a, prID: m.pr.id, event: m.event, pastLimit: pastLimit)
            }, symbol: "play.fill"),
            PanelAction(id: Automation.backgroundID, title: "Open Settings", run: { SettingsWindow.shared.show(tab: "Automations") }),
        ]
        if let limitSink { limitSink(title, text, actions) } else { NotificationPanels.shared.show(note: text, title: title, id: UUID(), actions: actions) }
    }

    /// `sessionStates`, with the sessions a run went to moments ago taken.
    private func states(_ ids: [String]) async -> [String: SessionState] {
        var states = await sessionStates(ids)
        for (id, at) in justStarted where Date().timeIntervalSince(at) < 120 { states[id] = .busy(.turn) }
        return states
    }

    /// Puts a stack's runs aside until it goes quiet. Saved before anything starts, so a restart keeps them.
    func hold(_ matches: [AutomationMatcher.Match], at now: Date = Date()) {
        guard !matches.isEmpty else { return }
        automationStore.mutate { file in
            for m in matches { file.stackRuns = Stacks.adding(WaitingRun(automationID: m.automation.id, event: m.event, sessionID: "", since: now,
                                                                         why: WaitReason.stack.rawValue), to: file.stackRuns) }
        }
        automationFile.stackRuns = automationStore.load().stackRuns
    }

    /// Starts one run for each held stack that went quiet and whose session is free (`Stacks.release`).
    func releaseStacks(now: Date = Date()) async {
        let held = automationFile.stackRuns
        guard !held.isEmpty, !releasing else { return }
        releasing = true
        defer { releasing = false }
        let states = await states(Array(Set(held.compactMap { w in tracked.prs[w.event.prID].flatMap { link(for: $0)?.sessionID } })))
        let result = Stacks.release(held: held, state: { states[$0] ?? .busy(.unknown) }, prs: tracked.prs, automations: automationFile.automations,
                                    runs: automationFile.runs, settingsEnabled: automationFile.enabled, paused: isPaused, accounts: accounts,
                                    now: now, sessions: automationFile.sessions, count: settings.autoRunsPerPoll)
        let kept = Dictionary(result.keep.map { ("\($0.automationID)|\($0.event.prID)|\($0.event.id)", $0.why) }, uniquingKeysWith: { a, _ in a })
        let done = Set(held.map { "\($0.automationID)|\($0.event.prID)|\($0.event.id)" }).subtracting(kept.keys)
        automationStore.mutate { file in
            file.stackRuns.removeAll { done.contains("\($0.automationID)|\($0.event.prID)|\($0.event.id)") }
            for i in file.stackRuns.indices {
                let w = file.stackRuns[i]
                if let why = kept["\(w.automationID)|\(w.event.prID)|\(w.event.id)"] { file.stackRuns[i].why = why }
            }
        }
        automationFile.stackRuns = automationStore.load().stackRuns
        record(result.dropped.compactMap { w, why in
            guard let pr = tracked.prs[w.event.prID], let a = automationFile.automations.first(where: { $0.id == w.automationID }) else { return nil }
            var entry = ActivityEntry(run: a, pr: pr, account: account(pr.accountID)?.login ?? "", event: w.event.kind, error: nil, at: Date())
            entry.ok = nil
            entry.error = "stack run dropped: \(why)"
            return entry
        })
        noticeLimit(AutomationMatcher.limited(result.dropped, prs: tracked.prs, automations: automationFile.automations))
        noticeFailed(AutomationMatcher.failed(result.dropped, prs: tracked.prs, automations: automationFile.automations))
        for match in result.start {
            run(match.automation, prID: match.pr.id, event: match.event, auto: true, handOff: match.handOff, also: match.also)
        }
    }

    /// Closes the sessions PullPing opened whose agent is done (`SessionClose`), and says once when one waits on the user or its
    /// agent stopped.
    func closeSessions(now: Date = Date()) async {
        let opened = automationFile.openedSessions
        guard !opened.isEmpty, !closing else { return }
        (closing, closeLookAt) = (true, now)
        defer { closing = false }
        let linked = Dictionary(opened.compactMap { o in tracked.prs[o.prID].flatMap { link(for: $0) }.map { (o.prID, $0.sessionID) } }, uniquingKeysWith: { a, _ in a })
        guard let verdicts = await sessionCloser(opened, linked) else { return }
        var kept: [OpenedSession] = [], entries: [ActivityEntry] = []
        for (one, verdict) in zip(opened, verdicts) {
            var one = one
            let pr = tracked.prs[one.prID], rule = automationFile.automations.first { $0.id == one.automationID }
            func log(_ text: String) {
                guard let pr, let rule else { return }
                var entry = ActivityEntry(run: rule, pr: pr, account: account(pr.accountID)?.login ?? "", event: nil, error: nil, at: Date())
                (entry.ok, entry.error) = (nil, text)
                entries.append(entry)
            }
            func tell(_ title: String, _ text: String) {
                guard !one.noticed else { return }
                one.noticed = true
                log(text)
                guard settings.notificationsEnabled, let pr else { return }
                let ref = one.ref
                let action = PanelAction(id: one.automationID, title: "Go to Session", run: { AgentLauncher.show(ref: ref) }, symbol: "terminal")
                let text = "\(pr.repo) #\(pr.number): \(text)."
                if let limitSink { limitSink(title, text, [action]) } else { NotificationPanels.shared.show(note: text, title: title, id: UUID(), actions: [action]) }
            }
            let name = rule?.name ?? "An automatic run"
            switch verdict {
            case .gone: continue
            case .close: log("session closed: its agent was done"); continue
            case .leave(let why):
                if !one.handOff { log("session left open: \(why)") }
                continue
            case .asks(let what): tell("\(name) waits for you", "its session waits on you (\(what)) and stays open")
            case .stopped: tell("\(name) stopped", "its agent is not running any more; its window shows why")
            case .wait: break
            }
            one.noAgentSince = verdict == .wait(SessionClose.noAgent) ? one.noAgentSince ?? now : verdict == .stopped ? one.noAgentSince : nil
            kept.append(one)
        }
        automationStore.mutate { file in
            file.openedSessions = file.openedSessions.filter { o in !opened.contains { $0.ref == o.ref } } + kept
        }
        automationFile.openedSessions = automationStore.load().openedSessions
        record(entries)
    }

    /// Starts a poll's automatic runs: the linked session resumed when it is closed, a new one that asks it (`HandOff`) when it is
    /// open and idle.
    /// The rest wait and are logged: `live` (the session is busy, or `taken`: one run per session per poll) and `unsure` (Ghostex
    /// gave no answer, and a second copy on one session is worse than asking).
    func startAutomatic(_ matches: [AutomationMatcher.Match], taken: Set<String> = [])
        async -> (live: [AutomationMatcher.Match], unsure: [AutomationMatcher.Match]) {
        var live: [AutomationMatcher.Match] = [], unsure: [AutomationMatcher.Match] = [], waits: [WaitingRun] = []
        var log: [(match: AutomationMatcher.Match, why: WaitReason)] = []
        var taken = taken, started: [(session: String, prID: String)] = [], covered: [AutomationMatcher.Match] = []
        let states = await states(Array(Set(matches.compactMap(ghostexSession))))
        for match in matches {
            guard let id = ghostexSession(match) else {
                run(match.automation, prID: match.pr.id, event: match.event, auto: true)
                continue
            }
            if started.contains(where: { $0.session == id && $0.prID == match.pr.id }) {
                covered.append(match)
                continue
            }
            var why = WaitReason.turn
            if !taken.contains(id) {
                switch states[id] ?? .busy(.unknown) {
                case .busy(let reason): why = reason
                case .closed, .open:
                    taken.insert(id)
                    started.append((id, match.pr.id))
                    var handOff: Peer?
                    if case .open(let peer)? = states[id] { handOff = peer }
                    run(match.automation, prID: match.pr.id, event: match.event, auto: true, handOff: handOff)
                    continue
                }
            }
            if why == .unknown { unsure.append(match) } else { live.append(match) }
            log.append((match, why))
            waits.append(WaitingRun(automationID: match.automation.id, event: match.event, sessionID: id, since: Date(), why: why.rawValue))
        }
        if !waits.isEmpty || !started.isEmpty {
            automationStore.mutate { file in
                // What a started run covers no longer waits.
                file.waitingRuns.removeAll { w in started.contains { $0.session == w.sessionID && $0.prID == w.event.prID } }
                for w in waits { file.waitingRuns = WaitingRun.adding(w, to: file.waitingRuns) }
            }
            automationFile.waitingRuns = automationStore.load().waitingRuns
        }
        let notes = log.map { ($0.match, "\($0.why.words): asked instead; starts when the session is free") }
            + covered.map { ($0, "the run just started on this pull request covers it") }
        record(notes.map { match, text in
            var entry = ActivityEntry(run: match.automation, pr: match.pr, account: account(match.pr.accountID)?.login ?? "", event: match.event.kind,
                                      error: nil, at: Date())
            entry.ok = nil
            entry.error = text
            return entry
        })
        return (live, unsure)
    }

    /// Saves the run queue before any launch (a queued run that starts now leaves it, so it can't start twice) and logs
    /// each run that joins the queue, and each that leaves it without starting. `logged`: the ones that started or have their
    /// own line.
    private func saveQueue(_ queue: [QueuedRun], logged: [AutomationMatcher.Match]) {
        let old = automationFile.queuedRuns
        guard queue != old else { return }
        automationStore.mutate { $0.queuedRuns = queue }
        automationFile.queuedRuns = queue
        func key(_ q: QueuedRun) -> String { "\(q.automationID)|\(q.event.prID)|\(q.event.id)" }
        // A newer event replaced it: still one run, not a dropped one.
        func replaced(_ q: QueuedRun) -> Bool { queue.contains { $0.automationID == q.automationID && $0.event.prID == q.event.prID && ($0.firstReview == nil) == (q.firstReview == nil) } }
        // A push that waited for a first review goes on under the rule that fits then.
        func goesOn(_ q: QueuedRun) -> Bool {
            q.firstReview != nil && (queue.map(\.event) + logged.map(\.event)).contains { $0.prID == q.event.prID && $0.id == q.event.id }
        }
        let ran = Set(logged.map { key(QueuedRun(automationID: $0.automation.id, event: $0.event)) })
        let new = queue.filter { q in !old.contains { key($0) == key(q) && ($0.until == nil) == (q.until == nil) && ($0.firstReview == nil) == (q.firstReview == nil) } }
        let joined = new.map { q in (q, q.firstReview != nil ? "waits for the first review here to end, a day at most" : q.until.map { "waits until \($0.formatted(date: .omitted, time: .shortened)): this rule ran here less than \(Int(AutomationMatcher.cooldown / 60)) minutes ago" }
            ?? "queued: over \(max(1, settings.autoRunsPerPoll)) automatic runs this poll (setting autoRunsPerPoll); starts on a later poll") }
        let left = old.filter { !replaced($0) && !goesOn($0) && !ran.contains(key($0)) }.map { ($0, "queued run dropped: no longer matches or may not run (rule off, already ran, pull request muted or gone)") }
        record((joined + left).compactMap { q, text in
            guard let pr = tracked.prs[q.event.prID], let a = automationFile.automations.first(where: { $0.id == q.automationID }) else { return nil }
            var entry = ActivityEntry(run: a, pr: pr, account: account(pr.accountID)?.login ?? "", event: q.event.kind, error: nil, at: Date())
            entry.ok = nil
            entry.error = text
            return entry
        })
    }

    /// Starts each waiting run whose session is free in Ghostex (one `ghostex sessions`), once; logs the ones dropped. Returns
    /// the runs it started, so this poll's plan gives their automation and pull request no second run.
    private func resumeWaiting() async -> [AutomationMatcher.Match] {
        // A waiting run on a stacked pull request joins its stack's run instead of starting on its own.
        let stacks = Stacks.keys(tracked.prs)
        let joining = automationFile.waitingRuns.filter { w in
            stacks[w.event.prID] != nil && automationFile.automations.contains { $0.id == w.automationID && Stacks.holds($0, w.event) }
        }
        if !joining.isEmpty {
            automationStore.mutate { file in
                file.waitingRuns.removeAll { joining.contains($0) }
                for w in joining { file.stackRuns = Stacks.adding(w, to: file.stackRuns) }
            }
            let file = automationStore.load()
            (automationFile.waitingRuns, automationFile.stackRuns) = (file.waitingRuns, file.stackRuns)
        }
        let waiting = automationFile.waitingRuns
        guard !waiting.isEmpty else { return [] }
        func session(_ w: WaitingRun) -> String {
            guard let a = automationFile.automations.first(where: { $0.id == w.automationID }), let pr = tracked.prs[w.event.prID] else { return w.sessionID }
            return ghostexSession(AutomationMatcher.Match(automation: a, pr: pr, event: w.event)) ?? w.sessionID
        }
        let states = await states(Array(Set(waiting.map(session))))
        let result = AutomationMatcher.resume(waiting: waiting, session: session, state: { states[$0] ?? .busy(.unknown) }, prs: tracked.prs,
                                              automations: automationFile.automations, runs: automationFile.runs,
                                              settingsEnabled: automationFile.enabled, paused: isPaused, accounts: accounts, now: Date(),
                                              sessions: automationFile.sessions)
        let done = Set((result.start.map { "\($0.automation.id)|\($0.event.prID)|\($0.event.id)" }) + result.dropped.map { "\($0.0.automationID)|\($0.0.event.prID)|\($0.0.event.id)" })
        let kept = Dictionary(result.keep.map { ("\($0.automationID)|\($0.event.prID)|\($0.event.id)", $0.why) }, uniquingKeysWith: { a, _ in a })
        automationStore.mutate { file in
            file.waitingRuns.removeAll { done.contains("\($0.automationID)|\($0.event.prID)|\($0.event.id)") }
            for i in file.waitingRuns.indices {
                let w = file.waitingRuns[i]
                if let why = kept["\(w.automationID)|\(w.event.prID)|\(w.event.id)"] { file.waitingRuns[i].why = why }
            }
        }
        automationFile.waitingRuns = automationStore.load().waitingRuns
        record(result.dropped.compactMap { w, why in
            guard let pr = tracked.prs[w.event.prID], let a = automationFile.automations.first(where: { $0.id == w.automationID }) else { return nil }
            var entry = ActivityEntry(run: a, pr: pr, account: account(pr.accountID)?.login ?? "", event: w.event.kind, error: nil, at: Date())
            entry.ok = nil
            entry.error = "waiting run dropped: \(why)"
            return entry
        })
        noticeLimit(AutomationMatcher.limited(result.dropped, prs: tracked.prs, automations: automationFile.automations))
        noticeFailed(AutomationMatcher.failed(result.dropped, prs: tracked.prs, automations: automationFile.automations))
        for match in result.start { run(match.automation, prID: match.pr.id, event: match.event, auto: true, handOff: match.handOff) }
        return result.start
    }

    /// The agent session an automatic run would resume in Ghostex (its pull request's link, or a hook's own session), else nil.
    private func ghostexSession(_ match: AutomationMatcher.Match) -> String? {
        let a = match.automation
        guard a.launcher == .ghostex, a.backgroundAction == nil else { return nil }
        let id = a.usesLinkedSession ? link(for: match.pr)?.sessionID : a.sessionID
        return id.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func reload() {
        tracked = state.state
        automationFile = automationStore.load()
        now = Date()
        pruneRepoFilters()
        noticeCLIAutomations()
        noticeCLIBackground()
    }

    /// `pullping background on` from a shell (an agent session, say): one note and an Activity line, so it never goes unseen.
    private func noticeCLIBackground() {
        guard persist, let by = automationFile.background.turnedOnBy else { return }
        automationStore.mutate { $0.background.turnedOnBy = nil }
        automationFile = automationStore.load()
        guard automationFile.background.enabled else { return }
        let who = by.isEmpty ? "" : by.count > 12 ? String(by.prefix(12)) + "…" : by
        record([ActivityEntry(setting: "Background Runs", what: "Turned on", by: who, at: Date())])
        NotificationPanels.shared.show(
            note: "Turned on from the command line\(who.isEmpty ? "" : " (by \(who))"). Review in Background and Summarize can now start your agent without a terminal; rules with a background action run too. It posts nothing by itself.",
            title: "Background Runs are on", id: Automation.backgroundID,
            actions: [PanelAction(id: Automation.backgroundID, title: "Open Settings") { SettingsWindow.shared.show(tab: "Automations") }])
    }

    /// One alert per automation a `pullping` write made automatic (`autoNoticeAt` nil), stamped in the file so it shows once,
    /// also when the CLI ran while the app was closed.
    private func noticeCLIAutomations() {
        func due(_ a: Automation) -> Bool { a.source == "cli" && a.mode == .auto && a.enabled && a.autoNoticeAt == nil }
        guard persist, automationFile.automations.contains(where: due) else { return }
        let t = Date()
        let stamped = automationStore.mutate { file -> [Automation] in
            var stamped: [Automation] = []
            for i in file.automations.indices where due(file.automations[i]) {
                file.automations[i].autoNoticeAt = t
                stamped.append(file.automations[i])
            }
            return stamped
        }
        automationFile = automationStore.load()
        for a in stamped {
            let kinds = EventKind.allCases.filter(a.kinds.contains).map(\.label).joined(separator: " or ")
            let scope = switch a.scope { case .any: "pull requests"; case .mine: "your pull requests"; case .others: "others' pull requests" }
            let place = a.pr.map { "\($0.repo) #\($0.number)" } ?? scope + (a.repos.isEmpty ? "" : " in \(a.repos.joined(separator: ", "))")
            let by = a.by.isEmpty ? "" : " (by \(a.by.count > 12 ? a.by.prefix(12) + "…" : a.by))"
            let does = a.backgroundAction.map { "drafts a \($0 == .review ? "review" : $0 == .triage ? "triage reply" : "summary") in the background (it posts nothing)" }
                ?? (a.usesLinkedSession ? "resumes the pull request's linked session" : "starts \(AutomationCLI.agentWord(a)) in \(a.launcher.title)")
            NotificationPanels.shared.show(
                note: "Added from the command line\(by). PullPing \(does) without asking when \(kinds) arrives on \(place).",
                title: "\(a.name) runs automatically", id: a.id,
                actions: [PanelAction(id: a.id, title: "Open Settings") { SettingsWindow.shared.show(tab: "Automations") }])
        }
    }

    func mutate(_ body: (inout TrackedState) -> Void) {
        state.update(body)
        reload()
    }

    // MARK: Notifications and reminders

    /// Groups by PR, drops own/activity-only/off/muted/snoozed/paused (`ActivityEntry.Quiet`), one panel per PR, one sound per
    /// batch. A panel's style is its reasons' (`Notify.reason`, Settings > Notifications). Phone pushes go out per event. Every
    /// event goes to the activity log with what happened to it.
    /// `offers` (ask-mode automations) add Run buttons and make the panel an alert, whatever the reason's style (`live`: Go to
    /// Session, an automatic run whose session is open in Ghostex). Handle with Agent adds its buttons after them, without
    /// making the panel an alert.
    /// `snoozedAt`: a pop-up snoozed from the pop-up coming back with what it showed: no phone push, Activity line or support
    /// count again (the first showing had them).
    /// `replayed` ("prID|eventID"): events already pushed and logged on an earlier poll (a queued run back as an offer): panel only.
    func show(_ events: [PREvent], offers: [AutomationMatcher.Match] = [], live: [AutomationMatcher.Match] = [], snoozedAt: Date? = nil,
              replayed: Set<String> = []) {
        let t = Date()
        func isNew(_ e: PREvent) -> Bool { !replayed.contains("\(e.prID)|\(e.id)") }
        if snoozedAt == nil { push(events.filter(isNew), now: t) }
        var shown = false
        var logged: [ActivityEntry] = []
        defer { record(logged) }
        let byPR = Dictionary(grouping: events, by: \.prID).sorted { ($0.value.map(\.at).max() ?? t) < ($1.value.map(\.at).max() ?? t) }
        for (prID, group) in byPR {
            guard let pr = tracked.prs[prID], enabledIDs.contains(pr.accountID) else { continue }
            let prOffers = offers.filter { $0.pr.id == prID }
            let offered = Set(prOffers.map(\.event.id))
            let quiet = group.map { ActivityEntry.Quiet.reason($0, pr: pr, settings: settings, offered: offered.contains($0.id), now: t) }
            let styled = zip(group, quiet).filter { $0.1 == nil }.map { event, _ in (event, Notify.reason(event, pr: pr).map(settings.needStyle) ?? .alert) }
            if persist, snoozedAt == nil { SupportPrompt.shared.observed(group.filter(isNew), pr: pr, pinged: styled.map(\.0).filter(isNew)) }
            let alert = !prOffers.isEmpty || styled.contains { $0.1 == .alert }
            let user = account(pr.accountID)?.login ?? ""
            if snoozedAt == nil { logged += zip(group, quiet).filter { isNew($0.0) }.map { event, quiet in
                ActivityEntry(event: event, pr: pr, account: user, panel: quiet != nil ? .notShown : alert ? .alert : .banner, quiet: quiet,
                              phone: settings.pushesToPhone(event, pr: pr, now: t), at: t)
            } }
            guard !styled.isEmpty else { continue }
            let (actions, waiting) = agentButtons(pr, events: styled.map(\.0), offers: prOffers, live: live, now: t)
            NotificationPanels.shared.show(pr: pr, events: styled.map(\.0), alert: alert,
                                           account: login(for: pr), autoHide: settings.autoHideSeconds, actions: actions, snoozedAt: snoozedAt,
                                           waiting: waiting)
            shown = true
        }
        if shown && settings.playSound { NSSound(named: "Pop")?.play() }
    }

    /// A pull request's pop-up buttons (rule offers, then Handle with Agent) and what an automatic run on it still waits for.
    /// A reminder has no rule match of its own, so it offers the waiting run's button, without keeping the pop-up open.
    func agentButtons(_ pr: TrackedPR, events: [PREvent], offers: [AutomationMatcher.Match], live: [AutomationMatcher.Match], now: Date)
        -> (actions: [PanelAction], waiting: String?) {
        let waits = (automationFile.waitingRuns + automationFile.stackRuns).filter { $0.event.prID == pr.id }.compactMap { w in
            AutomationMatcher.current(w.automationID, in: automationFile.automations, now: now).map { (rule: $0, wait: w) }
        }
        let reminded = events.contains { $0.kind == .reviewReminder }
            ? waits.filter { w in w.wait.reason != .stack && !offers.contains { $0.automation.id == w.rule.id } } : []
        let again = reminded.map { AutomationMatcher.Match(automation: $0.rule, pr: pr, event: $0.wait.event) }
        let againLive = zip(reminded, again).filter { $0.0.wait.reason != .unknown }.map(\.1)
        let handled = handler.handlerEvent(in: events).map { handlerActions(pr, event: $0, scenario: Scenario.derive(events: events, pr: pr)) } ?? []
        let quiet = offerActions(pr: pr, offers: again, live: againLive).map { var a = $0; a.keepsOpen = false; return a }
        return (offerActions(pr: pr, offers: offers, live: live) + quiet + handled,
                waits.first.map { "Waiting to run \($0.rule.name): \($0.wait.reason.words)" })
    }

    /// A pull request's ask-mode offers as pop-up buttons, each with its Open Without Showing twin where there can be one.
    func offerActions(pr: TrackedPR, offers: [AutomationMatcher.Match], live: [AutomationMatcher.Match]) -> [PanelAction] {
        offers.filter { $0.pr.id == pr.id }.map { (match: AutomationMatcher.Match) -> PanelAction in
            let a = match.automation, isLive = live.contains(match)
            // Open Without Showing: not for Go to Session (it is there to show it), a background run or a custom command.
            let canHide = !isLive && a.backgroundAction == nil && OpenFocus.supported(automationFile.target(for: a).target.launcher)
            let show: @MainActor () -> Void = { [weak self] in self?.run(a, prID: match.pr.id, event: match.event) }
            let hide: @MainActor () -> Void = { [weak self] in self?.run(a, prID: match.pr.id, event: match.event, focus: .keep) }
            let title = isLive ? "Go to Session" : a.backgroundAction?.title ?? "Run \(a.name)"
            return PanelAction(id: a.id, title: title, run: show, quiet: canHide ? hide : nil)
        }
    }

    /// The Run Automation menu's Open Without Showing section: the rules that open a session in a supported app (not background
    /// rules or custom commands).
    func keepable(_ automations: [Automation]) -> [Automation] {
        automations.filter { $0.backgroundAction == nil && OpenFocus.supported(automationFile.target(for: $0).target.launcher) }
    }

    private var ntfyConfig: NtfyConfig {
        NtfyConfig(server: settings.ntfyServer, topic: settings.ntfyTopic, token: ntfyToken, fallbackURL: ntfyFallbackURL)
    }

    /// One push per opted-in event, independent of the panel style. An event whose reason (`Notify.reason`) is Alert in
    /// Settings > Notifications goes out at priority 4, the rest at 3.
    private func push(_ events: [PREvent], now: Date) {
        let config = ntfyConfig
        for event in events {
            guard let pr = tracked.prs[event.prID], enabledIDs.contains(pr.accountID), settings.pushesToPhone(event, pr: pr, now: now) else { continue }
            let message = Ntfy.Message(
                title: "\(event.kind.label): \(pr.repo) #\(pr.number)",
                body: pr.title + "\n" + (event.summary.isEmpty ? event.line : "\(event.actor): \(event.summary)")
                    + (login(for: pr).map { "\nAccount: \($0)" } ?? ""),
                priority: Notify.reason(event, pr: pr).map(settings.needStyle) == .alert ? 4 : 3,
                tags: [event.kind.rawValue], click: pr.url, flow: "pr-event")
            Task { _ = await Ntfy.send(message, config: config, transport: URLSessionTransport()) }
        }
    }

    func sendTestPush() async -> Bool {
        await Ntfy.send(Ntfy.Message(title: "PullPing", body: "Phone notifications work.", priority: 3, tags: ["white_check_mark"],
                                     click: nil, flow: "test"), config: ntfyConfig, transport: URLSessionTransport())
    }

    /// nil resumes. Covers panels, phone pushes and reminders.
    func pause(until: Date?) { settings.pausedUntil = until }

    /// Adds to the activity log; `activity` follows once written.
    func record(_ entries: [ActivityEntry]) {
        if persist, entries.contains(where: { $0.ok == false }) { SupportPrompt.shared.stressed() }  // a run failed
        if persist { SupportPrompt.shared.recorded(entries) }
        activityLog.append(entries, done: activitySetter)
    }

    /// Re-reads the activity log (`pullping run` appends too) and drops what is past Keep activity for. Launch, daily, and when
    /// the Activity list appears.
    func compactActivity() {
        activityCompactedAt = Date()
        activityLog.compact(days: settings.activityDays, now: activityCompactedAt, done: activitySetter)
    }

    /// Settings → Automations → Clean up session links (`SessionCleanup`): drops the links of items merged or closed
    /// `sessionCleanupDays` ago, looking up untracked ones on GitHub, off the main thread; each removal goes to the activity log.
    private func cleanUpSessions() {
        sessionCleanupAt = Date()
        let (state, accounts, days, store, at) = (tracked, accounts, settings.sessionCleanupDays, automationStore, sessionCleanupAt)
        Task.detached {
            let readers = SessionCleanup.readers(accounts, state: state) { Keychain.get($0.tokenService) }
            let outcome = await SessionCleanup.run(store: store, state: state, readers: readers, days: days, now: at, dryRun: false,
                                                   transport: URLSessionTransport(), running: AgentLauncher.runningInGhostex)
            let entries = SessionCleanup.entries(outcome, at: at)
            guard !entries.isEmpty else { return }
            await MainActor.run {
                self.record(entries)
                self.reload()
            }
        }
    }

    /// From the log's background queue to `activity`, in order; pop-up usage (`Kind.action`) is for `pullping analytics` only.
    private var activitySetter: @Sendable ([ActivityEntry]) -> Void {
        { all in DispatchQueue.main.async { MainActor.assumeIsolated { self.activity = all.filter { $0.kind != .action } } } }
    }

    private func tick() {
        let pruneAt = Date()
        if pruneAt.timeIntervalSince(activityCompactedAt) > 86_400 { compactActivity() }
        if persist, settings.sessionCleanup, pruneAt.timeIntervalSince(sessionCleanupAt) > 86_400 { cleanUpSessions() }
        var byRef: [String: TrackedPR] = [:]
        for pr in tracked.prs.values { byRef["\(pr.repo.lowercased())#\(pr.number)"] = pr }
        automationStore.mutate { file in
            AutomationStore.prune(&file, now: pruneAt, open: Set(tracked.prs.values.filter { $0.state == .open }.map(\.id)))
            // An hour after merge or close (a "resume right after merge" click still works), or a day after leaving tracking.
            file.sessions.removeAll { link in
                let key = "\(link.pr.repo.lowercased())#\(link.pr.number)"
                guard let pr = byRef[key] else { return trackedLinks.contains(key) && pruneAt.timeIntervalSince(link.setAt) > 86_400 }
                trackedLinks.insert(key)
                return pr.state != .open && pruneAt.timeIntervalSince(pr.closedAt ?? pruneAt) > 3600
            }
        }
        reloadPrefs()
        applyRequests()
        reload()
        pumpBackground()  // runs queued from the command line, and its cancels
        if persist, !automationFile.stackRuns.isEmpty { Task { await releaseStacks() } }
        if persist, !automationFile.openedSessions.isEmpty, pruneAt.timeIntervalSince(closeLookAt) >= 60 { Task { await closeSessions() } }
        if persist { UsageData.sendIfDue(installDate: SupportPrompt.installDate, settings: usageSettings()) }
        var due: [PREvent] = [], remind: [String] = []
        for pr in tracked.prs.values where enabledIDs.contains(pr.accountID) {
            if Reminders.isDue(pr: pr, settings: settings, polledAt: tracked.lastPollAt[pr.accountID], now: now,
                               automations: automationFile.automations, runs: automationFile.runs, me: account(pr.accountID)?.login) {
                due.append(Reminders.event(for: pr, now: now))
            }
            if let at = pr.remindAt, at <= now { remind.append(pr.id) }
            if pr.snoozedPopup != nil, (pr.snoozedUntil ?? .distantPast) <= now { remind.append(pr.id) }
        }
        guard !due.isEmpty || !remind.isEmpty else { return }  // no save on a quiet tick
        let ids = Set(due.map(\.prID)), t = now
        var fired: [PREvent] = [], back: [SnoozedPopup] = []
        mutate { state in
            for id in ids { state.prs[id]?.lastReminderAt = t }
            for id in remind {
                guard var pr = state.prs[id] else { continue }
                if let event = Remind.fire(&pr, now: t) { fired.append(event) }
                if let snoozed = Remind.snoozeBack(&pr, now: t) { back.append(snoozed) }
                state.prs[id] = pr
            }
        }
        show(due + fired)
        for snoozed in back { show(snoozed.events, snoozedAt: snoozed.at) }
    }

    /// `pullping settings|accounts` writes from another process: what is stored, when it reads and differs. Compared on the clock:
    /// `UserDefaults.didChangeNotification` is posted only for changes made in this process.
    private func reloadPrefs() {
        guard persist else { return }
        let defaults = UserDefaults.standard
        if let disk = defaults.data(forKey: DefaultsKey.settings).flatMap({ try? JSONDecoder().decode(AppSettings.self, from: $0) }), disk != settings {
            settings = disk
        }
        if let disk = defaults.data(forKey: DefaultsKey.accounts).flatMap({ try? JSONDecoder().decode([Account].self, from: $0) }), disk != accounts {
            accounts = disk
        }
    }

    /// `pullping pr|repos` changes (`StateRequest`), oldest first, as their menu items do them; each file goes once applied.
    private func applyRequests() {
        guard persist else { return }
        let snoozes: [String: Snooze] = ["15m": .minutes15, "1h": .hour1, "3h": .hours3, "tomorrow": .tomorrow]
        for (url, r) in StateRequest.pending(in: StateRequest.directory()) {
            let ids = r.ids(in: tracked)
            switch r.action {
            case .mute, .unmute: setMuted(ids, r.action == .mute)
            case .snooze: if let option = r.snooze.flatMap({ snoozes[$0] }) { snooze(ids, option) }
            case .hide, .unhide: setHidden(ids, r.action == .hide)
            case .read: markRead(ids)
            case .muteRepo, .unmuteRepo: setReposMuted([r.target], r.action == .muteRepo)
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Pull request actions

    func open(_ id: String) {
        guard let pr = tracked.prs[id] else { return }
        NSWorkspace.shared.open(pr.url)
        markRead([id])
        NotificationPanels.shared.dismiss(prID: id)
    }

    /// A selection: more than 10 asks first (⌘A then Return would open every tracked item, MOD-8).
    func open(_ ids: Set<String>) {
        guard ids.count > 10 else { for id in ids { open(id) }; return }
        let alert = NSAlert()
        alert.messageText = "Open \(ids.count) items in your browser?"
        alert.informativeText = "They will also be marked read."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        let done = { (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { for id in ids { self.open(id) } }
        }
        // A sheet on the main window (MOD-11); app-modal only from the panel, where no window applies.
        if let window = MainWindow.shared.keyWindow { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    func markRead(_ ids: Set<String>) {
        let t = Date()
        mutate { state in
            for id in ids where state.prs[id] != nil { Attention.markRead(&state.prs[id]!, now: t) }
        }
    }

    func markUnread(_ ids: Set<String>) {
        mutate { state in
            for id in ids where state.prs[id] != nil { Attention.markUnread(&state.prs[id]!) }
        }
    }

    func anyUnread(_ ids: Set<String>) -> Bool { ids.contains { tracked.prs[$0].map { Attention.unread($0) > 0 } ?? false } }

    /// Mark as Read while any is unread, else Mark as Unread (Mail's one toggling command).
    func toggleRead(_ ids: Set<String>) { anyUnread(ids) ? markRead(ids) : markUnread(ids) }

    func readTitle(_ ids: Set<String>) -> String { ids.isEmpty || anyUnread(ids) ? "Mark as Read" : "Mark as Unread" }

    /// Every one has the flag (Unmute, Unhide); false for none.
    func all(_ ids: Set<String>, _ flag: KeyPath<TrackedPR, Bool>) -> Bool {
        !ids.isEmpty && ids.allSatisfy { tracked.prs[$0]?[keyPath: flag] == true }
    }

    /// Remind Me; nil clears. Setting one marks the items read (a "later" gesture; it also ends a reminder that is due now)
    /// and dismisses their panels. Clearing leaves read state alone.
    func setReminder(_ ids: Set<String>, _ at: Date?) {
        let t = Date()
        mutate { state in
            for id in ids where state.prs[id] != nil {
                state.prs[id]!.remindAt = at
                if at != nil { Attention.markRead(&state.prs[id]!, now: t) }
            }
        }
        if at != nil { ids.forEach { NotificationPanels.shared.dismiss(prID: $0) } }
    }

    /// The Remind Me sheet, on the main window (also from the menu-bar panel).
    func askReminder(_ ids: Set<String>) {
        remindIDs = ids
        MainWindow.shared.show()
    }

    func markAllRead() { markRead(Set(tracked.prs.keys)) }

    func setMuted(_ ids: Set<String>, _ muted: Bool) {
        mutate { state in
            for id in ids {
                state.prs[id]?.muted = muted
                if !muted { state.prs[id]?.mutedByRepo = false }  // unmuted by hand: no longer the repository's mute
            }
        }
        if muted { ids.forEach { NotificationPanels.shared.dismiss(prID: $0) } }
    }

    /// The selection's repositories, sorted (Mute Repository).
    func repos(of ids: Set<String>) -> [String] { RepoFilter.repos(ids.compactMap { tracked.prs[$0] }) }

    /// Every repository of the selection is muted; false for none.
    func reposMuted(_ ids: Set<String>) -> Bool {
        let repos = repos(of: ids)
        return !repos.isEmpty && repos.allSatisfy { RepoMute.isMuted($0, tracked.mutedRepos) }
    }

    func repoMuteTitle(_ ids: Set<String>) -> String { RepoMute.title(repos: repos(of: ids), muted: reposMuted(ids)) }

    /// Mute the selection's repositories while any is not muted, else unmute them (the title `repoMuteTitle` shows).
    func toggleReposMuted(_ ids: Set<String>) { setReposMuted(Set(repos(of: ids)), !reposMuted(ids)) }

    /// Mute Repository / Unmute Repository (`RepoMute`), in one change, so a poll running meanwhile can't undo half of it.
    /// Edit > Undo puts back exactly the items it changed (UND-1); muting skips repositories already muted, so its Undo
    /// never unmutes an earlier mute.
    func setReposMuted(_ repos: Set<String>, _ muted: Bool, only: Set<String>? = nil) {
        let repos = muted ? repos.filter { !RepoMute.isMuted($0, tracked.mutedRepos) } : repos
        guard !repos.isEmpty else { return }
        var changed: Set<String> = []
        mutate { changed = muted ? RepoMute.mute(repos, in: &$0, only: only) : RepoMute.unmute(repos, in: &$0) }
        if muted { changed.forEach { NotificationPanels.shared.dismiss(prID: $0) } }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.setReposMuted(repos, !muted, only: muted ? nil : changed) }
        }
        undoManager.setActionName(muted ? "Mute Repository" : "Unmute Repository")
    }

    /// Settings > Repositories: the muted repositories, sorted, each in a tracked item's casing when one exists.
    var mutedRepos: [String] {
        let known = RepoFilter.repos(tracked.prs.values)
        return (tracked.mutedRepos ?? []).map { RepoFilter.active($0, in: known) ?? $0 }.sorted { $0.lowercased() < $1.lowercased() }
    }

    func snooze(_ ids: Set<String>, _ option: Snooze) {
        let until = option.until(from: Date())
        mutate { for id in ids { $0.prs[id]?.snoozedUntil = until } }
        ids.forEach { NotificationPanels.shared.dismiss(prID: $0) }
    }

    /// A pop-up's Snooze ⌄ (the main window's Snooze is `snooze`): it hides now. A time also silences the item until then and
    /// keeps what the pop-up showed, so the same pop-up comes back then (`tick`); nil (When it changes) only hides it, and the
    /// next update notifies as usual.
    func snoozePopup(_ id: String, _ option: Snooze?, events: [PREvent]) {
        if let option {
            let t = Date()
            mutate {
                $0.prs[id]?.snoozedUntil = option.until(from: t)
                $0.prs[id]?.snoozedPopup = events.isEmpty ? nil : SnoozedPopup(at: t, events: events)
            }
        }
        NotificationPanels.shared.dismiss(prID: id)
    }

    /// Hidden rows show only under Hidden and leave every count; Edit > Undo reverses it (UND-1).
    func setHidden(_ ids: Set<String>, _ hidden: Bool) {
        let ids = ids.filter { tracked.prs[$0].map { $0.hidden != hidden } ?? false }
        guard !ids.isEmpty else { return }
        mutate { for id in ids { $0.prs[id]?.hidden = hidden } }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.setHidden(ids, !hidden) }
        }
        undoManager.setActionName(hidden ? "Hide" : "Unhide")
    }

    /// Main-window selection from outside (⌘↩, links): switches the sidebar when the pull request isn't in the current list.
    func reveal(_ id: String) {
        selectedID = id
        // The Repository choice must not hide it either; compared as stored: the sidebar may switch to a scope that has it.
        if let pr = tracked.prs[id], !RepoFilter.matches(pr.repo, repoFilter.isEmpty ? nil : repoFilter) { repoFilter = "" }
        guard let pr = tracked.prs[id],
              listSelection.activity || !(listSelection.scope.matches(pr) && listSelection.filter.matches(pr, counting: settings.badgeReasons)) else { return }
        selection = SidebarItem(scope: settings.inboxLayout == .unified ? .all : .account(pr.accountID), filter: Filter.home(pr))
    }

    /// Removes the rows and ignores the ids; Edit > Undo puts them back (UND-1).
    func stopTracking(_ ids: Set<String>) {
        let removed = ids.compactMap { tracked.prs[$0] }
        guard !removed.isEmpty else { return }
        mutate { state in
            for pr in removed { state.prs[pr.id] = nil; state.ignoredIDs.insert(pr.id) }
        }
        selectedIDs.subtract(ids)
        ids.forEach { NotificationPanels.shared.dismiss(prID: $0) }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.restore(removed) }
        }
        undoManager.setActionName("Stop Tracking")
    }

    private func restore(_ prs: [TrackedPR]) {
        mutate { state in
            for pr in prs { state.prs[pr.id] = pr; state.ignoredIDs.remove(pr.id) }
        }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.stopTracking(Set(prs.map(\.id))) }
        }
        undoManager.setActionName("Stop Tracking")
    }

    var ignoredCount: Int { tracked.ignoredIDs.count }

    func resetIgnored() {
        let ignored = tracked.ignoredIDs
        mutate { $0.ignoredIDs = [] }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated { store.mutate { $0.ignoredIDs.formUnion(ignored) } }
        }
        undoManager.setActionName("Reset Ignored Pull Requests")
    }

    // MARK: Automations

    /// Settings > Automations > Run Automations; in automations.json, so `pullping automations on|off` reaches it.
    var automationsEnabled: Bool { automationFile.enabled }

    func setAutomationsEnabled(_ on: Bool) {
        automationStore.mutate { $0.enabled = on }
        reload()
    }

    var rules: [Automation] { automationFile.automations.filter { !$0.isHook } }
    var hooks: [Automation] { automationFile.automations.filter(\.isHook) }

    /// The pull request's Run Automation menu: rules that fit it plus its hooks.
    func automations(for pr: TrackedPR) -> [Automation] {
        AutomationMatcher.applicable(automationFile.automations, pr: pr, sessions: automationFile.sessions)
    }

    /// Why a manual run can't start now (no linked session, or its runs on this pull request are used up), or nil.
    func runBlocked(_ automation: Automation, _ pr: TrackedPR) -> String? {
        if automation.usesLinkedSession && !automation.startsNewWithoutLink && link(for: pr) == nil { return "No linked session" }
        return AutomationMatcher.blocked(automation, prID: pr.id, eventID: "manual:", runs: automationFile.runs, now: now, manual: true)
    }

    var handler: Automation { automationFile.handler }
    /// The handler's buttons and menu items show only with Run Automations on.
    var handlerShown: Bool { automationFile.enabled && automationFile.handler.enabled }
    var links: [SessionLink] { automationFile.sessions.sorted { $0.setAt > $1.setAt } }
    func link(for pr: TrackedPR) -> SessionLink? { automationFile.link(for: pr.repo, number: pr.number) }

    /// The editor's Save. `expecting` (the value the editor opened with) must still be the stored one, else nothing is written
    /// and false comes back: changed from the command line meanwhile. nil = no check (a new rule, Save Anyway).
    @discardableResult
    func setHandler(_ handler: Automation, expecting: Automation? = nil) -> Bool {
        var handler = handler
        handler.source = "ui"
        let saved = automationStore.mutate { file -> Bool in
            guard expecting == nil || Self.same(file.handler, expecting) else { return false }
            file.handler = handler
            return true
        }
        reload()
        return saved
    }

    /// Equal but for provenance and the auto-run notice: what a conflict check compares.
    private static func same(_ a: Automation?, _ b: Automation?) -> Bool {
        // launcher / customCommand mirror the target: a change of the default is not an edit of this automation.
        func plain(_ a: Automation?) -> Automation? { a.map { var a = $0; a.source = ""; a.by = ""; a.autoNoticeAt = nil; a.launcher = .terminal; a.customCommand = ""; return a } }
        return plain(a) == plain(b)
    }

    /// One switch, changed on the stored value (a rule's Enabled, Handle with Agent): a copy held by a row would undo CLI edits.
    func setEnabled(_ id: UUID, _ on: Bool) {
        automationStore.mutate { file in
            if id == Automation.handlerID {
                file.handler.enabled = on
                file.handler.source = "ui"
            } else if let i = file.automations.firstIndex(where: { $0.id == id }) {
                file.automations[i].enabled = on
                file.automations[i].source = "ui"
            }
        }
        reload()
    }

    /// Settings → Automations → Repository Folders, changed on the stored value.
    func mutateRepoFolders(_ body: (inout RepoFolders) -> Void) {
        automationStore.mutate { body(&$0.repoFolders) }
        reload()
    }

    /// Settings → Automations → Open With and Prompts, changed on the stored value.
    func mutateAutomationFile(_ body: (inout AutomationFile) -> Void) {
        automationStore.mutate(body)
        reload()
    }

    /// Handle with Agent › Look for earlier sessions.
    func setFindSessions(_ on: Bool) {
        automationStore.mutate { $0.findSessions = on }
        reload()
    }

    /// `repoIndex`, rescanned when older than a minute or the roots changed.
    func index(_ folders: RepoFolders) -> RepoIndex {
        let t = Date()
        if let index = repoIndex, index.roots == folders.roots, t.timeIntervalSince(index.scannedAt) < 60 { return index }
        let index = RepoIndex.scan(roots: folders.roots, home: NSHomeDirectory(), now: t)
        repoIndex = index
        return index
    }

    // MARK: Earlier sessions

    /// The cached earlier session of a pull request without a link (any setting: Find Earlier Session… fills it too).
    func foundSession(for pr: TrackedPR) -> SessionCandidate? {
        guard link(for: pr) == nil, let entry = found[pr.id], Date().timeIntervalSince(entry.at) < 600 else { return nil }
        return entry.candidate
    }

    /// Looks for the session that last worked on a pull request without a link, in the background, one search at a time, when
    /// Look for earlier sessions is on and nothing is cached. `force` (Find Earlier Session…): always, and `done` gets the
    /// result. A candidate turns an open panel's Handle with Agent into Resume Earlier + New Session (`event`: its event).
    func findSession(prID: String, event: PREvent? = nil, force: Bool = false, done: (@MainActor (SessionCandidate?, Int) -> Void)? = nil) {
        guard let pr = tracked.prs[prID], link(for: pr) == nil else { return }
        if !force {
            guard automationFile.findSessions, !finding.contains(prID) else { return }
            if let entry = found[prID], Date().timeIntervalSince(entry.at) < 600 { return }
        }
        finding.insert(prID)
        let previous = search, env = ProcessInfo.processInfo.environment
        search = Task.detached(priority: .utility) {
            await previous?.value
            let result = SessionFinder.find(url: pr.url, repo: pr.repo, number: pr.number, headRef: pr.isIssue ? nil : pr.headRef, env: env,
                                            exclude: nil, now: Date())
            await self.foundSession(prID, result.candidates.first, scanned: result.scanned, event: event, done: done)
        }
    }

    private func foundSession(_ prID: String, _ candidate: SessionCandidate?, scanned: Int, event: PREvent?,
                              done: (@MainActor (SessionCandidate?, Int) -> Void)?) {
        finding.remove(prID)
        found[prID] = (candidate, scanned, Date())
        if candidate != nil, let pr = tracked.prs[prID] {
            NotificationPanels.shared.replaceHandlerActions(prID: prID, handlerActions(pr, event: event, scenario: nil))
        }
        done?(candidate, scanned)
    }

    /// Find Earlier Session…: searches now, whatever the setting, and says what it found in a note with Resume and New Session.
    func findEarlierSession(prID: String) {
        findSession(prID: prID, force: true) { [weak self] candidate, scanned in
            guard let self, let pr = self.tracked.prs[prID] else { return }
            let title = "Earlier session · \(pr.repo) #\(pr.number)"
            guard let c = candidate else {
                NotificationPanels.shared.show(note: "No earlier session found (searched \(scanned) transcripts).", title: title, id: Automation.handlerID, actions: [])
                return
            }
            let name = c.title.isEmpty ? "" : " — \u{201C}\(c.title)\u{201D}"
            NotificationPanels.shared.show(
                note: "Found \(c.agent.rawValue) \(c.sessionID.prefix(8))… \(relativeAge(c.modifiedAt, now: Date()))\(name) in \((c.launchDir as NSString).abbreviatingWithTildeInPath)"
                    + (c.mayBeOpen ? ". It may be open in another terminal." : ""),
                title: title, id: Automation.handlerID,
                actions: [PanelAction(id: Automation.handlerResumeActionID, title: "Resume") { [weak self] in self?.resumeFound(c, prID: prID, event: nil) },
                          PanelAction(id: Automation.handlerID, title: "New Session") { [weak self] in self?.runHandler(prID: prID, mode: .new, event: nil) }])
        }
    }

    /// Resume Earlier Session: links the candidate (source "found"), then Resume Session. Nothing is linked without this click.
    func resumeFound(_ c: SessionCandidate, prID: String, event: PREvent?, target: String? = nil, scenario: Scenario? = nil, focus: OpenFocus = .show) {
        guard let pr = tracked.prs[prID] else { return }
        guard let link = c.link(pr: PRRef(repo: pr.repo, number: pr.number), now: Date(), by: "") else {
            NotificationPanels.shared.show(note: "Not resumed: its folders are gone.", title: "Earlier session · \(pr.repo) #\(pr.number)",
                                           id: Automation.handlerID, actions: [])
            return
        }
        automationStore.mutate { $0.setLink(link) }
        reload()
        runHandler(prID: prID, mode: .resume, event: event, target: target, scenario: scenario, focus: focus)
    }

    func removeLink(_ link: SessionLink) {
        automationStore.mutate { $0.sessions.removeAll { $0.pr.matches(link.pr.repo, link.pr.number) } }
        reload()
    }

    /// Handle with Agent on a panel: one button, or Resume Session + New Session when the pull request has a linked session,
    /// all on the default target; then a chevron with every choice (`HandlerMenu`) when there is more than the buttons hold.
    /// `scenario`: from the panel's events (nil: the handler's event and the pull request).
    func handlerActions(_ pr: TrackedPR, event: PREvent?, scenario: Scenario?) -> [PanelAction] {
        guard handlerShown else { return [] }
        let id = pr.id
        let linked = link(for: pr) != nil
        let more = linked || automationFile.targets.count > 1 || backgroundOn
            ? [PanelAction(id: Automation.handlerMenuActionID, title: "More agent options", run: {}, menu: { [weak self] in
                self.map { HandlerMenu.nsMenu(store: $0, pr: pr, event: event, scenario: scenario) } ?? NSMenu()
            })] : []
        // Each button's run, and its Open Without Showing twin (nil when the default target is a custom command).
        let quiet = OpenFocus.supported(automationFile.defaultTarget.launcher)
        func action(_ actionID: UUID, _ title: String, _ start: @escaping @MainActor (Store, OpenFocus) -> Void) -> PanelAction {
            let run: @MainActor () -> Void = { [weak self] in if let self { start(self, .show) } }
            let hidden: @MainActor () -> Void = { [weak self] in if let self { start(self, .keep) } }
            return PanelAction(id: actionID, title: title, run: run, quiet: quiet ? hidden : nil)
        }
        guard linked else {
            if let found = foundSession(for: pr) {
                return [action(Automation.handlerResumeActionID, "Resume Earlier") { $0.resumeFound(found, prID: id, event: event, scenario: scenario, focus: $1) },
                        action(Automation.handlerID, "New Session") { $0.runHandler(prID: id, mode: .new, event: event, scenario: scenario, focus: $1) }] + more
            }
            findSession(prID: id, event: event)
            return [action(Automation.handlerID, "Handle with Agent") { $0.runHandler(prID: id, mode: .handle, event: event, scenario: scenario, focus: $1) }] + more
        }
        return [action(Automation.handlerResumeActionID, "Resume Session") { $0.runHandler(prID: id, mode: .resume, event: event, scenario: scenario, focus: $1) },
                action(Automation.handlerID, "New Session") { $0.runHandler(prID: id, mode: .new, event: event, scenario: scenario, focus: $1) }] + more
    }

    /// Handle with Agent's choices for a pull request, by target (`HandlerMenuModel`).
    /// Then In Background, with Background Runs on.
    func handlerSections(_ pr: TrackedPR) -> [HandlerMenuSection] {
        (handlerShown ? HandlerMenuModel.sections(targets: automationFile.targets, linked: link(for: pr)?.sessionID,
                                                  earlier: foundSession(for: pr).map { "\($0.sessionID.prefix(4))…, \(relativeAge($0.modifiedAt, now: now))" }) : [])
            + (backgroundOn ? HandlerMenuModel.background(actions: BackgroundAction.allCases.filter { BackgroundQueue.eligible($0, pr: pr) == nil },
                                                          running: backgroundRun(for: pr).flatMap { $0.status?.isActive == true ? $0.background : nil }) : [])
    }

    /// The Handle with Agent menus show: the handler on, or Background Runs (their In Background section).
    var agentMenuShown: Bool { handlerShown || backgroundOn }

    /// A menu choice (`HandlerChoice`) on a pull request.
    func perform(_ choice: HandlerChoice, prID: String, event: PREvent?, scenario: Scenario? = nil, focus: OpenFocus = .show) {
        switch choice {
        case .handle(let target): runHandler(prID: prID, mode: .handle, event: event, target: target, scenario: scenario, focus: focus)
        case .resume(let target, let prompt): runHandler(prID: prID, mode: .resume, event: event, target: target, prompt: prompt, scenario: scenario, focus: focus)
        case .new(let target): runHandler(prID: prID, mode: .new, event: event, target: target, scenario: scenario, focus: focus)
        case .resumeEarlier(let target):
            if let pr = tracked.prs[prID], let found = foundSession(for: pr) { resumeFound(found, prID: prID, event: event, target: target, scenario: scenario, focus: focus) }
        case .findEarlier: findEarlierSession(prID: prID)
        case .background(let action): startBackground(action, prID: prID, event: event)
        case .cancelBackground: if let pr = tracked.prs[prID], let id = backgroundRun(for: pr)?.runID { cancelBackground(id) }
        }
    }

    /// `handle`: resume the linked session when there is one, else a new session.
    enum HandlerMode { case handle, resume, new }

    /// A click on Handle with Agent, Resume Session or New Session (`edited`: the editor's Try, unsaved). Needs Run Automations
    /// and the handler on; no caps but a double-click guard. `target`: an Open With choice (nil: the default); `prompt` false:
    /// Resume Without Prompt; `scenario` nil: from `event` and the pull request.
    func runHandler(prID: String, mode: HandlerMode, event: PREvent?, edited: Automation? = nil, target: String? = nil, prompt: Bool = true,
                    scenario: Scenario? = nil, focus: OpenFocus = .show) {
        let t = Date()
        guard let pr = tracked.prs[prID], let account = account(pr.accountID) else { return }
        let file = automationStore.load()
        guard file.enabled, edited != nil || file.handler.enabled else {
            AgentLauncher.log.info("handler skipped: Handle with Agent or Run Automations is off")
            runFailed("Handle with Agent didn't run", "Turn on Run Automations and Handle with Agent in Settings → Automations.", id: Automation.handlerID, prID: prID)
            return
        }
        var handler = edited ?? file.handler
        let resume = mode == .resume || (mode == .handle && file.link(for: pr.repo, number: pr.number) != nil)
        handler.sessionID = resume ? Automation.linkedSession : nil
        launch(handler, pr: pr, login: account.login, event: event, eventID: "manual:\(t.ISO8601Format())", key: "handler|\(prID)", file: file, at: t,
               target: target, prompt: prompt || !resume, scenario: scenario, focus: focus)
    }

    /// A run that didn't start: a beep alone went unnoticed, so the pull request's pop-up (`prID`) says why in place of its
    /// buttons, or a note panel when it has none on screen (Recent Runs and the log keep it too).
    /// `reason`: the line's words on the pull request's own pop-up (no "owner/repo #n:" there), first so a cut keeps it.
    private func runFailed(_ title: String, _ message: String, id: UUID, prID: String? = nil, reason: String? = nil) {
        if let failureSink { failureSink(title, message); return }
        NSSound.beep()
        if let prID, NotificationPanels.shared.setRun(prID: prID, RunLine(phase: .failed, text: "\(reason ?? message) · \(title)")) { return }
        NotificationPanels.shared.show(note: message, title: title, id: id, actions: [])
    }

    /// Plans, launches and records one run. `event` nil = manual (Run menu, Try). Every run checks the duplicate and
    /// max-runs caps; the cooldown and per-poll budget (queue) were applied by `AutomationMatcher.plan` for automatic ones.
    /// Event runs (Run buttons, automatic) launch the automation as saved now, and not at all once it is off, removed or expired.
    /// `auto`: started on its own (never focuses or types into a running session); it shows its session as its settings say
    /// (`AutomationFile.focus`). A click: `focus`, Open & Show unless the button says otherwise.
    /// `pastLimit`: the limit notice's Run Anyway, one run past the max-runs cap.
    func run(_ automation: Automation, prID: String, event: PREvent?, auto: Bool = false, focus: OpenFocus = .show, handOff: Peer? = nil,
             also: [AutomationMatcher.Match] = [], pastLimit: Bool = false) {
        let t = Date()
        guard let pr = tracked.prs[prID], let account = account(pr.accountID) else { return }
        let file = automationStore.load()
        guard file.enabled else { return }
        var automation = automation
        if event != nil {
            guard let current = AutomationMatcher.current(automation.id, in: file.automations, now: t) else {
                AgentLauncher.log.info("run skipped: the automation was turned off, removed or expired")
                runFailed("\(automation.name) didn't run", "It was turned off, removed or expired.", id: automation.id, prID: prID)
                return
            }
            automation = current
        }
        let eventID = event?.id ?? "manual:\(t.ISO8601Format())"
        let key = "\(automation.id)|\(prID)|\(eventID)"
        if launching.contains(key) { return }
        if let reason = AutomationMatcher.blocked(pastLimit ? AutomationMatcher.unlimited(automation) : automation, prID: prID, eventID: eventID,
                                                  runs: file.runs, now: t, manual: true) {
            AgentLauncher.log.info("run skipped: \(reason, privacy: .public)")
            runFailed("\(automation.name) didn't run", reason, id: automation.id, prID: prID)
            return
        }
        // A background rule ends in a draft: no terminal, no target, session or prompt of its own.
        if let action = automation.backgroundAction { return startBackground(action, prID: prID, event: event, rule: automation, auto: auto) }
        launch(automation, pr: pr, login: account.login, event: event, eventID: eventID, key: key, file: file, at: t, auto: auto,
               focus: auto ? nil : focus, handOff: handOff, also: also)
    }

    /// Resolves a linked session and the target, plans, launches and records one run. A new Claude session starts with an id
    /// PullPing picks and, once launched, is the pull request's linked session. `scenario` nil: from `event` and the pull request.
    /// `focus` nil: what the run's session, rule or Settings say (`AutomationFile.focus`, automatic runs).
    private func launch(_ automation: Automation, pr: TrackedPR, login: String, event: PREvent?, eventID: String, key: String,
                        file: AutomationFile, at t: Date, auto: Bool = false, target: String? = nil, prompt: Bool = true, scenario: Scenario? = nil,
                        focus: OpenFocus? = .show, handOff: Peer? = nil,
                        also: [AutomationMatcher.Match] = []) {
        if launching.contains(key) { return }
        if automation.usesLinkedSession && !automation.startsNewWithoutLink && file.link(for: pr.repo, number: pr.number) == nil {
            AgentLauncher.log.info("run skipped: \(LaunchError.noLinkedSession.localizedDescription, privacy: .public)")
            runFailed("\(automation.name) didn't run", "\(pr.repo) #\(pr.number): \(LaunchError.noLinkedSession.localizedDescription)", id: automation.id, prID: pr.id,
                      reason: LaunchError.noLinkedSession.localizedDescription)
            return
        }
        launching.insert(key)
        let scenario = scenario ?? Scenario.derive(events: event.map { [$0] } ?? [], pr: pr)
        let record = { [weak self] (a: Automation, error: String?, link: SessionLink?, note: String, opened: OpenedSession?) in
            guard let self else { return }
            let name = AutomationCLI.runName(a, scenario: scenario, prompt: prompt)
            self.automationStore.mutate {
                $0.runs.append(RunRecord(automationID: a.id, prID: pr.id, eventID: eventID, at: t, ok: error == nil, detail: error ?? a.launcher.title + note,
                                         label: "\(name) · \(pr.repo) #\(pr.number)", head: pr.headOID))
                // A stack's run counts against every pull request it covers, and links each to its session.
                for m in also {
                    $0.runs.append(RunRecord(automationID: m.automation.id, prID: m.pr.id, eventID: m.event.id, at: t, ok: error == nil,
                                             detail: error ?? "one run for the stack with #\(pr.number)", label: "\(name) · \(m.pr.repo) #\(m.pr.number)",
                                             head: m.pr.headOID))
                }
                if error == nil, let opened { $0.openedSessions.append(opened) }
                if error == nil, let link {
                    $0.setLink(link)
                    for m in also {
                        var other = link
                        other.pr = PRRef(repo: m.pr.repo, number: m.pr.number)
                        $0.setLink(other)
                    }
                }
            }
            self.record([ActivityEntry(run: a, pr: pr, account: login, event: event?.kind, error: error, at: t, scenario: scenario, prompt: prompt)])
            if let error { self.runFailed("Couldn't start \(name)", "\(pr.repo) #\(pr.number): \(error)", id: a.id, prID: pr.id, reason: error) } else {
                NotificationPanels.shared.setRun(prID: pr.id, RunLine(phase: .running, text: "Agent running · \(name) in \(a.launcher.title)"))
            }
            self.launching.remove(key)
            self.reload()
        }
        do {
            let index = index(file.repoFolders)
            var (a, relinked, note, opens) = try file.resolved(automation, target: target, repo: pr.repo, number: pr.number, headRef: pr.headRef,
                                                               env: ProcessInfo.processInfo.environment, index: index)
            if auto, let id = a.sessionID { justStarted[id] = Date() }
            if let relinked { automationStore.mutate { $0.setLink(relinked) } }
            // A hand-off starts a new session in the linked one's folder; the link stays until that session takes over.
            let asked = handOff.flatMap { peer in
                a.sessionID.map { HandOff(sessionID: $0, agent: a.agent, peer: peer,
                                          transcript: ClaudeSessions.transcriptPath(sessionID: $0, env: ProcessInfo.processInfo.environment)) }
            }
            if asked != nil { a.sessionID = nil }
            let newID = LaunchPlanner.newSessionID(for: a)
            // Where the pull request's code is: its linked session's folder, else a found session's (`RepoLocator` hints).
            let candidate = found[pr.id]?.candidate
            let hints = [file.link(for: pr.repo, number: pr.number)?.cwd, candidate?.workDir, candidate?.launchDir].compactMap { $0 }
            // Asking the linked session is all a hand-off session is for, so it closes whatever its rule says.
            let closes = auto && (a.closesWhenDone || asked != nil)
            var plan = try LaunchPlanner.plan(a, pr: pr, event: event, account: login, runID: UUID().uuidString,
                                              runsDir: AgentLauncher.runsDir, home: NSHomeDirectory(), newSessionID: newID,
                                              folders: file.repoFolders, index: index, hints: hints, installed: installed, target: opens,
                                              prompt: prompt, scenario: scenario, task: file.task(scenario), resumeNote: file.resumeNote,
                                              focus: focus ?? file.focus(for: a, repo: pr.repo, number: pr.number), closes: closes)
            if auto, a.closesWhenDone { plan.promptText = [SessionClose.unattended, plan.promptText, SessionClose.instruction(opens.launcher)].joined(separator: "\n\n") }
            if auto { plan.focusRunning = nil }  // never focused: `handle` turned a busy one into an ask already
            let pulls = ([pr] + also.map(\.pr)).map { (url: $0.url.absoluteString, head: $0.headOID) }
            var before = asked.map { [$0.text(pulls: pulls)] } ?? []
            if !also.isEmpty { before.append(HandOff.stackText(pulls)) }
            if !before.isEmpty { plan.promptText = (before + [plan.promptText]).joined(separator: "\n\n") }
            // A hand-off's new session links itself only if it takes over. A stack's resumed session is linked to all it covers.
            let linkID = asked != nil ? nil : newID ?? (also.isEmpty ? nil : a.sessionID)
            let link = linkID.map { SessionLink(pr: PRRef(repo: pr.repo, number: pr.number), agent: a.agent, sessionID: $0, cwd: plan.cwd, setAt: t, source: "app", by: "") }
            NotificationPanels.shared.setRun(prID: pr.id, RunLine(phase: .starting, text: "Starting \(AutomationCLI.runName(a, scenario: scenario, prompt: prompt))…"))
            Task {
                let launched = await launcher(plan)
                // Only Claude Code says when it is idle, asks or has work left.
                let opened = closes && a.agent == .claude ? launched.ref.map {
                    OpenedSession(ref: $0, automationID: a.id, prID: pr.id, at: t, handOff: !a.closesWhenDone)
                } : nil
                record(a, launched.error, link, note + launched.note, opened)
            }
        } catch {
            AgentLauncher.log.error("run not planned: \(error.localizedDescription, privacy: .public)")
            record(automation, error.localizedDescription, nil, "", nil)
        }
    }

    /// The rule editor's Save; `expecting` as in `setHandler`.
    @discardableResult
    func saveAutomation(_ automation: Automation, expecting: Automation? = nil) -> Bool {
        var automation = automation
        automation.source = "ui"  // last writer; the CLI sets "cli"
        let saved = automationStore.mutate { file -> Bool in
            let index = file.automations.firstIndex { $0.id == automation.id }
            guard expecting == nil || Self.same(index.map { file.automations[$0] }, expecting) else { return false }
            if let index { file.automations[index] = automation } else { file.automations.append(automation) }
            return true
        }
        reload()
        return saved
    }

    func removeAutomation(_ id: UUID) {
        automationStore.mutate { $0.automations.removeAll { $0.id == id } }
        reload()
    }

    // MARK: Background runs

    /// Background Runs in Settings → Automations, under Run Automations.
    var backgroundOn: Bool { automationFile.enabled && automationFile.background.enabled }

    /// The pull request's latest background run (the detail pane's Agent Draft section, Cancel in the menus).
    func backgroundRun(for pr: TrackedPR) -> RunRecord? { automationFile.runs.last { $0.prID == pr.id && $0.background != nil } }

    /// A run's draft while it exists (7 days, until discarded or posted).
    func draft(_ runID: String) -> BackgroundDraft? { persist ? BackgroundDraft.load(runID: runID, runsDir: AgentLauncher.runsDir) : nil }

    /// Review in Background or Summarize (a menu, `rule`'s background action, `auto`: a rule on its own): checks the gates and caps
    /// (`BackgroundQueue`), queues the run, starts it when a slot is free. A refusal is logged; a click also gets a note.
    func startBackground(_ action: BackgroundAction, prID: String, event: PREvent?, rule: Automation? = nil, auto: Bool = false) {
        guard let pr = tracked.prs[prID], let account = account(pr.accountID) else { return }
        let t = Date(), runID = UUID().uuidString.lowercased(), title = rule?.name ?? action.title
        let refusal = automationStore.mutate { file -> String? in
            guard file.enabled else { return "Run Automations is off" }
            if let reason = BackgroundPlanner.unsupported((rule ?? file.handler).agent) ?? BackgroundQueue.eligible(action, pr: pr)
                ?? BackgroundQueue.admit(action, pr: pr, settings: file.background, runs: file.runs, now: t, auto: auto) { return reason }
            file.runs.append(.background(action, pr: pr, rule: rule, eventID: event?.id ?? "manual:\(t.ISO8601Format())", runID: runID, at: t))
            return nil
        }
        reload()
        if let refusal {
            BackgroundRunner.log.info("background run not started: \(refusal, privacy: .public)")
            record([ActivityEntry(background: title, stage: .refused, pr: pr, account: account.login, runID: nil, error: refusal, at: t)])
            if !auto { runFailed("\(title) didn't start", "\(pr.repo) #\(pr.number): \(refusal)", id: Automation.backgroundID, prID: prID, reason: refusal) }
            return
        }
        pumpBackground()
        NotificationPanels.shared.setRun(prID: prID, RunLine(phase: .running, text: backgroundJobs[runID] == nil
            ? "Queued in the background · \(title)" : "Agent running in the background · \(title)"))
    }

    /// Starts queued runs into free slots, and stops a running one the command line cancelled. After every queue change and
    /// on the clock (runs queued from the command line).
    func pumpBackground() {
        guard persist else { return }
        for (id, job) in backgroundJobs where automationFile.runs.last(where: { $0.runID == id })?.status == .cancelled { job.stop(.cancelled) }
        for runID in BackgroundQueue.next(automationFile.runs, running: backgroundJobs.count) { begin(runID) }
    }

    private func begin(_ runID: String) {
        guard backgroundJobs[runID] == nil, backgroundJobs.count < BackgroundSettings.maxRunning,
              let run = automationFile.runs.last(where: { $0.runID == runID }), run.status == .queued, let action = run.background else { return }
        let job = BackgroundJob(runID: runID)
        backgroundJobs[runID] = job
        let file = automationStore.load()
        let rule = run.automationID == Automation.backgroundID ? nil : file.automations.first { $0.id == run.automationID }
        guard let pr = tracked.prs[run.prID], let account = account(pr.accountID) else {
            return finishBackground(runID, outcome: .init(status: .failed, error: "The pull request is no longer tracked"))
        }
        automationStore.mutate { file in
            guard let i = file.runs.lastIndex(where: { $0.runID == runID }) else { return }
            (file.runs[i].status, file.runs[i].detail) = (.running, "Running")
        }
        reload()
        record([ActivityEntry(background: rule?.name ?? action.title, stage: .started, pr: pr, account: account.login, runID: runID, at: Date())])
        let input = BackgroundRunner.Input(runID: runID, action: action, pr: pr, login: account.login, token: Keychain.get(account.tokenService),
                                           file: file, rule: rule, index: index(file.repoFolders), runsDir: AgentLauncher.runsDir)
        Task {
            let outcome = await BackgroundRunner.run(input, job: job)
            finishBackground(runID, outcome: outcome)
        }
    }

    /// Records the result (a command-line cancel stays cancelled), logs it, shows the panel, starts the next.
    private func finishBackground(_ runID: String, outcome: BackgroundRunner.Outcome) {
        backgroundJobs[runID] = nil
        let saved = automationStore.mutate { file -> RunRecord? in
            guard let i = file.runs.lastIndex(where: { $0.runID == runID }) else { return nil }
            let status = file.runs[i].status == .cancelled ? .cancelled : outcome.status
            file.runs[i].status = status
            file.runs[i].ok = status == .done
            file.runs[i].detail = status == .done ? "\(outcome.draft?.action.result.capitalized ?? "Draft") ready" : outcome.error ?? status.word.capitalized
            file.runs[i].sessionID = outcome.sessionID
            file.runs[i].head = outcome.head ?? file.runs[i].head
            file.runs[i].draft = outcome.draft.flatMap { BackgroundDraft.url(runID: $0.runID, runsDir: AgentLauncher.runsDir)?.path }
            return file.runs[i]
        }
        reload()
        guard let saved, let action = saved.background, let pr = tracked.prs[saved.prID] else { return pumpBackground() }
        let login = account(pr.accountID)?.login ?? ""
        let title = String(saved.label.split(separator: " · ").first ?? Substring(action.title))
        record([ActivityEntry(background: title, stage: saved.ok ? .ready : .failed, pr: pr, account: login, runID: runID,
                              error: saved.ok ? nil : saved.detail, at: Date())])
        if settings.notificationsEnabled && !isPaused && saved.status != .cancelled { showBackground(saved, draft: outcome.draft, pr: pr, title: title) }
        pumpBackground()
    }

    /// The result's panel (an alert: it stays): a review or triage draft (Review Draft…, Open Session, Discard), a summary
    /// (Open Session, Copy), or a failure. The agent's summary is shown as cleaned plain text.
    private func showBackground(_ run: RunRecord, draft: BackgroundDraft?, pr: TrackedPR, title: String) {
        guard let runID = run.runID else { return }
        let id = UUID(uuidString: runID) ?? Automation.backgroundID
        let place = "\(pr.repo) #\(pr.number) · \(PromptTemplate.clean(pr.title, max: 120))"
        let open = run.sessionID == nil ? [] : [PanelAction(id: id, title: "Open Session", run: { [weak self] in self?.openBackgroundSession(runID: runID) }, symbol: "terminal")]
        guard let draft else {
            return NotificationPanels.shared.show(note: "\(place)\n\(run.detail)", title: "\(title) failed", id: id, actions: open)
        }
        if draft.action == .summarize {
            let copy = PanelAction(id: id, title: "Copy", run: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(draft.body.isEmpty ? draft.summary : draft.body, forType: .string)
            }, symbol: "doc.on.doc")
            return NotificationPanels.shared.show(note: "\(place)\n\(draft.summary)", title: "Summary ready", id: id, actions: open + [copy])
        }
        let triage = draft.action == .triage
        NotificationPanels.shared.show(
            note: triage ? "\(place)\n\(draft.summary)" : "\(place)\nSuggests: \(draft.verdict.phrase). \(draft.summary)",
            title: triage ? "Triage draft ready" : "Review draft ready", id: id,
            actions: [PanelAction(id: id, title: "Review Draft…", run: { [weak self] in self.map { DraftWindows.shared.show(store: $0, runID: runID) } }, symbol: "doc.text.magnifyingglass")]
                + open + [PanelAction(id: id, title: "Discard", run: { [weak self] in self?.discardDraft(runID) }, symbol: "trash")])
    }

    /// Cancel Background Review: a running run's process is stopped (its result records "cancelled"); a queued one never starts.
    func cancelBackground(_ runID: String) {
        if let job = backgroundJobs[runID] { return job.stop(.cancelled) }
        let cancelled = automationStore.mutate { file -> RunRecord? in
            guard let i = file.runs.lastIndex(where: { $0.runID == runID }), file.runs[i].status == .queued else { return nil }
            (file.runs[i].status, file.runs[i].ok, file.runs[i].detail) = (.cancelled, false, "Cancelled")
            return file.runs[i]
        }
        reload()
        if let cancelled, let pr = tracked.prs[cancelled.prID] {
            record([ActivityEntry(background: cancelled.background?.title ?? "", stage: .failed, pr: pr, account: account(pr.accountID)?.login ?? "",
                                  runID: runID, error: "Cancelled", at: Date())])
        }
    }

    /// At quit: running runs stop and stay interrupted (never restarted). TERM only: the app exits before the 5-second KILL,
    /// so an agent that ignores TERM keeps running without the 10-minute limit, as after a crash or a force quit.
    func interruptBackground() {
        for job in backgroundJobs.values { job.stop(.interrupted) }
        guard !backgroundJobs.isEmpty else { return }
        let ids = Set(backgroundJobs.keys)
        automationStore.mutate { file in
            for i in file.runs.indices where ids.contains(file.runs[i].runID ?? "") && file.runs[i].status == .running {
                (file.runs[i].status, file.runs[i].ok, file.runs[i].detail) = (.interrupted, false, "Interrupted: PullPing quit")
            }
        }
    }

    /// Deletes a draft (the panel's Discard, the draft window's); its run stays in Recent Runs.
    func discardDraft(_ runID: String) {
        let gone = draft(runID)
        automationStore.mutate { file in if let i = file.runs.lastIndex(where: { $0.runID == runID }) { file.runs[i].draft = nil } }
        if let url = BackgroundDraft.url(runID: runID, runsDir: AgentLauncher.runsDir) { try? FileManager.default.removeItem(at: url) }
        reload()
        if let gone {
            record([ActivityEntry(background: gone.action.title, stage: .discarded, pr: tracked.prs[gone.prID] ?? gone.pr, account: gone.login, runID: runID, at: Date())])
        }
        UUID(uuidString: runID).map { NotificationPanels.shared.dismiss(prID: "note:\($0)") }
        DraftWindows.shared.close(runID)
    }

    /// Open Session: the run's headless session, resumed in a terminal with the default Open With target and no prompt (an
    /// interactive session: the user's own permissions apply there). Recorded as a Handle with Agent run.
    func openBackgroundSession(runID: String) {
        let file = automationStore.load()
        guard let run = file.runs.last(where: { $0.runID == runID }), let session = run.sessionID, let pr = tracked.prs[run.prID],
              let account = account(pr.accountID) else {
            return runFailed("Open Session didn't run", "The session or its pull request is gone.", id: Automation.backgroundID)
        }
        guard file.enabled else { return runFailed("Open Session didn't run", "Turn on Run Automations in Settings → Automations.", id: Automation.backgroundID) }
        let draft = draft(runID)
        let rule = file.automations.first { $0.id == run.automationID }
        var a = file.handler
        a.agent = draft?.agent ?? (rule ?? file.handler).agent
        if a.agent != file.handler.agent { a.agentCommand = rule?.agent == a.agent ? rule?.agentCommand ?? "" : "" }
        a.sessionID = session
        a.workingDirectory = draft?.cwd ?? AgentLauncher.runsDir.appendingPathComponent(runID).path
        let t = Date()
        launch(a, pr: pr, login: account.login, event: nil, eventID: "manual:\(t.ISO8601Format())", key: "background|\(runID)", file: file, at: t, prompt: false)
    }

    /// Has PullPing posted as `login` before (the one-time question was answered)?
    func postConfirmed(_ login: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: DefaultsKey.postConfirmedLogins) ?? []).contains(login.lowercased())
    }

    private func confirmPosting(_ login: String) {
        guard persist, !postConfirmed(login) else { return }
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: DefaultsKey.postConfirmedLogins) ?? []) + [login.lowercased()],
                                  forKey: DefaultsKey.postConfirmedLogins)
    }

    /// The draft window's Post, the only path that writes to GitHub: one review with the account that tracks the pull request,
    /// the edited body and the chosen event, pinned to the draft's commit (`DraftPost.refusal`, checked again against a fresh
    /// head right before); a triage draft posts one comment on its issue, nothing else. nil = posted (the draft is used up);
    /// else why not, and the draft stays. `askedNow`: the user just
    /// answered the one-time "Post as @login?" question; it is remembered only once the post went through.
    func postDraft(_ draft: BackgroundDraft, body: String, event: DraftPost.Event, askedNow: Bool = false) async -> String? {
        guard persist else { return "Not in the demo." }
        guard draft.action != .summarize else { return "Only a review or triage draft can be posted." }
        let triage = draft.action == .triage, event = triage ? .comment : event
        guard askedNow || postConfirmed(draft.login) else { return "PullPing has not posted as @\(draft.login) before: confirm it first." }
        let body = BackgroundPlanner.clean(body)  // what the window showed: draft.json may have been edited since
        guard let account = account(draft.accountID) else { return "@\(draft.login) is no longer an account in PullPing." }
        let pr = tracked.prs[draft.prID]
        if let reason = DraftPost.refusal(event, body: body, draftHead: draft.head, head: pr?.headOID ?? draft.head, open: (pr?.state ?? .open) == .open, issue: triage) {
            return reason
        }
        let client = GitHubClient(transport: URLSessionTransport(), token: Keychain.get(account.tokenService))
        do {
            if triage {
                _ = try await client.postIssueComment(issueID: draft.prID, body: body)
            } else {
                let now = try await client.pullRequestHead(prID: draft.prID)
                if let reason = DraftPost.refusal(event, body: body, draftHead: draft.head, head: now.head, open: now.open) { return reason }
                _ = try await client.postReview(prID: draft.prID, commitOID: draft.head, event: event, body: body)
            }
        } catch {
            return "GitHub didn't take it: \((error as? AccountStatus)?.word ?? error.localizedDescription)"
        }
        confirmPosting(draft.login)
        automationStore.mutate { file in
            guard let i = file.runs.lastIndex(where: { $0.runID == draft.runID }) else { return }
            (file.runs[i].draft, file.runs[i].detail) = (nil, "Posted: \(event.title) as @\(account.login)")
        }
        if let file = BackgroundDraft.url(runID: draft.runID, runsDir: AgentLauncher.runsDir) { try? FileManager.default.removeItem(at: file) }
        reload()
        record([ActivityEntry(background: "\(triage ? "Triage" : "Review"): \(event.title) as @\(account.login)", stage: .posted, pr: pr ?? draft.pr, account: account.login,
                              runID: draft.runID, at: Date())])
        BackgroundRunner.log.info("posted a \(triage ? "comment" : "review") (\(event.rawValue, privacy: .public)) on \(draft.repo, privacy: .public) #\(draft.number)")
        UUID(uuidString: draft.runID).map { NotificationPanels.shared.dismiss(prID: "note:\($0)") }
        return nil
    }

    // MARK: Accounts

    /// Stores the token (and a Sign in with GitHub refresh token) in the keychain, then polls the new account (its first sync is silent).
    func addAccount(_ viewer: Viewer, token: String, refreshToken: String, kind: AuthKind) {
        let account = Account(login: viewer.login, avatarURL: viewer.avatarURL, authKind: kind)
        Keychain.set(account.tokenService, token)
        Keychain.set(account.refreshService, refreshToken)
        accounts.append(account)
        statuses[account.id] = viewer.status
        poll(.accountAdded)
    }

    /// Refresh token first: a stale access token is refreshed again, a stale refresh token is dead.
    /// On the main actor, like `removeAccount`, so tokens refreshed for an account removed meanwhile are dropped, not saved as orphans.
    private func saveTokens(_ account: Account, _ tokens: OAuthTokens) -> Bool {
        guard self.account(account.id) != nil else { return false }
        return Keychain.set(account.refreshService, tokens.refresh) && Keychain.set(account.tokenService, tokens.access)
    }

    /// Deletes the keychain items and the account's tracked pull requests.
    func removeAccount(_ id: UUID) {
        guard let account = account(id) else { return }
        Keychain.set(account.tokenService, "")
        Keychain.set(account.refreshService, "")
        accounts.removeAll { $0.id == id }
        statuses[id] = nil
        mutate { state in
            state.prs = state.prs.filter { $0.value.accountID != id }
            state.baselinedAccounts.remove(id)
            state.lastPollAt[id] = nil
            state.watchedSince?[id] = nil  // its patterns no longer mark other accounts' issues watched
        }
    }

    /// Fixtures and screenshots only.
    func setTracked(_ body: (inout TrackedState) -> Void) { mutate(body) }
}
