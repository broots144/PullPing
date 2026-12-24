import Foundation

/// The newest commit of an open pull request, and whether a missed review of it may still be caught up (`AutomationFile.heads`).
public struct SeenHead: Codable, Sendable, Equatable {
    public var oid: String
    /// When it was first seen, or a run for the pull request last waited: the catch-up counts from here.
    public var since: Date
    /// Reviewed, or caught up once; also what was there before PullPing kept this list.
    public var done: Bool
}

/// Runs an automatic review rule missed. A rule starts on an event, and an event comes once; this looks at the state instead: a rule
/// that fits the pull request as it is now, and a commit nobody reviewed. Pure.
public enum CatchUp {
    public static let after: TimeInterval = 30 * 60

    /// Updates `heads` and returns the runs to queue, at most one per pull request and commit. The first call marks every commit as
    /// done: only later ones are caught up. `busy`: pull requests with a run waiting, or started on this check; `events`: this check's.
    public static func missed(heads: inout [String: SeenHead]?, prs: [String: TrackedPR], automations: [Automation], runs: [RunRecord], busy: Set<String>,
                              events: [PREvent], accounts: [Account], sessions: [SessionLink], now: Date) -> [QueuedRun] {
        let known = heads
        let reviews = Set(automations.filter(Stacks.reviews).map(\.id)).union([Automation.handlerID])
        let news = Set(events.filter { !$0.isOwn && asks.contains($0.kind) }.map(\.prID))
        var next: [String: SeenHead] = [:], missed: [QueuedRun] = []
        for pr in prs.values.sorted(by: { $0.id < $1.id }) where pr.state == .open && !pr.isIssue && !pr.headOID.isEmpty && !pr.roles.contains(.author) {
            var head = known?[pr.id].flatMap { $0.oid == pr.headOID ? $0 : nil } ?? SeenHead(oid: pr.headOID, since: now, done: known == nil)
            defer { next[pr.id] = head }
            guard !head.done else { continue }
            if busy.contains(pr.id) || news.contains(pr.id) { head.since = now; continue }
            if pr.myReview?.commitOID == pr.headOID || runs.contains(where: { $0.ok && $0.prID == pr.id && $0.head == pr.headOID && reviews.contains($0.automationID) }) {
                head.done = true
                continue
            }
            guard now.timeIntervalSince(head.since) >= after, !pr.isDraft, !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now,
                  let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled else { continue }
            for a in automations where a.mode == .auto && !a.isHook && Stacks.reviews(a) && (a.expiresAt ?? .distantFuture) > now {
                guard let event = event(for: a, pr: pr, now: now), AutomationMatcher.matches(a, pr: pr, event: event, me: account.login, sessions: sessions) else { continue }
                head.done = true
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
        let moved = !FirstReview.isMissing(pr) && Attention.movedSinceMyReview(pr)
        let requested = !pr.roles.isDisjoint(with: [.reviewRequested, .teamReviewRequested])
        let kinds: [EventKind] = (moved ? [.newCommits] : []) + (requested ? [.reviewRequested, .readyForReview] : [])
        guard let kind = kinds.first(where: a.kinds.contains) else { return nil }
        return PREvent(id: "missed:\(pr.headOID)", prID: pr.id, kind: kind, actor: pr.authorLogin, at: now, summary: "missed earlier", url: pr.url, isOwn: false)
    }
}
