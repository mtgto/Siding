import Foundation
import Testing
@testable import Siding

struct ReviewClientDecodingTests {
    @Test func parsesRenamedFileWithPreviousPath() throws {
        let json = #"""
        [
          {"filename":"b/new.rb","previous_filename":"a/old.rb","status":"renamed","additions":1,"deletions":0,"patch":"@@ -1 +1 @@"},
          {"filename":"img.png","status":"added","additions":0,"deletions":0}
        ]
        """#
        let files = try ReviewClient.parseFiles(Data(json.utf8))
        #expect(files[0] == FileChange(path: "b/new.rb", previousPath: "a/old.rb", status: .renamed, additions: 1, deletions: 0, hasPatch: true))
        #expect(files[1].previousPath == nil)
        #expect(files[1].hasPatch == false)
    }

    @Test func parsesUnknownFileStatusAsChanged() throws {
        let json = #"[{"filename":"a.rb","status":"something_new","additions":0,"deletions":0}]"#
        let files = try ReviewClient.parseFiles(Data(json.utf8))
        #expect(files[0].status == .changed)
    }

    @Test func parsesDetailWithHTMLBody() throws {
        let json = #"""
        {"title":"Add feature","body_html":"<p>hello</p>","user":{"login":"alice"},"html_url":"https://github.com/o/r/pull/12",
         "draft":true,"base":{"ref":"main","sha":"base123"},"head":{"ref":"feature","sha":"head456"}}
        """#
        let detail = try ReviewClient.parseDetail(Data(json.utf8))
        #expect(detail.title == "Add feature")
        #expect(detail.bodyHTML == "<p>hello</p>")
        #expect(detail.authorLogin == "alice")
        #expect(detail.htmlURL == URL(string: "https://github.com/o/r/pull/12"))
        #expect(detail.isDraft)
        #expect(detail.baseRef == "main")
        #expect(detail.baseSHA == "base123")
        #expect(detail.headRef == "feature")
        #expect(detail.headSHA == "head456")
    }

    @Test func parsesDetailRequestedReviewersAndTeams() throws {
        let json = #"""
        {"title":"t","html_url":"https://github.com/o/r/pull/1","base":{"ref":"main","sha":"a"},"head":{"ref":"f","sha":"b"},
         "requested_reviewers":[{"login":"bob"}],"requested_teams":[{"slug":"core","name":"Core"}]}
        """#
        let detail = try ReviewClient.parseDetail(Data(json.utf8))
        #expect(detail.requestedReviewers == ["bob"])
        #expect(detail.requestedTeams == ["core"])
    }

    @Test func parsesDetailWithoutBody() throws {
        let json = #"""
        {"title":"t","body_html":null,"user":null,"html_url":"https://github.com/o/r/pull/1",
         "draft":false,"base":{"ref":"main","sha":"a"},"head":{"ref":"f","sha":"b"}}
        """#
        let detail = try ReviewClient.parseDetail(Data(json.utf8))
        #expect(detail.bodyHTML == "")
        #expect(detail.authorLogin == nil)
    }

    @Test func parsesDetailStateOpenClosedMerged() throws {
        func state(_ fields: String) throws -> PRState {
            let json = #"""
            {"title":"t","html_url":"https://github.com/o/r/pull/1",\#(fields),
             "base":{"ref":"main","sha":"a"},"head":{"ref":"f","sha":"b"}}
            """#
            return try ReviewClient.parseDetail(Data(json.utf8)).state
        }
        #expect(try state(#""state":"closed","merged":true"#) == .merged)
        #expect(try state(#""state":"closed","merged":false"#) == .closed)
        #expect(try state(#""state":"closed""#) == .closed)
        #expect(try state(#""state":"open","merged":false"#) == .open)
    }

    @Test func parsesMergeBase() throws {
        let json = #"{"merge_base_commit":{"sha":"abc"},"status":"ahead"}"#
        #expect(try ReviewClient.parseMergeBase(Data(json.utf8)) == "abc")
    }

    @Test func conversationIsSortedByCreatedAtAndSkipsEmptyReviews() throws {
        let comments = #"""
        [{"id":1,"user":{"login":"bob"},"body_html":"<p>late</p>","created_at":"2026-11-03T00:00:00Z","html_url":"https://github.com/o/r/pull/1#issuecomment-1"}]
        """#
        let reviews = #"""
        [
          {"id":2,"user":{"login":"carol"},"body_html":"<p>early</p>","state":"CHANGES_REQUESTED","submitted_at":"2026-11-01T00:00:00Z","html_url":"https://github.com/o/r/pull/1#pullrequestreview-2"},
          {"id":3,"user":{"login":"dave"},"body_html":"","state":"APPROVED","submitted_at":"2026-11-02T00:00:00Z","html_url":"https://github.com/o/r/pull/1#pullrequestreview-3"},
          {"id":4,"user":{"login":"erin"},"body_html":null,"state":"COMMENTED","submitted_at":"2026-11-02T00:00:00Z","html_url":"https://github.com/o/r/pull/1#pullrequestreview-4"}
        ]
        """#
        let items = ReviewClient.mergeConversation(
            comments: try ReviewClient.parseIssueComments(Data(comments.utf8)),
            reviews: try ReviewClient.parseReviews(Data(reviews.utf8))
        )
        #expect(items.map(\.authorLogin) == ["carol", "bob"])
        #expect(items[0].kind == .review(state: "CHANGES_REQUESTED"))
        #expect(items[1].kind == .comment)
        #expect(items[1].bodyHTML == "<p>late</p>")
    }

    @Test func parsesReviewThreadsWithOutdatedAndPending() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"reviewThreads":{
          "pageInfo":{"hasNextPage":true,"endCursor":"Y3Vyc29y"},
          "nodes":[
            {"id":"T1","path":"a.rb","line":null,"originalLine":10,"diffSide":"RIGHT","isResolved":false,"isOutdated":true,
             "comments":{"nodes":[{"id":"C1","author":{"login":"alice"},"body":"old","viewerDidAuthor":false,"originalCommit":null,"bodyHTML":"<p>old</p>","createdAt":"2026-11-01T00:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r1","state":"SUBMITTED"}]}},
            {"id":"T2","path":"b.rb","line":5,"originalLine":5,"diffSide":"LEFT","isResolved":true,"isOutdated":false,
             "comments":{"nodes":[{"id":"C2","author":null,"body":"mine","viewerDidAuthor":true,"originalCommit":null,"bodyHTML":"<p>mine</p>","createdAt":"2026-11-02T00:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r2","state":"PENDING"}]}}
          ]}}}}}
        """#
        let result = try ReviewClient.parseReviewThreads(Data(json.utf8))
        #expect(result.threads.map(\.id) == ["T1", "T2"])
        #expect(result.threads[0].line == nil)
        #expect(result.threads[0].originalLine == 10)
        #expect(result.threads[0].isOutdated)
        #expect(result.threads[0].comments[0].isPending == false)
        #expect(result.threads[1].diffSide == .left)
        #expect(result.threads[1].isResolved)
        #expect(result.threads[1].comments[0].isPending)
        #expect(result.threads[1].comments[0].authorLogin == nil)
        #expect(result.endCursor == "Y3Vyc29y")
    }

    @Test func reviewThreadsWithoutNextPageHaveNoCursor() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":"eA=="},"nodes":[]}}}}}
        """#
        #expect(try ReviewClient.parseReviewThreads(Data(json.utf8)).endCursor == nil)
    }

    @Test func reviewThreadsThrowGraphQLErrors() {
        let json = #"{"data":null,"errors":[{"message":"Could not resolve to a PullRequest"}]}"#
        #expect(throws: GitHubError.self) {
            try ReviewClient.parseReviewThreads(Data(json.utf8))
        }
    }

    @Test func parsesViewedStatesIncludingDismissed() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"id":"PR_1","files":{
          "pageInfo":{"hasNextPage":true,"endCursor":"Y3Vyc29y"},
          "nodes":[
            {"path":"a.rb","viewerViewedState":"VIEWED"},
            {"path":"b.rb","viewerViewedState":"UNVIEWED"},
            {"path":"dir/c.rb","viewerViewedState":"DISMISSED"}
          ]}}}}}
        """#
        let page = try ReviewClient.parseViewedStates(Data(json.utf8))
        #expect(page.viewed == ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .viewed, "b.rb": .unviewed, "dir/c.rb": .dismissed]))
        #expect(page.endCursor == "Y3Vyc29y")
    }

    @Test func viewedStatesWithoutNextPageHaveNoCursor() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"id":"PR_1","files":{"pageInfo":{"hasNextPage":false,"endCursor":"eA=="},"nodes":[]}}}}}
        """#
        #expect(try ReviewClient.parseViewedStates(Data(json.utf8)).endCursor == nil)
    }

    @Test func viewedStatesThrowGraphQLErrors() {
        let json = #"{"data":null,"errors":[{"message":"Could not resolve to a PullRequest"}]}"#
        #expect(throws: GitHubError.self) { try ReviewClient.parseViewedStates(Data(json.utf8)) }
    }

    @Test func prRefFromPullRequestSplitsRepository() {
        let pr = PullRequest(id: "PR_1", number: 7, title: "t", url: URL(string: "https://github.com/o/r/pull/7")!,
                             updatedAt: .now, isDraft: false, repository: "o/r", repositoryID: 1,
                             authorLogin: nil, commentCount: 0, reviewDecision: nil)
        #expect(PRRef(pullRequest: pr) == PRRef(owner: "o", name: "r", number: 7))
        #expect(PRRef(owner: "o", name: "r", number: 7).repository == "o/r")
    }

    @Test func prRefFromPullRequestWithoutSlashIsNil() {
        let pr = PullRequest(id: "PR_1", number: 7, title: "t", url: URL(string: "https://github.com/o/r/pull/7")!,
                             updatedAt: .now, isDraft: false, repository: "broken", repositoryID: 1,
                             authorLogin: nil, commentCount: 0, reviewDecision: nil)
        #expect(PRRef(pullRequest: pr) == nil)
    }

    @Test func pageWithFewerThan100ItemsIsTheLast() throws {
        let items = { (count: Int) in Data("[\(Array(repeating: "{}", count: count).joined(separator: ","))]".utf8) }
        #expect(try ReviewClient.isLastPage(items(99)))
        #expect(try ReviewClient.isLastPage(items(0)))
        #expect(try !ReviewClient.isLastPage(items(100)))
        #expect(throws: GitHubError.self) { try ReviewClient.isLastPage(Data(#"{"message":"Not Found"}"#.utf8)) }
    }

    @Test func contentReportsWhyAccessWasForbidden() {
        let body = Data(#"{"message":"API rate limit exceeded for user ID 1."}"#.utf8)
        let error = #expect(throws: GitHubError.self) { try ReviewClient.fileContent(data: body, status: 403) }
        #expect(error?.localizedDescription == "GitHub がアクセスを拒否しました (HTTP 403)。 API rate limit exceeded for user ID 1.")
    }

    @Test(arguments: [String.Encoding.shiftJIS, .japaneseEUC])
    func contentDecodesJapaneseLegacyEncodings(_ encoding: String.Encoding) throws {
        let text = "# 日本語のコメント\nputs 'こんにちは'\n"
        #expect(try ReviewClient.fileContent(data: text.data(using: encoding)!, status: 200) == .text(text))
    }

    @Test func contentDecodesUTF8TextAndDetectsBinary() throws {
        #expect(try ReviewClient.fileContent(data: Data("puts 1\n".utf8), status: 200) == .text("puts 1\n"))
        #expect(try ReviewClient.fileContent(data: Data([0xFF, 0xFE, 0x00, 0x01]), status: 200) == .binary)
        #expect(try ReviewClient.fileContent(data: Data(), status: 404) == .notFound)
        #expect(try ReviewClient.fileContent(data: Data(#"{"errors":[{"code":"too_large"}]}"#.utf8), status: 403) == .tooLarge)
        #expect(try ReviewClient.fileContent(data: Data(count: 1_048_577), status: 200) == .tooLarge)
    }

    @Test func parsesReviewThreadCommentBodyAuthorshipAndOriginalCommit() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"reviewThreads":{
          "pageInfo":{"hasNextPage":false,"endCursor":null},
          "nodes":[
            {"id":"T1","path":"a.rb","line":null,"originalLine":10,"diffSide":"RIGHT","isResolved":false,"isOutdated":true,
             "comments":{"nodes":[
               {"id":"C1","author":{"login":"alice"},"body":"**old**","viewerDidAuthor":true,"originalCommit":{"oid":"abc123"},"bodyHTML":"<p>old</p>","createdAt":"2026-11-01T00:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r1","state":"SUBMITTED"},
               {"id":"C2","author":{"login":"bob"},"body":"reply","viewerDidAuthor":false,"originalCommit":null,"bodyHTML":"<p>reply</p>","createdAt":"2026-11-02T00:00:00Z","url":"https://github.com/o/r/pull/1#discussion_r2","state":"SUBMITTED"}
             ]}}
          ]}}}}}
        """#
        let comments = try ReviewClient.parseReviewThreads(Data(json.utf8)).threads[0].comments
        #expect(comments[0].body == "**old**")
        #expect(comments[0].isMine)
        #expect(comments[0].originalCommit == "abc123")
        #expect(comments[1].body == "reply")
        #expect(comments[1].isMine == false)
        #expect(comments[1].originalCommit == nil)
    }

    @Test func parsesCompareFiles() throws {
        let json = #"""
        {"merge_base_commit":{"sha":"mb"},"files":[
          {"filename":"b/new.rb","previous_filename":"a/old.rb","status":"renamed","additions":1,"deletions":0,"patch":"@@ -1 +1 @@"},
          {"filename":"img.png","status":"added","additions":0,"deletions":0}
        ]}
        """#
        let files = try ReviewClient.parseCompareFiles(Data(json.utf8))
        #expect(files[0] == FileChange(path: "b/new.rb", previousPath: "a/old.rb", status: .renamed, additions: 1, deletions: 0, hasPatch: true))
        #expect(files[1].hasPatch == false)
    }

    @Test func lastReviewedCommitIsViewersLatestReview() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"reviews":{"nodes":[
          {"viewerDidAuthor":true,"commit":{"oid":"first"}},
          {"viewerDidAuthor":false,"commit":{"oid":"others"}},
          {"viewerDidAuthor":true,"commit":{"oid":"second"}}
        ]}}}}}
        """#
        #expect(try ReviewClient.parseLastReviewedCommit(Data(json.utf8)) == "second")
    }

    @Test func lastReviewedCommitIsNilWithoutOwnReview() throws {
        let json = #"""
        {"data":{"repository":{"pullRequest":{"reviews":{"nodes":[
          {"viewerDidAuthor":false,"commit":{"oid":"others"}},
          {"viewerDidAuthor":true,"commit":null}
        ]}}}}}
        """#
        #expect(try ReviewClient.parseLastReviewedCommit(Data(json.utf8)) == nil)
    }

    @Test func lastReviewedCommitThrowsGraphQLErrors() {
        let json = #"{"data":null,"errors":[{"message":"boom"}]}"#
        #expect(throws: GitHubError.self) { try ReviewClient.parseLastReviewedCommit(Data(json.utf8)) }
    }
}
