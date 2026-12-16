import Foundation
import Testing
@testable import Siding

/// レビュー済みの PR の検索結果から「自分の番か」を読み取る
struct ReviewActivityTests {
    private static let reviewedAt = "2026-12-10T10:00:00Z"
    private static let later = "2026-12-10T11:00:00Z"
    private static let latest = "2026-12-10T12:00:00Z"

    private static func review(_ state: String = "COMMENTED", by login: String = "me", commit: String = "head", at date: String = reviewedAt) -> String {
        #"{"state":"\#(state)","submittedAt":"\#(date)","author":{"login":"\#(login)"},"commit":{"oid":"\#(commit)"}}"#
    }

    private static func comment(_ login: String, type: String = "User", state: String = "SUBMITTED", at date: String = later) -> String {
        #"{"createdAt":"\#(date)","state":"\#(state)","author":{"__typename":"\#(type)","login":"\#(login)"}}"#
    }

    private static func thread(_ comments: [String], resolved: Bool = false) -> String {
        #"{"isResolved":\#(resolved),"comments":{"nodes":[\#(comments.joined(separator: ","))]}}"#
    }

    private func parse(
        reviews: [String] = [review()], threads: [String] = [], comments: [String] = [], requested: String = ""
    ) throws -> PullRequest {
        let json = """
        {"data":{"viewer":{"login":"me"},"search":{"nodes":[
          {"id":"PR_1","number":1,"title":"t","url":"https://github.com/o/r/pull/1","updatedAt":"2026-12-10T12:00:00Z",
           "repository":{"nameWithOwner":"o/r","fullDatabaseId":"1"},"author":{"__typename":"User","login":"alice"},
           "reviewRequests":{"nodes":[\(requested)]},"headRefOid":"head",
           "reviews":{"nodes":[\(reviews.joined(separator: ","))]},
           "reviewThreads":{"nodes":[\(threads.joined(separator: ","))]},
           "comments":{"nodes":[\(comments.joined(separator: ","))]}}
        ]}}}
        """
        return try #require(try GitHubClient.parseSearch(Data(json.utf8)).first)
    }

    @Test func waitsForOthersRightAfterReviewing() throws {
        let pr = try parse(threads: [Self.thread([Self.comment("me", at: Self.reviewedAt)])])
        #expect(pr.reviewActivity == ReviewActivity(repliedThreadCount: 0, hasNewCommits: false, hasAuthorComment: false))
        #expect(pr.isWaitingForOthers)
        #expect(ReviewTier(pr) == .direct)
    }

    @Test func countsMyUnresolvedThreadsWhoseLastWordIsSomeoneElses() throws {
        let mine = Self.comment("me", at: Self.reviewedAt)
        let pr = try parse(threads: [
            Self.thread([mine, Self.comment("alice")]),
            Self.thread([mine, Self.comment("bob")]),
            // 数えない: 解決済み、自分が答えた、Bot だけ、他の人が始めた
            Self.thread([mine, Self.comment("alice")], resolved: true),
            Self.thread([mine, Self.comment("alice"), Self.comment("me", at: Self.latest)]),
            Self.thread([mine, Self.comment("ci", type: "Bot")]),
            Self.thread([Self.comment("bob"), Self.comment("alice")]),
        ])
        #expect(pr.reviewActivity?.repliedThreadCount == 2)
        #expect(!pr.isWaitingForOthers)
    }

    @Test func pendingReplyDoesNotCountAsAnswered() throws {
        let pr = try parse(threads: [Self.thread([
            Self.comment("me", at: Self.reviewedAt), Self.comment("alice"), Self.comment("me", state: "PENDING", at: Self.latest),
        ])])
        #expect(pr.reviewActivity?.repliedThreadCount == 1)
    }

    @Test func detectsCommitsNotReviewedYet() throws {
        #expect(try parse(reviews: [Self.review(commit: "old")]).reviewActivity?.hasNewCommits == true)
        #expect(try parse(reviews: [Self.review(commit: "old"), Self.review(by: "bob")]).reviewActivity?.hasNewCommits == true)
    }

    /// スレッドへの返信は、スレッドが付いた古いコミットへのレビューとして記録される
    @Test func replyToOldThreadAfterReviewingHeadIsNotNewCommits() throws {
        let pr = try parse(reviews: [Self.review(), Self.review(commit: "old", at: Self.later)])
        #expect(pr.reviewActivity?.hasNewCommits == false)
    }

    @Test func detectsAuthorCommentUntilIAnswer() throws {
        func hasAuthorComment(_ comments: [String], reviews: [String] = [Self.review()]) throws -> Bool? {
            try parse(reviews: reviews, comments: comments).reviewActivity?.hasAuthorComment
        }
        #expect(try hasAuthorComment([Self.comment("alice")]) == true)
        #expect(try hasAuthorComment([Self.comment("alice", at: "2026-12-10T09:00:00Z")]) == false)
        #expect(try hasAuthorComment([Self.comment("bob"), Self.comment("ci", type: "Bot")]) == false)
        #expect(try hasAuthorComment([Self.comment("alice"), Self.comment("me", at: Self.latest)]) == false)
        #expect(try hasAuthorComment([Self.comment("alice")], reviews: [Self.review(), Self.review(at: Self.latest)]) == false)
    }

    @Test func approvedPullRequestHasNoActivityUntilApprovalIsWithdrawn() throws {
        #expect(try parse(reviews: [Self.review("APPROVED")]).reviewActivity == nil)
        // Approve のあとに返信しても Approve のまま
        #expect(try parse(reviews: [Self.review("APPROVED"), Self.review(at: Self.later)]).reviewActivity == nil)
        #expect(try parse(reviews: [Self.review("APPROVED"), Self.review("CHANGES_REQUESTED", at: Self.later)]).reviewActivity != nil)
        #expect(try parse(reviews: [Self.review("DISMISSED")]).reviewActivity != nil)
        #expect(try parse(reviews: [Self.review("APPROVED", by: "bob")]).reviewActivity == nil)
    }

    @Test func reRequestedPullRequestIsMyTurn() throws {
        let pr = try parse(requested: #"{"requestedReviewer":{"login":"me"}}"#)
        #expect(pr.reviewActivity != nil)
        #expect(!pr.isWaitingForOthers)
    }
}

struct ReviewListMergeTests {
    private let waiting = ReviewActivity(repliedThreadCount: 0, hasNewCommits: false, hasAuthorComment: false)
    private let replied = ReviewActivity(repliedThreadCount: 1, hasNewCommits: false, hasAuthorComment: false)

    private func pr(_ number: Int, fromMe: Bool = false, activity: ReviewActivity? = nil) -> PullRequest {
        PullRequest(id: "PR_\(number)", number: number, title: "t", url: URL(string: "https://github.com/o/r/pull/\(number)")!,
                    updatedAt: Date(timeIntervalSince1970: Double(number)), isDraft: false, repository: "o/r", repositoryID: 1,
                    authorLogin: nil, commentCount: 0, reviewDecision: nil, isReviewRequestedFromMe: fromMe, reviewActivity: activity)
    }

    @Test func keepsReviewedPullRequestsAlongsideRequestedOnes() {
        let merged = PullRequest.mergeReviewLists(
            requested: [pr(5, fromMe: true), pr(3), pr(1)],
            reviewed: [pr(4, activity: waiting), pr(3, activity: replied), pr(2), pr(1)])
        // 2 は Approve 済みで依頼もないので出さない。1 は Approve 済みでもチームへの依頼が残っている
        #expect(merged.map(\.number) == [5, 4, 3, 1])
        #expect(merged.map(\.reviewActivity) == [nil, waiting, replied, nil])
        #expect(merged.map(ReviewTier.init) == [.direct, .direct, .direct, .team])
    }

    @Test func putsPullRequestsWaitingForOthersLast() {
        let groups = ReviewTier.group([pr(4, activity: waiting), pr(3, fromMe: true), pr(2, activity: waiting), pr(1, activity: replied)])
        #expect(groups.map { $0.pullRequests.map(\.number) } == [[3, 1, 4, 2]])
    }
}
