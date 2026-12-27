import AppKit
import CryptoKit
import PullPingCore

/// Runs for a conversation that exists already: each waits in `AutomationFile.deliveries` while `Delivery` decides whether it is pushed
/// into the open session, resumes a closed one, or waits. Here: the clock, the launches, the notices and the Activity lines.
extension Store {
    private var desk: DeliveryDesk { DeliveryDesk(store: automationStore, env: liveEnvironment) }

    // MARK: The clock

    /// Looks at every delivery now, then every 5 seconds while one is on the move (the 30-second tick sees the rest).
    func followDeliveries() {
        guard !following else { followMore = true; return }
        guard automationFile.enabled, !automationFile.deliveries.isEmpty || deliveryNotes.contains(where: { !$0.value.isEmpty }) else { return }
        following = true
        followSoon?.cancel()
        Task {
            repeat {
                followMore = false
                for seen in automationStore.load().deliveries { await look(seen) }
            } while followMore
            following = false
            reload()
            clickedDeliveries.formIntersection(automationFile.deliveries.map(\.key))
            dropOldNotes()
            guard automationFile.deliveries.contains(where: Self.moves) else { return }
            followSoon = Task {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { followDeliveries() }
            }
        }
    }

    /// Starting, looked at a second time, or pushed moments ago.
    private static func moves(_ r: PendingDelivery) -> Bool {
        switch r.state {
        case .launched: true
        case .waiting: r.failure == nil && (r.notRunningSince != nil || Date().timeIntervalSince(r.createdAt) < 60)
        case .pushed(_, _, let at): Date().timeIntervalSince(at) < 120
        }
    }

    /// The outcome of one look, or nil when the record moved on meanwhile.
    @discardableResult
    func look(_ seen: PendingDelivery, retry: Bool = false) async -> PendingDelivery? {
        // Turned off meanwhile: it starts and sends nothing more. (A removed hook was used up by this very run.)
        if case .waiting = seen.state, let rule = automationStore.load().automations.first(where: { $0.id == seen.ruleID }), !rule.enabled {
            automationStore.mutate { $0.deliveries.removeAll { $0.key == seen.key } }
            note(seen, "not delivered: \(seen.ruleName) was turned off")
            return nil
        }
        // What an event started by itself holds while PullPing is paused, and goes once its pull request is muted; a click still counts.
        if case .waiting = seen.state, !retry, seen.event != nil, seen.ruleID != Automation.handlerID, !clickedDeliveries.contains(seen.key) {
            if isPaused { return nil }
            if tracked.prs[seen.prID]?.muted == true {
                automationStore.mutate { $0.deliveries.removeAll { $0.key == seen.key } }
                note(seen, "not delivered: it is muted")
                return nil
            }
        }
        let desk = desk, error: String? = seen.runID.flatMap { launchErrors[$0] }, at = deliveryClock()
        guard let (r, actions) = await Task.detached(operation: { desk.look(seen, retry: retry, launchError: error, now: at) }).value else { return nil }
        for action in actions { await perform(action, r) }
        return r
    }

    private func perform(_ action: Delivery.Action, _ r: PendingDelivery) async {
        switch action {
        case .push:
            NotificationPanels.shared.setRun(prID: r.prID, RunLine(phase: .running, text: "Sent to its session · \(r.ruleName)"))
            moveClicked(r, runs: true)
            if r.focus == .show { showSession(r) }
        case .resume(let runID):
            NotificationPanels.shared.setRun(prID: r.prID, RunLine(phase: .starting, text: "Resuming its session · \(r.ruleName)…"))
            let error: String?
            do {
                let plan = try desk.resumePlan(r, runID: runID, runsDir: AgentLauncher.runsDir, home: NSHomeDirectory(), installed: installed)
                error = await launcher(plan).error
            } catch let problem { error = problem.localizedDescription }
            if let error {
                launchErrors[runID] = error
                followMore = true
            } else {
                moveClicked(r, runs: true)
                NotificationPanels.shared.setRun(prID: r.prID, RunLine(phase: .running, text: "Agent running · \(r.ruleName) in \(desk.target(r, in: automationStore.load()).launcher.title)"))
            }
        case .notice(let kind):
            if kind != .question { moveClicked(r, runs: false) }
            await show(kind, r)
        case .clearNotice: dropNote(Self.noteID(r))
        case .log(let text): note(r, text)
        case .failed(let why):
            r.runID.map { launchErrors[$0] = nil }
            note(r, Delivery.reason(why), ok: false)
        case .done(let outcome):
            dropNote(Self.noteID(r))
            r.runID.map { launchErrors[$0] = nil }
            if case .tookOver = outcome { followMore = true }  // what waited behind it goes to whoever is linked now
        case .ring, .withdraw, .wait, .giveUp: break  // the desk did these, or there is nothing to do
        }
    }

    // MARK: Sessions

    func liveAgents() async -> [LiveAgent] {
        let dir = desk.live
        return await Task.detached { Live.agents(in: dir) }.value
    }

    /// The linked conversations that are in the middle of a turn: an event for them starts no new one.
    func working(_ agents: [LiveAgent], linked: [SessionLink]) -> Set<String> {
        let ids = Set(linked.map(\.sessionID))
        return Set(agents.filter { ids.contains($0.conversation) && DeliveryDesk.working($0, env: liveEnvironment) }.map(\.conversation))
    }

    /// Every tick: the live folder's leftovers go, and a link takes the name its session has now.
    func lookAtSessions() {
        let dir = desk.live
        Task {
            let names = await Task.detached {
                Live.sweep(now: Date(), in: dir)
                return Dictionary(Live.agents(in: dir).filter { !$0.name.isEmpty }.map { ($0.conversation, $0.name) }, uniquingKeysWith: { a, _ in a })
            }.value
            guard automationFile.sessions.contains(where: { names[$0.sessionID].map { [name = $0.name] in $0 != name } ?? false }) else { return }
            automationStore.mutate { file in
                for i in file.sessions.indices { if let name = names[file.sessions[i].sessionID] { file.sessions[i].name = name } }
            }
            reload()
        }
    }

    /// New activity while the first review still runs: one line into its session, when that is connected.
    func sendHeadsUps(_ matches: [AutomationMatcher.Match], agents: [LiveAgent]) {
        let dir = desk.live
        for m in matches {
            var sent = false
            if let session = link(for: m.pr)?.sessionID, let agent = agents.first(where: { $0.conversation == session }), Live.connected(agent, in: dir) {
                // Its own id: the same event may start a run when the review is over.
                let id = Delivery.eventID(rule: m.automation.id, pr: m.pr.id, event: "heads-up|\(m.event.id)", attempt: 1)
                sent = (try? Live.push(LiveEvent(id: id, conversation: session, pr: m.pr.url.absoluteString,
                                                 line: Delivery.headsUp(label: m.event.kind.label, actor: m.event.actor, url: m.pr.url.absoluteString, head: m.pr.headOID),
                                                 prompt: "", createdAt: Date()), to: agent, in: dir)) != nil
            }
            note(m.automation, m.pr, m.event.kind, sent ? "told the session that reviews it: the review is not posted yet"
                : "arrived while the first review runs; its session has no live connection, so it was not told")
        }
    }

    // MARK: Activity

    func note(_ a: Automation, _ pr: TrackedPR, _ event: EventKind?, _ text: String, ok: Bool? = nil) {
        var entry = ActivityEntry(run: a, pr: pr, account: account(pr.accountID)?.login ?? "", event: event, error: nil, at: Date())
        (entry.ok, entry.error) = (ok, text)
        record([entry])
    }

    private func note(_ r: PendingDelivery, _ text: String, ok: Bool? = nil) {
        var a = automationFile.handler
        (a.id, a.name, a.sessionID) = (r.ruleID, r.ruleName, r.conversation)  // Activity says "resume 1a2b…", not "new session"
        note(a, tracked.prs[r.prID] ?? r.pull, r.event?.kind, text, ok: ok)
    }

    // MARK: Notices

    /// One per pull request and session: a later one replaces it in place.
    static func noteID(_ r: PendingDelivery) -> UUID {
        let b = Array(SHA256.hash(data: Data("\(r.prID)|\(r.conversation)".utf8)))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func show(_ kind: Delivery.Notice, _ r: PendingDelivery) async {
        guard settings.notificationsEnabled else { return }
        let desk = desk, place = await Task.detached { desk.place(r.conversation) }.value
        let canShow = desk.target(r, in: automationStore.load()).launcher == .ghostex
        let words = Delivery.text(kind, for: r, place: place, canShow: canShow, home: NSHomeDirectory())
        let id = Self.noteID(r)
        let actions = words.buttons.map { button in
            PanelAction(id: UUID(), title: button.rawValue, run: { [weak self] in self?.press(button, r) }, symbol: Self.symbol(button))
        }
        // "Gave up" has no delivery behind it any more and stays until dismissed.
        deliveryNotes[id] = kind == .gaveUp ? "" : r.key
        if let limitSink { return limitSink(words.title, words.session + "\n" + words.text, actions) }
        NotificationPanels.shared.show(note: words.session + "\n" + words.text, title: words.title, id: id, actions: actions)
    }

    private static func symbol(_ button: Delivery.Button) -> String {
        switch button {
        case .retry: "arrow.clockwise"
        case .showSession, .resumeSession: "terminal"
        case .copyResumeCommand: "doc.on.doc"
        case .anotherSession: "person.badge.plus"
        case .dismiss: "xmark"
        }
    }

    func press(_ button: Delivery.Button, _ r: PendingDelivery) {
        switch button {
        case .retry: retry(r)
        case .showSession: showSession(r)
        case .resumeSession: retry(r, show: true)
        case .copyResumeCommand:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(r.resumeCommand, forType: .string)
        case .anotherSession: handleWithAnotherSession(r)
        case .dismiss: dropNote(Self.noteID(r))
        }
    }

    /// Routes the event again now. One that PullPing gave up on goes back into the list first, as a new try.
    private func retry(_ r: PendingDelivery, show: Bool = false) {
        dropNote(Self.noteID(r))
        automationStore.mutate { file in
            if let i = file.deliveries.firstIndex(where: { $0.key == r.key }) {
                if show { file.deliveries[i].focus = .show }
            } else {
                var again = r
                again.reopen(now: Date())
                if show { again.focus = .show }
                file.deliveries.append(again)
            }
        }
        Task {
            if let now = desk.current(r) { await look(now, retry: true) }
            reload()
            followDeliveries()
        }
    }

    /// Ghostex finds the window of an agent session; the other apps offer nothing like it, so there the notice says where it runs.
    private func showSession(_ r: PendingDelivery) {
        showSession(r.conversation, r.agent, in: desk.target(r, in: automationStore.load()).launcher)
    }

    func showSession(_ conversation: String, _ agent: AgentKind, in launcher: Launcher) {
        if launcher == .ghostex { showWindow(conversation, agent) }
    }

    /// A new session with the prompt this run had, under the take-over note. The link stays until the new session sets it itself.
    private func handleWithAnotherSession(_ r: PendingDelivery) {
        dropNote(Self.noteID(r))
        let file = automationStore.load(), now = Date()
        guard let pr = tracked.prs[r.prID], let account = account(pr.accountID) else {
            return NotificationPanels.shared.show(note: "PullPing no longer tracks this \(r.pull.noun).", title: r.ref.words, id: Self.noteID(r), actions: [])
        }
        var rule = file.automations.first { $0.id == r.ruleID } ?? file.handler
        rule.sessionID = nil
        let kind = r.notice ?? .noConnection
        let reason = kind == .notResumed ? Delivery.reason(r.failure) : kind == .noConnection ? "it is open but has no live connection to PullPing"
            : kind == .notPickedUp ? "it was told and did not read the event" : "the event was not delivered in \(r.hoursWords)"
        let transcript = SessionFinder.transcript(agent: r.agent, sessionID: r.conversation, env: liveEnvironment)
        automationStore.mutate { file in
            if let i = file.deliveries.firstIndex(where: { $0.key == r.key }) { (file.deliveries[i].tookOverAt, file.deliveries[i].notice) = (now, nil) }
        }
        launch(rule, pr: pr, login: account.login, event: r.event, eventID: "manual:\(now.ISO8601Format())", key: "another|\(r.key)", file: file, at: now,
               target: r.target, takeOver: TakeOver(note: file.takeOverNote, values: [
                   "lost_session_name": r.name ?? "", "lost_session_id": r.conversation, "lost_agent": r.agent.rawValue, "lost_session_dir": r.cwd,
                   "lost_reason": reason, "lost_transcript": transcript ?? "not found",
               ]), replaces: r.key)
    }

    private func dropNote(_ id: UUID) {
        guard deliveryNotes.removeValue(forKey: id) != nil else { return }
        NotificationPanels.shared.dismiss(prID: "note:\(id)")
    }

    /// A delivery that ended in another process (`pullping live retry`) takes its notice along; "gave up" stays until dismissed.
    private func dropOldNotes() {
        let keys = Set(automationFile.deliveries.filter { $0.notice != nil }.map(\.key))
        for (id, key) in deliveryNotes where !key.isEmpty && !keys.contains(key) { dropNote(id) }
    }
}
