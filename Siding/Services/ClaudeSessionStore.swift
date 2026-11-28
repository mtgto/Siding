import Foundation
import Observation
import os

/// PR に紐づけた Claude Code のセッション
nonisolated struct ClaudeSessionRecord: Codable, Equatable, Sendable {
    let sessionID: UUID
    /// 一度でも起動したか。起動済みなら `--resume` で戻る
    var hasStarted: Bool
}

/// PR ごとのセッションの記録。UserDefaults の `ClaudeSessions` (キーは `owner/name#number`) に JSON で保存する
@Observable
final class ClaudeSessionStore {
    static let shared = ClaudeSessionStore(defaults: .standard)

    private static let key = "ClaudeSessions"

    private var records: [String: ClaudeSessionRecord]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        records = Self.load(from: defaults)
    }

    private static func key(_ ref: PRRef) -> String { "\(ref.repository)#\(ref.number)" }

    /// 記録がなければ新しい UUID で作って保存する
    func record(for ref: PRRef) -> ClaudeSessionRecord {
        if let record = records[Self.key(ref)] { return record }
        let record = ClaudeSessionRecord(sessionID: UUID(), hasStarted: false)
        records[Self.key(ref)] = record
        persist()
        return record
    }

    func markStarted(_ ref: PRRef) {
        var record = record(for: ref)
        guard !record.hasStarted else { return }
        record.hasStarted = true
        records[Self.key(ref)] = record
        persist()
    }

    /// 新しいセッションにする (`--resume` でセッションが見つからなかったとき用)
    func reset(_ ref: PRRef) {
        records[Self.key(ref)] = ClaudeSessionRecord(sessionID: UUID(), hasStarted: false)
        persist()
    }

    private static func load(from defaults: UserDefaults) -> [String: ClaudeSessionRecord] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        do {
            return try JSONDecoder().decode([String: ClaudeSessionRecord].self, from: data)
        } catch {
            Log.store.error("failed to decode \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    private func persist() {
        do {
            defaults.set(try JSONEncoder().encode(records), forKey: Self.key)
        } catch {
            Log.store.error("failed to encode \(Self.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
