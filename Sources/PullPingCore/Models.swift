import Foundation

public enum AuthKind: String, Codable, Sendable { case pat, oauth }

public struct Account: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var login: String
    public var avatarURL: URL?
    public var label: String
    public var enabled: Bool
    public var authKind: AuthKind
    public var tokenService: String
    /// Client ID of the OAuth App or GitHub App that Sign in with GitHub went through: only that one can renew the tokens. nil = a personal
    /// access token, or a sign-in from before this field (`GitHubOAuth.clientID`). Not an `AuthKind` case: an older version could not read it
    /// and would load no accounts.
    public var clientID: String?

    public init(id: UUID = UUID(), login: String, avatarURL: URL? = nil, label: String = "", enabled: Bool = true, authKind: AuthKind = .pat, clientID: String? = nil) {
        self.id = id
        self.login = login
        self.avatarURL = avatarURL
        self.label = label
        self.enabled = enabled
        self.authKind = authKind
        self.tokenService = Keychain.service(for: id)
        self.clientID = clientID
    }

    /// Keychain item of the Sign in with GitHub refresh token, next to the access token.
    public var refreshService: String { "\(tokenService).refresh" }

    /// Signed in through the read-only GitHub App: it can't post, and reads private repositories only where that app is installed.
    public var isReadOnly: Bool { clientID == GitHubOAuth.readOnlyClientID }

    /// The name the user gave the account in Settings, else `@login`.
    public var displayName: String { label.trimmingCharacters(in: .whitespaces).isEmpty ? "@\(login)" : label }
}

/// Also the error type thrown by `GitHubClient`.
public enum AccountStatus: Error, Codable, Sendable, Equatable {
    /// `missingScope`: a classic token without the scope. `missingPermission`: a GitHub App or fine-grained token without the
    /// permission ("Discussions"; "" when unknown).
    case ok, syncing, badToken, missingScope(String), missingPermission(String), ssoRequired, rateLimited(resetAt: Date), offline, failed(String)
}

public enum Role: String, Codable, Sendable, CaseIterable {
    case author, reviewRequested, teamReviewRequested, assigned, mentioned, commenter, reviewer
}

public enum PRState: String, Codable, Sendable { case open, merged, closed }

/// failure = FAILURE or ERROR; EXPECTED → pending.
public enum CIState: String, Codable, Sendable { case none, pending, success, failure }

public struct CheckSummary: Codable, Sendable, Equatable {
    public var name: String
    public var state: CIState
    public var url: URL?
    public init(name: String, state: CIState, url: URL?) { self.name = name; self.state = state; self.url = url }
}

public struct ReviewSummary: Codable, Sendable, Equatable {
    public var login: String
    /// APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED; empty when only requested.
    public var state: String
    public var submittedAt: Date?
    public var requested: Bool
    /// The head the review was left on; nil when only requested, or the commit is gone (force-push).
    public var commitOID: String?
    public init(login: String, state: String, submittedAt: Date?, requested: Bool, commitOID: String? = nil) {
        self.login = login; self.state = state; self.submittedAt = submittedAt; self.requested = requested; self.commitOID = commitOID
    }
}

/// My latest deciding review (APPROVED / CHANGES_REQUESTED), else my latest review (COMMENTED, DISMISSED).
public struct MyReview: Codable, Sendable, Equatable {
    public var state: String
    /// nil when the reviewed commit is gone (force-push): counts as moved.
    public var commitOID: String?
    /// Without a `commitOID`: true = GitHub did not tell it (`fillCommitDetails`), so nothing says that the head moved; false = it
    /// is gone; nil = to be asked on the next poll (also: stored by an older version).
    public var commitUnknown: Bool?
    public var submittedAt: Date?
    public init(state: String, commitOID: String?, submittedAt: Date?) {
        self.state = state; self.commitOID = commitOID; self.submittedAt = submittedAt
        commitUnknown = commitOID == nil ? false : nil
    }
}

/// One `timelineItems` node, normalized.
public struct TimelineNode: Codable, Sendable, Equatable {
    public var id: String
    public var type: String  // GraphQL __typename
    public var at: Date
    public var actor: String
    public var body = ""
    public var url: URL?
    public var reviewState: String?
    public var commentCount = 0
    public var commentPath: String?
    public var commentBody: String?
    /// HeadRefForcePushedEvent: abbreviated oid; RenamedTitleEvent: the new title; LabeledEvent/UnlabeledEvent: the label name;
    /// ClosedEvent (issues): the state reason in words ("not planned").
    public var detail: String?
    /// The author is a GitHub App (`__typename` "Bot": `claude`, `github-actions`); comments and reviews only, false elsewhere.
    @FalseIfMissing public var actorIsBot = false
    /// The same for everything else (a push, a merge, a label): `PREvent.app`.
    @FalseIfMissing public var doneByBot = false
}

/// Normalized output of `Refresh` for one PR or issue.
public struct PRSnapshot: Codable, Sendable, Equatable {
    public let id: String
    public var isIssue = false
    public var isDiscussion = false
    /// Discussions: the category's name, and whether an answer is marked (nil: its category takes none).
    public var category: String?
    public var answered: Bool?
    /// Issues: COMPLETED, NOT_PLANNED, DUPLICATE, REOPENED; nil for pull requests.
    public var stateReason: String?
    public var repo = ""
    public var number = 0
    public var title = ""
    public var url = URL(string: "https://github.com")!
    public var authorLogin = ""
    /// The author is a GitHub App (`__typename` "Bot"), e.g. an issue or pull request a bot opened.
    @FalseIfMissing public var authorIsBot = false
    public var body = ""
    public var isDraft = false
    public var state = PRState.open
    public var reviewDecision: String?
    public var mergeState = ""
    public var ci = CIState.none
    public var checks: [CheckSummary] = []
    /// When the last check ended; nil while one runs or when not all were read.
    var ciEndedAt: Date?
    public var headOID = ""
    /// The head branch (`{branch}`); nil for issues.
    public var headRef: String?
    public var baseRef: String?
    public var defaultBranch: String?
    public var headAuthorLogin: String?
    public var reviewers: [ReviewSummary] = []
    public var requestedTeams: [String] = []
    /// A team was asked for a review, but GitHub did not say which (`fillTeams`).
    public var teamsUnknown = false
    public var assignees: [String] = []
    /// nil = never reviewed, or I am the author.
    public var myReview: MyReview?
    /// Auto-merge enabled or in the merge queue; nil for issues.
    public var autoMerge: Bool?
    public var updatedAt = Date.distantPast
    public var closedAt: Date?
    /// `issueOpened`, `discussionOpened`, `pullOpened`.
    public var createdAt: Date?
    /// Discussions: I may close and reopen it. GitHub does not say who did, so it could have been me.
    public var viewerMayClose = false
    /// Discussions: it has comments or replies older than the ones in `timeline`.
    public var hasOlderComments = false
    public var timeline: [TimelineNode] = []

    public init(id: String) { self.id = id }
}

/// A tracked pull request, an issue (`isIssue`) or a discussion (`isDiscussion`): the last two leave the pull-request-only
/// fields empty. "Not an issue" does not mean pull request: ask `isPullRequest`.
public struct TrackedPR: Identifiable, Codable, Sendable, Equatable {
    public let id: String  // GraphQL node id
    public var accountID: UUID
    @FalseIfMissing public var isIssue = false
    @FalseIfMissing public var isDiscussion = false
    /// Discussions: the category's name, and whether an answer is marked (nil: its category takes none).
    public var category: String?
    public var answered: Bool?
    /// Issues: COMPLETED, NOT_PLANNED, DUPLICATE, REOPENED; nil for pull requests.
    public var stateReason: String?
    public var repo = ""  // owner/name
    public var number = 0
    public var title = ""
    public var url = URL(string: "https://github.com")!
    public var authorLogin = ""
    public var isDraft = false
    public var state = PRState.open
    public var reviewDecision: String?
    public var mergeState = ""
    public var ci = CIState.none
    public var checks: [CheckSummary] = []
    public var headOID = ""
    /// The head branch (`{branch}`, session discovery); nil for issues and until the first refresh after 0.5.0.
    public var headRef: String?
    /// The base branch and the repository's default one (`Stacks`); nil until the first refresh that reads them.
    public var baseRef: String?
    public var defaultBranch: String?
    public var reviewers: [ReviewSummary] = []
    public var requestedTeams: [String] = []
    public var assignees: [String] = []
    /// nil = never reviewed, or I am the author (`Attention.bucket`).
    public var myReview: MyReview?
    /// Auto-merge enabled or in the merge queue. nil for issues, and for pull requests not refreshed since 0.7.0 (the
    /// Poller refreshes those once).
    public var autoMerge: Bool?
    public var roles: Set<Role> = []
    public var updatedAt = Date.distantPast
    public var closedAt: Date?
    /// When it was opened on GitHub (session discovery); nil until the first refresh after 0.15.1.
    public var createdAt: Date?
    public var lastSeenAt = Date.distantPast  // timeline watermark
    public var seenEventIDs: [String] = []  // FIFO, cap 300
    public var events: [PREvent] = []  // newest last, cap 50
    public var lastReadAt: Date?
    public var muted = false
    public var snoozedUntil: Date?
    public var lastReminderAt: Date?
    public var firstTrackedAt: Date
    /// Dismissed (before 0.16.0: hidden): only under Muted & Dismissed, never counted, quiet, until something new happens on it
    /// (`Attention.bringsBack`).
    @FalseIfMissing public var hidden = false
    /// Remind Me: when the user asked to be reminded; nil = none. Cleared when it fires (`Remind.fire`).
    public var remindAt: Date?
    /// Mark as Unread: unread without an event by someone else. Cleared by mark-read.
    @FalseIfMissing public var markedUnread = false
    /// An issue or discussion in a repository I watch (`IssueWatch`). Set by the Poller every poll, so `Attention.bucket` stays
    /// settings-free.
    @FalseIfMissing public var watched = false
    /// A pull request that only the watch list found (`AppSettings.trackPullRequests`), none of my own searches. Ask `isListOnly`.
    @FalseIfMissing public var foundByList = false
    /// In a repository at level Everything (`IssueWatch.everything`). Set by the Poller every poll, as `watched`.
    @FalseIfMissing public var everything = false
    /// Who spoke last on an open issue or discussion in a repository I own (`LastWord`); nil elsewhere and until it is read.
    public var lastWord: LastWord?
    /// Muted by its repository's mute (`RepoMute`), not one by one: Unmute Repository clears it.
    @FalseIfMissing public var mutedByRepo = false
    /// Snoozed from its pop-up (Snooze ⌄ › In 1 Hour…): the same pop-up comes back once `snoozedUntil` passes
    /// (`Remind.snoozeBack`). nil = none, and in files from before 0.11.0.
    public var snoozedPopup: SnoozedPopup?

    public init(id: String, accountID: UUID, firstTrackedAt: Date) {
        self.id = id
        self.accountID = accountID
        self.firstTrackedAt = firstTrackedAt
    }
}

extension TrackedPR {
    /// Takes over what I chose on `old`, the same item as another account tracked it.
    mutating func keepChoices(of old: TrackedPR) {
        (muted, mutedByRepo, hidden, markedUnread, lastReadAt) = (old.muted, old.mutedByRepo, old.hidden, old.markedUnread, old.lastReadAt)
        (snoozedUntil, snoozedPopup, remindAt) = (old.snoozedUntil, old.snoozedPopup, old.remindAt)
    }

    public var isPullRequest: Bool { !isIssue && !isDiscussion }
    /// A pull request tracked only because its repository is on the watch list: no role for me, no review of mine. It starts and
    /// offers only automations that say so (`AutomationTarget.watched`), is read again only when it changes, and goes when its repository leaves the list.
    public var isListOnly: Bool { isPullRequest && foundByList && roles.isEmpty && myReview == nil }
    /// Tracked only because its repository is watched: a list-only pull request, or an issue or discussion without a role for me.
    public var isWatchedOnly: Bool { isListOnly || (!isPullRequest && watched && roles.isEmpty) }
    /// "pull request", "issue", "discussion".
    public var noun: String { isIssue ? "issue" : isDiscussion ? "discussion" : "pull request" }
    /// What a rule's `appliesTo` calls it.
    public var target: AutomationTarget { isDiscussion ? .discussions : isIssue ? .issues : isListOnly ? .watched : .involved }
    /// What session links, hooks and commands know it by.
    public var ref: PRRef { PRRef(repo: repo, number: number, discussion: isDiscussion) }
}

/// The last person (never a bot) to write on an open issue or discussion in a repository I own: its newest comment or reply,
/// else its opening; an empty `login` when that is nobody or not known.
public struct LastWord: Codable, Sendable, Equatable {
    public var login: String
    public var at: Date
    /// Someone else has it and it waits for my reply (`NeedReason.waitingReply`). Decided when read, which knows my logins.
    public var waits: Bool
    /// The item's `updatedAt` it was read at; a later one reads it again.
    public var seen: Date
    /// A bot opened it and no person wrote on it: such an issue waits only with `AppSettings.countBotIssues`.
    @FalseIfMissing public var botOnly = false
    public init(login: String, at: Date, waits: Bool, seen: Date, botOnly: Bool = false) {
        self.login = login; self.at = at; self.waits = waits; self.seen = seen; self.botOnly = botOnly
    }
}

/// What a pop-up showed when it was snoozed, to show it again: its events (review reminders are not in `events`, so they are
/// kept here whole) and when.
public struct SnoozedPopup: Codable, Sendable, Equatable {
    public var at: Date
    public var events: [PREvent]
    public init(at: Date, events: [PREvent]) { self.at = at; self.events = events }
}

/// A Bool that decodes as false when its key is missing, so state files from before the field still load.
@propertyWrapper
public struct FalseIfMissing: Codable, Sendable, Equatable {
    public var wrappedValue: Bool
    public init(wrappedValue: Bool) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Bool.self) }
    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

extension KeyedDecodingContainer {
    /// Picked by the synthesized `init(from:)` over the generic `decode`: a missing key is false, not an error.
    func decode(_ type: FalseIfMissing.Type, forKey key: Key) throws -> FalseIfMissing {
        try decodeIfPresent(type, forKey: key) ?? FalseIfMissing(wrappedValue: false)
    }
}

public enum EventKind: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case comment, mentioned, reviewApproved, reviewChangesRequested, reviewCommented, reviewRequested, assigned, newCommits,
         ciPassed, ciFailed, readyForReview, convertedToDraft, merged, closed, reopened, reviewDismissed, retitled, labeled, reviewReminder,
         conflicts, readyToMerge, reminder, issueOpened, discussionOpened, answered, pullOpened
}

extension EventKind {
    /// Settings label and panel kind word; also `{event_label}` and `pullping hook kinds`.
    public var label: String {
        switch self {
        case .comment: "Comment added"
        case .mentioned: "Mentioned"
        case .reviewApproved: "Review approved"
        case .reviewChangesRequested: "Changes requested"
        case .reviewCommented: "Review comments"
        case .reviewRequested: "Review requested"
        case .assigned: "Assigned to me"
        case .newCommits: "New commits"
        case .ciPassed: "CI passed"
        case .ciFailed: "CI failed"
        case .readyForReview: "Ready for review"
        case .convertedToDraft: "Converted to draft"
        case .merged: "Merged"
        case .closed: "Closed"
        case .reopened: "Reopened"
        case .reviewDismissed: "Review dismissed"
        case .retitled: "Title changed"
        case .labeled: "Labels changed"
        case .reviewReminder: "Reminder: review requested"
        case .conflicts: "Conflicts"
        case .readyToMerge: "Ready to merge"
        case .reminder: "Reminder"
        case .issueOpened: "New issue"
        case .discussionOpened: "New discussion"
        case .answered: "Answer marked"
        case .pullOpened: "New pull request"
        }
    }
}

public struct PREvent: Identifiable, Codable, Sendable, Equatable {
    /// GitHub node id, or "ci:<oid>:<state>", "head:<oid>", "conflict:<oid>", "ready:<oid>", "rr:<login>:<date>", "assign:<login>:<date>", "reminder:<date>",
    /// "remind:<date>" (Remind Me), "opened:<item id>" (`issueOpened`, `discussionOpened`, `pullOpened`), "reply:<node id>" (a reply to a
    /// discussion comment), "answered:<comment id>", "closed:<date>", "reopened:<date>" (discussions).
    /// Unique per PR only: key lists that mix PRs by `prID` + `id`.
    public let id: String
    public var prID: String
    public var kind: EventKind
    public var actor: String
    public var at: Date
    public var summary: String  // ≤ 120 chars, first line of the body
    /// The summary of a review request to my team when GitHub did not say which.
    static let unknownTeam = "via team (name unknown)"
    public var url: URL?
    /// Silent: my own action, or seeded history of a newly tracked PR. Never notified, never unread.
    public var isOwn: Bool
    /// true = part of a newly tracked pull request's silent seeded history (`isOwn` too), which the activity log skips.
    /// nil otherwise, so state files only grow on those.
    public var seeded: Bool?
    /// true = by a GitHub App (a bot) or CI's result (`ciPassed`, `ciFailed`): no person. With `AppSettings.ignoreBots` such an
    /// event is silent (`isOwn` too). nil otherwise, so state files only grow on those.
    public var bot: Bool?
    /// true = by a bot, where `ignoreBots` does not silence it (a push, a merge, a label): quiet on what I only watch. nil otherwise.
    public var app: Bool?
    /// The body as plain text, ≤ 400 chars (`PopupText.excerpt`; a mention's paragraph naming me first): the pop-up's quote.
    /// nil for events without text, and on events from before 0.11.0 (the pop-up then shows `summary`).
    public var excerpt: String?
    /// The file a review's inline comment is on, when the review has no text of its own ("in a review on <path>").
    public var path: String?

    public init(id: String, prID: String, kind: EventKind, actor: String, at: Date, summary: String, url: URL?, isOwn: Bool) {
        self.id = id; self.prID = prID; self.kind = kind; self.actor = actor
        self.at = at; self.summary = summary; self.url = url; self.isOwn = isOwn
    }
}

public struct TrackedState: Codable, Sendable, Equatable {
    public var prs: [String: TrackedPR] = [:]
    public var ignoredIDs: Set<String> = []
    public var baselinedAccounts: Set<UUID> = []
    /// Accounts whose issues have had their silent first sync; nil in files from before issue tracking.
    public var baselinedIssueAccounts: Set<UUID>?
    public var lastPollAt: [UUID: Date] = [:]
    /// Per account, watch pattern → when PullPing first polled it (`IssueWatch.since`); nil in files from before.
    public var watchedSince: [UUID: [String: Date]]?
    /// The same two for discussions, which are switched on apart from issues (`AppSettings.trackDiscussions`).
    public var baselinedDiscussionAccounts: Set<UUID>?
    public var discussionsSince: [UUID: [String: Date]]?
    /// The last poll that read all of an account's changed discussions: apart from `lastPollAt`, since they can fail alone.
    public var discussionsPolledAt: [UUID: Date]?
    /// `watchedSince` for pull requests (`AppSettings.trackPullRequests`); nil while that is off.
    public var pullsSince: [UUID: [String: Date]]?
    /// Muted repositories, `owner/name` lowercased (`RepoMute`); nil in files from before.
    public var mutedRepos: Set<String>?
    public init() {}
}
