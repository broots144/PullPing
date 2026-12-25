import Foundation

/// One running agent process, `agents/<pid>.json` in the live folder. `conversation` is the session id it holds now.
public struct LiveAgent: Codable, Sendable, Equatable {
    public var agent: String
    public var pid: Int32
    /// The process start time (seconds since 1970): a reused pid has another one.
    public var started: Double
    public var conversation: String
    public var name: String
    public var cwd: String
    public var configDir: String?
    public var transcript: String?
    public var asking: Bool
    public var pluginVersion: String?
    public var updatedAt: Date

    public init(agent: String, pid: Int32, started: Double, conversation: String, name: String = "", cwd: String, configDir: String? = nil,
                transcript: String? = nil, asking: Bool = false, pluginVersion: String? = nil, updatedAt: Date) {
        (self.agent, self.pid, self.started, self.conversation, self.name, self.cwd) = (agent, pid, started, conversation, name, cwd)
        (self.configDir, self.transcript, self.asking, self.pluginVersion, self.updatedAt) = (configDir, transcript, asking, pluginVersion, updatedAt)
    }
}

/// One event for one conversation, `inbox/<pid>/<id>.json`. `line` is all the listener prints; `prompt` is what `pullping live show` prints.
public struct LiveEvent: Codable, Sendable, Equatable {
    public var id: String
    public var conversation: String
    public var pr: String
    public var line: String
    /// "" for a line that needs no instructions (the heads-up): it counts as read when it is delivered.
    public var prompt: String
    public var createdAt: Date
    public var again: Bool

    public init(id: String, conversation: String, pr: String, line: String, prompt: String, createdAt: Date, again: Bool = false) {
        (self.id, self.conversation, self.pr, self.line, self.prompt, self.createdAt, self.again) = (id, conversation, pr, line, prompt, createdAt, again)
    }
}

/// `taken/<id>.json`: the event plus who delivered it (`by`: "listener", "stop" or "ask"), when and to which agent process.
/// `event.again`: its one repeat is used up.
public struct TakenEvent: Codable, Sendable, Equatable {
    public var event: LiveEvent
    public var by: String
    public var at: Date
    public var agentPid: Int32
    public var agentStarted: Double

    init(event: LiveEvent, by: String, at: Date, agent: LiveAgent) {
        (self.event, self.by, self.at, self.agentPid, self.agentStarted) = (event, by, at, agent.pid, agent.started)
    }

    private enum CodingKeys: String, CodingKey { case by, at, agentPid, agentStarted }

    /// A file moved but not completed yet (or never: a crash) has only the event.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        event = try LiveEvent(from: decoder)
        by = try c.decodeIfPresent(String.self, forKey: .by) ?? ""
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? event.createdAt
        agentPid = try c.decodeIfPresent(Int32.self, forKey: .agentPid) ?? 0
        agentStarted = try c.decodeIfPresent(Double.self, forKey: .agentStarted) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        try event.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(by, forKey: .by)
        try c.encode(at, forKey: .at)
        try c.encode(agentPid, forKey: .agentPid)
        try c.encode(agentStarted, forKey: .agentStarted)
    }
}

public enum EventState: Sendable, Equatable {
    case inbox, taken(by: String, at: Date), read, withdrawn, unknown
}

/// A running process, from the kernel. A zombie counts as gone.
public struct LiveProcess: Codable, Sendable, Equatable {
    public var pid: Int32
    public var started: Double
    var parent: Int32 = 0
    /// The program's path, or its bare name when the path is not available.
    var path = ""

    private enum CodingKeys: String, CodingKey { case pid, started }  // the lock file

    public init?(_ pid: Int32) {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        (self.pid, parent, started) = (pid, info.kp_eproc.e_ppid, Double(start.tv_sec) + Double(start.tv_usec) / 1e6)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        path = length > 0 ? String(decoding: buffer.prefix(length), as: UTF8.self)
            : withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The process with this pid is still the one that started then (float noise aside).
    static func isAlive(_ pid: Int32, started: Double) -> Bool { LiveProcess(pid).map { abs($0.started - started) < 0.001 } ?? false }
    public var isAlive: Bool { Self.isAlive(pid, started: started) }

    /// The arguments it was started with, without its environment. A command that only quotes a session id does not have it as one.
    static func arguments(_ pid: Int32) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        // argc, the program's path, zeros, then argc arguments; the environment after them does not count.
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        let parts = buffer[4..<size].drop { $0 != 0 }.drop { $0 == 0 }.split(separator: 0, maxSplits: max(count, 1), omittingEmptySubsequences: false)
        return parts.prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }

    static func all() -> [Int32] {
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride)))
        return pids.prefix(max(0, count)).filter { $0 > 1 && $0 != getpid() }
    }

    /// Shells and the small programs that run another one: never the agent itself.
    var isShell: Bool {
        let name = path.split(separator: "/").last.map { $0.hasPrefix("-") ? String($0.dropFirst()) : String($0) } ?? ""
        return ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh", "nu", "env", "timeout", "gtimeout", "nohup", "nice"].contains(name)
    }

    /// This process's parents, nearest first.
    static func parents(_ limit: Int) -> [LiveProcess] {
        var found: [LiveProcess] = [], pid = getppid()
        while found.count < limit, pid > 1, let one = LiveProcess(pid) { found.append(one); pid = one.parent }
        return found
    }

    /// The agent that runs this command: the nearest parent that is not a shell. Never "the first registered one": an agent
    /// started inside another agent's shell would write over the outer one's file.
    static func agent() -> LiveProcess? { parents(6).first { !$0.isShell } }
}

/// The live folder: which agent processes run, and the events that wait for them. Files only, no server.
public enum Live {
    public struct AlreadyDelivered: Error {}
    static let maxAge: TimeInterval = 7 * 86_400

    /// `$PULLPING_LIVE_DIR`, else `live` beside `$PULLPING_AUTOMATIONS`, else `~/Library/Application Support/PullPing/live`.
    public static func directory(env: [String: String]) -> URL {
        if let path = env["PULLPING_LIVE_DIR"], !path.isEmpty { return URL(fileURLWithPath: path) }
        let file = env["PULLPING_AUTOMATIONS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? StateStore.defaultURL
        return file.deletingLastPathComponent().appendingPathComponent("live")
    }

    // MARK: agents

    /// Live processes only, oldest first; removes the files of dead ones.
    public static func agents(in dir: URL) -> [LiveAgent] {
        pids(dir.appendingPathComponent("agents"), suffix: ".json").compactMap { pid in
            let file = registry(pid, in: dir)
            guard let agent = read(LiveAgent.self, file), agent.pid == pid else { return nil }
            if LiveProcess.isAlive(pid, started: agent.started) { return agent }
            unlink(file.path)
            return nil
        }.sorted { $0.started < $1.started }
    }

    /// The oldest live process that holds this conversation.
    public static func agent(holding conversation: String, in dir: URL) -> LiveAgent? { agents(in: dir).first { $0.conversation == conversation } }

    /// The listener named in `agents/<pid>.lock` is alive.
    public static func connected(_ agent: LiveAgent, in dir: URL) -> Bool { read(LiveProcess.self, lock(agent.pid, in: dir))?.isAlive ?? false }

    /// A session registered or ended here in the last 7 days: the plugin (or a listener) is in use.
    public static func seen(in dir: URL, now: Date) -> Bool {
        changed(dir.appendingPathComponent("agents")).map { now.timeIntervalSince($0) < maxAge } ?? false
    }

    /// What is registered for this process now; nil when nothing is, or when the file is of an earlier process with this pid.
    static func registered(_ pid: Int32, in dir: URL) -> LiveAgent? {
        read(LiveAgent.self, registry(pid, in: dir)).flatMap { $0.pid == pid && LiveProcess.isAlive(pid, started: $0.started) ? $0 : nil }
    }

    static func register(_ agent: LiveAgent, in dir: URL) throws { try write(encoder.encode(agent), to: registry(agent.pid, in: dir)) }

    // MARK: events

    public static func isValidID(_ id: String) -> Bool { id.wholeMatch(of: #/pp-[0-9a-f]{12}(-[0-9])?/#) != nil }

    /// Throws `AlreadyDelivered` when this id was delivered already (`ringAgain` is the one way to repeat it).
    public static func push(_ event: LiveEvent, to agent: LiveAgent, in dir: URL) throws {
        guard isValidID(event.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        guard !exists(takenFile(event.id, in: dir)), !exists(readMark(event.id, in: dir)) else { throw AlreadyDelivered() }
        try write(encoder.encode(event), to: inboxFile(event.id, agent.pid, in: dir))
    }

    /// An event rung again is `inbox` until it is taken again.
    public static func state(of id: String, agentPid: Int32, in dir: URL) -> EventState {
        guard isValidID(id) else { return .unknown }
        if exists(readMark(id, in: dir)) { return .read }
        if exists(inboxFile(id, agentPid, in: dir)) { return .inbox }  // before `taken`: files move that way
        if let taken = taken(id, in: dir) { return .taken(by: taken.by, at: taken.at) }
        return exists(withdrawnFile(id, in: dir)) ? .withdrawn : .unknown
    }

    /// false: it was delivered in the meantime.
    public static func withdraw(_ id: String, agentPid: Int32, in dir: URL) -> Bool {
        let to = withdrawnFile(id, in: dir)
        guard isValidID(id), (try? makeFolder(of: to)) != nil else { return false }
        return rename(inboxFile(id, agentPid, in: dir).path, to.path) == 0
    }

    /// Another session handles it now: a late `live show` in the one that was told says so instead of the instructions.
    static func retire(_ id: String, in dir: URL) {
        let to = withdrawnFile(id, in: dir)
        guard isValidID(id), !exists(readMark(id, in: dir)), (try? makeFolder(of: to)) != nil else { return }
        rename(takenFile(id, in: dir).path, to.path)
    }

    static func isRetired(_ id: String, in dir: URL) -> Bool { isValidID(id) && !exists(takenFile(id, in: dir)) && exists(withdrawnFile(id, in: dir)) }

    /// A delivered event with its receipt.
    public static func taken(_ id: String, in dir: URL) -> TakenEvent? { isValidID(id) ? read(TakenEvent.self, takenFile(id, in: dir)) : nil }

    /// Puts a delivered, unread event into its agent's inbox once more. false: repeated before, read, or the agent is gone or
    /// holds another conversation now.
    public static func ringAgain(_ id: String, in dir: URL) -> Bool {
        guard let last = taken(id, in: dir), let agent = registered(last.agentPid, in: dir), last.went(to: agent),
              let event = claimRepeat(id, in: dir)?.event else { return false }
        return (try? write(encoder.encode(event), to: inboxFile(id, agent.pid, in: dir))) != nil
    }

    /// Events nobody can deliver any more: their agent process is gone, or it holds another conversation (or none) now.
    public static func undelivered(in dir: URL) -> [(agentPid: Int32, event: LiveEvent)] {
        pids(dir.appendingPathComponent("inbox")).flatMap { pid in
            let holds = registered(pid, in: dir)?.conversation
            return inbox(of: pid, in: dir).filter { $0.conversation != holds }.map { (pid, $0) }
        }
    }

    /// Files of dead agents and every event entry older than 7 days. Undelivered events of a dead agent stay for the app.
    public static func sweep(now: Date, in dir: URL) {
        _ = agents(in: dir)
        let agents = dir.appendingPathComponent("agents"), inbox = dir.appendingPathComponent("inbox")
        for suffix in [".json", ".lock"] {
            for pid in pids(agents, suffix: suffix) where LiveProcess(pid) == nil { unlink(agents.appendingPathComponent("\(pid)\(suffix)").path) }
        }
        let boxes = pids(inbox)
        for folder in ["taken", "read", "withdrawn"].map(dir.appendingPathComponent) + boxes.map({ inbox.appendingPathComponent("\($0)") }) {
            for name in names(folder) {
                let file = folder.appendingPathComponent(name)
                if let changed = changed(file), now.timeIntervalSince(changed) > maxAge { unlink(file.path) }
            }
        }
        for pid in boxes where LiveProcess(pid) == nil { rmdir(inbox.appendingPathComponent("\(pid)").path) }  // fails while it holds an event
    }

    /// Oldest first; events written in the same instant in the order they were written.
    static func inbox(of pid: Int32, in dir: URL) -> [LiveEvent] {
        events(in: dir.appendingPathComponent("inbox/\(pid)"), as: LiveEvent.self) { $0.id }.map { ($0, $0.createdAt) }.inOrder()
    }

    /// One reader wins the move. nil: another one did, or this id was delivered before.
    static func take(_ event: LiveEvent, by: String, for agent: LiveAgent, now: Date, in dir: URL) -> TakenEvent? {
        let from = inboxFile(event.id, agent.pid, in: dir).path, to = takenFile(event.id, in: dir)
        guard (try? makeFolder(of: to)) != nil else { return nil }
        guard renamex_np(from, to.path, event.again ? 0 : UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { unlink(from) }
            return nil
        }
        let taken = TakenEvent(event: event, by: by, at: now, agent: agent)
        try? write(encoder.encode(taken), to: to)
        return taken
    }

    /// Nobody saw it: back to the inbox, for another way to deliver it.
    static func putBack(_ taken: TakenEvent, in dir: URL) {
        _ = renamex_np(takenFile(taken.event.id, in: dir).path, inboxFile(taken.event.id, taken.agentPid, in: dir).path, UInt32(RENAME_EXCL))
    }

    /// When its agent fetched it.
    static func readAt(_ id: String, in dir: URL) -> Date? { isValidID(id) ? changed(readMark(id, in: dir)) : nil }

    static func markRead(_ id: String, in dir: URL) throws { try write(Data(), to: readMark(id, in: dir)) }

    /// Delivered to this agent, never read and never repeated, oldest first.
    static func unread(of agent: LiveAgent, in dir: URL) -> [TakenEvent] {
        let read = Set(names(dir.appendingPathComponent("read")))
        return events(in: dir.appendingPathComponent("taken"), as: TakenEvent.self, except: read) { $0.event.id }
            .filter { !$0.event.again && $0.went(to: agent) }.map { ($0, $0.at) }.inOrder()
    }

    /// Uses up an event's one repeat: only one caller, in any process, gets it.
    static func claimRepeat(_ id: String, in dir: URL) -> TakenEvent? {
        let fd = open(dir.appendingPathComponent("taken").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        flock(fd, LOCK_EX)
        guard var taken = taken(id, in: dir), !taken.event.again, !exists(readMark(id, in: dir)) else { return nil }
        taken.event.again = true
        return (try? write(encoder.encode(taken), to: takenFile(id, in: dir))) == nil ? nil : taken
    }

    // MARK: files

    static func registry(_ pid: Int32, in dir: URL) -> URL { dir.appendingPathComponent("agents/\(pid).json") }
    static func lock(_ pid: Int32, in dir: URL) -> URL { dir.appendingPathComponent("agents/\(pid).lock") }
    static func inboxFile(_ id: String, _ pid: Int32, in dir: URL) -> URL { dir.appendingPathComponent("inbox/\(pid)/\(id).json") }
    static func takenFile(_ id: String, in dir: URL) -> URL { dir.appendingPathComponent("taken/\(id).json") }
    static func withdrawnFile(_ id: String, in dir: URL) -> URL { dir.appendingPathComponent("withdrawn/\(id).json") }
    static func readMark(_ id: String, in dir: URL) -> URL { dir.appendingPathComponent("read/\(id)") }

    // Not the app's ISO dates: those drop the fraction of a second that keeps events in order.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    static func makeFolder(of file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Whole files only: a temporary file (0600), then a rename.
    static func write(_ data: Data, to file: URL) throws {
        try makeFolder(of: file)
        let temp = file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)").path
        guard FileManager.default.createFile(atPath: temp, contents: data, attributes: [.posixPermissions: 0o600]), rename(temp, file.path) == 0 else {
            unlink(temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        FileManager.default.contents(atPath: file.path).flatMap { try? decoder.decode(type, from: $0) }
    }

    private static func exists(_ file: URL) -> Bool { access(file.path, F_OK) == 0 }
    private static func names(_ folder: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
    private static func pids(_ folder: URL, suffix: String = "") -> [Int32] {
        names(folder).compactMap { $0.hasSuffix(suffix) ? Int32($0.dropLast(suffix.count)) : nil }
    }

    private static func changed(_ file: URL) -> Date? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    /// The readable `<id>.json` files of a folder in the order they were written; anything else in it is ignored.
    private static func events<T: Decodable>(in folder: URL, as type: T.Type, except: Set<String> = [], id: (T) -> String) -> [T] {
        names(folder).compactMap { name -> (T, Date)? in
            let stem = String(name.dropLast(5)), file = folder.appendingPathComponent(name)
            guard name.hasSuffix(".json"), isValidID(stem), !except.contains(stem), let one = read(type, file), id(one) == stem else { return nil }
            return (one, changed(file) ?? .distantPast)
        }.inOrder()
    }
}

private extension Array {
    /// By date; equal dates keep their order.
    func inOrder<T>() -> [T] where Element == (T, Date) {
        enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }
}

extension TakenEvent {
    /// Delivered to this process, which still holds the conversation.
    func went(to agent: LiveAgent) -> Bool {
        agentPid == agent.pid && abs(agentStarted - agent.started) < 0.001 && event.conversation == agent.conversation
    }
}
