import Testing
@testable import Siding

struct PatchSearchTests {
    private func file(_ path: String, _ patch: String?) -> FileChange {
        FileChange(path: path, previousPath: nil, status: .modified, additions: 1, deletions: 1, patch: patch)
    }

    private func found(_ result: PatchSearchResult) -> [String] {
        result.matches.map { "\($0.path) \($0.line.side.rawValue) \($0.line.number) \($0.line.text)" }
    }

    private let greet = """
        @@ -10,3 +10,4 @@ func greet()
         let a = 1
        -let name = "old"
        +let name = "New"
        +let extra = "new"
         let b = 2
        @@ -40 +41 @@ func tail()
        -oldTail()
        +newTail()
        """

    @Test func numbersDeletionsByTheOldFileAndOtherLinesByTheNewFile() {
        let index = PatchIndex([file("greet.swift", greet)])
        #expect(found(index.search("let")) == [
            "greet.swift RIGHT 10 let a = 1",
            "greet.swift LEFT 11 let name = \"old\"",
            "greet.swift RIGHT 11 let name = \"New\"",
            "greet.swift RIGHT 12 let extra = \"new\"",
            "greet.swift RIGHT 13 let b = 2",
        ])
        #expect(index.search("let").matches.map(\.line.kind) == [.context, .deletion, .addition, .addition, .context])
    }

    @Test func restartsNumberingAtEachHunk() {
        let index = PatchIndex([file("greet.swift", greet)])
        #expect(found(index.search("Tail(")) == ["greet.swift LEFT 40 oldTail()", "greet.swift RIGHT 41 newTail()"])
    }

    @Test func ignoresCaseAndReportsTheMatchedRange() {
        let result = PatchIndex([file("greet.swift", greet)]).search("NEW")
        #expect(found(result) == [
            "greet.swift RIGHT 11 let name = \"New\"",
            "greet.swift RIGHT 12 let extra = \"new\"",
            "greet.swift RIGHT 41 newTail()",
        ])
        #expect(result.matches.map { String($0.line.text[$0.matchRange]) } == ["New", "new", "new"])
    }

    @Test func searchesFilesInOrderAndCountsFilesWithoutPatch() {
        let index = PatchIndex([
            file("b.swift", "@@ -0,0 +1 @@\n+let target = 1"),
            file("target.png", nil),
            file("a.swift", "@@ -1 +1 @@\n-target\n+other"),
            file("huge.json", nil),
        ])
        #expect(found(index.search("target")) == ["b.swift RIGHT 1 let target = 1", "a.swift LEFT 1 target"])
        #expect(index.unsearchableFileCount == 2)
    }

    @Test func skipsNoNewlineMarkersAndHunkHeaders() {
        let index = PatchIndex([file("a.txt", "@@ -1 +1 @@ newline section\n-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file")])
        #expect(found(index.search("newline")).isEmpty)
        #expect(found(index.search("new")) == ["a.txt RIGHT 1 new"])
    }

    @Test func splitsCRLFLinesWithoutTheCarriageReturn() {
        let index = PatchIndex([file("win.txt", "@@ -1,2 +1,2 @@\r\n first\r\n-second\r\n+Second\r\n")])
        #expect(found(index.search("second")) == ["win.txt LEFT 2 second", "win.txt RIGHT 2 Second"])
    }

    @Test func stopsAtTheLimitAndSaysSo() {
        let patch = "@@ -0,0 +1,3 @@\n+hit\n+hit\n+hit"
        let index = PatchIndex([file("a.txt", patch)])
        #expect(index.search("hit", limit: 2).matches.count == 2)
        #expect(index.search("hit", limit: 2).isTruncated)
        #expect(!index.search("hit", limit: 3).isTruncated)
    }

    @Test func emptyQueryFindsNothing() {
        #expect(PatchIndex([file("greet.swift", greet)]).search("").matches.isEmpty)
    }
}
