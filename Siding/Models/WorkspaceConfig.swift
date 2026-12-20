import Foundation

/// リポジトリ (`owner/name`) のチェックアウトがどこにあり、Siding の作業ファイルをどこに置くか。
/// パスはどれもコマンドが実行される側 (ローカルなら Mac、Pod なら Pod の中) のパス。
/// 同じリポジトリをローカルと Pod の両方に clone していることがあるので、1 つのリポジトリに複数持てる
nonisolated struct WorkspaceConfig: Codable, Hashable, Sendable, Identifiable {
    enum Location: Codable, Hashable, Sendable {
        /// Mac のローカルディスク
        case local
        /// `kubectl exec` で入る Pod
        case kubernetes(context: String, namespace: String, pod: String, container: String?)
        /// `docker exec` などで入るコンテナ
        case container(engine: ContainerEngine, name: String)
    }

    /// コンテナを操作するコマンド。どれも `<コマンド> exec [-i] [-t] <コンテナ名> <コマンド…>` の形で実行する
    enum ContainerEngine: String, Codable, CaseIterable, Sendable {
        case docker, podman
        /// apple/container
        case container

        /// 実行するコマンドの名前
        var command: String { rawValue }

        var label: String {
            switch self {
            case .docker: "Docker"
            case .podman: "Podman"
            case .container: "apple/container"
            }
        }
    }

    /// worktree を初めて作るときにチェックアウトするディレクトリの組
    struct CheckoutProfile: Codable, Hashable, Sendable, Identifiable {
        var id: UUID
        var name: String
        /// リポジトリのルートからの相対パス (`apps/web` など)。1 つ以上
        var directories: [String]
    }

    /// 置き場所ごとの ID。Claude のセッションの記録のキーに使う
    var id: UUID
    /// 置き場所の名前 (「ローカル」「Pod」など)。PR を開くときに選ぶ
    var name: String
    /// `owner/name`
    var repository: String
    var location: Location
    /// チェックアウトのパス
    var repositoryPath: String
    /// Siding の作業ディレクトリ。リポジトリの外に置く
    var workRoot: String
    /// worktree を作った直後に worktree の中で実行するコマンド (`pnpm install` など)
    var setupCommand: String?
    /// 1 つ以上あれば、worktree を初めて作るときにどれを使うか (またはすべてか) を選ぶ
    var checkoutProfiles: [CheckoutProfile]
    /// worktree を初めて作るときに、リポジトリのパスから worktree の同じ場所へコピーするファイル。
    /// リポジトリのルートからの相対パス (`foo/.npmrc` など)。親ディレクトリが worktree にないファイルはコピーしない
    var copyFiles: [String]
    /// claude の実行ファイルのフルパス。nil なら PATH から `claude` を探す
    var claudePath: String?

    /// 起動する claude のコマンド
    var claudeExecutable: String { claudePath ?? "claude" }

    /// チェックアウトの設定を、名前が PR のタイトルに入っているもの (タイトルが `[foo] …` なら foo) を先に、ほかは設定した順に並べる
    func checkoutProfiles(forPRTitle title: String) -> [CheckoutProfile] {
        let inTitle = { (profile: CheckoutProfile) in title.localizedCaseInsensitiveContains(profile.name) }
        return checkoutProfiles.filter(inTitle) + checkoutProfiles.filter { !inTitle($0) }
    }

    /// - Parameter name: 空なら置き場所の既定の名前 (ローカル / Pod 名 / コンテナ)
    init(
        id: UUID = UUID(), name: String = "", repository: String, location: Location,
        repositoryPath: String, workRoot: String, setupCommand: String?,
        checkoutProfiles: [CheckoutProfile] = [], copyFiles: [String] = [], claudePath: String? = nil
    ) {
        self.id = id
        self.name = name.isEmpty ? location.defaultName : name
        self.repository = repository
        self.location = location
        self.repositoryPath = repositoryPath
        self.workRoot = workRoot
        self.setupCommand = setupCommand
        self.checkoutProfiles = checkoutProfiles
        self.copyFiles = copyFiles
        self.claudePath = claudePath
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, repository, location, repositoryPath, workRoot, setupCommand, checkoutProfiles, copyFiles, claudePath
    }

    /// id と name がなかったころ (置き場所がリポジトリごとに 1 つだった) や、チェックアウトの設定やコピーするファイルや claude のパスがなかったころの保存データも読む
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let location = try c.decode(Location.self, forKey: .location)
        self.init(
            id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
            repository: try c.decode(String.self, forKey: .repository),
            location: location,
            repositoryPath: try c.decode(String.self, forKey: .repositoryPath),
            workRoot: try c.decode(String.self, forKey: .workRoot),
            setupCommand: try c.decodeIfPresent(String.self, forKey: .setupCommand),
            checkoutProfiles: try c.decodeIfPresent([CheckoutProfile].self, forKey: .checkoutProfiles) ?? [],
            copyFiles: try c.decodeIfPresent([String].self, forKey: .copyFiles) ?? [],
            claudePath: try c.decodeIfPresent(String.self, forKey: .claudePath)
        )
    }

    /// `<workRoot>/<owner>/<name>`。PR ごとのディレクトリがこの下に並ぶ
    var repositoryDirectory: String {
        "\(trimmedWorkRoot)/\(repository)"
    }

    /// `<workRoot>/<owner>/<name>/pr-<number>`。消すときにも使うので、検査済みの ref の owner と name から作る
    func prDirectory(_ ref: PRRef) -> String {
        "\(trimmedWorkRoot)/\(ref.owner)/\(ref.name)/pr-\(ref.number)"
    }

    private var trimmedWorkRoot: String {
        var root = workRoot
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        return root
    }

    func worktreePath(_ ref: PRRef) -> String {
        prDirectory(ref) + "/worktree"
    }

    /// Siding が使う worktree の中のディレクトリ。中の `.gitignore` (`*`) でディレクトリごと git から無視される。
    /// Claude Code のサンドボックスはカレントディレクトリ (worktree) の外に書き込めないので、worktree の中に置く
    func sidingDirectory(_ ref: PRRef) -> String {
        worktreePath(ref) + "/.siding"
    }

    /// Claude が書く指摘ファイル
    func findingsPath(_ ref: PRRef) -> String {
        sidingDirectory(ref) + "/findings.json"
    }
}

nonisolated extension WorkspaceConfig.Location {
    /// 置き場所の名前の既定値。Kubernetes は Pod ごとに分けて使うので Pod 名にする
    var defaultName: String {
        if case .kubernetes(_, _, let pod, _) = self { return pod }
        return kindLabel
    }

    /// 種類の名前
    var kindLabel: String {
        switch self {
        case .local: "ローカル"
        case .kubernetes: "Kubernetes"
        case .container: "コンテナ"
        }
    }

    /// コンテナ名として使えるか。`-` で始まる名前は `exec` のオプションとして読まれるので弾く
    static func isValidContainerName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && !name.contains(where: \.isWhitespace)
    }
}

nonisolated extension WorkspaceConfig.Location {
    /// シェルスクリプトをこの場所で実行する argv。ローカルならそのまま、それ以外は前置きコマンド (`kubectl exec ...` など) を付ける。
    /// 実行はしない (`CommandRunner` で実行するか、ターミナルに渡す)。
    ///
    /// スクリプトは中身の変わらない文字列にし、パスやプロンプトなどの値は `arguments` で渡す。
    /// 値は `sh -lc <script> sh <arguments...>` の位置パラメータ ($1 以降) になるので、シェルに解釈されない
    /// - Parameters:
    ///   - script: 実行するスクリプト。値を埋め込まず、`"$1"` などで `arguments` を参照する
    ///   - arguments: スクリプトの位置パラメータ ($1 以降)
    ///   - interactive: ターミナルで使う (TTY が必要) とき true
    func shellArgv(script: String, arguments: [String] = [], interactive: Bool) -> [String] {
        // $0 は sh のエラーメッセージに出る名前
        let shellArguments = ["-lc", script, "sh"] + arguments
        switch self {
        case .local:
            return ["/bin/sh"] + shellArguments
        case .kubernetes(let context, let namespace, let pod, let container):
            var argv = ["kubectl", "--context", context, "-n", namespace, "exec", interactive ? "-it" : "-i", pod]
            if let container { argv += ["-c", container] }
            return argv + ["--", "sh"] + shellArguments
        case .container(let engine, let name):
            return [engine.command, "exec", interactive ? "-it" : "-i", name, "sh"] + shellArguments
        }
    }
}
