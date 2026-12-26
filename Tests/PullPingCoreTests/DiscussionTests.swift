import XCTest
@testable import PullPingCore

/// `FakeGitHub` plus discussions and issue comments: the three discussion queries and `LastWords`.
final class FakeDiscussions: @unchecked Sendable {
    struct Said { var id = "", author = "alice", at = t0, body = "Any news?", bot = false, replies: [Said] = [], olderReplies = 0 }
    struct Discussion {
        var number = 1, repo = "dana/app", author = "alice", bot = false, body = "", created = t0.addingTimeInterval(-86_400 * 30), updated = t0
        var closedAt: Date?, reason: String?, mayClose = false, answerable = true, answer: (id: String, by: String, at: Date)?
        var comments: [Said] = [], older = 0
    }
    let github: FakeGitHub
    var items: [String: Discussion] = [:]
    /// What the search returns, in order; nil = every open one, last updated first.
    var found: [String]?
    /// Issue id → author, comments, older ones.
    var issueComments: [String: (author: String, bot: Bool, comments: [Said], older: Int)] = [:]
    /// Operation name → reply instead of the answer; or, for `failIDs`, a 500 for a refresh with one of them.
    var override: [String: FakeTransport.Reply] = [:]
    var failIDs: Set<String> = []
    /// Points left as the discussion queries report them; nil = as the others.
    var remaining: Int?
    lazy var transport = FakeTransport { [unowned self] in self.reply($0) }

    init(_ github: FakeGitHub = FakeGitHub()) { self.github = github }

    static func who(_ login: String, _ bot: Bool) -> String { #"{ "__typename": "\#(bot ? "Bot" : "User")", "login": "\#(login)" }"# }
    static let refused = FakeTransport.Reply(200, [:], Data(#"{ "data": null, "errors": [{ "type": "FORBIDDEN", "path": ["search"], "message": "Resource not accessible by personal access token" }] }"#.utf8))

    private func json(_ said: Said, reply: Bool = false) -> String {
        let replies = said.replies.map { json($0, reply: true) }.joined(separator: ",")
        let inner = reply ? "" : #", "replies": { "totalCount": \#(said.replies.count + said.olderReplies), "nodes": [\#(replies)] }"#
        return #"{ "id": "\#(said.id)", "url": "https://github.com/x#\#(said.id)", "createdAt": "\#(iso(said.at))", "body": "\#(said.body)", "author": \#(Self.who(said.author, said.bot))\#(inner) }"#
    }

    private func node(_ id: String, _ d: Discussion) -> String {
        let answer = d.answer.map { #""isAnswered": true, "answerChosenAt": "\#(iso($0.at))", "answerChosenBy": \#(Self.who($0.by, false)), "answer": { "id": "\#($0.id)", "url": "https://github.com/x#\#($0.id)" }"# }
            ?? #""isAnswered": \#(d.answerable ? "false" : "null"), "answerChosenAt": null, "answerChosenBy": null, "answer": null"#
        let closed = d.closedAt.map { "\"\(iso($0))\"" } ?? "null", reason = d.reason.map { "\"\($0)\"" } ?? "null"
        return #"""
        { "id": "\#(id)", "number": \#(d.number), "title": "Discussion \#(d.number)", "url": "https://github.com/\#(d.repo)/discussions/\#(d.number)", "body": "\#(d.body)",
          "createdAt": "\#(iso(d.created))", "updatedAt": "\#(iso(d.updated))", "closed": \#(d.closedAt != nil), "closedAt": \#(closed), "stateReason": \#(reason),
          "viewerCanClose": false, "viewerCanReopen": \#(d.mayClose), "author": \#(Self.who(d.author, d.bot)),
          "category": { "name": "Q&A", "isAnswerable": \#(d.answerable) }, "repository": { "nameWithOwner": "\#(d.repo)" }, \#(answer),
          "comments": { "totalCount": \#(d.comments.count + d.older), "nodes": [\#(d.comments.map { json($0) }.joined(separator: ","))] } }
        """#
    }

    private func stamp(_ id: String) -> String {
        guard let d = items[id] else { return "null" }
        let answered = d.answerable ? String(d.answer != nil) : "null"
        return #"{ "id": "\#(id)", "updatedAt": "\#(iso(d.updated))", "closed": \#(d.closedAt != nil), "isAnswered": \#(answered) }"#
    }

    private func lastWords(_ id: String) -> String {
        guard let i = issueComments[id] else { return "null" }
        let nodes = i.comments.map { json($0, reply: true) }.joined(separator: ",")
        return #"""
        { "id": "\#(id)", "createdAt": "\#(iso(t0.addingTimeInterval(-9000)))", "author": \#(Self.who(i.author, i.bot)),
          "comments": { "totalCount": \#(i.comments.count + i.older), "nodes": [\#(nodes)] } }
        """#
    }

    private func reply(_ request: URLRequest) -> FakeTransport.Reply {
        let (name, variables) = FakeTransport.operation(request)
        if let reply = override[name] { return reply }
        let ids = variables["ids"] as? [String] ?? []
        let data: String
        switch name {
        case "DiscoverDiscussions":
            let open = items.filter { $0.value.closedAt == nil }.map(\.key).sorted()
            let all: [String] = found ?? open.sorted { items[$0]!.updated > items[$1]!.updated }
            let start = Int(variables["after"] as? String ?? "") ?? 0, more = start + 100 < all.count
            let nodes = all.dropFirst(start).prefix(100).map(stamp).joined(separator: ",")
            data = #""search": { "discussionCount": \#(all.count), "pageInfo": { "hasNextPage": \#(more), "endCursor": "\#(start + 100)" }, "nodes": [\#(nodes)] }"#
        case "DiscussionStamps":
            data = #""nodes": [\#(ids.map(stamp).joined(separator: ","))]"#
        case "RefreshDiscussions":
            if !failIDs.isDisjoint(with: ids) { return (500, [:], Data("oops".utf8)) }
            data = #""nodes": [\#(ids.map { id in items[id].map { node(id, $0) } ?? "null" }.joined(separator: ","))]"#
        case "LastWords":
            data = #""nodes": [\#(ids.map(lastWords).joined(separator: ","))]"#
        default:
            return github.reply(request)
        }
        let rate = #""rateLimit": { "cost": 1, "remaining": \#(remaining ?? github.remaining), "resetAt": "\#(iso(t0.addingTimeInterval(3600)))" }"#
        return (200, [:], Data("{ \"data\": { \(data), \(rate) } }".utf8))
    }

    /// Operation names since request `from`.
    func operations(from: Int = 0) -> [String] { transport.requests[from...].map { FakeTransport.operation($0).name } }
}

final class DiscussionTests: XCTestCase {
    let account = Account(login: "dana")
    let hub = FakeDiscussions()
    let clock = Clock()
    var store = StateStore(url: nil)
    lazy var poller = makePoller(hub)
    private let box = Box()

    /// The poller reads settings on every poll, so one poller can be switched mid-test.
    final class Box: @unchecked Sendable { var settings = AppSettings() }

    override func setUp() { box.settings.trackDiscussions = true }

    func makePoller(_ hub: FakeDiscussions) -> Poller {
        let (clock, box) = (clock, box)
        return Poller(transport: hub.transport, tokenProvider: { _ in "test-token" }, state: store, settings: { box.settings }, now: { clock.now })
    }

    func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    @discardableResult func poll(_ seconds: TimeInterval) async throws -> AccountResult {
        clock.now = at(seconds)
        let result = await poller.poll(account: account)
        return try XCTUnwrap(result)
    }

    /// An empty first sync at t0, then D_1: alice's new question.
    func started() async throws {
        try await poll(0)
        hub.items["D_1"] = .init(created: at(100), updated: at(100))
        try await poll(180)
    }

    func item(_ id: String = "D_1") throws -> TrackedPR { try XCTUnwrap(store.state.prs[id]) }

    // MARK: Search and decoding

    func testQueryFollowsTheWatchList() {
        XCTAssertEqual(DiscussionWatch.query(owned: true, extra: ["octo-org/widgets", "octo-org/*"], excluded: ["dana/old"]),
                       "is:open sort:updated-desc user:@me repo:octo-org/widgets user:octo-org -repo:dana/old")
        XCTAssertNil(DiscussionWatch.query(owned: false, extra: []))
        XCTAssertNil(DiscussionWatch.query(owned: false, extra: ["octo-org/widgets"], excluded: ["Octo-Org/Widgets"]), "negatives alone would search all of GitHub")
    }

    func testDecodesADiscussionWithReplies() async throws {
        let transport = FakeTransport { _ in (200, [:], fixture("refresh-discussions")) }
        let snapshots = try await GitHubClient(transport: transport, token: "t").refreshDiscussions(["D_kwDOTest01", "gone"])
        XCTAssertEqual(snapshots.count, 1)
        let s = snapshots[0]
        XCTAssertEqual([s.repo, s.title, s.authorLogin, s.category, s.stateReason], ["octo-org/widgets", "How do I pin a widget version?", "alice", "Q&A", "RESOLVED"])
        XCTAssertEqual([s.isDiscussion, s.isIssue, s.answered, s.state == .closed, s.viewerMayClose, s.hasOlderComments], [true, false, true, true, true, true])
        XCTAssertEqual(s.url.absoluteString, "https://github.com/octo-org/widgets/discussions/43", "an organization's own address names no repository")
        XCTAssertEqual(s.timeline[0].url?.absoluteString, "https://github.com/orgs/octo-org/discussions/43#discussioncomment-1")
        XCTAssertEqual(s.timeline.map(\.id), ["DC_kwDOTest01", "DC_kwDOTest02", "reply:DC_kwDOTest04", "DC_kwDOTest03", "answered:DC_kwDOTest02"])
        XCTAssertEqual(s.timeline.map(\.actor), ["github-actions", "bob", "alice", "ghost", "alice"])
        XCTAssertEqual(s.timeline.map(\.actorIsBot), [true, false, false, false, false])
    }

    func testAnsweredIsNilWhereTheCategoryTakesNone() async throws {
        hub.items = ["D_1": .init(), "D_2": .init(answerable: false)]
        try await poll(0)
        XCTAssertEqual(try item("D_1").answered, false)
        XCTAssertNil(try item("D_2").answered)
        XCTAssertEqual(try item("D_1").category, "Q&A")
    }

    // MARK: Events

    func testFirstSyncIsSilentThenANewOneNotifies() async throws {
        hub.items["D_0"] = .init(body: "@dana look", created: at(-600), updated: at(-60), comments: [.init(id: "C_0", at: at(-60), body: "@dana?")])
        let first = try await poll(0)
        XCTAssertTrue(first.events.isEmpty)
        XCTAssertEqual([first.stats.discussions, first.stats.discussionsRefreshed], [1, 1])
        XCTAssertEqual(try item("D_0").roles, [.mentioned])
        XCTAssertNil(Attention.needReason(try item("D_0"), counting: [.mentioned]), "read")
        XCTAssertEqual(try item("D_0").watched, true)
        XCTAssertEqual(store.state.discussionsSince?[account.id], ["dana/*": t0])

        hub.items["D_1"] = .init(created: at(100), updated: at(100))
        hub.items["D_2"] = .init(number: 2, author: "helper", bot: true, created: at(110), updated: at(110))
        hub.items["D_3"] = .init(number: 3, author: "dana", created: at(120), updated: at(120))  // mine
        hub.items["D_4"] = .init(number: 4, body: "@dana old", created: at(-86_400 * 90), updated: at(130))  // open before, seen only now
        let next = try await poll(180)
        XCTAssertEqual(Set(next.events.filter { !$0.isOwn }.map(\.id)), ["opened:D_1", "opened:D_2"])
        XCTAssertEqual(next.events.first { $0.id == "opened:D_1" }?.kind, .discussionOpened)
        XCTAssertEqual(next.events.first { $0.id == "opened:D_2" }?.bot, true)
        XCTAssertEqual(try item("D_3").roles, [.author])
        XCTAssertEqual(try item("D_4").roles, [.mentioned], "named in it, without an alert")
        let sent = hub.transport.requests.count
        let quiet = try await poll(360)
        XCTAssertTrue(quiet.events.isEmpty)
        XCTAssertFalse(hub.operations(from: sent).contains("RefreshDiscussions"), "nothing changed")
    }

    func testCommentReplyMentionAndMyOwn() async throws {
        try await started()
        hub.items["D_1"]!.updated = at(300)
        hub.items["D_1"]!.comments = [.init(id: "C_1", author: "bob", at: at(200), replies: [.init(id: "R_1", at: at(250)), .init(id: "R_2", at: at(260), body: "ping @dana")]),
                                      .init(id: "C_2", author: "dana", at: at(300))]
        let result = try await poll(360)
        XCTAssertEqual(result.events.map(\.id), ["C_1", "reply:R_1", "reply:R_2", "C_2"])
        XCTAssertEqual(result.events.map(\.kind), [.comment, .comment, .mentioned, .comment])
        XCTAssertEqual(result.events.map(\.isOwn), [false, false, false, true])
        XCTAssertEqual(PopupText.context(result.events[1], pr: try item()), "alice replied")
        XCTAssertEqual(try item().roles, [.commenter, .mentioned])

        // My comment fell out of the last 20: I still take part. Old nodes are not told again.
        hub.items["D_1"]!.updated = at(500)
        hub.items["D_1"]!.comments = [.init(id: "C_1", author: "bob", at: at(200)), .init(id: "C_3", at: at(500))]
        let later = try await poll(540)
        XCTAssertEqual(later.events.map(\.id), ["C_3"])
        XCTAssertEqual(Notify.reason(later.events[0], pr: try item(), updates: .everything), .newComments)
        XCTAssertEqual(try item().roles, [.commenter, .mentioned])
    }

    func testAnswerMarked() async throws {
        try await started()
        // Even if marking one did not move the date.
        hub.items["D_1"]!.answer = (id: "C_1", by: "alice", at: at(200))
        let marked = try await poll(360)
        XCTAssertEqual(marked.events.map(\.id), ["answered:C_1"])
        XCTAssertEqual(marked.events.map(\.kind), [.answered])
        XCTAssertEqual(marked.events.map(\.actor), ["alice"])
        XCTAssertEqual(marked.events[0].url?.absoluteString, "https://github.com/x#C_1")
        XCTAssertEqual(try item().answered, true)
        hub.items["D_1"]!.answer = (id: "C_2", by: "dana", at: at(400))
        hub.items["D_1"]!.updated = at(400)
        let mine = try await poll(540)
        XCTAssertEqual(mine.events.map(\.id), ["answered:C_2"])
        XCTAssertEqual(mine.events.map(\.isOwn), [true])
    }

    /// GitHub names no closer: an alert only when it can't have been me.
    func testClosedAndReopened() async throws {
        try await started()
        hub.items["D_1"]!.closedAt = at(300)
        hub.items["D_1"]!.reason = "RESOLVED"
        hub.items["D_1"]!.updated = at(300)
        let closed = try await poll(360)
        XCTAssertEqual(closed.events.map(\.id), ["closed:\(iso(at(300)))"])
        XCTAssertEqual(closed.events.map(\.actor), ["someone"])
        XCTAssertEqual(closed.events.map(\.isOwn), [false])
        XCTAssertEqual(PopupText.sentence(closed.events[0], reason: .update, pr: try item(), now: clock.now), "someone closed it as resolved")
        XCTAssertEqual(try item().state, .closed)
        let again = try await poll(400)
        XCTAssertTrue(again.events.isEmpty)

        hub.items["D_1"]!.closedAt = nil
        hub.items["D_1"]!.mayClose = true
        hub.items["D_1"]!.updated = at(500)
        let reopened = try await poll(540)
        XCTAssertEqual(reopened.events.map(\.kind), [.reopened])
        XCTAssertEqual(reopened.events.map(\.isOwn), [true], "I may do that, so it may have been me")
        XCTAssertEqual(try item().state, .open)

        store.update { $0.prs["D_1"]?.closedAt = nil }
        hub.items["D_1"]!.closedAt = self.at(600)
        try await poll(660)
        try await poll(660 + 86_400 * 60)
        XCTAssertNil(store.state.prs["D_1"], "past retention")
    }

    func testMyOwnDiscussionClosedStaysQuiet() async throws {
        try await poll(0)
        hub.items["D_1"] = .init(author: "dana", created: at(100), updated: at(100))
        try await poll(180)
        hub.items["D_1"]!.closedAt = at(300)
        let closed = try await poll(360)
        XCTAssertEqual(closed.events.map(\.isOwn), [true])
    }

    /// The documented limit: a reply under a comment that is not among the last 20 gives no event, but the item is updated.
    func testReplyUnderAnOldCommentIsMissed() async throws {
        try await started()
        hub.items["D_1"]!.older = 5
        hub.items["D_1"]!.updated = at(300)
        let result = try await poll(360)
        XCTAssertTrue(result.events.isEmpty)
        XCTAssertEqual(try item().updatedAt, at(300))
    }

    func testALongDiscussionStartsWithADayOfHistory() async throws {
        var comments: [FakeDiscussions.Said] = []
        for i in 0..<20 {
            let daysAgo = Double(20 - i), reply = FakeDiscussions.Said(id: "R_\(i)", at: at(-3600 - Double(i)))
            comments.append(.init(id: "C_\(i)", author: i == 0 ? "dana" : "bob", at: at(-86_400 * daysAgo - 100), replies: [reply]))
        }
        hub.items["D_1"] = .init(comments: comments)
        try await poll(0)
        XCTAssertEqual(try item().events.count, 20, "the replies only")
        XCTAssertEqual(try item().roles, [.commenter])
    }

    // MARK: The switch and the watch list

    /// Off (the default): the requests of a poll are the ones from before, on every poll.
    func testOffSendsNothingMore() async throws {
        box.settings.trackDiscussions = false
        hub.items["D_1"] = .init()
        hub.github.prs["PR_1"] = .init(updatedAt: t0, node: prNode("PR_1", number: 1, updatedAt: t0))
        hub.github.prs["I_1"] = .init(updatedAt: t0, node: issueNode("I_1", number: 1, author: "alice", updatedAt: t0, repo: "dana/app", createdAt: at(-600)), issue: true)
        hub.github.prs["I_2"] = .init(updatedAt: t0, node: issueNode("I_2", number: 2, author: "alice", updatedAt: t0), issue: true)
        (hub.github.involved, hub.github.issues, hub.github.watched) = (["PR_1"], ["I_2"], ["I_1"])
        hub.issueComments["I_1"] = (author: "alice", bot: false, comments: [], older: 0)
        let searches = Array(repeating: "Discover", count: 5)
        try await poll(0)
        XCTAssertEqual(hub.operations(), searches + ["Refresh", "LastWords"])
        XCTAssertEqual(FakeTransport.operation(hub.transport.requests.last!).variables["ids"] as? [String], ["I_1"], "mine only")
        var sent = hub.transport.requests.count
        // PR_1 has been refreshed for `autoMerge` by now; an unchanged poll is the searches alone.
        try await poll(180)
        XCTAssertFalse(hub.operations(from: sent).contains { !["Discover", "Refresh"].contains($0) })
        // Someone else's issue changed: no last word asked.
        hub.github.prs["I_2"]!.updatedAt = at(200)
        hub.github.prs["I_2"]!.node = issueNode("I_2", number: 2, author: "alice", updatedAt: at(200))
        sent = hub.transport.requests.count
        try await poll(360)
        XCTAssertFalse(hub.operations(from: sent).contains { !["Discover", "Refresh"].contains($0) })
        XCTAssertNil(store.state.baselinedDiscussionAccounts)
    }

    func testTurningItOffForgetsThem() async throws {
        try await started()
        box.settings.trackDiscussions = false
        let sent = hub.transport.requests.count
        try await poll(360)
        XCTAssertFalse(hub.operations(from: sent).contains { $0.contains("Discussion") || $0 == "Stamps" })
        XCTAssertNil(store.state.prs["D_1"])
        XCTAssertEqual(store.state.baselinedDiscussionAccounts, [])
        XCTAssertNil(store.state.discussionsSince?[account.id])
        XCTAssertNil(store.state.discussionsPolledAt?[account.id])

        hub.items["D_2"] = .init(created: at(400), updated: at(400))  // opened while off
        box.settings.trackDiscussions = true
        let on = try await poll(540)
        XCTAssertTrue(on.events.isEmpty)
        XCTAssertNotNil(store.state.prs["D_2"])
    }

    /// The main part's stamps know no discussions: one would come back as deleted.
    func testTrackedDiscussionsStayOutOfTheMainStamps() async throws {
        box.settings.trackIssues = false  // works without Track Issues
        try await started()
        hub.found = []  // past the search's 500
        let sent = hub.transport.requests.count
        try await poll(360)
        XCTAssertEqual(hub.operations(from: sent).filter { $0.contains("tamps") }, ["DiscussionStamps"])
        XCTAssertNotNil(store.state.prs["D_1"])
        hub.items["D_1"] = nil  // deleted
        try await poll(540)
        XCTAssertNil(store.state.prs["D_1"])
    }

    func testLeavingTheWatchListDropsWhatIHaveNoPartIn() async throws {
        box.settings.watchedIssueRepos = ["octo-org/*"]
        hub.items["D_1"] = .init(repo: "octo-org/widgets")
        hub.items["D_2"] = .init(number: 2, repo: "octo-org/widgets", comments: [.init(id: "C_1", author: "dana", at: at(-86_400 * 3))])
        hub.items["D_3"] = .init(number: 3, repo: "octo-org/tools")
        try await poll(0)
        XCTAssertEqual(store.state.prs.count, 3)
        box.settings.excludedIssueRepos = ["octo-org/widgets"]
        hub.found = ["D_3"]
        try await poll(180)
        XCTAssertEqual(Set(store.state.prs.keys), ["D_2", "D_3"])
        XCTAssertEqual(try item("D_2").watched, false)
        box.settings.watchedIssueRepos = []
        hub.found = []
        try await poll(360)
        XCTAssertEqual(Set(store.state.prs.keys), ["D_2"])

        // Back on the list: silent, also for one opened meanwhile and long before this poll.
        box.settings.watchedIssueRepos = ["octo-org/*"]
        box.settings.excludedIssueRepos = []
        hub.items["D_4"] = .init(number: 4, repo: "octo-org/tools", created: at(400), updated: at(400))
        hub.found = nil
        let back = try await poll(540)
        XCTAssertTrue(back.events.isEmpty)
        XCTAssertEqual(store.state.prs.count, 4)
    }

    func testStopTrackingAndComingBack() async throws {
        try await started()
        store.update { $0.prs["D_1"] = nil; $0.ignoredIDs = ["D_1"] }
        let sent = hub.transport.requests.count
        try await poll(1200)
        XCTAssertNil(store.state.prs["D_1"])
        XCTAssertFalse(hub.operations(from: sent).contains("RefreshDiscussions"))
        store.update { $0.ignoredIDs = [] }
        let back = try await poll(1800)
        XCTAssertNotNil(store.state.prs["D_1"])
        XCTAssertTrue(back.events.isEmpty, "not new again")
    }

    func testMutedRepositoryAndTheHundredAPollLimit() async throws {
        store.update { $0.mutedRepos = ["dana/app"] }
        for i in 1...150 { hub.items["D_\(i)"] = .init(number: i, updated: at(-Double(i))) }
        try await poll(0)
        XCTAssertEqual(store.state.prs.count, 100)
        XCTAssertNotNil(store.state.prs["D_1"], "last updated first")
        XCTAssertNil(store.state.prs["D_150"])
        XCTAssertTrue(try item("D_1").muted && item("D_1").mutedByRepo)
        let rest = try await poll(180)
        XCTAssertTrue(rest.events.isEmpty)
        XCTAssertEqual(store.state.prs.count, 150)
        XCTAssertEqual(hub.operations().filter { $0 == "DiscoverDiscussions" }.count, 4, "two pages a poll")
    }

    func testLowRateLimitReadsNoDiscussions() async throws {
        hub.github.remaining = 200
        hub.items["D_1"] = .init()
        let result = try await poll(0)
        guard case .rateLimited = result.status else { return XCTFail("\(result.status)") }
        XCTAssertFalse(hub.operations().contains { $0.contains("Discussion") })

        // Used up by the search: found, not read.
        (hub.github.remaining, hub.remaining) = (4000, 200)
        let stopped = try await poll(180)
        XCTAssertEqual(stopped.status, .ok)
        XCTAssertFalse(hub.operations().contains("RefreshDiscussions"))
        XCTAssertNil(store.state.baselinedDiscussionAccounts)
    }

    func testIgnoredBotsMentionGivesNoPart() async throws {
        box.settings.ignoreBots = true
        hub.items["D_1"] = .init(author: "helper", bot: true, body: "@dana welcome")
        try await poll(0)
        XCTAssertEqual(try item().roles, [])
    }

    // MARK: Failures

    func seedPullRequest(updated: Date, timeline: String = "") {
        hub.github.prs["PR_1"] = .init(updatedAt: updated, node: prNode("PR_1", number: 1, updatedAt: updated, timeline: timeline))
        hub.github.involved = ["PR_1"]
    }

    /// The pull request's comment is told once, its polling goes on, and the discussion opened meanwhile is still new later.
    func testAFailedDiscussionPartLosesNothing() async throws {
        seedPullRequest(updated: t0)
        try await poll(0)
        seedPullRequest(updated: at(100), timeline: #"{ "__typename": "IssueComment", "id": "IC_1", "createdAt": "\#(iso(at(100)))", "url": null, "body": "Hi", "author": { "login": "bob" } }"#)
        hub.items["D_1"] = .init(created: at(100), updated: at(100))
        hub.override["DiscoverDiscussions"] = (500, [:], Data("oops".utf8))
        let failed = try await poll(180)
        XCTAssertEqual(failed.status, .ok)
        XCTAssertEqual(failed.events.map(\.id), ["IC_1"])
        XCTAssertEqual(store.state.discussionsPolledAt?[account.id], t0)
        try await poll(360)  // the second failure in a row: the next poll leaves discussions out
        var sent = hub.transport.requests.count
        hub.override = [:]
        let timer = await poller.pollAll(accounts: [account], reason: .timer)
        XCTAssertEqual(timer.results[account.id]?.status, .ok, "the account itself is not backed off")
        XCTAssertFalse(hub.operations(from: sent).contains("DiscoverDiscussions"))
        sent = hub.transport.requests.count
        let back = try await poll(360 + 1800)
        XCTAssertEqual(back.events.map(\.id), ["opened:D_1"])
    }

    func testAFailedBatchKeepsTheOthersAndIsReadLater() async throws {
        try await poll(0)
        for i in 10..<50 { hub.items["D_\(i)"] = .init(number: i, created: at(600), updated: at(1100 - Double(i))) }
        hub.failIDs = ["D_10"]
        let partial = try await poll(1200)
        XCTAssertEqual(partial.status, .ok)
        XCTAssertEqual(partial.events.count, 20)
        hub.failIDs = []
        let sent = hub.transport.requests.count
        let rest = try await poll(2400)
        XCTAssertEqual(rest.events.count, 20, "still new")
        XCTAssertTrue(Set(rest.events.map(\.id)).isDisjoint(with: partial.events.map(\.id)))
        XCTAssertEqual(hub.operations(from: sent).filter { $0 == "RefreshDiscussions" }.count, 1)
    }

    func testMissingPermissionShowsAndIsNoFirstSync() async throws {
        hub.override["DiscoverDiscussions"] = FakeDiscussions.refused
        for i in 0..<4 {
            let result = try await poll(Double(i) * 180)
            XCTAssertEqual(result.status, .missingPermission("Discussions"), "it shows on every poll")
        }
        // The same with an empty answer beside the refusal.
        let empty = #""search": { "discussionCount": 1, "pageInfo": { "hasNextPage": false, "endCursor": null }, "nodes": [null] }"#
        let error = #"{ "type": "FORBIDDEN", "path": ["search", "nodes", 0], "message": "Resource not accessible by integration" }"#
        hub.override["DiscoverDiscussions"] = (200, [:], Data("{ \"data\": { \(empty) }, \"errors\": [\(error)] }".utf8))
        let partial = try await poll(700)
        XCTAssertEqual(partial.status, .missingPermission("Discussions"))
        XCTAssertNil(store.state.baselinedDiscussionAccounts)
        hub.override = [:]
        hub.items["D_1"] = .init(created: at(500), updated: at(500))
        let allowed = try await poll(720)
        XCTAssertEqual(allowed.status, .ok)
        XCTAssertTrue(allowed.events.isEmpty)
    }

    /// Stamps refused (null nodes with an error) are not deletions.
    func testRefusedStampsKeepTheDiscussion() async throws {
        try await started()
        hub.found = []
        hub.override["DiscussionStamps"] = (200, [:], Data(#"{ "data": { "nodes": [null] }, "errors": [{ "type": "FORBIDDEN", "path": ["nodes", 0], "message": "Resource not accessible by integration" }] }"#.utf8))
        let result = try await poll(360)
        XCTAssertEqual(result.status, .missingPermission("Discussions"))
        XCTAssertNotNil(store.state.prs["D_1"])
    }

    // MARK: Two accounts

    func testTwoAccountsTellItOnce() async throws {
        let erin = Account(login: "erin"), other = FakeDiscussions(FakeGitHub())
        other.github.login = "erin"
        box.settings.watchedIssueRepos = ["octo-org/*"]
        let erinPoller = makePoller(other)
        try await poll(0)
        hub.items["D_1"] = .init(repo: "octo-org/widgets", created: at(100), updated: at(100))
        let first = try await poll(180)
        XCTAssertEqual(first.events.map(\.id), ["opened:D_1"])

        // erin's first sync refreshes the one dana tracks: it stays unread, and what is new on it is told.
        hub.items["D_1"]!.comments = [.init(id: "C_1", at: at(200))]
        hub.items["D_1"]!.updated = at(200)
        other.items = hub.items
        other.items["D_2"] = .init(number: 2, repo: "erin/app", created: at(150), updated: at(150))
        clock.now = at(240)
        let result = await erinPoller.poll(account: erin)
        XCTAssertEqual(result?.events.map(\.id), ["C_1"])
        XCTAssertEqual(try item().accountID, erin.id)
        XCTAssertGreaterThan(Attention.unread(try item()), 0)
        XCTAssertEqual(try item("D_2").watched, true)
        let again = try await poll(360)
        XCTAssertTrue(again.events.isEmpty)
        XCTAssertEqual(store.state.prs.count, 2, "each account cleans up its own only")
    }

    func testOpenedByMyOtherAccountIsNotNew() async throws {
        let erin = Account(login: "erin", enabled: false)
        _ = await poller.pollAll(accounts: [account, erin], reason: .timer)
        hub.items["D_1"] = .init(author: "Erin", created: at(100), updated: at(100))
        clock.now = at(180)
        let report = await poller.pollAll(accounts: [account, erin], reason: .timer)
        XCTAssertTrue(report.events.isEmpty)
        XCTAssertEqual(try item().lastWord?.waits, false)
    }
}
