import Foundation
import Testing
@testable import Siding

struct FollowUpTests {
    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    private func comment(
        _ id: String, at seconds: TimeInterval, mine: Bool = false, pending: Bool = false, commit: String? = nil
    ) -> ReviewComment {
        ReviewComment(
            id: id, authorLogin: mine ? "me" : "other", bodyHTML: "", createdAt: date(seconds),
            url: URL(string: "https://example.com/\(id)")!, isPending: pending, body: "", isMine: mine,
            originalCommit: commit)
    }

    private func thread(
        id: String = "T1", path: String = "a.swift", resolved: Bool = false, outdated: Bool = false,
        comments: [ReviewComment]
    ) -> ReviewThread {
        ReviewThread(
            id: id, path: path, line: 1, originalLine: 1, diffSide: .right, isResolved: resolved,
            isOutdated: outdated, comments: comments)
    }

    private func decision(commentID: String?) -> FindingDecision {
        FindingDecision(
            state: .submitted,
            finding: Finding(
                id: "f1", severity: .ask, path: "a.swift", line: 1, startLine: nil, side: .right, commit: nil,
                title: "T", body: "B", suggestion: nil, verified: nil, source: .user),
            dismissReason: nil, postedBody: nil, commentID: commentID, reviewID: nil, decidedAt: date(0))
    }

    private var mine: ReviewComment { comment("c1", at: 100, mine: true) }

    @Test func threadIsFoundByCommentID() {
        let t1 = thread(id: "T1", comments: [comment("c1", at: 1, mine: true)])
        let t2 = thread(id: "T2", comments: [comment("c2", at: 1, mine: true), comment("c3", at: 2)])
        #expect(FollowUp.thread(for: decision(commentID: "c3"), in: [t1, t2])?.id == "T2")
        #expect(FollowUp.thread(for: decision(commentID: "zzz"), in: [t1, t2]) == nil)
        #expect(FollowUp.thread(for: decision(commentID: nil), in: [t1, t2]) == nil)
    }

    @Test func missingThreadIsReported() {
        let result = FollowUp.evaluate(thread: nil, seenAt: nil, changedPaths: ["a.swift"])
        #expect(result == FollowUp(state: .missing, hasNewReply: false, codeChanged: false))
    }

    @Test func resolvedWinsOverReply() {
        let t = thread(resolved: true, comments: [mine, comment("c2", at: 200)])
        let result = FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: nil)
        #expect(result.state == .resolved)
        #expect(result.hasNewReply)
    }

    @Test func replyAfterSeenIsNew() {
        let t = thread(comments: [mine, comment("c2", at: 200)])
        #expect(FollowUp.evaluate(thread: t, seenAt: date(150), changedPaths: nil).state == .replied)
        #expect(FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: nil).hasNewReply)
    }

    @Test func replyBeforeSeenIsNotNew() {
        let t = thread(comments: [mine, comment("c2", at: 200)])
        let result = FollowUp.evaluate(thread: t, seenAt: date(200), changedPaths: nil)
        #expect(!result.hasNewReply)
        #expect(result.state == .unaddressed)
    }

    @Test func ownAndPendingRepliesAreNotNew() {
        let t = thread(comments: [
            mine, comment("c2", at: 200, mine: true), comment("c3", at: 300, pending: true),
        ])
        #expect(!FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: nil).hasNewReply)
        // 最初のコメントは返信ではない
        let first = thread(comments: [comment("c1", at: 100)])
        #expect(!FollowUp.evaluate(thread: first, seenAt: nil, changedPaths: nil).hasNewReply)
    }

    @Test func outdatedThreadIsCodeChanged() {
        let t = thread(outdated: true, comments: [mine])
        let result = FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: [])
        #expect(result == FollowUp(state: .codeChanged, hasNewReply: false, codeChanged: true))
    }

    @Test func changedPathIsCodeChanged() {
        let t = thread(path: "a.swift", comments: [mine])
        #expect(FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: ["a.swift"]).state == .codeChanged)
        #expect(FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: ["b.swift"]).state == .unaddressed)
    }

    @Test func followUpWithoutChangedPathsUsesOutdatedOnly() {
        let fresh = thread(comments: [mine])
        #expect(FollowUp.evaluate(thread: fresh, seenAt: nil, changedPaths: nil).state == .unaddressed)
        let outdated = thread(outdated: true, comments: [mine])
        #expect(FollowUp.evaluate(thread: outdated, seenAt: nil, changedPaths: nil).codeChanged)
    }

    @Test func replyAndCodeChangeKeepsBothMarks() {
        let t = thread(outdated: true, comments: [mine, comment("c2", at: 200)])
        let result = FollowUp.evaluate(thread: t, seenAt: nil, changedPaths: nil)
        #expect(result == FollowUp(state: .replied, hasNewReply: true, codeChanged: true))
    }

    @Test func statesSortRepliedFirstResolvedLast() {
        let states: [FollowUp.State] = [.resolved, .unaddressed, .missing, .replied, .codeChanged]
        #expect(states.sorted() == [.replied, .codeChanged, .unaddressed, .missing, .resolved])
    }

    @Test func latestCommentAtIsNewestOfAllComments() {
        let t = thread(comments: [mine, comment("c2", at: 300), comment("c3", at: 200, pending: true)])
        #expect(t.latestCommentAt == date(300))
        #expect(thread(comments: []).latestCommentAt == nil)
    }
}
