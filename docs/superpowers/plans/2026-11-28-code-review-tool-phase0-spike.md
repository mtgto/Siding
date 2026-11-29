# Siding コードレビューツール フェーズ 0 (スパイク) 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 案 A (SwiftUI + SwiftTerm + WKWebView) で設計書の中核が成り立つかを使い捨ての試作で確かめ、続行するか案 B (Tauri v2) に切り替えるかを利用者が判断できる材料を出す。

**Architecture:** 既存の Siding に `#if DEBUG` 限定の「Spike」ウィンドウを 2 つ追加する。(1) SwiftTerm のターミナルで、ローカルの `claude` と、コンテナ越し (`container exec -it`、仕事では `kubectl exec -it`) の `claude` を動かす。(2) WebKit for SwiftUI の `WebView` に npm の差分ライブラリをバンドルし、GitHub API から取った PR の差分と全文を表示する。新規プロジェクトにせず既存の Siding に作るのは、日本語入力と Finder からの起動を確かめるのに本物の .app が要ることと、既存の PAT と `GitHubClient` を使えるため。スパイクのコードは本実装に持ち込まない前提で、テストは書かない。

**Tech Stack:** Swift 6 / SwiftUI (macOS 26)、SwiftTerm (SPM)、WebKit for SwiftUI (`WebView` / `WebPage`。JS との連携ができなければ `WKWebView`)、npm + vite (差分ビューのバンドル用)、apple/container (Kubernetes の代わり)、差分ライブラリは Task 3 で選ぶ

**Spec:** `docs/superpowers/specs/2026-11-28-code-review-tool-design.md`

## 全体のフェーズ分割

設計書はほぼ独立した 5 つのまとまりからなる (フェーズ 5 はフェーズ 3 の後に利用者の要望で追加した)。それぞれ単独で動くものを作れるように、フェーズごとに計画を分ける。フェーズ 1 以降の詳細な計画は、その前のフェーズが終わってから書く。

| フェーズ | 内容 | 終わったときにできること |
|---|---|---|
| **0. スパイク (この計画)** | SwiftTerm + `kubectl exec` で Claude を動かす / WKWebView で差分を表示する | 案 A を続けるか B に切り替えるかを判断できる |
| 1. 差分ビューア | レビューウィンドウ、ファイルツリー、PR概要 (本文と通常コメント)、⌘P、差分表示 (前後の行の展開、ファイル全体の表示)、既存のレビュースレッドの表示 | Claude なしで、ブラウザを開かずに PR を読める |
| 2. Claude セッション | リポジトリの置き場所の設定、PR ごとの worktree、ターミナル埋め込み、`--session-id` / `--resume`、追加指示、初回の自動 `my-review` | PR ごとの Claude セッションをアプリの中で使える |
| 3. 指摘リストと pending review | `findings.json` の読み込みと検証、決定状態の管理、差分上のマーカー、修正案を試させる、pending review に積む / 送信する、行動ログ | 指摘を決めて GitHub に出すところまでアプリで完結する |
| 4. 指摘後の追従 | 送信済みの指摘とスレッドの対応づけ、状況の表示、前回レビュー以降の差分、対応状況の確認、resolve と返信 | 再レビューもアプリで完結する |
| 5. 総評 | Claude が「この PR をマージしてよいか」の判定 (マージしてよい / 直してから / 要相談)、理由の要約、マージ前に確かめること、見たコミットを指摘ファイルに書き、アプリが表示する (head が進んだら古い総評と分かるように) | 指摘の一覧だけでなく、PR 全体としてマージしてよいかをひと目で判断できる |

フェーズ 1 と 2 は互いに依存しないので、順番は入れ替えてもよい。差分ビューアが先にあると普段のレビューですぐ使い始められるので、1 → 2 の順をすすめる。

## Global Constraints

- macOS 26+、Swift 6、`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` (既存の設定のまま)
- `claude` / `kubectl` / `git` を子プロセスで起動するため `ENABLE_APP_SANDBOX` を `NO` にする (自分専用、Developer ID で配布)
- スパイクのコードは `#if DEBUG` で囲み、Release ビルドに入れない。メニューの「Spike」から開く
- スパイクは使い捨て。設計の判断に効く結果だけを残し、コードの品質はこだわらない
- スパイクは `code-review-tool` から切った `spike/phase0` ブランチで作る。コミットは `spike:` で始める。`code-review-tool` に持ち帰るのは結果ファイル (`docs/superpowers/spikes/`) だけ

## Review Focus

スパイクの目的は、次のリスクに当たるかどうかを確かめること。各リスクは Task 1〜3 の確認項目になっている。

1. **日本語入力 (IME)**: Claude への依頼は日本語で書く。SwiftTerm で変換中の文字が表示されない、確定が二重になる、といった問題が出たら致命的
2. **GUI アプリの PATH と認証**: Finder から起動したアプリはシェルの PATH を引き継がないので、`claude` / `kubectl` が見つからない。EKS の認証 (`aws eks get-token` などの exec プラグイン) で必要な環境変数も引き継がない。ログインシェルから取得してもうまくいかなければ、設定で PATH などを書けるようにする (自分専用アプリなのでそれでよい)
3. **リモートのプロセス越しの TUI**: ウィンドウのリサイズがコンテナ / Pod 側の端末に伝わるか。Esc、Ctrl+C、Shift+Enter (改行) が Claude に届くか。描画の遅延は許容範囲か
4. **Swift ↔ JS の連携**: 大きな差分 (数千行、数十ファイル) を WebView に渡したときの速さ。JS 側のクリック (行の選択) を Swift で受け取れるか
5. **差分外の行の展開**: base と head の全文を渡して、前後の行を展開できるか

---

### Task 1: SwiftTerm でローカルの `claude` を動かす

**Files:**
- Modify: `Siding.xcodeproj/project.xcproj` (SwiftTerm の SPM 依存を追加、`ENABLE_APP_SANDBOX` を `NO`)
- Create: `Siding/Spike/TerminalSpikeView.swift`
- Create: `Siding/Spike/LoginShellEnvironment.swift`
- Modify: `Siding/SidingApp.swift` (`#if DEBUG` で Spike ウィンドウとメニューを追加)

**Interfaces:**
- Produces: `enum LoginShellEnvironment { static func load() async throws -> [String: String] }`。`/bin/zsh -lic 'env -0'` を実行してログインシェルの環境変数を取得する。Task 2 で使い、フェーズ 2 にもそのまま持ち込む候補
- Produces: `struct TerminalSpikeView: NSViewRepresentable`。`LocalProcessTerminalView` を包み、`executable: String`、`args: [String]`、`environment: [String: String]`、`currentDirectory: String?` を受け取って起動する

- [ ] **Step 1: SwiftTerm を追加し、App Sandbox を無効にしてビルドが通ることを確認する**

Run: `xcodebuild -project Siding.xcodeproj -scheme Siding -configuration Debug build`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 2: `LoginShellEnvironment.load()` と `TerminalSpikeView` を実装し、Spike ウィンドウでローカルのリポジトリをカレントディレクトリにして `claude` を起動する**

`claude` の場所は、`load()` で得た `PATH` から探す。

- [ ] **Step 3: Finder から起動したアプリで、次の項目を手で確認して結果を記録する**

確認結果は Task 4 の報告に使う。記録先は `docs/superpowers/spikes/2026-11-28-phase0-results.md` (新規作成)。

- [ ] `claude` が起動し、色と罫線が崩れずに表示される
- [ ] 日本語入力: 変換中の文字が表示される。確定した文字が 1 回だけ入力される。候補ウィンドウがカーソル位置に出る
- [ ] Esc、Ctrl+C、Shift+Enter (改行)、上下キー (履歴)、Tab が効く
- [ ] ウィンドウをリサイズすると Claude の表示が追従する
- [ ] スクロールバック、テキストの選択とコピー、ペースト
- [ ] `claude --session-id <UUID>` で起動して終了し、`claude --resume <UUID>` で同じ会話に戻れる
- [ ] `--append-system-prompt "<テスト用の指示>"` を付けた対話セッションで、その指示が効いている
- [ ] Swift から端末に文字列を送り込み (`send(txt:)`)、Claude への依頼として送信できる (指摘リストの「修正案を試させる」ボタンで使う)

- [ ] **Step 4: Commit**

```bash
git add Siding.xcodeproj Siding/Spike Siding/SidingApp.swift docs/superpowers/spikes
git commit -m "spike: run claude in an embedded SwiftTerm terminal"
```

### Task 2: コンテナ越しに `claude` を動かす (Pod の代わり)

今は Kubernetes を用意できないので、apple/container のコンテナで Pod の代わりをする。確かめるのは「リモートのプロセス越しに Claude の TUI が動くか」と「永続ボリューム上で `--resume` が効くか」。`kubectl exec` 固有の挙動と EKS の認証は、仕事でこのビルドの起動コマンドを差し替えて確かめる (Step 3)。

**Files:**
- Create: `spike/container/Containerfile` (Node と Claude Code を入れたイメージ。`spike/phase0` ブランチだけに置く)
- Modify: `Siding/Spike/TerminalSpikeView.swift` (起動コマンドを自由入力の欄にする)
- Modify: `docs/superpowers/spikes/2026-11-28-phase0-results.md`

**Interfaces:**
- Consumes: Task 1 の `LoginShellEnvironment.load()`、`TerminalSpikeView`

- [ ] **Step 1: コンテナを用意する**

`~/.claude` 相当を名前付きボリュームに置き、作業用のリポジトリ (適当な git リポジトリ) をマウントして常駐させる。コンテナの中ではブラウザでログインできないので、`claude setup-token` で発行したトークンを `CLAUDE_CODE_OAUTH_TOKEN` で渡す (トークンの発行と受け渡しは利用者が行い、リポジトリには書かない)。

Run: `container exec -it <name> claude --version`
Expected: Claude Code のバージョンが表示される

- [ ] **Step 2: Spike ウィンドウの起動コマンド欄に次を入れて起動し、Task 1 Step 3 と同じ確認項目を記録する。加えて次の項目も記録する**

```
container exec -it <name> sh -lc 'cd <path> && exec claude'
```

- [ ] リサイズがコンテナ側の端末に伝わる
- [ ] 入力から表示までの遅延の体感
- [ ] コンテナを作り直しても `claude --resume <UUID>` で同じ会話に戻れる
- [ ] `container exec <name> cat <ファイル>` (TTY なし) の所要時間を 10 回計測する (参考値。本番の判断は Step 3 の `kubectl` で計測する)
- [ ] コンテナを止めたとき、ターミナル側のプロセスがどう終わるか (終了コード、表示)

- [ ] **Step 3: 仕事の環境で確かめる項目を結果ファイルに残す**

起動コマンドを `kubectl --context <ctx> -n <ns> exec -it <pod> -c <container> -- sh -lc 'cd <path> && exec claude'` に差し替えて確かめる。

- Finder から起動したアプリで EKS の認証が通る (AWS SSO のセッション切れのときの表示も)
- リサイズが Pod 側に伝わる
- `kubectl exec ... cat` の所要時間 (10 回)

この項目は仕事で利用者が試す。結果が出るまでは、フェーズ 2 の計画で未確定として扱う。

- [ ] **Step 4: Commit**

```bash
git add spike Siding/Spike docs/superpowers/spikes
git commit -m "spike: run claude in a container via exec"
```

### Task 3: WebView で PR の差分を表示する

**Files:**
- Create: `DiffView/` (npm プロジェクト。`package.json`、`vite.config.ts`、`src/main.ts`、`index.html`)
- Create: `Siding/Spike/DiffSpikeView.swift`
- Modify: `Siding.xcodeproj/project.xcproj` (`DiffView/dist` をアプリのリソースに含める)
- Modify: `docs/superpowers/spikes/2026-11-28-phase0-results.md`

**Interfaces:**
- Consumes: 既存の `GitHubClient` (PAT で GitHub API を呼ぶ)
- Produces (JS 側。フェーズ 1 に持ち込む想定の形):
  - `window.siding.render(payload)`: `payload = { files: [{ path, previousPath?, status, patch, baseContent?, headContent? }] }`
  - `window.webkit.messageHandlers.siding.postMessage({ type: "lineClicked", path, side: "LEFT" | "RIGHT", line })`

- [ ] **Step 1: 差分ライブラリを選ぶ**

候補: `@pierre/diffs`、diff2html + Shiki、Monaco diff editor。次の条件で比べ、選んだ理由を結果ファイルに書く。

- 必須: base と head の全文を渡して前後の行を展開できる、ファイル全体を表示できる、Ruby / TypeScript / TSX / HCL のシンタックスハイライト、unified と split の切り替え、行に注釈 (既存のスレッド、指摘のマーカー) を差し込める
- できれば: 行のクリックイベント、数千行でも速い

- [ ] **Step 2: `DiffView/` を vite でビルドし、`dist/` をアプリのバンドルに含める**

Run: `cd DiffView && npm ci && npm run build`
Expected: `DiffView/dist/index.html` ができる

- [ ] **Step 3: `DiffSpikeView` を実装する**

Spike ウィンドウで `owner/repo#番号` を入力すると、次の順に処理する。

1. GitHub API の `GET /repos/{owner}/{repo}/pulls/{n}/files` で変更ファイルの一覧を取る
2. 各ファイルの base と head の全文を `GET /repos/{owner}/{repo}/contents/{path}?ref={sha}` で取る
3. `window.siding.render` に渡して表示する
4. 行のクリックを Swift で受け取り、ログに出す

- [ ] **Step 4: 公開リポジトリの PR で次を確認して記録する**

このセッションは業務外なので、仕事の monorepo は使わない。次の条件を満たす公開リポジトリの PR を選び、結果ファイルに PR の URL を書く: Ruby (例: rails/rails)、TSX (React を使う TypeScript のリポジトリ)、HCL (Terraform のモジュールやプロバイダ) を含むもの、変更が数十ファイル・数千行ある大きい PR を 1 つ以上。

- [ ] 表示までの時間 (大きい PR で)
- [ ] 差分外の行を展開できる。ファイル全体を表示できる
- [ ] 各言語のハイライト
- [ ] 行のクリックが Swift に届く。WebKit for SwiftUI の `WebView` / `WebPage` で実現できたか、`WKWebView` に戻す必要があったか
- [ ] ライト / ダークモードの追従
- [ ] 全文の取得で消費した GitHub API の rate limit (ファイル数 × 2 回。キャッシュの必要性の判断材料)

- [ ] **Step 5: Commit**

```bash
git add DiffView Siding/Spike Siding.xcodeproj docs/superpowers/spikes
git commit -m "spike: render a PR diff in WKWebView"
```

`DiffView/node_modules` と `DiffView/dist` は `.gitignore` に入れる。

### Task 4: 結果をまとめて判断を仰ぐ

**Files:**
- Modify: `docs/superpowers/spikes/2026-11-28-phase0-results.md`

- [ ] **Step 1: 結果ファイルの冒頭に結論を書く**

次の 3 つのどれかと、その根拠 (Review Focus の 5 項目それぞれの結果) を書く。

- 案 A で続行
- 案 A で続行するが、一部を差し替える (例: ターミナルだけ xterm.js を WKWebView で動かす)
- 案 B (Tauri v2) で仕切り直す

- [ ] **Step 2: Commit**

```bash
git add docs/superpowers/spikes
git commit -m "spike: summarize phase 0 results"
```

- [ ] **Step 3: 利用者に結論を報告し、フェーズ 1 の計画を書く前に判断をもらう**
