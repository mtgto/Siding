import os
import SwiftUI
import WebKit

/// PR 1 つ分のレビューウィンドウ。左にファイルツリー、右に差分ビュー (PR概要 / 1 ファイルの差分)。
struct ReviewWindow: View {
    let ref: PRRef
    @State private var session: ReviewSession?
    @State private var web = DiffWebController()
    @State private var quickOpenIndex: FuzzyIndex?
    @State private var isQuickOpenPresented = false
    /// 差分の検索バー (⌘F)
    @State private var isFindPresented = false
    /// PR 全体の検索 (⇧⌘F) の対象。開くたびに表示中の範囲のファイルから作る
    /// PR 全体の検索 (⇧⌘F) のシート。開くときに作った検索の対象を持つ
    @State private var patchSearch: PatchSearchSheet?
    /// PR 全体の検索で前回入力した文字と選んでいた結果
    @State private var patchSearchQuery = PatchSearchQuery()
    /// この PR の Claude Code セッション。再読み込みしても作り直さない
    @State private var claude: ClaudePane?
    @State private var workspaceConfigs = LiveStorage.workspaceConfigs
    /// このウィンドウで選んだ置き場所。置き場所が複数あるリポジトリでは、開くたびに選ぶ
    @State private var chosenLocation: UUID?
    /// 置き場所と一緒に選んだチェックアウトの設定
    @State private var chosenCheckout: CheckoutChoice?
    /// 置き場所と一緒に選んだモデル
    @State private var chosenModel = ClaudeModel.buildDefault
    @Environment(\.openURL) private var openURL
    @Environment(PullRequestStore.self) private var store
    @Environment(ReviewWorktreeStore.self) private var reviewWorktrees
    @Environment(\.openSettings) private var openSettings
    @AppStorage("ReviewShowsClaude") private var showsClaude = true
    @AppStorage(SettingsView.selectedTabKey) private var settingsTab = SettingsView.Tab.general
    @AppStorage("ReviewDiffStyle") private var diffStyle = "unified"
    @AppStorage("ReviewExpandAll") private var expandAll = false
    @AppStorage("ReviewShowsFindings") private var showsFindings = true
    @AppStorage(VSCodeLauncher.commandKey) private var vscodeCommand = ""
    /// 置き場所の指摘一覧。置き場所が決まるまでは nil
    @State private var findingList: FindingList?
    @State private var selectedFinding: String?
    /// 別のファイルの指摘を選んだときに、そのファイルを描いたあとでスクロールする行
    @State private var pendingReveal: (path: String, line: LineRef)?
    /// 差分を表示しているファイルと、そこに描いた指摘のマーカー
    @State private var displayedPath: String?
    @State private var shownMarkers: [FindingPayload] = []
    /// 最後に読み込みが成功したときにスレッドを取りに行った時刻 (reconcile に渡す)
    @State private var threadsFetchedAt: Date?
    @State private var hasLoggedWindowOpened = false
    @State private var isSubmitPresented = false
    @State private var isDeleteConfirmationPresented = false
    @State private var deleteErrorMessage: String?
    @State private var isDeleting = false
    @State private var isResetConfirmationPresented = false
    @State private var isAddSparseDirectoryPresented = false
    @State private var sparseDirectory = ""
    /// レビューをやり直すたびに増やして、指摘一覧を記録から読み直す
    @State private var findingsGeneration = 0
    @State private var dismissedClosedBanner = false
    /// 指摘を積む・見送るシート (指摘リストと差分ビューのカードの両方から開く)
    @State private var findingSheet: FindingSheet?
    /// 差分の範囲を切り替えられなかった理由 (アラートで出す)
    @State private var rangeErrorMessage: String?
    /// 差分ビューのスレッドの解決・返信の削除や、ファイルツリーの Viewed の付け外しに失敗したとき
    @State private var actionError: (title: String, message: String)?
    /// 差分ビューで「下書きで返信…」にしているスレッド
    @State private var shownReplyDrafts: Set<String> = []

    private var options: DiffViewOptions { DiffViewOptions(diffStyle: diffStyle, expandAll: expandAll) }

    var body: some View {
        // 読み込み中 ↔ 読み込み済みの切り替えで onDisappear が呼ばれないように、安定したコンテナで包む
        ZStack { content }
            // LocalizedStringKey で補間すると PR 番号が "1,234" のように桁区切りされるので Text(verbatim:) にする
            .navigationTitle(Text(verbatim: session?.detail.map { "\($0.title) #\(ref.number)" } ?? "\(ref.repository)#\(ref.number)"))
            .navigationSubtitle(ref.repository)
            .focusedSceneValue(\.openQuickOpen, windowAction { isQuickOpenPresented = true })
            .focusedSceneValue(\.findInDiff, windowAction { isFindPresented = true })
            .focusedSceneValue(\.searchPullRequest, windowAction { if let session { openPatchSearch(session) } })
            .task {
                guard session == nil else { return }
                // 再読み込みのたびにトークンを読み直す (設定で直したトークンを使うため)
                let session = ReviewSession(ref: ref) { KeychainStore.loadToken().map { ReviewClient(token: $0) } }
                self.session = session
                await load(session)
            }
            // 指摘ファイルを読み続ける。ウィンドウを閉じるか置き場所が変わればタスクごと止まる
            .task(id: FindingsTaskID(config: workspaceConfig, generation: findingsGeneration)) { await watchFindings(workspaceConfig) }
            .onAppear {
                web.onFindingClicked = { id in
                    showsFindings = true
                    selectedFinding = id
                }
            }
            // 開いている間は、レビュー中の一覧から worktree を消せないようにする
            .onAppear { reviewWorktrees.windowOpened(ref) }
            // ウィンドウを閉じたら claude のプロセスを終了する。準備 (worktree の作成) が止まるまでは一覧から消せないままにする
            .onDisappear {
                let claude = claude
                Task {
                    await claude?.stopAndWait()
                    await reviewWorktrees.windowClosed(ref)
                }
            }
    }

    /// メニューから呼ぶ操作。読み込みが終わるまでは nil にして、メニューの項目を押せなくする
    private func windowAction(_ perform: @escaping () -> Void) -> ReviewWindowAction? {
        session?.state == .loaded ? ReviewWindowAction(ref: ref, perform: perform) : nil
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

    private func choose(_ location: WorkspaceConfig, checkout: CheckoutChoice?, model: ClaudeModel) {
        chosenCheckout = checkout
        chosenModel = model
        chosenLocation = location.id
        LiveStorage.claudeSessions.setLastLocation(location.id, for: ref)
    }

    /// 選んだ置き場所を忘れて、置き場所を選ぶ画面に戻る。置き場所が変わるのでペインは updateClaude で止まる
    private func chooseLocationAgain() {
        Log.store.info("choosing the claude location again ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public)")
        chosenLocation = nil
        showsClaude = true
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
        let pane = ClaudePane(
            ref: ref, detail: detail, config: config, checkout: chosenCheckout, model: chosenModel,
            sessions: LiveStorage.claudeSessions, reviewInstructions: { LiveStorage.reviewInstructions })
        claude = pane
        pane.begin()
    }

    @ViewBuilder
    private var content: some View {
        if let session, session.state == .loaded {
            loaded(session)
        } else {
            Group {
                if let session, case .failed(let message) = session.state {
                    ContentUnavailableView {
                        Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("再読み込み") { Task { await load(session) } }
                    }
                } else {
                    ProgressView("読み込み中…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // ツールバーがないとタイトルバーが細くなり、読み込み後に太くなるので、読み込み前もツールバーを出しておく
            .toolbar {
                ToolbarItem {
                    Button("再読み込み", systemImage: "arrow.clockwise") {
                        if let session { Task { await load(session) } }
                    }
                    .disabled(session == nil || session?.state == .loading)
                }
            }
        }
    }

    private func loaded(_ session: ReviewSession) -> some View {
        @Bindable var session = session
        return NavigationSplitView {
            FileTreeView(tree: session.tree, commentCounts: session.commentCounts, viewedStates: session.viewedStates,
                         setViewed: session.canMarkViewed ? { path, viewed in Task { await setViewed(path, viewed, in: session) } } : nil,
                         selection: $session.selection)
        } detail: {
            VStack(spacing: 0) {
                if let banner = closedBannerText(session) {
                    ReviewBanner(systemImage: "info.circle", text: banner) {
                        Button("worktree を削除…") { isDeleteConfirmationPresented = true }
                            .disabled(isDeleting)
                        Button("閉じる") { dismissedClosedBanner = true }
                    }
                }
                // 読んでいる最中に差分を入れ替えないよう、新しい head は「再読み込み」で読む
                if session.hasNewCommits {
                    ReviewBanner(systemImage: "arrow.triangle.2.circlepath", text: "PR に新しいコミットがあります") {
                        Button("再読み込み") { Task { await load(session) } }
                    }
                }
                if let claude, claude.worktreeIsBehind {
                    ReviewBanner(systemImage: "arrow.up.circle", text: "worktree が PR の最新の head より古いままです") {
                        if claude.isUpdatingWorktree { ProgressView().controlSize(.small) }
                        Button("worktree を更新") { Task { await claude.updateWorktree() } }
                            .disabled(claude.isUpdatingWorktree)
                            .help("Claude を止めずに worktree を表示中の head に進める")
                    }
                }
                VSplitView {
                WebView(web.page)
                    .findNavigator(isPresented: $isFindPresented)
                    .replaceDisabled()
                    .onChange(of: isFindPresented) { _, presented in
                        Log.review.info("\(presented ? "showing" : "hiding", privacy: .public) the find bar ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public)")
                    }
                    .overlay {
                        if let reason = fileUnavailableReason {
                            ContentUnavailableView("表示できません", systemImage: "doc.questionmark", description: Text(reason))
                                .background(.background)
                        } else if let path = tooLargePath {
                            ContentUnavailableView {
                                Label("ファイルが大きすぎます", systemImage: "doc.questionmark")
                            } description: {
                                Text("表示するとメモリを大量に使い、ウィンドウが重くなったり応答しなくなったりすることがあります。")
                            } actions: {
                                Button("それでも表示する") { showLarge(path, in: session) }
                            }
                            .background(.background)
                        }
                    }
                    .frame(minHeight: 200)
                if showsClaude {
                    if needsLocationChoice {
                        ClaudeLocationChooser(
                            locations: locations,
                            prTitle: session.detail?.title ?? "",
                            lastUsed: LiveStorage.claudeSessions.lastLocation(for: ref),
                            sessionModel: { LiveStorage.claudeSessions.sessionModel(for: ref, location: $0.id) },
                            choose: { choose($0, checkout: $1, model: $2) }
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
        }
        .inspector(isPresented: $showsFindings) {
            Group {
                if let findingList, let config = workspaceConfig {
                    FindingsListView(
                        list: findingList, actions: findingActions(findingList, session: session), findingsPath: config.findingsPath(ref),
                        selection: $selectedFinding,
                        open: { finding in Task { await open(finding, in: session) } },
                        afterWrite: { await refreshAfterWrite(session) })
                } else {
                    FindingsPlaceholder(needsLocationChoice: needsLocationChoice)
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 340, max: 520)
        }
        .task(id: workspaceConfig) { updateClaude(session) }
        .alert("worktree を削除", isPresented: $isDeleteConfirmationPresented) {
            Button("削除", role: .destructive) { Task { await deleteWorktree() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(verbatim: "pr-\(ref.number) の worktree と指摘ファイルを削除します。worktree の未コミットの変更も消えます。決定した指摘と行動ログはアプリに残ります。Claude のセッションは終了します (会話の記録は残り、再接続すると worktree を作り直して再開できます)")
        }
        .alert("レビューを最初からやり直す", isPresented: $isResetConfirmationPresented) {
            Button("やり直す", role: .destructive) { Task { await resetReview(session) } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(verbatim: "pr-\(ref.number) の worktree、指摘ファイル、決定した指摘の記録 (積んだ・送信済みの指摘の追従を含む) と総評を消し、新しい Claude のセッションでレビューを始めます。worktree の未コミットの変更も消えます。GitHub の pending review に積んだコメントと送信済みのコメントは GitHub に残ります。積んだコメントは差分ビューから削除できます (残すと、次にレビューを送信したときに一緒に送られます)。前の会話の記録は claude 側に残ります")
        }
        .alert("sparse-checkout にディレクトリを追加", isPresented: $isAddSparseDirectoryPresented) {
            TextField("ディレクトリ", text: $sparseDirectory)
            Button("追加") {
                if let config = workspaceConfig { Task { await addSparseDirectory(sparseDirectory, config: config) } }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("リポジトリのルートからの相対パスで指定します。PR の head にあるディレクトリを worktree にチェックアウトし、Claude から見えるようにします")
        }
        .alert("削除できませんでした", isPresented: Binding(get: { deleteErrorMessage != nil }, set: { if !$0 { deleteErrorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
        .toolbar { toolbar(session) }
        .sheet(item: $findingSheet) { sheet in
            if case .threadReply(let thread) = sheet {
                ReplySheet(
                    title: "\(thread.comments.first?.authorLogin ?? "(不明)") のスレッドに返信", location: thread.locationLabel,
                    initialText: nil, mentionCandidates: session.mentionCandidates,
                    send: { body in try await replyToThread(thread.id, body: body, headSHA: session.detail?.headSHA ?? "") },
                    afterWrite: { await refreshAfterWrite(session) })
            } else if case .editComment(let commentID, let body, let title, let location) = sheet {
                ReplySheet(
                    title: title, location: location, initialText: body, actionLabel: "更新する", appendsFooter: false,
                    mentionCandidates: session.mentionCandidates,
                    send: { body in try await editPendingComment(commentID, body: body, in: session) },
                    afterWrite: { await refreshAfterWrite(session) })
            } else if let findingList {
                switch sheet {
                case .queue(let finding):
                    QueueFindingSheet(list: findingList, finding: finding, headSHA: session.detail?.headSHA ?? "",
                                      mentionCandidates: session.mentionCandidates) {
                        await refreshAfterWrite(session)
                    }
                case .dismiss(let finding):
                    DismissFindingSheet(finding: finding) { reason in findingList.dismiss(finding.id, reason: reason) }
                case .reply(let decision, let draft):
                    ReplySheet(list: findingList, decision: decision, draft: draft, headSHA: session.detail?.headSHA ?? "",
                               mentionCandidates: session.mentionCandidates) {
                        await refreshAfterWrite(session)
                    }
                case .threadReply, .editComment:
                    EmptyView()
                }
            }
        }
        .onAppear {
            web.onFindingAction = { id, action in
                guard let findingList, let finding = findingList.undecided.first(where: { $0.id == id }) else { return }
                selectedFinding = id
                findingActions(findingList, session: session).perform(action, on: finding)
            }
            web.onReplyToThread = { threadID in
                // Siding が送った指摘のスレッドなら、指摘リストの「返信…」と同じシート (下書きを初期値にする)
                if let findingList, let decision = findingList.submittedDecision(forThread: threadID) {
                    findingSheet = .reply(decision, draft: findingList.unansweredReplyDraft(for: decision))
                } else if let thread = session.threads.first(where: { $0.id == threadID }) {
                    findingSheet = .threadReply(thread)
                }
            }
            web.onEditComment = { commentID in
                guard let thread = session.threads.first(where: { $0.comments.contains { $0.id == commentID } }),
                      let comment = FindingList.pendingComment(commentID, in: [thread])
                else { return }
                // 積んだ指摘のコメントなら、指摘リストの「編集…」と同じ見出しにする
                if let decision = findingList?.queued.first(where: { $0.commentID == commentID }) {
                    findingSheet = .editComment(commentID: commentID, body: decision.postedBody ?? comment.body,
                                                title: decision.finding.title, location: decision.finding.locationLabel)
                } else {
                    findingSheet = .editComment(commentID: commentID, body: comment.body,
                                                title: "\(thread.comments.first?.authorLogin ?? "(不明)") のスレッドのコメントを編集",
                                                location: thread.locationLabel)
                }
            }
            web.onDeleteComment = { commentID in
                Task { await deletePendingComment(commentID, in: session) }
            }
            web.onSetThreadResolved = { threadID, resolved in
                Task { await setThreadResolved(threadID, resolved: resolved, in: session) }
            }
            web.onLineContextMenu = { reference in
                LineContextMenu.show(for: reference, claude: claude)
            }
        }
        .sheet(isPresented: $isSubmitPresented) {
            if let findingList {
                SubmitReviewSheet(list: findingList, mentionCandidates: session.mentionCandidates, makeAPI: Self.makeAPI) {
                    await load(session)
                }
            }
        }
        .onChange(of: replyDraftThreadIDs) { _, ids in
            // Claude が下書きを書いたら、差分ビューのボタンを「下書きで返信…」にするため描き直す。
            // 概要などファイル以外を表示中は描き直さない (スクロールが先頭に戻るため)
            guard ids != shownReplyDrafts, displayedPath != nil else { return }
            shownReplyDrafts = ids
            Task { await show(session.selection, in: session) }
        }
        .onChange(of: markers) { _, markers in
            guard markers != shownMarkers else { return }
            shownMarkers = markers
            web.setFindings(markers)
        }
        .sheet(isPresented: $isQuickOpenPresented) {
            if let quickOpenIndex {
                QuickOpenView(index: quickOpenIndex) { session.selection = $0 }
            }
        }
        .sheet(item: $patchSearch) { sheet in
            PatchSearchView(index: sheet.index, search: $patchSearchQuery) { match in
                Log.review.info("opening a pull request search result ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) path=\(match.path, privacy: .public) side=\(match.line.side.rawValue, privacy: .public) line=\(match.line.number, privacy: .public)")
                Task { await reveal(match.path, line: LineRef(side: match.line.side, line: match.line.number), in: session) }
            }
        }
        .task(id: session.selection) { await show(session.selection, in: session) }
        .onChange(of: listUpdatedAt) { old, new in
            // 一覧に出たばかり (nil から) は更新とみなさない。一覧にない PR は自動では更新しない
            guard let old, let new, old != new else { return }
            Task { await checkForUpdates(session) }
        }
        .alert(actionError?.title ?? "", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK") {}
        } message: {
            Text(actionError?.message ?? "")
        }
        .alert("差分の範囲を切り替えられませんでした", isPresented: Binding(get: { rangeErrorMessage != nil }, set: { if !$0 { rangeErrorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(rangeErrorMessage ?? "")
        }
        .onChange(of: options) { _, options in web.setOptions(options) }
    }

    /// 表示中のファイルを差分にできない理由
    @State private var fileUnavailableReason: String?
    /// 大きすぎるので表示を控えているファイルのパス
    @State private var tooLargePath: String?
    /// 大きすぎても表示すると利用者が選んだファイルのパス
    @State private var largePathsShown: Set<String> = []
    /// 表示中のファイルが変更なし (差分ではなく 1 つのファイルとして見せている)
    @State private var displayedFileIsUnchanged = false

    @ToolbarContentBuilder
    private func toolbar(_ session: ReviewSession) -> some ToolbarContent {
        ToolbarItemGroup {
            // まだレビューしていないか、前回のレビューが最新の head なら「PR 全体」しか選べないので出さない
            if session.lastReviewedCommit != nil {
                Picker("差分の範囲", selection: Binding(get: { session.range }, set: { range in Task { await changeRange(range, in: session) } })) {
                    Text("PR 全体").tag(DiffRange.all)
                    Text("前回のレビューから").tag(DiffRange.sinceLastReview)
                }
                .help("差分の範囲 (前回のレビューから: 前回レビューしたコミット以降の変更だけを出す)")
            }

            ControlGroup("表示") {
                Toggle("左右に並べる", systemImage: "rectangle.split.2x1",
                       isOn: Binding(get: { diffStyle == "split" }, set: { diffStyle = $0 ? "split" : "unified" }))
                    .help("変更前と変更後を左右に並べる (オフなら 1 列)")
                Toggle("ファイル全体", systemImage: "arrow.up.and.down.text.horizontal", isOn: $expandAll)
                    .help("差分の外の行もすべて表示する")
            }
            .disabled(displayedFileIsUnchanged)

            Button("再読み込み", systemImage: "arrow.clockwise") { Task { await load(session) } }

            if locations.count > 1 {
                Button("置き場所を選び直す", systemImage: "externaldrive.connected.to.line.below") { chooseLocationAgain() }
                    .disabled(needsLocationChoice || claude?.isLocked == true)
                    .help("Claude を止めて、起動する置き場所とモデルを選び直す")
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

            Button("レビュー送信", systemImage: "paperplane") { isSubmitPresented = true }
                .disabled(findingList == nil)
                .help(findingList == nil ? submitUnavailableHelp : "pending review を送信する")

            // Link をツールバーに置くとボタンの大きさにならずはみ出すので Button にする
            if let url = session.detail?.htmlURL {
                Button("ブラウザで開く", systemImage: "safari") {
                    Log.web.notice("opening the pull request in the default browser: \(url.absoluteString, privacy: .public)")
                    openURL(url)
                }
            }

            Menu("その他", systemImage: "ellipsis.circle") {
                if let url = session.detail?.htmlURL {
                    Button("URLをコピー", systemImage: "doc.on.doc") { NSPasteboard.general.copyURL(url) }
                }
                if showsVSCode {
                    // 置き場所が複数あってまだ選んでいなければ押せない
                    Button("VS Code で開く", systemImage: "chevron.left.forwardslash.chevron.right") {
                        if let config = workspaceConfig { Task { await openInVSCode(config) } }
                    }
                    .disabled(workspaceConfig == nil)
                }
                // チェックアウトの設定がない置き場所の worktree はすべてチェックアウトされているので出さない
                if workspaceConfig?.checkoutProfiles.isEmpty == false {
                    Button("sparse-checkout にディレクトリを追加…", systemImage: "folder.badge.plus") { isAddSparseDirectoryPresented = true }
                        .disabled(isDeleting)
                }
                Button("worktree を削除…", role: .destructive) { isDeleteConfirmationPresented = true }
                    .disabled(workspaceConfig == nil || isDeleting)
                Button("レビューを最初からやり直す…", role: .destructive) { isResetConfirmationPresented = true }
                    .disabled(workspaceConfig == nil || isDeleting)
            }
            .help("その他の操作")

            // 右の指摘リストを開閉するので右端に置く
            Toggle("指摘リスト", systemImage: "sidebar.trailing", isOn: $showsFindings)
                .help("Claude の指摘のリストを表示する")
        }
    }

    /// 「VS Code で開く」を出すか。Kubernetes やコンテナの worktree は Mac から開けないので、ローカルの置き場所を選んでいるか、選べるときだけ出す
    private var showsVSCode: Bool {
        if let workspaceConfig { return workspaceConfig.location == .local }
        return locations.contains { $0.location == .local }
    }

    /// worktree を VS Code で開く。worktree はまだ作られていないことがある (Claude のセッションの準備で作る)
    private func openInVSCode(_ config: WorkspaceConfig) async {
        let path = config.worktreePath(ref)
        guard FileManager.default.fileExists(atPath: path) else {
            actionError = ("VS Code で開けませんでした", "worktree (\(path)) がまだありません。Claude のセッションの準備が終わると作られます。")
            return
        }
        Log.review.info("opening the worktree in VS Code \(ref.repository, privacy: .public)#\(ref.number, privacy: .public) path=\(path, privacy: .public) command=\(vscodeCommand, privacy: .public)")
        do {
            try await VSCodeLauncher().open(path, command: vscodeCommand)
        } catch {
            Log.review.error("opening the worktree in VS Code failed \(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            actionError = ("VS Code で開けませんでした", error.localizedDescription)
        }
    }

    /// sparse-checkout で作った worktree に、作ったときに選ばなかったディレクトリ (.github など) を足す
    private func addSparseDirectory(_ directory: String, config: WorkspaceConfig) async {
        Log.review.info("adding a directory to the sparse-checkout of the worktree \(ref.repository, privacy: .public)#\(ref.number, privacy: .public) directory=\(directory, privacy: .public)")
        do {
            switch try await WorktreeManager(config: config, runner: ProcessRunner()).addSparseCheckoutDirectory(ref, directory: directory) {
            case .added:
                sparseDirectory = ""
                actionError = ("ディレクトリを追加しました", "\(directory) を worktree にチェックアウトしました。")
            case .notSparse:
                actionError = ("この worktree はすべてチェックアウトされています", "sparse-checkout を使っていないので、PR のすべてのファイルがもう worktree にあります。")
            }
        } catch {
            Log.review.error("adding a directory to the sparse-checkout of the worktree failed \(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            actionError = ("ディレクトリを追加できませんでした", error.localizedDescription)
        }
    }

    /// マージ / クローズされた PR で、worktree の削除を提案するバナーの文言 (置き場所が決まっていて、まだ閉じていないときだけ)
    private func closedBannerText(_ session: ReviewSession) -> String? {
        guard workspaceConfig != nil, !dismissedClosedBanner, let state = session.detail?.state else { return nil }
        switch state {
        case .open: return nil
        case .merged: return "この PR はマージされています。"
        case .closed: return "この PR はクローズされています。"
        }
    }

    /// Claude を止めてから worktree と PR のディレクトリを消し、未決の指摘も空にする
    private func deleteWorktree() async {
        guard let config = workspaceConfig, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        if await removeWorktree(config) {
            findingList?.ingest(nil)
            dismissedClosedBanner = true
        }
        await reviewWorktrees.refresh()
    }

    /// worktree、指摘の記録、Claude のセッションの記録を消して、新しいセッションでレビューを始め直す
    private func resetReview(_ session: ReviewSession) async {
        guard let config = workspaceConfig, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        Log.review.info("resetting the review ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) location=\(config.id.uuidString, privacy: .public)")
        guard await removeWorktree(config) else {
            await reviewWorktrees.refresh()
            return
        }
        LiveStorage.reviewLog.append(.reviewReset, ref: ref, location: config.id)
        // 古い指摘一覧が記録を書き戻さないように、先に外して読み直しのタスクに切り替えてから記録を消す
        findingList = nil
        findingsGeneration += 1
        FindingRecordStore.remove(at: FindingRecordStore.url(for: ref, location: config.id, root: LiveStorage.findingsRoot))
        LiveStorage.claudeSessions.forget(ref, location: config.id)
        claude = nil
        updateClaude(session)
        await reviewWorktrees.refresh()
    }

    /// Claude を止めてから worktree と PR のディレクトリを消す。消せなければ理由をアラートで出して false を返す
    private func removeWorktree(_ config: WorkspaceConfig) async -> Bool {
        claude?.isLocked = true
        defer { claude?.isLocked = false }
        // 準備 (worktree の作成) の途中で消さないように、起動が終わるまで待つ
        await claude?.stopAndWait()
        do {
            try await WorktreeManager(config: config, runner: ProcessRunner()).remove(ref)
            return true
        } catch {
            deleteErrorMessage = error.localizedDescription
            return false
        }
    }

    private func load(_ session: ReviewSession) async {
        let startedAt = Date.now
        await session.load()
        // 動いているセッションはそのままにして、次の再接続で新しい head に worktree を進める
        if let detail = session.detail { claude?.update(detail: detail) }
        rebuildQuickOpenIndex(session)
        if session.state == .loaded {
            if let detail = session.detail { LiveStorage.recentPullRequests.record(ref, title: detail.title) }
            await applyThreads(fetchedAt: startedAt, in: session)
            logWindowOpenedOnce(session)
        }
    }

    /// スレッドを取り直したあと: 決定を合わせ、表示中のファイルを描き直し、送信済みの指摘のコード変更を調べる
    private func applyThreads(fetchedAt: Date, in session: ReviewSession) async {
        threadsFetchedAt = fetchedAt
        findingList?.reconcile(threads: session.threads, fetchedAt: fetchedAt)
        await show(session.selection, in: session)
        if let findingList { await updateChangedPaths(findingList, session: session) }
    }

    private func openPatchSearch(_ session: ReviewSession) {
        let index = PatchIndex(session.displayedFiles)
        Log.review.info("opening the pull request search ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) files=\(session.displayedFiles.count, privacy: .public) unsearchable=\(index.unsearchableFileCount, privacy: .public)")
        patchSearch = PatchSearchSheet(index: index)
    }

    private func rebuildQuickOpenIndex(_ session: ReviewSession) {
        quickOpenIndex = FuzzyIndex([QuickOpenView.overviewCandidate] + session.displayedFiles.map(\.path))
    }

    /// 一覧 (自分の PR とレビュー依頼) にあるこの PR の更新時刻
    private var listUpdatedAt: Date? {
        (store.mine + store.reviewRequested)
            .first { $0.repository == ref.repository && $0.number == ref.number }?
            .updatedAt
    }

    /// PR が更新されたとき: head が進んだかを見て (差分は入れ替えない)、スレッドと送信済みの指摘の状況を取り直す
    private func checkForUpdates(_ session: ReviewSession) async {
        // 反映された取得の時刻でだけ reconcile する (失敗や追い越された古い応答で、積んだ決定を消さないように)
        guard let fetchedAt = await session.checkForUpdates() else { return }
        await applyThreads(fetchedAt: fetchedAt, in: session)
    }

    /// 差分ビューから、指摘ではないスレッドへの返信を pending review に積む
    private func replyToThread(_ threadID: String, body: String, headSHA: String) async throws {
        if let findingList {
            try await findingList.replyToThread(threadID, body: body, headSHA: headSHA)
        } else {
            guard let api = Self.makeAPI() else { throw FindingListError.noToken }
            try await FindingList.addPendingReply(
                api: api, ref: ref, threadID: threadID, body: CommentFooter.appending(LiveStorage.commentFooter, to: body),
                headSHA: headSHA)
        }
    }

    /// 自分の未送信のコメントの本文を直す (指摘リストと差分ビューの「編集…」から)
    private func editPendingComment(_ commentID: String, body: String, in session: ReviewSession) async throws {
        if let findingList {
            try await findingList.editPendingComment(commentID, body: body)
        } else {
            guard FindingList.pendingComment(commentID, in: session.threads) != nil else { throw FindingListError.commentNotPending }
            guard let api = Self.makeAPI() else { throw FindingListError.noToken }
            try await api.updateComment(id: commentID, body: body)
        }
    }

    /// 差分ビューの返信の「削除」。指摘リストの「削除」と同じく確認せずに消し、スレッドを取り直して描き直す。
    /// 失敗しても描き直して、押せなくなったボタンを元に戻す
    private func deletePendingComment(_ commentID: String, in session: ReviewSession) async {
        do {
            if let findingList {
                try await findingList.deletePendingComment(commentID)
            } else {
                guard FindingList.pendingComment(commentID, in: session.threads) != nil else { throw FindingListError.commentNotPending }
                guard let api = Self.makeAPI() else { throw FindingListError.noToken }
                try await api.deleteComment(id: commentID)
            }
        } catch {
            actionError = ("コメントを削除できませんでした", error.localizedDescription)
        }
        await refreshAfterWrite(session, rerenderOnFailure: true)
    }

    /// 差分ビューのスレッドの解決ボタン。確認せずにすぐ GitHub に反映し (指摘リストのボタンと同じ)、スレッドを取り直して描き直す。
    /// 失敗しても描き直して、押せなくなったボタンを元に戻す
    private func setThreadResolved(_ threadID: String, resolved: Bool, in session: ReviewSession) async {
        do {
            if let findingList {
                try await findingList.setThreadResolved(threadID, resolved: resolved)
            } else {
                guard let api = Self.makeAPI() else { throw FindingListError.noToken }
                try await api.setResolved(threadID: threadID, resolved: resolved)
            }
        } catch {
            actionError = (resolved ? "解決済みにできませんでした" : "未解決に戻せませんでした", error.localizedDescription)
        }
        // 取り直せなくても、押せなくなったボタンを戻すために描き直す
        await refreshAfterWrite(session, rerenderOnFailure: true)
    }

    /// ファイルツリーの Viewed の付け外し。失敗したらツリーの表示は元に戻る
    private func setViewed(_ path: String, _ viewed: Bool, in session: ReviewSession) async {
        do {
            try await session.setViewed(path, viewed)
        } catch {
            actionError = (viewed ? "Viewed にできませんでした" : "Viewed を外せませんでした", ReviewSession.message(for: error))
        }
    }

    /// 送信済みの指摘のスレッドの最初のコメントのコミットごとに、head までに変わったファイルを求める (「コード変更あり」の判定)
    private func updateChangedPaths(_ list: FindingList, session: ReviewSession) async {
        guard let headSHA = session.detail?.headSHA else { return }
        let commits = Set(list.submitted.compactMap {
            FollowUp.thread(for: $0, in: list.threads)?.comments.first?.originalCommit
        })
        for commit in commits.sorted() where commit != headSHA {
            list.setChangedPaths(await session.changedPaths(since: commit), since: commit)
        }
    }

    /// 差分の範囲を切り替えて、ツリー・⌘P の候補・表示中のファイルを合わせる
    private func changeRange(_ range: DiffRange, in session: ReviewSession) async {
        await session.setRange(range)
        if let error = session.rangeError { rangeErrorMessage = error }
        rebuildQuickOpenIndex(session)
        if case .file(let path) = session.selection, !session.displayedFiles.contains(where: { $0.path == path }) {
            // 選択が変われば .task(id: selection) が描き直す
            session.selection = .overview
        } else {
            // 範囲で base 側が変わるので、同じファイルでも描き直す
            await show(session.selection, in: session)
        }
    }

    private var submitUnavailableHelp: String {
        needsLocationChoice
            ? "Claude を起動する置き場所を選ぶと、ここからレビューを送信できます"
            : "このリポジトリの置き場所を設定すると、ここからレビューを送信できます"
    }

    /// 呼ぶたびにトークンを読み直す (設定で直したトークンを使うため)
    private static func makeAPI() -> (any PendingReviewAPI)? {
        KeychainStore.loadToken().map { ReviewClient(token: $0) }
    }

    /// 置き場所の指摘一覧を作り、指摘ファイルを読み続ける (タスクがキャンセルされるまで)
    private func watchFindings(_ config: WorkspaceConfig?) async {
        guard let config else {
            findingList = nil
            return
        }
        let list = FindingList(
            ref: ref, location: config.id, source: FindingsSources.make(config: config, ref: ref, runner: ProcessRunner()),
            makeAPI: Self.makeAPI, recordURL: FindingRecordStore.url(for: ref, location: config.id, root: LiveStorage.findingsRoot),
            log: LiveStorage.reviewLog, footer: { LiveStorage.commentFooter })
        findingList = list
        if let session, session.state == .loaded, let threadsFetchedAt {
            list.reconcile(threads: session.threads, fetchedAt: threadsFetchedAt)
            await updateChangedPaths(list, session: session)
        }
        await list.poll(interval: FindingsSources.pollInterval(for: config.location))
    }

    private func logWindowOpenedOnce(_ session: ReviewSession) {
        guard !hasLoggedWindowOpened, let detail = session.detail else { return }
        hasLoggedWindowOpened = true
        let extensions = session.files.reduce(into: [String: Int]()) { counts, file in
            counts[URL(filePath: file.path).pathExtension, default: 0] += 1
        }
        LiveStorage.reviewLog.append(
            .windowOpened(headSHA: detail.headSHA, author: detail.authorLogin, fileCount: session.files.count, extensions: extensions),
            ref: ref, location: workspaceConfig?.id)
    }

    /// pending review に積んだ・外したあと: スレッドを取り直して決定を合わせ、表示中のファイルを描き直す
    /// (自分の pending のコメントが差分に「未送信」で出る)
    private func refreshAfterWrite(_ session: ReviewSession, rerenderOnFailure: Bool = false) async {
        guard let fetchedAt = await session.refreshThreads() else {
            if rerenderOnFailure { await show(session.selection, in: session) }
            return
        }
        await applyThreads(fetchedAt: fetchedAt, in: session)
    }

    /// 差分のマーカーにする指摘 (表示中のファイルの未決のものだけ。積んだものは pending のスレッドとして出る)
    private var replyDraftThreadIDs: Set<String> { findingList?.replyDraftThreadIDs ?? [] }

    private var markers: [FindingPayload] {
        guard let displayedPath else { return [] }
        return markers(for: displayedPath)
    }

    private func markers(for path: String) -> [FindingPayload] {
        guard let findingList else { return [] }
        let headSHA = session?.detail?.headSHA
        let canAskClaude = claude?.state == .running
        return findingList.undecided.filter { $0.path == path }.map { finding in
            FindingPayload.from(
                finding, fixProgress: findingList.fixProgress(of: finding.id),
                isStale: headSHA.map { findingList.isStale(finding, headSHA: $0) } ?? false,
                canAskClaude: canAskClaude)
        }
    }

    private func findingActions(_ list: FindingList, session: ReviewSession) -> FindingActionHandler {
        FindingActionHandler(list: list, claude: claude, headSHA: session.detail?.headSHA) { findingSheet = $0 }
    }

    /// 指摘のファイルを開いてその行へジャンプする。ファイル全体への指摘はファイルの先頭に出ているので、先頭へ戻る
    private func open(_ finding: Finding, in session: ReviewSession) async {
        await reveal(finding.path, line: finding.line.map { LineRef(side: finding.side, line: $0) }, in: session)
    }

    /// ファイルを開いてその行へジャンプする。行がなければファイルの先頭へ戻る
    private func reveal(_ path: String, line: LineRef?, in session: ReviewSession) async {
        // 「前回のレビューから」に入っていないファイルは変更なしで表示されてしまうので、全体に戻して差分を開く
        if session.range == .sinceLastReview,
           !session.displayedFiles.contains(where: { $0.path == path }),
           session.files.contains(where: { $0.path == path }) {
            await changeRange(.all, in: session)
        }
        if session.selection == .file(path), displayedPath == path {
            if let line { web.revealLine(line) } else { web.scrollToTop() }
            return
        }
        pendingReveal = line.map { (path, $0) }
        session.selection = .file(path)
    }

    private func show(_ item: ReviewItem, in session: ReviewSession) async {
        switch item {
        case .overview:
            guard !Task.isCancelled else { return }
            fileUnavailableReason = nil
            tooLargePath = nil
            displayedPath = nil
            displayedFileIsUnchanged = false
            guard let detail = session.detail else { return }
            web.showOverview(html: OverviewHTML.render(detail: detail, conversation: session.conversation))
        case .file(let path):
            let display = await session.content(for: path, showsLarge: largePathsShown.contains(path))
            // 待っている間に別のファイルに切り替わっていたら、古い結果は表示しない
            // (書き込み後の描き直しは選択のタスクの外で呼ぶので、キャンセルだけでなく選択も確かめる)
            guard !Task.isCancelled, session.selection == item, let display else { return }
            switch display {
            case .diff(let payload):
                fileUnavailableReason = nil
                tooLargePath = nil
                let reveal = pendingReveal?.path == path ? pendingReveal?.line : nil
                pendingReveal = nil
                displayedPath = path
                displayedFileIsUnchanged = payload.isUnchanged
                shownMarkers = markers(for: path)
                shownReplyDrafts = replyDraftThreadIDs
                web.showFile(payload.withReplyDrafts(shownReplyDrafts), options: options, findings: shownMarkers, reveal: reveal)
            case .unavailable(let reason):
                fileUnavailableReason = reason
                tooLargePath = nil
                pendingReveal = nil
                displayedPath = nil
                displayedFileIsUnchanged = false
            case .tooLarge:
                fileUnavailableReason = nil
                tooLargePath = path
                pendingReveal = nil
                displayedPath = nil
                displayedFileIsUnchanged = false
            }
        }
    }

    private func showLarge(_ path: String, in session: ReviewSession) {
        Log.review.info("showing a large file ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) path=\(path, privacy: .public)")
        largePathsShown.insert(path)
        tooLargePath = nil
        Task { await show(.file(path), in: session) }
    }
}

/// 前面のレビューウィンドウでメニューから呼ぶ操作 (Quick Open や検索を開く)。
/// クロージャは比較できないので、どのウィンドウのものかを PR で比較できるようにして包む
struct ReviewWindowAction: Equatable {
    let ref: PRRef
    let perform: () -> Void

    static func == (lhs: ReviewWindowAction, rhs: ReviewWindowAction) -> Bool { lhs.ref == rhs.ref }
}

extension FocusedValues {
    /// ⌘P (メニューの「ファイルを開く…」) で使う
    @Entry var openQuickOpen: ReviewWindowAction?
    /// ⌘F (メニューの「検索…」) で差分の検索バーを出す
    @Entry var findInDiff: ReviewWindowAction?
    /// ⇧⌘F (メニューの「PR 全体を検索…」) で使う
    @Entry var searchPullRequest: ReviewWindowAction?
}

/// メニューの「ファイルを開く…」(⌘P)。前面がレビューウィンドウのときだけ有効
struct QuickOpenMenuItem: View {
    @FocusedValue(\.openQuickOpen) private var openQuickOpen

    var body: some View {
        Button("ファイルを開く…") { openQuickOpen?.perform() }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(openQuickOpen == nil)
    }
}

/// 編集メニューの「検索」。差分の検索バー (⌘F・⌘G・⇧⌘G) と PR 全体の検索 (⇧⌘F)。前面がレビューウィンドウのときだけ有効。
/// TextEditingCommands の「検索…」は差分にフォーカスがないと押せない (ファイルツリーで選んだ直後など) ので、
/// 検索バーは binding で出し、「次を検索」「前を検索」だけ検索バーと同じ操作を応答チェーンに送る
struct FindMenu: View {
    @FocusedValue(\.findInDiff) private var findInDiff
    @FocusedValue(\.searchPullRequest) private var searchPullRequest

    var body: some View {
        Menu("検索") {
            Button("検索…") { findInDiff?.perform() }
                .keyboardShortcut("f", modifiers: .command)
            Button("次を検索") { Self.send(.next) }
                .keyboardShortcut("g", modifiers: .command)
            Button("前を検索") { Self.send(.previous) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("PR 全体を検索…") { searchPullRequest?.perform() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        .disabled(findInDiff == nil)
    }

    /// 差分か検索バーにフォーカスがあれば、WebView が受け取って次 (前) の一致を選ぶ。
    /// WebView は sender をメニューの項目として扱い (NSMenuItem 以外を渡すと落ちる)、tag で操作を見分ける
    private static func send(_ action: NSFindPanelAction) {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        let handled = NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: item)
        Log.review.info("finding the \(action == .next ? "next" : "previous", privacy: .public) match in the diff handled=\(handled, privacy: .public)")
    }
}

/// ウィンドウの上に縦に並べるお知らせ (クローズ済み、新しいコミット、worktree の遅れ)
private struct ReviewBanner<Actions: View>: View {
    let systemImage: String
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Image(systemName: systemImage)
            Text(text)
            Spacer()
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// 指摘一覧を読み続けるタスクの id。置き場所が変わるか、レビューをやり直したら作り直す
private struct FindingsTaskID: Equatable {
    let config: WorkspaceConfig?
    let generation: Int
}

/// `.sheet(item:)` に渡す PR 全体の検索。表示と中身を 1 つの値にして、初回に空のシートが出ないようにする
private struct PatchSearchSheet: Identifiable {
    let id = UUID()
    let index: PatchIndex
}
