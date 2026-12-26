import PadinaDesignSystem
import PullPingCore
import SwiftUI

extension Scope {
    func covers(_ account: Account) -> Bool { self == .all || self == .account(account.id) }
}

/// What the header says, for one account or all.
struct LookSummary {
    /// Open items by whose turn it is, in the ring's order; only the ones that exist.
    let counts: [PDCount]
    let headline: String
    /// "2 to review · 1 ready to merge": the reasons in full.
    let breakdown: String
    let new: Int

    @MainActor init(store: Store, scope: Scope) {
        let counting = store.settings.badgeReasons
        let open = store.prs.filter { scope.matches($0) && $0.state == .open && !$0.muted && !$0.hidden }
        let roles = Dictionary(grouping: open) { PDRole($0, counting: counting) }
        counts = PDRole.allCases.compactMap { role in roles[role].map { PDCount(role, $0.count, words: role.countWords) } }
        headline = LookText.headline(needs: counts.filter(\.role.needsYou).reduce(0) { $0 + $1.count }, open: open.count, accounts: !store.accounts.isEmpty,
                                     firstSync: store.firstSync.contains(where: scope.covers), failed: store.offline || store.errorAccounts.contains(where: scope.covers))
        breakdown = Attention.breakdown(store.prs(scope, .needsMe), counting: counting)
        new = store.signals(scope).values.reduce(0) { $0 + $1.new }
    }

    /// "2 min ago · 11 new", "Offline · from 2 min ago"; nil without an account.
    @MainActor func status(_ store: Store) -> PDStatus? {
        if store.accounts.isEmpty { return nil }
        if store.syncing { return PDStatus("Refreshing…", problem: store.offline) }
        if store.offline { return PDStatus(store.lastPollAt.map { "Offline · from \(relativeAge($0, now: store.now))" } ?? "Offline", problem: true) }
        let age = store.lastPollAt.map { relativeAge($0, now: store.now) } ?? "Not updated yet"
        return PDStatus(new > 0 ? "\(age) · \(new) new" : age)
    }
}
