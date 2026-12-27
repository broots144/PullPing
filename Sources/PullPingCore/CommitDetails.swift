import Foundation

/// What a refresh misses when the token may not read commits on a private repository (a read-only GitHub App, a fine-grained token
/// without Contents: Read), from REST calls that need Pull requests: Read or Metadata: Read only.
extension GitHubClient {
    /// GitHub lists at most this many commits of a pull request.
    static let maxListedCommits = 250
    /// After this many REST outages in one poll, or one rate limit, it asks nothing more.
    static let maxOutages = 3

    /// Fills who pushed the new head, the commit of my review and the default branch of `s`, asking only for what `old` (the stored
    /// pull request) doesn't tell. Nothing to do when GitHub gave the commit. False: GitHub could not say who pushed right now, so this
    /// pull request waits for the next poll, unless it is `overdue`; guessing would announce my own push.
    func fillCommitDetails(_ s: inout PRSnapshot, _ raw: RawPR, old: TrackedPR?) async -> Bool {
        guard let count = raw.commits?.totalCount, count > 0, raw.commits?.items.isEmpty == true, LaunchPlanner.isValidRepo(s.repo) else { return true }
        let pull = "repos/\(s.repo)/pulls/\(s.number)"
        if let old, !old.headOID.isEmpty, old.headOID != s.headOID {
            let last: Answer<[RESTCommit]> = await rest("\(pull)/commits?per_page=1&page=\(min(count, Self.maxListedCommits))")
            var late = false
            switch last {
            case .found(let commits):
                if let head = commits.last, head.sha == s.headOID { s.headAuthorLogin = head.author?.login ?? head.commit?.author?.name }
                // The list can lag behind the push. Past its limit it never has the head.
                else { late = count <= Self.maxListedCommits }
            case .later: late = true
            case .refused: break
            }
            if late, !overdue.contains(raw.id) { return false }
        }
        // A renamed default branch retargets the pull requests on it.
        s.defaultBranch = await defaultBranch(s.repo, known: old?.baseRef == s.baseRef ? old?.defaultBranch : nil)
        if var mine = s.myReview, mine.commitOID == nil {
            mine.commitOID = old?.myReview.flatMap { $0.submittedAt == mine.submittedAt ? $0.commitOID : nil }
            if mine.commitOID == nil {
                mine.commitUnknown = true
                if s.state == .open, let id = reviewID(raw, at: mine.submittedAt) {
                    switch await rest("\(pull)/reviews/\(id)") as Answer<RESTReview> {
                    case .found(let review): (mine.commitOID, mine.commitUnknown) = (review.commit_id, false)
                    case .refused: break
                    case .later: mine.commitUnknown = nil  // asked again on the next poll
                    }
                }
            }
            s.myReview = mine
        }
        return true
    }

    /// Fills the teams asked for a review where GitHub named none. When it can't, the stored ones stay and `teamsUnknown` is set.
    func fillTeams(_ s: inout PRSnapshot, _ raw: RawPR, old: TrackedPR?) async {
        guard s.state == .open, s.requestedTeams.isEmpty, raw.reviewRequests?.items.contains(where: { $0.requestedReviewer == nil }) == true, LaunchPlanner.isValidRepo(s.repo) else { return }
        (s.requestedTeams, s.teamsUnknown) = (old?.requestedTeams ?? [], true)
        switch await rest("repos/\(s.repo)/pulls/\(s.number)/requested_reviewers") as Answer<RESTRequested> {
        case .found(let requested): (s.requestedTeams, s.teamsUnknown) = (requested.teams.map(\.slug), false)
        case .refused: warning = warning ?? .missingPermission("")
        case .later: break
        }
    }

    private func reviewID(_ raw: RawPR, at submittedAt: Date?) -> String? {
        let mine = [raw.viewerLatestReview].compactMap { $0 } + (raw.latestOpinionatedReviews?.items ?? []).filter { $0.author?.login == raw.viewerLatestReview?.author?.login }
        return mine.first { $0.submittedAt == submittedAt }?.fullDatabaseId.flatMap { $0.allSatisfy(\.isNumber) ? $0 : nil }
    }

    private func defaultBranch(_ repo: String, known: String?) async -> String? {
        if let known { return known }
        if let asked = defaultBranches[repo] { return asked }
        var name: String?
        if case .found(let answer) = await rest("repos/\(repo)") as Answer<RESTRepo> { name = answer.default_branch }
        defaultBranches[repo] = .some(name)
        return name
    }

    private struct RESTCommit: Decodable {
        struct Author: Decodable { var login: String?, name: String? }
        struct Commit: Decodable { var author: Author? }
        var sha: String, author: Author?, commit: Commit?
    }
    /// `commit_id` null: the commit is gone.
    private struct RESTReview: Decodable { var commit_id: String? }
    private struct RESTRequested: Decodable {
        struct Team: Decodable { var slug: String }
        var teams: [Team]
    }
    private struct RESTRepo: Decodable { var default_branch: String? }

    /// `refused`: also asking again won't help (403, 404…, or not what was expected). `later`: an outage or a rate limit.
    private enum Answer<T> { case found(T), refused, later }

    /// A REST GET. REST has a rate limit of its own.
    private func rest<T: Decodable>(_ path: String) async -> Answer<T> {
        guard outages < Self.maxOutages else { return .later }
        // GitHub lets answers be cached for a minute; asking again must not get the late one back.
        var request = URLRequest(url: URL(string: "https://api.github.com/\(path)")!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, http) = try? await send(request) else {
            outages += 1
            return .later
        }
        switch http.statusCode {
        case 200..<300: return (try? Self.decoder.decode(T.self, from: data)).map { .found($0) } ?? .refused
        // A secondary rate limit is a 403 or 429 that only its text may tell.
        case 429, 403 where http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http.value(forHTTPHeaderField: "Retry-After") != nil
            || String(decoding: data, as: UTF8.self).lowercased().contains("rate limit"):
            outages = Self.maxOutages
            return .later
        case 400..<500 where http.statusCode != 401: return .refused
        default:
            outages += 1
            return .later
        }
    }
}
