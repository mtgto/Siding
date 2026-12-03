import Foundation
import os

nonisolated enum GitHubError: LocalizedError, Sendable {
    case unauthorized
    case http(status: Int)
    /// 403。rate limit や SAML SSO の未認可など。理由は GitHub が返した message
    case forbidden(message: String?)
    case graphQL(messages: [String])
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            "GitHub の認証に失敗しました。設定で PAT (classic, repo / notifications スコープ) を確認してください。"
        case .http(let status):
            "GitHub API がエラーを返しました (HTTP \(status))。"
        case .forbidden(let message):
            "GitHub がアクセスを拒否しました (HTTP 403)。" + (message.map { " \($0)" } ?? "")
        case .graphQL(let messages):
            "GitHub GraphQL エラー: \(messages.joined(separator: ", "))"
        case .invalidResponse:
            "GitHub API から不正なレスポンスが返りました。"
        }
    }
}

nonisolated extension GitHubError {
    /// 2xx 以外の応答をエラーにする
    static func check(_ response: HTTPURLResponse, body: Data) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401: throw GitHubError.unauthorized
        case 403: throw forbidden(body: body)
        default: throw GitHubError.http(status: response.statusCode)
        }
    }

    /// 403 の応答本文 (`{"message": ...}`) から理由を読む
    static func forbidden(body: Data) -> GitHubError {
        struct Body: Decodable { let message: String? }
        return .forbidden(message: (try? JSONDecoder().decode(Body.self, from: body))?.message)
    }
}

/// レスポンスヘッダ X-RateLimit-* から読む rate limit の状態。
/// REST (core) と GraphQL は上限が別々。
nonisolated struct RateLimit: Equatable, Sendable {
    let limit: Int
    let remaining: Int
    let reset: Date

    init(limit: Int, remaining: Int, reset: Date) {
        self.limit = limit
        self.remaining = remaining
        self.reset = reset
    }

    init?(response: HTTPURLResponse) {
        guard let limit = response.value(forHTTPHeaderField: "X-RateLimit-Limit").flatMap(Int.init),
              let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init),
              let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(TimeInterval.init)
        else { return nil }
        self.init(limit: limit, remaining: remaining, reset: Date(timeIntervalSince1970: reset))
    }
}

nonisolated enum GitHubAPI {
    static let restBase = URL(string: "https://api.github.com")!
    static let graphQLURL = URL(string: "https://api.github.com/graphql")!

    /// 条件付きリクエストを自前で扱うため URLCache を使わないセッション
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func request(url: URL, token: String, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// `Link` ヘッダから rel="next" の URL を取り出す。
    static func nextLink(from header: String?) -> URL? {
        guard let header else { return nil }
        for part in header.split(separator: ",") {
            let sections = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard sections.count >= 2,
                  sections.dropFirst().contains(where: { $0 == "rel=\"next\"" }),
                  sections[0].hasPrefix("<"), sections[0].hasSuffix(">") else { continue }
            return URL(string: String(sections[0].dropFirst().dropLast()))
        }
        return nil
    }
}

// MARK: - GraphQL

nonisolated struct GraphQLRequest<Variables: Encodable & Sendable>: Encodable, Sendable {
    let query: String
    let variables: Variables
}

/// PR 1 つを指す変数
nonisolated struct PullRequestVariables: Encodable, Sendable {
    let owner: String
    let name: String
    let number: Int
}

/// PR 1 つを指し、接続を `after` から読む変数
nonisolated struct PagedPullRequestVariables: Encodable, Sendable {
    let owner: String
    let name: String
    let number: Int
    let after: String?
}

private nonisolated struct GraphQLResponse<Payload: Decodable & Sendable>: Decodable, Sendable {
    struct ErrorItem: Decodable, Sendable { let message: String }
    let data: Payload?
    let errors: [ErrorItem]?
}

nonisolated extension GitHubAPI {
    /// GraphQL の応答から `data` を取り出す。`errors` があれば GitHubError.graphQL を投げる
    /// - Parameter allowsPartial: true なら、`errors` があっても `data` が返っていればそれを使う (見つからない PR だけが null になるときなど)
    static func decodeGraphQL<Payload: Decodable & Sendable>(_ type: Payload.Type, from data: Data, allowsPartial: Bool = false) throws -> Payload {
        let response = try decoder().decode(GraphQLResponse<Payload>.self, from: data)
        if let errors = response.errors, !errors.isEmpty {
            guard allowsPartial, response.data != nil else {
                throw GitHubError.graphQL(messages: errors.map(\.message))
            }
            Log.network.info("graphql partial errors=\(errors.map(\.message), privacy: .public)")
        }
        guard let payload = response.data else { throw GitHubError.invalidResponse }
        return payload
    }
}
