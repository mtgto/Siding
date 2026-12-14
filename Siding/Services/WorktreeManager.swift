import Foundation
import os

nonisolated enum PrepareResult: Equatable, Sendable {
    case created, updated, upToDate
}

nonisolated enum SparseCheckoutAddResult: Equatable, Sendable {
    case added
    /// sparse-checkout でない worktree には、すべてのファイルがもうあるので何もしなかった
    case notSparse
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

    /// PR の worktree がもうあるか。fetch はしない
    func worktreeExists(_ ref: PRRef) async throws -> Bool {
        let argv = config.location.shellArgv(script: Self.existsScript, arguments: [config.worktreePath(ref)], interactive: false)
        let result = try await runner.run(argv)
        guard result.status == 0 else {
            Log.worktree.error("exists check failed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(Self.message(result), privacy: .public)")
            throw WorktreeError.failed(Self.message(result))
        }
        // ログインシェルが起動時に出力したものが前に混じっても、最後の行で判断する
        let exists: Bool
        switch result.stdout.split(whereSeparator: \.isNewline).last {
        case "exists": exists = true
        case "missing": exists = false
        default: throw WorktreeError.failed("worktree があるかを確かめた結果がわかりません: \(result.stdout.prefix(500))")
        }
        Log.worktree.info("exists check ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) exists=\(exists, privacy: .public)")
        return exists
    }

    /// $1: worktree
    static let existsScript = #"if [ -e "$1/.git" ]; then echo exists; else echo missing; fi"#

    /// このリポジトリで worktree がある PR の番号 (小さい順)。fetch はしない
    func listPullRequestNumbers() async throws -> [Int] {
        let argv = config.location.shellArgv(script: Self.listScript, arguments: [config.repositoryDirectory], interactive: false)
        let result = try await runner.run(argv)
        guard result.status == 0 else {
            Log.worktree.error("list failed repository=\(config.repository, privacy: .public) location=\(config.name, privacy: .public) error=\(Self.message(result), privacy: .public)")
            throw WorktreeError.failed(Self.message(result))
        }
        guard let numbers = Self.parsePullRequestNumbers(result.stdout) else {
            throw WorktreeError.failed("worktree の一覧の結果がわかりません: \(result.stdout.prefix(500))")
        }
        Log.worktree.info("list repository=\(config.repository, privacy: .public) location=\(config.name, privacy: .public) numbers=\(numbers, privacy: .public)")
        return numbers
    }

    /// $1: リポジトリのディレクトリ。worktree がある PR ごとに `pr <番号>` の行を出し、最後に `done` を出す
    static let listScript = #"""
    for worktree in "$1"/pr-*/worktree; do
      [ -e "$worktree/.git" ] || continue
      pr_dir=${worktree%/worktree}
      echo "pr ${pr_dir##*/pr-}"
    done
    echo done
    """#

    /// 最後の行が `done` でなければ nil。ログインシェルが起動時に出力したものが前に混じるので、`pr <番号>` の形の行だけを読む
    static func parsePullRequestNumbers(_ stdout: String) -> [Int]? {
        let lines = stdout.split(whereSeparator: \.isNewline)
        guard lines.last == "done" else { return nil }
        let numbers = lines.compactMap { line -> Int? in
            guard line.hasPrefix("pr ") else { return nil }
            let digits = line.dropFirst(3)
            guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits), number > 0 else { return nil }
            return number
        }
        return Array(Set(numbers)).sorted()
    }

    /// PR の head を fetch し、worktree を作るか head に進める
    /// - Parameter directories: worktree を作るときにチェックアウトするディレクトリ (リポジトリのルートからの相対パス)。空ならすべて。
    ///   作ったあとの更新では使わない (作ったときの範囲のまま進める)
    func prepare(_ ref: PRRef, headSHA: String, directories: [String] = []) async throws -> PrepareResult {
        // `-` で始まる値などが git のオプションとして読まれないよう、commit SHA の形だけを受け付ける
        guard Self.isCommitSHA(headSHA) else {
            throw WorktreeError.failed("PR の head の commit SHA の形式が正しくありません: \(headSHA)")
        }
        // sparse-checkout には 1 行に 1 つ渡すので、改行を含むディレクトリは渡せない
        if let bad = directories.first(where: { $0.contains(where: \.isNewline) }) {
            throw WorktreeError.failed("改行を含むディレクトリはチェックアウトできません: \(bad)")
        }
        // コピーするファイルも 1 行に 1 つ渡す。リポジトリと worktree の外を指さないよう、絶対パスと `..` は受け付けない
        if let bad = config.copyFiles.first(where: {
            $0.contains(where: \.isNewline) || $0.hasPrefix("/") || $0.split(separator: "/").contains("..")
        }) {
            throw WorktreeError.failed("コピーするファイルはリポジトリのルートからの相対パスで、改行や .. を含まないものにしてください: \(bad)")
        }
        let argv = config.location.shellArgv(
            script: Self.prepareScript,
            arguments: Self.prepareArguments(config: config, ref: ref, headSHA: headSHA, directories: directories),
            interactive: false)
        let result = try await runner.run(argv)
        guard result.status == 0 else {
            Log.worktree.error("prepare failed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) directories=\(directories.count, privacy: .public) copyFiles=\(config.copyFiles.count, privacy: .public) error=\(Self.message(result), privacy: .public)")
            throw WorktreeError.failed(Self.message(result))
        }
        let last = result.stdout.split(whereSeparator: \.isNewline).last.map(String.init)
        Log.worktree.info("prepare ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) directories=\(directories.count, privacy: .public) copyFiles=\(config.copyFiles.count, privacy: .public) result=\(last ?? "-", privacy: .public)")
        switch last {
        case "created": return .created
        case "updated": return .updated
        case "up-to-date": return .upToDate
        case "dirty": throw WorktreeError.dirty
        default: throw WorktreeError.failed("worktree の準備の結果がわかりません: \(result.stdout)")
        }
    }

    /// 16 進数の commit SHA (SHA-1 の 40 文字か SHA-256 の 64 文字)
    static func isCommitSHA(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// sparse-checkout の worktree に、PR の head にあるディレクトリ (Claude に見せたい .github など) を足してチェックアウトする
    func addSparseCheckoutDirectory(_ ref: PRRef, directory: String) async throws -> SparseCheckoutAddResult {
        guard let normalized = Self.normalizedSparseDirectory(directory) else {
            throw WorktreeError.failed("ディレクトリはリポジトリのルートからの相対パスで、改行や . や .. を含まないものにしてください: \(directory)")
        }
        let argv = config.location.shellArgv(script: Self.addSparseScript, arguments: [config.worktreePath(ref), normalized], interactive: false)
        let result = try await runner.run(argv)
        guard result.status == 0 else {
            Log.worktree.error("add sparse-checkout directory failed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) directory=\(normalized, privacy: .public) error=\(Self.message(result), privacy: .public)")
            throw WorktreeError.failed(Self.message(result))
        }
        // ログインシェルが起動時に出力したものが前に混じっても、最後の行で判断する
        let last = result.stdout.split(whereSeparator: \.isNewline).last.map(String.init)
        Log.worktree.info("add sparse-checkout directory ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) directory=\(normalized, privacy: .public) result=\(last ?? "-", privacy: .public)")
        switch last {
        case "added": return .added
        case "not-sparse": return .notSparse
        default: throw WorktreeError.failed("sparse-checkout にディレクトリを追加した結果がわかりません: \(result.stdout.prefix(500))")
        }
    }

    /// 前後の空白と `/` を除いた、リポジトリのルートからの相対パス (先頭の `/` はルートとみなす)。
    /// sparse-checkout には 1 行に 1 つ渡すので改行を含むものと、worktree の外や曖昧な場所を指す `.` や `..` を含むものは nil
    static func normalizedSparseDirectory(_ text: String) -> String? {
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !path.isEmpty, !path.contains(where: \.isNewline),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else { return nil }
        return path
    }

    /// $1: worktree、$2: ディレクトリ。結果として最後に `added` か `not-sparse` を 1 行出力する。git の出力は stderr に回す
    static let addSparseScript = #"""
    set -e
    if [ ! -e "$1/.git" ]; then
      echo "worktree がまだありません。Claude のセッションの準備が終わると作られます" >&2
      exit 1
    fi
    if [ "$(git -C "$1" config --bool core.sparseCheckout)" != true ]; then
      echo not-sparse
    # ないディレクトリを足しても何もチェックアウトされず成功してしまうので、先に確かめる
    elif [ "$(git -C "$1" cat-file -t "HEAD:$2" 2>/dev/null)" != tree ]; then
      echo "PR の head に $2 というディレクトリがありません" >&2
      exit 1
    else
      printf '%s\n' "$2" | git -C "$1" sparse-checkout add --stdin >&2
      echo added
    fi
    """#

    /// worktree (指摘ファイルを含む) と PR のディレクトリを消す。指摘ファイルも消えるので、確認は呼び出し側で行う
    func remove(_ ref: PRRef) async throws {
        let argv = config.location.shellArgv(
            script: Self.removeScript,
            arguments: [config.repositoryPath, config.worktreePath(ref), config.prDirectory(ref)],
            interactive: false
        )
        let result = try await runner.run(argv)
        guard result.status == 0 else {
            Log.worktree.error("remove failed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(Self.message(result), privacy: .public)")
            throw WorktreeError.failed(Self.message(result))
        }
        Log.worktree.info("removed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public)")
    }

    /// $1: リポジトリ、$2: worktree、$3: PR のディレクトリ
    static let removeScript = """
    git -C "$1" worktree remove --force "$2" >&2 || git -C "$1" worktree prune >&2
    rm -rf -- "$3"
    """

    /// `prepareScript` の位置パラメータ。決まった 8 個のあとに、チェックアウトするディレクトリを並べる
    static func prepareArguments(config: WorkspaceConfig, ref: PRRef, headSHA: String, directories: [String]) -> [String] {
        [
            config.repositoryPath,
            config.prDirectory(ref),
            config.worktreePath(ref),
            config.sidingDirectory(ref),
            headSHA,
            "pull/\(ref.number)/head",
            config.setupCommand ?? "",
            config.copyFiles.joined(separator: "\n"),
        ] + directories
    }

    /// 結果として最後に `created` / `updated` / `up-to-date` / `dirty` のどれかを 1 行出力するスクリプト。
    /// git などの出力は stderr に回す。値は `prepareArguments` の位置パラメータで受け取る。
    /// 初期化コマンドは利用者が書いたシェルのコマンドなので、`sh -c` で実行する。
    /// ディレクトリがあれば、worktree を作るときにそこだけを sparse-checkout (cone) でチェックアウトする。
    /// コピーするファイル (1 行に 1 つ) は、worktree を作るときに初期化コマンドの前にコピーする
    static let prepareScript = #"""
    set -e
    repo=$1 pr_dir=$2 worktree=$3 siding=$4 sha=$5 refspec=$6 setup=$7 copy=$8
    shift 8
    # 作りかけの worktree を残すと「ある」とみなされて作り直されないので、消してから失敗する
    discard() {
      [ ! -e "$worktree/.git" ] || git -C "$repo" worktree remove --force "$worktree" >&2
      exit 1
    }
    git -C "$repo" fetch --quiet origin "$refspec" >&2
    if [ ! -e "$worktree/.git" ]; then
      mkdir -p -- "$pr_dir"
      # ディレクトリごと消された worktree の登録が残っていると add が失敗するので掃除する
      git -C "$repo" worktree prune >&2
      if [ $# -gt 0 ]; then
        git -C "$repo" worktree add --no-checkout --detach "$worktree" "$sha" >&2
        { printf '%s\n' "$@" | git -C "$worktree" sparse-checkout set --cone --stdin &&
          git -C "$worktree" checkout --quiet --detach "$sha"; } >&2 || discard
      else
        git -C "$repo" worktree add --detach "$worktree" "$sha" >&2
      fi
      # 親ディレクトリが worktree にない (sparse-checkout でチェックアウトしなかった) ファイルや、すでにあるファイルはコピーしない
      # PR のシンボリックリンクをたどって worktree の外に書かないよう、親ディレクトリの実際の場所を確かめ、コピー先のリンクにも書かない
      ( worktree_real=$(cd -P -- "$worktree" && pwd -P) || exit 1
        printf '%s\n' "$copy" | while IFS= read -r file; do
          [ -n "$file" ] && [ -f "$repo/$file" ] || continue
          dir=$(cd -P -- "$worktree/$(dirname -- "$file")" 2>/dev/null && pwd -P) || continue
          case "$dir/" in "$worktree_real"/*) ;; *) continue ;; esac
          dest=$dir/$(basename -- "$file")
          [ ! -e "$dest" ] && [ ! -L "$dest" ] || continue
          cp -- "$repo/$file" "$dest" || exit 1
        done ) >&2 || discard
      if [ -n "$setup" ]; then (cd -- "$worktree" && sh -c "$setup") >&2; fi
      echo created
    elif [ "$(git -C "$worktree" rev-parse HEAD)" = "$sha" ]; then
      echo up-to-date
    # 追跡していないファイル (初期化コマンドの生成物など) は checkout で消えないので、変更とはみなさない
    elif [ -z "$(git -C "$worktree" status --porcelain --untracked-files=no)" ]; then
      git -C "$worktree" checkout --quiet --detach "$sha" >&2
      echo updated
    else
      echo dirty
    fi
    # 指摘ファイルを置くディレクトリ。自分自身ごと git から無視させる
    mkdir -p -- "$siding"
    [ -e "$siding/.gitignore" ] || printf '*\n' > "$siding/.gitignore"
    """#

    private static func message(_ result: CommandResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return stderr.isEmpty ? "終了コード \(result.status) で失敗しました" : stderr
    }
}
