import Foundation

/// A push while the first review of its pull request still runs starts nothing by itself: a re-review rule needs a review to follow.
/// It waits in `AutomationFile.queuedRuns` (`QueuedRun.firstReview`) and the rules are checked when the wait ends. Pure.
enum FirstReview {
    enum End {
        case wait(QueuedRun)
        case drop(String)
        case run(PREvent, Automation)
    }

    static func isMissing(_ pr: TrackedPR) -> Bool { MyReviewCondition.notReviewed.holds(pr.myReview?.state) }

    /// The run that started the first review, within the wait's limit, by a review rule for pull requests without my review; nil once
    /// I reviewed it.
    static func run(on pr: TrackedPR, automations: [Automation], runs: [RunRecord], now: Date) -> RunRecord? {
        guard isMissing(pr), !pr.roles.contains(.author) else { return nil }
        let rules = Set(automations.filter { !$0.isHook && Stacks.reviews($0) && ($0.myReview ?? .notReviewed) == .notReviewed }.map(\.id))
        return runs.last { $0.ok && $0.prID == pr.id && rules.contains($0.automationID) && now.timeIntervalSince($0.at) < AutomationMatcher.waitLimit }
    }

    /// The automatic re-review rules this push would start once I reviewed the pull request, whatever the review says.
    static func reReviews(_ automations: [Automation], pr: TrackedPR, push: PREvent, me: String, sessions: [SessionLink]) -> [Automation] {
        automations.filter { a in
            guard a.mode == .auto, Stacks.reviews(a), let needs = a.myReview, needs != .notReviewed else { return false }
            var any = a
            any.myReview = nil
            // `startsNewWithoutLink` reads the condition: without it a rule for the linked session needs a link.
            if any.usesLinkedSession { any.sessionID = nil }
            return AutomationMatcher.matches(any, pr: pr, event: push, me: me, sessions: sessions)
        }
    }

    /// Whether the wait is over. `idle`: its linked session is closed, or open and not working. That must hold for `Stacks.quiet`,
    /// so a review posted as the session stopped is seen first. No review by then: the first review's rule runs again, once.
    static func end(_ q: QueuedRun, pr: TrackedPR, idle: Bool, automations: [Automation], runs: [RunRecord], now: Date, me: String,
                    sessions: [SessionLink]) -> End {
        if let why = unfit(pr) { return .drop(why) }
        if !isMissing(pr) {
            if pr.myReview?.commitOID == pr.headOID { return .drop("your review already covers this commit") }
            let rule = reReviews(automations, pr: pr, push: q.event, me: me, sessions: sessions).first { $0.myReview?.holds(pr.myReview?.state) == true }
            return rule.map { .run(q.event, $0) } ?? .drop("no re-review rule fits the review you posted")
        }
        guard let began = q.firstReview, now.timeIntervalSince(began) < AutomationMatcher.waitLimit else { return .drop("the first review did not end within a day") }
        var q = q
        q.idleSince = idle ? q.idleSince ?? now : nil
        guard let since = q.idleSince, now.timeIntervalSince(since) >= Stacks.quiet else { return .wait(q) }
        guard let rule = AutomationMatcher.current(q.automationID, in: automations, now: now) else { return .drop("no review was posted, and its rule is off") }
        let mine = runs.filter { $0.automationID == rule.id && $0.prID == pr.id }
        if mine.contains(where: { $0.ok && $0.head == pr.headOID }) { return .drop("a run already covered this commit") }
        if let last = mine.map(\.at).max(), now.timeIntervalSince(last) < AutomationMatcher.cooldown { return .wait(q) }
        // Its rule usually runs on review requests, not pushes: this is that request again, for the newest commit.
        var event = q.event
        event.kind = [.newCommits, .reviewRequested, .readyForReview].first(where: rule.kinds.contains) ?? event.kind
        return .run(event, rule)
    }

    /// Why this pull request takes no review now, or nil. Marking a draft ready is an event of its own.
    static func unfit(_ pr: TrackedPR) -> String? {
        pr.state != .open ? "the pull request was closed or merged" : pr.isDraft ? "the pull request is a draft" : nil
    }
}
