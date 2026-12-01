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
}
