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

    /// `prepareScript` の argv。チェックアウトするディレクトリは決まった位置パラメータのあとに並ぶ
    private func prepareArgv(directories: [String] = []) -> [String] {
        // スクリプトは中身の変わらない文字列で、パスなどは位置パラメータで渡す
        ["/bin/sh", "-lc", WorktreeManager.prepareScript, "sh"] + [
            "/Users/me/src/it's app",
            "/Users/me/siding work/octo/app/pr-12",
            "/Users/me/siding work/octo/app/pr-12/worktree",
            "/Users/me/siding work/octo/app/pr-12/worktree/.siding",
            sha,
            "pull/12/head",
            "",
            "",
        ] + directories
    }

    @Test func prepareFetchesPullHeadAndCreatesWorktree() async throws {
        let runner = FakeRunner(stdout: "created\n")
        let result = try await WorktreeManager(config: config(), runner: runner).prepare(ref, headSHA: sha)
        #expect(result == .created)
        #expect(runner.calls == [prepareArgv()])
    }

    @Test func preparePassesDirectoriesAfterFixedArguments() async throws {
        let runner = FakeRunner(stdout: "created\n")
        _ = try await WorktreeManager(config: config(), runner: runner).prepare(ref, headSHA: sha, directories: ["apps/web", "lib/my lib"])
        #expect(runner.calls == [prepareArgv(directories: ["apps/web", "lib/my lib"])])
    }

    @Test func prepareRejectsDirectoryWithNewlineWithoutRunningGit() async {
        let runner = FakeRunner(stdout: "created\n")
        await #expect(throws: WorktreeError.self) {
            try await WorktreeManager(config: config(), runner: runner).prepare(ref, headSHA: sha, directories: ["a", "b\nc"])
        }
        #expect(runner.calls.isEmpty)
    }

    @Test func preparePassesCopyFilesOnePerLine() async throws {
        var config = config()
        config.copyFiles = ["foo/.npmrc", ".npmrc"]
        #expect(WorktreeManager.prepareArguments(config: config, ref: ref, headSHA: sha, directories: ["apps/web"]).suffix(2) == [
            "foo/.npmrc\n.npmrc", "apps/web",
        ])
    }

    @Test(arguments: ["../x", "/abs", "a/../b", "a\nb"])
    func prepareRejectsCopyFileOutsideRepositoryWithoutRunningGit(_ path: String) async {
        var config = config()
        config.copyFiles = ["ok/.npmrc", path]
        let runner = FakeRunner(stdout: "created\n")
        await #expect(throws: WorktreeError.self) {
            try await WorktreeManager(config: config, runner: runner).prepare(ref, headSHA: sha)
        }
        #expect(runner.calls.isEmpty)
    }

    @Test(arguments: [
        ("exists\n", true),
        ("missing\n", false),
        // ログインシェルの起動時の出力が前に混じる
        ("Welcome to the pod\nexists\n", true),
        ("Welcome to the pod\nmissing\n", false),
    ])
    func worktreeExistsReadsLastLine(_ stdout: String, _ expected: Bool) async throws {
        let runner = FakeRunner(stdout: stdout)
        #expect(try await WorktreeManager(config: config(), runner: runner).worktreeExists(ref) == expected)
        #expect(runner.calls == [["/bin/sh", "-lc", WorktreeManager.existsScript, "sh", "/Users/me/siding work/octo/app/pr-12/worktree"]])
    }

    @Test(arguments: ["", "created\n", "exists\nmore\n"])
    func worktreeExistsRejectsUnknownOutput(_ stdout: String) async {
        await #expect(throws: WorktreeError.self) {
            try await WorktreeManager(config: config(), runner: FakeRunner(stdout: stdout)).worktreeExists(ref)
        }
    }

    @Test func worktreeExistsFailureCarriesStderr() async {
        let runner = FakeRunner(stdout: "", status: 1, stderr: "error: unable to upgrade connection\n")
        await #expect(throws: WorktreeError.failed("error: unable to upgrade connection")) {
            try await WorktreeManager(config: config(), runner: runner).worktreeExists(ref)
        }
    }

    @Test func listPullRequestNumbersReadsMarkedLines() async throws {
        // ログインシェルの起動時の出力が前に混じる
        let runner = FakeRunner(stdout: "Welcome to the pod\npr 12\npr 3\npr 12\npr abc\npr 0\ndone\n")
        #expect(try await WorktreeManager(config: config(), runner: runner).listPullRequestNumbers() == [3, 12])
        #expect(runner.calls == [["/bin/sh", "-lc", WorktreeManager.listScript, "sh", "/Users/me/siding work/octo/app"]])
    }

    @Test(arguments: ["", "pr 1\n", "done\npr 1\n"])
    func listPullRequestNumbersRejectsUnfinishedOutput(_ stdout: String) async {
        await #expect(throws: WorktreeError.self) {
            try await WorktreeManager(config: config(), runner: FakeRunner(stdout: stdout)).listPullRequestNumbers()
        }
    }

    @Test func listPullRequestNumbersFailureCarriesStderr() async {
        let runner = FakeRunner(stdout: "", status: 1, stderr: "error: unable to upgrade connection\n")
        await #expect(throws: WorktreeError.failed("error: unable to upgrade connection")) {
            try await WorktreeManager(config: config(), runner: runner).listPullRequestNumbers()
        }
    }

    @Test func listScriptFindsOnlyWorktreesWithGitOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "siding it's \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = WorkspaceConfig(repository: "octo/app", location: .local, repositoryPath: "/unused", workRoot: root.path + "/", setupCommand: nil)
        let manager = WorktreeManager(config: config, runner: ProcessRunner(environment: ProcessInfo.processInfo.environment))
        // 置き場所のディレクトリがまだなければ空
        #expect(try await manager.listPullRequestNumbers() == [])

        let directory = URL(filePath: config.repositoryDirectory)
        func make(_ path: String) throws {
            try FileManager.default.createDirectory(at: directory.appending(path: path), withIntermediateDirectories: true)
        }
        // git worktree の .git はファイル
        try make("pr-1/worktree")
        try Data("gitdir: /x\n".utf8).write(to: directory.appending(path: "pr-1/worktree/.git"))
        try make("pr-12/worktree/.git")
        // 作りかけ、worktree のない PR のディレクトリ、番号でないもの
        try make("pr-2/worktree")
        try make("pr-3")
        try make("pr-x/worktree/.git")
        #expect(try await manager.listPullRequestNumbers() == [1, 12])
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

    @Test(arguments: [(".github", ".github"), ("/.github/", ".github"), ("a/b", "a/b"), (" lib/my lib/ ", "lib/my lib")])
    func normalizedSparseDirectoryIsRelativeToRoot(_ text: String, _ expected: String) {
        #expect(WorktreeManager.normalizedSparseDirectory(text) == expected)
    }

    @Test(arguments: ["", " ", "/", "../x", "a/../b", "a\nb", "./a", "a//b"])
    func normalizedSparseDirectoryRejectsOthers(_ text: String) {
        #expect(WorktreeManager.normalizedSparseDirectory(text) == nil)
    }

    @Test func addSparseCheckoutDirectoryPassesNormalizedDirectoryAndReadsLastLine() async throws {
        // ログインシェルの起動時の出力が前に混じる
        let runner = FakeRunner(stdout: "Welcome to the pod\nnot-sparse\n")
        #expect(try await WorktreeManager(config: config(), runner: runner).addSparseCheckoutDirectory(ref, directory: "/.github/") == .notSparse)
        #expect(runner.calls == [["/bin/sh", "-lc", WorktreeManager.addSparseScript, "sh", "/Users/me/siding work/octo/app/pr-12/worktree", ".github"]])
    }

    @Test func addSparseCheckoutDirectoryRejectsParentWithoutRunningGit() async {
        let runner = FakeRunner(stdout: "added\n")
        await #expect(throws: WorktreeError.self) {
            try await WorktreeManager(config: config(), runner: runner).addSparseCheckoutDirectory(ref, directory: "../x")
        }
        #expect(runner.calls.isEmpty)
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
        let arguments = WorktreeManager.prepareArguments(config: config(setup: "pnpm install"), ref: ref, headSHA: sha, directories: [])
        #expect(arguments[6] == "pnpm install")
        // setup は worktree add と created の出力の間にだけある
        let script = WorktreeManager.prepareScript
        let add = try #require(script.range(of: "worktree add --detach"))
        let setup = try #require(script.range(of: #"sh -c "$setup""#))
        let created = try #require(script.range(of: "echo created"))
        #expect(add.upperBound <= setup.lowerBound)
        #expect(setup.upperBound <= created.lowerBound)
        #expect(script.components(separatedBy: "$setup").count == 3)

        #expect(WorktreeManager.prepareArguments(config: config(), ref: ref, headSHA: sha, directories: [])[6] == "")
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
            guard result.status == 0 else { throw CommandError.failed(argv: ["sh"], result: result) }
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

    /// worktree の中のファイル (.git と .siding を除く) の相対パス
    private func checkedOutFiles(_ worktree: String) throws -> [String] {
        let enumerator = try #require(FileManager.default.enumerator(atPath: worktree))
        var files: [String] = []
        while let path = enumerator.nextObject() as? String {
            if path == ".git" || path == ".siding" {
                enumerator.skipDescendants()
                continue
            }
            if enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular { files.append(path) }
        }
        return files.sorted()
    }

    /// PR の head にディレクトリの階層を作って push し、その SHA を返す
    private func pushTree(_ fixture: GitFixture) async throws -> String {
        try await fixture.sh("""
        cd \(fixture.q(fixture.source))
        mkdir -p apps/web/src "lib/my lib" docs
        echo r > root.txt
        echo a > apps/apps.txt
        echo w > apps/web/web.txt
        echo s > apps/web/src/s.txt
        echo l > "lib/my lib/l.txt"
        echo d > docs/d.txt
        git add -A && git commit -q -m tree
        git push -q -f origin HEAD:refs/pull/1/head
        git rev-parse HEAD
        """)
    }

    @Test func createsSparseRealWorktreeWithChosenDirectories() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let worktree = fixture.config.worktreePath(ref)
        let head1 = try await pushTree(fixture)

        #expect(try await !manager.worktreeExists(ref))
        #expect(try await manager.prepare(ref, headSHA: head1, directories: ["apps/web", "lib/my lib"]) == .created)
        // 選んだディレクトリの中身すべてと、その親とルートの直下のファイルだけ
        #expect(try checkedOutFiles(worktree) == [
            "a.txt", "apps/apps.txt", "apps/web/src/s.txt", "apps/web/web.txt", "b.txt", "lib/my lib/l.txt", "root.txt", "setup-ran",
        ])
        #expect(try await fixture.sh("git -C \(fixture.q(worktree)) status --porcelain --untracked-files=no").isEmpty)
        #expect(try await manager.worktreeExists(ref))
        #expect(try await manager.prepare(ref, headSHA: head1) == .upToDate)

        // head を進めても、選んだ範囲のまま
        let head2 = try await fixture.sh("""
        cd \(fixture.q(fixture.source))
        echo n > apps/web/new.txt && echo n > docs/new.txt
        git add -A && git commit -q -m new
        git push -q -f origin HEAD:refs/pull/1/head
        git rev-parse HEAD
        """)
        #expect(try await manager.prepare(ref, headSHA: head2) == .updated)
        #expect(try checkedOutFiles(worktree).contains("apps/web/new.txt"))
        #expect(try !checkedOutFiles(worktree).contains { $0.hasPrefix("docs/") })

        // 利用者のチェックアウトはすべてのファイルのまま
        #expect(try await fixture.sh("git -C \(fixture.q(fixture.repo)) config --bool core.sparseCheckout || true") != "true")
    }

    @Test func addsDirectoryToSparseRealWorktree() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let worktree = fixture.config.worktreePath(ref)
        _ = try await pushTree(fixture)
        let head = try await fixture.sh("""
        cd \(fixture.q(fixture.source))
        mkdir -p .github/workflows && echo ci > .github/workflows/ci.yml
        git add -A && git commit -q -m ci
        git push -q -f origin HEAD:refs/pull/1/head
        git rev-parse HEAD
        """)
        // worktree がまだない
        await #expect(throws: WorktreeError.self) { try await manager.addSparseCheckoutDirectory(ref, directory: ".github") }

        #expect(try await manager.prepare(ref, headSHA: head, directories: ["apps/web"]) == .created)
        #expect(!FileManager.default.fileExists(atPath: worktree + "/.github/workflows/ci.yml"))
        #expect(try await manager.addSparseCheckoutDirectory(ref, directory: ".github") == .added)
        #expect(FileManager.default.fileExists(atPath: worktree + "/.github/workflows/ci.yml"))
        // 作ったときに選んだディレクトリはそのままで、選んでいないものは増えない
        #expect(FileManager.default.fileExists(atPath: worktree + "/apps/web/web.txt"))
        #expect(!FileManager.default.fileExists(atPath: worktree + "/docs"))
        #expect(try await fixture.sh("git -C \(fixture.q(worktree)) status --porcelain --untracked-files=no").isEmpty)

        // PR の head にないディレクトリやファイルは足さない
        await #expect(throws: WorktreeError.self) { try await manager.addSparseCheckoutDirectory(ref, directory: "missing") }
        await #expect(throws: WorktreeError.self) { try await manager.addSparseCheckoutDirectory(ref, directory: "root.txt") }
    }

    @Test func addingDirectoryToFullRealWorktreeKeepsItFull() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let worktree = fixture.config.worktreePath(ref)
        let head = try await pushTree(fixture)
        #expect(try await manager.prepare(ref, headSHA: head) == .created)

        #expect(try await manager.addSparseCheckoutDirectory(ref, directory: "docs") == .notSparse)
        // sparse-checkout にして、ほかのファイルを消したりしない
        #expect(try checkedOutFiles(worktree).contains("lib/my lib/l.txt"))
        #expect(try await fixture.sh("git -C \(fixture.q(worktree)) config --bool core.sparseCheckout || true") != "true")
    }

    @Test func copiesFilesWhoseParentIsCheckedOutBeforeSetup() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        var config = fixture.config
        config.copyFiles = ["apps/web/.npmrc", "docs/.npmrc", ".npmrc", "missing/.npmrc"]
        // コピーは初期化コマンドより前
        config.setupCommand = "test -f apps/web/.npmrc && test -f .npmrc && touch setup-ran"
        let manager = WorktreeManager(config: config, runner: fixture.runner)
        let worktree = config.worktreePath(ref)
        let head = try await pushTree(fixture)
        // 利用者のチェックアウトにある、git で管理していないファイル
        try await fixture.sh("""
        cd \(fixture.q(fixture.repo))
        mkdir -p apps/web docs
        echo web > apps/web/.npmrc
        echo docs > docs/.npmrc
        echo root > .npmrc
        """)

        #expect(try await manager.prepare(ref, headSHA: head, directories: ["apps/web"]) == .created)
        #expect(FileManager.default.fileExists(atPath: worktree + "/setup-ran"))
        #expect(try String(contentsOfFile: worktree + "/apps/web/.npmrc", encoding: .utf8) == "web\n")
        #expect(try String(contentsOfFile: worktree + "/.npmrc", encoding: .utf8) == "root\n")
        // docs はチェックアウトしていないので、コピーもしない
        #expect(!FileManager.default.fileExists(atPath: worktree + "/docs"))
        #expect(try await fixture.sh("git -C \(fixture.q(worktree)) status --porcelain --untracked-files=no").isEmpty)
    }

    @Test func doesNotCopyThroughSymlinksInPullRequest() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        var config = fixture.config
        config.copyFiles = ["linked/.npmrc", "dangling/.npmrc"]
        let manager = WorktreeManager(config: config, runner: fixture.runner)
        let worktree = config.worktreePath(ref)
        let outside = fixture.root.appending(path: "outside").path
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        // PR が、ディレクトリを worktree の外へのリンクにしたり、コピー先をリンク切れのリンクにしたりする
        let head = try await fixture.sh("""
        cd \(fixture.q(fixture.source))
        ln -s \(fixture.q(outside)) linked
        mkdir dangling && ln -s \(fixture.q(outside + "/stolen")) dangling/.npmrc
        git add -A && git commit -q -m links
        git push -q -f origin HEAD:refs/pull/1/head
        git rev-parse HEAD
        """)
        try await fixture.sh("""
        cd \(fixture.q(fixture.repo))
        mkdir -p linked dangling
        echo token > linked/.npmrc
        echo token > dangling/.npmrc
        """)

        #expect(try await manager.prepare(ref, headSHA: head) == .created)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside).isEmpty)
        // リンクはそのまま
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: worktree + "/dangling/.npmrc") == outside + "/stolen")
    }

    @Test func failedSparseCheckoutLeavesNoWorktree() async throws {
        let fixture = try await GitFixture()
        defer { fixture.cleanUp() }
        let ref = PRRef(owner: "octo", name: "app", number: 1)
        let manager = WorktreeManager(config: fixture.config, runner: fixture.runner)
        let head = try await pushTree(fixture)
        // git が受け付けないディレクトリ
        await #expect(throws: WorktreeError.self) { try await manager.prepare(ref, headSHA: head, directories: ["../x"]) }
        // ファイルのない worktree が残らず、次はまた作るところから始まる
        #expect(try await !manager.worktreeExists(ref))
        #expect(try await manager.prepare(ref, headSHA: head) == .created)
        #expect(try checkedOutFiles(fixture.config.worktreePath(ref)).contains("docs/d.txt"))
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
