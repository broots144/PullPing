import XCTest

/// `plugin/pullping/bin/pullping`, run for real against a fake app binary: a hook must never fail a session, an old or
/// missing app must not end the monitor.
final class PluginShimTests: XCTestCase {
    private var dir: URL!
    private var shim: String { dir.appendingPathComponent("bin/pullping").path }
    private var app: String { dir.appendingPathComponent("app").path }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // A copy that looks for no real installed app.
        let source = try String(contentsOf: repo.appendingPathComponent("plugin/pullping/bin/pullping"), encoding: .utf8)
        try executable("bin/pullping", source.replacingOccurrences(of: "/Applications/PullPing.app", with: dir.path + "/none.app"))
        // A short `sleep`, so the wait for an install takes no minute.
        try executable("bin/sleep", "#!/bin/sh\nexec /bin/sleep 0.1\n")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func executable(_ name: String, _ text: String) throws {
        let url = dir.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func start(_ args: [String], bin: String) throws -> (process: Process, out: Pipe, err: Pipe) {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: shim)
        process.arguments = args
        process.environment = ["PATH": "\(dir.path)/bin:/usr/bin:/bin", "HOME": dir.path, "PULLPING_BIN": bin]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        try process.run()
        return (process, out, err)
    }

    private func run(_ args: [String], bin: String) throws -> (out: String, err: String, status: Int32) {
        let (process, out, err) = try start(args, bin: bin)
        let text = { (pipe: Pipe) in String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        let result = (text(out), text(err))
        process.waitUntilExit()
        return (result.0, result.1, process.terminationStatus)
    }

    func testHookIsHarmless() throws {
        var result = try run(["live", "hook", "stop"], bin: "")
        XCTAssertEqual([result.out, result.err, "\(result.status)"], ["", "", "0"], "no app")
        for (name, body) in [("an app too old for `live`", "echo usage; echo unknown >&2; exit 2"), ("a killed app", "echo half; kill -9 $$")] {
            try executable("app", "#!/bin/sh\n\(body)\n")
            result = try run(["live", "hook", "stop"], bin: app)
            XCTAssertEqual([result.out, result.err, "\(result.status)"], ["", "", "0"], name)
        }
        try executable("app", "#!/bin/sh\necho \"$*\"; echo noise >&2\n")
        result = try run(["live", "hook", "stop"], bin: app)
        XCTAssertEqual([result.out, result.err, "\(result.status)"], ["live hook stop\n", "", "0"])
    }

    /// Claude Code gives the plugin's folder to hooks only; the listener needs it for the version it registers.
    func testTheAppLearnsThePluginsFolder() throws {
        try executable("app", "#!/bin/sh\necho \"$CLAUDE_PLUGIN_ROOT\"\n")
        for args in [["live", "listen"], ["live", "hook", "stop"]] { XCTAssertEqual(try run(args, bin: app).out, dir.path + "\n") }
    }

    func testOtherCommands() throws {
        var result = try run(["pr", "list"], bin: "")
        XCTAssertEqual(result.status, 127)
        XCTAssertEqual(result.err, "PullPing is not installed\n")
        try executable("app", "#!/bin/sh\necho \"$*\"; exit 3\n")
        result = try run(["pr", "read", "a b"], bin: app)
        XCTAssertEqual(result.out, "pr read a b\n")
        XCTAssertEqual(result.status, 3)
    }

    func testPathSearchSkipsTheShimItself() throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("path"), withIntermediateDirectories: true)
        try executable("path/pullping", "#!/bin/sh\necho found\n")
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: shim)
        process.environment = ["PATH": "\(dir.path)/bin:\(dir.path)/path:/usr/bin:/bin", "HOME": dir.path]
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "found\n")
    }

    func testListenWaitsForAnAppThatCanListen() throws {
        try executable("app", "#!/bin/sh\nexit 2\n")
        let (process, out, _) = try start(["live", "listen"], bin: app)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(process.isRunning, "an old app does not end the monitor")
        try executable("app", "#!/bin/sh\n[ \"$2\" = --help ] || echo \"listening $*\"\n")
        let deadline = Date().addingTimeInterval(10)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "listening live listen\n")
    }

    func testListenEndsWithItsParent() throws {
        try executable("app", "#!/bin/sh\nexit 2\n")
        // The middle shell leaves at once, so the shim is an orphan.
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "\"$1\" live listen >/dev/null 2>&1 & echo $!; /bin/sleep 0.5", "sh", shim]
        process.environment = ["PATH": "\(dir.path)/bin:/usr/bin:/bin", "HOME": dir.path, "PULLPING_BIN": app]
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        let pid = try XCTUnwrap(pid_t(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        let deadline = Date().addingTimeInterval(5)
        while kill(pid, 0) == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertNotEqual(kill(pid, 0), 0)
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
}
