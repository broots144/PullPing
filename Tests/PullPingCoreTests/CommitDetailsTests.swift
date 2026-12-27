import XCTest
@testable import PullPingCore

/// A token without access to code (a read-only GitHub App): GitHub refuses commits and the default branch of a private repository.
final class CommitDetailsTests: XCTestCase {
    private let account = Account(login: "dana"), clock = Clock(), store = StateStore(url: nil), github = FakeGitHub()
    /// REST path → answer; anything else is a 404.
    private var rest: [String: String] = [:]
    private var restStatus = 200, restHeaders: [String: String] = [:], restBody = "{}", refused = true, teamRefused = false, commitCount = 3

    private lazy var transport = FakeTransport { [unowned self] request in
        guard request.httpMethod == "GET" else {
            var reply = github.reply(request)
            if refused, FakeTransport.operation(request).name == "Refresh" { reply.body = try Self.withoutCommits(reply.body, count: commitCount) }
            if teamRefused, FakeTransport.operation(request).name == "Refresh" {
                var json = try JSONSerialization.jsonObject(with: reply.body) as! [String: Any]
                json["errors"] = [["type": "FORBIDDEN", "path": ["nodes", 0, "reviewRequests", "nodes", 0, "requestedReviewer"], "message": "Resource not accessible by integration"]]
                reply.body = try JSONSerialization.data(withJSONObject: json)
            }
            return reply
        }
        guard restStatus == 200 else { return (restStatus, restHeaders, Data(restBody.utf8)) }
        let path = request.url!.path + (request.url!.query.map { "?" + $0 } ?? "")
        return rest[path].map { (200, [:], Data($0.utf8)) } ?? (404, [:], Data("{}".utf8))
    }
    private lazy var poller = Poller(transport: transport, tokenProvider: { _ in "ghu_test" }, state: store, settings: { AppSettings() }, now: { [clock] in clock.now })
    private var asked: [String] { transport.requests.filter { $0.httpMethod == "GET" }.map { $0.url!.path } }

    /// What GitHub answers then: nulls, and an error for each.
    private static func withoutCommits(_ body: Data, count: Int) throws -> Data {
        var json = try JSONSerialization.jsonObject(with: body) as! [String: Any], data = json["data"] as! [String: Any], errors: [[String: Any]] = []
        data["nodes"] = (data["nodes"] as! [Any]).enumerated().map { index, node -> Any in
            guard var node = node as? [String: Any] else { return node }
            func refuse(_ path: String...) { errors.append(["type": "FORBIDDEN", "path": ["nodes", index] + path, "message": "Resource not accessible by integration"]) }
            func bare(_ review: Any?) -> Any {
                guard var review = review as? [String: Any] else { return NSNull() }
                review["commit"] = NSNull()
                return review
            }
            node["commits"] = ["totalCount": count, "nodes": [NSNull()]]
            refuse("commits", "nodes")
            node["viewerLatestReview"] = bare(node["viewerLatestReview"])
            if let reviews = node["latestOpinionatedReviews"] as? [String: Any] { node["latestOpinionatedReviews"] = ["nodes": (reviews["nodes"] as! [Any]).map(bare)] }
            refuse("viewerLatestReview", "commit")
            refuse("repository", "defaultBranchRef")
            return node
        }
        json["data"] = data
        json["errors"] = errors
        return try JSONSerialization.data(withJSONObject: json)
    }

    private func set(author: String = "bob", head: String, minute: Double, myReview: String? = nil, state: String = "OPEN") {
        let at = t0.addingTimeInterval(minute * 60)
        var node = prNode("PR_1", number: 1, author: author, updatedAt: at, state: state, head: head)
        if let myReview {
            let review = #"{ "fullDatabaseId": "77", "author": { "login": "dana" }, "state": "\#(myReview)", "submittedAt": "\#(iso(t0))", "commit": { "oid": "aaa1111" } }"#
            node = node.replacingOccurrences(of: #""latestReviews": { "nodes": [] },"#,
                                             with: #""latestReviews": { "nodes": [] }, "latestOpinionatedReviews": { "nodes": [\#(review)] }, "viewerLatestReview": \#(review),"#)
        }
        github.prs["PR_1"] = .init(updatedAt: at, state: state, node: node)
        github.involved = ["PR_1"]
        clock.now = at.addingTimeInterval(10)
    }

    private func poll() async -> PollReport { await poller.pollAll(accounts: [account], reason: .timer) }
    private func newest(_ sha: String, by login: String) { rest["/repos/octo-org/widgets/pulls/1/commits?per_page=1&page=3"] = #"[{ "sha": "\#(sha)", "author": { "login": "\#(login)" } }]"# }

    func testMyOwnPushIsMine() async throws {
        set(author: "dana", head: "aaa1111", minute: 0)
        _ = await poll()
        set(author: "dana", head: "bbb2222", minute: 5)
        newest("bbb2222", by: "dana")
        let mine = await poll()
        XCTAssertEqual(mine.results[account.id]?.status, .ok, "nothing is missing, so no warning")
        XCTAssertEqual(mine.events.filter { $0.kind == .newCommits }.map(\.isOwn), [true])

        set(author: "dana", head: "ccc3333", minute: 10)
        newest("ccc3333", by: "alice")
        let theirs = await poll()
        let push = try XCTUnwrap(theirs.events.first { $0.kind == .newCommits })
        XCTAssertEqual(push.actor, "alice")
        XCTAssertFalse(push.isOwn)
    }

    /// Pushed and merged between two polls.
    func testMyOwnPushRightBeforeTheMergeIsMine() async throws {
        set(author: "dana", head: "aaa1111", minute: 0)
        _ = await poll()
        set(author: "dana", head: "bbb2222", minute: 5, state: "MERGED")
        newest("bbb2222", by: "dana")
        let events = await poll().events
        XCTAssertEqual(events.filter { $0.kind == .newCommits }.map(\.isOwn), [true])
    }

    /// GitHub's list lags behind the push, or another push came in between: asked again on the next poll, not announced as someone's.
    func testALateCommitListWaitsForTheNextPoll() async throws {
        set(author: "dana", head: "aaa1111", minute: 0)
        _ = await poll()
        set(author: "dana", head: "bbb2222", minute: 5)
        for late in ["[]", #"[{ "sha": "ccc3333", "author": { "login": "alice" } }]"#] {
            rest["/repos/octo-org/widgets/pulls/1/commits?per_page=1&page=3"] = late
            let report = await poll()
            XCTAssertEqual(report.results[account.id]?.stats.held, 1, late)
            XCTAssertTrue(report.events.isEmpty, late)
        }
        XCTAssertTrue(transport.requests.filter { $0.httpMethod == "GET" }.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData })
        newest("bbb2222", by: "dana")
        let events = await poll().events
        XCTAssertEqual(events.filter { $0.kind == .newCommits }.map(\.isOwn), [true])
    }

    /// GitHub lists 250 commits at most, so the head never comes: no point in waiting.
    func testAHeadPastTheListedCommitsIsNotWaitedFor() async throws {
        commitCount = 251
        set(head: "aaa1111", minute: 0)
        _ = await poll()
        set(head: "bbb2222", minute: 5)
        rest["/repos/octo-org/widgets/pulls/1/commits?per_page=1&page=250"] = #"[{ "sha": "ccc3333", "author": { "login": "alice" } }]"#
        let report = await poll()
        XCTAssertEqual(report.results[account.id]?.stats.held, 0)
        XCTAssertEqual(report.events.filter { $0.kind == .newCommits }.map(\.actor), ["someone"])
    }

    func testTheCommitIReviewedIsAskedOnce() async throws {
        rest["/repos/octo-org/widgets/pulls/1/reviews/77"] = #"{ "id": 77, "commit_id": "aaa1111" }"#
        set(head: "aaa1111", minute: 0, myReview: "CHANGES_REQUESTED")
        _ = await poll()
        var pr = try XCTUnwrap(store.state.prs["PR_1"])
        XCTAssertEqual(pr.myReview?.commitOID, "aaa1111")
        XCTAssertFalse(Attention.movedSinceMyReview(pr))

        set(head: "bbb2222", minute: 5, myReview: "CHANGES_REQUESTED")
        _ = await poll()
        pr = try XCTUnwrap(store.state.prs["PR_1"])
        XCTAssertTrue(Attention.movedSinceMyReview(pr))
        XCTAssertEqual(asked.filter { $0.contains("/reviews/") }.count, 1)
    }

    func testAReviewCommitThatCannotBeReadIsNotMoved() async throws {
        set(head: "aaa1111", minute: 0, myReview: "CHANGES_REQUESTED")
        _ = await poll()
        var pr = try XCTUnwrap(store.state.prs["PR_1"])
        XCTAssertNil(pr.myReview?.commitOID)
        XCTAssertFalse(Attention.movedSinceMyReview(pr))
        XCTAssertNotEqual(Attention.bucket(pr), .reReview)

        // GitHub knows the review, but its commit is gone: moved.
        rest["/repos/octo-org/widgets/pulls/1/reviews/77"] = #"{ "id": 77, "commit_id": null }"#
        set(head: "aaa1111", minute: 5, myReview: "CHANGES_REQUESTED")
        _ = await poll()
        pr = try XCTUnwrap(store.state.prs["PR_1"])
        XCTAssertTrue(Attention.movedSinceMyReview(pr))
    }

    func testTheReviewCommitStaysKnownAfterTheMerge() async throws {
        rest["/repos/octo-org/widgets/pulls/1/reviews/77"] = #"{ "id": 77, "commit_id": "aaa1111" }"#
        set(head: "aaa1111", minute: 0, myReview: "APPROVED")
        _ = await poll()
        set(head: "aaa1111", minute: 5, myReview: "APPROVED", state: "MERGED")
        _ = await poll()
        XCTAssertEqual(store.state.prs["PR_1"]?.state, .merged)
        XCTAssertEqual(store.state.prs["PR_1"]?.myReview?.commitOID, "aaa1111")
    }

    /// Re-review must not stay hidden after a short outage, nor show without a reason during one.
    func testAReviewCommitMissedInAnOutageIsAskedAgain() async throws {
        GitHubClient.retryDelay = .zero
        rest["/repos/octo-org/widgets/pulls/1/reviews/77"] = #"{ "id": 77, "commit_id": "aaa1111" }"#
        restStatus = 503
        set(head: "bbb2222", minute: 0, myReview: "CHANGES_REQUESTED")
        _ = await poll()
        XCTAssertFalse(Attention.movedSinceMyReview(try XCTUnwrap(store.state.prs["PR_1"])))
        restStatus = 200
        _ = await poll()
        XCTAssertTrue(Attention.movedSinceMyReview(try XCTUnwrap(store.state.prs["PR_1"])))
    }

    /// Stored before `commitUnknown`: read again once, though nothing changed on GitHub.
    func testAnOlderVersionsReviewIsReadOnceMore() async throws {
        set(head: "aaa1111", minute: 0, myReview: "CHANGES_REQUESTED")
        _ = await poll()
        store.update { $0.prs["PR_1"]?.myReview?.commitUnknown = nil }
        let refreshes = { [transport] in transport.requests.filter { FakeTransport.operation($0).name == "Refresh" }.count }
        let before = refreshes()
        _ = await poll()
        XCTAssertEqual(store.state.prs["PR_1"]?.myReview?.commitUnknown, true)
        _ = await poll()
        XCTAssertEqual(refreshes(), before + 1)
    }

    func testDefaultBranchIsAskedOncePerRepository() async throws {
        rest["/repos/octo-org/widgets"] = #"{ "default_branch": "trunk" }"#
        set(head: "aaa1111", minute: 0)
        github.prs["PR_2"] = .init(updatedAt: t0, node: prNode("PR_2", number: 2, updatedAt: t0))
        github.involved = ["PR_1", "PR_2"]
        _ = await poll()
        set(head: "aaa1111", minute: 5)
        _ = await poll()
        XCTAssertEqual(store.state.prs.values.map(\.defaultBranch), ["trunk", "trunk"])
        XCTAssertEqual(asked, ["/repos/octo-org/widgets"])
    }

    /// The repository renamed its default branch, which retargets its pull requests.
    func testDefaultBranchIsAskedAgainWhenTheBaseChanged() async throws {
        rest["/repos/octo-org/widgets"] = #"{ "default_branch": "main" }"#
        set(head: "aaa1111", minute: 0)
        _ = await poll()
        store.update {
            $0.prs["PR_1"]?.baseRef = "master"
            $0.prs["PR_1"]?.defaultBranch = "master"
        }
        set(head: "aaa1111", minute: 5)
        _ = await poll()
        XCTAssertEqual(store.state.prs["PR_1"]?.defaultBranch, "main")
    }

    /// Guessing would announce my own push: that pull request waits for the next poll. The others don't.
    func testAnOutageOrRateLimitHoldsBackOnlyThePushedOne() async throws {
        GitHubClient.retryDelay = .zero
        set(author: "dana", head: "aaa1111", minute: 0)
        github.prs["PR_2"] = .init(updatedAt: t0, node: prNode("PR_2", number: 2, updatedAt: t0))
        github.involved = ["PR_1", "PR_2"]
        _ = await poll()
        let troubles: [(Int, [String: String], String)] = [(401, [:], "{}"), (500, [:], "{}"), (502, [:], "{}"), (429, [:], "{}"), (403, ["x-ratelimit-remaining": "0"], "{}"),
                                                           (403, ["Retry-After": "60"], "{}"), (403, [:], #"{ "message": "You have exceeded a secondary rate limit" }"#)]
        for (index, trouble) in troubles.enumerated() {
            (restStatus, restHeaders, restBody) = trouble
            let minute = Double(index + 1) * 5
            set(author: "dana", head: "bbb2222", minute: minute)
            github.prs["PR_2"] = .init(updatedAt: clock.now, node: prNode("PR_2", number: 2, updatedAt: clock.now, body: "edit \(index)"))
            github.involved = ["PR_1", "PR_2"]
            let report = await poll()
            XCTAssertEqual(report.results[account.id]?.status, .ok, "\(trouble)")
            XCTAssertTrue(report.events.isEmpty, "\(trouble)")
            XCTAssertEqual(store.state.prs["PR_1"]?.headOID, "aaa1111", "\(trouble)")
            XCTAssertEqual(store.state.prs["PR_2"]?.updatedAt, clock.now, "\(trouble)")
        }
        restStatus = 200
        newest("bbb2222", by: "dana")
        let events = await poll().events
        XCTAssertEqual(events.filter { $0.kind == .newCommits }.map(\.isOwn), [true])
    }

    /// Its merge and comments must not wait forever.
    func testAPullRequestIsNotHeldBackForever() async throws {
        GitHubClient.retryDelay = .zero
        set(head: "aaa1111", minute: 0)
        _ = await poll()
        restStatus = 500
        set(head: "bbb2222", minute: 5, state: "MERGED")
        for (minutes, held) in [(5.0, 1), (100, 1), (126, 0)] {
            clock.now = t0.addingTimeInterval(minutes * 60 + 10)
            let report = await poll()
            XCTAssertEqual(report.results[account.id]?.stats.held, held)
            XCTAssertEqual(report.events.contains { $0.kind == .newCommits }, held == 0)
        }
        XCTAssertEqual(store.state.prs["PR_1"]?.state, .merged)
    }

    /// Another account stored the held pull request meanwhile: the next push waits its own two hours.
    func testAnOldHoldDoesNotShortenTheNextOne() async throws {
        GitHubClient.retryDelay = .zero
        set(author: "dana", head: "aaa1111", minute: 0)
        _ = await poll()
        restStatus = 500
        set(author: "dana", head: "bbb2222", minute: 5)
        _ = await poll()
        store.update {
            $0.prs["PR_1"]?.headOID = "bbb2222"
            $0.prs["PR_1"]?.updatedAt = t0.addingTimeInterval(300)
        }
        _ = await poll()
        set(author: "dana", head: "ccc3333", minute: 200)
        let report = await poll()
        XCTAssertEqual(report.results[account.id]?.stats.held, 1)
        XCTAssertTrue(report.events.isEmpty)
    }

    func testALongOutageIsNotAskedForEveryPullRequest() async throws {
        GitHubClient.retryDelay = .zero
        let ids = (1...10).map { "PR_\($0)" }
        func all(_ head: String, _ minute: Double) {
            clock.now = t0.addingTimeInterval(minute * 60)
            for (index, id) in ids.enumerated() { github.prs[id] = .init(updatedAt: clock.now, node: prNode(id, number: index + 1, updatedAt: clock.now, head: head)) }
            github.involved = ids
        }
        all("aaa1111", 0)
        _ = await poll()
        let before = asked.count
        restStatus = 503
        all("bbb2222", 5)
        let held = await poll().results[account.id]?.stats.held
        XCTAssertEqual(held, 10)
        XCTAssertEqual(asked.count - before, 6, "three calls, each tried twice")
    }

    func testNothingMoreIsAskedAfterARateLimit() async throws {
        (restStatus, restHeaders) = (403, ["x-ratelimit-remaining": "0"])
        set(head: "aaa1111", minute: 0, myReview: "APPROVED")
        _ = await poll()
        XCTAssertEqual(asked.count, 1)
        XCTAssertNotNil(store.state.prs["PR_1"])
    }

    // MARK: A team asked for a review (without Members: Read)

    /// GitHub names no team, only an error; REST does.
    private func teamAsked(minute: Double) {
        let at = t0.addingTimeInterval(minute * 60)
        let node = prNode("PR_1", number: 1, author: "bob", updatedAt: at, teams: ["core"])
        github.prs["PR_1"] = .init(updatedAt: at, node: node.replacingOccurrences(of: #"{ "__typename": "Team", "slug": "core" }"#, with: "null"))
        github.involved = ["PR_1"]
        github.requested = ["PR_1"]
        teamRefused = true
        clock.now = at.addingTimeInterval(10)
    }
    private static let teamPath = "/repos/octo-org/widgets/pulls/1/requested_reviewers"

    func testATeamsReviewRequestIsNoticed() async throws {
        refused = false
        set(head: "aaa1111", minute: 0)
        _ = await poll()
        teamAsked(minute: 5)
        rest[Self.teamPath] = #"{ "users": [], "teams": [{ "slug": "core" }] }"#
        let report = await poll()
        XCTAssertEqual(report.results[account.id]?.status, .ok, "nothing is missing, so no warning")
        XCTAssertEqual(report.events.filter { $0.kind == .reviewRequested }.map(\.summary), ["via team core"])
        XCTAssertEqual(asked, [Self.teamPath])
    }

    /// The name can wait; the request, and everything else on the pull request, can't.
    func testATeamsReviewRequestIsNoticedDuringAnOutage() async throws {
        GitHubClient.retryDelay = .zero
        defer { GitHubClient.retryDelay = .seconds(3) }
        refused = false
        set(head: "aaa1111", minute: 0)
        _ = await poll()
        teamAsked(minute: 5)
        restStatus = 503
        let during = await poll()
        XCTAssertEqual(during.results[account.id]?.status, .ok)
        XCTAssertEqual(during.events.filter { $0.kind == .reviewRequested }.map(\.summary), [PREvent.unknownTeam])
        restStatus = 200
        rest[Self.teamPath] = #"{ "users": [], "teams": [{ "slug": "core" }] }"#
        teamAsked(minute: 10)
        let after = await poll()
        XCTAssertTrue(after.events.isEmpty, "told once")
        XCTAssertEqual(store.state.prs["PR_1"]?.requestedTeams, ["core"])
    }

    /// Also when another team was asked before mine.
    func testATeamsReviewRequestIsToldOnce() async throws {
        GitHubClient.retryDelay = .zero
        defer { GitHubClient.retryDelay = .seconds(3) }
        refused = false
        teamAsked(minute: 0)
        github.requested = []
        rest[Self.teamPath] = #"{ "users": [], "teams": [{ "slug": "infra" }] }"#
        _ = await poll()
        XCTAssertEqual(store.state.prs["PR_1"]?.requestedTeams, ["infra"])
        restStatus = 503
        teamAsked(minute: 5)
        let during = await poll()
        XCTAssertEqual(during.events.map(\.summary), [PREvent.unknownTeam])
        restStatus = 200
        rest[Self.teamPath] = #"{ "users": [], "teams": [{ "slug": "infra" }, { "slug": "core" }] }"#
        teamAsked(minute: 10)
        let after = await poll()
        XCTAssertTrue(after.events.isEmpty)
    }

    /// The search can still list a pull request whose request is gone; the next request is a new one.
    func testATeamAskedAgainIsNew() async throws {
        refused = false
        func asked(_ teams: [String], minute: Double) {
            clock.now = t0.addingTimeInterval(minute * 60)
            github.prs["PR_1"] = .init(updatedAt: clock.now, node: prNode("PR_1", number: 1, author: "bob", updatedAt: clock.now, teams: teams))
            github.involved = ["PR_1"]
            github.requested = minute == 0 ? [] : ["PR_1"]
        }
        var told: [[String]] = []
        for (index, teams) in [[], ["core"], [], ["core"]].enumerated() {
            asked(teams, minute: Double(index) * 5)
            told.append(await poll().events.map(\.summary))
        }
        XCTAssertEqual(told, [[], ["via team core"], [], ["via team core"]])
    }

    /// The search can list a pull request one poll before its team shows, also for an account that may read everything.
    func testATeamThatShowsAfterTheSearchIsTold() async throws {
        refused = false
        var told: [[String]] = []
        for (index, (teams, listed)) in [([String](), false), ([], true), (["core"], true)].enumerated() {
            clock.now = t0.addingTimeInterval(Double(index) * 300)
            github.prs["PR_1"] = .init(updatedAt: clock.now, node: prNode("PR_1", number: 1, author: "bob", updatedAt: clock.now, teams: teams))
            github.involved = ["PR_1"]
            github.requested = listed ? ["PR_1"] : []
            told.append(await poll().events.map(\.summary))
        }
        XCTAssertEqual(told, [[], [], ["via team core"]])
    }

    /// One answer that is no use must not make the same request new again.
    func testATeamThatStaysHiddenIsSaid() async throws {
        refused = false
        set(head: "aaa1111", minute: 0)
        _ = await poll()
        rest[Self.teamPath] = #"{ "users": [], "teams": [{ "slug": "core" }] }"#
        teamAsked(minute: 5)
        _ = await poll()
        let answer = rest.removeValue(forKey: Self.teamPath)
        teamAsked(minute: 10)
        let report = await poll()
        XCTAssertEqual(report.results[account.id]?.status, .missingPermission(""))
        XCTAssertEqual(store.state.prs["PR_1"]?.requestedTeams, ["core"])
        rest[Self.teamPath] = answer
        teamAsked(minute: 15)
        let events = await poll().events
        XCTAssertTrue(events.isEmpty)
    }

    /// GitHub names nobody outside the organization either, without an error: nothing to ask.
    func testAHiddenReviewerWithoutARefusalIsNotAsked() async throws {
        refused = false
        teamAsked(minute: 0)
        teamRefused = false
        _ = await poll()
        XCTAssertEqual(asked, [])
    }

    func testATokenWithAccessAsksNothingMore() async throws {
        refused = false
        set(head: "aaa1111", minute: 0, myReview: "APPROVED")
        _ = await poll()
        set(head: "bbb2222", minute: 5, myReview: "APPROVED")
        _ = await poll()
        XCTAssertEqual(asked, [])
        XCTAssertEqual(store.state.prs["PR_1"]?.myReview?.commitOID, "aaa1111")
    }

    /// Reviewed, then closed before PullPing saw it: nothing is left to review, so nothing is asked.
    func testAClosedPullRequestsReviewIsNotAsked() async throws {
        set(head: "aaa1111", minute: 0, myReview: "APPROVED", state: "MERGED")
        _ = await poll()
        XCTAssertFalse(asked.contains { $0.contains("/reviews/") })
    }
}
