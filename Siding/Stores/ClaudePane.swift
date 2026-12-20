import Foundation
import Observation
import os

/// ターミナルで起動するプロセス
struct TerminalLaunch: Equatable {
    /// 絶対パス (forkpty + execve で起動するため PATH は探さない)
    let executable: String
    let args: [String]
    let environment: [String: String]
}

/// worktree を初めて作るときに何をチェックアウトするか
enum CheckoutChoice: Hashable {
    case all
    case profile(WorkspaceConfig.CheckoutProfile)

    /// 空ならすべて
    var directories: [String] {
        switch self {
        case .all: []
        case .profile(let profile): profile.directories
        }
    }
}

/// 起動したターミナル。テストでは fake に差し替える
protocol ClaudeTerminal: AnyObject {
    func send(_ text: String)
    /// キーボードの入力先にする
    func focus()
    func terminate()
}

/// レビューウィンドウの下部の Claude Code セッション 1 つ分の状態。
/// worktree の準備 (初めて作るならチェックアウトの設定の選択) → claude の起動 → 実行中 / 切断 / エラー を持つ
@Observable
final class ClaudePane {
    enum State: Equatable {
        /// リポジトリの置き場所が未設定。ペインは出さない
        case notConfigured
        case preparing
        /// worktree を初めて作る。どのチェックアウトの設定で作るかを選ぶのを待つ (chooseProfile で続ける)
        case choosingProfile([WorkspaceConfig.CheckoutProfile])
        case running
        /// プロセスが終了した (接続が切れた場合を含む)
        case exited(Int32?)
        case failed(String)
    }

    /// `--resume` で起動してこれより早く 0 以外で終了したら、セッションが見つからなかったとみなす
    static let resumeFailureWindow: TimeInterval = 5

    let ref: PRRef
    /// 再読み込みで新しくなる。次に起動するときに使う
    private(set) var detail: PRDetail
    let config: WorkspaceConfig?
    /// 置き場所と一緒に選んだチェックアウトの設定。nil なら worktree を作るときに選んでもらう
    let checkout: CheckoutChoice?
    /// 置き場所と一緒に選んだモデル。この置き場所のセッションをまだ起動していないときだけ使う
    let model: ClaudeModel
    private(set) var state: State
    /// 実行中に知らせたいこと (worktree を head に進められなかったなど)
    private(set) var notice: String?
    /// `--resume` がすぐに失敗した。「新しいセッションで開始」を出す
    private(set) var sessionMayBeMissing = false
    /// worktree をチェックアウトした head (dirty で進められなかったときは変えない)
    private(set) var worktreeHeadSHA: String?
    private(set) var isUpdatingWorktree = false
    /// いま表示しているターミナル
    private(set) var terminal: (any ClaudeTerminal)?

    @ObservationIgnored private let runner: any CommandRunner
    @ObservationIgnored private let sessions: ClaudeSessionStore
    /// レビューの観点。設定を変えたら次の起動 (再接続) から効くように、起動のたびに読む
    @ObservationIgnored private let reviewInstructions: () -> String
    @ObservationIgnored private let environment: [String: String]?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: (Duration) async -> Void
    @ObservationIgnored private let makeTerminal: (TerminalLaunch, ClaudePane) -> any ClaudeTerminal
    @ObservationIgnored private var launchedAt: Date?
    @ObservationIgnored private var launchedWithResume = false
    /// start() のたびに増やす。後から始まった起動があれば、古い起動は途中でやめる
    @ObservationIgnored private var generation = 0
    /// begin() で始めた起動。ビューのライフサイクル (再読み込みでの作り直しなど) でキャンセルされないように pane が持つ
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// updateWorktree() の実行中の処理。start() が prepare を重ねないように待つ
    @ObservationIgnored private var updateTask: Task<Void, Never>?

    /// - Parameters:
    ///   - checkout: worktree を作るときに使うチェックアウトの設定。nil なら作るときに選んでもらう
    ///   - model: 新しいセッションを起動するときのモデル。起動したことのあるセッションは、最初に起動したときのモデルで再開する
    ///   - environment: 子プロセスの環境変数。nil ならログインシェルのもの
    ///   - makeTerminal: プロセスを起動したターミナルを作る
    init(
        ref: PRRef, detail: PRDetail, config: WorkspaceConfig?, checkout: CheckoutChoice? = nil,
        model: ClaudeModel = .buildDefault,
        runner: any CommandRunner = ProcessRunner(),
        sessions: ClaudeSessionStore,
        reviewInstructions: @escaping () -> String,
        environment: [String: String]? = nil,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        makeTerminal: @escaping (TerminalLaunch, ClaudePane) -> any ClaudeTerminal = { ClaudeTerminalHost(launch: $0, pane: $1) }
    ) {
        self.ref = ref
        self.detail = detail
        self.config = config
        self.checkout = checkout
        self.model = model
        self.runner = runner
        self.sessions = sessions
        self.reviewInstructions = reviewInstructions
        self.environment = environment
        self.now = now
        self.sleep = sleep
        self.makeTerminal = makeTerminal
        state = config == nil ? .notConfigured : .preparing
    }

    /// worktree を用意して claude を起動する。動いているターミナルがあれば終了してから起動し直す
    func start() async {
        guard let config else {
            state = .notConfigured
            return
        }
        // 始まる前に stop() されていたら何もしない
        guard !Task.isCancelled else { return }
        generation += 1
        let mine = generation

        stopTerminal()
        state = .preparing
        notice = nil
        sessionMayBeMissing = false

        // 同じ worktree で prepare が重ならないように、更新中ならその終了を待つ (結果は世代が変わったので捨てられる)
        await updateTask?.value
        guard isCurrent(mine) else { return }

        var directories: [String] = []
        if !config.checkoutProfiles.isEmpty {
            do {
                if try await !WorktreeManager(config: config, runner: runner).worktreeExists(ref) {
                    // worktree をまだ作っていないので、どのディレクトリをチェックアウトするかを決める
                    guard let checkout else {
                        if isCurrent(mine) { state = .choosingProfile(config.checkoutProfiles(forPRTitle: detail.title)) }
                        return
                    }
                    logChoice(checkout)
                    directories = checkout.directories
                }
            } catch {
                if isCurrent(mine) { state = .failed(error.localizedDescription) }
                return
            }
            guard isCurrent(mine) else { return }
        }
        await prepareAndLaunch(config: config, directories: directories, generation: mine)
    }

    /// 選んだチェックアウトの設定で worktree を作り、claude を起動する
    func chooseProfile(_ choice: CheckoutChoice) async {
        guard let config, case .choosingProfile = state, !isLocked else { return }
        logChoice(choice)
        generation += 1
        let mine = generation
        state = .preparing
        // begin() と同じく pane が持つタスクで行い、stop() で中断・stopAndWait() で待てるようにする
        startTask?.cancel()
        startTask = Task { await prepareAndLaunch(config: config, directories: choice.directories, generation: mine) }
        await waitForStart()
    }

    private func logChoice(_ choice: CheckoutChoice) {
        switch choice {
        case .profile(let profile):
            Log.worktree.info("checkout profile chosen ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) profile=\(profile.name, privacy: .public) directories=\(profile.directories.count, privacy: .public)")
        case .all:
            Log.worktree.info("full checkout chosen ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public)")
        }
    }

    /// stop() や後から始まった起動に追い越されていないか
    private func isCurrent(_ mine: Int) -> Bool {
        !Task.isCancelled && generation == mine
    }

    /// worktree を用意して claude を起動する (start() と chooseProfile(_:) の続き)
    /// - Parameter directories: worktree を作るときにチェックアウトするディレクトリ。空ならすべて
    private func prepareAndLaunch(config: WorkspaceConfig, directories: [String], generation mine: Int) async {
        do {
            let headSHA = detail.headSHA
            _ = try await WorktreeManager(config: config, runner: runner).prepare(ref, headSHA: headSHA, directories: directories)
            worktreeHeadSHA = headSHA
        } catch WorktreeError.dirty {
            // Claude が修正案を試している途中などなので、worktree は消さずにそのまま起動する
            notice = WorktreeError.dirty.localizedDescription
        } catch {
            // stop() で止められた場合は、stop() が決めた状態のままにする
            if isCurrent(mine) { state = .failed(error.localizedDescription) }
            return
        }
        guard isCurrent(mine) else { return }

        var env = await ProcessRunner.resolvedEnvironment(environment)
        // ウィンドウを閉じた後に起動して、同じセッションの claude が 2 つ動かないようにする
        guard isCurrent(mine) else { return }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "ja_JP.UTF-8"

        let record = sessions.record(for: ref, location: config.id)
        let model = record.sessionModel ?? self.model
        let command = ClaudeLauncher.command(
            record: record,
            model: model,
            systemPrompt: ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: reviewInstructions()),
            initialPrompt: ClaudeLauncher.initialPrompt(detail: detail),
            executable: config.claudeExecutable
        )
        let argv = ClaudeLauncher.terminalArgv(config: config, ref: ref, command: command)
        guard let name = argv.first, let executable = ProcessRunner.resolveExecutable(name, path: env["PATH"]) else {
            state = .failed(CommandError.executableNotFound(argv.first ?? "").localizedDescription)
            return
        }

        Log.store.info("claude launched ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) resume=\(record.hasStarted, privacy: .public) executable=\(config.claudeExecutable, privacy: .public) model=\(model.rawValue, privacy: .public)")
        launchedWithResume = record.hasStarted
        launchedAt = now()
        terminal = makeTerminal(TerminalLaunch(executable: executable, args: Array(argv.dropFirst()), environment: env), self)
        sessions.markStarted(ref, location: config.id, model: model)
        state = .running
    }

    /// PR を読み込み直したときに呼ぶ。動いているセッションはそのままで、次の起動 (再接続) から新しい head を使う
    func update(detail: PRDetail) {
        self.detail = detail
    }

    var worktreeIsBehind: Bool {
        state == .running && worktreeHeadSHA != nil && worktreeHeadSHA != detail.headSHA
    }

    /// 動いている Claude はそのままで worktree だけ最新の head に進める。
    /// 会話を切らずに済ませるため terminate しない (ファイルは Claude が次に読むときに新しくなる)。
    /// 再接続・停止・worktree の削除と重ならないよう、実行中でなければ何もせず、結果は世代が変わっていたら捨てる
    func updateWorktree() async {
        guard let config, !isLocked, state == .running, !isUpdatingWorktree else { return }
        isUpdatingWorktree = true
        notice = nil
        let mine = generation
        let headSHA = detail.headSHA
        let task = Task {
            defer { isUpdatingWorktree = false }
            let outcome: Result<Void, any Error>
            do {
                _ = try await WorktreeManager(config: config, runner: runner).prepare(ref, headSHA: headSHA)
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            // stop() / start() に追い越されたら、古い結果で状態を上書きしない
            guard generation == mine, !isLocked else { return }
            switch outcome {
            case .success: worktreeHeadSHA = headSHA
            case .failure(WorktreeError.dirty): notice = WorktreeError.dirty.localizedDescription
            case .failure(let error): notice = error.localizedDescription
            }
        }
        updateTask = task
        await task.value
    }

    /// 呼び出し側のタスクとは別に起動する (ビューの .task がキャンセルされても準備を中断しない)
    func begin() {
        startTask?.cancel()
        startTask = Task { await start() }
    }

    /// worktree の削除中は再接続させない
    var isLocked = false

    /// begin() で始めた起動が終わるまで待つ (テスト用)
    func waitForStart() async {
        await startTask?.value
    }

    /// 切断されたあとに同じセッションに戻る
    func reconnect() async {
        guard !isLocked else { return }
        begin()
        await waitForStart()
    }

    /// `--resume` できなかったときに、新しいセッションで起動し直す
    func startNewSession() async {
        guard !isLocked else { return }
        stopTerminal()
        if let config { sessions.reset(ref, location: config.id) }
        begin()
        await waitForStart()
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

    /// 依頼文を送ってから Enter を送るまでの間隔。
    /// まとめて届いた入力を Claude Code は貼り付けとして扱い、同じ書き込みの中の Enter を改行にしてしまう
    static let submitDelay: Duration = .milliseconds(300)

    /// 書き出しだけを入力して (送信はしない)、続きを利用者が打てるようにターミナルにフォーカスを移す
    func draft(_ text: String) {
        guard let terminal else { return }
        terminal.send(text)
        terminal.focus()
    }

    /// 1 行の依頼文を入力して、少し待ってから Enter で送信する。
    /// 待っている間にターミナルが変わったら (再接続など)、新しいターミナルには Enter を送らない
    func submit(_ prompt: String) async {
        guard let target = terminal else { return }
        target.send(prompt)
        await sleep(Self.submitDelay)
        guard target === terminal else { return }
        target.send("\r")
    }

    /// ウィンドウを閉じたときに呼ぶ。起動の途中なら中断する。
    /// ウィンドウを閉じる以外の経路で呼ばれても戻れるように、「再接続」が出る状態にする
    func stop() {
        generation += 1
        startTask?.cancel()
        startTask = nil
        stopTerminal()
        switch state {
        case .preparing, .choosingProfile, .running: state = .exited(nil)
        case .notConfigured, .exited, .failed: break
        }
    }

    /// stop() してから、進行中の起動 (worktree の準備など) が終わるまで待つ。
    /// worktree を消す前に呼び、準備と削除が重ならないようにする
    func stopAndWait() async {
        let task = startTask
        let update = updateTask
        stop()
        await task?.value
        await update?.value
    }

    private func stopTerminal() {
        // 終了の通知で状態が変わらないように、先に外してから終了する
        let old = terminal
        terminal = nil
        launchedAt = nil
        old?.terminate()
    }
}
