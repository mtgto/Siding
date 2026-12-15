import SwiftUI

/// 「送信済み」の指摘の行。状況のバッジと Claude の判定を出し、選んでいる行はスレッドのコメントと操作も出す
struct SubmittedFindingRow: View {
    let decision: FindingDecision
    /// 指摘ファイルの同じ id の指摘 (Claude の判定と返信の下書きが入る)
    let latest: Finding
    let followUp: FollowUp
    let thread: ReviewThread?
    let headSHA: String?
    let isBusy: Bool
    /// まだ返信に使っていない Claude の返信の下書き (返信に使ったものは出さない)
    let replyDraft: String?
    let isExpanded: Bool
    let canAskClaude: Bool
    let reply: () -> Void
    let setResolved: (Bool) -> Void
    let editComment: (ReviewComment) -> Void
    let deleteComment: (ReviewComment) -> Void
    let askReplyDraft: (URL) -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SeverityBadge(severity: decision.finding.severity)
                    FindingIDLabel(id: decision.finding.id)
                    Text(decision.finding.title)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: isExpanded)
                }
                Text(verbatim: decision.finding.locationLabel)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                badges
                if let judgment = latest.followUp {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("Claude: \(judgment)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(isExpanded ? nil : 1)
                            .fixedSize(horizontal: false, vertical: isExpanded)
                            .help(judgment)
                        if isJudgmentStale {
                            Text("古いコミットでの判定")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
                if isExpanded {
                    details
                }
            }
            Spacer(minLength: 4)
            if isBusy {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, isExpanded ? 4 : 0)
    }

    private var badges: some View {
        HStack(spacing: 4) {
            switch followUp.state {
            case .replied: Badge(text: "返信あり", color: .blue)
            case .codeChanged: Badge(text: "コード変更あり", color: .orange)
            case .unaddressed: Badge(text: "未対応", color: .gray)
            case .resolved: Badge(text: "解決済み", color: .green)
            case .missing: Badge(text: "スレッドが見つかりません", color: .red)
            }
            // 主な状況が「返信あり」などでも、コードが変わったことは別に知らせる
            if followUp.codeChanged && followUp.state != .codeChanged {
                Badge(text: "コード変更あり", color: .orange)
            }
            if replyDraft != nil {
                Badge(text: "返信の下書きあり", color: .teal)
            }
        }
    }

    /// 判定したコミットが表示中の head と違う (Claude は短い SHA を書くことがある)
    private var isJudgmentStale: Bool {
        guard let commit = latest.followUpCommit, let headSHA else { return false }
        if commit.count >= 7 && headSHA.hasPrefix(commit) { return false }
        return commit != headSHA
    }

    @ViewBuilder
    private var details: some View {
        if let thread {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(thread.comments.sorted { $0.createdAt < $1.createdAt }) { comment in
                    commentView(comment)
                }
            }
            .padding(.top, 4)
            if let draft = replyDraft {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude の返信の下書き")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(draft)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
            }
            if !isBusy {
                HStack {
                    Button(replyDraft == nil ? "返信…" : "下書きで返信…", action: reply)
                    Button(thread.isResolved ? "未解決に戻す" : "解決済みにする") { setResolved(!thread.isResolved) }
                    Menu {
                        if let url = thread.comments.first?.url {
                            Button("Claude に返信を下書きさせる") { askReplyDraft(url) }
                                .disabled(!canAskClaude)
                            Button("ブラウザで開く") { openURL(url) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        } else if let body = decision.postedBody {
            // スレッドがないときは送信した本文だけ出す
            Text(body)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func commentView(_ comment: ReviewComment) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(verbatim: comment.authorLogin ?? "(不明)")
                    .font(.caption.weight(.semibold))
                Text(comment.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if comment.isMine && comment.isPending {
                    Badge(text: "未送信", color: .purple)
                }
            }
            Text(comment.body)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            // 指摘の行と同じく、ボタンは本文の下に並べる
            if comment.isMine && comment.isPending && !isBusy {
                HStack {
                    Button("編集…") { editComment(comment) }
                        .help("pending review に積んだこの返信を直す")
                    Button("削除") { deleteComment(comment) }
                        .help("pending review からこの返信を消す")
                }
                .controlSize(.mini)
                .padding(.top, 2)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
    }
}
