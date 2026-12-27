import Foundation

extension GitHubClient {
    static let refreshBatch = 20
    static let maxTimelinePages = 10

    /// Full refresh of ≤ 20 PRs or issues (the caller batches); one with more timeline gets follow-up calls alone.
    /// Null nodes are skipped (the next `stamps` call drops them). `known`: what is stored
    /// (`fillCommitDetails`, which can leave one out until the next poll, and `fillTeams`).
    public func refresh(_ ids: [String], since: Date?, known: [String: TrackedPR] = [:]) async throws -> [PRSnapshot] {
        let since: Any = since?.ISO8601Format() ?? NSNull()
        let data: NodesData<RawPR> = try await run(GraphQL.refresh, ["ids": ids, "since": since])
        let teamsRefused = teamsRefused
        var result: [PRSnapshot] = []
        for raw in data.nodes.compactMap({ $0 }) {
            var snapshot = Self.snapshot(raw)
            guard await fillCommitDetails(&snapshot, raw, old: known[raw.id]) else {
                held.insert(raw.id)
                continue
            }
            if teamsRefused { await fillTeams(&snapshot, raw, old: known[raw.id]) }
            var pageInfo = raw.timelineItems.pageInfo, pages = 1
            // shortcut: stops after 500 timeline items per PR per poll; raise maxTimelinePages if PRs get busier.
            while pageInfo.hasNextPage, let cursor = pageInfo.endCursor, pages < Self.maxTimelinePages {
                let more: NodesData<RawPR> = try await run(GraphQL.refresh, ["ids": [raw.id], "since": since, "after": cursor])
                guard let next = more.nodes.first ?? nil else { break }
                snapshot.timeline += Self.snapshot(next).timeline
                pageInfo = next.timelineItems.pageInfo
                pages += 1
            }
            result.append(snapshot)
        }
        return result
    }

    static func snapshot(_ raw: RawPR, now: Date = Date()) -> PRSnapshot {
        var s = PRSnapshot(id: raw.id)
        s.repo = raw.repository.nameWithOwner
        s.number = raw.number
        s.title = raw.title
        s.url = raw.url
        s.authorLogin = raw.author?.login ?? "ghost"
        s.authorIsBot = raw.author?.isBot ?? false
        s.body = raw.body
        s.isIssue = raw.__typename == "Issue"
        s.isDraft = raw.isDraft ?? false
        s.state = raw.merged == true ? .merged : PRState(rawValue: (raw.state ?? raw.issueState ?? "").lowercased()) ?? .open
        s.stateReason = raw.stateReason
        s.reviewDecision = raw.reviewDecision
        s.mergeState = raw.mergeStateStatus ?? ""
        s.updatedAt = raw.updatedAt
        s.closedAt = raw.closedAt ?? raw.mergedAt
        s.createdAt = raw.createdAt
        s.headOID = raw.headRefOid ?? ""
        s.headRef = raw.headRefName
        s.baseRef = raw.baseRefName
        s.defaultBranch = raw.repository.defaultBranchRef?.name
        let commit = raw.commits?.items.first?.commit
        s.headAuthorLogin = commit?.author?.user?.login ?? commit?.author?.name
        s.ci = CIState(rollup: raw.statusCheckRollup?.state)
        let contexts = raw.statusCheckRollup?.contexts.items ?? []
        var checks = contexts.map { (check: $0, state: $0.ciState) }
        // GitHub's state counts a cancelled check as a failure even when a newer run replaced it. Corrected only when every check
        // was read and says how it ended (not STALE): another one may have failed.
        if s.ci == .failure, contexts.count == raw.statusCheckRollup?.contexts.totalCount,
           contexts.contains(where: { $0.conclusion == "CANCELLED" }), !contexts.contains(where: { $0.conclusion == "STALE" }) {
            checks = RawPR.Context.settle(contexts, now: now)
            let states = checks.map(\.state)
            s.ci = states.contains(.failure) ? .failure : states.contains(.pending) ? .pending : .success
        }
        let ends = contexts.map { $0.completedAt ?? $0.createdAt }
        s.ciEndedAt = ends.contains(nil) || ends.count != raw.statusCheckRollup?.contexts.totalCount ? nil : ends.compactMap { $0 }.max()
        s.checks = checks.map { c, state in
            CheckSummary(name: c.name ?? c.context ?? "", state: state, url: (c.detailsUrl ?? c.targetUrl).flatMap(URL.init(string:)))
        }
        let requested = raw.reviewRequests?.items.compactMap(\.requestedReviewer) ?? []
        let requestedUsers = requested.compactMap(\.login)
        s.requestedTeams = requested.compactMap(\.slug)
        func summary(_ review: RawPR.Review) -> ReviewSummary? {
            review.author.map { ReviewSummary(login: $0.login, state: review.state, submittedAt: review.submittedAt,
                                              requested: requestedUsers.contains($0.login), commitOID: review.commit?.oid) }
        }
        // Deciding reviews first, as GitHub's reviewer list: a later comment-only review must not hide a change request.
        let opinionated = raw.latestOpinionatedReviews?.items ?? []
        s.reviewers = opinionated.compactMap(summary)
        s.reviewers += (raw.latestReviews?.items.compactMap(summary) ?? []).filter { r in !s.reviewers.contains { $0.login == r.login } }
        s.reviewers += requestedUsers.filter { login in !s.reviewers.contains { $0.login == login } }
            .map { ReviewSummary(login: $0, state: "", submittedAt: nil, requested: true) }
        // The viewer's own entry among the deciding reviews, else their latest review (a pending one doesn't count yet).
        if let viewer = raw.viewerLatestReview, let login = viewer.author?.login, login.lowercased() != s.authorLogin.lowercased() {
            let mine = opinionated.first { $0.author?.login == login } ?? (viewer.state == "PENDING" ? nil : viewer)
            s.myReview = mine.map { MyReview(state: $0.state, commitOID: $0.commit?.oid, submittedAt: $0.submittedAt) }
        }
        s.autoMerge = s.isIssue ? nil : raw.isInMergeQueue == true || raw.autoMergeRequest != nil
        s.assignees = raw.assignees.items.map(\.login)
        s.timeline = raw.timelineItems.nodes?.compactMap { $0.flatMap(timelineNode) } ?? []
        return s
    }

    /// Nil for nodes without an id or a date (a pending review has no `submittedAt`).
    static func timelineNode(_ item: RawPR.Item) -> TimelineNode? {
        guard let id = item.id, let at = item.createdAt ?? item.submittedAt else { return nil }
        let comment = item.comments?.nodes?.first ?? nil
        return TimelineNode(id: id, type: item.__typename, at: at, actor: (item.author ?? item.actor)?.login ?? "ghost",
                            body: item.body ?? "", url: item.url.flatMap(URL.init(string:)), reviewState: item.state,
                            commentCount: item.comments?.totalCount ?? 0, commentPath: comment?.path, commentBody: comment?.body,
                            detail: item.afterCommit?.abbreviatedOid ?? item.currentTitle ?? item.label?.name
                                ?? item.stateReason.map { $0.lowercased().replacingOccurrences(of: "_", with: " ") },
                            actorIsBot: item.author?.isBot ?? false, doneByBot: item.actor?.isBot ?? false)
    }
}

extension RawPR.Context {
    /// How long a cancelled check waits for its own run to end (a job that timed out is cancelled too: no longer than this), and
    /// then for the run that replaces it to get its first check.
    static let cancellingLimit: TimeInterval = 900, replacementDelay: TimeInterval = 120

    var ciState: CIState { __typename == "CheckRun" ? CIState(conclusion: conclusion) : CIState(rollup: state) }

    /// The checks that count, with their states. A cancelled one is dropped once a newer run (same workflow, same trigger) has it
    /// again, and is pending while that can still happen.
    static func settle(_ all: [Self], now: Date) -> [(check: Self, state: CIState)] {
        all.compactMap { check in
            guard check.conclusion == "CANCELLED", let run = check.checkSuite?.workflowRun else { return (check, check.ciState) }
            let runs = all.filter { $0.checkSuite?.workflowRun?.workflow.id == run.workflow.id && $0.checkSuite?.workflowRun?.event == run.event }
            let own = runs.filter { $0.checkSuite?.workflowRun?.runNumber == run.runNumber }
            let others = runs.filter { $0.checkSuite?.workflowRun?.runNumber != run.runNumber }
            if others.contains(where: { $0.name == check.name && $0.isNewer(than: check) && $0.replaces(check, in: others) }) { return nil }
            func recent(_ end: Date?, _ limit: TimeInterval) -> Bool { end.map { now.timeIntervalSince($0) < limit } ?? false }
            let waiting = others.contains { $0.checkSuite?.status != "COMPLETED" }
                || (check.checkSuite?.status == "COMPLETED" ? recent(own.compactMap(\.completedAt).max(), replacementDelay)
                                                            : recent(check.completedAt, cancellingLimit))
            return (check, waiting ? .pending : .failure)
        }
    }

    /// By run number, or by time: of two runs created at once, the lower number can be the one that goes on.
    private func isNewer(than old: Self) -> Bool {
        guard let run = checkSuite?.workflowRun, let before = old.checkSuite?.workflowRun else { return false }
        if run.runNumber > before.runNumber { return true }
        guard let start = startedAt, let end = old.completedAt else { return false }
        return start >= end
    }

    /// Skipped replaces only a check that never started, and only in a run that did something: the old one may have been needed.
    private func replaces(_ old: Self, in others: [Self]) -> Bool {
        guard conclusion == "SKIPPED" else { return conclusion != "CANCELLED" }
        guard let start = old.startedAt, let end = old.completedAt, end <= start else { return false }
        return others.contains {
            $0.checkSuite?.workflowRun?.runNumber == checkSuite?.workflowRun?.runNumber && !["SKIPPED", "CANCELLED"].contains($0.conclusion)
        }
    }
}

extension CIState {
    /// `StatusCheckRollup.state` / `StatusContext.state`; nil rollup = no CI.
    init(rollup: String?) {
        switch rollup {
        case nil: self = .none
        case "SUCCESS": self = .success
        case "FAILURE", "ERROR": self = .failure
        default: self = .pending  // PENDING, EXPECTED
        }
    }

    /// `CheckRun.conclusion`; nil while the run is queued or in progress.
    init(conclusion: String?) {
        switch conclusion {
        case "SUCCESS", "NEUTRAL", "SKIPPED": self = .success
        case "FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE": self = .failure
        default: self = .pending
        }
    }
}
