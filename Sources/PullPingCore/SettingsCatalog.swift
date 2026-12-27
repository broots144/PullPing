import Foundation

/// Every setting `pullping settings` reads and writes, wherever it is stored: one list with a line of help, the default, the
/// allowed values and their check. The Settings window's own controls write the same storage. A stored property or a defaults key
/// that is neither here nor in the test's "not a setting" list fails `SettingsCatalogTests`.
struct Setting {
    let key: String
    let type: SettingType
    let help: String
    /// The stored properties behind it ("AutomationFile.enabled", "defaults.usageDataEnabled"), for the test.
    let covers: [String]
    /// A JSON value; NSNull = not set.
    let read: (ConfigState) -> Any
    /// Takes a value `type.check` returned.
    let write: (inout ConfigState, Any, SettingContext) -> Void
}

/// All of it as loaded under the locks (`AutomationCLI.change`), changed on this copy and written back only when everything holds.
struct ConfigState {
    /// `AppSettings` as JSON.
    var app = AppSettings().jsonObject
    var file = AutomationFile()
    /// The switches with a defaults key of their own; nil = never set.
    var switches: [String: Bool] = [:]
    var accounts: [Account] = []

    /// The defaults.
    init() { switches[DefaultsKey.openAtLogin] = false }

    init(prefs: Prefs, file: AutomationFile) {
        app = prefs.settings.jsonObject
        self.file = file
        for key in Setting.switchKeys { switches[key] = prefs.flag(key) }
        accounts = prefs.accounts
    }
}

struct SettingContext {
    var env: [String: String]
    var now: Date
    /// Who writes, for automations' provenance.
    var by: String
    /// A launcher whose app is installed, or that a target uses already.
    var installed: (Launcher) -> Bool

    /// A folder as the other commands take it: `~…` and `/…` stay as typed, the rest is relative to `$PWD`; it must exist.
    func folder(_ raw: String) throws -> String {
        guard !raw.contains("{") else { throw AutomationCLI.Failure(message: "a folder can't hold placeholders: \(raw)") }
        let path = raw.hasPrefix("/") || raw.hasPrefix("~") ? raw : AutomationCLI.path(raw, env: env)
        guard !raw.isEmpty, (try? LaunchPlanner.directory(path, home: env["HOME"] ?? NSHomeDirectory())) != nil else {
            throw AutomationCLI.Failure(message: "not an existing folder: \(raw)")
        }
        return path
    }

    /// A working directory: a folder, or a path with placeholders as typed.
    func workingDirectory(_ raw: String) throws -> String { raw.contains("{") ? raw : try folder(raw) }
}

/// What a setting holds: how it is read from the command line, checked and described.
enum SettingType {
    /// The value as stored, or the reason it is refused.
    typealias Check = (String, SettingContext) throws -> String

    case flag
    /// One of a fixed list, as the Settings window offers it.
    case number([Int])
    case range(ClosedRange<Int>)
    /// A number in the range, or the word ("none", "default").
    case limit(ClosedRange<Int>, or: String)
    case choice([String])
    /// ISO 8601, or null.
    case date
    case text(String, Check)
    /// Any of these names, in no order.
    case names([String])
    /// Free values. `ordered`: their order means something.
    case list(String, max: Int, ordered: Bool, Check)
    /// An object: `String` says what the entries are.
    indirect case map(String, key: Check, value: SettingType)
    case targets

    var isList: Bool {
        switch self {
        case .names, .list: true
        default: false
        }
    }

    var word: String {
        switch self {
        case .flag: "switch"
        case .number, .range, .limit: "number"
        case .choice: "choice"
        case .date: "date"
        case .text: "text"
        case .names, .list, .targets: "list"
        case .map: "object"
        }
    }

    /// For people (`settings list`, refusals).
    var allowed: String {
        switch self {
        case .flag: "true or false"
        case .number(let options): options.map(String.init).joined(separator: ", ")
        case .range(let r): "\(r.lowerBound) to \(r.upperBound)"
        case .limit(let r, let word): "\(r.lowerBound) to \(r.upperBound), or \(word)"
        case .choice(let options): options.joined(separator: ", ")
        case .date: "an ISO 8601 date such as 2026-12-11T18:00:00Z, or null"
        case .text(let what, _): what
        case .names(let options): "a list of " + options.joined(separator: ", ")
        case .list(let what, _, _, _): "a list of " + what
        case .map(let what, _, let value): "an object: \(what) → \(value.allowed)"
        case .targets: "a JSON list of 1 to \(LaunchTarget.maxCount) objects {id, name, launcher, customCommand}; launcher: "
            + Launcher.allCases.map(\.rawValue).joined(separator: ", ")
        }
    }

    /// For agents (`settings describe --json`): the choices as an array, a range as min and max, else the words.
    var allowedJSON: Any {
        switch self {
        case .flag: [true, false]
        case .number(let options): options
        case .range(let r): ["min": r.lowerBound, "max": r.upperBound]
        case .limit(let r, let word): ["min": r.lowerBound, "max": r.upperBound, "or": word] as [String: Any]
        case .choice(let options), .names(let options): options
        default: allowed
        }
    }

    /// A value from the command line: JSON; a word that is not JSON is text, and "a,b" is a list.
    func parse(_ raw: String) -> Any {
        let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)
        switch self {
        case .text, .choice: return json as? String ?? raw  // text that looks like a number stays text
        case .names, .list: return json as? [Any] ?? AutomationCLI.list(raw)
        default: return json ?? raw
        }
    }

    /// The value as it is stored, or a refusal that says why.
    func check(_ value: Any, _ context: SettingContext) throws -> Any {
        func refuse(_ why: String) -> AutomationCLI.Failure { AutomationCLI.Failure(message: why) }
        let got = AutomationCLI.text(value)
        func integer() throws -> Int {
            guard !isJSONBool(value), let n = (value as? NSNumber).flatMap({ Int(exactly: $0.doubleValue) }) else { throw refuse("expected a number, got \(got)") }
            return n
        }
        func strings() throws -> [String] {
            guard let list = value as? [Any] else { throw refuse("expected a list, got \(got)") }
            return try list.map { item in
                guard let text = item as? String else { throw refuse("expected a list of text, got \(AutomationCLI.text(item)) in it") }
                return text
            }
        }
        switch self {
        case .flag:
            guard isJSONBool(value) else { throw refuse("must be true or false, got \(got)") }
            return value
        case .number(let options):
            let n = try integer()
            guard options.contains(n) else { throw refuse("must be one of \(allowed), got \(n)") }
            return n
        case .range(let range):
            let n = try integer()
            guard range.contains(n) else { throw refuse("must be \(allowed), got \(n)") }
            return n
        case .limit(let range, let word):
            if value as? String == word { return word }
            guard !(value is String) else { throw refuse("must be \(allowed), got \(got)") }
            let n = try integer()
            guard range.contains(n) else { throw refuse("must be \(allowed), got \(n)") }
            return n
        case .choice(let options):
            guard let text = value as? String, options.contains(text) else { throw refuse("must be one of \(allowed), got \(got)") }
            return text
        case .date:
            if value is NSNull { return value }
            guard let text = value as? String, let date = try? Date(text, strategy: .iso8601) else { throw refuse("expected an ISO 8601 date or null, got \(got)") }
            return date.ISO8601Format()
        case .text(_, let check):
            guard let text = value as? String else { throw refuse("expected text, got \(got)") }
            return try check(text, context)
        case .names(let options):
            let names = Set(try strings())
            if let bad = names.subtracting(options).min() { throw refuse("unknown value \(bad); allowed: \(options.joined(separator: ", "))") }
            return options.filter(names.contains)
        case .list(_, _, _, let check):
            var result: [String] = []
            for text in try strings() {
                let item = try check(text, context)
                if !result.contains(item) { result.append(item) }
            }
            return result
        case .map(_, let key, let type):
            guard let object = value as? [String: Any] else { throw refuse("expected a JSON object, got \(got)") }
            var result: [String: Any] = [:]
            for (raw, entry) in object.sorted(by: { $0.key < $1.key }) {
                let name = try key(raw, context)
                do { result[name] = try type.check(entry, context) } catch { throw refuse("\(raw): \(error.localizedDescription)") }
            }
            return result
        case .targets:
            guard let list = value as? [[String: Any]] else { throw refuse("expected a JSON list of objects, got \(got)") }
            guard (1...LaunchTarget.maxCount).contains(list.count) else { throw refuse("needs 1 to \(LaunchTarget.maxCount) targets, got \(list.count)") }
            var ids = Set<String>()
            return try list.map { try Self.target($0, &ids, context) }
        }
    }

    /// One Open With target, checked like `pullping targets add`.
    private static func target(_ object: [String: Any], _ ids: inout Set<String>, _ context: SettingContext) throws -> [String: Any] {
        func refuse(_ why: String) -> AutomationCLI.Failure { AutomationCLI.Failure(message: why) }
        if let extra = Set(object.keys).subtracting(["id", "name", "launcher", "customCommand"]).min() { throw refuse("a target has no \(extra)") }
        guard let id = object["id"] as? String, LaunchTarget.isValidID(id), id != "default" else {
            throw refuse("a target id is a-z, 0-9 and -, at most 32 characters, not default")
        }
        guard ids.insert(id).inserted else { throw refuse("two targets with the id \(id)") }
        guard let launcher = (object["launcher"] as? String).flatMap(Launcher.init) else {
            throw refuse("target \(id): launcher must be one of \(Launcher.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        guard context.installed(launcher) else { throw refuse("target \(id): \(launcher.title) is not installed (pullping launchers)") }
        for key in ["name", "customCommand"] where object[key] != nil && !(object[key] is String) { throw refuse("target \(id): \(key) must be text") }
        let line = object["customCommand"] as? String ?? "", blank = line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard (launcher == .custom) != blank else {
            throw refuse(launcher == .custom ? "target \(id): launcher custom needs a customCommand" : "target \(id): customCommand is for launcher custom")
        }
        let name = PromptTemplate.clean(object["name"] as? String ?? "", max: 40)
        let result = LaunchTarget(id: id, name: name.isEmpty ? launcher.title : name, launcher: launcher, customCommand: line)
        return Self.json(result)
    }

    static func json(_ t: LaunchTarget) -> [String: Any] {
        ["id": t.id, "name": t.name, "launcher": t.launcher.rawValue].merging(t.launcher == .custom ? ["customCommand": t.customCommand] : [:]) { $1 }
    }

    /// A set encodes in no fixed order: as the choices are listed.
    func sorted(_ value: Any) -> Any {
        switch self {
        case .names(let options): (value as? [String]).map { names in options.filter(names.contains) } ?? value
        case .map(_, _, let type): (value as? [String: Any])?.mapValues(type.sorted) ?? value
        default: value
        }
    }

    /// Equal values: a list without a meaning in its order in any order.
    func same(_ a: Any, _ b: Any) -> Bool {
        switch self {
        case .list(_, max: _, ordered: true, _), .targets: (a as? NSArray).map { $0.isEqual(b) } ?? false
        default: sameJSON(a, b)
        }
    }
}

func isJSONBool(_ value: Any) -> Bool { CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() }

// MARK: The list

extension Setting {
    static let catalog: [(title: String, settings: [Setting])] = {
        var c = Catalog()
        c.accountsAndRepositories()
        c.notifications()
        c.menuBarAndPhone()
        c.general()
        c.automations()
        return c.sections
    }()
    static let all: [Setting] = catalog.flatMap(\.settings)
    static let byKey: [String: Setting] = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })
    /// The defaults keys of `ConfigState.switches`.
    static let switchKeys = [DefaultsKey.showMenuBarIcon, DefaultsKey.openAtLogin, "usageDataEnabled", "SUEnableAutomaticChecks", "SUAutomaticallyUpdate"]
    static let openAtLogin = "app.openAtLogin"

    /// In `automations.json`: reading or writing it opens that file.
    var inFile: Bool { covers.contains { !$0.hasPrefix("AppSettings.") && !$0.hasPrefix("defaults.") } }
    var defaultValue: Any { read(ConfigState()) }

    /// What the list leaves out, and why (`settings list`, `settings --help`).
    static let notHere = """
        Not here:
          GitHub tokens and sign-in, the ntfy access token and fallback URL: secrets, kept in the keychain (Settings →
            Accounts, Settings → Phone). pullping accounts switches a signed-in account on or off.
          Rules and agent hooks: lists of their own. pullping rule (an export has the rules), pullping hook.
          Muted, snoozed and dismissed items, linked sessions, runs: state. pullping pr, pullping repos, pullping session.
          Window, list filter, pop-up and guide positions: the app remembers where you were.
        """

    /// The catalog key closest to a mistyped one, or nil.
    static func nearest(_ key: String) -> String? {
        let wanted = key.lowercased()
        func distance(_ a: String, _ b: String) -> Int {
            let b = Array(b)
            var row = Array(0...b.count)
            for (i, x) in a.enumerated() {
                var last = row[0]
                row[0] = i + 1
                for j in b.indices { (last, row[j + 1]) = (row[j + 1], x == b[j] ? last : min(last, row[j], row[j + 1]) + 1) }
            }
            return row[b.count]
        }
        // "enabled" or "menuBarIcon" names the end of a dotted key.
        let scored = all.map { s in (key: s.key, off: min(distance(wanted, s.key.lowercased()), distance(wanted, s.key.lowercased().split(separator: ".").last.map(String.init) ?? "") + 1)) }
        return scored.min { $0.off < $1.off }.flatMap { $0.off <= max(2, wanted.count / 3) ? $0.key : nil }
    }

    /// Checks one value against the setting: the refusal starts with the key.
    func checked(_ value: Any, _ context: SettingContext) throws -> Any { try naming { try settled(try type.check(value, context)) } }

    func naming<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch { throw AutomationCLI.Failure(message: "\(key): \(error.localizedDescription); nothing changed") }
    }

    /// What a whole list must hold, after its values were checked.
    func settled(_ value: Any) throws -> Any {
        guard let list = value as? [String] else { return value }
        if case .list(_, let max, _, _) = type, list.count > max { throw AutomationCLI.Failure(message: "at most \(max) entries, got \(list.count)") }
        switch key {
        case "handler.kinds" where list.contains("all"): return ["all"]
        case "handler.kinds" where list.isEmpty: throw AutomationCLI.Failure(message: "needs at least one kind, or all")
        case "handler.appliesTo" where list.isEmpty: throw AutomationCLI.Failure(message: "needs at least one of \(AutomationTarget.allCases.map(\.rawValue).joined(separator: ", "))")
        case "badgeReasons": return type.sorted(list + [NeedReason.reminder.rawValue])  // not a choice: a reminder I set always counts
        default: return type.sorted(list)
        }
    }
}

private struct Catalog {
    var sections: [(title: String, settings: [Setting])] = []

    mutating func section(_ title: String) { sections.append((title, [])) }
    mutating func add(_ s: Setting) { sections[sections.count - 1].settings.append(s) }

    /// A property of `AppSettings`, by its name.
    mutating func app(_ key: String, _ type: SettingType, _ help: String) {
        add(Setting(key: key, type: type, help: help, covers: ["AppSettings.\(key)"], read: { state in
            // Stored as seconds since 2001, JSONEncoder's default.
            if case .date = type { return (state.app[key] as? Double).map { Date(timeIntervalSinceReferenceDate: $0).ISO8601Format() } ?? NSNull() }
            // Typed into the Settings window, an address may hold a password: never in any output.
            if key == "ntfyServer", var url = (state.app[key] as? String).flatMap(URLComponents.init), url.user != nil || url.password != nil {
                (url.user, url.password) = (nil, nil)
                return url.string ?? ""
            }
            return type.sorted(state.app[key] ?? NSNull())
        }, write: { state, value, _ in
            if case .date = type { state.app[key] = (value as? String).flatMap { try? Date($0, strategy: .iso8601) }?.timeIntervalSinceReferenceDate } else { state.app[key] = value }
        }))
    }

    /// Something in `automations.json`.
    mutating func file(_ key: String, _ property: String, _ type: SettingType, _ help: String, read: @escaping (AutomationFile) -> Any,
                       write: @escaping (inout AutomationFile, Any, SettingContext) -> Void) {
        add(Setting(key: key, type: type, help: help, covers: [property], read: { read($0.file) }, write: { write(&$0.file, $1, $2) }))
    }

    /// A field of Handle with Agent: a change is marked as written by the command line.
    mutating func handler(_ key: String, _ property: String, _ type: SettingType, _ help: String, read: @escaping (Automation) -> Any,
                          write: @escaping (inout Automation, Any) -> Void) {
        file("handler.\(key)", "Automation.\(property)", type, help, read: { read($0.handler) }, write: { file, value, context in
            write(&file.handler, value)
            (file.handler.source, file.handler.by) = ("cli", context.by)
        })
    }

    /// A switch with a defaults key of its own.
    mutating func own(_ key: String, _ defaultsKey: String, _ fallback: Any, _ help: String) {
        add(Setting(key: key, type: .flag, help: help, covers: ["defaults.\(defaultsKey)"], read: { $0.switches[defaultsKey] ?? fallback },
                    write: { state, value, _ in state.switches[defaultsKey] = value as? Bool }))
    }

    /// `owner/name`, or also `owner/*`, lowercased as the Settings window stores it.
    static func repo(wildcards: Bool) -> SettingType.Check {
        { raw, _ in
            let parsed = IssueWatch.parse(raw, wildcards: wildcards)
            guard parsed.rejected.isEmpty, parsed.patterns.count == 1 else {
                throw AutomationCLI.Failure(message: "bad repository \(raw.isEmpty ? "\"\"" : raw): expected owner/name\(wildcards ? " or owner/*" : "")")
            }
            return parsed.patterns[0]
        }
    }

    static func oneOf(_ options: [String]) -> SettingType.Check {
        { raw, _ in
            guard options.contains(raw) else { throw AutomationCLI.Failure(message: "unknown entry \(raw); allowed: \(options.joined(separator: ", "))") }
            return raw
        }
    }

    static func notBlank(max: Int = .max) -> SettingType.Check {
        { raw, _ in
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AutomationCLI.Failure(message: "the text is empty") }
            guard raw.count <= max else { throw AutomationCLI.Failure(message: "at most \(max) characters, got \(raw.count)") }
            return raw
        }
    }

    static let updateKinds = UpdateRules.choices.map(\.rawValue)
    static let phoneKinds = EventKind.allCases.filter { $0 != .reviewReminder }.map(\.rawValue)

    mutating func accountsAndRepositories() {
        section("Repositories")
        app("trackIssues", .flag, "Track open issues you opened, are assigned to, are mentioned in or comment on.")
        app("watchOwnedIssues", .flag, "Watch the repositories your accounts own: every open issue (with trackIssues), pull request (trackPullRequests) and discussion (trackDiscussions) there.")
        app("watchedIssueRepos", .list("owner/name or owner/*, at most \(IssueWatch.maxRepos)", max: IssueWatch.maxRepos, ordered: false, Self.repo(wildcards: true)),
            "More repositories to watch, for the same three. pullping repos watch and unwatch change one at a time.")
        app("everythingRepos", .list("entries of watchedIssueRepos", max: IssueWatch.maxRepos, ordered: false, Self.repo(wildcards: true)),
            "The watched repositories at level Everything: every event ticked in their Updates checklist (updateKinds, updateKindsByRepo) alerts, not only new issues, pull requests and discussions. owner/name wins over owner/*. Bots stay quiet.")
        app("everythingInMine", .flag, "The same level for the repositories your accounts own, with watchOwnedIssues. A repository in watchedIssueRepos follows its own level.")
        app("excludedIssueRepos", .list("owner/name, at most \(IssueWatch.maxRepos)", max: IssueWatch.maxRepos, ordered: false, Self.repo(wildcards: false)),
            "Repositories left out of the watched ones.")
        app("trackPullRequests", .flag, "Track every open pull request in the watched repositories, not only those that involve you, also with trackIssues off. Rules and Handle with Agent leave the ones you have no part in alone, unless they apply to watched.")
        app("trackDiscussions", .flag, "Track GitHub Discussions in the same repositories as the watched issues, also with trackIssues off.")
        app("countBotIssues", .flag, "Waiting for My Reply also lists issues in your own repositories that a bot opened and nobody answered.")
    }

    mutating func notifications() {
        section("Notifications")
        app("notificationsEnabled", .flag, "The master switch: pop-ups, phone notifications and review reminders.")
        app("pausedUntil", .date, "Everything stays quiet until then; null resumes.")
        app("autoHideSeconds", .number(AppSettings.autoHideOptions), "Seconds a banner stays on screen.")
        app("playSound", .flag, "A sound with each pop-up.")
        let reasons = NeedReason.allCases.filter { AppSettings.defaultNeedStyles[$0] != nil }.map(\.rawValue)
        app("needStyles", .map("reason (\(reasons.joined(separator: ", ")))", key: Self.oneOf(reasons), value: .choice(NotificationStyle.allCases.map(\.rawValue))),
            "How each reason notifies: a banner hides by itself, an alert stays. A reminder you set always stays.")
        app("updateKinds", .names(Self.updateKinds),
            "The Updates checklist: what alerts though nobody waits for you, everywhere but the repositories in updateKindsByRepo. comment and the review kinds are for repositories at level Everything (everythingRepos): on your own items New comments tells you.")
        app("updateKindsByRepo", .map("owner/name or owner/*", key: Self.repo(wildcards: true), value: .names(Self.updateKinds)),
            "A checklist of its own for one repository or owner, used instead of updateKinds, never added to it. owner/name wins over owner/*; an empty list = no updates from there.")
        app("ignoreBots", .flag, "Comments, reviews, mentions, new issues and CI results by bots stay quiet and start nothing.")
        app("reminderMinutes", .number(AppSettings.reminderOptions), "Remind me every that many minutes of a review I owe; 0 = off.")
        section("Pop-ups")
        app("alertStyles", .map("case (\(PopupCase.allCases.map(\.rawValue).joined(separator: ", ")))", key: Self.oneOf(PopupCase.allCases.map(\.rawValue)),
                                value: .choice(AlertStyle.perCase.map(\.rawValue))),
            "The look of each kind of pop-up; one not listed is an island.")
        app("groupRows", .choice(GroupRows.allCases.map(\.rawValue)), "Two or more updates in one pop-up: open a row on a click, or show all open.")
    }

    mutating func menuBarAndPhone() {
        section("Menu Bar")
        own("app.menuBarIcon", DefaultsKey.showMenuBarIcon, true, "Show PullPing in the menu bar. Off: opening the app again shows its window.")
        app("badgeMode", .choice(BadgeMode.allCases.map(\.rawValue)), "The number beside the icon: items that need me, all unread ones, or none.")
        app("badgeReasons", .names(NeedReason.counted.map(\.rawValue)), "With badgeMode needsMe: the reasons that count. \"\(NeedReason.reminder.rawValue)\" always counts.")
        app("menuBarDot", .flag, "A dot on the icon while something is new.")
        section("Phone")
        app("ntfyServer", .text("an http or https address without a user name or password") { raw, _ in
            guard let url = URLComponents(string: raw), ["http", "https"].contains(url.scheme?.lowercased()), !(url.host ?? "").isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                throw AutomationCLI.Failure(message: "not an http or https address, or one with a user name, password or query")
            }
            return raw
        }, "The ntfy server phone notifications go to.")
        app("ntfyTopic", .text("letters, digits, - and _, at most 64; empty = phone notifications off") { raw, _ in
            guard raw.wholeMatch(of: #/[A-Za-z0-9_-]{0,64}/#) != nil else { throw AutomationCLI.Failure(message: "only letters, digits, - and _, at most 64") }
            return raw
        }, "The ntfy topic. On a public server it is the password, so list shortens it and an export leaves it out.")
        app("phoneMine", .names(Self.phoneKinds), "Events sent to the phone for items you opened.")
        app("phoneOthers", .names(Self.phoneKinds), "Events sent to the phone for everyone else's items.")
    }

    mutating func general() {
        section("General and Shortcuts")
        app("pollIntervalMinutes", .number(AppSettings.pollIntervalOptions), "Check GitHub every that many minutes.")
        own(Setting.openAtLogin, DefaultsKey.openAtLogin, NSNull(), "Open PullPing when you log in. The app does it itself: at once when it runs, else at its next launch; null = it has not said yet.")
        app("inboxLayout", .choice(InboxLayout.allCases.map(\.rawValue)), "All accounts together and then each one, or each account on its own.")
        app("markReadSeconds", .number(AppSettings.markReadOptions), "Seconds a selected row stays unread; -1 = never marked by itself.")
        app("retentionDays", .number(AppSettings.retentionOptions), "Days merged and closed items stay listed.")
        app("activityDays", .number(AppSettings.activityOptions), "Days the activity log keeps.")
        app("singleKeyShortcuts", .flag, "O, U, M, D and R without the Command key in a focused list.")
        own("app.usageData", "usageDataEnabled", true, "Share anonymous usage data once a day. The user's choice: change it only when asked.")
        own("app.updateChecks", "SUEnableAutomaticChecks", true, "Look for a new version of PullPing once a day.")
        own("app.updateInstall", "SUAutomaticallyUpdate", false, "Download and install a new version without asking.")
    }

    mutating func automations() {
        section("Automations")
        file("automations.enabled", "AutomationFile.enabled", .flag, "Run Automations: off, no rule, hook or button starts an agent.", read: { $0.enabled },
             write: { file, value, _ in file.enabled = value as? Bool ?? file.enabled })
        file("automations.focus", "AutomationFile.autoFocus", .choice(OpenFocus.allCases.map(\.rawValue)),
             "Whether a run that starts on its own comes to the front (show) or opens behind (keep).", read: { $0.autoFocus.rawValue },
             write: { file, value, _ in file.autoFocus = (value as? String).flatMap(OpenFocus.init) ?? file.autoFocus })
        file("automations.folders", "RepoFolders.roots", .list("existing folders, searched in this order", max: .max, ordered: true, { try $1.folder($0) }),
             "Where your clones are ({repo_dir}).", read: { $0.repoFolders.roots }, write: { file, value, _ in file.repoFolders.roots = value as? [String] ?? [] })
        file("automations.fallback", "RepoFolders.fallback", .text("an existing folder") { try $1.folder($0) }, "The folder for a repository that is not cloned.",
             read: { $0.repoFolders.fallback }, write: { file, value, _ in file.repoFolders.fallback = value as? String ?? file.repoFolders.fallback })
        file("automations.repos", "RepoFolders.overrides", .map("owner/name", key: Self.repo(wildcards: false), value: .text("an existing folder") { try $1.folder($0) }),
             "One repository's folder, used instead of the lookup.", read: { $0.repoFolders.overrides },
             write: { file, value, _ in file.repoFolders.overrides = value as? [String: String] ?? [:] })
        file("targets", "AutomationFile.targets", .targets, "Open With: where agent sessions open; the first is the default. pullping targets changes one at a time.",
             read: { $0.targets.map(SettingType.json) }, write: Self.writeTargets)
        let prompts = Scenario.allCases.map(\.rawValue) + AutomationFile.promptNotes.map(\.key) + ["summarize"]
        file("prompts", "AutomationFile.scenarioPrompts",
             .map("scenario (\(prompts.joined(separator: ", ")))", key: Self.oneOf(prompts), value: .text("text, at most \(Scenario.maxTaskLength) characters", Self.notBlank(max: Scenario.maxTaskLength))),
             "Your own task texts; one not listed is the built-in (pullping prompts show <scenario>).", read: { $0.scenarioPrompts },
             write: { file, value, _ in file.scenarioPrompts = value as? [String: String] ?? [:] })
        section("Limits")
        for l in Limit.allCases {
            file("limits.\(l.rawValue)", "AutomationFile.limits", l == .maxRunsPerPR ? .limit(l.range, or: "none") : .range(l.range),
                 l.help + (l.isShared ? "" : " The default: rule edit \(Limit.ofHook.contains(l) ? "and hook edit " : "")--\(l.option) gives one its own number."),
                 read: { let n = $0.limit(l); return n >= Limit.none ? "none" : n },
                 write: { file, value, _ in file.setLimit(l, value as? String == "none" ? Limit.none : value as? Int) })
        }
        app("autoRunsPerPoll", .range(AppSettings.autoRunsPerPollRange), "Automatic runs started per check at most; the rest wait for the next ones. For all rules: they share one check.")
        section("Handle with Agent")
        handler("enabled", "enabled", .flag, "The Handle with Agent button on notifications.", read: { $0.enabled }, write: { $0.enabled = $1 as? Bool ?? $0.enabled })
        let kinds = AutomationCLI.kinds.map(\.rawValue)
        handler("kinds", "kinds", .names(["all"] + kinds), "The notifications that show it.", read: { h in
            h.kinds.isEmpty ? ["all"] : kinds.filter { raw in h.kinds.contains { $0.rawValue == raw } }
        }, write: { h, value in h.kinds = Set((value as? [String] ?? []).compactMap(EventKind.init)) })  // all: empty = every kind
        let targets = AutomationTarget.allCases
        handler("appliesTo", "appliesTo", .names(targets.map(\.rawValue)), "The items it is for: involved = pull requests that involve you; watched = the ones you only watch. watched and discussions are off until you add them.",
                read: { h in targets.filter(h.appliesTo.contains).map(\.rawValue) },
                write: { h, value in h.appliesTo = Set((value as? [String] ?? []).compactMap(AutomationTarget.init)) })
        handler("agent", "agent", .choice(AgentKind.allCases.map(\.rawValue)), "The agent it starts.", read: { $0.agent.rawValue },
                write: { h, value in h.agent = (value as? String).flatMap(AgentKind.init) ?? h.agent })
        handler("command", "agentCommand", .text("a program or shell function; empty = the agent's own name") { raw, _ in raw }, "Runs instead of claude or codex.",
                read: { $0.agentCommand }, write: { $0.agentCommand = $1 as? String ?? "" })
        handler("cwd", "workingDirectory", .text("an existing folder, or a path with placeholders such as {repo_dir}") { try $1.workingDirectory($0) }, "Where it starts.",
                read: { $0.workingDirectory }, write: { $0.workingDirectory = $1 as? String ?? $0.workingDirectory })
        handler("prompt", "prompt", .text("text; {task} is the scenario's task", Self.notBlank()), "The whole prompt (placeholders: pullping rule --help).",
                read: { $0.prompt }, write: { $0.prompt = $1 as? String ?? $0.prompt })
        for l in Limit.ofHandler {
            let word = l == .maxRunsPerPR ? "none" : "default"
            handler("limits.\(l.rawValue)", "limits", .limit(l.range, or: word),
                    l == .maxRunsPerPR ? "Clicks on one pull request that may start or resume an agent; none = no limit." : l.help + " default = limits.\(l.rawValue).",
                    read: { $0.own(l).map { $0 >= Limit.none ? word : $0 as Any } ?? word }, write: { $0.setOwn(l, $1 as? Int) })
        }
        file("handler.findSessions", "AutomationFile.findSessions", .flag, "With no linked session, look through the agent transcripts on this Mac for an earlier one. Ask the user first.",
             read: { $0.findSessions }, write: { file, value, _ in file.findSessions = value as? Bool ?? file.findSessions })
        section("Linked Sessions")
        app("sessionCleanup", .flag, "Drop the session links of finished pull requests and issues once a day.")
        app("sessionCleanupDays", .number(AppSettings.sessionCleanupOptions), "That many days after the merge or close.")
        section("Background Runs")
        file("background.enabled", "BackgroundSettings.enabled", .flag, "Runs without a terminal that end in a draft. Ask the user first; the app shows a note when a command turns it on.",
             read: { $0.background.enabled }, write: { file, value, context in
            let on = value as? Bool ?? false
            file.background.turnedOnBy = on ? (file.background.enabled ? file.background.turnedOnBy : context.by) : nil
            file.background.enabled = on
        })
        file("background.dailyCap", "BackgroundSettings.dailyCap", .range(BackgroundSettings.dailyCapRange), "Background runs in 24 hours at most.",
             read: { $0.background.dailyCap }, write: { file, value, _ in file.background.dailyCap = value as? Int ?? file.background.dailyCap })
    }

    /// Whole list; a target that is as before keeps who wrote it, and what used a target that is gone uses the default
    /// (`AutomationFile.removeTarget`).
    private static func writeTargets(_ file: inout AutomationFile, _ value: Any, _ context: SettingContext) {
        let old = file.targets
        file.targets = (value as? [[String: Any]] ?? []).map { o in
            var t = LaunchTarget(id: o["id"] as? String ?? "", name: o["name"] as? String ?? "", launcher: (o["launcher"] as? String).flatMap(Launcher.init) ?? .terminal,
                                 customCommand: o["customCommand"] as? String ?? "")
            if let was = old.first(where: { $0.id == t.id }), sameJSON(SettingType.json(was), SettingType.json(t)) { return was }
            (t.source, t.by) = ("cli", context.by)
            return t
        }
        let ids = Set(file.targets.map(\.id))
        for i in file.automations.indices {
            if let id = file.automations[i].target, !ids.contains(id), old.contains(where: { $0.id == id }) { file.automations[i].target = nil }
        }
    }
}
