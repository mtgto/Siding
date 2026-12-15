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

    private func summary(_ state: PRState) -> PRSummary {
        PRSummary(title: "title", state: state, url: URL(string: "https://github.com/octo/app/pull/1")!, updatedAt: .distantPast)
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
        #expect(store.entries.map { $0.locations.map(\.id) } == [[app.id], [app.id], [lib.id]])
        #expect(store.lastError == nil)
        #expect(!store.isLoading)
        #expect(store.summaries.isEmpty)
    }

    @Test func prInSeveralLocationsIsOneEntry() async {
        // 同じリポジトリを Pod ごとに設定し、Pod どうしが作業ディレクトリを共有していると、同じ worktree がどちらの Pod からも見える
        let foo = WorkspaceConfig(
            name: "foo-0", repository: "octo/lib", location: .kubernetes(context: "c", namespace: "n", pod: "foo-0", container: nil),
            repositoryPath: "/r/lib/foo", workRoot: "/w2", setupCommand: nil)
        let runner = ScriptedRunner(["/w2/octo/lib": listed("pr 7\npr 9\ndone\n")])
        let store = makeStore([lib, foo], runner: runner)
        await store.refresh()
        #expect(store.entries.map(\.ref) == [PRRef(owner: "octo", name: "lib", number: 9), PRRef(owner: "octo", name: "lib", number: 7)])
        #expect(store.entries.map { $0.locations.map(\.name) } == [["Pod", "foo-0"], ["Pod", "foo-0"]])
    }

    @Test func deleteRemovesWorktreeInEveryLocation() async throws {
        let foo = WorkspaceConfig(
            name: "foo-0", repository: "octo/lib", location: .kubernetes(context: "c", namespace: "n", pod: "foo-0", container: nil),
            repositoryPath: "/r/lib/foo", workRoot: "/w2", setupCommand: nil)
        let runner = ScriptedRunner(["/w2/octo/lib": listed("pr 7\ndone\n")])
        let store = makeStore([lib, foo], runner: runner)
        await store.refresh()
        let entry = try #require(store.entries.first)

        try await store.delete(entry)
        let removals = runner.calls.filter { $0.last == "/w2/octo/lib/pr-7" }
        #expect(removals.map { $0[$0.firstIndex(of: "exec")! + 2] } == ["p-0", "foo-0"])
        #expect(store.entries.isEmpty)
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

    @Test func finishedEntriesAreMergedOrClosedWithoutOpenWindow() async throws {
        let runner = ScriptedRunner(["/w1/octo/app": listed("pr 1\npr 2\npr 3\npr 4\npr 5\ndone\n")])
        let ref = { PRRef(owner: "octo", name: "app", number: $0) }
        // 4 は GitHub で見つからず、状態がわからない
        let summaries = [ref(1): summary(.merged), ref(2): summary(.closed), ref(3): summary(.open), ref(5): summary(.merged)]
        let store = ReviewWorktreeStore(configs: { [app] }, loadToken: { "token" }, runner: runner, loadSummaries: { _, _ in summaries })
        await store.refresh()
        #expect(store.finishedEntries.map(\.ref.number) == [5, 2, 1])

        store.windowOpened(ref(5))
        #expect(store.finishedEntries.map(\.ref.number) == [2, 1])
    }

    @Test func deleteFinishedDeletesEveryGivenEntry() async {
        let runner = ScriptedRunner(["/w1/octo/app": listed("pr 1\npr 2\ndone\n")])
        let store = makeStore([app], runner: runner)
        await store.refresh()

        let failures = await store.deleteFinished(store.entries)
        #expect(failures.isEmpty)
        #expect(store.entries.isEmpty)
        #expect(Set(runner.calls.dropFirst().map(\.last)) == ["/w1/octo/app/pr-1", "/w1/octo/app/pr-2"])
    }

    @Test func deleteFinishedKeepsFailedEntryAndDeletesOthers() async throws {
        let runner = ScriptedRunner([
            "/w1/octo/app": listed("pr 1\npr 2\npr 3\ndone\n"),
            "/w1/octo/app/pr-2": CommandResult(status: 1, stdout: "", stderr: "rm: Permission denied\n"),
        ])
        let store = makeStore([app], runner: runner)
        await store.refresh()
        let failing = try #require(store.entries.first { $0.ref.number == 2 })

        let failures = await store.deleteFinished(store.entries)
        #expect(failures.map { $0.entry } == [failing])
        #expect(failures.first?.error as? WorktreeError == .failed("rm: Permission denied"))
        #expect(store.entries == [failing])
        #expect(Set(runner.calls.dropFirst().map(\.last)) == ["/w1/octo/app/pr-1", "/w1/octo/app/pr-2", "/w1/octo/app/pr-3"])
    }
}
