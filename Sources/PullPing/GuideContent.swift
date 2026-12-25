import AppKit
import PullPingCore
import SwiftUI

/// The app's side of the guide kit (GuideState.swift + GuideWindow.swift are vendored and identical everywhere): the
/// adapter, the pages and their pictures. A change users can see updates this file in the same change: a `news` page
/// stamped NEXT (or, for a feature that has one, an updated stamp of NEXT plus a changed line), every `tour` page
/// that describes it, and the CHANGELOG.
@MainActor
enum GuideApp {
    static let name = "PullPing"
    /// The app's site page, else its GitHub releases.
    static let releaseNotes = URL(string: "https://apps.roypadina.synology.me/apps/pullping/")!
    /// Marketing version (CFBundleShortVersionString).
    static var version: String { AppVersion.current }
    /// Other windows the guide waits for: Welcome, the Ko-fi card, the menu-bar panel, a sheet (Remind Me, Add Account…).
    /// Notification panels don't count: an alert stays until you act on it and would hold the guide back.
    static var isBusy: Bool {
        WelcomeWindow.isShowing || SupportPrompt.shared.showing || SupportPrompt.shared.feedbackShowing || StatusItem.shared.popoverShown
            || NSApp.windows.contains { $0.attachedSheet != nil }
    }
    /// Like every other PullPing window: Dock icon while open, brought to the front.
    static func present(_ window: NSWindow) {
        AccessoryWindows.shared.show(window)
    }

    /// A release with Added/Changed entries that deliberately gets no What's New page: set to that version.
    static let reviewedFor = "0.14.1"

    static let tour: [GuidePage] = [
        GuidePage(tour: "menu-bar", introduced: "0.8.0",
                  title: "PullPing lives in the menu bar",
                  text: "Click its icon to see what needs you: reviews to do and your pull requests to fix or merge. The number counts them. Right-click the icon for its menu, where PullPing Guide opens this guide again.",
                  picture: "The menu bar icon with 3 waiting, and its panel with a review request and a pull request to fix.", art: .menuBar),
        GuidePage(tour: "accounts", introduced: "0.8.0",
                  title: "Add your GitHub accounts",
                  text: "In Settings › Accounts, click Add Account… and choose Sign in with GitHub or Personal Access Token. Add a work account too and give each one a label. Tokens are stored in your login keychain.",
                  picture: "Settings, Accounts: a personal and a work account, both connected, and the Add Account button.", art: .accounts),
        GuidePage(tour: "needs-me", introduced: "0.8.0",
                  title: "Needs Me shows whose turn it is",
                  text: "Needs Me lists what waits on you: reviews asked of you, your pull requests to fix or merge, mentions and assignments. Each row's chip says why it is there, and a dot marks what you haven't opened yet.",
                  picture: "Needs Me: a review request, a pull request with changes requested and one ready to merge.", art: .needsMe),
        GuidePage(tour: "notifications", introduced: "0.8.0", updated: "0.13.2", changed: "Each pop-up ends with a Next line: what the pull request needs from you.",
                  title: "A notification means it needs you",
                  text: "A panel appears at the top right when something needs you, and its Next line says what to do. Settings › Notifications sets Off, Banner or Alert for each reason. Merges, passing CI and the rest go to Activity.",
                  picture: "A notification panel: a review request.", art: .notifications),
        GuidePage(tour: "pop-up-style", introduced: "0.9.0", updated: "0.11.0", changed: "Every case is an Island now, with the repository, branch and what was said.",
                  title: "Choose how notifications look",
                  text: "Every notification is an Island: a dark card with the repository, branch and what was said. Point at it for a detail card; two or more at once share one card. Pick Hairline or Capsule per case in Settings › Pop-ups.",
                  picture: "The default styles, each with the cases it covers, next to Settings › Pop-ups with a style and a Preview button per case and Updates in a group set to Click to expand.", art: .popupLadder),
        GuidePage(tour: "window", introduced: "0.8.0",
                  title: "Every list in one window",
                  text: "Open Window at the bottom of the panel shows Needs Me, My Pull Requests, Reviews, Issues, Watching and Closed, for all accounts and for each one. Activity lists everything PullPing saw and did.",
                  picture: "The Pull Requests window: the sidebar's lists and two pull requests in Needs Me.", art: .window),
        GuidePage(tour: "remind-me", introduced: "0.8.0",
                  title: "Put a pull request off until later",
                  text: "Right-click a row and choose Remind Me: at that time it is new and in Needs Me again, with a notification. Snooze Notifications and Mute keep it quiet instead.",
                  picture: "A pull request's menu with Remind Me open: In 1 Hour, In 3 Hours, Tomorrow at 9:00 and Next Week at 9:00.", art: .remindMe),
        GuidePage(tour: "agents", introduced: "0.8.0",
                  title: "Hand a pull request to your agent",
                  text: "Turn on Handle with Agent in Settings › Automations, and it appears on the notifications you pick and in the pull request's menu. A click starts Claude Code or Codex in a terminal, with the pull request in the prompt.",
                  picture: "The Handle with Agent switch, and a notification with a Handle with Agent button.", art: .agents)
    ]

    /// What's New pages, one per feature worth showing after an update. The adoption release starts with the
    /// standard page that points existing users at the tour.
    static let news: [GuidePage] = [
        GuidePage(news: "guide", introduced: "0.8.0",
                  title: "New: the PullPing Guide",
                  text: "A short guide walks through the panel, accounts, notifications, the window, reminders and agents. Open it any time from PullPing Guide in the icon's menu, the Help menu, About or Settings › General.",
                  picture: "The first page of the PullPing Guide: the menu bar icon and its panel.", art: .menuBar, guide: "menu-bar"),
        GuidePage(news: "pop-up-styles", introduced: "0.9.0",
                  title: "New pop-up styles",
                  text: "Notifications come in three styles: Hairline is a full card, Capsule a one-line pill and Island a dark card. Point at a Capsule to open it, or pin it open. Two or more at once share one card, newest first.",
                  picture: "A review request as a Hairline card, a mention as a Capsule and a new comment as an Island.", art: .popupStyles,
                  guide: "pop-up-style"),
        GuidePage(news: "digest", introduced: "0.9.0", updated: "0.10.0", changed: "Click a row to open it; nothing moves other pop-ups any more.",
                  title: "Several pop-ups arrive as one group",
                  text: "Two or more notifications share one card, newest first, and nothing moves under your pointer. Click a row to see its buttons; fixes and Run offers start open. Settings › Pop-ups › Updates in a group can keep every row open.",
                  picture: "A group of four pull request updates: the review request opened by a click, with Snooze, Mute PR and Dismiss; the changes-requested row open on its own; two rows closed; and Open PullPing.",
                  art: .popupDigest, guide: "pop-up-style"),
        GuidePage(news: "style-per-case", introduced: "0.9.0", updated: "0.11.0", changed: "Every case starts as an Island; Hairline and Capsule stay a choice.",
                  title: "A style for each case",
                  text: "Every case opens as an Island, with the repository, branch and what was said. Pick Hairline or Capsule for any case in Settings › Pop-ups, with Preview and Restore Defaults. Two or more at once share one card.",
                  picture: "The default styles, each with the cases it covers, next to Settings › Pop-ups with a style and a Preview button per case and Updates in a group set to Click to expand.", art: .popupLadder,
                  guide: "pop-up-style"),
        GuidePage(news: "snooze-back", introduced: "0.11.0",
                  title: "Snoozed pop-ups come back",
                  text: "Snooze ⌄ on a pop-up hides it and shows the same pop-up again in 15 minutes, an hour, three hours or tomorrow at 9:00. When it changes waits for the next update; Mute this PR… silences it.",
                  picture: "A notification panel: a review request, with Open, Snooze and Mute PR.", art: .notifications,
                  guide: "remind-me"),
        GuidePage(news: "rules-wait", introduced: "0.14.0", updated: "NEXT", changed: "New events now go into the session that is already open.",
                  title: "Events reach your open session",
                  text: "A new event goes straight into the open session for its pull request; a closed one is resumed. A notice says when a question is open there or it cannot be reached, with Retry or Handle with Another Session. Needs the plugin.",
                  picture: "The Handle with Agent switch, and a notification with a Handle with Agent button.", art: .agents),
        GuidePage(news: "open-without-showing", introduced: "0.14.0",
                  title: "Open without showing",
                  text: "Automatic runs open their session without bringing its app forward. The eye button on a pop-up and Open Without Showing in the menus do the same for a click. Settings › Automations › Automatic runs can show it instead.",
                  picture: "A notification with Handle with Agent and, next to it, the eye button that opens the session without showing it.", art: .openWithoutShowing),
        GuidePage(news: "fixes", introduced: "0.13.2", updated: "NEXT", changed: "Lists the fixes in this update",
                  title: "Fixes in this update",
                  text: "A push soon after a run, or during a first review, is no longer lost. A rule that stops after failed starts or at its run limit says so. Missing GitHub permissions are named as such.",
                  picture: "The Handle with Agent switch, and a notification with a Handle with Agent button.", art: .agents)
    ]
}

/// One picture per page; a What's New page adds its case here and its view in `GuidePicture`.
enum GuideArt: CaseIterable { case menuBar, accounts, needsMe, notifications, window, remindMe, agents, popupStyles, popupLadder, popupDigest, openWithoutShowing }

/// One page's picture: PullPing's own rows and notification panels with made-up pull requests, or a drawn copy of a
/// menu, the sidebar or a form with the app's real labels. Never the user's accounts or pull requests, inert, fits 512 × 250.
struct GuidePicture: View {
    let art: GuideArt

    var body: some View {
        switch art {
        case .menuBar: menuBar
        case .accounts: accounts
        case .needsMe: needsMe
        case .notifications: notifications
        case .window: window
        case .remindMe: remindMe
        case .agents: agents
        case .openWithoutShowing: panel(Self.fix, actions: [PanelAction(id: Automation.handlerID, title: "Handle with Agent", run: {}, quiet: {})])
        case .popupStyles: popupStyles
        case .popupLadder: popupLadder
        case .popupDigest: popup(.review, .digest, scale: 0.4, rows: 4, open: 0)
        }
    }

    // MARK: made-up data

    private static let now = Date(timeIntervalSince1970: 1_796_000_000)
    private static let account = UUID(uuidString: "00000000-0000-4000-8000-0000000000a1")!

    private static func pr(_ id: String, _ repo: String, _ number: Int, _ title: String, author: String, roles: Set<Role>,
                           edit: (inout TrackedPR) -> Void) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account, firstTrackedAt: now.addingTimeInterval(-86_400))
        pr.repo = repo
        pr.number = number
        pr.title = title
        pr.url = URL(string: "https://example.com/\(repo)/pull/\(number)")!
        pr.authorLogin = author
        pr.roles = roles
        pr.mergeState = "CLEAN"
        pr.ci = .success
        edit(&pr)
        pr.updatedAt = pr.events.last?.at ?? now
        return pr
    }

    private static func event(_ id: String, _ prID: String, _ kind: EventKind, _ actor: String, minutesAgo: Double,
                              _ summary: String = "") -> PREvent {
        PREvent(id: id, prID: prID, kind: kind, actor: actor, at: now.addingTimeInterval(-minutesAgo * 60), summary: summary,
                url: nil, isOwn: false)
    }

    /// Someone asks for your review: "Review requested by @riley".
    private static let review = pr("G1", "acme/api", 214, "Add rate limits to the export endpoint", author: "riley",
                                   roles: [.reviewRequested]) {
        $0.reviewers = [ReviewSummary(login: "alex", state: "", submittedAt: nil, requested: true)]
        $0.events = [event("G1a", "G1", .reviewRequested, "riley", minutesAgo: 25)]
    }

    /// Yours, with changes requested: "Changes requested by @sam".
    private static let fix = pr("G2", "acme/web-app", 482, "Fix login redirect", author: "alex", roles: [.author]) {
        $0.reviewDecision = "CHANGES_REQUESTED"
        $0.reviewers = [ReviewSummary(login: "sam", state: "CHANGES_REQUESTED", submittedAt: now.addingTimeInterval(-40 * 60), requested: false)]
        $0.events = [event("G2a", "G2", .reviewChangesRequested, "sam", minutesAgo: 40, "Handle the expired session case too.")]
    }

    /// Yours, approved and green: "Approved · Ready to merge", already read.
    private static let merge = pr("G3", "acme/web-app", 479, "Update the onboarding copy", author: "alex", roles: [.author]) {
        $0.reviewDecision = "APPROVED"
        $0.reviewers = [ReviewSummary(login: "jordan", state: "APPROVED", submittedAt: now.addingTimeInterval(-90 * 60), requested: false)]
        $0.events = [event("G3a", "G3", .reviewApproved, "jordan", minutesAgo: 90, "Looks good.")]
        $0.lastReadAt = now
    }

    // MARK: pictures

    private func row(_ pr: TrackedPR) -> some View {
        PRRow(pr: pr, account: nil, now: Self.now)
    }

    /// A list section's header as the window writes it, "To Review (1)"; the panel's has no count.
    private func header(_ title: String, _ count: Int? = nil) -> some View {
        Text(verbatim: count.map { "\(title) (\($0))" } ?? title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var menuBar: some View {
        let prs = [Self.review, Self.fix, Self.merge]
        return VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 14) {
                Image(systemName: "wifi")
                HStack(spacing: 3) { Image(systemName: "arrow.triangle.pull"); Text(verbatim: "\(prs.count)").monospacedDigit() }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                Text("Mon 9:41")
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: 24)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(.bar)
            card {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Pull Requests").font(.headline)
                        Spacer()
                        Label("Needs Me \(prs.count)", systemImage: Filter.needsMe.symbol).font(.callout)
                    }
                    Text(Attention.breakdown(prs)).font(.caption).foregroundStyle(Theme.needsYou).padding(.bottom, 3)
                    header("To Review")
                    row(Self.review)
                    header("Your Pull Requests")
                    row(Self.fix)
                }
                .padding(8)
            }
            .frame(width: 340)
            .padding(.trailing, 50)
        }
        .padding(.top, 4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Accounts").font(.headline)
            VStack(spacing: 0) {
                accountRow("alex", label: "Personal")
                Divider().padding(.leading, 44)
                accountRow("alex-work", label: "Work")
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            HStack {
                Text("Tokens are stored in your login keychain.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Add Account…") {}
            }
        }
        .frame(width: 460)
    }

    private func accountRow(_ login: String, label: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "@\(login)")
                Label("Connected", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(label)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .frame(width: 96, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            Toggle("Enabled", isOn: .constant(true)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            Button("Remove…") {}
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private var needsMe: some View {
        card {
            VStack(alignment: .leading, spacing: 4) {
                header("To Review", 1)
                row(Self.review)
                Divider()
                header("Your Pull Requests", 2)
                row(Self.fix)
                row(Self.merge)
            }
            .padding(10)
        }
        .frame(width: 440)
    }

    private func panel(_ pr: TrackedPR, actions: [PanelAction] = []) -> some View {
        NotificationContent(model: PanelModel(pr: pr, events: pr.events, alert: true, account: "@alex", actions: actions),
                            onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: true)
            .frame(height: 190, alignment: .top)  // the card, not the panel's empty room below it
    }

    private var notifications: some View {
        panel(Self.review)
    }

    private var window: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text("All Accounts").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                sidebarRow(.needsMe, count: 3, selected: true)
                sidebarRow(.myPRs, count: 2)
                sidebarRow(.reviews, count: 1)
                sidebarRow(.issues)
                sidebarRow(.watching)
                sidebarRow(.closed)
                Label("Activity", systemImage: "clock.arrow.circlepath").padding(.horizontal, 6)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(10)
            .frame(width: 180)
            .background(.background.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                header("To Review", 1)
                row(Self.review)
                Divider()
                header("Your Pull Requests", 2)
                row(Self.fix)
                Spacer(minLength: 0)
            }
            .padding(10)
        }
        .frame(width: 500, height: 230)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private func sidebarRow(_ filter: Filter, count: Int = 0, selected: Bool = false) -> some View {
        HStack {
            Label(filter.title, systemImage: filter.symbol)
            Spacer()
            if count > 0 { Text(verbatim: "\(count)").foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(selected ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
    }

    private var remindMe: some View {
        // The row you right-clicked, its menu at the click and Remind Me's submenu.
        ZStack(alignment: .topLeading) {
            card { row(Self.fix).padding(.horizontal, 10).padding(.vertical, 6) }
                .frame(width: 320)
            menu([("Open in Browser", false, false), ("Mark as Read", false, false), ("Remind Me", true, true),
                  ("Mute", false, false), ("Mute acme/web-app", false, false), ("Hide", false, false),
                  ("Snooze Notifications", true, false), ("Run Automation", true, false), ("—", false, false),
                  ("Stop Tracking", false, false)], dimmed: ["Run Automation"])  // dimmed without rules
                .frame(width: 190)
                .offset(x: 120, y: 40)
            menu([("In 1 Hour", false, false), ("In 3 Hours", false, false), ("Tomorrow at 9:00", false, true),
                  ("Next Week at 9:00", false, false), ("—", false, false), ("Custom…", false, false)])
                .frame(width: 150)
                .offset(x: 306, y: 80)
        }
        .frame(width: 470, height: 240, alignment: .topLeading)
    }

    /// A drawn menu: (title, submenu, highlighted); "—" is a separator.
    private func menu(_ items: [(String, Bool, Bool)], dimmed: Set<String> = []) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if item.0 == "—" {
                    Divider().padding(.vertical, 3)
                } else {
                    HStack {
                        Text(item.0).foregroundStyle(item.2 ? AnyShapeStyle(.white) : dimmed.contains(item.0) ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if item.1 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(item.2 ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary)) }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(item.2 ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }

    /// A real panel of `c` in `style`, as it first appears (Capsule and Island collapsed), without its transparent inset.
    /// The group block: a burst of `rows` items, `open` (an index) opened by a click.
    private func popup(_ c: PopupCase, _ style: AlertStyle, scale: CGFloat, rows: Int = 2, open: Int? = nil) -> some View {
        let model = style == .digest ? PanelModel.sampleDigest(rows) : PanelModel.sample(c)
        model.style = style
        let view = NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in })
        model.block.expanded = open.map { model.rows[$0].pr.id }
        // An open card sizes to its text inside the panel's frame: the sample's card is under 180 pt.
        let height = style == .digest ? model.block.height(view.content.rows) : style.collapsed?.height ?? 180
        return view
            .frame(width: Theme.panelWidth, height: height, alignment: .top)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: Theme.panelWidth * scale, height: height * scale, alignment: .topLeading)
    }

    /// What's New hero: the three styles, each with its name and one line.
    private var popupStyles: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
            ForEach([(AlertStyle.hairline, PopupCase.review, "A full card, always open"), (.capsule, .direct, "A one-line pill that opens up"),
                     (.island, .comments, "A dark card, always open")], id: \.0) { style, c, line in
                GridRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(style.name).font(.callout.weight(.semibold))
                        Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: 130, alignment: .leading)
                    popup(c, style, scale: style == .capsule ? 0.6 : 0.44)
                }
            }
        }
    }

    /// The default ladder (each style with the cases it covers) beside the real rows of Settings › Pop-ups.
    private var popupLadder: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach([(AlertStyle.island, PopupCase.direct, "every case"), (.hairline, .review, "a choice"),
                         (.capsule, .fix, "a choice")], id: \.0) { style, c, cases in
                    VStack(alignment: .leading, spacing: 3) {
                        (Text(style.name).fontWeight(.semibold) + Text(verbatim: " · \(cases)").foregroundStyle(.secondary)).font(.caption)
                        popup(c, style, scale: style == .capsule ? 0.4 : 0.34)
                    }
                }
            }
            .padding(.top, 22)  // level with the form's first row
            Form {
                Section { PopupStyleRows(styles: .constant([:])) }
                Section { GroupRowsPicker(rows: .constant(.clickToExpand)) }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .frame(width: 560, height: 450)
            .scaleEffect(0.54, anchor: .topLeading)
            .frame(width: 560 * 0.54, height: 450 * 0.54, alignment: .topLeading)
        }
    }

    private var agents: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {  // Settings › Automations › Handle with Agent, with its defaults
                VStack(alignment: .leading, spacing: 2) {
                    Text("Handle with Agent").fontWeight(.semibold)
                    Text(verbatim: "claude in Terminal · {repo_dir}").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("Handle with Agent", isOn: .constant(true)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Button("Edit…") {}
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(width: Theme.panelWidth)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            panel(Self.fix, actions: [PanelAction(id: Automation.handlerID, title: "Handle with Agent", run: {}, quiet: {})])  // one target: no chevron
        }
    }
}
