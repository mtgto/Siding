import Foundation

/// リポジトリ (`owner/name`) のチェックアウトがどこにあり、Siding の作業ファイルをどこに置くか。
/// パスはどれもコマンドが実行される側 (ローカルなら Mac、Pod なら Pod の中) のパス。
/// 同じリポジトリをローカルと Pod の両方に clone していることがあるので、1 つのリポジトリに複数持てる
nonisolated struct WorkspaceConfig: Codable, Hashable, Sendable, Identifiable {
    enum Location: Hashable, Sendable {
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

    /// - Parameter name: 空なら置き場所の種類の名前 (ローカル / Kubernetes / カスタム)
    init(
        id: UUID = UUID(), name: String = "", repository: String, location: Location,
        repositoryPath: String, workRoot: String, setupCommand: String?
    ) {
        self.id = id
        self.name = name.isEmpty ? location.kindLabel : name
        self.repository = repository
        self.location = location
        self.repositoryPath = repositoryPath
        self.workRoot = workRoot
        self.setupCommand = setupCommand
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, repository, location, repositoryPath, workRoot, setupCommand
    }

    /// id と name がなかったころ (置き場所がリポジトリごとに 1 つだった) の保存データも読む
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
            setupCommand: try c.decodeIfPresent(String.self, forKey: .setupCommand)
        )
    }

    /// `<workRoot>/<owner>/<name>/pr-<number>`
    func prDirectory(_ ref: PRRef) -> String {
        var root = workRoot
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        return "\(root)/\(ref.owner)/\(ref.name)/pr-\(ref.number)"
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

    /// ローカルのときの作業ディレクトリの既定値
    static var defaultLocalWorkRoot: String {
        URL.applicationSupportDirectory.appending(path: "Siding/worktrees").path(percentEncoded: false)
    }
}

nonisolated extension WorkspaceConfig.Location {
    /// 種類の名前。置き場所の名前の既定値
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

/// 保存形式は Swift が enum に合成する形 (`{"kubernetes": {"context": ...}}` など) と同じ。
/// 前置きコマンドを自由に書けたころの `{"custom": {"prefix": ...}}` も、コンテナを指すものなら読む
nonisolated extension WorkspaceConfig.Location: Codable {
    private enum CodingKeys: String, CodingKey {
        case local, kubernetes, container, custom
    }

    private enum KubernetesKeys: String, CodingKey {
        case context, namespace, pod, container
    }

    private enum ContainerKeys: String, CodingKey {
        case engine, name
    }

    private enum CustomKeys: String, CodingKey {
        case prefix
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.allKeys.count == 1, let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "置き場所の種類がひとつではありません"))
        }
        switch key {
        case .local:
            self = .local
        case .kubernetes:
            let k = try c.nestedContainer(keyedBy: KubernetesKeys.self, forKey: .kubernetes)
            self = .kubernetes(
                context: try k.decode(String.self, forKey: .context),
                namespace: try k.decode(String.self, forKey: .namespace),
                pod: try k.decode(String.self, forKey: .pod),
                container: try k.decodeIfPresent(String.self, forKey: .container)
            )
        case .container:
            let k = try c.nestedContainer(keyedBy: ContainerKeys.self, forKey: .container)
            self = .container(
                engine: try k.decode(WorkspaceConfig.ContainerEngine.self, forKey: .engine),
                name: try k.decode(String.self, forKey: .name)
            )
        case .custom:
            let k = try c.nestedContainer(keyedBy: CustomKeys.self, forKey: .custom)
            let prefix = try k.decode(String.self, forKey: .prefix)
            guard let location = Self.migrating(prefix: prefix) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .prefix, in: k, debugDescription: "コンテナを指していない前置きコマンドは読めません: \(prefix)")
            }
            self = location
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .local:
            // 合成される形と同じく空のオブジェクト ({"local": {}}) にする
            _ = c.nestedContainer(keyedBy: CodingKeys.self, forKey: .local)
        case .kubernetes(let context, let namespace, let pod, let container):
            var k = c.nestedContainer(keyedBy: KubernetesKeys.self, forKey: .kubernetes)
            try k.encode(context, forKey: .context)
            try k.encode(namespace, forKey: .namespace)
            try k.encode(pod, forKey: .pod)
            try k.encodeIfPresent(container, forKey: .container)
        case .container(let engine, let name):
            var k = c.nestedContainer(keyedBy: ContainerKeys.self, forKey: .container)
            try k.encode(engine, forKey: .engine)
            try k.encode(name, forKey: .name)
        }
    }

    /// 前置きコマンドが `<docker | podman | container> exec <-i や -t> <コンテナ名>` の形なら、コンテナの置き場所にする
    static func migrating(prefix: String) -> Self? {
        let words = prefix.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 3, let engine = WorkspaceConfig.ContainerEngine(rawValue: words[0]), words[1] == "exec",
              let name = words.last, isValidContainerName(name)
        else { return nil }
        let ttyFlags: Set = ["-i", "-t", "-it", "-ti", "--interactive", "--tty"]
        guard words.dropFirst(2).dropLast().allSatisfy(ttyFlags.contains) else { return nil }
        return .container(engine: engine, name: name)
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
