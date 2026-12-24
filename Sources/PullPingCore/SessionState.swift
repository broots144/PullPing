import Foundation

/// Why an automatic run has not started in its linked session yet (`WaitingRun.why`).
public enum WaitReason: String, Sendable, CaseIterable {
    case working, turn, cooldown, stack, unknown

    public var words: String {
        switch self {
        case .working: "its linked session is working"
        case .turn: "another run is going to its session first"
        case .cooldown: "it ran on this pull request a few minutes ago"
        case .stack: "waiting for the pushes to its stack to go quiet"
        case .unknown: "Ghostex did not say whether its session is free"
        }
    }
}

/// An open session that a new one can message: what the agent's own messaging finds it by.
public struct Peer: Sendable, Equatable {
    public var name: String?
    public var socket: String?
    public init(name: String? = nil, socket: String? = nil) { (self.name, self.socket) = (name, socket) }
}

/// An agent session an automatic run would resume.
public enum SessionState: Sendable, Equatable {
    /// Not open anywhere: resume it in a new terminal.
    case closed
    /// Open and not working: never resumed and never typed into. A new session asks it to take the run, or takes it over.
    case open(Peer)
    case busy(WaitReason)

    /// `listed`: what Ghostex says per session id (`GhostexSessions.activity`), nil when it gave no answer. `running`: Claude Code's
    /// own registry entries for this id, which also see a session open outside Ghostex.
    public static func of(_ id: String, listed: [String: Bool?]?, running: [ClaudeSessions.Running]) -> SessionState {
        guard let listed else { return .busy(running.contains { $0.busy } ? .working : .unknown) }
        let row = listed[id]
        if running.contains(where: \.busy) || row == .some(.some(true)) { return .busy(.working) }
        if let row, row == nil, running.isEmpty { return .busy(.unknown) }  // listed, and nothing says it is idle
        guard row != nil || !running.isEmpty else { return .closed }
        let peer = running.first { $0.socket != nil } ?? running.first
        return .open(Peer(name: peer?.name, socket: peer?.socket))
    }
}

extension GhostexSessions {
    public static let details = ["sessions", "--json", "--full"]

    /// Per agent session id in `sessions --json --full`: true working, false idle, nil not said (an older Ghostex). Several copies
    /// of one session count as working if any is. nil when the answer isn't a list.
    public static func activity(_ json: Data) -> [String: Bool?]? {
        let raw = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        guard let rows = raw?["sessions"] as? [[String: Any]] else { return nil }
        var found: [String: Bool?] = [:]
        for row in rows {
            guard let id = row["agentSessionId"] as? String else { continue }
            let activity = row["activity"] as? String
            let working: Bool? = activity == "working" || (row["programStatus"] as? [String: Any])?["state"] as? String == "working" ? true
                : activity == "idle" || activity == "attention" ? false : nil
            if let old = found[id], old == true || (old == nil && working != true) { continue }
            found.updateValue(working, forKey: id)
        }
        return found
    }
}
