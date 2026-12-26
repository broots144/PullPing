import Foundation

/// Query text sent to `POST https://api.github.com/graphql`, validated against the live API.
enum GraphQL {
    static let me = "query Me { viewer { login avatarUrl } rateLimit { cost remaining resetAt } }"

    /// One search per request, run one after another: GitHub runs aliased searches in sequence within its 10 s query limit,
    /// so five in one query went past 10 s at busy hours (HTTP 502) while each one alone takes about 2 s.
    static let discover = """
    query Discover($q: String!) {
      viewer { login }
      search(query: $q, type: ISSUE, first: 100) { issueCount pageInfo { hasNextPage endCursor } nodes { ... on PullRequest { id updatedAt } ... on Issue { id updatedAt } } }
      rateLimit { cost remaining resetAt }
    }
    """

    static let page = """
    query Page($q: String!, $after: String) {
      search(query: $q, type: ISSUE, first: 100, after: $after) { pageInfo { hasNextPage endCursor } nodes { ... on PullRequest { id updatedAt } ... on Issue { id updatedAt } } }
      rateLimit { cost remaining resetAt }
    }
    """

    /// `issueState`: `IssueState` and `PullRequestState` are different enums, so one response key can't hold both.
    static let stamps = "query Stamps($ids: [ID!]!) { nodes(ids: $ids) { ... on PullRequest { id updatedAt state } ... on Issue { id updatedAt issueState: state } } rateLimit { cost remaining resetAt } }"

    static let refresh = """
    query Refresh($ids: [ID!]!, $since: DateTime, $after: String) {
      nodes(ids: $ids) {
        __typename
        ... on PullRequest {
          id number title url isDraft state merged mergedAt closedAt updatedAt createdAt headRefOid headRefName baseRefName body
          reviewDecision mergeStateStatus isInMergeQueue autoMergeRequest { enabledAt }
          author { __typename login avatarUrl }
          repository { nameWithOwner url isPrivate defaultBranchRef { name } }
          assignees(first: 10) { nodes { login } }
          reviewRequests(first: 20) { nodes { requestedReviewer { __typename ... on User { login } ... on Team { slug name } } } }
          latestReviews(first: 20) { nodes { author { login } state submittedAt url commit { oid } } }
          latestOpinionatedReviews(first: 20) { nodes { fullDatabaseId author { login } state submittedAt commit { oid } } }
          viewerLatestReview { fullDatabaseId author { login } state submittedAt commit { oid } }
          commits(last: 1) { totalCount nodes { commit { oid committedDate author { user { login } name } } } }
          statusCheckRollup { state contexts(first: 100) { totalCount nodes { __typename
            ... on CheckRun { name conclusion status detailsUrl startedAt completedAt checkSuite { status workflowRun { runNumber event workflow { id } } } }
            ... on StatusContext { context state targetUrl createdAt } } } }
          timelineItems(first: 50, since: $since, after: $after, itemTypes: [ISSUE_COMMENT, PULL_REQUEST_REVIEW, READY_FOR_REVIEW_EVENT, CONVERT_TO_DRAFT_EVENT, MERGED_EVENT, CLOSED_EVENT, REOPENED_EVENT, HEAD_REF_FORCE_PUSHED_EVENT, REVIEW_DISMISSED_EVENT, RENAMED_TITLE_EVENT, LABELED_EVENT, UNLABELED_EVENT]) {
            pageInfo { hasNextPage endCursor }
            nodes { __typename
              ... on IssueComment { id createdAt url body author { __typename login } }
              ... on PullRequestReview { id submittedAt url body state author { __typename login } comments(first: 1) { totalCount nodes { body path } } }
              ... on ReadyForReviewEvent { id createdAt actor { __typename login } }
              ... on ConvertToDraftEvent { id createdAt actor { __typename login } }
              ... on MergedEvent { id createdAt actor { __typename login } }
              ... on ClosedEvent { id createdAt actor { __typename login } }
              ... on ReopenedEvent { id createdAt actor { __typename login } }
              ... on HeadRefForcePushedEvent { id createdAt actor { __typename login } afterCommit { abbreviatedOid } }
              ... on ReviewDismissedEvent { id createdAt actor { __typename login } }
              ... on RenamedTitleEvent { id createdAt actor { __typename login } currentTitle }
              ... on LabeledEvent { id createdAt actor { __typename login } label { name } }
              ... on UnlabeledEvent { id createdAt actor { __typename login } label { name } }
            }
          }
        }
        ... on Issue {
          id number title url issueState: state stateReason closedAt updatedAt createdAt body
          author { __typename login avatarUrl }
          repository { nameWithOwner url isPrivate }
          assignees(first: 10) { nodes { login } }
          timelineItems(first: 50, since: $since, after: $after, itemTypes: [ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, RENAMED_TITLE_EVENT, LABELED_EVENT, UNLABELED_EVENT]) {
            pageInfo { hasNextPage endCursor }
            nodes { __typename
              ... on IssueComment { id createdAt url body author { __typename login } }
              ... on ClosedEvent { id createdAt actor { __typename login } stateReason }
              ... on ReopenedEvent { id createdAt actor { __typename login } }
              ... on RenamedTitleEvent { id createdAt actor { __typename login } currentTitle }
              ... on LabeledEvent { id createdAt actor { __typename login } label { name } }
              ... on UnlabeledEvent { id createdAt actor { __typename login } label { name } }
            }
          }
        }
      }
      rateLimit { cost remaining resetAt }
    }
    """

    /// `refs` by owner, name and number (`$o0 $n0 $k0`, …), aliased `i0`, `i1`, …: a pull request or an issue, or a discussion, for
    /// `SessionCleanup`. A repository or number that isn't there (or not visible to the token) is null with a NOT_FOUND
    /// error beside the data. No rateLimit: the data decodes as one dictionary of aliases.
    static func items(_ refs: [PRRef]) -> String {
        let variables = refs.indices.map { "$o\($0): String!, $n\($0): String!, $k\($0): Int!" }.joined(separator: ", ")
        let fields = refs.indices.map {
            "i\($0): repository(owner: $o\($0), name: $n\($0)) { " + (refs[$0].discussion == true ? "discussion(number: $k\($0)) { closed closedAt }"
                : "issueOrPullRequest(number: $k\($0)) { ... on PullRequest { state closedAt mergedAt } ... on Issue { issueState: state closedAt } }") + " }"
        }
        return "query Items(\(variables)) {\n" + fields.joined(separator: "\n") + "\n}"
    }
}

public struct RateLimit: Codable, Sendable, Equatable {
    public var cost: Int
    public var remaining: Int
    public var resetAt: Date
}

public struct GraphQLError: Decodable, Sendable, Equatable {
    public var type: String?
    public var message: String
    /// The field names of the error's path, list indexes dropped (`nodes.commits.nodes`).
    public var path: [String]? = nil

    enum CodingKeys: String, CodingKey { case type, message, path }
    struct PathElement: Decodable {
        var name: String?
        init(from decoder: Decoder) throws { name = try? decoder.singleValueContainer().decode(String.self) }
    }
}

extension GraphQLError {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        message = try container.decode(String.self, forKey: .message)
        path = (try? container.decodeIfPresent([PathElement].self, forKey: .path))?.compactMap(\.name)  // only picks a label
    }
}

struct GraphQLResponse<T: Decodable>: Decodable {
    var data: T?
    var errors: [GraphQLError]?
}

struct RateLimitHolder: Decodable { var rateLimit: RateLimit? }

/// A GraphQL connection; list items are nullable in the schema.
struct Nodes<T: Decodable>: Decodable {
    var nodes: [T?]?
    var totalCount: Int?  // where asked for
    var items: [T] { nodes?.compactMap { $0 } ?? [] }
}

struct Login: Decodable {
    var login: String
    /// "User", "Bot", "Organization"…; asked only where a bot's action matters (`AppSettings.ignoreBots`), nil elsewhere.
    var __typename: String?
    var isBot: Bool { __typename == "Bot" }
}

struct MeData: Decodable {
    struct Viewer: Decodable { var login: String; var avatarUrl: URL? }
    var viewer: Viewer
}

struct PageInfo: Decodable {
    var hasNextPage: Bool
    var endCursor: String?
}

struct StampNode: Decodable {
    var id: String
    var updatedAt: Date
    var state: String?
    var issueState: String?
}

struct SearchResult: Decodable {
    var issueCount: Int?
    var pageInfo: PageInfo
    var nodes: [StampNode?]?
    var items: [StampNode] { nodes?.compactMap { $0 } ?? [] }
}

struct DiscoverData: Decodable {
    var viewer: Login
    var search: SearchResult
}

struct PageData: Decodable { var search: SearchResult }

/// `nodes(ids:)`: same order as the ids, `null` for a deleted or inaccessible node.
struct NodesData<T: Decodable>: Decodable { var nodes: [T?] }

struct RawPR: Decodable {
    struct Repo: Decodable {
        struct Branch: Decodable { var name: String }
        var nameWithOwner: String
        var defaultBranchRef: Branch?
    }
    struct Requested: Decodable {
        struct Reviewer: Decodable { var login: String?; var slug: String? }
        var requestedReviewer: Reviewer?
    }
    struct Review: Decodable {
        struct Commit: Decodable { var oid: String }
        var author: Login?; var state: String; var submittedAt: Date?; var commit: Commit?
        var fullDatabaseId: String?  // its number in the REST API; where asked for
    }
    struct AutoMergeRequest: Decodable { var enabledAt: Date? }
    struct CommitNode: Decodable { var commit: Commit }
    struct Commit: Decodable {
        struct Author: Decodable { var user: Login?; var name: String? }
        var oid: String
        var author: Author?
    }
    struct Rollup: Decodable { var state: String; var contexts: Nodes<Context> }
    struct Context: Decodable {
        /// `workflowRun`: GitHub Actions only.
        struct Suite: Decodable { var status: String?; var workflowRun: WorkflowRun? }
        struct WorkflowRun: Decodable {
            struct Workflow: Decodable { var id: String }
            var runNumber: Int, event: String, workflow: Workflow
        }
        var __typename: String
        var name: String?, conclusion: String?, detailsUrl: String?, startedAt: Date?, completedAt: Date?, checkSuite: Suite?  // CheckRun
        var context: String?, state: String?, targetUrl: String?, createdAt: Date?  // StatusContext
    }
    struct Timeline: Decodable {
        var pageInfo: PageInfo
        var nodes: [Item?]?
    }
    struct Item: Decodable {
        struct Comments: Decodable {
            struct Comment: Decodable { var body: String; var path: String? }
            var totalCount: Int
            var nodes: [Comment?]?
        }
        struct AfterCommit: Decodable { var abbreviatedOid: String }
        struct Label: Decodable { var name: String }
        var __typename: String
        var id: String?
        var createdAt: Date?
        var submittedAt: Date?
        var url: String?
        var body: String?
        var state: String?
        var author: Login?
        var actor: Login?
        var comments: Comments?
        var afterCommit: AfterCommit?
        var currentTitle: String?
        var label: Label?
        var stateReason: String?  // ClosedEvent, issues only
    }

    /// "PullRequest" or "Issue"; optional so older fixtures without it read as pull requests.
    var __typename: String?
    var id: String
    var number: Int
    var title: String
    var url: URL
    // Pull request only: nil on an Issue node.
    var isDraft: Bool?
    var state: String?
    var merged: Bool?
    var mergedAt: Date?
    var closedAt: Date?
    var updatedAt: Date
    var headRefOid: String?
    var headRefName: String?
    var baseRefName: String?
    var body: String
    var reviewDecision: String?
    var mergeStateStatus: String?
    var author: Login?
    var repository: Repo
    var assignees: Nodes<Login>
    var reviewRequests: Nodes<Requested>?
    var latestReviews: Nodes<Review>?
    /// Latest APPROVED / CHANGES_REQUESTED per reviewer: a later comment-only review doesn't replace it, a dismissed one drops out.
    var latestOpinionatedReviews: Nodes<Review>?
    var viewerLatestReview: Review?
    var isInMergeQueue: Bool?
    var autoMergeRequest: AutoMergeRequest?
    var commits: Nodes<CommitNode>?
    /// Read from the pull request, not its commit: commits on private repositories need Contents: Read.
    var statusCheckRollup: Rollup?
    var timelineItems: Timeline
    // Issue only.
    var issueState: String?
    var stateReason: String?
    var createdAt: Date?
}
