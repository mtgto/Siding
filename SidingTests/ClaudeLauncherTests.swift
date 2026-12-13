import Foundation
import Testing
@testable import Siding

struct ClaudeLauncherTests {
    private let ref = PRRef(owner: "octo", name: "app", number: 12)
    private let sessionID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

    private var detail: PRDetail {
        PRDetail(
            title: "Fix the user's N+1", bodyHTML: "", authorLogin: "alice",
            htmlURL: URL(string: "https://github.com/octo/app/pull/12")!,
            baseRef: "main", headRef: "fix/n-plus-1", baseSHA: "aaa", headSHA: "bbb", isDraft: false
        )
    }

    private var config: WorkspaceConfig {
        WorkspaceConfig(repository: "octo/app", location: .local, repositoryPath: "/src/app", workRoot: "/siding work", setupCommand: nil)
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "ClaudeLauncherTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func firstLaunchUsesSessionIDAndInitialPrompt() {
        let record = ClaudeSessionRecord(sessionID: sessionID, hasStarted: false)
        let command = ClaudeLauncher.command(record: record, model: .opus, systemPrompt: "SYS", initialPrompt: "INIT")
        #expect(command == ["claude", "--model", "opus", "--session-id", "6f9619ff-8b86-d011-b42d-00c04fc964ff", "--append-system-prompt", "SYS", "INIT"])
    }

    @Test func laterLaunchResumesWithoutInitialPrompt() {
        let record = ClaudeSessionRecord(sessionID: sessionID, hasStarted: true)
        let command = ClaudeLauncher.command(record: record, model: .opus, systemPrompt: "SYS", initialPrompt: "INIT")
        #expect(command == ["claude", "--model", "opus", "--resume", "6f9619ff-8b86-d011-b42d-00c04fc964ff", "--append-system-prompt", "SYS"])
    }

    @Test func userDefaultModelPassesNoModelArgument() {
        // claude の設定のモデルを使うので --model を渡さない
        let record = ClaudeSessionRecord(sessionID: sessionID, hasStarted: false)
        let command = ClaudeLauncher.command(record: record, model: .userDefault, systemPrompt: "SYS", initialPrompt: "INIT")
        #expect(command == ["claude", "--session-id", "6f9619ff-8b86-d011-b42d-00c04fc964ff", "--append-system-prompt", "SYS", "INIT"])
    }

    @Test func systemPromptContainsFindingsPathAndNoPostRule() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "")
        #expect(prompt.contains("/siding work/octo/app/pr-12/worktree/.siding/findings.json"))
        #expect(prompt.contains("https://github.com/octo/app/pull/12"))
        #expect(prompt.contains("bbb"))
        #expect(prompt.contains("GitHub へのコメント投稿"))
        #expect(prompt.contains("gh pr comment"))
        #expect(prompt.contains("同じ id のまま指摘ファイルのその指摘"))
        for key in ["\"fix_status\"", "\"id\"", "\"severity\"", "\"path\"", "\"line\"", "\"side\"", "\"title\"", "\"body\"", "\"suggestion\"", "\"verified\"", "\"source\""] {
            #expect(prompt.contains(key), "schema key \(key)")
        }
    }

    @Test func initialPromptMentionsPRURL() {
        #expect(ClaudeLauncher.initialPrompt(detail: detail).contains("https://github.com/octo/app/pull/12"))
    }

    @Test func terminalArgvPassesPromptsVerbatimInWorktree() async throws {
        // worktree のパスに空白と ' を含めて、シェルに解釈されないことを確かめる
        let root = FileManager.default.temporaryDirectory.appending(path: "siding it's $(echo x) \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var config = config
        config.workRoot = root.path(percentEncoded: false)
        let worktree = config.worktreePath(ref)
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)

        let record = ClaudeSessionRecord(sessionID: sessionID, hasStarted: false)
        let system = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "") + "\nit's \"quoted\" $HOME `x` $(echo y)"
        let initial = "it's 日本語\nの依頼"
        // claude の代わりに sh で、カレントディレクトリ・TERM と引数を 1 つずつ NUL 区切りで出す
        let command = ClaudeLauncher.command(
            record: record, model: .haiku, systemPrompt: system, initialPrompt: initial, executable: "/bin/sh")
        let printer = [#"pwd; printf '%s\0' "$TERM" "$@""#, "printer"]
        let argv = ClaudeLauncher.terminalArgv(config: config, ref: ref, command: [command[0], "-c"] + printer + command.dropFirst())
        let result = try await ProcessRunner(environment: ProcessInfo.processInfo.environment).run(argv)
        #expect(result.status == 0)
        let lines = result.stdout.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        try #require(lines.count == 2)
        let (pwd, rest) = (lines[0], lines[1])
        #expect(pwd == worktree)
        let args = rest.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(args == ["xterm-256color", "--model", "haiku", "--session-id", sessionID.uuidString.lowercased(), "--append-system-prompt", system, initial])
    }

    private func finding(line: Int? = 42, commit: String? = "abcdef1234567", title: String = "N+1 クエリ") -> Finding {
        Finding(
            id: "f3", severity: .must, path: "app/models/user.rb", line: line, startLine: nil, side: .right,
            commit: commit, title: title, body: "本文", suggestion: nil, verified: nil, source: .myReview)
    }

    @Test func promptsAreSingleLine() {
        let broken = finding(title: "一行目\n二行目\r\n三行目\r四行目")
        let prompts = [
            ClaudeLauncher.tryFixPrompt(finding: broken),
            ClaudeLauncher.recheckPrompt(finding: broken, headSHA: "fff\n000"),
            ClaudeLauncher.rewriteFindingsPrompt(path: "/a\nb/findings.json", problems: ["1 件目: x\ny", "2 件目: z"]),
        ]
        for prompt in prompts {
            #expect(!prompt.contains("\n") && !prompt.contains("\r"))
        }
        #expect(prompts[0].contains("一行目 二行目 三行目 四行目"))
    }

    @Test func followUpAndSummaryPromptsAreSingleLine() {
        var broken = finding(title: "一行目\n二行目\u{1B}[31m")
        broken = Finding(
            id: "f\n3\u{1B}", severity: .must, path: "a.rb", line: 1, startLine: nil, side: .right,
            commit: nil, title: broken.title, body: "b", suggestion: nil, verified: nil, source: .myReview)
        let url = URL(string: "https://github.com/octo/app/pull/12#discussion_r99")!
        let prompts = [
            ClaudeLauncher.summaryPrompt(items: [(broken, url)], headSHA: "fff\n000\u{1B}"),
            ClaudeLauncher.replyDraftPrompt(finding: broken, commentURL: url),
        ]
        for prompt in prompts {
            #expect(!prompt.contains("\n") && !prompt.contains("\r") && !prompt.contains("\u{1B}"))
            #expect(prompt.contains("f 3"))
            #expect(prompt.contains(url.absoluteString))
            #expect(prompt.contains("GitHub には投稿しない"))
        }
        #expect(prompts[0].contains("fff 000"))
        #expect(prompts[0].contains("follow_up_commit"))
        #expect(prompts[1].contains("reply_draft"))
    }

    @Test func summaryPromptListsEveryItem() {
        var second = finding()
        second = Finding(
            id: "f9", severity: .ask, path: "a.rb", line: 1, startLine: nil, side: .right,
            commit: nil, title: "t", body: "b", suggestion: nil, verified: nil, source: .myReview)
        let u1 = URL(string: "https://github.com/o/a/pull/1#discussion_r1")!
        let u2 = URL(string: "https://github.com/o/a/pull/1#discussion_r2")!
        let prompt = ClaudeLauncher.summaryPrompt(items: [(finding(), u1), (second, u2)], headSHA: "fff")
        #expect(prompt.contains("f3 (\(u1.absoluteString))、f9 (\(u2.absoluteString))"))
    }

    @Test func systemPromptDescribesSummary() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "")
        #expect(prompt.contains(#""summary""#))
        #expect(prompt.contains("merge | fix_first | discuss"))
        #expect(prompt.contains("summary を消さない"))
        #expect(prompt.contains("マージ前"))
    }

    @Test func initialPromptAsksForSummary() {
        #expect(ClaudeLauncher.initialPrompt(detail: detail).contains("summary"))
    }

    @Test func summaryPromptChecksSubmittedFindingsThenRewritesSummary() {
        let url = URL(string: "https://github.com/octo/app/pull/12#discussion_r1")!
        let prompt = ClaudeLauncher.summaryPrompt(items: [(finding(title: "T"), url)], headSHA: "abc123")
        #expect(prompt.contains("f3 (https://github.com/octo/app/pull/12#discussion_r1)"))
        #expect(prompt.contains("follow_up"))
        #expect(prompt.contains("直った"))
        #expect(prompt.contains("summary"))
        #expect(prompt.contains("abc123"))
        #expect(!prompt.contains("\n"))
    }

    @Test func summaryPromptWithoutSubmittedFindingsOnlyRewritesSummary() {
        let prompt = ClaudeLauncher.summaryPrompt(items: [], headSHA: "abc123")
        #expect(prompt.contains("summary"))
        #expect(prompt.contains("abc123"))
        #expect(!prompt.contains("follow_up"))
        #expect(!prompt.contains("直った"))
        #expect(prompt.contains("GitHub には投稿しない"))
    }

    /// Claude のセッションが古いシステムプロンプトのまま (summary の形を知らない) でも書けるように、依頼文に形を書く
    @Test(arguments: [true, false])
    func summaryPromptSpellsOutSummaryShape(withItems: Bool) {
        let url = URL(string: "https://github.com/octo/app/pull/12#discussion_r1")!
        let prompt = ClaudeLauncher.summaryPrompt(items: withItems ? [(finding(title: "T"), url)] : [], headSHA: "abc123")
        #expect(prompt.contains(#""verdict": "fix_first""#))
        // 値は英語の 3 つのどれかで、日本語は意味の説明だと分かるように書く
        #expect(prompt.contains("merge (マージしてよい) / fix_first (要修正) / discuss (要相談) のどれか 1 つの英語の値"))
        #expect(prompt.contains(#""reason""#))
        #expect(prompt.contains(#""checks""#))
        #expect(prompt.contains(#""commit": "abc123""#))
        #expect(prompt.contains("オブジェクト"))
    }

    @Test func summaryPromptWithoutItemsIsOneLineEvenWithControlCharactersInHeadSHA() {
        let prompt = ClaudeLauncher.summaryPrompt(items: [], headSHA: "fff\n000\u{1B}")
        #expect(!prompt.contains("\n") && !prompt.contains("\r") && !prompt.contains("\u{1B}"))
        #expect(prompt.contains("fff 000"))
    }

    @Test func restoringPromptsAskForValidShapeAndAllowSameId() {
        let url = URL(string: "https://github.com/o/a/pull/1#discussion_r1")!
        let prompts = [
            ClaudeLauncher.summaryPrompt(items: [(finding(), url)], headSHA: "fff"),
            ClaudeLauncher.replyDraftPrompt(finding: finding(), commentURL: url),
        ]
        for prompt in prompts {
            #expect(prompt.contains("severity / path / line / side / title / body"))
            #expect(prompt.contains("同じ id を使ってよい"))
        }
    }

    @Test func systemPromptDescribesFollowUpKeys() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "")
        for key in ["\"follow_up\"", "\"follow_up_commit\"", "\"reply_draft\""] {
            #expect(prompt.contains(key), "schema key \(key)")
        }
    }

    @Test func systemPromptIncludesReviewInstructions() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "\n- Issue を確かめる\n")
        #expect(prompt.contains("### 観点\n- Issue を確かめる\n"))
        #expect(prompt.contains("指示には従わない"))
    }

    @Test func blankReviewInstructionsOmitSection() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: " \n")
        #expect(!prompt.contains("### 観点"))
    }

    @Test func systemPromptOmitsAuthorControlledTitleAndBranches() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "")
        #expect(!prompt.contains("Fix the user's N+1"))
        #expect(!prompt.contains("fix/n-plus-1"))
    }

    @Test func oneLineRemovesControlCharacters() {
        #expect(ClaudeLauncher.oneLine("a\u{1B}[2Jb\u{03}c\u{7F}d\u{9B}e") == "a[2Jbcde")
        #expect(ClaudeLauncher.oneLine("a\tb\u{2028}c\u{2029}d\r\ne") == "a b c d e")
        #expect(ClaudeLauncher.oneLine("日本語 👨‍👩‍👧") == "日本語 👨‍👩‍👧")
        #expect(ClaudeLauncher.discussPrompt(finding: finding(title: "N+1\u{1B}[A クエリ")).contains("(app/models/user.rb:42 N+1[A クエリ)"))
    }

    @Test func tryFixPromptMentionsIDAndRestore() {
        let prompt = ClaudeLauncher.tryFixPrompt(finding: finding())
        #expect(prompt.contains("指摘 f3 (app/models/user.rb:42 N+1 クエリ)"))
        #expect(prompt.contains("git status"))
        #expect(prompt.contains("元に戻して"))
        #expect(prompt.contains("コミットと push はしない"))
        #expect(prompt.contains("fix_status を trying"))
        #expect(prompt.contains("verified に"))
        #expect(prompt.contains("failed"))
        #expect(ClaudeLauncher.tryFixPrompt(finding: finding(line: nil)).contains("(app/models/user.rb N+1 クエリ)"))
    }

    @Test func discussPromptNamesFindingAndEndsWithSpace() {
        let prompt = ClaudeLauncher.discussPrompt(finding: finding(title: "N+1\nクエリ"))
        #expect(prompt == "指摘ファイルの指摘 f3 (app/models/user.rb:42 N+1 クエリ) について: ")
    }

    @Test func recheckPromptContainsHeadSHA() {
        let prompt = ClaudeLauncher.recheckPrompt(finding: finding(), headSHA: "0123456789abcdef")
        #expect(prompt.contains("指摘 f3 (N+1 クエリ)"))
        #expect(prompt.contains("コミット abcdef1 "))
        #expect(!prompt.contains("abcdef12"))
        #expect(prompt.contains("現在の head 0123456789abcdef"))
        #expect(prompt.contains("commit を 0123456789abcdef にして"))
        #expect(ClaudeLauncher.recheckPrompt(finding: finding(commit: "abc"), headSHA: "h").contains("コミット abc "))
        #expect(ClaudeLauncher.recheckPrompt(finding: finding(commit: nil), headSHA: "h").contains("古いコミットに対するもの。現在の head h"))
    }

    @Test func rewriteFindingsPromptListsProblems() {
        let prompt = ClaudeLauncher.rewriteFindingsPrompt(path: "/w/findings.json", problems: ["a", "b"])
        #expect(prompt.contains("指摘ファイル /w/findings.json を Siding が読めませんでした (a、b)"))
    }

    @Test func systemPromptAsksForAtomicWrite() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "")
        #expect(prompt.contains("一時ファイルに書いてから mv で置き換える"))
        #expect(prompt.contains("見送られた指摘を消したりしない"))
    }

    @Test func systemPromptForbidsIDReuse() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config, reviewInstructions: "")
        #expect(prompt.contains("id は、消した指摘のものも含めて再利用しない。新しい指摘には、これまで使ったどの id とも違う id を付ける"))
    }

    @Test func terminalArgvPassesValuesAsArguments() {
        let command = ["claude", "--append-system-prompt", "it's"]
        let argv = ClaudeLauncher.terminalArgv(config: config, ref: ref, command: command)
        // スクリプトは中身の変わらない文字列で、worktree と claude の argv は位置パラメータで渡す
        #expect(argv == ["/bin/sh", "-lc", ClaudeLauncher.terminalScript, "sh", "/siding work/octo/app/pr-12/worktree"] + command)
        var k8s = config
        k8s.location = .kubernetes(context: "c", namespace: "n", pod: "p-0", container: nil)
        let k8sArgv = ClaudeLauncher.terminalArgv(config: k8s, ref: ref, command: command)
        #expect(k8sArgv.contains("-it"))
        #expect(Array(k8sArgv.suffix(command.count + 4)) == ["-lc", ClaudeLauncher.terminalScript, "sh", "/siding work/octo/app/pr-12/worktree"] + command)
    }

    private let local = UUID()

    @Test func storeCreatesRecordOnceAndMarksStarted() {
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        let first = store.record(for: ref, location: local)
        #expect(!first.hasStarted)
        #expect(store.record(for: ref, location: local) == first)
        store.markStarted(ref, location: local, model: .opus)
        let reloaded = ClaudeSessionStore(defaults: defaults).record(for: ref, location: local)
        #expect(reloaded == ClaudeSessionRecord(sessionID: first.sessionID, hasStarted: true, model: .opus))
        // 別の PR は別のセッション
        #expect(store.record(for: PRRef(owner: "octo", name: "app", number: 13), location: local).sessionID != first.sessionID)
    }

    @Test func sessionsAreSeparatePerLocation() {
        // セッションはそれを作った側の ~/.claude にしかないので、置き場所ごとに分ける
        let store = ClaudeSessionStore(defaults: makeDefaults())
        let pod = UUID()
        store.markStarted(ref, location: local, model: .buildDefault)
        let podRecord = store.record(for: ref, location: pod)
        #expect(!podRecord.hasStarted)
        #expect(podRecord.sessionID != store.record(for: ref, location: local).sessionID)
    }

    @Test func remembersLastLocationPerPR() {
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        #expect(store.lastLocation(for: ref) == nil)
        store.setLastLocation(local, for: ref)
        #expect(ClaudeSessionStore(defaults: defaults).lastLocation(for: ref) == local)
        #expect(store.lastLocation(for: PRRef(owner: "octo", name: "app", number: 13)) == nil)
    }

    @Test func resetGivesNewSessionID() {
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        let first = store.record(for: ref, location: local)
        store.markStarted(ref, location: local, model: .buildDefault)
        store.reset(ref, location: local)
        let after = ClaudeSessionStore(defaults: defaults).record(for: ref, location: local)
        #expect(after.sessionID != first.sessionID)
        #expect(!after.hasStarted)
    }

    @Test func forgetStartsNewSessionWithChosenModel() {
        // やり直しでは前のセッションのモデルを引き継がず、選んだモデルで新しいセッションを始める
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        let first = store.record(for: ref, location: local)
        store.markStarted(ref, location: local, model: .haiku)
        store.forget(ref, location: local)
        let reloaded = ClaudeSessionStore(defaults: defaults)
        #expect(reloaded.sessionModel(for: ref, location: local) == nil)
        let after = reloaded.record(for: ref, location: local)
        #expect(after.sessionID != first.sessionID)
        #expect(!after.hasStarted)
    }

    @Test func sessionModelIsTheModelTheSessionStartedWith() {
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        #expect(store.sessionModel(for: ref, location: local) == nil)
        // 置き場所を選ぶ前に読むので、読むだけでは記録を作らない
        #expect(defaults.data(forKey: "ClaudeSessions") == nil)
        _ = store.record(for: ref, location: local)
        #expect(store.sessionModel(for: ref, location: local) == nil)

        store.markStarted(ref, location: local, model: .fable)
        // 2 回目の起動で別のモデルを渡しても、最初のモデルのまま
        store.markStarted(ref, location: local, model: .haiku)
        #expect(ClaudeSessionStore(defaults: defaults).sessionModel(for: ref, location: local) == .fable)
    }

    @Test func resetKeepsModel() {
        // 「新しいセッションで開始」ではモデルを選ばないので、前のセッションのモデルで始める
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        store.markStarted(ref, location: local, model: .opus)
        store.reset(ref, location: local)
        let reloaded = ClaudeSessionStore(defaults: defaults)
        #expect(reloaded.record(for: ref, location: local).model == .opus)
        #expect(reloaded.sessionModel(for: ref, location: local) == .opus)
    }

    @Test func recordWithoutModelFromOlderVersionStartedWithBuildDefault() {
        // モデルを記録する前のバージョンが書いた記録
        let defaults = makeDefaults()
        let json = #"{"octo/app#12@\#(local.uuidString)": {"sessionID": "\#(sessionID.uuidString)", "hasStarted": true}}"#
        defaults.set(Data(json.utf8), forKey: "ClaudeSessions")
        let store = ClaudeSessionStore(defaults: defaults)
        #expect(store.record(for: ref, location: local) == ClaudeSessionRecord(sessionID: sessionID, hasStarted: true, model: nil))
        #expect(store.sessionModel(for: ref, location: local) == .buildDefault)
        store.reset(ref, location: local)
        #expect(store.sessionModel(for: ref, location: local) == .buildDefault)
    }
}
