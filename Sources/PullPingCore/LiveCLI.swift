import Foundation

/// `pullping live …`: the agent's side of the live connection. The plugin runs `listen` and `hook`; agents and people run the rest.
public enum LiveCLI {
    public static let help = """
        Usage: pullping live status [--session <id>] [--json]
               pullping live show <event id> [--any]
               pullping live retry --pr <url | owner/repo#n>
               pullping live test [--session <id>] [--text <line>] [--prompt <text>]
               pullping live listen [--once] [--agent claude|codex|other] [--session <id>] [--cwd <dir>]
               pullping live hook session-start|stop|ask-open|ask-closed|session-end

        The live connection: PullPing hands an event to an agent session that is open, without typing into its terminal.
        The PullPing plugin for Claude Code runs listen and hook by itself.

        status: this session (or --session): connected; open, no live connection; or not running. Also its linked pull
        requests and the events that wait for it.
        show: the instructions of an event this session was told about, and marks it as read. --any: from anywhere, and
        nothing is marked.
        retry: tries an event again that could not be delivered to the linked session. Prints delivered, resumed, or
        unreachable: <reason> (exit status 3).
        test: sends a test event to this session (or --session) and waits up to 5 seconds. Prints delivered, or why not
        (exit status 3; a session that is open without a listener gets it at the end of its next turn). {id} in --text becomes
        the event's id; without it, a --prompt adds the `pullping live show` command to the line.
        listen: prints one line per event until the agent ends. Without the plugin, run it as a background command;
        --once ends after the first event, for an agent that is told when a background command ends.
        hook: for the plugin's hooks: reads the hook's JSON on standard input and always exits 0.
        """

    /// `args` without `live`. `callers`: the parents of this command. `listen` is `listen(_:env:)` (it runs until the agent ends).
    static func run(_ args: [String], store: AutomationStore, env: [String: String], now: Date, callers: [LiveProcess] = LiveProcess.parents(8),
                    wait: TimeInterval = 5) throws -> (output: String, error: String, status: Int32) {
        let rest = Array(args.dropFirst())
        if args.first == "hook" { return (hook(rest), "", 0) }
        let dir = Live.directory(env: env)
        let caller = callers.lazy.compactMap { Live.registered($0.pid, in: dir) }.first
        /// The session asked about, and the process that holds it.
        func session(_ given: String?) throws -> (id: String, agent: LiveAgent?, isSelf: Bool) {
            if given == nil, let caller { return (caller.conversation, caller, true) }
            guard let id = given ?? sessionID(env: env) else { throw AutomationCLI.Usage(message: "not inside an agent session; use --session <id>") }
            guard LaunchPlanner.isValidSessionID(id) else { throw AutomationCLI.Usage(message: "--session may only contain letters, digits, '.', '_' and '-' (at most 128)") }
            return (id, Live.agent(holding: id, in: dir), id == sessionID(env: env))
        }
        func state(_ session: (id: String, agent: LiveAgent?, isSelf: Bool)) -> String {
            if let agent = session.agent { return Live.connected(agent, in: dir) ? "connected" : "open, no live connection" }
            return session.isSelf || !ClaudeSessions.running(sessionID: session.id, env: env).isEmpty ? "open, no live connection" : "not running"
        }
        switch args.first ?? "--help" {
        case "status":
            let (values, flags, positional) = try AutomationCLI.parse(rest, options: ["session"], flags: ["json"])
            try AutomationCLI.noArguments(positional)
            let session = try session(values["session"])
            let status = Status(session: session.id, state: state(session), name: session.agent?.name, agent: session.agent?.agent, pid: session.agent?.pid,
                                cwd: session.agent?.cwd, pluginVersion: session.agent?.pluginVersion,
                                pullRequests: store.load().sessions.filter { $0.sessionID == session.id }.map { "\($0.pr.repo) #\($0.pr.number)" },
                                waiting: (session.agent.map { Live.inbox(of: $0.pid, in: dir) } ?? []).filter { $0.conversation == session.id }.map { .init(id: $0.id, line: $0.line) })
            if flags.contains("json") { return (String(decoding: try AutomationStore.encoder.encode(status), as: UTF8.self), "", 0) }
            return (status.text, "", 0)
        case "show":
            let (_, flags, positional) = try AutomationCLI.parse(rest, options: [], flags: ["any"])
            guard positional.count == 1 else { throw AutomationCLI.Usage(message: "show takes one event id") }
            if Live.isRetired(positional[0], in: dir) { return ("PullPing: another session handles this event now. Do nothing for it.", "", 0) }
            guard let taken = Live.taken(positional[0], in: dir) else { throw AutomationCLI.Failure(message: "no delivered event \(PromptTemplate.clean(positional[0], max: 40))") }
            if flags.contains("any") { return (taken.event.prompt, "", 0) }
            guard let caller, taken.went(to: caller) else {
                throw AutomationCLI.Failure(message: "event \(taken.event.id) was not delivered to this session (--any shows it anyway)")
            }
            if let at = Live.readAt(taken.event.id, in: dir) {
                return ("PullPing: this session fetched this event at \(at.formatted(date: .omitted, time: .shortened)) already; it is the same one, not a new one.\n\n" + taken.event.prompt, "", 0)
            }
            // Without the receipt PullPing would tell the session again: better no instructions than the same event twice.
            guard (try? Live.markRead(taken.event.id, in: dir)) != nil else {
                throw AutomationCLI.Failure(message: "can't write the read receipt in \(dir.path); run this command again outside the sandbox")
            }
            return (taken.event.prompt, "", 0)
        case "test":
            let (values, _, positional) = try AutomationCLI.parse(rest, options: ["session", "text", "prompt"], flags: [])
            try AutomationCLI.noArguments(positional)
            let session = try session(values["session"]), prompt = values["prompt"] ?? ""
            guard let agent = session.agent else {
                return (state(session) == "not running" ? "not delivered: the session is not running"
                    : "not delivered: the session is open, but the PullPing plugin is not loaded in it and no listener runs", "", 3)
            }
            let id = "pp-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
            let text = values["text"] ?? "PullPing (test): a test event, nothing to do on any pull request."
            let line = text.replacingOccurrences(of: "{id}", with: id)
                + (prompt.isEmpty || text.contains("{id}") ? "" : " Run `pullping live show \(id)` now and follow what it prints.")
            try Live.push(LiveEvent(id: id, conversation: agent.conversation, pr: "test", line: line, prompt: prompt, createdAt: now), to: agent, in: dir)
            let end = Date().addingTimeInterval(wait)
            while Live.state(of: id, agentPid: agent.pid, in: dir) == .inbox {
                guard Date() < end else {
                    return ("not delivered yet: \(Live.connected(agent, in: dir) ? "the listener did not take it" : "the session has no live connection; it gets the event at the end of its next turn")", "", 3)
                }
                usleep(50_000)
            }
            return ("delivered", "", 0)
        case "--help", "help": throw AutomationCLI.HelpRequested()
        case let other: throw AutomationCLI.Usage(message: "unknown live command \(other)")
        }
    }

    /// `live retry` (args after it): the oldest event of this pull request that still waits.
    public static func waiting(_ args: [String], store: AutomationStore) throws -> PendingDelivery {
        let (values, _, positional) = try AutomationCLI.parse(args, options: ["pr"], flags: [])
        try AutomationCLI.noArguments(positional)
        guard let pr = try AutomationCLI.ref(values["pr"]) else { throw AutomationCLI.Usage(message: "--pr is required") }
        let all = store.load().deliveries.filter { PRRef(repo: $0.repo, number: $0.number).matches(pr.repo, pr.number) }
        if let failure = store.failure { throw AutomationCLI.Failure(message: failure) }
        guard let one = all.first(where: { $0.tookOverAt != nil }) ?? all.first else { throw AutomationCLI.Failure(message: "no event waits for \(pr.repo) #\(pr.number)") }
        return one
    }

    private struct Status: Encodable {
        struct Waiting: Encodable { var id, line: String }
        var session, state: String
        var name, agent: String?
        var pid: Int32?
        var cwd, pluginVersion: String?
        var pullRequests: [String]
        var waiting: [Waiting]

        var text: String {
            let rows: [(String, String)] = [("session", session), ("state", state)]
                + [("name", name), ("process", pid.map { "\(agent ?? "agent") \($0)" }), ("folder", cwd)].compactMap { key, value in value.flatMap { $0.isEmpty ? nil : (key, $0) } }
                + [("plugin", pluginVersion ?? "not loaded"), ("pull requests", pullRequests.isEmpty ? "none linked" : pullRequests.joined(separator: ", ")),
                   ("waiting events", waiting.isEmpty ? "none" : "\(waiting.count)")] + waiting.map { ("", "\($0.id)  \($0.line)") }
            return rows.map { $0.0.padding(toLength: 16, withPad: " ", startingAt: 0) + $0.1 }.joined(separator: "\n")
        }
    }

    /// The session id the agent gives its shells; an agent started from another one's shell inherits the other's too.
    private static func sessionID(env: [String: String], agent: String = "") -> String? {
        (agent == "codex" ? ["CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID"] : ["CLAUDE_CODE_SESSION_ID", "CODEX_THREAD_ID"]).lazy.compactMap { env[$0] }.first { !$0.isEmpty }
    }

    private static func pluginVersion(env: [String: String]) -> String? {
        struct Manifest: Decodable { var version: String? }
        guard let root = env["CLAUDE_PLUGIN_ROOT"], let data = FileManager.default.contents(atPath: root + "/.claude-plugin/plugin.json") else { return nil }
        return (try? JSONDecoder().decode(Manifest.self, from: data))?.version
    }

    private static func configFolder(env: [String: String]) -> String {
        env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? (env["HOME"] ?? NSHomeDirectory()) + "/.claude"
    }

    /// The hook's title, else Claude Code's own session file, else a title near the end of the transcript (never read whole).
    private static func title(_ given: String?, pid: Int32, config: String, transcript: String?) -> String? {
        struct Entry: Decodable { var name: String? }
        func tail() -> String? {
            guard let transcript, let file = FileHandle(forReadingAtPath: transcript) else { return nil }
            defer { try? file.close() }
            let size = (try? file.seekToEnd()) ?? 0, most: UInt64 = 256 * 1024
            guard (try? file.seek(toOffset: size > most ? size - most : 0)) != nil, let data = try? file.read(upToCount: Int(most)) else { return nil }
            return data.jsonString(after: #""customTitle":""#, last: true) ?? data.jsonString(after: #""aiTitle":""#, last: true)
        }
        let entry = { FileManager.default.contents(atPath: config + "/sessions/\(pid).json").flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }?.name }
        for one in [{ given }, entry, tail] { if let name = one().map({ PromptTemplate.clean($0, max: 80) }), !name.isEmpty { return name } }
        return nil
    }

    // MARK: hooks

    private struct HookInput: Decodable { var session_id: String; var cwd, transcript_path, session_title: String? }

    /// Never in the way of the session: 2 seconds at most, whatever happens nothing but the answer is printed, and exit status 0.
    private static func hook(_ args: [String]) -> String {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGALRM) { _ in _exit(0) }
        alarm(2)
        let env = ProcessInfo.processInfo.environment, payload = (try? FileHandle.standardInput.readToEnd()) ?? Data()
        let automations = env["PULLPING_AUTOMATIONS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? AutomationStore.defaultURL
        return hook(args.first ?? "", payload: payload, env: env, agent: LiveProcess.agent(), automations: automations, now: Date())
    }

    /// What the hook prints: "" or one line of JSON. Every hook but session-end registers the session: the plugin may be loaded
    /// into one that is already running.
    static func hook(_ name: String, payload: Data, env: [String: String], agent process: LiveProcess?, automations: URL?, now: Date) -> String {
        guard ["session-start", "stop", "ask-open", "ask-closed", "session-end"].contains(name), let process,
              let input = try? JSONDecoder().decode(HookInput.self, from: payload), LaunchPlanner.isValidSessionID(input.session_id) else { return "" }
        let dir = Live.directory(env: env), old = Live.registered(process.pid, in: dir), same = old?.conversation == input.session_id
        if name == "session-end" {
            // `/clear` ends the old conversation and starts the next one in the same process, in either order.
            if same { unlink(Live.registry(process.pid, in: dir).path) }
            return ""
        }
        let config = configFolder(env: env), transcript = input.transcript_path ?? (same ? old?.transcript : nil)
        // The launch folder, for a resume: the hook's own `cwd` follows the agent's `cd`.
        var agent = LiveAgent(agent: "claude", pid: process.pid, started: process.started, conversation: input.session_id,
                              name: title(input.session_title, pid: process.pid, config: config, transcript: transcript) ?? (same ? old?.name : nil) ?? "",
                              cwd: old?.cwd ?? env["CLAUDE_PROJECT_DIR"] ?? input.cwd ?? "", configDir: config, transcript: transcript,
                              pluginVersion: pluginVersion(env: env) ?? old?.pluginVersion, updatedAt: now)
        let lines = switch name {
        case "stop": pending(agent, by: "stop", settled: 10, now: now, in: dir)
        case "ask-open": pending(agent, by: "ask", settled: 0, now: now, in: dir)
        default: [String]()
        }
        agent.asking = name == "ask-open" && lines.isEmpty
        let registered = (try? Live.register(agent, in: dir)) != nil
        switch name {
        case "stop" where !lines.isEmpty:
            return json(["decision": "block", "reason": lines.joined(separator: "\n")])
        case "ask-open" where !lines.isEmpty:
            return json(["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason":
                (lines + ["Handle this first. Ask your question afterwards if it still applies."]).joined(separator: "\n")]])
        case "session-start" where registered:
            guard let context = context(agent, automations: automations, in: dir) else { return "" }
            return json(["hookSpecificOutput": ["hookEventName": "SessionStart", "additionalContext": context]])
        default: return ""
        }
    }

    /// The lines of what waits in the inbox, and of what was shown `settled` seconds ago or more but never fetched (once per event;
    /// a line the listener printed a moment ago is still on its way to the agent).
    private static func pending(_ agent: LiveAgent, by: String, settled: TimeInterval, now: Date, in dir: URL) -> [String] {
        let again = Live.unread(of: agent, in: dir).filter { now.timeIntervalSince($0.at) >= settled }.compactMap { Live.claimRepeat($0.event.id, in: dir)?.event }
        let new = Live.inbox(of: agent.pid, in: dir).filter { $0.conversation == agent.conversation }.compactMap { Live.take($0, by: by, for: agent, now: now, in: dir)?.event }
        for event in new where event.prompt.isEmpty { try? Live.markRead(event.id, in: dir) }
        return (again + new).map { oneLine($0.line) }
    }

    /// What a starting session is told. The links are read without the store's lock: the app may hold it, and saves are atomic.
    private static func context(_ agent: LiveAgent, automations: URL?, in dir: URL) -> String? {
        if let other = Live.agents(in: dir).first(where: { $0.conversation == agent.conversation && $0.pid != agent.pid }) {
            return "PullPing: this conversation is already open in another window (process \(other.pid), folder \(oneLine(other.cwd))). Two copies overwrite each other's history. "
                + "Tell the user and do not continue here unless they say so."
        }
        guard let data = automations.flatMap({ try? Data(contentsOf: $0) }), let file = try? StateStore.decoder.decode(AutomationFile.self, from: data) else { return nil }
        let linked = file.sessions.filter { $0.sessionID == agent.conversation }.map { "\($0.pr.repo) #\($0.pr.number)" }
        guard !linked.isEmpty else { return nil }
        return """
            PullPing: this session is linked to \(linked.joined(separator: ", ")).
            New activity there reaches you by itself, as one line that starts with "PullPing"; run the `pullping live show <event id>` it names and follow what that prints.
            Check the connection with `pullping live status`; do not poll GitHub for these pull requests.
            """
    }

    private static func json(_ object: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    /// One event is one line, whatever a login or a rule name holds.
    static func oneLine(_ text: String) -> String {
        PromptTemplate.clean(text.split(whereSeparator: \.isNewline).joined(separator: " "), max: .max)
    }

    // MARK: listen

    /// `args` without `live listen`. Runs until the agent ends; its standard output is the agent's.
    public static func listen(_ args: [String], env: [String: String]) -> (output: String, error: String, status: Int32) {
        do {
            let (values, flags, positional) = try AutomationCLI.parse(args, options: ["agent", "session", "cwd"], flags: ["once"])
            try AutomationCLI.noArguments(positional)
            if let kind = values["agent"], !["claude", "codex", "other"].contains(kind) { throw AutomationCLI.Usage(message: "--agent must be claude, codex or other") }
            guard let agent = LiveProcess.agent() else { throw AutomationCLI.Failure(message: "no agent runs this command") }
            let dir = Live.directory(env: env), old = Live.registered(agent.pid, in: dir)
            let kind = values["agent"] ?? old?.agent ?? ["codex", "claude"].first { agent.path.lowercased().contains($0) }
                ?? (env["CODEX_THREAD_ID"] != nil ? "codex" : env["CLAUDE_CODE_SESSION_ID"] != nil ? "claude" : "other")
            var own: LiveAgent?
            if let id = values["session"] ?? sessionID(env: env, agent: kind) {
                guard LaunchPlanner.isValidSessionID(id) else { throw AutomationCLI.Usage(message: "--session may only contain letters, digits, '.', '_' and '-' (at most 128)") }
                let config = kind == "claude" ? configFolder(env: env) : nil
                own = LiveAgent(agent: kind, pid: agent.pid, started: agent.started, conversation: id,
                                name: config.flatMap { title(nil, pid: agent.pid, config: $0, transcript: nil) } ?? "",
                                cwd: values["cwd"].map { URL(fileURLWithPath: $0).standardizedFileURL.path } ?? old?.cwd
                                    ?? (kind == "claude" ? ClaudeSessions.launchDirectory(sessionID: id, env: env) : nil)
                                    ?? env["PWD"] ?? FileManager.default.currentDirectoryPath,
                                configDir: config, pluginVersion: pluginVersion(env: env), updatedAt: Date())
            }
            // The plugin's hooks register the session (`pluginVersion`), and the id in this environment may be the one from before a
            // `/clear`. Run by an agent without them, or with a session named, this command keeps the registration right.
            let hooked = old.map { $0.pluginVersion != nil } ?? (values["agent"] == nil && !flags.contains("once"))
            if let own, own.conversation != old?.conversation, values["session"] != nil || !hooked { try Live.register(own, in: dir) }
            signal(SIGPIPE, SIG_IGN)
            let listener = LiveListener(agent: agent, dir: dir, once: flags.contains("once"), fallback: own, isOpen: {
                var out = pollfd(fd: STDOUT_FILENO, events: 0, revents: 0)
                return poll(&out, 1, 0) <= 0 || Int32(out.revents) & (POLLHUP | POLLERR | POLLNVAL) == 0
            }, emit: { line in
                let bytes = Array((line + "\n").utf8)
                return write(STDOUT_FILENO, bytes, bytes.count) == bytes.count
            })
            let signals = [SIGTERM, SIGHUP, SIGINT].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { listener.stop() }
                source.resume()
                return source
            }
            defer { signals.forEach { $0.cancel() } }
            if let problem = listener.run() { throw AutomationCLI.Failure(message: problem) }
            return ("", "", 0)
        } catch {
            return AutomationCLI.outcome(error, group: "live")
        }
    }
}

/// Hands the events of one agent process to `emit`, one line each. It serves the process: which conversation that holds is the
/// registry's business, asked again for every event.
final class LiveListener: @unchecked Sendable {
    private let agent: LiveProcess, dir: URL, once: Bool, patience: TimeInterval
    /// Registered when no hook does within `patience`.
    private let fallback: LiveAgent?
    private let isOpen: () -> Bool, emit: (String) -> Bool
    private let wake = DispatchSemaphore(value: 0), stopLock = NSLock()
    private var stopped = false

    init(agent: LiveProcess, dir: URL, once: Bool = false, patience: TimeInterval = 10, fallback: LiveAgent? = nil,
         isOpen: @escaping () -> Bool = { true }, emit: @escaping (String) -> Bool) {
        (self.agent, self.dir, self.once, self.patience, self.fallback, self.isOpen, self.emit) = (agent, dir, once, patience, fallback, isOpen, emit)
    }

    func stop() {
        stopLock.withLock { stopped = true }
        wake.signal()
    }

    private var isOver: Bool { stopLock.withLock { stopped } || !agent.isAlive || !isOpen() }

    /// Until the agent ends, `stop()`, or nobody reads the output. At once when another listener serves this agent. Returns a problem.
    func run() -> String? {
        let lock = Live.lock(agent.pid, in: dir), box = Live.inboxFile("", agent.pid, in: dir)
        guard (try? Live.makeFolder(of: lock)) != nil, (try? Live.makeFolder(of: box)) != nil else { return "can't write in \(dir.path)" }
        let fd = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return "can't open \(lock.path)" }
        defer { close(fd) }
        var tries = 1
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if tries == 3 { return nil }
            tries += 1
            usleep(150_000)
        }
        ftruncate(fd, 0)
        if let me = LiveProcess(getpid()), let data = try? Live.encoder.encode(me) { _ = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) } }
        defer { ftruncate(fd, 0) }

        let wake = wake, queue = DispatchQueue(label: "pullping.live")
        let gone = DispatchSource.makeProcessSource(identifier: agent.pid, eventMask: .exit, queue: queue)
        gone.setEventHandler { wake.signal() }
        gone.resume()
        defer { gone.cancel() }
        let folder = open(box.deletingLastPathComponent().path, O_EVTONLY | O_CLOEXEC)
        guard folder >= 0 else { return "can't watch \(box.deletingLastPathComponent().path)" }
        let changed = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: queue)
        changed.setEventHandler { wake.signal() }
        changed.setCancelHandler { close(folder) }
        changed.resume()
        defer { changed.cancel() }
        return serve()
    }

    private func serve() -> String? {
        let deadline = Date().addingTimeInterval(patience)
        while Live.registered(agent.pid, in: dir) == nil {  // the plugin starts the hook and the listener together
            if isOver { return nil }
            if Date() >= deadline {
                guard let fallback, (try? Live.register(fallback, in: dir)) != nil else { return "no agent session to listen for; use --session <id>" }
                break
            }
            usleep(100_000)
        }
        while !isOver {
            for event in Live.inbox(of: agent.pid, in: dir) {
                if isOver { return nil }
                guard let holder = Live.registered(agent.pid, in: dir), holder.conversation == event.conversation,
                      let taken = Live.take(event, by: "listener", for: holder, now: Date(), in: dir) else { continue }
                guard emit(LiveCLI.oneLine(event.line)) else {
                    Live.putBack(taken, in: dir)
                    return nil
                }
                if event.prompt.isEmpty { try? Live.markRead(event.id, in: dir) }
                if once { return nil }
            }
            _ = wake.wait(timeout: .now() + 15)
        }
        return nil
    }
}
