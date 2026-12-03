import Foundation
import Testing
@testable import Siding

struct GitHubClientDecodingTests {
    @Test func parsesSearchResultSortedByUpdatedAtDescending() throws {
        let json = """
        {"data":{"viewer":{"login":"me"},"search":{"nodes":[
          {"id":"PR_1","number":1,"title":"Old","url":"https://github.com/o/r/pull/1","updatedAt":"2026-11-01T00:00:00Z","isDraft":false,"repository":{"nameWithOwner":"o/r","fullDatabaseId":"123"},"author":{"login":"alice"},"totalCommentsCount":35,"reviewDecision":"APPROVED"},
          {"id":"PR_2","number":2,"title":"New","url":"https://github.com/o/r/pull/2","updatedAt":"2026-11-20T12:34:56Z","isDraft":true,"repository":{"nameWithOwner":"o/r","fullDatabaseId":"123"},"author":null,"reviewDecision":"SOMETHING_NEW"},
          {}
        ]}}}
        """
        let prs = try GitHubClient.parseSearch(Data(json.utf8))
        #expect(prs.map(\.id) == ["PR_2", "PR_1"])
        #expect(prs[0].isDraft)
        #expect(prs[0].authorLogin == nil)
        #expect(prs[1].authorLogin == "alice")
        #expect(prs[1].commentCount == 35)
        #expect(prs[0].commentCount == 0)
        #expect(prs[1].reviewDecision == .approved)
        #expect(prs[0].reviewDecision == nil)
        #expect(prs[1].key == PRKey(repositoryID: 123, number: 1))
    }

    @Test func parsesBotAuthorAndWhetherReviewIsRequestedFromViewer() throws {
        func node(_ number: Int, author: String, requested: String) -> String {
            #"{"id":"PR_\#(number)","number":\#(number),"title":"t","url":"https://github.com/o/r/pull/\#(number)","updatedAt":"2026-11-0\#(number)T00:00:00Z","isDraft":false,"repository":{"nameWithOwner":"o/r","fullDatabaseId":"1"},"author":\#(author),"reviewRequests":{"nodes":[\#(requested)]}}"#
        }
        let json = """
        {"data":{"viewer":{"login":"me"},"search":{"nodes":[
          \(node(3, author: #"{"__typename":"User","login":"alice"}"#, requested: #"{"requestedReviewer":{}},{"requestedReviewer":{"login":"me"}}"#)),
          \(node(2, author: #"{"__typename":"Bot","login":"renovate"}"#, requested: #"{"requestedReviewer":{}},{"requestedReviewer":null}"#)),
          \(node(1, author: #"{"__typename":"User","login":"bob"}"#, requested: #"{"requestedReviewer":{"login":"carol"}}"#))
        ]}}}
        """
        let prs = try GitHubClient.parseSearch(Data(json.utf8))
        #expect(prs.map(\.authorIsBot) == [false, true, false])
        #expect(prs.map(\.isReviewRequestedFromMe) == [true, false, false])
    }

    @Test func throwsGraphQLErrors() {
        let json = #"{"data":null,"errors":[{"message":"Bad credentials"}]}"#
        #expect(throws: GitHubError.self) {
            try GitHubClient.parseSearch(Data(json.utf8))
        }
    }

    @Test func summariesBodyPassesEachPullRequestAsVariables() throws {
        // query に埋め込まれると壊れる owner
        let refs = [PRRef(owner: #"o") { x }"#, name: "app", number: 12), PRRef(owner: "octo", name: "lib", number: 3)]
        let body = try JSONSerialization.jsonObject(with: GitHubClient.summariesBody(refs)) as? [String: Any]
        let query = try #require(body?["query"] as? String)
        let variables = try #require(body?["variables"] as? [String: Any])
        #expect(query.contains("p0: repository(owner: $o0, name: $n0) { pullRequest(number: $p0) { title state url updatedAt } }"))
        #expect(query.contains("p1: repository(owner: $o1, name: $n1) { pullRequest(number: $p1) { title state url updatedAt } }"))
        #expect(!query.contains("{ x }"))
        #expect(variables["o0"] as? String == #"o") { x }"#)
        #expect(variables["n0"] as? String == "app")
        #expect(variables["p0"] as? Int == 12)
        #expect(variables["o1"] as? String == "octo")
        #expect(variables["n1"] as? String == "lib")
        #expect(variables["p1"] as? Int == 3)
    }

    @Test func parsesSummariesAndOmitsPullRequestsNotFound() throws {
        let refs = (1...5).map { PRRef(owner: "o", name: "r", number: $0) }
        // 見つからない PR は null になり、errors も返る
        let json = """
        {"data":{
          "p0":{"pullRequest":{"title":"Open one","state":"OPEN","url":"https://github.com/o/r/pull/1","updatedAt":"2026-11-01T00:00:00Z"}},
          "p1":{"pullRequest":{"title":"Merged one","state":"MERGED","url":"https://github.com/o/r/pull/2","updatedAt":"2026-11-02T00:00:00Z"}},
          "p2":{"pullRequest":null},
          "p3":null,
          "p4":{"pullRequest":{"title":"Closed one","state":"CLOSED","url":"https://github.com/o/r/pull/5","updatedAt":"2026-11-05T00:00:00Z"}}
        },"errors":[{"type":"NOT_FOUND","message":"Could not resolve to a PullRequest with the number of 3."}]}
        """
        let date = { ISO8601DateFormatter().date(from: $0)! }
        let summaries = try GitHubClient.parseSummaries(Data(json.utf8), refs: refs)
        #expect(summaries == [
            refs[0]: PRSummary(title: "Open one", state: .open, url: URL(string: "https://github.com/o/r/pull/1")!, updatedAt: date("2026-11-01T00:00:00Z")),
            refs[1]: PRSummary(title: "Merged one", state: .merged, url: URL(string: "https://github.com/o/r/pull/2")!, updatedAt: date("2026-11-02T00:00:00Z")),
            refs[4]: PRSummary(title: "Closed one", state: .closed, url: URL(string: "https://github.com/o/r/pull/5")!, updatedAt: date("2026-11-05T00:00:00Z")),
        ])
    }

    @Test func summariesThrowWhenNoDataComesBack() {
        let json = #"{"data":null,"errors":[{"message":"Bad credentials"}]}"#
        #expect(throws: GitHubError.self) {
            try GitHubClient.parseSummaries(Data(json.utf8), refs: [PRRef(owner: "o", name: "r", number: 1)])
        }
    }

    @Test func parsesRateLimitHeaders() throws {
        let url = try #require(URL(string: "https://api.github.com/notifications"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: [
            "X-RateLimit-Limit": "5000",
            "X-RateLimit-Remaining": "4548",
            "X-RateLimit-Reset": "1800000000",
        ]))
        #expect(RateLimit(response: response) == RateLimit(limit: 5000, remaining: 4548, reset: Date(timeIntervalSince1970: 1_800_000_000)))

        let missing = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:]))
        #expect(RateLimit(response: missing) == nil)
    }

    @Test func parsesNextLink() {
        let header = #"<https://api.github.com/notifications?page=2>; rel="next", <https://api.github.com/notifications?page=5>; rel="last""#
        #expect(GitHubAPI.nextLink(from: header) == URL(string: "https://api.github.com/notifications?page=2"))
        #expect(GitHubAPI.nextLink(from: #"<https://api.github.com/notifications?page=1>; rel="prev""#) == nil)
        #expect(GitHubAPI.nextLink(from: nil) == nil)
    }
}

struct RepositoryFilterTests {
    @Test func emptyFilterMatchesEverything() {
        let filter = RepositoryFilter()
        #expect(filter.matches("any/repo"))
        #expect(filter.searchQuery(base: "is:pr") == "is:pr")
    }

    @Test func matchesOwnersOrRepos() {
        let filter = RepositoryFilter(owners: ["MyOrg"], repos: ["someone/Tool"])
        #expect(filter.matches("myorg/app"))
        #expect(filter.matches("Someone/tool"))
        #expect(!filter.matches("someone/other"))
        #expect(filter.searchQuery(base: "is:pr") == "is:pr user:myorg repo:someone/tool")
    }

    @Test func dropsQualifiersWhenQueryTooLong() {
        let repos = (0..<30).map { "owner/repository-\($0)" }
        let filter = RepositoryFilter(repos: repos)
        #expect(filter.searchQuery(base: "is:pr") == "is:pr")
    }

    @Test func checkMapsStatusCodesToErrors() throws {
        func response(_ status: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: GitHubAPI.restBase, statusCode: status, httpVersion: nil, headerFields: nil)!
        }
        try GitHubError.check(response(200), body: Data())
        try GitHubError.check(response(204), body: Data())
        #expect {
            try GitHubError.check(response(401), body: Data())
        } throws: { if case GitHubError.unauthorized = $0 { true } else { false } }
        #expect {
            try GitHubError.check(response(403), body: Data(#"{"message":"Resource protected by organization SAML enforcement."}"#.utf8))
        } throws: { if case GitHubError.forbidden(message: "Resource protected by organization SAML enforcement.") = $0 { true } else { false } }
        #expect {
            try GitHubError.check(response(502), body: Data())
        } throws: { if case GitHubError.http(status: 502) = $0 { true } else { false } }
    }
}
