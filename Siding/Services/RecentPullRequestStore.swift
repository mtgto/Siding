import Foundation
import Observation
import os

nonisolated struct RecentPullRequest: Codable, Equatable, Sendable {
    let ref: PRRef
    let title: String
}

/// ファイルメニューの「最近開いた PR」。UserDefaults の `RecentPullRequests` に新しい順の JSON で保存する
@Observable
final class RecentPullRequestStore {
    static let shared = RecentPullRequestStore(defaults: .standard)
    static let limit = 10

    private static let key = "RecentPullRequests"

    private(set) var items: [RecentPullRequest]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        items = Self.load(from: defaults)
    }

    /// 先頭に入れる。同じ PR があれば前のものを消し、古いものから limit を超えた分を捨てる
    func record(_ ref: PRRef, title: String) {
        let item = RecentPullRequest(ref: ref, title: title)
        let next = Array(([item] + items.filter { $0.ref != ref }).prefix(Self.limit))
        guard next != items else { return }
        items = next
        persist()
    }

    func clear() {
        items = []
        persist()
    }

    private static func load(from defaults: UserDefaults) -> [RecentPullRequest] {
        guard let data = defaults.data(forKey: key) else { return [] }
        do {
            return try JSONDecoder().decode([RecentPullRequest].self, from: data)
        } catch {
            Log.store.error("failed to decode \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func persist() {
        do {
            defaults.set(try JSONEncoder().encode(items), forKey: Self.key)
        } catch {
            Log.store.error("failed to encode \(Self.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
