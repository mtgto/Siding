import Foundation
import Testing
@testable import Siding

struct ProcessRunnerTests {
    private let runner = ProcessRunner(environment: ProcessInfo.processInfo.environment)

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
