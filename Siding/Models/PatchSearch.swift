import Foundation

/// unified diff (GitHub の patch) の 1 行
nonisolated struct PatchLine: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case deletion, addition, context
    }

    let kind: Kind
    /// 削除行は変更前、それ以外は変更後のファイルの行番号
    let number: Int
    /// 先頭の `+` `-` ` ` を除いた内容
    let text: String

    /// 差分ビューで行を探すときの向き。削除行は変更前 (LEFT)、追加行と変更のない行は変更後 (RIGHT)
    var side: DiffSide { kind == .deletion ? .left : .right }

    /// hunk のヘッダ (`@@ -a,b +c,d @@`) から行番号を数える。`\ No newline at end of file` と hunk の外の行は飛ばす
    static func parse(_ patch: String) -> [PatchLine] {
        var lines: [PatchLine] = []
        var old = 0
        var new = 0
        var inHunk = false
        // 改行コードが CRLF のファイルでは "\r\n" が 1 文字になるので、Character ではなくバイトで分ける
        for raw in patch.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            if raw.starts(with: "@@".utf8) {
                guard let start = hunkStart(Substring(raw)) else {
                    inHunk = false
                    continue
                }
                (old, new) = start
                inHunk = true
                continue
            }
            guard inHunk, let marker = raw.first else { continue }
            var body = raw.dropFirst()
            if body.last == UInt8(ascii: "\r") { body = body.dropLast() }
            let text = String(Substring(body))
            switch marker {
            case UInt8(ascii: "-"):
                lines.append(PatchLine(kind: .deletion, number: old, text: text))
                old += 1
            case UInt8(ascii: "+"):
                lines.append(PatchLine(kind: .addition, number: new, text: text))
                new += 1
            case UInt8(ascii: " "):
                lines.append(PatchLine(kind: .context, number: new, text: text))
                old += 1
                new += 1
            default:
                continue
            }
        }
        return lines
    }

    /// `@@ -12,7 +12,8 @@ 関数名` の 12 と 12。行数は省略されることがある (`@@ -1 +1 @@`)
    private static func hunkStart(_ header: Substring) -> (old: Int, new: Int)? {
        let fields = header.split(separator: " ", maxSplits: 3)
        guard fields.count >= 3, fields[0] == "@@", fields[1].hasPrefix("-"), fields[2].hasPrefix("+"),
              let old = Int(fields[1].dropFirst().prefix { $0 != "," }),
              let new = Int(fields[2].dropFirst().prefix { $0 != "," })
        else { return nil }
        return (old, new)
    }
}

/// PR 全体の検索 (⇧⌘F) で一致した行
nonisolated struct PatchMatch: Hashable, Sendable {
    let path: String
    let line: PatchLine
    /// `line.text` の中で一致した範囲 (強調して表示する)
    let matchRange: Range<String.Index>
}

nonisolated struct PatchSearchResult: Equatable, Sendable {
    /// ファイルの順、ファイルの中では差分の順
    let matches: [PatchMatch]
    /// 件数の上限で打ち切った
    let isTruncated: Bool
}

/// PR 全体の検索 (⇧⌘F) の対象。ファイルの patch を行に分け、検索用に小文字にした内容と一緒に持つ
nonisolated struct PatchIndex: Sendable {
    private struct Entry: Sendable {
        let path: String
        let line: PatchLine
        let folded: String
    }

    private let entries: [Entry]
    /// GitHub が patch を返さなかった (バイナリや大きすぎる) ので検索できないファイルの数
    let unsearchableFileCount: Int

    init(_ files: [FileChange]) {
        entries = files.flatMap { file in
            PatchLine.parse(file.patch ?? "").map { Entry(path: file.path, line: $0, folded: $0.text.lowercased()) }
        }
        unsearchableFileCount = files.count { $0.patch == nil }
    }

    /// 大文字小文字を区別せずに `query` を含む行を、`limit` 件まで返す
    func search(_ query: String, limit: Int = 500) -> PatchSearchResult {
        let needle = Array(query.lowercased().utf8)
        guard !needle.isEmpty else { return PatchSearchResult(matches: [], isTruncated: false) }
        var matches: [PatchMatch] = []
        for entry in entries where Self.contains(entry.folded, needle) {
            if matches.count == limit { return PatchSearchResult(matches: matches, isTruncated: true) }
            let text = entry.line.text
            // 小文字にすると長さが変わる文字があるので、強調する範囲は元の行で探し直す
            let range = text.range(of: query, options: .caseInsensitive) ?? text.startIndex..<text.startIndex
            matches.append(PatchMatch(path: entry.path, line: entry.line, matchRange: range))
        }
        return PatchSearchResult(matches: matches, isTruncated: false)
    }

    /// 大きな PR でも打つたびに検索できるよう、小文字にした行をバイト列のまま memmem で探す
    /// (手元のリリースビルドで 20 万行を 12ms。Foundation の大文字小文字を無視する range(of:) は 1.6 秒かかった)
    private static func contains(_ haystack: String, _ needle: [UInt8]) -> Bool {
        haystack.utf8.withContiguousStorageIfAvailable { haystack in
            needle.withUnsafeBufferPointer { needle in
                memmem(haystack.baseAddress, haystack.count, needle.baseAddress, needle.count) != nil
            }
        } ?? (haystack.utf8.firstRange(of: needle) != nil)
    }
}
