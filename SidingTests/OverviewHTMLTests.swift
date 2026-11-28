import Foundation
import Testing
@testable import Siding

struct OverviewHTMLTests {
    private func detail(title: String = "Add feature", author: String? = "alice", body: String = "<p>hi</p>") -> PRDetail {
        PRDetail(title: title, bodyHTML: body, authorLogin: author, htmlURL: URL(string: "https://github.com/o/r/pull/1")!,
                 baseRef: "main", headRef: "feature/x", baseSHA: "a", headSHA: "b", isDraft: false)
    }

    private func item(_ id: String, author: String, body: String, kind: ConversationItem.Kind) -> ConversationItem {
        ConversationItem(id: id, authorLogin: author, bodyHTML: body, createdAt: Date(timeIntervalSince1970: 0),
                         url: URL(string: "https://github.com/o/r/pull/1#\(id)")!, kind: kind)
    }

    @Test func escapesTitleAndAuthor() {
        let html = OverviewHTML.render(detail: detail(title: "<script>alert(1)</script>", author: "a&b"), conversation: [])
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(!html.contains("<script>"))
        #expect(html.contains("a&amp;b"))
    }

    @Test func includesBranchesAndBodyHTMLAsIs() {
        let html = OverviewHTML.render(detail: detail(), conversation: [])
        #expect(html.contains("<p>hi</p>"))
        #expect(html.contains("main"))
        #expect(html.contains("feature/x"))
    }

    @Test func showsPlaceholderWhenBodyIsEmpty() {
        let html = OverviewHTML.render(detail: detail(body: ""), conversation: [])
        #expect(html.contains("説明はありません"))
    }

    @Test func listsConversationInGivenOrderWithReviewState() throws {
        let html = OverviewHTML.render(detail: detail(), conversation: [
            item("r1", author: "carol", body: "<p>please fix</p>", kind: .review(state: "CHANGES_REQUESTED")),
            item("c1", author: "bob", body: "<p>done</p>", kind: .comment),
        ])
        let carol = try #require(html.range(of: "carol"))
        let bob = try #require(html.range(of: "bob"))
        #expect(carol.lowerBound < bob.lowerBound)
        #expect(html.contains("変更を要求"))
        #expect(html.contains("<p>please fix</p>"))
    }
}
