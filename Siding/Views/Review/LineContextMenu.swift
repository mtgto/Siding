import AppKit
import os

/// 差分ビューの行の右クリックメニュー。SwiftUI の WebView にはコンテキストメニューを差し替える口がないので、
/// JS から右クリックされた行を受け取り、マウスの位置に NSMenu を出す
final class LineContextMenu: NSObject {
    private let reference: CodeReference
    private let claude: ClaudePane?

    private init(reference: CodeReference, claude: ClaudePane?) {
        self.reference = reference
        self.claude = claude
    }

    static func show(for reference: CodeReference, claude: ClaudePane?) {
        // popUp はメニューを閉じるまで戻らないので、その間 target は生きている
        let target = LineContextMenu(reference: reference, claude: claude)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let send = menu.addItem(withTitle: "Claude に送る (\(reference.mention))", action: #selector(sendToClaude), keyEquivalent: "")
        send.target = target
        send.isEnabled = claude?.state == .running
        menu.addItem(withTitle: "パスと行番号をコピー", action: #selector(copyMention), keyEquivalent: "").target = target
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func sendToClaude() {
        Log.review.info("drafting a code reference to claude: \(self.reference.mention, privacy: .public)")
        // 続けて質問を打てるように空白を空けておく
        claude?.draft(reference.mention + " ")
    }

    @objc private func copyMention() {
        NSPasteboard.general.copyString(reference.mention)
    }
}
