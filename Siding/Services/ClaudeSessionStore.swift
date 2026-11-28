import Foundation
import Observation
import os

/// PR に紐づけた Claude Code のセッション
nonisolated struct ClaudeSessionRecord: Codable, Equatable, Sendable {
    let sessionID: UUID
    /// 一度でも起動したか。起動済みなら `--resume` で戻る
    var hasStarted: Bool
}

/// PR と置き場所ごとのセッションの記録。UserDefaults の `ClaudeSessions` (キーは `owner/name#number@<置き場所の id>`) に JSON で保存する。
/// セッションはそれを作った側 (Mac や Pod) の `~/.claude` にしかないので、置き場所ごとに分ける。
/// PR ごとに最後に使った置き場所も `ClaudeLocations` に覚えておく

@Observable
final class ClaudeSessionStore {
    static let shared = ClaudeSessionStore(defaults: .standard)

    private static let key = "ClaudeSessions"
    private static let locationsKey = "ClaudeLocations"

    private var records: [String: ClaudeSessionRecord]
    /// キーは `owner/name#number`
    private var lastLocations: [String: UUID]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        records = Self.load(from: defaults)
        lastLocations = (defaults.dictionary(forKey: Self.locationsKey) as? [String: String] ?? [:])
            .compactMapValues(UUID.init(uuidString:))
    }

    private static func prKey(_ ref: PRRef) -> String { "\(ref.repository)#\(ref.number)" }
    private static func key(_ ref: PRRef, _ location: UUID) -> String { "\(prKey(ref))@\(location.uuidString)" }

    /// 記録がなければ新しい UUID で作って保存する
    func record(for ref: PRRef, location: UUID) -> ClaudeSessionRecord {
        if let record = records[Self.key(ref, location)] { return record }
        let record = ClaudeSessionRecord(sessionID: UUID(), hasStarted: false)
        records[Self.key(ref, location)] = record
        persist()
        return record
    }

    func markStarted(_ ref: PRRef, location: UUID) {
        var record = record(for: ref, location: location)
        guard !record.hasStarted else { return }
        record.hasStarted = true
        records[Self.key(ref, location)] = record
        persist()
    }

    /// 新しいセッションにする (`--resume` でセッションが見つからなかったとき用)
    func reset(_ ref: PRRef, location: UUID) {
        records[Self.key(ref, location)] = ClaudeSessionRecord(sessionID: UUID(), hasStarted: false)
        persist()
    }

    /// この PR で最後に使った置き場所
    func lastLocation(for ref: PRRef) -> UUID? {
        lastLocations[Self.prKey(ref)]
    }

    func setLastLocation(_ location: UUID, for ref: PRRef) {
        lastLocations[Self.prKey(ref)] = location
        defaults.set(lastLocations.mapValues(\.uuidString), forKey: Self.locationsKey)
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
