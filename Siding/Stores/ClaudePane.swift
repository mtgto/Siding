import Foundation
import Observation

/// ターミナルで起動するプロセス
struct TerminalLaunch: Equatable {
    /// 絶対パス (forkpty + execve で起動するため PATH は探さない)
    let executable: String
    let args: [String]
    let environment: [String: String]
}

/// 起動したターミナル。テストでは fake に差し替える
protocol ClaudeTerminal: AnyObject {
    func send(_ text: String)
    func terminate()
}

/// レビューウィンドウの下部の Claude Code セッション 1 つ分の状態。
/// worktree の準備 → claude の起動 → 実行中 / 切断 / エラー を持つ
@Observable
final class ClaudePane {
    enum State: Equatable {
        /// リポジトリの置き場所が未設定。ペインは出さない
        case notConfigured
        case preparing
        case running
        /// プロセスが終了した (接続が切れた場合を含む)
        case exited(Int32?)
        case failed(String)
    }

    /// `--resume` で起動してこれより早く 0 以外で終了したら、セッションが見つからなかったとみなす
    static let resumeFailureWindow: TimeInterval = 5

    let ref: PRRef
    let detail: PRDetail
    let config: WorkspaceConfig?
    private(set) var state: State
    /// 実行中に知らせたいこと (worktree を head に進められなかったなど)
    private(set) var notice: String?
    /// `--resume` がすぐに失敗した。「新しいセッションで開始」を出す
    private(set) var sessionMayBeMissing = false
    /// いま表示しているターミナル
    private(set) var terminal: (any ClaudeTerminal)?

    @ObservationIgnored private let runner: any CommandRunner
    @ObservationIgnored private let sessions: ClaudeSessionStore
    @ObservationIgnored private let environment: [String: String]?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeTerminal: (TerminalLaunch, ClaudePane) -> any ClaudeTerminal
    @ObservationIgnored private var launchedAt: Date?
    @ObservationIgnored private var launchedWithResume = false
    @ObservationIgnored private var isStarting = false

    /// - Parameters:
    ///   - environment: 子プロセスの環境変数。nil ならログインシェルのもの
    ///   - makeTerminal: プロセスを起動したターミナルを作る
    init(
        ref: PRRef, detail: PRDetail, config: WorkspaceConfig?,
        runner: any CommandRunner = ProcessRunner(),
        sessions: ClaudeSessionStore = .shared,
        environment: [String: String]? = nil,
        now: @escaping () -> Date = Date.init,
        makeTerminal: @escaping (TerminalLaunch, ClaudePane) -> any ClaudeTerminal = { ClaudeTerminalHost(launch: $0, pane: $1) }
    ) {
        self.ref = ref
        self.detail = detail
        self.config = config
        self.runner = runner
        self.sessions = sessions
        self.environment = environment
        self.now = now
        self.makeTerminal = makeTerminal
        state = config == nil ? .notConfigured : .preparing
    }

    /// worktree を用意して claude を起動する。動いているターミナルがあれば終了してから起動し直す
    func start() async {
        guard let config else {
            state = .notConfigured
            return
        }
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        stopTerminal()
        state = .preparing
        notice = nil
        sessionMayBeMissing = false

        do {
            _ = try await WorktreeManager(config: config, runner: runner).prepare(ref, headSHA: detail.headSHA)
        } catch WorktreeError.dirty {
            // Claude が修正案を試している途中などなので、worktree は消さずにそのまま起動する
            notice = WorktreeError.dirty.localizedDescription
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        var env = await ProcessRunner.resolvedEnvironment(environment)
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "ja_JP.UTF-8"

        let record = sessions.record(for: ref)
        let script = ClaudeLauncher.command(
            record: record,
            systemPrompt: ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config),
            initialPrompt: ClaudeLauncher.initialPrompt(detail: detail)
        )
        let argv = ClaudeLauncher.terminalArgv(config: config, ref: ref, script: script)
        guard let name = argv.first, let executable = ProcessRunner.resolveExecutable(name, path: env["PATH"]) else {
            state = .failed(ExecutorError.executableNotFound(argv.first ?? "").localizedDescription)
            return
        }

        launchedWithResume = record.hasStarted
        launchedAt = now()
        terminal = makeTerminal(TerminalLaunch(executable: executable, args: Array(argv.dropFirst()), environment: env), self)
        sessions.markStarted(ref)
        state = .running
    }

    /// 切断されたあとに同じセッションに戻る
    func reconnect() async {
        await start()
    }

    /// `--resume` できなかったときに、新しいセッションで起動し直す
    func startNewSession() async {
        stopTerminal()
        sessions.reset(ref)
        await start()
    }

    /// ターミナルのプロセスが終了した。終了させた古いターミナルからの通知は無視する
    func processTerminated(_ source: any ClaudeTerminal, exitCode: Int32?) {
        guard source === terminal, state == .running else { return }
        if launchedWithResume, let exitCode, exitCode != 0, let launchedAt,
           now().timeIntervalSince(launchedAt) < Self.resumeFailureWindow {
            sessionMayBeMissing = true
        }
        state = .exited(exitCode)
    }

    /// プロセスを起動できなかった
    func processFailedToStart(_ source: any ClaudeTerminal, message: String) {
        guard source === terminal else { return }
        state = .failed(message)
    }

    /// Claude への依頼などをターミナルに送る
    func send(_ text: String) {
        terminal?.send(text)
    }

    /// ウィンドウを閉じたときに呼ぶ
    func stop() {
        stopTerminal()
    }

    private func stopTerminal() {
        // 終了の通知で状態が変わらないように、先に外してから終了する
        let old = terminal
        terminal = nil
        launchedAt = nil
        old?.terminate()
    }
}
