import Foundation

/// What one transcript says about one item: did PullPing give it to its session (`sent`), did the session act on it (`worked`), was it
/// asked to (`asked`), or did it only read it or talk about it (`mention`)? Text that passed through (a file it read, command output, search results, a listing, what a prompt
/// quotes) is none of them.
struct SessionEvidence {
    enum Level: Int, Comparable {
        case mention, asked, worked, sent
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    let repo: String, number: Int
    /// Nothing written before the item existed is about it; nil when unknown.
    let created: Date?
    /// The page's address and, but for a discussion, `owner/repo#n`.
    private let names: [String]
    private let digits: String
    private let discussion: Bool, pullRequest: Bool
    /// More items than this in one text make it a listing.
    static let fewItems = 3
    /// A session whose prompts name more items than this hands work out or goes through lists: what it did on one is a `mention`,
    /// the rest says nothing, unless PullPing gave it the item. Sessions that did the work were seen with 1 to 6.
    static let manyItems = 10

    init(url: URL, repo: String, number: Int, discussion: Bool, created: Date?) {
        (self.repo, self.number, self.created, digits) = (repo, number, created, String(number))
        names = [url.absoluteString] + (discussion ? [] : ["\(repo)#\(number)"])
        (self.discussion, pullRequest) = (discussion, url.path.contains("/pull/"))
    }

    /// The best level in a transcript's bytes. Only lines that name the item are parsed. `stop`: the search is out of time.
    func level(in data: Data, agent: AgentKind, stop: () -> Bool) -> Level? {
        guard let level = highest(in: data, agent: agent, stop: stop) else { return nil }
        return level == .sent || !isAskedAboutMany(data, agent: agent) ? level : level == .worked ? .mention : nil
    }

    private func highest(in data: Data, agent: AgentKind, stop: () -> Bool) -> Level? {
        var lines = Set<Int>(), best: Level?
        lazy var sameName = isOfRepository(data)
        func look(at hit: Int) -> Bool {
            let line = data.line(around: hit)
            guard lines.insert(line.lowerBound).inserted else { return false }
            let level = autoreleasepool { () -> Level? in
                let record = data.subdata(in: line)
                if agent == .codex, opened(record, in: data) { return .worked }
                // A bare number in a folder of the repository's name: only when the transcript says whose repository that is.
                guard let level = judge(record, agent: agent, byNumber: true), level > best ?? .mention || best == nil else { return nil }
                let sure = judge(record, agent: agent, byNumber: false)
                return sure == level || !sameName ? sure : level
            }
            if let level { best = Swift.max(best ?? level, level) }
            return best == .sent || stop()
        }
        // Each pass reads the whole file: one for every way to write the item after its repository, two for its number alone
        // (`gh pr view 12`, `pull/12/head`, with the repository in the command or the folder).
        let number = Data(digits.utf8)
        guard data.includes(number, notFollowedByDigit: true) else { return nil }
        let words = pullRequest ? [repo, "gh pr ", "pull/\(digits)/"] : discussion ? [repo] : [repo, "gh issue "]
        for word in words {
            let needle = Data(word.utf8), reach = word == repo ? 14 + digits.utf8.count : 300
            var from = 0
            while let hit = data.firstOffset(of: needle, from: from) {
                if data.subdata(in: hit..<Swift.min(hit + needle.count + reach, data.count)).includes(number, notFollowedByDigit: true) {
                    if look(at: hit) { return best }
                    from = data.line(around: hit).upperBound
                } else {
                    from = hit + needle.count
                }
            }
        }
        return best
    }

    /// The transcript names `owner/repo`, and no repository of the same name but another owner (a fork) with this number.
    private func isOfRepository(_ data: Data) -> Bool {
        guard [repo, repo.lowercased()].contains(where: { data.includes(Data($0.utf8)) }) else { return false }
        let parts = repo.split(separator: "/"), owner = Data((parts.first ?? "").lowercased().utf8), name = parts.last ?? ""
        for tail in ["/\(name)#\(digits)", "/\(name)/pull/\(digits)", "/\(name)/issues/\(digits)"] {
            let needle = Data(tail.utf8)
            var from = 0
            while let hit = data.firstOffset(of: needle, from: from) {
                from = hit + needle.count
                if from < data.count, (48...57).contains(data[data.startIndex + from]) { continue }  // #12 in #123
                let before = data.subdata(in: Swift.max(0, hit - owner.count - 2)..<hit).map { (65...90).contains($0) ? $0 + 32 : $0 }
                let isWord = { (c: UInt8) in (48...57).contains(c) || (97...122).contains(c) || c == 45 || c == 95 || c == 46 }
                let lead = before.dropLast(owner.count)  // `\n` in the JSON is a line's end, not a letter
                guard before.suffix(owner.count).elementsEqual(owner), lead.last.map({ !isWord($0) || (lead.count == 2 && lead.first == 92) }) ?? true else { return false }
            }
        }
        return true
    }

    /// Codex has no record of the pull request a session opened: the output of its `gh pr create` that names this item and no other.
    private func opened(_ line: Data, in data: Data) -> Bool {
        guard line.includes(Data("function_call_output".utf8)), let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let item = record["payload"] as? [String: Any], item["type"] as? String == "function_call_output", let id = item["call_id"] as? String,
              let output = item["output"] as? String ?? (item["output"] as? [[String: Any]]).map(Self.text), names(in: output),
              Self.items(in: output, max: 2).count == 1, let call = data.firstOffset(of: Data("\"\(id)\"".utf8), from: 0) else { return false }
        let made = data.subdata(in: data.line(around: call))
        return made.includes(Data(#""function_call""#.utf8)) && ["gh pr create", "gh issue create"].contains { made.includes(Data($0.utf8)) }
    }

    private func isAskedAboutMany(_ data: Data, agent: AgentKind) -> Bool {
        var items = Set<String>(), seen = -1
        for part in ["/pull/", "/issues/", "/discussions/"] {
            let needle = Data(part.utf8)
            var from = 0
            while let hit = data.firstOffset(of: needle, from: from) {
                let line = data.line(around: hit)
                from = line.upperBound
                // The cheap look first: most of these lines are tool output.
                guard line.lowerBound != seen, data.subdata(in: line).includes(Data(#""role":"user""#.utf8)) else { continue }
                seen = line.lowerBound
                autoreleasepool {
                    guard let record = (try? JSONSerialization.jsonObject(with: data.subdata(in: line))) as? [String: Any],
                          let text = agent == .claude ? Self.claudePrompt(record) : Self.codexPrompt(record), Self.isPrompt(text) else { return }
                    items.formUnion(Self.items(in: text, max: Self.manyItems + 1))
                }
                if items.count > Self.manyItems { return true }
            }
        }
        return false
    }

    /// One transcript record.
    private func judge(_ line: Data, agent: AgentKind, byNumber: Bool) -> Level? {
        guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        if let created {
            guard let at = (record["timestamp"] as? String).flatMap(Data.date), at >= created else { return nil }
        }
        return agent == .claude ? claude(record, byNumber) : codex(record, byNumber)
    }

    private func claude(_ record: [String: Any], _ byNumber: Bool) -> Level? {
        if let text = Self.claudePrompt(record) { return prompt(text) }
        guard record["type"] as? String == "assistant", record["isSidechain"] as? Bool != true else { return nil }
        let blocks = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [], cwd = record["cwd"] as? String ?? ""
        let commands = blocks.compactMap { ($0["input"] as? [String: Any])?["command"] as? String }
        return (commands.map { runs($0, cwd: cwd, byNumber: byNumber) } + [says(Self.text(blocks))]).compactMap { $0 }.max()
    }

    /// What was typed or sent as a prompt; nil for every other record.
    private static func claudePrompt(_ record: [String: Any]) -> String? {
        if record["isMeta"] as? Bool == true || record["isCompactSummary"] as? Bool == true || record["isSidechain"] as? Bool == true { return nil }
        var content: Any?
        if record["type"] as? String == "user" {
            content = (record["message"] as? [String: Any])?["content"]
        } else if record["type"] as? String == "attachment", let attachment = record["attachment"] as? [String: Any],
                  attachment["type"] as? String == "queued_command" {  // typed while the agent was working
            content = attachment["prompt"]
        }
        if let text = content as? String { return text }
        guard let blocks = content as? [[String: Any]], !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return nil }
        return text(blocks)
    }

    private static func codexPrompt(_ record: [String: Any]) -> String? {
        guard let item = record["payload"] as? [String: Any], item["type"] as? String == "message", item["role"] as? String == "user" else { return nil }
        return text(item["content"] as? [[String: Any]] ?? [])
    }

    private func codex(_ record: [String: Any], _ byNumber: Bool) -> Level? {
        if let text = Self.codexPrompt(record) { return prompt(text) }
        guard let payload = record["payload"] as? [String: Any] else { return nil }
        let item = payload["item"] as? [String: Any] ?? payload
        switch item["type"] as? String {
        case "message":
            return item["role"] as? String == "assistant" ? says(Self.text(item["content"] as? [[String: Any]] ?? [])) : nil
        case "function_call":
            guard let raw = item["arguments"] as? String, let args = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return nil }
            return command(args["cmd"] ?? args["command"], cwd: args["workdir"] as? String ?? "", byNumber)
        case "local_shell_call":
            let action = item["action"] as? [String: Any]
            return command(action?["command"], cwd: action?["working_directory"] as? String ?? "", byNumber)
        case "CommandExecution": return command(item["command"], cwd: item["cwd"] as? String ?? "", byNumber)
        default: return nil
        }
    }

    /// A line, or an argument list whose last word is the script of `bash -lc`.
    private func command(_ value: Any?, cwd: String, _ byNumber: Bool) -> Level? {
        let words = value as? [String] ?? []
        let line = value as? String ?? (words.count == 3 && words[1].hasPrefix("-") && words[1].hasSuffix("c") ? words[2] : words.joined(separator: " "))
        return runs(line, cwd: cwd, byNumber: byNumber)
    }

    private static func text(_ blocks: [[String: Any]]) -> String { blocks.compactMap { $0["text"] as? String }.joined(separator: "\n") }

    // MARK: Prompts

    /// PullPing's prompt and the user's. PullPing's names its item in the first line (a stack's: the lines under it), what follows
    /// quotes GitHub.
    private func prompt(_ raw: String) -> Level? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<task-notification") {  // a live event of PullPing's plugin comes as one
            return text.split(separator: "\n").contains { $0.contains("PullPing") && names(in: String($0)) } ? .sent : nil
        }
        guard Self.isPrompt(text) else { return nil }
        if text.hasPrefix("PullPing (stack)") { return text.split(separator: "\n").contains { $0.hasPrefix("- ") && names(in: String($0)) } ? .sent : nil }
        if text.hasPrefix("PullPing") { return names(in: String(text.prefix { $0 != "\n" })) ? .sent : nil }
        guard names(in: text) else { return nil }
        return Self.items(in: text, max: Self.fewItems + 1).count <= Self.fewItems ? .asked : .mention
    }

    /// Not a prompt: what a tool or another session put in the user's place, Codex's own preamble.
    private static func isPrompt(_ text: String) -> Bool {
        let start = text.drop(while: \.isWhitespace)
        return !["<task-notification", "<cross-session-message", "<local-command", "<bash-", "<system-reminder", "<environment_context", "<user_instructions",
                 "# AGENTS.md"].contains(where: start.hasPrefix)
    }

    /// The agent's own words.
    private func says(_ text: String) -> Level? { names(in: text) && Self.items(in: text, max: Self.fewItems + 1).count <= Self.fewItems ? .mention : nil }

    private func names(in text: String) -> Bool {
        let data = Data(text.utf8)
        return names.contains { data.includes(Data($0.utf8), notFollowedByDigit: true) }
    }

    /// The different items a text names, at most `max`.
    private static func items(in text: String, max: Int) -> Set<String> {
        var found = Set<String>()
        for match in text.matches(of: #/([\w.-]+/[\w.-]+)(?:/(?:pull|issues|discussions)/|#)(\d+)/#) {
            found.insert("\(match.1)#\(match.2)")
            if found.count >= max { break }
        }
        return found
    }

    // MARK: Commands

    /// `gh`, `pullping` or `git` run on the item: by its address, or by its number with the repository in the command or the folder.
    /// Only reading it (`gh pr view`, a GET of `gh api`) is a mention. Looking for it is nothing (`gh pr list`, `gh search`,
    /// `pullping activity`, `pullping session find`), and neither is writing it down (a here-document, a quoted text) or tidying
    /// PullPing's lists (`pullping dismiss`, `pullping pr mute`). `byNumber`: the folder's name may stand for the repository.
    func runs(_ command: String, cwd: String, byNumber: Bool = true) -> Level? {
        var text = command.replacingOccurrences(of: #"<<-?\s*['"\\]?(\w+)['"]?[^\n]*\n[\s\S]*?\n\s*\1(?=\s|$)"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\\n", with: " ")
        text = text.replacingOccurrences(of: #""(?:[^"\\]|\\.)*\s(?:[^"\\]|\\.)*"|'[^']*\s[^']*'"#, with: " ", options: .regularExpression)
        text.removeAll { $0 == "\"" || $0 == "'" }
        let name = String(repo.split(separator: "/").last ?? "")
        var folder = cwd
        func isIn(_ path: String) -> Bool { byNumber && path.split(separator: "/").contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        return text.split(whereSeparator: { ";&|()`\n".contains($0) }).compactMap { segment -> Level? in
            let words = segment.split(whereSeparator: \.isWhitespace).map(String.init)
            if let at = words.firstIndex(of: "cd"), words[..<at].allSatisfy(Self.lead.contains) {
                if at + 1 < words.count { folder = Self.path(words[at + 1], from: folder) }
                return nil
            }
            guard let at = words.firstIndex(where: { ["gh", "pullping", "git"].contains(($0 as NSString).lastPathComponent) }),
                  words[..<at].enumerated().allSatisfy({ i, word in Self.lead.contains(word) || word.contains("=") || (i > 0 && words[i - 1] == "-u") }) else { return nil }
            var args = Array(words[(at + 1)...])
            switch (words[at] as NSString).lastPathComponent {
            case "gh":
                if let other = words[..<at].last(where: { $0.hasPrefix("GH_REPO=") }) { args += ["-R", String(other.dropFirst(8))] }  // its own -R comes first
                return gh(args, inFolder: isIn(folder))
            case "git":
                let there = args.firstIndex(of: "-C").flatMap { $0 + 1 < args.count ? Self.path(args[$0 + 1], from: folder) : nil } ?? folder
                return isIn(there) && !discussion && args.contains { Self.holds($0, "pull/\(digits)/") } ? .worked : nil
            default: return !["activity", "session", "pr", "dismiss", "undismiss"].contains(args.first ?? "") && args.contains(where: isAddress) ? .worked : nil
            }
        }.max()
    }

    /// Where `cd` or `git -C` leads from `folder`.
    private static func path(_ target: String, from folder: String) -> String {
        guard !target.hasPrefix("/"), !target.hasPrefix("~") else { return target }
        return target.split(separator: "/").reduce(into: folder.split(separator: "/")) { path, part in
            if part == ".." { _ = path.popLast() } else if part != "." { path.append(part) }
        }.joined(separator: "/")
    }

    private static let lead: Set<String> = ["env", "-u", "command", "exec", "time", "nice", "sudo", "then", "do", "else", "if", "while", "until", "!", "{", "$"]

    private func gh(_ args: [String], inFolder: Bool) -> Level? {
        if args.first == "api" {
            guard !discussion, args.contains(where: { Self.holds($0, "\(repo)/pulls/\(digits)") || Self.holds($0, "\(repo)/issues/\(digits)") }) else { return nil }
            let method = args.firstIndex { $0 == "-X" || $0 == "--method" }.flatMap { $0 + 1 < args.count ? args[$0 + 1].uppercased() : nil }
            let sends = method.map { $0 != "GET" } ?? args.contains { ["-f", "-F", "--field", "--raw-field", "--input"].contains($0) }
            return sends ? .worked : .mention
        }
        guard ["pr", "issue"].contains(args.first ?? ""), args.count > 2, !["list", "status", "create"].contains(args[1]), names(args, inFolder: inFolder) else { return nil }
        return ["view", "diff", "checks"].contains(args[1]) ? .mention : .worked
    }

    private func names(_ args: [String], inFolder: Bool) -> Bool {
        if args.contains(where: isAddress) { return true }
        guard !discussion, args.indices.dropFirst(2).contains(where: { [digits, "#" + digits].contains(args[$0]) && !["-L", "--limit"].contains(args[$0 - 1]) }) else { return false }
        for (i, word) in args.enumerated() where word == "-R" || word == "--repo" || word.hasPrefix("--repo=") {
            let value = word.hasPrefix("--repo=") ? String(word.dropFirst(7)) : i + 1 < args.count ? args[i + 1] : ""
            return value.lowercased() == repo.lowercased() || value.lowercased().hasSuffix("/" + repo.lowercased())
        }
        return inFolder
    }

    private func isAddress(_ word: String) -> Bool { names.contains { Self.holds(word, $0) } }

    private static func holds(_ word: String, _ part: String) -> Bool { Data(word.utf8).includes(Data(part.utf8), notFollowedByDigit: true) }
}

extension Data {
    /// The line (no newline) that holds `offset`.
    func line(around offset: Int) -> Range<Int> {
        withUnsafeBytes { hay in
            guard let base = hay.baseAddress else { return 0..<0 }
            var start = offset
            while start > 0, hay[start - 1] != 10 { start -= 1 }
            let end = memchr(base + offset, 10, hay.count - offset).map { base.distance(to: UnsafeRawPointer($0)) } ?? hay.count
            return start..<end
        }
    }

    static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}
