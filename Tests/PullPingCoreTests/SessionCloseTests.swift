import XCTest
@testable import PullPingCore

/// When a session PullPing opened is closed: every reason to leave it open, one by one.
final class SessionCloseTests: XCTestCase {
    let now = t0.addingTimeInterval(7200)
    let opened = OpenedSession(ref: "S1:P1:G1", automationID: UUID(), prID: "PR_1", at: t0, handOff: false)

    func row(_ change: (inout SessionClose.Row) -> Void = { _ in }) -> SessionClose.Row {
        var row = SessionClose.Row(ref: "S1:P1:G1")
        (row.agentSessionID, row.running, row.asks, row.activeAt) = ("a1", true, false, now.addingTimeInterval(-700))
        change(&row)
        return row
    }

    func agent(_ status: String = "idle", minutes: Double = 11, waitingFor: String? = nil) -> ClaudeSessions.Running {
        var agent = ClaudeSessions.Running()
        (agent.status, agent.statusAt, agent.waitingFor) = (status, now.addingTimeInterval(-minutes * 60), waitingFor)
        return agent
    }

    func verdict(_ row: SessionClose.Row? = nil, others: [SessionClose.Row] = [], agents: [ClaudeSessions.Running]? = nil, since: SessionClose.Since? = .init(),
                 box: String? = "", opened: OpenedSession? = nil, linked: String? = nil) -> SessionClose.Verdict {
        SessionClose.verdict(opened ?? self.opened, rows: [row ?? self.row()] + others, agents: { $0 == "a1" ? agents ?? [self.agent()] : [] }, since: { _ in since },
                             box: { _ in box }, linked: linked, now: now)
    }

    func testAFinishedSessionCloses() { XCTAssertEqual(verdict(), .close) }

    func testWhatKeepsItOpen() {
        let cases: [(String, SessionClose.Verdict)] = [
            ("working", verdict(agents: [agent("busy")])),
            ("a background shell", verdict(agents: [agent("shell")])),
            ("an unknown status", verdict(agents: [agent("dreaming")])),
            ("idle for 9 minutes", verdict(agents: [agent(minutes: 9)])),
            ("used a minute ago", verdict(row { $0.activeAt = self.now.addingTimeInterval(-60) })),
            ("no activity date", verdict(row { $0.activeAt = nil })),
            ("background work, a queue, a chat draft, focused, pinned", verdict(row { $0.busy = "x" })),
            ("asleep", verdict(row { $0.running = false })),
            ("Ghostex doesn't say if it asks", verdict(row { $0.asks = nil })),
            ("two agents on it", verdict(agents: [agent(), agent()])),
            ("the conversation is open in another window", verdict(others: [row { $0.ref = "S1:P1:G2" }])),
            ("no agent", verdict(agents: [])),
            ("unreadable transcript", verdict(since: nil)),
            ("a wake-up is set", verdict(since: .init(scheduled: true))),
            ("half-typed text", verdict(box: "half typed")),
            ("no input box", verdict(box: nil)),
        ]
        for (what, verdict) in cases {
            guard case .wait = verdict else { XCTFail("\(what): \(verdict)"); continue }
        }
        XCTAssertEqual(verdict(since: .init(typed: true)), .leave("you wrote in it"))
    }

    func testAQuestionOrPermissionAsksForTheUser() {
        XCTAssertEqual(verdict(agents: [agent("waiting", waitingFor: "permission prompt")]), .asks("permission prompt"))
        XCTAssertEqual(verdict(row { $0.asks = true }), .asks("an answer"))
        XCTAssertEqual(verdict(agents: [agent("waiting", minutes: 0)]), .asks("an answer"), "at once, not after 10 minutes")
        XCTAssertEqual(verdict(since: .init(question: true)), .asks("a question in its last message"))
        var asked = opened
        asked.noticed = true
        XCTAssertEqual(verdict(opened: asked), .leave("it had asked you something"), "the question timed out")
    }

    func testOnlySessionsPullPingOpenedAreLookedAt() {
        var other = opened
        other.ref = "S1:P1:G9"
        XCTAssertEqual(verdict(opened: other), .gone)
        other = opened
        other.at = now.addingTimeInterval(-SessionClose.maxAge)
        XCTAssertEqual(verdict(opened: other), .gone, "left alone after a week")
    }

    func testAHandOffSessionClosesUnlessItTookTheRoundOver() {
        var ask = opened
        ask.handOff = true
        XCTAssertEqual(verdict(opened: ask, linked: "old"), .close)
        XCTAssertEqual(verdict(opened: ask, linked: "a1"), .leave("it took the round over"))
        XCTAssertEqual(verdict(linked: "a1"), .close, "its rule says close")
    }

    func testAWindowWithoutAnAgentIsReportedAfterARestartWouldBeOver() {
        var gone = opened
        gone.noAgentSince = now.addingTimeInterval(-60)
        XCTAssertEqual(verdict(agents: [], opened: gone), .wait(SessionClose.noAgent))
        gone.noAgentSince = now.addingTimeInterval(-120)
        XCTAssertEqual(verdict(agents: [], opened: gone), .stopped)
    }

    func testRowsFromGhostex() throws {
        func rows(_ extra: String) -> [SessionClose.Row]? {
            SessionClose.rows(Data(#"{"ok":true,"sessions":[{"globalRef":"S1:P1:G1","agentSessionId":"a1","agentSessionPath":"/t.jsonl","lifecycleState":"running","lastActiveAt":"2026-12-24T17:12:58.373Z","isFocused":false,"isPinned":false\#(extra)}]}"#.utf8))
        }
        let plain = try XCTUnwrap(rows(#","pendingQuestionCount":0"#)?.first)
        XCTAssertEqual([plain.ref, plain.agentSessionID, plain.transcript], ["S1:P1:G1", "a1", "/t.jsonl"])
        XCTAssertTrue(plain.running && plain.asks == false && plain.busy == nil && plain.activeAt != nil)
        XCTAssertNil(rows("")?.first?.asks, "an older Ghostex")
        XCTAssertEqual(rows(#","pendingQuestionCount":0,"awaitingAnswer":true"#)?.first?.asks, true)
        XCTAssertEqual(rows(#","pendingQuestionCount":2"#)?.first?.asks, true)
        for busy in [#""backgroundWorkDetectedAt":"2026-12-24T17:12:58.373Z""#, #""queuedPromptCount":1"#, #""delayedSendDeadlineAt":"2026-12-24T17:12:58.373Z""#,
                     #""sendWhenAgentStopsActive":true"#, #""hasComposerDraft":true"#, #""isFavorite":true"#] {
            XCTAssertNotNil(rows(",\(busy)")?.first?.busy, busy)
        }
        XCTAssertNil(rows(#","queuedPromptCount":1,"queuedPromptFailedCount":1"#)?.first?.busy)
        XCTAssertNil(SessionClose.rows(Data("error".utf8)))
    }

    /// Screens as `ghostex read-text --visible` prints them (Claude Code 2.1.358).
    func testInputBox() {
        let rule = String(repeating: "─", count: 80)
        func screen(_ box: String) -> String { "⏺ done\n\n\(rule)\n\(box)\n\(rule)\n  [me] | Haiku 5.5 | ~/Code\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n" }
        XCTAssertEqual(SessionClose.inputBox(screen("❯\u{a0}")), "")
        XCTAssertEqual(SessionClose.inputBox(screen("❯ half typed draft")), "half typed draft")
        XCTAssertEqual(SessionClose.inputBox(screen("❯ \n  second line")), "second line")
        XCTAssertNil(SessionClose.inputBox("  Red or blue?\n  ❯ 1. Red\n     2. Blue\n  ↑/↓ to navigate · enter to select · esc to cancel"), "a question")
        XCTAssertNil(SessionClose.inputBox(screen("! ls")), "shell mode")
        XCTAssertNil(SessionClose.inputBox("roy@mac ~ % "), "a shell")
        XCTAssertNil(SessionClose.inputBox("\(rule)\n❯ \n"), "cut off")
    }

    func testWhatTheTranscriptSays() {
        func line(_ minutes: Double, _ body: String) -> String {
            #"{"timestamp":"\#(t0.addingTimeInterval(minutes * 60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))",\#(body)}"#
        }
        func human(_ text: String) -> String { #""type":"user","origin":{"kind":"human"},"promptSource":"typed","message":{"content":"\#(text)"}"# }
        func tool(_ name: String) -> String { #""type":"assistant","message":{"content":[{"type":"tool_use","name":"\#(name)"}]}"# }
        func since(_ lines: String...) -> SessionClose.Since? { SessionClose.since(t0, jsonl: Data(lines.joined(separator: "\n").utf8), now: t0.addingTimeInterval(7200)) }
        let first = line(1, human("Fix the CI"))
        XCTAssertEqual(since(line(-60, human("an old prompt of the user")), first), .init(), "before the run")
        XCTAssertEqual(since(first, line(2, #""type":"user","origin":{"kind":"peer"},"isMeta":true,"message":{"content":"Another Claude session sent a message"}"#),
                             line(3, #""type":"user","origin":{"kind":"task-notification"},"message":{"content":"done"}"#),
                             line(4, human(#"please report\n\nMessage from another agent\nAgent: Claude"#)), line(5, human("Ghostex: no new output"))), .init())
        XCTAssertEqual(since(first, line(4, human("wait, also check the tests"))), .init(typed: true))
        XCTAssertEqual(since(first, line(4, human("PullPing: there is new activity on this pull request."))), .init(typed: true), "sent by a click of the user")
        XCTAssertEqual(since(first, line(4, human("[sessionhopper] The user moved this conversation to another account"))), .init())
        func says(_ text: String) -> String { #""type":"assistant","message":{"content":[{"type":"text","text":"\#(text)"}]}"# }
        XCTAssertEqual(since(first, line(2, says(#"Red or blue?"#)), line(3, says("Reviewed: 2 comments."))), .init())
        XCTAssertEqual(since(first, line(3, says(#"Two options.\n\n**Red or blue?**"#))), .init(question: true))
        XCTAssertEqual(since(first, line(100, tool("ScheduleWakeup"))), .init(scheduled: true))
        XCTAssertEqual(since(first, line(10, tool("ScheduleWakeup"))), .init(), "it came long ago")
        XCTAssertEqual(since(first, line(10, tool("CronCreate"))), .init(scheduled: true))
        XCTAssertEqual(since(first, line(10, tool("CronCreate")), line(11, tool("CronDelete"))), .init())
        XCTAssertNil(since("not json"))
        XCTAssertNil(since(line(1, tool("Bash"))), "no prompt of the run in it")
    }

    func testSavedAndLoaded() throws {
        var file = AutomationFile()
        var rule = Automation(name: "R", kinds: [.newCommits], workingDirectory: "/tmp", createdAt: t0)
        XCTAssertFalse(rule.closesWhenDone)
        rule.closesWhenDone = true
        (file.automations, file.openedSessions) = ([rule], [opened])
        let loaded = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(loaded.openedSessions, [opened])
        XCTAssertTrue(loaded.automations[0].closesWhenDone)
    }

    func testCommandLine() throws {
        let store = AutomationStore(url: nil)
        func run(_ args: [String]) -> Int32 { AutomationCLI.run(args, store: store, env: [:], now: t0, prefs: Prefs.memory()).status }
        XCTAssertEqual(run(["rule", "add", "--name", "R", "--on", "newCommits", "--auto", "--close-when-done"]), 0)
        XCTAssertEqual(store.load().automations.first?.closeWhenDone, true)
        let id = try XCTUnwrap(store.load().automations.first?.id.uuidString)
        XCTAssertEqual(run(["rule", "edit", id, "--no-close-when-done", "--close-when-done"]), 2)
        XCTAssertEqual(run(["rule", "edit", id, "--no-close-when-done"]), 0)
        XCTAssertEqual(store.load().automations.first?.closesWhenDone, false)
    }

    func testTheScriptLeavesNoShellBehindOnlyWhenAsked() throws {
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0)
        (pr.repo, pr.number) = ("octo-org/widgets", 12)
        let rule = Automation(name: "R", kinds: [.newCommits], workingDirectory: "/tmp", createdAt: t0)
        func script(_ closes: Bool) throws -> String {
            try LaunchPlanner.plan(rule, pr: pr, event: nil, account: "me", runID: "R", runsDir: URL(fileURLWithPath: "/tmp"), home: "/tmp", closes: closes).script
        }
        XCTAssertTrue(try script(false).hasSuffix("\nexec /bin/zsh -il\n"))
        let closing = try script(true)
        XCTAssertTrue(closing.contains("code=$?\nif [ $code -ne 0 ] || [ $SECONDS -lt 20 ]; then exec /bin/zsh -il; fi\n"))
        XCTAssertTrue(closing.hasSuffix("\nexit 0\n"))
    }

    /// Such a run has no tool to ask with, on a start and on a resume; everything else starts as before.
    func testAnUnattendedRunCannotAsk() {
        var rule = Automation(name: "R", kinds: [.newCommits], workingDirectory: "/tmp", createdAt: t0)
        func command(_ session: String?, _ new: String?, _ unattended: Bool = true) -> String {
            LaunchPlanner.agentCommand(rule, session: session, newSession: new, promptPath: "/p.md", unattended: unattended)
        }
        XCTAssertEqual(command(nil, "N"), #"\claude --disallowedTools=AskUserQuestion --session-id 'N' "$(< '/p.md')""#)
        XCTAssertEqual(command("S", nil), #"\claude --disallowedTools=AskUserQuestion --resume 'S' "$(< '/p.md')""#)
        XCTAssertEqual(command("S", nil, false), #"\claude --resume 'S' "$(< '/p.md')""#)
        rule.agentCommand = "wrapper --hold me"
        XCTAssertEqual(command(nil, "N"), #"wrapper --hold me --disallowedTools=AskUserQuestion --session-id 'N' "$(< '/p.md')""#)
        rule.agent = .codex
        XCTAssertFalse(command("S", nil).contains("disallowed"))
        // Only the rule's own option: a hand-off session that closes (`closes`) can still ask.
        rule.agent = .claude
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0)
        (pr.repo, pr.number) = ("octo-org/widgets", 12)
        for (option, closes, expected) in [(true, true, true), (false, true, false), (true, false, false)] {
            rule.closesWhenDone = option
            let script = try? LaunchPlanner.plan(rule, pr: pr, event: nil, account: "me", runID: "R", runsDir: URL(fileURLWithPath: "/tmp"), home: "/tmp", closes: closes).script
            XCTAssertEqual(script?.contains("AskUserQuestion"), expected)
        }
    }
}
