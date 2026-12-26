import XCTest
@testable import PullPingCore

/// Fake Claude config and Codex homes under a temp HOME: never the real ~/.claude or ~/.codex.
final class SessionFinderTests: XCTestCase {
    var dir: URL!
    var env: [String: String] { ["HOME": dir.path, "CODEX_HOME": dir.appendingPathComponent("codex").path] }
    let url = URL(string: "https://github.com/octo-org/widgets/pull/12")!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// A Claude transcript `<id>.jsonl` changed `age` seconds before t0.
    @discardableResult
    func claude(_ id: String, _ lines: [String], age: TimeInterval, config: String = ".claude", project: String = "-Users-alice-Code") throws -> String {
        let folder = dir.appendingPathComponent(config).appendingPathComponent("projects").appendingPathComponent(project)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(id).jsonl")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-age)], ofItemAtPath: file.path)
        return file.path
    }

    func codex(_ id: String, _ lines: [String], age: TimeInterval) throws {
        let folder = dir.appendingPathComponent("codex/sessions/2027/01/15")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("rollout-2027-01-15T10-00-00-\(id).jsonl")
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-age)], ofItemAtPath: file.path)
    }

    func line(cwd: String, branch: String = "HEAD", text: String = "") -> String {
        #"{"type":"user","cwd":"\#(cwd)","gitBranch":"\#(branch)","sessionId":"x","message":{"content":"\#(text)"}}"#
    }

    let prLink = #"{"type":"pr-link","sessionId":"x","prNumber":12,"prUrl":"https://github.com/octo-org/widgets/pull/12","prRepository":"octo-org/widgets"}"#

    func find(headRef: String? = nil, created: Date? = nil, exclude: String? = nil, days: Int = 60, env extra: [String: String] = [:],
              cap: Int = SessionFinder.maxFiles) -> (candidates: [SessionCandidate], scanned: Int, truncated: Bool) {
        SessionFinder.find(url: url, repo: "octo-org/widgets", number: 12, headRef: headRef, created: created, env: env.merging(extra) { $1 }, exclude: exclude, days: days,
                           now: t0, cap: cap)
    }

    func testTiersAndOrder() throws {
        try claude("aaaa-link", [#"{"type":"summary"}"#, line(cwd: "/Users/alice/Code"), prLink, line(cwd: "/Users/alice/Code/widgets-wt"),
                                 #"{"type":"ai-title","aiTitle":"Widget\ncache"}"#], age: 7200)
        try claude("bbbb-mention", [line(cwd: "/a", text: "see https://github.com/octo-org/widgets/pull/12 please")], age: 60)
        try claude("cccc-older-mention", [line(cwd: "/b", text: "octo-org/widgets#12.")], age: 600)
        let result = find()
        XCTAssertEqual(result.candidates.map(\.sessionID), ["aaaa-link", "bbbb-mention"])  // pr-link first; the newest prompt
        XCTAssertEqual(result.candidates.map(\.tier), ["pr-link", "asked"])
        let best = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual([best.launchDir, best.workDir, best.title, best.branch], ["/Users/alice/Code", "/Users/alice/Code/widgets-wt", "Widget cache", "HEAD"])
        XCTAssertEqual(best.agent, .claude)
        XCTAssertEqual(best.modifiedAt, t0.addingTimeInterval(-7200))
        XCTAssertFalse(best.mayBeOpen)
        XCTAssertTrue(result.candidates[1].mayBeOpen)  // changed a minute ago
        XCTAssertTrue(best.transcript.hasSuffix("/projects/-Users-alice-Code/aaaa-link.jsonl"))
        XCTAssertEqual(result.scanned, 3)  // nothing older than the pr-link file was read
        XCTAssertFalse(result.truncated)
    }

    func testMentionNeedsTheWholeNumber() throws {
        try claude("one", [line(cwd: "/a", text: "octo-org/widgets#123 and https://github.com/octo-org/widgets/pull/120")], age: 60)
        XCTAssertTrue(find().candidates.isEmpty)
        try claude("two", [line(cwd: "/a", text: "https://github.com/octo-org/widgets/pull/12/files")], age: 120)
        XCTAssertEqual(find().candidates.map(\.sessionID), ["two"])
    }

    func testBranchTier() throws {
        try claude("other-repo", [line(cwd: "/x/gadgets", branch: "feature/cache")], age: 60)  // the branch, but not this repository
        try claude("on-main", [line(cwd: "/x/widgets", branch: "main")], age: 60)
        XCTAssertTrue(find(headRef: "feature/cache").candidates.isEmpty)
        try claude("in-wt", [line(cwd: "/Users/alice/Code/widgets-wt", branch: "feature/cache")], age: 120)
        XCTAssertEqual(find(headRef: "feature/cache").candidates.map(\.tier), ["branch"])
        XCTAssertTrue(find(headRef: "main").candidates.isEmpty)  // too common to mean anything
        XCTAssertTrue(find(headRef: nil).candidates.isEmpty)
    }

    func testSkipsSubAgentsExcludedAndOld() throws {
        let sub = dir.appendingPathComponent(".claude/projects/-p/main-session/subagents")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data(prLink.utf8).write(to: sub.appendingPathComponent("agent-1.jsonl"))  // sub-agent transcripts are not resumable
        try claude("me", [prLink, line(cwd: "/a")], age: 10)
        try claude("old", [prLink, line(cwd: "/a")], age: 61 * 86_400)
        XCTAssertEqual(find().candidates.map(\.sessionID), ["me"])
        XCTAssertTrue(find(exclude: "me").candidates.isEmpty)  // the caller's own session; the old one is past 60 days
        XCTAssertEqual(find(exclude: "me", days: 90).candidates.map(\.sessionID), ["old"])
    }

    func testFileCapTruncates() throws {
        for i in 0...3 { try claude("s\(i)", [line(cwd: "/a")], age: Double(100 + i)) }
        try claude("hit", [prLink], age: 99_000)  // older than the first 4
        let result = find(cap: 3)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertEqual(result.scanned, 3)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(find().candidates.map(\.sessionID), ["hit"])  // the default rail is far above
    }

    /// A restore resets modification dates: the last record's timestamp orders the search, the date is only the fallback.
    func testLastTimestampOrdersTheSearch() throws {
        let stamp = { (age: TimeInterval) in #"{"type":"assistant","timestamp":"\#(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(t0.addingTimeInterval(-age)))"}"# }
        try claude("restored-old", [prLink, stamp(40 * 86_400)], age: 60)  // touched a minute ago, last active 40 days ago
        try claude("recent", [prLink, stamp(3600), #"{"type":"last-prompt"}"#], age: 3000)
        try claude("restored-ancient", [prLink, stamp(90 * 86_400)], age: 30)  // past the 60 days by its timestamp
        try claude("no-stamp", [line(cwd: "/a", text: "octo-org/widgets#12")], age: 7200)
        let result = find()
        XCTAssertEqual(result.candidates.map(\.sessionID), ["recent"])
        XCTAssertEqual(result.candidates.first?.modifiedAt, t0.addingTimeInterval(-3600))
        XCTAssertEqual(result.candidates.first?.mayBeOpen, false)
        XCTAssertEqual(result.scanned, 1)  // the pr-link in "recent" ends the scan before the restored ones
        let files = SessionFinder.files(env: env, since: t0.addingTimeInterval(-60 * 86_400))
        XCTAssertEqual(files.map { ($0.path as NSString).lastPathComponent }, ["recent.jsonl", "no-stamp.jsonl", "restored-old.jsonl"])
        XCTAssertEqual(files[1].active, t0.addingTimeInterval(-7200))  // no timestamp: the modification date
        XCTAssertEqual(SessionFinder.lastTimestamp(try claude("plain", [#"{"timestamp":"2027-01-15T10:00:00Z"}"#], age: 0), size: 40),
                       ISO8601DateFormatter().date(from: "2027-01-15T10:00:00Z"))  // Codex-style, no fraction
    }

    func testCodexRollouts() throws {
        try codex("0199aaaa-0000-7000-8000-000000000001", [
            #"{"timestamp":"2027-01-15T10:00:00Z","type":"session_meta","payload":{"id":"0199aaaa-0000-7000-8000-000000000001","cwd":"/Users/alice/Code/widgets","originator":"codex_cli_rs"}}"#,
            #"{"type":"turn_context","payload":{"cwd":"/Users/alice/Code/widgets-wt"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"fix octo-org/widgets#12 now"}]}}"#], age: 30)
        let found = try XCTUnwrap(find().candidates.first)
        XCTAssertEqual(found.agent, .codex)
        XCTAssertEqual([found.sessionID, found.launchDir, found.workDir, found.title, found.branch, found.tier],
                       ["0199aaaa-0000-7000-8000-000000000001", "/Users/alice/Code/widgets", "/Users/alice/Code/widgets-wt", "", "", "asked"])
        XCTAssertTrue(found.mayBeOpen)
        XCTAssertEqual(SessionFinder.transcript(agent: .codex, sessionID: found.sessionID, env: env), found.transcript)
        XCTAssertTrue(find(exclude: found.sessionID).candidates.isEmpty)
    }

    // MARK: What counts as work on the item

    private static func json(_ object: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes), as: UTF8.self) }
    private func stamp(_ age: TimeInterval) -> String { Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(t0.addingTimeInterval(-age)) }
    private func prompt(_ text: String, age: TimeInterval = 100, _ more: [String: Any] = [:]) -> String {
        Self.json(["type": "user", "cwd": "/x/widgets", "timestamp": stamp(age), "message": ["role": "user", "content": text]].merging(more) { $1 })
    }
    private func ran(_ command: String, cwd: String = "/x/widgets", age: TimeInterval = 100) -> String {
        Self.json(["type": "assistant", "cwd": cwd, "timestamp": stamp(age),
                   "message": ["role": "assistant", "content": [["type": "tool_use", "name": "Bash", "input": ["command": command]]]]])
    }
    private func output(_ text: String, age: TimeInterval = 100) -> String {
        Self.json(["type": "user", "cwd": "/x/widgets", "timestamp": stamp(age), "toolUseResult": ["stdout": text],
                   "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": text]]]])
    }
    private func said(_ text: String, age: TimeInterval = 100) -> String {
        Self.json(["type": "assistant", "cwd": "/x/widgets", "timestamp": stamp(age), "message": ["role": "assistant", "content": [["type": "text", "text": text]]]])
    }
    private var tiers: [String] { find().candidates.map { "\($0.sessionID) \($0.tier)" } }

    /// A brand-new item was handed to a session that had read a file with its address in it, before it existed.
    func testNothingWrittenBeforeTheItemExistedCounts() throws {
        let opened = t0.addingTimeInterval(-600)
        try claude("before", [prompt("see \(url)", age: 900), ran("gh pr comment \(url) --body x", age: 800), said("Look at \(url)", age: 700)], age: 60)
        XCTAssertEqual(tiers, ["before worked"])
        XCTAssertTrue(find(created: opened).candidates.isEmpty)
        try claude("no-time", [line(cwd: "/a", text: "octo-org/widgets#12")], age: 50)  // when it was written is unknown
        XCTAssertTrue(find(created: opened).candidates.isEmpty)
        try claude("after", [prompt("see \(url)", age: 500)], age: 400)
        XCTAssertEqual(find(created: opened).candidates.map(\.sessionID), ["after"])
    }

    func testTextThatPassedThroughDoesNotCount() throws {
        try claude("read-a-file", [prompt("Build the design system"), output("let sent = URL(string: \"\(url)\")")], age: 10)
        try claude("listed", [ran("gh pr list --repo octo-org/widgets"), output("octo-org/widgets#12 Widget cache"), ran("gh search prs \(url)"),
                              said("Open: octo-org/widgets#12, octo-org/widgets#13, octo-org/widgets#14, octo-org/widgets#15")], age: 20)
        try claude("wrote-a-file", [ran("cat > links.md <<'EOF'\ngh pr comment \(url)\nEOF"), ran("grep -r '\(url)' ."), ran("echo \"run gh pr merge \(url)\"")], age: 30)
        try claude("looked-it-up", [ran("pullping session find --pr \(url) --link"), ran("pullping activity --pr \(url)")], age: 40)
        try claude("told", [prompt("octo-org/widgets#12", ["isMeta": true]), prompt("octo-org/widgets#12", ["isCompactSummary": true]),
                            prompt("<cross-session-message from=\"x\">octo-org/widgets#12</cross-session-message>"), prompt("<task-notification>octo-org/widgets#12</task-notification>"),
                            prompt("PullPing (Review requested): comment by @bob on https://github.com/octo-org/widgets/pull/9\nRelated: \(url)")], age: 50)
        try codex("0199aaaa-0000-7000-8000-000000000002", [
            #"{"type":"session_meta","payload":{"id":"0199aaaa-0000-7000-8000-000000000002","cwd":"/x"}}"#,
            Self.json(["type": "response_item", "payload": ["type": "function_call_output", "output": "\(url)"]]),
            Self.json(["type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "# AGENTS.md instructions\n\(url)"]]]])], age: 60)
        XCTAssertEqual(tiers, [])
        XCTAssertEqual(find().scanned, 6)
    }

    func testRealWorkIsFound() throws {
        for (name, lines) in [
            ("prompt", [prompt("Please fix \(url) today")]),
            ("typed-while-busy", [Self.json(["type": "attachment", "timestamp": stamp(9), "attachment": ["type": "queued_command", "prompt": "also octo-org/widgets#12"]])]),
        ] {
            try claude(name, [output("nothing")] + lines, age: 60)
            XCTAssertEqual(tiers, ["\(name) asked"])
            try FileManager.default.removeItem(at: dir.appendingPathComponent(".claude"))
        }
        for (name, line) in [
            ("pullping", prompt("PullPing (Changes requested): Changes requested by @bob on \(url) (octo-org/widgets #12, issue: false).\nWork.")),
            ("stack", prompt("PullPing (stack): this one run covers 2 pull requests.\n- https://github.com/octo-org/widgets/pull/11\n- \(url) (head abc)\n\nPullPing automation")),
            ("live", prompt("<task-notification>\n<event>PullPing: Comment on \(url)</event>\n</task-notification>")),
            ("command", ran("cd /x/widgets && gh pr review 12 --approve") + "\n" + output("Approved pull request octo-org/widgets#12")),
        ] {
            try claude(name, [line], age: 60)
            XCTAssertEqual(tiers, ["\(name) worked"])
            try FileManager.default.removeItem(at: dir.appendingPathComponent(".claude"))
        }
    }

    /// Newest first, but the session that acted beats a newer one that was asked, and that one a newer one that only read it.
    func testBetterEvidenceBeatsNewer() throws {
        try claude("reader", [ran("gh pr view 12 --comments"), output("url: \(url)")], age: 10)
        XCTAssertEqual(tiers, ["reader mention"])
        XCTAssertEqual(find().candidates.first?.isWeak, true)
        try claude("asked", [prompt("have a look at \(url)")], age: 20)
        try claude("worker", [ran("gh pr checkout 12"), output("From github.com:octo-org/widgets")], age: 30)
        XCTAssertEqual(tiers, ["worker worked", "asked asked", "reader mention"])
        XCTAssertEqual(find().candidates.map(\.isWeak), [false, false, true])
    }

    /// A session that hands out work is asked about everything: it is not the one that worked on this, unless PullPing gave it the item.
    func testASessionAskedAboutManyItemsIsWeakAtMost() throws {
        let many = (20...30).map { prompt("start on https://github.com/octo-org/widgets/pull/\($0)") }
        try claude("hub", many + [prompt("and \(url)")], age: 10)
        XCTAssertEqual(tiers, [])
        try claude("hub", many + [ran("gh pr comment 12 --body ok")], age: 10)
        XCTAssertEqual(tiers, ["hub mention"])
        try claude("hub", many + [prompt("PullPing (Comment): Comment by @bob on \(url) (octo-org/widgets #12, issue: false).")], age: 10)
        XCTAssertEqual(tiers, ["hub worked"])
        try claude("hub", many.dropLast(2) + [prompt("and \(url)")], age: 10)
        XCTAssertEqual(tiers, ["hub asked"])
    }

    func testCommands() {
        let item = SessionEvidence(url: url, repo: "octo-org/widgets", number: 12, discussion: false, created: nil)
        func level(_ command: String, _ cwd: String = "/x/gadgets") -> SessionEvidence.Level? { item.runs(command, cwd: cwd) }
        for command in ["gh pr review \(url) --approve", "gh pr merge 12 --repo octo-org/widgets --squash", "GH_REPO=x env -u GITHUB_TOKEN GH_TOKEN=\"$(gh auth token -u bob)\" command gh pr comment 12 -R octo-org/widgets --body \"see it\"",
                        "cd ~/Code/widgets && gh pr checkout 12", "gh issue close 12 --repo=octo-org/widgets", "gh api repos/octo-org/widgets/pulls/12/comments -f body=x", "gh api -X PATCH repos/octo-org/widgets/issues/12",
                        "cd widgets; git fetch origin pull/12/head", "/opt/homebrew/bin/pullping hook add --pr octo-org/widgets#12"] {
            XCTAssertEqual(level(command), .worked, command)
        }
        for command in ["gh pr view 12 -R octo-org/widgets --json title", "gh pr diff \(url)/files", "gh api repos/octo-org/widgets/pulls/12", "gh api --method GET repos/octo-org/widgets/issues/12/comments -f per_page=5"] {
            XCTAssertEqual(level(command), .mention, command)
        }
        for command in ["gh pr merge 12", "gh pr merge 12 -R octo-org/gadgets", "gh pr merge 120 -R octo-org/widgets", "gh pr list -R octo-org/widgets -L 12", "gh api repos/octo-org/widgets/pulls/123 -f a=b",
                        "git grep \(url)", "cat \(url)", "echo gh pr merge \(url)", "gh pr comment 9 -R octo-org/widgets --body \"like \(url) did\"", "gh pr create --title \"for 12\""] {
            XCTAssertNil(level(command), command)
        }
        XCTAssertEqual(level("gh pr merge 12", "/Users/alice/Code/widgets"), .worked)  // the folder is the repository's
    }

    func testCodexCommands() throws {
        let meta = #"{"type":"session_meta","payload":{"id":"0199aaaa-0000-7000-8000-000000000003","cwd":"/x/widgets"}}"#
        for record: [String: Any] in [
            ["type": "response_item", "payload": ["type": "function_call", "name": "exec_command", "arguments": Self.json(["cmd": "gh pr merge 12", "workdir": "/x/widgets"])]],
            ["type": "response_item", "payload": ["type": "function_call", "name": "shell", "arguments": Self.json(["command": ["bash", "-lc", "gh pr merge \(url)"]])]],
            ["type": "event_msg", "payload": ["type": "item_completed", "item": ["type": "CommandExecution", "command": ["/bin/zsh", "-lc", "gh pr merge 12"], "cwd": "/x/widgets"]]],
        ] {
            try codex("0199aaaa-0000-7000-8000-000000000003", [meta, Self.json(record), Self.json(["type": "event_msg", "payload": ["text": "Merged octo-org/widgets#12"]])], age: 30)
            XCTAssertEqual(find().candidates.map(\.tier), ["worked"], "\(record)")
        }
    }

    func testOneProjectsFolderScannedOnce() throws {
        try claude("shared", [prLink], age: 60)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("profile2"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("profile2/projects"), withDestinationURL: dir.appendingPathComponent(".claude/projects"))
        try claude("mention", [line(cwd: "/a", text: "octo-org/widgets#12")], age: 30)
        let result = find(env: ["CLAUDE_CONFIG_DIR": dir.appendingPathComponent("profile2").path])
        XCTAssertEqual(result.scanned, 2)
        XCTAssertEqual(result.candidates.map(\.sessionID), ["shared", "mention"])
    }

    func testJSONStringExtraction() {
        let data = Data(#"{"cwd":"/a"} {"cwd":"/b \"q\" é\\"} {"cwd":"/c"#.utf8)
        XCTAssertEqual(data.jsonString(after: #""cwd":""#, last: false), "/a")
        XCTAssertEqual(data.jsonString(after: #""cwd":""#, last: true), nil)  // the last one never ends
        XCTAssertEqual(Data(#"x {"cwd":"/b \"q\" é\\"}"#.utf8).jsonString(after: #""cwd":""#, last: true), #"/b "q" é\"#)
    }
}
