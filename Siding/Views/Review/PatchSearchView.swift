import os
import SwiftUI

/// PR 全体の検索で入力した文字と選んでいる結果。ウィンドウが持ち、次に開いたときに続きから検索できるようにする
struct PatchSearchQuery {
    var text = ""
    var highlighted = 0
}

/// ⇧⌘F で開く PR 全体の検索。表示中の範囲の差分から行を探し、上下キー (または Ctrl+N / Ctrl+P) で選び Enter で開く。
struct PatchSearchView: View {
    let index: PatchIndex
    @Binding var search: PatchSearchQuery
    let onSelect: (PatchMatch) -> Void
    @Environment(\.dismiss) private var dismiss
    /// クエリが変わったときだけ検索し直す (上下キーで選ぶたびに走らせない)
    @State private var result = PatchSearchResult(matches: [], isTruncated: false)
    @FocusState private var focused: Bool

    static let limit = 500

    var body: some View {
        VStack(spacing: 0) {
            TextField("PR 全体を検索", text: $search.text)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($focused)
                .onChange(of: search.text) { _, query in
                    runSearch(query)
                    search.highlighted = 0
                }
                .onKeyPress(phases: [.down, .repeat]) { press in
                    guard let step = Self.step(for: press) else { return .ignored }
                    search.highlighted = min(max(search.highlighted + step, 0), max(result.matches.count - 1, 0))
                    return .handled
                }
                .onSubmit { choose(at: search.highlighted) }
            Divider()
            ScrollViewReader { proxy in
                List {
                    ForEach(groups, id: \.path) { group in
                        Section {
                            ForEach(group.rows, id: \.offset) { offset, match in
                                PatchMatchRow(match: match)
                                    .listRowBackground(offset == search.highlighted ? Color.accentColor.opacity(0.25) : Color.clear)
                                    .contentShape(.rect)
                                    .onTapGesture { choose(at: offset) }
                                    .id(offset)
                            }
                        } header: {
                            Text(verbatim: group.path)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
                .overlay {
                    if !search.text.isEmpty && result.matches.isEmpty {
                        ContentUnavailableView.search(text: search.text)
                    }
                }
                .onChange(of: search.highlighted) { _, value in proxy.scrollTo(value) }
                .onAppear {
                    // 前回の検索の続き。差分が変わっていることがあるので検索し直し、選んでいた結果を見せる
                    runSearch(search.text)
                    search.highlighted = min(search.highlighted, max(result.matches.count - 1, 0))
                    proxy.scrollTo(search.highlighted, anchor: .center)
                }
            }
            if result.isTruncated || index.unsearchableFileCount > 0 {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    if result.isTruncated {
                        Text("最初の \(Self.limit) 件を表示しています")
                    }
                    if index.unsearchableFileCount > 0 {
                        Text("GitHub が差分を返さなかった \(index.unsearchableFileCount) ファイル (バイナリや大きなファイル) は検索していません")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
        .frame(width: 720, height: 480)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    private func runSearch(_ query: String) {
        result = index.search(query, limit: Self.limit)
        Log.review.debug("searched the pull request query=\(query, privacy: .public) matches=\(result.matches.count, privacy: .public) truncated=\(result.isTruncated, privacy: .public)")
    }

    /// 結果を選ぶキー。上下キーと、Emacs と同じ Ctrl+N / Ctrl+P
    private static func step(for press: KeyPress) -> Int? {
        switch press.key {
        case .downArrow: 1
        case .upArrow: -1
        case "n" where press.modifiers == .control: 1
        case "p" where press.modifiers == .control: -1
        default: nil
        }
    }

    /// 一致した行をファイルごとにまとめる。offset は上下キーで選ぶときの通し番号
    private var groups: [(path: String, rows: [(offset: Int, match: PatchMatch)])] {
        var groups: [(path: String, rows: [(offset: Int, match: PatchMatch)])] = []
        for (offset, match) in result.matches.enumerated() {
            if groups.last?.path == match.path {
                groups[groups.count - 1].rows.append((offset, match))
            } else {
                groups.append((match.path, [(offset, match)]))
            }
        }
        return groups
    }

    private func choose(at offset: Int) {
        guard result.matches.indices.contains(offset) else { return }
        onSelect(result.matches[offset])
        dismiss()
    }
}

/// 行番号、差分の記号 (+ / -)、一致した部分を強調した行の内容
private struct PatchMatchRow: View {
    let match: PatchMatch

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(match.line.number)")
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)
            Text(verbatim: marker)
                .foregroundStyle(markerColor)
            Text(highlightedText)
                .lineLimit(1)
        }
        .font(.system(.body, design: .monospaced))
    }

    private var marker: String {
        switch match.line.kind {
        case .deletion: "-"
        case .addition: "+"
        case .context: " "
        }
    }

    private var markerColor: Color {
        switch match.line.kind {
        case .deletion: .red
        case .addition: .green
        case .context: .secondary
        }
    }

    /// 1 行に収めるので、一致した部分が右に押し出されないよう行頭のインデントは出さない
    private var highlightedText: AttributedString {
        let text = match.line.text
        let range = match.matchRange
        let start = min(text.firstIndex { !$0.isWhitespace } ?? text.endIndex, range.lowerBound)
        var matched = AttributedString(text[range])
        matched.inlinePresentationIntent = .stronglyEmphasized
        matched.foregroundColor = .accentColor
        return AttributedString(text[start..<range.lowerBound]) + matched + AttributedString(text[range.upperBound...])
    }
}
