import Foundation
import Testing
@testable import Siding

struct ExecutorTests {
    private let runner = ProcessRunner(environment: ProcessInfo.processInfo.environment)

    @Test(arguments: [
        #"it's a "test""#,
        "スペース と 'クォート' と $HOME と `date` と \\n",
        "line1\nline2",
        "",
        "'",
        "-n",
        "$(echo injected)",
    ])
    func argumentsAreNotInterpretedByShell(_ value: String) async throws {
        let argv = Executor(location: .local).argv(script: #"printf %s "$1""#, arguments: [value], interactive: false)
        let result = try await runner.run(argv)
        #expect(result.status == 0)
        #expect(result.stdout == value)
    }

    @Test func localArgvUsesLoginShell() {
        let executor = Executor(location: .local)
        #expect(executor.argv(script: "echo hi", interactive: false) == ["/bin/sh", "-lc", "echo hi", "sh"])
        #expect(executor.argv(script: "echo \"$1\"", arguments: ["a b"], interactive: true) == ["/bin/sh", "-lc", "echo \"$1\"", "sh", "a b"])
    }

    @Test func kubernetesArgvWithAndWithoutContainer() {
        let withContainer = Executor(location: .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: "app"))
        #expect(withContainer.argv(script: "ls", interactive: true) == [
            "kubectl", "--context", "ctx", "-n", "ns", "exec", "-it", "foo-0", "-c", "app", "--", "sh", "-lc", "ls", "sh",
        ])
        let withoutContainer = Executor(location: .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: nil))
        #expect(withoutContainer.argv(script: "ls", arguments: ["/a b"], interactive: false) == [
            "kubectl", "--context", "ctx", "-n", "ns", "exec", "-i", "foo-0", "--", "sh", "-lc", "ls", "sh", "/a b",
        ])
    }

    @Test func customPrefixIsSplitOnSpaces() {
        let executor = Executor(location: .custom(prefix: "  container  exec -i siding-spike "))
        #expect(executor.argv(script: "ls", interactive: false) == [
            "container", "exec", "-i", "siding-spike", "sh", "-lc", "ls", "sh",
        ])
        // 対話のときも前置きはそのまま使う (-it は利用者が書く)
        #expect(executor.argv(script: "ls", interactive: true) == [
            "container", "exec", "-i", "siding-spike", "sh", "-lc", "ls", "sh",
        ])
    }

    @Test func customPrefixDropsTTYWhenNotInteractive() {
        // 利用者はターミナル用に -it を書く。準備などの TTY なしの実行では -t を外す
        let executor = Executor(location: .custom(prefix: "container exec -it siding-spike"))
        #expect(executor.argv(script: "ls", interactive: false) == ["container", "exec", "-i", "siding-spike", "sh", "-lc", "ls", "sh"])
        #expect(executor.argv(script: "ls", interactive: true) == ["container", "exec", "-it", "siding-spike", "sh", "-lc", "ls", "sh"])
        let other = Executor(location: .custom(prefix: "docker exec -ti -t --tty -e A=1 c"))
        #expect(other.argv(script: "ls", interactive: false) == ["docker", "exec", "-i", "-e", "A=1", "c", "sh", "-lc", "ls", "sh"])
    }

    @Test func processRunnerCapturesStatusAndOutput() async throws {
        let result = try await runner.run(["/bin/sh", "-lc", "echo out; echo err >&2; exit 3"])
        #expect(result == CommandResult(status: 3, stdout: "out\n", stderr: "err\n"))
    }

    @Test func processRunnerFindsExecutableInPath() async throws {
        let result = try await runner.run(["sh", "-c", "printf ok"])
        #expect(result == CommandResult(status: 0, stdout: "ok", stderr: ""))
    }

    @Test func processRunnerHandlesLargeOutput() async throws {
        // パイプのバッファ (64KB) より大きい出力でも詰まらない
        let result = try await runner.run(["/bin/sh", "-c", "head -c 300000 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero | tr '\\0' b >&2"])
        #expect(result.stdout.count == 300_000)
        #expect(result.stderr.count == 300_000)
    }

    @Test func processRunnerThrowsWhenExecutableIsMissing() async {
        await #expect(throws: (any Error).self) {
            _ = try await runner.run(["siding-no-such-command-xyz"])
        }
    }
}
