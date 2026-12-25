import XCTest
@testable import PullPingCore

final class SessionStateTests: XCTestCase {
    func testRegistryKeepsOnlyLiveEntriesOfTheSession() throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: config.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: config) }
        for (pid, id) in [(1, "s"), (2, "s"), (3, "other")] {
            try #"{"pid":\#(pid),"sessionId":"\#(id)","name":"n","status":"busy","messagingSocketPath":"/tmp/\#(pid).sock"}"#
                .write(to: config.appendingPathComponent("sessions/\(pid).json"), atomically: true, encoding: .utf8)
        }
        // By default a process that started after the file was written only reuses the pid of one that crashed.
        let mine = config.appendingPathComponent("sessions/\(getpid()).json")
        try #"{"pid":\#(getpid()),"sessionId":"reused"}"#.write(to: mine, atomically: true, encoding: .utf8)
        XCTAssertEqual(ClaudeSessions.running(sessionID: "reused", env: ["CLAUDE_CONFIG_DIR": config.path, "HOME": config.path]).count, 1)
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: mine.path)
        XCTAssertEqual(ClaudeSessions.running(sessionID: "reused", env: ["CLAUDE_CONFIG_DIR": config.path, "HOME": config.path]).count, 0)
        try FileManager.default.removeItem(at: mine)
        let found = ClaudeSessions.running(sessionID: "s", env: ["CLAUDE_CONFIG_DIR": config.path, "HOME": config.path], isAlive: { $0 != 2 })
        XCTAssertEqual(found.map { [$0.name, $0.socket, $0.status] }, [["n", "/tmp/1.sock", "busy"]])
        XCTAssertEqual(found.map(\.busy), [true])
    }

}
