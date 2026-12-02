import os
import SwiftUI

/// URL を貼って PR のレビューウィンドウを開く。一覧に出ない PR (クローズ済み、監視していないリポジトリ) も開ける
struct OpenPullRequestView: View {
    static let windowID = "open-pull-request"

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var text = ""
    @FocusState private var isFieldFocused: Bool

    private var ref: PRRef? { PRRef(text: text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PR の URL")
                .font(.headline)
            // 文字列リテラルの見出しは Markdown として読まれ、URL がリンクの色になるので verbatim のプロンプトにする
            TextField("PR の URL", text: $text, prompt: Text(verbatim: "https://github.com/owner/name/pull/123"))
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit(open)
            Text(verbatim: hint)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button("開く", action: open)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ref == nil)
            }
        }
        .padding()
        .frame(width: 460)
        // 開いてすぐ貼り付けられるように
        .defaultFocus($isFieldFocused, true)
    }

    private var hint: String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "owner/name#123 の形式でも開けます" }
        guard let ref else { return "github.com の PR の URL ではありません" }
        return "\(ref.repository)#\(ref.number) を開きます"
    }

    private func open() {
        guard let ref else { return }
        openWindow(value: ref)
        close()
    }

    /// 次に開いたときに前の入力が残らないように消してから閉じる
    private func close() {
        text = ""
        dismissWindow(id: Self.windowID)
    }
}

/// ファイルメニューの「最近開いた PR」
struct RecentPullRequestsMenu: View {
    @Environment(\.openWindow) private var openWindow
    @State private var recents = LiveStorage.recentPullRequests

    var body: some View {
        Menu("最近開いた PR") {
            ForEach(recents.items, id: \.ref) { item in
                Button {
                    Log.review.info("opening a recent pull request \(item.ref.repository, privacy: .public)#\(item.ref.number, privacy: .public)")
                    openWindow(value: item.ref)
                } label: {
                    Text(verbatim: "\(item.title) (\(item.ref.repository)#\(item.ref.number))")
                }
            }
            Divider()
            Button("メニューを消去") { recents.clear() }
                .disabled(recents.items.isEmpty)
        }
    }
}

/// ファイルメニューの「URL から PR を開く…」
struct OpenPullRequestMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("URL から PR を開く…") { openWindow(id: OpenPullRequestView.windowID) }
            .keyboardShortcut("o", modifiers: [.command, .shift])
    }
}
