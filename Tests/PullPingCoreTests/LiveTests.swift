import XCTest
@testable import PullPingCore

/// A temporary live folder and real child processes (`sleep`) in the role of the agent.
class LiveCase: XCTestCase {
    var dir: URL!
    private var children: [Process] = []
    var env: [String: String] { ["PULLPING_LIVE_DIR": dir.appendingPathComponent("live").path, "PULLPING_AUTOMATIONS": dir.appendingPathComponent("automations.json").path,
                                 "HOME": dir.path, "CLAUDE_CONFIG_DIR": dir.appendingPathComponent("config").path, "PATH": "/usr/bin:/bin"] }
    var live: URL { Live.directory(env: env) }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for child in children where child.isRunning { child.terminate(); child.waitUntilExit() }
        try? FileManager.default.removeItem(at: dir)
    }

    func child(_ program: String = "/bin/sleep", _ arguments: [String] = ["60"], env extra: [String: String] = [:], input: Pipe? = nil, output: Any? = nil, error: Any? = nil) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = env.merging(extra) { $1 }
        process.standardInput = input ?? FileHandle.nullDevice
        if let output { process.standardOutput = output }
        if let error { process.standardError = error }
        try process.run()
        children.append(process)
        return process
    }

    /// A running agent process, registered for this conversation.
    @discardableResult
    func agent(_ conversation: String = "conv-a", process: LiveProcess? = nil) throws -> LiveAgent {
        let process = try process ?? XCTUnwrap(LiveProcess(child().processIdentifier))
        let agent = LiveAgent(agent: "claude", pid: process.pid, started: process.started, conversation: conversation, cwd: "/work", pluginVersion: "1.0", updatedAt: t0)
        try Live.register(agent, in: live)
        return agent
    }

    func end(_ pid: Int32) {
        let child = children.first { $0.processIdentifier == pid }!
        child.terminate()
        child.waitUntilExit()
    }

    func event(_ n: Int, _ conversation: String = "conv-a", line: String? = nil, prompt: String = "Do it.", at: Date = t0) -> LiveEvent {
        LiveEvent(id: String(format: "pp-%012x", n), conversation: conversation, pr: "octo-org/widgets#12", line: line ?? "PullPing (r): event \(n)", prompt: prompt, createdAt: at)
    }

    func eventually(_ what: String, within seconds: Double = 5, _ check: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(seconds)
        while !check() { guard Date() < end else { return XCTFail("not in \(seconds) s: \(what)", file: file, line: line) }; usleep(10_000) }
    }

    func mode(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? Int }

    /// The built app binary, for what only a real process shows.
    func binary() throws -> String {
        let path = Bundle(for: LiveCase.self).bundleURL.deletingLastPathComponent().appendingPathComponent("PullPing").path
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: path), "no built PullPing at \(path)")
        return path
    }
}

/// What a listener printed, from its thread.
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = [], result: String??
    var all: [String] { lock.withLock { lines } }
    var ended: Bool { lock.withLock { result != nil } }
    var problem: String? { lock.withLock { result ?? nil } }
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    func end(_ problem: String?) { lock.withLock { result = .some(problem) } }
}

final class LiveTests: LiveCase {
    private var listeners: [LiveListener] = []

    override func tearDownWithError() throws {
        listeners.forEach { $0.stop() }
        try super.tearDownWithError()
    }

    private func listen(_ pid: Int32, once: Bool = false, patience: TimeInterval = 10, fallback: LiveAgent? = nil, emit: ((String) -> Bool)? = nil) throws -> (Lines, LiveListener) {
        let lines = Lines()
        let listener = LiveListener(agent: try XCTUnwrap(LiveProcess(pid)), dir: live, once: once, patience: patience, fallback: fallback) { line in
            if let emit { return emit(line) }
            lines.add(line)
            return true
        }
        listeners.append(listener)
        Thread { lines.end(listener.run()) }.start()
        return (lines, listener)
    }

    func testDirectory() {
        XCTAssertEqual(Live.directory(env: ["PULLPING_LIVE_DIR": "/x/l", "PULLPING_AUTOMATIONS": "/y/a.json"]).path, "/x/l")
        XCTAssertEqual(Live.directory(env: ["PULLPING_AUTOMATIONS": "/y/a.json"]).path, "/y/live")
        XCTAssertTrue(Live.directory(env: ["PULLPING_LIVE_DIR": ""]).path.hasSuffix("/Application Support/PullPing/live"))
    }

    func testRegistryRoundTripAndPermissions() throws {
        let a = try agent()
        XCTAssertEqual(Live.agents(in: live), [a])
        XCTAssertEqual(Live.agent(holding: "conv-a", in: live), a)
        XCTAssertNil(Live.agent(holding: "conv-b", in: live))
        XCTAssertFalse(Live.connected(a, in: live))
        try Live.push(event(1), to: a, in: live)
        for folder in [live, live.appendingPathComponent("agents"), live.appendingPathComponent("inbox/\(a.pid)")] { XCTAssertEqual(mode(folder), 0o700, folder.path) }
        for file in [Live.registry(a.pid, in: live), Live.inboxFile(event(1).id, a.pid, in: live)] { XCTAssertEqual(mode(file), 0o600, file.path) }
    }

    func testADeadProcessIsForgottenAndAReusedPidNotTrusted() throws {
        let a = try agent()
        var reused = try agent("conv-b")
        reused.started -= 1
        try Live.register(reused, in: live)
        XCTAssertEqual(Live.agents(in: live), [a])
        XCTAssertNil(Live.registered(reused.pid, in: live))
        end(a.pid)
        XCTAssertEqual(Live.agents(in: live), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: live.appendingPathComponent("agents").path), [])
    }

    func testAHalfWrittenRegistryFileIsSkippedNotRemoved() throws {
        let a = try agent()
        let file = Live.registry(a.pid, in: live)
        try Data(#"{"agent":"cla"#.utf8).write(to: file)
        XCTAssertEqual(Live.agents(in: live), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testTwoProcessesWithOneConversationTheOlderWins() throws {
        let old = try agent()
        usleep(20_000)
        let new = try agent()
        XCTAssertLessThan(old.started, new.started)
        XCTAssertEqual(Live.agent(holding: "conv-a", in: live)?.pid, old.pid)
    }

    func testPushTakeState() throws {
        let a = try agent(), e = event(1)
        XCTAssertEqual(Live.state(of: e.id, agentPid: a.pid, in: live), .unknown)
        try Live.push(e, to: a, in: live)
        XCTAssertEqual(Live.state(of: e.id, agentPid: a.pid, in: live), .inbox)
        let taken = try XCTUnwrap(Live.take(e, by: "listener", for: a, now: t0, in: live))
        XCTAssertNil(Live.take(e, by: "stop", for: a, now: t0, in: live))  // one winner
        XCTAssertEqual(Live.state(of: e.id, agentPid: a.pid, in: live), .taken(by: "listener", at: t0))
        XCTAssertEqual(Live.taken(e.id, in: live), taken)
        XCTAssertEqual(taken.agentPid, a.pid)
        XCTAssertThrowsError(try Live.push(e, to: a, in: live)) { XCTAssertTrue($0 is Live.AlreadyDelivered) }
        try Live.markRead(e.id, in: live)
        XCTAssertEqual(Live.state(of: e.id, agentPid: a.pid, in: live), .read)
    }

    func testAnIdIsDeliveredOnceAlsoToAnotherAgent() throws {
        let a = try agent(), b = try agent(), e = event(1)
        try Live.push(e, to: a, in: live)
        try Live.push(e, to: b, in: live)
        XCTAssertNotNil(Live.take(e, by: "listener", for: a, now: t0, in: live))
        XCTAssertNil(Live.take(e, by: "listener", for: b, now: t0, in: live))
        XCTAssertEqual(Live.inbox(of: b.pid, in: live), [])
    }

    func testWithdrawWinsWithoutAReaderAndLosesAgainstOne() throws {
        let a = try agent()
        try Live.push(event(1), to: a, in: live)
        XCTAssertTrue(Live.withdraw(event(1).id, agentPid: a.pid, in: live))
        XCTAssertEqual(Live.state(of: event(1).id, agentPid: a.pid, in: live), .withdrawn)
        XCTAssertNil(Live.take(event(1), by: "listener", for: a, now: t0, in: live))
        try Live.push(event(2), to: a, in: live)
        XCTAssertNotNil(Live.take(event(2), by: "listener", for: a, now: t0, in: live))
        XCTAssertFalse(Live.withdraw(event(2).id, agentPid: a.pid, in: live))
    }

    func testOnlyRealIdsBecomePaths() throws {
        let a = try agent()
        for id in ["../x", "pp-00000000000g", "pp-000000000001/..", "pp-000000000001-10", "", "pp-000000000001\n"] {
            XCTAssertFalse(Live.isValidID(id), id)
            var e = event(1)
            e.id = id
            XCTAssertThrowsError(try Live.push(e, to: a, in: live))
            XCTAssertEqual(Live.state(of: id, agentPid: a.pid, in: live), .unknown)
            XCTAssertFalse(Live.withdraw(id, agentPid: a.pid, in: live))
            XCTAssertNil(Live.taken(id, in: live))
        }
        XCTAssertTrue(Live.isValidID("pp-00000000000a-2"))
    }

    func testInboxOrderAndJunk() throws {
        let a = try agent()
        try Live.push(event(3, at: t0.addingTimeInterval(0.5)), to: a, in: live)
        for n in [9, 2, 7] { try Live.push(event(n), to: a, in: live) }  // one instant: the order they were pushed in
        let box = live.appendingPathComponent("inbox/\(a.pid)")
        try Data("{".utf8).write(to: box.appendingPathComponent("pp-000000000001.json"))
        try Data("x".utf8).write(to: box.appendingPathComponent(".tmp"))
        XCTAssertEqual(Live.inbox(of: a.pid, in: live).map(\.id), [9, 2, 7, 3].map { event($0).id })
    }

    func testRingAgainOnce() throws {
        let a = try agent(), e = event(1)
        XCTAssertFalse(Live.ringAgain(e.id, in: live))
        try Live.push(e, to: a, in: live)
        XCTAssertFalse(Live.ringAgain(e.id, in: live))  // not delivered yet
        _ = Live.take(e, by: "listener", for: a, now: t0, in: live)
        XCTAssertTrue(Live.ringAgain(e.id, in: live))
        XCTAssertEqual(Live.state(of: e.id, agentPid: a.pid, in: live), .inbox)
        let again = try XCTUnwrap(Live.inbox(of: a.pid, in: live).first)
        XCTAssertTrue(again.again)
        XCTAssertNotNil(Live.take(again, by: "listener", for: a, now: t0.addingTimeInterval(1), in: live))
        XCTAssertFalse(Live.ringAgain(e.id, in: live))
        XCTAssertEqual(Live.unread(of: a, in: live), [])  // the Stop hook has no repeat left either
    }

    func testRingAgainNotForAReadEventOrAnotherConversation() throws {
        let a = try agent()
        for n in 1...2 { try Live.push(event(n), to: a, in: live); _ = Live.take(event(n), by: "listener", for: a, now: t0, in: live) }
        try Live.markRead(event(1).id, in: live)
        XCTAssertFalse(Live.ringAgain(event(1).id, in: live))
        try agent("conv-b", process: LiveProcess(a.pid))
        XCTAssertFalse(Live.ringAgain(event(2).id, in: live))
    }

    func testUndelivered() throws {
        let a = try agent(), b = try agent("conv-b")
        try Live.push(event(1), to: a, in: live)
        try Live.push(event(2, "conv-b"), to: b, in: live)
        XCTAssertEqual(Live.undelivered(in: live).count, 0)
        try agent("conv-c", process: LiveProcess(b.pid))
        XCTAssertEqual(Live.undelivered(in: live).map(\.event.id), [event(2).id])
        end(a.pid)
        XCTAssertEqual(Set(Live.undelivered(in: live).map(\.agentPid)), [a.pid, b.pid])
    }

    func testSweep() throws {
        let a = try agent(), dead = try agent("conv-b")
        for one in [a, dead] {
            try Live.push(event(Int(one.pid), one.conversation), to: one, in: live)
            try Data().write(to: Live.lock(one.pid, in: live))
        }
        try Live.push(event(1), to: a, in: live)
        _ = Live.take(event(1), by: "listener", for: a, now: t0, in: live)
        try Live.markRead(event(1).id, in: live)
        end(dead.pid)
        Live.sweep(now: Date(), in: live)
        let left = { Set((FileManager.default.subpaths(atPath: self.live.path) ?? [])) }
        XCTAssertEqual(left().filter { $0.hasPrefix("agents/") }.sorted(), ["agents/\(a.pid).json", "agents/\(a.pid).lock"])
        XCTAssertEqual(Live.undelivered(in: live).map(\.agentPid), [dead.pid])  // kept for the app
        XCTAssertEqual(Live.state(of: event(1).id, agentPid: a.pid, in: live), .read)
        Live.sweep(now: Date().addingTimeInterval(8 * 86_400), in: live)
        XCTAssertEqual(left(), ["agents", "agents/\(a.pid).json", "agents/\(a.pid).lock", "inbox", "inbox/\(a.pid)", "taken", "read"])
    }

    // MARK: listener

    func testListenerPrintsInOrderAndOnlyItsConversation() throws {
        let a = try agent()
        let (lines, listener) = try listen(a.pid)
        eventually("connected") { Live.connected(a, in: live) }
        for n in 1...10 { try Live.push(event(n), to: a, in: live) }
        eventually("ten lines", within: 3) { lines.all.count == 10 }  // by the folder event, not the 15 s look
        XCTAssertEqual(lines.all, (1...10).map { "PullPing (r): event \($0)" })
        try Live.push(event(11, "conv-old"), to: a, in: live)
        unlink(Live.registry(a.pid, in: live).path)  // between the end and the start of a /clear
        try Live.push(event(12), to: a, in: live)
        usleep(400_000)
        XCTAssertEqual(lines.all.count, 10)
        listener.stop()
        eventually("ended") { lines.ended }
        XCTAssertNil(lines.problem)
        XCTAssertFalse(Live.connected(a, in: live))
        XCTAssertEqual(try Data(contentsOf: Live.lock(a.pid, in: live)), Data())
    }

    func testOneLineWhateverTheTextHolds() throws {
        let a = try agent()
        let (lines, _) = try listen(a.pid)
        try Live.push(event(1, line: "PullPing (a\nb\r\u{1B}[31m\u{2028}c): x", prompt: ""), to: a, in: live)
        eventually("a line") { !lines.all.isEmpty }
        XCTAssertEqual(lines.all.count, 1)
        XCTAssertEqual(lines.all[0].components(separatedBy: .newlines).count, 1, lines.all[0])
        XCTAssertFalse(lines.all[0].unicodeScalars.contains { $0.value < 0x20 })
        eventually("no instructions: read when delivered") { Live.state(of: event(1).id, agentPid: a.pid, in: live) == .read }
    }

    func testASecondListenerGivesUpAndTheFirstEndsWithItsAgent() throws {
        let a = try agent()
        let (first, _) = try listen(a.pid)
        eventually("connected") { Live.connected(a, in: live) }
        let (second, _) = try listen(a.pid)
        eventually("the second one ended") { second.ended }
        XCTAssertNil(second.problem)
        XCTAssertTrue(Live.connected(a, in: live))
        XCTAssertFalse(first.ended)
        end(a.pid)
        eventually("ended with its agent", within: 3) { first.ended }
    }

    func testOnce() throws {
        let a = try agent()
        for n in 1...2 { try Live.push(event(n), to: a, in: live) }
        let (lines, _) = try listen(a.pid, once: true)
        eventually("ended") { lines.ended }
        XCTAssertEqual(lines.all, ["PullPing (r): event 1"])
        XCTAssertEqual(Live.inbox(of: a.pid, in: live).map(\.id), [event(2).id])
    }

    func testAFailedPrintPutsTheEventBack() throws {
        let a = try agent()
        try Live.push(event(1), to: a, in: live)
        let (lines, _) = try listen(a.pid) { _ in false }
        eventually("ended") { lines.ended }
        XCTAssertEqual(Live.state(of: event(1).id, agentPid: a.pid, in: live), .inbox)
        XCTAssertNotNil(Live.take(event(1), by: "stop", for: a, now: t0, in: live))
    }

    func testRegistersItsAgentWhenNoHookDoes() throws {
        let process = try XCTUnwrap(LiveProcess(child().processIdentifier))
        let own = LiveAgent(agent: "codex", pid: process.pid, started: process.started, conversation: "conv-x", cwd: "/w", updatedAt: t0)
        let (lines, _) = try listen(process.pid, patience: 0.2, fallback: own)
        eventually("registered") { Live.agent(holding: "conv-x", in: live) == own }
        XCTAssertFalse(lines.ended)
        let (nobody, _) = try listen(XCTUnwrap(LiveProcess(child().processIdentifier)).pid, patience: 0.2)
        eventually("ended") { nobody.ended }
        XCTAssertNotNil(nobody.problem)
    }

    /// The real command: its agent is the nearest parent that is not a shell, here this test process.
    func testTheRealListener() throws {
        let bin = try binary(), me = try XCTUnwrap(LiveProcess(getpid())), out = Pipe()
        let process = try child("/bin/sh", ["-c", "\"$1\" live listen --session conv-r --cwd /tmp; exit $?", "sh", bin], output: out)
        eventually("registered and connected") { Live.agent(holding: "conv-r", in: live).map { Live.connected($0, in: live) } ?? false }
        let agent = try XCTUnwrap(Live.agent(holding: "conv-r", in: live))
        XCTAssertEqual(agent.pid, me.pid)
        XCTAssertEqual(agent.cwd, "/tmp")
        try Live.push(event(1, "conv-r", line: "one\ntwo"), to: agent, in: live)
        XCTAssertEqual(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self), "one two\n")
        // Nobody reads its output any more: the event stays for another way.
        try out.fileHandleForReading.close()
        try Live.push(event(2, "conv-r"), to: agent, in: live)
        eventually("ended") { !process.isRunning }
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(Live.state(of: event(2).id, agentPid: agent.pid, in: live), .inbox)
        XCTAssertFalse(Live.connected(agent, in: live))
    }

    func testTheRealListenerEndsOnASignal() throws {
        let process = try child(binary(), ["live", "listen", "--session", "conv-s"], output: Pipe())
        eventually("connected") { Live.agent(holding: "conv-s", in: live).map { Live.connected($0, in: live) } ?? false }
        process.terminate()
        eventually("ended", within: 2) { !process.isRunning }
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(process.terminationReason, .exit)
        XCTAssertEqual(try Data(contentsOf: Live.lock(getpid(), in: live)), Data())
    }

    // MARK: status, show, test

    private func cli(_ args: [String], caller: Int32? = nil, env extra: [String: String] = [:], wait: TimeInterval = 0.2) -> (output: String, error: String, status: Int32) {
        do {
            return try LiveCLI.run(args, store: AutomationStore(url: dir.appendingPathComponent("automations.json")), env: env.merging(extra) { $1 }, now: t0,
                                   callers: caller.flatMap { LiveProcess($0) }.map { [$0] } ?? [], wait: wait)
        } catch { return AutomationCLI.outcome(error, group: "live") }
    }

    func testShowAnswersOnlyTheAgentTheEventWentTo() throws {
        let a = try agent(), b = try agent("conv-b"), id = event(1).id
        XCTAssertEqual(cli(["show", id], caller: a.pid).status, 1)
        try Live.push(event(1, prompt: "Line 1\nLine 2"), to: a, in: live)
        XCTAssertEqual(cli(["show", id], caller: a.pid).status, 1)  // not delivered yet
        _ = Live.take(event(1, prompt: "Line 1\nLine 2"), by: "listener", for: a, now: t0, in: live)
        let refused = cli(["show", id], caller: b.pid)
        XCTAssertEqual(refused.status, 1)
        XCTAssertFalse(refused.error.contains("\n"))
        XCTAssertEqual(cli(["show", id, "--any"]).output, "Line 1\nLine 2")
        XCTAssertEqual(Live.state(of: id, agentPid: a.pid, in: live), .taken(by: "listener", at: t0))  // a look from outside is no receipt
        // No receipt (a sandboxed shell): no instructions, or the same event would come again.
        let receipts = live.appendingPathComponent("read")
        try Data().write(to: receipts)
        let unwritable = cli(["show", id], caller: a.pid)
        XCTAssertEqual([unwritable.output, "\(unwritable.status)"], ["", "1"])
        XCTAssertTrue(unwritable.error.contains("outside the sandbox"), unwritable.error)
        try FileManager.default.removeItem(at: receipts)
        XCTAssertEqual(cli(["show", id], caller: a.pid).output, "Line 1\nLine 2")
        let again = cli(["show", id], caller: a.pid).output
        XCTAssertTrue(again.hasPrefix("PullPing: this session fetched this event at ") && again.hasSuffix("Line 1\nLine 2"), again)
        XCTAssertEqual(Live.state(of: id, agentPid: a.pid, in: live), .read)
        let hostile = cli(["show", "../../etc/passwd\nx"], caller: a.pid)
        XCTAssertEqual(hostile.status, 1)
        XCTAssertFalse(hostile.error.contains("\n"))
    }

    func testStatus() throws {
        let a = try agent()
        AutomationStore(url: dir.appendingPathComponent("automations.json")).mutate {
            $0.setLink(SessionLink(pr: PRRef(repo: "octo-org/widgets", number: 12), agent: .claude, sessionID: "conv-a", cwd: "/work", setAt: t0, source: "cli", by: ""))
        }
        try Live.push(event(1), to: a, in: live)
        let text = cli(["status"], caller: a.pid).output
        for part in ["open, no live connection", "octo-org/widgets #12", event(1).id, "conv-a", "1.0"] { XCTAssertTrue(text.contains(part), "\(part) in \(text)") }
        let (_, listener) = try listen(a.pid)
        eventually("connected") { cli(["status", "--session", "conv-a"]).output.contains("connected") && Live.connected(a, in: live) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(cli(["status", "--json"], caller: a.pid).output.utf8)) as? [String: Any])
        XCTAssertEqual(json["state"] as? String, "connected")
        XCTAssertEqual(json["pullRequests"] as? [String], ["octo-org/widgets #12"])
        listener.stop()
        XCTAssertTrue(cli(["status", "--session", "gone"]).output.contains("not running"))
        XCTAssertTrue(cli(["status"], env: ["CLAUDE_CODE_SESSION_ID": "mine"]).output.contains("open, no live connection"))
        XCTAssertEqual(cli(["status"]).status, 2)
        XCTAssertEqual(cli(["status", "--session", "../x"]).status, 2)
    }

    func testTest() throws {
        let a = try agent()
        XCTAssertEqual(cli(["test", "--session", "gone"]).status, 3)
        let waiting = cli(["test"], caller: a.pid)
        XCTAssertEqual(waiting.status, 3)
        XCTAssertTrue(waiting.output.contains("no live connection"), waiting.output)
        let (lines, _) = try listen(a.pid)
        eventually("the waiting one") { lines.all.count == 1 }
        let sent = cli(["test", "--session", "conv-a", "--text", "Hello.", "--prompt", "Say hi."], wait: 3)
        XCTAssertEqual(sent.output, "delivered")
        XCTAssertEqual(sent.status, 0)
        let line = try XCTUnwrap(lines.all.last)
        let id = try XCTUnwrap(line.firstMatch(of: #/^Hello\. Run `pullping live show (pp-[0-9a-f]{12})` now/#)).1
        XCTAssertEqual(cli(["show", String(id)], caller: a.pid).output, "Say hi.")
        XCTAssertEqual(cli(["test", "--session", "conv-a", "--text", "Run `pullping live show {id}` now", "--prompt", "x"], wait: 3).output, "delivered")
        XCTAssertNotNil(lines.all.last?.wholeMatch(of: #/Run `pullping live show pp-[0-9a-f]{12}` now/#), lines.all.last ?? "")
        XCTAssertEqual(cli(["test", "--session", "conv-a", "--text", "Plain", "--prompt", ""], wait: 3).output, "delivered")
        XCTAssertEqual(lines.all.last, "Plain")
    }

    func testDispatchAndHelp() {
        let result = AutomationCLI.run(["live", "--help"], store: AutomationStore(url: nil), env: env, now: t0)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("pullping live show <event id>"))
        XCTAssertEqual(AutomationCLI.run(["live", "nope"], store: AutomationStore(url: nil), env: env, now: t0).status, 2)
    }
}
