import Foundation

/// What an agent run is about, from the `NeedReason` of the pull request: picks the task text that fills a prompt's `{task}`
/// (Settings → Automations → Prompts, `pullping prompts`).
public enum Scenario: String, CaseIterable, Codable, Sendable, Identifiable {
    case review, reReview, changesRequested, comments, ciFailed, conflicts, readyToMerge, assigned, issueTriage, newPullRequest, discussion, general

    public var id: String { rawValue }

    /// Settings and `{scenario_label}`.
    public var label: String {
        switch self {
        case .review: "Review requested"
        case .reReview: "Re-review"
        case .changesRequested: "Changes requested"
        case .comments: "New comments or a mention"
        case .ciFailed: "CI failed"
        case .conflicts: "Conflicts or behind base"
        case .readyToMerge: "Ready to merge"
        case .assigned: "Assigned to me"
        case .issueTriage: "New issue"
        case .newPullRequest: "New pull request in a watched repository"
        case .discussion: "Discussion activity"
        case .general: "Anything else"
        }
    }

    /// Team review shares `review`, a mention shares `comments`; no reason = `general`.
    public init(_ reason: NeedReason?) {
        switch reason {
        case .toReview, .teamToReview: self = .review
        case .reReview: self = .reReview
        case .changesRequested: self = .changesRequested
        case .newComments, .mentioned: self = .comments
        case .ciFailed: self = .ciFailed
        case .conflicts: self = .conflicts
        case .readyToMerge: self = .readyToMerge
        case .assigned: self = .assigned
        case .toTriage: self = .issueTriage
        case .reminder, .waitingReply, .update, nil: self = .general
        }
    }

    /// The highest-priority reason among `events` (a panel's, a rule's triggering event), else the pull request's own
    /// (`Attention.needReason`: menus, `pullping run`, `session resume`), else `general`. An update asks nothing, so it leaves the
    /// pull request's own. A discussion has one scenario, whatever
    /// the reason: every other text is about a pull request or an issue.
    public static func derive(events: [PREvent], pr: TrackedPR) -> Scenario {
        if pr.isDiscussion { return .discussion }
        let rank = { (r: NeedReason) in NeedReason.allCases.firstIndex(of: r) ?? NeedReason.allCases.count }
        let reason = events.compactMap { Notify.reason($0, pr: pr, updates: UpdateRules(kinds: [])) }.min { rank($0) < rank($1) } ?? Attention.needReason(pr)
        // One I only watch: nobody asked me anything, so its opening is what it is about, also for a run by hand.
        if reason == nil, pr.isListOnly, events.isEmpty || events.contains(where: { $0.kind == .pullOpened }) { return .newPullRequest }
        return Scenario(reason)
    }

    /// `{resume_note}` when the earlier session gets the event, resumed or pushed (empty for a new session).
    public static let resumeNote = "This is the session that worked on this {item} before; start from what changed since your last turn."

    /// `{session_life_note}`: what the session does when a round ends.
    public static let sessionLife = "When a round on this {item} ends: if more is expected within about 10 minutes (CI you started, someone replying right now), stay open; new activity arrives in this session by itself. If the {item} is merged or closed, or nothing more can come to this session, remove the branch checkouts and worktrees you made for it and end the session. Otherwise keep your local work as it is, make sure `pullping session show --pr {pr_url}` lists this session, and end the session or leave it open, whichever your setup prefers: PullPing delivers the next event to it while it is open and reopens it when it is closed. If you can set yourself a reminder, look at the {item} once a day and clean up when it is merged or closed. New activity that arrives while you work is read at once; new commits mean you continue on the newest commit."

    /// Before the built-in session life note in a run the user started with a click.
    public static let startedByHand = "Someone started this run with a click and waits in this session: when the round ends, tell them in a few lines what you found, what you did and what is left, also when there was nothing to do, and stay open for the answer. What follows about ending the session is for rounds that start by themselves."

    /// Takes the `{resume_note}` place in a Handle with Another Session run (`TakeOver`).
    public static let takeOver = "The session that handled this {item} before could not be reached or resumed: \"{lost_session_name}\" (id {lost_session_id}, {lost_agent}, launch folder {lost_session_dir}). Reason: {lost_reason}. You are a new session that takes this over. First try that session once more: run `pullping live retry --pr {pr_url}`; when it prints `delivered` or `resumed`, that session took the event after all: stop here. When it prints `unreachable`, read that session's history ({lost_transcript}) to learn what it already did and posted, do not repeat that, link this session to the {item} (`pullping session set --pr {pr_url} --session <this session's id> --agent {lost_agent} --name \"<this session's name>\"`) and do the task below."

    /// The built-in task texts: explain and propose, then wait for my OK. Tool-neutral (the frame names the commands).
    public var builtIn: String {
        switch self {
        case .review:
            "I was asked to review this pull request. Read the description, the whole diff and the code around it where needed. Give me: what it does in three lines; findings by severity, each with file and line; your verdict (approve, request changes or comment). Do not post anything on GitHub: draft the review and wait for my OK."
        case .reReview:
            "I reviewed this pull request before and it changed since (my review was on commit {reviewed_sha}; when that commit is gone, use the commits pushed after my review). Show me what changed, whether each of my earlier comments was addressed, and anything new that needs a comment. Do not post anything on GitHub: draft the review and wait for my OK."
        case .changesRequested:
            "A reviewer requested changes on my pull request. Read every review and open thread, starting at {event_url}. For each request: explain it in one or two lines, say whether you agree, and propose the fix. Then stop and ask me which fixes to make. Do not push or reply on GitHub before I say so."
        case .comments:
            "There are new comments or a mention for me, starting at {event_url}. For each one: explain what is asked, and propose a code change or a reply. Then stop and ask me what to do. Do not push or post before I say so."
        case .ciFailed:
            "CI failed on my pull request at {head_sha}. Find the failing checks, read the failing job's log and tell me the root cause in a few lines. Propose the smallest fix; when the failure is flaky or unrelated to my change, say that instead. Change code only after I agree; do not push before I say so."
        case .conflicts:
            "My pull request conflicts with its base branch or is behind it. Show me which files conflict and why, and how you would resolve each. Resolve locally only after I agree, with the method this repository uses (merge or rebase). Never force-push without asking."
        case .readyToMerge:
            "My pull request is approved and its checks pass. Do a last check: open threads, leftover TODOs or debug code in the diff, a stale title or description, the repository's merge method. Report what you find. Do not merge."
        case .assigned:
            "This was assigned to me. Read it and its discussion, find the code it is about, and give me a short plan: what is asked, where the change goes, open questions. Do not change code before I agree."
        case .issueTriage:
            "Someone opened this issue in a repository I maintain. Read it and its discussion (in a terminal: `gh issue view {pr_number} --repo {repo} --comments`), look for duplicates among open and closed issues when you can search them, and find the code it is about. Tell me: what is asked or reported, in three lines; whether it is a bug, a feature request, a question or spam; what is missing to act on it; the labels you would add; then a reply I could post. Do not comment, label, assign or close anything on GitHub: draft the reply and wait for my OK."
        case .newPullRequest:
            "Someone opened this pull request in a repository I follow. Read the description, the diff and the code around it where needed. Tell me what it does in three lines and what could go wrong, each point with file and line, and write a draft comment for me. Do not post anything on GitHub."
        case .discussion:
            "Someone wrote in this discussion in a repository I follow. Read it and its replies (in a terminal: `gh api graphql`; `gh pr view` and `gh issue view` don't read discussions, and a pull request or issue can have the same number), check the code or docs it is about, and write a draft reply for me. Do not post anything on GitHub."
        case .general:
            "Work out what this needs from me and tell me. Ask before you change, push or post anything."
        }
    }

    /// A task text's limit (`pullping prompts set`, the Prompts editor).
    public static let maxTaskLength = 4000
}
