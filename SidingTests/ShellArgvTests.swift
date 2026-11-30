import Foundation
import Testing
@testable import Siding

/// `WorkspaceConfig.Location.shellArgv` が組み立てる argv
struct ShellArgvTests {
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
        let argv = WorkspaceConfig.Location.local.shellArgv(script: #"printf %s "$1""#, arguments: [value], interactive: false)
        let result = try await runner.run(argv)
        #expect(result.status == 0)
        #expect(result.stdout == value)
    }

    @Test func localArgvUsesLoginShell() {
        let location: WorkspaceConfig.Location = .local
        #expect(location.shellArgv(script: "echo hi", interactive: false) == ["/bin/sh", "-lc", "echo hi", "sh"])
        #expect(location.shellArgv(script: "echo \"$1\"", arguments: ["a b"], interactive: true) == ["/bin/sh", "-lc", "echo \"$1\"", "sh", "a b"])
    }

    @Test func kubernetesArgvWithAndWithoutContainer() {
        let withContainer: WorkspaceConfig.Location = .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: "app")
        #expect(withContainer.shellArgv(script: "ls", interactive: true) == [
            "kubectl", "--context", "ctx", "-n", "ns", "exec", "-it", "foo-0", "-c", "app", "--", "sh", "-lc", "ls", "sh",
        ])
        let withoutContainer: WorkspaceConfig.Location = .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: nil)
        #expect(withoutContainer.shellArgv(script: "ls", arguments: ["/a b"], interactive: false) == [
            "kubectl", "--context", "ctx", "-n", "ns", "exec", "-i", "foo-0", "--", "sh", "-lc", "ls", "sh", "/a b",
        ])
    }

    @Test(arguments: WorkspaceConfig.ContainerEngine.allCases)
    func containerArgvUsesEngineExec(_ engine: WorkspaceConfig.ContainerEngine) {
        let location: WorkspaceConfig.Location = .container(engine: engine, name: "siding-dev")
        #expect(location.shellArgv(script: "ls", arguments: ["/a b"], interactive: true) == [
            engine.command, "exec", "-it", "siding-dev", "sh", "-lc", "ls", "sh", "/a b",
        ])
        // TTY のいらない実行 (worktree の準備など) では -t を付けない
        #expect(location.shellArgv(script: "ls", interactive: false) == [
            engine.command, "exec", "-i", "siding-dev", "sh", "-lc", "ls", "sh",
        ])
    }
}
