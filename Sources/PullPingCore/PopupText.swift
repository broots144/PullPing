import Foundation

/// A pop-up's words, pure: GitHub markdown cleaned to plain text (`excerpt`), who did it where (`context`), and a sentence per
/// notification type (`sentence`). `PREvent.summary` stays as it is: ntfy, agent prompts and the CLI read it.
public enum PopupText {
    static let excerptCap = 400

    /// Plain text from GitHub markdown: links read as their words, no images, HTML, `**`, headers, rules or code fences, and a
    /// bot's "—— View job" link gone. One line per paragraph, empty lines dropped.
    public static func clean(_ markdown: String) -> String {
        var text = markdown
        let rules: [(String, String)] = [
            (#"<!--[\s\S]*?-->"#, ""),                 // HTML comments (bot metadata)
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),            // images
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),         // links → their words
            (#"[ \t]*—+[ \t]*View (job|run)\b"#, ""),  // a bot's job link, once it is words
            (#"</?(details|summary|sub|sup|br|p|div|span|img|b|i|em|strong|kbd|code|pre|a|table|tr|td|th|ul|ol|li|h[1-6])\b[^>\n]*>"#, ""),  // HTML tags, not Array<String>
            (#"(?m)^[ \t]*```[^\n]*$"#, ""),           // code fences
            (#"`([^`\n]+)`"#, "$1"),                   // inline code
            (#"(?m)^[ \t]*([-*_])([ \t]*\1){2,}[ \t]*$"#, ""),  // rules (---, ***)
            (#"\*\*|__"#, ""),                         // bold
            (#"(?m)^[ \t]*#{1,6}[ \t]*"#, ""),         // headers
            (#"(?m)^[ \t]*>[ \t]?"#, ""),              // quote marks
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// `clean`, the paragraphs joined into one text of at most 400 characters. With `me`, the first paragraph after the opening
    /// one that names `@me` comes first (a bot's "finished @me's task" opener is not what it asks); nil when nothing is left.
    public static func excerpt(_ markdown: String, me: String? = nil) -> String? {
        var paragraphs = clean(markdown).components(separatedBy: "\n").filter { !$0.isEmpty }
        if let me, let hit = paragraphs.indices.dropFirst().first(where: { EventEngine.mentions(paragraphs[$0], me) }) {
            paragraphs.insert(paragraphs.remove(at: hit), at: 0)
        }
        let text = paragraphs.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return text.count > excerptCap ? String(text.prefix(excerptCap - 1)) + "…" : text
    }

    /// Where it was said: "in a comment", "in a review on src/App.swift", "in the PR description"; nil for events that say
    /// nothing (CI, pushes, requests).
    public static func place(_ event: PREvent, pr: TrackedPR) -> String? {
        let review = "in a review" + (event.path.map { " on \($0)" } ?? "")
        switch event.kind {
        case .reviewApproved, .reviewChangesRequested, .reviewCommented: return review
        case .comment: return reply(event) ? "in a reply" : "in a comment"
        case .mentioned:
            if event.id.hasPrefix("mention:") { return review }
            if event.id.hasPrefix("body:") { return pr.isPullRequest ? "in the PR description" : "in the \(pr.noun)" }
            return reply(event) ? "in a reply" : "in a comment"
        default: return nil
        }
    }

    /// A reply to a discussion comment, not a comment of its own.
    static func reply(_ event: PREvent) -> Bool { event.id.hasPrefix("reply:") }

    /// "claude mentioned you in a comment", "sam requested changes in a review on api/limits.go"; nil when there is no
    /// person or no text (CI, pushes, requests, a new issue).
    public static func context(_ event: PREvent, pr: TrackedPR) -> String? {
        guard event.actor != "CI", let place = place(event, pr: pr) else { return nil }
        let what: String = switch event.kind {
        case .mentioned: "mentioned you"
        case .reviewChangesRequested: "requested changes"
        case .reviewApproved: "approved"
        default: "commented"
        }
        if event.kind == .comment { return "\(event.actor) \(reply(event) ? "replied" : "commented")" }
        return "\(event.actor) \(what) \(place)"
    }

    /// One sentence for the types whose text is not someone's words: who asked for my review, which checks failed, what is
    /// ready, how long a review waited. nil = show the event's own text (`excerpt`, else `summary`).
    public static func sentence(_ event: PREvent, reason: NeedReason?, pr: TrackedPR, now: Date) -> String? {
        let reviewed = pr.myReview?.submittedAt.map { " (you reviewed \(age($0, now: now)) ago)" } ?? ""
        switch event.kind {
        case .reviewRequested:
            if event.summary == PREvent.unknownTeam { return "\(event.actor) asked your team to review" }
            if event.summary.hasPrefix("via team ") { return "\(event.actor) asked team \(event.summary.dropFirst(9)) to review" }
            return reason == .reReview ? "\(event.actor) asked you to review again\(reviewed)" : "\(event.actor) asked you to review"
        case .newCommits where reason == .reReview:
            return "\(event.actor) \(event.summary.isEmpty ? "pushed" : event.summary) after your review\(reviewed)"
        case .reviewDismissed where reason == .reReview:
            return "\(event.actor) dismissed your review"
        case .ciFailed:
            var failed = pr.checks.filter { $0.state == .failure }.map(\.name)
            if failed.isEmpty { failed = event.summary.components(separatedBy: ", ").filter { !$0.isEmpty } }
            switch failed.count {
            case 0: return "CI failed"
            case 1: return "\(failed[0]) failed"
            default:
                return "\(failed.count) checks failed: " + (failed.prefix(3) + (failed.count > 3 ? ["+\(failed.count - 3)"] : [])).joined(separator: " · ")
            }
        case .conflicts:
            return "Conflicts with the base branch"
        case .readyToMerge, .reviewApproved, .ciPassed:
            if event.kind == .ciPassed && reason == .update { return "CI passed" }
            guard reason == .readyToMerge else { return nil }
            let approvers = pr.reviewers.filter { $0.state == "APPROVED" }.map(\.login)
            let passed = pr.checks.filter { $0.state == .success }.count
            let parts = [approvers.isEmpty ? nil : "Approved by " + approvers.joined(separator: ", "),
                         pr.checks.isEmpty ? nil : "\(passed) of \(pr.checks.count) checks passed"].compactMap { $0 }
            return parts.isEmpty ? "Approved and all checks passed" : parts.joined(separator: " · ")
        case .assigned:
            return "\(event.actor) assigned you"
        case .reviewReminder:
            let r = Reminders.reason(pr) ?? .toReview
            if r == .reReview { return "Still waiting on your re-review" }
            let waited = age(Reminders.requested(pr, r), now: now)
            return "Still waiting on \(r == .teamToReview ? "your team's" : "your") review — requested \(waited) ago by \(pr.authorLogin)"
        case .merged: return "\(event.actor) merged it"
        case .closed where !pr.isPullRequest: return "\(event.actor) closed it" + (event.summary.isEmpty ? "" : " \(event.summary)")
        case .closed: return "\(event.actor) closed it without merging"
        case .reopened: return "\(event.actor) reopened it"
        case .answered: return "\(event.actor) marked an answer"
        case .newCommits: return "\(event.actor) \(event.summary.isEmpty ? "pushed" : event.summary)"
        case .retitled: return "\(event.actor) renamed it" + (event.summary.isEmpty ? "" : " to “\(event.summary)”")
        case .labeled: return "\(event.actor) \(event.summary.isEmpty ? "changed the labels" : event.summary)"
        case .readyForReview: return "\(event.actor) marked it ready for review"
        case .convertedToDraft: return "\(event.actor) turned it back into a draft"
        case .reviewDismissed: return "\(event.actor) dismissed a review"
        default: return nil
        }
    }

    /// The pop-up's "Next:" line: what the item needs from me now. "Nothing to do" for a merge or close shown without a
    /// reason (an automation offer); nil for other reasonless updates (their Run button is the next step). On a merged or
    /// closed item the words say so ("Read and reply (already closed)").
    public static func next(_ event: PREvent, reason: NeedReason?, pr: TrackedPR) -> String? {
        let step: String
        switch reason {
        case .toReview: step = "Review it"
        case .reReview: step = "Review what changed since your review"
        case .teamToReview: step = "Review it, or leave it to your team"
        case .changesRequested: step = "Address the review, then push"
        case .ciFailed: step = "Fix the failing checks, then push"
        case .conflicts: step = "Update the branch and resolve the conflicts"
        case .toTriage: step = "Triage it: label, reply or close"
        case .mentioned: step = "Reply if it needs you"
        case .assigned: step = "Take it on, or hand it to someone else"
        case .newComments:  // my own open question in a category that takes answers can be settled from here
            step = pr.isDiscussion && pr.answered == false && pr.roles.contains(.author) ? "Reply or mark an answer" : "Read and reply"
        case .readyToMerge: step = "Merge it"
        case .reminder: step = "Pick it up again"
        case .waitingReply: step = "Reply, or close it"
        case .update, nil:
            switch event.kind {
            case .merged: return "Nothing to do"
            case .closed: return pr.isPullRequest ? "Nothing to do; reopen it if the change is still needed" : "Nothing to do"
            case .answered: return "Nothing to do"
            default: return reason == nil ? nil : "Take a look"
            }
        }
        switch pr.state {
        case .open: return step
        case .merged: return step + " (already merged)"
        case .closed: return step + " (already closed)"
        }
    }

    /// A pull request closed without merging says so; otherwise the kind's label ("Merged", "Closed" for an issue).
    public static func kindTitle(_ event: PREvent, pr: TrackedPR) -> String {
        event.kind == .closed && pr.isPullRequest ? "Closed without merging" : event.kind.label
    }

    /// "now", "4 min", "2 h", "3 d".
    public static func age(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return minutes < 1 ? "now" : minutes < 60 ? "\(minutes) min" : minutes < 1440 ? "\(minutes / 60) h" : "\(minutes / 1440) d"
    }
}
