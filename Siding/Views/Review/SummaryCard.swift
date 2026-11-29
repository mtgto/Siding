import SwiftUI

/// 指摘リストの一番上に出す、PR 全体の総評のカード
struct SummaryCard: View {
    let summary: ReviewSummary?
    /// 総評が今の head より古いコミットのものか
    let isStale: Bool
    let canAskClaude: Bool
    /// 確かめる送信済みの指摘 (未解決のスレッド) があるか
    let hasFollowUpTargets: Bool
    let request: () -> Void

    private var helpText: String {
        if !canAskClaude { return "Claude が起動しているときに使えます" }
        return hasFollowUpTargets
            ? "未解決の送信済みの指摘が直ったかを Claude に確かめさせ、総評を書き直させる"
            : "Claude に総評を書き直させる (確かめる送信済みの指摘はありません)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let summary {
                HStack(spacing: 6) {
                    Badge(text: summary.verdict.label, color: summary.verdict.color)
                    if isStale {
                        Text("古いコミットでの総評")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Text(verbatim: summary.reason)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !summary.checks.isEmpty {
                    Text("マージ前に確かめること:")
                        .font(.caption.weight(.semibold))
                        .padding(.top, 2)
                    ForEach(Array(summary.checks.enumerated()), id: \.offset) { _, check in
                        Text(verbatim: "・\(check)")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("総評はまだありません")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("修正を確認して総評を更新", action: request)
                    .controlSize(.small)
                    .disabled(!canAskClaude)
                    .help(helpText)
            }
        }
        .padding(.vertical, 4)
    }
}

private extension ReviewSummary.Verdict {
    var label: String {
        switch self {
        case .merge: "マージしてよい"
        case .fixFirst: "直してから"
        case .discuss: "要相談"
        }
    }

    var color: Color {
        switch self {
        case .merge: .green
        case .fixFirst: .orange
        case .discuss: .blue
        }
    }
}
