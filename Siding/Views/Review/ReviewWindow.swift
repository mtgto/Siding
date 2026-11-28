import SwiftUI
import WebKit

/// PR 1 つ分のレビューウィンドウ。左にファイルツリー、右に差分ビュー (PR概要 / 1 ファイルの差分)。
struct ReviewWindow: View {
    let ref: PRRef
    @State private var session: ReviewSession?
    @State private var web = DiffWebController()
    @State private var quickOpenIndex: FuzzyIndex?
    @State private var isQuickOpenPresented = false
    /// この PR の Claude Code セッション。再読み込みしても作り直さない
    @State private var claude: ClaudePane?
    @State private var workspaceConfigs = WorkspaceConfigStore.shared
    /// このウィンドウで選んだ置き場所。置き場所が複数あるリポジトリでは、開くたびに選ぶ
    @State private var chosenLocation: UUID?
    @Environment(\.openURL) private var openURL
    @Environment(\.openSettings) private var openSettings
    @AppStorage("ReviewShowsClaude") private var showsClaude = true
    @AppStorage(SettingsView.selectedTabKey) private var settingsTab = SettingsView.Tab.general
    @AppStorage("ReviewDiffStyle") private var diffStyle = "unified"
    @AppStorage("ReviewExpandAll") private var expandAll = false

    private var options: DiffViewOptions { DiffViewOptions(diffStyle: diffStyle, expandAll: expandAll) }

    var body: some View {
        // 読み込み中 ↔ 読み込み済みの切り替えで onDisappear が呼ばれないように、安定したコンテナで包む
        ZStack { content }
            // LocalizedStringKey で補間すると PR 番号が "1,234" のように桁区切りされるので Text(verbatim:) にする
            .navigationTitle(Text(verbatim: session?.detail.map { "\($0.title) #\(ref.number)" } ?? "\(ref.repository)#\(ref.number)"))
            .navigationSubtitle(ref.repository)
            .focusedSceneValue(\.openQuickOpen, session?.state == .loaded ? QuickOpenAction(ref: ref) { isQuickOpenPresented = true } : nil)
            .task {
                guard session == nil else { return }
                // 再読み込みのたびにトークンを読み直す (設定で直したトークンを使うため)
                let session = ReviewSession(ref: ref) { KeychainStore.loadToken().map { ReviewClient(token: $0) } }
                self.session = session
                await load(session)
            }
            // ウィンドウを閉じたら claude のプロセスを終了する
            .onDisappear { claude?.stop() }
    }

    /// このリポジトリの置き場所 (名前順)
    private var locations: [WorkspaceConfig] {
        workspaceConfigs.configs(for: ref.repository)
    }

    /// Claude を起動する置き場所。1 つだけならそれを使い、複数あれば選んだもの (選ぶまでは nil)
    private var workspaceConfig: WorkspaceConfig? {
        let locations = locations
        if locations.count == 1 { return locations[0] }
        return locations.first { $0.id == chosenLocation }
    }

    /// 置き場所が複数あって、まだ選んでいない
    private var needsLocationChoice: Bool {
        locations.count > 1 && workspaceConfig == nil
    }

    private func choose(_ location: WorkspaceConfig) {
        chosenLocation = location.id
        ClaudeSessionStore.shared.setLastLocation(location.id, for: ref)
    }

    /// 置き場所の設定があれば Claude のペインを作って起動する。設定が変わったら作り直す。
    /// 起動は pane が持つタスクで行うので、再読み込みでこのビューが作り直されても中断されない
    private func updateClaude(_ session: ReviewSession) {
        let config = workspaceConfig
        if let claude, claude.config == config { return }
        claude?.stop()
        guard let config, let detail = session.detail else {
            claude = nil
            return
        }
        let pane = ClaudePane(ref: ref, detail: detail, config: config)
        claude = pane
        pane.begin()
    }

    @ViewBuilder
    private var content: some View {
        if let session {
            switch session.state {
            case .loading:
                ProgressView("読み込み中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("再読み込み") { Task { await load(session) } }
                }
            case .loaded:
                loaded(session)
            }
        } else {
            ProgressView()
        }
    }

    private func loaded(_ session: ReviewSession) -> some View {
        @Bindable var session = session
        return NavigationSplitView {
            FileTreeView(tree: session.tree, commentCounts: session.commentCounts, selection: $session.selection)
        } detail: {
            VSplitView {
                WebView(web.page)
                    .overlay {
                        if let reason = fileUnavailableReason {
                            ContentUnavailableView("表示できません", systemImage: "doc.questionmark", description: Text(reason))
                                .background(.background)
                        }
                    }
                    .frame(minHeight: 200)
                if showsClaude {
                    if needsLocationChoice {
                        ClaudeLocationChooser(
                            locations: locations,
                            lastUsed: ClaudeSessionStore.shared.lastLocation(for: ref),
                            choose: choose
                        )
                        .ignoresSafeArea(.container, edges: .top)
                        .frame(minHeight: 120, idealHeight: 320)
                    } else if let claude, claude.state != .notConfigured {
                        ClaudePaneView(pane: claude)
                            // 下のペインにもツールバーの分の上の余白が付いて、ターミナルの上に空きができるので無視する
                            .ignoresSafeArea(.container, edges: .top)
                            .frame(minHeight: 120, idealHeight: 320)
                    }
                }
            }
        }
        .task(id: workspaceConfig) { updateClaude(session) }
        .toolbar { toolbar(session) }
        .sheet(isPresented: $isQuickOpenPresented) {
            if let quickOpenIndex {
                QuickOpenView(index: quickOpenIndex) { session.selection = $0 }
            }
        }
        .task(id: session.selection) { await show(session.selection, in: session) }
        .onChange(of: options) { _, options in web.setOptions(options) }
    }

    /// 表示中のファイルを差分にできない理由
    @State private var fileUnavailableReason: String?

    @ToolbarContentBuilder
    private func toolbar(_ session: ReviewSession) -> some ToolbarContent {
        ToolbarItemGroup {
            Picker("表示", selection: $diffStyle) {
                Text("統合").tag("unified")
                Text("左右").tag("split")
            }
            .pickerStyle(.segmented)
            .help("差分の表示方法 (統合: 1 列 / 左右: 変更前と変更後を並べる)")

            Toggle("ファイル全体", systemImage: "arrow.up.and.down.text.horizontal", isOn: $expandAll)
                .help("差分の外の行もすべて表示する")

            Button("ファイルを開く", systemImage: "magnifyingglass") { isQuickOpenPresented = true }
                .help("ファイル名で検索 (⌘P)")

            Button("再読み込み", systemImage: "arrow.clockwise") { Task { await load(session) } }

            if locations.count > 1 {
                Menu("置き場所", systemImage: "externaldrive.connected.to.line.below") {
                    ForEach(locations) { location in
                        Toggle(location.name, isOn: Binding(
                            get: { workspaceConfig?.id == location.id },
                            set: { if $0 { choose(location) } }
                        ))
                    }
                }
                .help("Claude を起動する置き場所を切り替える (切り替えると、その置き場所のセッションで起動し直す)")
            }

            if locations.isEmpty {
                // ツールバーはアイコンだけなので、設定済みの「Claude」トグル (terminal) と見分けられるように設定のアイコンにする
                Button("Claude の設定", systemImage: "gearshape") {
                    settingsTab = .claude
                    openSettings()
                }
                .help("このリポジトリの置き場所を設定すると、PR 専用の Claude Code セッションを開けます")
            } else {
                Toggle("Claude", systemImage: "terminal", isOn: $showsClaude)
                    .help("Claude Code のターミナルを表示する")
            }

            // Link をツールバーに置くとボタンの大きさにならずはみ出すので Button にする
            if let url = session.detail?.htmlURL {
                Button("ブラウザで開く", systemImage: "safari") { openURL(url) }
            }
        }
    }

    private func load(_ session: ReviewSession) async {
        await session.load()
        // 動いているセッションはそのままにして、次の再接続で新しい head に worktree を進める
        if let detail = session.detail { claude?.update(detail: detail) }
        quickOpenIndex = FuzzyIndex([QuickOpenView.overviewCandidate] + session.files.map(\.path))
        if session.state == .loaded {
            await show(session.selection, in: session)
        }
    }

    private func show(_ item: ReviewItem, in session: ReviewSession) async {
        switch item {
        case .overview:
            guard !Task.isCancelled else { return }
            fileUnavailableReason = nil
            guard let detail = session.detail else { return }
            web.showOverview(html: OverviewHTML.render(detail: detail, conversation: session.conversation))
        case .file(let path):
            let display = await session.content(for: path)
            // 待っている間に別のファイルに切り替わっていたら、古い結果は表示しない
            guard !Task.isCancelled, let display else { return }
            switch display {
            case .diff(let payload):
                fileUnavailableReason = nil
                web.showFile(payload, options: options, findings: [], reveal: nil)
            case .unavailable(let reason):
                fileUnavailableReason = reason
            }
        }
    }
}

/// 前面のレビューウィンドウの Quick Open を開く操作。
/// クロージャは比較できないので、どのウィンドウのものかを PR で比較できるようにして包む
struct QuickOpenAction: Equatable {
    let ref: PRRef
    let open: () -> Void

    static func == (lhs: QuickOpenAction, rhs: QuickOpenAction) -> Bool { lhs.ref == rhs.ref }
}

extension FocusedValues {
    /// ⌘P (メニューの「ファイルを開く…」) で使う
    @Entry var openQuickOpen: QuickOpenAction?
}

/// メニューの「ファイルを開く…」(⌘P)。前面がレビューウィンドウのときだけ有効
struct QuickOpenMenuItem: View {
    @FocusedValue(\.openQuickOpen) private var openQuickOpen

    var body: some View {
        Button("ファイルを開く…") { openQuickOpen?.open() }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(openQuickOpen == nil)
    }
}
