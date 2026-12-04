import Foundation

/// worktree を VS Code で開く
nonisolated struct VSCodeLauncher {
    /// UserDefaults のキー。VS Code のコマンド (設定の「一般」で登録する。空ならログインシェルの PATH の `code`)
    static let commandKey = "VSCodeCommand"

    /// nil ならログインシェルの環境変数 (取得できなければこのプロセスの環境変数)
    let environment: [String: String]?

    init(environment: [String: String]? = nil) {
        self.environment = environment
    }

    /// `command` (空なら `code`) に `path` を渡して実行し、終了を待つ。0 以外で終了したら `CommandError.failed` を投げる
    func open(_ path: String, command: String) async throws {
        let command = command.trimmingCharacters(in: .whitespaces)
        let name = command.isEmpty ? "code" : command
        let env = await ProcessRunner.resolvedEnvironment(environment)
        guard let executable = ProcessRunner.resolveExecutable(name, path: env["PATH"]) else {
            throw CommandError.executableNotFound(name)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [path]
        process.environment = env
        // code は VS Code を子プロセスで起動することがあり、その子は code より長く動く。
        // パイプを渡すとその子が持ち続けて読み終わらないので、どれもつながない
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            throw CommandError.failed(argv: [name, path], result: CommandResult(status: status, stdout: "", stderr: ""))
        }
    }
}
