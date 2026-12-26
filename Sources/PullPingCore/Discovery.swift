import Foundation

public struct PRStamp: Sendable, Equatable {
    public var id: String
    public var updatedAt: Date
    public var state: PRState
    public var inRequested = false
    public var inReviewed = false
    /// Found by the `involves` issue search (`SearchQueries.issues`).
    public var inIssues = false
    /// Found by one of my three pull request searches.
    public var inPulls = false
    /// Position in its watched search (`IssueWatch.query`, issues or pull requests, newest first); nil = not found by it.
    public var watchedRank: Int?
    /// Only the watch list found it: none of the searches for what involves me did.
    public var onlyWatched: Bool { watchedRank != nil && !inIssues && !inPulls }
}

public struct Discovered: Sendable, Equatable {
    public var login: String
    public var stamps: [String: PRStamp] = [:]
    public var involved = 0, requested = 0, reviewed = 0, issues = 0, watched = 0, watchedPulls = 0
    public var pages = 0
}

extension GitHubClient {
    static let maxPages = 5

    /// Open PRs from the three searches, plus open issues when `issues` is on and the `watched` search (`IssueWatch.query`)
    /// with them, and the `pulls` search (the same for pull requests), up to 5 pages of 100 per search. One request per search (`GraphQL.discover`).
    public func discover(issues: Bool = true, watched: String? = nil, pulls: String? = nil) async throws -> Discovered {
        let watched = issues ? watched : nil
        let searches = [SearchQueries.involved, SearchQueries.requested, SearchQueries.reviewed]
            + (issues ? [SearchQueries.issues] : []) + [watched, pulls].compactMap { $0 }
        var result = Discovered(login: "")
        for query in searches {
            var rank = 0
            let first: DiscoverData = try await run(GraphQL.discover, ["q": query])
            result.login = first.viewer.login
            let total = first.search.issueCount ?? 0
            switch query {
            case SearchQueries.involved: result.involved = total
            case SearchQueries.requested: result.requested = total
            case SearchQueries.reviewed: result.reviewed = total
            case SearchQueries.issues: result.issues = total
            case pulls: result.watchedPulls = total
            default: result.watched = total
            }
            var page = first.search, count = 1
            while true {
                for node in page.items {
                    var stamp = result.stamps[node.id] ?? PRStamp(id: node.id, updatedAt: node.updatedAt, state: .open)
                    stamp.inRequested = stamp.inRequested || query == SearchQueries.requested
                    stamp.inReviewed = stamp.inReviewed || query == SearchQueries.reviewed
                    stamp.inIssues = stamp.inIssues || query == SearchQueries.issues
                    stamp.inPulls = stamp.inPulls || [SearchQueries.involved, SearchQueries.requested, SearchQueries.reviewed].contains(query)
                    if [watched, pulls].contains(query) && stamp.watchedRank == nil { (stamp.watchedRank, rank) = (rank, rank + 1) }
                    result.stamps[node.id] = stamp
                }
                result.pages += 1
                guard page.pageInfo.hasNextPage, count < Self.maxPages, let cursor = page.pageInfo.endCursor else { break }
                let next: PageData = try await run(GraphQL.page, ["q": query, "after": cursor])
                page = next.search
                count += 1
            }
        }
        return result
    }

    /// Stamps for tracked PRs the searches did not return, ≤ 100 ids per call; `dropped` = null nodes.
    public func stamps(_ ids: [String]) async throws -> (stamps: [PRStamp], dropped: [String]) {
        var stamps: [PRStamp] = [], dropped: [String] = []
        for batch in ids.chunked(100) {
            let data: NodesData<StampNode> = try await run(GraphQL.stamps, ["ids": batch])
            for (id, node) in zip(batch, data.nodes) {
                if let node {
                    stamps.append(PRStamp(id: node.id, updatedAt: node.updatedAt, state: PRState(rawValue: (node.state ?? node.issueState)?.lowercased() ?? "") ?? .open))
                } else {
                    dropped.append(id)
                }
            }
        }
        return (stamps, dropped)
    }
}
