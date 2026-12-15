import SwiftUI
import Testing
@testable import Siding

@Suite(.tags(.snapshot))
struct FindingsListViewSnapshotTests {
    private let head = "head0000"
    private let dir = URL.temporaryDirectory.appending(path: "siding-snapshot-\(UUID().uuidString)")
    private let decidedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private func finding(
        _ id: String, severity: Finding.Severity, path: String, line: Int?, title: String, body: String,
        suggestion: String? = nil, verified: String? = nil
    ) -> Finding {
        Finding(
            id: id, severity: severity, path: path, line: line, startLine: nil, side: .right, commit: nil,
            title: title, body: body, suggestion: suggestion, verified: verified, source: .myReview)
    }

    /// 総評、未決 (1 件は選択中)、指摘する、見送りがそろった一覧
    private func makeList() throws -> FindingList {
        let queued = finding(
            "f3", severity: .ask, path: "Siding/Stores/FindingList.swift", line: 120,
            title: "ソートの安定性", body: "同じ severity と path の指摘の並びが毎回変わらないか確認したいです")
        let dismissed = finding(
            "f4", severity: .nits, path: "README.md", line: nil, title: "表記ゆれ", body: "「ワークツリー」と「worktree」が混在しています")
        var record = FindingRecord()
        record.decisions["f3"] = FindingDecision(
            state: .queued, finding: queued, postedBody: "[ask] ソートの安定性\n\n並びが毎回変わらないか確認したいです",
            commentID: "C-1", decidedAt: decidedAt)
        record.decisions["f4"] = FindingDecision(
            state: .dismissed, finding: dismissed, dismissReason: "別の PR で直す", decidedAt: decidedAt)
        let ref = PRRef(owner: "octo", name: "app", number: 12)
        let location = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let recordURL = dir.appending(path: "record.json")
        FindingRecordStore.save(record, to: recordURL)

        let list = FindingList(
            ref: ref, location: location, source: EmptyFindingsSource(), makeAPI: { nil },
            recordURL: recordURL, log: ReviewLog(url: dir.appending(path: "review-log.jsonl")),
            now: { decidedAt }, footer: { "" })
        let file: [String: Any] = [
            "summary": [
                "verdict": "fix_first", "commit": head,
                "reason": "エラー処理に 1 件直してほしい箇所があります。それ以外は問題ありません",
                "checks": ["手元でレビューウィンドウを開き直して、決定が残ることを確認する"],
            ],
            "findings": [
                [
                    "id": "f1", "severity": "must", "path": "Siding/Services/GitHubClient.swift", "line": 42,
                    "title": "トークンが空のときに例外が握りつぶされる",
                    "body": "`try?` で失敗を捨てているため、トークンが未設定でも成功したように見えます。エラーを呼び出し元に返してください",
                    "suggestion": "let token = try loadToken()",
                    "verified": "xcodebuild test で GitHubClientTests が通ることを確認",
                ],
                [
                    "id": "f2", "severity": "nits", "path": "Siding/Views/ContentView.swift", "line": 8,
                    // 2 行に収まらないタイトル (省略されても ID が見えること)
                    "title": "Combine を import しているが使っていないので消し、同じように使っていない import がほかのビューにも残っていないかを確かめてほしい",
                    "body": "Combine を使っていません",
                ],
            ],
        ]
        list.ingest(try JSONSerialization.data(withJSONObject: file, options: [.sortedKeys]))
        return list
    }

    @Test func allSections() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = try makeList()
        let view = FindingsListView(
            list: list,
            actions: FindingActionHandler(list: list, claude: nil, headSHA: head, present: { _ in }),
            findingsPath: "/tmp/findings.json",
            selection: .constant("f1"),
            open: { _ in },
            afterWrite: {})
        assertViewSnapshot(of: view, size: CGSize(width: 360, height: 720))
    }
}
