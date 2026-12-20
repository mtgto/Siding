import Foundation

/// 対象とする Org/ユーザー と リポジトリ。どちらも空なら全リポジトリが対象。
/// UserDefaults の `WatchedOwners` / `WatchedRepos` / `ExcludedRepos` (文字列配列) から読む。
nonisolated struct RepositoryFilter: Equatable, Sendable {
    static let ownersKey = "WatchedOwners"
    static let reposKey = "WatchedRepos"
    static let excludedReposKey = "ExcludedRepos"
    /// GitHub search のクエリ長の上限
    static let maxQueryLength = 256

    var owners: [String]
    var repos: [String]
    /// 対象から外すリポジトリ (`owner/name`)。owners に含まれていても除外する
    var excludedRepos: [String]

    init(owners: [String] = [], repos: [String] = [], excludedRepos: [String] = []) {
        self.owners = owners.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        self.repos = repos.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        self.excludedRepos = excludedRepos.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0 != "" }
    }

    init(defaults: UserDefaults) {
        self.init(
            owners: defaults.stringArray(forKey: Self.ownersKey) ?? [],
            repos: defaults.stringArray(forKey: Self.reposKey) ?? [],
            excludedRepos: defaults.stringArray(forKey: Self.excludedReposKey) ?? []
        )
    }

    var isEmpty: Bool { owners.isEmpty && repos.isEmpty }

    /// `owner/name` が対象かどうか
    func matches(_ nameWithOwner: String) -> Bool {
        if isEmpty { return true }
        let name = nameWithOwner.lowercased()
        // exlcuded を最優先で見る
        let repoName = name.split(separator: "/")[1]
        if excludedRepos.contains(name) { return false }
        if repos.contains(name) { return true }
        guard let owner = name.split(separator: "/").first else { return false }
        return owners.contains(String(owner))
    }

    /// search クエリに修飾子を足す。長さ制限を超える場合は修飾子なし
    /// (その場合もクライアント側で `matches` により絞り込む)。
    func searchQuery(base: String) -> String {
        if isEmpty { return base }
        let qualifiers = owners.map { "user:\($0)" } + repos.map { "repo:\($0)" } + excludedRepos.map { "-repo:\($0)" }
        let query = ([base] + qualifiers).joined(separator: " ")
        return query.count <= 256 ? query : base
    }
}
