import Foundation

/// レビューウィンドウで開く PR。`WindowGroup(for:)` の値にするので Codable にする。
nonisolated struct PRRef: Hashable, Codable, Sendable {
    let owner: String
    let name: String
    let number: Int

    var repository: String { "\(owner)/\(name)" }

    init(owner: String, name: String, number: Int) {
        self.owner = owner
        self.name = name
        self.number = number
    }

    /// 一覧の PR の `repository` (owner/name) から作る。形式が崩れていれば nil
    init?(pullRequest: PullRequest) {
        let parts = pullRequest.repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]), number: pullRequest.number)
    }
}

nonisolated struct PRDetail: Sendable, Equatable {
    let title: String
    /// GitHub がレンダリングしてサニタイズした本文の HTML。本文がなければ空文字
    let bodyHTML: String
    let authorLogin: String?
    let htmlURL: URL
    let baseRef: String
    let headRef: String
    /// base ブランチの先端。差分の base 側には使わず、merge base を求めるのに使う
    let baseSHA: String
    let headSHA: String
    let isDraft: Bool
    var state: PRState = .open
}

nonisolated enum PRState: Sendable, Equatable {
    case open, closed, merged
}

nonisolated enum FileChangeStatus: String, Sendable {
    case added, removed, modified, renamed, copied, changed, unchanged
}

nonisolated struct FileChange: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    /// リネーム・コピー元のパス
    let previousPath: String?
    let status: FileChangeStatus
    let additions: Int
    let deletions: Int
    /// GitHub が patch を返したか。バイナリや巨大なファイルでは返らない
    let hasPatch: Bool
}

nonisolated struct ConversationItem: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case comment
        /// `state` は APPROVED / CHANGES_REQUESTED / COMMENTED など。未知の値も文字列のまま持つ
        case review(state: String)
    }

    let id: String
    let authorLogin: String?
    let bodyHTML: String
    let createdAt: Date
    let url: URL
    let kind: Kind
}

nonisolated enum DiffSide: String, Sendable, Codable {
    case left = "LEFT"
    case right = "RIGHT"
}

nonisolated struct ReviewComment: Identifiable, Sendable, Equatable {
    let id: String
    let authorLogin: String?
    let bodyHTML: String
    let createdAt: Date
    let url: URL
    /// 自分の pending review の (未送信の) コメント
    let isPending: Bool
    /// Markdown の原文。指摘リストに出す
    var body: String = ""
    /// 自分が書いたコメント (`viewerDidAuthor`)
    var isMine: Bool = false
    /// コメントを書いた時点のコミット
    var originalCommit: String? = nil
}

nonisolated struct ReviewThread: Identifiable, Sendable, Equatable {
    let id: String
    let path: String
    /// 現在の差分での行番号。outdated になると nil
    let line: Int?
    let originalLine: Int?
    let diffSide: DiffSide
    let isResolved: Bool
    let isOutdated: Bool
    let comments: [ReviewComment]
}

nonisolated enum FileContent: Sendable, Equatable {
    case text(String)
    case binary
    case notFound
    case tooLarge
}
