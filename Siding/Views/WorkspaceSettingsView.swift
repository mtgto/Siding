import SwiftUI

/// 設定ウィンドウの「Claude」タブ。リポジトリごとの置き場所を追加・編集・削除する
struct WorkspaceSettingsView: View {
    @State private var store = WorkspaceConfigStore.shared
    @State private var selection: String?
    /// 編集中の設定。新規のときは repository が空
    @State private var editing: WorkspaceConfigDraft?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Claude セッションを起動するリポジトリと、そのチェックアウトの置き場所を設定します。設定のないリポジトリでは差分の閲覧だけができます。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List(selection: $selection) {
                ForEach(store.configs.values.sorted { $0.repository < $1.repository }, id: \.repository) { config in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(config.repository)
                        Text(config.location.summary + " — " + config.repositoryPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .tag(config.repository)
                }
            }
            .contextMenu(forSelectionType: String.self) { items in
                if let repository = items.first {
                    Button("編集…") { edit(repository) }
                    Button("削除", role: .destructive) { remove(repository) }
                }
            } primaryAction: { items in
                if let repository = items.first { edit(repository) }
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
                // リポジトリ名を変えたら古い設定は消す
                if let original = draft.originalRepository, original != config.repository {
                    store.remove(repository: original)
                }
                store.save(config)
                selection = config.repository
            }
        }
    }

    private func edit(_ repository: String) {
        guard let config = store.config(for: repository) else { return }
        editing = WorkspaceConfigDraft(config)
    }

    private func remove(_ repository: String) {
        store.remove(repository: repository)
        if selection == repository { selection = nil }
    }
}

extension WorkspaceConfig.Location {
    /// 一覧に出す短い説明
    var summary: String {
        switch self {
        case .local: "ローカル"
        case .kubernetes(let context, let namespace, let pod, _): "Kubernetes \(context)/\(namespace)/\(pod)"
        case .custom(let prefix): "カスタム: \(prefix)"
        }
    }
}

/// 編集用のフォームの値。Location の連想値を種類ごとに別の欄で持つ
struct WorkspaceConfigDraft: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case local, kubernetes, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .local: "ローカル"
            case .kubernetes: "Kubernetes"
            case .custom: "カスタム"
            }
        }
    }

    let id = UUID()
    /// 編集前のリポジトリ名。新規なら nil
    var originalRepository: String?
    var repository = ""
    var kind = Kind.local
    var context = ""
    var namespace = ""
    var pod = ""
    var container = ""
    var prefix = ""
    var repositoryPath = ""
    var workRoot = WorkspaceConfig.defaultLocalWorkRoot
    var setupCommand = ""

    init() {}

    init(_ config: WorkspaceConfig) {
        originalRepository = config.repository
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
        case .custom(let prefix):
            kind = .custom
            self.prefix = prefix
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
        case .custom:
            let prefix = Self.trimmed(prefix)
            guard !prefix.isEmpty else { return nil }
            location = .custom(prefix: prefix)
        }
        let setup = Self.trimmed(setupCommand)
        return WorkspaceConfig(
            repository: repository, location: location,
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
                case .custom:
                    TextField("前置きコマンド", text: $draft.prefix, prompt: Text("container exec -i siding-spike"))
                        .font(.body.monospaced())
                    Text("この後ろに `sh -lc <スクリプト>` を付けて実行します。ターミナル用に `-it` を付けてください (例: `container exec -it siding-spike`)。worktree の準備など TTY のいらない実行では `-t` を外します。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("リポジトリのパス", text: $draft.repositoryPath)
                    TextField("作業ディレクトリ", text: $draft.workRoot)
                    TextField("初期化コマンド", text: $draft.setupCommand, prompt: Text("省略可 (例: pnpm install)"))
                        .font(.body.monospaced())
                } footer: {
                    Text(draft.kind == .local
                         ? "パスは Mac 上のパスです。PR ごとの worktree は「作業ディレクトリ/owner/name/pr-番号/worktree」に作ります。"
                         : "パスはコンテナ (Pod) の中のパスです。作業ディレクトリは永続ボリュームの上を指定してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        .frame(width: 520)
    }
}
