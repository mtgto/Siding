import Foundation

/// JS の準備ができる前の Swift → JS の呼び出しを貯めておく。
/// 種類ごとに最後の 1 つだけ残し、準備ができたら `Kind` の順 (表示する内容を先に) に実行する。
/// 1 つだけ残す方式だと、表示要求のあとの表示オプションの変更が表示要求を上書きして画面が空白のままになっていた
nonisolated struct PendingCalls<Action> {
    enum Kind: Int, CaseIterable, Comparable {
        case content, options, findings, reveal

        static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private var actions: [Kind: Action] = [:]

    mutating func set(_ kind: Kind, _ action: Action) {
        if kind == .content {
            // 表示要求は自分の指摘とスクロール先を持つので、前のファイル向けのものは捨てる
            actions[.findings] = nil
            actions[.reveal] = nil
        }
        actions[kind] = action
    }

    mutating func drain() -> [Action] {
        defer { actions = [:] }
        return Kind.allCases.sorted().compactMap { actions[$0] }
    }
}
