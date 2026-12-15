import Foundation
import Observation
import os

/// worktree が残っている PR (レビュー中の PR) の一覧。記録は持たず、置き場所ごとの作業ディレクトリを調べて作る
@Observable
final class ReviewWorktreeStore {
    /// PR ごとに 1 つ。同じリポジトリの置き場所が作業ディレクトリを共有していると (Pod ごとの設定など)、
    /// 1 つの worktree がどの置き場所からも見えるので、置き場所ではなく PR で分ける
    struct Entry: Identifiable, Hashable {
        let ref: PRRef
        /// worktree が見つかった置き場所 (名前順)。1 つ以上
        let locations: [WorkspaceConfig]

        var id: PRRef { ref }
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

    /// マージ・クローズ済みで、まとめて消してよい entry。状態がまだわからない PR、レビューウィンドウを開いている PR、削除中のものは入れない
    var finishedEntries: [Entry] {
        entries.filter { entry in
            guard let state = summaries[entry.ref]?.state, state != .open else { return false }
            return !openRefs.contains(entry.ref) && !deleting.contains(entry.id)
        }
    }

    @ObservationIgnored private let configs: () -> [WorkspaceConfig]
    @ObservationIgnored private let loadToken: () -> String?
    @ObservationIgnored private let runner: any CommandRunner
    @ObservationIgnored private let loadSummaries: (_ token: String, _ refs: [PRRef]) async throws -> [PRRef: PRSummary]
    /// 先に始まった refresh の結果で後の結果を上書きしないための世代
    @ObservationIgnored private var generation = 0

    init(
        configs: @escaping () -> [WorkspaceConfig], loadToken: @escaping () -> String?, runner: any CommandRunner,
        loadSummaries: @escaping (_ token: String, _ refs: [PRRef]) async throws -> [PRRef: PRSummary] = { try await GitHubClient(token: $0).pullRequestSummaries($1) }
    ) {
        self.configs = configs
        self.loadToken = loadToken
        self.runner = runner
        self.loadSummaries = loadSummaries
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
        var found: [PRRef: [WorkspaceConfig]] = [:]
        var errors: [String] = []
        for (config, result) in scans {
            switch result {
            case .success(let numbers):
                for ref in numbers.compactMap({ PRRef(repository: config.repository, number: $0) }) {
                    found[ref, default: []].append(config)
                }
            case .failure(let error):
                Log.store.error("review worktrees scan failed repository=\(config.repository, privacy: .public) location=\(config.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                errors.append("\(config.repository) (\(config.name)): \(error.localizedDescription)")
            }
        }
        guard mine == generation else { return }
        entries = found
            .map { Entry(ref: $0.key, locations: $0.value.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }) }
            .sorted { ($0.ref.repository, -$0.ref.number) < ($1.ref.repository, -$1.ref.number) }

        if let token = loadToken(), !found.isEmpty {
            do {
                let summaries = try await loadSummaries(token, Array(found.keys))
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

    /// worktree と指摘ファイルを、見つかったすべての置き場所で消す。指摘ファイルも消えるので、確認は呼び出し側で行う。
    /// 作業ディレクトリを共有する置き場所では、2 つ目からは消したあとを消すことになるが、`removeScript` はそれでも成功する。
    /// レビューウィンドウを開いている PR や削除中のものは何もしない
    func delete(_ entry: Entry) async throws {
        guard !openRefs.contains(entry.ref), deleting.insert(entry.id).inserted else { return }
        defer { deleting.remove(entry.id) }
        for location in entry.locations {
            try await WorktreeManager(config: location, runner: runner).remove(entry.ref)
        }
        entries.removeAll { $0.id == entry.id }
        // 消す前に始まった refresh は消した worktree を数えているので、調べ直して古い結果を捨てる
        if isLoading {
            await refresh()
        }
    }

    /// 渡された entry を順に消し、消せなかったものを返す。同じリポジトリの git worktree remove がぶつからないよう、並行には消さない
    func deleteFinished(_ entries: [Entry]) async -> [(entry: Entry, error: any Error)] {
        Log.store.info("deleting finished review worktrees count=\(entries.count, privacy: .public)")
        var failures: [(entry: Entry, error: any Error)] = []
        for entry in entries {
            do {
                try await delete(entry)
            } catch {
                failures.append((entry, error))
            }
        }
        // delete はレビューウィンドウを開いた PR を黙って飛ばすので、残っていないものを消せた数にする
        let remaining = Set(self.entries.map(\.id))
        let deleted = entries.count(where: { !remaining.contains($0.id) })
        Log.store.info("deleted finished review worktrees deleted=\(deleted, privacy: .public) failed=\(failures.count, privacy: .public)")
        return failures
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
