# Siding

自分専用の GitHub PR レビュー用 macOS アプリ (macOS 26+)。

- 自分の PR / 自分にレビュー依頼された PR を更新日時の降順で一覧表示
- レビューした PR も Approve するまで「あなた宛て」に残し、自分の番である理由 (返信 / 修正あり / コメントあり) か「相手待ち」を出す。相手待ちは下に並べる
- 未読は GitHub Notifications API で判定 (github.com 上の既読と同期)
- PR はアプリ内 WebView (WebKit for SwiftUI) で表示
- 一覧に出ない PR (クローズ済み、監視していないリポジトリ) も、ファイルメニューの「URL から PR を開く…」(⇧⌘O) で URL か `owner/name#番号` を貼ればレビューウィンドウで開ける
- ファイルメニューの「最近開いた PR」から、最近開いた 10 件の PR を開き直せる

## セットアップ

1. classic PAT を `repo` と `notifications` スコープで作成する (fine-grained PAT は Notifications API 非対応)
2. アプリの設定 (⌘,) で PAT を保存する (Keychain に保存される)
3. 初回は WebView 内で github.com にログインする (Cookie は保持される)

## 開発

レビューウィンドウの差分ビューは `DiffView/` (pnpm + [Vite+](https://viteplus.dev/) + `@pierre/diffs`) で作り、`Siding/DiffViewDist/` に出力してアプリのリソースに含める。出力はコミットしないので、アプリをビルドする前に一度作っておく (Node.js 24 と pnpm が必要)。`make diffview` はフォーマット・lint・型チェック (`vp check`)、テスト (`vp test`)、ビルド (`vp build`) を順に実行する。差分ビューの表示だけを確かめるときは、`DiffView/` で `pnpm dev` を実行する (ブラウザで `/dev.html` が開く)。見本 (`src/dev-fixtures.ts`) か FilePayload の JSON ファイルを描き、アプリへ送るメッセージを右下に出す。

```sh
make diffview
```

## Claude Code セッション

設定 (⌘,) の「Claude」タブでリポジトリ (`owner/name`) ごとにチェックアウトの置き場所を設定すると、レビューウィンドウの下部にその PR 専用の Claude Code のターミナルが出る。

- 置き場所はローカル / Kubernetes (`kubectl exec`) / コンテナ (Docker・Podman・[apple/container](https://github.com/apple/container) の `exec`) から選ぶ
- 同じリポジトリに複数の置き場所 (ローカルと Pod など) を設定できる。その場合は PR を開くたびにどれで起動するかを選ぶ (前回使ったものが既定のボタンになる)。セッションは置き場所ごとに別々に記録する
- PR ごとの git worktree を `<作業ディレクトリ>/<owner>/<name>/pr-<番号>/worktree` に作る (リポジトリの外。作業中のチェックアウトは触らない)。ローカルの置き場所なら、ツールバーの「その他」メニューの「VS Code で開く」で worktree を VS Code で開ける (`code` コマンド。設定の「一般」でパスを変えられる)
- 初めて開くと `claude --session-id` でレビューを依頼し、2 回目以降は `--resume` で同じ会話に戻る
- ツールバーの「その他」メニューの「レビューを最初からやり直す…」で、worktree・指摘ファイル・決定した指摘の記録・総評・セッションの記録を消し、新しいセッションでレビューを依頼し直す。モデルも前のセッションから引き継がない。GitHub に積んだ・送信したコメントはそのまま
- 設定の「レビュー」タブにレビューの観点を書く。Claude のシステムプロンプトに入るので、「Issue があれば要件を満たすか確かめる」「CI が通れば十分な PR もある」のような使い分けもここに書く。既定は my-review スキルの観点、PR 本文と差分が合っているか、動作確認が足りているか、Issue の要件を満たすか。変更は次に Claude を起動 (再接続) したときから効く
- 送信済みの指摘は、スレッドの状況 (返信あり / コード変更あり / 未対応 / 解決済み) を指摘リストに出す。リストから返信 (pending review に積む) と resolve ができる。差分ビューのスレッドからも返信と resolve ができる (Siding が送っていないスレッドも)。「前回のレビューから」の差分は、GitHub 上の自分の最後のレビューから求める
- 指摘リストの一番上の総評のカードに、PR 全体としてマージしてよいか (マージしてよい / 要修正 / 要相談) と理由、マージ前に確かめることを出す。「修正を確認して総評を更新」で、送信済みの指摘が直ったかの判定と総評を指摘ファイルに書かせる (自動では頼まない)。「Claude に返信を下書きさせる」で、返信の下書きを書かせる。下書きができると行に「返信の下書きあり」が出て、指摘リストでも差分ビューでも「下書きで返信…」から返信シートの初期テキストになる。どちらも GitHub には投稿しない
- PR に新しいコミットが入ったらバナーで知らせ、「worktree を更新」で Claude を止めずに worktree を進められる
- メインウィンドウのサイドバーの「レビュー中」に、worktree が残っている PR をオープンとマージ・クローズ済みに分けて出す。右クリックから worktree を削除できる (レビューウィンドウを開いている PR は除く)
- 子プロセス (`claude`、`git`、`kubectl`) にはログインシェルの環境変数を渡す。このため App Sandbox は無効にしている

## 対象の Org / リポジトリ

UserDefaults で絞り込める。両方とも未設定なら全リポジトリが対象で、設定した場合はどちらかに一致するものが対象になる。

```sh
defaults write net.mtgto.Siding WatchedOwners -array my-org another-org
defaults write net.mtgto.Siding WatchedRepos -array owner/repo
defaults delete net.mtgto.Siding WatchedOwners
```

設定の変更は次のポーリング (約1分以内) で反映される。

## 未読通知の取得期間

未読判定に使う通知は直近30日分 (最大500件) だけを取得する。期間は変更できる。

```sh
defaults write net.mtgto.Siding NotificationsSinceDays -int 14
```

## TODO

- 通知の取得件数を減らす: 未読の通知が多いと、通知に変化があるたびに最大10ページ (10リクエスト) を取り直している。`participating=true` を付ければ、自分が直接関わっている通知 (author / review_requested / mention / comment など) だけに絞れる。ただし、チーム宛てのレビュー依頼の通知が含まれるかは未確認。rate limit の消費が1時間に1000を超えるようなら対応する。

- レビュー中の一覧から worktree を消すとき、Kubernetes やコンテナの置き場所では、ウィンドウを閉じて止めた準備 (fetch や `git worktree add`) が中でまだ動いていることがある。`kubectl exec` などを終了しても中のプロセスは止まらないため。ローカルでは子プロセスがパイプを閉じるまで待つので重ならない

### レビューウィンドウ

- PR概要を右サイドバーや別ウィンドウにも表示できるようにする
- 1 つのスレッドの中のコメントが 100 件を超えると、それ以降が表示されない (スレッドの中のコメントはページングしていない)
- リネーム元のパスがツールチップでしか見えない
- Shiki の言語を絞って、差分ビューのバンドル (約 14MB) を小さくしたい

- ファイルビューアを左右に 2 つ並べて、別のファイル (または PR概要と差分) を同時に見られるようにする (GitHub にない機能)。第一案は差分ビューの WebView を 2 枚 `HSplitView` で並べ、それぞれが選択中のファイルを持つ。⌘P やファイルツリーで選んだファイルはフォーカスのある側に開く。表示切り替えの「左右」(変更前と変更後) と紛らわしくならない名前にする。WebView ごとにバンドル (約 14MB) を読むので、先にバンドルを小さくする

### Claude セッション

- ローカル以外の置き場所では、指摘ファイルを 3 秒ごとに `kubectl exec` (などの前置きコマンド) の `cat` で読んでいて、そのたびにプロセスを起動して API サーバーへ exec の接続を張っている。これを減らしたい。案の 1 つは、exec を 1 本張りっぱなしにして、コンテナの中のスクリプトがファイルの変化 (mtime とサイズ) を見て、変わったときだけ区切り文字を付けて中身を出し、Siding がそれを読み続ける方法。接続が切れたときの張り直し、ウィンドウを閉じたときのプロセスの後始末、`stat` の書き方がイメージ (GNU / busybox) で違う点に対応が要る。なお `kubectl logs` に出るのはコンテナのメインプロセスの出力だけで、exec したプロセスの出力は出ないので使えない
- SwiftTerm 2.0.0 が出たら依存を 2.0.0 以上に上げる
- 行動ログに、どの指示で Claude を動かしたかを残す。指示 (システムプロンプトやレビューの観点) を変えたあとで、指摘の採用率 (指摘する / 見送り) が上がったかを比べるため。いまは時刻とアプリのコミットから組み込みの指示はたどれるが、設定で書き換えたレビューの観点は git にないのでたどれない。案は、起動のたびに `claude_launched` の行を書き、アプリのバージョン、モデル、観点の全文 (またはシステムプロンプトのハッシュと観点の全文) を入れること。手で振るバージョン番号は上げ忘れるので使わない。比べるほどレビューの数がたまってからでよい
- Claude を起動するとき、環境変数 `OTEL_RESOURCE_ATTRIBUTES` に `app=siding` を付けて、OpenTelemetry のメトリクスやトレースで Siding から起動したものを見分けられるようにする。ログインシェルに設定済みの値があれば、上書きせずカンマでつなぐ。ローカル以外の置き場所では手元の環境変数がコンテナの中に届かないので、`ClaudeLauncher.terminalScript` で export する
- Claude の起動オプション (モデルなど) を選べるようにする。いまはデバッグビルドだけ `--model haiku`、リリースビルドは claude の設定どおり (`ClaudeLauncher.modelArguments`)
- ターミナルのペインに、VSCode のターミナルタブのようなツールバーを付ける。worktree で新しいシェル (zsh を想定) を起動できるようにし、「レビューを依頼」ボタン (初回と同じ依頼文を今の Claude のセッションに送る。初回のレビューが途中で止まったときのやり直し用) もここに置く
- Siding 以外で書いた自分のレビュースレッドも追従の対象にする (いまは Siding で送信した指摘だけ)
- 指摘ファイルが形どおりかを、Claude Code の hooks (`PostToolUse`) で Claude が書き換えた直後に検証し、崩れていれば理由を Claude に返して直させる (`summary` が消えていないかなど)。Siding が起動するときに `--settings` で渡せば、利用者の設定を書き換えずに Siding のセッションだけに効く。指摘ファイルは一時ファイルから `mv` で置き換えるので、Bash のたびに走る hook の中で指摘ファイルが変わったときだけ検証する
- 差分の範囲で、コミットを 1 つ、またはコミットの範囲を指定して、その間に変わったファイルだけを表示できるようにする (大きい PR で特定のコミットだけ見たいとき)。「前回のレビューから」と同じく GitHub の compare で求められるので、PR のコミット一覧の取得と、コミットを選ぶ画面を足す。force-push で GitHub から消えたコミットは選べない
- Pending Review をしてから更新された場合に対処する: pending review に積んだ後に作者が push すると、pending review は古いコミットに付いたままになる。そこへ新しいコミット向けの指摘を積んだときの挙動は未確認。レアケースで、ずれてもコミュニケーションで補えるので、いまは止めない
- worktree を削除すると、指摘ファイル (`.siding/findings.json`) と一緒に未決の指摘も消える。閉じた PR を後からレビューし直すことがあるかをまず検討し、必要なら指摘をアプリ側 (SwiftData など) にも蓄えて、削除後も見返せるようにする
- (既知の不具合) PR の差分にない行への指摘 (PR で変更していないファイルなど) は pending review に積めない。GitHub が行コメントを作らず `thread: null` を返すので、いまはエラーを出して未決のまま残す。PR の差分 (files API の patch の hunk) から行が差分の中かを事前に判定し、差分の外の指摘はリストで区別して、積むとレビュー送信時の本文に入るようにする (行の permalink と本文を `ReviewDraft.body` に書き足す)。決定は「積んだ」だがコメント ID がないので、reconcile で GitHub にないとして未決に戻さない、送信で送信済みにする、未決に戻すときは本文から消す、の扱いが要る
- PR がマージ済み・クローズ済みなら、レビューウィンドウを閉じるときに worktree を削除するか聞く (開いている PR では聞かない。開き直すたびに作り直すことになり、未決の指摘も消えるため)

## 配布用 DMG の作成

Developer ID で署名・公証した DMG を `build/Siding-<version>.dmg` に作る。

```sh
# 初回だけ: 公証用の App Password をキーチェーンに保存する (アプリごとではなく Apple ID 用として共用)
xcrun notarytool store-credentials notarytool-password --apple-id <Apple ID> --team-id W3A6B7FDC7

make release
# 別の名前で保存してある場合
make release NOTARY_PROFILE=<名前>
```

## リリース

タグは `v<セマンティックバージョン>`。変更履歴は GitHub Releases の自動生成ノートで代替する (Dependabot の PR は `.github/release.yml` で除外)。

1. `Siding.xcodeproj/project.xcproj` の `MARKETING_VERSION` (アプリとテストの 2 箇所) を上げ、`CURRENT_PROJECT_VERSION` を 1 つ増やして main にコミット・push する
2. main がきれいな状態で `make clean && make release` を実行し、`build/Siding-<version>.dmg` を作る
3. タグを切ってリリースを作る

```sh
git tag -a v0.1.0 -m "v0.1.0"
git push origin v0.1.0
gh release create v0.1.0 build/Siding-0.1.0.dmg --verify-tag --generate-notes
```
