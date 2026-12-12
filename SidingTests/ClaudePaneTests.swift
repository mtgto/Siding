import Foundation
import Synchronization
import Testing
@testable import Siding

/// 起動されたターミナルの代わり
final class FakeTerminal: ClaudeTerminal {
    let launch: TerminalLaunch
    var sent: [String] = []
    var terminated = false
    var focusCount = 0

    init(launch: TerminalLaunch) {
        self.launch = launch
    }

    func send(_ text: String) { sent.append(text) }
    func focus() { focusCount += 1 }
    func terminate() { terminated = true }
}

struct ClaudePaneTests {
    private let ref = PRRef(owner: "octo", name: "app", number: 12)
    private let detail = PRDetail(
        title: "T", bodyHTML: "", authorLogin: nil,
        htmlURL: URL(string: "https://github.com/octo/app/pull/12")!,
        baseRef: "main", headRef: "topic", baseSHA: String(repeating: "a", count: 40), headSHA: String(repeating: "b", count: 40), isDraft: false
    )
    private let config = WorkspaceConfig(repository: "octo/app", location: .local, repositoryPath: "/src/app", workRoot: "/w", setupCommand: nil)

    private func makeSessions() -> ClaudeSessionStore {
        let suite = "ClaudePaneTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ClaudeSessionStore(defaults: defaults)
    }

    /// テスト用の pane。起動したターミナルを `terminals` に積む
    private final class Harness {
        var terminals: [FakeTerminal] = []
        var now = Date(timeIntervalSince1970: 1000)
        /// submit() の待ち時間の代わりに呼ぶ
        var onSleep: () async -> Void = {}
        let sessions: ClaudeSessionStore
        let runner: any CommandRunner
        let pane: ClaudePane

        init(ref: PRRef, detail: PRDetail, config: WorkspaceConfig?, checkout: CheckoutChoice? = nil, model: ClaudeModel = .buildDefault, runner: any CommandRunner, sessions: ClaudeSessionStore) {
            self.sessions = sessions
            self.runner = runner
            var terminals: (FakeTerminal) -> Void = { _ in }
            var clock: () -> Date = { Date() }
            var sleeper: () async -> Void = {}
            pane = ClaudePane(
                ref: ref, detail: detail, config: config, checkout: checkout, model: model,
                runner: runner, sessions: sessions, reviewInstructions: { "- PR 本文を確かめる" },
                environment: ["PATH": "/usr/bin:/bin"],
                now: { clock() },
                sleep: { _ in await sleeper() },
                makeTerminal: { launch, _ in
                    let terminal = FakeTerminal(launch: launch)
                    terminals(terminal)
                    return terminal
                }
            )
            terminals = { [unowned self] in self.terminals.append($0) }
            clock = { [unowned self] in self.now }
            sleeper = { [unowned self] in await self.onSleep() }
        }
    }

    private func harness(config: WorkspaceConfig?, checkout: CheckoutChoice? = nil, runner: any CommandRunner, sessions: ClaudeSessionStore? = nil) -> Harness {
        Harness(ref: ref, detail: detail, config: config, checkout: checkout, runner: runner, sessions: sessions ?? makeSessions())
    }

    private func harness(config: WorkspaceConfig?, model: ClaudeModel = .buildDefault, stdout: String = "created\n", status: Int32 = 0, stderr: String = "", sessions: ClaudeSessionStore? = nil) -> Harness {
        Harness(
            ref: ref, detail: detail, config: config, model: model,
            runner: FakeRunner(stdout: stdout, status: status, stderr: stderr),
            sessions: sessions ?? makeSessions()
        )
    }

    @Test func notConfiguredWithoutConfig() async {
        let h = harness(config: nil)
        await h.pane.start()
        #expect(h.pane.state == .notConfigured)
        #expect(h.terminals.isEmpty)
    }

    @Test func firstStartPreparesWorktreeAndLaunchesNewSession() async throws {
        let h = harness(config: config, model: .opus)
        await h.pane.start()
        #expect(h.pane.state == .running)
        let launch = try #require(h.terminals.first?.launch)
        #expect(launch.executable == "/bin/sh")
        try #require(launch.args.count == 12)
        #expect(Array(launch.args.prefix(5)) == ["-lc", ClaudeLauncher.terminalScript, "sh", "/w/octo/app/pr-12/worktree", "claude"])
        #expect(Array(launch.args[5...7]) == ["--model", "opus", "--session-id"])
        #expect(try #require(launch.args.last).hasPrefix("https://github.com/octo/app/pull/12 をレビューして"))
        #expect(launch.environment["PATH"] == "/usr/bin:/bin")
        #expect(launch.environment["TERM"] == "xterm-256color")
        #expect(h.sessions.record(for: ref, location: config.id).hasStarted)
        #expect(h.sessions.sessionModel(for: ref, location: config.id) == .opus)
    }

    @Test func resumeUsesModelTheSessionStartedWith() async throws {
        // 同じ PR と置き場所を別のモデルを選んで開き直しても、最初に起動したときのモデルで再開する
        let sessions = makeSessions()
        let first = harness(config: config, model: .fable, sessions: sessions)
        await first.pane.start()
        let second = harness(config: config, model: .haiku, stdout: "up-to-date\n", sessions: sessions)
        await second.pane.start()
        let args = try #require(second.terminals.first?.launch.args)
        #expect(args.contains("--resume"))
        let model = try #require(args.firstIndex(of: "--model"))
        #expect(args[model + 1] == "fable")
    }

    @Test func configuredClaudePathIsLaunched() async throws {
        var config = config
        config.claudePath = "/home/me/.local/bin/claude"
        let h = harness(config: config)
        await h.pane.start()
        let args = try #require(h.terminals.first?.launch.args)
        #expect(args[4] == "/home/me/.local/bin/claude")
    }

    @Test func secondStartResumes() async throws {
        let sessions = makeSessions()
        sessions.markStarted(ref, location: config.id, model: .buildDefault)
        let h = harness(config: config, sessions: sessions)
        await h.pane.start()
        let args = try #require(h.terminals.first?.launch.args)
        let resume = try #require(args.firstIndex(of: "--resume"))
        #expect(args[resume + 1] == sessions.record(for: ref, location: config.id).sessionID.uuidString.lowercased())
        #expect(!args.contains { $0.contains("をレビューして") })
        // 再開でもシステムプロンプトを渡し直すので、設定したレビューの観点が届く
        #expect(args.contains { $0.contains("### 観点\n- PR 本文を確かめる") })
    }

    @Test func dirtyWorktreeStillLaunchesWithNotice() async {
        let h = harness(config: config, stdout: "dirty\n")
        await h.pane.start()
        #expect(h.pane.state == .running)
        #expect(h.terminals.count == 1)
        #expect(h.pane.notice != nil)
    }

    @Test func startRemembersWorktreeHead() async {
        let h = harness(config: config, stdout: "up-to-date\n")
        #expect(h.pane.worktreeHeadSHA == nil)
        await h.pane.start()
        #expect(h.pane.worktreeHeadSHA == String(repeating: "b", count: 40))
        #expect(!h.pane.worktreeIsBehind)
    }

    @Test func startDirtyDoesNotRememberHead() async {
        let h = harness(config: config, stdout: "dirty\n")
        await h.pane.start()
        #expect(h.pane.worktreeHeadSHA == nil)
    }

    @Test func updateWorktreeAdvancesWithoutRestarting() async throws {
        let h = harness(config: config, stdout: "updated\n")
        await h.pane.start()
        let terminal = try #require(h.terminals.first)
        h.pane.update(detail: PRDetail(
            title: "T", bodyHTML: "", authorLogin: nil, htmlURL: detail.htmlURL,
            baseRef: "main", headRef: "topic", baseSHA: String(repeating: "a", count: 40), headSHA: String(repeating: "c", count: 40), isDraft: false))
        #expect(h.pane.worktreeIsBehind)
        await h.pane.updateWorktree()
        #expect(h.pane.worktreeHeadSHA == String(repeating: "c", count: 40))
        #expect(!h.pane.worktreeIsBehind)
        #expect(!h.pane.isUpdatingWorktree)
        #expect(!terminal.terminated)
        #expect(h.terminals.count == 1)
        #expect(h.pane.state == .running)
    }

    @Test func updateWorktreeDirtyKeepsOldHeadAndNotices() async throws {
        let runner = SequenceRunner(stdouts: ["created\n", "dirty\n"])
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        h.pane.update(detail: PRDetail(
            title: "T", bodyHTML: "", authorLogin: nil, htmlURL: detail.htmlURL,
            baseRef: "main", headRef: "topic", baseSHA: String(repeating: "a", count: 40), headSHA: String(repeating: "c", count: 40), isDraft: false))
        await h.pane.updateWorktree()
        #expect(h.pane.worktreeHeadSHA == String(repeating: "b", count: 40))
        #expect(h.pane.worktreeIsBehind)
        #expect(h.pane.notice == WorktreeError.dirty.localizedDescription)
        #expect(h.terminals.first?.terminated == false)
    }

    @Test func updateWorktreeFailureShowsMessage() async {
        let runner = SequenceRunner(stdouts: ["created\n", ""], statuses: [0, 1], stderrs: ["", "boom"])
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        await h.pane.updateWorktree()
        #expect(h.pane.notice == "boom")
    }

    private func newerDetail() -> PRDetail {
        PRDetail(
            title: "T", bodyHTML: "", authorLogin: nil, htmlURL: detail.htmlURL,
            baseRef: "main", headRef: "topic", baseSHA: String(repeating: "a", count: 40), headSHA: String(repeating: "c", count: 40), isDraft: false)
    }

    @Test func updateResultIsDiscardedAfterStopDuringUpdate() async throws {
        let runner = LateGatedRunner()
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        h.pane.update(detail: newerDetail())
        let updating = Task { await h.pane.updateWorktree() }
        await runner.waitUntilGated()
        h.pane.stop()
        runner.release()
        await updating.value
        #expect(h.pane.worktreeHeadSHA == String(repeating: "b", count: 40))
        #expect(h.pane.notice == nil)
        #expect(!h.pane.isUpdatingWorktree)
    }

    @Test func updateWorktreeDoesNothingWhileLocked() async {
        let runner = SequenceRunner(stdouts: ["created\n"])
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        h.pane.update(detail: newerDetail())
        h.pane.isLocked = true
        await h.pane.updateWorktree()
        #expect(h.pane.worktreeHeadSHA == String(repeating: "b", count: 40))
        #expect(!h.pane.isUpdatingWorktree)
    }

    @Test func updateWorktreeDoesNothingUnlessRunning() async {
        let h = harness(config: config, stdout: "created\n")
        await h.pane.updateWorktree()
        #expect(h.pane.worktreeHeadSHA == nil)
    }

    @Test func startWaitsForInFlightUpdateInsteadOfOverlapping() async throws {
        let runner = LateGatedRunner()
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        h.pane.update(detail: newerDetail())
        let updating = Task { await h.pane.updateWorktree() }
        await runner.waitUntilGated()
        let restarting = Task { await h.pane.start() }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(runner.callCount == 2)
        runner.release()
        await updating.value
        await restarting.value
        #expect(runner.callCount == 3)
        #expect(runner.maxInFlight == 1)
        #expect(h.pane.worktreeHeadSHA == String(repeating: "c", count: 40))
        #expect(h.pane.state == .running)
    }

    @Test func prepareFailureIsShownWithoutLaunching() async {
        let h = harness(config: config, stdout: "", status: 1, stderr: "error: Unable to connect to the server")
        await h.pane.start()
        #expect(h.pane.state == .failed("error: Unable to connect to the server"))
        #expect(h.terminals.isEmpty)
    }

    @Test func missingExecutableFails() async {
        let k8s = WorkspaceConfig(
            repository: "octo/app", location: .kubernetes(context: "c", namespace: "n", pod: "p", container: nil),
            repositoryPath: "/app", workRoot: "/w", setupCommand: nil
        )
        // FakeRunner なので worktree の準備は成功するが、PATH (/usr/bin:/bin) に kubectl はない
        let h = harness(config: k8s, stdout: "up-to-date\n")
        await h.pane.start()
        guard case .failed(let message) = h.pane.state else {
            Issue.record("state is \(h.pane.state)")
            return
        }
        #expect(message.contains("kubectl"))
    }

    @Test func quickFailureAfterResumeOffersNewSession() async throws {
        let sessions = makeSessions()
        sessions.markStarted(ref, location: config.id, model: .opus)
        let oldID = sessions.record(for: ref, location: config.id).sessionID
        let h = harness(config: config, model: .haiku, stdout: "up-to-date\n", sessions: sessions)
        await h.pane.start()
        h.now += 2
        h.pane.processTerminated(h.terminals[0], exitCode: 1)
        #expect(h.pane.state == .exited(1))
        #expect(h.pane.sessionMayBeMissing)

        await h.pane.startNewSession()
        #expect(sessions.record(for: ref, location: config.id).sessionID != oldID)
        let args = try #require(h.terminals.last?.launch.args)
        #expect(args.contains("--session-id"))
        // 新しいセッションも前のセッションのモデルで始める
        let model = try #require(args.firstIndex(of: "--model"))
        #expect(args[model + 1] == "opus")
        #expect(h.pane.state == .running)
        #expect(!h.pane.sessionMayBeMissing)
    }

    @Test func laterDisconnectOnlyOffersReconnect() async throws {
        let sessions = makeSessions()
        sessions.markStarted(ref, location: config.id, model: .buildDefault)
        let h = harness(config: config, stdout: "up-to-date\n", sessions: sessions)
        await h.pane.start()
        h.now += 60
        h.pane.processTerminated(h.terminals[0], exitCode: 137)
        #expect(h.pane.state == .exited(137))
        #expect(!h.pane.sessionMayBeMissing)

        await h.pane.reconnect()
        #expect(h.terminals.count == 2)
        #expect(h.terminals[0].terminated)
        #expect(try #require(h.terminals.last?.launch.args).contains("--resume"))
    }

    @Test func quickFailureOfNewSessionDoesNotOfferNewSession() async {
        let h = harness(config: config)
        await h.pane.start()
        h.pane.processTerminated(h.terminals[0], exitCode: 1)
        #expect(!h.pane.sessionMayBeMissing)
    }

    @Test func oldTerminalExitAfterReconnectIsIgnored() async {
        let h = harness(config: config, stdout: "up-to-date\n")
        await h.pane.start()
        await h.pane.reconnect()
        // 終了させた古いターミナルの通知が後から届いても、新しいセッションは実行中のまま
        h.pane.processTerminated(h.terminals[0], exitCode: 143)
        #expect(h.pane.state == .running)
        h.pane.processTerminated(h.terminals[1], exitCode: 0)
        #expect(h.pane.state == .exited(0))
    }

    @Test func stopTerminatesTerminal() async throws {
        let h = harness(config: config)
        await h.pane.start()
        h.pane.stop()
        let terminal = try #require(h.terminals.first)
        #expect(terminal.terminated)
    }

    @Test func draftTypesWithoutEnterAndFocuses() async throws {
        let h = harness(config: config)
        await h.pane.start()
        h.pane.draft("指摘 f1 について: ")
        let terminal = try #require(h.terminals.first)
        #expect(terminal.sent == ["指摘 f1 について: "])
        #expect(terminal.focusCount == 1)
    }

    @Test func submitSendsEnterSeparatelyAfterPrompt() async throws {
        let h = harness(config: config)
        await h.pane.start()
        let terminal = try #require(h.terminals.first)
        h.onSleep = { #expect(terminal.sent == ["依頼文"]) }
        await h.pane.submit("依頼文")
        #expect(terminal.sent == ["依頼文", "\r"])
    }

    @Test func submitDoesNotSendEnterToReplacedTerminal() async throws {
        let h = harness(config: config)
        await h.pane.start()
        let first = try #require(h.terminals.first)
        h.onSleep = { await h.pane.reconnect() }
        await h.pane.submit("依頼文")
        #expect(first.sent == ["依頼文"])
        #expect(h.terminals.count == 2)
        #expect(h.terminals[1].sent.isEmpty)
    }

    @Test func stopShowsReconnect() async {
        let h = harness(config: config)
        await h.pane.start()
        h.pane.stop()
        // どの経路で止まっても「再接続」が出る状態にする
        #expect(h.pane.state == .exited(nil))
        #expect(h.pane.terminal == nil)
    }

    @Test func reconnectUsesLatestHead() async throws {
        let runner = FakeRunner(stdout: "up-to-date\n")
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        let newer = PRDetail(
            title: "T", bodyHTML: "", authorLogin: nil, htmlURL: detail.htmlURL,
            baseRef: "main", headRef: "topic", baseSHA: String(repeating: "a", count: 40), headSHA: String(repeating: "c", count: 40), isDraft: false
        )
        h.pane.update(detail: newer)
        await h.pane.reconnect()
        let args = try #require(runner.calls.last)
        #expect(args.contains(String(repeating: "c", count: 40)))
        #expect(!args.contains(String(repeating: "b", count: 40)))
    }

    @Test func beginIsNotCancelledWithCaller() async {
        let h = harness(config: config, runner: SlowRunner(stdout: "created\n"))
        let caller = Task { h.pane.begin() }
        await caller.value
        caller.cancel()
        await h.pane.waitForStart()
        #expect(h.pane.state == .running)
        #expect(h.terminals.count == 1)
    }

    @Test func stopWhilePreparingLaunchesNothing() async {
        let h = harness(config: config, runner: SlowRunner(stdout: "created\n"))
        h.pane.begin()
        h.pane.stop()
        await h.pane.waitForStart()
        #expect(h.terminals.isEmpty)
        #expect(h.pane.state == .exited(nil))
    }

    // MARK: - チェックアウトの設定

    private let profiles = [
        WorkspaceConfig.CheckoutProfile(id: UUID(), name: "web", directories: ["apps/web", "lib/my lib"]),
        WorkspaceConfig.CheckoutProfile(id: UUID(), name: "docs", directories: ["docs"]),
    ]

    private var profileConfig: WorkspaceConfig {
        WorkspaceConfig(repository: "octo/app", location: .local, repositoryPath: "/src/app", workRoot: "/w", setupCommand: nil, checkoutProfiles: profiles)
    }

    /// prepare に渡すはずの位置パラメータ
    private func prepareArguments(directories: [String]) -> [String] {
        WorktreeManager.prepareArguments(config: profileConfig, ref: ref, headSHA: detail.headSHA, directories: directories)
    }

    /// local の argv (`/bin/sh -lc <スクリプト> sh <引数>...`) からスクリプトの位置パラメータを取り出す
    private func scriptArguments(_ argv: [String]) -> [String] {
        Array(argv.dropFirst(4))
    }

    @Test func missingWorktreeWithProfilesAsksThenLaunchesWithChosenProfile() async throws {
        let runner = SequenceRunner(stdouts: ["missing\n", "created\n"])
        let h = harness(config: profileConfig, runner: runner)
        await h.pane.start()
        #expect(h.pane.state == .choosingProfile(profiles))
        #expect(h.terminals.isEmpty)
        #expect(runner.calls.count == 1)

        await h.pane.chooseProfile(.profile(profiles[0]))
        #expect(h.pane.state == .running)
        #expect(h.terminals.count == 1)
        #expect(h.pane.worktreeHeadSHA == String(repeating: "b", count: 40))
        // 選んだ設定のディレクトリで worktree を作る
        let prepare = try #require(runner.calls.last)
        #expect(prepare.contains(WorktreeManager.prepareScript))
        #expect(scriptArguments(prepare) == prepareArguments(directories: ["apps/web", "lib/my lib"]))
    }

    @Test func choosingNoProfileChecksOutEverything() async throws {
        let runner = SequenceRunner(stdouts: ["missing\n", "created\n"])
        let h = harness(config: profileConfig, runner: runner)
        await h.pane.start()
        await h.pane.chooseProfile(.all)
        #expect(h.pane.state == .running)
        #expect(scriptArguments(try #require(runner.calls.last)) == prepareArguments(directories: []))
    }

    @Test func checkoutChosenWithLocationCreatesWithoutAsking() async throws {
        let runner = SequenceRunner(stdouts: ["missing\n", "created\n"])
        let h = harness(config: profileConfig, checkout: .profile(profiles[1]), runner: runner)
        await h.pane.start()
        #expect(h.pane.state == .running)
        #expect(runner.calls.count == 2)
        #expect(scriptArguments(try #require(runner.calls.last)) == prepareArguments(directories: ["docs"]))
    }

    @Test func checkoutChosenWithLocationIsIgnoredForExistingWorktree() async throws {
        let runner = SequenceRunner(stdouts: ["exists\n", "up-to-date\n"])
        let h = harness(config: profileConfig, checkout: .profile(profiles[1]), runner: runner)
        await h.pane.start()
        #expect(h.pane.state == .running)
        #expect(scriptArguments(try #require(runner.calls.last)) == prepareArguments(directories: []))
    }

    @Test func existingWorktreeLaunchesWithoutAsking() async throws {
        let runner = SequenceRunner(stdouts: ["exists\n", "up-to-date\n"])
        let h = harness(config: profileConfig, runner: runner)
        await h.pane.start()
        #expect(h.pane.state == .running)
        #expect(runner.calls.count == 2)
        #expect(try #require(runner.calls.first).contains(WorktreeManager.existsScript))
        // 作ったときの範囲のまま進めるので、ディレクトリは渡さない
        #expect(scriptArguments(try #require(runner.calls.last)) == prepareArguments(directories: []))
    }

    @Test func noProfilesCreatesWithoutAsking() async throws {
        let runner = SequenceRunner(stdouts: ["created\n"])
        let h = harness(config: config, runner: runner)
        await h.pane.start()
        #expect(h.pane.state == .running)
        #expect(runner.calls.count == 1)
        #expect(try #require(runner.calls.first).contains(WorktreeManager.prepareScript))
    }

    @Test func worktreeCheckFailureIsShown() async {
        let runner = SequenceRunner(stdouts: [""], statuses: [1], stderrs: ["error: unable to upgrade connection"])
        let h = harness(config: profileConfig, runner: runner)
        await h.pane.start()
        #expect(h.pane.state == .failed("error: unable to upgrade connection"))
    }

    @Test func stopWhileChoosingShowsReconnectAndIgnoresLateChoice() async {
        let runner = SequenceRunner(stdouts: ["missing\n", "created\n"])
        let h = harness(config: profileConfig, runner: runner)
        await h.pane.start()
        h.pane.stop()
        #expect(h.pane.state == .exited(nil))
        await h.pane.chooseProfile(.profile(profiles[0]))
        #expect(h.pane.state == .exited(nil))
        #expect(h.terminals.isEmpty)
        #expect(runner.calls.count == 1)
    }

    @Test func stopAndWaitWaitsForPrepareAfterChoosing() async {
        let runner = LateGatedRunner(firstStdout: "missing\n")
        let h = harness(config: profileConfig, runner: runner)
        await h.pane.start()
        let choosing = Task { await h.pane.chooseProfile(.profile(profiles[0])) }
        await runner.waitUntilGated()
        let returned = Flag()
        let waiter = Task {
            await h.pane.stopAndWait()
            returned.set()
        }
        try? await Task.sleep(for: .milliseconds(100))
        // worktree の作成が終わるまでは削除に進ませない
        #expect(!returned.value)
        runner.release()
        await waiter.value
        await choosing.value
        #expect(h.terminals.isEmpty)
        #expect(h.pane.state == .exited(nil))
    }

    @Test func stopAndWaitWaitsForInFlightPrepare() async {
        let runner = GatedRunner()
        let h = harness(config: config, runner: runner)
        h.pane.begin()
        await runner.waitUntilStarted()
        let returned = Flag()
        let waiter = Task {
            await h.pane.stopAndWait()
            returned.set()
        }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!returned.value)
        runner.release()
        await waiter.value
        #expect(returned.value)
        #expect(h.terminals.isEmpty)
        #expect(h.pane.state == .exited(nil))
    }
}

final class Flag {
    private(set) var value = false
    func set() { value = true }
}

/// release() されるまで返らない。キャンセルされても返らない (プロセスが止まらない隙間を再現する)
final class GatedRunner: CommandRunner {
    private struct State {
        var continuation: CheckedContinuation<Void, Never>?
        var started = false
        var released = false
    }
    private let state = Mutex(State())

    func run(_ argv: [String]) async throws -> CommandResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { state -> Bool in
                state.started = true
                if state.released { return true }
                state.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return CommandResult(status: 0, stdout: "created\n", stderr: "")
    }

    func waitUntilStarted() async {
        while !state.withLock({ $0.started }) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func release() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume()
    }
}

/// 少し待ってから決まった結果を返す。キャンセルされても結果は返す (プロセスが終わるまでの隙間を再現する)
final class SlowRunner: CommandRunner {
    let result: CommandResult

    init(stdout: String) {
        result = CommandResult(status: 0, stdout: stdout, stderr: "")
    }

    func run(_ argv: [String]) async throws -> CommandResult {
        try? await Task.sleep(for: .milliseconds(100))
        return result
    }
}

/// 呼ばれるたびに、決められた順の結果を返す runner。受け取った argv も記録する
final class SequenceRunner: CommandRunner {
    private let results: [CommandResult]
    private let index = Mutex(0)
    private let received = Mutex<[[String]]>([])

    var calls: [[String]] { received.withLock { $0 } }

    init(stdouts: [String], statuses: [Int32]? = nil, stderrs: [String]? = nil) {
        results = stdouts.enumerated().map {
            CommandResult(status: statuses?[$0.offset] ?? 0, stdout: $0.element, stderr: stderrs?[$0.offset] ?? "")
        }
    }

    func run(_ argv: [String]) async throws -> CommandResult {
        received.withLock { $0.append(argv) }
        let i = index.withLock { value -> Int in defer { value += 1 }; return value }
        return results[min(i, results.count - 1)]
    }
}

/// 1 回目はすぐ返し、2 回目以降は release() されるまで返らない。同時に動いた数も数える
final class LateGatedRunner: CommandRunner {
    /// 1 回目に返す出力
    private let firstStdout: String

    init(firstStdout: String = "updated\n") {
        self.firstStdout = firstStdout
    }

    private struct State {
        var calls = 0
        var inFlight = 0
        var maxInFlight = 0
        var released = false
        var continuations: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    var callCount: Int { state.withLock { $0.calls } }
    var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    func run(_ argv: [String]) async throws -> CommandResult {
        let gated = state.withLock { state -> Bool in
            state.calls += 1
            state.inFlight += 1
            state.maxInFlight = max(state.maxInFlight, state.inFlight)
            return state.calls > 1
        }
        if gated {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.released { return true }
                    state.continuations.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        state.withLock { $0.inFlight -= 1 }
        return CommandResult(status: 0, stdout: gated ? "updated\n" : firstStdout, stderr: "")
    }

    func waitUntilGated() async {
        while callCount < 2 { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func release() {
        let pending = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.released = true
            defer { state.continuations = [] }
            return state.continuations
        }
        pending.forEach { $0.resume() }
    }
}
