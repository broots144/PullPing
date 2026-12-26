import Foundation

/// Why a pull request or issue needs me, in priority order (`needReason`, `sorted`, `breakdown`); the raw value is the
/// breakdown wording and the stored key, so it never changes.
public enum NeedReason: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case toReview = "to review", reReview = "to re-review", changesRequested = "changes requested", ciFailed = "CI failed"
    case conflicts = "with conflicts", toTriage = "to triage", mentioned, assigned, reminder = "reminder due", newComments = "with new comments", readyToMerge = "ready to merge"
    case teamToReview = "team review"
    /// An open issue or discussion in a repository I own where someone else had the last word (`LastWord`). A state, never an
    /// alert: only lists and counts have it.
    case waitingReply = "waiting for your reply"
    /// Worth an alert, but nobody waits for me (merged, closed, a new discussion): `Notify.reason` only, never a reason to be in
    /// Needs Me.
    case update = "updates"

    /// The reasons that can put an item in Needs Me and its count (Settings > Menu Bar).
    public static let counted = allCases.filter { $0 != .update }
}

/// Where a tracked item lives: whose turn it is. Exactly one per item (`Attention.bucket`); hidden and muted are flags, not buckets.
public enum Bucket: String, Sendable, CaseIterable {
    /// My pull requests. Your turn: `fix`, `merge`. Waiting on others: `waitingReview`, `waitingCI`, `waitingMerge`. And `draft`.
    case fix, merge, waitingReview, waitingCI, waitingMerge, draft
    /// Others' pull requests. Needs your review: `review`, `reReview`. Then `teamReview`, `reviewed`.
    case review, reReview, teamReview, reviewed
    case issueAssigned, issueMine, issueWatched, issueMentioned
    /// Discussions I started, take part in (commented, mentioned), or only watch.
    case discussionMine, discussionPart, discussionWatched
    /// Open, not mine, no review role (commented, mentioned, assigned); merged or closed.
    case watching, closed
}

/// A group's two indicators: how many items need me (a number), how many have activity I have not read (a dot).
public struct Signal: Equatable, Sendable {
    public var needs = 0, new = 0
    /// Of `new`, the items that also need me: Needs Me's dot (its list shows only those).
    public var newNeeds = 0

    public init(needs: Int = 0, new: Int = 0, newNeeds: Int = 0) {
        self.needs = needs
        self.new = new
        self.newNeeds = newNeeds
    }

    public static func + (a: Signal, b: Signal) -> Signal {
        Signal(needs: a.needs + b.needs, new: a.new + b.new, newNeeds: a.newNeeds + b.newNeeds)
    }

    /// "3 •", "3", "•"; nil when both are zero. One badge string for menus, segments and tooltips.
    public var badge: String? {
        switch (needs > 0, new > 0) {
        case (true, true): "\(needs) •"
        case (true, false): "\(needs)"
        case (false, true): "•"
        case (false, false): nil
        }
    }

    /// "3 need you, 2 new"; "" when both are zero. Accessibility text.
    public var spoken: String {
        [needs > 0 ? "\(needs) need you" : nil, new > 0 ? "\(new) new" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

public enum Attention {
    /// Lights a group's dot: unread, and not muted, hidden or snoozed. A row's own dot is plain `unread(pr) > 0`.
    public static func isNew(_ pr: TrackedPR, now: Date) -> Bool {
        !pr.muted && !pr.hidden && (pr.snoozedUntil ?? .distantPast) <= now && unread(pr) > 0
    }

    /// Lights the menu-bar dot. What I only watch would keep it on in a busy repository, so a pull request there never does; at
    /// level Everything, what its checklist lets through does (`updates`), for issues and discussions too. A due reminder always does.
    public static func lightsDot(_ pr: TrackedPR, updates: UpdateRules, now: Date) -> Bool {
        guard isNew(pr, now: now) else { return false }
        guard pr.isWatchedOnly, !reminderDue(pr) else { return true }
        guard pr.everything else { return !pr.isListOnly }
        return pr.events.contains { !$0.isOwn && $0.at > (pr.lastReadAt ?? .distantPast) && Notify.reason($0, pr: pr, updates: updates) != nil }
    }

    /// One pass: each item adds `needs` (it has a reason in `counting`) and `new` (`isNew`) to its bucket. Muted and hidden
    /// items add nothing.
    public static func signals(_ prs: some Sequence<TrackedPR>, counting: Set<NeedReason> = Set(NeedReason.counted),
                               now: Date) -> [Bucket: Signal] {
        var map: [Bucket: Signal] = [:]
        for pr in prs {
            let needs = needReason(pr, counting: counting) != nil, new = isNew(pr, now: now)
            guard needs || new else { continue }
            let bucket = bucket(pr)
            map[bucket] = (map[bucket] ?? Signal()) + Signal(needs: needs ? 1 : 0, new: new ? 1 : 0, newNeeds: needs && new ? 1 : 0)
        }
        return map
    }

    /// Dismiss: out of every list and count until `bringsBack`. Marked read, so only what is new asks when it returns.
    public static func dismiss(_ pr: inout TrackedPR, now: Date) {
        pr.hidden = true
        markRead(&pr, now: now)
    }

    /// Whether this event ends a dismissal: something new by someone else (a comment, a push, a review request, a merge). Not
    /// labels, titles and drafts; checks and conflicts only on my own pull request.
    public static func bringsBack(_ event: PREvent, _ pr: TrackedPR) -> Bool {
        guard !event.isOwn else { return false }
        switch event.kind {
        case .labeled, .retitled, .convertedToDraft, .reviewReminder: return false
        case .ciFailed, .conflicts: return pr.roles.contains(.author)
        case .ciPassed: return bucket(pr) == .merge  // the last thing it waited for
        default: return true
        }
    }

    /// Ends a dismissal when one of `events` does (`bringsBack`); nothing I did from another of my accounts (`ownLogins`). It can be older
    /// than the dismissal, which marked everything read: the read mark then goes back to just before it.
    static func endDismissal(_ pr: inout TrackedPR, by events: [PREvent], ownLogins: Set<String>) {
        guard pr.hidden, let first = events.filter({ bringsBack($0, pr) && !ownLogins.contains($0.actor.lowercased()) }).map(\.at).min() else { return }
        pr.hidden = false
        if let read = pr.lastReadAt, read >= first { pr.lastReadAt = Date(timeIntervalSince1970: (first.timeIntervalSince1970 - 1).rounded(.down)) }
    }

    /// Events by others newer than the last read, at least 1 while marked unread. Baseline marks everything read (Poller).
    public static func unread(_ pr: TrackedPR) -> Int {
        max(pr.events.filter { !$0.isOwn && $0.at > (pr.lastReadAt ?? .distantPast) }.count, pr.markedUnread ? 1 : 0)
    }

    public static func markRead(_ pr: inout TrackedPR, now: Date) {
        pr.lastReadAt = now
        pr.markedUnread = false
    }

    /// Mark as Unread: the flag lights the dot; rewinding the read mark to just before the newest event by someone else that
    /// gives a reason (a mention, an assignment, a due reminder, a comment or review on mine), else the newest event by
    /// someone else, brings that reason back even when later comments, pushes or CI followed. Not `lastReadAt = nil`: that
    /// would revive weeks-old mentions.
    public static func markUnread(_ pr: inout TrackedPR) {
        pr.markedUnread = true
        let others = pr.events.filter { !$0.isOwn }
        let reasons = Set<EventKind>([.mentioned, .assigned, .reminder, .issueOpened, .discussionOpened, .pullOpened]).union(mine(pr) ? talk : [])
        guard let newest = others.filter({ reasons.contains($0.kind) }).map(\.at).max() ?? others.map(\.at).max(),
              let read = pr.lastReadAt, read >= newest else { return }
        // Whole seconds: the state file stores ISO-8601 dates without fractions.
        pr.lastReadAt = Date(timeIntervalSince1970: (newest.timeIntervalSince1970 - 1).rounded(.down))
    }

    /// A Remind Me reminder fired and is not read yet.
    public static func reminderDue(_ pr: TrackedPR) -> Bool { unreadEvent(pr, .reminder) }

    static func unreadEvent(_ pr: TrackedPR, _ kind: EventKind) -> Bool {
        pr.events.contains { $0.kind == kind && !$0.isOwn && $0.at > (pr.lastReadAt ?? .distantPast) }
    }

    /// Mine to answer: what I opened, issues assigned to me, issues in repositories I watch, discussions I wrote in.
    static func mine(_ pr: TrackedPR) -> Bool {
        pr.roles.contains(.author) || (pr.isIssue && (pr.roles.contains(.assigned) || pr.watched)) || (pr.isDiscussion && pr.roles.contains(.commenter))
    }

    /// `mine`, without the issues I only watch.
    static func own(_ pr: TrackedPR) -> Bool { mine(pr) && !(pr.isIssue && pr.roles.isDisjoint(with: [.author, .assigned])) }

    public static func awaitingMyReview(_ pr: TrackedPR) -> Bool {
        pr.state == .open && !pr.isDraft && !pr.roles.isDisjoint(with: [.reviewRequested, .teamReviewRequested])
    }

    public static func isAttention(_ pr: TrackedPR) -> Bool {
        !pr.muted && !pr.hidden && (unread(pr) > 0 || awaitingMyReview(pr))
    }

    /// `reviewDecision`, else (no required reviews) the reviewers' latest deciding reviews: any change request, else any approval.
    public static func decision(_ pr: TrackedPR) -> String? {
        pr.reviewDecision ?? (pr.reviewers.contains { $0.state == "CHANGES_REQUESTED" } ? "CHANGES_REQUESTED"
            : pr.reviewers.contains { $0.state == "APPROVED" } ? "APPROVED" : nil)
    }

    /// The head moved since my review (a nil commit, gone after a force-push, counts as moved; one GitHub did not tell does not). False
    /// when I never reviewed.
    public static func movedSinceMyReview(_ pr: TrackedPR) -> Bool {
        pr.myReview.map { $0.commitOID == nil ? $0.commitUnknown == false : $0.commitOID != pr.headOID } ?? false
    }

    static func ciOK(_ pr: TrackedPR) -> Bool { pr.ci == .success || pr.ci == .none }

    /// Conflicts with the base branch, or approved and green but behind it under strict protection: the author's move. Not
    /// behind on auto-merge or in the merge queue: GitHub updates the branch itself.
    public static func conflicted(_ pr: TrackedPR) -> Bool {
        pr.mergeState == "DIRTY" || (pr.mergeState == "BEHIND" && pr.autoMerge != true && decision(pr) == "APPROVED" && ciOK(pr))
    }

    /// Whose turn: the first matching rule wins (0.7.0 design §3.3). Reads only stored state, so it is the same everywhere.
    public static func bucket(_ pr: TrackedPR) -> Bucket {
        guard pr.state == .open else { return .closed }
        let roles = pr.roles
        if pr.isIssue {
            return roles.contains(.assigned) ? .issueAssigned : roles.contains(.author) ? .issueMine : pr.watched ? .issueWatched : .issueMentioned
        }
        if pr.isDiscussion {
            return roles.contains(.author) ? .discussionMine : roles.isEmpty ? .discussionWatched : .discussionPart
        }
        if roles.contains(.author) {
            let decision = decision(pr)
            if pr.isDraft { return .draft }
            if decision == "CHANGES_REQUESTED" || pr.ci == .failure || conflicted(pr) { return .fix }
            if pr.autoMerge == true { return .waitingMerge }
            if decision == "APPROVED" && ciOK(pr) && ["CLEAN", "HAS_HOOKS"].contains(pr.mergeState) { return .merge }
            let noRequests = !pr.reviewers.contains(where: \.requested) && pr.requestedTeams.isEmpty
            if pr.ci == .pending && (decision == "APPROVED" || (decision == nil && noRequests)) { return .waitingCI }
            return .waitingReview
        }
        if !pr.isDraft {
            if roles.contains(.reviewRequested) { return pr.myReview == nil ? .review : .reReview }
            if ["CHANGES_REQUESTED", "DISMISSED"].contains(pr.myReview?.state), movedSinceMyReview(pr) { return .reReview }
            if roles.contains(.teamReviewRequested) { return .teamReview }
        }
        return pr.myReview != nil || roles.contains(.reviewer) ? .reviewed : .watching
    }

    /// A row's status chip: what the item waits on, in words (0.7.0 design §5.2). `symbol` is an SF Symbol name.
    public struct Lead: Equatable, Sendable {
        public enum Tone: Sendable { case needsYou, good, bad, merged, neutral }
        public var text: String, symbol: String, tone: Tone
    }

    /// The status chip of an item's bucket; nil for open issues and Watching (their other chips say enough), except a new one
    /// in a repository I watch.
    public static func lead(_ pr: TrackedPR) -> Lead? {
        let requester = pr.events.last { $0.kind == .reviewRequested && !$0.summary.hasPrefix("via team") }?.actor ?? pr.authorLogin
        switch bucket(pr) {
        case .review: return Lead(text: "Review requested by @\(requester)", symbol: "eye", tone: .needsYou)
        case .reReview where pr.roles.contains(.reviewRequested):
            return Lead(text: "Re-review requested by @\(requester)", symbol: "arrow.triangle.2.circlepath", tone: .needsYou)
        case .reReview:
            let pushes = pr.events.filter { $0.kind == .newCommits && $0.at > (pr.myReview?.submittedAt ?? .distantPast) }.count
            return Lead(text: pushes == 0 ? "Re-review · updated since your review" : "Re-review · \(pushes) push\(pushes == 1 ? "" : "es") since your review",
                        symbol: "arrow.triangle.2.circlepath", tone: .needsYou)
        case .teamReview:
            return Lead(text: pr.requestedTeams.first.map { "Requested from team \($0)" } ?? "Requested from your team", symbol: "person.3", tone: .neutral)
        case .reviewed:
            let since = movedSinceMyReview(pr) ? " · updated since" : ""
            switch pr.myReview?.state {
            case "APPROVED": return Lead(text: "You approved" + since, symbol: "checkmark.circle", tone: .good)
            case "CHANGES_REQUESTED":
                return Lead(text: "You requested changes · waiting on @\(pr.authorLogin)" + since, symbol: "exclamationmark.bubble", tone: .neutral)
            case "DISMISSED": return Lead(text: "Your review was dismissed" + since, symbol: "hand.raised.slash", tone: .neutral)
            case "COMMENTED": return Lead(text: "You commented" + since, symbol: "text.bubble", tone: .neutral)
            default: return Lead(text: "You reviewed", symbol: "text.bubble", tone: .neutral)
            }
        case .fix:
            if decision(pr) == "CHANGES_REQUESTED" {
                let by = pr.reviewers.first { $0.state == "CHANGES_REQUESTED" }.map { " by @\($0.login)" } ?? ""
                return Lead(text: "Changes requested" + by, symbol: "exclamationmark.bubble", tone: .bad)
            }
            if pr.ci == .failure {
                let check = pr.checks.first { $0.state == .failure }.map { ": \($0.name)" } ?? ""
                return Lead(text: "CI failed" + check, symbol: "xmark.circle", tone: .bad)
            }
            return pr.mergeState == "DIRTY" ? Lead(text: "Conflicts with base", symbol: "exclamationmark.triangle", tone: .bad)
                : Lead(text: "Behind base: update branch", symbol: "arrow.down.circle", tone: .bad)
        case .merge: return Lead(text: "Approved · Ready to merge", symbol: "checkmark.circle", tone: .good)
        case .waitingReview:
            if decision(pr) == "APPROVED" { return Lead(text: "Approved · not mergeable yet", symbol: "clock", tone: .neutral) }
            let waiting = pr.reviewers.filter(\.requested).map { "@\($0.login)" } + pr.requestedTeams.map { "@\($0)" }
            return Lead(text: waiting.isEmpty ? "Waiting for review" : "Waiting on " + waiting.joined(separator: ", "), symbol: "clock", tone: .neutral)
        case .waitingCI: return Lead(text: "CI running", symbol: "circle.dotted", tone: .neutral)
        case .waitingMerge: return Lead(text: "Auto-merge on", symbol: "arrow.triangle.merge", tone: .neutral)
        case .draft: return Lead(text: "Draft", symbol: "circle.dashed", tone: .neutral)
        case .closed:
            if pr.state == .merged { return Lead(text: "Merged", symbol: "arrow.triangle.merge", tone: .merged) }
            if pr.isIssue && pr.stateReason == "COMPLETED" { return Lead(text: "Completed", symbol: "checkmark.circle", tone: .merged) }
            if pr.isIssue && pr.stateReason == "NOT_PLANNED" { return Lead(text: "Not planned", symbol: "slash.circle", tone: .neutral) }
            return Lead(text: "Closed", symbol: "xmark.circle", tone: .neutral)
        case .issueWatched where unreadEvent(pr, .issueOpened):
            return Lead(text: "New issue by @\(pr.authorLogin)", symbol: "plus.circle", tone: .needsYou)
        case .discussionWatched where unreadEvent(pr, .discussionOpened):
            return Lead(text: "New discussion by @\(pr.authorLogin)", symbol: "plus.circle", tone: .neutral)
        case .watching where unreadEvent(pr, .pullOpened):
            return Lead(text: "New pull request by @\(pr.authorLogin)", symbol: "plus.circle", tone: .neutral)
        case .issueAssigned, .issueMine, .issueWatched, .issueMentioned, .discussionMine, .discussionPart, .discussionWatched, .watching: return nil
        }
    }

    /// Why an open, shown, unmuted item needs me, from its bucket, plus unread new issues, mentions, assignments and (`mine`)
    /// unread comments or reviews. Only reasons in `counting` (Settings > Menu Bar) apply;
    /// the first match in `NeedReason` order wins, so each item counts once.
    public static func needReason(_ pr: TrackedPR, counting: Set<NeedReason> = Set(NeedReason.counted)) -> NeedReason? {
        guard pr.state == .open, !pr.muted, !pr.hidden else { return nil }
        let unread = pr.events.filter { !$0.isOwn && $0.at > (pr.lastReadAt ?? .distantPast) }
        let mine = Attention.mine(pr), bucket = bucket(pr)
        let checks: [(NeedReason, Bool)] = [
            (.toReview, bucket == .review),
            (.reReview, bucket == .reReview),
            (.changesRequested, bucket == .fix && decision(pr) == "CHANGES_REQUESTED"),
            (.ciFailed, bucket == .fix && pr.ci == .failure),
            (.conflicts, bucket == .fix && conflicted(pr)),
            (.toTriage, unread.contains { $0.kind == .issueOpened }),
            (.mentioned, unread.contains { $0.kind == .mentioned }),
            (.assigned, unread.contains { $0.kind == .assigned }),
            (.reminder, unread.contains { $0.kind == .reminder }),
            (.newComments, mine && unread.contains { talk.contains($0.kind) }),
            (.readyToMerge, bucket == .merge),
            (.teamToReview, bucket == .teamReview),
            (.waitingReply, pr.lastWord?.waits == true),
        ]
        return checks.first { counting.contains($0.0) && $0.1 }?.0
    }

    /// Comments and reviews: `newComments` on my pull requests and issues.
    static let talk: Set<EventKind> = [.comment, .reviewApproved, .reviewChangesRequested, .reviewCommented]

    /// When the item entered `reason`: its newest event of a kind that causes the reason, else `updatedAt`.
    public static func waitingSince(_ pr: TrackedPR, _ reason: NeedReason) -> Date {
        (reason == .waitingReply ? pr.lastWord?.at : causedAt(pr, reason)) ?? pr.updatedAt
    }

    /// The newest event of a kind that causes `reason`; nil when none is stored.
    static func causedAt(_ pr: TrackedPR, _ reason: NeedReason) -> Date? {
        let kinds: Set<EventKind> = switch reason {
        case .toReview, .teamToReview: [.reviewRequested, .readyForReview]
        case .reReview: [.reviewRequested, .readyForReview, .newCommits, .reviewDismissed]
        case .changesRequested: [.reviewChangesRequested]
        case .ciFailed: [.ciFailed]
        case .conflicts: [.conflicts]
        case .toTriage: [.issueOpened]
        case .mentioned: [.mentioned]
        case .assigned: [.assigned]
        case .reminder: [.reminder]
        case .newComments: [.comment, .reviewApproved, .reviewChangesRequested, .reviewCommented]
        case .readyToMerge: [.reviewApproved, .ciPassed, .readyToMerge]
        case .waitingReply, .update: []
        }
        return pr.events.filter { kinds.contains($0.kind) }.map(\.at).max()
    }

    /// `list` plus each of `kept` that it lacks, put back where `order` (the ids last shown) had it: after its nearest
    /// earlier id still in the list, else first. Keeps a row in place when reading it removed its reason.
    public static func keeping(_ list: [TrackedPR], _ kept: [TrackedPR], order: [String]) -> [TrackedPR] {
        var result = list
        for pr in kept where !result.contains(where: { $0.id == pr.id }) {
            let earlier = order.firstIndex(of: pr.id).map { order[..<$0] } ?? []
            let after = earlier.reversed().lazy.compactMap { id in result.firstIndex { $0.id == id } }.first
            result.insert(pr, at: after.map { $0 + 1 } ?? 0)
        }
        return result
    }

    public static func needsMe(_ pr: TrackedPR, counting: Set<NeedReason> = Set(NeedReason.counted)) -> Bool {
        needReason(pr, counting: counting) != nil
    }

    /// "2 to review · 1 ready to merge"; empty when nothing needs me.
    public static func breakdown(_ prs: [TrackedPR], counting: Set<NeedReason> = Set(NeedReason.counted)) -> String {
        let reasons = prs.compactMap { needReason($0, counting: counting) }
        return NeedReason.allCases.compactMap { reason in
            let count = reasons.filter { $0 == reason }.count
            return count > 0 ? "\(count) \(reason.rawValue)" : nil
        }.joined(separator: " · ")
    }

    public static func badgeCount(_ prs: [TrackedPR], enabledAccounts: Set<UUID>, mode: BadgeMode = .allUnread,
                                  counting: Set<NeedReason> = Set(NeedReason.counted)) -> Int {
        let prs = prs.filter { enabledAccounts.contains($0.accountID) }
        switch mode {
        case .needsMe: return prs.filter { needsMe($0, counting: counting) }.count
        // As the dot: not what I only watch, unless I asked for everything there.
        case .allUnread: return prs.filter { isAttention($0) && (!$0.isListOnly || $0.everything || reminderDue($0)) }.count
        case .off: return 0
        }
    }

    /// Latest of updated, closed and the newest event.
    public static func lastActivity(_ pr: TrackedPR) -> Date {
        max(pr.updatedAt, pr.closedAt ?? .distantPast, pr.events.map(\.at).max() ?? .distantPast)
    }

    /// The one list order: items that need me first, by reason (`NeedReason` order), oldest waiting first (they are queues);
    /// then the rest, latest activity first. Ties by number, highest first, then id. Unread is no rank of its own.
    /// `counting: []` gives plain latest-activity order (Waiting on Others, Reviewed, Watching, Closed).
    public static func sorted(_ prs: [TrackedPR], counting: Set<NeedReason> = Set(NeedReason.counted)) -> [TrackedPR] {
        let rank = Dictionary(uniqueKeysWithValues: NeedReason.allCases.enumerated().map { ($1, $0) })
        return prs.map { pr -> (pr: TrackedPR, rank: Int, at: Date) in
            let reason = needReason(pr, counting: counting)
            return (pr, reason.flatMap { rank[$0] } ?? rank.count, reason.map { waitingSince(pr, $0) } ?? lastActivity(pr))
        }
        .sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.at != b.at { return a.rank < rank.count ? a.at < b.at : a.at > b.at }
            return (a.pr.number, a.pr.id) > (b.pr.number, b.pr.id)  // id: a stable order when numbers tie across repos
        }
        .map(\.pr)
    }
}
