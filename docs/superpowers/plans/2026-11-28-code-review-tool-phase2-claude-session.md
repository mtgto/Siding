# Siding コードレビューツール フェーズ 2 (Claude セッション) 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** レビューウィンドウの下部に、その PR 専用の Claude Code セッション (ターミナル) を出す。リポジトリが Mac にあっても Pod にあっても、PR ごとの git worktree の中で `claude` が動き、開き直すと同じ会話に戻れる。

**Architecture:** リポジトリごとの「置き場所」(`WorkspaceConfig`) を設定に保存する。コマンドの実行は `Executor` が「ローカルでそのまま」か「前置きコマンド (`kubectl exec ...` など) を付けて」かを決め、`CommandRunner` (`Process`) が実行する。`WorktreeManager` が PR の head を fetch して worktree を用意し、`ClaudeLauncher` がセッション ID と起動コマンドを組み立てる。ターミナルは SwiftTerm の `LocalProcessTerminalView` で、ローカルの `claude` か前置きコマンド越しの `claude` を起動する。

**Tech Stack:** Swift 6 / SwiftUI (macOS 26)、SwiftTerm (SPM、v1.99.4 以上)、Swift Testing

**Spec:** `docs/superpowers/specs/2026-11-28-code-review-tool-design.md` (スパイクの結果: `docs/superpowers/spikes/2026-11-28-phase0-results.md`)

## Global Constraints

- SwiftTerm は 1.99.x を使う。1.99.x はすでに v2 の API (`getTerminal()` の廃止、`LocalProcess` の `directDelivery`) なので、廃止された API (`getTerminal()`、`LocalProcessTerminalView` のサブクラスでの `dataReceived(slice:)` の上書き) は使わない。2.0.0 が出たら依存を `2.0.0` 以上に上げる
- `ENABLE_APP_SANDBOX` を `NO` にする (`claude` / `git` / `kubectl` を子プロセスで起動するため)
- 子プロセスにはログインシェルから取得した環境変数を渡す (Finder から起動すると PATH を引き継がないため。スパイクの `LoginShellEnvironment` を本実装に持ってくる)
- シェルに渡す値はすべて `ShellQuote.quote` (シングルクォート) を通す。パス、ブランチ名、プロンプトに `'` や空白が入っても壊れないこと
- Siding の作業ファイル (worktree、指摘ファイル) はリポジトリの外に置く: `<作業ディレクトリ>/<owner>/<name>/pr-<番号>/worktree`。リポジトリの `.gitignore` や `.git/info/exclude` は書き換えない
- 利用者の作業中のチェックアウトは触らない (`checkout` しない。`git worktree add` と、worktree の中での `checkout --detach` だけを使う)
- Claude への追加指示で「GitHub へのコメント投稿は自分でしない」ことを必ず伝える
- 既存の流儀 (nonisolated な値型、`static func parse...` に切り出してテスト、UI の文言は日本語) に揃える
- `kubectl exec` と EKS の認証は未確認。家では「カスタムの前置きコマンド」に `container exec -i <コンテナ名>` を入れて確認する

## Review Focus

1. **パスやプロンプトに `'`・空白・日本語が入る**: クォートが壊れてコマンドが別物にならないこと → Task 3 のテスト
2. **worktree がすでにある / 途中で消された / PR の head が進んだ**: 2 回目以降に「すでに存在する」で失敗しないこと。head が進んだら移動できること → Task 4 のテスト
3. **Pod が作り直された・接続が切れた**: ターミナルのプロセスが終了したら「切断されました」と出し、再接続できること → Task 6 (手動確認)
4. **置き場所が未設定のリポジトリ**: Claude のペインは出さず、差分の閲覧はこれまでどおりできること → Task 6
5. **`claude --resume` のセッションが見つからない** (別のマシンで開いた、`~/.claude` を消したなど): 1 度目は `--session-id`、2 度目以降は `--resume` だが、記録はあるのにセッションがない場合に新しいセッションで起動し直せること → Task 5 のテストと Task 6

---

### Task 1: SwiftTerm、App Sandbox の無効化、ログインシェルの環境変数

**Files:**
- Modify: `Siding.xcodeproj/project.xcproj` (`packages` に SwiftTerm、Siding ターゲットの `package-product-members` に SwiftTerm、`ENABLE_APP_SANDBOX` を `NO`)
- Create: `Siding/Services/LoginShellEnvironment.swift`
- Test: `SidingTests/LoginShellEnvironmentTests.swift`

**Interfaces:**
- Produces: `nonisolated enum LoginShellEnvironment { static func load() async throws -> [String: String]; static func parse(_ output: String) -> [String: String]? }`。`load()` は `$SHELL -lic "printf '%s' <目印>; env -0"` を実行して `parse` に渡す。目印より前の出力 (シェルの起動メッセージ) は捨てる。目印がなければ nil。結果はアプリ全体で 1 回だけ取得してキャッシュする (`static let shared: Task<[String: String], Error>`)

project.xcproj の書き方 (スパイクで Xcode が書いた形式):

```json
"packages": [
  { "kind": "remote", "repository": "https://github.com/migueldeicaza/SwiftTerm", "version": { "up-to-next-major-version": "1.99.4" } },
],
```

```json
"package-product-members": [
  { "package": "SwiftTerm", "product-name": "SwiftTerm", "build-phase": { "build-phase": "frameworks" } },
],
```

- [ ] **Step 1: テストを書く**: `parsesEnvAfterMarker` (目印の前のゴミを捨て、`A=1\0PATH=/bin:/usr/bin\0` を辞書にする)、`valueMayContainEquals` (`X=a=b` → `"a=b"`)、`returnsNilWithoutMarker`
- [ ] **Step 2: 失敗を確認**: `xcodebuild test -quiet ... -only-testing:SidingTests/LoginShellEnvironmentTests` → FAIL
- [ ] **Step 3: 実装し、project.xcproj を変更する**
- [ ] **Step 4: 成功を確認**: 同じコマンド → PASS。`Package.resolved` が `Siding.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/` にできること
- [ ] **Step 5: Commit** `Add SwiftTerm, disable App Sandbox and load the login shell environment`

### Task 2: リポジトリの置き場所の設定

**Files:**
- Create: `Siding/Models/WorkspaceConfig.swift`
- Create: `Siding/Services/WorkspaceConfigStore.swift`
- Create: `Siding/Views/WorkspaceSettingsView.swift` (設定ウィンドウのタブ)
- Modify: `Siding/Views/SettingsView.swift` (タブを追加)
- Test: `SidingTests/WorkspaceConfigTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct WorkspaceConfig: Codable, Hashable, Sendable { var repository: String; var location: Location; var repositoryPath: String; var workRoot: String; var setupCommand: String? }`。`repository` は `owner/name`。`repositoryPath` はチェックアウトのパス (ローカルなら Mac のパス、Pod なら Pod 内のパス)。`workRoot` は Siding の作業ディレクトリ (同じく実行される側のパス)
  - `enum Location: Codable, Hashable, Sendable { case local; case kubernetes(context: String, namespace: String, pod: String, container: String?); case custom(prefix: String) }` (`custom` は `container exec -i siding-spike` のような前置きコマンド。家での確認用)
  - `func prDirectory(_ ref: PRRef) -> String` = `<workRoot>/<owner>/<name>/pr-<number>`、`worktreePath(_:)` = `prDirectory + "/worktree"`、`findingsPath(_:)` = `prDirectory + "/findings.json"`
  - `@Observable final class WorkspaceConfigStore { static let shared; private(set) var configs: [String: WorkspaceConfig]; func config(for repository: String) -> WorkspaceConfig?; func save(_:); func remove(repository:) }`。保存先は UserDefaults の `WorkspaceConfigs` (JSON)。`init(defaults: UserDefaults)` でテスト用の suite を渡せる
- 設定 UI: リポジトリの一覧と追加・編集・削除。種類 (ローカル / Kubernetes / カスタム) を選ぶと、それぞれの欄が出る。`workRoot` の既定値はローカルなら `~/Library/Application Support/Siding/worktrees` を展開したパス、それ以外は空 (必須)

- [ ] **Step 1: テストを書く**: `pathsAreUnderWorkRootOutsideRepository`、`roundTripsAllLocationKindsThroughStore` (一時的な UserDefaults suite に保存して読み直す)、`removesConfig`
- [ ] **Step 2: 失敗を確認** → FAIL
- [ ] **Step 3: 実装する** (UI を含む)
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Add per-repository workspace settings`

### Task 3: コマンドの組み立てと実行

**Files:**
- Create: `Siding/Services/ShellQuote.swift`
- Create: `Siding/Services/Executor.swift`
- Test: `SidingTests/ExecutorTests.swift`

**Interfaces:**
- Consumes: Task 1 の `LoginShellEnvironment`、Task 2 の `WorkspaceConfig.Location`
- Produces:
  - `nonisolated enum ShellQuote { static func quote(_ s: String) -> String }` (`'` を `'\''` にしてシングルクォートで囲む)
  - `nonisolated struct Executor: Sendable { let location: WorkspaceConfig.Location }`
    - `func argv(script: String, interactive: Bool) -> [String]`: シェルスクリプトを実行する argv。ローカルは `["/bin/sh", "-lc", script]`。Kubernetes は `["kubectl", "--context", c, "-n", ns, "exec", interactive ? "-it" : "-i", pod, ("-c", container)?, "--", "sh", "-lc", script]`。カスタムは前置きを空白で分けたもの (前置きは利用者が書いた信頼できる値) + `["sh", "-lc", script]`。カスタムで対話のときは、前置きに `-i` があれば `-it` に置き換えはせず、そのまま使う (利用者が `-it` を書く)
  - `nonisolated protocol CommandRunner: Sendable { func run(_ argv: [String]) async throws -> CommandResult }`、`struct CommandResult: Sendable, Equatable { let status: Int32; let stdout: String; let stderr: String }`
  - `nonisolated struct ProcessRunner: CommandRunner`: `Process` で実行する。`argv[0]` が絶対パスでなければログインシェルの PATH から探す。環境変数はログインシェルのもの
  - `nonisolated enum ExecutorError: Error { case failed(argv: [String], result: CommandResult) }`

- [ ] **Step 1: テストを書く**: `quotesSingleQuotesAndSpaces` (`it's a "test"` が `sh -c "printf %s <quoted>"` で元に戻ることを `ProcessRunner` で実行して確かめる)、`localArgvUsesLoginShell`、`kubernetesArgvWithAndWithoutContainer` (interactive の `-it` / `-i` も)、`customPrefixIsSplitOnSpaces`、`processRunnerCapturesStatusAndOutput` (`/bin/sh -lc 'echo out; echo err >&2; exit 3'`)
- [ ] **Step 2: 失敗を確認** → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Add Executor to run commands locally or through a pod prefix`

### Task 4: PR ごとの worktree

**Files:**
- Create: `Siding/Services/WorktreeManager.swift`
- Test: `SidingTests/WorktreeManagerTests.swift`

**Interfaces:**
- Consumes: Task 2 の `WorkspaceConfig`、Task 3 の `Executor`、`CommandRunner`、`ShellQuote`
- Produces:
  - `nonisolated struct WorktreeManager: Sendable { init(config: WorkspaceConfig, runner: any CommandRunner) }`
  - `func prepare(_ ref: PRRef, headSHA: String) async throws -> PrepareResult` (`enum PrepareResult: Equatable { case created, updated, upToDate }`)。1 つのスクリプトで次を行う:
    1. `git -C <repo> fetch origin pull/<n>/head` (head が進んでいても取れるように毎回)
    2. worktree がなければ `mkdir -p <prDir> && git -C <repo> worktree add --detach <worktree> <headSHA>`、続けて `setupCommand` があれば worktree の中で実行
    3. あれば `git -C <worktree> rev-parse HEAD` が `headSHA` と同じなら何もしない。違えば `git -C <worktree> status --porcelain` が空のときだけ `checkout --detach <headSHA>`。空でなければ `WorktreeError.dirty` (Claude が修正案を試した途中など。消さない)
    4. 結果の判定のため、スクリプトは最後に `created` / `updated` / `up-to-date` のどれかを 1 行出力する
  - `func remove(_ ref: PRRef) async throws`: `git -C <repo> worktree remove --force <worktree>` のあと `<prDir>` を消す (指摘ファイルも消える。呼び出し側で確認する)
  - `enum WorktreeError: Error, Equatable { case dirty, failed(String) }`
- スクリプトの組み立ては `static func prepareScript(config:ref:headSHA:) -> String` に切り出し、テストでは fake の `CommandRunner` が受け取った argv と、出力に応じた戻り値を確かめる。加えて、ローカルの一時ディレクトリに実際の git リポジトリを作って `ProcessRunner` で 1 回通す統合テストを書く

- [ ] **Step 1: テストを書く**: `prepareFetchesPullHeadAndCreatesWorktree` (fake が `created` を返す → `.created`、スクリプトに `pull/12/head` と `worktree add --detach` と quote 済みのパス)、`prepareRunsSetupCommandOnlyWhenCreating`、`prepareReportsUpToDateAndUpdated`、`dirtyWorktreeIsNotCheckedOut` (fake が `dirty` を出力 → `WorktreeError.dirty`)、`createsAndUpdatesRealWorktree` (一時ディレクトリに `git init` したリポジトリと、`refs/pull/1/head` を持つ bare の origin を作り、`prepare` を 2 回呼ぶ → `.created` → `.upToDate`)
- [ ] **Step 2: 失敗を確認** → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Add WorktreeManager to prepare a worktree per PR`

### Task 5: Claude の起動コマンドとセッションの記録

**Files:**
- Create: `Siding/Services/ClaudeLauncher.swift`
- Create: `Siding/Services/ClaudeSessionStore.swift`
- Test: `SidingTests/ClaudeLauncherTests.swift`

**Interfaces:**
- Consumes: Task 2 の `WorkspaceConfig`、Task 3 の `Executor`、`ShellQuote`
- Produces:
  - `nonisolated struct ClaudeSessionRecord: Codable, Equatable, Sendable { let sessionID: UUID; var hasStarted: Bool }`
  - `@Observable final class ClaudeSessionStore { static let shared; init(defaults:); func record(for ref: PRRef) -> ClaudeSessionRecord; func markStarted(_ ref: PRRef); func reset(_ ref: PRRef) }`。記録がなければ新しい UUID で作って保存する。`reset` は新しい UUID にする (resume できなかったとき用)。保存先は UserDefaults の `ClaudeSessions` (キーは `owner/name#number`)
  - `nonisolated enum ClaudeLauncher`:
    - `static func systemPrompt(ref: PRRef, detail: PRDetail, config: WorkspaceConfig) -> String`: PR の URL・タイトル・base/head、指摘ファイルのパス (`config.findingsPath(ref)`) と書式 (フェーズ 3 で読む。設計書の「指摘 1 件が持つ情報」のキーを JSON で列挙)、「GitHub へのコメント投稿 (`gh pr comment`、`gh api` での review 作成など) は自分でしない。投稿はアプリが行う」、「既存のコメントとスレッドを `gh` で確認し、議論済みの内容は重ねて指摘しない」
    - `static let initialReviewPrompt = "/my-review <PR の URL>"` 相当: `static func initialPrompt(detail: PRDetail) -> String` = `"\(detail.htmlURL) をレビューして。指摘は追加の指示どおり指摘ファイルにも書き出して"` (スキルの起動は Claude の判断に任せる。`my-review` の description がレビュー依頼で発火する)
    - `static func command(record: ClaudeSessionRecord, systemPrompt: String, initialPrompt: String?) -> String`: `exec claude` に、`hasStarted` なら `--resume <id>`、そうでなければ `--session-id <id>`、`--append-system-prompt <quoted>`、初回だけ `initialPrompt` (quote 済み) を付けたスクリプト
    - `static func terminalArgv(config: WorkspaceConfig, ref: PRRef, script: String) -> [String]`: `Executor(location:).argv(script: "cd <quoted worktree> && " + script, interactive: true)`

- [ ] **Step 1: テストを書く**: `firstLaunchUsesSessionIDAndInitialPrompt`、`laterLaunchResumesWithoutInitialPrompt`、`systemPromptContainsFindingsPathAndNoPostRule`、`promptWithQuotesStaysOneArgument` (`ProcessRunner` で `sh -c` に通して argv の数を確かめる。`claude` の代わりに `printf '%s\n'` を使う)、`storeCreatesRecordOnceAndMarksStarted`、`resetGivesNewSessionID`
- [ ] **Step 2: 失敗を確認** → FAIL
- [ ] **Step 3: 実装する**
- [ ] **Step 4: 成功を確認** → PASS
- [ ] **Step 5: Commit** `Add ClaudeLauncher and per-PR session records`

### Task 6: レビューウィンドウのターミナル

**Files:**
- Create: `Siding/Views/Review/ClaudeTerminalView.swift` (`NSViewRepresentable`。スパイクの `TerminalSpikeView` を土台に、終了の検知と文字列の送り込みを持つ)
- Create: `Siding/Stores/ClaudePane.swift` (`@Observable`。worktree の準備 → 起動 → 実行中 / 切断 / エラーの状態を持つ)
- Modify: `Siding/Views/Review/ReviewWindow.swift` (差分ビューの下にターミナルを `VSplitView` で置く。ツールバーにペインの表示切り替え)

**Interfaces:**
- Consumes: Task 1〜5 のすべて
- Produces:
  - `@Observable final class ClaudePane { enum State: Equatable { case notConfigured, preparing, running, exited(Int32?), failed(String) }; init(ref:, detail:, config: WorkspaceConfig?); func start() async; func reconnect() async; func send(_ text: String) }`
  - `start()`: `config` がなければ `.notConfigured`。`WorktreeManager.prepare` → 結果が `.dirty` なら worktree はそのままにして起動する (メッセージは出す) → `ClaudeLauncher.command` で起動 → 起動したら `markStarted`
  - ターミナルのプロセスが終了したら `.exited(code)`。表示は「切断されました (終了コード N)」と「再接続」ボタン。`--resume` で起動して 5 秒以内に 0 以外で終了したら、セッションが見つからなかったとみなして「新しいセッションで開始」ボタンも出す (`ClaudeSessionStore.reset` してから `start`)
- ウィンドウを閉じたらターミナルのプロセスを終了する
- `.notConfigured` のときはペインを出さず、ツールバーに「Claude の設定」ボタン (設定ウィンドウを開く) を出す

- [ ] **Step 1: 実装する**
- [ ] **Step 2: ビルドする**: `xcodebuild -quiet -project Siding.xcodeproj -scheme Siding -configuration Debug -derivedDataPath build/DerivedData build` → エラーなし
- [ ] **Step 3: 全テスト**: `xcodebuild test -quiet ...` → PASS
- [ ] **Step 4: 利用者が手で確認する** (ローカルのリポジトリと、カスタムの前置きに `container exec -it siding-spike` を設定したコンテナの両方で)
  - 初めて開くと worktree ができ (`<workRoot>/<owner>/<name>/pr-<n>/worktree`)、`claude` が起動してレビューを始める
  - ウィンドウを閉じて開き直すと、同じ会話に戻る
  - 利用者の作業中のチェックアウトのブランチが変わっていない
  - コンテナを止めると「切断されました」と出て、再接続できる
  - 置き場所が未設定のリポジトリでは、ペインが出ず差分はこれまでどおり見られる
- [ ] **Step 5: Commit** `Show a Claude Code terminal per PR in the review window`

## フェーズ 2 でやらないこと

- 指摘ファイルの読み込みと指摘リスト、「修正案を試させる」ボタン (フェーズ 3)
- PR がマージ / クローズされたときの worktree の削除の提案 (README の TODO に入れる。手動の削除は `WorktreeManager.remove` を作るが UI はフェーズ 3 で指摘ファイルの扱いと一緒に決める)
- macSKK の Ctrl+J の対策 (Karabiner で回避できる。README の TODO に入れる)
