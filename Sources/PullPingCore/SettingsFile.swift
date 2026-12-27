import Foundation

extension Setting {
    /// Writes a checked value when it differs, so an equal one leaves provenance alone.
    func put(_ value: Any, _ state: inout ConfigState, _ context: SettingContext) {
        if !type.same(read(state), value) { write(&state, value, context) }
    }

    func reset(_ state: inout ConfigState, _ context: SettingContext) { put(defaultValue, &state, context) }
}

extension ConfigState {
    /// The app reads its settings leniently (an unknown value becomes a default): whatever it would not keep as given is refused.
    /// `old`: what was stored before this change.
    mutating func settle(from old: ConfigState) throws {
        // A level belongs to an entry of the list: it goes with it, and none is set without one.
        let watched = app["watchedIssueRepos"] as? [String] ?? [], levels = app["everythingRepos"] as? [String] ?? []
        if let stray = levels.first(where: { !watched.contains($0) && !(old.app["everythingRepos"] as? [String] ?? []).contains($0) }) {
            throw AutomationCLI.Failure(message: "everythingRepos: \(stray) is not in watchedIssueRepos (pullping repos watch \(stray) --everything does both); nothing changed")
        }
        app["everythingRepos"] = levels.filter(watched.contains)
        guard let decoded = (try? JSONSerialization.data(withJSONObject: app)).flatMap({ try? JSONDecoder().decode(AppSettings.self, from: $0) }) else {
            throw AutomationCLI.Failure(message: "PullPing can't read that value; nothing changed")
        }
        let kept = decoded.jsonObject
        if let key = Set(kept.keys).union(app.keys).sorted().first(where: { !sameJSON(kept[$0], app[$0]) }) {
            throw AutomationCLI.Failure(message: "\(key): PullPing would keep \(AutomationCLI.short(kept[key] ?? NSNull())) instead; nothing changed")
        }
    }

    /// Inside `prefs.locked`; `automations.json` is written by its own store.
    func save(to prefs: Prefs) throws {
        if !sameJSON(app, prefs.settings.jsonObject) {
            let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: app))
            prefs.set(DefaultsKey.settings, try JSONEncoder().encode(decoded))
        }
        if accounts != prefs.accounts { prefs.set(DefaultsKey.accounts, try JSONEncoder().encode(accounts)) }
        // Open at Login is the app's own answer (`StateRequest`).
        for (key, on) in switches where key != DefaultsKey.openAtLogin && on != prefs.flag(key) { prefs.set(key, on) }
    }
}

/// `pullping settings export|import`: every setting, the rules, and which accounts are on. Never a token, a linked session, a
/// hook, a run or anything that says who wrote what.
struct SettingsFile {
    static let format = "pullping-settings", version = 1
    static let topKeys: Set = ["format", "version", "settings", "rules", "accounts", "leftOut"]
    /// Of an `Automation`: hooks only, provenance, and the mirrors of its target and of the default limits.
    static let notInRules: Set = ["pr", "expiresAt", "source", "by", "autoNoticeAt", "launcher", "customCommand", "defaults"]
    /// Every other stored property, a new one too.
    static let ruleKeys = Set(Mirror(reflecting: Automation(name: "", kinds: [], workingDirectory: "")).children.compactMap(\.label)
        .map { $0.hasPrefix("_") ? String($0.dropFirst()) : $0 }).subtracting(notInRules)

    var settings: [String: Any] = [:]
    var rules: [[String: Any]]?
    var accounts: [(login: String, enabled: Bool)] = []

    // MARK: Export

    /// The file's text, and a line for each setting it leaves out.
    static func export(_ state: ConfigState) -> (content: String, note: String) {
        var settings: [String: Any] = [:], leftOut: [String] = []
        for s in Setting.all {
            let value = s.read(state)
            if s.key == "ntfyTopic", value as? String != "" {
                leftOut.append("ntfyTopic: on a public ntfy server the topic is the password. Set it yourself: pullping settings set ntfyTopic <topic>")
            } else if s.key != Setting.openAtLogin || !(value is NSNull) {
                settings[s.key] = value
            }
        }
        var object: [String: Any] = ["format": format, "version": version, "settings": settings]
        object["rules"] = state.file.automations.filter { !$0.isHook }.map(rule)
        object["accounts"] = state.accounts.map { ["login": $0.login, "enabled": $0.enabled] as [String: Any] }
        if !leftOut.isEmpty { object["leftOut"] = leftOut }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return (String(decoding: data, as: UTF8.self), leftOut.map { "Left out: \($0)" }.joined(separator: "\n"))
    }

    /// An automation as the file has it, with null for what is not set: an import can clear it.
    static func rule(_ a: Automation) -> [String: Any] {
        let stored = (try? AutomationStore.encoder.encode(a)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var result = Dictionary(uniqueKeysWithValues: ruleKeys.map { ($0, stored[$0] ?? NSNull()) })
        if !a.usesLinkedSession { result["sessionID"] = NSNull() }
        result["delayMinutes"] = a.delayMinutes  // the stored file leaves a 0 out, and null is not 0
        if let n = a.maxRunsPerPR, n >= Limit.none { result["maxRunsPerPR"] = "none" }  // null = the default
        // Sets, stored in no order: always the same one here, so two exports can be compared.
        for (key, order) in [("kinds", AutomationCLI.kinds.map(\.rawValue)), ("appliesTo", AutomationTarget.allCases.map(\.rawValue))] {
            let values = (stored[key] as? [String] ?? []).sorted()
            result[key] = order.filter(values.contains) + values.filter { !order.contains($0) }
        }
        return result
    }

    // MARK: Import

    /// The shape only; `apply` checks the values.
    init(_ text: String) throws {
        func refuse(_ why: String) -> AutomationCLI.Failure { AutomationCLI.Failure(message: "\(why); nothing changed") }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { throw refuse("the file is not a JSON object") }
        guard object["format"] as? String == Self.format, let version = object["version"] as? Int else {
            throw refuse("not a settings file: it needs \"format\": \"\(Self.format)\" and \"version\": \(Self.version)")
        }
        guard version == Self.version else { throw refuse("the file has format version \(version), this PullPing reads \(Self.version)") }
        let unknown = Set(object.keys).subtracting(Self.topKeys).sorted()
        guard unknown.isEmpty else { throw refuse("unknown keys: \(unknown.joined(separator: ", "))") }
        if let value = object["settings"] {
            guard let settings = value as? [String: Any] else { throw refuse("settings must be an object") }
            self.settings = settings
        }
        if let value = object["rules"] {
            guard let rules = value as? [[String: Any]] else { throw refuse("rules must be a list of objects") }
            self.rules = rules
        }
        if let value = object["accounts"] {
            guard let list = value as? [[String: Any]] else { throw refuse("accounts must be a list of objects") }
            accounts = try list.map { entry in
                guard Set(entry.keys) == ["login", "enabled"], let login = entry["login"] as? String, let on = entry["enabled"], isJSONBool(on) else {
                    throw refuse("an account is {\"login\": \"…\", \"enabled\": true}")
                }
                return (login, on as? Bool ?? true)
            }
        }
    }

    /// All of the file on `state`, or an error with every problem in it. Returns what to tell besides the changes.
    func apply(to state: inout ConfigState, replaceRules: Bool, _ context: SettingContext) throws -> [String] {
        var settings = settings
        // A 0.15 export could not tick New pull requests: on, as after an update. An export has the rules and most settings; a part
        // written by hand means what it says.
        if rules != nil, settings.count > Setting.all.count / 2, settings["trackDiscussions"] != nil, settings["trackPullRequests"] == nil {
            func tick(_ key: String, _ isOld: (Set<String>) -> Bool) {
                if let list = settings[key] as? [String], isOld(Set(list)) { settings[key] = list + [EventKind.pullOpened.rawValue] }
            }
            tick("updateKinds") { !$0.contains(EventKind.pullOpened.rawValue) }
            tick("handler.kinds") { $0 == Set(Automation.handlerKinds3.map(\.rawValue)) }
        }
        var problems = settings.keys.filter { Setting.byKey[$0] == nil }.sorted().map(AutomationCLI.unknownSetting)
        for s in Setting.all {
            // What is set already passed its check when it was written, maybe on another Mac's folders: equal is no change.
            guard let value = settings[s.key], !s.type.same(s.read(state), value) else { continue }
            do { s.put(try s.checked(value, context), &state, context) } catch {
                problems.append(error.localizedDescription.replacingOccurrences(of: "; nothing changed", with: ""))
            }
        }
        var notes: [String] = [], ids = Set<UUID>()
        for (i, raw) in (rules ?? []).enumerated() {
            let name = (raw["name"] as? String).map { "rule \($0)" } ?? "rule \(i + 1) in the file"
            do {
                let (rule, changed) = try Self.rule(raw, in: state.file, context)
                guard ids.insert(rule.id).inserted else { throw AutomationCLI.Failure(message: "two rules with the id \(rule.id)") }
                guard changed else { continue }
                if let i = state.file.automations.firstIndex(where: { $0.id == rule.id }) { state.file.automations[i] = rule } else { state.file.automations.append(rule) }
                if rule.mode == .auto && rule.enabled && rule.actors.isEmpty {
                    notes.append("note: \(name) runs on its own for events by anyone who can comment on the repository; actors limits it")
                }
            } catch {
                let why = (error as? AutomationCLI.Usage)?.message ?? error.localizedDescription
                problems.append("\(name): \(why.hasPrefix("--") ? String(why.dropFirst(2)) : why)")
            }
        }
        guard problems.isEmpty else { throw AutomationCLI.Failure(message: (problems + ["Nothing changed."]).joined(separator: "\n")) }
        if replaceRules { state.file.automations.removeAll { !$0.isHook && !ids.contains($0.id) } }
        for (login, entries) in Dictionary(grouping: accounts, by: { $0.login.lowercased() }).sorted(by: { $0.key < $1.key }) {
            let hits = state.accounts.indices.filter { state.accounts[$0].login.lowercased() == login }
            if hits.isEmpty { notes.append("account \(entries[0].login): not signed in here, left out (Settings → Accounts)") }
            // The same login twice (two hosts or two tokens): in order.
            for (n, i) in hits.enumerated() { state.accounts[i].enabled = entries[min(n, entries.count - 1)].enabled }
        }
        return notes
    }

    /// One rule of the file over the stored one with its id (else over a new one), checked and marked like `pullping rule add|edit`:
    /// one that runs automatically from now on gets the app's notice.
    private static func rule(_ raw: [String: Any], in file: AutomationFile, _ context: SettingContext) throws -> (rule: Automation, changed: Bool) {
        func refuse(_ why: String) -> AutomationCLI.Failure { AutomationCLI.Failure(message: why) }
        let unknown = Set(raw.keys).subtracting(ruleKeys).sorted()
        guard unknown.isEmpty else { throw refuse("unknown keys: \(unknown.joined(separator: ", "))") }
        guard let id = (raw["id"] as? String).flatMap(UUID.init) else { throw refuse("needs an id (a UUID)") }
        guard ![Automation.handlerID, Automation.handlerResumeActionID, Automation.handlerMenuActionID, Automation.backgroundID].contains(id) else {
            throw refuse("the id \(id) is PullPing's own")
        }
        let old = file.automations.first { $0.id == id }
        guard old?.isHook != true else { throw refuse("the id \(id) is a hook here") }
        if old == nil, let missing = ["kinds", "name"].first(where: { raw[$0] == nil }) { throw refuse("needs \(missing)") }
        let base = rule(old ?? Automation(id: id, name: "", kinds: [], workingDirectory: Automation.defaultDirectory, createdAt: context.now))
        var wanted = base.merging(raw) { $1 }
        wanted["id"] = id.uuidString
        if (wanted["limits"] as? [String: Any])?.isEmpty == true { wanted["limits"] = NSNull() }
        if let old, sameJSON(base, wanted) { return (old, false) }
        var stored = wanted
        if wanted["maxRunsPerPR"] as? String == "none" { stored["maxRunsPerPR"] = Limit.none }
        // As text: the file's own reader keeps kinds it doesn't know, and this must refuse them.
        guard let kinds = wanted["kinds"] as? [String] else { throw refuse("kinds must be a list of text") }
        guard let decoded = try? StateStore.decoder.decode(Automation.self, from: JSONSerialization.data(withJSONObject: stored)) else { throw refuse("a value has the wrong type") }
        let kept = rule(decoded)
        if let key = ruleKeys.sorted().first(where: { !sameJSON(kept[$0], wanted[$0]) }) {
            throw refuse("\(key): PullPing would keep \(AutomationCLI.short(kept[key] ?? NSNull())) instead of \(AutomationCLI.short(wanted[key] ?? NSNull()))")
        }
        if let key = unknownValue(decoded, besides: "_kinds") { throw refuse("\(key): unknown value \(AutomationCLI.short(wanted[key] ?? NSNull()))") }
        if let target = decoded.target, !file.targets.contains(where: { $0.id == target }) { throw refuse("target \(target): no such target (targets)") }
        if let key = decoded.limits?.keys.sorted().first(where: { key in !Limit.own.contains { $0.rawValue == key && $0 != .maxRunsPerPR } }) { throw refuse("limits: no limit \(key)") }
        // `apply` decides from the stored mode whether this change makes the rule automatic.
        var a = decoded
        (a.enabled, a.mode) = (old?.enabled ?? true, old?.mode ?? .ask)
        (a.source, a.autoNoticeAt) = (old?.source ?? "", old?.autoNoticeAt)
        var values = ["name": decoded.name, "on": kinds.joined(separator: ","), "repos": decoded.repos.joined(separator: ","), "cwd": decoded.workingDirectory,
                      "applies-to": decoded.appliesTo.map(\.rawValue).sorted().joined(separator: ","), "session": decoded.sessionID ?? "", "by": context.by]
        for l in Limit.own {  // as stored: `own` would pull a number into its range
            let n = l == .maxRunsPerPR ? decoded.maxRunsPerPR : decoded.limits?[l.rawValue]
            values[l.option] = n.map { l == .maxRunsPerPR && $0 >= Limit.none ? "none" : "\($0)" } ?? "default"
        }
        try AutomationCLI.apply(values, [decoded.mode == .auto ? "auto" : "ask", decoded.enabled ? "enable" : "disable"], to: &a, hook: false, env: context.env, now: context.now)
        return (a, true)
    }

    /// The first `KeepsUnknown` property holding something this build doesn't know.
    private static func unknownValue(_ a: Automation, besides skip: String) -> String? {
        for child in Mirror(reflecting: a).children {
            guard let label = child.label, label.hasPrefix("_"), label != skip,
                  let unknown = Mirror(reflecting: child.value).children.first(where: { $0.label == "unknown" }) else { continue }
            if !Mirror(reflecting: unknown.value).children.isEmpty { return String(label.dropFirst()) }
        }
        return nil
    }

    // MARK: What changed

    /// "key: old → new", for the settings, the rules (and hooks whose target went), and the accounts.
    static func changes(_ old: ConfigState, _ new: ConfigState) -> [String] {
        var lines: [String] = []
        for s in Setting.all where !s.type.same(s.read(old), s.read(new)) {
            lines.append("\(s.key): \(AutomationCLI.short(AutomationCLI.shown(s, old))) → \(AutomationCLI.short(AutomationCLI.shown(s, new)))"
                         + (s.key == Setting.openAtLogin ? " (PullPing does it at once, or at its next launch)" : ""))
        }
        func title(_ a: Automation) -> String { "\(a.isHook ? "hook" : "rule") \(a.id.uuidString.lowercased().prefix(8)) \(a.name)" }
        for a in old.file.automations where !new.file.automations.contains(where: { $0.id == a.id }) { lines.append("\(title(a)): removed") }
        for a in new.file.automations {
            guard let was = old.file.automations.first(where: { $0.id == a.id }) else {
                let kinds = AutomationCLI.kinds.filter(a.kinds.contains).map(\.rawValue).joined(separator: ",")
                lines.append("\(title(a)): added, on \(kinds), \(a.mode.rawValue)\(a.enabled ? "" : ", off")")
                continue
            }
            let (before, after) = (rule(was), rule(a))
            for key in ruleKeys.sorted() where !sameJSON(before[key], after[key]) {
                lines.append("\(title(a)), \(key): \(AutomationCLI.short(before[key] ?? NSNull())) → \(AutomationCLI.short(after[key] ?? NSNull()))")
            }
        }
        for a in new.accounts {
            if let was = old.accounts.first(where: { $0.id == a.id }), was.enabled != a.enabled {
                lines.append("account \(a.login): \(was.enabled ? "on" : "off") → \(a.enabled ? "on" : "off")")
            }
        }
        return lines
    }
}
