import Foundation
import Testing
@testable import Siding

struct ReviewLogTests {
    private let ref = PRRef(owner: "octo", name: "repo", number: 7)
    private let location = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func finding() -> Finding {
        Finding(
            id: "f1", severity: .must, path: "a.swift", line: 10, startLine: nil, side: .right,
            commit: nil, title: "タイトル", body: "本文", suggestion: nil, verified: nil, source: .myReview)
    }

    private func lines(at url: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text.split(separator: "\n").map {
            try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    @Test func appendsOneJSONLinePerEvent() throws {
        let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ReviewLog(url: dir.appending(path: "review-log.jsonl"))
        log.append(.findingAdded(finding()), ref: ref, location: location, at: Date(timeIntervalSince1970: 0))
        log.append(.findingRemoved(id: "f1"), ref: ref, location: nil, at: Date(timeIntervalSince1970: 1))
        let rows = try lines(at: log.url)
        #expect(rows.count == 2)
        #expect(rows[0]["type"] as? String == "finding_added")
        #expect(rows[0]["repository"] as? String == "octo/repo")
        #expect(rows[0]["number"] as? Int == 7)
        #expect(rows[0]["location"] as? String == "11111111-2222-3333-4444-555555555555")
        #expect(rows[0]["ts"] as? String == "1970-01-01T00:00:00Z")
        #expect((rows[0]["finding"] as? [String: Any])?["id"] as? String == "f1")
        #expect(rows[1]["type"] as? String == "finding_removed")
        #expect(rows[1]["id"] as? String == "f1")
        #expect(rows[1]["location"] is NSNull)
    }

    @Test func findingDecidedLineContainsFindingAndReason() throws {
        let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ReviewLog(url: dir.appending(path: "review-log.jsonl"))
        log.append(.findingDecided(finding(), state: .dismissed, reason: "不要"), ref: ref, location: location)
        log.append(.reviewSubmitted(event: .requestChanges, body: "b", queuedIDs: ["f1"]), ref: ref, location: location)
        let rows = try lines(at: log.url)
        #expect(rows[0]["type"] as? String == "finding_decided")
        #expect(rows[0]["state"] as? String == "dismissed")
        #expect(rows[0]["reason"] as? String == "不要")
        #expect((rows[0]["finding"] as? [String: Any])?["title"] as? String == "タイトル")
        #expect(rows[1]["event"] as? String == "REQUEST_CHANGES")
        #expect(rows[1]["queued_ids"] as? [String] == ["f1"])
    }

    @Test func threadEventsHaveTypeAndFields() throws {
        let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ReviewLog(url: dir.appending(path: "review-log.jsonl"))
        log.append(.threadReplied(id: "f1", body: "返信"), ref: ref, location: location)
        log.append(.threadResolved(id: "f1", resolved: true), ref: ref, location: location)
        let rows = try lines(at: log.url)
        #expect(rows[0]["type"] as? String == "thread_replied")
        #expect(rows[0]["id"] as? String == "f1")
        #expect(rows[0]["body"] as? String == "返信")
        #expect(rows[1]["type"] as? String == "thread_resolved")
        #expect(rows[1]["resolved"] as? Bool == true)
    }

    @Test func reviewResetLineHasOnlyCommonFields() throws {
        let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ReviewLog(url: dir.appending(path: "review-log.jsonl"))
        log.append(.reviewReset, ref: ref, location: location)
        let rows = try lines(at: log.url)
        #expect(rows[0]["type"] as? String == "review_reset")
        #expect(rows[0]["location"] as? String == "11111111-2222-3333-4444-555555555555")
        #expect(Set(rows[0].keys) == ["ts", "type", "repository", "number", "location"])
    }
}
