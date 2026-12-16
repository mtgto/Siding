import Foundation

/// リポジトリの数値 ID と PR 番号で PR を一意に表すキー。
/// 通知のレスポンスには PR 自体の ID が無いため、リネームやオーナー移管でも変わらない
/// リポジトリの数値 ID (REST の `repository.id` = GraphQL の `fullDatabaseId`) と番号を使う。
nonisolated struct PRKey: Hashable, Codable, Sendable, CustomStringConvertible {
    let repositoryID: Int
    let number: Int

    /// `https://api.github.com/repos/{owner}/{repo}/pulls/{number}` 形式の URL から PR 番号を取り出す。
    static func pullRequestNumber(apiURL: URL) -> Int? {
        let parts = apiURL.path.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "pulls" else { return nil }
        return Int(parts[parts.count - 1])
    }

    var description: String { "\(repositoryID)#\(number)" }
}

/// GraphQL の `reviewDecision`。必須レビューが設定されていないリポジトリでは nil になる。
nonisolated enum ReviewDecision: String, Hashable, Sendable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
}

nonisolated struct PullRequest: Identifiable, Hashable, Sendable {
    /// GraphQL の node ID
    let id: String
    let number: Int
    let title: String
    let url: URL
    let updatedAt: Date
    let isDraft: Bool
    /// owner/name (表示と絞り込み用)
    let repository: String
    let repositoryID: Int
    let authorLogin: String?
    /// 会話のコメントとインラインコメント (返信を含む) の合計。GraphQL の `totalCommentsCount`
    let commentCount: Int
    let reviewDecision: ReviewDecision?
    /// 作者が GitHub App などの Bot
    var authorIsBot = false
    /// 自分個人にレビューが依頼されている (チーム経由だけなら false)
    var isReviewRequestedFromMe = false
    /// 自分がレビューしていない PR と Approve した PR では nil
    var reviewActivity: ReviewActivity?

    var key: PRKey { PRKey(repositoryID: repositoryID, number: number) }
}

/// レビュー依頼の一覧での段。宣言順に上から並べる
nonisolated enum ReviewTier: CaseIterable, Sendable {
    case direct
    case team
    case bot

    init(_ pr: PullRequest) {
        if pr.authorIsBot {
            self = .bot
        } else if pr.isReviewRequestedFromMe || pr.reviewActivity != nil {
            self = .direct
        } else {
            self = .team
        }
    }

    var title: String {
        switch self {
        case .direct: "あなた宛て"
        case .team: "チーム宛て"
        case .bot: "Bot"
        }
    }

    var systemImage: String {
        switch self {
        case .direct: "person.crop.circle"
        case .team: "person.2.circle"
        case .bot: "cpu"
        }
    }

    /// 段ごとに分ける。段の中は相手の対応待ちを後ろに回し、それ以外は元の順を保つ。空の段は含めない
    static func group(_ pullRequests: [PullRequest]) -> [(tier: ReviewTier, pullRequests: [PullRequest])] {
        let byTier = Dictionary(grouping: pullRequests, by: ReviewTier.init)
        return allCases.compactMap { tier in
            byTier[tier].map { (tier, $0.filter { !$0.isWaitingForOthers } + $0.filter(\.isWaitingForOthers)) }
        }
    }
}
