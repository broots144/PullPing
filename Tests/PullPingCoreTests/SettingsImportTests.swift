import XCTest
@testable import PullPingCore

final class SettingsImportTests: SettingsCase {
    private let id = "11111111-2222-4333-8444-555555555555"

    /// Imports `body` (the file without its first two keys).
    @discardableResult
    private func load(_ body: String, _ flags: String...) throws -> (output: String, error: String, status: Int32) {
        let file = dir.appendingPathComponent("in.json")
        try #"{"format":"pullping-settings","version":1,\#(body)}"#.write(to: file, atomically: true, encoding: .utf8)
        return AutomationCLI.run(["settings", "import", file.path, "--by", "an agent"] + flags, store: store,
                                 env: ["PULLPING_REQUESTS": dir.path + "/requests", "HOME": dir.path], now: t0, prefs: prefs)
    }

    func testAPartOfAFileChangesOnlyThatAndADryRunNothing() throws {
        let body = #""settings":{"ignoreBots":true,"updateKinds":["merged"],"handler.enabled":true,"playSound":true}"#
        let dry = try load(body, "--dry-run")
        XCTAssertEqual(dry.output, """
            updateKinds: \(AutomationCLI.text(Setting.byKey["updateKinds"]!.defaultValue)) → ["merged"]
            ignoreBots: false → true
            handler.enabled: false → true
            Dry run: nothing changed.
            """)
        XCTAssertFalse(prefs.changed || store.saved)
        XCTAssertEqual(saved, AppSettings())
        let real = try load(body)
        XCTAssertEqual(real.output + "\nDry run: nothing changed.", dry.output)
        XCTAssertTrue(saved.ignoreBots && saved.playSound && store.load().handler.enabled)
        XCTAssertEqual(store.load().handler.by, "an agent")
        XCTAssertEqual(try load(body).output, "no changes")
    }

    func testAllOrNothingWithEveryProblemNamed() throws {
        let result = try load(#""settings":{"ignoreBots":true,"ignorBots":true,"updateKinds":["nope"],"automations.enabled":false},"rules":[{"id":"\#(id)","name":"CI","kinds":["ciFail"]}]"#)
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.error.split(separator: "\n").map { $0.prefix(46) }.map(String.init), [
            "pullping: no setting ignorBots; did you mean ignoreBots? (pullping settings list)", "updateKinds: unknown value nope; allowed: discussionOpened",
            "rule CI: unknown event kind ciFail (see pullping kinds)", "Nothing changed.",
        ].map { String($0.prefix(46)) })
        XCTAssertEqual(saved, AppSettings())
        XCTAssertEqual(store.load(), AutomationFile())
        XCTAssertTrue(try load(#""setings":{}"#).error.contains("unknown keys: setings"))
        func text(_ content: String) throws -> String {
            let file = dir.appendingPathComponent("bad.json")
            try content.write(to: file, atomically: true, encoding: .utf8)
            return run("import", file.path).error
        }
        XCTAssertTrue(try text("nope").contains("not a JSON object"))
        XCTAssertTrue(try text(#"{"settings":{}}"#).contains("not a settings file"))
        XCTAssertTrue(try text(#"{"format":"pullping-settings","version":2,"new":1}"#).contains("format version 2, this PullPing reads 1"))
        XCTAssertEqual(run("import", dir.path + "/none.json").status, 2)
        // The automations file can't be read: nothing is written to either place.
        try Data("{".utf8).write(to: store.url!)
        store = AutomationStore(url: store.url, repair: false)
        XCTAssertEqual(try load(#""settings":{"ignoreBots":true,"app.openAtLogin":true}"#).status, 1)
        XCTAssertFalse(saved.ignoreBots)
        XCTAssertEqual(StateRequest.pending(in: dir.appendingPathComponent("requests")).count, 0)
    }

    func testRulesAreMatchedByIdAndMarkedLikeTheCommandLines() throws {
        var kept = Automation(name: "Kept", kinds: [.comment], workingDirectory: "{repo_dir}", createdAt: t0)
        kept.source = "ui"
        var hook = kept
        (hook.id, hook.name, hook.pr) = (UUID(), "Hook", PRRef(repo: "octo-org/widgets", number: 1))
        store.mutate { $0.automations = [kept, hook] }

        let added = try load(#""rules":[{"id":"\#(id)","name":"Fix CI","kinds":["ciFailed"],"mode":"auto","scope":"mine","repos":["octo-org/*"]}]"#)
        XCTAssertEqual(added.status, 0, added.error)
        XCTAssertEqual(added.output, "rule 11111111 Fix CI: added, on ciFailed, auto")
        XCTAssertTrue(added.error.contains("runs on its own for events by anyone"), added.error)
        var rule = try XCTUnwrap(store.load().automations.first { $0.name == "Fix CI" })
        XCTAssertEqual([rule.source, rule.by, rule.prompt, rule.workingDirectory], ["cli", "an agent", Automation.defaultPrompt, Automation.defaultDirectory])
        XCTAssertNil(rule.autoNoticeAt, "the app tells the user that it runs automatically")
        XCTAssertEqual(rule.scope, .mine)

        // The app showed its notice; a later change of something else shows no second one, turning it off and on does.
        store.mutate { f in f.automations[f.automations.firstIndex { $0.id == rule.id }!].autoNoticeAt = t0 }
        XCTAssertEqual(try load(#""rules":[{"id":"\#(id.lowercased())","maxRunsPerPR":5}]"#).output, "rule 11111111 Fix CI, maxRunsPerPR: null → 5")
        rule = store.load().automations.first { $0.name == "Fix CI" }!
        XCTAssertEqual(rule.autoNoticeAt, t0)
        XCTAssertEqual(rule.kinds, [.ciFailed], "what the file leaves out stays")
        try load(#""rules":[{"id":"\#(id)","enabled":false}]"#)
        try load(#""rules":[{"id":"\#(id)","enabled":true}]"#)
        XCTAssertNil(store.load().automations.first { $0.name == "Fix CI" }!.autoNoticeAt)

        // Rules that are not in the file stay, unless asked; hooks always.
        let untouched = store.load().automations.first { $0.name == "Kept" }
        XCTAssertEqual(untouched?.source, "ui")
        XCTAssertEqual(try load(#""settings":{}"#, "--replace-rules").status, 2, "no rules in the file is not \"no rules\"")
        let replaced = try load(#""rules":[{"id":"\#(id)"}]"#, "--replace-rules")
        XCTAssertTrue(replaced.output.hasSuffix(" Kept: removed"), replaced.output)
        XCTAssertEqual(store.load().automations.map(\.name).sorted(), ["Fix CI", "Hook"])
    }

    func testARuleRoundTripsWithEveryField() throws {
        var rule = Automation(id: UUID(uuidString: id)!, name: "All", kinds: [.comment, .merged], prompt: "Do it.", workingDirectory: "~/clones", createdAt: t0)
        (rule.enabled, rule.scope, rule.repos, rule.actors) = (false, .others, ["octo-org/*", "!octo-org/legacy"], ["bob"])
        (rule.myReview, rule.mode, rule.agentCommand, rule.target) = (.notApproved, .auto, "my-claude", "terminal")
        (rule.sessionID, rule.maxRunsPerPR, rule.background, rule.focus) = (Automation.linkedSession, 9, .review, .show)
        (rule.appliesTo, rule.delayMinutes, rule.limits) = ([.discussions], 30, ["failedStarts": 7])
        store.mutate { $0.automations = [rule] }
        let content = run("export").output
        let exported = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])?["rules"] as? [[String: Any]])[0]
        XCTAssertEqual(Set(exported.keys), SettingsFile.ruleKeys)
        let fresh = SettingsFile.rule(Automation(id: rule.id, name: "", kinds: [], workingDirectory: "", createdAt: .distantPast))
        for key in SettingsFile.ruleKeys where !["id", "agent"].contains(key) { XCTAssertFalse(sameJSON(exported[key], fresh[key]), "\(key): give this test a value that is not the default") }
        store.mutate { $0.automations = [] }
        let file = dir.appendingPathComponent("copy.json")
        try content.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(run("import", file.path).status, 0)
        XCTAssertTrue(sameJSON(SettingsFile.rule(store.load().automations[0]), exported))
        // Set here, not set in the file: cleared.
        store.mutate { $0.automations[0].myReview = nil }
        let plain = run("export").output
        store.mutate { $0.automations[0].myReview = .approved }
        try plain.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(run("import", file.path).output, #"rule 11111111 All, myReview: "approved" → null"#)
    }

    func testBadRulesAreRefused() throws {
        store.mutate {
            var hook = Automation(id: UUID(uuidString: self.id)!, name: "Hook", kinds: [.comment], workingDirectory: "/", createdAt: t0)
            hook.pr = PRRef(repo: "octo-org/widgets", number: 1)
            $0.automations = [hook]
        }
        let other = "21111111-2222-4333-8444-555555555555"
        let cases: [(String, String)] = [
            (#"{"name":"R","kinds":["merged"]}"#, "needs an id"),
            (#"{"id":"\#(id)","name":"R","kinds":["merged"]}"#, "is a hook here"),
            (#"{"id":"\#(Automation.handlerID)","name":"R","kinds":["merged"]}"#, "PullPing's own"),
            (#"{"id":"\#(other)","name":"R"}"#, "needs kinds"),
            (#"{"id":"\#(other)","name":" ","kinds":["merged"]}"#, "the name is empty"),
            (#"{"id":"\#(other)","name":"R","kinds":[]}"#, "needs at least one kind"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"source":"ui"}"#, "unknown keys: source"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"mode":"always"}"#, #"mode: PullPing would keep "ask" instead of "always""#),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"agent":"gpt"}"#, #"agent: unknown value "gpt""#),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"repos":["octo-org"]}"#, "repos: expected owner/name"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"maxRunsPerPR":1001}"#, "repeat must be 1 to 1000, none or default"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"target":"gone"}"#, "no such target"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"workingDirectory":"/nowhere/at/all"}"#, "not an existing directory"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"],"sessionID":"abc"}"#, "sessionID: PullPing would keep null"),
            (#"{"id":"\#(other)","name":"R","kinds":["merged"]},{"id":"\#(other)","name":"S","kinds":["merged"]}"#, "two rules with the id"),
        ]
        for (rule, why) in cases {
            let result = try load(#""rules":[\#(rule)]"#)
            XCTAssertEqual(result.status, 1, rule)
            XCTAssertTrue(result.error.contains(why), "\(rule): \(result.error)")
        }
        XCTAssertEqual(store.load().automations.map(\.name), ["Hook"])
    }

    /// The file's targets come first, so its rules can use them.
    func testRulesUseTheFilesTargets() throws {
        XCTAssertEqual(try load(#""settings":{"targets":[{"id":"second","launcher":"terminal","name":"Second"}]},"rules":[{"id":"\#(id)","name":"R","kinds":["merged"],"target":"second"}]"#).status, 0)
        XCTAssertEqual(store.load().automations[0].target, "second")
    }

    func testAccountsAreSwitchedNeverMade() throws {
        prefs.set(DefaultsKey.accounts, try JSONEncoder().encode([Account(login: "alice"), Account(login: "alice"), Account(login: "bob")]))
        let result = try load(#""accounts":[{"login":"Alice","enabled":true},{"login":"alice","enabled":false},{"login":"carol","enabled":true}]"#)
        XCTAssertEqual(result.output, "account alice: on → off")
        XCTAssertEqual(result.error, "account carol: not signed in here, left out (Settings → Accounts)")
        XCTAssertEqual(prefs.accounts.map(\.enabled), [true, false, true])
        let file = dir.appendingPathComponent("copy.json")
        run("export", file.path)
        XCTAssertEqual(run("import", file.path).output, "no changes")
        XCTAssertTrue(try load(#""accounts":[{"login":"bob","token":"x"}]"#).error.contains("an account is"))
    }

    func testATopicInTheFileIsTakenAndShownShort() throws {
        XCTAssertEqual(try load(#""settings":{"ntfyTopic":"team-private-name"}"#).output, #"ntfyTopic: "" → "team-…""#)
        XCTAssertEqual(saved.ntfyTopic, "team-private-name")
    }

    /// Folders of another Mac: equal is no change, a new missing one is refused.
    func testFoldersThatAreNotHere() throws {
        store.mutate { $0.repoFolders.roots = ["/nowhere/at/all"] }
        let file = dir.appendingPathComponent("copy.json")
        run("export", file.path)
        XCTAssertEqual(run("import", file.path).output, "no changes")
        store.mutate { $0.repoFolders.roots = [] }
        XCTAssertTrue(run("import", file.path).error.contains("automations.folders: not an existing folder: /nowhere/at/all"))
    }
}
