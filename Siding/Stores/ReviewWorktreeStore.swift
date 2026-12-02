import Foundation
import Observation
import os

/// worktree が残っている PR (レビュー中の PR) の一覧。記録は持たず、置き場所ごとの作業ディレクトリを調べて作る
@Observable
final class ReviewWorktreeStore {
    struct Entry: Identifiable, Hashable {
        let ref: PRRef
        let location: WorkspaceConfig

        var id: String { "\(location.id.uuidString)/\(ref.number)" }
    }

    /// リポジトリ順、同じリポジトリでは新しい PR が先
    private(set) var entries: [Entry] = []
    /// トークンがないときや取得前は空
    private(set) var summaries: [PRRef: PRSummary] = [:]
    /// レビューウィンドウを開いている PR。Claude が worktree を使っているので消さない
    private(set) var openRefs: Set<PRRef> = []
    private(set) var deleting: Set<Entry.ID> = []
    private(set) var isLoading = false
    private(set) var lastError: String?

    @ObservationIgnored private let configs: () -> [WorkspaceConfig]
    @ObservationIgnored private let loadToken: () -> String?
    @ObservationIgnored private let runner: any CommandRunner
    /// 先に始まった refresh の結果で後の結果を上書きしないための世代
    @ObservationIgnored private var generation = 0

    init(configs: @escaping () -> [WorkspaceConfig], loadToken: @escaping () -> String?, runner: any CommandRunner) {
        self.configs = configs
        self.loadToken = loadToken
        self.runner = runner
    }

    /// すべての置き場所で worktree を探してから、PR のタイトルと状態をまとめて取得する。
    /// 調べられない置き場所があっても、ほかの置き場所の分は出す
    func refresh() async {
        generation += 1
        let mine = generation
        isLoading = true
        let runner = runner
        let scans = await withTaskGroup(of: (WorkspaceConfig, Result<[Int], any Error>).self) { group in
            for config in configs() {
                group.addTask {
                    do {
                        return (config, .success(try await WorktreeManager(config: config, runner: runner).listPullRequestNumbers()))
                    } catch {
                        return (config, .failure(error))
                    }
                }
            }
            var scans: [(WorkspaceConfig, Result<[Int], any Error>)] = []
            for await scan in group { scans.append(scan) }
            return scans
        }
        var found: [Entry] = []
        var errors: [String] = []
        for (config, result) in scans {
            switch result {
            case .success(let numbers):
                found += numbers.compactMap { number in PRRef(repository: config.repository, number: number).map { Entry(ref: $0, location: config) } }
            case .failure(let error):
                Log.store.error("review worktrees scan failed repository=\(config.repository, privacy: .public) location=\(config.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                errors.append("\(config.repository) (\(config.name)): \(error.localizedDescription)")
            }
        }
        guard mine == generation else { return }
        entries = found.sorted { ($0.ref.repository, -$0.ref.number, $0.location.name) < ($1.ref.repository, -$1.ref.number, $1.location.name) }

        if let token = loadToken(), !found.isEmpty {
            do {
                let summaries = try await GitHubClient(token: token).pullRequestSummaries(found.map(\.ref))
                guard mine == generation else { return }
                self.summaries = summaries
            } catch {
                Log.store.error("review worktrees summaries failed error=\(error.localizedDescription, privacy: .public)")
                errors.append(error.localizedDescription)
            }
        }
        guard mine == generation else { return }
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        isLoading = false
    }

    /// worktree と指摘ファイルを消す。指摘ファイルも消えるので、確認は呼び出し側で行う。
    /// レビューウィンドウを開いている PR や削除中のものは何もしない
    func delete(_ entry: Entry) async throws {
        guard !openRefs.contains(entry.ref), deleting.insert(entry.id).inserted else { return }
        defer { deleting.remove(entry.id) }
        try await WorktreeManager(config: entry.location, runner: runner).remove(entry.ref)
        entries.removeAll { $0.id == entry.id }
        // 消す前に始まった refresh は消した worktree を数えているので、その結果を捨てる
        if isLoading {
            generation += 1
            isLoading = false
        }
    }

    func windowOpened(_ ref: PRRef) {
        openRefs.insert(ref)
    }

    /// ウィンドウで worktree を作ったり消したりしたかもしれないので、調べ直す
    func windowClosed(_ ref: PRRef) async {
        openRefs.remove(ref)
        await refresh()
    }
}
