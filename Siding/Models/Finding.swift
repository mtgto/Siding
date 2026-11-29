import Foundation

/// Claude Code が指摘ファイル (`findings.json`) に書き出す 1 件の指摘。
/// 書式は `ClaudeLauncher.systemPrompt` と合わせる
nonisolated struct Finding: Codable, Hashable, Sendable, Identifiable {
    enum Severity: String, Codable, Comparable, CaseIterable, Sendable {
        case must, ask, nits

        static func < (lhs: Severity, rhs: Severity) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }
    }

    /// 修正案を試した進み具合。Claude が書く
    enum FixStatus: String, Codable, Sendable {
        case trying, verified, failed
    }

    enum Source: String, Codable, Sendable {
        case myReview = "my-review"
        case user
    }

    let id: String
    let severity: Severity
    let path: String
    /// ファイル全体への指摘のときは nil
    let line: Int?
    let startLine: Int?
    let side: DiffSide
    let commit: String?
    let title: String
    let body: String
    let suggestion: String?
    let verified: String?
    let source: Source
    var fixStatus: FixStatus? = nil
    /// 送信済みの指摘の追従で Claude が書く、スレッドの状況の判定
    var followUp: String? = nil
    /// `followUp` を判定した時点のコミット
    var followUpCommit: String? = nil
    /// 返信の下書き。利用者が確認してから積む
    var replyDraft: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, severity, path, line, startLine = "start_line", side, commit, title, body, suggestion, verified, source
        case fixStatus = "fix_status"
        case followUp = "follow_up", followUpCommit = "follow_up_commit", replyDraft = "reply_draft"
    }
}

nonisolated struct FindingsParseResult: Equatable, Sendable {
    let findings: [Finding]
    /// 除いた指摘の理由 (利用者に見せる)
    let problems: [String]
    /// 総評。ない・壊れているときは nil
    let summary: ReviewSummary?
}

nonisolated enum FindingsFileError: Error, Equatable {
    case invalidJSON(String)
}

nonisolated enum FindingsFile {
    /// 指摘ファイルを読む。壊れた指摘は 1 件ずつ除いて `problems` に理由を入れ、ファイル全体は捨てない
    static func parse(_ data: Data) throws(FindingsFileError) -> FindingsParseResult {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw .invalidJSON(error.localizedDescription)
        }
        guard let object = root as? [String: Any], let entries = object["findings"] as? [Any] else {
            throw .invalidJSON("トップレベルが {\"findings\": [...]} の形ではありません")
        }

        var findings: [Finding] = []
        var problems: [String] = []
        var seen = Set<String>()
        for (index, entry) in entries.enumerated() {
            let number = index + 1
            guard let dict = entry as? [String: Any] else {
                problems.append("\(number) 件目: オブジェクトではありません")
                continue
            }
            let label = (dict["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                .map { "\(number) 件目 (id: \($0))" } ?? "\(number) 件目"
            switch validate(dict) {
            case .failure(let reason):
                problems.append("\(label): \(reason.message)")
            case .success(let finding):
                if seen.insert(finding.id).inserted {
                    findings.append(finding)
                } else {
                    problems.append("\(label): id が重複しています (最初の 1 件だけ使います)")
                }
            }
        }

        var summary: ReviewSummary?
        if let raw = object["summary"], !(raw is NSNull) {
            switch validateSummary(raw) {
            case .success(let value): summary = value
            case .failure(let reason): problems.append("総評: \(reason.message)")
            }
        }
        return FindingsParseResult(findings: findings, problems: problems, summary: summary)
    }

    private static func validateSummary(_ raw: Any) -> Result<ReviewSummary, Reason> {
        func fail(_ message: String) -> Result<ReviewSummary, Reason> { .failure(Reason(message: message)) }

        guard let dict = raw as? [String: Any] else {
            return fail("summary が verdict / reason / checks / commit を持つオブジェクトではありません")
        }
        guard let verdict = (dict["verdict"] as? String).flatMap(ReviewSummary.Verdict.init(rawValue:)) else {
            return fail("verdict が merge / fix_first / discuss ではありません")
        }
        guard let reason = dict["reason"] as? String, !reason.isEmpty else { return fail("reason がありません") }
        guard let commit = dict["commit"] as? String, !commit.isEmpty else { return fail("commit がありません") }
        var checks: [String] = []
        if let rawChecks = dict["checks"], !(rawChecks is NSNull) {
            guard let strings = rawChecks as? [String] else {
                return fail("checks が文字列の配列ではありません")
            }
            checks = strings
        }
        return .success(ReviewSummary(verdict: verdict, reason: reason, checks: checks, commit: commit))
    }

    private struct Reason: Error { let message: String }

    private static func validate(_ dict: [String: Any]) -> Result<Finding, Reason> {
        func fail(_ message: String) -> Result<Finding, Reason> { .failure(Reason(message: message)) }

        guard let id = dict["id"] as? String, !id.isEmpty else { return fail("id がありません") }
        guard let severity = (dict["severity"] as? String).flatMap(Finding.Severity.init(rawValue:)) else {
            return fail("severity が must / ask / nits ではありません")
        }
        guard let path = dict["path"] as? String, !path.isEmpty else { return fail("path がありません") }
        guard let title = dict["title"] as? String else { return fail("title がありません") }
        guard let body = dict["body"] as? String else { return fail("body がありません") }

        var line: Int?
        if let raw = dict["line"], !(raw is NSNull) {
            guard let value = integer(raw), value >= 1 else { return fail("line が 1 以上の整数ではありません") }
            line = value
        }
        var startLine: Int?
        if let raw = dict["start_line"], !(raw is NSNull) {
            guard let line, let value = integer(raw), value >= 1, value < line else {
                return fail("start_line が line より小さい 1 以上の整数ではありません")
            }
            startLine = value
        }
        var side = DiffSide.right
        if let raw = dict["side"], !(raw is NSNull) {
            guard let value = (raw as? String).flatMap(DiffSide.init(rawValue:)) else {
                return fail("side が RIGHT / LEFT ではありません")
            }
            side = value
        }
        var source = Finding.Source.myReview
        if let raw = dict["source"], !(raw is NSNull) {
            guard let value = (raw as? String).flatMap(Finding.Source.init(rawValue:)) else {
                return fail("source が my-review / user ではありません")
            }
            source = value
        }
        return .success(Finding(
            id: id, severity: severity, path: path, line: line, startLine: startLine, side: side,
            commit: dict["commit"] as? String, title: title, body: body,
            suggestion: nonEmpty(dict["suggestion"]), verified: nonEmpty(dict["verified"]), source: source,
            // 書き間違いで指摘ごと捨てないように、知らない値は無視する
            fixStatus: (dict["fix_status"] as? String).flatMap(Finding.FixStatus.init(rawValue:)),
            followUp: nonEmpty(dict["follow_up"]), followUpCommit: nonEmpty(dict["follow_up_commit"]),
            replyDraft: nonEmpty(dict["reply_draft"])))
    }

    /// 空の文字列は書いていないのと同じに扱う (試している間に Claude が空にすることがある)
    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func integer(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double == double.rounded() ? number.intValue : nil
    }
}

/// pending review に積むコメントの初期本文 (利用者がシートで編集できる)
nonisolated enum FindingComment {
    static func body(for finding: Finding) -> String {
        var text = "[\(finding.severity.rawValue)] \(finding.title)\n\n\(finding.body)"
        guard let suggestion = finding.suggestion else { return text }

        var code = suggestion
        while code.hasSuffix("\n") { code.removeLast() }
        let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: code) + 1))
        if finding.side == .right && finding.line != nil {
            text += "\n\n\(fence)suggestion\n\(code)\n\(fence)"
        } else {
            text += "\n\n修正案:\n\(fence)\n\(code)\n\(fence)"
        }
        return text
    }

    private static func longestBacktickRun(in text: String) -> Int {
        var longest = 0, current = 0
        for character in text {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }
}
