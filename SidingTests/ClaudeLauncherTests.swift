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
        let script = ClaudeLauncher.command(record: record, systemPrompt: "SYS", initialPrompt: "INIT")
        #expect(script == "exec claude --model haiku --session-id 6f9619ff-8b86-d011-b42d-00c04fc964ff --append-system-prompt 'SYS' 'INIT'")
    }

    @Test func laterLaunchResumesWithoutInitialPrompt() {
        let record = ClaudeSessionRecord(sessionID: sessionID, hasStarted: true)
        let script = ClaudeLauncher.command(record: record, systemPrompt: "SYS", initialPrompt: "INIT")
        #expect(script == "exec claude --model haiku --resume 6f9619ff-8b86-d011-b42d-00c04fc964ff --append-system-prompt 'SYS'")
    }

    @Test func systemPromptContainsFindingsPathAndNoPostRule() {
        let prompt = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config)
        #expect(prompt.contains("/siding work/octo/app/pr-12/findings.json"))
        #expect(prompt.contains("https://github.com/octo/app/pull/12"))
        #expect(prompt.contains("Fix the user's N+1"))
        #expect(prompt.contains("main"))
        #expect(prompt.contains("fix/n-plus-1"))
        #expect(prompt.contains("GitHub へのコメント投稿"))
        #expect(prompt.contains("gh pr comment"))
        for key in ["\"id\"", "\"severity\"", "\"path\"", "\"line\"", "\"side\"", "\"title\"", "\"body\"", "\"suggestion\"", "\"verified\"", "\"source\""] {
            #expect(prompt.contains(key), "schema key \(key)")
        }
    }

    @Test func initialPromptMentionsPRURL() {
        #expect(ClaudeLauncher.initialPrompt(detail: detail).contains("https://github.com/octo/app/pull/12"))
    }

    @Test func promptWithQuotesStaysOneArgument() async throws {
        let record = ClaudeSessionRecord(sessionID: sessionID, hasStarted: false)
        let system = ClaudeLauncher.systemPrompt(ref: ref, detail: detail, config: config) + "\nit's \"quoted\" $HOME `x`"
        let initial = "it's 日本語\nの依頼"
        // claude の代わりに printf で引数を 1 つずつ NUL 区切りで出す
        let script = ClaudeLauncher.command(record: record, systemPrompt: system, initialPrompt: initial, executable: "printf '%s\\0'")
        let result = try await ProcessRunner(environment: ProcessInfo.processInfo.environment).run(["/bin/sh", "-c", script])
        #expect(result.status == 0)
        let args = result.stdout.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(args == ["--model", "haiku", "--session-id", sessionID.uuidString.lowercased(), "--append-system-prompt", system, initial])
    }

    @Test func terminalArgvChangesToWorktree() {
        let argv = ClaudeLauncher.terminalArgv(config: config, ref: ref, script: "exec claude")
        // TERM などは手元の kubectl に付けてもコンテナの中には届かないので、スクリプトで設定する
        #expect(argv == ["/bin/sh", "-lc", "export TERM=xterm-256color COLORTERM=truecolor; cd '/siding work/octo/app/pr-12/worktree' && exec claude"])
        var k8s = config
        k8s.location = .kubernetes(context: "c", namespace: "n", pod: "p-0", container: nil)
        #expect(ClaudeLauncher.terminalArgv(config: k8s, ref: ref, script: "exec claude").contains("-it"))
    }

    private let local = UUID()

    @Test func storeCreatesRecordOnceAndMarksStarted() {
        let defaults = makeDefaults()
        let store = ClaudeSessionStore(defaults: defaults)
        let first = store.record(for: ref, location: local)
        #expect(!first.hasStarted)
        #expect(store.record(for: ref, location: local) == first)
        store.markStarted(ref, location: local)
        let reloaded = ClaudeSessionStore(defaults: defaults).record(for: ref, location: local)
        #expect(reloaded == ClaudeSessionRecord(sessionID: first.sessionID, hasStarted: true))
        // 別の PR は別のセッション
        #expect(store.record(for: PRRef(owner: "octo", name: "app", number: 13), location: local).sessionID != first.sessionID)
    }

    @Test func sessionsAreSeparatePerLocation() {
        // セッションはそれを作った側の ~/.claude にしかないので、置き場所ごとに分ける
        let store = ClaudeSessionStore(defaults: makeDefaults())
        let pod = UUID()
        store.markStarted(ref, location: local)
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
        store.markStarted(ref, location: local)
        store.reset(ref, location: local)
        let after = ClaudeSessionStore(defaults: defaults).record(for: ref, location: local)
        #expect(after.sessionID != first.sessionID)
        #expect(!after.hasStarted)
    }
}
