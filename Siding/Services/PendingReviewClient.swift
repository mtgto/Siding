import Foundation
import os

nonisolated struct PendingReview: Equatable, Sendable {
    let id: String
    let commitOID: String
    let commentCount: Int
}

nonisolated struct PendingReviewState: Equatable, Sendable {
    let pullRequestID: String
    let review: PendingReview?
}

/// pending review に積むコメント。`line == nil` はファイル全体へのコメント、`startLine` があれば範囲
nonisolated struct NewReviewComment: Equatable, Sendable {
    let path: String
    let body: String
    let line: Int?
    let startLine: Int?
    let side: DiffSide
}

nonisolated protocol PendingReviewAPI: Sendable {
    func pendingReviewState(_ ref: PRRef) async throws -> PendingReviewState
    func createPendingReview(pullRequestID: String, commitOID: String) async throws -> PendingReview
    /// 積んだコメントの node ID を返す (`ReviewComment.id` と同じ種類)
    func addThread(reviewID: String, comment: NewReviewComment) async throws -> String
    func deleteComment(id: String) async throws
    /// 積んだコメントの本文を書き換える
    func updateComment(id: String, body: String) async throws
    /// 既存のスレッドへの返信を pending review に積む。積んだコメントの node ID を返す
    func addReply(reviewID: String, threadID: String, body: String) async throws -> String
    /// resolve / unresolve は pending review と関係なく即時に反映される
    func setResolved(threadID: String, resolved: Bool) async throws
    func submit(_ state: PendingReviewState, event: ReviewEvent, body: String) async throws
}

nonisolated extension ReviewClient: PendingReviewAPI {
    func pendingReviewState(_ ref: PRRef) async throws -> PendingReviewState {
        let variables = PendingStateVariables(owner: ref.owner, name: ref.name, number: ref.number)
        let data = try await graphQL(GraphQLRequest(query: Self.pendingStateDocument, variables: variables), operation: "pendingReviewState")
        return try Self.checked("pendingReviewState") { try Self.parsePendingReviewState(data) }
    }

    func createPendingReview(pullRequestID: String, commitOID: String) async throws -> PendingReview {
        let variables = CreateReviewVariables(pullRequestId: pullRequestID, commitOID: commitOID, event: nil, body: nil)
        let data = try await graphQL(GraphQLRequest(query: Self.createReviewDocument, variables: variables), operation: "addPullRequestReview")
        return try Self.checked("addPullRequestReview") { try Self.parsePendingReview(data) }
    }

    func addThread(reviewID: String, comment: NewReviewComment) async throws -> String {
        let variables = Self.threadVariables(reviewID: reviewID, comment: comment)
        let data = try await graphQL(GraphQLRequest(query: Self.addThreadDocument, variables: variables), operation: "addPullRequestReviewThread")
        return try Self.checked("addPullRequestReviewThread path=\(comment.path) line=\(comment.line.map(String.init) ?? "-")") {
            try Self.parseAddedCommentID(data)
        }
    }

    func deleteComment(id: String) async throws {
        let data = try await graphQL(GraphQLRequest(query: Self.deleteCommentDocument, variables: DeleteCommentVariables(id: id)),
                                     operation: "deletePullRequestReviewComment")
        try Self.checked("deletePullRequestReviewComment") { try Self.parseMutation(data) }
    }

    func updateComment(id: String, body: String) async throws {
        let data = try await graphQL(GraphQLRequest(query: Self.updateCommentDocument, variables: UpdateCommentVariables(pullRequestReviewCommentId: id, body: body)),
                                     operation: "updatePullRequestReviewComment")
        try Self.checked("updatePullRequestReviewComment") { try Self.parseMutation(data) }
    }

    func addReply(reviewID: String, threadID: String, body: String) async throws -> String {
        let variables = ReplyVariables(pullRequestReviewId: reviewID, pullRequestReviewThreadId: threadID, body: body)
        let data = try await graphQL(GraphQLRequest(query: Self.addReplyDocument, variables: variables), operation: "addPullRequestReviewThreadReply")
        return try Self.checked("addPullRequestReviewThreadReply") { try Self.parseAddedReplyID(data) }
    }

    func setResolved(threadID: String, resolved: Bool) async throws {
        let operation = resolved ? "resolveReviewThread" : "unresolveReviewThread"
        let document = resolved ? Self.resolveThreadDocument : Self.unresolveThreadDocument
        let data = try await graphQL(GraphQLRequest(query: document, variables: ThreadIDVariables(threadId: threadID)), operation: operation)
        try Self.checked(operation) { try Self.parseMutation(data) }
    }

    func submit(_ state: PendingReviewState, event: ReviewEvent, body: String) async throws {
        let data: Data
        if let review = state.review {
            let variables = SubmitReviewVariables(pullRequestReviewId: review.id, event: event.rawValue, body: body)
            data = try await graphQL(GraphQLRequest(query: Self.submitReviewDocument, variables: variables), operation: "submitPullRequestReview")
        } else {
            // pending がなければ、積むものがないのでレビューを作ってそのまま送信する
            let variables = CreateReviewVariables(pullRequestId: state.pullRequestID, commitOID: nil, event: event.rawValue, body: body)
            data = try await graphQL(GraphQLRequest(query: Self.createReviewDocument, variables: variables), operation: "addPullRequestReview")
        }
        try Self.checked("submit") { try Self.parseMutation(data) }
    }

    /// 応答を読んで、結果をログに残す。GraphQL は errors や null の結果も HTTP 200 で返すので、成否は応答の中身で決める
    private static func checked<T>(_ operation: String, _ parse: () throws -> T) throws -> T {
        do {
            let result = try parse()
            Log.network.info("graphql \(operation, privacy: .public) succeeded")
            return result
        } catch {
            Log.network.error("graphql \(operation, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    // MARK: - Variables

    static func threadVariables(reviewID: String, comment: NewReviewComment) -> ThreadVariables {
        guard let line = comment.line else {
            return ThreadVariables(pullRequestReviewId: reviewID, path: comment.path, body: comment.body, subjectType: "FILE",
                                   line: nil, side: nil, startLine: nil, startSide: nil)
        }
        let isRange = comment.startLine != nil
        return ThreadVariables(pullRequestReviewId: reviewID, path: comment.path, body: comment.body, subjectType: "LINE",
                               line: line, side: comment.side.rawValue,
                               startLine: comment.startLine, startSide: isRange ? comment.side.rawValue : nil)
    }

    // MARK: - Parsing

    static func parsePendingReviewState(_ data: Data) throws -> PendingReviewState {
        let response = try decodeResponse(PendingStateData.self, data)
        guard let pullRequest = response.repository?.pullRequest else { throw GitHubError.invalidResponse }
        return PendingReviewState(pullRequestID: pullRequest.id, review: pullRequest.reviews.nodes.first.map(\.review))
    }

    /// `addPullRequestReview` の応答
    static func parsePendingReview(_ data: Data) throws -> PendingReview {
        let response = try decodeResponse(CreateReviewData.self, data)
        guard let node = response.addPullRequestReview?.pullRequestReview else { throw GitHubError.invalidResponse }
        return node.review
    }

    static func parseAddedCommentID(_ data: Data) throws -> String {
        let response = try decodeResponse(AddThreadData.self, data)
        guard let payload = response.addPullRequestReviewThread else { throw GitHubError.invalidResponse }
        // 行が差分にないと、GitHub は errors なしで thread を null にする
        guard let thread = payload.thread else { throw PendingReviewClientError.lineNotInDiff }
        guard let id = thread.comments.nodes.first?.id else { throw GitHubError.invalidResponse }
        return id
    }

    static func parseAddedReplyID(_ data: Data) throws -> String {
        let response = try decodeResponse(AddReplyData.self, data)
        guard let id = response.addPullRequestReviewThreadReply?.comment?.id else { throw GitHubError.invalidResponse }
        return id
    }

    /// 応答の中身は使わず、`errors` だけ確かめる
    static func parseMutation(_ data: Data) throws {
        _ = try decodeResponse(EmptyData.self, data)
    }

    private static func decodeResponse<T: Decodable & Sendable>(_ type: T.Type, _ data: Data) throws -> T {
        let response = try GitHubAPI.decoder().decode(MutationResponse<T>.self, from: data)
        if let errors = response.errors, !errors.isEmpty {
            throw GitHubError.graphQL(messages: errors.map(\.message))
        }
        guard let payload = response.data else { throw GitHubError.invalidResponse }
        return payload
    }

    // MARK: - Documents

    private static let reviewFields = "id commit { oid } comments { totalCount }"

    private static let pendingStateDocument = """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          id
          reviews(states: PENDING, first: 1) {
            nodes { \(reviewFields) }
          }
        }
      }
    }
    """

    private static let createReviewDocument = """
    mutation($pullRequestId: ID!, $commitOID: GitObjectID, $event: PullRequestReviewEvent, $body: String) {
      addPullRequestReview(input: {pullRequestId: $pullRequestId, commitOID: $commitOID, event: $event, body: $body}) {
        pullRequestReview { \(reviewFields) }
      }
    }
    """

    private static let addThreadDocument = """
    mutation($pullRequestReviewId: ID!, $path: String!, $body: String!, $subjectType: PullRequestReviewThreadSubjectType,
             $line: Int, $side: DiffSide, $startLine: Int, $startSide: DiffSide) {
      addPullRequestReviewThread(input: {pullRequestReviewId: $pullRequestReviewId, path: $path, body: $body,
                                         subjectType: $subjectType, line: $line, side: $side,
                                         startLine: $startLine, startSide: $startSide}) {
        thread { id comments(first: 1) { nodes { id } } }
      }
    }
    """

    private static let deleteCommentDocument = """
    mutation($id: ID!) {
      deletePullRequestReviewComment(input: {id: $id}) { clientMutationId }
    }
    """

    private static let updateCommentDocument = """
    mutation($pullRequestReviewCommentId: ID!, $body: String!) {
      updatePullRequestReviewComment(input: {pullRequestReviewCommentId: $pullRequestReviewCommentId, body: $body}) {
        pullRequestReviewComment { id }
      }
    }
    """

    private static let addReplyDocument = """
    mutation($pullRequestReviewId: ID!, $pullRequestReviewThreadId: ID!, $body: String!) {
      addPullRequestReviewThreadReply(input: {pullRequestReviewId: $pullRequestReviewId,
                                              pullRequestReviewThreadId: $pullRequestReviewThreadId, body: $body}) {
        comment { id }
      }
    }
    """

    private static let resolveThreadDocument = """
    mutation($threadId: ID!) {
      resolveReviewThread(input: {threadId: $threadId}) { thread { id } }
    }
    """

    private static let unresolveThreadDocument = """
    mutation($threadId: ID!) {
      unresolveReviewThread(input: {threadId: $threadId}) { thread { id } }
    }
    """

    private static let submitReviewDocument = """
    mutation($pullRequestReviewId: ID!, $event: PullRequestReviewEvent!, $body: String) {
      submitPullRequestReview(input: {pullRequestReviewId: $pullRequestReviewId, event: $event, body: $body}) {
        pullRequestReview { id }
      }
    }
    """
}

// MARK: - Requests

nonisolated struct ThreadVariables: Encodable, Sendable {
    let pullRequestReviewId: String
    let path: String
    let body: String
    let subjectType: String
    let line: Int?
    let side: String?
    let startLine: Int?
    let startSide: String?
}

private nonisolated struct GraphQLRequest<Variables: Encodable & Sendable>: Encodable, Sendable {
    let query: String
    let variables: Variables
}

private nonisolated struct PendingStateVariables: Encodable, Sendable {
    let owner: String
    let name: String
    let number: Int
}

private nonisolated struct CreateReviewVariables: Encodable, Sendable {
    let pullRequestId: String
    let commitOID: String?
    let event: String?
    let body: String?
}

private nonisolated struct ReplyVariables: Encodable, Sendable {
    let pullRequestReviewId: String
    let pullRequestReviewThreadId: String
    let body: String
}

private nonisolated struct ThreadIDVariables: Encodable, Sendable { let threadId: String }

private nonisolated struct DeleteCommentVariables: Encodable, Sendable { let id: String }

private nonisolated struct UpdateCommentVariables: Encodable, Sendable {
    let pullRequestReviewCommentId: String
    let body: String
}

private nonisolated struct SubmitReviewVariables: Encodable, Sendable {
    let pullRequestReviewId: String
    let event: String
    let body: String
}

// MARK: - Responses

private nonisolated struct MutationResponse<Payload: Decodable & Sendable>: Decodable, Sendable {
    struct GraphQLErrorItem: Decodable, Sendable { let message: String }
    let data: Payload?
    let errors: [GraphQLErrorItem]?
}

private nonisolated struct EmptyData: Decodable, Sendable {}

private nonisolated struct ReviewNode: Decodable, Sendable {
    struct Commit: Decodable, Sendable { let oid: String }
    struct Comments: Decodable, Sendable { let totalCount: Int }
    let id: String
    let commit: Commit?
    let comments: Comments

    var review: PendingReview { PendingReview(id: id, commitOID: commit?.oid ?? "", commentCount: comments.totalCount) }
}

private nonisolated struct PendingStateData: Decodable, Sendable {
    struct Repository: Decodable, Sendable { let pullRequest: PullRequestField? }
    struct PullRequestField: Decodable, Sendable {
        struct Reviews: Decodable, Sendable { let nodes: [ReviewNode] }
        let id: String
        let reviews: Reviews
    }
    let repository: Repository?
}

private nonisolated struct CreateReviewData: Decodable, Sendable {
    struct Payload: Decodable, Sendable { let pullRequestReview: ReviewNode? }
    let addPullRequestReview: Payload?
}

private nonisolated struct AddThreadData: Decodable, Sendable {
    struct Payload: Decodable, Sendable { let thread: Thread? }
    struct Thread: Decodable, Sendable { let comments: Comments }
    struct Comments: Decodable, Sendable { let nodes: [Comment] }
    struct Comment: Decodable, Sendable { let id: String }
    let addPullRequestReviewThread: Payload?
}

private nonisolated struct AddReplyData: Decodable, Sendable {
    struct Payload: Decodable, Sendable {
        struct Comment: Decodable, Sendable { let id: String }
        let comment: Comment?
    }
    let addPullRequestReviewThreadReply: Payload?
}

nonisolated enum PendingReviewClientError: LocalizedError, Equatable, Sendable {
    /// GitHub が行コメントを作らなかった
    case lineNotInDiff

    var errorDescription: String? {
        switch self {
        case .lineNotInDiff:
            "GitHub が行コメントを作りませんでした。指摘の行が PR の差分にない可能性があります (このファイルが PR で変更されていないなど)。"
        }
    }
}
