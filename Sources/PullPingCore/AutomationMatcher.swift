import Foundation

/// Which automations a poll's events start (auto) or offer (ask), and the ledger caps against loops. Pure.
public enum AutomationMatcher {
    /// No second auto run for the same automation and pull request within this.
    public static let cooldown: TimeInterval = 10 * 60
    /// Default auto launches per poll report (setting `autoRunsPerPoll`); further auto matches queue for a later poll.
    public static let autoBudget = 3
    /// Failed launches per automation and pull request after which it no longer starts there on its own (Run still works).
    public static let failureCap = 3
    /// My own events that may still trigger (when they happened after tracking began): "when I merge it, …".
    static let ownKinds: Set<EventKind> = [.merged, .closed, .reopened, .readyForReview, .convertedToDraft]

    public struct Match: Sendable, Equatable {
        public var automation: Automation
        public var pr: TrackedPR
        public var event: PREvent
    }

    /// Own events (mine, or a new pull request's seeded history) never trigger, except `ownKinds` by me after tracking began.
    public static func eligible(_ event: PREvent, pr: TrackedPR, me: String) -> Bool {
        guard event.isOwn else { return true }
        return ownKinds.contains(event.kind) && event.actor.lowercased() == me.lowercased() && event.at >= pr.firstTrackedAt
    }

    /// "owner/name" exactly or "owner/*", case-insensitive.
    public static func repoMatches(_ pattern: String, _ repo: String) -> Bool {
        let pattern = pattern.trimmingCharacters(in: .whitespaces).lowercased(), repo = repo.lowercased()
        return pattern.hasSuffix("/*") ? repo.hasPrefix(pattern.dropLast()) : pattern == repo
    }

    /// Hooks: their pull request (repo + number). Rules: scope and repositories: any plain pattern (none = every repository) and
    /// no `!pattern` (`!owner/*` leaves those out). Kinds and actors aside. A linked-session automation fits only pull requests
    /// with a link in `sessions`.
    static func fits(_ a: Automation, _ pr: TrackedPR, sessions: [SessionLink] = []) -> Bool {
        if a.usesLinkedSession && !sessions.contains(where: { $0.pr.matches(pr.repo, pr.number) }) { return false }
        if let ref = a.pr { return ref.repo.lowercased() == pr.repo.lowercased() && ref.number == pr.number }
        let mine = pr.roles.contains(.author)
        guard a.scope == .any || (a.scope == .mine) == mine else { return false }
        let (excluded, included) = (a.repos.filter { $0.hasPrefix("!") }, a.repos.filter { !$0.hasPrefix("!") })
        if excluded.contains(where: { repoMatches(String($0.dropFirst()), pr.repo) }) { return false }
        return included.isEmpty || included.contains { repoMatches($0, pr.repo) }
    }

    /// The pull request's Run Automation menu: enabled rules that fit it plus its hooks.
    public static func applicable(_ automations: [Automation], pr: TrackedPR, sessions: [SessionLink] = []) -> [Automation] {
        automations.filter { $0.enabled && fits($0, pr, sessions: sessions) }
    }

    /// `myReview`: a trigger condition only, so the Run menu (`applicable`) still lists the rule.
    public static func matches(_ a: Automation, pr: TrackedPR, event: PREvent, me: String, sessions: [SessionLink] = []) -> Bool {
        a.enabled && a.kinds.contains(event.kind) && fits(a, pr, sessions: sessions) && eligible(event, pr: pr, me: me)
            && (a.actors.isEmpty || a.actors.contains { $0.lowercased() == event.actor.lowercased() })
            && (a.myReview?.holds(pr.myReview?.state) ?? true)
    }

    /// Why this run may not start, or nil. `manual` (Run menu, Run button, Try) skips the cooldown and the failure cap, never the duplicate check.
    public static func blocked(_ a: Automation, prID: String, eventID: String, runs: [RunRecord], now: Date, manual: Bool = false) -> String? {
        let mine = runs.filter { $0.automationID == a.id && $0.prID == prID }
        if mine.contains(where: { $0.eventID == eventID }) { return "Already ran for this event" }
        if mine.filter(\.ok).count >= a.maxRunsPerPR { return "Already ran \(a.maxRunsPerPR) \(a.maxRunsPerPR == 1 ? "time" : "times") on this pull request" }
        if !manual, mine.filter({ !$0.ok }).count >= failureCap { return "Failed \(failureCap) times on this pull request" }
        if !manual, let last = mine.map(\.at).max(), now.timeIntervalSince(last) < cooldown { return "Ran less than \(Int(cooldown / 60)) minutes ago" }
        return nil
    }

    /// The automation as saved now, if it may still run. Offers and automatic runs launch this, not the copy they captured,
    /// so turning a rule off, removing it or a hook expiring reaches a panel that is still open.
    public static func current(_ id: UUID, in automations: [Automation], now: Date) -> Automation? {
        automations.first { $0.id == id && $0.enabled && ($0.expiresAt ?? .distantFuture) > now }
    }

    /// One match per automation and pull request (its newest matching event). Auto matches past `budget` queue (`queued`,
    /// kept in `AutomationFile.queuedRuns`) and come back first on the next poll, re-checked like new ones; a queued run that no
    /// longer fits (rule off, already ran, pull request muted…) leaves the queue. Paused or automations off: the queue stays.
    /// Offers skip the cooldown (the user decides) but not the other caps. Background rules match only with `background`
    /// (Background Runs on), on pull requests and issues their action allows, a review rule once per head commit, a triage rule
    /// once per issue.
    public static func plan(events: [PREvent], prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord],
                            settingsEnabled: Bool, paused: Bool, accounts: [Account], now: Date, sessions: [SessionLink] = [],
                            background: Bool = false, queue: [QueuedRun] = [], budget: Int = autoBudget)
                            -> (auto: [Match], offers: [Match], queued: [QueuedRun]) {
        guard settingsEnabled, !paused else { return ([], [], queue) }
        let budget = max(1, budget)
        var auto: [Match] = [], offers: [Match] = [], queued: [QueuedRun] = [], claimed = Set<String>()
        // Queued runs first (in queue order), each for its own automation only, so an ask rule is never offered twice.
        let earlier = queue.map { q in (q.event, automations.filter { $0.id == q.automationID }) }
        let fresh = events.sorted(by: { $0.at > $1.at }).map { ($0, automations) }
        for (event, candidates) in earlier + fresh {
            guard let pr = prs[event.prID], let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled,
                  !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now else { continue }
            for a in candidates where matches(a, pr: pr, event: event, me: account.login, sessions: sessions) && (a.expiresAt ?? .distantFuture) > now {
                if let action = a.backgroundAction {
                    guard background, BackgroundQueue.eligible(action, pr: pr) == nil,
                          !(action != .summarize && BackgroundQueue.handled(action, prID: pr.id, head: pr.headOID, runs: runs)) else { continue }
                }
                // New commits on my pull request after this automation started an agent here may be that agent's push (the head
                // commit's author can't tell: an unlinked git identity, a cherry-pick): offer it, never start it on its own. On
                // others' pull requests an agent of mine reviews and never pushes.
                let agentPush = event.kind == .newCommits && pr.roles.contains(.author) && runs.contains { $0.automationID == a.id && $0.prID == pr.id && $0.ok }
                let isAuto = a.mode == .auto && !agentPush
                guard !claimed.contains("\(a.id)|\(pr.id)"),
                      blocked(a, prID: pr.id, eventID: event.id, runs: runs, now: now, manual: !isAuto) == nil else { continue }
                claimed.insert("\(a.id)|\(pr.id)")
                let match = Match(automation: a, pr: pr, event: event)
                if !isAuto { offers.append(match) } else if auto.count < budget { auto.append(match) } else {
                    queued.append(QueuedRun(automationID: a.id, event: event))
                }
            }
        }
        return (auto, offers, queued)
    }
}

/// An automatic run held back by the per-poll budget (`AutomationMatcher.plan`), saved in `AutomationFile.queuedRuns`.
public struct QueuedRun: Codable, Sendable, Equatable {
    public var automationID: UUID
    public var event: PREvent
    public init(automationID: UUID, event: PREvent) { (self.automationID, self.event) = (automationID, event) }
}
