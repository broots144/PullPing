import Foundation
import Network
import os

public enum PollReason: Sendable { case timer, manual, wake, networkBack, accountAdded }

/// Counts for logs and smoke mode.
public struct PollStats: Sendable, Equatable {
    public var login = ""
    public var involved = 0, requested = 0, reviewed = 0, issues = 0, watched = 0, watchedPulls = 0, pages = 0, discoverCost = 0
    public var tracked = 0, changed = 0, new = 0, dropped = 0
    public var batches = 0, refreshed = 0, refreshCost = 0
    /// Left out until the next poll: GitHub could not say who pushed.
    public var held = 0
    /// Discussions found, discussions refreshed, last words read, and what these cost.
    public var discussions = 0, discussionsRefreshed = 0, lastWords = 0, extraCost = 0
    public var rateLimit: RateLimit?
    /// First sync of the account: state filled, no events emitted.
    public var baseline = false
}

public struct AccountResult: Sendable {
    public var status: AccountStatus
    public var events: [PREvent]
    public var stats: PollStats
}

public struct PollReport: Sendable {
    public var results: [UUID: AccountResult]
    /// New events of every polled account, own ones included (`isOwn`); the App decides what to show.
    public var events: [PREvent]
    public var startedAt: Date
    public var finishedAt: Date
    public var offline: Bool
}

public actor Poller {
    static let log = Logger(subsystem: "com.padina.pullping", category: "poller")
    static let minRemaining = 300
    /// New watched issues and pull requests refreshed per poll (newest first); the rest follow on the next polls.
    static let maxFreshWatched = 100
    static let maxBackoff: TimeInterval = 30 * 60
    static let manualGap: TimeInterval = 10

    private let transport: GraphQLTransport
    private let tokenProvider: @Sendable (Account) -> String?
    private let refreshToken: @Sendable (Account) -> String?
    private let saveTokens: @Sendable (Account, OAuthTokens) async -> Bool
    private let store: StateStore
    private let settings: @Sendable () -> AppSettings
    private let automations: @Sendable () -> [Automation]
    private let now: @Sendable () -> Date
    private var busy: Set<UUID> = []
    private var failures: [UUID: Int] = [:]
    /// Per account, pull request → since when GitHub can't say who pushed (`GitHubClient.fillCommitDetails`). After `holdLimit`, longer than a
    /// rate limit lasts, it goes on without the name: its other events must not wait forever.
    private var heldSince: [UUID: [String: Date]] = [:]
    static let holdLimit: TimeInterval = 2 * 3600
    private var notBefore: [UUID: Date] = [:]
    /// Failed discussion parts in a row, and when to try again: apart from the account's own backoff.
    private var discussionFailures: [UUID: (count: Int, retryAt: Date)] = [:]
    private var lastManual: Date?
    /// Every account's login, lowercased (`pollAll`): an issue opened from another of my accounts is not a New issue.
    private var ownLogins: Set<String> = []
    /// The accounts that are polled (`pollAll`).
    private var enabledAccounts: Set<UUID> = []
    private var paused = false
    private var loop: Task<Void, Never>?
    private let monitor = NWPathMonitor()
    public private(set) var isOffline = false

    /// `refreshToken` / `saveTokens`: the Sign in with GitHub refresh token and where a refreshed pair goes (the keychain in the app);
    /// `saveTokens` returns false when the pair was not saved (keychain write failed, account removed meanwhile).
    /// `automations`: the enabled rules and hooks: where one acts on it, CI is waited for also on a list-only pull request.
    public init(transport: GraphQLTransport, tokenProvider: @escaping @Sendable (Account) -> String?,
                refreshToken: @escaping @Sendable (Account) -> String? = { _ in nil },
                saveTokens: @escaping @Sendable (Account, OAuthTokens) async -> Bool = { _, _ in true }, state: StateStore,
                settings: @escaping @Sendable () -> AppSettings, automations: @escaping @Sendable () -> [Automation] = { [] },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.tokenProvider = tokenProvider
        self.refreshToken = refreshToken
        self.saveTokens = saveTokens
        self.store = state
        self.settings = settings
        self.automations = automations
        self.now = now
    }

    /// Timer loop + network monitor, once per app run. `accounts` is read before every poll; every report goes to `onReport`
    /// (offline changes send an empty report with `offline` set).
    public func start(accounts: @escaping @Sendable () async -> [Account], onReport: @escaping @Sendable (PollReport) async -> Void) {
        guard loop == nil else { return }
        monitor.pathUpdateHandler = { _ in
            Task { await self.networkChanged(accounts: accounts, onReport: onReport) }
        }
        monitor.start(queue: .global(qos: .utility))
        loop = Task {
            while !Task.isCancelled {
                if !paused && !isOffline { await onReport(await pollAll(accounts: await accounts(), reason: .timer)) }
                let interval = Double(settings().pollIntervalMinutes * 60)
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval / 10))
            }
        }
    }

    /// The App pauses on `willSleep` and resumes + polls (`.wake`) on `didWake`.
    public func setPaused(_ paused: Bool) { self.paused = paused }

    private func networkChanged(accounts: @Sendable () async -> [Account], onReport: @Sendable (PollReport) async -> Void) async {
        // The current path, not the one the update carried: these Tasks can reach the actor out of order.
        let online = monitor.currentPath.status == .satisfied
        guard isOffline == online else { return }
        isOffline = !online
        if online {
            await onReport(await pollAll(accounts: await accounts(), reason: .networkBack))
        } else {
            let t = now()
            await onReport(PollReport(results: [:], events: [], startedAt: t, finishedAt: t, offline: true))
        }
    }

    /// Enabled accounts in parallel. Timer polls skip offline and backed-off accounts; manual polls run at most every 10 s.
    public func pollAll(accounts: [Account], reason: PollReason) async -> PollReport {
        let start = now()
        var report = PollReport(results: [:], events: [], startedAt: start, finishedAt: start, offline: isOffline)
        if reason == .manual {
            if let lastManual, start.timeIntervalSince(lastManual) < Self.manualGap { return report }
            lastManual = start
        }
        if reason == .timer && isOffline { return report }
        let due = accounts.filter { $0.enabled && (reason != .timer || (notBefore[$0.id] ?? .distantPast) <= start) }
        ownLogins = Set(accounts.map { $0.login.lowercased() })
        enabledAccounts = Set(accounts.filter(\.enabled).map(\.id))
        await withTaskGroup(of: (UUID, AccountResult?).self) { group in
            for account in due { group.addTask { (account.id, await self.poll(account: account)) } }
            for await (id, result) in group {
                guard let result else { continue }
                report.results[id] = result
                report.events += result.events
            }
        }
        report.finishedAt = now()
        return report
    }

    /// One account; nil when a poll of that account is already running.
    public func poll(account: Account) async -> AccountResult? {
        guard busy.insert(account.id).inserted else { return nil }
        defer { busy.remove(account.id) }
        let result = await pollOnce(account)
        updateBackoff(account.id, result.status)
        Self.log.info("poll: status=\(String(describing: result.status), privacy: .public) changed=\(result.stats.changed) refreshed=\(result.stats.refreshed) held=\(result.stats.held) events=\(result.events.count) cost=\(result.stats.discoverCost + result.stats.refreshCost + result.stats.extraCost) remaining=\(result.stats.rateLimit?.remaining ?? -1)")
        return result
    }

    /// ×2 per consecutive failure, from one interval up to 30 min.
    static func backoff(failures: Int, interval: TimeInterval) -> TimeInterval {
        min(interval * pow(2, Double(failures)), maxBackoff)
    }

    private func updateBackoff(_ id: UUID, _ status: AccountStatus) {
        let interval = Double(settings().pollIntervalMinutes * 60)
        switch status {
        case .failed, .rateLimited:
            let count = (failures[id] ?? 0) + 1
            failures[id] = count
            var until = now().addingTimeInterval(Self.backoff(failures: count, interval: interval))
            if case .rateLimited(let resetAt) = status { until = max(until, resetAt) }
            notBefore[id] = until
        case .ok, .ssoRequired, .missingScope, .missingPermission:
            failures[id] = nil
            notBefore[id] = nil
        default:
            break
        }
    }

    /// An expired Sign in with GitHub token (401) is refreshed once and the poll retried once. Runs inside `poll(account:)`,
    /// whose busy set keeps one poll per account, so a refresh token (single use) is never sent twice at the same time.
    private func pollOnce(_ account: Account) async -> AccountResult {
        guard let token = tokenProvider(account), !token.isEmpty else { return AccountResult(status: .badToken, events: [], stats: PollStats()) }
        let result = await pollOnce(account, token: token)
        guard result.status == .badToken, let refresh = refreshToken(account), !refresh.isEmpty else { return result }
        let tokens: OAuthTokens
        do {
            tokens = try await DeviceFlow.refresh(refresh, clientID: account.clientID ?? GitHubOAuth.clientID, transport: transport)
        } catch DeviceFlowError.badRefreshToken {
            // GitHub rejected it for good: forget it so it is not re-sent every poll. The account stays "Token rejected".
            _ = await saveTokens(account, OAuthTokens(access: token, refresh: ""))
            return result
        } catch is DeviceFlowError {
            return result
        } catch {
            // Network trouble, not a rejection: keep the refresh token and report offline/failed like any poll.
            return AccountResult(status: GitHubClient.status(for: error), events: [], stats: result.stats)
        }
        guard await saveTokens(account, tokens) else {
            return AccountResult(status: .failed("Could not save the renewed GitHub sign-in to the keychain."), events: [], stats: result.stats)
        }
        return await pollOnce(account, token: tokens.access)
    }

    private func pollOnce(_ account: Account, token: String) async -> AccountResult {
        var stats = PollStats()
        let client = GitHubClient(transport: transport, token: token)
        do {
            // 1. Discover open PRs (and open issues, mine and in repositories I watch, unless tracking them is off).
            let s = settings(), trackIssues = s.trackIssues
            let found = try await client.discover(issues: trackIssues, watched: trackIssues
                ? IssueWatch.query(owned: s.watchOwnedIssues, extra: s.watchedIssueRepos, excluded: s.excludedIssueRepos) : nil, pulls: s.trackPullRequests
                ? IssueWatch.query(owned: s.watchOwnedIssues, extra: s.watchedIssueRepos, excluded: s.excludedIssueRepos, pulls: true) : nil)
            let watchList = IssueWatch.patterns(login: found.login, owned: s.watchOwnedIssues, extra: s.watchedIssueRepos), patterns = trackIssues ? watchList : []
            // Every account's: a pull request in what another of mine owns is on the list too, whoever polls.
            let logins = ownLogins.union([found.login.lowercased()])
            let pullList = logins.reduce(watchList) { list, login in list + IssueWatch.patterns(login: login, owned: s.watchOwnedIssues, extra: []) }
            stats.login = found.login
            (stats.involved, stats.requested, stats.reviewed, stats.issues, stats.watched, stats.watchedPulls, stats.pages)
                = (found.involved, found.requested, found.reviewed, found.issues, found.watched, found.watchedPulls, found.pages)
            stats.discoverCost = client.cost
            let before = store.state
            let since = before.watchedSince?[account.id] ?? [:]
            // Every account's patterns decide what is watched: an issue two accounts see is one entry, refreshed by either.
            let others = trackIssues ? (before.watchedSince ?? [:]).filter { $0.key != account.id }.map(\.value) : []
            let watchPatterns = patterns + others.flatMap(\.keys).filter { !patterns.contains($0) }
            let watchSince = others.reduce(since) { $0.merging($1) { min($0, $1) } }
            // Only issues opened since this account's last poll notify, so one that comes back (Reset Ignored, pruned then
            // reopened, past `maxFreshWatched`) is not new again. 5 min of slack for search-index lag and clock skew.
            let lastPoll = before.lastPollAt[account.id].map { $0.addingTimeInterval(-300) } ?? .distantPast
            var stamps = found.stamps.filter { !before.ignoredIDs.contains($0.key) }

            // 2. Stamps for tracked PRs the searches missed (closed ones in retention, search lag).
            let tracked = before.prs.values.filter { $0.accountID == account.id && !$0.isDiscussion && (trackIssues || !$0.isIssue) }
            stats.tracked = tracked.count
            let (extra, dropped) = try await client.stamps(tracked.map(\.id).filter { stamps[$0] == nil })
            for stamp in extra { stamps[stamp.id] = stamp }
            stats.dropped = dropped.count

            // A pull request this account knows only from the watch list.
            func viaList(_ id: String) -> Bool { stamps[id].map { $0.onlyWatched || (!$0.inPulls && before.prs[id]?.isListOnly == true) } ?? false }
            // Another account that is on and was read about as lately as this one.
            let enabled = enabledAccounts, slack = Double(3 * s.pollIntervalMinutes * 60)
            func polled(_ other: UUID, _ state: TrackedState) -> Bool {
                enabled.contains(other) && (state.lastPollAt[other] ?? .distantPast) >= (state.lastPollAt[account.id] ?? .distantPast).addingTimeInterval(-slack)
            }
            // It stays with the account that has it: one with a part in it, or one that reads it anyway.
            func held(_ old: TrackedPR, _ state: TrackedState) -> Bool {
                old.isPullRequest && old.accountID != account.id && viaList(old.id) && (!old.isListOnly || polled(old.accountID, state))
            }
            // Another account had it from the list alone: it starts over here, or a request for my review would count as old.
            func takesOver(_ old: TrackedPR, _ state: TrackedState) -> Bool { old.isListOnly && old.accountID != account.id && !held(old, state) }
            // CI is not waited for on a list-only PR, unless its result was asked for (an update ticked at level Everything, a rule, a
            // hook): in a busy repository that would read dozens on every poll.
            let ci: Set<EventKind> = [.ciPassed, .ciFailed], updates = s.updates
            let pending = before.prs.values.contains { $0.isListOnly && $0.ci == .pending }
            // With or without a linked session: that is decided when the event is there.
            let followers = !pending ? [] : automations().map { rule -> Automation in
                var rule = rule
                rule.sessionID = nil
                return rule
            }
            func waitsForCI(_ old: TrackedPR) -> Bool {
                !old.isListOnly || (!updates.kinds(for: old.repo).isDisjoint(with: ci) && IssueWatch.everything(old.repo, s, logins: logins))
                    || followers.contains { $0.isHook ? $0.pr!.matches(old) : !$0.kinds.isDisjoint(with: ci) && $0.startsOn(old) && AutomationMatcher.fits($0, old) }
            }

            // 3. Changed = new, updated, state changed, or CI still pending (CI completion does not bump updatedAt),
            // or the requested search disagrees with the team-request role (the search index lags the PR),
            // or my PR's merge state is still UNKNOWN (computed lazily after a push; resolving it doesn't bump updatedAt either),
            // or a list-only PR that one of my searches finds now, or that this account takes over,
            // or an open PR last refreshed before 0.7.0 (no `autoMerge`): refreshed once to fill `myReview` / `autoMerge`,
            // or one whose CI failure is from before 0.16.0 (no `createdAt`), which counted replaced checks,
            // or one whose review commit is still to be asked (`commitUnknown`).
            // shortcut: a PR seen by two accounts is one entry, owned by whichever account refreshed it last.
            let changed = stamps.values.filter { stamp in
                guard let old = before.prs[stamp.id] else { return true }
                if held(old, before) { return false }
                return old.updatedAt != stamp.updatedAt || old.state != stamp.state || (old.state == .open && old.ci == .pending && waitsForCI(old))
                    || (old.isListOnly && stamp.inPulls) || takesOver(old, before)
                    || (stamp.inRequested != old.roles.contains(.teamReviewRequested) && !old.roles.contains(.reviewRequested))
                    || (old.state == .open && old.roles.contains(.author) && old.mergeState == "UNKNOWN")
                    || (old.state == .open && !old.isIssue && (old.autoMerge == nil || old.baseRef == nil))
                    || (old.state == .open && !old.isIssue && old.ci == .failure && old.createdAt == nil)
                    || (old.state == .open && old.myReview.map { $0.commitOID == nil && $0.commitUnknown == nil } ?? false)
            }.map(\.id).sorted()
            var fresh = changed.filter { before.prs[$0].map { takesOver($0, before) } ?? true }
            // New watched issues and pull requests I am not part of: the newest 100 of both per poll (a first sync can find 500 of
            // each, and one failed batch throws the whole poll away). The rest follow on the next polls, silent: they were open
            // before this one.
            let backlog = Set(fresh.filter { stamps[$0]?.onlyWatched == true }
                .sorted { (stamps[$0]!.watchedRank!, $0) < (stamps[$1]!.watchedRank!, $1) }.dropFirst(Self.maxFreshWatched))
            fresh.removeAll { backlog.contains($0) }
            let known = changed.filter { before.prs[$0].map { !takesOver($0, before) } ?? false }
            stats.changed = changed.count
            stats.new = fresh.count
            stats.rateLimit = client.rateLimit
            if let limit = client.rateLimit, limit.remaining < Self.minRemaining {
                return AccountResult(status: .rateLimited(resetAt: limit.resetAt), events: [], stats: stats)
            }

            // 4. Refresh in batches of 20: known PRs since their watermark, new ones with 24 h of history.
            let t = now()
            let waiting = heldSince[account.id] ?? [:]
            client.overdue = Set(waiting.filter { t.timeIntervalSince($0.value) >= Self.holdLimit }.keys)
            var snapshots: [PRSnapshot] = []
            for batch in known.chunked(GitHubClient.refreshBatch) {
                let since = batch.compactMap { before.prs[$0]?.lastSeenAt }.min().map { $0.addingTimeInterval(-60) }
                snapshots += try await client.refresh(batch, since: since, known: before.prs)
                stats.batches += 1
            }
            for batch in fresh.chunked(GitHubClient.refreshBatch) {
                snapshots += try await client.refresh(batch, since: t.addingTimeInterval(-86_400))
                stats.batches += 1
            }
            heldSince[account.id] = Dictionary(uniqueKeysWithValues: client.held.map { ($0, waiting[$0] ?? t) })
            stats.held = client.held.count
            stats.refreshed = snapshots.count
            stats.refreshCost = client.cost - stats.discoverCost
            stats.rateLimit = client.rateLimit

            // 5–8. Diff, prune, persist; the first sync of an account is silent and marks everything read.
            let retention = settings().retentionDays
            var events: [PREvent] = []
            stats.baseline = store.update { state -> Bool in
                for id in dropped { state.prs[id] = nil }
                for snapshot in snapshots where !state.ignoredIDs.contains(snapshot.id) {
                    let stamp = stamps[snapshot.id], entry = state.prs[snapshot.id], isNew = entry == nil
                    // Checked again: another account's poll may have stored it meanwhile.
                    if let entry, held(entry, state) { continue }
                    let previous = entry.flatMap { takesOver($0, state) ? $0 : nil }, list = viaList(snapshot.id)
                    let pullsSince = isNew && list ? IssueWatch.since(snapshot.repo, patterns: watchList, since: before.pullsSince?[account.id] ?? [:],
                                                                     excluded: s.excludedIssueRepos, now: t) : nil
                    var (pr, new) = EventEngine.diff(old: previous == nil ? entry : nil, snapshot: snapshot, me: found.login, accountID: account.id,
                                                     inRequestedSearch: stamp?.inRequested ?? false, inReviewedSearch: stamp?.inReviewed ?? false,
                                                     watchedSince: (snapshot.isIssue ? IssueWatch.since(snapshot.repo, patterns: watchPatterns, since: watchSince,
                                                                                                       excluded: s.excludedIssueRepos, now: t) : pullsSince)
                                                        .map { max($0, lastPoll) },
                                                     ownLogins: ownLogins, ignoreBots: s.ignoreBots, foundByList: list, now: t)
                    if let previous {
                        pr.keepChoices(of: previous)
                        Attention.endDismissal(&pr, by: new, ownLogins: ownLogins)  // as in `diff`
                    }
                    // The CI that was running ended when nobody waited for it. A rule added since must not start on it; a hook is
                    // put on what PullPing showed as running, so it hears.
                    if pr.isListOnly, let entry, entry.ci == .pending, entry.headOID == pr.headOID, let end = snapshot.ciEndedAt, end < lastPoll,
                       !followers.contains(where: { $0.isHook && $0.pr!.matches(pr) }) {
                        new.removeAll { ci.contains($0.kind) }
                        pr.events.removeAll { ci.contains($0.kind) && $0.at == t }
                    }
                    state.prs[snapshot.id] = pr
                    // A muted repository's new item starts muted; its events still go out (the App logs them "not shown: muted").
                    if isNew { RepoMute.apply(&state.prs[snapshot.id]!, muted: state.mutedRepos) }
                    events += new
                }
                for (id, pr) in state.prs where pr.isIssue && pr.accountID == account.id {
                    let watched = IssueWatch.matches(pr.repo, watchPatterns, excluded: s.excludedIssueRepos)
                    // Left the watch list and I am not part of it: it goes (not ignored, so watching again brings it back).
                    if pr.watched && !watched && pr.state == .open && stamps[id]?.inIssues != true { state.prs[id] = nil; continue }
                    state.prs[id]?.watched = watched
                }
                // Off the watch list, or Track Pull Requests is off: the pull requests I have no part in go. One its search still finds
                // stays, whatever its repository is called by now; another account's search says that for its own.
                let current = state
                state.prs = state.prs.filter { id, pr in
                    !pr.isListOnly || (s.trackPullRequests && (stamps[id]?.watchedRank != nil
                        || IssueWatch.matches(pr.repo, pullList, excluded: s.excludedIssueRepos)
                        || (pr.accountID != account.id && polled(pr.accountID, current))))
                }
                if s.trackPullRequests {
                    let dates = state.pullsSince?[account.id] ?? [:]
                    state.pullsSince = (state.pullsSince ?? [:]).merging([account.id: Dictionary(watchList.map { ($0, dates[$0] ?? t) },
                                                                                                uniquingKeysWith: { a, _ in a })]) { $1 }
                } else { state.pullsSince = nil }
                var all = state.watchedSince ?? [:]
                all[account.id] = trackIssues ? Dictionary(patterns.map { ($0, since[$0] ?? t) }, uniquingKeysWith: { a, _ in a }) : nil
                state.watchedSince = all
                StateStore.prune(&state, retentionDays: retention, now: t)
                state.lastPollAt[account.id] = t
                // Issues came after accounts were baselined: an account's first poll that tracks them is silent for issues.
                var issueAccounts = state.baselinedIssueAccounts ?? []
                let issueBaseline = trackIssues && issueAccounts.insert(account.id).inserted
                if !trackIssues {
                    issueAccounts.remove(account.id)
                    state.prs = state.prs.filter { !($0.value.isIssue && $0.value.accountID == account.id) }
                }
                state.baselinedIssueAccounts = issueAccounts
                if issueBaseline {
                    for (id, pr) in state.prs where pr.isIssue && pr.accountID == account.id { state.prs[id]?.lastReadAt = t }
                    events.removeAll { state.prs[$0.prID]?.isIssue == true }
                }
                guard state.baselinedAccounts.insert(account.id).inserted else { return false }
                for id in state.prs.keys where state.prs[id]?.accountID == account.id { state.prs[id]?.lastReadAt = t }
                return true
            }
            return await extras(AccountResult(status: client.warning ?? .ok, events: stats.baseline ? [] : events, stats: stats), account, token: token)
        } catch {
            stats.rateLimit = client.rateLimit
            return AccountResult(status: GitHubClient.status(for: error), events: [], stats: stats)
        }
    }

    /// Discussions, then who spoke last on issues in my own repositories. The pull requests and issues are stored by now: a
    /// failure here costs none of their events and no backoff, only a refused permission shows.
    private func extras(_ main: AccountResult, _ account: Account, token: String) async -> AccountResult {
        var result = main
        let client = GitHubClient(transport: transport, token: token), s = settings(), t = now()
        let logins = ownLogins.union([main.stats.login.lowercased()])
        if !s.trackDiscussions {
            DiscussionPoll.forget(account.id, store)
            discussionFailures[account.id] = nil
        } else if (discussionFailures[account.id]?.retryAt ?? .distantPast) <= t {
            let part = await DiscussionPoll(account: account, login: main.stats.login, logins: logins, client: client, store: store, settings: s, now: t).run()
            result.events += part.events
            (result.stats.discussions, result.stats.discussionsRefreshed) = (part.found, part.refreshed)
            var failed = false
            switch part.error ?? client.warning {
            case .missingPermission: if main.status == .ok { result.status = .missingPermission("Discussions") }
            case .ssoRequired: if main.status == .ok { result.status = .ssoRequired }
            case let error?:
                failed = part.error != nil
                Self.log.error("discussions: \(String(describing: error), privacy: .public)")
            case nil: break
            }
            // The first failure is tried again on the next poll, then less and less often. Not a refusal: it costs one search a
            // poll, and shows until it is fixed.
            let count = !failed ? 0 : (discussionFailures[account.id]?.count ?? 0) + 1
            discussionFailures[account.id] = count == 0 ? nil
                : (count, t.addingTimeInterval(count == 1 ? 0 : Self.backoff(failures: count - 1, interval: Double(s.pollIntervalMinutes * 60))))
        }
        store.applyLevels(s, logins: logins)
        // A failure is only a missed update: the next poll asks again.
        result.stats.lastWords = (try? await client.readLastWords(account.id, logins: logins, countBots: s.countBotIssues, store: store)) ?? 0
        result.stats.extraCost = client.cost
        result.stats.rateLimit = client.rateLimit ?? main.stats.rateLimit
        return result
    }
}
