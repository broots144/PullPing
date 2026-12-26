import AppKit
import PullPingCore
import SwiftUI

extension View {
    /// System Settings footer look.
    func formFooter() -> some View {
        font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Accounts

struct AccountsTab: View {
    static let height: CGFloat = 300
    @Bindable var store: Store
    @State private var adding = false
    @State private var removing: Account?

    var body: some View {
        Form {
            Section {
                if store.accounts.isEmpty {
                    Text("No accounts yet.").foregroundStyle(.secondary)
                }
                ForEach($store.accounts) { $account in
                    AccountRow(account: $account, status: store.statuses[account.id]) { removing = account }
                }
            } header: {
                Text("Accounts")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text("Tokens are stored in your login keychain.").formFooter()
                    Button("Add Account…") { adding = true }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $adding) { AddAccountSheet(store: store) }
        .confirmationDialog(removing.map { "Remove \($0.displayName)?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { store.removeAccount(removing.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its token is deleted from the keychain and its pull requests leave the list. This can't be undone.")
        }
    }
}

private struct AccountRow: View {
    @Binding var account: Account
    let status: AccountStatus?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Avatar(url: account.avatarURL).scaleEffect(1.5).frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "@\(account.login)").lineLimit(1)
                HStack(spacing: 3) {
                    Image(systemName: statusSymbol).accessibilityHidden(true)
                    Text(statusWord).lineLimit(1)
                }
                .font(.caption).foregroundStyle(.secondary)
                .help(statusWord)
            }
            Spacer(minLength: 8)
            TextField("Label", text: $account.label, prompt: Text("Work"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 96)
            Toggle("Enabled", isOn: $account.enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(account.enabled ? "Checking this account" : "Not checking this account")
            Button("Remove…", role: .destructive, action: onRemove)
        }
    }

    private var statusWord: String {
        guard account.enabled else { return "Off" }
        return status?.word ?? "Not checked yet"
    }

    private var statusSymbol: String {
        guard account.enabled, let status else { return "clock" }
        return status.isError ? "exclamationmark.triangle" : status == .offline ? "wifi.slash" : "checkmark.circle"
    }
}

/// PAT (first-class) or, when an OAuth client id is set, GitHub device flow. Add stays off until a token verifies.
struct AddAccountSheet: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var method = AuthKind.pat
    @State private var token = ""
    @State private var verifying = false
    @State private var viewer: Viewer?
    @State private var error: String?
    @State private var deviceCode: DeviceCode?
    @State private var signedIn: OAuthTokens?
    @State private var flow: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Account").font(.headline)
            if GitHubOAuth.isAvailable {
                Picker("Sign-in method", selection: $method) {
                    Text("Personal Access Token").tag(AuthKind.pat)
                    Text("Sign in with GitHub").tag(AuthKind.oauth)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if method == .pat { tokenForm } else { deviceForm }
            result
            HStack {
                Spacer()
                Button("Cancel") { flow?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") { add() }.keyboardShortcut(.defaultAction).disabled(viewer == nil)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onChange(of: token) { viewer = nil; error = nil }
    }

    private var tokenForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField("Token", text: $token, prompt: Text("Personal access token"))
                Button("Verify") { verify() }.disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || verifying)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("**Classic token:** scopes `repo` (private repositories) and `read:org` (team review requests). Public repositories only: `public_repo`. Organizations with SAML SSO: click \"Configure SSO\" on the token and authorize each organization.")
                Text("**Fine-grained token:** Resource owner = your user or the organization (one token per organization); Repository access = All repositories (or select); Permissions: Contents: Read (commits on private repositories), Pull requests: Read, Issues: Read, Discussions: Read (discussions), Commit statuses: Read, Checks: Read (Metadata: Read is implied). Organizations may require admin approval; until approved the token sees only public data. CI status may be incomplete with fine-grained tokens (GitHub lists the Checks API as a gap); use a classic token when CI matters.")
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var deviceForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let code = deviceCode {
                Text(code.userCode).font(.system(.largeTitle, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                Button("Copy Code and Open GitHub") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code.userCode, forType: .string)
                    NSWorkspace.shared.open(code.verificationURI)
                }
                if viewer == nil && error == nil {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Waiting for approval…") }
                }
            } else {
                Button("Sign in with GitHub") { startDeviceFlow() }
            }
            Text("Organizations that restrict OAuth apps block this token until an owner approves PullPing. Use a personal access token if a repository stays invisible.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var result: some View {
        if verifying {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Verifying…") }
        } else if let error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.bad)
        } else if let viewer {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Avatar(url: viewer.avatarURL)
                    Text(verbatim: "Signed in as @\(viewer.login)").fontWeight(.semibold)
                }
                Text(viewer.scopes.map { "Scopes: \($0.isEmpty ? "none" : $0.joined(separator: ", "))" } ?? "Fine-grained or GitHub App token (GitHub lists no scopes)")
                    .font(.callout).foregroundStyle(.secondary)
                if viewer.status != .ok {
                    Label(viewer.status.word, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.needsYou)
                }
                if let existing = store.accounts.first(where: { $0.login.lowercased() == viewer.login.lowercased() }) {
                    Text("Already added as \(existing.label.isEmpty ? "@\(existing.login)" : existing.label); this adds a second token.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func verify() {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        verifying = true
        error = nil
        Task {
            do { viewer = try await GitHubClient(transport: URLSessionTransport(), token: token).me() } catch {
                self.error = GitHubClient.status(for: error).word
            }
            verifying = false
        }
    }

    private func startDeviceFlow() {
        error = nil
        flow = Task {
            do {
                let code = try await DeviceFlow.start(transport: URLSessionTransport())
                deviceCode = code
                let tokens = try await DeviceFlow.poll(code: code, transport: URLSessionTransport())
                signedIn = tokens
                token = tokens.access
                verify()
            } catch let failure as DeviceFlowError {
                error = failure.message
            } catch is CancellationError {
            } catch {
                self.error = GitHubClient.status(for: error).word
            }
        }
    }

    private func add() {
        guard let viewer else { return }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // Kind and refresh token follow where the token came from (not the picker): only the signed-in access token is OAuth.
        let oauth = signedIn?.access == token
        store.addAccount(viewer, token: token, refreshToken: oauth ? signedIn?.refresh ?? "" : "", kind: oauth ? .oauth : .pat)
        dismiss()
    }
}

// MARK: Notifications

/// Settings › Pop-ups: a style per kind of notification, with Preview, and Restore Defaults.
struct PopupStyleTab: View {
    @Bindable var store: Store
    static let label = "Pop-ups"  // the tab, and the Guide's "Settings › Pop-ups"
    static let height: CGFloat = 600

    var body: some View {
        Form {
            Section {
                PopupStyleRows(styles: $store.settings.alertStyles) {
                    NotificationPanels.shared.showPreview($0, style: store.settings.alertStyle(for: $0))
                }
            } header: {
                Text("Pop-up Style")
            } footer: {
                Text("Island is a card in PullPing's sky colours, always open; Hairline is the same card without them; Capsule is a one-line pill that opens when you point at it, and its pin keeps it open. Notifications with a Run button and PullPing's own messages open fully. A change applies to the next notification.").formFooter()
            }
            Section {
                GroupRowsPicker(rows: $store.settings.groupRows) { NotificationPanels.shared.showDigestPreview() }
            } footer: {
                Text("Two or more notifications at once share one card, newest first, up to five; the rest wait in the window. Click a row to open it and see its buttons. Fixes, Run offers and PullPing's own messages start open. While you point at the card, new notifications wait.").formFooter()
            }
            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") {
                        store.settings.alertStyles = [:]
                        store.settings.groupRows = .clickToExpand
                    }
                    .disabled(store.settings.groupRows == .clickToExpand && PopupCase.allCases.allSatisfy { store.settings.alertStyle(for: $0) == $0.defaultStyle })
                }
            }
        }
        .formStyle(.grouped)
        // An open preview follows the new choice, in the case it was showing.
        .onChange(of: store.settings.alertStyles) { _, _ in
            let panels = NotificationPanels.shared
            if panels.isPreviewShowing, !panels.isDigestPreview { panels.showPreview(panels.lastPreviewCase, style: store.settings.alertStyle(for: panels.lastPreviewCase)) }
        }
        .onChange(of: store.settings.groupRows) { _, _ in
            let panels = NotificationPanels.shared
            if panels.isPreviewShowing, panels.isDigestPreview { panels.showDigestPreview() }
        }
    }
}

/// One row per case: a style pop-up and Preview. Also the Guide's picture (`preview: nil` hides the buttons' action).
struct PopupStyleRows: View {
    @Binding var styles: [PopupCase: AlertStyle]
    var preview: ((PopupCase) -> Void)?

    var body: some View {
        ForEach(PopupCase.allCases, id: \.self) { c in
            LabeledContent(c.label) {
                HStack(spacing: 8) {
                    Picker(c.label, selection: Binding(get: { styles[c] ?? c.defaultStyle }, set: { styles[c] = $0 })) {
                        ForEach(AlertStyle.perCase, id: \.self) { Text($0.name).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("Preview") { preview?(c) }
                        .help("Show an example \(c.label.lowercased()) notification in this style")
                }
            }
        }
    }
}

/// Settings › Pop-ups › Updates in a group, with its Preview. Also in the Guide's picture.
struct GroupRowsPicker: View {
    @Binding var rows: GroupRows
    var preview: (() -> Void)?

    var body: some View {
        LabeledContent("Updates in a group") {
            HStack(spacing: 8) {
                Picker("Updates in a group", selection: $rows) {
                    Text("Click to expand").tag(GroupRows.clickToExpand)
                    Text("Always expanded").tag(GroupRows.alwaysExpanded)
                }
                .labelsHidden()
                .fixedSize()
                Button("Preview") { preview?() }
                    .help("Show an example group of notifications")
            }
        }
    }
}

extension PopupCase {
    /// Settings › Pop-ups row label.
    var label: String {
        switch self {
        case .review: "Review requests"
        case .fix: "Changes requested, CI failed, conflicts"
        case .direct: "Mentions, assignments, new issues, reminders"
        case .ready: "Ready to merge"
        case .comments: "New comments"
        case .update: "Other updates with a Run button"
        case .note: "PullPing messages"
        }
    }
}

extension AlertStyle {
    var name: String {
        switch self {
        case .hairline: "Hairline"
        case .capsule: "Capsule"
        case .island: "Island"
        case .digest: "Digest"
        }
    }
}

struct NotificationsTab: View {
    @Bindable var store: Store
    static let height: CGFloat = 860  // as tall as fits a laptop screen; the rest scrolls

    var body: some View {
        Form {
            Section {
                Toggle("Show Notifications", isOn: $store.settings.notificationsEnabled)  // master: regular switch (SET-7)
                Picker("Auto-hide banners after", selection: $store.settings.autoHideSeconds) {
                    ForEach(AppSettings.autoHideOptions, id: \.self) { Text("\($0) seconds").tag($0) }
                }
                .disabled(!store.settings.notificationsEnabled)
                Toggle("Play Sound", isOn: $store.settings.playSound)
                    .controlSize(.mini)
                    .disabled(!store.settings.notificationsEnabled)
            } header: {
                Text("General")
            } footer: {
                if !store.settings.notificationsEnabled {
                    Text("Notifications are off: no panels and no reminders. The menu bar count still updates.").formFooter()
                }
            }
            Section {
                ForEach(NeedReason.notifyOrder, id: \.self) { reason in
                    Picker(reason.notifyLabel, selection: Binding(get: { store.settings.needStyle(reason) }, set: { store.settings.needStyles[reason] = $0 })) {
                        Text("Off").tag(NotificationStyle.off)
                        Text("Banner").tag(NotificationStyle.banner)
                        Text("Alert").tag(NotificationStyle.alert)
                    }
                }
            } header: {
                Text("Notify Me When")
            } footer: {
                Text("A notification means something needs you, or is an Update: nobody waits for you, but you should know, such as someone else merging or closing your pull request or issue. Everything else is listed in Activity without a notification. A banner hides after a few seconds; an alert stays until you act on it.").formFooter()
            }
            .disabled(!store.settings.notificationsEnabled)
            updates
            DiscussionSettings(store: store)
            Section {
                Picker("Remind me every", selection: $store.settings.reminderMinutes) {
                    ForEach(AppSettings.reminderOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) minutes").tag($0) }
                }
            } header: {
                Text("Review Reminders")
            } footer: {
                Text("For reviews and re-reviews asked of you (team requests while their notification is on). Repeats until you review, the request is removed, or the pull request is merged or closed.").formFooter()
            }
            .disabled(!store.settings.notificationsEnabled)
        }
        .formStyle(.grouped)
    }

    /// Which events alert as Updates (`AppSettings.updateKinds`).
    private var updates: some View {
        let off = !store.settings.notificationsEnabled || store.settings.needStyle(.update) == .off
        return Section {
            ForEach(UpdateGroup.shown, id: \.self) { group in
                // Checkboxes: a group with only some of its kinds ticked shows the mixed mark, which a switch can't.
                Toggle(group.title, sources: group.kinds.map(ticked), isOn: \.self).toggleStyle(.checkbox)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text((off ? "Off: turn notifications on and set Updates under Notify Me When to Banner or Alert to choose. " : "")
                 + "These events alert as Updates on your own pull requests, issues and discussions; New pull requests and New discussions are about repositories you watch. For a list of its own in one repository, use the command pullping settings.").formFooter()
        }
        .disabled(off)
    }

    private func ticked(_ kind: EventKind) -> Binding<Bool> {
        Binding(get: { store.settings.updateKinds.contains(kind) },
                set: { if $0 { store.settings.updateKinds.insert(kind) } else { store.settings.updateKinds.remove(kind) } })
    }
}

// MARK: Phone

/// ntfy pushes (MeetAlert pattern): server and topic in settings, access token and fallback URL in the keychain.
struct PhoneTab: View {
    static let height: CGFloat = 640  // plan height; the 22-row table scrolls
    @Bindable var store: Store
    @State private var sending = false
    @State private var testResult: Bool?
    private static let kinds = EventKind.allCases.filter { $0 != .reviewReminder }
    private static let column: CGFloat = 112

    var body: some View {
        Form {
            Section {
                TextField("Server", text: $store.settings.ntfyServer)
                TextField("Topic", text: $store.settings.ntfyTopic, prompt: Text("Empty = phone notifications off"))
                SecureField("Access token (optional)", text: $store.ntfyToken)
                SecureField("Fallback topic URL (optional)", text: $store.ntfyFallbackURL, prompt: Text(verbatim: "https://ntfy.sh/…"))
                HStack {
                    Button("Send Test Notification") { test() }
                        .disabled(store.settings.ntfyTopic.isEmpty || sending)
                    if sending {
                        ProgressView().controlSize(.small)
                    } else if let ok = testResult {
                        Label {
                            Text(ok ? "Sent. Check your phone." : "Couldn't send. Check the server, topic and token, then try again.")
                        } icon: {
                            Image(systemName: ok ? "checkmark.circle" : "exclamationmark.triangle.fill").foregroundStyle(ok ? Theme.good : Theme.bad)
                        }
                        .font(.callout)
                    }
                }
            } header: {
                Text("ntfy")
            } footer: {
                Text("Subscribe to the same topic in the ntfy phone app. Keep the topic private: anyone who knows it can read it. The access token (for a protected server) and the fallback topic URL (used when the server can't be reached) are kept in your login keychain.").formFooter()
            }
            Section {
                ForEach(Self.kinds, id: \.self) { kind in
                    LabeledContent(kind.label) {
                        HStack(spacing: 8) {
                            checkbox(kind, mine: true)
                            checkbox(kind, mine: false)
                        }
                    }
                }
            } header: {
                HStack(spacing: 8) {
                    Text("Send to Phone")
                    Spacer()
                    Text("Mine").frame(width: Self.column, alignment: .trailing)
                    Text("Others").frame(width: Self.column, alignment: .trailing)
                }
            } footer: {
                Text(!store.settings.notificationsEnabled ? "Notifications are off in Settings > Notifications, so nothing is sent."
                     : store.settings.ntfyTopic.isEmpty ? "Add a topic to choose what goes to your phone."
                     : "Mine: pull requests, issues and discussions you opened. Others: ones you review, are assigned to, are mentioned in or comment on. Sent whatever the desktop style, except for your own actions and muted, snoozed or paused ones. Review reminders follow Review requested.").formFooter()
            }
            .disabled(!store.settings.notificationsEnabled || store.settings.ntfyTopic.isEmpty)
        }
        .formStyle(.grouped)
    }

    private func checkbox(_ kind: EventKind, mine: Bool) -> some View {
        let kinds = mine ? \AppSettings.phoneMine : \AppSettings.phoneOthers
        return Toggle("\(kind.label), \(mine ? "mine" : "others")", isOn: Binding(
            get: { store.settings[keyPath: kinds].contains(kind) },
            set: { if $0 { store.settings[keyPath: kinds].insert(kind) } else { store.settings[keyPath: kinds].remove(kind) } }))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .frame(width: Self.column, alignment: .trailing)
    }

    private func test() {
        sending = true
        testResult = nil
        Task {
            testResult = await store.sendTestPush()
            sending = false
        }
    }
}

// MARK: Menu Bar

/// The icon, its count and dot, and what the count counts (was part of General; split so neither pane scrolls, SET-8).
struct MenuBarTab: View {
    static let height: CGFloat = 740
    @Bindable var store: Store
    @AppStorage(DefaultsKey.showMenuBarIcon) private var showIcon = true

    var body: some View {
        Form {
            Section {
                Toggle("Show in the Menu Bar", isOn: $showIcon).controlSize(.mini)
                    .onChange(of: showIcon) { StatusItem.shared.setVisible(showIcon) }
                Picker("Menu bar count", selection: $store.settings.badgeMode) {
                    Text("Pull requests that need me").tag(BadgeMode.needsMe)
                    Text("All unread").tag(BadgeMode.allUnread)
                    Text("Off").tag(BadgeMode.off)
                }
                .pickerStyle(.radioGroup)
                Toggle(isOn: $store.settings.menuBarDot) {
                    Text("Show a dot for new activity")
                    if store.settings.badgeMode == .allUnread { Text("The count already shows unread") }
                }
                .controlSize(.mini)
                .disabled(store.settings.badgeMode == .allUnread)
            } footer: {
                Text("Icon missing? Check System Settings > Menu Bar. Opening PullPing again from Applications shows the window.").formFooter()
            }
            if store.settings.badgeMode == .needsMe {
                Section {
                    ForEach(NeedReason.countOrder, id: \.self) { reason in  // the order of Settings > Notifications
                        Toggle(reason.settingsLabel, isOn: Binding(
                            get: { store.settings.badgeReasons.contains(reason) },
                            set: { on in
                                if on { store.settings.badgeReasons.insert(reason) } else { store.settings.badgeReasons.remove(reason) }
                            }))
                        .controlSize(.mini)
                    }
                } header: {
                    Text("Count in the Menu Bar")
                } footer: {
                    Text("Each pull request or issue counts once. Muted, dismissed, merged and closed ones never count. A dot marks new activity you have not opened yet. Reminders you set always count.").formFooter()
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Shortcuts

/// Every shortcut, read-only (KBD-1). Menu shortcuts are changed in System Settings (App Shortcuts), so no recorder here;
/// single keys only switch off.
struct ShortcutsTab: View {
    static let height: CGFloat = 820
    @Bindable var store: Store

    /// Command, menu shortcut, single key: mirrors `AppCommands`' Pull Request menu and `prKeys`.
    private static let pullRequest = [("Open in Browser", "⇧⌘O", "O or ↩"), ("Mark as Read / Unread", "⇧⌘U", "U"), ("Dismiss / Bring Back", "⇧⌘D", "D"), ("Mark All as Read", "⌥⇧⌘U", ""),
                                      ("Mute / Unmute", "⌃⌘M", "M"), ("Remind Me ▸ Custom…", "⌃⌘R", "R"),
                                      ("Stop Tracking", "⌘⌫", "")]
    private static let app = [("Refresh Now", "⌘R"), ("Open Window", "⌘1"), ("Settings", "⌘,"), ("Select All", "⌘A"),
                              ("Open in Main Window (panel)", "⌘↩")]

    var body: some View {
        Form {
            Section {
                Toggle("Single-key shortcuts", isOn: $store.settings.singleKeyShortcuts).controlSize(.mini)
            } footer: {
                Text("While a pull request list has keyboard focus, in the window and the menu-bar panel: the keys in the Key column, without ⌘.").formFooter()
            }
            Section("Pull Request") {
                LabeledContent("") { columns("Menu", "Key", keyStyle: AnyShapeStyle(.secondary)) }
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)  // a header: each row below reads its own shortcuts
                ForEach(Self.pullRequest, id: \.0) { command, menu, key in
                    let keys = store.settings.singleKeyShortcuts
                    LabeledContent(command) {
                        columns(menu, key, keyStyle: keys ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    }
                    // Says which is which ("menu ⌃⌘M, key M"); no key while single keys are off.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(command)
                    .accessibilityValue([menu.isEmpty ? nil : "menu \(menu)", keys && !key.isEmpty ? "key \(key)" : nil]
                        .compactMap { $0 }.joined(separator: ", "))
                }
            }
            Section("App") {
                ForEach(Self.app, id: \.0) { command, menu in
                    LabeledContent(command) { columns(menu, "") }.accessibilityElement(children: .combine)
                }
            }
            Section {
                Button("Open Keyboard Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
            } footer: {
                Text("To change a menu shortcut, add PullPing under Keyboard Shortcuts › App Shortcuts and type the menu title exactly, for example Mark as Read. Single keys cannot be changed.").formFooter()
            }
        }
        .formStyle(.grouped)
    }

    /// Two right-aligned fixed-width columns: the menu shortcut, the single key.
    private func columns(_ menu: String, _ key: String, keyStyle: AnyShapeStyle = AnyShapeStyle(.primary)) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: menu).frame(width: 64, alignment: .trailing)
            // A blank, not an empty Text: an empty cell dropped the row's shortcut to a second line.
            Text(verbatim: key.isEmpty ? " " : key).frame(width: 64, alignment: .trailing).foregroundStyle(keyStyle)
        }
    }
}

// MARK: Repositories

/// Every repository-level setting on one pane: which repositories' issues and pull requests are tracked, and the muted repositories.
struct RepositoriesTab: View {
    static let height: CGFloat = 540  // one muted repository and the footer (render); more scroll
    @Bindable var store: Store
    /// Other Repositories and Excluded Repositories as typed; parsed and saved on Return, when the field loses focus (SET-4)
    /// and when Settings closes.
    @State private var repos: String
    @State private var rejected: [String] = []
    @FocusState private var reposFocused: Bool
    @State private var excluded: String
    @State private var rejectedExcluded: [String] = []
    @FocusState private var excludedFocused: Bool

    init(store: Store) {
        self.store = store
        _repos = State(initialValue: store.settings.watchedIssueRepos.joined(separator: ", "))
        _excluded = State(initialValue: store.settings.excludedIssueRepos.joined(separator: ", "))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Track Issues", isOn: $store.settings.trackIssues).controlSize(.mini)
                    .onChange(of: store.settings.trackIssues) { store.refresh() }  // the next poll adds or drops them
                Toggle("Track Issues in My Repositories", isOn: $store.settings.watchOwnedIssues).controlSize(.mini)
                    .disabled(!store.settings.trackIssues)
                    .onChange(of: store.settings.watchOwnedIssues) { store.refresh() }
                Toggle("Track Pull Requests", isOn: $store.settings.trackPullRequests).controlSize(.mini)
                    .onChange(of: store.settings.trackPullRequests) { store.refresh() }
                TextField("Other Repositories", text: $repos, prompt: Text(verbatim: "owner/name, owner/*"))  // a format, not repositories already watched
                    .disabled(!store.settings.trackIssues && !store.settings.trackPullRequests)
                    .focused($reposFocused)
                    .onSubmit(commitRepos)
                    .onChange(of: reposFocused) { if !reposFocused { commitRepos() } }
                    // Closing Settings (red button, ⌘W) ends no editing and keeps this view: commit what was typed.
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                        if (note.object as? NSWindow)?.contentViewController is SettingsTabs { commitRepos(); commitExcluded() }
                    }
                if !rejected.isEmpty {
                    Text(verbatim: "Not added: \(rejected.joined(separator: ", ")). Use owner/name, or owner/* for every repository of an owner (at most \(IssueWatch.maxRepos)).")
                        .font(.subheadline).foregroundStyle(Theme.bad)
                }
                TextField("Excluded Repositories", text: $excluded, prompt: Text(verbatim: "owner/name"))
                    .disabled(!store.settings.trackIssues && !store.settings.trackPullRequests)
                    .focused($excludedFocused)
                    .onSubmit(commitExcluded)
                    .onChange(of: excludedFocused) { if !excludedFocused { commitExcluded() } }
                if !rejectedExcluded.isEmpty {
                    Text(verbatim: "Not excluded: \(rejectedExcluded.joined(separator: ", ")). Use owner/name (at most \(IssueWatch.maxRepos)).")
                        .font(.subheadline).foregroundStyle(Theme.bad)
                }
            } header: {
                Text("Issues and Pull Requests")
            } footer: {
                Text("Track Issues adds open issues you opened, are assigned to, are mentioned in or comment on. Track Issues in My Repositories adds every open issue in repositories your accounts own, and tells you when someone opens a new one; Other Repositories adds more. Excluded Repositories leaves repositories out of both. To watch only some of your own, exclude the rest, or turn Track Issues in My Repositories off and list them under Other Repositories. Track Pull Requests adds every open pull request in Other Repositories, with one notification when someone opens a new one; to include your own, add yourlogin/*. The ones you have no part in never need you, and rules and Handle with Agent leave them alone. What you are part of stays tracked.").formFooter()
            }
            Section {
                let muted = store.mutedRepos
                if muted.isEmpty { Text("No Muted Repositories").foregroundStyle(.secondary) }
                ForEach(muted, id: \.self) { repo in
                    LabeledContent {
                        Button("Unmute") { store.setReposMuted([repo], false) }.accessibilityLabel(Text(verbatim: "Unmute \(repo)"))
                    } label: {
                        Text(verbatim: repo)
                    }
                }
            } header: {
                Text("Muted Repositories")
            } footer: {
                Text("Pull requests and issues in a muted repository stay listed, but never notify, never count and never start automations on their own, new ones included. To mute one, right-click a pull request or issue and choose Mute owner/name. Edit > Undo reverses it.").formFooter()
            }
        }
        .formStyle(.grouped)
    }

    private func commitRepos() {
        let parsed = IssueWatch.parse(repos)
        rejected = parsed.rejected
        repos = parsed.patterns.joined(separator: ", ")
        guard parsed.patterns != store.settings.watchedIssueRepos else { return }
        store.settings.watchedIssueRepos = parsed.patterns
        store.refresh()
    }

    private func commitExcluded() {
        let parsed = IssueWatch.parse(excluded, wildcards: false)
        rejectedExcluded = parsed.rejected
        excluded = parsed.patterns.joined(separator: ", ")
        guard parsed.patterns != store.settings.excludedIssueRepos else { return }
        store.settings.excludedIssueRepos = parsed.patterns
        store.refresh()
    }
}

// MARK: General

struct GeneralTab: View {
    static var height: CGFloat { UsageData.endpoint().isEmpty ? 780 : 900 }  // +Usage Data section
    @Bindable var store: Store
    @State private var usageData = UsageData.enabled

    var body: some View {
        Form {
            Section {
                Picker("Check GitHub every", selection: $store.settings.pollIntervalMinutes) {
                    ForEach(AppSettings.pollIntervalOptions, id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                }
                LaunchAtLoginToggle()
            }
            Section {
                Picker("Layout", selection: $store.settings.inboxLayout) {
                    Text("Unified").tag(InboxLayout.unified)
                    Text("Per account").tag(InboxLayout.perAccount)
                }
                .pickerStyle(.radioGroup)
                Picker("Mark as read when selected", selection: $store.settings.markReadSeconds) {
                    ForEach(AppSettings.markReadOptions, id: \.self) { seconds in
                        Text(seconds < 0 ? "Never" : seconds == 0 ? "Immediately" : seconds == 1 ? "After 1 second" : "After \(seconds) seconds").tag(seconds)
                    }
                }
            } header: {
                Text("Inbox")
            } footer: {
                Text("Unified lists all accounts together, then each account. Per account lists each account on its own. Selecting a pull request in the window marks it read; with Never, use Mark as Read (⇧⌘U).").formFooter()
            }
            Section {
                Picker("Keep merged and closed pull requests for", selection: $store.settings.retentionDays) {
                    ForEach(AppSettings.retentionOptions, id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
                }
                Picker("Keep activity for", selection: $store.settings.activityDays) {
                    ForEach(AppSettings.activityOptions, id: \.self) { Text("\($0) days").tag($0) }
                }
                .onChange(of: store.settings.activityDays) { store.compactActivity() }
                // Last row of the section (SET-9); Edit > Undo reverses it (UND-4).
                Button("Reset Ignored Pull Requests (\(store.ignoredCount))", role: .destructive) { store.resetIgnored() }
                    .disabled(store.ignoredCount == 0)
            } header: {
                Text("Tracking")
            } footer: {
                Text("Activity, in the window's sidebar, lists every event and run, at most 5000.").formFooter()
            }
            if !UsageData.endpoint().isEmpty {  // builds without a relay send nothing, so no switch either
                Section {
                    Toggle("Share anonymous usage data", isOn: $usageData)
                        .onChange(of: usageData) { _, on in UsageData.enabled = on }
                } header: {
                    Text("Usage Data")
                } footer: {
                    Text("Once a day: app version, macOS version, how the app was installed, its update settings, which features are on and counts such as pop-ups shown, launches and Settings opened, with a random ID that isn't tied to you or your Mac. Never repository names, titles, account names, tokens or ntfy topics. Turning this off deletes the ID.").formFooter()
                }
            }
            Section("Guide") {
                Button("PullPing Guide") { GuideWindow.showTour() }
                    .help("A short tour of the panel, accounts, notifications, the window, reminders and agents")
            }
            Section("About") {
                // Two per row: four in one row truncated when the panes were 520 pt.
                HStack {
                    Button("About PullPing…") { AboutWindow.show() }
                    Button("Check for Updates…") { Updates.check() }
                }
                HStack {
                    Button("Welcome Guide…") { WelcomeWindow.show() }
                    Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(AboutInfo.kofi) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { usageData = UsageData.enabled }
    }
}

extension NeedReason {
    /// Settings > Notifications, in this order (0.7.0 design §4.2).
    static let notifyOrder: [NeedReason] = [.toReview, .reReview, .teamToReview, .changesRequested, .ciFailed, .conflicts, .mentioned, .assigned,
                                            .toTriage, .newComments, .readyToMerge, .update]
    /// Settings > Menu Bar: the same order, for the reasons that count.
    static let countOrder: [NeedReason] = notifyOrder.filter { $0 != .update } + [.waitingReply]

    /// Settings > Notifications.
    var notifyLabel: String {
        switch self {
        case .toReview: "Review requested"
        case .reReview: "Re-review: requested again or updated"
        case .teamToReview: "Team review requested"
        case .changesRequested: "Changes requested on your pull request"
        case .ciFailed: "CI failed on your pull request"
        case .conflicts: "Conflicts on your pull request"
        case .toTriage: "New issue in your repositories"
        case .mentioned: "Mentioned"
        case .assigned: "Assigned to you"
        case .newComments: "New comments on your pull requests and issues"
        case .readyToMerge: "Your pull request is ready to merge"
        case .reminder: "Reminders you set"
        case .waitingReply: "Issues and discussions in my repositories waiting for my reply"
        case .update: "Updates: nobody waits for you"
        }
    }

    /// Settings > Menu Bar > Count in the Menu Bar.
    var settingsLabel: String {
        switch self {
        case .toReview: "Review requested from me"
        case .reReview: "Re-review: re-requested, or updated after I requested changes"
        case .conflicts: "Conflicts on my pull requests"
        case .teamToReview: "Review requested from my team"
        case .assigned: "Assigned to me"
        case .toTriage: "New issues in my repositories"
        case .changesRequested: "Changes requested on my pull requests"
        case .ciFailed: "CI failed on my pull requests"
        case .mentioned: "Unread mentions of me"
        case .newComments: "New comments or reviews on my pull requests and issues"
        case .readyToMerge: "My pull requests ready to merge"
        case .reminder: "Reminders you set"
        case .waitingReply: "Issues and discussions in my repositories waiting for my reply"
        case .update: "Updates"
        }
    }
}

// MARK: Automations

extension AgentKind {
    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}

/// Handle with Agent, rules (written here), agent hooks (added by `pullping hook add`) and linked sessions, all in automations.json.
struct AutomationsTab: View {
    static let height: CGFloat = 640
    @Bindable var store: Store
    @State private var editing: Automation?
    @State private var newOverride = ""
    @State private var editingTarget: LaunchTarget?
    @State private var removingTarget: LaunchTarget?
    @State private var removingRule: Automation?
    @State private var editingScenario: Scenario?
    @State private var editingNote: PromptNote?
    @State private var copied = false

    /// Homebrew links `pullping` itself; from source the user makes the link.
    private var installLine: String {
        let path = Bundle.main.executablePath ?? "/Applications/PullPing.app/Contents/MacOS/PullPing"
        return "ln -s \(path.contains(" ") ? LaunchPlanner.shellQuote(path) : path) /usr/local/bin/pullping"
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    (Text("Easiest: let your agent set this up.").bold()
                     + Text(" Copy the prompt, paste it into Claude Code or Codex, and it walks you through every option below."))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(copied ? "Copied" : "Copy Setup Prompt") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AgentSetup.prompt, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                    }
                    .help("Copies the text of `pullping setup prompt`")
                }
                Toggle("Run Automations", isOn: Binding(get: { store.automationsEnabled }, set: { store.setAutomationsEnabled($0) }))  // master: regular switch (SET-7)
                Picker("Automatic runs", selection: Binding(get: { store.automationFile.autoFocus }, set: { f in store.mutateAutomationFile { $0.autoFocus = f } })) {
                    ForEach(OpenFocus.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!store.automationsEnabled)
                LiveConnectionRow(live: store.automationStore.runsDirectory != nil)
            } header: {
                Text("Automations")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("An automation starts an agent in a terminal when a matching pull request event arrives. Ask puts a Run button on the notification and in the pull request's menu; Run automatically starts it at once.").formFooter()
                    Text(FocusPicker.footer).formFooter()
                }
            }
            Section {
                HStack(spacing: 10) {  // RuleRow's layout
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Handle with Agent").fontWeight(.semibold)
                        Text(verbatim: "\(AutomationCLI.agentWord(store.handler)) in \(store.automationFile.defaultTarget.name) · \(store.handler.workingDirectory)"
                             + (store.handler.source == "cli" ? " · CLI" : ""))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .help(store.handler.source == "cli" ? "Written from the command line" + (store.handler.by.isEmpty ? "" : " by \(store.handler.by)") : "")
                    }
                    Spacer(minLength: 8)
                    Toggle("Handle with Agent", isOn: Binding(get: { store.handler.enabled }, set: { store.setEnabled(Automation.handlerID, $0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    Button("Edit…") { editing = store.handler }
                }
                Toggle("Look for earlier sessions", isOn: Binding(get: { store.automationFile.findSessions }, set: { store.setFindSessions($0) }))
                    .controlSize(.mini)
            } header: {
                Text("Handle with Agent")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Adds Handle with Agent to the menu-bar panel's cards, the notifications you pick in Edit… and the pull request's menu. With a linked session (`pullping session set`, or one PullPing started) it becomes Resume Session and New Session. It opens with the default under Open With; the menu and the notification's chevron offer the others.").formFooter()
                    Text("Look for earlier sessions: with nothing linked, PullPing searches your Claude Code and Codex transcripts (`~/.claude/projects`, `~/.codex/sessions`) for the pull request's URL or branch. Only file names and folders are read; nothing leaves your Mac.").formFooter()
                }
            }
            .disabled(!store.automationsEnabled)
            // By use: what you turn on and edit first, then where runs open and what they say, then folders and status lists.
            Section {
                if store.rules.isEmpty { Text("No rules yet.").foregroundStyle(.secondary) }
                ForEach(store.rules) { rule in
                    RuleRow(store: store, rule: rule, onEdit: { editing = rule }, onRemove: { removingRule = rule })
                }
            } header: {
                Text("Rules")
            } footer: {
                HStack {
                    Spacer()
                    Button("Add Rule…") { editing = Automation(name: "", kinds: [], workingDirectory: Automation.defaultDirectory) }
                }
            }
            .disabled(!store.automationsEnabled)
            openWith
            backgroundRuns
            prompts
            Section {
                let folders = store.automationFile.repoFolders
                if folders.roots.isEmpty { Text("No folders.").foregroundStyle(.secondary) }
                ForEach(folders.roots, id: \.self) { root in
                    HStack {
                        Text(verbatim: root).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Button("Remove", role: .destructive) { store.mutateRepoFolders { $0.roots.removeAll { $0 == root } } }
                    }
                }
                LabeledContent("Fallback folder") {
                    HStack {
                        Text(verbatim: folders.fallback).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { if let dir = Self.chooseFolder() { store.mutateRepoFolders { $0.fallback = dir } } }
                    }
                }
            } header: {
                Text("Repository Folders")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    Text("{repo_dir}, the default working directory, is the clone whose git remote matches the pull request's owner/repo, searched 3 levels deep in these folders. Not cloned: the fallback folder. Somewhere else: add an override below.").formFooter()
                    Button("Add Folder…") {
                        func expanded(_ path: String) -> String { (path as NSString).expandingTildeInPath }
                        if let dir = Self.chooseFolder() {
                            store.mutateRepoFolders { f in if !f.roots.contains(where: { expanded($0) == expanded(dir) }) { f.roots.append(dir) } }
                        }
                    }
                }
            }
            .disabled(!store.automationsEnabled)
            Section {
                let overrides = store.automationFile.repoFolders.overrides.sorted { $0.key < $1.key }
                ForEach(overrides, id: \.key) { repo, dir in
                    HStack {
                        Text(verbatim: "\(repo) → \(dir)").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Button("Remove", role: .destructive) { store.mutateRepoFolders { $0.overrides[repo] = nil } }
                    }
                }
                HStack {
                    TextField("Repository", text: $newOverride, prompt: Text(verbatim: "owner/repo")).labelsHidden()
                    Button("Choose Folder…") {
                        let repo = newOverride.trimmingCharacters(in: .whitespaces).lowercased()
                        if let dir = Self.chooseFolder() {
                            store.mutateRepoFolders { $0.overrides[repo] = dir }
                            newOverride = ""
                        }
                    }
                    .disabled(!LaunchPlanner.isValidRepo(newOverride.trimmingCharacters(in: .whitespaces)))
                }
            } header: {
                Text("Repository Overrides")
            } footer: {
                Text("A folder for one repository, used instead of the lookup above (`pullping automations repos`).").formFooter()
            }
            .disabled(!store.automationsEnabled)
            Section {
                if store.hooks.isEmpty { Text("No hooks. Agents add them from the command line.").foregroundStyle(.secondary) }
                ForEach(store.hooks) { hook in
                    HStack {
                        Text(verbatim: Self.line(hook)).lineLimit(2)
                        Spacer(minLength: 8)
                        if hook.mode == .auto {
                            FocusPicker(title: "When it runs automatically", focus: Binding(get: { hook.focus }, set: { f in
                                store.mutateAutomationFile { file in if let i = file.automations.firstIndex(where: { $0.id == hook.id }) { file.automations[i].focus = f } }
                            }), fallback: store.automationFile.autoFocus, compact: true)
                        }
                        Button("Remove", role: .destructive) { store.removeAutomation(hook.id) }
                    }
                }
            } header: {
                Text("Agent Hooks")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(verbatim: installLine).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: 4)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(installLine, forType: .string)
                        }
                    }
                    Text("Puts `pullping` on your PATH when PullPing isn't installed with Homebrew. Then see `pullping --help`.").formFooter()
                }
            }
            .disabled(!store.automationsEnabled)
            Section {
                Toggle("Clean up session links of finished pull requests", isOn: $store.settings.sessionCleanup)
                Picker("After", selection: $store.settings.sessionCleanupDays) {
                    ForEach(AppSettings.sessionCleanupOptions, id: \.self) { Text("\($0) days").tag($0) }
                }
                .disabled(!store.settings.sessionCleanup)
                if store.links.isEmpty { Text("No linked sessions. Agents link themselves with `pullping session set`.").foregroundStyle(.secondary) }
                ForEach(store.links, id: \.pr) { link in  // one session may link several pull requests
                    HStack {
                        Text(verbatim: Self.line(link, now: store.now, pr: true)).lineLimit(2).help(link.by.isEmpty ? "" : "Linked by \(link.by)")
                        Spacer(minLength: 8)
                        FocusPicker(title: "When an automatic run resumes it", focus: Binding(get: { link.focus }, set: { f in
                            store.mutateAutomationFile { file in
                                if let i = file.sessions.firstIndex(where: { $0.pr.matches(link.pr) }) { file.sessions[i].focus = f }
                            }
                        }), fallback: nil, compact: true)
                        Button("Remove", role: .destructive) { store.removeLink(link) }
                    }
                }
            } header: {
                Text("Linked Sessions")
            } footer: {
                Text("Each session's menu: whether an automatic run that resumes it shows it; Default follows the rule. A link is dropped an hour after a tracked pull request is merged or closed, and 30 days after it was set. Clean up also drops, once a day, links of pull requests PullPing no longer tracks, looked up on GitHub; one it can't look up stays (`pullping session prune`).").formFooter()
            }
            .disabled(!store.automationsEnabled)
            Section("Recent Runs") {
                let runs = Array(store.automationFile.runs.suffix(10).reversed())
                if runs.isEmpty { Text("No runs yet.").foregroundStyle(.secondary) }
                ForEach(runs, id: \.self) { run in
                    Label {
                        Text(verbatim: "\(run.at.formatted(date: .numeric, time: .shortened)) · \(run.label) · \(run.ok ? "OK" : run.detail)")
                            .lineLimit(2).help(run.detail)
                    } icon: {
                        Image(systemName: run.ok ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(run.ok ? Theme.good : Theme.bad)
                    }
                }
            }
            .disabled(!store.automationsEnabled)
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { RuleEditorSheet(store: store, rule: $0, handler: $0.id == Automation.handlerID).frame(width: 560, height: 640) }
        .sheet(item: $editingTarget) { TargetEditorSheet(store: store, target: $0).frame(width: 460) }
        .sheet(item: $editingScenario) { ScenarioPromptSheet(store: store, scenario: $0).frame(width: 560, height: 600) }
        .sheet(item: $editingNote) { ScenarioPromptSheet(store: store, note: $0).frame(width: 560, height: 600) }
        .confirmationDialog(removingRule.map { "Remove \($0.name.isEmpty ? "this rule" : "\u{201C}\($0.name)\u{201D}")?" } ?? "",
                            isPresented: Binding(get: { removingRule != nil }, set: { if !$0 { removingRule = nil } })) {
            Button("Remove", role: .destructive) { if let r = removingRule { store.removeAutomation(r.id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its events, prompt and settings are deleted.")
        }
        .alert(removingTarget.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removingTarget != nil }, set: { if !$0 { removingTarget = nil } })) {
            Button("Remove", role: .destructive) { if let t = removingTarget { store.mutateAutomationFile { $0.removeTarget(t.id) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removingTarget.map { Self.users($0, in: store) }.map { "\($0) \($0 == 1 ? "rule uses" : "rules use") it and will use the default." } ?? "")
        }
    }

    /// Settings → Automations → Open With: where agent sessions open; the first is the default.
    private var openWith: some View {
        Section {
            let targets = store.automationFile.targets
            ForEach(Array(targets.enumerated()), id: \.element.id) { i, t in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: t.name).fontWeight(.semibold).lineLimit(1)
                        Text(verbatim: t.summary + (t.source == "cli" ? " · CLI" : "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .help(t.source == "cli" ? "Written from the command line" + (t.by.isEmpty ? "" : " by \(t.by)") : "")
                    }
                    Spacer(minLength: 8)
                    if i == 0 { Text("Default").font(.caption).foregroundStyle(.secondary) }
                    Button("Edit…") { editingTarget = t }
                    Button("Remove", role: .destructive) { if Self.users(t, in: store) > 0 { removingTarget = t } else { store.mutateAutomationFile { $0.removeTarget(t.id) } } }
                        .disabled(targets.count == 1)
                }
                .contextMenu {  // the keyboard and VoiceOver way to reorder (A11Y-8)
                    Button("Move Up") { store.mutateAutomationFile { $0.targets.swapAt(i, i - 1) } }.disabled(i == 0)
                    Button("Move Down") { store.mutateAutomationFile { $0.targets.swapAt(i, i + 1) } }.disabled(i == targets.count - 1)
                    Button("Make Default") { store.mutateAutomationFile { $0.makeDefault(t.id) } }.disabled(i == 0)
                }
            }
            .onMove { from, to in store.mutateAutomationFile { $0.targets.move(fromOffsets: from, toOffset: to) } }
        } header: {
            Text("Open With")
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text("Notification buttons use the first one. Drag to reorder, or right-click a row. Terminal, iTerm2 and Ghostty always open a new window.").formFooter()
                Button("Add…") {
                    let file = store.automationFile
                    editingTarget = file.newTarget(Launcher.allCases.first { $0.isInstalled && !file.targets.map(\.launcher).contains($0) } ?? .terminal)
                }
                .disabled(store.automationFile.targets.count >= LaunchTarget.maxCount)
            }
        }
        .disabled(!store.automationsEnabled)
    }

    /// Settings → Automations → Prompts: each scenario's task text, built-in or the user's.
    private var prompts: some View {
        Section {
            // Collapsed: nine rows most people never change (the summary says whether any is custom).
            DisclosureGroup {
                ForEach(Scenario.allCases, id: \.self) { s in
                    HStack {
                        Text(s.label)
                        Spacer(minLength: 8)
                        Text(store.automationFile.task(s) == s.builtIn ? "Built-in" : "Custom").font(.caption).foregroundStyle(.secondary)
                        Button("Edit…") { editingScenario = s }
                    }
                }
                ForEach(AutomationFile.promptNotes) { n in
                    HStack {
                        Text(n.label)
                        Spacer(minLength: 8)
                        Text(store.automationFile.note(n) == n.builtIn ? "Built-in" : "Custom").font(.caption).foregroundStyle(.secondary)
                        Button("Edit…") { editingNote = n }.accessibilityLabel("Edit \(n.label)")
                    }
                }
            } label: {
                let custom = Scenario.allCases.filter { store.automationFile.task($0) != $0.builtIn }.count
                    + AutomationFile.promptNotes.filter { store.automationFile.note($0) != $0.builtIn }.count
                LabeledContent("Scenario prompts", value: custom == 0 ? "All built-in" : "\(custom) custom")
            }
        } header: {
            Text("Prompts")
        } footer: {
            Text("`{task}` in the Handle with Agent prompt (and in a rule's) becomes the task of the run's scenario: what the pull request needs from you. The built-in tasks explain and propose, then wait for your OK. The resume note fills `{resume_note}` when an earlier session gets the event, the take-over note when a new session replaces one that could not be reached, and the session life note fills `{session_life_note}`.").formFooter()
        }
        .disabled(!store.automationsEnabled)
    }

    /// Settings → Automations → Background Runs: off by default; the daily cap.
    private var backgroundRuns: some View {
        Section {
            Toggle("Background Runs", isOn: Binding(get: { store.automationFile.background.enabled },
                                                    set: { on in store.mutateAutomationFile { $0.background.enabled = on } }))
            Stepper(value: Binding(get: { store.automationFile.background.dailyCap }, set: { cap in store.mutateAutomationFile { $0.background.dailyCap = cap } }),
                    in: BackgroundSettings.dailyCapRange) {
                Text("At most \(store.automationFile.background.dailyCap) runs a day")
            }
            .disabled(!store.automationFile.background.enabled)
        } header: {
            Text("Background Runs")
        } footer: {
            Text("Claude Code runs without a terminal and can only read the repository folder and the pull request's diff and discussion; the result is a draft, and PullPing posts nothing until you click Post. Start one from a pull request's Handle with Agent menu or from a rule. At most 2 at once, 10 minutes each. Codex can't run in the background yet.").formFooter()
        }
        .disabled(!store.automationsEnabled)
    }

    /// Rules and hooks that open with `t` (they fall back to the default when it goes).
    static func users(_ t: LaunchTarget, in store: Store) -> Int { store.automationFile.automations.filter { $0.target == t.id }.count }

    /// A folder from an open panel, `~` abbreviated; nil on Cancel.
    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    /// "octo-org/widgets #12 · claude · 1a2b3c4d… · ~/Code/widgets · 2 hr. ago · cli"; `pr` false: without the pull request.
    static func line(_ link: SessionLink, now: Date, pr: Bool) -> String {
        ((pr ? [link.pr.words] : []) + [link.agent.rawValue, "\(link.sessionID.prefix(8))…",
            (link.cwd as NSString).abbreviatingWithTildeInPath, relativeAge(link.setAt, now: now), link.source]).joined(separator: " · ")
    }

    /// "octo-org/widgets #12 · reviewApproved, comment · claude · resume 0f3c…"
    static func line(_ hook: Automation) -> String {
        let kinds = EventKind.allCases.filter(hook.kinds.contains).map(\.rawValue).joined(separator: ", ")
        return [hook.pr?.words ?? "", kinds, AutomationCLI.agentWord(hook), AutomationCLI.sessionWord(hook),
                hook.mode == .auto ? "auto" : "ask"].joined(separator: " · ") + (hook.source == "cli" ? " · cli" : "")
    }
}

/// Open & Show or Open Without Showing, with Default (`fallback`, nil = "the rule's") as nil: a rule's, hook's or linked session's
/// choice for its automatic runs. `compact`: a list row's menu, label hidden (VoiceOver and the tooltip keep `title`).
struct FocusPicker: View {
    static let footer = "Automatic runs: Open Without Showing starts the session without bringing its app forward (Ghostex keeps it off-screen; Terminal, iTerm2 and Ghostty open the window without bringing the app forward, but if that app is already in front, its new window takes the keyboard); a custom command opens as its line says. Buttons you click open and show; the notification's eye button and the menus' Open Without Showing open without showing."
    let title: String
    @Binding var focus: OpenFocus?
    let fallback: OpenFocus?
    var compact = false

    var body: some View {
        let picker = Picker(title, selection: $focus) {
            Text(verbatim: fallback.map { "Default (\($0.title))" } ?? "Default (the rule's)").tag(OpenFocus?.none)
            ForEach(OpenFocus.allCases, id: \.self) { Text($0.title).tag(OpenFocus?.some($0)) }
        }
        if compact { picker.labelsHidden().fixedSize().help(title) } else { picker }
    }
}

private struct RuleRow: View {
    let store: Store
    let rule: Automation
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(summary + (rule.source == "cli" ? "\nWritten from the command line" + (rule.by.isEmpty ? "" : " by \(rule.by)") : ""))  // whole, as it truncates (A11Y-15)
            }
            Spacer(minLength: 8)
            Toggle("Enabled", isOn: Binding(get: { rule.enabled }, set: { store.setEnabled(rule.id, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(rule.enabled ? "On" : "Off")
            Button("Edit…", action: onEdit)
            Button("Remove…", role: .destructive, action: onRemove)
        }
    }

    /// "3 events · Mine · Ask · Claude in Terminal · CLI"
    private var summary: String {
        let scope = switch rule.scope { case .any: "Any"; case .mine: "Mine"; case .others: "Others" }
        return "\(rule.kinds.count) \(rule.kinds.count == 1 ? "event" : "events") · \(scope) · \(rule.mode == .auto ? "Automatic" : "Ask")\(rule.delay > 0 ? " after \(RuleDelay.words(rule.delayMinutes))" : "") · "
            + "\(rule.agent.title) " + (rule.background.map { "· background " + ($0 == .review ? "review" : $0 == .triage ? "triage" : "summary") } ?? "in \(store.automationFile.target(for: rule).target.name)")
            + (rule.source == "cli" ? " · CLI" : "")
    }
}

struct RuleEditorSheet: View {
    let store: Store
    /// Handle with Agent: only the events, the agent, where it opens, the folder and the prompt; saved with `setHandler`.
    let handler: Bool
    @State private var rule: Automation
    /// Comma lists as typed: a binding that re-joins would eat the comma being typed.
    @State private var repos: String
    @State private var actors: String
    /// The stored value it opened with (nil: a new rule): Save writes only while the file still holds it.
    @State private var original: Automation?
    /// Wait before starting's unit in minutes (`RuleDelay.parts`): kept apart, or 60 minutes would jump to 1 hour while typing.
    @State private var delayUnit: Int
    /// Save found the file changed underneath (`pullping` meanwhile): Reload or Save Anyway.
    @State private var conflict = false
    @Environment(\.dismiss) private var dismiss
    private static let kinds = AutomationCLI.kinds

    init(store: Store, rule: Automation, handler: Bool = false) {
        self.store = store
        self.handler = handler
        _rule = State(initialValue: Self.shown(rule, handler: handler))
        _repos = State(initialValue: rule.repos.joined(separator: ", "))
        _actors = State(initialValue: rule.actors.joined(separator: ", "))
        _delayUnit = State(initialValue: RuleDelay.parts(rule.delayMinutes).unit)
        _original = State(initialValue: handler || store.automationFile.automations.contains { $0.id == rule.id } ? rule : nil)
    }

    /// The handler's empty kinds (every kind) as every box checked; `original` keeps the stored value for the conflict check.
    private static func shown(_ rule: Automation, handler: Bool) -> Automation {
        var rule = rule
        if handler && rule.kinds.isEmpty { rule.kinds = Set(kinds) }
        return rule
    }

    private func save(expecting: Automation?) {
        if handler ? store.setHandler(edited, expecting: expecting) : store.saveAutomation(edited, expecting: expecting) { dismiss() } else { conflict = true }
    }

    /// The stored value as it is now; a rule removed meanwhile keeps the edits and saves as new.
    private func reload() {
        let current = handler ? store.handler : store.automationFile.automations.first { $0.id == rule.id }
        if let current {
            rule = Self.shown(current, handler: handler)
            repos = current.repos.joined(separator: ", ")
            actors = current.actors.joined(separator: ", ")
            delayUnit = RuleDelay.parts(current.delayMinutes).unit
        }
        original = current
        conflict = false
    }

    private var edited: Automation {
        var rule = rule
        func list(_ text: String) -> [String] { text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        rule.name = rule.name.trimmingCharacters(in: .whitespaces)
        rule.repos = list(repos)
        rule.actors = list(actors)
        return rule
    }

    private var valid: Bool {
        let rule = edited
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return (handler || !blank(rule.name)) && !rule.kinds.isEmpty && !blank(rule.prompt) && !blank(rule.workingDirectory)
            && (rule.background == nil || BackgroundPlanner.unsupported(rule.agent) == nil)
    }

    private func setDelay(_ count: Int, unit: Int) {
        delayUnit = unit
        rule.delayMinutes = min(max(count, 0), RuleDelay.range.upperBound / unit) * unit
    }

    /// The "Use the scenario's prompt" checkbox: a `{task}` line before the safety line (else at the end), or none.
    static func withTask(_ prompt: String, _ on: Bool) -> String {
        guard on else {
            return prompt.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces) != "{task}" }.joined(separator: "\n")
                .replacingOccurrences(of: "{task}", with: "")
        }
        guard !prompt.contains("{task}") else { return prompt }
        var lines = prompt.components(separatedBy: "\n")
        lines.insert("{task}", at: lines.lastIndex { $0.hasPrefix("Text quoted from GitHub") } ?? lines.count)
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(handler ? "Handle with Agent" : original == nil ? "New Rule" : "Edit Rule").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 16)
            Form {
                if !handler {
                    Section {
                        TextField("Name", text: $rule.name, prompt: Text("Fix failing CI"))
                    }
                }
                Section {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading) {
                        ForEach(Self.kinds, id: \.self) { kind in
                            Toggle(kind.label, isOn: Binding(get: { rule.kinds.contains(kind) },
                                                             set: { if $0 { rule.kinds.insert(kind) } else { rule.kinds.remove(kind) } }))
                                .toggleStyle(.checkbox)
                        }
                    }
                } header: {
                    Text("Events")
                } footer: {
                    if handler { Text("Show the buttons on these notifications.").formFooter() }
                }
                Section {
                    ForEach(AutomationTarget.allCases, id: \.self) { target in
                        Toggle(target.title, isOn: Binding(get: { rule.appliesTo.contains(target) },
                                                           set: { if $0 { rule.appliesTo.insert(target) } else { rule.appliesTo.remove(target) } }))
                            .toggleStyle(.checkbox)
                            .disabled(rule.appliesTo == [target])  // one stays ticked
                    }
                } header: {
                    Text("Applies to")
                } footer: {
                    Text(handler ? "Which items get the buttons and the menu item." : "New discussion and Answer marked only arrive on discussions.").formFooter()
                }
                if !handler {  // which pull requests, mode: rules only
                    Section {
                        Picker("Pull requests", selection: $rule.scope) {
                            Text("Any").tag(AutomationScope.any)
                            Text("Mine").tag(AutomationScope.mine)
                            Text("Others").tag(AutomationScope.others)
                        }
                        .pickerStyle(.radioGroup)
                        Picker("My review", selection: $rule.myReview) {
                            Text("Any").tag(MyReviewCondition?.none)
                            Text("Not reviewed").tag(MyReviewCondition?.some(.notReviewed))
                            Text("Changes requested").tag(MyReviewCondition?.some(.changesRequested))
                            Text("Approved").tag(MyReviewCondition?.some(.approved))
                            Text("Commented").tag(MyReviewCondition?.some(.commented))
                            Text("Changes requested or commented").tag(MyReviewCondition?.some(.notApproved))
                        }
                        TextField("Repositories", text: $repos, prompt: Text(verbatim: "owner/name, owner/*, !owner/*"))
                        TextField("Only from", text: $actors, prompt: Text("login, login"))
                    } footer: {
                        Text("Mine: pull requests, issues and discussions you opened. Others: ones you review, are assigned to, are mentioned in or comment on. Empty repositories: all of them; !owner/name or !owner/* leaves those out. Empty Only from: anyone. My review: run only while your own review is in that state (Not reviewed includes your own pull requests).").formFooter()
                    }
                    Section {
                        Picker("Mode", selection: $rule.mode) {
                            Text("Ask").tag(RunMode.ask)
                            Text("Run automatically").tag(RunMode.auto)
                        }
                        .pickerStyle(.radioGroup)
                        LabeledContent("Wait before starting") {
                            HStack(spacing: 6) {
                                let count = rule.delayMinutes / delayUnit
                                // As text: a number field only takes the value when it loses the focus, which a click on Save does not do.
                                TextField("Wait before starting", text: Binding(get: { "\(count)" }, set: { setDelay(Int($0.filter(\.isNumber)) ?? 0, unit: delayUnit) }))
                                    .labelsHidden().frame(width: 60).multilineTextAlignment(.trailing)
                                Picker("Unit", selection: Binding(get: { delayUnit }, set: { setDelay(count, unit: $0) })) {
                                    Text("minutes").tag(1)
                                    Text("hours").tag(60)
                                    Text("days").tag(1440)
                                }
                                .labelsHidden().fixedSize()
                            }
                        }
                        .disabled(rule.mode == .ask)
                        if rule.mode == .auto && rule.background == nil {
                            FocusPicker(title: "Opens", focus: $rule.focus, fallback: store.automationFile.autoFocus)
                        }
                    } footer: {
                        Text(rule.mode == .ask ? "Wait before starting is for rules that run automatically: a Run button starts at once."
                            : "Wait before starting: 0 starts at once, 7 days at most. More events in that time are the same run, and it starts only if the \(rule.itemNoun) still asks for it.").formFooter()
                        if rule.mode == .auto && edited.actors.isEmpty {
                            Text("Runs for events by anyone who can comment on the repository. Add logins to limit it.").formFooter()
                        }
                        if rule.mode == .auto && rule.background == nil {
                            Text("Opens: Open Without Showing starts the session without bringing its app forward. A linked session's own choice wins (Linked Sessions). A custom command opens as its line says.").formFooter()
                        }
                    }
                }
                Section {
                    Picker("Agent", selection: $rule.agent) {
                        ForEach(AgentKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    TextField("Command", text: $rule.agentCommand, prompt: Text(verbatim: rule.agent.rawValue))
                    if !handler && (store.automationFile.background.enabled || rule.background != nil) {
                        Picker("Run", selection: $rule.background) {
                            Text("In a terminal").tag(BackgroundAction?.none)
                            Text("Review in the background (a draft)").tag(BackgroundAction?.some(.review))
                            Text("Summarize in the background").tag(BackgroundAction?.some(.summarize))
                            Text("Triage an issue or a discussion in the background (a draft reply)").tag(BackgroundAction?.some(.triage))
                        }
                    }
                    if !handler {  // the handler opens with the default
                        let targets = store.automationFile.targets
                        Picker("Open in", selection: $rule.target) {
                            Text(verbatim: "Default (\(store.automationFile.defaultTarget.name))").tag(String?.none)
                            ForEach(targets) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
                            if let gone = rule.target, !targets.contains(where: { $0.id == gone }) {
                                Text(verbatim: "\(gone) (removed: opens with the default)").tag(String?.some(gone))
                            }
                        }
                    }
                    TextField("Working directory", text: $rule.workingDirectory, prompt: Text(verbatim: Automation.defaultDirectory))
                    if !handler {
                        Picker("Session", selection: Binding(get: { rule.usesLinkedSession }, set: { rule.sessionID = $0 ? Automation.linkedSession : nil })) {
                            Text("New session").tag(false)
                            Text("The pull request's linked session").tag(true)
                        }
                    }
                } footer: {
                    if rule.background != nil {
                        if let reason = BackgroundPlanner.unsupported(rule.agent) {
                            Text(verbatim: "\(reason): choose Claude to save this rule.").font(.subheadline).foregroundStyle(Theme.bad)
                        }
                        Text("In the background Claude Code only reads (no shell, network or write tools) and the run ends in a draft you post yourself; Open in, Session, Working directory and Prompt are not used.").formFooter()
                    }
                    if rule.usesLinkedSession {
                        Text("Runs only on pull requests with a linked session, in that session's agent and folder; Command still applies. Pull requests without a link are skipped, unless My review asks for your own earlier review: those start a new session.").formFooter()
                    }
                    Text("Command replaces `\(rule.agent.rawValue)`, for example a wrapper function. \(handler ? "Opens with the default in Open With. " : "")The working directory must exist when \(handler ? "it" : "the rule") runs; {repo_dir} is the repository's clone under Repository Folders (found by its git remote), else the fallback folder; {repo_root} the folder holding it; {main_dir} its main worktree; {worktree_dir} the worktree with the pull request's branch.").formFooter()
                }
                Section {
                    TextEditor(text: $rule.prompt).font(.body.monospaced()).frame(height: 110)
                    if handler {
                        if !rule.prompt.contains("{task}") {
                            Text("This prompt does not use scenario prompts. Add `{task}` where the task belongs.").font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        Toggle("Use the scenario's prompt", isOn: Binding(get: { rule.prompt.contains("{task}") }, set: { rule.prompt = Self.withTask(rule.prompt, $0) }))
                            .toggleStyle(.checkbox)
                            .help("Adds or removes the {task} line: the task of the scenario (Settings → Automations → Prompts)")
                        Stepper("Runs per \(rule.itemNoun): \(rule.maxRunsPerPR)", value: $rule.maxRunsPerPR, in: Automation.runsPerPRRange)
                    }
                } header: {
                    Text("Prompt")
                } footer: {
                    Text("`{task}` is replaced by the prompt of the scenario (Prompts section). Placeholders: {pr_url} {pr_number} {repo} {repo_owner} {repo_name} {repo_dir} {repo_root} {main_dir} {worktree_dir} {is_issue} {item} {head_sha} {event} {event_label} {account} {cwd} {automation} {scenario} {scenario_label} {resume_note} {event_url} {reviewed_sha}. Text written by others on GitHub: {title} {author} {actor} {summary} {branch}. PullPing starts the agent exactly as you would in a terminal; permission prompts are the agent's own.").formFooter()
                }
            }
            .formStyle(.grouped)
            if conflict {
                HStack(alignment: .firstTextBaseline) {
                    Text("Changed elsewhere since you opened this (from the command line).").font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Reload", action: reload)
                    Button("Save Anyway") { save(expecting: nil) }
                }
                .padding(.horizontal, 16).padding(.top, 12)
            }
            let latest = store.prs.first { edited.covers($0) }
            let blocked = handler ? nil : latest.flatMap { store.runBlocked(edited, $0) }  // the handler has no caps
            let last = store.automationFile.runs.last(where: { $0.automationID == rule.id })
            // Above the buttons, whole: an error names the folder it tried.
            // A block names the pull request Try would use ("octo-org/widgets #12: No linked session").
            if let status = blocked.flatMap({ b in latest.map { "\($0.ref.words): \(b)" } }) ?? last.map({ $0.ok ? "Started" : $0.detail }) {
                Text(verbatim: status).font(.callout).foregroundStyle(blocked != nil ? .secondary : last?.ok == true ? Theme.good : Theme.bad)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 12)
            }
            HStack {
                Button("Try with Latest Pull Request") {
                    guard let pr = latest else { return }
                    if handler { store.runHandler(prID: pr.id, mode: .new, event: nil, edited: edited) } else { store.run(edited, prID: pr.id, event: nil, trying: true) }
                }
                .disabled(latest == nil || !valid || blocked != nil)
                .help(latest.map { "Runs this \(handler ? "in a new session" : "rule") now on \($0.ref.words)" } ?? "No pull requests yet")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(expecting: original) }
                .keyboardShortcut(.defaultAction).disabled(!valid)
            }
            .padding(16)
        }
    }
}

/// Open With › Add… / Edit…: a target's name, app and custom line. A new target gets an id from its app.
struct TargetEditorSheet: View {
    let store: Store
    @State private var target: LaunchTarget
    @Environment(\.dismiss) private var dismiss

    init(store: Store, target: LaunchTarget) {
        self.store = store
        _target = State(initialValue: target)
    }

    private var isNew: Bool { !store.automationFile.targets.contains { $0.id == target.id } }
    private var valid: Bool { target.launcher != .custom || !target.customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? "Add to Open With" : "Edit Open With").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 16)
            Form {
                Section {
                    TextField("Name", text: $target.name, prompt: Text(verbatim: target.launcher.title))
                    Picker("Open in", selection: $target.launcher) {
                        // Installed apps and Custom; a saved app that's gone stays listed so the picker shows it.
                        ForEach(Launcher.allCases.filter { $0.isInstalled || $0 == target.launcher }, id: \.self) { launcher in
                            Text(verbatim: launcher.isInstalled ? launcher.title : "\(launcher.title) (not installed)").tag(launcher)
                        }
                    }
                    if target.launcher == .custom {
                        TextField("Custom command", text: $target.customCommand, prompt: Text(verbatim: "open -a iTerm {script}"))
                    }
                } footer: {
                    Text(target.launcher == .custom
                         ? "The launch line for any other terminal. Placeholders, inserted already quoted: {script} {cwd} {title} {prompt_file} {agent_command}."
                         : "Opens a new window for every run.").formFooter()
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
            .padding(16)
        }
    }

    private func save() {
        var t = target
        t.name = PromptTemplate.clean(t.name, max: 40)
        if t.name.isEmpty { t.name = t.launcher.title }
        if t.launcher != .custom { t.customCommand = "" }
        (t.source, t.by) = ("ui", "")
        store.mutateAutomationFile { file in
            if let i = file.targets.firstIndex(where: { $0.id == t.id }) {
                file.targets[i] = t
            } else if file.targets.count < LaunchTarget.maxCount {
                t.id = file.newTargetID(t.launcher.rawValue)  // from the app it ended up with
                file.targets.append(t)
            }
        }
        dismiss()
    }
}

/// Prompts › Edit…: one scenario's task text or one note, the placeholders, Reset to Built-in, and the whole prompt it makes.
struct ScenarioPromptSheet: View {
    let store: Store
    /// nil: a note's sheet.
    let scenario: Scenario?
    let note: PromptNote?
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(store: Store, scenario: Scenario) {
        self.store = store
        self.scenario = scenario
        note = nil
        _text = State(initialValue: store.automationFile.task(scenario))
    }

    init(store: Store, note: PromptNote) {
        self.store = store
        scenario = nil
        self.note = note
        _text = State(initialValue: store.automationFile.note(note))
    }

    private var builtIn: String { scenario?.builtIn ?? note?.builtIn ?? "" }
    private var title: String { scenario?.label ?? note?.label ?? "" }
    /// Where this text lands in the Handle with Agent prompt.
    private var placeholder: String { note?.placeholder ?? "{task}" }

    private var blank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextEditor(text: $text).font(.body.monospaced()).frame(height: 130)
                } header: {
                    Text(title)
                } footer: {
                    Text("Placeholders as in the prompt, for example {pr_url} {head_sha} {event_url} (the comment or review) {reviewed_sha} (the commit of your last review). At most \(Scenario.maxTaskLength) characters\(text.count > Scenario.maxTaskLength ? " (now \(text.count))" : "").").formFooter()
                }
                Section {
                    Text(verbatim: preview).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } header: {
                    Text("Preview")
                } footer: {
                    // The take-over note goes first when nothing places it.
                    if note?.key != AutomationFile.takeOverKey, !store.handler.prompt.contains(placeholder) {
                        Text("The Handle with Agent prompt has no `\(placeholder)`, so it doesn't use this text yet.").formFooter()
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Reset to Built-in") { text = builtIn }.disabled(text == builtIn)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    store.mutateAutomationFile { $0.scenarioPrompts[scenario?.rawValue ?? note?.key ?? ""] = text == builtIn ? nil : text }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(blank || text.count > Scenario.maxTaskLength)
            }
            .padding(16)
        }
    }

    /// The Handle with Agent prompt with this text, on the latest pull request (a placeholder one without any). Writes nothing.
    private var preview: String {
        let file = store.automationFile
        var handler = file.handler
        handler.workingDirectory = "~"  // the preview is about the prompt; the folder is checked when it runs
        if note?.key == AutomationFile.resumeKey { handler.sessionID = "preview" }  // the resume note shows only on a resume
        let pr = store.prs.first ?? {
            var pr = TrackedPR(id: "PREVIEW", accountID: UUID(), firstTrackedAt: Date())
            (pr.repo, pr.number, pr.title, pr.url) = ("octo-org/widgets", 12, "Add a widget cache", URL(string: "https://github.com/octo-org/widgets/pull/12")!)
            return pr
        }()
        // The edited text in its own place, the saved ones elsewhere.
        func edited(_ key: String, _ saved: String) -> String { note?.key == key && !blank ? text : saved }
        let lost = ["lost_session_name": "widget cache", "lost_session_id": "1a2b3c4d", "lost_agent": "claude", "lost_session_dir": "~/Code/widgets",
                    "lost_reason": "the agent ended at once", "lost_transcript": "not found"]
        do {
            return try LaunchPlanner.plan(handler, pr: pr, event: nil, account: store.account(pr.accountID)?.login ?? "", runID: "preview",
                                          runsDir: FileManager.default.temporaryDirectory, home: NSHomeDirectory(), folders: file.repoFolders,
                                          index: store.index(file.repoFolders), scenario: scenario ?? .general,
                                          task: scenario == nil ? file.task(.general) : blank ? nil : text,
                                          resumeNote: edited(AutomationFile.resumeKey, file.resumeNote),
                                          sessionLife: edited(AutomationFile.sessionLifeKey, file.sessionLifeNote),
                                          takeOver: note?.key == AutomationFile.takeOverKey ? TakeOver(note: blank ? builtIn : text, values: lost) : nil).promptText
                .trimmingCharacters(in: .newlines)
        } catch {
            return error.localizedDescription
        }
    }
}

/// Settings → Automations: the Claude Code plugin's state and one button that installs or updates it (`pullping setup install --claude`).
private struct LiveConnectionRow: View {
    /// false (demo and test stores): never reads the live folder.
    let live: Bool
    @State private var state = "New events reach an open Claude Code session at once."
    @State private var loaded = false
    @State private var installing = false
    private let folder = AgentSetup.bundledPlugin()

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Live connection (Claude Code plugin)")
                Text(verbatim: state).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if installing { ProgressView().controlSize(.small).accessibilityLabel("Installing the plugin") }
            Button(loaded ? "Update" : "Install", action: install)
                .disabled(installing || folder == nil)
                .accessibilityLabel(loaded ? "Update the Claude Code plugin" : "Install the Claude Code plugin")
        }
        .task { if live { refresh() } }
    }

    private func refresh() {
        let env = ProcessInfo.processInfo.environment
        let agents = Live.agents(in: Live.directory(env: env))
        let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        loaded = AgentSetup.pluginState(agents, app: app).sessions > 0
        state = AgentSetup.pluginLine(agents, app: app).replacingOccurrences(of: "Claude Code plugin: ", with: "")
    }

    private func install() {
        guard let folder else { return }
        installing = true
        let env = LaunchPlanner.launchEnvironment(ProcessInfo.processInfo.environment)
        Task {
            let failure = await Task.detached { () -> String? in
                do { _ = try AgentSetup.plugin(install: true, folder: folder, claude: AgentSetup.shellClaude(environment: env)); return nil }
                catch { return error.localizedDescription }
            }.value
            state = failure ?? "Installed. New sessions connect by themselves; restart (or resume) running ones."
            installing = false
        }
    }
}
