import Foundation
import Observation
import os

nonisolated enum FindingListError: LocalizedError, Equatable {
    case staleCommit
    case noToken
    case alreadySubmitted
    case findingGone
    case threadMissing
    case busy
    case commentNotPending

    var errorDescription: String? {
        switch self {
        case .staleCommit: "古いコミットへの指摘です。Claude に再確認させてください"
        case .noToken: "GitHub のトークンが未設定です"
        case .alreadySubmitted: "この指摘はすでに送信されています。取り消しや編集はブラウザで操作してください"
        case .findingGone: "この指摘は指摘ファイルから消えたか、すでに決定済みです"
        case .threadMissing: "GitHub にこの指摘のスレッドが見つかりません"
        case .busy: "この指摘への操作を実行中です。終わってからもう一度試してください"
        case .commentNotPending: "このコメントは送信済みか、見つかりません。編集はブラウザで操作してください"
        }
    }
}

/// 「PR + 置き場所」1 つ分の指摘一覧。指摘ファイルを読み、利用者の決定を保存し、pending review に積む
@Observable
final class FindingList {
    enum Problem: Equatable {
        /// ファイルが JSON として読めない (2 回続けて同じ内容のときだけ出す)
        case unreadable(String)
        /// 除いた指摘の理由
        case invalidEntries([String])
        /// ファイルを読みに行けない (Pod が止まっているなど)
        case unreachable(String)
    }

    /// 修正案を試させた指摘の進み具合
    enum FixProgress: Equatable {
        case none
        /// Siding から依頼したが、Claude がまだ指摘ファイルを更新していない
        case requested(since: Date)
        /// Claude が試している (`since` は Siding が気づいた時刻)
        case trying(since: Date)
        case verified
        case failed
    }

    let ref: PRRef
    let location: UUID
    /// 最後に読めた指摘
    private(set) var findings: [Finding] = []
    private(set) var record: FindingRecord
    /// 表示する総評 (最後に読めたもの。指摘ファイルが消しても、崩れていても残す)
    private(set) var summary: ReviewSummary?
    private(set) var problem: Problem?
    /// GitHub に書き込み中の指摘 ID
    private(set) var busyIDs: Set<String> = []
    /// レビューを送信中 (2 回目の送信で別のレビューを作らないように)
    private(set) var isSubmitting = false
    /// 最後の reconcile で受け取ったスレッド (送信済みの指摘の追従と、返信・resolve の宛先)
    private(set) var threads: [ReviewThread] = []

    private let source: any FindingsSource
    /// 呼ぶたびにトークンを読み直す (`ReviewSession` と同じ)。nil ならトークンが未設定
    private let makeAPI: () -> (any PendingReviewAPI)?
    private let recordURL: URL
    private let log: ReviewLog
    private let now: () -> Date
    /// 送るたびに読み直す (設定を変えたらすぐ効くように)
    private let footer: () -> String

    /// 前回 ingest した内容 (外側の nil はまだ一度も ingest していない)
    private var lastData: Data??
    /// 前回の内容から決まる problem (unreachable が解消したときに戻す)
    private var contentProblem: Problem?
    /// 前回の内容が壊れた JSON だったときの理由 (同じ内容がもう一度来たら unreadable にする)
    private var pendingBrokenReason: String?
    /// このウィンドウで一度でも指摘を読めたか (前回との比較はウィンドウの中だけ)
    private var hasReadFindings = false
    /// 修正案を依頼した時刻と、そのときの指摘。指摘ファイルでその指摘が変わるまで「依頼済み」とする
    private var fixRequests: [String: (at: Date, snapshot: Finding?)] = [:]
    /// fix_status が trying になったのに気づいた時刻
    private var tryingSince: [String: Date] = [:]
    /// 最初のコメントのコミット -> そこから head までに変わったファイル (nil は取れなかった)
    private var changedPathsByCommit: [String: Set<String>?] = [:]

    init(
        ref: PRRef, location: UUID, source: any FindingsSource, makeAPI: @escaping () -> (any PendingReviewAPI)?,
        recordURL: URL, log: ReviewLog, now: @escaping () -> Date = Date.init,
        footer: @escaping () -> String
    ) {
        self.ref = ref
        self.location = location
        self.source = source
        self.makeAPI = makeAPI
        self.recordURL = recordURL
        self.log = log
        self.now = now
        self.footer = footer
        let record = FindingRecordStore.load(from: recordURL)
        self.record = record
        summary = record.summary
    }

    // MARK: - Display

    /// 決定のない指摘 (severity → path → line の順)
    var undecided: [Finding] {
        findings.filter { record.decisions[$0.id] == nil }.sorted { a, b in
            if a.severity != b.severity { return a.severity < b.severity }
            if a.path != b.path { return a.path < b.path }
            if a.line != b.line { return (a.line ?? 0) < (b.line ?? 0) }
            return a.id < b.id
        }
    }

    /// pending review に積んだもの
    var queued: [FindingDecision] {
        decisions { $0 == .queued }
    }

    /// 送信済みのもの。返信あり、コード変更あり、未対応、スレッドなし、解決済みの順
    var submitted: [FindingDecision] {
        decisions { $0 == .submitted }.sorted {
            let (a, b) = (followUp(for: $0).state, followUp(for: $1).state)
            return a != b ? a < b : ($0.decidedAt, $0.finding.id) < ($1.decidedAt, $1.finding.id)
        }
    }

    var dismissed: [FindingDecision] {
        decisions { $0 == .dismissed }
    }

    private func decisions(where matches: (FindingDecision.State) -> Bool) -> [FindingDecision] {
        record.decisions.values.filter { matches($0.state) }.sorted {
            ($0.decidedAt, $0.finding.id) < ($1.decidedAt, $1.finding.id)
        }
    }

    func setChangedPaths(_ paths: Set<String>?, since commit: String) {
        // 添字で nil を代入するとキーごと消えるので、「取れなかった」も updateValue で残す
        changedPathsByCommit.updateValue(paths, forKey: commit)
    }

    func followUp(for decision: FindingDecision) -> FollowUp {
        let thread = FollowUp.thread(for: decision, in: threads)
        let changed = thread?.comments.first?.originalCommit.flatMap { changedPathsByCommit[$0] } ?? nil
        return FollowUp.evaluate(thread: thread, seenAt: decision.threadSeenAt, changedPaths: changed)
    }

    /// 指摘ファイルに同じ id があればそれ (Claude の判定や返信の下書きが入る)
    func latestFinding(for decision: FindingDecision) -> Finding {
        findings.first { $0.id == decision.finding.id } ?? decision.finding
    }

    func isStale(_ finding: Finding, headSHA: String) -> Bool {
        guard let commit = finding.commit else { return false }
        return !Self.isSameCommit(commit, headSHA)
    }

    /// 総評が見たコミットが head ではない (総評がなければ false)
    func isSummaryStale(headSHA: String) -> Bool {
        guard let summary else { return false }
        return !Self.isSameCommit(summary.commit, headSHA)
    }

    private static func isSameCommit(_ commit: String, _ headSHA: String) -> Bool {
        // Claude が同じコミットの短い SHA を書くことがある
        if commit.count >= 7 && headSHA.hasPrefix(commit) { return true }
        return commit == headSHA
    }

    // MARK: - Reading

    func ingest(_ data: Data?) {
        if let lastData, lastData == data {
            if let reason = pendingBrokenReason {
                contentProblem = .unreadable(reason)
                pendingBrokenReason = nil
            }
            problem = contentProblem
            return
        }
        lastData = .some(data)
        pendingBrokenReason = nil

        let result: FindingsParseResult
        if let data {
            do throws(FindingsFileError) {
                result = try FindingsFile.parse(data)
            } catch {
                // 書き込み途中を読んだだけかもしれないので、次も同じ内容なら知らせる
                switch error {
                case .invalidJSON(let reason): pendingBrokenReason = reason
                }
                problem = contentProblem
                return
            }
        } else {
            result = FindingsParseResult(findings: [], problems: [], summary: nil)
        }

        logChanges(from: findings, to: result.findings)
        findings = result.findings
        if let newSummary = result.summary, newSummary != summary {
            summary = newSummary
            record.summary = newSummary
            saveRecord()
        }
        updateFixProgress()
        hasReadFindings = true
        contentProblem = result.problems.isEmpty ? nil : .invalidEntries(result.problems)
        problem = contentProblem
    }

    // MARK: - Fix progress

    /// 「Claude に修正案を試させる」を送ったときに呼ぶ
    func requestFix(_ id: String) {
        fixRequests[id] = (now(), findings.first { $0.id == id })
    }

    func fixProgress(of id: String) -> FixProgress {
        if let request = fixRequests[id] { return .requested(since: request.at) }
        switch findings.first(where: { $0.id == id })?.fixStatus {
        case .trying: return .trying(since: tryingSince[id] ?? now())
        case .verified: return .verified
        case .failed: return .failed
        case nil: return .none
        }
    }

    private func updateFixProgress() {
        var trying: [String: Date] = [:]
        for finding in findings {
            if let request = fixRequests[finding.id], request.snapshot != finding {
                fixRequests[finding.id] = nil
            }
            if finding.fixStatus == .trying {
                trying[finding.id] = tryingSince[finding.id] ?? now()
            }
        }
        tryingSince = trying
    }

    private func logChanges(from previous: [Finding], to current: [Finding]) {
        var seenChanged = false
        for finding in current where !record.seenIDs.contains(finding.id) {
            record.seenIDs.insert(finding.id)
            seenChanged = true
            append(.findingAdded(finding))
        }
        if seenChanged { saveRecord() }

        guard hasReadFindings else { return }
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentIDs = Set(current.map(\.id))
        for finding in current {
            if let old = before[finding.id], old != finding {
                append(.findingUpdated(before: old, after: finding))
            }
        }
        for old in previous where !currentIDs.contains(old.id) {
            append(.findingRemoved(id: old.id))
        }
    }

    func readFailed(_ error: any Error) {
        problem = .unreachable(error.localizedDescription)
    }

    func poll(interval: Duration) async {
        while !Task.isCancelled {
            do {
                ingest(try await source.read())
            } catch is CancellationError {
                return
            } catch {
                readFailed(error)
            }
            do {
                try await Task.sleep(for: interval)
            } catch {
                return
            }
        }
    }

    // MARK: - Decisions

    func dismiss(_ id: String, reason: String?) {
        guard !busyIDs.contains(id), record.decisions[id] == nil,
              let finding = findings.first(where: { $0.id == id })
        else { return }
        record.decisions[id] = FindingDecision(
            state: .dismissed, finding: finding, dismissReason: reason, postedBody: nil, commentID: nil,
            reviewID: nil, decidedAt: now())
        saveRecord()
        append(.findingDecided(finding, state: .dismissed, reason: reason))
    }

    /// 見送りと積んだものを未決に戻す。送信済みは何もしない。
    /// 積んだものは、コメントがまだ同じ pending review にあるときだけ消す (ブラウザなどで送信済みなら公開コメントを消さない)
    func undo(_ id: String) async throws {
        guard !busyIDs.contains(id), let decision = record.decisions[id] else { return }
        switch decision.state {
        case .submitted:
            return
        case .dismissed:
            break
        case .queued:
            guard let api = makeAPI() else { throw FindingListError.noToken }
            busyIDs.insert(id)
            defer { busyIDs.remove(id) }
            try await ensureStillPending(id, decision: decision, api: api)
            if let commentID = decision.commentID {
                try await api.deleteComment(id: commentID)
            }
        }
        record.decisions[id] = nil
        saveRecord()
        append(.findingUndone(id: id, from: decision.state, reason: "user"))
    }

    func queue(_ id: String, body: String, headSHA: String) async throws {
        guard !busyIDs.contains(id) else { return }
        guard record.decisions[id] == nil, let finding = findings.first(where: { $0.id == id }) else {
            throw FindingListError.findingGone
        }
        if isStale(finding, headSHA: headSHA) { throw FindingListError.staleCommit }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }

        let review = try await Self.pendingReview(api: api, ref: ref, headSHA: headSHA)
        let postedBody = CommentFooter.appending(footer(), to: body)
        let comment = NewReviewComment(
            path: finding.path, body: postedBody, line: finding.line, startLine: finding.startLine, side: finding.side)
        let commentID = try await api.addThread(reviewID: review.id, comment: comment)

        record.decisions[id] = FindingDecision(
            state: .queued, finding: finding, dismissReason: nil, postedBody: postedBody, commentID: commentID,
            reviewID: review.id, decidedAt: now())
        saveRecord()
        append(.findingDecided(finding, state: .queued, reason: nil))
        let original = FindingComment.body(for: finding)
        if body != original {
            append(.findingEdited(id: id, before: original, after: body))
        }
    }

    func submit(event: ReviewEvent, body: String) async throws {
        guard !isSubmitting else { return }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        isSubmitting = true
        defer { isSubmitting = false }
        let state = try await api.pendingReviewState(ref)
        try await api.submit(state, event: event, body: body)

        // 送信したレビューに積んだものだけを送信済みにする。ほかは reconcile に任せる
        // (pending review がなかったときは本文だけのレビューができるので、どれも送信済みにしない)
        let submittedReviewID = state.review?.id
        let queuedIDs = record.decisions.filter {
            $0.value.state == .queued && submittedReviewID != nil && $0.value.reviewID == submittedReviewID
        }.keys.sorted()
        for id in queuedIDs {
            record.decisions[id]?.state = .submitted
        }
        record.reviewDraft = nil
        saveRecord()
        append(.reviewSubmitted(event: event, body: body, queuedIDs: queuedIDs))
    }

    /// 送信シートを閉じたときに書きかけを残す。本文が空なら消す
    func saveReviewDraft(_ draft: ReviewDraft) {
        let draft = draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
        guard record.reviewDraft != draft else { return }
        record.reviewDraft = draft
        saveRecord()
        Log.store.info("review draft saved ref=\(self.ref.repository, privacy: .public)#\(self.ref.number, privacy: .public) hasDraft=\(draft != nil, privacy: .public)")
    }

    /// GitHub のスレッドに合わせて `.queued` の決定を直す。GitHub には書き込まない。
    /// - Parameter fetchedAt: threads を取りに行った時刻。これより後に積んだ決定はスナップショットに載っていないので触らない
    func reconcile(threads: [ReviewThread], fetchedAt: Date) {
        self.threads = threads
        let comments = Dictionary(
            threads.flatMap(\.comments).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for (id, decision) in record.decisions where decision.state == .queued && !busyIDs.contains(id) && decision.decidedAt <= fetchedAt {
            if let commentID = decision.commentID, let comment = comments[commentID] {
                if !comment.isPending {
                    record.decisions[id]?.state = .submitted
                    changed = true
                }
            } else {
                record.decisions[id] = nil
                changed = true
                append(.findingUndone(id: id, from: .queued, reason: "missing-on-github"))
            }
        }
        if changed { saveRecord() }
    }

    // MARK: - Follow-up

    /// 送信済みの行を選んだとき。最新のコメントまで見たことにする
    func markSeen(_ id: String) {
        guard let decision = record.decisions[id], decision.state == .submitted,
              let latest = FollowUp.thread(for: decision, in: threads)?.latestCommentAt,
              decision.threadSeenAt != latest
        else { return }
        record.decisions[id]?.threadSeenAt = latest
        saveRecord()
    }

    /// まだそれを初期値にして返信していない Claude の返信の下書き。
    /// 返信に使った下書きは、本文を直して積んでも出さない (Claude が書き直したら、その返信を消したらまた出す)
    func unansweredReplyDraft(for decision: FindingDecision) -> String? {
        guard let draft = latestFinding(for: decision).replyDraft,
              record.decisions[decision.finding.id]?.answeredReplyDraft != draft
        else { return nil }
        return draft
    }

    func hasUnansweredReplyDraft(_ decision: FindingDecision) -> Bool {
        unansweredReplyDraft(for: decision) != nil
    }

    /// 返信は pending review に積む (なければ head に作る。`queue` と同じ)。
    /// `draft` は返信シートの初期値にした Claude の下書きで、積めたら返信済みとして記録する
    func reply(_ id: String, body: String, headSHA: String, draft: String? = nil) async throws {
        guard !busyIDs.contains(id) else { throw FindingListError.busy }
        guard let decision = record.decisions[id], decision.state == .submitted else {
            throw FindingListError.findingGone
        }
        guard let thread = FollowUp.thread(for: decision, in: threads) else { throw FindingListError.threadMissing }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }

        let commentID = try await Self.addPendingReply(
            api: api, ref: ref, threadID: thread.id, body: CommentFooter.appending(footer(), to: body), headSHA: headSHA)
        append(.threadReplied(id: id, body: body))
        if let draft, record.decisions[id] != nil {
            record.decisions[id]?.answeredReplyDraft = draft
            record.decisions[id]?.answeredReplyCommentID = commentID
            saveRecord()
        }
    }

    /// resolve は pending review と関係なく即時に反映される
    func setResolved(_ id: String, resolved: Bool) async throws {
        guard !busyIDs.contains(id) else { throw FindingListError.busy }
        guard let decision = record.decisions[id], decision.state == .submitted else {
            throw FindingListError.findingGone
        }
        guard let thread = FollowUp.thread(for: decision, in: threads) else { throw FindingListError.threadMissing }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }

        try await api.setResolved(threadID: thread.id, resolved: resolved)
        append(.threadResolved(id: id, resolved: resolved))
    }

    /// 返信を pending review に積む (なければ head に作る。`queue` と同じ)。指摘ではないスレッドへの返信でも使う
    /// 積んだコメントの node ID を返す
    @discardableResult
    static func addPendingReply(api: any PendingReviewAPI, ref: PRRef, threadID: String, body: String, headSHA: String) async throws -> String {
        let review = try await pendingReview(api: api, ref: ref, headSHA: headSHA)
        return try await api.addReply(reviewID: review.id, threadID: threadID, body: body)
    }

    /// 既存の pending review を使い、なければ head に作る。
    /// 既存の pending review が別のコミットに付いていても止めない (README の TODO)
    private static func pendingReview(api: any PendingReviewAPI, ref: PRRef, headSHA: String) async throws -> PendingReview {
        let state = try await api.pendingReviewState(ref)
        if let existing = state.review { return existing }
        return try await api.createPendingReview(pullRequestID: state.pullRequestID, commitOID: headSHA)
    }

    /// 積んだコメントがまだ同じ pending review にあるかを確かめる。
    /// ブラウザなどで送信済みなら、決定を送信済みにして alreadySubmitted を投げる
    private func ensureStillPending(_ id: String, decision: FindingDecision, api: any PendingReviewAPI) async throws {
        let state = try await api.pendingReviewState(ref)
        guard let reviewID = decision.reviewID, state.review?.id == reviewID else {
            record.decisions[id]?.state = .submitted
            saveRecord()
            throw FindingListError.alreadySubmitted
        }
    }

    /// 差分ビューのスレッドが Siding の送った指摘のものなら、その決定 (返信と resolve を指摘として扱う)
    func submittedDecision(forThread threadID: String) -> FindingDecision? {
        submitted.first { FollowUp.thread(for: $0, in: threads)?.id == threadID }
    }

    /// まだ返信に使っていない Claude の返信の下書きがある送信済みの指摘のスレッド (差分ビューのボタンを「下書きで返信…」にする)
    var replyDraftThreadIDs: Set<String> {
        Set(submitted.compactMap { decision in
            hasUnansweredReplyDraft(decision) ? FollowUp.thread(for: decision, in: threads)?.id : nil
        })
    }

    /// 差分ビューから、指摘ではないスレッド (他の人のスレッドなど) に返信する。指摘ではないので行動ログには残さない
    func replyToThread(_ threadID: String, body: String, headSHA: String) async throws {
        guard let api = makeAPI() else { throw FindingListError.noToken }
        try await Self.addPendingReply(
            api: api, ref: ref, threadID: threadID, body: CommentFooter.appending(footer(), to: body), headSHA: headSHA)
    }

    /// 差分ビューのスレッドの解決ボタンから。送信済みの指摘のスレッドなら `setResolved(_:resolved:)` と同じく記録し、
    /// それ以外 (他の人のスレッドなど) はそのまま GitHub に反映する
    func setThreadResolved(_ threadID: String, resolved: Bool) async throws {
        if let decision = submittedDecision(forThread: threadID) {
            try await setResolved(decision.finding.id, resolved: resolved)
            return
        }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        try await api.setResolved(threadID: threadID, resolved: resolved)
    }

    /// 自分の未送信の返信だけ消す。送信済みのコメントや他人のコメントは消さない
    /// 下書きから作った返信を消したら、その下書きをまた出す (返信シートの初期値にも使えるように)
    func deletePendingReply(_ id: String, commentID: String) async throws {
        guard !busyIDs.contains(id), let decision = record.decisions[id], decision.state == .submitted,
              let comment = FollowUp.thread(for: decision, in: threads)?.comments.first(where: { $0.id == commentID }),
              comment.isMine, comment.isPending
        else { return }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }

        try await api.deleteComment(id: commentID)
        // 返信のコメント ID を記録していない古い記録は、どの返信を消しても下書きを戻す
        if decision.answeredReplyDraft != nil, decision.answeredReplyCommentID.map({ $0 == commentID }) ?? true {
            record.decisions[id]?.answeredReplyDraft = nil
            record.decisions[id]?.answeredReplyCommentID = nil
            saveRecord()
        }
    }

    /// 差分ビューの返信の「削除」。送信済みの指摘のスレッドなら `deletePendingReply(_:commentID:)` と同じく扱い
    /// (下書きから作った返信なら下書きをまた出す)、それ以外 (他の人のスレッドなど) は自分の未送信のコメントだけ消す
    func deletePendingComment(_ commentID: String) async throws {
        guard let thread = threads.first(where: { $0.comments.contains { $0.id == commentID } }),
              Self.pendingComment(commentID, in: [thread]) != nil
        else { throw FindingListError.commentNotPending }
        // 積んだ指摘のコメントは、指摘リストの「取り消し」と同じく決定も戻す
        if let decision = record.decisions.values.first(where: { $0.state == .queued && $0.commentID == commentID }) {
            try await undo(decision.finding.id)
            return
        }
        if let decision = submittedDecision(forThread: thread.id) {
            guard !busyIDs.contains(decision.finding.id) else { throw FindingListError.busy }
            try await deletePendingReply(decision.finding.id, commentID: commentID)
            return
        }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        try await api.deleteComment(id: commentID)
    }

    /// 自分の未送信のコメントの本文を直す。積んだ指摘のコメントなら `editQueued(_:body:)` と同じく記録も直す。
    /// 送信済みのコメントや他人のコメントは直さない (指摘リストと差分ビューの「編集…」から)
    func editPendingComment(_ commentID: String, body: String) async throws {
        if let decision = record.decisions.values.first(where: { $0.state == .queued && $0.commentID == commentID }) {
            try await editQueued(decision.finding.id, body: body)
            return
        }
        guard Self.pendingComment(commentID, in: threads) != nil else { throw FindingListError.commentNotPending }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        try await api.updateComment(id: commentID, body: body)
    }

    /// 積んだ指摘の本文を直す。コメントがまだ同じ pending review にあるときだけ (ブラウザなどで送信済みなら公開コメントを書き換えない)
    func editQueued(_ id: String, body: String) async throws {
        guard !busyIDs.contains(id) else { throw FindingListError.busy }
        guard let decision = record.decisions[id], decision.state == .queued, let commentID = decision.commentID else {
            throw FindingListError.findingGone
        }
        guard let api = makeAPI() else { throw FindingListError.noToken }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }

        try await ensureStillPending(id, decision: decision, api: api)
        try await api.updateComment(id: commentID, body: body)
        record.decisions[id]?.postedBody = body
        saveRecord()
        append(.findingEdited(id: id, before: decision.postedBody ?? "", after: body))
    }

    /// `threads` にある自分の未送信のコメント
    static func pendingComment(_ commentID: String, in threads: [ReviewThread]) -> ReviewComment? {
        threads.lazy.flatMap(\.comments).first { $0.id == commentID && $0.isMine && $0.isPending }
    }

    // MARK: - Private

    private func saveRecord() {
        FindingRecordStore.save(record, to: recordURL)
    }

    private func append(_ event: ReviewLogEvent) {
        log.append(event, ref: ref, location: location, at: now())
    }
}
