import XCTest
@testable import PullPingCore

/// A check cancelled because a newer run of its workflow replaced it: GitHub's rollup says FAILURE, the checks say otherwise.
final class CancelledChecksTests: XCTestCase {
    /// A check of run `number`; `conclusion` nil = still going. `over`: its whole run ended. It ran `ran` seconds from `at`.
    private func check(_ name: String, _ conclusion: String?, run number: Int, workflow: String = "CI", event: String = "pull_request",
                       over: Bool = true, at: Double = 0, ran: Double = 10) -> String {
        let result = conclusion.map { "\"\($0)\"" } ?? "null", end = conclusion == nil ? "null" : "\"\(iso(t0.addingTimeInterval(at + ran)))\""
        return #"{ "__typename": "CheckRun", "name": "\#(name)", "conclusion": \#(result), "startedAt": "\#(iso(t0.addingTimeInterval(at)))", "completedAt": \#(end), "checkSuite": { "status": "\#(over && conclusion != nil ? "COMPLETED" : "IN_PROGRESS")", "workflowRun": { "runNumber": \#(number), "event": "\#(event)", "workflow": { "id": "\#(workflow)" } } } }"#
    }

    private func node(_ checks: [String], ci: String = "FAILURE", total: Int? = nil) -> String {
        prNode("PR_1", number: 1, updatedAt: t0, ci: ci).replacingOccurrences(
            of: #""contexts": { "nodes": [] }"#, with: #""contexts": { "totalCount": \#(total ?? checks.count), "nodes": [\#(checks.joined(separator: ","))] }"#)
    }

    private func snapshot(_ checks: [String], total: Int? = nil, after seconds: Double = 3600) throws -> PRSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return GitHubClient.snapshot(try decoder.decode(RawPR.self, from: Data(node(checks, total: total).utf8)), now: t0.addingTimeInterval(seconds))
    }

    func testReplacedCheckIsNotAFailure() throws {
        let checks = [check("build", "CANCELLED", run: 1), check("build", "CANCELLED", run: 2), check("build", "SUCCESS", run: 3)]
        for order in [checks, checks.reversed()] {
            let s = try snapshot(order)
            XCTAssertEqual(s.ci, .success)
            XCTAssertEqual(s.checks.map(\.state), [.success], "the cancelled ones are not listed")
        }
    }

    /// Two runs created at once: run 1 went on after run 2 was cancelled.
    func testLowerRunNumberCanReplace() throws {
        XCTAssertEqual(try snapshot([check("build", "CANCELLED", run: 2), check("build", "SUCCESS", run: 1, at: 20)]).ci, .success)
    }

    /// Until the newer run is over: a job that `needs` others gets its check late.
    func testCancelledCheckIsPendingWhileItCanBeReplaced() throws {
        let cancelled = check("build", "CANCELLED", run: 1)
        for (checks, why) in [([cancelled, check("build", nil, run: 2)], "running again"), ([cancelled, check("lint", nil, run: 2)], "build needs lint"),
                              ([cancelled, check("lint", "SUCCESS", run: 2, over: false)], "between two jobs of the newer run"),
                              ([check("build", "CANCELLED", run: 2), check("build", nil, run: 1)], "the lower number goes on")] {
            let s = try snapshot(checks)
            XCTAssertEqual(s.ci, .pending, why)
            XCTAssertFalse(s.checks.contains { $0.state == .failure }, why)
        }
        // Its own run is over: the newer one may have no checks yet, counted from the last check of the cancelled run.
        let report = check("report", "SUCCESS", run: 1, at: 10, ran: 400)
        XCTAssertEqual(try snapshot([cancelled], after: 60).ci, .pending)
        XCTAssertEqual(try snapshot([cancelled], after: 200).ci, .failure)
        XCTAssertEqual(try snapshot([cancelled, report], after: 450).ci, .pending)
        // Its own run goes on: being cancelled, or the check timed out and the rest waits for hours.
        let going = [check("build", "CANCELLED", run: 1, over: false), check("test", nil, run: 1)]
        XCTAssertEqual(try snapshot(going, after: 300).ci, .pending)
        XCTAssertEqual(try snapshot(going, after: 1000).ci, .failure)
    }

    /// The failed check is named, not the one waited for.
    func testRealFailureNextToAWaitingCheck() throws {
        let s = try snapshot([check("build", "CANCELLED", run: 1), check("lint", "FAILURE", run: 2, over: false), check("test", nil, run: 2)])
        XCTAssertEqual(s.ci, .failure)
        XCTAssertEqual(s.checks.filter { $0.state == .failure }.map(\.name), ["lint"])
    }

    func testRealFailuresStay() throws {
        XCTAssertEqual(try snapshot([check("build", "CANCELLED", run: 1), check("build", "FAILURE", run: 2)]).ci, .failure)
        XCTAssertEqual(try snapshot([check("build", "CANCELLED", run: 1), check("build", "SUCCESS", run: 2), check("lint", "FAILURE", run: 2)]).ci, .failure)
        XCTAssertEqual(try snapshot([check("lint", "CANCELLED", run: 1), check("lint", "SUCCESS", run: 2), check("build", "FAILURE", run: 1), check("build", "SUCCESS", run: 2)]).ci,
                       .failure, "only a cancelled check is dropped")
        let status = #"{ "__typename": "StatusContext", "context": "deploy", "state": "FAILURE" }"#
        XCTAssertEqual(try snapshot([check("build", "CANCELLED", run: 1), check("build", "SUCCESS", run: 2), status]).ci, .failure)
    }

    /// Cancelled for its own reasons (by hand, no runner): nothing replaced it.
    func testCancelledCheckThatWasNotReplacedStays() throws {
        let cancelled = check("build", "CANCELLED", run: 5)
        for (other, why) in [(check("build", "SUCCESS", run: 4), "an older run"), (check("build", "SUCCESS", run: 9, workflow: "Docs"), "another workflow"),
                             (check("build", nil, run: 9, workflow: "Docs"), "another workflow, still going"),
                             (check("build", "SUCCESS", run: 6, event: "push"), "another trigger"), (check("lint", "SUCCESS", run: 6), "the newer run lacks it"),
                             (check("build", "CANCELLED", run: 6), "cancelled again"),
                             (#"{ "__typename": "CheckRun", "name": "build", "conclusion": "SUCCESS", "checkSuite": { "workflowRun": null } }"#, "run unknown")] {
            let s = try snapshot([cancelled, other])
            XCTAssertEqual(s.ci, .failure, why)
            XCTAssertEqual(s.checks.count, 2, why)
        }
    }

    func testSkippedReplacesOnlyACheckThatNeverStarted() throws {
        let never = check("deploy", "CANCELLED", run: 1, ran: 0), skipped = check("deploy", "SKIPPED", run: 2), build = check("build", "SUCCESS", run: 2)
        XCTAssertEqual(try snapshot([never, skipped, build]).ci, .success)
        XCTAssertEqual(try snapshot([never, skipped]).ci, .failure, "the newer run was skipped as a whole")
        XCTAssertEqual(try snapshot([check("deploy", "CANCELLED", run: 1), skipped, build]).ci, .failure, "it was stopped halfway")
    }

    func testIncompleteListKeepsGitHubsState() throws {
        let checks = [check("build", "CANCELLED", run: 1), check("build", "SUCCESS", run: 2)]
        for s in [try snapshot(checks, total: 101), try snapshot(checks + ["null"]), try snapshot(checks + [check("old", "STALE", run: 1)])] {
            XCTAssertEqual(s.ci, .failure, "a check that was not read may have failed")
            XCTAssertEqual(s.checks.prefix(2).map(\.state), [.failure, .success])
        }
    }

    /// `build` needs `lint`. GitHub does not bump `updatedAt` for checks, so the state must stay pending until the newer run ends.
    func testPollerFollowsTheNewerRunToItsEnd() async throws {
        let github = FakeGitHub(), clock = Clock(), store = StateStore(url: nil), account = Account(login: "dana")
        let poller = Poller(transport: github.transport, tokenProvider: { _ in "test-token" }, state: store, settings: { AppSettings() }, now: { clock.now })
        github.involved = ["PR_1"]
        let old = [check("lint", "SUCCESS", run: 1), check("build", "CANCELLED", run: 1)]
        var kinds: [EventKind] = [], states: [CIState?] = []
        for (step, reply) in [node([check("lint", "SUCCESS", run: 1), check("build", nil, run: 1)], ci: "PENDING"), node(old + [check("lint", nil, run: 2)]),
                              node(old + [check("lint", "SUCCESS", run: 2, over: false)]),
                              node(old + [check("lint", "SUCCESS", run: 2), check("build", "SUCCESS", run: 2)])].enumerated() {
            clock.now = t0.addingTimeInterval(Double(step) * 180)
            github.prs["PR_1"] = .init(updatedAt: t0, node: reply)
            kinds += await poller.pollAll(accounts: [account], reason: .timer).events.map(\.kind)
            states.append(store.state.prs["PR_1"]?.ci)
        }
        XCTAssertEqual(states, [.pending, .pending, .pending, .success])
        XCTAssertEqual(kinds, [.ciPassed])
    }

    func testRefusedWorkflowRunIsNotAMissingPermission() {
        let http = HTTPURLResponse(url: URL(string: "https://api.github.com/graphql")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let refused = GraphQLError(type: "FORBIDDEN", message: "Resource not accessible by integration",
                                   path: ["nodes", "statusCheckRollup", "contexts", "nodes", "checkSuite", "workflowRun"])
        XCTAssertNil(GitHubClient.status(http, errors: [refused], hasData: true))
    }
}
