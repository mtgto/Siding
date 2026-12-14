import SwiftUI

/// 指摘の本文を確かめて (直して) pending review に積むシート
struct QueueFindingSheet: View {
    let list: FindingList
    let finding: Finding
    let headSHA: String
    let mentionCandidates: [String]
    /// 積んだあとに呼ぶ。スレッドを取り直して差分を描き直す
    let afterWrite: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @State private var commentBody: String
    @State private var bodySelection: TextSelection?
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(list: FindingList, finding: Finding, headSHA: String, mentionCandidates: [String],
         afterWrite: @escaping () async -> Void) {
        self.list = list
        self.finding = finding
        self.headSHA = headSHA
        self.mentionCandidates = mentionCandidates
        self.afterWrite = afterWrite
        _commentBody = State(initialValue: FindingComment.body(for: finding))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(finding.title)
                .font(.headline)
            HStack {
                Text(verbatim: finding.locationLabel)
                    .font(.callout.monospaced())
                Text(finding.side == .right ? "変更後 (RIGHT)" : "変更前 (LEFT)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            TextEditor(text: $commentBody, selection: $bodySelection)
                .font(.body.monospaced())
                .frame(minHeight: 200)
                .disabled(isWorking)
            CommentFooterNote()
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                MentionMenu(candidates: mentionCandidates) {
                    TextInsertion.insert($0, into: $commentBody, selection: $bodySelection, undoManager: undoManager,
                                         actionName: "メンションを挿入")
                }
                .disabled(isWorking)
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("pending review に積む") { queue() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || commentBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(minWidth: 520, idealWidth: 600)
    }

    private func queue() {
        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await list.queue(finding.id, body: commentBody, headSHA: headSHA)
                dismiss()
                await afterWrite()
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// 指摘を見送るシート。理由は任意
struct DismissFindingSheet: View {
    let finding: Finding
    let dismissFinding: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(finding.title)
                .font(.headline)
            Text(verbatim: finding.locationLabel)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
            TextField("理由 (任意)", text: $reason)
                .onSubmit(submit)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("見送る", action: submit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(minWidth: 420)
    }

    private func submit() {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissFinding(trimmed.isEmpty ? nil : trimmed)
        dismiss()
    }
}

/// スレッドへの返信を書いて pending review に積むシート。積んだコメントの編集にも使う
struct ReplySheet: View {
    let title: String
    let location: String
    let actionLabel: String
    /// 積むときにフッターが付く (積んだコメントの編集では付かない)
    let appendsFooter: Bool
    let mentionCandidates: [String]
    /// 積む。引数は本文
    let send: (String) async throws -> Void
    /// 積んだあとに呼ぶ。スレッドを取り直して差分を描き直す
    let afterWrite: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @State private var replyBody: String
    @State private var bodySelection: TextSelection?
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(title: String, location: String, initialText: String?, actionLabel: String = "pending review に積む",
         appendsFooter: Bool = true, mentionCandidates: [String], send: @escaping (String) async throws -> Void,
         afterWrite: @escaping () async -> Void) {
        self.title = title
        self.location = location
        self.actionLabel = actionLabel
        self.appendsFooter = appendsFooter
        self.mentionCandidates = mentionCandidates
        self.send = send
        self.afterWrite = afterWrite
        _replyBody = State(initialValue: initialText ?? "")
    }

    /// 送信済みの指摘のスレッドへの返信。`draft` (Claude の下書き) を初期値にし、積めたら下書きを返信済みとして記録する
    init(list: FindingList, decision: FindingDecision, draft: String?, headSHA: String, mentionCandidates: [String],
         afterWrite: @escaping () async -> Void) {
        let id = decision.finding.id
        self.init(title: decision.finding.title, location: decision.finding.locationLabel, initialText: draft,
                  mentionCandidates: mentionCandidates,
                  send: { body in try await list.reply(id, body: body, headSHA: headSHA, draft: draft) },
                  afterWrite: afterWrite)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            Text(verbatim: location)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
            TextEditor(text: $replyBody, selection: $bodySelection)
                .font(.body.monospaced())
                .frame(minHeight: 200)
                .disabled(isWorking)
            if appendsFooter { CommentFooterNote() }
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                MentionMenu(candidates: mentionCandidates) {
                    TextInsertion.insert($0, into: $replyBody, selection: $bodySelection, undoManager: undoManager,
                                         actionName: "メンションを挿入")
                }
                .disabled(isWorking)
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(actionLabel) { reply() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking || replyBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(minWidth: 520, idealWidth: 600)
    }

    private func reply() {
        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await send(replyBody)
                dismiss()
                await afterWrite()
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}

/// 積むときに末尾に付くフッター (設定が空なら何も出さない)
private struct CommentFooterNote: View {
    @AppStorage(CommentFooter.key) private var footer = ""

    var body: some View {
        let footer = footer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !footer.isEmpty {
            Text("末尾にフッターを付けます: \(footer)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}
