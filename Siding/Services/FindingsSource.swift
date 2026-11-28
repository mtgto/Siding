import Foundation

/// Claude が書く指摘ファイルの読み取り口
nonisolated protocol FindingsSource: Sendable {
    /// ファイルの中身。ファイルがなければ nil
    func read() async throws -> Data?
}

/// Mac のローカルディスクにある指摘ファイル
nonisolated struct LocalFindingsSource: FindingsSource {
    let path: String

    func read() async throws -> Data? {
        try await Self.load(path)
    }

    @concurrent
    private static func load(_ path: String) async throws -> Data? {
        do {
            return try Data(contentsOf: URL(filePath: path))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}

/// Pod など、コマンドを通して読む指摘ファイル
nonisolated struct CommandFindingsSource: FindingsSource {
    /// ファイルがないときの終了コード
    static let missingStatus: Int32 = 3

    let executor: Executor
    let path: String
    let runner: any CommandRunner

    init(config: WorkspaceConfig, ref: PRRef, runner: any CommandRunner) {
        executor = Executor(location: config.location)
        path = config.findingsPath(ref)
        self.runner = runner
    }

    static func script(path: String) -> String {
        let quoted = ShellQuote.quote(path)
        return "if [ -e \(quoted) ]; then cat \(quoted); else exit \(missingStatus); fi"
    }

    func read() async throws -> Data? {
        let argv = executor.argv(script: Self.script(path: path), interactive: false)
        let result = try await runner.run(argv)
        switch result.status {
        case 0: return Data(result.stdout.utf8)
        case Self.missingStatus: return nil
        default: throw ExecutorError.failed(argv: argv, result: result)
        }
    }
}

nonisolated enum FindingsSources {
    static func make(config: WorkspaceConfig, ref: PRRef, runner: any CommandRunner) -> any FindingsSource {
        switch config.location {
        case .local: LocalFindingsSource(path: config.findingsPath(ref))
        case .kubernetes, .custom: CommandFindingsSource(config: config, ref: ref, runner: runner)
        }
    }

    /// ローカルは安く読めるので短く、コマンド越しは長くする
    static func pollInterval(for location: WorkspaceConfig.Location) -> Duration {
        switch location {
        case .local: .seconds(1)
        case .kubernetes, .custom: .seconds(3)
        }
    }
}
