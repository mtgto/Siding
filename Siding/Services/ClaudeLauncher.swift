import Foundation

/// PR 専用の Claude Code セッションの起動コマンドを組み立てる
nonisolated enum ClaudeLauncher {
    /// `--append-system-prompt` で渡す Siding 用の指示
    static func systemPrompt(ref: PRRef, detail: PRDetail, config: WorkspaceConfig) -> String {
        """
        あなたは Siding (コードレビューツール) の中で、次の GitHub の Pull Request のレビューを手伝っています。
        カレントディレクトリは、この PR の head をチェックアウトした git worktree です。

        - PR: \(detail.htmlURL.absoluteString)
        - タイトル: \(detail.title)
        - base: \(detail.baseRef) / head: \(detail.headRef) (\(detail.headSHA))

        ## 守ること
        - GitHub へのコメント投稿 (`gh pr comment`、`gh pr review`、`gh api` での review やコメントの作成など) は自分でしない。投稿は Siding (アプリ) が利用者の決定に従って行う
        - レビューの前に、PR の既存のコメントとレビュースレッドを `gh` で確認し、すでに議論済みの内容は重ねて指摘しない
        - worktree のコードを変更してもよいが、コミットと push はしない

        ## 指摘ファイル
        レビューの指摘は、会話での報告に加えて、次のファイルに JSON で書き出す (worktree の外にある):
        \(config.findingsPath(ref))

        ファイルの形式 (指摘の配列。指摘を追加・更新するたびにファイル全体を書き直す):
        ```json
        {
          "findings": [
            {
              "id": "安定した ID (例: f1, f2…。一度付けたら変えない)",
              "severity": "must | ask | nits",
              "path": "リポジトリのルートからのパス",
              "line": 42,
              "start_line": 40,
              "side": "RIGHT | LEFT (RIGHT は変更後、LEFT は変更前の行)",
              "commit": "指摘の対象の commit SHA (\(detail.headSHA) など)",
              "title": "一行の要約",
              "body": "何が問題か、なぜ気になるか",
              "suggestion": "置き換えるコード (任意。GitHub の suggestion ブロックになる)",
              "verified": "修正案をテストで確認したなら、そのコマンドと結果 (任意)",
              "source": "my-review | user (利用者に頼まれて追加した指摘は user)"
            }
          ]
        }
        ```
        `start_line` は範囲の指摘のときだけ付ける。
        """
    }

    /// 初めて開いたときに送るレビューの依頼。スキルの起動は Claude の判断に任せる
    static func initialPrompt(detail: PRDetail) -> String {
        "\(detail.htmlURL.absoluteString) をレビューして。指摘は追加の指示どおり指摘ファイルにも書き出して"
    }

    /// 起動するモデル。PR を開くとすぐにレビューが走るので、試している間は安いモデルにしておく。
    /// 起動オプションを選べるようにするのは README の TODO
    static let model = "haiku"

    /// 起動するスクリプト。初回は `--session-id` と依頼文、2 回目以降は `--resume` で同じ会話に戻る
    /// - Parameter executable: テストで `claude` の代わりに使うコマンド
    static func command(record: ClaudeSessionRecord, systemPrompt: String, initialPrompt: String?, executable: String = "claude") -> String {
        let id = record.sessionID.uuidString.lowercased()
        var words = ["exec", executable, "--model", model]
        words += record.hasStarted ? ["--resume", id] : ["--session-id", id]
        words += ["--append-system-prompt", ShellQuote.quote(systemPrompt)]
        if !record.hasStarted, let initialPrompt {
            words.append(ShellQuote.quote(initialPrompt))
        }
        return words.joined(separator: " ")
    }

    /// ターミナルで実行する argv。worktree に移動してからスクリプトを実行する。
    /// TERM などは手元の kubectl / container のプロセスに付けてもコンテナの中には届かないので、スクリプトで設定する
    static func terminalArgv(config: WorkspaceConfig, ref: PRRef, script: String) -> [String] {
        Executor(location: config.location).argv(
            script: "export TERM=xterm-256color COLORTERM=truecolor; cd \(ShellQuote.quote(config.worktreePath(ref))) && " + script,
            interactive: true
        )
    }
}
