import Foundation
import Observation
import os

/// レビューウィンドウが使う GitHub のデータ。テストでは fake に差し替える
nonisolated protocol ReviewDataSource: Sendable {
    func detail(_ ref: PRRef) async throws -> PRDetail
    func mergeBase(_ ref: PRRef, base: String, head: String) async throws -> String
    func files(_ ref: PRRef) async throws -> [FileChange]
    func conversation(_ ref: PRRef) async throws -> [ConversationItem]
    func reviewThreads(_ ref: PRRef) async throws -> [ReviewThread]
    func content(_ ref: PRRef, path: String, commit: String) async throws -> FileContent
    func compareFiles(_ ref: PRRef, base: String, head: String) async throws -> [FileChange]
    func lastReviewedCommit(_ ref: PRRef) async throws -> String?
    func viewedStates(_ ref: PRRef) async throws -> ViewedStates
    func setViewed(pullRequestID: String, path: String, viewed: Bool) async throws
}

extension ReviewClient: ReviewDataSource {}

/// 差分に出す範囲
nonisolated enum DiffRange: Hashable, Sendable {
    /// PR 全体 (merge base から head)
    case all
    /// 前回レビューしたコミットから head
    case sinceLastReview
}

/// レビューウィンドウでいま見ているもの
nonisolated enum ReviewItem: Hashable, Sendable {
    case overview
    /// 値はファイルのパス
    case file(String)
}

nonisolated enum FileDisplay: Equatable, Sendable {
    case diff(FilePayload)
    /// 差分を表示できない理由
    case unavailable(String)
    /// WebView のメモリを食いすぎないよう表示を控えた。利用者が頼めば表示できる
    case tooLarge
}

/// レビューウィンドウ 1 つ分の状態
@Observable
final class ReviewSession {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let ref: PRRef
    private(set) var state: LoadState = .loading
    private(set) var detail: PRDetail?
    private(set) var files: [FileChange] = []
    /// 表示中の範囲のファイルのツリー
    private(set) var tree: [FileTreeNode] = []
    /// 自分が最後にレビューしたコミット。head と同じ・見つからない・取得に失敗したら nil
    private(set) var lastReviewedCommit: String?
    private(set) var range: DiffRange = .all
    /// 「前回から」に切り替えられなかった理由
    private(set) var rangeError: String?
    /// 最後に GitHub から取った head。detail (読み込み済みの head) と違えば新しいコミットがある
    private(set) var remoteHeadSHA: String?
    /// setRange / load のたびに進める。await の間に別の切り替えや再読み込みがあったら古い結果を捨てるため
    private var rangeGeneration = 0
    /// スレッド・head を取りに行くたび (load / refreshThreads / checkForUpdates) に進める。
    /// 応答の着く順は送った順と限らないので、より新しい取得が反映済みなら古い応答は捨てる
    private var fetchGeneration = 0
    private var appliedThreadsGeneration = 0
    private var appliedHeadGeneration = 0
    private var sinceLastReviewFiles: [FileChange] = []
    /// キーは "commit...head"。head が変わるまで (load し直すまで) 同じ結果を使う
    private var compareCache: [String: [FileChange]] = [:]
    private(set) var conversation: [ConversationItem] = []
    private(set) var threads: [ReviewThread] = []
    /// ファイルごとのインラインコメント数 (返信と自分の未送信のコメントを含む)。ツリーに表示する
    private(set) var commentCounts: [String: Int] = [:]
    /// ファイルごとの Viewed。キーはパス
    private(set) var viewedStates: [String: FileViewedState] = [:]
    /// Viewed を付け外しするのに使う。取得できていなければ nil
    private var pullRequestID: String?
    /// Viewed を取りに行くたびと付け外しのたびに進める。取得中に付け外しがあったら、その応答で上書きしない
    private var viewedGeneration = 0
    var selection: ReviewItem = .overview

    /// コメント欄から挿入できるメンション (`@` なし)。作者を先頭に、レビュー依頼中の人、チーム、会話やスレッドに書いた人の順。
    /// bot は除く
    var mentionCandidates: [String] {
        let author = detail?.authorLogin.map { [$0] } ?? []
        let teams = (detail?.requestedTeams ?? []).map { "\(ref.owner)/\($0)" }
        let commenters = (conversation.map(\.authorLogin) + threads.flatMap { $0.comments.map(\.authorLogin) }).compactMap { $0 }
        let ordered = author + (detail?.requestedReviewers ?? []) + teams + commenters
        var seen = Set<String>()
        return ordered.filter { !$0.hasSuffix("[bot]") && seen.insert($0).inserted }
    }

    /// load のたびに呼んでデータソースを作り直す。設定でトークンを直したあと「再読み込み」で回復できるように。
    /// nil を返したらトークンが未設定
    private let makeDataSource: () -> (any ReviewDataSource)?
    private var dataSource: (any ReviewDataSource)?
    /// 差分の base 側に使うコミット (base ブランチの先端ではなく merge base)
    private var baseCommit: String?
    /// キーは "commit:path"。コミット SHA が同じなら内容は変わらないので無効化しない (ウィンドウを閉じれば消える)
    private var contentCache: [String: FileContent] = [:]

    /// GitHub が patch を返さず、変更行数がこれより多いファイルは内容を取りに行かない (生成ファイルなどで巨大なことが多い)
    static let maxLinesWithoutPatch = 20_000
    /// これより大きいファイルは、利用者が許可しない限り差分を表示しない
    static let maxContentBytes = 1_048_576

    init(ref: PRRef, makeDataSource: @escaping () -> (any ReviewDataSource)?) {
        self.ref = ref
        self.makeDataSource = makeDataSource
    }

    convenience init(ref: PRRef, dataSource: any ReviewDataSource) {
        self.init(ref: ref) { dataSource }
    }

    /// 表示中の範囲のファイル。`files` は常に PR 全体
    var displayedFiles: [FileChange] {
        range == .sinceLastReview ? sinceLastReviewFiles : files
    }

    var hasNewCommits: Bool { remoteHeadSHA != nil && remoteHeadSHA != detail?.headSHA }

    var canMarkViewed: Bool { pullRequestID != nil }

    func load() async {
        state = .loading
        range = .all
        rangeError = nil
        sinceLastReviewFiles = []
        compareCache = [:]
        remoteHeadSHA = nil
        rangeGeneration += 1
        // 読み込み前に始まった取得の応答は、読み込んだ内容を上書きしないように捨てる
        fetchGeneration += 1
        appliedThreadsGeneration = fetchGeneration
        appliedHeadGeneration = fetchGeneration
        viewedGeneration += 1
        guard let dataSource = makeDataSource() else {
            state = .failed("GitHub のトークンが未設定です。設定 (⌘,) で入力してから再読み込みしてください。")
            return
        }
        self.dataSource = dataSource
        do {
            let detail = try await dataSource.detail(ref)
            async let mergeBase = Self.fetchMergeBase(dataSource, ref: ref, detail: detail)
            async let files = dataSource.files(ref)
            async let conversation = dataSource.conversation(ref)
            async let threads = dataSource.reviewThreads(ref)
            async let lastReviewed = Self.fetchLastReviewedCommit(dataSource, ref: ref)
            async let viewed = Self.fetchViewedStates(dataSource, ref: ref)
            let loadedFiles = try await files
            self.baseCommit = await mergeBase
            self.conversation = try await conversation
            setThreads(try await threads)
            self.files = loadedFiles
            self.tree = FileTreeNode.build(loadedFiles)
            let lastReviewedCommit = await lastReviewed
            self.lastReviewedCommit = lastReviewedCommit == detail.headSHA ? nil : lastReviewedCommit
            let loadedViewed = await viewed
            self.pullRequestID = loadedViewed?.pullRequestID
            self.viewedStates = loadedViewed?.states ?? [:]
            self.detail = detail
            self.remoteHeadSHA = detail.headSHA
            state = .loaded
        } catch {
            Log.store.error("review load failed ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            state = .failed(Self.message(for: error))
        }
    }

    /// compare API が重くて失敗しても読み込みは失敗にしない。base ブランチの先頭で代わりにする
    /// (base が PR の分岐後に進んでいると、その分も差分に混ざる)
    private static func fetchMergeBase(_ dataSource: any ReviewDataSource, ref: PRRef, detail: PRDetail) async -> String {
        do {
            return try await dataSource.mergeBase(ref, base: detail.baseSHA, head: detail.headSHA)
        } catch {
            Log.store.error("merge base failed, using the base branch tip instead ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return detail.baseSHA
        }
    }

    /// 失敗しても読み込みは失敗にしない (「前回から」が選べないだけ)
    private static func fetchLastReviewedCommit(_ dataSource: any ReviewDataSource, ref: PRRef) async -> String? {
        do {
            return try await dataSource.lastReviewedCommit(ref)
        } catch {
            Log.store.error("last reviewed commit failed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// 失敗しても読み込みは失敗にしない (Viewed を付け外しできないだけ)
    private static func fetchViewedStates(_ dataSource: any ReviewDataSource, ref: PRRef) async -> ViewedStates? {
        do {
            return try await dataSource.viewedStates(ref)
        } catch {
            Log.store.error("viewed states failed ref=\(ref.repository, privacy: .public)#\(ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// 表示を先に変えてから GitHub に反映する。失敗したら (そのあと別の付け外しで変わっていなければ) 元に戻して投げる
    func setViewed(_ path: String, _ viewed: Bool) async throws {
        guard let pullRequestID, let dataSource else { return }
        let previous = viewedStates[path]
        let optimistic: FileViewedState = viewed ? .viewed : .unviewed
        viewedStates[path] = optimistic
        viewedGeneration += 1
        do {
            try await dataSource.setViewed(pullRequestID: pullRequestID, path: path, viewed: viewed)
            Log.store.info("set viewed path=\(path, privacy: .public) viewed=\(viewed, privacy: .public)")
        } catch {
            Log.store.error("set viewed failed path=\(path, privacy: .public) viewed=\(viewed, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            if viewedStates[path] == optimistic { viewedStates[path] = previous }
            throw error
        }
    }

    func setRange(_ newRange: DiffRange) async {
        rangeGeneration += 1
        let generation = rangeGeneration
        rangeError = nil
        switch newRange {
        case .all:
            range = .all
            tree = FileTreeNode.build(files)
        case .sinceLastReview:
            guard state == .loaded, let lastReviewedCommit, let detail else {
                range = .all
                return
            }
            do {
                let changed = try await compare(since: lastReviewedCommit, head: detail.headSHA)
                guard generation == rangeGeneration else { return }
                sinceLastReviewFiles = changed
                range = .sinceLastReview
                tree = FileTreeNode.build(changed)
            } catch {
                guard generation == rangeGeneration else { return }
                Log.store.error("range compare failed ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
                range = .all
                tree = FileTreeNode.build(files)
                rangeError = "前回レビューしたコミットとの差分を取得できませんでした: \(Self.message(for: error))"
            }
        }
    }

    /// compare `commit...head` に変更があるパス (リネーム元も含む)。取得できなければ nil
    func changedPaths(since commit: String) async -> Set<String>? {
        guard let detail else { return nil }
        if commit == detail.headSHA { return [] }
        do {
            let changed = try await compare(since: commit, head: detail.headSHA)
            return Set(changed.flatMap { [$0.path, $0.previousPath].compactMap { $0 } })
        } catch {
            Log.store.error("changed paths failed ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func compare(since commit: String, head: String) async throws -> [FileChange] {
        let key = "\(commit)...\(head)"
        if let cached = compareCache[key] { return cached }
        guard let dataSource = dataSource ?? makeDataSource() else { throw GitHubError.unauthorized }
        let changed = try await dataSource.compareFiles(ref, base: commit, head: head)
        compareCache[key] = changed
        return changed
    }

    /// PR の head が進んでいないか見る。表示中の差分は入れ替えない (読んでいる最中に変わらないように)。
    /// スレッドと Viewed も取り直し、スレッドを反映したらその取得を始めた時刻を返す (失敗したか、より新しい取得に追い越されたら nil)
    @discardableResult
    func checkForUpdates() async -> Date? {
        guard state == .loaded, let dataSource = dataSource ?? makeDataSource() else { return nil }
        let startedAt = Date.now
        fetchGeneration += 1
        let generation = fetchGeneration
        // 新しいコミットが積まれると GitHub は Viewed を DISMISSED に戻すので取り直す
        viewedGeneration += 1
        let viewedFetchGeneration = viewedGeneration
        async let viewed = Self.fetchViewedStates(dataSource, ref: ref)
        do {
            let headSHA = try await dataSource.detail(ref).headSHA
            if generation > appliedHeadGeneration {
                remoteHeadSHA = headSHA
                appliedHeadGeneration = generation
            }
        } catch {
            Log.store.error("update check failed ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        }
        let threadsFetchedAt = await fetchThreads(dataSource, generation: generation, startedAt: startedAt)
        // 失敗したら前の値のまま
        if let viewed = await viewed, viewedFetchGeneration == viewedGeneration {
            pullRequestID = viewed.pullRequestID
            viewedStates = viewed.states
        }
        return threadsFetchedAt
    }

    /// スレッドとファイルごとのコメント数だけ取り直す (pending review に積んだ・外した・送信したあと)。
    /// 反映したらその取得を始めた時刻を返す。失敗したか、より新しい取得に追い越されたら前の値のままにして nil を返す
    /// (古いスレッドで reconcile しないように。次の「再読み込み」で取り直せる)
    @discardableResult
    func refreshThreads() async -> Date? {
        guard state == .loaded, let dataSource = dataSource ?? makeDataSource() else { return nil }
        let startedAt = Date.now
        fetchGeneration += 1
        return await fetchThreads(dataSource, generation: fetchGeneration, startedAt: startedAt)
    }

    private func fetchThreads(_ dataSource: any ReviewDataSource, generation: Int, startedAt: Date) async -> Date? {
        guard generation > appliedThreadsGeneration else { return nil }
        do {
            let threads = try await dataSource.reviewThreads(ref)
            guard generation > appliedThreadsGeneration else { return nil }
            setThreads(threads)
            appliedThreadsGeneration = generation
            return startedAt
        } catch {
            Log.store.error("review threads refresh failed ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func setThreads(_ threads: [ReviewThread]) {
        self.threads = threads
        commentCounts = threads.reduce(into: [:]) { counts, thread in
            counts[thread.path, default: 0] += thread.comments.count
        }
    }

    /// 読み込みがキャンセルされた (別のファイルに切り替えた) ときは nil。呼び出し側は何も表示しない。
    /// `showsLarge` なら大きすぎるファイルも表示する
    func content(for path: String, showsLarge: Bool = false) async -> FileDisplay? {
        let rangeBase = range == .sinceLastReview ? lastReviewedCommit : baseCommit
        guard let detail, let rangeBase else {
            return .unavailable("ファイルが見つかりません")
        }
        let change = displayedFiles.first(where: { $0.path == path })
        if let change, !showsLarge, !change.hasPatch && change.additions + change.deletions > Self.maxLinesWithoutPatch {
            return .tooLarge
        }
        do {
            let baseContent, headContent: FileContent?
            if let change {
                async let base: FileContent? = change.status == .added
                    ? nil : cachedContent(path: change.previousPath ?? change.path, commit: rangeBase)
                async let head: FileContent? = change.status == .removed
                    ? nil : cachedContent(path: change.path, commit: detail.headSHA)
                (baseContent, headContent) = try await (base, head)
            } else {
                // 差分にないファイル (指摘で開いたものなど) は、head の内容を変更前後の両方にして変更なしで見せる
                let content = try await cachedContent(path: path, commit: detail.headSHA)
                (baseContent, headContent) = (content, content)
            }
            if Task.isCancelled { return nil }
            if let reason = Self.unavailableReason(baseContent) ?? Self.unavailableReason(headContent) {
                return .unavailable(reason)
            }
            if !showsLarge, [baseContent, headContent].contains(where: { ($0?.text?.utf8.count ?? 0) > Self.maxContentBytes }) {
                return .tooLarge
            }
            let split = ThreadPayload.split(threads.filter { $0.path == path })
            return .diff(FilePayload(path: path, previousPath: change?.previousPath,
                                     baseContent: baseContent?.text, headContent: headContent?.text,
                                     threads: split.current, outdatedThreads: split.outdated))
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch {
            Log.store.error("content load failed path=\(path, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return .unavailable("読み込みに失敗しました: \(error.localizedDescription)")
        }
    }

    private func cachedContent(path: String, commit: String) async throws -> FileContent {
        let key = "\(commit):\(path)"
        if let cached = contentCache[key] { return cached }
        guard let dataSource else { throw GitHubError.unauthorized }
        let content = try await dataSource.content(ref, path: path, commit: commit)
        contentCache[key] = content
        return content
    }

    private static func unavailableReason(_ content: FileContent?) -> String? {
        switch content {
        case .binary: "バイナリファイルです"
        case .tooLarge: "GitHub から取得できないほど大きいファイルです"
        case .notFound: "ファイルの内容を取得できません"
        case .text, nil: nil
        }
    }

    static func message(for error: any Error) -> String {
        switch error {
        case GitHubError.unauthorized:
            "GitHub のトークンが無効です。設定 (⌘,) でトークンを確認してください。"
        case GitHubError.http(status: 404):
            "PR が見つからないか、アクセスする権限がありません。"
        default:
            error.localizedDescription
        }
    }
}

private nonisolated extension FileContent {
    var text: String? {
        if case .text(let text) = self { return text }
        return nil
    }
}
