import Foundation

nonisolated struct FuzzyMatch: Sendable, Equatable {
    let candidate: String
    let score: Int
    /// 一致した文字の位置 (Character 単位)。表示で太字にする
    let matchedIndices: [Int]
}

/// ⌘P のあいまい検索。クエリの文字が順に部分列として現れれば一致とし、より「それらしい」一致を上に並べる。
nonisolated enum FuzzyMatcher {
    private static let baseScore = 1
    /// 単語の先頭 (`/` `_` `-` `.` 空白の直後、小文字→大文字の境目、先頭) での一致
    private static let wordStartBonus = 8
    /// ファイル名部分 (最後の `/` より後) での一致
    private static let fileNameBonus = 6
    /// 直前の文字に続けての一致。単語の先頭より強くして、連続した一致を優先する
    private static let consecutiveBonus = 10

    static func match(_ query: String, in candidates: [String], limit: Int = 50) -> [FuzzyMatch] {
        FuzzyIndex(candidates).match(query, limit: limit)
    }

    /// 候補 1 件分の前処理の結果
    fileprivate struct Prepared: Sendable {
        let candidate: String
        let length: Int
        let codes: [UInt32]
        let bonuses: [Int]
    }

    fileprivate static func prepare(_ candidate: String) -> Prepared {
        let characters = Array(candidate)
        let codes = characters.map(code)
        let lastSlash = codes.lastIndex(of: 0x2F) ?? -1
        var bonuses = [Int](repeating: baseScore, count: characters.count)
        for j in 0..<characters.count {
            let isWordStart = j == 0 || "/_-. ".contains(characters[j - 1]) || (characters[j - 1].isLowercase && characters[j].isUppercase)
            if isWordStart { bonuses[j] += wordStartBonus }
            if j > lastSlash { bonuses[j] += fileNameBonus }
        }
        return Prepared(candidate: candidate, length: characters.count, codes: codes, bonuses: bonuses)
    }

    fileprivate static func needle(_ query: String) -> [UInt32] {
        query.map(code)
    }

    fileprivate static func code(_ character: Character) -> UInt32 {
        if let ascii = character.asciiValue {
            return UInt32(ascii >= 0x41 && ascii <= 0x5A ? ascii + 0x20 : ascii)
        }
        return character.lowercased().unicodeScalars.first?.value ?? 0
    }

    /// 動的計画法で、合計スコアが最大になる一致の位置を選ぶ。一致しなければ nil
    /// `best` と `parent` は呼び出し側で使い回す作業用の配列 (候補ごとに確保しないため)
    fileprivate static func align(needle: [UInt32], haystack: [UInt32], bonuses: [Int],
                                  best: inout [Int], parent: inout [Int]) -> (score: Int, indices: [Int])? {
        let n = needle.count
        let m = haystack.count
        guard n <= m, isSubsequence(needle, of: haystack) else { return nil }

        let impossible = Int.min / 2
        // best[i * m + j]: needle[0...i] を、needle[i] を haystack[j] に一致させて並べたときの最大スコア
        if best.count < n * m {
            best = [Int](repeating: impossible, count: n * m)
            parent = [Int](repeating: -1, count: n * m)
        } else {
            for k in 0..<(n * m) { best[k] = impossible }
        }
        for j in 0..<m where haystack[j] == needle[0] {
            best[j] = bonuses[j]
        }
        if n > 1 {
            for i in 1..<n {
                let row = i * m
                let previousRow = row - m
                // j より前で前の行が最大になる位置 (連続しない場合の遷移元)
                var runningMax = impossible
                var runningArg = -1
                for j in 1..<m {
                    let previous = best[previousRow + j - 1]
                    if previous > runningMax {
                        runningMax = previous
                        runningArg = j - 1
                    }
                    guard haystack[j] == needle[i] else { continue }
                    let consecutive = previous == impossible ? impossible : previous + consecutiveBonus
                    if consecutive > impossible, consecutive >= runningMax {
                        best[row + j] = consecutive + bonuses[j]
                        parent[row + j] = j - 1
                    } else if runningMax > impossible {
                        best[row + j] = runningMax + bonuses[j]
                        parent[row + j] = runningArg
                    }
                }
            }
        }

        let lastRow = (n - 1) * m
        var end = -1
        var endScore = impossible
        for j in 0..<m where best[lastRow + j] > endScore {
            endScore = best[lastRow + j]
            end = j
        }
        guard end >= 0 else { return nil }
        var indices = [Int](repeating: 0, count: n)
        var j = end
        for i in stride(from: n - 1, through: 0, by: -1) {
            indices[i] = j
            j = parent[i * m + j]
        }
        return (endScore, indices)
    }

    private static func isSubsequence(_ needle: [UInt32], of haystack: [UInt32]) -> Bool {
        var i = 0
        for c in haystack where i < needle.count && c == needle[i] {
            i += 1
        }
        return i == needle.count
    }
}

/// ⌘P の候補を前処理しておき、キー入力ごとにはマッチングだけを行う。
/// 候補 (PR の変更ファイル) は PR を開いている間は変わらないので、ウィンドウで 1 回作ればよい。
nonisolated struct FuzzyIndex: Sendable {
    private let prepared: [FuzzyMatcher.Prepared]

    init(_ candidates: [String]) {
        prepared = candidates.map(FuzzyMatcher.prepare)
    }

    func match(_ query: String, limit: Int = 50) -> [FuzzyMatch] {
        let needle = FuzzyMatcher.needle(query)
        if needle.isEmpty {
            return prepared.prefix(limit).map { FuzzyMatch(candidate: $0.candidate, score: 0, matchedIndices: []) }
        }
        var matches: [(offset: Int, length: Int, match: FuzzyMatch)] = []
        var best: [Int] = []
        var parent: [Int] = []
        for (offset, item) in prepared.enumerated() {
            guard let result = FuzzyMatcher.align(needle: needle, haystack: item.codes, bonuses: item.bonuses,
                                                  best: &best, parent: &parent) else { continue }
            matches.append((offset, item.length, FuzzyMatch(candidate: item.candidate, score: result.score, matchedIndices: result.indices)))
        }
        // スコアの高い順、同点なら短いパス、それも同じなら元の順
        matches.sort { lhs, rhs in
            if lhs.match.score != rhs.match.score { return lhs.match.score > rhs.match.score }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            return lhs.offset < rhs.offset
        }
        return matches.prefix(limit).map(\.match)
    }
}
