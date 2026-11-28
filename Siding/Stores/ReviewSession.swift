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
}

extension ReviewClient: ReviewDataSource {}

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
    private(set) var tree: [FileTreeNode] = []
    private(set) var conversation: [ConversationItem] = []
    private(set) var threads: [ReviewThread] = []
    var selection: ReviewItem = .overview

    private let dataSource: any ReviewDataSource
    /// 差分の base 側に使うコミット (base ブランチの先端ではなく merge base)
    private var baseCommit: String?
    /// キーは "commit:path"。コミット SHA が同じなら内容は変わらないので無効化しない (ウィンドウを閉じれば消える)
    private var contentCache: [String: FileContent] = [:]

    init(ref: PRRef, dataSource: any ReviewDataSource) {
        self.ref = ref
        self.dataSource = dataSource
    }

    func load() async {
        state = .loading
        do {
            let detail = try await dataSource.detail(ref)
            async let mergeBase = dataSource.mergeBase(ref, base: detail.baseSHA, head: detail.headSHA)
            async let files = dataSource.files(ref)
            async let conversation = dataSource.conversation(ref)
            async let threads = dataSource.reviewThreads(ref)
            let loadedFiles = try await files
            self.baseCommit = try await mergeBase
            self.conversation = try await conversation
            self.threads = try await threads
            self.files = loadedFiles
            self.tree = FileTreeNode.build(loadedFiles)
            self.detail = detail
            state = .loaded
        } catch {
            Log.store.error("review load failed ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            state = .failed(Self.message(for: error))
        }
    }

    func content(for path: String) async -> FileDisplay {
        guard let detail, let baseCommit, let change = files.first(where: { $0.path == path }) else {
            return .unavailable("ファイルが見つかりません")
        }
        do {
            async let base: FileContent? = change.status == .added
                ? nil : cachedContent(path: change.previousPath ?? change.path, commit: baseCommit)
            async let head: FileContent? = change.status == .removed
                ? nil : cachedContent(path: change.path, commit: detail.headSHA)
            let (baseContent, headContent) = try await (base, head)
            if let reason = Self.unavailableReason(baseContent) ?? Self.unavailableReason(headContent) {
                return .unavailable(reason)
            }
            let split = ThreadPayload.split(threads.filter { $0.path == path })
            return .diff(FilePayload(path: change.path, previousPath: change.previousPath,
                                     baseContent: baseContent?.text, headContent: headContent?.text,
                                     threads: split.current, outdatedThreads: split.outdated))
        } catch {
            Log.store.error("content load failed path=\(path, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            return .unavailable("読み込みに失敗しました: \(error.localizedDescription)")
        }
    }

    private func cachedContent(path: String, commit: String) async throws -> FileContent {
        let key = "\(commit):\(path)"
        if let cached = contentCache[key] { return cached }
        let content = try await dataSource.content(ref, path: path, commit: commit)
        contentCache[key] = content
        return content
    }

    private static func unavailableReason(_ content: FileContent?) -> String? {
        switch content {
        case .binary: "バイナリファイルです"
        case .tooLarge: "ファイルが大きすぎます"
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
