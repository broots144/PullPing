import XCTest
@testable import PullPingCore

/// What the review before 0.16.0 found: a wrong or missing earlier session, a rule starting on old news, a dismissal that ends wrongly,
/// files from 0.15.1.
final class ReviewFixesTests: XCTestCase {
    var dir: URL!
    var env: [String: String] { ["HOME": dir.path, "CODEX_HOME": dir.appendingPathComponent("codex").path] }
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    static func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: .withoutEscapingSlashes), as: UTF8.self) }
    func stamp(_ age: Double) -> String { t0.addingTimeInterval(-age).ISO8601Format() }
    func claude(_ id: String, _ lines: [String]) throws {
        let f = dir.appendingPathComponent(".claude/projects/p"); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        let file = f.appendingPathComponent("\(id).jsonl"); try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-60)], ofItemAtPath: file.path)
    }
    func ran(_ c: String, _ cwd: String) -> String {
        Self.json(["type": "assistant", "cwd": cwd, "timestamp": stamp(100), "message": ["role": "assistant", "content": [["type": "tool_use", "name": "Bash", "input": ["command": c]]]]])
    }
    func user(_ t: String, _ cwd: String) -> String { Self.json(["type": "user", "cwd": cwd, "timestamp": stamp(110), "message": ["role": "user", "content": t]]) }
    func tiers(_ repo: String = "octo-org/widgets", _ n: Int = 12, _ kind: String = "pull") -> [String] {
        SessionFinder.find(url: URL(string: "https://github.com/\(repo)/\(kind)/\(n)")!, repo: repo, number: n, headRef: nil, created: t0.addingTimeInterval(-600), env: env, exclude: nil, now: t0).candidates.map { "\($0.sessionID) \($0.tier)" }
    }

    func testOtherOwnerSameName() throws {
        try claude("other-owner", [user("merge https://github.com/acme/widgets/pull/12", "/Users/alice/Code/acme/widgets"), ran("gh pr merge 12 --squash", "/Users/alice/Code/acme/widgets")])
        XCTAssertEqual(tiers(), [], "worked on acme/widgets#12, not octo-org/widgets#12")
    }
    func testProfileRepository() throws {
        try claude("gadgets", [user("merge it", "/Users/alice/Code/gadgets"), ran("gh pr merge 3 --squash", "/Users/alice/Code/gadgets")])
        XCTAssertEqual(tiers("alice/alice", 3), [], "the home folder is not the repository alice/alice")
    }
    func testWordInTheCommand() throws {
        try claude("gadgets", [ran("gh pr merge 12 --squash && rm -rf build/widgets", "/Users/alice/Code/gadgets")])
        XCTAssertEqual(tiers(), [])
    }
    /// A fork has the same name: a bare number says nothing once the transcript names the fork's #12 too, its address still does.
    func testAForkOfTheSameName() throws {
        let folder = "/Users/alice/Code/widgets", ours = "https://github.com/octo-org/widgets/pull/12", fork = "https://github.com/alice/widgets/pull/12"
        try claude("ours", [user("merge it", folder), ran("gh pr merge 12 --squash", folder), ran("gh pr view \(ours)", folder)])
        XCTAssertEqual(tiers(), ["ours worked"])
        try claude("ours", [user("merge it", folder), ran("gh pr merge 12 --squash", folder), ran("gh pr view \(ours)", folder), ran("gh pr view \(fork)", folder)])
        XCTAssertEqual(tiers(), ["ours mention"])
        try claude("ours", [ran("cd \(folder) && gh pr merge 12 --squash", "/x"), ran("gh pr view \(ours)", "/x")])
        XCTAssertEqual(tiers(), ["ours worked"], "the folder it changed to")
    }
    func testCodexCreatedIt() throws {
        let id = "0199aaaa-0000-7000-8000-000000000009", url = "https://github.com/octo-org/widgets/pull/12"
        let f = dir.appendingPathComponent("codex/sessions/2027/01/15"); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        let lines = [Self.json(["timestamp": stamp(900), "type": "session_meta", "payload": ["id": id, "cwd": "/x/widgets"]]),
            Self.json(["timestamp": stamp(800), "type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "fix the cache and open a pull request"]]]]),
            Self.json(["timestamp": stamp(601), "type": "response_item", "payload": ["type": "function_call", "name": "exec_command", "call_id": "call_1", "arguments": Self.json(["cmd": "gh pr create --fill", "workdir": "/x/widgets"])]]),
            Self.json(["timestamp": stamp(599), "type": "response_item", "payload": ["type": "function_call_output", "call_id": "call_1", "output": "Creating pull request for cache into main in octo-org/widgets\n\n\(url)\n"]]),
            Self.json(["timestamp": stamp(590), "type": "response_item", "payload": ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "Opened \(url)"]]]])]
        let file = f.appendingPathComponent("rollout-2027-01-15T10-00-00-\(id).jsonl"); try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-60)], ofItemAtPath: file.path)
        XCTAssertEqual(tiers(), ["\(id) worked"], "it opened the pull request")
    }
    func testHousekeeping() throws {
        for c in ["pullping dismiss https://github.com/octo-org/widgets/pull/12", "pullping pr mute octo-org/widgets#12", "pullping pr snooze octo-org/widgets#12 1h", "pullping pr read octo-org/widgets#12"] {
            try claude("janitor", [user("clean my list", "/x"), ran(c, "/x")])
            XCTAssertEqual(tiers(), [], c)
        }
    }

    func testImportOf0151() throws {
        let prefs = Prefs.memory()
        func run(_ l: [String]) -> (output: String, error: String, status: Int32) {
            AutomationCLI.run(l, store: AutomationStore(url: nil), env: ["PULLPING_REQUESTS": dir.path], now: t0, state: { TrackedState() }, prefs: prefs, appRunning: { true })
        }
        var o = try JSONSerialization.jsonObject(with: Data(run(["settings", "export"]).output.utf8)) as! [String: Any]
        var s = o["settings"] as! [String: Any]
        for k in ["trackPullRequests", "everythingRepos", "everythingInMine"] { s[k] = nil }
        s["updateKinds"] = (s["updateKinds"] as! [String]).filter { $0 != "pullOpened" }
        for (k, v) in s { if let l = v as? [String], l.contains("pullOpened") { s[k] = l.filter { $0 != "pullOpened" } } }
        o["settings"] = s
        let file = dir.appendingPathComponent("old.json"); try JSONSerialization.data(withJSONObject: o).write(to: file)
        let r = run(["settings", "import", file.path])
        XCTAssertEqual(r.status, 0, r.error)
        XCTAssertTrue(prefs.settings.updateKinds.contains(.pullOpened), "a 0.15.1 export could not know it")
        // A part someone wrote by hand means what it says.
        try Data(#"{"format":"\#(o["format"]!)","version":\#(o["version"]!),"settings":{"trackDiscussions":true,"updateKinds":["merged"]}}"#.utf8).write(to: file)
        XCTAssertEqual(run(["settings", "import", file.path]).status, 0)
        XCTAssertEqual(prefs.settings.updateKinds, [.merged])
    }
    func testRequestQueuedBy0151() throws {
        let d = dir.appendingPathComponent("requests"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(#"{"action":"hide","target":"octo-org/widgets#12","at":"2027-01-15T10:00:00Z","by":""}"#.utf8).write(to: d.appendingPathComponent("1-a.json"))
        XCTAssertEqual(StateRequest.pending(in: d).count, 1)
    }

    func snap(_ login: String, _ at: Date) -> PRSnapshot {
        var s = PRSnapshot(id: "PR_1"); s.repo = "octo-org/widgets"; s.number = 12; s.authorLogin = "alice"; s.state = .open; s.headOID = "a"; s.updatedAt = at
        s.timeline = [TimelineNode(id: "C1", type: "IssueComment", at: at, actor: login)]
        return s
    }
    func dismissed(_ at: Date) -> TrackedPR {
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0.addingTimeInterval(-9000))
        pr.repo = "octo-org/widgets"; pr.number = 12; pr.authorLogin = "alice"; pr.state = .open; pr.headOID = "a"; pr.lastSeenAt = at.addingTimeInterval(-600)
        Attention.dismiss(&pr, now: at)
        return pr
    }
    func testMyOtherAccountsComment() {
        let old = dismissed(t0)
        let r = EventEngine.diff(old: old, snapshot: snap("erin", t0.addingTimeInterval(60)), me: "dana", accountID: old.accountID, inRequestedSearch: false, inReviewedSearch: false, ownLogins: ["dana", "erin"], now: t0.addingTimeInterval(90))
        XCTAssertTrue(r.pr.hidden, "I wrote it myself, from my other account")
    }
    func testWrittenJustBeforeTheDismissal() {
        var old = dismissed(t0); old.roles = [.author]; old.authorLogin = "dana"
        var s = snap("bob", t0.addingTimeInterval(-60)); s.authorLogin = "dana"
        let r = EventEngine.diff(old: old, snapshot: s, me: "dana", accountID: old.accountID, inRequestedSearch: false, inReviewedSearch: false, now: t0.addingTimeInterval(30))
        XCTAssertFalse(r.pr.hidden)
        XCTAssertEqual(Attention.needReason(r.pr), .newComments, "back because of a comment nobody saw yet")
    }
    func testBadgeAllUnread() {
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0); pr.foundByList = true; pr.state = .open
        pr.events = [PREvent(id: "C", prID: "PR_1", kind: .comment, actor: "bob", at: t0, summary: "", url: nil, isOwn: false)]
        XCTAssertTrue(pr.isListOnly)
        XCTAssertEqual(Attention.badgeCount([pr], enabledAccounts: [pr.accountID], mode: .allUnread), 0)
    }

    // Poller probes
    final class Box: @unchecked Sendable { var settings = AppSettings(), automations: [Automation] = [] }
    func setup() -> (FakeGitHub, Clock, Box, StateStore, Account, Poller) {
        let github = FakeGitHub(), clock = Clock(), box = Box(), store = StateStore(url: nil), account = Account(login: "dana")
        box.settings.watchOwnedIssues = false; box.settings.watchedIssueRepos = ["octo-org/*"]; box.settings.trackPullRequests = true
        return (github, clock, box, store, account, Poller(transport: github.transport, tokenProvider: { _ in "t" }, state: store, settings: { box.settings }, automations: { box.automations }, now: { clock.now }))
    }
    func testRuleAddedLaterStartsOnOldFailures() async throws {
        let (github, clock, box, store, account, poller) = setup()
        func pull(_ n: Int, _ ci: String, ended: Date? = nil) {
            github.prs["PR_\(n)"] = .init(updatedAt: t0.addingTimeInterval(-3600), state: "OPEN", node: prNode("PR_\(n)", number: n, author: "alice", updatedAt: t0.addingTimeInterval(-3600), ci: ci, createdAt: t0.addingTimeInterval(-3600))
                .replacingOccurrences(of: #""contexts": { "nodes": [] }"#, with: """
                    "contexts": { "totalCount": 1, "nodes": [{ "__typename": "CheckRun", "name": "test", "conclusion": \(ci == "PENDING" ? "null" : "\"\(ci)\""),
                      "completedAt": \(ended.map { "\"\(iso($0))\"" } ?? "null") }] }
                    """))
            if !github.pulls.contains("PR_\(n)") { github.pulls.append("PR_\(n)") }
        }
        clock.now = t0; for n in 1...3 { pull(n, "PENDING") }
        _ = await poller.poll(account: account)
        for n in 1...3 { pull(n, "FAILURE", ended: t0.addingTimeInterval(3600)) }
        clock.now = t0.addingTimeInterval(3 * 86_400)
        _ = await poller.poll(account: account)
        var rule = Automation(name: "CI", kinds: [.ciFailed], workingDirectory: "/tmp"); rule.appliesTo = [.watched]; rule.mode = .auto
        box.automations = [rule]
        clock.now += 180
        let r = await poller.poll(account: account)
        let plan = AutomationMatcher.plan(events: r!.events, prs: store.state.prs, automations: [rule], runs: [], settingsEnabled: true, paused: false, accounts: [account], now: clock.now)
        XCTAssertEqual(plan.auto.map(\.pr.id), [], "these failed three days before the rule existed")
        XCTAssertEqual(store.state.prs["PR_1"]?.ci, .failure)

        // One that fails while the rule waits does start.
        pull(4, "PENDING"); clock.now += 180
        _ = await poller.poll(account: account)
        pull(4, "FAILURE", ended: clock.now.addingTimeInterval(60)); clock.now += 180
        let next = await poller.poll(account: account)
        XCTAssertEqual(AutomationMatcher.plan(events: next!.events, prs: store.state.prs, automations: [rule], runs: [], settingsEnabled: true, paused: false,
                                              accounts: [account], now: clock.now).auto.map(\.pr.id), ["PR_4"])
    }
    func testFalseFailureSavedBy0151IsReadAgain() async throws {
        let (github, clock, box, store, account, poller) = setup()
        box.settings.trackPullRequests = false
        let node = prNode("PR_1", number: 1, updatedAt: t0, ci: "SUCCESS", createdAt: t0)
        github.prs["PR_1"] = .init(updatedAt: t0, node: node); github.involved = ["PR_1"]
        clock.now = t0; _ = await poller.poll(account: account)
        // As 0.15.1 left it: a cancelled check counted, no createdAt.
        store.update { $0.prs["PR_1"]!.ci = .failure; $0.prs["PR_1"]!.createdAt = nil }
        for i in 1...3 { clock.now = t0.addingTimeInterval(Double(i) * 180); _ = await poller.poll(account: account) }
        XCTAssertEqual(store.state.prs["PR_1"]?.ci, .success)
    }
    /// Watched first, then my review is asked for: one run, for the request, none for what happened before.
    func testAWatchedPullRequestThatAsksForMyReviewStartsMyRuleOnce() async throws {
        let (github, clock, box, store, account, poller) = setup()
        var rule = Automation(name: "Review", kinds: [.reviewRequested, .newCommits, .comment], workingDirectory: "/tmp"); rule.mode = .auto
        box.automations = [rule]
        func comment(_ n: Int, _ at: Date) -> String {
            #"{ "__typename": "IssueComment", "id": "IC_\#(n)", "createdAt": "\#(iso(at))", "url": "https://github.com/x", "body": "Hm", "author": { "login": "bob" } }"#
        }
        func poll(_ minute: Double, head: String, comments: Int, requested: [String] = []) async -> [String] {
            clock.now = t0.addingTimeInterval(minute * 60)
            let timeline = (0..<comments).map { comment($0, t0.addingTimeInterval(Double($0) * 180 + 60)) }.joined(separator: ",")
            github.prs["PR_1"] = .init(updatedAt: clock.now, node: prNode("PR_1", number: 1, author: "alice", updatedAt: clock.now, head: head, requested: requested,
                                                                          timeline: timeline, createdAt: t0.addingTimeInterval(-3600)))
            github.pulls = ["PR_1"]
            github.requested = requested.isEmpty ? [] : ["PR_1"]
            let events = await poller.poll(account: account)?.events ?? []
            return AutomationMatcher.plan(events: events, prs: store.state.prs, automations: [rule], runs: [], settingsEnabled: true, paused: false,
                                          accounts: [account], now: clock.now).auto.map { $0.event.kind.rawValue }
        }
        var runs = await [poll(0, head: "a1", comments: 0), poll(3, head: "a2", comments: 1), poll(6, head: "a3", comments: 2)]
        XCTAssertEqual(runs.flatMap { $0 }, [], "I only watch it")
        runs = await [poll(9, head: "a3", comments: 2, requested: ["dana"]), poll(12, head: "a3", comments: 2, requested: ["dana"]),
                      poll(15, head: "a3", comments: 2, requested: ["dana"])]
        XCTAssertEqual(runs, [["reviewRequested"], [], []])
    }

    /// Hidden in 0.15.1, with news it still had unread: stays away over the update, then someone's comment brings it back.
    func testHiddenIn0151StaysAwayUntilSomethingNew() async throws {
        let (github, clock, box, store, account, poller) = setup()
        box.settings.trackPullRequests = false
        func node(_ timeline: String = "", _ at: Date) { github.prs["PR_1"] = .init(updatedAt: at, node: prNode("PR_1", number: 1, updatedAt: at, ci: "FAILURE", timeline: timeline, createdAt: t0)) }
        node("", t0); github.involved = ["PR_1"]; clock.now = t0
        _ = await poller.poll(account: account)
        store.update {
            $0.prs["PR_1"]!.hidden = true
            $0.prs["PR_1"]!.createdAt = nil
            $0.prs["PR_1"]!.lastReadAt = t0.addingTimeInterval(-7200)
            $0.prs["PR_1"]!.events = [PREvent(id: "old", prID: "PR_1", kind: .comment, actor: "bob", at: t0.addingTimeInterval(-3600), summary: "", url: nil, isOwn: false)]
        }
        for i in 1...2 {
            clock.now = t0.addingTimeInterval(Double(i) * 180)
            let events = await poller.poll(account: account)?.events
            XCTAssertEqual(events?.count, 0)
        }
        XCTAssertEqual(store.state.prs["PR_1"]?.hidden, true)
        clock.now = t0.addingTimeInterval(900)
        node(#"{ "__typename": "IssueComment", "id": "IC_9", "createdAt": "\#(iso(t0.addingTimeInterval(800)))", "url": "https://github.com/x", "body": "Hm", "author": { "login": "bob" } }"#, clock.now)
        _ = await poller.poll(account: account)
        XCTAssertEqual(store.state.prs["PR_1"]?.hidden, false)
    }
}
