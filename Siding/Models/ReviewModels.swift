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

    /// `owner/name` と番号から作る。形式が崩れていれば nil
    init?(repository: String, number: Int) {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, Self.isValidComponent(parts[0]), Self.isValidComponent(parts[1]) else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]), number: number)
    }

    /// 一覧の PR の `repository` (owner/name) から作る。形式が崩れていれば nil
    init?(pullRequest: PullRequest) {
        self.init(repository: pullRequest.repository, number: pullRequest.number)
    }

    /// 利用者が貼った PR の URL (`https://github.com/<owner>/<name>/pull/<番号>`、後ろに /files などが付いてもよい)
    /// か `owner/name#番号` から作る。github.com 以外や PR 以外の URL なら nil
    init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = text.firstIndex(of: "#"), !text.contains("://"), !text.hasPrefix("github.com") {
            let repository = text[..<hash].split(separator: "/", omittingEmptySubsequences: false)
            guard repository.count == 2, Self.isValidComponent(repository[0]), Self.isValidComponent(repository[1]),
                  let number = Self.number(text[text.index(after: hash)...])
            else { return nil }
            self.init(owner: String(repository[0]), name: String(repository[1]), number: number)
            return
        }
        guard let url = URL(string: text.contains("://") ? text : "https://\(text)"),
              let host = url.host()?.lowercased(), host == "github.com" || host == "www.github.com"
        else { return nil }
        // "/owner/name/pull/番号/..." の先頭の空文字を除く
        let parts = Array(url.path().split(separator: "/", omittingEmptySubsequences: false).dropFirst())
        guard parts.count >= 4, Self.isValidComponent(parts[0]), Self.isValidComponent(parts[1]), parts[2] == "pull",
              let number = Self.number(parts[3])
        else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]), number: number)
    }

    /// owner と name に使える文字 (英数字と `.` `_` `-`) だけでできているか。
    /// 作業ディレクトリのパス (`<workRoot>/<owner>/<name>/pr-<番号>`) に使い、PR を閉じるときはそこを `rm -rf` するので、
    /// `..` などでディレクトリを遡れないように `.` と `..` も弾く
    static func isValidComponent(_ text: Substring) -> Bool {
        !text.isEmpty && text != "." && text != ".."
            && text.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }

    /// 数字だけの正の PR 番号 (`Int("+5")` が通らないように数字以外を弾く)
    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(text), number > 0 else { return nil }
        return number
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
    /// レビューを依頼中の人 (レビューを送ると外れる)
    var requestedReviewers: [String] = []
    /// レビューを依頼中のチームの slug
    var requestedTeams: [String] = []
}

nonisolated enum PRState: Sendable, Equatable {
    case open, closed, merged
}

/// レビュー中の一覧に出す PR のタイトル・状態・更新時刻
nonisolated struct PRSummary: Sendable, Equatable {
    let title: String
    let state: PRState
    let url: URL
    let updatedAt: Date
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
    /// GitHub が返した unified diff。バイナリや巨大なファイルでは返らない
    let patch: String?

    var hasPatch: Bool { patch != nil }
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

/// GitHub の PR のファイルの「Viewed」(`viewerViewedState`)
nonisolated enum FileViewedState: String, Sendable {
    case viewed = "VIEWED"
    case unviewed = "UNVIEWED"
    /// Viewed にした後にファイルが変更された
    case dismissed = "DISMISSED"
}

nonisolated struct ViewedStates: Equatable, Sendable {
    /// Viewed を付け外しするときに渡す PR の node ID
    let pullRequestID: String
    /// キーはファイルのパス
    let states: [String: FileViewedState]
}

nonisolated enum FileContent: Sendable, Equatable {
    case text(String)
    case binary
    case notFound
    case tooLarge
}
