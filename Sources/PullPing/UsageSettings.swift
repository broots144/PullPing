import Foundation
import PullPingCore
import ServiceManagement

extension Store {
    /// Settings snapshot for the daily usage report: booleans, enums and buckets only. Never account names, tokens, repositories,
    /// the ntfy server or topic, rule or prompt text, or paths.
    func usageSettings() -> [String: String] {
        let s = settings
        var out: [String: String] = [
            "accounts": UsageData.bucket(accounts.count),
            "pollMinutes": String(s.pollIntervalMinutes),
            "notifications": String(s.notificationsEnabled),
            "sound": String(s.playSound),
            "autoHide": String(s.autoHideSeconds),
            "reminderMinutes": String(s.reminderMinutes),
            "inboxLayout": s.inboxLayout.rawValue,
            "badgeMode": s.badgeMode.rawValue,
            "menuBarIcon": String(UserDefaults.standard.object(forKey: DefaultsKey.showMenuBarIcon) as? Bool ?? true),  // the live switch
            "menuBarDot": String(s.menuBarDot),
            "phonePush": String(!s.ntfyTopic.isEmpty),
            "phoneSelfHosted": String(!s.ntfyTopic.isEmpty && s.ntfyServer != "https://ntfy.sh"),
            "trackIssues": String(s.trackIssues),
            "watchOwnedIssues": String(s.watchOwnedIssues),
            "trackPullRequests": String(s.trackPullRequests),
            "watchedRepos": UsageData.bucket(s.watchedIssueRepos.count),
            "excludedRepos": UsageData.bucket(s.excludedIssueRepos.count),
            "ignoreBots": String(s.ignoreBots),
            "trackDiscussions": String(s.trackDiscussions),
            "countBotIssues": String(s.countBotIssues),
            "updateKinds": UsageData.bucket(s.updateKinds.count),
            "updatesByRepo": UsageData.bucket(s.updateKindsByRepo.count),
            "updatesStyle": s.needStyle(.update).rawValue,
            "singleKeyShortcuts": String(s.singleKeyShortcuts),
            "groupAlwaysExpanded": String(s.groupRows == .alwaysExpanded),
            "sessionCleanup": String(s.sessionCleanup),
            "activityDays": String(s.activityDays),
            "retentionDays": String(s.retentionDays),
            "automations": String(automationsEnabled),
            "rules": UsageData.bucket(rules.count),
            "launchAtLogin": String(SMAppService.mainApp.status == .enabled),
            "markRead": String(s.markReadSeconds),
            "sessionDays": String(s.sessionCleanupDays),
            "autoRuns": String(s.autoRunsPerPoll),
            "paused": String(s.isPaused(Date())),
            "needDefault": String(s.needStyles == AppSettings.defaultNeedStyles),
            "needAlerts": UsageData.bucket(NeedReason.notifyOrder.filter { s.needStyle($0) == .alert }.count),
            "needOff": UsageData.bucket(NeedReason.notifyOrder.filter { s.needStyle($0) == .off }.count),
            "badgeReasons": s.badgeReasons == Set(NeedReason.counted) ? "all" : "custom",
            "phoneMine": UsageData.bucket(s.phoneMine.count),
            "phoneOthers": UsageData.bucket(s.phoneOthers.count),
            "phoneToken": String(!ntfyToken.isEmpty),
            "phoneFallback": String(!ntfyFallbackURL.isEmpty),
            "accountsOff": UsageData.bucket(accounts.filter { !$0.enabled }.count),
            "accountsOAuth": String(accounts.contains { $0.authKind == .oauth }),
            "handlerOn": String(handler.enabled),
            "handlerAgent": handler.agent.rawValue,
            "handlerMode": handler.mode.rawValue,
            "autoFocus": automationFile.autoFocus.rawValue,
            "findSessions": String(automationFile.findSessions),
            "background": String(automationFile.background.enabled),
            "bgDailyCap": automationFile.background.dailyCap == BackgroundSettings.defaultDailyCap ? "default" : "custom",
            "openTargets": UsageData.bucket(automationFile.targets.count),
            "openWith": automationFile.targets.first?.launcher.rawValue ?? "terminal",
            "customPrompts": UsageData.bucket(automationFile.scenarioPrompts.count),
            "repoFolders": automationFile.repoFolders == RepoFolders() ? "default" : "custom",
            "rulesAuto": UsageData.bucket(rules.filter { $0.mode == .auto }.count),
            "rulesBackground": UsageData.bucket(rules.filter { $0.background != nil }.count),
            "rulesDiscussions": UsageData.bucket(rules.filter { $0.appliesTo.contains(.discussions) }.count),
            "rulesDelay": UsageData.bucket(rules.filter { $0.delayMinutes > 0 }.count),
            "rulesCodex": String(rules.contains { $0.agent == .codex }),
            "rulesOff": UsageData.bucket(rules.filter { !$0.enabled }.count),
            "hooks": UsageData.bucket(hooks.count),
            // Per rule/hook "Open & Show" / "Open Without Showing" pickers (nil = Settings' default), counted; the handler's own.
            "focusShowRules": UsageData.bucket((rules + hooks).filter { $0.focus == .show }.count),
            "focusKeepRules": UsageData.bucket((rules + hooks).filter { $0.focus == .keep }.count),
            "handlerFocus": handler.focus?.rawValue ?? "default",
        ]
        for c in PopupCase.allCases { out["style" + c.rawValue.capitalized] = s.alertStyle(for: c).rawValue }
        return out
    }
}
