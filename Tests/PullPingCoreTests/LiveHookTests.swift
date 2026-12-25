import XCTest
@testable import PullPingCore

final class LiveHookTests: LiveCase {
    private func hook(_ name: String, _ process: LiveProcess, _ input: [String: Any] = [:], env extra: [String: String] = [:], at now: Date = t0) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: ["session_id": "conv-a", "cwd": "/work"].merging(input) { $1 })
        return LiveCLI.hook(name, payload: payload, env: env.merging(extra) { $1 }, agent: process, automations: dir.appendingPathComponent("automations.json"), now: now)
    }

    private func process() throws -> LiveProcess { try XCTUnwrap(LiveProcess(child().processIdentifier)) }
    private func registered(_ process: LiveProcess) -> LiveAgent? { Live.registered(process.pid, in: live) }

    private func object(_ output: String, _ key: String? = nil) throws -> [String: Any] {
        XCTAssertFalse(output.contains("\n"))
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any], output)
        return try key.map { try XCTUnwrap(all[$0] as? [String: Any]) } ?? all
    }

    func testSessionStartRegistersSilently() throws {
        let p = try process(), root = dir.appendingPathComponent("plugin")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".claude-plugin"), withIntermediateDirectories: true)
        try Data(#"{"name":"pullping","version":"9.8.7"}"#.utf8).write(to: root.appendingPathComponent(".claude-plugin/plugin.json"))
        XCTAssertEqual(hook("session-start", p, ["session_title": "Fix\nit", "transcript_path": "/t.jsonl", "source": "startup"], env: ["CLAUDE_PLUGIN_ROOT": root.path]), "")
        XCTAssertEqual(registered(p), LiveAgent(agent: "claude", pid: p.pid, started: p.started, conversation: "conv-a", name: "Fix it", cwd: "/work",
                                                configDir: env["CLAUDE_CONFIG_DIR"], transcript: "/t.jsonl", pluginVersion: "9.8.7", updatedAt: t0))
        // Another conversation in the same process keeps the launch folder.
        XCTAssertEqual(hook("session-start", p, ["session_id": "conv-b", "cwd": "/elsewhere"]), "")
        XCTAssertEqual(registered(p)?.conversation, "conv-b")
        XCTAssertEqual(registered(p)?.cwd, "/work")
        XCTAssertEqual(registered(p)?.name, "")
    }

    func testNameFromTheSessionFileThenTheEndOfTheTranscript() throws {
        let p = try process(), transcript = dir.appendingPathComponent("t.jsonl")
        try (Data(#"{"customTitle":"Too early"}"#.utf8) + Data(repeating: 0x20, count: 300_000) + Data("\n{\"customTitle\":\"Old\"}\n{\"customTitle\":\"From the transcript\"}\n{\"aiTitle\":\"AI\"}\n".utf8))
            .write(to: transcript)
        _ = hook("stop", p, ["transcript_path": transcript.path])
        XCTAssertEqual(registered(p)?.name, "From the transcript")
        let sessions = dir.appendingPathComponent("config/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data(#"{"pid":1,"name":"From the file"}"#.utf8).write(to: sessions.appendingPathComponent("\(p.pid).json"))
        _ = hook("stop", p, ["transcript_path": transcript.path])
        XCTAssertEqual(registered(p)?.name, "From the file")
        try FileManager.default.removeItem(at: sessions)
        _ = hook("stop", p, ["transcript_path": "/gone"])
        XCTAssertEqual(registered(p)?.name, "From the file")  // nothing newer: kept
    }

    func testSessionStartTellsALinkedSession() throws {
        let p = try process(), file = dir.appendingPathComponent("automations.json")
        AutomationStore(url: file).mutate {
            $0.setLink(SessionLink(pr: PRRef(repo: "octo-org/widgets", number: 12), agent: .claude, sessionID: "conv-a", cwd: "/work", setAt: t0, source: "cli", by: ""))
        }
        let before = try Data(contentsOf: file)
        let output = try object(hook("session-start", p), "hookSpecificOutput")
        XCTAssertEqual(output["hookEventName"] as? String, "SessionStart")
        let text = try XCTUnwrap(output["additionalContext"] as? String)
        XCTAssertEqual(text.split(separator: "\n").count, 3)
        for part in ["octo-org/widgets #12", "pullping live show", "pullping live status"] { XCTAssertTrue(text.contains(part), text) }
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(hook("session-start", p, ["session_id": "conv-b"]), "")
    }

    func testSessionStartWarnsAboutASecondCopy() throws {
        let first = try agent(), p = try process()
        let text = try XCTUnwrap(object(hook("session-start", p), "hookSpecificOutput")["additionalContext"] as? String)
        XCTAssertTrue(text.contains("already open in another window (process \(first.pid), folder /work)"), text)
        end(first.pid)
        XCTAssertEqual(hook("session-start", p), "")
    }

    func testStopHandsOverWhatWaitsOnce() throws {
        let p = try process()
        XCTAssertEqual(hook("stop", p), "")  // and registers a session the plugin was loaded into later
        let a = try XCTUnwrap(registered(p))
        try Live.push(event(1), to: a, in: live)
        try Live.push(event(2, "conv-old"), to: a, in: live)
        try Live.push(event(3, line: "PullPing:\nheads-up", prompt: ""), to: a, in: live)
        let block = try object(hook("stop", p))
        XCTAssertEqual(block["decision"] as? String, "block")
        XCTAssertEqual(block["reason"] as? String, "PullPing (r): event 1\nPullPing: heads-up")
        XCTAssertEqual(Live.state(of: event(1).id, agentPid: p.pid, in: live), .taken(by: "stop", at: t0))
        XCTAssertEqual(Live.state(of: event(3).id, agentPid: p.pid, in: live), .read)
        XCTAssertEqual(hook("stop", p), "")
        XCTAssertEqual(Live.inbox(of: p.pid, in: live).map(\.id), [event(2).id])  // another conversation's: left alone
    }

    func testStopRepeatsAShownUnreadEventOnce() throws {
        let p = try process()
        _ = hook("session-start", p)
        let a = try XCTUnwrap(registered(p))
        for n in 1...2 { try Live.push(event(n), to: a, in: live); _ = Live.take(event(n), by: "listener", for: a, now: t0, in: live) }
        try Live.markRead(event(2).id, in: live)
        XCTAssertEqual(hook("stop", p, at: t0.addingTimeInterval(2)), "")  // printed a moment ago: still on its way
        XCTAssertEqual(try object(hook("stop", p, at: t0.addingTimeInterval(60)))["reason"] as? String, "PullPing (r): event 1")
        XCTAssertEqual(hook("stop", p, at: t0.addingTimeInterval(120)), "")
        XCTAssertFalse(Live.ringAgain(event(1).id, in: live))
    }

    func testAskOpenRefusesOnceThenMarksTheQuestion() throws {
        let p = try process()
        _ = hook("session-start", p)
        try Live.push(event(1), to: XCTUnwrap(registered(p)), in: live)
        let output = try object(hook("ask-open", p), "hookSpecificOutput")
        XCTAssertEqual(output["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(output["permissionDecision"] as? String, "deny")
        XCTAssertEqual(output["permissionDecisionReason"] as? String, "PullPing (r): event 1\nHandle this first. Ask your question afterwards if it still applies.")
        XCTAssertEqual(registered(p)?.asking, false)
        try Live.markRead(event(1).id, in: live)
        XCTAssertEqual(hook("ask-open", p), "")
        XCTAssertEqual(registered(p)?.asking, true)
        XCTAssertEqual(hook("ask-closed", p), "")
        XCTAssertEqual(registered(p)?.asking, false)
        _ = hook("ask-open", p)
        _ = hook("stop", p)
        XCTAssertEqual(registered(p)?.asking, false)
    }

    func testSessionEndRemovesOnlyItsOwnConversation() throws {
        let p = try process()
        _ = hook("session-start", p)
        try Data("x".utf8).write(to: Live.lock(p.pid, in: live))
        _ = hook("session-start", p, ["session_id": "conv-b", "source": "clear"])
        XCTAssertEqual(hook("session-end", p), "")  // the cleared one, late
        XCTAssertEqual(registered(p)?.conversation, "conv-b")
        XCTAssertEqual(hook("session-end", p, ["session_id": "conv-b"]), "")
        XCTAssertNil(registered(p))
        XCTAssertTrue(FileManager.default.fileExists(atPath: Live.lock(p.pid, in: live).path))
        XCTAssertEqual(hook("session-end", p), "")
    }

    func testBadInputIsSilent() throws {
        let p = try process()
        for name in ["session-start", "stop", "ask-open", "ask-closed", "session-end", "", "nope"] {
            for payload in ["", "{", "[]", "null", #"{"session_id":7}"#, #"{"session_id":"../../x"}"#, #"{"session_id":""}"#, "\u{0}\u{1}"] {
                XCTAssertEqual(LiveCLI.hook(name, payload: Data(payload.utf8), env: env, agent: p, automations: nil, now: t0), "")
            }
            XCTAssertEqual(LiveCLI.hook(name, payload: Data(#"{"session_id":"conv-a"}"#.utf8), env: env, agent: nil, automations: nil, now: t0), "")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
    }

    func testABrokenFolderIsSilent() throws {
        let p = try process()
        try Data("{".utf8).write(to: dir.appendingPathComponent("automations.json"))
        try Data().write(to: live)  // a file in its place
        for name in ["session-start", "stop", "ask-open", "ask-closed", "session-end"] { XCTAssertEqual(hook(name, p), "", name) }
        try FileManager.default.removeItem(at: live)
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o500])
        for name in ["session-start", "stop", "ask-open", "ask-closed", "session-end"] { XCTAssertEqual(hook(name, p), "", name) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: live.path)
        XCTAssertEqual(hook("stop", p), "")
        try Data("{\"pid\":".utf8).write(to: Live.registry(p.pid, in: live))  // half written
        XCTAssertEqual(hook("stop", p), "")
        XCTAssertEqual(registered(p)?.conversation, "conv-a")
    }

    // MARK: the real command

    private func run(_ args: [String], input: Data?, env extra: [String: String] = [:]) throws -> (output: String, error: String, status: Int32, reason: Process.TerminationReason) {
        let stdin = Pipe(), out = Pipe(), err = Pipe()
        let process = try child(binary(), args, env: extra, input: stdin, output: out, error: err)
        if let input { stdin.fileHandleForWriting.write(input); try stdin.fileHandleForWriting.close() }
        process.waitUntilExit()
        return (String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                process.terminationStatus, process.terminationReason)
    }

    func testTheRealHookIsHarmless() throws {
        let good = Data(#"{"session_id":"conv-h","cwd":"/work"}"#.utf8)
        for (args, input) in [(["stop"], Data()), (["stop"], Data("{".utf8)), (["nope"], good), ([], good), (["session-start"], good), (["stop"], good)] {
            let result = try run(["live", "hook"] + args, input: input)
            XCTAssertEqual([result.output, result.error, "\(result.status)"], ["", "", "0"], "\(args)")
            XCTAssertEqual(result.reason, .exit)
        }
        XCTAssertEqual(Live.agent(holding: "conv-h", in: live)?.pid, getpid())
        let started = Date(), hung = try run(["live", "hook", "stop"], input: nil)  // standard input never closes
        XCTAssertEqual([hung.output, hung.error, "\(hung.status)"], ["", "", "0"])
        XCTAssertEqual(hung.reason, .exit)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    /// An agent started inside another agent's shell: this test process is the outer one, `awk` the inner one.
    func testANestedAgentLeavesTheOuterOnesFileAlone() throws {
        let outer = try agent("conv-outer", process: LiveProcess(getpid()))
        let command = #"printf '{"session_id":"conv-inner","cwd":"/in"}' | "$BIN" live hook session-start; /bin/ls "$PULLPING_LIVE_DIR/agents""#
        let out = Pipe()
        let inner = try child("/bin/zsh", ["-c", "/usr/bin/awk 'BEGIN { system(ENVIRON[\"COMMAND\"]) }'; exit 0"], env: ["BIN": binary(), "COMMAND": command], output: out)
        inner.waitUntilExit()
        XCTAssertEqual(registered(try XCTUnwrap(LiveProcess(getpid()))), outer)
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").count, 2)
    }
}
