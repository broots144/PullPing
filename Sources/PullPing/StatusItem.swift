import AppKit
import PadinaDesignSystem
import PullPingCore
import SwiftUI

/// The menu-bar icon. Left click toggles the status panel in a popover; right click or Control-click opens a menu
/// (MBX-13, MBX-14). AppKit, not `MenuBarExtra`: that has no right-click menu and can't be closed from code.
@MainActor
final class StatusItem: NSObject, NSPopoverDelegate {
    static let shared = StatusItem()
    private var store: Store?
    private var item: NSStatusItem?
    let popover = NSPopover()
    /// Its tooltips, drawn by PullPing.
    let floats = PDFloatPanels()
    private var visibility: NSKeyValueObservation?
    /// While the popover is open: a click anywhere else or Escape closes it, even when the panel isn't key or focused
    /// (`.transient` and `onExitCommand` alone missed clicks in other apps and Escape without a focused view).
    private var closeMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    /// The packaged template glyph (the SF Symbol when running unbundled, `swift run`): its "ping" dot shows only while
    /// something is new (`glyphNew`).
    private static let base = NSImage(named: "menubar") ?? NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: nil)
    private let glyph = base.map { StatusItem.glyph($0, dot: false) }
    private let glyphNew = base.map { StatusItem.glyph($0, dot: true) }

    func install(store: Store) {
        self.store = store
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "PullPing"
        item.behavior = .removalAllowed  // ⌘-drag out hides it; the app keeps running (MBX-9)
        item.isVisible = UserDefaults.standard.object(forKey: DefaultsKey.showMenuBarIcon) as? Bool ?? true
        visibility = item.observe(\.isVisible) { item, _ in  // keeps Settings > Menu Bar > Show in the Menu Bar in sync
            let visible = item.isVisible
            if UserDefaults.standard.object(forKey: DefaultsKey.showMenuBarIcon) as? Bool ?? true != visible {
                UserDefaults.standard.set(visible, forKey: DefaultsKey.showMenuBarIcon)
            }
        }
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        }
        popover.behavior = .transient
        popover.delegate = self
        self.item = item
        render()
    }

    var popoverShown: Bool { popover.isShown }
    /// The icon's window, where a snoozed support card flies to; nil while the icon is hidden.
    var iconWindow: NSWindow? { item?.isVisible == true ? item?.button?.window : nil }

    func setVisible(_ visible: Bool) {
        if let item, item.isVisible != visible { item.isVisible = visible }
    }

    /// Before any window opens (AccessoryWindows) and on Escape.
    func closePopover() {
        floats.hideAll()
        if popover.isShown { popover.performClose(nil) }
    }

    /// Shape carries the state (MBX-5): warning triangle on account errors, dimmed offline, count when something needs you,
    /// dot when something is new.
    private func render() {
        guard let store, let button = item?.button else { return }
        withObservationTracking {
            let image = store.hasError ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                : store.menuBarDot && store.newCount > 0 ? glyphNew : glyph
            image?.isTemplate = true
            button.image = image
            button.title = store.badgeCount > 0 ? "\(store.badgeCount)" : ""
            button.appearsDisabled = store.offline
            button.setAccessibilityLabel(store.menuBarLabel)
            // No toolTip: on macOS 27 a status-item tooltip can stick on screen and follow the pointer (stray banner).
        } onChange: { [weak self] in
            Task { @MainActor in self?.render() }  // fires once, before the change lands: re-read and re-subscribe
        }
    }

    /// `base` with the asset's dot spot (centre 14.8, 3.4 of 18 × 18, top-down) cleared, plus a filled 5 pt dot there when
    /// `dot`. A shape, not a colour: the bar tints the template (MBX-5).
    static func glyph(_ base: NSImage, dot: Bool) -> NSImage {
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let centre = NSPoint(x: rect.width * 14.8 / 18, y: rect.height * (1 - 3.4 / 18))
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: centre.x - 2.7, y: centre.y - 2.7, width: 5.4, height: 5.4)).fill()
            if dot {
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: centre.x - 2.5, y: centre.y - 2.5, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true { showMenu() } else { togglePopover(sender) }
    }

    private func togglePopover(_ button: NSStatusBarButton) {
        guard let store else { return }
        if popover.isShown { popover.performClose(nil); return }
        let room = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? .greatestFiniteMagnitude
        let host = NSHostingController(rootView: StatusPanelView(store: store, height: min(StatusPanelView.size.height, room - 40)).environment(\.pdFloats, floats.floats))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        // User click only: arrows and Return need a key window. Not `activate()`: on macOS 14+ that is a request the front app
        // (Ghostex, Mail…) never granted, so the first menu opened in the panel forced the activation, which closed that menu
        // (traced, 0.7.0 dev builds).
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        watchForClose()
    }

    private func watchForClose() {
        guard closeMonitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            Task { @MainActor in self?.closePopover() }  // another app, the desktop, another menu-bar item
        }) { closeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53, let self, self.popover.isShown else { return event }  // 53 = Escape
            self.closePopover()
            return nil
        }) { closeMonitors.append(local) }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.closePopover() }
        }
        // Activation lands after show(): key the panel then, or the first click only makes it key and dismisses the menu it opened.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.makePanelKey() }
        }
    }

    private func makePanelKey() {
        guard popover.isShown, let window = popover.contentViewController?.view.window, !window.isKeyWindow else { return }
        window.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        makePanelKey()
        if let window = popover.contentViewController?.view.window { floats.attach(window) }
        SupportPrompt.shared.popoverShown()
    }

    /// From here on nothing may open beside it: it is on screen for half a second more, and then without its content.
    func popoverWillClose(_ notification: Notification) {
        if let window = popover.contentViewController?.view.window { floats.detach(window) }
    }

    /// A closed popover drops its SwiftUI view, so it stops re-rendering on every store change.
    func popoverDidClose(_ notification: Notification) {
        floats.hideAll()
        popover.contentViewController = nil
        closeMonitors.forEach(NSEvent.removeMonitor)
        closeMonitors = []
        for observer in [resignObserver, activeObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        resignObserver = nil
        activeObserver = nil
        SupportPrompt.shared.popoverClosed()
    }

    /// Order per MBX-11: actions, status, Settings / About, Quit last. Rebuilt per click so Pause shows its state.
    private func showMenu() {
        guard let item, let menu = makeMenu() else { return }
        closePopover()
        // shortcut: set-then-clear `menu` is the community way to open a status menu (popUpStatusItemMenu is deprecated);
        // re-test on each macOS.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// The right-click menu, also the panel's ⋯ menu, so both match.
    func makeMenu() -> NSMenu? {
        guard let store else { return nil }
        let menu = NSMenu()
        if SupportPrompt.shared.feedbackShowing {  // the feedback card is mouse-only; same four answers here
            menu.addItem(.sectionHeader(title: "Feedback for PullPing"))
            menu.addItem(ClosureMenuItem(title: "Report a Bug…") { FeedbackCardPanel.answer(.report(.bug)) })
            menu.addItem(ClosureMenuItem(title: "Request a Feature…") { FeedbackCardPanel.answer(.report(.feature)) })
            menu.addItem(ClosureMenuItem(title: "Not Now") { FeedbackCardPanel.answer(.notNow) })
            menu.addItem(ClosureMenuItem(title: "Don't Ask Again") { FeedbackCardPanel.answer(.never) })
            menu.addItem(.separator())
        }
        if SupportPrompt.shared.showing {  // the receipt card is mouse-only; same three answers here
            menu.addItem(.sectionHeader(title: "Support PullPing"))
            menu.addItem(ClosureMenuItem(title: "Tip a Coffee on Ko-fi ☕") { SupportPrompt.shared.answerFromMenu(.support) })
            menu.addItem(ClosureMenuItem(title: "Ask Me in 2 Weeks") { SupportPrompt.shared.answerFromMenu(.snooze) })
            menu.addItem(ClosureMenuItem(title: "Don't Ask Again") { SupportPrompt.shared.answerFromMenu(.never) })
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(title: "Open PullPing", key: "1") { MainWindow.shared.show() })
        menu.addItem(ClosureMenuItem(title: "Activity") { MainWindow.shared.showActivity() })
        menu.addItem(ClosureMenuItem(title: "Refresh Now") { store.refresh() })
        menu.addItem(ClosureMenuItem(title: "Mark All as Read") { store.markAllRead() })
        menu.addItem(ClosureMenuItem(title: "Dismiss All Notifications") { NotificationPanels.shared.dismissAll() })
        menu.addItem(.separator())
        let paused = store.settings.isPaused(Date())
        let pause = NSMenu()
        pause.autoenablesItems = false
        for (title, option) in [("1 Hour", Snooze.hour1), ("3 Hours", .hours3), ("Until Tomorrow 9:00", .tomorrow)] {
            pause.addItem(ClosureMenuItem(title: title) { store.pause(until: option.until(from: Date())) })
        }
        pause.addItem(.separator())
        let resume = ClosureMenuItem(title: "Resume") { store.pause(until: nil) }
        resume.isEnabled = paused
        pause.addItem(resume)
        let pauseItem = NSMenuItem(title: "Pause Notifications", action: nil, keyEquivalent: "")
        pauseItem.submenu = pause
        menu.addItem(pauseItem)
        if paused, let until = store.settings.pausedUntil {
            menu.addItem(NSMenuItem(title: "Paused until \(until.formatted(date: .omitted, time: .shortened))", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: Updates.menuTitle) { Updates.check() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Settings…", key: ",") { SettingsWindow.shared.show() })
        menu.addItem(.separator())
        let bug = ClosureMenuItem(title: FeedbackKind.bug.menuTitle) { FeedbackWindow.show(.bug) }
        bug.keyEquivalentModifierMask = []  // no modifier, so ⌥ swaps in the alternate below
        menu.addItem(bug)
        let previewFeedback = ClosureMenuItem(title: "Show Feedback Prompt Now") { SupportPrompt.shared.presentFeedbackCard(record: false) }  // never recorded
        previewFeedback.keyEquivalentModifierMask = .option
        previewFeedback.isAlternate = true
        menu.addItem(previewFeedback)
        menu.addItem(ClosureMenuItem(title: FeedbackKind.feature.menuTitle) { FeedbackWindow.show(.feature) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "About PullPing") { AboutWindow.show() })
        let guide = ClosureMenuItem(title: "PullPing Guide") { GuideWindow.showTour() }
        guide.keyEquivalentModifierMask = []  // no modifier, so ⌥ swaps in the alternate below
        menu.addItem(guide)
        let allNews = ClosureMenuItem(title: "Show All What's New Pages") { GuideWindow.showAllNews() }  // unreleased ones too, for review
        allNews.keyEquivalentModifierMask = .option
        allNews.isAlternate = true
        menu.addItem(allNews)
        if GuideLauncher.hasNews {
            let news = ClosureMenuItem(title: "What's New in PullPing") { GuideWindow.showNews() }
            if GuideLauncher.hasPendingNews { news.badge = NSMenuItemBadge(string: "New") }
            menu.addItem(news)
        }
        let kofi = ClosureMenuItem(title: "Support on Ko-fi ☕") { SupportPrompt.shared.openKofi() }
        kofi.keyEquivalentModifierMask = []  // no modifier, so ⌥ swaps in the alternate below
        menu.addItem(kofi)
        let preview = ClosureMenuItem(title: "Show Support Prompt Now") { SupportPrompt.shared.present(record: false) }  // never recorded
        preview.keyEquivalentModifierMask = .option
        preview.isAlternate = true
        menu.addItem(preview)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Quit PullPing", key: "q") { NSApp.terminate(nil) })
        return menu
    }
}
