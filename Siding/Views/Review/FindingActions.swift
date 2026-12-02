import Foundation

/// 未決の指摘への操作。指摘リストと差分ビューのカードのボタンから呼ぶ (rawValue は DiffView/src/protocol.ts の FindingAction)
nonisolated enum FindingAction: String, Sendable {
    case queue, dismiss, discuss
    case tryFix = "try-fix"
    case recheck
}

/// 指摘の操作で開くシート
enum FindingSheet: Identifiable {
    case queue(Finding)
    case dismiss(Finding)
    /// 送信済みの指摘のスレッドへの返信。`draft` は Claude が書いた下書き (初期値にする)
    case reply(FindingDecision, draft: String?)
    /// 差分ビューから、指摘ではないスレッド (他の人のスレッドなど) への返信
    case threadReply(ReviewThread)
    /// 自分の未送信のコメント (積んだ指摘、返信) の編集。`body` は今の本文 (初期値にする)
    case editComment(commentID: String, body: String, title: String, location: String)

    var id: String {
        switch self {
        case .queue(let finding): "queue-\(finding.id)"
        case .dismiss(let finding): "dismiss-\(finding.id)"
        case .reply(let decision, _): "reply-\(decision.finding.id)"
        case .threadReply(let thread): "thread-reply-\(thread.id)"
        case .editComment(let commentID, _, _, _): "edit-\(commentID)"
        }
    }
}

/// 指摘の操作を実行する。シートを開くものは `present` に渡し、Claude への依頼はターミナルに送る
struct FindingActionHandler {
    let list: FindingList
    let claude: ClaudePane?
    /// PR の head。nil なら古いコミットの判定をしない
    let headSHA: String?
    let present: (FindingSheet) -> Void

    var canAskClaude: Bool { claude?.state == .running }

    func isStale(_ finding: Finding) -> Bool {
        guard let headSHA else { return false }
        return list.isStale(finding, headSHA: headSHA)
    }

    func perform(_ action: FindingAction, on finding: Finding) {
        switch action {
        case .queue:
            guard !isStale(finding) else { return }
            present(.queue(finding))
        case .dismiss:
            present(.dismiss(finding))
        case .discuss:
            guard let claude, canAskClaude else { return }
            claude.draft(ClaudeLauncher.discussPrompt(finding: finding))
            log(id: finding.id, kind: "discuss")
        case .tryFix:
            guard request(ClaudeLauncher.tryFixPrompt(finding: finding), id: finding.id, kind: "try-fix") else { return }
            list.requestFix(finding.id)
        case .recheck:
            guard let headSHA else { return }
            request(ClaudeLauncher.recheckPrompt(finding: finding, headSHA: headSHA), id: finding.id, kind: "recheck")
        }
    }

    /// 読めなかった指摘ファイルの書き直しを頼む
    func requestRewrite(path: String, problems: [String]) {
        request(ClaudeLauncher.rewriteFindingsPrompt(path: path, problems: problems), id: nil, kind: "rewrite-file")
    }

    /// 送信済みの指摘の対応状況 (返信とその後のコミット) を確かめさせ、PR 全体の総評を書き直させる。
    /// `items` が空なら総評の書き直しだけ頼む
    func requestSummary(_ items: [(finding: Finding, commentURL: URL)]) {
        guard let headSHA else { return }
        request(ClaudeLauncher.summaryPrompt(items: items, headSHA: headSHA), id: nil, kind: "summary")
    }

    /// スレッドへの返信の下書きを Claude に書かせる (投稿はしない。下書きは返信シートの初期値になる)
    func requestReplyDraft(_ finding: Finding, commentURL: URL) {
        request(ClaudeLauncher.replyDraftPrompt(finding: finding, commentURL: commentURL), id: finding.id, kind: "reply-draft")
    }

    func reply(to decision: FindingDecision, draft: String?) {
        present(.reply(decision, draft: draft))
    }

    /// 積んだ指摘の本文を編集する
    func editQueued(_ decision: FindingDecision) {
        guard decision.state == .queued, let commentID = decision.commentID else { return }
        present(.editComment(commentID: commentID, body: decision.postedBody ?? "", title: decision.finding.title,
                             location: decision.finding.locationLabel))
    }

    /// 送信済みの指摘のスレッドにある、自分の未送信の返信を編集する
    func editReply(_ comment: ReviewComment, in decision: FindingDecision) {
        present(.editComment(commentID: comment.id, body: comment.body, title: decision.finding.title,
                             location: decision.finding.locationLabel))
    }

    /// 依頼文を Claude のターミナルに送って、行動ログに残す。送れたら true
    @discardableResult
    private func request(_ prompt: String, id: String?, kind: String) -> Bool {
        guard let claude, canAskClaude else { return false }
        Task { await claude.submit(prompt) }
        log(id: id, kind: kind)
        return true
    }

    private func log(id: String?, kind: String) {
        LiveStorage.reviewLog.append(.claudeRequested(id: id, kind: kind), ref: list.ref, location: list.location)
    }
}
