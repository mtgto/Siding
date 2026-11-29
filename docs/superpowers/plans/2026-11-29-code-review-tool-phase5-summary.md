# 総評 (フェーズ 5) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Claude が指摘ファイルの `summary` に書いた PR 全体の総評 (マージしてよいか) を、指摘リストの一番上のカードに表示する。

**Architecture:** 総評は `findings.json` のトップレベルの `summary` に置き、今の指摘ファイルの読み取り (`FindingsFile.parse` → `FindingList.ingest`) で一緒に読む。`FindingList` は最後に読めた総評を `FindingRecord` に残し、ファイルから消えても表示し続ける。書き直しは、総評のカードのボタン 1 つから、送信済み指摘の確認 (フェーズ 4 の follow-up) と総評の書き直しを 1 回の依頼文で頼む。

**Tech Stack:** Swift 6 / SwiftUI (macOS 26、既定 MainActor、MemberImportVisibility)、Swift Testing

**Spec:** `docs/superpowers/specs/2026-11-28-code-review-tool-design.md` の「総評」の節

## Global Constraints

- `summary` のキー: `verdict` (`merge` / `fix_first` / `discuss`)、`reason` (文字列)、`checks` (文字列の配列、任意)、`commit` (head の commit SHA)
- 表示の文言と色: `merge` = 「マージしてよい」(緑)、`fix_first` = 「直してから」(橙)、`discuss` = 「要相談」(青)
- 古い総評の文言: 「古いコミットでの総評」。短い SHA (7 文字以上) の前方一致は同じコミットとみなす (`FindingList.isStale` と同じ規則)
- 総評がないときの文言: 「総評はまだありません」
- ボタンの文言: 「修正を確認して総評を更新」。Claude が実行中のときだけ押せる。自動では頼まない
- 「送信済み」の見出しの「Claude に対応状況を確認させる」は外す。各指摘の行の「Claude: …」の 1 行は残す
- `summary` の形が崩れていても指摘の読み取りは止めない。理由は既存の `FindingList.Problem.invalidEntries` に足す
- GitHub への書き込みは一切増やさない (総評は表示だけ)
- 依頼文は `ClaudeLauncher.oneLine` で 1 行にする
- xcodebuild は単体で実行する (cd やパイプを付けない)

## Review Focus

- Claude が指摘を更新して `summary` のないファイルに書き直した → カードは前の総評を出し続ける (Task 2 のテスト)
- `summary` の `verdict` が想定外 (`approve` など) や `commit` がない → 指摘は全部読め、問題の一覧に総評の理由が出る (Task 1・2 のテスト)
- Claude が `commit` に短い SHA を書いた → 古い総評と出さない (Task 2 のテスト)
- フェーズ 4 までの記録 (`summary` のない `FindingRecord` の JSON) → そのまま読める (Task 2 のテスト)
- `checks` が省略・空・文字列以外を含む → 省略と空は `[]`、文字列以外は問題として出す (Task 1 のテスト)

---

### Task 1: 総評のモデルと読み取り

**Files:**
- Modify: `Siding/Models/Finding.swift` (`FindingsParseResult`、`FindingsFile.parse`)
- Create: `Siding/Models/ReviewSummary.swift`
- Test: `SidingTests/FindingTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct ReviewSummary: Codable, Equatable, Sendable { var verdict: Verdict; var reason: String; var checks: [String]; var commit: String }`
  - `enum ReviewSummary.Verdict: String, Codable, Sendable { case merge, fixFirst = "fix_first", discuss }`
  - `FindingsParseResult` に `let summary: ReviewSummary?` を足す (既存の呼び出しは `summary: nil` を渡す)

- [ ] **Step 1: Write the failing tests** (`FindingTests`)

```swift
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

@Test func missingSummaryIsNotAProblem() throws {
    let result = try parse(#"{"findings": []}"#)
    #expect(result.summary == nil)
    #expect(result.problems.isEmpty)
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
```

- [ ] **Step 2: Run to verify they fail**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination platform=macOS,arch=arm64 -only-testing:SidingTests/FindingTests -quiet`
Expected: コンパイルエラー (`ReviewSummary` がない)

- [ ] **Step 3: Implement**

`ReviewSummary.swift` に型を置く。`FindingsFile.parse` は `object["summary"]` があれば検証し、崩れていれば `summary = nil` で `"総評: <理由>"` を `problems` に足す (理由は `verdict が merge / fix_first / discuss ではありません`、`reason がありません`、`commit がありません`、`checks が文字列の配列ではありません`、`オブジェクトではありません`)。`reason` と `commit` は空文字も「ない」とみなす。

- [ ] **Step 4: Run to verify they pass** (Step 2 と同じコマンド。Expected: PASS)

- [ ] **Step 5: Commit** — `git commit -m "Read the overall verdict from the findings file"`

---

### Task 2: FindingList が総評を持ち、記録に残す

**Files:**
- Modify: `Siding/Models/FindingDecision.swift` (`FindingRecord`)
- Modify: `Siding/Stores/FindingList.swift`
- Test: `SidingTests/FindingListTests.swift`、`SidingTests/FindingRecordStoreTests.swift`

**Interfaces:**
- Consumes: Task 1 の `ReviewSummary`、`FindingsParseResult.summary`
- Produces:
  - `FindingRecord.summary: ReviewSummary? = nil` (最後に読めた総評)
  - `FindingList.summary: ReviewSummary?` (表示する総評。初期値は記録の値)
  - `FindingList.isSummaryStale(headSHA: String) -> Bool` (総評がなければ false)

- [ ] **Step 1: Write the failing tests**

`FindingListTests` (既存の `entry` / `file` / `list()` / `recordURL` を使う。`file` は `summary` を渡せるように `file(_ entries:, summary: [String: Any]? = nil)` に広げる):

```swift
@Test func keepsLastSummaryWhenFileDropsIt() {
    defer { try? FileManager.default.removeItem(at: dir) }
    let list = list()
    let summary: [String: Any] = ["verdict": "merge", "reason": "R", "commit": head]
    list.ingest(file([entry("f1")], summary: summary))
    #expect(list.summary?.verdict == .merge)
    // Claude が summary を書き忘れて指摘だけ書き直しても、前の総評を出し続ける
    list.ingest(file([entry("f1", body: "更新")]))
    #expect(list.summary?.reason == "R")
    // 記録に残るので、開き直しても出る
    #expect(self.list().summary?.reason == "R")
}

@Test func brokenSummaryKeepsPreviousAndReportsProblem() {
    defer { try? FileManager.default.removeItem(at: dir) }
    let list = list()
    list.ingest(file([entry("f1")], summary: ["verdict": "merge", "reason": "R", "commit": head]))
    list.ingest(file([entry("f1"), entry("f2")], summary: ["verdict": "approve", "reason": "R2", "commit": head]))
    #expect(list.summary?.reason == "R")
    #expect(list.undecided.count == 2)
    guard case .invalidEntries(let problems) = list.problem else { Issue.record("問題が出ていない"); return }
    #expect(problems.contains { $0.hasPrefix("総評: ") })
}

@Test func summaryIsStaleOnlyForAnotherCommit() {
    defer { try? FileManager.default.removeItem(at: dir) }
    let list = list()
    #expect(!list.isSummaryStale(headSHA: head))
    list.ingest(file([], summary: ["verdict": "merge", "reason": "R", "commit": String(head.prefix(7))]))
    #expect(!list.isSummaryStale(headSHA: head))
    list.ingest(file([], summary: ["verdict": "merge", "reason": "R", "commit": "0000000"]))
    #expect(list.isSummaryStale(headSHA: head))
}
```

`FindingRecordStoreTests`:

```swift
@Test func decodesRecordWithoutSummary() throws {
    // フェーズ 4 までの記録
    let record = try JSONDecoder().decode(FindingRecord.self, from: Data(#"{"decisions": {}, "seenIDs": []}"#.utf8))
    #expect(record.summary == nil)
}
```

- [ ] **Step 2: Run to verify they fail** (`-only-testing:SidingTests/FindingListTests -only-testing:SidingTests/FindingRecordStoreTests`。Expected: コンパイルエラー)

- [ ] **Step 3: Implement**

`ingest` で `result.summary` が nil でなく、今の `summary` と違えば `summary` と `record.summary` を更新して `saveRecord()`。nil なら何もしない (ファイルがない・summary がない・崩れているのどれでも前の総評を残す)。`isSummaryStale` は `isStale` と同じ前方一致の規則にする。

- [ ] **Step 4: Run to verify they pass**

- [ ] **Step 5: Commit** — `git commit -m "Keep the last overall verdict across findings rewrites and reopening"`

---

### Task 3: Claude への指示と依頼文

**Files:**
- Modify: `Siding/Services/ClaudeLauncher.swift`
- Test: `SidingTests/ClaudeLauncherTests.swift`

**Interfaces:**
- Produces: `static func summaryPrompt(items: [(finding: Finding, commentURL: URL)], headSHA: String) -> String` (1 行)。`followUpPrompt(items:headSHA:)` は消す (Task 4 で呼び出しも置き換える)

- [ ] **Step 1: Write the failing tests** (`ClaudeLauncherTests`。既存の `followUpPromptsAreSingleLine` の `followUpPrompt` の呼び出しは `summaryPrompt` に置き換え、テスト名も `followUpAndSummaryPromptsAreSingleLine` にする)

```swift
@Test func systemPromptDescribesSummary() {
    let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config)
    #expect(prompt.contains(#""summary""#))
    #expect(prompt.contains("merge | fix_first | discuss"))
    #expect(prompt.contains("summary を消さない"))
}

@Test func initialPromptAsksForSummary() {
    #expect(ClaudeLauncher.initialPrompt(detail: detail).contains("summary"))
}

@Test func summaryPromptChecksSubmittedFindingsThenRewritesSummary() {
    let url = URL(string: "https://github.com/octo/app/pull/12#discussion_r1")!
    let prompt = ClaudeLauncher.summaryPrompt(items: [(finding(title: "T"), url)], headSHA: "abc123")
    #expect(prompt.contains("f3 (https://github.com/octo/app/pull/12#discussion_r1)"))
    #expect(prompt.contains("follow_up"))
    #expect(prompt.contains("summary"))
    #expect(prompt.contains("abc123"))
    #expect(!prompt.contains("\n"))
}

@Test func summaryPromptWithoutSubmittedFindingsOnlyRewritesSummary() {
    let prompt = ClaudeLauncher.summaryPrompt(items: [], headSHA: "abc123")
    #expect(prompt.contains("summary"))
    #expect(prompt.contains("abc123"))
    #expect(!prompt.contains("follow_up"))
}
```

- [ ] **Step 2: Run to verify they fail**

- [ ] **Step 3: Implement**

- system prompt の JSON の例をトップレベル `{"summary": {...}, "findings": [...]}` にし、`summary` の各キーに説明を付ける (`verdict`: `merge | fix_first | discuss` (マージしてよい / 直してから / 要相談)、`reason`、`checks`、`commit`: 総評を書いたときの head の commit SHA)
- 守ることに足す: 「指摘ファイルを書き直すときは summary を消さない」「総評を書くときは commit に今の head を書く」
- `initialPrompt`: 指摘を書き出した後、PR 全体の総評を指摘ファイルの summary に書くよう頼む
- `summaryPrompt`: items があれば、今の `followUpPrompt` の確認 (follow_up / follow_up_commit、戻すときの severity / path / line / side / title / body と同じ id) に続けて「そのあと PR 全体の総評を summary に書き直して。commit に <headSHA>、reason には直った件数と残っている指摘も書く」。items が空なら総評の書き直しだけ。どちらも「GitHub には投稿しない」で終える

- [ ] **Step 4: Run to verify they pass**

- [ ] **Step 5: Commit** — `git commit -m "Ask Claude for an overall verdict with the first review and on request"`

---

### Task 4: 総評のカード

**Files:**
- Create: `Siding/Views/Review/SummaryCard.swift`
- Modify: `Siding/Views/Review/FindingsListView.swift` (一番上に「総評」の Section、`submittedHeader` からボタンを外す、`followUpTargets` はカードのボタンに渡す)
- Modify: `Siding/Views/Review/FindingActions.swift` (`requestFollowUp` を `requestSummary(_ items: [(finding: Finding, commentURL: URL)])` に置き換え。行動ログの kind は `"summary"`)
- Modify: `README.md`、spec の「総評」の節 (実装での決定があれば)

**Interfaces:**
- Consumes: Task 2 の `FindingList.summary` / `isSummaryStale(headSHA:)`、Task 3 の `ClaudeLauncher.summaryPrompt`
- Produces: `struct SummaryCard: View { let summary: ReviewSummary?; let isStale: Bool; let canAskClaude: Bool; let request: () -> Void }`

- [ ] **Step 1: Implement `SummaryCard`** — Global Constraints の文言と色。判定は既存の `Badge`、古ければ横に「古いコミットでの総評」(`.orange`、`.caption2`)。`reason` は折り返して全文、`checks` が空でなければ「マージ前に確かめること:」と箇条書き。総評がなければ「総評はまだありません」。どちらもボタン「修正を確認して総評を更新」を出し、`canAskClaude` が false なら無効にしてヘルプに「Claude が起動しているときに使えます」。`headSHA` が nil (`FindingActionHandler.headSHA`) なら古さは判定しない (false)

- [ ] **Step 2: 組み込む** — `FindingsListView` の `List` の最初に `Section("総評") { SummaryCard(...) }`。`request` は `actions.requestSummary(followUpTargets)`。`submittedHeader` は `Text("送信済み (\(n))")` だけにする

- [ ] **Step 3: Build and test**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination platform=macOS,arch=arm64 -only-testing:SidingTests -quiet`
Expected: 全テスト PASS、警告なし

- [ ] **Step 4: README** — 機能一覧の「Claude に対応状況を確認させる」の行を、総評のカードと「修正を確認して総評を更新」の説明に書き換える

- [ ] **Step 5: Commit** — `git commit -m "Show the overall verdict at the top of the findings list"`
