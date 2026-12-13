import Foundation

/// 本物の保存先 (UserDefaults.standard、Keychain、Application Support)。
/// アプリ層 (SidingApp とビュー) だけが参照して、Models・Services・Stores には既定値なしの引数で渡す。
/// テストが渡し忘れたらコンパイルが通らないようにするため (scripts/check-real-storage.sh で検査する)
enum LiveStorage {
    /// Application Support/Siding
    private static let directory = URL.applicationSupportDirectory.appending(path: "Siding")

    /// アーカイブした PR のキー
    static let archiveURL = directory.appending(path: "archived.json")
    /// 指摘の決定を置くディレクトリ
    static let findingsRoot = directory.appending(path: "findings")
    /// ローカルの置き場所の作業ディレクトリの既定値
    static let localWorkRoot = directory.appending(path: "worktrees").path(percentEncoded: false)

    static let workspaceConfigs = WorkspaceConfigStore(defaults: .standard)
    static let claudeSessions = ClaudeSessionStore(defaults: .standard)
    static let recentPullRequests = RecentPullRequestStore(defaults: .standard)
    static let reviewLog = ReviewLog(url: directory.appending(path: "review-log.jsonl"))
    static let token = TokenStorage(load: KeychainStore.loadToken, save: { KeychainStore.saveToken($0) }, delete: KeychainStore.deleteToken)

    /// コメントのフッター。設定を変えたらすぐ効くように、読むたびに UserDefaults から読む
    static var commentFooter: String { UserDefaults.standard.string(forKey: CommentFooter.key) ?? "" }
    /// レビューの観点。設定がなければ既定の観点
    static var reviewInstructions: String { UserDefaults.standard.string(forKey: ReviewInstructions.key) ?? ReviewInstructions.defaultText }
}
