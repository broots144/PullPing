import Foundation

/// Turns a refreshed snapshot into the next tracked state plus the new events. Pure.
public enum EventEngine {
    static let seenCap = 300
    static let eventCap = 50

    /// `watchedSince`: when watching the item's repository began (`IssueWatch.since`), or the last poll if later; nil = not watched.
    /// `ownLogins`: every PullPing account's login, lowercased: an issue I opened from another account is not new to me.
    /// `foundByList`: only the watch list found this pull request (`TrackedPR.foundByList`).
    /// `ignoreBots` (`AppSettings.ignoreBots`): events by a bot or CI's result are silent like my own (`PREvent.bot`).
    public static func diff(old: TrackedPR?, snapshot s: PRSnapshot, me: String, accountID: UUID,
                            inRequestedSearch: Bool, inReviewedSearch: Bool, watchedSince: Date? = nil, ownLogins: Set<String> = [],
                            ignoreBots: Bool = false, foundByList: Bool = false, now: Date) -> (pr: TrackedPR, events: [PREvent]) {
        let isNew = old == nil
        let meLower = me.lowercased()
        func mine(_ login: String?) -> Bool { login?.lowercased() == meLower }
        var pr = old ?? TrackedPR(id: s.id, accountID: accountID, firstTrackedAt: now)
        var seen = Set(pr.seenEventIDs)
        var events: [PREvent] = []

        /// `bot`: by a bot or CI (`PREvent.bot`); silent with `ignoreBots`, and its mention doesn't make me `.mentioned`.
        /// `app`: by a bot, but nothing `ignoreBots` silences (`PREvent.app`).
        /// `text`: the full body the event quotes (`PREvent.excerpt`), `path` its inline comment's file.
        func add(_ id: String, _ kind: EventKind, _ actor: String, _ at: Date, _ summary: String, _ url: URL?, silent: Bool, bot: Bool = false, app: Bool = false,
                 text: String? = nil, path: String? = nil) {
            guard seen.insert(id).inserted else { return }
            pr.seenEventIDs.append(id)
            let quiet = ignoreBots && bot
            var event = PREvent(id: id, prID: s.id, kind: kind, actor: actor, at: at, summary: String(summary.prefix(120)), url: url,
                                isOwn: silent || quiet)
            if silent && isNew { event.seeded = true }
            if bot { event.bot = true }
            if app { event.app = true }
            event.excerpt = text.flatMap { PopupText.excerpt($0, me: meLower) }
            event.path = path
            events.append(event)
            if kind == .mentioned && !mine(actor) && !quiet { pr.roles.insert(.mentioned) }
        }

        // A new issue or discussion in a repository I watch, opened by someone else after watching began (`IssueWatch.since`).
        let opened = isNew && !mine(s.authorLogin) && !ownLogins.contains(s.authorLogin.lowercased())
            ? watchedSince.flatMap { since in s.createdAt.flatMap { $0 >= since ? $0 : nil } } : nil
        if s.isIssue || s.isDiscussion, let created = opened {
            add("opened:\(s.id)", s.isDiscussion ? .discussionOpened : .issueOpened, s.authorLogin, created, firstLine(s.body), s.url,
                silent: false, bot: s.authorIsBot, text: s.body)
        }

        // Timeline. A new PR's seeded history is silent, except recent mentions of me by others.
        let nodes = s.timeline.sorted { $0.at < $1.at }
        let mergedMinutes = Set((nodes.filter { $0.type == "MergedEvent" }.map(\.at) + pr.events.filter { $0.kind == .merged }.map(\.at)).map(minute))
        let recent = now.addingTimeInterval(-86_400)
        var forcePushed = false
        // A batch shares the oldest watermark, so older nodes come back; `seen` is capped and can't be the only dedupe.
        // Discussions are read without a watermark: a new one starts with a day of history, as the refresh of an issue does.
        let floor = old.map { $0.lastSeenAt.addingTimeInterval(-60) } ?? (s.isDiscussion ? recent : .distantPast)
        for node in nodes where !seen.contains(node.id) && node.at >= floor {
            let own = mine(node.actor)
            let mentionsMe = !own && mentions(node.body + "\n" + (node.commentBody ?? ""), meLower)
            let silent = own || (isNew && !(mentionsMe && node.at > recent))
            let simple: [String: EventKind] = ["ReadyForReviewEvent": .readyForReview, "ConvertToDraftEvent": .convertedToDraft, "MergedEvent": .merged,
                                               "ReopenedEvent": .reopened, "ReviewDismissedEvent": .reviewDismissed, "Answered": .answered]
            switch node.type {
            case "IssueComment":
                add(node.id, mentionsMe ? .mentioned : .comment, node.actor, node.at, firstLine(node.body), node.url, silent: silent, bot: node.actorIsBot,
                    text: node.body)
            case "PullRequestReview":
                let kinds: [String: EventKind] = ["APPROVED": .reviewApproved, "CHANGES_REQUESTED": .reviewChangesRequested, "COMMENTED": .reviewCommented]
                guard let kind = kinds[node.reviewState ?? ""] else { continue }  // PENDING, DISMISSED (dismissal has its own event)
                let (text, path) = reviewText(node)
                add(node.id, kind, node.actor, node.at, reviewSummary(node), node.url, silent: own || isNew, bot: node.actorIsBot, text: text, path: path)
                if mentionsMe {
                    add("mention:" + node.id, .mentioned, node.actor, node.at, reviewSummary(node), node.url, silent: silent, bot: node.actorIsBot,
                        text: text, path: path)
                }
            case "ClosedEvent":
                if mergedMinutes.contains(minute(node.at)) { seen.insert(node.id); pr.seenEventIDs.append(node.id) }  // merged says it
                else { add(node.id, .closed, node.actor, node.at, node.detail.map { "as \($0)" } ?? "", s.url, silent: silent, app: node.doneByBot) }
            case "HeadRefForcePushedEvent":
                forcePushed = true
                add(node.id, .newCommits, node.actor, node.at, node.detail.map { "force-pushed \($0)" } ?? "force-pushed", s.url, silent: silent, app: node.doneByBot)
            case "RenamedTitleEvent":
                add(node.id, .retitled, node.actor, node.at, node.detail ?? "", s.url, silent: silent, app: node.doneByBot)
            case "LabeledEvent", "UnlabeledEvent":
                add(node.id, .labeled, node.actor, node.at, (node.type == "LabeledEvent" ? "added " : "removed ") + (node.detail ?? ""), s.url, silent: silent, app: node.doneByBot)
            default:
                if let kind = simple[node.type] { add(node.id, kind, node.actor, node.at, "", node.url ?? s.url, silent: silent, bot: node.actorIsBot, app: node.doneByBot) }
            }
        }

        // Snapshot diffs. Synthetic ids carry oid/login/date so they dedupe like node ids.
        let stamp = now.ISO8601Format()
        if let old {
            let headChanged = !old.headOID.isEmpty && old.headOID != s.headOID
            if headChanged && !forcePushed {
                let actor = s.headAuthorLogin ?? "someone"
                add("head:\(s.headOID)", .newCommits, actor, now, "pushed \(s.headOID.prefix(7))", s.url, silent: mine(actor),
                    app: actor.hasSuffix("[bot]"))  // a commit names its author, not an account's kind
            }
            // A new head starts over: report only once its CI settles. Open only: GitHub keeps computing a closed or merged
            // pull request's mergeability (often DIRTY once the base moves on), and nothing is left to fix there.
            let open = s.state == .open
            if open && (s.ci == .success || s.ci == .failure) && (headChanged || s.ci != old.ci) {
                let failed = s.checks.filter { $0.state == .failure }
                add("ci:\(s.headOID):\(s.ci.rawValue)", s.ci == .success ? .ciPassed : .ciFailed, "CI", now,
                    failed.map(\.name).joined(separator: ", "), failed.first?.url ?? s.url, silent: false, bot: true)
            }
            // Once per head (the id dedupes); not for a pull request already conflicted when it was last refreshed. Actor "CI" =
            // no person, as for CI events. A reopened one counts as newly conflicted (still once per head).
            if open && s.mergeState == "DIRTY" && (old.mergeState != "DIRTY" || headChanged || old.state != .open) {
                add("conflict:\(s.headOID)", .conflicts, "CI", now, "conflicts with the base branch", s.url, silent: false)
            }
            // Discussions have no timeline, and GitHub does not say who closed or reopened one: silent when it could have been me.
            if s.isDiscussion && s.state != old.state {
                let closed = s.state == .closed, at = (closed ? s.closedAt : nil) ?? s.updatedAt
                let reason = closed ? s.stateReason.map { "as " + $0.lowercased().replacingOccurrences(of: "_", with: " ") } : nil
                add("\(closed ? "closed" : "reopened"):\(at.ISO8601Format())", closed ? .closed : .reopened, "someone", at, reason ?? "", s.url,
                    silent: s.viewerMayClose || mine(s.authorLogin))
            }
        }
        let wasRequested = old?.reviewers.contains { $0.requested && mine($0.login) } ?? false
        let isRequested = s.reviewers.contains { $0.requested && mine($0.login) }
        // My team was asked and that was told without its name. Not when nothing was told: the search can list a pull request
        // before its team shows, and that team is still to be told.
        let wasTeam = old?.roles.contains(.teamReviewRequested) == true
        let lastTeam = old?.events.last { $0.kind == .reviewRequested && $0.summary.hasPrefix("via team") }?.summary
        let nameless = wasTeam && old?.requestedTeams.isEmpty == true && lastTeam == PREvent.unknownTeam
        var teams = s.requestedTeams
        if isRequested && !wasRequested {
            add("rr:\(me):\(stamp)", .reviewRequested, s.authorLogin, now, "", s.url, silent: mine(s.authorLogin))
        } else if !isRequested, inRequestedSearch,
                  // Its name was not known then, or is not now: told once, if need be without the name ("").
                  let team = s.teamsUnknown || nameless ? (wasTeam ? nil : "")
                    // A new team, or the first poll the (lagging) search confirms a team already on the PR.
                    : s.requestedTeams.first(where: { !(old?.requestedTeams ?? []).contains($0) })
                    ?? (old?.roles.contains(.teamReviewRequested) == false ? s.requestedTeams.first : nil) {
            add("rr:team/\(team):\(stamp)", .reviewRequested, s.authorLogin, now, team.isEmpty ? PREvent.unknownTeam : "via team \(team)", s.url, silent: mine(s.authorLogin))
            if team.isEmpty { teams = [] }  // `nameless` from now on
        }
        if s.assignees.contains(where: mine) && !(old?.assignees ?? []).contains(where: mine) {
            add("assign:\(me):\(stamp)", .assigned, s.authorLogin, now, "", s.url, silent: mine(s.authorLogin))
        }
        // A discussion that was there before names me in its role below, not in an alert.
        if isNew && !mine(s.authorLogin) && mentions(s.body, meLower) && (!s.isDiscussion || (s.createdAt ?? now) > recent) {
            add("body:\(s.id)", .mentioned, s.authorLogin, now, firstLine(s.body), s.url, silent: false, bot: s.authorIsBot, text: s.body)
        }

        // Roles: requested/assigned follow the snapshot, the rest only grow.
        pr.roles.subtract([.reviewRequested, .teamReviewRequested, .assigned])
        if mine(s.authorLogin) { pr.roles.insert(.author) }
        if isRequested { pr.roles.insert(.reviewRequested) } else if inRequestedSearch { pr.roles.insert(.teamReviewRequested) }  // teams can be invisible (no read:org)
        if s.assignees.contains(where: mine) { pr.roles.insert(.assigned) }
        if inReviewedSearch || s.reviewers.contains(where: { mine($0.login) && !$0.state.isEmpty }) { pr.roles.insert(.reviewer) }
        if s.timeline.contains(where: { $0.type == "IssueComment" && mine($0.actor) }) { pr.roles.insert(.commenter) }
        // No search tells which discussions involve me: the whole text does, also what is too old to be an event.
        if s.isDiscussion {
            let texts = [(s.authorLogin, s.authorIsBot, s.body)] + s.timeline.map { ($0.actor, $0.actorIsBot, $0.body) }
            if texts.contains(where: { !mine($0.0) && !(ignoreBots && $0.1) && mentions($0.2, meLower) }) { pr.roles.insert(.mentioned) }
        }

        // The same for a pull request, unless it asks something of me: that has an event of its own. First in the list, as above.
        pr.foundByList = foundByList && !s.isIssue && !s.isDiscussion
        if pr.foundByList, pr.roles.isEmpty, s.myReview == nil, let created = opened {
            add("opened:\(s.id)", .pullOpened, s.authorLogin, created, firstLine(s.body), s.url, silent: false, bot: s.authorIsBot, text: s.body)
            events.insert(events.removeLast(), at: 0)
        }

        pr.accountID = accountID
        pr.isIssue = s.isIssue
        pr.isDiscussion = s.isDiscussion
        pr.category = s.category
        pr.answered = s.answered
        pr.stateReason = s.stateReason
        pr.repo = s.repo
        pr.number = s.number
        pr.title = s.title
        pr.url = s.url
        pr.authorLogin = s.authorLogin
        pr.isDraft = s.isDraft
        pr.state = s.state
        pr.reviewDecision = s.reviewDecision
        pr.mergeState = s.mergeState
        pr.ci = s.ci
        pr.checks = s.checks
        pr.headOID = s.headOID
        pr.headRef = s.headRef
        pr.baseRef = s.baseRef
        pr.defaultBranch = s.defaultBranch
        pr.reviewers = s.reviewers
        pr.requestedTeams = teams
        pr.assignees = s.assignees
        pr.myReview = s.myReview
        pr.autoMerge = s.autoMerge
        pr.updatedAt = s.updatedAt
        pr.closedAt = s.closedAt
        pr.createdAt = s.createdAt ?? pr.createdAt
        // Ready to merge with no event of its own: mergeStateStatus was still UNKNOWN when CI passed or the approval came (GitHub
        // computes it lazily), or a blocking review went away. Not when this refresh's CI or approval event already says it
        // (one silenced by `ignoreBots` doesn't).
        if let old, Attention.bucket(old) != .merge, Attention.bucket(pr) == .merge,
           !events.contains(where: { [.ciPassed, .reviewApproved].contains($0.kind) && !$0.isOwn }) {
            // Once per head, by design: GitHub's merge state flickers through UNKNOWN on the same commit, and a second panel
            // each time would be noise. Mergeable again after a block on the same commit stays in the list, without a panel.
            add("ready:\(s.headOID)", .readyToMerge, "CI", now, "", s.url, silent: false)
        }
        pr.lastSeenAt = ([pr.lastSeenAt, s.updatedAt] + nodes.map(\.at)).max()!
        pr.seenEventIDs = Array(pr.seenEventIDs.suffix(seenCap))
        pr.events = Array((pr.events + events).suffix(eventCap))
        Attention.endDismissal(&pr, by: events, ownLogins: ownLogins)
        return (pr, events)
    }

    /// `@login` as a whole word, case-insensitive (logins are letters, digits and hyphens).
    static func mentions(_ text: String, _ login: String) -> Bool {
        let pattern = "(?<![A-Za-z0-9_-])@" + NSRegularExpression.escapedPattern(for: login) + "(?![A-Za-z0-9_-])"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// First non-empty line, trimmed, ≤ 120 chars, markdown kept raw.
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return String((line ?? "").prefix(120))
    }

    /// Review body; an empty body shows the first inline comment ("path: text (+N more)"), which is how a reply in a thread arrives.
    static func reviewSummary(_ node: TimelineNode) -> String {
        let body = firstLine(node.body)
        guard body.isEmpty, let path = node.commentPath else { return body }
        let more = node.commentCount > 1 ? " (+\(node.commentCount - 1) more)" : ""
        return "\(path): \(firstLine(node.commentBody ?? ""))".prefix(120 - more.count) + more
    }

    /// A review's text for its excerpt: its body, else its first inline comment ("(+N more)") and that comment's file.
    static func reviewText(_ node: TimelineNode) -> (text: String, path: String?) {
        guard firstLine(node.body).isEmpty, let path = node.commentPath else { return (node.body, nil) }
        return ((node.commentBody ?? "") + (node.commentCount > 1 ? "\n(+\(node.commentCount - 1) more)" : ""), path)
    }

    static func minute(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 60) }
}
