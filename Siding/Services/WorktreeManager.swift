import Foundation

nonisolated enum PrepareResult: Equatable, Sendable {
    case created, updated, upToDate
}

nonisolated enum WorktreeError: Error, Equatable {
    /// worktree に作業中の変更があるので head に移動しなかった (Claude が修正案を試している途中など)
    case dirty
    case failed(String)
}

extension WorktreeError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .dirty: "worktree に未コミットの変更があるため、PR の最新の head に移動しませんでした"
        case .failed(let message): message
        }
    }
}

/// PR ごとの git worktree (`<workRoot>/<owner>/<name>/pr-<n>/worktree`) を用意する。
/// 利用者のチェックアウトは checkout せず、`git worktree add` と worktree の中での `checkout --detach` だけを使う
nonisolated struct WorktreeManager: Sendable {
    let config: WorkspaceConfig
    let runner: any CommandRunner

    init(config: WorkspaceConfig, runner: any CommandRunner) {
        self.config = config
        self.runner = runner
    }

    private var executor: Executor { Executor(location: config.location) }

    /// PR の head を fetch し、worktree を作るか head に進める
    func prepare(_ ref: PRRef, headSHA: String) async throws -> PrepareResult {
        let script = Self.prepareScript(config: config, ref: ref, headSHA: headSHA)
        let result = try await runner.run(executor.argv(script: script, interactive: false))
        guard result.status == 0 else {
            throw WorktreeError.failed(Self.message(result))
        }
        let last = result.stdout.split(whereSeparator: \.isNewline).last.map(String.init)
        switch last {
        case "created": return .created
        case "updated": return .updated
        case "up-to-date": return .upToDate
        case "dirty": throw WorktreeError.dirty
        default: throw WorktreeError.failed("worktree の準備の結果がわかりません: \(result.stdout)")
        }
    }

    /// worktree (指摘ファイルを含む) と PR のディレクトリを消す。指摘ファイルも消えるので、確認は呼び出し側で行う
    func remove(_ ref: PRRef) async throws {
        let q = ShellQuote.quote
        let repo = q(config.repositoryPath)
        let script = """
        git -C \(repo) worktree remove --force \(q(config.worktreePath(ref))) >&2 || git -C \(repo) worktree prune >&2
        rm -rf \(q(config.prDirectory(ref)))
        """
        let result = try await runner.run(executor.argv(script: script, interactive: false))
        guard result.status == 0 else {
            throw WorktreeError.failed(Self.message(result))
        }
    }

    /// 結果として最後に `created` / `updated` / `up-to-date` / `dirty` のどれかを 1 行出力するスクリプト。
    /// git などの出力は stderr に回す
    static func prepareScript(config: WorkspaceConfig, ref: PRRef, headSHA: String) -> String {
        let q = ShellQuote.quote
        let repo = q(config.repositoryPath)
        let worktree = q(config.worktreePath(ref))
        let sha = q(headSHA)
        let siding = q(config.sidingDirectory(ref))
        let setup = config.setupCommand.map { "(cd \(worktree) && sh -c \(q($0))) >&2\n  " } ?? ""
        return """
        set -e
        git -C \(repo) fetch --quiet origin \(q("pull/\(ref.number)/head")) >&2
        if [ ! -e \(worktree)/.git ]; then
          mkdir -p \(q(config.prDirectory(ref)))
          # ディレクトリごと消された worktree の登録が残っていると add が失敗するので掃除する
          git -C \(repo) worktree prune >&2
          git -C \(repo) worktree add --detach \(worktree) \(sha) >&2
          \(setup)echo created
        elif [ "$(git -C \(worktree) rev-parse HEAD)" = \(sha) ]; then
          echo up-to-date
        # 追跡していないファイル (初期化コマンドの生成物など) は checkout で消えないので、変更とはみなさない
        elif [ -z "$(git -C \(worktree) status --porcelain --untracked-files=no)" ]; then
          git -C \(worktree) checkout --quiet --detach \(sha) >&2
          echo updated
        else
          echo dirty
        fi
        # 指摘ファイルを置くディレクトリ。自分自身ごと git から無視させる
        mkdir -p \(siding)
        [ -e \(siding)/.gitignore ] || printf '*\\n' > \(siding)/.gitignore
        """
    }

    private static func message(_ result: CommandResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return stderr.isEmpty ? "終了コード \(result.status) で失敗しました" : stderr
    }
}
