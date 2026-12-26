import AppKit
import PullPingCore
import SwiftUI
import XCTest
@testable import PullPing

/// Settings › Rules: what is typed and not saved, beside the stored rules.
@MainActor
final class RuleEditingTests: XCTestCase {
    private func setUp(_ name: String = "Fix failing CI") -> (Store, RuleEditing, UUID) {
        let store = Fixtures.sampleStore()
        let rule = Automation(name: name, kinds: [.ciFailed], workingDirectory: "{worktree_dir}")
        store.mutateAutomationFile { $0.automations = [rule] }
        return (store, RuleEditing(), rule.id)
    }

    private func rename(_ id: UUID, _ name: String, _ editing: RuleEditing, _ store: Store) throws {
        var draft = try XCTUnwrap(editing.draft(id, in: store))
        draft.rule.name = name
        editing.edit(draft)
    }

    func test_anEditIsKeptUntilSaved() throws {
        let (store, editing, id) = setUp()
        try rename(id, "Fix it", editing, store)
        editing.selected = Automation.handlerID  // another rule, and back
        XCTAssertEqual(editing.draft(id, in: store)?.rule.name, "Fix it")
        XCTAssertEqual(store.rules[0].name, "Fix failing CI")
        XCTAssertTrue(editing.save(id, in: store))
        XCTAssertEqual(store.rules[0].name, "Fix it")
        XCTAssertNil(editing.drafts[id])
    }

    func test_typedBackIsNoEdit() throws {
        let (store, editing, id) = setUp()
        try rename(id, "Fix it", editing, store)
        try rename(id, "Fix failing CI", editing, store)
        XCTAssertNil(editing.drafts[id])
    }

    func test_aChangeFromTheCommandLineIsNotOverwritten() throws {
        let (store, editing, id) = setUp()
        try rename(id, "Mine", editing, store)
        store.mutateAutomationFile { $0.automations[0].name = "Theirs" }
        XCTAssertFalse(editing.save(id, in: store))
        XCTAssertEqual(store.rules[0].name, "Theirs")
        XCTAssertEqual(editing.draft(id, in: store)?.rule.name, "Mine")
        editing.reload(id, in: store)
        XCTAssertEqual(editing.draft(id, in: store)?.rule.name, "Theirs")
        try rename(id, "Mine", editing, store)
        store.mutateAutomationFile { $0.automations[0].name = "Theirs again" }
        XCTAssertTrue(editing.save(id, in: store, anyway: true))
        XCTAssertEqual(store.rules[0].name, "Mine")
    }

    func test_aRuleRemovedMeanwhileKeepsItsEdits() throws {
        let (store, editing, id) = setUp()
        try rename(id, "Mine", editing, store)
        store.removeAutomation(id)
        XCTAssertEqual(editing.rules(in: store).map(\.name), ["Mine"])
        XCTAssertFalse(editing.save(id, in: store))
        editing.reload(id, in: store)
        XCTAssertTrue(editing.save(id, in: store))
        XCTAssertEqual(store.rules.map(\.name), ["Mine"])
    }

    /// The list's switch saves at once: no conflict with an unsaved edit, and Save does not turn it back.
    func test_theSwitchAndAnUnsavedEdit() throws {
        let (store, editing, id) = setUp()
        try rename(id, "Fix it", editing, store)
        editing.setEnabled(id, false, in: store)
        XCTAssertFalse(store.rules[0].enabled)
        XCTAssertEqual(store.rules[0].name, "Fix failing CI")
        XCTAssertTrue(editing.save(id, in: store))
        XCTAssertEqual(store.rules[0].name, "Fix it")
        XCTAssertFalse(store.rules[0].enabled)
    }

    func test_aNewRuleIsStoredOnlyWhenSaved() throws {
        let (store, editing, _) = setUp()
        editing.add()
        let id = try XCTUnwrap(editing.selected)
        XCTAssertEqual(editing.rules(in: store).count, 2)
        XCTAssertEqual(store.rules.count, 1)
        XCTAssertEqual(editing.draft(id, in: store)?.valid, false)
        editing.revert(id)
        XCTAssertEqual(editing.rules(in: store).count, 1)
    }

    /// Handle with Agent with no kinds stored means every kind: shown ticked, and that alone is no edit.
    func test_theHandlersEveryKind() throws {
        let store = Fixtures.sampleStore(), editing = RuleEditing()
        store.mutateAutomationFile { $0.handler.kinds = [] }
        let draft = try XCTUnwrap(editing.draft(Automation.handlerID, in: store))
        XCTAssertEqual(draft.rule.kinds, Set(AutomationCLI.kinds))
        XCTAssertFalse(draft.changed)
    }

    /// Another page takes the view away without ending the typing: a repository typed there is still added.
    func test_anotherPageKeepsATypedRepository() throws {
        let store = Fixtures.sampleStore()
        store.settings.watchedIssueRepos = []
        let host = NSHostingView(rootView: AnyView(RepositoriesTab(store: store).frame(width: 720, height: 900)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 900), styleMask: [.titled], backing: .buffered, defer: false)  // never shown
        window.isReleasedWhenClosed = false
        window.contentView = host
        func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        func fields(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { fields($0) + [$0 as? NSTextField].compactMap { $0 }.filter(\.isEditable) } }
        wait()
        let field = try XCTUnwrap(fields(host).first { $0.stringValue.isEmpty })
        window.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertText("octo-org/typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        wait()
        XCTAssertEqual(store.settings.watchedIssueRepos, [])
        host.rootView = AnyView(Text("Another page"))
        wait()
        XCTAssertEqual(store.settings.watchedIssueRepos, ["octo-org/typed"])
    }
}
