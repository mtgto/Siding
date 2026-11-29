import Foundation
import Testing
@testable import Siding

struct PendingReviewClientTests {
    @Test func parsesPendingReviewStateWithAndWithoutReview() throws {
        let with = #"""
        {"data":{"repository":{"pullRequest":{"id":"PR_1","reviews":{"nodes":[{"id":"RV_1","commit":{"oid":"abc"},"comments":{"totalCount":3}}]}}}}}
        """#
        let state = try ReviewClient.parsePendingReviewState(Data(with.utf8))
        #expect(state == PendingReviewState(pullRequestID: "PR_1", review: PendingReview(id: "RV_1", commitOID: "abc", commentCount: 3)))

        let without = #"{"data":{"repository":{"pullRequest":{"id":"PR_1","reviews":{"nodes":[]}}}}}"#
        let empty = try ReviewClient.parsePendingReviewState(Data(without.utf8))
        #expect(empty == PendingReviewState(pullRequestID: "PR_1", review: nil))
    }

    @Test func parsesCreatedPendingReview() throws {
        let json = #"""
        {"data":{"addPullRequestReview":{"pullRequestReview":{"id":"RV_2","commit":{"oid":"def"},"comments":{"totalCount":0}}}}}
        """#
        let review = try ReviewClient.parsePendingReview(Data(json.utf8))
        #expect(review == PendingReview(id: "RV_2", commitOID: "def", commentCount: 0))
    }

    @Test func parsesAddedThreadCommentID() throws {
        let json = #"""
        {"data":{"addPullRequestReviewThread":{"thread":{"id":"T_1","comments":{"nodes":[{"id":"C_1"}]}}}}}
        """#
        #expect(try ReviewClient.parseAddedCommentID(Data(json.utf8)) == "C_1")
    }

    @Test func nullThreadMeansLineIsNotInDiff() {
        // 差分にない行 (PR に含まれないファイルなど) には、GitHub はエラーなしで thread: null を返す
        let json = #"{"data":{"addPullRequestReviewThread":{"thread":null}}}"#
        #expect(throws: PendingReviewClientError.lineNotInDiff) { try ReviewClient.parseAddedCommentID(Data(json.utf8)) }
    }

    @Test func mutationErrorsBecomeGraphQLError() {
        let json = #"{"data":null,"errors":[{"message":"Line could not be resolved"}]}"#
        func expectGraphQLError(_ body: () throws -> Void) {
            do {
                try body()
                Issue.record("エラーにならなかった")
            } catch GitHubError.graphQL(let messages) {
                #expect(messages == ["Line could not be resolved"])
            } catch {
                Issue.record("想定外のエラー: \(error)")
            }
        }
        expectGraphQLError { try ReviewClient.parseMutation(Data(json.utf8)) }
        expectGraphQLError { _ = try ReviewClient.parseAddedCommentID(Data(json.utf8)) }
        expectGraphQLError { _ = try ReviewClient.parsePendingReview(Data(json.utf8)) }
    }

    @Test func newCommentVariables() throws {
        let file = NewReviewComment(path: "a.rb", body: "b", line: nil, startLine: nil, side: .right)
        let fileJSON = try json(ReviewClient.threadVariables(reviewID: "RV", comment: file))
        #expect(fileJSON["subjectType"] as? String == "FILE")
        #expect(fileJSON["pullRequestReviewId"] as? String == "RV")
        #expect(fileJSON["path"] as? String == "a.rb")
        #expect(fileJSON["line"] == nil)
        #expect(fileJSON["side"] == nil)
        #expect(fileJSON["startLine"] == nil)

        let range = NewReviewComment(path: "a.rb", body: "b", line: 12, startLine: 10, side: .left)
        let rangeJSON = try json(ReviewClient.threadVariables(reviewID: "RV", comment: range))
        #expect(rangeJSON["subjectType"] as? String == "LINE")
        #expect(rangeJSON["line"] as? Int == 12)
        #expect(rangeJSON["side"] as? String == "LEFT")
        #expect(rangeJSON["startLine"] as? Int == 10)
        #expect(rangeJSON["startSide"] as? String == "LEFT")

        let single = NewReviewComment(path: "a.rb", body: "b", line: 5, startLine: nil, side: .right)
        let singleJSON = try json(ReviewClient.threadVariables(reviewID: "RV", comment: single))
        #expect(singleJSON["line"] as? Int == 5)
        #expect(singleJSON["side"] as? String == "RIGHT")
        #expect(singleJSON["startLine"] == nil)
        #expect(singleJSON["startSide"] == nil)
    }

    @Test func parsesAddedReplyID() throws {
        let json = #"{"data":{"addPullRequestReviewThreadReply":{"comment":{"id":"C_9"}}}}"#
        #expect(try ReviewClient.parseAddedReplyID(Data(json.utf8)) == "C_9")
    }

    @Test func nullReplyCommentIsInvalidResponse() {
        let json = #"{"data":{"addPullRequestReviewThreadReply":{"comment":null}}}"#
        do {
            _ = try ReviewClient.parseAddedReplyID(Data(json.utf8))
            Issue.record("エラーにならなかった")
        } catch GitHubError.invalidResponse {
        } catch {
            Issue.record("想定外のエラー: \(error)")
        }
    }

    private func json(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
}
