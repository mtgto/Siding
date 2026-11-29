import Foundation
import os

/// 行動ログに残す出来事
nonisolated enum ReviewLogEvent: Sendable {
    case windowOpened(headSHA: String, author: String?, fileCount: Int, extensions: [String: Int])
    case findingAdded(Finding)
    case findingUpdated(before: Finding, after: Finding)
    case findingRemoved(id: String)
    case findingDecided(Finding, state: FindingDecision.State, reason: String?)
    case findingEdited(id: String, before: String, after: String)
    case findingUndone(id: String, from: FindingDecision.State, reason: String)
    case claudeRequested(id: String?, kind: String)
    case reviewSubmitted(event: ReviewEvent, body: String, queuedIDs: [String])
    case threadReplied(id: String, body: String)
    case threadResolved(id: String, resolved: Bool)

    var type: String {
        switch self {
        case .windowOpened: "window_opened"
        case .findingAdded: "finding_added"
        case .findingUpdated: "finding_updated"
        case .findingRemoved: "finding_removed"
        case .findingDecided: "finding_decided"
        case .findingEdited: "finding_edited"
        case .findingUndone: "finding_undone"
        case .claudeRequested: "claude_requested"
        case .reviewSubmitted: "review_submitted"
        case .threadReplied: "thread_replied"
        case .threadResolved: "thread_resolved"
        }
    }

    /// `type` 以外のキー
    fileprivate var fields: [String: Any] {
        switch self {
        case let .windowOpened(headSHA, author, fileCount, extensions):
            ["head_sha": headSHA, "author": author ?? NSNull(), "file_count": fileCount, "extensions": extensions]
        case let .findingAdded(finding):
            ["finding": Self.object(finding)]
        case let .findingUpdated(before, after):
            ["before": Self.object(before), "after": Self.object(after)]
        case let .findingRemoved(id):
            ["id": id]
        case let .findingDecided(finding, state, reason):
            ["finding": Self.object(finding), "state": state.rawValue, "reason": reason ?? NSNull()]
        case let .findingEdited(id, before, after):
            ["id": id, "before": before, "after": after]
        case let .findingUndone(id, from, reason):
            ["id": id, "from": from.rawValue, "reason": reason]
        case let .claudeRequested(id, kind):
            ["id": id ?? NSNull(), "kind": kind]
        case let .reviewSubmitted(event, body, queuedIDs):
            ["event": event.rawValue, "body": body, "queued_ids": queuedIDs]
        case let .threadReplied(id, body):
            ["id": id, "body": body]
        case let .threadResolved(id, resolved):
            ["id": id, "resolved": resolved]
        }
    }

    private static func object(_ finding: Finding) -> Any {
        guard let data = try? JSONEncoder().encode(finding),
              let object = try? JSONSerialization.jsonObject(with: data)
        else { return NSNull() }
        return object
    }
}

/// 利用者と Claude の行動を 1 行 1 JSON で追記するログ。失敗はログに出すだけで投げない。
nonisolated struct ReviewLog: Sendable {
    let url: URL

    /// Application Support/Siding/review-log.jsonl
    static let shared = ReviewLog(url: URL.applicationSupportDirectory.appending(path: "Siding/review-log.jsonl"))

    func append(_ event: ReviewLogEvent, ref: PRRef, location: UUID?, at date: Date = .now) {
        var row = event.fields
        row["ts"] = date.formatted(.iso8601)
        row["type"] = event.type
        row["repository"] = ref.repository
        row["number"] = ref.number
        row["location"] = location?.uuidString ?? NSNull()
        do {
            var data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // O_APPEND で 1 回の write にして、行が混ざらないようにする
            let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            guard written == data.count else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            Log.store.error("failed to append \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
