import Foundation
import Testing
@testable import Siding

struct RecentPullRequestStoreTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "RecentPullRequestStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func ref(_ number: Int) -> PRRef { PRRef(owner: "o", name: "r", number: number) }

    @Test func newestFirstWithoutDuplicates() {
        let store = RecentPullRequestStore(defaults: makeDefaults())
        store.record(ref(1), title: "one")
        store.record(ref(2), title: "two")
        store.record(ref(1), title: "one (renamed)")
        #expect(store.items == [RecentPullRequest(ref: ref(1), title: "one (renamed)"), RecentPullRequest(ref: ref(2), title: "two")])
    }

    @Test func keepsOnlyTheLatestTen() {
        let store = RecentPullRequestStore(defaults: makeDefaults())
        for number in 1...12 { store.record(ref(number), title: "#\(number)") }
        #expect(store.items.map(\.ref.number) == Array((3...12).reversed()))
    }

    @Test func survivesRelaunchAndClear() {
        let defaults = makeDefaults()
        RecentPullRequestStore(defaults: defaults).record(ref(7), title: "seven")
        let reopened = RecentPullRequestStore(defaults: defaults)
        #expect(reopened.items == [RecentPullRequest(ref: ref(7), title: "seven")])
        reopened.clear()
        #expect(RecentPullRequestStore(defaults: defaults).items.isEmpty)
    }
}
