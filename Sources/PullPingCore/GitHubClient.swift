import Foundation

/// The HTTP seam: URLSession in the app, scripted responses in tests. Also used by `DeviceFlow` and `Ntfy`.
public protocol GraphQLTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: GraphQLTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public struct Viewer: Sendable, Equatable {
    public var login: String
    public var avatarURL: URL?
    /// `X-OAuth-Scopes`; nil for fine-grained and GitHub App tokens, which have permissions instead.
    public var scopes: [String]?
    /// `.ok`, or `.missingScope("repo")` when a classic or OAuth token has neither `repo` nor `public_repo`.
    public var status: AccountStatus
}

/// One client per poll: it sums the GraphQL cost and keeps the last rate limit and scopes, plus a partial-data warning.
/// Throws `AccountStatus`.
public final class GitHubClient {
    public static let endpoint = URL(string: "https://api.github.com/graphql")!
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    let transport: GraphQLTransport
    let token: String
    public private(set) var cost = 0
    public private(set) var rateLimit: RateLimit?
    /// GitHub returned data plus errors (SAML, missing access): the data is used, this status is shown.
    public internal(set) var warning: AccountStatus?
    /// The last answer left out the team of a review request: that needs Members: Read (`fillTeams` asks elsewhere).
    private(set) var teamsRefused = false
    public private(set) var scopes: [String]?
    /// Repository → its default branch, asked once per poll (`fillCommitDetails`).
    var defaultBranches: [String: String?] = [:]
    /// REST calls that failed in this poll (`maxOutages`).
    var outages = 0
    /// Pull requests a refresh left out until the next poll, and those that waited long enough (`fillCommitDetails`).
    var held: Set<String> = [], overdue: Set<String> = []

    public init(transport: GraphQLTransport, token: String) {
        self.transport = transport
        self.token = token
    }

    public func me() async throws -> Viewer {
        let data: MeData = try await run(GraphQL.me)
        let scopes = Self.hasScopes(token: token) ? scopes : nil
        return Viewer(login: data.viewer.login, avatarURL: data.viewer.avatarUrl, scopes: scopes, status: Self.scopeStatus(scopes) ?? .ok)
    }

    /// An account or organization where a GitHub App is installed; a suspended installation gives no access.
    public struct Installation: Sendable, Equatable {
        public var owner: String
        public var suspended: Bool
    }

    /// Where the GitHub App of this token is installed. None: it sees only public repositories. Throws when GitHub doesn't tell (all).
    public func installations() async throws -> [Installation] {
        struct Reply: Decodable {
            struct Item: Decodable {
                struct Account: Decodable { var login: String?, slug: String? }  // an enterprise has no login
                var account: Account?, suspended_at: String?
            }
            var installations: [Item]
        }
        // Not from the cache, where GitHub's answer may stay for a minute: the user comes back right after installing it.
        var request = URLRequest(url: URL(string: "https://api.github.com/user/installations?per_page=100")!, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, http) = try await send(request)
        guard http.statusCode == 200, let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw Self.status(http, errors: [], hasData: false) ?? .failed("HTTP \(http.statusCode)")
        }
        if http.value(forHTTPHeaderField: "X-GitHub-SSO") != nil { throw AccountStatus.ssoRequired }  // some were left out
        return reply.installations.map { Installation(owner: $0.account?.login ?? $0.account?.slug ?? "an enterprise", suspended: $0.suspended_at != nil) }
            .sorted { $0.owner < $1.owner }
    }

    /// A GraphQL POST with this client's token.
    func request(_ query: String, _ variables: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        return request
    }

    /// Wait before the one retry of a 502/503/504 (GitHub's transient gateway errors); tests set 0.
    nonisolated(unsafe) static var retryDelay: Duration = .seconds(3)

    /// Sends it, once more after a transient gateway error.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var data: Data, http: HTTPURLResponse
        do { (data, http) = try await transport.send(request) } catch { throw Self.status(for: error) }
        if [502, 503, 504].contains(http.statusCode) {
            try? await Task.sleep(for: Self.retryDelay)
            do { (data, http) = try await transport.send(request) } catch { throw Self.status(for: error) }
        }
        return (data, http)
    }

    func run<T: Decodable>(_ query: String, _ variables: [String: Any] = [:]) async throws -> T {
        let (data, http) = try await send(request(query, variables))
        scopes = Self.scopes(http)
        let decoded = Result { try Self.decoder.decode(GraphQLResponse<T>.self, from: data) }
        let ok = (200..<300).contains(http.statusCode)
        if case .failure(let error) = decoded, ok { throw AccountStatus.failed("Unexpected response: \(error)") }
        let body = try? decoded.get()
        let status = Self.status(http, errors: body?.errors ?? [], hasData: body?.data != nil)
        guard let payload = body?.data, ok else { throw status ?? .failed("HTTP \(http.statusCode)") }
        if let limit = (try? Self.decoder.decode(GraphQLResponse<RateLimitHolder>.self, from: data))?.data?.rateLimit {
            cost += limit.cost
            rateLimit = limit
        }
        if let status { warning = status }
        teamsRefused = body?.errors?.contains { $0.message.contains("Resource not accessible") && $0.path?.contains("requestedReviewer") == true } ?? false
        return payload
    }

    /// Fields a refresh can do without. Commits and the default branch need Contents: Read on a private repository
    /// (`fillCommitDetails` asks elsewhere), and the team of a review request Members: Read (`fillTeams`).
    /// `workflowRun` only tells replaced checks apart: without it GitHub's own CI state is used.
    static let spared: Set<String> = ["commits", "commit", "afterCommit", "defaultBranchRef", "requestedReviewer", "workflowRun"]

    /// Maps an HTTP response and its GraphQL errors; nil = fine (partial data with unknown errors is used as is).
    public static func status(_ http: HTTPURLResponse, errors: [GraphQLError], hasData: Bool) -> AccountStatus? {
        let header = { http.value(forHTTPHeaderField: $0) }
        let resetAt = header("x-ratelimit-reset").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? Date().addingTimeInterval(60)
        if http.statusCode == 401 { return .badToken }
        if ([403, 429].contains(http.statusCode) && header("x-ratelimit-remaining") == "0") || errors.contains(where: { $0.type == "RATE_LIMITED" }) {
            return .rateLimited(resetAt: resetAt)
        }
        if errors.contains(where: { $0.message.contains("SAML") }) { return .ssoRequired }
        if errors.contains(where: { $0.message.contains("Resource not accessible") && spared.isDisjoint(with: $0.path ?? []) }) { return .missingPermission("") }
        if !(200..<300).contains(http.statusCode) { return .failed("HTTP \(http.statusCode)") }
        if !hasData { return .failed(errors.first?.message ?? "Empty response") }
        return nil
    }

    public static func status(for error: Error) -> AccountStatus {
        if let status = error as? AccountStatus { return status }
        let offline: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .networkConnectionLost, .timedOut]
        if let error = error as? URLError, offline.contains(error.code) { return .offline }
        return .failed(error.localizedDescription)
    }

    /// Classic and OAuth tokens list their scopes; fine-grained tokens send no header (nil).
    public static func scopes(_ http: HTTPURLResponse) -> [String]? {
        http.value(forHTTPHeaderField: "X-OAuth-Scopes").map {
            $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// GitHub App user (`ghu_`) and installation (`ghs_`) tokens have permissions, not scopes: GitHub still sends an
    /// empty `X-OAuth-Scopes` header for them. Fine-grained tokens send none.
    public static func hasScopes(token: String) -> Bool {
        !(token.hasPrefix("ghu_") || token.hasPrefix("ghs_"))
    }

    public static func scopeStatus(_ scopes: [String]?) -> AccountStatus? {
        guard let scopes, !scopes.contains("repo"), !scopes.contains("public_repo") else { return nil }
        return .missingScope("repo")
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
