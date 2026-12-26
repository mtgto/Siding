import SwiftUI

/// テストのホストとして起動されたときは、SidingApp の代わりに何もしないアプリを動かす。
/// SidingApp は起動するだけで本物の UserDefaults・Keychain・Application Support を読み書きし、GitHub に問い合わせる
@main
enum SidingMain {
    static func main() {
        // Xcode がテストバンドルを注入するときに渡す (XCTestConfigurationFilePath は空文字列で渡ってくる)
        if ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil {
            TestHostApp.main()
        } else {
            SidingApp.main()
        }
    }
}

private struct TestHostApp: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}

struct SidingApp: App {
    static let mainWindowID = "main"

    @State private var store: PullRequestStore
    @State private var reviewWorktrees: ReviewWorktreeStore

    init() {
        // PullRequestStore がアーカイブや設定を読む前に、サンドボックスだったころのデータを持ってくる
        SandboxMigration.migrateIfNeeded(defaults: .standard, appSupport: .applicationSupportDirectory)
        _store = State(initialValue: PullRequestStore(
            defaults: .standard, archiveURL: LiveStorage.archiveURL, tokenStorage: LiveStorage.token))
        _reviewWorktrees = State(initialValue: ReviewWorktreeStore(
            configs: { Array(LiveStorage.workspaceConfigs.configs.values) }, loadToken: LiveStorage.token.load, runner: ProcessRunner()))
    }

    var body: some Scene {
        Window("Siding", id: Self.mainWindowID) {
            ContentView()
                .environment(store)
                .environment(reviewWorktrees)
                .task { store.start() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                OpenPullRequestMenuItem()
                RecentPullRequestsMenu()
            }
            CommandGroup(after: .toolbar) {
                Button("一覧を再読み込み") {
                    Task { await store.refreshAll() }
                    Task { await reviewWorktrees.refresh() }
                }
                .keyboardShortcut("r", modifiers: .command)
                Toggle("Draft のレビュー依頼も表示する", isOn: $store.showsDraftReviewRequests)
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }
            // ⌘P は印刷ではなく、レビューウィンドウのファイル検索に使う
            CommandGroup(replacing: .printItem) {
                QuickOpenMenuItem()
            }
            CommandGroup(replacing: .textEditing) {
                FindMenu()
            }
        }

        WindowGroup("レビュー", for: PRRef.self) { $ref in
            if let ref {
                ReviewWindow(ref: ref)
                    // 一覧の updatedAt から PR の更新に気づくため
                    .environment(store)
                    .environment(reviewWorktrees)
            }
        }
        .defaultSize(width: 1400, height: 900)
        // PR を指定せずに開くと空のウィンドウになるので、ファイルメニューの「新規レビューウィンドウ」は出さない
        .commandsRemoved()

        Window("URL から PR を開く", id: OpenPullRequestView.windowID) {
            OpenPullRequestView()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(store)
        }
    }
}
