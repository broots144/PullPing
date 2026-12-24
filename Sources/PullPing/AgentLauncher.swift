import AppKit
import os
import PullPingCore

extension Launcher {
    /// The Open in picker, `pullping launchers` and every launch: is the launcher's app installed (Custom: always)?
    var isInstalled: Bool { bundleIDs.isEmpty || bundleIDs.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } }
}

/// Writes a run's prompt (0600) and script (0700) under `runs/`, then runs the launch line and stops: PullPing never talks
/// to the agent. The prompt text never reaches a shell line or the log.
enum AgentLauncher {
    /// What one `/bin/zsh` run left behind: `status` nil = timed out (or `startError`: it never started or its files failed).
    struct Run { var status: Int32? = nil, stdout = Data(), stderr = "", startError: String? = nil }
    /// Runs `/bin/zsh <arguments>` in `cwd` (nil = inherited) with `environment`. The seam of the QA suite: a fake never spawns.
    typealias Runner = (_ arguments: [String], _ cwd: String?, _ environment: [String: String], _ captureStdout: Bool) -> Run

    static let log = Logger(subsystem: "com.padina.pullping", category: "automation")
    static var runsDir: URL { AutomationStore.defaultURL.deletingLastPathComponent().appendingPathComponent("runs") }
    private static let keep: TimeInterval = 7 * 86_400
    private static let timeout: TimeInterval = 10

    /// `error` nil = launched (or, resuming in Ghostex, the running session focused); else the exit status and stderr tail, or
    /// the timeout. `note` goes after the launcher's name in the run detail: " (focused running session)", " (not focused)".
    /// `ref`: the session Ghostex opened for it.
    static func launch(_ plan: LaunchPlan) async -> (error: String?, note: String, ref: String?) {
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: run(plan, runsDir: runsDir, runner: processRunner(runsDir: runsDir))) }
        }
        if let error = result.error {
            log.error("launch failed: \(plan.title, privacy: .public): \(error, privacy: .public)")
        } else {
            log.info("launched \(plan.title, privacy: .public)\(result.note, privacy: .public)")
        }
        return result
    }

    static func run(_ plan: LaunchPlan, runsDir: URL, runner: Runner) -> (error: String?, note: String, ref: String?) {
        var ref: String?
        let result = run(plan, runsDir: runsDir, runner: runner, ref: &ref)
        return (result.error, result.note, ref)
    }

    private static func run(_ plan: LaunchPlan, runsDir: URL, runner: Runner, ref: inout String?) -> (error: String?, note: String) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: runsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return ("Couldn't write the run files: \(error.localizedDescription)", "")
        }
        var environment = LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment)
        // A resume whose session already runs in Ghostex: send it the draft line (focused first on Open & Show), no second copy
        // on one transcript.
        if let check = plan.focusRunning {
            switch ask(check, environment: environment, runner: runner, read: { GhostexSessions.found($0, plan: plan) }) {
            case true?: return draft(plan, environment: environment, runsDir: runsDir, runner: runner)
            case false?: break
            case nil: return ("Ghostex did not answer when asked if this session is already open, so no second copy was started; make sure it is running, then try again", "")
            }
        }
        do {
            removeOldRuns(in: runsDir)
            if !plan.promptPath.isEmpty { try write(plan.promptText, to: plan.promptPath, mode: 0o600) }
            try write(plan.script, to: plan.scriptPath, mode: 0o700)
        } catch {
            return ("Couldn't write the run files: \(error.localizedDescription)", "")
        }
        if plan.needsGhostexProject {
            guard let projects = ghostex(["projects", "--json"], environment: environment, runner: runner) else {
                return ("Ghostex did not answer when asked for its projects; make sure it is running, then try again", "")
            }
            guard let project = GhostexProjects.pick(projects, cwd: plan.cwd) else {
                return ("Ghostex listed no project; open a folder in Ghostex once, then try again", "")
            }
            environment["PULLPING_GHOSTEX_PROJECT"] = project
        }
        // login shell: Homebrew and ~/.local/bin on PATH
        let result = runner(["-lc", plan.launchLine], plan.cwd, environment, plan.needsGhostexProject)
        if let startError = result.startError { return (startError, "") }
        guard let status = result.status else { return ("The launcher did not finish within \(Int(timeout)) seconds", "") }
        guard status == 0 else {
            let tail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
            return ("The launcher exited with status \(status)" + (tail.isEmpty ? "" : ": \(tail)"), "")
        }
        // Ghostex starts the new session off-screen: Open & Show brings it forward by the ref create-session printed (a miss is
        // no failure); Open Without Showing leaves it there.
        guard plan.needsGhostexProject else { return (nil, "") }
        ref = GhostexSessions.globalRef(result.stdout)
        guard plan.focus == .show else { return (nil, GhostexSessions.notShownNote) }
        let focus = ref.flatMap { GhostexSessions.focusCreated(globalRef: $0, plan: plan) }
        return (nil, focus.flatMap { ghostex($0, environment: environment, runner: runner) } != nil ? "" : " (not focused)")
    }

    /// The running session was focused: writes the prompt (0600) and sends it the draft line (with Enter). Resume
    /// Without Prompt (no prompt path): nothing more.
    static func draft(_ plan: LaunchPlan, environment: [String: String] = LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment))
        -> (error: String?, note: String) {
        draft(plan, environment: environment, runsDir: runsDir, runner: processRunner(runsDir: runsDir))
    }

    static func draft(_ plan: LaunchPlan, environment: [String: String], runsDir: URL, runner: Runner) -> (error: String?, note: String) {
        let note = plan.focus == .show ? GhostexSessions.focusedNote : GhostexSessions.runningNote
        guard !plan.promptPath.isEmpty else { return (nil, note) }
        do {
            try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            removeOldRuns(in: runsDir)
            try write(plan.promptText, to: plan.promptPath, mode: 0o600)
        } catch {
            return ("Couldn't write the run files: \(error.localizedDescription)", "")
        }
        guard plan.draftLine.flatMap({ ghostex($0, environment: environment, runner: runner) }) != nil else {
            return ("Couldn't send the prompt to the running session in Ghostex (prompt not sent)", "")
        }
        return (nil, note)
    }

    /// `pullping session resume` on a session open in Ghostex: focus it (Open & Show) or only look for it (Open Without
    /// Showing), no draft yet; false = not running there or no Ghostex.
    static func focusRunning(sessionID: String, agent: AgentKind, focus: OpenFocus) -> Bool {
        focusRunning(sessionID: sessionID, agent: agent, focus: focus, runner: processRunner(runsDir: runsDir))
    }

    static func focusRunning(sessionID: String, agent: AgentKind, focus: OpenFocus, runner: Runner) -> Bool {
        let environment = LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment)
        guard focus == .show else { return ghostex(GhostexSessions.sessions, environment: environment, runner: runner).map { GhostexSessions.running($0, sessionID: sessionID) } == true }
        return ghostex(GhostexSessions.focusRunning(sessionID: sessionID, agent: agent), environment: environment, runner: runner).map(GhostexSessions.focused) == true
    }

    /// The state of each of these sessions, from one `ghostex sessions --full` and Claude Code's registry (looks only, never
    /// focuses or types).
    static func sessionStates(_ ids: [String]) async -> [String: SessionState] {
        guard !ids.isEmpty else { return [:] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let environment = LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment)
                let listed = ask(GhostexSessions.details, environment: environment, runner: processRunner(runsDir: runsDir), read: GhostexSessions.activity)
                continuation.resume(returning: Dictionary(ids.map { id in
                    (id, SessionState.of(id, listed: listed, running: ClaudeSessions.running(sessionID: id, env: environment)))
                }, uniquingKeysWith: { a, _ in a }))
            }
        }
    }

    /// Looks at the sessions PullPing opened (`SessionClose`) and closes the finished ones. nil = Ghostex gave no answer. `linked`: pull
    /// request id → its linked agent session.
    static func closeFinished(_ opened: [OpenedSession], linked: [String: String]) async -> [SessionClose.Verdict]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: closeFinished(opened, linked: linked, environment: LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment),
                                                             runner: processRunner(runsDir: runsDir), now: Date()))
            }
        }
    }

    static func closeFinished(_ opened: [OpenedSession], linked: [String: String], environment: [String: String], runner: Runner, now: Date) -> [SessionClose.Verdict]? {
        guard let rows = ask(GhostexSessions.details, environment: environment, runner: runner, read: SessionClose.rows) else { return nil }
        func look(_ one: OpenedSession) -> SessionClose.Verdict {
            SessionClose.verdict(one, rows: rows, agents: { ClaudeSessions.running(sessionID: $0, env: environment) }, since: { row in
                row.transcript.flatMap { FileManager.default.contents(atPath: $0) }.flatMap { SessionClose.since(one.at, jsonl: $0, now: now) }
            }, box: { row in
                ghostex(["read-text", row.ref, "--visible"], environment: environment, runner: runner).flatMap { SessionClose.inputBox(String(decoding: $0, as: UTF8.self)) }
            }, linked: linked[one.prID], now: now)
        }
        return opened.map { one in
            // Twice, the screen last each time: the first look may have taken seconds, and closing can't be undone for a draft.
            for _ in 0..<2 {
                let verdict = look(one)
                guard verdict == .close else { return verdict }
            }
            let answer = runner(GhostexSessions.shell(["agents", "close", one.ref]), nil, environment, true)
            if answer.status == 0, SessionClose.closed(answer.stdout) { return .close }
            log.error("ghostex did not close a finished session: \(answer.stderr.suffix(200), privacy: .public)")
            return .wait("Ghostex did not close it")
        }
    }

    /// The links' session ids that run in Ghostex now, from one `ghostex sessions` (`SessionCleanup` keeps them); none without Ghostex.
    static func runningInGhostex(_ links: [SessionLink]) async -> Set<String> { await runningInGhostex(sessionIDs: links.map(\.sessionID)) ?? [] }

    /// The session ids that run in Ghostex now, from one `ghostex sessions`; nil when Ghostex could not be asked.
    static func runningInGhostex(sessionIDs: [String]) async -> Set<String>? {
        guard !sessionIDs.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let listed = ask(GhostexSessions.sessions, environment: LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment),
                                 runner: processRunner(runsDir: runsDir), read: GhostexSessions.agentSessionIDs)
                continuation.resume(returning: listed?.intersection(sessionIDs))
            }
        }
    }

    /// Brings a Ghostex session forward (a notice's Go to Session).
    static func show(ref: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = ghostex(GhostexSessions.focus(globalRef: ref), environment: LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment),
                        runner: processRunner(runsDir: runsDir))
        }
    }

    /// `read` of what `ghostex <args>` printed, whatever its exit status (`focus --if-running` exits 3 for "not running"); asked
    /// once more when that gives nil. Still nil = no answer, logged.
    static func ask<T>(_ args: [String], environment: [String: String], runner: Runner, read: (Data) -> T?) -> T? {
        for _ in 0..<2 {
            let result = runner(GhostexSessions.shell(args), nil, environment, true)
            if result.status != nil, let answer = read(result.stdout) { return answer }
        }
        log.error("ghostex \(args.first ?? "", privacy: .public) gave no usable answer, twice: not known whether the session runs")
        return nil
    }

    /// stdout of `ghostex <args>` in a login shell (same timeout as a launch); nil on failure.
    private static func ghostex(_ args: [String], environment: [String: String], runner: Runner) -> Data? {
        let result = runner(GhostexSessions.shell(args), nil, environment, true)
        return result.status == 0 ? result.stdout : nil
    }

    /// The real runner: `/bin/zsh`, 10 s timeout. stderr and stdout go to files, not pipes: a launcher that leaves a child
    /// holding a pipe open would block the read.
    static func processRunner(runsDir: URL) -> Runner {
        { arguments, cwd, environment, captureStdout in
            let fm = FileManager.default
            try? fm.createDirectory(at: runsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let base = runsDir.appendingPathComponent(UUID().uuidString).path
            let stderrPath = base + ".stderr", stdoutPath = base + ".stdout"
            guard fm.createFile(atPath: stderrPath, contents: nil), let stderr = FileHandle(forWritingAtPath: stderrPath),
                  fm.createFile(atPath: stdoutPath, contents: nil), let stdout = FileHandle(forWritingAtPath: stdoutPath) else {
                return Run(startError: "Couldn't write the run files")
            }
            defer {
                try? stderr.close(); try? fm.removeItem(atPath: stderrPath)
                try? stdout.close(); try? fm.removeItem(atPath: stdoutPath)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = arguments
            if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = captureStdout ? stdout : FileHandle.nullDevice
            process.standardError = stderr
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            do { try process.run() } catch { return Run(startError: "Couldn't start the launcher: \(error.localizedDescription)") }
            if done.wait(timeout: .now() + timeout) == .timedOut { process.terminate(); return Run() }
            return Run(status: process.terminationStatus, stdout: fm.contents(atPath: stdoutPath) ?? Data(),
                       stderr: (try? String(contentsOfFile: stderrPath, encoding: .utf8)) ?? "")
        }
    }

    private static func write(_ text: String, to path: String, mode: Int) throws {
        guard FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: mode]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Prompts, scripts and background run folders older than 7 days.
    static func removeOldRuns() { removeOldRuns(in: runsDir) }

    static func removeOldRuns(in runsDir: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-keep)
        for url in (try? fm.contentsOfDirectory(at: runsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
