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

    var id: String {
        switch self {
        case .queue(let finding): "queue-\(finding.id)"
        case .dismiss(let finding): "dismiss-\(finding.id)"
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

    /// 依頼文を Claude のターミナルに送って、行動ログに残す。送れたら true
    @discardableResult
    private func request(_ prompt: String, id: String?, kind: String) -> Bool {
        guard let claude, canAskClaude else { return false }
        Task { await claude.submit(prompt) }
        log(id: id, kind: kind)
        return true
    }

    private func log(id: String?, kind: String) {
        ReviewLog.shared.append(.claudeRequested(id: id, kind: kind), ref: list.ref, location: list.location)
    }
}
