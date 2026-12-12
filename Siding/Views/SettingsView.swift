import SwiftUI

struct SettingsView: View {
    enum Tab: String {
        case general, claude, review
    }

    /// レビューウィンドウの「Claude の設定」から Claude のタブを開くために、選択中のタブを保存する
    static let selectedTabKey = "SettingsSelectedTab"
    @AppStorage(selectedTabKey) private var selection = Tab.general

    var body: some View {
        TabView(selection: $selection) {
            SwiftUI.Tab("一般", systemImage: "gearshape", value: Tab.general) {
                GeneralSettingsView()
            }
            SwiftUI.Tab("Claude", systemImage: "terminal", value: Tab.claude) {
                WorkspaceSettingsView()
                    .frame(width: 520, height: 360)
            }
            SwiftUI.Tab("レビュー", systemImage: "checklist", value: Tab.review) {
                ReviewInstructionsSettingsView()
            }
        }
    }
}

private struct GeneralSettingsView: View {
    @Environment(PullRequestStore.self) private var store
    @State private var token = ""
    @AppStorage(CommentFooter.key) private var commentFooter = ""
    @AppStorage(VSCodeLauncher.commandKey) private var vscodeCommand = ""

    var body: some View {
        Form {
            Section {
                SecureField("Personal access token (classic)", text: $token)
                HStack {
                    Spacer()
                    if store.hasToken {
                        Button("削除", role: .destructive) {
                            token = ""
                            store.updateToken("")
                        }
                    }
                    Button("保存") {
                        store.updateToken(token)
                        token = ""
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("GitHub トークン")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.hasToken ? "トークンは Keychain に保存済みです。" : "トークンが未設定です。")
                    Text("classic PAT に `repo` と `notifications` スコープを付けてください (fine-grained PAT は Notifications API 非対応)。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section {
                TextEditor(text: $commentFooter)
                    .font(.body)
                    .frame(minHeight: 60)
            } header: {
                Text("コメントのフッター")
            } footer: {
                Text("「指摘する」「返信する」で積むコメントの末尾に、空行を挟んで付けます。空なら付けません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                TextField("コマンド", text: $vscodeCommand, prompt: Text("code"))
                    .font(.body.monospaced())
            } header: {
                Text("VS Code")
            } footer: {
                Text("レビューウィンドウの「VS Code で開く」で、ローカルの worktree を開くときに実行します。空ならログインシェルの PATH の code を使います。PATH にないときは /usr/local/bin/code のようにフルパスで指定してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("対象の Org / リポジトリ") {
                Text("""
                defaults コマンドで設定します (未設定なら全リポジトリ):
                defaults write net.mtgto.Siding WatchedOwners -array my-org
                defaults write net.mtgto.Siding WatchedRepos -array owner/repo
                """)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
    }
}

/// 設定ウィンドウの「レビュー」タブ。Claude に渡すレビューの観点を書く
private struct ReviewInstructionsSettingsView: View {
    @AppStorage(ReviewInstructions.key) private var instructions = ReviewInstructions.defaultText

    var body: some View {
        Form {
            Section {
                TextEditor(text: $instructions)
                    .font(.body)
                    .frame(minHeight: 200)
                HStack {
                    Spacer()
                    Button("既定に戻す") {
                        UserDefaults.standard.removeObject(forKey: ReviewInstructions.key)
                    }
                    .disabled(instructions == ReviewInstructions.defaultText)
                }
            } header: {
                Text("レビューの観点")
            } footer: {
                Text("Claude のシステムプロンプトに入れます。「Issue がなければ飛ばす」「CI が通れば十分な PR もある」のように、PR によって観点を使い分ける条件もここに書きます。変更は次に Claude を起動 (再接続) したときから効きます。空なら観点を指示しません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding()
    }
}
