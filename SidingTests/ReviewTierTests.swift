import Foundation
import Testing
@testable import Siding

struct ReviewTierTests {
    private func pr(_ number: Int, bot: Bool = false, fromMe: Bool = false) -> PullRequest {
        PullRequest(id: "PR_\(number)", number: number, title: "t", url: URL(string: "https://github.com/o/r/pull/\(number)")!,
                    updatedAt: .now, isDraft: false, repository: "o/r", repositoryID: 1, authorLogin: nil,
                    commentCount: 0, reviewDecision: nil, authorIsBot: bot, isReviewRequestedFromMe: fromMe)
    }

    @Test func groupsDirectThenTeamThenBotKeepingOrderWithinTier() {
        let prs = [pr(1, bot: true, fromMe: true), pr(2), pr(3, fromMe: true), pr(4), pr(5, fromMe: true)]
        let groups = ReviewTier.group(prs)
        #expect(groups.map(\.tier) == [.direct, .team, .bot])
        #expect(groups.map { $0.pullRequests.map(\.number) } == [[3, 5], [2, 4], [1]])
    }

    @Test func omitsEmptyTiers() {
        #expect(ReviewTier.group([pr(1)]).map(\.tier) == [.team])
        #expect(ReviewTier.group([]).isEmpty)
    }
}
