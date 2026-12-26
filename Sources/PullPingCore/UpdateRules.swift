import Foundation

/// Which events that are nobody's turn still alert, as "Updates" (`NeedReason.update`): one checklist of kinds for every
/// repository (`AppSettings.updateKinds`), and a list of its own for the repositories that have one
/// (`AppSettings.updateKindsByRepo`). Pure.
public struct UpdateRules: Sendable, Equatable {
    /// The kinds a checklist can hold, in the order lists show them. The rest have a reason of their own wherever they matter.
    public static let choices: [EventKind] = [.discussionOpened, .pullOpened, .comment, .reviewApproved, .reviewChangesRequested, .reviewCommented, .merged, .closed,
                                              .reopened, .answered, .newCommits, .ciPassed, .ciFailed, .retitled, .labeled, .readyForReview,
                                              .convertedToDraft, .reviewDismissed]
    /// Talk and outcomes.
    public static let defaults: Set<EventKind> = [.discussionOpened, .pullOpened, .comment, .reviewApproved, .reviewChangesRequested, .reviewCommented, .merged, .closed,
                                                  .reopened, .answered]
    /// What the checklist decides on my own items. Not what they already say in their own way or on purpose don't: comments and
    /// reviews (New comments), an approval that is not enough to merge yet, failing CI.
    static let onMine: Set<EventKind> = [.merged, .closed, .reopened, .answered, .newCommits, .ciPassed, .retitled, .labeled, .readyForReview,
                                         .convertedToDraft, .reviewDismissed]
    /// Every kind ticked: what an event already on screen is about, whatever the checklist says by now.
    public static let everything = UpdateRules(kinds: Set(choices))

    public var kinds: Set<EventKind>
    /// `owner/name` or `owner/*` → the kinds there instead of `kinds`.
    public var byRepo: [String: Set<EventKind>]

    public init(kinds: Set<EventKind> = UpdateRules.defaults, byRepo: [String: Set<EventKind>] = [:]) { self.kinds = kinds; self.byRepo = byRepo }

    /// The repository's own list, else its owner's (`owner/*`), else the default one.
    public func kinds(for repo: String) -> Set<EventKind> {
        let hits = byRepo.filter { AutomationMatcher.repoMatches($0.key, repo) }
        return (hits.first { !$0.key.hasSuffix("/*") } ?? hits.first)?.value ?? kinds
    }

    /// Whether an event by someone else that is not my turn alerts.
    func allow(_ event: PREvent, _ pr: TrackedPR) -> Bool {
        guard kinds(for: pr.repo).contains(event.kind) else { return false }
        if Attention.own(pr) && Self.onMine.contains(event.kind) { return true }
        // A bot's is quiet: ten pull requests by one must not be ten pop-ups. CI is no bot here, it has a tick of its own.
        guard event.app != true, event.bot != true || [.ciPassed, .ciFailed].contains(event.kind) else { return false }
        // What is new, wherever I watch; the rest only in a repository at level Everything.
        return [.discussionOpened, .pullOpened].contains(event.kind) || pr.everything
    }
}
