import XCTest
@testable import PullPingCore

/// A scratch configuration: preferences in memory, automations and requests in a folder of its own.
class SettingsCase: XCTestCase {
    var prefs = Prefs.memory()
    var store = AutomationStore(url: nil)
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("clones"), withIntermediateDirectories: true)
        prefs = Prefs.memory()
        store = AutomationStore(url: dir.appendingPathComponent("automations.json"), repair: false)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func run(_ line: String..., installed: @escaping (Launcher) -> Bool = { _ in true }) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(["settings"] + line, store: store, env: ["PULLPING_REQUESTS": dir.appendingPathComponent("requests").path, "HOME": dir.path, "PWD": dir.path],
                          now: t0, installed: installed, prefs: prefs)
    }

    var saved: AppSettings { prefs.settings }
    var flat: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(run("list", "--json").output.utf8))) as? [String: Any] ?? [:] }

    /// Refused: exit 1 (2 for a wrong command line), the reason, and nothing written anywhere.
    func refused(_ line: String..., says: String, status: Int32 = 1, file: StaticString = #filePath, at row: UInt = #line) {
        let before = flat as NSDictionary, bytes = try? Data(contentsOf: store.url!)
        let result = AutomationCLI.run(["settings"] + line, store: store, env: ["PULLPING_REQUESTS": dir.path + "/requests", "HOME": dir.path, "PWD": dir.path], now: t0, prefs: prefs)
        XCTAssertEqual(result.status, status, result.output, file: file, line: row)
        XCTAssertTrue(result.error.contains(says), result.error, file: file, line: row)
        XCTAssertEqual(flat as NSDictionary, before, file: file, line: row)
        XCTAssertEqual(try? Data(contentsOf: store.url!), bytes, file: file, line: row)
    }

    /// A valid value for every key that is not its default. A new setting needs one here.
    var samples: [String: String] {
        ["trackIssues": "false", "watchOwnedIssues": "false", "watchedIssueRepos": "octo-org/widgets,octo-org/*", "excludedIssueRepos": "octo-org/legacy",
         "everythingRepos": "octo-org/widgets", "everythingInMine": "true", "trackDiscussions": "true", "trackPullRequests": "true", "countBotIssues": "true", "notificationsEnabled": "false", "pausedUntil": t0.ISO8601Format(), "autoHideSeconds": "12", "playSound": "false",
         "needStyles": #"{"mentioned":"off"}"#, "updateKinds": "merged,closed", "updateKindsByRepo": #"{"octo-org/widgets":["merged"],"octo-org/*":[]}"#,
         "ignoreBots": "true", "reminderMinutes": "0", "alertStyles": #"{"review":"capsule"}"#, "groupRows": "alwaysExpanded", "app.menuBarIcon": "false",
         "badgeMode": "allUnread", "badgeReasons": "to review", "menuBarDot": "false", "ntfyServer": "https://ntfy.example.org", "ntfyTopic": "team-prs",
         "phoneMine": "merged", "phoneOthers": "reviewRequested,mentioned", "pollIntervalMinutes": "5", "app.openAtLogin": "true", "inboxLayout": "perAccount",
         "markReadSeconds": "-1", "retentionDays": "7", "activityDays": "90", "singleKeyShortcuts": "false", "app.usageData": "false", "app.updateChecks": "false",
         "app.updateInstall": "true", "automations.enabled": "false", "automations.focus": "show", "autoRunsPerPoll": "5",
         "automations.folders": "~/clones,\(dir.path)", "automations.fallback": "~/clones", "automations.repos": #"{"octo-org/widgets":"~/clones"}"#,
         "targets": #"[{"id":"mine","name":"Mine","launcher":"custom","customCommand":"open {script}"},{"id":"terminal","launcher":"terminal"}]"#,
         "prompts": #"{"review":"Be brief."}"#, "handler.enabled": "true", "handler.kinds": "ciFailed,comment", "handler.appliesTo": "discussions,issues", "handler.agent": "codex", "handler.command": "my-codex",
         "handler.cwd": "{main_dir}", "handler.prompt": "Look at {pr_url}.\n{task}", "handler.findSessions": "true", "sessionCleanup": "false",
         "sessionCleanupDays": "30", "background.enabled": "true", "background.dailyCap": "7",
         "handler.limits.maxRunsPerPR": "6", "handler.limits.hoursWaiting": "5", "handler.limits.backgroundMinutes": "4"]
            .merging(Limit.allCases.map { ("limits.\($0.rawValue)", $0 == .maxRunsPerPR ? "none" : "7") }) { $1 }
    }

    /// Every setting on its sample, as the app would have it once it did Open at Login.
    func setEverything() {
        for s in Setting.all {
            let result = run("set", s.key, samples[s.key] ?? "")
            XCTAssertEqual(result.status, 0, "\(s.key): \(result.error)")
        }
        prefs.set(DefaultsKey.openAtLogin, true)
    }
}

final class SettingsCatalogTests: SettingsCase {
    func testEveryKeyRoundTripsThroughGetExportResetAndImport() throws {
        XCTAssertEqual(Set(samples.keys), Set(Setting.all.map(\.key)), "every setting has a sample")
        let defaults = flat
        for s in Setting.all { XCTAssertTrue(s.type.same(s.defaultValue, defaults[s.key]!) || s.key == "app.openAtLogin", "\(s.key) starts at its default") }
        setEverything()
        let set = flat
        for s in Setting.all {
            XCTAssertFalse(s.type.same(set[s.key]!, s.defaultValue), "\(s.key): the sample is the default")
            // What get prints is what set takes.
            let got = run("get", s.key, "--json")
            XCTAssertEqual(got.status, 0)
            XCTAssertEqual(run("set", s.key, got.output).status, 0, "\(s.key): \(run("set", s.key, got.output).error)")
            XCTAssertEqual(flat as NSDictionary, set as NSDictionary, s.key)
        }
        let file = dir.appendingPathComponent("copy.json")
        XCTAssertEqual(run("export", file.path).status, 0)
        XCTAssertEqual(run("import", file.path).output, "no changes")
        XCTAssertEqual(run("reset", "--all", "--yes").status, 0)
        prefs.set(DefaultsKey.openAtLogin, false)
        XCTAssertEqual(prefs.flag("usageDataEnabled"), false, "a user who said no to usage data is not signed up again")
        prefs.set("usageDataEnabled", true)
        for s in Setting.all { XCTAssertTrue(s.type.same(s.defaultValue, flat[s.key]!), "\(s.key) is back at its default: \(flat[s.key]!)") }
        XCTAssertEqual(run("reset", "--all", "--yes").output, "no changes")

        let back = run("import", file.path)
        XCTAssertEqual(back.status, 0, back.error)
        prefs.set(DefaultsKey.openAtLogin, true)
        var expected = set
        expected["ntfyTopic"] = ""  // never in an export
        XCTAssertEqual(flat as NSDictionary, expected as NSDictionary)
        XCTAssertEqual(back.output.split(separator: "\n").count, Setting.all.count - 1, "one line for each")
        XCTAssertEqual(run("import", file.path).output, "no changes")
    }

    func testListsAreReadableAndTheFlatJSONKeepsItsShape() throws {
        run("set", "updateKinds", "merged")
        let list = run("list").output
        for s in Setting.all { XCTAssertTrue(list.contains(" \(s.key) = "), s.key) }
        XCTAssertTrue(list.contains("""
            * updateKinds = ["merged"]
                  \(Setting.byKey["updateKinds"]!.help)
                  default: ["discussionOpened"
            """), list)
        XCTAssertTrue(list.contains("Not here:"))
        XCTAssertTrue(list.contains("  ignoreBots = false\n"))
        XCTAssertEqual(flat["pollIntervalMinutes"] as? Int, 3, "key → value, as released")
        XCTAssertEqual(flat["updateKinds"] as? [String], ["merged"])
        XCTAssertTrue(flat["pausedUntil"] is NSNull)

        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(run("describe", "--json").output.utf8)) as? [String: [String: Any]])
        XCTAssertEqual(Set(all.keys), Set(Setting.all.map(\.key)))
        XCTAssertTrue(all.values.allSatisfy { Set($0.keys) == ["value", "default", "allowed", "type", "help"] && !($0["help"] as! String).isEmpty })
        XCTAssertEqual(all["updateKinds"]?["allowed"] as? [String], UpdateRules.choices.map(\.rawValue))
        XCTAssertEqual(all["reminderMinutes"]?["allowed"] as? [Int], AppSettings.reminderOptions)
        XCTAssertEqual((all["background.dailyCap"]?["allowed"] as? [String: Int]), ["min": 1, "max": 1000])
        XCTAssertEqual(run("describe", "ignoreBots").output, "  ignoreBots = false\n      \(Setting.byKey["ignoreBots"]!.help)\n      allowed: true or false")
        for s in Setting.all { XCTAssertLessThan(s.help.count, 260, s.key) }
    }

    func testRefusalsSayWhyAndChangeNothing() {
        setEverything()
        refused("set", "ignorBots", "true", says: "no setting ignorBots; did you mean ignoreBots?")
        refused("get", "menuBarIcon", says: "did you mean app.menuBarIcon?")
        refused("set", "zzzzzzzzzzzz", "1", says: "no setting zzzzzzzzzzzz (pullping settings list)")
        refused("set", "ignoreBots", "1", says: "ignoreBots: must be true or false, got 1; nothing changed")
        refused("set", "pollIntervalMinutes", "true", says: "expected a number")
        refused("set", "pollIntervalMinutes", "4", says: "must be one of 1, 2, 3, 5, 10, 15")
        refused("set", "background.dailyCap", "1001", says: "must be 1 to 1000, got 1001")
        refused("set", "badgeMode", "some", says: "must be one of needsMe, allUnread, off")
        refused("set", "updateKinds", "merged,mentioned", says: "unknown value mentioned; allowed: discussionOpened, pullOpened, comment")
        refused("set", "updateKinds", "[1]", says: "expected a list of text")
        refused("set", "updateKinds", "--add", "merge", says: "unknown value merge")
        refused("set", "updateKinds", "--remove", "merge", says: "unknown value merge")
        refused("set", "watchedIssueRepos", "octo-org", says: "bad repository octo-org: expected owner/name or owner/*")
        refused("set", "excludedIssueRepos", "octo-org/*", says: "bad repository octo-org/*: expected owner/name")
        refused("set", "watchedIssueRepos", (0...20).map { "octo-org/r\($0)" }.joined(separator: ","), says: "at most 20 entries, got 21")
        refused("set", "watchedIssueRepos", "--add", (0..<19).map { "octo-org/r\($0)" }.joined(separator: ","), says: "at most 20 entries, got 21")
        refused("set", "updateKindsByRepo", #"{"octo-org":["merged"]}"#, says: "bad repository octo-org")
        refused("set", "updateKindsByRepo", #"{"octo-org/widgets":["mentioned"]}"#, "--merge", says: "octo-org/widgets: unknown value mentioned")
        refused("set", "updateKindsByRepo", "merged", says: "expected a JSON object")
        refused("set", "needStyles", #"{"mentioned":"loud"}"#, "--merge", says: "mentioned: must be one of off, banner, alert")
        refused("set", "needStyles", #"{"waiting for your reply":"alert"}"#, "--merge", says: "unknown entry waiting for your reply")
        refused("set", "alertStyles", #"{"review":"digest"}"#, says: "must be one of hairline, capsule, island")
        for bad in ["ntfy.sh", "ftp://ntfy.sh", "https://", "https://me:secret@ntfy.example.org"] { refused("set", "ntfyServer", bad, says: "not an http or https address") }
        refused("set", "ntfyTopic", "two words", says: "only letters, digits")
        refused("set", "pausedUntil", "soon", says: "ISO 8601")
        refused("set", "automations.folders", "--add", "/nowhere/at/all", says: "not an existing folder")
        refused("set", "handler.kinds", "[]", says: "needs at least one kind, or all")
        refused("set", "handler.appliesTo", "[]", says: "needs at least one of involved, watched, issues, discussions")
        refused("set", "handler.prompt", " ", says: "the text is empty")
        refused("set", "prompts", #"{"review":""}"#, "--merge", says: "review: the text is empty")
        refused("set", "prompts", "--remove", "reviews", says: "unknown entry reviews")
        refused("set", "targets", "[]", says: "needs 1 to 5 targets")
        refused("set", "targets", #"[{"id":"a","launcher":"terminal"},{"id":"a","launcher":"terminal"}]"#, says: "two targets with the id a")
        refused("set", "targets", #"[{"id":"a","launcher":"custom"}]"#, says: "needs a customCommand")
        refused("set", "targets", #"[{"id":"a","launcher":"terminal","reuse":true}]"#, says: "a target has no reuse")
        refused("reset", "--all", says: "add --yes", status: 2)
        refused("set", "ignoreBots", "--add", "x", says: "--add needs a list setting", status: 2)
        refused("set", "updateKinds", "merged", "--add", "closed", says: "not both", status: 2)
        XCTAssertTrue(run("set", "targets", #"[{"id":"g","launcher":"ghostty"}]"#, installed: { $0 != .ghostty }).error.contains("Ghostty is not installed"))
    }

    /// A level belongs to an entry of the watch list: none without one, and it goes with it.
    func testALevelNeedsItsRepository() {
        refused("set", "everythingRepos", "octo-org/widgets", says: "octo-org/widgets is not in watchedIssueRepos (pullping repos watch octo-org/widgets --everything does both)")
        run("set", "watchedIssueRepos", "octo-org/widgets,octo-org/*")
        XCTAssertEqual(run("set", "everythingRepos", "Octo-Org/Widgets").output, #"everythingRepos = ["octo-org/widgets"]"#)
        XCTAssertEqual(run("set", "watchedIssueRepos", "--remove", "octo-org/widgets").output,
                       #"watchedIssueRepos = ["octo-org/*"]"# + "\n" + #"everythingRepos: ["octo-org/widgets"] → []"#)
        run("set", "watchedIssueRepos", "--add", "octo-org/widgets")
        XCTAssertEqual(saved.everythingRepos, [], "watched again: at New Items")
    }

    func testListsAndObjectsChangeInPart() {
        XCTAssertEqual(run("set", "updateKinds", "closed, merged").output, #"updateKinds = ["merged","closed"]"#)
        XCTAssertEqual(run("set", "updateKinds", "--add", "comment,merged", "--remove", "closed").output, #"updateKinds = ["comment","merged"]"#)
        XCTAssertEqual(run("set", "updateKinds", "--remove", "answered").status, 0, "a valid kind that isn't there")
        XCTAssertEqual(run("set", "updateKinds", "").output, "updateKinds = []")
        XCTAssertEqual(run("set", "updateKindsByRepo", #"{"Octo-Org/Widgets":["merged"],"octo-org/*":[]}"#, "--merge").status, 0)
        XCTAssertEqual(run("set", "updateKindsByRepo", #"{"octo-org/WIDGETS":["closed"]}"#, "--merge").status, 0)
        XCTAssertEqual(saved.updateKindsByRepo, ["octo-org/widgets": [.closed], "octo-org/*": []])
        XCTAssertEqual(run("set", "updateKindsByRepo", "--remove", "Octo-Org/Widgets").status, 0)
        XCTAssertEqual(saved.updateKindsByRepo, ["octo-org/*": []])
        run("set", "watchedIssueRepos", "Octo-Org/Widgets")
        XCTAssertEqual(run("set", "watchedIssueRepos", "--add", "octo-org/widgets,octo-org/api").output, #"watchedIssueRepos = ["octo-org/widgets","octo-org/api"]"#)
        XCTAssertEqual(run("set", "handler.kinds", "all").output, #"handler.kinds = ["all"]"#)
        XCTAssertEqual(store.load().handler.kinds, [])
        run("set", "handler.kinds", "--remove", "merged")
        XCTAssertEqual(store.load().handler.kinds, Set(AutomationCLI.kinds).subtracting([.merged]))
        XCTAssertEqual(run("set", "badgeReasons", "to review").output, #"badgeReasons = ["to review","reminder due"]"#, "a reminder always counts")
        // The order of the folders is theirs.
        run("set", "automations.folders", "\(dir.path),~/clones")
        XCTAssertEqual(run("set", "automations.folders", "~/clones,\(dir.path)").status, 0)
        XCTAssertEqual(store.load().repoFolders.roots, ["~/clones", dir.path])
        // Text stays text.
        run("set", "handler.command", "42")
        XCTAssertEqual(store.load().handler.agentCommand, "42")
    }

    /// The commands that were there before write the same storage.
    func testTheOtherCommandsAndSettingsAgree() {
        func other(_ line: String...) { XCTAssertEqual(AutomationCLI.run(line, store: store, env: ["HOME": dir.path], now: t0, prefs: prefs).status, 0, line.joined(separator: " ")) }
        other("automations", "off")
        other("automations", "focus", "show")
        other("automations", "folders", "add", dir.path)
        other("handler", "set", "--on", "comment", "--find-sessions", "on")
        other("background", "set", "--daily-cap", "9")
        other("prompts", "set", "review", "--text", "Short.")
        other("repos", "exclude", "Octo-Org/Legacy")
        XCTAssertEqual(flat["automations.enabled"] as? Bool, false)
        XCTAssertEqual(flat["automations.focus"] as? String, "show")
        XCTAssertEqual(flat["automations.folders"] as? [String], ["~/Code", dir.path])
        XCTAssertEqual(flat["handler.kinds"] as? [String], ["comment"])
        XCTAssertEqual(flat["handler.findSessions"] as? Bool, true)
        XCTAssertEqual(flat["background.dailyCap"] as? Int, 9)
        XCTAssertEqual(flat["prompts"] as? [String: String], ["review": "Short."])
        XCTAssertEqual(flat["excludedIssueRepos"] as? [String], ["octo-org/legacy"])
    }

    func testProvenanceAndTheAppsNotices() {
        run("set", "handler.enabled", "true", "--by", "an agent")
        XCTAssertEqual([store.load().handler.source, store.load().handler.by], ["cli", "an agent"])
        run("set", "background.enabled", "true", "--by", "an agent")
        XCTAssertEqual(store.load().background.turnedOnBy, "an agent", "the app tells the user")
        run("set", "background.enabled", "false")
        XCTAssertNil(store.load().background.turnedOnBy)
        // Only the app can ask macOS: queued, and never written as if it had happened.
        XCTAssertEqual(run("set", "app.openAtLogin", "true").output, "app.openAtLogin = true (queued: PullPing does it at once, or at its next launch)")
        XCTAssertNil(prefs.flag(DefaultsKey.openAtLogin))
        let queued = StateRequest.pending(in: dir.appendingPathComponent("requests")).map(\.request)
        XCTAssertEqual(queued.map(\.action), [.openAtLogin])
        XCTAssertEqual(queued.map(\.target), ["on"])
        XCTAssertTrue(prefs.changed)
    }

    /// A target that goes takes no rule with it: its rules use the default, and the command says so.
    func testRulesOfAGoneTargetUseTheDefault() {
        run("set", "targets", samples["targets"]!)
        var rule = Automation(name: "CI", kinds: [.ciFailed], workingDirectory: "{repo_dir}", createdAt: t0)
        rule.target = "mine"
        store.mutate { $0.automations = [rule] }
        let output = run("set", "targets", #"[{"id":"terminal","launcher":"terminal"}]"#).output
        XCTAssertNil(store.load().automations[0].target)
        XCTAssertTrue(output.contains(#"CI, target: "mine" → null"#), output)
    }

    func testNoSecretInAnyOutput() throws {
        let token = "ghp_FAKEtoken0123456789", topic = "private-topic-name"
        var account = Account(login: "alice")
        account.tokenService = token
        var settings = AppSettings()
        settings.ntfyTopic = topic
        settings.ntfyServer = "https://me:\(token)@ntfy.example.org"  // typed into Settings before the check
        prefs = Prefs.memory([DefaultsKey.accounts: try JSONEncoder().encode([account]), DefaultsKey.settings: try JSONEncoder().encode(settings),
                              "ntfyToken": token, Keychain.ntfyTokenService: token])
        store.mutate {
            $0.sessions = [SessionLink(pr: PRRef(repo: "octo-org/widgets", number: 1), agent: .claude, sessionID: token, cwd: "/", setAt: t0, source: "cli", by: token)]
            var hook = Automation(name: token, kinds: [.comment], workingDirectory: "/", createdAt: t0)
            hook.pr = PRRef(repo: "octo-org/widgets", number: 1)
            var rule = Automation(name: "R", kinds: [.comment], workingDirectory: "/", createdAt: t0)
            (rule.by, rule.sessionID) = (token, token)
            $0.automations = [hook, rule]
            $0.handler.by = token
        }
        let file = dir.appendingPathComponent("copy.json")
        let outputs = [run("list"), run("list", "--json"), run("describe"), run("describe", "--json"), run("export"), run("export", file.path), run("import", file.path, "--dry-run"),
                       run("get", "ntfyServer"), run("reset", "--all", "--yes"), run("path"), AutomationCLI.run(["accounts", "list", "--json"], store: store, env: [:], now: t0, prefs: prefs)]
        for (i, o) in outputs.enumerated() {
            XCTAssertEqual(o.status, 0, o.error)
            for text in [o.output, o.error] {
                XCTAssertFalse(text.contains(token), "output \(i) has the token")
                XCTAssertFalse(text.contains(topic), "output \(i) has the topic")
            }
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains(token) || text.contains(topic))
        XCTAssertTrue(outputs[4].error.contains("Left out: ntfyTopic") && text.contains("leftOut"), outputs[4].error)
    }

    // MARK: The app at the same time

    /// The app changes one setting while the command changes another, for every pair of neighbours in the list: both stay.
    func testAnAppSaveKeepsAnOutsideChangeOfEveryKey() throws {
        let keys = Setting.all.filter { $0.covers[0].hasPrefix("AppSettings.") }.map(\.key)
        func with(_ key: String, _ settings: AppSettings) throws -> AppSettings {
            let p = Prefs.memory([DefaultsKey.settings: try JSONEncoder().encode(settings)])
            let result = AutomationCLI.run(["settings", "set", key, samples[key]!], store: store, env: [:], now: t0, prefs: p)
            XCTAssertEqual(result.status, 0, result.error)
            return p.settings
        }
        for (mine, theirs) in zip(keys, keys.dropFirst() + keys.prefix(1)) {
            var old = AppSettings()
            if [mine, theirs].contains("everythingRepos") { old.watchedIssueRepos = ["octo-org/widgets"] }  // a level needs its repository
            let app = try with(mine, old), disk = try with(theirs, old)
            prefs.set(DefaultsKey.settings, try JSONEncoder().encode(disk))
            prefs.save(app, was: old)
            XCTAssertEqual(prefs.settings, try with(theirs, app), "\(mine) in the app, \(theirs) from the command line")
        }
    }

    /// Objects merge entry by entry and lists value by value; the same entry on both sides takes the app's.
    func testObjectsAndListsMergeByEntry() {
        var old = AppSettings()
        old.updateKindsByRepo = ["octo-org/api": [.merged], "octo-org/old": [.merged]]
        old.watchedIssueRepos = ["octo-org/a", "octo-org/b"]
        var disk = old, app = old
        disk.needStyles[.mentioned] = .off
        disk.needStyles[.assigned] = .off
        app.needStyles[.toReview] = .banner
        app.needStyles[.assigned] = .banner
        disk.updateKindsByRepo["octo-org/widgets"] = [.closed]
        disk.updateKindsByRepo["octo-org/api"] = [.merged, .closed]
        app.updateKindsByRepo["octo-org/api"] = [.merged, .reopened]
        app.updateKindsByRepo["octo-org/old"] = nil
        disk.alertStyles = [.review: .capsule]
        app.alertStyles = [.fix: .hairline]
        disk.updateKinds.insert(.labeled)
        app.updateKinds.remove(.merged)
        disk.watchedIssueRepos = ["octo-org/b", "octo-org/c"]
        app.watchedIssueRepos = ["octo-org/a", "octo-org/b", "octo-org/d"]
        prefs.set(DefaultsKey.settings, try? JSONEncoder().encode(disk))
        prefs.save(app, was: old)
        let result = prefs.settings
        XCTAssertEqual([result.needStyle(.mentioned), result.needStyle(.toReview), result.needStyle(.assigned)], [.off, .banner, .banner])
        XCTAssertEqual(result.updateKindsByRepo, ["octo-org/widgets": [.closed], "octo-org/api": [.merged, .closed, .reopened]])
        XCTAssertEqual(result.alertStyles, [.review: .capsule, .fix: .hairline])
        XCTAssertEqual(result.updateKinds, UpdateRules.defaults.union([.labeled]).subtracting([.merged]))
        XCTAssertEqual(result.watchedIssueRepos, ["octo-org/b", "octo-org/c", "octo-org/d"])
        // The same account: its name in the app, its switch from the command line.
        let a = Account(login: "alice")
        var off = a, named = a
        off.enabled = false
        named.label = "Work"
        prefs.set(DefaultsKey.accounts, try? JSONEncoder().encode([off]))
        prefs.save([named], was: [a])
        XCTAssertEqual(prefs.accounts.map(\.enabled), [false])
        XCTAssertEqual(prefs.accounts.map(\.label), ["Work"])
    }

    /// Commands and app saves side by side on a real (throwaway) preferences domain and lock file: no change is lost.
    func testConcurrentWritersLoseNothing() throws {
        // A path as the domain: the preferences file is in the test's folder, not in ~/Library/Preferences.
        let domain = dir.appendingPathComponent("com.example.pullping-tests.\(UUID().uuidString)").path, lock = dir.appendingPathComponent("settings.lock")
        defer {
            CFPreferencesSetMultiple(nil, CFPreferencesCopyKeyList(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost), domain as CFString,
                                     kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        let file = store.url!, home = dir.path, n = 12
        DispatchQueue.concurrentPerform(iterations: n * 3) { i in
            let prefs = Prefs.domain(domain, lock: lock)
            func command(_ line: String...) {
                let result = AutomationCLI.run(line, store: AutomationStore(url: file, repair: false), env: ["HOME": home], now: t0, prefs: prefs)
                XCTAssertEqual(result.status, 0, result.error)
            }
            switch i % 3 {
            case 0: command("settings", "set", "updateKindsByRepo", "{\"octo-org/r\(i)\":[\"merged\"]}", "--merge")
            case 1: command("settings", "set", "automations.repos", "{\"octo-org/r\(i)\":\"~/clones\"}", "--merge")
            default:  // the app: adds one entry to what it loaded some time ago
                let old = AppSettings()
                var new = old
                new.updateKindsByRepo["octo-org/r\(i)"] = [.closed]
                prefs.save(new, was: old)
            }
        }
        let end = Prefs.domain(domain, lock: lock)
        XCTAssertEqual(end.settings.updateKindsByRepo.count, n * 2)
        XCTAssertEqual(store.load().repoFolders.overrides.count, n)
    }

    // MARK: Nothing forgotten

    /// "Type.property" and "defaults.key" that are no setting, and why.
    private static let notSettings: [String: String] = [
        "AppSettings.showMenuBarIcon": "saved for a downgrade only: the live switch is app.menuBarIcon",
        "AppSettings.styles": "saved for a downgrade only", "AppSettings.otherStyles": "saved for a downgrade only",
        "AutomationFile.version": "the file's format", "AutomationFile.automations": "the rules (exported) and hooks: commands of their own",
        "AutomationFile.runs": "history", "AutomationFile.handler": "its fields: handler.*", "AutomationFile.sessions": "links: pullping session",
        "AutomationFile.repoFolders": "its fields: automations.folders, fallback, repos", "AutomationFile.background": "its fields: background.*",
        "AutomationFile.queuedRuns": "state", "AutomationFile.waitingRuns": "state", "AutomationFile.stackRuns": "state", "AutomationFile.deliveries": "state",
        "AutomationFile.limitNotices": "state", "AutomationFile.failureNotices": "state", "AutomationFile.heads": "state",
        "Automation.id": "fixed on the handler", "Automation.name": "fixed on the handler", "Automation.createdAt": "fixed on the handler",
        "Automation.scope": "the handler's button is on every item", "Automation.repos": "the handler's button is on every item",
        "Automation.actors": "the handler's button is on every item", "Automation.myReview": "rules only", "Automation.mode": "the handler never runs by itself",
        "Automation.target": "the handler opens with the default target", "Automation.launcher": "mirrors the target", "Automation.customCommand": "mirrors the target",
        "Automation.pr": "hooks only", "Automation.sessionID": "a click picks the session", "Automation.maxRunsPerPR": "rules and hooks only: a click's own is in handler.limits.*", "Automation.defaults": "a copy of AutomationFile.limits in memory",
        "Automation.expiresAt": "hooks only", "Automation.source": "provenance", "Automation.by": "provenance", "Automation.autoNoticeAt": "state",
        "Automation.background": "rules only", "Automation.delayMinutes": "rules only: a click starts at once", "Automation.focus": "a click picks it on the button",
        "BackgroundSettings.turnedOnBy": "the app's notice",
        "LaunchTarget.id": "in targets", "LaunchTarget.name": "in targets", "LaunchTarget.launcher": "in targets", "LaunchTarget.customCommand": "in targets",
        "LaunchTarget.source": "provenance", "LaunchTarget.by": "provenance",
        "defaults.settings": "the AppSettings themselves", "defaults.accounts": "sign-in; pullping accounts switches them",
        "defaults.didShowWelcome": "shown once", "defaults.didShowWhatsNew070": "shown once", "defaults.settingsTab": "where the user was",
        "defaults.panelFilter": "where the user was", "defaults.panelAccount": "where the user was", "defaults.activitySeenAt": "what the user has seen",
        "defaults.postConfirmedLogins": "the user's own confirmation, in the app only",
        "defaults.guide.tourDue": "guide state", "defaults.guide.tourSeenVersion": "guide state", "defaults.guide.newsSeenVersion": "guide state",
        "defaults.guide.newsFrom": "guide state", "defaults.guide.autoOpenedAt": "guide state",
        "defaults.usageDataInstallID": "the report's random id", "defaults.usageDataCounts": "counters", "defaults.usageDataSentDay": "state",
        "defaults.usageDataFirstSeen": "state", "defaults.usageDataLastReport": "a copy of the last report", "defaults.usageDataRunning": "state",
        "defaults.supportInstallDate": "card state", "defaults.supportUpdatesPinged": "card state", "defaults.supportUpdatesQuiet": "card state",
        "defaults.supportPRsMerged": "card state", "defaults.supportAgentRuns": "card state", "defaults.supportPrompt": "card state",
        "defaults.feedbackPrompt": "card state", "defaults.feedbackEndpoint": "a developer's override",
        "defaults.SUSkippedVersion": "Sparkle's state", "defaults.SUSkippedMajorVersion": "Sparkle's state",
    ]

    private func missing(_ names: Set<String>) -> [String] {
        names.subtracting(Setting.all.flatMap(\.covers)).subtracting(Self.notSettings.keys).sorted()
    }

    private func properties(_ value: Any) -> [String] {
        Mirror(reflecting: value).children.compactMap(\.label).map { "\(type(of: value))." + ($0.hasPrefix("_") ? String($0.dropFirst()) : $0) }
    }

    /// Defaults keys a source text names: `forKey: "…"`, `@AppStorage("…")`, `static let …Key = "…"`, Sparkle's `"SU…"`.
    private func defaultsKeys(_ source: String) -> Set<String> {
        let patterns = [#/forKey: "([^"\\]+)"/#, #/@AppStorage\("([^"]+)"/#, #/static let \w*[kK]ey = "([^"]+)"/#, #/"(SU[A-Z]\w+)"/#]
        return Set(patterns.flatMap { source.matches(of: $0).map { String($0.1) } }.filter { $0 != "supportPulse" })  // a CALayer animation
    }

    func testEveryStoredPropertyAndDefaultsKeyIsASettingOrSaysWhyNot() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var names = Set(([AppSettings(), AutomationFile(), Automation.defaultHandler(), BackgroundSettings(), RepoFolders(),
                         LaunchTarget(id: "x", name: "", launcher: .terminal)] as [Any]).flatMap { properties($0) })
        XCTAssertGreaterThan(names.count, 90)
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("PullPing"), includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            names.formUnion(defaultsKeys(try String(contentsOf: file, encoding: .utf8)).map { "defaults.\($0)" })
        }
        let core = try String(contentsOf: root.appendingPathComponent("PullPingCore/Settings.swift"), encoding: .utf8)
        let keys = core[try XCTUnwrap(core.range(of: "public enum DefaultsKey {")).upperBound...].matches(of: #/static let \w+ = "([^"]+)"/#).map { String($0.1) }
        XCTAssertGreaterThan(keys.count, 8)
        names.formUnion(keys.map { "defaults.\($0)" })
        XCTAssertEqual(missing(names), [], "add these to Setting.catalog (or, with a reason, to notSettings)")
        // Both lists only name what exists, and nothing twice.
        XCTAssertEqual(Set(Setting.all.flatMap(\.covers)).union(Self.notSettings.keys).subtracting(names), [])
        XCTAssertEqual(Set(Setting.all.flatMap(\.covers)).intersection(Self.notSettings.keys), [])
        XCTAssertEqual(Set(Setting.all.flatMap(\.covers).filter { $0.hasPrefix("defaults.") }), Set(Setting.switchKeys.map { "defaults.\($0)" }))
    }

    func testTheCheckCatchesAForgottenOne() {
        struct AppSettings { var ignoreBots = false, brandNew = 1 }
        XCTAssertEqual(missing(Set(properties(AppSettings()))), ["AppSettings.brandNew"])
        let source = #"@AppStorage("newSwitch") var a = true; UserDefaults.standard.bool(forKey: "otherSwitch"); private static let thirdKey = "third"; flag("SUNewThing")"#
        XCTAssertEqual(missing(Set(defaultsKeys(source).map { "defaults.\($0)" })), ["defaults.SUNewThing", "defaults.newSwitch", "defaults.otherSwitch", "defaults.third"])
    }
}
