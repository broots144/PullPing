import AppKit
import PullPingCore
import SwiftUI

/// A Run button on a panel: an automation in ask mode, or Handle with Agent.
struct PanelAction {
    let id: UUID  // the automation (Handle with Agent: `Automation.handlerID` / `handlerResumeActionID` / `handlerMenuActionID`)
    let title: String
    let run: @MainActor () -> Void
    /// Set: the same run, opened without showing its session (`OpenFocus.keep`); the pop-up adds an icon button for it beside
    /// its first run button. nil where it can't (a custom command target, Go to Session, a background run).
    // Before `menu`: a trailing closure after `run:` still means the menu.
    var quiet: (@MainActor () -> Void)? = nil
    /// Set: an icon-only chevron that pops this menu up (Handle with Agent's other choices); `title` is its label.
    var menu: (@MainActor () -> NSMenu)? = nil
    /// A note's button symbol; nil = a gear (Open Settings).
    var symbol: String? = nil
    /// false: a button that does not keep its pop-up open the way an offer to answer does.
    var keepsOpen = true
    /// The tooltip: which agent, where, and whether it resumes or starts new; nil = `NotificationContent.runHelp`.
    var help: String? = nil
}

/// A run PullPing started, or failed to start, on a pull request: its pop-up (or group row) shows this line instead of its
/// buttons. Running, it goes `NotificationPanels.runDismissSeconds` later; a failure stays until closed.
struct RunLine: Equatable {
    /// `waiting`: its rule's delay is not over (`PanelModel.starts`); this one keeps the buttons.
    enum Phase: Equatable { case waiting, starting, running, failed }
    var phase: Phase
    var text: String
    /// One line per update: a later line cancels an earlier one's dismissal.
    var id = UUID()
}

/// What one panel shows; coalescing updates it in place.
@MainActor @Observable final class PanelModel {
    var pr: TrackedPR
    var events: [PREvent]
    var alert: Bool
    var account: String?
    var actions: [PanelAction]
    /// A note panel instead of a pull request's (`pr` is then a placeholder): its title, text and `actions`.
    var note: (title: String, text: String)?
    /// Settings › Pop-ups, resolved once when the panel appears (`NotificationPanels.add`).
    var style = AlertStyle.island
    /// A Capsule or Island kept open: the pin, or an automation offer to answer.
    var pinned = false
    /// The group block's items, newest first (each a pull request's or a note's model, as its own panel would have it).
    var rows: [PanelModel] = []
    /// The group block's open rows and room (Settings › Pop-ups › Updates in a group).
    let block = PopupBlockState()
    /// The account's login: "@login" is highlighted in the quote.
    var me: String?
    /// Snoozed from the pop-up and back: when it was snoozed ("⏰ Snoozed 1 h ago").
    var snoozedAt: Date?
    /// A run on it started or failed: shown instead of the buttons (`NotificationPanels.setRun`).
    var run: RunLine?
    /// An automatic run that has not started, and what it waits for: the "Next:" line.
    var waiting: String?
    /// "Starts at 14:30 · Review" with Run Now and Cancel: a rule that waits before it starts (`Store.startsLine`).
    var starts: (line: RunLine, actions: [PanelAction])?

    init(pr: TrackedPR, events: [PREvent], alert: Bool, account: String?, actions: [PanelAction] = []) {
        self.pr = pr; self.events = events; self.alert = alert; self.account = account; self.actions = actions
    }
}

/// Per-style geometry. Capsule and Island keep a fixed panel frame (the open size plus a transparent inset for their
/// SwiftUI shadow); the shape opens inside it. The window server passes clicks through fully transparent pixels (MeetAlert
/// spike 2026-12-09), so the empty area never blocks what is below. Never set `ignoresMouseEvents`: even `false` turns that off.
/// The group block works the same way: its panel is sized for five open rows and the card grows downward inside it.
extension AlertStyle {
    var expanded: CGSize { CGSize(width: Theme.panelWidth, height: expandedHeight) }
    var collapsed: CGSize? { collapsedHeight.map { CGSize(width: Theme.panelWidth, height: $0) } }
    var panelSize: CGSize { CGSize(width: expanded.width + 2 * inset, height: expanded.height + inset) }
}

/// Custom chrome on purpose (PRN-5): a notification must not take focus or activate the app, and
/// `UNUserNotificationCenter` would need a permission prompt. Never key (no `canBecomeKey` override), so
/// typing in another app can never act on a panel; every action also lives in the status panel and menus.
private final class NotificationNSPanel: NSPanel {}

/// Clicks reach the buttons even though the panel never becomes key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One panel top-right, never more: a lone pop-up in its case's style, or, from the second item on, the group block (one card,
/// a row per item, newest first). Nothing ever moves another window; while the pointer is on the pop-up, changes that would
/// move its rows wait until it leaves (`held`).
@MainActor
final class NotificationPanels {
    static let shared = NotificationPanels()
    /// Set once at launch.
    weak var store: Store?

    private final class Entry {
        let prID: String  // an item's id, `previewID` or `digestID`
        let panel: NSPanel
        let model: PanelModel
        var autoHide: Int
        /// The pointer is on it: the hide timer waits for it to leave (a row dropped or joined mid-read restarts nothing).
        var hovering = false
        /// Where the pointer is: the pop-up, or its menu (`PopupFloatPanels`); `hovering` is either.
        var onPopup = false, onChild = false
        var hide: Task<Void, Never>?
        /// Changes that arrived while the pointer was on it: they would move or resize what it points at, so they wait for it
        /// to leave (`held`).
        var pending: [() -> Void] = []
        init(prID: String, panel: NSPanel, model: PanelModel, autoHide: Int) {
            self.prID = prID; self.panel = panel; self.model = model; self.autoHide = autoHide
        }
    }

    /// The panel on screen.
    private var current: Entry?
    /// A real pop-up set aside while Settings' Preview has the screen: back when the preview closes or anything new arrives
    /// (a made-up pop-up never hides a real one).
    private var parked: Entry?
    private var nextAnnouncement = Date.distantPast
    /// A button on the pop-up is running: what it changes (its row goes) applies at once, pointer or not.
    private var acting = false
    /// Run lines by pull request, for a pop-up that comes after its run started (an automatic run starts before its pop-up shows).
    private var runs: [String: RunLine] = [:]
    static let runDismissSeconds = 5
    /// Tooltips and the Snooze menu of the pop-up on screen.
    private let floats = PopupFloatPanels()
    private static let margin: CGFloat = 12
    private static let handlerIDs: Set<UUID> = [Automation.handlerID, Automation.handlerResumeActionID, Automation.handlerMenuActionID]
    /// Settings › Pop-ups' Preview panel.
    static let previewID = "preview"
    static let digestID = "digest"

    /// Where a new item goes, by what is on screen (`shown`: its id; the preview steps aside first): nothing, a lone item
    /// (the two fold into a new group block) or the block (it joins). Notes count like pull requests.
    enum Placement: Equatable { case own, newDigest, intoDigest }
    static func placement(shown: String?) -> Placement {
        switch shown {
        case nil, previewID: .own
        case digestID: .intoDigest
        default: .newDigest
        }
    }

    /// A panel about one pull request: not a note, the preview or the group block.
    static func isItemPanel(_ prID: String, note: Bool) -> Bool { prID != previewID && prID != digestID && !note }

    /// An offer to answer: a Run button (Handle with Agent's buttons don't count).
    static func hasOffer(_ model: PanelModel) -> Bool { model.actions.contains { $0.keepsOpen && !handlerIDs.contains($0.id) } }

    /// A group row that starts open, like its lone panel would be: a note, an offer to answer, or a fix (changes requested,
    /// CI failed, conflicts).
    static func isUrgent(_ model: PanelModel) -> Bool {
        model.note != nil || model.run != nil || hasOffer(model) || Notify.popupCase(model.events, pr: model.pr) == .fix
    }

    /// A panel the hide timer leaves alone: an alert, a pinned one, or a block holding an alert or an offer to answer among the
    /// rows it shows (its Run button would go before it can be used; a lone panel with an offer starts pinned).
    static func staysUp(_ model: PanelModel) -> Bool {
        model.alert || model.pinned || model.rows.prefix(PopupBlockLayout.maxRows).contains { $0.alert || hasOffer($0) || $0.run?.phase == .failed }
    }

    /// Whether a change waits for the pointer to leave: it does while the pointer is on the pop-up, unless one of the pop-up's
    /// own buttons made it.
    static func holds(hovering: Bool, acting: Bool) -> Bool { hovering && !acting }

    /// The entry an item would be in: the real one a preview set aside, or the one on screen.
    private func entry(for prID: String) -> Entry? { prID != Self.previewID && isPreviewShowing ? parked : current }

    /// The model showing `prID`: the lone panel or a block row.
    private func model(showing prID: String) -> PanelModel? {
        guard let entry = entry(for: prID) else { return nil }
        return entry.prID == prID ? entry.model : entry.model.rows.first { $0.pr.id == prID }
    }

    /// Queues `change` on the panel on screen while the pointer is on it (`holds`); true when queued.
    private func held(_ change: @escaping () -> Void) -> Bool {
        guard let entry = current, Self.holds(hovering: entry.hovering, acting: acting) else { return false }
        if entry.pending.isEmpty {
            // A lost hover exit (a menu opened over the pop-up) must not hold news back for good: they come after 10 s at most.
            Task { [weak self, weak entry] in
                try? await Task.sleep(for: .seconds(Self.holdLimit))
                guard let self, let entry, self.current === entry else { return }
                self.flush(entry)
            }
        }
        entry.pending.append(change)
        return true
    }

    static let holdLimit = 10

    /// Runs what waited for the pointer, in order.
    private func flush(_ entry: Entry) {
        let pending = entry.pending
        entry.pending = []
        let wasHovering = entry.hovering
        entry.hovering = false  // replayed changes apply now, not queue again
        pending.forEach { $0() }
        if current === entry {
            entry.hovering = wasHovering
            if wasHovering { entry.hide?.cancel() }  // a replay's hide timer must not close it under the pointer
        }
    }

    /// Runs a pop-up button's action: the row it closes goes at once.
    private func act(_ run: () -> Void) {
        acting = true
        defer { acting = false }
        run()
    }
    private(set) var lastPreviewCase = PopupCase.review
    private(set) var isDigestPreview = false
    var isPreviewShowing: Bool { current?.prID == Self.previewID }

    /// `actions`: Run and Handle with Agent buttons, offers first.
    /// `snoozedAt`: a pop-up snoozed from the pop-up coming back (`Store.tick`).
    func show(pr: TrackedPR, events: [PREvent], alert: Bool, account: String?, autoHide: Int, actions: [PanelAction] = [], snoozedAt: Date? = nil,
              waiting: String? = nil) {
        if held({ [weak self] in self?.show(pr: pr, events: events, alert: alert, account: account, autoHide: autoHide, actions: actions, snoozedAt: snoozedAt, waiting: waiting) }) { return }
        endPreview()
        if let model = model(showing: pr.id) {
            model.pr = pr
            model.waiting = waiting
            model.starts = store?.startsLine(pr.id)
            model.snoozedAt = snoozedAt ?? model.snoozedAt
            // A new reminder replaces the old one: "still waiting" once, not a line per interval.
            if events.contains(where: { $0.kind == .reviewReminder }) { model.events.removeAll { $0.kind == .reviewReminder } }
            model.events += events.filter { new in !model.events.contains { $0.id == new.id } }
            // Handle with Agent's buttons are replaced as a set (a link may have appeared) and stay after the offers.
            if actions.contains(where: { Self.handlerIDs.contains($0.id) }) { model.actions.removeAll { Self.handlerIDs.contains($0.id) } }
            for new in actions {  // a newer offer of the same automation replaces the older one (its event)
                if let i = model.actions.firstIndex(where: { $0.id == new.id }) { model.actions[i] = new } else { model.actions.append(new) }
            }
            model.actions = model.actions.filter { !Self.handlerIDs.contains($0.id) } + model.actions.filter { Self.handlerIDs.contains($0.id) }
            model.alert = model.alert || alert
            if model.run?.phase == .failed { model.run = nil }  // news brings the buttons back
            if let line = runs[pr.id] { Self.apply(line, to: model) }
            if let block = current, block.prID == Self.digestID, let row = block.model.rows.firstIndex(where: { $0 === model }) {
                block.model.rows.insert(block.model.rows.remove(at: row), at: 0)  // newest first
                block.model.alert = block.model.alert || alert
                SupportPrompt.shared.makeWay()  // news keeps arriving: no support card right after it
            } else if !model.pinned, Self.hasOffer(model) {  // an offer to answer opens it
                model.pinned = true
            }
            scheduleHide(seconds: autoHide)
            announce(model)
            return
        }
        let model = PanelModel(pr: pr, events: events, alert: alert, account: account, actions: actions)
        model.snoozedAt = snoozedAt
        model.waiting = waiting
        model.starts = store?.startsLine(pr.id)
        if let line = runs[pr.id] { Self.apply(line, to: model) }
        place(model, autoHide: autoHide)
    }

    /// An alert that is not about a pull request, with its buttons (e.g. "a CLI change made this automation automatic"); a
    /// newer note with the same `id` replaces it in place. Beside anything else it is a row of the group block.
    func show(note: String, title: String, id key: UUID, actions: [PanelAction]) {
        if held({ [weak self] in self?.show(note: note, title: title, id: key, actions: actions) }) { return }
        endPreview()
        let id = "note:\(key)"
        if let model = model(showing: id) {
            (model.note, model.actions) = ((title, note), actions)
            announce(model)
            return
        }
        let model = PanelModel(pr: TrackedPR(id: id, accountID: key, firstTrackedAt: Date()), events: [], alert: true, account: nil, actions: actions)
        model.note = (title, note)
        place(model, autoHide: 0)
    }

    /// A new item: its own panel, or a row of the group block (a lone panel on screen folds into a new block with it).
    private func place(_ model: PanelModel, autoHide: Int) {
        model.me = store?.account(model.pr.accountID)?.login
        switch Self.placement(shown: current?.prID) {
        case .own:
            add(prID: model.pr.id, model, autoHide: autoHide)
        case .intoDigest:
            let block = current!.model
            block.rows.insert(model, at: 0)
            block.alert = block.alert || model.alert
            SupportPrompt.shared.makeWay()
            scheduleHide(seconds: autoHide)
            announce(block)
        case .newDigest:
            let lone = current!.model
            let block = PanelModel(pr: TrackedPR(id: Self.digestID, accountID: model.pr.accountID, firstTrackedAt: Date()), events: [],
                                   alert: model.alert || lone.alert, account: nil)
            block.rows = [model, lone]
            remove()
            add(prID: Self.digestID, block, autoHide: autoHide, style: .digest)
        }
        Analytics.shown(model, style: current?.prID == Self.digestID ? .digest : model.style, offered: Self.hasOffer(model))
    }

    /// Settings › Pop-ups: a made-up notification of `c` in `style`. It stays until closed and its buttons only close it. Never goes
    /// through Store (no sound, phone push or Activity entry). A real pop-up on screen steps aside until it closes.
    func showPreview(_ c: PopupCase, style: AlertStyle) {
        (lastPreviewCase, isDigestPreview) = (c, false)
        preview(PanelModel.sample(c), style: style)
    }

    /// Settings › Pop-ups: a made-up group block, like `showPreview`.
    func showDigestPreview() {
        isDigestPreview = true
        preview(PanelModel.sampleDigest(), style: .digest)
    }

    private func preview(_ model: PanelModel, style: AlertStyle) {
        if isPreviewShowing {
            let waiting = current?.pending ?? []  // real items that came while the old preview was pointed at
            remove(restore: false, replay: false)
            add(prID: Self.previewID, model, autoHide: 0, style: style)
            current?.pending = waiting
            return
        } else if let real = current {
            real.hide?.cancel()
            floats.detach(real.panel)
            real.panel.orderOut(nil)
            (parked, current) = (real, nil)
        }
        add(prID: Self.previewID, model, autoHide: 0, style: style)
    }

    /// The preview closes and the real pop-up it set aside comes back.
    private func endPreview() { if isPreviewShowing { remove() } }

    /// Handle with Agent's buttons on an open panel, swapped in place (a found session arrived); no panel, nothing.
    func replaceHandlerActions(prID: String, _ actions: [PanelAction]) {
        if held({ [weak self] in self?.replaceHandlerActions(prID: prID, actions) }) { return }
        // Only on a panel whose events show the handler (its kinds), as `Store.show` decides.
        guard let model = model(showing: prID), store?.handler.handlerEvent(in: model.events, on: model.pr) != nil else { return }
        model.actions = model.actions.filter { !Self.handlerIDs.contains($0.id) } + actions
    }

    /// A run's line on the pull request's pop-up or group row, now or when it shows: its buttons give way to `line` (not an
    /// offer's Run button: that one stays). Running, the pop-up (or row) goes `runDismissSeconds` after the run started, or
    /// when the pointer leaves; failed, it stays until closed. True when a pop-up shows it.
    /// Not held for the pointer: the click that started the run is usually still on it.
    @discardableResult
    func setRun(prID: String, _ line: RunLine) -> Bool {
        runs[prID] = line.phase == .failed ? nil : line  // a failure is about this pop-up, not a later one
        let model = model(showing: prID)
        if let model, Self.apply(line, to: model), line.phase == .failed {
            entry(for: prID)?.hide?.cancel()
            AccessibilityNotification.Announcement(line.text).post()
        }
        if line.phase == .running {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.runDismissSeconds))
                guard let self, Self.dismissesRun(scheduled: line, now: self.runs[prID]) else { return }
                self.runs[prID] = nil
                self.dismissRun(prID: prID, line)
            }
        }
        return model?.run == line
    }

    /// After every reload: the waiting lines on screen follow the file (cancelled, started, another delay). Not held for the pointer,
    /// which is usually on the button that did it.
    func refreshDelayed(from store: Store) {
        for model in [current, parked].compactMap({ $0?.model }).flatMap({ [$0] + $0.rows }) where Self.isItemPanel(model.pr.id, note: model.note != nil) {
            let new = store.startsLine(model.pr.id)
            if new?.line != model.starts?.line { model.starts = new }
        }
    }

    /// The timed end of a running line: the pop-up or row goes only while it still shows that line (rechecked after the pointer).
    private func dismissRun(prID: String, _ line: RunLine) {
        if held({ [weak self] in self?.dismissRun(prID: prID, line) }) { return }
        if model(showing: prID)?.run == line { dismiss(prID: prID) }
    }

    /// The run line on a pop-up: it opens (a Capsule or Island is pinned, a group row starts open) to show it. An offer to
    /// answer keeps its Run button: only a failure replaces it. True when applied.
    @discardableResult
    static func apply(_ line: RunLine, to model: PanelModel) -> Bool {
        guard line.phase == .failed || !hasOffer(model) else { return false }
        model.run = line
        model.pinned = true
        return true
    }

    /// A running line's timer ends it only if no newer line (a failure, another run) replaced it.
    static func dismissesRun(scheduled: RunLine, now: RunLine?) -> Bool { now == scheduled }

    /// The pull request's pop-up shows a run line: a button that started the run leaves it up.
    func showsRun(_ prID: String) -> Bool { model(showing: prID)?.run != nil }

    /// Drops an item's pop-up or block row. A preview on screen stays: the item goes from the pop-up it set aside.
    func dismiss(prID: String) {
        // Queued even when not shown yet: its `show` may be waiting for the pointer too.
        if entry(for: prID) === current, held({ [weak self] in self?.dismiss(prID: prID) }) { return }
        guard let entry = entry(for: prID), entry.prID == prID || entry.model.rows.contains(where: { $0.pr.id == prID }) else { return }
        Analytics.left(prID, .resolved)  // a button that caused it logged first
        let gone = entry.prID == prID || entry.model.rows.count == 1
        if !gone {
            // shortcut: a block down to one row stays a block (no shape change under the pointer) until it hides or is closed.
            let block = entry.model
            block.rows.removeAll { $0.pr.id == prID }
            block.alert = block.rows.contains { $0.alert }
            if entry === current { scheduleHide(seconds: entry.autoHide) }
        } else if entry === current {
            remove()
        } else {
            close(entry)
            parked = nil
        }
    }

    /// Everything goes, also what waited for the pointer.
    func dismissAll() {
        [current, parked].compactMap { $0 }.forEach { Analytics.left($0.model, .closedAll) }
        remove(restore: false, replay: false)
        if let parked { close(parked) }
        parked = nil
    }

    /// After a poll: a panel that asked for my review keeps only what the refreshed item still asks (`Notify.stillAsking`), and
    /// goes when nothing is left (approved, request removed, merged, untracked); so does a panel whose item was merged or
    /// closed (a conflict or CI failure asks nothing then). Waits while a preview has the screen.
    func dropStaleReviews(_ prs: [String: TrackedPR]) {
        guard let current, !isPreviewShowing else { return }
        if held({ [weak self] in self?.dropStaleReviews(prs) }) { return }
        let reviewKinds: Set<EventKind> = [.reviewRequested, .reviewReminder, .newCommits, .reviewDismissed, .readyForReview]
        for model in [current.model] + current.model.rows {
            // Review asks only; a draft keeps its panel (it never waits on me, so the check would close it unread), and so does
            // one with an automation offer (its Run button would go before it can be used).
            let prID = model.pr.id
            guard Self.isItemPanel(prID, note: model.note != nil), prs[prID]?.isDraft != true, !Self.hasOffer(model),
                  model.events.contains(where: { reviewKinds.contains($0.kind) }) || prs[prID].map({ $0.state != .open }) == true
            else { continue }
            let left = prs[prID].map { Notify.stillAsking(model.events, pr: $0) } ?? []
            guard left.count < model.events.count else { continue }
            if left.isEmpty { dismiss(prID: prID); continue }
            model.pr = prs[prID]!
            model.events = left
            if store?.handler.handlerEvent(in: left, on: model.pr) == nil { model.actions.removeAll { Self.handlerIDs.contains($0.id) } }
        }
    }

    var isEmpty: Bool { current == nil }

    /// `style`: the preview's or the block's; otherwise Settings › Pop-ups for the panel's case.
    private func add(prID: String, _ model: PanelModel, autoHide: Int, style: AlertStyle? = nil) {
        let preview = prID == Self.previewID
        if !preview { SupportPrompt.shared.makeWay() }  // a new panel comes first: a support card on screen counts as a snooze
        guard let screen = Self.screenUnderMouse() else { return }
        // shortcut: the style is resolved once; a stronger event coalescing in later changes the words, not the shape under the
        // pointer. Restyle on coalesce if a quiet Island that turned into a CI failure should grow.
        let c: PopupCase = model.note != nil ? .note : Notify.popupCase(model.events, pr: model.pr)
        model.style = style ?? store?.settings.alertStyle(for: c) ?? c.defaultStyle
        model.pinned = Self.hasOffer(model) || model.run != nil  // an offer to answer, or a run line, starts open
        model.block.always = store?.settings.groupRows == .alwaysExpanded
        let frame = Self.frame(model.style, in: screen.visibleFrame)
        model.block.room = frame.height - model.style.inset
        let panel = NotificationNSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false  // owned by `current`; avoids AppKit double release on close()
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hasShadow = model.style.inset == 0  // Capsule, Island and the block draw their own shadow inside the transparent inset
        panel.backgroundColor = .clear
        panel.isOpaque = false
        let entry = Entry(prID: prID, panel: panel, model: model, autoHide: autoHide)
        let close = { [weak self, weak entry] in
            guard let self, let entry, self.current === entry else { return }
            Analytics.left(entry.model, .dismissed)
            self.remove()
        }
        let content = NotificationContent(
            model: model,
            onOpen: { [weak self] in
                guard let self, let store, !preview else { return close() }
                if prID != Self.digestID { Analytics.left(prID, .open); act { store.open(prID) } } else { Analytics.left(model, .openApp); close(); MainWindow.shared.show() }
            },
            onSnooze: { [weak self] option in if preview { close() } else { self?.snooze(prID, option) } },
            onMute: { [weak self] in if preview { close() } else { Analytics.left(prID, .mute); self?.act { self?.store?.setMuted([prID], true) } } },
            onDismissItem: { [weak self] in if preview { close() } else { self?.dismissItem(prID) } },
            onDismiss: close,
            openPR: { [weak self] id in if preview { close() } else { Analytics.left(id, .open); self?.act { self?.store?.open(id) } } },
            dismissPR: { [weak self] id in if preview { close() } else { Analytics.left(id, .dismissedRow); self?.act { self?.dismiss(prID: id) } } },
            snoozePR: { [weak self] id, option in if preview { close() } else { self?.snooze(id, option) } },
            mutePR: { [weak self] id in if preview { close() } else { Analytics.left(id, .mute); self?.act { self?.store?.setMuted([id], true) } } },
            dismissItem: { [weak self] id in if preview { close() } else { self?.dismissItem(id) } },
            onHover: { [weak self, weak entry] hovering in
                guard let self, let entry else { return }
                self.hover(entry, popup: hovering)
            },
            onPin: { [weak self, weak entry] in
                guard let self, let entry, self.current === entry else { return }
                model.pinned.toggle()
                // Unpinned, the pointer is still on the pin: leaving the panel restarts the hide timer.
                if model.pinned { entry.hide?.cancel() }
            })
        let host = FirstMouseHostingView(rootView: content.environment(\.popupFloats, floats.floats))
        host.sizingOptions = []
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        current = entry
        attachFloats(entry)
        scheduleHide(seconds: autoHide)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25  // a fade only: no slide, so Reduce Motion needs no special case
            panel.animator().alphaValue = 1
        }
        announce(model)
    }

    /// The pointer moved onto or off the pop-up (`popup`) or its menu (`child`): on either, the hide timer and
    /// changes wait (`held`); off both, what arrived meanwhile comes, in order, and the timer restarts.
    private func hover(_ entry: Entry, popup: Bool? = nil, child: Bool? = nil) {
        guard current === entry else { return }
        if let popup { entry.onPopup = popup }
        if let child { entry.onChild = child }
        let hovering = entry.onPopup || entry.onChild
        guard hovering != entry.hovering else { return }
        entry.hovering = hovering
        if hovering { entry.hide?.cancel(); return }
        flush(entry)
        if current === entry { scheduleHide(seconds: entry.autoHide) }
    }

    private func attachFloats(_ entry: Entry) {
        floats.attach(entry.panel) { [weak self, weak entry] inside in
            guard let self, let entry else { return }
            self.hover(entry, child: inside)
        }
    }

    /// The pop-up's Snooze ⌄ for one item: a time hides it and brings the same pop-up back then; nil (When it changes) only
    /// hides it, the next update notifies as usual.
    private func snooze(_ prID: String, _ option: Snooze?) {
        let events = model(showing: prID)?.events ?? []
        Analytics.left(prID, .snooze, detail: option?.title ?? "When it changes")
        act { store?.snoozePopup(prID, option, events: events) }
    }

    private func dismissItem(_ prID: String) {
        Analytics.left(prID, .dismissItem)
        act { store?.setDismissed([prID], true) }
    }

    /// Banners hide after `seconds`; alerts stay. Hover cancels (see `onHover`).
    private func scheduleHide(seconds: Int) {
        guard let entry = current else { return }
        entry.hide?.cancel()
        if seconds > 0 { entry.autoHide = seconds }  // a note (0) joining a block keeps the block's banner timing
        guard !entry.hovering, !Self.staysUp(entry.model), entry.prID != Self.previewID else { return }
        let wait = entry.autoHide > 0 ? entry.autoHide : store?.settings.autoHideSeconds ?? 8
        entry.hide = Task { [weak self, weak entry] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, let entry, self.current === entry else { return }
            Analytics.left(entry.model, .autoHidden)
            self.remove()
        }
    }

    /// Closes the panel on screen; a closing preview brings back what it set aside (`restore`). What waited for the pointer
    /// then comes (`replay`).
    private func remove(restore: Bool = true, replay: Bool = true) {
        guard let entry = current else { return }
        current = nil
        close(entry)
        if restore, entry.prID == Self.previewID, let back = parked {
            parked = nil
            current = back
            back.panel.orderFrontRegardless()
            attachFloats(back)
            scheduleHide(seconds: back.autoHide)
        }
        let pending = entry.pending
        entry.pending = []
        if replay { pending.forEach { $0() } }
    }

    private func close(_ entry: Entry) {
        entry.hide?.cancel()
        floats.detach(entry.panel)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            entry.panel.animator().alphaValue = 0
        }, completionHandler: {
            // close, not orderOut: a hidden panel keeps its SwiftUI view alive (MeetAlert CPU leak).
            entry.panel.contentView = nil
            entry.panel.close()
        })
    }

    /// The panel is never key and the app never active, so VoiceOver gets an announcement (A11Y-6), ≤ 1 per 0.5 s. A block
    /// says how many it holds, then its newest row.
    private func announce(_ model: PanelModel) {
        let item = model.rows.first ?? model
        var text = item.note.map { "\($0.title). \($0.text)" }
            ?? "\(Notify.lead(item.events, pr: item.pr).map { $0.reason?.panelTitle ?? PopupText.kindTitle($0.event, pr: item.pr) } ?? "Update"): \(item.pr.repo) number \(item.pr.number), \(item.pr.title)"
        if !model.rows.isEmpty { text = "\(model.rows.count) updates. Newest: \(text)" }
        let at = max(Date(), nextAnnouncement)
        nextAnnouncement = at.addingTimeInterval(0.5)
        Task {
            try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow)))
            AccessibilityNotification.Announcement(text).post()
        }
    }

    private static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Top-right, the top edge `margin` under the visible frame's top; the height capped to the visible frame (the block then
    /// shows fewer rows). Fixed for the panel's life: a block row opening grows the card inside it, never the window.
    static func frame(_ style: AlertStyle, in visible: NSRect) -> NSRect {
        let size = style.panelSize
        let height = min(size.height, visible.height - 2 * margin)
        return NSRect(x: visible.maxX - margin - style.expanded.width - style.inset, y: visible.maxY - margin - height,
                      width: size.width, height: height)
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("unused") }

    @objc private func fire() { run() }
}


/// The app's style enum is the pop-up kit's shape (PopupStyles.swift).
typealias PopupShape = AlertStyle

/// A notification panel: the pop-up kit's view (PopupStyles.swift) with this panel's content.
struct NotificationContent: View {
    let model: PanelModel
    let onOpen: () -> Void
    /// Snooze ⌄: a time, or nil for When it changes.
    let onSnooze: (Snooze?) -> Void
    let onMute: () -> Void
    /// Dismiss: the item leaves Needs Me, and this pop-up closes with it (`Store.setDismissed`).
    var onDismissItem: () -> Void = {}
    /// The ✕: only this pop-up goes.
    let onDismiss: () -> Void
    /// A block row: open its pull request, drop the row (after a Run, or its ✕), snooze or mute it.
    var openPR: (String) -> Void = { _ in }
    var dismissPR: (String) -> Void = { _ in }
    var snoozePR: (String, Snooze?) -> Void = { _, _ in }
    var mutePR: (String) -> Void = { _ in }
    var dismissItem: (String) -> Void = { _ in }
    let onHover: (Bool) -> Void
    var onPin: () -> Void = {}
    /// Review renders and Guide pictures: a Capsule or Island drawn open, without hover.
    var forceExpanded = false

    var body: some View {
        PopupView(shape: model.style, content: content, width: Theme.panelWidth, pinned: model.pinned, forceExpanded: forceExpanded,
                  onTap: model.note == nil && model.rows.isEmpty ? onOpen : nil, onDismiss: onDismiss, onPin: onPin, onHover: onHover,
                  block: model.block)
    }

    /// The event that asks the most of me (`Notify.lead`): the panel's title, symbol and level, and its words.
    private var lead: (event: PREvent, reason: NeedReason?)? { Notify.lead(model.events, pr: model.pr) }
    /// Steps the sentence above them says already ("riley asked you to review").
    static let plainSteps: Set<String> = ["Review it", "Merge it", "Take a look"]

    /// "now", "4 min", "2 h", "3 d".
    // shortcut: set when the row is built, it doesn't tick; use a TimelineView if groups stay up for long.
    static func ago(_ date: Date, now: Date = Date()) -> String { PopupText.age(date, now: now) }

    private var noun: String { model.pr.noun }
    private var short: String { model.pr.isPullRequest ? "PR" : model.pr.noun }

    /// What a Run button does, in its tooltip.
    static func runHelp(_ title: String) -> String {
        switch title {
        case "Resume Session": "Resume Session: switch to the agent session already working on this PR"
        case "Resume Earlier": "Resume Earlier: continue the agent session found for this PR"
        case "New Session": "New Session: start a fresh agent session for this PR"
        case "Handle with Agent": "Handle with Agent: start an agent on this PR with your handler prompt"
        case "Triage": "Triage: draft labels and a reply in the background (nothing is posted)"
        case _ where title.hasSuffix(" in Background"): "\(title): the agent writes a draft for you (nothing is posted)"
        default: "\(title): start the agent in a terminal"
        }
    }

    /// Snooze ⌄'s menu: a time brings the same pop-up back then; When it changes waits for the next update; Mute silences it.
    static func snoozeMenu(noun: String, _ pick: @escaping (Snooze?) -> Void, mute: @escaping () -> Void) -> [PopupMenuItem] {
        [PopupMenuItem(title: "Hide now, show this pop-up again:", header: true)]
            + Snooze.allCases.map { option in PopupMenuItem(title: option.menuTitle) { pick(option) } }
            + [PopupMenuItem(title: "When it changes (next update only)") { pick(nil) },
               PopupMenuItem(divider: true), PopupMenuItem(title: "Silence instead", header: true),
               PopupMenuItem(title: "Mute this \(noun)…", run: mute)]
    }

    /// "riley pushed 4e1d0aa", "CI passed", "sam approved": another update in "+N more".
    static func shortLine(_ event: PREvent) -> String {
        event.kind == .newCommits && !event.summary.isEmpty ? "\(event.actor) \(event.summary)" : event.line
    }

    var content: PopupContent {
        if !model.rows.isEmpty {
            return PopupContent(
                level: .info, symbol: "tray",
                state: "\(model.rows.count) \(model.rows.count == 1 ? "update" : "updates")",
                stateDetail: "newest first",
                primary: PopupAction(title: "Open PullPing", symbol: "arrow.up.right.square", prominent: true,
                                     help: "Open the PullPing window", run: onOpen),
                behavior: .alwaysOpen,
                rows: model.rows.map { row in
                    let id = row.pr.id
                    var line = NotificationContent(model: row, onOpen: { openPR(id) }, onSnooze: { snoozePR(id, $0) }, onMute: { mutePR(id) },
                                                   onDismissItem: { dismissItem(id) }, onDismiss: { dismissPR(id) }, onHover: { _ in }).content
                    line.close = PopupAction(title: "Close", symbol: "xmark", help: "Close this notification only", run: { dismissPR(id) })
                    (line.id, line.urgent) = (id, NotificationPanels.isUrgent(row))
                    return line
                })
        }
        if let note = model.note {
            return PopupContent(level: .needsYou, symbol: "bolt.fill", headline: note.title, state: note.title, detail: note.text, detailLines: 3,
                                actions: model.actions.enumerated().map { i, action in
                                    PopupAction(title: action.title, symbol: action.symbol ?? "gearshape", prominent: i == 0,
                                                run: { action.run(); onDismiss() })
                                },
                                behavior: .alwaysOpen)
        }
        // Run buttons need the room: the other buttons go icon-only (tooltips and VoiceOver keep their words), the account goes.
        let compact = !model.actions.isEmpty
        let pr = model.pr
        var actions: [PopupAction] = []
        let runs = model.actions.filter { $0.menu == nil }
        for (index, action) in runs.prefix(2).enumerated() {
            // New Session and Open Without Showing are in the chevron's menu too.
            let inMenu = [Automation.handlerID, Automation.handlerResumeActionID].contains(action.id) && model.actions.contains { $0.menu != nil }
            func answer(_ run: @escaping @MainActor () -> Void) -> () -> Void {
                {
                    Analytics.ran(pr.id, action.id)
                    model.actions.removeAll { $0.id == action.id }  // answered: its run line may take the row
                    run()
                    if !NotificationPanels.shared.showsRun(pr.id) { onDismiss() }  // else its run line says what happened
                }
            }
            // The second (New Session) goes icon-only: the main one keeps its words beside Snooze ⌄.
            actions.append(PopupAction(title: action.title, symbol: index == 0 ? "play.fill" : "plus.circle", display: index == 0 ? .titleAndIcon : .icon,
                                       prominent: index == 0, padding: index == 0 ? 10 : 7, priority: 1,
                                       help: action.help ?? Self.runHelp(action.title), run: answer(action.run),
                                       short: index == 0 ? action.title.components(separatedBy: " ").first : nil, inMenu: index > 0 && inMenu))
            // Open Without Showing, for the main run only: the same run, its session opened without bringing its app forward.
            if index == 0, let quiet = action.quiet {
                actions.append(PopupAction(title: "\(action.title) Without Showing", symbol: "eye.slash", display: .icon, padding: 7, priority: 1,
                                           help: "Open Without Showing: \(action.title.lowercased()), without bringing its app forward",
                                           run: answer(quiet), inMenu: inMenu))
            }
        }
        if runs.count > 2 {
            actions.append(PopupAction(title: "+\(runs.count - 2)", help: "\(runs.count - 2) more in the pull request's menu"))
        }
        if let more = model.actions.first(where: { $0.menu != nil }) {
            // An AppKit menu at the mouse (a SwiftUI Menu doesn't open reliably in a panel that is never key).
            actions.append(PopupAction(title: more.title, symbol: "chevron.down", display: .icon, padding: 4, help: "More agent choices", run: {
                if more.menu?().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) == true {
                    Analytics.ran(pr.id, more.id)
                    if !NotificationPanels.shared.showsRun(pr.id) { onDismiss() }
                }
            }))
        }
        // The agent's button is the main one, on a closed pop-up too; Open stands beside it. Without one, Open is.
        let open = PopupAction(title: "Open", symbol: "arrow.up.right.square", display: compact ? .icon : .titleAndIcon,
                               prominent: !compact, padding: compact ? 7 : 10, help: "Open the \(short) on GitHub", run: onOpen)
        let agent = runs.isEmpty ? nil : actions.removeFirst()
        if agent != nil { actions.append(open) }
        actions.append(PopupAction(title: "Snooze", symbol: "moon.zzz", display: compact ? .icon : .titleAndIcon, padding: compact ? 7 : 10,
                                   help: "Snooze: hide it now, show this pop-up again later",
                                   menu: Self.snoozeMenu(noun: short, onSnooze, mute: onMute)))
        // Mute is in Snooze ⌄.
        actions.append(PopupAction(title: "Dismiss", symbol: "checkmark", display: compact ? .icon : .title, padding: compact ? 7 : 10,
                                   help: "Dismiss: it leaves Needs Me until someone else does something new on it", run: onDismissItem))

        // The words come from the lead event, the one the title is about; the rest are "+N more".
        let event = lead?.event
        let now = Date()
        // "Update" says nothing: such a pop-up is titled, marked and coloured by its event ("Merged"), which is calm.
        let asked = lead?.reason == .update ? nil : lead?.reason
        let sentence = event.flatMap { PopupText.sentence($0, reason: lead?.reason, pr: pr, now: now) }
        let said = event.flatMap { $0.excerpt ?? PopupText.excerpt($0.summary) }
        let context = sentence == nil && said != nil ? event.flatMap { PopupText.context($0, pr: pr) } : nil
        let state = lead.map { asked?.panelTitle ?? PopupText.kindTitle($0.event, pr: pr) } ?? "Update"
        let others = model.events.reversed().filter { $0.id != event?.id }.map(Self.shortLine)
        var checks: [(text: String, symbol: String)] = []
        if pr.isPullRequest, lead?.reason != .readyToMerge {  // that sentence has both
            let failed = pr.checks.filter { $0.state == .failure }.count, all = pr.checks.count
            switch pr.ci {
            case _ where all == 0 && [.ciPassed, .ciFailed].contains(event?.kind): break  // no count to add to the title
            case .success: checks.append((all == 0 ? "Checks passed" : all == 1 ? "The check passed" : "All \(all) checks passed", "checkmark.seal"))
            case .failure: checks.append((failed == 0 ? "A check failed" : "\(failed) of \(all) \(all == 1 ? "check" : "checks") failed", "xmark.octagon"))
            case .pending: checks.append(("Checks running", "circle.dotted"))
            case .none: break
            }
            let approvals = pr.reviewers.filter { $0.state == "APPROVED" }.count
            if approvals > 0 { checks.append(("\(approvals) approval\(approvals == 1 ? "" : "s")", "checkmark.circle")) }
        }
        return PopupContent(
            // A green check alone is news, not "ready to merge": that colour stays with what can be merged.
            level: lead.map { asked?.look.level ?? ($0.event.kind == .ciPassed ? .info : $0.event.kind.level) } ?? .neutral,
            symbol: lead.map { asked?.look.symbol ?? $0.event.kind.symbol } ?? "bell",
            kind: pr.kind,
            headline: sentence ?? context ?? event?.line,
            state: state,
            stateDetail: [model.events.count > 1 ? "\(model.events.count) updates" : nil,
                          model.snoozedAt.map { "⏰ Snoozed \(Self.ago($0, now: now)) ago" }].compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
            title: pr.title,
            meta: "\(pr.repo) #\(pr.number)",
            branch: pr.isPullRequest ? pr.headRef : nil,
            subMeta: pr.isPullRequest ? nil : ([pr.category] + ["opened by \(pr.authorLogin)"]).compactMap { $0 }.joined(separator: " · "),
            who: event.map { [$0.actor == "CI" ? nil : $0.actor, Self.ago($0.at, now: now)].compactMap { $0 }.joined(separator: " · ") },
            context: context,
            detail: sentence == state ? nil : sentence ?? said ?? event?.line,
            detailLines: model.starts == nil ? 3 : 2,
            next: model.starts != nil ? nil : (model.run == nil ? model.waiting : nil) ?? event.flatMap { PopupText.next($0, reason: lead?.reason, pr: pr) }.flatMap { Self.plainSteps.contains($0) ? nil : $0 },
            highlight: model.me.map { "@" + $0 },
            others: others,
            checks: checks,
            badge: compact ? nil : model.account.map { ($0, "person.crop.circle") },
            primary: agent ?? open,
            actions: actions,
            run: model.run ?? model.starts?.line,
            runActions: model.starts?.actions.map { PopupAction(title: $0.title, symbol: $0.symbol, help: $0.symbol == nil ? "Cancel this run: a new event can start another" : "Run Now: do not wait any longer", run: $0.run) } ?? [],
            id: pr.id)
    }
}

extension PopupView {
    /// A run that starts later ("Starts at 14:30 · Review") with its own buttons, above the item's.
    func waitingRow(_ c: PopupContent, lines: Int, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(Image(systemName: "clock")).foregroundStyle(theme.hue(.waiting)).accessibilityHidden(true)
                Text(verbatim: c.run?.text ?? "").foregroundStyle(theme.ink).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
                    .popupTip(c.run?.text ?? "", floats: floats, pointer: false)
                Spacer(minLength: 4)
                ForEach(Array(c.runActions.enumerated()), id: \.offset) { _, action in button(action, plain: false).fixedSize() }
            }
            .font(theme.metaFont).frame(minHeight: 26)
            buttons()
        }
    }
}

extension Snooze {
    /// The pop-up's Snooze menu: "In 15 Minutes", "Tomorrow at 9:00".
    var menuTitle: String { self == .tomorrow ? title : "In \(title)" }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
