# Siding コードレビューツール フェーズ 4 (指摘後の追従) 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 送信済みの指摘を GitHub のレビュースレッドと結びつけ、指摘リストに「返信あり / コード変更あり / 未対応 / 解決済み」で出す。再レビューでは前回レビューしたコミットからの差分に切り替えられ、Claude に対応状況を判定させ、スレッドの resolve と返信 (pending review に積む) までアプリで済む。

**Architecture:** スレッドとの対応づけは、決定に記録済みの `commentID` を含むスレッドを探すだけ (新しい保存はしない)。状況の判定は純粋な関数 `FollowUp.evaluate` に切り出し、`FindingList` が `reconcile` で受け取ったスレッドと、ウィンドウが compare API で求めた「コメント以降に変わったファイル」を持って判定する。「前回レビューしたコミット」は GitHub の自分の最新の送信済みレビューの commit から求める (ブラウザで送信した場合も効くように)。Claude への依頼は既存と同じく 1 行の依頼文を送り、結果は指摘ファイルの新しいキー (`follow_up`、`follow_up_commit`、`reply_draft`) に書かせる。PR の更新は既存の一覧のポーリング (`PullRequestStore` の `updatedAt`) で気づき、スレッドだけ取り直す。head が進んでいたらバナーで知らせ、worktree の更新は利用者のボタンで行う。

**Tech Stack:** Swift 6 / SwiftUI (macOS 26)、Swift Testing、GitHub GraphQL / REST API。差分ビュー (`DiffView/`) は変更しない

**Spec:** `docs/superpowers/specs/2026-11-28-code-review-tool-design.md` の「指摘後の追従 (再レビュー)」。フェーズ分割は `docs/superpowers/plans/2026-11-28-code-review-tool-phase0-spike.md` の表 (フェーズ 4)。フェーズ 3 の計画 `docs/superpowers/plans/2026-11-28-code-review-tool-phase3-findings.md` の Global Constraints を引き継ぐ

## Global Constraints

- **利用者が決めていない内容を GitHub に投稿しない** (設計書のアンチゴール)。GitHub への書き込みは利用者のボタン (返信を積む・未送信の返信を消す・resolve / unresolve) からだけ行う。ポーリングや reconcile、Claude の判定の取り込みから書き込み系の API を呼ばない。Claude には投稿させない (返信は下書きを指摘ファイルに書かせるだけ)
- **返信は pending review に積む** (設計書)。`addPullRequestReviewThreadReply(input: {pullRequestReviewId, pullRequestReviewThreadId, body})`。pending review がなければ head に作る (フェーズ 3 の `queue` と同じ)。resolve は `resolveReviewThread` / `unresolveReviewThread` で即時に反映される (pending review とは関係ない)
- 指摘ファイルはアプリから書き換えない。スレッドを見た時刻はアプリの保存領域 (`FindingDecision`) に置く
- フェーズ 3 で保存した記録 (`FindingRecord` の JSON) がそのまま読めること。新しいフィールドはすべて省略可能にする
- ターミナルに送る依頼文は `ClaudeLauncher.oneLine` で 1 行にしてから送る (指摘の title やコメントの URL に制御文字が混ざっていても端末を操作させない)
- 既存の流儀: nonisolated な値型、`static func parse...` に切り出してフィクスチャでテスト、UI の文言は日本語、PR 番号は `Text(verbatim:)`、`import os` (MemberImportVisibility)
- テストは `xcodebuild test -quiet -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/<名前>`、ビルドは `xcodebuild -quiet -project Siding.xcodeproj -scheme Siding -configuration Debug -derivedDataPath build/DerivedData build`。`cd` やパイプを付けずに単体で実行する (sandbox の除外が効かなくなる)
- 作業ブランチは main から切った `phase4-follow-up`

## 設計上の決定 (設計書に書かれていないもの)

- **状況は 1 つの主な状況 + 付随する印で持つ**。主な状況の優先順位: スレッドが見つからない > 解決済み > 返信あり > コード変更あり > 未対応。返信とコード変更が両方あれば、主な状況は「返信あり」で、「コード変更あり」も印として出す
- **「返信あり」**: スレッドの 2 件目以降のコメントのうち、自分のもの (`viewerDidAuthor`) でも未送信 (`PENDING`) でもなく、`createdAt` が「最後に見た時刻」より後のもの。最後に見た時刻がなければ、他人の返信はすべて新しい。送信済みの行を選んだら、そのスレッドの最新のコメントの `createdAt` を「最後に見た時刻」として保存する (Mac の時計とのずれを避けるため GitHub の時刻を使う)
- **「コード変更あり」**: スレッドが outdated か、スレッドの最初のコメントの `originalCommit` から head までの compare でそのファイルが変わっている。compare に失敗したら (force-push で古いコミットがないなど) outdated だけで判定する
- **「前回レビューしたコミット」**: GraphQL の `pullRequest.reviews(last: 100, states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED])` から `viewerDidAuthor` が真の最後のレビューの `commit.oid`。設計書は「覚えておく」だが、ブラウザで送信したレビューにも効くように GitHub から求める。head と同じか見つからなければ「前回から」は選べない
- **「前回から」の差分**: compare `前回のコミット...head` のファイル一覧をツリーに出し、各ファイルの base 側は前回のコミットの内容にする。base ブランチを PR に取り込んでいると、その変更も含まれる (compare の仕様。そのままにする)。compare に失敗したら「PR 全体」に戻して理由を出す
- **PR の更新の検知**: レビューウィンドウにも `PullRequestStore` を渡し、この PR の `updatedAt` が変わったらスレッドだけ取り直して判定を更新する。同時に detail を取り直し、head が進んでいたら「新しいコミットがあります」バナーに「再読み込み」を出す (読んでいる最中に差分を勝手に入れ替えない)。一覧にない PR (クローズ済みなど) は自動では更新しない
- **worktree の更新**: Claude の起動時に worktree を進めた head を `ClaudePane` が覚え、それが表示中の head と違えば「worktree を更新」ボタンを出す。押すと Claude を止めずに `WorktreeManager.prepare` を実行する (作業中の変更があれば進めずに知らせる。既存の dirty の扱い)
- **Claude の判定と返信の下書き**は指摘ファイルの同じ id の指摘に書かせる。送信済みの指摘が指摘ファイルから消えていたら、送信した内容 (id、path、line、title、body) で戻してから書くよう依頼文で指示する (決定があるので未決には戻らない)
- 差分ビューのカードからの返信・resolve は作らない (指摘リストからだけ)。Siding 以外で書いたスレッドの追従もしない (README の TODO に入れる)

## Review Focus

1. **force-push で前回のコミットや指摘したコミットが GitHub から消えている**: compare が 404 になる。「前回から」は選べても失敗したら「PR 全体」に戻って理由が出ること、「コード変更あり」は outdated だけで判定され、エラーで送信済みの一覧が出なくならないこと → Task 4 の `sinceLastReviewFallsBackWhenCompareFails`、Task 3 の `followUpWithoutChangedPathsUsesOutdatedOnly`
2. **GitHub でスレッドやコメントが消された**: 送信済みの指摘は一覧に残り「スレッドが見つかりません」になり、返信・resolve のボタンは出ないこと (存在しないスレッドに書き込まない) → Task 2 の `missingThreadIsReported`、Task 3 の `replyToMissingThreadThrows`
3. **自分の返信と未送信の返信**: 自分で返信した・pending に積んだだけで「返信あり」にならないこと → Task 2 の `ownAndPendingRepliesAreNotNew`
4. **pending review がない / ブラウザで送信済み**のときに返信する: pending review を head に作って積むこと。返信のあとにスレッドを取り直すと、未送信の返信がスレッドに出ること → Task 3 の `replyCreatesPendingReviewWhenNone`、`replyUsesExistingPendingReview`
5. **フェーズ 3 の記録や古い指摘ファイル**: `threadSeenAt` のない記録、`follow_up` のない指摘が読めること。依頼文に改行や ESC が入らないこと → Task 2 の `decodesPhase3RecordWithoutSeenAt`、`parsesFollowUpFields`、Task 5 の `followUpPromptsAreSingleLine`

---

### Task 1: GitHub から取るものを増やす

**Files:**
- Modify: `Siding/Models/ReviewModels.swift` (`ReviewComment`)
- Modify: `Siding/Services/ReviewClient.swift` (スレッドのクエリ、compare、前回のレビュー)
- Modify: `Siding/Stores/ReviewSession.swift` (`ReviewDataSource` に 2 つ追加。実装は Task 4)
- Modify: `Siding/Services/PendingReviewClient.swift` (返信と resolve)
- Test: `SidingTests/ReviewClientDecodingTests.swift`、`SidingTests/PendingReviewClientTests.swift`。`SidingTests/ReviewSessionTests.swift` と `SidingTests/FindingListTests.swift` の fake に新しいメソッドを足す (コンパイルを通すだけ。Task 3 / 4 で使う)

**Interfaces:**
- Produces:
  - `ReviewComment` に `var body: String = ""` (Markdown の原文。リストに出す)、`var isMine: Bool = false` (`viewerDidAuthor`)、`var originalCommit: String? = nil` (`originalCommit.oid`) を足す。既存の呼び出しを壊さないよう既定値付きの `var` にする。スレッドのクエリのコメントに `body viewerDidAuthor originalCommit { oid }` を足す
  - `ReviewClient.compareFiles(_ ref: PRRef, base: String, head: String) async throws -> [FileChange]`: REST `GET /repos/{repo}/compare/{base}...{head}` の `files` (`RawFile` と同じ形。上限 300 件はそのまま)。解析は `static func parseCompareFiles(_ data: Data) throws -> [FileChange]`
  - `ReviewClient.lastReviewedCommit(_ ref: PRRef) async throws -> String?`: 上の「設計上の決定」のクエリ。解析は `static func parseLastReviewedCommit(_ data: Data) throws -> String?` (`errors` は `GitHubError.graphQL`)
  - `ReviewDataSource` に `func compareFiles(_ ref: PRRef, base: String, head: String) async throws -> [FileChange]` と `func lastReviewedCommit(_ ref: PRRef) async throws -> String?`
  - `PendingReviewAPI` に `func addReply(reviewID: String, threadID: String, body: String) async throws -> String` (返ったコメントの node ID。`addPullRequestReviewThreadReply { comment { id } }`) と `func setResolved(threadID: String, resolved: Bool) async throws` (`resolveReviewThread` / `unresolveReviewThread(input: {threadId})`)。どちらも `checked` でログに残す。解析は `static func parseAddedReplyID(_ data: Data) throws -> String` (`comment` が null なら `GitHubError.invalidResponse`)

- [ ] **Step 1: テストを書く**: `parsesReviewThreadCommentBodyAuthorshipAndOriginalCommit` (既存の `parsesReviewThreadsWithOutdatedAndPending` のフィクスチャに 3 つのキーを足した版)、`parsesCompareFiles`、`lastReviewedCommitIsViewersLatestReview` (自分・他人・自分の順の 3 件 → 最後の自分の oid)、`lastReviewedCommitIsNilWithoutOwnReview`、`parsesAddedReplyID`、`nullReplyCommentIsInvalidResponse`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/ReviewClientDecodingTests -only-testing:SidingTests/PendingReviewClientTests` → FAIL (未定義)
- [ ] **Step 3: 実装する** (fake への追加も含めて、テストターゲット全体がコンパイルできるように)
- [ ] **Step 4: 成功を確認**: 同じコマンド → PASS。`-only-testing:SidingTests` 全体も PASS
- [ ] **Step 5: Commit** `Fetch comment authorship, compare files and the last review commit, and add reply and resolve calls`

### Task 2: 指摘ファイルの新しいキーと、状況の判定

**Files:**
- Modify: `Siding/Models/Finding.swift`
- Modify: `Siding/Models/FindingDecision.swift`
- Create: `Siding/Models/FollowUp.swift`
- Test: `SidingTests/FindingTests.swift`、`SidingTests/FollowUpTests.swift` (新規)、`SidingTests/FindingRecordStoreTests.swift`

**Interfaces:**
- Consumes: Task 1 の `ReviewComment.isMine` / `originalCommit`
- Produces:
  - `Finding` に `var followUp: String? = nil` (`follow_up`)、`var followUpCommit: String? = nil` (`follow_up_commit`)、`var replyDraft: String? = nil` (`reply_draft`)。空白だけなら nil (`nonEmpty()` と同じ扱い)。`fix_status` と同じく既定値付き
  - `FindingDecision` に `var threadSeenAt: Date? = nil` (省略可。フェーズ 3 の JSON も読める)
  - `FollowUp.swift`:
    ```swift
    nonisolated struct FollowUp: Equatable, Sendable {
        enum State: Int, Comparable, Sendable { case replied, codeChanged, unaddressed, missing, resolved }  // この順にリストの上から並べる
        let state: State
        let hasNewReply: Bool
        let codeChanged: Bool
        static func thread(for decision: FindingDecision, in threads: [ReviewThread]) -> ReviewThread?  // commentID を含むスレッド
        static func evaluate(thread: ReviewThread?, seenAt: Date?, changedPaths: Set<String>?) -> FollowUp
    }
    ```
    主な状況の優先順位と「返信あり」「コード変更あり」の条件は「設計上の決定」のとおり。`changedPaths` が nil (compare できなかった・まだ取れていない) なら outdated だけで判定する。`State` の rawValue の順は並べ順 (`missing` は `resolved` の前)
  - `nonisolated extension ReviewThread { var latestCommentAt: Date? }` (「最後に見た時刻」に保存する値)

- [ ] **Step 1: テストを書く**: `parsesFollowUpFields` (3 つのキーあり / なし / 空白だけ)、`decodesPhase3RecordWithoutSeenAt` (フェーズ 3 の形の JSON 文字列を `FindingRecordStore.load` で読む)、`FollowUpTests` に `threadIsFoundByCommentID`、`missingThreadIsReported`、`resolvedWinsOverReply`、`replyAfterSeenIsNew`、`replyBeforeSeenIsNotNew`、`ownAndPendingRepliesAreNotNew`、`outdatedThreadIsCodeChanged`、`changedPathIsCodeChanged`、`followUpWithoutChangedPathsUsesOutdatedOnly`、`replyAndCodeChangeKeepsBothMarks`、`statesSortRepliedFirstResolvedLast`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/FindingTests -only-testing:SidingTests/FollowUpTests -only-testing:SidingTests/FindingRecordStoreTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Read follow-up fields from the findings file and judge each submitted thread`

### Task 3: `FindingList` で送信済みの指摘を追う

**Files:**
- Modify: `Siding/Stores/FindingList.swift`
- Modify: `Siding/Services/ReviewLog.swift`
- Test: `SidingTests/FindingListTests.swift`、`SidingTests/ReviewLogTests.swift`

**Interfaces:**
- Consumes: Task 1 の `PendingReviewAPI.addReply` / `setResolved`、Task 2 の `FollowUp`、`FindingDecision.threadSeenAt`
- Produces:
  - `queued` は `.queued` だけを返すように変える。`var submitted: [FindingDecision]`: `.submitted` を `followUp(for:).state` の順、同じ状況なら `decidedAt` の順
  - `private(set) var threads: [ReviewThread]`: `reconcile(threads:fetchedAt:)` で受け取ったものを保存する (reconcile の既存の動作は変えない)
  - `func setChangedPaths(_ paths: Set<String>?, since commit: String)` と、それを使う `func followUp(for decision: FindingDecision) -> FollowUp` (スレッドの最初のコメントの `originalCommit` で引く。登録がなければ `changedPaths` は nil)
  - `func latestFinding(for decision: FindingDecision) -> Finding`: 指摘ファイルに同じ id があればそれ (Claude の判定や返信の下書きが入る)、なければスナップショット
  - `func markSeen(_ id: String)`: そのスレッドの `latestCommentAt` を `threadSeenAt` に保存する (変わらなければ保存しない)
  - `func reply(_ id: String, body: String, headSHA: String) async throws -> Void`: スレッドがなければ `FindingListError.threadMissing` (「GitHub にこの指摘のスレッドが見つかりません」)。pending review がなければ `createPendingReview(commitOID: headSHA)`。`busyIDs` で二重実行を防ぐ。行動ログ `threadReplied`
  - `func setResolved(_ id: String, resolved: Bool) async throws`: スレッドがなければ `threadMissing`。行動ログ `threadResolved`
  - `func deletePendingReply(_ id: String, commentID: String) async throws`: そのスレッドの、自分の未送信のコメントのときだけ `deleteComment` (それ以外は何もしない)
  - `ReviewLogEvent` に `threadReplied(id: String, body: String)` → `"thread_replied"` (`id`、`body`)、`threadResolved(id: String, resolved: Bool)` → `"thread_resolved"` (`id`、`resolved`)

- [ ] **Step 1: テストを書く**: `queuedAndSubmittedAreSeparate`、`submittedAreSortedByFollowUp` (返信あり・解決済み・未対応の 3 件 → 返信あり、未対応、解決済みの順)、`markSeenClearsNewReply`、`changedPathsAreLookedUpByOriginalCommit`、`latestFindingPrefersFile`、`replyUsesExistingPendingReview`、`replyCreatesPendingReviewWhenNone` (fake の `createPendingReview` に head の SHA が渡る)、`replyToMissingThreadThrows` (API を 1 回も呼ばない)、`resolveCallsAPIAndLogs`、`deletePendingReplyIgnoresOthersAndSubmittedComments`、`ReviewLogTests` に `threadEventsHaveTypeAndFields`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/FindingListTests -only-testing:SidingTests/ReviewLogTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Track submitted findings against their review threads, and reply and resolve from the list`

### Task 4: `ReviewSession` の前回からの差分と更新の検知

**Files:**
- Modify: `Siding/Stores/ReviewSession.swift`
- Test: `SidingTests/ReviewSessionTests.swift`

**Interfaces:**
- Consumes: Task 1 の `ReviewDataSource.compareFiles` / `lastReviewedCommit`
- Produces:
  - `nonisolated enum DiffRange: Hashable, Sendable { case all, sinceLastReview }`
  - `private(set) var lastReviewedCommit: String?`: `load()` で取る。失敗しても読み込みは失敗にしない (ログに出して nil)。head と同じなら nil にする
  - `private(set) var range: DiffRange = .all` と `func setRange(_ range: DiffRange) async`: `.sinceLastReview` にするとき compare のファイルを取り (head が同じ間はキャッシュ)、失敗したら `.all` のままにして `rangeError: String?` に「前回レビューしたコミットとの差分を取得できませんでした: <理由>」を入れる。`load()` で `.all` に戻す
  - `var displayedFiles: [FileChange]` と `tree` を範囲に合わせる (`files` は PR 全体のまま。⌘P の候補は `displayedFiles` から作る)。`content(for:)` は範囲の base (`.sinceLastReview` なら `lastReviewedCommit`、それ以外は merge base) とファイル一覧を使う
  - `func changedPaths(since commit: String) async -> Set<String>?`: compare `commit...head` のパス (リネーム元も含む)。commit が head と同じなら空集合。失敗は nil。結果はキャッシュする
  - `private(set) var remoteHeadSHA: String?` と `func checkForUpdates() async`: detail だけ取り直して `remoteHeadSHA` に入れ、`refreshThreads()` も呼ぶ。`var hasNewCommits: Bool { remoteHeadSHA != nil && remoteHeadSHA != detail?.headSHA }`

- [ ] **Step 1: テストを書く**: `loadsLastReviewedCommit`、`lastReviewedCommitEqualToHeadIsNil`、`lastReviewedCommitFailureDoesNotFailLoad`、`sinceLastReviewShowsCompareFilesAndUsesOldBase` (`content(for:)` の base 側の取得が `lastReviewedCommit` の commit になる)、`sinceLastReviewFallsBackWhenCompareFails`、`reloadResetsRangeToAll`、`changedPathsIncludePreviousPath`、`checkForUpdatesDetectsNewHead`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/ReviewSessionTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Show the diff since the last review and notice new commits while the window is open`

### Task 5: Claude への依頼と worktree の更新

**Files:**
- Modify: `Siding/Services/ClaudeLauncher.swift`
- Modify: `Siding/Stores/ClaudePane.swift`
- Test: `SidingTests/ClaudeLauncherTests.swift`、`SidingTests/ClaudePaneTests.swift`

**Interfaces:**
- Consumes: Task 2 の `Finding` の新しいキー
- Produces:
  - `systemPrompt` の指摘ファイルの書式に 3 つのキーを足す: `"follow_up": "送信済みの指摘の対応状況を確かめたときだけ。修正済み / 未修正 / 返信で解決 / 要相談 のどれかと理由"`、`"follow_up_commit": "follow_up を書いたときの head の commit SHA"`、`"reply_draft": "頼まれたときだけ。スレッドへの返信の下書き (投稿は Siding が行う)"`
  - `static func followUpPrompt(items: [(finding: Finding, commentURL: URL)], headSHA: String) -> String`: 1 行。「次の送信済みの指摘について、レビュースレッド (URL) の返信と、指摘の後のコミットを `gh` と git で確かめて」→ 指摘ごとに `<id> (<URL>)` を `、` でつなぐ →「指摘ファイルのその指摘の follow_up に 修正済み / 未修正 / 返信で解決 / 要相談 のどれかと理由を、follow_up_commit に <headSHA> を書いて。指摘ファイルにその指摘がなければ、同じ id で path / line / title / body を戻してから書いて。GitHub には投稿しない」
  - `static func replyDraftPrompt(finding: Finding, commentURL: URL) -> String`: 1 行。指摘 `<id>` のスレッド (URL) を読んで返信の下書きを reply_draft に書くよう頼む (`GitHub には投稿しない` を含む。指摘ファイルにないときの扱いは `followUpPrompt` と同じ)
  - `ClaudePane` に `private(set) var worktreeHeadSHA: String?`: `start()` の prepare が `created` / `updated` / `upToDate` なら、そのときの `detail.headSHA`。dirty なら変えない
  - `func updateWorktree() async`: 実行中のターミナルはそのままに `prepare(ref, headSHA: detail.headSHA)` を実行し、成功なら `worktreeHeadSHA` を更新、dirty なら `notice` に既存の文言、ほかの失敗は `notice` にそのメッセージ。実行中は `isUpdatingWorktree == true`
  - `var worktreeIsBehind: Bool { state == .running && worktreeHeadSHA != nil && worktreeHeadSHA != detail.headSHA }`

- [ ] **Step 1: テストを書く**: `followUpPromptsAreSingleLine` (title に `\n` と `\u{1B}` を含む指摘で、両方の依頼文が改行も ESC も含まず、id・URL・head を含む)、`followUpPromptListsEveryItem`、`systemPromptDescribesFollowUpKeys`、`ClaudePaneTests` に `startRemembersWorktreeHead`、`updateWorktreeAdvancesWithoutRestarting` (fake のターミナルの `terminate` が呼ばれない)、`updateWorktreeDirtyKeepsOldHeadAndNotices`
- [ ] **Step 2: 失敗を確認**: `-only-testing:SidingTests/ClaudeLauncherTests -only-testing:SidingTests/ClaudePaneTests` → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Ask Claude to check follow-ups and draft replies, and advance the worktree without restarting Claude`

### Task 6: 画面

**Files:**
- Modify: `Siding/SidingApp.swift` (レビューウィンドウにも `.environment(store)`)
- Modify: `Siding/Views/Review/FindingsListView.swift` (「送信済み」の節と行)
- Modify: `Siding/Views/Review/FindingActions.swift` (`FindingSheet.reply`、Claude への依頼)
- Modify: `Siding/Views/Review/FindingSheets.swift` (`ReplySheet`)
- Modify: `Siding/Views/Review/ReviewWindow.swift`

**Interfaces:**
- Consumes: Task 3〜5 のすべて
- Produces (画面の仕様):
  - 指摘リストの節は「未決」「指摘する」(未送信だけ)「送信済み」「見送り」の順。「送信済み」の見出しの右に「Claude に対応状況を確認させる」ボタン (解決済みとスレッドなしを除いた送信済みの指摘を `followUpPrompt` で送る。Claude が動いていないか対象がなければ無効)
  - 送信済みの行: 既存の `DecidedRow` の見出しと場所に、主な状況のバッジ (返信あり: 青、コード変更あり: オレンジ、未対応: 灰、解決済み: 緑、スレッドが見つかりません: 赤) と、付随する「コード変更あり」のバッジ。Claude の判定 (`latestFinding.followUp`) があれば 1 行で出し、`followUpCommit` が head と違えば「古いコミットでの判定」を添える
  - 送信済みの行を選んだとき: `markSeen` を呼び、スレッドのコメント (投稿者、`body`、自分の未送信のものには「未送信」と「削除」ボタン) を古い順に出す。ボタンは「返信…」(`ReplySheet` を開く。初期値は `replyDraft`)、「解決済みにする」/「未解決に戻す」、「…」メニューに「Claude に返信を下書きさせる」と「ブラウザで開く」(最初のコメントの URL)。スレッドがなければボタンは出さない
  - `ReplySheet`: 本文の編集と「pending review に積む」。失敗したらシートにエラーを出して閉じない (`QueueFindingSheet` と同じ流儀)。積んだあと・削除・resolve のあとは `afterWrite` (スレッドの取り直し) を呼ぶ
  - ツールバーに「差分の範囲」のピッカー (「PR 全体」「前回のレビューから」)。`lastReviewedCommit` がなければ「前回のレビューから」を無効にし、help に理由を出す。`rangeError` はアラートで出す。範囲を変えたら選択中のファイルを描き直し、⌘P の候補を作り直す (範囲にないファイルを選んでいたら PR概要に戻す)
  - バナー (既存のクローズ済みバナーと同じ形で縦に並べる): `session.hasNewCommits` なら「PR に新しいコミットがあります」+「再読み込み」、`claude.worktreeIsBehind` なら「worktree が PR の最新の head より古いままです」+「worktree を更新」(`updateWorktree()`。実行中は無効)
  - `PullRequestStore` の一覧 (`mine` と `reviewRequested`) からこの PR の `updatedAt` を引き、変わったら `session.checkForUpdates()` → `findingList.reconcile` → 変わったファイルの取り直しを行う。読み込み後・書き込み後・更新後のどれでも、送信済みの指摘のスレッドの `originalCommit` ごとに `session.changedPaths(since:)` を求めて `findingList.setChangedPaths` に渡す

- [ ] **Step 1: ビルドする**: 上の仕様どおりに実装し、ビルドのコマンドが成功する
- [ ] **Step 2: テスト全体**: `-only-testing:SidingTests` → PASS
- [ ] **Step 3: 手で確かめる項目を利用者に渡す** (この項目は利用者が試す):
  - フェーズ 3 で送信済みにした指摘が「送信済み」に出て、状況のバッジが付く
  - 他の人が返信すると (または別アカウントで返信して) ポーリングで「返信あり」になり、行を選ぶと消える
  - 追加のコミットで行が変わると「コード変更あり」、「再読み込み」で新しい head を読める
  - 返信を積むと pending review に入り、差分ビューのスレッドに「未送信」で出る。削除で消える
  - 解決済みにする / 未解決に戻すが GitHub に反映される
  - 「前回のレビューから」で前回レビュー以降のファイルだけが出る
  - 「Claude に対応状況を確認させる」で判定が行に出る、「Claude に返信を下書きさせる」で返信シートの初期値になる
  - 「worktree を更新」で Claude を止めずに worktree が進む
- [ ] **Step 4: Commit** `Show follow-up status, replies and the diff since the last review in the review window`

### Task 7: ドキュメント

**Files:**
- Modify: `docs/superpowers/specs/2026-11-28-code-review-tool-design.md` (「指摘後の追従」に「設計上の決定」のうち設計書と違うもの: 前回のコミットを GitHub から求める、指摘ファイルの `follow_up` / `follow_up_commit` / `reply_draft`、head が進んだときはバナーで知らせる)
- Modify: `README.md`

- [ ] **Step 1: README を直す**: 「Claude セッション」の TODO に「Siding 以外で書いた自分のレビュースレッドも追従の対象にする」「差分ビューのスレッドからも返信・resolve できるようにする」を足す。TODO のうちフェーズ 4 で済んだものがあれば消す
- [ ] **Step 2: Commit** `Describe how submitted findings are followed up`

## フェーズ 4 でやらないこと

- Pending Review をしてから PR が更新された場合の対処 (README の TODO のまま)
- 差分ビュー (JS) の変更。返信と resolve は指摘リストからだけ
- Siding 以外で書いたスレッドの追従、一覧にない PR の自動更新
- 行動ログからの `my-review` の更新 (設計書で次の段階)
