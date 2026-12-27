import Foundation

extension QueuedRun {
    /// A rule's "Wait before starting" (`Automation.delayMinutes`) on this run. It stays when the run, once due, waits for something
    /// else (the cooldown, the per-poll budget), so the same events never wait a second time.
    public struct Delay: Codable, Sendable, Equatable {
        /// What Run Now and Cancel take: whoever removes it from the file has the run.
        public var id = UUID()
        /// The first matching event; later ones do not move it.
        public var since: Date
        /// For the Activity line and `pullping runs --waiting` once the rule or the item is gone.
        public var rule: String
        public var item: PRRef
        public init(since: Date, rule: String, item: PRRef) { (self.since, self.rule, self.item) = (since, rule, item) }
    }

    /// Stands in for an item PullPing no longer tracks, in an Activity line.
    public var placeholder: TrackedPR {
        var pr = TrackedPR(id: event.prID, accountID: UUID(), firstTrackedAt: event.at)
        if let item = delay?.item { (pr.repo, pr.number, pr.isDiscussion) = (item.repo, item.number, item.discussion == true) }
        return pr
    }
}

/// A number written only when it is not 0: files without the setting stay as they are.
@propertyWrapper
public struct ZeroIfMissing: Codable, Sendable, Equatable {
    public var wrappedValue: Int
    public init(wrappedValue: Int) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Int.self) }
    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

extension KeyedEncodingContainer {
    /// Picked by the synthesized `encode(to:)` over the generic `encode`.
    mutating func encode(_ value: ZeroIfMissing, forKey key: Key) throws {
        if value.wrappedValue != 0 { try encode(value.wrappedValue, forKey: key) }
    }
}

extension Automation {
    /// How long its automatic runs wait. None for a hook, and none for a rule that asks: its click is by hand.
    public var delay: TimeInterval { mode == .auto && !isHook ? Double(delayMinutes) * 60 : 0 }
}

/// A rule that waits before it starts its agent. Its runs wait in `AutomationFile.queuedRuns` (`QueuedRun.delay`): one per rule and
/// pull request, with the newest event. Nothing starts before `due`; then it is checked again and passes every other gate. Pure.
public enum RuleDelay {
    /// Minutes: up to 7 days.
    public static let range = 0...10_080

    // MARK: Words

    /// Whole days or hours when it is that, else minutes: (2, 60) = 2 hours.
    public static func parts(_ minutes: Int) -> (count: Int, unit: Int) {
        let unit = minutes == 0 ? 1 : [1440, 60].first { minutes % $0 == 0 } ?? 1
        return (minutes / unit, unit)
    }

    /// "2 hours".
    public static func words(_ minutes: Int) -> String {
        let (n, unit) = parts(minutes)
        return "\(n) \(unit == 1440 ? "day" : unit == 60 ? "hour" : "minute")\(n == 1 ? "" : "s")"
    }

    /// "2h", as `--delay` takes it.
    public static func short(_ minutes: Int) -> String {
        let (n, unit) = parts(minutes)
        return minutes == 0 ? "0" : "\(n)\(unit == 1440 ? "d" : unit == 60 ? "h" : "m")"
    }

    /// `--delay 30m|2h|1d|0`; nil = not that, or over 7 days.
    static func parse(_ text: String) -> Int? {
        if text == "0" { return 0 }
        guard let unit = ["m": 1, "h": 60, "d": 1440][String(text.suffix(1)).lowercased()], let n = Int(text.dropLast()), range.contains(n) else { return nil }
        return range.contains(n * unit) ? n * unit : nil
    }

    /// "Starts at 14:30", another day "Starts Dec 26, 14:30"; past it, the next check of GitHub starts it.
    public static func words(startsAt date: Date, now: Date) -> String {
        if date <= now { return "Starts at the next check" }
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: now) ? "Starts at \(time)" : "Starts \(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
    }

    // MARK: The clock

    /// The end of its rule's delay as the rule is now; a snooze of the item that ends later wins.
    public static func due(_ q: QueuedRun, _ a: Automation, pr: TrackedPR?) -> Date {
        max((q.delay?.since ?? q.event.at).addingTimeInterval(a.delay), pr?.snoozedUntil ?? .distantPast)
    }

    /// `due`, or the end of the cooldown when that is later: what the user is told.
    public static func startsAt(_ q: QueuedRun, _ a: Automation, pr: TrackedPR?) -> Date { max(due(q, a, pr: pr), q.until ?? .distantPast) }

    /// Runs whose time came and whose account was not checked since, each with that time: one check of GitHub is asked for each.
    public static func unchecked(_ queue: [QueuedRun], automations: [Automation], state: TrackedState, now: Date) -> Set<String> {
        Set(queue.compactMap { q in
            guard let id = q.delay?.id, let a = automations.first(where: { $0.id == q.automationID }), let pr = state.prs[q.event.prID] else { return nil }
            let at = startsAt(q, a, pr: pr)
            return at <= now && (state.lastPollAt[pr.accountID] ?? .distantPast) < at ? "\(id)|\(at.timeIntervalSince1970)" : nil
        })
    }

    /// Gives this event to the run that waits for the same rule and pull request; false = there is none.
    static func join(_ event: PREvent, _ a: Automation, _ delay: QueuedRun.Delay, in queue: inout [QueuedRun]) -> Bool {
        guard let i = queue.firstIndex(where: { $0.automationID == a.id && $0.event.prID == event.prID && $0.firstReview == nil }) else { return false }
        if event.at > queue[i].event.at { queue[i].event = event }
        queue[i].delay = queue[i].delay ?? delay
        return true
    }

    /// `delayed` split for this check: `waiting` stay, `due` go on like any queued run (with this check's newest event), `dropped`
    /// may not start any more. `refreshed`: accounts this check read; an older state starts nothing. The runs of one stack that
    /// come due within their rule's `Limit.stackMaxMinutes` go on together.
    static func sort(_ delayed: [QueuedRun], events: [PREvent], prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord],
                     accounts: [Account], sessions: [SessionLink], now: Date, refreshed: (UUID) -> Bool)
                     -> (waiting: [QueuedRun], due: [QueuedRun], dropped: [(AutomationMatcher.Match, String)]) {
        guard !delayed.isEmpty else { return ([], [], []) }
        let stacks = Stacks.keys(prs), mine = Set(accounts.map { $0.login.lowercased() })
        // A rule that is off or gone is told by `cancelled`.
        let all: [(run: QueuedRun, rule: Automation, at: Date, stack: String?)] = delayed.compactMap { q in
            guard let a = automations.first(where: { $0.id == q.automationID && $0.enabled }) else { return nil }
            return (run: q, rule: a, at: due(q, a, pr: prs[q.event.prID]), stack: Stacks.holds(a, q.event) ? stacks[q.event.prID] : nil)
        }
        var waiting: [QueuedRun] = [], ready: [QueuedRun] = [], dropped: [(AutomationMatcher.Match, String)] = []
        for (run, a, at, stack) in all {
            var q = run
            let pr = prs[q.event.prID], account = accounts.first { $0.id == pr?.accountID }
            let joins = stack != nil && all.contains { $0.stack == stack && $0.at > now && $0.at <= at.addingTimeInterval(a.seconds(.stackMaxMinutes)) }
            if at > now || joins || (account?.enabled == true && !refreshed(account!.id)) { waiting.append(q); continue }
            if let pr, let account {
                // In the cooldown an event of my own may be the last run's work: it does not take the place of the one that waits.
                let cooling = AutomationMatcher.blocked(AutomationMatcher.unlimited(a), prID: pr.id, eventID: "", runs: runs, now: now) == AutomationMatcher.cooldownReason(a)
                let new = events.filter { e in
                    e.prID == pr.id && e.at > q.event.at && AutomationMatcher.matches(a, pr: pr, event: e, me: account.login, sessions: sessions)
                        && !(cooling && AutomationMatcher.notHeld(a, pr: pr, event: e, runs: runs, mine: mine) != nil)
                }.max { $0.at < $1.at }
                q.event = new ?? q.event
            }
            if let why = unfit(q, a, pr: pr, account: account, runs: runs, sessions: sessions) {
                dropped.append((AutomationMatcher.Match(automation: a, pr: pr ?? q.placeholder, event: q.event), why))
            } else { ready.append(q) }
        }
        return (waiting, ready, dropped)
    }

    // MARK: Still worth starting?

    /// Why the item, as it is now, no longer asks for this run, or nil. The limits (runs per pull request, failed starts) are the
    /// matcher's own.
    public static func unfit(_ q: QueuedRun, _ a: Automation, pr: TrackedPR?, account: Account?, runs: [RunRecord], sessions: [SessionLink]) -> String? {
        guard let pr else { return "PullPing no longer tracks it" }
        guard let account, account.enabled else { return "its GitHub account is off in PullPing" }
        let event = q.event, noun = pr.noun
        if pr.muted { return "the \(noun) is muted" }
        if pr.hidden { return "the \(noun) is dismissed" }
        let ended = [.merged, .closed].contains(event.kind)
        // Closed after the event: one that came on a closed item asked for a run there.
        if pr.state != .open, !ended, (pr.closedAt ?? .distantFuture) >= event.at { return "the \(noun) was closed or merged" }
        if pr.state == .open, ended { return "the \(noun) was reopened" }
        switch event.kind {
        case .reviewRequested:
            if let at = pr.myReview?.submittedAt, at >= event.at { return "you reviewed it meanwhile" }
            if pr.roles.isDisjoint(with: [.reviewRequested, .teamReviewRequested]) { return "your review is no longer requested" }
        case .newCommits where Stacks.reviews(a) || a.backgroundAction == .review:
            if !pr.headOID.isEmpty, pr.myReview?.commitOID == pr.headOID { return "your review already covers the newest commit" }
        case .readyForReview where pr.isDraft: return "it is a draft again"
        case .ciFailed where pr.ci != .failure: return "CI no longer fails"
        case .ciPassed where pr.ci != .success: return "CI no longer passes"
        default: break
        }
        guard AutomationMatcher.matches(a, pr: pr, event: event, me: account.login, sessions: sessions) else {
            return a.usesLinkedSession && !sessions.contains { $0.pr.matches(pr) } ? "it has no linked session any more" : "the rule no longer matches it"
        }
        // Run by hand meanwhile.
        let since = q.delay?.since ?? event.at
        let ran = runs.contains { r in
            r.automationID == a.id && r.prID == pr.id && r.ok && (r.at >= event.at || (event.kind == .newCommits && r.at >= since && r.head == pr.headOID))
        }
        return ran ? "it ran on this \(noun) meanwhile" : nil
    }

    // MARK: Run Now, Cancel, a rule turned off

    /// Takes the run out of the file; nil = it started or was cancelled before. Under the store's lock, so exactly one caller gets it.
    public static func take(_ id: UUID, from file: inout AutomationFile) -> QueuedRun? {
        file.queuedRuns.firstIndex { $0.delay?.id == id }.map { file.queuedRuns.remove(at: $0) }
    }

    /// `take`, and the missed-run catch-up leaves this commit (`head`) alone: only a new event brings the run back.
    public static func cancel(_ id: UUID, in file: inout AutomationFile, head: String?, now: Date) -> QueuedRun? {
        guard let q = take(id, from: &file) else { return nil }
        if let oid = head.flatMap({ $0.isEmpty ? nil : $0 }) ?? file.heads?[q.event.prID]?.oid, file.heads != nil {
            file.heads![q.event.prID] = SeenHead(oid: oid, since: now, done: true)
        }
        return q
    }

    /// The waiting runs whose rule was turned off or removed, with which.
    public static func cancelled(_ file: AutomationFile) -> [(run: QueuedRun, why: String)] {
        file.queuedRuns.filter { $0.delay != nil }.compactMap { q in
            let a = file.automations.first { $0.id == q.automationID }
            return a?.enabled == true ? nil : (run: q, why: a == nil ? "its rule was removed" : "its rule was turned off")
        }
    }
}
