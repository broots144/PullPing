import XCTest
@testable import PullPingCore

final class GitHubClientTests: XCTestCase {
    func response(_ code: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(url: GitHubClient.endpoint, statusCode: code, httpVersion: nil, headerFields: headers)!
    }

    func testErrorMapping() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(GitHubClient.status(response(401), errors: [], hasData: false), .badToken)
        XCTAssertEqual(GitHubClient.status(response(403, ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "1800000000"]), errors: [], hasData: false),
                       .rateLimited(resetAt: reset))
        XCTAssertEqual(GitHubClient.status(response(200, ["x-ratelimit-reset": "1800000000"]), errors: [GraphQLError(type: "RATE_LIMITED", message: "API rate limit exceeded")], hasData: false),
                       .rateLimited(resetAt: reset))
        XCTAssertEqual(GitHubClient.status(response(403), errors: [], hasData: false), .failed("HTTP 403"))  // not a rate limit
        XCTAssertEqual(GitHubClient.status(response(200), errors: [GraphQLError(type: "FORBIDDEN", message: "Resource protected by organization SAML enforcement.")], hasData: true),
                       .ssoRequired)
        // GitHub App and fine-grained tokens: a permission the token lacks, not a scope. Commits need Contents: Read.
        XCTAssertEqual(GitHubClient.status(response(200), errors: [GraphQLError(type: "FORBIDDEN", message: "Resource not accessible by integration", path: ["nodes", "commits", "nodes"])], hasData: true),
                       .missingPermission("Contents"))
        XCTAssertEqual(GitHubClient.status(response(200), errors: [GraphQLError(type: "FORBIDDEN", message: "Resource not accessible by personal access token")], hasData: true),
                       .missingPermission(""))
        // CI is below the commit, but Contents does not cover it. A named permission wins over an unnamed one.
        let ci = GraphQLError(type: "FORBIDDEN", message: "Resource not accessible by personal access token", path: ["nodes", "commits", "nodes", "commit", "statusCheckRollup"])
        let commit = GraphQLError(type: "FORBIDDEN", message: "Resource not accessible by personal access token", path: ["nodes", "commits", "nodes", "commit"])
        XCTAssertEqual(GitHubClient.status(response(200), errors: [ci], hasData: true), .missingPermission(""))
        XCTAssertEqual(GitHubClient.status(response(200), errors: [ci, commit], hasData: true), .missingPermission("Contents"))
        XCTAssertEqual(GitHubClient.status(response(502), errors: [], hasData: false), .failed("HTTP 502"))
        XCTAssertEqual(GitHubClient.status(response(200), errors: [GraphQLError(type: "SOMETHING", message: "Boom")], hasData: false), .failed("Boom"))
        XCTAssertNil(GitHubClient.status(response(200), errors: [GraphQLError(type: "NOT_FOUND", message: "Could not resolve")], hasData: true))
        XCTAssertEqual(GitHubClient.status(for: URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(GitHubClient.status(for: URLError(.timedOut)), .offline)
        XCTAssertEqual(GitHubClient.status(for: AccountStatus.badToken), .badToken)
        if case .failed = GitHubClient.status(for: URLError(.badURL)) {} else { XCTFail("badURL should be .failed") }
    }

    func testPermissionWarningAcrossRequests() async throws {
        let denied = "Resource not accessible by integration"
        let contents = #"{"type":"FORBIDDEN","message":"\#(denied)","path":["nodes",0,"commits","nodes",0,"commit"]}"#
        let unnamed = #"{"type":"FORBIDDEN","message":"\#(denied)","path":["nodes",0,"commits","nodes",0,"commit","statusCheckRollup"]}"#
        let sso = #"{"type":"FORBIDDEN","message":"Resource protected by organization SAML enforcement."}"#
        let namedWarning = AccountStatus.missingPermission("Contents")
        let sequences: [[(error: String, warning: AccountStatus)]] = [
            [(contents, namedWarning), (unnamed, namedWarning)],
            [(unnamed, .missingPermission("")), (contents, namedWarning), (sso, .ssoRequired)]
        ]

        for sequence in sequences {
            var replies = sequence.makeIterator()
            let transport = FakeTransport { _ in
                let reply = try XCTUnwrap(replies.next())
                let body = #"{"data":{"nodes":[null]},"errors":[\#(reply.error)]}"#
                return (200, [:], Data(body.utf8))
            }
            let client = GitHubClient(transport: transport, token: "t")
            for step in sequence {
                _ = try await client.refresh(["PR_1"], since: nil)
                XCTAssertEqual(client.warning, step.warning, step.error)
            }
        }
    }

    func testRetriesGatewayErrorOnce() async throws {
        GitHubClient.retryDelay = .zero
        let body = #"{"data":{"viewer":{"login":"me","avatarUrl":"https://example.com/a.png"}}}"#
        var first = true  // the fake transport calls its handler serially
        let flaky = FakeTransport { _ in
            defer { first = false }
            return first ? (502, [:], Data()) : (200, [:], Data(body.utf8))
        }
        let viewer = try await GitHubClient(transport: flaky, token: "t").me()
        XCTAssertEqual(viewer.login, "me")
        XCTAssertEqual(flaky.requests.count, 2)
        let down = FakeTransport { _ in (502, [:], Data()) }
        do { _ = try await GitHubClient(transport: down, token: "t").me(); XCTFail("expected failure") } catch {
            XCTAssertEqual(error as? AccountStatus, .failed("HTTP 502"))
        }
        XCTAssertEqual(down.requests.count, 2)
    }

    func testClientThrowsMappedStatus() async {
        let client = GitHubClient(transport: FakeTransport { _ in (401, [:], Data(#"{"message":"Bad credentials"}"#.utf8)) }, token: "t")
        do {
            _ = try await client.me()
            XCTFail("expected badToken")
        } catch {
            XCTAssertEqual(error as? AccountStatus, .badToken)
        }
        let offline = GitHubClient(transport: FakeTransport { _ in throw URLError(.networkConnectionLost) }, token: "t")
        do {
            _ = try await offline.discover()
            XCTFail("expected offline")
        } catch {
            XCTAssertEqual(error as? AccountStatus, .offline)
        }
    }

    func testScopes() async throws {
        XCTAssertEqual(GitHubClient.scopes(response(200, ["X-OAuth-Scopes": "repo, read:org"])), ["repo", "read:org"])
        XCTAssertEqual(GitHubClient.scopes(response(200, ["X-OAuth-Scopes": ""])), [])
        XCTAssertNil(GitHubClient.scopes(response(200)))
        XCTAssertEqual(GitHubClient.scopeStatus(["read:org"]), .missingScope("repo"))
        XCTAssertEqual(GitHubClient.scopeStatus([]), .missingScope("repo"))
        XCTAssertNil(GitHubClient.scopeStatus(["public_repo"]))
        XCTAssertNil(GitHubClient.scopeStatus(nil))  // fine-grained token

        let body = #"{"data":{"viewer":{"login":"dana","avatarUrl":"https://avatars.githubusercontent.com/u/1"},"rateLimit":{"cost":1,"remaining":4999,"resetAt":"2026-10-29T11:00:00Z"}}}"#
        let client = GitHubClient(transport: FakeTransport { _ in (200, ["X-OAuth-Scopes": "gist, read:org"], Data(body.utf8)) }, token: "t")
        let viewer = try await client.me()
        XCTAssertEqual(viewer.login, "dana")
        XCTAssertEqual(viewer.scopes, ["gist", "read:org"])
        XCTAssertEqual(viewer.status, .missingScope("repo"))

        // A GitHub App user or installation token gets an empty X-OAuth-Scopes header: it has no scopes to miss.
        for token in ["ghu_abc", "ghs_abc"] {
            let app = GitHubClient(transport: FakeTransport { _ in (200, ["X-OAuth-Scopes": ""], Data(body.utf8)) }, token: token)
            let appViewer = try await app.me()
            XCTAssertEqual(appViewer.status, .ok, token)
            XCTAssertNil(appViewer.scopes, token)
        }
    }

    func testErrorPathDecoding() throws {
        let json = #"{"data":null,"errors":[{"type":"FORBIDDEN","path":["nodes",9,"commits","nodes",0],"message":"Resource not accessible by integration"},{"message":"Boom"}]}"#
        let decoded = try GitHubClient.decoder.decode(GraphQLResponse<RateLimitHolder>.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.errors?.first?.path, ["nodes", "commits", "nodes"])
        XCTAssertNil(decoded.errors?.last?.path)
    }

    func testBatching() async throws {
        XCTAssertEqual([Int](0..<45).chunked(20).map(\.count), [20, 20, 5])
        XCTAssertTrue([Int]().chunked(20).isEmpty)
        let transport = FakeTransport { request in
            let ids = FakeTransport.operation(request).variables["ids"] as! [String]
            let nodes = ids.map { _ in "null" }.joined(separator: ",")
            return (200, [:], Data(#"{"data":{"nodes":[\#(nodes)]}}"#.utf8))
        }
        let (stamps, dropped) = try await GitHubClient(transport: transport, token: "t").stamps((0..<250).map { "PR_\($0)" })
        XCTAssertTrue(stamps.isEmpty)
        XCTAssertEqual(dropped.count, 250)
        XCTAssertEqual(transport.requests.map { (FakeTransport.operation($0).variables["ids"] as! [String]).count }, [100, 100, 50])
        XCTAssertEqual(GitHubClient.refreshBatch, 20)
    }
}
