import XCTest
@testable import PullPingCore

final class GraphQLDecodingTests: XCTestCase {
    func client(_ replies: [String: Data]) -> (GitHubClient, FakeTransport) {
        let transport = FakeTransport { request in
            request.httpBody == nil ? (404, [:], Data("{}".utf8)) : (200, [:], replies[FakeTransport.operation(request).name]!)
        }
        return (GitHubClient(transport: transport, token: "test-token"), transport)
    }

    /// One request per search (GitHub's 10 s limit), merged; the involved search pages on.
    func testDiscoverMergesSearchesAndPages() async throws {
        func single(_ count: Int, _ id: String, _ updatedAt: String) -> Data {
            Data(#"{ "data": { "viewer": { "login": "dana" }, "search": { "issueCount": \#(count), "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [\#(count == 0 ? "" : #"{ "id": "\#(id)", "updatedAt": "\#(updatedAt)" }"#)] } } }"#.utf8)
        }
        let replies = [SearchQueries.involved: fixture("discover"), SearchQueries.requested: single(1, "PR_3", "2026-10-29T08:00:00Z"),
                       SearchQueries.reviewed: single(1, "PR_2", "2026-10-29T09:00:00Z"), SearchQueries.issues: single(0, "", "")]
        let transport = FakeTransport { request in
            let (name, variables) = FakeTransport.operation(request)
            return (200, [:], name == "Page" ? fixture("page") : replies[variables["q"] as! String]!)
        }
        let client = GitHubClient(transport: transport, token: "test-token")
        let found = try await client.discover()
        XCTAssertEqual(found.login, "dana")
        XCTAssertEqual(Set(found.stamps.keys), ["PR_1", "PR_2", "PR_3", "PR_4"])
        XCTAssertEqual(found.stamps["PR_3"]?.inRequested, true)
        XCTAssertEqual(found.stamps["PR_2"]?.inReviewed, true)
        XCTAssertEqual(found.stamps["PR_1"]?.inReviewed, false)
        XCTAssertEqual(found.stamps["PR_1"]?.updatedAt, ISO8601DateFormatter().date(from: "2026-10-29T10:00:00Z"))
        XCTAssertEqual([found.involved, found.requested, found.reviewed, found.pages], [3, 1, 1, 5])
        XCTAssertEqual(client.cost, 2)
        XCTAssertEqual(client.rateLimit?.remaining, 4989)
        XCTAssertEqual(transport.requests.map { FakeTransport.operation($0).variables["q"] as? String },
                       [SearchQueries.involved, SearchQueries.involved, SearchQueries.requested, SearchQueries.reviewed, SearchQueries.issues])
        let page = FakeTransport.operation(transport.requests[1]).variables
        XCTAssertEqual(page["q"] as? String, SearchQueries.involved)
        XCTAssertEqual(page["after"] as? String, "cursor-1")
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "Authorization"), "bearer test-token")
    }

    func testStampsDropNullNodesAndIgnoreNotFound() async throws {
        let (client, _) = client(["Stamps": fixture("stamps")])
        let (stamps, dropped) = try await client.stamps(["PR_5", "PR_6"])
        XCTAssertEqual(stamps.map(\.id), ["PR_5"])
        XCTAssertEqual(stamps.first?.state, .merged)
        XCTAssertEqual(dropped, ["PR_6"])
        XCTAssertNil(client.warning)
    }

    /// A read-only GitHub App without Contents is refused the commit of a private repository. CI is on the pull request, so it still shows.
    func testCIWithoutAccessToTheCommit() async throws {
        let node = prNode("PR_1", number: 1, updatedAt: t0, ci: "FAILURE")
            .replacingOccurrences(of: #""contexts": { "nodes": [] }"#, with: #""contexts": { "nodes": [ { "__typename": "CheckRun", "name": "build", "conclusion": "FAILURE" } ] }"#)
        var pr = try JSONSerialization.jsonObject(with: Data(node.utf8)) as! [String: Any]
        pr["commits"] = ["nodes": [NSNull()]]
        let reply: [String: Any] = ["data": ["nodes": [pr]], "errors": [["type": "FORBIDDEN", "path": ["nodes", 0, "commits", "nodes", 0, "commit"], "message": "Resource not accessible by integration"]]]
        let (client, _) = client(["Refresh": try JSONSerialization.data(withJSONObject: reply)])
        let snapshots = try await client.refresh(["PR_1"], since: nil)
        let s = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(s.ci, .failure)
        XCTAssertEqual(s.checks.map(\.name), ["build"])
        XCTAssertNil(s.headAuthorLogin)
        XCTAssertNil(client.warning)
    }

    /// Below the commit, GitHub refuses CI to a token without Contents.
    func testRefreshReadsCIFromThePullRequest() {
        XCTAssertTrue(GraphQL.refresh.contains("commits(last: 1) { totalCount nodes { commit { oid committedDate author { user { login } name } } } }\n"))
        XCTAssertTrue(GraphQL.refresh.contains("statusCheckRollup {"))
    }

    func testRefreshDecodesAllUnionCasesAndUsesPartialData() async throws {
        let (client, transport) = client(["Refresh": fixture("refresh")])
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshots = try await client.refresh(["PR_1", "PR_X"], since: since)
        XCTAssertEqual(FakeTransport.operation(transport.requests[0]).variables["since"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(client.warning, .ssoRequired)  // SAML error on the null node; PR_1 still used
        XCTAssertEqual(snapshots.count, 1)
        let s = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(s.repo, "octo-org/widgets")
        XCTAssertEqual(s.number, 1)
        XCTAssertEqual(s.authorLogin, "dana")
        XCTAssertEqual(s.state, .open)
        XCTAssertEqual(s.reviewDecision, "CHANGES_REQUESTED")
        XCTAssertEqual(s.mergeState, "BLOCKED")
        XCTAssertEqual(s.headOID, "abc1234def5678")
        XCTAssertEqual(s.headRef, "feature/cache")
        XCTAssertEqual(s.headAuthorLogin, "dana")
        XCTAssertEqual(s.ci, .failure)
        XCTAssertEqual(s.checks.map(\.name), ["build", "lint", "docs", "ci/legacy"])
        XCTAssertEqual(s.checks.map(\.state), [.success, .pending, .success, .failure])
        XCTAssertEqual(s.assignees, ["dana"])
        XCTAssertEqual(s.requestedTeams, ["core"])
        XCTAssertEqual(s.reviewers.map(\.login), ["alice", "bob", "carol"])
        XCTAssertEqual(s.reviewers.map(\.state), ["APPROVED", "CHANGES_REQUESTED", ""])
        XCTAssertEqual(s.reviewers.map(\.requested), [false, false, true])
        XCTAssertEqual(s.reviewers.map(\.commitOID), [nil, nil, nil])  // a response without the 0.7.0 fields still decodes
        XCTAssertNil(s.myReview)
        XCTAssertEqual(s.autoMerge, false)
        XCTAssertEqual(s.timeline.map(\.type), ["IssueComment", "PullRequestReview", "PullRequestReview", "ReadyForReviewEvent",
                                                "ConvertToDraftEvent", "MergedEvent", "ClosedEvent", "ReopenedEvent",
                                                "HeadRefForcePushedEvent", "ReviewDismissedEvent", "RenamedTitleEvent"])  // pending review dropped
        let review = s.timeline[2]
        XCTAssertEqual([review.commentPath, review.commentBody, review.reviewState], ["Sources/Cache.swift", "Rename this\nplease", "COMMENTED"])
        XCTAssertEqual(review.commentCount, 3)
        XCTAssertEqual(s.timeline[8].actor, "ghost")
        XCTAssertEqual(s.timeline[8].detail, "abc1234")
        XCTAssertEqual(s.timeline[10].detail, "Add widget cache")
    }

    func testRefreshDecodesReviewTurnFields() async throws {
        let (client, _) = client(["Refresh": fixture("refresh-070")])
        let s = try await client.refresh(["PR_7", "PR_8", "PR_9", "PR_10"], since: nil)
        XCTAssertEqual(s.map(\.id), ["PR_7", "PR_8", "PR_9", "PR_10"])
        let date = ISO8601DateFormatter().date(from:)

        // My later comment-only review doesn't hide my change request on the older head; reviewers show deciding reviews first.
        XCTAssertEqual(s[0].myReview, MyReview(state: "CHANGES_REQUESTED", commitOID: "aaa1111", submittedAt: date("2026-11-12T10:00:00Z")))
        XCTAssertEqual(s[0].reviewers.map(\.login), ["alice", "dana", "erin", "carol"])
        XCTAssertEqual(s[0].reviewers.map(\.state), ["CHANGES_REQUESTED", "CHANGES_REQUESTED", "COMMENTED", ""])
        XCTAssertEqual(s[0].reviewers.map(\.commitOID), ["aaa1111", "aaa1111", nil, nil])
        XCTAssertEqual(s[0].autoMerge, true)  // auto-merge enabled

        XCTAssertNil(s[1].myReview)  // my own pull request: my comment review is ignored
        XCTAssertEqual(s[1].autoMerge, true)  // in the merge queue
        XCTAssertEqual(s[1].reviewers.map(\.state), ["APPROVED"])
        XCTAssertNil(s[1].reviewers.first?.commitOID)  // reviewed commit force-pushed away

        XCTAssertEqual(s[2].myReview, MyReview(state: "DISMISSED", commitOID: "bbb2222", submittedAt: date("2026-11-12T08:00:00Z")))
        XCTAssertEqual(s[2].autoMerge, false)
        XCTAssertEqual(s[2].mergeState, "UNKNOWN")
        XCTAssertNil(s[3].myReview)  // a pending review is no review yet
    }

    func testRefreshFollowsTimelinePages() async throws {
        var first = String(decoding: fixture("refresh"), as: UTF8.self)
        first = first.replacingOccurrences(of: #""hasNextPage": false, "endCursor": "t-1""#, with: #""hasNextPage": true, "endCursor": "t-1""#)
        let second = String(decoding: fixture("refresh"), as: UTF8.self)
        let transport = FakeTransport { request in
            let after = FakeTransport.operation(request).variables["after"] as? String
            return (200, [:], Data((after == "t-1" ? second : first).utf8))
        }
        let client = GitHubClient(transport: transport, token: "t")
        let snapshots = try await client.refresh(["PR_1"], since: nil)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(FakeTransport.operation(transport.requests[1]).variables["ids"] as? [String], ["PR_1"])
        XCTAssertEqual(snapshots.first?.timeline.count, 22)
    }

    func testDiscoverIssuesAliasFollowsTheSwitch() async throws {
        let github = FakeGitHub()
        github.prs["PR_1"] = .init(updatedAt: t0, node: "")
        github.prs["I_1"] = .init(updatedAt: t0, node: "", issue: true)
        github.involved = ["PR_1"]
        github.issues = ["I_1"]
        let client = GitHubClient(transport: github.transport, token: "t")
        let on = try await client.discover(issues: true)
        XCTAssertEqual(Set(on.stamps.keys), ["PR_1", "I_1"])
        XCTAssertEqual(on.issues, 1)
        let off = try await client.discover(issues: false)
        XCTAssertEqual(Set(off.stamps.keys), ["PR_1"])
        XCTAssertEqual(off.issues, 0)
        let queries = github.transport.requests.map { FakeTransport.operation($0).variables["q"] as? String }
        XCTAssertEqual(queries, [SearchQueries.involved, SearchQueries.requested, SearchQueries.reviewed, SearchQueries.issues,
                                 SearchQueries.involved, SearchQueries.requested, SearchQueries.reviewed])
    }

    /// The watched search runs with Track Issues and a query; `inIssues` comes only from the involves search; it pages.
    func testDiscoverWatchedSearch() async throws {
        let github = FakeGitHub()
        for id in ["I_1", "I_2", "I_3"] { github.prs[id] = .init(updatedAt: t0, node: "", issue: true) }
        github.issues = ["I_1"]
        github.watched = ["I_1", "I_2"]
        github.watchedPage2 = ["I_3"]
        let client = GitHubClient(transport: github.transport, token: "t")
        let query = "is:issue is:open archived:false sort:created-desc user:@me"
        let on = try await client.discover(issues: true, watched: query)
        XCTAssertEqual(Set(on.stamps.keys), ["I_1", "I_2", "I_3"])
        XCTAssertEqual([on.stamps["I_1"]?.inIssues, on.stamps["I_2"]?.inIssues, on.stamps["I_3"]?.inIssues], [true, false, false])
        XCTAssertEqual(on.watched, 2)
        let none = try await client.discover(issues: true)
        XCTAssertEqual(Set(none.stamps.keys), ["I_1"])
        XCTAssertEqual(none.watched, 0)
        _ = try await client.discover(issues: false, watched: query)
        let operations = github.transport.requests.map(FakeTransport.operation)
        XCTAssertEqual(operations.filter { $0.name == "Discover" && $0.variables["q"] as? String == query }.count, 1, "only with Track Issues and a query")
        XCTAssertEqual(operations.filter { $0.name == "Page" }.map { $0.variables["q"] as? String }, [query])
    }

    func testIssueCreatedAt() async throws {
        let github = FakeGitHub()
        github.prs["I_1"] = .init(updatedAt: t0, node: issueNode("I_1", number: 7, updatedAt: t0, createdAt: t0.addingTimeInterval(-60)), issue: true)
        github.prs["I_2"] = .init(updatedAt: t0, node: issueNode("I_2", number: 8, updatedAt: t0), issue: true)
        github.prs["PR_1"] = .init(updatedAt: t0, node: prNode("PR_1", number: 1, updatedAt: t0))
        let snapshots = try await GitHubClient(transport: github.transport, token: "t").refresh(["I_1", "I_2", "PR_1"], since: nil)
        XCTAssertEqual(snapshots.map(\.createdAt), [t0.addingTimeInterval(-60), nil, nil])
        XCTAssertTrue(GraphQL.refresh.contains("issueState: state stateReason closedAt updatedAt createdAt body"))
    }

    func testIssueStampsAndMixedRefresh() async throws {
        let github = FakeGitHub()
        let timeline = [
            #"{ "__typename": "LabeledEvent", "id": "LE_1", "createdAt": "\#(iso(t0))", "actor": { "login": "alice" }, "label": { "name": "bug" } }"#,
            #"{ "__typename": "UnlabeledEvent", "id": "UNLE_1", "createdAt": "\#(iso(t0))", "actor": { "login": "bot" }, "label": { "name": "needs-triage" } }"#,
            #"{ "__typename": "ClosedEvent", "id": "CE_1", "createdAt": "\#(iso(t0))", "actor": { "login": "alice" }, "stateReason": "NOT_PLANNED" }"#,
        ].joined(separator: ",")
        github.prs["I_1"] = .init(updatedAt: t0, state: "CLOSED", node: issueNode("I_1", number: 7, updatedAt: t0, state: "CLOSED", stateReason: "NOT_PLANNED",
                                                                                   assignees: [me], timeline: timeline), issue: true)
        github.prs["PR_1"] = .init(updatedAt: t0, node: prNode("PR_1", number: 1, updatedAt: t0))
        let client = GitHubClient(transport: github.transport, token: "t")

        let (stamps, _) = try await client.stamps(["I_1", "PR_1"])
        XCTAssertEqual(stamps.map(\.state), [.closed, .open])

        let snapshots = try await client.refresh(["I_1", "PR_1"], since: nil)
        let issue = try XCTUnwrap(snapshots.first)
        XCTAssertTrue(issue.isIssue)
        XCTAssertEqual(issue.state, .closed)
        XCTAssertEqual(issue.stateReason, "NOT_PLANNED")
        XCTAssertEqual(issue.closedAt, t0)
        XCTAssertEqual(issue.assignees, [me])
        XCTAssertEqual([issue.headOID, issue.mergeState], ["", ""])
        XCTAssertNil(issue.headRef)
        XCTAssertEqual(issue.ci, CIState.none)
        XCTAssertEqual(issue.timeline.map(\.type), ["LabeledEvent", "UnlabeledEvent", "ClosedEvent"])
        XCTAssertEqual(issue.timeline.map(\.detail), ["bug", "needs-triage", "not planned"])
        XCTAssertFalse(snapshots[1].isIssue)
        XCTAssertNil(snapshots[1].stateReason)
    }

    func testCINormalization() {
        XCTAssertEqual(CIState(rollup: nil), CIState.none)
        XCTAssertEqual(CIState(rollup: "SUCCESS"), .success)
        XCTAssertEqual(CIState(rollup: "FAILURE"), .failure)
        XCTAssertEqual(CIState(rollup: "ERROR"), .failure)
        XCTAssertEqual(CIState(rollup: "PENDING"), .pending)
        XCTAssertEqual(CIState(rollup: "EXPECTED"), .pending)
        for failed in ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"] {
            XCTAssertEqual(CIState(conclusion: failed), .failure, failed)
        }
        for passed in ["SUCCESS", "NEUTRAL", "SKIPPED"] {
            XCTAssertEqual(CIState(conclusion: passed), .success, passed)
        }
        XCTAssertEqual(CIState(conclusion: nil), .pending)
        XCTAssertEqual(CIState(conclusion: "STALE"), .pending)
    }

    /// `__typename` "Bot" on a comment's author marks the node; an author without it (older fixtures) is a person.
    func testBotAuthorTypename() throws {
        let bot = try GitHubClient.decoder.decode(RawPR.Item.self, from: Data(#"{ "__typename": "IssueComment", "id": "IC_1", "createdAt": "2026-10-29T10:00:00Z", "body": "hi", "author": { "__typename": "Bot", "login": "claude" } }"#.utf8))
        XCTAssertEqual(GitHubClient.timelineNode(bot)?.actorIsBot, true)
        let person = try GitHubClient.decoder.decode(RawPR.Item.self, from: Data(#"{ "__typename": "IssueComment", "id": "IC_2", "createdAt": "2026-10-29T10:00:00Z", "author": { "login": "alice" } }"#.utf8))
        XCTAssertEqual(GitHubClient.timelineNode(person)?.actorIsBot, false)
    }
}
