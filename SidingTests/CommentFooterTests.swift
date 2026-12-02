import Testing
@testable import Siding

struct CommentFooterTests {
    @Test func appendsTrimmedFooterAfterBlankLine() {
        #expect(CommentFooter.appending("\n フッター \n", to: "本文\n\n  \n") == "本文\n\nフッター")
    }

    @Test func blankFooterKeepsBodyAsIs() {
        #expect(CommentFooter.appending("", to: "本文\n") == "本文\n")
        #expect(CommentFooter.appending(" \n\t", to: "本文\n") == "本文\n")
    }

    @Test func keepsFooterLines() {
        #expect(CommentFooter.appending("1 行目\n2 行目", to: "本文") == "本文\n\n1 行目\n2 行目")
    }
}
