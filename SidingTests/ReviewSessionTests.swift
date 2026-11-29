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

    func detail(_ ref: PRRef) async throws -> PRDetail { try detailResult.get() }
    func mergeBase(_ ref: PRRef, base: String, head: String) async throws -> String { "mergeBase" }
    func files(_ ref: PRRef) async throws -> [FileChange] { files }
    func conversation(_ ref: PRRef) async throws -> [ConversationItem] { conversationItems }
    func reviewThreads(_ ref: PRRef) async throws -> [ReviewThread] { threads }
    func compareFiles(_ ref: PRRef, base: String, head: String) async throws -> [FileChange] { [] }
    func lastReviewedCommit(_ ref: PRRef) async throws -> String? { nil }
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
        FileChange(path: path, previousPath: previousPath, status: status, additions: 1, deletions: 1, hasPatch: true)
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
        #expect(await session.content(for: "big.json") == .unavailable("ファイルが大きすぎます"))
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
        let huge = FileChange(path: "generated.json", previousPath: nil, status: .modified, additions: 40_000, deletions: 30_000, hasPatch: false)
        await source.configure(files: [huge])
        let session = ReviewSession(ref: ref, dataSource: source)
        await session.load()
        #expect(await session.content(for: "generated.json") == .unavailable("ファイルが大きすぎます"))
        #expect(await source.contentCalls.isEmpty)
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
}
