import Foundation

/// A push to a stack of pull requests moves all of them at once: their automatic review runs are held until the pushes go quiet,
/// then become one run. A stack is read from branches alone: one pull request's base is another's head.
public enum Stacks {
    /// How long after the stack's newest event its run starts, and the longest a busy stack can put it off.
    public static let quiet: TimeInterval = 3 * 60
    public static let limit: TimeInterval = 15 * 60

    /// Pull request id → its stack, for open pull requests of one repository and author chained by base = head branch (two or
    /// more), without those tracked only because of the watch list. The default branch chains nothing: a release pull request from it would otherwise join everything based on it.
    public static func keys(_ prs: [String: TrackedPR]) -> [String: String] {
        func branch(_ pr: TrackedPR, _ name: String) -> String { "\(pr.repo.lowercased())\n\(pr.authorLogin.lowercased())\n\(name)" }
        let open = prs.values.filter { $0.state == .open && $0.isPullRequest && !$0.isListOnly }
        let heads = Dictionary(open.compactMap { pr in pr.headRef.map { (branch(pr, $0), pr.id) } }, uniquingKeysWith: min)
        var parent: [String: String] = [:]
        func root(_ id: String) -> String { parent[id].map(root) ?? id }
        for pr in open.sorted(by: { $0.id < $1.id }) {
            guard let base = pr.baseRef, base != pr.defaultBranch, let below = heads[branch(pr, base)] else { continue }
            let (a, b) = (root(pr.id), root(below))
            if a != b { parent[max(a, b)] = min(a, b) }
        }
        let grouped = Dictionary(grouping: open.map(\.id), by: root).filter { $0.value.count > 1 }
        return Dictionary(uniqueKeysWithValues: grouped.flatMap { key, ids in ids.map { ($0, key) } })
    }

    /// A rule or hook that reviews in a session: it runs on new commits or review requests. (A background review ends in a draft.)
    public static func reviews(_ a: Automation) -> Bool {
        a.backgroundAction == nil && !a.kinds.isDisjoint(with: [.newCommits, .reviewRequested])
    }

    /// An automatic run a stack holds: a review rule's, on new commits or a review request.
    public static func holds(_ a: Automation, _ event: PREvent) -> Bool {
        reviews(a) && [.newCommits, .reviewRequested, .readyForReview].contains(event.kind)
    }

    /// Adds `run`, replacing the held one for the same automation and pull request but keeping when the holding began.
    public static func adding(_ run: WaitingRun, to list: [WaitingRun]) -> [WaitingRun] {
        var run = run
        if let old = list.first(where: { $0.automationID == run.automationID && $0.event.prID == run.event.prID }) { run.since = old.since }
        return WaitingRun.adding(run, to: list)
    }

    /// Pull requests under this one in its stack.
    static func depth(_ pr: TrackedPR, _ prs: [String: TrackedPR]) -> Int {
        var seen: Set<String> = [pr.id], at = pr
        while let base = at.baseRef, base != at.defaultBranch,
              let below = prs.values.first(where: { $0.repo == at.repo && $0.authorLogin == at.authorLogin && $0.headRef == base && $0.state == .open }),
              seen.insert(below.id).inserted { at = below }
        return seen.count - 1
    }

    /// Held runs whose stack went quiet (or waited `limit`): one match per stack, the others in `Match.also`, bottom first. Its
    /// rule is that of the lowest pull request on the session most of them are linked to (a tie: the newest link), else of the
    /// lowest one. At most `count` stacks start now.
    public static func release(held: [WaitingRun], prs: [String: TrackedPR], automations: [Automation],
                               runs: [RunRecord], settingsEnabled: Bool, paused: Bool, accounts: [Account], now: Date,
                               sessions: [SessionLink], count: Int)
                               -> (start: [AutomationMatcher.Match], keep: [WaitingRun], dropped: [(WaitingRun, String)]) {
        guard settingsEnabled, !paused else { return ([], held, []) }
        var keep: [WaitingRun] = [], dropped: [(WaitingRun, String)] = [], start: [AutomationMatcher.Match] = []
        var live: [(run: WaitingRun, match: AutomationMatcher.Match)] = []
        for w in held {
            guard now.timeIntervalSince(w.since) < AutomationMatcher.waitLimit else { dropped.append((w, "its session was not free for a day")); continue }
            guard let pr = prs[w.event.prID], let account = accounts.first(where: { $0.id == pr.accountID }), account.enabled,
                  !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now,
                  let a = AutomationMatcher.current(w.automationID, in: automations, now: now),
                  AutomationMatcher.matches(a, pr: pr, event: w.event, me: account.login, sessions: sessions) else {
                dropped.append((w, "no longer matches or may not run (rule off, pull request muted or gone)")); continue
            }
            if let why = AutomationMatcher.blocked(a, prID: pr.id, eventID: w.event.id, runs: runs, now: now, manual: true) { dropped.append((w, why)); continue }
            if AutomationMatcher.exhausted(runs.filter { $0.automationID == a.id && $0.prID == pr.id }, head: pr.headOID) {
                dropped.append((w, AutomationMatcher.failureReason)); continue
            }
            live.append((w, AutomationMatcher.Match(automation: a, pr: pr, event: w.event)))
        }
        let stacks = keys(prs)
        let groups = Dictionary(grouping: live) { stacks[$0.match.pr.id] ?? $0.match.pr.id }
        for (_, group) in groups.sorted(by: { $0.key < $1.key }) {
            let pushed = group.map(\.match.event.at).max()!, since = group.map(\.run.since).min()!
            let settled = now.timeIntervalSince(pushed) >= quiet || now.timeIntervalSince(since) >= limit
            // The last run on one of them was minutes ago: this push waits its turn, it is not lost.
            let cooling = group.contains { item in
                runs.contains { $0.automationID == item.run.automationID && $0.prID == item.match.pr.id && now.timeIntervalSince($0.at) < AutomationMatcher.cooldown }
            }
            guard settled, !cooling, start.count < max(1, count) else {
                let why: WaitReason = cooling ? .cooldown : .stack
                keep += group.map { var w = $0.run; w.why = why.rawValue; return w }
                continue
            }
            // One per pull request (its newest event), bottom of the stack first.
            let members = Dictionary(group.map { ($0.match.pr.id, $0.match) }, uniquingKeysWith: { $0.event.at >= $1.event.at ? $0 : $1 }).values
                .sorted { (depth($0.pr, prs), $0.pr.number) < (depth($1.pr, prs), $1.pr.number) }
            func link(_ m: AutomationMatcher.Match) -> SessionLink? { sessions.first { $0.pr.matches(m.pr) } }
            let linked = Dictionary(grouping: members.compactMap(link), by: \.sessionID)
            let chosen = linked.max { a, b in
                (a.value.count, a.value.map(\.setAt).max()!, a.key) < (b.value.count, b.value.map(\.setAt).max()!, b.key)
            }?.key
            var primary = members.first { link($0)?.sessionID == chosen } ?? members[0]
            // One run per pull request: another rule's run on it is part of this one.
            for item in group where !members.contains(where: { $0.pr.id == item.match.pr.id && $0.automation.id == item.run.automationID }) {
                dropped.append((item.run, "the stack's run covers this pull request with another rule"))
            }
            primary.also = members.filter { $0.pr.id != primary.pr.id }
            start.append(primary)
        }
        return (start, keep, dropped)
    }

    /// Before a stack's prompt: every pull request the one run covers. The rule's own prompt names only the first it was made for.
    public static func promptText(_ pulls: [(url: String, head: String)]) -> String {
        let list = pulls.map { $0.head.isEmpty ? "- \($0.url)" : "- \($0.url) (head \($0.head.prefix(12)))" }.joined(separator: "\n")
        return """
            PullPing (stack): this one run covers \(pulls.count) pull requests of a stack that moved together. Do the task below for each of them, in this order (bottom of the stack first), not only for the one it names. Before posting on one, check that the user's account has not already reviewed its head commit.
            \(list)
            """
    }
}
