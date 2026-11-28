import Foundation

/// リポジトリ (`owner/name`) のチェックアウトがどこにあり、Siding の作業ファイルをどこに置くか。
/// パスはどれもコマンドが実行される側 (ローカルなら Mac、Pod なら Pod の中) のパス。
nonisolated struct WorkspaceConfig: Codable, Hashable, Sendable {
    enum Location: Codable, Hashable, Sendable {
        /// Mac のローカルディスク
        case local
        /// `kubectl exec` で入る Pod
        case kubernetes(context: String, namespace: String, pod: String, container: String?)
        /// 利用者が書いた前置きコマンド (`container exec -i siding-spike` など)。前置き + `sh -lc <script>` で実行する
        case custom(prefix: String)
    }

    /// `owner/name`
    var repository: String
    var location: Location
    /// チェックアウトのパス
    var repositoryPath: String
    /// Siding の作業ディレクトリ。リポジトリの外に置く
    var workRoot: String
    /// worktree を作った直後に worktree の中で実行するコマンド (`pnpm install` など)
    var setupCommand: String?

    /// `<workRoot>/<owner>/<name>/pr-<number>`
    func prDirectory(_ ref: PRRef) -> String {
        var root = workRoot
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        return "\(root)/\(ref.owner)/\(ref.name)/pr-\(ref.number)"
    }

    func worktreePath(_ ref: PRRef) -> String {
        prDirectory(ref) + "/worktree"
    }

    /// Claude が書く指摘ファイル。worktree の外に置く
    func findingsPath(_ ref: PRRef) -> String {
        prDirectory(ref) + "/findings.json"
    }

    /// ローカルのときの作業ディレクトリの既定値
    static var defaultLocalWorkRoot: String {
        URL.applicationSupportDirectory.appending(path: "Siding/worktrees").path(percentEncoded: false)
    }
}
