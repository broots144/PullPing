/// `UpdateRules.choices` as Settings shows them: one checkbox per group. Pure.
public enum UpdateGroup: CaseIterable, Sendable {
    case discussions, pulls, comments, reviews, outcomes, answered, pushes, ci, labels, draft

    /// Settings' list. Comments and reviews on my own items already alert as New comments: they only matter for watched
    /// repositories, which are not there yet.
    public static let shown = allCases.filter { $0 != .comments && $0 != .reviews }

    public var kinds: [EventKind] {
        switch self {
        case .discussions: [.discussionOpened]
        case .pulls: [.pullOpened]
        case .comments: [.comment]
        case .reviews: [.reviewApproved, .reviewChangesRequested, .reviewCommented]
        case .outcomes: [.merged, .closed, .reopened]
        case .answered: [.answered]
        case .pushes: [.newCommits]
        case .ci: [.ciPassed, .ciFailed]
        case .labels: [.retitled, .labeled]
        case .draft: [.readyForReview, .convertedToDraft, .reviewDismissed]
        }
    }

    public var title: String {
        switch self {
        case .discussions: "New discussions"
        case .pulls: "New pull requests"
        case .comments: "Comments"
        case .reviews: "Reviews"
        case .outcomes: "Merged, closed, reopened"
        case .answered: "Answer marked"
        case .pushes: "Pushes"
        case .ci: "CI results"
        case .labels: "Labels and titles"
        case .draft: "Draft and ready changes"
        }
    }
}
