import XCTest
@testable import PullPingCore

/// Upgrade from 0.14.1 (scenarios V-01, V-03 to V-06): old settings, rules and state keep working. Fixtures are in 0.14.1's
/// shape with made-up values.
final class UpgradeQATests: QACase {
    static let account = Account(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, login: me)

    func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func pretty(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data(), as: UTF8.self)
    }

    // MARK: V-01

    /// Every stored key of 0.14.1's `AppSettings`.
    static let keys014: Set = ["pollIntervalMinutes", "retentionDays", "reminderMinutes", "autoHideSeconds", "playSound", "notificationsEnabled", "showMenuBarIcon",
                               "needStyles", "styles", "otherStyles", "inboxLayout", "badgeMode", "badgeReasons", "menuBarDot", "pausedUntil", "ntfyServer", "ntfyTopic",
                               "phoneMine", "phoneOthers", "trackIssues", "watchOwnedIssues", "watchedIssueRepos", "excludedIssueRepos", "activityDays", "markReadSeconds",
                               "singleKeyShortcuts", "alertStyles", "groupRows", "ignoreBots", "sessionCleanup", "sessionCleanupDays", "autoRunsPerPoll"]

    func test_V01_every014SettingKeepsItsValueAndTheCountGainsOnlyWaitingForMyReply() throws {
        let data = fixture("v0141-settings"), old = try json(data)
        XCTAssertEqual(Set(old.keys), Self.keys014, "HARNESS: the fixture lists every 0.14.1 key")
        let defaults = AppSettings().jsonObject
        for key in Self.keys014 { XCTAssertFalse(sameJSON(old[key], defaults[key]), "HARNESS: \(key) is the default in the fixture") }

        let first = try JSONDecoder().decode(AppSettings.self, from: data)
        let again = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(first))
        XCTAssertEqual(first, again)
        let new = again.jsonObject
        evidence("given-v0141-settings.json", String(decoding: data, as: UTF8.self))
        evidence("then-decoded.json", pretty(new))
        for key in Self.keys014.subtracting(["badgeReasons"]) { XCTAssertTrue(sameJSON(new[key], old[key]), "\(key): \(new[key] ?? "nil")") }
        let oldReasons = try XCTUnwrap(old["badgeReasons"] as? [String])
        XCTAssertEqual(again.badgeReasons.map(\.rawValue).sorted(), (oldReasons + [NeedReason.waitingReply.rawValue]).sorted())
        XCTAssertFalse(again.trackDiscussions)
        XCTAssertFalse(again.countBotIssues)
        XCTAssertEqual(again.updateKinds, AppSettings().updateKinds)
        XCTAssertEqual(again.updateKindsByRepo, [:])

        var off = again
        off.badgeReasons.remove(.waitingReply)
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(saved.badgeReasons.contains(.waitingReply), "switched off stays off")
    }

    // MARK: V-03

    func upgradedPoll(_ state: StateStore, _ github: FakeGitHub, _ settings: AppSettings, lastWords: [String: String]) -> Poller {
        let transport = FakeTransport { request in
            let (name, variables) = FakeTransport.operation(request)
            guard name == "LastWords" else { return github.reply(request) }
            let nodes = (variables["ids"] as? [String] ?? []).map { id in
                #"{ "id": "\#(id)", "createdAt": "\#(iso(t0.addingTimeInterval(-7200)))", "author": { "__typename": "User", "login": "bob" }, "comments": { "totalCount": 1, "nodes": [ { "createdAt": "\#(iso(t0.addingTimeInterval(-3600)))", "author": { "__typename": "User", "login": "\#(lastWords[id] ?? "?")" } } ] } }"#
            }
            let rate = #""rateLimit": { "cost": 1, "remaining": 4000, "resetAt": "\#(iso(t0.addingTimeInterval(3600)))" }"#
            return (200, [:], Data(#"{ "data": { "nodes": [\#(nodes.joined(separator: ","))], \#(rate) } }"#.utf8))
        }
        return Poller(transport: transport, tokenProvider: { _ in "test-token" }, state: state, settings: { settings }, now: { t0.addingTimeInterval(180) })
    }

    /// The fake GitHub behind `v0141-state.json`: my review is asked on #2, and two open issues sit in my own repository.
    static func github() -> FakeGitHub {
        let github = FakeGitHub()
        let comment = #"{ "__typename": "IssueComment", "id": "IC_1", "createdAt": "\#(iso(t0.addingTimeInterval(-600)))", "url": null, "body": "Ready?", "author": { "login": "bob" } }"#
        github.prs["PR_2"] = .init(updatedAt: t0, node: prNode("PR_2", number: 2, author: "bob", updatedAt: t0, requested: [me], timeline: comment))
        for (id, number) in [("I_theirs", 3), ("I_mine", 4)] {
            github.prs[id] = .init(updatedAt: t0, node: issueNode(id, number: number, author: "bob", updatedAt: t0, repo: "\(me)/tools"), issue: true)
        }
        github.involved = ["PR_2"]
        github.requested = ["PR_2"]
        github.issues = ["I_theirs", "I_mine"]
        return github
    }

    func test_V03_a014StateFileReplaysNoEventAndWaitingForMyReplyRaisesTheCountOnceWithoutAlerting() async throws {
        let url = sandbox.appendingPathComponent("state.json")
        try fixture("v0141-state").write(to: url)
        let state = StateStore(url: url)
        XCTAssertFalse(state.state.prs.isEmpty, "HARNESS: the fixture did not load")
        // What 0.14.1 saved: its twelve reasons, no entry for the new ones.
        let reasons = NeedReason.counted.filter { $0 != .waitingReply }.map(\.rawValue)
        let settings = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject:
            ["badgeReasons": reasons, "needStyles": ["to review": "alert"], "trackIssues": true, "watchOwnedIssues": true]))
        func count() -> Int { Attention.badgeCount(Array(state.state.prs.values), enabledAccounts: [Self.account.id], mode: .needsMe, counting: settings.badgeReasons) }
        let old = count()
        XCTAssertEqual(old, 1, "HARNESS: only the requested review counts before the update")

        let poller = upgradedPoll(state, Self.github(), settings, lastWords: ["I_theirs": "carol", "I_mine": me])
        let first = await poller.pollAll(accounts: [Self.account], reason: .timer)
        XCTAssertEqual(first.results[Self.account.id]?.status, .ok, "HARNESS: poll failed")
        XCTAssertEqual(first.results[Self.account.id]?.stats.lastWords, 2, "HARNESS: both last words read")
        let afterFirst = count()
        let second = await poller.pollAll(accounts: [Self.account], reason: .timer)
        let afterSecond = count()
        let why = ["I_theirs", "I_mine"].map { "\($0)=\(state.state.prs[$0].flatMap { Attention.needReason($0, counting: settings.badgeReasons) }?.rawValue ?? "nil")" }
        evidence("given-v0141-state.json", String(decoding: fixture("v0141-state"), as: UTF8.self))
        evidence("then-counts.txt", "old=\(old) first=\(afterFirst) second=\(afterSecond); events \(first.events.map(\.id)) \(second.events.map(\.id)); \(why)")
        XCTAssertEqual(first.events, [])
        XCTAssertEqual(second.events, [])
        XCTAssertEqual(afterFirst, old + 1)
        XCTAssertEqual(afterSecond, afterFirst)
        XCTAssertEqual(state.state.prs["I_theirs"].flatMap { Attention.needReason($0, counting: settings.badgeReasons) }, .waitingReply)
        XCTAssertNil(state.state.prs["I_mine"].flatMap { Attention.needReason($0, counting: settings.badgeReasons) })
        XCTAssertEqual(settings.needStyle(.waitingReply), .off, "never alerts")
        state.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("state.broken.json").path))
    }

    // MARK: V-04

    func test_V04_theFirstSavesOverA014BlobKeepWhatTheAppAndTheCommandLineEachChanged() throws {
        let data = fixture("v0141-settings"), prefs = Prefs.memory([DefaultsKey.settings: data])
        let app = prefs.settings  // the app's loaded copy
        let cli = AutomationCLI.run(["settings", "set", "trackDiscussions", "true"], store: AutomationStore(url: sandbox.appendingPathComponent("automations.json"), repair: false),
                                    env: ["HOME": sandbox.path], now: t0, prefs: prefs)
        XCTAssertEqual(cli.status, 0, "HARNESS: \(cli.error)")
        XCTAssertTrue(prefs.settings.trackDiscussions, "HARNESS: the command did not save")
        var changed = app
        changed.pollIntervalMinutes = 15
        prefs.save(changed, was: app)

        let stored = try json(try XCTUnwrap(prefs.data(DefaultsKey.settings))), old = try json(data)
        evidence("given-v0141-settings.json", String(decoding: data, as: UTF8.self))
        evidence("when-changes.txt", "command line: trackDiscussions true; then the app, from its old copy: pollIntervalMinutes \(app.pollIntervalMinutes) -> 15")
        evidence("then-stored.json", pretty(stored))
        XCTAssertEqual(stored["trackDiscussions"] as? Bool, true)
        XCTAssertEqual(stored["pollIntervalMinutes"] as? Int, 15)
        for key in Self.keys014.subtracting(["badgeReasons", "pollIntervalMinutes"]) { XCTAssertTrue(sameJSON(stored[key], old[key]), "\(key): \(stored[key] ?? "nil")") }
        XCTAssertEqual(prefs.settings.badgeReasons, app.badgeReasons)
    }

    // MARK: V-05, V-06

    static let token = "ghp_FAKEtoken0123456789", topic = "qa-private-topic"

    /// The two 0.14.1 fixtures, every remaining setting off its default, and a fake token in each place one could live.
    func upgradedSetup() throws -> (prefs: Prefs, store: AutomationStore, env: [String: String]) {
        let env = ["HOME": sandbox.path, "PWD": sandbox.path, "PULLPING_REQUESTS": sandbox.appendingPathComponent("requests").path]
        try FileManager.default.createDirectory(at: sandbox.appendingPathComponent("clones"), withIntermediateDirectories: true)
        var account = Account(login: "alice")
        account.tokenService = Self.token
        var settings = try JSONDecoder().decode(AppSettings.self, from: fixture("v0141-settings"))
        XCTAssertEqual(settings.ntfyTopic, Self.topic, "HARNESS: fixture topic")
        settings.ntfyServer = "https://me:\(Self.token)@ntfy.example.org"
        let prefs = Prefs.memory([DefaultsKey.accounts: try JSONEncoder().encode([account]), DefaultsKey.settings: try JSONEncoder().encode(settings),
                                  Keychain.ntfyTokenService: Self.token, Keychain.ntfyFallbackService: "https://ntfy.example.org/\(Self.token)"])
        let url = sandbox.appendingPathComponent("upgraded-automations.json")
        try fixture("v0141-automations").write(to: url)
        let store = AutomationStore(url: url, repair: false)
        XCTAssertGreaterThan(store.load().automations.count, 1, "HARNESS: fixture rules did not load")
        store.mutate { file in
            let linked = SessionLink(pr: PRRef(repo: "octo-org/widgets", number: 1), agent: .claude, sessionID: Self.token, cwd: "/", setAt: t0, source: "cli", by: Self.token)
            file.sessions.append(linked)
            var hook = Automation(name: Self.token, kinds: [.comment], workingDirectory: "/", createdAt: t0)
            hook.pr = PRRef(repo: "octo-org/widgets", number: 1)
            file.automations.append(hook)
            let rules = file.automations.indices.filter { !file.automations[$0].isHook }
            // The fixture lists every kind; neither the app nor the command line lets a rule hold a reminder, and import refuses it.
            for i in rules { file.automations[i].kinds.subtract([.reminder, .reviewReminder]) }
            file.automations[rules[0]].appliesTo = Set(AutomationTarget.allCases)
            file.automations[rules[1]].appliesTo = [.issues, .discussions]
        }
        let samples = SettingsCase()
        samples.dir = sandbox
        for s in Setting.all where !["ntfyTopic", "ntfyServer", Setting.openAtLogin].contains(s.key)
            && s.type.same(s.read(ConfigState(prefs: prefs, file: store.load())), s.defaultValue) {
            let r = run(["settings", "set", s.key, try XCTUnwrap(samples.samples[s.key])], prefs, store, env)
            XCTAssertEqual(r.status, 0, "HARNESS: \(s.key): \(r.error)")
        }
        return (prefs, store, env)
    }

    func run(_ args: [String], _ prefs: Prefs, _ store: AutomationStore, _ env: [String: String]) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(args, store: store, env: env, now: t0, prefs: prefs)
    }

    func test_V05_anExportHoldsNoTokenAndTwoExportsOfTheSameSettingsAreIdentical() throws {
        let (prefs, store, env) = try upgradedSetup()
        let file = sandbox.appendingPathComponent("copy.json")
        let a = run(["settings", "export"], prefs, store, env), b = run(["settings", "export"], prefs, store, env)
        XCTAssertEqual(a.status, 0, "HARNESS: \(a.error)")
        XCTAssertEqual(run(["settings", "export", file.path], prefs, store, env).status, 0, "HARNESS: export to a file")
        let written = try String(contentsOf: file, encoding: .utf8)
        evidence("when-export.json", a.output)
        evidence("then-second-export.json", b.output)
        for (label, text) in [("first", a.output), ("first notes", a.error), ("second", b.output), ("file", written)] {
            XCTAssertFalse(text.contains(Self.token), "\(label) has the token")
            XCTAssertFalse(text.contains(Self.topic), "\(label) has the topic")
        }
        let rules = try XCTUnwrap(try json(Data(a.output.utf8))["rules"] as? [[String: Any]])
        XCTAssertTrue(rules.contains { ($0["kinds"] as? [String] ?? []).count > 20 }, "HARNESS: a rule with more than 20 kinds")
        XCTAssertTrue(rules.contains { ($0["appliesTo"] as? [String] ?? []).count == AutomationTarget.allCases.count }, "HARNESS: a rule with every applies-to value")
        let order = AutomationCLI.kinds.map(\.rawValue)
        for rule in rules {
            let name = rule["name"] as? String ?? "?"
            let kinds = (rule["kinds"] as? [String] ?? []).filter(order.contains)
            XCTAssertEqual(kinds, order.filter(kinds.contains), "\(name): kinds")
            let targets = rule["appliesTo"] as? [String] ?? []
            XCTAssertEqual(targets, AutomationTarget.allCases.map(\.rawValue).filter(targets.contains), "\(name): appliesTo")
        }
        XCTAssertTrue(a.output == b.output, "two exports differ")
    }

    func test_V06_anExportOfAnUpgradedSetupImportedIntoANewOneGivesTheSameValues() throws {
        let (prefs, store, env) = try upgradedSetup()
        let file = sandbox.appendingPathComponent("copy.json")
        XCTAssertEqual(run(["settings", "export", file.path], prefs, store, env).status, 0, "HARNESS: export")
        let fresh = Prefs.memory(), empty = AutomationStore(url: sandbox.appendingPathComponent("new/automations.json"), repair: false)
        func list(_ p: Prefs, _ s: AutomationStore) throws -> [String: Any] { try json(Data(run(["settings", "list", "--json"], p, s, env).output.utf8)) }
        let before = try list(fresh, empty), from = try list(prefs, store)
        let skipped: Set = ["ntfyTopic", Setting.openAtLogin]
        for key in from.keys where !skipped.contains(key) { XCTAssertFalse(sameJSON(from[key], before[key]), "HARNESS: \(key) is the default, a skipped key would not show") }

        let result = run(["settings", "import", file.path], fresh, empty, env)
        evidence("when-import.txt", result.output + "\n" + result.error)
        XCTAssertEqual(result.status, 0, result.error)
        let to = try list(fresh, empty)
        evidence("given-list-upgraded.json", pretty(from))
        evidence("then-list-imported.json", pretty(to))
        XCTAssertEqual(Set(to.keys), Set(from.keys))
        for key in from.keys.sorted() where !skipped.contains(key) { XCTAssertTrue(sameJSON(to[key], from[key]), "\(key): \(to[key] ?? "nil") != \(from[key] ?? "nil")") }

        func rules(_ s: AutomationStore) -> [UUID: [String: Any]] {
            Dictionary(uniqueKeysWithValues: s.load().automations.filter { !$0.isHook }.map { ($0.id, SettingsFile.rule($0)) })
        }
        let old = rules(store), new = rules(empty)
        XCTAssertEqual(Set(new.keys), Set(old.keys))
        for (id, rule) in old {
            for key in SettingsFile.ruleKeys.sorted() { XCTAssertTrue(sameJSON(new[id]?[key], rule[key]), "\(rule["name"] ?? id), \(key): \(new[id]?[key] ?? "nil") != \(rule[key] ?? "nil")") }
        }
        let linked = empty.load().automations.filter(\.usesLinkedSession).map(\.name).sorted()
        XCTAssertEqual(linked, ["Linked", "Re-review"])
    }
}
