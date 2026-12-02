import Foundation

/// 「指摘する」「返信する」で GitHub に積むコメントの末尾に付けるフッター (設定の「一般」で登録する)
nonisolated enum CommentFooter {
    /// UserDefaults のキー
    static let key = "CommentFooter"

    static var saved: String { UserDefaults.standard.string(forKey: key) ?? "" }

    /// フッターが空白だけなら本文をそのまま返す。そうでなければ本文の末尾の空白を落とし、空行を挟んでフッターを付ける
    static func appending(_ footer: String, to body: String) -> String {
        let footer = footer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !footer.isEmpty else { return body }
        var body = body[...]
        while body.last?.isWhitespace == true { body.removeLast() }
        return body + "\n\n" + footer
    }
}
