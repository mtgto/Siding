import SwiftUI

/// URL を貼って PR のレビューウィンドウを開く。一覧に出ない PR (クローズ済み、監視していないリポジトリ) も開ける
struct OpenPullRequestView: View {
    static let windowID = "open-pull-request"

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var text = ""

    private var ref: PRRef? { PRRef(text: text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PR の URL")
                .font(.headline)
            TextField("https://github.com/owner/name/pull/123", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(open)
            Text(verbatim: hint)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismissWindow(id: Self.windowID) }
                    .keyboardShortcut(.cancelAction)
                Button("開く", action: open)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ref == nil)
            }
        }
        .padding()
        .frame(width: 460)
    }

    private var hint: String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "owner/name#123 の形式でも開けます" }
        guard let ref else { return "GitHub の PR の URL ではありません" }
        return "\(ref.repository)#\(ref.number) を開きます"
    }

    private func open() {
        guard let ref else { return }
        openWindow(value: ref)
        text = ""
        dismissWindow(id: Self.windowID)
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
