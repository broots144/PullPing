import Foundation
import PullPingCore

/// `pullping run`, `pullping session resume` and `pullping handler run --dry-run`: one manual run in this process, with the
/// Run Automation menu's (or Resume Session's) gates and ledger, whether or not the app runs. `args` include the command.
enum RunCLI {
    static func run(_ args: [String], env: [String: String]) async -> (output: String, error: String, status: Int32) {
        let store = AutomationStore(url: AutomationStore.defaultURL, repair: false), now = Date()
        let handoff = args.first == "session", handler = args.first == "handler"
        var request: RunRequest
        do {
            if args.first == "run", let output = try AutomationCLI.waiting(Array(args.dropFirst()), store: store, state: trackedState(env), now: now, log: { q, rule, pr in
                var entry = ActivityEntry(run: rule, pr: pr ?? q.placeholder, account: pr.map { login($0.accountID) } ?? "", event: q.event.kind, error: nil, at: now)
                (entry.ok, entry.error) = (nil, "cancelled before it started, from the command line")
                ActivityLog.write([entry], appendingTo: ActivityLog.defaultURL(env))
            }) { return (output, "", 0) }
            request = handoff ? try AutomationCLI.prepareHandlerRun(Array(args.dropFirst(2)), store: store, state: trackedState(env), env: env, now: now)
                : handler ? try AutomationCLI.prepareHandlerDryRun(Array(args.dropFirst(2)), store: store, state: trackedState(env), env: env, now: now)
                : try AutomationCLI.prepareRun(Array(args.dropFirst()), store: store, state: trackedState(env), env: env, now: now)
        } catch {
            return AutomationCLI.outcome(error, group: args.first ?? "run")
        }
        let runID = UUID().uuidString
        // Recorded like the app's runs, then logged in the activity log (the app reads it back).
        func finish(_ error: String?, cwd: String? = nil) -> (output: String, error: String, status: Int32) {
            let result = AutomationCLI.finishRun(request, runID: runID, error: error, store: store, now: now, cwd: cwd)
            ActivityLog.write([ActivityEntry(run: request.automation, pr: request.pr, account: login(request.pr.accountID), event: request.event?.kind, error: error, at: now,
                                             scenario: request.scenario, prompt: request.prompt)],
                              appendingTo: ActivityLog.defaultURL(env))
            return result
        }
        do {
            let plan = try LaunchPlanner.plan(request.automation, pr: request.pr, event: request.event, account: login(request.pr.accountID), runID: runID,
                                              runsDir: AgentLauncher.runsDir, home: NSHomeDirectory(), newSessionID: request.newSessionID,
                                              folders: request.folders, hints: request.hints, installed: { $0.isInstalled }, target: request.target,
                                              prompt: request.prompt, scenario: request.scenario, task: request.task, resumeNote: request.resumeNote,
                                              sessionLife: store.load().sessionLifeNote,
                                              focus: request.focus)
            if request.dryRun { return (AutomationCLI.dryRun(plan, json: request.json, request: request), "", 0) }
            // A conversation that exists: into its open session, or resumed; never a second copy.
            if let session = request.automation.sessionID, !session.isEmpty {
                let desk = DeliveryDesk(store: store, env: env)
                if request.prompt { return finish(await reach(&request, plan: plan, session: session, desk: desk, env: env, now: now), cwd: plan.cwd) }
                if desk.isOpen(session, agent: request.automation.agent) {
                    return finish("unreachable: the session is open already" + (desk.place(session).map { " (\($0))" } ?? ""))
                }
            }
            let (error, note) = await AgentLauncher.launch(plan)
            request.note += note
            return finish(error, cwd: plan.cwd)
        } catch {
            if request.dryRun { return ("", "pullping: \(error.localizedDescription)", 1) }
            return finish(error.localizedDescription)
        }
    }

    /// nil: delivered or resumed.
    private static func reach(_ request: inout RunRequest, plan: LaunchPlan, session: String, desk: DeliveryDesk, env: [String: String], now: Date) async -> String? {
        let a = request.automation, pr = request.pr
        let r = PendingDelivery(ruleID: a.id, ruleName: a.name, prID: pr.id, url: pr.url.absoluteString, repo: pr.repo, number: pr.number, eventID: request.eventID,
                                label: request.event?.kind.label ?? "Hand-off", actor: request.event?.actor ?? login(pr.accountID), head: pr.headOID, conversation: session, agent: a.agent, cwd: plan.cwd,
                                prompt: plan.promptText, createdAt: now, name: desk.store.load().link(for: pr.ref)?.name,
                                agentCommand: a.agentCommand.isEmpty ? nil : a.agentCommand, target: request.target?.id, focus: plan.focus, event: request.event, hours: a.limit(.hoursWaiting))
        guard desk.store.mutate({ Delivery.add(r, to: &$0.deliveries) }) else { return "this run is under way already" }
        switch await reach(r, desk: desk, retry: false, confirm: false) {
        case .delivered: request.delivered = true
        case .resumed: break
        case .unreachable(let why):
            // The caller goes on by itself, so nothing may arrive there later.
            guard desk.drop(r) else { request.delivered = true; return nil }
            return "unreachable: \(why)"
        }
        return nil
    }

    private static func reach(_ r: PendingDelivery, desk: DeliveryDesk, retry: Bool, confirm: Bool) async -> DeliveryDesk.Reached {
        await desk.reach(r, retry: retry, confirm: confirm, runsDir: AgentLauncher.runsDir, home: NSHomeDirectory(), installed: { $0.isInstalled },
                         launch: { await AgentLauncher.launch($0).error })
    }

    /// `pullping live retry --pr <url>`: the Retry button as a command. Prints delivered, resumed or "unreachable: <reason>" (exit 3).
    static func retry(_ args: [String], env: [String: String]) async -> (output: String, error: String, status: Int32) {
        let store = AutomationStore(url: AutomationStore.defaultURL, repair: false), desk = DeliveryDesk(store: store, env: env)
        let waiting: PendingDelivery
        do { waiting = try LiveCLI.waiting(Array(args.dropFirst(2)), store: store) } catch { return AutomationCLI.outcome(error, group: "live") }
        switch await reach(waiting, desk: desk, retry: true, confirm: true) {
        case .delivered: return ("delivered", "", 0)
        case .resumed: return ("resumed", "", 0)
        case .unreachable(let why):
            // Asked by the session that takes over: the old one must not get the event behind its back.
            if let at = waiting.tookOverAt {
                guard desk.takeOver(waiting, since: at) else { return ("delivered", "", 0) }
            }
            return ("unreachable: \(why)", "", 3)
        }
    }

    /// `pullping session prune`: directly, with the app's accounts and their keychain tokens (read by `/usr/bin/security`, like the app).
    static func prune(_ args: [String], env: [String: String]) async -> (output: String, error: String, status: Int32) {
        await AutomationCLI.prune(Array(args.dropFirst(2)), store: AutomationStore(url: AutomationStore.defaultURL, repair: false), state: trackedState(env),
                                  prefs: .domain(), token: { Keychain.get($0.tokenService) }, transport: URLSessionTransport(),
                                  log: ActivityLog.defaultURL(env), now: Date(), running: SessionCleanup.openNow)
    }

    /// Read only: the CLI never moves a state file it can't read aside (the app does). `PULLPING_STATE` as in smoke mode.
    static func trackedState(_ env: [String: String]) -> TrackedState {
        let url = env["PULLPING_STATE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? StateStore.defaultURL
        return (try? Data(contentsOf: url)).flatMap { try? StateStore.decoder.decode(TrackedState.self, from: $0) } ?? TrackedState()
    }

    /// `{account}`: read from the app's domain by name, since through the `pullping` symlink `Bundle.main` has no identifier. Unreadable = "".
    private static func login(_ accountID: UUID) -> String {
        let data = CFPreferencesCopyAppValue(DefaultsKey.accounts as CFString, "com.padina.pullping" as CFString) as? Data
        return data.flatMap { try? JSONDecoder().decode([Account].self, from: $0) }?.first { $0.id == accountID }?.login ?? ""
    }
}

/// `pullping --version` and `setup status`: Bundle.main's, else the Info.plist beside the real executable (through the cask's
/// `pullping` symlink Bundle.main may be the link's folder); "" in a development build.
enum AppVersion {
    static var current: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { return version }
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return "" }
        let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        return NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String ?? ""
    }
}
