import Foundation
import Testing
@testable import Siding

struct FuzzyMatcherTests {
    @Test func matchesSubsequenceCaseInsensitively() {
        let results = FuzzyMatcher.match("usr", in: ["app/models/User.rb", "app/xyz.rb"])
        #expect(results.map(\.candidate) == ["app/models/User.rb"])
        #expect(FuzzyMatcher.match("xyz", in: ["app/models/User.rb"]).isEmpty)
    }

    @Test func prefersFileNameMatchOverDirectory() {
        let results = FuzzyMatcher.match("user", in: ["user/settings/index.ts", "app/models/user.rb"])
        #expect(results.map(\.candidate) == ["app/models/user.rb", "user/settings/index.ts"])
    }

    @Test func prefersConsecutiveAndWordStartMatches() {
        // "co" が連続して単語の先頭に一致する方を上にする
        let results = FuzzyMatcher.match("uco", in: ["ultimate_catalog_old.rb", "users_controller.rb"])
        #expect(results.map(\.candidate) == ["users_controller.rb", "ultimate_catalog_old.rb"])
    }

    @Test func prefersShorterPathOnTie() {
        let results = FuzzyMatcher.match("a", in: ["x/a/long.rb", "x/a.rb"])
        #expect(results.first?.candidate == "x/a.rb")
    }

    @Test func emptyQueryReturnsCandidatesInOrder() {
        let candidates = ["c.rb", "a.rb", "b.rb"]
        #expect(FuzzyMatcher.match("", in: candidates).map(\.candidate) == candidates)
    }

    @Test func returnsMatchedIndicesForHighlighting() {
        #expect(FuzzyMatcher.match("us", in: ["user.rb"]).first?.matchedIndices == [0, 1])
    }

    @Test func limitsNumberOfResults() {
        let candidates = (0..<100).map { "file\($0).rb" }
        #expect(FuzzyMatcher.match("file", in: candidates, limit: 10).count == 10)
    }

    /// キー入力ごとのコスト。候補の前処理 (FuzzyIndex) は PR を開いたときに 1 回だけ行う。
    /// Debug ビルド + カバレッジ計測 + 並列実行で測るので値がばらつく (同じコードで 57〜91ms)。
    /// 上限は桁違いの退行を見つけるためのもの
    @Test func matchesThreeThousandCandidatesQuickly() {
        let candidates = (0..<3000).map { "packages/module\($0 % 40)/src/components/feature\($0)/Component\($0).tsx" }
        let clock = ContinuousClock()
        var index: FuzzyIndex?
        let indexing = clock.measure { index = FuzzyIndex(candidates) }
        let matching = clock.measure { _ = index?.match("compfeat12") }
        #expect(indexing < .milliseconds(500), "indexing: \(indexing)")
        #expect(matching < .milliseconds(200), "matching: \(matching)")
    }
}
