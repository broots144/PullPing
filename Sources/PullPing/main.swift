import AppKit
import PullPingCore

let environment = ProcessInfo.processInfo.environment
let arguments = Array(CommandLine.arguments.dropFirst())

func finish(_ result: (output: String, error: String, status: Int32)) -> Never {
    if !result.output.isEmpty { print(result.output) }
    if !result.error.isEmpty { FileHandle.standardError.write(Data((result.error + "\n").utf8)) }
    exit(result.status)
}

if AutomationCLI.isCLIInvocation(arguments, program: CommandLine.arguments[0]) {
    // `pullping …` (the cask symlinks this binary as `pullping`): no app, just the shared automations file.
    // Runs as long as the agent it listens for.
    if arguments.starts(with: ["live", "retry"]) {
        Task { finish(await RunCLI.retry(arguments, env: environment)) }
        dispatchMain()
    }
    if arguments.starts(with: ["live", "listen"]) { finish(LiveCLI.listen(Array(arguments.dropFirst(2)), env: environment)) }
    if arguments.first == "run" || arguments.starts(with: ["session", "resume"]) || arguments.starts(with: ["handler", "run"]) {
        Task { finish(await RunCLI.run(arguments, env: environment)) }
        dispatchMain()
    }
    if arguments.starts(with: ["session", "prune"]) {
        Task { finish(await RunCLI.prune(arguments, env: environment)) }
        dispatchMain()
    }
    finish(AutomationCLI.run(arguments, store: AutomationStore(url: AutomationStore.defaultURL, repair: false), env: environment, now: Date(),
                             installed: { $0.isInstalled }, state: { RunCLI.trackedState(environment) }, version: AppVersion.current,
                             prefs: .domain(), appRunning: {
                                 NSRunningApplication.runningApplications(withBundleIdentifier: Prefs.appDomain).contains { $0.processIdentifier != getpid() }
                             }))
} else if environment["PULLPING_SMOKE"] == "1" {
    Task {
        exit(await SmokeRunner.run(token: environment["PULLPING_TOKEN"] ?? "", statePath: environment["PULLPING_STATE"]))
    }
    dispatchMain()
} else {
    PullPingApp.main()
}
