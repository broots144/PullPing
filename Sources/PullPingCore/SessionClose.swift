import Foundation

/// A Ghostex session PullPing opened for an automatic run and closes once its agent is done. Saved in `AutomationFile.openedSessions`.
/// Only `create-session`'s own answer makes one, so a session the user opened, or one that was there before, is never in the list.
public struct OpenedSession: Codable, Sendable, Equatable {
    /// Ghostex's reference of the session, not the agent session's id: the user may open the same conversation again.
    public var ref: String
    public var automationID: UUID
    public var prID: String
    public var at: Date
    /// It only asks the linked session (`HandOff`) and its rule says nothing about closing: closed unless it took the round over.
    public var handOff: Bool
    /// The user was told that it waits on them, or that its agent stopped.
    public var noticed = false
    /// Since when its window has no agent.
    public var noAgentSince: Date?
    public init(ref: String, automationID: UUID, prID: String, at: Date, handOff: Bool) {
        (self.ref, self.automationID, self.prID, self.at, self.handOff) = (ref, automationID, prID, at, handOff)
    }
}

/// Whether a session PullPing opened may be closed: only when its agent is done and nothing of the user's is in it. What can't be
/// read counts as a reason to leave it open. Closing keeps the conversation: it can be resumed.
public enum SessionClose {
    /// How long the agent must have been idle.
    public static let idle: TimeInterval = 10 * 60
    /// How long a window without an agent is only a restart (a switch to another account).
    static let restart: TimeInterval = 2 * 60
    /// A session still open after this is left alone.
    public static let maxAge: TimeInterval = 7 * 86_400

    public enum Verdict: Equatable, Sendable {
        /// Not listed any more: closed by its agent or the user.
        case gone
        case wait(String)
        /// Its agent waits on the user (a question, a permission).
        case asks(String)
        /// Its agent is not running and the window is still there: it failed to start or crashed.
        case stopped
        /// Never closed by PullPing from now on.
        case leave(String)
        case close
    }

    /// One session of `ghostex sessions --json --full`.
    public struct Row: Equatable, Sendable {
        public var ref: String
        public var agentSessionID: String?
        public var transcript: String?
        public var running = false
        /// nil = this Ghostex doesn't say.
        public var asks: Bool?
        /// Why it is not done, or in use, whatever its agent says; nil = nothing.
        public var busy: String?
        public var activeAt: Date?
        public init(ref: String) { self.ref = ref }
    }

    /// nil when the answer isn't a list.
    public static func rows(_ json: Data) -> [Row]? {
        let raw = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        guard let list = raw?["sessions"] as? [[String: Any]] else { return nil }
        return list.compactMap { s in
            guard let ref = s["globalRef"] as? String else { return nil }
            func text(_ key: String) -> String? { (s[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            func on(_ key: String) -> Bool { s[key] as? Bool == true }
            func count(_ key: String) -> Int { s[key] as? Int ?? 0 }
            var row = Row(ref: ref)
            (row.agentSessionID, row.transcript, row.running) = (text("agentSessionId"), text("agentSessionPath"), text("lifecycleState") == "running")
            row.asks = (s["pendingQuestionCount"] as? Int).map { $0 > 0 || on("awaitingAnswer") }
            row.activeAt = text("lastActiveAt").flatMap(date)
            row.busy = text("backgroundWorkDetectedAt") != nil ? "background work is running"
                : count("queuedPromptCount") > count("queuedPromptFailedCount") || text("delayedSendDeadlineAt") != nil
                    || on("sendWhenAgentStopsActive") || on("sendWhenAllProjectSessionsStopActive") ? "a message for it is queued"
                : on("hasComposerDraft") ? "a draft is in its chat box"
                : on("isFocused") ? "you are looking at it"
                : on("isPinned") || on("isFavorite") ? "it is pinned" : nil
            return row
        }
    }

    static func date(_ text: String) -> Date? { try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    /// What a transcript says about the time since the run started; nil = unreadable.
    public struct Since: Equatable, Sendable {
        /// Someone typed a prompt after the run's own first one (another agent's message is not typing).
        public var typed = false
        /// The agent set itself a wake-up that may still come.
        public var scheduled = false
        /// Its last message ends with a question.
        public var question = false
        public init(typed: Bool = false, scheduled: Bool = false, question: Bool = false) { (self.typed, self.scheduled, self.question) = (typed, scheduled, question) }
    }

    /// `jsonl`: Claude Code's transcript.
    public static func since(_ start: Date, jsonl: Data, now: Date) -> Since? {
        struct Line: Decodable {
            struct Origin: Decodable { var kind: String? }
            struct Message: Decodable { var content: Content? }
            enum Content: Decodable {
                case text(String), blocks([Block])
                init(from decoder: Decoder) throws {
                    let c = try decoder.singleValueContainer()
                    if let text = try? c.decode(String.self) { self = .text(text) } else { self = .blocks((try? c.decode([Block].self)) ?? []) }
                }
            }
            struct Block: Decodable { var type: String?; var text: String?; var name: String? }
            var type: String?, timestamp: String?, isMeta: Bool?, isSidechain: Bool?, origin: Origin?, message: Message?
        }
        var prompts = 0, crons = 0, wakeUp = Date.distantPast, found = Since(), read = false
        for raw in jsonl.split(separator: UInt8(ascii: "\n")) {
            guard let line = try? JSONDecoder().decode(Line.self, from: raw), let at = line.timestamp.flatMap(date), at >= start, line.isSidechain != true else { continue }
            read = true
            var blocks: [Line.Block] = [], text = ""
            switch line.message?.content {
            case .text(let t)?: text = t
            case .blocks(let b)?: (blocks, text) = (b, b.compactMap(\.text).joined(separator: "\n"))
            case nil: break
            }
            if line.type == "user", line.origin?.kind == "human", line.isMeta != true {
                prompts += 1
                // Ghostex types other agents' messages, and its own nudges, into the terminal; an account switcher continues the work.
                let start = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if prompts > 1, !text.contains("Message from another agent"), !["Ghostex: ", "[sessionhopper] "].contains(where: start.hasPrefix) { found.typed = true }
            }
            if line.type == "assistant", !text.isEmpty {
                let end = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "*_`\"')”’")))
                found.question = end.hasSuffix("?") || end.hasSuffix("？") || end.hasSuffix("؟")
            }
            for block in blocks where block.type == "tool_use" {
                switch block.name {
                case "CronCreate": crons += 1
                case "CronDelete": crons -= 1
                case "ScheduleWakeup": wakeUp = at
                default: break
                }
            }
        }
        // A wake-up is at most an hour away.
        found.scheduled = crons > 0 || now.timeIntervalSince(wakeUp) < 3600
        return read && prompts > 0 ? found : nil
    }

    /// The text in the agent's input box on a screen (`ghostex read-text --visible`): the lines from the last `❯` to the rule under
    /// it. "" = empty, nil = no such box (a dialog, a menu, another mode). A grey suggestion looks like a draft and counts as one.
    public static func inputBox(_ screen: String) -> String? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        func rule(_ line: String) -> Bool { line.hasPrefix("──────────") }
        guard let top = lines.lastIndex(where: { $0.hasPrefix("❯") }), top > 0, rule(lines[top - 1]),
              let bottom = lines[top...].firstIndex(where: rule) else { return nil }
        return ([String(lines[top].dropFirst())] + lines[(top + 1)..<bottom]).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `agents`: Claude Code's registry entries for a session id. `since` and `box` are read only when everything else allows closing.
    /// `linked`: the agent session its pull request is linked to now.
    public static func verdict(_ opened: OpenedSession, rows: [Row], agents: (String) -> [ClaudeSessions.Running], since: (Row) -> Since?,
                               box: (Row) -> String?, linked: String?, now: Date) -> Verdict {
        guard let row = rows.first(where: { $0.ref == opened.ref }), now.timeIntervalSince(opened.at) < maxAge else { return .gone }
        guard row.running else { return .wait("it is asleep") }
        guard let asks = row.asks else { return .wait("Ghostex doesn't say whether it has a question") }
        let live = row.agentSessionID.map(agents) ?? []
        guard let agent = live.first else {
            return opened.noAgentSince.map { now.timeIntervalSince($0) >= restart } == true ? .stopped : .wait(noAgent)
        }
        guard live.count == 1, rows.filter({ $0.agentSessionID == row.agentSessionID }).count == 1 else { return .wait("its conversation is open twice") }
        if asks || agent.status == "waiting" { return .asks(agent.waitingFor ?? "an answer") }
        guard agent.status == "idle", let quiet = agent.statusAt, let active = row.activeAt else { return .wait("its agent is working") }
        guard now.timeIntervalSince(max(quiet, active)) >= idle else { return .wait("its agent stopped less than \(Int(idle / 60)) minutes ago") }
        if let busy = row.busy { return .wait(busy) }
        // Claude Code gives up on a question after some minutes and goes idle: it is still the user's to answer.
        if opened.noticed { return .leave("it had asked you something") }
        if opened.handOff, linked == row.agentSessionID { return .leave("it took the round over") }
        guard let since = since(row) else { return .wait("its transcript can't be read") }
        if since.typed { return .leave("you wrote in it") }
        if since.question { return .asks("a question in its last message") }
        if since.scheduled { return .wait("its agent set itself a wake-up") }
        guard let text = box(row) else { return .wait("its input box can't be read") }
        guard text.isEmpty else { return .wait("text is in its input box") }
        return .close
    }

    public static let noAgent = "no agent runs in it"

    /// `ghostex agents close` answered that it closed the session.
    public static func closed(_ json: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any])?["status"] as? String == "closed"
    }

    /// Before the prompt of an automatic run whose rule says Close the session when done.
    public static let unattended = "PullPing: nobody is watching this session. Do not ask questions and do not wait for an answer; put anything only the user can decide in your final report, then finish."

    /// Appended to the prompt of such a run.
    public static func instruction(_ launcher: Launcher) -> String {
        launcher == .ghostex
            ? "When you have finished, write a short summary of what you did, then close this session yourself, as the task above says or else by running: `ghostex kill \"$GHOSTEX_GLOBAL_SESSION_REF\"`. That is expected and safe: PullPing opened it only for this run, and its conversation can be resumed later. Never leave closing to the user or to another agent, and never wait to be told."
            : "When you have finished, write a short summary of what you did, say that this window can be closed, and stop. Do not start other work."
    }
}
