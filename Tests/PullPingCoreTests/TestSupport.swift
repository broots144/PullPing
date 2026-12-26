import Foundation
@testable import PullPingCore

let me = "dana"
let t0 = Date(timeIntervalSince1970: 1_800_000_000)  // whole seconds: survives ISO-8601 round trips

func fixture(_ name: String) -> Data {
    try! Data(contentsOf: Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!)
}

func iso(_ date: Date) -> String { date.ISO8601Format() }

/// Scripted HTTP: `handler` sees every request; `delay` keeps a request in flight.
final class FakeTransport: GraphQLTransport, @unchecked Sendable {
    typealias Reply = (status: Int, headers: [String: String], body: Data)
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private let delay: UInt64
    private let handler: (URLRequest) throws -> Reply

    init(delay: UInt64 = 0, handler: @escaping (URLRequest) throws -> Reply) {
        self.delay = delay
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { log } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { log.append(request) }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        let reply = try handler(request)
        return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!)
    }

    /// GraphQL operation name ("Discover", "Refresh", …) and variables; "REST" for a GET.
    static func operation(_ request: URLRequest) -> (name: String, variables: [String: Any]) {
        guard let sent = request.httpBody else { return ("REST", [:]) }
        let body = try! JSONSerialization.jsonObject(with: sent) as! [String: Any]
        let query = body["query"] as! String
        let name = query.split(whereSeparator: { $0 == " " || $0 == "(" || $0 == "{" })[1]
        return (String(name), body["variables"] as? [String: Any] ?? [:])
    }

    func operations() -> [String] { requests.map { Self.operation($0).name } }

    /// The searches of the last `discover` call (each starts with the involved search).
    func lastDiscoverQueries() -> [String] {
        let queries = requests.map(Self.operation).filter { $0.name == "Discover" }.compactMap { $0.variables["q"] as? String }
        return Array(queries[(queries.lastIndex(of: SearchQueries.involved) ?? 0)...])
    }

    /// The watched-issues search of the last `discover` call; nil = none ran.
    func lastWatchedQuery() -> String? {
        lastDiscoverQueries().first { !$0.hasPrefix("is:pr is:open archived:false sort:") && ![SearchQueries.involved, SearchQueries.requested, SearchQueries.reviewed, SearchQueries.issues].contains($0) }
    }

    /// The watched pull requests search of the last `discover` call; nil = none ran.
    func lastPullsQuery() -> String? { lastDiscoverQueries().first { $0.hasPrefix("is:pr is:open archived:false sort:") } }

    /// A GET, or a GraphQL query (not a mutation).
    static func isRead(_ request: URLRequest) -> Bool {
        request.httpMethod == "GET" || !String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("mutation")
    }
}

/// A tiny GitHub: open PRs found by the involved/requested searches, open issues by the issues and watched searches (the
/// watched one pages on to `watchedPage2`), node JSON per id, a rate limit.
final class FakeGitHub: @unchecked Sendable {
    struct PR { var updatedAt: Date; var state = "OPEN"; var node: String; var issue = false }
    var prs: [String: PR] = [:]
    var involved: [String] = []
    var requested: [String] = []
    var issues: [String] = []
    var watched: [String] = []
    var watchedPage2: [String] = []
    /// Found by the watched pull requests search.
    var pulls: [String] = []
    var login = "dana"
    var remaining = 4000
    var failing = false
    lazy var transport = FakeTransport { [unowned self] in self.reply($0) }

    func reply(_ request: URLRequest) -> FakeTransport.Reply {
        if failing { return (500, [:], Data("oops".utf8)) }
        let (name, variables) = FakeTransport.operation(request)
        let rate = #""rateLimit": { "cost": 1, "remaining": \#(remaining), "resetAt": "\#(iso(t0.addingTimeInterval(3600)))" }"#
        func search(_ ids: [String], next: Bool = false) -> String {
            let nodes = ids.compactMap { id in prs[id].map { #"{ "id": "\#(id)", "updatedAt": "\#(iso($0.updatedAt))" }"# } }
            return #"{ "issueCount": \#(nodes.count), "pageInfo": { "hasNextPage": \#(next), "endCursor": \#(next ? "\"w2\"" : "null") }, "nodes": [\#(nodes.joined(separator: ","))] }"#
        }
        let ids = variables["ids"] as? [String] ?? []
        let body: String
        switch name {
        case "Discover":
            let found = switch variables["q"] as? String {
            case SearchQueries.involved: search(involved)
            case SearchQueries.requested: search(requested)
            case SearchQueries.reviewed: search([])
            case SearchQueries.issues: search(issues)
            case let q? where q.hasPrefix("is:pr"): search(pulls)
            default: search(watched, next: !watchedPage2.isEmpty)
            }
            body = #"{ "data": { "viewer": { "login": "\#(login)" }, "search": \#(found), \#(rate) } }"#
        case "Page":
            body = #"{ "data": { "search": \#(search(watchedPage2)), \#(rate) } }"#
        case "Stamps":
            let nodes = ids.map { id in prs[id].map { #"{ "id": "\#(id)", "updatedAt": "\#(iso($0.updatedAt))", "\#($0.issue ? "issueState" : "state")": "\#($0.state)" }"# } ?? "null" }
            body = #"{ "data": { "nodes": [\#(nodes.joined(separator: ","))], \#(rate) } }"#
        case "Refresh":
            body = #"{ "data": { "nodes": [\#(ids.map { prs[$0]?.node ?? "null" }.joined(separator: ","))], \#(rate) } }"#
        default:
            return (400, [:], Data())
        }
        return (200, [:], Data(body.utf8))
    }
}

/// A `Refresh` node; `timeline` is a JSON array body.
func prNode(_ id: String, number: Int, author: String = "dana", updatedAt: Date, state: String = "OPEN", head: String = "aaa1111",
            ci: String? = nil, requested: [String] = [], teams: [String] = [], mergeState: String = "CLEAN", timeline: String = "",
            repo: String = "octo-org/widgets", createdAt: Date? = nil, bot: Bool = false, body: String = "") -> String {
    let rollup = ci.map { #"{ "state": "\#($0)", "contexts": { "nodes": [] } }"# } ?? "null"
    let reviewRequests = (requested.map { #"{ "requestedReviewer": { "__typename": "User", "login": "\#($0)" } }"# }
        + teams.map { #"{ "requestedReviewer": { "__typename": "Team", "slug": "\#($0)" } }"# }).joined(separator: ",")
    return #"""
    { "id": "\#(id)", "number": \#(number), "title": "PR \#(number)", "url": "https://github.com/\#(repo)/pull/\#(number)",
      "isDraft": false, "state": "\#(state)", "merged": \#(state == "MERGED"), "mergedAt": null, "closedAt": \#(state == "OPEN" ? "null" : "\"\(iso(updatedAt))\""),
      "updatedAt": "\#(iso(updatedAt))", "createdAt": \#(createdAt.map { "\"\(iso($0))\"" } ?? "null"), "headRefOid": "\#(head)", "baseRefName": "main", "body": "\#(body)", "reviewDecision": null, "mergeStateStatus": "\#(mergeState)",
      "author": { "__typename": "\#(bot ? "Bot" : "User")", "login": "\#(author)" }, "repository": { "nameWithOwner": "\#(repo)" },
      "assignees": { "nodes": [] }, "reviewRequests": { "nodes": [\#(reviewRequests)] }, "latestReviews": { "nodes": [] },
      "commits": { "nodes": [ { "commit": { "oid": "\#(head)", "author": { "user": { "login": "\#(author)" } } } } ] }, "statusCheckRollup": \#(rollup),
      "timelineItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\#(timeline)] } }
    """#
}

/// A `Refresh` Issue node; `timeline` is a JSON array body.
func issueNode(_ id: String, number: Int, author: String = "dana", updatedAt: Date, state: String = "OPEN", stateReason: String? = nil,
               assignees: [String] = [], body: String = "", timeline: String = "", repo: String = "octo-org/widgets", createdAt: Date? = nil) -> String {
    #"""
    { "__typename": "Issue", "id": "\#(id)", "number": \#(number), "title": "Issue \#(number)", "url": "https://github.com/\#(repo)/issues/\#(number)",
      "issueState": "\#(state)", "stateReason": \#(stateReason.map { "\"\($0)\"" } ?? "null"), "closedAt": \#(state == "OPEN" ? "null" : "\"\(iso(updatedAt))\""),
      "updatedAt": "\#(iso(updatedAt))", "createdAt": \#(createdAt.map { "\"\(iso($0))\"" } ?? "null"), "body": "\#(body)", "author": { "login": "\#(author)" },
      "repository": { "nameWithOwner": "\#(repo)" },
      "assignees": { "nodes": [\#(assignees.map { #"{ "login": "\#($0)" }"# }.joined(separator: ","))] },
      "timelineItems": { "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\#(timeline)] } }
    """#
}

final class Clock: @unchecked Sendable {
    var now = t0
}

func snap(_ id: String = "PR_1", author: String = "bob", head: String = "aaa1111", ci: CIState = .none, requested: [String] = [],
          teams: [String] = [], assignees: [String] = [], timeline: [TimelineNode] = [], updatedAt: Date = t0, body: String = "",
          state: PRState = .open) -> PRSnapshot {
    var s = PRSnapshot(id: id)
    s.repo = "octo-org/widgets"
    s.number = 1
    s.title = "Add widget cache"
    s.url = URL(string: "https://github.com/octo-org/widgets/pull/1")!
    s.authorLogin = author
    s.headOID = head
    s.headAuthorLogin = author
    s.ci = ci
    s.reviewers = requested.map { ReviewSummary(login: $0, state: "", submittedAt: nil, requested: true) }
    s.requestedTeams = teams
    s.assignees = assignees
    s.timeline = timeline
    s.updatedAt = updatedAt
    s.body = body
    s.state = state
    return s
}

func node(_ id: String, _ type: String = "IssueComment", by actor: String, at: Date, body: String = "", review: String? = nil) -> TimelineNode {
    TimelineNode(id: id, type: type, at: at, actor: actor, body: body, reviewState: review)
}
