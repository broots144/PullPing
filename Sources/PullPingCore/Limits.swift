import Foundation

/// A limit on whether, when or how often PullPing starts an agent. The default is a setting (`AutomationFile.limits`, Settings →
/// Automations, `pullping settings set limits.<name>`); a rule, a hook and Handle with Agent may have their own number instead
/// (`Automation.limits`, the rule editor, `rule edit --<name>`). The raw value is the name in both files and on the command line.
public enum Limit: String, CaseIterable, Sendable {
    case maxRunsPerPR, minutesBetweenRuns, failedStarts, hoursWaiting, stackQuietMinutes, stackMaxMinutes, firstReviewMinutes, backgroundMinutes
    // One number for all (`isShared` says why).
    case catchUpMinutes, hookDays, backgroundAtOnce, backgroundWaiting, backgroundStartMinutes

    /// "No limit" for `maxRunsPerPR`, as stored: a number, so that 0.17 reads it too. Nobody sees it: `words`, "none".
    public static let none = 1_000_000

    public var builtIn: Int {
        switch self {
        case .maxRunsPerPR, .minutesBetweenRuns, .backgroundMinutes, .backgroundWaiting, .backgroundStartMinutes: 10
        case .failedStarts, .stackQuietMinutes: 3
        case .hoursWaiting: 24
        case .stackMaxMinutes: 15
        case .firstReviewMinutes, .catchUpMinutes: 30
        case .hookDays: 14
        case .backgroundAtOnce: 2
        }
    }

    public var range: ClosedRange<Int> {
        switch self {
        case .maxRunsPerPR: 1...1000
        case .minutesBetweenRuns: 1...10_080
        case .failedStarts, .backgroundWaiting: 1...100
        case .hoursWaiting: 1...168  // the files of a waiting event are kept 7 days (`Live.maxAge`)
        case .stackQuietMinutes, .stackMaxMinutes, .firstReviewMinutes, .catchUpMinutes, .backgroundStartMinutes: 1...1440
        case .backgroundMinutes: 1...240
        case .hookDays: 1...365
        case .backgroundAtOnce: 1...10
        }
    }

    /// No own number on a rule: the missed-review check looks at the pull request before any rule is picked; the three background
    /// ones are one line shared by all rules and clicks; a hook's own days are its `--expires`.
    public var isShared: Bool { [.catchUpMinutes, .hookDays, .backgroundAtOnce, .backgroundWaiting, .backgroundStartMinutes].contains(self) }
    public static let own = allCases.filter { !$0.isShared }
    /// What a click on Handle with Agent takes part in: it waits for nothing but its session.
    public static let ofHandler: [Limit] = [.maxRunsPerPR, .hoursWaiting, .backgroundMinutes]
    /// A hook is never a first review and never a background run.
    public static let ofHook = own.filter { ![.firstReviewMinutes, .backgroundMinutes].contains($0) }

    /// Settings, the rule editor and `pullping rule show`.
    public func title(_ noun: String = "pull request") -> String {
        switch self {
        case .maxRunsPerPR: "Runs per \(noun)"
        case .minutesBetweenRuns: "Time between runs"
        case .failedStarts: "Failed starts before it stops"
        case .hoursWaiting: "Longest wait for a session"
        case .stackQuietMinutes: "Quiet time before a stack's run"
        case .stackMaxMinutes: "Longest wait for a quiet stack"
        case .firstReviewMinutes: "Time for a first review"
        case .backgroundMinutes: "Time per background run"
        case .catchUpMinutes: "Catch up a missed review after"
        case .hookDays: "An unused hook expires after"
        case .backgroundAtOnce: "Background runs at once"
        case .backgroundWaiting: "Background runs waiting"
        case .backgroundStartMinutes: "A waiting run expires after"
        }
    }

    /// `settings describe`, `rule --help`.
    var help: String {
        switch self {
        case .maxRunsPerPR: "Successful runs of one rule on one pull request. none = no limit: every matching event starts an agent on your agent plan. A new hook has 1 of its own."
        case .minutesBetweenRuns: "Minutes between two automatic runs of a rule on one pull request. What happens in that time starts one run after it."
        case .failedStarts: "Failed starts on one pull request before a rule stops trying there, until a new commit."
        case .hoursWaiting: "Hours a run waits for its session, its stack or a first review before it is dropped."
        case .stackQuietMinutes: "Minutes without a push before the one run for stacked pull requests starts."
        case .stackMaxMinutes: "Minutes a stack that stays busy can put its run off."
        case .firstReviewMinutes: "Minutes a push waits for a first review that is still running; with nothing posted by then the review runs again."
        case .backgroundMinutes: "Minutes a background run may take before it is stopped."
        case .catchUpMinutes: "Minutes a commit goes without a review or a run before the missed one is caught up. For all rules: it looks at the pull request before a rule is picked."
        case .hookDays: "Days until an unused hook expires; a hook's own number is --expires. For hooks added from now on."
        case .backgroundAtOnce: "Background runs at the same time. For all rules and clicks: they share one line."
        case .backgroundWaiting: "Background runs that may wait in that line."
        case .backgroundStartMinutes: "Minutes a waiting background run stays good while PullPing is not running; an older one does not start."
        }
    }

    private var unit: String {
        switch self {
        case .maxRunsPerPR, .failedStarts, .backgroundAtOnce, .backgroundWaiting: ""
        case .hoursWaiting: "hour"
        case .hookDays: "day"
        default: "minute"
        }
    }

    public func unit(_ n: Int) -> String { unit.isEmpty || n == 1 ? unit : unit + "s" }
    /// "10 minutes", "3", "no limit".
    public func words(_ n: Int) -> String { n >= Limit.none ? "no limit" : unit.isEmpty ? "\(n)" : "\(n) \(unit(n))" }

    /// The command-line option: `--minutes-between-runs`; runs per pull request was `--repeat` before there were others.
    var option: String {
        self == .maxRunsPerPR ? "repeat" : rawValue.replacing(#/[A-Z]/#) { "-" + $0.output.lowercased() }
    }

    /// "1 to 1000, none (no limit)" and the refusal's words.
    var allowed: String { "\(range.lowerBound) to \(range.upperBound)" + (self == .maxRunsPerPR ? ", none" : "") }

    /// `none`, or a number in the range; nil = neither.
    func parse(_ raw: String) -> Int? {
        if self == .maxRunsPerPR, raw == "none" { return Limit.none }
        return Int(raw).flatMap { range.contains($0) ? $0 : nil }
    }

    /// A stored number: out of range (a file written by hand) is the nearest one in it.
    func read(_ n: Int) -> Int { self == .maxRunsPerPR && n >= Limit.none ? Limit.none : min(max(n, range.lowerBound), range.upperBound) }
}

extension AutomationFile {
    /// The default for every rule, hook and click without a number of its own.
    public func limit(_ l: Limit) -> Int { limits?[l.rawValue].map(l.read) ?? l.builtIn }

    /// nil (or the built-in number) = as PullPing comes: nothing is stored.
    public mutating func setLimit(_ l: Limit, _ n: Int?) {
        var all = limits ?? [:]
        all[l.rawValue] = n == l.builtIn ? nil : n
        limits = all.isEmpty ? nil : all
    }
}

extension Automation {
    /// Its own number; nil = the default. The handler's stored `maxRunsPerPR` never counted (a click had no limit), so it is not read.
    public func own(_ l: Limit) -> Int? {
        l == .maxRunsPerPR && id != Automation.handlerID ? maxRunsPerPR : limits?[l.rawValue].map(l.read)
    }

    /// Its own number as stored or typed, also one out of range.
    public func stored(_ l: Limit) -> Int? { l == .maxRunsPerPR && id != Automation.handlerID ? maxRunsPerPR : limits?[l.rawValue] }
    /// Whether that number can be saved.
    public func fits(_ l: Limit) -> Bool { stored(l).map { l.range.contains($0) || (l == .maxRunsPerPR && $0 >= Limit.none) } ?? true }

    public mutating func setOwn(_ l: Limit, _ n: Int?) {
        if l == .maxRunsPerPR && id != Automation.handlerID { maxRunsPerPR = n; return }
        var all = limits ?? [:]
        all[l.rawValue] = n
        limits = all.isEmpty ? nil : all
    }

    /// The number that counts: its own, else the app's default. Handle with Agent has no runs limit unless it was given one.
    public func limit(_ l: Limit) -> Int {
        own(l) ?? (l == .maxRunsPerPR && id == Automation.handlerID ? Limit.none : defaults[l.rawValue].map(l.read) ?? l.builtIn)
    }

    func seconds(_ l: Limit) -> TimeInterval { Double(limit(l)) * (l == .hoursWaiting ? 3600 : 60) }

    /// How long a held run may wait before it is dropped: `hoursWaiting`, but never less than what its other times ask for, or a long
    /// one of those would lose the run.
    var longestWait: TimeInterval {
        max(seconds(.hoursWaiting), seconds(.minutesBetweenRuns) + max(seconds(.stackMaxMinutes), seconds(.firstReviewMinutes)) + 3600)
    }
    public var longestWaitWords: String { Limit.hoursWaiting.words(Int((longestWait / 3600).rounded(.up))) }

    /// Where the number comes from: "this rule", "this hook", "the default".
    public func source(_ l: Limit) -> String {
        id == Automation.handlerID ? "Handle with Agent" : own(l) == nil ? "the default" : isHook ? "this hook" : "this rule"
    }
}

/// Filled in memory (`AutomationFile.mirrorTargets`), never written, and no difference between two values.
@propertyWrapper
public struct NotStored<Value: Sendable>: Sendable, Equatable, Encodable {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public static func == (_: Self, _: Self) -> Bool { true }
    public func encode(to encoder: Encoder) throws {}
}

extension KeyedEncodingContainer {
    /// Picked by the synthesized `encode(to:)` over the generic `encode`.
    mutating func encode<V>(_ value: NotStored<V>, forKey key: Key) throws {}
}
