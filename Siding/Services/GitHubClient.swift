import Foundation
import os

/// GraphQL search で PR 一覧を取得する。ライブラリは使わず URLSession + Codable。
nonisolated struct GitHubClient: Sendable {
    let token: String

    static let myPullRequestsQuery = "is:pr is:open author:@me sort:updated-desc"
    static let reviewRequestedQuery = "is:pr is:open review-requested:@me sort:updated-desc"

    private static let searchDocument = """
    query($q: String!) {
      viewer { login }
      search(query: $q, type: ISSUE, first: 100) {
        nodes {
          ... on PullRequest {
            id
            number
            title
            url
            updatedAt
            isDraft
            repository { nameWithOwner fullDatabaseId }
            author { __typename login }
            totalCommentsCount
            reviewDecision
            reviewRequests(first: 20) { nodes { requestedReviewer { ... on User { login } } } }
          }
        }
      }
    }
    """

    func searchPullRequests(query: String) async throws -> (pullRequests: [PullRequest], rateLimit: RateLimit?) {
        var request = GitHubAPI.request(url: GitHubAPI.graphQLURL, token: token, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(GraphQLRequest(query: Self.searchDocument, variables: ["q": query]))

        let (data, response) = try await GitHubAPI.session.data(for: request)
        Log.network.debug("graphql request token=\(token, privacy: .public)")
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        Log.network.info("POST graphql search status=\(http.statusCode, privacy: .public) query=\(query, privacy: .public) rateLimitRemaining=\(http.value(forHTTPHeaderField: "X-RateLimit-Remaining") ?? "-", privacy: .public)")
        try GitHubError.check(http, body: data)
        return (try await Self.decodeSearch(data), RateLimit(response: http))
    }

    @concurrent
    static func decodeSearch(_ data: Data) async throws -> [PullRequest] {
        try parseSearch(data)
    }

    static func parseSearch(_ data: Data) throws -> [PullRequest] {
        let response = try GitHubAPI.decodeGraphQL(SearchResponse.self, from: data)
        let viewer = response.viewer.login
        return response.search.nodes.compactMap { node -> PullRequest? in
            guard let node, let id = node.id, let number = node.number, let title = node.title,
                  let url = node.url, let updatedAt = node.updatedAt,
                  let repository = node.repository?.nameWithOwner,
                  let repositoryID = node.repository?.fullDatabaseId.flatMap(Int.init) else { return nil }
            return PullRequest(
                id: id, number: number, title: title, url: url, updatedAt: updatedAt,
                isDraft: node.isDraft ?? false, repository: repository, repositoryID: repositoryID,
                authorLogin: node.author?.login, commentCount: node.totalCommentsCount ?? 0,
                reviewDecision: node.reviewDecision.flatMap(ReviewDecision.init(rawValue:)),
                authorIsBot: node.author?.__typename == "Bot",
                isReviewRequestedFromMe: node.reviewRequests?.nodes.contains { $0?.requestedReviewer?.login == viewer } ?? false
            )
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// PR のタイトル・状態・更新時刻を 1 回の GraphQL でまとめて取得する。見つからない PR (消された、見る権限がない) は結果に含めない
    func pullRequestSummaries(_ refs: [PRRef]) async throws -> [PRRef: PRSummary] {
        var seen = Set<PRRef>()
        let refs = refs.filter { seen.insert($0).inserted }
        guard !refs.isEmpty else { return [:] }
        var request = GitHubAPI.request(url: GitHubAPI.graphQLURL, token: token, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.summariesBody(refs)

        let (data, response) = try await GitHubAPI.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        Log.network.info("POST graphql pull request summaries status=\(http.statusCode, privacy: .public) refs=\(refs.map { "\($0.repository)#\($0.number)" }, privacy: .public) rateLimitRemaining=\(http.value(forHTTPHeaderField: "X-RateLimit-Remaining") ?? "-", privacy: .public)")
        try GitHubError.check(http, body: data)
        return try Self.parseSummaries(data, refs: refs)
    }

    /// PR ごとに `p<i>` の別名を付けて並べた query。owner・name・番号は `$o<i>` `$n<i>` `$p<i>` の変数で渡し、query には埋め込まない
    static func summariesBody(_ refs: [PRRef]) throws -> Data {
        let indices = refs.indices
        let parameters = indices.map { "$o\($0): String!, $n\($0): String!, $p\($0): Int!" }.joined(separator: ", ")
        let fields = indices.map { "  p\($0): repository(owner: $o\($0), name: $n\($0)) { pullRequest(number: $p\($0)) { title state url updatedAt } }" }
        var variables: [String: SummaryVariable] = [:]
        for (index, ref) in zip(indices, refs) {
            variables["o\(index)"] = .string(ref.owner)
            variables["n\(index)"] = .string(ref.name)
            variables["p\(index)"] = .int(ref.number)
        }
        let document = "query(\(parameters)) {\n\(fields.joined(separator: "\n"))\n}"
        return try JSONEncoder().encode(GraphQLRequest(query: document, variables: variables))
    }

    /// - Parameter refs: `summariesBody` に渡したものと同じ順
    static func parseSummaries(_ data: Data, refs: [PRRef]) throws -> [PRRef: PRSummary] {
        let response = try GitHubAPI.decodeGraphQL([String: SummaryRepository?].self, from: data, allowsPartial: true)
        var summaries: [PRRef: PRSummary] = [:]
        for (index, ref) in refs.enumerated() {
            guard let node = response["p\(index)"]??.pullRequest else { continue }
            let state: PRState
            switch node.state {
            case "OPEN": state = .open
            case "CLOSED": state = .closed
            case "MERGED": state = .merged
            default: continue
            }
            summaries[ref] = PRSummary(title: node.title, state: state, url: node.url, updatedAt: node.updatedAt)
        }
        return summaries
    }
}

private nonisolated enum SummaryVariable: Encodable, Sendable {
    case string(String)
    case int(Int)

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        }
    }
}

private nonisolated struct SummaryRepository: Decodable, Sendable {
    struct PullRequest: Decodable, Sendable {
        let title: String
        /// OPEN / CLOSED / MERGED
        let state: String
        let url: URL
        let updatedAt: Date
    }
    /// 番号の PR がリポジトリになければ null
    let pullRequest: PullRequest?
}

private nonisolated struct SearchResponse: Decodable, Sendable {
    struct Viewer: Decodable, Sendable { let login: String }
    let viewer: Viewer
    let search: Search
    struct Search: Decodable, Sendable { let nodes: [Node?] }
    struct Node: Decodable, Sendable {
        struct Repository: Decodable, Sendable {
            let nameWithOwner: String
            /// BigInt は JSON では文字列で返る。REST の `repository.id` と同じ値。
            let fullDatabaseId: String?
        }
        struct Author: Decodable, Sendable {
            /// User / Bot / Mannequin など
            let __typename: String?
            let login: String
        }
        struct ReviewRequests: Decodable, Sendable {
            struct Request: Decodable, Sendable {
                /// User 以外 (Team など) は login を取らないので空のオブジェクトになる。見えないチームは null
                struct Reviewer: Decodable, Sendable { let login: String? }
                let requestedReviewer: Reviewer?
            }
            let nodes: [Request?]
        }
        let id: String?
        let number: Int?
        let title: String?
        let url: URL?
        let updatedAt: Date?
        let isDraft: Bool?
        let repository: Repository?
        let author: Author?
        let totalCommentsCount: Int?
        /// 未知の値が増えてもデコードが失敗しないよう文字列で受ける
        let reviewDecision: String?
        let reviewRequests: ReviewRequests?
    }
}
