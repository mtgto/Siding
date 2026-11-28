import Foundation

/// Finder から起動したアプリはシェルの PATH などを引き継がないので、ログインシェルを起動して環境変数を取り出す。
/// 子プロセス (`claude`、`git`、`kubectl` など) にはこの環境変数を渡す。
nonisolated enum LoginShellEnvironment {
    enum LoadError: Error {
        case markerNotFound(output: String)
    }

    /// シェルの起動時に何か出力されても区別できるように、env の前に出す目印
    static let marker = "__SIDING_ENV_BEGIN__"

    /// アプリ全体で 1 回だけ取得する
    static let shared: Task<[String: String], Error> = Task.detached { try await load() }

    static func load() async throws -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lic", "printf '%s' \(marker); env -0"]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = try await Task.detached {
            let data = try stdout.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            return data
        }.value
        let output = String(decoding: data, as: UTF8.self)
        guard let env = parse(output) else {
            throw LoadError.markerNotFound(output: output)
        }
        return env
    }

    /// `printf '%s' <目印>; env -0` の出力を辞書にする。目印より前 (シェルの起動メッセージ) は捨てる。目印がなければ nil
    static func parse(_ output: String) -> [String: String]? {
        guard let range = output.range(of: marker) else { return nil }
        var result: [String: String] = [:]
        for entry in output[range.upperBound...].split(separator: "\0") {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            result[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
        }
        return result
    }
}
