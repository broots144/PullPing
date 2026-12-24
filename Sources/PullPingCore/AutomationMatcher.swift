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
        /// A waiting run whose session is open and idle: a new session asks it (`HandOff`), instead of resuming it.
        public var handOff: Peer?
        /// The other pull requests of its stack that this one run covers (`Stacks.release`).
        public var also: [Match] = []
        public init(automation: Automation, pr: TrackedPR, event: PREvent, handOff: Peer? = nil) {
            (self.automation, self.pr, self.event, self.handOff) = (automation, pr, event, handOff)
        }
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
        if a.usesLinkedSession && !a.startsNewWithoutLink && !sessions.contains(where: { $0.pr.matches(pr.repo, pr.number) }) { return false }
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
        // A failed run does not use up its event (a waiting run must still start); a manual id stays blocked: the same-second double-run guard.
        if mine.contains(where: { $0.eventID == eventID && ($0.ok || eventID.hasPrefix("manual:")) }) { return "Already ran for this event" }
        if mine.filter(\.ok).count >= a.maxRunsPerPR { return limitReason(a) }
        if !manual, mine.filter({ !$0.ok }).count >= failureCap { return "Failed \(failureCap) times on this pull request" }
        if !manual, let last = mine.map(\.at).max(), now.timeIntervalSince(last) < cooldown { return cooldownReason }
        return nil
    }

    static let cooldownReason = "Ran less than \(Int(cooldown / 60)) minutes ago"

    /// Why a run inside the cooldown is not kept for later, or nil. What I did there, from any of my accounts (`mine`: their
    /// logins), may be the run's own work, and would loop. A push or review request is covered by a run at the current head
    /// commit; anything else by a run that started after it.
    static func notHeld(_ a: Automation, pr: TrackedPR, event: PREvent, runs: [RunRecord], mine: Set<String>) -> String? {
        let aboutHead = [.newCommits, .reviewRequested, .readyForReview].contains(event.kind) && !pr.headOID.isEmpty
        if event.isOwn || (!aboutHead && mine.contains(event.actor.lowercased())) { return "your own change within \(Int(cooldown / 60)) minutes of a run" }
        if pr.state != .open && ![.merged, .closed].contains(event.kind) { return "the \(a.itemNoun) was closed or merged" }
        let covered = runs.contains { $0.automationID == a.id && $0.prID == pr.id && $0.ok && (aboutHead ? $0.head == pr.headOID : $0.at >= event.at) }
        return covered ? "a run already covered \(aboutHead ? "this commit" : "it")" : nil
    }

    static func limitReason(_ a: Automation) -> String { "Already ran \(a.maxRunsPerPR) \(a.maxRunsPerPR == 1 ? "time" : "times") on this pull request" }

    /// Runs per pull request aside (the limit notice's Run Anyway): every other reason of `blocked` still counts.
    public static func unlimited(_ a: Automation) -> Automation {
        var a = a
        a.maxRunsPerPR = .max
        return a
    }

    /// The dropped waiting or stack runs that only runs per pull request stopped, for the limit notice.
    public static func limited(_ dropped: [(WaitingRun, String)], prs: [String: TrackedPR], automations: [Automation]) -> [Match] {
        dropped.compactMap { w, why in
            guard let pr = prs[w.event.prID], let a = automations.first(where: { $0.id == w.automationID }), !a.isHook, why == limitReason(a) else { return nil }
            return Match(automation: a, pr: pr, event: w.event)
        }
    }

    /// The automation as saved now, if it may still run. Offers and automatic runs launch this, not the copy they captured,
    /// so turning a rule off, removing it or a hook expiring reaches a panel that is still open.
    public static func current(_ id: UUID, in automations: [Automation], now: Date) -> Automation? {
        automations.first { $0.id == id && $0.enabled && ($0.expiresAt ?? .distantFuture) > now }
    }

    /// One match per automation and pull request (its newest matching event). Auto matches past `budget` queue (`queued`,
    /// kept in `AutomationFile.queuedRuns`) and come back first on the next poll, re-checked like new ones; a queued run that no
    /// longer fits (rule off, already ran, pull request muted…) leaves the queue. Paused or automations off: the queue stays.
    /// An auto match inside the cooldown queues too (`QueuedRun.until`), one per automation and pull request with its newest
    /// event, and leaves the queue once the pull request closed or a run covers it (`skipped`, with why).
    /// Offers skip the cooldown (the user decides) but not the other caps. Background rules match only with `background`
    /// (Background Runs on), on pull requests and issues their action allows, a review rule once per head commit, a triage rule
    /// once per issue. `limited`: a rule's automatic runs that would have started but for its runs per pull request (a hook that
    /// used up its runs is removed instead).
    public static func plan(events: [PREvent], prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord],
                            settingsEnabled: Bool, paused: Bool, accounts: [Account], now: Date, sessions: [SessionLink] = [],
                            background: Bool = false, queue: [QueuedRun] = [], budget: Int = autoBudget, started: [Match] = [],
                            stacked: Set<String> = [])
                            -> (auto: [Match], offers: [Match], queued: [QueuedRun], limited: [Match], skipped: [(Match, String)]) {
        guard settingsEnabled, !paused else { return ([], [], queue, [], []) }
        let budget = max(1, budget)
        // `started`: waiting runs `resume` started this poll; their automation and pull request take no second run now.
        var auto: [Match] = [], offers: [Match] = [], queued: [QueuedRun] = [], limited: [Match] = [], counted = 0, claimed = Set(started.map { "\($0.automation.id)|\($0.pr.id)" })
        var skipped: [(Match, String)] = []
        let mine = Set(accounts.map { $0.login.lowercased() })
        // Queued runs first (in queue order), each for its own automation only, so an ask rule is never offered twice.
        let earlier: [(PREvent, [Automation], Date?)] = queue.map { q in (q.event, automations.filter { $0.id == q.automationID }, q.until) }
        let fresh: [(PREvent, [Automation], Date?)] = events.sorted(by: { $0.at > $1.at }).map { ($0, automations, nil) }
        for (event, candidates, until) in earlier + fresh {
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
                guard !claimed.contains("\(a.id)|\(pr.id)") else { continue }
                // A held stack run waits the cooldown out in `Stacks.release` instead of losing its push here.
                let manual = !isAuto || (stacked.contains(pr.id) && Stacks.holds(a, event))
                let match = Match(automation: a, pr: pr, event: event)
                // Only the cooldown stops it now; the runs per pull request count when it starts.
                let cooling = blocked(unlimited(a), prID: pr.id, eventID: event.id, runs: runs, now: now, manual: manual) == cooldownReason
                if until != nil || cooling, let why = notHeld(a, pr: pr, event: event, runs: runs, mine: mine) {
                    skipped.append((match, why))
                    continue
                }
                if cooling {
                    let last = runs.filter { $0.automationID == a.id && $0.prID == pr.id }.map(\.at).max() ?? now
                    let run = QueuedRun(automationID: a.id, event: event, until: last.addingTimeInterval(cooldown))
                    if let i = queued.firstIndex(where: { $0.automationID == a.id && $0.event.prID == pr.id }) {
                        if event.at > queued[i].event.at { queued[i] = run }
                    } else { queued.append(run) }
                    continue
                }
                if blocked(a, prID: pr.id, eventID: event.id, runs: runs, now: now, manual: manual) != nil {
                    if isAuto, !a.isHook, blocked(unlimited(a), prID: pr.id, eventID: event.id, runs: runs, now: now, manual: manual) == nil {
                        claimed.insert("\(a.id)|\(pr.id)")
                        limited.append(match)
                    }
                    continue
                }
                claimed.insert("\(a.id)|\(pr.id)")
                // A stack's runs become one later (`Stacks`), so they take nothing from the budget here.
                if !isAuto { offers.append(match) } else if stacked.contains(pr.id) && Stacks.holds(a, event) { auto.append(match) }
                else if counted < budget { auto.append(match); counted += 1 } else {
                    queued.append(QueuedRun(automationID: a.id, event: event, until: until))
                }
            }
        }
        return (auto, offers, queued, limited, skipped)
    }

    /// How long an automatic run waits for its session to be free (`WaitingRun`) before it is dropped.
    public static let waitLimit: TimeInterval = 24 * 3600

    /// Waiting runs (an automatic run that became an offer because its session was busy): `start` the ones whose session is free
    /// now — closed, or open and idle (`Match.handOff`) — re-checked like a new match; `keep` the rest with why; `dropped` with
    /// why: too old, the rule may no longer run there, it already ran on the pull request after the offer (the user clicked it,
    /// or a later event ran it), or a run starting now on the same pull request and session covers it. One start per session: the
    /// others take their turn. One waiting run per automation and pull request. Paused or automations off: all wait.
    public static func resume(waiting: [WaitingRun], session: (WaitingRun) -> String, state: (String) -> SessionState,
                              prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord], settingsEnabled: Bool, paused: Bool,
                              accounts: [Account], now: Date, sessions: [SessionLink] = [])
                              -> (start: [Match], keep: [WaitingRun], dropped: [(WaitingRun, String)]) {
        guard settingsEnabled, !paused else { return ([], waiting, []) }
        var start: [Match] = [], keep: [WaitingRun] = [], dropped: [(WaitingRun, String)] = []
        var taken = Set<String>(), covered = Set<String>()  // session ids, and "session|pull request", that start now
        for var w in waiting {
            guard now.timeIntervalSince(w.since) < waitLimit else { dropped.append((w, "its session was not free for a day")); continue }
            guard let pr = prs[w.event.prID], let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled,
                  !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now,
                  let a = current(w.automationID, in: automations, now: now) else {
                dropped.append((w, "no longer matches or may not run (rule off, pull request muted or gone)")); continue
            }
            guard matches(a, pr: pr, event: w.event, me: account.login, sessions: sessions) else {
                let unlinked = a.usesLinkedSession && !sessions.contains { $0.pr.matches(pr.repo, pr.number) }
                dropped.append((w, unlinked ? "the pull request has no linked session any more" : "the rule no longer matches it")); continue
            }
            let mine = runs.filter { $0.automationID == a.id && $0.prID == pr.id }
            if mine.contains(where: { $0.ok && $0.at >= w.since }) { dropped.append((w, "it ran on this pull request since")); continue }
            if let why = blocked(a, prID: pr.id, eventID: w.event.id, runs: runs, now: now, manual: true) { dropped.append((w, why)); continue }
            if mine.filter({ !$0.ok }).count >= failureCap { dropped.append((w, "failed \(failureCap) times on this pull request")); continue }
            if mine.map(\.at).max().map({ now.timeIntervalSince($0) < cooldown }) == true { w.why = WaitReason.cooldown.rawValue; keep.append(w); continue }
            // Its link was removed: a new session starts, whatever the old one does.
            if a.startsNewWithoutLink && !sessions.contains(where: { $0.pr.matches(pr.repo, pr.number) }) {
                start.append(Match(automation: a, pr: pr, event: w.event))
                continue
            }
            let id = session(w)
            let handOff: Peer?
            switch state(id) {
            case .busy(let why): w.why = why.rawValue; keep.append(w); continue
            case .closed: handOff = nil
            case .open(let peer): handOff = peer
            }
            guard taken.insert(id).inserted else { w.why = WaitReason.turn.rawValue; keep.append(w); continue }
            covered.insert("\(id)|\(pr.id)")
            start.append(Match(automation: a, pr: pr, event: w.event, handOff: handOff))
        }
        for w in keep where covered.contains("\(session(w))|\(w.event.prID)") { dropped.append((w, "a run starting now on this pull request covers it")) }
        keep.removeAll { covered.contains("\(session($0))|\($0.event.prID)") }
        return (start, keep, dropped)
    }
}

/// An automatic run that became an offer because its session was busy in Ghostex (`Store.handle`), saved in
/// `AutomationFile.waitingRuns`: it starts once, on the first poll that finds that session free (`AutomationMatcher.resume`).
public struct WaitingRun: Codable, Sendable, Equatable {
    public var automationID: UUID
    public var event: PREvent
    public var sessionID: String
    public var since: Date
    /// `WaitReason` of the last look; nil in a file from before it was saved.
    public var why: String?
    public init(automationID: UUID, event: PREvent, sessionID: String, since: Date, why: String? = nil) {
        (self.automationID, self.event, self.sessionID, self.since, self.why) = (automationID, event, sessionID, since, why)
    }

    public var reason: WaitReason { why.flatMap(WaitReason.init) ?? .unknown }

    /// Adds `run`, replacing an older one for the same automation and pull request (the newest event waits).
    public static func adding(_ run: WaitingRun, to list: [WaitingRun]) -> [WaitingRun] {
        list.filter { !($0.automationID == run.automationID && $0.event.prID == run.event.prID) } + [run]
    }
}

/// An automatic run held back by the per-poll budget or the cooldown (`AutomationMatcher.plan`), saved in `AutomationFile.queuedRuns`.
public struct QueuedRun: Codable, Sendable, Equatable {
    public var automationID: UUID
    public var event: PREvent
    /// When the cooldown that held it ends; nil = only ever over the budget.
    public var until: Date?
    public init(automationID: UUID, event: PREvent, until: Date? = nil) { (self.automationID, self.event, self.until) = (automationID, event, until) }
}
