import XCTest
@testable import PullPingCore

/// The second look at the same review: folders, repositories of the same name, and CI that ended before anyone waited for it.
final class ReviewFixes2Tests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }
    static func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: .withoutEscapingSlashes), as: UTF8.self) }
    func claude(_ id: String, _ lines: [String]) throws {
        let f = dir.appendingPathComponent(".claude/projects/p"); try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        let file = f.appendingPathComponent("\(id).jsonl"); try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-60)], ofItemAtPath: file.path)
    }
    let at = t0.addingTimeInterval(-100).ISO8601Format()
    func ran(_ c: String, _ cwd: String) -> String { Self.json(["type": "assistant", "cwd": cwd, "timestamp": at, "message": ["role": "assistant", "content": [["type": "tool_use", "name": "Bash", "input": ["command": c]]]]]) }
    func output(_ t: String, _ cwd: String) -> String { Self.json(["type": "user", "cwd": cwd, "timestamp": at, "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": t]]]]) }
    func tiers() -> [String] {
        SessionFinder.find(url: URL(string: "https://github.com/octo-org/widgets/pull/12")!, repo: "octo-org/widgets", number: 12, headRef: nil, created: t0.addingTimeInterval(-600), env: ["HOME": dir.path, "CODEX_HOME": dir.path + "/codex"], exclude: nil, now: t0).candidates.map(\.tier)
    }
    func testNewlineBeforeTheName() throws {
        try claude("s", [ran("gh pr checkout 12", "/Users/alice/Code/widgets"), output("Merged:\nocto-org/widgets#12", "/Users/alice/Code/widgets")])
        XCTAssertEqual(tiers(), ["worked"])
    }
    func testCdElsewhere() throws {
        try claude("s", [output("origin git@github.com:octo-org/widgets.git", "/Users/alice/Code/widgets"), ran("cd ../gadgets && gh pr merge 12 --squash", "/Users/alice/Code/widgets")])
        XCTAssertEqual(tiers(), [], "gadgets#12 was merged")
    }
    func testCdAbsolute() throws {
        try claude("s", [output("origin git@github.com:octo-org/widgets.git", "/Users/alice/Code/widgets"), ran("cd /Users/alice/Code/gadgets && gh pr merge 12 --squash", "/Users/alice/Code/widgets")])
        XCTAssertEqual(tiers(), [])
    }
    func testGhRepoOfAnotherOwner() throws {
        try claude("s", [output("upstream git@github.com:octo-org/widgets.git", "/x"), ran("GH_REPO=acme/widgets gh pr merge 12", "/x")])
        XCTAssertEqual(tiers(), [])
    }

    final class Box: @unchecked Sendable { var settings = AppSettings(), automations: [Automation] = [] }
    /// A list-only PR read while CI ran at t0; its CI ended an hour later, unseen; `automations` appear 3 days later. Returns the CI events then.
    func ci(_ contexts: String, _ automation: Automation, total: Int = 1, waiting: Bool = false, newHead: Bool = false) async -> [EventKind] {
        let github = FakeGitHub(), clock = Clock(), box = Box(), store = StateStore(url: nil), account = Account(login: "dana")
        box.settings.watchOwnedIssues = false; box.settings.watchedIssueRepos = ["octo-org/*"]; box.settings.trackPullRequests = true
        if waiting { box.automations = [automation] }
        let poller = Poller(transport: github.transport, tokenProvider: { _ in "t" }, state: store, settings: { box.settings }, automations: { box.automations }, now: { clock.now })
        func pull(_ ci: String, _ contexts: String, _ head: String = "aaa1111", _ updated: Date = t0) {
            let node = prNode("PR_1", number: 1, author: "alice", updatedAt: updated, head: head, ci: ci, createdAt: t0.addingTimeInterval(-3600))
                .replacingOccurrences(of: #""contexts": { "nodes": [] }"#, with: #""contexts": { "totalCount": \#(total), "nodes": [\#(contexts)] }"#)
            github.prs["PR_1"] = .init(updatedAt: updated, state: "OPEN", node: node)
            github.pulls = ["PR_1"]
        }
        clock.now = t0; pull("PENDING", ""); _ = await poller.poll(account: account)
        clock.now = t0.addingTimeInterval(3 * 86_400)
        if waiting { pull("PENDING", "") } else { pull("FAILURE", contexts) }
        _ = await poller.poll(account: account)
        box.automations = [automation]
        clock.now += 180
        if newHead { pull("FAILURE", contexts, "bbb2222", clock.now) } else { pull("FAILURE", contexts) }
        return await poller.poll(account: account)!.events.map(\.kind).filter { $0 == .ciFailed }
    }
    var end: String { iso(t0.addingTimeInterval(3600)) }
    var checkRun: String { #"{ "__typename": "CheckRun", "name": "build", "conclusion": "FAILURE", "startedAt": "\#(end)", "completedAt": "\#(end)", "checkSuite": { "status": "COMPLETED", "workflowRun": null } }"# }
    var rule: Automation { var r = Automation(name: "R", kinds: [.ciFailed], workingDirectory: "/tmp"); r.appliesTo = [.watched]; r.mode = .auto; return r }
    func testCheckRunControl() async { let k = await ci(checkRun, rule); XCTAssertEqual(k, []) }
    func testCommitStatus() async {
        let k = await ci(#"{ "__typename": "StatusContext", "context": "ci/jenkins", "state": "FAILURE", "createdAt": "\#(end)" }"#, rule)
        XCTAssertEqual(k, [], "failed three days before the rule existed")
    }
    func testOneStatusBesideTheChecks() async {
        let k = await ci(checkRun + #", { "__typename": "StatusContext", "context": "vercel", "state": "SUCCESS", "createdAt": "\#(end)" }"#, rule, total: 2)
        XCTAssertEqual(k, [])
    }
    func testHookAddedAfterTheUnseenEnd() async {
        var hook = Automation(name: "H", kinds: [.ciFailed], workingDirectory: "/tmp"); hook.pr = PRRef(repo: "octo-org/widgets", number: 1)
        let k = await ci(checkRun, hook)
        XCTAssertEqual(k, [.ciFailed], "PullPing showed CI running when the hook was put on it")
    }
    func testPushOfACommitCheckedEarlier() async { let k = await ci(checkRun, rule, waiting: true, newHead: true); XCTAssertEqual(k, [.ciFailed], "a new head for a rule that waits") }
    func testMoreThanAHundredChecks() async { let k = await ci(checkRun, rule, total: 101, waiting: true); XCTAssertEqual(k, [.ciFailed], "one that was not read may have ended just now") }

}
