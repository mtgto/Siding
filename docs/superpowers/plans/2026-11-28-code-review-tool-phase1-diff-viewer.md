# Siding コードレビューツール フェーズ 1 (差分ビューア) 実装計画

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** PR 一覧から PR をレビューウィンドウとして開き、ファイルツリー、PR概要 (本文と会話)、⌘P、差分 (前後の行の展開、ファイル全体の表示)、既存のレビュースレッドを、ブラウザを開かずに見られるようにする。

**Architecture:** PR ごとに `WindowGroup(for: PRRef.self)` のウィンドウを開く。ウィンドウごとの状態は `ReviewSession` (@Observable) が持ち、`ReviewClient` (GitHub REST / GraphQL) からデータを取る。左がファイルツリー (SwiftUI)、右が WebKit for SwiftUI の `WebView`。WebView には `DiffView/` (npm + vite + `@pierre/diffs`) のバンドルを独自スキームで配信し、PR概要の HTML と 1 ファイル分の差分を描画させる。

**Tech Stack:** Swift 6 / SwiftUI (macOS 26)、WebKit for SwiftUI (`WebPage` / `WebView`)、Swift Testing、TypeScript + vite + `@pierre/diffs` 1.7.2 (ワーカーでハイライト)

**Spec:** `docs/superpowers/specs/2026-11-28-code-review-tool-design.md` (スパイクの結果: `docs/superpowers/spikes/2026-11-28-phase0-results.md`)

## Global Constraints

- macOS 26+、Swift 6、`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`、`SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES` (使うモジュールは明示的に import する。`os` の Logger も)
- 既存の流儀に揃える: GitHub のレスポンスは `nonisolated struct ... : Decodable, Sendable`、解析は `static func parseXxx(_ data: Data) throws -> ...` に切り出してフィクスチャでテストする (`SidingTests/GitHubClientDecodingTests.swift` と同じ形)。HTTP は `GitHubAPI.session` と `GitHubAPI.request(url:token:)` を使う
- 差分の base 側は base ブランチの先端ではなく merge base (`compare` API の `merge_base_commit.sha`) の時点の内容を使う
- 差分は 1 ファイルずつ描画し、ハイライトは `@pierre/diffs/worker` のワーカーで行う (スパイクの結論。全ファイルを一度に描画しない)
- Swift → JS の JSON では、内容がないことを `null` で明示する (Swift の `JSONEncoder` は nil のキーを出力しないので、エンコードを自前で書く)。JS 側も `== null` で判定する
- WebView 内のリンクをクリックしたら、WebView では開かずに既定のブラウザで開く
- 差分ビューのビルド成果物 (`Siding/DiffViewDist/`) はコミットしない。`make diffview` で作る
- フェーズ 1 では App Sandbox は有効のままでよい (子プロセスを起動するのはフェーズ 2 から)
- UI の文言は日本語。PR 番号は `Text(verbatim:)` で桁区切りしない (既存の流儀)

## Review Focus

1. **巨大な PR**: 変更ファイルが 300 を超える PR。files API を全ページ取得し (上限 3000)、ツリーと ⌘P がもたつかないこと → Task 2 でページングのテスト、Task 4 で 3000 件のマッチングのテスト
2. **差分を出せないファイル**: バイナリ、GitHub が patch を返さない巨大ファイル、内容の取得に失敗したファイル。ウィンドウ全体を落とさず、そのファイルだけ「表示できません」と理由を出すこと → Task 5 のテスト
3. **リネーム**: base 側は `previous_filename` から取ること。ツリーには新しいパスで出し、元のパスも表示すること → Task 2、Task 3、Task 5 のテスト
4. **outdated / 解決済みのスレッド**: outdated は現在の行番号 (`line`) が null。間違った行に付けないこと → Task 6 のテスト
5. **トークン未設定・期限切れ・権限なし**: 401 / 404 のとき、レビューウィンドウに理由を表示して落ちないこと → Task 5 のテスト

---

### Task 1: 差分ビューのバンドル (JS) とビルドの仕組み

スパイクの `spike/phase0:DiffView/` を土台に、本番用に作り直す。

**Files:**
- Create: `DiffView/package.json`、`DiffView/package-lock.json`、`DiffView/vite.config.ts`、`DiffView/tsconfig.json`、`DiffView/index.html`、`DiffView/.gitignore` (`node_modules/`)
- Create: `DiffView/src/main.ts` (Swift とのやりとり)、`DiffView/src/protocol.ts` (Swift と共有するメッセージの型)、`DiffView/src/threads.ts` (スレッドの注釈の描画)、`DiffView/src/style.css`
- Modify: `.gitignore` (`Siding/DiffViewDist/`)、`Makefile` (`diffview` ターゲット。`release` の前提にする)、`README.md` (開発時は `make diffview` が必要なこと)

**Interfaces:**
- Produces (JS、`window.siding`):
  - `showOverview(html: string): void`: PR概要の HTML (Swift が組み立てた本文と会話) を表示する
  - `showFile(file: FilePayload, options: ViewOptions): void`
  - `setOptions(options: ViewOptions): void`: 展開状態をできるだけ保ったまま再描画する
  - `FilePayload = { path: string; previousPath: string | null; baseContent: string | null; headContent: string | null; threads: ThreadPayload[]; outdatedThreads: ThreadPayload[] }`
  - `ViewOptions = { diffStyle: 'unified' | 'split'; expandAll: boolean }` (`expandAll` は `@pierre/diffs` の `expandUnchanged`)
  - `ThreadPayload = { id: string; side: 'LEFT' | 'RIGHT'; line: number | null; isResolved: boolean; isOutdated: boolean; comments: { author: string | null; bodyHTML: string; createdAt: string; isPending: boolean; url: string }[] }`
- Produces (JS → Swift、`window.webkit.messageHandlers.siding.postMessage`): `{ type: 'ready' }`、`{ type: 'lineClicked', path, side: 'LEFT' | 'RIGHT', line }`、`{ type: 'openURL', url }` (WebView 内のリンク)、`{ type: 'error', message }`
- vite の出力: `Siding/DiffViewDist/index.html` と `Siding/DiffViewDist/diffview.js` (フラット。ワーカーは `?worker&inline` で埋め込む)

- [ ] **Step 1: スパイクから `DiffView/` を持ってきて、上の API に作り直す**

```bash
git checkout spike/phase0 -- DiffView/package.json DiffView/package-lock.json DiffView/tsconfig.json DiffView/src/vite-env.d.ts
```

- スレッドは `lineAnnotations` (`{ side: 'deletions' | 'additions', lineNumber, metadata: ThreadPayload }`) と `renderAnnotation` で行の下に出す。解決済みは `<details>` でたたむ。`isPending` のコメントには「未送信」のバッジを付ける。`outdatedThreads` はファイルの先頭に「outdated のスレッド (N)」としてまとめて出す (現在の行番号がないため。設計書の「元の行に付けたまま」は、GitHub の Files タブと同じく現在の差分の行には付けないと解釈した)
- リンクのクリックは `document` の `click` を捕まえて `openURL` を送り、`preventDefault` する
- `@pierre/diffs` の言語を絞れるなら Ruby / TypeScript / TSX / JavaScript / JSON / YAML / HCL / CSS / SCSS / Markdown / Swift / Shell に絞ってバンドルを小さくする。絞れなければそのままでよい

- [ ] **Step 2: 型チェックとビルドが通ることを確認する**

Run: `make diffview`
Expected: `cd DiffView && npm ci && npx tsc -p . && npm run build` が成功し、`Siding/DiffViewDist/diffview.js` ができる

- [ ] **Step 3: Commit**

```bash
git add DiffView .gitignore Makefile README.md
git commit -m "Add the diff view bundle built with @pierre/diffs"
```

### Task 2: PR のデータを取得する `ReviewClient`

**Files:**
- Create: `Siding/Models/ReviewModels.swift`
- Create: `Siding/Services/ReviewClient.swift`
- Test: `SidingTests/ReviewClientDecodingTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct PRRef: Hashable, Codable, Sendable { let owner: String; let name: String; let number: Int; var repository: String { "\(owner)/\(name)" } }`。`init?(pullRequest: PullRequest)` (`repository` を `/` で分ける)
  - `nonisolated struct PRDetail: Sendable { title, bodyHTML: String, authorLogin: String?, htmlURL: URL, baseRef: String, headRef: String, baseSHA: String, headSHA: String, isDraft: Bool }`
  - `nonisolated enum FileChangeStatus: String, Sendable { case added, removed, modified, renamed, copied, changed, unchanged }`
  - `nonisolated struct FileChange: Identifiable, Hashable, Sendable { var id: String { path }; let path: String; let previousPath: String?; let status: FileChangeStatus; let additions: Int; let deletions: Int; let hasPatch: Bool }`
  - `nonisolated struct ConversationItem: Identifiable, Sendable { let id: String; let authorLogin: String?; let bodyHTML: String; let createdAt: Date; let url: URL; let kind: Kind }`、`enum Kind { case comment, review(state: String) }`
  - `nonisolated struct ReviewThread: Identifiable, Sendable { id, path: String, line: Int?, originalLine: Int?, diffSide: DiffSide, isResolved: Bool, isOutdated: Bool, comments: [ReviewComment] }`、`enum DiffSide: String { case left = "LEFT", right = "RIGHT" }`、`struct ReviewComment { id, authorLogin: String?, bodyHTML: String, createdAt: Date, url: URL, isPending: Bool }`
  - `nonisolated struct ReviewClient: Sendable { let token: String }` に次の async throws メソッド:
    - `detail(_ ref: PRRef) -> PRDetail`: `GET /repos/{o}/{r}/pulls/{n}`、`Accept: application/vnd.github.full+json` (`body_html` を得る)
    - `mergeBase(_ ref: PRRef, base: String, head: String) -> String`: `GET /repos/{o}/{r}/compare/{base}...{head}` の `merge_base_commit.sha`
    - `files(_ ref: PRRef) -> [FileChange]`: `GET /repos/{o}/{r}/pulls/{n}/files?per_page=100&page=N` を、返った件数が 100 未満になるまで (最大 30 ページ)
    - `conversation(_ ref: PRRef) -> [ConversationItem]`: `GET /repos/{o}/{r}/issues/{n}/comments` と `GET /repos/{o}/{r}/pulls/{n}/reviews` (本文が空のレビューは除く) を full+json で取り、`createdAt` の昇順に並べる
    - `reviewThreads(_ ref: PRRef) -> [ReviewThread]`: GraphQL `repository.pullRequest.reviewThreads(first: 100, after:)` を `pageInfo.hasNextPage` が false になるまで。各スレッドの `comments(first: 100)` の `state == "PENDING"` を `isPending` にする
    - `content(_ ref: PRRef, path: String, commit: String) -> FileContent`: `GET /repos/{o}/{r}/contents/{path}?ref={commit}`、`Accept: application/vnd.github.raw+json`
  - `nonisolated enum FileContent: Sendable, Equatable { case text(String), binary, notFound, tooLarge }`。UTF-8 として読めなければ `.binary`、404 は `.notFound`、403 で `too_large` を含む / 1MB 超は `.tooLarge`
  - 各メソッドの解析は `static func parseDetail(_:)`、`parseFiles(_:)`、`parseIssueComments(_:)`、`parseReviews(_:)`、`parseReviewThreads(_:) -> (threads: [ReviewThread], endCursor: String?)` に切り出す
  - 401 は既存の `GitHubError.unauthorized`、それ以外の 2xx 以外は `GitHubError.http(status:)` を投げる

- [ ] **Step 1: 解析のテストを書く**

```swift
@Test func parsesRenamedFileWithPreviousPath() throws {
    let files = try ReviewClient.parseFiles(Data(#"[{"filename":"b/new.rb","previous_filename":"a/old.rb","status":"renamed","additions":1,"deletions":0,"patch":"@@"}, {"filename":"img.png","status":"added","additions":0,"deletions":0}]"#.utf8))
    #expect(files[0] == FileChange(path: "b/new.rb", previousPath: "a/old.rb", status: .renamed, additions: 1, deletions: 0, hasPatch: true))
    #expect(files[1].hasPatch == false)
}
@Test func parsesUnknownFileStatusAsChanged() // status: "something_new" → .changed
@Test func parsesDetailWithHTMLBody()          // body_html, base.ref/sha, head.ref/sha, draft
@Test func parsesMergeBase()                   // {"merge_base_commit":{"sha":"abc"}} → "abc"
@Test func conversationIsSortedByCreatedAtAndSkipsEmptyReviews()
@Test func parsesReviewThreadsWithOutdatedAndPending() throws {
    // line: null + isOutdated: true のスレッド、state: "PENDING" のコメント、pageInfo.endCursor
    #expect(result.threads[0].line == nil)
    #expect(result.threads[0].isOutdated)
    #expect(result.threads[1].comments[0].isPending)
    #expect(result.endCursor == "Y3Vyc29y")
}
@Test func prRefFromPullRequestSplitsRepository() // "o/r" → owner "o", name "r"。"/" がなければ nil
```

- [ ] **Step 2: テストが失敗することを確認する**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/ReviewClientDecodingTests`
Expected: FAIL (`ReviewClient` が未定義)

- [ ] **Step 3: モデルと `ReviewClient` を実装する**

GraphQL のクエリは `GitHubClient` と同じく `GraphQLRequest` 相当で POST する。`GitHubClient.swift` の `GraphQLRequest` は private なので、共有できる場所 (`GitHubAPI.swift`) に移すか、`ReviewClient.swift` に同じものを置く (どちらでもよい)。

- [ ] **Step 4: テストが通ることを確認する**

Run: Step 2 と同じ
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Siding/Models/ReviewModels.swift Siding/Services/ReviewClient.swift SidingTests/ReviewClientDecodingTests.swift
git commit -m "Add ReviewClient to fetch PR details, files, conversation and review threads"
```

### Task 3: ファイルツリー

**Files:**
- Create: `Siding/Models/FileTree.swift`
- Test: `SidingTests/FileTreeTests.swift`

**Interfaces:**
- Consumes: Task 2 の `FileChange`
- Produces:
  - `nonisolated struct FileTreeNode: Identifiable, Hashable, Sendable { let id: String; let name: String; let change: FileChange?; let children: [FileTreeNode]? }` (`id` はディレクトリならそのパス + `/`、ファイルならパス。`children` が nil ならファイル。`OutlineGroup` / `List(children:)` にそのまま渡せる形)
  - `static func FileTreeNode.build(_ changes: [FileChange]) -> [FileTreeNode]`: ディレクトリを先、同じ階層は名前の昇順。子が 1 つだけのディレクトリは `app/models` のようにつなげる (VSCode の compact folders と同じ)

- [ ] **Step 1: テストを書く**

```swift
@Test func buildsDirectoriesFirstSortedByName()   // ["b.rb", "a/x.rb", "c/y.rb"] → [a/, c/, b.rb]
@Test func compactsSingleChildDirectories()       // ["app/models/user.rb", "app/models/post.rb"] → 先頭ノードの name == "app/models"
@Test func doesNotCompactDirectoryWithFileAndDirectory() // ["app/a.rb", "app/models/b.rb"] → "app" の下に "models" と "a.rb"
@Test func renamedFileAppearsAtNewPath()          // previousPath ではなく path の位置に出る
@Test func buildsThreeThousandFilesQuickly()      // 3000 件で 0.1 秒以内 (ContinuousClock で計測)
```

- [ ] **Step 2: テストが失敗することを確認する**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/FileTreeTests`
Expected: FAIL (`FileTreeNode` が未定義)

- [ ] **Step 3: `FileTreeNode.build` を実装する**

- [ ] **Step 4: テストが通ることを確認する**

Run: Step 2 と同じ
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Siding/Models/FileTree.swift SidingTests/FileTreeTests.swift
git commit -m "Build a compact file tree from changed files"
```

### Task 4: ⌘P のあいまい検索

**Files:**
- Create: `Siding/Models/FuzzyMatcher.swift`
- Test: `SidingTests/FuzzyMatcherTests.swift`

**Interfaces:**
- Produces:
  - `nonisolated struct FuzzyMatch: Sendable, Equatable { let candidate: String; let score: Int; let matchedIndices: [Int] }` (`matchedIndices` は表示で太字にする文字の位置。`String` の Character 単位)
  - `nonisolated enum FuzzyMatcher { static func match(_ query: String, in candidates: [String], limit: Int = 50) -> [FuzzyMatch] }`
  - 規則: クエリの文字が順に部分列として現れれば一致 (大文字小文字を区別しない)。スコアはファイル名部分 (最後の `/` の後) での一致、連続した一致、単語の先頭 (`/`、`_`、`-`、`.` の直後と小文字→大文字の境目) での一致を高くする。空のクエリは全件を元の順で返す。スコアが同じなら短いパスを先にする

- [ ] **Step 1: テストを書く**

```swift
@Test func matchesSubsequenceCaseInsensitively()  // "usr" は "app/models/User.rb" に一致、"xyz" は一致しない
@Test func prefersFileNameMatchOverDirectory()     // "user" で "app/models/user.rb" が "user/settings/index.ts" より上
@Test func prefersConsecutiveAndWordStartMatches() // "uc" で "users_controller.rb" が "ultimate_catalog.rb" より上
@Test func emptyQueryReturnsCandidatesInOrder()
@Test func returnsMatchedIndicesForHighlighting()  // "ur" と "user.rb" → [0, 3]
@Test func matchesThreeThousandCandidatesQuickly() // 3000 件で 0.05 秒以内
```

- [ ] **Step 2: テストが失敗することを確認する**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/FuzzyMatcherTests`
Expected: FAIL (`FuzzyMatcher` が未定義)

- [ ] **Step 3: `FuzzyMatcher.match` を実装する**

- [ ] **Step 4: テストが通ることを確認する**

Run: Step 2 と同じ
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Siding/Models/FuzzyMatcher.swift SidingTests/FuzzyMatcherTests.swift
git commit -m "Add a fuzzy matcher for quick open"
```

### Task 5: レビューウィンドウの状態 `ReviewSession`

**Files:**
- Create: `Siding/Stores/ReviewSession.swift`
- Create: `Siding/Models/DiffPayload.swift`
- Test: `SidingTests/ReviewSessionTests.swift`、`SidingTests/DiffPayloadTests.swift`

**Interfaces:**
- Consumes: Task 2 の `ReviewClient` の各メソッドと型、Task 3 の `FileTreeNode.build`
- Produces:
  - `protocol ReviewDataSource: Sendable` に Task 2 の `ReviewClient` と同じシグネチャの 6 メソッド。`extension ReviewClient: ReviewDataSource`。テストではこれの fake を使う (GitHub への通信の代わり。呼ばれた回数も数えて、キャッシュのテストに使う)
  - `enum ReviewItem: Hashable { case overview, file(String) }` (`file` の値はパス)
  - `@Observable final class ReviewSession`:
    - `init(ref: PRRef, dataSource: any ReviewDataSource)`
    - `private(set) var state: LoadState` (`enum LoadState { case loading, loaded, failed(String) }`)
    - `private(set) var detail: PRDetail?`、`files: [FileChange]`、`tree: [FileTreeNode]`、`conversation: [ConversationItem]`、`threads: [ReviewThread]`
    - `var selection: ReviewItem = .overview`
    - `func load() async`: detail → mergeBase と files と conversation と threads を並行に取得
    - `func content(for path: String) async -> FileDisplay`: `enum FileDisplay { case diff(FilePayload), unavailable(String) }`。base は `previousPath ?? path` を merge base で、head は `path` を head SHA で取る (added は base なし、removed は head なし)。`(commit, path)` をキーにメモリにキャッシュする (ウィンドウを閉じるまで。コミット SHA は変わらないので無効化は不要)
  - `nonisolated struct FilePayload: Encodable, Equatable` (Task 1 の JS の `FilePayload` と同じ形)。`encode(to:)` を自前で書き、nil を `null` として出力する
  - `ThreadPayload.from(_ thread: ReviewThread) -> ThreadPayload`。`threads` (現在の行に付ける) と `outdatedThreads` の振り分けは `line == nil || isOutdated` なら outdated

- [ ] **Step 1: テストを書く**

```swift
// DiffPayloadTests
@Test func encodesMissingBaseContentAsNull() throws {
    let json = String(decoding: try JSONEncoder().encode(FilePayload(path: "a.rb", previousPath: nil, baseContent: nil, headContent: "x", threads: [], outdatedThreads: [])), as: UTF8.self)
    #expect(json.contains(#""baseContent":null"#))
    #expect(json.contains(#""previousPath":null"#))
}
@Test func outdatedOrLinelessThreadsGoToOutdatedThreads()

// ReviewSessionTests (fake の ReviewDataSource を使う)
@Test func loadsDetailFilesConversationAndThreads()
@Test func usesMergeBaseNotBaseBranchHeadForBaseContent() // fake が受け取った commit を確認
@Test func usesPreviousPathForRenamedFileBase()
@Test func addedFileHasNoBaseAndRemovedFileHasNoHead()
@Test func cachesContentPerCommitAndPath()                 // 同じファイルを 2 回開いても content は 2 回 (base + head) しか呼ばれない
@Test func binaryOrTooLargeFileIsUnavailableWithReason()   // .binary → unavailable("バイナリファイル")、.tooLarge → unavailable("ファイルが大きすぎます")
@Test func contentFailureOnlyAffectsThatFile()             // content が throw しても state は .loaded のまま、FileDisplay は unavailable
@Test func unauthorizedLoadFailsWithMessage()              // detail が GitHubError.unauthorized → state == .failed (トークンを確認するよう促す文言)
@Test func notFoundLoadFailsWithMessage()                  // GitHubError.http(status: 404) → .failed (PR が見つからないか権限がない)
```

- [ ] **Step 2: テストが失敗することを確認する**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/ReviewSessionTests -only-testing:SidingTests/DiffPayloadTests`
Expected: FAIL (`ReviewSession` が未定義)

- [ ] **Step 3: `ReviewDataSource`、`FilePayload`、`ReviewSession` を実装する**

- [ ] **Step 4: テストが通ることを確認する**

Run: Step 2 と同じ
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add Siding/Stores/ReviewSession.swift Siding/Models/DiffPayload.swift SidingTests/ReviewSessionTests.swift SidingTests/DiffPayloadTests.swift
git commit -m "Add ReviewSession to load a PR and its file contents"
```

### Task 6: レビューウィンドウの UI

**Files:**
- Create: `Siding/Views/Review/ReviewWindow.swift` (ウィンドウ全体。左にツリー、右に WebView、ツールバー)
- Create: `Siding/Views/Review/FileTreeView.swift`
- Create: `Siding/Views/Review/QuickOpenView.swift` (⌘P のシート)
- Create: `Siding/Views/Review/DiffWebView.swift` (`WebPage`、独自スキーム `siding-diff://app/<ファイル名>` での配信、`WKScriptMessageHandler`、Swift → JS の呼び出し)
- Create: `Siding/Views/Review/OverviewHTML.swift` (PR概要の HTML を組み立てる)
- Modify: `Siding/SidingApp.swift` (`WindowGroup("レビュー", for: PRRef.self)`)
- Modify: `Siding/Views/PullRequestListView.swift` (行ごとの `.contextMenu` を `List` の `.contextMenu(forSelectionType: PullRequest.ID.self, menu:primaryAction:)` に移し、primaryAction (ダブルクリックと Enter) と「レビューを開く」メニューで `openWindow(value: PRRef)` する。既存の「アーカイブ」「URLをコピー」はメニューに残す)
- Test: `SidingTests/OverviewHTMLTests.swift`

**Interfaces:**
- Consumes: Task 1 の `window.siding` の API とメッセージ、Task 2 の `PRRef`、Task 3 の `FileTreeNode`、Task 4 の `FuzzyMatcher.match`、Task 5 の `ReviewSession`、`ReviewItem`、`FileDisplay`
- Produces:
  - `enum OverviewHTML { static func render(detail: PRDetail, conversation: [ConversationItem]) -> String }`: タイトル、作者、`base ← head`、本文 HTML、会話 (作者、日時、本文 HTML、レビューなら状態) を並べた HTML 断片。タイトルや作者などテキストとして入れる値は HTML エスケープする (本文と会話の HTML は GitHub がサニタイズ済みの `body_html` なのでそのまま入れる)

- [ ] **Step 1: `OverviewHTML` のテストを書く**

```swift
@Test func escapesTitleAndAuthor()          // タイトル "<script>" → "&lt;script&gt;"
@Test func includesBodyHTMLAsIs()            // "<p>hi</p>" がそのまま入る
@Test func listsConversationInGivenOrderWithReviewState() // review(state: "CHANGES_REQUESTED") の表示
```

- [ ] **Step 2: テストが失敗することを確認する**

Run: `xcodebuild test -project Siding.xcodeproj -scheme Siding -destination 'platform=macOS' -only-testing:SidingTests/OverviewHTMLTests`
Expected: FAIL (`OverviewHTML` が未定義)

- [ ] **Step 3: `OverviewHTML.render` を実装する**

- [ ] **Step 4: テストが通ることを確認する**

Run: Step 2 と同じ
Expected: PASS

- [ ] **Step 5: ウィンドウ、ツリー、⌘P、WebView を実装する**

- ウィンドウを開いたら `session.load()`。`.loading` は ProgressView、`.failed` は `ContentUnavailableView` に理由と「再読み込み」
- 選択が `.overview` なら `showOverview(OverviewHTML.render(...))`、`.file(path)` なら `session.content(for:)` の結果で `showFile` か「表示できません: 理由」
- ツールバー: unified / split の切り替え、「ファイル全体」トグル (`expandAll`)、再読み込み、「ブラウザで開く」(`detail.htmlURL`)。表示オプションは `@AppStorage` で覚える
- ⌘P: `QuickOpenView` をシートで出す。候補は「PR概要」と全ファイルのパス。上下キーで選び Enter で開く。`matchedIndices` の文字を太字にする
- ツリーの各ファイルに状態 (追加 / 変更 / 削除 / リネーム) のマークと `+N −M` を出す。リネームは元のパスを `help` に出す
- WebView からの `openURL` は `NSWorkspace.shared.open`。WebView 自体の遷移 (リンク以外) も `siding-diff` スキーム以外は許可しない
- 同じ PR のウィンドウが開いていれば前面に出る (`WindowGroup(for:)` の既定の挙動) ことを確認する

- [ ] **Step 6: アプリを起動して手で確認する**

Run: `make diffview && xcodebuild -quiet -project Siding.xcodeproj -scheme Siding -configuration Debug -derivedDataPath build/DerivedData build`
Expected: `BUILD SUCCEEDED` 相当 (エラーなし)。続けて、利用者が次を確認する

- 一覧で PR をダブルクリック / Enter / 右クリックの「レビューを開く」でウィンドウが開く。j/k の移動と既読処理は今までどおり
- 最初に PR概要 (本文と会話) が出る。リンクを押すとブラウザで開く
- ファイルツリーの選択、⌘P でのファイル切り替え
- 差分の展開、「ファイル全体」、unified / split
- 既存のスレッドが行の下に出る。解決済みはたたまれ、outdated はファイルの先頭にまとまる。自分の pending review のコメントに「未送信」が付く
- 公開リポジトリの大きい PR (例: https://github.com/excalidraw/excalidraw/pull/12605) でも固まらない

- [ ] **Step 7: Commit**

```bash
git add Siding/Views/Review Siding/SidingApp.swift Siding/Views/PullRequestListView.swift SidingTests/OverviewHTMLTests.swift
git commit -m "Add the review window with file tree, quick open and diff view"
```

## フェーズ 1 でやらないこと

- Claude セッション、worktree、リポジトリの置き場所の設定 (フェーズ 2)
- 指摘リスト、差分上のマーカー、pending review への投稿 (フェーズ 3)。行のクリック (`lineClicked`) は受け取ってログに出すだけ
- 前回レビュー以降の差分、送信済みの指摘の追従 (フェーズ 4)
- CI の状態表示 (設計書で MVP 対象外)
- ファイル内容のディスクキャッシュ (メモリのキャッシュだけ。ディスクに置くなら上限と削除の仕組みが要るので、必要になってから)
