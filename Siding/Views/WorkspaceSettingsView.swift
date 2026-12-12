import SwiftUI

/// 設定ウィンドウの「Claude」タブ。リポジトリの置き場所を追加・編集・削除する。
/// 同じリポジトリに複数の置き場所 (ローカルと Pod など) を持てる
struct WorkspaceSettingsView: View {
    @State private var store = LiveStorage.workspaceConfigs
    @State private var selection: UUID?
    @State private var editing: WorkspaceConfigDraft?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Claude セッションを起動するリポジトリと、そのチェックアウトの置き場所を設定します。同じリポジトリに複数の置き場所を設定すると、PR を開いたときにどれを使うか選べます。設定のないリポジトリでは差分の閲覧だけができます。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List(selection: $selection) {
                ForEach(sortedConfigs) { config in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(config.repository) — \(config.name)")
                        Text(config.location.summary + " — " + config.repositoryPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .tag(config.id)
                }
            }
            .contextMenu(forSelectionType: UUID.self) { items in
                if let id = items.first {
                    Button("編集…") { edit(id) }
                    Button("削除", role: .destructive) { remove(id) }
                }
            } primaryAction: { items in
                if let id = items.first { edit(id) }
            }
            .frame(minHeight: 160)

            HStack {
                Button("追加…") { editing = WorkspaceConfigDraft() }
                Button("編集…") { selection.map(edit) }
                    .disabled(selection == nil)
                Button("削除", role: .destructive) { selection.map(remove) }
                    .disabled(selection == nil)
            }
        }
        .padding()
        .sheet(item: $editing) { draft in
            WorkspaceConfigEditor(draft: draft) { config in
                store.save(config)
                selection = config.id
            }
        }
    }

    private var sortedConfigs: [WorkspaceConfig] {
        store.configs.values.sorted { ($0.repository, $0.name, $0.id.uuidString) < ($1.repository, $1.name, $1.id.uuidString) }
    }

    private func edit(_ id: UUID) {
        guard let config = store.config(id: id) else { return }
        editing = WorkspaceConfigDraft(config)
    }

    private func remove(_ id: UUID) {
        store.remove(id: id)
        if selection == id { selection = nil }
    }
}

extension WorkspaceConfig.Location {
    /// 一覧に出す短い説明
    var summary: String {
        switch self {
        case .local: "ローカル"
        case .kubernetes(let context, let namespace, let pod, _): "Kubernetes \(context)/\(namespace)/\(pod)"
        case .container(let engine, let name): "\(engine.label) \(name)"
        }
    }
}

/// 編集用のフォームの値。Location の連想値を種類ごとに別の欄で持つ
struct WorkspaceConfigDraft: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case local, kubernetes, container
        var id: String { rawValue }
        var label: String {
            switch self {
            case .local: "ローカル"
            case .kubernetes: "Kubernetes"
            case .container: "コンテナ"
            }
        }
    }

    /// 置き場所の id。新規なら新しい id
    var id = UUID()
    var name = ""
    var repository = ""
    var kind = Kind.local
    var context = ""
    var namespace = ""
    var pod = ""
    var container = ""
    var engine = WorkspaceConfig.ContainerEngine.docker
    var containerName = ""
    var repositoryPath = ""
    var workRoot = LiveStorage.localWorkRoot
    var setupCommand = ""
    var claudePath = ""
    var checkoutProfiles: [CheckoutProfileDraft] = []
    /// コピーするファイル。1 行に 1 つ
    var copyFiles = ""

    init() {}

    init(_ config: WorkspaceConfig) {
        id = config.id
        name = config.name
        repository = config.repository
        repositoryPath = config.repositoryPath
        workRoot = config.workRoot
        setupCommand = config.setupCommand ?? ""
        claudePath = config.claudePath ?? ""
        checkoutProfiles = config.checkoutProfiles.map(CheckoutProfileDraft.init)
        copyFiles = config.copyFiles.joined(separator: "\n")
        switch config.location {
        case .local:
            kind = .local
        case .kubernetes(let context, let namespace, let pod, let container):
            kind = .kubernetes
            self.context = context
            self.namespace = namespace
            self.pod = pod
            self.container = container ?? ""
        case .container(let engine, let name):
            kind = .container
            self.engine = engine
            containerName = name
        }
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 必須の欄が埋まっていなければ nil
    var config: WorkspaceConfig? {
        let repository = Self.trimmed(repository)
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        let repositoryPath = Self.trimmed(repositoryPath)
        let workRoot = Self.trimmed(workRoot)
        guard !repositoryPath.isEmpty, !workRoot.isEmpty else { return nil }
        let location: WorkspaceConfig.Location
        switch kind {
        case .local:
            location = .local
        case .kubernetes:
            let context = Self.trimmed(context), namespace = Self.trimmed(namespace), pod = Self.trimmed(pod)
            guard !context.isEmpty, !namespace.isEmpty, !pod.isEmpty else { return nil }
            let container = Self.trimmed(container)
            location = .kubernetes(context: context, namespace: namespace, pod: pod, container: container.isEmpty ? nil : container)
        case .container:
            let name = Self.trimmed(containerName)
            guard WorkspaceConfig.Location.isValidContainerName(name) else { return nil }
            location = .container(engine: engine, name: name)
        }
        let profiles = checkoutProfiles.compactMap(\.profile)
        guard profiles.count == checkoutProfiles.count else { return nil }
        // 先頭の / は付けても付けなくても同じ意味にする
        let copyFiles = copyFiles.split(whereSeparator: \.isNewline)
            .map { line in
                let path = line.trimmingCharacters(in: .whitespaces)
                return String(path.drop { $0 == "/" })
            }
            .filter { !$0.isEmpty }
        let setup = Self.trimmed(setupCommand)
        let claude = Self.trimmed(claudePath)
        return WorkspaceConfig(
            id: id, name: Self.trimmed(name), repository: repository, location: location,
            repositoryPath: repositoryPath, workRoot: workRoot,
            setupCommand: setup.isEmpty ? nil : setup,
            checkoutProfiles: profiles,
            copyFiles: copyFiles,
            claudePath: claude.isEmpty ? nil : claude
        )
    }
}

/// チェックアウトの設定の編集用の値。ディレクトリは 1 行に 1 つ
struct CheckoutProfileDraft: Identifiable {
    var id = UUID()
    var name = ""
    var directories = ""

    init() {}

    init(_ profile: WorkspaceConfig.CheckoutProfile) {
        id = profile.id
        name = profile.name
        directories = profile.directories.joined(separator: "\n")
    }

    /// 名前がないか、ディレクトリが 1 つもなければ nil (ディレクトリが空のときはすべてチェックアウトするので、設定としては作らない)
    var profile: WorkspaceConfig.CheckoutProfile? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let directories = directories.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !name.isEmpty, !directories.isEmpty else { return nil }
        return WorkspaceConfig.CheckoutProfile(id: id, name: name, directories: directories)
    }
}

extension Binding where Value: MutableCollection, Value.Element: Identifiable {
    /// 要素を id で引く Binding。`ForEach($配列)` が渡す Binding は添字で引くので、要素を削除したあとで
    /// 編集中の欄が書き戻すと範囲外になって落ちる。こちらは要素がなくなっていれば element を返し、書き込みは捨てる
    func element(_ element: Value.Element) -> Binding<Value.Element> {
        Binding<Value.Element> {
            wrappedValue.first { $0.id == element.id } ?? element
        } set: { newValue in
            guard let index = wrappedValue.firstIndex(where: { $0.id == element.id }) else { return }
            wrappedValue[index] = newValue
        }
    }
}

private struct WorkspaceConfigEditor: View {
    @State var draft: WorkspaceConfigDraft
    let onSave: (WorkspaceConfig) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("リポジトリ", text: $draft.repository, prompt: Text("owner/name"))
                TextField("名前", text: $draft.name, prompt: Text("省略すると種類の名前 (Kubernetes は Pod 名)"))
                Picker("置き場所", selection: $draft.kind) {
                    ForEach(WorkspaceConfigDraft.Kind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: draft.kind) { old, new in
                    // ローカルの既定値はリモートでは意味がないので空にする (リモートでは必須)
                    if old == .local, draft.workRoot == LiveStorage.localWorkRoot { draft.workRoot = "" }
                    if new == .local, draft.workRoot.isEmpty { draft.workRoot = LiveStorage.localWorkRoot }
                }

                switch draft.kind {
                case .local:
                    EmptyView()
                case .kubernetes:
                    TextField("context", text: $draft.context)
                    TextField("namespace", text: $draft.namespace)
                    TextField("Pod", text: $draft.pod, prompt: Text("foobar-0"))
                    TextField("コンテナ", text: $draft.container, prompt: Text("省略可"))
                case .container:
                    Picker("コマンド", selection: $draft.engine) {
                        ForEach(WorkspaceConfig.ContainerEngine.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    TextField("コンテナ名", text: $draft.containerName, prompt: Text("siding-dev"))
                    Text("`\(draft.engine.command) exec -it <コンテナ名> sh -lc …` で、動いているコンテナの中で実行します。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    PathField(title: "リポジトリのパス", path: $draft.repositoryPath,
                              prompt: draft.kind == .local ? "/Users/you/src/app" : "/app", canChoose: draft.kind == .local)
                    PathField(title: "作業ディレクトリ", path: $draft.workRoot,
                              prompt: draft.kind == .local ? "" : "/data/siding", canChoose: draft.kind == .local)
                    TextField("初期化コマンド", text: $draft.setupCommand, prompt: Text("省略可 (例: pnpm install)"))
                        .font(.body.monospaced())
                    TextField("claude のパス", text: $draft.claudePath, prompt: Text("省略すると PATH の claude"))
                        .font(.body.monospaced())
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("リポジトリのパス: このリポジトリを git clone したディレクトリ。Siding はここから PR の head を fetch するだけで、チェックアウトは変えません。")
                        Text("作業ディレクトリ: Siding が PR ごとの worktree (作業ディレクトリ/owner/name/pr-番号/worktree) と指摘ファイルを作るディレクトリ。リポジトリの外を指定してください。")
                        Text("初期化コマンド: worktree を作った直後に、worktree の中で 1 回だけ実行します。")
                        Text("claude のパス: claude が PATH にないときに、実行ファイルをフルパス (例: /home/you/.local/bin/claude) で指定します。~ は展開しません。")
                        Text(draft.kind == .local
                             ? "パスはどれも Mac 上のパスです。"
                             : "パスはどれもコンテナ (Pod) の中のパスです。作業ディレクトリは永続ボリュームの上を指定してください。")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    ForEach(draft.checkoutProfiles) { profile in
                        let binding = $draft.checkoutProfiles.element(profile)
                        HStack {
                            TextField("名前", text: binding.name, prompt: Text("web"))
                            Button("削除", role: .destructive) { draft.checkoutProfiles.removeAll { $0.id == profile.id } }
                        }
                        LabeledContent("ディレクトリ") {
                            TextEditor(text: binding.directories)
                                .font(.body.monospaced())
                                // grouped の Form は LabeledContent の中身を右寄せにするので、左寄せに戻す
                                .multilineTextAlignment(.leading)
                                .frame(height: 60)
                        }
                    }
                    Button("チェックアウトの設定を追加") { draft.checkoutProfiles.append(CheckoutProfileDraft()) }
                } header: {
                    Text("チェックアウトの設定")
                } footer: {
                    Text("設定があると、worktree を初めて作るときにどれを使うか (またはすべてチェックアウトするか) を選べます。ディレクトリは リポジトリのルートからの相対パスで、1 行に 1 つ書きます。選んだ設定のディレクトリだけを sparse-checkout (cone) でチェックアウトします。cone モードなので、リポジトリのルートと、選んだディレクトリの親にあたる各ディレクトリの直下のファイルもチェックアウトされます。`a/b/c` のような深いパスも指定できます。sparse-checkout の設定を worktree ごとに持つため、git がリポジトリの .git/config に extensions.worktreeConfig = true を書き込みます (worktree を消しても残ります)。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    TextEditor(text: $draft.copyFiles)
                        .font(.body.monospaced())
                        .multilineTextAlignment(.leading)
                        .frame(height: 60)
                } header: {
                    Text("コピーするファイル")
                } footer: {
                    Text("リポジトリのルートからの相対パス (例: foo/.npmrc) を 1 行に 1 つ書きます。worktree を初めて作るとき、初期化コマンドの前に、リポジトリのパスから worktree の同じ場所へコピーします。親ディレクトリが worktree にない (sparse-checkout でチェックアウトしなかった) ファイルや、worktree にすでにあるファイルはコピーしません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let config = draft.config else { return }
                    onSave(config)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.config == nil)
            }
            .padding()
        }
        // 下の説明まで見えるように高さを取る (Kubernetes は欄が多い)
        .frame(width: 560, height: 640)
    }
}

/// パスの入力欄。Mac 上のパス (ローカル) なら「選択…」でディレクトリを選べる
private struct PathField: View {
    let title: String
    @Binding var path: String
    let prompt: String
    let canChoose: Bool

    var body: some View {
        HStack {
            TextField(title, text: $path, prompt: Text(prompt))
            if canChoose {
                Button("選択…", action: choose)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let current = (path as NSString).expandingTildeInPath
        if !current.isEmpty { panel.directoryURL = URL(filePath: current, directoryHint: .isDirectory) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = url.path(percentEncoded: false)
    }
}
