import XCTest
@testable import PullPingCore

/// Track Pull Requests: open pull requests in Other Repositories, also the ones I have no part in (`TrackedPR.isListOnly`).
final class PullWatchTests: XCTestCase {
    final class Box: @unchecked Sendable { var settings = AppSettings(), automations: [Automation] = [] }
    let account = Account(login: "dana"), erin = Account(login: "erin")
    let github = FakeGitHub(), erins = FakeGitHub(), clock = Clock(), box = Box(), store = StateStore(url: nil)
    lazy var poller = Poller(transport: SwitchTransport { [github, erins] in $0 == "erin-token" ? erins.transport : github.transport },
                             tokenProvider: { "\($0.login)-token" }, state: store, settings: { [box] in box.settings },
                             automations: { [box] in box.automations }, now: { [clock] in clock.now })

    /// One poller, a GitHub per token.
    struct SwitchTransport: GraphQLTransport {
        let pick: @Sendable (String) -> FakeTransport
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            return try await pick(String(header.split(separator: " ").last ?? "")).send(request)
        }
    }

    override func setUp() { configure() }

    func configure() {
        erins.login = "erin"
        box.settings.watchOwnedIssues = false
        box.settings.watchedIssueRepos = ["octo-org/*"]
        box.settings.trackPullRequests = true
    }

    func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    /// An open pull request in the watched search, by default alice's.
    func pull(_ id: String, _ number: Int, created: Date, updated: Date? = nil, author: String = "alice", state: String = "OPEN", head: String = "aaa1111",
              ci: String? = nil, requested: [String] = [], timeline: String = "", repo: String = "octo-org/widgets", bot: Bool = false, body: String = "",
              on github: FakeGitHub? = nil) {
        let github = github ?? self.github, updated = updated ?? created
        github.prs[id] = .init(updatedAt: updated, state: state, node: prNode(id, number: number, author: author, updatedAt: updated, state: state, head: head, ci: ci,
                                                                              requested: requested, timeline: timeline, repo: repo, createdAt: created, bot: bot, body: body))
        github.pulls.removeAll { $0 == id }
        if state == "OPEN" { github.pulls.insert(id, at: 0) }
    }

    @discardableResult
    func poll(_ minutes: Double) async throws -> AccountResult {
        clock.now = at(minutes)
        let result = await poller.poll(account: account)
        return try XCTUnwrap(result)
    }

    func opened(_ events: [PREvent]) -> [String] { events.filter { $0.kind == .pullOpened && !$0.isOwn }.map(\.prID) }
    func refreshed(_ github: FakeGitHub? = nil) -> [String] {
        (github ?? self.github).transport.requests.map(FakeTransport.operation).filter { $0.name == "Refresh" }.flatMap { $0.variables["ids"] as! [String] }
    }

    // MARK: Finding and announcing

    func testOffByDefaultAndItsOwnSearch() async throws {
        XCTAssertFalse(AppSettings().trackPullRequests)
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).trackPullRequests)
        box.settings.excludedIssueRepos = ["octo-org/legacy"]
        try await poll(0)
        XCTAssertEqual(github.transport.lastPullsQuery(), "is:pr is:open archived:false sort:created-desc user:octo-org -repo:octo-org/legacy")
        XCTAssertEqual(github.transport.lastDiscoverQueries().count, 6, "one more search")
        box.settings.trackIssues = false
        try await poll(3)
        XCTAssertNotNil(github.transport.lastPullsQuery(), "whether or not issues are on")
        box.settings.watchedIssueRepos = []
        try await poll(6)
        XCTAssertNil(github.transport.lastPullsQuery(), "an empty list searches nothing")
        XCTAssertEqual(store.state.pullsSince, [account.id: [:]])
        box.settings.watchedIssueRepos = ["octo-org/*"]
        box.settings.trackPullRequests = false
        try await poll(9)
        XCTAssertNil(github.transport.lastPullsQuery())
        XCTAssertNil(store.state.pullsSince)
    }

    /// Turning it on lists what is open quietly; one opened later is announced once and never needs me.
    func testTheFirstSyncIsSilentThenANewOneIsAnnounced() async throws {
        box.settings.trackPullRequests = false
        try await poll(0)
        pull("PR_1", 1, created: at(-600))
        pull("PR_2", 2, created: at(2))  // since the last poll, but before the switch
        box.settings.trackPullRequests = true
        let first = try await poll(3)
        XCTAssertTrue(first.events.filter { !$0.isOwn }.isEmpty)
        XCTAssertEqual(first.stats.watchedPulls, 2)
        XCTAssertEqual(store.state.prs.values.filter(\.isListOnly).count, 2)
        XCTAssertEqual(store.state.pullsSince, [account.id: ["octo-org/*": at(3)]])

        pull("PR_3", 3, created: at(5), body: "Adds a cache.")
        let next = try await poll(6)
        XCTAssertEqual(opened(next.events), ["PR_3"])
        let pr = try XCTUnwrap(store.state.prs["PR_3"]), event = try XCTUnwrap(pr.events.first)
        XCTAssertEqual([event.id, event.actor, event.summary], ["opened:PR_3", "alice", "Adds a cache."])
        XCTAssertEqual(Notify.reason(event, pr: pr, updates: AppSettings().updates), .update)
        XCTAssertNil(Notify.reason(event, pr: pr, updates: UpdateRules(kinds: [])), "off in the Updates checklist")
        XCTAssertNil(Attention.needReason(pr))
        XCTAssertEqual(Attention.bucket(pr), .watching)
        XCTAssertEqual(Attention.lead(pr)?.text, "New pull request by @alice")
        let again = try await poll(9)
        XCTAssertTrue(again.events.isEmpty, "once")
    }

    func testMyOwnAndABotsPullRequestsAreQuiet() async throws {
        _ = await poller.pollAll(accounts: [account, erin], reason: .timer)
        pull("PR_1", 1, created: at(1), author: "erin")
        pull("PR_2", 2, created: at(1), author: "dana")
        pull("PR_3", 3, created: at(1), author: "renovate", bot: true)
        github.involved = ["PR_2"]
        box.settings.ignoreBots = true
        let quiet = try await poll(3)
        XCTAssertTrue(quiet.events.filter { !$0.isOwn }.isEmpty)
        XCTAssertEqual(store.state.prs["PR_2"]?.isListOnly, false)
        box.settings.ignoreBots = false
        pull("PR_4", 4, created: at(4), author: "renovate", bot: true)
        let loud = try await poll(6)
        XCTAssertEqual(opened(loud.events), ["PR_4"], "listed as new")
        XCTAssertNil(Notify.reason(loud.events[0], pr: store.state.prs["PR_4"]!, updates: .everything), "a bot's pops up nowhere, whatever Ignore Bots says")
    }

    /// One that asks for my review says that, not that it is new, also when only the list finds it yet.
    func testOneThatInvolvesMeHasItsOwnEvent() async throws {
        try await poll(0)
        pull("PR_1", 1, created: at(1), requested: [me])
        let result = try await poll(3)
        XCTAssertEqual(result.events.filter { !$0.isOwn }.map(\.kind), [.reviewRequested])
        XCTAssertEqual(store.state.prs["PR_1"]?.isListOnly, false)
        XCTAssertEqual(Attention.needReason(store.state.prs["PR_1"]!), .toReview)
    }

    // MARK: Cost

    /// CI that runs is waited for on a pull request that involves me, not on one that is only on the list.
    func testAListOnlyPullRequestIsReadAgainOnlyWhenItChanges() async throws {
        pull("PR_1", 1, created: at(-60), ci: "PENDING")
        github.prs["PR_2"] = .init(updatedAt: t0, node: prNode("PR_2", number: 2, updatedAt: t0, ci: "PENDING"))
        github.involved = ["PR_2"]
        try await poll(0)
        for minute in [3.0, 6, 9] { try await poll(minute) }
        XCTAssertEqual(refreshed().filter { $0 == "PR_1" }.count, 1)
        XCTAssertEqual(refreshed().filter { $0 == "PR_2" }.count, 4, "mine: as before")
        pull("PR_1", 1, created: at(-60), updated: at(10), ci: "SUCCESS")
        try await poll(12)
        XCTAssertEqual(refreshed().filter { $0 == "PR_1" }.count, 2)
        XCTAssertEqual(store.state.prs["PR_1"]?.ci, .success)
    }

    /// CI's end does not change the pull request: a hook that waits for it still gets it, on that one only.
    func testAHookWaitsForCI() async throws {
        for n in [1, 2] { pull("PR_\(n)", n, created: at(-60), ci: "PENDING") }
        try await poll(0)
        var hook = Automation(name: "H", kinds: [.ciPassed], workingDirectory: "/tmp")
        hook.pr = PRRef(repo: "octo-org/widgets", number: 1)
        box.automations = [hook]
        for n in [1, 2] { pull("PR_\(n)", n, created: at(-60), ci: "SUCCESS") }
        let result = try await poll(3)
        XCTAssertEqual(result.events.map(\.kind), [.ciPassed])
        XCTAssertEqual(result.events.map(\.prID), ["PR_1"])
        XCTAssertEqual(refreshed().filter { $0 == "PR_2" }.count, 1)
    }

    /// The same for an update ticked at level Everything, and for a rule that applies there: without them nobody asked for CI.
    func testAnUpdateOrARuleWaitsForCI() async throws {
        var rule = Automation(name: "R", kinds: [.ciFailed], workingDirectory: "/tmp")
        (rule.appliesTo, rule.sessionID) = ([.watched], Automation.linkedSession)
        var other = rule
        other.appliesTo = [.involved]
        let cases: [(String, waits: Bool, (inout AppSettings) -> Void, [Automation])] = [
            ("a rule", true, { _ in }, [rule]), ("a rule for others", false, { _ in }, [other]),
            ("ticked", true, { $0.everythingRepos = ["octo-org/*"]; $0.updateKinds.insert(.ciFailed) }, []),
            ("ticked, New Items", false, { $0.updateKinds.insert(.ciFailed) }, []), ("not ticked", false, { $0.everythingRepos = ["octo-org/*"] }, []),
        ]
        for (what, waits, change, automations) in cases {
            store.update { $0 = TrackedState() }
            box.settings = AppSettings()
            configure()
            change(&box.settings)
            box.automations = automations
            pull("PR_1", 1, created: at(-60), ci: "PENDING")
            try await poll(0)
            pull("PR_1", 1, created: at(-60), ci: "FAILURE")
            let result = try await poll(3)
            XCTAssertEqual(result.events.map(\.kind), waits ? [.ciFailed] : [], what)
        }
    }

    /// A request for my review makes it mine to follow, found by my search or not; once withdrawn it is only on the list again.
    func testInvolvedAndBack() async throws {
        pull("PR_1", 1, created: at(-60))
        try await poll(0)
        pull("PR_1", 1, created: at(-60), updated: at(1), requested: [me])
        github.requested = ["PR_1"]
        let asked = try await poll(3)
        XCTAssertEqual(asked.events.map(\.kind), [.reviewRequested])
        XCTAssertEqual(store.state.prs["PR_1"]?.isListOnly, false)
        pull("PR_1", 1, created: at(-60), updated: at(4))
        github.requested = []
        try await poll(6)
        XCTAssertEqual(store.state.prs["PR_1"]?.isListOnly, true)
        github.involved = ["PR_1"]  // nothing on it changed, but a search of mine has it now
        try await poll(9)
        XCTAssertEqual(store.state.prs["PR_1"]?.isListOnly, false)
        box.settings.trackPullRequests = false
        try await poll(12)
        XCTAssertNotNil(store.state.prs["PR_1"])
    }

    /// The opening comes first, and Mark as Unread brings it back.
    func testOpeningIsFirstAndCanBeUnreadAgain() async throws {
        try await poll(0)
        pull("PR_1", 1, created: at(1), updated: at(2), timeline: """
            { "__typename": "IssueComment", "id": "IC_1", "createdAt": "\(iso(at(2)))", "url": "https://github.com/x", "body": "Hi", "author": { "login": "bob" } }
            """)
        let result = try await poll(3)
        XCTAssertEqual(result.events.map(\.kind), [.pullOpened, .comment])
        var pr = try XCTUnwrap(store.state.prs["PR_1"])
        var comment = event(.comment)
        comment.at = at(5)
        pr.events.append(comment)
        Attention.markRead(&pr, now: at(6))
        XCTAssertNil(Attention.lead(pr))
        Attention.markUnread(&pr)
        XCTAssertEqual(Attention.lead(pr)?.text, "New pull request by @alice")
    }

    /// Settings saved before the switch get the new kind ticked; one unticked later stays so.
    func testSavedSettingsGainTheKind() throws {
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        (old["trackPullRequests"], old["updateKinds"]) = (nil, ["merged"])
        var settings = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(settings.updateKinds, [.merged, .pullOpened])
        settings.updateKinds = [.merged]
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)).updateKinds, [.merged])
    }

    /// Issues and pull requests share the 100 new ones a poll, the newest of both first.
    func testTheCapIsShared() async throws {
        box.settings.watchedIssueRepos = []
        try await poll(0)
        for n in 1...80 {
            pull("PR_\(n)", n, created: at(-1000 + Double(n)))  // the highest number is the newest
            github.prs["I_\(n)"] = .init(updatedAt: t0, node: issueNode("I_\(n)", number: 1000 + n, author: "alice", updatedAt: t0, createdAt: at(-1000 + Double(n))), issue: true)
            github.watched.insert("I_\(n)", at: 0)
        }
        box.settings.watchedIssueRepos = ["octo-org/*"]
        let first = try await poll(3)
        XCTAssertEqual(first.stats.new, 100)
        XCTAssertEqual(store.state.prs.values.filter(\.isListOnly).map(\.number).min(), 31, "the 50 newest")
        XCTAssertEqual(store.state.prs.count, 100)
        XCTAssertTrue(store.state.prs.values.allSatisfy { $0.foundByList == $0.isPullRequest })
        let second = try await poll(6)
        XCTAssertEqual(second.stats.new, 60)
        XCTAssertTrue((first.events + second.events).filter { !$0.isOwn }.isEmpty)
    }

    // MARK: Clean-up

    func testTheyGoWithTheSwitchTheListAndAnExclusion() async throws {
        let leave: [(String, (inout AppSettings) -> Void)] = [
            ("off", { $0.trackPullRequests = false }), ("off the list", { $0.watchedIssueRepos = ["octo-org/other"] }),
            ("excluded", { $0.excludedIssueRepos = ["octo-org/widgets"] }),
        ]
        for (what, change) in leave {
            store.update { $0 = TrackedState() }
            configure()
            box.settings.excludedIssueRepos = []
            pull("PR_1", 1, created: at(-60))
            pull("PR_2", 2, created: at(-60))
            pull("PR_3", 3, created: at(-60))
            github.involved = ["PR_2"]  // I wrote there long ago: no role is known, but it is mine to follow
            try await poll(0)
            XCTAssertEqual(store.state.prs["PR_2"]?.isListOnly, false, what)
            pull("PR_3", 3, created: at(-60), updated: at(1), state: "MERGED")
            try await poll(3)
            XCTAssertEqual(store.state.prs["PR_3"]?.state, .merged, "kept as long as any merged one")
            change(&box.settings)
            github.pulls = []
            let result = try await poll(6)
            XCTAssertEqual(Set(store.state.prs.keys), ["PR_2"], what)
            XCTAssertEqual(result.events, [], what)
            XCTAssertTrue(store.state.ignoredIDs.isEmpty, what)
        }
        // Off, then on again: listed quietly, though one was opened meanwhile.
        box.settings = AppSettings()
        try await poll(7)
        configure()
        pull("PR_4", 4, created: at(8))
        let back = try await poll(9)
        XCTAssertNotNil(store.state.prs["PR_4"])
        XCTAssertTrue(back.events.filter { !$0.isOwn }.isEmpty)
    }

    /// GitHub finds a renamed repository by its old name: its pull requests are not dropped and read again on every poll.
    func testARenamedRepositoryStays() async throws {
        box.settings.watchedIssueRepos = ["octo-org/old"]
        pull("PR_1", 1, created: at(-60), repo: "octo-org/new")
        for minute in [0.0, 3, 6] { try await poll(minute) }
        XCTAssertNotNil(store.state.prs["PR_1"])
        XCTAssertEqual(refreshed(), ["PR_1"])
    }

    // MARK: My own repositories, and the level

    /// My Repositories are on the same list: someone else's pull request there is announced, and stays with either account's poll.
    func testMyOwnRepositoriesAreWatchedToo() async throws {
        (box.settings.watchOwnedIssues, box.settings.watchedIssueRepos) = (true, [])
        _ = await poller.pollAll(accounts: [account, erin], reason: .timer)
        XCTAssertEqual(github.transport.lastPullsQuery(), "is:pr is:open archived:false sort:created-desc user:@me")
        XCTAssertEqual(Set(try XCTUnwrap(store.state.pullsSince?[account.id]).keys), ["dana/*"])
        pull("PR_1", 1, created: at(1), repo: "Dana/tools")
        let result = try await poll(3)
        XCTAssertEqual(opened(result.events), ["PR_1"])
        github.pulls = []  // the search lags, or erin polls alone
        clock.now = at(6)
        _ = await poller.poll(account: erin)
        XCTAssertNotNil(store.state.prs["PR_1"], "dana's repository, whoever polls")
        try await poll(9)
        XCTAssertNotNil(store.state.prs["PR_1"])
        box.settings.watchOwnedIssues = false
        try await poll(12)
        XCTAssertNil(store.state.prs["PR_1"])
    }

    /// A poll marks the level before its events are judged, on what it brings and on what was there.
    func testAPollSetsTheLevel() async throws {
        try await poll(0)
        pull("PR_1", 1, created: at(1))
        try await poll(3)
        XCTAssertEqual(store.state.prs["PR_1"]?.everything, false)
        box.settings.everythingRepos = ["octo-org/*"]
        pull("PR_1", 1, created: at(1), updated: at(5), timeline: """
            { "__typename": "IssueComment", "id": "IC_1", "createdAt": "\(iso(at(5)))", "url": "https://github.com/x", "body": "Hi", "author": { "login": "bob" } }
            """)
        pull("PR_2", 2, created: at(5))
        let result = try await poll(6)
        func reasons(_ events: [PREvent]) -> [String: NeedReason?] {
            Dictionary(uniqueKeysWithValues: events.filter { !$0.isOwn }.map { ($0.id, Notify.reason($0, pr: store.state.prs[$0.prID]!, updates: AppSettings().updates)) })
        }
        XCTAssertEqual(reasons(result.events), ["IC_1": .update, "opened:PR_2": .update])
        XCTAssertEqual(store.state.prs.values.filter(\.everything).count, 2)
        box.settings.everythingRepos = []
        try await poll(9)
        XCTAssertEqual(reasons(result.events)["IC_1"], .some(nil), "back at New Items")
    }

    // MARK: Two accounts

    func both(_ minutes: Double) async -> PollReport {
        clock.now = at(minutes)
        return await poller.pollAll(accounts: [account, erin], reason: .timer)
    }

    /// dana finds erin's review request through the list. Whoever stores it first, erin is asked once and keeps it.
    func testAReviewRequestForMyOtherAccountIsNotSwallowed() async throws {
        _ = await both(0)
        for github in [github, erins] { pull("PR_1", 1, created: at(1), requested: ["erin"], on: github) }
        try await poll(3)
        XCTAssertEqual(store.state.prs["PR_1"]?.isListOnly, true, "dana's, so far")
        store.update { $0.prs["PR_1"]!.muted = true }
        erins.requested = ["PR_1"]
        let report = await both(6)
        XCTAssertEqual(report.events.filter { !$0.isOwn }.map(\.kind), [.reviewRequested])
        let pr = try XCTUnwrap(store.state.prs["PR_1"])
        XCTAssertEqual(pr.accountID, erin.id)
        XCTAssertEqual(pr.roles, [.reviewRequested])
        XCTAssertTrue(pr.muted, "what I chose on it stays")

        // A later change is erin's to read: dana's poll neither takes it back nor counts erin's comment as news.
        for github in [github, erins] {
            pull("PR_1", 1, created: at(1), updated: at(8), requested: ["erin"], timeline: """
                { "__typename": "IssueComment", "id": "IC_1", "createdAt": "\(iso(at(8)))", "url": "https://github.com/x", "body": "On it", "author": { "login": "erin" } }
                """, on: github)
        }
        let later = await both(9)
        XCTAssertTrue(later.events.allSatisfy(\.isOwn))
        XCTAssertEqual(later.events.count, 1)
        XCTAssertEqual(store.state.prs["PR_1"]?.accountID, erin.id)
        XCTAssertEqual(refreshed().filter { $0 == "PR_1" }.count, 1, "dana read it once")
    }

    /// Dismissed while it was only on dana's list: erin's review request brings it back.
    func testAReviewRequestForMyOtherAccountEndsADismissal() async throws {
        _ = await both(0)
        for github in [github, erins] { pull("PR_1", 1, created: at(1), requested: ["erin"], on: github) }
        try await poll(3)
        store.update { Attention.dismiss(&$0.prs["PR_1"]!, now: at(4)) }
        erins.requested = ["PR_1"]
        _ = await both(6)
        let pr = try XCTUnwrap(store.state.prs["PR_1"])
        XCTAssertEqual(pr.accountID, erin.id)
        XCTAssertFalse(pr.hidden)
        XCTAssertEqual(Attention.needReason(pr), .toReview)
    }

    /// Both accounts see it through the list only: one reads and announces it; when that account is off, the other goes on.
    func testOneAccountReadsAListOnlyPullRequest() async throws {
        _ = await both(0)
        for github in [github, erins] { pull("PR_1", 1, created: at(1), on: github) }
        let report = await both(3)
        XCTAssertEqual(opened(report.events), ["PR_1"])
        let owner = try XCTUnwrap(store.state.prs["PR_1"]?.accountID)
        _ = await both(6)
        XCTAssertEqual(store.state.prs["PR_1"]?.accountID, owner, "no back and forth")
        var off = [account, erin]
        off[off.firstIndex { $0.id == owner }!].enabled = false
        clock.now = at(9)
        let alone = await poller.pollAll(accounts: off, reason: .timer)
        XCTAssertTrue(alone.events.filter { !$0.isOwn }.isEmpty)
        XCTAssertNotEqual(store.state.prs["PR_1"]?.accountID, owner)
        XCTAssertEqual(store.state.prs["PR_1"]?.isListOnly, true)
    }

    /// erin's token stops working while her account is on: dana goes on with what erin had, and the switch still removes it.
    func testAFailingAccountDoesNotFreezeThem() async throws {
        _ = await both(0)
        for (n, github) in [(1, erins), (2, erins)] { pull("PR_\(n)", n, created: at(-60), on: github) }
        _ = await both(3)
        XCTAssertEqual(Set(store.state.prs.values.map(\.accountID)), [erin.id])
        erins.failing = true
        pull("PR_1", 1, created: at(-60), updated: at(4), head: "bbb2222")
        for minute in [6.0, 9, 12, 15, 18] { _ = await both(minute) }
        XCTAssertEqual(store.state.prs["PR_1"]?.headOID, "bbb2222")
        XCTAssertEqual(store.state.prs["PR_1"]?.accountID, account.id)
        XCTAssertEqual(store.state.prs["PR_2"]?.accountID, erin.id, "only she sees it")
        box.settings.trackPullRequests = false
        _ = await both(21)
        XCTAssertTrue(store.state.prs.isEmpty)
    }

    /// An account turned on after the switch lists what it finds quietly, also what was opened since.
    func testEachAccountStartsQuietly() async throws {
        box.settings.trackPullRequests = false
        _ = await both(0)
        box.settings.trackPullRequests = true
        try await poll(3)
        pull("PR_1", 1, created: at(60), on: erins)
        let report = await both(120)
        XCTAssertNotNil(store.state.prs["PR_1"])
        XCTAssertTrue(report.events.filter { !$0.isOwn }.isEmpty)
    }

    /// Both read a new one at the same time: whoever stores it last, it stays with the account it involves.
    func testParallelPolls() async throws {
        for slow in ["dana", "erin"] {
            let store = StateStore(url: nil)
            let poller = Poller(transport: SlowTransport(slow: "\(slow)-token") { [github, erins] in $0 == "erin-token" ? erins.transport : github.transport },
                                tokenProvider: { "\($0.login)-token" }, state: store, settings: { [box] in box.settings }, now: { [clock] in clock.now })
            github.pulls = []; erins.pulls = []; erins.requested = []
            clock.now = at(0)
            _ = await poller.pollAll(accounts: [account, erin], reason: .timer)
            for github in [github, erins] { pull("PR_1", 1, created: at(1), requested: ["erin"], on: github) }
            erins.requested = ["PR_1"]
            clock.now = at(3)
            let report = await poller.pollAll(accounts: [account, erin], reason: .timer)
            XCTAssertEqual(report.events.filter { !$0.isOwn && $0.kind == .reviewRequested }.count, 1, slow)
            XCTAssertEqual(store.state.prs["PR_1"]?.accountID, erin.id, slow)
            XCTAssertEqual(store.state.prs["PR_1"]?.roles, [.reviewRequested], slow)
        }
    }

    /// One account's refresh takes longer than the other's whole poll.
    struct SlowTransport: GraphQLTransport {
        let slow: String, pick: @Sendable (String) -> FakeTransport
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let token = String((request.value(forHTTPHeaderField: "Authorization") ?? "").split(separator: " ").last ?? "")
            if token == slow, FakeTransport.operation(request).name == "Refresh" { try await Task.sleep(for: .milliseconds(150)) }
            return try await pick(token).send(request)
        }
    }

    // MARK: No automations by surprise

    func listOnly(_ id: String = "PR_1", _ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: t0)
        (pr.repo, pr.number, pr.authorLogin, pr.headOID, pr.foundByList) = ("octo-org/widgets", 1, "alice", "b2", true)
        change(&pr)
        return pr
    }

    func event(_ kind: EventKind) -> PREvent { PREvent(id: "e-\(kind)", prID: "PR_1", kind: kind, actor: "bob", at: at(1), summary: "", url: nil, isOwn: false) }

    func testWhatIsListOnly() {
        XCTAssertTrue(listOnly().isListOnly)
        XCTAssertFalse(listOnly { $0.foundByList = false }.isListOnly)
        XCTAssertFalse(listOnly { $0.roles = [.mentioned] }.isListOnly)
        XCTAssertFalse(listOnly { $0.myReview = MyReview(state: "COMMENTED", commitOID: "b2", submittedAt: t0) }.isListOnly)
        XCTAssertFalse(listOnly { $0.isIssue = true }.isListOnly)
    }

    func testNoEventStartsOrOffersAnything() {
        for mode in [RunMode.auto, .ask] {
            for background in [nil, BackgroundAction.review, .summarize] {
                var rule = Automation(name: "All", kinds: Set(EventKind.allCases), workingDirectory: "/tmp")
                (rule.mode, rule.background) = (mode, background)
                func plan(_ pr: TrackedPR, _ rule: Automation) -> (started: Int, other: Int) {
                    let p = AutomationMatcher.plan(events: EventKind.allCases.map(event), prs: [pr.id: pr], automations: [rule], runs: [], settingsEnabled: true,
                                                   paused: false, accounts: [account], now: at(2), background: true)
                    return (p.auto.count + p.offers.count, p.queued.count + p.limited.count + p.skipped.count + p.failed.count + p.headsUp.count)
                }
                XCTAssertTrue(plan(listOnly(), rule) == (0, 0), "\(mode) \(String(describing: background))")
                XCTAssertEqual(plan(listOnly { $0.roles = [.commenter] }, rule).started, 1, "one I have a part in, as before")
                rule.pr = PRRef(repo: "octo-org/widgets", number: 1)
                XCTAssertEqual(plan(listOnly(), rule).started, 1, "a hook on this one is my own choice")
            }
        }
        // By hand, everything stays possible.
        let rule = Automation(name: "All", kinds: [.comment], workingDirectory: "/tmp")
        XCTAssertEqual(AutomationMatcher.applicable([rule], pr: listOnly()).count, 1)
        XCTAssertNil(rule.refusal(on: listOnly()))
    }

    func testNoHandlerButtonsCatchUpOrStack() {
        var handler = Automation.defaultHandler()
        handler.kinds = []
        XCTAssertNil(handler.handlerEvent(in: [event(.pullOpened), event(.comment)], on: listOnly()))
        XCTAssertNotNil(handler.handlerEvent(in: [event(.comment)], on: listOnly { $0.roles = [.commenter] }))

        var heads: [String: SeenHead]? = [:]
        _ = CatchUp.missed(heads: &heads, prs: ["PR_1": listOnly()], automations: [], runs: [], busy: [], events: [], accounts: [account], sessions: [], now: at(0))
        XCTAssertEqual(heads, [:], "its wait for a missed review starts when it involves me")

        func branch(_ id: String, _ head: String, on base: String, _ roles: Set<Role> = []) -> TrackedPR {
            listOnly(id) { ($0.headRef, $0.baseRef, $0.defaultBranch, $0.roles) = (head, base, "main", roles) }
        }
        let bottom = branch("PR_1", "a", on: "main", [.reviewRequested])
        XCTAssertTrue(Stacks.keys(["PR_1": bottom, "PR_2": branch("PR_2", "b", on: "a")]).isEmpty)
        XCTAssertEqual(Stacks.keys(["PR_1": bottom, "PR_2": branch("PR_2", "b", on: "a", [.commenter])]).count, 2)
    }

    /// The phone gets what also alerts on the Mac, not every comment of a busy repository.
    func testPhone() {
        var settings = AppSettings()
        settings.ntfyTopic = "t"
        settings.phoneOthers = Set(EventKind.allCases)
        XCTAssertTrue(settings.pushesToPhone(event(.pullOpened), pr: listOnly(), now: at(2)))
        XCTAssertFalse(settings.pushesToPhone(event(.comment), pr: listOnly(), now: at(2)))
        XCTAssertTrue(settings.pushesToPhone(event(.comment), pr: listOnly { $0.roles = [.commenter] }, now: at(2)))
        settings.updateKinds = []
        XCTAssertFalse(settings.pushesToPhone(event(.pullOpened), pr: listOnly(), now: at(2)))
    }

    /// A state file from before loads, and the new fields survive a round trip.
    func testStateFile() throws {
        var state = TrackedState()
        (state.prs["PR_1"], state.pullsSince) = (listOnly(), [account.id: ["octo-org/*": t0]])
        let data = try StateStore.encoder.encode(state)
        XCTAssertEqual(try StateStore.decoder.decode(TrackedState.self, from: data), state)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]), prs = json["prs"] as! [String: [String: Any]]
        prs["PR_1"]!["foundByList"] = nil
        (json["prs"], json["pullsSince"]) = (prs, nil)
        let old = try StateStore.decoder.decode(TrackedState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.prs["PR_1"]?.isListOnly, false)
    }
}
