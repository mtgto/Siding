import SwiftUI

@main
struct SidingApp: App {
    @State private var store: PullRequestStore

    init() {
        // PullRequestStore がアーカイブや設定を読む前に、サンドボックスだったころのデータを持ってくる
        SandboxMigration.migrateIfNeeded()
        _store = State(initialValue: PullRequestStore())
    }

    var body: some Scene {
        Window("Siding", id: "main") {
            ContentView()
                .environment(store)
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
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            // ⌘P は印刷ではなく、レビューウィンドウのファイル検索に使う
            CommandGroup(replacing: .printItem) {
                QuickOpenMenuItem()
            }
        }

        WindowGroup("レビュー", for: PRRef.self) { $ref in
            if let ref {
                ReviewWindow(ref: ref)
                    // 一覧の updatedAt から PR の更新に気づくため
                    .environment(store)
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
