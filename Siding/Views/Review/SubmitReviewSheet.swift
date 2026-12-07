import SwiftUI

/// pending review を (全体コメント付きで) 送信するシート
struct SubmitReviewSheet: View {
    let list: FindingList
    /// pending review のコメント数を取るのに使う。nil ならトークンが未設定
    let makeAPI: () -> (any PendingReviewAPI)?
    /// 送信できたあとに呼ぶ (シートを閉じてから)。スレッドと会話を取り直す
    let onSubmitted: () async -> Void

    init(list: FindingList, makeAPI: @escaping () -> (any PendingReviewAPI)?, onSubmitted: @escaping () async -> Void) {
        self.list = list
        self.makeAPI = makeAPI
        self.onSubmitted = onSubmitted
        _event = State(initialValue: list.record.reviewDraft?.event ?? .comment)
        _reviewBody = State(initialValue: list.record.reviewDraft?.body ?? "")
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @State private var event: ReviewEvent
    @State private var reviewBody: String
    @State private var bodySelection: TextSelection?
    /// pending review のコメント数。取れるまでは nil
    @State private var pendingCount: Int?
    @State private var pendingCountError: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("レビュー送信")
                .font(.headline)
            Picker("種類", selection: $event) {
                ForEach(ReviewEvent.allCases, id: \.self) { event in
                    Text(event.label).tag(event)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("全体コメント")
                    .font(.callout)
                Spacer()
                if let summary = list.summary {
                    Button("総評を挿入") { insert(summary.markdown) }
                        .controlSize(.small)
                        .disabled(list.isSubmitting)
                        .help("Claude の総評をカーソル位置に入れる")
                }
            }
            TextEditor(text: $reviewBody, selection: $bodySelection)
                .font(.body)
                .frame(minHeight: 140)
                .disabled(list.isSubmitting)
            Group {
                if let pendingCount {
                    Text("pending review のコメント: \(pendingCount) 件")
                } else if let pendingCountError {
                    Text("pending review のコメント数を取得できません: \(pendingCountError)")
                } else {
                    Text("pending review のコメント: 確認中…")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if !list.undecided.isEmpty {
                Label("未決の指摘が \(list.undecided.count) 件あります", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                if list.isSubmitting { ProgressView().controlSize(.small) }
                Spacer()
                Button("閉じる", role: .cancel) {
                    list.saveReviewDraft(ReviewDraft(event: event, body: reviewBody))
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .help("書きかけの内容を残して閉じる。次に開いたときに続きから書ける")
                Button("送信") { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
        }
        .padding()
        .frame(minWidth: 480, idealWidth: 560)
        .task { await loadPendingCount() }
    }

    /// コメントと変更を依頼は、全体コメントか pending のコメントのどちらかが要る (GitHub がそう決めている)
    private var canSubmit: Bool {
        guard !list.isSubmitting else { return false }
        if event == .approve { return true }
        let hasBody = !reviewBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasBody || (pendingCount ?? 0) > 0
    }

    /// カーソル位置 (範囲を選んでいればそれを置き換える。カーソルがなければ末尾) に入れ、カーソルを入れた文の後ろへ動かす
    private func insert(_ text: String) {
        let range: Range<String.Index> =
            if case .selection(let range) = bodySelection?.indices { range } else { reviewBody.endIndex..<reviewBody.endIndex }
        let offset = reviewBody.distance(from: reviewBody.startIndex, to: range.lowerBound) + text.count
        var body = reviewBody
        body.replaceSubrange(range, with: text)
        replaceBody(with: body, actionName: "総評を挿入")
        bodySelection = TextSelection(insertionPoint: body.index(body.startIndex, offsetBy: offset))
    }

    /// 本文を差し替え、Cmd+Z で戻せるようにする (TextEditor はバインディング経由の変更を取り消し履歴に積まない)
    private func replaceBody(with body: String, actionName: String) {
        let previous = reviewBody
        reviewBody = body
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: undoManager) { _ in replaceBody(with: previous, actionName: actionName) }
        undoManager.setActionName(actionName)
    }

    private func loadPendingCount() async {
        guard let api = makeAPI() else {
            pendingCountError = FindingListError.noToken.localizedDescription
            return
        }
        do {
            let state = try await api.pendingReviewState(list.ref)
            pendingCount = state.review?.commentCount ?? 0
        } catch {
            pendingCountError = error.localizedDescription
        }
    }

    private func submit() {
        errorMessage = nil
        let event = event
        let body = reviewBody
        Task {
            do {
                try await list.submit(event: event, body: body)
                dismiss()
                await onSubmitted()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private extension ReviewEvent {
    var label: String {
        switch self {
        case .comment: "コメント"
        case .approve: "承認"
        case .requestChanges: "変更を依頼"
        }
    }
}
