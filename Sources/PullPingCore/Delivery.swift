import CryptoKit
import Foundation

/// One event for a linked conversation, in `automations.json` (`deliveries`) from the moment it has to be delivered until it is read,
/// its resume is confirmed, or it is given up. `Delivery.follow` moves it on.
public struct PendingDelivery: Codable, Sendable, Equatable, Identifiable {
    public enum State: Codable, Sendable, Equatable {
        case waiting(since: Date)
        case pushed(pid: Int32, started: Double, at: Date)
        /// Saved before the launch command runs, so no second process starts the same conversation.
        case launched(runID: String, at: Date)
    }

    public var ruleID: UUID  // `Automation.handlerID` for Handle with Agent and `session resume`
    public var ruleName: String
    public var prID: String  // TrackedPR.id
    public var url: String
    public var repo: String
    public var number: Int
    public var eventID: String  // PREvent.id, or "manual:<ISO date>"
    public var label: String
    public var actor: String
    public var head: String
    public var conversation: String
    public var agent: AgentKind
    public var cwd: String
    /// Rendered when the event came: a push and a resume say the same, also when a hook is gone or a rule changed since.
    public var prompt: String
    public var createdAt: Date
    public var attempt: Int
    public var state: State
    public var name: String?
    /// What a resume needs beside the prompt: the rule's own agent command, the `LaunchTarget.id`, and whether it shows.
    public var agentCommand: String?
    public var target: String?
    public var focus: OpenFocus?
    /// Renders the rule's prompt anew for another session; nil for a manual run.
    public var event: PREvent?
    /// Another session was started with this event; `state` stays what it was, for Retry.
    public var tookOverAt: Date?
    /// Why the last resume failed: no other one starts until Retry.
    public var failure: Delivery.Failure?
    /// The notice shown last.
    public var notice: Delivery.Notice?
    public var notRunningSince: Date?
    /// First delivered at, for this attempt.
    public var takenAt: Date?
    public var repeated: Bool?
    /// The last resume's run id: its exit file tells whether that window still holds the agent.
    public var runID: String?
    /// Its rule's `Limit.hoursWaiting` when the event came: given up after that. nil: saved by 0.17, 24.
    public var hours: Int?
    var giveUpAt: Date { createdAt + Double(hours ?? Limit.hoursWaiting.builtIn) * 3600 }
    public var hoursWords: String { Limit.hoursWaiting.words(hours ?? Limit.hoursWaiting.builtIn) }

    public init(ruleID: UUID, ruleName: String, prID: String, url: String, repo: String, number: Int, eventID: String, label: String, actor: String,
                head: String, conversation: String, agent: AgentKind, cwd: String, prompt: String, createdAt: Date, name: String? = nil,
                agentCommand: String? = nil, target: String? = nil, focus: OpenFocus? = nil, event: PREvent? = nil, hours: Int? = nil) {
        self.hours = hours
        let createdAt = Delivery.wholeSecond(createdAt)
        (self.ruleID, self.ruleName, self.prID, self.url, self.repo, self.number) = (ruleID, ruleName, prID, url, repo, number)
        (self.eventID, self.label, self.actor, self.head, self.conversation, self.agent) = (eventID, label, actor, head, conversation, agent)
        (self.cwd, self.prompt, self.createdAt, self.attempt, self.state) = (cwd, prompt, createdAt, 1, .waiting(since: createdAt))
        (self.name, self.agentCommand, self.target, self.focus, self.event) = (name, agentCommand, target, focus, event)
    }

    public var ref: PRRef { PRRef(repo: repo, number: number, page: url) }

    /// A new try of one PullPing gave up on.
    public mutating func reopen(now: Date) {
        let now = Delivery.wholeSecond(now)
        (createdAt, attempt, state) = (now, min(attempt + 1, 9), .waiting(since: now))
        (tookOverAt, failure, notice, notRunningSince, takenAt, repeated) = (nil, nil, nil, nil, nil, nil)
    }

    /// The id in the live folder; another one for each attempt.
    public var id: String { Delivery.eventID(rule: ruleID, pr: prID, event: eventID, attempt: attempt) }

    public var liveEvent: LiveEvent {
        LiveEvent(id: id, conversation: conversation, pr: url, line: Delivery.line(rule: ruleName, label: label, actor: actor, url: url, repo: repo,
                                                                                  number: number, head: head, id: id), prompt: prompt, createdAt: createdAt)
    }
}

/// What the router sees of one conversation at one moment.
public struct Snapshot: Sendable {
    /// The live process that holds the conversation (`Live.agent(holding:)`).
    public var agent: LiveAgent?
    public var connected: Bool
    /// Not registered, but the agent's own files show it running.
    public var runningElsewhere: Bool
    /// PullPing started a resume of it that is neither confirmed nor failed.
    public var launchedAt: Date?
    public var notRunningSince: Date?
    public var tookOverAt: Date?
    public var now: Date

    public init(agent: LiveAgent? = nil, connected: Bool = false, runningElsewhere: Bool = false, launchedAt: Date? = nil,
                notRunningSince: Date? = nil, tookOverAt: Date? = nil, now: Date) {
        (self.agent, self.connected, self.runningElsewhere, self.launchedAt) = (agent, connected, runningElsewhere, launchedAt)
        (self.notRunningSince, self.tookOverAt, self.now) = (notRunningSince, tookOverAt, now)
    }
}

public enum Why: Sendable, Equatable { case starting, secondLook, noConnection, takeOver }

public enum Route: Sendable, Equatable {
    /// Not connected: written all the same, the Stop hook hands it over at the next turn end.
    case push(to: LiveAgent, connected: Bool)
    case resume
    case wait(Why, until: Date)
}

/// Where the events for a linked conversation go. Pure: the caller reads the facts, saves the list and executes the actions.
public enum Delivery {
    static let startLimit: TimeInterval = 90, secondLook: TimeInterval = 10, takeOverLimit: TimeInterval = 15 * 60

    public enum Notice: String, Codable, Sendable { case question, noConnection, notResumed, notPickedUp, gaveUp }
    public enum Failure: Codable, Sendable, Equatable { case command(String), endedAtOnce(code: Int32), noSign }
    public enum Outcome: Sendable, Equatable { case read, resumed, unconfirmed, tookOver }

    public enum Action: Sendable, Equatable {
        /// `Live.push` of the record's `liveEvent`. It throws when that id was delivered already: then there is nothing to do.
        case push(LiveAgent)
        /// The same event once more, with `again`.
        case ring(LiveAgent)
        /// `Live.withdraw`. The next look sees whether it won, and routes again.
        case withdraw(pid: Int32)
        /// Launch the resume with this run id. Its result comes back as `Facts.launchError` or `Facts.exit`.
        case resume(runID: String)
        case wait(Why, until: Date)
        case notice(Notice), clearNotice
        case log(String)
        /// Counts as a failed start of the rule.
        case failed(Failure)
        /// The record is gone from the list.
        case done(Outcome), giveUp
    }

    public struct Facts: Sendable {
        /// The live process that holds the record's conversation.
        public var agent: LiveAgent?
        public var runningElsewhere = false
        /// Pushed: the live process with that pid and start time, whatever it holds now; nil = it ended.
        public var receiver: LiveAgent?
        /// Of the receiver when pushed, else of `agent`. Unknown counts as not busy.
        public var connected = false, busy = false
        /// Pushed: `Live.state` of the record's id, and whether the Stop hook repeated it.
        public var event = EventState.unknown
        public var repeated = false
        /// The pull request's link now; nil when the run names a session of its own.
        public var link: SessionLink?
        /// The last resume: the launch command's error, and the exit file.
        public var launchError: String?
        public var exit: (code: Int32, seconds: Double)?
        /// Another delivery's resume of this conversation gave no sign, and its window has not reported an end: it may still come up.
        public var launchOpen = false
        /// A registration was seen on this Mac in the last days.
        public var pluginKnown = false
        public init() {}
    }

    public static func route(_ s: Snapshot) -> Route {
        if let at = s.tookOverAt, s.now < at + takeOverLimit { return .wait(.takeOver, until: at + takeOverLimit) }
        if let agent = s.agent { return .push(to: agent, connected: s.connected) }
        if let at = s.launchedAt, s.now < at + startLimit { return .wait(.starting, until: min(s.now + 5, at + startLimit)) }
        if s.runningElsewhere { return .wait(.noConnection, until: s.now + 15) }
        // An old first look says nothing about now (the Mac slept, or PullPing was not running): look twice again.
        guard let since = s.notRunningSince, s.now < since + 120 else { return .wait(.secondLook, until: s.now + secondLook) }
        return s.now < since + secondLook ? .wait(.secondLook, until: since + secondLook) : .resume
    }

    /// false: this event is in the list already.
    public static func add(_ r: PendingDelivery, to list: inout [PendingDelivery]) -> Bool {
        guard !list.contains(where: { $0.ruleID == r.ruleID && $0.prID == r.prID && $0.eventID == r.eventID }) else { return false }
        list.append(r)
        return true
    }

    /// One look at one record. Call it inside `AutomationStore.mutate` and execute the actions after the save, so of two processes
    /// only one starts a resume. `seen`: the record the facts were read for; nil when another process moved it on or ended it since
    /// (load it and look again). The record comes back as it is after the look.
    public static func follow(_ seen: PendingDelivery, in list: inout [PendingDelivery], facts: Facts, runID: String, now: Date)
        -> (record: PendingDelivery, actions: [Action])? {
        guard let i = index(seen, list) else { return nil }
        var r = list.remove(at: i)
        let actions = Look(f: facts, others: list, runID: runID, now: wholeSecond(now)).step(&r)
        if !actions.contains(where: { if case .done = $0 { true } else { $0 == .giveUp } }) { list.insert(r, at: i) }
        // Whatever others saw before this resume is out of date: they look twice again.
        if case .launched = seen.state { for j in list.indices where list[j].conversation == r.conversation { list[j].notRunningSince = nil } }
        return (r, actions)
    }

    /// The Retry button and `live retry`: a look that also resumes after a failure, takes the event back from another session, and rings at once.
    public static func retry(_ seen: PendingDelivery, in list: inout [PendingDelivery], facts: Facts, runID: String, now: Date)
        -> (record: PendingDelivery, actions: [Action])? {
        guard let i = index(seen, list) else { return nil }
        // A window that gave no sign but whose agent process is there has the event in its prompt: no push on top, no second window.
        let coming = list[i].failure == .noSign && facts.exit == nil && facts.runningElsewhere
        if !coming { for j in list.indices where list[j].conversation == list[i].conversation { list[j].failure = nil } }
        (list[i].tookOverAt, list[i].notice) = (nil, nil)
        if case .pushed = list[i].state, case .taken = facts.event, let agent = facts.receiver, agent.conversation == list[i].conversation,
           !agent.asking, !facts.repeated, list[i].repeated != true { return (list[i], [Look.ring(&list[i], agent, wholeSecond(now))]) }
        return follow(list[i], in: &list, facts: facts, runID: runID, now: now)
    }

    private static func index(_ seen: PendingDelivery, _ list: [PendingDelivery]) -> Int? { list.firstIndex { $0.id == seen.id && $0.state == seen.state } }

    /// `automations.json` holds whole seconds: a state must compare equal after it was saved.
    static func wholeSecond(_ date: Date) -> Date { Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)) }

    private struct Look {
        let f: Facts, others: [PendingDelivery], runID: String, now: Date

        func step(_ r: inout PendingDelivery) -> [Action] {
            if case .pushed = r.state, f.event == .read { return clear(&r) + [.log("read by its session"), .done(.read)] }
            if let at = r.tookOverAt {
                if linkMoved(r) { return clear(&r) + [.log("another session took over"), .done(.tookOver)] }
                if now >= at + takeOverLimit { return clear(&r) + [.log("the new session did not link itself in 15 minutes"), .done(.tookOver)] }
                if case .pushed(let pid, _, _) = r.state, f.event == .inbox { return [.withdraw(pid: pid)] }  // or both sessions handle it
                return [.wait(.takeOver, until: at + takeOverLimit)]
            }
            switch r.state {
            case .waiting(let since): return waiting(&r, since)
            case .pushed(let pid, _, let at): return pushed(&r, pid, at)
            case .launched(_, let at): return launched(&r, at)
            }
        }

        private func waiting(_ r: inout PendingDelivery, _ since: Date) -> [Action] {
            if now >= r.giveUpAt { return giveUp(&r) }
            if let link = f.link, linkMoved(r) {  // the facts are about the old one: look again for the new one
                (r.conversation, r.agent, r.cwd, r.name) = (link.sessionID, link.agent, link.cwd, nil)
                (r.failure, r.notRunningSince, r.state) = (nil, nil, .waiting(since: now))
                return clear(&r) + [.log("another session is linked now"), .wait(.secondLook, until: now)]
            }
            let mine = others.filter { $0.conversation == r.conversation }
            let launchedAt = mine.compactMap { if case .launched(_, let at) = $0.state { at } else { nil } }.max()
            let tookOverAt = mine.filter { $0.prID == r.prID }.compactMap(\.tookOverAt).max()
            let next = route(Snapshot(agent: f.agent, connected: f.connected, runningElsewhere: f.runningElsewhere, launchedAt: launchedAt,
                                      notRunningSince: r.notRunningSince, tookOverAt: tookOverAt, now: now))
            // It came up after all, slower than 90 seconds (a question at its start, a sign-in), and has the event in its prompt.
            if r.failure == .noSign, r.runID != nil, f.exit == nil, f.agent != nil { return clear(&r) + [.log("resumed, late"), .done(.resumed)] }
            if case .push(let agent, _) = next {
                (r.state, r.failure, r.notRunningSince) = (.pushed(pid: agent.pid, started: agent.started, at: now), nil, nil)
                return [.push(agent)]
            }
            // A resume that failed while this one waited would fail again: one notice, no second window.
            if r.failure == nil, f.launchOpen { r.failure = .noSign }
            if r.failure == nil {
                r.failure = mine.first { if case .waiting(let at) = $0.state { $0.failure != nil && at >= r.createdAt } else { false } }?.failure
            }
            if r.failure != nil { return show(.notResumed, &r) }
            guard case .wait(let why, let until) = next else {
                (r.state, r.runID) = (.launched(runID: runID, at: now), runID)
                return clear(&r) + [.resume(runID: runID)]
            }
            r.notRunningSince = why == .secondLook ? until - secondLook : nil
            return (why == .noConnection && now >= since + 60 ? show(.noConnection, &r) : []) + [.wait(why, until: until)]
        }

        private func pushed(_ r: inout PendingDelivery, _ pid: Int32, _ at: Date) -> [Action] {
            // `/clear` ends a conversation as much as closing the window does.
            let receiver = f.receiver.flatMap { $0.conversation == r.conversation ? $0 : nil }
            switch f.event {
            case .read: return []  // `step`
            case .withdrawn: return again(&r)
            case .unknown:  // saved, but PullPing ended before it wrote the file; another process may be writing it now
                guard let receiver else { return again(&r) }
                return now < at + 5 ? [] : [.push(receiver)]
            case .inbox:
                // A new session takes over this pull request: its other events are not for this one either.
                let tookOver = others.contains { $0.conversation == r.conversation && $0.prID == r.prID && ($0.tookOverAt.map { now < $0 + takeOverLimit } ?? false) }
                if receiver == nil || tookOver || linkMoved(r) || now >= r.giveUpAt { return [.withdraw(pid: pid)] }
                if now >= at + 60 { return show(.noConnection, &r) }
                return f.connected && now < at + 15 ? [] : [.wait(.noConnection, until: at + 60)]
            case .taken(_, let last):
                let first = r.takenAt ?? last
                var actions: [Action] = r.takenAt == nil ? [.log("sent to its session")] : []
                r.takenAt = first
                guard let receiver else { return actions + again(&r) }
                if receiver.asking { return actions + show(.question, &r) }
                if r.notice == .noConnection || r.notice == .notResumed { actions += clear(&r) }
                if now >= r.giveUpAt { return actions + [.log("not read by its session in \(r.hoursWords)"), .giveUp] }
                if f.busy || now < last + 300 { return actions }
                if !f.repeated, r.repeated != true { return actions + [Self.ring(&r, receiver, now)] }
                return now < first + 600 ? actions : actions + show(.notPickedUp, &r)
            }
        }

        private func launched(_ r: inout PendingDelivery, _ at: Date) -> [Action] {
            let up = clear(&r) + [.log("resumed"), .done(.resumed)]
            if f.agent != nil || f.runningElsewhere { return up }
            if let error = f.launchError { return failed(&r, .command(String(error.suffix(300)))) }
            if let exit = f.exit { return exit.code != 0 && exit.seconds < 20 ? failed(&r, .endedAtOnce(code: exit.code)) : up }
            if now < at + startLimit { return [.wait(.starting, until: min(now + 5, at + startLimit))] }
            // Only Claude Code registers by itself, so another agent's silence proves nothing.
            if f.pluginKnown, r.agent == .claude { return failed(&r, .noSign) }
            return clear(&r) + [.log("started, not confirmed"), .done(.unconfirmed)]
        }

        private func failed(_ r: inout PendingDelivery, _ why: Failure) -> [Action] {
            (r.failure, r.state, r.notRunningSince) = (why, .waiting(since: now), nil)
            return [.failed(why)] + show(.notResumed, &r)
        }

        /// The second try: only for an event nobody read, taken back or shown in a conversation that ended.
        private func again(_ r: inout PendingDelivery) -> [Action] {
            guard r.attempt < 9 else { return giveUp(&r) }
            r.attempt += 1
            (r.state, r.takenAt, r.repeated, r.notRunningSince) = (.waiting(since: now), nil, nil, nil)
            return [.log("not read by its session, trying again")] + waiting(&r, now)
        }

        private func giveUp(_ r: inout PendingDelivery) -> [Action] { show(.gaveUp, &r) + [.log("not delivered, PullPing stopped trying"), .giveUp] }

        static func ring(_ r: inout PendingDelivery, _ agent: LiveAgent, _ now: Date) -> Action {
            (r.repeated, r.state) = (true, .pushed(pid: agent.pid, started: agent.started, at: now))
            return .ring(agent)
        }

        private func linkMoved(_ r: PendingDelivery) -> Bool { f.link.map { $0.sessionID != r.conversation } ?? false }

        private func show(_ notice: Notice, _ r: inout PendingDelivery) -> [Action] {
            if r.notice == notice { return [] }
            r.notice = notice
            return [.notice(notice)]
        }

        private func clear(_ r: inout PendingDelivery) -> [Action] {
            defer { r.notice = nil }
            return r.notice == nil ? [] : [.clearNotice]
        }
    }
}

// Texts
extension Delivery {
    /// The same event always gets the same id, so a repeat is refused; attempts 2 to 9 add "-2" to "-9". The length keeps the joined parts apart.
    public static func eventID(rule: UUID, pr: String, event: String, attempt: Int) -> String {
        let hash = SHA256.hash(data: Data("\(rule.uuidString)|\(pr.utf8.count)|\(pr)|\(event)".utf8))
        return "pp-" + hash.prefix(6).map { String(format: "%02x", $0) }.joined() + (attempt > 1 ? "-\(min(attempt, 9))" : "")
    }

    /// The one line the listener prints.
    public static func line(rule: String, label: String, actor: String, url: String, repo: String, number: Int, head: String, id: String) -> String {
        bounded("PullPing (\(PromptTemplate.clean(rule, max: 80))): \(what(label, actor)) on \(PRRef.kindWord(url))\(url) (\(repo) #\(number))\(head.isEmpty ? "" : ", newest commit \(head.prefix(12))")",
                ". Run `pullping live show \(id)` now and follow what it prints.")
    }

    /// For a session whose first review is not posted yet: nothing to fetch, so no record either.
    public static func headsUp(label: String, actor: String, url: String, head: String) -> String {
        bounded("PullPing: \(what(label, actor)) on \(PRRef.kindWord(url))\(url)", " while your first review is not posted yet. Newest commit \(PromptTemplate.clean(head, max: 12)). "
            + "No new instructions: take it into account and review the newest commit.")
    }

    private static func what(_ label: String, _ actor: String) -> String { label + (actor.isEmpty ? "" : " by @\(PromptTemplate.clean(actor, max: 64))") }
    private static func bounded(_ text: String, _ end: String) -> String { PromptTemplate.clean(text, max: 600 - end.count) + end }

    public enum Button: String, Sendable {
        case retry = "Retry", showSession = "Show Session", resumeSession = "Resume Session", copyResumeCommand = "Copy Resume Command"
        case anotherSession = "Handle with Another Session", dismiss = "Dismiss"
    }

    public struct NoticeText: Sendable, Equatable { public var title, session, text: String; public var buttons: [Button] }

    /// `place`: where the session runs ("process 123 on ttys004"), when known. `canShow`: the launcher can bring its window to the front.
    public static func text(_ notice: Notice, for r: PendingDelivery, place: String? = nil, canShow: Bool, home: String) -> NoticeText {
        let name = PromptTemplate.clean(r.name ?? "", max: 80)
        let folder = r.cwd == home || r.cwd.hasPrefix(home + "/") ? "~" + r.cwd.dropFirst(home.count) : r.cwd
        let session = [name.isEmpty ? "Session" : "Session \"\(name)\"", folder, "id \(r.conversation.prefix(8))", place].compactMap { $0 }.joined(separator: " · ")
        let text: String, buttons: [Button]
        switch notice {
        case .question:
            (text, buttons) = ("Delivered. That session has a question open for you; it reads this right after you answer.", [.showSession, .dismiss])
        case .noConnection:
            text = "Could not reach it: the session is open but has no live connection to PullPing (the plugin is not loaded there, or its listener stopped). "
                + "It was not resumed, because a second copy of an open conversation damages it. The event waits and is delivered when the session connects or closes."
            buttons = [.retry, .showSession, .copyResumeCommand, .anotherSession]
        case .notResumed:
            (text, buttons) = ("Could not reach it and could not resume it: \(reason(r.failure)).", [.retry, .resumeSession, .copyResumeCommand, .anotherSession])
        case .notPickedUp:
            (text, buttons) = ("Delivered, but the session has not read it. It may be at a usage limit or stopped on an error.", [.retry, .showSession, .anotherSession])
        case .gaveUp:
            (text, buttons) = ("Not delivered in \(r.hoursWords). PullPing stopped trying.", [.resumeSession, .copyResumeCommand, .anotherSession, .dismiss])
        }
        return NoticeText(title: "\(r.repo) \(PRRef.kindWord(r.url))#\(r.number): \(what(r.label, r.actor))", session: session, text: text,
                          buttons: buttons.filter { canShow || $0 != .showSession })
    }

    /// Also `{lost_reason}` and what `live retry` prints.
    public static func reason(_ failure: Failure?) -> String {
        switch failure {
        case .command(let error): "the terminal command failed: \(PromptTemplate.clean(error, max: 300))"
        case .endedAtOnce(let code): "the agent ended at once (exit code \(code)): the conversation may no longer exist on this Mac, or the agent is signed out or at a limit"
        case .noSign: "the window opened but the session did not come up in 90 seconds"
        case nil: "the reason is not known"
        }
    }
}
