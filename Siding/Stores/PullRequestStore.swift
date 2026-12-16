import AppKit
import os
import Observation

/// PAT の保存先。アプリでは Keychain
struct TokenStorage {
    let load: () -> String?
    let save: (String) -> Void
    let delete: () -> Void
}

/// PR 一覧と未読状態を管理する。
/// - 一覧: GraphQL search (起動時・⌘R・通知に変化があったとき・15分ごとの保険)
/// - 未読と変更検知: Notifications API を X-Poll-Interval ごとに条件付きでポーリング
@Observable
final class PullRequestStore {
    private(set) var mine: [PullRequest] = [] { didSet { updateDockBadge() } }
    /// レビューを依頼されている PR と、レビューしたが Approve していない PR
    private(set) var reviewRequested: [PullRequest] = [] { didSet { updateDockBadge() } }
    private(set) var unreadThreads: [PRKey: String] = [:] { didSet { updateDockBadge() } }
    /// アーカイブした PR のキー。変わるたびにファイルへ保存する。
    private(set) var archived: Set<PRKey> {
        didSet {
            ArchiveStore.save(archived, to: archiveURL)
            updateDockBadge()
        }
    }
    /// レビュー依頼の Draft を一覧に出すか。UserDefaults に保存する
    var showsDraftReviewRequests: Bool {
        didSet {
            defaults.set(showsDraftReviewRequests, forKey: Self.showsDraftReviewRequestsKey)
            Log.store.info("showsDraftReviewRequests=\(self.showsDraftReviewRequests, privacy: .public)")
            updateDockBadge()
        }
    }
    private(set) var isLoading = false
    private(set) var lastError: String?
    private(set) var lastUpdated: Date?
    private(set) var hasToken = false
    /// REST (通知) の rate limit
    private(set) var restRateLimit: RateLimit?
    /// GraphQL (search) の rate limit
    private(set) var graphQLRateLimit: RateLimit?

    /// search の保険としての再取得間隔
    static let searchRefreshInterval: Duration = .seconds(15 * 60)
    static let defaultPollInterval = 60
    static let showsDraftReviewRequestsKey = "ShowsDraftReviewRequests"

    private let defaults: UserDefaults
    private let archiveURL: URL
    private let tokenStorage: TokenStorage
    private var token: String?
    private var filter: RepositoryFilter
    private var etag: String?
    private var pollInterval = defaultPollInterval
    private var lastSearchAt: ContinuousClock.Instant?
    private var pollingTask: Task<Void, Never>?
    private let clock = ContinuousClock()

    init(defaults: UserDefaults, archiveURL: URL, tokenStorage: TokenStorage) {
        self.defaults = defaults
        self.archiveURL = archiveURL
        self.tokenStorage = tokenStorage
        archived = ArchiveStore.load(from: archiveURL)
        filter = RepositoryFilter(defaults: defaults)
        showsDraftReviewRequests = defaults.bool(forKey: Self.showsDraftReviewRequestsKey)
        token = tokenStorage.load()
        hasToken = token != nil
    }

    /// アーカイブしたものを除いた自分の PR
    var visibleMine: [PullRequest] { mine.filter { !archived.contains($0.key) } }
    /// アーカイブしたもの (と、表示しない設定なら Draft) を除いたレビュー依頼の PR
    var visibleReviewRequested: [PullRequest] {
        reviewRequested.filter { !archived.contains($0.key) && (showsDraftReviewRequests || !$0.isDraft) }
    }
    /// アーカイブした PR のうち、いまの一覧 (open な PR) に含まれるもの
    var archivedPullRequests: [PullRequest] {
        var seen = Set<PRKey>()
        return (mine + reviewRequested)
            .filter { archived.contains($0.key) && seen.insert($0.key).inserted }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func archive(_ pr: PullRequest) {
        archived.insert(pr.key)
    }

    func unarchive(_ pr: PullRequest) {
        archived.remove(pr.key)
    }

    func isArchived(_ pr: PullRequest) -> Bool {
        archived.contains(pr.key)
    }

    func isUnread(_ pr: PullRequest) -> Bool {
        unreadThreads[pr.key] != nil
    }

    func unreadCount(in prs: [PullRequest]) -> Int {
        prs.count { isUnread($0) }
    }

    /// 自分の PR とレビュー依頼の PR の未読数の合計 (同じ PR は1回だけ数える)
    static func totalUnreadCount(lists: [[PullRequest]], unread: Set<PRKey>) -> Int {
        Set(lists.joined().map(\.key)).intersection(unread).count
    }

    /// Dock アイコンのバッジに未読数の合計 (アーカイブ分を除く) を出す。一覧・未読表・アーカイブが変わるたびに呼ばれる。
    private func updateDockBadge() {
        let total = Self.totalUnreadCount(lists: [visibleMine, visibleReviewRequested], unread: Set(unreadThreads.keys))
        NSApplication.shared.dockTile.badgeLabel = total > 0 ? String(total) : nil
    }

    // MARK: - Token

    func updateToken(_ newToken: String) {
        let trimmed = newToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            tokenStorage.delete()
            token = nil
        } else {
            tokenStorage.save(trimmed)
            token = trimmed
        }
        hasToken = token != nil
        mine = []
        reviewRequested = []
        unreadThreads = [:]
        lastError = nil
        start()
    }

    // MARK: - Polling

    /// ポーリングを (再) 開始する。最初に一覧と通知を強制取得する。
    func start() {
        pollingTask?.cancel()
        guard token != nil else { return }
        pollingTask = Task { [weak self] in
            await self?.refreshAll()
            while !Task.isCancelled {
                let interval = self?.pollInterval ?? Self.defaultPollInterval
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { break }
                await self?.poll()
            }
        }
    }

    /// ⌘R: 一覧と通知を条件なしで取得し直す。
    func refreshAll() async {
        guard let token else { return }
        filter = RepositoryFilter(defaults: defaults)
        isLoading = true
        defer { isLoading = false }
        do {
            async let lists: Void = refreshLists(token: token)
            async let notifications: Bool = refreshNotifications(token: token, conditional: false)
            _ = try await (lists, notifications)
            lastError = nil
            lastUpdated = .now
        } catch {
            handle(error)
        }
    }

    private func poll() async {
        guard let token else { return }
        do {
            let newFilter = RepositoryFilter(defaults: defaults)
            let filterChanged = newFilter != filter
            filter = newFilter

            let changed = try await refreshNotifications(token: token, conditional: !filterChanged)
            let searchIsStale = lastSearchAt.map { clock.now - $0 >= Self.searchRefreshInterval } ?? true
            Log.store.info("poll: notificationsChanged=\(changed, privacy: .public) filterChanged=\(filterChanged, privacy: .public) searchIsStale=\(searchIsStale, privacy: .public) next=\(self.pollInterval, privacy: .public)s")
            if changed || filterChanged || searchIsStale {
                try await refreshLists(token: token)
            }
            lastError = nil
            lastUpdated = .now
        } catch {
            handle(error)
        }
    }

    private func refreshLists(token: String) async throws {
        let client = GitHubClient(token: token)
        let filter = self.filter
        async let mineResult = client.searchPullRequests(query: filter.searchQuery(base: GitHubClient.myPullRequestsQuery))
        async let reviewResult = client.searchPullRequests(query: filter.searchQuery(base: GitHubClient.reviewRequestedQuery))
        async let reviewedResult = client.searchPullRequests(
            query: filter.searchQuery(base: GitHubClient.reviewedQuery), includesReviewActivity: true)
        let (mine, review, reviewed) = try await (mineResult, reviewResult, reviewedResult)
        self.mine = mine.pullRequests.filter { filter.matches($0.repository) }
        self.reviewRequested = PullRequest.mergeReviewLists(requested: review.pullRequests, reviewed: reviewed.pullRequests)
            .filter { filter.matches($0.repository) }
        if let rateLimit = [mine, review, reviewed].compactMap(\.rateLimit).min(by: { $0.remaining < $1.remaining }) {
            graphQLRateLimit = rateLimit
        }
        lastSearchAt = clock.now
        Log.store.info("lists: mine=\(self.mine.map { "\($0.repository)#\($0.number) (\($0.key))" }, privacy: .public) reviewRequested=\(self.reviewRequested.map { "\($0.repository)#\($0.number) (\($0.key))" }, privacy: .public)")
        Log.store.info("reviewed: \(self.reviewRequested.compactMap { pr in pr.reviewActivity.map { "\(pr.repository)#\(pr.number) replied=\($0.repliedThreadCount) newCommits=\($0.hasNewCommits) authorComment=\($0.hasAuthorComment) waiting=\(pr.isWaitingForOthers)" } }, privacy: .public)")
    }

    /// 未読表を更新する。変化があれば true。
    private func refreshNotifications(token: String, conditional: Bool) async throws -> Bool {
        let client = NotificationsClient(token: token)
        let result = try await client.fetchUnread(
            ifNoneMatch: conditional ? etag : nil,
            since: NotificationsClient.since(defaults: defaults)
        )
        switch result {
        case .notModified(let interval, let rateLimit):
            if let interval { pollInterval = interval }
            if let rateLimit { restRateLimit = rateLimit }
            return false
        case .updated(let threads, let etag, let interval, let rateLimit):
            if let interval { pollInterval = interval }
            if let rateLimit { restRateLimit = rateLimit }
            self.etag = etag
            let table = NotificationsClient.unreadTable(from: threads, filter: filter)
            let changed = table != unreadThreads
            unreadThreads = table
            Log.store.info("unread PRs (\(threads.count, privacy: .public) threads fetched): \(table.keys.map(\.description).sorted(), privacy: .public)")
            return changed
        }
    }

    // MARK: - Read

    /// PR を開いたときに呼ぶ。対応する通知スレッドを既読にする。
    func markRead(_ pr: PullRequest) {
        guard let token, let threadID = unreadThreads.removeValue(forKey: pr.key) else { return }
        Task {
            do {
                if let rateLimit = try await NotificationsClient(token: token).markRead(threadID: threadID) {
                    restRateLimit = rateLimit
                }
            } catch {
                handle(error)
            }
        }
    }

    private func handle(_ error: any Error) {
        if error is CancellationError { return }
        if let urlError = error as? URLError, urlError.code == .cancelled { return }
        lastError = error.localizedDescription
    }
}
