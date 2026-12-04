import Foundation
import Testing
@testable import Siding

struct VSCodeLauncherTests {
    @Test func emptyCommandRunsCodeFromPathWithTheWorktreePath() async throws {
        let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 受け取った引数を同じディレクトリの received に書く code
        let code = dir.appending(path: "code")
        try "#!/bin/sh\nprintf '%s' \"$1\" > \"${0%/*}/received\"\n".write(to: code, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: code.path)

        try await VSCodeLauncher(environment: ["PATH": dir.path]).open("/work/pr-12/worktree", command: "")

        #expect(try String(contentsOf: dir.appending(path: "received"), encoding: .utf8) == "/work/pr-12/worktree")
    }

    @Test func missingCodeThrowsExecutableNotFound() async {
        let launcher = VSCodeLauncher(environment: ["PATH": "/siding-no-such-dir"])
        let error = await #expect(throws: CommandError.self) {
            try await launcher.open("/tmp", command: "")
        }
        guard case .executableNotFound(let name) = error else {
            Issue.record("expected executableNotFound, got \(String(describing: error))")
            return
        }
        #expect(name == "code")
    }

    @Test func fullPathIsRunWithoutLookingAtPath() async throws {
        try await VSCodeLauncher(environment: ["PATH": ""]).open("/tmp", command: "/usr/bin/true")
    }

    @Test func nonZeroExitThrowsFailedWithStatus() async {
        let launcher = VSCodeLauncher(environment: ["PATH": ""])
        let error = await #expect(throws: CommandError.self) {
            try await launcher.open("/tmp", command: "/usr/bin/false")
        }
        guard case .failed(_, let result) = error else {
            Issue.record("expected failed, got \(String(describing: error))")
            return
        }
        #expect(result.status == 1)
    }
}
