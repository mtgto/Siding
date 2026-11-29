import Foundation

/// 送信済みの指摘のスレッドが、その後どうなっているか
nonisolated struct FollowUp: Equatable, Sendable {
    /// 主な状況。rawValue の順にリストの上から並べる
    enum State: Int, Comparable, Sendable {
        case replied, codeChanged, unaddressed, missing, resolved

        static func < (lhs: State, rhs: State) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let state: State
    /// 返信とコード変更が両方あるとき、主な状況に出ない側も印として出すために別に持つ
    let hasNewReply: Bool
    let codeChanged: Bool

    static func thread(for decision: FindingDecision, in threads: [ReviewThread]) -> ReviewThread? {
        guard let commentID = decision.commentID else { return nil }
        return threads.first { thread in thread.comments.contains { $0.id == commentID } }
    }

    /// `changedPaths` は最初のコメント時点から head までに変わったファイル。取れていなければ nil で、outdated だけで判定する
    static func evaluate(thread: ReviewThread?, seenAt: Date?, changedPaths: Set<String>?) -> FollowUp {
        guard let thread else { return FollowUp(state: .missing, hasNewReply: false, codeChanged: false) }

        // 自分のコメントと未送信のコメントは返信として数えない
        let hasNewReply = thread.comments.dropFirst().contains { comment in
            !comment.isMine && !comment.isPending && seenAt.map { comment.createdAt > $0 } ?? true
        }
        let codeChanged = thread.isOutdated || (changedPaths?.contains(thread.path) ?? false)

        let state: State =
            if thread.isResolved { .resolved }
            else if hasNewReply { .replied }
            else if codeChanged { .codeChanged }
            else { .unaddressed }
        return FollowUp(state: state, hasNewReply: hasNewReply, codeChanged: codeChanged)
    }
}

nonisolated extension ReviewThread {
    /// 「最後に見た時刻」に保存する値。Mac の時計とのずれを避けるため GitHub の時刻を使う
    var latestCommentAt: Date? { comments.map(\.createdAt).max() }
}
