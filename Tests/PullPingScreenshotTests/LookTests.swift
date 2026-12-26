import AppKit
import PullPingCore
import SwiftUI
import XCTest
@testable import PullPing

/// The open pop-up: its words, colours by whose turn it is, the ring, and the selection and keys of its list.
@MainActor
final class LookTests: XCTestCase {
    private let store = Fixtures.sampleStore()
    private func pr(_ id: String) -> TrackedPR { store.tracked.prs[id]! }

    func test_headlineSaysHowThingsAre() {
        func say(_ needs: Int, _ open: Int, accounts: Bool = true, firstSync: Bool = false, failed: Bool = false) -> String {
            LookText.headline(needs: needs, open: open, accounts: accounts, firstSync: firstSync, failed: failed)
        }
        XCTAssertEqual(say(10, 20), "10 of 20 need you")
        XCTAssertEqual(say(1, 20), "1 of 20 needs you")
        XCTAssertEqual(say(0, 20), "Nothing needs you")
        XCTAssertEqual(say(0, 20, failed: true), "Clear, but not all loaded", "never a plain all-clear on old data")
        XCTAssertEqual(say(0, 0), "Nothing open")
        XCTAssertEqual(say(0, 0, firstSync: true), "Getting your pull requests")
        XCTAssertEqual(say(0, 0, firstSync: true, failed: true), "Nothing loaded yet")
        XCTAssertEqual(say(0, 0, accounts: false), "Welcome!")
    }

    /// The colour is whose turn it is, the icon the kind; the header's number is the Needs Me list's and the menu bar's.
    func test_statesAndKinds() {
        XCTAssertEqual(["PR_2", "PR_1", "PR_3", "PR_10", "PR_8", "PR_4", "PR_7", "PR_6"].map { LookState(pr($0)) },
                       [.fix, .ready, .turn, .waiting, .waiting, .quiet, .done, .quiet])
        XCTAssertEqual(["PR_2", "PR_3", "I_1", "D_1"].map { pr($0).kind.symbol }, [PullGlyph.symbol, PullGlyph.symbol, "exclamationmark", "quote.opening"])
        XCTAssertEqual(["PR_2", "PR_3", "I_1", "D_1"].map { pr($0).kind.word }, ["Pull request", "Pull request", "Issue", "Discussion"])
        let summary = LookSummary(store: store, scope: .all), needs = store.prs(.all, .needsMe).count
        XCTAssertEqual(summary.counts.filter(\.state.needsMe).reduce(0) { $0 + $1.count }, needs)
        XCTAssertEqual(summary.headline, "\(needs) of \(summary.counts.reduce(0) { $0 + $1.count }) need you")
        XCTAssertLessThanOrEqual(summary.counts.count, 5, "more arcs than that are unreadable")
        let calm = Fixtures.sampleStore()
        calm.setTracked { $0.prs = $0.prs.filter { $0.key == "PR_10" } }
        calm.statuses[Fixtures.work.id] = .badToken
        XCTAssertEqual(LookSummary(store: calm, scope: .account(Fixtures.work.id)).headline, "Clear, but not all loaded")
        XCTAssertEqual(LookSummary(store: calm, scope: .account(Fixtures.personal.id)).headline, "Nothing needs you", "another account's failure is not this one's")
    }

    /// VoiceOver says the kind first.
    func test_kindIsSaidFirst() {
        for (id, word) in [("PR_3", "Pull request, "), ("I_5", "Issue, "), ("D_1", "Discussion, ")] {
            XCTAssertTrue(LookRow.spoken(pr(id), account: nil, counting: Set(NeedReason.counted), now: Date()).hasPrefix(word), id)
        }
    }

    /// Dismiss: out of Needs Me and the counts, listed under Dismissed, and Undo puts it back unread as it was.
    func test_dismissAndUndo() {
        let before = store.prs(.all, .needsMe).count
        XCTAssertEqual(store.dismissTitle(["I_6"]), "No Reply Needed")
        XCTAssertEqual(store.dismissTitle(["I_5"]), "Dismiss")
        store.toggleDismissed(["I_5", "I_6"])
        XCTAssertEqual(store.prs(.all, .needsMe).count, before - 2)
        XCTAssertEqual(LookSummary(store: store, scope: .all).counts.filter(\.state.needsMe).reduce(0) { $0 + $1.count }, before - 2, "the ring too")
        XCTAssertEqual(Set(store.prs(.all, .mutedHidden).filter(\.hidden).map(\.id)), ["PR_16", "I_5", "I_6"])
        XCTAssertEqual(store.dismissTitle(["I_5"]), "Bring Back")
        XCTAssertEqual(store.justDismissed?.text, "Dismissed 2 items")
        store.undoManager.undo()
        XCTAssertNil(store.justDismissed)
        XCTAssertEqual(store.prs(.all, .needsMe).count, before)
        XCTAssertGreaterThan(Attention.unread(pr("I_5")), 0, "unread again")
        store.undoManager.redo()
        XCTAssertEqual(store.prs(.all, .needsMe).count, before - 2)
    }

    /// Every item that needs me says why in words, not only by its colour.
    func test_needsMeAlwaysHasAPill() {
        for pr in store.prs(.all, .needsMe) {
            let state = LookState(pr)
            XCTAssertTrue(pr.pills(counting: Set(NeedReason.counted)).contains { $0.level == state.level }, "\(pr.id): \(state)")
        }
        XCTAssertEqual(pr("I_6").pills(counting: Set(NeedReason.counted)).first?.text, "Reply needed")
        XCTAssertEqual(pr("PR_10").pills(counting: Set(NeedReason.counted)).map(\.text), pr("PR_10").chips.map(\.text), "nothing added when it waits on others")
    }

    func test_detailsAreFullSentences() {
        func details(_ id: String, agent: [String] = []) -> [String: [String]] {
            Dictionary(uniqueKeysWithValues: LookText.details(pr(id), counting: Set(NeedReason.counted), me: "dana", agent: agent, now: Date()).map { ($0.heading, $0.lines) })
        }
        let fix = details("PR_2", agent: ["A Claude session is linked to it."])
        XCTAssertEqual(LookText.step(pr("PR_2"), counting: Set(NeedReason.counted)), "Address the review, then push")
        XCTAssertNil(LookText.step(pr("PR_10"), counting: Set(NeedReason.counted)), "someone else's turn")
        XCTAssertEqual(fix["Reviewers"], ["carol asked for changes."])
        XCTAssertEqual(fix["Checks"], ["test (macos-14) failed. 1 of 2 passed."])
        XCTAssertEqual(fix["Agent"], ["A Claude session is linked to it."])
        XCTAssertEqual(details("PR_9")["Reviewers"], ["You asked for changes."])
        XCTAssertEqual(details("PR_1")["Checks"], ["All 2 checks passed."])
        XCTAssertEqual(details("PR_12")["Branch"]?.last, "GitHub merges it by itself when it is ready.")
        XCTAssertEqual(details("D_1")["Discussion"], ["Opened by dana in Q&A.", "No answer is marked yet."])
        XCTAssertNil(details("I_1")["Reviewers"], "pull requests only")
    }

    /// A row says a thing once: the last event is dropped when a pill says it, and the pills fit one line.
    func test_rowSaysItOnce() {
        func news(_ id: String) -> String? { pr(id).news(pr(id).pills(counting: Set(NeedReason.counted))) }
        XCTAssertNil(news("PR_2"), "the pill says CI failed")
        XCTAssertNil(news("PR_3"), "the pill says who asked")
        XCTAssertEqual(news("PR_1"), "alice approved", "the pill doesn't say who")
        var mention = pr("PR_10")  // waits on others, so its pill is not "Mentioned"
        mention.events = [PREvent(id: "M", prID: mention.id, kind: .mentioned, actor: "bob", at: Date(), summary: "", url: nil, isOwn: false)]
        XCTAssertEqual(mention.news(mention.pills(counting: Set(NeedReason.counted))), mention.events[0].line, "what no pill says stays")
        XCTAssertEqual(pr("PR_9").pills(counting: Set(NeedReason.counted)).first?.text, "Re-review · 2 pushes")
    }

    /// With something to do, only that is coloured; the calm states close the ring when nothing is.
    func test_ringShowsWhatNeedsMe() {
        XCTAssertEqual(LookRing.colored([(.fix, 1), (.turn, 8), (.waiting, 5), (.quiet, 2)]).map(\.state), [.fix, .turn])
        XCTAssertEqual(LookRing.colored([(.waiting, 5), (.quiet, 2)]).map(\.state), [.waiting, .quiet])
    }

    /// The arcs fill the circle in order, and a small share still shows.
    func test_ringArcs() {
        let arcs = LookRing.arcs([1, 200, 3])
        XCTAssertEqual(arcs.count, 3)
        XCTAssertTrue(arcs.allSatisfy { $0.to - $0.from > 0.01 })
        XCTAssertTrue(zip(arcs, arcs.dropFirst()).allSatisfy { $0.to < $1.from })
        XCTAssertLessThanOrEqual(arcs.last!.to, 1)
        XCTAssertTrue(LookRing.arcs([]).isEmpty)
        XCTAssertEqual(LookRing.arcs([4]).first?.to, 1, "one state: a closed ring")
    }

    func test_rangeSelection() {
        let rows = ["a", "b", "c", "d"]
        XCTAssertEqual(StatusPanelView.range("b", "d", rows), ["b", "c", "d"])
        XCTAssertEqual(StatusPanelView.range("d", "b", rows), ["b", "c", "d"])
        XCTAssertEqual(StatusPanelView.range(nil, "c", rows), ["c"])
        XCTAssertEqual(StatusPanelView.range("gone", "c", rows), ["c"])
        XCTAssertEqual(StatusPanelView.range("a", "gone", rows), [])
        XCTAssertEqual(StatusPanelView.clicked("b", [], ["a", "c"], anchor: "a", rows), ["b"])
        XCTAssertEqual(StatusPanelView.clicked("b", .command, ["a"], anchor: "a", rows), ["a", "b"])
        XCTAssertEqual(StatusPanelView.clicked("a", .command, ["a"], anchor: "a", rows), [])
        XCTAssertEqual(StatusPanelView.clicked("c", .shift, ["a"], anchor: "a", rows), ["a", "b", "c"])
    }

    // MARK: Keys

    /// Says it is key without ever being on screen, so SwiftUI gives the list its focus.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    private func open(_ store: Store) -> NSWindow {
        let suite = "PullPing.LookTests", defaults = UserDefaults(suiteName: suite)!  // one name: a removed domain still leaves its file
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let host = NSHostingView(rootView: StatusPanelView(store: store).defaultAppStorage(defaults))
        host.frame = NSRect(origin: .zero, size: StatusPanelView.size)
        let window = KeyWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        settle()
        return window
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }

    private func press(_ window: NSWindow, _ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                              isARepeat: false, keyCode: code)!)
        }
        settle()
    }

    private let down = String(UnicodeScalar(NSDownArrowFunctionKey)!), up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    private func rows(_ store: Store) -> [String] { Filter.needsMe.sections(store.prs(.all, .needsMe)).flatMap(\.prs).map(\.id) }
    private func muted(_ store: Store) -> Set<String> { Set(store.tracked.prs.values.filter(\.muted).map(\.id)).subtracting(["PR_6"]) }

    /// Few items: the groups are open, and an item that waits on others but has news for me is listed once, so the arrows reach the end.
    func test_arrowsReachOpenGroups() {
        store.setTracked { state in
            state.prs = state.prs.filter { ["PR_2", "PR_10", "PR_8"].contains($0.key) }
            state.prs["PR_10"]!.lastReadAt = nil
            state.prs["PR_10"]!.events.append(PREvent(id: "C1", prID: "PR_10", kind: .comment, actor: "bob", at: Date(), summary: "One question", url: nil, isOwn: false))
        }
        XCTAssertTrue(rows(store).contains("PR_10"), "it needs me")
        let window = open(store)
        for _ in 0..<3 { press(window, down, code: 125, .function) }
        press(window, "m", code: 46)
        XCTAssertEqual(muted(store), ["PR_8"], "the third row is the group's")
    }

    /// Arrows walk the list from the top without a click, ⇧ extends, and the letter keys act on the selection (M mutes).
    func test_keysWalkAndAct() {
        let rows = rows(store)
        let window = open(store)
        press(window, down, code: 125, .function)
        press(window, down, code: 125, .function)
        press(window, up, code: 126, .function)
        press(window, down, code: 125, [.function, .shift])
        press(window, "m", code: 46)
        XCTAssertEqual(muted(store), Set(rows.prefix(2)))
        XCTAssertTrue(window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil) ?? false, "⌘A's menu item reaches the list")
        settle()
        press(window, "d", code: 2)
        XCTAssertTrue(Set(rows).isSubset(of: store.tracked.prs.values.filter(\.hidden).map(\.id) + rows.prefix(2)))
    }
}
