import Foundation
import Synchronization
import Testing
@testable import Siding

/// 受け取った argv を記録し、決まった結果を返す
final class FakeRunner: CommandRunner {
    let result: CommandResult
    private let received = Mutex<[[String]]>([])

    init(stdout: String, status: Int32 = 0, stderr: String = "") {
        result = CommandResult(status: status, stdout: stdout, stderr: stderr)
    }

    var calls: [[String]] { received.withLock { $0 } }

    func run(_ argv: [String]) async throws -> CommandResult {
        received.withLock { $0.append(argv) }
        return result
    }
}

struct WorktreeManagerTests {
    private let ref = PRRef(owner: "octo", name: "app", number: 12)
    private let sha = "0123456789abcdef0123456789abcdef01234567"

    private func config(setup: String? = nil, location: WorkspaceConfig.Location = .local) -> WorkspaceConfig {
        WorkspaceConfig(
            repository: "octo/app", location: location,
            repositoryPath: "/Users/me/src/it's app", workRoot: "/Users/me/siding work", setupCommand: setup
        )
    }

    @Test func prepareFetchesPullHeadAndCreatesWorktree() async throws {
        let runner = FakeRunner(stdout: "created\n")
        let result = try await WorktreeManager(config: config(), runner: runner).prepare(ref, headSHA: sha)
        #expect(result == .created)
        let argv = try #require(runner.calls.first)
        // スクリプトは中身の変わらない文字列で、パスなどは位置パラメータで渡す
        #expect(argv == ["/bin/sh", "-lc", WorktreeManager.prepareScript, "sh"] + [
            "/Users/me/src/it's app",
            "/Users/me/siding work/octo/app/pr-12",
            "/Users/me/siding work/octo/app/pr-12/worktree",
            "/Users/me/siding work/octo/app/pr-12/worktree/.siding",
            sha,
            "pull/12/head",
            "",
        ])
    }

    @Test func prepareRejectsMalformedSHAWithoutRunningGit() async {
        let runner = FakeRunner(stdout: "created\n")
        await #expect(throws: WorktreeError.self) {
            try await WorktreeManager(config: config(), runner: runner).prepare(ref, headSHA: "--upload-pack=touch x")
        }
        #expect(runner.calls.isEmpty)
    }

    @Test(arguments: [
        "0123456789abcdef0123456789abcdef01234567",  // SHA-1
        "0123456789ABCDEF0123456789ABCDEF01234567",
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",  // SHA-256
    ])
    func isCommitSHAAcceptsHexSHA(_ text: String) {
        #expect(WorktreeManager.isCommitSHA(text))
    }

    @Test(arguments: [
        "",
        "--upload-pack=touch x",
        "0123456789abcdef",  // 短縮形
        "0123456789abcdef0123456789abcdef0123456789abcdef",  // 40 と 64 の間
        "g123456789abcdef0123456789abcdef01234567",
        "0123456789abcdef0123456789abcdef0123456\n",
        "-123456789abcdef0123456789abcdef01234567",
        // isHexDigit は全角の 16 進数も true にするので、isASCII で弾く
        "０123456789abcdef0123456789abcdef01234567",
        "ａ123456789abcdef0123456789abcdef01234567",
    ])
    func isCommitSHARejectsOthers(_ text: String) {
        #expect(!WorktreeManager.isCommitSHA(text))
    }

    @Test func prepareRunsThroughLocationPrefix() async throws {
        let runner = FakeRunner(stdout: "up-to-date\n")
        let location = WorkspaceConfig.Location.kubernetes(context: "c", namespace: "n", pod: "p-0", container: nil)
        _ = try await WorktreeManager(config: config(location: location), runner: runner).prepare(ref, headSHA: sha)
        let argv = try #require(runner.calls.first)
        #expect(argv.first == "kubectl")
        #expect(argv.contains("-i"))
        #expect(!argv.contains("-it"))
    }

    @Test func prepareRunsSetupCommandOnlyWhenCreating() throws {
        let arguments = WorktreeManager.prepareArguments(config: config(setup: "pnpm install"), ref: ref, headSHA: sha)
        #expect(arguments.last == "pnpm install")
        // setup は worktree add と created の出力の間にだけある
        let script = WorktreeManager.prepareScript
        let add = try #require(script.range(of: "worktree add --detach"))
        let setup = try #require(script.range(of: #"sh -c "$setup""#))
        let created = try #require(script.range(of: "echo created"))
        #expect(add.upperBound <= setup.lowerBound)
        #expect(setup.upperBound <= created.lowerBound)
        #expect(script.components(separatedBy: "$setup").count == 3)

        #expect(WorktreeManager.prepareArguments(config: config(), ref: ref, headSHA: sha).last == "")
    }

    @Test func prepareReportsUpToDateAndUpdated() async throws {
        let upToDate = try await WorktreeManager(config: config(), runner: FakeRunner(stdout: "up-to-date\n")).prepare(ref, headSHA: sha)
        #expect(upToDate == .upToDate)
        // git の出力が混じっても最後の行で判定する
        let updated = try await WorktreeManager(config: config(), runner: FakeRunner(stdout: "HEAD is now at 0123\nupdated\n")).prepare(ref, headSHA: sha)
        #expect(updated == .updated)
    }

    @Test func dirtyWorktreeIsNotCheckedOut() async {
        await #expect(throws: WorktreeError.dirty) {
            try await WorktreeManager(config: config(), runner: FakeRunner(stdout: "dirty\n")).prepare(ref, headSHA: sha)
        }
    }

    @Test func failureCarriesStderr() async {
        let runner = FakeRunner(stdout: "", status: 128, stderr: "fatal: couldn't find remote ref pull/12/head\n")
        await #expect(throws: WorktreeError.failed("fatal: couldn't find remote ref pull/12/head")) {
            try await WorktreeManager(config: config(), runner: runner).prepare(ref, headSHA: sha)
        }
    }

    // MARK: - 実際の git で通す

    /// 一時ディレクトリに origin (bare、refs/pull/1/head を持つ) と、それを clone したリポジトリを作る
    private struct GitFixture {
        let root: URL
        let runner: ProcessRunner
        var origin: String { root.appending(path: "origin.git").path }
        var source: String { root.appending(path: "source").path }
        var repo: String { root.appending(path: "repo").path }
        var workRoot: String { root.appending(path: "work root").path }

        init() async throws {
            // パスに空白と ' を含めて、クォートが壊れないことも確かめる
            root = FileManager.default.temporaryDirectory.appending(path: "siding it's \(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var env = ProcessInfo.processInfo.environment
            // 利用者の git の設定 (署名など) に左右されないようにする
            env["GIT_CONFIG_GLOBAL"] = "/dev/null"
            env["GIT_CONFIG_NOSYSTEM"] = "1"
            env["GIT_AUTHOR_NAME"] = "t"
            env["GIT_AUTHOR_EMAIL"] = "t@example.com"
            env["GIT_COMMITTER_NAME"] = "t"
            env["GIT_COMMITTER_EMAIL"] = "t@example.com"
            runner = ProcessRunner(environment: env)
            try await sh("""
            git init -q --bare -b main \(q(origin))
            git init -q -b main \(q(source))
            cd \(q(source))
            echo a > a.txt && git add a.txt && git commit -q -m a
            git remote add origin \(q(origin))
            git push -q origin main
            echo b > b.txt && git add b.txt && git commit -q -m b
            git push -q origin HEAD:refs/pull/1/head
            git clone -q \(q(origin)) \(q(repo))
            """)
        }

        /// シングルクォートで囲む。中の `'` は `'\\''` にする
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

        @discardableResult
        func sh(_ script: String) async throws -> String {
            let result = try await runner.run(["/bin/sh", "-c", "set -e\n" + script])
            guard result.status == 0 else { throw ExecutorError.failed(argv: ["sh"], result: result) }
            return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// source に新しいコミットを作って PR の head として push し、その SHA を返す
        func pushNewHead(_ file: String) async throws -> String {
            try await sh("""
            cd \(q(source))
            echo \(file) > \(file) && git add \(file) && git commit -q -m \(file)
            git push -q -f origin HEAD:refs/pull/1/head
            git rev-parse HEAD
            """)
        }

        var config: WorkspaceConfig {
            WorkspaceConfig(repository: "octo/app", location: .local, repositoryPath: repo, workRoot: workRoot, setupCommand: "touch setup-ran")
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func createsAndUpdatesRealWorktree() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let worktree = fixture.config.worktreePath(ref)
        let head1 = try await fixture.sh("git -C \(fixture.q(fixture.source)) rev-parse HEAD")
        let branchBefore = try await fixture.sh("git -C \(fixture.q(fixture.repo)) rev-parse --abbrev-ref HEAD")

        #expect(try await manager.prepare(ref, headSHA: head1) == .created)
        #expect(FileManager.default.fileExists(atPath: worktree + "/b.txt"))
        #expect(FileManager.default.fileExists(atPath: worktree + "/setup-ran"))
        // 指摘ファイルの置き場所は git から見えない
        try "{}".write(toFile: fixture.config.findingsPath(ref), atomically: true, encoding: .utf8)
        #expect(try await !fixture.sh("git -C \(fixture.q(worktree)) status --porcelain --untracked-files=all").contains(".siding"))
        #expect(try await manager.prepare(ref, headSHA: head1) == .upToDate)

        // head が進んだら移動する
        let head2 = try await fixture.pushNewHead("c.txt")
        #expect(try await manager.prepare(ref, headSHA: head2) == .updated)
        #expect(try await fixture.sh("git -C \(fixture.q(worktree)) rev-parse HEAD") == head2)

        // 作業中の変更があれば動かさない
        try "changed".write(toFile: worktree + "/a.txt", atomically: true, encoding: .utf8)
        let head3 = try await fixture.pushNewHead("d.txt")
        await #expect(throws: WorktreeError.dirty) { try await manager.prepare(ref, headSHA: head3) }
        #expect(try await fixture.sh("git -C \(fixture.q(worktree)) rev-parse HEAD") == head2)

        // 利用者のチェックアウトのブランチは変わらない
        #expect(try await fixture.sh("git -C \(fixture.q(fixture.repo)) rev-parse --abbrev-ref HEAD") == branchBefore)
    }

    @Test func recreatesWorktreeDeletedFromDisk() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let head = try await fixture.sh("git -C \(fixture.q(fixture.source)) rev-parse HEAD")
        #expect(try await manager.prepare(ref, headSHA: head) == .created)

        // git worktree remove を使わずにディレクトリごと消されても、作り直せる
        try FileManager.default.removeItem(atPath: fixture.config.prDirectory(ref))
        #expect(try await manager.prepare(ref, headSHA: head) == .created)

        // .siding だけ消されても、次の準備で作り直す
        let siding = fixture.config.worktreePath(ref) + "/.siding"
        try FileManager.default.removeItem(atPath: siding)
        #expect(try await manager.prepare(ref, headSHA: head) == .upToDate)
        #expect(try String(contentsOfFile: siding + "/.gitignore", encoding: .utf8) == "*\n")
    }

    @Test func removeDeletesWorktreeAndPRDirectory() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let head = try await fixture.sh("git -C \(fixture.q(fixture.source)) rev-parse HEAD")
        _ = try await manager.prepare(ref, headSHA: head)
        try "{}".write(toFile: fixture.config.findingsPath(ref), atomically: true, encoding: .utf8)

        try await manager.remove(ref)
        #expect(!FileManager.default.fileExists(atPath: fixture.config.prDirectory(ref)))
        let list = try await fixture.sh("git -C \(fixture.q(fixture.repo)) worktree list --porcelain")
        #expect(!list.contains("pr-1"))
    }
}
