# Siding コードレビューツール フェーズ 3 (指摘リストと pending review) 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Claude が書いた指摘ファイルをレビューウィンドウ右側の指摘リストに出し、利用者が「指摘する / 見送り」を決めると、指摘するものだけがアプリから GitHub の pending review に積まれる。最後にアプリから Approve / Comment / Request changes で送信できる。レビュー中の行動は JSONL に記録する。

**Architecture:** 指摘ファイル (`pr-<n>/findings.json`) は Claude だけが書き、アプリは読むだけ。`FindingsSource` がローカルならファイルを直接、Pod なら `Executor` 越しの `cat` で数秒おきに読み、`FindingList` (@Observable、ウィンドウごと) が検証して一覧にする。利用者の決定 (指摘する / 見送り、投稿した本文、GitHub のコメント ID) は `FindingRecordStore` がアプリの保存領域に指摘 ID をキーにして保存する。pending review の作成・行コメントの追加・削除・送信は GraphQL (`ReviewClient` の拡張、`PendingReviewAPI`) で行う。差分ビューには未決の指摘のマーカーを出し、リストとの間で相互にジャンプする。

**Tech Stack:** Swift 6 / SwiftUI (macOS 26、`.inspector`)、Swift Testing、GitHub GraphQL API、TypeScript + `@pierre/diffs` 1.7.2 (`node --test`)

**Spec:** `docs/superpowers/specs/2026-11-28-code-review-tool-design.md` の「指摘リスト」「pending review と送信」「行動ログ」(と、worktree の節の「古いコミットへの指摘」「PR がマージ / クローズされたら worktree の削除を提案する」)。「指摘後の追従」はフェーズ 4。スパイクの結果: `docs/superpowers/spikes/2026-11-28-phase0-results.md`

## Global Constraints

- **利用者が決めていない指摘を GitHub に投稿しない** (設計書のアンチゴール)。GitHub への書き込みは「pending review に積む」「pending から外す」「レビュー送信」の 3 つのボタンからだけ行う。読み込みや同期 (reconcile) の処理から書き込み系の API を呼ばない
- 指摘ファイルはアプリから書き換えない (書き手を分ける)。決定はアプリの保存領域に置く
- pending review の操作は GraphQL を使う (REST では既存の pending review にコメントを追加できないため): `pullRequest.reviews(states: PENDING, first: 1)` (自分のものしか返らない)、`addPullRequestReview` (event なしで pending を作る / event 付きでそのまま送信)、`addPullRequestReviewThread`、`deletePullRequestReviewComment`、`submitPullRequestReview`
- 決定・指摘 ID の名前空間は「PR + 置き場所」ごと。「置き場所」は設定の Claude タブで登録するチェックアウト先 (`WorkspaceConfig`。「ローカル」「Kubernetes」など) で、GitHub の ID ではない。同じリポジトリをローカルと Pod の両方に登録していると、Claude のセッションも指摘ファイルも置き場所ごとに別になり、指摘 ID (`f1`、`f2`…) は Claude が置き場所ごとに付けるため (`ClaudeSessionStore` と同じ考え方)。GitHub に積んだときのコメント ID は決定の中に記録し、フェーズ 4 で指摘とスレッド (その後の返答を含む) を結びつけるのに使う
- アプリの保存領域は `URL.applicationSupportDirectory/Siding/` の下の JSON / JSONL (既存の `ArchiveStore` と同じ流儀。テストでは URL を差し替える)
- ターミナルに送る Claude への依頼文は 1 行 (改行を含めない。改行で途中送信されるため)。末尾に `\r` を付けて送る
- シェルに渡す値はすべて `ShellQuote.quote` を通す
- 既存の流儀: nonisolated な値型、`static func parse...` に切り出してフィクスチャでテスト、UI の文言は日本語、PR 番号は `Text(verbatim:)`
- テストは `xcodebuild test -quiet -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/<名前>`、ビルドは `xcodebuild -quiet -project Siding.xcodeproj -scheme Siding -configuration Debug -derivedDataPath build/DerivedData build`。`cd` やパイプを付けずに単体で実行する (sandbox の除外が効かなくなる)。JS は `make diffview`

## Review Focus

1. **指摘ファイルを読めない瞬間がある**: Claude は指摘を追加するたびにファイル全体を書き直すので、ローカルで 1 秒おきに読むと書き直しの途中 (前半だけ書かれた壊れた JSON) を読むことがある。Pod では作り直し中に `kubectl exec ... cat` が失敗する。一瞬のことでエラーを出したり一覧を空にしたりしないこと (最後に読めた一覧を出し続け、同じ壊れた内容を 2 回続けて読んだときだけエラーにする) → Task 4 のテスト `transientBrokenFileIsNotReported`、`unreachableKeepsLastFindings`
2. **GitHub が行コメントを拒否する**: 行が差分の外、権限がない。指摘は未決のまま残り、理由がシートに出て、行動ログに「指摘する」が記録されないこと → Task 4 の `queueFailureKeepsFindingUndecided`、`staleFindingIsNotQueued`
3. **ブラウザ側で pending review を送信した / コメントを消した**: 再読み込みで「送信済み」や「未決」に戻り、存在しないコメントを積み済みと表示し続けないこと → Task 4 の `reconcileMarksSubmittedAndDropsMissing`
4. **本文や修正案に ``` ・改行・日本語・`'` が入る**: suggestion のフェンスが閉じてしまわないこと、依頼文が 1 行のまま・1 引数のままであること → Task 1 の `suggestionFenceIsLongerThanBackticksInside`、Task 5 の `promptsAreSingleLine`
5. **Claude が ID を重複させる / 指摘を消す / LEFT 側に suggestion を書く**: 重複は最初の 1 件だけ採用して問題として表示する。積み済み・送信済みの指摘はファイルから消えても一覧に残る。LEFT 側や行のない指摘の suggestion は suggestion ブロックにしない → Task 1 の `duplicateIDsKeepFirstAndReportProblem`、`leftSideSuggestionIsPlainCode`、Task 4 の `queuedFindingSurvivesRemovalFromFile`

---

### Task 1: 指摘のモデル、検証、コメント本文

**Files:**
- Create: `Siding/Models/Finding.swift`
- Test: `SidingTests/FindingTests.swift`

**Interfaces:**
- Consumes: 既存の `DiffSide` (`Siding/Models/ReviewModels.swift`)
- Produces:
  - `nonisolated struct Finding: Codable, Hashable, Sendable, Identifiable { let id: String; let severity: Severity; let path: String; let line: Int?; let startLine: Int?; let side: DiffSide; let commit: String?; let title: String; let body: String; let suggestion: String?; let verified: String?; let source: Source }`。JSON のキーは `ClaudeLauncher.systemPrompt` の書式どおり (`start_line` など snake_case)。`enum Severity: String, Codable, Comparable { case must, ask, nits }` (この順に並ぶ)、`enum Source: String, Codable { case myReview = "my-review", user }`
  - `nonisolated enum FindingsFile { static func parse(_ data: Data) throws(FindingsFileError) -> FindingsParseResult }`、`struct FindingsParseResult: Equatable, Sendable { let findings: [Finding]; let problems: [String] }`、`enum FindingsFileError: Error, Equatable { case invalidJSON(String) }`
  - 検証の規則: トップレベルは `{"findings": [...]}` (違えば `invalidJSON`)。1 件ずつ検証し、壊れた指摘は除いて `problems` に「N 件目 (id: f3): severity が must / ask / nits ではありません」の形で理由を入れる (ファイル全体を捨てない)。必須は `id` (空でない)、`severity`、`path` (空でない)、`title`、`body`。`line` は省略可 (ファイル全体への指摘)、あれば 1 以上。`start_line` は `line` があり `start_line < line` のときだけ有効 (違えば問題にする)。`side` は省略時 `RIGHT`、`source` は省略時 `my-review`。未知のキーは無視。ID が重複したら最初の 1 件だけ採用し、問題に入れる
  - `nonisolated enum FindingComment { static func body(for finding: Finding) -> String }`: pending review に積むコメントの初期本文。形は次のとおり (利用者がシートで編集できる):

    ```
    [<severity>] <title>

    <body>

    ```suggestion
    <suggestion>
    ```
    ```

    `<severity>` は指摘の severity (`must` / `ask` / `nits`) をそのまま入れる。suggestion ブロックにするのは `side == .right` かつ `line != nil` のときだけ。それ以外の suggestion は `修正案:` の行のあとに普通のコードブロックで付ける。フェンスは中身に含まれるバッククォートの最長の連続より 1 つ長くする (最低 3)。suggestion の末尾の改行は 1 つに揃える

- [ ] **Step 1: テストを書く**: `parsesFindingWithSnakeCaseKeys` (`start_line`、`verified` を含む 1 件)、`appliesDefaultsForSideAndSource`、`fileLevelFindingHasNoLine`、`invalidEntryIsDroppedWithProblem` (severity が `high` の 2 件目 → findings は 1 件、problems に「2 件目」)、`startLineNotBeforeLineIsProblem`、`duplicateIDsKeepFirstAndReportProblem`、`brokenJSONThrowsInvalidJSON` (`{"findings": [` → `.invalidJSON`)、`commentBodyHasSeverityTitleAndSuggestion`、`leftSideSuggestionIsPlainCode` (LEFT と line なしの両方で ```` ```suggestion ```` を含まない)、`suggestionFenceIsLongerThanBackticksInside` (suggestion に ```` ``` ```` を含む → フェンスが ```` ```` ```` になる)
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/FindingTests` → FAIL (`Finding` が未定義)
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認**: 同じコマンド → PASS
- [ ] **Step 5: Commit** `Add the finding model, findings file validation and comment body`

### Task 2: 決定の保存と行動ログ

**Files:**
- Create: `Siding/Models/FindingDecision.swift`
- Create: `Siding/Services/FindingRecordStore.swift`
- Create: `Siding/Services/ReviewLog.swift`
- Test: `SidingTests/FindingRecordStoreTests.swift`、`SidingTests/ReviewLogTests.swift`

**Interfaces:**
- Consumes: Task 1 の `Finding`
- Produces:
  - `nonisolated struct FindingDecision: Codable, Equatable, Sendable { enum State: String, Codable { case queued, submitted, dismissed }; var state: State; let finding: Finding; var dismissReason: String?; var postedBody: String?; var commentID: String?; var reviewID: String?; var decidedAt: Date }`。`finding` は決定した時点の指摘のスナップショット (ファイルから消えても、worktree を消しても一覧に出せるように)。決定がない指摘は未決
  - `nonisolated enum ReviewEvent: String, Codable, Sendable, CaseIterable { case comment = "COMMENT", approve = "APPROVE", requestChanges = "REQUEST_CHANGES" }` (`FindingDecision.swift` に置く。Task 3 の送信でも使う)
  - `nonisolated struct FindingRecord: Codable, Equatable, Sendable { var decisions: [String: FindingDecision] = [:]; var seenIDs: Set<String> = [] }` (`seenIDs` は行動ログの「指摘が出た」を開き直すたびに重ねて記録しないため)
  - `nonisolated enum FindingRecordStore { static func url(for ref: PRRef, location: UUID, root: URL = defaultRoot) -> URL; static func load(from url: URL) -> FindingRecord; static func save(_ record: FindingRecord, to url: URL) }`。`defaultRoot` = `applicationSupportDirectory/Siding/findings`、ファイルは `<root>/<owner>/<name>/pr-<n>@<location の uuidString>.json`。読めなければログに出して空の記録 (`ArchiveStore` と同じ)。保存は `.atomic`
  - `nonisolated struct ReviewLog: Sendable { let url: URL; static let shared = ReviewLog(url: applicationSupportDirectory/Siding/review-log.jsonl); func append(_ event: ReviewLogEvent, ref: PRRef, location: UUID?, at date: Date = .now) }`。1 行 1 JSON で追記する (ファイルがなければ作る。失敗はログに出すだけで投げない)
  - `nonisolated enum ReviewLogEvent: Sendable` の case と、出力する JSON の `type` とキー:
    - `windowOpened(headSHA: String, author: String?, fileCount: Int, extensions: [String: Int])` → `"window_opened"` (PR のメタ情報。拡張子なしは `""`)
    - `findingAdded(Finding)` → `"finding_added"`、`finding`
    - `findingUpdated(before: Finding, after: Finding)` → `"finding_updated"` (修正案を試させた結果の `suggestion` / `verified` の変化もこれで残る)
    - `findingRemoved(id: String)` → `"finding_removed"`
    - `findingDecided(Finding, state: FindingDecision.State, reason: String?)` → `"finding_decided"`
    - `findingEdited(id: String, before: String, after: String)` → `"finding_edited"` (積んだ本文が `FindingComment.body` と違うとき)
    - `findingUndone(id: String, from: FindingDecision.State, reason: String)` → `"finding_undone"` (`reason` は `"user"` か `"missing-on-github"`)
    - `claudeRequested(id: String?, kind: String)` → `"claude_requested"` (`kind` は `"try-fix"` / `"recheck"` / `"rewrite-file"`)
    - `reviewSubmitted(event: ReviewEvent, body: String, queuedIDs: [String])` → `"review_submitted"`
    - どの行にも `ts` (ISO 8601)、`type`、`repository`、`number`、`location` (uuidString か null) を入れる

- [ ] **Step 1: テストを書く**: `recordURLIsPerPRAndLocation`、`roundTripsRecordWithDecisions` (一時ディレクトリ)、`missingOrBrokenFileLoadsEmptyRecord`、`appendsOneJSONLinePerEvent` (2 回 append → 2 行、各行を `JSONSerialization` で読んで `type`・`repository`・`number`・`location` を確かめる)、`findingDecidedLineContainsFindingAndReason`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/FindingRecordStoreTests -only-testing:SidingTests/ReviewLogTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Store finding decisions and append review actions to a JSONL log`

### Task 3: pending review の GraphQL API

**Files:**
- Create: `Siding/Services/PendingReviewClient.swift` (`extension ReviewClient: PendingReviewAPI` と解析)
- Modify: `Siding/Services/ReviewClient.swift` (`graphQL(_:)` を `private` から同じモジュールで使える `func graphQL(_ body:, operation: String)` にし、ログの `reviewThreads` 固定をやめて `operation` を出す)
- Test: `SidingTests/PendingReviewClientTests.swift`

**Interfaces:**
- Consumes: Task 2 の `ReviewEvent`
- Produces:
  - `nonisolated struct PendingReview: Equatable, Sendable { let id: String; let commitOID: String; let commentCount: Int }`
  - `nonisolated struct PendingReviewState: Equatable, Sendable { let pullRequestID: String; let review: PendingReview? }`
  - `nonisolated struct NewReviewComment: Equatable, Sendable { let path: String; let body: String; let line: Int?; let startLine: Int?; let side: DiffSide }`。`line == nil` は `subjectType: FILE`、範囲は `startLine` + `startSide: side`
  - `nonisolated protocol PendingReviewAPI: Sendable`:
    - `func pendingReviewState(_ ref: PRRef) async throws -> PendingReviewState`: `repository.pullRequest { id reviews(states: PENDING, first: 1) { nodes { id commit { oid } comments { totalCount } } } }`
    - `func createPendingReview(pullRequestID: String, commitOID: String) async throws -> PendingReview`: `addPullRequestReview(input: {pullRequestId, commitOID})` (event なし)
    - `func addThread(reviewID: String, comment: NewReviewComment) async throws -> String`: `addPullRequestReviewThread` → 返った `thread.comments(first: 1).nodes[0].id` (コメントの node ID。`ReviewComment.id` と同じ種類)
    - `func deleteComment(id: String) async throws`: `deletePullRequestReviewComment`
    - `func submit(_ state: PendingReviewState, event: ReviewEvent, body: String) async throws`: `review` があれば `submitPullRequestReview(input: {pullRequestReviewId, event, body})`、なければ `addPullRequestReview(input: {pullRequestId, event, body})`
  - 解析は `static func parsePendingReviewState(_:)`、`parsePendingReview(_:)` (作成の応答)、`parseAddedCommentID(_:)`、`parseMutation(_:)` (`errors` があれば `GitHubError.graphQL(messages:)`。GitHub の文言をそのまま利用者に見せるため)

- [ ] **Step 1: テストを書く** (フィクスチャの JSON): `parsesPendingReviewStateWithAndWithoutReview`、`parsesCreatedPendingReview`、`parsesAddedThreadCommentID`、`mutationErrorsBecomeGraphQLError` (`"errors":[{"message":"Line could not be resolved"}]` → `.graphQL(messages: ["Line could not be resolved"])`)、`newCommentVariables` (`line: nil` → `subjectType` が `FILE` で `line` なし、範囲 → `startLine` と `startSide`。変数の組み立ては `static func threadVariables(reviewID:comment:) -> ...` に切り出して `JSONEncoder` の出力で確かめる)
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/PendingReviewClientTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS。続けて `ReviewClientDecodingTests` も PASS (`graphQL` の変更で壊れていない)
- [ ] **Step 5: Commit** `Add GraphQL calls to build and submit a pending review`

### Task 4: 指摘ファイルの読み取りと `FindingList`

**Files:**
- Create: `Siding/Services/FindingsSource.swift`
- Create: `Siding/Stores/FindingList.swift`
- Test: `SidingTests/FindingsSourceTests.swift`、`SidingTests/FindingListTests.swift`

**Interfaces:**
- Consumes: Task 1〜3 のすべて、既存の `Executor`、`CommandRunner`、`WorkspaceConfig.findingsPath(_:)`、`ReviewThread`
- Produces:
  - `nonisolated protocol FindingsSource: Sendable { func read() async throws -> Data? }` (ファイルがなければ nil)
  - `nonisolated struct LocalFindingsSource: FindingsSource { let path: String }` (`Data(contentsOf:)`。ない (`NSFileReadNoSuchFileError`) なら nil)
  - `nonisolated struct CommandFindingsSource: FindingsSource { init(config: WorkspaceConfig, ref: PRRef, runner: any CommandRunner) }`。スクリプトは `if [ -e P ]; then cat P; else exit 3; fi` (`P` は quote 済み)。終了コード 3 → nil、それ以外の 0 以外 → `ExecutorError.failed`
  - `nonisolated enum FindingsSources { static func make(config: WorkspaceConfig, ref: PRRef, runner: any CommandRunner) -> any FindingsSource; static func pollInterval(for: WorkspaceConfig.Location) -> Duration }` (`.local` は `LocalFindingsSource`、それ以外は `CommandFindingsSource`。間隔はローカル 1 秒、それ以外 3 秒)
  - `@Observable final class FindingList`:
    - `init(ref: PRRef, location: UUID, source: any FindingsSource, makeAPI: @escaping () -> (any PendingReviewAPI)?, recordURL: URL, log: ReviewLog, now: @escaping () -> Date = Date.init)` (`makeAPI` は `ReviewSession` と同じくトークンを毎回読み直すため)
    - `private(set) var findings: [Finding]` (最後に読めた指摘)、`private(set) var record: FindingRecord`、`private(set) var problem: Problem?` (`enum Problem: Equatable { case unreadable(String), invalidEntries([String]), unreachable(String) }`)、`private(set) var busyIDs: Set<String>`
    - 表示用: `var undecided: [Finding]` (決定のないもの。severity → path → line の順)、`var queued: [FindingDecision]` (`.queued` と `.submitted`)、`var dismissed: [FindingDecision]`
    - `func ingest(_ data: Data?)`: 読んだ内容を反映する (ポーリングから呼ぶ。テストはこれを直接呼ぶ)。内容が前回と同じなら何もしない。壊れた JSON は前回も同じ内容だったときだけ `.unreadable` にし、`findings` は消さない。nil (ファイルなし) は `findings = []`。読めたら `problem` は `invalidEntries` か nil。行動ログ: `seenIDs` にない ID → `findingAdded` (して `seenIDs` に入れて保存)、前回読んだ内容と比べて変わった指摘 → `findingUpdated`、なくなった ID → `findingRemoved` (前回の内容と比べるのは同じウィンドウの中だけ)
    - `func readFailed(_ error: any Error)`: `problem = .unreachable(...)`、`findings` はそのまま
    - `func poll(interval: Duration) async`: キャンセルされるまで `source.read()` → `ingest` / `readFailed` を繰り返す
    - `func dismiss(_ id: String, reason: String?)`、`func undo(_ id: String) async throws` (見送り → 未決はローカルだけ。`.queued` → `deleteComment` してから未決に戻す。`.submitted` は何もしない)
    - `func queue(_ id: String, body: String, headSHA: String) async throws`: (1) `finding.commit` があって `headSHA` と違えば `FindingListError.staleCommit` (2) `pendingReviewState` → なければ `createPendingReview(commitOID: headSHA)` (既存の pending review が別のコミットに付いていても止めない。README の TODO) (3) `addThread` (4) 成功したときだけ `.queued` の決定を保存し、`findingDecided` (本文が `FindingComment.body` と違えば `findingEdited` も) を記録する。処理中は `busyIDs` に入れ、同じ ID の 2 回目の呼び出しは何もしない
    - `func submit(event: ReviewEvent, body: String) async throws`: `pendingReviewState` → `api.submit` → `.queued` をすべて `.submitted` にして `reviewSubmitted` を記録
    - `func reconcile(threads: [ReviewThread])`: `.queued` の決定について、`commentID` のコメントが threads にあって `isPending == false` なら `.submitted`、どこにもなければ決定を消して未決に戻し `findingUndone(reason: "missing-on-github")` を記録する。GitHub への書き込みはしない
    - `func isStale(_ finding: Finding, headSHA: String) -> Bool` (`commit` があって head と違う)
    - `enum FindingListError: LocalizedError { case staleCommit, noToken }` (文言: 「古いコミットへの指摘です。Claude に再確認させてください」「GitHub のトークンが未設定です」)
    - 「古いコミットへの指摘」: 作者が追加コミットを push して再読み込みすると head が進み、古いコミットを見て書いた指摘は行番号がずれているかもしれない。そのため積まずに、Claude に新しい差分で見直させる (Task 5 の `recheckPrompt`)。Claude が指摘ファイルの `commit` と行を直せば、古いコミットの扱いでなくなる

- [ ] **Step 1: テストを書く** (fake の `FindingsSource` と `PendingReviewAPI` を使う。fake は呼ばれた引数を記録する):
  - FindingsSourceTests: `commandSourceReturnsNilWhenFileMissing` (fake runner が status 3 → nil)、`commandSourceQuotesPath` (パスに `'` と空白)、`localSourceReadsAndReturnsNilWhenMissing` (一時ディレクトリ)
  - FindingListTests: `ingestShowsUndecidedSortedBySeverity`、`transientBrokenFileIsNotReported` (壊れた内容を 1 回 → `problem == nil` で前の findings が残る。同じ内容をもう 1 回 → `.unreadable`)、`unreachableKeepsLastFindings`、`newFindingIsLoggedOnceAcrossReopen` (同じ recordURL で FindingList を作り直して同じ内容を ingest → `finding_added` は 1 行)、`updatedSuggestionIsLogged`、`queuePostsToExistingPendingReview` (fake の state に review あり → `createPendingReview` は呼ばれない、`addThread` の comment に `FindingComment` の本文と line / side)、`queueCreatesPendingReviewOnHead`、`queueFailureKeepsFindingUndecided` (`addThread` が `GitHubError.graphQL` を投げる → 投げ直し、undecided のまま、ログに `finding_decided` がない)、`staleFindingIsNotQueued` (API は呼ばれない)、`editedBodyIsLogged`、`queuedFindingSurvivesRemovalFromFile` (積んだ後に空の findings を ingest → `queued` に残る)、`undoQueuedDeletesPendingComment`、`submitMarksQueuedAsSubmitted`、`reconcileMarksSubmittedAndDropsMissing` (fake の api はどれも呼ばれない)
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/FindingsSourceTests -only-testing:SidingTests/FindingListTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Read the findings file and keep decisions in FindingList`

### Task 5: Claude への依頼文

**Files:**
- Modify: `Siding/Services/ClaudeLauncher.swift`
- Test: `SidingTests/ClaudeLauncherTests.swift`

**Interfaces:**
- Consumes: Task 1 の `Finding`、`FindingsParseResult` の問題の文言
- Produces (どれも改行を含まない 1 行。指摘の `title` などに改行があれば空白に置き換える):
  - `static func tryFixPrompt(finding: Finding) -> String`: 「指摘ファイルの指摘 <id> (<path>:<line> <title>) の修正案を試して。始める前に `git status` で worktree に変更がないことを確かめ、変更があれば何もせずに知らせて。修正案を worktree で実装して関連するテストを実行し、通ったら指摘ファイルのその指摘の suggestion (line の範囲を置き換えるコード) と verified (実行したコマンドと結果) を更新して。最後に、結果にかかわらず自分が加えた変更をすべて元に戻して、`git status` を試す前と同じにして。コミットと push はしない」
  - `static func recheckPrompt(finding: Finding, headSHA: String) -> String`: 「指摘ファイルの指摘 <id> (<title>) は古いコミット <commit 7 桁> に対するもの。現在の head <headSHA> の差分で、まだ当てはまるか確かめて。当てはまるなら id は変えずに path / line / start_line / side を今の差分に合わせ、commit を <headSHA> にして更新して。当てはまらなければ指摘ファイルからその指摘を消して、理由を教えて」
  - `static func rewriteFindingsPrompt(path: String, problems: [String]) -> String`: 「指摘ファイル <path> を Siding が読めませんでした (<problems を「、」でつないだもの>)。追加の指示の形式どおりに書き直して」
  - `systemPrompt` に次の 2 行を加える: 「指摘ファイルは一時ファイルに書いてから mv で置き換える (書いている途中の内容を Siding が読まないように)」「指摘する / 見送りの決定は利用者が Siding で行う。指摘ファイルに決定を書いたり、見送られた指摘を消したりしない」

- [ ] **Step 1: テストを書く**: `promptsAreSingleLine` (title に `\n` を含む指摘で 3 つとも `\n` と `\r` を含まない)、`tryFixPromptMentionsIDAndRestore`、`recheckPromptContainsHeadSHA`、`systemPromptAsksForAtomicWrite`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/ClaudeLauncherTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Add Claude prompts to try a fix, recheck a finding and rewrite the findings file`

### Task 6: 差分ビューの指摘マーカーとジャンプ

**Files:**
- Modify: `DiffView/src/protocol.ts`、`DiffView/src/annotations.ts`、`DiffView/src/annotations.test.ts`、`DiffView/src/main.ts`、`DiffView/src/style.css`
- Create: `DiffView/src/findings.ts` (マーカーの描画)
- Modify: `Siding/Models/DiffPayload.swift` (`FindingPayload`、`LineRef`)
- Modify: `Siding/Views/Review/DiffWebView.swift`
- Create: `Siding/Views/Review/PendingCalls.swift`
- Test: `SidingTests/DiffPayloadTests.swift`、`SidingTests/PendingCallsTests.swift`

**Interfaces:**
- Consumes: Task 1 の `Finding`
- Produces (JS、protocol.ts と DiffPayload.swift で同じ形):
  - `FindingPayload = { id: string; severity: 'must' | 'ask' | 'nits'; title: string; side: 'LEFT' | 'RIGHT'; line: number; startLine: number | null }` (行のある指摘だけ渡す)。Swift は `FindingPayload.from(_ finding: Finding) -> FindingPayload?` (`line` がなければ nil)、`encode(to:)` を自前で書いて `startLine` の nil を `null` にする
  - `LineRef = { side: 'LEFT' | 'RIGHT'; line: number }`
  - `showFile(file, options, findings: FindingPayload[], reveal: LineRef | null)` (引数を追加)、`setFindings(findings: FindingPayload[])` (表示中のファイルの注釈だけ差し替える。`@pierre/diffs` に注釈だけを差し替える API がなければ同じファイルを `lineAnnotations` を変えて描き直す)、`revealLine(ref: LineRef)` (その行にスクロールして一瞬強調する。差分の外にたたまれていて見つからなければ、展開してから探す。描画がまだなら描画のあとに行う)
  - JS → Swift: `{ type: 'findingClicked', id: string }` (マーカーのクリック)
  - `buildAnnotations(file, findings)`: 注釈の metadata を `{ kind: 'line', threads, findings }` にして、同じ side と行のスレッドと指摘を 1 つの注釈にまとめる。範囲の指摘は `line` (最後の行) に付ける。outdated の注釈はこれまでどおり
  - マーカーは severity ごとに色を分けたバッジとタイトル (例: `must` は赤、`ask` は青、`nits` は灰色。ダークモードでも読めること)
- Produces (Swift):
  - `nonisolated struct PendingCalls<Action> { enum Kind: Int, CaseIterable, Comparable { case content, options, findings, reveal }; mutating func set(_ kind: Kind, _ action: Action); mutating func drain() -> [Action] }`: JS の準備ができる前の呼び出しを種類ごとに最後の 1 つだけ残し、`Kind` の順に返す。`DiffWebController` の `pending` をこれに置き換える (README の TODO「表示オプションを JS の準備ができる前に変えると空白のまま」の修正を兼ねる)
  - `DiffWebController`: `showFile(_:options:findings:reveal:)`、`setFindings(_ findings: [FindingPayload])`、`revealLine(_ ref: LineRef)`、`var onFindingClicked: (String) -> Void`

- [ ] **Step 1: テストを書く**:
  - annotations.test.ts: `merges a thread and a finding on the same line into one annotation`、`puts a LEFT finding on the deletions side`、`anchors a range finding at its last line`
  - DiffPayloadTests: `encodesFindingWithNullStartLine`、`fileLevelFindingHasNoPayload`
  - PendingCallsTests: `keepsLastPerKindAndDrainsInKindOrder` (`findings` → `content` → `findings` の順に set → drain は `[content, 2 回目の findings]`)、`drainEmpties`
- [ ] **Step 2: 失敗を確認**: `make diffview` (npm test で FAIL)、`-only-testing:SidingTests/DiffPayloadTests -only-testing:SidingTests/PendingCallsTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認**: `make diffview` → 成功、Swift のテスト → PASS
- [ ] **Step 5: Commit** `Show finding markers in the diff view and jump between the list and the diff`

### Task 7: 指摘リストとレビュー送信の UI

**Files:**
- Create: `Siding/Views/Review/FindingsListView.swift` (右側の inspector)
- Create: `Siding/Views/Review/FindingSheets.swift` (`QueueFindingSheet`、`DismissFindingSheet`)
- Create: `Siding/Views/Review/SubmitReviewSheet.swift`
- Modify: `Siding/Views/Review/ReviewWindow.swift`
- Modify: `Siding/Stores/ReviewSession.swift` (`func refreshThreads() async`: スレッドとコメント数だけ取り直す)
- Modify: `README.md` (TODO の整理)
- Test: `SidingTests/ReviewSessionTests.swift` (`refreshThreadsUpdatesThreadsAndCounts`)

**Interfaces:**
- Consumes: Task 1〜6 のすべて、既存の `ClaudePane.send(_:)` / `state`
- 作るもの:
  - `ReviewWindow`: `workspaceConfig` が決まったら `FindingList` を作る (`FindingsSources.make`、`FindingRecordStore.url(for:location:)`、`ReviewLog.shared`、`makeAPI` は `KeychainStore.loadToken().map { ReviewClient(token: $0) }`)。`.task(id:)` で `poll(interval: FindingsSources.pollInterval(for:))` を回し、ウィンドウを閉じれば止まる。置き場所が未設定なら FindingList は作らず、inspector には「このリポジトリの置き場所を設定すると、Claude の指摘がここに出ます」
  - `session.load()` が成功するたびに `findingList.reconcile(threads: session.threads)`。初回の読み込みのあと `windowOpened` を 1 回記録する
  - 指摘を積んだ・外した・送信したあとは `session.refreshThreads()` → `reconcile` → 表示中のファイルを描き直す (自分の pending のコメントが差分に「未送信」で出る)
  - 差分ビューのマーカーは未決の指摘だけ (積んだものは pending のスレッドとして出るため、見送りは出さない)。`findings` が変わったら `web.setFindings` で表示中のファイルの分を送る
  - ツールバー: 「指摘リスト」トグル (`.inspector(isPresented:)`、`@AppStorage("ReviewShowsFindings")`、既定で表示)、「レビュー送信」ボタン (`paperplane`)
  - `FindingsListView`: 上に問題のバナー (`.unreadable` / `.invalidEntries` は内容と「Claude に書き直しを頼む」ボタン、`.unreachable` は控えめな 1 行)。「未決 (N)」の各行に severity のバッジ、タイトル、`path:line`、修正案あり / verified / 古いコミット (`isStale`) のバッジ。行を選ぶと該当ファイルを開いてその行へジャンプ (別のファイルなら `session.selection` を変えて `showFile` の `reveal` で、同じファイルなら `revealLine`)。差分のマーカーをクリックすると、その行を選んで見えるところまでスクロールする。行のボタン / コンテキストメニュー: 「指摘する…」(古いコミットの指摘では無効にし、マウスを乗せると「古いコミットへの指摘です。Claude に再確認させてください」と出す)、「見送り…」、「Claude に修正案を試させる」、古いコミットなら「Claude に再確認させる」(`recheckPrompt` をターミナルに送る。Claude が指摘ファイルを直すとバッジが消え、「指摘する…」を押せるようになる)。Claude のボタンは `claude?.state == .running` のときだけ有効で、`pane.send(prompt + "\r")` と `claudeRequested` の記録を行う。下に「指摘する (N)」「見送り (N)」を `DisclosureGroup` で (既定でたたむ)。各行に「取り消す」(`undo`。送信済みには出さない)、見送りの理由、積んだ本文
  - `QueueFindingSheet`: `path:line` と side、`TextEditor` に `FindingComment.body(for:)` を入れた状態で開く。「pending review に積む」(⌘↩) で `queue`。処理中はボタンを無効にし、失敗したらシートに GitHub の文言を出して閉じない
  - `DismissFindingSheet`: 理由 (任意、1 行) と「見送る」
  - `SubmitReviewSheet`: 種類 (`コメント` / `承認` / `変更を依頼`)、全体コメントの `TextEditor`、「pending review のコメント: N 件」(開いたときに `pendingReviewState` で取る)。未決の指摘があれば「未決の指摘が N 件あります」と出す。コメントと変更を依頼は、全体コメントが空で pending のコメントも 0 件なら送信できない。失敗したら GitHub の文言を出して閉じない。成功したら閉じて `session.load()` (スレッドと会話を更新)
- README の TODO: 「表示オプションを JS の準備ができる前に変えると空白」を消す (Task 6 で直る)。「Pending Review をしてから更新された場合に対処する」を加える (pending review に積んだ後に作者が push すると、pending review は古いコミットに付いたままになる。そこへ新しいコミット向けの指摘を積んだときの挙動は未確認。レアケースで、ずれてもコミュニケーションで補えるので、いまは止めない)

- [ ] **Step 1: `refreshThreads` のテストを書く** → `-only-testing:SidingTests/ReviewSessionTests` で FAIL を確認
- [ ] **Step 2: `refreshThreads` と UI を実装する** → 同じテストが PASS
- [ ] **Step 3: ビルドと全テスト**: ビルドのコマンド → エラーなし。`xcodebuild test -quiet -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS'` → PASS
- [ ] **Step 4: 利用者が手で確認する** (自分が書いた検証用の PR で。他人の PR に試し投稿しない)
  - Claude の初回レビューが終わると、指摘が右のリストに出る (ローカルとカスタムの前置きの両方)。差分の該当行にマーカーが出て、リストとマーカーで相互にジャンプできる
  - 「指摘する…」で本文を直して積むと、GitHub の PR ページで pending review に入っている。差分ビューに「未送信」で出る。「取り消す」で pending から消える
  - 「見送り」で決定済みに移り、ウィンドウを開き直しても状態が残る
  - 「Claude に修正案を試させる」で依頼文がターミナルに届き、終わると suggestion / verified のバッジが付く。worktree が元に戻っている (`git status` が空)
  - 指摘ファイルをわざと壊すと (2 回の読み取りのあと) エラーと「Claude に書き直しを頼む」が出る
  - 「レビュー送信」でコメントとして送信できる。ブラウザから送信した場合も、再読み込みで「送信済み」になる
  - `~/Library/Application Support/Siding/review-log.jsonl` に一連の行動が記録されている
- [ ] **Step 5: Commit** `Add the findings list, pending review and review submission to the review window`

### Task 8: worktree の削除と、マージ / クローズされた PR での提案

**Files:**
- Modify: `Siding/Models/ReviewModels.swift` (`PRDetail` に `var state: PRState = .open`、`nonisolated enum PRState: Sendable, Equatable { case open, closed, merged }`)
- Modify: `Siding/Services/ReviewClient.swift` (`parseDetail` で `state` と `merged` を読む)
- Modify: `Siding/Views/Review/ReviewWindow.swift`
- Modify: `README.md` (TODO の整理)
- Test: `SidingTests/ReviewClientDecodingTests.swift`

**Interfaces:**
- Consumes: 既存の `WorktreeManager.remove(_:)`、`ClaudePane.stop()`、Task 7 の `FindingList`
- 決めたこと (README の TODO「worktree の削除 UI と指摘ファイルの扱い」): 指摘ファイルは worktree と一緒に消してよい。決定した指摘は `FindingDecision.finding` のスナップショットとしてアプリの保存領域に残り、行動ログも残るため。消えるのは未決の指摘だけ (PR を閉じた後には不要)
- ツールバーの「…」メニューに「worktree を削除…」(置き場所が決まっているときだけ)。確認のアラート: 「pr-<n> の worktree と指摘ファイルを削除します。決定した指摘と行動ログはアプリに残ります。Claude のセッションは終了します (会話の記録は残り、再接続すると worktree を作り直して再開できます)」。削除は `claude?.stop()` → `WorktreeManager.remove` → FindingList に nil を ingest。失敗したらアラートで理由を出す
- `detail.state` が `.merged` / `.closed` で置き場所が決まっていれば、ウィンドウ上部にバナー「この PR はマージされています / クローズされています。worktree を削除しますか?」と「削除…」「閉じる」(閉じたらこのウィンドウでは出さない)
- README の TODO: Claude セッションの「マージ / クローズされたら worktree の削除を提案する」を消し、代わりに「ウィンドウを開かなくても、設定画面などで閉じた PR の worktree をまとめて削除できるようにする」を入れる

- [ ] **Step 1: テストを書く**: `parsesDetailStateOpenClosedMerged` (`"state":"closed","merged":true` → `.merged`、`"closed"` + `false` → `.closed`、`"open"` → `.open`)
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/ReviewClientDecodingTests` → FAIL
- [ ] **Step 3: 実装する** (UI を含む)
- [ ] **Step 4: 成功を確認**: 同じテスト → PASS、ビルドのコマンド → エラーなし。利用者が手で確認する: マージ済みの PR を開くとバナーが出て、削除すると `<workRoot>/<owner>/<name>/pr-<n>` が消え、指摘リストの決定済みは残る。再接続で worktree が作り直される
- [ ] **Step 5: Commit** `Delete a PR worktree from the review window and suggest it for closed PRs`

## フェーズ 3 でやらないこと

- 送信済みの指摘の追従 (返信あり / コード変更あり / 未対応 / 解決済み)、前回レビュー以降の差分、スレッドの resolve と返信、「Claude に対応状況を確認させる」(フェーズ 4)。`.submitted` の決定と `commentID` はフェーズ 4 でスレッドと対応づけるために残しておく
- Pending Review をしてから PR が更新された場合の対処 (README の TODO に入れる。Task 7)
- 行のクリックから Claude に「この行を指摘して」と頼む操作 (指摘の追加は会話で頼む)
- 指摘の本文の Markdown プレビュー
- 閉じた PR の worktree の一括削除 (README の TODO に入れる)
- 行動ログからの `my-review` の更新 (設計書で次の段階)
