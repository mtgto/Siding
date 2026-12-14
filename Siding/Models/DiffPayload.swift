import Foundation

// 差分ビュー (DiffView/src/protocol.ts) に渡すデータ。形を変えるときは両方を揃えること。
// JS 側は「値がない」を null で判定するので、nil のキーを省略する合成された Encodable は使わず、
// encode(to:) を自前で書いて null を出力する。

nonisolated struct CommentPayload: Encodable, Equatable, Sendable {
    let id: String
    let author: String?
    let bodyHTML: String
    let createdAt: Date
    let isPending: Bool
    /// 自分の未送信のコメントで、編集できる
    let canEdit: Bool
    /// 自分の未送信の返信で、削除できる (スレッドの最初のコメントは積んだ指摘なので、指摘リストの「取り消す」で外す)
    let canDelete: Bool
    let url: URL

    enum CodingKeys: String, CodingKey { case id, author, bodyHTML, createdAt, isPending, canEdit, canDelete, url }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(author, forKey: .author)
        try container.encode(bodyHTML, forKey: .bodyHTML)
        try container.encode(createdAt.formatted(.iso8601), forKey: .createdAt)
        try container.encode(isPending, forKey: .isPending)
        try container.encode(canEdit, forKey: .canEdit)
        try container.encode(canDelete, forKey: .canDelete)
        try container.encode(url.absoluteString, forKey: .url)
    }
}

nonisolated struct ThreadPayload: Encodable, Equatable, Sendable {
    let id: String
    let side: DiffSide
    let line: Int?
    let isResolved: Bool
    let isOutdated: Bool
    /// 解決済みにする・未解決に戻す・返信することができる。未送信のコメントだけのスレッド (積んだばかりの指摘) はまだできない
    let canResolve: Bool
    /// Siding が送った指摘のスレッドで、Claude の返信の下書きがある (表示するときに `withReplyDrafts` で付ける)
    var hasReplyDraft = false
    let comments: [CommentPayload]

    enum CodingKeys: String, CodingKey { case id, side, line, isResolved, isOutdated, canResolve, hasReplyDraft, comments }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(side, forKey: .side)
        try container.encode(line, forKey: .line)
        try container.encode(isResolved, forKey: .isResolved)
        try container.encode(isOutdated, forKey: .isOutdated)
        try container.encode(canResolve, forKey: .canResolve)
        try container.encode(hasReplyDraft, forKey: .hasReplyDraft)
        try container.encode(comments, forKey: .comments)
    }

    static func from(_ thread: ReviewThread) -> ThreadPayload {
        ThreadPayload(id: thread.id, side: thread.diffSide, line: thread.line, isResolved: thread.isResolved,
                      isOutdated: thread.isOutdated, canResolve: thread.comments.contains { !$0.isPending },
                      comments: thread.comments.map { comment in
                          let canEdit = comment.isMine && comment.isPending
                          return CommentPayload(id: comment.id, author: comment.authorLogin, bodyHTML: comment.bodyHTML,
                                                createdAt: comment.createdAt, isPending: comment.isPending, canEdit: canEdit,
                                                canDelete: canEdit, url: comment.url)
                      })
    }

    /// 現在の差分の行に付けるスレッドと、ファイルの先頭にまとめる outdated のスレッドに分ける。
    /// outdated のスレッドは現在の行番号がない (あっても古い差分の行) ので、行には付けない
    static func split(_ threads: [ReviewThread]) -> (current: [ThreadPayload], outdated: [ThreadPayload]) {
        var current: [ThreadPayload] = []
        var outdated: [ThreadPayload] = []
        for thread in threads {
            if thread.line == nil || thread.isOutdated {
                outdated.append(from(thread))
            } else {
                current.append(from(thread))
            }
        }
        return (current, outdated)
    }
}

nonisolated struct FilePayload: Encodable, Equatable, Sendable {
    let path: String
    let previousPath: String?
    let baseContent: String?
    let headContent: String?
    let threads: [ThreadPayload]
    let outdatedThreads: [ThreadPayload]

    /// 変更前後が同じ (PR の差分にないファイルなど)。差分ではなく 1 つのファイルとして見せるので、左右に並べる・ファイル全体の設定は効かない
    var isUnchanged: Bool { baseContent != nil && baseContent == headContent }

    enum CodingKeys: String, CodingKey { case path, previousPath, baseContent, headContent, isUnchanged, threads, outdatedThreads }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(previousPath, forKey: .previousPath)
        try container.encode(baseContent, forKey: .baseContent)
        try container.encode(headContent, forKey: .headContent)
        try container.encode(isUnchanged, forKey: .isUnchanged)
        try container.encode(threads, forKey: .threads)
        try container.encode(outdatedThreads, forKey: .outdatedThreads)
    }

    /// `threadIDs` のスレッドに「返信の下書きあり」を付ける
    func withReplyDrafts(_ threadIDs: Set<String>) -> FilePayload {
        func mark(_ threads: [ThreadPayload]) -> [ThreadPayload] {
            threads.map { thread in
                var thread = thread
                thread.hasReplyDraft = threadIDs.contains(thread.id)
                return thread
            }
        }
        return FilePayload(path: path, previousPath: previousPath, baseContent: baseContent, headContent: headContent,
                           threads: mark(threads), outdatedThreads: mark(outdatedThreads))
    }
}

/// 差分ビューに出す未決の指摘のカード。行のある指摘だけ渡す
nonisolated struct FindingPayload: Encodable, Equatable, Sendable {
    /// 修正案を試させた進み具合 (DiffView/src/protocol.ts の FixProgress)
    enum FixProgress: String, Encodable, Sendable {
        case none, requested, trying, verified, failed
    }

    let id: String
    let severity: Finding.Severity
    let title: String
    let side: DiffSide
    let line: Int
    let startLine: Int?
    let body: String
    let suggestion: String?
    let verified: String?
    let fixProgress: FixProgress
    let isStale: Bool
    let canAskClaude: Bool

    enum CodingKeys: String, CodingKey {
        case id, severity, title, side, line, startLine, body, suggestion, verified, fixProgress, isStale, canAskClaude
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(severity, forKey: .severity)
        try container.encode(title, forKey: .title)
        try container.encode(side, forKey: .side)
        try container.encode(line, forKey: .line)
        try container.encode(startLine, forKey: .startLine)
        try container.encode(body, forKey: .body)
        try container.encode(suggestion, forKey: .suggestion)
        try container.encode(verified, forKey: .verified)
        try container.encode(fixProgress, forKey: .fixProgress)
        try container.encode(isStale, forKey: .isStale)
        try container.encode(canAskClaude, forKey: .canAskClaude)
    }

    /// ファイル全体への指摘 (`line` がない) は差分の行に付けられないので nil
    static func from(
        _ finding: Finding, fixProgress: FindingList.FixProgress = .none, isStale: Bool = false, canAskClaude: Bool = false
    ) -> FindingPayload? {
        guard let line = finding.line else { return nil }
        let progress: FixProgress = switch fixProgress {
        case .none: .none
        case .requested: .requested
        case .trying: .trying
        case .verified: .verified
        case .failed: .failed
        }
        return FindingPayload(id: finding.id, severity: finding.severity, title: finding.title, side: finding.side,
                              line: line, startLine: finding.startLine, body: finding.body, suggestion: finding.suggestion,
                              verified: finding.verified, fixProgress: progress, isStale: isStale, canAskClaude: canAskClaude)
    }
}

/// 差分ビューでスクロールして強調する行
nonisolated struct LineRef: Encodable, Equatable, Sendable {
    let side: DiffSide
    let line: Int
}

/// 差分ビューで右クリックした行の範囲。Claude Code に「どこを見ているか」を伝える
nonisolated struct CodeReference: Equatable, Sendable {
    let path: String
    let side: DiffSide
    let lines: ClosedRange<Int>

    /// Claude Code の入力欄に入れる文字列。claude は worktree (PR の head) で動いているので、
    /// 変更後の行は `@パス#L10-12` でファイルを渡し、変更前の行は worktree の内容と合わないので言葉で伝える
    var mention: String {
        switch side {
        case .right:
            let quoted = path.contains(" ") ? "\"\(path)\"" : path
            return "@\(quoted)#L\(lineText)"
        case .left:
            return "\(path) の変更前の L\(lineText)"
        }
    }

    private var lineText: String {
        lines.count == 1 ? "\(lines.lowerBound)" : "\(lines.lowerBound)-\(lines.upperBound)"
    }
}
