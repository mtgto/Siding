import Foundation

/// シェルスクリプトを「ローカルでそのまま」か「前置きコマンド (`kubectl exec ...` など) を付けて」実行する argv を組み立てる。
/// Swift の並行処理の `Executor` プロトコルと同じ名前だが、このモジュールの中ではこちらが優先される。
///
/// スクリプトは中身の変わらない文字列にし、パスやプロンプトなどの値は `arguments` で渡す。
/// 値は `sh -lc <script> sh <arguments...>` の位置パラメータ ($1 以降) になるので、シェルに解釈されない
nonisolated struct Executor: Sendable {
    let location: WorkspaceConfig.Location

    /// - Parameters:
    ///   - script: 実行するスクリプト。値を埋め込まず、`"$1"` などで `arguments` を参照する
    ///   - arguments: スクリプトの位置パラメータ ($1 以降)
    ///   - interactive: ターミナルで使う (TTY が必要) とき true
    func argv(script: String, arguments: [String] = [], interactive: Bool) -> [String] {
        // $0 は sh のエラーメッセージに出る名前
        let shellArguments = ["-lc", script, "sh"] + arguments
        switch location {
        case .local:
            return ["/bin/sh"] + shellArguments
        case .kubernetes(let context, let namespace, let pod, let container):
            var argv = ["kubectl", "--context", context, "-n", namespace, "exec", interactive ? "-it" : "-i", pod]
            if let container { argv += ["-c", container] }
            return argv + ["--", "sh"] + shellArguments
        case .custom(let prefix):
            // 前置きは利用者が書いた信頼できる値なので、空白で分けるだけにする。-it は利用者がターミナル用に書く。
            // 前置きのコマンドは、後ろの引数をそのまま (つなげてシェルで解釈し直さずに) 実行するもの (`docker exec` など) に限る。
            // `ssh` のように引数をつなげてリモートのシェルに渡すものでは、位置パラメータが分割されて壊れる
            // TTY なしで実行するとき (worktree の準備など) は、TTY を要求すると失敗したり出力に CR が混ざったりするので -t を外す
            var words = prefix.split(whereSeparator: \.isWhitespace).map(String.init)
            if !interactive {
                words = words.compactMap { word in
                    switch word {
                    case "-it", "-ti": "-i"
                    case "-t", "--tty": nil
                    default: word
                    }
                }
            }
            return words + ["sh"] + shellArguments
        }
    }
}

nonisolated struct CommandResult: Sendable, Equatable {
    let status: Int32
    let stdout: String
    let stderr: String
}

nonisolated protocol CommandRunner: Sendable {
    func run(_ argv: [String]) async throws -> CommandResult
}

nonisolated enum ExecutorError: Error {
    case failed(argv: [String], result: CommandResult)
    case executableNotFound(String)
}

extension ExecutorError: LocalizedError {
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
        guard let name = argv.first else { throw ExecutorError.executableNotFound("") }
        let env = await Self.resolvedEnvironment(environment)
        guard let executable = Self.resolveExecutable(name, path: env["PATH"]) else {
            throw ExecutorError.executableNotFound(name)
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
