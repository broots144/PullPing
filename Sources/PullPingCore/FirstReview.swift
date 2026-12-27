import Foundation

/// A push while the first review of its pull request still runs starts nothing by itself: a re-review rule needs a review to follow.
/// It waits in `AutomationFile.queuedRuns` (`QueuedRun.firstReview`) and the rules are checked when the wait ends. Pure.
enum FirstReview {
    enum End {
        case wait(QueuedRun)
        case drop(String)
        case run(PREvent, Automation)
    }

    /// No review of mine since `began`. A dismissed one counts when it was posted after: that review did end.
    static func isMissing(_ pr: TrackedPR, since began: Date) -> Bool {
        guard let mine = pr.myReview else { return true }
        return mine.state == "DISMISSED" && (mine.submittedAt ?? .distantFuture) < began
    }

    /// The run that started the first review, within the wait's limit, by a review rule for pull requests without my review; nil once
    /// I reviewed it.
    static func run(on pr: TrackedPR, automations: [Automation], runs: [RunRecord], now: Date) -> RunRecord? {
        guard !pr.isDiscussion, MyReviewCondition.notReviewed.holds(pr.myReview?.state), !pr.roles.contains(.author) else { return nil }
        // After a dismissed review only a rule for pull requests without my review starts a first review again.
        let rules = automations.filter { !$0.isHook && Stacks.reviews($0) && ($0.myReview == .notReviewed || $0.myReview == nil && pr.myReview == nil) }
        return runs.last { run in
            guard run.ok, run.prID == pr.id, let rule = rules.first(where: { $0.id == run.automationID }) else { return false }
            return now.timeIntervalSince(run.at) < rule.longestWait && isMissing(pr, since: run.at)
        }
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

    /// Whether the wait is over: my review landed, or its rule's time for a first review passed since it started or was last told something. No review by then: the first review's rule runs again, once.
    static func end(_ q: QueuedRun, pr: TrackedPR, automations: [Automation], runs: [RunRecord], now: Date, me: String,
                    sessions: [SessionLink]) -> End {
        if let why = unfit(pr) { return .drop(why) }
        if let began = q.firstReview, !isMissing(pr, since: began) {
            if pr.myReview?.commitOID == pr.headOID { return .drop("your review already covers this commit") }
            let rule = reReviews(automations, pr: pr, push: q.event, me: me, sessions: sessions).first { $0.myReview?.takes(q.event, pr: pr) == true }
            return rule.map { .run(q.event, $0) } ?? .drop("no re-review rule fits the review you posted")
        }
        // Its rule is gone: the built-in times; `current` below drops it.
        let reviewer = automations.first { $0.id == q.automationID } ?? Automation(name: "", kinds: [], workingDirectory: "")
        guard let began = q.firstReview, now.timeIntervalSince(began) < reviewer.longestWait else {
            return .drop("the first review did not end within \(reviewer.longestWaitWords)")
        }
        guard now.timeIntervalSince(max(began, q.headsUp ?? began)) >= reviewer.seconds(.firstReviewMinutes) else { return .wait(q) }
        guard let rule = AutomationMatcher.current(q.automationID, in: automations, now: now) else { return .drop("no review was posted, and its rule is off") }
        let mine = runs.filter { $0.automationID == rule.id && $0.prID == pr.id }
        if mine.contains(where: { $0.ok && $0.head == pr.headOID }) { return .drop("a run already covered this commit") }
        if let last = mine.map(\.at).max(), now.timeIntervalSince(last) < rule.seconds(.minutesBetweenRuns) { return .wait(q) }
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
