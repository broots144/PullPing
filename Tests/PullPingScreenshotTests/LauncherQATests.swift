import XCTest
@testable import PullPing
@testable import PullPingCore

/// A recording stand-in for `AgentLauncher.Runner` (QA harness H1): answers canned JSON per `ghostex` subcommand, and never
/// spawns a process, so no real ghostex, login shell, Terminal, iTerm2 or Ghostty can run.
final class FakeRunner {
    struct Call { var arguments: [String], cwd: String?, environment: [String: String], captureStdout: Bool }
    private(set) var calls: [Call] = []
    private(set) var unexpected: [String] = []
    /// subcommand (`projects`, `focus`) or `create-session` -> canned (status, stdout).
    var answers: [String: (Int32?, String)] = [:]

    /// One line per call: `ghostex <args>` for the shell form, `create-session` for the launch line.
    var log: [String] { calls.map(Self.describe) }

    static func command(_ arguments: [String]) -> String? {
        if arguments.count >= 4, Array(arguments.prefix(3)) == ["-lc", "ghostex \"$@\"", "zsh"] { return arguments[3] }
        if arguments.count == 2, arguments[0] == "-lc", arguments[1].hasPrefix("ghostex create-session") { return "create-session" }
        return nil
    }

    static func describe(_ call: Call) -> String {
        command(call.arguments) == "create-session" ? "create-session" : command(call.arguments).map { _ in "ghostex " + call.arguments.dropFirst(3).joined(separator: " ") } ?? "UNEXPECTED \(call.arguments)"
    }

    func run(_ arguments: [String], _ cwd: String?, _ environment: [String: String], _ captureStdout: Bool) -> AgentLauncher.Run {
        calls.append(Call(arguments: arguments, cwd: cwd, environment: environment, captureStdout: captureStdout))
        guard let command = Self.command(arguments), let answer = answers[command] else {
            unexpected.append("\(arguments)")
            return AgentLauncher.Run(status: 1, stderr: "fake runner: no answer")
        }
        return AgentLauncher.Run(status: answer.0, stdout: Data(answer.1.utf8))
    }
}

final class LauncherQATests: QACase {
    var runsDir: URL { sandbox.appendingPathComponent("runs") }
    var home: URL { sandbox.appendingPathComponent("home") }
    static let projects = #"[{"projectId":"P1","path":"/w"}]"#
    static let created = #"{"ok":true,"session":{"globalRef":"S1:P1:G7"}}"#

    func ghostexPlan(focus: OpenFocus, runID: String) throws -> LaunchPlan {
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Code/widgets"), withIntermediateDirectories: true)
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: Date())
        pr.repo = "octo-org/widgets"
        pr.number = 12
        pr.title = "Add widget cache"
        pr.url = URL(string: "https://github.com/octo-org/widgets/pull/12")!
        pr.authorLogin = "bob"
        pr.headOID = "abc123"
        var a = Automation(name: "Follow up", kinds: [.reviewApproved], prompt: "Check it", workingDirectory: "~/Code/{repo_name}", createdAt: Date())
        a.agent = .claude
        a.launcher = .ghostex
        return try LaunchPlanner.plan(a, pr: pr, event: nil, account: "dana", runID: runID, runsDir: runsDir, home: home.path, focus: focus)
    }

    func fake(_ answers: [String: (Int32?, String)]) -> FakeRunner {
        let f = FakeRunner()
        f.answers = answers
        return f
    }

    /// Nothing but `home` and `runs` under the sandbox, no leftover temp files in runs, nothing the fake did not expect.
    func assertContained(_ f: FakeRunner, runFiles: Set<String>, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(f.unexpected, [], "HARNESS: the fake runner got a call it has no answer for", file: file, line: line)
        let top = Set((try? FileManager.default.contentsOfDirectory(atPath: sandbox.path)) ?? [])
        XCTAssertTrue(top.isSubset(of: ["home", "runs"]), "wrote outside runs: \(top)", file: file, line: line)
        let runs = Set((try? FileManager.default.contentsOfDirectory(atPath: runsDir.path)) ?? [])
        XCTAssertEqual(runs, runFiles, file: file, line: line)
    }

    func mode(_ path: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int }

    func test_G01_newSessionStaysOffScreenOnKeepAndIsFocusedOnShow() throws {
        let answers: [String: (Int32?, String)] = ["projects": (0, Self.projects), "create-session": (0, Self.created), "focus": (0, "")]
        evidence("given-fake-answers.txt", "projects --json -> \(Self.projects)\ncreate-session -> \(Self.created) (exit 0)\nfocus -> exit 0")

        let keepPlan = try ghostexPlan(focus: .keep, runID: "RUN-K")
        let keep = fake(answers)
        let keepResult = AgentLauncher.run(keepPlan, runsDir: runsDir, runner: keep.run)
        evidence("when-keep-calls.txt", keep.log.joined(separator: "\n"))
        evidence("then-keep-result.txt", "error=\(keepResult.error ?? "nil") note=\"\(keepResult.note)\"")
        XCTAssertEqual(keep.log, ["ghostex projects --json", "create-session"])
        XCTAssertNil(keepResult.error)
        XCTAssertEqual(keepResult.note, " (not shown)")
        XCTAssertEqual(keep.calls.last?.environment["PULLPING_GHOSTEX_PROJECT"], "P1")
        XCTAssertEqual(keep.calls.last?.cwd, keepPlan.cwd)
        XCTAssertEqual(mode(keepPlan.promptPath), 0o600)
        XCTAssertEqual(mode(keepPlan.scriptPath), 0o700)
        assertContained(keep, runFiles: ["RUN-K.prompt.md", "RUN-K.command"])

        let show = fake(answers)
        let showResult = AgentLauncher.run(try ghostexPlan(focus: .show, runID: "RUN-S"), runsDir: runsDir, runner: show.run)
        evidence("when-show-calls.txt", show.log.joined(separator: "\n"))
        evidence("then-show-result.txt", "error=\(showResult.error ?? "nil") note=\"\(showResult.note)\"")
        XCTAssertEqual(show.log, ["ghostex projects --json", "create-session", "ghostex focus S1:P1:G7"])
        XCTAssertNil(showResult.error)
        XCTAssertEqual(showResult.note, "")

        let noRef = fake(answers.merging(["create-session": (0, #"{"ok":true,"session":{"sessionId":"G7"}}"#)]) { $1 })
        let noRefResult = AgentLauncher.run(try ghostexPlan(focus: .show, runID: "RUN-N"), runsDir: runsDir, runner: noRef.run)
        evidence("then-show-without-ref.txt", "calls=\(noRef.log) note=\"\(noRefResult.note)\"")
        XCTAssertEqual(noRef.log, ["ghostex projects --json", "create-session"])
        XCTAssertNil(noRefResult.error)
        XCTAssertEqual(noRefResult.note, " (not focused)")

        let missed = fake(answers.merging(["focus": (1, "")]) { $1 })
        let missedResult = AgentLauncher.run(try ghostexPlan(focus: .show, runID: "RUN-M"), runsDir: runsDir, runner: missed.run)
        evidence("then-show-focus-exit1.txt", "calls=\(missed.log) note=\"\(missedResult.note)\"")
        XCTAssertEqual(missed.log.last, "ghostex focus S1:P1:G7")
        XCTAssertEqual(missed.log.count, 3, "no call after the failed focus")
        XCTAssertNil(missedResult.error)
        XCTAssertEqual(missedResult.note, " (not focused)")
        assertContained(missed, runFiles: ["RUN-K.prompt.md", "RUN-K.command", "RUN-S.prompt.md", "RUN-S.command",
                                           "RUN-N.prompt.md", "RUN-N.command", "RUN-M.prompt.md", "RUN-M.command"])
    }

    func test_G05_ghostexThatDoesNotAnswerIsNotReportedAsNoProject() throws {
        evidence("given-fake-answers.txt", "case A: projects --json -> exit 1, no output\ncase B: projects --json -> {\"projects\":[]}")
        let silent = fake(["projects": (1, ""), "create-session": (0, Self.created)])
        let a = AgentLauncher.run(try ghostexPlan(focus: .keep, runID: "RUN-A"), runsDir: runsDir, runner: silent.run)
        evidence("when-projects-exit1.txt", "calls=\(silent.log) error=\(a.error ?? "nil")")
        XCTAssertFalse(a.error?.contains("open a folder in Ghostex") ?? false, "an unanswered Ghostex is reported as having no project: \(a.error ?? "nil")")
        XCTAssertTrue(a.error?.lowercased().contains("answer") ?? false, "the error says Ghostex did not answer: \(a.error ?? "nil")")

        let empty = fake(["projects": (0, #"{"projects":[]}"#), "create-session": (0, Self.created)])
        let b = AgentLauncher.run(try ghostexPlan(focus: .keep, runID: "RUN-B"), runsDir: runsDir, runner: empty.run)
        evidence("then-projects-empty.txt", "calls=\(empty.log) error=\(b.error ?? "nil")")
        XCTAssertEqual(b.error, "Ghostex listed no project; open a folder in Ghostex once, then try again")
        XCTAssertEqual(silent.log, ["ghostex projects --json"])
        XCTAssertEqual(empty.log, ["ghostex projects --json"])
        XCTAssertEqual(silent.unexpected + empty.unexpected, [], "HARNESS: unanswered call")
    }

    func test_G06_aProjectsCallThatTimesOutIsReportedAsNotAnswering() throws {
        evidence("given-fake-answers.txt", "projects --json -> timeout (status nil)")
        let slow = fake(["projects": (nil, ""), "create-session": (0, Self.created)])
        let r = AgentLauncher.run(try ghostexPlan(focus: .keep, runID: "RUN-T"), runsDir: runsDir, runner: slow.run)
        evidence("then-result.txt", "calls=\(slow.log) error=\(r.error ?? "nil")")
        XCTAssertTrue(r.error?.contains("did not answer") ?? false, "error: \(r.error ?? "nil")")
        XCTAssertFalse(r.error?.contains("open a folder in Ghostex") ?? false, "error: \(r.error ?? "nil")")
        XCTAssertEqual(slow.log, ["ghostex projects --json"], "no create-session")
        XCTAssertEqual(slow.unexpected, [], "HARNESS: unanswered call")
    }
}
