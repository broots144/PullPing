import Foundation

/// The router with its hands: reads the facts of one waiting delivery, moves it on (`Delivery.follow`) under the file lock and works
/// the live folder. Used by the app's clock and by `pullping session resume` / `live retry`; launching a resume, notices and the
/// log are the caller's. Reads files, so off the main thread.
public struct DeliveryDesk: Sendable {
    public let store: AutomationStore
    public let live: URL
    let env: [String: String]

    public init(store: AutomationStore, env: [String: String]) {
        self.store = store
        live = Live.directory(env: env)
        self.env = env
    }

    /// `retry`: the user's or an agent's Retry. nil: another process moved the record on, look again.
    /// `launchError`: what the launch of the record's last resume said.
    public func look(_ seen: PendingDelivery, retry: Bool = false, launchError: String? = nil, now: Date = Date()) -> (record: PendingDelivery, actions: [Delivery.Action])? {
        let file = store.load()
        let facts = facts(seen, in: file, launchError: launchError, now: now), runID = UUID().uuidString
        let result = store.mutate { file -> (record: PendingDelivery, actions: [Delivery.Action])? in
            let result = retry ? Delivery.retry(seen, in: &file.deliveries, facts: facts, runID: runID, now: now)
                : Delivery.follow(seen, in: &file.deliveries, facts: facts, runID: runID, now: now)
            // The run was counted when its event came; it did not start after all.
            if let (r, actions) = result, let why = actions.lazy.compactMap({ if case .failed(let why) = $0 { why } else { nil } }).first,
               let i = file.runs.lastIndex(where: { $0.automationID == r.ruleID && $0.prID == r.prID && $0.eventID == r.eventID }) {
                (file.runs[i].ok, file.runs[i].detail) = (false, Delivery.reason(why))
            }
            return result
        }
        guard let (record, actions) = result else { return nil }
        for action in actions {
            switch action {
            // A failed write shows as an event that is nowhere: the next look writes it again.
            case .push(let agent): try? Live.push(record.liveEvent, to: agent, in: live)
            case .ring: _ = Live.ringAgain(record.id, in: live)
            case .withdraw(let pid): _ = Live.withdraw(seen.id, agentPid: pid, in: live)
            case .done(.tookOver): Live.retire(seen.id, in: live)
            default: break
            }
        }
        return (record, actions)
    }

    func facts(_ r: PendingDelivery, in file: AutomationFile, launchError: String?, now: Date) -> Delivery.Facts {
        var f = Delivery.Facts()
        let agents = Live.agents(in: live)
        f.agent = agents.first { $0.conversation == r.conversation }
        if f.agent == nil {
            // PullPing's own resume proves itself by its session, not by its process: that one may be about to fail.
            if case .launched = r.state { f.runningElsewhere = Self.listed(r.conversation, agent: r.agent, env: env, now: now) }
            else { f.runningElsewhere = Self.running(r.conversation, agent: r.agent, env: env, now: now) }
        }
        if case .pushed(let pid, let started, _) = r.state {
            f.receiver = agents.first { $0.pid == pid && abs($0.started - started) < 1 }
            f.event = Live.state(of: r.id, agentPid: pid, in: live)
            f.repeated = Live.taken(r.id, in: live)?.event.again ?? false
        }
        if let agent = f.receiver ?? f.agent {
            f.connected = Live.connected(agent, in: live)
            f.busy = Self.working(agent, env: env)
        }
        // A hook that names its own session does not follow the pull request's link.
        if r.ruleID == Automation.handlerID || file.automations.first(where: { $0.id == r.ruleID })?.usesLinkedSession == true {
            f.link = file.link(for: r.repo, number: r.number)
        }
        f.launchError = launchError
        f.exit = r.runID.flatMap { exit($0) }
        f.launchOpen = file.deliveries.contains { d in
            d.key != r.key && d.conversation == r.conversation && d.failure == .noSign && d.runID.map { exit($0) == nil } ?? false
        }
        f.pluginKnown = Live.seen(in: live, now: now)
        return f
    }

    /// `runs/<run id>.exit`, "<exit code> <seconds>", written by the launch script when the agent ends.
    private func exit(_ runID: String) -> (code: Int32, seconds: Double)? {
        guard let folder = store.runsDirectory, let text = try? String(contentsOf: folder.appendingPathComponent("\(runID).exit"), encoding: .utf8) else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, let code = Int32(parts[0]), let seconds = Double(parts[1]) else { return nil }
        return (code, seconds)
    }

    /// The record as saved now, whatever attempt or state it is in.
    public func current(_ r: PendingDelivery) -> PendingDelivery? { store.load().deliveries.first { $0.key == r.key } }

    /// The resume an `.resume` action asks for: the conversation in its launch folder, in the rule's launcher, with the saved prompt.
    public func resumePlan(_ r: PendingDelivery, runID: String, runsDir: URL, home: String, installed: (Launcher) -> Bool = { _ in true }) throws -> LaunchPlan {
        let file = store.load(), target = target(r, in: file)
        var a = file.handler
        (a.name, a.prompt, a.agent, a.agentCommand) = (r.ruleName, "", r.agent, r.agentCommand ?? "")
        (a.sessionID, a.workingDirectory, a.launcher, a.customCommand) = (r.conversation, r.cwd, target.launcher, target.customCommand)
        var plan = try LaunchPlanner.plan(a, pr: r.pull, event: r.event, account: "", runID: runID, runsDir: runsDir, home: home, installed: installed,
                                          target: target, focus: r.focus ?? file.autoFocus)
        plan.promptText = r.prompt
        return plan
    }

    /// Where the rule opens its sessions; a target that is gone is the default one.
    public func target(_ r: PendingDelivery, in file: AutomationFile) -> LaunchTarget { file.targets.first { $0.id == r.target } ?? file.defaultTarget }

    /// "process 123 (tmux) on ttys004" of what holds the conversation open, for the notices.
    public func place(_ conversation: String) -> String? {
        (Live.agent(holding: conversation, in: live)?.pid ?? ClaudeSessions.running(sessionID: conversation, env: env).first?.pid
            ?? Self.starting([conversation], env: env)[conversation]).map { pid in
            let program = LiveProcess(pid).flatMap { $0.path.split(separator: "/").last }.map { " (\(PromptTemplate.clean(String($0), max: 40)))" } ?? ""
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_tdev != -1, let name = devname(info.kp_eproc.e_tdev, S_IFCHR) else {
                return "process \(pid)\(program)"
            }
            return "process \(pid)\(program) on \(String(cString: name))"
        }
    }

    /// Open in some terminal, with or without a live connection.
    public func isOpen(_ conversation: String, agent: AgentKind, now: Date = Date()) -> Bool {
        Live.agent(holding: conversation, in: live) != nil || Self.running(conversation, agent: agent, env: env, now: now)
    }

    /// For `session show` and `list`: each link's session, by its id, from one look at the processes.
    static func states(_ links: [SessionLink], env: [String: String], now: Date) -> [String: String] {
        let live = Live.directory(env: env), agents = Live.agents(in: live), starting = starting(Set(links.map(\.sessionID)), env: env)
        return Dictionary(links.map { link in
            let id = link.sessionID
            if let held = agents.first(where: { $0.conversation == id }) { return (id, Live.connected(held, in: live) ? "connected" : "open, no live connection") }
            return (id, starting[id] != nil || listed(id, agent: link.agent, env: env, now: now) ? "open, no live connection" : "not running")
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Open somewhere without a registration, or about to be.
    public static func running(_ conversation: String, agent: AgentKind, env: [String: String], now: Date) -> Bool {
        listed(conversation, agent: agent, env: env, now: now) || starting([conversation], env: env)[conversation] != nil
    }

    /// Claude Code's own list of running sessions; for Codex, which keeps none, a transcript that changed in the last 2 minutes.
    static func listed(_ conversation: String, agent: AgentKind, env: [String: String], now: Date) -> Bool {
        guard agent != .claude else { return !ClaudeSessions.running(sessionID: conversation, env: env).isEmpty }
        let changed = SessionFinder.transcript(agent: agent, sessionID: conversation, env: env)
            .flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date }
        return changed.map { now.timeIntervalSince($0) < SessionFinder.openWithin } ?? false
    }

    /// A process has the id on its command line but registered nowhere yet: an agent that waits at a question before its session
    /// starts (a trust or update notice), or a wrapper that restarts it. One known to hold another conversation by now (`/clear`),
    /// and the programs above it, do not count.
    static func starting(_ conversations: Set<String>, env: [String: String]) -> [String: Int32] {
        var naming: [(id: String, pid: Int32)] = []
        for pid in LiveProcess.all() { for id in conversations.intersection(LiveProcess.arguments(pid)) { naming.append((id, pid)) } }
        guard !naming.isEmpty else { return [:] }
        var known = Set<Int32>()
        for var pid in Live.agents(in: Live.directory(env: env)).map(\.pid) + ClaudeSessions.pids(env: env) {
            while pid > 1, known.insert(pid).inserted, let process = LiveProcess(pid) { pid = process.parent }
        }
        return Dictionary(naming.filter { !known.contains($0.pid) }.map { ($0.id, $0.pid) }, uniquingKeysWith: { a, _ in a })
    }

    /// In the middle of a turn, by Claude Code's own session file; unknown counts as not.
    public static func working(_ agent: LiveAgent, env: [String: String]) -> Bool {
        ClaudeSessions.running(sessionID: agent.conversation, env: env, configDir: agent.configDir).contains(where: \.busy)
    }
}

extension PendingDelivery {
    /// The same for every attempt.
    public var key: String { "\(ruleID)|\(prID)|\(eventID)" }

    /// The pull request as far as a resume needs it (it may have left tracking since).
    public var pull: TrackedPR {
        var pr = TrackedPR(id: prID, accountID: ruleID, firstTrackedAt: createdAt)
        (pr.repo, pr.number, pr.headOID) = (repo, number, head)
        if let url = URL(string: url) { pr.url = url }
        return pr
    }

    /// `cd '<folder>' && claude --resume '<id>'`, for the user to paste (Copy Resume Command).
    public var resumeCommand: String {
        var a = Automation(id: ruleID, name: "", kinds: [], prompt: "", workingDirectory: cwd, createdAt: createdAt)
        (a.agent, a.agentCommand) = (agent, agentCommand ?? "")
        let command = LaunchPlanner.agentCommand(a, session: conversation, newSession: nil, promptPath: "")
        return "cd \(LaunchPlanner.shellQuote(cwd)) && " + (command.hasPrefix("\\") ? String(command.dropFirst()) : command)
    }
}

/// Reaching a conversation from the command line: the same looks as the app's, one after the other, until it is clear.
extension DeliveryDesk {
    public enum Reached: Sendable, Equatable { case delivered, resumed, unreachable(String) }

    /// `r` is in the list. `launch`: runs a resume plan, its error or nil. `confirm`: wait until the resumed session shows up, or
    /// the open one read the event (`readLimit`).
    /// The app may work on the same record at the same time; whoever is first does it, once.
    public func reach(_ r: PendingDelivery, retry: Bool, confirm: Bool, runsDir: URL, home: String, installed: (Launcher) -> Bool,
                      readLimit: TimeInterval = 60, launch: (LaunchPlan) async -> String?) async -> Reached {
        // This look can't show a notice: the app shows it at its own next one.
        defer {
            store.mutate { file in if let i = file.deliveries.firstIndex(where: { $0.key == r.key }) { file.deliveries[i].notice = nil } }
        }
        var retry = retry, launchError: String?, last = r, pushedAt: Date?
        let deadline = Date().addingTimeInterval(130)
        while Date() < deadline {
            guard let seen = current(r) else {
                if case .launched = last.state { return .resumed }
                return .delivered  // only a read or resumed event leaves the list this soon
            }
            last = seen
            if case .launched = seen.state, launchError == nil, !confirm { return .resumed }
            if case .pushed(let pid, _, _) = seen.state, !retry {
                switch Live.state(of: seen.id, agentPid: pid, in: live) {
                case .read: return .delivered
                case .taken where !confirm: return .delivered
                case .taken:  // told, maybe not for the first time: only reading it proves that somebody is there
                    if pushedAt == nil { pushedAt = Date() }
                    if Date().timeIntervalSince(pushedAt!) > readLimit { return .unreachable("the session was told and did not read the event") }
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                default: break
                }
                if pushedAt == nil { pushedAt = Date() }
                if Date().timeIntervalSince(pushedAt!) > 5 { return .unreachable("the session is open but has no live connection to PullPing") }
            } else if let (now, actions) = look(seen, retry: retry, launchError: launchError) {
                (retry, last) = (false, now)
                for action in actions {
                    switch action {
                    case .resume(let runID):
                        do { launchError = await launch(try resumePlan(now, runID: runID, runsDir: runsDir, home: home, installed: installed)) }
                        catch { launchError = error.localizedDescription }
                    case .failed(let why): return .unreachable(Delivery.reason(why))
                    case .notice(.notResumed): return .unreachable(Delivery.reason(now.failure))
                    case .wait(.noConnection, _): if case .waiting = now.state { return .unreachable("the session is open but has no live connection to PullPing") }
                    case .wait(.takeOver, _): return .unreachable("another session is taking over")
                    case .done(.resumed), .done(.unconfirmed): return .resumed
                    case .done: return .delivered
                    default: break
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return .unreachable(Delivery.reason(.noSign))
    }

    /// The new session keeps the event after a Retry that failed. false: the old one got it in the meantime.
    public func takeOver(_ r: PendingDelivery, since: Date) -> Bool {
        guard let seen = current(r) else { return false }
        if case .pushed(let pid, _, _) = seen.state {
            _ = Live.withdraw(seen.id, agentPid: pid, in: live)
            if Live.state(of: seen.id, agentPid: pid, in: live) == .read { return false }
            Live.retire(seen.id, in: live)  // told before: too late to read it now
        }
        store.mutate { file in
            if let i = file.deliveries.firstIndex(where: { $0.key == r.key }) { (file.deliveries[i].tookOverAt, file.deliveries[i].notice) = (since, nil) }
        }
        return true
    }

    /// Takes an undelivered event off the list again: the caller does the work itself. false: it was delivered in the meantime.
    public func drop(_ r: PendingDelivery) -> Bool {
        guard let seen = current(r) else { return true }
        if case .pushed(let pid, _, _) = seen.state, !Live.withdraw(seen.id, agentPid: pid, in: live) {
            switch Live.state(of: seen.id, agentPid: pid, in: live) {
            case .taken, .read: return false
            default: break
            }
        }
        store.mutate { $0.deliveries.removeAll { $0.key == r.key } }
        return true
    }
}
