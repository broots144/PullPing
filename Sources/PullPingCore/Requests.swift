import Foundation
import os

/// A change to tracked state from `pullping pr|repos`, or Open at Login (`pullping settings`), which macOS takes only from the app itself. The app owns state.json in memory and rewrites it whole, so the CLI
/// never writes it: it queues one file per request in `requests/`, which the running app applies on its clock and deletes
/// (at the next launch when it is not running).
public struct StateRequest: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable { case mute, unmute, snooze, dismiss, undismiss, read, muteRepo, unmuteRepo, openAtLogin

        public init(from decoder: Decoder) throws {
            let word = try decoder.singleValueContainer().decode(String.self)
            // Queued by 0.15.1 or older, where Dismiss was Hide.
            guard let action = Action(rawValue: ["hide": "dismiss", "unhide": "undismiss"][word] ?? word) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown action \(word)"))
            }
            self = action
        }
    }
    /// `pullping pr snooze` choices, as the pop-up's Snooze menu.
    public static let snoozeWords = ["15m", "1h", "3h", "tomorrow"]
    private static let log = Logger(subsystem: "com.padina.pullping", category: "requests")

    public var action: Action
    /// `owner/name#n` for an item, `owner/name` for a repository, `on` or `off` for `openAtLogin`.
    public var target: String
    /// `snooze`: one of `snoozeWords`.
    public var snooze: String?
    public var at: Date
    public var by = ""

    public init(action: Action, target: String, snooze: String? = nil, at: Date, by: String = "") {
        self.action = action; self.target = target; self.snooze = snooze; self.at = at; self.by = by
    }

    /// `PULLPING_REQUESTS=<dir>` points the app and the CLI elsewhere (tests).
    public static func directory(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = env["PULLPING_REQUESTS"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return StateStore.defaultURL.deletingLastPathComponent().appendingPathComponent("requests")
    }

    /// The tracked items an item request names (every account's copy); none for a repository request.
    public func ids(in state: TrackedState) -> Set<String> {
        guard let ref = AutomationCLI.parseRef(target) else { return [] }
        return Set(state.prs.values.filter { ref.matches($0) }.map(\.id))
    }

    /// Writes `<microseconds>-<uuid>.json` (0600) into `dir`: the name keeps the order (`at` has whole seconds only).
    @discardableResult
    public func enqueue(in dir: URL) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(UInt64(Date().timeIntervalSince1970 * 1_000_000))-\(UUID().uuidString).json")
        try StateStore.encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    /// Queued requests, in the order they were queued. A file that doesn't decode is deleted.
    public static func pending(in dir: URL) -> [(url: URL, request: StateRequest)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { url -> (URL, StateRequest)? in
            guard let r = (try? Data(contentsOf: url)).flatMap({ try? StateStore.decoder.decode(StateRequest.self, from: $0) }) else {
                log.error("unreadable request \(url.lastPathComponent, privacy: .public) deleted")
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            return (url, r)
        }.sorted { $0.0.lastPathComponent < $1.0.lastPathComponent }
    }
}
