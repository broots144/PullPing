import Foundation

/// Which automations a poll's events start (auto) or offer (ask), and the ledger caps against loops. Pure.
public enum AutomationMatcher {
    /// Default auto launches per poll report (setting `autoRunsPerPoll`); further auto matches queue for a later poll.
    public static let autoBudget = 3
    /// My own events that may still trigger (when they happened after tracking began): "when I merge it, …".
    static let ownKinds: Set<EventKind> = [.merged, .closed, .reopened, .readyForReview, .convertedToDraft]

    public struct Match: Sendable, Equatable {
        public var automation: Automation
        public var pr: TrackedPR
        public var event: PREvent
        /// The other pull requests of its stack that this one run covers (`Stacks.release`).
        public var also: [Match] = []
        public init(automation: Automation, pr: TrackedPR, event: PREvent) {
            (self.automation, self.pr, self.event) = (automation, pr, event)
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

    /// Hooks: their pull request (repo + number). Rules: the kind of item (`Automation.covers`), scope and repositories: any plain pattern (none = every repository) and
    /// no `!pattern` (`!owner/*` leaves those out). Kinds and actors aside. A linked-session automation fits only pull requests
    /// with a link in `sessions`.
    static func fits(_ a: Automation, _ pr: TrackedPR, sessions: [SessionLink] = []) -> Bool {
        if a.usesLinkedSession && !a.startsNewWithoutLink && !sessions.contains(where: { $0.pr.matches(pr) }) { return false }
        if let ref = a.pr { return ref.matches(pr) }
        guard a.covers(pr) else { return false }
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

    /// `myReview`: a trigger condition only, so the Run menu (`applicable`) still lists the rule. The same goes for a pull request that
    /// is tracked only because of the watch list (`isListOnly`): an event there starts or offers only a hook of its own, and a rule
    /// that says so (`Automation.startsOn`).
    public static func matches(_ a: Automation, pr: TrackedPR, event: PREvent, me: String, sessions: [SessionLink] = []) -> Bool {
        a.enabled && a.kinds.contains(event.kind) && a.startsOn(pr) && fits(a, pr, sessions: sessions) && eligible(event, pr: pr, me: me)
            && (a.actors.isEmpty || a.actors.contains { $0.lowercased() == event.actor.lowercased() })
            && (a.myReview?.takes(event, pr: pr) ?? true)
    }

    /// Why this run may not start, or nil. `manual` (Run menu, Run button, Try) skips the cooldown and the failure cap, never the duplicate check.
    public static func blocked(_ a: Automation, prID: String, eventID: String, runs: [RunRecord], now: Date, manual: Bool = false, head: String = "") -> String? {
        let mine = runs.filter { $0.automationID == a.id && $0.prID == prID }
        // A failed run does not use up its event (a waiting run must still start); a manual id stays blocked: the same-second double-run guard.
        if mine.contains(where: { $0.eventID == eventID && ($0.ok || eventID.hasPrefix("manual:")) }) { return "Already ran for this event" }
        if mine.filter(\.ok).count >= a.limit(.maxRunsPerPR) { return limitReason(a) }
        if !manual, exhausted(mine, of: a, head: head) { return failureReason(a) }
        if !manual, let last = mine.map(\.at).max(), now.timeIntervalSince(last) < a.seconds(.minutesBetweenRuns) { return cooldownReason(a) }
        return nil
    }

    static func failureReason(_ a: Automation) -> String {
        "Failed \(times(a.limit(.failedStarts))) on this \(a.itemNoun) (\(Limit.failedStarts.title()): \(a.source(.failedStarts)))"
    }

    /// The failed starts `a` may have (`Limit.failedStarts`) among its runs on a pull request (`mine`), the last one at this head commit. A later commit
    /// starts a fresh set: the cause is often gone by then (the app was not running, the account was paused).
    static func exhausted(_ mine: [RunRecord], of a: Automation, head: String) -> Bool {
        let cap = a.limit(.failedStarts)
        var count = 0, last = ""
        for run in mine where !run.ok && run.status?.isActive != true {
            if count >= cap, run.head ?? "" != last { count = 0 }
            (count, last) = (count + 1, run.head ?? "")
        }
        return count >= cap && last == head
    }

    static func cooldownReason(_ a: Automation) -> String { "Ran less than \(gap(a)) ago" }
    static func gap(_ a: Automation) -> String { Limit.minutesBetweenRuns.words(a.limit(.minutesBetweenRuns)) }

    /// Why a run inside the cooldown is not kept for later, or nil. What I did there, from any of my accounts (`mine`: their
    /// logins), may be the run's own work, and would loop. A push or review request is covered by a run at the current head
    /// commit; anything else by a run that started after it.
    static func notHeld(_ a: Automation, pr: TrackedPR, event: PREvent, runs: [RunRecord], mine: Set<String>) -> String? {
        let aboutHead = [.newCommits, .reviewRequested, .readyForReview].contains(event.kind) && !pr.headOID.isEmpty
        if event.isOwn || (!aboutHead && mine.contains(event.actor.lowercased())) { return "your own change within \(gap(a)) of a run" }
        if pr.state != .open && ![.merged, .closed].contains(event.kind) { return "the \(a.itemNoun) was closed or merged" }
        let covered = runs.contains { $0.automationID == a.id && $0.prID == pr.id && $0.ok && (aboutHead ? $0.head == pr.headOID : $0.at >= event.at) }
        return covered ? "a run already covered \(aboutHead ? "this commit" : "it")" : nil
    }

    static func limitReason(_ a: Automation) -> String {
        "Already ran \(times(a.limit(.maxRunsPerPR))) on this \(a.itemNoun) (\(Limit.maxRunsPerPR.title(a.itemNoun)): \(a.source(.maxRunsPerPR)))"
    }

    private static func times(_ n: Int) -> String { "\(n) \(n == 1 ? "time" : "times")" }

    /// Runs per pull request aside (the limit notice's Run Anyway): every other reason of `blocked` still counts.
    public static func unlimited(_ a: Automation) -> Automation {
        var a = a
        a.maxRunsPerPR = Limit.none
        return a
    }

    /// The dropped waiting or stack runs that only runs per pull request stopped, for the limit notice.
    public static func limited(_ dropped: [(WaitingRun, String)], prs: [String: TrackedPR], automations: [Automation]) -> [Match] {
        dropped.compactMap { w, why in
            guard let pr = prs[w.event.prID], let a = automations.first(where: { $0.id == w.automationID }), !a.isHook, why == limitReason(a) else { return nil }
            return Match(automation: a, pr: pr, event: w.event)
        }
    }

    /// The dropped waiting or stack runs that the failed starts stopped, for their notice.
    public static func failed(_ dropped: [(WaitingRun, String)], prs: [String: TrackedPR], automations: [Automation]) -> [Match] {
        dropped.compactMap { w, why in
            guard let pr = prs[w.event.prID], let a = automations.first(where: { $0.id == w.automationID }), why == failureReason(a) else { return nil }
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
    /// event, and leaves the queue once the pull request closed or a run covers it (`skipped`, with why). The cooldown does not
    /// hold a match whose session is working right now (`working`, by session id): that starts no new turn.
    /// So does a push during the first review (`FirstReview`), one per pull request. A stack's pushes wait for all of its first
    /// reviews, to stay one run. `headsUp`: events a re-review rule lists that arrived during a first review, for its session.
    /// Offers skip the cooldown (the user decides) but not the other caps. Background rules match only with `background`
    /// (Background Runs on), on pull requests and issues their action allows, a review rule once per head commit, a triage rule
    /// once per issue. `limited`: a rule's automatic runs that would have started but for its runs per pull request (a hook that
    /// used up its runs is removed instead). `failed`: the ones stopped by their failed starts.
    /// A rule with a delay (`RuleDelay`) queues its automatic runs until it is over; `refreshed`: the accounts this check read.
    public static func plan(events: [PREvent], prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord],
                            settingsEnabled: Bool, paused: Bool, accounts: [Account], now: Date, sessions: [SessionLink] = [],
                            background: Bool = false, queue: [QueuedRun] = [], budget: Int = autoBudget, started: [Match] = [],
                            stacked: Set<String> = [], working: (String) -> Bool = { _ in false }, refreshed: (UUID) -> Bool = { _ in true })
                            -> (auto: [Match], offers: [Match], queued: [QueuedRun], limited: [Match], skipped: [(Match, String)], failed: [Match],
                                headsUp: [Match]) {
        guard settingsEnabled, !paused else { return ([], [], queue, [], [], [], []) }
        let budget = max(1, budget)
        // `started`: waiting runs `resume` started this poll; their automation and pull request take no second run now.
        var auto: [Match] = [], offers: [Match] = [], queued: [QueuedRun] = [], limited: [Match] = [], counted = 0, claimed = Set(started.map { "\($0.automation.id)|\($0.pr.id)" })
        var skipped: [(Match, String)] = [], failed: [Match] = [], headsUp: [Match] = []
        let mine = Set(accounts.map { $0.login.lowercased() })
        func live(_ prID: String) -> (pr: TrackedPR, account: Account)? {
            guard let pr = prs[prID], let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled,
                  !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now else { return nil }
            return (pr, account)
        }
        /// The push that dismissed my approval is not for the rule about approved pull requests when a new first review runs since
        /// (it waits for that, like any push during a first review), or when a rule for pull requests without my review takes it.
        func reviewing(_ a: Automation, _ pr: TrackedPR, _ event: PREvent) -> Bool {
            guard a.myReview?.dismissedByPush(event, pr: pr) == true else { return false }
            return FirstReview.run(on: pr, automations: automations, runs: runs, now: now) != nil || automations.contains {
                $0.mode == .auto && $0.myReview == .notReviewed && Stacks.reviews($0)
                    && matches($0, pr: pr, event: event, me: accounts.first { $0.id == pr.accountID }?.login ?? "", sessions: sessions)
            }
        }
        // Queued runs first (in queue order), each for its own automation only, so an ask rule is never offered twice.
        let delayed = RuleDelay.sort(queue.filter { $0.delay != nil }, events: events, prs: prs, automations: automations, runs: runs,
                                     accounts: accounts, sessions: sessions, now: now, refreshed: refreshed)
        queued = delayed.waiting
        skipped = delayed.dropped
        claimed.formUnion(delayed.dropped.map { "\($0.0.automation.id)|\($0.0.pr.id)" })  // this check's events were part of it
        var earlier: [(PREvent, [Automation], Date?, QueuedRun.Delay?)] = (queue.filter { $0.firstReview == nil && $0.delay == nil } + delayed.due)
            .map { q in (q.event, automations.filter { $0.id == q.automationID }, q.until, q.delay) }
        var ends: [(QueuedRun, TrackedPR, FirstReview.End)] = []
        for q in queue where q.firstReview != nil {
            guard let (pr, account) = live(q.event.prID) else { continue }
            ends.append((q, pr, FirstReview.end(q, pr: pr, automations: automations, runs: runs, now: now, me: account.login, sessions: sessions)))
        }
        let stacks = ends.isEmpty ? [:] : Stacks.keys(prs)
        let unfinished = Set(ends.compactMap { _, pr, end in if case .wait = end { stacks[pr.id] } else { nil } })
        for (q, pr, end) in ends {
            switch end {
            case .wait(let q): queued.append(q)
            case .drop(let why):
                if let a = automations.first(where: { $0.id == q.automationID }) { skipped.append((Match(automation: a, pr: pr, event: q.event), why)) }
            case .run(let event, let a):
                if let key = stacks[pr.id], unfinished.contains(key) { queued.append(q) } else { earlier.append((event, [a], nil, nil)) }
            }
        }
        let fresh: [(PREvent, [Automation], Date?, QueuedRun.Delay?)] = events.sorted(by: { $0.at > $1.at }).map { ($0, automations, nil, nil) }
        for (event, candidates, until, waited) in earlier + fresh {
            guard let (pr, account) = live(event.prID) else { continue }
            for a in candidates where matches(a, pr: pr, event: event, me: account.login, sessions: sessions) && (a.expiresAt ?? .distantFuture) > now && !reviewing(a, pr, event) {
                if let action = a.backgroundAction {
                    let done = action != .summarize && BackgroundQueue.handled(action, prID: pr.id, head: pr.headOID, runs: runs)
                    if let why = !background ? "Background Runs are off" : BackgroundQueue.eligible(action, pr: pr) ?? (done ? "already done in the background" : nil) {
                        if a.mode == .auto { skipped.append((Match(automation: a, pr: pr, event: event), why)) }
                        continue
                    }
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
                let cooling = blocked(unlimited(a), prID: pr.id, eventID: event.id, runs: runs, now: now, manual: manual, head: pr.headOID) == cooldownReason(a)
                if until != nil || cooling, let why = notHeld(a, pr: pr, event: event, runs: runs, mine: mine) {
                    skipped.append((match, why))
                    continue
                }
                var delay = waited
                if isAuto, waited == nil, a.delay > 0,
                   [nil, cooldownReason(a)].contains(blocked(a, prID: pr.id, eventID: event.id, runs: runs, now: now, head: pr.headOID)) {
                    // The clock starts at the first of this check's events.
                    let first = events.filter { $0.prID == pr.id && matches(a, pr: pr, event: $0, me: account.login, sessions: sessions) }.map(\.at).min()
                    let new = QueuedRun.Delay(since: min(now, event.at, first ?? now), rule: a.name, item: pr.ref)
                    if RuleDelay.join(event, a, new, in: &queued) { continue }
                    if new.since.addingTimeInterval(a.delay) > now {
                        queued.append(QueuedRun(automationID: a.id, event: event, until: until, delay: new))
                        continue
                    }
                    delay = new
                }
                let session = a.usesLinkedSession ? sessions.first { $0.pr.matches(pr) }?.sessionID : a.sessionID
                let atOnce = cooling && session.map(working) == true
                if cooling && !atOnce {
                    let last = runs.filter { $0.automationID == a.id && $0.prID == pr.id }.map(\.at).max() ?? now
                    let run = QueuedRun(automationID: a.id, event: event, until: last.addingTimeInterval(a.seconds(.minutesBetweenRuns)), delay: delay)
                    if let i = queued.firstIndex(where: { $0.automationID == a.id && $0.event.prID == pr.id && $0.firstReview == nil }) {
                        if event.at > queued[i].event.at { queued[i] = run }
                    } else { queued.append(run) }
                    continue
                }
                let skips = manual || atOnce
                if let why = blocked(a, prID: pr.id, eventID: event.id, runs: runs, now: now, manual: skips, head: pr.headOID) {
                    if isAuto, !a.isHook, blocked(unlimited(a), prID: pr.id, eventID: event.id, runs: runs, now: now, manual: skips, head: pr.headOID) == nil {
                        claimed.insert("\(a.id)|\(pr.id)")
                        limited.append(match)
                    } else if why == failureReason(a) {
                        claimed.insert("\(a.id)|\(pr.id)")
                        failed.append(match)
                    }
                    continue
                }
                claimed.insert("\(a.id)|\(pr.id)")
                // A stack's runs become one later (`Stacks`), so they take nothing from the budget here.
                if !isAuto { offers.append(match) } else if stacked.contains(pr.id) && Stacks.holds(a, event) { auto.append(match) }
                else if counted < budget { auto.append(match); counted += 1 } else {
                    queued.append(QueuedRun(automationID: a.id, event: event, until: until, delay: delay))
                }
            }
        }
        // A rule for the linked session fits nothing without a link: say so.
        for (event, _, _, _) in fresh {
            guard let (pr, account) = live(event.prID), !sessions.contains(where: { $0.pr.matches(pr) }) else { continue }
            for a in automations where a.mode == .auto && a.usesLinkedSession && !a.startsNewWithoutLink && (a.expiresAt ?? .distantFuture) > now {
                var any = a
                any.sessionID = nil
                if matches(any, pr: pr, event: event, me: account.login) { skipped.append((Match(automation: a, pr: pr, event: event), "no session is linked to it")) }
            }
        }
        for (event, _, _, _) in fresh {
            let push = event.kind == .newCommits
            guard let (pr, account) = live(event.prID), let first = FirstReview.run(on: pr, automations: automations, runs: runs, now: now),
                  !push || first.head != pr.headOID, !claimed.contains("\(first.automationID)|\(pr.id)"),
                  let rule = automations.first(where: { $0.id == first.automationID }),
                  case let again = FirstReview.reReviews(automations, pr: pr, push: event, me: account.login, sessions: sessions), !again.isEmpty,
                  // A rule that takes it anyway (any push, this comment) has it already.
                  !automations.contains(where: { $0.mode == .auto && (!push || Stacks.reviews($0)) && !reviewing($0, pr, event) && matches($0, pr: pr, event: event, me: account.login, sessions: sessions) })
            else { continue }
            let match = Match(automation: rule, pr: pr, event: event)
            if let why = FirstReview.unfit(pr) {
                if push { skipped.append((match, why)) }
                continue
            }
            // A rule that waits tells no session either.
            if again.contains(where: { $0.delay == 0 }) { headsUp.append(match) }
            guard push else { continue }
            if let i = queued.firstIndex(where: { $0.event.prID == pr.id && $0.firstReview != nil }) {
                if event.at > queued[i].event.at { queued[i].event = event }
            } else { queued.append(QueuedRun(automationID: rule.id, event: event, firstReview: first.at)) }
        }
        // The first review's 30 minutes start over with each heads-up.
        for i in queued.indices where queued[i].firstReview != nil && headsUp.contains(where: { $0.pr.id == queued[i].event.prID }) { queued[i].headsUp = now }
        return (auto, offers, queued, limited, skipped, failed, headsUp)
    }

    /// Why a held run (`WaitingRun`) waited too long for its session to be free, or nil. Its rule is gone: the built-in time.
    static func overdue(_ w: WaitingRun, _ automations: [Automation], now: Date) -> String? {
        let a = automations.first { $0.id == w.automationID } ?? Automation(name: "", kinds: [], workingDirectory: "")
        return now.timeIntervalSince(w.since) < a.longestWait ? nil : "its session was not free for \(a.longestWaitWords)"
    }

    /// Waiting runs (an automatic run held for its session, or from an older version): `start` them, re-checked like a new match;
    /// `keep` the ones in their cooldown; `dropped` with why: too old, the rule may no longer run there, or it already ran on the
    /// pull request since. One waiting run per automation and pull request. Paused or automations off: all wait.
    public static func resume(waiting: [WaitingRun], prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord],
                              settingsEnabled: Bool, paused: Bool, accounts: [Account], now: Date, sessions: [SessionLink] = [])
                              -> (start: [Match], keep: [WaitingRun], dropped: [(WaitingRun, String)]) {
        guard settingsEnabled, !paused else { return ([], waiting, []) }
        var start: [Match] = [], keep: [WaitingRun] = [], dropped: [(WaitingRun, String)] = []
        for var w in waiting {
            if let why = overdue(w, automations, now: now) { dropped.append((w, why)); continue }
            guard let pr = prs[w.event.prID], let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled,
                  !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now,
                  let a = current(w.automationID, in: automations, now: now) else {
                dropped.append((w, "no longer matches or may not run (rule off, pull request muted or gone)")); continue
            }
            guard matches(a, pr: pr, event: w.event, me: account.login, sessions: sessions) else {
                let unlinked = a.usesLinkedSession && !sessions.contains { $0.pr.matches(pr) }
                dropped.append((w, unlinked ? "the pull request has no linked session any more" : "the rule no longer matches it")); continue
            }
            let mine = runs.filter { $0.automationID == a.id && $0.prID == pr.id }
            if mine.contains(where: { $0.ok && $0.at >= w.since }) { dropped.append((w, "it ran on this pull request since")); continue }
            if let why = blocked(a, prID: pr.id, eventID: w.event.id, runs: runs, now: now, manual: true) { dropped.append((w, why)); continue }
            if exhausted(mine, of: a, head: pr.headOID) { dropped.append((w, failureReason(a))); continue }
            if mine.map(\.at).max().map({ now.timeIntervalSince($0) < a.seconds(.minutesBetweenRuns) }) == true { w.why = WaitReason.cooldown.rawValue; keep.append(w); continue }
            start.append(Match(automation: a, pr: pr, event: w.event))
        }
        return (start, keep, dropped)
    }
}

/// Why an automatic run has not started yet (`WaitingRun.why`).
public enum WaitReason: String, Sendable, CaseIterable {
    case cooldown, stack, unknown

    public var words: String {
        switch self {
        case .cooldown: "it ran on this pull request a short time ago"
        case .stack: "waiting for the pushes to its stack to go quiet"
        case .unknown: "it starts at the next check"
        }
    }
}

/// An automatic run held for its linked session, saved in `AutomationFile.waitingRuns`: it starts once (`AutomationMatcher.resume`).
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

/// An automatic run held back by the per-poll budget, the cooldown, a first review or its rule's delay (`AutomationMatcher.plan`), saved in `AutomationFile.queuedRuns`.
public struct QueuedRun: Codable, Sendable, Equatable {
    public var automationID: UUID
    public var event: PREvent
    /// When the cooldown that held it ends; nil = only ever over the budget.
    public var until: Date?
    /// When the first review this push waits for started (`FirstReview`; `automationID` is that review's rule); nil = no such wait.
    public var firstReview: Date?
    /// The last event of this pull request told to that review's session as a heads-up.
    public var headsUp: Date?
    /// Its rule waits before starting (`RuleDelay`); nil = no such wait.
    public var delay: Delay?
    public init(automationID: UUID, event: PREvent, until: Date? = nil, firstReview: Date? = nil, delay: Delay? = nil) {
        (self.automationID, self.event, self.until, self.firstReview, self.delay) = (automationID, event, until, firstReview, delay)
    }
}
