import Foundation
import Testing
@testable import Siding

struct DiffPayloadTests {
    private func thread(id: String, line: Int?, isOutdated: Bool = false) -> ReviewThread {
        ReviewThread(id: id, path: "a.rb", line: line, originalLine: line ?? 3, diffSide: .right, isResolved: false,
                     isOutdated: isOutdated,
                     comments: [ReviewComment(id: "c-\(id)", authorLogin: nil, bodyHTML: "<p>x</p>",
                                              createdAt: Date(timeIntervalSince1970: 0),
                                              url: URL(string: "https://github.com/o/r/pull/1")!, isPending: false)])
    }

    @Test func encodesMissingBaseContentAsNull() throws {
        let payload = FilePayload(path: "a.rb", previousPath: nil, baseContent: nil, headContent: "x", threads: [], outdatedThreads: [])
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(json.contains(#""baseContent":null"#))
        #expect(json.contains(#""previousPath":null"#))
        #expect(json.contains(#""headContent":"x""#))
        #expect(json.contains(#""isUnchanged":false"#))
    }

    @Test func fileWithTheSameContentOnBothSidesIsUnchanged() throws {
        let payload = FilePayload(path: "a.rb", previousPath: nil, baseContent: "x", headContent: "x", threads: [], outdatedThreads: [])
        #expect(payload.isUnchanged)
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(json.contains(#""isUnchanged":true"#))
    }

    @Test func onlyThreadsWithSubmittedCommentsCanBeResolved() throws {
        let submitted = ThreadPayload.from(thread(id: "t", line: 3))
        #expect(submitted.canResolve)
        let json = String(decoding: try JSONEncoder().encode(submitted), as: UTF8.self)
        #expect(json.contains(#""canResolve":true"#))

        // 積んだばかりの指摘 (未送信のコメントだけ) はまだ GitHub で resolve できない
        let pending = ReviewThread(
            id: "p", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false,
            comments: [ReviewComment(id: "c-p", authorLogin: "me", bodyHTML: "", createdAt: Date(timeIntervalSince1970: 0),
                                     url: URL(string: "https://github.com/o/r/pull/1")!, isPending: true)])
        #expect(!ThreadPayload.from(pending).canResolve)
    }

    @Test func onlyMyPendingCommentsCanBeEdited() throws {
        func comment(_ id: String, mine: Bool, pending: Bool) -> ReviewComment {
            ReviewComment(id: id, authorLogin: nil, bodyHTML: "", createdAt: Date(timeIntervalSince1970: 0),
                          url: URL(string: "https://github.com/o/r/pull/1")!, isPending: pending, isMine: mine)
        }
        let payload = ThreadPayload.from(ReviewThread(
            id: "t", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false,
            comments: [comment("sent", mine: true, pending: false), comment("other", mine: false, pending: true),
                       comment("mine", mine: true, pending: true)]))
        #expect(payload.comments.map(\.canEdit) == [false, false, true])
        #expect(payload.comments.map(\.canDelete) == [false, false, true])
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(json.contains(#""id":"mine""#))
        #expect(json.contains(#""canEdit":true"#))

        // スレッドの最初のコメントも消せる (やり直しで記録をなくした古い指摘のコメントを消せるように)
        let queued = ThreadPayload.from(ReviewThread(
            id: "q", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false,
            comments: [comment("finding", mine: true, pending: true)]))
        #expect(queued.comments.map(\.canEdit) == [true])
        #expect(queued.comments.map(\.canDelete) == [true])
    }

    @Test func marksThreadsWithReplyDrafts() throws {
        let file = FilePayload(path: "a.rb", previousPath: nil, baseContent: nil, headContent: "x",
                               threads: [ThreadPayload.from(thread(id: "a", line: 1)), ThreadPayload.from(thread(id: "b", line: 2))],
                               outdatedThreads: [ThreadPayload.from(thread(id: "c", line: nil, isOutdated: true))])
        #expect(file.threads.allSatisfy { !$0.hasReplyDraft })
        let marked = file.withReplyDrafts(["b", "c"])
        #expect(marked.threads.map(\.hasReplyDraft) == [false, true])
        #expect(marked.outdatedThreads.map(\.hasReplyDraft) == [true])
        let json = String(decoding: try JSONEncoder().encode(marked.threads[1]), as: UTF8.self)
        #expect(json.contains(#""hasReplyDraft":true"#))
        // 下書きが消えたら印も外れる
        #expect(marked.withReplyDrafts([]).threads.allSatisfy { !$0.hasReplyDraft })
    }

    @Test func encodesThreadWithoutLineAsNullAndAuthorAsNull() throws {
        let payload = ThreadPayload.from(thread(id: "t", line: nil, isOutdated: true))
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(json.contains(#""line":null"#))
        #expect(json.contains(#""author":null"#))
        #expect(json.contains(#""side":"RIGHT""#))
        #expect(json.contains(#""createdAt":"1970-01-01T00:00:00Z""#))
    }

    @Test func outdatedOrLinelessThreadsGoToOutdatedThreads() {
        let (current, outdated) = ThreadPayload.split([
            thread(id: "current", line: 5),
            thread(id: "outdated", line: 7, isOutdated: true),
            thread(id: "lineless", line: nil),
        ])
        #expect(current.map(\.id) == ["current"])
        #expect(outdated.map(\.id) == ["outdated", "lineless"])
    }

    private func finding(line: Int?, startLine: Int? = nil) -> Finding {
        Finding(id: "f1", severity: .ask, path: "a.rb", line: line, startLine: startLine, side: .left, commit: nil,
                title: "題名", body: "本文", suggestion: nil, verified: nil, source: .myReview)
    }

    @Test func encodesFindingWithNullStartLine() throws {
        let payload = FindingPayload.from(finding(line: 7))
        let json = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        #expect(json.contains(#""startLine":null"#))
        #expect(json.contains(#""line":7"#))
        #expect(json.contains(#""severity":"ask""#))
        #expect(json.contains(#""side":"LEFT""#))
        #expect(json.contains(#""id":"f1""#))
        // Swift の JSONEncoder は nil のキーを省くが、JS は null を期待するので明示的に書く
        #expect(json.contains(#""suggestion":null"#))
        #expect(json.contains(#""verified":null"#))
        #expect(json.contains(#""fixProgress":"none""#))
        #expect(json.contains(#""isStale":false"#))
        #expect(json.contains(#""canAskClaude":false"#))
    }

    @Test func payloadCarriesProgressAndFlags() throws {
        let payload = FindingPayload.from(
            finding(line: 7), fixProgress: .trying(since: .now), isStale: true, canAskClaude: true)
        #expect(payload.fixProgress == .trying)
        #expect(payload.isStale)
        #expect(payload.canAskClaude)
    }

    @Test func encodesFindingOnTheWholeFileWithNullLine() throws {
        let json = String(decoding: try JSONEncoder().encode(FindingPayload.from(finding(line: nil))), as: UTF8.self)
        #expect(json.contains(#""line":null"#))
    }

    @Test func codeReferenceOnTheHeadSideIsAnAtMentionWithLines() {
        #expect(CodeReference(path: "Siding/SidingApp.swift", side: .right, lines: 10...10).mention == "@Siding/SidingApp.swift#L10")
        #expect(CodeReference(path: "a.rb", side: .right, lines: 10...12).mention == "@a.rb#L10-12")
        #expect(CodeReference(path: "docs/a b.md", side: .right, lines: 3...3).mention == ##"@"docs/a b.md"#L3"##)
    }

    @Test func codeReferenceOnTheBaseSideIsNotAnAtMention() {
        // worktree は head なので、変更前の行番号で @ を付けると違う行を渡してしまう
        #expect(CodeReference(path: "a.rb", side: .left, lines: 4...5).mention == "a.rb の変更前の L4-5")
    }
}
