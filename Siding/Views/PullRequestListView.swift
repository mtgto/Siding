import SwiftUI

/// 一覧の見出し付きの区切り。見出しが nil なら区切らずに並べる
struct PullRequestListSection: Identifiable {
    let title: String?
    let pullRequests: [PullRequest]

    var id: String { title ?? "" }
}

struct PullRequestListView: View {
    @Environment(PullRequestStore.self) private var store
    let sections: [PullRequestListSection]
    @Binding var selection: PullRequest.ID?
    @Environment(\.openWindow) private var openWindow

    /// 表示順に並べた PR (j/k の移動とダブルクリックで使う)
    private var pullRequests: [PullRequest] { sections.flatMap(\.pullRequests) }

    var body: some View {
        ScrollViewReader { proxy in
            list
                // j/k で次/前の PR に移動する (未選択なら j は先頭、k は末尾を選ぶ)
                .onKeyPress(characters: ["j", "k"]) { press in
                    guard let target = neighbor(forward: press.characters == "j") else { return .ignored }
                    selection = target
                    proxy.scrollTo(target)
                    return .handled
                }
        }
    }

    private func pullRequest(for ids: Set<PullRequest.ID>) -> PullRequest? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return pullRequests.first { $0.id == id }
    }

    private func openReview(_ pr: PullRequest) {
        if let ref = PRRef(pullRequest: pr) {
            openWindow(value: ref)
        }
    }

    private func neighbor(forward: Bool) -> PullRequest.ID? {
        guard let index = pullRequests.firstIndex(where: { $0.id == selection }) else {
            return forward ? pullRequests.first?.id : pullRequests.last?.id
        }
        let next = forward ? index + 1 : index - 1
        return pullRequests.indices.contains(next) ? pullRequests[next].id : nil
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(sections) { section in
                if let title = section.title {
                    Section(title) { rows(section.pullRequests) }
                } else {
                    rows(section.pullRequests)
                }
            }
        }
        // ダブルクリックと Enter (primaryAction) でレビューウィンドウを開く
        .contextMenu(forSelectionType: PullRequest.ID.self) { ids in
            if let pr = pullRequest(for: ids) {
                Button("レビューを開く", systemImage: "rectangle.split.2x1") { openReview(pr) }
                if store.isArchived(pr) {
                    Button("アーカイブから戻す", systemImage: "tray.and.arrow.up") { store.unarchive(pr) }
                } else {
                    Button("アーカイブ (E)", systemImage: "archivebox") { store.archive(pr) }
                }
                Button("URLをコピー", systemImage: "doc.on.doc") { NSPasteboard.general.copyURL(pr.url) }
            }
        } primaryAction: { ids in
            if let pr = pullRequest(for: ids) { openReview(pr) }
        }
        // Jasper と同じく E キーで選択中の PR をアーカイブする (アーカイブ一覧では戻す)
        .onKeyPress(characters: ["e"]) { _ in
            guard let pr = pullRequests.first(where: { $0.id == selection }) else { return .ignored }
            if store.isArchived(pr) {
                store.unarchive(pr)
            } else {
                store.archive(pr)
            }
            return .handled
        }
        .overlay {
            if pullRequests.isEmpty && !store.isLoading {
                ContentUnavailableView("PR はありません", systemImage: "tray")
            }
        }
        .navigationSplitViewColumnWidth(min: 280, ideal: 340)
    }

    private func rows(_ pullRequests: [PullRequest]) -> some View {
        ForEach(pullRequests) { pr in
            PullRequestRow(pullRequest: pr, isUnread: store.isUnread(pr))
                .tag(pr.id)
        }
    }
}

struct PullRequestRow: View {
    let pullRequest: PullRequest
    let isUnread: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(isUnread ? Color.accentColor : .clear)
                .frame(width: 8, height: 8)
                .accessibilityLabel(isUnread ? "未読" : "")
            VStack(alignment: .leading, spacing: 2) {
                Text(pullRequest.title)
                    .fontWeight(isUnread ? .bold : .regular)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let decision = pullRequest.reviewDecision {
                        ReviewDecisionIcon(decision: decision)
                    }
                    // LocalizedStringKey で補間すると番号が "1,000" のように桁区切りされるので verbatim にする
                    Text(verbatim: "\(pullRequest.repository)#\(pullRequest.number)")
                    if pullRequest.isDraft {
                        Text("Draft")
                            .padding(.horizontal, 4)
                            .background(.quaternary, in: .capsule)
                    }
                    if let author = pullRequest.authorLogin {
                        Text(author)
                    }
                    if pullRequest.commentCount > 0 {
                        Label("\(pullRequest.commentCount)", systemImage: "bubble.left")
                            .labelStyle(.titleAndIcon)
                            .monospacedDigit()
                            .help("コメント \(pullRequest.commentCount) 件 (インラインコメントを含む)")
                    }
                    Spacer()
                    Text(pullRequest.updatedAt, format: .relative(presentation: .named))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ReviewActivityLabels(pullRequest: pullRequest)
            }
        }
        .padding(.vertical, 2)
    }
}

/// レビュー済みの PR に、自分の番である理由か「相手待ち」を出す
private struct ReviewActivityLabels: View {
    let pullRequest: PullRequest

    var body: some View {
        if pullRequest.isWaitingForOthers {
            Text("相手待ち")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help("レビュー済み。返信や修正はまだありません")
        } else if let activity = pullRequest.reviewActivity, activity.needsAttention {
            HStack(spacing: 4) {
                if activity.repliedThreadCount > 0 {
                    label("返信 \(activity.repliedThreadCount)", help: "自分の指摘 \(activity.repliedThreadCount) 件に返信があります")
                }
                if activity.hasNewCommits {
                    label("修正あり", help: "まだレビューしていないコミットがあります")
                }
                if activity.hasAuthorComment {
                    label("コメントあり", help: "レビューの後に作者がコメントしました")
                }
            }
        }
    }

    private func label(_ title: String, help: String) -> some View {
        Text(verbatim: title)
            .font(.caption)
            .padding(.horizontal, 4)
            .background(.tint.opacity(0.2), in: .capsule)
            .help(help)
    }
}

/// レビュー状態を Octicons で表示する (アイコンは Assets.xcassets、ライセンスは Resources/THIRD_PARTY_NOTICES.txt)。
struct ReviewDecisionIcon: View {
    let decision: ReviewDecision

    var body: some View {
        Image(imageName)
            .renderingMode(.template)
            .resizable()
            .frame(width: 12, height: 12)
            .foregroundStyle(color)
            .help(label)
            .accessibilityLabel(label)
    }

    private var imageName: String {
        switch decision {
        case .approved: "OcticonCheckCircle"
        case .changesRequested: "OcticonFileDiff"
        case .reviewRequired: "OcticonEye"
        }
    }

    private var color: Color {
        switch decision {
        case .approved: .green
        case .changesRequested: .red
        case .reviewRequired: .orange
        }
    }

    private var label: String {
        switch decision {
        case .approved: "Approved"
        case .changesRequested: "Changes requested"
        case .reviewRequired: "Review required"
        }
    }
}
