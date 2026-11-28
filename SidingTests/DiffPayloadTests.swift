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
}
