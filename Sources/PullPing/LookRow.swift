import PadinaDesignSystem
import PullPingCore
import SwiftUI

/// One item in the open pop-up, in the design system's row: tile (what kind it is), title, where and when, pills (why it needs me).
enum LookRow {
    /// What needs me, or is unread, gets the room; the rest is one slim line and a half.
    static func size(_ pr: TrackedPR, count: Int, counting: Set<NeedReason>) -> PDRowSize {
        guard PDRole(pr, counting: counting).needsYou || Attention.isAttention(pr) else { return .slim }
        return count > pdDenseAbove ? .dense : .roomy
    }

    /// `account`: "Work", only when the list mixes accounts. `counting`: Settings › Menu Bar's reasons.
    static func content(_ pr: TrackedPR, account: String?, counting: Set<NeedReason>, now: Date) -> PDRowContent {
        let pills = pr.pills(counting: counting), role = PDRole(pr, counting: counting)
        var row = PDRowContent(pr.title, role: role, kind: pr.kind)
        row.stateSentence = role.itemSentence
        (row.unread, row.strong, row.dimmed) = (Attention.unread(pr) > 0, Attention.isAttention(pr), pr.muted)
        // A passed check is one small sign, so the pills stay on one line; a failed or running one keeps its words.
        row.pills = pills.map { PDPill($0.text, symbol: $0.symbol, role: $0.role, shorter: TrackedPR.shorter($0.text), iconOnly: $0.text == "CI passed") }
        row.status = pills.firstIndex { $0.text == Attention.lead(pr)?.text }
        (row.place, row.tag, row.owner, row.news) = (pr.repo, "#\(pr.number)", account, pr.news(pills))
        row.shortPlace = pr.repo.split(separator: "/").last.map(String.init)
        row.age = pr.events.last.map { shortAge($0.at, now: now) } ?? ""
        row.spoken = spoken(pr, account: account, counting: counting, now: now)
        return row
    }

    /// "Pull request, New, Fix flaky test, octo-org/widgets #128, Work, Changes requested by @carol, CI failed · 2m".
    static func spoken(_ pr: TrackedPR, account: String?, counting: Set<NeedReason>, now: Date) -> String {
        ([pr.kind.word, Attention.unread(pr) > 0 ? "New" : nil, pr.title, "\(pr.repo) number \(pr.number)", account] + pr.pills(counting: counting).map(\.text)
            + [pr.events.last.map { "\($0.line), \(relativeAge($0.at, now: now))" }]).compactMap { $0 }.joined(separator: ", ")
    }
}

/// An opened row: the next step and the usual clicks first, then the facts, a label and a full sentence each. Everything else stays in
/// the row's right-click menu.
struct LookDetails: View {
    let store: Store
    let pr: TrackedPR

    var body: some View {
        let agent = store.agentStep(pr), counting = store.settings.badgeReasons
        PDDetails(step: LookText.step(pr, counting: counting), action: agent?.action, open: store.openAction(pr.id),
                  facts: LookText.details(pr, counting: counting, me: store.account(pr.accountID)?.login, agent: facts(agent), now: store.now)) {
            let unread = Attention.unread(pr) > 0, key = store.settings.singleKeyShortcuts
            Button(store.readTitle([pr.id])) { store.toggleRead([pr.id]) }
                .pdButton(tip: (unread ? "Mark as read: it leaves the list unless it still needs you" : "Mark as unread: it counts as new again") + (key ? " (U)" : ""))
            Button("Remind…") { store.askReminder([pr.id]) }.pdButton(tip: "Bring it back at a time you pick" + (key ? " (R)" : ""))
            Button { MainWindow.shared.show(select: pr.id) } label: { Image(systemName: "macwindow") }
                .pdButton(tip: "Show in the main window (⌘↩)").accessibilityLabel("Show in Window")
        }
    }

    /// More about its agent than the line above the buttons says: what else waits to run, and the linked session.
    private func facts(_ agent: AgentStep?) -> [String] {
        var lines = store.delayed(pr.id).map { $0.text }.filter { $0 != agent?.line }.map { $0 + "." }
        if let waiting = store.agentButtons(pr, events: [], offers: [], now: store.now).waiting { lines.append(waiting + ".") }
        if let link = store.link(for: pr) { lines.append("A \(link.agent.title) session is linked to it.") }
        return lines
    }
}

extension Store {
    /// Dismiss, or Bring Back for a dismissed one: in the lists, and VoiceOver's and the keys' words.
    func dismissStep(_ pr: TrackedPR) -> PDDismiss {
        PDDismiss(dismissTitle([pr.id]), tip: dismissHelp([pr.id], key: settings.singleKeyShortcuts ? "D" : nil), back: pr.hidden) { [weak self] in self?.toggleDismissed([pr.id]) }
    }

    /// "Dismissed: Support custom date formats", with Undo, for a moment after a Dismiss.
    func undoStrip(_ notice: JustDismissed) -> PDUndo {
        PDUndo(notice.text, tip: "Back when someone else does something new on it. Until then: Muted & Dismissed") { [weak self] in self?.undismiss(notice.prs) }
    }

    func openAction(_ id: String) -> PDOpen { PDOpen(tip: "Open in the browser (↩)") { [weak self] in self?.open(id) } }
}

/// The open pop-up's empty states: no accounts, first load (or it failed), nothing needs me, nothing in this list.
struct LookEmptyState: View {
    let store: Store
    let filter: Filter
    let scope: Scope

    var body: some View {
        if store.accounts.isEmpty {
            PDEmpty("Add your GitHub account", text: "Your pull requests, reviews and issues show up here.", icon: "person.badge.plus", role: .news) {
                Button("Add Account…") { SettingsWindow.shared.show(tab: "Accounts") }.pdButton(.filled, tip: "Sign in with GitHub or a token, in Settings")
            }
        } else if let first = store.firstSync.first(where: scope.covers) {
            if store.offline || store.hasError {
                PDEmpty("Nothing to show yet", text: "PullPing keeps trying. The reason is above.", icon: "wifi.exclamationmark", role: .fix)
            } else {
                PDLoading("Loading your \(first.displayName) account")
            }
        } else if filter == .needsMe, store.offline || store.errorAccounts.contains(where: scope.covers) {
            PDEmpty("Nothing so far", text: "What PullPing has may be out of date. The reason is above.", icon: "clock", role: .quiet)
        } else if filter == .needsMe {
            let waiting = store.prs(scope, .myPRs).filter { PDRole($0) == .waiting }.count
            PDEmpty("All clear", text: waiting == 0 ? "Reviews to do and pull requests to fix or merge appear here."
                        : "\(waiting) of your pull requests \(waiting == 1 ? "is" : "are") waiting on others. You hear when it is your turn again.")
        } else {
            PDEmpty("Nothing here. All good!", text: filter == .issues ? "Open issues you are part of, and issues in repositories you track, appear here."
                        : filter == .discussions ? "Open discussions in your watched repositories appear here." : "")
        }
    }
}
