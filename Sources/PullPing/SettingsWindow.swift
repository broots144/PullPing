import AppKit
import PadinaDesignSystem
import PullPingCore
import SwiftUI

/// Own Settings window (MBX-16): `SettingsLink`/`openSettings` are unreliable in a menu-bar-only app.
@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    var store: Store?  // set once at launch
    private var window: NSWindow?
    /// The Rules page's selection and unsaved edits: kept while the app runs, so another page or a closed window loses none.
    let editing = RuleEditing()

    /// `tab`: a page's title ("Accounts") to switch to; nil reopens on the last one.
    func show(tab: String? = nil) {
        guard let store else { return }
        if window?.isVisible != true { UsageData.count("settingsOpened") }  // a re-show of an open window is not an open
        if let tab { UserDefaults.standard.set(tab, forKey: DefaultsKey.settingsTab) }  // an open window follows it
        if window == nil { window = PDSettingsWindow.make(SettingsRoot(store: store, editing: editing), width: SettingsRoot.width, autosave: "SettingsWindow") }
        if let window { AccessoryWindows.shared.show(window) }
    }

    /// Automations › Limits, the defaults.
    func showLimits() {
        editing.toLimits = true
        show(tab: "Automations")
    }

    /// Where `automation` is changed: the Rules page for a rule, Automations for an agent's hook.
    func show(_ automation: Automation) {
        if !automation.isHook { editing.selected = automation.id }
        show(tab: automation.isHook ? "Automations" : RulesTab.label)
    }
}

/// The pages; the last one is remembered for the next open (SET-3).
struct SettingsRoot: View {
    static let width: CGFloat = 940  // the Rules page has a list and an editor side by side
    let store: Store
    let editing: RuleEditing
    @AppStorage(DefaultsKey.settingsTab) private var page = "Accounts"

    var body: some View {
        PDSettings([
            PDSettingsPage("Accounts", symbol: "person.2") { AccountsTab(store: store) },
            PDSettingsPage("Repositories", symbol: "book.closed") { RepositoriesTab(store: store) },
            PDSettingsPage("Notifications", symbol: "bell.badge") { NotificationsTab(store: store) },
            PDSettingsPage(PopupStyleTab.label, symbol: "rectangle.stack") { PopupStyleTab(store: store) },
            PDSettingsPage("Menu Bar", symbol: "menubar.rectangle") { MenuBarTab(store: store) },
            PDSettingsPage("Phone", symbol: "iphone") { PhoneTab(store: store) },
            PDSettingsPage("Automations", symbol: "play.rectangle") { AutomationsTab(store: store, editing: editing) },
            PDSettingsPage(RulesTab.label, symbol: "list.bullet.rectangle") { RulesTab(store: store, editing: editing) },
            PDSettingsPage("Shortcuts", symbol: "keyboard") { ShortcutsTab(store: store) },
            PDSettingsPage("General", symbol: "gearshape") { GeneralTab(store: store) },
        ], selection: $page)
    }
}
