import Foundation

/// PR概要 (タイトル、作者、ブランチ、本文、会話) の HTML 断片を組み立てる。差分ビューの `showOverview` に渡す。
/// テキストとして入れる値はエスケープする。本文と会話は GitHub がサニタイズ済みの `body_html` なのでそのまま入れる。
nonisolated enum OverviewHTML {
    static func render(detail: PRDetail, conversation: [ConversationItem]) -> String {
        var html = """
        <h1>\(escape(detail.title))</h1>
        <div class="meta">\(escape(detail.authorLogin ?? "(不明)")) が \
        <code>\(escape(detail.headRef))</code> → <code>\(escape(detail.baseRef))</code> へのマージを依頼\
        \(detail.isDraft ? " (Draft)" : "")</div>
        <section class="body">\(detail.bodyHTML.isEmpty ? "<p class=\"meta\">説明はありません</p>" : detail.bodyHTML)</section>
        """
        for item in conversation {
            html += """

            <section class="conversation-item">
              <div class="conversation-header"><strong>\(escape(item.authorLogin ?? "(不明)"))</strong> \
            \(escape(label(for: item.kind))) <a href="\(escape(item.url.absoluteString))">\(escape(item.createdAt.formatted(date: .numeric, time: .shortened)))</a></div>
              <div class="conversation-body">\(item.bodyHTML)</div>
            </section>
            """
        }
        return html
    }

    private static func label(for kind: ConversationItem.Kind) -> String {
        switch kind {
        case .comment: "がコメント"
        case .review(state: "APPROVED"): "が承認"
        case .review(state: "CHANGES_REQUESTED"): "が変更を要求"
        case .review(state: "DISMISSED"): "のレビュー (却下済み)"
        case .review: "がレビュー"
        }
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
