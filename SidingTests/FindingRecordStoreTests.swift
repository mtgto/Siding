import Foundation
import Testing
@testable import Siding

struct FindingRecordStoreTests {
    private let ref = PRRef(owner: "octo", name: "repo", number: 7)
    private let location = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func tempDir() -> URL {
        URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
    }

    private func finding() -> Finding {
        Finding(
            id: "f1", severity: .ask, path: "a.swift", line: 10, startLine: 8, side: .left,
            commit: "abc", title: "タイトル", body: "本文", suggestion: "fix", verified: "ok", source: .user)
    }

    @Test func recordURLIsPerPRAndLocation() {
        let root = URL(filePath: "/tmp/findings-root")
        let url = FindingRecordStore.url(for: ref, location: location, root: root)
        #expect(url.path == "/tmp/findings-root/octo/repo/pr-7@11111111-2222-3333-4444-555555555555.json")
    }

    @Test func roundTripsRecordWithDecisions() {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = FindingRecordStore.url(for: ref, location: location, root: root)
        let queued = FindingDecision(
            state: .queued, finding: finding(), dismissReason: nil, postedBody: "本文", commentID: "C1",
            reviewID: "R1", decidedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let dismissed = FindingDecision(
            state: .dismissed, finding: finding(), dismissReason: "不要", postedBody: nil, commentID: nil,
            reviewID: nil, decidedAt: Date(timeIntervalSince1970: 1_700_000_100))
        let record = FindingRecord(decisions: ["f1": queued, "f2": dismissed], seenIDs: ["f1", "f2", "f3"])
        FindingRecordStore.save(record, to: url)
        #expect(FindingRecordStore.load(from: url) == record)
    }

    @Test func missingOrBrokenFileLoadsEmptyRecord() throws {
        let root = tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "x.json")
        #expect(FindingRecordStore.load(from: url) == FindingRecord())
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(FindingRecordStore.load(from: url) == FindingRecord())
    }
}
