import Foundation

/// 自分がレビューした (Approve はしていない) PR で、自分の対応を待っている動き。
/// 読んだだけでは消えず、返信・再レビュー・スレッドの解決で消える
nonisolated struct ReviewActivity: Hashable, Sendable {
    /// 自分が始めた未解決のスレッドのうち、最後の発言が自分以外のものの数
    let repliedThreadCount: Int
    /// PR の先頭のコミットをまだレビューしていない
    let hasNewCommits: Bool
    /// 自分の最後のレビューか会話欄のコメントより後に、PR の作者が会話欄に書いた
    let hasAuthorComment: Bool

    var needsAttention: Bool { repliedThreadCount > 0 || hasNewCommits || hasAuthorComment }
}

nonisolated extension PullRequest {
    /// レビュー済みで、相手の対応を待っている
    var isWaitingForOthers: Bool {
        guard let reviewActivity, !isReviewRequestedFromMe else { return false }
        return !reviewActivity.needsAttention
    }

    /// レビューを依頼されている PR に、レビューして依頼から外れた PR を足す。
    /// - Parameter reviewed: 自分がレビューした PR。`reviewActivity` が nil (Approve 済み) のものは足さない
    static func mergeReviewLists(requested: [PullRequest], reviewed: [PullRequest]) -> [PullRequest] {
        let active = reviewed.filter { $0.reviewActivity != nil }
        let activeIDs = Set(active.map(\.id))
        return (requested.filter { !activeIDs.contains($0.id) } + active).sorted { $0.updatedAt > $1.updatedAt }
    }
}
