import Foundation

/// The newest commit of an open pull request, and whether a missed review of it may still be caught up (`AutomationFile.heads`).
public struct SeenHead: Codable, Sendable, Equatable {
    public var oid: String
    /// When it was first seen, or a run for the pull request last waited: the catch-up counts from here.
    public var since: Date
    /// Reviewed, caught up once, or nothing to catch up: it was there before PullPing watched the pull request, or no rule fitted it in time.
    public var done: Bool
}

/// Runs an automatic review rule missed. A rule starts on an event, and an event comes once; this looks at the state instead: a rule
/// that fits the pull request as it is now, and a commit nobody reviewed. Pure.
public enum CatchUp {
    /// Updates `heads` and returns the runs to queue, at most one per pull request and commit. The first call marks every commit as
    /// done, and so does a pull request's first check without an event (an account that was added or turned on): only later ones are
    /// caught up. A commit no rule fits after those minutes is done too: a rule turned on later starts no backlog. `busy`: pull requests with a run waiting, or started on this check; `events`: this check's.
    public static func missed(heads: inout [String: SeenHead]?, prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord], busy: Set<String>,
                              events: [PREvent], accounts: [Account], sessions: [SessionLink], now: Date, paused: Bool = false,
                              after minutes: Int = Limit.catchUpMinutes.builtIn) -> [QueuedRun] {
        let known = heads
        let reviews = Set(automations.filter(Stacks.reviews).map(\.id)).union([Automation.handlerID])
        // A push that starts nothing (mine, my agent's, a quiet bot's) is no missed one.
        let own = Set(events.filter { $0.isOwn && $0.seeded != true && $0.kind == .newCommits }.map(\.prID))
        let news = Set(events.filter { !$0.isOwn && asks.contains($0.kind) }.map(\.prID))
        var next: [String: SeenHead] = [:], missed: [QueuedRun] = []
        for pr in prs.values.sorted(by: { $0.id < $1.id }) where pr.state == .open && pr.isPullRequest && !pr.headOID.isEmpty && !pr.roles.contains(.author) && !pr.isListOnly {
            var head = known?[pr.id].flatMap { $0.oid == pr.headOID ? $0 : nil } ?? SeenHead(oid: pr.headOID, since: now, done: known?[pr.id] == nil)
            defer { next[pr.id] = head }
            if known != nil, news.contains(pr.id) { (head.since, head.done) = (now, false); continue }  // asked for now, also on an older commit
            if own.contains(pr.id), known?[pr.id]?.oid != pr.headOID { head.done = true }
            guard !head.done else { continue }
            if pr.myReview?.commitOID == pr.headOID || runs.contains(where: { $0.ok && $0.prID == pr.id && $0.head == pr.headOID && reviews.contains($0.automationID) }) {
                head.done = true
                continue
            }
            // A first review that started moments ago is still at it (`Limit.firstReviewMinutes` of its rule).
            let reviewing = FirstReview.run(on: pr, automations: automations, runs: runs, now: now).map { run in
                now.timeIntervalSince(run.at) < (automations.first { $0.id == run.automationID }?.seconds(.firstReviewMinutes) ?? 0)
            } ?? false
            if busy.contains(pr.id) || reviewing { head.since = now; continue }
            guard !paused, now.timeIntervalSince(head.since) >= Double(minutes) * 60 else { continue }  // paused: noted, decided after the pause
            head.done = true
            guard !pr.isDraft, !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now,
                  let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled else { continue }
            // Who pushed or asked is not known here, so a rule for some people's events (Only from) is left out.
            for a in automations where a.mode == .auto && !a.isHook && a.actors.isEmpty && Stacks.reviews(a) && (a.expiresAt ?? .distantFuture) > now {
                guard let event = event(for: a, pr: pr, now: now), AutomationMatcher.matches(a, pr: pr, event: event, me: account.login, sessions: sessions) else { continue }
                missed.append(QueuedRun(automationID: a.id, event: event))
                break
            }
        }
        heads = next
        return missed
    }

    static let asks: Set<EventKind> = [.newCommits, .reviewRequested, .readyForReview]

    /// The event this rule would have started on, read from the state: commits after my review, or an open request for one.
    static func event(for a: Automation, pr: TrackedPR, now: Date) -> PREvent? {
        let moved = Attention.movedSinceMyReview(pr)
        let requested = !pr.roles.isDisjoint(with: [.reviewRequested, .teamReviewRequested])
        let kinds: [EventKind] = (moved ? [.newCommits] : []) + (requested ? [.reviewRequested, .readyForReview] : [])
        guard let kind = kinds.first(where: a.kinds.contains) else { return nil }
        return PREvent(id: "missed:\(pr.headOID)", prID: pr.id, kind: kind, actor: pr.authorLogin, at: now, summary: "missed earlier", url: pr.url, isOwn: false)
    }
}
