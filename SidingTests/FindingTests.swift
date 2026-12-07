import Foundation
import Testing
@testable import Siding

struct FindingTests {
    private func parse(_ json: String) throws(FindingsFileError) -> FindingsParseResult {
        try FindingsFile.parse(Data(json.utf8))
    }

    private func finding(
        severity: Finding.Severity = .must, line: Int? = 42, side: DiffSide = .right,
        suggestion: String? = nil
    ) -> Finding {
        Finding(
            id: "f1", severity: severity, path: "a.swift", line: line, startLine: nil, side: side,
            commit: nil, title: "タイトル", body: "本文", suggestion: suggestion, verified: nil, source: .myReview)
    }

    @Test func parsesFindingWithSnakeCaseKeys() throws {
        let result = try parse("""
        {"findings": [{"id": "f1", "severity": "ask", "path": "a/b.swift", "line": 42, "start_line": 40,
        "side": "LEFT", "commit": "abc123", "title": "T", "body": "B", "suggestion": "x", "verified": "swift test: ok",
        "source": "user", "unknown": 1}]}
        """)
        #expect(result.problems.isEmpty)
        #expect(result.findings == [
            Finding(id: "f1", severity: .ask, path: "a/b.swift", line: 42, startLine: 40, side: .left,
                    commit: "abc123", title: "T", body: "B", suggestion: "x", verified: "swift test: ok", source: .user)
        ])
    }

    @Test func parsesFixStatusAndIgnoresUnknownValue() throws {
        let result = try parse("""
        {"findings": [
          {"id": "f1", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B", "fix_status": "trying"},
          {"id": "f2", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B", "fix_status": "failed"},
          {"id": "f3", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B", "fix_status": "done?"},
          {"id": "f4", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B"}
        ]}
        """)
        // 進み具合の書き間違いで指摘ごと捨てない
        #expect(result.problems.isEmpty)
        #expect(result.findings.map(\.fixStatus) == [.trying, .failed, nil, nil])
    }

    @Test func parsesFollowUpFields() throws {
        let result = try parse("""
        {"findings": [
          {"id": "f1", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B",
           "follow_up": "直っている", "follow_up_commit": "abc123", "reply_draft": "修正しました"},
          {"id": "f2", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B"},
          {"id": "f3", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B",
           "follow_up": "  ", "follow_up_commit": "", "reply_draft": "\\n"}
        ]}
        """)
        #expect(result.problems.isEmpty)
        #expect(result.findings.map(\.followUp) == ["直っている", nil, nil])
        #expect(result.findings.map(\.followUpCommit) == ["abc123", nil, nil])
        #expect(result.findings.map(\.replyDraft) == ["修正しました", nil, nil])
    }

    @Test func emptySuggestionAndVerifiedAreAbsent() throws {
        let result = try parse("""
        {"findings": [{"id": "f1", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B",
        "suggestion": "", "verified": "  "}]}
        """)
        #expect(result.findings.first?.suggestion == nil)
        #expect(result.findings.first?.verified == nil)
    }

    @Test func appliesDefaultsForSideAndSource() throws {
        let result = try parse("""
        {"findings": [{"id": "f1", "severity": "nits", "path": "a", "line": 1, "title": "T", "body": "B"}]}
        """)
        #expect(result.findings.first?.side == .right)
        #expect(result.findings.first?.source == .myReview)
    }

    @Test func fileLevelFindingHasNoLine() throws {
        let result = try parse("""
        {"findings": [{"id": "f1", "severity": "must", "path": "a", "title": "T", "body": "B"}]}
        """)
        #expect(result.problems.isEmpty)
        #expect(result.findings.count == 1)
        #expect(result.findings[0].line == nil)
    }

    @Test func invalidEntryIsDroppedWithProblem() throws {
        let result = try parse("""
        {"findings": [
        {"id": "f1", "severity": "must", "path": "a", "line": 1, "title": "T", "body": "B"},
        {"id": "f2", "severity": "high", "path": "a", "line": 1, "title": "T", "body": "B"}]}
        """)
        #expect(result.findings.map(\.id) == ["f1"])
        #expect(result.problems.count == 1)
        #expect(result.problems[0].contains("2 件目"))
        #expect(result.problems[0].contains("f2"))
    }

    @Test func startLineNotBeforeLineIsProblem() throws {
        let result = try parse("""
        {"findings": [{"id": "f1", "severity": "must", "path": "a", "line": 5, "start_line": 5, "title": "T", "body": "B"}]}
        """)
        #expect(result.findings.isEmpty)
        #expect(result.problems.count == 1)
    }

    @Test func duplicateIDsKeepFirstAndReportProblem() throws {
        let result = try parse("""
        {"findings": [
        {"id": "f1", "severity": "must", "path": "a", "line": 1, "title": "first", "body": "B"},
        {"id": "f1", "severity": "ask", "path": "a", "line": 2, "title": "second", "body": "B"}]}
        """)
        #expect(result.findings.map(\.title) == ["first"])
        #expect(result.problems.count == 1)
    }

    @Test func brokenJSONThrowsInvalidJSON() {
        #expect(throws: FindingsFileError.self) { try parse(#"{"findings": ["#) }
        do {
            _ = try parse(#"{"findings": ["#)
        } catch {
            guard case .invalidJSON = error else {
                Issue.record("unexpected error \(error)")
                return
            }
        }
        #expect(throws: FindingsFileError.self) { try parse(#"[]"#) }
    }

    @Test func commentBodyHasSeverityTitleAndSuggestion() {
        let body = FindingComment.body(for: finding(suggestion: "let x = 1\n\n"))
        #expect(body == "[must] タイトル\n\n本文\n\n```suggestion\nlet x = 1\n```")
    }

    @Test func commentBodyWithoutSuggestionHasNoFence() {
        let body = FindingComment.body(for: finding())
        #expect(body == "[must] タイトル\n\n本文")
    }

    @Test func leftSideSuggestionIsPlainCode() {
        let left = FindingComment.body(for: finding(side: .left, suggestion: "old"))
        #expect(!left.contains("```suggestion"))
        #expect(left.contains("修正案:\n```\nold\n```"))
        let fileLevel = FindingComment.body(for: finding(line: nil, suggestion: "old"))
        #expect(!fileLevel.contains("```suggestion"))
        #expect(fileLevel.contains("修正案:"))
    }

    @Test func suggestionFenceIsLongerThanBackticksInside() {
        let body = FindingComment.body(for: finding(suggestion: "```\ncode\n```"))
        #expect(body.contains("````suggestion\n```\ncode\n```\n````"))
    }

    @Test func parsesSummary() throws {
        let result = try parse("""
        {"summary": {"verdict": "fix_first", "reason": "f1 を直せばよい", "checks": ["動作確認"], "commit": "abc1234"},
         "findings": []}
        """)
        #expect(result.problems.isEmpty)
        #expect(result.summary == ReviewSummary(verdict: .fixFirst, reason: "f1 を直せばよい", checks: ["動作確認"], commit: "abc1234"))
    }

    @Test func summaryChecksAreOptional() throws {
        let result = try parse(#"{"summary": {"verdict": "merge", "reason": "R", "commit": "c"}, "findings": []}"#)
        #expect(result.summary?.checks == [])
    }

    @Test func nullSummaryChecksParseAsEmpty() throws {
        let result = try parse(#"{"summary": {"verdict": "merge", "reason": "R", "checks": null, "commit": "c"}, "findings": []}"#)
        #expect(result.summary?.checks == [])
        #expect(result.problems.isEmpty)
    }

    @Test func missingSummaryIsNotAProblem() throws {
        let result = try parse(#"{"findings": []}"#)
        #expect(result.summary == nil)
        #expect(result.problems.isEmpty)
    }

    @Test func summaryWrittenAsTextNamesTheExpectedShape() throws {
        // Claude が総評を文章 1 本で書いたとき。「Claude に書き直しを頼む」の依頼文にこの理由が入るので、直し方が分かる文にする
        let result = try parse(#"{"summary": "マージしてよい", "findings": []}"#)
        #expect(result.problems == ["総評: summary が verdict / reason / checks / commit を持つオブジェクトではありません"])
    }

    @Test(arguments: [
        #"{"verdict": "approve", "reason": "R", "commit": "c"}"#,
        #"{"verdict": "merge", "reason": "", "commit": "c"}"#,
        #"{"verdict": "merge", "reason": "R"}"#,
        #"{"verdict": "merge", "reason": "R", "commit": "c", "checks": ["a", 1]}"#,
        #""merge""#,
    ])
    func brokenSummaryKeepsFindings(_ summary: String) throws {
        let result = try parse("""
        {"summary": \(summary), "findings": [{"id": "f1", "severity": "must", "path": "a.swift", "title": "T", "body": "B"}]}
        """)
        #expect(result.summary == nil)
        #expect(result.findings.map(\.id) == ["f1"])
        #expect(result.problems.count == 1)
        #expect(result.problems[0].hasPrefix("総評: "))
    }

    @Test func summaryMarkdownListsChecksAfterReason() {
        let summary = ReviewSummary(verdict: .fixFirst, reason: "f1 を直せばよい", checks: ["動作確認", "ログ"], commit: "abc1234")
        #expect(summary.markdown == "f1 を直せばよい\n\nマージ前に確かめること:\n- 動作確認\n- ログ")
        #expect(ReviewSummary(verdict: .merge, reason: "問題なし", checks: [], commit: "abc1234").markdown == "問題なし")
    }
}
