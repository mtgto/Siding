import SwiftUI

enum PRSection: String, CaseIterable, Identifiable, Hashable {
    case reviewRequested
    case mine
    case inReview
    case archived

    var id: Self { self }

    var title: String {
        switch self {
        case .reviewRequested: "レビュー依頼"
        case .mine: "自分のPR"
        case .inReview: "レビュー中"
        case .archived: "アーカイブ"
        }
    }

    var systemImage: String {
        switch self {
        case .reviewRequested: "arrow.triangle.pull"
        case .mine: "person"
        case .inReview: "eye"
        case .archived: "archivebox"
        }
    }
}

struct ContentView: View {
    @Environment(PullRequestStore.self) private var store
    @Environment(ReviewWorktreeStore.self) private var reviewWorktrees
    @State private var section: PRSection? = .reviewRequested
    @State private var selection: PullRequest.ID?
    @State private var worktreeSelection: ReviewWorktreeStore.Entry.ID?

    /// PR を選んでから既読にするまでの時間
    private static let markReadDelay: Duration = .seconds(1)

    private var listSections: [PullRequestListSection] {
        switch section {
        case .reviewRequested:
            ReviewTier.group(store.visibleReviewRequested).map { PullRequestListSection(title: $0.tier.title, pullRequests: $0.pullRequests) }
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
                    .toolbar {
                        if section == .reviewRequested {
                            Toggle("Draft を表示", systemImage: "pencil.and.list.clipboard", isOn: $store.showsDraftReviewRequests)
                                .help("Draft のレビュー依頼も表示する")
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
