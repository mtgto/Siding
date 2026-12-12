import Foundation
import Synchronization
import Testing
@testable import Siding

/// 呼ばれた引数を記録する PendingReviewAPI
final class FakePendingReviewAPI: PendingReviewAPI {
    enum Call: Equatable {
        case state
        case create(pullRequestID: String, commitOID: String)
        case addThread(reviewID: String, comment: NewReviewComment)
        case delete(id: String)
        case update(id: String, body: String)
        case submit(PendingReviewState, event: ReviewEvent, body: String)
        case reply(reviewID: String, threadID: String, body: String)
        case resolve(threadID: String, resolved: Bool)
    }

    /// pendingReviewState が返す状態 (setState でブラウザでの送信などを真似る)
    var state: PendingReviewState { currentState.withLock { $0 } }
    let addThreadError: GitHubError?
    /// true なら submit は release() まで戻らない
    let holdSubmit: Bool
    /// true なら setResolved は releaseResolve() まで戻らない
    let holdResolve: Bool
    private let currentState: Mutex<PendingReviewState>
    private let received = Mutex<[Call]>([])
    private let submitContinuation = Mutex<CheckedContinuation<Void, Never>?>(nil)
    private let resolveContinuation = Mutex<CheckedContinuation<Void, Never>?>(nil)

    init(state: PendingReviewState, addThreadError: GitHubError? = nil, holdSubmit: Bool = false, holdResolve: Bool = false) {
        currentState = Mutex(state)
        self.addThreadError = addThreadError
        self.holdSubmit = holdSubmit
        self.holdResolve = holdResolve
    }

    func releaseResolve() {
        resolveContinuation.withLock { $0.take() }?.resume()
    }

    func setState(_ state: PendingReviewState) {
        currentState.withLock { $0 = state }
    }

    func releaseSubmit() {
        submitContinuation.withLock { $0.take() }?.resume()
    }

    var calls: [Call] { received.withLock { $0 } }

    func pendingReviewState(_ ref: PRRef) async throws -> PendingReviewState {
        received.withLock { $0.append(.state) }
        return currentState.withLock { $0 }
    }

    func createPendingReview(pullRequestID: String, commitOID: String) async throws -> PendingReview {
        received.withLock { $0.append(.create(pullRequestID: pullRequestID, commitOID: commitOID)) }
        return PendingReview(id: "R-new", commitOID: commitOID, commentCount: 0)
    }

    func addThread(reviewID: String, comment: NewReviewComment) async throws -> String {
        received.withLock { $0.append(.addThread(reviewID: reviewID, comment: comment)) }
        if let addThreadError { throw addThreadError }
        return "C-\(comment.path)"
    }

    func deleteComment(id: String) async throws {
        received.withLock { $0.append(.delete(id: id)) }
    }

    func updateComment(id: String, body: String) async throws {
        received.withLock { $0.append(.update(id: id, body: body)) }
    }

    func addReply(reviewID: String, threadID: String, body: String) async throws -> String {
        received.withLock { $0.append(.reply(reviewID: reviewID, threadID: threadID, body: body)) }
        return "C-reply"
    }

    func setResolved(threadID: String, resolved: Bool) async throws {
        guard holdResolve else {
            received.withLock { $0.append(.resolve(threadID: threadID, resolved: resolved)) }
            return
        }
        await withCheckedContinuation { continuation in
            resolveContinuation.withLock { $0 = continuation }
            received.withLock { $0.append(.resolve(threadID: threadID, resolved: resolved)) }
        }
    }

    func submit(_ state: PendingReviewState, event: ReviewEvent, body: String) async throws {
        guard holdSubmit else {
            received.withLock { $0.append(.submit(state, event: event, body: body)) }
            return
        }
        await withCheckedContinuation { continuation in
            submitContinuation.withLock { $0 = continuation }
            received.withLock { $0.append(.submit(state, event: event, body: body)) }
        }
    }
}

nonisolated struct EmptyFindingsSource: FindingsSource {
    func read() async throws -> Data? { nil }
}

struct FindingListTests {
    private let ref = PRRef(owner: "octo", name: "app", number: 12)
    private let location = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let head = "head0000"
    private let dir = URL.temporaryDirectory.appending(path: "siding-test-\(UUID().uuidString)")

    private var recordURL: URL { dir.appending(path: "record.json") }
    private var log: ReviewLog { ReviewLog(url: dir.appending(path: "review-log.jsonl")) }

    private func list(
        api: FakePendingReviewAPI? = nil, now: @escaping () -> Date = { Date(timeIntervalSince1970: 0) }, footer: String = ""
    ) -> FindingList {
        FindingList(
            ref: ref, location: location, source: EmptyFindingsSource(), makeAPI: { api },
            recordURL: recordURL, log: log, now: now, footer: { footer })
    }

    private func entry(
        _ id: String, severity: String = "must", path: String = "a.swift", line: Int? = 10,
        commit: String? = nil, body: String = "本文", suggestion: String? = nil, fixStatus: String? = nil
    ) -> [String: Any] {
        var dict: [String: Any] = ["id": id, "severity": severity, "path": path, "title": "T-\(id)", "body": body]
        if let line { dict["line"] = line }
        if let commit { dict["commit"] = commit }
        if let suggestion { dict["suggestion"] = suggestion }
        if let fixStatus { dict["fix_status"] = fixStatus }
        return dict
    }

    private func file(_ entries: [[String: Any]], summary: [String: Any]? = nil) -> Data {
        var root: [String: Any] = ["findings": entries]
        if let summary { root["summary"] = summary }
        return try! JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    @Test func keepsLastSummaryWhenFileDropsIt() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        let summary: [String: Any] = ["verdict": "merge", "reason": "R", "commit": head]
        list.ingest(file([entry("f1")], summary: summary))
        #expect(list.summary?.verdict == .merge)
        // Claude が summary を書き忘れて指摘だけ書き直しても、前の総評を出し続ける
        list.ingest(file([entry("f1", body: "更新")]))
        #expect(list.summary?.reason == "R")
        // 記録に残るので、開き直しても出る
        #expect(self.list().summary?.reason == "R")
    }

    @Test func summarySurvivesMissingFile() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1")], summary: ["verdict": "merge", "reason": "R", "commit": head]))
        list.ingest(nil)
        #expect(list.findings.isEmpty)
        #expect(list.summary?.reason == "R")
    }

    @Test func summarySurvivesInvalidJSON() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1")], summary: ["verdict": "merge", "reason": "R", "commit": head]))
        let broken = Data("{\"findings\": [".utf8)
        list.ingest(broken)
        #expect(list.summary?.reason == "R")
        list.ingest(broken)
        #expect(list.summary?.reason == "R")
    }

    @Test func newValidSummaryReplacesOldAndIsSaved() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1")], summary: ["verdict": "merge", "reason": "R", "commit": head]))
        list.ingest(file([entry("f1")], summary: ["verdict": "fix_first", "reason": "R2", "commit": head]))
        #expect(list.summary?.verdict == .fixFirst)
        #expect(list.summary?.reason == "R2")
        #expect(self.list().summary?.reason == "R2")
    }

    @Test func brokenSummaryKeepsPreviousAndReportsProblem() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1")], summary: ["verdict": "merge", "reason": "R", "commit": head]))
        list.ingest(file([entry("f1"), entry("f2")], summary: ["verdict": "approve", "reason": "R2", "commit": head]))
        #expect(list.summary?.reason == "R")
        #expect(list.undecided.count == 2)
        guard case .invalidEntries(let problems) = list.problem else { Issue.record("問題が出ていない"); return }
        #expect(problems.contains { $0.hasPrefix("総評: ") })
    }

    @Test func summaryIsStaleOnlyForAnotherCommit() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        #expect(!list.isSummaryStale(headSHA: head))
        list.ingest(file([], summary: ["verdict": "merge", "reason": "R", "commit": String(head.prefix(7))]))
        #expect(!list.isSummaryStale(headSHA: head))
        list.ingest(file([], summary: ["verdict": "merge", "reason": "R", "commit": "0000000"]))
        #expect(list.isSummaryStale(headSHA: head))
    }

    private func logTypes() -> [String] {
        guard let text = try? String(contentsOf: log.url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["type"] as? String
        }
    }

    private func logRows(_ type: String) -> [[String: Any]] {
        guard let text = try? String(contentsOf: log.url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }.filter { $0["type"] as? String == type }
    }

    private func withReview() -> FakePendingReviewAPI {
        FakePendingReviewAPI(state: PendingReviewState(
            pullRequestID: "PR1", review: PendingReview(id: "R1", commitOID: "other", commentCount: 2)))
    }

    private func thread(commentID: String, isPending: Bool) -> ReviewThread {
        ReviewThread(
            id: "T-\(commentID)", path: "a.swift", line: 1, originalLine: 1, diffSide: .right, isResolved: false,
            isOutdated: false, comments: [ReviewComment(
                id: commentID, authorLogin: "me", bodyHTML: "", createdAt: Date(timeIntervalSince1970: 0),
                url: URL(string: "https://example.com")!, isPending: isPending)])
    }

    private func comment(
        _ id: String, mine: Bool = false, pending: Bool = false, at seconds: Double = 0, commit: String? = nil
    ) -> ReviewComment {
        ReviewComment(
            id: id, authorLogin: mine ? "me" : "other", bodyHTML: "", createdAt: Date(timeIntervalSince1970: seconds),
            url: URL(string: "https://example.com")!, isPending: pending, body: "", isMine: mine, originalCommit: commit)
    }

    private func fullThread(
        _ id: String, path: String = "a.swift", resolved: Bool = false, comments: [ReviewComment]
    ) -> ReviewThread {
        ReviewThread(
            id: id, path: path, line: 1, originalLine: 1, diffSide: .right, isResolved: resolved, isOutdated: false,
            comments: comments)
    }

    /// 指摘を積んで送信済みにする。コメント ID は "C-<path>"
    private func submitted(_ list: FindingList, ids: [String: String]) async throws {
        list.ingest(file(ids.sorted { $0.key < $1.key }.map { entry($0.key, path: $0.value) }))
        for id in ids.keys.sorted() { try await list.queue(id, body: "b", headSHA: head) }
        try await list.submit(event: .comment, body: "")
    }

    // MARK: - Reading

    @Test func ingestShowsUndecidedSortedBySeverity() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([
            entry("f1", severity: "nits"),
            entry("f2", severity: "must", path: "b.swift"),
            entry("f3", severity: "ask"),
            entry("f4", severity: "must", path: "a.swift", line: 20),
            entry("f5", severity: "must", path: "a.swift", line: 5),
            ["id": "bad"],
        ]))
        #expect(list.undecided.map(\.id) == ["f5", "f4", "f2", "f3", "f1"])
        guard case .invalidEntries(let problems) = list.problem else {
            Issue.record("expected invalidEntries, got \(String(describing: list.problem))")
            return
        }
        #expect(problems.count == 1)
    }

    @Test func transientBrokenFileIsNotReported() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1")]))
        let broken = Data("{\"findings\": [".utf8)
        list.ingest(broken)
        #expect(list.problem == nil)
        #expect(list.findings.map(\.id) == ["f1"])
        list.ingest(broken)
        guard case .unreadable = list.problem else {
            Issue.record("expected unreadable, got \(String(describing: list.problem))")
            return
        }
        #expect(list.findings.map(\.id) == ["f1"])
        list.ingest(file([entry("f2")]))
        #expect(list.problem == nil)
        #expect(list.findings.map(\.id) == ["f2"])
    }

    @Test func missingFileClearsFindings() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1")]))
        list.ingest(nil)
        #expect(list.findings.isEmpty)
        #expect(list.problem == nil)
    }

    @Test func unreachableKeepsLastFindings() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        let data = file([entry("f1")])
        list.ingest(data)
        list.readFailed(GitHubError.invalidResponse)
        guard case .unreachable = list.problem else {
            Issue.record("expected unreachable, got \(String(describing: list.problem))")
            return
        }
        #expect(list.findings.map(\.id) == ["f1"])
        // 同じ内容がまた読めたら解消する
        list.ingest(data)
        #expect(list.problem == nil)
    }

    @Test func newFindingIsLoggedOnceAcrossReopen() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = file([entry("f1"), entry("f2")])
        list().ingest(data)
        let reopened = list()
        reopened.ingest(data)
        reopened.ingest(data)
        #expect(logTypes().filter { $0 == "finding_added" }.count == 2)
        #expect(logRows("finding_added").compactMap { ($0["finding"] as? [String: Any])?["id"] as? String } == ["f1", "f2"])
        #expect(!logTypes().contains("finding_removed"))
        #expect(reopened.record.seenIDs == ["f1", "f2"])
    }

    @Test func updatedSuggestionIsLogged() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f1"), entry("f2")]))
        list.ingest(file([entry("f1", suggestion: "fixed()")]))
        #expect(logTypes() == ["finding_added", "finding_added", "finding_updated", "finding_removed"])
        let updated = try! #require(logRows("finding_updated").first)
        #expect((updated["after"] as? [String: Any])?["suggestion"] as? String == "fixed()")
        #expect(logRows("finding_removed").first?["id"] as? String == "f2")
    }

    // MARK: - Fix progress

    @Test func fixProgressFollowsRequestAndFile() {
        defer { try? FileManager.default.removeItem(at: dir) }
        var clock = Date(timeIntervalSince1970: 100)
        let list = list(now: { clock })
        list.ingest(file([entry("f1"), entry("f2")]))
        #expect(list.fixProgress(of: "f1") == .none)

        // 依頼した直後は、Claude が書く前でも依頼済み
        list.requestFix("f1")
        #expect(list.fixProgress(of: "f1") == .requested(since: Date(timeIntervalSince1970: 100)))
        #expect(list.fixProgress(of: "f2") == .none)

        // Claude が trying を書いたら、気づいた時刻から試し中
        clock = Date(timeIntervalSince1970: 130)
        list.ingest(file([entry("f1", fixStatus: "trying"), entry("f2")]))
        #expect(list.fixProgress(of: "f1") == .trying(since: Date(timeIntervalSince1970: 130)))
        clock = Date(timeIntervalSince1970: 160)
        list.ingest(file([entry("f1", body: "本文 2", fixStatus: "trying"), entry("f2")]))
        #expect(list.fixProgress(of: "f1") == .trying(since: Date(timeIntervalSince1970: 130)))

        list.ingest(file([entry("f1", suggestion: "fixed()", fixStatus: "verified"), entry("f2")]))
        #expect(list.fixProgress(of: "f1") == .verified)
        list.ingest(file([entry("f1", fixStatus: "failed"), entry("f2")]))
        #expect(list.fixProgress(of: "f1") == .failed)
    }

    @Test func retryAfterVerifiedShowsRequestedUntilFileChanges() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        let verified = file([entry("f1", suggestion: "fixed()", fixStatus: "verified")])
        list.ingest(verified)
        list.requestFix("f1")
        // 指摘ファイルが変わるまでは、前回の verified ではなく依頼済みを出す
        list.ingest(verified)
        #expect(list.fixProgress(of: "f1") == .requested(since: Date(timeIntervalSince1970: 0)))
        list.ingest(file([entry("f1", suggestion: "fixed2()", fixStatus: "verified")]))
        #expect(list.fixProgress(of: "f1") == .verified)
    }

    // MARK: - Queue

    @Test func queuePostsToExistingPendingReview() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1", line: 12, commit: head, suggestion: "x()")]))
        let finding = try #require(list.findings.first)
        let body = FindingComment.body(for: finding)
        try await list.queue("f1", body: body, headSHA: head)
        #expect(api.calls == [
            .state,
            .addThread(reviewID: "R1", comment: NewReviewComment(path: "a.swift", body: body, line: 12, startLine: nil, side: .right)),
        ])
        #expect(list.undecided.isEmpty)
        let decision = try #require(list.queued.first)
        #expect(decision.state == .queued)
        #expect(decision.commentID == "C-a.swift")
        #expect(decision.reviewID == "R1")
        #expect(decision.postedBody == body)
        #expect(FindingRecordStore.load(from: recordURL).decisions["f1"]?.state == .queued)
        #expect(logTypes().contains("finding_decided"))
        #expect(!logTypes().contains("finding_edited"))
        #expect(list.busyIDs.isEmpty)
    }

    @Test func queueCreatesPendingReviewOnHead() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = FakePendingReviewAPI(state: PendingReviewState(pullRequestID: "PR1", review: nil))
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "b", headSHA: head)
        #expect(api.calls.prefix(2) == [.state, .create(pullRequestID: "PR1", commitOID: head)])
        guard case .addThread(let reviewID, _) = api.calls.last else {
            Issue.record("expected addThread")
            return
        }
        #expect(reviewID == "R-new")
        #expect(list.queued.first?.reviewID == "R-new")
    }

    @Test func queueFailureKeepsFindingUndecided() async {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = FakePendingReviewAPI(
            state: PendingReviewState(pullRequestID: "PR1", review: PendingReview(id: "R1", commitOID: head, commentCount: 0)),
            addThreadError: .graphQL(messages: ["nope"]))
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        await #expect(throws: GitHubError.self) { try await list.queue("f1", body: "b", headSHA: head) }
        #expect(list.undecided.map(\.id) == ["f1"])
        #expect(list.record.decisions.isEmpty)
        #expect(!logTypes().contains("finding_decided"))
        #expect(list.busyIDs.isEmpty)
    }

    @Test func staleFindingIsNotQueued() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1", commit: "old")]))
        let finding = try #require(list.findings.first)
        #expect(list.isStale(finding, headSHA: head))
        await #expect(throws: FindingListError.self) { try await list.queue("f1", body: "b", headSHA: head) }
        #expect(api.calls.isEmpty)
        #expect(list.undecided.map(\.id) == ["f1"])
    }

    @Test func queueOfVanishedFindingThrows() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1"), entry("f2", path: "b.swift")]))
        // シートを開いている間に指摘ファイルから消えた
        list.ingest(file([entry("f2", path: "b.swift")]))
        await #expect(throws: FindingListError.findingGone) { try await list.queue("f1", body: "b", headSHA: head) }
        // すでに決定済み
        list.dismiss("f2", reason: nil)
        await #expect(throws: FindingListError.findingGone) { try await list.queue("f2", body: "b", headSHA: head) }
        #expect(api.calls.isEmpty)
        #expect(list.record.decisions["f1"] == nil)
        #expect(list.record.decisions["f2"]?.state == .dismissed)
    }

    @Test func queueWithoutTokenThrows() async {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: nil)
        list.ingest(file([entry("f1")]))
        await #expect(throws: FindingListError.self) { try await list.queue("f1", body: "b", headSHA: head) }
        #expect(list.undecided.map(\.id) == ["f1"])
    }

    @Test func editedBodyIsLogged() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        list.ingest(file([entry("f1")]))
        let original = FindingComment.body(for: try #require(list.findings.first))
        try await list.queue("f1", body: "書き直した", headSHA: head)
        let edited = try #require(logRows("finding_edited").first)
        #expect(edited["id"] as? String == "f1")
        #expect(edited["before"] as? String == original)
        #expect(edited["after"] as? String == "書き直した")
    }

    @Test func queueAppendsFooterToPostedBody() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api, footer: "Claude に書いてもらいました\n")
        list.ingest(file([entry("f1")]))
        let original = FindingComment.body(for: try #require(list.findings.first))
        try await list.queue("f1", body: original, headSHA: head)
        let posted = original + "\n\nClaude に書いてもらいました"
        #expect(api.calls.last == .addThread(
            reviewID: "R1", comment: NewReviewComment(path: "a.swift", body: posted, line: 10, startLine: nil, side: .right)))
        #expect(list.queued.first?.postedBody == posted)
        #expect(FindingRecordStore.load(from: recordURL).decisions["f1"]?.postedBody == posted)
        // 利用者が本文を直していなければ、フッターが付いても編集とは記録しない
        #expect(!logTypes().contains("finding_edited"))
    }

    @Test func blankFooterLeavesBodyUnchanged() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api, footer: " \n ")
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "本文\n", headSHA: head)
        #expect(api.calls.last == .addThread(
            reviewID: "R1", comment: NewReviewComment(path: "a.swift", body: "本文\n", line: 10, startLine: nil, side: .right)))
        try await list.replyToThread("T-other", body: "返信", headSHA: head)
        #expect(api.calls.last == .reply(reviewID: "R1", threadID: "T-other", body: "返信"))
    }

    @Test func queuedFindingSurvivesRemovalFromFile() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "b", headSHA: head)
        list.ingest(file([]))
        #expect(list.findings.isEmpty)
        #expect(list.queued.map(\.finding.id) == ["f1"])
    }

    // MARK: - Undo / dismiss / submit / reconcile

    @Test func dismissAndUndoAreLocal() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        list.dismiss("f1", reason: "不要")
        #expect(list.dismissed.first?.dismissReason == "不要")
        #expect(list.undecided.isEmpty)
        try await list.undo("f1")
        #expect(list.undecided.map(\.id) == ["f1"])
        #expect(api.calls.isEmpty)
        #expect(logTypes().suffix(2) == ["finding_decided", "finding_undone"])
    }

    @Test func undoQueuedDeletesPendingComment() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "b", headSHA: head)
        try await list.undo("f1")
        #expect(api.calls.last == .delete(id: "C-a.swift"))
        #expect(list.queued.isEmpty)
        #expect(list.undecided.map(\.id) == ["f1"])
        #expect(FindingRecordStore.load(from: recordURL).decisions.isEmpty)
        #expect(logRows("finding_undone").first?["from"] as? String == "queued")
    }

    @Test func deletingQueuedCommentFromDiffViewUndoesDecision() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "b", headSHA: head)
        list.reconcile(threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true, pending: true)])],
                       fetchedAt: Date(timeIntervalSince1970: 0))
        try await list.deletePendingComment("C-a.swift")
        #expect(api.calls.last == .delete(id: "C-a.swift"))
        #expect(list.queued.isEmpty)
        #expect(list.undecided.map(\.id) == ["f1"])
    }

    @Test func deletingOrphanedFirstCommentFromDiffView() async throws {
        // やり直しで記録をなくした指摘のコメント (Siding はどの指摘のものか知らない)
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.reconcile(threads: [fullThread("T-old", comments: [comment("C-old", mine: true, pending: true)])],
                       fetchedAt: Date(timeIntervalSince1970: 0))
        try await list.deletePendingComment("C-old")
        #expect(api.calls.last == .delete(id: "C-old"))
    }

    @Test func undoAfterExternalSubmitDoesNotDelete() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1"), entry("f2", path: "b.swift")]))
        try await list.queue("f1", body: "b", headSHA: head)
        try await list.queue("f2", body: "b", headSHA: head)
        // ブラウザでレビューを送信した (pending review がない)
        api.setState(PendingReviewState(pullRequestID: "PR1", review: nil))
        await #expect(throws: FindingListError.alreadySubmitted) { try await list.undo("f1") }
        // ブラウザで送信したあと、別の pending review ができている
        api.setState(PendingReviewState(
            pullRequestID: "PR1", review: PendingReview(id: "R2", commitOID: head, commentCount: 0)))
        await #expect(throws: FindingListError.alreadySubmitted) { try await list.undo("f2") }
        #expect(!api.calls.contains { if case .delete = $0 { true } else { false } })
        #expect(list.record.decisions["f1"]?.state == .submitted)
        #expect(list.record.decisions["f2"]?.state == .submitted)
        #expect(FindingRecordStore.load(from: recordURL).decisions["f1"]?.state == .submitted)
        #expect(!logTypes().contains("finding_undone"))
        #expect(list.busyIDs.isEmpty)
    }

    @Test func submitPromotesOnlyDecisionsInSubmittedReview() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1"), entry("f2", path: "b.swift")]))
        try await list.queue("f1", body: "b1", headSHA: head)
        // R1 がブラウザで消され、別の pending review R2 ができた
        api.setState(PendingReviewState(
            pullRequestID: "PR1", review: PendingReview(id: "R2", commitOID: head, commentCount: 0)))
        try await list.queue("f2", body: "b2", headSHA: head)
        try await list.submit(event: .comment, body: "まとめ")
        #expect(list.record.decisions["f1"]?.state == .queued)
        #expect(list.record.decisions["f2"]?.state == .submitted)
        #expect(logRows("review_submitted").first?["queued_ids"] as? [String] == ["f2"])
        // pending review がないときの送信 (本文だけのレビューができる) では何も送信済みにしない
        api.setState(PendingReviewState(pullRequestID: "PR1", review: nil))
        try await list.submit(event: .comment, body: "")
        #expect(list.record.decisions["f1"]?.state == .queued)
        #expect(logRows("review_submitted").last?["queued_ids"] as? [String] == [])
    }

    @Test func submitMarksQueuedAsSubmitted() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1"), entry("f2", path: "b.swift"), entry("f3")]))
        try await list.queue("f1", body: "b1", headSHA: head)
        try await list.queue("f2", body: "b2", headSHA: head)
        list.dismiss("f3", reason: nil)
        try await list.submit(event: .comment, body: "まとめ")
        #expect(api.calls.last == .submit(api.state, event: .comment, body: "まとめ"))
        #expect(list.queued.isEmpty)
        #expect(list.submitted.map(\.state) == [.submitted, .submitted])
        #expect(list.dismissed.map(\.finding.id) == ["f3"])
        let row = try #require(logRows("review_submitted").first)
        #expect(row["queued_ids"] as? [String] == ["f1", "f2"])
        #expect(row["event"] as? String == "COMMENT")
        // 送信済みは取り消さない
        let callCount = api.calls.count
        try await list.undo("f1")
        #expect(api.calls.count == callCount)
        #expect(list.record.decisions["f1"]?.state == .submitted)
    }

    @Test func reviewDraftSurvivesReopenAndIsClearedBySubmit() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        list(api: api).saveReviewDraft(ReviewDraft(event: .requestChanges, body: "書きかけ"))
        // 開き直しても残る
        let reopened = list(api: api)
        #expect(reopened.record.reviewDraft == ReviewDraft(event: .requestChanges, body: "書きかけ"))
        try await reopened.submit(event: .requestChanges, body: "書きかけ")
        #expect(list(api: api).record.reviewDraft == nil)
    }

    @Test func blankReviewDraftIsDropped() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.saveReviewDraft(ReviewDraft(event: .comment, body: "書きかけ"))
        list.saveReviewDraft(ReviewDraft(event: .comment, body: " \n"))
        #expect(list.record.reviewDraft == nil)
    }

    @Test func reconcileMarksSubmittedAndDropsMissing() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1", path: "a.swift"), entry("f2", path: "b.swift"), entry("f3", path: "c.swift")]))
        for id in ["f1", "f2", "f3"] {
            try await list.queue(id, body: "b", headSHA: head)
        }
        let callCount = api.calls.count
        list.reconcile(
            threads: [thread(commentID: "C-a.swift", isPending: false), thread(commentID: "C-b.swift", isPending: true)],
            fetchedAt: Date(timeIntervalSince1970: 0))
        #expect(api.calls.count == callCount)
        #expect(list.record.decisions["f1"]?.state == .submitted)
        #expect(list.record.decisions["f2"]?.state == .queued)
        #expect(list.record.decisions["f3"] == nil)
        #expect(list.undecided.map(\.id) == ["f3"])
        let undone = try #require(logRows("finding_undone").first)
        #expect(undone["id"] as? String == "f3")
        #expect(undone["reason"] as? String == "missing-on-github")
        #expect(FindingRecordStore.load(from: recordURL) == list.record)
    }

    @Test func reconcileSkipsDecisionsNewerThanSnapshot() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "b", headSHA: head)
        // 積む前に取ったスナップショットには載っていない
        list.reconcile(threads: [], fetchedAt: Date(timeIntervalSince1970: -1))
        #expect(list.record.decisions["f1"]?.state == .queued)
        #expect(!logTypes().contains("finding_undone"))
    }

    @Test func secondSubmitWhileSubmittingIsNoOp() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = FakePendingReviewAPI(
            state: PendingReviewState(pullRequestID: "PR1", review: nil), holdSubmit: true)
        let list = list(api: api)
        let first = Task { try await list.submit(event: .approve, body: "") }
        while !api.calls.contains(where: { if case .submit = $0 { true } else { false } }) {
            await Task.yield()
        }
        #expect(list.isSubmitting)
        try await list.submit(event: .approve, body: "")
        api.releaseSubmit()
        try await first.value
        #expect(api.calls.filter { if case .submit = $0 { true } else { false } }.count == 1)
        #expect(api.calls.filter { $0 == .state }.count == 1)
        #expect(!list.isSubmitting)
    }

    // MARK: - Follow-up

    @Test func queuedAndSubmittedAreSeparate() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1"), entry("f2", path: "b.swift")]))
        try await list.queue("f1", body: "b", headSHA: head)
        try await list.submit(event: .comment, body: "")
        try await list.queue("f2", body: "b", headSHA: head)
        #expect(list.queued.map(\.finding.id) == ["f2"])
        #expect(list.submitted.map(\.finding.id) == ["f1"])
    }

    @Test func submittedAreSortedByFollowUp() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        try await submitted(list, ids: ["f1": "a.swift", "f2": "b.swift", "f3": "c.swift"])
        list.reconcile(threads: [
            fullThread("T1", path: "a.swift", resolved: true, comments: [comment("C-a.swift", mine: true)]),
            fullThread("T2", path: "b.swift", comments: [comment("C-b.swift", mine: true)]),
            fullThread("T3", path: "c.swift", comments: [comment("C-c.swift", mine: true), comment("R3", at: 5)]),
        ], fetchedAt: Date(timeIntervalSince1970: 0))
        #expect(list.submitted.map(\.finding.id) == ["f3", "f2", "f1"])
    }

    @Test func markSeenClearsNewReply() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true), comment("R1", at: 5)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        let decision = try #require(list.submitted.first)
        #expect(list.followUp(for: decision).state == .replied)
        list.markSeen("f1")
        #expect(list.record.decisions["f1"]?.threadSeenAt == Date(timeIntervalSince1970: 5))
        #expect(list.followUp(for: try #require(list.submitted.first)).state == .unaddressed)
        #expect(FindingRecordStore.load(from: recordURL) == list.record)
    }

    @Test func changedPathsAreLookedUpByOriginalCommit() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true, commit: "old1")])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        let decision = try #require(list.submitted.first)
        #expect(list.followUp(for: decision).state == .unaddressed)
        list.setChangedPaths(["a.swift"], since: "other")
        #expect(list.followUp(for: decision).state == .unaddressed)
        list.setChangedPaths(["a.swift"], since: "old1")
        #expect(list.followUp(for: decision).state == .codeChanged)
        list.setChangedPaths(nil, since: "old1")
        #expect(list.followUp(for: decision).state == .unaddressed)
    }

    @Test func latestFindingPrefersFile() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        try await submitted(list, ids: ["f1": "a.swift"])
        let decision = try #require(list.submitted.first)
        #expect(list.latestFinding(for: decision) == list.findings[0])
        list.ingest(file([entry("f1", path: "a.swift", body: "更新")]))
        #expect(list.latestFinding(for: decision).body == "更新")
        list.ingest(file([]))
        #expect(list.latestFinding(for: decision) == decision.finding)
    }

    @Test func replyUsesExistingPendingReview() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        api.setState(PendingReviewState(
            pullRequestID: "PR1", review: PendingReview(id: "R9", commitOID: "x", commentCount: 0)))
        try await list.reply("f1", body: "返信", headSHA: head)
        #expect(api.calls.last == .reply(reviewID: "R9", threadID: "T1", body: "返信"))
        #expect(!api.calls.contains { if case .create = $0 { true } else { false } })
        #expect(logRows("thread_replied").first?["body"] as? String == "返信")
        #expect(list.busyIDs.isEmpty)
    }

    @Test func replyDraftIsUnansweredUntilRepliedWithIt() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        let decision = try #require(list.submitted.first)
        #expect(!list.hasUnansweredReplyDraft(decision))

        var drafted = entry("f1", path: "a.swift")
        drafted["reply_draft"] = "下書き 1"
        list.ingest(file([drafted]))
        #expect(list.hasUnansweredReplyDraft(decision))

        // 下書きを初期値にした返信を積んだら、その下書きは返信済み (記録に残るので開き直しても同じ)
        try await list.reply("f1", body: "書き換えた返信", headSHA: head, draft: "下書き 1")
        #expect(!list.hasUnansweredReplyDraft(decision))
        #expect(list.unansweredReplyDraft(for: decision) == nil)
        #expect(list.replyDraftThreadIDs.isEmpty)
        #expect(FindingRecordStore.load(from: recordURL).decisions["f1"]?.answeredReplyDraft == "下書き 1")

        // 下書きから作った返信を消したら、下書きをまた出す (ほかの返信を消しても出さない)
        list.reconcile(
            threads: [fullThread("T1", comments: [
                comment("C-a.swift", mine: true), comment("C-reply", mine: true, pending: true),
                comment("C-plain", mine: true, pending: true),
            ])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        try await list.deletePendingReply("f1", commentID: "C-plain")
        #expect(list.unansweredReplyDraft(for: decision) == nil)
        try await list.deletePendingReply("f1", commentID: "C-reply")
        #expect(api.calls.last == .delete(id: "C-reply"))
        #expect(list.unansweredReplyDraft(for: decision) == "下書き 1")
        #expect(FindingRecordStore.load(from: recordURL).decisions["f1"]?.answeredReplyDraft == nil)

        // Claude が新しい下書きを書いたら、また未返信
        drafted["reply_draft"] = "下書き 2"
        list.ingest(file([drafted]))
        #expect(list.unansweredReplyDraft(for: decision) == "下書き 2")
        #expect(list.replyDraftThreadIDs == ["T1"])
    }

    @Test func replyWithoutDraftKeepsDraftUnanswered() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        api.setState(PendingReviewState(
            pullRequestID: "PR1", review: PendingReview(id: "R9", commitOID: "x", commentCount: 0)))
        let decision = try #require(list.submitted.first)
        try await list.reply("f1", body: "返信", headSHA: head)
        var drafted = entry("f1", path: "a.swift")
        drafted["reply_draft"] = "下書き"
        list.ingest(file([drafted]))
        #expect(list.hasUnansweredReplyDraft(decision))
    }

    @Test func replyCreatesPendingReviewWhenNone() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        api.setState(PendingReviewState(pullRequestID: "PR1", review: nil))
        try await list.reply("f1", body: "返信", headSHA: "newhead")
        #expect(api.calls.contains(.create(pullRequestID: "PR1", commitOID: "newhead")))
        #expect(api.calls.last == .reply(reviewID: "R-new", threadID: "T1", body: "返信"))
    }

    @Test func replyToMissingThreadThrows() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        let callCount = api.calls.count
        await #expect(throws: FindingListError.threadMissing) {
            try await list.reply("f1", body: "返信", headSHA: head)
        }
        await #expect(throws: FindingListError.threadMissing) {
            try await list.setResolved("f1", resolved: true)
        }
        #expect(api.calls.count == callCount)
        #expect(FindingListError.threadMissing.errorDescription == "GitHub にこの指摘のスレッドが見つかりません")
    }

    @Test func resolveCallsAPIAndLogs() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        try await list.setResolved("f1", resolved: true)
        #expect(api.calls.last == .resolve(threadID: "T1", resolved: true))
        let row = try #require(logRows("thread_resolved").first)
        #expect(row["id"] as? String == "f1")
        #expect(row["resolved"] as? Bool == true)
    }

    @Test func resolveThreadFromDiffLogsOnlyForSubmittedFindings() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [
                fullThread("T1", comments: [comment("C-a.swift", mine: true)]),
                fullThread("T-other", comments: [comment("C-other")]),
            ],
            fetchedAt: Date(timeIntervalSince1970: 0))

        // 送信済みの指摘のスレッドは、指摘リストのボタンと同じく行動ログに残す
        try await list.setThreadResolved("T1", resolved: true)
        #expect(api.calls.last == .resolve(threadID: "T1", resolved: true))
        #expect(logRows("thread_resolved").first?["id"] as? String == "f1")

        // Siding が送っていないスレッドも resolve できる (指摘ではないので行動ログには残さない)
        try await list.setThreadResolved("T-other", resolved: false)
        #expect(api.calls.last == .resolve(threadID: "T-other", resolved: false))
        #expect(logRows("thread_resolved").count == 1)
    }

    @Test func replyAndResolveThrowWhileFindingIsBusy() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = FakePendingReviewAPI(
            state: PendingReviewState(pullRequestID: "PR1", review: PendingReview(id: "R1", commitOID: "other", commentCount: 2)),
            holdResolve: true)
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        let resolving = Task { try await list.setResolved("f1", resolved: true) }
        while !api.calls.contains(.resolve(threadID: "T1", resolved: true)) { await Task.yield() }
        #expect(list.busyIDs == ["f1"])

        // 実行中の操作と重なったら、黙って捨てずに知らせる (差分ビューからは指摘リストと違ってボタンを隠せない)
        await #expect(throws: FindingListError.busy) {
            try await list.reply("f1", body: "返信", headSHA: head, draft: "下書き")
        }
        await #expect(throws: FindingListError.busy) {
            try await list.setThreadResolved("T1", resolved: false)
        }
        #expect(!api.calls.contains { if case .reply = $0 { true } else { false } })
        #expect(list.record.decisions["f1"]?.answeredReplyDraft == nil)

        api.releaseResolve()
        try await resolving.value
        #expect(list.busyIDs.isEmpty)
    }

    @Test func diffViewFindsSubmittedFindingThreadsAndDrafts() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list(api: withReview())
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [
                fullThread("T1", comments: [comment("C-a.swift", mine: true)]),
                fullThread("T-other", comments: [comment("C-other")]),
            ],
            fetchedAt: Date(timeIntervalSince1970: 0))
        #expect(list.submittedDecision(forThread: "T1")?.finding.id == "f1")
        #expect(list.submittedDecision(forThread: "T-other") == nil)
        #expect(list.replyDraftThreadIDs.isEmpty)

        var drafted = entry("f1", path: "a.swift")
        drafted["reply_draft"] = "下書き"
        list.ingest(file([drafted]))
        #expect(list.replyDraftThreadIDs == ["T1"])
    }

    @Test func repliesAppendFooterButLogTheTypedBody() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api, footer: "フッター")
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(
            threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
            fetchedAt: Date(timeIntervalSince1970: 0))
        try await list.reply("f1", body: "返信", headSHA: head)
        #expect(api.calls.last == .reply(reviewID: "R1", threadID: "T1", body: "返信\n\nフッター"))
        #expect(logRows("thread_replied").first?["body"] as? String == "返信")
        try await list.replyToThread("T-other", body: "別の返信", headSHA: head)
        #expect(api.calls.last == .reply(reviewID: "R1", threadID: "T-other", body: "別の返信\n\nフッター"))
    }

    @Test func editingQueuedCommentDoesNotAppendFooterAgain() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api, footer: "フッター")
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "前", headSHA: head)
        try await list.editQueued("f1", body: "後\n\nフッター")
        #expect(api.calls.last == .update(id: "C-a.swift", body: "後\n\nフッター"))
        #expect(list.record.decisions["f1"]?.postedBody == "後\n\nフッター")
    }

    @Test func replyToOtherThreadQueuesWithoutLogging() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        api.setState(PendingReviewState(pullRequestID: "PR1", review: nil))
        try await list.replyToThread("T-other", body: "返信", headSHA: "newhead")
        #expect(api.calls.contains(.create(pullRequestID: "PR1", commitOID: "newhead")))
        #expect(api.calls.last == .reply(reviewID: "R-new", threadID: "T-other", body: "返信"))
        #expect(logRows("thread_replied").isEmpty)
    }

    @Test func deletePendingReplyIgnoresOthersAndSubmittedComments() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.reconcile(threads: [fullThread("T1", comments: [
            comment("C-a.swift", mine: true), comment("R-other", pending: true),
            comment("R-sent", mine: true), comment("R-mine", mine: true, pending: true),
        ])], fetchedAt: Date(timeIntervalSince1970: 0))
        let callCount = api.calls.count
        try await list.deletePendingReply("f1", commentID: "R-other")
        try await list.deletePendingReply("f1", commentID: "R-sent")
        try await list.deletePendingReply("f1", commentID: "unknown")
        #expect(api.calls.count == callCount)
        try await list.deletePendingReply("f1", commentID: "R-mine")
        #expect(api.calls.last == .delete(id: "R-mine"))
    }

    @Test func editQueuedUpdatesCommentAndRecord() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "前", headSHA: head)
        try await list.editQueued("f1", body: "後")
        #expect(api.calls.last == .update(id: "C-a.swift", body: "後"))
        #expect(list.record.decisions["f1"]?.postedBody == "後")
        #expect(list.record.decisions["f1"]?.state == .queued)
        #expect(FindingRecordStore.load(from: recordURL).decisions["f1"]?.postedBody == "後")
        let row = try #require(logRows("finding_edited").last)
        #expect(row["before"] as? String == "前")
        #expect(row["after"] as? String == "後")
        #expect(list.busyIDs.isEmpty)
    }

    @Test func editQueuedAfterExternalSubmitDoesNotUpdate() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        list.ingest(file([entry("f1")]))
        try await list.queue("f1", body: "前", headSHA: head)
        // ブラウザでレビューを送信した (pending review がない)
        api.setState(PendingReviewState(pullRequestID: "PR1", review: nil))
        await #expect(throws: FindingListError.alreadySubmitted) { try await list.editQueued("f1", body: "後") }
        #expect(!api.calls.contains { if case .update = $0 { true } else { false } })
        #expect(list.record.decisions["f1"]?.state == .submitted)
        #expect(list.record.decisions["f1"]?.postedBody == "前")
    }

    @Test func editPendingCommentRoutesQueuedFindingsAndRejectsSentComments() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        list.ingest(file([entry("f2", path: "b.swift")]))
        try await list.queue("f2", body: "前", headSHA: head)
        list.reconcile(threads: [fullThread("T1", comments: [
            comment("C-a.swift", mine: true), comment("R-other", pending: true),
            comment("R-sent", mine: true), comment("R-mine", mine: true, pending: true),
        ]), fullThread("T2", path: "b.swift", comments: [comment("C-b.swift", mine: true, pending: true)])],
        fetchedAt: Date(timeIntervalSince1970: 0))

        await #expect(throws: FindingListError.commentNotPending) { try await list.editPendingComment("R-other", body: "x") }
        await #expect(throws: FindingListError.commentNotPending) { try await list.editPendingComment("R-sent", body: "x") }
        await #expect(throws: FindingListError.commentNotPending) { try await list.editPendingComment("unknown", body: "x") }
        #expect(!api.calls.contains { if case .update = $0 { true } else { false } })

        try await list.editPendingComment("R-mine", body: "返信")
        #expect(api.calls.last == .update(id: "R-mine", body: "返信"))
        // 積んだ指摘のコメントは、記録の本文も直す
        try await list.editPendingComment("C-b.swift", body: "後")
        #expect(api.calls.last == .update(id: "C-b.swift", body: "後"))
        #expect(list.record.decisions["f2"]?.postedBody == "後")
    }

    @Test func deletePendingCommentFromDiffViewRestoresDraftAndRejectsSentComments() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let api = withReview()
        let list = list(api: api)
        try await submitted(list, ids: ["f1": "a.swift"])
        var drafted = entry("f1", path: "a.swift")
        drafted["reply_draft"] = "下書き"
        list.ingest(file([drafted]))
        list.reconcile(threads: [fullThread("T1", comments: [comment("C-a.swift", mine: true)])],
                       fetchedAt: Date(timeIntervalSince1970: 0))
        try await list.reply("f1", body: "返信", headSHA: head, draft: "下書き")
        list.reconcile(threads: [
            fullThread("T1", comments: [comment("C-a.swift", mine: true), comment("C-reply", mine: true, pending: true)]),
            fullThread("T-other", comments: [comment("C-other"), comment("R-sent", mine: true),
                                             comment("R-mine", mine: true, pending: true)]),
        ], fetchedAt: Date(timeIntervalSince1970: 0))
        let decision = try #require(list.submitted.first)
        #expect(list.unansweredReplyDraft(for: decision) == nil)

        await #expect(throws: FindingListError.commentNotPending) { try await list.deletePendingComment("R-sent") }
        await #expect(throws: FindingListError.commentNotPending) { try await list.deletePendingComment("C-other") }
        #expect(!api.calls.contains { if case .delete = $0 { true } else { false } })

        // 指摘のスレッドの返信は指摘リストの「削除」と同じ (下書きがまた出る)
        try await list.deletePendingComment("C-reply")
        #expect(api.calls.last == .delete(id: "C-reply"))
        #expect(list.unansweredReplyDraft(for: decision) == "下書き")
        // 他の人のスレッドへの自分の返信
        try await list.deletePendingComment("R-mine")
        #expect(api.calls.last == .delete(id: "R-mine"))
    }

    @Test func shortSHAOfHeadIsNotStale() throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        let sha = "0123456789abcdef0123456789abcdef01234567"
        list.ingest(file([entry("f1", commit: "0123456"), entry("f2", commit: "fedcba9"), entry("f3", commit: "012345")]))
        let byID = Dictionary(uniqueKeysWithValues: list.findings.map { ($0.id, $0) })
        #expect(!list.isStale(try #require(byID["f1"]), headSHA: sha))
        #expect(list.isStale(try #require(byID["f2"]), headSHA: sha))
        // 7 文字より短いものは同じコミットとみなさない
        #expect(list.isStale(try #require(byID["f3"]), headSHA: sha))
    }

    @Test func undecidedTiesBreakByID() {
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = list()
        list.ingest(file([entry("f2"), entry("f3"), entry("f1")]))
        #expect(list.undecided.map(\.id) == ["f1", "f2", "f3"])
    }
}
