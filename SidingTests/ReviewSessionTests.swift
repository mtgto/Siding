import Foundation
import Testing
@testable import Siding

/// GitHub との通信の代わり。返す値を決めておき、呼ばれた引数を記録する
private actor FakeDataSource: ReviewDataSource {
    var detailResult: Result<PRDetail, any Error>
    var files: [FileChange] = []
    var threads: [ReviewThread] = []
    var conversationItems: [ConversationItem] = []
    /// (commit, path) → 内容。登録がなければ notFound
    var contents: [String: FileContent] = [:]
    var failingContentPaths: Set<String> = []
    var cancelledContentPaths: Set<String> = []
    private(set) var contentCalls: [(path: String, commit: String)] = []
    var compareResult: Result<[FileChange], any Error> = .success([])
    private(set) var compareCalls: [(base: String, head: String)] = []
    /// true の間 compareFiles は releaseCompare まで待つ
    var holdCompare = false
    private var compareWaiters: [CheckedContinuation<Void, Never>] = []
    var lastReviewedResult: Result<String?, any Error> = .success(nil)
    /// true の間 detail / reviewThreads は呼ばれた時点の値を持ったまま releaseFetches まで待つ (古い応答が遅れて着く状況)
    private var holdFetches = false
    private var fetchWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var detailCalls = 0
    private(set) var threadsCalls = 0
    var viewedResult: Result<ViewedStates, any Error> = .success(ViewedStates(pullRequestID: "PR_1", states: [:]))
    /// true の間 viewedStates は呼ばれた時点の値を持ったまま releaseViewed まで待つ
    private var holdViewed = false
    private var viewedWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var viewedCalls = 0
    var setViewedError: (any Error)?
    private(set) var setViewedCalls: [(pullRequestID: String, path: String, viewed: Bool)] = []

    init(detail: Result<PRDetail, any Error> = .success(FakeDataSource.sampleDetail)) {
        detailResult = detail
    }

    static let sampleDetail = PRDetail(title: "Add feature", bodyHTML: "<p>body</p>", authorLogin: "alice",
                                       htmlURL: URL(string: "https://github.com/o/r/pull/1")!, baseRef: "main", headRef: "feature",
                                       baseSHA: "baseTip", headSHA: "head", isDraft: false)

    func configure(files: [FileChange] = [], threads: [ReviewThread] = [], contents: [String: FileContent] = [:],
                   failing: Set<String> = [], cancelled: Set<String> = []) {
        self.files = files
        self.threads = threads
        self.contents = contents
        failingContentPaths = failing
        cancelledContentPaths = cancelled
    }

    func detail(_ ref: PRRef) async throws -> PRDetail {
        detailCalls += 1
        let result = detailResult
        if holdFetches { await withCheckedContinuation { fetchWaiters.append($0) } }
        return try result.get()
    }
    var mergeBaseResult: Result<String, any Error> = .success("mergeBase")
    func mergeBase(_ ref: PRRef, base: String, head: String) async throws -> String { try mergeBaseResult.get() }
    func setMergeBase(_ result: Result<String, any Error>) { mergeBaseResult = result }
    func files(_ ref: PRRef) async throws -> [FileChange] { files }
    func conversation(_ ref: PRRef) async throws -> [ConversationItem] { conversationItems }
    func reviewThreads(_ ref: PRRef) async throws -> [ReviewThread] {
        threadsCalls += 1
        let snapshot = threads
        if holdFetches { await withCheckedContinuation { fetchWaiters.append($0) } }
        return snapshot
    }
    func setHoldFetches(_ hold: Bool) { holdFetches = hold }
    func releaseFetches() {
        fetchWaiters.forEach { $0.resume() }
        fetchWaiters = []
    }
    func compareFiles(_ ref: PRRef, base: String, head: String) async throws -> [FileChange] {
        compareCalls.append((base, head))
        if holdCompare { await withCheckedContinuation { compareWaiters.append($0) } }
        return try compareResult.get()
    }
    func lastReviewedCommit(_ ref: PRRef) async throws -> String? { try lastReviewedResult.get() }
    func setHoldCompare(_ hold: Bool) { holdCompare = hold }
    func releaseCompare() {
        holdCompare = false
        compareWaiters.forEach { $0.resume() }
        compareWaiters = []
    }
    func setCompare(_ result: Result<[FileChange], any Error>) { compareResult = result }
    func setLastReviewed(_ result: Result<String?, any Error>) { lastReviewedResult = result }
    func setDetail(_ detail: PRDetail) { detailResult = .success(detail) }
    func setConversation(_ items: [ConversationItem]) { conversationItems = items }
    func viewedStates(_ ref: PRRef) async throws -> ViewedStates {
        viewedCalls += 1
        let result = viewedResult
        if holdViewed { await withCheckedContinuation { viewedWaiters.append($0) } }
        return try result.get()
    }
    func setViewed(pullRequestID: String, path: String, viewed: Bool) async throws {
        setViewedCalls.append((pullRequestID, path, viewed))
        if let setViewedError { throw setViewedError }
    }
    func setViewedStates(_ result: Result<ViewedStates, any Error>) { viewedResult = result }
    func failSetViewed(with error: any Error) { setViewedError = error }
    func setHoldViewed(_ hold: Bool) { holdViewed = hold }
    func releaseViewed() {
        holdViewed = false
        viewedWaiters.forEach { $0.resume() }
        viewedWaiters = []
    }
    func content(_ ref: PRRef, path: String, commit: String) async throws -> FileContent {
        contentCalls.append((path, commit))
        if failingContentPaths.contains(path) { throw GitHubError.http(status: 500) }
        if cancelledContentPaths.contains(path) { throw URLError(.cancelled) }
        return contents["\(commit):\(path)"] ?? .notFound
    }
}

struct ReviewSessionTests {
    private let ref = PRRef(owner: "o", name: "r", number: 1)

    private func change(_ path: String, previousPath: String? = nil, status: FileChangeStatus = .modified) -> FileChange {
        FileChange(path: path, previousPath: previousPath, status: status, additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-old\n+new")
    }

    @Test func usesTheBaseBranchTipWhenMergeBaseFails() async {
        let source = FakeDataSource()
        await source.setMergeBase(.failure(GitHubError.http(status: 504)))
        await source.configure(files: [change("a.rb")], contents: ["baseTip:a.rb": .text("old"), "head:a.rb": .text("new")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.state == .loaded)
        let display = await session.content(for: "a.rb")
        guard case .diff(let payload) = display else {
            Issue.record("expected diff, got \(display)")
            return
        }
        #expect(payload.baseContent == "old")
    }

    @Test func loadsDetailFilesConversationAndThreads() async {
        let source = FakeDataSource()
        await source.configure(files: [change("app/a.rb")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.state == .loaded)
        #expect(session.detail?.title == "Add feature")
        #expect(session.files.map(\.path) == ["app/a.rb"])
        #expect(session.tree.first?.name == "app")
        #expect(session.selection == .overview)
    }

    @Test func mentionCandidatesPutTheAuthorFirstThenRequestedThenCommenters() async {
        let source = FakeDataSource()
        var detail = FakeDataSource.sampleDetail
        detail.requestedReviewers = ["bob", "alice"]
        detail.requestedTeams = ["core"]
        await source.setDetail(detail)
        let url = URL(string: "https://github.com")!
        await source.setConversation([
            ConversationItem(id: "1", authorLogin: "carol", bodyHTML: "", createdAt: .now, url: url, kind: .comment),
            ConversationItem(id: "2", authorLogin: "github-actions[bot]", bodyHTML: "", createdAt: .now, url: url, kind: .comment),
            ConversationItem(id: "3", authorLogin: "bob", bodyHTML: "", createdAt: .now, url: url, kind: .review(state: "COMMENTED")),
        ])
        let comment = ReviewComment(id: "c", authorLogin: "dave", bodyHTML: "", createdAt: .now, url: url, isPending: false)
        await source.configure(threads: [
            ReviewThread(id: "t", path: "a.rb", line: 1, originalLine: 1, diffSide: .right, isResolved: false, isOutdated: false,
                         comments: [comment]),
        ])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.mentionCandidates == ["alice", "bob", "o/core", "carol", "dave"])
    }

    @Test func usesMergeBaseNotBaseBranchHeadForBaseContent() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], contents: ["mergeBase:a.rb": .text("old"), "head:a.rb": .text("new")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        let display = await session.content(for: "a.rb")
        guard case .diff(let payload) = display else {
            Issue.record("expected diff, got \(display)")
            return
        }
        #expect(payload.baseContent == "old")
        #expect(payload.headContent == "new")
        #expect(await source.contentCalls.map(\.commit).sorted() == ["head", "mergeBase"])
    }

    @Test func usesPreviousPathForRenamedFileBase() async {
        let source = FakeDataSource()
        await source.configure(files: [change("new.rb", previousPath: "old.rb", status: .renamed)],
                               contents: ["mergeBase:old.rb": .text("old"), "head:new.rb": .text("new")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        guard case .diff(let payload) = await session.content(for: "new.rb") else {
            Issue.record("expected diff")
            return
        }
        #expect(payload.previousPath == "old.rb")
        #expect(payload.baseContent == "old")
    }

    @Test func addedFileHasNoBaseAndRemovedFileHasNoHead() async {
        let source = FakeDataSource()
        await source.configure(files: [change("added.rb", status: .added), change("removed.rb", status: .removed)],
                               contents: ["head:added.rb": .text("new"), "mergeBase:removed.rb": .text("old")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        guard case .diff(let added) = await session.content(for: "added.rb"),
              case .diff(let removed) = await session.content(for: "removed.rb") else {
            Issue.record("expected diffs")
            return
        }
        #expect(added.baseContent == nil)
        #expect(added.headContent == "new")
        #expect(removed.baseContent == "old")
        #expect(removed.headContent == nil)
        #expect(await source.contentCalls.count == 2)
    }

    @Test func fileOutsideTheDiffShowsItsHeadContentUnchanged() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], contents: ["head:lib/b.rb": .text("same")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        guard case .diff(let payload) = await session.content(for: "lib/b.rb") else {
            Issue.record("expected diff")
            return
        }
        #expect(payload.path == "lib/b.rb")
        #expect(payload.baseContent == "same")
        #expect(payload.headContent == "same")
        #expect(await source.contentCalls.map(\.commit) == ["head"])
        #expect(await session.content(for: "missing.rb") == .unavailable("ファイルの内容を取得できません"))
    }

    @Test func cachesContentPerCommitAndPath() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], contents: ["mergeBase:a.rb": .text("old"), "head:a.rb": .text("new")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        _ = await session.content(for: "a.rb")
        _ = await session.content(for: "a.rb")
        #expect(await source.contentCalls.count == 2)
    }

    @Test func binaryOrTooLargeFileIsUnavailableWithReason() async {
        let source = FakeDataSource()
        await source.configure(files: [change("img.png"), change("big.json")],
                               contents: ["mergeBase:img.png": .binary, "head:img.png": .binary,
                                          "mergeBase:big.json": .text("{}"), "head:big.json": .tooLarge])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(await session.content(for: "img.png") == .unavailable("バイナリファイルです"))
        #expect(await session.content(for: "big.json", showsLarge: true) == .unavailable("GitHub から取得できないほど大きいファイルです"))
    }

    @Test func largeFileIsShownOnlyWhenAsked() async {
        let source = FakeDataSource()
        let large = String(repeating: "a", count: ReviewSession.maxContentBytes + 1)
        await source.configure(files: [change("big.json")], contents: ["mergeBase:big.json": .text("{}"), "head:big.json": .text(large)])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(await session.content(for: "big.json") == .tooLarge)
        guard case .diff(let payload) = await session.content(for: "big.json", showsLarge: true) else {
            Issue.record("expected diff")
            return
        }
        #expect(payload.headContent == large)
    }

    @Test func contentFailureOnlyAffectsThatFile() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], failing: ["a.rb"])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        let display = await session.content(for: "a.rb")
        guard case .unavailable(let reason) = display else {
            Issue.record("expected unavailable, got \(display)")
            return
        }
        #expect(reason.hasPrefix("読み込みに失敗しました"))
        #expect(session.state == .loaded)
    }

    @Test func threadsAreSplitIntoCurrentAndOutdatedForTheFile() async {
        let comment = ReviewComment(id: "c", authorLogin: nil, bodyHTML: "", createdAt: .now, url: URL(string: "https://github.com")!, isPending: false)
        let threads = [
            ReviewThread(id: "t1", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false, comments: [comment]),
            ReviewThread(id: "t2", path: "a.rb", line: nil, originalLine: 9, diffSide: .right, isResolved: false, isOutdated: true, comments: [comment]),
            ReviewThread(id: "t3", path: "other.rb", line: 1, originalLine: 1, diffSide: .left, isResolved: false, isOutdated: false, comments: [comment]),
        ]
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], threads: threads, contents: ["mergeBase:a.rb": .text("a"), "head:a.rb": .text("b")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        guard case .diff(let payload) = await session.content(for: "a.rb") else {
            Issue.record("expected diff")
            return
        }
        #expect(payload.threads.map(\.id) == ["t1"])
        #expect(payload.outdatedThreads.map(\.id) == ["t2"])
    }

    @Test func unauthorizedLoadFailsWithMessage() async {
        let session = ReviewSession(ref: ref, dataSource: FakeDataSource(detail: .failure(GitHubError.unauthorized)))
        await session.load()
        guard case .failed(let message) = session.state else {
            Issue.record("expected failed, got \(session.state)")
            return
        }
        #expect(message.contains("トークン"))
    }

    @Test func notFoundLoadFailsWithMessage() async {
        let session = ReviewSession(ref: ref, dataSource: FakeDataSource(detail: .failure(GitHubError.http(status: 404))))
        await session.load()
        guard case .failed(let message) = session.state else {
            Issue.record("expected failed, got \(session.state)")
            return
        }
        #expect(message.contains("見つからない"))
    }

    @Test func cancelledContentLoadReturnsNilInsteadOfFailure() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], cancelled: ["a.rb"])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(await session.content(for: "a.rb") == nil)
    }

    @Test func reloadUsesFreshDataSourceSoFixedTokenRecovers() async {
        let broken = FakeDataSource(detail: .failure(GitHubError.unauthorized))
        let fixed = FakeDataSource()
        var sources: [any ReviewDataSource] = [broken, fixed]
        let session = ReviewSession(ref: ref) { sources.removeFirst() }
        await session.load()
        #expect(session.state != .loaded)
        await session.load()
        #expect(session.state == .loaded)
    }

    @Test func missingTokenFailsWithMessage() async {
        let session = ReviewSession(ref: ref) { nil }
        await session.load()
        guard case .failed(let message) = session.state else {
            Issue.record("expected failed, got \(session.state)")
            return
        }
        #expect(message.contains("トークン"))
    }

    @Test func hugeFileWithoutPatchIsTooLargeWithoutFetching() async {
        let source = FakeDataSource()
        let huge = FileChange(path: "generated.json", previousPath: nil, status: .modified, additions: 40_000, deletions: 30_000, patch: nil)
        await source.configure(files: [huge])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(await session.content(for: "generated.json") == .tooLarge)
        #expect(await source.contentCalls.isEmpty)
    }

    @Test func hugeFileWithoutPatchIsFetchedWhenAsked() async {
        let source = FakeDataSource()
        let huge = FileChange(path: "generated.json", previousPath: nil, status: .modified, additions: 40_000, deletions: 30_000, patch: nil)
        await source.configure(files: [huge], contents: ["mergeBase:generated.json": .text("old"), "head:generated.json": .text("new")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        guard case .diff = await session.content(for: "generated.json", showsLarge: true) else {
            Issue.record("expected diff")
            return
        }
    }

    @Test func countsCommentsPerFileIncludingPending() async {
        func comment(_ id: String, pending: Bool = false) -> ReviewComment {
            ReviewComment(id: id, authorLogin: nil, bodyHTML: "", createdAt: .now, url: URL(string: "https://github.com")!, isPending: pending)
        }
        let threads = [
            ReviewThread(id: "t1", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false,
                         comments: [comment("c1"), comment("c2")]),
            ReviewThread(id: "t2", path: "a.rb", line: nil, originalLine: 9, diffSide: .right, isResolved: true, isOutdated: true,
                         comments: [comment("c3", pending: true)]),
            ReviewThread(id: "t3", path: "b.rb", line: 1, originalLine: 1, diffSide: .left, isResolved: false, isOutdated: false,
                         comments: [comment("c4")]),
        ]
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb"), change("c.rb")], threads: threads)
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.commentCounts == ["a.rb": 3, "b.rb": 1])
    }
    @Test func refreshThreadsUpdatesThreadsAndCounts() async {
        func comment(_ id: String, pending: Bool = false) -> ReviewComment {
            ReviewComment(id: id, authorLogin: nil, bodyHTML: "", createdAt: .now, url: URL(string: "https://github.com")!, isPending: pending)
        }
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb")], threads: [
            ReviewThread(id: "t1", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false,
                         comments: [comment("c1")]),
        ])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        session.selection = .file("a.rb")
        let newThreads = [
            ReviewThread(id: "t1", path: "a.rb", line: 3, originalLine: 3, diffSide: .right, isResolved: false, isOutdated: false,
                         comments: [comment("c1")]),
            ReviewThread(id: "t2", path: "b.rb", line: 1, originalLine: 1, diffSide: .right, isResolved: false, isOutdated: false,
                         comments: [comment("c2", pending: true), comment("c3", pending: true)]),
        ]
        await source.configure(files: [change("a.rb"), change("b.rb")], threads: newThreads)
        await session.refreshThreads()
        #expect(session.threads == newThreads)
        #expect(session.commentCounts == ["a.rb": 1, "b.rb": 2])
        #expect(session.state == .loaded)
        #expect(session.selection == .file("a.rb"))
    }

    private func detail(headSHA: String) -> PRDetail {
        let d = FakeDataSource.sampleDetail
        return PRDetail(title: d.title, bodyHTML: d.bodyHTML, authorLogin: d.authorLogin, htmlURL: d.htmlURL,
                        baseRef: d.baseRef, headRef: d.headRef, baseSHA: d.baseSHA, headSHA: headSHA, isDraft: d.isDraft)
    }

    @Test func loadsLastReviewedCommit() async {
        let source = FakeDataSource()
        await source.setLastReviewed(.success("old1"))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.lastReviewedCommit == "old1")
    }

    @Test func lastReviewedCommitEqualToHeadIsNil() async {
        let source = FakeDataSource()
        await source.setLastReviewed(.success("head"))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.lastReviewedCommit == nil)
    }

    @Test func lastReviewedCommitFailureDoesNotFailLoad() async {
        let source = FakeDataSource()
        await source.setLastReviewed(.failure(GitHubError.http(status: 500)))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.state == .loaded)
        #expect(session.lastReviewedCommit == nil)
    }

    @Test func sinceLastReviewShowsCompareFilesAndUsesOldBase() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb")],
                               contents: ["old1:a.rb": .text("prev"), "head:a.rb": .text("new"), "mergeBase:a.rb": .text("orig")])
        await source.setLastReviewed(.success("old1"))
        await source.setCompare(.success([change("a.rb")]))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await session.setRange(.sinceLastReview)
        await session.setRange(.sinceLastReview)
        #expect(session.range == .sinceLastReview)
        #expect(session.displayedFiles.map(\.path) == ["a.rb"])
        #expect(session.files.map(\.path) == ["a.rb", "b.rb"])
        #expect(session.tree.first?.name == "a.rb")
        #expect(await source.compareCalls.count == 1)
        guard case .diff(let payload) = await session.content(for: "a.rb") else {
            Issue.record("expected diff")
            return
        }
        #expect(payload.baseContent == "prev")
        #expect(payload.headContent == "new")
        #expect(await source.contentCalls.map(\.commit).sorted() == ["head", "old1"])
    }

    @Test func sinceLastReviewFallsBackWhenCompareFails() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")])
        await source.setLastReviewed(.success("old1"))
        await source.setCompare(.failure(GitHubError.http(status: 404)))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await session.setRange(.sinceLastReview)
        #expect(session.range == .all)
        #expect(session.rangeError?.hasPrefix("前回レビューしたコミットとの差分を取得できませんでした: ") == true)
        #expect(session.displayedFiles.map(\.path) == ["a.rb"])
    }

    @Test func reloadResetsRangeToAll() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")])
        await source.setLastReviewed(.success("old1"))
        await source.setCompare(.success([change("a.rb")]))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await session.setRange(.sinceLastReview)
        #expect(session.range == .sinceLastReview)
        await session.load()
        #expect(session.range == .all)
        #expect(session.rangeError == nil)
    }

    @Test func changedPathsIncludePreviousPath() async {
        let source = FakeDataSource()
        await source.setCompare(.success([change("new.rb", previousPath: "old.rb", status: .renamed), change("b.rb")]))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(await session.changedPaths(since: "x1") == ["new.rb", "old.rb", "b.rb"])
        _ = await session.changedPaths(since: "x1")
        #expect(await source.compareCalls.count == 1)
        #expect(await session.changedPaths(since: "head") == [])
        await source.setCompare(.failure(GitHubError.http(status: 404)))
        #expect(await session.changedPaths(since: "x2") == nil)
    }

    @Test func checkForUpdatesDetectsNewHead() async {
        let source = FakeDataSource()
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.hasNewCommits == false)
        await source.setDetail(detail(headSHA: "head2"))
        await session.checkForUpdates()
        #expect(session.remoteHeadSHA == "head2")
        #expect(session.hasNewCommits)
        #expect(session.detail?.headSHA == "head")
    }

    private func thread(_ id: String) -> ReviewThread {
        ReviewThread(id: id, path: "a.rb", line: 1, originalLine: 1, diffSide: .right, isResolved: false, isOutdated: false,
                     comments: [ReviewComment(id: "c-\(id)", authorLogin: nil, bodyHTML: "", createdAt: .now,
                                              url: URL(string: "https://github.com")!, isPending: false)])
    }

    @Test func olderRefreshThreadsLandingAfterNewerIsDiscarded() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], threads: [thread("t0")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.configure(files: [change("a.rb")], threads: [thread("old")])
        await source.setHoldFetches(true)
        let stale = Task { await session.refreshThreads() }
        while await source.threadsCalls < 2 { await Task.yield() }
        await source.setHoldFetches(false)
        await source.configure(files: [change("a.rb")], threads: [thread("new")])
        #expect(await session.refreshThreads() != nil)
        await source.releaseFetches()
        #expect(await stale.value == nil)
        #expect(session.threads.map(\.id) == ["new"])
    }

    @Test func olderUpdateCheckLandingAfterNewerRefreshIsDiscarded() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], threads: [thread("t0")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.configure(files: [change("a.rb")], threads: [thread("old")])
        await source.setHoldFetches(true)
        let stale = Task { await session.checkForUpdates() }
        while await source.detailCalls < 2 { await Task.yield() }
        await source.releaseFetches()
        while await source.threadsCalls < 2 { await Task.yield() }
        await source.setHoldFetches(false)
        await source.configure(files: [change("a.rb")], threads: [thread("new")])
        #expect(await session.refreshThreads() != nil)
        await source.releaseFetches()
        #expect(await stale.value == nil)
        #expect(session.threads.map(\.id) == ["new"])
    }

    @Test func updateCheckInFlightDuringReloadDoesNotOverwriteIt() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")], threads: [thread("t0")])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.setDetail(detail(headSHA: "staleHead"))
        await source.setHoldFetches(true)
        let stale = Task { await session.checkForUpdates() }
        while await source.detailCalls < 2 { await Task.yield() }
        await source.setHoldFetches(false)
        await source.setDetail(detail(headSHA: "head2"))
        await source.configure(files: [change("a.rb")], threads: [thread("reloaded")])
        await session.load()
        // 古い確認がこのあと取りに行くスレッドも、読み込みより前に始まった取得なので捨てる
        await source.configure(files: [change("a.rb")], threads: [thread("stale")])
        await source.releaseFetches()
        #expect(await stale.value == nil)
        #expect(session.remoteHeadSHA == "head2")
        #expect(session.threads.map(\.id) == ["reloaded"])
    }

    @Test func loadsViewedStates() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb")])
        await source.setViewedStates(.success(ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .viewed, "b.rb": .dismissed])))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.viewedStates == ["a.rb": .viewed, "b.rb": .dismissed])
        #expect(session.canMarkViewed)
    }

    @Test func viewedStatesFailureDoesNotFailLoadAndDisablesMarking() async throws {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")])
        await source.setViewedStates(.failure(GitHubError.http(status: 502)))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(session.state == .loaded)
        #expect(session.viewedStates.isEmpty)
        #expect(session.canMarkViewed == false)
        try await session.setViewed("a.rb", true)
        #expect(await source.setViewedCalls.isEmpty)
    }

    @Test func setViewedUpdatesStateAndSendsToGitHub() async throws {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb")])
        await source.setViewedStates(.success(ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .unviewed, "b.rb": .viewed])))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        try await session.setViewed("a.rb", true)
        try await session.setViewed("b.rb", false)
        #expect(session.viewedStates == ["a.rb": .viewed, "b.rb": .unviewed])
        let calls = await source.setViewedCalls
        #expect(calls.map(\.pullRequestID) == ["PR_1", "PR_1"])
        #expect(calls.map(\.path) == ["a.rb", "b.rb"])
        #expect(calls.map(\.viewed) == [true, false])
    }

    @Test func setViewedFailureRevertsAndThrows() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")])
        await source.setViewedStates(.success(ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .dismissed])))
        await source.failSetViewed(with: GitHubError.graphQL(messages: ["boom"]))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await #expect(throws: GitHubError.self) { try await session.setViewed("a.rb", true) }
        #expect(session.viewedStates == ["a.rb": .dismissed])
    }

    @Test func checkForUpdatesRefreshesViewedStates() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")])
        await source.setViewedStates(.success(ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .viewed])))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.setViewedStates(.success(ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .dismissed])))
        await session.checkForUpdates()
        #expect(session.viewedStates == ["a.rb": .dismissed])
    }

    @Test func viewedStatesFetchedBeforeToggleDoNotOverwriteIt() async throws {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb")])
        await source.setViewedStates(.success(ViewedStates(pullRequestID: "PR_1", states: ["a.rb": .unviewed])))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.setHoldViewed(true)
        let check = Task { await session.checkForUpdates() }
        while await source.viewedCalls < 2 { await Task.yield() }
        try await session.setViewed("a.rb", true)
        await source.releaseViewed()
        _ = await check.value
        #expect(session.viewedStates == ["a.rb": .viewed])
    }

    private func waitForCompareCall(_ source: FakeDataSource, count: Int) async {
        while await source.compareCalls.count < count { await Task.yield() }
    }

    @Test func staleRangeSwitchIsDiscardedWhenRangeChangesAgain() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb")])
        await source.setLastReviewed(.success("old1"))
        await source.setCompare(.success([change("a.rb")]))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.setHoldCompare(true)
        let stale = Task { await session.setRange(.sinceLastReview) }
        await waitForCompareCall(source, count: 1)
        await session.setRange(.all)
        await source.releaseCompare()
        await stale.value
        #expect(session.range == .all)
        #expect(session.displayedFiles.map(\.path) == ["a.rb", "b.rb"])
        #expect(session.tree.count == 2)
    }

    @Test func staleRangeSwitchIsDiscardedWhenWindowReloads() async {
        let source = FakeDataSource()
        await source.configure(files: [change("a.rb"), change("b.rb")])
        await source.setLastReviewed(.success("old1"))
        await source.setCompare(.failure(GitHubError.http(status: 404)))
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        await source.setHoldCompare(true)
        let stale = Task { await session.setRange(.sinceLastReview) }
        await waitForCompareCall(source, count: 1)
        await session.load()
        await source.releaseCompare()
        await stale.value
        #expect(session.range == .all)
        #expect(session.rangeError == nil)
        #expect(session.displayedFiles.map(\.path) == ["a.rb", "b.rb"])
    }
}
