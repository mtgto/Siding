import Foundation
import Testing
@testable import Siding

struct FindingsSourceTests {
    private let ref = PRRef(owner: "octo", name: "app", number: 12)

    private func config(location: WorkspaceConfig.Location = .local) -> WorkspaceConfig {
        WorkspaceConfig(
            repository: "octo/app", location: location,
            repositoryPath: "/src/app", workRoot: "/Users/me/it's siding", setupCommand: nil)
    }

    @Test func commandSourceReturnsNilWhenFileMissing() async throws {
        let runner = FakeRunner(stdout: "", status: 3)
        let source = CommandFindingsSource(config: config(), ref: ref, runner: runner)
        #expect(try await source.read() == nil)
    }

    @Test func commandSourceReturnsStdoutAndThrowsOnOtherFailures() async throws {
        let ok = CommandFindingsSource(config: config(), ref: ref, runner: FakeRunner(stdout: "{\"findings\":[]}"))
        #expect(try await ok.read() == Data("{\"findings\":[]}".utf8))
        let failing = CommandFindingsSource(config: config(), ref: ref, runner: FakeRunner(stdout: "", status: 1, stderr: "boom"))
        await #expect(throws: ExecutorError.self) { try await failing.read() }
    }

    @Test func commandSourceQuotesPath() async throws {
        let runner = FakeRunner(stdout: "{}")
        let location = WorkspaceConfig.Location.kubernetes(context: "c", namespace: "n", pod: "p-0", container: nil)
        let source = CommandFindingsSource(config: config(location: location), ref: ref, runner: runner)
        _ = try await source.read()
        let argv = try #require(runner.calls.first)
        #expect(argv.first == "kubectl")
        let quoted = ShellQuote.quote("/Users/me/it's siding/octo/app/pr-12/worktree/.siding/findings.json")
        #expect(argv.last == "if [ -e \(quoted) ]; then cat \(quoted); else exit 3; fi")
    }

    @Test func localSourceReadsAndReturnsNilWhenMissing() async throws {
        let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "findings.json")
        let source = LocalFindingsSource(path: file.path(percentEncoded: false))
        #expect(try await source.read() == nil)
        try Data("abc".utf8).write(to: file)
        #expect(try await source.read() == Data("abc".utf8))
    }

    @Test func factoryPicksSourceAndInterval() {
        #expect(FindingsSources.make(config: config(), ref: ref, runner: FakeRunner(stdout: "")) is LocalFindingsSource)
        let custom = config(location: .custom(prefix: "container exec -i x"))
        #expect(FindingsSources.make(config: custom, ref: ref, runner: FakeRunner(stdout: "")) is CommandFindingsSource)
        #expect(FindingsSources.pollInterval(for: .local) == .seconds(1))
        #expect(FindingsSources.pollInterval(for: .custom(prefix: "x")) == .seconds(3))
    }
}
