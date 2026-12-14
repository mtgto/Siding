import SwiftUI

/// PR の関係者を選ぶと `@login ` をカーソル位置に入れるメニュー
struct MentionMenu: View {
    /// `@` なしのログイン名。先頭は PR の作者
    let candidates: [String]
    let insert: (String) -> Void

    var body: some View {
        Menu("@ メンション") {
            ForEach(candidates, id: \.self) { login in
                Button("@\(login)") { insert("@\(login) ") }
            }
        }
        .fixedSize()
        .controlSize(.small)
        .disabled(candidates.isEmpty)
        .help("PR の関係者へのメンションをカーソル位置に入れる")
    }
}

/// TextEditor の本文にカーソル位置で文字列を入れる。Cmd+Z で戻せる
enum TextInsertion {
    /// カーソル位置 (範囲を選んでいればそれを置き換える。カーソルがなければ末尾) に入れ、カーソルを入れた文の後ろへ動かす。
    /// メンションは直前が空白でないとリンクにならないので、`@` で始まる文の前が空白でなければ空白を足す
    static func insert(_ text: String, into body: Binding<String>, selection: Binding<TextSelection?>,
                       undoManager: UndoManager?, actionName: String) {
        let current = body.wrappedValue
        let range: Range<String.Index> =
            if case .selection(let range) = selection.wrappedValue?.indices { range } else { current.endIndex..<current.endIndex }
        let needsSpace = text.hasPrefix("@") && range.lowerBound > current.startIndex
            && !current[current.index(before: range.lowerBound)].isWhitespace
        let inserted = needsSpace ? " " + text : text
        let offset = current.distance(from: current.startIndex, to: range.lowerBound) + inserted.count
        var updated = current
        updated.replaceSubrange(range, with: inserted)
        replace(body, with: updated, undoManager: undoManager, actionName: actionName)
        selection.wrappedValue = TextSelection(insertionPoint: updated.index(updated.startIndex, offsetBy: offset))
    }

    /// TextEditor はバインディング経由の変更を取り消し履歴に積まないので、自分で積む
    private static func replace(_ body: Binding<String>, with text: String, undoManager: UndoManager?, actionName: String) {
        let previous = body.wrappedValue
        body.wrappedValue = text
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: undoManager) { _ in
            replace(body, with: previous, undoManager: undoManager, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }
}
