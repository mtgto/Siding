import SwiftUI

/// 指摘の本文を確かめて (直して) pending review に積むシート
struct QueueFindingSheet: View {
    let list: FindingList
    let finding: Finding
    let headSHA: String
    /// 積んだあとに呼ぶ。スレッドを取り直して差分を描き直す
    let afterWrite: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var commentBody: String
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(list: FindingList, finding: Finding, headSHA: String, afterWrite: @escaping () async -> Void) {
        self.list = list
        self.finding = finding
        self.headSHA = headSHA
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
            TextEditor(text: $commentBody)
                .font(.body.monospaced())
                .frame(minHeight: 200)
                .disabled(isWorking)
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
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

/// 送信済みの指摘のスレッドへの返信を書いて pending review に積むシート
struct ReplySheet: View {
    let list: FindingList
    let decision: FindingDecision
    let headSHA: String
    /// 初期値にした Claude の下書き
    let draft: String?
    /// 積んだあとに呼ぶ。スレッドを取り直して差分を描き直す
    let afterWrite: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var replyBody: String
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(list: FindingList, decision: FindingDecision, draft: String?, headSHA: String, afterWrite: @escaping () async -> Void) {
        self.list = list
        self.decision = decision
        self.headSHA = headSHA
        self.afterWrite = afterWrite
        self.draft = draft
        _replyBody = State(initialValue: draft ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(decision.finding.title)
                .font(.headline)
            Text(verbatim: decision.finding.locationLabel)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
            TextEditor(text: $replyBody)
                .font(.body.monospaced())
                .frame(minHeight: 200)
                .disabled(isWorking)
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("pending review に積む") { reply() }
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
                try await list.reply(decision.finding.id, body: replyBody, headSHA: headSHA, draft: draft)
                dismiss()
                await afterWrite()
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }
}
