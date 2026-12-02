import Foundation
import Synchronization
import Testing
@testable import Siding

/// argv の最後の引数 (調べるディレクトリや消す PR のディレクトリ) ごとに決まった結果を返す。ないものは成功で何も出さない
final class ScriptedRunner: CommandRunner {
    private let results: [String: CommandResult]
    private let received = Mutex<[[String]]>([])

    init(_ results: [String: CommandResult]) {
        self.results = results
    }

    var calls: [[String]] { received.withLock { $0 } }

    func run(_ argv: [String]) async throws -> CommandResult {
        received.withLock { $0.append(argv) }
        return results[argv.last ?? ""] ?? CommandResult(status: 0, stdout: "", stderr: "")
    }
}

struct ReviewWorktreeStoreTests {
    private let app = WorkspaceConfig(name: "ローカル", repository: "octo/app", location: .local, repositoryPath: "/r/app", workRoot: "/w1", setupCommand: nil)
    private let lib = WorkspaceConfig(
        name: "Pod", repository: "octo/lib", location: .kubernetes(context: "c", namespace: "n", pod: "p-0", container: nil),
        repositoryPath: "/r/lib", workRoot: "/w2/", setupCommand: nil)

    private func listed(_ stdout: String) -> CommandResult {
        CommandResult(status: 0, stdout: stdout, stderr: "")
    }

    private func makeStore(_ configs: [WorkspaceConfig], runner: ScriptedRunner) -> ReviewWorktreeStore {
        ReviewWorktreeStore(configs: { configs }, loadToken: { nil }, runner: runner)
    }

    @Test func refreshListsWorktreesOfEveryLocation() async {
        // owner / name に使えない文字のリポジトリは、作業ディレクトリを消せないので出さない
        let bad = WorkspaceConfig(repository: "octo/..", location: .local, repositoryPath: "/r/bad", workRoot: "/w3", setupCommand: nil)
        let runner = ScriptedRunner([
            "/w1/octo/app": listed("pr 3\npr 12\ndone\n"),
            "/w2/octo/lib": listed("Welcome to the pod\npr 7\ndone\n"),
            "/w3/octo/..": listed("pr 1\ndone\n"),
        ])
        let store = makeStore([lib, bad, app], runner: runner)
        await store.refresh()
        #expect(store.entries.map(\.ref) == [
            PRRef(owner: "octo", name: "app", number: 12),
            PRRef(owner: "octo", name: "app", number: 3),
            PRRef(owner: "octo", name: "lib", number: 7),
        ])
        #expect(store.entries.map(\.location.id) == [app.id, app.id, lib.id])
        #expect(store.lastError == nil)
        #expect(!store.isLoading)
        #expect(store.summaries.isEmpty)
    }

    @Test func failingLocationStillShowsOthers() async {
        let runner = ScriptedRunner([
            "/w1/octo/app": listed("pr 3\ndone\n"),
            "/w2/octo/lib": CommandResult(status: 1, stdout: "", stderr: "error: pods \"p-0\" not found\n"),
        ])
        let store = makeStore([app, lib], runner: runner)
        await store.refresh()
        #expect(store.entries.map(\.ref) == [PRRef(owner: "octo", name: "app", number: 3)])
        #expect(store.lastError?.contains("pods \"p-0\" not found") == true)
        #expect(!store.isLoading)
    }

    @Test func deleteRemovesWorktreeAndEntry() async throws {
        let runner = ScriptedRunner(["/w1/octo/app": listed("pr 3\npr 12\ndone\n")])
        let store = makeStore([app], runner: runner)
        await store.refresh()
        let entry = try #require(store.entries.first { $0.ref.number == 12 })

        try await store.delete(entry)
        #expect(runner.calls.last == ["/bin/sh", "-lc", WorktreeManager.removeScript, "sh", "/r/app", "/w1/octo/app/pr-12/worktree", "/w1/octo/app/pr-12"])
        #expect(store.entries.map(\.ref.number) == [3])
        #expect(store.deleting.isEmpty)
    }

    @Test func deleteFailureKeepsEntry() async throws {
        let runner = ScriptedRunner([
            "/w1/octo/app": listed("pr 12\ndone\n"),
            "/w1/octo/app/pr-12": CommandResult(status: 1, stdout: "", stderr: "rm: Permission denied\n"),
        ])
        let store = makeStore([app], runner: runner)
        await store.refresh()
        let entry = try #require(store.entries.first)

        await #expect(throws: WorktreeError.failed("rm: Permission denied")) { try await store.delete(entry) }
        #expect(store.entries == [entry])
        #expect(store.deleting.isEmpty)
    }

    @Test func deleteRefusesWhileReviewWindowIsOpen() async throws {
        let runner = ScriptedRunner(["/w1/octo/app": listed("pr 12\ndone\n")])
        let store = makeStore([app], runner: runner)
        await store.refresh()
        let entry = try #require(store.entries.first)

        store.windowOpened(entry.ref)
        try await store.delete(entry)
        #expect(runner.calls.count == 1)
        #expect(store.entries == [entry])

        // 閉じたら調べ直し、消せるようになる
        await store.windowClosed(entry.ref)
        #expect(store.openRefs.isEmpty)
        #expect(runner.calls.count == 2)
        try await store.delete(entry)
        #expect(store.entries.isEmpty)
    }
}
