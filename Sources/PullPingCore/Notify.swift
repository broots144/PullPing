import Foundation

/// Which events ask something of me. Pure, evaluated on the pull request as it is after the refresh.
public enum Notify {
    /// The reason an event pops a panel, or nil: Activity only (new commits I don't have to re-review, labels, comments on
    /// others' pull requests without a mention…). My turn first, else an update the checklist lets through (`updates`: the
    /// settings'; `.everything` for a panel that already shows the event). Muting, snoozing and styles come after
    /// (`Quiet`).
    public static func reason(_ event: PREvent, pr: TrackedPR, updates: UpdateRules) -> NeedReason? {
        guard !event.isOwn else { return nil }
        return turn(event, pr: pr) ?? (updates.allow(event, pr) ? .update : nil)
    }

    private static func turn(_ event: PREvent, pr: TrackedPR) -> NeedReason? {
        // Merged or closed: nothing left to review, fix or merge; what people say on it still counts.
        if pr.state != .open && ![.mentioned, .assigned, .reminder, .comment, .reviewCommented].contains(event.kind) { return nil }
        let bucket = Attention.bucket(pr)
        let mine = Attention.mine(pr)
        switch event.kind {
        case .reviewRequested: return event.summary.hasPrefix("via team") ? .teamToReview : pr.myReview != nil ? .reReview : .toReview
        case .reviewReminder: return bucket == .teamReview ? .teamToReview : bucket == .reReview ? .reReview : .toReview
        case .readyForReview: return bucket == .review ? .toReview : bucket == .reReview ? .reReview : nil
        case .newCommits, .reviewDismissed: return bucket == .reReview ? .reReview : nil
        case .reviewChangesRequested where mine: return .changesRequested
        case .ciFailed where mine: return .ciFailed
        case .conflicts where mine: return .conflicts
        case .comment where mine, .reviewCommented where mine: return .newComments
        case .reviewApproved where mine, .ciPassed where mine, .readyToMerge where mine: return bucket == .merge ? .readyToMerge : nil
        case .mentioned: return .mentioned
        case .assigned: return .assigned
        case .reminder: return .reminder
        case .issueOpened: return .toTriage
        default: return nil
        }
    }

    /// What an open panel still asks once its item refreshed: review requests and reminders while it still waits on my review
    /// (`Reminders.reason`), other events while their reason holds (a push needs no re-review once I approved).
    public static func stillAsking(_ events: [PREvent], pr: TrackedPR) -> [PREvent] {
        let waiting = Reminders.reason(pr) != nil
        return events.filter { [.reviewRequested, .reviewReminder].contains($0.kind) ? waiting : reason($0, pr: pr, updates: .everything) != nil }
    }

    /// The event that asks the most of me (`reason`, `NeedReason` order; ties → the latest), else the latest: a panel's title,
    /// symbol and hue.
    public static func lead(_ events: [PREvent], pr: TrackedPR) -> (event: PREvent, reason: NeedReason?)? {
        let rank = { (r: NeedReason?) in r.flatMap { NeedReason.allCases.firstIndex(of: $0) } ?? NeedReason.allCases.count }
        return events.reversed().map { ($0, reason($0, pr: pr, updates: .everything)) }.min { rank($0.1) < rank($1.1) }
    }

    /// A pull request panel's case for its style (the summary and notes are decided by the panel).
    public static func popupCase(_ events: [PREvent], pr: TrackedPR) -> PopupCase { .of(lead(events, pr: pr)?.reason) }
}
