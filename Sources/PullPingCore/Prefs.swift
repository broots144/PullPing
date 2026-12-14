import Foundation

/// The app's preferences as `pullping settings|accounts` read and write them. `domain` is the app's own domain by name: through
/// the `pullping` symlink `Bundle.main` has no identifier, so `UserDefaults.standard` would be another domain. `memory` is the
/// default everywhere else (tests never touch the live domain).
public final class Prefs: @unchecked Sendable {
    public static let appDomain = "com.padina.pullping"
    private let read: (String) -> Data?
    private let write: (String, Data?) -> Void

    public init(read: @escaping (String) -> Data?, write: @escaping (String, Data?) -> Void) { self.read = read; self.write = write }

    /// CFPreferences on `name`, synchronized on every write so the running app sees it.
    public static func domain(_ name: String = appDomain) -> Prefs {
        Prefs(read: { CFPreferencesCopyAppValue($0 as CFString, name as CFString) as? Data },
              write: { key, data in
                  CFPreferencesSetAppValue(key as CFString, data as CFPropertyList?, name as CFString)
                  CFPreferencesAppSynchronize(name as CFString)
              })
    }

    /// A dictionary (tests); `values` is the starting content.
    public static func memory(_ values: [String: Data] = [:]) -> Prefs {
        final class Box: @unchecked Sendable { var values: [String: Data] = [:] }
        let box = Box()
        box.values = values
        return Prefs(read: { box.values[$0] }, write: { box.values[$0] = $1 })
    }

    public func data(_ key: String) -> Data? { read(key) }
    public func set(_ key: String, _ data: Data?) { write(key, data) }
}

extension AppSettings {
    /// Saved only for a downgrade, never read: `showMenuBarIcon` (the live switch is `DefaultsKey.showMenuBarIcon`), the 0.6
    /// per-kind `styles` / `otherStyles` (replaced by `needStyles`). `pullping settings` leaves them out.
    public static let notInCLI: Set<String> = ["showMenuBarIcon", "styles", "otherStyles"]
    /// Numbers the Settings window offers as a fixed list: the CLI takes only those (`activityDays 0` would empty the log).
    static let cliChoices: [String: [Int]] = ["pollIntervalMinutes": pollIntervalOptions, "retentionDays": retentionOptions,
                                              "reminderMinutes": reminderOptions, "autoHideSeconds": autoHideOptions,
                                              "activityDays": activityOptions, "markReadSeconds": markReadOptions,
                                              "sessionCleanupDays": sessionCleanupOptions, "autoRunsPerPoll": autoRunsPerPollOptions]
    /// Dates the CLI shows and takes as ISO 8601 (stored as seconds since 2001, JSONEncoder's default).
    static let dateKeys: Set<String> = ["pausedUntil"]

    /// Every setting `pullping settings` reaches: the stored properties (optional ones too, absent when nil), minus `notInCLI`.
    public static var cliKeys: [String] {
        Mirror(reflecting: AppSettings()).children.compactMap(\.label).filter { !notInCLI.contains($0) }
    }

    /// The settings as a JSON object, keyed like the stored data.
    public var jsonObject: [String: Any] {
        (try? JSONEncoder().encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Three-way merge by top-level key: what is `stored` now, with the keys `old` → `new` changed taken from `new`. The app
    /// saves through this, so a `pullping settings set` since its last load survives its next save. nil `stored`: `new`.
    public static func merged(stored: Data?, old: AppSettings, new: AppSettings) -> AppSettings {
        guard let stored, let disk = try? JSONDecoder().decode(AppSettings.self, from: stored) else { return new }
        var result = disk.jsonObject
        let before = old.jsonObject, after = new.jsonObject
        for key in Set(before.keys).union(after.keys) where !sameJSON(before[key], after[key]) { result[key] = after[key] }
        return (try? JSONSerialization.data(withJSONObject: result)).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? new
    }
}

extension Account {
    /// Three-way merge by id, as `AppSettings.merged`: the app's list (added and removed accounts are its own), each account the
    /// app did not change taken as stored (`pullping accounts enable|disable`).
    public static func merged(stored: Data?, old: [Account], new: [Account]) -> [Account] {
        guard let stored, let disk = try? JSONDecoder().decode([Account].self, from: stored) else { return new }
        return new.map { a in old.first { $0.id == a.id } == a ? disk.first { $0.id == a.id } ?? a : a }
    }
}

/// JSON values equal, arrays compared in any order (sets encode in no fixed order), null the same as absent.
func sameJSON(_ a: Any?, _ b: Any?) -> Bool {
    func normal(_ v: Any?) -> Any? {
        switch v {
        case nil, is NSNull: return nil
        case let d as [String: Any]: return d.compactMapValues(normal) as NSDictionary
        case let a as [Any]: return a.compactMap(normal).sorted { "\($0)" < "\($1)" } as NSArray
        default: return v
        }
    }
    switch (normal(a), normal(b)) {
    case (nil, nil): return true
    case let (x?, y?): return (x as AnyObject).isEqual(y)
    default: return false
    }
}
