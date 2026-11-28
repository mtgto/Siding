# フェーズ 0 スパイク結果

計画: `docs/superpowers/plans/2026-11-28-code-review-tool-phase0-spike.md`

## 結論

**案 A (SwiftUI + SwiftTerm + WebKit for SwiftUI の WebView) で続行する。**

Review Focus の 5 項目の結果:

1. **日本語入力**: 変換・確定は問題なし。macSKK の Ctrl+J (かな入力への切り替え) だけターミナルが先に受け取ってしまう。Karabiner-Elements で回避でき、アプリ側でも直せる見込み (Task 1 参照)
2. **PATH と認証**: Finder から起動しても、ログインシェルから取得した PATH で `claude` が見つかった。EKS の認証は仕事の環境で確認する (未確認)
3. **リモート越しの TUI**: `container exec -it` 越しでも、表示、キー操作、リサイズ、resume が問題なく動いた。`kubectl exec -it` は仕事の環境で確認する (未確認)
4. **Swift ↔ JS の連携**: 4.5MB の JSON の受け渡しは約 30ms。JS → Swift の通知 (行のクリック) も届いた。WebKit for SwiftUI の `WebPage` で、独自スキームによるバンドルの配信と `WKScriptMessageHandler` の両方ができ、`WKWebView` に戻す必要はなかった
5. **差分外の行の展開**: `@pierre/diffs` に base と head の全文を渡せば、展開もハイライトもそのまま動いた。ただし全文をハイライトするので、大きいファイルではワーカーが必須 (Task 3 参照)

フェーズ 1 以降で対応すること:

- `@pierre/diffs` のハイライトはワーカー (`@pierre/diffs/worker`) で行う。全ファイルを一度に描画せず、ファイルツリーで選んだ 1 ファイルずつ描画する
- ターミナルのプロセス終了 (接続が切れた場合を含む) を検知して、再接続ボタンを出す
- 仕事の環境で `kubectl exec` と EKS の認証を確認する。結果次第でフェーズ 2 の設計を見直す

## Task 1: SwiftTerm でローカルの `claude` を動かす

SwiftTerm v1.99.4 の `LocalProcessTerminalView` で、`/bin/sh -c "exec <command>"` を起動した。環境変数は `zsh -lic` で取得したログインシェルのものを渡した。アプリは Finder から起動して確かめた。

| 確認項目 | 結果 |
|---|---|
| `claude` が起動し、色や罫線が崩れない | OK |
| 日本語入力 (macSKK) | 変換と確定は問題なし。ただし macSKK でかな入力に切り替える Ctrl+J をターミナルが先に受け取り、改行になってしまう (下記) |
| Esc / Ctrl+C / Shift+Enter / 上下キー / Tab | OK |
| リサイズ、スクロール、コピー、ペースト | OK |
| `--session-id` で起動し、`--resume` で同じ会話に戻る | OK |
| `--append-system-prompt` が対話セッションで効く | OK |
| Swift から `send(txt:)` で送った文字列が Claude への依頼として届く | OK |
| Finder から起動したときの PATH (ログインシェルから取得) | OK (`claude` が見つかった) |

### Ctrl+J の問題

- 利用者の回避策: Karabiner-Elements で Ctrl+J を「かな」キーに割り当てればよいので、致命的ではない
- アプリ側で直すなら: SwiftTerm の `keyDown` は `public` で `open` ではないので、サブクラスで上書きできない。`NSEvent.addLocalMonitorForEvents(matching: .keyDown)` でターミナルが first responder のときの Ctrl+J を先に拾い、`inputContext?.handleEvent(event)` で IME に渡す。IME が処理したらそのイベントを捨てる。これで直る見込み (未検証)。フェーズ 2 で対応するか判断する

### 新しい `project.xcproj` 形式での SPM 依存の書き方

Xcode が書き込んだ形式。手で書くときの参考に残す。

```json
"packages": [
  {
    "kind": "remote",
    "repository": "https://github.com/migueldeicaza/SwiftTerm",
    "version": { "up-to-next-major-version": "1.99.4" },
  },
],
```

ターゲット側:

```json
"package-product-members": [
  { "package": "SwiftTerm", "product-name": "SwiftTerm", "build-phase": { "build-phase": "frameworks" } },
],
```

## Task 2: コンテナ越しに `claude` を動かす (Pod の代わり)

apple/container 1.4.1 で `spike/container/Containerfile` のコンテナを常駐させた。`~/.claude` (`CLAUDE_CONFIG_DIR`) は名前付きボリュームに置き、トークンは `CLAUDE_CODE_OAUTH_TOKEN` で渡した。Siding からは `container exec -it siding-spike sh -lc 'cd /work && exec claude'` で起動した。

| 確認項目 | 結果 |
|---|---|
| Task 1 と同じ項目 (表示、日本語入力、キー操作、resume、文字列の送り込み) | OK |
| リサイズがコンテナ側に伝わる、入力の遅延 | OK |
| コンテナを作り直しても `--resume` で同じ会話に戻れる | OK |
| `container exec ... cat` (TTY なし) の所要時間 | 0.1〜0.2 秒。EKS とは条件が違うので参考値 |
| コンテナを止めたときのターミナル側の表示 | プロセスは exit code 137 で終了し、`processTerminated` で検知できた。ターミナルには最後の画面が残り、キー入力には反応しなくなる。本番では終了を検知したら「切断されました」と表示して再接続ボタンを出す |

### 仕事の環境で確かめること (未確認)

起動コマンドを `kubectl --context <ctx> -n <ns> exec -it <pod> -c <container> -- sh -lc 'cd <path> && exec claude'` に差し替えて確かめる。結果が出るまで、フェーズ 2 の計画では未確定として扱う。

- Finder から起動したアプリで EKS の認証が通る (AWS SSO のセッションが切れているときの表示も)
- リサイズが Pod 側に伝わる
- `kubectl exec ... cat` の所要時間 (10 回)

## Task 3: WebView で PR の差分を表示する

### 差分ライブラリの選定

`@pierre/diffs` 1.7.2 を選んだ。Shiki ベースのハイライト、base と head の全文からの差分生成と前後の行の展開、unified と split の切り替え、行のクリックイベント、行への注釈 (`lineAnnotations` / `renderAnnotation`)、ワーカーによるハイライト、仮想スクロール (`VirtualizedFileDiff`) がそろっていて、設計書の必須条件をすべて満たす。diff2html と Monaco は比較のための試作はしていない。

構成:

- `DiffView/` (npm + vite) でまとめ、`Siding/Spike/DiffViewDist/` に出力した。アプリのリソースはフラットにコピーされるので、`inlineDynamicImports` で JS を 1 ファイルにした (ワーカー込みで 22MB。本実装では言語を絞って小さくする)
- WebKit for SwiftUI の `WebPage` で、`URLSchemeHandler` を使って `siding-diff://app/index.html` として配信した
- base の内容は base ブランチの先端ではなく merge base (`compare` API の `merge_base_commit`) の時点のものを使う。GitHub の PR の差分と揃えるため
- Swift の `JSONEncoder` は `nil` のキーを出力しないので、JS 側では `undefined` も「内容なし」として扱う必要がある (これで一度落ちた)

### 計測 (公開リポジトリの PR)

| PR | ファイル数 / 全文の行数 | GitHub API | 取得時間 | JSON | 全ファイルを一度に描画 (ワーカーなし) |
|---|---|---|---|---|---|
| https://github.com/rails/rails/pull/60019 | 28 / 約 2.3 万行 | 59 回 | 約 2.0 秒 | 2.0MB | 約 4.7 秒 |
| https://github.com/excalidraw/excalidraw/pull/12605 | 35 / 約 7.5 万行 | 64 回 | 約 2.5 秒 | 4.5MB | 約 22 秒 (固まる) |
| https://github.com/terraform-aws-modules/terraform-aws-eks/pull/3741 | 37 / 約 5100 行 | 77 回 | 約 2.0 秒 | 0.8MB | 約 1.1 秒 |

1 ファイルずつ描画した場合 (excalidraw):

| ファイル | ワーカーなし | ワーカーあり |
|---|---|---|
| `Actions.tsx` | 約 1.1 秒 | (未計測) |
| `App.tsx` (10490 行) | 約 11 秒 (その間固まる) | 0.05 秒で色なしのテキストを表示し、約 10 秒かけてハイライトが付く。その間もスクロールやファイルの切り替えができる |

- Swift → JS の受け渡し: 4.5MB の JSON でも約 30ms。遅いのはすべて JS 側のハイライト
- GitHub API の呼び出し回数はファイル数 × 2 + 数回。全文は commit SHA をキーにキャッシュすれば、開き直したときにはかからない

### 見た目と操作の確認

| 確認項目 | 結果 |
|---|---|
| ハイライト (Ruby / TSX / HCL) | OK |
| 差分外の行の展開 | OK |
| 行のクリックが Swift に届く | OK (`lineClicked` に path / side / line が入る) |
| unified と split の切り替え | OK。ただし切り替えると展開した部分がたたまれる (利用者の判断: 些事。本実装では展開した状態を覚えておけば直せる) |
| ダークモード | OK (`themeType: 'system'` で追従) |
| スクロール | OK |

### 開発環境のメモ

Claude Code の sandbox の中では `xcodebuild` が `/var/folders/.../T/` などに書き込めず、ビルドできない。`/sandbox exclude xcodebuild` も効かなかった。ビルドは利用者が `!` で実行している。
