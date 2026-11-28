import Foundation


/// シェルに渡す値のクォート。パス、ブランチ名、プロンプトなどはすべてこれを通す
nonisolated enum ShellQuote {
    /// シングルクォートで囲む。中の `'` は `'\''` にする
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
