import Foundation

/// Claude Code が指摘ファイルの `summary` に書き出す、PR 全体の総評。
/// 書式は `ClaudeLauncher.systemPrompt` と合わせる
nonisolated struct ReviewSummary: Codable, Equatable, Sendable {
    enum Verdict: String, Codable, Sendable {
        case merge
        case fixFirst = "fix_first"
        case discuss
    }

    var verdict: Verdict
    var reason: String
    /// マージ前に確認したいこと。なければ空
    var checks: [String]
    /// 総評を書いた時点のコミット
    var commit: String
}
