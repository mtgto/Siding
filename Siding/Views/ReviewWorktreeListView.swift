import os
import SwiftUI

/// worktree が残っている PR の一覧。終わったレビューの worktree をここから消す
struct ReviewWorktreeListView: View {
    typealias Entry = ReviewWorktreeStore.Entry

    @Environment(ReviewWorktreeStore.self) private var store
    @Binding var selection: Entry.ID?
    @Environment(\.openWindow) private var openWindow
    /// 削除を確認している entry
    @State private var pendingDeletion: Entry?
    /// まとめて削除を確認している entry。確認した一覧だけを消すため、ボタンを押したときの一覧を持っておく
    @State private var pendingBulkDeletion: [Entry]?
    @State private var deleteErrorMessage: String?

    private static let deletionConsequence = "worktree の未コミットの変更も消えます。決定した指摘と行動ログはアプリに残ります。"

    /// 状態がまだわからない PR もオープンに入れる
    private func isOpen(_ entry: Entry) -> Bool {
        (store.summaries[entry.ref]?.state ?? .open) == .open
    }

    /// 更新が古い順。更新時刻がまだわからない PR は後ろに、取得前の並び (store の順) のまま置く
    private var sortedEntries: [Entry] {
        store.entries.enumerated().sorted { a, b in
            switch (store.summaries[a.element.ref]?.updatedAt, store.summaries[b.element.ref]?.updatedAt) {
            case let (x?, y?) where x != y: x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }

    var body: some View {
        let entries = sortedEntries
        let open = entries.filter(isOpen)
        let finished = entries.filter { !isOpen($0) }
        List(selection: $selection) {
            if !open.isEmpty {
                Section("オープン") { ForEach(open, content: row) }
            }
            if !finished.isEmpty {
                Section("マージ・クローズ済み") { ForEach(finished, content: row) }
            }
        }
        // ダブルクリックと Enter (primaryAction) でレビューウィンドウを開く
        .contextMenu(forSelectionType: Entry.ID.self) { ids in
            if let entry = entry(for: ids) {
                Button("レビューを開く", systemImage: "rectangle.split.2x1") { openReview(entry) }
                    .disabled(store.deleting.contains(entry.id))
                Divider()
                Button("worktree を削除…", systemImage: "trash", role: .destructive) { pendingDeletion = entry }
                    .disabled(deleteUnavailableReason(entry) != nil)
                    .help(deleteUnavailableReason(entry) ?? "worktree と指摘ファイルを削除する")
            }
        } primaryAction: { ids in
            if let entry = entry(for: ids) { openReview(entry) }
        }
        .overlay {
            if store.entries.isEmpty && !store.isLoading {
                ContentUnavailableView(
                    "レビュー中の PR はありません", systemImage: "tray",
                    description: Text("レビューウィンドウで Claude を起動すると PR の worktree が作られ、削除するまでここに出ます"))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = store.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.caption)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        }
        .navigationSplitViewColumnWidth(min: 280, ideal: 340)
        .toolbar {
            ToolbarItem {
                Button("マージ・クローズ済みを削除…", systemImage: "trash") { pendingBulkDeletion = store.finishedEntries }
                    // 消している間に押し直すと、同じリポジトリの worktree を並行に消してしまう
                    .disabled(store.finishedEntries.isEmpty || !store.deleting.isEmpty)
                    .help("マージ・クローズ済みの PR の worktree と指摘ファイルをまとめて削除する")
            }
        }
        .task { await store.refresh() }
        .alert("worktree を削除", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), presenting: pendingDeletion) { entry in
            Button("削除", role: .destructive) { Task { await delete(entry) } }
            Button("キャンセル", role: .cancel) {}
        } message: { entry in
            Text(verbatim: "\(reference(entry)) の worktree と指摘ファイルを削除します。\(Self.deletionConsequence)")
        }
        .alert("マージ・クローズ済みの worktree を削除", isPresented: Binding(get: { pendingBulkDeletion != nil }, set: { if !$0 { pendingBulkDeletion = nil } }), presenting: pendingBulkDeletion) { entries in
            Button("削除", role: .destructive) { Task { await deleteFinished(entries) } }
            Button("キャンセル", role: .cancel) {}
        } message: { entries in
            Text(verbatim: bulkDeletionMessage(entries))
        }
        .alert("削除できませんでした", isPresented: Binding(get: { deleteErrorMessage != nil }, set: { if !$0 { deleteErrorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
    }

    private func row(_ entry: Entry) -> some View {
        ReviewWorktreeRow(
            entry: entry, summary: store.summaries[entry.ref],
            isWindowOpen: store.openRefs.contains(entry.ref), isDeleting: store.deleting.contains(entry.id))
            .tag(entry.id)
    }

    private func entry(for ids: Set<Entry.ID>) -> Entry? {
        guard ids.count == 1, let id = ids.first else { return nil }
        return store.entries.first { $0.id == id }
    }

    private func deleteUnavailableReason(_ entry: Entry) -> String? {
        if store.openRefs.contains(entry.ref) { return "レビューウィンドウを閉じると削除できます" }
        if store.deleting.contains(entry.id) { return "削除しています" }
        return nil
    }

    private func openReview(_ entry: Entry) {
        guard !store.deleting.contains(entry.id) else { return }
        Log.review.info("opening a pull request in review \(entry.ref.repository, privacy: .public)#\(entry.ref.number, privacy: .public) locations=\(entry.locationNames, privacy: .public)")
        openWindow(value: entry.ref)
    }

    private func delete(_ entry: Entry) async {
        do {
            try await store.delete(entry)
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }

    private func deleteFinished(_ entries: [Entry]) async {
        let failures = await store.deleteFinished(entries)
        guard !failures.isEmpty else { return }
        deleteErrorMessage = failures.map { "\(reference($0.entry)): \($0.error.localizedDescription)" }.joined(separator: "\n")
    }

    private func bulkDeletionMessage(_ entries: [Entry]) -> String {
        let limit = 10
        var lines = entries.prefix(limit).map(reference)
        if entries.count > limit { lines.append("ほか \(entries.count - limit) 件") }
        return "次の \(entries.count) 件の worktree と指摘ファイルを削除します。\(Self.deletionConsequence)\n\n" + lines.joined(separator: "\n")
    }

    private func reference(_ entry: Entry) -> String {
        "\(entry.ref.repository)#\(entry.ref.number) (\(entry.locationNames))"
    }
}

private extension ReviewWorktreeStore.Entry {
    var locationNames: String { locations.map(\.name).joined(separator: ", ") }
}

private struct ReviewWorktreeRow: View {
    let entry: ReviewWorktreeStore.Entry
    let summary: PRSummary?
    let isWindowOpen: Bool
    let isDeleting: Bool

    var body: some View {
        // LocalizedStringKey で補間すると番号が "1,000" のように桁区切りされるので verbatim にする
        let reference = "\(entry.ref.repository)#\(entry.ref.number)"
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: summary?.title ?? reference)
                .lineLimit(2)
            HStack(spacing: 6) {
                if let state = summary?.state {
                    PRStateBadge(state: state)
                }
                Text(verbatim: reference)
                Text(entry.locationNames)
                Spacer()
                if isWindowOpen {
                    Image(systemName: "macwindow")
                        .help("レビューウィンドウを開いています")
                }
                if isDeleting {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct PRStateBadge: View {
    let state: PRState

    var body: some View {
        Text(label)
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .background(color.opacity(0.15), in: .capsule)
    }

    private var label: String {
        switch state {
        case .open: "オープン"
        case .merged: "マージ済み"
        case .closed: "クローズ"
        }
    }

    private var color: Color {
        switch state {
        case .open: .green
        case .merged: .purple
        case .closed: .red
        }
    }
}
