# Siding

自分専用の GitHub PR レビュー用 macOS アプリ (macOS 26+)。

- 自分の PR / 自分にレビュー依頼された PR を更新日時の降順で一覧表示
- 未読は GitHub Notifications API で判定 (github.com 上の既読と同期)
- PR はアプリ内 WebView (WebKit for SwiftUI) で表示

## セットアップ

1. classic PAT を `repo` と `notifications` スコープで作成する (fine-grained PAT は Notifications API 非対応)
2. アプリの設定 (⌘,) で PAT を保存する (Keychain に保存される)
3. 初回は WebView 内で github.com にログインする (Cookie は保持される)

## 開発

レビューウィンドウの差分ビューは `DiffView/` (npm + vite + `@pierre/diffs`) で作り、`Siding/DiffViewDist/` に出力してアプリのリソースに含める。出力はコミットしないので、アプリをビルドする前に一度作っておく (Node.js が必要)。

```sh
make diffview
```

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

### レビューウィンドウ

- PR概要を右サイドバーや別ウィンドウにも表示できるようにする
- GitHub の PR と同じく「このファイルは見終えた」チェックを付けられるようにする (GitHub の viewed 状態と同期するかは要検討)
- PR の URL を入力してレビューウィンドウを開けるようにする (一覧にない PR も開けるように)
- 差分ビューの表示オプションを、JS の準備ができる前に変えると画面が空白のままになりうる (保留中の表示要求を上書きしてしまう)
- PR概要の脚注 (`#fn1` などのページ内リンク) が効かない。http / https / mailto 以外のリンクは外部で開かないようにする
- too_large 以外の 403 (rate limit、SSO 未認可) でファイル内容を取れないとき、理由が分からない
- 会話とスレッド内のコメントが 100 件を超えると、それ以降が表示されない (ページングしていない)
- merge base を求める compare API が重い・失敗すると、ウィンドウ全体が読み込めない (`per_page=1` を付ける、失敗したら base の SHA で代用する)
- UTF-8 以外のテキスト (Shift_JIS など) をバイナリファイルとして扱っている
- リネーム元のパスがツールチップでしか見えない
- ⌘P で矢印キーを押すたびにマッチングが 2 回走る
- 差分ビューのバンドル (約 22MB) をメインスレッドで同期的に読み込んでいる。あわせて、Shiki の言語を絞ってバンドルを小さくしたい
- 差分ビューで使っている npm パッケージ (`@pierre/diffs` など) のライセンス表記を THIRD_PARTY_NOTICES.txt に入れる

## 配布用 DMG の作成

Developer ID で署名・公証した DMG を `build/Siding-<version>.dmg` に作る。

```sh
# 初回だけ: 公証用の App Password をキーチェーンに保存する (アプリごとではなく Apple ID 用として共用)
xcrun notarytool store-credentials notarytool-password --apple-id <Apple ID> --team-id W3A6B7FDC7

make release
# 別の名前で保存してある場合
make release NOTARY_PROFILE=<名前>
```
