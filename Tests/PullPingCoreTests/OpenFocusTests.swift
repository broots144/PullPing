import XCTest
@testable import PullPingCore

/// Open & Show / Open Without Showing (`OpenFocus`): the resolution order, the file, the launch lines and the CLI.
final class OpenFocusTests: XCTestCase {
    let ref = PRRef(repo: "octo-org/widgets", number: 12)
    let sid = "1a2b3c4d-0000-4000-8000-000000000001"

    func link(_ session: String, focus: OpenFocus? = nil) -> SessionLink {
        var l = SessionLink(pr: ref, agent: .claude, sessionID: session, cwd: "/tmp", setAt: t0, source: "cli", by: "")
        l.focus = focus
        return l
    }

    func rule(focus: OpenFocus? = nil, session: String? = nil) -> Automation {
        var a = Automation(name: "R", kinds: [.comment], workingDirectory: "/tmp", createdAt: t0)
        a.focus = focus
        a.sessionID = session
        return a
    }

    func testResolutionSessionThenRuleThenSetting() {
        var file = AutomationFile()
        XCTAssertEqual(file.autoFocus, .keep, "a run nobody clicked doesn't take the front by default")
        XCTAssertEqual(file.focus(for: rule(), repo: ref.repo, number: 12), .keep)
        file.autoFocus = .show
        XCTAssertEqual(file.focus(for: rule(), repo: ref.repo, number: 12), .show)
        XCTAssertEqual(file.focus(for: rule(focus: .keep), repo: ref.repo, number: 12), .keep, "the rule over the setting")
        file.setLink(link(sid, focus: .show))
        XCTAssertEqual(file.focus(for: rule(focus: .keep, session: sid), repo: "Octo-Org/Widgets", number: 12), .show, "the resumed session over the rule")
        XCTAssertEqual(file.focus(for: rule(focus: .keep, session: "other"), repo: ref.repo, number: 12), .keep, "another session's choice doesn't apply")
        XCTAssertEqual(file.focus(for: rule(focus: .keep), repo: ref.repo, number: 12), .keep, "a new session: not the link's")
        file.setLink(link(sid))
        XCTAssertEqual(file.focus(for: rule(focus: .keep, session: sid), repo: ref.repo, number: 12), .show, "relinking kept it")
    }

    func testSetLinkKeepsTheChoiceOnlyForTheSameSession() {
        var file = AutomationFile()
        file.setLink(link(sid, focus: .keep))
        file.setLink(link(sid))
        XCTAssertEqual(file.sessions.map(\.focus), [.keep])
        file.setLink(link(sid, focus: .show))
        XCTAssertEqual(file.sessions.map(\.focus), [.show], "a new choice wins")
        file.setLink(link("another"))
        XCTAssertEqual(file.sessions.map(\.focus), [nil], "a different session starts without one")
    }

    var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    func testFileRoundTripAndOlderFiles() throws {
        let old = try decoder.decode(AutomationFile.self, from: Data(#"{"version":2,"enabled":true}"#.utf8))
        XCTAssertEqual(old.autoFocus, .keep)
        let unknown = try decoder.decode(AutomationFile.self, from: Data(#"{"version":2,"autoFocus":"sideways"}"#.utf8))
        XCTAssertEqual(unknown.autoFocus, .keep, "an unknown value from a newer build falls back")
        var file = AutomationFile()
        file.autoFocus = .show
        file.automations = [rule(focus: .keep)]
        file.setLink(link(sid, focus: .show))
        let back = try decoder.decode(AutomationFile.self, from: AutomationStore.encoder.encode(file))
        XCTAssertEqual(back.autoFocus, .show)
        XCTAssertEqual(back.automations.map(\.focus), [.keep])
        XCTAssertEqual(back.sessions.map(\.focus), [.show])
    }

    func testSupportedLaunchers() {
        XCTAssertEqual(Launcher.allCases.filter(OpenFocus.supported), [.terminal, .iterm2, .ghostty, .ghostex])
    }

    func testGhostexReuseAndCreatedSessionFollowTheChoice() {
        var plan = LaunchPlan(cwd: "/", title: "t", promptText: "", promptPath: "", scriptPath: "", script: "", launchLine: "", reuseSessionID: sid)
        let sessions = Data(#"{"ok":true,"sessions":[{"agentSessionId":"\#(sid)"}]}"#.utf8)
        let focusedJSON = Data(#"{"focused":true}"#.utf8)
        XCTAssertEqual(GhostexSessions.found(focusedJSON, plan: plan), true)
        XCTAssertNil(GhostexSessions.found(sessions, plan: plan), "show reads the focus answer")
        XCTAssertEqual(GhostexSessions.found(Data(#"{"focused":false,"ok":true,"reason":"notRunning"}"#.utf8), plan: plan), false)
        XCTAssertNil(GhostexSessions.found(Data(#"{"ok":false,"error":"focus failed"}"#.utf8), plan: plan), "a failed focus: it may be running")
        XCTAssertEqual(GhostexSessions.focusCreated(globalRef: "S1:P1:G1", plan: plan), ["focus", "S1:P1:G1"])
        plan.focus = .keep
        XCTAssertEqual(GhostexSessions.found(sessions, plan: plan), true, "keep only looks in the list")
        XCTAssertEqual(GhostexSessions.found(Data(#"{"ok":true,"sessions":[]}"#.utf8), plan: plan), false)
        XCTAssertNil(GhostexSessions.found(Data(#"{"ok":false,"error":"x"}"#.utf8), plan: plan), "no list: not known")
        XCTAssertNil(GhostexSessions.focusCreated(globalRef: "S1:P1:G1", plan: plan), "the new session stays off-screen")
    }
}

extension LaunchPlannerTests {
    func keepPlan(_ a: Automation, target: LaunchTarget? = nil) throws -> LaunchPlan {
        try LaunchPlanner.plan(a, pr: pr, event: event, account: "dana", runID: "RUN", runsDir: runs, home: home.path, target: target, focus: .keep)
    }

    func testOpenWithoutShowingLaunchLines() throws {
        XCTAssertEqual(try keepPlan(automation(launcher: .terminal)).launchLine, "open -g -a Terminal '/tmp/pp runs/RUN.command'")
        XCTAssertEqual(try keepPlan(automation(launcher: .iterm2)).launchLine, "open -g -b com.googlecode.iterm2 '/tmp/pp runs/RUN.command'")
        XCTAssertEqual(try plan(automation(launcher: .terminal)).launchLine, "open -a Terminal '/tmp/pp runs/RUN.command'", "show is unchanged")
        let ghostty = try keepPlan(automation(launcher: .ghostty)).launchLine
        XCTAssertFalse(ghostty.contains("'activate'"), ghostty)
        XCTAssertTrue(ghostty.contains("-e 'new window with configuration cfg' -e 'end tell'"), ghostty)
        XCTAssertTrue(try plan(automation(launcher: .ghostty)).launchLine.contains("-e 'activate'"))
        // Ghostex: the same create-session line; the difference is in what follows (no focus, a look-only reuse check).
        let ghostex = try keepPlan(automation(launcher: .ghostex))
        XCTAssertEqual(ghostex.launchLine, try plan(automation(launcher: .ghostex)).launchLine)
        XCTAssertEqual(ghostex.focus, .keep)
        let resume = try keepPlan(automation(session: "sid-1", launcher: .ghostex))
        XCTAssertEqual(resume.focusRunning, GhostexSessions.sessions, "keep never runs ghostex focus")
        XCTAssertEqual(resume.reuseSessionID, "sid-1")
        XCTAssertEqual(resume.draftLine?.first, "send-message")
        XCTAssertEqual(try plan(automation(session: "sid-1", launcher: .ghostex)).focusRunning?.first, "focus")
        // A custom command opens as its line says: the plan says show.
        let custom = try keepPlan(automation(), target: LaunchTarget(id: "c", name: "C", launcher: .custom, customCommand: "open -a X {script}"))
        XCTAssertEqual(custom.launchLine, "open -a X '/tmp/pp runs/RUN.command'")
        XCTAssertEqual(custom.focus, .show)
    }
}

extension AutomationCLITests {
    func testFocusFlags() throws {
        // Rules and hooks: --focus show|keep|default, shown in rule show.
        XCTAssertEqual(run(["rule", "add", "--name", "R", "--on", "comment", "--auto", "--focus", "keep"]).status, 0)
        let id = String(try XCTUnwrap(store.load().automations.first).id.uuidString.lowercased().prefix(8))
        XCTAssertEqual(store.load().automations.first?.focus, .keep)
        XCTAssertTrue(run(["rule", "show", id]).output.contains("focus           keep (Open Without Showing)"))
        run(["rule", "edit", id, "--focus", "default"])
        XCTAssertNil(store.load().automations.first?.focus)
        XCTAssertTrue(run(["rule", "show", id]).output.contains("focus           default"))
        let bad = run(["rule", "edit", id, "--focus", "background"])
        XCTAssertEqual(bad.status, 2)
        XCTAssertTrue(bad.error.contains("--focus must be show or keep (or default)"), bad.error)
        XCTAssertEqual(add(["--focus", "show"]).status, 0)
        XCTAssertEqual(store.load().automations.last?.focus, .show)
        // The automatic-run default.
        XCTAssertEqual(run(["automations", "focus"]).output, "Automatic runs: keep (Open Without Showing)")
        XCTAssertEqual(run(["automations", "focus", "show"]).output, "Automatic runs: show (Open & Show)")
        XCTAssertEqual(store.load().autoFocus, .show)
        XCTAssertTrue(run(["automations", "status"]).output.hasSuffix(" · automatic runs show"))
        XCTAssertEqual(run(["automations", "focus", "default"]).status, 2, "the setting has no default to fall back to")
        // Linked sessions: set, keep on relink, clear with default.
        run(["session", "set", "--pr", "octo-org/widgets#12", "--session", sid, "--cwd", "work", "--focus", "keep", "--quiet"])
        XCTAssertEqual(store.load().sessions.first?.focus, .keep)
        run(["session", "set", "--pr", "octo-org/widgets#12", "--session", sid, "--cwd", "work", "--quiet"])
        XCTAssertEqual(store.load().sessions.first?.focus, .keep, "relinking the same session keeps it")
        XCTAssertTrue(run(["session", "show", "--pr", "octo-org/widgets#12"]).output.contains("focus           keep (Open Without Showing)"))
        run(["session", "set", "--pr", "octo-org/widgets#12", "--session", sid, "--cwd", "work", "--focus", "default", "--quiet"])
        XCTAssertNil(store.load().sessions.first?.focus)
    }

    func testRunAndResumeFocusDefaults() throws {
        run(["automations", "on"])
        run(["rule", "add", "--name", "R", "--on", "comment"])
        let id = String(try XCTUnwrap(store.load().automations.first).id.uuidString.lowercased().prefix(8))
        // pullping run: what an automatic run of it would do, unless --focus says.
        XCTAssertEqual(try prepare([id, "--pr", "octo-org/widgets#12"]).get().focus, .keep)
        run(["rule", "edit", id, "--focus", "show"])
        XCTAssertEqual(try prepare([id, "--pr", "octo-org/widgets#12"]).get().focus, .show)
        XCTAssertEqual(try prepare([id, "--pr", "octo-org/widgets#12", "--focus", "keep"]).get().focus, .keep)
        // session resume: the link's choice, else the setting; the Ghostex check gets it.
        run(["handler", "on"])
        run(["session", "set", "--pr", "octo-org/widgets#12", "--session", sid, "--cwd", "work", "--quiet"])
        try transcript(sid, [#"{"cwd":"/x"}"#], age: 3600)
        XCTAssertEqual(try resume([]).get().focus, .keep)
        run(["session", "set", "--pr", "octo-org/widgets#12", "--session", sid, "--cwd", "work", "--focus", "show", "--quiet"])
        XCTAssertEqual(try resume([]).get().focus, .show)
        XCTAssertEqual(try resume(["--focus", "keep"]).get().focus, .keep)
        run(["targets", "add", "ghostex", "--launcher", "ghostex", "--first"])
        try transcript(sid, [#"{"cwd":"/x"}"#], age: 40)
        var asked: [OpenFocus] = []
        let request = try AutomationCLI.prepareHandlerRun(["--pr", "octo-org/widgets#12", "--focus", "keep"], store: store, state: tracked, env: env, now: t0) { _, f in
            asked.append(f)
            return true
        }
        XCTAssertEqual(asked, [.keep])
        XCTAssertTrue(request.focused)
        // handler run --dry-run stands for a click: Open & Show unless asked; the dry run prints it.
        try transcript(sid, [#"{"cwd":"/x"}"#], age: 3600)
        let dry = try AutomationCLI.prepareHandlerDryRun(["--pr", "octo-org/widgets#12", "--dry-run"], store: store, state: tracked, env: env, now: t0)
        XCTAssertEqual(dry.focus, .show)
        let plan = LaunchPlan(cwd: "/w", title: "t", promptText: "p", promptPath: "/p", scriptPath: "/s", script: "", launchLine: "open -g x", focus: .keep)
        XCTAssertTrue(AutomationCLI.dryRun(plan, json: false).contains("focus        keep (Open Without Showing)"))
    }
}
