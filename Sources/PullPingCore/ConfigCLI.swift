import Foundation

/// `pullping settings|accounts|pr|repos`: the app's settings and switches for agents. Settings and accounts go straight to the
/// app's preferences (`Prefs`), or `automations.json`; the running app is told to read them (`ConfigChange`) and merges on save
/// (`AppSettings.merged`). Item and repository changes are queued for the app (`StateRequest`).
extension AutomationCLI {
    static let settingsHelp = """
        Usage: pullping settings list|describe|get|set|reset|export|import|path

        Every setting of the app: its own (the Settings window) and the automations' (automations.*, handler.*, targets,
        prompts, background.*).
          list [--json]                 every setting: value, default, allowed values, what it does; * = not the default.
                                        --json: one object, key → value. ntfyTopic is shortened: get prints it
          describe [<key>] [--json]     the same for one key; --json: key → {value, default, allowed, type, help}
          get <key> [--json]            one value (text prints bare without --json)
          set <key> <value> [--merge]   replace the value; --merge adds a JSON object's entries to an object setting
          set <key> --add <a,b> | --remove <a,b>
                                        change a list setting; --remove also takes entries out of an object setting
          reset <key> | --all --yes     back to the default, one setting or every one (rules, accounts and app.usageData stay)
          export [<file> | -]           every setting, the rules and which accounts are on, as one JSON file, written over
                                        an older one (- or no file: print it)
          import <file | -> [--dry-run] [--replace-rules]
                                        apply such a file, or a part of one you wrote
          path                          where settings are stored
          --by <text>                   set, reset, import: who writes, shown in Settings; default $CLAUDE_CODE_SESSION_ID

        Values are JSON; a value that isn't JSON is text, and a list setting also takes a,b,c.
          pullping settings set ignoreBots true
          pullping settings set updateKinds merged,closed
          pullping settings set updateKinds --add newCommits --remove closed
          pullping settings set updateKindsByRepo '{"octo-org/widgets":["merged"],"octo-org/*":[]}' --merge
          pullping settings set updateKindsByRepo --remove octo-org/widgets
          pullping settings set needStyles '{"mentioned":"alert"}' --merge
          pullping settings set pausedUntil 2026-12-11T18:00:00Z     (null resumes)
        A value the setting doesn't allow is refused with the allowed ones: exit 1, nothing changed.

        Updates: updateKinds is the checklist for every repository. A repository in updateKindsByRepo uses its own list
        instead, never both: owner/name wins over owner/*, which wins over updateKinds. comment and the review kinds are
        for repositories at level Everything (pullping repos watch --everything, everythingInMine), where every event of
        its checklist alerts: on your own items "New comments" (needStyles) tells you.

        Import checks the whole file first and then applies all of it or nothing. It prints each change as key: old → new, or
        "no changes"; --dry-run only prints. Unknown keys refuse the file. What the file leaves out stays as it is. Rules are
        matched by id: updated or added, and marked as written by the command line; rules that are not in the file stay
        unless --replace-rules. An account that is not signed in here is named, not added.
        An export never holds a token, a linked session, a hook or a run, and leaves the ntfy topic out.

        The running app reads a change at once. When you change something in the app at the same moment, both changes stay: the
        app saves only what it changed, entry by entry in lists and objects. The same entry changed on both sides takes
        the app's.

        \(Setting.notHere)
        """

    static let accountsHelp = """
        Usage: pullping accounts list [--json] | enable <login> | disable <login>

        The GitHub accounts PullPing polls: login, name, sign-in kind and whether it is on. A disabled account is not polled
        and its items leave every list. Not here: tokens and sign-in (Settings → Accounts).
        """

    static let prHelp = """
        Usage: pullping dismiss <ref> | undismiss <ref>
               pullping pr mute|unmute|read <ref> | pr snooze <ref> 15m|1h|3h|tomorrow

        What the menu of a pull request, issue or discussion does, for a tracked item: <ref> is a URL or owner/repo#number (a
        discussion only by its URL). The change is queued for the app: applied within 30 seconds, or at the next launch when PullPing is not running.

          dismiss    Out of Needs Me and the menu-bar number until something new happens on it by someone else.
          undismiss  Bring it back now.
        """

    static let reposHelp = """
        Usage: pullping repos watch <owner/name | owner/*> [--everything] | unwatch <owner/name | owner/*>
               pullping repos mute|unmute|exclude|include <owner/name>

          watch            Follow a repository you have no part in, or all of an owner's (settings watchedIssueRepos and
                           everythingRepos). Without --everything: what is new there, one alert each. --everything: every
                           event ticked in its Updates checklist alerts; bots stay quiet. Again on a watched one: sets its
                           level. What is followed: trackIssues, trackPullRequests, trackDiscussions (pullping settings).
          unwatch          Off the list, with its level.
          mute|unmute      Mute Repository: its items are muted, new ones too (queued for the app, like pullping pr).
          exclude|include  Leave a repository out of the watched ones (setting excludedIssueRepos).

        The repositories you own are watched already (watchOwnedIssues); all events there: pullping settings set
        everythingInMine true. A checklist for one repository: pullping settings set updateKindsByRepo … --merge.
        """

    static func settings(_ command: String, _ args: [String], prefs: Prefs, store: AutomationStore, env: [String: String], now: Date,
                         installed: @escaping (Launcher) -> Bool) throws -> (output: String, error: String, status: Int32) {
        let (values, flags, positional) = try parse(args, options: command == "set" ? ["add", "remove", "by"] : ["reset", "import"].contains(command) ? ["by"] : [],
                                                    flags: command == "set" ? ["merge"] : command == "reset" ? ["all", "yes"] : command == "import" ? ["dry-run", "replace-rules"] : ["json"])
        let asJSON = flags.contains("json")
        let context = SettingContext(env: env, now: now, by: PromptTemplate.clean(values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64), installed: installed)
        func setting() throws -> Setting {
            guard let key = positional.first else { throw Usage(message: "\(command) needs a key (pullping settings list)") }
            guard let setting = Setting.byKey[key] else { throw Failure(message: unknownSetting(key)) }
            return setting
        }
        func load(_ settings: [Setting]) throws -> ConfigState {
            let file = settings.contains(where: \.inFile) ? store.load() : AutomationFile()
            if let failure = store.failure { throw Failure(message: failure) }
            return ConfigState(prefs: prefs, file: file)
        }
        switch command {
        case "list":
            try noArguments(positional)
            let state = try load(Setting.all)
            if asJSON { return (json(Dictionary(uniqueKeysWithValues: Setting.all.map { ($0.key, shown($0, state)) })), "", 0) }
            let sections = Setting.catalog.map { section in ([section.title] + section.settings.map { describe($0, state) }).joined(separator: "\n") }
            return ((sections + [Setting.notHere]).joined(separator: "\n\n"), "", 0)
        case "describe":
            guard positional.count <= 1 else { throw Usage(message: "describe takes one key") }
            let settings = positional.isEmpty ? Setting.all : [try setting()]
            let state = try load(settings)
            guard asJSON else { return (settings.map { describe($0, state) }.joined(separator: "\n"), "", 0) }
            return (json(Dictionary(uniqueKeysWithValues: settings.map { s in
                (s.key, ["value": shown(s, state), "default": s.defaultValue, "allowed": s.type.allowedJSON, "type": s.type.word, "help": s.help] as [String: Any])
            })), "", 0)
        case "get":
            let setting = try setting()
            guard positional.count == 1 else { throw Usage(message: "get takes one key") }
            let value = setting.read(try load([setting]))
            if !asJSON, let string = value as? String { return (string, "", 0) }
            return (text(value), "", 0)
        case "set":
            let setting = try setting(), edits = values["add"] != nil || values["remove"] != nil
            guard positional.count == (edits ? 1 : 2) else {
                throw Usage(message: edits ? "use a value, or --add and --remove, not both" : "set needs a key and a value")
            }
            if edits && flags.contains("merge") { throw Usage(message: "--merge needs a value, not --add or --remove") }
            let changes = try change(prefs: prefs, store: store, context: context, inFile: setting.inFile) { state, context in
                let new = edits ? try edited(setting, setting.read(state), add: values["add"], remove: values["remove"], context)
                    : flags.contains("merge") ? try merged(setting, setting.read(state), positional[1], context)
                    : try setting.checked(setting.type.parse(positional[1]), context)
                setting.put(new, &state, context)
            }
            return (saidAfter(setting, changes), "", 0)
        case "reset":
            if flags.contains("all") {
                guard positional.isEmpty else { throw Usage(message: "use a key or --all, not both") }
                guard flags.contains("yes") else { throw Usage(message: "reset --all puts every setting back to its default; add --yes to do it (pullping settings export <file> keeps a copy)") }
                let changes = try change(prefs: prefs, store: store, context: context, inFile: true) { state, context in
                    // Nobody is signed up again for usage data, and an Open at Login the app has not reported stays alone.
                    for s in Setting.all where s.key != "app.usageData" && (s.key != Setting.openAtLogin || state.switches[DefaultsKey.openAtLogin] == true) {
                        s.reset(&state, context)
                    }
                }
                return (changes.lines.isEmpty ? "no changes" : changes.lines.joined(separator: "\n"), "", 0)
            }
            let setting = try setting()
            guard positional.count == 1 else { throw Usage(message: "reset takes one key") }
            return (saidAfter(setting, try change(prefs: prefs, store: store, context: context, inFile: setting.inFile) { setting.reset(&$0, $1) }), "", 0)
        case "export":
            guard positional.count <= 1 else { throw Usage(message: "export takes one file") }
            let state = try load(Setting.all)
            let (content, note) = SettingsFile.export(state)
            guard let file = positional.first, file != "-" else { return (content, note, 0) }
            let url = URL(fileURLWithPath: path(file, env: env))
            do { try Data((content + "\n").utf8).write(to: url, options: .atomic) } catch { throw Failure(message: "can't write \(url.path): \(error.localizedDescription)") }
            return ("Exported the settings, \(state.file.automations.filter { !$0.isHook }.count) rules and \(state.accounts.count) accounts to \(url.path).", note, 0)
        case "import":
            guard positional.count == 1 else { throw Usage(message: "import takes one file, or - for stdin") }
            let file = try SettingsFile(contents(positional[0], option: "the file", env: env))  // before the lock: stdin may take its time
            if flags.contains("replace-rules") && file.rules == nil { throw Usage(message: "--replace-rules: the file has no rules") }
            var notes: [String] = []
            let dry = flags.contains("dry-run")
            let changes = try change(prefs: prefs, store: store, context: context, inFile: true, dryRun: dry) { state, context in
                notes = try file.apply(to: &state, replaceRules: flags.contains("replace-rules"), context)
            }
            let lines = changes.lines.isEmpty ? ["no changes"] : changes.lines + (dry ? ["Dry run: nothing changed."] : [])
            return (lines.joined(separator: "\n"), notes.joined(separator: "\n"), 0)
        case "path":
            return ("""
                App settings: defaults domain \(Prefs.appDomain), key "\(DefaultsKey.settings)" (JSON): ~/Library/Preferences/\(Prefs.appDomain).plist
                automations.*, handler.*, targets, prompts, background.*: \(store.url?.path ?? "memory")
                """, "", 0)
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown settings command '\(command)'")
        }
    }

    static func unknownSetting(_ key: String) -> String {
        "no setting \(key)" + (Setting.nearest(key).map { "; did you mean \($0)?" } ?? "") + " (pullping settings list)"
    }

    /// One JSON line.
    static func text(_ value: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    /// `text`, cut in lists and change lines.
    static func short(_ value: Any) -> String {
        let line = text(value)
        return line.count > 160 ? "\(line.prefix(150))… (\(line.count) characters)" : line
    }

    /// The value as lists and change lines show it. The topic is the password of a public ntfy topic: only `get ntfyTopic` prints it.
    static func shown(_ setting: Setting, _ state: ConfigState) -> Any {
        let value = setting.read(state)
        return setting.key == "ntfyTopic" ? maskedTopic(value as? String ?? "") : value
    }

    private static func describe(_ s: Setting, _ state: ConfigState) -> String {
        let value = s.read(state), standard = s.type.same(value, s.defaultValue)
        return "\(standard ? " " : "*") \(s.key) = \(short(shown(s, state)))\n      \(s.help)\n      \(standard ? "" : "default: \(short(s.defaultValue)) · ")allowed: \(s.type.allowed)"
    }

    /// `set` and `reset`: the value, then what else changed with it (rules whose target is gone).
    private static func saidAfter(_ setting: Setting, _ changes: Changes) -> String {
        let value = setting.key == Setting.openAtLogin ? changes.queued.map { "\($0) (queued: PullPing does it at once, or at its next launch)" } : nil
        return (["\(setting.key) = \(value ?? text(setting.read(changes.state)))"] + changes.lines.filter { !$0.hasPrefix("\(setting.key): ") }).joined(separator: "\n")
    }

    /// `--merge`: the given entries on top of the stored ones.
    private static func merged(_ setting: Setting, _ old: Any, _ raw: String, _ context: SettingContext) throws -> Any {
        guard case .map = setting.type, let given = setting.type.parse(raw) as? [String: Any] else { throw Usage(message: "--merge needs an object setting and a JSON object") }
        let add = try setting.checked(given, context) as? [String: Any] ?? [:]
        return without(old as? [String: Any] ?? [:], Array(add.keys)).merging(add) { $1 }
    }

    private static func without(_ object: [String: Any], _ keys: [String]) -> [String: Any] {
        object.filter { entry in !keys.contains { $0.caseInsensitiveCompare(entry.key) == .orderedSame } }
    }

    /// `--add` and `--remove`. Removing something that isn't there is fine when it could have been.
    private static func edited(_ setting: Setting, _ old: Any, add: String?, remove: String?, _ context: SettingContext) throws -> Any {
        if case .map(_, let key, _) = setting.type, add == nil, let remove {
            let object = old as? [String: Any] ?? [:]
            let names = list(remove)
            for name in names where without(object, [name]).count == object.count {
                do { _ = try key(name, context) } catch { throw Failure(message: "\(setting.key): \(error.localizedDescription)") }
            }
            return without(object, names)
        }
        guard setting.type.isList else {
            throw Usage(message: add == nil ? "--remove needs a list or object setting" : "--add needs a list setting (an object setting takes --merge)")
        }
        func items(_ raw: String?) -> [String] { raw.map { (setting.type.parse($0) as? [Any] ?? []).map { $0 as? String ?? text($0) } } ?? [] }
        var result = old as? [String] ?? []
        if case .names(let options) = setting.type, result == ["all"], remove != nil { result = options.filter { $0 != "all" } }
        for item in items(remove) {
            let before = result.count
            result.removeAll { $0.caseInsensitiveCompare(item) == .orderedSame }
            if result.count == before { _ = try setting.naming { try setting.type.check([item], context) } }  // a typo, or not there
        }
        // Only the new ones: a folder in the list may be gone from the disk by now.
        let added = try setting.naming { try setting.type.check(items(add), context) } as? [String] ?? []
        return try setting.naming { try setting.settled(result + added.filter { !result.contains($0) }) }
    }

    // MARK: One change, all or nothing

    struct Changes {
        /// "key: old → new", then rules and accounts.
        var lines: [String]
        var state: ConfigState
        /// Open at Login: what the app was asked for.
        var queued: Bool?
    }

    /// Read, change on a copy, check, write, all inside both locks (`settings.lock`, then `automations.lock`): the app's saves take
    /// the same ones, so neither side's change is lost. An error from `body` writes nothing.
    static func change(prefs: Prefs, store: AutomationStore, context: SettingContext, inFile: Bool, dryRun: Bool = false,
                       _ body: (inout ConfigState, SettingContext) throws -> Void) throws -> Changes {
        try prefs.locked {
            var request: URL?
            func apply(_ file: AutomationFile) throws -> Changes {
                let before = ConfigState(prefs: prefs, file: file)
                var state = before, context = context
                let used = Set(file.targets.map(\.launcher)), installed = context.installed
                context.installed = { used.contains($0) || installed($0) }
                try body(&state, context)
                try state.settle(from: before)
                state.file.mirrorTargets()
                var result = Changes(lines: SettingsFile.changes(before, state), state: state, queued: nil)
                let login = state.switches[DefaultsKey.openAtLogin]
                if login != before.switches[DefaultsKey.openAtLogin] { result.queued = login }
                // The app's to do; its answer comes back in the defaults key.
                if !dryRun, let login = result.queued {
                    request = try StateRequest(action: .openAtLogin, target: login ? "on" : "off", at: context.now, by: context.by).enqueue(in: StateRequest.directory(context.env))
                    prefs.changed = true
                }
                return result
            }
            guard !dryRun else {
                let file = inFile ? store.load() : AutomationFile()
                if let failure = store.failure { throw Failure(message: failure) }
                return try apply(file)
            }
            let result = inFile ? try store.mutate { file in
                Result {
                    let result = try apply(file)
                    file = result.state.file
                    return result
                }
            }.get() : try apply(AutomationFile())
            if let failure = store.failure {
                if let request { try? FileManager.default.removeItem(at: request) }
                throw Failure(message: failure)
            }
            try result.state.save(to: prefs)
            return result
        }
    }

    /// "team-…": up to a first "-" within 10 characters, else the first 3 characters, then "…"; empty stays empty.
    static func maskedTopic(_ topic: String) -> String {
        guard !topic.isEmpty else { return topic }
        let head = topic.prefix(10).firstIndex(of: "-").map { topic[...$0] } ?? topic.prefix(3)
        return head + "…"
    }

    static func accounts(_ command: String, _ args: [String], prefs: Prefs) throws -> String {
        let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
        switch command {
        case "list":
            try noArguments(positional)
            let list = prefs.accounts
            // Never the keychain service names or tokens.
            let rows = list.map { ["id": $0.id.uuidString.lowercased(), "login": $0.login, "name": $0.label, "kind": $0.authKind.rawValue, "enabled": $0.enabled] as [String: Any] }
            if flags.contains("json") { return json(rows) }
            guard !list.isEmpty else { return "No accounts." }
            return list.map { [$0.login, $0.authKind.rawValue, $0.enabled ? "on" : "off", $0.label].joined(separator: "  ").trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case "enable", "disable":
            guard positional.count == 1, let login = positional.first else { throw Usage(message: "\(command) needs one login") }
            try prefs.locked {
                var list = prefs.accounts
                let hits = list.indices.filter { list[$0].login.lowercased() == login.lowercased() }
                guard !hits.isEmpty else { throw Failure(message: "no account \(login) (pullping accounts list)") }
                for i in hits { list[i].enabled = command == "enable" }
                prefs.set(DefaultsKey.accounts, try JSONEncoder().encode(list))
            }
            return "\(login): \(command == "enable" ? "on" : "off")"
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown accounts command '\(command)'")
        }
    }

    /// `repos watch|unwatch`: the list and the level in one change, then what is followed there.
    private static func watch(_ raw: String, on: Bool, everything: Bool, prefs: Prefs, store: AutomationStore, env: [String: String], now: Date) throws -> String {
        let parsed = IssueWatch.parse(raw)
        guard parsed.patterns.count == 1, parsed.rejected.isEmpty, let repo = parsed.patterns.first else { throw Usage(message: "expected owner/name or owner/*, got \(raw)") }
        let context = SettingContext(env: env, now: now, by: "", installed: { _ in true })
        let changes = try change(prefs: prefs, store: store, context: context, inFile: false) { state, context in
            for (key, add) in [("watchedIssueRepos", on), ("everythingRepos", on && everything)] {
                let setting = Setting.byKey[key]!
                setting.put(try edited(setting, setting.read(state), add: add ? repo : nil, remove: add ? nil : repo, context), &state, context)
            }
        }
        guard on else { return changes.lines.isEmpty ? "\(repo) was not watched." : "No longer watching \(repo)." }
        let settings = prefs.settings
        let kinds = [("issues", settings.trackIssues, "trackIssues"), ("pull requests", settings.trackPullRequests, "trackPullRequests"),
                     ("discussions", settings.trackDiscussions, "trackDiscussions")]
        let followed = kinds.filter(\.1).map(\.0), off = kinds.filter { !$0.1 }
        var lines = ["Watching \(repo): \(everything ? "every event ticked for it" : "what is new"), on \(followed.isEmpty ? "nothing yet" : followed.joined(separator: " and "))."]
        lines += off.map { "note: \($0.0) are not followed (pullping settings set \($0.2) true)" }
        if settings.excludedIssueRepos.contains(repo) { lines.append("note: \(repo) is in Excluded Repositories, which wins (pullping repos include \(repo))") }
        return lines.joined(separator: "\n")
    }

    /// `pr …` and `repos mute|unmute`: queued (`StateRequest`); `repos exclude|include`: the setting.
    static func queue(_ group: String, _ command: String, _ args: [String], prefs: Prefs, store: AutomationStore, env: [String: String], now: Date,
                      state: () -> TrackedState, appRunning: () -> Bool) throws -> String {
        let (values, flags, positional) = try parse(args, options: ["by"], flags: group == "repos" && command == "watch" ? ["everything"] : [])
        if ["--help", "help"].contains(command) { throw HelpRequested() }
        if group == "repos", ["watch", "unwatch"].contains(command) {
            guard positional.count == 1 else { throw Usage(message: "\(command) needs one owner/name or owner/*") }
            return try watch(positional[0], on: command == "watch", everything: flags.contains("everything"), prefs: prefs, store: store, env: env, now: now)
        }
        guard let target = positional.first else { throw Usage(message: "\(command) needs \(group == "pr" ? "a pull request" : "a repository")") }
        var request: StateRequest
        if group == "repos" {
            guard LaunchPlanner.isValidRepo(target), positional.count == 1 else { throw Usage(message: "expected one owner/name, got \(positional.joined(separator: " "))") }
            switch command {
            case "mute", "unmute": request = StateRequest(action: command == "mute" ? .muteRepo : .unmuteRepo, target: target.lowercased(), at: now)
            case "exclude", "include":
                return try settings("set", ["excludedIssueRepos", command == "exclude" ? "--add" : "--remove", target], prefs: prefs, store: store, env: env, now: now,
                                    installed: { _ in true }).output
            default: throw Usage(message: "unknown repos command '\(command)'")
            }
        } else {
            let actions: [String: StateRequest.Action] = ["mute": .mute, "unmute": .unmute, "snooze": .snooze, "read": .read,
                                                              "dismiss": .dismiss, "undismiss": .undismiss, "hide": .dismiss, "unhide": .undismiss]  // hide: its name before 0.16.0
            guard let action = actions[command] else { throw Usage(message: "unknown pr command '\(command)'") }
            guard let ref = parseRef(target) else { throw Usage(message: "expected a pull request, issue or discussion URL or owner/repo#number, got \(target)") }
            let snooze = action == .snooze ? positional.dropFirst().first : nil
            guard positional.count == (action == .snooze ? 2 : 1), snooze.map(StateRequest.snoozeWords.contains) ?? true else {
                throw Usage(message: action == .snooze ? "snooze needs <ref> 15m|1h|3h|tomorrow" : "\(command) takes one pull request")
            }
            request = StateRequest(action: action, target: ref.text, snooze: snooze, at: now)
            guard !request.ids(in: state()).isEmpty else { throw Failure(message: "\(request.target) is not tracked") }
        }
        request.by = values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? ""
        try request.enqueue(in: StateRequest.directory(env))
        prefs.changed = true
        let what = "\(group) \(command) \(request.target)\(request.snooze.map { " \($0)" } ?? "")"
        return appRunning() ? "Queued: \(what). PullPing applies it within 30 seconds."
                            : "Queued: \(what). PullPing is not running: it applies this at its next launch."
    }
}
