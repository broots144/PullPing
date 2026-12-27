import AppKit
import PadinaDesignSystem
import PullPingCore
import SwiftUI

// MARK: Accounts

struct AccountsTab: View {
    @Bindable var store: Store
    @State private var adding = false
    @State private var removing: Account?

    var body: some View {
        PDPane {
            PDGroup("Accounts", caption: "Tokens are stored in your login keychain.") {
                if store.accounts.isEmpty { PDNothing("No accounts yet.", symbol: "person.2") }
                ForEach($store.accounts) { $account in
                    AccountRow(account: $account, status: store.statuses[account.id], persist: store.persist) { removing = account }
                }
            } trailing: {
                Button("Add Account…") { adding = true }.pdButton(small: true, tip: "Sign in with GitHub or a token")
            }
        }
        .sheet(isPresented: $adding) { AddAccountSheet(store: store) }
        .confirmationDialog(removing.map { "Remove \($0.displayName)?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { account in
            Button("Remove", role: .destructive) { store.removeAccount(account.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its token is deleted from the keychain and its pull requests leave the list. This can't be undone.")
        }
    }
}

private struct AccountRow: View {
    @Binding var account: Account
    let status: AccountStatus?
    let persist: Bool
    let onRemove: () -> Void

    var body: some View {
        PDBlock {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Avatar(url: account.avatarURL).scaleEffect(1.5).frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: "@\(account.login)").font(PDType.rowTitle).lineLimit(1)
                        HStack(spacing: 3) {
                            Image(systemName: statusSymbol).accessibilityHidden(true)
                            Text(statusWord).lineLimit(1)
                        }
                        .font(PDType.font(11.5)).foregroundStyle(account.enabled && status?.isError == true ? Theme.bad : Theme.look.secondaryInk)
                        .help(statusWord)
                    }
                    Spacer(minLength: 8)
                    TextField("Label", text: $account.label, prompt: Text("Work").foregroundStyle(Theme.look.secondaryInk).fontWeight(.regular))
                        .labelsHidden()
                        .pdField(width: 120)
                    Toggle("Enabled", isOn: $account.enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .help(account.enabled ? "Checking this account" : "Not checking this account")
                    Button("Remove…", role: .destructive, action: onRemove)
                        .pdButton(small: true, tip: "Delete its token and take its pull requests off the list").accessibilityLabel(Text(verbatim: "Remove @\(account.login)…"))
                }
                if account.isReadOnly, account.enabled {
                    let service = persist ? account.tokenService : nil
                    InstallNote(login: account.login) { service.flatMap(Keychain.get) }.padding(.leading, 34)  // under the name
                }
            }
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

private extension Text {
    /// Explaining words inside a group.
    func explaining() -> some View { font(PDType.font(11.5)).foregroundStyle(Theme.look.secondaryInk).fixedSize(horizontal: false, vertical: true) }
}

/// Where the read-only GitHub App is installed, with the link to install it. Sign-in works without that, but private repositories would just be
/// missing. Checked each time its window becomes the key one, so also when the user comes back from the browser.
struct InstallNote: View {
    let login: String
    /// Runs in the background (it may read the keychain).
    let token: @Sendable () -> String?
    /// nil: not known.
    @State private var installed: [GitHubClient.Installation]?
    @Environment(\.controlActiveState) private var windowState

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let missing {
                Label(missing, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.needsYou)
            } else {
                let owners = (installed ?? []).filter { !$0.suspended }.map(\.owner)
                Text(verbatim: "Read-only" + (owners.isEmpty ? "" : " · installed on \(owners.formatted(.list(type: .and)))")).foregroundStyle(Theme.look.secondaryInk)
            }
            Spacer(minLength: 8)
            Button(installed?.isEmpty == true ? "Install…" : "Repositories…") { NSWorkspace.shared.open(GitHubOAuth.installURL) }
                .pdButton(small: true, tip: "Choose on GitHub what PullPing may read")
                .accessibilityLabel("\(installed?.isEmpty == true ? "Install" : "Repositories") for @\(login)")
        }
        .font(PDType.font(11.5)).fixedSize(horizontal: false, vertical: true)
        .task(id: windowState == .key) { if windowState == .key { await check() } }
    }

    private var missing: String? {
        guard let installed, installed.allSatisfy(\.suspended) else { return nil }
        return installed.isEmpty
            ? "Not installed on GitHub yet, so private repositories are missing. Install it on your account or organization; an organization owner may have to approve it."
            : "Suspended on GitHub for \(installed.map(\.owner).formatted(.list(type: .and))), so private repositories are missing. Unsuspend it there."
    }

    private func check() async {
        let token = token
        guard let token = await Task.detached(operation: { token() }).value, !token.isEmpty else { return }
        let found = try? await GitHubClient(transport: URLSessionTransport(), token: token).installations()
        if !Task.isCancelled { installed = found }
    }
}

/// PAT (first-class) or, when an OAuth client id is set, GitHub device flow. Add stays off until a token verifies.
struct AddAccountSheet: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    // Not private: pictures open the sheet at a step.
    @State var method = AuthKind.pat
    @State private var token = ""
    @State private var verifying = false
    @State var viewer: Viewer?
    @State var error: String?
    @State var deviceCode: DeviceCode?
    @State var readOnly = false
    /// With the client they came from: only that one can renew them.
    @State private var signedIn: (tokens: OAuthTokens, clientID: String)?
    @State private var flow: Task<Void, Never>?
    /// The token is the one from the sign-in, not a pasted one.
    private var isSignedIn: Bool { signedIn?.tokens.access == token }

    var body: some View {
        PDSetupSheet("Add Account") {
            if GitHubOAuth.isAvailable {
                PDGroup("Sign-in method") {
                    PDBlock {
                        // One under another: each way to sign in has a line of its own.
                        Picker("Sign-in method", selection: $method) {
                            Text("Personal Access Token").tag(AuthKind.pat)
                            Text("Sign in with GitHub").tag(AuthKind.oauth)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                    }
                }
            }
            // At their full height: a group would otherwise shrink and cut its text.
            Group {
                if method == .pat { tokenForm } else { deviceForm }
                result
            }
            .fixedSize(horizontal: false, vertical: true)
        } buttons: {
            Button("Cancel") { flow?.cancel(); dismiss() }.pdButton(tip: "Close without adding (Esc)").keyboardShortcut(.cancelAction)
            Button("Add") { add() }.pdButton(.filled, tip: "Add this account (↩)").keyboardShortcut(.defaultAction).disabled(viewer == nil)
        }
        .frame(width: 520)
        .onChange(of: token) { viewer = nil; error = nil }
    }

    private var tokenForm: some View {
        PDGroup {
            PDField("Token", text: $token, prompt: "Personal access token", secret: true, width: 300) {
                Button("Verify") { verify() }.pdButton(small: true, tip: "Ask GitHub whose token this is").disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || verifying)
            }
            // Whole, not folded: this is what to tick on GitHub.
            PDBlock {
                VStack(alignment: .leading, spacing: 6) {
                    Text("**Classic token:** scopes `repo` (private repositories) and `read:org` (team review requests). Public repositories only: `public_repo`. Organizations with SAML SSO: click \"Configure SSO\" on the token and authorize each organization.")
                    Text("**Fine-grained token:** Resource owner = your user or the organization (one token per organization); Repository access = All repositories (or select); Permissions: Pull requests: Read, Issues: Read, Discussions: Read (discussions), Commit statuses: Read, Checks: Read, Actions: Read (which run replaced a cancelled check; Metadata: Read is implied). Organizations may require admin approval; until approved the token sees only public data. CI status may be incomplete with fine-grained tokens (GitHub lists the Checks API as a gap); use a classic token when CI matters.")
                }
                .font(PDType.font(11.5)).foregroundStyle(Theme.look.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deviceForm: some View {
        PDGroup {
            PDPicker("Access", radio: true, selection: $readOnly) {
                Text("Read and Write").tag(false)
                Text("Read-Only").tag(true)
            }
            .disabled(verifying)
            .onChange(of: readOnly) {  // a code or token of the other app is no use
                flow?.cancel()
                if isSignedIn { token = "" }  // a pasted token stays, to be verified again
                (deviceCode, signedIn, viewer, error) = (nil, nil, nil, nil)
            }
            if !(isSignedIn && (verifying || viewer != nil)) { signInStep }  // else done: it would hide the next step
            PDBlock {
                Text(readOnly
                    ? "PullPing can read pull requests with their diffs, issues, discussions and checks, but not the rest of your code, and can't change anything. You choose the repositories by installing PullPing's GitHub App on your account or organization. Reviews and replies drafted by your agent can't be posted with this sign-in."
                    : "Organizations that restrict OAuth apps block this token until an owner approves PullPing. Use a personal access token if a repository stays invisible.").explaining()
            }
        }
    }

    private var signInStep: some View {
        PDBlock {
            if let code = deviceCode {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(code.userCode).font(.system(.largeTitle, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button("Copy Code and Open GitHub") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code.userCode, forType: .string)
                            NSWorkspace.shared.open(code.verificationURI)
                        }
                        .pdButton(.tinted, tip: "Paste the code on the page that opens")
                    }
                    if viewer == nil && error == nil {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Waiting for approval…") }
                    }
                }
            } else {
                Button("Sign in with GitHub") { startDeviceFlow() }.pdButton(.tinted, tip: "Get a code to approve on github.com").disabled(verifying)
            }
        }
    }

    @ViewBuilder private var result: some View {
        if verifying {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Verifying…") }
        } else if let error {
            PDProblem(error)
        } else if let viewer {
            PDGroup {
                PDBlock {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Avatar(url: viewer.avatarURL)
                            Text(verbatim: "Signed in as @\(viewer.login)").font(PDType.rowTitle)
                        }
                        if isSignedIn, signedIn?.clientID == GitHubOAuth.readOnlyClientID {
                            InstallNote(login: viewer.login) { [token] in token }
                        } else {
                            Text(viewer.scopes.map { "Scopes: \($0.isEmpty ? "none" : $0.joined(separator: ", "))" } ?? "Fine-grained or GitHub App token (GitHub lists no scopes)").explaining()
                        }
                        if viewer.status != .ok {
                            Label(viewer.status.word, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.needsYou)
                        }
                        if let existing = store.accounts.first(where: { $0.login.lowercased() == viewer.login.lowercased() }) {
                            Text("Already added as \(existing.label.isEmpty ? "@\(existing.login)" : existing.label); this adds a second token.").explaining()
                        }
                    }
                }
            }
        }
    }

    private func verify() {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        verifying = true
        error = nil
        Task {
            let result: Result<Viewer, Error>
            do { result = .success(try await GitHubClient(transport: URLSessionTransport(), token: token).me()) } catch { result = .failure(error) }
            verifying = false
            guard token == self.token.trimmingCharacters(in: .whitespacesAndNewlines) else { return }  // edited meanwhile: not the one verified
            switch result {
            case .success(let found): viewer = found
            case .failure(let failure):
                error = GitHubClient.status(for: failure).word
            }
        }
    }

    private func startDeviceFlow() {
        error = nil
        flow?.cancel()  // a second click
        let clientID = readOnly ? GitHubOAuth.readOnlyClientID : GitHubOAuth.clientID
        flow = Task {
            do {
                let code = try await DeviceFlow.start(clientID: clientID, transport: URLSessionTransport())
                try Task.checkCancellation()
                deviceCode = code
                let tokens = try await DeviceFlow.poll(code: code, clientID: clientID, transport: URLSessionTransport())
                try Task.checkCancellation()
                (signedIn, deviceCode) = ((tokens, clientID), nil)  // the code is used up
                token = tokens.access
                verify()
            } catch where error is CancellationError || Task.isCancelled {
            } catch let failure as DeviceFlowError {
                (error, deviceCode) = (failure.message, nil)  // the button to start again comes back
            } catch {
                (self.error, deviceCode) = (GitHubClient.status(for: error).word, nil)
            }
        }
    }

    private func add() {
        guard let viewer else { return }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // Kind and refresh token follow where the token came from (not the picker): only the signed-in access token is OAuth.
        let oauth = signedIn.flatMap { $0.tokens.access == token ? $0 : nil }
        store.addAccount(viewer, token: token, refreshToken: oauth?.tokens.refresh ?? "", kind: oauth == nil ? .pat : .oauth, clientID: oauth?.clientID)
        dismiss()
    }
}

/// Checkboxes in two columns, read left to right.
struct CheckGrid<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 6) { content }
    }
}

// MARK: Notifications

/// Settings › Pop-ups: a style per kind of notification, with Preview, and Restore Defaults.
struct PopupStyleTab: View {
    @Bindable var store: Store
    static let label = "Pop-ups"  // the tab, and the Guide's "Settings › Pop-ups"

    var body: some View {
        PDPane {
            PDGroup("Pop-up Style", caption: "Island is a card in PullPing's sky colours, always open; Hairline is the same card without them; Capsule is a one-line pill that opens when you point at it, and its pin keeps it open. Notifications with a Run button and PullPing's own messages open fully. A change applies to the next notification.") {
                PopupStyleRows(styles: $store.settings.alertStyles) {
                    NotificationPanels.shared.showPreview($0, style: store.settings.alertStyle(for: $0))
                }
            }
            PDGroup(caption: "Two or more notifications at once share one card, newest first, up to five; the rest wait in the window. Click a row to open it and see its buttons. Fixes, Run offers and PullPing's own messages start open. While you point at the card, new notifications wait.") {
                GroupRowsPicker(rows: $store.settings.groupRows) { NotificationPanels.shared.showDigestPreview() }
            }
            PDGroup {
                PDBlock {
                    HStack {
                        Spacer()
                        Button("Restore Defaults") {
                            store.settings.alertStyles = [:]
                            store.settings.groupRows = .clickToExpand
                        }
                        .pdButton(small: true, tip: "Every style and the group as PullPing came")
                        .disabled(store.settings.groupRows == .clickToExpand && PopupCase.allCases.allSatisfy { store.settings.alertStyle(for: $0) == $0.defaultStyle })
                    }
                }
            }
        }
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
            PDLine(c.label) {
                HStack(spacing: 8) {
                    Picker(c.label, selection: Binding(get: { styles[c] ?? c.defaultStyle }, set: { styles[c] = $0 })) {
                        ForEach(AlertStyle.perCase, id: \.self) { Text($0.name).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button("Preview") { preview?(c) }
                        .pdButton(small: true, tip: "Show an example \(c.label.lowercased()) notification in this style")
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
        PDLine("Updates in a group") {
            HStack(spacing: 8) {
                Picker("Updates in a group", selection: $rows) {
                    Text("Click to expand").tag(GroupRows.clickToExpand)
                    Text("Always expanded").tag(GroupRows.alwaysExpanded)
                }
                .labelsHidden()
                .fixedSize()
                Button("Preview") { preview?() }
                    .pdButton(small: true, tip: "Show an example group of notifications")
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

    var body: some View {
        // The groups' contents are disabled, not the groups: "More" beside a caption still opens it.
        let off = !store.settings.notificationsEnabled
        PDPane {
            PDGroup("General", caption: off ? "Notifications are off: no panels and no reminders. The menu bar count still updates." : "") {
                PDToggle("Show Notifications", isOn: $store.settings.notificationsEnabled)
                PDPicker("Auto-hide banners after", selection: $store.settings.autoHideSeconds) {
                    ForEach(AppSettings.autoHideOptions, id: \.self) { Text("\($0) seconds").tag($0) }
                }
                .disabled(off)
                PDToggle("Play Sound", isOn: $store.settings.playSound).disabled(off)
            }
            PDGroup("Notify Me When", caption: "A notification means something needs you, or is an Update: nobody waits for you, but you should know, such as someone else merging or closing your pull request or issue. Everything else is listed in Activity without a notification. A banner hides after a few seconds; an alert stays until you act on it.") {
                ForEach(NeedReason.notifyOrder, id: \.self) { reason in
                    PDPicker(reason.notifyLabel, selection: Binding(get: { store.settings.needStyle(reason) }, set: { store.settings.needStyles[reason] = $0 })) {
                        Text("Off").tag(NotificationStyle.off)
                        Text("Banner").tag(NotificationStyle.banner)
                        Text("Alert").tag(NotificationStyle.alert)
                    }
                }
                .disabled(off)
            }
            updates
            PDGroup("Waiting for My Reply", caption: "Lists an issue in your repositories that a bot opened and nobody answered, such as a bug report an app filed.") {
                PDToggle("Count issues opened by bots", isOn: $store.settings.countBotIssues)
                    .onChange(of: store.settings.countBotIssues) { store.applyBotIssues() }
            }
            PDGroup("Review Reminders", caption: "For reviews and re-reviews asked of you (team requests while their notification is on). Repeats until you review, the request is removed, or the pull request is merged or closed.") {
                PDPicker("Remind me every", selection: $store.settings.reminderMinutes) {
                    ForEach(AppSettings.reminderOptions, id: \.self) { Text($0 == 0 ? "Off" : "\($0) minutes").tag($0) }
                }
                .disabled(off)
            }
        }
    }

    /// Which events alert as Updates (`AppSettings.updateKinds`).
    private var updates: some View {
        let off = !store.settings.notificationsEnabled || store.settings.needStyle(.update) == .off
        return PDGroup("Updates", caption: (off ? "Off: turn notifications on and set Updates under Notify Me When to Banner or Alert to choose. " : "")
                       + "These events alert as Updates on your own pull requests, issues and discussions, and on everything in repositories set to Everything in Settings › Repositories, where a repository can also have a list of its own. New pull requests and New discussions are about every repository you watch. Comments and reviews on your own items come as New comments instead.") {
            PDBlock {
                CheckGrid {
                    ForEach(UpdateGroup.allCases, id: \.self) { group in
                        // Checkboxes: a group with only some of its kinds ticked shows the mixed mark, which a switch can't.
                        Toggle(group.title, sources: group.kinds.map(ticked), isOn: \.self).toggleStyle(.checkbox)
                    }
                }
            }
            .disabled(off)
        }
    }

    private func ticked(_ kind: EventKind) -> Binding<Bool> {
        Binding(get: { store.settings.updateKinds.contains(kind) },
                set: { if $0 { store.settings.updateKinds.insert(kind) } else { store.settings.updateKinds.remove(kind) } })
    }
}

// MARK: Phone

/// ntfy pushes (MeetAlert pattern): server and topic in settings, access token and fallback URL in the keychain.
struct PhoneTab: View {
    @Bindable var store: Store
    @State private var sending = false
    @State private var testResult: Bool?
    private static let kinds = EventKind.allCases.filter { $0 != .reviewReminder }
    private static let column: CGFloat = 64

    var body: some View {
        PDPane {
            PDGroup("ntfy", caption: "Subscribe to the same topic in the ntfy phone app. Keep the topic private: anyone who knows it can read it. The access token (for a protected server) and the fallback topic URL (used when the server can't be reached) are kept in your login keychain.") {
                PDField("Server", text: $store.settings.ntfyServer, width: 300)
                PDField("Topic", text: $store.settings.ntfyTopic, prompt: "Empty = phone notifications off", width: 300)
                PDField("Access token (optional)", text: $store.ntfyToken, secret: true, width: 300)
                PDField("Fallback topic URL (optional)", text: $store.ntfyFallbackURL, prompt: "https://ntfy.sh/…", secret: true, width: 300)
                PDBlock {
                    HStack(spacing: 8) {
                        Button("Send Test Notification") { test() }
                            .pdButton(small: true, tip: "Sends one message to the topic")
                            .disabled(store.settings.ntfyTopic.isEmpty || sending)
                        if sending {
                            ProgressView().controlSize(.small)
                        } else if let ok = testResult {
                            if ok { PDDone("Sent. Check your phone.") } else { PDProblem("Couldn't send. Check the server, topic and token, then try again.") }
                        }
                    }
                }
            }
            let off = !store.settings.notificationsEnabled || store.settings.ntfyTopic.isEmpty
            PDGroup("Send to Phone", caption: !store.settings.notificationsEnabled ? "Notifications are off in Settings > Notifications, so nothing is sent."
                    : store.settings.ntfyTopic.isEmpty ? "Add a topic to choose what goes to your phone."
                    : "Mine: pull requests, issues and discussions you opened. Others: ones you review, are assigned to, are mentioned in or comment on. Sent whatever the desktop style, except for your own actions and muted, snoozed or paused ones. Review reminders follow Review requested.") {
                Group {
                    PDLine("") {
                        HStack(spacing: 8) { ForEach(["Mine", "Others"], id: \.self) { Text($0).font(PDType.heading).frame(width: Self.column) } }
                    }
                    .accessibilityHidden(true)  // a header: each box says its own
                    ForEach(Self.kinds, id: \.self) { kind in
                        PDLine(kind.label) {
                            HStack(spacing: 8) {
                                checkbox(kind, mine: true)
                                checkbox(kind, mine: false)
                            }
                        }
                    }
                }
                .disabled(off)
            }
        }
    }

    private func checkbox(_ kind: EventKind, mine: Bool) -> some View {
        let kinds = mine ? \AppSettings.phoneMine : \AppSettings.phoneOthers
        return Toggle("\(kind.label), \(mine ? "mine" : "others")", isOn: Binding(
            get: { store.settings[keyPath: kinds].contains(kind) },
            set: { if $0 { store.settings[keyPath: kinds].insert(kind) } else { store.settings[keyPath: kinds].remove(kind) } }))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .frame(width: Self.column)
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
    @Bindable var store: Store
    @AppStorage(DefaultsKey.showMenuBarIcon) private var showIcon = true

    var body: some View {
        PDPane {
            PDGroup(caption: "Icon missing? Check System Settings > Menu Bar. Opening PullPing again from Applications shows the window.") {
                PDToggle("Show in the Menu Bar", isOn: $showIcon)
                    .onChange(of: showIcon) { StatusItem.shared.setVisible(showIcon) }
                PDPicker("Menu bar count", radio: true, selection: $store.settings.badgeMode) {
                    Text("Pull requests that need me").tag(BadgeMode.needsMe)
                    Text("All unread").tag(BadgeMode.allUnread)
                    Text("Off").tag(BadgeMode.off)
                }
                PDToggle("Show a dot for new activity", caption: store.settings.badgeMode == .allUnread ? "The count already shows unread" : "", isOn: $store.settings.menuBarDot)
                    .disabled(store.settings.badgeMode == .allUnread)
            }
            if store.settings.badgeMode == .needsMe {
                PDGroup("Count in the Menu Bar", caption: "Each pull request or issue counts once. Muted, dismissed, merged and closed ones never count. A dot marks new activity you have not opened yet. Reminders you set always count.") {
                    ForEach(NeedReason.countOrder, id: \.self) { reason in  // the order of Settings > Notifications
                        PDToggle(reason.settingsLabel, isOn: Binding(
                            get: { store.settings.badgeReasons.contains(reason) },
                            set: { on in
                                if on { store.settings.badgeReasons.insert(reason) } else { store.settings.badgeReasons.remove(reason) }
                            }))
                    }
                }
            }
        }
    }
}

// MARK: Shortcuts

/// Every shortcut, read-only (KBD-1). Menu shortcuts are changed in System Settings (App Shortcuts), so no recorder here;
/// single keys only switch off.
struct ShortcutsTab: View {
    @Bindable var store: Store

    /// Command, menu shortcut, single key: mirrors `AppCommands`' Pull Request menu and `prKeys`.
    private static let pullRequest = [("Open in Browser", "⇧⌘O", "O or ↩"), ("Mark as Read / Unread", "⇧⌘U", "U"), ("Dismiss / Bring Back", "⇧⌘D", "D"), ("Mark All as Read", "⌥⇧⌘U", ""),
                                      ("Mute / Unmute", "⌃⌘M", "M"), ("Remind Me ▸ Custom…", "⌃⌘R", "R"),
                                      ("Stop Tracking", "⌘⌫", "")]
    private static let app = [("Refresh Now", "⌘R"), ("Open Window", "⌘1"), ("Settings", "⌘,"), ("Select All", "⌘A"),
                              ("Open in Main Window (panel)", "⌘↩")]

    var body: some View {
        PDPane {
            PDGroup(caption: "While a pull request list has keyboard focus, in the window and the menu-bar panel: the keys in the Key column, without ⌘.") {
                PDToggle("Single-key shortcuts", isOn: $store.settings.singleKeyShortcuts)
            }
            PDGroup("Pull Request") {
                PDLine("") { columns("Menu", "Key", keyStyle: AnyShapeStyle(Theme.look.secondaryInk)).font(PDType.heading).foregroundStyle(Theme.look.secondaryInk) }
                    .accessibilityHidden(true)  // a header: each row below reads its own shortcuts
                ForEach(Self.pullRequest, id: \.0) { command, menu, key in
                    let keys = store.settings.singleKeyShortcuts
                    PDLine(command) {
                        columns(menu, key, keyStyle: keys ? AnyShapeStyle(Theme.look.ink) : AnyShapeStyle(.tertiary))
                    }
                    // Says which is which ("menu ⌃⌘M, key M"); no key while single keys are off.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(command)
                    .accessibilityValue([menu.isEmpty ? nil : "menu \(menu)", keys && !key.isEmpty ? "key \(key)" : nil]
                        .compactMap { $0 }.joined(separator: ", "))
                }
            }
            PDGroup("App") {
                ForEach(Self.app, id: \.0) { command, menu in
                    PDLine(command) { columns(menu, "") }.accessibilityElement(children: .combine)
                }
            }
            PDGroup(caption: "To change a menu shortcut, add PullPing under Keyboard Shortcuts › App Shortcuts and type the menu title exactly, for example Mark as Read. Single keys cannot be changed.") {
                PDBlock {
                    Button("Open Keyboard Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                    .pdButton(small: true, tip: "In System Settings")
                }
            }
        }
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

// MARK: General

struct GeneralTab: View {
    @Bindable var store: Store
    @State private var usageData = UsageData.enabled

    var body: some View {
        PDPane {
            PDGroup {
                PDPicker("Check GitHub every", selection: $store.settings.pollIntervalMinutes) {
                    ForEach(AppSettings.pollIntervalOptions, id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                }
                LaunchAtLoginToggle()
            }
            PDGroup("Inbox", caption: "Unified lists all accounts together, then each account. Per account lists each account on its own. Selecting a pull request in the window marks it read; with Never, use Mark as Read (⇧⌘U).") {
                PDPicker("Layout", radio: true, selection: $store.settings.inboxLayout) {
                    Text("Unified").tag(InboxLayout.unified)
                    Text("Per account").tag(InboxLayout.perAccount)
                }
                PDPicker("Mark as read when selected", selection: $store.settings.markReadSeconds) {
                    ForEach(AppSettings.markReadOptions, id: \.self) { seconds in
                        Text(seconds < 0 ? "Never" : seconds == 0 ? "Immediately" : seconds == 1 ? "After 1 second" : "After \(seconds) seconds").tag(seconds)
                    }
                }
            }
            PDGroup("Tracking", caption: "Activity, in the window's sidebar, lists every event and run, at most 5000.") {
                PDPicker("Keep merged and closed pull requests for", selection: $store.settings.retentionDays) {
                    ForEach(AppSettings.retentionOptions, id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
                }
                PDPicker("Keep activity for", selection: $store.settings.activityDays) {
                    ForEach(AppSettings.activityOptions, id: \.self) { Text("\($0) days").tag($0) }
                }
                .onChange(of: store.settings.activityDays) { store.compactActivity() }
                // Last row of the section (SET-9); Edit > Undo reverses it (UND-4).
                PDBlock {
                    Button("Reset Ignored Pull Requests (\(store.ignoredCount))", role: .destructive) { store.resetIgnored() }
                        .pdButton(small: true, tip: "Track them again. Edit > Undo reverses it")
                        .disabled(store.ignoredCount == 0)
                }
            }
            if !UsageData.endpoint().isEmpty {  // builds without a relay send nothing, so no switch either
                PDGroup("Usage Data", caption: "Once a day: app version, macOS version, how the app was installed, its update settings, which features are on and counts such as pop-ups shown, launches and Settings opened, with a random ID that isn't tied to you or your Mac. Never repository names, titles, account names, tokens or ntfy topics. Turning this off deletes the ID.") {
                    PDToggle("Share anonymous usage data", isOn: $usageData)
                        .onChange(of: usageData) { _, on in UsageData.enabled = on }
                }
            }
            PDGroup("Guide") {
                PDBlock {
                    Button("PullPing Guide") { GuideWindow.showTour() }
                        .pdButton(small: true, tip: "A short tour of the panel, accounts, notifications, the window, reminders and agents")
                }
            }
            PDGroup("About") {
                PDBlock {
                    HStack(spacing: 8) {
                        Button("About PullPing…") { AboutWindow.show() }.pdButton(small: true, tip: "Version, who made it, and where to report an issue")
                        Button("Check for Updates…") { Updates.check() }.pdButton(small: true, tip: "Look for a newer version")
                        Button("Welcome Guide…") { WelcomeWindow.show() }.pdButton(small: true, tip: "The window from the first launch")
                        Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(AboutInfo.kofi) }.pdButton(small: true, tip: "Open ko-fi.com in the browser")
                    }
                }
            }
        }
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

/// Handle with Agent, agent hooks (added by `pullping hook add`) and linked sessions, all in automations.json.
struct AutomationsTab: View {
    @Bindable var store: Store
    /// Edit… beside Handle with Agent opens it on the Rules page.
    var editing = SettingsWindow.shared.editing
    @AppStorage(DefaultsKey.settingsTab) private var page = "Automations"
    @State private var newOverride = ""
    @State private var editingTarget: LaunchTarget?
    @State private var removingTarget: LaunchTarget?
    @State private var showsPrompts = false
    @State private var editingScenario: Scenario?
    @State private var editingNote: PromptNote?
    @State private var copied = false

    /// Homebrew links `pullping` itself; from source the user makes the link.
    private var installLine: String {
        let path = Bundle.main.executablePath ?? "/Applications/PullPing.app/Contents/MacOS/PullPing"
        return "ln -s \(path.contains(" ") ? LaunchPlanner.shellQuote(path) : path) /usr/local/bin/pullping"
    }

    var body: some View {
        let on = store.automationsEnabled
        PDPane {
            PDGroup("Automations", caption: "An automation starts an agent in a terminal when a matching pull request event arrives. Ask puts a Run button on the notification and in the pull request's menu; Run automatically starts it at once.\n\n" + FocusPicker.footer) {
                PDBlock {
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
                        .pdButton(small: true, tip: "Copies the text of `pullping setup prompt`")
                        .fixedSize()
                    }
                }
                PDToggle("Run Automations", isOn: Binding(get: { store.automationsEnabled }, set: { store.setAutomationsEnabled($0) }))
                PDPicker("Automatic runs", selection: Binding(get: { store.automationFile.autoFocus }, set: { f in store.mutateAutomationFile { $0.autoFocus = f } })) {
                    ForEach(OpenFocus.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!on)
                LiveConnectionRow(live: store.automationStore.runsDirectory != nil)
            }
            limits
            PDGroup("Handle with Agent", caption: "Adds Handle with Agent to the menu-bar panel's cards, the notifications you pick in Edit… and the pull request's menu. With a linked session (`pullping session set`, or one PullPing started) it becomes Resume Session and New Session. It opens with the default under Open With; the menu and the notification's chevron offer the others.\n\nLook for earlier sessions: with nothing linked, PullPing searches your Claude Code and Codex transcripts (`~/.claude/projects`, `~/.codex/sessions`) for one that worked on the item: it was asked to, ran a command on it, or was on its branch. One that only mentions it is a second choice, by name. Nothing leaves your Mac.") {
                Group {
                    PDLine("Handle with Agent", caption: "\(AutomationCLI.agentWord(store.handler)) in \(store.automationFile.defaultTarget.name) · \(store.handler.workingDirectory)" + (store.handler.source == "cli" ? " · CLI" : ""), strong: true) {
                        HStack(spacing: 8) {
                            Button("Edit…") {
                                editing.selected = Automation.handlerID
                                page = RulesTab.label
                            }
                            .pdButton(small: true, tip: "Its events, agent, folder and prompt, on the Rules page").accessibilityLabel("Edit Handle with Agent")
                            Toggle("Handle with Agent", isOn: Binding(get: { store.handler.enabled }, set: { editing.setEnabled(Automation.handlerID, $0, in: store) }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }
                    }
                    .help(store.handler.source == "cli" ? "Written from the command line" + (store.handler.by.isEmpty ? "" : " by \(store.handler.by)") : "")
                    PDToggle("Look for earlier sessions", isOn: Binding(get: { store.automationFile.findSessions }, set: { store.setFindSessions($0) }))
                }
                .disabled(!on)
            }
            // By use: what you turn on and edit first, then where runs open and what they say, then folders and status lists.
            openWith
            backgroundRuns
            prompts
            PDGroup("Repository Folders", caption: "{repo_dir}, the default working directory, is the clone whose git remote matches the pull request's owner/repo, searched 3 levels deep in these folders. Not cloned: the fallback folder. Somewhere else: add an override below.") {
                let folders = store.automationFile.repoFolders
                Group {
                    if folders.roots.isEmpty { PDNothing("No folders.") }
                    ForEach(folders.roots, id: \.self) { root in
                        PDLine(root) {
                            Button("Remove", role: .destructive) { store.mutateRepoFolders { $0.roots.removeAll { $0 == root } } }
                                .pdButton(small: true, tip: "Stop looking for clones here; the folder stays").accessibilityLabel(Text(verbatim: "Remove \(root)"))
                        }
                    }
                    PDLine("Fallback folder") {
                        HStack(spacing: 8) {
                            Text(verbatim: folders.fallback).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.look.secondaryInk)
                            Button("Choose…") { if let dir = Self.chooseFolder() { store.mutateRepoFolders { $0.fallback = dir } } }
                                .pdButton(small: true, tip: "Pick another folder")
                        }
                    }
                }
                .disabled(!on)
            } trailing: {
                Button("Add Folder…") {
                    func expanded(_ path: String) -> String { (path as NSString).expandingTildeInPath }
                    if let dir = Self.chooseFolder() {
                        store.mutateRepoFolders { f in if !f.roots.contains(where: { expanded($0) == expanded(dir) }) { f.roots.append(dir) } }
                    }
                }
                .pdButton(small: true, tip: "Look for clones in one more folder").disabled(!on)
            }
            PDGroup("Repository Overrides", caption: "A folder for one repository, used instead of the lookup above (`pullping automations repos`).") {
                let overrides = store.automationFile.repoFolders.overrides.sorted { $0.key < $1.key }
                Group {
                    ForEach(overrides, id: \.key) { repo, dir in
                        PDLine("\(repo) → \(dir)") {
                            Button("Remove", role: .destructive) { store.mutateRepoFolders { $0.overrides[repo] = nil } }
                                .pdButton(small: true, tip: "Use the lookup again").accessibilityLabel(Text(verbatim: "Remove the folder for \(repo)"))
                        }
                    }
                    PDField("Repository", text: $newOverride, prompt: "owner/repo") {
                        Button("Choose Folder…") {
                            let repo = newOverride.trimmingCharacters(in: .whitespaces).lowercased()
                            if let dir = Self.chooseFolder() {
                                store.mutateRepoFolders { $0.overrides[repo] = dir }
                                newOverride = ""
                            }
                        }
                        .pdButton(small: true, tip: "Pick the folder for this repository")
                        .disabled(!LaunchPlanner.isValidRepo(newOverride.trimmingCharacters(in: .whitespaces)))
                    }
                }
                .disabled(!on)
            }
            PDGroup("Agent Hooks") {
                Group {
                    if store.hooks.isEmpty { PDNothing("No hooks. Agents add them from the command line.") }
                    ForEach(store.hooks) { hook in
                        PDLine(Self.line(hook)) {
                            HStack(spacing: 8) {
                                if hook.mode == .auto {
                                    FocusPicker(title: "When it runs automatically", focus: Binding(get: { hook.focus }, set: { f in
                                        store.mutateAutomationFile { file in if let i = file.automations.firstIndex(where: { $0.id == hook.id }) { file.automations[i].focus = f } }
                                    }), fallback: store.automationFile.autoFocus, compact: true)
                                }
                                Button("Remove", role: .destructive) { store.removeAutomation(hook.id) }.pdButton(small: true, tip: "Delete this hook")
                            }
                        }
                    }
                    PDBlock {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(verbatim: installLine).font(PDType.code).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Spacer(minLength: 4)
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(installLine, forType: .string)
                                }
                                .pdButton(small: true, tip: "Copy this line for Terminal")
                            }
                            PDCaption("Puts `pullping` on your PATH when PullPing isn't installed with Homebrew. Then see `pullping --help`.")
                        }
                    }
                }
                .disabled(!on)
            }
            PDGroup("Linked Sessions", caption: "Each session's menu: whether an automatic run that resumes it shows it; Default follows the rule. A link is dropped an hour after a tracked pull request is merged or closed, and 30 days after it was set. Clean up also drops, once a day, links of pull requests PullPing no longer tracks, looked up on GitHub; one it can't look up stays (`pullping session prune`).") {
                Group {
                    PDToggle("Clean up session links of finished pull requests", isOn: $store.settings.sessionCleanup)
                    PDPicker("After", selection: $store.settings.sessionCleanupDays) {
                        ForEach(AppSettings.sessionCleanupOptions, id: \.self) { Text("\($0) days").tag($0) }
                    }
                    .disabled(!store.settings.sessionCleanup)
                    if store.links.isEmpty { PDBlock { Text("No linked sessions. Agents link themselves with `pullping session set`.").foregroundStyle(Theme.look.secondaryInk) } }
                    ForEach(store.links, id: \.pr) { link in  // one session may link several pull requests
                        PDLine(Self.line(link, now: store.now, pr: true)) {
                            HStack(spacing: 8) {
                                FocusPicker(title: "When an automatic run resumes it", focus: Binding(get: { link.focus }, set: { f in
                                    store.mutateAutomationFile { file in
                                        if let i = file.sessions.firstIndex(where: { $0.pr.matches(link.pr) }) { file.sessions[i].focus = f }
                                    }
                                }), fallback: nil, compact: true)
                                Button("Remove", role: .destructive) { store.removeLink(link) }.pdButton(small: true, tip: "Drop the link; the session stays")
                            }
                        }
                        .help(link.by.isEmpty ? "" : "Linked by \(link.by)")
                    }
                }
                .disabled(!on)
            }
            PDGroup("Recent Runs") {
                let runs = Array(store.automationFile.runs.suffix(10).reversed())
                Group {
                    if runs.isEmpty { PDNothing("No runs yet.") }
                    ForEach(runs, id: \.self) { run in
                        PDBlock {
                            Label {
                                Text(verbatim: "\(run.at.formatted(date: .numeric, time: .shortened)) · \(run.label) · \(run.ok ? "OK" : run.detail)")
                                    .lineLimit(2).help(run.detail)
                            } icon: {
                                Image(systemName: run.ok ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(run.ok ? Theme.good : Theme.bad)
                            }
                        }
                    }
                }
                .disabled(!on)
            }
        }
        .goesToLimits(editing)
        .sheet(item: $editingTarget) { TargetEditorSheet(store: store, target: $0).frame(width: 460) }
        .sheet(item: $editingScenario) { ScenarioPromptSheet(store: store, scenario: $0).frame(width: 560, height: 600) }
        .sheet(item: $editingNote) { ScenarioPromptSheet(store: store, note: $0).frame(width: 560, height: 600) }
        .alert(removingTarget.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removingTarget != nil }, set: { if !$0 { removingTarget = nil } }), presenting: removingTarget) { t in
            Button("Remove", role: .destructive) { store.mutateAutomationFile { $0.removeTarget(t.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { t in
            let users = Self.users(t, in: store)
            Text("\(users) \(users == 1 ? "rule uses" : "rules use") it and will use the default.")
        }
    }

    /// Settings → Automations → Open With: where agent sessions open; the first is the default.
    private var openWith: some View {
        let targets = store.automationFile.targets, on = store.automationsEnabled
        return PDGroup("Open With", caption: "Notification buttons use the first one. Drag to reorder, or right-click a row. Terminal, iTerm2 and Ghostty always open a new window.") {
            List {  // a system list: it brings the drag
                ForEach(Array(targets.enumerated()), id: \.element.id) { i, t in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: t.name).font(PDType.rowTitle).lineLimit(1)
                            Text(verbatim: t.summary + (t.source == "cli" ? " · CLI" : "")).font(PDType.font(11.5)).foregroundStyle(Theme.look.secondaryInk).lineLimit(1)
                                .help(t.source == "cli" ? "Written from the command line" + (t.by.isEmpty ? "" : " by \(t.by)") : "")
                        }
                        Spacer(minLength: 8)
                        if i == 0 { Text("Default").font(PDType.font(11.5)).foregroundStyle(Theme.look.secondaryInk) }
                        Button("Edit…") { editingTarget = t }.pdButton(small: true, tip: "Change its name or app").accessibilityLabel(Text(verbatim: "Edit \(t.name)"))
                        Button("Remove", role: .destructive) { if Self.users(t, in: store) > 0 { removingTarget = t } else { store.mutateAutomationFile { $0.removeTarget(t.id) } } }
                            .pdButton(small: true, tip: "Take it off this list").accessibilityLabel(Text(verbatim: "Remove \(t.name)"))
                            .disabled(targets.count == 1)
                    }
                    .foregroundStyle(Theme.look.ink)
                    .pdItem(selected: false, rowHeight: 44)
                    .contextMenu {  // the keyboard and VoiceOver way to reorder (A11Y-8)
                        Button("Move Up") { store.mutateAutomationFile { $0.targets.swapAt(i, i - 1) } }.disabled(i == 0)
                        Button("Move Down") { store.mutateAutomationFile { $0.targets.swapAt(i, i + 1) } }.disabled(i == targets.count - 1)
                        Button("Make Default") { store.mutateAutomationFile { $0.makeDefault(t.id) } }.disabled(i == 0)
                    }
                }
                .onMove { from, to in store.mutateAutomationFile { $0.targets.move(fromOffsets: from, toOffset: to) } }
            }
            .pdItems(count: targets.count, rowHeight: 44, least: 1, most: LaunchTarget.maxCount)
            .disabled(!on)
        } trailing: {
            Button("Add…") {
                let file = store.automationFile
                editingTarget = file.newTarget(Launcher.allCases.first { $0.isInstalled && !file.targets.map(\.launcher).contains($0) } ?? .terminal)
            }
            .pdButton(small: true, tip: "One more app for agent sessions")
            .disabled(!on || targets.count >= LaunchTarget.maxCount)
        }
    }

    /// Settings → Automations → Prompts: each scenario's task text, built-in or the user's.
    private var prompts: some View {
        PDGroup("Prompts", caption: "`{task}` in the Handle with Agent prompt (and in a rule's) becomes the task of the run's scenario: what the pull request needs from you. The built-in tasks explain and propose, then wait for your OK. The resume note fills `{resume_note}` when an earlier session gets the event, the take-over note when a new session replaces one that could not be reached, and the session life note fills `{session_life_note}`.") {
            // Collapsed: nine rows most people never change (the summary says whether any is custom).
            let custom = Scenario.allCases.filter { store.automationFile.task($0) != $0.builtIn }.count
                + AutomationFile.promptNotes.filter { store.automationFile.note($0) != $0.builtIn }.count
            Group {
                PDLine("Scenario prompts") {
                    HStack(spacing: 8) {
                        Text(custom == 0 ? "All built-in" : "\(custom) custom").foregroundStyle(Theme.look.secondaryInk)
                        Button(showsPrompts ? "Hide" : "Show") { showsPrompts.toggle() }
                            .pdButton(small: true, tip: showsPrompts ? "Fold the list" : "List them, to read or change one").accessibilityLabel(showsPrompts ? "Hide scenario prompts" : "Show scenario prompts")
                    }
                }
                if showsPrompts {
                    ForEach(Scenario.allCases, id: \.self) { s in promptLine(s.label, custom: store.automationFile.task(s) != s.builtIn) { editingScenario = s } }
                    ForEach(AutomationFile.promptNotes) { n in promptLine(n.label, custom: store.automationFile.note(n) != n.builtIn) { editingNote = n } }
                }
            }
            .disabled(!store.automationsEnabled)
        }
    }

    private func promptLine(_ label: String, custom: Bool, edit: @escaping () -> Void) -> some View {
        PDLine(label) {
            HStack(spacing: 8) {
                Text(custom ? "Custom" : "Built-in").font(PDType.font(11.5)).foregroundStyle(Theme.look.secondaryInk)
                Button("Edit…", action: edit).pdButton(small: true, tip: "Read or change this text").accessibilityLabel(Text(verbatim: "Edit \(label)"))
            }
        }
        .padding(.leading, 14)
    }

    /// Settings → Automations → Limits: the defaults, and what all rules share.
    private var limits: some View {
        PDGroup("Limits", caption: "The defaults for every rule. A rule can have its own numbers (Rules › Limits), and a hook runs once unless it says otherwise. The time between runs and failed starts are for automatic runs.") {
            Group {
                ForEach([Limit.maxRunsPerPR, .minutesBetweenRuns, .failedStarts, .hoursWaiting], id: \.self) { DefaultLimitRow(store: store, limit: $0) }
                PDLine("Runs started per check", caption: "The rest start at the next checks") {
                    NumberField("Runs started per check", value: $store.settings.autoRunsPerPoll, in: AppSettings.autoRunsPerPollRange, unit: "")
                }
                ForEach([Limit.firstReviewMinutes, .catchUpMinutes, .stackQuietMinutes, .stackMaxMinutes, .hookDays], id: \.self) { DefaultLimitRow(store: store, limit: $0) }
            }
            .disabled(!store.automationsEnabled)
        }
    }

    /// Settings → Automations → Background Runs: off by default; its limits.
    private var backgroundRuns: some View {
        PDGroup("Background Runs", caption: "Claude Code runs without a terminal and can only read the repository folder and the pull request's diff and discussion; the result is a draft, and PullPing posts nothing until you click Post. Start one from a pull request's Handle with Agent menu or from a rule. Codex can't run in the background yet.") {
            let on = store.automationFile.background.enabled
            Group {
                PDToggle("Background Runs", isOn: Binding(get: { store.automationFile.background.enabled },
                                                          set: { on in store.mutateAutomationFile { $0.background.enabled = on } }))
                Group {
                    PDLine("Background runs a day", caption: "Rules and clicks together") {
                        NumberField("Background runs a day", value: Binding(get: { store.automationFile.background.dailyCap }, set: { cap in store.mutateAutomationFile { $0.background.dailyCap = cap } }),
                                    in: BackgroundSettings.dailyCapRange, unit: "")
                    }
                    ForEach([Limit.backgroundMinutes, .backgroundAtOnce, .backgroundWaiting, .backgroundStartMinutes], id: \.self) { DefaultLimitRow(store: store, limit: $0) }
                }
                .disabled(!on)
            }
            .disabled(!store.automationsEnabled)
        }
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
        let options = Group {
            Text(verbatim: fallback.map { "Default (\($0.title))" } ?? "Default (the rule's)").tag(OpenFocus?.none)
            ForEach(OpenFocus.allCases, id: \.self) { Text($0.title).tag(OpenFocus?.some($0)) }
        }
        if compact { Picker(title, selection: $focus) { options }.labelsHidden().fixedSize().help(title) } else { PDPicker(title, selection: $focus) { options } }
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
        PDSetupSheet(isNew ? "Add to Open With" : "Edit Open With") {
            PDGroup(caption: target.launcher == .custom
                    ? "The launch line for any other terminal. Placeholders, inserted already quoted: {script} {cwd} {title} {prompt_file} {agent_command}."
                    : "Opens a new window for every run.") {
                PDField("Name", text: $target.name, prompt: target.launcher.title)
                PDPicker("Open in", selection: $target.launcher) {
                    // Installed apps and Custom; a saved app that's gone stays listed so the picker shows it.
                    ForEach(Launcher.allCases.filter { $0.isInstalled || $0 == target.launcher }, id: \.self) { launcher in
                        Text(verbatim: launcher.isInstalled ? launcher.title : "\(launcher.title) (not installed)").tag(launcher)
                    }
                }
                if target.launcher == .custom {
                    PDField("Custom command", text: $target.customCommand, prompt: "open -a iTerm {script}")
                }
            }
        } buttons: {
            Button("Cancel") { dismiss() }.pdButton(tip: "Close without changes (Esc)").keyboardShortcut(.cancelAction)
            Button(isNew ? "Add" : "Save") { save() }.pdButton(.filled, tip: isNew ? "Add it to Open With (↩)" : "Save this app (↩)").keyboardShortcut(.defaultAction).disabled(!valid)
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
        PDSetupSheet(title, text: "Placeholders as in the prompt, for example {pr_url} {head_sha} {event_url} (the comment or review) {reviewed_sha} (the commit of your last review). At most \(Scenario.maxTaskLength) characters\(text.count > Scenario.maxTaskLength ? " (now \(text.count))" : "").", scrolls: true) {
            TextEditor(text: $text).fontDesign(.monospaced).pdField(height: 150).accessibilityLabel(title)
            // The take-over note goes first when nothing places it.
            PDGroup("Preview", caption: note?.key != AutomationFile.takeOverKey && !store.handler.prompt.contains(placeholder)
                    ? "The Handle with Agent prompt has no `\(placeholder)`, so it doesn't use this text yet." : "") {
                PDBlock { Text(verbatim: preview).font(PDType.code).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }
        } leading: {
            Button("Reset to Built-in") { text = builtIn }.pdButton(tip: "PullPing's own text").disabled(text == builtIn)
        } buttons: {
            Button("Cancel") { dismiss() }.pdButton(tip: "Close without changes (Esc)").keyboardShortcut(.cancelAction)
            Button("Save") {
                store.mutateAutomationFile { $0.scenarioPrompts[scenario?.rawValue ?? note?.key ?? ""] = text == builtIn ? nil : text }
                dismiss()
            }
            .pdButton(.filled, tip: "Save this text (↩)").keyboardShortcut(.defaultAction).disabled(blank || text.count > Scenario.maxTaskLength)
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
        PDLine("Live connection (Claude Code plugin)", caption: state) {
            HStack(spacing: 8) {
                if installing { ProgressView().controlSize(.small).accessibilityLabel("Installing the plugin") }
                Button(loaded ? "Update" : "Install", action: install)
                    .pdButton(small: true, tip: loaded ? "Update the Claude Code plugin" : "Install the Claude Code plugin")
                    .disabled(installing || folder == nil)
                    .accessibilityLabel(loaded ? "Update the Claude Code plugin" : "Install the Claude Code plugin")
            }
        }
        .textSelection(.enabled)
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
