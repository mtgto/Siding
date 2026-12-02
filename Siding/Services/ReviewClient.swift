import Foundation
import os

/// レビューウィンドウで使う PR のデータを GitHub から取得する。
nonisolated struct ReviewClient: Sendable {
    let token: String

    /// これより大きいファイルは差分を表示しない
    static let maxContentBytes = 1_048_576
    /// files API の上限は 3000 件 (100 件 × 30 ページ)。会話のコメントやレビューも同じだけ取る
    static let maxPages = 30

    // MARK: - API

    func detail(_ ref: PRRef) async throws -> PRDetail {
        let data = try await get("/repos/\(ref.repository)/pulls/\(ref.number)", accept: "application/vnd.github.full+json")
        return try Self.parseDetail(data)
    }

    /// merge base だけが要るので、コミットの一覧は 1 件に絞って応答を小さくする
    func mergeBase(_ ref: PRRef, base: String, head: String) async throws -> String {
        let data = try await get("/repos/\(ref.repository)/compare/\(base)...\(head)", query: ["per_page": "1"])
        return try Self.parseMergeBase(data)
    }

    func compareFiles(_ ref: PRRef, base: String, head: String) async throws -> [FileChange] {
        let data = try await get("/repos/\(ref.repository)/compare/\(base)...\(head)")
        return try Self.parseCompareFiles(data)
    }

    /// 自分が最後に送信したレビューのコミット。レビューがなければ nil
    func lastReviewedCommit(_ ref: PRRef) async throws -> String? {
        let variables = LastReviewVariables(owner: ref.owner, name: ref.name, number: ref.number)
        let data = try await graphQL(LastReviewRequest(query: Self.lastReviewDocument, variables: variables), operation: "lastReviewedCommit")
        return try Self.parseLastReviewedCommit(data)
    }

    func files(_ ref: PRRef) async throws -> [FileChange] {
        try await getPages("/repos/\(ref.repository)/pulls/\(ref.number)/files").flatMap { try Self.parseFiles($0) }
    }

    func conversation(_ ref: PRRef) async throws -> [ConversationItem] {
        async let comments = getPages("/repos/\(ref.repository)/issues/\(ref.number)/comments", accept: "application/vnd.github.full+json")
        async let reviews = getPages("/repos/\(ref.repository)/pulls/\(ref.number)/reviews", accept: "application/vnd.github.full+json")
        return Self.mergeConversation(comments: try await comments.flatMap { try Self.parseIssueComments($0) },
                                      reviews: try await reviews.flatMap { try Self.parseReviews($0) })
    }

    func reviewThreads(_ ref: PRRef) async throws -> [ReviewThread] {
        var result: [ReviewThread] = []
        var cursor: String?
        repeat {
            let variables = ReviewThreadsVariables(owner: ref.owner, name: ref.name, number: ref.number, after: cursor)
            let data = try await graphQL(ReviewThreadsRequest(query: Self.reviewThreadsDocument, variables: variables), operation: "reviewThreads")
            let page = try Self.parseReviewThreads(data)
            result += page.threads
            cursor = page.endCursor
        } while cursor != nil
        return result
    }

    func viewedStates(_ ref: PRRef) async throws -> ViewedStates {
        var pullRequestID = ""
        var states: [String: FileViewedState] = [:]
        var cursor: String?
        for _ in 1...Self.maxPages {
            let variables = ViewedStatesVariables(owner: ref.owner, name: ref.name, number: ref.number, after: cursor)
            let data = try await graphQL(ViewedStatesRequest(query: Self.viewedStatesDocument, variables: variables), operation: "viewedStates")
            let page = try Self.parseViewedStates(data)
            pullRequestID = page.viewed.pullRequestID
            states.merge(page.viewed.states) { $1 }
            cursor = page.endCursor
            if cursor == nil { break }
        }
        return ViewedStates(pullRequestID: pullRequestID, states: states)
    }

    /// Viewed の付け外しは pending review と関係なく即時に反映される
    func setViewed(pullRequestID: String, path: String, viewed: Bool) async throws {
        let operation = viewed ? "markFileAsViewed" : "unmarkFileAsViewed"
        let document = viewed ? Self.markViewedDocument : Self.unmarkViewedDocument
        let variables = SetViewedVariables(pullRequestId: pullRequestID, path: path)
        let data = try await graphQL(SetViewedRequest(query: document, variables: variables), operation: operation)
        try Self.checked("\(operation) path=\(path)") { try Self.parseMutation(data) }
    }

    func content(_ ref: PRRef, path: String, commit: String) async throws -> FileContent {
        var request = GitHubAPI.request(url: try url("/repos/\(ref.repository)/contents/\(path)", query: ["ref": commit]), token: token)
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await GitHubAPI.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        Log.network.info("GET contents status=\(http.statusCode, privacy: .public) path=\(path, privacy: .public)")
        if http.statusCode == 401 { throw GitHubError.unauthorized }
        if ![200, 403, 404].contains(http.statusCode) { throw GitHubError.http(status: http.statusCode) }
        return try Self.fileContent(data: data, status: http.statusCode)
    }

    // MARK: - HTTP

    private func url(_ path: String, query: [String: String] = [:]) throws -> URL {
        var components = URLComponents()
        components.scheme = GitHubAPI.restBase.scheme
        components.host = GitHubAPI.restBase.host
        components.path = path
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else { throw GitHubError.invalidResponse }
        return url
    }

    private func get(_ path: String, query: [String: String] = [:], accept: String? = nil) async throws -> Data {
        var request = GitHubAPI.request(url: try url(path, query: query), token: token)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let (data, response) = try await GitHubAPI.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        Log.network.info("GET \(path, privacy: .public) status=\(http.statusCode, privacy: .public)")
        switch http.statusCode {
        case 200: return data
        case 401: throw GitHubError.unauthorized
        case 403: throw GitHubError.forbidden(body: data)
        default: throw GitHubError.http(status: http.statusCode)
        }
    }

    /// 配列を返す API を 100 件ずつたどり、各ページの応答をそのまま返す。100 件に満たないページで止める
    private func getPages(_ path: String, accept: String? = nil) async throws -> [Data] {
        var pages: [Data] = []
        for page in 1...Self.maxPages {
            let data = try await get(path, query: ["per_page": "100", "page": "\(page)"], accept: accept)
            pages.append(data)
            if try Self.isLastPage(data) { break }
        }
        return pages
    }

    static func isLastPage(_ data: Data) throws -> Bool {
        guard let items = try JSONSerialization.jsonObject(with: data) as? [Any] else { throw GitHubError.invalidResponse }
        return items.count < 100
    }

    func graphQL(_ body: some Encodable, operation: String) async throws -> Data {
        var request = GitHubAPI.request(url: GitHubAPI.graphQLURL, token: token, method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await GitHubAPI.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
        Log.network.info("POST graphql \(operation, privacy: .public) status=\(http.statusCode, privacy: .public)")
        switch http.statusCode {
        case 200: return data
        case 401: throw GitHubError.unauthorized
        default: throw GitHubError.http(status: http.statusCode)
        }
    }

    // MARK: - Parsing

    static func parseDetail(_ data: Data) throws -> PRDetail {
        let raw = try GitHubAPI.decoder().decode(RawDetail.self, from: data)
        return PRDetail(title: raw.title, bodyHTML: raw.bodyHTML ?? "", authorLogin: raw.user?.login, htmlURL: raw.htmlURL,
                        baseRef: raw.base.ref, headRef: raw.head.ref, baseSHA: raw.base.sha, headSHA: raw.head.sha,
                        isDraft: raw.draft ?? false,
                        state: raw.state == "closed" ? (raw.merged == true ? .merged : .closed) : .open)
    }

    static func parseMergeBase(_ data: Data) throws -> String {
        try GitHubAPI.decoder().decode(RawCompare.self, from: data).mergeBaseCommit.sha
    }

    static func parseFiles(_ data: Data) throws -> [FileChange] {
        try GitHubAPI.decoder().decode([RawFile].self, from: data).map(\.fileChange)
    }

    /// compare の `files` は 300 件まで。それ以上は切り捨てられる
    static func parseCompareFiles(_ data: Data) throws -> [FileChange] {
        try GitHubAPI.decoder().decode(RawCompareFiles.self, from: data).files.map(\.fileChange)
    }

    /// reviews は古い順。自分のレビューのうち最後のものの commit を返す
    static func parseLastReviewedCommit(_ data: Data) throws -> String? {
        let response = try GitHubAPI.decoder().decode(LastReviewResponse.self, from: data)
        if let errors = response.errors, !errors.isEmpty {
            throw GitHubError.graphQL(messages: errors.map(\.message))
        }
        guard let nodes = response.data?.repository?.pullRequest?.reviews.nodes else { throw GitHubError.invalidResponse }
        return nodes.last { $0.viewerDidAuthor && $0.commit != nil }?.commit?.oid
    }

    static func parseIssueComments(_ data: Data) throws -> [ConversationItem] {
        try GitHubAPI.decoder().decode([RawIssueComment].self, from: data).map { raw in
            ConversationItem(id: "comment-\(raw.id)", authorLogin: raw.user?.login, bodyHTML: raw.bodyHTML ?? "",
                             createdAt: raw.createdAt, url: raw.htmlURL, kind: .comment)
        }
    }

    /// 本文のないレビュー (Approve だけなど) は会話に出さない
    static func parseReviews(_ data: Data) throws -> [ConversationItem] {
        try GitHubAPI.decoder().decode([RawReview].self, from: data).compactMap { raw in
            guard let body = raw.bodyHTML, !body.isEmpty, let submittedAt = raw.submittedAt else { return nil }
            return ConversationItem(id: "review-\(raw.id)", authorLogin: raw.user?.login, bodyHTML: body,
                                    createdAt: submittedAt, url: raw.htmlURL, kind: .review(state: raw.state))
        }
    }

    static func mergeConversation(comments: [ConversationItem], reviews: [ConversationItem]) -> [ConversationItem] {
        (comments + reviews).sorted { $0.createdAt < $1.createdAt }
    }

    /// 次のページがなければ `endCursor` は nil
    static func parseReviewThreads(_ data: Data) throws -> (threads: [ReviewThread], endCursor: String?) {
        let response = try GitHubAPI.decoder().decode(ReviewThreadsResponse.self, from: data)
        if let errors = response.errors, !errors.isEmpty {
            throw GitHubError.graphQL(messages: errors.map(\.message))
        }
        guard let connection = response.data?.repository?.pullRequest?.reviewThreads else { throw GitHubError.invalidResponse }
        let threads = connection.nodes.map { node in
            ReviewThread(id: node.id, path: node.path, line: node.line, originalLine: node.originalLine,
                         diffSide: DiffSide(rawValue: node.diffSide) ?? .right, isResolved: node.isResolved,
                         isOutdated: node.isOutdated,
                         comments: node.comments.nodes.map { comment in
                             ReviewComment(id: comment.id, authorLogin: comment.author?.login, bodyHTML: comment.bodyHTML,
                                           createdAt: comment.createdAt, url: comment.url, isPending: comment.state == "PENDING",
                                           body: comment.body, isMine: comment.viewerDidAuthor,
                                           originalCommit: comment.originalCommit?.oid)
                         })
        }
        return (threads, connection.pageInfo.hasNextPage ? connection.pageInfo.endCursor : nil)
    }

    /// 次のページがなければ `endCursor` は nil
    static func parseViewedStates(_ data: Data) throws -> (viewed: ViewedStates, endCursor: String?) {
        let response = try GitHubAPI.decoder().decode(ViewedStatesResponse.self, from: data)
        if let errors = response.errors, !errors.isEmpty {
            throw GitHubError.graphQL(messages: errors.map(\.message))
        }
        guard let pullRequest = response.data?.repository?.pullRequest else { throw GitHubError.invalidResponse }
        let files = pullRequest.files
        let states = Dictionary(files.nodes.map { ($0.path, FileViewedState(rawValue: $0.viewerViewedState) ?? .unviewed) }) { $1 }
        return (ViewedStates(pullRequestID: pullRequest.id, states: states),
                files.pageInfo.hasNextPage ? files.pageInfo.endCursor : nil)
    }

    /// 大きすぎる以外の 403 (rate limit、SSO の未認可など) は、理由を見せるためにエラーにする
    static func fileContent(data: Data, status: Int) throws -> FileContent {
        switch status {
        case 404:
            return .notFound
        case 403:
            // 大きすぎるファイルは 403 と too_large のエラーが返る
            guard String(decoding: data, as: UTF8.self).contains("too_large") else { throw GitHubError.forbidden(body: data) }
            return .tooLarge
        default:
            if data.count > maxContentBytes { return .tooLarge }
            guard !data.contains(0), let text = decodeText(data) else { return .binary }
            return .text(text)
        }
    }

    /// UTF-8 で読めなければ EUC-JP、Shift_JIS の順に試す。どれでも読めなければ nil。
    /// Shift_JIS は EUC-JP のバイト列も読めてしまうが、逆は読めないので EUC-JP を先に試す
    static func decodeText(_ data: Data) -> String? {
        [String.Encoding.utf8, .japaneseEUC, .shiftJIS].lazy.compactMap { String(data: data, encoding: $0) }.first
    }

    private static let lastReviewDocument = """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          reviews(last: 100, states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED]) {
            nodes { viewerDidAuthor commit { oid } }
          }
        }
      }
    }
    """

    private static let reviewThreadsDocument = """
    query($owner: String!, $name: String!, $number: Int!, $after: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          reviewThreads(first: 100, after: $after) {
            pageInfo { hasNextPage endCursor }
            nodes {
              id path line originalLine diffSide isResolved isOutdated
              comments(first: 100) {
                nodes { id author { login } body bodyHTML viewerDidAuthor originalCommit { oid } createdAt url state }
              }
            }
          }
        }
      }
    }
    """

    private static let viewedStatesDocument = """
    query($owner: String!, $name: String!, $number: Int!, $after: String) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          id
          files(first: 100, after: $after) {
            pageInfo { hasNextPage endCursor }
            nodes { path viewerViewedState }
          }
        }
      }
    }
    """

    private static let markViewedDocument = """
    mutation($pullRequestId: ID!, $path: String!) {
      markFileAsViewed(input: {pullRequestId: $pullRequestId, path: $path}) { clientMutationId }
    }
    """

    private static let unmarkViewedDocument = """
    mutation($pullRequestId: ID!, $path: String!) {
      unmarkFileAsViewed(input: {pullRequestId: $pullRequestId, path: $path}) { clientMutationId }
    }
    """
}

// MARK: - Raw responses

private nonisolated struct RawUser: Decodable, Sendable { let login: String }

private nonisolated struct RawDetail: Decodable, Sendable {
    struct Ref: Decodable, Sendable { let ref: String; let sha: String }
    let title: String
    let bodyHTML: String?
    let user: RawUser?
    let htmlURL: URL
    let draft: Bool?
    let state: String?
    let merged: Bool?
    let base: Ref
    let head: Ref

    enum CodingKeys: String, CodingKey {
        case title, user, draft, state, merged, base, head
        case bodyHTML = "body_html"
        case htmlURL = "html_url"
    }
}

private nonisolated struct RawCompare: Decodable, Sendable {
    struct Commit: Decodable, Sendable { let sha: String }
    let mergeBaseCommit: Commit
    enum CodingKeys: String, CodingKey { case mergeBaseCommit = "merge_base_commit" }
}

private nonisolated struct RawFile: Decodable, Sendable {
    let filename: String
    let previousFilename: String?
    let status: String
    let additions: Int
    let deletions: Int
    let patch: String?

    enum CodingKeys: String, CodingKey {
        case filename, status, additions, deletions, patch
        case previousFilename = "previous_filename"
    }

    var fileChange: FileChange {
        FileChange(path: filename, previousPath: previousFilename,
                   status: FileChangeStatus(rawValue: status) ?? .changed,
                   additions: additions, deletions: deletions, hasPatch: patch != nil)
    }
}

private nonisolated struct RawCompareFiles: Decodable, Sendable {
    /// 差分のない compare では files が省略される
    let files: [RawFile]

    init(from decoder: any Decoder) throws {
        files = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([RawFile].self, forKey: .files) ?? []
    }

    enum CodingKeys: String, CodingKey { case files }
}

private nonisolated struct LastReviewVariables: Encodable, Sendable {
    let owner: String
    let name: String
    let number: Int
}

private nonisolated struct LastReviewRequest: Encodable, Sendable {
    let query: String
    let variables: LastReviewVariables
}

private nonisolated struct LastReviewResponse: Decodable, Sendable {
    struct DataField: Decodable, Sendable { let repository: Repository? }
    struct Repository: Decodable, Sendable { let pullRequest: PullRequestField? }
    struct PullRequestField: Decodable, Sendable { let reviews: Reviews }
    struct Reviews: Decodable, Sendable { let nodes: [Node] }
    struct Node: Decodable, Sendable {
        struct Commit: Decodable, Sendable { let oid: String }
        let viewerDidAuthor: Bool
        let commit: Commit?
    }
    struct GraphQLErrorItem: Decodable, Sendable { let message: String }

    let data: DataField?
    let errors: [GraphQLErrorItem]?
}

private nonisolated struct RawIssueComment: Decodable, Sendable {
    let id: Int
    let user: RawUser?
    let bodyHTML: String?
    let createdAt: Date
    let htmlURL: URL

    enum CodingKeys: String, CodingKey {
        case id, user
        case bodyHTML = "body_html"
        case createdAt = "created_at"
        case htmlURL = "html_url"
    }
}

private nonisolated struct RawReview: Decodable, Sendable {
    let id: Int
    let user: RawUser?
    let bodyHTML: String?
    let state: String
    /// pending のレビューには submitted_at がない
    let submittedAt: Date?
    let htmlURL: URL

    enum CodingKeys: String, CodingKey {
        case id, user, state
        case bodyHTML = "body_html"
        case submittedAt = "submitted_at"
        case htmlURL = "html_url"
    }
}

private nonisolated struct ReviewThreadsVariables: Encodable, Sendable {
    let owner: String
    let name: String
    let number: Int
    let after: String?
}

private nonisolated struct ReviewThreadsRequest: Encodable, Sendable {
    let query: String
    let variables: ReviewThreadsVariables
}

private nonisolated struct ReviewThreadsResponse: Decodable, Sendable {
    struct DataField: Decodable, Sendable { let repository: Repository? }
    struct Repository: Decodable, Sendable { let pullRequest: PullRequestField? }
    struct PullRequestField: Decodable, Sendable { let reviewThreads: Connection }
    struct Connection: Decodable, Sendable {
        struct PageInfo: Decodable, Sendable { let hasNextPage: Bool; let endCursor: String? }
        let pageInfo: PageInfo
        let nodes: [Node]
    }
    struct Node: Decodable, Sendable {
        struct Comments: Decodable, Sendable { let nodes: [Comment] }
        let id: String
        let path: String
        let line: Int?
        let originalLine: Int?
        let diffSide: String
        let isResolved: Bool
        let isOutdated: Bool
        let comments: Comments
    }
    struct Comment: Decodable, Sendable {
        let id: String
        let author: RawUser?
        struct Commit: Decodable, Sendable { let oid: String }
        let body: String
        let bodyHTML: String
        let viewerDidAuthor: Bool
        let originalCommit: Commit?
        let createdAt: Date
        let url: URL
        let state: String
    }
    struct GraphQLErrorItem: Decodable, Sendable { let message: String }

    let data: DataField?
    let errors: [GraphQLErrorItem]?
}

private nonisolated struct ViewedStatesVariables: Encodable, Sendable {
    let owner: String
    let name: String
    let number: Int
    let after: String?
}

private nonisolated struct ViewedStatesRequest: Encodable, Sendable {
    let query: String
    let variables: ViewedStatesVariables
}

private nonisolated struct ViewedStatesResponse: Decodable, Sendable {
    struct DataField: Decodable, Sendable { let repository: Repository? }
    struct Repository: Decodable, Sendable { let pullRequest: PullRequestField? }
    struct PullRequestField: Decodable, Sendable {
        let id: String
        let files: Connection
    }
    struct Connection: Decodable, Sendable {
        struct PageInfo: Decodable, Sendable { let hasNextPage: Bool; let endCursor: String? }
        let pageInfo: PageInfo
        let nodes: [Node]
    }
    struct Node: Decodable, Sendable {
        let path: String
        let viewerViewedState: String
    }
    struct GraphQLErrorItem: Decodable, Sendable { let message: String }

    let data: DataField?
    let errors: [GraphQLErrorItem]?
}

private nonisolated struct SetViewedVariables: Encodable, Sendable {
    let pullRequestId: String
    let path: String
}

private nonisolated struct SetViewedRequest: Encodable, Sendable {
    let query: String
    let variables: SetViewedVariables
}
