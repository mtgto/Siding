import Foundation

nonisolated struct CommandResult: Sendable, Equatable {
    let status: Int32
    let stdout: String
    let stderr: String
}

nonisolated protocol CommandRunner: Sendable {
    func run(_ argv: [String]) async throws -> CommandResult
}

nonisolated enum CommandError: Error {
    case failed(argv: [String], result: CommandResult)
    case executableNotFound(String)
}

extension CommandError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .failed(let argv, let result):
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(argv.first ?? "") が終了コード \(result.status) で失敗しました" + (message.isEmpty ? "" : ": \(message)")
        case .executableNotFound(let name):
            return "\(name) が見つかりません (ログインシェルの PATH を探しました)"
        }
    }
}

/// `Process` でコマンドを実行する。環境変数はログインシェルのもの
nonisolated struct ProcessRunner: CommandRunner {
    /// nil ならログインシェルの環境変数 (取得できなければこのプロセスの環境変数)
    let environment: [String: String]?

    init(environment: [String: String]? = nil) {
        self.environment = environment
    }

    /// 子プロセスに渡す環境変数
    static func resolvedEnvironment(_ environment: [String: String]?) async -> [String: String] {
        if let environment { return environment }
        return (try? await LoginShellEnvironment.shared.value) ?? ProcessInfo.processInfo.environment
    }

    /// `name` が絶対パスでなければ PATH から探す
    static func resolveExecutable(_ name: String, path: String?) -> String? {
        if name.hasPrefix("/") { return name }
        for dir in (path ?? "").split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    func run(_ argv: [String]) async throws -> CommandResult {
        guard let name = argv.first else { throw CommandError.executableNotFound("") }
        let env = await Self.resolvedEnvironment(environment)
        guard let executable = Self.resolveExecutable(name, path: env["PATH"]) else {
            throw CommandError.executableNotFound(name)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(argv.dropFirst())
        process.environment = env
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        try process.run()
        return try await withTaskCancellationHandler {
            // 両方を同時に読まないと、片方のパイプが詰まって止まる
            async let out = Task.detached { try stdout.fileHandleForReading.readToEnd() ?? Data() }.value
            async let err = Task.detached { try stderr.fileHandleForReading.readToEnd() ?? Data() }.value
            let (outData, errData) = try await (out, err)
            await Task.detached { process.waitUntilExit() }.value
            return CommandResult(
                status: process.terminationStatus,
                stdout: String(decoding: outData, as: UTF8.self),
                stderr: String(decoding: errData, as: UTF8.self)
            )
        } onCancel: {
            process.terminate()
        }
    }
}
