import SwiftUI

enum PRSection: Identifiable, Hashable {
    /// 段が nil なら全段
    case reviewRequested(ReviewTier?)
    case mine
    case inReview
    case archived

    /// サイドバーの最上位の並び
    static let topLevel: [PRSection] = [.reviewRequested(nil), .mine, .inReview, .archived]

    var id: Self { self }

    var title: String {
        switch self {
        case .reviewRequested(nil): "レビュー依頼"
        case .reviewRequested(let tier?): tier.title
        case .mine: "自分のPR"
        case .inReview: "レビュー中"
        case .archived: "アーカイブ"
        }
    }

    var systemImage: String {
        switch self {
        case .reviewRequested(nil): "arrow.triangle.pull"
        case .reviewRequested(let tier?): tier.systemImage
        case .mine: "person"
        case .inReview: "eye"
        case .archived: "archivebox"
        }
    }
}

struct ContentView: View {
    @Environment(PullRequestStore.self) private var store
    @Environment(ReviewWorktreeStore.self) private var reviewWorktrees
    @State private var section: PRSection? = .reviewRequested(nil)
    @State private var selection: PullRequest.ID?
    @State private var worktreeSelection: ReviewWorktreeStore.Entry.ID?

    /// PR を選んでから既読にするまでの時間
    private static let markReadDelay: Duration = .seconds(1)

    private var listSections: [PullRequestListSection] {
        switch section {
        case .reviewRequested(nil):
            ReviewTier.group(store.visibleReviewRequested).map { PullRequestListSection(title: $0.tier.title, pullRequests: $0.pullRequests) }
        case .reviewRequested(let tier?):
            [PullRequestListSection(title: nil, pullRequests: ReviewTier.group(store.visibleReviewRequested).first { $0.tier == tier }?.pullRequests ?? [])]
        case .mine: [PullRequestListSection(title: nil, pullRequests: store.visibleMine)]
        case .archived: [PullRequestListSection(title: nil, pullRequests: store.archivedPullRequests)]
        case .inReview, nil: []
        }
    }

    private var selectedPullRequest: PullRequest? {
        guard let selection else { return nil }
        return (store.reviewRequested + store.mine).first { $0.id == selection }
    }

    /// 詳細に表示する PR のページ
    private var detailURL: URL? {
        guard section == .inReview else { return selectedPullRequest?.url }
        guard let ref = reviewWorktrees.entries.first(where: { $0.id == worktreeSelection })?.ref else { return nil }
        return reviewWorktrees.summaries[ref]?.url ?? URL(string: "https://github.com/\(ref.owner)/\(ref.name)/pull/\(ref.number)")
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $section)
        } content: {
            // worktree はトークンがなくても調べられる (タイトルと状態だけが出ない)
            if section == .inReview {
                ReviewWorktreeListView(selection: $worktreeSelection)
                    .navigationTitle(PRSection.inReview.title)
            } else if store.hasToken {
                @Bindable var store = store
                PullRequestListView(sections: listSections, selection: $selection)
                    .navigationTitle(section?.title ?? "Siding")
                    // ツールバーに置くと詳細側の右上に回ってしまうので、一覧の下に置く
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if case .reviewRequested = section {
                            VStack(spacing: 0) {
                                Divider()
                                Toggle("Draft も表示する", isOn: $store.showsDraftReviewRequests)
                                    .toggleStyle(.checkbox)
                                    .controlSize(.small)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                            }
                            .background(.bar)
                        }
                    }
            } else {
                ContentUnavailableView {
                    Label("GitHub トークンが未設定です", systemImage: "key")
                } description: {
                    Text("設定 (⌘,) で classic PAT (repo / notifications スコープ) を入力してください。")
                } actions: {
                    SettingsLink { Text("設定を開く") }
                }
            }
        } detail: {
            if let url = detailURL {
                PRWebView(url: url)
            } else {
                ContentUnavailableView("PR を選択してください", systemImage: "arrow.triangle.pull")
            }
        }
        // j/k で通り過ぎただけの PR は既読にしないよう、同じ PR を一定時間選び続けたら既読にする。
        // 選択が変わると task はキャンセルされる。
        .task(id: selection) {
            guard selection != nil else { return }
            do {
                try await Task.sleep(for: Self.markReadDelay)
            } catch {
                return
            }
            if let pr = selectedPullRequest {
                store.markRead(pr)
            }
        }
    }
}
