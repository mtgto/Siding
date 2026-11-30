import SwiftUI

/// 設定ウィンドウの「Claude」タブ。リポジトリの置き場所を追加・編集・削除する。
/// 同じリポジトリに複数の置き場所 (ローカルと Pod など) を持てる
struct WorkspaceSettingsView: View {
    @State private var store = WorkspaceConfigStore.shared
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
    var workRoot = WorkspaceConfig.defaultLocalWorkRoot
    var setupCommand = ""

    init() {}

    init(_ config: WorkspaceConfig) {
        id = config.id
        name = config.name
        repository = config.repository
        repositoryPath = config.repositoryPath
        workRoot = config.workRoot
        setupCommand = config.setupCommand ?? ""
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
        let setup = Self.trimmed(setupCommand)
        return WorkspaceConfig(
            id: id, name: Self.trimmed(name), repository: repository, location: location,
            repositoryPath: repositoryPath, workRoot: workRoot,
            setupCommand: setup.isEmpty ? nil : setup
        )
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
                TextField("名前", text: $draft.name, prompt: Text("省略すると種類の名前 (例: ローカル、Pod)"))
                Picker("置き場所", selection: $draft.kind) {
                    ForEach(WorkspaceConfigDraft.Kind.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: draft.kind) { old, new in
                    // ローカルの既定値はリモートでは意味がないので空にする (リモートでは必須)
                    if old == .local, draft.workRoot == WorkspaceConfig.defaultLocalWorkRoot { draft.workRoot = "" }
                    if new == .local, draft.workRoot.isEmpty { draft.workRoot = WorkspaceConfig.defaultLocalWorkRoot }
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
                    TextField("リポジトリのパス", text: $draft.repositoryPath, prompt: Text(draft.kind == .local ? "/Users/you/src/app" : "/app"))
                    TextField("作業ディレクトリ", text: $draft.workRoot, prompt: Text(draft.kind == .local ? "" : "/data/siding"))
                    TextField("初期化コマンド", text: $draft.setupCommand, prompt: Text("省略可 (例: pnpm install)"))
                        .font(.body.monospaced())
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("リポジトリのパス: このリポジトリを git clone したディレクトリ。Siding はここから PR の head を fetch するだけで、チェックアウトは変えません。")
                        Text("作業ディレクトリ: Siding が PR ごとの worktree (作業ディレクトリ/owner/name/pr-番号/worktree) と指摘ファイルを作るディレクトリ。リポジトリの外を指定してください。")
                        Text("初期化コマンド: worktree を作った直後に、worktree の中で 1 回だけ実行します。")
                        Text(draft.kind == .local
                             ? "パスはどれも Mac 上のパスです。"
                             : "パスはどれもコンテナ (Pod) の中のパスです。作業ディレクトリは永続ボリュームの上を指定してください。")
                    }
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
