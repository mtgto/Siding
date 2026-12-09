import Foundation

/// 利用者が 1 件の指摘について下した決定。決定がない指摘は未決
nonisolated struct FindingDecision: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// pending review に積んだ
        case queued
        /// レビュー送信済み
        case submitted
        /// 投稿しないと決めた
        case dismissed
    }

    var state: State
    /// 決定した時点の指摘のスナップショット (ファイルから消えても、worktree を消しても一覧に出せるように)
    let finding: Finding
    var dismissReason: String?
    /// GitHub に積んだ本文
    var postedBody: String?
    var commentID: String?
    var reviewID: String?
    var decidedAt: Date
    /// スレッドを最後に見た時点の最新コメントの時刻 (GitHub の時刻。フェーズ 3 の記録にはない)
    var threadSeenAt: Date? = nil
    /// 初期値にして返信を積んだ Claude の下書き。指摘ファイルの下書きがこれと違えば「返信の下書きあり」を出す
    var answeredReplyDraft: String? = nil
    /// `answeredReplyDraft` を初期値にして積んだ返信のコメント。これを消したら下書きをまた出す
    var answeredReplyCommentID: String? = nil
}

/// レビュー送信時のイベント (GitHub の `PullRequestReviewEvent`)
nonisolated enum ReviewEvent: String, Codable, Sendable, CaseIterable {
    case comment = "COMMENT"
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"
}

/// 「PR + 置き場所」ごとの決定の記録
nonisolated struct FindingRecord: Codable, Equatable, Sendable {
    /// 指摘 ID -> 決定
    var decisions: [String: FindingDecision] = [:]
    /// 行動ログに「指摘が出た」を記録済みの指摘 ID (開き直すたびに重ねて記録しないため)
    var seenIDs: Set<String> = []
    /// 最後に読めた総評 (指摘ファイルから消えても、開き直しても出せるように。フェーズ 4 までの記録にはない)
    var summary: ReviewSummary? = nil
    /// 送信シートを閉じたときの書きかけのレビュー。送信できたら消す
    var reviewDraft: ReviewDraft? = nil
}

/// 送信シートで書きかけのレビュー
nonisolated struct ReviewDraft: Codable, Equatable, Sendable {
    var event: ReviewEvent
    var body: String
}
