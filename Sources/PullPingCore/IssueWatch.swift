import Foundation

/// The repositories I watch (Settings → Repositories: My Repositories, Other Repositories, Excluded Repositories): their issues, pull
/// requests and discussions, each with a switch of its own. Pure.
public enum IssueWatch {
    public static let maxRepos = 20

    /// "Octo-Org/widgets, octo-org/*  foo" → patterns ["octo-org/widgets", "octo-org/*"], rejected ["foo"].
    /// Split on commas, spaces and newlines; lowercased; duplicates dropped; valid = `LaunchPlanner.isValidRepo("owner/name")`,
    /// or "owner/*" with `isValidRepo("owner/x")`; entries past `maxRepos` are rejected.
    /// `wildcards: false` (Excluded Repositories): "owner/*" is rejected.
    public static func parse(_ text: String, wildcards: Bool = true) -> (patterns: [String], rejected: [String]) {
        var patterns: [String] = [], rejected: [String] = []
        for entry in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) {
            let pattern = entry.lowercased()
            if patterns.contains(pattern) { continue }
            let valid = pattern.hasSuffix("/*") ? wildcards && LaunchPlanner.isValidRepo(String(pattern.dropLast()) + "x") : LaunchPlanner.isValidRepo(pattern)
            if valid && patterns.count < maxRepos { patterns.append(pattern) } else { rejected.append(entry) }
        }
        return (patterns, rejected)
    }

    /// The watched-issues search; nil when there is nothing to watch. `user:` matches organizations too; several `user:` and
    /// `repo:` qualifiers are a union. Newest first, so new issues are on page 1 whatever the repository size.
    /// `excluded`: exact repositories left out (`-repo:`); one that is also in `extra` is dropped from it. nil when no positive
    /// scope is left: negatives alone, or `repo:X -repo:X`, cancel the scope and search all of GitHub (measured live).
    /// `pulls`: open pull requests instead of issues.
    public static func query(owned: Bool, extra: [String], excluded: [String] = [], pulls: Bool = false) -> String? {
        let scopes = (owned ? ["user:@me"] : []) + extra.filter { !isExcluded($0, excluded) }
            .map { $0.hasSuffix("/*") ? "user:" + $0.dropLast(2) : "repo:" + $0 }
        return scopes.isEmpty ? nil : "is:\(pulls ? "pr" : "issue") is:open archived:false sort:created-desc " + (scopes + excluded.map { "-repo:" + $0 }).joined(separator: " ")
    }

    /// What the account watches: `(owned ? ["<login>/*"] : []) + extra`, lowercased, no duplicates.
    public static func patterns(login: String, owned: Bool, extra: [String]) -> [String] {
        var result: [String] = []
        for p in ((owned ? ["\(login)/*"] : []) + extra).map({ $0.lowercased() }) where !result.contains(p) { result.append(p) }
        return result
    }

    /// `AutomationMatcher.repoMatches` against any pattern; false for an excluded repository.
    public static func matches(_ repo: String, _ patterns: [String], excluded: [String] = []) -> Bool {
        !isExcluded(repo, excluded) && patterns.contains { AutomationMatcher.repoMatches($0, repo) }
    }

    /// When watching `repo` began: the earliest date among its matching patterns (`since[pattern] ?? now`); nil = not watched
    /// (or excluded).
    public static func since(_ repo: String, patterns: [String], since: [String: Date], excluded: [String] = [], now: Date) -> Date? {
        isExcluded(repo, excluded) ? nil : patterns.filter { AutomationMatcher.repoMatches($0, repo) }.map { since[$0] ?? now }.min()
    }

    /// Whether `repo` is at level Everything: every event there alerts, as its checklist says (`UpdateRules`), not only what is new.
    /// Its own entry in Other Repositories decides, else its owner's (`owner/*`), else My Repositories. `logins`: my accounts'.
    public static func everything(_ repo: String, _ s: AppSettings, logins: some Sequence<String>) -> Bool {
        guard !isExcluded(repo, s.excludedIssueRepos) else { return false }
        let entries = s.watchedIssueRepos.filter { AutomationMatcher.repoMatches($0, repo) }
        if let entry = entries.first(where: { !$0.hasSuffix("/*") }) ?? entries.first { return s.everythingRepos.contains(entry) }
        return s.watchOwnedIssues && s.everythingInMine && logins.contains { AutomationMatcher.repoMatches($0 + "/*", repo) }
    }

    private static func isExcluded(_ repo: String, _ excluded: [String]) -> Bool {
        excluded.contains { $0.caseInsensitiveCompare(repo) == .orderedSame }
    }
}

extension StateStore {
    /// Marks the items of repositories at level Everything (`TrackedPR.everything`): on every check, and when the choice changes.
    public func applyLevels(_ settings: AppSettings, logins: some Sequence<String>) {
        let changed = state.prs.values.filter { $0.everything != IssueWatch.everything($0.repo, settings, logins: logins) }.map(\.id)
        guard !changed.isEmpty else { return }
        update { state in for id in changed { state.prs[id]?.everything.toggle() } }
    }
}
