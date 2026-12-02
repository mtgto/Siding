import SwiftUI

/// ⌘P で開くファイル名のあいまい検索。上下キーで選び Enter で開く。
struct QuickOpenView: View {
    /// 先頭が「PR概要」、残りは変更ファイルのパス
    let index: FuzzyIndex
    let onSelect: (ReviewItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// クエリが変わったときだけ計算し直す (上下キーで選ぶたびに走らせない)
    @State private var results: [FuzzyMatch] = []
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    static let overviewCandidate = "PR概要"

    var body: some View {
        VStack(spacing: 0) {
            TextField("ファイル名で検索", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($focused)
                .onChange(of: query, initial: true) { _, query in
                    results = index.match(query)
                    highlighted = 0
                }
                .onKeyPress(.downArrow) {
                    highlighted = min(highlighted + 1, max(results.count - 1, 0))
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    highlighted = max(highlighted - 1, 0)
                    return .handled
                }
                .onSubmit { choose(at: highlighted) }
            Divider()
            ScrollViewReader { proxy in
                List(Array(results.enumerated()), id: \.element.candidate) { offset, match in
                    HighlightedText(match: match)
                        .listRowBackground(offset == highlighted ? Color.accentColor.opacity(0.25) : Color.clear)
                        .contentShape(.rect)
                        .onTapGesture { choose(at: offset) }
                        .id(offset)
                }
                .onChange(of: highlighted) { _, value in proxy.scrollTo(value) }
            }
        }
        .frame(width: 560, height: 420)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    private func choose(at offset: Int) {
        guard results.indices.contains(offset) else { return }
        let candidate = results[offset].candidate
        onSelect(candidate == Self.overviewCandidate ? .overview : .file(candidate))
        dismiss()
    }
}

/// 一致した文字を太字にして表示する
private struct HighlightedText: View {
    let match: FuzzyMatch

    var body: some View {
        let matched = Set(match.matchedIndices)
        var attributed = AttributedString()
        for (offset, character) in match.candidate.enumerated() {
            var part = AttributedString(String(character))
            if matched.contains(offset) {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.foregroundColor = .accentColor
            }
            attributed += part
        }
        return Text(attributed)
            .lineLimit(1)
            .truncationMode(.head)
    }
}
