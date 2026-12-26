import AppKit
import PadinaDesignSystem
@testable import PullPingCore
import SwiftUI
import XCTest
@testable import PullPing

/// Dev-only, offscreen: every Settings page as its whole window, every sheet and small window, light and dark; and what each control stores.
/// Invented data in a store that saves nothing; no Keychain, no network, no window shown. Run with a home of its own:
///   CFFIXED_USER_HOME=$(mktemp -d) RENDER_SETTINGS=<dir> swift test --filter SettingsLookTests/test_renderSettings
///   CFFIXED_USER_HOME=$(mktemp -d) DUMP_SETTINGS=<file> swift test --filter SettingsLookTests/test_dumpSettings
@MainActor
final class SettingsLookTests: XCTestCase {
    static let pages = ["Accounts", "Repositories", "Notifications", "Pop-ups", "Menu Bar", "Phone", "Automations", "Rules", "Shortcuts", "General"]

    func test_renderSettings() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_SETTINGS"] else { throw XCTSkip("set RENDER_SETTINGS=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        UsageData.endpoint = { "http://127.0.0.1:8787" }
        defer { UsageData.endpoint = { "" } }
        let mode = ProcessInfo.processInfo.environment["RENDER_MODE"]  // "light" or "dark": two processes draw both at once
        for dark in [false, true] where mode == nil || mode == (dark ? "dark" : "light") {
            let store = SettingsLook.store(), editing = RuleEditing()
            func save(_ name: String, _ window: NSWindow) throws { try SettingsLook.save(window, dark, URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")) }
            func page(_ page: String, _ name: String? = nil, height: CGFloat = 660, in other: Store? = nil) throws {
                try save(name ?? "page-" + page.lowercased().replacingOccurrences(of: " ", with: "-"), SettingsLook.window(page, store: other ?? store, editing: editing, height: height))
            }
            for p in Self.pages { try page(p) }
            try page("Automations", "page-automations-whole", height: 2700)
            try page("Notifications", "page-notifications-whole", height: 1500)
            try page("Repositories", "page-repositories-whole", height: 900)
            try page("Phone", "page-phone-whole", height: 1250)
            editing.selected = Automation.handlerID
            try page("Rules", "page-rules-handler", height: 1250)
            var draft = try XCTUnwrap(editing.draft(store.rules[1].id, in: store))
            (draft.rule.maxRunsPerPR, draft.rule.mode) = (5, .auto)
            editing.edit(draft)
            editing.selected = store.rules[1].id
            try page("Rules", "page-rules-whole", height: 1900)
            editing.add()
            try page("Rules", "page-rules-new")
            let set = SettingsLook.store()
            set.mutateAutomationFile { file in
                file.setLimit(.maxRunsPerPR, Limit.none)
                file.setLimit(.minutesBetweenRuns, 25)
                (file.automations[1].maxRunsPerPR, file.automations[1].mode, file.automations[1].kinds) = (Limit.none, .auto, [.newCommits, .reviewRequested])
                file.automations[1].setOwn(.minutesBetweenRuns, 7)
            }
            let own = RuleEditing()
            own.selected = set.rules[1].id
            for p in ["Automations", "Rules"] {
                own.toLimits = true
                try save("limits-\(p.lowercased())", SettingsLook.window(p, store: set, editing: own, height: 660))
            }
            let readOnly = SettingsLook.store()
            readOnly.accounts[0].clientID = GitHubOAuth.readOnlyClientID
            try page("Accounts", "page-accounts-read-only", in: readOnly)
            let bare = Fixtures.sampleStore()
            bare.accounts = []
            bare.settings.notificationsEnabled = false
            bare.setAutomationsEnabled(false)
            for p in ["Accounts", "Notifications", "Automations", "Rules", "Phone"] { try page(p, "off-\(p.lowercased())", in: bare) }
            func sheet(_ name: String, _ width: CGFloat, _ view: some View) throws { try save(name, SettingsLook.sheet(view, width: width)) }
            try sheet("sheet-target", 460, TargetEditorSheet(store: store, target: store.automationFile.targets[0]).frame(width: 460))
            try sheet("sheet-target-custom", 460, TargetEditorSheet(store: store, target: LaunchTarget(id: "x", name: "", launcher: .custom)).frame(width: 460))
            try sheet("sheet-scenario", 560, ScenarioPromptSheet(store: store, scenario: .changesRequested).frame(width: 560, height: 600))
            try sheet("sheet-note", 560, ScenarioPromptSheet(store: store, note: AutomationFile.promptNotes[0]).frame(width: 560, height: 600))
            let code = try JSONDecoder().decode(DeviceCode.self, from: Data(#"{"device_code":"x","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#.utf8))
            let viewer = Viewer(login: "dana", avatarURL: nil, scopes: ["repo", "read:org"], status: .ok)
            try sheet("sheet-add-account", 520, AddAccountSheet(store: store))
            try sheet("sheet-add-account-github", 520, AddAccountSheet(store: store, method: .oauth))
            try sheet("sheet-add-account-read-only", 520, AddAccountSheet(store: store, method: .oauth, readOnly: true))
            try sheet("sheet-add-account-code", 520, AddAccountSheet(store: store, method: .oauth, deviceCode: code))
            try sheet("sheet-add-account-signed-in", 520, AddAccountSheet(store: store, viewer: viewer))
            try sheet("sheet-add-account-refused", 520, AddAccountSheet(store: store, error: "Token rejected"))
            try sheet("sheet-events", 320, RepoEvents(store: store, title: "acme/*", patterns: ["acme/*"]))
            try sheet("window-welcome", 440, WelcomeView(onAddAccount: {}, onDone: {}))
            try sheet("window-about", 380, AboutView())
        }
    }

    /// The limit notice's button: the page opens at its Limits, on both pages, once.
    func testThePageGoesToItsLimits() async throws {
        for page in ["Automations", "Rules"] {
            let store = SettingsLook.store(), editing = RuleEditing()
            editing.selected = store.rules[1].id
            editing.toLimits = true
            let window = SettingsLook.window(page, store: store, editing: editing, height: 660)
            for _ in 0..<40 where editing.toLimits { try await Task.sleep(for: .milliseconds(50)) }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(editing.toLimits)
            func offsets(_ view: NSView) -> [CGFloat] { ((view as? NSScrollView).map { [$0.contentView.bounds.origin.y] } ?? []) + view.subviews.flatMap(offsets) }
            XCTAssertGreaterThan(offsets(try XCTUnwrap(window.contentView)).max() ?? 0, 100, page)
        }
    }

    func test_dumpSettings() throws {
        guard let file = ProcessInfo.processInfo.environment["DUMP_SETTINGS"] else { throw XCTSkip("set DUMP_SETTINGS=<file> to write what every control stores") }
        UsageData.endpoint = { "http://127.0.0.1:8787" }
        defer { UsageData.endpoint = { "" } }
        let editing = RuleEditing()
        var lines = SettingsLook.dump([
            ("Accounts", { AnyView(AccountsTab(store: $0)) }), ("Repositories", { AnyView(RepositoriesTab(store: $0)) }), ("Notifications", { AnyView(NotificationsTab(store: $0)) }), ("Pop-ups", { AnyView(PopupStyleTab(store: $0)) }),
            ("Menu Bar", { AnyView(MenuBarTab(store: $0)) }), ("Phone", { AnyView(PhoneTab(store: $0)) }), ("Automations", { AnyView(AutomationsTab(store: $0, editing: editing)) }),
            ("Rules", { AnyView(RulesTab(store: $0, editing: RuleEditing()).frame(height: 700)) }), ("Shortcuts", { AnyView(ShortcutsTab(store: $0)) }), ("General", { AnyView(GeneralTab(store: $0)) }),
            ("Events", { AnyView(RepoEvents(store: $0, title: "acme/*", patterns: ["acme/*"])) }),
        ])
        func editor(_ id: @escaping (Store) -> UUID) -> (Store) -> AnyView { { AnyView(RuleEditor(store: $0, editing: RuleEditing(), id: id($0))) } }
        for (name, view) in [("Rule", editor { $0.rules[1].id }), ("Ask rule", editor { $0.rules[0].id }), ("Handle with Agent", editor { _ in Automation.handlerID })] {
            lines += SettingsLook.dumpSaved(name, view, save: ("s", .command))
        }
        for (name, view) in SettingsLook.sheets { lines += SettingsLook.dumpSaved(name, view, save: ("\r", [])) }
        try (lines.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    }
}

@MainActor enum SettingsLook {
    /// Rules, a hook, a linked session, runs, folders: something in every group.
    static func store() -> Store {
        let store = Fixtures.sampleStore()
        store.settings.watchedIssueRepos = ["octo-org/website", "acme/*"]
        store.settings.everythingRepos = ["acme/*"]
        store.settings.updateKindsByRepo = ["acme/*": [.pullOpened, .merged, .closed, .reopened], "octo-org/old": [.merged]]
        store.settings.ntfyTopic = "my-pull-requests"
        func id(_ n: Int) -> UUID { UUID(uuidString: "00000000-0000-0000-0000-0000000000\(n)")! }
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        var ask = Automation(id: id(11), name: "Answer review feedback", kinds: [.reviewChangesRequested, .comment], workingDirectory: "{worktree_dir}", createdAt: day)
        ask.scope = .mine
        var auto = Automation(id: id(12), name: "Fix failing CI", kinds: [.ciFailed], workingDirectory: "{worktree_dir}", createdAt: day)
        (auto.scope, auto.mode, auto.delayMinutes, auto.repos, auto.source) = (.mine, .auto, 10, ["octo-org/widgets", "octo-org/api"], "cli")
        var hook = Automation(id: id(13), name: "hook", kinds: [.reviewApproved], workingDirectory: "{repo_dir}", createdAt: day)
        (hook.pr, hook.mode, hook.source) = (PRRef(repo: "octo-org/widgets", number: 12), .auto, "cli")
        store.mutateAutomationFile { file in
            file.handler.enabled = true
            file.background.enabled = true
            file.targets = [LaunchTarget(id: "terminal", name: "Terminal", launcher: .terminal), LaunchTarget(id: "iterm", name: "iTerm2", launcher: .iterm2)]
            file.automations = [ask, auto, hook]
            file.setLink(SessionLink(pr: PRRef(repo: "octo-org/widgets", number: 12), agent: .claude, sessionID: "0f3c2a1e-5b7d-4c9e-8a10-2b4d6f8e1c3a", cwd: "~/Code/widgets", setAt: Date(), source: "cli", by: "claude"))
        }
        store.mutateRepoFolders { $0.roots = ["~/Code", "~/src"]; $0.overrides = ["octo-org/widgets": "~/work/widgets"] }
        return store
    }

    static let sheets: [(String, (Store) -> AnyView)] = [
        ("Open With", { AnyView(TargetEditorSheet(store: $0, target: $0.automationFile.targets[1]).frame(width: 460)) }),
        ("Scenario", { AnyView(ScenarioPromptSheet(store: $0, scenario: .changesRequested).frame(width: 560, height: 600)) }),
    ]

    /// The Rules page's editor on `rule`, in the store or not.
    static func editor(store: Store, rule: Automation, handler: Bool = false) -> RuleEditor {
        let editing = RuleEditing()
        editing.edit(RuleDraft(rule, isNew: RuleEditing.stored(rule.id, in: store) == nil))
        return RuleEditor(store: store, editing: editing, id: rule.id)
    }

    // MARK: Pictures

    /// Draws as the front window of the front app: tinted switches, dark titles.
    final class Front: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var backingScaleFactor: CGFloat { 2 }
        @objc func _hasActiveAppearance() -> Bool { true }
        @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        @objc func _hasKeyAppearance() -> Bool { true }
        @objc func _hasMainAppearance() -> Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
    }

    static func window(_ page: String, store: Store, editing: RuleEditing, height: CGFloat) -> NSWindow {
        // For this process only.
        UserDefaults.standard.setVolatileDomain([DefaultsKey.settingsTab: page, "AppleShowScrollBars": "WhenScrolling"], forName: UserDefaults.argumentDomain)
        let size = CGSize(width: SettingsRoot.width, height: height)
        let window = Front(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: SettingsRoot(store: store, editing: editing).environment(\.controlActiveState, .key))
        window.setContentSize(size)
        return window
    }

    static func sheet(_ view: some View, width: CGFloat) -> NSWindow {
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        let window = Front(contentRect: CGRect(x: 0, y: 0, width: width, height: host.fittingSize.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        return window
    }

    /// The window with its title bar, as a picture.
    static func save(_ window: NSWindow, _ dark: Bool, _ url: URL) throws {
        window.isReleasedWhenClosed = false
        if PDApp.icon == nil {  // the test runner has no app icon: show PullPing's
            (PDApp.name, PDApp.icon) = ("PullPing", NSImage(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Assets/icons/AppIcon.icns")))
        }
        NSApplication.shared.applicationIconImage = PDApp.icon
        NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        defer { NSApplication.shared.appearance = nil }
        window.appearance = NSApplication.shared.appearance
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let frame = window.contentView!.superview!
        frame.layoutSubtreeIfNeeded()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(frame.bounds.width) * 2, pixelsHigh: Int(frame.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = frame.bounds.size
        frame.cacheDisplay(in: frame.bounds, to: rep)
        try ScreenshotRenderTests.stripMetadata(XCTUnwrap(rep.representation(using: .png, properties: [:]))).write(to: url)
        window.contentView = nil  // or it goes on redrawing at each page change of the next ones
    }

    // MARK: What the controls store

    /// Everything stored, as path → value.
    static func stored(_ store: Store) -> [String: String] {
        var out = ["ntfyToken": store.ntfyToken, "ntfyFallback": store.ntfyFallbackURL, "muted": "\(store.mutedRepos)"]
        func flat(_ value: Any, _ path: String) {
            if let d = value as? [String: Any] { for (k, v) in d { flat(v, path + "." + k) } }
            else if let a = value as? [Any], a.allSatisfy({ $0 is String }) { out[path] = "\((a as! [String]).sorted())" }  // sets are saved in any order
            else if let a = value as? [Any] { for (i, v) in a.enumerated() { flat(v, path + "[\(i)]") } }
            else { out[path] = "\(value)" }
        }
        func json(_ value: some Encodable, _ name: String) { flat(try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)), name) }
        json(store.settings, "settings")
        json(store.automationFile, "automations")
        json(store.accounts, "accounts")
        // The test runner's own defaults, which other test processes write too: only for the pages that have them.
        for key in ownDefaults { out[key] = UserDefaults.standard.object(forKey: key).map { "\($0)" } }
        return out.filter { !$0.key.hasSuffix(".setAt") }
    }

    private static var ownDefaults: [String] = []

    private static func difference(_ before: [String: String], _ after: [String: String]) -> String {
        let keys = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        return keys.isEmpty ? "nothing" : keys.map { "\($0) \(before[$0] ?? "-") > \(after[$0] ?? "-")" }.joined(separator: ", ")
    }

    private static func wait(_ seconds: Double = 0.06) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// A view in a window that is never shown, and its controls from the top left.
    @MainActor private final class Page {
        let host: NSHostingView<AnyView>, window: NSWindow
        init(_ view: AnyView, height: CGFloat = 3600) {
            let size = CGSize(width: 740, height: height)
            host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height, alignment: .top)))
            window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            wait(0.3)
        }

        var controls: [NSControl] {
            func all(_ view: NSView) -> [NSControl] { view.subviews.flatMap { all($0) + [$0 as? NSControl].compactMap { $0 } } }
            let useful = all(host).filter { ($0 is NSSwitch || $0 is NSPopUpButton || $0 is NSStepper || ($0 as? NSTextField)?.isEditable == true
                || [.checkBox, .radioButton].contains(($0 as? NSButton)?.cell?.accessibilityRole())) && !$0.isHiddenOrHasHiddenAncestor }
            return useful.sorted { a, b in
                let p = a.convert(a.bounds, to: nil), q = b.convert(b.bounds, to: nil)
                return abs(p.midY - q.midY) > 6 ? p.midY > q.midY : p.minX < q.minX
            }
        }

        /// What can be done with a control: a name, and the doing.
        func uses(_ control: NSControl) -> [(String, () -> Void)] {
            switch control {
            case _ where !control.isEnabled: return []
            case let menu as NSPopUpButton where menu.pullsDown && !NSStringFromClass(type(of: menu)).contains("PickerCurrentValueLabel"): return []  // actions: may open dialogs
            case let menu as NSPopUpButton:
                // SwiftUI fills the menu when it is about to open; it is not opened here.
                let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
                if let delegate = menu.menu?.delegate as? NSObject, delegate.responds(to: fill) { _ = delegate.perform(fill, with: menu.cell, with: menu.menu) }
                let first = menu.indexOfSelectedItem
                let items = menu.itemArray.indices.filter { $0 != first && !menu.itemArray[$0].isSeparatorItem }
                return items.map { i in ("menu \(menu.itemTitle(at: i))", { menu.menu?.performActionForItem(at: i) }) }
                    + (first >= 0 ? [("menu back to \(menu.itemTitle(at: first))", { menu.menu?.performActionForItem(at: first) })] : [])
            case is NSSwitch: return [("switch", { control.performClick(nil) }), ("switch back", { control.performClick(nil) })]
            case let button as NSButton: return [("box", { self.click(button) }), ("box again", { self.click(button) })]
            case let stepper as NSStepper:
                func step(_ by: Double) { stepper.doubleValue += by; stepper.sendAction(stepper.action, to: stepper.target) }
                return [("up", { step(stepper.increment) }), ("down", { step(-stepper.increment) })]
            case let field as NSTextField:
                let old = field.stringValue, text = old.allSatisfy(\.isNumber) && !old.isEmpty ? "25" : "octo-org/typed"
                func type(_ text: String) {
                    window.makeFirstResponder(field)
                    (field.currentEditor() as? NSTextView)?.selectAll(nil)
                    (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                    wait()
                    window.makeFirstResponder(nil)
                }
                return [("field \(old)", { type(text) }), ("field back", { type(old) })]
            default: return []
            }
        }

        /// Told to the view that holds it: the pointer stays where it is.
        private func click(_ button: NSButton) {
            var holder: NSView = button
            while let up = holder.superview, !NSStringFromClass(type(of: holder)).contains("HostingView") { holder = up }
            let at = button.convert(CGPoint(x: 8, y: button.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: true)  // ends a tracking loop, should a view start one
            holder.mouseDown(with: event(.leftMouseDown)); wait()
            holder.mouseUp(with: event(.leftMouseUp))
        }

        func press(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> Bool {
            window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                               characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 1)!)
        }
        func close() { window.contentView = nil }
    }

    /// DUMP_ONLY=<name>,…: some of them, so several processes share the work.
    private static func wanted(_ name: String) -> Bool { ProcessInfo.processInfo.environment["DUMP_ONLY"].map { $0.components(separatedBy: ",").contains(name) } ?? true }

    /// Uses every control of every page once and writes what each one changed. "Open at Login" (General's first switch) is this Mac's: left alone.
    static func dump(_ pages: [(String, (Store) -> AnyView)]) -> [String] {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var lines: [String] = []
        for (name, view) in pages where wanted(name) {
            lines.append("== \(name)")
            ownDefaults = name == "Menu Bar" ? [DefaultsKey.showMenuBarIcon] : name == "General" ? ["usageDataEnabled"] : []
            for key in ownDefaults { UserDefaults.standard.removeObject(forKey: key) }
            defer { ownDefaults = [] }
            let store = store(), page = Page(view(store))
            var login = name == "General"
            for index in page.controls.indices {
                let now = page.controls
                guard index < now.count else { break }
                if login, now[index] is NSSwitch { login = false; lines.append("  Open at Login: not used"); continue }
                let uses = page.uses(now[index])
                if uses.isEmpty { lines.append("  \(now[index].isEnabled ? "a menu of actions" : "disabled")") }
                for (what, use) in uses {
                    let before = stored(store)
                    use(); wait()
                    lines.append("  \(what): \(difference(before, stored(store)))")
                }
            }
            page.close()
        }
        return lines
    }

    /// An editor with its own Save: each use in a fresh store and editor, then Save, then what the file holds.
    static func dumpSaved(_ name: String, _ view: (Store) -> AnyView, save: (String, NSEvent.ModifierFlags)) -> [String] {
        guard wanted(name) else { return [] }
        var lines = ["== \(name)"]
        var control = 0, use = 0
        while true {
            let store = store(), page = Page(view(store), height: 2400)
            defer { page.close() }
            let controls = page.controls
            guard control < controls.count else { return lines }
            let uses = page.uses(controls[control])
            if uses.isEmpty { lines.append("  \(control): \(controls[control].isEnabled ? "a menu of actions" : "disabled")") }
            guard use < uses.count else { control += 1; use = 0; continue }
            if !["switch back", "box again", "field back"].contains(uses[use].0), !uses[use].0.hasPrefix("menu back") {
                let before = stored(store)
                uses[use].1(); wait()
                let early = difference(before, stored(store))
                _ = page.press(save.0, save.1); wait(0.1)
                lines.append("  \(control) \(uses[use].0): " + (early == "nothing" ? "" : "BEFORE SAVE \(early); ") + difference(before, stored(store)))
            }
            use += 1
        }
    }
}
